import Foundation
import SwiftData

/// Owns reminder completion, recurrence and reconciliation after CloudKit imports.
@MainActor
enum ReminderService {
    /// Records form edits before completion changes. A rescheduled occurrence
    /// keeps its identity and becomes the new calendar anchor for later steps.
    static func recordEdit(_ reminder: Reminder, scheduleChanged: Bool, titleChanged: Bool = false,
                           horseChanged: Bool = false, now: Date = .now, calendar: Calendar = .current) {
        if reminder.predecessorStep != nil {
            if scheduleChanged || titleChanged || horseChanged { reminder.seriesEdited = true }
            if scheduleChanged { reminder.seriesScheduleChangedAt = nextRevision(after: reminder.seriesScheduleChangedAt, now: now) }
            if titleChanged { reminder.seriesTitleChangedAt = nextRevision(after: reminder.seriesTitleChangedAt, now: now) }
            if horseChanged { reminder.seriesHorseChangedAt = nextRevision(after: reminder.seriesHorseChangedAt, now: now) }
        }
        guard reminder.frequency != .once else { return }
        identify(reminder, calendar: calendar)
        if scheduleChanged {
            reminder.seriesAnchor = reminder.dueDate
            reminder.seriesAnchorStep = reminder.seriesStep
        }
    }

    /// Creates a successor on completion and removes untouched successors on
    /// undo. Edited and completed successors keep their identity and are reused.
    @discardableResult
    static func setCompleted(
        _ reminder: Reminder,
        _ completed: Bool,
        in context: ModelContext,
        now: Date = .now,
        calendar: Calendar = .current
    ) throws -> Reminder? {
        guard reminder.isCompleted != completed else { return nil }
        let occurrence = reminder.occurrence ?? (reminder.frequency == .once ? nil :
            Reminder.Occurrence(series: reminder.notificationKey ?? UUID(), step: 0))

        var created: Reminder?
        if let occurrence {
            let series: UUID? = occurrence.series
            let step: Int? = occurrence.step
            let successors = try context.fetch(FetchDescriptor<Reminder>(predicate: #Predicate {
                $0.seriesID == series && $0.predecessorStep == step
            }))
            if reminder.notificationKey == nil {
                reminder.notificationKey = reminder.occurrence == nil ? occurrence.series : UUID()
            }
            identify(reminder, calendar: calendar)
            if completed {
                if successors.isEmpty,
                   let next = nextStep(after: reminder, occurrence: occurrence, now: now, calendar: calendar) {
                    let successor = Reminder(title: reminder.title, notes: reminder.notes,
                                             dueDate: next.date, frequency: reminder.frequency)
                    successor.seriesID = series
                    successor.seriesStep = next.step
                    successor.predecessorStep = step
                    successor.seriesAnchor = reminder.seriesAnchor
                    successor.seriesAnchorStep = reminder.seriesAnchorStep
                    successor.seriesTimeZone = reminder.seriesTimeZone
                    successor.seriesCopiedNotesDigest = reminder.notesDigest
                    context.insert(successor)
                    successor.horse = reminder.horse
                    created = successor
                }
                reminder.seriesReopened = nil
            } else {
                reminder.seriesReopened = true
                for successor in successors where isUntouched(successor) { context.delete(successor) }
            }
            reminder.seriesCompletionChangedAt = nextRevision(after: reminder.seriesCompletionChangedAt, now: now)
        }
        reminder.isCompleted = completed
        try context.save()
        NotificationCenter.default.post(name: .barnHubModelContextDidSave, object: context)
        return created
    }

    private static func nextRevision(after previous: Date?, now: Date) -> Date {
        max(now, previous?.addingTimeInterval(0.001) ?? now)
    }

    private static func identify(_ reminder: Reminder, calendar: Calendar) {
        if reminder.occurrence == nil {
            // Old devices may already share this key. A legacy row without one
            // receives a key when first used or scheduled.
            let key = reminder.notificationKey ?? UUID()
            reminder.notificationKey = key
            reminder.seriesID = key
            reminder.seriesStep = 0
        }
        if reminder.seriesAnchor == nil {
            reminder.seriesAnchor = reminder.dueDate
            reminder.seriesAnchorStep = reminder.seriesStep
        }
        if reminder.seriesTimeZone == nil {
            reminder.seriesTimeZone = calendar.timeZone.identifier
        }
    }

    private static func nextStep(after reminder: Reminder, occurrence: Reminder.Occurrence,
                                 now: Date, calendar: Calendar) -> (step: Int, date: Date)? {
        var scheduleCalendar = Calendar(identifier: .gregorian)
        scheduleCalendar.timeZone = reminder.seriesTimeZone.flatMap(TimeZone.init(identifier:)) ?? calendar.timeZone
        let today = scheduleCalendar.startOfDay(for: now)
        let anchor = reminder.seriesAnchor ?? reminder.dueDate
        let anchorStep = reminder.seriesAnchorStep ?? occurrence.step
        guard (0..<Int.max / 12).contains(occurrence.step),
              (0...occurrence.step).contains(anchorStep),
              let first = reminder.frequency.firstStep(from: anchor, onOrAfter: today, calendar: scheduleCalendar)
        else { return nil }
        let offset = max(first, occurrence.step - anchorStep + 1)
        guard let due = reminder.frequency.advance(anchor, by: offset, calendar: scheduleCalendar) else { return nil }
        return (anchorStep + offset, due)
    }

    private static func isUntouched(_ reminder: Reminder) -> Bool {
        !reminder.isCompleted && !isEdited(reminder) && reminder.seriesReopened != true
    }

    private static func isEdited(_ reminder: Reminder) -> Bool {
        reminder.seriesEdited == true || notesWereEdited(reminder)
    }

    private static func notesWereEdited(_ reminder: Reminder) -> Bool {
        reminder.seriesCopiedNotesDigest.map { $0 != reminder.notesDigest } == true
    }

    private static func latestEdit(_ copies: [Reminder], at revision: KeyPath<Reminder, Date?>) -> Reminder? {
        copies.filter { $0[keyPath: revision] != nil }.max {
            ($0[keyPath: revision] ?? .distantPast) < ($1[keyPath: revision] ?? .distantPast)
        }
    }

    /// Reconciles imported copies independently of notification permission.
    /// A row's notification UUID is a stable tie-breaker between CloudKit
    /// records, while series and step identify the occurrence they represent.
    /// If saving fails and `context` had no earlier edits, the merge is rolled
    /// back so it doesn't stay pending in the app's context.
    static func reconcile(in context: ModelContext) throws {
        let startedClean = !context.hasChanges
        let reminders = try context.fetch(FetchDescriptor<Reminder>(predicate: #Predicate { $0.seriesID != nil }))
        var groups: [Reminder.Occurrence: [Reminder]] = [:]
        for reminder in reminders {
            guard let occurrence = reminder.occurrence else { continue }
            groups[occurrence, default: []].append(reminder)
        }

        let survivors = groups.compactMapValues { copies -> Reminder? in
            guard copies.count > 1 else { return copies.first }
            let sorted = copies.sorted {
                ($0.notificationKey?.uuidString ?? "") < ($1.notificationKey?.uuidString ?? "")
            }
            guard let winner = sorted.first else { return nil }
            if let edit = latestEdit(sorted, at: \.seriesScheduleChangedAt), edit !== winner {
                winner.dueDate = edit.dueDate
                winner.frequencyRaw = edit.frequencyRaw
                winner.seriesAnchor = edit.seriesAnchor
                winner.seriesAnchorStep = edit.seriesAnchorStep
                winner.seriesTimeZone = edit.seriesTimeZone
                winner.seriesScheduleChangedAt = edit.seriesScheduleChangedAt
            }
            if let edit = latestEdit(sorted, at: \.seriesTitleChangedAt), edit !== winner {
                winner.title = edit.title
                winner.seriesTitleChangedAt = edit.seriesTitleChangedAt
            }
            if let edit = latestEdit(sorted, at: \.seriesHorseChangedAt) {
                if edit !== winner {
                    winner.horse = edit.horse
                    winner.seriesHorseChangedAt = edit.seriesHorseChangedAt
                }
            } else if winner.horse == nil {
                winner.horse = sorted.lazy.compactMap(\.horse).first
            }
            if sorted.contains(where: isEdited) { winner.seriesEdited = true }
            let editedNotes = Set(sorted.filter(notesWereEdited).map(\.notes))
            if editedNotes.count == 1, let notes = editedNotes.first {
                winner.notes = notes
            } else if editedNotes.count > 1 {
                // Union whole paragraphs so a later import of a previously
                // seen edit does not append that text again.
                winner.notes = Set(editedNotes.flatMap { $0.components(separatedBy: "\n\n") }
                    .filter { !$0.isEmpty }).sorted().joined(separator: "\n\n")
            }
            // The sorted physical UUIDs break ties between simultaneous
            // updates. A later completion supersedes an older explicit undo.
            let latest = latestEdit(sorted, at: \.seriesCompletionChangedAt)
                ?? sorted.first { $0.isCompleted || $0.seriesReopened == true }
            if let latest, latest !== winner {
                winner.isCompleted = latest.isCompleted
                winner.seriesReopened = latest.seriesReopened
                winner.seriesCompletionChangedAt = latest.seriesCompletionChangedAt
            }
            for duplicate in sorted.dropFirst() { context.delete(duplicate) }
            return winner
        }

        // An explicit undo can import before its successor. Also collapse
        // untouched alternatives created when two offline completions skipped
        // different numbers of overdue steps.
        let children = Dictionary(grouping: survivors.values.compactMap { reminder in
            reminder.predecessorStep.flatMap { step in
                reminder.seriesID.map { (Reminder.Occurrence(series: $0, step: step), reminder) }
            }
        }, by: { $0.0 })
        for (parent, entries) in children {
            let successors = entries.map(\.1)
            let retained = survivors[parent]?.seriesReopened == true
                ? nil : successors.min { ($0.seriesStep ?? 0) < ($1.seriesStep ?? 0) }
            for successor in successors where successor !== retained && isUntouched(successor) {
                context.delete(successor)
            }
        }

        guard context.hasChanges else { return }
        do {
            try context.save()
        } catch {
            if startedClean { context.rollback() }
            throw error
        }
    }
}
