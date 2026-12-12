import CryptoKit
import Foundation
import SwiftData

@Model
final class Reminder {
    var title: String = ""
    var notes: String = ""
    var dueDate: Date = Date.now
    var isCompleted: Bool = false
    var frequencyRaw: String = ReminderFrequency.once.rawValue
    /// Stable key for this reminder's local notification. Optional so existing
    /// rows and CloudKit records migrate without a default; NotificationService
    /// fills it in the first time it schedules the reminder.
    var notificationKey: UUID? = nil

    // Optional for stores and CloudKit rows written before recurring identities.
    var seriesID: UUID? = nil
    var seriesStep: Int? = nil
    var predecessorStep: Int? = nil
    var seriesAnchor: Date? = nil
    var seriesAnchorStep: Int? = nil
    var seriesTimeZone: String? = nil
    var seriesEdited: Bool? = nil
    var seriesReopened: Bool? = nil
    var seriesCompletionChangedAt: Date? = nil
    var seriesScheduleChangedAt: Date? = nil
    var seriesTitleChangedAt: Date? = nil
    var seriesHorseChangedAt: Date? = nil
    var seriesCopiedNotesDigest: Data? = nil

    var notesDigest: Data { Data(SHA256.hash(data: Data(notes.utf8))) }

    struct Occurrence: Hashable {
        let series: UUID
        let step: Int

        var key: String { "\(series.uuidString)-\(step)" }
    }

    var occurrence: Occurrence? {
        guard let seriesID, let seriesStep else { return nil }
        return Occurrence(series: seriesID, step: seriesStep)
    }

    /// The All Data CSV carries this metadata as one version-tolerant value.
    /// Dates retain the precision of the calendar anchor across CSV time zones.
    struct RecurrenceBackup: Codable, Equatable {
        let seriesID: UUID
        let step: Int
        let predecessor: Int?
        let anchor: Date?
        let anchorStep: Int?
        let timeZone: String?
        let edited: Bool?
        let reopened: Bool?
        let completionChangedAt: Date?
        let scheduleChangedAt: Date?
        let titleChangedAt: Date?
        let horseChangedAt: Date?
        let copiedNotesDigest: Data?
    }

    var recurrenceBackup: String {
        guard let occurrence else { return "" }
        let metadata = RecurrenceBackup(seriesID: occurrence.series, step: occurrence.step,
                                        predecessor: predecessorStep, anchor: seriesAnchor,
                                        anchorStep: seriesAnchorStep, timeZone: seriesTimeZone,
                                        edited: seriesEdited, reopened: seriesReopened,
                                        completionChangedAt: seriesCompletionChangedAt, scheduleChangedAt: seriesScheduleChangedAt,
                                        titleChangedAt: seriesTitleChangedAt, horseChangedAt: seriesHorseChangedAt,
                                        copiedNotesDigest: seriesCopiedNotesDigest)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(metadata) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    func restoreRecurrence(_ metadata: RecurrenceBackup?) {
        guard let metadata else { return }
        seriesID = metadata.seriesID
        seriesStep = metadata.step
        predecessorStep = metadata.predecessor
        seriesAnchor = metadata.anchor
        seriesAnchorStep = metadata.anchorStep
        seriesTimeZone = metadata.timeZone
        seriesEdited = metadata.edited
        seriesReopened = metadata.reopened
        seriesCompletionChangedAt = metadata.completionChangedAt
        seriesScheduleChangedAt = metadata.scheduleChangedAt
        seriesTitleChangedAt = metadata.titleChangedAt
        seriesHorseChangedAt = metadata.horseChangedAt
        seriesCopiedNotesDigest = metadata.copiedNotesDigest
    }

    @Relationship(deleteRule: .nullify)
    var horse: Horse? = nil

    var frequency: ReminderFrequency {
        get { ReminderFrequency(rawValue: frequencyRaw) ?? .once }
        set { frequencyRaw = newValue.rawValue }
    }

    func nextOccurrence() -> Date? {
        frequency.advance(dueDate)
    }

    init(
        title: String = "",
        notes: String = "",
        dueDate: Date = .now,
        isCompleted: Bool = false,
        frequency: ReminderFrequency = .once
    ) {
        self.title = title
        self.notes = notes
        self.dueDate = dueDate
        self.isCompleted = isCompleted
        self.frequencyRaw = frequency.rawValue
        self.notificationKey = UUID()
    }
}

extension ReminderFrequency {
    /// The calendar step between occurrences, or nil for `.once`.
    var step: (component: Calendar.Component, value: Int)? {
        switch self {
        case .once:       return nil
        case .daily:      return (.day, 1)
        case .weekly:     return (.weekOfYear, 1)
        case .monthly:    return (.month, 1)
        case .quarterly:  return (.month, 3)
        case .biannually: return (.month, 6)
        case .annually:   return (.year, 1)
        }
    }

    /// `date` moved forward by `count` occurrences. Steps are always taken from
    /// the original date, so a monthly series anchored on the 31st stays on the
    /// last day of short months instead of drifting to the 28th.
    func advance(_ date: Date, by count: Int = 1, calendar: Calendar = .current) -> Date? {
        guard let step else { return nil }
        return calendar.date(byAdding: step.component, value: step.value * count, to: date)
    }

    /// Find the first matching step without replaying the entire history of
    /// the series. Always advance from the original anchor for DST and month ends.
    func firstStep(from anchor: Date, onOrAfter start: Date, calendar: Calendar) -> Int? {
        guard step != nil else { return nil }
        if anchor >= start { return 0 }
        var lower = 0
        var upper = 1
        // More than the number of daily steps between distantPast and distantFuture.
        while let date = advance(anchor, by: upper, calendar: calendar), date < start {
            guard upper < 1 << 22 else { return nil }
            lower = upper
            upper *= 2
        }
        while upper - lower > 1 {
            let mid = lower + (upper - lower) / 2
            if let date = advance(anchor, by: mid, calendar: calendar), date < start {
                lower = mid
            } else {
                upper = mid
            }
        }
        guard let date = advance(anchor, by: upper, calendar: calendar), date >= start else { return nil }
        return upper
    }
}
