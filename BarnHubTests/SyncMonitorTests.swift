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
        XCTAssertEqual(SyncStatus.failed.icon, "cloud")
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
        let first = Date(timeIntervalSinceReferenceDate: 100)
        let second = first.addingTimeInterval(1)
        let third = second.addingTimeInterval(1)

        monitor.recordEvent(.export, startDate: first, endDate: nil, succeeded: false)
        XCTAssertEqual(monitor.status, .syncing)
        monitor.recordEvent(.export, startDate: first, endDate: first, succeeded: false)
        XCTAssertEqual(monitor.status, .failed)
        XCTAssertNil(monitor.lastSuccessfulSync)

        monitor.recordEvent(.import, startDate: second, endDate: second, succeeded: true)
        XCTAssertEqual(monitor.status, .failed)
        XCTAssertEqual(monitor.lastSuccessfulSync, second)

        monitor.recordEvent(.export, startDate: third, endDate: nil, succeeded: false)
        XCTAssertEqual(monitor.status, .syncing)
        monitor.recordEvent(.export, startDate: third, endDate: third, succeeded: true)
        XCTAssertEqual(monitor.status, .succeeded(third))
        XCTAssertEqual(monitor.lastSuccessfulSync, third)
    }

    func test_failedImportSurvivesSuccessfulExport() {
        let monitor = SyncMonitor(notificationCenter: NotificationCenter(), hasAccount: { true })
        let now = Date()
        monitor.recordEvent(.export, startDate: now, endDate: now, succeeded: true)
        monitor.recordEvent(.import, startDate: now, endDate: now, succeeded: false)
        XCTAssertEqual(monitor.status, .failed)
        XCTAssertEqual(monitor.lastSuccessfulSync, now)
    }

    func test_setupSuccessDoesNotCountAsATransfer() {
        let monitor = SyncMonitor(notificationCenter: NotificationCenter(), hasAccount: { true })
        let now = Date()
        monitor.recordEvent(.setup, startDate: now, endDate: now, succeeded: true)
        XCTAssertEqual(monitor.status, .idle)
        XCTAssertNil(monitor.lastSuccessfulSync)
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
        monitor.recordEvent(.import, startDate: now, endDate: now, succeeded: true)
        XCTAssertEqual(monitor.status, .succeeded(now))

        await changeIdentity(of: monitor, on: center)
        XCTAssertEqual(monitor.status, .idle)
        XCTAssertNil(monitor.lastSuccessfulSync)

        let afterSwitch = Date().addingTimeInterval(1)
        monitor.recordEvent(.export, startDate: now, endDate: afterSwitch, succeeded: true)
        XCTAssertEqual(monitor.status, .idle)
        XCTAssertNil(monitor.lastSuccessfulSync)

        monitor.recordEvent(.import, startDate: afterSwitch, endDate: afterSwitch, succeeded: true)
        XCTAssertEqual(monitor.status, .succeeded(afterSwitch))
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
