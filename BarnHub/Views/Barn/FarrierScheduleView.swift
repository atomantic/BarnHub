import SwiftUI

struct FarrierScheduleView: View {
    var body: some View {
        ScheduleListView<FarrierVisit>(
            kind: .farrier,
            descriptor: DashboardQueries.farrierScheduled,
            editRoute: HorseRoute.editFarrierVisit,
            providerName: { $0.farrierName },
            description: { $0.serviceDescription },
            navigationTitle: "Farrier Schedule",
            emptyIcon: "hammer",
            emptyTitle: "No Scheduled Farrier Visits",
            emptySubtitle: "Farrier visits with a next due date will appear here.",
            addRoute: .addFarrierVisit,
            addLabel: "Add Farrier Visit"
        )
    }
}
