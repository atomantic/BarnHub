import SwiftUI
import SwiftData

struct HorseDetailView: View {
    let horseID: PersistentIdentifier
    /// True when shown as the detail pane beside the horse list.
    var isEmbedded = false
    /// Called after the horse is deleted, so an embedded pane can clear its selection.
    var onDelete: (() -> Void)? = nil
    @Environment(\.modelContext) private var modelContext
    @Environment(Router.self) private var router
    @Environment(\.dismiss) private var dismiss
    @Environment(StoreService.self) private var storeService

    @State private var showDeleteConfirmation = false
    @State private var toast = ToastState()
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif

    private var horse: Horse? {
        modelContext.existingModel(for: horseID)
    }

    private var sortedHorseClients: [Client] {
        (horse?.clients ?? []).sorted { $0.fullName < $1.fullName }
    }

    var body: some View {
        Group {
            if let horse {
                horseContent(horse)
            } else {
                EmptyStateView(
                    icon: "exclamationmark.triangle",
                    title: "Horse Not Found",
                    subtitle: "This horse may have been deleted."
                )
            }
        }
        .modalOverlay(isPresented: showDeleteConfirmation) {
            HorseRemovalDialog(
                isPresented: $showDeleteConfirmation,
                onMarkInactive: markHorseInactive,
                onDelete: deleteHorse
            )
        }
        .toast(toast)
    }

    // MARK: - Shared section builders

    /// A circular photo, or a larger rounded one for the two-column Mac window.
    @ViewBuilder
    private func photoSection(_ horse: Horse, large: Bool) -> some View {
        if let photoData = horse.photoData {
            let size: CGFloat = large ? 200 : 160
            Section {
                HStack {
                    Spacer()
                    CachedPhotoView(data: photoData, maxPixelSize: large ? 600 : 480) { image in
                        image
                            .resizable()
                            .scaledToFill()
                    } placeholder: {
                        Color.secondary.opacity(0.15)
                    }
                    .frame(width: size, height: size)
                    .clipShape(large ? AnyShape(RoundedRectangle(cornerRadius: 16)) : AnyShape(Circle()))
                    Spacer()
                }
                .listRowBackground(large ? nil : Color.clear)
            }
        }
    }

    private var sortedFeedEntries: [FeedPlanEntry] {
        (horse?.feedPlanEntries ?? []).sorted { $0.feedTime < $1.feedTime }
    }

    private func quickLinksSection() -> some View {
        Section {
            NavigationLink(value: HorseRoute.healthTimeline(horseID)) {
                Label("Health Timeline", systemImage: "heart.text.clipboard")
                    .foregroundStyle(.barnGreen)
            }
            NavigationLink(value: HorseRoute.weightChart(horseID)) {
                Label("Weight Trend", systemImage: "chart.line.uptrend.xyaxis")
                    .foregroundStyle(.barnGreen)
            }
            NavigationLink(value: HorseRoute.feedPlan(horseID)) {
                HStack {
                    Label("Feed Plan", systemImage: "fork.knife")
                        .foregroundStyle(.barnGreen)
                    Spacer()
                    let count = horse?.feedPlanEntries?.count ?? 0
                    if count > 0 {
                        Text("\(count)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func infoSection(_ horse: Horse) -> some View {
        Section("Info") {
            LabeledContent("Breed", value: horse.breed.isEmpty ? "--" : horse.breed)
            LabeledContent("Gender", value: horse.gender.displayName)
            LabeledContent("Date of Birth", value: horse.dateOfBirth.shortFormatted)
            LabeledContent("Color/Markings", value: horse.colorMarkings.isEmpty ? "--" : horse.colorMarkings)
            LabeledContent("Weight") {
                if horse.weight > 0 {
                    Text("\(Int(horse.weight)) lbs")
                } else {
                    Text(verbatim: "--")
                }
            }
            if horse.purchasePrice > 0 {
                LabeledContent("Purchase Price") {
                    CurrencyText(horse.purchasePrice)
                }
            }
            LabeledContent("Stall", value: horse.stallNumber.isEmpty ? "--" : horse.stallNumber)
            LabeledContent("Status") {
                Text(horse.isActive ? "Active" : "Inactive")
            }
        }
    }

    @ViewBuilder
    private func notesSection(_ horse: Horse) -> some View {
        if !horse.medicalNotes.isEmpty {
            Section("Medical Notes") {
                Text(horse.medicalNotes)
            }
        }
        let sortedFeedEntries = self.sortedFeedEntries  // sorted once per render
        if !sortedFeedEntries.isEmpty || !horse.feedingSchedule.isEmpty {
            Section("Feeding Schedule") {
                ForEach(sortedFeedEntries, id: \.persistentModelID) { entry in
                    HStack(spacing: 8) {
                        Image(systemName: entry.feedTime.icon)
                            .foregroundStyle(.secondary)
                            .frame(width: 20)
                        Text(entry.summary)
                            .font(.subheadline)
                        Spacer()
                        if !entry.assignedPerson.isEmpty {
                            Text(entry.assignedPerson)
                                .font(.caption)
                                .foregroundStyle(.barnGreen)
                        }
                    }
                }
                if !horse.feedingSchedule.isEmpty {
                    Text(horse.feedingSchedule)
                        .foregroundStyle(sortedFeedEntries.isEmpty ? .primary : .secondary)
                }
            }
        }
    }

    private func careRecordSection<Record: HorseCareRecord>(
        records: [Record],
        title: LocalizedStringKey,
        emptyText: LocalizedStringKey,
        addLabel: LocalizedStringKey,
        addRoute: HorseRoute,
        editRoute: @escaping (PersistentIdentifier) -> HorseRoute,
        providerName: KeyPath<Record, String>,
        description: KeyPath<Record, String>,
        cost: KeyPath<Record, Double>
    ) -> some View {
        let sortedRecords = records.sorted { $0.date > $1.date }  // sorted once per render
        return Section {
            if sortedRecords.isEmpty {
                Text(emptyText)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(sortedRecords, id: \.persistentModelID) { record in
                    Button {
                        router.navigate(to: editRoute(record.persistentModelID))
                    } label: {
                        careRecordRow(
                            date: record.date,
                            cost: record[keyPath: cost],
                            providerName: record[keyPath: providerName],
                            description: record[keyPath: description],
                            nextDueDate: record.nextDueDate
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        } header: {
            HStack {
                Text(title)
                Spacer()
                Button {
                    router.navigate(to: addRoute)
                } label: {
                    Image(systemName: "plus.circle")
                }
                .accessibilityLabel(addLabel)
            }
        }
    }

    private func careRecordRow(
        date: Date,
        cost: Double,
        providerName: String,
        description: String,
        nextDueDate: Date?
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(date.shortFormatted)
                    .font(.subheadline)
                    .fontWeight(.medium)
                Spacer()
                CurrencyText(cost)
                    .font(.subheadline)
            }
            Text(providerName)
                .font(.caption)
                .foregroundStyle(.secondary)
            if !description.isEmpty {
                Text(description)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let nextDueDate {
                Text("Next due: \(nextDueDate.shortFormatted)")
                    .font(.caption2)
                    .foregroundStyle(nextDueDate.isOverdue ? Color.barnExpenseRed : Color.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func documentsSection() -> some View {
        if FeatureGate.canStoreDocuments(storeService.isPro) {
            Section("Documents") {
                NavigationLink(value: HorseRoute.documents(horseID)) {
                    HStack {
                        Label("Documents", systemImage: "folder.fill")
                        Spacer()
                        let count = horse?.documents?.count ?? 0
                        if count > 0 {
                            Text("\(count)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .accessibilityIdentifier("horse_documents_row")  // ScreenWalkTests
            }
        }
    }

    @ViewBuilder
    private func clientsSection() -> some View {
        if FeatureGate.canAccessClients(storeService.isPro) {
            let sortedHorseClients = self.sortedHorseClients  // sorted once per render
            Section("Clients") {
                if sortedHorseClients.isEmpty {
                    Text("No assigned clients")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(sortedHorseClients, id: \.persistentModelID) { client in
                        NavigationLink(value: ClientRoute.detail(client.persistentModelID)) {
                            Text(client.fullName)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Layout

    /// The profile: the left column when there are two.
    @ViewBuilder
    private func leadingSections(_ horse: Horse, largePhoto: Bool = false) -> some View {
        photoSection(horse, large: largePhoto)
        quickLinksSection()
        infoSection(horse)
    }

    /// Records and clients: the right column when there are two.
    @ViewBuilder
    private func trailingSections(_ horse: Horse) -> some View {
        // Notes and feeding go here so the two columns are similar lengths.
        notesSection(horse)
        careRecordSection(
            records: horse.vetRecords ?? [],
            title: "Vet Records",
            emptyText: "No vet records",
            addLabel: "Add Vet Record",
            addRoute: .addVetRecord(horseID),
            editRoute: HorseRoute.editVetRecord,
            providerName: \.vetName,
            description: \.descriptionText,
            cost: \.cost
        )
        careRecordSection(
            records: horse.farrierVisits ?? [],
            title: "Farrier Visits",
            emptyText: "No farrier visits",
            addLabel: "Add Farrier Visit",
            addRoute: .addFarrierVisit(horseID),
            editRoute: HorseRoute.editFarrierVisit,
            providerName: \.farrierName,
            description: \.serviceDescription,
            cost: \.cost
        )
        careRecordSection(
            records: horse.dentistVisits ?? [],
            title: "Dentist Visits",
            emptyText: "No dentist visits",
            addLabel: "Add Dentist Visit",
            addRoute: .addDentistVisit(horseID),
            editRoute: HorseRoute.editDentistVisit,
            providerName: \.dentistName,
            description: \.serviceDescription,
            cost: \.cost
        )
        documentsSection()
        clientsSection()
    }

    @ViewBuilder
    private func horseContent(_ horse: Horse) -> some View {
        #if os(macOS)
        if isEmbedded {
            macOSPaneLayout(horse)
        } else {
            macOSLayout(horse)
        }
        #else
        iOSLayout(horse)
        #endif
    }

    #if os(iOS)
    private func iOSLayout(_ horse: Horse) -> some View {
        Group {
            // The embedded pane beside the list is too narrow for two columns.
            if sizeClass == .regular && !isEmbedded {
                // Same split as macOS: profile on the left, records on the right.
                WideColumns {
                    leadingSections(horse)
                } trailing: {
                    trailingSections(horse)
                }
            } else {
                List {
                    if isEmbedded { paneHeader(horse) }
                    leadingSections(horse)
                    trailingSections(horse)
                }
            }
        }
        .detailNavigationTitle(horse.name, isEmbedded: isEmbedded)
        .toolbar { if !isEmbedded { horseToolbar } }
    }
    #endif

    #if os(macOS)
    /// One column for the detail pane beside the horse list, which is too narrow
    /// for the two-column window layout.
    private func macOSPaneLayout(_ horse: Horse) -> some View {
        Form {
            paneHeader(horse)
            leadingSections(horse)
            trailingSections(horse)
        }
        .formStyle(.grouped)
    }

    private func macOSLayout(_ horse: Horse) -> some View {
        ScrollView {
            HStack(alignment: .top, spacing: 24) {
                Form { leadingSections(horse, largePhoto: true) }
                    .formStyle(.grouped)
                    .frame(maxWidth: .infinity)

                Form { trailingSections(horse) }
                    .formStyle(.grouped)
                    .frame(maxWidth: .infinity)
            }
            .padding()
        }
        .detailNavigationTitle(horse.name, isEmbedded: isEmbedded)
        .toolbar { horseToolbar }
    }
    #endif

    private func paneHeader(_ horse: Horse) -> some View {
        DetailPaneHeader(
            title: horse.name,
            subtitle: [horse.breed, horse.gender.displayName].filter { !$0.isEmpty }.joined(separator: " · "),
            onEdit: { router.navigate(to: HorseRoute.edit(horseID)) },
            onDelete: { showDeleteConfirmation = true }
        )
    }

    @ToolbarContentBuilder
    private var horseToolbar: some ToolbarContent {
        // Standalone items (instead of a custom "…" menu) so iPhone Duo can lay
        // them out vertically and fold them into the system overflow menu.
        ToolbarItemGroup(placement: .trailingBar) {
            Button {
                router.navigate(to: HorseRoute.edit(horseID))
            } label: {
                Label("Edit", systemImage: "pencil")
            }
            .help(Text("Edit"))
            .modalBackground(isBlocked: showDeleteConfirmation)
            Button(role: .destructive) {
                showDeleteConfirmation = true
            } label: {
                Label("Delete", systemImage: "trash")
            }
            .help(Text("Delete"))
            .modalBackground(isBlocked: showDeleteConfirmation)
        }
    }

    private func markHorseInactive() {
        guard let horse else { return }
        BarnHubLogger.info("Marking horse inactive")
        guard RecordRemoval.markInactive(horse, in: modelContext) else {
            toast.show(appLocalized("Could not save changes. Please try again.", comment: "Save failure"), isError: true)
            return
        }
        toast.show(appLocalized("Horse marked inactive", comment: "Toast after marking a horse inactive"))
    }

    private func deleteHorse() {
        guard let horse else { return }
        BarnHubLogger.info("Deleting horse")
        guard RecordRemoval.delete(horse, in: modelContext) else {
            toast.show(appLocalized("Failed to delete data"), isError: true)
            return
        }
        if let onDelete {
            onDelete()
        } else {
            dismiss()
        }
    }
}
