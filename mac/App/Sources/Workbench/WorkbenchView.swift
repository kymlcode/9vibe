import AppKit
import MacCore
import SwiftUI
import VibeTransport
import WorkbenchCore

/// Flush three-column workbench modelled on T3 Code:
/// - Left sidebar: flat surface with NO separate outer border — just a single crisp vertical divider to the center pane.
/// - Center column: Conversation GUI or embedded SwiftTerm Terminal, with a slim top bar whose top-right button toggles
///   the right sidebar (only after opening the right sidebar do you choose which feature panel(s) to open).
/// - Right sidebar: T3-style multi-tab surface drawer (Code Diff, Files with breadcrumbs, Git & Review, Remote Desktop, AI Quota).
struct WorkbenchView: View {
    @Bindable var model: WorkbenchModel
    let host: HostModel
    @Environment(\.colorScheme) private var scheme
    @State private var dragStartSidebarWidth: CGFloat?
    @State private var dragStartInspectorWidth: CGFloat?
    @State private var dragStartTerminalShare: CGFloat?
    @State private var dismissedPermissionBanner = false

    private let minSidebarWidth = CGFloat(WorkbenchLayout.sidebarWidthRange.lowerBound)
    private let maxSidebarWidth = CGFloat(WorkbenchLayout.sidebarWidthRange.upperBound)
    private let minInspectorWidth = CGFloat(WorkbenchLayout.inspectorWidthRange.lowerBound)
    private let maxInspectorWidth = CGFloat(WorkbenchLayout.inspectorWidthRange.upperBound)
    private var sidebarWidth: CGFloat {
        get { model.sidebarWidth }
        nonmutating set { model.sidebarWidth = newValue }
    }
    private var inspectorWidth: CGFloat {
        get { model.inspectorWidth }
        nonmutating set { model.inspectorWidth = newValue }
    }

    private var needsMacPermissionBanner: Bool {
        !dismissedPermissionBanner && (!host.accessibilityGranted || !host.screenRecordingGranted)
    }

    var body: some View {
        ZStack {
            if model.shouldShowWelcomeAuth {
                MacWelcomeAuthView(
                    model: model,
                    mode: model.showingWelcomeGate ? .authGate(reason: model.authGatePrompt) : .initialLanding
                )
                .transition(.opacity)
            } else if model.shouldShowPostLoginPairing {
                MacPostLoginPairingView(model: model, host: host)
                    .transition(.opacity)
            } else {
                workbenchBody
                    .transition(.opacity)
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .tint(WorkbenchTheme.color("accent", scheme))
        .foregroundStyle(WorkbenchTheme.color("text", scheme))
        .animation(.easeInOut(duration: 0.2), value: model.shouldShowWelcomeAuth)
        .animation(.easeInOut(duration: 0.2), value: model.shouldShowPostLoginPairing)
        .onAppear { model.start() }
    }

    private var workbenchBody: some View {
        HStack(spacing: 0) {
            if model.showSidebar {
                SidebarView(model: model, host: host, sidebarWidth: sidebarWidth)
                    .frame(width: sidebarWidth)
                    .frame(maxHeight: .infinity)
                    .background(WorkbenchTheme.canvas)

                paneDivider(
                    onDragStart: { dragStartSidebarWidth = sidebarWidth },
                    onDrag: { dx in
                        let start = dragStartSidebarWidth ?? sidebarWidth
                        sidebarWidth = min(maxSidebarWidth, max(minSidebarWidth, start + dx))
                    },
                    onDragEnd: { dragStartSidebarWidth = nil }
                )
            }

            if !model.showInspector || !model.inspectorMaximized {
                VStack(spacing: 0) {
                    centerTopBar
                    if needsMacPermissionBanner {
                        macPermissionBanner
                    }
                    center
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(WorkbenchTheme.canvas)
            }

            if model.showInspector {
                if !model.inspectorMaximized {
                    paneDivider(
                        onDragStart: { dragStartInspectorWidth = inspectorWidth },
                        onDrag: { dx in
                            let start = dragStartInspectorWidth ?? inspectorWidth
                            inspectorWidth = min(maxInspectorWidth, max(minInspectorWidth, start - dx))
                        },
                        onDragEnd: { dragStartInspectorWidth = nil }
                    )
                }

                InspectorView(model: model)
                    .frame(width: model.inspectorMaximized ? nil : inspectorWidth)
                    .frame(maxWidth: model.inspectorMaximized ? .infinity : nil, maxHeight: .infinity)
                    .background(WorkbenchTheme.canvas)
            }
        }
        .background(hiddenShortcuts)
        .sheet(isPresented: $model.showingNewAgent) {
            NewAgentSheet(model: model, preset: model.newAgentPreset)
                .onDisappear { model.newAgentPreset = nil }
        }
        .sheet(isPresented: $model.showingAddComputer) { AddComputerSheet(model: model) }
        .sheet(isPresented: $model.showingAuthSheet) { MacAuthSheet(model: model) }
        .sheet(isPresented: $model.showingAccountSheet) { MacAccountSheet(model: model) }
        .overlay {
            if model.showingPalette {
                CommandPalette(model: model, host: host)
            }
        }
    }

    // MARK: flush resizable vertical divider (single hairline, no card borders)

    private func paneDivider(
        onDragStart: @escaping () -> Void,
        onDrag: @escaping (CGFloat) -> Void,
        onDragEnd: @escaping () -> Void
    ) -> some View {
        ZStack {
            Rectangle()
                .fill(Color(nsColor: .separatorColor))
                .frame(width: 1)
            Color.clear
                .frame(width: 7)
                .contentShape(Rectangle())
                .t3Cursor(.resizeLeftRight)
                .gesture(
                    DragGesture(minimumDistance: 1, coordinateSpace: .global)
                        .onChanged { value in
                            if dragStartSidebarWidth == nil && dragStartInspectorWidth == nil {
                                T3TooltipController.shared.beginSplitterDrag(.resizeLeftRight)
                                onDragStart()
                            }
                            onDrag(value.translation.width)
                        }
                        .onEnded { _ in
                            onDragEnd()
                            T3TooltipController.shared.endSplitterDrag()
                        }
                )
        }
        .frame(width: 1)
        .zIndex(20)
    }

    // MARK: remote desktop macOS TCC permission banner

    private var macPermissionBanner: some View {
        let missingBoth = !host.screenRecordingGranted && !host.accessibilityGranted
        let title: LocalizedStringKey = missingBoth
            ? "Remote Desktop needs macOS Screen Recording & Accessibility permissions"
            : (!host.accessibilityGranted
                ? "Remote Desktop control needs macOS Accessibility permission"
                : "Remote Desktop needs macOS Screen Recording permission")
        return HStack(spacing: 10) {
            Image(systemName: "exclamationmark.shield.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.orange)
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
            Spacer(minLength: 8)
            if !host.screenRecordingGranted {
                Button("Allow Screen Recording…") {
                    Permissions.requestScreenRecording()
                    host.refreshPermissions()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            if !host.accessibilityGranted {
                Button("Allow Accessibility…") {
                    Permissions.requestAccessibility()
                    host.refreshPermissions()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
            Button("Recheck") {
                host.refreshPermissions()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            Button {
                dismissedPermissionBanner = true
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(Color.orange.opacity(0.09))
    }

    // MARK: center top bar (non-overlapping session title + centered Conversation/Terminal toggle + action icons)

    private var centerTopBar: some View {
        CenterTopBarLayout(
            minLeadingReserve: model.showSidebar ? 0 : 104,
            spacing: 8
        ) {
            // 0. Leading: optional sidebar expand button + session title (truncates cleanly before switcher, never overlaps)
            HStack(spacing: 8) {
                if !model.showSidebar {
                    // Clear of macOS traffic lights (x = 14...68) with full click hit-testing.
                    Spacer().frame(width: 68)
                    TopBarIconButton(symbol: "sidebar.left", help: "Show sidebar", shortcut: "⌥⌘S") {
                        withAnimation(WorkbenchTheme.panelAnimation) { model.showSidebar = true }
                    }
                    .fixedSize()
                }

                if let row = model.selectedRow, let session = model.session(for: row.computerID) {
                    SessionTitleInlineEditor(
                        terminalID: row.terminalID,
                        agent: row.agent,
                        title: AgentKind.cleanTitle(row.summary.name, agent: row.agent)
                    ) { newTitle in
                        Task { try? await session.renameTerminal(row.terminalID, to: newTitle) }
                    }
                    Spacer(minLength: 0)
                        .allowsHitTesting(false)
                } else {
                    Color.clear.frame(width: 0, height: 1)
                        .allowsHitTesting(false)
                }
            }
            .clipped()

            // 1. Center: neutral Conversation/Terminal segmented toggle (true center when room allows, shifts cleanly when tight)
            CenterModeSwitcher(
                selection: $model.centerMode,
                disabled: model.selection == nil
            )

            // 2. Trailing: New Agent, Command Palette, optional Open right sidebar
            HStack(spacing: 4) {
                TopBarIconButton(symbol: "plus.bubble", help: "New Agent", shortcut: "⌘N") {
                    model.presentNewAgent()
                }
                TopBarIconButton(symbol: "command", help: "Command Palette", shortcut: "⌘K") {
                    model.toggleCommandPalette()
                }
                TopBarIconButton(
                    symbol: "terminal",
                    active: model.terminalOpen,
                    help: model.terminalOpen ? "Hide terminal" : "Show terminal",
                    shortcut: "⌘J"
                ) {
                    withAnimation(WorkbenchTheme.panelAnimation) { model.terminalOpen.toggle() }
                }
                .disabled(model.selectedRow == nil)
                if !model.showInspector {
                    TopBarIconButton(
                        symbol: "sidebar.right",
                        active: false,
                        help: "Open right sidebar",
                        shortcut: "⌥⌘I"
                    ) {
                        withAnimation(WorkbenchTheme.panelAnimation) { model.toggleInspector() }
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
        .background(WindowDragArea())
    }

    // MARK: center content

    @ViewBuilder
    private var center: some View {
        if let selection = model.selection, let session = model.session(for: selection.computerID) {
            switch session.phase {
            case .connected:
                if model.selectedRow == nil {
                    EmptyStateView(symbol: "questionmark.square.dashed", title: "This session has ended",
                                   detail: "Pick another session on the left, or start a new agent.") {
                        Button("New Agent") { model.presentNewAgent() }
                            .t3Tooltip("Start a new agent session", shortcut: "⌘N")
                    }
                } else {
                    withTerminalDrawer(session: session, parentID: selection.terminalID) {
                        switch model.centerMode {
                        case .conversation:
                            if let convo = model.conversation(for: selection) {
                                ConversationView(model: model, conversation: convo, session: session)
                                    .id(selection)
                            }
                        case .terminal:
                            TerminalPaneView(session: session, terminalID: selection.terminalID).keepsLeftToRight()
                                .id(selection)
                                .onAppear {
                                    model.ensureTerminalAgentReady(for: selection)
                                }
                        }
                    }
                }
            default:
                ComputerStatusView(session: session)
            }
        } else if model.computers.isEmpty {
            WelcomeView(model: model, host: host)
        } else {
            VStack(spacing: 14) {
                Image("TaoVertical")
                    .renderingMode(.original)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 78, height: 78)
                    .opacity(0.92)
                    .accessibilityLabel("TAO")
                Text("Pick a session").font(.title3.weight(.semibold))
                Text("Choose a workspace session on the left, or start a new agent in a folder.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
                Button("New Agent") { model.presentNewAgent() }
                    .buttonStyle(.borderedProminent)
                    .t3Tooltip("Start a new agent session", shortcut: "⌘N")
            }
            .padding(40)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// The center content with the session's own shell under it when the terminal is open (⌘J); the divider between
    /// them drags, and the share is kept across launches.
    private func withTerminalDrawer<Content: View>(session: ComputerSession, parentID: String,
                                                   @ViewBuilder content: () -> Content) -> some View {
        let content = content()
        // One structure whether the terminal is open or not, so opening it does not rebuild the conversation.
        return GeometryReader { geo in
            let total = max(geo.size.height, 1)
            let drawer = min(max(total * model.terminalShare, 90), max(90, total - 120))
            VStack(spacing: 0) {
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if model.terminalOpen {
                    horizontalDivider(total: total)
                    CompanionTerminalDrawer(session: session, parentID: parentID) {
                        withAnimation(WorkbenchTheme.panelAnimation) { model.terminalOpen = false }
                    }
                    .id(parentID)
                    .frame(height: drawer)
                }
            }
        }
    }

    private func horizontalDivider(total: CGFloat) -> some View {
        ZStack {
            Rectangle()
                .fill(Color(nsColor: .separatorColor))
                .frame(height: 1)
            Color.clear
                .frame(height: 7)
                .contentShape(Rectangle())
                .t3Cursor(.resizeUpDown)
                .gesture(
                    DragGesture(minimumDistance: 1, coordinateSpace: .global)
                        .onChanged { value in
                            if dragStartTerminalShare == nil {
                                T3TooltipController.shared.beginSplitterDrag(.resizeUpDown)
                                dragStartTerminalShare = model.terminalShare
                            }
                            let start = dragStartTerminalShare ?? model.terminalShare
                            let next = start - value.translation.height / total
                            model.terminalShare = min(CGFloat(WorkbenchLayout.terminalShareRange.upperBound),
                                                      max(CGFloat(WorkbenchLayout.terminalShareRange.lowerBound), next))
                        }
                        .onEnded { _ in
                            dragStartTerminalShare = nil
                            T3TooltipController.shared.endSplitterDrag()
                        }
                )
        }
        .frame(height: 1)
        .zIndex(20)
    }

    private var hiddenShortcuts: some View {
        Group {
            Button("") { model.centerMode = .conversation }.keyboardShortcut("1", modifiers: .command)
            Button("") { model.centerMode = .terminal }.keyboardShortcut("2", modifiers: .command)
            Button("") { model.presentNewAgent() }.keyboardShortcut("n", modifiers: .command)
            Button("") { model.toggleCommandPalette() }.keyboardShortcut("k", modifiers: .command)
            Button("") { withAnimation(WorkbenchTheme.panelAnimation) { model.terminalOpen.toggle() } }
                .keyboardShortcut("j", modifiers: .command)
            Button("") { withAnimation(WorkbenchTheme.panelAnimation) { model.toggleInspector() } }
                .keyboardShortcut("i", modifiers: [.command, .option])
            Button("") { withAnimation(WorkbenchTheme.panelAnimation) { model.showSidebar.toggle() } }
                .keyboardShortcut("s", modifiers: [.command, .option])
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .accessibilityHidden(true)
    }
}

/// Deterministic 3-slot top-bar layout: keeps `center` centered when space allows, shifts cleanly when the
/// center pane narrows, and hands `leading` the exact non-overlapping width so the session title truncates
/// with `…` instead of ever colliding with the Conversation/Terminal switcher or trailing action icons.
/// Inline-editable session title in the center top bar:
/// - Click enters edit mode with all text selected so `⌘C` / `Ctrl+C` copies immediately or typing renames.
/// - AppKit-backed `SessionTitleTextField` guarantees `⌘C` / `Ctrl+C` / `⌘X` / `⌘V` / `⌘A` work reliably
///   even inside a `MenuBarExtra` transparent titlebar, and exits edit mode on the very first click anywhere outside.
private struct SessionTitleInlineEditor: View {
    let terminalID: String
    let agent: AgentKind?
    let title: String
    let onCommit: (String) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isEditing = false
    @State private var draft = ""
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 6) {
            AgentIconView(agent: agent, size: 15)
                .allowsHitTesting(false)

            if isEditing {
                SessionTitleTextField(
                    text: $draft,
                    placeholder: String(appLocalized: "Session name"),
                    onCommit: { commitEdit() },
                    onCancel: { cancelEdit() }
                )
                .frame(minWidth: 110, maxWidth: 320, minHeight: 22, maxHeight: 22)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .t3IBeamCursor()
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(colorScheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.06))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.28 : 0.22), lineWidth: 1)
                )
            } else {
                Button {
                    startEdit()
                } label: {
                    Text(title)
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(hovered ? Color.primary.opacity(0.07) : Color.clear)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovered = $0 }
                .contextMenu {
                    Button("Copy Title") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(title, forType: .string)
                    }
                    Button("Rename Session") {
                        startEdit()
                    }
                }
                .t3Tooltip("Click to rename or copy title", side: .bottom)
            }
        }
        .onChange(of: terminalID) { _, _ in
            cancelEdit()
        }
    }

    private func startEdit() {
        draft = title
        hovered = false
        isEditing = true
    }

    private func commitEdit() {
        guard isEditing else { return }
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        isEditing = false
        if !trimmed.isEmpty && trimmed != title {
            onCommit(trimmed)
        }
    }

    private func cancelEdit() {
        isEditing = false
    }
}

/// AppKit `NSTextField` wrapper for inline session title editing:
/// - Handles `⌘C`, `Ctrl+C`, `⌘X`, `Ctrl+X`, `⌘V`, `Ctrl+V`, `⌘A`, `⌘Z`, `Enter`, and `Escape` directly
///   via a scoped local key monitor (immune to `MenuBarExtra` main-menu swaps).
/// - Exits edit mode immediately when the user clicks anywhere outside the field or switches windows.
private struct SessionTitleTextField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let onCommit: () -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        field.textColor = NSColor.labelColor
        field.placeholderString = placeholder
        field.usesSingleLineMode = true
        field.lineBreakMode = .byClipping
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.stringValue = text
        field.delegate = context.coordinator
        context.coordinator.textField = field

        DispatchQueue.main.async {
            guard let win = field.window else { return }
            win.makeFirstResponder(field)
            if let editor = field.currentEditor() {
                editor.selectAll(nil)
            }
            context.coordinator.installMonitors(for: field)
        }
        return field
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        context.coordinator.parent = self
        if nsView.stringValue != text && nsView.currentEditor() == nil {
            nsView.stringValue = text
        }
    }

    static func dismantleNSView(_ nsView: NSTextField, coordinator: Coordinator) {
        coordinator.removeMonitors()
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: SessionTitleTextField
        weak var textField: NSTextField?
        nonisolated(unsafe) private var mouseMonitor: Any?
        nonisolated(unsafe) private var keyMonitor: Any?
        nonisolated(unsafe) private var resignObserver: NSObjectProtocol?
        private var finished = false

        init(_ parent: SessionTitleTextField) {
            self.parent = parent
        }

        deinit {
            let m = mouseMonitor
            let k = keyMonitor
            let r = resignObserver
            mouseMonitor = nil
            keyMonitor = nil
            resignObserver = nil
            if m != nil || k != nil || r != nil {
                DispatchQueue.main.async {
                    if let m { NSEvent.removeMonitor(m) }
                    if let k { NSEvent.removeMonitor(k) }
                    if let r { NotificationCenter.default.removeObserver(r) }
                }
            }
        }

        func installMonitors(for field: NSTextField) {
            removeMonitors()
            finished = false

            // 1. Clicking ANYWHERE outside the title field immediately exits edit mode.
            mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self, weak field] event in
                guard let self, let field, !self.finished else { return event }
                guard let win = field.window else {
                    self.finishCommit()
                    return event
                }
                if event.window !== win {
                    self.finishCommit()
                    return event
                }
                let containerRect = field.convert(field.bounds, to: nil).insetBy(dx: -8, dy: -6)
                if !containerRect.contains(event.locationInWindow) {
                    win.makeFirstResponder(nil)
                    self.finishCommit()
                }
                return event
            }

            // 2. Direct Cmd+C / Ctrl+C / Cmd+X / Ctrl+X / Cmd+V / Ctrl+V / Cmd+A handling while focused.
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak field] event in
                guard let self, let field, !self.finished,
                      let win = field.window, event.window === win,
                      let editor = field.currentEditor() as? NSTextView,
                      win.firstResponder === editor else {
                    return event
                }
                let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                let chars = event.charactersIgnoringModifiers?.lowercased()
                let isCopyMod = (flags == .command || flags == .control || flags == [.control, .shift])

                if isCopyMod && chars == "c" {
                    let selected = Self.selectedText(in: editor, fallback: field.stringValue)
                    if !selected.isEmpty {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(selected, forType: .string)
                    }
                    return nil
                }
                if (flags == .command || flags == .control) && chars == "x" {
                    editor.cut(nil)
                    self.parent.text = field.stringValue
                    return nil
                }
                if (flags == .command || flags == .control || flags == [.control, .shift]) && chars == "v" {
                    editor.paste(nil)
                    self.parent.text = field.stringValue
                    return nil
                }
                if flags == .command && chars == "a" {
                    editor.selectAll(nil)
                    return nil
                }
                if flags == .command && chars == "z" {
                    editor.undoManager?.undo()
                    self.parent.text = field.stringValue
                    return nil
                }
                if flags == [.command, .shift] && chars == "z" {
                    editor.undoManager?.redo()
                    self.parent.text = field.stringValue
                    return nil
                }
                return event
            }

            // 3. Switching windows / apps exits edit mode cleanly.
            if let win = field.window {
                resignObserver = NotificationCenter.default.addObserver(
                    forName: NSWindow.didResignKeyNotification,
                    object: win,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor in
                        self?.finishCommit()
                    }
                }
            }
        }

        func removeMonitors() {
            if let mouseMonitor {
                NSEvent.removeMonitor(mouseMonitor)
                self.mouseMonitor = nil
            }
            if let keyMonitor {
                NSEvent.removeMonitor(keyMonitor)
                self.keyMonitor = nil
            }
            if let resignObserver {
                NotificationCenter.default.removeObserver(resignObserver)
                self.resignObserver = nil
            }
        }

        private static func selectedText(in editor: NSTextView, fallback: String) -> String {
            let range = editor.selectedRange()
            let ns = editor.string as NSString
            if range.length > 0 && range.location + range.length <= ns.length {
                return ns.substring(with: range)
            }
            return fallback
        }

        private func finishCommit() {
            guard !finished else { return }
            finished = true
            removeMonitors()
            if let field = textField {
                parent.text = field.stringValue
            }
            parent.onCommit()
        }

        private func finishCancel() {
            guard !finished else { return }
            finished = true
            removeMonitors()
            parent.onCancel()
        }

        func controlTextDidChange(_ obj: Notification) {
            if let field = obj.object as? NSTextField {
                parent.text = field.stringValue
            }
        }

        func controlTextDidEndEditing(_ obj: Notification) {
            finishCommit()
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                finishCommit()
                return true
            }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                finishCancel()
                return true
            }
            return false
        }
    }
}

private struct CenterTopBarLayout: Layout {
    let minLeadingReserve: CGFloat
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: proposal.width ?? 600, height: proposal.height ?? 40)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let leading = subviews[0]
        let center = subviews[1]
        let trailing = subviews[2]

        let centerSize = center.sizeThatFits(.unspecified)
        let trailingSize = trailing.sizeThatFits(.unspecified)

        let trailingX = max(bounds.minX, bounds.maxX - trailingSize.width)
        let idealCenterX = bounds.midX - centerSize.width / 2
        let maxCenterX = trailingX - spacing - centerSize.width
        let minCenterX = bounds.minX + (minLeadingReserve > 0 ? (minLeadingReserve + spacing) : 0)
        let resolvedCenterX: CGFloat
        if minCenterX <= maxCenterX {
            resolvedCenterX = max(minCenterX, min(idealCenterX, maxCenterX))
        } else {
            // Ultra-narrow edge case: keep center flush before trailing without overflowing right
            resolvedCenterX = max(bounds.minX, maxCenterX)
        }

        let leadingWidth = max(0, resolvedCenterX - bounds.minX - spacing)
        leading.place(
            at: CGPoint(x: bounds.minX, y: bounds.midY),
            anchor: .leading,
            proposal: ProposedViewSize(width: leadingWidth, height: bounds.height)
        )
        center.place(
            at: CGPoint(x: resolvedCenterX, y: bounds.midY),
            anchor: .leading,
            proposal: ProposedViewSize(width: centerSize.width, height: centerSize.height)
        )
        trailing.place(
            at: CGPoint(x: trailingX, y: bounds.midY),
            anchor: .leading,
            proposal: ProposedViewSize(width: trailingSize.width, height: trailingSize.height)
        )
    }
}

/// Compact T3-style neutral segmented toggle for Conversation / Terminal, matching T3 Code's `ToggleGroup variant="segmented"`.
struct CenterModeSwitcher: View {
    @Binding var selection: CenterMode
    let disabled: Bool
    @Environment(\.colorScheme) private var colorScheme
    @State private var hovered: CenterMode?

    var body: some View {
        HStack(spacing: 2) {
            segment(.conversation, title: "Conversation", symbol: "bubble.left.and.text.bubble.right",
                    tooltip: "Switch to Conversation GUI", shortcut: "⌘1")
            segment(.terminal, title: "Terminal", symbol: "terminal",
                    tooltip: "Switch to Terminal", shortcut: "⌘2")
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(colorScheme == .dark ? Color.white.opacity(0.055) : Color.black.opacity(0.05))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(WorkbenchTheme.composerBorder(for: colorScheme), lineWidth: 0.8)
        )
        .opacity(disabled ? 0.45 : 1)
        .allowsHitTesting(!disabled)
    }

    private func segment(
        _ mode: CenterMode,
        title: LocalizedStringKey,
        symbol: String,
        tooltip: LocalizedStringKey,
        shortcut: String
    ) -> some View {
        let active = selection == mode
        let isHovered = hovered == mode && !active
        let activeFill = colorScheme == .dark ? Color.white.opacity(0.13) : Color.white
        let hoverFill = colorScheme == .dark ? Color.white.opacity(0.05) : Color.black.opacity(0.04)

        return Button {
            withAnimation(.easeInOut(duration: 0.14)) {
                selection = mode
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: active ? .semibold : .medium))
                Text(title)
                    .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(active ? Color.primary : (isHovered ? Color.primary.opacity(0.85) : Color.secondary))
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(active ? activeFill : (isHovered ? hoverFill : Color.clear))
                    .shadow(
                        color: active && colorScheme == .light ? Color.black.opacity(0.08) : .clear,
                        radius: 2, y: 0.5
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(
                        active ? Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.08) : Color.clear,
                        lineWidth: 0.6
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in hovered = inside ? mode : (hovered == mode ? nil : hovered) }
        .t3Tooltip(tooltip, shortcut: shortcut, side: .bottom, enabled: !disabled)
    }
}

/// Compact T3-style ghost icon button used in the unified top bar.
struct TopBarIconButton: View {
    let symbol: String
    var active: Bool = false
    let help: LocalizedStringKey
    var shortcut: String? = nil
    var tooltipSide: T3TooltipSide = .bottom
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(active ? Color.primary : (hovered ? Color.primary : Color.secondary))
                .frame(width: 28, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(active ? Color.primary.opacity(0.11) : (hovered ? Color.primary.opacity(0.07) : Color.clear))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .t3Tooltip(help, shortcut: shortcut, side: tooltipSide)
    }
}

/// Makes the transparent titlebar strip draggable like a native macOS window bar and supports
/// double-clicking to maximize / restore the workbench window without intercepting clicks on buttons.
struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                if let wbWindow = window as? WorkbenchNSWindow {
                    wbWindow.toggleMaximize()
                } else {
                    window?.performZoom(nil)
                }
                return
            }
            super.mouseDown(with: event)
        }
    }
}

struct EmptyStateView<Actions: View>: View {
    let symbol: String
    let title: LocalizedStringKey
    let detail: LocalizedStringKey
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(.secondary)
            Text(title).font(.title3.weight(.semibold))
            Text(detail)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            HStack(spacing: 10) { actions() }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Shown while a computer connects, waits for approval, or failed.
struct ComputerStatusView: View {
    let session: ComputerSession
    private var host: HostModel { HostModel.shared }

    var body: some View {
        if session.profile.kind == .thisMac, !host.isRunning { localHost } else { connection }
    }

    /// This Mac cannot be connected to before its own host runs: say that, and offer to start it.
    @ViewBuilder
    private var localHost: some View {
        switch host.phase {
        case .stopped where host.refusal != nil, .problem where host.refusal != nil:
            if let refusal = host.refusal {
                RefusalView(refusal: refusal, model: host)
                    .frame(maxWidth: 420)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        case .stopped, .problem:
            EmptyStateView(symbol: "power", title: "TAO is not running on this Mac",
                           detail: "Your sessions are kept. Start it to go on working.") {
                Button("Start") { host.start() }
                    .buttonStyle(.borderedProminent)
            }
        case .checking, .starting, .running:
            VStack(spacing: 12) {
                TaoGeometricLoader(size: .regular)
                Text("Starting TAO on this Mac…").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private var connection: some View {
        switch session.phase {
        case .idle, .connecting:
            VStack(spacing: 12) {
                TaoGeometricLoader(size: .regular)
                Text("Connecting to \(session.profile.name)…").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .awaitingApproval:
            EmptyStateView(symbol: "lock.shield", title: "Waiting for approval",
                           detail: "On \(session.profile.name), allow this Mac to connect. It shows this device as \(session.deviceCode).") {
                EmptyView()
            }
        case .failed(let failure):
            EmptyStateView(symbol: session.isReconnecting ? "wave.3.right" : "exclamationmark.triangle",
                           title: session.isReconnecting ? "Reconnecting…" : "Could not connect",
                           detail: LocalizedStringKey(WorkbenchModel.describe(failure))) {
                Button("Retry") { Task { await session.retry() } }
                    .buttonStyle(.borderedProminent)
                    .t3Tooltip("Retry connecting to this computer")
            }
        case .connected:
            EmptyView()
        }
    }
}

/// First run: pair the workbench with this Mac's own host (and, optionally, other computers).
struct WelcomeView: View {
    let model: WorkbenchModel
    let host: HostModel

    var body: some View {
        VStack(spacing: 18) {
            Image("TaoVertical")
                .renderingMode(.original)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: 92, height: 92)
                .accessibilityLabel("TAO")
            Text("Welcome to the TAO workbench").font(.title2.weight(.semibold))
            Text("Talk to Claude Code, Codex, Antigravity and other agents as conversations, review their changes, and control any of your computers' screens, from one window.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 520)
            VStack(alignment: .leading, spacing: 10) {
                step("1", "Connect this Mac", "Pairs the workbench with the host running here, like a phone would. Your key never leaves this Mac.")
                step("2", "Start an agent", "Pick a folder and an agent. Its turns show up as a chat; switch to Terminal any time.")
                step("3", "Add other computers", "Paste the pairing code shown on another computer to work on it and see its screen.")
            }
            .padding(18)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
            .frame(maxWidth: 540)
            HStack(spacing: 10) {
                Button {
                    model.requestPairThisMac()
                } label: {
                    if model.pairingThisMac { TaoGeometricLoader(size: .small) } else { Text("Connect This Mac") }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .t3Tooltip("Pair the workbench with this Mac's local host")
                .disabled(model.pairingThisMac || (model.auth.isSignedIn && !host.isRunning))
                Button("Add Another Computer…") { model.requestAddComputer() }
                    .controlSize(.large)
                    .t3Tooltip("Pair a remote Mac or PC using a pairing code")
            }
            if !host.isRunning {
                Text("The host on this Mac is not running yet. Start it from the menu bar.")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            if let error = model.pairingError {
                Text(error).font(.caption).foregroundStyle(.red).multilineTextAlignment(.center).frame(maxWidth: 480)
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func step(_ number: String, _ title: LocalizedStringKey, _ detail: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(number)
                .font(.callout.weight(.bold))
                .frame(width: 24, height: 24)
                .background(Color.accentColor.opacity(0.15), in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.weight(.semibold))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
