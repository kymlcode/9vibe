import SwiftUI
import UIKit

/// Settings -> Appearance ("主题配色") redesigned 1:1 after T3 Code Mobile (`SettingsAppearanceRouteScreen.tsx`,
/// `ThemeAppearanceSection.tsx`, `AppearancePreviews.tsx`, `TerminalAppearanceSection.tsx`):
/// 1. **Color scheme** — 3 interactive mini-phone preview cards (`System` split Light/Dark, `Light`, `Dark`).
/// 2. **Themes** — 2-column grid of T3 Code's 6 built-in themes (`T3 Code`, `T3 Chat`, `Grove`, `Ocean`, `Ember`, `Iris`),
///    each with dual radial-glow Light/Dark orbs (`PreviewOrb`) + active primary ring + `sun.max`/`moon` badge.
/// 3. **Terminal** — clean T3 grouped card with live terminal preview, font size control, native CLI color toggle,
///    and compact Day/Night terminal palette selector.
struct ThemeGalleryView: View {
    enum Filter: String, CaseIterable, Identifiable {
        case all, dark, light
        var id: String { rawValue }
    }

    var embedded: Bool = false

    private var settings: TerminalSettings { TerminalSettings.shared }
    @State private var selectedSlot: TerminalSettings.Slot = .night
    @State private var filter: Filter = .all
    @State private var showAllTerminalSchemes = false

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
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 26) {
                colorSchemeSection
                themesGridSection
                terminalAppearanceSection
            }
            .padding(.horizontal, 18)
            .padding(.top, 14)
            .padding(.bottom, 96)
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

    // MARK: 1. Color scheme (T3 Code `ModeCard` + `ModePreview`)

    private var colorSchemeSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionLabel("Color scheme")

            HStack(spacing: 10) {
                modeCard(mode: .system, label: "System", id: "theme-mode-system")
                modeCard(mode: .day, label: "Light", id: "theme-mode-day")
                modeCard(mode: .night, label: "Dark", id: "theme-mode-night")
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("theme-mode-picker")
        }
    }

    private func modeCard(mode: TerminalSettings.AppearanceMode, label: LocalizedStringKey, id: String) -> some View {
        let selected = settings.appearanceMode == mode
        return Button {
            UISelectionFeedbackGenerator().selectionChanged()
            withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                settings.appearanceMode = mode
                switch mode {
                case .day: selectedSlot = .day
                case .night: selectedSlot = .night
                case .system: selectedSlot = settings.systemIsLight ? .day : .night
                }
            }
        } label: {
            VStack(spacing: 9) {
                T3PhoneModePreview(
                    mode: mode,
                    lightSpec: settings.lightAppPreset.lightPreview,
                    darkSpec: settings.darkAppPreset.darkPreview,
                    bezelBorder: theme.swiftUIBorder,
                    bezelFill: theme.swiftUISurface
                )

                Text(label)
                    .font(.system(size: 14, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? theme.swiftUIForeground : theme.swiftUIMuted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(selected ? theme.swiftUIAccent.opacity(theme.isLight ? 0.08 : 0.14) : theme.swiftUISurfaceElevated)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(selected ? theme.swiftUIAccent : theme.swiftUIBorder.opacity(0.85), lineWidth: selected ? 2 : 1)
            )
        }
        .buttonStyle(T3PressableScaleStyle(scale: 0.97))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(id)
    }

    // MARK: 2. Themes (T3 Code `ThemeCard` + dual `PreviewOrb`)

    private var themesGridSection: some View {
        let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]
        return VStack(alignment: .leading, spacing: 10) {
            sectionLabel("Themes")

            LazyVGrid(columns: columns, spacing: 12) {
                ForEach(AppThemePreset.catalog) { preset in
                    t3PresetCard(preset)
                }
            }
        }
    }

    private func t3PresetCard(_ preset: AppThemePreset) -> some View {
        let lightSelected = settings.lightAppPresetID == preset.id
        let darkSelected = settings.darkAppPresetID == preset.id
        let bothSelected = lightSelected && darkSelected

        return ZStack {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(bothSelected ? theme.swiftUIAccent.opacity(theme.isLight ? 0.07 : 0.12) : theme.swiftUISurfaceElevated)
                .overlay(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .strokeBorder(
                            (lightSelected || darkSelected) ? theme.swiftUIAccent.opacity(bothSelected ? 0.9 : 0.45) : theme.swiftUIBorder.opacity(0.85),
                            lineWidth: bothSelected ? 1.6 : 1
                        )
                )
                .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .onTapGesture {
                    UISelectionFeedbackGenerator().selectionChanged()
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                        settings.assignAppPreset(preset.id, to: nil)
                    }
                }

            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    orbChoiceButton(
                        preset: preset,
                        slot: .day,
                        selected: lightSelected
                    )
                    orbChoiceButton(
                        preset: preset,
                        slot: .night,
                        selected: darkSelected
                    )
                }
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.top, 2)

                Text(verbatim: preset.name)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(theme.swiftUIForeground)
                    .lineLimit(1)
                    .padding(.horizontal, 6)
                    .allowsHitTesting(false)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 14)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("app-theme-preset-\(preset.id)")
    }

    private func orbChoiceButton(preset: AppThemePreset, slot: TerminalSettings.Slot, selected: Bool) -> some View {
        let isLightOrb = (slot == .day)
        let spec = isLightOrb ? preset.lightPreview : preset.darkPreview
        return Button {
            UISelectionFeedbackGenerator().selectionChanged()
            withAnimation(.spring(response: 0.26, dampingFraction: 0.84)) {
                settings.assignAppPreset(preset.id, to: slot)
            }
        } label: {
            ZStack(alignment: .bottomTrailing) {
                ZStack {
                    T3ThemePreviewOrb(spec: spec, isLight: isLightOrb)
                        .frame(width: 52, height: 52)

                    Circle()
                        .strokeBorder(selected ? theme.swiftUIAccent : Color.clear, lineWidth: 2.5)
                        .frame(width: 60, height: 60)
                }
                .frame(width: 60, height: 60)

                if selected {
                    ZStack {
                        Circle()
                            .fill(theme.swiftUISurfaceElevated)
                        Circle()
                            .strokeBorder(theme.swiftUIBorder, lineWidth: 1)
                        Image(systemName: isLightOrb ? "sun.max" : "moon")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(theme.swiftUIAccent)
                    }
                    .frame(width: 20, height: 20)
                    .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
                    .offset(x: 1, y: 1)
                    .transition(.scale(scale: 0.7).combined(with: .opacity))
                }
            }
        }
        .buttonStyle(T3PressableScaleStyle(scale: 0.94))
        .accessibilityLabel(isLightOrb ? Text("\(preset.name) Light") : Text("\(preset.name) Dark"))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("app-theme-orb-\(preset.id)-\(isLightOrb ? "light" : "dark")")
    }

    // MARK: 3. Terminal (T3 Code `TerminalAppearanceSection` + `AppearancePreviews`)

    private var terminalAppearanceSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionLabel("Terminal")

            VStack(alignment: .leading, spacing: 0) {
                liveTerminalPreviewCard

                rowDivider

                fontSizeRow

                rowDivider

                preserveNativeCLIColorsRow

                rowDivider

                terminalSlotsAndCatalogBlock
            }
            .background(theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(theme.swiftUIBorder.opacity(0.85), lineWidth: 1)
            )
        }
    }

    private var rowDivider: some View {
        Rectangle()
            .fill(theme.swiftUIBorder.opacity(0.65))
            .frame(height: 0.6)
    }

    private var liveTerminalPreviewCard: some View {
        let preview = editingTheme
        let keepCLI = settings.preserveNativeCLIColors
        let fg = preview.effectiveSwiftUIForeground(preserveNativeCLIColors: keepCLI)
        let red = preview.effectivePreviewColor(ansiIndex: 1, preserveNativeCLIColors: keepCLI)
        let green = preview.effectivePreviewColor(ansiIndex: 2, preserveNativeCLIColors: keepCLI)
        let yellow = preview.effectivePreviewColor(ansiIndex: 3, preserveNativeCLIColors: keepCLI)
        let blue = preview.effectivePreviewColor(ansiIndex: 4, preserveNativeCLIColors: keepCLI)
        let cyan = preview.effectivePreviewColor(ansiIndex: 6, preserveNativeCLIColors: keepCLI)
        let previewFont = CGFloat(min(max(settings.fontSize, 11), 17))

        return VStack(alignment: .leading, spacing: 5) {
            (Text(verbatim: "→ ").foregroundStyle(green)
             + Text(verbatim: "tao ").foregroundStyle(cyan)
             + Text(verbatim: "git:(").foregroundStyle(blue)
             + Text(verbatim: "main").foregroundStyle(red)
             + Text(verbatim: ") ").foregroundStyle(blue)
             + Text(verbatim: "✗ ").foregroundStyle(yellow)
             + Text(verbatim: "swift test").foregroundStyle(fg))

            (Text(verbatim: "✓ 85 passed").foregroundStyle(green)
             + Text(verbatim: "  △ 0 warnings").foregroundStyle(yellow)
             + Text(verbatim: "  ✗ 0 failed").foregroundStyle(preview.swiftUIMuted))

            HStack(spacing: 6) {
                Text(verbatim: " READY ")
                    .font(.system(size: max(10, previewFont - 1.5), weight: .bold, design: .monospaced))
                    .foregroundStyle(preview.swiftUIBackground)
                    .padding(.horizontal, 3)
                    .padding(.vertical, 1)
                    .background(green, in: RoundedRectangle(cornerRadius: 3, style: .continuous))
                Text(verbatim: "\(preview.name)")
                    .foregroundStyle(preview.swiftUIMuted)
                Text(verbatim: "▏")
                    .foregroundStyle(preview.swiftUIAccent)
            }
        }
        .font(.system(size: previewFont, design: .monospaced))
        .lineSpacing(3)
        .padding(.horizontal, 16)
        .padding(.vertical, 15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(preview.swiftUIBackground)
        .clipShape(
            UnevenRoundedRectangle(
                topLeadingRadius: 20,
                bottomLeadingRadius: 0,
                bottomTrailingRadius: 0,
                topTrailingRadius: 20,
                style: .continuous
            )
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("theme-live-terminal-preview")
    }

    private var fontSizeRow: some View {
        HStack(spacing: 12) {
            Image(systemName: "textformat.size")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(theme.swiftUIMuted)
                .frame(width: 22)

            Text("Font size")
                .font(.system(size: 15, weight: .regular))
                .foregroundStyle(theme.swiftUIForeground)

            Spacer(minLength: 8)

            Text(verbatim: "\(Int(settings.fontSize)) pt")
                .font(.system(size: 13, weight: .medium, design: .monospaced))
                .foregroundStyle(theme.swiftUIMuted)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(theme.swiftUISurface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))

            HStack(spacing: 0) {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    settings.fontSize = max(TerminalSettings.minFontSize, settings.fontSize - 1)
                } label: {
                    Image(systemName: "minus")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(settings.fontSize <= TerminalSettings.minFontSize ? theme.swiftUIMuted.opacity(0.4) : theme.swiftUIForeground)
                        .frame(width: 34, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(settings.fontSize <= TerminalSettings.minFontSize)

                Rectangle()
                    .fill(theme.swiftUIBorder)
                    .frame(width: 0.6, height: 16)

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    settings.fontSize = min(TerminalSettings.maxFontSize, settings.fontSize + 1)
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(settings.fontSize >= TerminalSettings.maxFontSize ? theme.swiftUIMuted.opacity(0.4) : theme.swiftUIForeground)
                        .frame(width: 34, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(settings.fontSize >= TerminalSettings.maxFontSize)
            }
            .background(theme.swiftUISurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 0.8))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var preserveNativeCLIColorsRow: some View {
        Toggle(isOn: Binding(
            get: { settings.preserveNativeCLIColors },
            set: { next in
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                withAnimation(.easeInOut(duration: 0.16)) {
                    settings.preserveNativeCLIColors = next
                }
            }
        )) {
            HStack(spacing: 12) {
                Image(systemName: "terminal")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(theme.swiftUIMuted)
                    .frame(width: 22)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Preserve native CLI text colors")
                        .font(.system(size: 15, weight: .regular))
                        .foregroundStyle(theme.swiftUIForeground)
                    Text("Keep Claude, Codex, and Antigravity syntax colors")
                        .font(.caption)
                        .foregroundStyle(theme.swiftUIMuted)
                        .lineLimit(1)
                }
            }
        }
        .tint(theme.swiftUIAccent)
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .accessibilityIdentifier("theme-preserve-cli-colors")
    }

    private var terminalSlotsAndCatalogBlock: some View {
        let visibleCandidates = showAllTerminalSchemes ? filteredThemes : Array(filteredThemes.prefix(6))
        let columns = [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                slotCard(slot: .day, symbol: "sun.max", title: "Day terminal", bound: settings.dayTheme)
                slotCard(slot: .night, symbol: "moon", title: "Night terminal", bound: settings.nightTheme)
            }

            HStack(spacing: 6) {
                filterPill(.all, title: "All", count: TerminalTheme.catalog.count)
                filterPill(.dark, title: "Dark", count: TerminalTheme.catalog.filter { !$0.isLight }.count)
                filterPill(.light, title: "Light", count: TerminalTheme.catalog.filter { $0.isLight }.count)
                Spacer()
                if filteredThemes.count > 6 {
                    Button {
                        withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
                            showAllTerminalSchemes.toggle()
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Text(showAllTerminalSchemes ? "Show less" : "All \(filteredThemes.count)")
                                .font(.caption.weight(.medium))
                            Image(systemName: showAllTerminalSchemes ? "chevron.up" : "chevron.down")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .foregroundStyle(theme.swiftUIAccent)
                    }
                    .buttonStyle(.plain)
                }
            }

            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(visibleCandidates) { candidate in
                    themeCard(candidate)
                }
            }
        }
        .padding(14)
    }

    private func slotCard(slot: TerminalSettings.Slot, symbol: String, title: LocalizedStringKey, bound: TerminalTheme) -> some View {
        let editing = selectedSlot == slot
        return Button {
            UISelectionFeedbackGenerator().selectionChanged()
            withAnimation(.easeInOut(duration: 0.18)) {
                selectedSlot = slot
            }
        } label: {
            HStack(spacing: 8) {
                Circle()
                    .fill(bound.swiftUIBackground)
                    .frame(width: 24, height: 24)
                    .overlay(
                        Circle()
                            .fill(bound.swiftUIAccent)
                            .frame(width: 8, height: 8)
                    )
                    .overlay(Circle().strokeBorder(bound.swiftUIBorder, lineWidth: 1))

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Image(systemName: symbol)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(editing ? theme.swiftUIAccent : theme.swiftUIMuted)
                        Text(title)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(theme.swiftUIMuted)
                            .lineLimit(1)
                    }
                    Text(verbatim: bound.name)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(theme.swiftUIForeground)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                editing ? theme.swiftUIAccent.opacity(theme.isLight ? 0.09 : 0.15) : theme.swiftUISurface,
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(editing ? theme.swiftUIAccent : theme.swiftUIBorder.opacity(0.8), lineWidth: editing ? 1.5 : 0.8)
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("theme-slot-\(slot.rawValue)")
    }

    private func filterPill(_ value: Filter, title: LocalizedStringKey, count: Int) -> some View {
        let selected = filter == value
        return Button {
            UISelectionFeedbackGenerator().selectionChanged()
            withAnimation(.easeInOut(duration: 0.16)) {
                filter = value
            }
        } label: {
            HStack(spacing: 4) {
                Text(title)
                Text(verbatim: "\(count)")
                    .font(.caption2.monospacedDigit())
                    .opacity(0.75)
            }
            .font(.caption.weight(selected ? .semibold : .medium))
            .foregroundStyle(selected ? theme.swiftUIForeground : theme.swiftUIMuted)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(selected ? theme.swiftUISurface : Color.clear, in: Capsule())
            .overlay(Capsule().strokeBorder(selected ? theme.swiftUIBorder : Color.clear, lineWidth: 0.8))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("theme-filter-\(value.rawValue)")
    }

    private func themeCard(_ candidate: TerminalTheme) -> some View {
        let isEditingSlotMatch = (selectedSlot == .day ? settings.dayThemeID : settings.nightThemeID) == candidate.id

        return Button {
            UISelectionFeedbackGenerator().selectionChanged()
            withAnimation(.easeInOut(duration: 0.16)) {
                settings.assign(candidate, to: selectedSlot)
            }
        } label: {
            HStack(spacing: 9) {
                ZStack {
                    Circle()
                        .fill(candidate.swiftUIBackground)
                    HStack(spacing: 2) {
                        Circle().fill(candidate.previewGreen).frame(width: 4.5, height: 4.5)
                        Circle().fill(candidate.swiftUIAccent).frame(width: 4.5, height: 4.5)
                    }
                }
                .frame(width: 26, height: 26)
                .overlay(Circle().strokeBorder(candidate.swiftUIBorder, lineWidth: 0.9))

                VStack(alignment: .leading, spacing: 1.5) {
                    Text(verbatim: candidate.name)
                        .font(.system(size: 12.5, weight: isEditingSlotMatch ? .semibold : .medium))
                        .foregroundStyle(theme.swiftUIForeground)
                        .lineLimit(1)
                    Text(verbatim: candidate.isLight ? String(appLocalized: "Light") : String(appLocalized: "Dark"))
                        .font(.system(size: 10))
                        .foregroundStyle(theme.swiftUIMuted)
                        .lineLimit(1)
                }

                Spacer(minLength: 2)

                if isEditingSlotMatch {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(theme.swiftUIAccent)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                isEditingSlotMatch ? theme.swiftUIAccent.opacity(theme.isLight ? 0.08 : 0.14) : theme.swiftUISurface,
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(isEditingSlotMatch ? theme.swiftUIAccent : theme.swiftUIBorder.opacity(0.7), lineWidth: isEditingSlotMatch ? 1.5 : 0.8)
            )
        }
        .buttonStyle(T3PressableScaleStyle(scale: 0.97))
        .accessibilityIdentifier("theme-card-\(candidate.id)")
    }

    private func sectionLabel(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(.system(size: 13.5, weight: .medium))
            .foregroundStyle(theme.swiftUIMuted)
            .padding(.horizontal, 4)
    }
}

// MARK: - 1:1 T3 Code `PreviewOrb` (`THEME_PREVIEW_RENDER_SPECS` radial glow orb)

private struct T3ThemePreviewOrb: View {
    let spec: AppThemePreset.PreviewSpec
    let isLight: Bool

    private var baseColor: Color {
        // Mix canvas 80% toward #FFFFFF (light) or #09090B (dark), matching `mixThemePreviewBase` in `themePreview.ts`.
        let r = Double((spec.canvas >> 16) & 0xFF) / 255.0
        let g = Double((spec.canvas >> 8) & 0xFF) / 255.0
        let b = Double(spec.canvas & 0xFF) / 255.0
        let tr = isLight ? 1.0 : (9.0 / 255.0)
        let tg = isLight ? 1.0 : (9.0 / 255.0)
        let tb = isLight ? 1.0 : (11.0 / 255.0)
        return Color(red: r * 0.8 + tr * 0.2, green: g * 0.8 + tg * 0.2, blue: b * 0.8 + tb * 0.2)
    }

    var body: some View {
        let accent = TerminalTheme.color(spec.accent)
        let action = TerminalTheme.color(spec.messageAction)
        let accentCenter = isLight ? UnitPoint(x: 0.72, y: 0.22) : UnitPoint(x: 0.28, y: 0.78)
        let actionCenter = isLight ? UnitPoint(x: 0.18, y: 0.82) : UnitPoint(x: 0.82, y: 0.18)
        let middleOpacity = isLight ? 0.72 : 0.62

        ZStack {
            baseColor

            RadialGradient(
                stops: [
                    .init(color: action.opacity(0.52), location: 0.0),
                    .init(color: action.opacity(0.0), location: 0.62),
                ],
                center: actionCenter,
                startRadius: 0,
                endRadius: 34
            )

            RadialGradient(
                stops: [
                    .init(color: accent, location: 0.0),
                    .init(color: accent.opacity(middleOpacity), location: 0.30),
                    .init(color: accent.opacity(0.0), location: 0.64),
                ],
                center: accentCenter,
                startRadius: 0,
                endRadius: 36
            )
        }
        .scaleEffect(1.12)
        .blur(radius: 2.6)
        .clipShape(Circle())
        .overlay(
            Circle()
                .strokeBorder(
                    isLight ? Color.black.opacity(0.10) : Color.white.opacity(0.15),
                    lineWidth: 1
                )
        )
        .shadow(color: .black.opacity(isLight ? 0.07 : 0.22), radius: 2, y: 1)
    }
}

// MARK: - 1:1 T3 Code Mobile `ModePreview` + `PreviewPane` (`ThemeAppearanceSection.tsx:208-271`)

private struct T3PhoneModePreview: View {
    let mode: TerminalSettings.AppearanceMode
    let lightSpec: AppThemePreset.PreviewSpec
    let darkSpec: AppThemePreset.PreviewSpec
    let bezelBorder: Color
    let bezelFill: Color

    var body: some View {
        ZStack(alignment: .bottom) {
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .fill(bezelFill)
                .overlay(
                    RoundedRectangle(cornerRadius: 15, style: .continuous)
                        .strokeBorder(bezelBorder, lineWidth: 1.4)
                )

            Group {
                switch mode {
                case .system:
                    HStack(spacing: 0) {
                        T3PhoneScreenHalf(spec: lightSpec, isLight: true, compact: true)
                        Rectangle()
                            .fill(Color.gray.opacity(0.28))
                            .frame(width: 0.8)
                        T3PhoneScreenHalf(spec: darkSpec, isLight: false, compact: true)
                    }
                case .day:
                    T3PhoneScreenHalf(spec: lightSpec, isLight: true, compact: false)
                case .night:
                    T3PhoneScreenHalf(spec: darkSpec, isLight: false, compact: false)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 11.5, style: .continuous))
            .padding(3)

            Capsule()
                .fill(Color.gray.opacity(0.45))
                .frame(width: 16, height: 3)
                .padding(.bottom, 5.5)
        }
        .frame(width: 56, height: 92)
        .accessibilityHidden(true)
    }
}

private struct T3PhoneScreenHalf: View {
    let spec: AppThemePreset.PreviewSpec
    let isLight: Bool
    let compact: Bool

    var body: some View {
        let screenBg = TerminalTheme.color(spec.canvas)
        let cardBg = TerminalTheme.color(spec.card)
        let dotColor = TerminalTheme.color(spec.primaryDot)
        let subtle = TerminalTheme.color(spec.subtleStrong)
        let bubble = TerminalTheme.color(spec.userBubble)
        let mutedBar = isLight ? Color.black.opacity(0.22) : Color.white.opacity(0.26)

        VStack(spacing: 0) {
            HStack(spacing: compact ? 2.5 : 4) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 5, height: 5)
                Capsule()
                    .fill(mutedBar)
                    .frame(height: 3.2)
            }
            .padding(.horizontal, compact ? 3.5 : 5.5)
            .padding(.top, 3)
            .frame(height: 17)
            .frame(maxWidth: .infinity)
            .background(cardBg)

            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 3.5) {
                    Capsule()
                        .fill(subtle)
                        .frame(width: compact ? 16 : 32, height: 4.5)
                    Capsule()
                        .fill(subtle.opacity(0.8))
                        .frame(width: compact ? 11 : 21, height: 4.5)
                }
                .padding(.top, 7)

                Spacer(minLength: 4)

                VStack(alignment: .trailing, spacing: 3) {
                    Capsule()
                        .fill(bubble)
                        .frame(width: compact ? 18 : 35, height: 9.5)
                    Capsule()
                        .fill(mutedBar)
                        .frame(width: compact ? 9 : 17, height: 3)
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.bottom, 10)
            }
            .padding(.horizontal, compact ? 3.5 : 5.5)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(screenBg)
        }
    }
}

private struct T3PressableScaleStyle: ButtonStyle {
    var scale: CGFloat = 0.96
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1.0)
            .animation(.spring(response: 0.2, dampingFraction: 0.78), value: configuration.isPressed)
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
