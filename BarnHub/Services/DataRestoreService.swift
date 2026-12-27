import CryptoKit
import Foundation
import SwiftData

/// Restores a "BarnHub Export" folder written by All Data: every CSV, plus the
/// photos, documents and invoice PDFs its `Photo` and `File` columns point at.
///
/// **Links.** The `ID`, `Horse ID`, `Client ID` and `Product ID` columns are
/// only meaningful inside one export, so the restore keeps a map from each
/// horse, client and feed product's export ID to the record it inserted (or
/// matched) and resolves links through it. Two same-named horses stay distinct.
/// Nothing is stored on the models, so this needs no schema change.
///
/// **Duplicates.** A row that matches a record already in the store is skipped
/// and the existing record is left unchanged (records that link to it are
/// attached to it). Horses and clients match as in the single-file import
/// (name, breed and birth date; full name and email), feed products on name
/// and brand; other records match on their owner's key plus the fields that
/// identify them (see `DataRestoreService.Restorer`). Each existing record can
/// be matched once, so restoring the same folder twice adds nothing, while an
/// export with two identical rows still restores both into an empty store.
/// When several existing owners share a key, rows that match one in every
/// field get it first; the other rows take what's left. Horses and feed
/// products that also match each other in every field are told apart by their
/// photos (#85). Documents and invoices must also hold the same file, since
/// several can be made with the same fields on one day (#174).
///
/// **Cancel and errors.** Rows are saved in batches (500 rows, or about 32 MB
/// of files) through a fresh `ModelContext` per batch, so photos and PDFs
/// don't pile up in memory. Every record the restore inserts, and every
/// horse/client link it adds between existing records, is remembered; on
/// cancel or any error those are taken out of their owners' lists in bulk,
/// deleted (restored owners last) and the links removed during an additive
/// restore. A replacement instead leaves cleanup to its durable replay journal.
enum DataRestoreService {
    struct Result: Sendable, Equatable {
        /// Records (and horse-client links) added.
        var imported = 0
        /// Rows that matched a record already in BarnHub.
        var duplicates = 0
        var skipReasons: [DataImportService.SkipReason: Int] = [:]
        /// Photos, documents and invoice PDFs read from the folder.
        var filesRestored = 0
        /// `Photo` / `File` paths that were missing, unsafe or oversized.
        var filesMissing = 0

        var skipped: Int { skipReasons.values.reduce(0, +) }
    }

    enum RestoreError: LocalizedError, Equatable {
        case notAnExport, incompleteExport

        var errorDescription: String? {
            if self == .incompleteExport {
                return appLocalized("The export is empty or incomplete. Nothing was deleted.", comment: "Replacement restore validation failed")
            }
            return appLocalized("This folder isn't a BarnHub All Data export. Choose the BarnHub Export folder that All Data saved.",
                         comment: "Restore All Data error: the picked folder has no All Data files")
        }
    }

    /// Files in the order they're read: owners before the records linking to them.
    static let order: [CSVExportKind] = [
        .horses, .clients, .feedProducts, .horseClients, .transactions,
        .vetRecords, .farrierVisits, .dentistVisits, .weightEntries, .feedPlan,
        .reminders, .lessons, .barnNotes, .supplies, .invoices, .horseDocuments, .clientDocuments,
    ]

    /// Accepts the export folder or its "BarnHub Export" subfolder. If a
    /// manifest exists without horses.csv, let verification report the damage.
    static func exportRoot(for folder: URL) throws -> URL {
        func isRealDirectory(_ url: URL) -> Bool {
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            return values?.isDirectory == true && values?.isSymbolicLink == false
        }
        guard isRealDirectory(folder) else { throw RestoreError.notAnExport }
        let nested = folder.appendingPathComponent(CSVDataActor.allDataFolderName, isDirectory: true)
        let candidates = isRealDirectory(nested) ? [folder, nested] : [folder]
        for candidate in candidates {
            let url = candidate.appendingPathComponent("\(CSVExportKind.horses.rawValue).csv")
            guard try isPresent(url) else { continue }
            _ = try regularFileValues(at: url, in: candidate)
            let header = try FileCoordination.read(url) { resolved in
                _ = try regularFileValues(at: resolved, in: candidate)
                return try CSVReader(url: resolved).nextRow()
            }
            if header?.first?.trimmingCharacters(in: .whitespaces).lowercased() == "id" { return candidate }
        }
        for candidate in candidates where try isPresent(candidate.appendingPathComponent(AllDataManifest.fileName)) {
            return candidate
        }
        throw RestoreError.notAnExport
    }

    /// Only a missing path is optional in a legacy export. Provider, permission
    /// and other filesystem failures must reach the restore's rollback.
    private static func isPresent(_ url: URL) throws -> Bool {
        do {
            _ = try url.resourceValues(forKeys: [.isSymbolicLinkKey])
            return true
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return false
        }
    }

    private static func regularFileValues(at url: URL, in root: URL) throws -> URLResourceValues {
        guard isContained(url, in: root) else { throw ReplacementRestore.Error.invalidBundle }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink == false else {
            throw ReplacementRestore.Error.invalidBundle
        }
        return values
    }

    /// Check the staged rows with the real decoder before publishing the
    /// recovery journal. A valid checksum alone cannot detect skipped rows.
    /// The trial store lives in memory and attachments are only opened, so
    /// this needs no disk space and doesn't read photos or PDFs (#188).
    static func validateReplacement(in staged: URL, options: CSVOptions) throws {
        let config = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: BarnHubSchema.schema, configurations: config)
        let trial = Restorer(root: staged, container: container, options: options, replacement: true, validateOnly: true)
        let result = try trial.run(progress: nil, step: nil)
        guard result.imported > 0, result.skipped == 0, result.filesMissing == 0 else {
            throw RestoreError.incompleteExport
        }
        try Task.checkCancellation()
    }

    private static func relativeFile(_ path: String, in root: URL) -> URL? {
        let components = path.split(separator: "/")
        guard !path.hasPrefix("/"), !components.contains(where: { $0 == ".." || $0 == "." }) else { return nil }
        return root.appendingPathComponent(path)
    }

    private static func isContained(_ url: URL, in root: URL) -> Bool {
        url.resolvingSymlinksInPath().path.hasPrefix(root.resolvingSymlinksInPath().path + "/")
    }

    // MARK: - Restorer

    /// One restore run. Not thread-safe: create and use it on one actor.
    final class Restorer {
        private static let bytesPerSave = 32 * 1024 * 1024

        /// Rows per save (`CSVOptions.batchSize`, 500 by default).
        private let rowsPerSave: Int
        private let replacement: Bool
        /// Attachments are checked but not read, so restored records have no
        /// photos or files. Only for a trial run into a throwaway store.
        private let validateOnly: Bool
        private let afterSave: (() throws -> Void)?
        private let makeReader: (URL) throws -> CSVReader

        private let root: URL
        private let container: ModelContainer
        private let dates: CSVDateCodec
        private let numbers: CSVAmountParser
        private var context: ModelContext
        private(set) var result = Result()

        /// Track the permanent IDs per entity, so rollback can fetch live
        /// records in batches without retaining a closure for every row.
        private struct InsertedGroup {
            let type: any PersistentModel.Type
            let isOwner: Bool
            var ids: [PersistentIdentifier] = []
        }

        private var unsaved: [(model: any PersistentModel, exportID: String?)] = []
        private var pendingBytes = 0
        private var inserted: [ObjectIdentifier: InsertedGroup] = [:]
        private var insertedOwners: Set<PersistentIdentifier> = []
        /// Children inserted into `context` but not saved yet, with the owner
        /// list each one goes into.
        private var unsavedLinks: [(key: LinkKey, child: any PersistentModel)] = []
        /// Saved children not in their owner's list yet. They're added in one
        /// go per owner once their file is read (see `link`).
        private var unlinked: [LinkKey: LinkGroup] = [:]
        /// Saved children this restore added to owners' lists, so the undo can
        /// take them out in one go per owner.
        private var linked: [LinkKey: LinkGroup] = [:]
        /// Horse/client links added between records that existed before.
        private var addedLinks: [(horse: PersistentIdentifier, client: PersistentIdentifier)] = []
        /// Export ID ("horse-3") to the record it was restored as or matched to.
        private var owners: [String: PersistentIdentifier] = [:]
        /// Export ID to the owner's duplicate key, from the export's own row.
        private var ownerKeys: [String: String] = [:]

        init(root: URL, container: ModelContainer, options: CSVOptions, replacement: Bool = false,
             validateOnly: Bool = false,
             makeReader: @escaping (URL) throws -> CSVReader = CSVReader.init(url:),
             afterSave: (() throws -> Void)? = nil) {
            self.root = root
            self.container = container
            self.replacement = replacement
            self.validateOnly = validateOnly
            self.afterSave = afterSave
            self.makeReader = makeReader
            dates = CSVDateCodec(options: options)
            numbers = CSVAmountParser(options: options)
            rowsPerSave = max(1, options.batchSize)
            context = Self.makeContext(container)
        }

        private static func makeContext(_ container: ModelContainer) -> ModelContext {
            let context = ModelContext(container)
            context.autosaveEnabled = false
            return context
        }

        /// Restores every file in `order`. An additive restore undoes its
        /// insertions on cancel or error before rethrowing.
        func run(progress: CSVProgressHandler?, step: CSVStepHandler?) throws -> Result {
            let kinds = DataRestoreService.order
            // Files with photos or documents take longer, as in the export.
            let weights = kinds.map { kind in DataExportService.bundleExtras(for: kind).contains { $0 == "Photo" || $0 == "File" } ? 4.0 : 1.0 }
            let total = weights.reduce(0, +)
            var done = 0.0
            do {
                for (i, kind) in kinds.enumerated() {
                    try Task.checkCancellation()
                    step?(i + 1, kinds.count, kind)
                    let base = done
                    try restore(kind) { fraction in progress?((base + fraction * weights[i]) / total) }
                    done += weights[i]
                }
                try save()
            } catch {
                if !replacement { undo() }
                throw error
            }
            progress?(1)
            BarnHubLogger.success("Restored All Data imported=\(result.imported) duplicates=\(result.duplicates) skipped=\(result.skipped) files=\(result.filesRestored) missingFiles=\(result.filesMissing)")
            return result
        }

        // MARK: Rows

        private enum Outcome {
            case inserted, duplicate, skipped(DataImportService.SkipReason)
        }

        /// Reads `kind`'s file row by row (a missing file restores nothing),
        /// then saves, so the next file can link to these records.
        private func each(_ kind: CSVExportKind, progress: (Double) -> Void,
                          _ body: (DataImportService.Row) throws -> Outcome) throws {
            let read: Void? = try open(kind) { reader, header in
                let columns = DataImportService.columnIndex(header)
                let preserveWhitespace = header == DataExportService.bundleHeader(for: kind)
                    || header == DataExportService.header(for: kind)
                var rowNumber = 0
                while let fields = try reader.nextRow() {
                    try Task.checkCancellation()
                    rowNumber += 1
                    let outcome: Outcome = try autoreleasepool {
                        if DataImportService.isMalformed(fields, header: header, reader: reader) { return .skipped(.malformedRow) }
                        return try body(DataImportService.Row(fields: fields, columns: columns, preserveWhitespace: preserveWhitespace))
                    }
                    switch outcome {
                    case .inserted: result.imported += 1
                    case .duplicate: result.duplicates += 1
                    case .skipped(let reason): result.skipReasons[reason, default: 0] += 1
                    }
                    if unsaved.count >= rowsPerSave || pendingBytes >= Self.bytesPerSave { try save() }
                    if rowNumber % 50 == 0 { progress(reader.fractionRead) }
                }
            }
            guard read != nil else { return }
            try save()
            try linkSaved()
            progress(1)
        }

        /// Runs the row consumer under coordination after reading the header.
        /// A missing or empty CSV has no rows to consume.
        private func open<T>(_ kind: CSVExportKind, _ body: (CSVReader, [String]) throws -> T) throws -> T? {
            let url = root.appendingPathComponent("\(kind.rawValue).csv")
            guard try DataRestoreService.isPresent(url) else {
                // A kind added after v1 may be absent from an older export.
                if replacement, AllDataManifest.v1Columns[kind] != nil { throw ReplacementRestore.Error.invalidBundle }
                BarnHubLogger.warning("Restore: no \(kind.rawValue).csv in folder")
                return nil
            }
            _ = try DataRestoreService.regularFileValues(at: url, in: root)
            return try FileCoordination.read(url) { resolved in
                _ = try DataRestoreService.regularFileValues(at: resolved, in: root)
                let reader = try makeReader(resolved)
                guard let header = try reader.nextRow() else { return nil }
                return try body(reader, header)
            }
        }

        /// The duplicate key and signature of every well-formed row in an
        /// owner file, read ahead of the restore so that rows matching an
        /// existing record exactly can claim it first (#81). Photos are read
        /// only for rows matching existing twins (see `tieBroken`).
        private func rowSignatures(_ kind: CSVExportKind, twins: Set<String> = [],
                                   _ describe: (DataImportService.Row) throws -> (key: String, signature: String)?) throws
            -> [(key: String, signature: String)] {
            try open(kind) { reader, header in
                let columns = DataImportService.columnIndex(header)
                let preserveWhitespace = header == DataExportService.bundleHeader(for: kind)
                    || header == DataExportService.header(for: kind)
                var rows: [(key: String, signature: String)] = []
                while let fields = try reader.nextRow() {
                    try Task.checkCancellation()
                    guard !DataImportService.isMalformed(fields, header: header, reader: reader) else { continue }
                    let row = DataImportService.Row(fields: fields, columns: columns, preserveWhitespace: preserveWhitespace)
                    if let described = try describe(row) {
                        rows.append((described.key, try tieBroken(described.signature, key: described.key, row: row, twins: twins)))
                    }
                }
                return rows
            } ?? []
        }

        private func insert<T: PersistentModel>(_ model: T, exportID: String? = nil, bytes: Int = 0) {
            context.insert(model)
            unsaved.append((model, exportID))
            pendingBytes += bytes
        }

        /// Which owner, and which of its lists, a child goes into.
        private struct LinkKey: Hashable {
            let owner: PersistentIdentifier
            let list: AnyKeyPath
        }

        /// Saved children of one owner's list, and how to add them to it or
        /// take them out of it in a given context.
        private struct LinkGroup {
            var children: [PersistentIdentifier] = []
            let attach: (ModelContext, [PersistentIdentifier]) throws -> Void
            let detach: (ModelContext, Set<PersistentIdentifier>) -> Void
        }

        /// Links `child` to `owner` through the owner's `list` once the
        /// child's file has been read. Setting the child's to-one side makes
        /// SwiftData update the owner's whole list on every row, and so does
        /// appending each batch, so thousands of rows for one horse got slower
        /// with every row (#77). One append per owner and file doesn't.
        private func link<Owner: PersistentModel, Child: PersistentModel>(
            _ child: Child, to owner: Owner?, _ list: ReferenceWritableKeyPath<Owner, [Child]?>
        ) {
            guard let owner else { return }
            // Owners come from earlier files, so their IDs are permanent.
            let ownerID = owner.persistentModelID
            let key = LinkKey(owner: ownerID, list: list)
            if unlinked[key] == nil {
                unlinked[key] = LinkGroup(
                    attach: { context, ids in
                        guard let owner: Owner = try context.fetchExistingModel(for: ownerID) else { return }
                        let children = try stride(from: 0, to: ids.count, by: 500).flatMap { start in
                            try context.fetchExisting(Child.self, ids: Array(ids[start..<min(start + 500, ids.count)]))
                        }
                        guard !children.isEmpty else { return }
                        owner[keyPath: list] = (owner[keyPath: list] ?? []) + children
                    },
                    detach: { context, ids in
                        guard let owner: Owner = context.existingModel(for: ownerID) else { return }
                        owner[keyPath: list] = (owner[keyPath: list] ?? []).filter { !ids.contains($0.persistentModelID) }
                    }
                )
            }
            unsavedLinks.append((key, child))
        }

        /// Adds the file's saved children to their owners' lists, one owner
        /// (and save) at a time.
        private func linkSaved() throws {
            for (key, group) in unlinked where !group.children.isEmpty {
                let linking = Self.makeContext(container)
                try group.attach(linking, group.children)
                try linking.save()
                try afterSave?()
                linked[key, default: LinkGroup(attach: group.attach, detach: group.detach)].children += group.children
            }
            unlinked.removeAll()
        }

        /// Saves the batch, records the inserted records' permanent IDs, and
        /// starts a fresh context so saved photos and PDFs can be released.
        private func save() throws {
            guard context.hasChanges else { return }
            try context.save()
            try afterSave?()
            for (model, exportID) in unsaved {
                let id = model.persistentModelID
                let type = Swift.type(of: model)
                inserted[ObjectIdentifier(type), default: InsertedGroup(type: type, isOwner: exportID != nil)].ids.append(id)
                if let exportID {
                    owners[exportID] = id
                    insertedOwners.insert(id)
                }
            }
            for (key, child) in unsavedLinks { unlinked[key]?.children.append(child.persistentModelID) }
            unsaved.removeAll()
            unsavedLinks.removeAll()
            pendingBytes = 0
            context = Self.makeContext(container)
        }

        /// Deletes what this restore saved and removes the links it added.
        /// Deleting a child while its owner still lists it makes SwiftData
        /// rewrite the owner's whole list for each row, and a cascade from an
        /// owner with tens of thousands of children is just as slow (#77).
        /// So every record this restore linked is first taken out of its
        /// owner's list in one go per owner, then the records are deleted
        /// with no owner left to update, and the restored horses, clients and
        /// feed products, now without history, go last.
        private func undo() {
            context.rollback()
            unsavedLinks.removeAll()
            unlinked.removeAll()
            var cleanup = Self.makeContext(container)
            do {
                for link in addedLinks {
                    guard let horse: Horse = cleanup.existingModel(for: link.horse) else { continue }
                    horse.clients?.removeAll { $0.persistentModelID == link.client }
                }
                for group in linked.values {
                    group.detach(cleanup, Set(group.children))
                    try cleanup.save()
                    cleanup = Self.makeContext(container)
                }
                if cleanup.hasChanges { try cleanup.save() }
                for ownersLast in [false, true] {
                    for group in inserted.values where group.isOwner == ownersLast {
                        try deleteInserted(group.type, ids: group.ids)
                    }
                }
                let count = inserted.values.reduce(0) { $0 + $1.ids.count }
                BarnHubLogger.info("Restore rolled back records=\(count) links=\(addedLinks.count)")
            } catch {
                BarnHubLogger.error("Restore rollback failed \(BarnHubLogger.errorSummary(error))")
            }
            inserted.removeAll()
            addedLinks.removeAll()
            linked.removeAll()
        }

        /// An owner may already have cascaded a deletion. Fetch only surviving
        /// IDs, then delete models individually so CloudKit sees each deletion.
        private func deleteInserted<T: PersistentModel>(_ type: T.Type, ids: [PersistentIdentifier]) throws {
            let size = min(rowsPerSave, 500)
            for start in stride(from: 0, to: ids.count, by: size) {
                let batch = Array(ids[start..<min(start + size, ids.count)])
                let cleanup = Self.makeContext(container)
                for row in try cleanup.fetchExisting(type, ids: batch) { cleanup.delete(row) }
                try cleanup.save()
            }
        }

        // MARK: Lookups

        private func owner<T: PersistentModel>(_ exportID: String?, as _: T.Type) throws -> T? {
            guard let exportID, let id = owners[exportID] else { return nil }
            return try context.fetchExistingModel(for: id)
        }

        private func ownerKey(_ exportID: String?) -> String {
            exportID.flatMap { ownerKeys[$0] } ?? ""
        }

        private func key(_ parts: String...) -> String {
            parts.map { $0.lowercased() }.joined(separator: "\u{1F}")
        }

        private func day(_ date: Date?) -> String { date.map(dates.string(from:)) ?? "" }
        private func number(_ value: Double) -> String { CSVWriter.number(value) }

        private func horseKey(_ horse: Horse?) -> String {
            guard let horse else { return "" }
            return DataImportService.horseKey(name: horse.name, breed: horse.breed, day: day(horse.dateOfBirth))
        }

        private func clientKey(_ client: Client?) -> String {
            guard let client else { return "" }
            return DataImportService.clientKey(firstName: client.firstName, lastName: client.lastName, email: client.email)
        }

        private func productKey(name: String, brand: String) -> String { key(name, brand) }

        /// Every exported field, to tell apart existing records that share a
        /// duplicate key (two Jane Does with one email but different phones).
        private func signature(_ horse: Horse) -> String {
            key(horse.name, horse.breed, day(horse.dateOfBirth), horse.colorMarkings, number(horse.weight),
                number(horse.purchasePrice), horse.stallNumber, horse.medicalNotes, horse.feedingSchedule,
                "\(horse.isActive)", horse.genderRaw)
        }

        private func signature(_ client: Client) -> String {
            key(client.firstName, client.lastName, client.email, client.phone, client.emergencyContact,
                client.emergencyPhone, client.notes, "\(client.isActive)")
        }

        private func signature(_ product: FeedProduct) -> String {
            key(product.name, product.brand, product.defaultUnitRaw, product.notes)
        }

        /// Unclaimed existing records.
        private struct Candidates {
            /// By duplicate key, each with its signature.
            var byKey: [String: [(id: PersistentIdentifier, signature: String)]] = [:]
            /// Records set aside for the file's rows that match them exactly,
            /// by duplicate key and signature (see `reserveExactMatches`).
            var exact: [String: [PersistentIdentifier]] = [:]
            /// Duplicate key plus signature shared by two or more records,
            /// whose signatures then also carry their photo's fingerprint.
            var twins: Set<String> = []
            /// Fingerprints of existing records' files, filled in as compared.
            var files: [PersistentIdentifier: String] = [:]
        }

        /// Existing records of `T` grouped by duplicate key, read through a
        /// throwaway context (unbatched: batched fetches lose relationships
        /// before iOS 27, #69). Records sharing a key and signature (twins)
        /// get `photo`'s fingerprint added to their signature; no other
        /// record's photo is read.
        private func existingRecords<T: PersistentModel>(_: T.Type, signature: (T) -> String = { _ in "" },
                                                         photo: ((T) -> Data?)? = nil,
                                                         _ keyOf: (T) -> String) throws -> Candidates {
            let scratch = ModelContext(container)
            var map = Candidates()
            var models: [String: [T]] = [:]
            for model in try scratch.fetch(FetchDescriptor<T>()) {
                let key = keyOf(model)
                map.byKey[key, default: []].append((model.persistentModelID, signature(model)))
                if photo != nil { models[key, default: []].append(model) }
            }
            guard let photo else { return map }
            for (key, candidates) in map.byKey where candidates.count > 1 {
                var counts: [String: Int] = [:]
                for candidate in candidates { counts[candidate.signature, default: 0] += 1 }
                let shared = Set(counts.filter { $0.value > 1 }.keys)
                guard !shared.isEmpty, let group = models[key] else { continue }
                for signature in shared { map.twins.insert(self.key(key, signature)) }
                map.byKey[key] = zip(candidates, group).map { candidate, model in
                    guard shared.contains(candidate.signature) else { return candidate }
                    return (candidate.id, self.key(candidate.signature, fingerprint(photo(model))))
                }
            }
            return map
        }

        /// SHA-256 of a photo, or "" for none.
        private func fingerprint(_ data: Data?) -> String {
            guard let data else { return "" }
            return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }

        /// `signature`, plus the fingerprint of the row's `Photo` file when
        /// existing twins share its key and signature (#85). The file is read
        /// without counting it as restored; a missing file counts as no photo.
        private func tieBroken(_ signature: String, key: String, row: DataImportService.Row, twins: Set<String>) throws -> String {
            guard twins.contains(self.key(key, signature)) else { return signature }
            let data = try attachment(row, "photo")
            return self.key(signature, fingerprint(data))
        }

        /// Sets aside, for each of `rows` in file order, an existing record
        /// with the same key and signature. Claiming row by row let an earlier
        /// row with no exact match take the record a later row matches
        /// exactly, so twin clients were matched crosswise (#81).
        private func reserveExactMatches(_ rows: [(key: String, signature: String)], in map: inout Candidates) {
            for row in rows {
                guard var candidates = map.byKey[row.key],
                      let index = candidates.firstIndex(where: { $0.signature == row.signature }) else { continue }
                map.exact[key(row.key, row.signature), default: []].append(candidates.remove(at: index).id)
                map.byKey[row.key] = candidates
            }
        }

        /// Takes the existing record set aside for a row with `key` and
        /// `signature`, or else any remaining one with `key`. Each existing
        /// record is matched at most once.
        private func claim(_ key: String, signature: String = "", in map: inout Candidates) -> PersistentIdentifier? {
            let exactKey = self.key(key, signature)
            if var reserved = map.exact[exactKey], !reserved.isEmpty {
                let id = reserved.removeFirst()
                map.exact[exactKey] = reserved
                return id
            }
            guard var candidates = map.byKey[key], !candidates.isEmpty else { return nil }
            let id = candidates.removeFirst().id
            map.byKey[key] = candidates
            return id
        }

        /// Takes an unclaimed existing record with `key` whose `data` is the
        /// row's `File`. Photos and scans taken on one day, or an invoice
        /// generated again, differ only in their file (#174). Files are read
        /// only when `key` matches, each existing one once. A listed file that
        /// can't be found matches nothing, so it's still reported missing.
        private func claimFile<T: PersistentModel>(_ key: String, row: DataImportService.Row,
                                                   _ data: KeyPath<T, Data?>, in map: inout Candidates) throws -> Bool {
            guard let candidates = map.byKey[key], !candidates.isEmpty else { return false }
            // The export writes no file for an empty blob, so it counts as none.
            func fileFingerprint(_ data: Data?) -> String { fingerprint(data?.isEmpty == true ? nil : data) }
            var wanted = ""
            if row.text("file") != nil {
                guard let incoming = try attachment(row, "file") else { return false }
                wanted = fileFingerprint(incoming)
            }
            for (index, candidate) in candidates.enumerated() {
                let stored: String
                if let known = map.files[candidate.id] {
                    stored = known
                } else {
                    // A context per record, so compared blobs don't pile up.
                    guard let hashed: String = autoreleasepool(invoking: {
                        let model: T? = ModelContext(container).existingModel(for: candidate.id)
                        return model.map { fileFingerprint($0[keyPath: data]) }
                    }) else { continue }
                    stored = hashed
                    map.files[candidate.id] = hashed
                }
                if stored == wanted {
                    map.byKey[key]?.remove(at: index)
                    return true
                }
            }
            return false
        }

        // MARK: Values

        private struct Skip: Error { let reason: DataImportService.SkipReason }

        private func parseDate(_ row: DataImportService.Row, _ names: String...) throws -> Date? {
            for name in names {
                guard let raw = row.text(name) else { continue }
                guard let parsed = dates.date(from: raw) else { throw Skip(reason: .invalidDate) }
                return parsed
            }
            return nil
        }

        /// A day column plus its "HH:mm" time column, in the export's time zone.
        private func dateTime(_ row: DataImportService.Row, day dayColumn: String, time timeColumn: String) throws -> Date? {
            guard let day = try parseDate(row, dayColumn) else { return nil }
            let parts = (row.text(timeColumn) ?? "").split(separator: ":").compactMap { Int($0) }
            guard parts.count == 2, (0..<24).contains(parts[0]), (0..<60).contains(parts[1]) else { return day }
            return dates.calendar.date(bySettingHour: parts[0], minute: parts[1], second: 0, of: day) ?? day
        }

        private func double(_ row: DataImportService.Row, _ name: String) throws -> Double? {
            guard let raw = row.text(name) else { return nil }
            guard let value = numbers.parse(raw) else { throw Skip(reason: .invalidAmount) }
            return value
        }

        /// Reads a `Photo` / `File` path relative to the folder. Blank paths are
        /// "no file"; missing, unsafe or oversized files are counted.
        /// A validation run counts the same way but returns no data.
        private func file(_ row: DataImportService.Row, _ column: String) throws -> Data? {
            guard row.text(column) != nil else { return nil }
            if validateOnly {
                guard let url = try attachmentURL(row, column), try isReadableFile(url) else {
                    result.filesMissing += 1
                    return nil
                }
                result.filesRestored += 1
                return nil
            }
            guard let data = try attachment(row, column) else {
                result.filesMissing += 1
                return nil
            }
            result.filesRestored += 1
            return data
        }

        private func attachment(_ row: DataImportService.Row, _ column: String) throws -> Data? {
            guard let url = try attachmentURL(row, column) else { return nil }
            return try contents(of: url)
        }

        private func attachmentURL(_ row: DataImportService.Row, _ column: String) throws -> URL? {
            guard let path = row.text(column),
                  let url = DataRestoreService.relativeFile(path, in: root),
                  try DataRestoreService.isPresent(url),
                  DataRestoreService.isContained(url, in: root) else { return nil }
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard values.isRegularFile == true, values.isSymbolicLink == false,
                  let size = values.fileSize, size <= DocumentImport.maxFileSize else { return nil }
            return url
        }

        private func contents(of url: URL) throws -> Data? {
            try FileCoordination.read(url) { resolved -> Data? in
                let limit = DocumentImport.maxFileSize
                guard DataRestoreService.isContained(resolved, in: root) else { return nil }
                let values = try resolved.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                guard values.isRegularFile == true, values.isSymbolicLink == false,
                      let size = values.fileSize, size <= limit else { return nil }
                let file: RegularInputFile
                do {
                    file = try RegularInputFile(url: resolved)
                } catch CSVReaderError.notRegularFile {
                    return nil
                } catch let error as POSIXError where error.code == .ELOOP {
                    return nil
                }
                let handle = file.handle
                defer { try? handle.close() }
                guard file.size <= limit else { return nil }
                var data = Data()
                // The file may have grown since its size was checked.
                while data.count <= limit {
                    let count = min(256 * 1024, limit + 1 - data.count)
                    guard let chunk = try handle.read(upToCount: count), !chunk.isEmpty else { return data }
                    data.append(chunk)
                }
                return nil
            }
        }

        /// A regular file within the size limit, not a link, that can be opened;
        /// its bytes stay unread.
        private func isReadableFile(_ url: URL) throws -> Bool {
            try FileCoordination.read(url) { resolved in
                let limit = DocumentImport.maxFileSize
                guard DataRestoreService.isContained(resolved, in: root) else { return false }
                let values = try resolved.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                guard values.isRegularFile == true, values.isSymbolicLink == false,
                      let size = values.fileSize, size <= limit else { return false }
                let file: RegularInputFile
                do {
                    file = try RegularInputFile(url: resolved)
                } catch CSVReaderError.notRegularFile {
                    return false
                } catch let error as POSIXError where error.code == .ELOOP {
                    return false
                }
                defer { try? file.handle.close() }
                return file.size <= limit
            }
        }

        /// Runs `body`, turning a thrown `Skip` into a skipped row.
        private func parsing(_ body: () throws -> Outcome) throws -> Outcome {
            do {
                return try body()
            } catch let skip as Skip {
                return .skipped(skip.reason)
            }
        }

        // MARK: Kinds

        private func restore(_ kind: CSVExportKind, progress: (Double) -> Void) throws {
            switch kind {
            case .horses: try restoreHorses(progress)
            case .clients: try restoreClients(progress)
            case .feedProducts: try restoreFeedProducts(progress)
            case .horseClients: try restoreHorseClients(progress)
            case .transactions: try restoreTransactions(progress)
            case .vetRecords: try restoreVetRecords(progress)
            case .farrierVisits: try restoreFarrierVisits(progress)
            case .dentistVisits: try restoreDentistVisits(progress)
            case .weightEntries: try restoreWeightEntries(progress)
            case .feedPlan: try restoreFeedPlan(progress)
            case .reminders: try restoreReminders(progress)
            case .lessons: try restoreLessons(progress)
            case .barnNotes: try restoreBarnNotes(progress)
            case .supplies: try restoreSupplies(progress)
            case .invoices: try restoreInvoices(progress)
            case .horseDocuments: try restoreHorseDocuments(progress)
            case .clientDocuments: try restoreClientDocuments(progress)
            }
        }

        /// The photo as exported, plus the inline thumbnail made from it the
        /// way the app does when a photo is set (`ImageProcessing.processPhoto`).
        private func photo(_ row: DataImportService.Row) throws -> (photo: Data, thumbnail: Data?)? {
            guard let data = try file(row, "photo") else { return nil }
            return (data, ImageProcessing.thumbnailJPEG(from: data))
        }

        private func restoreHorses(_ progress: (Double) -> Void) throws {
            var existing = try existingRecords(Horse.self, signature: signature, photo: { $0.photoData }, horseKey)
            let genders = DataImportService.horseGenderLookup()
            func parse(_ row: DataImportService.Row) -> Swift.Result<Horse, DataImportService.SkipReason> {
                DataImportService.parseHorse(row, dates: dates, numbers: numbers, genders: genders).map { $0.makeHorse() }
            }
            reserveExactMatches(try rowSignatures(.horses, twins: existing.twins) { row in
                guard case .success(let horse) = parse(row) else { return nil }
                return (horseKey(horse), signature(horse))
            }, in: &existing)
            try each(.horses, progress: progress) { row in
                let horse: Horse
                switch parse(row) {
                case .success(let parsed): horse = parsed
                case .failure(let reason): return .skipped(reason)
                }
                let id = row.text("id")
                let key = horseKey(horse)
                if let id { ownerKeys[id] = key }
                let exact = try tieBroken(signature(horse), key: key, row: row, twins: existing.twins)
                if let match = claim(key, signature: exact, in: &existing) {
                    if let id { owners[id] = match }
                    return .duplicate
                }
                let picture = try photo(row)
                horse.photoData = picture?.photo
                horse.thumbnailData = picture?.thumbnail
                insert(horse, exportID: id, bytes: picture?.photo.count ?? 0)
                return .inserted
            }
        }

        private func restoreClients(_ progress: (Double) -> Void) throws {
            var existing = try existingRecords(Client.self, signature: signature, clientKey)
            reserveExactMatches(try rowSignatures(.clients) { row in
                guard case .success(let fields) = DataImportService.parseClient(row, hasFirstNameColumn: true) else { return nil }
                return (fields.key, signature(fields.makeClient()))
            }, in: &existing)
            try each(.clients, progress: progress) { row in
                let fields: DataImportService.ClientFields
                switch DataImportService.parseClient(row, hasFirstNameColumn: true) {
                case .success(let parsed): fields = parsed
                case .failure(let reason): return .skipped(reason)
                }
                let id = row.text("id")
                let client = fields.makeClient()
                if let id { ownerKeys[id] = fields.key }
                if let match = claim(fields.key, signature: signature(client), in: &existing) {
                    if let id { owners[id] = match }
                    return .duplicate
                }
                insert(client, exportID: id)
                return .inserted
            }
        }

        private func restoreFeedProducts(_ progress: (Double) -> Void) throws {
            var existing = try existingRecords(FeedProduct.self, signature: signature, photo: { $0.photoData }) {
                productKey(name: $0.name, brand: $0.brand)
            }
            func parse(_ row: DataImportService.Row) -> FeedProduct? {
                guard let name = row.text("name") else { return nil }
                let product = FeedProduct(name: name, brand: row.text("brand") ?? "", notes: row.text("notes") ?? "")
                if let unit = row.text("default unit") { product.defaultUnitRaw = unit }
                return product
            }
            reserveExactMatches(try rowSignatures(.feedProducts, twins: existing.twins) { row in
                parse(row).map { (productKey(name: $0.name, brand: $0.brand), signature($0)) }
            }, in: &existing)
            try each(.feedProducts, progress: progress) { row in
                guard let product = parse(row) else { return .skipped(.missingName) }
                let id = row.text("id")
                let key = productKey(name: product.name, brand: product.brand)
                if let id { ownerKeys[id] = key }
                let exact = try tieBroken(signature(product), key: key, row: row, twins: existing.twins)
                if let match = claim(key, signature: exact, in: &existing) {
                    if let id { owners[id] = match }
                    return .duplicate
                }
                let picture = try photo(row)
                product.photoData = picture?.photo
                product.thumbnailData = picture?.thumbnail
                insert(product, exportID: id, bytes: picture?.photo.count ?? 0)
                return .inserted
            }
        }

        private func restoreHorseClients(_ progress: (Double) -> Void) throws {
            // Links match on the horse's and client's duplicate keys like other
            // records, so a restore that matched twin horses the other way round
            // still finds the link already there.
            var existing: [String: Int] = [:]
            let scratch = ModelContext(container)
            for horse in try scratch.fetch(FetchDescriptor<Horse>()) {
                for client in horse.clients ?? [] { existing[key(horseKey(horse), clientKey(client)), default: 0] += 1 }
            }
            func linked(_ horse: Horse, _ client: Client) -> Bool {
                (horse.clients ?? []).contains { $0.persistentModelID == client.persistentModelID }
            }
            // Rows whose horse and client are already linked use up their key
            // first, so an earlier row for a twin can't take it and leave its
            // own link out (#81).
            for row in try rowSignatures(.horseClients, { row in
                let horseID = row.text("horse id"), clientID = row.text("client id")
                guard let horse = try owner(horseID, as: Horse.self), let client = try owner(clientID, as: Client.self),
                      linked(horse, client) else { return nil }
                return (key(ownerKey(horseID), ownerKey(clientID)), "")
            }) {
                existing[row.key] = max(0, (existing[row.key] ?? 0) - 1)
            }
            try each(.horseClients, progress: progress) { row in
                let horseExportID = row.text("horse id")
                let clientExportID = row.text("client id")
                guard let horse = try owner(horseExportID, as: Horse.self),
                      let client = try owner(clientExportID, as: Client.self) else { return .skipped(.unknownLink) }
                if linked(horse, client) { return .duplicate }
                let linkKey = key(ownerKey(horseExportID), ownerKey(clientExportID))
                if let count = existing[linkKey], count > 0 {
                    existing[linkKey] = count - 1
                    return .duplicate
                }
                horse.clients = (horse.clients ?? []) + [client]
                if !insertedOwners.contains(horse.persistentModelID), !insertedOwners.contains(client.persistentModelID) {
                    addedLinks.append((horse.persistentModelID, client.persistentModelID))
                }
                return .inserted
            }
        }

        private func restoreTransactions(_ progress: (Double) -> Void) throws {
            func txnKey(day: String, type: TransactionType, category: TransactionCategory, amount: Double, memo: String, client: String) -> String {
                key(day, type.rawValue, category.rawValue, DataImportService.centsKey(amount), memo, client)
            }
            var existing = try existingRecords(Transaction.self) {
                txnKey(day: day($0.date), type: $0.type, category: $0.category, amount: $0.amount, memo: $0.memo, client: clientKey($0.client))
            }
            try each(.transactions, progress: progress) { row in
                let fields: DataImportService.TransactionFields
                switch DataImportService.parseTransaction(row, dates: dates, numbers: numbers, allowZeroAmount: true) {
                case .success(let parsed): fields = parsed
                case .failure(let reason): return .skipped(reason)
                }
                let clientID = row.text("client id")
                let key = txnKey(day: day(fields.date), type: fields.type, category: fields.category,
                                 amount: fields.amount, memo: fields.memo, client: ownerKey(clientID))
                if claim(key, in: &existing) != nil { return .duplicate }
                let txn = fields.makeTransaction()
                insert(txn)
                try link(txn, to: owner(clientID, as: Client.self), \.transactions)
                return .inserted
            }
        }

        private func restoreVetRecords(_ progress: (Double) -> Void) throws {
            var existing = try existingRecords(VetRecord.self) { key(day($0.date), horseKey($0.horse), $0.vetName, $0.descriptionText) }
            try each(.vetRecords, progress: progress) { row in
                try parsing {
                    let date = try parseDate(row, "date") ?? .now
                    let horseID = row.text("horse id")
                    let vet = row.text("vet") ?? ""
                    let description = row.text("description") ?? ""
                    if claim(key(day(date), ownerKey(horseID), vet, description), in: &existing) != nil { return .duplicate }
                    let record = VetRecord(date: date, vetName: vet, descriptionText: description,
                                           cost: try double(row, "cost") ?? 0, nextDueDate: try parseDate(row, "next due"))
                    if let repeats = row.text("repeats") { record.reminderFrequencyRaw = repeats }
                    insert(record)
                    try link(record, to: owner(horseID, as: Horse.self), \.vetRecords)
                    return .inserted
                }
            }
        }

        private func restoreFarrierVisits(_ progress: (Double) -> Void) throws {
            var existing = try existingRecords(FarrierVisit.self) { key(day($0.date), horseKey($0.horse), $0.farrierName, $0.serviceDescription) }
            try each(.farrierVisits, progress: progress) { row in
                try parsing {
                    let date = try parseDate(row, "date") ?? .now
                    let horseID = row.text("horse id")
                    let farrier = row.text("farrier") ?? ""
                    let service = row.text("service") ?? ""
                    if claim(key(day(date), ownerKey(horseID), farrier, service), in: &existing) != nil { return .duplicate }
                    let visit = FarrierVisit(date: date, farrierName: farrier, serviceDescription: service,
                                             cost: try double(row, "cost") ?? 0, nextDueDate: try parseDate(row, "next due"))
                    insert(visit)
                    try link(visit, to: owner(horseID, as: Horse.self), \.farrierVisits)
                    return .inserted
                }
            }
        }

        private func restoreDentistVisits(_ progress: (Double) -> Void) throws {
            var existing = try existingRecords(DentistVisit.self) { key(day($0.date), horseKey($0.horse), $0.dentistName, $0.serviceDescription) }
            try each(.dentistVisits, progress: progress) { row in
                try parsing {
                    let date = try parseDate(row, "date") ?? .now
                    let horseID = row.text("horse id")
                    let dentist = row.text("dentist") ?? ""
                    let service = row.text("service") ?? ""
                    if claim(key(day(date), ownerKey(horseID), dentist, service), in: &existing) != nil { return .duplicate }
                    let visit = DentistVisit(date: date, dentistName: dentist, serviceDescription: service,
                                             cost: try double(row, "cost") ?? 0, nextDueDate: try parseDate(row, "next due"))
                    insert(visit)
                    try link(visit, to: owner(horseID, as: Horse.self), \.dentistVisits)
                    return .inserted
                }
            }
        }

        private func restoreWeightEntries(_ progress: (Double) -> Void) throws {
            var existing = try existingRecords(WeightEntry.self) { key(day($0.date), horseKey($0.horse), number($0.weight)) }
            try each(.weightEntries, progress: progress) { row in
                try parsing {
                    let date = try parseDate(row, "date") ?? .now
                    let horseID = row.text("horse id")
                    let weight = try double(row, "weight (lbs)") ?? 0
                    if claim(key(day(date), ownerKey(horseID), number(weight)), in: &existing) != nil { return .duplicate }
                    let entry = WeightEntry(date: date, weight: weight)
                    insert(entry)
                    try link(entry, to: owner(horseID, as: Horse.self), \.weightEntries)
                    return .inserted
                }
            }
        }

        private func restoreFeedPlan(_ progress: (Double) -> Void) throws {
            // A horse gets one entry per product and feed time.
            var existing = try existingRecords(FeedPlanEntry.self) {
                key(horseKey($0.horse), $0.product.map { productKey(name: $0.name, brand: $0.brand) } ?? "", $0.feedTimeRaw)
            }
            try each(.feedPlan, progress: progress) { row in
                try parsing {
                    let horseID = row.text("horse id")
                    let productID = row.text("product id")
                    let feedTime = row.text("feed time") ?? FeedTime.morning.rawValue
                    if claim(key(ownerKey(horseID), ownerKey(productID), feedTime), in: &existing) != nil { return .duplicate }
                    let entry = FeedPlanEntry(amount: try double(row, "amount") ?? 1, assignedPerson: row.text("assigned to") ?? "",
                                              notes: row.text("notes") ?? "")
                    entry.feedTimeRaw = feedTime
                    if let unit = row.text("unit") { entry.unitRaw = unit }
                    insert(entry)
                    try link(entry, to: owner(horseID, as: Horse.self), \.feedPlanEntries)
                    try link(entry, to: owner(productID, as: FeedProduct.self), \.planEntries)
                    return .inserted
                }
            }
        }

        private func restoreReminders(_ progress: (Double) -> Void) throws {
            var existing = try existingRecords(Reminder.self) {
                $0.notificationKey?.uuidString ?? ""
            }
            var legacy = try existingRecords(Reminder.self) {
                key(day($0.dueDate), dates.timeString(from: $0.dueDate), $0.title, horseKey($0.horse))
            }
            try each(.reminders, progress: progress) { row in
                try parsing {
                    let due = try dateTime(row, day: "due date", time: "time") ?? .now
                    let horseID = row.text("horse id")
                    let title = row.text("title") ?? ""
                    let notificationKey = row.text("notification key").flatMap(UUID.init(uuidString:))
                    let metadata = try row.text("recurrence").map { value in
                        guard let decoded = try? JSONDecoder().decode(Reminder.RecurrenceBackup.self, from: Data(value.utf8))
                        else { throw Skip(reason: .malformedRow) }
                        return decoded
                    }
                    // A backup can include two physical copies with different
                    // edits. Keep both until recurrence reconciliation can merge them.
                    if let notificationKey {
                        if claim(notificationKey.uuidString, in: &existing) != nil { return .duplicate }
                    } else if metadata == nil,
                              claim(key(day(due), dates.timeString(from: due), title, ownerKey(horseID)), in: &legacy) != nil {
                        return .duplicate
                    }
                    let reminder = Reminder(title: title, notes: row.text("notes") ?? "", dueDate: due,
                                            isCompleted: row.bool("completed") ?? false)
                    if let repeats = row.text("repeats") { reminder.frequencyRaw = repeats }
                    if let notificationKey { reminder.notificationKey = notificationKey }
                    reminder.restoreRecurrence(metadata)
                    insert(reminder)
                    try link(reminder, to: owner(horseID, as: Horse.self), \.reminders)
                    return .inserted
                }
            }
        }

        private func restoreLessons(_ progress: (Double) -> Void) throws {
            var existing = try existingRecords(Lesson.self) {
                key(day($0.date), dates.timeString(from: $0.date), $0.lessonTypeRaw, clientKey($0.client), horseKey($0.horse))
            }
            try each(.lessons, progress: progress) { row in
                try parsing {
                    let date = try dateTime(row, day: "date", time: "time") ?? .now
                    let clientID = row.text("client id")
                    let horseID = row.text("horse id")
                    let type = row.text("type") ?? LessonType.privateLesson.rawValue
                    if claim(key(day(date), dates.timeString(from: date), type, ownerKey(clientID), ownerKey(horseID)),
                             in: &existing) != nil { return .duplicate }
                    let lesson = Lesson(date: date, duration: row.text("duration (min)").flatMap { Int($0) } ?? 60,
                                        notes: row.text("notes") ?? "", cost: try double(row, "cost") ?? 0,
                                        isPaid: row.bool("paid") ?? false, nextDate: try dateTime(row, day: "next date", time: "next time"))
                    lesson.lessonTypeRaw = type
                    if let repeats = row.text("repeats") { lesson.frequencyRaw = repeats }
                    insert(lesson)
                    try link(lesson, to: owner(clientID, as: Client.self), \.lessons)
                    try link(lesson, to: owner(horseID, as: Horse.self), \.lessons)
                    return .inserted
                }
            }
        }

        private func restoreBarnNotes(_ progress: (Double) -> Void) throws {
            var existing = try existingRecords(BarnNote.self) {
                key(day($0.date), dates.timeString(from: $0.date), $0.categoryRaw, horseKey($0.horse), $0.content)
            }
            // Backups made before the "Time" column match on the day alone.
            var untimed = try existingRecords(BarnNote.self) { key(day($0.date), $0.categoryRaw, horseKey($0.horse), $0.content) }
            try each(.barnNotes, progress: progress) { row in
                try parsing {
                    let date = try dateTime(row, day: "date", time: "time") ?? .now
                    let horseID = row.text("horse id")
                    let category = row.text("category") ?? BarnNoteCategory.general.rawValue
                    let content = row.text("content") ?? ""
                    let match = row.text("time") == nil
                        ? claim(key(day(date), category, ownerKey(horseID), content), in: &untimed)
                        : claim(key(day(date), dates.timeString(from: date), category, ownerKey(horseID), content), in: &existing)
                    if match != nil { return .duplicate }
                    let note = BarnNote(content: content, date: date)
                    note.categoryRaw = category
                    insert(note)
                    try link(note, to: owner(horseID, as: Horse.self), \.barnNotes)
                    return .inserted
                }
            }
        }

        private func restoreSupplies(_ progress: (Double) -> Void) throws {
            // Quantities change as supplies are used, so they don't make a supply distinct.
            var existing = try existingRecords(SupplyItem.self) { key($0.name, $0.categoryRaw, $0.unit) }
            try each(.supplies, progress: progress) { row in
                try parsing {
                    guard let name = row.text("name") else { return .skipped(.missingName) }
                    let category = row.text("category") ?? ""
                    let unit = row.text("unit") ?? ""
                    if claim(key(name, category, unit), in: &existing) != nil { return .duplicate }
                    insert(SupplyItem(name: name, categoryRaw: category, quantity: try double(row, "quantity") ?? 0, unit: unit,
                                      reorderThreshold: try double(row, "reorder at") ?? 0,
                                      lastOrderedDate: try parseDate(row, "last ordered")))
                    return .inserted
                }
            }
        }

        private func restoreInvoices(_ progress: (Double) -> Void) throws {
            func invoiceKey(client: String, start: Date, end: Date, created: Date, total: Double) -> String {
                key(client, day(start), day(end), day(created), DataImportService.centsKey(total))
            }
            var existing = try existingRecords(Invoice.self) {
                invoiceKey(client: clientKey($0.client), start: $0.startDate, end: $0.endDate, created: $0.createdAt, total: $0.totalAmount)
            }
            try each(.invoices, progress: progress) { row in
                try parsing {
                    let created = try parseDate(row, "created") ?? .now
                    let start = try parseDate(row, "start date") ?? created
                    let end = try parseDate(row, "end date") ?? created
                    let clientID = row.text("client id")
                    let total = try double(row, "total") ?? 0
                    let match = invoiceKey(client: ownerKey(clientID), start: start, end: end, created: created, total: total)
                    if try claimFile(match, row: row, \Invoice.pdfData, in: &existing) { return .duplicate }
                    let pdf = try file(row, "file")
                    let invoice = Invoice(startDate: start, endDate: end, totalAmount: total,
                                          createdAt: created, pdfData: pdf)
                    insert(invoice, bytes: pdf?.count ?? 0)
                    try link(invoice, to: owner(clientID, as: Client.self), \.invoices)
                    return .inserted
                }
            }
        }

        private func restoreHorseDocuments(_ progress: (Double) -> Void) throws {
            var existing = try existingRecords(HorseDocument.self) { key(horseKey($0.horse), $0.title, $0.typeRaw, day($0.createdAt)) }
            try each(.horseDocuments, progress: progress) { row in
                try parsing {
                    let created = try parseDate(row, "created") ?? .now
                    let horseID = row.text("horse id")
                    let title = row.text("title") ?? ""
                    let type = row.text("type") ?? DocumentType.pdf.rawValue
                    if try claimFile(key(ownerKey(horseID), title, type, day(created)), row: row,
                                     \HorseDocument.fileData, in: &existing) { return .duplicate }
                    let data = try file(row, "file")
                    let document = HorseDocument(title: title, fileData: data)
                    document.typeRaw = type
                    document.createdAt = created
                    insert(document, bytes: data?.count ?? 0)
                    try link(document, to: owner(horseID, as: Horse.self), \.documents)
                    return .inserted
                }
            }
        }

        private func restoreClientDocuments(_ progress: (Double) -> Void) throws {
            var existing = try existingRecords(ClientDocument.self) { key(clientKey($0.client), $0.title, $0.typeRaw, day($0.createdAt)) }
            try each(.clientDocuments, progress: progress) { row in
                try parsing {
                    let created = try parseDate(row, "created") ?? .now
                    let clientID = row.text("client id")
                    let title = row.text("title") ?? ""
                    let type = row.text("type") ?? DocumentType.pdf.rawValue
                    if try claimFile(key(ownerKey(clientID), title, type, day(created)), row: row,
                                     \ClientDocument.fileData, in: &existing) { return .duplicate }
                    let data = try file(row, "file")
                    let document = ClientDocument(title: title, fileData: data)
                    document.typeRaw = type
                    document.createdAt = created
                    insert(document, bytes: data?.count ?? 0)
                    try link(document, to: owner(clientID, as: Client.self), \.documents)
                    return .inserted
                }
            }
        }
    }
}

extension CSVDataActor {
    /// Restores an All Data folder (see `DataRestoreService`). The folder is the
    /// "BarnHub Export" folder or the one around it. Throws `CancellationError`
    /// or the underlying error after undoing everything it added.
    func restoreAllData(from folder: URL, options: CSVOptions, progress: CSVProgressHandler?,
                        step: CSVStepHandler? = nil) throws -> DataRestoreService.Result {
        let root = try DataRestoreService.exportRoot(for: folder)
        var restoreOptions = options
        if let (manifest, _) = try AllDataManifest.load(in: root, required: false) {
            try manifest.verify(in: root)
            restoreOptions.timeZone = manifest.timeZone
            restoreOptions.locale = manifest.locale
        }
        let restorer = DataRestoreService.Restorer(root: root, container: modelContainer, options: restoreOptions)
        return try restorer.run(progress: progress, step: step)
    }
}
