import SwiftUI
import SwiftData
import UserNotifications

private let mainWindowID = "main"

/// The entry point. As the host of `BarnHubTests` the app launches a blank
/// window instead of `BarnHubApp`, so a unit-test run never opens the CloudKit
/// store, starts StoreKit or calls the notification center, any of which can
/// block the host before XCTest connects (#39). UI tests launch the real app:
/// only the unit-test host process gets `XCTestConfigurationFilePath`.
@main
enum BarnHubMain {
    static func main() {
        if isUnitTestHost {
            UnitTestHostApp.main()
        } else {
            BarnHubApp.main()
        }
    }

    /// Debug builds only, so a release build always starts the real app.
    static var isUnitTestHost: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        #else
        false
        #endif
    }
}

/// An app with no startup work, for hosting unit tests.
private struct UnitTestHostApp: App {
    var body: some Scene {
        WindowGroup {
            EmptyView()
        }
    }
}

struct BarnHubApp: App {
    @State private var router = Router()
    @State private var storeService = StoreService()
    @State private var appearanceManager = AppearanceManager()
    @State private var notificationService = NotificationService()
    @State private var syncMonitor: SyncMonitor
    @State private var careRecords: NewestCareRecordsStore
    @State private var dataOperations = DataOperationCoordinator(recovery: Self.replacementRecovery)
    @AppStorage(AppPreferenceKey.appLocale) private var appLocaleID: String = ""
    @AppStorage(AppPreferenceKey.currencyCode) private var currencyCode: String = ""

    private var appLocale: Locale {
        appLocaleID.isEmpty ? .current : Locale(identifier: appLocaleID)
    }

    private var appCurrencyCode: String {
        Double.resolvedCurrencyCode(currencyCode)
    }

    #if os(macOS)
    @NSApplicationDelegateAdaptor(BarnHubMacAppDelegate.self) private var appDelegate
    @Environment(\.openWindow) private var openWindow
    #endif

    init() {
        _careRecords = State(initialValue: NewestCareRecordsStore(container: modelContainer))
        // After `modelContainer`, which sets the `StorageMode` the monitor reads.
        _syncMonitor = State(initialValue: SyncMonitor())
        // Before launch finishes, so a tap that cold-launches the app is delivered.
        UNUserNotificationCenter.current().delegate = NotificationDelegate.shared
    }

    /// `-SeedSampleData` (Debug builds only): an in-memory store filled with sample
    /// data. A release build must never trade the user's iCloud store for an
    /// in-memory one because of a launch argument.
    private static var isSeedModeRequested: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-SeedSampleData")
        #else
        false
        #endif
    }

    /// A separate on-disk store lets UI tests exercise replacement without an
    /// iCloud account. A UUID isolates each test's data and recovery journal.
    private static var restoreTestDirectory: URL? {
        #if DEBUG
        if isSeedModeRequested,
           let value = UserDefaults.standard.string(forKey: "BarnHubRestoreTestStore"),
           let identifier = UUID(uuidString: value) {
            return FileManager.default.temporaryDirectory.appendingPathComponent(identifier.uuidString, isDirectory: true)
        }
        #endif
        return nil
    }

    private static var replacementRecovery: ReplacementRestore {
        if let testDirectory = restoreTestDirectory {
            return ReplacementRestore(directory: testDirectory.appendingPathComponent("replacement", isDirectory: true))
        }
        return .deviceLocal
    }

    private var modelContainer: ModelContainer = {
        let isSeedMode = Self.isSeedModeRequested
        let testDirectory = Self.restoreTestDirectory
        StorageMode.current = isSeedMode ? .inMemorySeed : .cloudKit
        do {
            let config: ModelConfiguration
            if let testDirectory {
                try FileManager.default.createDirectory(at: testDirectory, withIntermediateDirectories: true)
                config = ModelConfiguration(url: testDirectory.appendingPathComponent("test.store"), cloudKitDatabase: .none)
                StorageMode.current = .persistentTest
            } else {
                config = isSeedMode
                    ? ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
                    : ModelConfiguration(cloudKitDatabase: .automatic)
            }
            #if DEBUG
            let shouldSeed = isSeedMode && (testDirectory == nil || !FileManager.default.fileExists(atPath: config.url.path))
            #endif
            let container = try ModelContainer(
                for: BarnHubSchema.schema,
                migrationPlan: BarnHubMigrationPlan.self,
                configurations: config
            )
            #if DEBUG
            if shouldSeed {
                PreviewSampleData.populate(container: container)
            }
            // Lets a UI test open the storage-failure screen, on seed data only.
            if isSeedMode && ProcessInfo.processInfo.arguments.contains("-SimulateStorageFailure") {
                StorageMode.current = .inMemoryFallback
            }
            #endif
            return container
        } catch {
            BarnHubLogger.error("ModelContainer init failed: \(BarnHubLogger.errorSummary(error)) — falling back to in-memory store")
            do {
                let fallback = try ModelContainer(
                    for: BarnHubSchema.schema,
                    configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
                )
                StorageMode.current = .inMemoryFallback
                return fallback
            } catch {
                BarnHubLogger.error("Fallback in-memory ModelContainer init also failed: \(BarnHubLogger.errorSummary(error))")
                fatalError("Unable to initialize SwiftData ModelContainer (both persistent and in-memory initializations failed).")
            }
        }
    }()

    /// Go and File ▸ New… would act behind, or collide with, a screen that has
    /// to be dealt with first.
    private var blocksMenuCommands: Bool {
        dataOperations.blocksEditing || router.blocksMenuNavigation || StorageMode.current == .inMemoryFallback
    }

    private var appEnvironment: AppEnvironmentObjects {
        AppEnvironmentObjects(
            dataOperations: dataOperations,
            router: router,
            storeService: storeService,
            appearanceManager: appearanceManager,
            notificationService: notificationService,
            syncMonitor: syncMonitor,
            careRecords: careRecords
        )
    }

    private func configuredSceneContent<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .withAppEnvironment(appEnvironment)
            .preferredColorScheme(appearanceManager.colorScheme)
            .environment(\.locale, appLocale)
            .environment(\.appCurrencyCode, appCurrencyCode)
            .tint(.barnGreen)
    }

    private var mainContent: some View {
        configuredSceneContent {
            if StorageMode.current == .inMemoryFallback { StorageFailureView() }
            else if dataOperations.blocksEditing { DataOperationStatusView() }
            else { ContentView() }
        }
        .task {
            ShareTempFiles.purgeLeftoversAtLaunch()
            let recovery = Self.replacementRecovery
            Task.detached(priority: .utility) { recovery.purgeStaging() }
            // Refresh status only — never request cold. The actual permission
            // request happens after the user opts in via FirstLaunchSheet.
            await notificationService.refreshAuthorizationStatus()
        }
        // Deliver barnhub:// URLs to the open main window.
        .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
    }

    private var mainWindow: some Scene {
        #if os(macOS)
        Window("BarnHub", id: mainWindowID) {
            mainContent
        }
        .defaultSize(width: 1200, height: 800)
        #else
        WindowGroup(id: mainWindowID) { mainContent }
        #if targetEnvironment(macCatalyst)
        .defaultSize(width: 1024, height: 768)
        #endif
        #endif
    }

    var body: some Scene {
        #if os(macOS)
        let _ = BarnHubMacAppDelegate.registerMainWindow(showMainWindowForCommand)
        #endif
        mainWindow.modelContainer(modelContainer)
        .commands {
            SidebarCommands()

            CommandMenu("Go") {
                ForEach(Router.AppTab.allCases, id: \.self) { tab in
                    Button {
                        showMainWindowForCommand()
                        // Match iOS tab-bar semantics: switch preserves the stack;
                        // re-pressing the current tab's shortcut pops to root.
                        if router.selectedTab == tab {
                            router.popToRoot(tab: tab)
                        } else {
                            router.selectedTab = tab
                        }
                    } label: {
                        Label(tab.title, systemImage: tab.icon)
                    }
                    .keyboardShortcut(tab.keyboardShortcut, modifiers: .command)
                    .disabled(blocksMenuCommands)
                }
            }

            // File ▸ New… in place of New Window: BarnHub is a single-window app.
            CommandGroup(replacing: .newItem) {
                Button("New Horse") {
                    showMainWindowForCommand()
                    router.navigate(to: HorseRoute.edit(nil), tab: .horses)
                }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(blocksMenuCommands)

                Button("New Client") {
                    showMainWindowForCommand()
                    router.navigate(to: ClientRoute.edit(nil), tab: .clients)
                }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(blocksMenuCommands || !FeatureGate.canAccessClients(storeService.isPro))

                Button("New Transaction") {
                    showMainWindowForCommand()
                    router.navigate(to: AccountingRoute.edit(nil), tab: .accounting)
                }
                .keyboardShortcut("n", modifiers: [.command, .option])
                .disabled(blocksMenuCommands)
            }

            #if os(macOS)
            CommandGroup(replacing: .singleWindowList) {
                Button("BarnHub", action: showMainWindowForCommand)
            }

            CommandGroup(replacing: .appTermination) {
                Button("Quit BarnHub") { NSApplication.shared.terminate(nil) }
                    .keyboardShortcut("q", modifiers: .command)
            }
            #endif
        }

        #if os(macOS)
        Settings {
            configuredSceneContent {
                if StorageMode.current == .inMemoryFallback { StorageFailureView() }
                else if dataOperations.blocksEditing { DataOperationStatusView() }
                else { SettingsView() }
            }
            .modelContainer(modelContainer)
        }
        #endif
    }

    private func showMainWindowForCommand() {
        #if os(macOS)
        openWindow(id: mainWindowID)
        #endif
    }
}
