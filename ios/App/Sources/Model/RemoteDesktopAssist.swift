import Foundation
import VibeTransport

// What makes a large screen usable on a small one: small things are shown larger before they are clicked, the picture follows the
// place where somebody types, and a window of the computer can be asked for. The sizes and places are decided in `DesktopZoom`
// (VibeTransport, unit tested); `DesktopSurface` moves the picture.
extension RemoteDesktopModel {
    struct ZoomRequest: Equatable {
        enum Reason: Equatable {
            /// A click at `point` was held back, because this is there (nil when the computer does not know its size). Percent.
            case target(DesktopRect?, point: CGPoint)
            case typing(RemoteDesktopSession.TypingPlace)
            case typingEnded
            case window(DesktopRect)
        }
        var number: Int
        var reason: Reason
        var made = Date()
    }

    struct WindowList: Identifiable, Equatable {
        let id = UUID()
        var windows: [DesktopWindow]
        /// The project no window was found for, when that is why the list is open.
        var missing: String?
    }

    private static let zoomHintKey = "remoteDesktopZoomHints"
    private static let zoomHints = 3

    /// The computer's screen in points; close enough from a computer that does not say it itself.
    var computerSize: DesktopZoom.Size? {
        screen.map { $0.assist ?? DesktopZoom.Size(width: Double($0.originalWidth), height: Double($0.originalHeight)) }
    }

    func zoom(to reason: ZoomRequest.Reason) {
        zoomRequest = ZoomRequest(number: (zoomRequest?.number ?? 0) + 1, reason: reason)
    }

    // MARK: small targets

    func clickWithheld(_ click: RemoteDesktopSession.WithheldClick) {
        guard isStreaming else { return }
        zoom(to: .target(click.target, point: CGPoint(x: click.x, y: click.y)))
    }

    /// Said a few times, until it is known.
    func explainZoom() {
        let said = UserDefaults.standard.integer(forKey: Self.zoomHintKey)
        guard said < Self.zoomHints else { return }
        UserDefaults.standard.set(said + 1, forKey: Self.zoomHintKey)
        showNotice(String(appLocalized: "Too small to hit. Zoomed in, tap again."))
    }

    // MARK: typing

    /// A keyboard opened or closed.
    func typingChanged(_ typing: Bool) {
        guard isTyping != typing else { return }
        isTyping = typing
        if !typing { zoom(to: .typingEnded) }
        followTyping()
    }

    func followTyping() {
        typingFallback?.cancel()
        typingPlace = nil
        let wanted = isTyping && autoZoom
        if desktop.isOwner(self) { desktop.watchesTyping = wanted }
        guard wanted else { return }
        typingFallback = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard !Task.isCancelled, let self, self.typingPlace == nil else { return }
            self.followLastClick()
        }
    }

    func typingPlaceChanged(_ place: RemoteDesktopSession.TypingPlace?) {
        guard isTyping, autoZoom else { return }
        guard let place else {
            // Gone from a field the computer knew: what was clicked last is the best guess for where it went.
            if typingPlace != nil { typingPlace = nil; followLastClick() }
            return
        }
        typingPlace = place
        zoom(to: .typing(place))
    }

    /// Many apps do not say where one types in them. It is where the last click went, if there was one.
    private func followLastClick() {
        guard let lastClick, let size = computerSize else { return }
        let height = 18 / size.height * 100
        zoom(to: .typing(.init(field: -1, rect: DesktopRect(x: lastClick.x, y: lastClick.y - height / 2, width: 0, height: height), isCaret: false)))
    }

    // MARK: windows

    func openWindowList() {
        windowTask?.cancel()
        windowTask = Task { [weak self] in await self?.loadWindows(missing: nil) }
    }

    private func loadWindows(missing: String?) async {
        let windows = try? await desktop.windows()
        guard !Task.isCancelled else { return }
        if let windows, !windows.isEmpty { windowList = WindowList(windows: windows, missing: missing) } else {
            showNotice(String(appLocalized: "The computer did not say which windows are open."))
        }
    }

    func show(_ window: DesktopWindow) {
        windowTask?.cancel()
        windowTask = Task { [weak self] in await self?.bring(window) }
    }

    private func bring(_ window: DesktopWindow) async {
        let shown = try? await desktop.show(window)
        guard !Task.isCancelled else { return }
        guard let shown else { return showNotice(String(appLocalized: "The window did not come to the front.")) }
        guard shown.monitor != activeMonitor, monitors.contains(where: { $0.index == shown.monitor }) else { return zoom(to: .window(shown.rect)) }
        selectMonitor(shown.monitor)
        awaitedWindow = shown
    }

    func showAwaitedWindow() {
        guard let window = awaitedWindow else { return }
        awaitedWindow = nil
        if window.monitor == desktop.activeMonitorIndex { zoom(to: .window(window.rect)) }
    }

    /// Goes to the window of a project as soon as the screen shows; opens the list when there is none, or no telling which.
    /// - Parameter folders: where the session works, the most exact folder first.
    func goToWindow(of folders: [String]) {
        windowTask?.cancel()
        windowTask = Task { [weak self] in
            // Connecting can take a while. A computer that shows its screen and still does not offer it never will.
            var patience = 10
            for _ in 0..<150 {
                guard let self, !Task.isCancelled else { return }
                if self.isStreaming {
                    if self.screen?.assist != nil { break }
                    patience -= 1
                    if patience == 0 { return self.showNotice(String(appLocalized: "This computer cannot look for windows.")) }
                }
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
            guard let self, !Task.isCancelled, self.isStreaming, let windows = try? await self.desktop.windows(), !Task.isCancelled else { return }
            if let window = DesktopWindow.belonging(to: folders, in: windows).first { return await self.bring(window) }
            self.windowList = WindowList(windows: windows, missing: folders.last.map { ($0 as NSString).lastPathComponent })
        }
    }
}
