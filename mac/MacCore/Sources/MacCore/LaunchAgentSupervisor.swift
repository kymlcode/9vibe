import Foundation

/// Manages a lightweight per-user macOS LaunchAgent (`~/Library/LaunchAgents/cc.9vibe.mac.watchdog.plist`) that
/// relaunches `9Vibe.app` automatically if it ever crashes or gets killed unexpectedly, while respecting explicit
/// user Quit (`manual-stop` sentinel file + unloading the agent).
public struct LaunchAgentSupervisor: Sendable {
    public static let label = "cc.9vibe.mac.watchdog"

    public let home: String
    public let launchAgentsDir: URL
    public let stateDir: URL

    public init(home: String = NSHomeDirectory(), launchAgentsDir: URL? = nil, stateDir: URL? = nil) {
        self.home = home
        self.launchAgentsDir = launchAgentsDir ?? URL(fileURLWithPath: "\(home)/Library/LaunchAgents", isDirectory: true)
        self.stateDir = stateDir ?? URL(fileURLWithPath: "\(home)/.9vibe/state", isDirectory: true)
    }

    public var plistURL: URL {
        launchAgentsDir.appendingPathComponent("\(Self.label).plist")
    }

    public var manualStopURL: URL {
        stateDir.appendingPathComponent("manual-stop")
    }

    public var isManuallyStopped: Bool {
        FileManager.default.fileExists(atPath: manualStopURL.path)
    }

    /// Generates the watchdog LaunchAgent property list XML for `appBundlePath`.
    /// Every `intervalSeconds` (default 15s) and at login (`RunAtLoad`), launchd checks whether the user manually quit;
    /// if not and the app is not running, it relaunches silently in the background (`open -g ... --args --background`).
    public func plistData(appBundlePath: String, intervalSeconds: Int = 15) throws -> Data {
        let escapedBundle = Self.shellSingleQuote(appBundlePath)
        let escapedStop = Self.shellSingleQuote(manualStopURL.path)
        let bundleURL = URL(fileURLWithPath: appBundlePath)
        let appName = bundleURL.deletingPathExtension().lastPathComponent
        let bundleFile = bundleURL.lastPathComponent
        let execPattern = Self.shellSingleQuote("/\(bundleFile)/Contents/MacOS/\(appName)")
        let script = "[ -f \(escapedStop) ] || pgrep -f \(execPattern) >/dev/null 2>&1 || /usr/bin/open -g \(escapedBundle) --args --background"
        let dict: [String: Any] = [
            "Label": Self.label,
            "ProgramArguments": ["/bin/sh", "-c", script],
            "RunAtLoad": true,
            "StartInterval": max(10, intervalSeconds),
            "ProcessType": "Background",
            "LimitLoadToSessionType": "Aqua",
        ]
        return try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
    }

    /// Clears the manual-stop sentinel, writes the watchdog plist, and registers it with launchd.
    public func enable(appBundlePath: String, loadWithLaunchctl: Bool = true) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: stateDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: launchAgentsDir, withIntermediateDirectories: true)
        if fm.fileExists(atPath: manualStopURL.path) {
            try? fm.removeItem(at: manualStopURL)
        }
        let data = try plistData(appBundlePath: appBundlePath)
        try data.write(to: plistURL, options: .atomic)
        if loadWithLaunchctl {
            let domain = "gui/\(getuid())"
            _ = Self.runLaunchctl(["bootout", "\(domain)/\(Self.label)"])
            _ = Self.runLaunchctl(["bootstrap", domain, plistURL.path])
        }
    }

    /// Marks an explicit user Quit/Stop so the watchdog never resurrects the app, and unloads the LaunchAgent.
    public func disable(markManualStop: Bool, unloadWithLaunchctl: Bool = true) {
        let fm = FileManager.default
        if markManualStop {
            try? fm.createDirectory(at: stateDir, withIntermediateDirectories: true)
            let stamp = "\(Int(Date().timeIntervalSince1970))\n"
            try? stamp.write(to: manualStopURL, atomically: true, encoding: .utf8)
        }
        if unloadWithLaunchctl {
            let domain = "gui/\(getuid())"
            _ = Self.runLaunchctl(["bootout", "\(domain)/\(Self.label)"])
        }
        try? fm.removeItem(at: plistURL)
    }

    static func shellSingleQuote(_ value: String) -> String {
        "'\(value.replacingOccurrences(of: "'", with: "'\\''"))'"
    }

    @discardableResult
    private static func runLaunchctl(_ args: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = args
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
            p.waitUntilExit()
            return p.terminationStatus
        } catch {
            return -1
        }
    }
}
