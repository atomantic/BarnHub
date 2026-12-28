import SwiftUI
import SwiftData

struct TransactionEditView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(StoreService.self) private var storeService

    @Query private var clients: [Client]

    let transactionID: PersistentIdentifier?

    @State private var amount: Double = 0
    @State private var date: Date = .now
    @State private var memo: String = ""
    @State private var category: TransactionCategory = .other
    @State private var type: TransactionType = .expense
    @State private var isPaid: Bool = false
    @State private var selectedClientID: PersistentIdentifier?

    @State private var showDeleteConfirmation = false
    @State private var didLoad = false
    @State private var toast = ToastState()

    private var isNew: Bool { transactionID == nil }
    private var existingTransaction: Transaction? { modelContext.existingModel(for: transactionID) }
    /// Editing a record that was deleted meanwhile (here or on another device).
    private var wasDeletedElsewhere: Bool { modelContext.isDeletedRecord(transactionID, as: Transaction.self) }
    private var navigationTitleKey: LocalizedStringKey { isNew ? "New Transaction" : "Edit Transaction" }

    var body: some View {
        Form {
            Section("Details") {
                CurrencyField(label: "Amount", value: $amount)

                DatePicker("Date", selection: $date, displayedComponents: .date)

                TextField("Memo", text: $memo)

                Picker("Category", selection: $category) {
                    ForEach(TransactionCategory.allCases) { cat in
                        Text(cat.displayName).tag(cat)
                    }
                }

                Picker("Type", selection: $type) {
                    ForEach(TransactionType.allCases) { t in
                        Text(t.displayName).tag(t)
                    }
                }

                Toggle("Paid", isOn: $isPaid)
            }

            if FeatureGate.canLinkClientToTransaction(storeService.isPro) {
                Section("Client") {
                    Picker("Assign Client", selection: $selectedClientID) {
                        Text("None").tag(nil as PersistentIdentifier?)
                        ForEach(clients) { client in
                            Text(client.fullName).tag(client.persistentModelID as PersistentIdentifier?)
                        }
                    }
                }
            }

            if !isNew {
                Section {
                    Button("Delete Transaction", role: .destructive) {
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
                title: "Delete Transaction",
                message: "Are you sure you want to delete this transaction?",
                confirmTitle: "Delete",
                confirmRole: .destructive,
                onConfirm: deleteTransaction
            )
        }
        .deletedRecordNotice(wasDeletedElsewhere && !toast.isClosing)
        .toast(toast)
    }

    private func loadExisting() {
        guard !didLoad else { return }
        didLoad = true
        guard let txn = existingTransaction else { return }
        amount = txn.amount
        date = txn.date
        memo = txn.memo
        category = txn.category
        type = txn.type
        isPaid = txn.isPaid
        selectedClientID = txn.client?.persistentModelID
    }

    private func save() {
        guard modelContext.prepareForEdit(reportingTo: toast) else { return }
        // Never insert a replacement for a record deleted while the form was open.
        guard !wasDeletedElsewhere else {
            toast.showAndDismiss(appLocalized("This item was deleted", comment: "Toast when saving a record that was deleted elsewhere"), isError: true, dismiss: dismiss)
            return
        }
        let txn: Transaction
        if let existing = existingTransaction {
            txn = existing
        } else {
            txn = Transaction()
            modelContext.insert(txn)
        }

        txn.amount = amount.storedMagnitude
        txn.date = date
        txn.memo = memo
        txn.category = category
        txn.type = type
        txn.isPaid = isPaid

        if let clientID = selectedClientID {
            txn.client = modelContext.existingModel(for: clientID)
        } else {
            txn.client = nil
        }

        guard modelContext.saveEdit(reportingTo: toast) else { return }
        toast.showAndDismiss(isNew ? appLocalized("Transaction added") : appLocalized("Transaction updated"), dismiss: dismiss)
    }

    private func deleteTransaction() {
        guard modelContext.prepareForEdit(reportingTo: toast) else { return }
        guard let txn = existingTransaction else {
            toast.showAndDismiss(
                appLocalized("This item was deleted", comment: "Toast when a record was deleted elsewhere"),
                isError: true,
                dismiss: dismiss
            )
            return
        }
        modelContext.delete(txn)
        guard modelContext.saveEdit(reportingTo: toast) else { return }
        toast.showAndDismiss(appLocalized("Transaction deleted", comment: "Toast after deleting a transaction"), dismiss: dismiss)
    }
}
