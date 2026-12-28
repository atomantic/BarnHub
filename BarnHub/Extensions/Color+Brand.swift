import SwiftUI

extension Color {
    static let barnGreen = Color(light: Color(red: 74/255, green: 124/255, blue: 63/255),
                                  dark: Color(red: 100/255, green: 164/255, blue: 84/255))
    // Financial amounts need contrast on both the solid card and its 10% tinted variant.
    static let barnIncomeGreen = Color(light: Color(red: 48/255, green: 102/255, blue: 43/255),
                                       dark: Color(red: 158/255, green: 222/255, blue: 144/255))
    static let barnExpenseRed = Color(light: Color(red: 185/255, green: 28/255, blue: 28/255),
                                      dark: Color(red: 255/255, green: 168/255, blue: 168/255))
    static let barnWarningAmber = Color(light: Color(red: 154/255, green: 77/255, blue: 0),
                                        dark: Color(red: 255/255, green: 188/255, blue: 113/255))
    // Filled controls and banners pair this shade with white text.
    static let barnGreenFill = Color(light: Color(red: 59/255, green: 104/255, blue: 50/255),
                                     dark: Color(red: 46/255, green: 90/255, blue: 39/255))
    static let barnErrorFill = Color(red: 185/255, green: 28/255, blue: 28/255)
    static let barnBrown = Color(light: Color(red: 92/255, green: 61/255, blue: 30/255),
                                  dark: Color(red: 210/255, green: 180/255, blue: 140/255))
    static let barnTan = Color(light: Color(red: 196/255, green: 162/255, blue: 101/255),
                                dark: Color(red: 178/255, green: 148/255, blue: 92/255))
    static let barnOffWhite = Color(light: Color(red: 245/255, green: 242/255, blue: 237/255),
                                     dark: Color(red: 28/255, green: 28/255, blue: 30/255))
    static let barnCardBackground = Color(light: .white,
                                           dark: Color(red: 44/255, green: 44/255, blue: 46/255))

    init(light: Color, dark: Color) {
#if os(iOS) || targetEnvironment(macCatalyst)
        let lightUI = UIColor(light)
        let darkUI = UIColor(dark)
        self.init(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark ? darkUI : lightUI
        })
#else
        self.init(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return isDark ? NSColor(dark) : NSColor(light)
        })
#endif
    }

    static var systemBackground: Color {
#if os(iOS) || targetEnvironment(macCatalyst)
        Color(UIColor.systemBackground)
#else
        Color(NSColor.windowBackgroundColor)
#endif
    }

    static var secondarySystemBackground: Color {
#if os(iOS) || targetEnvironment(macCatalyst)
        Color(UIColor.secondarySystemBackground)
#else
        Color(NSColor.controlBackgroundColor)
#endif
    }
}

extension ShapeStyle where Self == Color {
    static var barnGreen: Color { .barnGreen }
    static var barnGreenFill: Color { .barnGreenFill }
    static var barnExpenseRed: Color { .barnExpenseRed }
    static var barnBrown: Color { .barnBrown }
    static var barnTan: Color { .barnTan }
    static var barnOffWhite: Color { .barnOffWhite }
    static var barnCardBackground: Color { .barnCardBackground }
}
