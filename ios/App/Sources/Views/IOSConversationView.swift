import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import VibeConversation
import VibeTransport

// MARK: - Main-thread Markdown Block Cache (smooth 120Hz scrolling on iOS)

@MainActor
final class IOSMarkdownCache {
    static let shared = IOSMarkdownCache()

    enum Block: Equatable {
        case text(String)
        case code(language: String?, code: String)
    }

    private final class BlocksBox {
        let blocks: [Block]
        init(_ blocks: [Block]) { self.blocks = blocks }
    }

    private let cache = NSCache<NSString, BlocksBox>()

    private init() {
        cache.countLimit = 400
    }

    func blocks(for text: String) -> [Block] {
        let key = text as NSString
        if let hit = cache.object(forKey: key) { return hit.blocks }
        var blocks: [Block] = []
        var buffer: [String] = []
        var inCode = false
        var language: String?
        for line in text.components(separatedBy: "\n") {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                if inCode {
                    blocks.append(.code(language: language, code: buffer.joined(separator: "\n")))
                    buffer = []
                    inCode = false
                } else {
                    let pending = buffer.joined(separator: "\n").trimmingCharacters(in: .newlines)
                    if !pending.isEmpty { blocks.append(.text(pending)) }
                    buffer = []
                    let lang = line.trimmingCharacters(in: .whitespaces).dropFirst(3).trimmingCharacters(in: .whitespaces)
                    language = lang.isEmpty ? nil : lang
                    inCode = true
                }
            } else {
                buffer.append(line)
            }
        }
        let rest = buffer.joined(separator: "\n")
        if inCode {
            blocks.append(.code(language: language, code: rest))
        } else if !rest.trimmingCharacters(in: .newlines).isEmpty {
            blocks.append(.text(rest.trimmingCharacters(in: .newlines)))
        }
        cache.setObject(BlocksBox(blocks), forKey: key)
        return blocks
    }
}

// MARK: - 1:1 Desktop Workbench Parity iOS Conversation GUI View

/// Full T3-Code / Mac Workbench parity Conversation GUI inside an iOS Canvas window:
/// - Smooth memoized timeline (User bubbles, Markdown + copyable code cards, collapsible Thought & Work Log,
///   Terminal output blocks, working timer, Scroll-to-end pill).
/// - Multi-citation & annotation workflow (Cite any message/code block -> edit quote & note -> clickable chips
///   above composer -> tap chip to jump & pulse-highlight source -> pencil to edit note -> serialized on send).
/// - Floating rounded-2xl composer with `@` workspace file search, `#` remote skill picker & quick preview
///   (with "View instructions" opening `SKILL.md`), `/` CLI slash commands, tap-outside drawer dismissal,
///   Photo/File/Clipboard image attachment with fullscreen pinch-zoom lightbox, live synced Model & Effort picker
///   (silent `ai:options` switching), instant Stop button, approval banner, and 1-tap switch to CLI terminal.
struct IOSConversationView: View {
    struct PendingAttachment: Identifiable {
        let id = UUID()
        let filename: String
        let mimeType: String
        let data: Data
        let thumbnail: UIImage?
    }

    enum CommandMenuItem: Identifiable, Equatable {
        case file(path: String, isDir: Bool)
        case skill(IOSRemoteSkill)
        case command(IOSSlashCommand)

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
        let kind: AgentKind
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

    struct CitationEditorDraft: Identifiable {
        let id = UUID()
        let editingCitationID: UUID?
        let entryID: String
        let quotedText: String
        let initialComment: String
    }

    struct FilePreviewTarget: Identifiable {
        let id = UUID()
        let entry: RemoteFiles.Entry
    }

    struct SkillPreviewTarget: Identifiable {
        let id = UUID()
        let name: String
        let skill: IOSRemoteSkill?
    }

    let session: HostSession
    @Bindable var conversation: ConversationModel
    let pane: TerminalPane
    var compact: Bool = false
    /// Off screen (inactive tab, minimised, behind a maximised block, or Canvas not visible): stop live polling so
    /// warm hidden windows never compete with the visible ones (or the remote desktop stream) for the connection.
    var hidden: Bool = false
    let onSwitchToCLI: () -> Void

    @State private var sendError: String?
    @State private var composerNotice: String?
    @State private var showQuickKeys = false
    @State private var showingModelPicker = false
    @State private var switchingModel = false
    @State private var activeMenuSheet: VibeMenuSpec? = nil
    @State private var keyboardVisible = false
    @State private var refreshSpinAngle: Double = 0

    // Attachments & lightbox
    @State private var pendingAttachments: [PendingAttachment] = []
    @State private var uploadingAttachments = false
    @State private var showingPhotoPicker = false
    @State private var showingFileImporter = false
    @State private var pickedPhotos: [PhotosPickerItem] = []
    @State private var expandedLightboxIndex: Int? = nil

    // Immediate Stop phase
    @State private var optimisticWorking = false
    @State private var stoppingPending = false

    // @ / # / / Command Drawer state
    @State private var activeTrigger: ComposerTriggerDetector.Match? = nil
    @State private var dismissedTriggerRange: NSRange? = nil
    @State private var fileSuggestions: [RemoteFiles.FileSearchHit] = []
    @State private var fileSearchLoading = false
    @State private var fileSearchTask: Task<Void, Never>? = nil
    @State private var availableSkills: [IOSRemoteSkill] = []

    // Timeline scroll, citations & interactive previews
    @State private var isBottomVisible = true
    @State private var scrollToBottomNonce = 0
    @State private var scrollProbe = IOSTimelineScrollProbe()
    @State private var followsLatest = true
    @State private var pendingScrollTarget: (entryID: String, nonce: UUID)? = nil
    @State private var activeCitationHighlight: IOSCitationHighlight? = nil
    @State private var citationEditorDraft: CitationEditorDraft? = nil
    @State private var previewingFile: FilePreviewTarget? = nil
    @State private var previewingSkill: SkillPreviewTarget? = nil

    // Keyboard avoidance: the composer is lifted by exactly the part of this window the keyboard covers.
    @State private var keyboardLift: CGFloat = 0
    @State private var keyboardEndFrame: CGRect = .zero
    @State private var frameProbe = IOSViewFrameProbe()
    @State private var composerProbe = IOSViewFrameProbe()

    @FocusState private var composerFocused: Bool

    private var theme: AppTheme { TerminalSettings.shared.appTheme }
    private var guiFontSize: CGFloat { CGFloat(TerminalSettings.shared.fontSize) }
    private var isKeyboardActive: Bool { composerFocused || keyboardVisible }
    private var status: TerminalSession.AgentStatus? { conversation.status }
    private var isWorking: Bool { conversation.isTurnRunning || status?.state == .working }
    private var isBlocked: Bool { conversation.activePermission != nil || status?.state == .blocked }
    private var isRunningOrPending: Bool {
        isWorking || optimisticWorking || !conversation.pendingPrompts.isEmpty
    }

    private var activeAgent: AgentKind { conversation.agentKind }

    private var workspaceRoot: String? {
        conversation.summary?.cwd ?? conversation.summary?.workspacePath
    }

    private var inlineMentions: [IOSInlineMention] {
        IOSInlineMention.extract(from: conversation.draft)
    }

    private var activeEngineID: String {
        conversation.engineId ?? activeAgent.engineId ?? "claude"
    }

    private var availableModels: [DisplayModelOption] {
        let eng = activeEngineID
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
        return Self.fallbackModels(for: activeAgent)
    }

    /// All locally installed & configured AI providers on the connected Mac for seamless cross-provider switching.
    private var providerSections: [ProviderSection] {
        var sections: [ProviderSection] = []
        var seenEngines = Set<String>()

        for prov in conversation.availableProviders {
            let eng = prov.engine.lowercased()
            guard !eng.isEmpty, seenEngines.insert(eng).inserted else { continue }
            let kind = AgentKind.from(agent: eng, title: nil)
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
            } else if eng == activeEngineID {
                models = availableModels
            } else {
                models = Self.fallbackModels(for: kind)
            }
            guard !models.isEmpty || !prov.available else { continue }
            sections.append(ProviderSection(
                engine: eng,
                kind: kind,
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

        if !seenEngines.contains(activeEngineID), !availableModels.isEmpty {
            sections.insert(ProviderSection(
                engine: activeEngineID,
                kind: activeAgent,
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
        let activeEng = activeEngineID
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
                kind: sec.kind,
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
                engine: activeEngineID,
                model: conversation.activeModel,
                effort: conversation.activeEffort
            ).model
        }
        return availableModels.first?.id
    }

    private var currentModel: DisplayModelOption? {
        if let id = currentModelID {
            if let exact = availableModels.first(where: { $0.id.caseInsensitiveCompare(id) == .orderedSame }) {
                return exact
            }
            return DisplayModelOption(
                engine: activeEngineID,
                id: id,
                displayName: ConversationModel.prettyModelName(id),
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
            engine: activeEngineID,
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

    private var isCommandMenuOpen: Bool { activeTrigger != nil }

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
            let cmds = IOSSlashCommand.catalog(for: activeAgent)
            let filtered = q.isEmpty
                ? cmds
                : cmds.filter {
                    $0.command.localizedCaseInsensitiveContains(q) || $0.description.localizedCaseInsensitiveContains(q)
                }
            return filtered.prefix(20).map { .command($0) }
        }
    }

    private var hasComposerContextRow: Bool {
        !conversation.citations.isEmpty || !inlineMentions.isEmpty
    }

    private var canSend: Bool {
        !conversation.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !pendingAttachments.isEmpty
            || !conversation.citations.isEmpty
    }

    private var showScrollToEndButton: Bool {
        !isBottomVisible && conversation.hasConversation
    }


    @ViewBuilder
    private var conversationDisplayStage: some View {
        VStack(spacing: 0) {
            if !compact, let folder = workspaceRoot, !folder.isEmpty {
                cwdSubHeader(folder)
            }

            ZStack(alignment: .bottom) {
                GeometryReader { viewport in
                    timelineView(width: viewport.size.width)
                        .frame(width: viewport.size.width)
                }

                // Tap anywhere outside the @/#// command drawer to dismiss it immediately
                if isCommandMenuOpen {
                    Color.black.opacity(0.001)
                        .contentShape(Rectangle())
                        .onTapGesture { dismissCommandMenu() }
                        .zIndex(4)
                }

                if showScrollToEndButton && !isCommandMenuOpen {
                    Button {
                        scrollToBottomNonce += 1
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "chevron.down")
                                .font(.system(size: 11, weight: .semibold))
                            Text("Scroll to end")
                                .font(.system(size: 12, weight: .medium))
                            if isRunningOrPending {
                                Text("· \(String(appLocalized: "Working"))")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(theme.swiftUIMuted)
                            }
                        }
                        .foregroundStyle(theme.swiftUIForeground)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(theme.swiftUISurfaceElevated.opacity(0.95), in: Capsule())
                        .overlay(Capsule().strokeBorder(theme.swiftUIBorder, lineWidth: 0.9))
                        .shadow(color: .black.opacity(theme.isLight ? 0.12 : 0.36), radius: 8, y: 2)
                    }
                    .buttonStyle(.plain)
                    .padding(.bottom, 10)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                    .zIndex(5)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    var body: some View {
        GeometryReader { pane in
            conversationSurface
                .environment(\.conversationPaneWidth, pane.size.width)
                .frame(width: pane.size.width, height: pane.size.height, alignment: .top)
                .clipped()
        }
    }

    private var conversationSurface: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                conversationDisplayStage

                // Docked bottom stack: approval banner + T3 docked status banner + @/#// drawer + T3 floating glass composer
                VStack(spacing: 0) {
                    if isBlocked {
                        approvalBanner
                            .padding(.horizontal, compact ? 8 : 12)
                            .padding(.bottom, 6)
                    }

                    if isCommandMenuOpen, let trigger = activeTrigger {
                        composerCommandDrawer(for: trigger)
                            .padding(.horizontal, compact ? 8 : 12)
                            .padding(.bottom, 6)
                            .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }

                    if composerNotice != nil || sendError != nil {
                        t3DockedNoticeBanner
                            .padding(.horizontal, compact ? 20 : 26)
                            .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }

                    composerCard
                        .background(IOSFrameProbeView(probe: composerProbe, keepsKeyboard: true))
                        .padding(.horizontal, compact ? 8 : 12)
                        .padding(.bottom, compact ? 6 : 8)
                }
                .padding(.top, 6)
                .background(
                    LinearGradient(
                        colors: [
                            theme.swiftUIBackground.opacity(0),
                            theme.swiftUIBackground.opacity(0.86),
                            theme.swiftUIBackground
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            }
            .padding(.bottom, keyboardLift)

            if let idx = expandedLightboxIndex {
                let images = pendingAttachments.compactMap { att -> (String, UIImage)? in
                    guard let img = att.thumbnail else { return nil }
                    return (att.filename, img)
                }
                if !images.isEmpty {
                    IOSExpandedImageLightbox(
                        items: images,
                        currentIndex: min(idx, images.count - 1),
                        onClose: { expandedLightboxIndex = nil }
                    )
                    .zIndex(100)
                    .transition(.opacity)
                }
            }
        }
        .background(theme.swiftUIBackground)
        .background(IOSFrameProbeView(probe: frameProbe))
        .onAppear {
            if !hidden { activateLive() }
        }
        .onDisappear {
            conversation.stopLive()
            fileSearchTask?.cancel()
        }
        .onChange(of: hidden) { _, nowHidden in
            if nowHidden {
                composerFocused = false
                conversation.stopLive()
                fileSearchTask?.cancel()
                updateKeyboardLift()
            } else {
                activateLive()
            }
        }
        .onChange(of: session.phase) { _, phase in
            if phase == .connected, !hidden {
                activateLive()
                Task { await conversation.refresh() }
            }
        }
        .onChange(of: conversation.draft) { _, _ in
            updateTriggerState()
        }
        .onChange(of: conversation.isTurnRunning) { _, running in
            if running {
                optimisticWorking = false
                stoppingPending = false
            } else {
                optimisticWorking = false
                stoppingPending = false
            }
        }
        .onChange(of: status?.state) { oldState, newState in
            if newState == .working {
                optimisticWorking = false
                stoppingPending = false
            } else if newState == .done || newState == .idle || newState == .blocked {
                if oldState == .working || stoppingPending {
                    optimisticWorking = false
                    stoppingPending = false
                }
            }
        }
        .photosPicker(isPresented: $showingPhotoPicker, selection: $pickedPhotos, maxSelectionCount: 6, matching: .images)
        .onChange(of: pickedPhotos) { _, items in
            guard !items.isEmpty else { return }
            let batch = items
            pickedPhotos = []
            Task { await handlePickedPhotos(batch) }
        }
        .fileImporter(isPresented: $showingFileImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            Task { await handleImportedFiles(result) }
        }
        .onChange(of: showingModelPicker) { _, isOpen in
            if isOpen {
                refreshModelsAndSkills(force: false)
            }
        }
        .sheet(isPresented: $showingModelPicker) {
            IOSModelPickerSheet(
                activeEngine: activeEngineID,
                providerSections: providerSections,
                favoriteModels: conversation.favoriteModels,
                selectedModelID: currentModel?.id,
                selectedModelName: currentModel?.displayName ?? activeAgentLabel,
                defaultEffortForSelectedModel: currentModel?.defaultEffort ?? "",
                sourceSummary: {
                    let total = conversation.availableProviders.count
                    if total > 1 {
                        let ready = conversation.availableProviders.filter(\.available).count
                        return String(appLocalized: "\(ready)/\(total) local providers ready")
                    }
                    return conversation.modelOptions.isEmpty ? String(appLocalized: "Default") : String(appLocalized: "Live CLI")
                }(),
                supportedEfforts: supportedEffortsForCurrentModel,
                selectedEffort: effectiveEffort,
                isTurnRunning: isRunningOrPending,
                showQuickKeys: $showQuickKeys,
                onRefresh: { refreshModelsAndSkills(force: true) },
                onToggleFavorite: { eng, mod in
                    conversation.toggleFavoriteModel(engine: eng, model: mod)
                },
                onSelect: { option in
                    // T3 Code behavior: keep sheet open so user can pick Model & Thinking Level independently!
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
        .sheet(item: $citationEditorDraft) { draftItem in
            IOSCitationCommentSheet(
                initialQuote: draftItem.quotedText,
                initialComment: draftItem.initialComment,
                isEditing: draftItem.editingCitationID != nil,
                onSave: { finalQuote, finalComment in
                    let cleanQuote = finalQuote.trimmingCharacters(in: .whitespacesAndNewlines)
                    let cleanComment = finalComment.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !cleanQuote.isEmpty else {
                        citationEditorDraft = nil
                        return
                    }
                    if let editID = draftItem.editingCitationID,
                       let idx = conversation.citations.firstIndex(where: { $0.id == editID }) {
                        conversation.citations[idx].comment = cleanComment
                    } else {
                        conversation.citations.append(ChatCitation(
                            entryID: draftItem.entryID,
                            quotedText: cleanQuote,
                            comment: cleanComment
                        ))
                    }
                    citationEditorDraft = nil
                    composerFocused = true
                },
                onCancel: {
                    citationEditorDraft = nil
                }
            )
        }
        .sheet(item: $previewingFile) { target in
            NavigationStack {
                FileTextView(entry: target.entry, model: FilesModel(files: session.files))
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("Done") { previewingFile = nil }
                        }
                    }
            }
        }
        .sheet(item: $previewingSkill) { target in
            IOSSkillQuickPreviewSheet(
                name: target.skill?.name ?? target.name,
                description: target.skill?.description,
                sourceLabel: target.skill?.source.label,
                instructionsPath: target.skill?.path,
                onViewInstructions: { path in
                    previewingSkill = nil
                    openRemoteFilePreview(path)
                }
            )
        }
        .sheet(item: $activeMenuSheet) { spec in
            VibeMenuSheet(spec: spec)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            keyboardVisible = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            keyboardVisible = false
            keyboardEndFrame = .zero
            updateKeyboardLift()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
            guard let end = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue else { return }
            keyboardEndFrame = end
            updateKeyboardLift()
        }
        .onChange(of: composerFocused) { _, _ in
            updateKeyboardLift()
        }
        .onChange(of: conversation.isRefreshing) { _, refreshing in
            if refreshing {
                withAnimation(.linear(duration: 0.7).repeatForever(autoreverses: false)) {
                    refreshSpinAngle = 360
                }
            } else {
                withAnimation(.easeOut(duration: 0.15)) {
                    refreshSpinAngle = 0
                }
            }
        }
    }

    private func dismissKeyboard() {
        composerFocused = false
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func activateLive() {
        conversation.startLive()
        refreshModelsAndSkills()
    }

    /// Lifts the composer by the part of this window the keyboard covers (works in every Canvas layout, including
    /// stacked windows inside a scroll view where SwiftUI's own keyboard avoidance cannot move the block), then checks
    /// again once layout has settled so it never double-counts any avoidance the parent applied itself.
    private func updateKeyboardLift(recheck: Bool = true) {
        var target: CGFloat = 0
        if composerFocused, !hidden, keyboardEndFrame.height > 0, let view = frameProbe.view, let window = view.window {
            let keyboard = view.convert(keyboardEndFrame, from: window.screen.coordinateSpace)
            target = max(0, view.bounds.maxY - keyboard.minY)
        }
        if abs(target - keyboardLift) > 0.5 {
            withAnimation(.easeOut(duration: 0.25)) { keyboardLift = target }
        }
        guard recheck else { return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 380_000_000)
            updateKeyboardLift(recheck: false)
        }
    }

    // MARK: CWD sub-header (slim context bar)

    private func cwdSubHeader(_ folder: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "folder")
                .font(.system(size: 10.5))
                .foregroundStyle(theme.swiftUIMuted)
            Text(verbatim: folder)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(theme.swiftUIMuted)
                .lineLimit(1)
                .truncationMode(.head)
            Spacer(minLength: 4)
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                Task {
                    await conversation.forceRefresh()
                    let root = workspaceRoot
                    availableSkills = await session.remoteSkills(for: root, force: true)
                    flashNotice(String(appLocalized: "Refreshed"))
                }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(conversation.isRefreshing ? theme.swiftUIAccent : theme.swiftUIMuted)
                    .rotationEffect(.degrees(refreshSpinAngle))
                    .frame(width: 28, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(conversation.isRefreshing)
            .accessibilityLabel("Refresh")
            .accessibilityIdentifier("gui-cwd-refresh")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .background(theme.swiftUIBackground)
        .overlay(alignment: .bottom) { theme.swiftUIBorder.opacity(0.6).frame(height: 0.5) }
    }

    // MARK: Timeline

    private static let timelineSpace = "gui-timeline-viewport"

    private func timelineView(width: CGFloat) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: compact ? 10 : 13) {
                    if conversation.hasMoreHistory || conversation.isLoadingEarlier {
                        loadOlderRow(proxy: proxy)
                    } else if conversation.truncated {
                        Label("Showing the latest \(conversation.items.count) of \(conversation.totalCount) entries.", systemImage: "info.circle")
                            .font(.caption2)
                            .foregroundStyle(theme.swiftUIMuted)
                    }

                    switch conversation.load {
                    case .loading where conversation.allItems.isEmpty:
                        VStack(spacing: 10) {
                            TaoGeometricLoader(size: .regular)
                            Text("Loading the conversation…")
                                .font(.subheadline)
                                .foregroundStyle(theme.swiftUIMuted)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity, minHeight: 180, alignment: .center)
                        .padding(.vertical, 32)

                    case .failed(let message) where conversation.allItems.isEmpty:
                        VStack(spacing: 10) {
                            Image(systemName: "exclamationmark.triangle")
                                .font(.title2)
                                .foregroundStyle(theme.swiftUIMuted)
                            Text("Could not load the conversation")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(theme.swiftUIForeground)
                            Text(verbatim: message)
                                .font(.caption)
                                .foregroundStyle(theme.swiftUIMuted)
                                .multilineTextAlignment(.center)
                            Button("Retry") { Task { await conversation.retry() } }
                                .buttonStyle(.borderedProminent)
                                .tint(theme.swiftUIAccent)
                                .controlSize(.small)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 56)

                    default:
                        if !conversation.hasConversation && conversation.pendingPrompts.isEmpty {
                            emptyTranscriptView
                        } else {
                            ForEach(conversation.timelineEntries) { entry in
                                IOSTimelineEntryView(
                                    entry: entry,
                                    theme: theme,
                                    compact: compact,
                                    fontSize: guiFontSize,
                                    activeHighlight: activeCitationHighlight?.entryID == entry.id ? activeCitationHighlight : nil,
                                    onCite: { quote in
                                        dismissKeyboard()
                                        citationEditorDraft = CitationEditorDraft(
                                            editingCitationID: nil,
                                            entryID: entry.id,
                                            quotedText: quote,
                                            initialComment: ""
                                        )
                                    }
                                )
                                .equatable()
                                .id(entry.id)
                            }

                            ForEach(Array(conversation.pendingPrompts.enumerated()), id: \.offset) { _, prompt in
                                IOSUserBubble(text: prompt, pending: true, theme: theme, compact: compact, fontSize: guiFontSize, isHighlighted: false, onCite: nil)
                            }

                            if isRunningOrPending {
                                IOSWorkingRow(message: status?.message, since: status?.since, theme: theme)
                            }
                        }
                    }

                    Color.clear
                        .frame(height: 12)
                        .id("bottom")
                }
                .padding(.horizontal, compact ? 10 : 14)
                .padding(.top, compact ? 8 : 12)
                .padding(.bottom, 6)
                .frame(width: width, alignment: .leading)
                .background(GeometryReader { g in
                    Color.clear.preference(key: IOSTimelineBottomKey.self,
                                           value: g.frame(in: .named(Self.timelineSpace)).maxY)
                        .onChange(of: g.size.height) { _, _ in
                            if followsLatest && !hidden { proxy.scrollTo("bottom", anchor: .bottom) }
                        }
                })
            }
            .defaultScrollAnchor(.bottom)
            .coordinateSpace(.named(Self.timelineSpace))
            .background(GeometryReader { g in
                Color.clear
                    .onAppear {
                        scrollProbe.viewportHeight = g.size.height
                        reevaluateBottomVisibility()
                    }
                    .onChange(of: g.size.height) { _, height in
                        scrollProbe.viewportHeight = height
                        reevaluateBottomVisibility()
                        if followsLatest && !hidden { proxy.scrollTo("bottom", anchor: .bottom) }
                    }
            })
            .onPreferenceChange(IOSTimelineBottomKey.self) { minY in
                scrollProbe.bottomMinY = minY
                reevaluateBottomVisibility()
            }
            .scrollDismissesKeyboard(.interactively)
            .simultaneousGesture(DragGesture(minimumDistance: 4).onChanged { value in
                if value.translation.height > 4, value.translation.height > abs(value.translation.width) {
                    followsLatest = false
                }
            }.onEnded { _ in
                if isBottomVisible { followsLatest = true }
            })
            .simultaneousGesture(TapGesture().onEnded {
                if isKeyboardActive {
                    dismissKeyboard()
                }
            })
            .onChange(of: hidden, initial: true) { _, hidden in
                guard !hidden else { return }
                followsLatest = true
                proxy.scrollTo("bottom", anchor: .bottom)
            }
            .onChange(of: conversation.layoutResetNonce) { _, _ in
                if followsLatest && !hidden { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .onChange(of: scrollToBottomNonce) { _, _ in
                followsLatest = true
                proxy.scrollTo("bottom", anchor: .bottom)
            }
            .onChange(of: pendingScrollTarget?.nonce) { _, _ in
                guard let target = pendingScrollTarget else { return }
                followsLatest = false
                withAnimation(.easeInOut(duration: 0.26)) {
                    proxy.scrollTo(target.entryID, anchor: .center)
                }
            }
        }
    }

    private func reevaluateBottomVisibility() {
        let viewport = scrollProbe.viewportHeight
        guard viewport > 0 else { return }
        let visible = scrollProbe.bottomMinY <= viewport + 40
        if visible != isBottomVisible {
            isBottomVisible = visible
            if visible { followsLatest = true }
        }
    }

    /// Top of the timeline: older history the host has not sent yet (it sends the newest ones first).
    private func loadOlderRow(proxy: ScrollViewProxy) -> some View {
        Button {
            loadOlder(proxy: proxy)
        } label: {
            HStack(spacing: 6) {
                if conversation.isLoadingEarlier {
                    TaoGeometricLoader(size: .mini)
                    Text("Loading earlier messages…")
                } else {
                    Image(systemName: "arrow.up.circle")
                        .font(.system(size: 11.5, weight: .semibold))
                    Text("Load earlier messages")
                }
                if conversation.totalCount > conversation.items.count {
                    Text(verbatim: "· \(conversation.items.count)/\(conversation.totalCount)")
                        .monospacedDigit()
                }
            }
            .font(.caption)
            .foregroundStyle(theme.swiftUIMuted)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(conversation.isLoadingEarlier)
        .onAppear {
            if !hidden && !followsLatest { loadOlder(proxy: proxy) }
        }
        .accessibilityIdentifier("gui-load-older")
    }

    private func loadOlder(proxy: ScrollViewProxy) {
        guard conversation.hasMoreHistory, !conversation.isLoadingEarlier else { return }
        followsLatest = false
        let anchor = conversation.timelineEntries.first?.id
        Task { @MainActor in
            await conversation.loadEarlierHistory()
            // Keep the message that was on top in place instead of jumping to the start or the end.
            if !hidden && !followsLatest, let anchor { proxy.scrollTo(anchor, anchor: .top) }
        }
    }

    private var emptyTranscriptView: some View {
        VStack(spacing: 10) {
            AgentIconView(kind: activeAgent, size: 34)
            Text(activeAgent == .terminal ? "Plain terminal session" : "Waiting for the first message")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(theme.swiftUIForeground)
            Text(activeAgent == .terminal
                 ? "Type a shell command below, or switch to CLI to interact directly."
                 : "Send a prompt below, or type @ for files, # for skills, / for commands.")
                .font(.caption)
                .foregroundStyle(theme.swiftUIMuted)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)
            Button {
                onSwitchToCLI()
            } label: {
                Label("Open Terminal", systemImage: "terminal")
                    .font(.caption.weight(.semibold))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, compact ? 28 : 54)
    }

    // MARK: Approval Banner

    private var approvalBanner: some View {
        let promptMsg = conversation.activePermission?.summary
            ?? status?.message
            ?? String(appLocalized: "The agent is waiting for your answer.")
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
                Text(verbatim: promptMsg)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(theme.swiftUIForeground)
                    .lineLimit(3)
                Spacer(minLength: 0)
            }
            HStack(spacing: 6) {
                Button {
                    try? conversation.answer(.allowOnce)
                } label: {
                    Label("Allow", systemImage: "checkmark")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .controlSize(.small)

                if conversation.canAllowAlways {
                    Button {
                        try? conversation.answer(.allowAlways)
                    } label: {
                        Text("Always")
                            .font(.caption.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                Button(role: .destructive) {
                    try? conversation.answer(.deny)
                } label: {
                    Text("Deny")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer(minLength: 0)

                Button {
                    onSwitchToCLI()
                } label: {
                    Image(systemName: "terminal")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityLabel("Switch to CLI")
            }
        }
        .padding(10)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.orange.opacity(0.32), lineWidth: 1))
    }

    // MARK: Attached @ / # / / Command Drawer

    private func composerCommandDrawer(for trigger: ComposerTriggerDetector.Match) -> some View {
        let items = commandMenuItems
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: triggerSymbol(trigger.kind))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(theme.swiftUIMuted)
                Text(triggerHeaderTitle(trigger.kind))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(theme.swiftUIMuted)
                Spacer()
                Button { dismissCommandMenu() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(theme.swiftUIMuted)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)

            theme.swiftUIBorder.frame(height: 0.5)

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
                .foregroundStyle(theme.swiftUIMuted)
                .padding(.horizontal, 12)
                .padding(.vertical, 12)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(items) { item in
                            Button {
                                applyMenuItem(item)
                            } label: {
                                commandMenuRow(item)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(6)
                }
                .frame(maxHeight: 200)
            }
        }
        .background(theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 1))
        .shadow(color: .black.opacity(theme.isLight ? 0.12 : 0.35), radius: 12, y: -2)
    }

    @ViewBuilder
    private func commandMenuRow(_ item: CommandMenuItem) -> some View {
        HStack(spacing: 8) {
            switch item {
            case .file(let path, let isDir):
                Image(systemName: isDir ? "folder.fill" : Self.fileSymbol(for: path))
                    .font(.system(size: 12.5))
                    .foregroundStyle(isDir ? theme.swiftUIAccent : theme.swiftUIMuted)
                    .frame(width: 16)
                let filename = (path as NSString).lastPathComponent
                let dir = (path as NSString).deletingLastPathComponent
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: filename)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(theme.swiftUIForeground)
                        .lineLimit(1)
                    if !dir.isEmpty && dir != "." {
                        Text(verbatim: dir)
                            .font(.caption2)
                            .foregroundStyle(theme.swiftUIMuted)
                            .lineLimit(1)
                            .truncationMode(.head)
                    }
                }
                Spacer(minLength: 4)

            case .skill(let skill):
                Image(systemName: "wand.and.stars")
                    .font(.system(size: 12))
                    .foregroundStyle(.purple)
                    .frame(width: 16)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: "#\(skill.name)")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(theme.swiftUIForeground)
                        .lineLimit(1)
                    if !skill.description.isEmpty {
                        Text(verbatim: skill.description)
                            .font(.caption2)
                            .foregroundStyle(theme.swiftUIMuted)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                Text(verbatim: skill.source.label)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(theme.swiftUIMuted)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(theme.swiftUIForeground.opacity(0.08), in: Capsule())

            case .command(let cmd):
                Image(systemName: "terminal")
                    .font(.system(size: 11.5))
                    .foregroundStyle(theme.swiftUIMuted)
                    .frame(width: 16)
                Text(verbatim: cmd.command)
                    .font(.system(size: 13, weight: .medium, design: .monospaced))
                    .foregroundStyle(theme.swiftUIForeground)
                Text(verbatim: cmd.description)
                    .font(.caption)
                    .foregroundStyle(theme.swiftUIMuted)
                    .lineLimit(1)
                Spacer(minLength: 4)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .contentShape(Rectangle())
    }

    // MARK: 1:1 T3 Code Composer (`ComposerSurface.tsx` + `ChatComposer.tsx` + `ThreadComposer.tsx`)

    private var t3PrimaryBlue: Color {
        theme.isLight
            ? Color(red: 0.153, green: 0.341, blue: 0.910)  // T3 light --primary (#2757E8)
            : Color(red: 0.275, green: 0.451, blue: 1.0)    // T3 dark --primary (#4673FF)
    }

    private var t3DestructiveRed: Color {
        theme.isLight
            ? Color(red: 0.937, green: 0.267, blue: 0.267)  // #EF4444
            : Color(red: 0.945, green: 0.341, blue: 0.341)  // #F15757
    }

    private var t3DockedNoticeBanner: some View {
        HStack(spacing: 6) {
            if let sendError {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(t3DestructiveRed)
                Text(verbatim: sendError)
                    .font(.system(size: 12))
                    .foregroundStyle(t3DestructiveRed)
                    .lineLimit(2)
            } else if let composerNotice {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(t3PrimaryBlue)
                Text(verbatim: composerNotice)
                    .font(.system(size: 12))
                    .foregroundStyle(theme.swiftUIMuted)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(
            UnevenRoundedRectangle(
                topLeadingRadius: 12,
                bottomLeadingRadius: 0,
                bottomTrailingRadius: 0,
                topTrailingRadius: 12,
                style: .continuous
            )
            .fill(theme.swiftUISurfaceElevated.opacity(0.95))
        )
        .overlay(
            UnevenRoundedRectangle(
                topLeadingRadius: 12,
                bottomLeadingRadius: 0,
                bottomTrailingRadius: 0,
                topTrailingRadius: 12,
                style: .continuous
            )
            .strokeBorder(
                theme.isLight ? Color.black.opacity(0.08) : Color.white.opacity(0.08),
                lineWidth: 0.8
            )
        )
        .padding(.bottom, -1)
    }

    private var composerCard: some View {
        let cardShape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        return VStack(alignment: .leading, spacing: 0) {
            if !pendingAttachments.isEmpty {
                attachmentMediaRow
                    .padding(.horizontal, 14)
                    .padding(.top, 12)
            }

            if hasComposerContextRow {
                composerContextChipsRow
                    .padding(.horizontal, 14)
                    .padding(.top, pendingAttachments.isEmpty ? 10 : 8)
            }

            // T3 Code prompt editor: 16pt touch-ergonomic font, airy 16pt horizontal padding, 1..5 lines
            TextField(
                isBlocked
                    ? String(appLocalized: "Answer the agent, or type a new instruction…")
                    : String(appLocalized: "Ask anything… (@ files · # skills · / commands)"),
                text: $conversation.draft,
                axis: .vertical
            )
            .font(.system(size: max(guiFontSize, 15.5)))
            .foregroundStyle(theme.swiftUIForeground)
            .lineSpacing(3.5)
            .lineLimit(1...5)
            .focused($composerFocused)
            .padding(.horizontal, 16)
            .padding(.top, (pendingAttachments.isEmpty && !hasComposerContextRow) ? 13 : 8)
            .padding(.bottom, 8)
            .accessibilityIdentifier("gui-composer-input")

            // 1:1 T3 Code bottom toolbar: Left attach (+ / paperclip) & keyboard-hide;
            // Right model + effort trigger pill + signature blue circular Send / red circular Stop.
            HStack(spacing: 6) {
                Button {
                    dismissKeyboard()
                    var items: [VibeMenuItem] = [
                        VibeMenuItem(
                            id: "photo",
                            title: String(appLocalized: "Attach photo or screenshot"),
                            symbol: "photo",
                            deferAction: true,
                            accessibilityID: "gui-attach-photo",
                            action: { showingPhotoPicker = true }
                        ),
                        VibeMenuItem(
                            id: "file",
                            title: String(appLocalized: "Attach file…"),
                            symbol: "doc",
                            deferAction: true,
                            accessibilityID: "gui-attach-file",
                            action: { showingFileImporter = true }
                        ),
                    ]
                    if UIPasteboard.general.hasImages {
                        items.append(VibeMenuItem(
                            id: "paste-img",
                            title: String(appLocalized: "Paste image"),
                            symbol: "doc.on.clipboard",
                            action: { pasteClipboardImage() }
                        ))
                    }
                    activeMenuSheet = VibeMenuSpec(
                        title: String(appLocalized: "Attach files or images"),
                        symbol: "paperclip",
                        accessibilityID: "gui-attach-sheet",
                        sections: [VibeMenuSection(items: items)]
                    )
                } label: {
                    Image(systemName: "paperclip")
                        .font(.system(size: 15.5, weight: .regular))
                        .foregroundStyle(theme.swiftUIMuted)
                        .frame(width: 32, height: 32)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.clear)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Attach files or images")
                .accessibilityIdentifier("gui-attach-button")

                if isKeyboardActive {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        dismissKeyboard()
                    } label: {
                        Image(systemName: "keyboard.chevron.compact.down")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(theme.swiftUIMuted)
                            .frame(width: 30, height: 30)
                            .background(
                                theme.swiftUIForeground.opacity(theme.isLight ? 0.05 : 0.07),
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Hide keyboard")
                    .accessibilityIdentifier("gui-dismiss-keyboard")
                }

                Spacer(minLength: 4)

                if !availableModels.isEmpty {
                    modelAndEffortTrigger
                }

                if uploadingAttachments || switchingModel {
                    TaoGeometricLoader(size: .mini)
                }

                primaryActionButtons
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 9)

            if showQuickKeys {
                Rectangle()
                    .fill(theme.isLight ? Color.black.opacity(0.06) : Color.white.opacity(0.07))
                    .frame(height: 0.5)
                    .padding(.horizontal, 12)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        quickKey("Esc", "\u{1b}")
                        quickKey("⌃C", "\u{03}")
                        quickKey("↑", "\u{1b}[A")
                        quickKey("↓", "\u{1b}[B")
                        quickKey("Tab", "\t")
                        quickKey("⏎", "\r")
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                }
            }
        }
        .background(
            ZStack {
                cardShape.fill(.ultraThinMaterial)
                cardShape.fill(
                    theme.isLight
                        ? theme.swiftUISurfaceElevated.opacity(0.86)
                        : theme.swiftUISurfaceElevated.opacity(0.84)
                )
            }
        )
        .overlay(
            cardShape.strokeBorder(
                theme.isLight ? Color.black.opacity(0.085) : Color.white.opacity(0.09),
                lineWidth: 1
            )
        )
        // Subtle dark-mode top specular inset highlight matching T3 Code `.chat-composer-glass`
        .overlay(alignment: .top) {
            if !theme.isLight {
                Capsule()
                    .fill(Color.white.opacity(0.07))
                    .frame(height: 0.75)
                    .padding(.horizontal, 20)
                    .padding(.top, 0.75)
                    .allowsHitTesting(false)
            }
        }
        .shadow(
            color: Color.black.opacity(theme.isLight ? 0.08 : 0.34),
            radius: theme.isLight ? 14 : 18,
            x: 0,
            y: theme.isLight ? 4 : 6
        )
    }

    private var attachmentMediaRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(pendingAttachments.enumerated()), id: \.element.id) { idx, item in
                    ZStack(alignment: .topTrailing) {
                        Button {
                            if item.thumbnail != nil {
                                let imgIdx = pendingAttachments.prefix(idx + 1).filter { $0.thumbnail != nil }.count - 1
                                expandedLightboxIndex = max(0, imgIdx)
                            }
                        } label: {
                            Group {
                                if let thumb = item.thumbnail {
                                    Image(uiImage: thumb)
                                        .resizable()
                                        .aspectRatio(contentMode: .fill)
                                        .frame(width: 56, height: 56)
                                        .clipped()
                                } else {
                                    VStack(spacing: 3) {
                                        Image(systemName: "doc.fill")
                                            .font(.system(size: 16))
                                            .foregroundStyle(theme.swiftUIMuted)
                                        Text(verbatim: item.filename)
                                            .font(.system(size: 8.5))
                                            .foregroundStyle(theme.swiftUIMuted)
                                            .lineLimit(1)
                                    }
                                    .padding(4)
                                    .frame(width: 56, height: 56)
                                    .background(theme.swiftUISurface)
                                }
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 0.8))
                        }
                        .buttonStyle(.plain)

                        Button {
                            pendingAttachments.removeAll { $0.id == item.id }
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 8, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 17, height: 17)
                                .background(Color.black.opacity(0.72), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .padding(3)
                    }
                }
            }
        }
    }

    private var composerContextChipsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(conversation.citations) { citation in
                    citationChip(citation)
                }

                ForEach(inlineMentions) { mention in
                    switch mention.kind {
                    case .file:
                        let isImage = Self.isImageFilename(mention.value)
                        let accent: Color = isImage ? .green : theme.swiftUIAccent
                        HStack(spacing: 4) {
                            Button {
                                openRemoteFilePreview(resolveWorkspacePath(mention.value))
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: isImage ? "photo" : "doc.text")
                                        .font(.system(size: 10.5, weight: .medium))
                                    Text(verbatim: (mention.value as NSString).lastPathComponent)
                                        .font(.system(size: 12, weight: .medium))
                                        .lineLimit(1)
                                }
                                .foregroundStyle(accent)
                            }
                            .buttonStyle(.plain)

                            Button {
                                removeMention(mention.range)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 8.5, weight: .bold))
                                    .foregroundStyle(theme.swiftUIMuted)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(accent.opacity(0.28), lineWidth: 0.7))

                    case .skill:
                        let matched = findSkill(named: mention.value)
                        let accent: Color = .purple
                        HStack(spacing: 4) {
                            Button {
                                openSkillPreview(named: mention.value)
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "wand.and.stars")
                                        .font(.system(size: 10.5, weight: .medium))
                                    Text(verbatim: "#\(matched?.name ?? mention.value)")
                                        .font(.system(size: 12, weight: .medium))
                                        .lineLimit(1)
                                }
                                .foregroundStyle(accent)
                            }
                            .buttonStyle(.plain)

                            Button {
                                removeMention(mention.range)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 8.5, weight: .bold))
                                    .foregroundStyle(theme.swiftUIMuted)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(accent.opacity(0.28), lineWidth: 0.7))
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func citationChip(_ citation: ChatCitation) -> some View {
        let accent: Color = theme.isLight ? Color(red: 0.71, green: 0.33, blue: 0.04) : Color(red: 0.96, green: 0.73, blue: 0.44)
        return HStack(spacing: 5) {
            Button {
                pendingScrollTarget = (citation.entryID, UUID())
                activeCitationHighlight = IOSCitationHighlight(citation: citation)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "quote.opening")
                        .font(.system(size: 10, weight: .semibold))
                    Text(verbatim: citation.chipLabel(quoteLimit: 36, commentLimit: 32))
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                }
                .foregroundStyle(accent)
            }
            .buttonStyle(.plain)

            Button {
                citationEditorDraft = CitationEditorDraft(
                    editingCitationID: citation.id,
                    entryID: citation.entryID,
                    quotedText: citation.quotedText,
                    initialComment: citation.comment
                )
            } label: {
                Image(systemName: "pencil")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(accent.opacity(0.9))
                    .frame(width: 20, height: 20)
                    .background(accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            }
            .buttonStyle(.plain)

            Button {
                conversation.citations.removeAll { $0.id == citation.id }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(theme.swiftUIMuted)
                    .frame(width: 16, height: 16)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(accent.opacity(0.28), lineWidth: 0.7))
    }

    private var modelAndEffortTrigger: some View {
        Button {
            composerFocused = false
            showingModelPicker = true
        } label: {
            HStack(spacing: 5) {
                AgentIconView(kind: activeAgent, size: 15)
                Text(verbatim: RemoteAI.shortModelName(currentModel?.displayName ?? activeAgentLabel))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(theme.swiftUIForeground.opacity(0.88))
                    .lineLimit(1)
                if !supportedEffortsForCurrentModel.isEmpty && !effectiveEffort.isEmpty {
                    Text(verbatim: RemoteAI.effortDisplayLabel(effectiveEffort, for: activeEngineID))
                        .font(.system(size: 12))
                        .foregroundStyle(theme.swiftUIMuted)
                        .lineLimit(1)
                }
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(theme.swiftUIMuted.opacity(0.75))
            }
            .padding(.horizontal, 8)
            .frame(height: 30)
            .background(
                theme.swiftUIForeground.opacity(showingModelPicker ? 0.09 : (theme.isLight ? 0.04 : 0.06)),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("gui-model-picker-button")
    }

    private var primaryActionButtons: some View {
        HStack(spacing: 6) {
            if !isRunningOrPending || canSend {
                Button {
                    sendCurrentDraft()
                } label: {
                    ZStack {
                        Circle()
                            .fill(canSend ? t3PrimaryBlue : theme.swiftUIForeground.opacity(0.11))
                        Image(systemName: "arrow.up")
                            .font(.system(size: 14.5, weight: .semibold))
                            .foregroundStyle(canSend ? Color.white : theme.swiftUIMuted.opacity(0.65))
                    }
                    .frame(width: 34, height: 34)
                    .shadow(
                        color: canSend ? t3PrimaryBlue.opacity(0.28) : Color.clear,
                        radius: 5,
                        x: 0,
                        y: 2
                    )
                }
                .buttonStyle(.plain)
                .disabled(!canSend || uploadingAttachments)
                .accessibilityLabel("Send")
                .accessibilityIdentifier("gui-composer-send")
            }

            if isRunningOrPending || stoppingPending {
                Button {
                    requestStopGeneration()
                } label: {
                    ZStack {
                        Circle()
                            .fill(t3DestructiveRed.opacity(stoppingPending ? 0.55 : 0.94))
                        RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                            .fill(Color.white)
                            .frame(width: 10, height: 10)
                    }
                    .frame(width: 34, height: 34)
                    .shadow(color: t3DestructiveRed.opacity(0.24), radius: 5, x: 0, y: 2)
                }
                .buttonStyle(.plain)
                .disabled(stoppingPending)
                .accessibilityLabel("Stop generation")
                .accessibilityIdentifier("gui-composer-stop")
            }
        }
    }

    private func quickKey(_ title: String, _ bytes: String) -> some View {
        Button {
            try? conversation.sendKey(bytes)
        } label: {
            Text(verbatim: title)
                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                .foregroundStyle(theme.swiftUIForeground)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(theme.swiftUISurface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 0.7))
        }
        .buttonStyle(.plain)
    }

    // MARK: Actions & Trigger Lifecycle

    private func refreshModelsAndSkills(force: Bool = false) {
        let root = workspaceRoot
        Task {
            await conversation.refreshModelCatalog(force: force)
        }
        Task {
            availableSkills = await session.remoteSkills(for: root, force: force)
        }
    }

    private func updateTriggerState() {
        let detected = ComposerTriggerDetector.detect(in: conversation.draft, cursorUTF16: conversation.draft.utf16.count)
        if let dismissed = dismissedTriggerRange, let detected, dismissed == detected.utf16Range {
            return
        }
        dismissedTriggerRange = nil
        let previous = activeTrigger
        activeTrigger = detected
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
            let root = workspaceRoot
            Task { availableSkills = await session.remoteSkills(for: root, force: false) }
        }
    }

    private func searchFiles(query: String) {
        fileSearchTask?.cancel()
        fileSearchLoading = true
        let root = workspaceRoot
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        fileSearchTask = Task {
            try? await Task.sleep(nanoseconds: 80_000_000)
            guard !Task.isCancelled else { return }
            if let root, trimmed.count >= 2,
               let results = try? await session.files.searchFiles(workspace: root, query: trimmed),
               !results.isEmpty,
               !Task.isCancelled {
                fileSuggestions = Array(results.prefix(25))
                fileSearchLoading = false
                return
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

    private func dismissCommandMenu() {
        dismissedTriggerRange = activeTrigger?.utf16Range
        activeTrigger = nil
    }

    private func applyMenuItem(_ item: CommandMenuItem) {
        guard let trigger = activeTrigger else { return }
        switch item {
        case .command(let cmd) where cmd.command == "/model":
            activeTrigger = nil
            replaceDraftRange(trigger.utf16Range, with: "")
            composerFocused = false
            showingModelPicker = true
            return
        case .file(let path, _):
            activeTrigger = nil
            replaceDraftRange(trigger.utf16Range, with: "@\(path) ")
        case .skill(let skill):
            activeTrigger = nil
            replaceDraftRange(trigger.utf16Range, with: "#\(skill.name) ")
        case .command(let cmd):
            activeTrigger = nil
            replaceDraftRange(trigger.utf16Range, with: "\(cmd.command) ")
        }
    }

    private func replaceDraftRange(_ range: NSRange, with replacement: String) {
        let ns = conversation.draft as NSString
        let loc = max(0, min(ns.length, range.location))
        let len = max(0, min(ns.length - loc, range.length))
        conversation.draft = ns.replacingCharacters(in: NSRange(location: loc, length: len), with: replacement)
    }

    private func removeMention(_ range: NSRange) {
        let ns = conversation.draft as NSString
        let loc = max(0, min(ns.length, range.location))
        var len = max(0, min(ns.length - loc, range.length))
        if loc + len < ns.length && ns.character(at: loc + len) == 0x20 { len += 1 }
        conversation.draft = ns.replacingCharacters(in: NSRange(location: loc, length: len), with: "")
    }

    private func openSkillPreview(named name: String) {
        if let skill = findSkill(named: name) {
            previewingSkill = SkillPreviewTarget(name: name, skill: skill)
            return
        }
        let root = workspaceRoot
        Task {
            let loaded = await session.remoteSkills(for: root, force: !availableSkills.isEmpty)
            availableSkills = loaded
            previewingSkill = SkillPreviewTarget(name: name, skill: findSkill(named: name))
        }
    }

    private func findSkill(named name: String) -> IOSRemoteSkill? {
        let target = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { return nil }
        if let exact = availableSkills.first(where: { $0.name.caseInsensitiveCompare(target) == .orderedSame }) {
            return exact
        }
        let normTarget = target.lowercased().replacingOccurrences(of: "_", with: "-")
        return availableSkills.first { skill in
            let dir = URL(fileURLWithPath: skill.path).deletingLastPathComponent().lastPathComponent
            if dir.caseInsensitiveCompare(target) == .orderedSame { return true }
            return skill.name.lowercased().replacingOccurrences(of: "_", with: "-") == normTarget
                || dir.lowercased().replacingOccurrences(of: "_", with: "-") == normTarget
        }
    }

    private func openRemoteFilePreview(_ absolutePath: String) {
        let clean = absolutePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        let name = (clean as NSString).lastPathComponent
        let entry = RemoteFiles.Entry(name: name.isEmpty ? clean : name, path: clean, kind: .file, size: 1024, modified: nil)
        previewingFile = FilePreviewTarget(entry: entry)
    }

    private func resolveWorkspacePath(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("/") { return trimmed }
        if let root = workspaceRoot, !root.isEmpty {
            return (root as NSString).appendingPathComponent(trimmed)
        }
        return trimmed
    }

    private func applyModelSwitch(_ option: DisplayModelOption) {
        switchingModel = true
        sendError = nil
        let isCrossProvider = option.engine.caseInsensitiveCompare(activeEngineID) != .orderedSame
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
                    let providerName = AgentKind.from(agent: option.engine).displayName
                    flashNotice(String(appLocalized: "\(providerName) · \(option.displayName)"))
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
                flashNotice(String(appLocalized: "Effort → \(RemoteAI.effortDisplayLabel(effort, for: activeEngineID))"))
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
        let target = targetEngine ?? activeEngineID
        let isCrossProvider = target.caseInsensitiveCompare(activeEngineID) != .orderedSame
        Task {
            defer { switchingModel = false }
            do {
                if isCrossProvider {
                    try await conversation.switchProvider(target, model: trimmed)
                    let providerName = AgentKind.from(agent: target).displayName
                    flashNotice(String(appLocalized: "\(providerName) · \(ConversationModel.prettyModelName(trimmed))"))
                } else {
                    try await conversation.switchModel(trimmed)
                    flashNotice(String(appLocalized: "Model → \(ConversationModel.prettyModelName(trimmed))"))
                }
            } catch {
                sendError = error.localizedDescription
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

    private func sendCurrentDraft() {
        let trimmed = conversation.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let filesToSend = pendingAttachments
        let citationsToSend = conversation.citations
        guard !trimmed.isEmpty || !filesToSend.isEmpty || !citationsToSend.isEmpty else { return }

        if trimmed.lowercased() == "/model" && filesToSend.isEmpty && citationsToSend.isEmpty {
            conversation.draft = ""
            activeTrigger = nil
            composerFocused = false
            showingModelPicker = true
            return
        }

        activeTrigger = nil
        stoppingPending = false
        sendError = nil

        // Expand #skill instructions identically to Desktop Workbench
        var body = trimmed
        let mentions = IOSInlineMention.extract(from: body)
        var skillNotes: [String] = []
        var seenSkills = Set<String>()
        for m in mentions where m.kind == .skill {
            guard seenSkills.insert(m.value.lowercased()).inserted else { continue }
            if let skill = findSkill(named: m.value) {
                skillNotes.append("Use skill \"\(skill.name)\" (read and follow instructions in \(skill.path)).")
            }
        }
        if !skillNotes.isEmpty {
            body += "\n\n" + skillNotes.joined(separator: "\n")
        }
        let outgoing = ChatCitation.composePrompt(citations: citationsToSend, body: body)
        scrollToBottomNonce += 1
        let wireAttachments = filesToSend.map {
            RemoteAI.Attachment(filename: $0.filename, mimeType: $0.mimeType, data: $0.data)
        }

        conversation.draft = ""
        pendingAttachments = []
        conversation.citations = []

        let lower = trimmed.lowercased()
        let isMetaLocal = lower == "/status" || lower == "/doctor" || lower == "/clear" || lower == "/plan" || lower.hasPrefix("/model ")
        if !isMetaLocal { optimisticWorking = true }
        if !wireAttachments.isEmpty { uploadingAttachments = true }

        Task {
            defer { uploadingAttachments = false }
            do {
                try await conversation.sendPrompt(outgoing, attachments: wireAttachments)
                if isMetaLocal { optimisticWorking = false }
            } catch {
                optimisticWorking = false
                sendError = error.localizedDescription
                if !trimmed.isEmpty && conversation.draft.isEmpty { conversation.draft = trimmed }
                if !filesToSend.isEmpty { pendingAttachments = filesToSend }
                if !citationsToSend.isEmpty { conversation.citations = citationsToSend }
            }
        }
    }

    private func pasteClipboardImage() {
        guard let img = UIPasteboard.general.image, let png = img.pngData() else { return }
        guard png.count <= TerminalSession.maxAttachmentBytes else {
            sendError = String(appLocalized: "Attachment exceeds the 10 MB limit.")
            return
        }
        pendingAttachments.append(PendingAttachment(
            filename: "clipboard-\(Int(Date().timeIntervalSince1970)).png",
            mimeType: "image/png",
            data: png,
            thumbnail: img
        ))
    }

    private func handlePickedPhotos(_ items: [PhotosPickerItem]) async {
        for (idx, item) in items.enumerated() {
            guard let raw = try? await item.loadTransferable(type: Data.self), !raw.isEmpty else { continue }
            var payload = raw
            var mime = "image/png"
            var filename = "photo-\(Int(Date().timeIntervalSince1970))-\(idx).png"
            let img = UIImage(data: raw)
            if payload.count > 4 * 1024 * 1024, let img, let jpeg = img.jpegData(compressionQuality: 0.82) {
                payload = jpeg
                mime = "image/jpeg"
                filename = "photo-\(Int(Date().timeIntervalSince1970))-\(idx).jpg"
            }
            guard payload.count <= TerminalSession.maxAttachmentBytes else {
                sendError = String(appLocalized: "Attachment exceeds the 10 MB limit.")
                continue
            }
            pendingAttachments.append(PendingAttachment(filename: filename, mimeType: mime, data: payload, thumbnail: img))
        }
    }

    private func handleImportedFiles(_ result: Result<[URL], Error>) async {
        guard case .success(let urls) = result else { return }
        for url in urls {
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), !data.isEmpty else { continue }
            guard data.count <= TerminalSession.maxAttachmentBytes else {
                sendError = String(appLocalized: "Attachment exceeds the 10 MB limit.")
                continue
            }
            let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
            pendingAttachments.append(PendingAttachment(
                filename: url.lastPathComponent,
                mimeType: mime,
                data: data,
                thumbnail: UIImage(data: data)
            ))
        }
    }

    private func flashNotice(_ message: String) {
        composerNotice = message
        Task {
            try? await Task.sleep(nanoseconds: 2_400_000_000)
            if composerNotice == message { composerNotice = nil }
        }
    }

    // MARK: Formatting & Fallback Helpers

    private var activeAgentLabel: String {
        switch activeAgent {
        case .claude: "Claude"
        case .codex: "Codex"
        case .antigravity: "Antigravity"
        case .opencode: "OpenCode"
        case .omp: "Oh My Pi"
        case .pi: "Pi"
        case .devin: "Devin"
        case .hermes: "Hermes"
        case .cursor: "Cursor"
        case .grok: "Grok"
        case .gemini: "Gemini"
        case .kimi: "Kimi"
        case .terminal: "Terminal"
        }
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

    private static func fileSymbol(for path: String) -> String {
        switch (path as NSString).pathExtension.lowercased() {
        case "swift": "swift"
        case "ts", "tsx", "js", "jsx", "mjs": "curlybraces"
        case "json", "toml", "yaml", "yml": "doc.badge.gearshape"
        case "md": "doc.richtext"
        case "png", "jpg", "jpeg", "gif", "webp", "heic": "photo"
        default: "doc.text"
        }
    }

    private static func isImageFilename(_ path: String) -> Bool {
        ["png", "jpg", "jpeg", "gif", "webp", "heic", "bmp", "tiff"].contains((path as NSString).pathExtension.lowercased())
    }

    private static func displayLabel(for opt: RemoteAI.ModelOption) -> String {
        let raw = opt.label.trimmingCharacters(in: .whitespacesAndNewlines)
        return (!raw.isEmpty && raw != opt.id) ? raw : ConversationModel.prettyModelName(opt.id)
    }

    private static func fallbackModels(for agent: AgentKind) -> [DisplayModelOption] {
        switch agent {
        case .claude:
            return [
                .init(engine: "claude", id: "claude-opus-5-5", displayName: "Opus 5.5", badge: nil, description: "", efforts: ["low", "medium", "high", "xhigh", "max"], defaultEffort: "high"),
                .init(engine: "claude", id: "claude-sonnet-5-5", displayName: "Sonnet 5.5", badge: nil, description: "", efforts: ["low", "medium", "high", "xhigh", "max"], defaultEffort: "high"),
                .init(engine: "claude", id: "claude-fable-5-2", displayName: "Fable 5.2", badge: nil, description: "", efforts: ["low", "medium", "high", "xhigh", "max"], defaultEffort: "high"),
                .init(engine: "claude", id: "claude-haiku-5-5", displayName: "Haiku 5.5", badge: nil, description: "", efforts: ["low", "medium", "high", "xhigh", "max"], defaultEffort: "high"),
            ]
        case .codex:
            return [
                .init(engine: "codex", id: "gpt-5.4", displayName: "GPT-5.4", badge: nil, description: "", efforts: ["low", "medium", "high", "xhigh"], defaultEffort: "high"),
                .init(engine: "codex", id: "gpt-5.4-mini", displayName: "GPT-5.4 Mini", badge: nil, description: "", efforts: ["low", "medium", "high"], defaultEffort: "medium"),
            ]
        case .antigravity:
            return [
                .init(engine: "antigravity", id: "gemini-4-neon", displayName: "Gemini 4 Neon", badge: nil, description: "", efforts: ["low", "medium", "high", "xhigh"], defaultEffort: "high"),
                .init(engine: "antigravity", id: "claude-opus-5-5", displayName: "Claude Opus 5.5", badge: nil, description: "", efforts: ["low", "medium", "high"], defaultEffort: "high"),
            ]
        case .opencode, .omp, .pi, .devin, .hermes, .cursor, .grok, .gemini, .kimi, .terminal:
            return []
        }
    }

    private static func defaultEfforts(for agent: AgentKind, modelID: String) -> [String] {
        switch agent {
        case .claude, .codex:
            return ["low", "medium", "high", "xhigh", "max"]
        case .antigravity:
            let lower = modelID.lowercased()
            if lower.contains("orchestrator") || lower.hasSuffix("-low") || lower.hasSuffix("-medium") || lower.hasSuffix("-high") || lower.hasSuffix("-xhigh") {
                return []
            }
            return ["low", "medium", "high", "xhigh"]
        case .opencode, .omp, .pi, .devin, .hermes, .cursor, .grok, .gemini, .kimi:
            return ["low", "medium", "high"]
        case .terminal:
            return []
        }
    }

    private static func effortLabel(_ raw: String) -> String {
        switch raw.lowercased() {
        case "none": "Off"
        case "minimal": "Min"
        case "low": "Low"
        case "medium": "Med"
        case "high": "High"
        case "xhigh": "XHigh"
        case "max": "Max"
        default: raw.capitalized
        }
    }
}

// MARK: - Native UIKit Selectable Message Text (enables real iOS long-press drag selection & exact-substring Cite)

private struct ConversationPaneWidthKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

private extension EnvironmentValues {
    var conversationPaneWidth: CGFloat {
        get { self[ConversationPaneWidthKey.self] }
        set { self[ConversationPaneWidthKey.self] = newValue }
    }
}

private struct IOSSelectableTextView: UIViewRepresentable {
    @Environment(\.conversationPaneWidth) private var paneWidth
    let text: String
    let fontSize: CGFloat
    let theme: AppTheme
    var isMarkdown: Bool = false
    var isMonospaced: Bool = false
    var isMuted: Bool = false
    var fitContentWidth: Bool = false
    var wrapsLines: Bool = true
    var lineSpacing: CGFloat = 2.5
    var onCiteSelection: ((String) -> Void)? = nil

    fileprivate struct RenderKey: Equatable {
        let text: String
        let fontSize: CGFloat
        let isLight: Bool
        let isMarkdown: Bool
        let isMonospaced: Bool
        let isMuted: Bool
        let wrapsLines: Bool
        let lineSpacing: CGFloat
    }

    private var renderKey: RenderKey {
        RenderKey(
            text: text,
            fontSize: fontSize,
            isLight: theme.isLight,
            isMarkdown: isMarkdown,
            isMonospaced: isMonospaced,
            isMuted: isMuted,
            wrapsLines: wrapsLines,
            lineSpacing: lineSpacing
        )
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onCiteSelection: onCiteSelection)
    }

    func makeUIView(context: Context) -> UITextView {
        // TextKit 1, so the view lays text out exactly like `measure` below (TextKit 2 wraps a hair differently).
        let tv = UITextView(usingTextLayoutManager: false)
        tv.isEditable = false
        tv.isSelectable = true
        tv.isScrollEnabled = false
        tv.backgroundColor = .clear
        tv.textContainerInset = .zero
        tv.textContainer.lineFragmentPadding = 0
        tv.dataDetectorTypes = []
        tv.showsVerticalScrollIndicator = false
        tv.showsHorizontalScrollIndicator = false
        tv.adjustsFontForContentSizeCategory = false
        tv.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        tv.setContentHuggingPriority(fitContentWidth ? .required : .defaultLow, for: .horizontal)
        tv.setContentHuggingPriority(.required, for: .vertical)
        tv.setContentCompressionResistancePriority(.required, for: .vertical)
        tv.delegate = context.coordinator
        applyContent(to: tv, coordinator: context.coordinator)
        return tv
    }

    func updateUIView(_ uiView: UITextView, context: Context) {
        context.coordinator.onCiteSelection = onCiteSelection
        uiView.tintColor = UIColor(theme.swiftUIAccent)
        uiView.setContentHuggingPriority(fitContentWidth ? .required : .defaultLow, for: .horizontal)
        uiView.linkTextAttributes = [
            .foregroundColor: UIColor(theme.swiftUIAccent),
            .underlineStyle: NSUnderlineStyle.single.rawValue,
        ]
        if context.coordinator.lastRenderKey != renderKey {
            applyContent(to: uiView, coordinator: context.coordinator)
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize {
        let coordinator = context.coordinator
        if coordinator.lastRenderKey != renderKey {
            applyContent(to: uiView, coordinator: coordinator)
        }
        let attributed = uiView.attributedText ?? NSAttributedString()
        let minHeight = ceil(fontSize * 1.35)

        if !wrapsLines {
            uiView.textContainer.widthTracksTextView = false
            uiView.textContainer.size = CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            let used = coordinator.measure(attributed, key: renderKey, width: .greatestFiniteMagnitude)
            let minW = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 0
            return CGSize(width: max(ceil(used.width) + 2, minW), height: max(minHeight, ceil(used.height)))
        }

        uiView.textContainer.widthTracksTextView = true

        // SwiftUI's HStack probes child minimum width with `proposal.width == 0`. Returning screen-width here previously
        // collapsed horizontal flexibility to zero so short prompts could not shrink and narrow Canvas panes overflowed.
        if let proposedW = proposal.width, proposedW <= 1 {
            if fitContentWidth {
                let unwrapped = coordinator.measure(attributed, key: renderKey, width: .greatestFiniteMagnitude)
                let minBubbleTextW = max(1, min(ceil(unwrapped.width) + 2, 20))
                let wrappedMin = coordinator.measure(attributed, key: renderKey, width: max(minBubbleTextW, 20))
                return CGSize(width: minBubbleTextW, height: max(minHeight, ceil(wrappedMin.height) + 1))
            }
            return CGSize(width: 1, height: minHeight)
        }

        let fallbackMaxWidth = max(1, paneWidth - (fitContentWidth ? 84 : 48))
        let availableWidth: CGFloat
        if let w = proposal.width, w.isFinite, w > 1 {
            availableWidth = w
        } else {
            availableWidth = fallbackMaxWidth
        }

        let finalWidth: CGFloat
        if fitContentWidth {
            let unwrapped = coordinator.measure(attributed, key: renderKey, width: .greatestFiniteMagnitude)
            let naturalWidth = ceil(unwrapped.width) + 2
            if naturalWidth <= availableWidth {
                finalWidth = max(1, naturalWidth)
            } else {
                let wrappedAtAvailable = coordinator.measure(attributed, key: renderKey, width: availableWidth)
                finalWidth = max(1, min(availableWidth, ceil(wrappedAtAvailable.width) + 2))
            }
        } else {
            finalWidth = max(1, availableWidth)
        }

        // Measure vertical height AT the exact `finalWidth` (both TextKit layout manager and live UITextView)
        // so multi-line CJK, markdown, and narrow Canvas split bubbles grow cleanly with zero line clipping.
        let usedAtFinal = coordinator.measure(attributed, key: renderKey, width: finalWidth)
        let uiViewFit = uiView.sizeThatFits(CGSize(width: finalWidth, height: .greatestFiniteMagnitude))
        let finalHeight = max(minHeight, ceil(usedAtFinal.height) + 1, ceil(uiViewFit.height))
        return CGSize(width: finalWidth, height: finalHeight)
    }

    /// The size the text occupies when wrapped at `width` (TextKit 1, no padding or insets, like the view).
    static func measure(_ text: NSAttributedString, width: CGFloat) -> CGSize {
        guard text.length > 0 else { return .zero }
        let storage = NSTextStorage(attributedString: text)
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        layout.ensureLayout(for: container)
        return layout.usedRect(for: container).size
    }

    private func applyContent(to tv: UITextView, coordinator: Coordinator) {
        coordinator.lastRenderKey = renderKey
        let fgColor = UIColor(isMuted ? theme.swiftUIMuted : theme.swiftUIForeground)
        let para = NSMutableParagraphStyle()
        para.lineSpacing = lineSpacing
        para.lineBreakMode = wrapsLines ? .byWordWrapping : .byClipping

        if isMarkdown {
            tv.attributedText = Self.buildMarkdownAttributedString(
                text,
                fontSize: fontSize,
                foreground: fgColor,
                accent: UIColor(theme.swiftUIAccent),
                codeBg: UIColor(theme.swiftUIForeground.opacity(theme.isLight ? 0.08 : 0.13)),
                paragraphStyle: para
            )
        } else {
            let font = isMonospaced
                ? UIFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
                : UIFont.systemFont(ofSize: fontSize, weight: .regular)
            tv.attributedText = NSAttributedString(
                string: text,
                attributes: [
                    .font: font,
                    .foregroundColor: fgColor,
                    .paragraphStyle: para,
                ]
            )
        }
        tv.invalidateIntrinsicContentSize()
    }

    private static func buildMarkdownAttributedString(
        _ raw: String,
        fontSize: CGFloat,
        foreground: UIColor,
        accent: UIColor,
        codeBg: UIColor,
        paragraphStyle: NSParagraphStyle
    ) -> NSAttributedString {
        let baseFont = UIFont.systemFont(ofSize: fontSize, weight: .regular)
        let boldFont = UIFont.systemFont(ofSize: fontSize, weight: .semibold)
        let italicFont = UIFont.italicSystemFont(ofSize: fontSize)
        let boldItalicFont: UIFont = {
            if let desc = baseFont.fontDescriptor.withSymbolicTraits([.traitBold, .traitItalic]) {
                return UIFont(descriptor: desc, size: fontSize)
            }
            return boldFont
        }()
        let monoFont = UIFont.monospacedSystemFont(ofSize: max(10, fontSize - 1), weight: .regular)

        guard let parsed = try? AttributedString(
            markdown: raw,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible)
        ) else {
            return NSAttributedString(string: raw, attributes: [
                .font: baseFont,
                .foregroundColor: foreground,
                .paragraphStyle: paragraphStyle,
            ])
        }

        let result = NSMutableAttributedString()
        for run in parsed.runs {
            let slice = String(parsed[run.range].characters)
            let intent = run.inlinePresentationIntent ?? []
            var attrs: [NSAttributedString.Key: Any] = [
                .foregroundColor: foreground,
                .paragraphStyle: paragraphStyle,
            ]
            if intent.contains(.code) {
                attrs[.font] = monoFont
                attrs[.backgroundColor] = codeBg
            } else if intent.contains(.stronglyEmphasized) && intent.contains(.emphasized) {
                attrs[.font] = boldItalicFont
            } else if intent.contains(.stronglyEmphasized) {
                attrs[.font] = boldFont
            } else if intent.contains(.emphasized) {
                attrs[.font] = italicFont
            } else {
                attrs[.font] = baseFont
            }
            if intent.contains(.strikethrough) {
                attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            }
            if let link = run.link {
                attrs[.link] = link
                attrs[.foregroundColor] = accent
            }
            result.append(NSAttributedString(string: slice, attributes: attrs))
        }
        return result
    }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate {
        var onCiteSelection: ((String) -> Void)?
        fileprivate var lastRenderKey: RenderKey?
        private var measuredCache: [(key: RenderKey, width: CGFloat, size: CGSize)] = []

        init(onCiteSelection: ((String) -> Void)?) {
            self.onCiteSelection = onCiteSelection
        }

        /// SwiftUI probes multiple widths (0, .infinity, available, final) per layout pass: cache recent width pairs per key.
        fileprivate func measure(_ text: NSAttributedString, key: RenderKey, width: CGFloat) -> CGSize {
            if measuredCache.first?.key != key {
                measuredCache.removeAll(keepingCapacity: true)
            }
            if let hit = measuredCache.first(where: { entry in
                if !entry.width.isFinite && !width.isFinite { return true }
                return abs(entry.width - width) < 0.5
            }) {
                return hit.size
            }
            let size = IOSSelectableTextView.measure(text, width: width)
            if measuredCache.count >= 6 {
                measuredCache.removeFirst()
            }
            measuredCache.append((key, width, size))
            return size
        }

        func textView(
            _ textView: UITextView,
            editMenuForTextIn range: NSRange,
            suggestedActions: [UIMenuElement]
        ) -> UIMenu? {
            guard range.length > 0, let onCiteSelection else {
                return UIMenu(children: suggestedActions)
            }
            let ns = (textView.text ?? "") as NSString
            guard range.location + range.length <= ns.length else {
                return UIMenu(children: suggestedActions)
            }
            let selected = ns.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !selected.isEmpty else {
                return UIMenu(children: suggestedActions)
            }
            let citeAction = UIAction(
                title: String(appLocalized: "Cite"),
                image: UIImage(systemName: "quote.opening")
            ) { [weak textView] _ in
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                textView?.selectedRange = NSRange(location: 0, length: 0)
                textView?.resignFirstResponder()
                onCiteSelection(selected)
            }
            return UIMenu(children: [citeAction] + suggestedActions)
        }
    }
}

// MARK: - Timeline Rows (1:1 Mac TimelineViews)

private struct IOSTimelineEntryView: View, Equatable {
    let entry: TimelineEntry
    let theme: AppTheme
    let compact: Bool
    let fontSize: CGFloat
    let activeHighlight: IOSCitationHighlight?
    let onCite: (String) -> Void

    nonisolated static func == (lhs: IOSTimelineEntryView, rhs: IOSTimelineEntryView) -> Bool {
        lhs.entry == rhs.entry
            && lhs.theme.isLight == rhs.theme.isLight
            && lhs.compact == rhs.compact
            && lhs.fontSize == rhs.fontSize
            && lhs.activeHighlight == rhs.activeHighlight
    }

    var body: some View {
        let isHighlighted = activeHighlight != nil
        switch entry {
        case .message(let item):
            switch item.role {
            case .user:
                IOSUserBubble(text: item.text, pending: false, theme: theme, compact: compact, fontSize: fontSize, isHighlighted: isHighlighted, onCite: onCite)
            case .assistant:
                IOSAssistantMessage(text: item.text, theme: theme, fontSize: fontSize, isHighlighted: isHighlighted, onCite: onCite)
            case .thinking:
                IOSThinkingBlock(text: item.text, theme: theme, fontSize: fontSize, onCite: onCite)
            case .terminal:
                IOSTerminalBlock(title: item.title, text: item.text, theme: theme, fontSize: fontSize, isHighlighted: isHighlighted, onCite: onCite)
            case .tool:
                IOSToolGroup(items: [item], theme: theme, fontSize: fontSize)
            }
        case .tools(let items):
            IOSToolGroup(items: items, theme: theme, fontSize: fontSize)
        case .workLog, .plan:
            EmptyView()   // only the Mac's activity feed makes these (ConversationStyle)
        }
    }
}

private struct IOSUserBubble: View {
    let text: String
    let pending: Bool
    let theme: AppTheme
    var compact: Bool = false
    let fontSize: CGFloat
    let isHighlighted: Bool
    let onCite: ((String) -> Void)?
    @State private var copied = false
    @State private var pulseOpacity: Double = 0

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            Spacer(minLength: compact ? 20 : 44)
            VStack(alignment: .trailing, spacing: 4) {
                IOSSelectableTextView(
                    text: text,
                    fontSize: fontSize,
                    theme: theme,
                    isMarkdown: false,
                    isMonospaced: false,
                    isMuted: pending,
                    fitContentWidth: true,
                    lineSpacing: 2.5,
                    onCiteSelection: pending ? nil : onCite
                )
                .padding(.horizontal, 13)
                .padding(.vertical, 9)
                .fixedSize(horizontal: false, vertical: true)
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(theme.swiftUISurfaceElevated.opacity(pending ? 0.55 : 1.0))
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(Color.yellow.opacity(pulseOpacity))
                        )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(theme.swiftUIBorder.opacity(0.65), lineWidth: 0.7)
                )

                if pending {
                    Text("Sent, waiting for the agent…")
                        .font(.caption2)
                        .foregroundStyle(theme.swiftUIMuted)
                } else {
                    HStack(spacing: 10) {
                        Button {
                            UIPasteboard.general.string = text
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            copied = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                                    .font(.system(size: 10.5))
                                Text(copied ? "Copied" : "Copy")
                                    .font(.caption2)
                            }
                            .foregroundStyle(copied ? .green : theme.swiftUIMuted)
                        }
                        .buttonStyle(.plain)

                        if let onCite {
                            Button { onCite(text) } label: {
                                HStack(spacing: 3) {
                                    Image(systemName: "quote.opening")
                                        .font(.system(size: 10))
                                    Text("Cite")
                                        .font(.caption2)
                                }
                                .foregroundStyle(theme.swiftUIMuted)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.trailing, 4)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .onChange(of: isHighlighted) { _, hit in
            if hit { triggerHighlightPulse() }
        }
    }

    private func triggerHighlightPulse() {
        Task {
            withAnimation(.easeInOut(duration: 0.32)) { pulseOpacity = 0.40 }
            try? await Task.sleep(nanoseconds: 340_000_000)
            withAnimation(.easeInOut(duration: 0.28)) { pulseOpacity = 0.12 }
            try? await Task.sleep(nanoseconds: 300_000_000)
            withAnimation(.easeInOut(duration: 0.32)) { pulseOpacity = 0.38 }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            withAnimation(.easeOut(duration: 0.45)) { pulseOpacity = 0 }
        }
    }
}

private struct IOSAssistantMessage: View {
    let text: String
    let theme: AppTheme
    let fontSize: CGFloat
    let isHighlighted: Bool
    let onCite: (String) -> Void
    @State private var copied = false
    @State private var pulseOpacity: Double = 0

    var body: some View {
        let blocks = IOSMarkdownCache.shared.blocks(for: text)
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                switch block {
                case .text(let s):
                    IOSSelectableTextView(
                        text: s,
                        fontSize: fontSize,
                        theme: theme,
                        isMarkdown: true,
                        isMonospaced: false,
                        isMuted: false,
                        fitContentWidth: false,
                        lineSpacing: 3,
                        onCiteSelection: onCite
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                case .code(let lang, let code):
                    IOSCodeCard(language: lang, code: code, theme: theme, fontSize: fontSize, onCite: onCite).keepsLeftToRight()
                }
            }

            HStack(spacing: 12) {
                Button {
                    UIPasteboard.general.string = text
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 11))
                        Text(copied ? "Copied" : "Copy")
                            .font(.caption2)
                    }
                    .foregroundStyle(copied ? .green : theme.swiftUIMuted)
                }
                .buttonStyle(.plain)

                Button {
                    onCite(text)
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "quote.opening")
                            .font(.system(size: 10.5))
                        Text("Cite")
                            .font(.caption2)
                    }
                    .foregroundStyle(theme.swiftUIMuted)
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 2)
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 3)
        .background(Color.yellow.opacity(pulseOpacity), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onChange(of: isHighlighted) { _, hit in
            if hit { triggerHighlightPulse() }
        }
    }

    private func triggerHighlightPulse() {
        Task {
            withAnimation(.easeInOut(duration: 0.32)) { pulseOpacity = 0.32 }
            try? await Task.sleep(nanoseconds: 340_000_000)
            withAnimation(.easeInOut(duration: 0.28)) { pulseOpacity = 0.08 }
            try? await Task.sleep(nanoseconds: 300_000_000)
            withAnimation(.easeInOut(duration: 0.32)) { pulseOpacity = 0.30 }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            withAnimation(.easeOut(duration: 0.45)) { pulseOpacity = 0 }
        }
    }
}

private struct IOSCodeCard: View {
    let language: String?
    let code: String
    let theme: AppTheme
    let fontSize: CGFloat
    let onCite: (String) -> Void
    @State private var copied = false

    var body: some View {
        let codeFontSize = max(10, fontSize - 2)
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(verbatim: language ?? "code")
                    .font(.system(size: max(10, fontSize - 3), weight: .medium, design: .monospaced))
                    .foregroundStyle(theme.swiftUIMuted)
                Spacer()
                Button {
                    onCite(code)
                } label: {
                    Image(systemName: "quote.opening")
                        .font(.system(size: 10.5))
                        .foregroundStyle(theme.swiftUIMuted)
                        .padding(.trailing, 8)
                }
                .buttonStyle(.plain)

                Button {
                    UIPasteboard.general.string = code
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 10.5))
                        Text(copied ? "Copied" : "Copy")
                            .font(.caption2)
                    }
                    .foregroundStyle(copied ? .green : theme.swiftUIMuted)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)

            theme.swiftUIBorder.opacity(0.6).frame(height: 0.5)

            ScrollView(.horizontal, showsIndicators: false) {
                IOSSelectableTextView(
                    text: code,
                    fontSize: codeFontSize,
                    theme: theme,
                    isMarkdown: false,
                    isMonospaced: true,
                    isMuted: false,
                    fitContentWidth: true,
                    wrapsLines: false,
                    lineSpacing: 2,
                    onCiteSelection: onCite
                )
                .padding(10)
            }
        }
        .background(theme.swiftUISurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 0.8))
    }
}

private struct IOSThinkingBlock: View {
    let text: String
    let theme: AppTheme
    let fontSize: CGFloat
    let onCite: (String) -> Void
    @State private var expanded = false

    var body: some View {
        let thoughtFont = max(10.5, fontSize - 1.5)
        VStack(alignment: .leading, spacing: 4) {
            Button {
                withAnimation(.easeInOut(duration: 0.14)) { expanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles").font(.system(size: 11)).foregroundStyle(theme.swiftUIMuted)
                    Text("Thought").font(.system(size: thoughtFont, weight: .medium)).foregroundStyle(theme.swiftUIMuted)
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(theme.swiftUIMuted.opacity(0.75))
                }
            }
            .buttonStyle(.plain)

            if expanded {
                IOSSelectableTextView(
                    text: text,
                    fontSize: thoughtFont,
                    theme: theme,
                    isMarkdown: false,
                    isMonospaced: false,
                    isMuted: true,
                    fitContentWidth: false,
                    lineSpacing: 2,
                    onCiteSelection: onCite
                )
                .padding(.leading, 12)
                .overlay(alignment: .leading) {
                    Rectangle().fill(theme.swiftUIBorder).frame(width: 1.5)
                }
                .padding(.leading, 4)
            }
        }
    }
}

private struct IOSToolGroup: View {
    let items: [TerminalSession.TranscriptItem]
    let theme: AppTheme
    let fontSize: CGFloat
    @State private var expanded = false

    var body: some View {
        let labelFont = max(10.5, fontSize - 1.5)
        VStack(alignment: .leading, spacing: 4) {
            Button {
                withAnimation(.easeInOut(duration: 0.14)) { expanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: groupSymbol)
                        .font(.system(size: 11))
                        .foregroundStyle(theme.swiftUIMuted)
                        .frame(width: 14)
                    Text(verbatim: summary)
                        .font(.system(size: labelFont, weight: .medium))
                        .foregroundStyle(theme.swiftUIMuted)
                        .lineLimit(1)
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(theme.swiftUIMuted.opacity(0.75))
                }
                .padding(.vertical, 2)
            }
            .buttonStyle(.plain)

            if expanded {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(items) { item in IOSToolStep(item: item, theme: theme, fontSize: fontSize) }
                }
                .padding(.leading, 12)
                .overlay(alignment: .leading) {
                    Rectangle().fill(theme.swiftUIBorder).frame(width: 1.5)
                }
                .padding(.leading, 6)
            }
        }
    }

    private var groupSymbol: String {
        let lower = (items.first?.title ?? "").lowercased()
        if lower.contains("read") || lower.contains("view") { return "doc.text" }
        if lower.contains("edit") || lower.contains("write") { return "pencil" }
        if lower.contains("bash") || lower.contains("run") || lower.contains("shell") { return "terminal" }
        if lower.contains("search") || lower.contains("grep") || lower.contains("glob") { return "magnifyingglass" }
        return "wrench.and.screwdriver"
    }

    private var summary: String {
        let names = items.compactMap(\.title)
        let unique = names.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        let label = unique.prefix(4).joined(separator: ", ")
        return items.count == 1
            ? "\(label.isEmpty ? "Tool" : label): \(items[0].text.prefix(70))"
            : String(appLocalized: "\(items.count) steps · \(label)")
    }
}

private struct IOSToolStep: View {
    let item: TerminalSession.TranscriptItem
    let theme: AppTheme
    let fontSize: CGFloat
    @State private var showDetail = false

    var body: some View {
        let stepFont = max(10, fontSize - 2.5)
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: item.title ?? "tool")
                    .font(.system(size: stepFont, weight: .semibold, design: .monospaced))
                    .foregroundStyle(theme.swiftUIForeground.opacity(0.88))
                Text(verbatim: item.text)
                    .font(.system(size: stepFont, design: .monospaced))
                    .foregroundStyle(theme.swiftUIMuted)
                    .lineLimit(showDetail ? nil : 2)
                    .textSelection(.enabled)
            }
            if let detail = item.detail, !detail.isEmpty {
                Button(showDetail ? "Hide output" : "Show output") { showDetail.toggle() }
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(theme.swiftUIAccent)
                if showDetail {
                    IOSSelectableTextView(
                        text: detail,
                        fontSize: max(9.5, fontSize - 3),
                        theme: theme,
                        isMarkdown: false,
                        isMonospaced: true,
                        isMuted: true,
                        fitContentWidth: false,
                        lineSpacing: 1.5
                    )
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(theme.swiftUISurface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
            }
        }
    }
}

private struct IOSTerminalBlock: View {
    let title: String?
    let text: String
    let theme: AppTheme
    let fontSize: CGFloat
    let isHighlighted: Bool
    let onCite: (String) -> Void
    @State private var pulseOpacity: Double = 0

    var body: some View {
        let termFont = max(10, fontSize - 2)
        VStack(alignment: .leading, spacing: 4) {
            if let title {
                HStack {
                    Text(verbatim: title)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(theme.swiftUIMuted)
                    Spacer()
                    Button { onCite(text) } label: {
                        Image(systemName: "quote.opening").font(.system(size: 10)).foregroundStyle(theme.swiftUIMuted)
                    }
                    .buttonStyle(.plain)
                }
            }
            IOSSelectableTextView(
                text: text,
                fontSize: termFont,
                theme: theme,
                isMarkdown: false,
                isMonospaced: true,
                isMuted: false,
                fitContentWidth: false,
                lineSpacing: 2,
                onCiteSelection: onCite
            )
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(theme.swiftUISurface)
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.yellow.opacity(pulseOpacity)))
        )
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 0.7))
        .onChange(of: isHighlighted) { _, hit in
            if hit {
                Task {
                    withAnimation(.easeInOut(duration: 0.32)) { pulseOpacity = 0.35 }
                    try? await Task.sleep(nanoseconds: 1_600_000_000)
                    withAnimation(.easeOut(duration: 0.45)) { pulseOpacity = 0 }
                }
            }
        }
    }
}

private struct IOSWorkingRow: View {
    let message: String?
    let since: Double?
    let theme: AppTheme

    var body: some View {
        HStack(spacing: 8) {
            TaoGeometricLoader(size: .small)
            Text(verbatim: message ?? String(appLocalized: "Working…"))
                .font(.subheadline)
                .foregroundStyle(theme.swiftUIMuted)
                .lineLimit(1)
            if let since, since > 0 {
                Text(Date(timeIntervalSince1970: since > 1e11 ? since / 1000 : since), style: .timer)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(theme.swiftUIMuted.opacity(0.8))
            }
        }
    }
}

// MARK: - Sheets: Model Picker, Citation Editor, Skill Quick Preview & Fullscreen Image Lightbox

/// 1:1 T3 Code Adaptive 3-Pane Model & Thinking Level Picker Sheet (`ProviderModelPicker.tsx`):
/// - Left `46 pt` vertical rail: `★` Favorites category tab at top + divider + provider logo tabs with
///   right-edge T3 primary blue indicator pill (`3×20 pt`) and dimmed unavailable provider indicators.
/// - Middle pane: Search input with blue focus underline + scrollable model rows with inline checkmark
///   and always-tappable `★`/`☆` favorite toggle (favorited models automatically sort at the top!).
/// - Independent Thinking Level / Reasoning section: docked as a right-hand `188 pt` column on iPad/wide
///   layouts or cleanly below the model list on compact iPhones (matching T3 Code `max-sm:` stacking).
private struct IOSModelPickerSheet: View {
    enum RailTab: Hashable {
        case favorites
        case provider(String)
    }

    struct VisibleRow: Identifiable {
        let section: IOSConversationView.ProviderSection
        let option: IOSConversationView.DisplayModelOption
        let isFavorite: Bool
        var id: String { option.compositeID }
    }

    let activeEngine: String
    let providerSections: [IOSConversationView.ProviderSection]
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
    let onSelect: (IOSConversationView.DisplayModelOption) -> Void
    let onSelectEffort: (String) -> Void
    let onCustomModel: (String, String) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var query = ""
    @State private var selectedTab: RailTab = .favorites
    @State private var didInitTab = false
    @FocusState private var searchFocused: Bool
    private var theme: AppTheme { TerminalSettings.shared.appTheme }

    private var t3PrimaryBlue: Color {
        theme.isLight
            ? Color(red: 0.153, green: 0.341, blue: 0.910)   // #2757E8
            : Color(red: 0.275, green: 0.451, blue: 1.0)     // #4673FF
    }

    private var t3AmberStar: Color {
        Color(red: 0.961, green: 0.620, blue: 0.043)         // #F59E0B
    }

    private var t3Divider: Color {
        theme.isLight ? Color.black.opacity(0.08) : Color.white.opacity(0.09)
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

    private var activeProviderSection: IOSConversationView.ProviderSection? {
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
            return matched.enumerated().sorted { lhs, rhs in
                if lhs.element.section.available != rhs.element.section.available { return lhs.element.section.available }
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
            return RemoteAI.prioritizeModelsWithFavorites(raw, isFavorite: \.isFavorite)
        }
    }

    private func isRowDisabled(_ row: VisibleRow) -> Bool {
        if !row.section.available { return true }
        let isOther = row.section.engine.caseInsensitiveCompare(activeEngine) != .orderedSame
        return isTurnRunning && isOther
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
            if horizontalSizeClass == .regular {
                // iPad / wide: exact side-by-side 3-pane T3 Code desktop layout
                HStack(spacing: 0) {
                    if !isSearching {
                        leftProviderRail
                            .frame(width: 48)
                        Rectangle().fill(t3Divider).frame(width: 1)
                    }
                    middleModelColumn
                    Rectangle().fill(t3Divider).frame(width: 1)
                    wideEffortColumn
                        .frame(width: 192)
                }
            } else {
                // iPhone / compact: exact T3 Code `max-sm:` stacked layout
                HStack(spacing: 0) {
                    if !isSearching {
                        leftProviderRail
                            .frame(width: 48)
                        Rectangle().fill(t3Divider).frame(width: 1)
                    }
                    middleModelColumn
                }
                .frame(maxHeight: .infinity)

                Rectangle().fill(t3Divider).frame(height: 1)
                compactEffortSection
            }

            Rectangle().fill(t3Divider).frame(height: 1)
            bottomFooter
        }
        .background(theme.swiftUIBackground.ignoresSafeArea())
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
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

    // MARK: Pane 1 — Left Vertical Favorites & Provider Rail

    private var leftProviderRail: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 6) {
                railButton(tab: .favorites, available: true) {
                    Image(systemName: "star.fill")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(selectedTab == .favorites ? theme.swiftUIForeground : theme.swiftUIForeground.opacity(0.72))
                }

                Rectangle()
                    .fill(t3Divider)
                    .frame(height: 1)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)

                ForEach(providerSections) { section in
                    railButton(tab: .provider(section.engine), available: section.available) {
                        ZStack(alignment: .topTrailing) {
                            AgentIconView(kind: section.kind, size: 20)
                                .opacity(section.available ? 1.0 : 0.40)
                            if !section.available {
                                Circle()
                                    .fill(Color.red.opacity(0.85))
                                    .frame(width: 6, height: 6)
                                    .offset(x: 3, y: -2)
                            }
                        }
                    }
                }
            }
            .padding(.vertical, 10)
            .padding(.horizontal, 4)
        }
        .background(theme.swiftUIForeground.opacity(theme.isLight ? 0.025 : 0.03))
    }

    private func railButton<Content: View>(
        tab: RailTab,
        available: Bool,
        @ViewBuilder icon: () -> Content
    ) -> some View {
        let isSelected = selectedTab == tab
        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            withAnimation(.easeOut(duration: 0.16)) {
                selectedTab = tab
            }
        } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.clear)
                icon()
            }
            .frame(width: 40, height: 40)
            .overlay(alignment: .trailing) {
                if isSelected {
                    Capsule()
                        .fill(t3PrimaryBlue)
                        .frame(width: 3, height: 22)
                        .offset(x: 2)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Pane 2 — Search Header & Scrollable Model List

    private var middleModelColumn: some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 14))
                        .foregroundStyle(theme.swiftUIMuted.opacity(0.7))
                    TextField(String(appLocalized: "Search models..."), text: $query)
                        .font(.system(size: 15))
                        .foregroundStyle(theme.swiftUIForeground)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($searchFocused)
                        .onSubmit {
                            if let first = visibleRows.first(where: { !isRowDisabled($0) }) {
                                onSelect(first.option)
                            } else if canSubmitCustomModel, !query.trimmingCharacters(in: .whitespaces).isEmpty {
                                onCustomModel(customTargetEngine, query)
                            }
                        }
                    if !query.isEmpty {
                        Button { query = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 15))
                                .foregroundStyle(theme.swiftUIMuted)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .frame(height: 40)
                Rectangle()
                    .fill(searchFocused ? t3PrimaryBlue : t3Divider)
                    .frame(height: searchFocused ? 1.5 : 1)
            }
            .padding(.horizontal, 12)
            .padding(.top, 6)

            if isTurnRunning && providerSections.count > 1 {
                HStack(spacing: 5) {
                    Image(systemName: "info.circle")
                        .font(.caption2)
                    Text(String(appLocalized: "A reply is being generated. Stop it before switching provider."))
                        .font(.caption2)
                        .lineLimit(1)
                }
                .foregroundStyle(theme.swiftUIMuted)
                .padding(.horizontal, 12)
                .padding(.top, 6)
            }

            if !isSearching, let sec = activeProviderSection, !sec.available {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .padding(.top, 2)
                    Text(verbatim: String(appLocalized: "\(sec.short): Unavailable. \(sec.unavailableReason ?? String(appLocalized: "\(sec.label) is not authenticated."))"))
                        .font(.caption)
                        .foregroundStyle(theme.swiftUIMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .padding(.horizontal, 10)
                .padding(.top, 8)
            }

            ScrollView(.vertical, showsIndicators: true) {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if visibleRows.isEmpty {
                        VStack(spacing: 6) {
                            Image(systemName: selectedTab == .favorites && !isSearching ? "star" : "magnifyingglass")
                                .font(.system(size: 22))
                                .foregroundStyle(theme.swiftUIMuted.opacity(0.6))
                            Text(selectedTab == .favorites && !isSearching
                                 ? String(appLocalized: "No favorite models yet")
                                 : String(appLocalized: "No matching models found"))
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(theme.swiftUIMuted)
                            if selectedTab == .favorites && !isSearching {
                                Text(String(appLocalized: "Star a model in the provider list on the left to favorite it"))
                                    .font(.caption)
                                    .foregroundStyle(theme.swiftUIMuted.opacity(0.75))
                                    .multilineTextAlignment(.center)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 42)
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
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                            }
                            iosModelRow(row)
                        }
                    }

                    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
                    let exactExists = visibleRows.contains { $0.option.id.caseInsensitiveCompare(trimmed) == .orderedSame }
                    if !trimmed.isEmpty && !exactExists && canSubmitCustomModel {
                        Rectangle().fill(t3Divider).frame(height: 1).padding(.vertical, 4)
                        Button { onCustomModel(customTargetEngine, trimmed) } label: {
                            Label("Switch to \"\(trimmed)\"", systemImage: "arrow.right.circle")
                                .font(.subheadline)
                                .foregroundStyle(theme.swiftUIForeground)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 8)
            }
        }
    }

    private func iosModelRow(_ row: VisibleRow) -> some View {
        let isOther = row.section.engine.caseInsensitiveCompare(activeEngine) != .orderedSame
        let isSelected = !isOther && (selectedModelID.map { $0.caseInsensitiveCompare(row.option.id) == .orderedSame } ?? false)
        let disabled = isRowDisabled(row)

        return HStack(spacing: 8) {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                onSelect(row.option)
            } label: {
                HStack(spacing: 10) {
                    AgentIconView(kind: row.section.kind, size: 17)
                    Text(verbatim: row.option.displayName)
                        .font(.system(size: 15, weight: isSelected ? .medium : .regular))
                        .foregroundStyle(theme.swiftUIForeground)
                        .lineLimit(1)
                    if isSelected {
                        Image(systemName: "checkmark")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(t3PrimaryBlue)
                    }
                    Spacer(minLength: 4)
                }
                .frame(minHeight: 40)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(disabled)

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                onToggleFavorite(row.section.engine, row.option.id)
            } label: {
                Image(systemName: row.isFavorite ? "star.fill" : "star")
                    .font(.system(size: 14))
                    .foregroundStyle(row.isFavorite ? t3AmberStar : theme.swiftUIMuted.opacity(0.5))
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(row.isFavorite ? String(appLocalized: "Unfavorite model") : String(appLocalized: "Favorite model"))
        }
        .padding(.horizontal, 8)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isSelected ? theme.swiftUIForeground.opacity(0.06) : Color.clear)
        )
        .opacity(disabled ? 0.42 : 1.0)
    }

    // MARK: Pane 3 — Independent Thinking Level / Reasoning Selector (Wide Right Column & Compact Stacked Section)

    private var wideEffortColumn: some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    Text(verbatim: RemoteAI.effortColumnTitle(for: activeEngine))
                        .font(.system(size: 13.5))
                        .foregroundStyle(theme.swiftUIMuted)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(verbatim: RemoteAI.shortModelName(selectedModelName))
                        .font(.system(size: 12))
                        .foregroundStyle(theme.swiftUIMuted.opacity(0.75))
                        .lineLimit(1)
                }
                .frame(height: 40)
                Rectangle().fill(t3Divider).frame(height: 1)
            }
            .padding(.horizontal, 12)
            .padding(.top, 6)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 2) {
                    if supportedEfforts.isEmpty {
                        Text(String(appLocalized: "No effort levels"))
                            .font(.subheadline)
                            .foregroundStyle(theme.swiftUIMuted)
                            .padding(.horizontal, 8)
                            .frame(height: 36, alignment: .leading)
                    } else {
                        ForEach(supportedEfforts, id: \.self) { level in
                            let selected = selectedEffort.caseInsensitiveCompare(level) == .orderedSame
                            let isDefault = !defaultEffortForSelectedModel.isEmpty
                                && defaultEffortForSelectedModel.caseInsensitiveCompare(level) == .orderedSame
                            Button {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                onSelectEffort(level)
                            } label: {
                                HStack(spacing: 6) {
                                    Text(verbatim: RemoteAI.effortDisplayLabel(level, for: activeEngine))
                                        .font(.system(size: 15))
                                        .foregroundStyle(theme.swiftUIForeground)
                                        .lineLimit(1)
                                    Spacer()
                                    if selected {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundStyle(t3PrimaryBlue)
                                    } else if isDefault {
                                        Text(String(appLocalized: "Default"))
                                            .font(.caption2)
                                            .foregroundStyle(theme.swiftUIMuted.opacity(0.7))
                                    }
                                }
                                .padding(.horizontal, 8)
                                .frame(height: 38)
                                .background(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(selected ? theme.swiftUIForeground.opacity(0.06) : Color.clear)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(8)
            }
        }
    }

    private var compactEffortSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(verbatim: RemoteAI.effortColumnTitle(for: activeEngine))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(theme.swiftUIMuted)
                Spacer()
                Text(verbatim: RemoteAI.shortModelName(selectedModelName))
                    .font(.system(size: 12))
                    .foregroundStyle(theme.swiftUIMuted.opacity(0.8))
                    .lineLimit(1)
            }

            if supportedEfforts.isEmpty {
                Text(String(appLocalized: "No effort levels"))
                    .font(.caption)
                    .foregroundStyle(theme.swiftUIMuted.opacity(0.8))
            } else {
                HStack(spacing: 6) {
                    ForEach(supportedEfforts, id: \.self) { level in
                        let selected = selectedEffort.caseInsensitiveCompare(level) == .orderedSame
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            onSelectEffort(level)
                        } label: {
                            HStack(spacing: 4) {
                                Text(verbatim: RemoteAI.effortDisplayLabel(level, for: activeEngine))
                                    .font(.system(size: 13, weight: selected ? .semibold : .regular))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                                if selected {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 11, weight: .bold))
                                }
                            }
                            .foregroundStyle(selected ? Color.white : theme.swiftUIForeground)
                            .frame(maxWidth: .infinity)
                            .frame(height: 34)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(selected ? t3PrimaryBlue : theme.swiftUISurfaceElevated)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(selected ? Color.clear : t3Divider, lineWidth: 0.8)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(theme.swiftUIForeground.opacity(theme.isLight ? 0.02 : 0.025))
    }

    // MARK: Bottom Docked Footer

    private var bottomFooter: some View {
        HStack(spacing: 12) {
            Button {
                showQuickKeys.toggle()
            } label: {
                Label(String(appLocalized: "Quick Keys"), systemImage: "keyboard")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(showQuickKeys ? t3PrimaryBlue : theme.swiftUIMuted)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(showQuickKeys ? t3PrimaryBlue.opacity(0.12) : theme.swiftUIForeground.opacity(0.05))
                    )
            }
            .buttonStyle(.plain)

            Button(action: onRefresh) {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 13.5))
                    .foregroundStyle(theme.swiftUIMuted)
                    .frame(width: 30, height: 30)
            }
            .buttonStyle(.plain)

            Spacer()

            Button {
                dismiss()
            } label: {
                Text(String(appLocalized: "Done"))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(t3PrimaryBlue)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(theme.swiftUISurfaceElevated.opacity(0.55))
    }
}

private struct IOSCitationCommentSheet: View {
    @State private var quoteText: String
    @State private var commentText: String
    let isEditing: Bool
    let onSave: (String, String) -> Void
    let onCancel: () -> Void
    private var theme: AppTheme { TerminalSettings.shared.appTheme }

    init(initialQuote: String, initialComment: String, isEditing: Bool, onSave: @escaping (String, String) -> Void, onCancel: @escaping () -> Void) {
        _quoteText = State(initialValue: initialQuote)
        _commentText = State(initialValue: initialComment)
        self.isEditing = isEditing
        self.onSave = onSave
        self.onCancel = onCancel
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Quoted text", systemImage: "quote.opening")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(theme.swiftUIMuted)
                    TextEditor(text: $quoteText)
                        .font(.caption)
                        .frame(height: 82)
                        .padding(6)
                        .scrollContentBackground(.hidden)
                        .background(theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 0.8))
                        .disabled(isEditing)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Annotation")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(theme.swiftUIMuted)
                    TextField("Add an optional annotation…", text: $commentText, axis: .vertical)
                        .font(.subheadline)
                        .lineLimit(3...6)
                        .padding(10)
                        .background(theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 0.8))
                }

                Spacer()
            }
            .padding(16)
            .background(theme.swiftUIBackground.ignoresSafeArea())
            .navigationTitle(isEditing ? "Edit annotation" : "Add Citation")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel", action: onCancel)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(isEditing ? "Save" : "Add Citation") {
                        onSave(quoteText, commentText)
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }
}

private struct IOSSkillQuickPreviewSheet: View {
    let name: String
    let description: String?
    let sourceLabel: String?
    let instructionsPath: String?
    let onViewInstructions: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    private var theme: AppTheme { TerminalSettings.shared.appTheme }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    Image(systemName: "wand.and.stars")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.purple)
                    Text(verbatim: name)
                        .font(.headline)
                        .foregroundStyle(theme.swiftUIForeground)
                    Spacer()
                    if let sourceLabel, !sourceLabel.isEmpty {
                        Text(verbatim: sourceLabel)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(theme.swiftUIMuted)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(theme.swiftUISurfaceElevated, in: Capsule())
                    }
                }

                Text(verbatim: (description?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                     ? description!
                     : String(appLocalized: "No description is available for this skill."))
                    .font(.subheadline)
                    .foregroundStyle(theme.swiftUIMuted)

                if let path = instructionsPath, !path.isEmpty {
                    Button {
                        onViewInstructions(path)
                    } label: {
                        Label("View instructions", systemImage: "doc.text")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(theme.swiftUIAccent)
                }

                Spacer()
            }
            .padding(18)
            .background(theme.swiftUIBackground.ignoresSafeArea())
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.height(260), .medium])
        .presentationDragIndicator(.visible)
    }
}

private struct IOSExpandedImageLightbox: View {
    let items: [(name: String, image: UIImage)]
    @State var currentIndex: Int
    let onClose: () -> Void
    @State private var scale: CGFloat = 1.0

    var body: some View {
        ZStack {
            Color.black.opacity(0.92)
                .ignoresSafeArea()
                .onTapGesture { onClose() }

            if !items.isEmpty {
                let idx = ((currentIndex % items.count) + items.count) % items.count
                let item = items[idx]
                VStack(spacing: 12) {
                    Image(uiImage: item.image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .scaleEffect(scale)
                        .gesture(
                            MagnificationGesture()
                                .onChanged { value in scale = max(1, min(4, value)) }
                        )
                        .onTapGesture(count: 2) {
                            withAnimation(.easeInOut(duration: 0.16)) { scale = scale > 1.2 ? 1.0 : 2.2 }
                        }
                        .padding(16)

                    Text(verbatim: items.count > 1 ? "\(item.name) (\(idx + 1)/\(items.count))" : item.name)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.85))
                }
            }

            VStack {
                HStack {
                    Spacer()
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 34, height: 34)
                            .background(Color.white.opacity(0.18), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .padding(16)
                }
                Spacer()
            }
        }
    }
}

// MARK: - Timeline scroll position & keyboard helpers

/// Position (in the timeline viewport) of the bottom sentinel; `greatestFiniteMagnitude` while it is not laid out.
private struct IOSTimelineBottomKey: PreferenceKey {
    static let defaultValue: CGFloat = .greatestFiniteMagnitude
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = min(value, nextValue()) }
}

/// Scroll measurements kept outside SwiftUI state so scrolling never re-renders the whole conversation view.
@MainActor
final class IOSTimelineScrollProbe {
    var viewportHeight: CGFloat = 0
    var bottomMinY: CGFloat = .greatestFiniteMagnitude
}

/// Holds the UIKit view behind a SwiftUI view so its live frame can be read on demand (keyboard overlap, tap zones).
@MainActor
final class IOSViewFrameProbe {
    weak var view: UIView?
}

/// A zero-cost background view that reports its UIKit view to `probe`. With `keepsKeyboard`, a tap inside it never
/// dismisses the keyboard (the composer card: its buttons and text field keep typing going).
struct IOSFrameProbeView: UIViewRepresentable {
    let probe: IOSViewFrameProbe
    var keepsKeyboard = false

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        probe.view = view
        if keepsKeyboard { KeyboardTapDismiss.keepKeyboardViews.add(view) }
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        probe.view = uiView
    }
}

/// "Tap anywhere to hide the keyboard": one window-level tap recognizer that never cancels or delays the tap itself.
/// It only acts while a text field or editable text view is typing (never a terminal or the remote desktop key catcher,
/// which own their keyboards), never inside a text input or a registered composer, and never while a sheet is shown.
@MainActor
enum KeyboardTapDismiss {
    static let keepKeyboardViews = NSHashTable<UIView>.weakObjects()

    static func install(on window: UIWindow) {
        guard !(window.gestureRecognizers ?? []).contains(where: { $0 is KeyboardTapDismissRecognizer }) else { return }
        window.addGestureRecognizer(KeyboardTapDismissRecognizer())
    }

    fileprivate static func isTypingTarget(_ responder: UIResponder?) -> Bool {
        if responder is UITextField { return true }
        // The remote desktop key catcher and the landscape desktop keyboard (custom `inputView`) own their keyboards.
        if responder is DesktopKeyInputView { return false }
        if let textView = responder as? UITextView { return textView.isEditable && textView.inputView == nil }
        return false
    }

    fileprivate static func shouldDismiss(for touch: UITouch, in window: UIWindow) -> Bool {
        guard isTypingTarget(FirstResponderFinder.current()) else { return false }
        if window.rootViewController?.presentedViewController != nil { return false }
        var node: UIView? = touch.view
        while let view = node {
            if isTypingTarget(view) { return false }
            node = view.superview
        }
        for view in keepKeyboardViews.allObjects where view.window === window && !view.isHiddenInHierarchy {
            if view.bounds.contains(touch.location(in: view)) { return false }
        }
        return true
    }
}

private final class KeyboardTapDismissRecognizer: UITapGestureRecognizer, UIGestureRecognizerDelegate {
    init() {
        super.init(target: nil, action: nil)
        addTarget(self, action: #selector(fired))
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        delegate = self
    }

    @objc private func fired() {
        guard state == .ended else { return }
        // `window.endEditing` alone leaves a SwiftUI vertical TextField focused: resign the responder itself.
        _ = FirstResponderFinder.current()?.resignFirstResponder()
        view?.window?.endEditing(true)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let window = view as? UIWindow else { return false }
        return KeyboardTapDismiss.shouldDismiss(for: touch, in: window)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

@MainActor
private enum FirstResponderFinder {
    static weak var found: UIResponder?

    static func current() -> UIResponder? {
        found = nil
        UIApplication.shared.sendAction(#selector(UIResponder.vibeCaptureFirstResponder(_:)), to: nil, from: nil, for: nil)
        return found
    }
}

extension UIResponder {
    @objc fileprivate func vibeCaptureFirstResponder(_ sender: Any?) {
        MainActor.assumeIsolated { FirstResponderFinder.found = self }
    }
}

private extension UIView {
    var isHiddenInHierarchy: Bool {
        var node: UIView? = self
        while let view = node {
            if view.isHidden || view.alpha < 0.01 { return true }
            node = view.superview
        }
        return false
    }
}

/// Installs `KeyboardTapDismiss` on the window this view lands in (placed once at the app root).
struct KeyboardTapDismissInstaller: UIViewRepresentable {
    final class InstallerView: UIView {
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let window { KeyboardTapDismiss.install(on: window) }
        }
    }

    func makeUIView(context: Context) -> InstallerView {
        let view = InstallerView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ uiView: InstallerView, context: Context) {}
}
