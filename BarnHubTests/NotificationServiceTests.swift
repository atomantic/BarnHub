import XCTest
import CoreData
import CryptoKit
import os
import SwiftData
import UserNotifications
@testable import BarnHub

private extension XCTestCase {
    /// A local store on disk, removed when the test ends.
    func makeOnDiskContainer() throws -> ModelContainer {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let configuration = ModelConfiguration(url: directory.appending(path: "barn.store"), cloudKitDatabase: .none)
        return try ModelContainer(for: BarnHubSchema.schema, configurations: configuration)
    }
}

/// In-memory stand-in for `UNUserNotificationCenter`. Unlike iOS it keeps every
/// request, so tests can assert that the service itself stays under the limit.
final class FakeNotificationCenter: NotificationCenterScheduling {
    var status: UNAuthorizationStatus = .authorized
    private(set) var requests: [String: UNNotificationRequest] = [:]
    private(set) var deliveredIdentifiers: Set<String> = []
    private(set) var addCount = 0
    private(set) var removeCount = 0
    var didAdd: ((UNNotificationRequest) -> Void)?
    var didRemove: (() -> Void)?
    /// Awaited inside `add`, to hold a sync pass there.
    var beforeAdd: (() async -> Void)?

    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool { status == .authorized }
    func currentAuthorizationStatus() async -> UNAuthorizationStatus { status }
    func pendingNotificationRequests() async -> [UNNotificationRequest] { Array(requests.values) }
    func deliveredNotificationIdentifiers() async -> [String] { Array(deliveredIdentifiers) }

    func removeDeliveredNotifications(withIdentifiers identifiers: [String]) {
        deliveredIdentifiers.subtract(identifiers)
    }

    func add(_ request: UNNotificationRequest) async throws {
        await beforeAdd?()
        requests[request.identifier] = request
        addCount += 1
        didAdd?(request)
    }

    func removeAllPendingNotificationRequests() { requests = [:] }
    func removeAllDeliveredNotifications() { deliveredIdentifiers = [] }

    func removePendingNotificationRequests(withIdentifiers identifiers: [String]) {
        for identifier in identifiers where requests.removeValue(forKey: identifier) != nil {
            removeCount += 1
            didRemove?()
        }
    }

    /// Simulates the system firing a request.
    func deliver(_ identifier: String) {
        if requests.removeValue(forKey: identifier) != nil {
            deliveredIdentifiers.insert(identifier)
        }
    }

    func resetCounters() {
        addCount = 0
        removeCount = 0
    }
}

@MainActor
final class NotificationServiceTests: XCTestCase {

    private let calendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        return cal
    }()

    /// 10:00 UTC on a fixed day: after the 8:00 item hour and the 7:00 summary hour.
    private var now: Date {
        calendar.date(from: DateComponents(year: 2026, month: 3, day: 10, hour: 10))!
    }

    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUp() async throws {
        try await super.setUp()
        suiteName = "NotificationServiceTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        try await super.tearDown()
    }

    // MARK: - Helpers

    private func makeContext() throws -> ModelContext {
        let container = try ModelContainer(
            for: BarnHubSchema.schema,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        return ModelContext(container)
    }

    private func makeService(_ center: FakeNotificationCenter) -> NotificationService {
        let fixedNow = now
        return NotificationService(center: center, defaults: defaults, calendar: calendar, now: { fixedNow })
    }

    private func day(_ offset: Int, hour: Int = 0, minute: Int = 0) -> Date {
        let start = calendar.startOfDay(for: now)
        let shifted = calendar.date(byAdding: .day, value: offset, to: start)!
        return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: shifted)!
    }

    private func fireDate(_ request: UNNotificationRequest) -> Date? {
        guard let trigger = request.trigger as? UNCalendarNotificationTrigger else { return nil }
        return calendar.date(from: trigger.dateComponents)
    }

    private func itemRequests(_ center: FakeNotificationCenter) -> [UNNotificationRequest] {
        center.requests.values.filter { $0.identifier != NotificationPlanner.summaryIdentifier }
    }

    @discardableResult
    private func addHorse(_ name: String, to context: ModelContext) -> Horse {
        let horse = Horse(name: name)
        context.insert(horse)
        return horse
    }

    /// Writes `rows` to disk, then reopens the store read-only so saves throw.
    private func makeReadOnlyStore(with rows: [Reminder]) throws -> ModelContainer {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "barn.store")
        let writable = try ModelContainer(
            for: BarnHubSchema.schema,
            configurations: ModelConfiguration(url: url, cloudKitDatabase: .none)
        )
        let writer = ModelContext(writable)
        rows.forEach { writer.insert($0) }
        try writer.save()
        return try ModelContainer(
            for: BarnHubSchema.schema,
            configurations: ModelConfiguration(url: url, allowsSave: false, cloudKitDatabase: .none)
        )
    }

    // MARK: - Lessons

    func test_lessonsScheduleOneOffAndRecurringOccurrencesWithinTheWindow() async throws {
        let context = try makeContext()
        let lesson = Lesson(date: day(0, hour: 7, minute: 30), lessonType: .group)
        let client = Client(firstName: "Taylor", lastName: "Rider")
        context.insert(lesson)
        context.insert(client)
        lesson.client = client
        lesson.horse = addHorse("Clover", to: context)
        context.insert(Lesson(date: day(-30), frequency: .weekly, nextDate: day(-6, hour: 14)))
        context.insert(Lesson(date: day(-2), nextDate: day(30, hour: 23)))
        context.insert(Lesson(date: day(31)))
        context.insert(Lesson(date: day(-1)))
        try context.save()

        let center = FakeNotificationCenter()
        let early = day(0, hour: 6)
        let service = NotificationService(center: center, defaults: defaults, calendar: calendar, now: { early })
        await service.sync(context: context)

        let requests = itemRequests(center)
        XCTAssertEqual(requests.compactMap(fireDate).sorted(),
                       [lesson.date] + [1, 8, 15, 22, 29, 30].map { day($0, hour: NotificationPlanner.itemHour) })
        XCTAssertTrue(requests.allSatisfy { $0.content.userInfo["deepLink"] as? String == "barnhub://schedule/lessons" })
        let oneOff = try XCTUnwrap(requests.first { fireDate($0) == lesson.date })
        XCTAssertTrue(oneOff.content.body.contains("Taylor Rider"))
        XCTAssertTrue(oneOff.content.body.contains("Clover"))
        XCTAssertTrue(oneOff.content.body.contains(LessonType.group.displayName))
        XCTAssertEqual(center.requests[NotificationPlanner.summaryIdentifier]?.content.body,
                       NotificationPlanner.summaryBody(overdue: 0, dueToday: 1))

        await makeService(center).sync(context: context)
        XCTAssertFalse(itemRequests(center).contains { $0.identifier == oneOff.identifier })
        XCTAssertEqual(center.requests[NotificationPlanner.summaryIdentifier]?.content.body,
                       NotificationPlanner.summaryBody(overdue: 0, dueToday: 1),
                       "Today's lesson does not count as overdue tomorrow")
    }

    func test_lessonRequestsSurviveReopeningTheStoreAndFollowEditsAndDeletion() async throws {
        let center = FakeNotificationCenter()
        let configuration: ModelConfiguration
        let initial: UNNotificationRequest
        do {
            let container = try makeOnDiskContainer()
            configuration = try XCTUnwrap(container.configurations.first)
            let context = ModelContext(container)
            context.insert(Lesson(date: day(2, hour: 10)))
            try context.save()
            await makeService(center).sync(context: context)
            initial = try XCTUnwrap(itemRequests(center).first)
        }

        let reopened = try ModelContainer(for: BarnHubSchema.schema, configurations: configuration)
        let context = ModelContext(reopened)
        let service = makeService(center)
        center.resetCounters()
        await service.sync(context: context)
        XCTAssertEqual(itemRequests(center).map(\.identifier), [initial.identifier])
        XCTAssertEqual(center.addCount, 0)
        XCTAssertEqual(center.removeCount, 0)

        let lesson = try XCTUnwrap(context.fetch(FetchDescriptor<Lesson>()).first)
        lesson.date = day(2, hour: 14)
        try context.save()
        await service.sync(context: context)
        let edited = try XCTUnwrap(center.requests[initial.identifier])
        XCTAssertNotEqual(edited.content.body, initial.content.body)

        lesson.date = day(3, hour: 14)
        try context.save()
        await service.sync(context: context)
        XCTAssertNil(center.requests[initial.identifier])
        XCTAssertEqual(itemRequests(center).compactMap(fireDate), [day(3, hour: NotificationPlanner.itemHour)])

        context.delete(lesson)
        try context.save()
        await service.sync(context: context)
        XCTAssertTrue(center.requests.isEmpty)
    }

    func test_recurringLessonsShareTheCapWithPendingReminders() async throws {
        let context = try makeContext()
        context.insert(Reminder(title: "Feed", dueDate: day(10)))
        try context.save()
        let center = FakeNotificationCenter()
        let service = makeService(center)
        await service.sync(context: context)
        let reminder = try XCTUnwrap(itemRequests(center).first)

        for _ in 0..<3 {
            context.insert(Lesson(date: day(1, hour: 13), frequency: .daily))
        }
        try context.save()
        // Simulate a form with pending edits, so the sync preserves previously
        // scheduled reminders while it reads the committed lessons.
        context.insert(Reminder(title: "Unsaved", dueDate: day(10)))
        await service.sync(context: context)

        XCTAssertNotNil(center.requests[reminder.identifier])
        XCTAssertEqual(itemRequests(center).count, NotificationPlanner.maxItemRequests)
        XCTAssertNil(center.requests[NotificationPlanner.summaryIdentifier],
                     "Morning summary is left untouched while reminders are deferred")
    }

    // MARK: - Failed saves

    func test_failedReconcileSave_rollsBack() throws {
        let series = UUID()
        let copies = [Reminder(title: "Feed", dueDate: day(2)), Reminder(title: "Feed", dueDate: day(2))]
        for copy in copies {
            copy.seriesID = series
            copy.seriesStep = 1
        }
        let container = try makeReadOnlyStore(with: copies)
        let context = ModelContext(container)

        XCTAssertThrowsError(try ReminderService.reconcile(in: context))

        XCTAssertFalse(context.hasChanges)
        // Ask the store, not `context`: after a rollback SwiftData can keep
        // hiding the deleted copy from the context that deleted it.
        XCTAssertEqual(try ModelContext(container).fetchCount(FetchDescriptor<Reminder>()), 2)
    }

    func test_failedKeyBackfillSave_rollsBack() throws {
        let legacy = Reminder(title: "Legacy row", dueDate: day(2))
        legacy.notificationKey = nil
        let container = try makeReadOnlyStore(with: [legacy])
        let context = ModelContext(container)
        let reminder = try XCTUnwrap(context.fetch(FetchDescriptor<Reminder>()).first)

        XCTAssertThrowsError(try NotificationCandidates.backfill(
            [.init(kind: .reminder, id: reminder.persistentModelID)], in: context
        ))

        XCTAssertFalse(context.hasChanges)
    }

    // MARK: - Deferred reminders

    func test_deferredReminders_leaveMorningSummaryUntouched() async throws {
        let context = try makeContext()
        context.insert(Reminder(title: "Overdue", dueDate: day(-1)))
        try context.save()
        let center = FakeNotificationCenter()
        let service = makeService(center)
        await service.sync(context: context)
        let summary = try XCTUnwrap(center.requests[NotificationPlanner.summaryIdentifier])
        center.resetCounters()

        // An overdue visit would change the counts if the summary were rebuilt.
        let visit = VetRecord(date: day(-10), vetName: "Vet", nextDueDate: day(-1))
        context.insert(visit)
        try context.save()
        context.insert(Horse(name: "Unsaved"))
        await service.sync(context: context)

        XCTAssertTrue(center.requests[NotificationPlanner.summaryIdentifier] === summary)
        XCTAssertEqual(center.addCount, 0)
        XCTAssertEqual(center.removeCount, 0)
    }

    func test_deferredReminders_countTowardTheCap() async throws {
        let context = try makeContext()
        for index in 0..<50 {
            context.insert(Reminder(title: "Reminder \(index)", dueDate: day(1 + index)))
        }
        try context.save()
        let center = FakeNotificationCenter()
        let service = makeService(center)
        await service.sync(context: context)
        XCTAssertEqual(itemRequests(center).count, 50)

        for index in 0..<20 {
            context.insert(VetRecord(date: day(-10), vetName: "Vet", nextDueDate: day(1 + index)))
        }
        try context.save()
        context.insert(Horse(name: "Unsaved"))
        await service.sync(context: context)

        XCTAssertEqual(itemRequests(center).count, NotificationPlanner.maxItemRequests)
        XCTAssertEqual(itemRequests(center).filter { $0.identifier.hasPrefix("reminder-") }.count, 50)
        XCTAssertLessThanOrEqual(center.requests.count, 64)
    }

    // MARK: - Cap

    func test_regularAlertDoesNotFireAgainAsLateAfterRelaunch() async throws {
        let context = try makeContext()
        context.insert(Reminder(title: "Feed", dueDate: day(0)))
        try context.save()
        let center = FakeNotificationCenter()
        let early = day(-1, hour: 14)
        let service = NotificationService(center: center, defaults: defaults, calendar: calendar, now: { early })
        await service.sync(context: context)
        let morning = try XCTUnwrap(itemRequests(center).first)
        center.deliver(morning.identifier)

        context.insert(Reminder(title: "New today", dueDate: day(0)))
        try context.save()
        await makeService(center).sync(context: context)
        XCTAssertEqual(itemRequests(center).map(\.content.body), ["New today"])
    }

    func test_hundredHorsesWithThreeDueDates_staysUnderLimitAndKeepsSoonest() async throws {
        let context = try makeContext()
        var expected: [Date] = []
        for index in 0..<100 {
            let horse = addHorse("Horse \(index)", to: context)
            let vet = VetRecord(date: day(-10), vetName: "Vet", nextDueDate: day(1 + index, hour: 15))
            let farrier = FarrierVisit(date: day(-10), farrierName: "Farrier", nextDueDate: day(40 + index, hour: 9))
            let dentist = DentistVisit(date: day(-10), dentistName: "Dentist", nextDueDate: day(90 + index))
            context.insert(vet); context.insert(farrier); context.insert(dentist)
            vet.horse = horse; farrier.horse = horse; dentist.horse = horse
            expected += [1 + index, 40 + index, 90 + index].map { day($0, hour: NotificationPlanner.itemHour) }
        }
        try context.save()

        let center = FakeNotificationCenter()
        await makeService(center).sync(context: context)

        XCTAssertLessThanOrEqual(center.requests.count, 64)
        XCTAssertEqual(itemRequests(center).count, NotificationPlanner.maxItemRequests)
        let scheduled = itemRequests(center).compactMap(fireDate).sorted()
        XCTAssertEqual(scheduled, Array(expected.sorted().prefix(NotificationPlanner.maxItemRequests)),
                       "Only the soonest due dates are kept")
        XCTAssertNotNil(center.requests[NotificationPlanner.summaryIdentifier],
                        "Room is left for the morning summary")
    }

    // MARK: - Diffing

    func test_staleDeliveredIdentifiers_recognizesItemKeysAndPreservesRemindersDuringPartialScan() {
        let uuid = UUID().uuidString
        let digest = String(repeating: "a", count: 64)
        let reminder = "reminder-\(uuid)-20260310"
        let occurrence = "reminder-series-\(uuid)-12-20260310-late"
        let vet = "vet-\(uuid)-20260310"
        let farrier = "farrier-\(uuid)-20260310-late"
        let dentist = "dentist-\(uuid)-20260310"
        let lesson = "lesson-\(digest)-20260310"
        let summary = NotificationPlanner.summaryIdentifier
        let delivered = [reminder, occurrence, vet, farrier, dentist, lesson, summary,
                         "other-\(uuid)-20260310", "vet-\(uuid)-2026031",
                         "vet-\(String(repeating: "-", count: 36))-20260310",
                         "lesson-deadbeef-20260310"]

        XCTAssertEqual(NotificationPlanner.staleDeliveredIdentifiers(
            delivered: delivered, activeKeys: ["reminder-series-\(uuid)-12", "vet-\(uuid)", "lesson-\(digest)"], includeReminders: true
        ), [reminder, farrier, dentist])
        XCTAssertEqual(NotificationPlanner.staleDeliveredIdentifiers(
            delivered: delivered, activeKeys: [], includeReminders: false
        ), [vet, farrier, dentist, lesson])
        XCTAssertEqual(NotificationPlanner.staleDeliveredIdentifiers(
            delivered: delivered, activeKeys: [], includeReminders: true
        ), [reminder, occurrence, vet, farrier, dentist, lesson, summary])
    }

    func test_deletedLesson_removesDeliveredAlertWhileKeepingActiveLessonAlert() async throws {
        let context = try makeContext()
        let activeHorse = addHorse("Active", to: context)
        let deleted = Lesson(date: day(0, hour: 14))
        let active = Lesson(date: day(0, hour: 16))
        active.horse = activeHorse
        context.insert(deleted)
        context.insert(active)
        try context.save()

        let center = FakeNotificationCenter()
        let service = makeService(center)
        await service.sync(context: context)
        let requests = itemRequests(center)
        XCTAssertEqual(requests.count, 2)
        let kept = try XCTUnwrap(requests.first { $0.content.body.contains("Active") })
        for request in requests { center.deliver(request.identifier) }

        context.delete(deleted)
        try context.save()
        await service.sync(context: context)

        XCTAssertEqual(center.deliveredIdentifiers, [kept.identifier])
    }

    func test_deletedHorseAndCareRecord_removeDeliveredAlertsWhileKeepingActiveCareAlert() async throws {
        let context = try makeContext()
        let removedHorse = addHorse("Removed", to: context)
        let activeHorse = addHorse("Active", to: context)
        let vet = VetRecord(date: day(-5), vetName: "Vet", nextDueDate: day(0))
        let farrier = FarrierVisit(date: day(-5), farrierName: "Farrier", nextDueDate: day(0))
        let dentist = DentistVisit(date: day(-5), dentistName: "Dentist", nextDueDate: day(0))
        context.insert(vet); context.insert(farrier); context.insert(dentist)
        vet.horse = removedHorse
        farrier.horse = activeHorse
        dentist.horse = activeHorse
        try context.save()

        let center = FakeNotificationCenter()
        let service = makeService(center)
        await service.sync(context: context)
        let requests = itemRequests(center)
        XCTAssertEqual(requests.count, 3)
        let active = try XCTUnwrap(requests.first { $0.identifier.hasPrefix("dentist-") })
        for request in requests { center.deliver(request.identifier) }

        context.delete(removedHorse)
        context.delete(farrier)
        try context.save()
        await service.sync(context: context)

        XCTAssertEqual(center.deliveredIdentifiers, [active.identifier])
    }

    func test_deletedAndCompletedReminders_removeDeliveredAlertsWhileKeepingIncompleteAlert() async throws {
        let context = try makeContext()
        let deleted = Reminder(title: "Deleted", dueDate: day(0))
        let completed = Reminder(title: "Completed", dueDate: day(0))
        let active = Reminder(title: "Active", dueDate: day(0))
        for reminder in [deleted, completed, active] { context.insert(reminder) }
        try context.save()

        let center = FakeNotificationCenter()
        let service = makeService(center)
        await service.sync(context: context)
        let requests = itemRequests(center)
        XCTAssertEqual(requests.count, 3)
        let incomplete = try XCTUnwrap(requests.first { $0.content.body == active.title })
        for request in requests { center.deliver(request.identifier) }
        await service.sync(context: context)
        XCTAssertEqual(center.deliveredIdentifiers, Set(requests.map(\.identifier)))

        context.delete(deleted)
        completed.isCompleted = true
        try context.save()
        await service.sync(context: context)

        XCTAssertEqual(center.deliveredIdentifiers, [incomplete.identifier])
    }

    func test_storeEmptiedFromAnotherContext_removesDeliveredItemAndSummary() async throws {
        let context = try makeContext()
        context.insert(Reminder(title: "Feed", dueDate: day(0)))
        try context.save()

        let center = FakeNotificationCenter()
        let service = makeService(center)
        await service.sync(context: context)
        let item = try XCTUnwrap(itemRequests(center).first)
        let summary = NotificationPlanner.summaryIdentifier
        center.deliver(item.identifier)
        center.deliver(summary)
        XCTAssertEqual(center.deliveredIdentifiers, [item.identifier, summary])

        // Simulate the store visible after a remote deletion, without calling
        // the initiating device's cancelAllNotifications().
        let importer = ModelContext(context.container)
        let imported = try XCTUnwrap(importer.fetch(FetchDescriptor<Reminder>()).first)
        importer.delete(imported)
        try importer.save()
        await service.sync(context: context)

        XCTAssertTrue(center.deliveredIdentifiers.isEmpty)
    }

    func test_deletingHorse_removesItsRequestsOnNextSync() async throws {
        let context = try makeContext()
        let keep = addHorse("Keep", to: context)
        let remove = addHorse("Remove", to: context)
        for horse in [keep, remove] {
            let record = VetRecord(date: day(-5), vetName: "Dr. \(horse.name)", nextDueDate: day(10))
            context.insert(record)
            record.horse = horse
        }
        try context.save()

        let center = FakeNotificationCenter()
        let service = makeService(center)
        await service.sync(context: context)
        XCTAssertEqual(itemRequests(center).count, 2)

        context.delete(remove)
        try context.save()
        await service.sync(context: context)

        XCTAssertEqual(itemRequests(center).map(\.content.body), ["Keep — Dr. Keep"])
    }

    func test_unchangedStore_isLeftAloneOnResync() async throws {
        let context = try makeContext()
        context.insert(Reminder(title: "Deworm", dueDate: day(3)))
        let horse = addHorse("Bella", to: context)
        let visit = FarrierVisit(date: day(-20), farrierName: "Joe", nextDueDate: day(15))
        context.insert(visit)
        visit.horse = horse
        try context.save()

        let center = FakeNotificationCenter()
        let service = makeService(center)
        await service.sync(context: context)
        let firstIDs = Set(center.requests.keys)
        center.resetCounters()

        let saves = OSAllocatedUnfairLock(initialState: 0)
        let token = NotificationCenter.default.addObserver(forName: ModelContext.didSave, object: nil, queue: nil) { _ in
            saves.withLock { $0 += 1 }
        }
        defer { NotificationCenter.default.removeObserver(token) }
        await service.sync(context: context)

        XCTAssertEqual(saves.withLock { $0 }, 0)
        XCTAssertEqual(Set(center.requests.keys), firstIDs, "Identifiers are stable across syncs")
        XCTAssertEqual(center.addCount, 0)
        XCTAssertEqual(center.removeCount, 0)
    }

    func test_candidateScanCoalescesOccurrencesImportedAfterReconciliation() async throws {
        let context = try makeContext()
        let series = UUID()
        let first = Reminder(title: "Feed", dueDate: day(2))
        first.notificationKey = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let second = Reminder(title: "Feed", dueDate: day(3))
        second.notificationKey = UUID(uuidString: "FFFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFF")!
        for copy in [first, second] {
            copy.seriesID = series
            copy.seriesStep = 1
            context.insert(copy)
        }
        try context.save()

        let snapshot = try await NotificationCandidates.scan(in: context.container)
        XCTAssertEqual(snapshot.items.map(\.dueDate), [day(2)])
        XCTAssertEqual(snapshot.items.map(\.key), ["reminder-series-\(series.uuidString)-1"])
    }

    func test_importedCopiesOfRecurringOccurrence_scheduleOneRequest() async throws {
        let context = try makeContext()
        let series = UUID()
        for copy in [Reminder(title: "Feed", dueDate: day(3)), Reminder(title: "Feed", dueDate: day(3))] {
            copy.seriesID = series
            copy.seriesStep = 1
            copy.predecessorStep = 0
            context.insert(copy)
        }
        try context.save()

        let center = FakeNotificationCenter()
        let service = makeService(center)
        await service.sync(context: context)
        XCTAssertEqual(itemRequests(center).count, 1)
        XCTAssertEqual(center.addCount, 1)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Reminder>()), 1)
        let stamp = NotificationPlanner.dayStamp(day(3), calendar: calendar)
        XCTAssertNotNil(center.requests["reminder-series-\(series.uuidString)-1-\(stamp)"])
    }

    func test_identifiersUseStoredKey() async throws {
        let context = try makeContext()
        let reminder = Reminder(title: "Vaccinate", dueDate: day(2))
        context.insert(reminder)
        try context.save()

        let center = FakeNotificationCenter()
        await makeService(center).sync(context: context)

        let key = try XCTUnwrap(reminder.notificationKey)
        let stamp = NotificationPlanner.dayStamp(day(2), calendar: calendar)
        XCTAssertNotNil(center.requests["reminder-\(key.uuidString)-\(stamp)"])
    }

    func test_recordWithoutKey_getsOneAssignedAndKeepsIt() async throws {
        let context = try makeContext()
        let reminder = Reminder(title: "Legacy row", dueDate: day(2))
        reminder.notificationKey = nil // as migrated from before the attribute existed
        context.insert(reminder)
        try context.save()

        let center = FakeNotificationCenter()
        let service = makeService(center)
        await service.sync(context: context)
        func storedKey() throws -> UUID {
            let reader = ModelContext(context.container)
            return try XCTUnwrap(reader.fetch(FetchDescriptor<Reminder>()).first?.notificationKey)
        }
        let assigned = try storedKey()
        center.resetCounters()
        await service.sync(context: context)

        let stamp = NotificationPlanner.dayStamp(day(2), calendar: calendar)
        XCTAssertEqual(try storedKey(), assigned)
        XCTAssertEqual(Set(center.requests.keys), ["reminder-\(assigned.uuidString)-\(stamp)"])
        XCTAssertEqual(center.addCount, 0)
        XCTAssertEqual(center.removeCount, 0)
    }

    func test_saveDuringScanDiscardsObsoleteSnapshot() async throws {
        try await assertChangeDuringScan(remote: false)
    }

    func test_remoteChangeDuringScanDiscardsObsoleteSnapshot() async throws {
        try await assertChangeDuringScan(remote: true)
    }

    func test_timeZoneChange_resyncsWhenAttached() async throws {
        try await assertResync(on: .NSSystemTimeZoneDidChange)
    }

    func test_calendarDayChange_resyncsWhenAttached() async throws {
        try await assertResync(on: .NSCalendarDayChanged)
    }

    private func assertResync(on name: Notification.Name) async throws {
        let context = try makeContext()
        context.insert(Reminder(title: "Clip", dueDate: day(2)))
        try context.save()

        let scheduled = expectation(description: "Posting \(name.rawValue) scheduled the request")
        // The real system may post these too while the test runs.
        scheduled.assertForOverFulfill = false
        let center = FakeNotificationCenter()
        center.didAdd = { _ in scheduled.fulfill() }
        let service = makeService(center)
        service.attach(to: context)

        NotificationCenter.default.post(name: name, object: nil)

        await fulfillment(of: [scheduled], timeout: 8)
        XCTAssertEqual(itemRequests(center).count, 1)
    }

    private func assertChangeDuringScan(remote: Bool) async throws {
        let context = try makeContext()
        let reminder = Reminder(title: "Clip", dueDate: day(2))
        context.insert(reminder)
        try context.save()

        let captured = expectation(description: "First scan captured its old snapshot")
        let scheduled = expectation(description: "Replacement scan scheduled the new request")
        let center = FakeNotificationCenter()
        let fixedNow = now
        let newFireDate = day(5, hour: NotificationPlanner.itemHour)
        let newStamp = NotificationPlanner.dayStamp(newFireDate, calendar: calendar)
        let newIdentifier = "reminder-\(try XCTUnwrap(reminder.notificationKey).uuidString)-\(newStamp)"
        var releaseScan: CheckedContinuation<Void, Never>?
        var scans = 0
        let service = NotificationService(center: center, defaults: defaults, calendar: calendar, now: { fixedNow }) {
            container, now, calendar, includeReminders in
            scans += 1
            let snapshot = try await NotificationCandidates.scan(
                in: container, now: now, calendar: calendar, includeReminders: includeReminders
            )
            if scans == 1, !Task.isCancelled {
                await withCheckedContinuation { continuation in
                    releaseScan = continuation
                    captured.fulfill()
                }
            }
            return snapshot
        }
        service.attach(to: context)
        center.didAdd = { request in
            if request.identifier == newIdentifier { scheduled.fulfill() }
        }

        let original = Task { await service.sync() }
        await fulfillment(of: [captured], timeout: 5)
        guard let releaseScan else {
            original.cancel()
            return XCTFail("Candidate scan never suspended")
        }
        if remote {
            let writer = ModelContext(context.container)
            do {
                let imported = try XCTUnwrap(writer.fetch(FetchDescriptor<Reminder>()).first)
                imported.dueDate = day(5)
                try writer.save()
            } catch {
                releaseScan.resume()
                throw error
            }
            NotificationCenter.default.post(name: .NSPersistentStoreRemoteChange, object: nil)
        } else {
            // Use the app's own save hook and exercise a burst before the scan returns.
            reminder.dueDate = day(4)
            context.saveWithLogging()
            reminder.dueDate = day(5)
            context.saveWithLogging()
        }
        releaseScan.resume()
        await original.value
        await fulfillment(of: [scheduled], timeout: 8)

        XCTAssertEqual(scans, 2)
        XCTAssertEqual(center.addCount, 1, "The obsolete snapshot never scheduled a request")
        XCTAssertEqual(center.removeCount, 0)
        XCTAssertEqual(itemRequests(center).compactMap(fireDate), [newFireDate])
    }

    func test_editingDueDate_replacesRequest() async throws {
        let context = try makeContext()
        let reminder = Reminder(title: "Clip", dueDate: day(2))
        context.insert(reminder)
        try context.save()

        let center = FakeNotificationCenter()
        let service = makeService(center)
        await service.sync(context: context)
        reminder.dueDate = day(5)
        try context.save()
        await service.sync(context: context)

        XCTAssertEqual(itemRequests(center).compactMap(fireDate), [day(5, hour: NotificationPlanner.itemHour)])
    }

    func test_deletingReminder_removesItsRequestOnNextSync() async throws {
        let context = try makeContext()
        let reminder = Reminder(title: "Clip", dueDate: day(2))
        context.insert(reminder)
        context.insert(Reminder(title: "Feed", dueDate: day(3)))
        try context.save()

        let center = FakeNotificationCenter()
        let service = makeService(center)
        await service.sync(context: context)
        XCTAssertEqual(Set(itemRequests(center).map(\.content.body)), ["Clip", "Feed"])

        let toast = ToastState()
        XCTAssertTrue(context.prepareForEdit(reportingTo: toast))
        context.delete(reminder)
        XCTAssertTrue(context.saveEdit(reportingTo: toast))
        await service.sync(context: context)

        XCTAssertEqual(itemRequests(center).map(\.content.body), ["Feed"])
    }

    func test_completedReminders_areNotScheduled() async throws {
        let context = try makeContext()
        context.insert(Reminder(title: "Done", dueDate: day(2), isCompleted: true))
        try context.save()

        let center = FakeNotificationCenter()
        await makeService(center).sync(context: context)

        XCTAssertTrue(center.requests.isEmpty)
    }

    func test_notAuthorized_schedulesNothing() async throws {
        let context = try makeContext()
        context.insert(Reminder(title: "Deworm", dueDate: day(3)))
        try context.save()

        let center = FakeNotificationCenter()
        center.status = .denied
        let service = makeService(center)
        await service.sync(context: context)

        XCTAssertTrue(center.requests.isEmpty)
        XCTAssertFalse(service.isAuthorized)
    }

    // MARK: - Superseded records

    func test_supersededRecords_areNotScheduled() async throws {
        let context = try makeContext()
        let horse = addHorse("Storm", to: context)
        let old = VetRecord(date: day(-60), vetName: "Old", nextDueDate: day(5))
        let latest = VetRecord(date: day(-1), vetName: "New", nextDueDate: day(30))
        context.insert(old); context.insert(latest)
        old.horse = horse; latest.horse = horse
        try context.save()

        let center = FakeNotificationCenter()
        await makeService(center).sync(context: context)

        let items = itemRequests(center)
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items.first?.content.body, "Storm — New")
        XCTAssertEqual(items.first.flatMap(fireDate), day(30, hour: NotificationPlanner.itemHour))
    }

    func test_latestRecordWithoutNextDue_supersedesOlderDueDate() async throws {
        let context = try makeContext()
        let horse = addHorse("Cleo", to: context)
        let old = DentistVisit(date: day(-200), dentistName: "Old", nextDueDate: day(4))
        let latest = DentistVisit(date: day(-2), dentistName: "New", nextDueDate: nil)
        context.insert(old); context.insert(latest)
        old.horse = horse; latest.horse = horse
        try context.save()

        let center = FakeNotificationCenter()
        await makeService(center).sync(context: context)

        XCTAssertTrue(center.requests.isEmpty)
    }

    // MARK: - Fire times

    func test_dueDateTime_isNormalizedToEightAM() async throws {
        let context = try makeContext()
        context.insert(Reminder(title: "Late edit", dueDate: day(3, hour: 23, minute: 52)))
        try context.save()

        let center = FakeNotificationCenter()
        await makeService(center).sync(context: context)

        XCTAssertEqual(itemRequests(center).compactMap(fireDate), [day(3, hour: 8)])
    }

    func test_dueTodayAfterFireHour_firesSoonOnce() async throws {
        let context = try makeContext()
        context.insert(Reminder(title: "Today", dueDate: day(0, hour: 1)))
        try context.save()

        let center = FakeNotificationCenter()
        let service = makeService(center)
        await service.sync(context: context)

        let late = try XCTUnwrap(itemRequests(center).first)
        XCTAssertTrue(late.identifier.hasSuffix("-late"))
        XCTAssertTrue(late.trigger is UNTimeIntervalNotificationTrigger)

        // Still pending: left alone.
        center.resetCounters()
        await service.sync(context: context)
        XCTAssertEqual(center.addCount, 0)

        // Delivered: not scheduled again on later activations.
        center.deliver(late.identifier)
        await service.sync(context: context)
        XCTAssertTrue(itemRequests(center).isEmpty)
    }

    // MARK: - Morning summary

    func test_morningSummary_isSingleShotAtNextSevenAndCountsCurrentItemsOnly() async throws {
        let context = try makeContext()
        let horse = addHorse("Daisy", to: context)
        // Superseded overdue date: must not be counted.
        let old = VetRecord(date: day(-90), vetName: "Old", nextDueDate: day(-30))
        let latest = VetRecord(date: day(-3), vetName: "New", nextDueDate: day(-1))
        context.insert(old); context.insert(latest)
        old.horse = horse; latest.horse = horse
        context.insert(Reminder(title: "Tomorrow", dueDate: day(1)))
        context.insert(Reminder(title: "Done", dueDate: day(-2), isCompleted: true))
        try context.save()

        let center = FakeNotificationCenter()
        await makeService(center).sync(context: context)

        let summary = try XCTUnwrap(center.requests[NotificationPlanner.summaryIdentifier])
        let trigger = try XCTUnwrap(summary.trigger as? UNCalendarNotificationTrigger)
        XCTAssertFalse(trigger.repeats)
        XCTAssertEqual(fireDate(summary), day(1, hour: NotificationPlanner.summaryHour),
                       "It is 10:00, so the next summary is tomorrow at 7:00")
        XCTAssertEqual(summary.content.body, NotificationPlanner.summaryBody(overdue: 1, dueToday: 1))
        XCTAssertEqual(summary.content.userInfo["deepLink"] as? String, "barnhub://home")
    }

    func test_morningSummary_isRemovedWhenNothingIsDue() async throws {
        let context = try makeContext()
        let reminder = Reminder(title: "Overdue", dueDate: day(-1))
        context.insert(reminder)
        try context.save()

        let center = FakeNotificationCenter()
        let service = makeService(center)
        await service.sync(context: context)
        XCTAssertNotNil(center.requests[NotificationPlanner.summaryIdentifier])

        reminder.isCompleted = true
        try context.save()
        await service.sync(context: context)
        XCTAssertNil(center.requests[NotificationPlanner.summaryIdentifier])
    }

    func test_summaryBody_variesByCount() {
        XCTAssertEqual(NotificationPlanner.summaryBody(overdue: 1, dueToday: 0), "You have 1 overdue task.")
        XCTAssertEqual(NotificationPlanner.summaryBody(overdue: 3, dueToday: 0), "You have 3 overdue tasks.")
        XCTAssertEqual(NotificationPlanner.summaryBody(overdue: 0, dueToday: 1), "You have 1 task due today.")
        XCTAssertEqual(NotificationPlanner.summaryBody(overdue: 2, dueToday: 1),
                       "You have 2 overdue tasks and 1 task due today.")
    }

    /// #59: both counts pluralize independently in a translated summary.
    func test_summaryBody_pluralizesInGerman() {
        let key = "net.shadowpuppet.BarnBook.appLocale"
        let saved = UserDefaults.standard.string(forKey: key)
        UserDefaults.standard.set("de", forKey: key)
        Bundle.resetAppBundleCache()
        defer {
            if let saved { UserDefaults.standard.set(saved, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
            Bundle.resetAppBundleCache()
        }
        XCTAssertEqual(NotificationPlanner.summaryBody(overdue: 1, dueToday: 2),
                       "Sie haben 1 überfällige Aufgabe und 2 heute fällige Aufgaben.")
        XCTAssertEqual(NotificationPlanner.summaryBody(overdue: 2, dueToday: 1),
                       "Sie haben 2 überfällige Aufgaben und 1 heute fällige Aufgabe.")
        XCTAssertEqual(NotificationPlanner.summaryBody(overdue: 1, dueToday: 0), "Sie haben 1 überfällige Aufgabe.")
        XCTAssertEqual(NotificationPlanner.summaryBody(overdue: 0, dueToday: 2), "Sie haben 2 heute fällige Aufgaben.")
    }

    func test_languageChange_replacesPendingRequestsInNewLanguage() async throws {
        let key = "net.shadowpuppet.BarnBook.appLocale"
        let saved = UserDefaults.standard.string(forKey: key)
        defer {
            if let saved { UserDefaults.standard.set(saved, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
            Bundle.resetAppBundleCache()
        }

        UserDefaults.standard.set("en", forKey: key)
        Bundle.resetAppBundleCache()

        let context = try makeContext()
        let horse = addHorse("Arrow", to: context)
        let visit = FarrierVisit(date: day(-1), farrierName: "Joe", nextDueDate: day(2))
        context.insert(visit)
        visit.horse = horse
        context.insert(Reminder(title: "Deworm", dueDate: day(1)))
        try context.save()

        let center = FakeNotificationCenter()
        let service = makeService(center)
        await service.sync(context: context)

        let englishSummary = try XCTUnwrap(center.requests[NotificationPlanner.summaryIdentifier]?.content.body)
        XCTAssertEqual(englishSummary, "You have 1 task due today.")
        let englishTitles = Set(itemRequests(center).map(\.content.title))

        UserDefaults.standard.set("de", forKey: key)
        Bundle.resetAppBundleCache()
        await service.sync(context: context)

        let germanSummary = try XCTUnwrap(center.requests[NotificationPlanner.summaryIdentifier]?.content.body)
        XCTAssertEqual(germanSummary, "Sie haben 1 heute fällige Aufgabe.")
        let germanTitles = Set(itemRequests(center).map(\.content.title))
        XCTAssertNotEqual(germanTitles, englishTitles)
    }

    func test_requestsCarryDeepLinks() async throws {
        let context = try makeContext()
        let horse = addHorse("Arrow", to: context)
        let visit = FarrierVisit(date: day(-1), farrierName: "Joe", nextDueDate: day(6))
        context.insert(visit)
        visit.horse = horse
        context.insert(Reminder(title: "Deworm", dueDate: day(2)))
        try context.save()

        let center = FakeNotificationCenter()
        await makeService(center).sync(context: context)

        let links = Set(itemRequests(center).compactMap { $0.content.userInfo["deepLink"] as? String })
        XCTAssertEqual(links, ["barnhub://schedule/farrier", "barnhub://schedule/reminders"])
    }

    // MARK: - Performance

    func testLargeBarnSyncPerformance() async throws {
        for (label, seed) in [("vet-scale", PerformanceSeed.vetScale), ("long-history", .longHistory)] {
            let container = try makeOnDiskContainer()
            try seed.insert(into: container.mainContext, now: now)
            let context = ModelContext(container)
            let center = FakeNotificationCenter()
            let service = makeService(center)
            await service.sync(context: context) // warm up and install the initial requests
            XCTAssertEqual(itemRequests(center).count, NotificationPlanner.maxItemRequests)
            center.resetCounters()
            var durations: [TimeInterval] = []
            var mainQueueGaps: [TimeInterval] = []

            for _ in 0..<5 {
                let timer = DispatchSource.makeTimerSource(queue: .main)
                var previous = ProcessInfo.processInfo.systemUptime
                var longestGap = 0.0
                timer.schedule(deadline: .now(), repeating: .milliseconds(2), leeway: .nanoseconds(0))
                timer.setEventHandler {
                    let current = ProcessInfo.processInfo.systemUptime
                    longestGap = max(longestGap, current - previous)
                    previous = current
                }
                timer.resume()
                try await Task.sleep(for: .milliseconds(10))
                let start = ProcessInfo.processInfo.systemUptime
                await service.sync(context: context)
                let end = ProcessInfo.processInfo.systemUptime
                try await Task.sleep(for: .milliseconds(4))
                timer.cancel()
                durations.append(end - start)
                mainQueueGaps.append(longestGap)
            }

            print("Notification benchmark \(label) sync-ms=\(durations.map { $0 * 1000 }) main-gap-ms=\(mainQueueGaps.map { $0 * 1000 })")
            XCTAssertEqual(center.addCount, 0)
            XCTAssertEqual(center.removeCount, 0)
        }
    }

    // MARK: - Bulk store operations

    func test_bulkOperation_ignoresTriggersUntilTheLastEndThenSyncsOnce() async throws {
        let context = try makeContext()
        context.insert(Reminder(title: "Clip", dueDate: day(2)))
        try context.save()
        let center = FakeNotificationCenter()
        let fixedNow = now
        var scans = 0
        let service = NotificationService(center: center, defaults: defaults, calendar: calendar, now: { fixedNow }) {
            container, now, calendar, includeReminders in
            scans += 1
            return try await NotificationCandidates.scan(
                in: container, now: now, calendar: calendar, includeReminders: includeReminders
            )
        }
        service.attach(to: context)
        service.beginBulkStoreOperation()
        service.beginBulkStoreOperation()

        NotificationCenter.default.post(name: .barnHubModelContextDidSave, object: context)
        NotificationCenter.default.post(name: .NSPersistentStoreRemoteChange, object: nil)
        service.requestSync(delay: .zero)
        await service.sync()
        service.endBulkStoreOperation()
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(scans, 0)
        XCTAssertEqual(center.addCount, 0)

        let scheduled = expectation(description: "Synced after the last bulk operation ended")
        center.didAdd = { if $0.identifier != NotificationPlanner.summaryIdentifier { scheduled.fulfill() } }
        service.endBulkStoreOperation()
        await fulfillment(of: [scheduled], timeout: 5)
        XCTAssertFalse(service.isSuspended)
        XCTAssertEqual(scans, 1)
        XCTAssertEqual(itemRequests(center).count, 1)

        service.endBulkStoreOperation()
        service.beginBulkStoreOperation()
        XCTAssertTrue(service.isSuspended, "An extra end must not be owed by the next begin")
    }

    func test_beginBulkOperationAndCancelAll_abortASyncSuspendedInAdd() async throws {
        let previousMode = StorageMode.current
        StorageMode.current = .cloudKit
        defer { StorageMode.current = previousMode }
        let context = try makeContext()
        context.insert(Reminder(title: "Feed", dueDate: day(0)))
        context.insert(Reminder(title: "Clip", dueDate: day(2)))
        try context.save()
        let center = FakeNotificationCenter()
        let service = makeService(center)
        let adding = expectation(description: "Suspended in the first add")
        var release: CheckedContinuation<Void, Never>?
        center.beforeAdd = {
            guard release == nil else { return }
            await withCheckedContinuation { continuation in
                release = continuation
                adding.fulfill()
            }
        }

        let pass = Task { await service.sync(context: context) }
        await fulfillment(of: [adding], timeout: 5)
        service.beginBulkStoreOperation()
        service.cancelAllNotifications()
        release?.resume()
        await pass.value

        XCTAssertEqual(center.addCount, 1, "No further adds after the bulk operation began")
        XCTAssertNil(defaults.object(forKey: "net.shadowpuppet.BarnBook.notifications.lateIdentifiers"))
    }

    func test_replacementRestore_resumesNotificationsAfterAFailureWithNothingPending() async throws {
        let container = try makeOnDiskContainer()
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let service = makeService(FakeNotificationCenter())
        let coordinator = DataOperationCoordinator(recovery: ReplacementRestore(directory: directory.appending(path: "recovery")))

        coordinator.startReplacement(from: directory.appending(path: "missing"), context: ModelContext(container),
                                     notifications: service)
        XCTAssertTrue(service.isSuspended)

        for _ in 0..<500 where service.isSuspended {
            try await Task.sleep(for: .milliseconds(10))
        }
        guard case .replacementFailure = coordinator.bulkResult else {
            return XCTFail("Expected replacement failure result, got \(String(describing: coordinator.bulkResult))")
        }
        XCTAssertFalse(coordinator.hasPendingReplacement)
        XCTAssertFalse(service.isSuspended)
    }

    // MARK: - Delegate

    func test_delegate_holdsTappedDeepLinkUntilConsumed() {
        let delegate = NotificationDelegate.shared
        delegate.receive(deepLink: "barnhub://schedule/reminders")
        XCTAssertEqual(delegate.consumeDeepLink(), URL(string: "barnhub://schedule/reminders"))
        XCTAssertNil(delegate.consumeDeepLink())
    }

    func test_notificationService_initialState_isNotAuthorized() {
        let service = NotificationService(center: FakeNotificationCenter(), defaults: defaults)
        XCTAssertFalse(service.isAuthorized)
    }
}

// MARK: - Concurrent import benchmark

/// Saves care records and reminders through a second context, as a CloudKit
/// import does, while the service follows the store. Prints main-queue stalls and
/// how long pending requests took to catch up, then checks them against a fresh
/// sync of the final store. See docs/reliability-acceptance-results.md.
/// Opt-in, since it waits out debounces: set the number of runs with
/// `TEST_RUNNER_BENCH_ITERATIONS=5 xcodebuild test …`.
@MainActor
final class NotificationImportBenchmarkTests: XCTestCase {

    private let calendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        return cal
    }()

    private var now: Date {
        calendar.date(from: DateComponents(year: 2026, month: 3, day: 10, hour: 10))!
    }

    func testConcurrentImportPerformance() async throws {
        let requested = ProcessInfo.processInfo.environment["BENCH_ITERATIONS"].flatMap(Int.init) ?? 0
        try XCTSkipUnless(requested > 0, "Set TEST_RUNNER_BENCH_ITERATIONS to run this benchmark")
        for (label, seed) in [("vet-scale", PerformanceSeed.vetScale), ("long-history", .longHistory)] {
            for iteration in 1...requested {
                try await run(label: label, seed: seed, iteration: iteration)
            }
        }
    }

    private func run(label: String, seed: PerformanceSeed, iteration: Int) async throws {
        let container = try makeOnDiskContainer()
        // Seed through a throwaway context so the service's context starts cold.
        let seeding = ModelContext(container)
        try seed.insert(into: seeding, now: now)
        try assignStableKeys(in: seeding)

        let suite = "NotificationImportBenchmark-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let now = now
        let center = FakeNotificationCenter()
        let service = NotificationService(center: center, defaults: defaults, calendar: calendar, now: { now })
        let context = container.mainContext
        service.attach(to: context)
        await service.sync(context: context)
        // The seeding saves can still post a remote change, which supersedes
        // that pass with a debounced one. Let the store go quiet first.
        try await Task.sleep(for: .seconds(8))
        XCTAssertEqual(center.requests.count, NotificationPlanner.maxItemRequests + 1)
        let initial = try pendingContent(center)

        var lastChange = ProcessInfo.processInfo.systemUptime
        center.didAdd = { _ in lastChange = ProcessInfo.processInfo.systemUptime }
        center.didRemove = { lastChange = ProcessInfo.processInfo.systemUptime }

        var gaps: [TimeInterval] = []
        var previous = ProcessInfo.processInfo.systemUptime
        let heartbeat = DispatchSource.makeTimerSource(queue: .main)
        heartbeat.schedule(deadline: .now(), repeating: .milliseconds(2), leeway: .nanoseconds(0))
        heartbeat.setEventHandler {
            let current = ProcessInfo.processInfo.systemUptime
            gaps.append(current - previous)
            previous = current
        }
        heartbeat.resume()

        let start = ProcessInfo.processInfo.systemUptime
        let importing = Self.importRecords(into: container, now: now)
        // The app comes to the foreground while the import is still landing.
        try await Task.sleep(for: .milliseconds(500))
        await service.sync(context: context)
        let imported = try await importing.value
        // The last remote change is debounced for two seconds, then scanned.
        while ProcessInfo.processInfo.systemUptime - max(lastChange, imported) < 8 {
            if ProcessInfo.processInfo.systemUptime - imported > 60 {
                XCTFail("Pending requests did not settle within a minute of the import")
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        heartbeat.cancel()

        let settled = try pendingContent(center)
        let fresh = FakeNotificationCenter()
        defaults.removePersistentDomain(forName: suite)
        await NotificationService(center: fresh, defaults: defaults, calendar: calendar, now: { now })
            .sync(context: ModelContext(container))
        XCTAssertEqual(settled, try pendingContent(fresh), "Pending requests must match the final store")
        XCTAssertNotEqual(settled, initial, "The import must change the wanted requests")

        let stalls = gaps.filter { $0 > 0.05 }
        print(String(
            format: "Import benchmark %@ run=%d import-ms=%.0f converged-after-import-ms=%.0f "
                + "longest-main-gap-ms=%.0f stalls-over-50ms=%d stalled-ms=%.0f pending=%d changed=%d digest=%@",
            label, iteration, (imported - start) * 1000, max(0, lastChange - imported) * 1000,
            (gaps.max() ?? 0) * 1000, stalls.count, stalls.reduce(0, +) * 1000,
            settled.count, Set(settled.values).subtracting(initial.values).count, digest(settled.values.sorted())
        ))
    }

    /// Content of each pending request by identifier. The fingerprint covers
    /// title, body, link and fire time, so every request must carry one.
    private func pendingContent(_ center: FakeNotificationCenter) throws -> [String: String] {
        try center.requests.mapValues { try XCTUnwrap($0.content.userInfo["fingerprint"] as? String) }
    }

    /// Lets two builds compare their final requests without printing them.
    private func digest(_ values: [String]) -> String {
        SHA256.hash(data: Data(values.joined(separator: "\n").utf8))
            .prefix(6).map { String(format: "%02x", $0) }.joined()
    }

    /// Request order breaks ties on the key, so random keys would change which
    /// records make the 60-request cap from one run to the next.
    private func assignStableKeys(in context: ModelContext) throws {
        func key(_ kind: Int, _ index: Int) -> UUID? {
            UUID(uuidString: String(format: "00000000-0000-0000-%04d-%012d", kind, index))
        }
        for (index, row) in try context.fetch(FetchDescriptor<Reminder>(sortBy: [SortDescriptor(\.dueDate)])).enumerated() {
            row.notificationKey = key(1, index)
        }
        for (index, row) in try context.fetch(FetchDescriptor<VetRecord>(sortBy: [SortDescriptor(\.date)])).enumerated() {
            row.notificationKey = key(2, index)
        }
        for (index, row) in try context.fetch(FetchDescriptor<FarrierVisit>(sortBy: [SortDescriptor(\.date)])).enumerated() {
            row.notificationKey = key(3, index)
        }
        for (index, row) in try context.fetch(FetchDescriptor<DentistVisit>(sortBy: [SortDescriptor(\.date)])).enumerated() {
            row.notificationKey = key(4, index)
        }
        try context.save()
    }

    /// Ten batches of 150 care records and 10 reminders, 200 ms apart. Returns the
    /// system uptime at which the last batch was saved and announced.
    private static func importRecords(into container: ModelContainer, now: Date) -> Task<TimeInterval, Error> {
        Task.detached {
            let context = ModelContext(container)
            context.autosaveEnabled = false
            let day: TimeInterval = 86_400
            for batch in 0..<10 {
                let horses = try context.fetch(FetchDescriptor<Horse>(sortBy: [SortDescriptor(\.name)]))
                for index in 0..<50 {
                    let horse = horses[(batch * 50 + index) % horses.count]
                    // Newer than every seeded visit, so it supersedes that due date.
                    let date = now.addingTimeInterval(Double(batch * 50 + index))
                    let due = now.addingTimeInterval(Double(1 + (batch + index) % 30) * day)
                    let key = { (kind: Int) in
                        UUID(uuidString: String(format: "00000001-0000-0000-%04d-%012d", kind, batch * 50 + index))
                    }
                    let vet = VetRecord(date: date, vetName: "Imported vet", nextDueDate: due)
                    let farrier = FarrierVisit(date: date, farrierName: "Imported farrier", nextDueDate: due)
                    let dentist = DentistVisit(date: date, dentistName: "Imported dentist", nextDueDate: due)
                    vet.notificationKey = key(2)
                    farrier.notificationKey = key(3)
                    dentist.notificationKey = key(4)
                    context.insert(vet)
                    context.insert(farrier)
                    context.insert(dentist)
                    vet.horse = horse
                    farrier.horse = horse
                    dentist.horse = horse
                }
                for index in 0..<10 {
                    let reminder = Reminder(title: "Imported \(batch)-\(index)",
                                            dueDate: now.addingTimeInterval(Double(1 + index) * day))
                    reminder.notificationKey = UUID(uuidString: String(
                        format: "00000001-0000-0000-0001-%012d", batch * 10 + index))
                    context.insert(reminder)
                }
                try context.save()
                await MainActor.run {
                    NotificationCenter.default.post(name: .NSPersistentStoreRemoteChange, object: nil)
                }
                if batch < 9 { try await Task.sleep(for: .milliseconds(200)) }
            }
            return ProcessInfo.processInfo.systemUptime
        }
    }
}
