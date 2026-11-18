import Foundation
import Observation
import UIKit
import VibeTransport

/// What the remote desktop screen shows and does: starts and stops the stream with the app and the connection, owns the
/// picture, and turns gestures and keys into `RemoteDesktopSession` calls. The protocol lives in `RemoteDesktopSession`;
/// this decides what the app does around it.
@MainActor @Observable
final class RemoteDesktopModel {
    enum Mode: String { case touchpad, direct }

    /// What the overlay says. `.none` while frames flow.
    enum Notice: Equatable {
        case none
        case connecting
        case reconnecting
        /// Nothing arrived: almost always a missing Screen Recording or Accessibility permission on the computer.
        case nothingArrived
        /// The computer said it cannot share its screen; the text is the computer's own and shown as plain text.
        case computerRefused(String?)
    }

    private static let modeKey = "remoteDesktopMode"
    private static let controlKey = "remoteDesktopControlShortcuts"

    @ObservationIgnored let host: HostSession
    @ObservationIgnored private let desktop: RemoteDesktopSession
    @ObservationIgnored let renderer = DesktopRenderer()

    var mode: Mode { didSet { UserDefaults.standard.set(mode.rawValue, forKey: Self.modeKey) } }
    /// Copy and Paste send Ctrl instead of Cmd (a Windows or Linux computer).
    var controlShortcuts: Bool { didSet { UserDefaults.standard.set(controlShortcuts, forKey: Self.controlKey) } }
    private(set) var screen: RemoteDesktopSession.ScreenInfo?
    private(set) var monitors: [RemoteDesktopSession.Monitor] = []
    private(set) var activeMonitor: Int?
    private(set) var desktopState: RemoteDesktopSession.State = .idle
    /// Where the pointer is, percent of the screen. In touchpad mode this is what the cursor mark shows.
    private(set) var cursor = CGPoint(x: 50, y: 50)
    var keyboardVisible = false
    /// Modifiers armed for the next key (they clear after it). Order is the order the host receives.
    private(set) var armed: Set<RemoteDesktopSession.Modifier> = []
    /// Bumped to make the view re-fit the picture to the window.
    private(set) var fitRequest = 0

    @ObservationIgnored private var viewer: (width: Double, dpr: Double)?
    @ObservationIgnored private var visible = false
    @ObservationIgnored private var foreground = true

    var notice: Notice {
        if host.phase != .connected { return .reconnecting }
        switch desktopState {
        case .idle, .waitingForHost: return .connecting
        case .streaming: return .none
        case .unavailable(.noFrames): return .nothingArrived
        case .unavailable(.hostUnavailable): return .computerRefused(nil)
        case .unavailable(.captureFailed(let text)): return .computerRefused(text)
        }
    }

    init(host: HostSession) {
        self.host = host
        desktop = host.remoteDesktop
        mode = UserDefaults.standard.string(forKey: Self.modeKey).flatMap(Mode.init(rawValue:)) ?? .touchpad
        controlShortcuts = UserDefaults.standard.bool(forKey: Self.controlKey)
    }

    // MARK: lifecycle

    /// The screen is on display. Streaming starts as soon as the view's size is known.
    func appeared() {
        // Wired here, not in init: SwiftUI may build a view (and so a model) that is never shown, and it must not take over the session.
        desktop.onBatch = { [weak self] batch in self?.renderer.draw(batch) }
        desktop.onStateChange = { [weak self] state in self?.desktopState = state }
        desktop.onScreen = { [weak self] info in self?.screenChanged(info) }
        desktop.onReset = { [weak self] in
            guard let self, let screen = self.screen else { return }
            self.renderer.reset(width: screen.width, height: screen.height)
        }
        desktop.onMonitors = { [weak self] in
            guard let self else { return }
            self.monitors = self.desktop.monitors
            self.activeMonitor = self.desktop.activeMonitorIndex
        }
        visible = true
        UIApplication.shared.isIdleTimerDisabled = true
        startIfPossible()
    }

    func disappeared() {
        visible = false
        UIApplication.shared.isIdleTimerDisabled = false
        desktop.stop()
        desktop.onBatch = nil
        desktop.onStateChange = nil
        desktop.onScreen = nil
        desktop.onReset = nil
        desktop.onMonitors = nil
    }

    /// The view knows its width (points) and the screen scale; the host picks how sharp to encode from them.
    func viewportChanged(width: Double, dpr: Double) {
        guard width > 0 else { return }
        let first = viewer == nil
        viewer = (width, dpr)
        if first { startIfPossible() }
    }

    func zoomChanged(relativeZoom: Double) {
        guard let viewer, desktopState != .idle else { return }
        try? desktop.setViewport(zoom: relativeZoom, viewerWidth: viewer.width, dpr: viewer.dpr)
    }

    /// Background: stop streaming (the host sends nothing and frees its buffers). Foreground: start again.
    func appPhaseChanged(background: Bool) {
        foreground = !background
        if background { desktop.stop() } else if desktopState == .idle { startIfPossible() }
    }

    /// The connection came back (or went away): restart the stream on the new one, or let go of the old one.
    func connectionPhaseChanged() {
        if host.phase == .connected { startIfPossible() } else { desktop.connectionLost() }
    }

    func retry() { desktop.stop(); startIfPossible() }

    private func startIfPossible() {
        guard visible, foreground, host.phase == .connected, let viewer else { return }
        // A connection that is not admitted yet throws; the next phase change tries again.
        try? desktop.start(viewerWidth: viewer.width, dpr: viewer.dpr)
    }

    private func screenChanged(_ info: RemoteDesktopSession.ScreenInfo) {
        let same = screen.map { $0.width == info.width && $0.height == info.height } ?? false
        screen = info
        // The same size means the same screen: the full frame that follows a restart paints over it, with no black flash.
        if !same { renderer.reset(width: info.width, height: info.height) }
    }

    func selectMonitor(_ index: Int) {
        try? desktop.selectMonitor(index)
    }

    func fit() { fitRequest += 1 }

    /// A frame is on screen: let the host send the next one.
    func painted(_ timestamp: Double) { desktop.acknowledge(timestamp: timestamp) }

    // MARK: pointer (percent of the screen)

    func moveCursor(byPercent dx: Double, _ dy: Double) {
        setCursor(x: cursor.x + dx, y: cursor.y + dy)
    }

    func setCursor(x: Double, y: Double) {
        cursor = CGPoint(x: min(max(x, 0), 100), y: min(max(y, 0), 100))
        try? desktop.moveMouse(x: cursor.x, y: cursor.y)
    }

    func click(button: RemoteDesktopSession.Button = .left, double: Bool = false, at point: CGPoint? = nil) {
        if let point { cursor = clamped(point) }
        try? desktop.boostStream()
        try? desktop.click(x: cursor.x, y: cursor.y, button: button, double: double)
    }

    func beginDrag(at point: CGPoint? = nil) {
        if let point { cursor = clamped(point) }
        try? desktop.press(x: cursor.x, y: cursor.y)
    }

    func endDrag(at point: CGPoint? = nil) {
        if let point { cursor = clamped(point) }
        try? desktop.release(x: cursor.x, y: cursor.y)
    }

    func scroll(_ direction: RemoteDesktopSession.ScrollDirection, amount: Int) {
        try? desktop.scroll(direction, amount: amount)
    }

    /// A scroll acts where the pointer is: put it under the fingers (or where the cursor mark is) first, like the web client.
    func prepareScroll(at point: CGPoint? = nil) {
        try? desktop.boostStream()
        setCursor(x: Double(point?.x ?? cursor.x), y: Double(point?.y ?? cursor.y))
    }

    private func clamped(_ p: CGPoint) -> CGPoint { CGPoint(x: min(max(p.x, 0), 100), y: min(max(p.y, 0), 100)) }

    // MARK: keyboard

    func toggleArmed(_ modifier: RemoteDesktopSession.Modifier) {
        if armed.contains(modifier) { armed.remove(modifier) } else { armed.insert(modifier) }
    }

    private static let modifierOrder: [RemoteDesktopSession.Modifier] = [.control, .command, .alt, .shift]
    private var armedList: [RemoteDesktopSession.Modifier] { Self.modifierOrder.filter(armed.contains) }

    /// A named key (`enter`, `escape`, `up`, ...) with whatever modifiers are armed; the armed ones are then used up.
    func pressKey(_ name: String) {
        try? desktop.press(key: name, modifiers: armedList)
        armed = []
    }

    /// A shortcut with its own modifiers (Copy, Paste); armed modifiers are added.
    func shortcut(_ key: String, _ modifiers: [RemoteDesktopSession.Modifier]) {
        let all = Self.modifierOrder.filter { armed.contains($0) || modifiers.contains($0) }
        try? desktop.press(key: key, modifiers: all)
        armed = []
    }

    /// Text the keyboard committed. With a modifier armed, each character is a shortcut key (Ctrl + c); otherwise it is typed.
    func type(_ text: String) {
        if armed.isEmpty {
            try? desktop.typeText(text)
            return
        }
        guard let first = text.first else { return }
        pressKey(String(first))
        // The modifiers were used up by the first character; the rest is plain text.
        let rest = String(text.dropFirst())
        if !rest.isEmpty { try? desktop.typeText(rest) }
    }

    func backspace() { pressKey("backspace") }

    /// A key from a hardware keyboard with its own modifiers.
    func hardwareKey(_ name: String, modifiers: [RemoteDesktopSession.Modifier]) {
        try? desktop.press(key: name, modifiers: modifiers)
    }
}
