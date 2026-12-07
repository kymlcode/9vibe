import AppKit
import MacCore
import SwiftUI

/// Appearance settings: colour mode, a theme for light and one for dark, and the sizes the workbench reads.
/// Everything applies at once; `MacAppearance` saves it.
struct DesktopAppearancePanel: View {
    private let settings = MacAppearance.shared

    /// The colour mode belongs to the whole app, so windows, menus and panels agree.
    @MainActor static func applyMode() {
        NSApp.appearance = switch MacAppearance.shared.preferences.mode {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }

    var body: some View {
        @Bindable var settings = settings
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("Appearance").font(.title2.weight(.semibold))
                    Spacer()
                    Button("Restore defaults") {
                        settings.preferences = AppearancePreferences()
                        Self.applyMode()
                    }
                    .controlSize(.small)
                    .disabled(settings.preferences == AppearancePreferences())
                }

                card {
                    row("Language") { languagePicker }
                    Divider()
                    row("Color mode") {
                        Picker("Color mode", selection: $settings.preferences.mode) {
                            Text("System").tag(DesktopColorMode.system)
                            Text("Light").tag(DesktopColorMode.light)
                            Text("Dark").tag(DesktopColorMode.dark)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(width: 240)
                        .onChange(of: settings.preferences.mode) { Self.applyMode() }
                    }
                    Divider()
                    themes("Light theme", dark: false)
                    themes("Dark theme", dark: true)
                }

                card {
                    slider("Contrast", "Adjust the contrast of text and borders.",
                           $settings.preferences.contrast, 50...200, step: 5) { "\(Int($0))%" }
                    Divider()
                    slider("Glass opacity", "Higher values make menus and floating panels more solid.",
                           $settings.preferences.glassOpacity, 40...100, step: 5) { "\(Int($0))%" }
                    Divider()
                    row("Chat width", "How wide messages can grow on large screens.") {
                        Picker("Chat width", selection: $settings.preferences.chatWidth) {
                            Text("Comfortable").tag("comfortable")
                            Text("Wide").tag("wide")
                            Text("Full width").tag("full")
                        }
                        .labelsHidden()
                        .frame(width: 160)
                    }
                    Divider()
                    slider("Panel animation", "How fast side panels open and close. 0 turns it off.",
                           $settings.preferences.panelDuration, 0...400, step: 25) { "\(Int($0)) ms" }
                }

                card {
                    row("Terminal font") {
                        Picker("Terminal font", selection: $settings.preferences.terminalFamily) {
                            Text("System monospaced").tag("")
                            ForEach(Self.terminalFamilies(including: settings.preferences.terminalFamily), id: \.self) {
                                Text(verbatim: $0).tag($0)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 220)
                    }
                    Divider()
                    slider("Terminal text size", nil, $settings.preferences.terminalSize, 8...20, step: 0.5) {
                        "\($0.formatted(.number.precision(.fractionLength(0...1)))) pt"
                    }
                    Text(verbatim: "~/project % git status -sb   0O 1lI {}[]")
                        .font(Font(Self.terminalFont(settings.preferences)))
                        .lineLimit(1)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .foregroundStyle(Color(nsColor: TerminalPaneView.foreground))
                        .background(Color(nsColor: TerminalPaneView.background), in: RoundedRectangle(cornerRadius: 8))
                }
            }
            .padding(20)
        }
    }

    // MARK: Terminal font

    static func terminalFont(_ preferences: AppearancePreferences) -> NSFont {
        let size = preferences.terminalSize
        let system = NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        guard !preferences.terminalFamily.isEmpty else { return system }
        return NSFontManager.shared.font(withFamily: preferences.terminalFamily, traits: [], weight: 5, size: size) ?? system
    }

    /// Installed fixed-width families. One that was chosen and later uninstalled stays listed, so the choice is visible.
    private static func terminalFamilies(including chosen: String) -> [String] {
        guard !chosen.isEmpty, !fixedWidthFamilies.contains(chosen) else { return fixedWidthFamilies }
        return [chosen] + fixedWidthFamilies
    }

    private static let fixedWidthFamilies: [String] = {
        let names = NSFontManager.shared.availableFontNames(with: .fixedPitchFontMask) ?? []
        return Set(names.compactMap { NSFont(name: $0, size: 12)?.familyName })
            .filter { !$0.hasPrefix(".") }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }()

    // MARK: Pieces

    /// "System" follows the Mac's language; a pick applies at once (`AppLanguage`). Each language is named in itself.
    private var languagePicker: some View {
        let language = AppLanguage.shared
        return Picker("Language", selection: Binding(get: { language.choice ?? "" },
                                                     set: { language.pick($0.isEmpty ? nil : $0) })) {
            Text("System").tag("")
            ForEach(language.offered) { Text(verbatim: $0.name).tag($0.id) }
        }
        .labelsHidden()
        .frame(width: 200)
    }

    private func card(@ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 12, content: content)
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func row(_ title: LocalizedStringKey, _ detail: LocalizedStringKey? = nil,
                     @ViewBuilder _ control: () -> some View) -> some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.weight(.medium))
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 0)
            control()
        }
    }

    private func slider(_ title: LocalizedStringKey, _ detail: LocalizedStringKey?, _ value: Binding<Double>,
                        _ range: ClosedRange<Double>, step: Double, text: (Double) -> String) -> some View {
        row(title, detail) {
            // The step is applied here: a stepped Slider draws a tick for every value.
            Slider(value: Binding(get: { value.wrappedValue },
                                  set: { value.wrappedValue = ($0 / step).rounded() * step }),
                   in: range) { Text(title) }
                .labelsHidden()
                .frame(width: 170)
            Text(verbatim: text(value.wrappedValue))
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 56, alignment: .trailing)
        }
    }

    private func themes(_ title: LocalizedStringKey, dark: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.callout.weight(.medium))
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 88), spacing: 10)], spacing: 10) {
                ForEach(DesktopTheme.library) { theme in
                    ThemeSwatch(theme: theme, dark: dark, selected: settings.theme(dark: dark).id == theme.id) {
                        settings.select(theme, for: dark ? .dark : .light)
                    }
                }
            }
        }
    }
}

/// A small drawing of the workbench in the theme's own colours.
private struct ThemeSwatch: View {
    let theme: DesktopTheme
    let dark: Bool
    let selected: Bool
    let choose: () -> Void

    private func color(_ role: String) -> Color {
        Color(hex: UInt32(((dark ? theme.dark : theme.light)[role] ?? "#808080").dropFirst(), radix: 16) ?? 0x808080)
    }

    var body: some View {
        Button(action: choose) {
            VStack(spacing: 6) {
                HStack(spacing: 0) {
                    color("sidebar").frame(width: 26)
                    VStack(alignment: .leading, spacing: 5) {
                        Capsule().fill(color("text")).frame(width: 42, height: 4)
                        Capsule().fill(color("textMuted")).frame(width: 30, height: 4)
                        Spacer(minLength: 0)
                        Capsule().fill(color("accent")).frame(width: 22, height: 8)
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(color("canvas"))
                }
                .frame(height: 54)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.15), lineWidth: selected ? 2 : 1))
                Text(verbatim: theme.name)
                    .font(.caption.weight(selected ? .semibold : .regular))
                    .foregroundStyle(selected ? .primary : .secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .t3PointerCursor()
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
