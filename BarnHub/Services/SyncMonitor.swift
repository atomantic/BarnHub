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
    typealias IdentityToken = () -> NSObjectProtocol?
    private let identityToken: IdentityToken?
    private var lastToken: NSObjectProtocol?
    private let hasAccount: () -> Bool
    private let notificationCenter: NotificationCenter

    convenience init(
        notificationCenter: NotificationCenter = .default,
        identityToken: @escaping IdentityToken = { FileManager.default.ubiquityIdentityToken }
    ) {
        self.init(
            notificationCenter: notificationCenter,
            identityToken: identityToken,
            hasAccount: { identityToken() != nil }
        )
    }

    /// Without a token, every ubiquity identity notification counts as a change.
    convenience init(notificationCenter: NotificationCenter, hasAccount: @escaping () -> Bool) {
        self.init(notificationCenter: notificationCenter, identityToken: nil, hasAccount: hasAccount)
    }

    private init(
        notificationCenter: NotificationCenter,
        identityToken: IdentityToken?,
        hasAccount: @escaping () -> Bool
    ) {
        self.identityToken = identityToken
        self.lastToken = identityToken?()
        self.hasAccount = hasAccount
        self.notificationCenter = notificationCenter
        notificationCenter.addObserver(
            self, selector: #selector(handleSyncEvent(_:)),
            name: NSPersistentCloudKitContainer.eventChangedNotification, object: nil
        )
        for name in [Notification.Name.NSUbiquityIdentityDidChange, .CKAccountChanged] {
            notificationCenter.addObserver(
                self, selector: #selector(handleIdentityChange(_:)), name: name, object: nil
            )
        }
        updateAccountAvailability()
    }

    deinit {
        notificationCenter.removeObserver(self)
    }

    @objc nonisolated private func handleIdentityChange(_ notification: Notification) {
        let changedAt = Date()
        let isUbiquityChange = notification.name == .NSUbiquityIdentityDidChange
        // Unlike unstructured tasks, the main queue keeps arrival order.
        DispatchQueue.main.async {
            self.refreshIdentity(at: changedAt, forced: isUbiquityChange && self.identityToken == nil)
        }
    }

    func updateAccountAvailability() {
        refreshIdentity(at: Date())
    }

    /// Resets only for a real change: CloudKit also reports account changes for
    /// the same account, and both notifications fire when accounts switch.
    private func refreshIdentity(at date: Date, forced: Bool = false) {
        let token = identityToken?()
        let tokenChanged = token.map { !$0.isEqual(lastToken) } ?? (lastToken != nil)
        let availabilityChanged = hasAccount() == (status == .notAvailable)
        guard forced || tokenChanged || availabilityChanged, date >= identityChangedAt else { return }
        lastToken = token
        identityChangedAt = date
        active.removeAll()
        finished.removeAll()
        failures.removeAll()
        lastEnd.removeAll()
        lastSuccessfulSync = nil
        importVersion &+= 1
        status = hasAccount() ? .idle : .notAvailable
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
        guard hasAccount() else {
            updateAccountAvailability()
            return
        }
        guard start >= identityChangedAt else { return }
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
            if type == .import { importVersion &+= 1 }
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

        if !active.isEmpty {
            status = .syncing
        } else if !failures.isEmpty {
            status = .failed
        } else {
            status = lastSuccessfulSync.map(SyncStatus.succeeded) ?? .idle
        }
    }
}
