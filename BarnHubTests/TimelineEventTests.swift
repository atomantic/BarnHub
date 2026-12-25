import CoreData
import SwiftData
import XCTest
@testable import BarnHub

final class TimelineEventTests: XCTestCase {
    func testTimelineEventTypeProperties() {
        XCTAssertEqual(TimelineEventType.vet.label, "Vet")
        XCTAssertEqual(TimelineEventType.farrier.label, "Farrier")
        XCTAssertEqual(TimelineEventType.dentist.label, "Dentist")
        XCTAssertEqual(TimelineEventType.weight.label, "Weight")

        XCTAssertEqual(TimelineEventType.vet.icon, "cross.case.fill")
        XCTAssertEqual(TimelineEventType.farrier.icon, "hammer.fill")
        XCTAssertEqual(TimelineEventType.dentist.icon, "mouth.fill")
        XCTAssertEqual(TimelineEventType.weight.icon, "scalemass.fill")
    }

    func testAllCasesIncludesAll() {
        XCTAssertEqual(TimelineEventType.allCases.count, 4)
        XCTAssertTrue(TimelineEventType.allCases.contains(.vet))
        XCTAssertTrue(TimelineEventType.allCases.contains(.farrier))
        XCTAssertTrue(TimelineEventType.allCases.contains(.dentist))
        XCTAssertTrue(TimelineEventType.allCases.contains(.weight))
    }

    func testTimelineEventCreation() {
        let event = TimelineEvent(
            id: "vet-123",
            date: .now,
            type: .vet,
            title: "Annual Vaccines",
            subtitle: "Dr. Chen",
            detail: "Next due: 03/01/2027",
            cost: 250.0
        )

        XCTAssertEqual(event.id, "vet-123")
        XCTAssertEqual(event.type, .vet)
        XCTAssertEqual(event.title, "Annual Vaccines")
        XCTAssertEqual(event.subtitle, "Dr. Chen")
        XCTAssertEqual(event.detail, "Next due: 03/01/2027")
        XCTAssertEqual(event.cost, 250.0)
    }

    func testTimelineEventNilOptionals() {
        let event = TimelineEvent(
            id: "weight-456",
            date: .now,
            type: .weight,
            title: "1100 lbs",
            subtitle: "Weight recorded",
            detail: nil,
            cost: nil
        )

        XCTAssertNil(event.detail)
        XCTAssertNil(event.cost)
    }

    @MainActor
    func testPagesCoverLongHistoryInOrderWithoutDuplicates() async throws {
        let container = try ModelContainer(for: BarnHubSchema.schema, configurations: testStore())
        let context = container.mainContext
        let horse = Horse(name: "Page test")
        let otherHorse = Horse(name: "Other horse")
        context.insert(horse)
        context.insert(otherHorse)
        let newest = Date(timeIntervalSinceReferenceDate: 10_000)
        let weights = (0..<2_000).map { index in
            // More same-date entries than fit on a page.
            WeightEntry(date: newest.addingTimeInterval(-Double(index / 75)), weight: Double(1_000 + index))
        }
        weights.forEach { context.insert($0) }
        horse.weightEntries = weights

        let vet = VetRecord(date: newest, descriptionText: "Vaccination")
        let farrier = FarrierVisit(date: newest.addingTimeInterval(-1), serviceDescription: "Trim")
        let dentist = DentistVisit(date: newest.addingTimeInterval(-2), serviceDescription: "Dental exam")
        let otherWeight = WeightEntry(date: newest.addingTimeInterval(60), weight: 999)
        context.insert(vet)
        context.insert(farrier)
        context.insert(dentist)
        context.insert(otherWeight)
        vet.horse = horse
        farrier.horse = horse
        dentist.horse = horse
        otherWeight.horse = otherHorse
        try context.save()
        let expectedIDs = Set(weights.map { "weight-\($0.persistentModelID)" } + [
            "vet-\(vet.persistentModelID)", "farrier-\(farrier.persistentModelID)", "dentist-\(dentist.persistentModelID)",
        ])

        let allTypes = Set(TimelineEventType.allCases)
        var page = try await HealthTimelinePage.load(in: container, horseID: horse.persistentModelID, filters: allTypes)
        XCTAssertEqual(page.events.count, HealthTimelinePage.size)
        XCTAssertEqual(page.events.first?.date, newest)
        var events = page.events
        while let offsets = page.nextOffsets, events.count <= expectedIDs.count {
            page = try await HealthTimelinePage.load(
                in: container, horseID: horse.persistentModelID, filters: allTypes, offsets: offsets
            )
            XCTAssertFalse(page.events.isEmpty)
            guard !page.events.isEmpty else { break }
            events += page.events
        }
        XCTAssertNil(page.nextOffsets)
        XCTAssertEqual(events.count, expectedIDs.count)
        XCTAssertEqual(Set(events.map(\.id)), expectedIDs)
        XCTAssertEqual(events.map(\.date), events.map(\.date).sorted(by: >))

        let filtered = try await HealthTimelinePage.load(
            in: container, horseID: horse.persistentModelID, filters: [.vet, .dentist]
        )
        XCTAssertEqual(filtered.events.map(\.title), ["Vaccination", "Dental exam"])
        XCTAssertNil(filtered.nextOffsets)
    }

    @MainActor
    func testOpenTimelineRefreshesAfterLocalSaveAndRemoteChange() async throws {
        let configuration = try testStore()
        let container = try ModelContainer(for: BarnHubSchema.schema, configurations: configuration)
        let context = container.mainContext
        let horse = Horse(name: "Refresh test")
        let date = Date(timeIntervalSinceReferenceDate: 10_000)
        let vet = VetRecord(date: date, descriptionText: "Initial vet record")
        let farrier = FarrierVisit(date: date, serviceDescription: "Initial farrier record")
        let dentist = DentistVisit(date: date, serviceDescription: "Initial dentist record")
        context.insert(horse)
        context.insert(vet)
        context.insert(farrier)
        context.insert(dentist)
        vet.horse = horse
        farrier.horse = horse
        dentist.horse = horse
        try context.save()

        let horseID = horse.persistentModelID
        let filters = Set(TimelineEventType.allCases)
        let initial = try await HealthTimelinePage.load(in: container, horseID: horseID, filters: filters)
        XCTAssertEqual(initial.events.map(\.title), ["Initial vet record", "Initial farrier record", "Initial dentist record"])

        let localSave = expectation(description: "An open timeline receives a local save")
        let remoteChange = expectation(description: "An open timeline receives the remote store change signal")
        var saves = 0
        let subscription = HealthTimelinePage.changes(in: container).sink {
            saves += 1
            if saves == 1 { localSave.fulfill() }
            if saves == 2 { remoteChange.fulfill() }
        }
        defer { subscription.cancel() }

        let weight = WeightEntry(date: date.addingTimeInterval(10), weight: 900)
        context.insert(weight)
        weight.horse = horse
        vet.descriptionText = "Edited vet record"
        farrier.serviceDescription = "Edited farrier record"
        dentist.serviceDescription = "Edited dentist record"
        XCTAssertTrue(context.saveWithLogging())
        await fulfillment(of: [localSave], timeout: 3)

        let refreshed = try await HealthTimelinePage.load(in: container, horseID: horseID, filters: filters)
        XCTAssertEqual(refreshed.events.map(\.title), [
            "900 lbs", "Edited vet record", "Edited farrier record", "Edited dentist record",
        ])

        // Save through a second container so the timeline's local-save
        // subscription cannot satisfy the remote-change expectation.
        let storeChange = expectation(forNotification: .NSPersistentStoreRemoteChange, object: nil) { notice in
            let url = notice.userInfo?[NSPersistentStoreURLKey] as? URL
            return url?.standardizedFileURL == configuration.url.standardizedFileURL
        }
        let externalContainer = try ModelContainer(for: BarnHubSchema.schema, configurations: configuration)
        let writer = ModelContext(externalContainer)
        writer.autosaveEnabled = false
        let editedWeight = try XCTUnwrap(writer.fetch(FetchDescriptor<WeightEntry>()).first)
        editedWeight.weight = 925
        editedWeight.date = date.addingTimeInterval(-10)
        try writer.save()
        await fulfillment(of: [storeChange, remoteChange], timeout: 3)

        let imported = try await HealthTimelinePage.load(in: container, horseID: horseID, filters: filters)
        XCTAssertEqual(imported.events.map(\.title), [
            "Edited vet record", "Edited farrier record", "Edited dentist record", "925 lbs",
        ])
    }

    private func testStore() throws -> ModelConfiguration {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return ModelConfiguration(url: directory.appendingPathComponent("timeline.store"), cloudKitDatabase: .none)
    }
}
