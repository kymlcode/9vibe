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

    // MARK: Native CLI text color palettes (Claude Code, Antigravity, Codex, etc.)

    /// Crisp default foreground hex used when "Preserve native CLI text colors" is enabled.
    static let nativeCLIDarkForeground: UInt32 = 0xF2F2F7
    static let nativeCLILightForeground: UInt32 = 0x1C1C1E

    /// Authentic macOS/xterm-style 16-color ANSI palette for dark terminal windows so agent CLIs
    /// (Claude Code, Antigravity, Codex, OpenCode, etc.) keep their original high-contrast syntax colors.
    static let nativeCLIDarkANSI: [UInt32] = [
        0x1C1C1E, 0xE5534B, 0x3FB950, 0xE3B341, 0x539BF5, 0xD2A8FF, 0x56D4DD, 0xE6EDF3,
        0x8B949E, 0xFF7B72, 0x56D364, 0xF2CC60, 0x79C0FF, 0xE2C5FF, 0x76E3EA, 0xFFFFFF
    ]

    /// High-contrast native CLI 16-color ANSI palette tuned for light terminal windows so agent CLIs
    /// remain vivid and readable without white/bright-white or muted tones fading into gray.
    static let nativeCLILightANSI: [UInt32] = [
        0x1C1C1E, 0xC41A16, 0x007A33, 0x9A6700, 0x0969DA, 0x8250DF, 0x05768C, 0x3A3A3C,
        0x6E6E73, 0xDF3026, 0x1A8F44, 0xB37400, 0x1F6FEB, 0x9A5BFF, 0x0A8BA3, 0x1C1C1E
    ]

    func effectiveForegroundHex(preserveNativeCLIColors: Bool) -> UInt32 {
        guard preserveNativeCLIColors else { return foreground }
        return isLight ? Self.nativeCLILightForeground : Self.nativeCLIDarkForeground
    }

    func effectiveANSIHex(preserveNativeCLIColors: Bool) -> [UInt32] {
        guard preserveNativeCLIColors else { return ansi }
        return isLight ? Self.nativeCLILightANSI : Self.nativeCLIDarkANSI
    }

    func effectiveForegroundColor(preserveNativeCLIColors: Bool) -> UIColor {
        Self.uiColor(effectiveForegroundHex(preserveNativeCLIColors: preserveNativeCLIColors))
    }

    func effectiveSwiftUIForeground(preserveNativeCLIColors: Bool) -> SwiftUI.Color {
        Self.color(effectiveForegroundHex(preserveNativeCLIColors: preserveNativeCLIColors))
    }

    func effectiveSwiftTermPalette(preserveNativeCLIColors: Bool) -> [SwiftTerm.Color] {
        effectiveANSIHex(preserveNativeCLIColors: preserveNativeCLIColors).map(Self.swiftTermColor)
    }

    func effectivePreviewColor(ansiIndex: Int, preserveNativeCLIColors: Bool) -> SwiftUI.Color {
        let palette = effectiveANSIHex(preserveNativeCLIColors: preserveNativeCLIColors)
        return Self.color(palette.indices.contains(ansiIndex) ? palette[ansiIndex] : accent)
    }

    // MARK: Built-in iTerm2-Color-Schemes library (18 dark + light classics)

    static let defaultNightID = "catppuccin-mocha"
    static let defaultDayID = "catppuccin-latte"

    static let catalog: [TerminalTheme] = [
        // --- Dark themes (13) ---
        TerminalTheme(
            id: "catppuccin-mocha", name: "Catppuccin Mocha", family: "Catppuccin", isLight: false,
            background: 0x1E1E2E, surface: 0x181825, surfaceElevated: 0x313244, border: 0x45475A,
            foreground: 0xE6ECFF, muted: 0x9399B2, accent: 0x89B4FA, selection: 0x585B70,
            ansi: [
                0x45475A, 0xF38BA8, 0xA6E3A1, 0xF9E2AF, 0x89B4FA, 0xF5C2E7, 0x94E2D5, 0xD4DCF8,
                0x6C7086, 0xF38BA8, 0xA6E3A1, 0xF9E2AF, 0x89B4FA, 0xF5C2E7, 0x94E2D5, 0xFFFFFF
            ]
        ),
        TerminalTheme(
            id: "catppuccin-macchiato", name: "Catppuccin Macchiato", family: "Catppuccin", isLight: false,
            background: 0x24273A, surface: 0x1E2030, surfaceElevated: 0x363A4F, border: 0x494D64,
            foreground: 0xE4EAFF, muted: 0x939AB7, accent: 0xC6A0F6, selection: 0x5B6078,
            ansi: [
                0x494D64, 0xED8796, 0xA6DA95, 0xEED49F, 0x8AADF4, 0xF5BDE6, 0x8BD5CA, 0xD2DAF6,
                0x6E738D, 0xED8796, 0xA6DA95, 0xEED49F, 0x8AADF4, 0xF5BDE6, 0x8BD5CA, 0xFFFFFF
            ]
        ),
        TerminalTheme(
            id: "ayu-mirage", name: "Ayu Mirage", family: "Ayu", isLight: false,
            background: 0x1F2430, surface: 0x171B24, surfaceElevated: 0x293040, border: 0x3A4254,
            foreground: 0xEBE8DF, muted: 0x707A8C, accent: 0xFFCC66, selection: 0x33415E,
            ansi: [
                0x191E2A, 0xED8274, 0xA6CC70, 0xFAD07B, 0x6DCBFA, 0xCFB8FA, 0x90E1C6, 0xDCDAD2,
                0x707A8C, 0xF28779, 0xBAE67E, 0xFFD580, 0x73D0FF, 0xD4BFFF, 0x95E6CB, 0xFFFFFF
            ]
        ),
        TerminalTheme(
            id: "ayu-dark", name: "Ayu Dark", family: "Ayu", isLight: false,
            background: 0x0B0E14, surface: 0x07090D, surfaceElevated: 0x151A24, border: 0x252D3D,
            foreground: 0xE6E4DC, muted: 0x636A72, accent: 0xE6B450, selection: 0x273747,
            ansi: [
                0x11151C, 0xEA6C73, 0x7FD962, 0xF9AF4F, 0x53BDFA, 0xC792EA, 0x90E1C6, 0xD8D6CE,
                0x6C7682, 0xF07178, 0xAAD94C, 0xFFB454, 0x59C2FF, 0xD2A6FF, 0x95E6CB, 0xFFFFFF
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
            foreground: 0xEAE0C8, muted: 0x859289, accent: 0xA7C080, selection: 0x543A48,
            ansi: [
                0x475258, 0xE67E80, 0xA7C080, 0xDBBC7F, 0x7FBBB3, 0xD699B6, 0x83C092, 0xDFD4BA,
                0x7A8478, 0xEE8A8C, 0xB5CF8E, 0xE6C88C, 0x8EC9C1, 0xE2A6C3, 0x92CFA0, 0xF7F0DE
            ]
        ),
        TerminalTheme(
            id: "cobalt2", name: "Cobalt2", family: "Cobalt2", isLight: false,
            background: 0x193549, surface: 0x122738, surfaceElevated: 0x21445E, border: 0x2E5878,
            foreground: 0xFFFFFF, muted: 0x88B0CC, accent: 0xFFC600, selection: 0x0050A4,
            ansi: [
                0x000000, 0xFF3333, 0x38DE21, 0xFFE50A, 0x3A86FF, 0xFF3B8D, 0x00D4D4, 0xE6EEF5,
                0x6F8FA6, 0xFF5959, 0x52F23A, 0xFFF04D, 0x66A3FF, 0xFF66AA, 0x6AE3FA, 0xFFFFFF
            ]
        ),
        TerminalTheme(
            id: "seoul256-dark", name: "Seoul256 Dark", family: "Seoul256", isLight: false,
            background: 0x3A3A3A, surface: 0x303030, surfaceElevated: 0x484848, border: 0x585858,
            foreground: 0xEFEFEF, muted: 0x9E9E9E, accent: 0xD7AF87, selection: 0x5F5F5F,
            ansi: [
                0x4E4E4E, 0xE08A8A, 0x78B078, 0xE2B86B, 0x8BB8E8, 0xE0AEE0, 0x8BC2C0, 0xE0E0E0,
                0x8A8A8A, 0xF0789C, 0x96CC96, 0xFFD787, 0xADD4FB, 0xFFAFD7, 0x87D7D7, 0xFFFFFF
            ]
        ),
        TerminalTheme(
            id: "apprentice", name: "Apprentice", family: "Apprentice", isLight: false,
            background: 0x262626, surface: 0x1C1C1C, surfaceElevated: 0x333333, border: 0x444444,
            foreground: 0xEAEAEA, muted: 0x8C8C8C, accent: 0x87AFD7, selection: 0x444444,
            ansi: [
                0x1C1C1C, 0xD76B6B, 0x78B078, 0xD7B56D, 0x78A8D8, 0xA88AD8, 0x6FB8B8, 0xD6D6D6,
                0x767676, 0xFF8733, 0x95CC95, 0xFFFFAF, 0x99C2EB, 0xBBA0E8, 0x7CD0D0, 0xFFFFFF
            ]
        ),
        TerminalTheme(
            id: "tokyo-night", name: "Tokyo Night", family: "Tokyo Night", isLight: false,
            background: 0x1A1B26, surface: 0x16161E, surfaceElevated: 0x24283B, border: 0x3B4261,
            foreground: 0xDCE4FF, muted: 0x7982A9, accent: 0x7AA2F7, selection: 0x33467C,
            ansi: [
                0x15161E, 0xF7768E, 0x9ECE6A, 0xE0AF68, 0x7AA2F7, 0xBB9AF7, 0x7DCFFF, 0xC8D3F5,
                0x565F89, 0xFF8AA0, 0xB0DE7E, 0xF0C078, 0x8FB4FF, 0xCCAFFF, 0x96DBFF, 0xFFFFFF
            ]
        ),
        TerminalTheme(
            id: "gruvbox-dark", name: "Gruvbox Dark", family: "Gruvbox", isLight: false,
            background: 0x282828, surface: 0x1D2021, surfaceElevated: 0x3C3836, border: 0x504945,
            foreground: 0xFBF1C7, muted: 0xA89984, accent: 0xFE8019, selection: 0x504945,
            ansi: [
                0x282828, 0xEB4838, 0xA8B820, 0xE8AA28, 0x689D9A, 0xD37CA2, 0x7EB878, 0xEBDBB2,
                0x928374, 0xFB4934, 0xB8BB26, 0xFABD2F, 0x83A598, 0xD3869B, 0x8EC07C, 0xFBF1C7
            ]
        ),
        TerminalTheme(
            id: "nord", name: "Nord", family: "Nord", isLight: false,
            background: 0x2E3440, surface: 0x242933, surfaceElevated: 0x3B4252, border: 0x4C566A,
            foreground: 0xECEFF4, muted: 0x8F9BB3, accent: 0x88C0D0, selection: 0x434C5E,
            ansi: [
                0x3B4252, 0xD06A74, 0xA3BE8C, 0xEBCB8B, 0x81A1C1, 0xC096B8, 0x88C0D0, 0xE5E9F0,
                0x67748C, 0xDF7A84, 0xB4D09E, 0xF5D89B, 0x93B5D6, 0xD0A8C8, 0x96D1E0, 0xFFFFFF
            ]
        ),
        TerminalTheme(
            id: "monokai-pro", name: "Monokai Pro", family: "Monokai", isLight: false,
            background: 0x2D2A2E, surface: 0x221F22, surfaceElevated: 0x3B373C, border: 0x4D484F,
            foreground: 0xFCFCFA, muted: 0x939293, accent: 0xFFD866, selection: 0x5B595C,
            ansi: [
                0x403E41, 0xFF6188, 0xA9DC76, 0xFFD866, 0xFC9867, 0xAB9DF2, 0x78DCE8, 0xFCFCFA,
                0x7E7C7E, 0xFF7396, 0xB8E68A, 0xFFE280, 0xFFA87D, 0xBDB0FF, 0x8EE6F2, 0xFFFFFF
            ]
        ),
        // --- Light themes (5) ---
        TerminalTheme(
            id: "catppuccin-latte", name: "Catppuccin Latte", family: "Catppuccin", isLight: true,
            background: 0xEFF1F5, surface: 0xE6E9EF, surfaceElevated: 0xFFFFFF, border: 0xCCD0DA,
            foreground: 0x24273A, muted: 0x6C6F85, accent: 0x1E66F5, selection: 0xACB0BE,
            ansi: [
                0x24273A, 0xD20F39, 0x2D8A22, 0xC67308, 0x1E66F5, 0xC23EB0, 0x0E7C84, 0x4C4F69,
                0x6C6F85, 0xE0244D, 0x389E2A, 0xDF8E1D, 0x2B72FF, 0xD652C2, 0x179299, 0x1E2030
            ]
        ),
        TerminalTheme(
            id: "ayu-light", name: "Ayu Light", family: "Ayu", isLight: true,
            background: 0xFAFAFA, surface: 0xF0F1F3, surfaceElevated: 0xFFFFFF, border: 0xDCDFE4,
            foreground: 0x22262A, muted: 0x767D86, accent: 0xE67E22, selection: 0xD1E4F4,
            ansi: [
                0x1C2024, 0xD93838, 0x5E8C00, 0xC47600, 0x1979C2, 0x824EC2, 0x1E8A68, 0x4A5056,
                0x68707A, 0xEE4242, 0x6F9E00, 0xDB8800, 0x268CE0, 0x9461D6, 0x289E78, 0x1C2024
            ]
        ),
        TerminalTheme(
            id: "everforest-light", name: "Everforest Light", family: "Everforest", isLight: true,
            background: 0xFDF6E3, surface: 0xF4F0D9, surfaceElevated: 0xFFFBEF, border: 0xDFDAC4,
            foreground: 0x2B3339, muted: 0x75827A, accent: 0x6E8700, selection: 0xEAE4CA,
            ansi: [
                0x2B3339, 0xD9413E, 0x6B8200, 0xB87E00, 0x2679A8, 0xBA4896, 0x228A62, 0x4B565C,
                0x708089, 0xF0524F, 0x7D9600, 0xCF9100, 0x338DBF, 0xD15CA8, 0x2FA174, 0x1E2428
            ]
        ),
        TerminalTheme(
            id: "seoul256-light", name: "Seoul256 Light", family: "Seoul256", isLight: true,
            background: 0xEFEFEF, surface: 0xE2E2E2, surfaceElevated: 0xF8F8F8, border: 0xCCCCCC,
            foreground: 0x262626, muted: 0x6E6E6E, accent: 0xAF4A4A, selection: 0xC8D4E0,
            ansi: [
                0x262626, 0xB83B3B, 0x3C7A3C, 0xA86E2A, 0x2B6AA8, 0x874587, 0x2A7A7A, 0x4A4A4A,
                0x6E6E6E, 0xD44848, 0x4A944A, 0xC28234, 0x3880C4, 0xA354A3, 0x359494, 0x1C1C1C
            ]
        ),
        TerminalTheme(
            id: "solarized-light", name: "Solarized Light", family: "Solarized", isLight: true,
            background: 0xFDF6E3, surface: 0xEEE8D5, surfaceElevated: 0xFFFDF5, border: 0xDDD6C1,
            foreground: 0x073642, muted: 0x657B83, accent: 0x268BD2, selection: 0xE5DEC9,
            ansi: [
                0x073642, 0xDC322F, 0x6C8000, 0xA67C00, 0x1E7EC4, 0xC82C78, 0x1C8F87, 0x4A6068,
                0x657B83, 0xCB4B16, 0x2AA198, 0xB58900, 0x268BD2, 0x6C71C4, 0x00879B, 0x002B36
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
    private static let preserveNativeCLIColorsKey = "terminalPreserveNativeCLIColors"

    var dayThemeID: String {
        didSet { UserDefaults.standard.set(dayThemeID, forKey: Self.dayThemeKey) }
    }

    var nightThemeID: String {
        didSet { UserDefaults.standard.set(nightThemeID, forKey: Self.nightThemeKey) }
    }

    var appearanceMode: AppearanceMode {
        didSet { UserDefaults.standard.set(appearanceMode.rawValue, forKey: Self.modeKey) }
    }

    /// When true, terminal themes style the window background, caret and selection while keeping authentic
    /// high-contrast native CLI text/ANSI colors for Claude Code, Antigravity, Codex and other terminal tools.
    var preserveNativeCLIColors: Bool {
        didSet { UserDefaults.standard.set(preserveNativeCLIColors, forKey: Self.preserveNativeCLIColorsKey) }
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

        if UserDefaults.standard.object(forKey: Self.preserveNativeCLIColorsKey) == nil {
            preserveNativeCLIColors = true
        } else {
            preserveNativeCLIColors = UserDefaults.standard.bool(forKey: Self.preserveNativeCLIColorsKey)
        }

        let savedSize = UserDefaults.standard.double(forKey: Self.fontSizeKey)
        fontSize = savedSize >= Self.minFontSize && savedSize <= Self.maxFontSize ? savedSize : 14
    }
}
