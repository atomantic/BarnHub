import SwiftUI

struct VetScheduleView: View {
    var body: some View {
        ScheduleListView<VetRecord>(
            kind: .vet,
            descriptor: DashboardQueries.vetScheduled,
            editRoute: HorseRoute.editVetRecord,
            providerName: { $0.vetName },
            description: { $0.descriptionText },
            navigationTitle: "Vet Schedule",
            emptyIcon: "cross.case",
            emptyTitle: "No Scheduled Vet Visits",
            emptySubtitle: "Vet appointments with a next due date will appear here.",
            addRoute: .addVetRecord,
            addLabel: "Add Vet Record"
        )
    }
}
