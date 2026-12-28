import SwiftUI
import SwiftData

struct InvoiceHistoryView: View {
    let clientID: PersistentIdentifier
    @Environment(\.modelContext) private var modelContext

    @State private var sharedPDF: SharedFile?
    @State private var previewURL: URL?
    @State private var showInvoiceGenerator = false
    @State private var showDeleteConfirmation = false
    @State private var invoiceToDelete: PersistentIdentifier?
    @State private var toast = ToastState()

    private var client: Client? {
        modelContext.existingModel(for: clientID)
    }

    private var invoicesDescriptor: FetchDescriptor<Invoice> {
        let clientID = self.clientID
        return FetchDescriptor<Invoice>(
            predicate: #Predicate { $0.client?.persistentModelID == clientID },
            sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
        )
    }

    var body: some View {
        let currentClient = client
        Group {
            if currentClient == nil {
                EmptyStateView(
                    icon: "exclamationmark.triangle",
                    title: "Client Not Found",
                    subtitle: "This client may have been deleted."
                )
            } else {
                QueryContent(invoicesDescriptor) { invoices in
                    if invoices.isEmpty {
                        EmptyStateView(
                            icon: "doc.text",
                            title: "No Invoices",
                            subtitle: "Tap + to generate an invoice."
                        )
                    } else {
                        List {
                            ForEach(invoices, id: \.persistentModelID) { invoice in
                                Button {
                                    reshareInvoice(invoice)
                                } label: {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text("\(invoice.startDate.shortFormatted) – \(invoice.endDate.shortFormatted)")
                                                .font(.subheadline.weight(.medium))
                                            Text("Created \(invoice.createdAt.shortFormatted)")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Text(invoice.totalAmount.asCurrency)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(invoice.totalAmount >= 0 ? .green : .red)
                                        Image(systemName: "square.and.arrow.up")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                // Not .buttonStyle(.plain): in a Mac list a plain button's click
                                // only selects the row, so the invoice never opened there.
                                .foregroundStyle(.primary)
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    Button("Delete", role: .destructive) {
                                        confirmDelete(invoice)
                                    }
                                }
                                .contextMenu {
                                    Button {
                                        previewInvoice(invoice)
                                    } label: {
                                        Label("Preview", systemImage: "eye")
                                    }
                                    Button {
                                        reshareInvoice(invoice)
                                    } label: {
                                        Label("Share", systemImage: "square.and.arrow.up")
                                    }
                                    Button(role: .destructive) {
                                        confirmDelete(invoice)
                                    } label: {
                                        Label("Delete", systemImage: "trash")
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Invoice History")
        .inlineNavTitle()
        .toolbar {
            if currentClient != nil {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showInvoiceGenerator = true
                    } label: {
                        Label("Generate Invoice", systemImage: "plus")
                    }
                    .modalBackground(isBlocked: showDeleteConfirmation)
                }
            }
        }
        .sheet(isPresented: $showInvoiceGenerator) {
            InvoiceGeneratorView(clientID: clientID)
        }
        .modalOverlay(isPresented: showDeleteConfirmation) {
            ConfirmationDialog(
                isPresented: $showDeleteConfirmation,
                title: "Delete Invoice",
                message: "Are you sure you want to delete this invoice?",
                confirmTitle: "Delete",
                confirmRole: .destructive,
                onConfirm: deleteInvoice
            )
        }
        .toast(toast)
        .documentPresentation(preview: $previewURL, share: $sharedPDF)
    }

    private func previewInvoice(_ invoice: Invoice) {
        previewURL = writeTempFile(for: invoice)
    }

    private func reshareInvoice(_ invoice: Invoice) {
        guard let url = writeTempFile(for: invoice) else { return }
        sharedPDF = SharedFile(url: url)
    }

    private func writeTempFile(for invoice: Invoice) -> URL? {
        guard let data = invoice.pdfData else {
            toast.show(appLocalized("This file is still downloading from iCloud. Try again in a moment.", comment: "Toast when a synced document's file hasn't arrived yet"), isError: true)
            return nil
        }
        let fileName = Invoice.fileName(clientName: client?.fullName ?? "Client", startDate: invoice.startDate, endDate: invoice.endDate)
        do {
            return try ShareTempFiles.writePDF(data, fileName: fileName)
        } catch {
            BarnHubLogger.error("Failed to write invoice PDF \(BarnHubLogger.errorSummary(error))")
            toast.show(appLocalized("Failed to load invoice", comment: "Error toast when a stored invoice can't be written out to preview or share"), isError: true)
            return nil
        }
    }

    private func confirmDelete(_ invoice: Invoice) {
        invoiceToDelete = invoice.persistentModelID
        showDeleteConfirmation = true
    }

    private func deleteInvoice() {
        defer { invoiceToDelete = nil }
        // It may have been deleted on another device while the dialog was up.
        guard let invoice: Invoice = modelContext.existingModel(for: invoiceToDelete) else { return }
        guard modelContext.deleteWithLogging(invoice) else {
            toast.show(appLocalized("Failed to delete data"), isError: true)
            return
        }
        toast.show(appLocalized("Invoice deleted", comment: "Toast after deleting a stored invoice"))
        BarnHubLogger.info("Invoice deleted")
    }
}
