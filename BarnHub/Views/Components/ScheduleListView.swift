import SwiftUI
import SwiftData

/// A list of vet, farrier or dentist records with a next due date. Like Home,
/// the calendar and notifications, it leaves out a due date that a newer record
/// for the same horse has superseded (#50).
struct ScheduleListView<Record: HorseCareRecord>: View {
    @Environment(Router.self) private var router
    @Environment(NewestCareRecordsStore.self) private var careRecords

    let kind: CareKind
    /// Fetches the current records by ID, in display order.
    let descriptor: ([PersistentIdentifier]) -> FetchDescriptor<Record>
    let editRoute: (PersistentIdentifier) -> HorseRoute
    let providerName: (Record) -> String
    let description: (Record) -> String
    let navigationTitle: LocalizedStringKey
    let emptyIcon: String
    let emptyTitle: LocalizedStringKey
    let emptySubtitle: LocalizedStringKey
    let addRoute: BarnRoute
    let addLabel: LocalizedStringKey

    var body: some View {
        Group {
            if let ids = careRecords.scheduledIDs(kind) {
                QueryContent(descriptor(ids)) { list($0) }
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(navigationTitle)
        .inlineNavTitle()
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    router.navigate(to: addRoute)
                } label: {
                    Label(addLabel, systemImage: "plus")
                }
            }
        }
    }

    @ViewBuilder
    private func list(_ records: [Record]) -> some View {
        if records.isEmpty {
            EmptyStateView(
                icon: emptyIcon,
                title: emptyTitle,
                subtitle: emptySubtitle
            )
        } else {
            List {
                ForEach(records) { record in
                    let route = editRoute(record.persistentModelID)
                    Button {
                        router.navigate(to: route, tab: .schedule)
                    } label: {
                        ScheduleRecordRow(
                            horseName: record.horse?.name ?? appLocalized("Unknown Horse", comment: "Fallback horse name"),
                            providerName: providerName(record),
                            description: description(record),
                            nextDueDate: record.nextDueDate
                        )
                    }
                    .contextMenu {
                        Button("Edit", systemImage: "pencil") {
                            router.navigate(to: route, tab: .schedule)
                        }
                        if let horseID = record.horse?.persistentModelID {
                            Button("View Horse", systemImage: "figure.equestrian.sports") {
                                router.navigate(to: HorseRoute.detail(horseID), tab: .schedule)
                            }
                        }
                    }
                    .foregroundStyle(.primary)  // not .tint(.primary): a hierarchical tint can loop endlessly on Mac Catalyst
                }
            }
        }
    }
}
