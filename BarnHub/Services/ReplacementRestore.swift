import CryptoKit
import Foundation
import SwiftData

/// The manifest describes the CSV files and attachments in one complete export.
struct AllDataManifest: Codable {
    static let fileName = "manifest.json"
    private static let maxManifestBytes = 8 * 1024 * 1024

    struct Entry: Codable, Equatable {
        let bytes: Int64
        let sha256: String
        let rows: Int?
    }

    let version: Int
    let timeZone: TimeZone
    let locale: Locale
    let files: [String: Entry]

    /// The files every v1 export has, with the columns each must have. Frozen:
    /// kinds and columns added later are optional, so don't add them here.
    /// Gender, the vet Repeats, Notification Key and Recurrence are also left
    /// out, as older exports lack them and the restore defaults them.
    static let v1Columns: [CSVExportKind: [String]] = [
        .horses: ["ID", "Name", "Breed", "Date of Birth", "Color/Markings", "Weight (lbs)", "Purchase Price", "Stall",
                  "Medical Notes", "Feeding Schedule", "Active", "Photo"],
        .clients: ["ID", "First Name", "Last Name", "Email", "Phone", "Emergency Contact", "Emergency Phone", "Notes", "Active"],
        .transactions: ["ID", "Date", "Type", "Category", "Amount", "Memo", "Client", "Paid", "Client ID"],
        .horseClients: ["ID", "Horse ID", "Client ID"],
        .vetRecords: ["ID", "Date", "Horse", "Vet", "Description", "Cost", "Next Due", "Horse ID"],
        .farrierVisits: ["ID", "Date", "Horse", "Farrier", "Service", "Cost", "Next Due", "Horse ID"],
        .dentistVisits: ["ID", "Date", "Horse", "Dentist", "Service", "Cost", "Next Due", "Horse ID"],
        .weightEntries: ["ID", "Date", "Horse", "Weight (lbs)", "Horse ID"],
        .feedProducts: ["ID", "Name", "Brand", "Default Unit", "Notes", "Photo"],
        .feedPlan: ["ID", "Horse", "Feed Time", "Product", "Brand", "Amount", "Unit", "Assigned To", "Notes", "Horse ID", "Product ID"],
        .reminders: ["ID", "Due Date", "Time", "Title", "Horse", "Repeats", "Completed", "Notes", "Horse ID"],
        .lessons: ["ID", "Date", "Time", "Duration (min)", "Type", "Client", "Horse", "Cost", "Paid", "Repeats", "Next Date",
                   "Notes", "Client ID", "Horse ID"],
        .barnNotes: ["ID", "Date", "Category", "Horse", "Content", "Horse ID"],
        .supplies: ["ID", "Name", "Category", "Quantity", "Unit", "Reorder At", "Last Ordered"],
        .invoices: ["ID", "Created", "Client", "Start Date", "End Date", "Total", "Client ID", "File"],
        .horseDocuments: ["ID", "Created", "Horse", "Title", "Type", "Horse ID", "File"],
        .clientDocuments: ["ID", "Created", "Client", "Title", "Type", "Client ID", "File"],
    ]

    private static var csvNames: Set<String> { Set(CSVExportKind.allCases.map { $0.rawValue + ".csv" }) }
    private static var v1CSVNames: Set<String> { Set(v1Columns.keys.map { $0.rawValue + ".csv" }) }

    static func write(in root: URL, options: CSVOptions) throws {
        var walkError: Error?
        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
        guard let items = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, errorHandler: { _, error in
            walkError = error
            return false
        }) else { throw ReplacementRestore.Error.invalidBundle }
        var files: [String: Entry] = [:]
        for case let url as URL in items {
            let values = try url.resourceValues(forKeys: Set(keys))
            guard values.isSymbolicLink == false else { throw ReplacementRestore.Error.invalidBundle }
            if values.isDirectory == true { continue }
            guard values.isRegularFile == true else { throw ReplacementRestore.Error.invalidBundle }
            // Foundation may expand /var to /private/var while enumerating.
            // The enumerator's depth stays relative to the export directory.
            let path = url.pathComponents.suffix(items.level).joined(separator: "/")
            let isCSV = csvNames.contains(path)
            if !isCSV { try DocumentImport.checkSize(of: url) }
            let rows = try isCSV ? rows(in: url) : nil
            let (bytes, digest) = try fingerprint(url, limit: isCSV ? .max : Int64(DocumentImport.maxFileSize))
            files[path] = Entry(bytes: bytes, sha256: digest, rows: rows)
        }
        if let walkError { throw walkError }
        let manifest = Self(version: 1, timeZone: options.timeZone, locale: options.locale, files: files)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(manifest)
        guard data.count <= maxManifestBytes else { throw ReplacementRestore.Error.invalidBundle }
        try data.write(to: root.appendingPathComponent(fileName), options: .atomic)
    }

    static func load(in root: URL, required: Bool) throws -> (Self, Data)? {
        let url = root.appendingPathComponent(fileName)
        do {
            let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey])
            guard values.isSymbolicLink == false else { throw ReplacementRestore.Error.invalidBundle }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            if required { throw ReplacementRestore.Error.legacyBundle }
            return nil
        }
        let data = try read(url) { handle in
            try handle.read(upToCount: maxManifestBytes + 1) ?? Data()
        }
        guard data.count <= maxManifestBytes,
              let manifest = try? JSONDecoder().decode(Self.self, from: data),
              manifest.version == 1, v1CSVNames.isSubset(of: manifest.files.keys),
              manifest.files.allSatisfy({ path, entry in
                  safePath(path) && entry.bytes >= 0 &&
                  (csvNames.contains(path) ? (entry.rows ?? -1) >= 0 :
                      entry.rows == nil && path.contains("/") && entry.bytes <= Int64(DocumentImport.maxFileSize))
              }) else { throw ReplacementRestore.Error.invalidBundle }
        return (manifest, data)
    }

    /// Checks every listed byte and CSV row against the manifest. When staging,
    /// hash the exact bytes written to the private copy and parse those CSVs.
    func verify(in root: URL, copyingTo destination: URL? = nil, budget: Int64 = .max) throws {
        var remaining = budget
        let ordered = files.keys.sorted()
        for path in ordered {
            guard let entry = files[path], entry.bytes <= remaining else { throw ReplacementRestore.Error.budgetExceeded }
            remaining -= entry.bytes
            let source = try Self.file(path, in: root)
            let target = destination?.appendingPathComponent(path)
            let (bytes, digest) = try Self.fingerprint(source, copy: target, limit: entry.bytes)
            guard bytes == entry.bytes, digest == entry.sha256 else { throw ReplacementRestore.Error.invalidBundle }
        }
        let verified = destination ?? root
        var attachments = Set<String>()
        for kind in CSVExportKind.allCases {
            let name = kind.rawValue + ".csv"
            let url = verified.appendingPathComponent(name)
            guard let entry = files[name] else {
                // A kind added after this export. The restore would read an
                // unlisted file unchecked, so there must be none.
                guard !FileManager.default.fileExists(atPath: url.path) else { throw ReplacementRestore.Error.invalidBundle }
                continue
            }
            let count = try Self.rows(in: url, kind: kind) { attachments.insert($0) }
            guard count == entry.rows else { throw ReplacementRestore.Error.invalidBundle }
        }
        guard attachments == Set(files.keys).subtracting(Self.csvNames) else { throw ReplacementRestore.Error.invalidBundle }
    }

    private static func rows(in url: URL, kind: CSVExportKind? = nil, attachment: ((String) -> Void)? = nil) throws -> Int {
        try FileCoordination.read(url) { resolved in
            var count = 0
            let reader = try CSVReader(url: resolved)
            guard let header = try reader.nextRow(), !reader.lastRowUnterminated else {
                throw ReplacementRestore.Error.invalidBundle
            }
            let columns = DataImportService.columnIndex(header)
            if let kind {
                // ID first, no blank or repeated names, nothing this build
                // would drop, and nothing missing that it can't default.
                let names = Set(columns.keys)
                guard columns["id"] == 0, names.count == header.count,
                      names.isSubset(of: DataImportService.columnIndex(DataExportService.bundleHeader(for: kind)).keys),
                      names.isSuperset(of: DataImportService.columnIndex(Self.v1Columns[kind] ?? ["ID"]).keys) else {
                    throw ReplacementRestore.Error.invalidBundle
                }
            }
            while let fields = try reader.nextRow() {
                try Task.checkCancellation()
                guard !reader.lastRowUnterminated, fields.count == header.count else {
                    throw ReplacementRestore.Error.invalidBundle
                }
                count += 1
                let row = DataImportService.Row(fields: fields, columns: columns, preserveWhitespace: true)
                for column in ["photo", "file"] {
                    if let path = row.text(column) { attachment?(path) }
                }
            }
            return count
        }
    }

    private static func safePath(_ path: String) -> Bool {
        !path.contains("\\") && !path.contains("\0") &&
        path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy {
            !$0.isEmpty && $0 != "." && $0 != ".."
        }
    }

    private static func file(_ path: String, in root: URL) throws -> URL {
        var url = root
        let components = path.split(separator: "/")
        for component in components.dropLast() {
            url.appendPathComponent(String(component), isDirectory: true)
            let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink == false else { throw ReplacementRestore.Error.invalidBundle }
        }
        return url.appendingPathComponent(String(components.last ?? ""))
    }

    private static func fingerprint(_ url: URL, copy: URL? = nil, limit: Int64 = .max) throws -> (Int64, String) {
        let manager = FileManager.default
        let output: FileHandle?
        if let copy {
            try manager.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard !manager.fileExists(atPath: copy.path), manager.createFile(atPath: copy.path, contents: nil) else { throw ReplacementRestore.Error.invalidBundle }
            output = try FileHandle(forWritingTo: copy)
        } else {
            output = nil
        }
        defer { try? output?.close() }

        var bytes: Int64 = 0
        var hash = SHA256()
        try read(url) { handle in
            while let data = try handle.read(upToCount: 256 * 1024), !data.isEmpty {
                try Task.checkCancellation()
                bytes += Int64(data.count)
                guard bytes <= limit else { throw ReplacementRestore.Error.invalidBundle }
                hash.update(data: data)
                try output?.write(contentsOf: data)
            }
        }
        try output?.synchronize()
        return (bytes, hash.finalize().map { String(format: "%02x", $0) }.joined())
    }

    private static func read<T>(_ url: URL, _ body: (FileHandle) throws -> T) throws -> T {
        guard try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else {
            throw ReplacementRestore.Error.invalidBundle
        }
        return try FileCoordination.read(url) { resolved in
            let values = try resolved.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink == false else { throw ReplacementRestore.Error.invalidBundle }
            let handle = try RegularInputFile(url: resolved).handle
            defer { try? handle.close() }
            return try body(handle)
        }
    }
}

/// A durable replay journal. Each attempt removes the partial replacement first
/// and then restores from the same inputs. Only the original document owners and
/// documents are eligible for retention, including when retrying after relaunch.
struct ReplacementRestore: Sendable {
    enum Error: LocalizedError, Equatable {
        case invalidBundle, legacyBundle, budgetExceeded, pending, noPersistentStore

        var errorDescription: String? {
            switch self {
            case .invalidBundle:
                appLocalized("The backup is incomplete or damaged. Choose an intact BarnHub export.", comment: "Backup integrity error")
            case .legacyBundle:
                appLocalized("This backup has no integrity manifest. Use Restore and Keep My Data for older exports.", comment: "Legacy backup cannot replace data")
            case .budgetExceeded:
                appLocalized("This backup exceeds the 2 GB replacement limit. Use Restore and Keep My Data instead.", comment: "Local replacement storage budget exceeded")
            case .pending:
                appLocalized("Finish the interrupted replacement before starting another one.", comment: "A replacement journal is already pending")
            case .noPersistentStore:
                appLocalized("BarnHub could not open its persistent store. Reopen the app to try again.", comment: "Replacement must use the original persistent store")
            }
        }
    }

    enum Checkpoint: Equatable { case deletionSaved, restoreSaved, discardStarted }
    private struct Journal: Codable {
        let version: Int
        let storeURL: URL
        let retention: RecordRemoval.Retention
    }

    static let byteBudget: Int64 = 2 * 1024 * 1024 * 1024
    private static let metadataReserve: Int64 = 16 * 1024 * 1024
    // Detached restore workers wait for startup cleanup before accessing the journal.
    private static let lock = NSLock()
    let directory: URL
    var budget: Int64 = Self.byteBudget
    /// Free bytes on the volume holding a URL, or nil if unknown.
    var availableCapacity: @Sendable (URL) -> Int64? = { url in
        (try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage
    }

    static var deviceLocal: Self {
        Self(directory: URL.applicationSupportDirectory.appendingPathComponent("BarnHubReplacement", isDirectory: true))
    }

    private var staging: URL { directory.appendingPathComponent("staging", isDirectory: true) }
    private var pending: URL { directory.appendingPathComponent("pending", isDirectory: true) }
    private var discarding: URL { directory.appendingPathComponent("discarding", isDirectory: true) }
    var hasPending: Bool { FileManager.default.fileExists(atPath: pending.path) }
    var needsDiscardCleanup: Bool { FileManager.default.fileExists(atPath: discarding.path) }

    func purgeStaging() {
        guard Self.lock.try() else { return }
        defer { Self.lock.unlock() }
        try? FileManager.default.removeItem(at: staging)
    }

    func discardPending(checkpoint: ((Checkpoint) throws -> Void)? = nil) throws {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        let manager = FileManager.default
        if hasPending {
            // Commit the discard before deleting any files. A crash or cleanup
            // error leaves a retryable discard and no resumable replacement.
            try manager.moveItem(at: pending, to: discarding)
            try checkpoint?(.discardStarted)
        }
        for folder in [staging, discarding] {
            do {
                try manager.removeItem(at: folder)
            } catch CocoaError.fileNoSuchFile {
                continue
            }
        }
    }

    func replace(from folder: URL, in container: ModelContainer, keepDocuments: Bool,
                 progress: CSVProgressHandler?, step: CSVStepHandler?,
                 checkpoint: ((Checkpoint) throws -> Void)? = nil) throws -> DataRestoreService.Result {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        guard !hasPending, !needsDiscardCleanup else { throw Error.pending }
        let storeURL = try persistentURL(in: container)
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        var localDirectory = directory
        var attributes = URLResourceValues()
        attributes.isExcludedFromBackup = true
        try localDirectory.setResourceValues(attributes)

        if manager.fileExists(atPath: staging.path) { try manager.removeItem(at: staging) }
        let source = try DataRestoreService.exportRoot(for: folder)
        guard let (manifest, data) = try AllDataManifest.load(in: source, required: true) else { throw Error.legacyBundle }
        let bundle = staging.appendingPathComponent("bundle", isDirectory: true)
        try manager.createDirectory(at: bundle, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: staging) }
        guard budget >= Self.metadataReserve else { throw Error.budgetExceeded }
        try manifest.verify(in: source, copyingTo: bundle, budget: budget - Self.metadataReserve)
        let options = CSVOptions(timeZone: manifest.timeZone, locale: manifest.locale)
        try DataRestoreService.validateReplacement(in: bundle, options: options)
        // The replay writes another copy of the backup into the store, so
        // don't delete anything without room for it. Zero can mean unknown.
        let restoredBytes = manifest.files.values.reduce(0) { $0 + $1.bytes }
        if let free = availableCapacity(directory), free > 0, free < restoredBytes {
            throw CocoaError(.fileWriteOutOfSpace)
        }
        try data.write(to: bundle.appendingPathComponent(AllDataManifest.fileName), options: .atomic)
        let journal = Journal(version: 1, storeURL: storeURL, retention: try RecordRemoval.retention(in: container, keepDocuments: keepDocuments))
        let journalData = try JSONEncoder().encode(journal)
        // The reserve covers the manifest, journal and atomic metadata writes.
        guard Int64(journalData.count) <= Self.metadataReserve / 2 else { throw Error.budgetExceeded }
        try journalData.write(to: staging.appendingPathComponent("journal.json"), options: .atomic)
        // One same-directory rename publishes all inputs before the first save.
        try manager.moveItem(at: staging, to: pending)
        return try replay(in: container, progress: progress, step: step, checkpoint: checkpoint, verified: manifest)
    }

    func resume(in container: ModelContainer, progress: CSVProgressHandler? = nil, step: CSVStepHandler? = nil,
                checkpoint: ((Checkpoint) throws -> Void)? = nil) throws -> DataRestoreService.Result {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        return try replay(in: container, progress: progress, step: step, checkpoint: checkpoint)
    }

    private func persistentURL(in container: ModelContainer) throws -> URL {
        guard let config = container.configurations.first, !config.isStoredInMemoryOnly else { throw Error.noPersistentStore }
        return config.url
    }

    private func replay(in container: ModelContainer, progress: CSVProgressHandler?, step: CSVStepHandler?,
                        checkpoint: ((Checkpoint) throws -> Void)?, verified: AllDataManifest? = nil) throws -> DataRestoreService.Result {
        let journal = try JSONDecoder().decode(Journal.self, from: Data(contentsOf: pending.appendingPathComponent("journal.json")))
        let storeURL = try persistentURL(in: container)
        guard journal.version == 1, journal.storeURL == storeURL else { throw Error.noPersistentStore }
        let bundle = pending.appendingPathComponent("bundle", isDirectory: true)
        let manifest: AllDataManifest
        if let verified {
            manifest = verified
        } else {
            guard let (loaded, _) = try AllDataManifest.load(in: bundle, required: true) else { throw Error.invalidBundle }
            guard budget >= Self.metadataReserve else { throw Error.budgetExceeded }
            try loaded.verify(in: bundle, budget: budget - Self.metadataReserve)
            manifest = loaded
        }
        let retention = try journal.retention.resolved(in: container)
        try RecordRemoval.deleteAllData(in: container, retaining: retention, progress: { progress?($0 / 2) },
                                        afterSave: { try checkpoint?(.deletionSaved) })
        let options = CSVOptions(timeZone: manifest.timeZone, locale: manifest.locale)
        let restorer = DataRestoreService.Restorer(root: bundle, container: container, options: options, replacement: true,
                                                   afterSave: { try checkpoint?(.restoreSaved) })
        let result = try restorer.run(progress: { progress?(0.5 + $0 / 2) }, step: step)
        guard result.filesMissing == 0 else { throw Error.invalidBundle }
        // Commit completion with a rename before deleting files. A crash during
        // cleanup can leave staging behind, but can never restart a finished run.
        let manager = FileManager.default
        try manager.moveItem(at: pending, to: staging)
        try? manager.removeItem(at: staging)
        return result
    }
}

extension CSVDataActor {
    func replaceAllData(from folder: URL?, recovery: ReplacementRestore, keepDocuments: Bool,
                        progress: CSVProgressHandler?, step: CSVStepHandler?) throws -> DataRestoreService.Result {
        if let folder {
            let scoped = folder.startAccessingSecurityScopedResource()
            defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
            return try recovery.replace(from: folder, in: modelContainer, keepDocuments: keepDocuments, progress: progress, step: step)
        }
        return try recovery.resume(in: modelContainer, progress: progress, step: step)
    }
}
