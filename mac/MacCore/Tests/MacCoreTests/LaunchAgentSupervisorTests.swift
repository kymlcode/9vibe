import Foundation
import Testing
@testable import MacCore

@Suite("LaunchAgentSupervisor")
struct LaunchAgentSupervisorTests {
    private func makeTempSupervisor() throws -> (LaunchAgentSupervisor, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("9vibe-supervisor-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let agentsDir = root.appendingPathComponent("LaunchAgents", isDirectory: true)
        let stateDir = root.appendingPathComponent("state", isDirectory: true)
        return (LaunchAgentSupervisor(home: root.path, launchAgentsDir: agentsDir, stateDir: stateDir), root)
    }

    @Test("plist XML is valid, schedules RunAtLoad + StartInterval, and safely quotes paths with spaces")
    func plistGeneration() throws {
        let (sup, root) = try makeTempSupervisor()
        defer { try? FileManager.default.removeItem(at: root) }

        let appPath = "/Applications/My TAO's App/TAO.app"
        let data = try sup.plistData(appBundlePath: appPath, intervalSeconds: 15)
        let parsed = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        #expect(parsed?["Label"] as? String == LaunchAgentSupervisor.label)
        #expect(parsed?["RunAtLoad"] as? Bool == true)
        #expect(parsed?["StartInterval"] as? Int == 15)
        #expect(parsed?["LimitLoadToSessionType"] as? String == "Aqua")

        let args = try #require(parsed?["ProgramArguments"] as? [String])
        #expect(args.count == 3)
        #expect(args[0] == "/bin/sh")
        #expect(args[1] == "-c")
        #expect(args[2].contains("manual-stop"))
        #expect(args[2].contains("'/TAO.app/Contents/MacOS/TAO'"))
        #expect(args[2].contains("/usr/bin/open -g '/Applications/My TAO'\\''s App/TAO.app' --args --background"))
    }

    @Test("enable writes plist and clears manual-stop; disable marks manual-stop and removes plist")
    func enableAndDisableLifecycle() throws {
        let (sup, root) = try makeTempSupervisor()
        defer { try? FileManager.default.removeItem(at: root) }

        // Start from a manually stopped state.
        sup.disable(markManualStop: true, unloadWithLaunchctl: false)
        #expect(sup.isManuallyStopped == true)
        #expect(!FileManager.default.fileExists(atPath: sup.plistURL.path))

        // Enabling clears manual-stop and installs the watchdog plist.
        try sup.enable(appBundlePath: "/Applications/9Vibe.app", loadWithLaunchctl: false)
        #expect(sup.isManuallyStopped == false)
        #expect(FileManager.default.fileExists(atPath: sup.plistURL.path))

        // Disabling with markManualStop writes sentinel and removes plist so watchdog won't resurrect after user Quit.
        sup.disable(markManualStop: true, unloadWithLaunchctl: false)
        #expect(sup.isManuallyStopped == true)
        #expect(!FileManager.default.fileExists(atPath: sup.plistURL.path))
    }
}
