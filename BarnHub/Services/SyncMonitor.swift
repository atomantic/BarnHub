import CloudKit
import CoreData
import Foundation
import SwiftUI

enum SyncStatus: Equatable {
    case idle
    case syncing
    case succeeded(Date)
    case failed
    case notAvailable

    var label: String {
        switch self {
        case .idle:         return appLocalized("Waiting",            comment: "Sync status")
        case .syncing:      return appLocalized("Syncing…",           comment: "Sync status")
        case .succeeded:    return appLocalized("Up to date",         comment: "Sync status")
        case .failed:       return appLocalized("Sync paused",        comment: "Sync status shown when CloudKit sync can't complete")
        case .notAvailable: return appLocalized("iCloud unavailable", comment: "Sync status")
        }
    }

    var icon: String {
        switch self {
        case .idle: "cloud"
        case .syncing: "arrow.triangle.2.circlepath.icloud"
        case .succeeded: "checkmark.icloud"
        case .failed: "exclamationmark.icloud"
        case .notAvailable: "icloud.slash"
        }
    }

    var tint: Color {
        switch self {
        case .idle: .secondary
        case .syncing: .barnGreen
        case .succeeded: .barnGreen
        case .failed: .secondary
        case .notAvailable: .secondary
        }
    }
}

/// CloudKit account state, independent from iCloud Drive document storage.
enum CloudAccountState: Equatable, Sendable {
    case checking, available, unavailable, unknown

    var diagnosticDescription: String {
        switch self {
        case .checking: "checking"
        case .available: "available"
        case .unavailable: "NOT available"
        case .unknown: "unknown (CloudKit status unavailable)"
        }
    }
}

@MainActor
@Observable
final class SyncMonitor {
    private(set) var status: SyncStatus = .idle
    private(set) var lastSuccessfulSync: Date?
    /// Exports don't change the local store. Imports can change it even if
    /// their timestamps match a previous export or they only partly succeed.
    private(set) var importVersion = 0

    typealias EventType = NSPersistentCloudKitContainer.EventType
    private var active: Set<UUID> = []
    private var failures: Set<EventType> = []
    private var lastEnd: [EventType: Date] = [:]
    private var identityChangedAt = Date.distantPast
    /// Recently completed events, oldest first, so a start delivered after its
    /// completion can't leave the status on "Syncing…".
    private var finished: [UUID] = []
    private(set) var accountState: CloudAccountState = .checking
    private var lastConfirmedAccount: CloudAccountState?
    typealias AccountCheck = (@escaping @MainActor @Sendable (CloudAccountState) -> Void) -> Void
    private let checkAccount: AccountCheck
    private let accountCheckTimeout: Duration
    private var accountGeneration = 0
    private var timeoutTask: Task<Void, Never>?
    private let notificationCenter: NotificationCenter

    init(
        notificationCenter: NotificationCenter = .default,
        accountCheckTimeout: Duration = .seconds(10),
        checkAccount: @escaping AccountCheck = { completion in
            // Only the CloudKit store has an account to check. Unsigned builds
            // (UI tests, screenshots) lack the entitlement and would trap.
            guard StorageMode.current == .cloudKit else { return MainActor.assumeIsolated { completion(.unavailable) } }
            // The SwiftData store uses this entitlement, not iCloud Drive.
            CKContainer(identifier: "iCloud.net.shadowpuppet.BarnBook").accountStatus { status, error in
                let state: CloudAccountState
                if error != nil {
                    state = .unknown
                } else {
                    switch status {
                    case .available: state = .available
                    case .noAccount, .restricted: state = .unavailable
                    case .couldNotDetermine, .temporarilyUnavailable: state = .unknown
                    @unknown default: state = .unknown
                    }
                }
                DispatchQueue.main.async { completion(state) }
            }
        }
    ) {
        self.checkAccount = checkAccount
        self.accountCheckTimeout = accountCheckTimeout
        self.notificationCenter = notificationCenter
        notificationCenter.addObserver(
            self, selector: #selector(handleSyncEvent(_:)),
            name: NSPersistentCloudKitContainer.eventChangedNotification, object: nil
        )
        notificationCenter.addObserver(
            self, selector: #selector(handleIdentityChange(_:)), name: .CKAccountChanged, object: nil
        )
        updateAccountAvailability()
    }

    deinit {
        notificationCenter.removeObserver(self)
    }

    @objc nonisolated private func handleIdentityChange(_ notification: Notification) {
        let changedAt = Date()
        // CloudKit doesn't include an identity in the notification. Fence off
        // old-account events conservatively rather than carrying forward its
        // sync history based on a documents ubiquity token.
        DispatchQueue.main.async {
            guard changedAt >= self.identityChangedAt else { return }
            self.resetHistory(at: changedAt)
            self.lastConfirmedAccount = nil
            self.updateAccountAvailability()
        }
    }

    func updateAccountAvailability() {
        accountGeneration &+= 1
        let generation = accountGeneration
        timeoutTask?.cancel()
        accountState = .checking
        refreshStatus()
        let deadline = accountCheckTimeout
        timeoutTask = Task { [weak self] in
            do {
                try await Task.sleep(for: deadline)
            } catch { return }
            self?.finishAccountCheck(.unknown, generation: generation)
        }
        checkAccount { [weak self] state in
            self?.finishAccountCheck(state, generation: generation)
        }
    }

    private func finishAccountCheck(_ state: CloudAccountState, generation: Int) {
        // A delayed callback from an earlier account check (including one that
        // timed out) must not overwrite the current account state.
        guard generation == accountGeneration else { return }
        accountGeneration &+= 1
        timeoutTask?.cancel()
        timeoutTask = nil
        if state == .unavailable && lastConfirmedAccount != .unavailable {
            resetHistory(at: Date())
        } else if state == .available && lastConfirmedAccount == .unavailable {
            resetHistory(at: Date())
        }
        if state == .available || state == .unavailable {
            lastConfirmedAccount = state
        }
        accountState = state
        refreshStatus()
    }

    private func resetHistory(at date: Date) {
        identityChangedAt = date
        active.removeAll()
        finished.removeAll()
        failures.removeAll()
        lastEnd.removeAll()
        lastSuccessfulSync = nil
        importVersion &+= 1
    }

    private func refreshStatus() {
        switch accountState {
        case .unavailable:
            status = .notAvailable
        case .checking:
            status = .idle
        case .unknown:
            status = .failed
        case .available:
            if !active.isEmpty {
                status = .syncing
            } else if !failures.isEmpty {
                status = .failed
            } else {
                status = lastSuccessfulSync.map(SyncStatus.succeeded) ?? .idle
            }
        }
    }

    @objc nonisolated private func handleSyncEvent(_ notification: Notification) {
        guard let event = notification.userInfo?[NSPersistentCloudKitContainer.eventNotificationUserInfoKey]
            as? NSPersistentCloudKitContainer.Event else { return }
        let id = event.identifier
        let type = event.type
        let startDate = event.startDate
        let endDate = event.endDate
        let succeeded = event.succeeded
        let error = event.error.map { $0 as NSError }

        DispatchQueue.main.async {
            self.record(type, id: id, start: startDate, end: endDate, succeeded: succeeded, error: error)
        }
    }

    /// Keep the three CloudKit operations independent. A successful download
    /// cannot clear a failed upload, even on the first sync after launch.
    func record(_ type: EventType, id: UUID, start: Date, end: Date?, succeeded: Bool, error: NSError? = nil) {
        // Imports can change the local store even while account status is
        // being checked. Invalidate caches for every completed import,
        // including partial failures, without claiming account availability.
        if type == .import, end != nil { importVersion &+= 1 }
        guard start >= identityChangedAt, lastConfirmedAccount != .unavailable else { return }
        let operation: String
        switch type {
        case .setup: operation = "setup"
        case .import: operation = "import"
        case .export: operation = "export"
        @unknown default: return
        }

        if let end {
            active.remove(id)
            finished.append(id)
            if finished.count > 256 { finished.removeFirst() }
            if end >= (lastEnd[type] ?? .distantPast) {
                lastEnd[type] = end
                if succeeded {
                    BarnHubLogger.success("CloudKit \(operation) completed")
                    failures.remove(type)
                    if type != .setup, end > (lastSuccessfulSync ?? .distantPast) {
                        lastSuccessfulSync = end
                    }
                } else {
                    failures.insert(type)
                    let detail = error.map { " (\(BarnHubLogger.errorSummary($0)))" } ?? ""
                    BarnHubLogger.error("CloudKit \(operation) failed\(detail)")
                }
            }
        } else {
            guard !finished.contains(id) else { return }
            BarnHubLogger.info("CloudKit \(operation) started")
            active.insert(id)
        }

        refreshStatus()
    }
}
