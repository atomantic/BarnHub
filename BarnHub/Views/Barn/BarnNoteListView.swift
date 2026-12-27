import SwiftUI
import SwiftData

struct BarnNoteListView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(Router.self) private var router

    @State private var selectedCategory: BarnNoteCategory?
    @State private var toast = ToastState()
    @State private var pendingDeletion: [PersistentIdentifier] = []
    @State private var showDeleteConfirmation = false

    private func noteList(_ notes: [BarnNote]) -> some View {
        let days = BarnNoteDay.group(notes)  // once per render
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: .now)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today).map(calendar.startOfDay(for:)) ?? today
        return List {
            categoryFilter

            if days.isEmpty {
                EmptyStateView(
                    icon: "note.text",
                    title: "No Barn Notes",
                    subtitle: "Tap + to log a barn note."
                )
            } else {
                ForEach(days) { day in
                    Section(day.title(today: today, yesterday: yesterday)) {
                        ForEach(day.notes, id: \.persistentModelID) { note in
                            Button {
                                router.navigate(to: BarnRoute.barnNoteEdit(note.persistentModelID))
                            } label: {
                                noteRow(note)
                            }
                            .foregroundStyle(.primary)  // not .tint(.primary): a hierarchical tint can loop endlessly on Mac Catalyst
                            .contextMenu {
                                Button {
                                    router.navigate(to: BarnRoute.barnNoteEdit(note.persistentModelID))
                                } label: {
                                    Label("Edit", systemImage: "pencil")
                                }
                                Button(role: .destructive) {
                                    confirmDeletion([note.persistentModelID])
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                            }
                        }
                        .onDelete { offsets in
                            confirmDeletion(offsets.map { day.notes[$0].persistentModelID })
                        }
                    }
                }
            }
        }
    }

    var body: some View {
        QueryContent(DashboardQueries.barnNotes(category: selectedCategory)) { notes in
            noteList(notes)
        }
        .navigationTitle("Barn Notes")
        .inlineNavTitle()
        .prioritizedToolbarItem(.high, placement: .primaryAction) {
            Button {
                router.navigate(to: BarnRoute.barnNoteEdit(nil))
            } label: {
                Label("New Note", systemImage: "plus")
            }
            .modalBackground(isBlocked: showDeleteConfirmation)
        }
        .modalOverlay(isPresented: showDeleteConfirmation) {
            ConfirmationDialog(
                isPresented: $showDeleteConfirmation,
                title: pendingDeletion.count > 1 ? "Delete" : "Delete Note",
                message: pendingDeletion.count > 1
                    ? "Are you sure you want to delete these notes?"
                    : "Are you sure you want to delete this note?",
                confirmTitle: "Delete",
                confirmRole: .destructive,
                onConfirm: deleteRecords
            )
        }
        .toast(toast)
    }

    private var categoryFilter: some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    filterChip(label: appLocalized("All", comment: "Filter chip label"), isSelected: selectedCategory == nil) {
                        selectedCategory = nil
                    }
                    ForEach(BarnNoteCategory.allCases) { category in
                        filterChip(
                            label: category.displayName,
                            icon: category.icon,
                            isSelected: selectedCategory == category
                        ) {
                            selectedCategory = category
                        }
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }

    private func filterChip(label: String, icon: String? = nil, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let icon {
                    Image(systemName: icon)
                        .font(.caption2)
                }
                Text(label)
                    .font(.caption)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                Capsule().fill(isSelected ? Color.barnGreen : Color.barnCardBackground)
            )
            .foregroundStyle(isSelected ? .white : .primary)
        }
        .buttonStyle(.plain)
    }

    private func noteRow(_ note: BarnNote) -> some View {
        HStack(spacing: 10) {
            Image(systemName: note.category.icon)
                .font(.caption)
                .foregroundStyle(.barnGreen)
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 2) {
                Text(note.content)
                    .font(.subheadline)
                    .lineLimit(2)
                HStack(spacing: 8) {
                    Text(note.date, format: .dateTime.hour().minute())
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    if let horse = note.horse {
                        Label(horse.name, systemImage: "figure.equestrian.sports")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Text(note.category.displayName)
                        .font(.caption2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(.barnGreen.opacity(0.15)))
                        .foregroundStyle(.barnGreen)
                }
            }
        }
    }

    private func confirmDeletion(_ ids: [PersistentIdentifier]) {
        pendingDeletion = ids
        showDeleteConfirmation = true
    }

    private func deleteRecords() {
        let records: [BarnNote] = pendingDeletion.compactMap { modelContext.existingModel(for: $0) }
        pendingDeletion = []
        guard !records.isEmpty else { return }
        guard modelContext.deleteWithLogging(records) else {
            toast.show(appLocalized("Failed to delete data"), isError: true)
            return
        }
        toast.show(records.count > 1
            ? appLocalized("Notes deleted", comment: "Confirmation after deleting multiple notes")
            : appLocalized("Note deleted", comment: "Confirmation after deleting a note"))
    }
}
