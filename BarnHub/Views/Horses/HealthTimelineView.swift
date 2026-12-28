import Combine
import CoreData
import SwiftUI
import SwiftData

enum TimelineEventType: String, CaseIterable, Sendable {
    case vet, farrier, dentist, weight

    var label: String {
        switch self {
        case .vet: return appLocalized("Vet", comment: "Schedule event type")
        case .farrier: return appLocalized("Farrier", comment: "Schedule event type")
        case .dentist: return appLocalized("Dentist", comment: "Schedule event type")
        case .weight: return appLocalized("Weight", comment: "Health timeline filter: weight entries")
        }
    }

    var icon: String {
        switch self {
        case .vet: return "cross.case.fill"
        case .farrier: return "hammer.fill"
        case .dentist: return "mouth.fill"
        case .weight: return "scalemass.fill"
        }
    }

    var color: Color {
        switch self {
        case .vet: return .blue
        case .farrier: return .orange
        case .dentist: return .purple
        case .weight: return .green
        }
    }
}

struct TimelineEvent: Identifiable, Sendable {
    let id: String
    let modelID: PersistentIdentifier?
    let date: Date
    let type: TimelineEventType
    let title: String
    let subtitle: String
    let detail: String?
    let cost: Double?

    init(
        id: String,
        modelID: PersistentIdentifier? = nil,
        date: Date,
        type: TimelineEventType,
        title: String,
        subtitle: String,
        detail: String?,
        cost: Double?
    ) {
        self.id = id
        self.modelID = modelID
        self.date = date
        self.type = type
        self.title = title
        self.subtitle = subtitle
        self.detail = detail
        self.cost = cost
    }

    func destination(horseID: PersistentIdentifier) -> HorseRoute? {
        switch type {
        case .vet: modelID.map(HorseRoute.editVetRecord)
        case .farrier: modelID.map(HorseRoute.editFarrierVisit)
        case .dentist: modelID.map(HorseRoute.editDentistVisit)
        case .weight: .weightChart(horseID)
        }
    }
}

/// Fetch the visible window and one lookahead per selected category. Read
/// from the start on expansion so writes cannot shift an old paging offset.
struct HealthTimelinePage: Sendable {
    static let size = 50

    let events: [TimelineEvent]
    let hasMore: Bool

    static func load(
        in container: ModelContainer,
        horseID: PersistentIdentifier,
        filters: Set<TimelineEventType>,
        limit: Int = size
    ) async throws -> Self {
        let worker = Task.detached(priority: .userInitiated) {
            let context = ModelContext(container)
            context.autosaveEnabled = false
            var candidates: [any TimelineRecord] = []
            for type in TimelineEventType.allCases where filters.contains(type) {
                try Task.checkCancellation()
                switch type {
                case .vet: candidates += try fetch(VetRecord.self, in: context, horseID: horseID, limit: limit)
                case .farrier: candidates += try fetch(FarrierVisit.self, in: context, horseID: horseID, limit: limit)
                case .dentist: candidates += try fetch(DentistVisit.self, in: context, horseID: horseID, limit: limit)
                case .weight: candidates += try fetch(WeightEntry.self, in: context, horseID: horseID, limit: limit)
                }
            }
            // Keep the order of categories and fetched rows when their dates tie.
            candidates.sort { $0.date > $1.date }
            return Self(events: candidates.prefix(limit).map(\.timelineEvent),
                        hasMore: candidates.count > limit)
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    private static func fetch<Record: TimelineRecord>(
        _ type: Record.Type, in context: ModelContext,
        horseID: PersistentIdentifier, limit: Int
    ) throws -> [Record] {
        // The concrete predicates avoid translating protocol key paths for the store.
        var descriptor = FetchDescriptor(
            predicate: Record.timelinePredicate(horseID),
            sortBy: [SortDescriptor(Record.timelineDate, order: .reverse)]
        )
        descriptor.fetchLimit = limit + 1
        return try context.fetch(descriptor)
    }

    @MainActor
    static func changes(in container: ModelContainer) -> AnyPublisher<Void, Never> {
        let notifications = NotificationCenter.default
        let storeURLs = Set(container.configurations.map { $0.url.standardizedFileURL })
        let remoteChanges = notifications.publisher(for: .NSPersistentStoreRemoteChange)
            .filter { notice in
                guard let url = notice.userInfo?[NSPersistentStoreURLKey] as? URL else { return false }
                return storeURLs.contains(url.standardizedFileURL)
            }
        return notifications.publisher(for: ModelContext.didSave)
            .merge(with: notifications.publisher(for: .barnHubModelContextDidSave))
            .receive(on: RunLoop.main)
            .filter { ($0.object as? ModelContext)?.container === container }
            .merge(with: remoteChanges)
            .debounce(for: .milliseconds(150), scheduler: RunLoop.main)
            .map { _ in () }
            .eraseToAnyPublisher()
    }
}

private protocol TimelineRecord: PersistentModel {
    static var timelineDate: KeyPath<Self, Date> { get }
    static func timelinePredicate(_ horseID: PersistentIdentifier) -> Predicate<Self>
    var date: Date { get }
    var timelineEvent: TimelineEvent { get }
}

extension VetRecord: TimelineRecord {
    fileprivate static var timelineDate: KeyPath<VetRecord, Date> { \.date }

    fileprivate static func timelinePredicate(_ horseID: PersistentIdentifier) -> Predicate<VetRecord> {
        #Predicate { $0.horse?.persistentModelID == horseID }
    }

    fileprivate var timelineEvent: TimelineEvent {
        TimelineEvent(
            id: "vet-\(persistentModelID)",
            modelID: persistentModelID,
            date: date,
            type: .vet,
            title: descriptionText.isEmpty ? appLocalized("Vet Visit", comment: "Health timeline title for a vet record without a description") : descriptionText,
            subtitle: vetName,
            detail: nextDueDate.map { appLocalized("Next due: \($0.shortFormatted)", comment: "When the next visit is due") },
            cost: cost > 0 ? cost : nil
        )
    }
}

extension FarrierVisit: TimelineRecord {
    fileprivate static var timelineDate: KeyPath<FarrierVisit, Date> { \.date }

    fileprivate static func timelinePredicate(_ horseID: PersistentIdentifier) -> Predicate<FarrierVisit> {
        #Predicate { $0.horse?.persistentModelID == horseID }
    }

    fileprivate var timelineEvent: TimelineEvent {
        TimelineEvent(
            id: "farrier-\(persistentModelID)",
            modelID: persistentModelID,
            date: date,
            type: .farrier,
            title: serviceDescription.isEmpty ? appLocalized("Farrier Visit", comment: "Health timeline title for a farrier visit without a description") : serviceDescription,
            subtitle: farrierName,
            detail: nextDueDate.map { appLocalized("Next due: \($0.shortFormatted)", comment: "When the next visit is due") },
            cost: cost > 0 ? cost : nil
        )
    }
}

extension DentistVisit: TimelineRecord {
    fileprivate static var timelineDate: KeyPath<DentistVisit, Date> { \.date }

    fileprivate static func timelinePredicate(_ horseID: PersistentIdentifier) -> Predicate<DentistVisit> {
        #Predicate { $0.horse?.persistentModelID == horseID }
    }

    fileprivate var timelineEvent: TimelineEvent {
        TimelineEvent(
            id: "dentist-\(persistentModelID)",
            modelID: persistentModelID,
            date: date,
            type: .dentist,
            title: serviceDescription.isEmpty ? appLocalized("Dentist Visit", comment: "Health timeline title for a dentist visit without a description") : serviceDescription,
            subtitle: dentistName,
            detail: nextDueDate.map { appLocalized("Next due: \($0.shortFormatted)", comment: "When the next visit is due") },
            cost: cost > 0 ? cost : nil
        )
    }
}

extension WeightEntry: TimelineRecord {
    fileprivate static var timelineDate: KeyPath<WeightEntry, Date> { \.date }

    fileprivate static func timelinePredicate(_ horseID: PersistentIdentifier) -> Predicate<WeightEntry> {
        #Predicate { $0.horse?.persistentModelID == horseID }
    }

    fileprivate var timelineEvent: TimelineEvent {
        TimelineEvent(
            id: "weight-\(persistentModelID)",
            modelID: persistentModelID,
            date: date,
            type: .weight,
            title: appLocalized("\(Int(exactly: weight.rounded(.towardZero)) ?? 0) lbs", comment: "Health timeline title for a weight entry: the weight in pounds"),
            subtitle: appLocalized("Weight recorded", comment: "Health timeline subtitle for a weight entry"),
            detail: nil,
            cost: nil
        )
    }
}

struct HealthTimelineView: View {
    let horseID: PersistentIdentifier
    @Environment(\.modelContext) private var modelContext
    @Environment(\.locale) private var locale
    @Environment(Router.self) private var router

    @State private var activeFilters: Set<TimelineEventType> = Set(TimelineEventType.allCases)
    @State private var showAddWeight = false
    @State private var newWeight: String = ""
    @State private var toast = ToastState()

    @State private var cache: Cache?
    @State private var storeRevision = 0
    @State private var attempt = 0
    @State private var expandedWindow: Window?
    @State private var completedRequest: Request?

    private struct Scope: Equatable {
        let horseID: PersistentIdentifier
        let containerID: ObjectIdentifier
        let filters: Set<TimelineEventType>
        let locale: Locale
    }

    private struct Window: Equatable {
        let scope: Scope
        let limit: Int
    }

    private struct Request: Equatable {
        let window: Window
        let storeRevision: Int
        let attempt: Int
    }

    private struct Cache {
        let request: Request
        let page: HealthTimelinePage
    }

    var body: some View {
        let container = modelContext.container
        let scope = Scope(horseID: horseID, containerID: ObjectIdentifier(container),
                          filters: activeFilters, locale: locale)
        let window = expandedWindow.flatMap { $0.scope == scope ? $0 : nil }
            ?? Window(scope: scope, limit: HealthTimelinePage.size)
        let request = Request(window: window, storeRevision: storeRevision, attempt: attempt)
        let visible = cache.flatMap { $0.request.window.scope == scope ? $0.page : nil }
        let isLoading = completedRequest != request
        let failed = !isLoading && cache?.request != request

        return List {
            Section {
                filterBar
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }

            ForEach(visible?.events ?? []) { event in
                if let destination = event.destination(horseID: horseID) {
                    Button {
                        router.navigate(to: destination)
                    } label: {
                        timelineRow(event)
                            .contentShape(Rectangle())
                    }
                    .foregroundStyle(.primary)
                } else {
                    timelineRow(event)
                }
            }

            if isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity)
            } else if failed {
                VStack(alignment: .leading) {
                    Text("Could Not Load Health Events")
                    Button("Retry") { attempt += 1 }
                }
            } else if visible?.hasMore == true {
                Button("Load Older Events") {
                    expandedWindow = Window(scope: scope, limit: window.limit + HealthTimelinePage.size)
                }
            } else if visible?.events.isEmpty == true {
                EmptyStateView(
                    icon: "heart.text.clipboard",
                    title: "No Health Events",
                    subtitle: "Add vet, farrier, or dentist visits, or weight logs to build a timeline."
                )
            }
        }
        .task(id: request) { await load(request) }
        .task(id: scope.containerID) {
            for await _ in HealthTimelinePage.changes(in: container).values {
                storeRevision += 1
            }
        }
        .onAppear { storeRevision += 1 }
        .navigationTitle("Health Timeline")
        .inlineNavTitle()
        .toolbar {
            ToolbarItem(placement: .trailingBar) {
                NavigationLink(value: HorseRoute.weightChart(horseID)) {
                    Label("Weight Trend", systemImage: "chart.line.uptrend.xyaxis")
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button {
                        router.navigate(to: HorseRoute.addVetRecord(horseID))
                    } label: {
                        Label("Add Vet Record", systemImage: TimelineEventType.vet.icon)
                    }
                    Button {
                        router.navigate(to: HorseRoute.addFarrierVisit(horseID))
                    } label: {
                        Label("Add Farrier Visit", systemImage: TimelineEventType.farrier.icon)
                    }
                    Button {
                        router.navigate(to: HorseRoute.addDentistVisit(horseID))
                    } label: {
                        Label("Add Dentist Visit", systemImage: TimelineEventType.dentist.icon)
                    }
                    Button {
                        showAddWeight = true
                    } label: {
                        Label("Log Weight", systemImage: TimelineEventType.weight.icon)
                    }
                } label: {
                    Label("Add Event", systemImage: "plus")
                }
            }
        }
        .alert("Log Weight", isPresented: $showAddWeight) {
            TextField("Weight (lbs)", text: $newWeight)
                .decimalKeyboard()
            Button("Save") { saveWeight() }
            Button("Cancel", role: .cancel) { newWeight = "" }
        } message: {
            Text("Enter the current weight in pounds.")
        }
        .toast(toast)
    }

    private func load(_ request: Request) async {
        guard cache?.request != request else {
            completedRequest = request
            return
        }

        do {
            let page = try await HealthTimelinePage.load(
                in: modelContext.container,
                horseID: request.window.scope.horseID,
                filters: request.window.scope.filters,
                limit: request.window.limit
            )
            try Task.checkCancellation()
            cache = Cache(request: request, page: page)
        } catch {
            guard !Task.isCancelled else { return }
            BarnHubLogger.error("Health timeline fetch failed")
        }
        completedRequest = request
    }

    private var filterBar: some View {
        HStack(spacing: 8) {
            ForEach(TimelineEventType.allCases, id: \.self) { type in
                Button {
                    if activeFilters.contains(type) {
                        activeFilters.remove(type)
                    } else {
                        activeFilters.insert(type)
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: type.icon)
                            .font(.caption2)
                        Text(type.label)
                            .font(.caption)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        Capsule()
                            .fill(activeFilters.contains(type) ? type.color.opacity(0.2) : Color.gray.opacity(0.1))
                    )
                    .foregroundStyle(activeFilters.contains(type) ? type.color : .secondary)
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func timelineRow(_ event: TimelineEvent) -> some View {
        HStack(spacing: 12) {
            Circle()
                .fill(event.type.color)
                .frame(width: 10, height: 10)
                .frame(width: 24)

            Image(systemName: event.type.icon)
                .font(.caption)
                .foregroundStyle(event.type.color)
                .frame(width: 20)

            VStack(alignment: .leading, spacing: 2) {
                Text(event.title)
                    .font(.subheadline.weight(.medium))
                Text(event.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let detail = event.detail {
                    Text(detail)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 2) {
                Text(event.date.shortFormatted)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let cost = event.cost {
                    Text(cost.asCurrency)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func saveWeight() {
        guard let weightValue = CurrencyField.parse(newWeight, locale: locale), weightValue > 0,
              let pounds = Int(exactly: weightValue.rounded(.towardZero)) else {
            newWeight = ""
            toast.show(appLocalized("Enter a valid weight greater than zero.", comment: "Validation error when logging a horse weight"), isError: true)
            return
        }
        guard let horse: Horse = modelContext.existingModel(for: horseID) else { return }
        guard modelContext.prepareForEdit(reportingTo: toast) else { return }

        let entry = WeightEntry(date: .now, weight: weightValue)
        entry.horse = horse
        modelContext.insert(entry)
        horse.weight = weightValue
        guard modelContext.saveEdit(reportingTo: toast) else { return }
        BarnHubLogger.success("Weight logged weight=\(weightValue)")
        toast.show(appLocalized("Weight logged: \(pounds) lbs", comment: "Weight logging confirmation"))
        newWeight = ""
    }
}
