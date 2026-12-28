import Foundation

extension Double {
    static let defaultCurrencyCode = "USD"

    /// Resolves a stored currency preference (where `""` means USD) into a
    /// non-empty ISO 4217 currency code.
    static func resolvedCurrencyCode(_ rawCode: String) -> String {
        rawCode.isEmpty ? defaultCurrencyCode : rawCode
    }

    static var appCurrencyCode: String {
        resolvedCurrencyCode(UserDefaults.standard.string(forKey: AppPreferenceKey.currencyCode) ?? "")
    }

    /// The amount in the app currency, formatted for the in-app language
    /// (`Locale.app`): "$1,250.00" in English, "1.250,00 $" in German.
    var asCurrency: String {
        Self.currency(self, code: Self.appCurrencyCode, locale: .app)
    }

    static func currency(_ value: Double, code: String, locale: Locale) -> String {
        value.formatted(.currency(code: code).locale(locale))
    }

    /// The amount as money records store it: never negative. A transaction's
    /// direction comes from its type, so a typed or pasted minus sign is dropped.
    var storedMagnitude: Double { abs(self) }

    /// Compact currency for chart axes: "$950", "$1.5K", "-$12K", "1,2 Mio. €".
    /// Keeps up to three significant digits so neighbouring axis values stay
    /// distinct, and follows the in-app language for symbol placement and signs.
    var asShortCurrency: String {
        Self.shortCurrency(self, code: Self.appCurrencyCode, locale: .app)
    }

    static func shortCurrency(_ value: Double, code: String, locale: Locale) -> String {
        // Compact currency styles need iOS 18, so put the compact number ("1.5K",
        // "1,2 Mio.") into the locale's currency pattern for ±1 ("$1", "-$1", "1 €").
        let compact = abs(value).formatted(
            .number.notation(.compactName).precision(.significantDigits(1...3)).locale(locale)
        )
        let pattern = (value < 0 ? -1.0 : 1.0).formatted(
            .currency(code: code).precision(.fractionLength(0)).locale(locale)
        )
        guard let one = pattern.range(of: "1") else { return compact }
        return pattern.replacingCharacters(in: one, with: compact)
    }
}
