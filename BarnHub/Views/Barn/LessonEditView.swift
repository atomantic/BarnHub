import SwiftUI
import SwiftData

struct LessonEditView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(StoreService.self) private var storeService

    let lessonID: PersistentIdentifier?

    @State private var date: Date = .now
    @State private var duration: Int = 60
    @State private var lessonType: LessonType = .privateLesson
    @State private var notes = ""
    @State private var cost: Double = 0
    @State private var isPaid = false
    @State private var frequency: ReminderFrequency = .once
    @State private var nextDate: Date? = nil
    @State private var hasNextDate = false
    @State private var selectedHorseID: PersistentIdentifier?
    @State private var selectedClientID: PersistentIdentifier?

    @State private var showDeleteConfirmation = false
    @State private var didLoad = false
    @State private var toast = ToastState()

    private var isNew: Bool { lessonID == nil }
    private var existingLesson: Lesson? { modelContext.existingModel(for: lessonID) }
    /// Editing a record that was deleted meanwhile (here or on another device).
    private var wasDeletedElsewhere: Bool { modelContext.isDeletedRecord(lessonID, as: Lesson.self) }
    private var navigationTitleKey: LocalizedStringKey { isNew ? "New Lesson" : "Edit Lesson" }

    private static let durations = [30, 45, 60, 90, 120]

    var body: some View {
        Form {
            Section("Schedule") {
                DatePicker("Date & Time", selection: $date)
                Picker("Duration", selection: $duration) {
                    ForEach(Self.durations, id: \.self) { min in
                        Text("\(min) min").tag(min)
                    }
                }
                Picker("Lesson Type", selection: $lessonType) {
                    ForEach(LessonType.allCases) { type in
                        Text(type.displayName).tag(type)
                    }
                }
            }

            Section("Recurring") {
                Picker("Frequency", selection: $frequency) {
                    ForEach(ReminderFrequency.allCases) { freq in
                        Text(freq.displayName).tag(freq)
                    }
                }
                Toggle("Set Next Date", isOn: $hasNextDate)
                if hasNextDate {
                    DatePicker("Next Date", selection: Binding(
                        get: { nextDate ?? date },
                        set: { nextDate = $0 }
                    ))
                }
            }

            Section("Payment") {
                CurrencyField(label: "Cost", value: $cost)
                Toggle("Paid", isOn: $isPaid)
            }

            Section("Notes") {
                TextField("Notes", text: $notes, axis: .vertical)
                    .lineLimit(3...6)
            }

            HorsePickerSection(selectedHorseID: $selectedHorseID)
            if FeatureGate.canAccessClients(storeService.isPro) {
                ClientPickerSection(selectedClientID: $selectedClientID)
            }

            if !isNew && !wasDeletedElsewhere {
                Section {
                    Button("Delete Lesson", role: .destructive) {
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
                .modalBackground(isBlocked: (wasDeletedElsewhere && !toast.isClosing) || showDeleteConfirmation)
            }
        }
        .task { loadExisting() }
        .modalOverlay(isPresented: showDeleteConfirmation) {
            ConfirmationDialog(
                isPresented: $showDeleteConfirmation,
                title: "Delete Lesson",
                message: "Are you sure you want to delete this lesson?",
                confirmTitle: "Delete",
                confirmRole: .destructive,
                onConfirm: deleteRecord
            )
        }
        .deletedRecordNotice(wasDeletedElsewhere && !toast.isClosing)
        .toast(toast)
    }

    private func loadExisting() {
        guard !didLoad else { return }
        didLoad = true
        guard let lesson = existingLesson else { return }
        date = lesson.date
        duration = lesson.duration
        lessonType = lesson.lessonType
        notes = lesson.notes
        cost = lesson.cost
        isPaid = lesson.isPaid
        frequency = lesson.frequency
        nextDate = lesson.nextDate
        hasNextDate = lesson.nextDate != nil
        selectedHorseID = lesson.horse?.persistentModelID
        selectedClientID = lesson.client?.persistentModelID
    }

    private func deleteRecord() {
        guard let lesson = existingLesson,
              modelContext.prepareForEdit(reportingTo: toast) else { return }
        modelContext.delete(lesson)
        guard modelContext.saveEdit(reportingTo: toast) else { return }
        toast.showAndDismiss(appLocalized("Lesson deleted", comment: "Confirmation after deleting the record"), dismiss: dismiss)
    }

    private func save() {
        guard modelContext.prepareForEdit(reportingTo: toast) else { return }
        // Never insert a replacement for a record deleted while the form was open.
        guard !wasDeletedElsewhere else {
            toast.showAndDismiss(appLocalized("This item was deleted", comment: "Toast when saving a record that was deleted elsewhere"), isError: true, dismiss: dismiss)
            return
        }
        let lesson: Lesson
        if let existing = existingLesson {
            lesson = existing
        } else {
            lesson = Lesson()
            modelContext.insert(lesson)
        }

        lesson.date = date
        lesson.duration = duration
        lesson.lessonType = lessonType
        lesson.notes = notes.trimmingCharacters(in: .whitespaces)
        lesson.cost = cost.storedMagnitude
        lesson.isPaid = isPaid
        lesson.frequency = frequency
        lesson.nextDate = hasNextDate ? (nextDate ?? date) : nil

        if let horseID = selectedHorseID {
            lesson.horse = modelContext.existingModel(for: horseID)
        } else {
            lesson.horse = nil
        }

        if FeatureGate.canAccessClients(storeService.isPro) {
            if let clientID = selectedClientID {
                lesson.client = modelContext.existingModel(for: clientID)
            } else {
                lesson.client = nil
            }
        }

        guard modelContext.saveEdit(reportingTo: toast) else { return }
        toast.showAndDismiss(isNew ? appLocalized("Lesson added") : appLocalized("Lesson updated"), dismiss: dismiss)
    }
}
