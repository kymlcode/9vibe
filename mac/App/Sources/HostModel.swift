import AppKit
import MacCore
import Observation
import ServiceManagement
import SwiftUI

/// What the menu shows and what the app does with the host. One instance for the whole app, driven by a one-second poll of
/// the host's local API.
///
/// Two ways to have a host: the app starts one itself (and stops it when the app quits), or one is already running on
/// port 2308 (started in a terminal) and the app attaches to it and leaves it alone. Anything else on that port is a refusal:
/// the host's start path kills whatever listens there.
@MainActor
@Observable
final class HostModel {
    static let shared = HostModel()

    enum Phase: Equatable {
        case checking
        case stopped
        case starting
        /// `attached`: the host was started by something else; the app only watches and manages devices.
        case running(attached: Bool)
        case problem(String)
    }

    private(set) var phase: Phase = .checking
    private(set) var state: HostState?
    private(set) var pending: [PendingDevice] = []
    private(set) var approved: [ApprovedDevice] = []
    private(set) var refusal: StartRefusal?
    private(set) var node: NodeInstall?
    private(set) var hostRoot: String?
    private(set) var autoApprove = false
    private(set) var busyNewCode = false
    private(set) var codeError: String?
    private(set) var screenRecordingGranted = false
    private(set) var accessibilityGranted = false
    private(set) var launchAtLogin = false

    var startAtOpen: Bool {
        get { UserDefaults.standard.object(forKey: "startAtOpen") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "startAtOpen") }
    }

    var keepAlwaysRunning: Bool {
        get { UserDefaults.standard.object(forKey: "keepAlwaysRunning") as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: "keepAlwaysRunning")
            updateSleepAssertion()
        }
    }

    private let home = NSHomeDirectory()
    private let api = HostAPI()
    private let process: HostProcess
    private var poller: Task<Void, Never>?
    private var restartTask: Task<Void, Never>?
    private var approvalOpen = false
    private var exitedBy: Int32?
    private var started = false
    /// True whenever the user (or startAtOpen) wants the host running; cleared only on explicit Stop or Quit.
    private var desiredRunning = false
    private var consecutiveFailures = 0
    private var sleepActivity: NSObjectProtocol?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var distributedObservers: [NSObjectProtocol] = []
    private var lastTickDate = Date()

    var logURL: URL { process.logURL }

    private init() {
        process = HostProcess(logURL: URL(fileURLWithPath: "\(NSHomeDirectory())/.9vibe/logs/mac-app-host.log"))
        hostRoot = HostLocator.find(saved: UserDefaults.standard.string(forKey: "hostRoot"), home: home,
                                    bundledResources: Bundle.main.resourcePath)
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    // MARK: lifecycle

    func begin() {
        guard !started else { return }
        started = true
        refreshPermissions()
        installWakeObservers()
        node = NodeLocator.find(home: home, pathEnv: ProcessInfo.processInfo.environment["PATH"] ?? "")
        lastTickDate = Date()
        poller = Task { [weak self] in
            var first = true
            while !Task.isCancelled {
                guard let self else { return }
                let now = Date()
                let elapsed = now.timeIntervalSince(self.lastTickDate)
                self.lastTickDate = now
                if !first && elapsed > 10 {
                    // System woke from sleep/DarkWake: recover immediately without waiting for backoff.
                    self.handleSystemWake()
                }
                await self.tick(first: first)
                first = false
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    /// Called when the app quits: the host this app started goes with it (the terminal daemon, a separate process, stays).
    func shutdown() {
        desiredRunning = false
        restartTask?.cancel()
        restartTask = nil
        poller?.cancel()
        poller = nil
        removeWakeObservers()
        releaseSleepAssertion()
        if process.isRunning { process.stop() }
    }

    private func installWakeObservers() {
        let wsCenter = NSWorkspace.shared.notificationCenter
        let names: [Notification.Name] = [
            NSWorkspace.didWakeNotification,
            NSWorkspace.screensDidWakeNotification,
            NSWorkspace.sessionDidBecomeActiveNotification
        ]
        for name in names {
            let token = wsCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.handleSystemWake() }
            }
            workspaceObservers.append(token)
        }
        let distCenter = DistributedNotificationCenter.default()
        let unlockToken = distCenter.addObserver(
            forName: Notification.Name("com.apple.screenIsUnlocked"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.handleSystemWake() }
        }
        distributedObservers.append(unlockToken)
    }

    private func removeWakeObservers() {
        let wsCenter = NSWorkspace.shared.notificationCenter
        for token in workspaceObservers { wsCenter.removeObserver(token) }
        workspaceObservers.removeAll()
        let distCenter = DistributedNotificationCenter.default()
        for token in distributedObservers { distCenter.removeObserver(token) }
        distributedObservers.removeAll()
    }

    private func updateSleepAssertion() {
        let shouldHold = desiredRunning && keepAlwaysRunning
        if shouldHold && sleepActivity == nil {
            sleepActivity = ProcessInfo.processInfo.beginActivity(
                options: [.idleSystemSleepDisabled, .suddenTerminationDisabled, .automaticTerminationDisabled],
                reason: "Keep 9Vibe host permanently reachable from paired phones"
            )
        } else if !shouldHold {
            releaseSleepAssertion()
        }
    }

    private func releaseSleepAssertion() {
        if let activity = sleepActivity {
            ProcessInfo.processInfo.endActivity(activity)
            sleepActivity = nil
        }
    }

    private func handleSystemWake() {
        guard desiredRunning, keepAlwaysRunning else { return }
        consecutiveFailures = 0
        restartTask?.cancel()
        restartTask = nil
        updateSleepAssertion()
        Task { @MainActor [weak self] in
            guard let self, self.desiredRunning else { return }
            if await self.api.isHealthy() { return }
            if !self.process.isRunning { self.start() }
        }
    }

    private func scheduleAutoRestart(exitStatus: Int32?) {
        guard desiredRunning, keepAlwaysRunning else { return }
        restartTask?.cancel()
        let delays: [UInt64] = [2, 5, 10, 20, 30]
        let idx = min(consecutiveFailures, delays.count - 1)
        let waitSec = delays[idx]
        consecutiveFailures += 1
        if let status = exitStatus, status != 0 && status != 15 {
            phase = .starting
        }
        restartTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: waitSec * 1_000_000_000)
            guard let self, !Task.isCancelled, self.desiredRunning, self.keepAlwaysRunning else { return }
            self.restartTask = nil
            if await self.api.isHealthy() { return }
            if !self.process.isRunning { self.start() }
        }
    }

    // MARK: polling

    private func tick(first: Bool) async {
        refreshPermissions()
        let healthy = await api.isHealthy()
        if healthy {
            let attached = !process.isRunning
            if !attached { desiredRunning = true }
            consecutiveFailures = 0
            restartTask?.cancel()
            restartTask = nil
            updateSleepAssertion()
            if case .running(let a) = phase, a == attached {} else { phase = .running(attached: attached); refusal = nil }
            await refreshHostData()
            await offerApproval()
            return
        }
        state = nil; pending = []; approved = []
        if process.isRunning { phase = .starting; return }
        if desiredRunning && keepAlwaysRunning && refusal == nil {
            if restartTask == nil { scheduleAutoRestart(exitStatus: nil) }
            phase = .starting
            return
        }
        if case .problem = phase, !first { return }       // keep a failure on screen until the person acts
        phase = .stopped
        if first && startAtOpen { start() }
    }

    private func refreshHostData() async {
        if let s = try? await api.state() { state = s }
        if let p = try? await api.pending() { pending = p }
        if let a = try? await api.approved() { approved = a }
        if let on = try? await api.autoApprove() { autoApprove = on }
    }

    func refreshPermissions() {
        screenRecordingGranted = Permissions.screenRecordingGranted
        accessibilityGranted = Permissions.accessibilityGranted
    }

    // MARK: start / stop

    func start() {
        desiredRunning = true
        restartTask?.cancel()
        restartTask = nil
        updateSleepAssertion()
        node = NodeLocator.find(home: home, pathEnv: ProcessInfo.processInfo.environment["PATH"] ?? "")
        let listening = PortProbe.isListening(port: HostEnvironment.port)
        Task {
            let healthy = listening ? await api.isHealthy() : false
            if let why = HostPreflight.check(node: node, root: hostRoot, home: home, portListening: listening, hostHealthy: healthy) {
                refusal = why
                desiredRunning = false
                releaseSleepAssertion()
                phase = .stopped
                return
            }
            refusal = nil
            if healthy { return }                       // a host is already there: the poll attaches to it
            guard let node, let hostRoot else { return }
            let env = HostEnvironment.make(base: ProcessInfo.processInfo.environment, home: home)
            do {
                phase = .starting
                try process.start(node: node, root: hostRoot, environment: env) { [weak self] status in
                    Task { @MainActor in self?.hostExited(status) }
                }
            } catch {
                phase = .problem("Could not start the host: \(error)")
                scheduleAutoRestart(exitStatus: nil)
            }
        }
    }

    private func hostExited(_ status: Int32) {
        exitedBy = status
        if !desiredRunning {
            phase = .stopped
            return
        }
        if keepAlwaysRunning {
            scheduleAutoRestart(exitStatus: status)
            return
        }
        if case .stopped = phase { return }
        if status != 0 && status != 15 { phase = .problem("The host stopped (exit code \(status)). See the log.") } else { phase = .stopped }
    }

    func stop() {
        desiredRunning = false
        restartTask?.cancel()
        restartTask = nil
        releaseSleepAssertion()
        if case .running(let attached) = phase, attached { return }
        phase = .stopped
        Task.detached { [process] in process.stop() }
    }

    // MARK: choosing the host folder

    func chooseHostFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.message = String(localized: "Choose the 9Vibe folder (the one that contains \"host\")")
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard HostLocator.isHostRoot(url.path) else {
            refusal = .hostFolderMissing
            return
        }
        UserDefaults.standard.set(url.path, forKey: "hostRoot")
        hostRoot = url.path
        refusal = nil
    }

    // MARK: pairing and devices

    func newCode() {
        busyNewCode = true
        codeError = nil
        Task {
            defer { busyNewCode = false }
            do { _ = try await api.newOneTimeKey(); await refreshHostData() } catch { codeError = String(localized: "Could not make a new code. Is the computer online?") }
        }
    }

    func remove(_ device: ApprovedDevice) {
        Task { try? await api.remove(deviceId: device.deviceId); await refreshHostData() }
    }

    /// A phone is asking to come in. Always a deliberate answer: Deny is the default button and nothing is approved by timing out.
    private func offerApproval() async {
        guard !approvalOpen, let first = pending.first else { return }
        approvalOpen = true
        defer { approvalOpen = false }
        let alert = NSAlert()
        alert.messageText = String(localized: "Let this device control your Mac?")
        let code = String(first.deviceId.prefix(12))
        let ip = first.ip ?? String(localized: "unknown address")
        alert.informativeText = String(localized: "Device \(code) at \(ip) is asking to connect. It will be able to use your terminal, files and screen. Allow it only if you just added this Mac on your own phone, and the code matches what the phone shows.")
        alert.alertStyle = .warning
        alert.addButton(withTitle: String(localized: "Deny"))
        alert.addButton(withTitle: String(localized: "Allow"))
        NSApp.activate(ignoringOtherApps: true)
        let allow = alert.runModal() == .alertSecondButtonReturn
        if allow { try? await api.approve(socketId: first.socketId) } else { try? await api.reject(socketId: first.socketId) }
        await refreshHostData()
    }

    // MARK: login item

    func setLaunchAtLogin(_ on: Bool) {
        do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } } catch {}
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    // MARK: derived

    var menuSymbol: String {
        switch phase {
        case .running: return pending.isEmpty ? "display" : "exclamationmark.circle.fill"
        case .starting, .checking: return "ellipsis.circle"
        case .stopped: return "display.slash"
        case .problem: return "exclamationmark.triangle"
        }
    }

    var codeText: String? { state?.activeCode()?.code }
    var codeExpires: Date? { state?.activeCode()?.expires }
    var qrURL: String? { (state?.activeCode() != nil) ? state?.qrUrl : nil }
}
