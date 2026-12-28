import Observation
import XCTest
@testable import BarnHub

final class SyncMonitorTests: XCTestCase {

    // MARK: - SyncStatus label / icon / tint

    func test_syncStatus_idle_label() {
        XCTAssertEqual(SyncStatus.idle.label, "Waiting")
    }

    func test_syncStatus_syncing_label() {
        XCTAssertEqual(SyncStatus.syncing.label, "Syncing…")
    }

    func test_syncStatus_succeeded_label() {
        XCTAssertEqual(SyncStatus.succeeded(Date()).label, "Up to date")
    }

    func test_syncStatus_failed_label() {
        XCTAssertEqual(SyncStatus.failed.label, "Sync paused")
    }

    func test_syncStatus_notAvailable_label() {
        XCTAssertEqual(SyncStatus.notAvailable.label, "iCloud unavailable")
    }

    // MARK: - SyncStatus icons

    func test_syncStatus_idle_icon() {
        XCTAssertEqual(SyncStatus.idle.icon, "cloud")
    }

    func test_syncStatus_syncing_icon() {
        XCTAssertEqual(SyncStatus.syncing.icon, "arrow.triangle.2.circlepath.icloud")
    }

    func test_syncStatus_succeeded_icon() {
        XCTAssertEqual(SyncStatus.succeeded(Date()).icon, "checkmark.icloud")
    }

    func test_syncStatus_failed_icon() {
        XCTAssertEqual(SyncStatus.failed.icon, "exclamationmark.icloud")
    }

    func test_syncStatus_notAvailable_icon() {
        XCTAssertEqual(SyncStatus.notAvailable.icon, "icloud.slash")
    }

    // MARK: - SyncStatus equality

    func test_syncStatus_idle_equatability() {
        XCTAssertEqual(SyncStatus.idle, SyncStatus.idle)
        XCTAssertNotEqual(SyncStatus.idle, SyncStatus.syncing)
    }

    func test_syncStatus_failed_equatability() {
        XCTAssertEqual(SyncStatus.failed, SyncStatus.failed)
        XCTAssertNotEqual(SyncStatus.failed, SyncStatus.idle)
    }

    func test_syncStatus_succeeded_equatability() {
        let d = Date(timeIntervalSinceReferenceDate: 0)
        XCTAssertEqual(SyncStatus.succeeded(d), SyncStatus.succeeded(d))
    }
}

@MainActor
final class SyncMonitorEventTests: XCTestCase {
    func test_firstExportFailureSurvivesSuccessfulImportUntilExportRecovers() {
        let monitor = SyncMonitor(notificationCenter: NotificationCenter(), checkAccount: { $0(.available) })
        let exportID = UUID()
        let first = Date(timeIntervalSinceReferenceDate: 100)
        let second = first.addingTimeInterval(1)
        let third = second.addingTimeInterval(1)

        monitor.record(.export, id: exportID, start: first, end: nil, succeeded: false)
        XCTAssertEqual(monitor.status, .syncing)
        monitor.record(.export, id: exportID, start: first, end: first, succeeded: false)
        XCTAssertEqual(monitor.status, .failed)
        XCTAssertNil(monitor.lastSuccessfulSync)

        monitor.record(.import, id: UUID(), start: second, end: second, succeeded: true)
        XCTAssertEqual(monitor.status, .failed)
        XCTAssertEqual(monitor.lastSuccessfulSync, second)

        let retry = UUID()
        monitor.record(.export, id: retry, start: third, end: nil, succeeded: false)
        XCTAssertEqual(monitor.status, .syncing)
        monitor.record(.export, id: retry, start: third, end: third, succeeded: true)
        XCTAssertEqual(monitor.status, .succeeded(third))
        XCTAssertEqual(monitor.lastSuccessfulSync, third)
    }

    func test_overlappingImportsStayBusyUntilBothFinish() {
        let monitor = SyncMonitor(notificationCenter: NotificationCenter(), checkAccount: { $0(.available) })
        let first = UUID(), second = UUID(), start = Date()
        monitor.record(.import, id: first, start: start, end: nil, succeeded: false)
        monitor.record(.import, id: second, start: start, end: nil, succeeded: false)
        monitor.record(.import, id: first, start: start, end: start, succeeded: true)
        XCTAssertEqual(monitor.status, .syncing)
        monitor.record(.import, id: second, start: start, end: start, succeeded: true)
        XCTAssertEqual(monitor.status, .succeeded(start))
        XCTAssertEqual(monitor.importVersion, 2)
    }

    func test_failedExportSurvivesSuccessfulImportUntilRetried() {
        let monitor = SyncMonitor(notificationCenter: NotificationCenter(), checkAccount: { $0(.available) })
        let start = Date()
        monitor.record(.export, id: UUID(), start: start, end: start, succeeded: false)
        XCTAssertEqual(monitor.status, .failed)
        monitor.record(.import, id: UUID(), start: start, end: start, succeeded: true)
        XCTAssertEqual(monitor.status, .failed)
        let retry = UUID()
        monitor.record(.export, id: retry, start: start, end: nil, succeeded: false)
        XCTAssertEqual(monitor.status, .syncing)
        let end = start.addingTimeInterval(10)
        monitor.record(.export, id: retry, start: start, end: end, succeeded: true)
        XCTAssertEqual(monitor.status, .succeeded(end))
        XCTAssertEqual(monitor.importVersion, 1)
        monitor.record(.import, id: UUID(), start: start, end: start.addingTimeInterval(1), succeeded: true)
        XCTAssertEqual(monitor.lastSuccessfulSync, end)
        XCTAssertEqual(monitor.importVersion, 2)
    }

    func test_setupFailureAndRecoveryDoNotCountAsDataSync() {
        let monitor = SyncMonitor(notificationCenter: NotificationCenter(), checkAccount: { $0(.available) })
        let start = Date()
        monitor.record(.setup, id: UUID(), start: start, end: start, succeeded: false)
        XCTAssertEqual(monitor.status, .failed)
        monitor.record(.setup, id: UUID(), start: start, end: start, succeeded: true)
        XCTAssertEqual(monitor.status, .idle)
        XCTAssertNil(monitor.lastSuccessfulSync)
    }

    func test_failedImportSurvivesSuccessfulExport() {
        let monitor = SyncMonitor(notificationCenter: NotificationCenter(), checkAccount: { $0(.available) })
        let now = Date()
        monitor.record(.export, id: UUID(), start: now, end: now, succeeded: true)
        monitor.record(.import, id: UUID(), start: now, end: now, succeeded: false)
        XCTAssertEqual(monitor.status, .failed)
        XCTAssertEqual(monitor.lastSuccessfulSync, now)
    }

    func test_setupSuccessDoesNotCountAsATransfer() {
        let monitor = SyncMonitor(notificationCenter: NotificationCenter(), checkAccount: { $0(.available) })
        let now = Date()
        monitor.record(.setup, id: UUID(), start: now, end: now, succeeded: true)
        XCTAssertEqual(monitor.status, .idle)
        XCTAssertNil(monitor.lastSuccessfulSync)
    }

    func test_startDeliveredAfterCompletionDoesNotStaySyncing() {
        let monitor = SyncMonitor(notificationCenter: NotificationCenter(), checkAccount: { $0(.available) })
        let id = UUID(), now = Date()
        monitor.record(.export, id: id, start: now, end: now, succeeded: false)
        monitor.record(.export, id: id, start: now, end: nil, succeeded: false)
        XCTAssertEqual(monitor.status, .failed)
    }
}

// MARK: - CloudKit account checks

@MainActor
final class SyncMonitorAccountTests: XCTestCase {
    private typealias Completion = @MainActor @Sendable (CloudAccountState) -> Void

    /// Unsigned builds have no CloudKit entitlement, so creating the container
    /// traps. Only the CloudKit store may ask for the account status.
    func test_defaultAccountCheckSkipsCloudKitOutsideCloudKitStorage() {
        let previousMode = StorageMode.current
        defer { StorageMode.current = previousMode }

        for mode in [StorageMode.inMemorySeed, .persistentTest, .inMemoryFallback] {
            StorageMode.current = mode
            let monitor = SyncMonitor(notificationCenter: NotificationCenter())
            XCTAssertEqual(monitor.accountState, .unavailable, "\(mode)")
            XCTAssertEqual(monitor.status, .notAvailable, "\(mode)")
        }
    }

    func test_signedOutAtLaunch_showsNotAvailable() {
        let monitor = SyncMonitor(notificationCenter: NotificationCenter(), checkAccount: { $0(.unavailable) })
        XCTAssertEqual(monitor.status, .notAvailable)
        XCTAssertEqual(monitor.accountState, .unavailable)
    }

    func test_pendingAccountDoesNotDiscardImportOrClaimAvailability() {
        var reply: Completion?
        let monitor = SyncMonitor(notificationCenter: NotificationCenter(), checkAccount: { reply = $0 })
        let now = Date()
        monitor.record(.import, id: UUID(), start: now, end: now, succeeded: true)
        XCTAssertEqual(monitor.accountState, .checking)
        XCTAssertEqual(monitor.status, .idle)
        XCTAssertEqual(monitor.importVersion, 1)
        reply?(.available)
        XCTAssertEqual(monitor.status, .succeeded(now))
        XCTAssertEqual(monitor.lastSuccessfulSync, now)
    }

    func test_failedPartialImportStillInvalidatesCacheWhileChecking() {
        let monitor = SyncMonitor(notificationCenter: NotificationCenter(), checkAccount: { _ in })
        let now = Date()
        monitor.record(.import, id: UUID(), start: now, end: now, succeeded: false)
        XCTAssertEqual(monitor.importVersion, 1)
        XCTAssertEqual(monitor.accountState, .checking)
        XCTAssertNil(monitor.lastSuccessfulSync)
    }

    func test_transientUnavailabilityDoesNotEraseHistoryOrAssertSignOut() {
        var state = CloudAccountState.available
        let monitor = SyncMonitor(notificationCenter: NotificationCenter(), checkAccount: { $0(state) })
        let start = Date()
        monitor.record(.import, id: UUID(), start: start, end: start, succeeded: true)
        state = .unknown
        monitor.updateAccountAvailability()
        XCTAssertEqual(monitor.accountState, .unknown)
        XCTAssertEqual(monitor.status, .failed)
        XCTAssertEqual(monitor.lastSuccessfulSync, start)
        XCTAssertEqual(monitor.importVersion, 1)
        state = .available
        monitor.updateAccountAvailability()
        XCTAssertEqual(monitor.status, .succeeded(start))
    }

    func test_timeoutIgnoresLateCallbackAndRetriesOnResume() async throws {
        var replies: [Completion] = []
        let monitor = SyncMonitor(
            notificationCenter: NotificationCenter(), accountCheckTimeout: .milliseconds(20),
            checkAccount: { replies.append($0) }
        )
        let until = ContinuousClock.now + .seconds(2)
        while monitor.accountState == .checking && ContinuousClock.now < until {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(monitor.accountState, .unknown)
        XCTAssertEqual(monitor.status, .failed)
        replies[0](.available)
        XCTAssertEqual(monitor.accountState, .unknown)
        monitor.updateAccountAvailability()
        replies[1](.available)
        XCTAssertEqual(monitor.accountState, .available)
        XCTAssertEqual(monitor.status, .idle)
    }

    func test_signOutFencesPreviousHistoryAndLateCallbacks() async {
        let center = NotificationCenter()
        var replies: [Completion] = []
        let monitor = SyncMonitor(notificationCenter: center, checkAccount: { replies.append($0) })
        replies[0](.available)
        let start = Date()
        monitor.record(.import, id: UUID(), start: start, end: start, succeeded: true)
        monitor.updateAccountAvailability()
        await post(.CKAccountChanged, on: center)
        XCTAssertEqual(monitor.accountState, .checking)
        XCTAssertNil(monitor.lastSuccessfulSync)
        replies[1](.available)
        XCTAssertEqual(monitor.accountState, .checking)
        replies[2](.unavailable)
        XCTAssertEqual(monitor.accountState, .unavailable)
        XCTAssertEqual(monitor.status, .notAvailable)
        let version = monitor.importVersion
        monitor.record(.import, id: UUID(), start: start, end: Date(), succeeded: true)
        XCTAssertNil(monitor.lastSuccessfulSync)
        XCTAssertEqual(monitor.status, .notAvailable)
        XCTAssertEqual(monitor.importVersion, version + 1)
    }

    func test_accountChangeFencesOldTransferEvenIfNewAccountIsAvailable() async {
        let center = NotificationCenter()
        var replies: [Completion] = []
        let monitor = SyncMonitor(notificationCenter: center, checkAccount: { replies.append($0) })
        replies[0](.available)
        let before = Date(), oldID = UUID()
        monitor.record(.export, id: oldID, start: before, end: nil, succeeded: false)
        await post(.CKAccountChanged, on: center)
        let after = Date()
        monitor.record(.export, id: oldID, start: before, end: after, succeeded: true)
        monitor.record(.import, id: UUID(), start: after, end: after, succeeded: true)
        XCTAssertEqual(monitor.status, .idle)
        replies[1](.available)
        XCTAssertEqual(monitor.status, .succeeded(after))
    }

    func test_ubiquityNotificationIsNotCloudKitAccountChange() async {
        let center = NotificationCenter()
        var checkCount = 0
        let monitor = SyncMonitor(notificationCenter: center, checkAccount: {
            checkCount += 1
            $0(.available)
        })
        let now = Date()
        monitor.record(.import, id: UUID(), start: now, end: now, succeeded: true)
        await post(.NSUbiquityIdentityDidChange, on: center)
        XCTAssertEqual(checkCount, 1)
        XCTAssertEqual(monitor.status, .succeeded(now))
    }

    func test_foregroundDetectsConfirmedAvailabilityTransitions() {
        var state = CloudAccountState.available
        let monitor = SyncMonitor(notificationCenter: NotificationCenter(), checkAccount: { $0(state) })
        let start = Date()
        monitor.record(.import, id: UUID(), start: start, end: start, succeeded: true)
        state = .unavailable
        monitor.updateAccountAvailability()
        XCTAssertEqual(monitor.status, .notAvailable)
        XCTAssertNil(monitor.lastSuccessfulSync)
        state = .available
        monitor.updateAccountAvailability()
        XCTAssertEqual(monitor.status, .idle)
        monitor.record(.export, id: UUID(), start: start, end: Date(), succeeded: true)
        XCTAssertNil(monitor.lastSuccessfulSync)
    }

    private func post(_ name: Notification.Name, on center: NotificationCenter) async {
        center.post(name: name, object: nil)
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }
}
