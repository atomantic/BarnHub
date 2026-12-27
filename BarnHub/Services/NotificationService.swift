import Foundation
import UserNotifications
import SwiftData
import CoreData
import CryptoKit

// MARK: - Notification center abstraction

/// The slice of `UNUserNotificationCenter` that `NotificationService` uses, so
/// tests can swap in an in-memory fake.
protocol NotificationCenterScheduling: AnyObject {
    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool
    func currentAuthorizationStatus() async -> UNAuthorizationStatus
    func pendingNotificationRequests() async -> [UNNotificationRequest]
    func deliveredNotificationIdentifiers() async -> [String]
    func add(_ request: UNNotificationRequest) async throws
    func removePendingNotificationRequests(withIdentifiers identifiers: [String])
    func removeDeliveredNotifications(withIdentifiers identifiers: [String])
    func removeAllPendingNotificationRequests()
    func removeAllDeliveredNotifications()
}

extension UNUserNotificationCenter: NotificationCenterScheduling {
    func currentAuthorizationStatus() async -> UNAuthorizationStatus {
        await notificationSettings().authorizationStatus
    }

    func deliveredNotificationIdentifiers() async -> [String] {
        await deliveredNotifications().map(\.request.identifier)
    }
}

extension Notification.Name {
    /// Posted after `ModelContext.saveWithLogging()` / `deleteWithLogging(_:)`
    /// succeed, so derived state (local notifications) follows every edit,
    /// including cascade deletes of a horse and Delete All.
    static let barnHubModelContextDidSave = Notification.Name("net.shadowpuppet.BarnBook.modelContextDidSave")
}

// MARK: - Planning

/// Something with a due date that may deserve a notification.
struct NotificationDueItem: Equatable, Sendable {
    enum Kind: String, Sendable { case reminder, vet, farrier, dentist, lesson }

    /// Stable per-record key, e.g. `reminder-<uuid>`.
    let key: String
    let kind: Kind
    let title: String
    let body: String
    let deepLink: String
    let dueDate: Date
}

/// One notification request the service wants pending.
struct PlannedNotification: Equatable {
    enum Trigger: Equatable {
        /// Fire at this local date and time.
        case at(Date)
        /// Already late today: fire shortly after scheduling.
        case soon
    }

    let identifier: String
    let title: String
    let body: String
    let deepLink: String
    /// The intended delivery time, used for ordering and change detection.
    let fireDate: Date
    let trigger: Trigger

    /// Stored in `userInfo` so a pending request can be compared with the plan
    /// without decoding its trigger.
    var fingerprint: String {
        "\(title)|\(body)|\(deepLink)|\(Int(fireDate.timeIntervalSince1970))"
    }
}

struct NotificationPlan: Equatable {
    var items: [PlannedNotification]
    var summary: PlannedNotification?

    var all: [PlannedNotification] { items + (summary.map { [$0] } ?? []) }
}

/// Pure scheduling rules, kept free of SwiftData and UserNotifications so they
/// can be tested directly.
enum NotificationPlanner {
    /// Local hour that per-item notifications fire on their due day.
    static let itemHour = 8
    /// Local hour of the morning summary.
    static let summaryHour = 7
    /// iOS keeps at most 64 pending requests per app; leave room for the summary.
    static let maxItemRequests = 60
    static let summaryIdentifier = "morning-summary"

    static func staleDeliveredIdentifiers(
        delivered: [String], activeKeys: Set<String>, includeReminders: Bool
    ) -> [String] {
        // Match BarnHub item IDs and capture the key, including the series step.
        let itemIdentifier = #/
            (
                reminder-series-[A-Fa-f0-9]{8}(?:-[A-Fa-f0-9]{4}){3}-[A-Fa-f0-9]{12}--?[0-9]+
                | (?:reminder|vet|farrier|dentist)-[A-Fa-f0-9]{8}(?:-[A-Fa-f0-9]{4}){3}-[A-Fa-f0-9]{12}
                | lesson-[a-f0-9]{64}
            )-[0-9]{8}(?:-late)?
            /#
        return delivered.filter { identifier in
            if identifier == summaryIdentifier { return includeReminders && activeKeys.isEmpty }
            if !includeReminders && identifier.hasPrefix("reminder-") { return false }
            guard let match = identifier.wholeMatch(of: itemIdentifier) else { return false }
            return !activeKeys.contains(String(match.1))
        }
    }

    /// - Parameters:
    ///   - scheduledIdentifiers: regular and "fire soon" requests already
    ///     handed to the system. Don't repeat a delivered alert on activation.
    ///   - pendingIdentifiers: identifiers currently pending.
    static func plan(
        items: [NotificationDueItem],
        now: Date,
        calendar: Calendar = .current,
        scheduledIdentifiers: Set<String> = [],
        pendingIdentifiers: Set<String> = [],
        maxItemRequests: Int = NotificationPlanner.maxItemRequests
    ) -> NotificationPlan {
        let today = calendar.startOfDay(for: now)
        var planned: [PlannedNotification] = []

        for item in items {
            let dueDay = calendar.startOfDay(for: item.dueDate)
            // Lessons that have already begun no longer need an alert.
            guard dueDay >= today,
                  item.kind != .lesson || item.dueDate > now,
                  let morning = calendar.date(bySettingHour: itemHour, minute: 0, second: 0, of: dueDay)
            else { continue }

            // Early lessons receive their alert by the start of the lesson.
            let fireDate = item.kind == .lesson ? min(morning, item.dueDate) : morning
            let stamp = dayStamp(dueDay, calendar: calendar)
            if fireDate > now {
                planned.append(PlannedNotification(
                    identifier: "\(item.key)-\(stamp)",
                    title: item.title, body: item.body, deepLink: item.deepLink,
                    fireDate: fireDate, trigger: .at(fireDate)
                ))
            } else {
                // Due today but 8:00 has passed (e.g. added this afternoon):
                // notify once, shortly, instead of dropping it.
                let regular = "\(item.key)-\(stamp)"
                if pendingIdentifiers.contains(regular) {
                    // At the delivery boundary leave the original request alone.
                    planned.append(PlannedNotification(
                        identifier: regular, title: item.title, body: item.body, deepLink: item.deepLink,
                        fireDate: fireDate, trigger: .at(fireDate)
                    ))
                    continue
                }
                guard !scheduledIdentifiers.contains(regular) else { continue }
                let identifier = "\(regular)-late"
                if scheduledIdentifiers.contains(identifier),
                   !pendingIdentifiers.contains(identifier) {
                    continue
                }
                planned.append(PlannedNotification(
                    identifier: identifier,
                    title: item.title, body: item.body, deepLink: item.deepLink,
                    fireDate: fireDate, trigger: .soon
                ))
            }
        }

        planned.sort { ($0.fireDate, $0.identifier) < ($1.fireDate, $1.identifier) }
        return NotificationPlan(
            items: Array(planned.prefix(maxItemRequests)),
            summary: summary(items: items, now: now, calendar: calendar)
        )
    }

    /// A single-shot summary at the next 7:00, counting what will be overdue or
    /// due that day. Recomputed on every sync, so it never goes stale.
    static func summary(items: [NotificationDueItem], now: Date, calendar: Calendar = .current) -> PlannedNotification? {
        guard let todayAtHour = calendar.date(bySettingHour: summaryHour, minute: 0, second: 0, of: now),
              let fireDate = todayAtHour > now ? todayAtHour : calendar.date(byAdding: .day, value: 1, to: todayAtHour)
        else { return nil }
        let summaryDay = calendar.startOfDay(for: fireDate)

        var overdue = 0
        var dueToday = 0
        for item in items {
            let dueDay = calendar.startOfDay(for: item.dueDate)
            if dueDay < summaryDay {
                if item.kind != .lesson { overdue += 1 }
            } else if dueDay == summaryDay {
                dueToday += 1
            }
        }
        guard overdue > 0 || dueToday > 0 else { return nil }

        return PlannedNotification(
            identifier: summaryIdentifier,
            title: appLocalized("Good Morning from BarnHub", comment: "Morning summary notification title"),
            body: summaryBody(overdue: overdue, dueToday: dueToday),
            deepLink: "barnhub://home",
            fireDate: fireDate,
            trigger: .at(fireDate)
        )
    }

    static func summaryBody(overdue: Int, dueToday: Int) -> String {
        switch (overdue > 0, dueToday > 0) {
        case (true, true):
            return appLocalized("You have \(overdue) overdue tasks and \(dueToday) tasks due today.",
                                comment: "Morning summary body: overdue and due-today task counts")
        case (true, false):
            return appLocalized("You have \(overdue) overdue tasks.",
                                comment: "Morning summary body: overdue task count")
        default:
            return appLocalized("You have \(dueToday) tasks due today.",
                                comment: "Morning summary body: due-today task count")
        }
    }

    /// Locale-independent `yyyyMMdd`.
    static func dayStamp(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d%02d%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}

// MARK: - Service

/// Keeps the app's local notifications in line with the store.
///
/// Every sync rebuilds the wanted set (incomplete reminders, upcoming lessons,
/// and the latest vet/farrier/dentist record per horse), caps it below iOS's
/// 64-request limit, and diffs it against what is pending: stale requests are
/// removed and missing or changed ones added. Delivered alerts are removed when
/// their tasks are no longer active. Syncs run on launch, on scene activation,
/// after `saveWithLogging()`, after CloudKit imports
/// (`NSPersistentStoreRemoteChange`), and on time-zone or calendar-day changes.
@MainActor
@Observable
final class NotificationService {
    private(set) var isAuthorized = false

    @ObservationIgnored private let center: NotificationCenterScheduling
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let calendar: Calendar
    @ObservationIgnored private let now: () -> Date

    @ObservationIgnored private let scanCandidates: @MainActor (ModelContainer, Date, Calendar, Bool) async throws -> NotificationCandidateSnapshot
    @ObservationIgnored private weak var modelContext: ModelContext?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var pendingSync: Task<Void, Never>?
    @ObservationIgnored private var isSyncing = false
    @ObservationIgnored private var queuedSync: (context: ModelContext, revision: Int)?
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private var bulkOperationCount = 0
    /// Bumped by `cancelAllNotifications()`, so a pass that started before it
    /// doesn't write its delivery history back.
    @ObservationIgnored private var clearedGeneration = 0

    /// True between `beginBulkStoreOperation()` and its matching end.
    var isSuspended: Bool { bulkOperationCount > 0 }

    private static let scheduledIdentifiersKey = "net.shadowpuppet.BarnBook.notifications.lateIdentifiers"

    init(
        center: NotificationCenterScheduling = UNUserNotificationCenter.current(),
        defaults: UserDefaults = .standard,
        calendar: Calendar = .autoupdatingCurrent,
        now: @escaping () -> Date = { .now },
        scanCandidates: @escaping @MainActor (ModelContainer, Date, Calendar, Bool) async throws -> NotificationCandidateSnapshot = NotificationCandidates.scan
    ) {
        self.center = center
        self.defaults = defaults
        self.calendar = calendar
        self.now = now
        self.scanCandidates = scanCandidates
    }

    // MARK: Authorization

    func requestAuthorization() async {
        do {
            let granted = try await center.requestAuthorization(options: [.alert, .sound, .badge])
            isAuthorized = granted
            BarnHubLogger.info("Notification authorization granted=\(granted)")
            if granted { requestSync(delay: .zero) }
        } catch {
            BarnHubLogger.error("Notification authorization failed: \(BarnHubLogger.errorSummary(error))")
        }
    }

    func refreshAuthorizationStatus() async {
        isAuthorized = Self.allowsScheduling(await center.currentAuthorizationStatus())
    }

    private static func allowsScheduling(_ status: UNAuthorizationStatus) -> Bool {
        status == .authorized || status == .provisional
    }

    /// Removes every pending and delivered BarnHub notification, after Delete All
    /// Data. The save hook's sync would drop pending requests for deleted records
    /// too, but only when authorized and attached; this also clears delivered
    /// ones and the morning summary.
    func cancelAllNotifications() {
        guard StorageMode.current == .cloudKit else { return }
        revision &+= 1
        clearedGeneration &+= 1
        center.removeAllPendingNotificationRequests()
        center.removeAllDeliveredNotifications()
        defaults.removeObject(forKey: Self.scheduledIdentifiersKey)
        BarnHubLogger.info("Cancelled all notifications")
    }

    // MARK: Bulk store operations

    /// Stops syncing while a background job deletes or inserts in bulk, so the
    /// app context isn't reconciled against a half-written store. A pass already
    /// in flight gives up at its next check. Calls nest; balance each with
    /// `endBulkStoreOperation`.
    func beginBulkStoreOperation() {
        bulkOperationCount += 1
        revision &+= 1
        pendingSync?.cancel()
        pendingSync = nil
        queuedSync = nil
    }

    /// Ends one bulk operation. The last one to end syncs once, if `syncAfter`,
    /// covering the saves and imports ignored meanwhile.
    func endBulkStoreOperation(syncAfter: Bool = true) {
        guard isSuspended else { return }
        bulkOperationCount -= 1
        if !isSuspended && syncAfter { requestSync(delay: .zero) }
    }

    // MARK: Triggers

    /// Binds the service to the app's store and starts following saves,
    /// CloudKit imports, time-zone changes and day rollover. Safe to call more than once.
    func attach(to context: ModelContext) {
        if modelContext !== context {
            modelContext = context
            revision &+= 1
        }
        guard observers.isEmpty else { return }
        let triggers: [(Notification.Name, Duration)] = [
            (.barnHubModelContextDidSave, .milliseconds(300)),
            // CloudKit imports arrive in bursts; let them settle first.
            (.NSPersistentStoreRemoteChange, .seconds(2)),
            // Fire dates and the single-shot morning summary depend on both.
            (.NSSystemTimeZoneDidChange, .seconds(1)),
            (.NSCalendarDayChanged, .seconds(1)),
        ]
        // The service lives as long as the app; the observers hold it weakly.
        observers = triggers.map { name, delay in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.requestSync(delay: delay) }
            }
        }
    }

    /// Invalidate immediately so a result can never outlive a save during the
    /// debounce window. Only the replacement scan waits for the burst to settle.
    func requestSync(delay: Duration = .milliseconds(300)) {
        guard !isSuspended else { return }
        revision &+= 1
        pendingSync?.cancel()
        pendingSync = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled, let self else { return }
            pendingSync = nil
            await sync()
        }
    }

    /// Allow only one scan and diff at a time. Overlapping calls keep just the
    /// latest queued pass, including when a debounce expires mid-scan.
    func sync(context explicitContext: ModelContext? = nil) async {
        guard !isSuspended, let context = explicitContext ?? modelContext else { return }
        pendingSync?.cancel()
        pendingSync = nil
        revision &+= 1
        queuedSync = (context, revision)
        guard !isSyncing else { return }

        isSyncing = true
        defer { isSyncing = false }
        while let next = queuedSync {
            queuedSync = nil
            guard next.revision == revision else { continue }
            await performSync(in: next.context, revision: next.revision)
        }
    }

    private func performSync(in context: ModelContext, revision: Int) async {
        let container = context.container
        let includeReminders = reconcileReminders(in: context)
        let status = await center.currentAuthorizationStatus()
        guard revision == self.revision else { return }
        isAuthorized = Self.allowsScheduling(status)
        guard isAuthorized else { return }

        func scan() async throws -> NotificationCandidateSnapshot {
            try await scanCandidates(container, now(), calendar, includeReminders)
        }

        let items: [NotificationDueItem]
        do {
            var snapshot = try await scan()
            guard revision == self.revision else { return }
            if !context.hasChanges, !snapshot.missingKeys.isEmpty {
                // Persist legacy keys only after accepting the scan. Read the
                // store again so the requests use the committed keys and values.
                try NotificationCandidates.backfill(snapshot.missingKeys, in: context)
                snapshot = try await scan()
                guard revision == self.revision, snapshot.missingKeys.isEmpty else { return }
            }
            items = snapshot.items
        } catch {
            BarnHubLogger.error("Notification candidate scan failed: \(BarnHubLogger.errorSummary(error))")
            return
        }

        let pending = await center.pendingNotificationRequests()
        guard revision == self.revision else { return }
        let currentDate = now()
        let pendingFingerprints = Dictionary(
            pending.map { ($0.identifier, $0.content.userInfo["fingerprint"] as? String) },
            uniquingKeysWith: { first, _ in first }
        )
        let generation = clearedGeneration
        var scheduled = Set(defaults.stringArray(forKey: Self.scheduledIdentifiersKey) ?? [])
        // Deferred reminders keep their pending requests, which use up part of
        // the cap, and the scan can't count them for the morning summary.
        let preservedReminders = includeReminders ? 0 : pendingFingerprints.keys.filter { $0.hasPrefix("reminder-") }.count
        var plan = NotificationPlanner.plan(
            items: items,
            now: currentDate,
            calendar: calendar,
            scheduledIdentifiers: scheduled,
            pendingIdentifiers: Set(pendingFingerprints.keys),
            maxItemRequests: max(0, NotificationPlanner.maxItemRequests - preservedReminders)
        )
        if !includeReminders { plan.summary = nil }
        let wanted = Dictionary(plan.all.map { ($0.identifier, $0) }, uniquingKeysWith: { first, _ in first })

        let stale = pendingFingerprints.compactMap { identifier, fingerprint -> String? in
            if !includeReminders,
               identifier.hasPrefix("reminder-") || identifier == NotificationPlanner.summaryIdentifier {
                return nil
            }
            return wanted[identifier]?.fingerprint == fingerprint ? nil : identifier
        }
        if !stale.isEmpty {
            center.removePendingNotificationRequests(withIdentifiers: stale)
        }

        let delivered = await center.deliveredNotificationIdentifiers()
        guard revision == self.revision else { return }
        let staleDelivered = NotificationPlanner.staleDeliveredIdentifiers(
            delivered: delivered, activeKeys: Set(items.map(\.key)), includeReminders: includeReminders
        )
        if !staleDelivered.isEmpty {
            center.removeDeliveredNotifications(withIdentifiers: staleDelivered)
        }

        // Keep today's delivery history across relaunches plus future requests
        // still in the plan. Drop cancelled future requests so they can be re-added.
        let stamp = NotificationPlanner.dayStamp(currentDate, calendar: calendar)
        let pastItemHour = calendar.component(.hour, from: currentDate) >= NotificationPlanner.itemHour
        scheduled = scheduled.filter {
            (!includeReminders && $0.hasPrefix("reminder-")) ||
            (pastItemHour && $0.hasSuffix("-\(stamp)")) || $0.hasSuffix("-\(stamp)-late")
        }
        for item in plan.items where pendingFingerprints[item.identifier] == item.fingerprint {
            scheduled.insert(item.identifier)
        }
        // An add can suspend while a save arrives. Record successfully-added
        // requests even then, and let the replacement pass reconcile them.
        // Unless everything was cancelled meanwhile.
        defer {
            if generation == clearedGeneration {
                let stored = defaults.stringArray(forKey: Self.scheduledIdentifiersKey) ?? []
                if Set(stored) != scheduled {
                    defaults.set(scheduled.sorted(), forKey: Self.scheduledIdentifiersKey)
                }
            }
        }
        var added = 0
        for planned in plan.all where pendingFingerprints[planned.identifier] != planned.fingerprint {
            guard revision == self.revision else { return }
            do {
                try await center.add(makeRequest(planned))
                added += 1
                if planned.identifier != NotificationPlanner.summaryIdentifier { scheduled.insert(planned.identifier) }
            } catch {
                BarnHubLogger.error("Failed to schedule notification id=\(planned.identifier): \(BarnHubLogger.errorSummary(error))")
            }
        }

        BarnHubLogger.info("Notification sync candidates=\(items.count) wanted=\(wanted.count) removed=\(stale.count) removedDelivered=\(staleDelivered.count) added=\(added)")
    }

    private func reconcileReminders(in context: ModelContext) -> Bool {
        // Reconcile in the app context so open views see deletions. A busy
        // context gets another pass after its pending edits are saved.
        guard !context.hasChanges else { return false }
        do {
            try ReminderService.reconcile(in: context)
            return true
        } catch {
            BarnHubLogger.error("Reminder reconciliation failed: \(BarnHubLogger.errorSummary(error))")
            return false
        }
    }

    private func makeRequest(_ planned: PlannedNotification) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = planned.title
        content.body = planned.body
        content.sound = .default
        content.userInfo = ["deepLink": planned.deepLink, "fingerprint": planned.fingerprint]

        let trigger: UNNotificationTrigger
        switch planned.trigger {
        case .at(let date):
            let components = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
            trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        case .soon:
            trigger = UNTimeIntervalNotificationTrigger(timeInterval: 60, repeats: false)
        }
        return UNNotificationRequest(identifier: planned.identifier, content: content, trigger: trigger)
    }
}

// MARK: - Candidates

struct NotificationCandidateSnapshot: Sendable {
    struct MissingKey: Sendable {
        let kind: NotificationDueItem.Kind
        let id: PersistentIdentifier
    }

    var items: [NotificationDueItem] = []
    var missingKeys: [MissingKey] = []
}

private protocol NotificationKeyedRecord: PersistentModel {
    var notificationKey: UUID? { get set }
}

extension Reminder: NotificationKeyedRecord {}
extension VetRecord: NotificationKeyedRecord {}
extension FarrierVisit: NotificationKeyedRecord {}
extension DentistVisit: NotificationKeyedRecord {}

enum NotificationCandidates {
    static func scan(
        in container: ModelContainer, now: Date = .now, calendar: Calendar = .current, includeReminders: Bool = true
    ) async throws -> NotificationCandidateSnapshot {
        // Create and use the context off the main actor. A new context for each
        // pass avoids keeping registered models from before a CloudKit import.
        try await Task.detached(priority: .utility) {
            let context = ModelContext(container)
            context.autosaveEnabled = false
            return try collect(in: context, now: now, calendar: calendar, includeReminders: includeReminders)
        }.value
    }

    private static func collect(
        in context: ModelContext, now: Date, calendar: Calendar, includeReminders: Bool
    ) throws -> NotificationCandidateSnapshot {
        var snapshot = NotificationCandidateSnapshot()
        func append(
            _ record: some NotificationKeyedRecord, kind: NotificationDueItem.Kind,
            title: String, body: String, deepLink: String, dueDate: Date, occurrenceKey: String? = nil
        ) {
            guard let key = occurrenceKey ?? record.notificationKey.map({ "\(kind.rawValue)-\($0.uuidString)" }) else {
                snapshot.missingKeys.append(.init(kind: kind, id: record.persistentModelID))
                return
            }
            snapshot.items.append(NotificationDueItem(
                key: key, kind: kind, title: title,
                body: body, deepLink: deepLink, dueDate: dueDate
            ))
        }
        let fallbackHorse = appLocalized("Horse", comment: "Fallback name for horse in notification")
        func body(_ horse: Horse?, _ detail: String) -> String {
            let name = horse?.name ?? fallbackHorse
            return detail.isEmpty ? name : "\(name) — \(detail)"
        }

        if includeReminders {
            let reminderTitle = appLocalized("Reminder", comment: "Notification title for a reminder")
            func appendReminder(_ reminder: Reminder, occurrenceKey: String? = nil) {
                let text = reminder.horse.map { "\(reminder.title) — \($0.name)" } ?? reminder.title
                append(reminder, kind: .reminder, title: reminderTitle, body: text,
                       deepLink: "barnhub://schedule/reminders", dueDate: reminder.dueDate,
                       occurrenceKey: occurrenceKey)
            }
            let reminders = try context.fetch(FetchDescriptor<Reminder>(predicate: #Predicate { !$0.isCompleted }))
            // An import can land between reconciliation and this read. Still
            // plan once per occurrence, even when those copies have different dates.
            var occurrences: [Reminder.Occurrence: Reminder] = [:]
            for reminder in reminders {
                if let occurrence = reminder.occurrence {
                    if let previous = occurrences[occurrence],
                       (previous.notificationKey?.uuidString ?? "") <= (reminder.notificationKey?.uuidString ?? "") {
                        continue
                    }
                    occurrences[occurrence] = reminder
                } else {
                    appendReminder(reminder)
                }
            }
            for (occurrence, reminder) in occurrences {
                appendReminder(reminder, occurrenceKey: "reminder-series-\(occurrence.key)")
            }
        }

        let vetTitle = appLocalized("Vet Appointment Due", comment: "Notification title for vet appointment")
        let vetRecords = try context.fetch(FetchDescriptor<VetRecord>())
        for record in latestPerHorse(vetRecords, horse: { $0.horse }, date: { $0.date }, due: { $0.nextDueDate }) {
            guard let due = record.nextDueDate else { continue }
            append(record, kind: .vet, title: vetTitle,
                   body: body(record.horse, record.vetName), deepLink: "barnhub://schedule/vet", dueDate: due)
        }

        let farrierTitle = appLocalized("Farrier Visit Due", comment: "Notification title for farrier visit")
        let farrierVisits = try context.fetch(FetchDescriptor<FarrierVisit>())
        for visit in latestPerHorse(farrierVisits, horse: { $0.horse }, date: { $0.date }, due: { $0.nextDueDate }) {
            guard let due = visit.nextDueDate else { continue }
            append(visit, kind: .farrier, title: farrierTitle,
                   body: body(visit.horse, visit.farrierName), deepLink: "barnhub://schedule/farrier", dueDate: due)
        }

        let dentistTitle = appLocalized("Dentist Visit Due", comment: "Notification title for dentist visit")
        let dentistVisits = try context.fetch(FetchDescriptor<DentistVisit>())
        for visit in latestPerHorse(dentistVisits, horse: { $0.horse }, date: { $0.date }, due: { $0.nextDueDate }) {
            guard let due = visit.nextDueDate else { continue }
            append(visit, kind: .dentist, title: dentistTitle,
                   body: body(visit.horse, visit.dentistName), deepLink: "barnhub://schedule/dentist", dueDate: due)
        }

        snapshot.items += try lessonItems(in: context, now: now, calendar: calendar)
        return snapshot
    }

    private static func lessonItems(in context: ModelContext, now: Date, calendar: Calendar) throws -> [NotificationDueItem] {
        let start = calendar.startOfDay(for: now)
        // Include the entire 30th day ahead.
        guard let end = calendar.date(byAdding: .day, value: 31, to: start) else { return [] }
        let once = ReminderFrequency.once.rawValue
        let lessons = try context.fetch(FetchDescriptor<Lesson>(predicate: #Predicate { lesson in
            (lesson.nextDate ?? lesson.date) < end &&
            (lesson.frequencyRaw != once || (lesson.nextDate ?? lesson.date) >= start)
        }))

        let title = appLocalized("Lesson", comment: "Notification title for an upcoming lesson")
        let timeStyle = Date.FormatStyle(date: .omitted, time: .shortened, locale: .app,
                                        calendar: calendar, timeZone: calendar.timeZone)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try lessons.flatMap { lesson -> [NotificationDueItem] in
            // A one-off entered without an explicit next date uses its lesson date.
            let occurrences = lesson.isRecurring
                ? lesson.occurrences(from: start, to: end, calendar: calendar)
                : [lesson.recurrenceAnchor]
            let dates = occurrences.filter { $0 >= start && $0 < end }
            guard !dates.isEmpty else { return [] }

            // Committed store IDs survive edits and relaunches on this device.
            // Use canonical JSON so dictionary key order cannot change the digest.
            let data = try encoder.encode(lesson.persistentModelID)
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            let details = [lesson.lessonType.displayName, lesson.client?.fullName, lesson.horse?.name]
                .compactMap { $0 }.filter { !$0.isEmpty }
            return dates.map { date in
                NotificationDueItem(key: "lesson-\(digest)", kind: .lesson, title: title,
                                    body: ([date.formatted(timeStyle)] + details).joined(separator: " • "),
                                    deepLink: "barnhub://schedule/lessons", dueDate: date)
            }
        }
    }

    /// Backfill in the app context after revision validation, so registered
    /// records and the detached candidate snapshot see the same keys. Does
    /// nothing while `context` has other edits, so a failed save can roll back.
    @MainActor
    static func backfill(_ keys: [NotificationCandidateSnapshot.MissingKey], in context: ModelContext) throws {
        guard !context.hasChanges else { return }
        func assign<Record: NotificationKeyedRecord>(_ type: Record.Type, id: PersistentIdentifier) {
            guard let record: Record = context.existingModel(for: id), record.notificationKey == nil else { return }
            record.notificationKey = UUID()
        }
        for key in keys {
            switch key.kind {
            case .reminder: assign(Reminder.self, id: key.id)
            case .vet: assign(VetRecord.self, id: key.id)
            case .farrier: assign(FarrierVisit.self, id: key.id)
            case .dentist: assign(DentistVisit.self, id: key.id)
            case .lesson: break // Lesson keys are derived from the local store ID.
            }
        }
        guard context.hasChanges else { return }
        do {
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
    }

    /// The most recent record (by visit date, then next due date) for each horse.
    /// Records without a horse each stand alone.
    static func latestPerHorse<T: PersistentModel>(
        _ records: [T],
        horse: (T) -> Horse?,
        date: (T) -> Date,
        due: (T) -> Date?
    ) -> [T] {
        var latest: [PersistentIdentifier: T] = [:]
        for record in records {
            let groupKey = horse(record)?.persistentModelID ?? record.persistentModelID
            if let current = latest[groupKey] {
                let isNewer = (date(record), due(record) ?? .distantPast) > (date(current), due(current) ?? .distantPast)
                if isNewer { latest[groupKey] = record }
            } else {
                latest[groupKey] = record
            }
        }
        return Array(latest.values)
    }
}

// MARK: - Delegate

/// Shows notifications while the app is in front and turns taps into deep
/// links. Installed as the notification center's delegate in `BarnHubApp.init`
/// so a tap that cold-launches the app is not lost; the link waits in
/// `pendingDeepLink` until the root view routes it.
@MainActor
@Observable
final class NotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationDelegate()

    private(set) var pendingDeepLink: URL?

    /// Returns and clears the pending link.
    func consumeDeepLink() -> URL? {
        defer { pendingDeepLink = nil }
        return pendingDeepLink
    }

    func receive(deepLink: String?) {
        guard let deepLink, let url = URL(string: deepLink) else { return }
        pendingDeepLink = url
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let link = response.notification.request.content.userInfo["deepLink"] as? String
        Task { @MainActor in
            NotificationDelegate.shared.receive(deepLink: link)
            completionHandler()
        }
    }
}
