import SwiftUI
import UIKit

/// Settings -> Themes screen with two clearly separated sections:
/// 1. **App appearance** (Follow system / Day / Night) — controls neutral app UI chrome only.
/// 2. **Terminal window colors** — controls canvas terminal windows only, with a toggle to preserve native
///    agent CLI text colors (Claude Code, Antigravity, Codex, etc.), Day/Night terminal slots with an instant
///    live terminal preview, and the 18-scheme terminal palette library.
struct ThemeGalleryView: View {
    enum Filter: String, CaseIterable, Identifiable {
        case all, dark, light
        var id: String { rawValue }
    }

    var embedded: Bool = false

    private var settings: TerminalSettings { TerminalSettings.shared }
    @State private var selectedSlot: TerminalSettings.Slot = .night
    @State private var filter: Filter = .all

    private var theme: AppTheme { settings.appTheme }

    private var editingTheme: TerminalTheme {
        selectedSlot == .day ? settings.dayTheme : settings.nightTheme
    }

    private var activeSlot: TerminalSettings.Slot {
        settings.isAppLight ? .day : .night
    }

    private var filteredThemes: [TerminalTheme] {
        switch filter {
        case .all: TerminalTheme.catalog
        case .dark: TerminalTheme.catalog.filter { !$0.isLight }
        case .light: TerminalTheme.catalog.filter { $0.isLight }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                appAppearanceSection
                terminalWindowSection
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .padding(.bottom, 88)
        }
        .background(theme.swiftUIBackground.ignoresSafeArea())
        .modifier(ThemeGalleryNavChrome(embedded: embedded, theme: theme))
        .onAppear {
            selectedSlot = activeSlot
        }
        .onChange(of: settings.systemIsLight) { _, isLight in
            if settings.appearanceMode == .system {
                selectedSlot = isLight ? .day : .night
            }
        }
    }

    // MARK: Section 1 — App Interface Appearance

    private var appAppearanceSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "circle.lefthalf.filled")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(theme.swiftUIAccent)
                Text("App appearance")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.swiftUIForeground)
                Spacer(minLength: 4)
                appearanceStatusPill
            }

            Text("Controls navigation bars, lists and cards in light or dark mode, independent of terminal window colors.")
                .font(.caption)
                .foregroundStyle(theme.swiftUIMuted)
                .fixedSize(horizontal: false, vertical: true)

            Picker("Appearance mode", selection: Binding(
                get: { settings.appearanceMode },
                set: { mode in
                    withAnimation(.easeInOut(duration: 0.18)) {
                        settings.appearanceMode = mode
                        switch mode {
                        case .day: selectedSlot = .day
                        case .night: selectedSlot = .night
                        case .system: selectedSlot = settings.systemIsLight ? .day : .night
                        }
                    }
                }
            )) {
                Text("Follow system").tag(TerminalSettings.AppearanceMode.system)
                Text("Day").tag(TerminalSettings.AppearanceMode.day)
                Text("Night").tag(TerminalSettings.AppearanceMode.night)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("theme-mode-picker")
        }
        .padding(14)
        .background(theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(theme.swiftUIBorder, lineWidth: 1)
        )
    }

    private var appearanceStatusPill: some View {
        let label: LocalizedStringKey = switch settings.appearanceMode {
        case .system: settings.systemIsLight ? "Follow system · Day" : "Follow system · Night"
        case .day: "Day"
        case .night: "Night"
        }
        return HStack(spacing: 4) {
            Image(systemName: settings.isAppLight ? "sun.max.fill" : "moon.stars.fill")
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(settings.isAppLight ? Color.orange : theme.swiftUIAccent)
            Text(label)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(theme.swiftUIForeground)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(theme.swiftUIBackground, in: Capsule())
        .overlay(Capsule().strokeBorder(theme.swiftUIBorder, lineWidth: 0.8))
    }

    // MARK: Section 2 — Terminal Window Color Scheme

    private var terminalWindowSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Prominent section header separating terminal window colors from app UI chrome
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 7) {
                    Image(systemName: "apple.terminal")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(theme.swiftUIAccent)
                    Text("Terminal window colors")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(theme.swiftUIForeground)
                }
                Text("Applies only to terminal windows in the canvas (background, cursor and terminal palette).")
                    .font(.caption)
                    .foregroundStyle(theme.swiftUIMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 2)

            // Native CLI text color preservation toggle (Claude Code, Antigravity, Codex, etc.)
            preserveNativeCLIColorsCard

            // Day / Night terminal slot selector
            VStack(alignment: .leading, spacing: 8) {
                if settings.appearanceMode == .system {
                    Text("System auto-switches between Day and Night terminal palettes; tap either card below to configure.")
                        .font(.caption2)
                        .foregroundStyle(theme.swiftUIMuted)
                        .padding(.horizontal, 2)
                }
                HStack(spacing: 10) {
                    slotCard(slot: .day, symbol: "sun.max.fill", title: "Day terminal", bound: settings.dayTheme)
                    slotCard(slot: .night, symbol: "moon.stars.fill", title: "Night terminal", bound: settings.nightTheme)
                }
            }

            // Live terminal window preview reflecting the selected slot + CLI color mode immediately
            liveTerminalPreviewCard

            // Active editing indicator + All / Dark / Light filter pills
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(selectedSlot == .day ? Color.orange : theme.swiftUIAccent)
                        .frame(width: 7, height: 7)
                    Text(selectedSlot == .day ? "Editing Day terminal palette" : "Editing Night terminal palette")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(theme.swiftUIForeground)
                    Spacer(minLength: 4)
                    Text("Tap a color scheme below to assign it")
                        .font(.caption2)
                        .foregroundStyle(theme.swiftUIMuted)
                        .lineLimit(1)
                }
                .padding(.horizontal, 2)

                HStack(spacing: 8) {
                    filterPill(.all, title: "All", count: TerminalTheme.catalog.count)
                    filterPill(.dark, title: "Dark", count: TerminalTheme.catalog.filter { !$0.isLight }.count)
                    filterPill(.light, title: "Light", count: TerminalTheme.catalog.filter { $0.isLight }.count)
                    Spacer()
                }
            }

            // 2-column terminal theme cards grid
            let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]
            LazyVGrid(columns: columns, spacing: 12) {
                ForEach(filteredThemes) { candidate in
                    themeCard(candidate)
                }
            }
        }
    }

    private var preserveNativeCLIColorsCard: some View {
        Toggle(isOn: Binding(
            get: { settings.preserveNativeCLIColors },
            set: { next in
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                withAnimation(.easeInOut(duration: 0.16)) {
                    settings.preserveNativeCLIColors = next
                }
            }
        )) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Preserve native CLI text colors")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.swiftUIForeground)
                Text("Keep native syntax colors from Claude Code, Antigravity, Codex and other CLIs; themes only adjust window background and cursor.")
                    .font(.caption)
                    .foregroundStyle(theme.swiftUIMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .tint(theme.swiftUIAccent)
        .padding(14)
        .background(theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(settings.preserveNativeCLIColors ? theme.swiftUIAccent.opacity(0.45) : theme.swiftUIBorder, lineWidth: 1)
        )
        .accessibilityIdentifier("theme-preserve-cli-colors")
    }

    // MARK: dual terminal slot card

    private func slotCard(slot: TerminalSettings.Slot, symbol: String, title: LocalizedStringKey, bound: TerminalTheme) -> some View {
        let editing = selectedSlot == slot
        let currentlyActive = (activeSlot == slot)

        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            withAnimation(.easeInOut(duration: 0.18)) {
                selectedSlot = slot
                // In manual mode, switching slot also switches active Day/Night mode right away.
                // In Follow System mode, keep Follow System intact and immediately update the live preview below.
                if settings.appearanceMode != .system {
                    settings.appearanceMode = (slot == .day ? .day : .night)
                }
            }
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 5) {
                    Image(systemName: symbol)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(slot == .day ? Color.orange : theme.swiftUIAccent)
                    Text(title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(theme.swiftUIForeground)
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    if currentlyActive {
                        Circle().fill(Color.green).frame(width: 7, height: 7)
                    }
                }

                HStack(spacing: 7) {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(bound.swiftUIBackground)
                        .frame(width: 26, height: 20)
                        .overlay(
                            HStack(spacing: 2) {
                                Circle().fill(bound.effectivePreviewColor(ansiIndex: 1, preserveNativeCLIColors: settings.preserveNativeCLIColors)).frame(width: 4, height: 4)
                                Circle().fill(bound.effectivePreviewColor(ansiIndex: 2, preserveNativeCLIColors: settings.preserveNativeCLIColors)).frame(width: 4, height: 4)
                                Circle().fill(bound.swiftUIAccent).frame(width: 4, height: 4)
                            }
                        )
                        .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(bound.swiftUIBorder, lineWidth: 0.8))

                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: bound.name)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(theme.swiftUIForeground)
                            .lineLimit(1)
                        HStack(spacing: 4) {
                            if editing {
                                Text("Editing")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(theme.swiftUIAccent)
                            } else if currentlyActive {
                                Text("Active")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(.green)
                            } else {
                                Text(verbatim: bound.family)
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(theme.swiftUIMuted)
                            }
                        }
                        .lineLimit(1)
                    }
                }
            }
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                editing ? theme.swiftUIAccent.opacity(theme.isLight ? 0.08 : 0.14) : theme.swiftUISurfaceElevated,
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(editing ? theme.swiftUIAccent : theme.swiftUIBorder, lineWidth: editing ? 2 : 1)
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("theme-slot-\(slot.rawValue)")
    }

    // MARK: live terminal window preview

    private var liveTerminalPreviewCard: some View {
        let preview = editingTheme
        let keepCLI = settings.preserveNativeCLIColors
        let fg = preview.effectiveSwiftUIForeground(preserveNativeCLIColors: keepCLI)
        let red = preview.effectivePreviewColor(ansiIndex: 1, preserveNativeCLIColors: keepCLI)
        let green = preview.effectivePreviewColor(ansiIndex: 2, preserveNativeCLIColors: keepCLI)
        let yellow = preview.effectivePreviewColor(ansiIndex: 3, preserveNativeCLIColors: keepCLI)
        let blue = preview.effectivePreviewColor(ansiIndex: 4, preserveNativeCLIColors: keepCLI)
        let magenta = preview.effectivePreviewColor(ansiIndex: 5, preserveNativeCLIColors: keepCLI)
        let cyan = preview.effectivePreviewColor(ansiIndex: 6, preserveNativeCLIColors: keepCLI)
        let showModeSwitchHint = settings.appearanceMode == .system && selectedSlot != activeSlot

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Circle().fill(red).frame(width: 8, height: 8)
                Circle().fill(yellow).frame(width: 8, height: 8)
                Circle().fill(green).frame(width: 8, height: 8)

                Text(selectedSlot == .day ? "Day terminal" : "Night terminal")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(preview.swiftUIForeground)
                    .padding(.leading, 2)
                Text(verbatim: "· \(preview.name)")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(preview.swiftUIMuted)
                    .lineLimit(1)

                Spacer(minLength: 4)

                if showModeSwitchHint {
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            settings.appearanceMode = (selectedSlot == .day ? .day : .night)
                        }
                    } label: {
                        Text(selectedSlot == .day ? "Preview as Day" : "Preview as Night")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(preview.swiftUIAccent)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(preview.swiftUIAccent.opacity(0.16), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("theme-preview-switch-mode")
                } else {
                    Text(keepCLI ? "Native CLI colors" : "Theme palette")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(keepCLI ? green : preview.swiftUIAccent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background((keepCLI ? green : preview.swiftUIAccent).opacity(0.15), in: Capsule())
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(preview.swiftUISurface)

            VStack(alignment: .leading, spacing: 4) {
                (Text(verbatim: "claude ").foregroundStyle(Color(red: 217 / 255, green: 119 / 255, blue: 87 / 255))
                 + Text(verbatim: "❯ ").foregroundStyle(magenta)
                 + Text(verbatim: "Fix terminal color contrast").foregroundStyle(fg))

                (Text(verbatim: "● ").foregroundStyle(cyan)
                 + Text(verbatim: "Updated ").foregroundStyle(fg)
                 + Text(verbatim: "TerminalHost.swift ").foregroundStyle(blue)
                 + Text(verbatim: "+42 ").foregroundStyle(green)
                 + Text(verbatim: "-11").foregroundStyle(red))

                (Text(verbatim: "✓ ").foregroundStyle(green)
                 + Text(verbatim: "codex / agy / claude ").foregroundStyle(yellow)
                 + Text(verbatim: "CLI colors preserved").foregroundStyle(fg))
            }
            .font(.system(size: 11.5, design: .monospaced))
            .lineSpacing(2)
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(preview.swiftUIBackground)
        }
        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(theme.swiftUIBorder, lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("theme-live-terminal-preview")
    }

    // MARK: filter pill

    private func filterPill(_ value: Filter, title: LocalizedStringKey, count: Int) -> some View {
        let selected = filter == value
        return Button { filter = value } label: {
            HStack(spacing: 4) {
                Text(title)
                Text(verbatim: "\(count)")
                    .font(.caption2.monospacedDigit())
                    .opacity(0.8)
            }
            .font(.caption.weight(selected ? .semibold : .medium))
            .foregroundStyle(selected ? Color.white : theme.swiftUIForeground)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(selected ? theme.swiftUIAccent : theme.swiftUISurfaceElevated, in: Capsule())
            .overlay(Capsule().strokeBorder(selected ? Color.clear : theme.swiftUIBorder, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("theme-filter-\(value.rawValue)")
    }

    // MARK: terminal theme card

    private func themeCard(_ candidate: TerminalTheme) -> some View {
        let isActive = settings.activeTheme.id == candidate.id
        let isDay = settings.dayThemeID == candidate.id
        let isNight = settings.nightThemeID == candidate.id
        let isEditingSlotMatch = (selectedSlot == .day ? isDay : isNight)
        let isDefault = candidate.id == TerminalTheme.defaultDayID || candidate.id == TerminalTheme.defaultNightID
        let keepCLI = settings.preserveNativeCLIColors

        let fg = candidate.effectiveSwiftUIForeground(preserveNativeCLIColors: keepCLI)
        let red = candidate.effectivePreviewColor(ansiIndex: 1, preserveNativeCLIColors: keepCLI)
        let green = candidate.effectivePreviewColor(ansiIndex: 2, preserveNativeCLIColors: keepCLI)
        let yellow = candidate.effectivePreviewColor(ansiIndex: 3, preserveNativeCLIColors: keepCLI)
        let blue = candidate.effectivePreviewColor(ansiIndex: 4, preserveNativeCLIColors: keepCLI)
        let magenta = candidate.effectivePreviewColor(ansiIndex: 5, preserveNativeCLIColors: keepCLI)
        let cyan = candidate.effectivePreviewColor(ansiIndex: 6, preserveNativeCLIColors: keepCLI)

        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            withAnimation(.easeInOut(duration: 0.16)) {
                settings.assign(candidate, to: selectedSlot)
            }
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                // 1. Simulated terminal code preview
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 4) {
                        Circle().fill(red).frame(width: 6, height: 6)
                        Circle().fill(yellow).frame(width: 6, height: 6)
                        Circle().fill(green).frame(width: 6, height: 6)
                        Spacer()
                        Text(verbatim: candidate.isLight ? "LIGHT" : "DARK")
                            .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(candidate.swiftUIMuted)
                    }
                    .padding(.bottom, 3)

                    (Text(verbatim: "$ ").foregroundStyle(green)
                     + Text(verbatim: "git ").foregroundStyle(fg)
                     + Text(verbatim: "status").foregroundStyle(cyan))
                        .font(.system(size: 10, design: .monospaced))
                        .lineLimit(1)

                    (Text(verbatim: "func ").foregroundStyle(magenta)
                     + Text(verbatim: "vibe").foregroundStyle(blue)
                     + Text(verbatim: "() -> ").foregroundStyle(fg)
                     + Text(verbatim: "Bool").foregroundStyle(yellow))
                        .font(.system(size: 10, design: .monospaced))
                        .lineLimit(1)

                    (Text(verbatim: "✓ ").foregroundStyle(green)
                     + Text(verbatim: "24 passed").foregroundStyle(fg))
                        .font(.system(size: 10, design: .monospaced))
                        .lineLimit(1)
                }
                .padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(candidate.swiftUIBackground)

                // 2. Palette dots + title + family + badges
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 4) {
                        ForEach(Array(candidate.corePalette8.enumerated()), id: \.offset) { _, swatch in
                            Circle()
                                .fill(swatch)
                                .frame(width: 11, height: 11)
                                .overlay(Circle().strokeBorder(candidate.swiftUIBorder, lineWidth: 0.5))
                        }
                        Spacer(minLength: 0)
                        if isEditingSlotMatch {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(theme.swiftUIAccent)
                        }
                    }

                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: candidate.name)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(theme.swiftUIForeground)
                            .lineLimit(1)
                        Text(verbatim: candidate.family)
                            .font(.system(size: 10))
                            .foregroundStyle(theme.swiftUIMuted)
                            .lineLimit(1)
                    }

                    // Status badges: Active / Day / Night / Default
                    HStack(spacing: 4) {
                        if isActive {
                            badge("Active", fill: theme.swiftUIAccent, fg: .white)
                        }
                        if isDay {
                            badge("Day", fill: Color.orange.opacity(0.22), fg: Color.orange)
                        }
                        if isNight {
                            badge("Night", fill: Color.indigo.opacity(0.28), fg: theme.isLight ? .indigo : Color(red: 165 / 255, green: 180 / 255, blue: 252 / 255))
                        }
                        if isDefault && !isActive && !isDay && !isNight {
                            badge("Default", fill: theme.swiftUIBorder.opacity(0.5), fg: theme.swiftUIMuted)
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: 16)
                }
                .padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(theme.swiftUISurfaceElevated)
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(isEditingSlotMatch ? theme.swiftUIAccent : theme.swiftUIBorder, lineWidth: isEditingSlotMatch ? 2 : 1)
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("theme-card-\(candidate.id)")
    }

    private func badge(_ text: LocalizedStringKey, fill: Color, fg: Color) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(fg)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(fill, in: Capsule())
    }
}

private struct ThemeGalleryNavChrome: ViewModifier {
    let embedded: Bool
    let theme: AppTheme

    func body(content: Content) -> some View {
        if embedded {
            content
        } else {
            content
                .navigationTitle("Themes")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar(.visible, for: .navigationBar)
                .toolbarBackground(theme.swiftUISurface, for: .navigationBar)
                .toolbarBackground(.visible, for: .navigationBar)
                .toolbarColorScheme(theme.isLight ? .light : .dark, for: .navigationBar)
        }
    }
}
