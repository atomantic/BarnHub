import SwiftUI
import SwiftData

struct ReminderEditView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    let reminderID: PersistentIdentifier?

    @State private var title = ""
    @State private var notes = ""
    @State private var dueDate: Date = .now
    @State private var frequency: ReminderFrequency = .once
    @State private var isCompleted = false
    @State private var selectedHorseID: PersistentIdentifier?

    @State private var showDeleteConfirmation = false
    @State private var didLoad = false
    @State private var toast = ToastState()

    private var isNew: Bool { reminderID == nil }
    private var existingReminder: Reminder? { modelContext.existingModel(for: reminderID) }
    /// Editing a record that was deleted meanwhile (here or on another device).
    private var wasDeletedElsewhere: Bool { modelContext.isDeletedRecord(reminderID, as: Reminder.self) }
    private var navigationTitleKey: LocalizedStringKey { isNew ? "New Reminder" : "Edit Reminder" }

    var body: some View {
        Form {
            Section("Details") {
                TextField("Title", text: $title)
                TextField("Notes", text: $notes, axis: .vertical)
                    .lineLimit(3...6)
                DatePicker("Due Date", selection: $dueDate, displayedComponents: .date)

                Picker("Frequency", selection: $frequency) {
                    ForEach(ReminderFrequency.allCases) { freq in
                        Text(freq.displayName).tag(freq)
                    }
                }

                Toggle("Completed", isOn: $isCompleted)
            }

            HorsePickerSection(selectedHorseID: $selectedHorseID)

            if !isNew {
                Section {
                    Button("Delete Reminder", role: .destructive) {
                        showDeleteConfirmation = true
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .navigationTitle(navigationTitleKey)
        .inlineNavTitle()
        #if os(macOS)
        .formStyle(.grouped)
        .frame(maxWidth: 600)
        .frame(maxWidth: .infinity)
        #endif
        .toolbar {
            ToolbarItem(placement: .pinnedConfirmation) {
                Button("Save") {
                    save()
                }
                .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
                .modalBackground(isBlocked: (wasDeletedElsewhere && !toast.isClosing) || showDeleteConfirmation)
            }
        }
        .task { loadExisting() }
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
        .deletedRecordNotice(wasDeletedElsewhere && !toast.isClosing)
        .toast(toast)
    }

    private func deleteReminder() {
        guard modelContext.prepareForEdit(reportingTo: toast),
              let reminder = existingReminder else { return }
        modelContext.delete(reminder)
        guard modelContext.saveEdit(reportingTo: toast) else { return }
        toast.showAndDismiss(appLocalized("Reminder deleted", comment: "Toast after deleting a reminder"), dismiss: dismiss)
    }

    private func loadExisting() {
        guard !didLoad else { return }
        didLoad = true
        guard let reminder = existingReminder else { return }
        title = reminder.title
        notes = reminder.notes
        dueDate = reminder.dueDate
        frequency = reminder.frequency
        isCompleted = reminder.isCompleted
        selectedHorseID = reminder.horse?.persistentModelID
    }

    private func save() {
        // Never insert a replacement for a record deleted while the form was open.
        guard !wasDeletedElsewhere else {
            toast.showAndDismiss(appLocalized("This item was deleted", comment: "Toast when saving a record that was deleted elsewhere"), isError: true, dismiss: dismiss)
            return
        }
        guard modelContext.prepareForEdit(reportingTo: toast) else { return }
        let reminder: Reminder
        if let existing = existingReminder {
            reminder = existing
        } else {
            reminder = Reminder()
            modelContext.insert(reminder)
        }

        let newTitle = title.trimmingCharacters(in: .whitespaces)
        let newNotes = notes.trimmingCharacters(in: .whitespaces)
        let scheduleChanged = reminder.dueDate != dueDate || reminder.frequency != frequency
        let titleChanged = reminder.title != newTitle
        let horseChanged = reminder.horse?.persistentModelID != selectedHorseID
        reminder.title = newTitle
        reminder.notes = newNotes
        reminder.dueDate = dueDate
        reminder.frequency = frequency
        reminder.horse = modelContext.existingModel(for: selectedHorseID)
        ReminderService.recordEdit(reminder, scheduleChanged: scheduleChanged, titleChanged: titleChanged,
                                   horseChanged: horseChanged)

        // Saves, and creates the next occurrence when a recurring reminder is
        // completed here.
        do {
            if reminder.isCompleted != isCompleted {
                try ReminderService.setCompleted(reminder, isCompleted, in: modelContext)
            } else {
                try modelContext.save()
                NotificationCenter.default.post(name: .barnHubModelContextDidSave, object: modelContext)
            }
        } catch {
            modelContext.rollback()
            BarnHubLogger.error("Reminder save failed: \(BarnHubLogger.errorSummary(error))")
            toast.show(appLocalized("Could not save reminder", comment: "Toast when a reminder update fails"), isError: true)
            return
        }
        toast.showAndDismiss(isNew ? appLocalized("Reminder added") : appLocalized("Reminder updated"), dismiss: dismiss)
    }
}
