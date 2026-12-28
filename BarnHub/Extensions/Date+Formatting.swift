import Foundation

extension Date {
    /// Numeric day, month and year in the in-app language's order and
    /// separators (`Locale.app`): "01/15/2026" in English, "15.01.2026" in German.
    var shortFormatted: String {
        shortFormatted(locale: .app)
    }

    func shortFormatted(locale: Locale) -> String {
        formatted(Date.FormatStyle.dateTime.month(.twoDigits).day(.twoDigits).year().locale(locale))
    }

    var compactFormatted: String {
        compactFormatted(calendar: .current)
    }

    func compactFormatted(calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: self)
        return String(format: "%04d%02d%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    var isOverdue: Bool {
        self < .now
    }

    /// "2 days ago", "in 3 weeks", in the in-app language (`Locale.app`).
    var relativeDateString: String {
        relativeDateString(relativeTo: .now, locale: .app)
    }

    func relativeDateString(relativeTo now: Date, locale: Locale) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        formatter.locale = locale
        return formatter.localizedString(for: self, relativeTo: now)
    }
}
