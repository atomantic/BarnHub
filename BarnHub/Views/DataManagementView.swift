import SwiftUI
import SwiftData
import UniformTypeIdentifiers

struct DataManagementView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(DataOperationCoordinator.self) private var jobs
    @Environment(NotificationService.self) private var notificationService
    @State private var toast = ToastState()
    @State private var showImportPicker = false
    @State private var importType: ImportDataType?
    @State private var showImportConfirmation = false
    @State private var pendingImportURL: URL?
    /// The Delete All Data / Restore All Data dialog on screen, if any (#76).
    @State private var resetStep: DataResetStep?
    /// The picker is choosing an All Data folder to restore, not a CSV file.
    @State private var pickingFolder = false

    #if os(macOS)
    /// The Settings window's Data tab: a native grouped form with compact
    /// button rows instead of a stack of full-width iOS rows.
    private var dataContent: some View {
        Form {
            Section {
                HStack {
                    Button("Horses") { exportData(.horses) }
                    Button("Clients") { exportData(.clients) }
                    Button("Transactions") { exportData(.transactions) }
                    Spacer()
                    Button("All Data") { exportData(.all) }
                        .buttonStyle(.borderedProminent)
                        .tint(.barnGreenFill)
                }
            } header: {
                Text("Export")
            } footer: {
                Text("Export your records as CSV files for use in spreadsheets. All Data saves one file for each kind of record, with IDs that link related records, plus horse and feed photos, horse and client documents and invoice PDFs in folders next to the files. With many photos or documents it can be large.")
            }

            Section {
                HStack {
                    Button("Horses") { startImport(.horses) }
                    Button("Clients") { startImport(.clients) }
                    Button("Transactions") { startImport(.transactions) }
                    Spacer()
                    Button("Restore All Data") { startRestore() }
                        .buttonStyle(.borderedProminent)
                        .tint(.barnGreenFill)
                }
            } header: {
                Text("Import")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("CSV files should include a header row. Column names are matched flexibly (e.g. \"First Name\" or \"Name\" for clients).")
                    Text(restoreFooter)
                }
            }

            Section {
                HStack {
                    Button(role: .destructive) {
                        resetStep = .chooseScope(.delete)
                    } label: {
                        Label("Delete All Data", systemImage: "trash")
                    }
                    Spacer()
                }
            } header: {
                Text("Reset")
            } footer: {
                Text("Permanently deletes all your BarnHub data from your iCloud account and from every device signed in to it.")
            }
        }
        .formStyle(.grouped)
    }
    #else
    private var dataContent: some View {
        List {
            Section {
                Text("Export your records as CSV files for use in spreadsheets. All Data saves one file for each kind of record, with IDs that link related records, plus horse and feed photos, horse and client documents and invoice PDFs in folders next to the files. With many photos or documents it can be large.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .listRowBackground(Color.clear)
            }

            Section("Export") {
                Button { exportData(.horses) } label: {
                    exportRow("Horses", icon: "figure.equestrian.sports")
                }
                Button { exportData(.clients) } label: {
                    exportRow("Clients", icon: "person.2")
                }
                Button { exportData(.transactions) } label: {
                    exportRow("Transactions", icon: "dollarsign.circle")
                }
                Button { exportData(.all) } label: {
                    exportRow("All Data", icon: "square.and.arrow.up")
                }
            }

            Section("Import") {
                Button { startImport(.horses) } label: {
                    importRow("Horses", icon: "figure.equestrian.sports")
                }
                Button { startImport(.clients) } label: {
                    importRow("Clients", icon: "person.2")
                }
                Button { startImport(.transactions) } label: {
                    importRow("Transactions", icon: "dollarsign.circle")
                }
                Button { startRestore() } label: {
                    importRow("Restore All Data", icon: "folder")
                }
            }

            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text("CSV files should include a header row. Column names are matched flexibly (e.g. \"First Name\" or \"Name\" for clients).")
                    Text(restoreFooter)
                }
                .font(.caption)
                .foregroundStyle(.tertiary)
                .listRowBackground(Color.clear)
            }

            Section {
                Button(role: .destructive) {
                    resetStep = .chooseScope(.delete)
                } label: {
                    Label("Delete All Data", systemImage: "trash")
                }
            } header: {
                Text("Reset")
            } footer: {
                Text("Permanently deletes all your BarnHub data from your iCloud account and from every device signed in to it.")
                    .font(.caption)
            }
        }
    }
    #endif

    private var restoreFooter: LocalizedStringKey {
        "Restore All Data reads a BarnHub Export folder saved by All Data and adds its records, photos, documents and invoices."
    }

    var body: some View {
        dataContent
        .disabled(!jobs.canStart)
        .overlay { if jobs.active != nil { DataOperationProgress() } }
        #if os(macOS)
        .navigationTitle("Data")  // matches its Settings tab
        #else
        .navigationTitle("Import / Export")
        .navigationBarBackButtonHidden(jobs.active != nil)
        #endif
        .inlineNavTitle()
        .toast(toast)
        .shareSheet(Binding(get: { jobs.exportFile }, set: { if $0 == nil { jobs.dismissExport() } }))
        .fileImporter(
            isPresented: $showImportPicker,
            allowedContentTypes: pickingFolder ? [.folder] : [.commaSeparatedText, .plainText],
            allowsMultipleSelection: false
        ) { result in
            if pickingFolder {
                handleFolderSelection(result)
            } else {
                handleFileSelection(result)
            }
        }
        .modalOverlay(isPresented: showImportConfirmation || resetStep != nil) {
            if resetStep != nil {
                resetDialog
            } else {
                importDialog
            }
        }
        .alert(jobs.importResult?.cancelled == true ? Text("Import Cancelled") : Text("Import Complete"),
               isPresented: Binding(get: { jobs.importResult != nil }, set: { if !$0 { jobs.dismissImport() } })) {
            Button("OK") {}
        } message: {
            if let result = jobs.importResult { Text(importSummary(result)) }
        }
        .overlay(alignment: .top) {
            if let notice = jobs.notice {
                ToastView(message: notice.message, isError: notice.isError)
                    .padding(.top, 8)
                    .task(id: notice.id) {
                        do { try await Task.sleep(for: .seconds(2)) } catch { return }
                        jobs.dismissNotice(notice.id)
                    }
            }
        }

    }

    private var importDialog: some View {
        ConfirmationDialog(
            isPresented: $showImportConfirmation,
            title: importType?.importTitle ?? "Import",
            message: "This will add new records from the CSV file. Existing data will not be modified or removed.",
            confirmTitle: "Import",
            onConfirm: performImport
        )
    }

    // MARK: - Delete / Restore Dialogs

    /// One custom dialog per step instead of chained system alerts: a system
    /// alert presented from another alert's button is dropped on iPad (#76).
    /// The binding is tied to the step it was made for, so closing that
    /// dialog after a button moved on to the next step doesn't clear it.
    @ViewBuilder
    private var resetDialog: some View {
        if let step = resetStep {
            ChoiceDialog(
                isPresented: Binding(get: { resetStep == step }, set: { if !$0, resetStep == step { resetStep = nil } }),
                title: step.title,
                message: step.message,
                choices: step.choices.map { choice in
                    .init(title: choice.title, role: choice.isDestructive ? .destructive : nil, isDefault: choice.isDefault) {
                        handle(step.action(for: choice))
                    }
                }
            )
            .id(step)
        }
    }

    private func handle(_ action: DataResetAction) {
        switch action {
        case .next(let step):
            resetStep = step
        case .restore(let url):
            resetStep = nil
            performRestore(url)
        case .delete(let keepDocuments):
            resetStep = nil
            deleteAllData(keepDocuments: keepDocuments)
        case .deleteThenRestore(let url, let keepDocuments):
            resetStep = nil
            jobs.startReplacement(from: url, keepDocuments: keepDocuments, context: modelContext,
                                  notifications: notificationService)
        }
    }

    // MARK: - Export

    private func exportData(_ type: ExportDataType) {
        // The export reads the store from a background context, so flush pending edits first.
        guard jobs.canStart, modelContext.prepareForEdit(reportingTo: toast) else { return }
        jobs.export(type, container: modelContext.container)
    }

    // MARK: - Import

    private func startImport(_ type: ImportDataType) {
        importType = type
        pickingFolder = false
        showImportPicker = true
    }

    private func handleFileSelection(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            pendingImportURL = url
            showImportConfirmation = true
        case .failure(let error):
            toast.show(appLocalized("Could not open file: \(error.localizedDescription)", comment: "File open error"), isError: true)
        }
    }

    private func performImport() {
        guard let url = pendingImportURL, let type = importType else { return }
        pendingImportURL = nil

        guard jobs.canStart, modelContext.prepareForEdit(reportingTo: toast) else { return }
        jobs.importCSV(type, from: url, container: modelContext.container, notifications: notificationService)
    }

    private func importSummary(_ r: DataImportService.ImportResult) -> String {
        var lines: [String] = []
        if r.cancelled {
            lines.append(appLocalized("Import cancelled. Rows saved before you cancelled were kept.", comment: "CSV import result after cancelling"))
        }
        lines.append(contentsOf: r.errors)
        lines.append(appLocalized("\(r.imported) rows imported", comment: "CSV import result: number of rows added"))
        if r.duplicates > 0 {
            lines.append(appLocalized("\(r.duplicates) duplicate rows skipped", comment: "CSV import result: rows that matched existing records"))
        }
        if r.skipped > 0 {
            lines.append(appLocalized("\(r.skipped) rows skipped", comment: "CSV import result: invalid rows, followed by one line per reason"))
            for reason in DataImportService.SkipReason.allCases {
                if let count = r.skipReasons[reason] {
                    lines.append(appLocalized("\(reason.label): \(count)", comment: "CSV import result: why rows were skipped, then how many"))
                }
            }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Restore All Data

    private func startRestore() {
        pickingFolder = true
        showImportPicker = true
    }

    private func handleFolderSelection(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            resetStep = .restoreChoice(url)
        case .failure(let error):
            toast.show(appLocalized("Could not open file: \(error.localizedDescription)", comment: "File open error"), isError: true)
        }
    }

    private func performRestore(_ url: URL) {
        // The restore reads through background contexts, so flush pending edits first.
        guard jobs.canStart, modelContext.prepareForEdit(reportingTo: toast) else { return }
        jobs.restore(from: url, context: modelContext, notifications: notificationService)
    }

    fileprivate static func restoreSummary(_ r: DataRestoreService.Result) -> String {
        var lines = [appLocalized("\(r.imported) records restored", comment: "Restore All Data result: records added")]
        if r.duplicates > 0 {
            lines.append(appLocalized("\(r.duplicates) records already in BarnHub skipped", comment: "Restore All Data result: rows that matched existing records"))
        }
        if r.filesRestored > 0 {
            lines.append(appLocalized("\(r.filesRestored) photos and files restored", comment: "Restore All Data result: photos, documents and invoice PDFs read from the folder"))
        }
        if r.filesMissing > 0 {
            lines.append(appLocalized("\(r.filesMissing) files not found in the folder", comment: "Restore All Data result: Photo or File paths missing from the folder"))
        }
        if r.skipped > 0 {
            lines.append(appLocalized("\(r.skipped) rows skipped", comment: "CSV import result: invalid rows, followed by one line per reason"))
            for reason in DataImportService.SkipReason.allCases {
                if let count = r.skipReasons[reason] {
                    lines.append(appLocalized("\(reason.label): \(count)", comment: "CSV import result: why rows were skipped, then how many"))
                }
            }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Delete All

    /// The deletes already saved cannot be cancelled.
    private func deleteAllData(keepDocuments: Bool) {
        // Pending edits are saved first so they're deleted too, not saved again afterwards.
        guard jobs.canStart, modelContext.prepareForEdit(reportingTo: toast) else { return }
        jobs.deleteAllData(keepDocuments: keepDocuments, context: modelContext, notifications: notificationService)
    }

    // MARK: - Row Views

    private func exportRow(_ label: LocalizedStringKey, icon: String) -> some View {
        HStack {
            Label(label, systemImage: icon)
            Spacer()
            Image(systemName: "square.and.arrow.up")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func importRow(_ label: LocalizedStringKey, icon: String) -> some View {
        HStack {
            Label(label, systemImage: icon)
            Spacer()
            Image(systemName: "square.and.arrow.down")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Types

enum ImportDataType {
    case horses, clients, transactions
    var label: String {
        switch self {
        case .horses: return "Horses"
        case .clients: return "Clients"
        case .transactions: return "Transactions"
        }
    }
    var importTitle: LocalizedStringKey {
        switch self {
        case .horses: return "Import Horses"
        case .clients: return "Import Clients"
        case .transactions: return "Import Transactions"
        }
    }
}


// MARK: - Delete / Restore Steps

/// What the Delete All Data dialogs are deleting for (#76).
enum DataResetIntent: Hashable {
    /// Delete All Data on its own.
    case delete
    /// Restore All Data's "Delete All Data, Then Restore": the folder to restore afterwards.
    case replace(URL)
}

/// The dialogs for Delete All Data and for Restore All Data's choice, one at a
/// time. A button either moves to the next step or ends with an action.
enum DataResetStep: Hashable {
    /// A folder was picked: restore into the current data, or delete first.
    case restoreChoice(URL)
    /// Where the data lives, and whether to keep documents.
    case chooseScope(DataResetIntent)
    case finalConfirmation(DataResetIntent, keepDocuments: Bool)

    enum Choice: Hashable {
        case restoreAndKeep, deleteThenRestore, deleteEverything, keepDocuments, confirm
    }

    /// The step's buttons, Cancel aside.
    var choices: [Choice] {
        switch self {
        case .restoreChoice: return [.restoreAndKeep, .deleteThenRestore]
        case .chooseScope: return [.deleteEverything, .keepDocuments]
        case .finalConfirmation(.delete, _): return [.confirm]
        case .finalConfirmation(.replace, _): return [.deleteThenRestore]
        }
    }

    /// What tapping `choice` does here.
    func action(for choice: Choice) -> DataResetAction {
        switch (self, choice) {
        case (.restoreChoice(let url), .deleteThenRestore): return .next(.chooseScope(.replace(url)))
        case (.restoreChoice(let url), _): return .restore(url)
        case (.chooseScope(let intent), .keepDocuments): return .next(.finalConfirmation(intent, keepDocuments: true))
        case (.chooseScope(let intent), _): return .next(.finalConfirmation(intent, keepDocuments: false))
        case (.finalConfirmation(.delete, let keep), _): return .delete(keepDocuments: keep)
        case (.finalConfirmation(.replace(let url), let keep), _): return .deleteThenRestore(url, keepDocuments: keep)
        }
    }

    var title: LocalizedStringKey {
        switch self {
        case .restoreChoice: return "Restore All Data"
        case .chooseScope(.delete): return "Delete All Data?"
        case .chooseScope(.replace): return "Delete All Data, Then Restore?"
        case .finalConfirmation: return "Final Confirmation"
        }
    }

    var message: LocalizedStringKey {
        switch self {
        case .restoreChoice:
            return "Restore only adds what's missing. Records, photos, documents and invoices in this folder that aren't in BarnHub yet are added. Records you already have are kept unchanged, even where the folder's copy differs: for example, it won't add a photo to a horse you already have. Nothing is deleted.\n\nTo replace your data with this folder instead, choose Delete All Data, Then Restore."
        case .chooseScope(.delete):
            return "BarnHub doesn't keep your data on its own or any third-party servers. It lives on your devices and in your own iCloud account, so this deletes it from your iCloud and from every device signed in to it, not just this one.\n\nYou can also delete all saved horse and client documents (PDFs and document photos), or keep them. Keeping them also keeps the horses and clients they belong to. Horses without saved documents (including their profile photos) and feed photos are still deleted."
        case .chooseScope(.replace):
            return "BarnHub doesn't keep your data on its own or any third-party servers. It lives on your devices and in your own iCloud account, so this deletes it from your iCloud and from every device signed in to it, not just this one. Then the folder is restored.\n\nYou can also delete all saved horse and client documents (PDFs and document photos), or keep them. Keeping them also keeps the horses and clients they belong to, and the restore skips the ones that are also in the folder. Horses without saved documents (including their profile photos) and feed photos are still deleted."
        case .finalConfirmation(.delete, keepDocuments: false):
            return "This cannot be undone. Every horse, client, record, transaction, invoice, document and photo will be deleted from your iCloud and all your devices."
        case .finalConfirmation(.delete, keepDocuments: true):
            return "This cannot be undone. Everything except horse and client documents, and the horses and clients they belong to, will be deleted from your iCloud and all your devices."
        case .finalConfirmation(.replace, keepDocuments: false):
            return "This cannot be undone. Every horse, client, record, transaction, invoice, document and photo will be deleted from your iCloud and all your devices, then the folder is restored."
        case .finalConfirmation(.replace, keepDocuments: true):
            return "This cannot be undone. Everything except horse and client documents, and the horses and clients they belong to, will be deleted from your iCloud and all your devices, then the folder is restored."
        }
    }

    static func restoreFailure(_ error: Error) -> (message: String, isError: Bool) {
        if error is CancellationError {
            return (appLocalized("Restore cancelled. Nothing was added.", comment: "Toast after the user cancels Restore All Data"), false)
        }
        if error is DataRestoreService.RestoreError || error is ReplacementRestore.Error {
            return (error.localizedDescription, true)
        }
        return (appLocalized("Restore failed. Nothing was added.", comment: "Toast when Restore All Data fails; everything it added was removed again"), true)
    }
}

extension DataResetStep.Choice {
    var title: LocalizedStringKey {
        switch self {
        case .restoreAndKeep: return "Restore and Keep My Data"
        case .deleteThenRestore: return "Delete All Data, Then Restore"
        case .deleteEverything: return "Delete Everything"
        case .keepDocuments: return "Keep Documents"
        case .confirm: return "Delete All Data"
        }
    }

    var isDestructive: Bool { self != .restoreAndKeep && self != .keepDocuments }
    var isDefault: Bool { self == .restoreAndKeep }
}

enum DataResetAction: Equatable {
    case next(DataResetStep)
    /// Restore into the current data.
    case restore(URL)
    case delete(keepDocuments: Bool)
    case deleteThenRestore(URL, keepDocuments: Bool)
}

private struct DataOperationProgress: View {
    @Environment(DataOperationCoordinator.self) private var jobs

    var body: some View {
        if let title = jobs.title {
            VStack(spacing: 12) {
                Text(jobs.isCancelling ? appLocalized("Cancelling…", comment: "Progress title after tapping Cancel while an export, import or restore stops and undoes its work") : title)
                    .font(.headline)
                ProgressView(value: jobs.progress)
                    .frame(width: 220)
                if let detail = jobs.detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                if jobs.isCancellable {
                    Button("Cancel", role: .cancel) { jobs.cancel() }
                        .disabled(jobs.isCancelling)
                }
            }
            .padding(20)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            .shadow(radius: 8)
        }
    }
}

struct DataOperationStatusView: View {
    @Environment(\.modelContext) private var context
    @Environment(DataOperationCoordinator.self) private var jobs
    @Environment(NotificationService.self) private var notificationService
    @State private var confirmingDiscard = false

    var body: some View {
        VStack(spacing: 16) {
            if jobs.active != nil {
                DataOperationProgress()
            } else if jobs.hasPendingReplacement || jobs.needsDiscardCleanup {
                Text("Replacement Interrupted").font(.headline)
                if jobs.hasPendingReplacement {
                    Text("Resume the replacement using the backup saved on this device.")
                }
                if case .replacementFailure(let failure) = jobs.bulkResult {
                    Text(failure).foregroundStyle(.secondary)
                }
                if jobs.hasPendingReplacement {
                    Button("Resume Replacement") {
                        jobs.startReplacement(context: context, notifications: notificationService)
                    }
                        .buttonStyle(.borderedProminent)
                }
                Button("Discard Pending Backup", role: .destructive) { confirmingDiscard = true }
                    .buttonStyle(.bordered)
                    .confirmationDialog("Discard Pending Backup?", isPresented: $confirmingDiscard, titleVisibility: .visible) {
                        Button("Discard Pending Backup", role: .destructive) {
                            jobs.discardPendingReplacement(context: context, notifications: notificationService)
                        }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("This permanently deletes the local backup copy saved on this device and returns you to BarnHub without finishing the replacement. Data already deleted will stay deleted, and your store may be empty or incomplete.")
                    }
            } else if let result = jobs.bulkResult {
                switch result {
                case .restored(let result):
                    Text("Restore Complete").font(.headline)
                    Text(DataManagementView.restoreSummary(result))
                case .message(let message):
                    Text(message)
                case .replacementFailure(let failure):
                    Text("Restore Didn't Finish").font(.headline)
                    Text(failure)
                }
                Button("OK") { jobs.dismissBulkResult() }.buttonStyle(.borderedProminent)
            }
        }
        .multilineTextAlignment(.center)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
