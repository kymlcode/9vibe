import Observation
import SwiftTerm
import SwiftUI
import UIKit

/// Authentic terminal + global UI color scheme (palettes sourced from iTerm2-Color-Schemes).
struct TerminalTheme: Identifiable, Equatable, Hashable, Sendable {
    let id: String
    let name: String
    let family: String
    let isLight: Bool
    /// Hex RGB values (0xRRGGBB).
    let background: UInt32
    let surface: UInt32
    let surfaceElevated: UInt32
    let border: UInt32
    let foreground: UInt32
    let muted: UInt32
    let accent: UInt32
    let selection: UInt32
    /// Full 16-color ANSI palette (0..7 normal, 8..15 bright).
    let ansi: [UInt32]

    // MARK: UIKit / SwiftUI / SwiftTerm conversions

    static func uiColor(_ hex: UInt32, alpha: CGFloat = 1) -> UIColor {
        UIColor(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha
        )
    }

    static func color(_ hex: UInt32, opacity: Double = 1) -> SwiftUI.Color {
        SwiftUI.Color(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: opacity
        )
    }

    static func swiftTermColor(_ hex: UInt32) -> SwiftTerm.Color {
        let r = UInt16((hex >> 16) & 0xFF) * 257
        let g = UInt16((hex >> 8) & 0xFF) * 257
        let b = UInt16(hex & 0xFF) * 257
        return SwiftTerm.Color(red: r, green: g, blue: b)
    }

    var backgroundColor: UIColor { Self.uiColor(background) }
    var foregroundColor: UIColor { Self.uiColor(foreground) }
    var accentColor: UIColor { Self.uiColor(accent) }
    var selectionColor: UIColor { Self.uiColor(selection, alpha: 0.45) }

    var swiftUIBackground: SwiftUI.Color { Self.color(background) }
    var swiftUISurface: SwiftUI.Color { Self.color(surface) }
    var swiftUISurfaceElevated: SwiftUI.Color { Self.color(surfaceElevated) }
    var swiftUIBorder: SwiftUI.Color { Self.color(border) }
    var swiftUIForeground: SwiftUI.Color { Self.color(foreground) }
    var swiftUIMuted: SwiftUI.Color { Self.color(muted) }
    var swiftUIAccent: SwiftUI.Color { Self.color(accent) }

    /// The 8 core ANSI palette colors displayed as swatches on theme cards.
    var corePalette8: [SwiftUI.Color] {
        (0..<min(8, ansi.count)).map { Self.color(ansi[$0]) }
    }

    /// 16-color ANSI palette ready for `TerminalView.installColors(_:)`.
    var swiftTermPalette: [SwiftTerm.Color] {
        ansi.map(Self.swiftTermColor)
    }

    /// Named syntax colors pulled from the theme's own ANSI palette for authentic code previews.
    var previewRed: SwiftUI.Color { Self.color(ansi.count > 1 ? ansi[1] : accent) }
    var previewGreen: SwiftUI.Color { Self.color(ansi.count > 2 ? ansi[2] : accent) }
    var previewYellow: SwiftUI.Color { Self.color(ansi.count > 3 ? ansi[3] : accent) }
    var previewBlue: SwiftUI.Color { Self.color(ansi.count > 4 ? ansi[4] : accent) }
    var previewMagenta: SwiftUI.Color { Self.color(ansi.count > 5 ? ansi[5] : accent) }
    var previewCyan: SwiftUI.Color { Self.color(ansi.count > 6 ? ansi[6] : accent) }

    // MARK: Built-in iTerm2-Color-Schemes library (18 dark + light classics)

    static let defaultNightID = "catppuccin-mocha"
    static let defaultDayID = "catppuccin-latte"

    static let catalog: [TerminalTheme] = [
        // --- Dark themes (13) ---
        TerminalTheme(
            id: "catppuccin-mocha", name: "Catppuccin Mocha", family: "Catppuccin", isLight: false,
            background: 0x1E1E2E, surface: 0x181825, surfaceElevated: 0x313244, border: 0x45475A,
            foreground: 0xCDD6F4, muted: 0x9399B2, accent: 0x89B4FA, selection: 0x585B70,
            ansi: [
                0x45475A, 0xF38BA8, 0xA6E3A1, 0xF9E2AF, 0x89B4FA, 0xF5C2E7, 0x94E2D5, 0xBAC2DE,
                0x585B70, 0xF38BA8, 0xA6E3A1, 0xF9E2AF, 0x89B4FA, 0xF5C2E7, 0x94E2D5, 0xA6ADC8
            ]
        ),
        TerminalTheme(
            id: "catppuccin-macchiato", name: "Catppuccin Macchiato", family: "Catppuccin", isLight: false,
            background: 0x24273A, surface: 0x1E2030, surfaceElevated: 0x363A4F, border: 0x494D64,
            foreground: 0xCAD3F5, muted: 0x939AB7, accent: 0xC6A0F6, selection: 0x5B6078,
            ansi: [
                0x494D64, 0xED8796, 0xA6DA95, 0xEED49F, 0x8AADF4, 0xF5BDE6, 0x8BD5CA, 0xB8C0E0,
                0x5B6078, 0xED8796, 0xA6DA95, 0xEED49F, 0x8AADF4, 0xF5BDE6, 0x8BD5CA, 0xA5ADCB
            ]
        ),
        TerminalTheme(
            id: "ayu-mirage", name: "Ayu Mirage", family: "Ayu", isLight: false,
            background: 0x1F2430, surface: 0x171B24, surfaceElevated: 0x293040, border: 0x3A4254,
            foreground: 0xCCCAC2, muted: 0x707A8C, accent: 0xFFCC66, selection: 0x33415E,
            ansi: [
                0x191E2A, 0xED8274, 0xA6CC70, 0xFAD07B, 0x6DCbfa, 0xCFB8FA, 0x90E1C6, 0xC7C7C7,
                0x686868, 0xF28779, 0xBAE67E, 0xFFD580, 0x73D0FF, 0xD4BFFF, 0x95E6CB, 0xFFFFFF
            ]
        ),
        TerminalTheme(
            id: "ayu-dark", name: "Ayu Dark", family: "Ayu", isLight: false,
            background: 0x0B0E14, surface: 0x07090D, surfaceElevated: 0x151A24, border: 0x252D3D,
            foreground: 0xBFBDB6, muted: 0x636A72, accent: 0xE6B450, selection: 0x273747,
            ansi: [
                0x11151C, 0xEA6C73, 0x7FD962, 0xF9AF4F, 0x53BDFA, 0xC792EA, 0x90E1C6, 0xC7C7C7,
                0x686868, 0xF07178, 0xAAD94C, 0xFFB454, 0x59C2FF, 0xD2A6FF, 0x95E6CB, 0xFFFFFF
            ]
        ),
        TerminalTheme(
            id: "dracula", name: "Dracula", family: "Dracula", isLight: false,
            background: 0x282A36, surface: 0x21222C, surfaceElevated: 0x343746, border: 0x44475A,
            foreground: 0xF8F8F2, muted: 0x9BA4C4, accent: 0xBD93F9, selection: 0x44475A,
            ansi: [
                0x21222C, 0xFF5555, 0x50FA7B, 0xF1FA8C, 0xBD93F9, 0xFF79C6, 0x8BE9FD, 0xF8F8F2,
                0x6272A4, 0xFF6E6E, 0x69FF94, 0xFFFFA5, 0xD6ACFF, 0xFF92DF, 0xA4FFFF, 0xFFFFFF
            ]
        ),
        TerminalTheme(
            id: "everforest-dark", name: "Everforest Dark", family: "Everforest", isLight: false,
            background: 0x2D353B, surface: 0x232A2E, surfaceElevated: 0x374148, border: 0x475258,
            foreground: 0xD3C6AA, muted: 0x859289, accent: 0xA7C080, selection: 0x543A48,
            ansi: [
                0x475258, 0xE67E80, 0xA7C080, 0xDBBC7F, 0x7FBBB3, 0xD699B6, 0x83C092, 0xD3C6AA,
                0x56635F, 0xE67E80, 0xA7C080, 0xDBBC7F, 0x7FBBB3, 0xD699B6, 0x83C092, 0xE6DFC8
            ]
        ),
        TerminalTheme(
            id: "cobalt2", name: "Cobalt2", family: "Cobalt2", isLight: false,
            background: 0x193549, surface: 0x122738, surfaceElevated: 0x21445E, border: 0x2E5878,
            foreground: 0xFFFFFF, muted: 0x88B0CC, accent: 0xFFC600, selection: 0x0050A4,
            ansi: [
                0x000000, 0xFF0000, 0x38DE21, 0xFFE50A, 0x1460D2, 0xFF005D, 0x00BBBB, 0xBBBBBB,
                0x555555, 0xF40E17, 0x3BD01D, 0xEDC809, 0x5555FF, 0xFF55FF, 0x6AE3FA, 0xFFFFFF
            ]
        ),
        TerminalTheme(
            id: "seoul256-dark", name: "Seoul256 Dark", family: "Seoul256", isLight: false,
            background: 0x3A3A3A, surface: 0x303030, surfaceElevated: 0x484848, border: 0x585858,
            foreground: 0xD0D0D0, muted: 0x9E9E9E, accent: 0xD7AF87, selection: 0x5F5F5F,
            ansi: [
                0x4E4E4E, 0xD68787, 0x5F875F, 0xD8AF5F, 0x85ADD4, 0xD7AFD7, 0x87AFAD, 0xD0D0D0,
                0x626262, 0xD75F87, 0x87AF87, 0xFFD787, 0xADD4FB, 0xFFAFD7, 0x87D7D7, 0xE4E4E4
            ]
        ),
        TerminalTheme(
            id: "apprentice", name: "Apprentice", family: "Apprentice", isLight: false,
            background: 0x262626, surface: 0x1C1C1C, surfaceElevated: 0x333333, border: 0x444444,
            foreground: 0xBCBCBC, muted: 0x878787, accent: 0x87AFD7, selection: 0x444444,
            ansi: [
                0x1C1C1C, 0xAF5F5F, 0x5F875F, 0x87875F, 0x5F87AF, 0x5F5F87, 0x5F8787, 0x6C6C6C,
                0x444444, 0xFF8700, 0x87AF87, 0xFFFFAF, 0x87AFD7, 0x8787AF, 0x5FAFAF, 0xFFFFFF
            ]
        ),
        TerminalTheme(
            id: "tokyo-night", name: "Tokyo Night", family: "Tokyo Night", isLight: false,
            background: 0x1A1B26, surface: 0x16161E, surfaceElevated: 0x24283B, border: 0x3B4261,
            foreground: 0xC0CAF5, muted: 0x7982A9, accent: 0x7AA2F7, selection: 0x33467C,
            ansi: [
                0x15161E, 0xF7768E, 0x9ECE6A, 0xE0AF68, 0x7AA2F7, 0xBB9AF7, 0x7DCFFF, 0xA9B1D6,
                0x414868, 0xF7768E, 0x9ECE6A, 0xE0AF68, 0x7AA2F7, 0xBB9AF7, 0x7DCFFF, 0xC0CAF5
            ]
        ),
        TerminalTheme(
            id: "gruvbox-dark", name: "Gruvbox Dark", family: "Gruvbox", isLight: false,
            background: 0x282828, surface: 0x1D2021, surfaceElevated: 0x3C3836, border: 0x504945,
            foreground: 0xEBDBB2, muted: 0xA89984, accent: 0xFE8019, selection: 0x504945,
            ansi: [
                0x282828, 0xCC241D, 0x98971A, 0xD79921, 0x458588, 0xB16286, 0x689D6A, 0xA89984,
                0x928374, 0xFB4934, 0xB8BB26, 0xFABD2F, 0x83A598, 0xD3869B, 0x8EC07C, 0xEBDBB2
            ]
        ),
        TerminalTheme(
            id: "nord", name: "Nord", family: "Nord", isLight: false,
            background: 0x2E3440, surface: 0x242933, surfaceElevated: 0x3B4252, border: 0x4C566A,
            foreground: 0xD8DEE9, muted: 0x8F9BB3, accent: 0x88C0D0, selection: 0x434C5E,
            ansi: [
                0x3B4252, 0xBF616A, 0xA3BE8C, 0xEBCB8B, 0x81A1C1, 0xB48EAD, 0x88C0D0, 0xE5E9F0,
                0x4C566A, 0xBF616A, 0xA3BE8C, 0xEBCB8B, 0x81A1C1, 0xB48EAD, 0x8FBCBB, 0xECEFF4
            ]
        ),
        TerminalTheme(
            id: "monokai-pro", name: "Monokai Pro", family: "Monokai", isLight: false,
            background: 0x2D2A2E, surface: 0x221F22, surfaceElevated: 0x3B373C, border: 0x4D484F,
            foreground: 0xFCFCFA, muted: 0x939293, accent: 0xFFD866, selection: 0x5B595C,
            ansi: [
                0x403E41, 0xFF6188, 0xA9DC76, 0xFFD866, 0xFC9867, 0xAB9DF2, 0x78DCE8, 0xFCFCFA,
                0x727072, 0xFF6188, 0xA9DC76, 0xFFD866, 0xFC9867, 0xAB9DF2, 0x78DCE8, 0xFCFCFA
            ]
        ),
        // --- Light themes (5) ---
        TerminalTheme(
            id: "catppuccin-latte", name: "Catppuccin Latte", family: "Catppuccin", isLight: true,
            background: 0xEFF1F5, surface: 0xE6E9EF, surfaceElevated: 0xFFFFFF, border: 0xCCD0DA,
            foreground: 0x4C4F69, muted: 0x6C6F85, accent: 0x1E66F5, selection: 0xACB0BE,
            ansi: [
                0x5C5F77, 0xD20F39, 0x40A02B, 0xDF8E1D, 0x1E66F5, 0xEA76CB, 0x179299, 0xACB0BE,
                0x6C6F85, 0xD20F39, 0x40A02B, 0xDF8E1D, 0x1E66F5, 0xEA76CB, 0x179299, 0xBCC0CC
            ]
        ),
        TerminalTheme(
            id: "ayu-light", name: "Ayu Light", family: "Ayu", isLight: true,
            background: 0xFAFAFA, surface: 0xF0F1F3, surfaceElevated: 0xFFFFFF, border: 0xDCDFE4,
            foreground: 0x5C6166, muted: 0x8A9199, accent: 0xFF9940, selection: 0xD1E4F4,
            ansi: [
                0x000000, 0xF07171, 0x86B300, 0xF2AE49, 0x399EE6, 0xA37ACC, 0x4CBF99, 0xC7C7C7,
                0x686868, 0xF51818, 0x6B9400, 0xE69500, 0x1F8CEB, 0x8C5AC7, 0x31A882, 0x5C6166
            ]
        ),
        TerminalTheme(
            id: "everforest-light", name: "Everforest Light", family: "Everforest", isLight: true,
            background: 0xFDF6E3, surface: 0xF4F0D9, surfaceElevated: 0xFFFBEF, border: 0xDFDAC4,
            foreground: 0x5C6A72, muted: 0x829181, accent: 0x8DA101, selection: 0xEAE4CA,
            ansi: [
                0x5C6A72, 0xF85552, 0x8DA101, 0xDFA000, 0x3A94C5, 0xDF69BA, 0x35A77C, 0xDFDDC8,
                0x708089, 0xF85552, 0x8DA101, 0xDFA000, 0x3A94C5, 0xDF69BA, 0x35A77C, 0xA6B0A0
            ]
        ),
        TerminalTheme(
            id: "seoul256-light", name: "Seoul256 Light", family: "Seoul256", isLight: true,
            background: 0xE4E4E4, surface: 0xD8D8D8, surfaceElevated: 0xF2F2F2, border: 0xC4C4C4,
            foreground: 0x4E4E4E, muted: 0x767676, accent: 0xAF5F5F, selection: 0xC6C6C6,
            ansi: [
                0x4E4E4E, 0xAF5F5F, 0x5F875F, 0xAF875F, 0x5F87AF, 0x875F87, 0x5F8787, 0xBCBCBC,
                0x767676, 0xD75F5F, 0x5FAF5F, 0xD7875F, 0x5FAFD7, 0xAF5FAF, 0x5FAFAF, 0x4E4E4E
            ]
        ),
        TerminalTheme(
            id: "solarized-light", name: "Solarized Light", family: "Solarized", isLight: true,
            background: 0xFDF6E3, surface: 0xEEE8D5, surfaceElevated: 0xFFFDF5, border: 0xDDD6C1,
            foreground: 0x657B83, muted: 0x93A1A1, accent: 0x268BD2, selection: 0xEEE8D5,
            ansi: [
                0x073642, 0xDC322F, 0x859900, 0xB58900, 0x268BD2, 0xD33682, 0x2AA198, 0xEEE8D5,
                0x002B36, 0xCB4B16, 0x586E75, 0x657B83, 0x839496, 0x6C71C4, 0x93A1A1, 0xFDF6E3
            ]
        ),
    ]

    static func byID(_ id: String) -> TerminalTheme? {
        catalog.first { $0.id == id }
    }
}

/// Neutral app-wide Day / Night chrome palette. The 18-theme terminal catalog only themes terminal panes;
/// the rest of the app stays on these two clean Day / Night themes.
struct AppTheme: Equatable, Sendable {
    let isLight: Bool
    let background: UInt32
    let surface: UInt32
    let surfaceElevated: UInt32
    let border: UInt32
    let foreground: UInt32
    let muted: UInt32
    let accent: UInt32

    var swiftUIBackground: SwiftUI.Color { TerminalTheme.color(background) }
    var swiftUISurface: SwiftUI.Color { TerminalTheme.color(surface) }
    var swiftUISurfaceElevated: SwiftUI.Color { TerminalTheme.color(surfaceElevated) }
    var swiftUIBorder: SwiftUI.Color { TerminalTheme.color(border) }
    var swiftUIForeground: SwiftUI.Color { TerminalTheme.color(foreground) }
    var swiftUIMuted: SwiftUI.Color { TerminalTheme.color(muted) }
    var swiftUIAccent: SwiftUI.Color { TerminalTheme.color(accent) }

    var surfaceUIColor: UIColor { TerminalTheme.uiColor(surface) }
    var surfaceElevatedUIColor: UIColor { TerminalTheme.uiColor(surfaceElevated) }
    var foregroundUIColor: UIColor { TerminalTheme.uiColor(foreground) }
    var accentUIColor: UIColor { TerminalTheme.uiColor(accent) }

    static let night = AppTheme(
        isLight: false,
        background: 0x0A0A0D,
        surface: 0x111116,
        surfaceElevated: 0x1A1A22,
        border: 0x2C2C36,
        foreground: 0xF2F2F7,
        muted: 0x8E8E98,
        accent: 0x3B82F6
    )

    static let day = AppTheme(
        isLight: true,
        background: 0xF4F4F7,
        surface: 0xEAEAEF,
        surfaceElevated: 0xFFFFFF,
        border: 0xD5D5DC,
        foreground: 0x1C1C1E,
        muted: 0x6E6E73,
        accent: 0x007AFF
    )
}

/// App Day/Night appearance + Terminal Day/Night dual theme slots and terminal font size.
@MainActor @Observable
final class TerminalSettings {
    enum AppearanceMode: String, CaseIterable, Identifiable, Sendable {
        case system
        case day
        case night
        var id: String { rawValue }
    }

    enum Slot: String, Sendable {
        case day
        case night
    }

    static let shared = TerminalSettings()
    static let minFontSize: Double = 10
    static let maxFontSize: Double = 22

    private static let dayThemeKey = "terminalDayThemeID"
    private static let nightThemeKey = "terminalNightThemeID"
    private static let modeKey = "terminalAppearanceMode"
    private static let fontSizeKey = "terminalFontSize"

    var dayThemeID: String {
        didSet { UserDefaults.standard.set(dayThemeID, forKey: Self.dayThemeKey) }
    }

    var nightThemeID: String {
        didSet { UserDefaults.standard.set(nightThemeID, forKey: Self.nightThemeKey) }
    }

    var appearanceMode: AppearanceMode {
        didSet { UserDefaults.standard.set(appearanceMode.rawValue, forKey: Self.modeKey) }
    }

    /// Updated from the un-overridden system color scheme at `RootView`.
    var systemIsLight: Bool = false

    var fontSize: Double {
        didSet {
            let clamped = min(max(fontSize, Self.minFontSize), Self.maxFontSize)
            if clamped != fontSize { fontSize = clamped; return }
            UserDefaults.standard.set(fontSize, forKey: Self.fontSizeKey)
        }
    }

    var dayTheme: TerminalTheme {
        TerminalTheme.byID(dayThemeID) ?? TerminalTheme.byID(TerminalTheme.defaultDayID)!
    }

    var nightTheme: TerminalTheme {
        TerminalTheme.byID(nightThemeID) ?? TerminalTheme.byID(TerminalTheme.defaultNightID)!
    }

    /// Whether the app's own neutral chrome is currently in Day (light) mode.
    var isAppLight: Bool {
        switch appearanceMode {
        case .system: return systemIsLight
        case .day: return true
        case .night: return false
        }
    }

    /// The neutral Day / Night palette for the app's own UI chrome (never tinted by terminal schemes).
    var appTheme: AppTheme {
        isAppLight ? .day : .night
    }

    /// The terminal palette currently driving every terminal conversation window.
    var activeTheme: TerminalTheme {
        switch appearanceMode {
        case .system: return systemIsLight ? dayTheme : nightTheme
        case .day: return dayTheme
        case .night: return nightTheme
        }
    }

    /// Alias kept for existing callers.
    var theme: TerminalTheme { activeTheme }

    func assign(_ theme: TerminalTheme, to slot: Slot) {
        switch slot {
        case .day: dayThemeID = theme.id
        case .night: nightThemeID = theme.id
        }
    }

    init() {
        let savedDay = UserDefaults.standard.string(forKey: Self.dayThemeKey)
        dayThemeID = savedDay.flatMap { TerminalTheme.byID($0)?.id } ?? TerminalTheme.defaultDayID

        let savedNight = UserDefaults.standard.string(forKey: Self.nightThemeKey)
        nightThemeID = savedNight.flatMap { TerminalTheme.byID($0)?.id } ?? TerminalTheme.defaultNightID

        let savedMode = UserDefaults.standard.string(forKey: Self.modeKey).flatMap(AppearanceMode.init(rawValue:))
        appearanceMode = savedMode ?? .system

        let savedSize = UserDefaults.standard.double(forKey: Self.fontSizeKey)
        fontSize = savedSize >= Self.minFontSize && savedSize <= Self.maxFontSize ? savedSize : 14
    }
}
