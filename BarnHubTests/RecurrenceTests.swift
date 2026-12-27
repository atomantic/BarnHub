import XCTest
import SwiftData
@testable import BarnHub

@MainActor
/// Recurring reminders (ReminderService) and recurring lessons.
final class RecurrenceTests: XCTestCase {

    private let calendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        return cal
    }()

    private var now: Date {
        calendar.date(from: DateComponents(year: 2026, month: 3, day: 10, hour: 10))!
    }

    private func makeContext() throws -> ModelContext {
        let container = try ModelContainer(
            for: BarnHubSchema.schema,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        return ModelContext(container)
    }

    private func incomplete(in context: ModelContext) throws -> [Reminder] {
        try context.fetch(FetchDescriptor<Reminder>(predicate: #Predicate { !$0.isCompleted }))
    }

    private func day(_ offset: Int, hour: Int = 0) -> Date {
        let start = calendar.startOfDay(for: now)
        let shifted = calendar.date(byAdding: .day, value: offset, to: start)!
        return calendar.date(bySettingHour: hour, minute: 0, second: 0, of: shifted)!
    }

    // MARK: - Reminders

    func test_completingWeeklyReminder_leavesOneIncompleteDueSevenDaysLater() throws {
        let context = try makeContext()
        let horse = Horse(name: "Bella")
        context.insert(horse)
        let reminder = Reminder(title: "Deworm", notes: "Paste", dueDate: day(0, hour: 9), frequency: .weekly)
        context.insert(reminder)
        reminder.horse = horse
        try context.save()

        try ReminderService.setCompleted(reminder, true, in: context, now: now, calendar: calendar)

        let open = try incomplete(in: context)
        XCTAssertEqual(open.count, 1)
        let next = try XCTUnwrap(open.first)
        XCTAssertEqual(next.dueDate, calendar.date(byAdding: .day, value: 7, to: reminder.dueDate))
        XCTAssertEqual(next.title, "Deworm")
        XCTAssertEqual(next.notes, "Paste")
        XCTAssertEqual(next.frequency, .weekly)
        XCTAssertEqual(next.horse?.name, "Bella")
        XCTAssertNotEqual(next.notificationKey, reminder.notificationKey)
        XCTAssertTrue(reminder.isCompleted)
    }

    func test_completingOneOffReminder_createsNothing() throws {
        let context = try makeContext()
        let reminder = Reminder(title: "Call vet", dueDate: day(0), frequency: .once)
        context.insert(reminder)
        try context.save()

        XCTAssertNil(try ReminderService.setCompleted(reminder, true, in: context, now: now, calendar: calendar))
        XCTAssertTrue(try incomplete(in: context).isEmpty)
    }

    func test_toggleCompleteThenIncompleteThenComplete_neverDuplicates() throws {
        let context = try makeContext()
        let reminder = Reminder(title: "Hay order", dueDate: day(0), frequency: .monthly)
        context.insert(reminder)
        try context.save()

        try ReminderService.setCompleted(reminder, true, in: context, now: now, calendar: calendar)
        try ReminderService.setCompleted(reminder, false, in: context, now: now, calendar: calendar)
        XCTAssertEqual(try incomplete(in: context).map(\.dueDate), [day(0)],
                       "Un-completing removes the untouched next occurrence")

        try ReminderService.setCompleted(reminder, true, in: context, now: now, calendar: calendar)
        try ReminderService.setCompleted(reminder, true, in: context, now: now, calendar: calendar)
        XCTAssertEqual(try incomplete(in: context).count, 1)
    }

    func test_uncompletingOnALaterDay_removesTheNextOccurrence() throws {
        let context = try makeContext()
        let reminder = Reminder(title: "Turnout", dueDate: day(0), frequency: .daily)
        context.insert(reminder)
        try context.save()

        try ReminderService.setCompleted(reminder, true, in: context, now: now, calendar: calendar)
        XCTAssertEqual(try incomplete(in: context).map(\.dueDate), [day(1)])

        // Two days later the next step as of today is day 2, not day 1.
        try ReminderService.setCompleted(reminder, false, in: context, now: day(2, hour: 10), calendar: calendar)
        XCTAssertEqual(try incomplete(in: context).map(\.dueDate), [day(0)],
                       "The day-1 occurrence goes away even though it isn't today's next step")
    }

    func test_recompletingOnALaterDay_keepsTheExistingNextOccurrence() throws {
        let context = try makeContext()
        let reminder = Reminder(title: "Turnout", dueDate: day(0), frequency: .daily)
        context.insert(reminder)
        try context.save()

        let first = try XCTUnwrap(try ReminderService.setCompleted(reminder, true, in: context, now: now, calendar: calendar))
        reminder.isCompleted = false  // reopened without going through the service
        try context.save()

        XCTAssertNil(try ReminderService.setCompleted(reminder, true, in: context, now: day(2, hour: 10), calendar: calendar))
        XCTAssertEqual(try incomplete(in: context).map(\.dueDate), [first.dueDate])
    }

    func test_uncompleting_leavesUnrelatedLaterRemindersAlone() throws {
        let context = try makeContext()
        let reminder = Reminder(title: "Hay order", dueDate: day(0), frequency: .monthly)
        let later = Reminder(title: "Hay order", dueDate: day(60), frequency: .monthly)
        context.insert(reminder)
        context.insert(later)
        try context.save()

        try ReminderService.setCompleted(reminder, true, in: context, now: now, calendar: calendar)
        try ReminderService.setCompleted(reminder, false, in: context, now: now, calendar: calendar)
        XCTAssertEqual(try incomplete(in: context).map(\.dueDate).sorted(), [day(0), day(60)])
    }

    func test_completingLongOverdueReminder_skipsMissedOccurrences() throws {
        let context = try makeContext()
        let reminder = Reminder(title: "Fly spray", dueDate: day(-20), frequency: .weekly)
        context.insert(reminder)
        try context.save()

        try ReminderService.setCompleted(reminder, true, in: context, now: now, calendar: calendar)

        XCTAssertEqual(try incomplete(in: context).map(\.dueDate), [day(1)],
                       "Next weekly step on or after today (-20 + 21 = +1)")
    }

    func test_frequencyAdvance_keepsMonthEndAnchor() {
        let jan31 = calendar.date(from: DateComponents(year: 2026, month: 1, day: 31))!
        let mar = ReminderFrequency.monthly.advance(jan31, by: 2, calendar: calendar)!
        XCTAssertEqual(calendar.component(.day, from: mar), 31)
    }

    func test_sameNameAndDueDate_startIndependentSeries() throws {
        let context = try makeContext()
        let original = Reminder(title: "Feed", dueDate: day(0), frequency: .daily)
        let independent = Reminder(title: "Feed", dueDate: day(1), frequency: .daily)
        context.insert(original)
        context.insert(independent)
        try context.save()

        let generated = try XCTUnwrap(try ReminderService.setCompleted(original, true, in: context, now: now, calendar: calendar))
        XCTAssertEqual(generated.dueDate, independent.dueDate)
        try ReminderService.setCompleted(original, false, in: context, now: now, calendar: calendar)
        XCTAssertEqual(Set(try incomplete(in: context).map(\.persistentModelID)),
                       [original.persistentModelID, independent.persistentModelID])
    }

    func test_completingSuccessiveMonths_keepsTheSeriesAnchor() throws {
        let context = try makeContext()
        let january = calendar.date(from: DateComponents(year: 2026, month: 1, day: 31))!
        let original = Reminder(dueDate: january, frequency: .monthly)
        context.insert(original)
        let february = try XCTUnwrap(try ReminderService.setCompleted(original, true, in: context, now: january, calendar: calendar))
        let march = try XCTUnwrap(try ReminderService.setCompleted(february, true, in: context, now: february.dueDate, calendar: calendar))
        XCTAssertEqual(calendar.component(.day, from: february.dueDate), 28)
        XCTAssertEqual(calendar.component(.day, from: march.dueDate), 31)
        XCTAssertEqual(march.seriesID, original.seriesID)
        XCTAssertEqual(march.seriesStep, 2)
    }

    /// Copies the persisted fields into a separate device's store as an import.
    private func importReminder(_ source: Reminder, into context: ModelContext) throws -> Reminder {
        let received = Reminder(title: source.title, notes: source.notes, dueDate: source.dueDate,
                                isCompleted: source.isCompleted, frequency: source.frequency)
        received.notificationKey = source.notificationKey
        received.restoreRecurrence(try JSONDecoder().decode(Reminder.RecurrenceBackup.self,
                                                            from: Data(source.recurrenceBackup.utf8)))
        context.insert(received)
        try context.save()
        return received
    }

    func test_offlineCompletionReconcilesInEitherOrderAndPreservesNotes() throws {
        let firstDevice = try makeContext()
        let secondDevice = try makeContext()
        let root = Reminder(title: "Feed", notes: "Original", dueDate: day(0), frequency: .daily)
        firstDevice.insert(root)
        ReminderService.recordEdit(root, scheduleChanged: true, calendar: calendar)
        try firstDevice.save()
        let secondRoot = try importReminder(root, into: secondDevice)
        let first = try XCTUnwrap(try ReminderService.setCompleted(root, true, in: firstDevice, now: now, calendar: calendar))
        let second = try XCTUnwrap(try ReminderService.setCompleted(secondRoot, true, in: secondDevice, now: now, calendar: calendar))
        XCTAssertEqual(first.occurrence, second.occurrence)
        XCTAssertNotEqual(first.notificationKey, second.notificationKey)
        first.notes = "Check water"
        second.notes = "Count flakes"
        let independent = Reminder(title: "Feed", dueDate: day(1), frequency: .daily)

        var winnerKeys: Set<UUID> = []
        for order in [[first, second], [second, first]] {
            let device = try makeContext()
            let parent = try importReminder(root, into: device)
            let separateTask = Reminder(title: independent.title, dueDate: independent.dueDate, frequency: .daily)
            device.insert(separateTask)
            for row in order {
                _ = try importReminder(row, into: device)
                try ReminderService.reconcile(in: device)
            }
            let successor = try XCTUnwrap(try incomplete(in: device).first { $0.occurrence == first.occurrence })
            winnerKeys.insert(try XCTUnwrap(successor.notificationKey))
            XCTAssertEqual(successor.notes, "Check water\n\nCount flakes")
            XCTAssertEqual(try incomplete(in: device).count, 2)

            try ReminderService.setCompleted(parent, false, in: device, now: now, calendar: calendar)
            XCTAssertEqual(try incomplete(in: device).count, 3)
            XCTAssertNil(try ReminderService.setCompleted(parent, true, in: device, now: now, calendar: calendar))
            XCTAssertEqual(try incomplete(in: device).count, 2)
        }
        XCTAssertEqual(winnerKeys.count, 1)
    }

    func test_undoOnAnotherDevice_removesASuccessorImportedLater() throws {
        let source = try makeContext()
        let root = Reminder(title: "Feed", dueDate: day(0), frequency: .daily)
        source.insert(root)
        let successor = try XCTUnwrap(try ReminderService.setCompleted(root, true, in: source, now: now, calendar: calendar))

        let destination = try makeContext()
        let importedRoot = try importReminder(root, into: destination)
        try ReminderService.setCompleted(importedRoot, false, in: destination, now: day(2), calendar: calendar)
        _ = try importReminder(successor, into: destination)
        try ReminderService.reconcile(in: destination)

        XCTAssertEqual(try incomplete(in: destination).map(\.seriesStep), [0])
    }

    func test_reconciliationCombinesNotesAndRescheduleFromSeparateCopies() throws {
        let context = try makeContext()
        let original = Reminder(title: "Feed", dueDate: day(0), frequency: .daily)
        context.insert(original)
        let notesCopy = try XCTUnwrap(try ReminderService.setCompleted(original, true, in: context, now: now, calendar: calendar))
        let scheduleCopy = try importReminder(notesCopy, into: context)
        notesCopy.notificationKey = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        scheduleCopy.notificationKey = UUID(uuidString: "FFFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFF")!
        notesCopy.notes = "Count the flakes"
        scheduleCopy.dueDate = day(3)
        scheduleCopy.frequency = .weekly
        scheduleCopy.title = "Feed check"
        ReminderService.recordEdit(scheduleCopy, scheduleChanged: true, titleChanged: true, now: now, calendar: calendar)
        try context.save()

        try ReminderService.reconcile(in: context)

        XCTAssertEqual(try incomplete(in: context).count, 1)
        XCTAssertEqual(notesCopy.dueDate, day(3))
        XCTAssertEqual(notesCopy.seriesAnchor, day(3))
        XCTAssertEqual(notesCopy.frequency, .weekly)
        XCTAssertEqual(notesCopy.title, "Feed check")
        XCTAssertEqual(notesCopy.notes, "Count the flakes")
    }

    func test_laterOccurrenceWithAMissingKeyGetsItsOwnPhysicalKey() throws {
        let context = try makeContext()
        let root = Reminder(dueDate: day(0), frequency: .daily)
        context.insert(root)
        let next = try XCTUnwrap(try ReminderService.setCompleted(root, true, in: context, now: now, calendar: calendar))
        next.notificationKey = nil
        try context.save()

        try ReminderService.setCompleted(next, true, in: context, now: day(1), calendar: calendar)

        XCTAssertEqual(next.seriesID, root.seriesID)
        XCTAssertNotNil(next.notificationKey)
        XCTAssertNotEqual(next.notificationKey, root.notificationKey)
    }

    func test_reconciliationPrefersLaterCompletionOverStaleUndo() throws {
        let source = try makeContext()
        let reminder = Reminder(dueDate: day(0), frequency: .daily)
        source.insert(reminder)
        try ReminderService.setCompleted(reminder, true, in: source, now: day(0), calendar: calendar)
        try ReminderService.setCompleted(reminder, false, in: source, now: day(1), calendar: calendar)

        let recipient = try makeContext()
        let staleUndo = try importReminder(reminder, into: recipient)
        staleUndo.notificationKey = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let successor = try XCTUnwrap(try ReminderService.setCompleted(reminder, true, in: source, now: day(2), calendar: calendar))
        _ = try importReminder(reminder, into: recipient)
        _ = try importReminder(successor, into: recipient)
        try ReminderService.reconcile(in: recipient)

        XCTAssertTrue(staleUndo.isCompleted)
        XCTAssertNil(staleUndo.seriesReopened)
        XCTAssertEqual(try incomplete(in: recipient).map(\.dueDate), [day(2)])
    }

    func test_reconciliationPreservesHorseLinkAndHonorsAnExplicitClear() throws {
        let minKey = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let maxKey = UUID(uuidString: "FFFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFF")!
        for cleared in [false, true] {
            let context = try makeContext()
            let series = UUID()
            let winner = Reminder(title: "Feed", dueDate: day(1))
            let duplicate = Reminder(title: "Feed", dueDate: day(1))
            winner.notificationKey = minKey
            duplicate.notificationKey = maxKey
            for row in [winner, duplicate] {
                row.seriesID = series
                row.seriesStep = 1
                row.predecessorStep = 0
                context.insert(row)
            }
            let horse = Horse(name: "Bella")
            context.insert(horse)
            if cleared {
                winner.horse = horse
                ReminderService.recordEdit(duplicate, scheduleChanged: false, horseChanged: true)
            } else {
                duplicate.horse = horse
            }
            try context.save()
            try ReminderService.reconcile(in: context)

            XCTAssertEqual(winner.horse?.name, cleared ? nil : "Bella")
            XCTAssertEqual(try context.fetchCount(FetchDescriptor<Reminder>()), 1)
        }
    }

    func test_offlineCompletionOnDifferentDays_keepsEarliestUntouchedSuccessor() throws {
        let source = try makeContext()
        let otherDevice = try makeContext()
        let root = Reminder(dueDate: day(0), frequency: .daily)
        source.insert(root)
        ReminderService.recordEdit(root, scheduleChanged: true, calendar: calendar)
        try source.save()
        let otherRoot = try importReminder(root, into: otherDevice)
        let early = try XCTUnwrap(try ReminderService.setCompleted(root, true, in: source, now: day(1), calendar: calendar))
        let later = try XCTUnwrap(try ReminderService.setCompleted(otherRoot, true, in: otherDevice, now: day(2), calendar: calendar))

        for order in [[early, later], [later, early]] {
            let receivingStore = try makeContext()
            for row in order {
                _ = try importReminder(row, into: receivingStore)
                try ReminderService.reconcile(in: receivingStore)
            }
            XCTAssertEqual(try incomplete(in: receivingStore).map(\.dueDate), [day(1)])
        }
    }

    func test_oldDailySeriesStillSchedulesInCurrentWindow() throws {
        let anchor = day(-20_000, hour: 9)
        let lesson = Lesson(date: anchor, frequency: .daily)
        XCTAssertEqual(lesson.occurrences(from: now, to: day(2, hour: 9), calendar: calendar),
                       [day(1, hour: 9), day(2, hour: 9)])
        XCTAssertEqual(lesson.scheduledDate(onOrAfter: now, calendar: calendar), day(0, hour: 9))
        let reminder = Reminder(dueDate: anchor, frequency: .daily)
        let context = try makeContext()
        context.insert(reminder)
        try context.save()
        let next = try ReminderService.setCompleted(reminder, true, in: context, now: now, calendar: calendar)
        XCTAssertEqual(next?.dueDate, day(0, hour: 9))
    }

    func test_firstStepMatchesCalendarAcrossMonthEndsAndDST() throws {
        var local = calendar
        local.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let anchor = try XCTUnwrap(local.date(from: DateComponents(year: 2020, month: 1, day: 31, hour: 2, minute: 30)))
        for frequency in ReminderFrequency.allCases where frequency != .once {
            for index in [0, 1, 2, 37, 38, 39, 400] {
                let date = try XCTUnwrap(frequency.advance(anchor, by: index, calendar: local))
                XCTAssertEqual(frequency.firstStep(from: anchor, onOrAfter: date, calendar: local), index)
                XCTAssertEqual(frequency.firstStep(from: anchor, onOrAfter: date.addingTimeInterval(1), calendar: local), index + 1)
            }
        }
    }

    func test_similarRemindersAndEditedSuccessorsSurviveUndo() throws {
        let context = try makeContext()
        let original = Reminder(title: "Feed", dueDate: day(0, hour: 17), frequency: .daily)
        let morning = Reminder(title: "Feed", dueDate: day(1, hour: 8), frequency: .daily)
        context.insert(original)
        context.insert(morning)
        try context.save()
        let next = try XCTUnwrap(ReminderService.setCompleted(original, true, in: context, now: now, calendar: calendar))
        next.notes = "New ration"
        try context.save()
        try ReminderService.setCompleted(original, false, in: context, now: now, calendar: calendar)
        XCTAssertEqual(try incomplete(in: context).count, 3)
    }

    // MARK: - Lessons

    func test_weeklyLesson_appearsOnFutureCalendarDates() {
        let lesson = Lesson(date: day(-14, hour: 16), frequency: .weekly)
        let dates = lesson.occurrences(from: day(0), to: day(22), calendar: calendar)
        XCTAssertEqual(dates, [day(0, hour: 16), day(7, hour: 16), day(14, hour: 16), day(21, hour: 16)])
    }

    func test_recurringLesson_usesNextDateAsAnchor() {
        let lesson = Lesson(date: day(-30, hour: 9), frequency: .weekly, nextDate: day(2, hour: 11))
        XCTAssertEqual(lesson.occurrences(from: day(-10), to: day(10), calendar: calendar),
                       [day(2, hour: 11), day(9, hour: 11)],
                       "Nothing before the anchor")
        XCTAssertEqual(lesson.scheduledDate(onOrAfter: now, calendar: calendar), day(2, hour: 11))
    }

    func test_recurringLesson_scheduledDateAdvancesPastToday() {
        let lesson = Lesson(date: day(-15, hour: 18), frequency: .weekly)
        XCTAssertEqual(lesson.scheduledDate(onOrAfter: now, calendar: calendar), day(6, hour: 18))
    }

    func test_oneOffLesson_usesNextDateWhenSetAndDateOtherwise() {
        let withNextDate = Lesson(date: day(1), nextDate: day(3))
        let withoutNextDate = Lesson(date: day(1))
        XCTAssertEqual(withNextDate.occurrences(from: day(0), to: day(3), calendar: calendar), [day(3)])
        XCTAssertEqual(withoutNextDate.occurrences(from: day(0), to: day(3), calendar: calendar), [day(1)])
    }

    func test_oneOffLesson_upcomingUsesStartOfDayAndExcludesPastDates() {
        let past = Lesson(date: day(-1))
        let pastOverride = Lesson(date: day(1), nextDate: day(-1))
        let today = Lesson(date: day(0, hour: 9))
        let future = Lesson(date: day(1))
        let futureOverride = Lesson(date: day(-1), nextDate: day(3))

        XCTAssertNil(past.scheduledDate(onOrAfter: now, calendar: calendar))
        XCTAssertNil(pastOverride.scheduledDate(onOrAfter: now, calendar: calendar))
        XCTAssertEqual(today.scheduledDate(onOrAfter: now, calendar: calendar), day(0, hour: 9))
        XCTAssertEqual(future.scheduledDate(onOrAfter: now, calendar: calendar), day(1))
        XCTAssertEqual(futureOverride.scheduledDate(onOrAfter: now, calendar: calendar), day(3))
    }

    func test_lessonHomeDates_coverOneOffAndRecurring() {
        let oneOff = Lesson(date: day(1, hour: 9))
        let rescheduled = Lesson(date: day(-1), nextDate: day(1, hour: 10))
        let atEnd = Lesson(date: day(1), nextDate: day(2))
        let daily = Lesson(date: day(-3, hour: 12), frequency: .daily)
        XCTAssertEqual(oneOff.homeDates(from: now, before: day(2), calendar: calendar), [day(1, hour: 9)])
        XCTAssertEqual(rescheduled.homeDates(from: now, before: day(2), calendar: calendar), [day(1, hour: 10)])
        XCTAssertTrue(atEnd.homeDates(from: now, before: day(2), calendar: calendar).isEmpty)
        XCTAssertEqual(daily.homeDates(from: now, before: day(2), calendar: calendar), [day(0, hour: 12), day(1, hour: 12)])
    }

    // MARK: - Vet record reminder frequency (#37)

    func testVetFrequencySuggestsNextDueOneStepAfterVisit() {
        let visit = now
        var followUp = VetFollowUp()
        followUp.setFrequency(.annually, visitDate: visit, calendar: calendar)
        XCTAssertTrue(followUp.hasNextDue, "picking a frequency turns Next Due on")
        XCTAssertEqual(followUp.nextDueDate, calendar.date(byAdding: .year, value: 1, to: visit))

        // A suggestion that wasn't edited follows the frequency and the visit date.
        followUp.setFrequency(.quarterly, visitDate: visit, calendar: calendar)
        XCTAssertEqual(followUp.nextDueDate, calendar.date(byAdding: .month, value: 3, to: visit))
        let laterVisit = calendar.date(byAdding: .day, value: 5, to: visit)!
        followUp.visitDateChanged(to: laterVisit, calendar: calendar)
        XCTAssertEqual(followUp.nextDueDate, calendar.date(byAdding: .month, value: 3, to: laterVisit))

        // Once leaves the date alone.
        let suggested = followUp.nextDueDate
        followUp.setFrequency(.once, visitDate: laterVisit, calendar: calendar)
        XCTAssertTrue(followUp.hasNextDue)
        XCTAssertEqual(followUp.nextDueDate, suggested)
        XCTAssertEqual(followUp.frequency, .once)
    }

    func testVetFrequencyKeepsANextDueDateTheUserPicked() {
        let visit = now
        let picked = calendar.date(byAdding: .day, value: 45, to: visit)!

        // Picked by hand after a suggestion.
        var followUp = VetFollowUp()
        followUp.setFrequency(.monthly, visitDate: visit, calendar: calendar)
        followUp.nextDueDate = picked
        followUp.setFrequency(.annually, visitDate: visit, calendar: calendar)
        XCTAssertEqual(followUp.nextDueDate, picked)
        followUp.visitDateChanged(to: calendar.date(byAdding: .day, value: 1, to: visit)!, calendar: calendar)
        XCTAssertEqual(followUp.nextDueDate, picked)
        XCTAssertEqual(followUp.frequency, .annually, "the frequency is still saved")

        // Loaded from an existing record.
        var existing = VetFollowUp(hasNextDue: true, nextDueDate: picked, frequency: .once)
        existing.setFrequency(.biannually, visitDate: visit, calendar: calendar)
        XCTAssertEqual(existing.nextDueDate, picked)

        // Next Due turned off: the frequency suggests a date again.
        existing.hasNextDue = false
        existing.setFrequency(.annually, visitDate: visit, calendar: calendar)
        XCTAssertTrue(existing.hasNextDue)
        XCTAssertEqual(existing.nextDueDate, calendar.date(byAdding: .year, value: 1, to: visit))
    }
}
