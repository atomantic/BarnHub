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
        case .failed: "cloud"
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

@Observable
final class SyncMonitor {
    private(set) var status: SyncStatus = .idle
    private(set) var lastSuccessfulSync: Date?

    private var importStatus: SyncStatus = .idle
    private var exportStatus: SyncStatus = .idle
    private var accountChangedAt = Date.distantPast

    /// Whether an iCloud account is signed in; injectable for tests.
    private let hasAccount: () -> Bool
    private let notificationCenter: NotificationCenter

    /// Observes CloudKit events and iCloud account changes even when no account
    /// is signed in at launch, so signing in later (or switching accounts)
    /// recovers from "iCloud unavailable" without relaunching.
    init(
        notificationCenter: NotificationCenter = .default,
        hasAccount: @escaping () -> Bool = { FileManager.default.ubiquityIdentityToken != nil }
    ) {
        self.hasAccount = hasAccount
        self.notificationCenter = notificationCenter
        notificationCenter.addObserver(
            self,
            selector: #selector(handleSyncEvent(_:)),
            name: NSPersistentCloudKitContainer.eventChangedNotification,
            object: nil
        )
        notificationCenter.addObserver(
            self,
            selector: #selector(handleIdentityChange(_:)),
            name: .NSUbiquityIdentityDidChange,
            object: nil
        )
        status = hasAccount() ? .idle : .notAvailable
        BarnHubLogger.info("SyncMonitor started, listening for CloudKit events and account changes")
    }

    deinit {
        notificationCenter.removeObserver(self)
    }

    @objc private func handleIdentityChange(_ notification: Notification) {
        let changedAt = Date()
        if Thread.isMainThread {
            MainActor.assumeIsolated { resetAccountStatus(changedAt: changedAt) }
        } else {
            Task { @MainActor in
                self.resetAccountStatus(changedAt: changedAt)
            }
        }
    }

    /// Discard the previous account's progress, including a direct switch
    /// between two signed-in accounts.
    private func resetAccountStatus(changedAt: Date) {
        guard changedAt >= accountChangedAt else { return }
        accountChangedAt = changedAt
        importStatus = .idle
        exportStatus = .idle
        lastSuccessfulSync = nil
        status = hasAccount() ? .idle : .notAvailable
    }

    @objc private func handleSyncEvent(_ notification: Notification) {
        guard let event = notification.userInfo?[NSPersistentCloudKitContainer.eventNotificationUserInfoKey]
            as? NSPersistentCloudKitContainer.Event else { return }

        let type = event.type
        let startDate = event.startDate
        let endDate = event.endDate
        let succeeded = event.succeeded
        let error = event.error.map { $0 as NSError }

        Task { @MainActor in
            self.recordEvent(type, startDate: startDate, endDate: endDate, succeeded: succeeded, error: error)
        }
    }

    @MainActor
    func recordEvent(
        _ type: NSPersistentCloudKitContainer.EventType,
        startDate: Date,
        endDate: Date?,
        succeeded: Bool,
        error: NSError? = nil
    ) {
        // A completion may arrive after the identity change for a transfer
        // that started under the previous account.
        guard startDate >= accountChangedAt else { return }

        let operation: String
        switch type {
        case .setup: operation = "setup"
        case .import: operation = "import"
        case .export: operation = "export"
        @unknown default: return
        }

        let eventStatus: SyncStatus
        if let endDate {
            if succeeded {
                eventStatus = .succeeded(endDate)
                BarnHubLogger.success("CloudKit \(operation) completed")
            } else {
                eventStatus = .failed
                // Keep private record details out of logs and bug reports.
                let detail = error.map { " (\($0.domain) \($0.code))" } ?? ""
                BarnHubLogger.error("CloudKit \(operation) failed\(detail)")
            }
        } else {
            eventStatus = .syncing
            BarnHubLogger.info("CloudKit \(operation) started")
        }

        guard hasAccount() else {
            if status != .notAvailable { resetAccountStatus(changedAt: Date()) }
            return
        }

        guard type != .setup else { return }
        if type == .import {
            importStatus = eventStatus
        } else {
            exportStatus = eventStatus
        }

        if case .succeeded(let date) = eventStatus {
            lastSuccessfulSync = lastSuccessfulSync.map { max($0, date) } ?? date
        }

        let newStatus = computeStatus()
        if status != newStatus { status = newStatus }
    }

    private func computeStatus() -> SyncStatus {
        if case .syncing = importStatus { return .syncing }
        if case .syncing = exportStatus { return .syncing }

        if importStatus == .failed || exportStatus == .failed { return .failed }

        if let latest = latestSucceededDate() { return .succeeded(latest) }
        return .idle
    }

    private func latestSucceededDate() -> Date? {
        var latest: Date?
        if case .succeeded(let d) = importStatus { latest = d }
        if case .succeeded(let d) = exportStatus {
            latest = latest.map { max($0, d) } ?? d
        }
        return latest
    }
}
