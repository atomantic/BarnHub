import XCTest
import CryptoKit
import SwiftData
import CoreGraphics
import os
@testable import BarnHub

/// Restore All Data (#71): an All Data export folder restored into the store,
/// with its photos, documents, invoice PDFs and ID links.
final class AllDataRestoreTests: XCTestCase {

    private var container: ModelContainer!
    private var context: ModelContext!
    private var exportFolders: [URL] = []
    private let options = CSVOptions(timeZone: TimeZone(identifier: "America/Los_Angeles")!, locale: Locale(identifier: "en_US"))

    override func setUpWithError() throws {
        try super.setUpWithError()
        container = try ModelContainer(for: BarnHubSchema.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        context = ModelContext(container)
    }

    override func tearDown() {
        for folder in exportFolders { ShareTempFiles.discardShareFolder(folder.deletingLastPathComponent()) }
        exportFolders = []
        context = nil
        container = nil
        super.tearDown()
    }

    // MARK: - Helpers

    private func date(_ year: Int, _ month: Int, _ day: Int, hour: Int = 12, minute: Int = 0) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = options.timeZone
        return cal.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    /// A small real JPEG, so thumbnails can be generated from it.
    private func jpeg(_ shade: CGFloat) -> Data {
        let cg = CGContext(data: nil, width: 64, height: 48, bitsPerComponent: 8, bytesPerRow: 0,
                           space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        cg.setFillColor(red: shade, green: 0.4, blue: 1 - shade, alpha: 1)
        cg.fill(CGRect(x: 0, y: 0, width: 64, height: 48))
        return ImageProcessing.jpegData(from: cg.makeImage()!)!
    }

    /// Every record type, with twin horses (same name, breed and birth date,
    /// different photos and history), two Jane Does sharing an email, a
    /// many-to-many horse/client web, photos, documents and invoice PDFs.
    private func seed() throws {
        let dob = date(2015, 4, 20)
        let stormA = Horse(name: "Storm", breed: "Arabian", dateOfBirth: dob, colorMarkings: "Grey, star", weight: 950,
                           purchasePrice: 2500.75, medicalNotes: "=Allergic, to \"dust\"\nsecond line", feedingSchedule: "AM/PM",
                           stallNumber: "4", gender: .gelding, photoData: jpeg(0.1))
        let stormB = Horse(name: "Storm", breed: "Arabian", dateOfBirth: dob, colorMarkings: "Grey, star", weight: 950,
                           purchasePrice: 2500.75, medicalNotes: "=Allergic, to \"dust\"\nsecond line", feedingSchedule: "AM/PM",
                           stallNumber: "4", gender: .gelding, photoData: jpeg(0.9))
        let daisy = Horse(name: "Daisy", breed: "Pony", dateOfBirth: date(2010, 1, 2), gender: .mare, isActive: false)
        let janeA = Client(firstName: "Jane", lastName: "Doe", email: "jane@example.com", phone: "555-0100")
        let janeB = Client(firstName: "Jane", lastName: "Doe", email: "jane@example.com", phone: "555-0199", notes: "Second Jane")
        let sam = Client(firstName: "Sam", lastName: "Lee", phone: "+1 555 0101", emergencyContact: "Pat", emergencyPhone: "555-0102",
                         isActive: false)
        [stormA, stormB, daisy].forEach(context.insert)
        [janeA, janeB, sam].forEach(context.insert)
        stormA.clients = [janeA, sam]
        stormB.clients = [janeB]
        daisy.clients = [janeA, janeB, sam]

        for (amount, client, memo) in [(50.0, janeA, "Board, March"), (75, janeB, "Board, March"), (12.5, nil, "-Hay")] as [(Double, Client?, String)] {
            let txn = Transaction(amount: amount, date: date(2026, 3, 1), memo: memo, category: .boarding, type: .income, isPaid: client != nil)
            context.insert(txn)
            txn.client = client
        }

        let vetBill = Transaction(amount: 85, date: date(2026, 3, 2), memo: "Coggins", category: .vetBill, type: .expense)
        context.insert(vetBill)

        for (horse, description) in [(stormA, "Coggins"), (stormB, "Vaccines"), (daisy, "Coggins")] {
            let vet = VetRecord(date: date(2026, 3, 2), vetName: "Dr. Hart", descriptionText: description, cost: 85,
                                nextDueDate: date(2027, 3, 2), reminderFrequency: .annually)
            context.insert(vet)
            vet.horse = horse
        }
        let farrier = FarrierVisit(date: date(2026, 3, 3), farrierName: "Ben", serviceDescription: "Trim", cost: 60, nextDueDate: date(2026, 5, 3))
        context.insert(farrier)
        farrier.horse = stormB
        let dentist = DentistVisit(date: date(2026, 3, 4), dentistName: "Ana", serviceDescription: "Float", cost: 120)
        context.insert(dentist)
        dentist.horse = daisy
        // Two identical weigh-ins on one day are both kept.
        for lbs in [1100.0, 1112.5, 1112.5] {
            let entry = WeightEntry(date: date(2026, 1, 1), weight: lbs)
            context.insert(entry)
            entry.horse = stormA
        }

        let grain = FeedProduct(name: "Senior Feed", brand: "Acme", notes: "Soak first", defaultUnit: .lbs, photoData: jpeg(0.5))
        let hay = FeedProduct(name: "Timothy", brand: "", defaultUnit: .flakes)
        [grain, hay].forEach(context.insert)
        for (horse, product, time) in [(stormA, grain, FeedTime.evening), (stormB, grain, .morning), (daisy, hay, .morning)] {
            let plan = FeedPlanEntry(amount: 2.5, unit: product.defaultUnit, feedTime: time, assignedPerson: "Kim", notes: "Wet")
            context.insert(plan)
            plan.horse = horse
            plan.product = product
        }

        let reminder = Reminder(title: "Deworm", notes: "Rotate paste", dueDate: date(2026, 5, 1, hour: 7, minute: 30), frequency: .monthly)
        context.insert(reminder)
        reminder.horse = stormB
        let general = Reminder(title: "Order shavings", dueDate: date(2026, 6, 1, hour: 18, minute: 5), isCompleted: true)
        context.insert(general)

        let lesson = Lesson(date: date(2026, 5, 2, hour: 16, minute: 15), duration: 45, lessonType: .group, notes: "Bring helmet",
                            cost: 70, isPaid: true, frequency: .weekly, nextDate: date(2026, 5, 9, hour: 17, minute: 45))
        context.insert(lesson)
        lesson.client = janeB
        lesson.horse = stormA

        context.insert(BarnNote(content: "Fence fixed, north side", date: date(2026, 5, 3, hour: 7, minute: 45), category: .general, horse: stormA))
        // The same note again that evening is a note of its own.
        context.insert(BarnNote(content: "Fence fixed, north side", date: date(2026, 5, 3, hour: 18, minute: 5), category: .general, horse: stormA))
        context.insert(BarnNote(content: "Barn-wide note", date: date(2026, 5, 4)))
        context.insert(SupplyItem(name: "Shavings", categoryRaw: "Bedding", quantity: 12, unit: "bags", reorderThreshold: 4,
                                  lastOrderedDate: date(2026, 4, 1)))

        let invoice = Invoice(startDate: date(2026, 4, 1), endDate: date(2026, 4, 30), totalAmount: 700, createdAt: date(2026, 5, 1),
                              pdfData: Data("%PDF-1.4 invoice A".utf8))
        let invoiceB = Invoice(startDate: date(2026, 4, 1), endDate: date(2026, 4, 30), totalAmount: 650, createdAt: date(2026, 5, 1),
                               pdfData: Data("%PDF-1.4 invoice B".utf8))
        let noPDF = Invoice(startDate: date(2026, 3, 1), endDate: date(2026, 3, 31), totalAmount: 10, createdAt: date(2026, 4, 1))
        [invoice, invoiceB, noPDF].forEach(context.insert)
        invoice.client = janeA
        invoiceB.client = janeB
        noPDF.client = sam

        for (horse, title, bytes) in [(stormA, "Coggins", [1, 2, 3]), (stormB, "Coggins", [4, 5]), (stormA, "Papers", [6])] as [(Horse, String, [UInt8])] {
            let doc = HorseDocument(title: title, documentType: .pdf, fileData: Data(bytes))
            doc.createdAt = date(2026, 2, 1)
            context.insert(doc)
            doc.horse = horse
        }
        let contract = ClientDocument(title: "Contract scan", documentType: .photo, fileData: jpeg(0.3))
        contract.createdAt = date(2026, 2, 2)
        context.insert(contract)
        contract.client = janeB

        try context.save()
    }

    /// Photos, documents and invoice PDFs in the seed.
    private let seededFiles = 2 + 1 + 2 + 3 + 1

    /// Everything about the store that All Data exports, as sorted strings per
    /// record type. Owners are described by their fields and photo bytes, so a
    /// record linked to the wrong twin shows up as a difference.
    private func snapshot() throws -> [String: [String]] {
        let context = ModelContext(container)
        let codec = CSVDateCodec(options: options)
        func d(_ date: Date?) -> String { date.map(codec.string(from:)) ?? "-" }
        func t(_ date: Date) -> String { d(date) + " " + codec.timeString(from: date) }
        func bytes(_ data: Data?) -> String { data?.base64EncodedString() ?? "none" }
        func horse(_ h: Horse?) -> String {
            guard let h else { return "no horse" }
            return [h.name, h.breed, d(h.dateOfBirth), h.colorMarkings, "\(h.weight)", "\(h.purchasePrice)", h.stallNumber,
                    h.medicalNotes, h.feedingSchedule, "\(h.isActive)", h.genderRaw, bytes(h.photoData)].joined(separator: "|")
        }
        func client(_ c: Client?) -> String {
            guard let c else { return "no client" }
            return [c.firstName, c.lastName, c.email, c.phone, c.emergencyContact, c.emergencyPhone, c.notes, "\(c.isActive)"].joined(separator: "|")
        }
        func product(_ p: FeedProduct?) -> String {
            guard let p else { return "no product" }
            return [p.name, p.brand, p.defaultUnitRaw, p.notes, bytes(p.photoData)].joined(separator: "|")
        }
        var result: [String: [String]] = [:]
        func add<T: PersistentModel>(_ name: String, _: T.Type, _ describe: (T) -> [String]) throws {
            result[name] = try context.fetch(FetchDescriptor<T>()).map { describe($0).joined(separator: "|") }.sorted()
        }
        try add("horses", Horse.self) { [horse($0), "clients:" + ($0.clients ?? []).map(client).sorted().joined(separator: ";")] }
        try add("clients", Client.self) { [client($0)] }
        try add("transactions", Transaction.self) { [d($0.date), $0.typeRaw, $0.categoryRaw, "\($0.amount)", $0.memo, "\($0.isPaid)", client($0.client)] }
        try add("vet", VetRecord.self) { [d($0.date), $0.vetName, $0.descriptionText, "\($0.cost)", d($0.nextDueDate), $0.reminderFrequencyRaw, horse($0.horse)] }
        try add("farrier", FarrierVisit.self) { [d($0.date), $0.farrierName, $0.serviceDescription, "\($0.cost)", d($0.nextDueDate), horse($0.horse)] }
        try add("dentist", DentistVisit.self) { [d($0.date), $0.dentistName, $0.serviceDescription, "\($0.cost)", d($0.nextDueDate), horse($0.horse)] }
        try add("weight", WeightEntry.self) { [d($0.date), "\($0.weight)", horse($0.horse)] }
        try add("products", FeedProduct.self) { [product($0)] }
        try add("plan", FeedPlanEntry.self) { ["\($0.amount)", $0.unitRaw, $0.feedTimeRaw, $0.assignedPerson, $0.notes, horse($0.horse), product($0.product)] }
        try add("reminders", Reminder.self) { [t($0.dueDate), $0.title, $0.notes, "\($0.isCompleted)", $0.frequencyRaw, horse($0.horse)] }
        try add("lessons", Lesson.self) {
            [t($0.date), "\($0.duration)", $0.lessonTypeRaw, $0.notes, "\($0.cost)", "\($0.isPaid)", $0.frequencyRaw, $0.nextDate.map(t) ?? "-",
             client($0.client), horse($0.horse)]
        }
        try add("notes", BarnNote.self) { [t($0.date), $0.categoryRaw, $0.content, horse($0.horse)] }
        try add("supplies", SupplyItem.self) { [$0.name, $0.categoryRaw, "\($0.quantity)", $0.unit, "\($0.reorderThreshold)", d($0.lastOrderedDate)] }
        try add("invoices", Invoice.self) { [d($0.startDate), d($0.endDate), "\($0.totalAmount)", d($0.createdAt), bytes($0.pdfData), client($0.client)] }
        try add("horseDocs", HorseDocument.self) { [$0.title, $0.typeRaw, d($0.createdAt), bytes($0.fileData), horse($0.horse)] }
        try add("clientDocs", ClientDocument.self) { [$0.title, $0.typeRaw, d($0.createdAt), bytes($0.fileData), client($0.client)] }
        return result
    }

    /// Records plus horse/client links: what a restore into an empty store adds.
    private func recordCount(_ snapshot: [String: [String]]) throws -> Int {
        let links = try ModelContext(container).fetch(FetchDescriptor<Horse>()).reduce(0) { $0 + ($1.clients?.count ?? 0) }
        return snapshot.values.reduce(0) { $0 + $1.count } + links
    }

    private func exportAllData() async throws -> URL {
        let options = self.options
        let container = self.container!
        let folder = try await Task.detached {
            try await CSVDataActor(modelContainer: container).exportAllData(options: options, progress: nil)
        }.value
        exportFolders.append(folder)
        return folder
    }

    private func restore(_ folder: URL, batchSize: Int = 500, step: CSVStepHandler? = nil) async throws -> DataRestoreService.Result {
        var options = self.options
        options.batchSize = batchSize
        let container = self.container!
        return try await Task.detached {
            try await CSVDataActor(modelContainer: container).restoreAllData(from: folder, options: options, progress: nil, step: step)
        }.value
    }

    private func wipe() throws {
        try RecordRemoval.deleteAllData(in: container, keepDocuments: false)
        XCTAssertTrue(try snapshot().values.allSatisfy(\.isEmpty), "store is empty before the restore")
    }

    // MARK: - Tests

    func test_order_readsEveryKindWithOwnersFirst() {
        XCTAssertEqual(Set(DataRestoreService.order), Set(CSVExportKind.allCases))
        XCTAssertEqual(DataRestoreService.order.count, CSVExportKind.allCases.count)
        XCTAssertEqual(Array(DataRestoreService.order.prefix(4)), [.horses, .clients, .feedProducts, .horseClients])
    }

    func test_roundTrip_restoresEveryRecordLinkAndFile() async throws {
        try seed()
        let before = try snapshot()
        let expected = try recordCount(before)
        let folder = try await exportAllData()
        try wipe()

        let result = try await restore(folder)

        XCTAssertEqual(try snapshot(), before)
        XCTAssertEqual(result.imported, expected)
        XCTAssertEqual(result.duplicates, 0)
        XCTAssertEqual(result.skipped, 0)
        XCTAssertEqual(result.filesRestored, seededFiles)
        XCTAssertEqual(result.filesMissing, 0)

        // Thumbnails are made from the restored photo, as when a photo is picked.
        let check = ModelContext(container)
        for horse in try check.fetch(FetchDescriptor<Horse>()) {
            if let photo = horse.photoData {
                XCTAssertNotNil(horse.thumbnailData)
                XCTAssertEqual(horse.thumbnailData, ImageProcessing.thumbnailJPEG(from: photo))
            } else {
                XCTAssertNil(horse.thumbnailData)
            }
        }
        let grain = try XCTUnwrap(try check.fetch(FetchDescriptor<FeedProduct>(predicate: #Predicate { $0.name == "Senior Feed" })).first)
        XCTAssertNotNil(grain.thumbnailData)
        // Reminders get notification keys of their own.
        XCTAssertTrue(try check.fetch(FetchDescriptor<Reminder>()).allSatisfy { $0.notificationKey != nil })
    }

    @MainActor
    func test_roundTrip_restoresFormulaPrefixesAndPlainPadding() async throws {
        let expected = [
            "\r\n=1+1", "\n=1+1", " =SUM(1,1)", "=HYPERLINK(\"https://example.com\",\"Example\")",
            "+1 555 0100", "-2+3", "Plain", "  Plain", "'Twas"
        ]
        for (index, note) in expected.enumerated() {
            context.insert(Client(firstName: "Client \(index)", lastName: "Test", notes: note))
        }
        try context.save()
        let folder = try await exportAllData()
        try wipe()

        let result = try await restore(folder)
        XCTAssertEqual(result.imported, expected.count)
        let clients = try ModelContext(container).fetch(FetchDescriptor<Client>())
        XCTAssertEqual(clients.map(\.notes).sorted(), expected.sorted())
    }

    @MainActor
    func test_roundTrip_keepsRecurringIdentitiesAndIndependentTasks() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = options.timeZone
        let due = date(2026, 1, 31)
        let root = Reminder(title: "Deworm", dueDate: due, frequency: .monthly)
        context.insert(root)
        let next = try XCTUnwrap(try ReminderService.setCompleted(root, true, in: context, now: due, calendar: calendar))
        next.notes = "Edited successor"
        let independent = Reminder(title: next.title, dueDate: next.dueDate, frequency: next.frequency)
        context.insert(independent)
        try context.save()
        let folder = try await exportAllData()
        let rootID = root.notificationKey
        let successorID = next.notificationKey
        let decoder = JSONDecoder()
        let successorBackup = try decoder.decode(Reminder.RecurrenceBackup.self, from: Data(next.recurrenceBackup.utf8))
        try wipe()

        let result = try await restore(folder)
        XCTAssertEqual(result.imported, 3)
        let restored = ModelContext(container)
        let reminders = try restored.fetch(FetchDescriptor<Reminder>())
        let restoredRoot = try XCTUnwrap(reminders.first { $0.notificationKey == rootID })
        let restoredNext = try XCTUnwrap(reminders.first { $0.notificationKey == successorID })
        let restoredBackup = try decoder.decode(Reminder.RecurrenceBackup.self, from: Data(restoredNext.recurrenceBackup.utf8))
        XCTAssertEqual(restoredBackup, successorBackup)
        XCTAssertEqual(restoredNext.seriesID, restoredRoot.seriesID)
        try ReminderService.setCompleted(restoredRoot, false, in: restored, now: due, calendar: calendar)
        XCTAssertEqual(try restored.fetchCount(FetchDescriptor<Reminder>()), 3)
        XCTAssertEqual(restoredNext.notes, "Edited successor")
        let repeated = try await restore(folder)
        XCTAssertEqual(repeated.duplicates, 3)
    }

    func test_roundTrip_inSmallBatches_linksAcrossSaves() async throws {
        try seed()
        let before = try snapshot()
        let folder = try await exportAllData()
        try wipe()

        // Every two rows are saved and the context replaced, so links resolve
        // through saved IDs rather than objects still in memory.
        let result = try await restore(folder, batchSize: 2)

        XCTAssertEqual(try snapshot(), before)
        XCTAssertEqual(result.imported, try recordCount(before))
    }

    func test_restore_linksOnlyChildrenThatSurviveTheirBatchSave() async throws {
        let horse = Horse(name: "Storm")
        let missing = VetRecord(vetName: "Deleted")
        let surviving = VetRecord(vetName: "Surviving")
        context.insert(horse)
        context.insert(missing)
        context.insert(surviving)
        horse.vetRecords = [missing, surviving]
        try context.save()
        let folder = try await exportAllData()
        try wipe()

        var deleted = false
        let restorer = DataRestoreService.Restorer(root: folder, container: container, options: options) {
            guard !deleted else { return }
            let other = ModelContext(self.container)
            let descriptor = FetchDescriptor<VetRecord>(predicate: #Predicate { $0.vetName == "Deleted" })
            guard let target = try other.fetch(descriptor).first else { return }
            other.delete(target)
            try other.save()
            deleted = true
        }
        _ = try restorer.run(progress: nil, step: nil)

        let fresh = ModelContext(container)
        let restored = try XCTUnwrap(fresh.fetch(FetchDescriptor<Horse>()).first)
        XCTAssertTrue(deleted)
        XCTAssertEqual(restored.vetRecords?.map(\.vetName), ["Surviving"])
        XCTAssertEqual(try fresh.fetchCount(FetchDescriptor<VetRecord>()), 1)
    }

    func test_restore_skipsLinkToMatchedOwnerDeletedAfterOwnerPass() async throws {
        let horse = Horse(name: "Storm")
        let client = Client(firstName: "Anna")
        context.insert(horse)
        context.insert(client)
        horse.clients = [client]
        try context.save()
        let horseID = horse.persistentModelID
        let folder = try await exportAllData()
        horse.clients = []
        context.delete(client)
        try context.save()

        var deleted = false
        let restorer = DataRestoreService.Restorer(root: folder, container: container, options: options) {
            // The horse matched an existing row. The first save inserts the client.
            guard !deleted else { return }
            let other = ModelContext(self.container)
            let target: Horse? = other.existingModel(for: horseID)
            other.delete(try XCTUnwrap(target))
            try other.save()
            deleted = true
        }
        let result = try restorer.run(progress: nil, step: nil)

        let fresh = ModelContext(container)
        XCTAssertTrue(deleted)
        XCTAssertEqual(result.duplicates, 1)
        XCTAssertEqual(result.skipReasons, [.unknownLink: 1])
        XCTAssertEqual(try fresh.fetchCount(FetchDescriptor<Horse>()), 0)
        XCTAssertEqual(try fresh.fetchCount(FetchDescriptor<Client>()), 1)
    }

    func test_cancelLate_inSmallBatches_removesEveryBatch() async throws {
        try seed()
        let folder = try await exportAllData()
        try wipe()

        do {
            // Step 17 (client documents) runs after every other file was saved in many batches.
            _ = try await restore(folder, batchSize: 2) { index, _, _ in
                if index == 17 { withUnsafeCurrentTask { $0?.cancel() } }
            }
            XCTFail("expected cancellation")
        } catch is CancellationError {
        }

        XCTAssertTrue(try snapshot().values.allSatisfy(\.isEmpty))
    }

    func test_cancel_withThousandsOfRowsForOneHorse_removesThemAll() async throws {
        try seed()
        let folder = try await exportAllData()
        try makeLegacy(folder)
        try wipe()
        // 5,000 weigh-ins for the first horse in the file.
        let url = folder.appendingPathComponent("weight_entries.csv")
        var csv = try String(contentsOf: url, encoding: .utf8)
        for i in 0..<5_000 { csv += "extra-\(i),2020-01-01,Storm,\(900 + i),horse-1\n" }
        try csv.write(to: url, atomically: true, encoding: .utf8)

        let start = Date()
        do {
            _ = try await restore(folder) { index, _, _ in
                if index == 17 { withUnsafeCurrentTask { $0?.cancel() } }
            }
            XCTFail("expected cancellation")
        } catch is CancellationError {
        }

        XCTAssertTrue(try snapshot().values.allSatisfy(\.isEmpty))
        XCTAssertLessThan(Date().timeIntervalSince(start), 60, "restore and rollback stay fast")
    }

    /// #77: 20,000 weigh-ins for one horse, restored and then rolled back,
    /// once for a horse that's already in the store and once for one the
    /// restore adds. Both used to slow down with every row.
    func test_cancel_withTwentyThousandRowsForOneHorse_restoresAndRollsBackQuickly() async throws {
        for horseExists in [true, false] {
            try RecordRemoval.deleteAllData(in: container, keepDocuments: false)
            try seed()
            let folder = try await exportAllData()
            try makeLegacy(folder)
            if !horseExists { try wipe() }
            let before = try snapshot()
            let url = folder.appendingPathComponent("weight_entries.csv")
            var csv = try String(contentsOf: url, encoding: .utf8)
            for i in 0..<20_000 { csv += "extra-\(i),2020-01-01,Storm,\(900 + Double(i) / 100),horse-1\n" }
            try csv.write(to: url, atomically: true, encoding: .utf8)

            let start = Date()
            let cancelledAt = OSAllocatedUnfairLock<Date?>(initialState: nil)
            do {
                _ = try await restore(folder) { index, _, _ in
                    // Step 17, the last file, runs after every weigh-in was saved.
                    if index == 17 {
                        cancelledAt.withLock { $0 = Date() }
                        withUnsafeCurrentTask { $0?.cancel() }
                    }
                }
                XCTFail("expected cancellation")
            } catch is CancellationError {
            }
            let end = Date()

            let cancelled = try XCTUnwrap(cancelledAt.withLock { $0 })
            print("#77 timing horseExists=\(horseExists): restore \(cancelled.timeIntervalSince(start)) s, rollback \(end.timeIntervalSince(cancelled)) s")
            XCTAssertEqual(try snapshot(), before, "horseExists=\(horseExists)")
            // Generous ceiling (well under 10 s on an M-series simulator) so a slow runner doesn't flake.
            XCTAssertLessThan(end.timeIntervalSince(start), 30, "restore and rollback stay fast, horseExists=\(horseExists)")
        }
    }

    /// Restore's "Delete All Data, Then Restore": the store ends up as the
    /// export, with nothing left from before.
    func test_deleteAllDataThenRestore_leavesExactlyTheExport() async throws {
        for keepDocuments in [false, true] {
            try RecordRemoval.deleteAllData(in: container, keepDocuments: false)
            try seed()
            let exported = try snapshot()
            let folder = try await exportAllData()
            // Edits made after the export: a new horse, a changed client and a photo the export doesn't have.
            context.insert(Horse(name: "Leftover", breed: "Mustang"))
            let sam = try XCTUnwrap(try context.fetch(FetchDescriptor<Client>(predicate: #Predicate { $0.firstName == "Sam" })).first)
            sam.phone = "555-9999"
            let daisy = try XCTUnwrap(try context.fetch(FetchDescriptor<Horse>(predicate: #Predicate { $0.name == "Daisy" })).first)
            daisy.photoData = jpeg(0.3)
            try context.save()
            XCTAssertNotEqual(try snapshot(), exported)

            try RecordRemoval.deleteAllData(in: container, keepDocuments: keepDocuments)
            _ = try await restore(folder)

            // With Keep Documents, the kept twin horses and Jane B are matched to
            // their own rows, not to the twin listed first (#81).
            XCTAssertEqual(try snapshot(), exported, "keepDocuments=\(keepDocuments)")
        }
    }

    private func makeLegacy(_ folder: URL) throws {
        try FileManager.default.removeItem(at: folder.appendingPathComponent(AllDataManifest.fileName))
    }

    /// Reverses the data rows of one of the export's CSV files, so its rows
    /// come in the opposite order to the store's fetch order.
    private func reverseRows(of kind: CSVExportKind, in folder: URL) throws {
        let url = folder.appendingPathComponent("\(kind.rawValue).csv")
        try makeLegacy(folder)
        let reader = try CSVReader(url: url)
        let header = try XCTUnwrap(reader.nextRow())
        var rows: [[String]] = []
        while let row = try reader.nextRow() { rows.append(row) }
        let writer = try CSVWriter(url: url)
        try writer.writeRow(header)
        for row in rows.reversed() { try writer.writeRow(row) }
        try writer.finish()
    }

    /// Twin horses kept by Keep Documents are told apart by photo even when the
    /// export lists them in the opposite order to the store (#85).
    func test_keepDocumentsThenRestore_matchesTwinHorsesByPhoto_whateverTheOrder() async throws {
        try seed()
        let exported = try snapshot()
        let folder = try await exportAllData()
        try reverseRows(of: .horses, in: folder)

        try RecordRemoval.deleteAllData(in: container, keepDocuments: true)
        _ = try await restore(folder)

        XCTAssertEqual(try snapshot(), exported)
        let storms = try ModelContext(container).fetch(FetchDescriptor<Horse>(predicate: #Predicate { $0.name == "Storm" }))
        XCTAssertEqual(storms.count, 2)
        let stormB = try XCTUnwrap(storms.first { $0.photoData == jpeg(0.9) })
        XCTAssertEqual(stormB.vetRecords?.map(\.descriptionText), ["Vaccines"])
        XCTAssertEqual(stormB.farrierVisits?.count, 1)
        XCTAssertEqual(stormB.weightEntries?.count ?? 0, 0)
    }

    /// Twin feed products are told apart by photo too: a feed plan entry
    /// restored into the store goes to the product with its row's photo (#85).
    func test_restoreIntoStore_matchesTwinFeedProductsByPhoto_whateverTheOrder() async throws {
        try seed()
        let daisy = try XCTUnwrap(try context.fetch(FetchDescriptor<Horse>(predicate: #Predicate { $0.name == "Daisy" })).first)
        let twin = FeedProduct(name: "Senior Feed", brand: "Acme", notes: "Soak first", defaultUnit: .lbs, photoData: jpeg(0.7))
        context.insert(twin)
        let plan = FeedPlanEntry(amount: 1, unit: .lbs, feedTime: .evening, assignedPerson: "Kim", notes: "")
        context.insert(plan)
        plan.horse = daisy
        plan.product = twin
        try context.save()
        let exported = try snapshot()
        let folder = try await exportAllData()
        try reverseRows(of: .feedProducts, in: folder)
        context.delete(plan)
        try context.save()

        let result = try await restore(folder)

        XCTAssertEqual(result.imported, 1)
        XCTAssertEqual(try snapshot(), exported)
    }

    func test_roundTrip_keepsSameNamedHorsesAndClientsDistinct() async throws {
        try seed()
        let folder = try await exportAllData()
        try wipe()
        _ = try await restore(folder)

        let check = ModelContext(container)
        let storms = try check.fetch(FetchDescriptor<Horse>(predicate: #Predicate { $0.name == "Storm" }))
        XCTAssertEqual(storms.count, 2)
        let stormB = try XCTUnwrap(storms.first { $0.farrierVisits?.isEmpty == false })
        XCTAssertEqual(stormB.vetRecords?.map(\.descriptionText), ["Vaccines"])
        XCTAssertEqual(stormB.clients?.map(\.phone), ["555-0199"])
        XCTAssertEqual(stormB.documents?.map(\.fileData), [Data([4, 5])])

        let janes = try check.fetch(FetchDescriptor<Client>(predicate: #Predicate { $0.firstName == "Jane" }))
        XCTAssertEqual(janes.count, 2)
        let janeB = try XCTUnwrap(janes.first { $0.phone == "555-0199" })
        XCTAssertEqual(janeB.transactions?.map(\.amount), [75])
        XCTAssertEqual(janeB.invoices?.map(\.pdfData), [Data("%PDF-1.4 invoice B".utf8)])
        XCTAssertEqual((janeB.horses ?? []).map(\.name).sorted(), ["Daisy", "Storm"])
        XCTAssertEqual(janeB.lessons?.count, 1)
    }

    func test_restoringTwice_addsNothing() async throws {
        try seed()
        let folder = try await exportAllData()
        try wipe()
        let first = try await restore(folder)
        let afterFirst = try snapshot()

        let second = try await restore(folder)

        XCTAssertEqual(second.imported, 0)
        XCTAssertEqual(second.duplicates, first.imported)
        XCTAssertEqual(second.filesRestored, 0, "duplicates don't read their files")
        XCTAssertEqual(try snapshot(), afterFirst)
    }

    func test_restoringIntoTheExportedStore_addsNothing() async throws {
        try seed()
        let before = try snapshot()
        let folder = try await exportAllData()

        let result = try await restore(folder)

        XCTAssertEqual(result.imported, 0)
        XCTAssertEqual(result.duplicates, try recordCount(before))
        XCTAssertEqual(try snapshot(), before)
    }

    func test_negativeEntry_storedAsMagnitude_keepsTypeAndAddsNothingOnRestore() async throws {
        context.insert(Transaction(amount: (-50.0).storedMagnitude, memo: "Hay", type: .expense))
        try context.save()
        let folder = try await exportAllData()

        let result = try await restore(folder)

        XCTAssertEqual(result.imported, 0)
        let stored = try ModelContext(container).fetch(FetchDescriptor<Transaction>())
        XCTAssertEqual(stored.map(\.amount), [50])
        XCTAssertEqual(stored.map(\.type), [.expense])
    }

    func test_restoringIntoAnEditedStore_addsOnlyWhatIsMissing() async throws {
        try seed()
        let folder = try await exportAllData()
        // Since the export: a vet record was deleted, a link removed and a
        // horse's stall changed. Restoring brings back the record and the link
        // and leaves the edited horse as it is.
        let daisy = try XCTUnwrap(try context.fetch(FetchDescriptor<Horse>(predicate: #Predicate { $0.name == "Daisy" })).first)
        context.delete(try XCTUnwrap(daisy.vetRecords?.first))
        daisy.clients = (daisy.clients ?? []).filter { $0.firstName != "Sam" }
        daisy.stallNumber = "9"
        try context.save()

        let result = try await restore(folder)

        XCTAssertEqual(result.imported, 2)
        let check = ModelContext(container)
        let restored = try XCTUnwrap(try check.fetch(FetchDescriptor<Horse>(predicate: #Predicate { $0.name == "Daisy" })).first)
        XCTAssertEqual(restored.stallNumber, "9")
        XCTAssertEqual(restored.vetRecords?.map(\.descriptionText), ["Coggins"])
        XCTAssertEqual((restored.clients ?? []).map(\.firstName).sorted(), ["Jane", "Jane", "Sam"])
        XCTAssertEqual(try check.fetchCount(FetchDescriptor<Horse>()), 3)
    }

    func test_cancel_removesEverythingTheRestoreAdded() async throws {
        try seed()
        let folder = try await exportAllData()
        try wipe()
        // Records that were already there, matching the export: they stay, and
        // the link the restore adds between them is removed again.
        let daisy = Horse(name: "Daisy", breed: "Pony", dateOfBirth: date(2010, 1, 2))
        let sam = Client(firstName: "Sam", lastName: "Lee")
        context.insert(daisy)
        context.insert(sam)
        try context.save()
        let before = try snapshot()

        do {
            // Step 5 (transactions) starts after horses, clients, feed and links were saved.
            _ = try await restore(folder) { index, _, _ in
                if index == 5 { withUnsafeCurrentTask { $0?.cancel() } }
            }
            XCTFail("expected cancellation")
        } catch is CancellationError {
        }

        XCTAssertEqual(try snapshot(), before)
        XCTAssertEqual(try ModelContext(container).fetch(FetchDescriptor<Horse>()).first?.clients?.count ?? 0, 0)
    }

    func test_error_removesEverythingTheRestoreAdded() async throws {
        try seed()
        let folder = try await exportAllData()
        try makeLegacy(folder)
        try wipe()
        // An unreadable lessons.csv fails the restore after most files are saved.
        let lessons = folder.appendingPathComponent("lessons.csv")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: lessons.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: lessons.path) }

        do {
            _ = try await restore(folder)
            XCTFail("expected an error")
        } catch is CancellationError {
            XCTFail("expected a read error, not cancellation")
        } catch {
        }

        XCTAssertTrue(try snapshot().values.allSatisfy(\.isEmpty))
    }

    func test_midStreamReadFailure_rollsBackSavedRestoreBatches() async throws {
        enum ReadFailure: Error { case interrupted }
        try seed()
        let folder = try await exportAllData()
        try wipe()

        let container = try XCTUnwrap(container)
        let existing = Horse(name: "Existing horse")
        let existingContext = ModelContext(container)
        existingContext.insert(existing)
        try existingContext.save()
        let before = try snapshot()

        var options = self.options
        options.batchSize = 1
        let firstChunk = Data("Date,Type,Category,Amount\n2026-01-15,income,boarding,250.0\n".utf8)
        var savedBeforeFailure = 0
        let restorer = DataRestoreService.Restorer(root: folder, container: container, options: options, makeReader: { url in
            guard url.lastPathComponent == "transactions.csv" else { return try CSVReader(url: url) }
            var chunk: Data? = firstChunk
            return try CSVReader(totalBytes: Int64(firstChunk.count)) { _ in
                guard let bytes = chunk else {
                    savedBeforeFailure = try ModelContext(container).fetchCount(FetchDescriptor<Transaction>())
                    throw ReadFailure.interrupted
                }
                chunk = nil
                return bytes
            }
        })

        XCTAssertThrowsError(try restorer.run(progress: nil, step: nil)) { error in
            XCTAssertEqual(error as? ReadFailure, .interrupted)
        }
        XCTAssertEqual(savedBeforeFailure, 1, "the transaction was saved before the read failed")
        XCTAssertEqual(try snapshot(), before, "undo also removes rows saved by earlier files")
    }

    // MARK: Same-day documents and invoices (#174)

    /// A horse and a client, so photos and invoices have owners.
    private func seedOwners() throws -> (Horse, Client) {
        let horse = Horse(name: "Juniper")
        let client = Client(firstName: "Test", lastName: "Rider")
        context.insert(horse)
        context.insert(client)
        try context.save()
        return (horse, client)
    }

    @discardableResult
    private func addPhoto(_ bytes: UInt8, to horse: Horse, hour: Int) throws -> HorseDocument {
        let doc = HorseDocument(title: "Photo", documentType: .photo, fileData: Data([bytes]))
        doc.createdAt = date(2026, 2, 1, hour: hour)
        context.insert(doc)
        doc.horse = horse
        try context.save()
        return doc
    }

    @discardableResult
    private func addPhoto(_ bytes: UInt8, to client: Client, hour: Int) throws -> ClientDocument {
        let doc = ClientDocument(title: "Photo", documentType: .photo, fileData: Data([bytes]))
        doc.createdAt = date(2026, 2, 1, hour: hour)
        context.insert(doc)
        doc.client = client
        try context.save()
        return doc
    }

    @discardableResult
    private func addInvoice(total: Double, pdf: String, to client: Client, hour: Int) throws -> Invoice {
        let invoice = Invoice(startDate: date(2026, 4, 1), endDate: date(2026, 4, 30), totalAmount: total,
                              createdAt: date(2026, 5, 1, hour: hour), pdfData: Data(pdf.utf8))
        context.insert(invoice)
        invoice.client = client
        try context.save()
        return invoice
    }

    private func documentBytes<T: PersistentModel>(_: T.Type, _ data: (T) -> Data?) throws -> [[UInt8]] {
        try ModelContext(container).fetch(FetchDescriptor<T>()).map { [UInt8](data($0) ?? Data()) }
            .sorted { $0.lexicographicallyPrecedes($1) }
    }

    /// Exports list the newest first, so the deleted photo's row used to claim
    /// the surviving one, which was then restored a second time.
    func test_restore_recoversTheDeletedSameDayHorsePhoto_withoutDuplicatingTheOther() async throws {
        let (horse, _) = try seedOwners()
        try addPhoto(1, to: horse, hour: 9)
        let second = try addPhoto(2, to: horse, hour: 10)
        let folder = try await exportAllData()
        context.delete(second)
        try context.save()

        let result = try await restore(folder)

        XCTAssertEqual(try documentBytes(HorseDocument.self) { $0.fileData }, [[1], [2]])
        XCTAssertEqual(result.imported, 1)
        XCTAssertEqual(result.filesRestored, 1)
        let again = try await restore(folder)
        XCTAssertEqual(again.imported, 0)
        XCTAssertEqual(again.duplicates, result.imported + result.duplicates)
    }

    func test_restore_recoversTheDeletedSameDayClientPhoto_withoutDuplicatingTheOther() async throws {
        let (_, client) = try seedOwners()
        try addPhoto(1, to: client, hour: 9)
        let second = try addPhoto(2, to: client, hour: 10)
        let folder = try await exportAllData()
        context.delete(second)
        try context.save()

        let result = try await restore(folder)

        XCTAssertEqual(try documentBytes(ClientDocument.self) { $0.fileData }, [[1], [2]])
        XCTAssertEqual(result.imported, 1)
        let again = try await restore(folder)
        XCTAssertEqual(again.imported, 0)
        XCTAssertEqual(again.duplicates, result.imported + result.duplicates)
    }

    func test_keepDocumentsThenRestore_keepsBothTheExportedAndTheLaterSameDayPhoto() async throws {
        let (horse, client) = try seedOwners()
        let horsePhoto = try addPhoto(1, to: horse, hour: 9)
        let clientPhoto = try addPhoto(3, to: client, hour: 9)
        let folder = try await exportAllData()
        context.delete(horsePhoto)
        context.delete(clientPhoto)
        try addPhoto(2, to: horse, hour: 10)
        try addPhoto(4, to: client, hour: 10)

        try RecordRemoval.deleteAllData(in: container, keepDocuments: true)
        _ = try await restore(folder)

        XCTAssertEqual(try documentBytes(HorseDocument.self) { $0.fileData }, [[1], [2]])
        XCTAssertEqual(try documentBytes(ClientDocument.self) { $0.fileData }, [[3], [4]])
    }

    func test_restore_recoversARegeneratedSameDayInvoice_byTotalOrPDF() async throws {
        // A different total, and the same total with a different PDF.
        for (total, pdf) in [(650.0, "B"), (700.0, "B")] {
            try RecordRemoval.deleteAllData(in: container, keepDocuments: false)
            let (_, client) = try seedOwners()
            try addInvoice(total: 700, pdf: "A", to: client, hour: 9)
            let regenerated = try addInvoice(total: total, pdf: pdf, to: client, hour: 10)
            let folder = try await exportAllData()
            context.delete(regenerated)
            try context.save()

            let result = try await restore(folder)

            XCTAssertEqual(try documentBytes(Invoice.self) { $0.pdfData }, [Array("A".utf8), Array("B".utf8)], "total=\(total)")
            XCTAssertEqual(result.imported, 1)
            let again = try await restore(folder)
            XCTAssertEqual(again.imported, 0)
            XCTAssertEqual(again.duplicates, result.imported + result.duplicates)
        }
    }

    /// A listed file that's gone can't prove the row is the stored document.
    func test_restore_missingFile_doesNotMatchADocumentWithContent() async throws {
        let (horse, _) = try seedOwners()
        try addPhoto(1, to: horse, hour: 9)
        let folder = try await exportAllData()
        try makeLegacy(folder)
        try FileManager.default.removeItem(at: folder.appendingPathComponent("Documents"))

        let result = try await restore(folder)

        XCTAssertEqual(result.filesMissing, 1)
        XCTAssertEqual(result.imported, 1)
        XCTAssertEqual(try documentBytes(HorseDocument.self) { $0.fileData }, [[], [1]])
    }

    /// Documents without a file still match each other, once each.
    func test_restore_documentsWithoutFiles_matchOnMetadata() async throws {
        let (horse, _) = try seedOwners()
        for _ in 0..<2 {
            let doc = HorseDocument(title: "Empty", documentType: .pdf, fileData: nil)
            context.insert(doc)
            doc.horse = horse
        }
        try context.save()
        let folder = try await exportAllData()

        let result = try await restore(folder)

        XCTAssertEqual(result.imported, 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<HorseDocument>()), 2)
    }

    func test_missingFile_isCountedAndTheRecordStillRestores() async throws {
        try seed()
        let folder = try await exportAllData()
        try makeLegacy(folder)
        // The twins' folders are "Storm" and "Storm-2" in fetch order, so look the path up.
        let reader = try CSVReader(url: folder.appendingPathComponent("horse_documents.csv"))
        let header = try XCTUnwrap(reader.nextRow())
        var papersPath: String?
        while let row = try reader.nextRow() {
            let record = Dictionary(uniqueKeysWithValues: zip(header, row))
            if record["Title"] == "Papers" { papersPath = record["File"] }
        }
        try FileManager.default.removeItem(at: folder.appendingPathComponent(try XCTUnwrap(papersPath)))
        try wipe()

        let result = try await restore(folder)

        XCTAssertEqual(result.filesMissing, 1)
        XCTAssertEqual(result.filesRestored, seededFiles - 1)
        let papers = try ModelContext(container).fetch(FetchDescriptor<HorseDocument>(predicate: #Predicate { $0.title == "Papers" }))
        XCTAssertEqual(papers.count, 1)
        XCTAssertNil(papers.first?.fileData)
        XCTAssertEqual(papers.first?.horse?.name, "Storm")
    }

    func test_pathsOutsideTheFolder_areNotRead() async throws {
        try seed()
        let folder = try await exportAllData()
        try makeLegacy(folder)
        try wipe()
        let url = folder.appendingPathComponent("feed_products.csv")
        let csv = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(csv.contains("Photos/Feed/Senior_Feed.jpg"))
        try csv.replacingOccurrences(of: "Photos/Feed/Senior_Feed.jpg", with: "../../outside.jpg").write(to: url, atomically: true, encoding: .utf8)

        let result = try await restore(folder)

        XCTAssertEqual(result.filesMissing, 1)
        let grain = try ModelContext(container).fetch(FetchDescriptor<FeedProduct>(predicate: #Predicate { $0.name == "Senior Feed" })).first
        XCTAssertNotNil(grain)
        XCTAssertNil(grain?.photoData)
    }

    func test_legacyRestore_skipsOversizedNonRegularAndSymlinkedAttachments() async throws {
        try seed()
        let folder = try await exportAllData()
        let (manifest, _) = try XCTUnwrap(AllDataManifest.load(in: folder, required: true))
        let attachments = manifest.files.filter { $0.value.rows == nil }.keys.sorted()
        XCTAssertGreaterThanOrEqual(attachments.count, 4)
        try makeLegacy(folder)
        try wipe()

        let oversized = try FileHandle(forWritingTo: folder.appendingPathComponent(attachments[0]))
        try oversized.truncate(atOffset: UInt64(DocumentImport.maxFileSize + 1))
        try oversized.close()
        let directory = folder.appendingPathComponent(attachments[1])
        let symlink = folder.appendingPathComponent(attachments[2])
        let manager = FileManager.default
        try manager.removeItem(at: directory)
        try manager.removeItem(at: symlink)
        try manager.createDirectory(at: directory, withIntermediateDirectories: false)
        try manager.createSymbolicLink(at: symlink, withDestinationURL: folder.appendingPathComponent(attachments[3]))

        let result = try await restore(folder)
        XCTAssertEqual(result.filesMissing, 3)
        XCTAssertEqual(result.filesRestored, seededFiles - 3)
        XCTAssertGreaterThan(result.imported, 0)
    }

    func test_legacyRestore_rejectsSymlinkedExportRootAndInvalidCSVs() async throws {
        try seed()
        let folder = try await exportAllData()
        try makeLegacy(folder)
        try wipe()
        let parent = folder.deletingLastPathComponent()
        let actual = parent.appendingPathComponent("Actual Export")
        let manager = FileManager.default
        try manager.moveItem(at: folder, to: actual)
        try manager.createSymbolicLink(at: folder, withDestinationURL: actual)

        XCTAssertThrowsError(try DataRestoreService.exportRoot(for: parent)) {
            XCTAssertEqual($0 as? DataRestoreService.RestoreError, .notAnExport)
        }
        XCTAssertThrowsError(try DataRestoreService.exportRoot(for: folder))

        try manager.removeItem(at: folder)
        try manager.moveItem(at: actual, to: folder)
        let parentAlias = try makeRecoveryDirectory().appendingPathComponent("Parent Alias")
        try manager.createSymbolicLink(at: parentAlias, withDestinationURL: parent)
        XCTAssertThrowsError(try DataRestoreService.exportRoot(for: parentAlias)) {
            XCTAssertEqual($0 as? DataRestoreService.RestoreError, .notAnExport)
        }

        let csv = folder.appendingPathComponent("clients.csv")
        let sibling = parent.appendingPathComponent("other.csv")
        try manager.moveItem(at: csv, to: sibling)
        try manager.createSymbolicLink(at: csv, withDestinationURL: sibling)
        for kind in ["symlink", "directory"] {
            do {
                _ = try await restore(parent)
                XCTFail("Expected the CSV \(kind) to be rejected")
            } catch let error as ReplacementRestore.Error {
                XCTAssertEqual(error, .invalidBundle)
            }
            XCTAssertEqual(try ModelContext(container).fetchCount(FetchDescriptor<Horse>()), 0)
            try manager.removeItem(at: csv)
            if kind == "symlink" { try manager.createDirectory(at: csv, withIntermediateDirectories: false) }
        }
    }

    func test_folderAroundTheExport_isAccepted() async throws {
        try seed()
        let folder = try await exportAllData()
        try wipe()
        let result = try await restore(folder.deletingLastPathComponent())
        XCTAssertGreaterThan(result.imported, 0)
    }

    func test_backupWithoutNextTime_restoresTheLessonDateAtNoon() async throws {
        try seed()
        let folder = try await exportAllData()
        let csv = folder.appendingPathComponent("lessons.csv")
        let text = try String(contentsOf: csv, encoding: .utf8)
        XCTAssertTrue(text.contains(",Next Time") && text.contains(",17:45"))
        try text.replacingOccurrences(of: ",Next Time", with: "").replacingOccurrences(of: ",17:45", with: "")
            .write(to: csv, atomically: true, encoding: .utf8)
        try FileManager.default.removeItem(at: folder.appendingPathComponent(AllDataManifest.fileName))
        try AllDataManifest.write(in: folder, options: options)
        try wipe()

        _ = try await restore(folder)

        let lesson = try XCTUnwrap(ModelContext(container).fetch(FetchDescriptor<Lesson>()).first)
        XCTAssertEqual(lesson.nextDate, date(2026, 5, 9))
    }

    func test_barnNotesWithoutTime_restoreAtNoonAndStillMatchExistingNotes() async throws {
        try seed()
        let folder = try await exportAllData()
        try dropColumns(["Time"], from: .barnNotes, in: folder)

        let intoExisting = try await restore(folder)
        XCTAssertEqual(intoExisting.imported, 0)
        XCTAssertEqual(intoExisting.skipped, 0)

        try wipe()
        let intoEmpty = try await restore(folder)
        XCTAssertEqual(intoEmpty.skipped, 0)
        let notes = try ModelContext(container).fetch(FetchDescriptor<BarnNote>())
        XCTAssertEqual(notes.map(\.date).sorted(), [date(2026, 5, 3), date(2026, 5, 3), date(2026, 5, 4)])
    }

    func test_folderWithoutAnExport_isRejected() async throws {
        let empty = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: empty) }
        // A single-file export (no ID column) isn't an All Data folder either.
        try "Name,Breed\nStorm,Arabian\n".write(to: empty.appendingPathComponent("horses.csv"), atomically: true, encoding: .utf8)

        do {
            _ = try await restore(empty)
            XCTFail("expected notAnExport")
        } catch let error as DataRestoreService.RestoreError {
            XCTAssertEqual(error, .notAnExport)
        }
        XCTAssertTrue(try snapshot().values.allSatisfy(\.isEmpty))
    }

    func test_linkToUnknownHorse_isSkipped() async throws {
        try seed()
        let folder = try await exportAllData()
        try makeLegacy(folder)
        try wipe()
        let url = folder.appendingPathComponent("horse_clients.csv")
        try (try String(contentsOf: url, encoding: .utf8) + "link-99,horse-99,client-1\n").write(to: url, atomically: true, encoding: .utf8)

        let result = try await restore(folder)

        XCTAssertEqual(result.skipReasons, [.unknownLink: 1])
    }
    /// The app's sample data (the -SeedSampleData store) restored into itself adds nothing.
    func test_sampleData_restoredIntoItself_addsNothing() async throws {
        PreviewSampleData.populate(container: container)
        let before = try snapshot()
        let folder = try await exportAllData()

        let result = try await restore(folder)

        XCTAssertEqual(result.imported, 0)
        XCTAssertEqual(result.skipped, 0)
        XCTAssertEqual(try snapshot(), before)
    }

    private func usePersistentStore(in root: URL) throws {
        context = nil
        container = nil
        let config = ModelConfiguration(url: root.appendingPathComponent("test.store"), cloudKitDatabase: .none)
        container = try ModelContainer(for: BarnHubSchema.schema, configurations: config)
        context = ModelContext(container)
    }

    private func makeRecoveryDirectory() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return root
    }

    func test_additiveAndReplacementRestore_preserveLastNameOnlyClientAndZeroAmountTransaction() async throws {
        let root = try makeRecoveryDirectory()
        try usePersistentStore(in: root)
        let recordDate = date(2026, 3, 1)
        let client = Client(firstName: "", lastName: "Meadow Stables")
        let horse = Horse(name: "Juniper")
        let transaction = Transaction(amount: 0, date: recordDate, memo: "Complimentary board", category: .boarding, type: .income)
        let lesson = Lesson(date: recordDate, duration: 45)
        let invoice = Invoice(startDate: recordDate, endDate: recordDate, totalAmount: 0, createdAt: recordDate,
                              pdfData: Data("%PDF-1.4 invoice".utf8))
        let contract = ClientDocument(title: "Contract", documentType: .pdf, fileData: Data("%PDF-1.4 contract".utf8))
        contract.createdAt = recordDate
        context.insert(client)
        context.insert(horse)
        context.insert(transaction)
        context.insert(lesson)
        context.insert(invoice)
        context.insert(contract)
        horse.clients = [client]
        transaction.client = client
        lesson.client = client
        lesson.horse = horse
        invoice.client = client
        contract.client = client
        try context.save()
        let before = try snapshot()
        let expected = try recordCount(before)
        let folder = try await exportAllData()

        try wipe()
        let additive = try await restore(folder)
        XCTAssertEqual(additive.imported, expected)
        XCTAssertEqual(additive.skipped, 0)
        XCTAssertEqual(try snapshot(), before)

        context.insert(Horse(name: "Added after the export"))
        try context.save()
        let recovery = ReplacementRestore(directory: root.appendingPathComponent("recovery"))
        let replacement = try recovery.replace(from: folder, in: container, keepDocuments: false, progress: nil, step: nil)
        XCTAssertEqual(replacement.imported, expected)
        XCTAssertEqual(replacement.skipped, 0)
        XCTAssertEqual(try snapshot(), before)
    }

    func test_replacementRejectsAnEmptyExportBeforeDeletion() async throws {
        let root = try makeRecoveryDirectory()
        try usePersistentStore(in: root)
        let folder = try await exportAllData()
        try seed()
        let before = try snapshot()
        let recovery = ReplacementRestore(directory: root.appendingPathComponent("recovery"))
        XCTAssertThrowsError(try recovery.replace(from: folder, in: container, keepDocuments: false, progress: nil, step: nil)) {
            XCTAssertEqual($0 as? DataRestoreService.RestoreError, .incompleteExport)
        }
        XCTAssertFalse(recovery.hasPending)
        XCTAssertEqual(try snapshot(), before)
    }

    func test_replacement_rejectsTruncatedRowsAndSubstitutedAttachmentsBeforeAnyDeletion() async throws {
        let root = try makeRecoveryDirectory()
        try usePersistentStore(in: root)
        try seed()
        let before = try snapshot()
        let recovery = ReplacementRestore(directory: root.appendingPathComponent("recovery"))
        let folder = try await exportAllData()
        let (manifest, _) = try XCTUnwrap(AllDataManifest.load(in: folder, required: true))
        XCTAssertEqual(manifest.version, 1)
        XCTAssertEqual(manifest.files["weight_entries.csv"]?.rows, 3)
        XCTAssertEqual(manifest.files.values.filter { $0.rows == nil }.count, seededFiles)

        let csv = folder.appendingPathComponent("weight_entries.csv")
        let originalCSV = try Data(contentsOf: csv)
        let records = try String(contentsOf: csv, encoding: .utf8).split(whereSeparator: \.isNewline)
        try (records.dropLast().joined(separator: "\n") + "\n").write(to: csv, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try recovery.replace(from: folder, in: container, keepDocuments: false, progress: nil, step: nil))
        XCTAssertFalse(recovery.hasPending)
        XCTAssertEqual(try snapshot(), before)

        try originalCSV.write(to: csv)
        let path = try XCTUnwrap(manifest.files.first { $0.value.rows == nil && $0.value.bytes > 0 }?.key)
        let attachment = folder.appendingPathComponent(path)
        var replacement = try Data(contentsOf: attachment)
        replacement[0] ^= 0xFF
        try replacement.write(to: attachment)
        XCTAssertThrowsError(try recovery.replace(from: folder, in: container, keepDocuments: false, progress: nil, step: nil))
        XCTAssertFalse(recovery.hasPending)
        XCTAssertEqual(try snapshot(), before)
    }

    func test_replacement_rejectsLegacyAndBudgetBeforeCreatingJournal() async throws {
        let root = try makeRecoveryDirectory()
        try usePersistentStore(in: root)
        try seed()
        let before = try snapshot()
        let folder = try await exportAllData()
        var recovery = ReplacementRestore(directory: root.appendingPathComponent("recovery"), budget: 1)
        XCTAssertThrowsError(try recovery.replace(from: folder, in: container, keepDocuments: false, progress: nil, step: nil)) {
            XCTAssertEqual($0 as? ReplacementRestore.Error, .budgetExceeded)
        }
        recovery.budget = ReplacementRestore.byteBudget
        try makeLegacy(folder)
        XCTAssertThrowsError(try recovery.replace(from: folder, in: container, keepDocuments: false, progress: nil, step: nil)) {
            XCTAssertEqual($0 as? ReplacementRestore.Error, .legacyBundle)
        }
        XCTAssertFalse(recovery.hasPending)
        XCTAssertEqual(try snapshot(), before)
        let additive = try await restore(folder)
        XCTAssertEqual(additive.imported, 0)
    }

    func test_validation_countsAttachmentsLikeARestoreWithoutReadingThem() async throws {
        try seed()
        let folder = try await exportAllData()
        let trial = try ModelContainer(for: BarnHubSchema.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let restorer = DataRestoreService.Restorer(root: folder, container: trial, options: options,
                                                   replacement: true, validateOnly: true)
        let result = try restorer.run(progress: nil, step: nil)

        XCTAssertEqual(result.filesRestored, seededFiles)
        XCTAssertEqual(result.filesMissing, 0)
        XCTAssertEqual(result.imported, try recordCount(snapshot()))
        let check = ModelContext(trial)
        XCTAssertTrue(try check.fetch(FetchDescriptor<Horse>()).allSatisfy { $0.photoData == nil && $0.thumbnailData == nil })
        XCTAssertTrue(try check.fetch(FetchDescriptor<FeedProduct>()).allSatisfy { $0.photoData == nil && $0.thumbnailData == nil })
        XCTAssertTrue(try check.fetch(FetchDescriptor<Invoice>()).allSatisfy { $0.pdfData == nil })
        XCTAssertTrue(try check.fetch(FetchDescriptor<HorseDocument>()).allSatisfy { $0.fileData == nil })
        XCTAssertTrue(try check.fetch(FetchDescriptor<ClientDocument>()).allSatisfy { $0.fileData == nil })
        XCTAssertNoThrow(try DataRestoreService.validateReplacement(in: folder, options: options))
    }

    func test_validation_rejectsSkippedRowsAndMissingOrUnsafeAttachments() async throws {
        try seed()
        let folder = try await exportAllData()
        let manager = FileManager.default
        func assertRejected(_ label: String) {
            XCTAssertThrowsError(try DataRestoreService.validateReplacement(in: folder, options: options), label) {
                XCTAssertEqual($0 as? DataRestoreService.RestoreError, .incompleteExport, label)
            }
        }
        func edit(_ name: String, _ change: (String) -> String, then check: () -> Void) throws {
            let url = folder.appendingPathComponent(name)
            let original = try String(contentsOf: url, encoding: .utf8)
            let changed = change(original)
            XCTAssertNotEqual(changed, original, name)
            try changed.write(to: url, atomically: true, encoding: .utf8)
            check()
            try original.write(to: url, atomically: true, encoding: .utf8)
        }
        let photo = "Photos/Feed/Senior_Feed.jpg"
        try edit("weight_entries.csv", { $0 + "bad,row\n" }) { assertRejected("malformed row") }
        try edit("feed_products.csv", { $0.replacingOccurrences(of: photo, with: "../../outside.jpg") }) {
            assertRejected("path outside the folder")
        }

        let url = folder.appendingPathComponent(photo)
        let aside = folder.appendingPathComponent("aside.jpg")
        try manager.moveItem(at: url, to: aside)
        assertRejected("missing file")
        try manager.createSymbolicLink(at: url, withDestinationURL: aside)
        assertRejected("symbolic link")
        try manager.removeItem(at: url)
        try manager.createDirectory(at: url, withIntermediateDirectories: false)
        assertRejected("directory")
        try manager.removeItem(at: url)
        try manager.moveItem(at: aside, to: url)

        try manager.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
        XCTAssertThrowsError(try DataRestoreService.validateReplacement(in: folder, options: options), "unreadable file")
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        XCTAssertNoThrow(try DataRestoreService.validateReplacement(in: folder, options: options))
    }

    func test_replacement_stopsBeforeDeletionWithoutRoomForTheRestore() async throws {
        let root = try makeRecoveryDirectory()
        try usePersistentStore(in: root)
        try seed()
        let before = try snapshot()
        let folder = try await exportAllData()
        var recovery = ReplacementRestore(directory: root.appendingPathComponent("recovery"))
        recovery.availableCapacity = { _ in 1 }
        XCTAssertThrowsError(try recovery.replace(from: folder, in: container, keepDocuments: false, progress: nil, step: nil)) {
            XCTAssertEqual(($0 as? CocoaError)?.code, .fileWriteOutOfSpace)
        }
        XCTAssertFalse(recovery.hasPending)
        XCTAssertEqual(try snapshot(), before)
    }

    func test_replacement_rejectsOversizedAttachmentBeforeStaging() async throws {
        let root = try makeRecoveryDirectory()
        try usePersistentStore(in: root)
        try seed()
        let before = try snapshot()
        let folder = try await exportAllData()
        let (manifest, _) = try XCTUnwrap(AllDataManifest.load(in: folder, required: true))
        let path = try XCTUnwrap(manifest.files.first { $0.value.rows == nil }?.key)
        let url = folder.appendingPathComponent(path)
        let attachment = try FileHandle(forWritingTo: url)
        try attachment.truncate(atOffset: UInt64(DocumentImport.maxFileSize + 1))
        try attachment.close()
        try makeLegacy(folder)
        XCTAssertThrowsError(try AllDataManifest.write(in: folder, options: options)) {
            guard let error = $0 as? DocumentImport.ImportError, case .fileTooLarge(let bytes) = error else {
                return XCTFail("Expected the export to report the attachment size")
            }
            XCTAssertEqual(bytes, DocumentImport.maxFileSize + 1)
        }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        try replaceManifestEntry(in: folder, manifest: manifest, path: path, data: data)

        XCTAssertThrowsError(try AllDataManifest.load(in: folder, required: true)) {
            XCTAssertEqual($0 as? ReplacementRestore.Error, .invalidBundle)
        }
        let recovery = ReplacementRestore(directory: root.appendingPathComponent("recovery"))
        XCTAssertThrowsError(try recovery.replace(from: folder, in: container, keepDocuments: false, progress: nil, step: nil)) {
            XCTAssertEqual($0 as? ReplacementRestore.Error, .invalidBundle)
        }
        XCTAssertFalse(recovery.hasPending)
        XCTAssertEqual(try snapshot(), before)
    }

    /// Rewrites one CSV of an export and lists its new bytes in the manifest,
    /// so only the checks on its contents can object.
    private func rewrite(_ kind: CSVExportKind, in folder: URL, _ change: (inout [[String]]) -> Void) throws {
        let name = "\(kind.rawValue).csv"
        let url = folder.appendingPathComponent(name)
        let reader = try CSVReader(url: url)
        var table: [[String]] = []
        while let row = try reader.nextRow() { table.append(row) }
        change(&table)
        let writer = try CSVWriter(url: url)
        for row in table { try writer.writeRow(row) }
        try writer.finish()

        let data = try Data(contentsOf: url)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        try relist(name, in: folder) {
            AllDataManifest.Entry(bytes: Int64(data.count), sha256: digest, rows: $0?.rows)
        }
    }

    private func relist(_ name: String, in folder: URL,
                        _ entry: (AllDataManifest.Entry?) -> AllDataManifest.Entry?) throws {
        let (manifest, _) = try XCTUnwrap(AllDataManifest.load(in: folder, required: true))
        var files = manifest.files
        files[name] = entry(files[name])
        let updated = AllDataManifest(version: manifest.version, timeZone: manifest.timeZone,
                                      locale: manifest.locale, files: files)
        try JSONEncoder().encode(updated).write(to: folder.appendingPathComponent(AllDataManifest.fileName))
    }

    private func dropColumns(_ names: [String], from kind: CSVExportKind, in folder: URL) throws {
        try rewrite(kind, in: folder) { table in
            let dropped = names.compactMap { table[0].firstIndex(of: $0) }.sorted(by: >)
            XCTAssertEqual(dropped.count, names.count)
            for row in table.indices {
                for column in dropped { table[row].remove(at: column) }
            }
        }
    }

    func test_v1Columns_stillExistInTheCurrentExport() {
        for (kind, columns) in AllDataManifest.v1Columns {
            XCTAssertTrue(Set(columns).isSubset(of: DataExportService.bundleHeader(for: kind)), kind.rawValue)
        }
    }

    func test_v1BackupWithoutOptionalColumns_verifiesAndRestoresBothWays() async throws {
        let root = try makeRecoveryDirectory()
        try usePersistentStore(in: root)
        try seed()
        let expected = try recordCount(try snapshot())
        let folder = try await exportAllData()
        try dropColumns(["Gender"], from: .horses, in: folder)
        try dropColumns(["Repeats"], from: .vetRecords, in: folder)
        try dropColumns(["Notification Key", "Recurrence"], from: .reminders, in: folder)
        let (manifest, _) = try XCTUnwrap(AllDataManifest.load(in: folder, required: true))
        XCTAssertNoThrow(try manifest.verify(in: folder))

        try wipe()
        let additive = try await restore(folder)
        XCTAssertEqual(additive.imported, expected)
        XCTAssertEqual(additive.skipped, 0)

        let recovery = ReplacementRestore(directory: root.appendingPathComponent("recovery"))
        let replaced = try recovery.replace(from: folder, in: container, keepDocuments: false, progress: nil, step: nil)
        XCTAssertEqual(replaced.imported, expected)
        XCTAssertEqual(replaced.skipped, 0)
        XCTAssertFalse(recovery.hasPending)
        let horses = try ModelContext(container).fetch(FetchDescriptor<Horse>())
        XCTAssertEqual(horses.count, 3)
        XCTAssertTrue(horses.allSatisfy { $0.genderRaw == Horse(name: "New").genderRaw })
    }

    func test_v1Backup_rejectsBadHeadersAndRowsDespiteMatchingChecksums() async throws {
        try seed()
        let changes: [(String, (inout [[String]]) -> Void)] = [
            ("no ID", { table in table = table.map { Array($0.dropFirst()) } }),
            ("ID not first", { table in table = table.map { Array($0.dropFirst()) + [$0[0]] } }),
            ("unknown column", { table in table = table.enumerated().map { $1 + [$0 == 0 ? "Future" : ""] } }),
            ("repeated column", { table in table = table.enumerated().map { $1 + [$0 == 0 ? "cost" : ""] } }),
            ("blank column", { table in table = table.enumerated().map { $1 + [""] } }),
            ("required column missing", { table in
                let cost = table[0].firstIndex(of: "Cost")!
                for row in table.indices { table[row].remove(at: cost) }
            }),
            ("short row", { table in table[1].removeLast() }),
            ("missing row", { table in table.removeLast() }),
        ]
        for (label, change) in changes {
            let folder = try await exportAllData()
            try rewrite(.vetRecords, in: folder, change)
            let (manifest, _) = try XCTUnwrap(AllDataManifest.load(in: folder, required: true))
            XCTAssertThrowsError(try manifest.verify(in: folder), label) {
                XCTAssertEqual($0 as? ReplacementRestore.Error, .invalidBundle, label)
            }
        }

        let folder = try await exportAllData()
        try relist("vet_records.csv", in: folder) { _ in nil }
        XCTAssertThrowsError(try AllDataManifest.load(in: folder, required: true)) {
            XCTAssertEqual($0 as? ReplacementRestore.Error, .invalidBundle)
        }
    }

    func test_oversizedCSVRowFailsLegacyAndManifestedRestore() async throws {
        try seed()
        let folder = try await exportAllData()
        let (manifest, _) = try XCTUnwrap(AllDataManifest.load(in: folder, required: true))
        let name = "clients.csv"
        let url = folder.appendingPathComponent(name)
        var csv = try Data(contentsOf: url)
        csv.append(contentsOf: "\"".utf8)
        csv.append(Data(repeating: 0x78, count: CSVReader.maxRowBytes))
        try csv.write(to: url)
        try replaceManifestEntry(in: folder, manifest: manifest, path: name, data: csv)
        try wipe()

        for format in ["manifested", "legacy"] {
            do {
                _ = try await restore(folder)
                XCTFail("Expected the oversized row in the \(format) restore to be rejected")
            } catch let error as CSVReaderError {
                XCTAssertEqual(error, .rowTooLarge)
            }
            XCTAssertEqual(try ModelContext(container).fetchCount(FetchDescriptor<Horse>()), 0)
            if format == "manifested" { try makeLegacy(folder) }
        }
    }

    private func replaceManifestEntry(in folder: URL, manifest: AllDataManifest, path: String, data: Data) throws {
        var entries = manifest.files
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        entries[path] = AllDataManifest.Entry(bytes: Int64(data.count), sha256: digest, rows: manifest.files[path]?.rows)
        let updated = AllDataManifest(version: manifest.version, timeZone: manifest.timeZone, locale: manifest.locale, files: entries)
        try JSONEncoder().encode(updated).write(to: folder.appendingPathComponent(AllDataManifest.fileName))
    }
    func test_danglingManifestIsRejectedInsteadOfRestoredAsLegacy() async throws {
        let root = try makeRecoveryDirectory()
        try usePersistentStore(in: root)
        try seed()
        let before = try snapshot()
        let folder = try await exportAllData()
        try makeLegacy(folder)
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent(AllDataManifest.fileName),
                                                    withDestinationURL: root.appendingPathComponent("missing.json"))
        let recovery = ReplacementRestore(directory: root.appendingPathComponent("recovery"))

        XCTAssertThrowsError(try recovery.replace(from: folder, in: container, keepDocuments: false, progress: nil, step: nil)) {
            XCTAssertEqual($0 as? ReplacementRestore.Error, .invalidBundle)
        }
        do {
            _ = try await restore(folder)
            XCTFail("A broken manifest should be rejected")
        } catch let error as ReplacementRestore.Error {
            XCTAssertEqual(error, .invalidBundle)
        }
        XCTAssertFalse(recovery.hasPending)
        XCTAssertEqual(try snapshot(), before)
    }

    func test_replacementKeepsDocumentsAddedAfterExportAcrossRelaunch() async throws {
        let root = try makeRecoveryDirectory()
        try usePersistentStore(in: root)
        let horse = Horse(name: "Juniper")
        let client = Client(firstName: "Test", lastName: "Rider")
        context.insert(horse)
        context.insert(client)
        horse.clients = [client]
        context.insert(SupplyItem(name: "Hay"))
        try context.save()
        let folder = try await exportAllData()

        // These files cannot be recovered from the export if deletion removes them.
        let horseDoc = HorseDocument(title: "Papers", documentType: .pdf, fileData: Data([1, 2]))
        let clientDoc = ClientDocument(title: "Contract", documentType: .pdf, fileData: Data([3, 4]))
        context.insert(horseDoc)
        context.insert(clientDoc)
        horseDoc.horse = horse
        clientDoc.client = client
        context.insert(BarnNote(content: "Remove this note", date: .now))
        try context.save()
        let recovery = ReplacementRestore(directory: root.appendingPathComponent("recovery"))
        XCTAssertThrowsError(try recovery.replace(from: folder, in: container, keepDocuments: true, progress: nil, step: nil) {
            if $0 == .restoreSaved { throw CocoaError(.userCancelled) }
        }) { XCTAssertEqual(($0 as? CocoaError)?.code, .userCancelled) }
        XCTAssertTrue(recovery.hasPending)
        try usePersistentStore(in: root)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<HorseDocument>()), 1)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<ClientDocument>()), 1)
        _ = try recovery.resume(in: container)
        let check = ModelContext(container)
        let papers = try check.fetch(FetchDescriptor<HorseDocument>())
        let contracts = try check.fetch(FetchDescriptor<ClientDocument>())
        XCTAssertEqual(papers.count, 1)
        XCTAssertEqual(contracts.count, 1)
        XCTAssertEqual(papers.first?.fileData, Data([1, 2]))
        XCTAssertEqual(contracts.first?.fileData, Data([3, 4]))
        XCTAssertEqual(papers.first?.horse?.name, "Juniper")
        XCTAssertEqual(contracts.first?.client?.lastName, "Rider")
        XCTAssertEqual(papers.first?.horse?.clients?.first?.lastName, "Rider")
        XCTAssertEqual(try check.fetchCount(FetchDescriptor<Horse>()), 1)
        XCTAssertEqual(try check.fetchCount(FetchDescriptor<Client>()), 1)
        XCTAssertEqual(try check.fetchCount(FetchDescriptor<BarnNote>()), 0)
        XCTAssertFalse(recovery.hasPending)
    }

    func test_discardPendingRemovesRecoveryFilesAndCanBeRetried() throws {
        let root = try makeRecoveryDirectory()
        let recovery = ReplacementRestore(directory: root)
        for name in ["pending", "staging"] {
            let folder = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data([1]).write(to: folder.appendingPathComponent("backup"))
        }
        XCTAssertTrue(recovery.hasPending)

        XCTAssertThrowsError(try recovery.discardPending { checkpoint in
            XCTAssertEqual(checkpoint, .discardStarted)
            throw CocoaError(.userCancelled)
        }) { XCTAssertEqual(($0 as? CocoaError)?.code, .userCancelled) }
        XCTAssertFalse(recovery.hasPending)
        let reopened = ReplacementRestore(directory: root)
        XCTAssertTrue(reopened.needsDiscardCleanup)

        try reopened.discardPending()
        XCTAssertFalse(reopened.needsDiscardCleanup)
        XCTAssertFalse(recovery.hasPending)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [])
        XCTAssertNoThrow(try recovery.discardPending())
    }

    func test_replacementStopsBeforeDeletionIfRetainedDocumentIsMissingAndCanBeDiscarded() async throws {
        let root = try makeRecoveryDirectory()
        try usePersistentStore(in: root)
        context.insert(SupplyItem(name: "Hay"))
        try context.save()
        let folder = try await exportAllData()
        let papers = HorseDocument(title: "Papers", fileData: Data([1, 2]))
        context.insert(papers)
        try context.save()
        let recovery = ReplacementRestore(directory: root.appendingPathComponent("recovery"))
        XCTAssertThrowsError(try recovery.replace(from: folder, in: container, keepDocuments: true, progress: nil, step: nil) {
            if $0 == .deletionSaved { throw CocoaError(.userCancelled) }
        }) { XCTAssertEqual(($0 as? CocoaError)?.code, .userCancelled) }
        try usePersistentStore(in: root)
        context.delete(try XCTUnwrap(context.fetch(FetchDescriptor<HorseDocument>()).first))
        context.insert(BarnNote(content: "Should survive the failed retry", date: .now))
        try context.save()
        XCTAssertThrowsError(try recovery.resume(in: container)) {
            XCTAssertEqual($0 as? ReplacementRestore.Error, .noPersistentStore)
        }
        XCTAssertTrue(recovery.hasPending)
        XCTAssertEqual(try ModelContext(container).fetchCount(FetchDescriptor<BarnNote>()), 1)

        try recovery.discardPending()
        XCTAssertFalse(recovery.hasPending)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: recovery.directory.path), [])
        XCTAssertEqual(try ModelContext(container).fetchCount(FetchDescriptor<BarnNote>()), 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))
    }

    func test_replacement_reopensSameStoreAfterInterruptedDeleteAndDiskErrorDuringRestore() async throws {
        let root = try makeRecoveryDirectory()
        try usePersistentStore(in: root)
        try seed()
        let expected = try snapshot()
        let folder = try await exportAllData()
        for index in 0...RecordRemoval.deletesPerSave {
            context.insert(SupplyItem(name: "Old item \(index)"))
        }
        try context.save()
        let recovery = ReplacementRestore(directory: root.appendingPathComponent("recovery"))
        let interrupted = CocoaError(.userCancelled)
        XCTAssertThrowsError(try recovery.replace(from: folder, in: container, keepDocuments: true, progress: nil, step: nil) {
            if $0 == .deletionSaved {
                let remaining = try ModelContext(self.container).fetchCount(FetchDescriptor<SupplyItem>())
                if remaining == 2 { throw interrupted }
            }
        }) {
            XCTAssertEqual(($0 as? CocoaError)?.code, .userCancelled)
        }
        XCTAssertTrue(recovery.hasPending)
        XCTAssertEqual(try ModelContext(container).fetchCount(FetchDescriptor<SupplyItem>()), 2)
        // The picker URL is gone at relaunch. Replay uses the journal's verified copy.
        try FileManager.default.removeItem(at: folder)
        try usePersistentStore(in: root)

        var saves = 0
        XCTAssertThrowsError(try recovery.resume(in: container, checkpoint: {
            if $0 == .restoreSaved {
                saves += 1
                if saves == 10 { throw CocoaError(.fileWriteOutOfSpace) }
            }
        })) {
            XCTAssertEqual(($0 as? CocoaError)?.code, .fileWriteOutOfSpace)
        }
        XCTAssertTrue(recovery.hasPending)
        XCTAssertEqual(saves, 10)
        XCTAssertNotEqual(try snapshot(), expected)

        try usePersistentStore(in: root)
        let result = try recovery.resume(in: container)
        XCTAssertEqual(result.skipped, 0)
        XCTAssertEqual(result.filesMissing, 0)
        XCTAssertFalse(recovery.hasPending)
        XCTAssertEqual(try snapshot(), expected)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: recovery.directory.path), [])
    }

}
