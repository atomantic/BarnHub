import SwiftUI
import SwiftData

struct SupplyEditView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    let supplyItemID: PersistentIdentifier?

    @State private var name = ""
    @State private var categoryRaw = ""
    @State private var quantity: Double = 0
    @State private var unit = ""
    @State private var reorderThreshold: Double = 0
    @State private var lastOrderedDate: Date?
    @State private var showLastOrderedDate = false

    @State private var showDeleteConfirmation = false
    @State private var toast = ToastState()

    private var isNew: Bool { supplyItemID == nil }
    private var existingItem: SupplyItem? { modelContext.existingModel(for: supplyItemID) }
    /// Editing a record that was deleted meanwhile (here or on another device).
    private var wasDeletedElsewhere: Bool { modelContext.isDeletedRecord(supplyItemID, as: SupplyItem.self) }
    private var navigationTitleKey: LocalizedStringKey { isNew ? "New Supply" : "Edit Supply" }

    var body: some View {
        Form {
            Section("Details") {
                TextField("Name", text: $name)
                // Labelled rows: once filled in, a bare field shows only its value.
                LabeledContent("Category") {
                    TextField("Category", text: $categoryRaw)
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                }
                LabeledContent("Quantity") {
                    TextField("0", value: $quantity, format: .number)
                        .labelsHidden()
                        .decimalKeyboard()
                        .multilineTextAlignment(.trailing)
                }
                LabeledContent("Unit") {
                    TextField("Unit (e.g., lbs, bags)", text: $unit)
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                }
                LabeledContent("Reorder Threshold") {
                    TextField("0", value: $reorderThreshold, format: .number)
                        .labelsHidden()
                        .decimalKeyboard()
                        .multilineTextAlignment(.trailing)
                }
            }

            Section("Last Ordered") {
                Toggle("Track Last Order Date", isOn: $showLastOrderedDate)
                if showLastOrderedDate {
                    DatePicker(
                        "Last Ordered",
                        selection: Binding(
                            get: { lastOrderedDate ?? .now },
                            set: { lastOrderedDate = $0 }
                        ),
                        displayedComponents: .date
                    )
                }
            }

            if !isNew && !wasDeletedElsewhere {
                Section {
                    Button("Delete Supply", role: .destructive) {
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
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                .modalBackground(isBlocked: (wasDeletedElsewhere && !toast.isClosing) || (showDeleteConfirmation && existingItem != nil))
            }
        }
        .task { loadExisting() }
        .modalOverlay(isPresented: showDeleteConfirmation && existingItem != nil) {
            if let item = existingItem {
                ConfirmationDialog(
                    isPresented: $showDeleteConfirmation,
                    title: "Delete Supply",
                    message: "Are you sure you want to delete \(item.name)?",
                    confirmTitle: "Delete",
                    confirmRole: .destructive,
                    onConfirm: deleteRecord
                )
            }
        }
        .deletedRecordNotice(wasDeletedElsewhere && !toast.isClosing)
        .toast(toast)
    }

    private func loadExisting() {
        guard let item = existingItem else { return }
        name = item.name
        categoryRaw = item.categoryRaw
        quantity = item.quantity
        unit = item.unit
        reorderThreshold = item.reorderThreshold
        lastOrderedDate = item.lastOrderedDate
        showLastOrderedDate = item.lastOrderedDate != nil
    }

    private func deleteRecord() {
        guard let item = existingItem,
              modelContext.prepareForEdit(reportingTo: toast) else { return }
        modelContext.delete(item)
        guard modelContext.saveEdit(reportingTo: toast) else { return }
        toast.showAndDismiss(appLocalized("Supply deleted", comment: "Confirmation after deleting the record"), dismiss: dismiss)
    }

    private func save() {
        guard modelContext.prepareForEdit(reportingTo: toast) else { return }
        // Never insert a replacement for a record deleted while the form was open.
        guard !wasDeletedElsewhere else {
            toast.showAndDismiss(appLocalized("This item was deleted", comment: "Toast when saving a record that was deleted elsewhere"), isError: true, dismiss: dismiss)
            return
        }
        let item: SupplyItem
        if let existing = existingItem {
            item = existing
        } else {
            item = SupplyItem()
            modelContext.insert(item)
        }

        item.name = name.trimmingCharacters(in: .whitespaces)
        item.categoryRaw = categoryRaw.trimmingCharacters(in: .whitespaces)
        item.quantity = quantity
        item.unit = unit.trimmingCharacters(in: .whitespaces)
        item.reorderThreshold = reorderThreshold
        item.lastOrderedDate = showLastOrderedDate ? lastOrderedDate : nil

        guard modelContext.saveEdit(reportingTo: toast) else { return }
        toast.showAndDismiss(isNew ? appLocalized("Supply added") : appLocalized("Supply updated"), dismiss: dismiss)
    }
}
