import XCTest
import SwiftData
@testable import BarnHub

/// The Delete All Data and Restore All Data dialog steps (#76).
final class DataResetStepTests: XCTestCase {
    private let folder = URL(fileURLWithPath: "/tmp/BarnHub Export", isDirectory: true)

    func test_deleteAllData_asksScopeThenFinalConfirmation() {
        let first = DataResetStep.chooseScope(.delete)
        XCTAssertEqual(first.choices, [.deleteEverything, .keepDocuments])
        XCTAssertEqual(first.action(for: .deleteEverything), .next(.finalConfirmation(.delete, keepDocuments: false)))
        XCTAssertEqual(first.action(for: .keepDocuments), .next(.finalConfirmation(.delete, keepDocuments: true)))

        for keep in [false, true] {
            let final = DataResetStep.finalConfirmation(.delete, keepDocuments: keep)
            XCTAssertEqual(final.choices, [.confirm])
            XCTAssertEqual(final.action(for: .confirm), .delete(keepDocuments: keep))
        }
    }

    func test_restore_offersKeepOrDeleteFirst() {
        let choice = DataResetStep.restoreChoice(folder)
        XCTAssertEqual(choice.choices, [.restoreAndKeep, .deleteThenRestore])
        XCTAssertEqual(choice.action(for: .restoreAndKeep), .restore(folder))
        XCTAssertEqual(choice.action(for: .deleteThenRestore), .next(.chooseScope(.replace(folder))))
        XCTAssertTrue(DataResetStep.Choice.restoreAndKeep.isDefault)
        XCTAssertFalse(DataResetStep.Choice.restoreAndKeep.isDestructive)
        XCTAssertTrue(DataResetStep.Choice.deleteThenRestore.isDestructive)
    }

    func test_deleteThenRestore_reusesTheDeleteStepsThenRestores() {
        let scope = DataResetStep.chooseScope(.replace(folder))
        XCTAssertEqual(scope.choices, [.deleteEverything, .keepDocuments])
        XCTAssertEqual(scope.action(for: .deleteEverything), .next(.finalConfirmation(.replace(folder), keepDocuments: false)))
        XCTAssertEqual(scope.action(for: .keepDocuments), .next(.finalConfirmation(.replace(folder), keepDocuments: true)))

        for keep in [false, true] {
            let final = DataResetStep.finalConfirmation(.replace(folder), keepDocuments: keep)
            XCTAssertEqual(final.choices, [.deleteThenRestore])
            XCTAssertEqual(final.action(for: .deleteThenRestore), .deleteThenRestore(folder, keepDocuments: keep))
        }
    }

    func test_everyStepMovesOnToADifferentStep() {
        // The dialog binding is tied to its step, so each button must change the step
        // (or end the flow) for the next dialog to show.
        let steps: [DataResetStep] = [
            .restoreChoice(folder), .chooseScope(.delete), .chooseScope(.replace(folder)),
            .finalConfirmation(.delete, keepDocuments: false), .finalConfirmation(.replace(folder), keepDocuments: true),
        ]
        for step in steps {
            for choice in step.choices {
                if case .next(let next) = step.action(for: choice) { XCTAssertNotEqual(next, step) }
            }
        }
    }

    func test_restoreFailure_withoutDelete_saysNothingWasAdded() {
        let cancelled = DataResetStep.restoreFailure(CancellationError())
        XCTAssertEqual(cancelled.message, "Restore cancelled. Nothing was added.")
        XCTAssertFalse(cancelled.isError)
        XCTAssertEqual(DataResetStep.restoreFailure(CocoaError(.fileReadCorruptFile)).message,
                       "Restore failed. Nothing was added.")
        XCTAssertEqual(DataResetStep.restoreFailure(DataRestoreService.RestoreError.notAnExport).message,
                       DataRestoreService.RestoreError.notAnExport.localizedDescription)
    }
}

/// The app and every Data screen share the coordinator; no view needs to be
/// mounted while the worker finishes.
@MainActor
final class DataOperationCoordinatorTests: XCTestCase {
    func testActiveExportRejectsAllOtherJobsAndShareLifecycleCleansUpFile() async throws {
        let configuration = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: BarnHubSchema.schema, configurations: configuration)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let jobs = DataOperationCoordinator(recovery: ReplacementRestore(directory: folder))

        let export = try XCTUnwrap(jobs.export(.horses, container: container))
        // These calls run in the same MainActor turn, before the worker can finish.
        XCTAssertEqual(jobs.active, .export)
        XCTAssertFalse(jobs.blocksEditing)
        XCTAssertNil(jobs.export(.clients, container: container))
        jobs.importCSV(.clients, from: folder, context: container.mainContext)
        XCTAssertNil(jobs.restore(from: folder, context: container.mainContext))
        jobs.deleteAllData(keepDocuments: false, context: container.mainContext)
        jobs.startReplacement(from: folder, context: container.mainContext)
        XCTAssertEqual(jobs.active, .export)
        XCTAssertNil(jobs.bulkResult)
        XCTAssertNil(jobs.notice)

        await export.value
        let file = try XCTUnwrap(jobs.exportFile?.url)
        defer { ShareTempFiles.discardShareFolder(file.deletingLastPathComponent()) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        XCTAssertNil(jobs.active)
        XCTAssertNil(jobs.export(.clients, container: container))
        jobs.dismissExport()
        XCTAssertNil(jobs.exportFile)
        XCTAssertTrue(jobs.canStart)
        // The coordinator only clears the presentation binding. With no
        // ShareSheet mounted, its exported file must still be available.
        let shareFolder = file.deletingLastPathComponent()
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: shareFolder.path))
        // On iOS the shareSheet binding's onChange performs this cleanup;
        // on macOS ShareSheet.onDisappear does so unless revealed in Finder.
        ShareTempFiles.removeShareFolder(for: file)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: shareFolder.path))
    }

    func testRestoreBlocksEditingAndKeepsFailureUntilAcknowledged() async throws {
        let configuration = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: BarnHubSchema.schema, configurations: configuration)
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let jobs = DataOperationCoordinator(recovery: ReplacementRestore(directory: missing))
        let restore = try XCTUnwrap(jobs.restore(from: missing, context: container.mainContext))

        XCTAssertTrue(jobs.blocksEditing)
        XCTAssertNil(jobs.export(.horses, container: container))
        await restore.value
        XCTAssertNil(jobs.active)
        guard case .message = jobs.bulkResult else { return XCTFail("Expected retained restore failure") }
        XCTAssertFalse(jobs.canStart)
        jobs.dismissBulkResult()
        XCTAssertFalse(jobs.blocksEditing)
        XCTAssertTrue(jobs.canStart)
    }

    func testImportCSVPostsModelContextDidSaveAfterCommittingRows() async throws {
        let configuration = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: BarnHubSchema.schema, configurations: configuration)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appendingPathComponent("horses.csv")
        try Data("Name\nThunder\n".utf8).write(to: url)
        let jobs = DataOperationCoordinator(recovery: ReplacementRestore(directory: root))

        let posted = expectation(forNotification: .barnHubModelContextDidSave, object: container.mainContext)
        jobs.importCSV(.horses, from: url, context: container.mainContext)
        await fulfillment(of: [posted], timeout: 10)

        XCTAssertEqual(jobs.importResult?.imported, 1)
        XCTAssertNil(jobs.active)
    }

    func testDiscardPendingReplacementClearsPendingStateAndUnblocksEditing() async throws {
        let configuration = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: BarnHubSchema.schema, configurations: configuration)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let pending = root.appendingPathComponent("pending", isDirectory: true)
        try FileManager.default.createDirectory(at: pending, withIntermediateDirectories: true)
        try Data([1]).write(to: pending.appendingPathComponent("journal.json"))

        let recovery = ReplacementRestore(directory: root)
        let jobs = DataOperationCoordinator(recovery: recovery)
        XCTAssertTrue(jobs.hasPendingReplacement)
        XCTAssertTrue(jobs.blocksEditing)
        XCTAssertFalse(jobs.canStart)

        let discard = try XCTUnwrap(jobs.discardPendingReplacement(context: container.mainContext))
        await discard.value

        XCTAssertFalse(jobs.hasPendingReplacement)
        XCTAssertFalse(jobs.needsDiscardCleanup)
        XCTAssertFalse(jobs.blocksEditing)
        XCTAssertTrue(jobs.canStart)
        XCTAssertNil(jobs.bulkResult)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [])
    }
}
