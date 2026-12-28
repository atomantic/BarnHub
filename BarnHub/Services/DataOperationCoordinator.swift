import Foundation
import SwiftData

/// A single app-owned job slot shared by every Data screen and replacement recovery.
@MainActor @Observable
final class DataOperationCoordinator {
    enum Operation {
        case export, importCSV, restore, delete, replacement
    }

    enum BulkResult {
        case restored(DataRestoreService.Result)
        case message(String)
        case replacementFailure(String)
    }

    struct Notice: Identifiable {
        let id = UUID()
        let message: String
        let isError: Bool
    }

    private let recovery: ReplacementRestore
    private(set) var active: Operation?
    private var generation: UUID?
    private(set) var hasPendingReplacement: Bool
    private(set) var needsDiscardCleanup: Bool
    private(set) var bulkResult: BulkResult?
    private(set) var importResult: DataImportService.ImportResult?
    private(set) var exportFile: SharedFile?
    private(set) var notice: Notice?
    /// The service paused for an active or pending replacement. It stays paused while the
    /// journal is pending, since the store may be only partly replaced.
    private var suspendedForReplacement: NotificationService?

    var canStart: Bool {
        active == nil && !blocksEditing && importResult == nil && exportFile == nil && notice == nil
    }

    /// Both scenes show the same progress and completion until a bulk change is acknowledged.
    var blocksEditing: Bool {
        active == .restore || active == .delete || active == .replacement || hasPendingReplacement || needsDiscardCleanup || bulkResult != nil
    }

    func dismissExport() {
        exportFile = nil
    }

    private func purgeTemporaryData() {
        ShareTempFiles.purgeAll()
        PhotoDecodeCache.shared.removeAll()
        RecentLogBuffer.shared.removeAll()
    }

    func dismissImport() { importResult = nil }
    func dismissNotice(_ id: UUID) {
        if notice?.id == id { notice = nil }
    }

    private func notify(_ message: String, isError: Bool = false) {
        notice = Notice(message: message, isError: isError)
    }

    init(recovery: ReplacementRestore) {
        self.recovery = recovery
        hasPendingReplacement = recovery.hasPending
        needsDiscardCleanup = recovery.needsDiscardCleanup
    }

    func startReplacement(from folder: URL? = nil, keepDocuments: Bool = false, context: ModelContext,
                          notifications: NotificationService? = nil) {
        let canResume = folder == nil && hasPendingReplacement && !needsDiscardCleanup && active == nil
        guard canResume || (folder != nil && canStart) else { return }
        bulkResult = nil
        let container = context.container
        do {
            guard container.configurations.first?.isStoredInMemoryOnly == false else {
                throw ReplacementRestore.Error.noPersistentStore
            }
            if folder != nil, context.hasChanges { try context.save() }
        } catch {
            bulkResult = .replacementFailure(error.localizedDescription)
            return
        }

        let recovery = self.recovery
        // A resume after a failure is still paused from the first attempt.
        if suspendedForReplacement == nil, let notifications {
            notifications.beginBulkStoreOperation()
            suspendedForReplacement = notifications
        }
        run(.replacement, title: appLocalized("Restoring…", comment: "Restore All Data progress title"), isCancellable: false) { progress, step in
            let actor = CSVDataActor(modelContainer: container)
            return try await actor.replaceAllData(from: folder, recovery: recovery, keepDocuments: keepDocuments,
                                                  progress: progress, step: step)
        } onSuccess: { result in
            self.hasPendingReplacement = false
            self.needsDiscardCleanup = false
            self.bulkResult = .restored(result)
            self.purgeTemporaryData()
            (notifications ?? self.suspendedForReplacement)?.cancelAllNotifications()
            NotificationCenter.default.post(name: .barnHubModelContextDidSave, object: context)
            self.resumeReplacementNotifications()
        } onFailure: { error in
            self.hasPendingReplacement = recovery.hasPending
            self.needsDiscardCleanup = recovery.needsDiscardCleanup
            let details = error as NSError
            BarnHubLogger.error("Replacement restore failed domain=\(details.domain) code=\(details.code)")
            if (error as? CocoaError)?.code == .fileWriteOutOfSpace {
                self.bulkResult = .replacementFailure(appLocalized("Free some storage, then try again.", comment: "Replacement restore ran out of disk space"))
            } else {
                self.bulkResult = .replacementFailure(error.localizedDescription)
            }
            if !self.hasPendingReplacement && !self.needsDiscardCleanup { self.resumeReplacementNotifications() }
        }
    }

    @discardableResult
    func discardPendingReplacement(context: ModelContext,
                                   notifications: NotificationService? = nil) -> Task<Void, Never>? {
        guard active == nil, hasPendingReplacement || needsDiscardCleanup else { return nil }
        bulkResult = nil
        let recovery = self.recovery
        return run(.replacement, title: appLocalized("Deleting…", comment: "Delete All Data progress title"), isCancellable: false) { _, _ in
            try recovery.discardPending()
        } onSuccess: { _ in
            self.hasPendingReplacement = false
            self.needsDiscardCleanup = false
            self.purgeTemporaryData()
            (notifications ?? self.suspendedForReplacement)?.cancelAllNotifications()
            self.dismissBulkResult()
            NotificationCenter.default.post(name: .barnHubModelContextDidSave, object: context)
            self.resumeReplacementNotifications()
        } onFailure: { error in
            self.hasPendingReplacement = recovery.hasPending
            self.needsDiscardCleanup = recovery.needsDiscardCleanup
            BarnHubLogger.error("Discard pending replacement failed \(BarnHubLogger.errorSummary(error))")
            self.bulkResult = .replacementFailure(error.localizedDescription)
            if !self.hasPendingReplacement && !self.needsDiscardCleanup { self.resumeReplacementNotifications() }
        }
    }

    private func resumeReplacementNotifications() {
        suspendedForReplacement?.endBulkStoreOperation()
        suspendedForReplacement = nil
    }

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

    @discardableResult
    private func run<T: Sendable>(
        _ operation: Operation,
        title: String,
        isCancellable: Bool = true,
        suspending notifications: NotificationService? = nil,
        work: @escaping @Sendable (@escaping CSVProgressHandler, @escaping CSVStepHandler) async throws -> T,
        onSuccess: @escaping (T) -> Void,
        onFailure: @escaping (Error) -> Void
    ) -> Task<Void, Never>? {
        guard active == nil, canStart || (operation == .replacement && (hasPendingReplacement || needsDiscardCleanup)) else { return nil }
        active = operation
        let generation = UUID()
        self.generation = generation
        self.title = title
        detail = nil
        progress = 0
        isCancelling = false
        self.isCancellable = isCancellable
        notifications?.beginBulkStoreOperation()
        let report: CSVProgressHandler = { [weak self] value in
            Task { @MainActor in
                guard let self, self.generation == generation else { return }
                self.progress = value
            }
        }
        let step: CSVStepHandler = { [weak self] index, count, kind in
            Task { @MainActor in
                guard let self, self.generation == generation else { return }
                // The file name is one value, so the key matches the catalog's "Step %lld of %lld: %@".
                self.detail = appLocalized("Step \(index) of \(count): \(kind.rawValue + ".csv")",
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
            self.generation = nil
            self.active = nil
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
        return task
    }

    func cancel() {
        guard let task, isCancellable, !isCancelling else { return }
        isCancelling = true
        task.cancel()
    }

    @discardableResult
    func export(_ type: ExportDataType, container: ModelContainer) -> Task<Void, Never>? {
        guard canStart else { return nil }
        let options = CSVOptions()
        let title = appLocalized("Exporting…", comment: "CSV export progress title")
        if type == .all {
            // Writes into its own tmp/BarnHubShare/<UUID>/BarnHub Export/ folder,
            // which it deletes itself on failure or cancel.
            return run(.export, title: title) { progress, step in
                let actor = CSVDataActor(modelContainer: container)
                return Optional(try await actor.exportAllData(options: options, progress: progress, step: step))
            } onSuccess: { self.showExport($0, type) } onFailure: { self.exportFailed($0, shareFolder: nil) }
        }

        // Each single-file export gets its own tmp/BarnHubShare/<UUID>/ folder,
        // deleted when the share sheet closes (or at the next launch).
        let shareFolder: URL
        do {
            shareFolder = try ShareTempFiles.makeShareFolder()
        } catch {
            BarnHubLogger.error("Failed to create export directory \(BarnHubLogger.errorSummary(error))")
            notify(appLocalized("Export failed"), isError: true)
            return nil
        }
        return run(.export, title: title) { progress, _ in
            let actor = CSVDataActor(modelContainer: container)
            let urls = try await actor.export(type.kinds, to: shareFolder, filePrefix: "barnhub_", options: options, progress: progress)
            return urls.first
        } onSuccess: { url in
            if url == nil { ShareTempFiles.discardShareFolder(shareFolder) }
            self.showExport(url, type)
        } onFailure: { self.exportFailed($0, shareFolder: shareFolder) }
    }

    private func showExport(_ url: URL?, _ type: ExportDataType) {
        guard let url else {
            notify(appLocalized("Export failed"), isError: true)
            return
        }
        exportFile = SharedFile(url: url)
        BarnHubLogger.success("Exported \(type.label) files=\(type.kinds.count)")
    }

    private func exportFailed(_ error: Error, shareFolder: URL?) {
        if let shareFolder { ShareTempFiles.discardShareFolder(shareFolder) }
        if error is CancellationError {
            notify(appLocalized("Export cancelled", comment: "Toast after the user cancels a CSV export"))
        } else {
            BarnHubLogger.error("Export failed \(BarnHubLogger.errorSummary(error))")
            notify(appLocalized("Export failed"), isError: true)
        }
    }

    func importCSV(_ type: ImportDataType, from url: URL, context modelContext: ModelContext,
                   notifications: NotificationService? = nil) {
        guard canStart else { return }
        let container = modelContext.container
        let options = CSVOptions()
        run(.importCSV, title: appLocalized("Importing…", comment: "CSV import progress title"),
            suspending: notifications) { progress, _ in
            // A picked file is security scoped on iOS and in the Mac sandbox;
            // otherwise reading still works or reports a real error.
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let actor = CSVDataActor(modelContainer: container)
            return try await actor.importCSV(type, from: url, options: options, progress: progress)
        } onSuccess: { result in
            self.importResult = result
            if result.imported > 0 {
                NotificationCenter.default.post(name: .barnHubModelContextDidSave, object: modelContext)
            }
        } onFailure: { error in
            // A mid-file failure keeps the batches saved before it, so refresh derived state too.
            NotificationCenter.default.post(name: .barnHubModelContextDidSave, object: modelContext)
            if error is CocoaError {
                self.notify(appLocalized("Could not read file"), isError: true)
            } else {
                self.notify(appLocalized("Import failed: \(error.localizedDescription)", comment: "Import error"), isError: true)
            }
        }
    }

    @discardableResult
    func restore(from url: URL, context modelContext: ModelContext,
                 notifications: NotificationService? = nil) -> Task<Void, Never>? {
        let container = modelContext.container
        let options = CSVOptions()
        return run(.restore, title: appLocalized("Restoring…", comment: "Restore All Data progress title"),
                   suspending: notifications) { progress, step in
            // A picked folder is security scoped on iOS and in the Mac sandbox;
            // otherwise reading still works or reports a real error.
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let actor = CSVDataActor(modelContainer: container)
            return try await actor.restoreAllData(from: url, options: options, progress: progress, step: step)
        } onSuccess: { result in
            self.bulkResult = .restored(result)
            // Same hook as a save on the main context, so reminders get scheduled.
            NotificationCenter.default.post(name: .barnHubModelContextDidSave, object: modelContext)
        } onFailure: { error in
            let failure = DataResetStep.restoreFailure(error)
            self.bulkResult = .message(failure.message)
        }
    }

    func deleteAllData(keepDocuments: Bool, context modelContext: ModelContext,
                       notifications: NotificationService? = nil) {
        let container = modelContext.container
        run(.delete, title: appLocalized("Deleting…", comment: "Delete All Data progress title"), isCancellable: false,
            suspending: notifications) { progress, _ in
            let actor = CSVDataActor(modelContainer: container)
            try await actor.deleteAllData(keepDocuments: keepDocuments, progress: progress)
        } onSuccess: {
            self.purgeTemporaryData()
            notifications?.cancelAllNotifications()
            // Same hook as a save on the main context, so derived state re-syncs.
            NotificationCenter.default.post(name: .barnHubModelContextDidSave, object: modelContext)
            self.bulkResult = .message(appLocalized("All data deleted"))
        } onFailure: { error in
            BarnHubLogger.error("Failed to delete all data \(BarnHubLogger.errorSummary(error))")
            self.bulkResult = .message(appLocalized("Failed to delete data"))
        }
    }

    func dismissBulkResult() {
        bulkResult = nil
    }
}

enum ExportDataType {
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
