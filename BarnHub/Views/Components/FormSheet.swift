import SwiftUI

/// Shows an add/edit form route as a sheet with a Cancel button, used on the
/// Mac and at regular width instead of pushing the form onto the tab's stack.
struct FormSheet: View {
    let form: Router.PresentedForm
    @Environment(\.dismiss) private var dismiss
    @Environment(Router.self) private var router
    @State private var hasModalOverlay = false

    var body: some View {
        @Bindable var router = router
        let formID = form.id
        // Its own path, so screens opened from inside the form (the paywall from a
        // Pro lock) push here, in front of the user, instead of onto the tab
        // stack hidden behind the sheet (#46).
        NavigationStack(path: $router.formPath) {
            form.route.destinationView
                .onPreferenceChange(ModalOverlayPresentedKey.self) { hasModalOverlay = $0 }
                // Only the form at the root closes the whole sheet; screens pushed
                // inside it (declared below) still just pop.
                .environment(\.closeFormSheet, { router.closeForm(id: formID) })
                .withRouteDestinations()
                .tint(.barnGreen)  // sheets don't inherit the root's tint
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                            // Or it would discard the form from behind a dialog.
                            .modalBackground(isBlocked: hasModalOverlay)
                    }
                }
        }
        #if os(macOS)
        .frame(minWidth: 600, idealWidth: 680, minHeight: 520, idealHeight: 680)
        #endif
    }
}

extension View {
    /// Grouped form style and a roomy size for a sheet with its own form and
    /// toolbar. Only the Mac needs it: its sheets are otherwise cramped.
    func macFormSheetStyle() -> some View {
        #if os(macOS)
        self
            .formStyle(.grouped)
            .frame(minWidth: 480, idealWidth: 540, minHeight: 460, idealHeight: 560)
        #else
        self
        #endif
    }
}

// MARK: - Closing a form sheet

private struct CloseFormSheetKey: EnvironmentKey {
    static let defaultValue: (() -> Void)? = nil
}

extension EnvironmentValues {
    /// Set on the root form of a `FormSheet`: closes the sheet after a save.
    var closeFormSheet: (() -> Void)? {
        get { self[CloseFormSheetKey.self] }
        set { self[CloseFormSheetKey.self] = newValue }
    }
}

// MARK: - App environment for scenes and sheets

/// The app's shared `@Observable` objects, injected into scenes and sheets presented from root views.
struct AppEnvironmentObjects {
    let dataOperations: DataOperationCoordinator
    let router: Router
    let storeService: StoreService
    let appearanceManager: AppearanceManager
    let notificationService: NotificationService
    let syncMonitor: SyncMonitor
    let careRecords: NewestCareRecordsStore
}

private struct AppEnvironmentObjectsKey: EnvironmentKey {
    static let defaultValue: AppEnvironmentObjects? = nil
}

extension EnvironmentValues {
    /// The app's shared `@Observable` objects, carried in the environment so
    /// root-presented sheets can forward them via `withAppEnvironment(_:)`.
    var appEnvironmentObjects: AppEnvironmentObjects? {
        get { self[AppEnvironmentObjectsKey.self] }
        set { self[AppEnvironmentObjectsKey.self] = newValue }
    }
}

extension View {
    /// Passes the app's shared objects into a scene or a sheet presented from a root view.
    /// Mac Catalyst doesn't carry the window's @Observable environment into root-presented
    /// sheets, and a view reading a missing object traps.
    @ViewBuilder
    func withAppEnvironment(_ objects: AppEnvironmentObjects?) -> some View {
        if let objects {
            self
                .environment(\.appEnvironmentObjects, objects)
                .environment(objects.dataOperations)
                .environment(objects.router)
                .environment(objects.storeService)
                .environment(objects.appearanceManager)
                .environment(objects.notificationService)
                .environment(objects.syncMonitor)
                .environment(objects.careRecords)
        } else {
            self
        }
    }
}
