import SwiftUI
import SwiftData

struct ReminderListView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(Router.self) private var router

    @State private var showCompleted = false
    @State private var showDeleteConfirmation = false
    @State private var reminderToDelete: PersistentIdentifier?
    @State private var toast = ToastState()

    private func categorize(_ reminders: [Reminder]) -> (overdue: [Reminder], upcoming: [Reminder], completed: [Reminder]) {
        var overdue: [Reminder] = []
        var upcoming: [Reminder] = []
        var completed: [Reminder] = []
        for reminder in reminders {
            if reminder.isCompleted {
                completed.append(reminder)
            } else if reminder.dueDate.isOverdue {
                overdue.append(reminder)
            } else {
                upcoming.append(reminder)
            }
        }
        return (overdue, upcoming, completed)
    }

    private func reminderList(_ reminders: [Reminder]) -> some View {
        let categorized = categorize(reminders)
        return List {
            if !categorized.overdue.isEmpty {
                Section("Overdue") {
                    ForEach(categorized.overdue) { reminder in
                        reminderRow(reminder, isOverdue: true)
                    }
                }
            }

            Section("Upcoming") {
                if categorized.upcoming.isEmpty && categorized.overdue.isEmpty {
                    EmptyStateView(
                        icon: "bell.slash",
                        title: "No Reminders",
                        subtitle: "Tap + to create a reminder."
                    )
                } else {
                    ForEach(categorized.upcoming) { reminder in
                        reminderRow(reminder, isOverdue: false)
                    }
                }
            }

            if showCompleted && !categorized.completed.isEmpty {
                Section("Completed") {
                    ForEach(categorized.completed) { reminder in
                        reminderRow(reminder, isOverdue: false)
                    }
                }
            }
        }
    }

    var body: some View {
        QueryContent(DashboardQueries.reminderList(includeCompleted: showCompleted)) { reminders in
            reminderList(reminders)
        }
        .navigationTitle("Reminders")
        .inlineNavTitle()
        .prioritizedToolbarItem(.high, placement: .primaryAction) {
            Button {
                router.navigate(to: BarnRoute.reminderEdit(nil))
            } label: {
                Label("New Reminder", systemImage: "plus")
            }
            .modalBackground(isBlocked: showDeleteConfirmation)
        }
        .toolbar {
            ToolbarItem(placement: .secondaryAction) {
                Toggle("Show Completed", isOn: $showCompleted)
                    .modalBackground(isBlocked: showDeleteConfirmation)
            }
        }
        .modalOverlay(isPresented: showDeleteConfirmation) {
            ConfirmationDialog(
                isPresented: $showDeleteConfirmation,
                title: "Delete Reminder",
                message: "Are you sure you want to delete this reminder?",
                confirmTitle: "Delete",
                confirmRole: .destructive,
                onConfirm: deleteReminder
            )
        }
        .toast(toast)
    }

    private func reminderRow(_ reminder: Reminder, isOverdue: Bool) -> some View {
        HStack(spacing: 12) {
            Button {
                toggleCompletion(reminder)
            } label: {
                Image(systemName: reminder.isCompleted ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(reminder.isCompleted ? .green : (isOverdue ? .red : .secondary))
                    .font(.title3)
            }
            .buttonStyle(.plain)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
            .accessibilityLabel(reminder.isCompleted ? "Mark incomplete" : "Mark complete")

            Button {
                router.navigate(to: BarnRoute.reminderEdit(reminder.persistentModelID))
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(reminder.title)
                        .font(.headline)
                        .strikethrough(reminder.isCompleted)
                    HStack(spacing: 8) {
                        Text(reminder.dueDate.shortFormatted)
                            .font(.caption)
                            .foregroundStyle(isOverdue ? .red : .secondary)
                        if let horse = reminder.horse {
                            Text(horse.name)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if reminder.frequency != .once {
                            Text(reminder.frequency.displayName)
                                .font(.caption2)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color.barnGreen.opacity(0.15)))
                                .foregroundStyle(Color.barnGreen)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            // Plain, like the completion button beside it: two default-style buttons
            // in one List row would both fire on a tap anywhere in the row.
            .buttonStyle(.plain)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                confirmDeletion(of: reminder)
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
        .contextMenu {
            Button {
                router.navigate(to: BarnRoute.reminderEdit(reminder.persistentModelID))
            } label: {
                Label("Edit Reminder", systemImage: "pencil")
            }
            Button(role: .destructive) {
                confirmDeletion(of: reminder)
            } label: {
                Label("Delete Reminder", systemImage: "trash")
            }
        }
    }

    private func confirmDeletion(of reminder: Reminder) {
        reminderToDelete = reminder.persistentModelID
        showDeleteConfirmation = true
    }

    private func deleteReminder() {
        defer { reminderToDelete = nil }
        guard modelContext.prepareForEdit(reportingTo: toast),
              let reminder: Reminder = modelContext.existingModel(for: reminderToDelete) else { return }
        modelContext.delete(reminder)
        guard modelContext.saveEdit(reportingTo: toast) else { return }
        toast.show(appLocalized("Reminder deleted", comment: "Toast after deleting a reminder"))
    }

    private func toggleCompletion(_ reminder: Reminder) {
        guard modelContext.prepareForEdit(reportingTo: toast) else { return }
        do {
            try ReminderService.setCompleted(reminder, !reminder.isCompleted, in: modelContext)
        } catch {
            modelContext.rollback()
            BarnHubLogger.error("Reminder save failed: \(BarnHubLogger.errorSummary(error))")
            toast.show(appLocalized("Could not save reminder", comment: "Toast when a reminder update fails"), isError: true)
            return
        }
        toast.show(reminder.isCompleted
            ? appLocalized("Marked complete", comment: "Toast after marking a reminder complete")
            : appLocalized("Marked incomplete", comment: "Toast after marking a reminder not complete"))
    }
}
