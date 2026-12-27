import SwiftUI
import SwiftData

struct InvoiceGeneratorView: View {
    let clientID: PersistentIdentifier
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    @State private var startDate = Calendar.current.date(byAdding: .month, value: -1, to: .now) ?? .now
    @State private var endDate = Date.now
    @State private var sharedPDF: SharedFile?
    /// A PDF is being drawn in the background; the button stays disabled until it's ready.
    @State private var isGenerating = false
    /// The invoice last saved from this sheet, so sharing it again doesn't save a duplicate.
    @State private var saved: (id: PersistentIdentifier, document: InvoicePDFService.Document)?
    @State private var toast = ToastState()

    private var client: Client? {
        modelContext.existingModel(for: clientID)
    }

    /// Unpaid charges in the picked days, and Total Due (see `InvoiceBuilder`).
    private var invoice: InvoiceBuilder {
        InvoiceBuilder(transactions: client?.transactions ?? [], from: startDate, through: endDate)
    }

    /// Everything the PDF for the current selection would print.
    private func document(for built: InvoiceBuilder, client: Client) -> InvoicePDFService.Document {
        InvoicePDFService.document(
            clientName: client.fullName,
            startDate: startDate,
            endDate: endDate,
            lineItems: built.lineItems,
            total: built.totalDue
        )
    }

    /// The saved invoice, while it still exists and still matches the selection.
    private func savedInvoice(matching built: InvoiceBuilder) -> Invoice? {
        guard let saved, let client, saved.document == document(for: built, client: client) else { return nil }
        return modelContext.existingModel(for: saved.id)
    }

    var body: some View {
        let built = invoice
        let txns = built.charges
        let isSaved = savedInvoice(matching: built) != nil
        NavigationStack {
            Form {
                Section("Date Range") {
                    DatePicker("From", selection: $startDate, displayedComponents: .date)
                    DatePicker("To", selection: $endDate, in: Calendar.current.startOfDay(for: startDate)..., displayedComponents: .date)
                }

                Section {
                    if txns.isEmpty {
                        Text("No unpaid charges in this period")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(txns, id: \.persistentModelID) { txn in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(txn.category.displayName)
                                        .font(.subheadline)
                                    Text(txn.date.shortFormatted)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(txn.amount.asCurrency)
                                    .font(.subheadline)
                                    .monospacedDigit()
                            }
                        }
                        HStack {
                            Text("Total Due")
                                .font(.headline)
                            Spacer()
                            Text(built.totalDue.asCurrency)
                                .font(.headline)
                                .monospacedDigit()
                        }
                    }
                } header: {
                    Text(appLocalized("Preview (\(txns.count) transactions)", comment: "Invoice generator section header: number of unpaid charges on the invoice"))
                } footer: {
                    if built.excludedCount > 0 {
                        Text(appLocalized("\(built.excludedCount) paid or expense transactions not included", comment: "Invoice generator footer: transactions in the date range left off the invoice because they are paid or are expenses"))
                    }
                }

                Section {
                    Button {
                        generateAndShare()
                    } label: {
                        HStack {
                            Spacer()
                            if isGenerating {
                                ProgressView()
                                    .padding(.trailing, 4)
                            }
                            Label(isSaved ? LocalizedStringKey("Share Again") : "Generate & Share Invoice",
                                  systemImage: isSaved ? "square.and.arrow.up" : "doc.text.fill")
                                .font(.headline)
                            Spacer()
                        }
                    }
                    .disabled(txns.isEmpty || isGenerating)
                }
            }
            .navigationTitle("Generate Invoice")
            .inlineNavTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(isSaved ? LocalizedStringKey("Done") : "Cancel") { dismiss() }
                }
            }
            .shareSheet($sharedPDF)
            .toast(toast)
            .onChange(of: startDate) {
                if endDate < startDate { endDate = startDate }
            }
        }
        .macFormSheetStyle()
    }

    /// Shares a saved invoice's PDF without saving another record.
    private func shareAgain(_ invoice: Invoice, fileName: String) {
        do {
            let url = try ShareTempFiles.writePDF(invoice.pdfData ?? Data(), fileName: fileName)
            sharedPDF = SharedFile(url: url)
        } catch {
            BarnHubLogger.error("Failed to write invoice PDF \(BarnHubLogger.errorSummary(error))")
            toast.show(appLocalized("Failed to save invoice"), isError: true)
        }
    }

    private func generateAndShare() {
        guard let client, !isGenerating else { return }
        let built = invoice
        let fileName = Invoice.fileName(clientName: client.fullName, startDate: startDate, endDate: endDate)
        if let existing = savedInvoice(matching: built) {
            shareAgain(existing, fileName: fileName)
            return
        }
        let txnTotal = built.totalDue
        let lineItemCount = built.lineItems.count
        let excludedCount = built.excludedCount
        let start = startDate
        let end = endDate
        let document = document(for: built, client: client)

        isGenerating = true
        Task {
            defer { isGenerating = false }
            // Drawing the PDF and writing the share file can take a moment on a
            // long invoice, so keep both off the main actor.
            let result = await Task.detached(priority: .userInitiated) {
                let pdfData = InvoicePDFService.render(document)
                return (pdfData, Result { try ShareTempFiles.writePDF(pdfData, fileName: fileName) })
            }.value
            let (pdfData, written) = result

            guard case .success(let tempURL) = written else {
                toast.show(appLocalized("Failed to save invoice"), isError: true)
                return
            }
            // Rendering can outlive the client if a CloudKit deletion arrives.
            guard let owner = self.client else {
                ShareTempFiles.discardShareFolder(tempURL.deletingLastPathComponent())
                toast.show(appLocalized("This item was deleted", comment: "Toast when saving a record that was deleted elsewhere"), isError: true)
                return
            }
            guard modelContext.prepareForEdit(reportingTo: toast) else {
                ShareTempFiles.discardShareFolder(tempURL.deletingLastPathComponent())
                return
            }
            let invoice = Invoice(
                startDate: start,
                endDate: end,
                totalAmount: txnTotal,
                createdAt: .now,
                pdfData: pdfData
            )
            modelContext.insert(invoice)
            invoice.client = owner
            guard modelContext.saveWithLogging() else {
                modelContext.rollback()
                ShareTempFiles.discardShareFolder(tempURL.deletingLastPathComponent())
                toast.show(appLocalized("Failed to save invoice"), isError: true)
                return
            }

            saved = (invoice.persistentModelID, document)
            BarnHubLogger.success("Invoice generated transactions=\(lineItemCount) excluded=\(excludedCount)")

            sharedPDF = SharedFile(url: tempURL)
        }
    }
}
