import SwiftUI
import SwiftData

struct HorseListView: View {
    @Query(sort: \Horse.name) private var horses: [Horse]
    @Environment(\.modelContext) private var modelContext
    @Environment(Router.self) private var router

    @State private var searchText = ""
    @State private var showInactive = false
    /// Held by ID, not model: the horse may be deleted on another device before
    /// the user answers, and reading a deleted model traps.
    @State private var horsePendingRemoval: PersistentIdentifier?
    @State private var toast = ToastState()

    private var filteredHorses: [Horse] {
        horses.filter { horse in
            let matchesSearch = searchText.isEmpty
                || horse.name.localizedCaseInsensitiveContains(searchText)
                || horse.breed.localizedCaseInsensitiveContains(searchText)
            let matchesActive = showInactive || horse.isActive
            return matchesSearch && matchesActive
        }
    }

    var body: some View {
        @Bindable var router = router
        // Filtered once per render.
        let filteredHorses = self.filteredHorses
        let hasInactiveHorses = horses.contains { !$0.isActive }
        return Group {
            if horses.isEmpty {
                EmptyStateView(
                    icon: "horse",
                    title: "No Horses",
                    subtitle: "Tap + to add your first horse."
                )
            } else if filteredHorses.isEmpty, !searchText.isEmpty {
                ContentUnavailableView.search(text: searchText)
            } else if filteredHorses.isEmpty {
                // Horses exist but every one is inactive and hidden.
                ContentUnavailableView {
                    Label("No Active Horses", systemImage: "eye.slash")
                } description: {
                    Text("All of your horses are marked inactive.")
                } actions: {
                    Button("Show Inactive") { showInactiveBinding.wrappedValue = true }
                        .buttonStyle(.borderedProminent)
                        .tint(.barnGreenFill)
                }
            } else if router.showsSplit {
                ListDetailSplit {
                    List(filteredHorses, id: \.persistentModelID, selection: $router.selectedHorseID) { horse in
                        HorseRowView(horse: horse)
                            .contextMenu { rowActions(horse) }
                    }
                } detail: {
                    // Only for an item in the list: a just-inserted item has a temporary
                    // ID until it's saved, and resolving that afterwards traps.
                    if let id = router.selectedHorseID,
                       filteredHorses.contains(where: { $0.persistentModelID == id }) {
                        HorseDetailView(horseID: id, isEmbedded: true) {
                            router.selectedHorseID = nil
                        }
                        .id(id)
                    }
                }
            } else {
                List(filteredHorses, id: \.persistentModelID) { horse in
                    NavigationLink(value: HorseRoute.detail(horse.persistentModelID)) {
                        HorseRowView(horse: horse)
                    }
                    .contextMenu { rowActions(horse) }
                }
            }
        }
        .onChange(of: filteredHorses.map(\.persistentModelID), initial: true) { _, ids in
            keepSelection(in: ids)
        }
        .onChange(of: horses.map(\.persistentModelID)) { _, _ in
            updateSelectionForCurrentFilters()
        }
        .onChange(of: router.selectedHorseID) { _, _ in
            updateSelectionForCurrentFilters()
        }
        .onChange(of: hasInactiveHorses) { _, hasInactive in
            // The toggle hides with the last inactive horse; don't leave it on unseen.
            if !hasInactive { showInactive = false }
        }
        .modalOverlay(isPresented: horsePendingRemoval != nil) {
            HorseRemovalDialog(
                isPresented: Binding(
                    get: { horsePendingRemoval != nil },
                    set: { if !$0 { horsePendingRemoval = nil } }
                ),
                onMarkInactive: { removePendingHorse(delete: false) },
                onDelete: { removePendingHorse(delete: true) }
            )
        }
        .toast(toast)
        .navigationTitle("Horses")
        .inlineNavTitle()
        .searchable(text: $searchText, prompt: "Search horses")
        .prioritizedToolbarItem(.high, placement: .trailingBar) {
            Button {
                router.navigate(to: HorseRoute.edit(nil))
            } label: {
                Label("Add Horse", systemImage: "plus")
            }
            .help(Text("Add Horse"))
            .modalBackground(isBlocked: horsePendingRemoval != nil)
        }
        .toolbar {
            // Only useful when there's an inactive horse to show or hide.
            if hasInactiveHorses {
                ToolbarItem(placement: .leadingBar) {
                    Toggle(isOn: showInactiveBinding) {
                        Label("Show Inactive", systemImage: showInactive ? "eye" : "eye.slash")
                    }
                    .toggleStyle(.button)
                    .help(Text("Show Inactive"))
                    .modalBackground(isBlocked: horsePendingRemoval != nil)
                }
            }
        }
    }

    /// Toggles the filter and says what the list now shows, since the eye icon
    /// alone doesn't explain it.
    private var showInactiveBinding: Binding<Bool> {
        Binding(
            get: { showInactive },
            set: { newValue in
                showInactive = newValue
                toast.show(newValue
                    ? appLocalized("Showing all horses", comment: "Toast after turning on Show Inactive on the Horses list")
                    : appLocalized("Showing only active horses", comment: "Toast after turning off Show Inactive on the Horses list"))
            }
        )
    }

    /// Right-click (Mac) or long-press actions on a horse row.
    @ViewBuilder
    private func rowActions(_ horse: Horse) -> some View {
        Button {
            router.navigate(to: HorseRoute.edit(horse.persistentModelID))
        } label: {
            Label("Edit Horse", systemImage: "pencil")
        }
        Button(role: .destructive) {
            horsePendingRemoval = horse.persistentModelID
        } label: {
            Label("Delete Horse", systemImage: "trash")
        }
    }

    private func removePendingHorse(delete: Bool) {
        let id = horsePendingRemoval
        horsePendingRemoval = nil
        guard let horse: Horse = modelContext.existingModel(for: id) else { return }
        if delete {
            BarnHubLogger.info("Deleting horse")
            guard RecordRemoval.delete(horse, in: modelContext) else {
                toast.show(appLocalized("Failed to delete data"), isError: true)
                return
            }
            toast.show(appLocalized("Horse deleted", comment: "Toast after deleting a horse"))
        } else {
            BarnHubLogger.info("Marking horse inactive")
            guard RecordRemoval.markInactive(horse, in: modelContext) else {
                toast.show(appLocalized("Could not save changes. Please try again.", comment: "Save failure"), isError: true)
                return
            }
            toast.show(appLocalized("Horse marked inactive", comment: "Toast after marking a horse inactive"))
        }
    }

    /// Keeps the split's selection on a horse that's still listed, so the detail
    /// pane is never blank while there are horses to show.
    private func keepSelection(in ids: [PersistentIdentifier]) {
        if let id = router.selectedHorseID, ids.contains(id) { return }
        router.selectedHorseID = ids.first
    }

    private func updateSelectionForCurrentFilters() {
        guard let id = router.selectedHorseID,
              let horse = horses.first(where: { $0.persistentModelID == id }),
              !filteredHorses.contains(where: { $0.persistentModelID == id }) else { return }

        if horse.isActive, !searchText.isEmpty {
            searchText = ""
        } else {
            keepSelection(in: filteredHorses.map(\.persistentModelID))
        }
    }
}

/// Asks whether to mark a horse inactive (the default, keeps every record) or
/// delete it, and says exactly what a delete removes.
struct HorseRemovalDialog: View {
    @Binding var isPresented: Bool
    let onMarkInactive: () -> Void
    let onDelete: () -> Void

    var body: some View {
        ChoiceDialog(
            isPresented: $isPresented,
            title: "Mark Inactive or Delete Horse?",
            message: "Marking inactive hides this horse from the list but keeps all of its records. Turn on Show Inactive to see it, and reactivate it any time with Edit.\n\nDeleting removes the horse with its vet, farrier and dentist records, reminders, weights, barn notes, documents and feed plan. Its lessons are kept without a horse.",
            choices: [
                .init(title: "Mark Inactive", isDefault: true, action: onMarkInactive),
                .init(title: "Delete Horse and Records", role: .destructive, action: onDelete),
            ]
        )
    }
}
