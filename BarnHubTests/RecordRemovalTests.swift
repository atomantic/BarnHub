import XCTest
import SwiftData
@testable import BarnHub

/// #30: removing a client or horse, or deleting all data, must only remove what
/// the user chose, and edit forms must never re-insert a deleted record.
final class RecordRemovalTests: XCTestCase {

    private var container: ModelContainer!
    private var context: ModelContext!

    override func setUpWithError() throws {
        try super.setUpWithError()
        container = try ModelContainer(
            for: BarnHubSchema.schema,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        context = ModelContext(container)
    }

    override func tearDown() {
        context = nil
        container = nil
        super.tearDown()
    }

    // MARK: - Fixtures

    /// A client with two transactions, an invoice, a lesson and a document.
    @discardableResult
    private func makeClientWithHistory() throws -> Client {
        let client = Client(firstName: "Anna", lastName: "Smith")
        context.insert(client)
        for amount in [100.0, 250.0] {
            let transaction = Transaction(amount: amount, memo: "Board", category: .boarding, type: .income)
            context.insert(transaction)
            transaction.client = client
        }
        let invoice = Invoice(totalAmount: 350)
        context.insert(invoice)
        invoice.client = client
        let lesson = Lesson(duration: 60, lessonType: .privateLesson, cost: 75)
        context.insert(lesson)
        lesson.client = client
        let document = ClientDocument(title: "Contract")
        context.insert(document)
        document.client = client
        try context.save()
        return client
    }

    private func count<T: PersistentModel>(_: T.Type) throws -> Int {
        try context.fetchCount(FetchDescriptor<T>())
    }

    private func incomeTotal() throws -> Double {
        try context.fetch(FetchDescriptor<Transaction>()).reduce(0) { $0 + $1.amount }
    }

    // MARK: - Thumbnail backfill

    @MainActor
    func test_thumbnailBackfill_savesWithoutTouchingTheCallersContext() async throws {
        let main = container.mainContext
        let horse = Horse(name: "Blaze")
        horse.photoData = Data("photo".utf8)
        let product = FeedProduct(name: "Oats")
        product.photoData = Data("photo".utf8)
        main.insert(horse)
        main.insert(product)
        try main.save()
        let thumbnail = Data("thumbnail".utf8)

        let forHorse = await ThumbnailBackfill.ensureThumbnail(for: horse, in: main) { _ in thumbnail }
        let forProduct = await ThumbnailBackfill.ensureThumbnail(for: product, in: main) { _ in thumbnail }

        XCTAssertEqual(forHorse, thumbnail)
        XCTAssertEqual(forProduct, thumbnail)
        XCTAssertFalse(main.hasChanges)
        // A later edit of the row's model must not erase the thumbnail.
        horse.name = "Blaze II"
        product.name = "Rolled Oats"
        try main.save()
        let fresh = ModelContext(container)
        XCTAssertEqual(try fresh.fetch(FetchDescriptor<Horse>()).first?.thumbnailData, thumbnail)
        XCTAssertEqual(try fresh.fetch(FetchDescriptor<FeedProduct>()).first?.thumbnailData, thumbnail)
    }

    @MainActor
    func test_thumbnailBackfill_recordDeletedWhileEncoding_isLeftDeleted() async throws {
        let main = container.mainContext
        let horse = Horse(name: "Blaze")
        horse.photoData = Data("photo".utf8)
        main.insert(horse)
        try main.save()

        let container = try XCTUnwrap(container)
        let result = await ThumbnailBackfill.ensureThumbnail(for: horse, in: main) { _ in
            let other = ModelContext(container)
            do {
                try other.fetch(FetchDescriptor<Horse>()).forEach(other.delete)
                try other.save()
            } catch {
                XCTFail("delete failed: \(error)")
            }
            return Data("thumbnail".utf8)
        }

        XCTAssertNil(result)
        XCTAssertFalse(main.hasChanges)
        XCTAssertEqual(try ModelContext(container).fetchCount(FetchDescriptor<Horse>()), 0)
    }

    // MARK: - Delete All

    /// One of every model type, with documents linked to a horse and a client.
    private func populateEveryModel() throws {
        let horse = Horse(name: "Blaze")
        let client = try makeClientWithHistory()
        context.insert(horse)
        horse.clients = [client]
        let product = FeedProduct(name: "Oats")
        context.insert(product)
        let entry = FeedPlanEntry()
        context.insert(entry)
        entry.horse = horse
        entry.product = product
        let horseDocument = HorseDocument(title: "Coggins")
        context.insert(horseDocument)
        horseDocument.horse = horse
        let vet = VetRecord(vetName: "Dr. Hooves")
        let farrier = FarrierVisit(farrierName: "Joe")
        let dentist = DentistVisit(dentistName: "Dr. Tooth")
        let reminder = Reminder(title: "Worming")
        let weight = WeightEntry(weight: 500)
        let note = BarnNote(content: "Fence", horse: horse)
        for model in [vet, farrier, dentist, reminder, weight, note] as [any PersistentModel] {
            context.insert(model)
        }
        vet.horse = horse
        farrier.horse = horse
        dentist.horse = horse
        reminder.horse = horse
        weight.horse = horse
        context.insert(SupplyItem(name: "Hay", quantity: 50, reorderThreshold: 10))
        context.insert(Horse(name: "No Documents"))
        context.insert(Client(firstName: "No Documents"))
        try context.save()
    }

    private func totalCount(of type: any PersistentModel.Type) throws -> Int {
        try count(type)
    }

    func test_populateEveryModel_coversEverySchemaModel() throws {
        try populateEveryModel()
        for type in BarnHubSchema.models {
            XCTAssertGreaterThan(try totalCount(of: type), 0, "\(type) not populated")
        }
    }

    func test_deleteAllData_leavesZeroRecordsOfEveryModelType() throws {
        try populateEveryModel()

        try RecordRemoval.deleteAllData(in: container, keepDocuments: false)

        for type in BarnHubSchema.models {
            XCTAssertEqual(try totalCount(of: type), 0, "\(type) survived Delete All")
        }
    }

    func test_deleteAllData_skipsAnOwnerDeletedAfterTheScan() throws {
        let horse = Horse(name: "Disappearing")
        context.insert(horse)
        context.insert(Horse(name: "Remaining"))
        context.insert(SupplyItem(name: "Hay", quantity: 1, reorderThreshold: 0))
        try context.save()
        let deletedID = horse.persistentModelID
        var deleted = false
        var progress: [Double] = []

        try RecordRemoval.deleteAllData(in: container, retaining: .init(), progress: { progress.append($0) }) {
            // The first deletion save removes the supply, before the owner batch.
            guard !deleted else { return }
            let other = ModelContext(self.container)
            let target: Horse? = other.existingModel(for: deletedID)
            other.delete(try XCTUnwrap(target))
            try other.save()
            deleted = true
        }

        XCTAssertTrue(deleted)
        XCTAssertEqual(try count(Horse.self), 0)
        XCTAssertEqual(try count(SupplyItem.self), 0)
        XCTAssertEqual(progress.last, 1)
        XCTAssertEqual(progress, progress.sorted())
    }

    func test_deleteAllData_keepingDocuments_keepsOnlyDocumentsAndTheirOwners() throws {
        try populateEveryModel()

        try RecordRemoval.deleteAllData(in: container, keepDocuments: true)

        XCTAssertEqual(try context.fetch(FetchDescriptor<Horse>()).map(\.name), ["Blaze"])
        XCTAssertEqual(try context.fetch(FetchDescriptor<Client>()).map(\.firstName), ["Anna"])
        XCTAssertEqual(try count(HorseDocument.self), 1)
        XCTAssertEqual(try count(ClientDocument.self), 1)
        let kept: Set<String> = ["Horse", "Client", "HorseDocument", "ClientDocument"]
        for type in BarnHubSchema.models where !kept.contains(String(describing: type)) {
            XCTAssertEqual(try totalCount(of: type), 0, "\(type) survived Delete All")
        }
    }

    /// Delete All Data runs in its own contexts (#83); the main context then
    /// finds nothing, even for records it had loaded, and progress ends at 1.
    @MainActor
    func test_deleteAllData_reportsProgressAndTheMainContextSeesAnEmptyStore() throws {
        try populateEveryModel()
        let main = container.mainContext
        XCTAssertFalse(try main.fetch(FetchDescriptor<Horse>()).isEmpty)
        var reported: [Double] = []

        try RecordRemoval.deleteAllData(in: container, keepDocuments: false) { reported.append($0) }

        XCTAssertEqual(reported.last, 1)
        XCTAssertEqual(reported, reported.sorted(), "progress only goes up")
        func mainCount<T: PersistentModel>(_: T.Type) throws -> Int { try main.fetchCount(FetchDescriptor<T>()) }
        for type in BarnHubSchema.models {
            XCTAssertEqual(try mainCount(type), 0, "\(type) still visible to the main context")
        }
        XCTAssertTrue(try main.fetch(FetchDescriptor<Horse>()).isEmpty)
    }

    /// #83: 20,000 weigh-ins for one horse. Deleting each one while the horse
    /// still listed it made SwiftData rewrite the list per row, so the delete
    /// took minutes on the main actor.
    func test_deleteAllData_withTwentyThousandRowsForOneHorse_isQuick() throws {
        for keepDocuments in [false, true] {
            let horse = Horse(name: "Storm")
            context.insert(horse)
            var entries: [WeightEntry] = []
            for i in 0..<20_000 {
                let entry = WeightEntry(weight: 900 + Double(i) / 100)
                context.insert(entry)
                entries.append(entry)
            }
            horse.weightEntries = entries
            let document = HorseDocument(title: "Coggins")
            context.insert(document)
            horse.documents = [document]
            try context.save()

            let start = Date()
            try RecordRemoval.deleteAllData(in: container, keepDocuments: keepDocuments)
            let elapsed = Date().timeIntervalSince(start)

            print("#83 timing keepDocuments=\(keepDocuments): delete \(elapsed) s")
            XCTAssertEqual(try count(WeightEntry.self), 0)
            XCTAssertEqual(try count(Horse.self), keepDocuments ? 1 : 0)
            XCTAssertEqual(try count(HorseDocument.self), keepDocuments ? 1 : 0)
            // Generous ceiling so a slow runner doesn't flake.
            XCTAssertLessThan(elapsed, 30, "keepDocuments=\(keepDocuments)")
            try RecordRemoval.deleteAllData(in: container, keepDocuments: false)
        }
    }

    func test_schemaModels_matchContainerSchema() {
        XCTAssertEqual(container.schema.entities.count, BarnHubSchema.models.count)
        XCTAssertEqual(BarnHubSchema.models.count, 16)
    }

    // MARK: - Clients

    func test_deactivateClient_keepsEveryLinkedRecord() throws {
        let client = try makeClientWithHistory()
        let totalBefore = try incomeTotal()

        XCTAssertTrue(RecordRemoval.deactivate(client, in: context))

        XCTAssertFalse(client.isActive)
        XCTAssertFalse(context.hasChanges)
        XCTAssertEqual(try ModelContext(container).fetch(FetchDescriptor<Client>()).first?.isActive, false)
        XCTAssertEqual(try count(Client.self), 1)
        XCTAssertEqual(client.transactions?.count, 2)
        XCTAssertEqual(client.invoices?.count, 1)
        XCTAssertEqual(client.lessons?.count, 1)
        XCTAssertEqual(client.documents?.count, 1)
        XCTAssertEqual(try incomeTotal(), totalBefore, "Reports totals must not change")
    }

    func test_deleteClient_keepsTransactionsAndLessonsUnlinked_removesInvoicesAndDocuments() throws {
        let client = try makeClientWithHistory()
        let totalBefore = try incomeTotal()

        XCTAssertTrue(RecordRemoval.delete(client, in: context))
        context = ModelContext(container)

        XCTAssertEqual(try count(Client.self), 0)
        let transactions = try context.fetch(FetchDescriptor<Transaction>())
        XCTAssertEqual(transactions.count, 2)
        XCTAssertTrue(transactions.allSatisfy { $0.client == nil })
        XCTAssertEqual(try incomeTotal(), totalBefore, "Income stays in Reports")
        let lessons = try context.fetch(FetchDescriptor<Lesson>())
        XCTAssertEqual(lessons.count, 1)
        XCTAssertNil(lessons.first?.client)
        XCTAssertEqual(try count(Invoice.self), 0, "Invoices are only reachable through the client")
        XCTAssertEqual(try count(ClientDocument.self), 0)
    }

    /// #172: a delete synced from another device doesn't unlink first, so the
    /// delete rule alone has to keep accounting history.
    func test_directClientDelete_keepsTransactionsAndLessonsUnlinked() throws {
        try makeClientWithHistory()
        let other = ModelContext(container)
        other.delete(try XCTUnwrap(other.fetch(FetchDescriptor<Client>()).first))
        try other.save()
        context = ModelContext(container)

        XCTAssertEqual(try count(Client.self), 0)
        let transactions = try context.fetch(FetchDescriptor<Transaction>())
        XCTAssertEqual(transactions.count, 2)
        XCTAssertTrue(transactions.allSatisfy { $0.client == nil })
        XCTAssertEqual(try incomeTotal(), 350)
        let lessons = try context.fetch(FetchDescriptor<Lesson>())
        XCTAssertEqual(lessons.count, 1)
        XCTAssertNil(lessons.first?.client)
        XCTAssertEqual(try count(Invoice.self), 0)
        XCTAssertEqual(try count(ClientDocument.self), 0)
    }

    // MARK: - Horses

    /// #172: as above, for a horse's lessons.
    func test_directHorseDelete_keepsLessonsUnlinked() throws {
        let client = try makeClientWithHistory()
        let horse = Horse(name: "Blaze")
        context.insert(horse)
        try XCTUnwrap(client.lessons?.first).horse = horse
        try context.save()

        let other = ModelContext(container)
        other.delete(try XCTUnwrap(other.fetch(FetchDescriptor<Horse>()).first))
        try other.save()
        context = ModelContext(container)

        XCTAssertEqual(try count(Horse.self), 0)
        let lessons = try context.fetch(FetchDescriptor<Lesson>())
        XCTAssertEqual(lessons.count, 1)
        XCTAssertNil(lessons.first?.horse)
        XCTAssertEqual(lessons.first?.client?.firstName, "Anna")
    }

    func test_markHorseInactive_keepsRecords() throws {
        let horse = Horse(name: "Blaze")
        context.insert(horse)
        let record = VetRecord(vetName: "Dr. Hooves")
        context.insert(record)
        record.horse = horse
        try context.save()

        XCTAssertTrue(RecordRemoval.markInactive(horse, in: context))

        XCTAssertFalse(horse.isActive)
        XCTAssertFalse(context.hasChanges)
        XCTAssertEqual(try ModelContext(container).fetch(FetchDescriptor<Horse>()).first?.isActive, false)
        XCTAssertEqual(horse.vetRecords?.count, 1)
    }

    func test_deleteHorse_keepsLessonsUnlinked_removesHealthRecords() throws {
        let horse = Horse(name: "Blaze")
        context.insert(horse)
        let record = VetRecord(vetName: "Dr. Hooves")
        context.insert(record)
        record.horse = horse
        let lesson = Lesson(duration: 45, lessonType: .group, cost: 80)
        context.insert(lesson)
        lesson.horse = horse
        try context.save()

        XCTAssertTrue(RecordRemoval.delete(horse, in: context))
        context = ModelContext(container)

        XCTAssertEqual(try count(Horse.self), 0)
        XCTAssertEqual(try count(VetRecord.self), 0)
        let lessons = try context.fetch(FetchDescriptor<Lesson>())
        XCTAssertEqual(lessons.count, 1, "Lessons carry client billing")
        XCTAssertNil(lessons.first?.horse)
    }

    // MARK: - Removal save failures

    func test_deleteWithLogging_flushesPendingEditsAndDeletesTheModel() throws {
        let horse = Horse(name: "Blaze")
        context.insert(horse)
        try context.save()
        context.insert(Horse(name: "Pending edit"))

        XCTAssertTrue(context.deleteWithLogging(horse))
        XCTAssertEqual(try context.fetch(FetchDescriptor<Horse>()).map(\.name), ["Pending edit"])

        let freshContext = ModelContext(container)
        XCTAssertEqual(try freshContext.fetch(FetchDescriptor<Horse>()).map(\.name), ["Pending edit"])
    }

    /// #291: `deleteWithLogging` deletes in an isolated writer context, so the
    /// caller's `mainContext` must immediately drop deleted children from
    /// already-loaded parent relationships without needing a new context or `@Query`.
    @MainActor
    func test_deleteWithLogging_refreshesLoadedParentRelationshipsOnMainContext() throws {
        let main = container.mainContext
        let horse = Horse(name: "Blaze")
        let client = Client(firstName: "Anna", lastName: "Smith")
        let product = FeedProduct(name: "Oats")
        let horseDoc = HorseDocument(title: "Coggins")
        let clientDoc = ClientDocument(title: "Contract")
        let feedEntry = FeedPlanEntry(amount: 2, unit: .scoops, feedTime: .morning)
        let invoice = Invoice(totalAmount: 350)

        main.insert(horse)
        main.insert(client)
        main.insert(product)
        main.insert(horseDoc)
        main.insert(clientDoc)
        main.insert(feedEntry)
        main.insert(invoice)
        horseDoc.horse = horse
        clientDoc.client = client
        feedEntry.horse = horse
        feedEntry.product = product
        invoice.client = client
        try main.save()

        // Materialize every parent relationship in `main` before deleting.
        XCTAssertEqual(horse.documents?.count, 1)
        XCTAssertEqual(horse.feedPlanEntries?.count, 1)
        XCTAssertEqual(client.documents?.count, 1)
        XCTAssertEqual(client.invoices?.count, 1)
        XCTAssertEqual(product.planEntries?.count, 1)

        XCTAssertTrue(main.deleteWithLogging(horseDoc))
        XCTAssertEqual(horse.documents?.count, 0)
        XCTAssertFalse(main.hasChanges)

        XCTAssertTrue(main.deleteWithLogging(feedEntry))
        XCTAssertEqual(horse.feedPlanEntries?.count, 0)
        XCTAssertEqual(product.planEntries?.count, 0)
        XCTAssertFalse(main.hasChanges)

        XCTAssertTrue(main.deleteWithLogging(clientDoc))
        XCTAssertEqual(client.documents?.count, 0)
        XCTAssertFalse(main.hasChanges)

        XCTAssertTrue(main.deleteWithLogging(invoice))
        XCTAssertEqual(client.invoices?.count, 0)
        XCTAssertFalse(main.hasChanges)
    }

    /// #303: `RecordRemoval.delete(_:in:)` deletes in an isolated writer, so the
    /// caller's `mainContext` must drop the deleted horse from already-loaded client lists.
    @MainActor
    func test_deleteHorse_refreshesLoadedClientRelationshipOnMainContext() throws {
        let main = container.mainContext
        let client = Client(firstName: "Anna", lastName: "Smith")
        let removed = Horse(name: "Blaze")
        let kept = Horse(name: "Daisy")
        main.insert(client)
        main.insert(removed)
        main.insert(kept)
        client.horses = [removed, kept]
        try main.save()

        XCTAssertEqual(client.horses?.count, 2)

        XCTAssertTrue(RecordRemoval.delete(removed, in: main))
        XCTAssertEqual(client.horses?.map(\.name), ["Daisy"])
        XCTAssertFalse(main.hasChanges)
    }

    /// #303: deleting a client must drop it from already-loaded horse client lists.
    @MainActor
    func test_deleteClient_refreshesLoadedHorseRelationshipOnMainContext() throws {
        let main = container.mainContext
        let horse = Horse(name: "Blaze")
        let removed = Client(firstName: "Anna", lastName: "Smith")
        let kept = Client(firstName: "Ben", lastName: "Jones")
        main.insert(horse)
        main.insert(removed)
        main.insert(kept)
        horse.clients = [removed, kept]
        try main.save()

        XCTAssertEqual(horse.clients?.count, 2)

        XCTAssertTrue(RecordRemoval.delete(removed, in: main))
        XCTAssertEqual(horse.clients?.map(\.firstName), ["Ben"])
        XCTAssertFalse(main.hasChanges)
    }

    /// #303: a record already deleted through another context must not crash the
    /// removal; it reports success because the record is gone.
    @MainActor
    func test_deleteAlreadyDeletedRecord_fromAnotherContext_returnsTrue() throws {
        let main = container.mainContext
        let horse = Horse(name: "Blaze")
        let client = Client(firstName: "Anna", lastName: "Smith")
        main.insert(horse)
        main.insert(client)
        try main.save()

        let other = ModelContext(container)
        let otherHorse = try XCTUnwrap(other.fetch(FetchDescriptor<Horse>()).first)
        let otherClient = try XCTUnwrap(other.fetch(FetchDescriptor<Client>()).first)
        other.delete(otherHorse)
        other.delete(otherClient)
        try other.save()

        XCTAssertTrue(RecordRemoval.delete(horse, in: main))
        XCTAssertTrue(RecordRemoval.delete(client, in: main))
        XCTAssertFalse(main.hasChanges)
    }

    @MainActor
    func test_documentsDescriptor_filtersByOwnerAndSortsNewestFirst() throws {
        let main = container.mainContext
        let horseA = Horse(name: "Blaze")
        let horseB = Horse(name: "Storm")
        let clientA = Client(firstName: "Anna", lastName: "Smith")
        let clientB = Client(firstName: "Ben", lastName: "Jones")
        let oldHorseDoc = HorseDocument(title: "Old Coggins")
        oldHorseDoc.createdAt = Date(timeIntervalSince1970: 100)
        let newHorseDoc = HorseDocument(title: "New Coggins")
        newHorseDoc.createdAt = Date(timeIntervalSince1970: 200)
        let otherHorseDoc = HorseDocument(title: "Other Horse Doc")
        let oldClientDoc = ClientDocument(title: "Old Contract")
        oldClientDoc.createdAt = Date(timeIntervalSince1970: 100)
        let newClientDoc = ClientDocument(title: "New Contract")
        newClientDoc.createdAt = Date(timeIntervalSince1970: 200)
        let otherClientDoc = ClientDocument(title: "Other Client Doc")

        for model in [horseA, horseB, clientA, clientB, oldHorseDoc, newHorseDoc, otherHorseDoc, oldClientDoc, newClientDoc, otherClientDoc] as [any PersistentModel] {
            main.insert(model)
        }
        oldHorseDoc.horse = horseA
        newHorseDoc.horse = horseA
        otherHorseDoc.horse = horseB
        oldClientDoc.client = clientA
        newClientDoc.client = clientA
        otherClientDoc.client = clientB
        try main.save()

        let horseDocs = try main.fetch(Horse.documentsDescriptor(for: horseA.persistentModelID))
        XCTAssertEqual(horseDocs.map(\.title), ["New Coggins", "Old Coggins"])
        let clientDocs = try main.fetch(Client.documentsDescriptor(for: clientA.persistentModelID))
        XCTAssertEqual(clientDocs.map(\.title), ["New Contract", "Old Contract"])

        XCTAssertTrue(main.deleteWithLogging([newHorseDoc, newClientDoc]))
        XCTAssertEqual(try main.fetch(Horse.documentsDescriptor(for: horseA.persistentModelID)).map(\.title), ["Old Coggins"])
        XCTAssertEqual(try main.fetch(Client.documentsDescriptor(for: clientA.persistentModelID)).map(\.title), ["Old Contract"])
        XCTAssertEqual(horseA.documents?.count, 1)
        XCTAssertEqual(clientA.documents?.count, 1)
    }

    func test_removals_rollBackWhenTheStoreRejectsWrites() throws {
        try openReadOnlyStoreWithHistory()
        let client = try XCTUnwrap(context.fetch(FetchDescriptor<Client>()).first)
        let horse = try XCTUnwrap(context.fetch(FetchDescriptor<Horse>()).first)
        let lesson = try XCTUnwrap(context.fetch(FetchDescriptor<Lesson>()).first)
        let transaction = try XCTUnwrap(context.fetch(FetchDescriptor<Transaction>()).first)
        let invoice = try XCTUnwrap(context.fetch(FetchDescriptor<Invoice>()).first)
        let document = try XCTUnwrap(context.fetch(FetchDescriptor<ClientDocument>()).first)

        XCTAssertFalse(RecordRemoval.deactivate(client, in: context))
        XCTAssertTrue(client.isActive)
        XCTAssertFalse(context.hasChanges)
        XCTAssertFalse(RecordRemoval.markInactive(horse, in: context))
        XCTAssertTrue(horse.isActive)
        XCTAssertFalse(context.hasChanges)
        XCTAssertFalse(RecordRemoval.delete(client, in: context))
        XCTAssertFalse(RecordRemoval.delete(horse, in: context))
        XCTAssertFalse(context.deleteWithLogging(lesson))
        XCTAssertFalse(context.deleteWithLogging([invoice, document]))

        XCTAssertFalse(context.hasChanges)
        XCTAssertEqual(lesson.client?.persistentModelID, client.persistentModelID)
        XCTAssertEqual(lesson.horse?.persistentModelID, horse.persistentModelID)
        XCTAssertEqual(transaction.client?.persistentModelID, client.persistentModelID)
        XCTAssertEqual(try count(Client.self), 1)
        XCTAssertEqual(try count(Horse.self), 1)
        XCTAssertEqual(try count(Lesson.self), 1)
        XCTAssertEqual(try count(Invoice.self), 1)
        XCTAssertEqual(try count(ClientDocument.self), 1)
    }

    func test_removals_abortBeforeMutatingWhenEarlierEditsCannotSave() throws {
        try openReadOnlyStoreWithHistory()
        let client = try XCTUnwrap(context.fetch(FetchDescriptor<Client>()).first)
        let horse = try XCTUnwrap(context.fetch(FetchDescriptor<Horse>()).first)
        let lesson = try XCTUnwrap(context.fetch(FetchDescriptor<Lesson>()).first)
        horse.name = "Unsaved edit"

        XCTAssertFalse(RecordRemoval.deactivate(client, in: context))
        XCTAssertFalse(RecordRemoval.markInactive(horse, in: context))
        XCTAssertFalse(RecordRemoval.delete(client, in: context))
        XCTAssertFalse(RecordRemoval.delete(horse, in: context))
        XCTAssertFalse(context.deleteWithLogging(lesson))

        XCTAssertTrue(context.hasChanges)
        XCTAssertEqual(horse.name, "Unsaved edit")
        XCTAssertTrue(client.isActive)
        XCTAssertTrue(horse.isActive)
        XCTAssertFalse(client.isDeleted)
        XCTAssertFalse(horse.isDeleted)
        XCTAssertFalse(lesson.isDeleted)
        XCTAssertEqual(lesson.client?.persistentModelID, client.persistentModelID)
        XCTAssertEqual(lesson.horse?.persistentModelID, horse.persistentModelID)
    }

    private func openReadOnlyStoreWithHistory() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("history.store")
        container = try ModelContainer(
            for: BarnHubSchema.schema,
            configurations: ModelConfiguration(url: url, cloudKitDatabase: .none)
        )
        context = ModelContext(container)
        let client = try makeClientWithHistory()
        let horse = Horse(name: "Blaze")
        context.insert(horse)
        let lesson = try XCTUnwrap(client.lessons?.first)
        lesson.horse = horse
        try context.save()

        container = try ModelContainer(
            for: BarnHubSchema.schema,
            configurations: ModelConfiguration(url: url, allowsSave: false, cloudKitDatabase: .none)
        )
        context = ModelContext(container)
        context.autosaveEnabled = false
    }

    // MARK: - Editing a deleted record

    @MainActor
    func test_formSaveFlushesEarlierChangesAndRejectsSecondTapWhileClosing() throws {
        let toast = ToastState()
        context.insert(Horse(name: "Existing edit"))
        XCTAssertTrue(context.prepareForEdit(reportingTo: toast))
        XCTAssertFalse(context.hasChanges)
        context.insert(Horse(name: "Added"))
        XCTAssertTrue(context.saveEdit(reportingTo: toast))
        toast.closeAfterToast {}
        XCTAssertFalse(context.prepareForEdit(reportingTo: toast))
        XCTAssertEqual(try ModelContext(container).fetchCount(FetchDescriptor<Horse>()), 2)
    }

    func test_isDeletedRecord_newRecordIsNeverDeleted() {
        XCTAssertFalse(context.isDeletedRecord(nil, as: Horse.self))
    }

    func test_isDeletedRecord_liveRecordIsNotDeleted() throws {
        let horse = Horse(name: "Blaze")
        context.insert(horse)
        try context.save()
        XCTAssertFalse(context.isDeletedRecord(horse.persistentModelID, as: Horse.self))
    }

    /// Mirrors an edit form's save: guard on `isDeletedRecord`, then update the
    /// existing record or insert a new one.
    func test_savingEditOfDeletedRecord_doesNotInsert() throws {
        let client = Client(firstName: "Gone")
        context.insert(client)
        try context.save()
        let editedID = client.persistentModelID
        context.delete(client)
        try context.save()

        XCTAssertTrue(context.isDeletedRecord(editedID, as: Client.self))
        func save() {
            guard !context.isDeletedRecord(editedID, as: Client.self) else { return }
            if let existing: Client = context.existingModel(for: editedID) {
                existing.firstName = "Edited"
            } else {
                context.insert(Client(firstName: "Edited"))
            }
            try? context.save()
        }
        save()

        XCTAssertEqual(try count(Client.self), 0)
    }

    /// The same, for a record deleted by another context (as when iCloud sync
    /// applies a delete made on another device).
    func test_isDeletedRecord_detectsDeleteFromAnotherContext() throws {
        let note = BarnNote(content: "Fence")
        context.insert(note)
        try context.save()
        let id = note.persistentModelID

        let otherContext = ModelContext(container)
        let otherNote: BarnNote? = otherContext.existingModel(for: id)
        otherContext.delete(try XCTUnwrap(otherNote))
        try otherContext.save()

        let freshContext = ModelContext(container)
        XCTAssertTrue(freshContext.isDeletedRecord(id, as: BarnNote.self))
    }

    /// #157: the feed form holds its horse and product by ID, in a context that
    /// has already loaded both, while another context deletes them.
    func test_isDeletedRecord_detectsDeleteOfAnAlreadyLoadedHorseAndProduct() throws {
        let horse = Horse(name: "Blaze")
        let product = FeedProduct(name: "Oats")
        context.insert(horse)
        context.insert(product)
        XCTAssertFalse(context.isDeletedRecord(horse.persistentModelID, as: Horse.self), "unsaved")
        try context.save()
        let horseID = horse.persistentModelID
        let productID = product.persistentModelID
        XCTAssertFalse(context.isDeletedRecord(productID, as: FeedProduct.self))

        let otherContext = ModelContext(container)
        let otherHorse: Horse? = otherContext.existingModel(for: horseID)
        let otherProduct: FeedProduct? = otherContext.existingModel(for: productID)
        otherContext.delete(try XCTUnwrap(otherHorse))
        otherContext.delete(try XCTUnwrap(otherProduct))
        try otherContext.save()

        XCTAssertTrue(context.isDeletedRecord(horseID, as: Horse.self))
        XCTAssertTrue(context.isDeletedRecord(productID, as: FeedProduct.self))
    }

    /// #304: weight logging and document imports rely on this right after a horse or
    /// client is removed, while an open screen still holds the loaded model.
    func test_isDeletedRecord_detectsRemovalOfAnAlreadyLoadedHorseAndClient() throws {
        let horse = Horse(name: "Comet")
        let client = Client(firstName: "Jane", lastName: "Doe")
        context.insert(horse)
        context.insert(client)
        try context.save()
        let horseID = horse.persistentModelID
        let clientID = client.persistentModelID
        XCTAssertFalse(context.isDeletedRecord(horseID, as: Horse.self))
        XCTAssertFalse(context.isDeletedRecord(clientID, as: Client.self))

        withExtendedLifetime((horse, client)) {
            XCTAssertTrue(RecordRemoval.delete(horse, in: context))
            XCTAssertTrue(RecordRemoval.delete(client, in: context))
            XCTAssertTrue(context.isDeletedRecord(horseID, as: Horse.self))
            XCTAssertTrue(context.isDeletedRecord(clientID, as: Client.self))
        }
    }

    func test_fetchExistingModel_rechecksTheStoreForARegisteredRecord() throws {
        let note = BarnNote(content: "Fence")
        context.insert(note)
        try context.save()
        let id = note.persistentModelID

        let reader = ModelContext(container)
        let loaded: BarnNote = try XCTUnwrap(try reader.fetchExistingModel(for: id))
        let writer = ModelContext(container)
        let target: BarnNote = try XCTUnwrap(try writer.fetchExistingModel(for: id))
        writer.delete(target)
        try writer.save()

        try withExtendedLifetime(loaded) {
            let surviving: BarnNote? = try reader.fetchExistingModel(for: id)
            XCTAssertNil(surviving)
        }
    }
}
