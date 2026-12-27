import Foundation

extension URL {
    /// A `tel:` link for a free-form phone number: its digits and a leading "+".
    /// A trailing extension is dropped rather than dialed as part of the number.
    /// Nil when there's nothing safe to dial: no digits, letters, or more digits
    /// than one number can have (15).
    static func phone(_ text: String) -> URL? {
        let number = text
            .replacingOccurrences(of: #"(?i)\s*(extension|ext\.?|x|#|,|;)\s*\d*\s*$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = number.filter { $0.isASCII && $0.isNumber }
        guard !digits.isEmpty, digits.count <= 15, !number.contains(where: \.isLetter) else { return nil }
        return URL(string: "tel:" + (number.hasPrefix("+") ? "+" : "") + digits)
    }

    /// A `mailto:` link for an email address, or nil when it isn't one.
    static func email(_ text: String) -> URL? {
        let address = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard address.contains("@"), !address.contains(where: \.isWhitespace) else { return nil }
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = address
        return components.url
    }

    static var privacyPolicy: URL {
        let locale = barnhubLocalePrefix
        if locale.isEmpty {
            return URL(string: "https://barnhub.online/privacy")!
        }
        return URL(string: "https://barnhub.online/\(locale)/privacy.html")!
    }

    static var termsOfUse: URL {
        let locale = barnhubLocalePrefix
        if locale.isEmpty {
            return URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!
        }
        return URL(string: "https://barnhub.online/\(locale)/terms.html")!
    }

    /// Returns the barnhub.online locale path segment for the current app language,
    /// or "" for English (which uses the default URLs).
    private static var barnhubLocalePrefix: String {
        let supported = ["de", "fr", "nl", "sv", "es-ES", "es-MX", "pt-BR", "it"]
        // The in-app choice (Settings → Language) applies without a restart, so read it
        // first; empty means System Default, which the bundle's localization reflects.
        let choice = UserDefaults.standard.string(forKey: "net.shadowpuppet.BarnBook.appLocale") ?? ""
        let lang = choice.isEmpty ? Bundle.main.preferredLocalizations.first ?? "en" : choice
        let normalized = lang.replacingOccurrences(of: "_", with: "-")
        if supported.contains(normalized) { return normalized }
        // Fall back to language-only (e.g. "de-AT" → "de")
        let base = String(normalized.split(separator: "-").first ?? Substring(normalized))
        return supported.contains(base) ? base : ""
    }
}
