import Foundation
import Observation
import SwiftData

// Fetch descriptors and the derived values built from them for Home, Schedule
// and Accounting (#32). Each screen fetches only the rows it shows (a date range,
// a limit, a predicate) instead of loading whole tables and filtering in Swift,
// and builds its derived values once per render. The descriptors live here so
// the views' `@Query`s and the performance tests run the same fetches.

// MARK: - Date ranges

extension Calendar {
    /// The calendar month containing `date`, as `[start, end)`.
    func monthInterval(containing date: Date) -> DateInterval {
        let start = self.date(from: dateComponents([.year, .month], from: date)) ?? startOfDay(for: date)
        let end = self.date(byAdding: .month, value: 1, to: start) ?? start
        return DateInterval(start: start, end: end)
    }

    /// The days picked in a pair of date-only pickers, `start` day through `end`
    /// day, as `[startOfDay(start), startOfDay(end) + 1 day)`. Date pickers keep
    /// the time of day they were created with, so comparing the raw dates would
    /// drop records later on the end day or earlier on the start day. Empty (at
    /// the start day) when `end` is before `start`.
    func dayRange(from start: Date, through end: Date) -> DateInterval {
        let first = startOfDay(for: start)
        let afterLast = date(byAdding: .day, value: 1, to: startOfDay(for: end)) ?? first
        return DateInterval(start: first, end: max(first, afterLast))
    }
}

// MARK: - Transactions

extension Transaction {
    /// Stored raw value of an income transaction. Anything else reads back as an
    /// expense (see `type`), so expense predicates test `!= incomeRaw`.
    static let incomeRaw = TransactionType.income.rawValue

    /// Transactions dated in `[start, end)`.
    static func dated(from start: Date, before end: Date) -> Predicate<Transaction> {
        #Predicate<Transaction> { $0.date >= start && $0.date < end }
    }

    /// The All Transactions filters: optional type and category, and dates in
    /// `range` (`[start, end)`, see `Calendar.dayRange`). Unknown stored raw values
    /// match the same filters their computed `type` / `category` fall back to
    /// (expense / other).
    static func listPredicate(
        type: TransactionType?,
        category: TransactionCategory?,
        in range: DateInterval
    ) -> Predicate<Transaction> {
        let start = range.start
        let end = range.end
        let incomeRaw = Self.incomeRaw
        let anyType = type == nil
        let wantsIncome = type == .income
        let wantsExpense = type == .expense
        let anyCategory = category == nil
        let categoryRaw = category?.rawValue ?? ""
        let matchesUnknownCategory = category == .other
        let knownCategories = TransactionCategory.allCases.map(\.rawValue)
        return #Predicate<Transaction> { txn in
            txn.date >= start && txn.date < end
                && (anyType
                    || (wantsIncome && txn.typeRaw == incomeRaw)
                    || (wantsExpense && txn.typeRaw != incomeRaw))
                && (anyCategory
                    || txn.categoryRaw == categoryRaw
                    || (matchesUnknownCategory && !knownCategories.contains(txn.categoryRaw)))
        }
    }

    /// A client's transactions.
    static func forClient(_ clientID: PersistentIdentifier) -> Predicate<Transaction> {
        #Predicate<Transaction> { $0.client?.persistentModelID == clientID }
    }
}

/// Income, expenses and balance of a set of transactions, in one pass.
struct TransactionTotals: Equatable {
    var income: Double = 0
    var expenses: Double = 0
    var balance: Double { income - expenses }

    init(income: Double = 0, expenses: Double = 0) {
        self.income = income
        self.expenses = expenses
    }

    init(_ transactions: [Transaction]) {
        for txn in transactions {
            if txn.type == .income { income += txn.amount } else { expenses += txn.amount }
        }
    }

    /// Every transaction in the store. Fetches only the amount and type columns,
    /// so it stays cheap enough to run after a save rather than on every render.
    static func allTime(in context: ModelContext) -> TransactionTotals {
        var descriptor = FetchDescriptor<Transaction>()
        descriptor.propertiesToFetch = [\.amount, \.typeRaw]
        let all = (try? context.fetch(descriptor)) ?? []
        return TransactionTotals(all)
    }
}

// MARK: - Cache invalidation

/// Counters that tell Home which of its cached values are stale.
struct DataRevisions: Equatable {
    private(set) var horses = 0
    private(set) var clients = 0
    private(set) var transactions = 0

    /// Anything may have changed, e.g. after a CloudKit import.
    mutating func invalidateAll() {
        horses &+= 1
        clients &+= 1
        transactions &+= 1
    }

    /// Records a `ModelContext.didSave` from any context. A notification that
    /// doesn't say what changed invalidates everything.
    mutating func recordSave(_ userInfo: [AnyHashable: Any]?) {
        typealias Key = ModelContext.NotificationKey
        var changed: Set<String> = []
        var understood = false
        for key in [Key.insertedIdentifiers, .updatedIdentifiers, .deletedIdentifiers] {
            guard let value = userInfo?[key.rawValue] else { continue }
            guard let ids = value as? [PersistentIdentifier] else { return invalidateAll() }
            understood = true
            changed.formUnion(ids.map(\.entityName))
        }
        guard understood, userInfo?[Key.invalidatedAllIdentifiers.rawValue] == nil else { return invalidateAll() }
        if changed.contains(String(describing: Horse.self)) { horses &+= 1 }
        if changed.contains(String(describing: Client.self)) { clients &+= 1 }
        if changed.contains(String(describing: Transaction.self)) { transactions &+= 1 }
    }
}

/// A value rebuilt only when `version` differs from the last read. A class so
/// a view's body can fill it on demand without invalidating its own state.
final class VersionedCache<Value> {
    private var cached: (version: Int, value: Value)?

    func value(version: Int, make: () -> Value) -> Value {
        if let cached, cached.version == version { return cached.value }
        let value = make()
        cached = (version, value)
        return value
    }
}

/// The all-time balance. It reads every transaction, so it is computed off the
/// main actor, and a burst of saves (a CSV import or a restore) is coalesced.
@MainActor
@Observable
final class AllTimeBalanceCache {
    /// Nil until the first scan finishes; the previous value while a newer one is computed.
    private(set) var balance: Double?
    @ObservationIgnored private var loadedRevision: Int?
    @ObservationIgnored private var hasScanned = false
    @ObservationIgnored private let debounce: Duration
    @ObservationIgnored private let scan: @Sendable (ModelContainer) -> Double

    init(
        debounce: Duration = .milliseconds(500),
        scan: @escaping @Sendable (ModelContainer) -> Double = { TransactionTotals.allTime(in: ModelContext($0)).balance }
    ) {
        self.debounce = debounce
        self.scan = scan
    }

    /// Brings `balance` up to `revision`. Cancel the task running this when a
    /// newer revision arrives (as `.task(id:)` does): that restarts the wait,
    /// and drops the result of a scan already under way.
    func refresh(revision: Int, container: ModelContainer) async {
        guard revision != loadedRevision else { return }
        // Only the first scan starts at once.
        if hasScanned {
            try? await Task.sleep(for: debounce)
        }
        guard !Task.isCancelled else { return }
        hasScanned = true
        let scan = scan
        let result = await Task.detached(priority: .userInitiated) { scan(container) }.value
        guard !Task.isCancelled else { return }
        balance = result
        loadedRevision = revision
    }
}

// MARK: - Superseded care records

/// A vet, farrier or dentist record. A horse's newest record (by visit date,
/// then next due date) supersedes the `nextDueDate` of every older one, the same
/// rule NotificationService uses when scheduling.
protocol HorseCareRecord: PersistentModel {
    var date: Date { get }
    var nextDueDate: Date? { get }
    var horse: Horse? { get }
}

extension VetRecord: HorseCareRecord {}
extension FarrierVisit: HorseCareRecord {}
extension DentistVisit: HorseCareRecord {}

extension HorseCareRecord {
    /// Orders a horse's records: visit date, then next due date.
    var supersedeKey: SupersedeKey { SupersedeKey(date: date, due: nextDueDate ?? .distantPast) }
}

struct SupersedeKey: Comparable {
    let date: Date
    let due: Date
    static func < (lhs: SupersedeKey, rhs: SupersedeKey) -> Bool { (lhs.date, lhs.due) < (rhs.date, rhs.due) }
}

/// The kinds of care record that can supersede each other's due dates.
enum CareKind: CaseIterable, Sendable {
    case vet, farrier, dentist

    /// `PersistentIdentifier.entityName` (`Schema.entityName(for:)` needs iOS 18).
    var entityName: String {
        switch self {
        case .vet: "VetRecord"
        case .farrier: "FarrierVisit"
        case .dentist: "DentistVisit"
        }
    }

    /// The kinds whose newest records a `ModelContext.didSave` may have changed;
    /// all of them when the notification doesn't say what was saved.
    ///
    /// A horse counts only when deleted: saving anything linked to a horse (a
    /// lesson, a reminder) reports the horse as updated too, and moving a care
    /// record between horses reports the record itself.
    static func changed(in userInfo: [AnyHashable: Any]?) -> Set<CareKind> {
        typealias Key = ModelContext.NotificationKey
        func entities(_ key: Key) -> Set<String>? {
            (userInfo?[key.rawValue] as? [PersistentIdentifier]).map { Set($0.map(\.entityName)) }
        }
        let deleted = entities(.deletedIdentifiers)
        let changes = [entities(.insertedIdentifiers), entities(.updatedIdentifiers), deleted].compactMap { $0 }
        guard !changes.isEmpty, userInfo?[Key.invalidatedAllIdentifiers.rawValue] == nil,
              deleted?.contains("Horse") != true
        else { return Set(allCases) }
        return Set(allCases.filter { kind in changes.contains { $0.contains(kind.entityName) } })
    }
}

/// Each horse's newest vet, farrier and dentist record key. Built from one
/// fetch per kind, which is far cheaper than walking every horse's to-many
/// relationships (and, measured, cheaper than a partial fetch with prefetching).
struct NewestCareRecords {
    var vet: [PersistentIdentifier: SupersedeKey] = [:]
    var farrier: [PersistentIdentifier: SupersedeKey] = [:]
    var dentist: [PersistentIdentifier: SupersedeKey] = [:]

    /// One kind's newest keys, and its current records with a next due date.
    struct Scan: Equatable, Sendable {
        var newest: [PersistentIdentifier: SupersedeKey] = [:]
        /// Soonest due first.
        var scheduled: [PersistentIdentifier] = []
    }

    /// Reads the whole table for every kind, for tests and measurement. Views use
    /// `NewestCareRecordsStore`.
    static func fetch(in context: ModelContext) -> NewestCareRecords {
        func newest(_ kind: CareKind) -> [PersistentIdentifier: SupersedeKey] {
            (try? scan(kind, in: context))?.newest ?? [:]
        }
        return NewestCareRecords(vet: newest(.vet), farrier: newest(.farrier), dentist: newest(.dentist))
    }

    /// Reads one kind's whole table.
    static func scan(_ kind: CareKind, in context: ModelContext) throws -> Scan {
        func scan<R: HorseCareRecord>(_ descriptor: FetchDescriptor<R>) throws -> Scan {
            let records = try context.fetch(descriptor)
            var result = Scan()
            for record in records {
                guard let horseID = record.horse?.persistentModelID else { continue }
                let key = record.supersedeKey
                if let current = result.newest[horseID], current >= key { continue }
                result.newest[horseID] = key
            }
            result.scheduled = current(records.filter { $0.nextDueDate != nil }, newest: result.newest)
                .map(\.persistentModelID)
            return result
        }
        switch kind {
        case .vet: return try scan(FetchDescriptor<VetRecord>(sortBy: [SortDescriptor(\.nextDueDate)]))
        case .farrier: return try scan(FetchDescriptor<FarrierVisit>(sortBy: [SortDescriptor(\.nextDueDate)]))
        case .dentist: return try scan(FetchDescriptor<DentistVisit>(sortBy: [SortDescriptor(\.nextDueDate)]))
        }
    }

    /// Scans `kinds` off the main actor, in a new context so no registered model
    /// from before a CloudKit import is reused (as `NotificationCandidates.scan`).
    static func scan(_ kinds: Set<CareKind>, in container: ModelContainer) async throws -> [CareKind: Scan] {
        try await Task.detached(priority: .userInitiated) {
            let context = ModelContext(container)
            context.autosaveEnabled = false
            var scans: [CareKind: Scan] = [:]
            for kind in kinds { scans[kind] = try scan(kind, in: context) }
            return scans
        }.value
    }

    /// `records` without the superseded ones, in the same order. A record whose
    /// horse isn't in `newest` (not saved yet) or that has no horse is current.
    /// Empty while `newest` is nil (not read yet), rather than showing due dates
    /// that may turn out to be superseded.
    static func current<R: HorseCareRecord>(_ records: [R], newest: [PersistentIdentifier: SupersedeKey]?) -> [R] {
        guard let newest else { return [] }
        return records.filter { record in
            guard let horseID = record.horse?.persistentModelID, let latest = newest[horseID] else { return true }
            return record.supersedeKey >= latest
        }
    }
}

/// The app's one copy of the newest care records, shared by Home, the calendar
/// and the schedule lists (#183). A save rescans only the kinds it changed, off
/// the main actor, once a burst of saves (an import, a restore) settles.
@MainActor
@Observable
final class NewestCareRecordsStore {
    typealias Scanner = @MainActor (Set<CareKind>, ModelContainer) async throws -> [CareKind: NewestCareRecords.Scan]

    private var scans: [CareKind: NewestCareRecords.Scan] = [:]

    @ObservationIgnored private let container: ModelContainer
    @ObservationIgnored private let debounce: Duration
    @ObservationIgnored private let scanner: Scanner
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    /// Kinds changed since their last scan started.
    @ObservationIgnored private var stale: Set<CareKind> = []
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private(set) var refreshTask: Task<Void, Never>?

    /// Nothing is read until the first `invalidate`.
    init(container: ModelContainer, debounce: Duration = .milliseconds(150),
         scanner: @escaping Scanner = { try await NewestCareRecords.scan($0, in: $1) }) {
        self.container = container
        self.debounce = debounce
        self.scanner = scanner
        var names = [ModelContext.didSave]
        // SwiftData on iOS 17 and macOS 14 doesn't reliably post didSave, so
        // follow the app's own save notification there. It rescans every kind.
        if #unavailable(iOS 18, macOS 15) { names.append(.barnHubModelContextDidSave) }
        observers = names.map { name in
            // Parsed on the saving thread, where its context may be used.
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] note in
                guard (note.object as? ModelContext)?.container === container else { return }
                let kinds = CareKind.changed(in: note.userInfo)
                guard !kinds.isEmpty else { return }
                DispatchQueue.main.async { self?.invalidate(kinds) }
            }
        }
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    /// Nil until every kind has been read once.
    var newest: NewestCareRecords? {
        guard let vet = scans[.vet], let farrier = scans[.farrier], let dentist = scans[.dentist] else { return nil }
        return NewestCareRecords(vet: vet.newest, farrier: farrier.newest, dentist: dentist.newest)
    }

    /// The records of `kind` with a next due date that no newer record has
    /// superseded, soonest first. Nil until the kind has been read once.
    func scheduledIDs(_ kind: CareKind) -> [PersistentIdentifier]? { scans[kind]?.scheduled }

    /// Rescans `kinds` once no further change arrives for `debounce`.
    func invalidate(_ kinds: Set<CareKind> = Set(CareKind.allCases)) {
        stale.formUnion(kinds)
        revision &+= 1
        guard refreshTask == nil else { return }
        refreshTask = Task { [weak self] in
            await self?.refresh()
        }
    }

    private func refresh() async {
        defer { refreshTask = nil }
        while !stale.isEmpty {
            // The first read has nothing to show meanwhile, so it doesn't wait.
            var settled = scans.isEmpty ? revision : nil
            while settled != revision {
                settled = revision
                try? await Task.sleep(for: debounce)
            }
            let kinds = stale
            stale = []
            do {
                let result = try await scanner(kinds, container)
                // A kind saved during the scan is out of date: the next pass reads it again.
                for (kind, scan) in result where !stale.contains(kind) && scans[kind] != scan {
                    scans[kind] = scan
                }
            } catch {
                BarnHubLogger.error("Care record scan failed \(BarnHubLogger.errorSummary(error))")
                stale.formUnion(kinds)  // retried with the next change
                return
            }
        }
    }
}

// MARK: - Fetch descriptors

enum DashboardQueries {
    static let onceRaw = ReminderFrequency.once.rawValue

    static func vetDue(from start: Date, through end: Date) -> FetchDescriptor<VetRecord> {
        let past = Date.distantPast
        return FetchDescriptor(
            predicate: #Predicate<VetRecord> { ($0.nextDueDate ?? past) >= start && ($0.nextDueDate ?? past) <= end },
            sortBy: [SortDescriptor(\.nextDueDate)]
        )
    }

    static func farrierDue(from start: Date, through end: Date) -> FetchDescriptor<FarrierVisit> {
        let past = Date.distantPast
        return FetchDescriptor(
            predicate: #Predicate<FarrierVisit> { ($0.nextDueDate ?? past) >= start && ($0.nextDueDate ?? past) <= end },
            sortBy: [SortDescriptor(\.nextDueDate)]
        )
    }

    static func dentistDue(from start: Date, through end: Date) -> FetchDescriptor<DentistVisit> {
        let past = Date.distantPast
        return FetchDescriptor(
            predicate: #Predicate<DentistVisit> { ($0.nextDueDate ?? past) >= start && ($0.nextDueDate ?? past) <= end },
            sortBy: [SortDescriptor(\.nextDueDate)]
        )
    }

    // The Vet, Farrier and Dentist Schedule lists: the current records from
    // `NewestCareRecordsStore.scheduledIDs`, soonest first. Fetching them by ID
    // leaves the superseded history unread, and as a `@Query` still follows
    // edits and deletes at once.

    static func vetScheduled(_ ids: [PersistentIdentifier]) -> FetchDescriptor<VetRecord> {
        FetchDescriptor(
            predicate: #Predicate<VetRecord> { ids.contains($0.persistentModelID) && $0.nextDueDate != nil },
            sortBy: [SortDescriptor(\.nextDueDate)]
        )
    }

    static func farrierScheduled(_ ids: [PersistentIdentifier]) -> FetchDescriptor<FarrierVisit> {
        FetchDescriptor(
            predicate: #Predicate<FarrierVisit> { ids.contains($0.persistentModelID) && $0.nextDueDate != nil },
            sortBy: [SortDescriptor(\.nextDueDate)]
        )
    }

    static func dentistScheduled(_ ids: [PersistentIdentifier]) -> FetchDescriptor<DentistVisit> {
        FetchDescriptor(
            predicate: #Predicate<DentistVisit> { ids.contains($0.persistentModelID) && $0.nextDueDate != nil },
            sortBy: [SortDescriptor(\.nextDueDate)]
        )
    }

    /// Incomplete reminders due in `[start, end]`.
    static func reminders(from start: Date, through end: Date) -> FetchDescriptor<Reminder> {
        FetchDescriptor(
            predicate: #Predicate<Reminder> { !$0.isCompleted && $0.dueDate >= start && $0.dueDate <= end },
            sortBy: [SortDescriptor(\.dueDate)]
        )
    }

    /// Incomplete reminders due before `end`, which includes every overdue one.
    static func reminders(before end: Date) -> FetchDescriptor<Reminder> {
        FetchDescriptor(
            predicate: #Predicate<Reminder> { !$0.isCompleted && $0.dueDate < end },
            sortBy: [SortDescriptor(\.dueDate)]
        )
    }

    /// Lessons that can have a calendar occurrence in `[start, end]`: one-off
    /// lessons scheduled within the window and recurring series started by `end`.
    /// `Lesson.occurrences` treats an unknown frequency as one-off.
    static func calendarLessons(from start: Date, through end: Date) -> FetchDescriptor<Lesson> {
        let onceRaw = Self.onceRaw
        return FetchDescriptor(predicate: #Predicate<Lesson> { lesson in
            (lesson.nextDate ?? lesson.date) <= end
                && (lesson.frequencyRaw != onceRaw || (lesson.nextDate ?? lesson.date) >= start)
        })
    }

    /// Lessons Home can list in the half-open window `[start, end)`.
    static func homeLessons(from start: Date, before end: Date) -> FetchDescriptor<Lesson> {
        let onceRaw = Self.onceRaw
        return FetchDescriptor(
            predicate: #Predicate<Lesson> { lesson in
                (lesson.nextDate ?? lesson.date) < end
                    && (lesson.frequencyRaw != onceRaw || (lesson.nextDate ?? lesson.date) >= start)
            },
            sortBy: [SortDescriptor(\.date)]
        )
    }

    /// Unpaid lessons that have happened (dated at or before `end`), newest first.
    static func unpaidLessons(through end: Date, limit: Int) -> FetchDescriptor<Lesson> {
        var descriptor = FetchDescriptor(
            predicate: #Predicate<Lesson> { !$0.isPaid && $0.cost > 0 && $0.date <= end },
            sortBy: [SortDescriptor(\.date, order: .reverse)]
        )
        descriptor.fetchLimit = limit
        return descriptor
    }

    static var lowStockSupplies: FetchDescriptor<SupplyItem> {
        FetchDescriptor(predicate: #Predicate<SupplyItem> { $0.quantity <= $0.reorderThreshold })
    }

    static func transactions(in interval: DateInterval) -> FetchDescriptor<Transaction> {
        FetchDescriptor(
            predicate: Transaction.dated(from: interval.start, before: interval.end),
            sortBy: [SortDescriptor(\.date, order: .reverse)]
        )
    }

    static func recentTransactions(limit: Int) -> FetchDescriptor<Transaction> {
        var descriptor = FetchDescriptor<Transaction>(sortBy: [SortDescriptor(\.date, order: .reverse)])
        descriptor.fetchLimit = limit
        return descriptor
    }
}

// MARK: - Home summary

/// Everything Home shows that is derived from records, computed once per render
/// from the bounded fetches Home runs (see `HomeSummary.Window`).
struct HomeSummary {
    /// The fetch bounds as of `anchor`. Home rebuilds its queries when the date
    /// changes; the exact "now" cut-offs are applied when the summary is computed,
    /// so a later render stays correct.
    struct Window: Equatable {
        let anchor: Date
        let today: Date
        let month: DateInterval
        /// Lessons and reminders for the "Today & Tomorrow" list.
        let soonEnd: Date
        /// Care records due within a week of any time today, with slack.
        let dueEnd: Date

        init(anchor: Date, calendar: Calendar = .current) {
            let start = calendar.startOfDay(for: anchor)
            self.anchor = anchor
            self.today = start
            self.month = FinanceSummary.currentMonth(asOf: start, calendar: calendar)
            self.soonEnd = calendar.date(byAdding: .day, value: 2, to: start) ?? start
            self.dueEnd = calendar.date(byAdding: .day, value: 8, to: start) ?? start
        }
    }

    enum UpcomingKind { case lesson, vet, farrier, dentist, reminder }

    struct Upcoming: Identifiable {
        let id: ScheduleEventID
        let kind: UpcomingKind
        let date: Date
        let title: String
        let subtitle: String?
    }

    struct Inputs {
        var monthTransactions: [Transaction] = []
        var reminders: [Reminder] = []
        var lessons: [Lesson] = []
        var unpaidLessons: [Lesson] = []
        var vetRecords: [VetRecord] = []
        var farrierVisits: [FarrierVisit] = []
        var dentistVisits: [DentistVisit] = []
        var lowStock: [SupplyItem] = []
        /// Nil until the newest records are read; care due dates are left out.
        var newest: NewestCareRecords? = NewestCareRecords()
    }

    static let unpaidLimit = 4

    let month: TransactionTotals
    let nextScheduleItemToday: String?
    let upcoming: [Upcoming]
    let todayReminders: [Reminder]
    let overdueReminders: [Reminder]
    let unpaidLessons: [Lesson]
    let lowStock: [SupplyItem]
    let upcomingVet: [VetRecord]
    let upcomingFarrier: [FarrierVisit]
    let upcomingDentist: [DentistVisit]

    init(_ inputs: Inputs, now: Date = .now, calendar: Calendar = .current) {
        month = TransactionTotals(inputs.monthTransactions)
        lowStock = inputs.lowStock
        unpaidLessons = inputs.unpaidLessons.filter { $0.date <= now }

        let vet = NewestCareRecords.current(inputs.vetRecords, newest: inputs.newest?.vet)
        let farrier = NewestCareRecords.current(inputs.farrierVisits, newest: inputs.newest?.farrier)
        let dentist = NewestCareRecords.current(inputs.dentistVisits, newest: inputs.newest?.dentist)

        let startOfToday = calendar.startOfDay(for: now)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: startOfToday) ?? now
        let cutoff = calendar.date(byAdding: .day, value: 2, to: startOfToday) ?? now

        // Reminders: overdue for Action Items, today/tomorrow for the iPhone list.
        overdueReminders = inputs.reminders.filter { $0.dueDate < now }
        todayReminders = Array(inputs.reminders.lazy
            .filter { $0.dueDate >= now && $0.dueDate < cutoff }
            .prefix(3))

        // Alerts: care due within a week.
        let weekOut = calendar.date(byAdding: .day, value: 7, to: now) ?? now
        upcomingVet = vet.filter { $0.nextDueDate.map { $0 >= now && $0 <= weekOut } ?? false }
        upcomingFarrier = farrier.filter { $0.nextDueDate.map { $0 >= now && $0 <= weekOut } ?? false }
        upcomingDentist = dentist.filter { $0.nextDueDate.map { $0 >= now && $0 <= weekOut } ?? false }

        // Schedule tile: the next thing still to come today, e.g. "3:30 PM Lesson",
        // with the time in the app language's style (not cached; see CLAUDE.md).
        let timeStyle = Date.FormatStyle(date: .omitted, time: .shortened, locale: .app, calendar: calendar, timeZone: calendar.timeZone)
        func time(_ date: Date) -> String { date.formatted(timeStyle) }
        var next: (date: Date, label: String)?
        func consider(_ date: Date, _ label: String) {
            if next == nil || date < next!.date { next = (date, label) }
        }
        func considerDue(_ due: Date?, _ label: (String) -> String) {
            guard let due, due < tomorrow, due >= now else { return }
            consider(due, label(time(due)))
        }
        for record in vet {
            considerDue(record.nextDueDate) { appLocalized("\($0) Vet", comment: "Home Schedule tile: time of the next vet visit due today") }
        }
        for visit in farrier {
            considerDue(visit.nextDueDate) { appLocalized("\($0) Farrier", comment: "Home Schedule tile: time of the next farrier visit due today") }
        }
        for visit in dentist {
            considerDue(visit.nextDueDate) { appLocalized("\($0) Dentist", comment: "Home Schedule tile: time of the next dentist visit due today") }
        }

        // Expand each lesson just once for both the Schedule tile and the widget.
        var events: [Upcoming] = []
        let lessonTitle = appLocalized("Lesson", comment: "Dashboard event type")
        for lesson in inputs.lessons {
            let dates = lesson.homeDates(from: now, before: cutoff, calendar: calendar)
            guard let first = dates.first else { continue }
            if first < tomorrow {
                consider(first, appLocalized("\(time(first)) Lesson", comment: "Home Schedule tile: time of the next lesson today"))
            }
            let subtitle = [lesson.client?.fullName, lesson.horse?.name].compactMap { $0 }.joined(separator: " • ")
            for date in dates {
                events.append(Upcoming(
                    id: ScheduleEventID(lesson.persistentModelID, occurrence: date), kind: .lesson, date: date,
                    title: lessonTitle, subtitle: subtitle.isEmpty ? nil : subtitle
                ))
            }
        }
        nextScheduleItemToday = next?.label
        let vetTitle = appLocalized("Vet", comment: "Dashboard event type")
        for record in vet {
            guard let due = record.nextDueDate, due >= now, due < cutoff else { continue }
            events.append(Upcoming(
                id: ScheduleEventID(record.persistentModelID), kind: .vet, date: due,
                title: vetTitle, subtitle: record.horse?.name
            ))
        }
        let farrierTitle = appLocalized("Farrier", comment: "Dashboard event type")
        for visit in farrier {
            guard let due = visit.nextDueDate, due >= now, due < cutoff else { continue }
            events.append(Upcoming(
                id: ScheduleEventID(visit.persistentModelID), kind: .farrier, date: due,
                title: farrierTitle, subtitle: visit.horse?.name
            ))
        }
        let dentistTitle = appLocalized("Dentist", comment: "Dashboard event type")
        for visit in dentist {
            guard let due = visit.nextDueDate, due >= now, due < cutoff else { continue }
            events.append(Upcoming(
                id: ScheduleEventID(visit.persistentModelID), kind: .dentist, date: due,
                title: dentistTitle, subtitle: visit.horse?.name
            ))
        }
        let reminderFallback = appLocalized("Reminder", comment: "Dashboard event type")
        for reminder in inputs.reminders where reminder.dueDate >= now && reminder.dueDate < cutoff {
            events.append(Upcoming(
                id: ScheduleEventID(reminder.persistentModelID), kind: .reminder, date: reminder.dueDate,
                title: reminder.title.isEmpty ? reminderFallback : reminder.title, subtitle: reminder.horse?.name
            ))
        }
        upcoming = events.sorted { $0.date < $1.date }
    }

    /// Runs Home's fetches directly, for tests and measurement.
    static func fetchInputs(in context: ModelContext, window: Window, newest: NewestCareRecords? = nil) throws -> Inputs {
        Inputs(
            monthTransactions: try context.fetch(DashboardQueries.transactions(in: window.month)),
            reminders: try context.fetch(DashboardQueries.reminders(before: window.soonEnd)),
            lessons: try context.fetch(DashboardQueries.homeLessons(from: window.today, before: window.soonEnd)),
            unpaidLessons: try context.fetch(DashboardQueries.unpaidLessons(through: window.anchor, limit: unpaidLimit)),
            vetRecords: try context.fetch(DashboardQueries.vetDue(from: window.today, through: window.dueEnd)),
            farrierVisits: try context.fetch(DashboardQueries.farrierDue(from: window.today, through: window.dueEnd)),
            dentistVisits: try context.fetch(DashboardQueries.dentistDue(from: window.today, through: window.dueEnd)),
            lowStock: try context.fetch(DashboardQueries.lowStockSupplies),
            newest: newest ?? NewestCareRecords.fetch(in: context)
        )
    }
}

// MARK: - Schedule events

/// Identity of a calendar or dashboard event: the record, plus the occurrence
/// date for a recurring lesson.
struct ScheduleEventID: Hashable {
    let modelID: PersistentIdentifier
    let occurrence: Date?

    init(_ modelID: PersistentIdentifier, occurrence: Date? = nil) {
        self.modelID = modelID
        self.occurrence = occurrence
    }
}

/// Calendar events grouped by start of day, each day sorted by time.
struct ScheduleEventIndex {
    let byDay: [Date: [ScheduleEvent]]

    func events(on date: Date, calendar: Calendar = .current) -> [ScheduleEvent] {
        byDay[calendar.startOfDay(for: date)] ?? []
    }

    struct Inputs {
        var reminders: [Reminder] = []
        var vetRecords: [VetRecord] = []
        var farrierVisits: [FarrierVisit] = []
        var dentistVisits: [DentistVisit] = []
        var lessons: [Lesson] = []
        /// Nil until the newest records are read; care due dates are left out.
        var newest: NewestCareRecords? = NewestCareRecords()
    }

    /// The fetch window for the calendar showing `date`: its month plus a week
    /// either side, which covers the day, week and month grids.
    static func window(around date: Date, calendar: Calendar = .current) -> DateInterval {
        let month = calendar.monthInterval(containing: date)
        let start = calendar.date(byAdding: .day, value: -7, to: month.start) ?? month.start
        let end = calendar.date(byAdding: .day, value: 7, to: month.end) ?? month.end
        return DateInterval(start: start, end: end)
    }

    init(_ inputs: Inputs, window: DateInterval, calendar: Calendar = .current) {
        var events: [ScheduleEvent] = []
        events.reserveCapacity(inputs.reminders.count + inputs.vetRecords.count
            + inputs.farrierVisits.count + inputs.dentistVisits.count + inputs.lessons.count)

        for reminder in inputs.reminders {
            events.append(ScheduleEvent(
                id: ScheduleEventID(reminder.persistentModelID),
                date: reminder.dueDate,
                title: reminder.title,
                subtitle: reminder.horse?.name,
                type: .reminder,
                modelID: reminder.persistentModelID,
                durationMinutes: 30
            ))
        }

        let unknownHorse = appLocalized("Unknown Horse", comment: "Fallback horse name")
        let noClient = appLocalized("No Client", comment: "Calendar lesson title when the lesson has no client")
        func appendCare<R: HorseCareRecord>(
            _ records: [R], newest: [PersistentIdentifier: SupersedeKey]?, type: ScheduleEventType,
            title: (String) -> String, provider: (R) -> String
        ) {
            for record in NewestCareRecords.current(records, newest: newest) {
                guard let dueDate = record.nextDueDate else { continue }
                events.append(ScheduleEvent(
                    id: ScheduleEventID(record.persistentModelID),
                    date: dueDate,
                    title: title(record.horse?.name ?? unknownHorse),
                    subtitle: provider(record),
                    type: type,
                    modelID: record.persistentModelID,
                    durationMinutes: 60
                ))
            }
        }
        appendCare(inputs.vetRecords, newest: inputs.newest?.vet, type: .vet,
                   title: { appLocalized("Vet: \($0)", comment: "Calendar event title for a vet visit coming due: the horse's name") }) { $0.vetName }
        appendCare(inputs.farrierVisits, newest: inputs.newest?.farrier, type: .farrier,
                   title: { appLocalized("Farrier: \($0)", comment: "Calendar event title for a farrier visit coming due: the horse's name") }) { $0.farrierName }
        appendCare(inputs.dentistVisits, newest: inputs.newest?.dentist, type: .dentist,
                   title: { appLocalized("Dentist: \($0)", comment: "Calendar event title for a dentist visit coming due: the horse's name") }) { $0.dentistName }

        for lesson in inputs.lessons {
            let occurrences = lesson.occurrences(from: window.start, to: window.end, calendar: calendar)
            guard !occurrences.isEmpty else { continue }
            let subtitle = lesson.horse.map {
                appLocalized("\(lesson.lessonType.displayName) on \($0.name)", comment: "Calendar lesson subtitle: lesson type, then the horse ridden (e.g. 'Private on Star')")
            } ?? lesson.lessonType.displayName
            let title = lesson.client?.fullName ?? noClient
            for occurrence in occurrences {
                events.append(ScheduleEvent(
                    id: ScheduleEventID(lesson.persistentModelID, occurrence: occurrence),
                    date: occurrence,
                    title: title,
                    subtitle: subtitle,
                    type: .lesson,
                    modelID: lesson.persistentModelID,
                    durationMinutes: lesson.duration
                ))
            }
        }

        var grouped: [Date: [ScheduleEvent]] = [:]
        for event in events {
            grouped[calendar.startOfDay(for: event.date), default: []].append(event)
        }
        for day in grouped.keys {
            grouped[day]?.sort { $0.date < $1.date }
        }
        byDay = grouped
    }

    /// Runs the calendar's fetches directly, for tests and measurement.
    static func fetchInputs(in context: ModelContext, window: DateInterval, newest: NewestCareRecords? = nil) throws -> Inputs {
        Inputs(
            reminders: try context.fetch(DashboardQueries.reminders(from: window.start, through: window.end)),
            vetRecords: try context.fetch(DashboardQueries.vetDue(from: window.start, through: window.end)),
            farrierVisits: try context.fetch(DashboardQueries.farrierDue(from: window.start, through: window.end)),
            dentistVisits: try context.fetch(DashboardQueries.dentistDue(from: window.start, through: window.end)),
            lessons: try context.fetch(DashboardQueries.calendarLessons(from: window.start, through: window.end)),
            newest: newest ?? NewestCareRecords.fetch(in: context)
        )
    }
}

// MARK: - Barn and Schedule lists

extension DashboardQueries {
    /// The Reminders list. Completed rows pile up with every finished recurring
    /// reminder, so they are only fetched while they are shown (#186).
    static func reminderList(includeCompleted: Bool) -> FetchDescriptor<Reminder> {
        var predicate: Predicate<Reminder>?
        if !includeCompleted {
            predicate = #Predicate<Reminder> { !$0.isCompleted }
        }
        return FetchDescriptor(predicate: predicate, sortBy: [SortDescriptor(\.dueDate)])
    }

    /// The Lessons list, newest first. Upcoming skips one-off lessons scheduled
    /// before the start of `day`, which `Lesson.scheduledDate(onOrAfter:)` never
    /// lists; as in `Lesson.frequency`, unknown raw values count as one-off.
    static func lessonList(upcomingOnly: Bool, asOf day: Date = .now, calendar: Calendar = .current) -> FetchDescriptor<Lesson> {
        let recurringRaws = ReminderFrequency.allCases.filter { $0 != .once }.map(\.rawValue)
        var predicate: Predicate<Lesson>?
        if upcomingOnly {
            let start = calendar.startOfDay(for: day)
            predicate = #Predicate<Lesson> { recurringRaws.contains($0.frequencyRaw) || ($0.nextDate ?? $0.date) >= start }
        }
        return FetchDescriptor(predicate: predicate, sortBy: [SortDescriptor(\.date, order: .reverse)])
    }

    /// Barn notes, newest first, optionally of one category. As in
    /// `BarnNote.category`, unknown raw values count as General.
    static func barnNotes(category: BarnNoteCategory?) -> FetchDescriptor<BarnNote> {
        var predicate: Predicate<BarnNote>?
        if category == .general {
            let otherRaws = BarnNoteCategory.allCases.filter { $0 != .general }.map(\.rawValue)
            predicate = #Predicate<BarnNote> { !otherRaws.contains($0.categoryRaw) }
        } else if let raw = category?.rawValue {
            predicate = #Predicate<BarnNote> { $0.categoryRaw == raw }
        }
        return FetchDescriptor(predicate: predicate, sortBy: [SortDescriptor(\.date, order: .reverse)])
    }
}

/// One day's section of the Barn Notes list.
struct BarnNoteDay: Identifiable {
    /// The start of the day.
    let id: Date
    var notes: [BarnNote]

    /// Splits notes already sorted newest first into days, in one pass.
    static func group(_ notes: [BarnNote], calendar: Calendar = .current) -> [BarnNoteDay] {
        var days: [BarnNoteDay] = []
        for note in notes {
            // Newest first, so anything not before the last day's start is in it.
            if let start = days.last?.id, note.date >= start {
                days[days.count - 1].notes.append(note)
            } else {
                days.append(BarnNoteDay(id: calendar.startOfDay(for: note.date), notes: [note]))
            }
        }
        return days
    }

    func title(today: Date, yesterday: Date) -> String {
        if id == today { return appLocalized("Today", comment: "Barn notes section for today") }
        if id == yesterday { return appLocalized("Yesterday", comment: "Barn notes section for yesterday") }
        return id.formatted(.dateTime.month(.wide).day().year().locale(.app))
    }
}
