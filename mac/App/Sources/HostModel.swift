import AppKit
import MacCore
import Network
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

    /// Shipped inside the app; nil in a build without it, and then the host looks in its checkout.
    private static let captureProgram: String? = {
        let file = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/desktop-stream").path
        return FileManager.default.isExecutableFile(atPath: file) ? file : nil
    }()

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
    private(set) var hostVersion: String?
    private(set) var pending: [PendingDevice] = []
    private(set) var approved: [ApprovedDevice] = []
    private(set) var rejected: [RejectedDevice] = []
    private(set) var connections: [ActiveConnection] = []
    private(set) var sessions: [HostSessionItem] = []
    private(set) var systemStats: SystemStats?
    private(set) var sleepInhibit: SleepInhibitState?
    private(set) var remoteEnabled = true
    private(set) var logs: [String] = []
    private(set) var quotaSnapshot: QuotaSnapshot?
    private(set) var quotaLoading = false
    private(set) var quotaError: String?
    private(set) var refusal: StartRefusal?
    private(set) var node: NodeInstall?
    private(set) var hostRoot: String?
    private(set) var autoApprove = false
    private(set) var busyNewCode = false
    private(set) var codeError: String?
    private(set) var screenRecordingGranted = false
    private(set) var accessibilityGranted = false
    private(set) var launchAtLogin = false
    private(set) var actionMessage: String?

    var startAtOpen: Bool {
        get { UserDefaults.standard.object(forKey: "startAtOpen") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "startAtOpen") }
    }

    var keepAlwaysRunning: Bool {
        get { UserDefaults.standard.object(forKey: "keepAlwaysRunning") as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: "keepAlwaysRunning")
            updateSleepAssertion()
            syncWatchdogAgent()
        }
    }

    private let home = NSHomeDirectory()
    private let api = HostAPI()
    private let process: HostProcess
    private let supervisor: LaunchAgentSupervisor
    private var poller: Task<Void, Never>?
    private var restartTask: Task<Void, Never>?
    private var pathMonitor: NWPathMonitor?
    private var lastPathSatisfied = true
    private var approvalOpen = false
    private var exitedBy: Int32?
    private var started = false
    /// True whenever the user (or startAtOpen/keepAlwaysRunning) wants the host running; cleared only on explicit Stop or Quit.
    private var desiredRunning = false
    /// True ONLY when the user explicitly clicked Stop or Quit.
    private var userExplicitlyStopped = false
    private(set) var consecutiveFailures = 0

    /// Not running and not about to: nothing happens until the person acts.
    var isStopped: Bool {
        switch phase {
        case .stopped, .problem: true
        case .checking, .starting, .running: false
        }
    }
    var isRunning: Bool {
        if case .running = phase { return true }
        return false
    }

    /// The host failed to start several times in a row: show the recovery card (copy log, open log, retry).
    var needsRecovery: Bool { consecutiveFailures >= 3 && !isRunning }

    /// The app's environment with the user's login-shell PATH merged in (a Dock/Finder launch has launchd's bare PATH, so
    /// the host would miss git, Homebrew and the agent CLIs). Reads the cache only (never blocks on the shell); the cache
    /// is refreshed in the background at launch and after each start.
    func loginShellEnvironment() -> [String: String] {
        let base = ProcessInfo.processInfo.environment
        refreshShellEnvironmentCache()
        guard let login = ShellEnvironment.cached(at: shellEnvCacheURL) else { return base }
        return ShellEnvironment.apply(login, to: base)
    }

    private var shellEnvCacheURL: URL { URL(fileURLWithPath: "\(home)/.9vibe/shell-env-cache.json") }

    func refreshShellEnvironmentCache() {
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        let cache = shellEnvCacheURL
        Task.detached(priority: .utility) {
            if let fresh = ShellEnvironment.capture(shell: shell) { ShellEnvironment.store(fresh, at: cache) }
        }
    }

    /// Copies the last part of the host log (for a bug report from the recovery card).
    func copyRecentLog() {
        let text = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(String(text.suffix(20_000)), forType: .string)
        flashAction(String(appLocalized: "Copied the host log"))
    }

    func retryAfterRecovery() {
        consecutiveFailures = 0
        start()
    }
    /// Consecutive 1-second poll ticks where our child PID is alive yet `/api/health` fails (catches hung/frozen Node processes).
    private var unhealthyRunningTicks = 0
    private var wasHealthyOnce = false
    /// Consecutive transient port-busy hits during a crash/restart race before surfacing a refusal banner.
    private var portBusyRetries = 0
    private var sleepActivity: NSObjectProtocol?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var distributedObservers: [NSObjectProtocol] = []
    private var lastTickDate = Date()
    private var slowPollCounter = 0
    private var lastSessionStatuses: [String: String] = [:]
    private var hasHydratedSessions = false
    private var actionMessageTask: Task<Void, Never>?

    var logURL: URL { process.logURL }

    private init() {
        process = HostProcess(logURL: URL(fileURLWithPath: "\(NSHomeDirectory())/.9vibe/logs/mac-app-host.log"))
        supervisor = LaunchAgentSupervisor(home: NSHomeDirectory())
        hostRoot = HostLocator.find(saved: UserDefaults.standard.string(forKey: "hostRoot"), home: home,
                                    bundledResources: Bundle.main.resourcePath)
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    // MARK: lifecycle

    func begin() {
        guard !started else { return }
        started = true
        userExplicitlyStopped = false
        if startAtOpen || keepAlwaysRunning {
            desiredRunning = true
        }
        refreshPermissions()
        MacNotificationManager.shared.installIfPossible()
        installWakeObservers()
        installNetworkMonitor()
        updateSleepAssertion()
        syncWatchdogAgent()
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
                await self.pauseBetweenTicks()
            }
        }
    }

    /// One second; while the host starts, only until it answers, so the window connects the moment it can.
    private func pauseBetweenTicks() async {
        guard phase == .starting else {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            return
        }
        let end = Date().addingTimeInterval(1)
        while Date() < end {
            try? await Task.sleep(nanoseconds: 100_000_000)
            if Task.isCancelled { return }
            if await api.isHealthy(timeout: 0.3) { return }
        }
    }

    /// Called when the app quits manually: disarms the crash-recovery LaunchAgent and stops the host this app started.
    func shutdown() {
        userExplicitlyStopped = true
        desiredRunning = false
        restartTask?.cancel()
        restartTask = nil
        poller?.cancel()
        poller = nil
        pathMonitor?.cancel()
        pathMonitor = nil
        removeWakeObservers()
        releaseSleepAssertion()
        supervisor.disable(markManualStop: true)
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

    private func installNetworkMonitor() {
        pathMonitor?.cancel()
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let satisfied = path.status == .satisfied
            Task { @MainActor [weak self] in
                guard let self else { return }
                let recovered = satisfied && !self.lastPathSatisfied
                self.lastPathSatisfied = satisfied
                if recovered {
                    self.handleSystemWake()
                }
            }
        }
        monitor.start(queue: DispatchQueue(label: "cc.9vibe.mac.netpath", qos: .utility))
        pathMonitor = monitor
    }

    private func syncWatchdogAgent() {
        guard keepAlwaysRunning, !userExplicitlyStopped else {
            supervisor.disable(markManualStop: userExplicitlyStopped)
            return
        }
        let bundlePath = Bundle.main.bundlePath
        guard bundlePath.hasSuffix(".app") else { return }
        try? supervisor.enable(appBundlePath: bundlePath)
    }

    private func updateSleepAssertion() {
        let shouldHold = desiredRunning && keepAlwaysRunning
        if shouldHold && sleepActivity == nil {
            sleepActivity = ProcessInfo.processInfo.beginActivity(
                options: [.idleSystemSleepDisabled, .userInitiated, .suddenTerminationDisabled, .automaticTerminationDisabled],
                reason: "Keep TAO host permanently reachable from paired phones"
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
            if !userExplicitlyStopped && (keepAlwaysRunning || !attached) {
                desiredRunning = true
            }
            wasHealthyOnce = true
            unhealthyRunningTicks = 0
            portBusyRetries = 0
            consecutiveFailures = 0
            restartTask?.cancel()
            restartTask = nil
            updateSleepAssertion()
            let wasRunning = isRunning
            if case .running(let a) = phase, a == attached {} else { phase = .running(attached: attached); refusal = nil }
            if !wasRunning {
                WorkbenchModel.shared.onHostBecameHealthy()
            }
            await refreshHostData()
            await offerApproval()
            return
        }
        state = nil; pending = []; approved = []; rejected = []; connections = []; sessions = []; systemStats = nil
        hasHydratedSessions = false; lastSessionStatuses = [:]
        if process.isRunning {
            phase = .starting
            if desiredRunning && keepAlwaysRunning {
                unhealthyRunningTicks += 1
                // Catch hung/deadlocked Node processes: allow 25s on cold boot, 15s if previously healthy.
                let hangLimit = wasHealthyOnce ? 15 : 25
                if unhealthyRunningTicks >= hangLimit {
                    unhealthyRunningTicks = 0
                    wasHealthyOnce = false
                    let proc = process
                    await Task.detached { _ = proc.stop(grace: 3) }.value
                    if desiredRunning && keepAlwaysRunning && !process.isRunning {
                        start()
                    }
                }
            }
            return
        }
        unhealthyRunningTicks = 0
        wasHealthyOnce = false
        // If a previous refusal was transient (e.g. port 2308 briefly busy while an old host exited), auto-recover once free!
        if case .portUsedByOtherProgram = refusal, desiredRunning, keepAlwaysRunning, !userExplicitlyStopped {
            if !PortProbe.isListening(port: HostEnvironment.port) {
                refusal = nil
                portBusyRetries = 0
                start()
                return
            }
        }
        // The app just opened: start at once. The pauses below are for a host that keeps dying.
        if first && desiredRunning && !userExplicitlyStopped {
            phase = .starting
            start()
            return
        }
        if desiredRunning && keepAlwaysRunning && !userExplicitlyStopped && refusal == nil {
            if restartTask == nil { scheduleAutoRestart(exitStatus: nil) }
            phase = .starting
            return
        }
        if case .problem = phase, !first { return }       // keep a failure on screen until the person acts
        phase = .stopped
        if first && startAtOpen && !userExplicitlyStopped { start() }
    }

    func refreshHostData(includeSlow: Bool = false) async {
        async let st = try? api.state()
        async let p = try? api.pending()
        async let a = try? api.approved()
        async let c = try? api.connections()
        async let s = try? api.sessions()

        let (stVal, pVal, aVal, cVal, sVal) = await (st, p, a, c, s)
        if let val = pVal { pending = val }
        if let val = aVal {
            let prevIds = Set(approved.map(\.deviceId))
            let nextIds = Set(val.map(\.deviceId))
            approved = val
            if prevIds != nextIds {
                WorkbenchModel.shared.onHostApprovedDevicesChanged()
            }
        }
        if let val = cVal { connections = val }
        if let val = sVal { applySessionsUpdate(val) }
        if let val = stVal { state = val }

        slowPollCounter += 1
        if includeSlow || slowPollCounter == 1 || slowPollCounter % 3 == 0 {
            async let rej = try? api.rejected()
            async let auto = try? api.autoApprove()
            async let rem = try? api.remoteEnabled()
            async let sleep = try? api.sleepInhibit()
            async let stats = try? api.systemStats()
            async let ver = try? api.version()

            if let val = await rej { rejected = val }
            if let val = await auto { autoApprove = val }
            if let val = await rem { remoteEnabled = val }
            if let val = await sleep { sleepInhibit = val }
            if let val = await stats { systemStats = val }
            if let val = await ver { hostVersion = val }
        }
    }

    private func applySessionsUpdate(_ next: [HostSessionItem]) {
        let shouldNotify = hasHydratedSessions
        hasHydratedSessions = true
        var nextMap: [String: String] = [:]
        for item in next {
            let cur = item.normalizedStatus
            nextMap[item.id] = cur
            if shouldNotify, let prev = lastSessionStatuses[item.id], prev != cur,
               !WorkbenchModel.shared.isViewingThisMac(terminalID: item.id) {
                MacNotificationManager.shared.notifyTransition(session: item, previous: prev, next: cur)
            }
        }
        lastSessionStatuses = nextMap
        sessions = next
    }

    func refreshLogs() async {
        if let lines = try? await api.logs(lines: 250) {
            logs = lines
        }
    }

    func clearLogs() {
        Task {
            try? await api.clearLogs()
            await refreshLogs()
            flashAction(String(appLocalized: "Logs cleared"))
        }
    }

    func refreshQuota() async {
        quotaLoading = true
        quotaError = nil
        defer { quotaLoading = false }
        do {
            let snap = try await api.quota()
            quotaSnapshot = snap
            if !snap.success {
                quotaError = snap.error ?? String(appLocalized: "Could not read AI quota.")
            }
        } catch HostAPIError.badStatus(404) {
            quotaError = String(appLocalized: "Restart the host to enable live AI quota tracking.")
        } catch {
            quotaError = String(appLocalized: "Could not reach the host for AI quota.")
        }
    }

    func flashAction(_ text: String) {
        actionMessage = text
        actionMessageTask?.cancel()
        actionMessageTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled else { return }
            self?.actionMessage = nil
        }
    }

    func restartOwnedHost() {
        if case .running(let attached) = phase, attached {
            flashAction(String(appLocalized: "Host was started in a terminal — restart it from that terminal."))
            return
        }
        Task {
            let proc = process
            if proc.isRunning {
                phase = .starting
                await Task.detached { _ = proc.stop(grace: 3) }.value
            }
            start()
        }
    }

    func refreshPermissions() {
        screenRecordingGranted = Permissions.screenRecordingGranted
        accessibilityGranted = Permissions.accessibilityGranted
    }

    // MARK: start / stop

    func start() {
        userExplicitlyStopped = false
        desiredRunning = true
        restartTask?.cancel()
        restartTask = nil
        updateSleepAssertion()
        syncWatchdogAgent()
        let launchEnv = loginShellEnvironment()
        node = NodeLocator.find(home: home, pathEnv: launchEnv["PATH"] ?? "")
        let listening = PortProbe.isListening(port: HostEnvironment.port)
        Task {
            let healthy = listening ? await api.isHealthy() : false
            if let why = HostPreflight.check(node: node, root: hostRoot, home: home, portListening: listening, hostHealthy: healthy) {
                // During a host crash/restart race, port 2308 may briefly linger for ~100ms-3s while the old server exits:
                // retry a few times before declaring portUsedByOtherProgram, and NEVER permanently abandon keepAlwaysRunning!
                if why == .portUsedByOtherProgram && keepAlwaysRunning && !userExplicitlyStopped {
                    portBusyRetries += 1
                    if portBusyRetries <= 3 {
                        phase = .starting
                        scheduleAutoRestart(exitStatus: nil)
                        return
                    }
                    refusal = why
                    phase = .stopped
                    return
                }
                refusal = why
                desiredRunning = false
                releaseSleepAssertion()
                phase = .stopped
                return
            }
            portBusyRetries = 0
            refusal = nil
            if healthy { return }                       // a host is already there: the poll attaches to it
            guard let node, let hostRoot else { return }
            let env = HostEnvironment.make(base: launchEnv, home: home, captureProgram: Self.captureProgram)
            do {
                unhealthyRunningTicks = 0
                wasHealthyOnce = false
                phase = .starting
                try process.start(node: node, root: hostRoot, environment: env) { [weak self] status in
                    Task { @MainActor in self?.hostExited(status) }
                }
            } catch {
                phase = .problem(String(appLocalized: "Could not start the host: \(String(describing: error))"))
                scheduleAutoRestart(exitStatus: nil)
            }
        }
    }

    private func hostExited(_ status: Int32) {
        exitedBy = status
        unhealthyRunningTicks = 0
        wasHealthyOnce = false
        if !desiredRunning || userExplicitlyStopped {
            phase = .stopped
            return
        }
        if keepAlwaysRunning {
            scheduleAutoRestart(exitStatus: status)
            return
        }
        if case .stopped = phase { return }
        if status != 0 && status != 15 { phase = .problem(String(appLocalized: "The host stopped (exit code \(Int(status))). See the log.")) } else { phase = .stopped }
    }

    func stop() {
        userExplicitlyStopped = true
        desiredRunning = false
        restartTask?.cancel()
        restartTask = nil
        releaseSleepAssertion()
        supervisor.disable(markManualStop: true)
        if case .running(let attached) = phase, attached { return }
        phase = .stopped
        Task.detached { [process] in process.stop() }
    }

    // MARK: choosing the host folder

    func chooseHostFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.message = String(appLocalized: "Choose the TAO folder (the one that contains \"host\")")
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
            do { _ = try await api.newOneTimeKey(); await refreshHostData() } catch { codeError = String(appLocalized: "Could not make a new code. Is the computer online?") }
        }
    }

    func remove(_ device: ApprovedDevice) {
        Task { try? await api.remove(deviceId: device.deviceId); await refreshHostData(includeSlow: true) }
    }

    func disconnect(_ device: ApprovedDevice) {
        Task {
            try? await api.disconnect(deviceId: device.deviceId)
            await refreshHostData(includeSlow: true)
            flashAction(String(appLocalized: "Disconnected device"))
        }
    }

    func renameDevice(_ device: ApprovedDevice, to label: String) {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            try? await api.setDeviceLabel(deviceId: device.deviceId, label: trimmed)
            await refreshHostData(includeSlow: true)
        }
    }

    func approvePending(_ device: PendingDevice) {
        Task { try? await api.approve(socketId: device.socketId); await refreshHostData(includeSlow: true) }
    }

    func rejectPending(_ device: PendingDevice) {
        Task { try? await api.reject(socketId: device.socketId); await refreshHostData(includeSlow: true) }
    }

    func approveRejected(_ device: RejectedDevice) {
        Task { try? await api.approveRejected(deviceId: device.deviceId); await refreshHostData(includeSlow: true) }
    }

    func clearRejected(_ device: RejectedDevice) {
        Task { try? await api.clearRejected(deviceId: device.deviceId); await refreshHostData(includeSlow: true) }
    }

    func setAutoApprove(_ enabled: Bool) {
        Task {
            if let val = try? await api.setAutoApprove(enabled) { autoApprove = val }
            await refreshHostData(includeSlow: true)
        }
    }

    func setDesktopEnabled(_ enabled: Bool) {
        Task {
            _ = try? await api.setDesktopEnabled(enabled)
            await refreshHostData(includeSlow: true)
        }
    }

    func setRemoteEnabled(_ enabled: Bool) {
        Task {
            if let val = try? await api.setRemoteEnabled(enabled) { remoteEnabled = val }
            await refreshHostData(includeSlow: true)
        }
    }

    func setSleepInhibitMode(_ mode: String) {
        Task {
            if let updated = try? await api.setSleepInhibit(mode: mode) { sleepInhibit = updated }
        }
    }

    func deleteSession(_ session: HostSessionItem) {
        Task {
            try? await api.deleteSession(sessionId: session.id)
            await refreshHostData(includeSlow: true)
        }
    }

    func activeConnections(for deviceId: String) -> [ActiveConnection] {
        connections.filter { $0.deviceId == deviceId }
    }

    var agentActivityCounts: (working: Int, blocked: Int, done: Int) {
        var working = 0, blocked = 0, done = 0
        for s in sessions {
            switch s.normalizedStatus {
            case "working": working += 1
            case "blocked": blocked += 1
            case "done": done += 1
            default: break
            }
        }
        return (working, blocked, done)
    }

    /// A phone is asking to come in. Always a deliberate answer: Deny is the default button and nothing is approved by timing out.
    private func offerApproval() async {
        // The workbench pairing this Mac answers its own prompt (see WorkbenchModel.pairThisMac); only while it is pairing.
        let ownDevice = WorkbenchModel.shared.ownDeviceAwaitingApproval
        guard !approvalOpen, let first = pending.first(where: { $0.deviceId != ownDevice }) else { return }
        approvalOpen = true
        defer { approvalOpen = false }
        let alert = NSAlert()
        alert.messageText = String(appLocalized: "Let this device control your Mac?")
        let code = String(first.deviceId.prefix(12))
        let ip = first.ip ?? String(appLocalized: "unknown address")
        alert.informativeText = String(appLocalized: "Device \(code) at \(ip) is asking to connect. It will be able to use your terminal, files and screen. Allow it only if you just added this Mac on your own phone, and the code matches what the phone shows.")
        alert.alertStyle = .warning
        alert.addButton(withTitle: String(appLocalized: "Deny"))
        alert.addButton(withTitle: String(appLocalized: "Allow"))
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
