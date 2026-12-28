import SwiftUI

/// Centralized `UserDefaults` / `@AppStorage` keys shared across the app.
enum AppPreferenceKey {
    static let appLocale = "net.shadowpuppet.BarnBook.appLocale"
    static let currencyCode = "net.shadowpuppet.BarnBook.currencyCode"
    static let balancePeriod = "net.shadowpuppet.BarnBook.balancePeriod"
    static let hasCompletedFirstLaunch = "net.shadowpuppet.BarnBook.hasCompletedFirstLaunch"
    static let appearanceMode = "net.shadowpuppet.BarnBook.appearanceMode"
    static let scheduleViewMode = "net.shadowpuppet.BarnBook.schedule.viewMode"
    static let settingsTab = "net.shadowpuppet.BarnBook.settings.tab"
    static let sidebarHorsesExpanded = "net.shadowpuppet.BarnBook.sidebar.horsesExpanded"
    static let sidebarClientsExpanded = "net.shadowpuppet.BarnBook.sidebar.clientsExpanded"
    static let sidebarScheduleExpanded = "net.shadowpuppet.BarnBook.sidebar.scheduleExpanded"
    static let sidebarAccountingExpanded = "net.shadowpuppet.BarnBook.sidebar.accountingExpanded"
}

/// Supported in-app localizations, shared by Settings and localized external links.
struct AppLanguage: Identifiable, Hashable {
    let id: String
    let nativeName: String

    static let supported: [AppLanguage] = [
        AppLanguage(id: "en", nativeName: "English"),
        AppLanguage(id: "de", nativeName: "Deutsch"),
        AppLanguage(id: "fr", nativeName: "Français"),
        AppLanguage(id: "nl", nativeName: "Nederlands"),
        AppLanguage(id: "sv", nativeName: "Svenska"),
        AppLanguage(id: "es-ES", nativeName: "Español (España)"),
        AppLanguage(id: "es-MX", nativeName: "Español (México)"),
        AppLanguage(id: "pt-BR", nativeName: "Português (Brasil)"),
        AppLanguage(id: "it", nativeName: "Italiano"),
    ]

    /// Non-English localization IDs that have translated pages on barnhub.online.
    static let nonEnglishIDs: [String] = supported.map(\.id).filter { $0 != "en" }

    /// Options for the Settings language picker, starting with System Default (`""`).
    static var pickerOptions: [(id: String, name: String)] {
        [("", appLocalized("System Default", comment: "Language picker option"))]
            + supported.map { ($0.id, $0.nativeName) }
    }
}

private struct AppCurrencyCodeKey: EnvironmentKey {
    static var defaultValue: String { Double.appCurrencyCode }
}

extension EnvironmentValues {
    /// The active ISO 4217 currency code (defaults to `Double.appCurrencyCode`,
    /// e.g. `"USD"`). Injected at the app root so currency preference changes
    /// update all SwiftUI views reactively.
    var appCurrencyCode: String {
        get { self[AppCurrencyCodeKey.self] }
        set { self[AppCurrencyCodeKey.self] = newValue }
    }
}

/// Displays a monetary amount formatted with the active SwiftUI environment
/// currency (`\.appCurrencyCode`) and locale (`\.locale`).
struct CurrencyText: View {
    enum Style {
        case standard
        case short
    }

    let amount: Double
    var style: Style = .standard

    @Environment(\.appCurrencyCode) private var currencyCode
    @Environment(\.locale) private var locale

    init(_ amount: Double, style: Style = .standard) {
        self.amount = amount
        self.style = style
    }

    var formattedAmount: String {
        Self.formatted(amount, style: style, currencyCode: currencyCode, locale: locale)
    }

    static func formatted(_ amount: Double, style: Style = .standard, currencyCode: String, locale: Locale) -> String {
        let code = Double.resolvedCurrencyCode(currencyCode)
        switch style {
        case .standard:
            return Double.currency(amount, code: code, locale: locale)
        case .short:
            return Double.shortCurrency(amount, code: code, locale: locale)
        }
    }

    var body: some View {
        Text(formattedAmount)
    }
}
