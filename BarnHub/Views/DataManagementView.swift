import SwiftUI
import SwiftData
import UniformTypeIdentifiers

struct DataManagementView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(ReplacementRestoreJob.self) private var replacement
    @Environment(NotificationService.self) private var notificationService
    @State private var toast = ToastState()
    @State private var showExportSheet = false
    @State private var showImportPicker = false
    @State private var exportURL: URL?
    @State private var importType: ImportDataType?
    @State private var showImportConfirmation = false
    @State private var pendingImportURL: URL?
    @State private var importResult: DataImportService.ImportResult?
    @State private var showImportResult = false
    /// The Delete All Data / Restore All Data dialog on screen, if any (#76).
    @State private var resetStep: DataResetStep?
    /// The picker is choosing an All Data folder to restore, not a CSV file.
    @State private var pickingFolder = false
    @State private var restoreResult: DataRestoreService.Result?
    @State private var showRestoreResult = false
    @State private var csvJob = CSVJob()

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
                        .tint(.barnGreen)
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
                        .tint(.barnGreen)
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
        .disabled(csvJob.title != nil)
        .overlay { csvProgressOverlay }
        #if os(macOS)
        .navigationTitle("Data")  // matches its Settings tab
        #else
        .navigationTitle("Import / Export")
        #endif
        .inlineNavTitle()
        .toast(toast)
        .sheet(isPresented: $showExportSheet, onDismiss: {
            ShareTempFiles.cleanUp(exportURL)
            exportURL = nil
        }) {
            if let url = exportURL {
                ShareSheet(items: [url])
            }
        }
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
        .overlay {
            ConfirmationDialog(
                isPresented: $showImportConfirmation,
                title: importType?.importTitle ?? "Import",
                message: "This will add new records from the CSV file. Existing data will not be modified or removed.",
                confirmTitle: "Import",
                onConfirm: performImport
            )
        }
        .overlay { resetDialog }
        .alert(importResult?.cancelled == true ? Text("Import Cancelled") : Text("Import Complete"), isPresented: $showImportResult) {
            Button("OK") {}
        } message: {
            if let r = importResult {
                Text(importSummary(r))
            }
        }
        .alert("Restore Complete", isPresented: $showRestoreResult) {
            Button("OK") {}
        } message: {
            if let r = restoreResult {
                Text(Self.restoreSummary(r))
            }
        }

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
            replacement.start(from: url, keepDocuments: keepDocuments, context: modelContext,
                              notifications: notificationService)
        }
    }

    // MARK: - CSV Progress

    @ViewBuilder
    private var csvProgressOverlay: some View {
        if let title = csvJob.title {
            VStack(spacing: 12) {
                Text(csvJob.isCancelling ? appLocalized("Cancelling…", comment: "Progress title after tapping Cancel while an export, import or restore stops and undoes its work") : title)
                    .font(.headline)
                ProgressView(value: csvJob.progress)
                    .frame(width: 220)
                if let detail = csvJob.detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                if csvJob.isCancellable {
                    Button("Cancel", role: .cancel) { csvJob.cancel() }
                        .disabled(csvJob.isCancelling)
                }
            }
            .padding(20)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            .shadow(radius: 8)
        }
    }

    // MARK: - Export

    private func exportData(_ type: ExportDataType) {
        // The export reads the store from a background context, so flush pending edits first.
        guard modelContext.prepareForEdit(reportingTo: toast) else { return }
        let container = modelContext.container
        let options = CSVOptions()
        let title = appLocalized("Exporting…", comment: "CSV export progress title")
        if type == .all {
            // Writes into its own tmp/BarnHubShare/<UUID>/BarnHub Export/ folder,
            // which it deletes itself on failure or cancel.
            csvJob.run(title: title) { progress, step in
                let actor = CSVDataActor(modelContainer: container)
                return Optional(try await actor.exportAllData(options: options, progress: progress, step: step))
            } onSuccess: { showExport($0, type) } onFailure: { exportFailed($0, shareFolder: nil) }
            return
        }

        // Each single-file export gets its own tmp/BarnHubShare/<UUID>/ folder,
        // deleted when the share sheet closes (or at the next launch).
        let shareFolder: URL
        do {
            shareFolder = try ShareTempFiles.makeShareFolder()
        } catch {
            BarnHubLogger.error("Failed to create export directory error=\(error.localizedDescription)")
            toast.show(appLocalized("Export failed"), isError: true)
            return
        }
        csvJob.run(title: title) { progress, _ in
            let actor = CSVDataActor(modelContainer: container)
            let urls = try await actor.export(type.kinds, to: shareFolder, filePrefix: "barnhub_", options: options, progress: progress)
            return urls.first
        } onSuccess: { url in
            if url == nil { ShareTempFiles.discardShareFolder(shareFolder) }
            showExport(url, type)
        } onFailure: { exportFailed($0, shareFolder: shareFolder) }
    }

    private func showExport(_ url: URL?, _ type: ExportDataType) {
        guard let url else {
            toast.show(appLocalized("Export failed"), isError: true)
            return
        }
        ShareTempFiles.cleanUp(exportURL)
        exportURL = url
        showExportSheet = true
        BarnHubLogger.success("Exported \(type.label) files=\(type.kinds.count)")
    }

    private func exportFailed(_ error: Error, shareFolder: URL?) {
        if let shareFolder { ShareTempFiles.discardShareFolder(shareFolder) }
        if error is CancellationError {
            toast.show(appLocalized("Export cancelled", comment: "Toast after the user cancels a CSV export"))
        } else {
            BarnHubLogger.error("Export failed error=\(error.localizedDescription)")
            toast.show(appLocalized("Export failed"), isError: true)
        }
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

        guard url.startAccessingSecurityScopedResource() else {
            toast.show(appLocalized("Cannot access file"), isError: true)
            return
        }

        let container = modelContext.container
        let options = CSVOptions()
        csvJob.run(title: appLocalized("Importing…", comment: "CSV import progress title"),
                   suspending: notificationService) { progress, _ in
            defer { url.stopAccessingSecurityScopedResource() }
            let actor = CSVDataActor(modelContainer: container)
            return try await actor.importCSV(type, from: url, options: options, progress: progress)
        } onSuccess: { result in
            importResult = result
            showImportResult = true
        } onFailure: { error in
            if error is CocoaError {
                toast.show(appLocalized("Could not read file"), isError: true)
            } else {
                toast.show(appLocalized("Import failed: \(error.localizedDescription)", comment: "Import error"), isError: true)
            }
        }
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
        guard modelContext.prepareForEdit(reportingTo: toast) else { return }
        let container = modelContext.container
        let options = CSVOptions()
        csvJob.run(title: appLocalized("Restoring…", comment: "Restore All Data progress title"),
                   suspending: notificationService) { progress, step in
            // A picked folder is security scoped on iOS and in the Mac sandbox;
            // otherwise reading still works or reports a real error.
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let actor = CSVDataActor(modelContainer: container)
            return try await actor.restoreAllData(from: url, options: options, progress: progress, step: step)
        } onSuccess: { result in
            restoreResult = result
            showRestoreResult = true
            // Same hook as a save on the main context, so reminders get scheduled.
            NotificationCenter.default.post(name: .barnHubModelContextDidSave, object: modelContext)
        } onFailure: { error in
            let failure = DataResetStep.restoreFailure(error)
            toast.show(failure.message, isError: failure.isError)
        }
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
        guard modelContext.prepareForEdit(reportingTo: toast) else { return }
        let container = modelContext.container
        csvJob.run(title: appLocalized("Deleting…", comment: "Delete All Data progress title"), isCancellable: false,
                   suspending: notificationService) { progress, _ in
            let actor = CSVDataActor(modelContainer: container)
            try await actor.deleteAllData(keepDocuments: keepDocuments, progress: progress)
        } onSuccess: {
            notificationService.cancelAllNotifications()
            // Same hook as a save on the main context, so derived state re-syncs.
            NotificationCenter.default.post(name: .barnHubModelContextDidSave, object: modelContext)
            toast.show(appLocalized("All data deleted"))
        } onFailure: { error in
            BarnHubLogger.error("Failed to delete all data error=\(error.localizedDescription)")
            toast.show(appLocalized("Failed to delete data"), isError: true)
        }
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

private enum ExportDataType {
    case horses, clients, transactions, all
    var kinds: [CSVExportKind] {
        switch self {
        case .horses: return [.horses]
        case .clients: return [.clients]
        case .transactions: return [.transactions]
        case .all: return CSVExportKind.allCases
        }
    }
    var label: String {
        switch self {
        case .horses: return "horses"
        case .clients: return "clients"
        case .transactions: return "transactions"
        case .all: return "all data"
        }
    }
}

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


/// A CSV import, export or restore, or Delete All Data, running off the main
/// actor with progress and (except for Delete All Data) cancel.
@MainActor
@Observable
private final class CSVJob {
    /// Non-nil while a job runs; shown above the progress bar.
    private(set) var title: String?
    /// Which file an export is writing, shown below the bar.
    private(set) var detail: String?
    private(set) var progress: Double = 0
    /// Cancel was tapped; the job is stopping (a restore undoes what it added).
    private(set) var isCancelling = false
    /// The overlay offers Cancel. Delete All Data doesn't: its saved deletes can't be undone.
    private(set) var isCancellable = true
    private var task: Task<Void, Never>?

    /// `suspending` is paused for as long as the job runs, until after its
    /// callback. A refused start never pauses it.
    func run<T: Sendable>(
        title: String,
        isCancellable: Bool = true,
        suspending notifications: NotificationService? = nil,
        work: @escaping @Sendable (@escaping CSVProgressHandler, @escaping CSVStepHandler) async throws -> T,
        onSuccess: @escaping (T) -> Void,
        onFailure: @escaping (Error) -> Void
    ) {
        guard task == nil else { return }
        self.title = title
        detail = nil
        progress = 0
        isCancelling = false
        self.isCancellable = isCancellable
        notifications?.beginBulkStoreOperation()
        let report: CSVProgressHandler = { [weak self] value in
            Task { @MainActor in self?.progress = value }
        }
        let step: CSVStepHandler = { [weak self] index, count, kind in
            Task { @MainActor in
                guard self?.title != nil else { return }
                // The file name is one value, so the key matches the catalog's "Step %lld of %lld: %@".
                self?.detail = appLocalized("Step \(index) of \(count): \(kind.rawValue + ".csv")",
                                            comment: "Export or restore progress: which file is being written or read, e.g. Step 3 of 17: transactions.csv")
            }
        }
        task = Task {
            // Detached so the @ModelActor is created, and runs, off the main thread.
            let worker = Task.detached(priority: .userInitiated) { try await work(report, step) }
            let outcome: Swift.Result<T, Error>
            do {
                outcome = .success(try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: {
                    worker.cancel()
                })
            } catch {
                outcome = .failure(error)
            }
            self.title = nil
            self.detail = nil
            self.isCancelling = false
            self.task = nil
            switch outcome {
            case .success(let value): onSuccess(value)
            case .failure(let error): onFailure(error)
            }
            notifications?.endBulkStoreOperation()
        }
    }

    func cancel() {
        guard let task, isCancellable, !isCancelling else { return }
        isCancelling = true
        task.cancel()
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


/// Shared by the main window and macOS Settings so recovery blocks editing
/// from either entry point while the journal is pending.
@MainActor @Observable
final class ReplacementRestoreJob {
    private let recovery: ReplacementRestore
    fileprivate let job = CSVJob()
    private(set) var pending: Bool
    private(set) var failure: String?
    private(set) var result: DataRestoreService.Result?
    /// The service paused for this replacement. It stays paused while the
    /// journal is pending, since the store may be only partly replaced.
    private var suspended: NotificationService?

    init(recovery: ReplacementRestore) {
        self.recovery = recovery
        pending = recovery.hasPending
    }

    var isVisible: Bool { pending || job.title != nil || failure != nil || result != nil }

    func start(from folder: URL? = nil, keepDocuments: Bool = false, context: ModelContext,
               notifications: NotificationService) {
        guard job.title == nil else { return }
        failure = nil
        let container = context.container
        do {
            guard container.configurations.first?.isStoredInMemoryOnly == false else {
                throw ReplacementRestore.Error.noPersistentStore
            }
            if folder != nil, context.hasChanges { try context.save() }
        } catch {
            failure = error.localizedDescription
            return
        }

        let recovery = self.recovery
        // A resume after a failure is still paused from the first attempt.
        if suspended == nil {
            notifications.beginBulkStoreOperation()
            suspended = notifications
        }
        job.run(title: appLocalized("Restoring…", comment: "Restore All Data progress title"), isCancellable: false) { progress, step in
            let actor = CSVDataActor(modelContainer: container)
            return try await actor.replaceAllData(from: folder, recovery: recovery, keepDocuments: keepDocuments,
                                                  progress: progress, step: step)
        } onSuccess: { result in
            self.pending = false
            self.result = result
            notifications.cancelAllNotifications()
            NotificationCenter.default.post(name: .barnHubModelContextDidSave, object: context)
            self.resumeNotifications()
        } onFailure: { error in
            self.pending = recovery.hasPending
            let details = error as NSError
            BarnHubLogger.error("Replacement restore failed domain=\(details.domain) code=\(details.code)")
            if (error as? CocoaError)?.code == .fileWriteOutOfSpace {
                self.failure = appLocalized("Free some storage, then try again.", comment: "Replacement restore ran out of disk space")
            } else {
                self.failure = error.localizedDescription
            }
            if !self.pending { self.resumeNotifications() }
        }
    }

    private func resumeNotifications() {
        suspended?.endBulkStoreOperation()
        suspended = nil
    }

    func dismiss() {
        failure = nil
        result = nil
    }
}

struct ReplacementRecoveryView: View {
    @Environment(\.modelContext) private var context
    @Environment(ReplacementRestoreJob.self) private var replacement
    @Environment(NotificationService.self) private var notificationService

    var body: some View {
        VStack(spacing: 16) {
            if let title = replacement.job.title {
                Text(title).font(.headline)
                if let detail = replacement.job.detail {
                    ProgressView(value: replacement.job.progress) { Text(detail) }
                        .frame(maxWidth: 320)
                } else {
                    ProgressView()
                }
            } else if replacement.pending {
                Text("Replacement Interrupted").font(.headline)
                Text("Resume the replacement using the backup saved on this device.")
                if let failure = replacement.failure { Text(failure).foregroundStyle(.secondary) }
                Button("Resume Replacement") {
                    replacement.start(context: context, notifications: notificationService)
                }
                    .buttonStyle(.borderedProminent)
            } else {
                if let result = replacement.result {
                    Text("Restore Complete").font(.headline)
                    Text(DataManagementView.restoreSummary(result))
                } else if let failure = replacement.failure {
                    Text("Restore Didn't Finish").font(.headline)
                    Text(failure)
                }
                Button("OK") { replacement.dismiss() }.buttonStyle(.borderedProminent)
            }
        }
        .multilineTextAlignment(.center)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
