import SwiftUI
import SwiftData

struct ClientHorsesView: View {
    let clientID: PersistentIdentifier
    @Query(sort: \Horse.name) private var allHorses: [Horse]
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    @State private var toast = ToastState()

    private var client: Client? {
        modelContext.existingModel(for: clientID)
    }

    var body: some View {
        Group {
            if let client {
                // A set, so each row's check is O(1) instead of a scan of the client's horses.
                let assignedIDs = Set((client.horses ?? []).map(\.persistentModelID))
                // Inactive horses show only if already assigned, so they can be removed
                // but not assigned by accident.
                let horses = allHorses.filter { $0.isActive || assignedIDs.contains($0.persistentModelID) }
                List(horses, id: \.persistentModelID) { horse in
                    let isAssigned = assignedIDs.contains(horse.persistentModelID)
                    Button {
                        toggleHorse(horse, for: client, currentlyAssigned: isAssigned)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(horse.name)
                                    .font(.headline)
                                    .foregroundStyle(.primary)
                                if !horse.breed.isEmpty {
                                    Text(horse.breed)
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            if !horse.isActive {
                                Text("Inactive")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            if isAssigned {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(.green)
                                    .imageScale(.large)
                            } else {
                                Image(systemName: "circle")
                                    .foregroundStyle(.secondary)
                                    .imageScale(.large)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                }
                .overlay {
                    if allHorses.isEmpty {
                        EmptyStateView(
                            icon: "horse",
                            title: "No Horses",
                            subtitle: "Add a horse in the Horses tab first."
                        )
                    } else if horses.isEmpty {
                        EmptyStateView(
                            icon: "eye.slash",
                            title: "No Active Horses",
                            subtitle: "All of your horses are marked inactive."
                        )
                    }
                }
            } else {
                EmptyStateView(
                    icon: "exclamationmark.triangle",
                    title: "Client Not Found",
                    subtitle: "This client may have been deleted."
                )
            }
        }
        .navigationTitle("Manage Horses")
        .inlineNavTitle()
        .toast(toast)
    }

    private func toggleHorse(_ horse: Horse, for client: Client, currentlyAssigned: Bool) {
        let horseID = horse.persistentModelID
        guard modelContext.prepareForEdit(reportingTo: toast) else { return }
        // Either record may have been deleted on another device.
        guard let liveClient: Client = modelContext.existingModel(for: client.persistentModelID),
              let liveHorse: Horse = modelContext.existingModel(for: horseID) else { return }
        let name = liveHorse.name
        if currentlyAssigned {
            liveClient.horses?.removeAll { $0.persistentModelID == horseID }
        } else {
            if liveClient.horses == nil {
                liveClient.horses = []
            }
            liveClient.horses?.append(liveHorse)
        }
        guard modelContext.saveEdit(reportingTo: toast) else { return }
        let count = liveClient.horses?.count ?? 0
        if currentlyAssigned {
            toast.show(appLocalized("\(name) removed", comment: "Horse unassigned notification"))
            BarnHubLogger.info("Unassigned horse from client horses=\(count)")
        } else {
            toast.show(appLocalized("\(name) assigned", comment: "Horse assigned notification"))
            BarnHubLogger.info("Assigned horse to client horses=\(count)")
        }
    }
}
