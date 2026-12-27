import Foundation
import SwiftData

@Model
final class Lesson {
    var date: Date = Date.now
    var duration: Int = 60
    var lessonTypeRaw: String = LessonType.privateLesson.rawValue
    var notes: String = ""
    var cost: Double = 0
    var isPaid: Bool = false
    var frequencyRaw: String = ReminderFrequency.once.rawValue
    var nextDate: Date? = nil

    @Relationship(deleteRule: .nullify)
    var horse: Horse? = nil

    @Relationship(deleteRule: .nullify)
    var client: Client? = nil

    var lessonType: LessonType {
        get { LessonType(rawValue: lessonTypeRaw) ?? .privateLesson }
        set { lessonTypeRaw = newValue.rawValue }
    }

    var frequency: ReminderFrequency {
        get { ReminderFrequency(rawValue: frequencyRaw) ?? .once }
        set { frequencyRaw = newValue.rawValue }
    }

    init(
        date: Date = .now,
        duration: Int = 60,
        lessonType: LessonType = .privateLesson,
        notes: String = "",
        cost: Double = 0,
        isPaid: Bool = false,
        frequency: ReminderFrequency = .once,
        nextDate: Date? = nil
    ) {
        self.date = date
        self.duration = duration
        self.lessonTypeRaw = lessonType.rawValue
        self.notes = notes
        self.cost = cost
        self.isPaid = isPaid
        self.frequencyRaw = frequency.rawValue
        self.nextDate = nextDate
    }
}

// MARK: - Recurrence

/// Recurring lessons are computed, not stored: a lesson with a frequency other
/// than `.once` repeats from its anchor (`nextDate`, or `date` when no next date
/// is set) for as long as it exists. Nothing is written back to the store, so
/// devices never race to advance the same lesson over CloudKit.
extension Lesson {
    var isRecurring: Bool { frequency != .once }

    /// The scheduled date of a one-off lesson or the first date of a series.
    var recurrenceAnchor: Date { nextDate ?? date }

    /// Every date this lesson falls on within `start...end` (inclusive).
    func occurrences(from start: Date, to end: Date, calendar: Calendar = .current) -> [Date] {
        let anchor = recurrenceAnchor
        guard isRecurring else {
            return anchor >= start && anchor <= end ? [anchor] : []
        }
        let frequency = self.frequency
        guard start <= end, let first = frequency.firstStep(from: anchor, onOrAfter: start, calendar: calendar) else { return [] }
        var result: [Date] = []
        // Bound the requested output, not the age of the series.
        for index in first..<(first + 10_000) {
            guard let occurrence = frequency.advance(anchor, by: index, calendar: calendar), occurrence <= end else { break }
            result.append(occurrence)
        }
        return result
    }

    /// The first scheduled occurrence on or after the start of `day`.
    func scheduledDate(onOrAfter day: Date = .now, calendar: Calendar = .current) -> Date? {
        let start = calendar.startOfDay(for: day)
        let anchor = recurrenceAnchor
        guard isRecurring else { return anchor >= start ? anchor : nil }
        guard let index = frequency.firstStep(from: anchor, onOrAfter: start, calendar: calendar) else { return nil }
        return frequency.advance(anchor, by: index, calendar: calendar)
    }

    /// Dates in `start..<end` for the Home screen.
    func homeDates(from start: Date, before end: Date, calendar: Calendar = .current) -> [Date] {
        occurrences(from: start, to: end, calendar: calendar).filter { $0 < end }
    }
}
