import AppKit
import SwiftUI
import UniformTypeIdentifiers
import VibeTransport
import WorkbenchCore

/// 1:1 T3 Code center-pane conversation GUI:
/// - Centered message timeline (`max-w-[760px]`) with floating `TimelineMinimap`, `ScrollToEndButton`,
///   text-selection floating "Cite / 引用" toolbar, and pulsing inline citation source highlights.
/// - Floating rounded-2xl `ComposerSurface` with IME-safe native `ComposerTextView`, interactive
///   `@file` / `#skill` hyperlinks + clickable chips, multi-citation annotation chips with edit popovers,
///   and zoomable image attachment lightbox.
/// - Attached `ComposerCommandMenu` drawer above the composer (`@` files, `#` skills, `/` commands) with
///   hover-safe scrolling (never jumps on mouse move).
/// - Exact T3 Code footer: Paperclip attach icon on left, live synced CLI model & effort picker (silent `ai:options`
///   switch, NEVER sending `/model` as a prompt!) + Send / instant Stop circle on right.
struct ConversationView: View {
    struct PendingAttachment: Identifiable {
        let id = UUID()
        let filename: String
        let mimeType: String
        let data: Data
        let thumbnail: NSImage?
    }

    enum CommandMenuItem: Identifiable, Equatable {
        case file(path: String, isDir: Bool)
        case skill(SkillScanner.Skill)
        case command(ComposerSlashCommand)

        var id: String {
            switch self {
            case .file(let path, _): "file:\(path)"
            case .skill(let s): "skill:\(s.id)"
            case .command(let c): "cmd:\(c.id)"
            }
        }
    }

    struct DisplayModelOption: Identifiable, Equatable {
        let engine: String
        let id: String
        let displayName: String
        let badge: String?
        let description: String
        let efforts: [String]
        let defaultEffort: String

        var compositeID: String { "\(engine)::\(id)" }
    }

    struct ProviderSection: Identifiable, Equatable {
        let engine: String
        let agent: AgentKind
        let label: String
        let short: String
        let available: Bool
        let status: String
        let authStatus: String
        let authLabel: String
        let unavailableReason: String?
        let models: [DisplayModelOption]

        var id: String { engine }
    }

    let model: WorkbenchModel
    let conversation: ConversationModel
    let session: ComputerSession

    @Environment(\.colorScheme) private var colorScheme
    @State private var draft = ""
    @State private var cursorUTF16 = 0
    @State private var editorHeight: CGFloat = 38
    @State private var isComposing = false
    @State private var editorController = ComposerEditorController()

    @State private var sendError: String?
    @State private var composerNotice: String?
    @State private var showMiniTerminal = false
    @State private var showQuickKeys = false

    // Real synced CLI model catalog + selection
    @State private var fallbackCatalog: CLIModelDiscovery.Catalog?
    @State private var showingModelPicker = false
    @State private var switchingModel = false

    // Attachments & Expanded Image Lightbox
    @State private var pendingAttachments: [PendingAttachment] = []
    @State private var uploadingAttachments = false
    @State private var isDropTargeted = false
    @State private var expandedLightbox: (items: [ExpandedImagePreviewItem], index: Int)? = nil

    // Skill quick preview popover (for inline `#skill` text clicks inside editor)
    @State private var tappedSkillPreview: SkillScanner.Skill? = nil
    @State private var tappedUnknownSkillName: String? = nil

    // Immediate Stop button state (matches T3 Code `useStopPhase`)
    @State private var optimisticWorking = false
    @State private var stoppingPending = false

    // 1:1 T3 Code "Edit from here?" rewind confirmation modal state
    @State private var pendingRewind: PendingRewindRequest? = nil
    @State private var resolvedRewindTarget: (requestID: UUID, messageId: String?, reverseIndex: Int)? = nil

    // Task progress panel dismiss state & history prepend scroll lock
    @State private var isTaskProgressDismissed = false
    @State private var suppressBottomAutoScroll = false

    // @ / # / / Command Menu state (hover NEVER triggers scroll; only keyboard navigation increments scroll nonce)
    @State private var activeTrigger: ComposerTriggerDetector.Match? = nil
    @State private var dismissedTriggerRange: NSRange? = nil
    @State private var fileSuggestions: [RemoteFiles.FileSearchHit] = []
    @State private var fileSearchLoading = false
    @State private var fileSearchTask: Task<Void, Never>? = nil
    @State private var availableSkills: [SkillScanner.Skill] = []
    @State private var highlightedMenuIndex = 0
    @State private var menuKeyboardScrollNonce = 0

    // Timeline scroll-to-end & minimap & citation highlight state (decoupled from per-frame scroll updates!)
    @State private var visibilityTracker = TimelineVisibilityTracker()
    @State private var scrollController = TimelineScrollController()
    @State private var selectionCoordinator = TimelineSelectionCoordinator()
    @State private var isNearBottom: Bool = true
    @State private var turnStartFallback: Date? = nil
    @State private var cachedMinimapItems: [TimelineMinimapItem] = []
    @State private var pendingScrollTarget: (entryID: String, nonce: UUID)? = nil
    @State private var scrollToBottomNonce = 0
    @State private var activeTextSelection: ActiveTextSelection? = nil
    @State private var creatingCitationSelection: ActiveTextSelection? = nil
    @State private var citationPopoverRect: CGRect? = nil
    @State private var activeCitationHighlight: ActiveCitationHighlight? = nil

    // Coordinate & click-outside hit-test anchors
    @State private var timelineAnchorBox = AnchorViewBox()
    @State private var drawerAnchorBox = AnchorViewBox()
    @State private var composerTextAnchorBox = AnchorViewBox()

    private var selection: SessionSelection { SessionSelection(computerID: conversation.computerID, terminalID: conversation.terminalID) }
    private var status: TerminalSession.AgentStatus? { conversation.status }
    private var isWorking: Bool { conversation.isTurnRunning || status?.state == .working }
    private var isBlocked: Bool { conversation.activePermission != nil || status?.state == .blocked }
    private var isRunningOrPending: Bool {
        isWorking || optimisticWorking || !conversation.pendingPrompts.isEmpty
    }

    private var activeAgent: AgentKind {
        conversation.agent ?? .claude
    }

    private var workspaceRoot: String? {
        conversation.summary?.cwd ?? conversation.summary?.workspacePath
    }

    private var sessionCitations: [ChatCitation] {
        model.citations[selection] ?? []
    }

    private var sessionElementNotes: [ElementNote] {
        model.elementNotes[selection] ?? []
    }

    private var inlineMentions: [ComposerInlineMention] {
        ComposerInlineMention.extract(from: draft)
    }

    private var availableModels: [DisplayModelOption] {
        let eng = activeAgent.id
        if !conversation.modelOptions.isEmpty {
            return conversation.modelOptions.map { opt in
                DisplayModelOption(
                    engine: eng,
                    id: opt.id,
                    displayName: Self.displayLabel(for: opt),
                    badge: opt.provider.flatMap { $0 == "openai" || $0 == "claude" ? nil : $0 },
                    description: opt.desc,
                    efforts: opt.efforts,
                    defaultEffort: opt.defaultEffort
                )
            }
        }
        if let cat = fallbackCatalog, !cat.models.isEmpty {
            return cat.models.map { opt in
                DisplayModelOption(
                    engine: eng,
                    id: opt.id,
                    displayName: opt.displayName,
                    badge: opt.badge,
                    description: "",
                    efforts: Self.defaultEfforts(for: activeAgent, modelID: opt.id),
                    defaultEffort: "high"
                )
            }
        }
        return activeAgent.models.map { opt in
            DisplayModelOption(
                engine: eng,
                id: opt.id,
                displayName: opt.displayName,
                badge: opt.badge,
                description: "",
                efforts: Self.defaultEfforts(for: activeAgent, modelID: opt.id),
                defaultEffort: "high"
            )
        }
    }

    /// All locally installed & configured providers and their models for seamless cross-provider switching.
    private var providerSections: [ProviderSection] {
        var sections: [ProviderSection] = []
        var seenEngines = Set<String>()

        for prov in conversation.availableProviders {
            let eng = prov.engine.lowercased()
            guard !eng.isEmpty, seenEngines.insert(eng).inserted else { continue }
            let kind = AgentKind.resolve(eng) ?? AgentKind(id: eng, displayName: prov.label, command: eng)
            let models: [DisplayModelOption]
            if !prov.modelOptions.isEmpty {
                models = prov.modelOptions.map { opt in
                    DisplayModelOption(
                        engine: eng,
                        id: opt.id,
                        displayName: Self.displayLabel(for: opt),
                        badge: opt.provider.flatMap { $0 == "openai" || $0 == "claude" ? nil : $0 },
                        description: opt.desc,
                        efforts: opt.efforts,
                        defaultEffort: opt.defaultEffort.isEmpty ? (opt.efforts.isEmpty ? "" : prov.defaultEffort) : opt.defaultEffort
                    )
                }
            } else if eng == activeAgent.id {
                models = availableModels
            } else {
                models = kind.models.map { opt in
                    DisplayModelOption(
                        engine: eng,
                        id: opt.id,
                        displayName: opt.displayName,
                        badge: opt.badge,
                        description: "",
                        efforts: Self.defaultEfforts(for: kind, modelID: opt.id),
                        defaultEffort: prov.defaultEffort
                    )
                }
            }
            guard !models.isEmpty || !prov.available else { continue }
            sections.append(ProviderSection(
                engine: eng,
                agent: kind,
                label: prov.label,
                short: prov.short,
                available: prov.available,
                status: prov.status,
                authStatus: prov.authStatus,
                authLabel: prov.authLabel,
                unavailableReason: prov.unavailableReason,
                models: models
            ))
        }

        // Always guarantee the session's active provider is represented even before `ai:allModels` returns.
        if !seenEngines.contains(activeAgent.id), !availableModels.isEmpty {
            sections.insert(ProviderSection(
                engine: activeAgent.id,
                agent: activeAgent,
                label: activeAgent.displayName,
                short: activeAgent.displayName,
                available: true,
                status: "ready",
                authStatus: "unknown",
                authLabel: "",
                unavailableReason: nil,
                models: availableModels
            ), at: 0)
        }

        // Automatically float the currently selected provider to the very top (followed by other available
        // providers, with unavailable providers at the end), and float favorited models to the top of each provider!
        let activeEng = activeAgent.id
        let favKeys = Set(conversation.favoriteModels.map(\.compositeKey))
        let prioritized = RemoteAI.prioritizeProviders(
            sections,
            activeEngine: activeEng,
            engineOf: \.engine,
            isAvailable: \.available
        )
        return prioritized.map { sec in
            let orderedModels = RemoteAI.prioritizeModelsWithFavorites(sec.models) { opt in
                favKeys.contains(RemoteAI.FavoriteModel(engine: sec.engine, model: opt.id).compositeKey)
            }
            return ProviderSection(
                engine: sec.engine,
                agent: sec.agent,
                label: sec.label,
                short: sec.short,
                available: sec.available,
                status: sec.status,
                authStatus: sec.authStatus,
                authLabel: sec.authLabel,
                unavailableReason: sec.unavailableReason,
                models: orderedModels
            )
        }
    }

    private var currentModelID: String? {
        if !conversation.activeModel.isEmpty {
            return RemoteAI.normalizeLegacyModelSelection(
                engine: activeAgent.id,
                model: conversation.activeModel,
                effort: conversation.activeEffort
            ).model
        }
        if let defId = fallbackCatalog?.activeDefaultID, !defId.isEmpty {
            return defId
        }
        return availableModels.first?.id
    }

    private var currentModel: DisplayModelOption? {
        if let id = currentModelID {
            if let exact = availableModels.first(where: { $0.id.caseInsensitiveCompare(id) == .orderedSame }) {
                return exact
            }
            // Show the exact live active model reported by the CLI even if it is not in the catalog list yet.
            return DisplayModelOption(
                engine: activeAgent.id,
                id: id,
                displayName: CLIModelDiscovery.prettyModelName(id),
                badge: "Active",
                description: "",
                efforts: Self.defaultEfforts(for: activeAgent, modelID: id),
                defaultEffort: conversation.activeEffort
            )
        }
        return availableModels.first
    }

    private var supportedEffortsForCurrentModel: [String] {
        if let m = currentModel {
            if !m.efforts.isEmpty { return m.efforts }
            // When live provider catalog explicitly defines this model with empty `efforts` (e.g. Orchestrator),
            // honor that so the Thinking Level column accurately shows "No effort levels".
            if !conversation.modelOptions.isEmpty,
               conversation.modelOptions.contains(where: { $0.id.caseInsensitiveCompare(m.id) == .orderedSame }) {
                return []
            }
        }
        return Self.defaultEfforts(for: activeAgent, modelID: currentModel?.id ?? "")
    }

    private var effectiveEffort: String {
        let supported = supportedEffortsForCurrentModel
        guard !supported.isEmpty else { return "" }
        let normActive = RemoteAI.normalizeLegacyModelSelection(
            engine: activeAgent.id,
            model: conversation.activeModel,
            effort: conversation.activeEffort
        ).effort
        if !normActive.isEmpty && supported.contains(where: { $0.caseInsensitiveCompare(normActive) == .orderedSame }) {
            return normActive
        }
        if let def = currentModel?.defaultEffort, !def.isEmpty,
           supported.contains(where: { $0.caseInsensitiveCompare(def) == .orderedSame }) {
            return def
        }
        return supported.contains("high") ? "high" : (supported.first ?? "")
    }

    private var showScrollToEndButton: Bool {
        !isNearBottom && conversation.hasConversation
    }

    // Filtered items for the active `@` / `#` / `/` drawer
    private var commandMenuItems: [CommandMenuItem] {
        guard let trigger = activeTrigger else { return [] }
        let q = trigger.query.trimmingCharacters(in: .whitespacesAndNewlines)
        switch trigger.kind {
        case .file:
            return fileSuggestions.prefix(24).map { .file(path: $0.relativePath, isDir: $0.kind == .folder) }
        case .skill:
            let filtered = q.isEmpty
                ? availableSkills
                : availableSkills.filter {
                    $0.name.localizedCaseInsensitiveContains(q) || $0.description.localizedCaseInsensitiveContains(q)
                }
            return filtered.prefix(24).map { .skill($0) }
        case .command:
            let cmds = ComposerSlashCommand.catalog(for: activeAgent)
            let filtered = q.isEmpty
                ? cmds
                : cmds.filter {
                    $0.command.localizedCaseInsensitiveContains(q) || $0.description.localizedCaseInsensitiveContains(q)
                }
            return filtered.prefix(20).map { .command($0) }
        }
    }

    private var isCommandMenuOpen: Bool {
        activeTrigger != nil
    }

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                subHeader

                ZStack(alignment: .bottom) {
                    timelineWithMinimap
                        .overlay(alignment: .top) {
                            TopbarScrollFadeOverlay(height: 24)
                        }

                    // Floating selection "Cite / 引用" toolbar + annotation editor anchored BELOW the selected text (never obscuring it!)
                    if activeTextSelection != nil || creatingCitationSelection != nil {
                        GeometryReader { geo in
                            let fallbackRect = CGRect(x: geo.size.width / 2 - 20, y: geo.size.height / 2 - 12, width: 40, height: 24)
                            let anchorRect = citationPopoverRect ?? fallbackRect
                            ZStack(alignment: .topLeading) {
                                if let sel = activeTextSelection,
                                   let selRect = selectionOverlayRect(for: sel, in: geo.size) {
                                    let btnCenterX = max(56, min(geo.size.width - 56, selRect.midX))
                                    let btnTopY = selRect.minY >= 40 ? (selRect.minY - 34) : min(geo.size.height - 96, selRect.maxY + 8)
                                    FloatingCiteButton {
                                        citationPopoverRect = selRect
                                        creatingCitationSelection = sel
                                        activeTextSelection = nil
                                    }
                                    .padding(.leading, max(12, btnCenterX - 38))
                                    .padding(.top, max(8, btnTopY))
                                    .transition(.opacity.combined(with: .scale(scale: 0.94)))
                                }

                                // Anchor NSPopover directly to the exact selection rect with `arrowEdge: .bottom` so the
                                // annotation editor ALWAYS opens cleanly BELOW the selected text without ever covering it!
                                Color.clear
                                    .frame(width: max(24, anchorRect.width), height: max(20, anchorRect.height) + 6)
                                    .allowsHitTesting(false)
                                    .popover(
                                        isPresented: Binding(
                                            get: { creatingCitationSelection != nil },
                                            set: { if !$0 { creatingCitationSelection = nil } }
                                        ),
                                        attachmentAnchor: .rect(.bounds),
                                        arrowEdge: .bottom
                                    ) {
                                        if let sel = creatingCitationSelection {
                                            CitationCommentEditorView(
                                                quotedText: sel.quotedText,
                                                initialComment: "",
                                                isEditing: false,
                                                onSave: { comment in
                                                    let citation = ChatCitation(
                                                        entryID: sel.entryID,
                                                        blockIndex: sel.blockIndex,
                                                        quotedText: sel.quotedText,
                                                        prefixContext: sel.prefixContext,
                                                        suffixContext: sel.suffixContext,
                                                        rangeLocation: sel.rangeLocation,
                                                        rangeLength: sel.rangeLength,
                                                        comment: comment.trimmingCharacters(in: .whitespacesAndNewlines)
                                                    )
                                                    model.citations[selection, default: []].append(citation)
                                                    creatingCitationSelection = nil
                                                    editorController.focus()
                                                },
                                                onCancel: {
                                                    creatingCitationSelection = nil
                                                }
                                            )
                                        }
                                    }
                                    .padding(.leading, max(12, min(geo.size.width - max(24, anchorRect.width) - 12, anchorRect.minX)))
                                    .padding(.top, max(8, min(geo.size.height - 32, anchorRect.minY)))
                            }
                            .animation(.easeOut(duration: 0.12), value: activeTextSelection?.quotedText)
                        }
                    }

                    VStack(spacing: 6) {
                        // ScrollToEndButton above composer
                        if showScrollToEndButton {
                            HStack(spacing: 10) {
                                Spacer(minLength: 0)
                                ScrollToEndButton(
                                    summary: isRunningOrPending ? String(appLocalized: "Working") : nil,
                                    onScrollToEnd: {
                                        isNearBottom = true
                                        scrollController.scrollToEnd()
                                        scrollToBottomNonce += 1
                                    }
                                )
                                .transition(.opacity.combined(with: .move(edge: .bottom)))
                                Spacer(minLength: 0)
                            }
                            .animation(.easeOut(duration: 0.14), value: showScrollToEndButton)
                            .padding(.horizontal, 16)
                        }

                        if isBlocked {
                            approvalBanner
                                .padding(.horizontal, 16)
                                .frame(maxWidth: WorkbenchTheme.chatWidth - 48)
                        }
                        if showMiniTerminal {
                            TerminalPaneView(session: session, terminalID: conversation.terminalID).keepsLeftToRight()
                                .frame(height: 210)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .strokeBorder(WorkbenchTheme.composerBorder(for: colorScheme), lineWidth: 1)
                                )
                                .overlay(alignment: .topTrailing) {
                                    Button { showMiniTerminal = false } label: { Image(systemName: "xmark.circle.fill") }
                                        .buttonStyle(.plain)
                                        .t3Tooltip("Close inline terminal")
                                        .padding(8)
                                }
                                .padding(.horizontal, 16)
                                .frame(maxWidth: WorkbenchTheme.chatWidth - 48)
                        }
                        composerArea
                    }
                }
                .background(ViewAnchorCapture(box: timelineAnchorBox))
            }

            // 1:1 T3 Code "Edit from here?" confirmation modal
            if let req = pendingRewind {
                EditFromHereModal(
                    request: req,
                    onCancel: { pendingRewind = nil },
                    onConfirm: { restoreFiles in
                        confirmEditFromHere(req, restoreFiles: restoreFiles)
                    }
                )
                .zIndex(95)
                .transition(.opacity)
            }

            // 1:1 T3 Code ExpandedImageDialog lightbox overlay
            if let lightbox = expandedLightbox {
                ExpandedImageLightboxOverlay(
                    items: lightbox.items,
                    currentIndex: lightbox.index,
                    onClose: { expandedLightbox = nil }
                )
                .zIndex(100)
                .transition(.opacity)
            }
        }
        .background(
            OutsideClickDismissMonitor(
                isActive: isCommandMenuOpen,
                protectedBoxes: [drawerAnchorBox, composerTextAnchorBox],
                onOutsideClick: { dismissCommandMenu() }
            )
            .frame(width: 0, height: 0)
        )
        .popover(
            isPresented: Binding(
                get: { tappedSkillPreview != nil || tappedUnknownSkillName != nil },
                set: {
                    if !$0 {
                        tappedSkillPreview = nil
                        tappedUnknownSkillName = nil
                    }
                }
            ),
            arrowEdge: .top
        ) {
            if let skill = tappedSkillPreview {
                SkillQuickPreviewPopover(
                    name: skill.name,
                    description: skill.description,
                    sourceLabel: skill.source.label,
                    instructionsPath: skill.path,
                    onViewInstructions: { path in
                        tappedSkillPreview = nil
                        openFileInRightSidebar(path)
                    }
                )
            } else if let name = tappedUnknownSkillName {
                SkillQuickPreviewPopover(
                    name: name,
                    description: nil,
                    sourceLabel: nil,
                    instructionsPath: nil,
                    onViewInstructions: { _ in }
                )
            }
        }
        .onAppear {
            conversation.startLive()
            takeInsertedContent()
            cachedMinimapItems = TimelineMinimapItem.build(from: conversation.timelineEntries)
            refreshCLIModelsAndSkills()
        }
        .onDisappear {
            conversation.stopLive()
            fileSearchTask?.cancel()
            visibilityTracker.reset()
        }
        .onChange(of: conversation.timelineEntries.count) { _, _ in
            cachedMinimapItems = TimelineMinimapItem.build(from: conversation.timelineEntries)
        }
        .onChange(of: conversation.layoutResetNonce) { _, _ in
            cachedMinimapItems = TimelineMinimapItem.build(from: conversation.timelineEntries)
        }
        .onChange(of: activeAgent.id) { _, _ in
            let agent = activeAgent
            Task {
                fallbackCatalog = await model.localModelCatalog(for: agent, force: false)
            }
        }
        .onChange(of: workspaceRoot) { _, _ in
            refreshSkills()
        }
        .onChange(of: conversation.isTurnRunning) { wasRunning, running in
            if running {
                if !wasRunning { isTaskProgressDismissed = false }
                optimisticWorking = false
                stoppingPending = false
            } else {
                optimisticWorking = false
                stoppingPending = false
            }
        }
        .onChange(of: status?.state) { oldState, newState in
            if newState == .working {
                if oldState != .working { isTaskProgressDismissed = false }
                optimisticWorking = false
                stoppingPending = false
            } else if newState == .done || newState == .idle || newState == .blocked {
                if oldState == .working || stoppingPending {
                    optimisticWorking = false
                    stoppingPending = false
                }
            }
        }
        .onChange(of: draft) { _, _ in
            if !isComposing { updateTriggerState() }
        }
        .onChange(of: cursorUTF16) { _, _ in
            if !isComposing { updateTriggerState() }
        }
        .onChange(of: model.composerInsert[selection]) { _, _ in takeInsertedContent() }
        .onChange(of: model.elementNotes[selection]?.count ?? 0) { old, new in if new > old { editorController.focusAtEnd() } }
    }

    // MARK: slim T3-style context subheader

    private var subHeader: some View {
        HStack(spacing: 8) {
            if let folder = workspaceRoot {
                Image(systemName: "folder")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Text(folder)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .truncationMode(.head)
                    .lineLimit(1)
            }
            Spacer()
            statusPill
            Button {
                withAnimation(.easeInOut(duration: 0.14)) { showMiniTerminal.toggle() }
            } label: {
                Image(systemName: "terminal")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(showMiniTerminal ? Color.primary : Color.secondary)
                    .frame(width: 24, height: 22)
                    .background(showMiniTerminal ? Color.primary.opacity(0.11) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            }
            .buttonStyle(.plain)
            .t3Tooltip("Toggle inline terminal", side: .bottom)

            Button { Task { await conversation.refresh() } } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 22)
            }
            .buttonStyle(.plain)
            .t3Tooltip("Refresh the conversation", side: .bottom)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
    }

    @ViewBuilder
    private var statusPill: some View {
        let effectiveState: TerminalSession.AgentStatus.State? = isBlocked
            ? .blocked
            : (isRunningOrPending ? .working : status?.state)
        if let state = effectiveState {
            let (text, color): (LocalizedStringKey, Color) = switch state {
            case .working: ("Working", .blue)
            case .blocked: ("Needs you", .orange)
            case .done: ("Finished", .green)
            case .idle, .sleep: ("Idle", .secondary)
            }
            HStack(spacing: 4) {
                Circle().fill(color).frame(width: 5.5, height: 5.5)
                Text(text)
            }
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(color.opacity(0.13), in: Capsule())
            .foregroundStyle(color)
        }
    }

    // MARK: timeline + 1:1 T3 Code TimelineMinimap + ScrollObserver

    private var timelineWithMinimap: some View {
        ScrollViewReader { proxy in
            ZStack(alignment: .leading) {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        TimelineHistoryControlView(
                            hasMoreHistory: conversation.hasMoreHistory,
                            isLoading: conversation.isLoadingEarlier,
                            errorText: conversation.historyLoadError,
                            onLoadEarlier: {
                                loadEarlierMaintainingScroll(proxy: proxy)
                            }
                        )
                        switch conversation.load {
                        case .loading where conversation.allItems.isEmpty:
                            HStack(spacing: 8) {
                                TaoGeometricLoader(size: .small)
                                Text("Loading the conversation…").foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.top, 80)
                        case .failed(let message) where conversation.allItems.isEmpty:
                            EmptyStateView(symbol: "exclamationmark.triangle", title: "Could not load the conversation",
                                           detail: LocalizedStringKey(message)) {
                                Button("Retry") { Task { await conversation.retry() } }
                                    .t3Tooltip("Reload conversation history")
                            }
                        default:
                            if !conversation.hasConversation && conversation.pendingPrompts.isEmpty {
                                noTranscript
                            } else {
                                let entries = conversation.timelineEntries
                                // T3: the button exists only when the provider can roll back; disabled while working/reverting.
                                let showEditUser = conversation.supportsConversationRewind
                                let canEditUser = !isRunningOrPending && !conversation.isReverting
                                let hasLiveWorkLog: Bool = {
                                    if case .workLog(let g) = entries.last { return g.isRunning }
                                    return false
                                }()
                                ForEach(entries) { entry in
                                    TimelineEntryView(
                                        entry: entry,
                                        activeHighlight: activeCitationHighlight?.entryID == entry.id ? activeCitationHighlight : nil,
                                        showEditUserMessage: showEditUser,
                                        canEditUserMessage: canEditUser,
                                        fallbackTurnStart: conversation.turnStartedAt,
                                        onSelectionChanged: { sel in
                                            activeTextSelection = sel
                                        },
                                        onEditUserMessage: { entryID, text in
                                            beginEditFromHere(entryID: entryID, text: text)
                                        }
                                    )
                                    .equatable()
                                    .id(entry.id)
                                    .trackTimelineVisibility(id: entry.id, tracker: visibilityTracker)
                                }
                                ForEach(Array(conversation.pendingPrompts.enumerated()), id: \.offset) { _, prompt in
                                    UserBubble(text: prompt, pending: true)
                                }
                                if isRunningOrPending && !hasLiveWorkLog {
                                    let replyStreaming = conversation.allItems.last?.role == .assistant
                                    let started: Date = {
                                        if let t = conversation.turnStartedAt { return t }
                                        if let s = status?.since, s > 0 {
                                            return Date(timeIntervalSince1970: s > 1e11 ? s / 1000.0 : s)
                                        }
                                        return turnStartFallback ?? Date()
                                    }()
                                    T3PendingTurnIndicatorView(
                                        startedAt: started,
                                        showThinkingRow: !replyStreaming
                                    )
                                }
                            }
                        }
                        // Bottom breathing space so the last message scrolls clear above the floating composer
                        Color.clear
                            .frame(height: 165)
                            .id("bottom")
                            .modifier(BottomSentinelVisibilityModifier {
                                if !isNearBottom {
                                    isNearBottom = true
                                }
                            })
                    }
                    .padding(.horizontal, 52)
                    .padding(.top, 22)
                    .frame(maxWidth: WorkbenchTheme.chatWidth, alignment: .leading)
                    .frame(maxWidth: .infinity)
                    .environment(\.timelineSelectionCoordinator, selectionCoordinator)
                    .background(
                        TimelineScrollObserver(
                            controller: scrollController,
                            onNearBottomChanged: { near in
                                if isNearBottom != near { isNearBottom = near }
                            },
                            onUserScrolled: {
                                if activeTextSelection != nil {
                                    activeTextSelection = nil
                                }
                            }
                        )
                        .frame(width: 0, height: 0)
                    )
                }
                .defaultScrollAnchor(.bottom)
                .onChange(of: conversation.hasConversation, initial: true) { _, hasHistory in
                    if hasHistory { proxy.scrollTo("bottom", anchor: .bottom) }
                }
                .onChange(of: conversation.timelineEntries.count) { _, _ in
                    if isNearBottom && !suppressBottomAutoScroll && !conversation.isLoadingEarlier {
                        proxy.scrollTo("bottom", anchor: .bottom)
                    } else {
                        DispatchQueue.main.async {
                            scrollController.clampScrollBoundsIfNeeded()
                        }
                    }
                }
                .onChange(of: conversation.layoutResetNonce) { _, _ in
                    DispatchQueue.main.async {
                        scrollController.clampScrollBoundsIfNeeded()
                        if isNearBottom {
                            proxy.scrollTo("bottom", anchor: .bottom)
                            scrollController.scrollToEnd()
                        }
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
                        scrollController.clampScrollBoundsIfNeeded()
                    }
                }
                .onChange(of: conversation.allItems.last?.text.count) { _, _ in
                    if isRunningOrPending && isNearBottom {
                        proxy.scrollTo("bottom", anchor: .bottom)
                    }
                }
                .onChange(of: conversation.pendingPrompts.count) { _, _ in
                    isNearBottom = true
                    withAnimation(.easeOut(duration: 0.16)) { proxy.scrollTo("bottom", anchor: .bottom) }
                }
                .onChange(of: scrollToBottomNonce) { _, _ in
                    isNearBottom = true
                    withAnimation(.easeOut(duration: 0.20)) {
                        proxy.scrollTo("bottom", anchor: .bottom)
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
                        var tx = Transaction()
                        tx.disablesAnimations = true
                        withTransaction(tx) {
                            proxy.scrollTo("bottom", anchor: .bottom)
                        }
                        scrollController.scrollToEnd()
                    }
                }
                .onChange(of: pendingScrollTarget?.nonce) { _, _ in
                    guard let target = pendingScrollTarget else { return }
                    withAnimation(.easeInOut(duration: 0.26)) {
                        proxy.scrollTo(target.entryID, anchor: .center)
                    }
                }

                // 1:1 T3 Code floating TimelineMinimap in the left gutter (isolated visibility observation)
                TimelineMinimap(
                    items: cachedMinimapItems,
                    visibility: visibilityTracker,
                    onSelect: { item in
                        withAnimation(.easeInOut(duration: 0.22)) {
                            proxy.scrollTo(item.entryID, anchor: .top)
                        }
                    }
                )
            }
        }
    }

    private var noTranscript: some View {
        VStack(spacing: 12) {
            AgentIconView(agent: conversation.agent, size: 36)
            Text(conversation.agent == nil ? String(appLocalized: "Plain terminal session") : String(appLocalized: "Waiting for the first message"))
                .font(.headline)
            Text(conversation.agent == nil
                 ? String(appLocalized: "Type a shell command below, or switch to Terminal to interact directly.")
                 : String(appLocalized: "Send a prompt below to start talking to the agent, or type @ for files, # for skills, / for commands."))
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            Button("Open Terminal") { model.centerMode = .terminal }
                .t3Tooltip("Switch to live Terminal view", shortcut: "⌘2")
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 64)
    }

    // MARK: approval banner

    private var approvalBanner: some View {
        let promptMsg = conversation.activePermission?.summary
            ?? status?.message
            ?? String(appLocalized: "The agent is waiting for your answer.")
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
                Text(promptMsg)
                    .font(.callout.weight(.medium))
                    .lineLimit(3)
                Spacer()
            }
            HStack(spacing: 8) {
                Button { try? conversation.answer(.allowOnce) } label: { Label("Allow", systemImage: "checkmark") }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.return, modifiers: [.command, .shift])
                    .t3Tooltip("Allow this action once", shortcut: "⇧⌘⏎")
                if conversation.activePermission == nil, ApprovalKeys.keys(for: .allowAlways, agent: conversation.agent) != nil {
                    Button { try? conversation.answer(.allowAlways) } label: { Label("Always Allow", systemImage: "checkmark.seal") }
                        .t3Tooltip("Allow this tool for the rest of the session")
                }
                Button(role: .destructive) { try? conversation.answer(.deny) } label: { Label("Deny", systemImage: "xmark") }
                    .keyboardShortcut(.escape, modifiers: [.command])
                    .t3Tooltip("Deny this action", shortcut: "⌘Esc")
                Spacer()
                Button(showMiniTerminal ? "Hide Terminal" : "See in Terminal") { showMiniTerminal.toggle() }
                    .t3Tooltip("Some prompts have more options: answer them in the terminal")
            }
        }
        .padding(12)
        .background(Color.orange.opacity(0.11), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.orange.opacity(0.28), lineWidth: 1))
    }

    // MARK: 1:1 T3 Code Floating Composer Surface + Citations + Interactive Chips + @/#// Drawer

    private var hasComposerContextRow: Bool {
        !sessionCitations.isEmpty || !sessionElementNotes.isEmpty || !inlineMentions.isEmpty
    }

    /// Shows the floating Task Progress Panel ONLY while a turn is actively running with incomplete tasks
    /// and has not been closed by the user; once the task stops or completes, it disappears cleanly while
    /// the checklist remains viewable inline inside the timeline's `WorkLogGroupView` (1:1 T3 Code).
    private var shouldShowTaskProgressPanel: Bool {
        guard isRunningOrPending, !isTaskProgressDismissed else { return false }
        let steps = conversation.taskSteps
        guard !steps.isEmpty else { return false }
        return steps.contains { $0.status != .completed }
    }

    private var composerArea: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let comments = model.reviewComments[selection], !comments.isEmpty {
                ReviewCommentChips(comments: comments, onRemove: { id in
                    model.reviewComments[selection]?.removeAll { $0.id == id }
                }, onSend: {
                    let prompt = ReviewComment.prompt(for: comments, preface: String(appLocalized: "Please address these review comments:"))
                    sendTextAndAttachments(prompt)
                    model.reviewComments[selection] = nil
                })
                .padding(.horizontal, 4)
            }

            // Active-turn Task Progress Panel with explicit Close button; auto-hides as soon as the turn stops
            if shouldShowTaskProgressPanel {
                TaskProgressPanel(
                    steps: conversation.taskSteps,
                    onClose: {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            isTaskProgressDismissed = true
                        }
                    }
                )
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }

            // Attached Command Drawer docked directly above the composer surface (exact T3 Code ComposerCommandMenu)
            if isCommandMenuOpen, let trigger = activeTrigger {
                composerCommandDrawer(for: trigger)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }

            // Main rounded-2xl Composer Card (`ComposerSurface.Main`)
            VStack(alignment: .leading, spacing: 0) {
                if !pendingAttachments.isEmpty {
                    attachmentMediaRow
                        .padding(.horizontal, 14)
                        .padding(.top, 12)
                }

                // T3 Code Context Chips Strip: Citations (multi-annotation + jump/flash + edit) + @file + #skill links
                if hasComposerContextRow {
                    composerContextChipsRow
                        .padding(.horizontal, 12)
                        .padding(.top, pendingAttachments.isEmpty ? 10 : 8)
                }

                // Native IME-safe AppKit NSTextView with placeholder overlay
                ZStack(alignment: .topLeading) {
                    if draft.isEmpty && !isComposing {
                        Text(isBlocked
                             ? "Answer the agent, or type a new instruction…"
                             : "Ask anything…  (@ files · # skills · / commands)")
                            .font(.system(size: 13.5))
                            .foregroundStyle(.tertiary)
                            .padding(.leading, 5)
                            .padding(.top, 5)
                            .allowsHitTesting(false)
                    }
                    ComposerTextView(
                        text: $draft,
                        cursorUTF16: $cursorUTF16,
                        measuredHeight: $editorHeight,
                        isComposing: $isComposing,
                        controller: editorController,
                        isCommandMenuOpen: isCommandMenuOpen,
                        onSubmit: { sendTextAndAttachments(draft) },
                        onMenuMove: { delta in moveMenuHighlight(delta) },
                        onMenuSelect: { selectHighlightedMenuItem() },
                        onMenuDismiss: { dismissCommandMenu() },
                        onPasteImage: { pasteClipboardImage(silentIfEmpty: true) },
                        onTapMention: { mention in handleTapInlineMention(mention) }
                    )
                    .frame(height: editorHeight)
                }
                .padding(.horizontal, 12)
                .padding(.top, (pendingAttachments.isEmpty && !hasComposerContextRow) ? 12 : 8)
                .padding(.bottom, 6)
                .background(ViewAnchorCapture(box: composerTextAnchorBox))

                // Exact T3 Code Composer Footer Row (`ChatComposer.tsx:4066-4183`)
                HStack(spacing: 6) {
                    // LEFT: Exact T3 Code Paperclip attachment icon (`ComposerAttachButton`)
                    Button { pickFilesAndImages() } label: {
                        Image(systemName: "paperclip")
                            .font(.system(size: 14.5, weight: .regular))
                            .foregroundStyle(.secondary)
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .t3Tooltip("Attach files or images", shortcut: "⌘V")

                    if let composerNotice {
                        Text(composerNotice)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else if let sendError {
                        Text(sendError)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 8)

                    // RIGHT: Live synced Model & Effort picker + Primary Action / Stop circular buttons
                    if !availableModels.isEmpty {
                        modelAndEffortTrigger
                    }

                    if uploadingAttachments || switchingModel {
                        TaoGeometricLoader(size: .small)
                            .padding(.horizontal, 4)
                    }

                    primaryActionButtons
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
                .padding(.top, 2)
            }
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(WorkbenchTheme.composerSurface(for: colorScheme))
                    .shadow(color: .black.opacity(colorScheme == .dark ? 0.22 : 0.08), radius: 12, y: 3)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(
                        isDropTargeted ? Color.accentColor : WorkbenchTheme.composerBorder(for: colorScheme),
                        lineWidth: isDropTargeted ? 1.8 : 1
                    )
            )
            .onDrop(of: [.image, .fileURL], isTargeted: $isDropTargeted) { providers in
                handleDrop(providers)
            }

            if showQuickKeys {
                HStack(spacing: 6) {
                    keyButton("Esc", "\u{1b}", help: "Escape")
                    keyButton("⌃C", "\u{03}", help: "Interrupt (Ctrl-C)")
                    keyButton("↑", "\u{1b}[A", help: "Up")
                    keyButton("↓", "\u{1b}[B", help: "Down")
                    keyButton("Tab", "\t", help: "Tab")
                    keyButton("⏎", "\r", help: "Enter")
                    Spacer()
                }
                .controlSize(.small)
                .padding(.horizontal, 6)
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
        .padding(.top, 4)
        .frame(maxWidth: WorkbenchTheme.chatWidth - 48)
    }

    // MARK: Interactive Context Chips Row (Citations + @file + #skill)

    private var composerContextChipsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(sessionCitations) { citation in
                    ComposerCitationChip(
                        citation: citation,
                        onJumpToSource: {
                            jumpAndHighlight(citation)
                        },
                        onUpdateComment: { updated in
                            updateCitationComment(id: citation.id, comment: updated)
                        },
                        onRemove: {
                            model.citations[selection]?.removeAll { $0.id == citation.id }
                        }
                    )
                }

                ForEach(sessionElementNotes) { item in
                    ComposerElementChip(
                        item: item,
                        onUpdateNote: { updated in
                            guard let i = model.elementNotes[selection]?.firstIndex(where: { $0.id == item.id }) else { return }
                            model.elementNotes[selection]?[i].note = updated
                        },
                        onRemove: {
                            model.elementNotes[selection]?.removeAll { $0.id == item.id }
                        }
                    )
                }

                ForEach(inlineMentions) { mention in
                    switch mention.kind {
                    case .file:
                        ComposerFileMentionChip(
                            path: mention.value,
                            isImage: Self.isImageFilename(mention.value),
                            onOpen: { openReferencedFile(mention.value) },
                            onRemove: { editorController.removeMention(range: mention.range) }
                        )
                    case .skill:
                        let matched = findSkill(named: mention.value)
                        ComposerSkillMentionChip(
                            name: mention.value,
                            skill: matched,
                            onViewInstructions: { path in openFileInRightSidebar(path) },
                            onRemove: { editorController.removeMention(range: mention.range) }
                        )
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func jumpAndHighlight(_ citation: ChatCitation) {
        pendingScrollTarget = (citation.entryID, UUID())
        activeCitationHighlight = ActiveCitationHighlight(citation: citation)
    }

    private func updateCitationComment(id: UUID, comment: String) {
        guard var list = model.citations[selection],
              let idx = list.firstIndex(where: { $0.id == id }) else { return }
        list[idx].comment = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        model.citations[selection] = list
    }

    private func handleTapInlineMention(_ mention: ComposerInlineMention) {
        switch mention.kind {
        case .file:
            openReferencedFile(mention.value)
        case .skill:
            if let skill = findSkill(named: mention.value) {
                tappedSkillPreview = skill
                tappedUnknownSkillName = nil
            } else {
                // Lazy-load skills from shared cache in case the user clicked immediately after switching sessions.
                let name = mention.value
                let root = workspaceRoot
                Task {
                    let loaded = await model.skills(for: root, force: availableSkills.isEmpty ? false : true)
                    availableSkills = loaded
                    if let skill = findSkill(named: name) {
                        tappedSkillPreview = skill
                        tappedUnknownSkillName = nil
                    } else {
                        tappedSkillPreview = nil
                        tappedUnknownSkillName = name
                    }
                }
            }
        }
    }

    private func findSkill(named name: String) -> SkillScanner.Skill? {
        let target = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { return nil }
        if let exact = availableSkills.first(where: { $0.name.caseInsensitiveCompare(target) == .orderedSame }) {
            return exact
        }
        // Fallback: match skill folder basename (e.g. ~/.claude/skills/<dir>/SKILL.md) or normalized hyphen/underscore
        let normalizedTarget = target.lowercased().replacingOccurrences(of: "_", with: "-")
        return availableSkills.first { skill in
            let dirName = URL(fileURLWithPath: skill.path).deletingLastPathComponent().lastPathComponent
            if dirName.caseInsensitiveCompare(target) == .orderedSame { return true }
            let normName = skill.name.lowercased().replacingOccurrences(of: "_", with: "-")
            let normDir = dirName.lowercased().replacingOccurrences(of: "_", with: "-")
            return normName == normalizedTarget || normDir == normalizedTarget
        }
    }

    /// Maps an `ActiveTextSelection`'s AppKit window rect into top-left overlay coordinates inside the center pane,
    /// preserving the full selection box (`topY ... bottomY`) so the Cite button floats above and the annotation
    /// popover attaches strictly BELOW `bottomY` without covering any selected text.
    private func selectionOverlayRect(for sel: ActiveTextSelection, in containerSize: CGSize) -> CGRect? {
        guard containerSize.width > 0, containerSize.height > 0, let hostView = timelineAnchorBox.view else {
            return nil
        }
        let rect = sel.selectionWindowRect
        guard rect != .zero || sel.pointerWindowPoint != nil else { return nil }

        if rect != .zero {
            let localRect = hostView.convert(rect, from: nil)
            let topY: CGFloat = hostView.isFlipped ? localRect.minY : (hostView.bounds.height - localRect.maxY)
            let bottomY: CGFloat = hostView.isFlipped ? localRect.maxY : (hostView.bounds.height - localRect.minY)
            let minX = max(16, min(containerSize.width - 40, localRect.minX))
            let width = max(24, min(containerSize.width - minX - 16, localRect.width))
            let clampedTop = max(10, min(containerSize.height - 40, topY))
            let height = max(20, min(containerSize.height - clampedTop - 16, bottomY - topY))
            return CGRect(x: minX, y: clampedTop, width: width, height: height)
        } else if let ptr = sel.pointerWindowPoint {
            let localPtr = hostView.convert(ptr, from: nil)
            let swiftY = hostView.isFlipped ? localPtr.y : (hostView.bounds.height - localPtr.y)
            let minX = max(16, min(containerSize.width - 48, localPtr.x - 16))
            let topY = max(10, min(containerSize.height - 40, swiftY - 10))
            return CGRect(x: minX, y: topY, width: 32, height: 22)
        }
        return nil
    }

    private func openReferencedFile(_ rawPath: String) {
        let resolved = resolveWorkspacePath(rawPath)
        if Self.isImageFilename(resolved), let img = NSImage(contentsOfFile: resolved) {
            expandedLightbox = ([ExpandedImagePreviewItem(id: resolved, name: (resolved as NSString).lastPathComponent, image: img)], 0)
            return
        }
        openFileInRightSidebar(resolved)
    }

    private func openFileInRightSidebar(_ path: String) {
        let expanded = (path as NSString).expandingTildeInPath
        model.openInspectorPanel(.files, focusPath: expanded)
    }

    private func resolveWorkspacePath(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("/") { return trimmed }
        if trimmed.hasPrefix("~") { return (trimmed as NSString).expandingTildeInPath }
        if let root = workspaceRoot, !root.isEmpty {
            return (root as NSString).appendingPathComponent(trimmed)
        }
        return trimmed
    }

    private static func isImageFilename(_ path: String) -> Bool {
        let ext = (path as NSString).pathExtension.lowercased()
        return ["png", "jpg", "jpeg", "gif", "webp", "heic", "bmp", "tiff"].contains(ext)
    }

    // MARK: Exact T3 Code Model & Effort trigger (`ProviderModelPicker.tsx`)

    private var modelAndEffortTrigger: some View {
        Button {
            showingModelPicker.toggle()
            if showingModelPicker {
                refreshCLIModelsAndSkills(force: false)
            }
        } label: {
            HStack(spacing: 5) {
                AgentIconView(agent: activeAgent, size: 14)
                Text(currentModel?.displayName ?? activeAgent.displayName)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.primary.opacity(0.9))
                    .lineLimit(1)
                if !supportedEffortsForCurrentModel.isEmpty && !effectiveEffort.isEmpty {
                    Text(RemoteAI.effortDisplayLabel(effectiveEffort, for: activeAgent.id))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(showingModelPicker ? Color.primary.opacity(0.09) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .t3Tooltip("Switch provider, model & reasoning effort")
        .popover(isPresented: $showingModelPicker, arrowEdge: .top) {
            SyncedModelPickerPopover(
                activeEngine: activeAgent.id,
                providerSections: providerSections,
                favoriteModels: conversation.favoriteModels,
                selectedModelID: currentModel?.id,
                selectedModelName: currentModel?.displayName ?? activeAgent.displayName,
                defaultEffortForSelectedModel: currentModel?.defaultEffort ?? "",
                sourceSummary: {
                    let total = conversation.availableProviders.count
                    if total > 1 {
                        let ready = conversation.availableProviders.filter(\.available).count
                        return String(appLocalized: "\(ready)/\(total) local providers ready")
                    }
                    return conversation.modelOptions.isEmpty ? (fallbackCatalog?.sourceSummary ?? "CLI") : String(appLocalized: "Live CLI")
                }(),
                supportedEfforts: supportedEffortsForCurrentModel,
                selectedEffort: effectiveEffort,
                isTurnRunning: isRunningOrPending,
                showQuickKeys: $showQuickKeys,
                onRefresh: { refreshCLIModelsAndSkills(force: true) },
                onToggleFavorite: { eng, mod in
                    conversation.toggleFavoriteModel(engine: eng, model: mod)
                },
                onSelect: { option in
                    // T3 Code docked 3-pane behavior: keep popover open so user can pick
                    // Model (middle pane) and Thinking Level (right pane) independently!
                    applyModelSwitch(option)
                },
                onSelectEffort: { effort in
                    applyEffortSwitch(effort)
                },
                onCustomModel: { targetEngine, slug in
                    applyCustomModel(slug, targetEngine: targetEngine)
                }
            )
        }
    }

    // MARK: Exact T3 Code Primary Action & Stop Generation Buttons (`ComposerPrimaryActions.tsx`)

    private var primaryActionButtons: some View {
        HStack(spacing: 6) {
            if !isRunningOrPending || canSend {
                Button {
                    sendTextAndAttachments(draft)
                } label: {
                    ZStack {
                        Circle()
                            .fill(canSend
                                  ? (colorScheme == .dark ? Color.white : Color.black)
                                  : Color.primary.opacity(0.10))
                        Image(systemName: "arrow.up")
                            .font(.system(size: 13.5, weight: .bold))
                            .foregroundStyle(canSend
                                             ? (colorScheme == .dark ? Color.black : Color.white)
                                             : Color.secondary.opacity(0.6))
                    }
                    .frame(width: 30, height: 30)
                }
                .buttonStyle(.plain)
                .t3Tooltip(isRunningOrPending ? "Send follow-up" : "Send message", shortcut: "⏎")
                .disabled(!canSend || uploadingAttachments)
            }

            if isRunningOrPending || stoppingPending {
                Button {
                    requestStopGeneration()
                } label: {
                    ZStack {
                        Circle()
                            .fill(Color.red.opacity(stoppingPending ? 0.55 : 0.90))
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(Color.white)
                            .frame(width: 9.5, height: 9.5)
                    }
                    .frame(width: 30, height: 30)
                }
                .buttonStyle(.plain)
                .t3Tooltip(stoppingPending ? "Stopping…" : "Stop generation")
                .disabled(stoppingPending)
            }
        }
    }

    private func requestStopGeneration() {
        guard !stoppingPending else { return }
        stoppingPending = true
        optimisticWorking = false
        Task {
            do {
                try await conversation.stopTurn()
                flashNotice(String(appLocalized: "Stopped"))
                sendError = nil
            } catch {
                sendError = String(appLocalized: "Could not interrupt the agent.")
            }
            stoppingPending = false
        }
    }

    // MARK: 1:1 T3 Code Attached Command Drawer (`@` files, `#` skills, `/` commands) — Hover-Safe Scrolling!

    private func composerCommandDrawer(for trigger: ComposerTriggerDetector.Match) -> some View {
        let items = commandMenuItems
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: triggerSymbol(trigger.kind))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text(triggerHeaderTitle(trigger.kind))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("↑↓ · ⏎ · Esc")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)

            Divider().opacity(0.55)

            if items.isEmpty {
                HStack(spacing: 8) {
                    if trigger.kind == .file && fileSearchLoading {
                        TaoGeometricLoader(size: .mini)
                        Text("Searching workspace files…")
                    } else {
                        Text(triggerEmptyMessage(trigger.kind))
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                                let isActive = index == min(highlightedMenuIndex, items.count - 1)
                                Button {
                                    applyMenuItem(item)
                                } label: {
                                    commandMenuItemRow(item, isActive: isActive)
                                }
                                .buttonStyle(.plain)
                                .t3PointerCursor()
                                .id(item.id)
                                .onHover { inside in
                                    // Hover updates visual highlight ONLY; NEVER scrolls the list under the pointer!
                                    if inside && highlightedMenuIndex != index {
                                        highlightedMenuIndex = index
                                    }
                                }
                            }
                        }
                        .padding(6)
                    }
                    .frame(maxHeight: 240)
                    // Scroll ONLY in response to keyboard ↑ / ↓ navigation (never on mouse hover).
                    .onChange(of: menuKeyboardScrollNonce) { _, _ in
                        let idx = max(0, min(items.count - 1, highlightedMenuIndex))
                        if idx < items.count {
                            proxy.scrollTo(items[idx].id, anchor: nil)
                        }
                    }
                }
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(WorkbenchTheme.popoverSurface(for: colorScheme))
                .shadow(color: .black.opacity(colorScheme == .dark ? 0.35 : 0.14), radius: 14, y: -2)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(WorkbenchTheme.composerBorder(for: colorScheme), lineWidth: 1)
        )
        .background(ViewAnchorCapture(box: drawerAnchorBox))
    }

    @ViewBuilder
    private func commandMenuItemRow(_ item: CommandMenuItem, isActive: Bool) -> some View {
        HStack(spacing: 8) {
            switch item {
            case .file(let path, let isDir):
                PierreFileIconView(path: path, isDirectory: isDir, size: 14.5)
                    .frame(width: 16)
                let filename = (path as NSString).lastPathComponent
                let dir = (path as NSString).deletingLastPathComponent
                Text(filename)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if !dir.isEmpty && dir != "." {
                    Text(dir)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .truncationMode(.head)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)

            case .skill(let skill):
                Image(systemName: "wand.and.stars")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(width: 16)
                Text("#\(skill.name)")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if !skill.description.isEmpty {
                    Text(skill.description)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                Text(skill.source.label)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.07), in: Capsule())

            case .command(let cmd):
                Image(systemName: "terminal")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .frame(width: 16)
                Text(cmd.command)
                    .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(.primary)
                Text(cmd.description)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 6)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isActive ? Color.primary.opacity(0.09) : Color.clear)
        )
        .contentShape(Rectangle())
    }

    private func triggerSymbol(_ kind: ComposerTriggerDetector.Kind) -> String {
        switch kind {
        case .file: "doc.text.magnifyingglass"
        case .skill: "wand.and.stars"
        case .command: "command"
        }
    }

    private func triggerHeaderTitle(_ kind: ComposerTriggerDetector.Kind) -> LocalizedStringKey {
        switch kind {
        case .file: "Files & folders (@)"
        case .skill: "Skills (#)"
        case .command: "Commands (/)"
        }
    }

    private func triggerEmptyMessage(_ kind: ComposerTriggerDetector.Kind) -> LocalizedStringKey {
        switch kind {
        case .file: "No matching files or folders."
        case .skill: "No skills found. Try / to browse CLI commands."
        case .command: "No matching command."
        }
    }

    // MARK: @ / # / / trigger lifecycle

    private func updateTriggerState() {
        let detected = ComposerTriggerDetector.detect(in: draft, cursorUTF16: cursorUTF16)
        if let dismissed = dismissedTriggerRange, let detected, dismissed == detected.utf16Range {
            return
        }
        dismissedTriggerRange = nil
        let previous = activeTrigger
        activeTrigger = detected
        if previous?.kind != detected?.kind || previous?.query != detected?.query {
            highlightedMenuIndex = 0
        }

        guard let detected else {
            fileSearchTask?.cancel()
            fileSuggestions = []
            fileSearchLoading = false
            return
        }

        if detected.kind == .file {
            if previous?.kind != .file || previous?.query != detected.query {
                searchFiles(query: detected.query)
            }
        } else if detected.kind == .skill && availableSkills.isEmpty {
            refreshSkills()
        }
    }

    private func searchFiles(query: String) {
        fileSearchTask?.cancel()
        fileSearchLoading = true
        let root = workspaceRoot
        let isLocal = session.profile.kind == .thisMac
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        fileSearchTask = Task {
            try? await Task.sleep(nanoseconds: 60_000_000)
            guard !Task.isCancelled else { return }
            if let root, trimmed.count >= 2,
               let results = try? await session.files.searchFiles(workspace: root, query: trimmed),
               !results.isEmpty,
               !Task.isCancelled {
                fileSuggestions = Array(results.prefix(25))
                fileSearchLoading = false
                return
            }
            if isLocal, let root, !Task.isCancelled {
                let fallback = await Task.detached(priority: .userInitiated) {
                    Self.localQuickFileSearch(root: root, query: trimmed, limit: 25)
                }.value
                if !Task.isCancelled {
                    fileSuggestions = fallback
                    fileSearchLoading = false
                    return
                }
            }
            if let listing = try? await session.files.list(root), !Task.isCancelled {
                let hits = listing.entries.compactMap { entry -> RemoteFiles.FileSearchHit? in
                    if !trimmed.isEmpty && !entry.name.localizedCaseInsensitiveContains(trimmed) { return nil }
                    return RemoteFiles.FileSearchHit(
                        name: entry.name,
                        path: entry.path,
                        relativePath: entry.name,
                        kind: entry.kind,
                        size: entry.size
                    )
                }
                fileSuggestions = Array(hits.prefix(25))
            }
            fileSearchLoading = false
        }
    }

    private nonisolated static func localQuickFileSearch(root: String, query: String, limit: Int) -> [RemoteFiles.FileSearchHit] {
        let fm = FileManager.default
        let rootURL = URL(fileURLWithPath: root)
        guard let enumerator = fm.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        let skipDirs: Set<String> = ["node_modules", ".git", ".build", "DerivedData", "dist", "build", ".next", "Pods"]
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var matches: [RemoteFiles.FileSearchHit] = []
        var scanned = 0
        for case let url as URL in enumerator {
            scanned += 1
            if scanned > 3500 { break }
            let name = url.lastPathComponent
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isDir && skipDirs.contains(name) {
                enumerator.skipDescendants()
                continue
            }
            let rel = url.path.hasPrefix(rootURL.path + "/") ? String(url.path.dropFirst(rootURL.path.count + 1)) : name
            if q.isEmpty || rel.lowercased().contains(q) {
                matches.append(RemoteFiles.FileSearchHit(
                    name: name,
                    path: url.path,
                    relativePath: rel,
                    kind: isDir ? .folder : .file,
                    size: nil
                ))
                if matches.count >= limit { break }
            }
        }
        return matches
    }

    private func moveMenuHighlight(_ delta: Int) {
        let count = commandMenuItems.count
        guard count > 0 else { return }
        highlightedMenuIndex = (highlightedMenuIndex + delta + count) % count
        menuKeyboardScrollNonce += 1
    }

    private func selectHighlightedMenuItem() {
        let items = commandMenuItems
        guard !items.isEmpty else { return }
        let idx = max(0, min(items.count - 1, highlightedMenuIndex))
        applyMenuItem(items[idx])
    }

    private func dismissCommandMenu() {
        dismissedTriggerRange = activeTrigger?.utf16Range
        activeTrigger = nil
    }

    private func applyMenuItem(_ item: CommandMenuItem) {
        guard let trigger = activeTrigger else { return }
        switch item {
        case .command(let cmd) where cmd.command == "/model":
            // Exact T3 Code behavior: `/model` opens the model picker directly instead of sending a chat message!
            activeTrigger = nil
            editorController.replace(utf16Range: trigger.utf16Range, with: "")
            showingModelPicker = true
            return
        case .file(let path, _):
            activeTrigger = nil
            editorController.replace(utf16Range: trigger.utf16Range, with: "@\(path) ")
        case .skill(let skill):
            activeTrigger = nil
            editorController.replace(utf16Range: trigger.utf16Range, with: "#\(skill.name) ")
        case .command(let cmd):
            activeTrigger = nil
            editorController.replace(utf16Range: trigger.utf16Range, with: "\(cmd.command) ")
        }
    }

    // MARK: attachment media row (`ComposerAttachmentMediaRow`: 64×64 clickable lightbox thumbnails)

    private var canSend: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !pendingAttachments.isEmpty
            || !sessionCitations.isEmpty
            || !sessionElementNotes.isEmpty
    }

    private var attachmentMediaRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(pendingAttachments) { item in
                    ZStack(alignment: .topTrailing) {
                        Button {
                            openAttachmentPreview(item)
                        } label: {
                            Group {
                                if let thumb = item.thumbnail {
                                    Image(nsImage: thumb)
                                        .resizable()
                                        .aspectRatio(contentMode: .fill)
                                        .frame(width: 64, height: 64)
                                        .clipped()
                                } else {
                                    VStack(spacing: 4) {
                                        Image(systemName: "doc.fill")
                                            .font(.system(size: 18))
                                            .foregroundStyle(.secondary)
                                        Text(item.filename)
                                            .font(.system(size: 9))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    .padding(6)
                                    .frame(width: 64, height: 64)
                                    .background(Color.primary.opacity(0.05))
                                }
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(WorkbenchTheme.composerBorder(for: colorScheme), lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                        .t3Tooltip(verbatim: item.thumbnail != nil ? String(appLocalized: "Click to enlarge image") : item.filename)

                        Button {
                            pendingAttachments.removeAll { $0.id == item.id }
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 17, height: 17)
                                .background(Color.black.opacity(0.72), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .t3Tooltip("Remove attachment")
                        .padding(4)
                    }
                }
            }
        }
    }

    private func openAttachmentPreview(_ clicked: PendingAttachment) {
        let imageItems: [ExpandedImagePreviewItem] = pendingAttachments.compactMap { att in
            guard let img = att.thumbnail else { return nil }
            return ExpandedImagePreviewItem(id: att.id.uuidString, name: att.filename, image: img)
        }
        guard !imageItems.isEmpty else { return }
        let idx = imageItems.firstIndex(where: { $0.id == clicked.id.uuidString }) ?? 0
        expandedLightbox = (imageItems, idx)
    }

    private func keyButton(_ title: String, _ bytes: String, help: LocalizedStringKey) -> some View {
        Button(title) { try? conversation.sendKey(bytes) }
            .font(.system(.caption, design: .monospaced))
            .t3Tooltip(help)
    }

    // MARK: Synced CLI models & skills discovery (shared WorkbenchModel caches for instant session switching)

    private func refreshCLIModelsAndSkills(force: Bool = false) {
        let agent = activeAgent
        let root = workspaceRoot
        Task {
            async let catalogTask = model.localModelCatalog(for: agent, force: force)
            async let skillsTask = model.skills(for: root, force: force)
            let (catalog, skills) = await (catalogTask, skillsTask)
            fallbackCatalog = catalog
            availableSkills = skills
        }
        Task {
            await conversation.refreshModelCatalog(force: force)
        }
    }

    private func refreshSkills(force: Bool = false) {
        let root = workspaceRoot
        Task {
            availableSkills = await model.skills(for: root, force: force)
        }
    }

    // MARK: 1:1 T3 Code Silent Immediate Model & Effort Switching (NEVER sends a chat prompt!)

    private func applyModelSwitch(_ option: DisplayModelOption) {
        switchingModel = true
        sendError = nil
        let isCrossProvider = option.engine.caseInsensitiveCompare(activeAgent.id) != .orderedSame
        let targetEffort: String? = option.efforts.isEmpty
            ? ""
            : (option.efforts.contains(where: { $0.caseInsensitiveCompare(effectiveEffort) == .orderedSame })
                ? effectiveEffort
                : (option.defaultEffort.isEmpty ? option.efforts.first : option.defaultEffort))
        Task {
            defer { switchingModel = false }
            do {
                if isCrossProvider {
                    try await conversation.switchProvider(option.engine, model: option.id, effort: targetEffort)
                    let providerLabel = AgentKind.resolve(option.engine)?.displayName ?? option.engine.capitalized
                    flashNotice(String(appLocalized: "\(providerLabel) · \(option.displayName)"))
                } else {
                    try await conversation.switchModel(option.id, effort: targetEffort)
                    flashNotice(String(appLocalized: "Model → \(option.displayName)"))
                }
            } catch {
                sendError = error.localizedDescription
            }
        }
    }

    private func applyEffortSwitch(_ effort: String) {
        switchingModel = true
        sendError = nil
        Task {
            defer { switchingModel = false }
            do {
                try await conversation.switchModel(nil, effort: effort)
                flashNotice(String(appLocalized: "Effort → \(RemoteAI.effortDisplayLabel(effort, for: activeAgent.id))"))
            } catch {
                sendError = error.localizedDescription
            }
        }
    }

    private func applyCustomModel(_ slug: String, targetEngine: String? = nil) {
        let trimmed = slug.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        switchingModel = true
        sendError = nil
        let target = targetEngine ?? activeAgent.id
        let isCrossProvider = target.caseInsensitiveCompare(activeAgent.id) != .orderedSame
        Task {
            defer { switchingModel = false }
            do {
                if isCrossProvider {
                    try await conversation.switchProvider(target, model: trimmed)
                    let providerLabel = AgentKind.resolve(target)?.displayName ?? target.capitalized
                    flashNotice(String(appLocalized: "\(providerLabel) · \(CLIModelDiscovery.prettyModelName(trimmed))"))
                } else {
                    try await conversation.switchModel(trimmed)
                    flashNotice(String(appLocalized: "Model → \(CLIModelDiscovery.prettyModelName(trimmed))"))
                }
            } catch {
                sendError = error.localizedDescription
            }
        }
    }

    // MARK: Attachments & Send Pipeline

    private func pickFilesAndImages() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.image, .png, .jpeg, .gif, .webP, .heic, .pdf, .plainText, .data]
        panel.message = String(appLocalized: "Choose images or files to attach")
        guard panel.runModal() == .OK else { return }
        for url in panel.urls { appendFileURL(url) }
    }

    @discardableResult
    private func pasteClipboardImage(silentIfEmpty: Bool = false) -> Bool {
        let pb = NSPasteboard.general
        if let png = pb.data(forType: .png) {
            appendImageData(png, filename: "clipboard-\(Int(Date().timeIntervalSince1970)).png", mimeType: "image/png")
            return true
        }
        if let tiff = pb.data(forType: .tiff),
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            appendImageData(png, filename: "clipboard-\(Int(Date().timeIntervalSince1970)).png", mimeType: "image/png")
            return true
        }
        if let urls = pb.readObjects(forClasses: [NSURL.self]) as? [URL], !urls.isEmpty {
            for u in urls { appendFileURL(u) }
            return true
        }
        if !silentIfEmpty {
            flashNotice(String(appLocalized: "No image found in clipboard"))
        }
        return false
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        var accepted = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                accepted = true
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    guard let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) else { return }
                    Task { @MainActor in appendFileURL(url) }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                accepted = true
                provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                    guard let data else { return }
                    Task { @MainActor in
                        appendImageData(data, filename: "dropped-\(Int(Date().timeIntervalSince1970)).png", mimeType: "image/png")
                    }
                }
            }
        }
        return accepted
    }

    /// Text other panels put into this conversation's message (a review action, a file reference).
    private func takeInsertedContent() {
        guard let text = model.composerInsert[selection] else { return }
        model.composerInsert[selection] = nil
        guard !text.isEmpty else { return }
        draft = draft.isEmpty ? text : draft + "\n\n" + text
        editorController.focus()
    }

    private func appendFileURL(_ url: URL) {
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return }
        guard data.count <= TerminalSession.maxAttachmentBytes else {
            sendError = String(appLocalized: "Attachment exceeds the 10 MB limit.")
            return
        }
        let type = UTType(filenameExtension: url.pathExtension)
        let mime = type?.preferredMIMEType ?? "application/octet-stream"
        let thumb = NSImage(data: data)
        pendingAttachments.append(PendingAttachment(filename: url.lastPathComponent, mimeType: mime, data: data, thumbnail: thumb))
        sendError = nil
    }

    private func appendImageData(_ data: Data, filename: String, mimeType: String) {
        guard !data.isEmpty else { return }
        guard data.count <= TerminalSession.maxAttachmentBytes else {
            sendError = String(appLocalized: "Attachment exceeds the 10 MB limit.")
            return
        }
        pendingAttachments.append(PendingAttachment(filename: filename, mimeType: mimeType, data: data, thumbnail: NSImage(data: data)))
        sendError = nil
    }

    /// Expands `#skill-name` mentions with their `SKILL.md` instructions path so every CLI engine
    /// (Claude, Codex, Antigravity, OpenCode) actually executes the referenced skill cleanly.
    private func prepareOutgoingPrompt(rawBody: String, citations: [ChatCitation], elements: [ElementNote]) -> String {
        var body = rawBody.trimmingCharacters(in: .whitespacesAndNewlines)
        let mentions = ComposerInlineMention.extract(from: body)
        var skillNotes: [String] = []
        var seenSkills = Set<String>()
        for m in mentions where m.kind == .skill {
            let key = m.value.lowercased()
            guard seenSkills.insert(key).inserted else { continue }
            if let skill = findSkill(named: m.value) {
                skillNotes.append("Use skill \"\(skill.name)\" (read and follow instructions in \(skill.path)).")
            }
        }
        if !skillNotes.isEmpty {
            body += "\n\n" + skillNotes.joined(separator: "\n")
        }
        return ChatCitation.composePrompt(citations: citations, body: ElementNote.composePrompt(notes: elements, body: body))
    }

    private func sendTextAndAttachments(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let filesToSend = pendingAttachments
        let citationsToSend = sessionCitations
        let elementsToSend = sessionElementNotes
        guard !trimmed.isEmpty || !filesToSend.isEmpty || !citationsToSend.isEmpty || !elementsToSend.isEmpty else { return }

        if !model.auth.isSignedIn {
            model.requireSignIn(reason: String(appLocalized: "Sign in to send instructions to AI agents.")) {}
            return
        }

        // Bare `/model` opens model picker rather than sending an empty chat message.
        if trimmed.lowercased() == "/model" && filesToSend.isEmpty && citationsToSend.isEmpty && elementsToSend.isEmpty {
            if text == draft { draft = "" }
            activeTrigger = nil
            showingModelPicker = true
            return
        }

        activeTrigger = nil
        stoppingPending = false
        sendError = nil

        let outgoing = prepareOutgoingPrompt(rawBody: trimmed, citations: citationsToSend, elements: elementsToSend)
        // The elements are cut from what the conversation shows (`UserBubble`), the same way as when the host repeats the message.
        let shown = ElementNote.composePrompt(notes: elementsToSend, body: trimmed)
        scrollToBottomNonce += 1
        let wireAttachments = filesToSend.map {
            RemoteAI.Attachment(filename: $0.filename, mimeType: $0.mimeType, data: $0.data)
        } + elementsToSend.enumerated().compactMap { index, item in
            item.image.map { RemoteAI.Attachment(filename: "element-\(index + 1).png", mimeType: "image/png", data: $0) }
        }

        if text == draft { draft = "" }
        pendingAttachments = []
        model.citations[selection] = nil
        model.elementNotes[selection] = nil

        let isMetaLocal = trimmed.lowercased() == "/status"
            || trimmed.lowercased() == "/doctor"
            || trimmed.lowercased() == "/clear"
            || trimmed.lowercased() == "/plan"
            || trimmed.lowercased().hasPrefix("/model ")
        if !isMetaLocal {
            isTaskProgressDismissed = false
            turnStartFallback = Date()
            optimisticWorking = true
        }
        if !wireAttachments.isEmpty {
            uploadingAttachments = true
        }

        Task {
            defer { uploadingAttachments = false }
            do {
                try await conversation.sendPrompt(outgoing, displayText: shown, attachments: wireAttachments)
                if isMetaLocal {
                    optimisticWorking = false
                }
            } catch {
                optimisticWorking = false
                sendError = error.localizedDescription
                // Restore draft/attachments/citations on send failure so user never loses work.
                if !trimmed.isEmpty && draft.isEmpty { draft = trimmed }
                if !filesToSend.isEmpty { pendingAttachments = filesToSend }
                if !citationsToSend.isEmpty { model.citations[selection] = citationsToSend }
                if !elementsToSend.isEmpty { model.elementNotes[selection] = elementsToSend }
            }
        }
    }

    private func flashNotice(_ message: String) {
        composerNotice = message
        Task {
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            if composerNotice == message { composerNotice = nil }
        }
    }

    private func loadEarlierMaintainingScroll(proxy: ScrollViewProxy) {
        let anchorID = conversation.timelineEntries.first?.id
        suppressBottomAutoScroll = true
        Task { @MainActor in
            await conversation.loadEarlierHistory()
            if let anchorID {
                var tx = Transaction()
                tx.disablesAnimations = true
                withTransaction(tx) {
                    proxy.scrollTo(anchorID, anchor: .top)
                }
            }
            try? await Task.sleep(nanoseconds: 120_000_000)
            suppressBottomAutoScroll = false
        }
    }

    // MARK: 1:1 T3 Code "Edit from here?" Rewind & Checkpoint Flow

    /// T3 `useTimelineRewind.onRevertToTurnCount(turnCount, messageId)` without `restoreFiles`: validate, then open
    /// the "Edit from here?" confirmation. Refusals surface as the thread error (T3 `setThreadError`).
    private func beginEditFromHere(entryID: String, text: String) {
        guard !conversation.isReverting else { return }
        guard let reverseIdx = conversation.reverseUserIndex(forEntryID: entryID) else { return }
        guard conversation.supportsConversationRewind else {
            sendError = String(appLocalized: "This provider does not support reverting conversation history. Start a new thread instead.")
            return
        }
        guard conversation.isConnected else {
            let name = conversation.computerName.isEmpty ? String(appLocalized: "this computer") : conversation.computerName
            sendError = String(appLocalized: "Reconnect \(name) before reverting checkpoints.")
            return
        }
        guard !isRunningOrPending else {
            sendError = String(appLocalized: "Interrupt the current turn before reverting checkpoints.")
            return
        }
        let initial = PendingRewindRequest(
            entryID: entryID,
            reverseUserIndex: reverseIdx,
            messageText: text,
            checkingCapability: true,
            canRevertFiles: false
        )
        resolvedRewindTarget = nil
        pendingRewind = initial
        let reqID = initial.id
        // Non-destructive capability check against host transcript + Git checkpoints (never touches running PTY!).
        Task {
            let cap = await conversation.inspectRewindCapability(reverseIndex: reverseIdx, timelineText: text)
            guard var current = pendingRewind, current.id == reqID else { return }
            resolvedRewindTarget = (reqID, cap.targetMessageId, cap.resolvedReverseIndex)
            current.checkingCapability = false
            current.canRevertFiles = cap.canRevertConversation && cap.canRevertFiles
            pendingRewind = current
        }
    }

    /// T3 `RevertConfirmHost.confirm(restoreFiles)` + `onRevertToTurnCount(..., restoreFiles)`: close the dialog first,
    /// rewind (dropping this message and everything after it), then put the prompt back into the composer with the
    /// caret at the end. Failures become the thread error.
    private func confirmEditFromHere(_ request: PendingRewindRequest, restoreFiles: Bool) {
        if restoreFiles && !request.canRevertFiles { return }
        let matchedTarget = resolvedRewindTarget?.requestID == request.id ? resolvedRewindTarget : nil
        pendingRewind = nil
        resolvedRewindTarget = nil
        activeTextSelection = nil
        activeCitationHighlight = nil
        guard !conversation.isReverting else { return }
        guard !isRunningOrPending else {
            sendError = String(appLocalized: "Interrupt the current turn before reverting checkpoints.")
            return
        }
        sendError = nil
        let terminalID = conversation.terminalID
        Task {
            do {
                let recalled = try await conversation.revertToUserMessage(
                    entryID: request.entryID,
                    reverseIndex: matchedTarget?.reverseIndex ?? request.reverseUserIndex,
                    targetMessageId: matchedTarget?.messageId,
                    fallbackText: request.messageText,
                    restoreFiles: restoreFiles
                )
                guard conversation.terminalID == terminalID else { return }
                let survivingIDs = Set(conversation.timelineEntries.map(\.id))
                model.citations[selection]?.removeAll { !survivingIDs.contains($0.entryID) }
                draft = ConversationRewind.composerPrompt(currentDraft: draft, recalled: recalled)
                DispatchQueue.main.async {
                    editorController.focusAtEnd()
                }
            } catch {
                let message = error.localizedDescription
                sendError = message.isEmpty ? String(appLocalized: "Failed to revert thread state.") : message
            }
        }
    }

    // MARK: Formatting helpers

    private static func displayLabel(for opt: RemoteAI.ModelOption) -> String {
        let raw = opt.label.trimmingCharacters(in: .whitespacesAndNewlines)
        if !raw.isEmpty && raw != opt.id {
            return raw
        }
        return CLIModelDiscovery.prettyModelName(opt.id)
    }

    private static func defaultEfforts(for agent: AgentKind, modelID: String) -> [String] {
        switch agent.id {
        case "claude":
            return ["low", "medium", "high", "xhigh", "max"]
        case "codex":
            return ["low", "medium", "high", "xhigh", "max"]
        case "antigravity":
            let lower = modelID.lowercased()
            if lower.contains("orchestrator") || lower.hasSuffix("-low") || lower.hasSuffix("-medium") || lower.hasSuffix("-high") || lower.hasSuffix("-xhigh") {
                return []
            }
            return ["low", "medium", "high", "xhigh"]
        default:
            return ["low", "medium", "high"]
        }
    }

    private static func effortLabel(_ raw: String) -> String {
        switch raw.lowercased() {
        case "none": "Off"
        case "minimal": "Min"
        case "low": "Low"
        case "medium": "Medium"
        case "high": "High"
        case "xhigh": "XHigh"
        case "max": "Max"
        case "ultra", "ultracode": "Ultra"
        default: raw.capitalized
        }
    }
}

/// 1:1 T3 Code 3-pane docked Model & Thinking Level Picker (`ProviderModelPicker.tsx`,
/// `ModelPickerSidebar.tsx`, `ModelPickerContent.tsx`, `ModelListRow.tsx`, `ComposerModelEffort.tsx`):
/// - Pane 1 (`44 pt` left rail): `★` Favorites category tab at top + divider + provider logo tabs with animated
///   right-edge blue indicator pill (`3×20 pt`) and dimmed unavailable provider hover tooltips (hides while searching).
/// - Pane 2 (`316 pt` middle): Search input with blue focus underline + scrollable model rows with inline checkmark,
///   star favorite toggle, and `⌘1`–`⌘9` keyboard shortcut badges. Favorited models float to the top automatically.
/// - Pane 3 (`192 pt` right): Independent Thinking Level / Reasoning selector with short model badge (`4 Neon`, `Opus 5.5`).
private struct SyncedModelPickerPopover: View {
    enum RailTab: Hashable {
        case favorites
        case provider(String)
    }

    struct VisibleRow: Identifiable {
        let section: ConversationView.ProviderSection
        let option: ConversationView.DisplayModelOption
        let isFavorite: Bool
        var id: String { option.compositeID }
    }

    let activeEngine: String
    let providerSections: [ConversationView.ProviderSection]
    let favoriteModels: [RemoteAI.FavoriteModel]
    let selectedModelID: String?
    let selectedModelName: String
    let defaultEffortForSelectedModel: String
    let sourceSummary: String
    let supportedEfforts: [String]
    let selectedEffort: String
    let isTurnRunning: Bool
    @Binding var showQuickKeys: Bool
    let onRefresh: () -> Void
    let onToggleFavorite: (String, String) -> Void
    let onSelect: (ConversationView.DisplayModelOption) -> Void
    let onSelectEffort: (String) -> Void
    let onCustomModel: (String, String) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var query = ""
    @State private var selectedTab: RailTab = .favorites
    @State private var didInitTab = false
    @State private var hoveredRowID: String? = nil
    @State private var hoveredEffort: String? = nil
    @FocusState private var searchFocused: Bool

    private var t3PrimaryBlue: Color {
        colorScheme == .dark
            ? Color(red: 0.275, green: 0.451, blue: 1.0)     // #4673FF
            : Color(red: 0.153, green: 0.341, blue: 0.910)   // #2757E8
    }

    private var t3Divider: Color {
        Color.primary.opacity(colorScheme == .dark ? 0.09 : 0.08)
    }

    private var t3HoverFill: Color {
        Color.primary.opacity(colorScheme == .dark ? 0.09 : 0.065)
    }

    private var t3AmberStar: Color {
        Color(red: 0.961, green: 0.620, blue: 0.043)         // #F59E0B
    }

    private var favoriteKeySet: Set<String> {
        Set(favoriteModels.map(\.compositeKey))
    }

    private func isFav(engine: String, model: String) -> Bool {
        favoriteKeySet.contains(RemoteAI.FavoriteModel(engine: engine, model: model).compositeKey)
    }

    private var isSearching: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var favoriteRows: [VisibleRow] {
        var rows: [VisibleRow] = []
        for section in providerSections {
            for opt in section.models where isFav(engine: section.engine, model: opt.id) {
                rows.append(VisibleRow(section: section, option: opt, isFavorite: true))
            }
        }
        return rows
    }

    private var activeProviderSection: ConversationView.ProviderSection? {
        guard case .provider(let eng) = selectedTab else { return nil }
        return providerSections.first { $0.engine.caseInsensitiveCompare(eng) == .orderedSame }
    }

    private var visibleRows: [VisibleRow] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !q.isEmpty {
            var matched: [VisibleRow] = []
            for section in providerSections {
                let providerHit = section.label.localizedCaseInsensitiveContains(q)
                    || section.short.localizedCaseInsensitiveContains(q)
                    || section.engine.localizedCaseInsensitiveContains(q)
                for opt in section.models {
                    let hit = providerHit
                        || opt.displayName.localizedCaseInsensitiveContains(q)
                        || opt.id.localizedCaseInsensitiveContains(q)
                        || opt.description.localizedCaseInsensitiveContains(q)
                    if hit {
                        matched.append(VisibleRow(
                            section: section,
                            option: opt,
                            isFavorite: isFav(engine: section.engine, model: opt.id)
                        ))
                    }
                }
            }
            // Exact/prefix hits + favorited models first (matching T3 `rankModelPickerSearch`)
            return matched.enumerated().sorted { lhs, rhs in
                let lAvail = lhs.element.section.available
                let rAvail = rhs.element.section.available
                if lAvail != rAvail { return lAvail }
                let lExact = lhs.element.option.displayName.caseInsensitiveCompare(q) == .orderedSame
                    || lhs.element.option.id.caseInsensitiveCompare(q) == .orderedSame
                let rExact = rhs.element.option.displayName.caseInsensitiveCompare(q) == .orderedSame
                    || rhs.element.option.id.caseInsensitiveCompare(q) == .orderedSame
                if lExact != rExact { return lExact }
                if lhs.element.isFavorite != rhs.element.isFavorite { return lhs.element.isFavorite }
                return lhs.offset < rhs.offset
            }.map(\.element)
        }

        switch selectedTab {
        case .favorites:
            return favoriteRows
        case .provider(let eng):
            guard let section = providerSections.first(where: { $0.engine.caseInsensitiveCompare(eng) == .orderedSame }) else {
                return []
            }
            let raw = section.models.map { opt in
                VisibleRow(section: section, option: opt, isFavorite: isFav(engine: section.engine, model: opt.id))
            }
            // Favorited models automatically sort to the top of the provider list!
            return RemoteAI.prioritizeModelsWithFavorites(raw, isFavorite: \.isFavorite)
        }
    }

    private func isRowDisabled(_ row: VisibleRow) -> Bool {
        if !row.section.available { return true }
        let isOther = row.section.engine.caseInsensitiveCompare(activeEngine) != .orderedSame
        return isTurnRunning && isOther
    }

    private var enabledVisibleRows: [VisibleRow] {
        visibleRows.filter { !isRowDisabled($0) }
    }

    private func jumpIndex(for row: VisibleRow) -> Int? {
        guard !isRowDisabled(row) else { return nil }
        guard let idx = enabledVisibleRows.firstIndex(where: { $0.id == row.id }), idx < 9 else { return nil }
        return idx + 1
    }

    private var customTargetEngine: String {
        if case .provider(let eng) = selectedTab { return eng }
        return activeEngine
    }

    private var canSubmitCustomModel: Bool {
        if let sec = providerSections.first(where: { $0.engine.caseInsensitiveCompare(customTargetEngine) == .orderedSame }),
           !sec.available {
            return false
        }
        let isOther = customTargetEngine.caseInsensitiveCompare(activeEngine) != .orderedSame
        return !(isTurnRunning && isOther)
    }

    var body: some View {
        VStack(spacing: 0) {
            // Top 3-pane docked body (fixed height 346 pt so switching models/tabs never jumps)
            HStack(spacing: 0) {
                if !isSearching {
                    leftProviderRail
                        .frame(width: 44)
                    Rectangle()
                        .fill(t3Divider)
                        .frame(width: 1)
                }

                middleModelColumn
                    .frame(width: isSearching ? 360 : 315)

                Rectangle()
                    .fill(t3Divider)
                    .frame(width: 1)

                rightEffortColumn
                    .frame(width: 192)
            }
            .frame(height: 346)

            Rectangle()
                .fill(t3Divider)
                .frame(height: 1)

            bottomFooter
        }
        .frame(width: 552)
        .background(
            ZStack {
                Color.clear.background(.ultraThinMaterial)
                WorkbenchTheme.popoverSurface(for: colorScheme).opacity(colorScheme == .dark ? 0.78 : 0.88)
            }
        )
        // Invisible ⌘1..⌘9 shortcuts matching T3 Code `ModelPickerContent`
        .background {
            HStack(spacing: 0) {
                ForEach(Array(enabledVisibleRows.prefix(9).enumerated()), id: \.offset) { idx, row in
                    Button("") { onSelect(row.option) }
                        .keyboardShortcut(KeyEquivalent(Character("\(idx + 1)")), modifiers: .command)
                        .opacity(0)
                        .frame(width: 0, height: 0)
                }
            }
        }
        .onAppear {
            guard !didInitTab else { return }
            didInitTab = true
            let hasPickableFavorite = favoriteRows.contains { $0.section.available }
            if hasPickableFavorite {
                selectedTab = .favorites
            } else if let activeSec = providerSections.first(where: { $0.engine.caseInsensitiveCompare(activeEngine) == .orderedSame }) {
                selectedTab = .provider(activeSec.engine)
            } else if let firstSec = providerSections.first {
                selectedTab = .provider(firstSec.engine)
            }
        }
    }

    // MARK: Pane 1 — Left Vertical Favorites & Provider Rail (`ModelPickerSidebar.tsx`)

    private var leftProviderRail: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 4) {
                railButton(
                    tab: .favorites,
                    available: true,
                    tooltip: String(appLocalized: "Favorite models")
                ) {
                    Image(systemName: "star.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(selectedTab == .favorites ? Color.primary : Color.primary.opacity(0.75))
                }

                Rectangle()
                    .fill(t3Divider)
                    .frame(height: 1)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)

                ForEach(providerSections) { section in
                    let tip: String = section.available
                        ? section.label
                        : String(appLocalized: "\(section.short): Unavailable. \(section.unavailableReason ?? String(appLocalized: "\(section.label) is not authenticated."))")
                    railButton(
                        tab: .provider(section.engine),
                        available: section.available,
                        tooltip: tip
                    ) {
                        AgentIconView(agent: section.agent, size: 19)
                            .opacity(section.available ? 1.0 : 0.42)
                    }
                }
            }
            .padding(4)
        }
        .background(Color.primary.opacity(colorScheme == .dark ? 0.025 : 0.02))
    }

    private func railButton<Content: View>(
        tab: RailTab,
        available: Bool,
        tooltip: String,
        @ViewBuilder icon: () -> Content
    ) -> some View {
        let isSelected = selectedTab == tab
        return Button {
            withAnimation(.easeOut(duration: 0.16)) {
                selectedTab = tab
            }
        } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.clear)
                icon()
            }
            .frame(width: 36, height: 36)
            .overlay(alignment: .trailing) {
                if isSelected {
                    Capsule()
                        .fill(t3PrimaryBlue)
                        .frame(width: 3, height: 20)
                        .offset(x: 2)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .t3Tooltip(verbatim: tooltip, side: .left)
    }

    // MARK: Pane 2 — Search Header & Scrollable Model List (`ModelPickerContent.tsx` + `ModelListRow.tsx`)

    private var middleModelColumn: some View {
        VStack(spacing: 0) {
            // Search header (aligned pixel-for-pixel with right Thinking Level header)
            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary.opacity(0.65))
                    TextField(String(appLocalized: "Search models..."), text: $query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13.5))
                        .focused($searchFocused)
                        .t3IBeamCursor()
                        .onSubmit {
                            if let first = enabledVisibleRows.first {
                                onSelect(first.option)
                            } else if canSubmitCustomModel, !query.trimmingCharacters(in: .whitespaces).isEmpty {
                                onCustomModel(customTargetEngine, query)
                            }
                        }
                    if !query.isEmpty {
                        Button { query = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary.opacity(0.7))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .frame(height: 36)
                Rectangle()
                    .fill(searchFocused ? t3PrimaryBlue : t3Divider)
                    .frame(height: searchFocused ? 1.5 : 1)
            }
            .padding(.horizontal, 12)
            .padding(.top, 4)

            if isTurnRunning && providerSections.count > 1 {
                HStack(spacing: 5) {
                    Image(systemName: "info.circle")
                        .font(.caption2)
                    Text(String(appLocalized: "A reply is being generated. Stop it before switching provider."))
                        .font(.caption2)
                        .lineLimit(1)
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.top, 6)
            }

            if !isSearching, let sec = activeProviderSection, !sec.available {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                        .padding(.top, 1)
                    Text(verbatim: sec.unavailableReason ?? String(appLocalized: "\(sec.label) is currently unavailable."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.09), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .padding(.horizontal, 10)
                .padding(.top, 8)
            }

            ScrollView(.vertical, showsIndicators: true) {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if visibleRows.isEmpty {
                        emptyListState
                    } else {
                        let showFavDivider = !isSearching && selectedTab != .favorites
                            && visibleRows.contains(where: \.isFavorite)
                            && visibleRows.contains(where: { !$0.isFavorite })
                        let firstNonFavIndex = showFavDivider
                            ? visibleRows.firstIndex(where: { !$0.isFavorite })
                            : nil
                        ForEach(Array(visibleRows.enumerated()), id: \.element.id) { idx, row in
                            if let divIdx = firstNonFavIndex, idx == divIdx {
                                Rectangle()
                                    .fill(t3Divider)
                                    .frame(height: 1)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 3)
                            }
                            modelRow(row)
                        }
                    }

                    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
                    let exactExists = visibleRows.contains { $0.option.id.caseInsensitiveCompare(trimmed) == .orderedSame }
                    if !trimmed.isEmpty && !exactExists && canSubmitCustomModel {
                        Rectangle()
                            .fill(t3Divider)
                            .frame(height: 1)
                            .padding(.vertical, 4)
                        Button { onCustomModel(customTargetEngine, trimmed) } label: {
                            Label("Switch to \"\(trimmed)\"", systemImage: "arrow.right.circle")
                                .font(.system(size: 13))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 8)
            }
        }
    }

    private var emptyListState: some View {
        VStack(spacing: 6) {
            Image(systemName: selectedTab == .favorites && !isSearching ? "star" : "magnifyingglass")
                .font(.system(size: 20))
                .foregroundStyle(.tertiary)
            Text(selectedTab == .favorites && !isSearching
                 ? String(appLocalized: "No favorite models yet")
                 : String(appLocalized: "No matching models found"))
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
            if selectedTab == .favorites && !isSearching {
                Text(String(appLocalized: "Click a provider on the left, then star a model on its right to favorite it"))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 52)
    }

    private func modelRow(_ row: VisibleRow) -> some View {
        let isOther = row.section.engine.caseInsensitiveCompare(activeEngine) != .orderedSame
        let isSelected = !isOther && (selectedModelID.map { $0.caseInsensitiveCompare(row.option.id) == .orderedSame } ?? false)
        let disabled = isRowDisabled(row)
        let isHovered = hoveredRowID == row.id
        let shortcutNum = jumpIndex(for: row)
        // T3 Code `ModelListRow.tsx`: on Favorites tab hide stars until hover to keep rows clean;
        // on provider/search tabs show amber star when favorited, reveal hollow star on hover.
        let showStar = (!isSearching && selectedTab == .favorites)
            ? isHovered
            : (row.isFavorite || isHovered)

        return HStack(spacing: 8) {
            Button {
                onSelect(row.option)
            } label: {
                HStack(spacing: 8) {
                    AgentIconView(agent: row.section.agent, size: 16)
                    Text(row.option.displayName)
                        .font(.system(size: 13.5, weight: .regular))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if isSelected {
                        Image(systemName: "checkmark")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.primary.opacity(0.85))
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(disabled)

            Button {
                onToggleFavorite(row.section.engine, row.option.id)
            } label: {
                Image(systemName: row.isFavorite ? "star.fill" : "star")
                    .font(.system(size: 11.5))
                    .foregroundStyle(row.isFavorite ? t3AmberStar : Color.secondary.opacity(0.7))
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(showStar ? 1 : 0)
            .t3Tooltip(verbatim: row.isFavorite ? String(appLocalized: "Unfavorite model") : String(appLocalized: "Favorite model"), side: .top)

            if let num = shortcutNum {
                Text("⌘\(num)")
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .frame(height: 19)
                    .background(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.065))
                    )
            }
        }
        .padding(.horizontal, 8)
        .frame(minHeight: 30)
        .background(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(isHovered && !disabled ? t3HoverFill : Color.clear)
        )
        .opacity(disabled ? 0.42 : 1.0)
        .onHover { hovering in
            if hovering {
                hoveredRowID = row.id
            } else if hoveredRowID == row.id {
                hoveredRowID = nil
            }
        }
    }

    // MARK: Pane 3 — Independent Thinking Level / Reasoning Column (`ComposerModelEffort.tsx`)

    private var rightEffortColumn: some View {
        VStack(spacing: 0) {
            // Header aligned with search input divider
            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    Text(RemoteAI.effortColumnTitle(for: activeEngine))
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(RemoteAI.shortModelName(selectedModelName))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary.opacity(0.75))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .frame(height: 36)
                Rectangle()
                    .fill(t3Divider)
                    .frame(height: 1)
            }
            .padding(.horizontal, 12)
            .padding(.top, 4)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 2) {
                    if supportedEfforts.isEmpty {
                        Text(String(appLocalized: "No effort levels"))
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8)
                            .frame(height: 32, alignment: .leading)
                    } else {
                        ForEach(supportedEfforts, id: \.self) { level in
                            let isSelected = selectedEffort.caseInsensitiveCompare(level) == .orderedSame
                            let isDefault = !defaultEffortForSelectedModel.isEmpty
                                && defaultEffortForSelectedModel.caseInsensitiveCompare(level) == .orderedSame
                            let isHovered = hoveredEffort == level
                            Button {
                                onSelectEffort(level)
                            } label: {
                                HStack(spacing: 6) {
                                    Text(RemoteAI.effortDisplayLabel(level, for: activeEngine))
                                        .font(.system(size: 13.5, weight: .regular))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Spacer(minLength: 4)
                                    if isSelected {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 12, weight: .semibold))
                                            .foregroundStyle(.primary.opacity(0.85))
                                    } else if isDefault {
                                        Text(String(appLocalized: "Default"))
                                            .font(.system(size: 11))
                                            .foregroundStyle(.secondary.opacity(0.7))
                                    }
                                }
                                .padding(.horizontal, 8)
                                .frame(height: 32)
                                .background(
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .fill(isHovered ? t3HoverFill : Color.clear)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .onHover { hovering in
                                if hovering { hoveredEffort = level }
                                else if hoveredEffort == level { hoveredEffort = nil }
                            }
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 8)
            }
        }
    }

    // MARK: Bottom Docked Footer (`ComposerPickerFooter`)

    private var bottomFooter: some View {
        HStack(spacing: 8) {
            Button {
                showQuickKeys.toggle()
            } label: {
                Label(String(appLocalized: "Quick Keys"), systemImage: "keyboard")
                    .font(.system(size: 11.5))
                    .foregroundStyle(showQuickKeys ? Color.primary : Color.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(showQuickKeys ? Color.primary.opacity(0.08) : Color.clear)
                    )
            }
            .buttonStyle(.plain)
            .t3Tooltip(showQuickKeys ? "Hide terminal quick keys" : "Show terminal quick keys")

            Spacer()

            Text(sourceSummary)
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .lineLimit(1)

            Button(action: onRefresh) {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .t3Tooltip("Refresh live CLI models across all local providers")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.primary.opacity(colorScheme == .dark ? 0.03 : 0.025))
    }
}

struct ReviewCommentChips: View {
    let comments: [ReviewComment]
    let onRemove: (UUID) -> Void
    let onSend: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "text.bubble").foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(comments) { c in
                        HStack(spacing: 4) {
                            Text(c.location).font(.caption.monospaced()).lineLimit(1)
                            Button { onRemove(c.id) } label: { Image(systemName: "xmark") }
                                .buttonStyle(.plain).font(.caption2)
                                .t3Tooltip("Remove review comment")
                        }
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(Color.primary.opacity(0.09), in: Capsule())
                    }
                }
            }
            Button("Send \(comments.count) Review Comments", action: onSend)
                .controlSize(.small)
                .t3Tooltip("Send all attached review comments to the agent")
        }
    }
}

struct WorkingRow: View {
    let message: String?
    let since: Double?

    var body: some View {
        HStack(spacing: 8) {
            TaoGeometricLoader(size: .small)
            Text(message ?? String(appLocalized: "Working…")).foregroundStyle(.secondary).lineLimit(1)
            if let since, since > 0 {
                Text(Date(timeIntervalSince1970: since > 1e11 ? since / 1000 : since), style: .timer)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
        }
        .font(.callout)
    }
}

private struct BottomSentinelVisibilityModifier: ViewModifier {
    let onVisible: () -> Void

    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.onScrollVisibilityChange(threshold: 0.05) { visible in
                if visible { onVisible() }
            }
        } else {
            content.onAppear { onVisible() }
        }
    }
}
