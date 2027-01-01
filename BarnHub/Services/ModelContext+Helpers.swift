import Foundation
import SwiftData

extension ModelContext {
    @discardableResult
    func saveWithLogging() -> Bool {
        do {
            try save()
            BarnHubLogger.success("ModelContext saved")
            NotificationCenter.default.post(name: .barnHubModelContextDidSave, object: self)
            return true
        } catch {
            BarnHubLogger.error("ModelContext save failed \(BarnHubLogger.errorSummary(error))")
            return false
        }
    }

    @discardableResult
    func deleteWithLogging(_ model: any PersistentModel) -> Bool {
        deleteWithLogging([model])
    }

    @discardableResult
    func deleteWithLogging(_ models: [any PersistentModel]) -> Bool {
        guard !models.isEmpty else { return true }
        let affectedParents = AffectedParentIDs(for: models)
        let deleted = withRemovalWriter { writer in
            for model in models {
                if let stored = try writer.storedModel(matching: model) {
                    writer.delete(stored)
                }
            }
        }
        if deleted {
            refreshParents(affectedParents)
        }
        return deleted
    }

    fileprivate struct AffectedParentIDs {
        var horses = Set<PersistentIdentifier>()
        var clients = Set<PersistentIdentifier>()
        var feedProducts = Set<PersistentIdentifier>()

        var isEmpty: Bool {
            horses.isEmpty && clients.isEmpty && feedProducts.isEmpty
        }

        init(for models: [any PersistentModel]) {
            for model in models where !model.isDeleted {
                switch model {
                case let document as HorseDocument:
                    if let id = document.horse?.persistentModelID { horses.insert(id) }
                case let document as ClientDocument:
                    if let id = document.client?.persistentModelID { clients.insert(id) }
                case let entry as FeedPlanEntry:
                    if let id = entry.horse?.persistentModelID { horses.insert(id) }
                    if let id = entry.product?.persistentModelID { feedProducts.insert(id) }
                case let invoice as Invoice:
                    if let id = invoice.client?.persistentModelID { clients.insert(id) }
                case let transaction as Transaction:
                    if let id = transaction.client?.persistentModelID { clients.insert(id) }
                case let vet as VetRecord:
                    if let id = vet.horse?.persistentModelID { horses.insert(id) }
                case let farrier as FarrierVisit:
                    if let id = farrier.horse?.persistentModelID { horses.insert(id) }
                case let dentist as DentistVisit:
                    if let id = dentist.horse?.persistentModelID { horses.insert(id) }
                case let reminder as Reminder:
                    if let id = reminder.horse?.persistentModelID { horses.insert(id) }
                case let weight as WeightEntry:
                    if let id = weight.horse?.persistentModelID { horses.insert(id) }
                case let note as BarnNote:
                    if let id = note.horse?.persistentModelID { horses.insert(id) }
                case let lesson as Lesson:
                    if let id = lesson.horse?.persistentModelID { horses.insert(id) }
                    if let id = lesson.client?.persistentModelID { clients.insert(id) }
                case let product as FeedProduct:
                    for entry in product.planEntries ?? [] {
                        if let id = entry.horse?.persistentModelID { horses.insert(id) }
                    }
                case let horse as Horse:
                    for client in horse.clients ?? [] {
                        clients.insert(client.persistentModelID)
                    }
                case let client as Client:
                    for horse in client.horses ?? [] {
                        horses.insert(horse.persistentModelID)
                    }
                default:
                    break
                }
            }
        }
    }

    /// Refreshes affected parent records in `self` after an isolated-writer delete
    /// so cached relationship arrays drop deleted children immediately (#291).
    fileprivate func refreshParents(_ parents: AffectedParentIDs) {
        guard !parents.isEmpty, !hasChanges else { return }
        refreshExisting(Horse.self, ids: Array(parents.horses))
        refreshExisting(Client.self, ids: Array(parents.clients))
        refreshExisting(FeedProduct.self, ids: Array(parents.feedProducts))
    }

    private func refreshExisting<T: PersistentModel>(_ type: T.Type, ids: [PersistentIdentifier]) {
        guard !ids.isEmpty else { return }
        for start in stride(from: 0, to: ids.count, by: 500) {
            let batch = Array(ids[start..<min(start + 500, ids.count)])
            _ = try? fetchExisting(type, ids: batch)
        }
    }

    /// Save earlier edits first. If a removal or deactivation fails, discard the
    /// isolated writer and leave the shared context and relationships intact.
    fileprivate func withRemovalWriter(_ mutate: (ModelContext) throws -> Void) -> Bool {
        guard !hasChanges || saveWithLogging() else { return false }

        // SwiftData can lose or trap restoring inverse relationships on rollback.
        let writer = ModelContext(container)
        writer.autosaveEnabled = false
        do {
            try mutate(writer)
            return writer.saveWithLogging()
        } catch {
            BarnHubLogger.error("ModelContext removal lookup failed \(BarnHubLogger.errorSummary(error))")
            return false
        }
    }

    fileprivate func storedModel<T: PersistentModel>(matching reference: T) throws -> T? {
        let id = reference.persistentModelID
        var descriptor = FetchDescriptor<T>(predicate: #Predicate { $0.persistentModelID == id })
        descriptor.fetchLimit = 1
        return try fetch(descriptor).first
    }

    /// On iOS 26, rolling back a failed save can leave isActive false on the
    /// object the view holds. Only refresh that object after the writer succeeds.
    fileprivate func markInactive<T: PersistentModel>(_ record: T, active: ReferenceWritableKeyPath<T, Bool>) -> Bool {
        let saved = withRemovalWriter { writer in
            try writer.storedModel(matching: record)?[keyPath: active] = false
        }
        guard saved else { return false }
        return (try? storedModel(matching: record)) != nil
    }

    /// The live model for `id`, or nil once it has been deleted (or never existed).
    /// Use this instead of `model(for:)`, which returns a placeholder for a deleted
    /// ID: reading any property of it traps (`_InvalidFutureBackingData`), e.g. a
    /// detail view re-rendering right after its horse was deleted.
    func existingModel<T: PersistentModel>(for id: PersistentIdentifier?) -> T? {
        guard let id else { return nil }
        if let registered: T = registeredModel(for: id) {
            return registered.isDeleted ? nil : registered
        }
        return try? fetchExistingModel(for: id)
    }

    /// Bulk jobs must distinguish a missing row from a failed store read.
    /// Check the store even if this context already registered the model.
    func fetchExistingModel<T: PersistentModel>(for id: PersistentIdentifier?) throws -> T? {
        guard let id else { return nil }
        var descriptor = FetchDescriptor<T>(predicate: #Predicate { $0.persistentModelID == id })
        descriptor.fetchLimit = 1
        return try fetch(descriptor).first
    }

    /// Fetches only surviving rows. Keep each ID batch at 500 or fewer.
    func fetchExisting<T: PersistentModel>(_: T.Type, ids: [PersistentIdentifier]) throws -> [T] {
        try fetch(FetchDescriptor<T>(predicate: #Predicate { ids.contains($0.persistentModelID) }))
    }
}

/// A record waiting on a delete confirmation, held by ID (plus the name the dialog
/// shows) rather than by model: it may be deleted on another device before the
/// user answers, and reading a deleted model traps. Resolve the ID with
/// `existingModel(for:)` on confirm.
struct PendingDeletion {
    let id: PersistentIdentifier
    let name: String
}

// MARK: - Schema

enum BarnHubSchema {
    /// Every SwiftData model type in the app, in one place, so the container and
    /// Delete All Data can't drift apart when a model is added.
    static let models: [any PersistentModel.Type] = [
        Horse.self, Client.self, Transaction.self,
        VetRecord.self, FarrierVisit.self, DentistVisit.self, SupplyItem.self, Reminder.self,
        Invoice.self, WeightEntry.self, ClientDocument.self, HorseDocument.self,
        FeedProduct.self, FeedPlanEntry.self, BarnNote.self, Lesson.self,
    ]

    /// The current schema, versioned so later model changes can migrate.
    static var schema: Schema { Schema(versionedSchema: BarnHubSchemaV2.self) }
}

/// Delete rules aren't part of an entity's version hash (or of the CloudKit
/// schema), so changing only those, as #172 did, needs no new version. Adding
/// one anyway would crash migration with "Duplicate version checksums".
enum BarnHubSchemaV2: VersionedSchema {
    static let versionIdentifier = Schema.Version(2, 0, 0)
    static var models: [any PersistentModel.Type] { BarnHubSchema.models }
}

enum BarnHubMigrationPlan: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] { [BarnHubSchemaV1.self, BarnHubSchemaV2.self] }
    static var stages: [MigrationStage] {
        [.lightweight(fromVersion: BarnHubSchemaV1.self, toVersion: BarnHubSchemaV2.self)]
    }
}

// MARK: - Removing records

/// Removes records the way the user chose (#30), deleting each model explicitly
/// instead of relying on delete rules.
enum RecordRemoval {
    /// Records deleted per save in `deleteAllData`.
    static let deletesPerSave = 1_000

    /// Deletes every record of every model type, one by one (not a batch delete),
    /// so each delete syncs to iCloud. With `keepDocuments`, horse and client
    /// documents survive along with the horses and clients they belong to, since
    /// a document is only visible through its owner.
    ///
    /// Runs in fresh contexts of `container`, so call it off the main actor
    /// (`CSVDataActor.deleteAllData`). Deleting a child while its owner still
    /// lists it makes SwiftData rewrite the owner's whole list for each row,
    /// which took minutes for tens of thousands of weigh-ins on one horse
    /// (#83). So every owner's lists are emptied first, in one assignment per
    /// list, then the children are deleted in batches with no owner left to
    /// update, and the horses, clients and feed products go last. `progress`
    /// goes from 0 to 1.
    static func deleteAllData(in container: ModelContainer, keepDocuments: Bool,
                              progress: ((Double) -> Void)? = nil) throws {
        try deleteAllData(in: container, retaining: retention(in: container, keepDocuments: keepDocuments),
                          progress: progress)
    }

    struct Retention: Codable {
        var ids = Set<PersistentIdentifier>()
        var clientLinks: [PersistentIdentifier: Set<PersistentIdentifier>] = [:]

        /// Rebind the journal to identifiers fetched from the open store.
        /// A Codable round trip can change SwiftData's in-memory ID equality.
        /// Match the full encoded identity, including the store, before deleting.
        func resolved(in container: ModelContainer) throws -> Self {
            guard !ids.isEmpty else { return self }
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            let scan = ModelContext(container)
            let types: [any PersistentModel.Type] = [Horse.self, Client.self, HorseDocument.self, ClientDocument.self]
            var live: [Data: PersistentIdentifier] = [:]
            for type in types {
                for id in try RecordRemoval.identifiers(type, in: scan) {
                    let key = try encoder.encode(id)
                    guard live.updateValue(id, forKey: key) == nil else { throw ReplacementRestore.Error.noPersistentStore }
                }
            }
            func resolve(_ id: PersistentIdentifier) throws -> PersistentIdentifier {
                guard let match = live[try encoder.encode(id)] else { throw ReplacementRestore.Error.noPersistentStore }
                return match
            }
            var result = Self()
            result.ids = Set(try ids.map(resolve))
            for (horse, clients) in clientLinks {
                result.clientLinks[try resolve(horse)] = Set(try clients.map(resolve))
            }
            return result
        }
    }

    static func retention(in container: ModelContainer, keepDocuments: Bool) throws -> Retention {
        var retention = Retention()
        guard keepDocuments else { return retention }
        let scan = makeContext(container)
        var horses: [Horse] = []
        for document in try scan.fetch(FetchDescriptor<HorseDocument>()) {
            retention.ids.insert(document.persistentModelID)
            if let horse = document.horse, retention.ids.insert(horse.persistentModelID).inserted {
                horses.append(horse)
            }
        }
        for document in try scan.fetch(FetchDescriptor<ClientDocument>()) {
            retention.ids.insert(document.persistentModelID)
            if let client = document.client { retention.ids.insert(client.persistentModelID) }
        }
        for horse in horses {
            retention.clientLinks[horse.persistentModelID] = Set((horse.clients ?? []).map(\.persistentModelID))
                .intersection(retention.ids)
        }
        return retention
    }

    static func deleteAllData(in container: ModelContainer, retaining retention: Retention,
                              progress: ((Double) -> Void)? = nil, afterSave: (() throws -> Void)? = nil) throws {
        let scan = makeContext(container)
        let keep = retention.ids
        let owners: [any PersistentModel.Type] = [Horse.self, Client.self, FeedProduct.self]
        let children = BarnHubSchema.models.filter { type in !owners.contains { $0 == type } }
        func deletionGroups(_ types: [any PersistentModel.Type]) throws
            -> [(type: any PersistentModel.Type, ids: [PersistentIdentifier])] {
            try types.map { type in (type, try identifiers(type, in: scan).filter { !keep.contains($0) }) }
        }
        let childGroups = try deletionGroups(children)
        let ownerGroups = try deletionGroups(owners)
        let childCount = childGroups.reduce(0) { $0 + $1.ids.count }
        // Unlinking a child costs about as much as deleting it.
        let total = Double(max(1, 2 * childCount + ownerGroups.reduce(0) { $0 + $1.ids.count }))
        var done = 0
        func advance(_ count: Int) {
            done += count
            progress?(min(1, Double(done) / total))
        }

        try unlinkChildren(in: container, retaining: retention, progress: advance)
        for group in childGroups + ownerGroups {
            try delete(group.type, ids: group.ids, in: container, progress: advance, afterSave: afterSave)
        }
        progress?(1)
    }

    private static func makeContext(_ container: ModelContainer) -> ModelContext {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        return context
    }

    private static func identifiers<T: PersistentModel>(_: T.Type, in context: ModelContext) throws -> [PersistentIdentifier] {
        try context.fetchIdentifiers(FetchDescriptor<T>())
    }

    /// Takes every child that isn't kept out of its horse's, client's or feed
    /// product's lists, one assignment per list, saving every
    /// `deletesPerSave` children. `progress` is told how many were taken out.
    private static func unlinkChildren(in container: ModelContainer, retaining retention: Retention,
                                       progress: (Int) -> Void) throws {
        let keep = retention.ids
        var context = makeContext(container)
        var pending = 0
        func saveIfNeeded(force: Bool = false) throws {
            guard pending > 0, force || pending >= deletesPerSave else { return }
            try context.save()
            progress(pending)
            pending = 0
            context = makeContext(container)
        }
        func unlink<Owner: PersistentModel, Child: PersistentModel>(
            _ owner: Owner, _ list: ReferenceWritableKeyPath<Owner, [Child]?>
        ) {
            guard let current = owner[keyPath: list], !current.isEmpty else { return }
            let kept = current.filter { keep.contains($0.persistentModelID) }
            guard kept.count < current.count else { return }
            owner[keyPath: list] = kept
            pending += current.count - kept.count
        }
        // Owners are few, so fetching them unbatched is cheap (batched fetches
        // lose relationships before iOS 27, #69). Each is re-read in the
        // current context, since saving replaces it.
        for id in try identifiers(Horse.self, in: context) {
            guard let horse: Horse = context.existingModel(for: id) else { continue }
            unlink(horse, \.vetRecords)
            unlink(horse, \.farrierVisits)
            unlink(horse, \.dentistVisits)
            unlink(horse, \.reminders)
            unlink(horse, \.weightEntries)
            unlink(horse, \.lessons)
            unlink(horse, \.barnNotes)
            unlink(horse, \.documents)
            unlink(horse, \.feedPlanEntries)
            // A prior attempt may have added links between retained owners.
            if let baseline = retention.clientLinks[id], let clients = horse.clients {
                let kept = clients.filter { baseline.contains($0.persistentModelID) }
                if kept.count != clients.count {
                    horse.clients = kept
                    pending += clients.count - kept.count
                }
            }
            try saveIfNeeded()
        }
        for id in try identifiers(Client.self, in: context) {
            guard let client: Client = context.existingModel(for: id) else { continue }
            unlink(client, \.transactions)
            unlink(client, \.invoices)
            unlink(client, \.documents)
            unlink(client, \.lessons)
            try saveIfNeeded()
        }
        for id in try identifiers(FeedProduct.self, in: context) {
            guard let product: FeedProduct = context.existingModel(for: id) else { continue }
            unlink(product, \.planEntries)
            try saveIfNeeded()
        }
        try saveIfNeeded(force: true)
    }

    /// Deletes surviving records individually in a fresh context per batch
    /// so each delete syncs to iCloud and memory stays flat.
    private static func delete<T: PersistentModel>(_ type: T.Type, ids: [PersistentIdentifier], in container: ModelContainer,
                                                   progress: (Int) -> Void, afterSave: (() throws -> Void)?) throws {
        let size = min(deletesPerSave, 500)
        for start in stride(from: 0, to: ids.count, by: size) {
            let batch = Array(ids[start..<min(start + size, ids.count)])
            let context = makeContext(container)
            for row in try context.fetchExisting(type, ids: batch) { context.delete(row) }
            try context.save()
            try afterSave?()
            progress(batch.count)
        }
    }
}

extension CSVDataActor {
    /// Delete All Data off the main actor (see `RecordRemoval.deleteAllData`).
    func deleteAllData(keepDocuments: Bool, progress: CSVProgressHandler?) throws {
        try RecordRemoval.deleteAllData(in: modelContainer, keepDocuments: keepDocuments, progress: progress)
        BarnHubLogger.success("Deleted all data keepDocuments=\(keepDocuments)")
    }
}

/// Removing one client or horse. Transactions and lessons are also unlinked in
/// code, in the same save as the delete, rather than relying only on the
/// relationships' nullify rule.
extension RecordRemoval {
    /// Hides the client from the list; every invoice, transaction, lesson and
    /// document stays linked, so Reports and history are unchanged.
    @discardableResult
    static func deactivate(_ client: Client, in context: ModelContext) -> Bool {
        context.markInactive(client, active: \.isActive)
    }

    /// Deletes the client with its invoices and documents (they're only reachable
    /// through the client). Transactions and lessons are kept, without a client,
    /// so income stays in Reports.
    @discardableResult
    static func delete(_ client: Client, in context: ModelContext) -> Bool {
        var parents = ModelContext.AffectedParentIDs(for: [])
        let deleted = context.withRemovalWriter { writer in
            guard let client = try writer.storedModel(matching: client) else { return }
            // Read parents from the writer's copy: the caller's model may already be deleted elsewhere.
            parents = .init(for: [client])
            for transaction in client.transactions ?? [] { transaction.client = nil }
            for lesson in client.lessons ?? [] { lesson.client = nil }
            client.transactions = []
            client.lessons = []
            for invoice in client.invoices ?? [] { writer.delete(invoice) }
            for document in client.documents ?? [] { writer.delete(document) }
            writer.delete(client)
        }
        if deleted {
            context.refreshParents(parents)
        }
        return deleted
    }

    /// Hides the horse from the list; all of its records stay.
    @discardableResult
    static func markInactive(_ horse: Horse, in context: ModelContext) -> Bool {
        context.markInactive(horse, active: \.isActive)
    }

    /// Stages the history removal and current weight change for a single save.
    static func stageDeletion(of entry: WeightEntry, from horse: Horse, in context: ModelContext) {
        let remaining = (horse.weightEntries ?? []).filter { $0.persistentModelID != entry.persistentModelID }
        horse.weightEntries = remaining
        // Horse uses zero for an unset weight.
        horse.weight = remaining.reversed().max { $0.date < $1.date }?.weight ?? 0
        context.delete(entry)
    }

    /// Deletes the horse with its health records, reminders, weights, barn notes,
    /// documents and feed plan. Lessons carry client billing, so they're kept
    /// without a horse.
    @discardableResult
    static func delete(_ horse: Horse, in context: ModelContext) -> Bool {
        var parents = ModelContext.AffectedParentIDs(for: [])
        let deleted = context.withRemovalWriter { writer in
            guard let horse = try writer.storedModel(matching: horse) else { return }
            // Read parents from the writer's copy: the caller's model may already be deleted elsewhere.
            parents = .init(for: [horse])
            for lesson in horse.lessons ?? [] { lesson.horse = nil }
            horse.lessons = []
            writer.delete(horse)
        }
        if deleted {
            context.refreshParents(parents)
            PhotoDecodeCache.shared.removeAll()
        }
        return deleted
    }
}

extension ModelContext {
    /// True when `id` names a record that no longer exists: it was deleted on this
    /// device or another one while a form was editing it. Edit forms check this
    /// before saving so they never insert a replacement for a deleted record.
    /// A nil `id` (a new record) is never "deleted".
    func isDeletedRecord<T: PersistentModel>(_ id: PersistentIdentifier?, as _: T.Type) -> Bool {
        guard let id else { return false }
        let model: T? = existingModel(for: id)
        guard model != nil else { return true }
        // A loaded model outlives a delete saved by another context, so ask the store too.
        let descriptor = FetchDescriptor<T>(predicate: #Predicate { $0.persistentModelID == id })
        return (try? fetchCount(descriptor)) == 0
    }
}
