import SwiftUI

struct DentistScheduleView: View {
    var body: some View {
        ScheduleListView<DentistVisit>(
            kind: .dentist,
            descriptor: DashboardQueries.dentistScheduled,
            editRoute: HorseRoute.editDentistVisit,
            providerName: { $0.dentistName },
            description: { $0.serviceDescription },
            navigationTitle: "Dentist Schedule",
            emptyIcon: "mouth",
            emptyTitle: "No Scheduled Dentist Visits",
            emptySubtitle: "Dentist visits with a next due date will appear here.",
            addRoute: .addDentistVisit,
            addLabel: "Add Dentist Visit"
        )
    }
}
