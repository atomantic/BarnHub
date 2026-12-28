import SwiftUI
import SwiftData

struct ClientListView: View {
    @Query(sort: \Client.lastName) private var clients: [Client]
    @Environment(\.modelContext) private var modelContext
    @Environment(Router.self) private var router
    @Environment(StoreService.self) private var storeService

    @State private var searchText = ""
    @State private var showInactive = false
    /// Held by ID, not model: the client may be deleted on another device before
    /// the user answers, and reading a deleted model traps.
    @State private var clientPendingRemoval: PersistentIdentifier?
    @State private var toast = ToastState()

    private var filteredClients: [Client] {
        clients.filter { client in
            let matchesSearch = searchText.isEmpty
                || client.fullName.localizedCaseInsensitiveContains(searchText)
                || client.email.localizedCaseInsensitiveContains(searchText)
                || client.phone.localizedCaseInsensitiveContains(searchText)
            let matchesActive = showInactive || client.isActive
            return matchesSearch && matchesActive
        }
    }

    private var isPro: Bool { FeatureGate.canAccessClients(storeService.isPro) }

    var body: some View {
        @Bindable var router = router
        // Filtered once per render.
        let filteredClients = self.filteredClients
        let hasInactiveClients = clients.contains { !$0.isActive }
        return Group {
            if !isPro {
                ClientsUpgradeView()
            } else {
                // Search is only for Pro: the upgrade screen has nothing to search.
                proContent(filteredClients)
                    .searchable(text: $searchText, prompt: "Search clients")
            }
        }
        .onChange(of: filteredClients.map(\.persistentModelID), initial: true) { _, ids in
            keepSelection(in: ids)
        }
        .onChange(of: clients.map(\.persistentModelID)) { _, _ in
            updateSelectionForCurrentFilters()
        }
        .onChange(of: router.selectedClientID) { _, _ in
            updateSelectionForCurrentFilters()
        }
        .onChange(of: hasInactiveClients) { _, hasInactive in
            // The toggle hides with the last inactive client; don't leave it on unseen.
            if !hasInactive { showInactive = false }
        }
        .modalOverlay(isPresented: clientPendingRemoval != nil) {
            ClientRemovalDialog(
                isPresented: Binding(
                    get: { clientPendingRemoval != nil },
                    set: { if !$0 { clientPendingRemoval = nil } }
                ),
                onDeactivate: { removePendingClient(delete: false) },
                onDelete: { removePendingClient(delete: true) }
            )
        }
        .toast(toast)
        .navigationTitle("Clients")
        .inlineNavTitle()
        .prioritizedToolbarItem(.high, placement: .trailingBar, isPresent: isPro) {
            Button {
                router.navigate(to: ClientRoute.edit(nil))
            } label: {
                Label("Add Client", systemImage: "plus")
            }
            .help(Text("Add Client"))
            .modalBackground(isBlocked: clientPendingRemoval != nil)
        }
        .toolbar {
            // Only useful when there's an inactive client to show or hide.
            if isPro && hasInactiveClients {
                ToolbarItem(placement: .leadingBar) {
                    Toggle(isOn: showInactiveBinding) {
                        Label("Show Inactive", systemImage: showInactive ? "eye" : "eye.slash")
                    }
                    .toggleStyle(.button)
                    .help(Text("Show Inactive"))
                    .modalBackground(isBlocked: clientPendingRemoval != nil)
                }
            }
        }
    }

    @ViewBuilder
    private func proContent(_ filteredClients: [Client]) -> some View {
        @Bindable var router = router
        if clients.isEmpty {
            EmptyStateView(
                icon: "person.2",
                title: "No Clients",
                subtitle: "Tap + to add your first client."
            )
        } else if filteredClients.isEmpty, !searchText.isEmpty {
            ContentUnavailableView.search(text: searchText)
        } else if filteredClients.isEmpty {
            // Clients exist but every one is inactive and hidden.
            ContentUnavailableView {
                Label("No Active Clients", systemImage: "eye.slash")
            } description: {
                Text("All of your clients are marked inactive.")
            } actions: {
                Button("Show Inactive") { showInactiveBinding.wrappedValue = true }
                    .buttonStyle(.borderedProminent)
                    .tint(.barnGreenFill)
            }
        } else if router.showsSplit {
            ListDetailSplit {
                List(filteredClients, id: \.persistentModelID, selection: $router.selectedClientID) { client in
                    ClientRowView(client: client)
                        .contextMenu { rowActions(client) }
                }
            } detail: {
                // Only for an item in the list: a just-inserted item has a temporary
                // ID until it's saved, and resolving that afterwards traps.
                if let id = router.selectedClientID,
                   filteredClients.contains(where: { $0.persistentModelID == id }) {
                    ClientDetailView(clientID: id, isEmbedded: true) {
                        router.selectedClientID = nil
                    }
                    .id(id)
                }
            }
        } else {
            List(filteredClients, id: \.persistentModelID) { client in
                NavigationLink(value: ClientRoute.detail(client.persistentModelID)) {
                    ClientRowView(client: client)
                }
                .contextMenu { rowActions(client) }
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
                    ? appLocalized("Showing all clients", comment: "Toast after turning on Show Inactive on the Clients list")
                    : appLocalized("Showing only active clients", comment: "Toast after turning off Show Inactive on the Clients list"))
            }
        )
    }

    /// Right-click (Mac) or long-press actions on a client row.
    @ViewBuilder
    private func rowActions(_ client: Client) -> some View {
        Button {
            router.navigate(to: ClientRoute.edit(client.persistentModelID))
        } label: {
            Label("Edit Client", systemImage: "pencil")
        }
        Button(role: .destructive) {
            clientPendingRemoval = client.persistentModelID
        } label: {
            Label("Delete Client", systemImage: "trash")
        }
    }

    private func removePendingClient(delete: Bool) {
        let id = clientPendingRemoval
        clientPendingRemoval = nil
        guard let client: Client = modelContext.existingModel(for: id) else { return }
        if delete {
            BarnHubLogger.info("Deleting client")
            guard RecordRemoval.delete(client, in: modelContext) else {
                toast.show(appLocalized("Failed to delete data"), isError: true)
                return
            }
            toast.show(appLocalized("Client deleted", comment: "Toast after deleting a client"))
        } else {
            BarnHubLogger.info("Deactivating client")
            guard RecordRemoval.deactivate(client, in: modelContext) else {
                toast.show(appLocalized("Could not save changes. Please try again.", comment: "Save failure"), isError: true)
                return
            }
            toast.show(appLocalized("Client deactivated", comment: "Toast after deactivating a client"))
        }
    }

    /// Keeps the split's selection on a client that's still listed, so the detail
    /// pane is never blank while there are clients to show.
    private func keepSelection(in ids: [PersistentIdentifier]) {
        if let id = router.selectedClientID, ids.contains(id) { return }
        router.selectedClientID = ids.first
    }

    private func updateSelectionForCurrentFilters() {
        guard let id = router.selectedClientID,
              let client = clients.first(where: { $0.persistentModelID == id }),
              !filteredClients.contains(where: { $0.persistentModelID == id }) else { return }

        if client.isActive, !searchText.isEmpty {
            searchText = ""
        } else {
            keepSelection(in: filteredClients.map(\.persistentModelID))
        }
    }
}

/// Asks whether to deactivate a client (the default, keeps all history) or delete
/// them, instead of a bare "Delete" that would silently take their invoices with them.
struct ClientRemovalDialog: View {
    @Binding var isPresented: Bool
    let onDeactivate: () -> Void
    let onDelete: () -> Void

    var body: some View {
        ChoiceDialog(
            isPresented: $isPresented,
            title: "Deactivate or Delete Client?",
            message: "Deactivating hides this client from the list but keeps their invoices, transactions, lessons and documents, so Reports stay the same. Turn on Show Inactive to see them, and reactivate them any time with Edit.\n\nDeleting removes the client with their invoices and documents. Their transactions and lessons are kept without a client.",
            choices: [
                .init(title: "Deactivate Client", isDefault: true, action: onDeactivate),
                .init(title: "Delete Client and Invoices", role: .destructive, action: onDelete),
            ]
        )
    }
}
