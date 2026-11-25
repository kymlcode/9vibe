import SwiftUI
import VibeTransport

/// The computer's screen: the picture, a small toolbar (pointer mode, monitor, fit, keyboard) and, when the keyboard is
/// up, a row of the keys a phone keyboard lacks. Shown in a workspace block (`embedded`), or full screen with a close button.
///
/// In a block it controls the computer only while the block is focused: until then a touch only focuses the block, so a
/// finger meant for the workspace (a scroll, a drag) never clicks or moves anything on the computer.
struct RemoteDesktopView: View {
    let session: HostSession
    var embedded = false
    var focused = true
    /// Hidden behind a maximised block or minimised in window mode: pauses streaming until visible again.
    var hidden = false
    /// Optional multi-computer switcher shown in the standalone Remote Desktop tab when more than one computer is saved.
    var computers: [HostProfile] = []
    var phaseForComputer: ((UUID) -> HostSession.Phase?)? = nil
    var onSelectComputer: ((HostProfile) -> Void)? = nil
    var externalImmersive: Binding<Bool>? = nil
    var onFocus: () -> Void = {}
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var model: RemoteDesktopModel
    /// In landscape orientation, the compact right-docked keyboard slides out from the trailing edge instead of
    /// letting the full-width iOS system keyboard cover the bottom 65% of the remote desktop screen.
    @State private var sideKeyboardVisible = false
    @State private var isLandscapeViewport = false
    @State private var localImmersive = false
    @State private var restoreDimmed = false
    @State private var restoreOffset: CGSize = .zero
    @GestureState private var restoreDrag: CGSize = .zero
    @State private var restoreDimTask: Task<Void, Never>?

    init(session: HostSession, model: RemoteDesktopModel? = nil, embedded: Bool = false, focused: Bool = true, hidden: Bool = false,
         computers: [HostProfile] = [],
         phaseForComputer: ((UUID) -> HostSession.Phase?)? = nil,
         onSelectComputer: ((HostProfile) -> Void)? = nil,
         externalImmersive: Binding<Bool>? = nil,
         onFocus: @escaping () -> Void = {}) {
        self.session = session
        self.embedded = embedded
        self.focused = focused
        self.hidden = hidden
        self.computers = computers
        self.phaseForComputer = phaseForComputer
        self.onSelectComputer = onSelectComputer
        self.externalImmersive = externalImmersive
        self.onFocus = onFocus
        _model = State(initialValue: model ?? RemoteDesktopModel(host: session))
    }

    /// Touches reach the computer only when the picture is showing and (in a block) the block is focused.
    private var controlling: Bool { model.isStreaming && !hidden && (!embedded || focused) }

    private var anyKeyboardVisible: Bool { model.keyboardVisible || sideKeyboardVisible }

    private var theme: AppTheme { TerminalSettings.shared.appTheme }

    private var isImmersive: Bool { externalImmersive?.wrappedValue ?? localImmersive }

    private func setImmersive(_ enabled: Bool) {
        guard isImmersive != enabled else { return }
        if enabled {
            model.keyboardVisible = false
            sideKeyboardVisible = false
            restoreOffset = .zero
            restoreDimmed = false
            scheduleRestoreDim()
        } else {
            restoreDimTask?.cancel()
            restoreDimTask = nil
            restoreDimmed = false
            restoreOffset = .zero
        }
        withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
            if let externalImmersive {
                externalImmersive.wrappedValue = enabled
            } else {
                localImmersive = enabled
            }
        }
        if enabled {
            model.fill()
        } else {
            model.fit()
        }
    }

    private func scheduleRestoreDim() {
        restoreDimTask?.cancel()
        restoreDimTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            guard !Task.isCancelled, isImmersive else { return }
            withAnimation(.easeOut(duration: 0.45)) {
                restoreDimmed = true
            }
        }
    }

    var body: some View {
        GeometryReader { geo in
            let landscape = geo.size.width > geo.size.height && geo.size.width >= 520
            let sideWidth = min(max(geo.size.width * 0.47, 352), 396)

            HStack(spacing: 0) {
                ZStack {
                    theme.swiftUIBackground.ignoresSafeArea()
                    DesktopSurface(model: model, canvasBackground: TerminalTheme.uiColor(theme.background))
                        .ignoresSafeArea(isImmersive ? .all : .container,
                                         edges: (landscape || isImmersive) ? .all : [.horizontal, .bottom])
                        // No touch reaches the picture until it is showing: a tap on a card or on a black screen must click nothing.
                        .allowsHitTesting(controlling)
                        .accessibilityIdentifier("desktop-surface")
                    if embedded && !focused && model.notice == .none {
                        Color.black.opacity(0.01).contentShape(Rectangle())
                            .onTapGesture { onFocus() }
                            .overlay(alignment: .bottom) {
                                Label("Tap to control", systemImage: "hand.tap")
                                    .font(.footnote.weight(.medium))
                                    .padding(.horizontal, 12).padding(.vertical, 6)
                                    .background(.thinMaterial, in: Capsule())
                                    .padding(.bottom, 12)
                                    .allowsHitTesting(false)
                            }
                            .accessibilityElement()
                            .accessibilityLabel("Tap to control")
                            .accessibilityAddTraits(.isButton)
                            .accessibilityIdentifier("desktop-focus")
                    }
                    if model.notice != .none {
                        Color.black.opacity(0.01).contentShape(Rectangle()).ignoresSafeArea()     // swallows every touch behind the card
                    }
                    noticeOverlay
                    if let notice = model.refusedKey { refusalToast(notice) }
                    if !model.composing.isEmpty { composingPreview }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if landscape && !isImmersive {
                    if sideKeyboardVisible {
                        LandscapeDesktopKeyboardView(
                            model: model,
                            onClose: {
                                withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
                                    sideKeyboardVisible = false
                                }
                            }
                        )
                        .frame(width: sideWidth)
                        .frame(maxHeight: .infinity)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                    } else {
                        landscapeRightControlRail
                            .frame(width: 58)
                            .frame(maxHeight: .infinity)
                            .transition(.opacity)
                    }
                }
            }
            .background(theme.swiftUIBackground.ignoresSafeArea())
            .overlay(alignment: .topTrailing) {
                if isImmersive {
                    immersiveRestoreButton(in: geo.size, landscape: landscape)
                        .transition(.scale(scale: 0.85).combined(with: .opacity))
                }
            }
            .animation(.spring(response: 0.32, dampingFraction: 0.86), value: sideKeyboardVisible)
            .animation(.spring(response: 0.30, dampingFraction: 0.86), value: isImmersive)
            // Portrait uses topBar; Landscape moves ALL controls to the symmetric right rail so the desktop fills
            // 100% of vertical screen height dead-centered between the left nav rail and right control rail!
            .safeAreaInset(edge: .top, spacing: 0) {
                if !landscape && !isImmersive {
                    topBar(landscape: false)
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { if model.keyboardVisible && !landscape && !isImmersive { keyRow } }
            .onAppear {
                isLandscapeViewport = landscape
                if landscape && model.keyboardVisible { model.keyboardVisible = false }
            }
            .onChange(of: landscape) { _, now in
                isLandscapeViewport = now
                restoreOffset = .zero
                if now && model.keyboardVisible {
                    model.keyboardVisible = false
                }
                if !now && sideKeyboardVisible {
                    sideKeyboardVisible = false
                }
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 240_000_000)
                    if isImmersive {
                        model.fill()
                    } else {
                        model.fit()
                    }
                }
            }
        }
        .statusBarHidden(isImmersive)
        .persistentSystemOverlays(isImmersive ? .hidden : .automatic)
        .environment(\.colorScheme, theme.isLight ? .light : .dark)
        // Focus moved to another block: the keyboard and any armed modifier go with it.
        .onChange(of: focused) { _, now in
            if !now {
                model.keyboardVisible = false
                sideKeyboardVisible = false
                setImmersive(false)
            }
        }
        .onChange(of: hidden) { _, now in
            if now {
                model.keyboardVisible = false
                sideKeyboardVisible = false
                setImmersive(false)
            }
            model.hiddenChanged(now)
        }
        .onChange(of: sideKeyboardVisible) { _, open in
            if !open { model.disarm(.keyboardHidden) }
            // Re-fit remote desktop cleanly to the updated left viewport width after the slide animation settles.
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 220_000_000)
                if isImmersive { model.fill() } else { model.fit() }
            }
        }
        .onAppear {
            model.appeared(hidden: hidden)
            model.renderer.markDirtyForReattach()
        }
        .onDisappear {
            setImmersive(false)
            model.disappeared()
        }
        .onChange(of: session.phase) { _, _ in model.connectionPhaseChanged() }
        .onChange(of: scenePhase) { _, phase in
            model.sceneChanged(active: phase == .active)
            // Control Center and the app switcher only make the app inactive: the stream keeps running through them.
            if phase == .background { model.appPhaseChanged(background: true) } else if phase == .active { model.appPhaseChanged(background: false) }
        }
    }

    // MARK: toolbar

    private var hasComputerSwitcher: Bool {
        computers.count > 1 && onSelectComputer != nil
    }

    private func dotColor(for phase: HostSession.Phase?) -> Color {
        switch phase {
        case .connected: Color(red: 0.22, green: 0.78, blue: 0.45)
        case .connecting, .awaitingApproval: theme.swiftUIAccent
        case .failed(.lost), .failed(.unreachable), .failed(.hostOffline), .failed(.timedOut): Color.orange.opacity(0.72)
        case .failed: Color(red: 0.88, green: 0.40, blue: 0.36)
        default: theme.swiftUIMuted.opacity(0.6)
        }
    }

    /// Symmetric right-side vertical control rail shown in landscape — matches the left navigation rail's
    /// Day/Night theme styling so portrait and landscape stay visually cohesive in both Light and Dark themes.
    private var landscapeRightControlRail: some View {
        VStack(spacing: 6) {
            if !embedded {
                railButton("xmark", label: "Close", id: "desktop-close") { dismiss() }
            }

            if hasComputerSwitcher, let onSelectComputer {
                Menu {
                    Section("Switch computer") {
                        ForEach(computers) { profile in
                            Button {
                                onSelectComputer(profile)
                            } label: {
                                if profile.id == session.profile.id {
                                    Label(profile.name, systemImage: "checkmark")
                                } else {
                                    Label(profile.name, systemImage: "desktopcomputer")
                                }
                            }
                        }
                    }
                } label: {
                    ZStack(alignment: .bottomTrailing) {
                        Image(systemName: "desktopcomputer")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(theme.swiftUIForeground)
                            .frame(width: 36, height: 36)
                        Circle()
                            .fill(dotColor(for: phaseForComputer?(session.profile.id) ?? session.phase))
                            .frame(width: 7, height: 7)
                            .offset(x: -4, y: -4)
                    }
                }
                .accessibilityLabel("Switch computer")
                .accessibilityIdentifier("desktop-computer-picker")
            }

            // Compact Touchpad <-> Direct mode toggle (uses unified "Direct" terminology with portrait!)
            Button {
                model.mode = (model.mode == .touchpad) ? .direct : .touchpad
            } label: {
                VStack(spacing: 1) {
                    Image(systemName: model.mode == .touchpad ? "cursorarrow.motionlines" : "hand.tap")
                        .font(.system(size: 14, weight: .semibold))
                    Text(model.mode == .touchpad ? "Pad" : "Direct")
                        .font(.system(size: 8.5, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
                .foregroundStyle(theme.swiftUIForeground)
                .frame(width: 36, height: 36)
                .background(theme.swiftUISurface, in: Circle())
                .overlay(Circle().strokeBorder(theme.swiftUIBorder, lineWidth: 0.8))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Pointer mode")
            .accessibilityIdentifier("desktop-mode")

            if !model.armed.isEmpty {
                Text(verbatim: model.armed.map { RemoteDesktopModel.symbol(for: $0) }.joined())
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 22)
                    .background(theme.swiftUIAccent, in: Capsule())
                    .accessibilityIdentifier("desktop-armed")
            }

            qualityMenu(compact: true)

            moreMenu
                .frame(width: 36, height: 34)

            railButton("arrow.up.left.and.arrow.down.right", label: "Maximise", id: "desktop-fit") {
                setImmersive(true)
            }

            railButton(anyKeyboardVisible ? "keyboard.chevron.compact.down" : "keyboard",
                       label: "Keyboard", id: "desktop-keyboard", active: anyKeyboardVisible) {
                if embedded { onFocus() }
                if model.keyboardVisible {
                    model.keyboardVisible = false
                } else {
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                        sideKeyboardVisible.toggle()
                    }
                }
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 9)
        .background(theme.swiftUISurfaceElevated.opacity(0.95), in: Capsule())
        .overlay(Capsule().strokeBorder(theme.swiftUIBorder, lineWidth: 1))
        .shadow(color: .black.opacity(theme.isLight ? 0.14 : 0.45), radius: 14, y: 5)
        .padding(.trailing, 6)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("desktop-landscape-right-rail")
    }

    private func railButton(_ symbol: String, label: LocalizedStringKey, id: String,
                            active: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15.5, weight: .medium))
                .foregroundStyle(active ? .white : theme.swiftUIForeground.opacity(0.9))
                .frame(width: 36, height: 36)
                .background(active ? theme.swiftUIAccent : Color.clear, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }

    private func topBar(landscape: Bool) -> some View {
        HStack(spacing: 5) {
            if !embedded {
                barButton("xmark", label: "Close", id: "desktop-close") { dismiss() }
            }
            if hasComputerSwitcher, let onSelectComputer {
                Menu {
                    Section("Switch computer") {
                        ForEach(computers) { profile in
                            Button {
                                onSelectComputer(profile)
                            } label: {
                                if profile.id == session.profile.id {
                                    Label(profile.name, systemImage: "checkmark")
                                } else {
                                    Label(profile.name, systemImage: "desktopcomputer")
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(dotColor(for: phaseForComputer?(session.profile.id) ?? session.phase))
                            .frame(width: 6, height: 6)
                        Text(verbatim: session.profile.name)
                            .font(.system(size: 12, weight: .semibold))
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                    }
                    .foregroundStyle(theme.swiftUIForeground)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(theme.swiftUISurfaceElevated, in: Capsule())
                    .overlay(Capsule().strokeBorder(theme.swiftUIBorder, lineWidth: 0.8))
                    .frame(maxWidth: 102, alignment: .leading)
                }
                .accessibilityLabel("Switch computer")
                .accessibilityIdentifier("desktop-computer-picker")
            } else if !embedded {
                Spacer(minLength: 4)
            }
            Picker("Pointer mode", selection: $model.mode) {
                Text("Touchpad").tag(RemoteDesktopModel.Mode.touchpad)
                Text("Direct").tag(RemoteDesktopModel.Mode.direct)
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: hasComputerSwitcher ? 132 : 170)
            .accessibilityIdentifier("desktop-mode")
            if !model.armed.isEmpty { armedBadge }
            Spacer(minLength: 2)
            qualityMenu(compact: false)
            moreMenu
            barButton("arrow.up.left.and.arrow.down.right", label: "Maximise", id: "desktop-fit") { setImmersive(true) }
            barButton(anyKeyboardVisible ? "keyboard.chevron.compact.down" : "keyboard",
                      label: "Keyboard", id: "desktop-keyboard", active: anyKeyboardVisible) {
                if embedded { onFocus() }                  // typing goes to the computer: this block takes the touches too
                if landscape {
                    if model.keyboardVisible {
                        model.keyboardVisible = false
                    } else {
                        withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                            sideKeyboardVisible.toggle()
                        }
                    }
                } else {
                    sideKeyboardVisible = false
                    model.keyboardVisible.toggle()
                }
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(theme.swiftUISurface)
        .overlay(alignment: .bottom) { theme.swiftUIBorder.frame(height: 0.5) }
    }

    /// Always visible while a modifier waits for the next key, whether or not the key row is showing.
    private var armedBadge: some View {
        Text(verbatim: model.armed.map { RemoteDesktopModel.symbol(for: $0) }.joined() + "…")
            .font(.system(size: 15, weight: .semibold))
            .padding(.horizontal, 9).padding(.vertical, 4)
            .background(Color.accentColor, in: Capsule())
            .accessibilityLabel("Modifier armed")
            .accessibilityIdentifier("desktop-armed")
    }

    /// The letters an input method is still composing ("ni hao"), above the keyboard, until a character is chosen.
    private var composingPreview: some View {
        VStack {
            Spacer()
            Text(verbatim: model.composing)
                .font(.title3.monospaced())
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(.thinMaterial, in: Capsule())
                .padding(.bottom, 64)
                .accessibilityIdentifier("desktop-composing")
            Spacer().frame(height: 0)
        }
        .allowsHitTesting(false)
    }

    private func refusalToast(_ text: String) -> some View {
        VStack {
            Spacer()
            Text(verbatim: text)
                .font(.footnote.weight(.medium))
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(.thinMaterial, in: Capsule())
                .padding(.bottom, 70)
        }
        .allowsHitTesting(false)
        .accessibilityIdentifier("desktop-refused")
    }

    private func barButton(_ symbol: String, label: LocalizedStringKey, id: String,
                           active: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15.5, weight: .medium))
                .foregroundStyle(active ? theme.swiftUIAccent : theme.swiftUIForeground.opacity(0.9))
                .frame(width: 30, height: 34)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }

    private func tierShortTitle(_ tier: RemoteDesktopSession.QualityTier) -> String {
        switch tier {
        case .ultra: String(localized: "Ultra HD")
        case .high: String(localized: "HD")
        case .standard: String(localized: "Standard")
        case .smooth: String(localized: "Smooth")
        }
    }

    private func tierCompactBadge(_ tier: RemoteDesktopSession.QualityTier) -> String {
        switch tier {
        case .ultra: String(localized: "UHD")
        case .high: String(localized: "HD")
        case .standard: String(localized: "SD")
        case .smooth: String(localized: "Low")
        }
    }

    private func qualityMenu(compact: Bool) -> some View {
        let activeName = tierShortTitle(model.activeQualityTier)
        let compactBadge = tierCompactBadge(model.activeQualityTier)
        let autoLabel = String(localized: "Auto (\(activeName))")
        return Menu {
            Section("Clarity") {
                qualityOption(.auto, title: autoLabel)
                qualityOption(.ultra, title: String(localized: "Ultra HD"))
                qualityOption(.high, title: String(localized: "HD"))
                qualityOption(.standard, title: String(localized: "Standard"))
                qualityOption(.smooth, title: String(localized: "Smooth"))
            }
        } label: {
            if compact {
                VStack(spacing: 1) {
                    Text(verbatim: compactBadge)
                        .font(.system(size: 10, weight: .bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    if model.qualityMode == .auto {
                        Text("Auto")
                            .font(.system(size: 7.5, weight: .semibold))
                            .foregroundStyle(theme.swiftUIAccent)
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, 2)
                .foregroundStyle(theme.swiftUIForeground)
                .frame(width: 36, height: 36)
                .background(theme.swiftUISurface, in: Circle())
                .overlay(Circle().strokeBorder(theme.swiftUIBorder, lineWidth: 0.8))
            } else {
                HStack(spacing: 3) {
                    Text(verbatim: model.qualityMode == .auto ? "\(String(localized: "Auto"))·\(activeName)" : activeName)
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(theme.swiftUIMuted)
                }
                .foregroundStyle(theme.swiftUIForeground)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(theme.swiftUISurfaceElevated, in: Capsule())
                .overlay(Capsule().strokeBorder(theme.swiftUIBorder, lineWidth: 0.8))
            }
        }
        .accessibilityLabel("Clarity")
        .accessibilityIdentifier("desktop-quality")
    }

    private func qualityOption(_ mode: RemoteDesktopSession.QualityMode, title: String) -> some View {
        Button {
            model.selectQuality(mode)
        } label: {
            if model.qualityMode == mode {
                Label(title, systemImage: "checkmark")
            } else {
                Text(verbatim: title)
            }
        }
        .accessibilityIdentifier("desktop-quality-\(mode.rawValue)")
    }

    private var moreMenu: some View {
        Menu {
            if model.monitors.count > 1 {
                Section("Monitors") {
                    ForEach(model.monitors) { monitor in
                        Button { model.selectMonitor(monitor.index) } label: {
                            let title = monitor.name.isEmpty ? "#\(monitor.index + 1)" : monitor.name
                            if monitor.index == model.activeMonitor { Label(title, systemImage: "checkmark") } else { Text(verbatim: title) }
                        }
                    }
                }
                Divider()
            }
            Button { model.fit() } label: {
                Label("Fit to window", systemImage: "viewfinder")
            }
            Button { model.selectAllAndCopy() } label: {
                Label("Select all & copy", systemImage: "doc.on.doc")
            }
            .accessibilityIdentifier("desktop-select-all-copy")
        } label: {
            Image(systemName: model.monitors.count > 1 ? "display.2" : "ellipsis.circle")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(theme.swiftUIForeground.opacity(0.9))
                .frame(width: 30, height: 34)
                .accessibilityLabel("More").accessibilityIdentifier("desktop-more")
        }
    }

    /// Minimal translucent floating restore button shown in immersive maximized mode (tappable to restore, draggable if needed).
    private func immersiveRestoreButton(in container: CGSize, landscape: Bool) -> some View {
        let minX = -(max(container.width - 68, 0))
        let maxY = max(container.height - 68, 0)
        let xOffset = clampedOffset(restoreOffset.width + restoreDrag.width, min: minX, max: 0)
        let yOffset = clampedOffset(restoreOffset.height + restoreDrag.height, min: 0, max: maxY)
        return Button {
            setImmersive(false)
        } label: {
            Image(systemName: "arrow.down.right.and.arrow.up.left")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(theme.swiftUIForeground)
                .frame(width: 38, height: 38)
                .background(theme.swiftUISurfaceElevated.opacity(theme.isLight ? 0.88 : 0.72), in: Circle())
                .overlay(Circle().strokeBorder(theme.swiftUIBorder, lineWidth: 1))
                .shadow(color: .black.opacity(theme.isLight ? 0.16 : 0.45), radius: 8, y: 2)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .opacity(restoreDimmed && restoreDrag == .zero ? 0.44 : 0.92)
        .offset(x: xOffset, y: yOffset)
        .highPriorityGesture(
            DragGesture(minimumDistance: 14)
                .updating($restoreDrag) { value, state, _ in
                    state = value.translation
                }
                .onChanged { _ in
                    if restoreDimmed {
                        withAnimation(.easeOut(duration: 0.15)) { restoreDimmed = false }
                    }
                }
                .onEnded { value in
                    restoreOffset = CGSize(
                        width: clampedOffset(restoreOffset.width + value.translation.width, min: minX, max: 0),
                        height: clampedOffset(restoreOffset.height + value.translation.height, min: 0, max: maxY)
                    )
                    scheduleRestoreDim()
                }
        )
        .padding(.top, landscape ? 10 : 6)
        .padding(.trailing, 12)
        .accessibilityLabel("Restore")
        .accessibilityIdentifier("desktop-restore")
    }

    private func clampedOffset(_ value: CGFloat, min lower: CGFloat, max upper: CGFloat) -> CGFloat {
        Swift.min(Swift.max(value, lower), upper)
    }

    // MARK: keys

    private var keyRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                key("Esc", "escape")
                key("Tab", "tab")
                modifier("Ctrl", .control)
                modifier("Cmd", .command)
                modifier("Opt", .alt)
                modifier("Shift", .shift)
                symbolKey("arrow.left", name: "left")
                symbolKey("arrow.up", name: "up")
                symbolKey("arrow.down", name: "down")
                symbolKey("arrow.right", name: "right")
                key("Enter", "enter")
                shortcut(Text("Copy") + Text(verbatim: model.controlShortcuts ? " ⌃C" : " ⌘C"), "c")
                shortcut(Text("Paste") + Text(verbatim: model.controlShortcuts ? " ⌃V" : " ⌘V"), "v")
                key("Del", "delete")
                key("Home", "home")
                key("End", "end")
                key("PgUp", "pageup")
                key("PgDn", "pagedown")
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
        }
        .background(theme.swiftUISurface)
        .overlay(alignment: .top) { theme.swiftUIBorder.frame(height: 0.5) }
        .accessibilityIdentifier("desktop-keys")
    }

    private func keyCap(_ content: some View, active: Bool = false) -> some View {
        content
            .font(.system(size: 14, weight: .medium))
            .padding(.horizontal, 11).frame(minWidth: 40, minHeight: 34)
            .background(active ? theme.swiftUIAccent : theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(active ? Color.clear : theme.swiftUIBorder, lineWidth: 0.8))
            .foregroundStyle(active ? .white : theme.swiftUIForeground)
    }

    private func key(_ title: String, _ name: String) -> some View {
        Button { model.pressKey(name) } label: { keyCap(Text(verbatim: title)) }
            .accessibilityIdentifier("key-\(name)")
    }

    private func symbolKey(_ symbol: String, name: String) -> some View {
        Button { model.pressKey(name) } label: { keyCap(Image(systemName: symbol)) }
            .accessibilityLabel(name)
            .accessibilityIdentifier("key-\(name)")
    }

    private func modifier(_ title: String, _ modifier: RemoteDesktopSession.Modifier) -> some View {
        let on = model.armed.contains(modifier)
        return Button { model.toggleArmed(modifier) } label: { keyCap(Text(verbatim: title), active: on) }
            .accessibilityAddTraits(on ? .isSelected : [])
            .accessibilityIdentifier("key-\(modifier.rawValue)")
    }

    private func shortcut(_ title: Text, _ letter: String) -> some View {
        Button { model.shortcut(letter, [model.controlShortcuts ? .control : .command]) } label: { keyCap(title) }
            .accessibilityIdentifier("key-copy-\(letter)")
    }

    // MARK: status

    @ViewBuilder
    private var noticeOverlay: some View {
        switch model.notice {
        case .none:
            EmptyView()
        case .connecting:
            loadingCard(kind: .screen, detailOverride: nil)
        case .stillWaiting:
            // Not a failure: no permission is claimed to be missing.
            loadingCard(kind: .screen,
                        detailOverride: "The computer may be slow, or 9Vibe on it may need Screen Recording and Accessibility permission (System Settings, Privacy & Security). Nothing has gone wrong yet.")
        case .reconnecting:
            loadingCard(kind: .reconnecting, detailOverride: nil)
        case .nothingArrived:
            card(symbol: "lock.display", title: "Nothing arrived from the screen",
                 detail: "On the computer, allow Screen Recording and Accessibility for 9Vibe (System Settings, Privacy & Security), then try again.",
                 retry: true)
        case .computerRefused(let text):
            card(symbol: "exclamationmark.triangle", title: "The computer can't share its screen",
                 detail: "Screen sharing may be off in 9Vibe on the computer, or no display is available.", retry: true, extra: text)
        }
    }

    /// Background-free pure pixel text + pixel progress bar (zero nested boxes or gray containers).
    private func loadingCard(kind: PatientLoadingView.Kind, detailOverride: LocalizedStringKey?) -> some View {
        PatientLoadingView(kind: kind, detailOverride: detailOverride)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("desktop-status")
            .padding(24)
    }

    private func card(symbol: String?, title: LocalizedStringKey, detail: LocalizedStringKey?, retry: Bool, extra: String? = nil) -> some View {
        VStack(spacing: 12) {
            VStack(spacing: 10) {
                if let symbol { Image(systemName: symbol).font(.system(size: 38)).foregroundStyle(.secondary) } else { ProgressView().controlSize(.large) }
                Text(title).font(.headline).multilineTextAlignment(.center)
                if let detail { Text(detail).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center) }
                if let extra, !extra.isEmpty { Text(verbatim: extra).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center) }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("desktop-status")
            if retry { Button("Try again") { model.retry() }.buttonStyle(.borderedProminent).accessibilityIdentifier("desktop-retry") }
        }
        .padding(22)
        .frame(maxWidth: 380)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .padding(24)
    }
}
