import SwiftUI
import SwiftData

struct HorseFeedPlanView: View {
    let horseID: PersistentIdentifier
    @Environment(\.modelContext) private var modelContext
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif

    @State private var sheetState: SheetState?
    @State private var showDeleteConfirmation = false
    @State private var entryToDelete: PendingDeletion?
    @State private var toast = ToastState()

    private enum SheetState: Identifiable {
        case edit(PersistentIdentifier)
        case add(FeedTime)

        var id: String {
            switch self {
            case .edit(let pid): return "edit-\(pid.hashValue)"
            case .add(let time): return "add-\(time.rawValue)"
            }
        }
    }

    private var horse: Horse? {
        modelContext.existingModel(for: horseID)
    }

    private var entriesDescriptor: FetchDescriptor<FeedPlanEntry> {
        let horseID = self.horseID
        return FetchDescriptor<FeedPlanEntry>(
            predicate: #Predicate { $0.horse?.persistentModelID == horseID }
        )
    }

    private func sortedEntries(_ entries: [FeedPlanEntry]) -> [FeedPlanEntry] {
        entries.sorted {
            if $0.feedTime != $1.feedTime { return $0.feedTime < $1.feedTime }
            return ($0.product?.name ?? "") < ($1.product?.name ?? "")
        }
    }

    private var legacyNotes: String {
        horse?.feedingSchedule ?? ""
    }

    private var useWideLayout: Bool {
        #if os(macOS)
        return true
        #else
        return sizeClass == .regular
        #endif
    }

    var body: some View {
        let horse = horse
        Group {
            if horse == nil {
                EmptyStateView(
                    icon: "exclamationmark.triangle",
                    title: "Horse Not Found",
                    subtitle: "This horse may have been deleted."
                )
            } else {
                QueryContent(entriesDescriptor) { queriedEntries in
                    let entriesByTime = Dictionary(grouping: sortedEntries(queriedEntries), by: \.feedTime)
                    if useWideLayout {
                        wideLayout(entriesByTime)
                    } else {
                        compactLayout(entriesByTime)
                    }
                }
            }
        }
        .navigationTitle("Feed Plan")
        .inlineNavTitle()
        .toolbar {
            if horse != nil {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        sheetState = .add(.morning)
                    } label: {
                        Label("Add", systemImage: "plus")
                    }
                    .modalBackground(isBlocked: showDeleteConfirmation)
                }
            }
        }
        .sheet(item: $sheetState) { state in
            NavigationStack {
                switch state {
                case .edit(let pid):
                    FeedPlanEntryEditView(horseID: horseID, entryID: pid)
                case .add(let time):
                    FeedPlanEntryEditView(horseID: horseID, entryID: nil, initialTime: time)
                }
            }
            .environment(\.closeFormSheet, { sheetState = nil })  // Save closes the sheet
            #if os(macOS)
            .frame(minWidth: 480, idealWidth: 560, minHeight: 560, idealHeight: 640)
            #endif
        }
        .modalOverlay(isPresented: showDeleteConfirmation) {
            ConfirmationDialog(
                isPresented: $showDeleteConfirmation,
                title: "Remove Feed Item",
                message: "Remove \"\(entryToDelete?.name ?? "this item")\" from the feed plan?",
                confirmTitle: "Remove",
                confirmRole: .destructive
            ) {
                guard let pending = entryToDelete,
                      let entry: FeedPlanEntry = modelContext.existingModel(for: pending.id) else {
                    entryToDelete = nil
                    return
                }
                if modelContext.deleteWithLogging(entry) {
                    toast.show(appLocalized("Feed item removed"))
                } else {
                    toast.show(appLocalized("Failed to delete data"), isError: true)
                }
                entryToDelete = nil
            }
        }
        .toast(toast)
    }

    // MARK: - Compact (iPhone) Layout

    private func compactLayout(_ entriesByTime: [FeedTime: [FeedPlanEntry]]) -> some View {
        Group {
            if entriesByTime.isEmpty && legacyNotes.isEmpty {
                emptyState
            } else {
                List {
                    ForEach(FeedTime.allCases) { time in
                        timeSection(time, entries: entriesByTime[time] ?? [])
                    }

                    if !legacyNotes.isEmpty {
                        Section("Notes") {
                            Text(legacyNotes)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    private func timeSection(_ time: FeedTime, entries timeEntries: [FeedPlanEntry]) -> some View {
        Section {
            ForEach(timeEntries, id: \.persistentModelID) { entry in
                Button {
                    sheetState = .edit(entry.persistentModelID)
                } label: {
                    feedEntryRow(entry)
                }
                .buttonStyle(.plain)
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    Button("Delete", role: .destructive) {
                        entryToDelete = PendingDeletion(id: entry.persistentModelID, name: entry.summary)
                        showDeleteConfirmation = true
                    }
                }
            }

            Button {
                sheetState = .add(time)
            } label: {
                Label("Add Feed Item", systemImage: "plus.circle.fill")
                    .foregroundStyle(.barnGreen)
                    .font(.subheadline)
            }
        } header: {
            Label(time.displayName, systemImage: time.icon)
        }
    }

    // MARK: - Wide (iPad/macOS) Layout

    private func wideLayout(_ entriesByTime: [FeedTime: [FeedPlanEntry]]) -> some View {
        Group {
            if entriesByTime.isEmpty && legacyNotes.isEmpty {
                emptyState
            } else {
                ScrollView {
                    HStack(alignment: .top, spacing: 16) {
                        ForEach(FeedTime.allCases) { time in
                            timeColumn(time, entries: entriesByTime[time] ?? [])
                        }
                    }
                    .padding()

                    if !legacyNotes.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Notes")
                                .font(.headline)
                            Text(legacyNotes)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                        .background(RoundedRectangle(cornerRadius: 12).fill(Color.gray.opacity(0.08)))
                        .padding(.horizontal)
                    }
                }
            }
        }
    }

    private func timeColumn(_ time: FeedTime, entries timeEntries: [FeedPlanEntry]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(time.displayName, systemImage: time.icon)
                    .font(.headline)
                    .foregroundStyle(.barnGreen)
                Spacer()
            }

            VStack(spacing: 8) {
                ForEach(timeEntries, id: \.persistentModelID) { entry in
                    Button {
                        sheetState = .edit(entry.persistentModelID)
                    } label: {
                        feedEntryCard(entry)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("Edit") {
                            sheetState = .edit(entry.persistentModelID)
                        }
                        Button("Delete", role: .destructive) {
                            entryToDelete = PendingDeletion(id: entry.persistentModelID, name: entry.summary)
                            showDeleteConfirmation = true
                        }
                    }
                }

                Button {
                    sheetState = .add(time)
                } label: {
                    HStack {
                        Image(systemName: "plus.circle.fill")
                        Text("Add Feed Item")
                            .font(.subheadline)
                        Spacer()
                    }
                    .foregroundStyle(.barnGreen)
                    .padding(.vertical, 10)
                    .padding(.horizontal, 12)
                    .background(RoundedRectangle(cornerRadius: 10).stroke(Color.barnGreen.opacity(0.4), style: StrokeStyle(lineWidth: 1, dash: [4])))
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .padding()
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.gray.opacity(0.08)))
    }

    private func feedEntryCard(_ entry: FeedPlanEntry) -> some View {
        feedEntryContent(entry, avatarSize: 44, titleFont: .subheadline.weight(.medium))
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.gray.opacity(0.08)))
    }

    private func feedEntryRow(_ entry: FeedPlanEntry) -> some View {
        feedEntryContent(entry, avatarSize: 40, titleFont: .headline)
    }

    /// Shared product thumbnail, name, brand, assignee and note marker for both layouts.
    private func feedEntryContent(_ entry: FeedPlanEntry, avatarSize: CGFloat, titleFont: Font) -> some View {
        HStack(spacing: 12) {
            productImage(entry)
                .frame(width: avatarSize, height: avatarSize)

            VStack(alignment: .leading, spacing: 2) {
                Text(entry.summary)
                    .font(titleFont)
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                if let brand = entry.product?.brand, !brand.isEmpty {
                    Text(brand)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if !entry.assignedPerson.isEmpty {
                    Text(entry.assignedPerson)
                        .font(.caption)
                        .foregroundStyle(.barnGreen)
                }
            }

            Spacer(minLength: 0)

            if !entry.notes.isEmpty {
                Image(systemName: "note.text")
                    .foregroundStyle(.secondary)
                    .font(.caption)
            }
        }
    }

    @ViewBuilder
    private func productImage(_ entry: FeedPlanEntry) -> some View {
        if let product = entry.product {
            ThumbnailPhotoView(owner: product) { image in
                image
                    .resizable()
                    .scaledToFill()
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            } placeholder: {
                leafPlaceholder
            }
        } else {
            leafPlaceholder
        }
    }

    private var leafPlaceholder: some View {
        Image(systemName: "leaf.fill")
            .foregroundStyle(.barnGreen)
            .font(.title3)
    }

    private var emptyState: some View {
        VStack(spacing: 16) {
            EmptyStateView(
                icon: "fork.knife",
                title: "No Feed Plan",
                subtitle: "Tap + to add feed items to this horse's daily plan."
            )
            HStack(spacing: 12) {
                ForEach(FeedTime.allCases) { time in
                    Button {
                        sheetState = .add(time)
                    } label: {
                        Label(time.displayName, systemImage: time.icon)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(RoundedRectangle(cornerRadius: 10).fill(Color.barnGreen.opacity(0.15)))
                            .foregroundStyle(.barnGreen)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding()
    }
}
