import SwiftUI
import UIKit
import VibeTransport

// MARK: - T3 Code Mobile Settings Primitives (ListSection / ListRow / ListToggleRow / SettingsScreen)

/// Matches T3 Code Mobile's `MOBILE_SHAPE.group.ios = 24` grouped card container (`ListSection.tsx`).
struct T3SettingsSection<Content: View>: View {
    let title: LocalizedStringKey?
    let footer: LocalizedStringKey?
    @ViewBuilder let content: () -> Content

    private var theme: AppTheme { TerminalSettings.shared.appTheme }

    init(
        title: LocalizedStringKey? = nil,
        footer: LocalizedStringKey? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.footer = footer
        self.content = content
    }

    var body: some View {
        let cardFill = theme.isLight ? theme.swiftUISurface : theme.swiftUISurfaceElevated
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                Text(title)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(theme.swiftUIMuted)
                    .padding(.horizontal, 8)
            }

            VStack(spacing: 0) {
                content()
            }
            .background(cardFill, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))

            if let footer {
                Text(footer)
                    .font(.footnote)
                    .foregroundStyle(theme.swiftUIMuted)
                    .padding(.horizontal, 14)
            }
        }
    }
}

/// Subtle inset separator matching T3 Code's `--color-separator` inside a grouped card.
struct T3SettingsDivider: View {
    var leadingInset: CGFloat = 52
    private var theme: AppTheme { TerminalSettings.shared.appTheme }

    var body: some View {
        Rectangle()
            .fill(theme.swiftUIBorder.opacity(theme.isLight ? 0.6 : 0.45))
            .frame(height: 0.5)
            .padding(.leading, leadingInset)
    }
}

/// Matches T3 Code Mobile's `ListRow.tsx` + `ListRowLayout.tsx`:
/// monochrome 20–22pt SF Symbol (or custom leading avatar), 56pt min height, optional subtitle,
/// trailing muted value, and subtle right chevron (`rgba(129, 129, 129, 0.42)`).
struct T3SettingsRow<Leading: View>: View {
    let label: LocalizedStringKey
    let description: LocalizedStringKey?
    let detail: String?
    let showChevron: Bool
    let isDanger: Bool
    let disabled: Bool
    let accessibilityID: String?
    let action: (() -> Void)?
    @ViewBuilder let leading: () -> Leading

    private var theme: AppTheme { TerminalSettings.shared.appTheme }

    init(
        label: LocalizedStringKey,
        description: LocalizedStringKey? = nil,
        detail: String? = nil,
        showChevron: Bool = true,
        isDanger: Bool = false,
        disabled: Bool = false,
        accessibilityID: String? = nil,
        action: (() -> Void)? = nil,
        @ViewBuilder leading: @escaping () -> Leading
    ) {
        self.label = label
        self.description = description
        self.detail = detail
        self.showChevron = showChevron
        self.isDanger = isDanger
        self.disabled = disabled
        self.accessibilityID = accessibilityID
        self.action = action
        self.leading = leading
    }

    var body: some View {
        let rowBody = HStack(spacing: 12) {
            leading()
                .frame(width: 24, height: 24)

            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                    .font(.body)
                    .foregroundStyle(isDanger ? Color.red : theme.swiftUIForeground)
                    .lineLimit(1)
                if let description {
                    Text(description)
                        .font(.footnote)
                        .foregroundStyle(theme.swiftUIMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 8)

            if let detail, !detail.isEmpty {
                Text(verbatim: detail)
                    .font(.footnote)
                    .foregroundStyle(theme.swiftUIMuted)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 160, alignment: .trailing)
            }

            if showChevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(theme.swiftUIMuted.opacity(0.45))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, description == nil ? 12 : 13)
        .frame(minHeight: description == nil ? 56 : 68)
        .opacity(disabled ? 0.45 : 1)
        .contentShape(Rectangle())

        if let action {
            Button(action: action) {
                rowBody
            }
            .buttonStyle(T3SettingsRowButtonStyle(theme: theme))
            .disabled(disabled)
            .modifier(OptionalAccessibilityID(id: accessibilityID))
        } else {
            rowBody
                .modifier(OptionalAccessibilityID(id: accessibilityID))
        }
    }
}

extension T3SettingsRow where Leading == AnyView {
    init(
        icon: String,
        label: LocalizedStringKey,
        description: LocalizedStringKey? = nil,
        detail: String? = nil,
        showChevron: Bool = true,
        isDanger: Bool = false,
        disabled: Bool = false,
        accessibilityID: String? = nil,
        action: (() -> Void)? = nil
    ) {
        self.init(
            label: label,
            description: description,
            detail: detail,
            showChevron: showChevron,
            isDanger: isDanger,
            disabled: disabled,
            accessibilityID: accessibilityID,
            action: action
        ) {
            AnyView(T3SettingsMonochromeIcon(symbol: icon, isDanger: isDanger))
        }
    }
}

private struct T3SettingsMonochromeIcon: View {
    let symbol: String
    let isDanger: Bool
    private var theme: AppTheme { TerminalSettings.shared.appTheme }

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 19, weight: .regular))
            .foregroundStyle(isDanger ? Color.red : theme.swiftUIForeground.opacity(0.92))
    }
}

/// Matches T3 Code Mobile's `SettingsSwitchRow.tsx` / `ListToggleRow.tsx`.
struct T3SettingsSwitchRow: View {
    let icon: String
    let label: LocalizedStringKey
    let subtitle: LocalizedStringKey?
    @Binding var isOn: Bool
    var disabled: Bool = false
    var accessibilityID: String? = nil

    private var theme: AppTheme { TerminalSettings.shared.appTheme }

    var body: some View {
        HStack(spacing: 12) {
            T3SettingsMonochromeIcon(symbol: icon, isDanger: false)
                .frame(width: 24, height: 24)

            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                    .font(.body)
                    .foregroundStyle(theme.swiftUIForeground)
                if let subtitle {
                    Text(subtitle)
                        .font(.footnote)
                        .foregroundStyle(theme.swiftUIMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 10)

            Toggle("", isOn: $isOn)
                .labelsHidden()
                .tint(theme.swiftUIAccent)
                .disabled(disabled)
                .accessibilityLabel(label)
                .modifier(OptionalAccessibilityID(id: accessibilityID))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(minHeight: subtitle == nil ? 56 : 68)
        .opacity(disabled ? 0.45 : 1)
    }
}

private struct T3SettingsRowButtonStyle: ButtonStyle {
    let theme: AppTheme
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                configuration.isPressed
                    ? (theme.isLight ? Color.black.opacity(0.05) : Color.white.opacity(0.06))
                    : Color.clear
            )
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

private struct OptionalAccessibilityID: ViewModifier {
    let id: String?
    func body(content: Content) -> some View {
        if let id {
            content.accessibilityIdentifier(id)
        } else {
            content
        }
    }
}

// MARK: - Root Settings Screen (1:1 Architecture with T3 Code Mobile `SettingsRouteScreen.tsx`)

struct T3SettingsRootView<CloudSyncContent: View>: View {
    @Environment(AppModel.self) private var app
    @State private var searchQuery = ""
    let onRenameComputer: (HostProfile) -> Void
    let onDeleteComputer: (HostProfile) -> Void
    @ViewBuilder let cloudSyncContent: () -> CloudSyncContent

    private var terminalSettings: TerminalSettings { TerminalSettings.shared }
    private var notifications: AgentNotificationManager { AgentNotificationManager.shared }
    private var theme: AppTheme { terminalSettings.appTheme }

    private struct IndexRowItem: Identifiable {
        let id: AppModel.SettingsSection
        let icon: String
        let label: LocalizedStringResource
        let searchTerms: [String]
        let detail: String?
    }

    private struct IndexSectionGroup: Identifiable {
        let id: String
        let title: LocalizedStringKey?
        let rows: [IndexRowItem]
    }

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.41"
    }

    private var accountDetail: String {
        if let user = app.auth.user {
            return user.email ?? user.primaryLabel
        }
        return String(appLocalized: "Sign in")
    }

    private var activePresetName: String {
        let preset = terminalSettings.isAppLight ? terminalSettings.lightAppPreset : terminalSettings.darkAppPreset
        return preset.name
    }

    private var allSections: [IndexSectionGroup] {
        [
            IndexSectionGroup(
                id: "connections",
                title: "Connections",
                rows: [
                    IndexRowItem(
                        id: .account,
                        icon: "person.crop.circle",
                        label: "TAO Account",
                        searchTerms: ["account", "profile", "sign in", "login", "email", "apple", "google", "github", "subscription", "账号", "账户", "登录", "订阅", "个人"],
                        detail: accountDetail
                    ),
                    IndexRowItem(
                        id: .computers,
                        icon: "laptopcomputer",
                        label: "Computers",
                        searchTerms: ["computers", "hosts", "environments", "mac", "clipboard", "pair", "电脑", "主机", "设备", "剪贴板", "连接"],
                        detail: "\(app.profiles.count)"
                    ),
                    IndexRowItem(
                        id: .alerts,
                        icon: "bell.badge",
                        label: "Notifications",
                        searchTerms: ["notifications", "alerts", "sound", "agent", "push", "通知", "提醒", "声音", "推送"],
                        detail: notifications.isAuthorized ? String(appLocalized: "On") : String(appLocalized: "Off")
                    ),
                ]
            ),
            IndexSectionGroup(
                id: "preferences",
                title: nil,
                rows: [
                    IndexRowItem(
                        id: .themes,
                        icon: "paintbrush",
                        label: "Appearance",
                        searchTerms: ["appearance", "theme", "themes", "dark", "light", "color", "scheme", "terminal", "外观", "主题", "配色", "深色", "浅色"],
                        detail: activePresetName
                    ),
                    IndexRowItem(
                        id: .language,
                        icon: "globe",
                        label: "Language",
                        searchTerms: ["language", "languages", "translation", "english", "chinese", "语言", "中文", "英文", "翻译"],
                        detail: AppLanguage.shared.choiceName ?? String(appLocalized: "System")
                    ),
                    IndexRowItem(
                        id: .font,
                        icon: "textformat.size",
                        label: "Terminal font",
                        searchTerms: ["font", "font size", "text", "terminal", "pt", "字体", "字号", "终端"],
                        detail: "\(Int(terminalSettings.fontSize)) pt"
                    ),
                    IndexRowItem(
                        id: .sync,
                        icon: "icloud.and.arrow.up",
                        label: "Cloud Sync",
                        searchTerms: ["cloud", "sync", "vault", "backup", "qr", "9vsync", "encrypt", "云同步", "同步", "加密", "备份"],
                        detail: app.isCloudSyncEnabled ? String(appLocalized: "On") : String(appLocalized: "Off")
                    ),
                ]
            ),
            IndexSectionGroup(
                id: "app",
                title: nil,
                rows: [
                    IndexRowItem(
                        id: .about,
                        icon: "info.circle",
                        label: "About",
                        searchTerms: ["about", "version", "legal", "terms", "privacy", "license", "关于", "版本", "条款", "隐私"],
                        detail: appVersion
                    ),
                ]
            ),
        ]
    }

    private var filteredSections: [IndexSectionGroup] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return allSections }
        return allSections.compactMap { section in
            let matched = section.rows.filter { row in
                if let detail = row.detail, detail.lowercased().contains(q) { return true }
                // The name in the app's current language too (the search terms cover only English and Chinese).
                if String(appLocalized: row.label).lowercased().contains(q) { return true }
                return row.searchTerms.contains { $0.contains(q) }
            }
            guard !matched.isEmpty else { return nil }
            return IndexSectionGroup(id: section.id, title: section.title, rows: matched)
        }
    }

    var body: some View {
        NavigationStack(path: Binding(get: { app.settingsPath }, set: { app.settingsPath = $0 })) {
            VStack(spacing: 0) {
                // T3 Code borderless Settings header + integrated search bar
                VStack(alignment: .leading, spacing: 12) {
                    Text("Settings")
                        .font(.system(size: 30, weight: .bold))
                        .foregroundStyle(theme.swiftUIForeground)
                        .padding(.horizontal, 20)
                        .padding(.top, 10)

                    settingsSearchBar
                        .padding(.horizontal, 20)
                        .padding(.bottom, 6)
                }
                .background(theme.swiftUIBackground)

                ScrollView(showsIndicators: false) {
                    if filteredSections.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 26, weight: .regular))
                                .foregroundStyle(theme.swiftUIMuted.opacity(0.7))
                                .padding(.bottom, 2)
                            Text("No results")
                                .font(.headline)
                                .foregroundStyle(theme.swiftUIForeground)
                            Text("No settings match \"\(searchQuery.trimmingCharacters(in: .whitespacesAndNewlines))\".")
                                .font(.footnote)
                                .foregroundStyle(theme.swiftUIMuted)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 64)
                        .padding(.horizontal, 32)
                    } else {
                        VStack(alignment: .leading, spacing: 18) {
                            ForEach(filteredSections) { section in
                                T3SettingsSection(title: section.title) {
                                    ForEach(Array(section.rows.enumerated()), id: \.element.id) { idx, row in
                                        if idx > 0 {
                                            T3SettingsDivider()
                                        }
                                        settingsIndexRow(row)
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 20)
                        .padding(.top, 10)
                        .padding(.bottom, 112)
                    }
                }
                .scrollDismissesKeyboard(.interactively)
            }
            .background(theme.swiftUIBackground.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: AppModel.SettingsSection.self) { destination in
                destinationView(for: destination)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings-root")
    }

    private var settingsSearchBar: some View {
        let fieldFill = theme.isLight ? theme.swiftUISurface : theme.swiftUISurfaceElevated
        return HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(theme.swiftUIMuted)
            TextField("Search settings", text: $searchQuery)
                .font(.subheadline)
                .foregroundStyle(theme.swiftUIForeground)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .accessibilityIdentifier("settings-search-field")
            if !searchQuery.isEmpty {
                Button {
                    searchQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(theme.swiftUIMuted)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 13)
        .frame(height: 40)
        .background(fieldFill, in: Capsule())
    }

    @ViewBuilder
    private func settingsIndexRow(_ row: IndexRowItem) -> some View {
        if row.id == .account, let user = app.auth.user {
            T3SettingsRow(
                label: LocalizedStringKey(row.label.key),
                detail: row.detail,
                accessibilityID: "settings-tab-\(row.id.rawValue)",
                action: { handleTap(row.id) }
            ) {
                IOSUserAvatarView(user: user, size: 25)
            }
        } else {
            T3SettingsRow(
                icon: row.icon,
                label: LocalizedStringKey(row.label.key),
                detail: row.detail,
                accessibilityID: "settings-tab-\(row.id.rawValue)",
                action: { handleTap(row.id) }
            )
        }
    }

    private func handleTap(_ section: AppModel.SettingsSection) {
        if section == .account && !app.auth.isSignedIn {
            app.requireSignIn(reason: nil)
            return
        }
        app.settingsSection = section
        app.settingsPath.append(section)
    }

    @ViewBuilder
    private func destinationView(for section: AppModel.SettingsSection) -> some View {
        switch section {
        case .account:
            IOSAccountSettingsPane()
                .t3SettingsSubpageChrome(title: "TAO Account", theme: theme)
        case .computers:
            T3SettingsComputersPane(
                onRename: onRenameComputer,
                onDelete: onDeleteComputer
            )
            .t3SettingsSubpageChrome(title: "Computers", theme: theme)
        case .alerts:
            AlertsSettingsPane()
                .t3SettingsSubpageChrome(title: "Notifications", theme: theme)
        case .themes:
            ThemeGalleryView(embedded: true)
                .t3SettingsSubpageChrome(title: "Appearance", theme: theme)
        case .language:
            T3SettingsLanguagePane()
                .t3SettingsSubpageChrome(title: "Language", theme: theme)
        case .font:
            T3SettingsFontPane()
                .t3SettingsSubpageChrome(title: "Terminal font", theme: theme)
        case .sync:
            cloudSyncContent()
                .t3SettingsSubpageChrome(title: "Cloud Sync", theme: theme)
        case .about:
            T3SettingsAboutPane()
                .t3SettingsSubpageChrome(title: "About", theme: theme)
        }
    }
}

private extension View {
    func t3SettingsSubpageChrome(title: LocalizedStringKey, theme: AppTheme) -> some View {
        self
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.visible, for: .navigationBar)
            .toolbarBackground(theme.swiftUIBackground, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(theme.isLight ? .light : .dark, for: .navigationBar)
    }
}

// MARK: - Settings -> Computers Sub-page (T3 Code `SettingsEnvironmentsRouteScreen` style)

struct T3SettingsComputersPane: View {
    @Environment(AppModel.self) private var app
    let onRename: (HostProfile) -> Void
    let onDelete: (HostProfile) -> Void

    private var terminalSettings: TerminalSettings { TerminalSettings.shared }
    private var theme: AppTheme { terminalSettings.appTheme }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 22) {
                T3SettingsSection(title: "Computers") {
                    if app.profiles.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("No computers yet")
                                .font(.body.weight(.medium))
                                .foregroundStyle(theme.swiftUIForeground)
                            Text("Add a computer with its pairing code or QR code to access terminals, files, and remote desktop.")
                                .font(.footnote)
                                .foregroundStyle(theme.swiftUIMuted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        ForEach(Array(app.profiles.enumerated()), id: \.element.id) { idx, profile in
                            if idx > 0 {
                                T3SettingsDivider()
                            }
                            computerRow(profile)
                        }
                    }

                    T3SettingsDivider()

                    T3SettingsRow(
                        icon: "plus",
                        label: "Add computer",
                        showChevron: false,
                        accessibilityID: "settings-add-computer-row"
                    ) {
                        app.requestAddComputer()
                    }
                }

                T3SettingsSection(
                    title: "Clipboard",
                    footer: "Automatically mirror copied text between your Mac and this device while connected."
                ) {
                    T3SettingsSwitchRow(
                        icon: "doc.on.clipboard",
                        label: "Mac ↔ iPhone clipboard sync",
                        subtitle: nil,
                        isOn: Binding(
                            get: { terminalSettings.clipboardSyncEnabled },
                            set: { terminalSettings.clipboardSyncEnabled = $0 }
                        ),
                        accessibilityID: "settings-clipboard-sync-toggle"
                    )
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 44)
        }
        .background(theme.swiftUIBackground.ignoresSafeArea())
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    app.requestAddComputer()
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 16, weight: .semibold))
                }
                .accessibilityLabel("Add computer")
            }
        }
    }

    private func computerRow(_ profile: HostProfile) -> some View {
        let hostSession = app.sessions[profile.id]
        let isConnected = hostSession?.phase == .connected
        return HStack(spacing: 12) {
            ZStack(alignment: .bottomTrailing) {
                Image(systemName: "desktopcomputer")
                    .font(.system(size: 19, weight: .regular))
                    .foregroundStyle(theme.swiftUIForeground.opacity(0.92))
                    .frame(width: 24, height: 24)
                Circle()
                    .fill(isConnected ? Color.green : theme.swiftUIMuted.opacity(0.45))
                    .frame(width: 7, height: 7)
                    .offset(x: 2, y: 2)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: profile.name)
                    .font(.body)
                    .foregroundStyle(theme.swiftUIForeground)
                    .lineLimit(1)
                Text(verbatim: profile.serverURL.absoluteString)
                    .font(.footnote)
                    .foregroundStyle(theme.swiftUIMuted)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            if isConnected {
                Text("Connected")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.green)
            }

            Menu {
                Button {
                    app.requireSignIn(reason: String(appLocalized: "Sign in first to connect to your computer.")) {
                        app.activate(profile, connect: true)
                        app.settingsPath = []
                        app.activeTab = .sessions
                    }
                } label: {
                    Label("Open in workspace", systemImage: "bolt.fill")
                }
                Button {
                    onRename(profile)
                } label: {
                    Label("Rename computer", systemImage: "pencil")
                }
                Button(role: .destructive) {
                    onDelete(profile)
                } label: {
                    Label("Delete", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(theme.swiftUIMuted)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(minHeight: 62)
        .contentShape(Rectangle())
        .onTapGesture {
            app.requireSignIn(reason: String(appLocalized: "Sign in first to connect to your computer.")) {
                app.activate(profile, connect: true)
                app.settingsPath = []
                app.activeTab = .sessions
            }
        }
    }
}

// MARK: - Settings -> Terminal Font Sub-page (T3 Grouped Card Style)

struct T3SettingsFontPane: View {
    private var terminalSettings: TerminalSettings { TerminalSettings.shared }
    private var theme: AppTheme { terminalSettings.appTheme }

    var body: some View {
        let term = terminalSettings.activeTheme
        let keepCLI = terminalSettings.preserveNativeCLIColors
        let fg = term.effectiveSwiftUIForeground(preserveNativeCLIColors: keepCLI)
        let red = term.effectivePreviewColor(ansiIndex: 1, preserveNativeCLIColors: keepCLI)
        let green = term.effectivePreviewColor(ansiIndex: 2, preserveNativeCLIColors: keepCLI)
        let yellow = term.effectivePreviewColor(ansiIndex: 3, preserveNativeCLIColors: keepCLI)
        let blue = term.effectivePreviewColor(ansiIndex: 4, preserveNativeCLIColors: keepCLI)
        let magenta = term.effectivePreviewColor(ansiIndex: 5, preserveNativeCLIColors: keepCLI)
        let cyan = term.effectivePreviewColor(ansiIndex: 6, preserveNativeCLIColors: keepCLI)
        let size = CGFloat(terminalSettings.fontSize)
        let presets: [Double] = [11, 13, 14, 16, 18, 20]

        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 20) {
                // Live terminal preview box
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 6) {
                        Circle().fill(red).frame(width: 9, height: 9)
                        Circle().fill(yellow).frame(width: 9, height: 9)
                        Circle().fill(green).frame(width: 9, height: 9)
                        Spacer()
                        Text(verbatim: "\(term.name) · \(Int(terminalSettings.fontSize)) pt")
                            .font(.caption2.monospaced())
                            .foregroundStyle(term.swiftUIMuted)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(term.swiftUISurface)

                    VStack(alignment: .leading, spacing: 5) {
                        (Text(verbatim: "~/remotecoding ").foregroundStyle(cyan)
                         + Text(verbatim: "$ ").foregroundStyle(green)
                         + Text(verbatim: "git status -sb").foregroundStyle(fg))
                        (Text(verbatim: "## ").foregroundStyle(term.swiftUIMuted)
                         + Text(verbatim: "main...origin/main").foregroundStyle(blue))
                        (Text(verbatim: " M ").foregroundStyle(yellow)
                         + Text(verbatim: "TerminalHost.swift").foregroundStyle(fg))
                        (Text(verbatim: "func ").foregroundStyle(magenta)
                         + Text(verbatim: "render").foregroundStyle(blue)
                         + Text(verbatim: "(size: ").foregroundStyle(fg)
                         + Text(verbatim: "\(Int(terminalSettings.fontSize))").foregroundStyle(yellow)
                         + Text(verbatim: ")").foregroundStyle(fg))
                        (Text(verbatim: "✓ ").foregroundStyle(green)
                         + Text(verbatim: "中文与 English 等宽预览 123456").foregroundStyle(fg))
                    }
                    .font(.system(size: size, design: .monospaced))
                    .lineSpacing(3)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 14)
                    .frame(maxWidth: .infinity, minHeight: 168, alignment: .topLeading)
                    .background(term.swiftUIBackground)
                }
                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(theme.swiftUIBorder.opacity(0.65), lineWidth: 0.8))
                .accessibilityIdentifier("font-live-preview")

                T3SettingsSection(title: "Font size") {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            Text("Terminal font size")
                                .font(.body)
                                .foregroundStyle(theme.swiftUIForeground)
                            Spacer()
                            Text(verbatim: "\(Int(terminalSettings.fontSize)) pt")
                                .font(.subheadline.weight(.semibold).monospacedDigit())
                                .foregroundStyle(theme.swiftUIAccent)
                                .accessibilityIdentifier("font-size-value")
                        }

                        HStack(spacing: 12) {
                            Button { terminalSettings.fontSize -= 1 } label: {
                                Image(systemName: "minus.circle.fill")
                                    .font(.title2)
                                    .foregroundStyle(terminalSettings.fontSize > TerminalSettings.minFontSize ? theme.swiftUIForeground : theme.swiftUIMuted)
                            }
                            .buttonStyle(.plain)
                            .disabled(terminalSettings.fontSize <= TerminalSettings.minFontSize)
                            .accessibilityIdentifier("font-size-minus")

                            Slider(
                                value: Binding(get: { terminalSettings.fontSize }, set: { terminalSettings.fontSize = $0.rounded() }),
                                in: TerminalSettings.minFontSize...TerminalSettings.maxFontSize,
                                step: 1
                            )
                            .tint(theme.swiftUIAccent)

                            Button { terminalSettings.fontSize += 1 } label: {
                                Image(systemName: "plus.circle.fill")
                                    .font(.title2)
                                    .foregroundStyle(terminalSettings.fontSize < TerminalSettings.maxFontSize ? theme.swiftUIForeground : theme.swiftUIMuted)
                            }
                            .buttonStyle(.plain)
                            .disabled(terminalSettings.fontSize >= TerminalSettings.maxFontSize)
                            .accessibilityIdentifier("font-size-plus")
                        }

                        HStack(spacing: 8) {
                            ForEach(presets, id: \.self) { preset in
                                let active = Int(terminalSettings.fontSize) == Int(preset)
                                Button {
                                    UISelectionFeedbackGenerator().selectionChanged()
                                    terminalSettings.fontSize = preset
                                } label: {
                                    Text(verbatim: "\(Int(preset))")
                                        .font(.caption.weight(active ? .semibold : .medium).monospacedDigit())
                                        .foregroundStyle(active ? .white : theme.swiftUIForeground)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 8)
                                        .background(active ? theme.swiftUIAccent : theme.swiftUIBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("font-preset-\(Int(preset))")
                            }
                        }
                    }
                    .padding(16)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 44)
        }
        .background(theme.swiftUIBackground.ignoresSafeArea())
    }
}

// MARK: - Settings -> About Sub-page (1:1 T3 Code `SettingsAboutRouteScreen.tsx`)

// MARK: - Settings -> Language Sub-page

/// "System" follows the phone's language; a pick applies at once (`AppLanguage`). Each language is named in itself, so it is
/// found whatever the app is shown in.
struct T3SettingsLanguagePane: View {
    private var theme: AppTheme { TerminalSettings.shared.appTheme }

    var body: some View {
        let language = AppLanguage.shared
        ScrollView(showsIndicators: false) {
            T3SettingsSection {
                option(id: "system", selected: language.choice == nil, action: { language.pick(nil) }) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("System")
                        if let name = AppLanguage.name(of: AppLanguage.resolve(nil)) {
                            Text(verbatim: name)
                                .font(.footnote)
                                .foregroundStyle(theme.swiftUIMuted)
                        }
                    }
                }
                ForEach(language.offered) { item in
                    T3SettingsDivider(leadingInset: 16)
                    option(id: item.id, selected: language.choice == item.id, action: { language.pick(item.id) }) {
                        Text(verbatim: item.name)
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 44)
        }
        .background(theme.swiftUIBackground.ignoresSafeArea())
    }

    private func option(id: String, selected: Bool, action: @escaping () -> Void,
                        @ViewBuilder label: () -> some View) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                label()
                    .font(.body)
                    .foregroundStyle(theme.swiftUIForeground)
                Spacer(minLength: 8)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(theme.swiftUIAccent)
                }
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(T3SettingsRowButtonStyle(theme: theme))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("settings-language-\(id)")
    }
}

struct T3SettingsAboutPane: View {
    @State private var legalDocument: LegalDocumentKind?
    private var terminalSettings: TerminalSettings { TerminalSettings.shared }
    private var theme: AppTheme { terminalSettings.appTheme }

    private var versionLabel: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.43"
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 20) {
                VStack(spacing: 8) {
                    Image(theme.isLight ? "TaoVerticalLightBg" : "TaoVerticalDarkBg")
                        .renderingMode(.original)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 64, height: 64)
                        .accessibilityLabel("TAO")
                    Text("Pull out your phone, let's TAO!")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(theme.swiftUIMuted)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)

                T3SettingsSection(title: "App") {
                    T3SettingsRow(
                        icon: "info.circle",
                        label: "Version",
                        detail: versionLabel,
                        showChevron: false
                    )
                    T3SettingsDivider()
                    T3SettingsRow(
                        icon: "paintbrush",
                        label: "Terminal themes",
                        detail: "\(terminalSettings.activeTheme.name) (\(TerminalTheme.catalog.count))",
                        showChevron: false
                    )
                    T3SettingsDivider()
                    T3SettingsRow(
                        icon: "textformat.size",
                        label: "Font size",
                        detail: "\(Int(terminalSettings.fontSize)) pt",
                        showChevron: false
                    )
                }

                T3SettingsSection(title: "Legal") {
                    T3SettingsRow(
                        icon: "doc.text",
                        label: "Terms of Service",
                        showChevron: true
                    ) {
                        legalDocument = .terms
                    }
                    T3SettingsDivider()
                    T3SettingsRow(
                        icon: "hand.raised",
                        label: "Privacy Policy",
                        showChevron: true
                    ) {
                        legalDocument = .privacy
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 44)
        }
        .background(theme.swiftUIBackground.ignoresSafeArea())
        .sheet(item: $legalDocument) { doc in
            LegalDocumentSheet(kind: doc)
        }
    }
}
