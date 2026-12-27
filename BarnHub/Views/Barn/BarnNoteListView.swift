import SwiftUI
import SwiftData

struct BarnNoteListView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(Router.self) private var router

    @State private var selectedCategory: BarnNoteCategory?
    @State private var toast = ToastState()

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
                        }
                        .onDelete { offsets in
                            deleteNotes(from: day.notes, at: offsets)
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

    private func deleteNotes(from groupNotes: [BarnNote], at offsets: IndexSet) {
        guard modelContext.deleteWithLogging(offsets.map { groupNotes[$0] }) else {
            toast.show(appLocalized("Failed to delete data"), isError: true)
            return
        }
        toast.show(appLocalized("Note deleted"))
    }
}
