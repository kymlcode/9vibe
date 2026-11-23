import Observation
import SwiftUI
import UIKit

/// Visual appearance for all terminal panes (theme colors and font size), persisted in UserDefaults.
enum TerminalTheme: String, CaseIterable, Identifiable, Sendable {
    case pureBlack
    case midnight
    case dracula
    case solarizedDark
    case nord
    case paperLight

    var id: String { rawValue }

    var localizedName: LocalizedStringKey {
        switch self {
        case .pureBlack: "Pure Black"
        case .midnight: "Midnight"
        case .dracula: "Dracula"
        case .solarizedDark: "Solarized Dark"
        case .nord: "Nord"
        case .paperLight: "Paper Light"
        }
    }

    var isLight: Bool { self == .paperLight }

    var backgroundColor: UIColor {
        switch self {
        case .pureBlack: UIColor(red: 0, green: 0, blue: 0, alpha: 1)
        case .midnight: UIColor(red: 15 / 255, green: 20 / 255, blue: 30 / 255, alpha: 1)
        case .dracula: UIColor(red: 30 / 255, green: 31 / 255, blue: 41 / 255, alpha: 1)
        case .solarizedDark: UIColor(red: 0, green: 43 / 255, blue: 54 / 255, alpha: 1)
        case .nord: UIColor(red: 46 / 255, green: 52 / 255, blue: 64 / 255, alpha: 1)
        case .paperLight: UIColor(red: 250 / 255, green: 250 / 255, blue: 250 / 255, alpha: 1)
        }
    }

    var foregroundColor: UIColor {
        switch self {
        case .pureBlack: UIColor(white: 0.92, alpha: 1)
        case .midnight: UIColor(red: 230 / 255, green: 237 / 255, blue: 243 / 255, alpha: 1)
        case .dracula: UIColor(red: 248 / 255, green: 248 / 255, blue: 242 / 255, alpha: 1)
        case .solarizedDark: UIColor(red: 147 / 255, green: 161 / 255, blue: 161 / 255, alpha: 1)
        case .nord: UIColor(red: 236 / 255, green: 239 / 255, blue: 244 / 255, alpha: 1)
        case .paperLight: UIColor(red: 30 / 255, green: 30 / 255, blue: 32 / 255, alpha: 1)
        }
    }

    var accentColor: UIColor {
        switch self {
        case .pureBlack: UIColor(red: 217 / 255, green: 119 / 255, blue: 87 / 255, alpha: 1)
        case .midnight: UIColor(red: 88 / 255, green: 166 / 255, blue: 255 / 255, alpha: 1)
        case .dracula: UIColor(red: 189 / 255, green: 147 / 255, blue: 249 / 255, alpha: 1)
        case .solarizedDark: UIColor(red: 42 / 255, green: 161 / 255, blue: 152 / 255, alpha: 1)
        case .nord: UIColor(red: 136 / 255, green: 192 / 255, blue: 208 / 255, alpha: 1)
        case .paperLight: UIColor(red: 217 / 255, green: 119 / 255, blue: 87 / 255, alpha: 1)
        }
    }

    var swiftUIBackground: Color { Color(uiColor: backgroundColor) }
    var swiftUIForeground: Color { Color(uiColor: foregroundColor) }
    var swiftUIAccent: Color { Color(uiColor: accentColor) }
}

@MainActor @Observable
final class TerminalSettings {
    static let shared = TerminalSettings()
    static let minFontSize: Double = 10
    static let maxFontSize: Double = 22

    private static let themeKey = "terminalTheme"
    private static let fontSizeKey = "terminalFontSize"

    var theme: TerminalTheme {
        didSet { UserDefaults.standard.set(theme.rawValue, forKey: Self.themeKey) }
    }

    var fontSize: Double {
        didSet {
            let clamped = min(max(fontSize, Self.minFontSize), Self.maxFontSize)
            if clamped != fontSize { fontSize = clamped; return }
            UserDefaults.standard.set(fontSize, forKey: Self.fontSizeKey)
        }
    }

    init() {
        let savedTheme = UserDefaults.standard.string(forKey: Self.themeKey).flatMap(TerminalTheme.init(rawValue:))
        theme = savedTheme ?? .pureBlack
        let savedSize = UserDefaults.standard.double(forKey: Self.fontSizeKey)
        fontSize = savedSize >= Self.minFontSize && savedSize <= Self.maxFontSize ? savedSize : 14
    }
}
