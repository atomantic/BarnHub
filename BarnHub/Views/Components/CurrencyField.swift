import SwiftUI

/// An amount field. Accepts what people type on a decimal pad ("12.50", "12,50",
/// "1,250") with or without a currency symbol, and writes the amount to `value`
/// on every keystroke: the decimal pad has no Return key, so waiting for a submit
/// (as `TextField(value:formatter:)` does) would lose the amount when the form is
/// saved straight away. Shows the formatted currency when not editing.
struct CurrencyField: View {
    let label: LocalizedStringKey
    @Binding var value: Double

    @Environment(\.locale) private var locale
    @Environment(\.appCurrencyCode) private var currencyCode
    @FocusState private var isFocused: Bool
    @State private var text = ""

    var body: some View {
        LabeledContent(label) {
            TextField(label, text: $text, prompt: Text(CurrencyText.formatted(0, currencyCode: currencyCode, locale: locale)))
                .labelsHidden()
                .decimalKeyboard()
                .multilineTextAlignment(.trailing)
                .focused($isFocused)
                .onChange(of: text) { _, newText in
                    guard isFocused else { return }
                    // Unparseable input (no digits) keeps the last good amount.
                    if let parsed = Self.parse(newText, locale: locale), parsed != value {
                        value = parsed
                    }
                }
                .onChange(of: isFocused) { _, focused in
                    text = focused
                        ? Self.editingText(value, locale: locale)
                        : Self.displayText(value, currencyCode: currencyCode, locale: locale)
                }
                .onChange(of: value) { _, newValue in
                    // Loaded or changed elsewhere (e.g. an edit form filling in).
                    if !isFocused { text = Self.displayText(newValue, currencyCode: currencyCode, locale: locale) }
                }
                .onChange(of: currencyCode) { _, newCode in
                    if !isFocused { text = Self.displayText(value, currencyCode: newCode, locale: locale) }
                }
                .onChange(of: locale) { _, newLocale in
                    if !isFocused { text = Self.displayText(value, currencyCode: currencyCode, locale: newLocale) }
                }
                .onAppear { text = Self.displayText(value, currencyCode: currencyCode, locale: locale) }
        }
    }

    static func displayText(_ value: Double, currencyCode: String, locale: Locale) -> String {
        value == 0 ? "" : CurrencyText.formatted(value, currencyCode: currencyCode, locale: locale)
    }

    /// The amount as a plain number to edit, e.g. "12.5" or "12,5".
    static func editingText(_ value: Double, locale: Locale) -> String {
        value == 0 ? "" : value.formatted(.number.grouping(.never).precision(.fractionLength(0...2)).locale(locale))
    }

    /// Reads a typed amount. Currency symbols, codes, spaces and other letters are
    /// ignored. The last "." or "," is the decimal separator when it is `locale`'s
    /// separator or isn't followed by exactly three digits; otherwise it groups
    /// thousands. So "12.50", "12,50", "$1,250.00" and (in German) "1.250" all
    /// read as expected, even when the keyboard's separator differs from the app
    /// language's. Empty input is 0; input with no digits is nil.
    static func parse(_ text: String, locale: Locale) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return 0 }
        let isNegative = trimmed.contains("-") || trimmed.contains("\u{2212}")
        let isDigit: (Character) -> Bool = { ("0"..."9").contains($0) }
        let kept = trimmed.filter { isDigit($0) || $0 == "." || $0 == "," }
        guard kept.contains(where: isDigit) else { return nil }

        var integerPart = kept
        var fractionPart = ""
        if let separatorIndex = kept.lastIndex(where: { $0 == "." || $0 == "," }) {
            let separator = String(kept[separatorIndex])
            let after = String(kept[kept.index(after: separatorIndex)...])
            if separator == (locale.decimalSeparator ?? ".") || after.count != 3 {
                integerPart = String(kept[..<separatorIndex])
                fractionPart = after
            }
        }
        let digits = integerPart.filter(isDigit)
        guard let number = Double("\(digits.isEmpty ? "0" : digits).\(fractionPart.isEmpty ? "0" : fractionPart)"),
              Int(exactly: (number * 100).rounded()) != nil else { return nil }
        return isNegative ? -number : number
    }
}

/// A plain-number decimal field. Accepts decimal-pad input ("12.5", "12,5",
/// "1,250") and commits to `value` on every keystroke so saving immediately
/// after typing never drops the edit (unlike `TextField(value:format:)`).
struct DecimalField: View {
    let label: LocalizedStringKey
    @Binding var value: Double
    var prompt: LocalizedStringKey = "0"
    var allowsNegative = false

    @Environment(\.locale) private var locale
    @FocusState private var isFocused: Bool
    @State private var text = ""

    var body: some View {
        LabeledContent(label) {
            TextField(label, text: $text, prompt: Text(prompt))
                .labelsHidden()
                .decimalKeyboard()
                .multilineTextAlignment(.trailing)
                .focused($isFocused)
                .onChange(of: text) { _, newText in
                    guard isFocused else { return }
                    // Unparseable input (no digits) keeps the last good value.
                    if let parsed = Self.parse(newText, locale: locale, allowsNegative: allowsNegative),
                       parsed != value {
                        value = parsed
                    }
                }
                .onChange(of: isFocused) { _, focused in
                    if !focused {
                        text = Self.displayText(value, locale: locale, allowsNegative: allowsNegative)
                    }
                }
                .onChange(of: value) { _, newValue in
                    // Loaded or changed elsewhere (e.g. an edit form filling in).
                    if !isFocused {
                        text = Self.displayText(newValue, locale: locale, allowsNegative: allowsNegative)
                    }
                }
                .onChange(of: locale) { _, newLocale in
                    if !isFocused {
                        text = Self.displayText(value, locale: newLocale, allowsNegative: allowsNegative)
                    }
                }
                .onAppear {
                    text = Self.displayText(value, locale: locale, allowsNegative: allowsNegative)
                }
        }
    }

    static func displayText(_ value: Double, locale: Locale, allowsNegative: Bool = false) -> String {
        let clamped = allowsNegative ? value : max(0, value)
        return CurrencyField.editingText(clamped, locale: locale)
    }

    static func parse(_ text: String, locale: Locale, allowsNegative: Bool = false) -> Double? {
        guard let parsed = CurrencyField.parse(text, locale: locale) else { return nil }
        if !allowsNegative, parsed <= 0 {
            return 0
        }
        return parsed
    }
}

#Preview {
    Form {
        CurrencyField(label: "Amount", value: .constant(125.50))
        DecimalField(label: "Weight (lbs)", value: .constant(1150.5))
    }
}
