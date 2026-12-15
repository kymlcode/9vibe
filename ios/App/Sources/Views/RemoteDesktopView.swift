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
    /// When true (Canvas portrait Tabs mode), align the remote screen vertically to the device screen midpoint
    /// so stacked top navigation chrome never pushes the picture below vertical center.
    var centerVerticallyInScreen = false
    /// When true (iPhone Duo right-edge navigation rail), dock landscape Remote Desktop controls on the
    /// leading edge so they never collide with the app's right-edge navigation sidebar.
    var navigationRailOnTrailing = false
    /// When true (iPhone Duo inner screen half-folded portrait), splits upper half = live Mac screen and
    /// lower half = MacBook trackpad, shortcuts, and keyboard deck.
    var duoFlexLaptopMode = false
    /// Extra bottom padding inside the lower control deck to clear the floating bottom navigation bar.
    var bottomNavClearance: CGFloat = 0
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
    @State private var activeMenuSheet: VibeMenuSpec?
    @State private var mountToken = UUID()

    init(session: HostSession, model: RemoteDesktopModel? = nil, embedded: Bool = false, focused: Bool = true, hidden: Bool = false,
         centerVerticallyInScreen: Bool = false,
         navigationRailOnTrailing: Bool = false,
         duoFlexLaptopMode: Bool = false,
         bottomNavClearance: CGFloat = 0,
         computers: [HostProfile] = [],
         phaseForComputer: ((UUID) -> HostSession.Phase?)? = nil,
         onSelectComputer: ((HostProfile) -> Void)? = nil,
         externalImmersive: Binding<Bool>? = nil,
         onFocus: @escaping () -> Void = {}) {
        self.session = session
        self.embedded = embedded
        self.focused = focused
        self.hidden = hidden
        self.centerVerticallyInScreen = centerVerticallyInScreen
        self.navigationRailOnTrailing = navigationRailOnTrailing
        self.duoFlexLaptopMode = duoFlexLaptopMode
        self.bottomNavClearance = bottomNavClearance
        self.computers = computers
        self.phaseForComputer = phaseForComputer
        self.onSelectComputer = onSelectComputer
        self.externalImmersive = externalImmersive
        self.onFocus = onFocus
        _model = State(initialValue: model ?? RemoteDesktopModel(host: session))
    }

    /// Touches reach the computer only when the picture is showing and (in a block) the block is focused.
    private var controlling: Bool { model.isStreaming && !hidden && (!embedded || focused) }

    /// The control rail moves to the left of the picture whenever the app's navigation docks on the right: the hub
    /// says so, and on an iPhone Duo (whose navigation docks on the right in landscape) a canvas block does too.
    private var railOnLeading: Bool {
        navigationRailOnTrailing || DuoPostureManager.shared.layoutState(activeTabIsDesktop: true).isNavTrailing
    }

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
            let global = geo.frame(in: .global)
            let topBarVisible = !landscape && !isImmersive
            let keyRowVisible = model.keyboardVisible && !landscape && !isImmersive
            let topBarAllowance: CGFloat = topBarVisible ? 46 : 0
            let keyRowAllowance: CGFloat = keyRowVisible ? 47 : 0
            let surfaceHeight = max(0, geo.size.height - topBarAllowance - keyRowAllowance)
            let surfaceMidY = global.minY + topBarAllowance + surfaceHeight * 0.5
            let rawYShift: CGFloat = (centerVerticallyInScreen && !landscape && !isImmersive && !model.keyboardVisible && surfaceHeight > 200 && global.height > 200)
                ? (UIScreen.main.bounds.midY - surfaceMidY)
                : 0
            let maxShift = max(0, (surfaceHeight - 160) * 0.5 - 10)
            let clampedYShift = min(max(rawYShift, -maxShift), maxShift)
            let useFlexLaptop = duoFlexLaptopMode && !landscape && !isImmersive

            // Explicit VStack (no `.safeAreaInset` or nested `GeometryReader` inside `GeometryReader`) guarantees
            // `DesktopSurface` and `noticeOverlay` always lay out to the full container bounds on cold-start attach.
            Group {
                if useFlexLaptop {
                    flexLaptopDesktopBody
                } else {
                    standardDesktopBody(
                        landscape: landscape,
                        topBarVisible: topBarVisible,
                        keyRowVisible: keyRowVisible,
                        sideWidth: sideWidth,
                        clampedYShift: clampedYShift
                    )
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .background(theme.swiftUIBackground.ignoresSafeArea())
            .overlay(alignment: .topTrailing) {
                if isImmersive {
                    immersiveRestoreButton(in: geo.size, landscape: landscape)
                        .transition(.scale(scale: 0.85).combined(with: .opacity))
                }
            }
            .animation(.spring(response: 0.32, dampingFraction: 0.86), value: sideKeyboardVisible)
            .animation(.spring(response: 0.30, dampingFraction: 0.86), value: isImmersive)
            .onAppear {
                isLandscapeViewport = landscape
                if (landscape || useFlexLaptop) && model.keyboardVisible { model.keyboardVisible = false }
            }
            .onChange(of: useFlexLaptop) { _, flex in
                if flex && model.keyboardVisible {
                    model.keyboardVisible = false
                }
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 220_000_000)
                    if isImmersive { model.fill() } else { model.fit() }
                }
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
        .sheet(item: $activeMenuSheet) { spec in
            VibeMenuSheet(spec: spec)
        }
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
                // The picture follows the place one types in by now: fitting would throw that away.
                if open && model.isTyping && model.autoZoom && model.isZoomedIn { return }
                if isImmersive { model.fill() } else { model.fit() }
            }
        }
        .onChange(of: anyKeyboardVisible) { _, open in model.typingChanged(open) }
        .onChange(of: model.windowList) { _, list in
            guard let list else { return }
            model.windowList = nil
            presentWindowList(list)
        }
        .onAppear {
            model.appeared(token: mountToken, hidden: hidden)
            model.renderer.markDirtyForReattach()
        }
        .onDisappear {
            setImmersive(false)
            model.disappeared(token: mountToken)
        }
        .onChange(of: session.phase) { _, _ in model.connectionPhaseChanged() }
        .onChange(of: session.isWarmingUp) { _, warming in
            if !warming { model.warmUpEnded() }
        }
        .onChange(of: scenePhase) { _, phase in
            model.sceneChanged(active: phase == .active)
            // Control Center and the app switcher only make the app inactive: the stream keeps running through them.
            if phase == .background { model.appPhaseChanged(background: true) } else if phase == .active { model.appPhaseChanged(background: false) }
        }
    }

    // MARK: desktop viewport layer

    @ViewBuilder
    private var flexLaptopDesktopBody: some View {
        DuoFlexSplitContainer(
            badgeTitle: session.profile.name,
            badgeSubtitle: model.qualityMode.rawValue.uppercased()
        ) {
            desktopScreenLayer(landscape: false, clampedYShift: 0, centerInWindow: false)
        } lower: {
            VStack(spacing: 0) {
                topBar(landscape: false, inFlexLaptop: true)
                if sideKeyboardVisible {
                    LandscapeDesktopKeyboardView(
                        model: model,
                        onClose: {
                            withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
                                sideKeyboardVisible = false
                            }
                        }
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    DuoFlexTrackpadDeck(
                        model: model,
                        controlling: controlling,
                        onToggleKeyboard: {
                            if embedded { onFocus() }
                            model.keyboardVisible = false
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                                sideKeyboardVisible.toggle()
                            }
                        },
                        keyboardActive: sideKeyboardVisible
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .padding(.bottom, bottomNavClearance)
            .background(theme.swiftUIBackground)
        }
    }

    @ViewBuilder
    private func standardDesktopBody(
        landscape: Bool,
        topBarVisible: Bool,
        keyRowVisible: Bool,
        sideWidth: CGFloat,
        clampedYShift: CGFloat
    ) -> some View {
        let shouldCenter = !landscape && !isImmersive && !model.keyboardVisible && (!embedded || centerVerticallyInScreen)
        VStack(spacing: 0) {
            if topBarVisible {
                topBar(landscape: false)
            }

            HStack(spacing: 0) {
                if landscape && !isImmersive && railOnLeading && !sideKeyboardVisible {
                    landscapeRightControlRail
                        .frame(width: 58)
                        .frame(maxHeight: .infinity)
                        .transition(.opacity)
                }

                desktopScreenLayer(
                    landscape: landscape,
                    clampedYShift: clampedYShift,
                    centerInWindow: shouldCenter
                )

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
                    } else if !railOnLeading {
                        landscapeRightControlRail
                            .frame(width: 58)
                            .frame(maxHeight: .infinity)
                            .transition(.opacity)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if keyRowVisible {
                keyRow
            }
        }
    }

    @ViewBuilder
    private func desktopScreenLayer(landscape: Bool, clampedYShift: CGFloat, centerInWindow: Bool) -> some View {
        ZStack {
            theme.swiftUIBackground
            DesktopSurface(
                model: model,
                canvasBackground: TerminalTheme.uiColor(theme.background),
                centerInWindowVertically: centerInWindow
            ).keepsLeftToRight()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea(isImmersive ? .all : [], edges: .all)
            // No touch reaches the picture until it is showing: a tap on a card or on a black screen must click nothing.
            .allowsHitTesting(controlling)
            .accessibilityIdentifier("desktop-surface")

            if model.showsStats && model.isStreaming {
                DesktopStatsReadout(stats: { model.stats() })
                    .padding(8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .allowsHitTesting(false)
            }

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
                Color.black.opacity(0.01).contentShape(Rectangle())     // swallows every touch behind the card
                noticeOverlay
                    .padding(.horizontal, 16)
                    .offset(y: clampedYShift)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                    .allowsHitTesting(true)
                    .transaction { $0.animation = nil }
            }
            if model.isMacInputBlockedByAccessibility && model.notice == .none && !isImmersive {
                VStack {
                    accessibilityPermissionBanner
                        .padding(.horizontal, 12)
                        .padding(.top, 8)
                    Spacer()
                }
                .zIndex(5)
            }
            if let notice = model.refusedKey { refusalToast(notice) }
            if let pause = model.videoPause, pause.reason != "user-stopped", model.notice == .none, model.isStreaming { imageModeHint(pause) }
            if !model.composing.isEmpty { composingPreview }
            if model.isZoomedIn && model.notice == .none && controlling { wholeScreenButton }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Back from an enlarged part to the whole screen in one tap.
    private var wholeScreenButton: some View {
        Button {
            if isImmersive { model.fill() } else { model.fit() }
        } label: {
            Image(systemName: "arrow.down.right.and.arrow.up.left.rectangle")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(theme.swiftUIForeground)
                .frame(width: 38, height: 38)
                .background(theme.swiftUISurfaceElevated.opacity(theme.isLight ? 0.88 : 0.72), in: Circle())
                .overlay(Circle().strokeBorder(theme.swiftUIBorder, lineWidth: 0.8))
        }
        .buttonStyle(.plain)
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        .accessibilityLabel("Whole screen")
        .accessibilityIdentifier("desktop-whole-screen")
    }

    private func presentWindowList(_ list: RemoteDesktopModel.WindowList) {
        let items = list.windows.map { window -> VibeMenuItem in
            let named = !window.title.isEmpty
            let app = window.isMinimized ? String(appLocalized: "\(window.app) · minimised") : window.app
            return VibeMenuItem(
                id: "desktop-window-\(window.id)",
                title: named ? window.title : window.app,
                subtitle: named ? app : (window.isMinimized ? String(appLocalized: "Minimised") : nil),
                symbol: window.isMinimized ? "menubar.dock.rectangle" : "macwindow"
            ) {
                model.show(window)
            }
        }
        activeMenuSheet = VibeMenuSpec(
            title: String(appLocalized: "Windows"),
            symbol: "macwindow.on.rectangle",
            accessibilityID: "desktop-windows-sheet",
            sections: [VibeMenuSection(title: list.missing.map { String(appLocalized: "No window shows “\($0)”") }, items: items)]
        )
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
                Button {
                    presentComputerPicker(onSelectComputer: onSelectComputer)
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
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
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
        .padding(.leading, navigationRailOnTrailing ? 6 : 0)
        .padding(.trailing, navigationRailOnTrailing ? 0 : 6)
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

    private func topBar(landscape: Bool, inFlexLaptop: Bool = false) -> some View {
        HStack(spacing: 5) {
            if !embedded {
                barButton("xmark", label: "Close", id: "desktop-close") { dismiss() }
            }
            if hasComputerSwitcher, let onSelectComputer {
                Button {
                    presentComputerPicker(onSelectComputer: onSelectComputer)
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
                .buttonStyle(.plain)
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
                if landscape || inFlexLaptop {
                    if model.keyboardVisible {
                        model.keyboardVisible = false
                    } else {
                        withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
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
        .background(theme.swiftUISurface, ignoresSafeAreaEdges: .top)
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

    /// The computer's video stopped and image tiles show instead: slower, and without the help for small targets and windows.
    private func imageModeHint(_ pause: RemoteDesktopSession.VideoPause) -> some View {
        Label(pause.retryIn == nil ? String(appLocalized: "Image mode") : String(appLocalized: "Image mode · video comes back by itself"),
              systemImage: "photo")
            .font(.caption.weight(.medium))
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(.thinMaterial, in: Capsule())
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .allowsHitTesting(false)
            .accessibilityIdentifier("desktop-image-mode")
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
        case .ultra: String(appLocalized: "Ultra HD")
        case .high: String(appLocalized: "HD")
        case .standard: String(appLocalized: "Standard")
        case .smooth: String(appLocalized: "Smooth")
        }
    }

    private func tierCompactBadge(_ tier: RemoteDesktopSession.QualityTier) -> String {
        switch tier {
        case .ultra: String(appLocalized: "UHD")
        case .high: String(appLocalized: "HD")
        case .standard: String(appLocalized: "SD")
        case .smooth: String(appLocalized: "Low")
        }
    }

    private func presentComputerPicker(onSelectComputer: @escaping (HostProfile) -> Void) {
        let items = computers.map { profile in
            let phase = phaseForComputer?(profile.id) ?? (profile.id == session.profile.id ? session.phase : nil)
            return VibeMenuItem(
                id: "desktop-computer-\(profile.id.uuidString)",
                title: profile.name,
                symbol: "desktopcomputer",
                tint: dotColor(for: phase),
                isSelected: profile.id == session.profile.id
            ) {
                onSelectComputer(profile)
            }
        }
        activeMenuSheet = VibeMenuSpec(
            title: String(appLocalized: "Switch computer"),
            symbol: "desktopcomputer",
            accessibilityID: "desktop-computer-picker-sheet",
            sections: [VibeMenuSection(items: items)]
        )
    }

    private func qualityMenu(compact: Bool) -> some View {
        let activeName = tierShortTitle(model.activeQualityTier)
        let compactBadge = tierCompactBadge(model.activeQualityTier)
        let autoLabel = String(appLocalized: "Auto (\(activeName))")
        return Button {
            activeMenuSheet = VibeMenuSpec(
                title: String(appLocalized: "Clarity"),
                symbol: "sparkles.tv",
                accessibilityID: "desktop-quality-sheet",
                sections: [
                    VibeMenuSection(items: [
                        qualityMenuItem(.auto, title: autoLabel, symbol: "wand.and.stars"),
                        qualityMenuItem(.ultra, title: String(appLocalized: "Ultra HD"), symbol: "4k.tv"),
                        qualityMenuItem(.high, title: String(appLocalized: "HD"), symbol: "tv"),
                        qualityMenuItem(.standard, title: String(appLocalized: "Standard"), symbol: "rectangle.on.rectangle"),
                        qualityMenuItem(.smooth, title: String(appLocalized: "Smooth"), symbol: "bolt")
                    ]),
                    VibeMenuSection(items: [
                        VibeMenuItem(
                            id: "desktop-stats",
                            title: String(appLocalized: "Show frame rate and delay"),
                            symbol: "gauge.with.dots.needle.67percent",
                            isSelected: model.showsStats,
                            accessibilityID: "desktop-stats"
                        ) {
                            model.showsStats.toggle()
                        }
                    ])
                ]
            )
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
                    Text(verbatim: model.qualityMode == .auto ? "\(String(appLocalized: "Auto"))·\(activeName)" : activeName)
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
        .buttonStyle(.plain)
        .accessibilityLabel("Clarity")
        .accessibilityIdentifier("desktop-quality")
    }

    private func qualityMenuItem(_ mode: RemoteDesktopSession.QualityMode, title: String, symbol: String) -> VibeMenuItem {
        VibeMenuItem(
            id: "desktop-quality-\(mode.rawValue)",
            title: title,
            symbol: symbol,
            isSelected: model.qualityMode == mode,
            accessibilityID: "desktop-quality-\(mode.rawValue)"
        ) {
            model.selectQuality(mode)
        }
    }

    private var moreMenu: some View {
        Button {
            var sections: [VibeMenuSection] = []
            if model.monitors.count > 1 {
                let monitorItems = model.monitors.map { monitor -> VibeMenuItem in
                    let baseName = monitor.name.isEmpty ? "#\(monitor.index + 1)" : monitor.name
                    let subtitle = monitor.width > 0 && monitor.height > 0 ? "\(monitor.width)×\(monitor.height)" : nil
                    return VibeMenuItem(
                        id: "desktop-monitor-\(monitor.index)",
                        title: baseName,
                        subtitle: subtitle,
                        symbol: "display",
                        isSelected: monitor.index == model.activeMonitor,
                        accessibilityID: "desktop-monitor-\(monitor.index)"
                    ) {
                        model.selectMonitor(monitor.index)
                    }
                }
                sections.append(VibeMenuSection(title: String(appLocalized: "Monitors"), items: monitorItems))
            }
            sections.append(VibeMenuSection(items: [
                VibeMenuItem(title: String(appLocalized: "Fit to window"), symbol: "viewfinder") {
                    model.fit()
                },
            ]))
            var view: [VibeMenuItem] = []
            if model.screen?.assist != nil {
                view.append(VibeMenuItem(
                    title: String(appLocalized: "Windows…"),
                    symbol: "macwindow.on.rectangle",
                    deferAction: true,
                    accessibilityID: "desktop-windows"
                ) {
                    model.openWindowList()
                })
            }
            view.append(VibeMenuItem(
                title: String(appLocalized: "Enlarge small targets and typing"),
                symbol: "plus.magnifyingglass",
                isSelected: model.autoZoom,
                accessibilityID: "desktop-auto-zoom"
            ) {
                model.autoZoom.toggle()
            })
            sections.append(VibeMenuSection(items: view))
            sections.append(VibeMenuSection(items: [
                VibeMenuItem(
                    title: String(appLocalized: "Select all & copy"),
                    symbol: "doc.on.doc",
                    accessibilityID: "desktop-select-all-copy"
                ) {
                    model.selectAllAndCopy()
                }
            ]))
            activeMenuSheet = VibeMenuSpec(
                title: String(appLocalized: "More actions"),
                symbol: model.monitors.count > 1 ? "display.2" : "ellipsis.circle",
                accessibilityID: "desktop-more-sheet",
                sections: sections
            )
        } label: {
            Image(systemName: model.monitors.count > 1 ? "display.2" : "ellipsis.circle")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(theme.swiftUIForeground.opacity(0.9))
                .frame(width: 30, height: 34)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("More")
        .accessibilityIdentifier("desktop-more")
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

    private var accessibilityPermissionBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "lock.shield.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.orange)
            Text("Mac Accessibility permission is off — mouse & keyboard control is blocked")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(theme.swiftUIForeground)
                .lineLimit(2)
            Spacer(minLength: 4)
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                model.requestMacAccessibility()
            } label: {
                Text("Open Mac Settings")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(theme.swiftUIAccent, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("desktop-open-mac-accessibility")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.45), lineWidth: 0.9)
        )
        .shadow(color: .black.opacity(0.22), radius: 10, y: 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("desktop-accessibility-banner")
    }

    @ViewBuilder
    private var noticeOverlay: some View {
        switch model.notice {
        case .none:
            EmptyView()
        case .connecting:
            minimalScreenLoading(
                initialText: "Connecting to the screen…",
                wakingText: "Waking remote display…",
                dimBackdrop: false
            )
        case .stillWaiting:
            minimalScreenLoading(
                initialText: "Waking remote display…",
                wakingText: nil,
                dimBackdrop: false
            )
        case .reconnecting:
            minimalScreenLoading(
                initialText: "Reconnecting smoothly…",
                wakingText: nil,
                dimBackdrop: true
            )
        case .nothingArrived:
            card(symbol: "lock.display", title: "Nothing arrived from the screen",
                 detail: "On the computer, allow Screen Recording and Accessibility for TAO (System Settings, Privacy & Security), then try again.",
                 retry: true)
        case .computerRefused(let text):
            card(symbol: "exclamationmark.triangle", title: "The computer can't share its screen",
                 detail: "Screen sharing may be off in TAO on the computer, or no display is available.", retry: true, extra: text)
        }
    }

    /// Minimal cardless remote-screen waiting state: single line of text + slim monochrome progress bar only.
    private func minimalScreenLoading(
        initialText: LocalizedStringKey,
        wakingText: LocalizedStringKey?,
        dimBackdrop: Bool
    ) -> some View {
        MinimalScreenLoadingOverlay(
            initialText: initialText,
            wakingText: wakingText,
            dimBackdrop: dimBackdrop
        )
    }

    private func card(symbol: String?, title: LocalizedStringKey, detail: LocalizedStringKey?, retry: Bool, extra: String? = nil) -> some View {
        VStack(spacing: 12) {
            VStack(spacing: 10) {
                if let symbol { Image(systemName: symbol).font(.system(size: 38)).foregroundStyle(.secondary) } else { TaoGeometricLoader(size: .large) }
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

/// Cardless single-line + slim progress bar loading indicator for Remote Desktop connection & wake states.
private struct MinimalScreenLoadingOverlay: View {
    let initialText: LocalizedStringKey
    let wakingText: LocalizedStringKey?
    let dimBackdrop: Bool

    @State private var startedAt = Date()

    private var theme: AppTheme { TerminalSettings.shared.appTheme }

    private func baselineFraction(elapsed: TimeInterval) -> Double {
        let t = max(elapsed, 0)
        return min(0.88, 0.16 + 0.72 * (1 - exp(-t / 4.0)))
    }

    var body: some View {
        TimelineView(.periodic(from: startedAt, by: 0.9)) { context in
            let elapsed = max(0, context.date.timeIntervalSince(startedAt))
            let activeText = (wakingText != nil && elapsed >= 2.5) ? wakingText! : initialText

            ZStack {
                if dimBackdrop {
                    theme.swiftUIBackground.opacity(0.72)
                        .ignoresSafeArea(edges: .vertical)
                }
                VStack(spacing: 12) {
                    Text(activeText)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(theme.swiftUIForeground.opacity(0.86))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .contentTransition(.opacity)
                        .animation(.easeInOut(duration: 0.25), value: elapsed >= 2.5)

                    CalmProgressTrack(height: 2.5, baselineFraction: baselineFraction(elapsed: elapsed))
                        .frame(width: 156)
                }
                .padding(.horizontal, 24)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("desktop-status")
        }
        .onAppear { startedAt = Date() }
    }
}

/// What the stream does right now, updated once a second.
private struct DesktopStatsReadout: View {
    let stats: () -> StreamStats?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            if let s = stats() {
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: s.rateText)
                    if let delay = s.delayMs { Text("Delay \(delay) ms") }
                    switch s.direct {
                    case .sameNetwork?: Text("Direct, same network")
                    case .internet?: Text("Direct, over the internet")
                    case nil: Text("Through the relay")
                    }
                    Text(verbatim: s.pictureText).opacity(0.75)
                }
                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                .foregroundStyle(.white)
                .padding(.horizontal, 8).padding(.vertical, 5)
                .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("desktop-stats-readout")
            }
        }
    }
}
