import AppKit
import MacCore
import SwiftUI

/// Shared Mac workbench surface tokens + exact iOS `AppTheme` window-card palette
/// (copied verbatim from `ios/App/Sources/Model/TerminalSettings.swift` `AppTheme.night` / `AppTheme.day`)
/// so the left sidebar matches the overall window theme seamlessly and Window-mode session cards match the iOS app 1:1.
enum WorkbenchTheme {
    /// Unified canvas background used across Left Sidebar, Center Pane, Right Drawer and Breadcrumbs.
    static var canvas: Color {
        let light = nativeColor("canvas", .light), dark = nativeColor("canvas", .dark)
        return Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        })
    }

    static func nativeColor(_ role: String, _ scheme: ColorScheme) -> NSColor {
        let settings = MacAppearance.shared
        let theme = settings.theme(dark: scheme == .dark)
        let colors = scheme == .dark ? theme.dark : theme.light
        func resolve(_ key: String) -> NSColor {
            let rgb = UInt32((colors[key] ?? "#808080").dropFirst(), radix: 16) ?? 0x808080
            return NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        }
        let base = resolve(role)
        guard ["text", "textMuted", "border"].contains(role) else { return base }
        let contrast = settings.preferences.contrast / 100
        if contrast < 1 { return base.blended(withFraction: 1 - contrast, of: resolve("canvas")) ?? base }
        let target = scheme == .dark ? NSColor.white : .black
        return base.blended(withFraction: (contrast - 1) * (role == "border" ? 0.25 : 1), of: target) ?? base
    }

    static func color(_ role: String, _ scheme: ColorScheme) -> Color { Color(nsColor: nativeColor(role, scheme)) }

    static var chatWidth: CGFloat {
        switch MacAppearance.shared.preferences.chatWidth {
        case "wide": 1120
        case "full": .infinity
        default: 840
        }
    }

    static var panelAnimation: Animation? {
        let ms = MacAppearance.shared.preferences.panelDuration
        guard ms > 0, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return nil }
        return .easeInOut(duration: ms / 1000)
    }

    /// T3 Code elevated composer / card surface (`--card` / `--surface-raised`).
    static func composerSurface(for colorScheme: ColorScheme) -> Color {
        color("surfaceRaised", colorScheme)
    }

    static func composerBorder(for colorScheme: ColorScheme) -> Color {
        color("border", colorScheme)
    }

    /// T3 Code user message bubble background (`--bg-message`).
    static func userBubble(for colorScheme: ColorScheme) -> Color {
        color("messageSurface", colorScheme)
    }

    /// T3 Code floating glass surface (minimap hover preview, chart tooltip, command drawer).
    static func popoverSurface(for colorScheme: ColorScheme) -> Color {
        color("surfaceOverlay", colorScheme).opacity(MacAppearance.shared.preferences.glassOpacity / 100)
    }

    /// Exact iOS `AppTheme` palette used by `HomeHubView.sessionGridCard` (Night in Dark mode, Day in Light mode).
    struct IOSCardPalette {
        let background: Color       // card terminal interior
        let surface: Color
        let surfaceElevated: Color  // card titlebar header
        let border: Color
        let foreground: Color
        let muted: Color
        let accent: Color

        static let night = IOSCardPalette(
            background: Color(hex: 0x0A0A0D),
            surface: Color(hex: 0x111116),
            surfaceElevated: Color(hex: 0x1A1A22),
            border: Color(hex: 0x2C2C36),
            foreground: Color(hex: 0xF2F2F7),
            muted: Color(hex: 0x8E8E98),
            accent: Color(hex: 0x3B82F6)
        )

        static let day = IOSCardPalette(
            background: Color(hex: 0xF4F4F7),
            surface: Color(hex: 0xEAEAEF),
            surfaceElevated: Color(hex: 0xFFFFFF),
            border: Color(hex: 0xD5D5DC),
            foreground: Color(hex: 0x1C1C1E),
            muted: Color(hex: 0x6E6E73),
            accent: Color(hex: 0x007AFF)
        )

        static func forScheme(_ scheme: ColorScheme) -> IOSCardPalette {
            IOSCardPalette(background: color("canvas", scheme), surface: color("surface", scheme),
                           surfaceElevated: color("surfaceRaised", scheme), border: color("border", scheme),
                           foreground: color("text", scheme), muted: color("textMuted", scheme), accent: color("accent", scheme))
        }
    }
}

extension Color {
    init(hex: UInt32, alpha: Double = 1.0) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255.0,
            green: Double((hex >> 8) & 0xFF) / 255.0,
            blue: Double(hex & 0xFF) / 255.0,
            opacity: alpha
        )
    }
}

/// Architectural filled geometric rotating & morphing loading indicator (replaces all circular spinners).
/// Two solid rounded-square plates rotate continuously while smoothly morphing between a crisp rounded
/// square (0° alignment) and a solid 8-point chamfered diamond-star (45° offset), 100% GPU-composited.
struct TaoGeometricLoader: View {
    enum Size {
        case mini
        case small
        case regular
        case large
        case custom(CGFloat)

        var points: CGFloat {
            switch self {
            case .mini: 10
            case .small: 13
            case .regular: 17
            case .large: 24
            case .custom(let value): value
            }
        }
    }

    var size: Size = .regular
    var color: Color? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var spinning = false
    @State private var morphing = false

    var body: some View {
        let dim = size.points
        let plate = dim * 0.72
        let cornerRadius = max(1.6, plate * 0.27)

        ZStack {
            plateView(side: plate, cornerRadius: cornerRadius)
            plateView(side: plate, cornerRadius: cornerRadius)
                .rotationEffect(.degrees(morphing ? 45 : 0))
                .scaleEffect(morphing ? 0.90 : 1.0)
        }
        .scaleEffect(morphing ? 0.94 : 1.0)
        .rotationEffect(.degrees(spinning ? 360 : 0))
        .opacity(reduceMotion ? (morphing ? 0.45 : 0.88) : 1.0)
        .frame(width: dim, height: dim)
        .onAppear {
            if reduceMotion {
                withAnimation(.easeInOut(duration: 1.2).repeatForever(autoreverses: true)) {
                    morphing = true
                }
            } else {
                withAnimation(.linear(duration: 2.4).repeatForever(autoreverses: false)) {
                    spinning = true
                }
                withAnimation(.easeInOut(duration: 0.95).repeatForever(autoreverses: true)) {
                    morphing = true
                }
            }
        }
    }

    @ViewBuilder
    private func plateView(side: CGFloat, cornerRadius: CGFloat) -> some View {
        if let color {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(color)
                .frame(width: side, height: side)
        } else {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(.foreground)
                .frame(width: side, height: side)
        }
    }
}

/// Exact T3 Code `topbar-scroll-fade` 7-stop transparent vertical fade (24pt height) so scrolled
/// session content smoothly dissolves under the top bar with zero hard horizontal dividing line.
struct TopbarScrollFadeOverlay: View {
    var color: Color = WorkbenchTheme.canvas
    var height: CGFloat = 24

    var body: some View {
        LinearGradient(
            stops: [
                .init(color: color, location: 0.00),
                .init(color: color.opacity(0.90), location: 0.10),
                .init(color: color.opacity(0.70), location: 0.24),
                .init(color: color.opacity(0.42), location: 0.42),
                .init(color: color.opacity(0.18), location: 0.62),
                .init(color: color.opacity(0.04), location: 0.82),
                .init(color: color.opacity(0.00), location: 1.00),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .frame(height: height)
        .allowsHitTesting(false)
    }
}

/// T3 Code `SidebarContent` scroll-edge fade (`--fade-size: 0.75rem`) so scrolled sidebar items
/// dissolve cleanly into the top search bar and the borderless integrated bottom-left footer.
struct SidebarScrollEdgeFade: View {
    enum Edge { case top, bottom }

    var edge: Edge
    var color: Color = WorkbenchTheme.canvas
    var height: CGFloat = 14

    var body: some View {
        LinearGradient(
            stops: [
                .init(color: color, location: 0.00),
                .init(color: color.opacity(0.72), location: 0.38),
                .init(color: color.opacity(0.00), location: 1.00),
            ],
            startPoint: edge == .top ? .top : .bottom,
            endPoint: edge == .top ? .bottom : .top
        )
        .frame(height: height)
        .allowsHitTesting(false)
    }
}
