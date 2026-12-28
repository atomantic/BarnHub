import SwiftUI
import SwiftData

struct FeedPlanEntryEditView: View {
    let horseID: PersistentIdentifier
    let entryID: PersistentIdentifier?
    var initialTime: FeedTime? = nil

    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    @Query(sort: \FeedProduct.name) private var products: [FeedProduct]

    @State private var selectedProductID: PersistentIdentifier?
    @State private var amount: Double = 1.0
    @State private var unit: FeedUnit = .scoops
    @State private var feedTime: FeedTime = .morning
    @State private var assignedPerson = ""
    @State private var notes = ""
    @State private var toast = ToastState()
    @State private var showProductSheet = false
    @State private var showDeleteConfirmation = false
    @State private var productIDsBeforeCreation: Set<PersistentIdentifier> = []
    @State private var didLoad = false

    private var isNew: Bool { entryID == nil }
    private var existingEntry: FeedPlanEntry? { modelContext.existingModel(for: entryID) }
    /// The entry being edited, or the horse it belongs to, was deleted meanwhile (here or on another device).
    private var wasDeletedElsewhere: Bool {
        modelContext.isDeletedRecord(entryID, as: FeedPlanEntry.self)
            || modelContext.isDeletedRecord(horseID, as: Horse.self)
    }
    private var horse: Horse? { modelContext.existingModel(for: horseID) }
    /// Held by ID: nil once the chosen product is deleted, so it is never read or linked.
    private var selectedProduct: FeedProduct? { modelContext.existingModel(for: selectedProductID) }

    var body: some View {
        Form {
            Section("Feed Product") {
                if products.isEmpty {
                    Button {
                        openProductSheet()
                    } label: {
                        Label("Create Feed Product", systemImage: "plus.circle.fill")
                            .foregroundStyle(.barnGreen)
                    }
                } else {
                    Picker("Product", selection: Binding(
                        get: { selectedProductID },
                        set: selectProduct
                    )) {
                        Text("Select a product").tag(nil as PersistentIdentifier?)
                        ForEach(products, id: \.persistentModelID) { product in
                            HStack {
                                Text(product.name)
                                if !product.brand.isEmpty {
                                    Text("(\(product.brand))")
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .tag(product.persistentModelID as PersistentIdentifier?)
                        }
                    }
                    Button {
                        openProductSheet()
                    } label: {
                        Label("New Product…", systemImage: "plus.circle")
                            .foregroundStyle(.barnGreen)
                            .font(.subheadline)
                    }
                }
            }

            Section("Amount") {
                LabeledContent("Quantity") {
                    TextField("1", value: $amount, format: .number)
                        .labelsHidden()
                        .decimalKeyboard()
                        .multilineTextAlignment(.trailing)
                        .frame(width: 80)
                }
                Picker("Unit", selection: $unit) {
                    ForEach(FeedUnit.allCases) { u in
                        Text(u.displayName).tag(u)
                    }
                }
            }

            Section("Schedule") {
                Picker("Time of Day", selection: $feedTime) {
                    ForEach(FeedTime.allCases) { t in
                        Label(t.displayName, systemImage: t.icon).tag(t)
                    }
                }
                TextField("Assigned Person", text: $assignedPerson)
            }

            Section("Notes") {
                TextEditor(text: $notes)
                    .frame(minHeight: 60)
            }

            if !isNew && !wasDeletedElsewhere {
                Section {
                    Button("Remove Feed Item", role: .destructive) {
                        showDeleteConfirmation = true
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
        #if os(macOS)
        .formStyle(.grouped)
        #endif
        .navigationTitle(isNew ? "Add Feed Item" : "Edit Feed Item")
        .inlineNavTitle()
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
                    .modalBackground(isBlocked: (wasDeletedElsewhere && !toast.isClosing) || showDeleteConfirmation)
            }
            ToolbarItem(placement: .pinnedConfirmation) {
                Button(isNew ? "Add" : "Save") { save() }
                    .disabled(selectedProduct == nil)
                    .modalBackground(isBlocked: (wasDeletedElsewhere && !toast.isClosing) || showDeleteConfirmation)
            }
        }
        .modalOverlay(isPresented: showDeleteConfirmation && existingEntry != nil) {
            if let entry = existingEntry {
                ConfirmationDialog(
                    isPresented: $showDeleteConfirmation,
                    title: "Remove Feed Item",
                    message: "Remove \"\(entry.product?.name ?? "this item")\" from the feed plan?",
                    confirmTitle: "Remove",
                    confirmRole: .destructive,
                    onConfirm: { delete(entry) }
                )
            }
        }
        .deletedRecordNotice(wasDeletedElsewhere && !toast.isClosing)
        .toast(toast)
        .task { loadExisting() }
        .sheet(isPresented: $showProductSheet, onDismiss: autoSelectNewProduct) {
            NavigationStack {
                FeedProductEditView(productID: nil)
                    .environment(\.closeFormSheet, { showProductSheet = false })  // Save closes the sheet
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel") { showProductSheet = false }
                        }
                    }
            }
            #if os(macOS)
            .frame(minWidth: 480, idealWidth: 560, minHeight: 560, idealHeight: 640)
            #endif
        }
    }

    private func openProductSheet() {
        productIDsBeforeCreation = Set(products.map(\.persistentModelID))
        showProductSheet = true
    }

    private func autoSelectNewProduct() {
        // Find any product inserted while the sheet was open and auto-select it
        if let newProduct = products.first(where: { !productIDsBeforeCreation.contains($0.persistentModelID) }) {
            selectProduct(newProduct.persistentModelID)
        }
    }

    private func selectProduct(_ productID: PersistentIdentifier?) {
        let previousID = selectedProductID
        selectedProductID = productID
        guard didLoad else { return }
        unit = FeedPlanEntryUnitSelection.unitAfterSelection(
            currentUnit: unit, previousID: previousID, product: selectedProduct
        )
    }

    private func loadExisting() {
        guard !didLoad else { return }
        if let entry = existingEntry {
            selectedProductID = entry.product?.persistentModelID
            amount = entry.amount
            unit = entry.unit
            feedTime = entry.feedTime
            assignedPerson = entry.assignedPerson
            notes = entry.notes
        } else if let initialTime {
            feedTime = initialTime
        }
        didLoad = true
    }

    private func save() {
        guard modelContext.prepareForEdit(reportingTo: toast) else { return }
        // Never insert a replacement for a record deleted while the form was open.
        guard !wasDeletedElsewhere else {
            toast.showAndDismiss(appLocalized("This item was deleted", comment: "Toast when saving a record that was deleted elsewhere"), isError: true, dismiss: dismiss)
            return
        }
        // A product deleted meanwhile is deselected, never linked.
        guard !modelContext.isDeletedRecord(selectedProductID, as: FeedProduct.self), let product = selectedProduct else {
            selectedProductID = nil
            return
        }

        if let entry = existingEntry {
            entry.product = product
            entry.amount = amount
            entry.unit = unit
            entry.feedTime = feedTime
            entry.assignedPerson = assignedPerson
            entry.notes = notes
            BarnHubLogger.info("Updating feed entry")
        } else {
            let entry = FeedPlanEntry(
                amount: amount,
                unit: unit,
                feedTime: feedTime,
                assignedPerson: assignedPerson,
                notes: notes
            )
            entry.horse = horse
            entry.product = product
            modelContext.insert(entry)
            BarnHubLogger.info("Adding feed entry")
        }

        guard modelContext.saveEdit(reportingTo: toast) else { return }
        toast.showAndDismiss(
            isNew ? appLocalized("Feed item added") : appLocalized("Feed item updated"),
            dismiss: dismiss
        )
    }

    private func delete(_ entry: FeedPlanEntry) {
        guard modelContext.prepareForEdit(reportingTo: toast) else { return }
        guard existingEntry?.persistentModelID == entry.persistentModelID else { return }
        modelContext.delete(entry)
        guard modelContext.saveEdit(reportingTo: toast) else { return }
        toast.showAndDismiss(
            appLocalized("Feed item removed", comment: "Toast shown after removing a feed plan item"),
            dismiss: dismiss
        )
    }
}

enum FeedPlanEntryUnitSelection {
    static func unitAfterSelection(
        currentUnit: FeedUnit,
        previousID: PersistentIdentifier?,
        product: FeedProduct?
    ) -> FeedUnit {
        guard let product, product.persistentModelID != previousID else { return currentUnit }
        return product.defaultUnit
    }
}
