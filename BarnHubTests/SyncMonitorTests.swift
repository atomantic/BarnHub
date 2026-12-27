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
        let monitor = SyncMonitor(notificationCenter: NotificationCenter(), hasAccount: { true })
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
        let monitor = SyncMonitor(notificationCenter: NotificationCenter(), hasAccount: { true })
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
        let monitor = SyncMonitor(notificationCenter: NotificationCenter(), hasAccount: { true })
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
        let monitor = SyncMonitor(notificationCenter: NotificationCenter(), hasAccount: { true })
        let start = Date()
        monitor.record(.setup, id: UUID(), start: start, end: start, succeeded: false)
        XCTAssertEqual(monitor.status, .failed)
        monitor.record(.setup, id: UUID(), start: start, end: start, succeeded: true)
        XCTAssertEqual(monitor.status, .idle)
        XCTAssertNil(monitor.lastSuccessfulSync)
    }

    func test_failedImportSurvivesSuccessfulExport() {
        let monitor = SyncMonitor(notificationCenter: NotificationCenter(), hasAccount: { true })
        let now = Date()
        monitor.record(.export, id: UUID(), start: now, end: now, succeeded: true)
        monitor.record(.import, id: UUID(), start: now, end: now, succeeded: false)
        XCTAssertEqual(monitor.status, .failed)
        XCTAssertEqual(monitor.lastSuccessfulSync, now)
    }

    func test_setupSuccessDoesNotCountAsATransfer() {
        let monitor = SyncMonitor(notificationCenter: NotificationCenter(), hasAccount: { true })
        let now = Date()
        monitor.record(.setup, id: UUID(), start: now, end: now, succeeded: true)
        XCTAssertEqual(monitor.status, .idle)
        XCTAssertNil(monitor.lastSuccessfulSync)
    }

    func test_startDeliveredAfterCompletionDoesNotStaySyncing() {
        let monitor = SyncMonitor(notificationCenter: NotificationCenter(), hasAccount: { true })
        let id = UUID(), now = Date()
        monitor.record(.export, id: id, start: now, end: now, succeeded: false)
        monitor.record(.export, id: id, start: now, end: nil, succeeded: false)
        XCTAssertEqual(monitor.status, .failed)
    }
}

// MARK: - iCloud account changes

@MainActor
final class SyncMonitorAccountTests: XCTestCase {

    func test_signedOutAtLaunch_showsNotAvailable() {
        let monitor = SyncMonitor(notificationCenter: NotificationCenter(), hasAccount: { false })
        XCTAssertEqual(monitor.status, .notAvailable)
    }

    func test_signingInLater_recoversFromNotAvailable() async {
        let center = NotificationCenter()
        var signedIn = false
        let monitor = SyncMonitor(notificationCenter: center, hasAccount: { signedIn })
        XCTAssertEqual(monitor.status, .notAvailable)

        signedIn = true
        await changeIdentity(of: monitor, on: center)
        XCTAssertEqual(monitor.status, .idle)
    }

    func test_signingOut_showsNotAvailable() async {
        let center = NotificationCenter()
        var signedIn = true
        let monitor = SyncMonitor(notificationCenter: center, hasAccount: { signedIn })
        XCTAssertEqual(monitor.status, .idle)
        signedIn = false
        await changeIdentity(of: monitor, on: center)
        XCTAssertEqual(monitor.status, .notAvailable)
    }

    func test_switchingAccountsClearsPreviousTransferAndIgnoresLateCompletion() async {
        let center = NotificationCenter()
        let monitor = SyncMonitor(notificationCenter: center, hasAccount: { true })
        let now = Date()
        monitor.record(.import, id: UUID(), start: now, end: now, succeeded: true)
        XCTAssertEqual(monitor.status, .succeeded(now))

        await changeIdentity(of: monitor, on: center)
        XCTAssertEqual(monitor.status, .idle)
        XCTAssertNil(monitor.lastSuccessfulSync)

        let afterSwitch = Date().addingTimeInterval(1)
        monitor.record(.export, id: UUID(), start: now, end: afterSwitch, succeeded: true)
        XCTAssertEqual(monitor.status, .idle)
        XCTAssertNil(monitor.lastSuccessfulSync)

        monitor.record(.import, id: UUID(), start: afterSwitch, end: afterSwitch, succeeded: true)
        XCTAssertEqual(monitor.status, .succeeded(afterSwitch))
    }

    func test_accountNotificationsForSameTokenKeepSyncState() async {
        let center = NotificationCenter()
        let monitor = SyncMonitor(notificationCenter: center, identityToken: { "A" as NSString })
        let start = Date(), importID = UUID()
        monitor.record(.export, id: UUID(), start: start, end: start, succeeded: false)
        monitor.record(.import, id: UUID(), start: start, end: start, succeeded: true)
        monitor.record(.import, id: importID, start: start, end: nil, succeeded: false)

        await post([.CKAccountChanged, .NSUbiquityIdentityDidChange], on: center)
        monitor.updateAccountAvailability()
        XCTAssertEqual(monitor.status, .syncing)
        XCTAssertEqual(monitor.lastSuccessfulSync, start)
        XCTAssertEqual(monitor.importVersion, 1)

        monitor.record(.import, id: importID, start: start, end: start, succeeded: true)
        XCTAssertEqual(monitor.status, .failed)
        XCTAssertEqual(monitor.importVersion, 2)
    }

    func test_switchingTokensResetsOnceForBothNotifications() async {
        let center = NotificationCenter()
        var token = "A" as NSString
        let monitor = SyncMonitor(notificationCenter: center, identityToken: { token })
        let start = Date()
        monitor.record(.import, id: UUID(), start: start, end: start, succeeded: true)

        token = "B"
        await post([.NSUbiquityIdentityDidChange], on: center)
        XCTAssertEqual(monitor.status, .idle)
        XCTAssertNil(monitor.lastSuccessfulSync)
        XCTAssertEqual(monitor.importVersion, 2)

        let importID = UUID(), afterSwitch = Date().addingTimeInterval(1)
        monitor.record(.import, id: importID, start: afterSwitch, end: nil, succeeded: false)
        await post([.CKAccountChanged], on: center)
        XCTAssertEqual(monitor.status, .syncing)
        XCTAssertEqual(monitor.importVersion, 2)
        monitor.record(.import, id: importID, start: afterSwitch, end: afterSwitch, succeeded: true)
        XCTAssertEqual(monitor.status, .succeeded(afterSwitch))
    }

    func test_switchingTokensIsDetectedOnResume() {
        var token = "A" as NSString
        let monitor = SyncMonitor(notificationCenter: NotificationCenter(), identityToken: { token })
        let start = Date()
        monitor.record(.import, id: UUID(), start: start, end: start, succeeded: true)

        token = "B"
        monitor.updateAccountAvailability()
        monitor.updateAccountAvailability()
        XCTAssertEqual(monitor.status, .idle)
        XCTAssertNil(monitor.lastSuccessfulSync)
        XCTAssertEqual(monitor.importVersion, 2)
    }

    /// Posts, then waits for the monitor's main-queue work, which is FIFO.
    private func post(_ names: [Notification.Name], on center: NotificationCenter) async {
        for name in names {
            center.post(name: name, object: nil)
        }
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    private func changeIdentity(of monitor: SyncMonitor, on center: NotificationCenter) async {
        let statusChanged = expectation(description: "Sync status changed after iCloud identity notification")
        withObservationTracking {
            _ = monitor.status
        } onChange: {
            statusChanged.fulfill()
        }
        center.post(name: .NSUbiquityIdentityDidChange, object: nil)
        await fulfillment(of: [statusChanged], timeout: 2)
    }
}
