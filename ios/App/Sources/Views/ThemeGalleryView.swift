import SwiftUI

/// Global + Terminal theme gallery:
/// - Appearance mode selector (Follow System / Day / Night)
/// - Day & Night dual configuration slots
/// - Filter tabs: All / Dark / Light
/// - 2-column grid of rich theme cards (simulated syntax-highlighted terminal preview, 8-color palette dots,
///   theme name & family, and Default / Day / Night / Active badges).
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

    private var filteredThemes: [TerminalTheme] {
        switch filter {
        case .all: TerminalTheme.catalog
        case .dark: TerminalTheme.catalog.filter { !$0.isLight }
        case .light: TerminalTheme.catalog.filter { $0.isLight }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // 1. Auto-switch / manual appearance mode
                Picker("Appearance mode", selection: Binding(
                    get: { settings.appearanceMode },
                    set: { mode in
                        settings.appearanceMode = mode
                        if mode == .day { selectedSlot = .day }
                        else if mode == .night { selectedSlot = .night }
                    }
                )) {
                    Text("Follow system").tag(TerminalSettings.AppearanceMode.system)
                    Text("Day").tag(TerminalSettings.AppearanceMode.day)
                    Text("Night").tag(TerminalSettings.AppearanceMode.night)
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("theme-mode-picker")

                // 2. Day / Night dual configuration slots
                HStack(spacing: 10) {
                    slotCard(slot: .day, symbol: "sun.max.fill", title: "Day theme", bound: settings.dayTheme)
                    slotCard(slot: .night, symbol: "moon.stars.fill", title: "Night theme", bound: settings.nightTheme)
                }

                // 3. All / Dark / Light filter pills
                HStack(spacing: 8) {
                    filterPill(.all, title: "All", count: TerminalTheme.catalog.count)
                    filterPill(.dark, title: "Dark", count: TerminalTheme.catalog.filter { !$0.isLight }.count)
                    filterPill(.light, title: "Light", count: TerminalTheme.catalog.filter { $0.isLight }.count)
                    Spacer()
                }

                // 4. 2-column theme cards grid
                let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(filteredThemes) { candidate in
                        themeCard(candidate)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .padding(.bottom, 84)
        }
        .background(theme.swiftUIBackground.ignoresSafeArea())
        .modifier(ThemeGalleryNavChrome(embedded: embedded, theme: theme))
        .onAppear {
            selectedSlot = settings.isAppLight ? .day : .night
        }
    }

    // MARK: dual slot card

    private func slotCard(slot: TerminalSettings.Slot, symbol: String, title: LocalizedStringKey, bound: TerminalTheme) -> some View {
        let editing = selectedSlot == slot
        let currentlyActive = (slot == .day && settings.activeTheme.id == settings.dayThemeID && (settings.appearanceMode == .day || (settings.appearanceMode == .system && settings.systemIsLight)))
            || (slot == .night && settings.activeTheme.id == settings.nightThemeID && (settings.appearanceMode == .night || (settings.appearanceMode == .system && !settings.systemIsLight)))

        return Button {
            selectedSlot = slot
            // If user is in manual mode, switching slot immediately previews that mode too.
            if settings.appearanceMode != .system {
                settings.appearanceMode = (slot == .day ? .day : .night)
            }
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: symbol)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(slot == .day ? Color.orange : theme.swiftUIAccent)
                    Text(title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(theme.swiftUIForeground)
                    Spacer()
                    if currentlyActive {
                        Circle().fill(Color.green).frame(width: 7, height: 7)
                    }
                }
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(bound.swiftUIBackground)
                        .frame(width: 24, height: 18)
                        .overlay(
                            HStack(spacing: 2) {
                                Circle().fill(bound.previewRed).frame(width: 4, height: 4)
                                Circle().fill(bound.previewGreen).frame(width: 4, height: 4)
                                Circle().fill(bound.swiftUIAccent).frame(width: 4, height: 4)
                            }
                        )
                        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(bound.swiftUIBorder, lineWidth: 0.8))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: bound.name)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(theme.swiftUIForeground)
                            .lineLimit(1)
                        Text(verbatim: bound.family)
                            .font(.system(size: 10))
                            .foregroundStyle(theme.swiftUIMuted)
                            .lineLimit(1)
                    }
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(editing ? theme.swiftUIAccent : theme.swiftUIBorder, lineWidth: editing ? 2 : 1)
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("theme-slot-\(slot.rawValue)")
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

    // MARK: theme card

    private func themeCard(_ candidate: TerminalTheme) -> some View {
        let isActive = settings.activeTheme.id == candidate.id
        let isDay = settings.dayThemeID == candidate.id
        let isNight = settings.nightThemeID == candidate.id
        let isDefault = candidate.id == TerminalTheme.defaultDayID || candidate.id == TerminalTheme.defaultNightID

        return Button {
            settings.assign(candidate, to: selectedSlot)
            // Make the visual linkage immediately felt if the user tapped a theme for the non-active slot.
            if settings.appearanceMode == .system {
                let slotMatchesSystem = (selectedSlot == .day && settings.systemIsLight) || (selectedSlot == .night && !settings.systemIsLight)
                if !slotMatchesSystem {
                    settings.appearanceMode = (selectedSlot == .day ? .day : .night)
                }
            }
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                // 1. Simulated terminal code preview
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 4) {
                        Circle().fill(candidate.previewRed).frame(width: 6, height: 6)
                        Circle().fill(candidate.previewYellow).frame(width: 6, height: 6)
                        Circle().fill(candidate.previewGreen).frame(width: 6, height: 6)
                        Spacer()
                        Text(verbatim: candidate.isLight ? "LIGHT" : "DARK")
                            .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(candidate.swiftUIMuted)
                    }
                    .padding(.bottom, 3)

                    (Text(verbatim: "$ ").foregroundStyle(candidate.previewGreen)
                     + Text(verbatim: "git ").foregroundStyle(candidate.swiftUIForeground)
                     + Text(verbatim: "status").foregroundStyle(candidate.previewCyan))
                        .font(.system(size: 10, design: .monospaced))
                        .lineLimit(1)

                    (Text(verbatim: "func ").foregroundStyle(candidate.previewMagenta)
                     + Text(verbatim: "vibe").foregroundStyle(candidate.previewBlue)
                     + Text(verbatim: "() -> ").foregroundStyle(candidate.swiftUIForeground)
                     + Text(verbatim: "Bool").foregroundStyle(candidate.previewYellow))
                        .font(.system(size: 10, design: .monospaced))
                        .lineLimit(1)

                    (Text(verbatim: "✓ ").foregroundStyle(candidate.previewGreen)
                     + Text(verbatim: "24 passed").foregroundStyle(candidate.swiftUIForeground))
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
                    .strokeBorder(isActive ? theme.swiftUIAccent : theme.swiftUIBorder, lineWidth: isActive ? 2 : 1)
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
