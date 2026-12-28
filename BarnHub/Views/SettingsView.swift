#if os(iOS)
import MessageUI
#endif
import SwiftUI

struct SettingsView: View {
    @Environment(AppearanceManager.self) private var appearanceManager
    @Environment(StoreService.self) private var storeService
    @Environment(SyncMonitor.self) private var syncMonitor
    @Environment(NotificationService.self) private var notificationService
    #if os(iOS)
    @Environment(Router.self) private var router
    #endif
    @State private var showingMailComposer = false
    #if os(iOS)
    @State private var showRedeemCodeSheet = false
    #endif
    #if os(iOS)
    @State private var showManageSubscription = false
    #endif
    @State private var showWelcomeSheet = false
    @State private var showBugReport = false
    #if os(macOS)
    @Environment(\.openURL) private var openURL
    @State private var showPaywall = false
    /// The Settings window reopens on the tab used last, like other Mac apps.
    @AppStorage("net.shadowpuppet.BarnBook.settings.tab") private var settingsTab = "general"
    #endif

    @AppStorage("net.shadowpuppet.BarnBook.balancePeriod") private var balancePeriodRaw: Int = BalancePeriod.thisMonth.rawValue
    @AppStorage("net.shadowpuppet.BarnBook.appLocale") private var appLocaleID: String = ""
    @AppStorage("net.shadowpuppet.BarnBook.currencyCode") private var currencyCode: String = ""

    private static let supportedCurrencies: [(code: String, symbol: String)] = [
        ("USD", "$"),
        ("EUR", "€"),
        ("GBP", "£"),
        ("CAD", "C$"),
        ("AUD", "A$"),
        ("CHF", "CHF"),
        ("SEK", "kr"),
        ("NOK", "kr"),
        ("DKK", "kr"),
        ("BRL", "R$"),
        ("MXN", "MX$"),
        ("JPY", "¥"),
        ("NZD", "NZ$"),
        ("ZAR", "R"),
        ("ILS", "₪"),
        ("AED", "د.إ"),
    ]

    /// A picker label such as "Swedish Krona (kr)", named in `locale`. Some
    /// languages write currency names in lowercase, so the first letter is raised.
    static func currencyLabel(code: String, symbol: String, locale: Locale = .app) -> String {
        let name = locale.localizedString(forCurrencyCode: code) ?? code
        return "\(name.prefix(1).uppercased(with: locale))\(name.dropFirst()) (\(symbol))"
    }

    private var supportedLocales: [(id: String, name: String)] {[
        ("",       appLocalized("System Default", comment: "Language picker option")),
        ("en",     "English"),
        ("de",     "Deutsch"),
        ("fr",     "Français"),
        ("nl",     "Nederlands"),
        ("sv",     "Svenska"),
        ("es-ES",  "Español (España)"),
        ("es-MX",  "Español (México)"),
        ("pt-BR",  "Português (Brasil)"),
        ("it",     "Italiano"),
    ]}

    private static let feedbackEmail = "support@barnhub.online"

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—"
    }

    private var buildNumber: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "—"
    }

    private var feedbackBody: String {
        #if os(iOS)
        let device = UIDevice.current
        let osName = device.userInterfaceIdiom == .pad ? "iPadOS" : "iOS"
        let deviceInfo = "\(device.model), \(osName) \(device.systemVersion)"
        #else
        let deviceInfo = "macOS \(ProcessInfo.processInfo.operatingSystemVersionString)"
        #endif
        return Self.feedbackBody(appVersion: appVersion, buildNumber: buildNumber, deviceInfo: deviceInfo)
    }

    static func feedbackBody(appVersion: String, buildNumber: String, deviceInfo: String) -> String {
        """

        ---
        App: BarnHub v\(appVersion) (\(buildNumber))
        Device: \(deviceInfo)
        """
    }

    static func feedbackMailtoURL(body: String) -> URL? {
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = feedbackEmail
        components.queryItems = [
            URLQueryItem(name: "subject", value: "BarnHub Feedback"),
            URLQueryItem(name: "body", value: body),
        ]
        return components.url
    }

    private var feedbackMailtoURL: URL? {
        Self.feedbackMailtoURL(body: feedbackBody)
    }

    var body: some View {
        settingsContent
            .navigationTitle("Settings")
            .inlineNavTitle()
            #if os(iOS)
            .manageSubscriptionsSheet(isPresented: $showManageSubscription)
            .offerCodeRedemption(isPresented: $showRedeemCodeSheet) { result in
                switch result {
                case .success:
                    BarnHubLogger.success("Offer code redeemed")
                    Task { await storeService.refreshEntitlements() }
                case .failure(let error):
                    BarnHubLogger.error("Offer code redemption failed: \(BarnHubLogger.errorSummary(error))")
                @unknown default:
                    break
                }
            }
            .sheet(isPresented: $showingMailComposer) {
                MailComposer(
                    recipient: Self.feedbackEmail,
                    subject: "BarnHub Feedback",
                    body: feedbackBody,
                    onDismiss: { showingMailComposer = false }
                )
                .ignoresSafeArea()
            }
            #endif
            .sheet(isPresented: $showWelcomeSheet) {
                FirstLaunchSheet(isReplay: true)
                    #if os(iOS)
                    // Keeps a keyboard's New shortcuts from opening a form under it.
                    .onAppear { router.isReplayingWelcome = true }
                    .onDisappear { router.isReplayingWelcome = false }
                    #endif
            }
            .sheet(isPresented: $showBugReport) {
                BugReportView()
            }
            #if os(macOS)
            .sheet(isPresented: $showPaywall) {
                NavigationStack {
                    PaywallView()
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Close") { showPaywall = false }
                            }
                        }
                }
                .frame(minWidth: 520, minHeight: 640)
            }
            #endif
    }

    // MARK: - Layout

    @ViewBuilder
    private var settingsContent: some View {
        #if os(iOS)
        iOSSettingsList
        #else
        macOSSettingsTabs
        #endif
    }

    // MARK: - iOS: List Layout

    #if os(iOS)
    private var iOSSettingsList: some View {
        List {
            appearanceSection
            homeScreenSection

            Section("Subscription") {
                if storeService.isPro {
                    HStack {
                        Text("Plan")
                        Spacer()
                        HStack(spacing: 4) {
                            Text(storeService.hasLifetime ? "Lifetime" : "BarnHub")
                            ProBadgeView()
                        }
                    }
                    if storeService.needsSubscriptionManagement {
                        Button {
                            showManageSubscription = true
                        } label: {
                            settingsRow("Manage Subscription", icon: "creditcard")
                        }
                    }
                } else {
                    Button {
                        router.navigate(to: SubscriptionRoute.paywall)
                    } label: {
                        HStack {
                            Text("Upgrade to Pro")
                            Spacer()
                            ProBadgeView()
                        }
                    }
                    Button {
                        showRedeemCodeSheet = true
                    } label: {
                        settingsRow("Redeem Code", icon: "gift")
                    }
                }
            }

            iCloudSyncSection
            dataSection

            Section("Feedback") {
                if MFMailComposeViewController.canSendMail() {
                    Button {
                        showingMailComposer = true
                    } label: {
                        settingsRow("Send Feedback", icon: "envelope")
                    }
                } else {
                    if let url = feedbackMailtoURL {
                        Link(destination: url) {
                            settingsRow("Send Feedback", icon: "envelope")
                        }
                    }
                }
                Button {
                    showBugReport = true
                } label: {
                    settingsRow("Report a Bug", icon: "ladybug")
                }
                Button {
                    showWelcomeSheet = true
                } label: {
                    settingsRow("Show Welcome Screen", icon: "sparkles")
                }
            }

            Section("Legal") {
                externalLink("Privacy Policy", url: .privacyPolicy)
                externalLink("Terms of Use", url: .termsOfUse)
            }

            Section {
                Text("Version \(appVersion) (\(buildNumber))")
                    .font(.footnote)
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
            }
        }
    }
    #endif

    // MARK: - macOS: Settings window
    // A tabbed preferences window, opened from BarnHub ▸ Settings… (⌘,) and the
    // sidebar's gear, instead of a page pushed into the main window.

    #if os(macOS)
    private var macOSSettingsTabs: some View {
        TabView(selection: $settingsTab) {
            Form {
                appearanceSection
                homeScreenSection
                iCloudSyncSection
            }
            .formStyle(.grouped)
            .frame(height: 400)
            .tabItem { Label("General", systemImage: "gearshape") }
            .tag("general")

            Form { subscriptionSection }
                .formStyle(.grouped)
                .frame(height: 200)
                .tabItem { Label("Subscription", systemImage: "creditcard") }
                .tag("subscription")

            DataManagementView()
                .frame(height: 440)
                .tabItem { Label("Data", systemImage: "arrow.up.arrow.down") }
                .tag("data")

            Form {
                feedbackSection
                Section {
                    externalLink("Privacy Policy", url: .privacyPolicy)
                    externalLink("Terms of Use", url: .termsOfUse)
                } header: {
                    Text("Legal")
                } footer: {
                    Text("Version \(appVersion) (\(buildNumber))")
                }
            }
            .formStyle(.grouped)
            .frame(height: 370)
            .tabItem { Label("Feedback", systemImage: "envelope") }
            .tag("feedback")
        }
        // Each tab sets its own height, so the window resizes to fit it.
        .frame(width: 520)
    }

    private var subscriptionSection: some View {
        Section("Subscription") {
            if storeService.isPro {
                HStack {
                    Text("Plan")
                    Spacer()
                    HStack(spacing: 4) {
                        Text(storeService.hasLifetime ? "Lifetime" : "BarnHub")
                        ProBadgeView()
                    }
                }
                if storeService.needsSubscriptionManagement {
                    if let url = URL(string: "https://apps.apple.com/account/subscriptions") {
                        Button {
                            openURL(url)
                        } label: {
                            settingsRow("Manage Subscription", icon: "creditcard")
                        }
                    }
                }
            } else {
                Button {
                    showPaywall = true
                } label: {
                    HStack {
                        Text("Upgrade to Pro")
                        Spacer()
                        ProBadgeView()
                    }
                }
                if let url = URL(string: "macappstore://apps.apple.com/redeem?ctx=offercodes") {
                    Link(destination: url) {
                        settingsRow("Redeem Code", icon: "gift")
                    }
                }
            }
        }
    }

    private var feedbackSection: some View {
        Section("Feedback") {
            // A button like the other actions here (it opens Mail, but stays in the app's voice).
            if let url = feedbackMailtoURL {
                Button {
                    openURL(url)
                } label: {
                    settingsRow("Send Feedback", icon: "envelope")
                }
            }
            Button {
                showBugReport = true
            } label: {
                settingsRow("Report a Bug", icon: "ladybug")
            }
            Button {
                showWelcomeSheet = true
            } label: {
                settingsRow("Show Welcome Screen", icon: "sparkles")
            }
        }
    }
    #endif

    // MARK: - Shared Sections

    private var appearanceSection: some View {
        @Bindable var manager = appearanceManager
        return Section("Appearance") {
            Picker("Theme", selection: $manager.mode) {
                ForEach(AppearanceMode.allCases, id: \.self) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            Picker("Language", selection: $appLocaleID) {
                ForEach(supportedLocales, id: \.id) { locale in
                    Text(locale.name).tag(locale.id)
                }
            }
            .onChange(of: appLocaleID) { _, newValue in
                Bundle.resetAppBundleCache()
                notificationService.requestSync(delay: .zero)
                if newValue.isEmpty {
                    UserDefaults.standard.removeObject(forKey: "AppleLanguages")
                } else {
                    UserDefaults.standard.set([newValue], forKey: "AppleLanguages")
                }
            }
            Picker("Currency", selection: $currencyCode) {
                // USD is the default, stored as an empty string.
                ForEach(Self.supportedCurrencies, id: \.code) { currency in
                    Text(Self.currencyLabel(code: currency.code, symbol: currency.symbol))
                        .tag(currency.code == "USD" ? "" : currency.code)
                }
            }
        }
    }

    private var homeScreenSection: some View {
        Section("Home Screen") {
            Picker("Accounting Balance", selection: $balancePeriodRaw) {
                ForEach(BalancePeriod.allCases) { period in
                    Text(period.displayName).tag(period.rawValue)
                }
            }
        }
    }

    private var iCloudSyncSection: some View {
        Section("iCloud Sync") {
            HStack(spacing: 10) {
                Image(systemName: syncMonitor.status.icon)
                    .foregroundStyle(syncMonitor.status.tint)
                    .frame(width: 20)
                VStack(alignment: .leading, spacing: 2) {
                    Text(syncMonitor.status.label)
                        .font(.subheadline)
                    if let lastSync = syncMonitor.lastSuccessfulSync {
                        Text("Last synced \(lastSync.relativeDateString)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var dataSection: some View {
        Section("Data") {
            NavigationLink(value: HomeRoute.dataManagement) {
                settingsRow("Import / Export", icon: "arrow.up.arrow.down")
            }
        }
    }

    // MARK: - Helpers

    @ViewBuilder
    private func settingsRow(_ title: LocalizedStringKey, icon: String) -> some View {
        #if os(macOS)
        // A plain push button or link, not a full-width iOS row.
        Label(title, systemImage: icon)
        #else
        HStack {
            Text(title)
            Spacer()
            Image(systemName: icon)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        #endif
    }

    private func externalLink(_ title: LocalizedStringKey, url: URL) -> some View {
        Link(destination: url) {
            settingsRow(title, icon: "arrow.up.right")
        }
    }
}
