import VibeProtocol
import class VibeConversation.ConversationModel
import VibeTransport
import VibeTransportTesting
import VibeWorkspace
import XCTest
@testable import VibeApp

/// The workspace on a computer: its layout file, and the terminal blocks tied to the live connection.
@MainActor
final class WorkspaceModelTests: XCTestCase {
    let profile = HostProfile(id: UUID(), name: "Mac", serverURL: URL(string: "http://10.0.0.2:2308")!,
                              apiKeyHead: "sk-abcd1234-qrstuvwx", hostX25519: nil, addedAt: Date())
    let fast = HostSession.Timing(openTimeout: 0.3, probeTimeout: 0.2, reconnectDelays: [0.02])
    var dir: URL!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("ws-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    func session(_ world: HostSessionTests.World) -> HostSession {
        let store = InMemorySecretStore()
        try? store.set("mnpqrstu", for: profile.secretAccount)
        return HostSession(profile: profile, deviceId: "ios-test", secrets: store, makeWire: { _ in world.make() }, timing: fast)
    }

    // MARK: the file

    func testALayoutIsSavedPerComputerAndReadBack() throws {
        let store = WorkspaceStore(directory: dir)
        var w = Workspace.starting(with: .terminal(sessionID: "s1"))
        w.add(.files(path: "/tmp"))
        try store.save(w, for: profile.id)
        XCTAssertEqual(store.load(for: profile.id), w)
        XCTAssertNil(store.load(for: UUID()), "another computer has none")
        store.remove(for: profile.id)
        XCTAssertNil(store.load(for: profile.id))
    }

    func testAnUnreadableLayoutIsMovedAsideNotDeleted() throws {
        let store = WorkspaceStore(directory: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(#"{"version": 99, "blocks": []}"#.utf8).write(to: store.url(for: profile.id))
        XCTAssertNil(store.load(for: profile.id), "a file from a newer app opens as a fresh layout")
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertEqual(names.filter { $0.contains("corrupt") }.count, 1, "kept for inspection")
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.url(for: profile.id).path))
    }

    func testTheStoreSitsNextToTheComputerList() {
        let profiles = ProfileStore(url: dir.appendingPathComponent("hosts.json"))
        XCTAssertEqual(WorkspaceStore(beside: profiles).directory.standardizedFileURL.path, dir.appendingPathComponent("workspaces").standardizedFileURL.path)
    }

    // MARK: the model

    func testAComputerOpenedTheFirstTimeShowsOneTerminalAndRemembersWhichOne() async throws {
        let world = HostSessionTests.World()
        let s = session(world)
        let store = WorkspaceStore(directory: dir)
        let model = WorkspaceModel(session: s, store: store)
        XCTAssertEqual(model.workspace.blocks.map(\.kind), [.terminal(sessionID: nil)])
        await s.connect()
        XCTAssertEqual(model.workspace.blocks.map(\.kind), [.terminal(sessionID: "session-1")])
        XCTAssertEqual(store.load(for: profile.id)?.blocks.map(\.kind), [.terminal(sessionID: "session-1")], "saved")
    }

    func testTheNextVisitReopensTheSameTerminalsInTheSameBlocks() async throws {
        let world = HostSessionTests.World()
        world.sessions = [["id": "session-1", "name": "a"], ["id": "session-2", "name": "b"]]
        let store = WorkspaceStore(directory: dir)
        var saved = Workspace.starting(with: .terminal(sessionID: "session-2"))
        let second = saved.add(.terminal(sessionID: "session-1"))!
        try store.save(saved, for: profile.id)
        let s = session(world)
        let model = WorkspaceModel(session: s, store: store)
        await s.connect()
        XCTAssertEqual(model.pane(for: saved.blocks[0].id)?.terminalID, "session-2")
        XCTAssertEqual(model.pane(for: second)?.terminalID, "session-1")
    }

    func testAddingAndRemovingBlocks() async throws {
        let world = HostSessionTests.World()
        world.sessions = [["id": "session-1", "name": "a"], ["id": "session-2", "name": "b"]]
        let s = session(world)
        let store = WorkspaceStore(directory: dir)
        let model = WorkspaceModel(session: s, store: store)
        await s.connect()
        // Both live host terminals are synced into the canvas automatically.
        XCTAssertEqual(model.workspace.blocks.count, 2)
        XCTAssertEqual(model.workspace.holder(of: "session-1"), model.workspace.blocks[0].id)
        XCTAssertEqual(model.workspace.holder(of: "session-2"), model.workspace.blocks[1].id)
        XCTAssertTrue(model.add(.desktop))
        XCTAssertFalse(model.add(.desktop), "one remote desktop per workspace")
        let second = model.workspace.blocks[1].id
        model.remove(second)
        XCTAssertNil(model.pane(for: second), "its pane is gone, the terminal keeps running on the computer")
        XCTAssertTrue(world.wires[0].emitted("deleteSession").isEmpty)
        XCTAssertEqual(store.load(for: profile.id)?.blocks.count, 2)
        // Refreshing does not resurrect a terminal the user explicitly removed from the canvas.
        await s.refreshTerminals()
        XCTAssertEqual(model.workspace.blocks.count, 2)
        // Opening it again from the Hub brings it right back.
        model.openTerminal("session-2")
        XCTAssertNotNil(model.workspace.holder(of: "session-2"))
    }

    func testAFolderOpenedInAFilesBlockIsRemembered() throws {
        let store = WorkspaceStore(directory: dir)
        let model = WorkspaceModel(session: session(HostSessionTests.World()), store: store)
        model.add(.files(path: nil))
        let files = model.workspace.blocks[1].id
        model.update { $0.setFilesPath(files, path: "/Users/me/src") }
        XCTAssertEqual(store.load(for: profile.id)?.block(files)?.kind, .files(path: "/Users/me/src"))
        model.update(save: false) { $0.setFilesPath(files, path: "/elsewhere") }
        XCTAssertEqual(store.load(for: profile.id)?.block(files)?.kind, .files(path: "/Users/me/src"), "not saved mid-drag")
    }

    func testRemovingAComputerRemovesItsLayout() throws {
        let profiles = ProfileStore(url: dir.appendingPathComponent("hosts.json"))
        let app = AppModel(store: profiles, secrets: InMemorySecretStore())
        let added = try app.add(HostDraft(name: "Mac", address: "http://10.0.0.2:2308", key: "sk-abcd1234-qrstuvwx-mnpqrstu", hostKey: ""))
        app.open(added)
        XCTAssertNotNil(app.workspace)
        app.workspace?.persist()
        let workspaces = WorkspaceStore(beside: profiles)
        XCTAssertNotNil(workspaces.load(for: added.id))
        app.delete(added)
        XCTAssertNil(app.workspace)
        XCTAssertNil(workspaces.load(for: added.id))
    }

    func testAgentKindIdentifiesClaudeCodexAndCleansEmojiPrefix() {
        XCTAssertEqual(AgentKind.from(agent: "claude", title: "Remote_basic"), .claude)
        XCTAssertEqual(AgentKind.from(agent: "claude-ui", title: "Task"), .claude)
        XCTAssertEqual(AgentKind.from(agent: "codex", title: "Session"), .codex)
        XCTAssertEqual(AgentKind.from(agent: "antigravity", title: "Task"), .antigravity)
        XCTAssertEqual(AgentKind.from(agent: "agy", title: "Task"), .antigravity)
        XCTAssertEqual(AgentKind.from(agent: nil, title: "✳ My Claude Task"), .claude)
        XCTAssertEqual(AgentKind.from(agent: nil, title: "Term 14"), .terminal)
        XCTAssertEqual(AgentKind.cleanTitle("✳️ Remote_basic", kind: .claude), "Remote_basic")
        XCTAssertEqual(AgentKind.cleanTitle("✳ AI编程", kind: .claude), "AI编程")
        XCTAssertEqual(AgentKind.cleanTitle("Term 14", kind: .terminal), "Term 14")
    }

    func testTerminalSettingsClampFontSize() {
        let s = TerminalSettings()
        s.fontSize = 5
        XCTAssertEqual(s.fontSize, TerminalSettings.minFontSize)
        s.fontSize = 40
        XCTAssertEqual(s.fontSize, TerminalSettings.maxFontSize)
        s.fontSize = 14
    }

    func testThemeLibraryAndDayNightDualSlotSwitching() {
        XCTAssertGreaterThanOrEqual(TerminalTheme.catalog.count, 15)
        let families = Set(TerminalTheme.catalog.map(\.family))
        for required in ["Ayu", "Catppuccin", "Dracula", "Everforest", "Cobalt2", "Seoul256", "Apprentice"] {
            XCTAssertTrue(families.contains(required), "Missing required theme family \(required)")
        }
        XCTAssertTrue(TerminalTheme.catalog.contains { !$0.isLight })
        XCTAssertTrue(TerminalTheme.catalog.contains { $0.isLight })
        for theme in TerminalTheme.catalog {
            XCTAssertEqual(theme.ansi.count, 16, "\(theme.id) should have full 16-color ANSI palette")
            XCTAssertEqual(theme.corePalette8.count, 8)
            XCTAssertEqual(theme.swiftTermPalette.count, 16)
        }

        let s = TerminalSettings()
        let prevDay = s.dayThemeID
        let prevNight = s.nightThemeID
        let prevMode = s.appearanceMode
        defer {
            s.dayThemeID = prevDay
            s.nightThemeID = prevNight
            s.appearanceMode = prevMode
        }

        let ayuLight = TerminalTheme.byID("ayu-light")!
        let dracula = TerminalTheme.byID("dracula")!
        s.assign(ayuLight, to: .day)
        s.assign(dracula, to: .night)

        s.appearanceMode = .system
        s.systemIsLight = true
        XCTAssertEqual(s.activeTheme.id, "ayu-light")
        XCTAssertEqual(s.appTheme, .day, "App chrome stays on neutral Day theme")
        s.systemIsLight = false
        XCTAssertEqual(s.activeTheme.id, "dracula")
        XCTAssertEqual(s.appTheme, .night, "App chrome stays on neutral Night theme")

        s.appearanceMode = .day
        XCTAssertEqual(s.activeTheme.id, "ayu-light")
        XCTAssertEqual(s.appTheme, .day)
        s.appearanceMode = .night
        s.systemIsLight = true
        XCTAssertEqual(s.activeTheme.id, "dracula")
        XCTAssertEqual(s.appTheme, .night)
    }

    func testPointerAccelerationIsPreciseWhenSlowAndFastWhenSwiping() {
        let slow = PointerAcceleration.gain(pointsPerSecond: 30)
        let medium = PointerAcceleration.gain(pointsPerSecond: 250)
        let fast = PointerAcceleration.gain(pointsPerSecond: 900)
        XCTAssertLessThan(slow, 0.85, "Slow movement stays sub-1x for pixel precision")
        XCTAssertGreaterThan(medium, slow)
        XCTAssertGreaterThan(fast, 1.8, "Fast swipe accelerates across wide displays")
        XCTAssertEqual(PointerAcceleration.gain(pointsPerSecond: .nan), 0.65)
    }

    func testHostSessionSnapshotCacheRoundTrip() {
        let id = UUID()
        let terminals = [
            TerminalSession.Summary(id: "t1", name: "Claude", cwd: "/tmp/app", workspaceId: "w1", agent: "claude")
        ]
        let workspaces = [
            TerminalSession.HostWorkspace(id: "w1", name: "MyApp", path: "/tmp/app")
        ]
        HostSessionSnapshotCache.save(terminals: terminals, workspaces: workspaces, for: id)
        let loaded = HostSessionSnapshotCache.load(for: id)
        XCTAssertEqual(loaded?.terminals, terminals)
        XCTAssertEqual(loaded?.workspaces, workspaces)
    }

    func testOpenTerminalFocusesExistingOrSwitchesCurrentBlock() async throws {
        let world = HostSessionTests.World()
        world.sessions = [
            ["id": "session-1", "name": "Term 1", "agent": "claude", "workspaceId": "ws-1"],
            ["id": "session-2", "name": "Term 2", "agent": "codex", "workspaceId": "ws-1"]
        ]
        let s = session(world)
        let store = WorkspaceStore(directory: dir)
        let model = WorkspaceModel(session: s, store: store)
        await s.connect()
        XCTAssertEqual(s.summary(for: "session-1")?.agent, "claude")
        XCTAssertEqual(s.summary(for: "session-2")?.agent, "codex")
        model.openTerminal("session-2")
        XCTAssertEqual(model.workspace.focused, model.workspace.holder(of: "session-2"))
        // Destroying session-2 on the host removes its block from the canvas automatically.
        await s.destroyTerminal("session-2")
        XCTAssertNil(model.workspace.holder(of: "session-2"))
        XCTAssertEqual(model.workspace.blocks.count, 1)
    }

    func testRenameComputerPersistsAndUpdatesOpenSession() throws {
        let profiles = ProfileStore(url: dir.appendingPathComponent("hosts.json"))
        let app = AppModel(store: profiles, secrets: InMemorySecretStore())
        let added = try app.add(HostDraft(name: "Old Name", address: "http://10.0.0.2:2308", key: "sk-abcd1234-qrstuvwx-mnpqrstu", hostKey: ""))
        app.open(added)
        app.rename(added, to: "Studio Pro")
        XCTAssertEqual(app.profiles.first?.name, "Studio Pro")
        XCTAssertEqual(app.session?.profile.name, "Studio Pro")
        XCTAssertEqual(profiles.load().profiles.first?.name, "Studio Pro")
    }

    func testMultiComputerWorkspaceManagesIndependentSessionsAndSwitchesComputers() async throws {
        let profileB = HostProfile(id: UUID(), name: "Linux Box", serverURL: URL(string: "http://10.0.0.3:2308")!,
                                   apiKeyHead: "sk-bbbb1234-qrstuvwx", hostX25519: nil, addedAt: Date())
        let worldA = HostSessionTests.World()
        worldA.sessions = [["id": "session-1", "name": "Mac Term"]]
        let worldB = HostSessionTests.World()
        worldB.sessions = [["id": "session-1", "name": "Linux Term"]]

        let sA = session(worldA)
        let storeB = InMemorySecretStore()
        try storeB.set("mnpqrstu", for: profileB.secretAccount)
        let sB = HostSession(profile: profileB, deviceId: "ios-test", secrets: storeB, makeWire: { _ in worldB.make() }, timing: fast)

        let store = WorkspaceStore(directory: dir)
        let model = WorkspaceModel(session: sA, store: store) { id in
            if id == sA.profile.id { return sA }
            if id == sB.profile.id { return sB }
            return nil
        }

        await sA.connect()
        await sB.connect()

        XCTAssertFalse(model.isMultiComputer)
        XCTAssertTrue(model.add(.terminal(sessionID: "session-1"), on: profileB.id))
        XCTAssertTrue(model.isMultiComputer)

        let blockA = model.workspace.blocks[0]
        let blockB = model.workspace.blocks[1]
        XCTAssertEqual(model.effectiveComputerID(for: blockA), profile.id)
        XCTAssertEqual(model.effectiveComputerID(for: blockB), profileB.id)
        XCTAssertEqual(model.pane(for: blockA.id)?.terminalID, "session-1")
        XCTAssertEqual(model.pane(for: blockB.id)?.terminalID, "session-1")
        XCTAssertTrue(model.session(for: blockA) === sA)
        XCTAssertTrue(model.session(for: blockB) === sB)

        // Each computer can have its own Remote Desktop block in the same workspace.
        XCTAssertTrue(model.add(.desktop, on: profile.id))
        XCTAssertTrue(model.add(.desktop, on: profileB.id))
        XCTAssertFalse(model.add(.desktop, on: profileB.id), "second desktop on the same computer is refused")

        // Switching blockB back to computer A releases its pane on B and attaches a pane on A.
        XCTAssertTrue(model.switchComputer(of: blockB.id, to: profile.id))
        XCTAssertNil(sB.panes.first { $0.id == blockB.id })
        XCTAssertNotNil(sA.panes.first { $0.id == blockB.id })

        // Removing all blocks of computer B cleans up its desktop block while keeping computer A intact.
        model.removeBlocks(on: profileB.id)
        XCTAssertFalse(model.isMultiComputer)
        XCTAssertEqual(model.workspace.blocks.filter { $0.computerID == profileB.id }.count, 0)
    }

    func testAppModelKeepsMultipleComputerSessionsAliveAndAddsSecondaryTerminalToWorkspace() throws {
        let profiles = ProfileStore(url: dir.appendingPathComponent("hosts.json"))
        let app = AppModel(store: profiles, secrets: InMemorySecretStore())
        let mac = try app.add(HostDraft(name: "Mac Studio", address: "http://10.0.0.2:2308", key: "sk-aaaa1234-qrstuvwx-mnpqrstu", hostKey: ""))
        let linux = try app.add(HostDraft(name: "Linux Box", address: "http://10.0.0.3:2308", key: "sk-bbbb1234-qrstuvwx-mnpqrstu", hostKey: ""))

        app.activate(mac, connect: false)
        let linuxSession = app.session(for: linux.id, connect: false)
        XCTAssertNotNil(linuxSession)
        XCTAssertEqual(app.sessions.count, 2, "both computer sessions live simultaneously")

        // Adding a terminal from Linux Box mixes it into Mac Studio's open workspace.
        app.addTerminalToCanvas("linux-term-1", on: linux)
        XCTAssertEqual(app.workspace?.isMultiComputer, true)
        XCTAssertEqual(app.workspace?.workspace.holder(of: "linux-term-1", on: linux.id) != nil, true)

        // Deleting Linux Box disconnects only Linux Box and removes only Linux Box's blocks.
        app.delete(linux)
        XCTAssertNil(app.sessions[linux.id])
        XCTAssertNotNil(app.sessions[mac.id])
        XCTAssertEqual(app.workspace?.isMultiComputer, false)
    }

    func testNoteAndPortBlocksPersistWithWorkspaceLayout() throws {
        let store = WorkspaceStore(directory: dir)
        let model = WorkspaceModel(session: session(HostSessionTests.World()), store: store)
        model.addNote(title: "Ops", text: "Check logs")
        model.openPort(3000, path: "/health")
        let noteID = model.workspace.blocks.first { $0.kind.isNote }!.id
        let portID = model.workspace.blocks.first { if case .port = $0.kind { return true } else { return false } }!.id

        model.update { $0.setNote(noteID, title: "Ops v2", text: "All green") }
        model.update { $0.setPort(portID, number: 5173, path: "/ui") }

        let loaded = store.load(for: profile.id)
        XCTAssertEqual(loaded?.block(noteID)?.kind, .note(title: "Ops v2", text: "All green"))
        XCTAssertEqual(loaded?.block(portID)?.kind, .port(number: 5173, path: "/ui"))
    }

    func testWorkspaceSyncPushesAndLiveUpdatesAcrossTwoConnectedDevices() async throws {
        let world = HostSessionTests.World()
        let dirA = dir.appendingPathComponent("device-a", isDirectory: true)
        let dirB = dir.appendingPathComponent("device-b", isDirectory: true)
        let storeA = WorkspaceStore(directory: dirA)
        let storeB = WorkspaceStore(directory: dirB)

        let secretsA = InMemorySecretStore()
        try secretsA.set("mnpqrstu", for: profile.secretAccount)
        let sessionA = HostSession(profile: profile, deviceId: "ios-phone-a", secrets: secretsA, makeWire: { _ in world.make() }, timing: fast)

        let secretsB = InMemorySecretStore()
        try secretsB.set("mnpqrstu", for: profile.secretAccount)
        let sessionB = HostSession(profile: profile, deviceId: "ios-ipad-b", secrets: secretsB, makeWire: { _ in world.make() }, timing: fast)

        var clock: Int64 = 10_000
        let tick = { () -> Int64 in clock += 100; return clock }

        let modelA = WorkspaceModel(session: sessionA, store: storeA)
        modelA.syncDebounceNanoseconds = 0
        modelA.nowMs = tick

        await sessionA.connect()
        await modelA.syncNow()
        XCTAssertEqual(modelA.syncStatus, .synced(revision: 1))

        // Device A adds a Note and a Port page -> pushes rev 2 to the host.
        modelA.addNote(title: "Runbook", text: "Step 1: check pods")
        modelA.openPort(5173, path: "/admin")
        await modelA.pushNow()
        let noteID = try XCTUnwrap(modelA.workspace.blocks.first { $0.kind.isNote }?.id)
        XCTAssertGreaterThanOrEqual(world.workspaceRevision, 2)

        // Device B connects fresh -> pulls Device A's Note and Port page automatically!
        let modelB = WorkspaceModel(session: sessionB, store: storeB)
        modelB.syncDebounceNanoseconds = 0
        modelB.nowMs = tick
        await sessionB.connect()
        await modelB.syncNow()

        XCTAssertEqual(modelB.workspace.block(noteID)?.kind, .note(title: "Runbook", text: "Step 1: check pods"))
        XCTAssertTrue(modelB.workspace.blocks.contains { $0.kind == .port(number: 5173, path: "/admin") })

        // Device A edits the Note live -> host broadcasts workspace:updated -> Device B receives it live!
        modelA.update { $0.setNote(noteID, title: "Runbook v2", text: "Step 1 & 2 done") }
        await modelA.pushNow()
        XCTAssertEqual(modelB.workspace.block(noteID)?.kind, .note(title: "Runbook v2", text: "Step 1 & 2 done"))
        XCTAssertEqual(storeB.load(for: profile.id)?.block(noteID)?.kind, .note(title: "Runbook v2", text: "Step 1 & 2 done"))
    }

    /// Regression test for real-device bug report:
    /// 1) Mac 1 has existing terminals (Claude, Antigravity).
    /// 2) User opens a new terminal on Mac 2 (switching active workspace to Mac 2).
    /// 3) Old panes on Mac 1 MUST be released so moving a block to Mac 1 or tapping Claude/Antigravity from the Hub
    ///    opens the EXISTING terminals instead of spawning unwanted new terminals on Mac 1!
    /// 4) Switching back to Mac 1 via `app.open(mac1)` restores Mac 1's workspace cleanly with zero new terminals.
    /// 5) `app.selectDesktopComputer(mac2)` switches the Remote Desktop target independently.
    func testSwitchingBetweenComputersReleasesOldPanesAndReopensExistingTerminalsWithoutCreatingNewOnes() async throws {
        let world1 = HostSessionTests.World()
        world1.sessions = [
            ["id": "claude-1", "name": "Claude", "agent": "claude"],
            ["id": "agy-1", "name": "Antigravity", "agent": "antigravity"],
        ]
        let world2 = HostSessionTests.World()
        world2.sessions = [["id": "mac2-term-1", "name": "Mac 2 Term"]]

        let profiles = ProfileStore(url: dir.appendingPathComponent("hosts.json"))
        let secrets = InMemorySecretStore()
        let app = AppModel(store: profiles, secrets: secrets, timing: fast, makeWire: { endpoint in
            endpoint.url.port == 2309 ? world2.make() : world1.make()
        })

        let mac1 = try app.add(HostDraft(name: "Mac 1", address: "http://10.0.0.2:2308", key: "sk-aaaa1234-qrstuvwx-mnpqrstu", hostKey: ""))
        let mac2 = try app.add(HostDraft(name: "Mac 2", address: "http://10.0.0.2:2309", key: "sk-bbbb1234-qrstuvwx-mnpqrstu", hostKey: ""))

        // Step 1: Connect Mac 1 and populate its canvas with its 2 existing terminals (Claude & Antigravity).
        app.activate(mac1, connect: false)
        let s1 = try XCTUnwrap(app.sessions[mac1.id])
        await s1.connect()
        XCTAssertEqual(s1.panes.count, 2)
        XCTAssertEqual(world1.sessions.count, 2)

        // Step 2: Connect Mac 2 and open a terminal on Mac 2 -> switches active workspace to Mac 2.
        let s2 = try XCTUnwrap(app.session(for: mac2.id, connect: false))
        await s2.connect()
        app.openTerminal("mac2-term-1", on: mac2)
        XCTAssertEqual(app.session?.profile.id, mac2.id)
        XCTAssertTrue(s1.panes.isEmpty, "replacing Mac 1's workspace must release its dead panes from s1")

        // Step 3: Move Mac 2's block to Mac 1 -> MUST pick an existing terminal on Mac 1, NOT create a 3rd terminal!
        let ws2 = try XCTUnwrap(app.workspace)
        let blockOnMac2 = try XCTUnwrap(ws2.workspace.blocks.first)
        XCTAssertTrue(ws2.switchComputer(of: blockOnMac2.id, to: mac1.id))
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(world1.sessions.count, 2, "must NOT create a new terminal on Mac 1 when existing terminals are free")
        let picked = try XCTUnwrap(ws2.pane(for: blockOnMac2.id)?.terminalID)
        XCTAssertTrue(["claude-1", "agy-1"].contains(picked))

        // Step 4: Tap the OTHER existing terminal on Mac 1 from the Hub -> opens that exact terminal, still 0 created!
        let otherExisting = picked == "claude-1" ? "agy-1" : "claude-1"
        app.openTerminal(otherExisting, on: mac1)
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(world1.sessions.count, 2, "opening existing Claude/Antigravity terminal must NOT create a new terminal")
        XCTAssertNotNil(app.workspace?.workspace.holder(of: otherExisting, on: app.workspace?.storedComputerID(for: mac1.id)))

        // Step 5: Switch whole canvas back to Mac 1 via `app.open(mac1)` -> restores Mac 1's own workspace cleanly.
        app.open(mac1)
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(app.session?.profile.id, mac1.id)
        XCTAssertEqual(world1.sessions.count, 2, "switching back to Mac 1 creates zero new terminals")
        XCTAssertNotNil(app.workspace?.workspace.holder(of: "claude-1", on: nil))
        XCTAssertNotNil(app.workspace?.workspace.holder(of: "agy-1", on: nil))

        // Step 6: Remote Desktop tab computer selector switches independently without disturbing Canvas.
        app.selectDesktopComputer(mac2, connect: false)
        XCTAssertEqual(app.desktopProfile?.id, mac2.id)
        XCTAssertEqual(app.desktopSession?.profile.id, mac2.id)
        XCTAssertEqual(app.session?.profile.id, mac1.id, "switching Remote Desktop computer keeps Canvas primary intact")
    }

    func testSelectAdjacentBlockStepsForwardBackwardAndClampsAtBounds() throws {
        let store = WorkspaceStore(directory: dir)
        let model = WorkspaceModel(session: session(HostSessionTests.World()), store: store)
        model.addNote(title: "N1", text: "")
        model.openPort(3000, path: "/")
        XCTAssertEqual(model.workspace.blocks.count, 3)

        let ids = model.workspace.blocks.map(\.id)
        model.update { $0.focus(ids[0]) }
        XCTAssertFalse(model.selectAdjacentBlock(offset: -1), "clamps at leading edge")
        XCTAssertTrue(model.selectAdjacentBlock(offset: 1))
        XCTAssertEqual(model.workspace.activeTabID, ids[1])
        XCTAssertTrue(model.selectAdjacentBlock(offset: 1))
        XCTAssertEqual(model.workspace.activeTabID, ids[2])
        XCTAssertFalse(model.selectAdjacentBlock(offset: 1), "clamps at trailing edge")
        XCTAssertTrue(model.selectAdjacentBlock(offset: -1))
        XCTAssertEqual(model.workspace.activeTabID, ids[1])
    }

    func testAppModelStage4bCloudSyncMultiComputerRoundTripAndConflictMerge() async throws {
        let vaultStore = FakeVaultStore()
        FakeVaultURLProtocol.store = vaultStore
        defer { FakeVaultURLProtocol.store = nil }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FakeVaultURLProtocol.self]
        let mockSession = URLSession(configuration: config)
        let backend = URL(string: "https://vault.test.local")!

        let dirA = dir.appendingPathComponent("cloud-a", isDirectory: true)
        let dirB = dir.appendingPathComponent("cloud-b", isDirectory: true)
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)

        var clock: Int64 = 1_700_000_000_000
        let tick: () -> Int64 = { clock += 500; return clock }

        let appA = AppModel(
            store: ProfileStore(url: dirA.appendingPathComponent("hosts.json")),
            secrets: InMemorySecretStore(),
            backendURL: backend,
            makeVaultClient: { VaultSyncClient(baseURL: $0, session: mockSession) }
        )
        appA.cloudSyncDebounceNanoseconds = 0
        appA.cloudNowMs = tick

        let appB = AppModel(
            store: ProfileStore(url: dirB.appendingPathComponent("hosts.json")),
            secrets: InMemorySecretStore(),
            backendURL: backend,
            makeVaultClient: { VaultSyncClient(baseURL: $0, session: mockSession) }
        )
        appB.cloudSyncDebounceNanoseconds = 0
        appB.cloudNowMs = tick

        // Both devices pair the SAME two computers (same apiKeyHead), but each device gets distinct local UUIDs!
        let macA = try appA.add(HostDraft(name: "Mac Studio", address: "http://10.0.0.2:2308", key: "sk-aaaa1234-qrstuvwx-mnpqrstu", hostKey: ""))
        let linuxA = try appA.add(HostDraft(name: "Linux Box", address: "http://10.0.0.3:2308", key: "sk-bbbb1234-qrstuvwx-mnpqrstu", hostKey: ""))

        let macB = try appB.add(HostDraft(name: "Mac Studio", address: "http://10.0.0.2:2308", key: "sk-aaaa1234-qrstuvwx-mnpqrstu", hostKey: ""))
        let linuxB = try appB.add(HostDraft(name: "Linux Box", address: "http://10.0.0.3:2308", key: "sk-bbbb1234-qrstuvwx-mnpqrstu", hostKey: ""))
        XCTAssertNotEqual(macA.id, macB.id)
        XCTAssertNotEqual(linuxA.id, linuxB.id)

        // Device A builds a multi-computer workspace + Note while hosts are completely OFFLINE.
        appA.activate(macA, connect: false)
        let wsA = try XCTUnwrap(appA.workspace)
        XCTAssertTrue(wsA.add(.terminal(sessionID: "linux-t1"), on: linuxA.id))
        wsA.addNote(title: "Cloud Ops", text: "Multi-computer encrypted note")
        let noteID = try XCTUnwrap(wsA.workspace.blocks.first { $0.kind.isNote }?.id)

        // Device A enables Stage 4b Cloud Sync and syncs -> ciphertext pushed to server!
        let key = try appA.enableNewCloudSync()
        await appA.syncCloudNow()
        guard case .synced(let rev1, _) = appA.cloudSyncStatus else {
            return XCTFail("Expected synced state on Device A, got \(appA.cloudSyncStatus)")
        }
        XCTAssertEqual(rev1, 1)
        XCTAssertEqual(appA.cloudSyncedWorkspaceCount, 1)

        // Zero-knowledge assertion: server ciphertext does NOT leak plaintext strings.
        let storedCipher = try XCTUnwrap(vaultStore.currentCiphertext())
        XCTAssertFalse(storedCipher.contains("Cloud Ops"))
        XCTAssertFalse(storedCipher.contains("Multi-computer encrypted note"))
        XCTAssertFalse(storedCipher.contains("linux-t1"))

        // Device B joins with the formatted 9VSYNC key and pulls while hosts remain offline.
        _ = try appB.joinCloudSync(keyText: key.formatted)
        await appB.syncCloudNow()
        appB.activate(macB, connect: false)
        let wsB = try XCTUnwrap(appB.workspace)

        XCTAssertEqual(wsB.workspace.block(noteID)?.kind, .note(title: "Cloud Ops", text: "Multi-computer encrypted note"))
        XCTAssertTrue(wsB.isMultiComputer, "Multi-computer secondary block synced across devices!")
        XCTAssertNotNil(wsB.workspace.holder(of: "linux-t1", on: linuxB.id), "Secondary computer ID translated from linuxA.id -> linuxB.id")

        // Force a REAL HTTP 409 CAS conflict: inject Device A's rev 2 onto the server right after Device B's GET
        // and BEFORE Device B's PUT, verifying AppModel's CAS 409 retry loop decrypts, LWW-merges, and pushes rev 3!
        wsA.update { $0.setNote(noteID, title: "Cloud Ops v2", text: "Edited on iPhone") }
        await appA.syncCloudNow()
        guard case .synced(let rev2, _) = appA.cloudSyncStatus else {
            return XCTFail("Expected rev 2 on Device A, got \(appA.cloudSyncStatus)")
        }
        XCTAssertGreaterThanOrEqual(rev2, 2)

        // Snapshot rev 2 on the server, rewind server to rev 1 during Device B's GET, then fast-forward back to rev 2
        // right before Device B's PUT so Device B's PUT hits a real HTTP 409!
        let rev2Cipher = try XCTUnwrap(vaultStore.currentCiphertext())
        vaultStore.armConflictOnNextPut(conflictRevision: rev2, conflictCiphertext: rev2Cipher)

        wsB.addNote(title: "From iPad", text: "Added concurrently")
        await appB.syncCloudNow()
        XCTAssertEqual(vaultStore.conflictCount(), 1, "PUT hit HTTP 409 and resolved via LWW merge retry")
        XCTAssertEqual(wsB.workspace.block(noteID)?.kind, .note(title: "Cloud Ops v2", text: "Edited on iPhone"))
        XCTAssertTrue(wsB.workspace.blocks.contains { $0.kind == .note(title: "From iPad", text: "Added concurrently") })

        // Device A pulls the merged revision and sees Device B's new Note too!
        await appA.syncCloudNow()
        XCTAssertTrue(wsA.workspace.blocks.contains { $0.kind == .note(title: "From iPad", text: "Added concurrently") })
        XCTAssertEqual(wsA.workspace.block(noteID)?.kind, .note(title: "Cloud Ops v2", text: "Edited on iPhone"))

        // Wipe remote vault removes server ciphertext and disables local sync.
        await appA.disableCloudSync(wipeRemote: true)
        XCTAssertFalse(appA.isCloudSyncEnabled)
        XCTAssertEqual(appA.cloudSyncStatus, .disabled)
        XCTAssertNil(vaultStore.currentCiphertext())
    }

    func testCloudSyncBlocksEmptyVaultCreationImportsComputersAndSyncsRenamesAcrossDevices() async throws {
        let vaultStore = FakeVaultStore()
        FakeVaultURLProtocol.store = vaultStore
        defer { FakeVaultURLProtocol.store = nil }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FakeVaultURLProtocol.self]
        let mockSession = URLSession(configuration: config)
        let backend = URL(string: "https://vault.test.local")!

        let dirA = dir.appendingPathComponent("order-a", isDirectory: true)
        let dirB = dir.appendingPathComponent("order-b", isDirectory: true)
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)

        var clock: Int64 = 1_700_000_000_000
        let tick: () -> Int64 = { clock += 2000; return clock }

        let appA = AppModel(
            store: ProfileStore(url: dirA.appendingPathComponent("hosts.json")),
            secrets: InMemorySecretStore(),
            backendURL: backend,
            makeVaultClient: { VaultSyncClient(baseURL: $0, session: mockSession) }
        )
        appA.cloudSyncDebounceNanoseconds = 0
        appA.cloudNowMs = tick

        // Item 2: Enabling a brand-new Cloud Sync vault with 0 computers is refused.
        XCTAssertThrowsError(try appA.enableNewCloudSync()) { err in
            XCTAssertEqual(err as? AppModel.CloudSyncKeyError, .noComputers)
        }
        XCTAssertFalse(appA.isCloudSyncEnabled)

        // Device A adds two computers and creates a Note, then enables Cloud Sync.
        let macA = try appA.add(HostDraft(name: "Mac Studio", address: "http://10.0.0.2:2308", key: "sk-cccc1234-qrstuvwx-mnpqrstu", hostKey: ""))
        let extraA = try appA.add(HostDraft(name: "Temp Box", address: "http://10.0.0.9:2308", key: "sk-dddd1234-qrstuvwx-abcd1234", hostKey: ""))
        appA.activate(macA, connect: false)
        appA.workspace?.addNote(title: "One-Scan Restore", text: "Computers + Notes synced together!")
        let key = try appA.enableNewCloudSync()
        await appA.syncCloudNow()
        XCTAssertEqual(appA.cloudSyncedComputerCount, 2)

        // Security check: local disk cache (`cloud-vault.json`) NEVER stores plaintext apiKeyTail!
        let diskCacheA = try String(contentsOf: WorkspaceStore(beside: ProfileStore(url: dirA.appendingPathComponent("hosts.json"))).cloudVaultURL, encoding: .utf8)
        XCTAssertFalse(diskCacheA.contains("mnpqrstu"), "local disk cache must redact apiKeyTail")
        XCTAssertFalse(diskCacheA.contains("abcd1234"), "local disk cache must redact apiKeyTail")

        // Item 3: Brand-new Device B (0 computers!) joins Cloud Sync -> AUTOMATICALLY imports BOTH computers,
        // their Keychain tails, AND the Note workspace without manual computer pairing!
        let secretsB = InMemorySecretStore()
        let appB = AppModel(
            store: ProfileStore(url: dirB.appendingPathComponent("hosts.json")),
            secrets: secretsB,
            backendURL: backend,
            makeVaultClient: { VaultSyncClient(baseURL: $0, session: mockSession) }
        )
        appB.cloudSyncDebounceNanoseconds = 0
        appB.cloudNowMs = tick
        XCTAssertTrue(appB.profiles.isEmpty)

        _ = try appB.joinCloudSync(keyText: key.formatted)
        await appB.syncCloudNow()

        XCTAssertEqual(appB.profiles.count, 2, "Device B automatically imported all computers from the encrypted vault")
        let macB = try XCTUnwrap(appB.profiles.first { $0.apiKeyHead == macA.apiKeyHead })
        XCTAssertEqual(macB.name, "Mac Studio")
        XCTAssertEqual(try secretsB.get(macB.secretAccount), "mnpqrstu", "Device B stored synced tail into its own Keychain")
        appB.activate(macB, connect: false)
        XCTAssertTrue(appB.workspace?.workspace.blocks.contains { $0.kind == .note(title: "One-Scan Restore", text: "Computers + Notes synced together!") } == true)

        // Item 4: Device A renames Mac Studio -> Device B syncs and updates BOTH profile list & live session name!
        appA.rename(macA, to: "主力工作站 Mac")
        await appA.syncCloudNow()
        await appB.syncCloudNow()
        XCTAssertEqual(appB.profiles.first { $0.id == macB.id }?.name, "主力工作站 Mac")
        XCTAssertEqual(appB.sessions[macB.id]?.profile.name, "主力工作站 Mac")

        // Deleting a computer on Device A propagates deletion tombstone cleanly to Device B.
        appA.delete(extraA)
        await appA.syncCloudNow()
        await appB.syncCloudNow()
        XCTAssertEqual(appB.profiles.count, 1)
        XCTAssertNil(appB.profiles.first { $0.apiKeyHead == extraA.apiKeyHead })

        // Silent background poll with no server changes keeps status calm (never flashes `.syncing` or bumps rev).
        let statusBeforeSilent = appB.cloudSyncStatus
        await appB.syncCloudNow(silent: true)
        XCTAssertEqual(appB.cloudSyncStatus, statusBeforeSilent)

        // Removing locally + disconnecting Cloud Sync on Device B leaves Device A and the cloud vault completely intact!
        let remainingB = try XCTUnwrap(appB.profiles.first)
        await appB.deleteLocallyAndDisconnectCloudSync(remainingB)
        XCTAssertTrue(appB.profiles.isEmpty)
        XCTAssertFalse(appB.isCloudSyncEnabled)
        await appA.syncCloudNow()
        XCTAssertEqual(appA.profiles.count, 1, "local-only removal on Device B must NOT wipe Device A")
        XCTAssertEqual(appA.cloudSyncedComputerCount, 1)

        // Deleting the last computer across all synced devices empties both computer & workspace counts cleanly.
        appA.delete(macA)
        XCTAssertEqual(appA.cloudSyncedComputerCount, 0)
        XCTAssertEqual(appA.cloudSyncedWorkspaceCount, 0)
        await appA.syncCloudNow()
        XCTAssertEqual(appA.cloudSyncedComputerCount, 0)
        XCTAssertEqual(appA.cloudSyncedWorkspaceCount, 0)
    }

    func testLandscapeDraftControllerTracksCaretMidTextAndClearsCleanly() {
        let controller = LandscapeDraftController()
        let tv = UITextView(frame: CGRect(x: 0, y: 0, width: 240, height: 100))
        tv.inputView = UIView(frame: .zero)
        controller.textView = tv

        // Simulate pasting text -> caret automatically moves to end.
        controller.insert("hello world")
        XCTAssertEqual(controller.text, "hello world")
        XCTAssertEqual(tv.selectedRange, NSRange(location: 11, length: 0))

        // Move caret to middle ("hello| world") and insert -> caret follows mid-text edit!
        tv.selectedRange = NSRange(location: 5, length: 0)
        controller.insert(" 9vibe")
        XCTAssertEqual(controller.text, "hello 9vibe world")
        XCTAssertEqual(tv.selectedRange, NSRange(location: 11, length: 0))

        // Delete backward from middle -> deletes 'e' right before caret and moves caret back 1!
        controller.deleteBackward()
        XCTAssertEqual(controller.text, "hello 9vib world")
        XCTAssertEqual(tv.selectedRange, NSRange(location: 10, length: 0))

        // Select a word ("9vib") and delete -> deletes entire selection!
        tv.selectedRange = NSRange(location: 6, length: 4)
        controller.deleteBackward()
        XCTAssertEqual(controller.text, "hello  world")
        XCTAssertEqual(tv.selectedRange, NSRange(location: 6, length: 0))

        // Clear resets text and caret cleanly.
        controller.clear()
        XCTAssertEqual(controller.text, "")
        XCTAssertEqual(tv.selectedRange, NSRange(location: 0, length: 0))
    }

    func testDesktopScrollViewFillToWindowInPortraitAndLandscapeAndRestoresToFit() {
        final class ZoomDelegate: NSObject, UIScrollViewDelegate {
            weak var target: UIView?
            func viewForZooming(in scrollView: UIScrollView) -> UIView? { target }
        }

        let scroll = DesktopScrollView(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        let delegate = ZoomDelegate()
        delegate.target = scroll.contentView
        scroll.delegate = delegate

        var reportedZooms: [Double] = []
        scroll.onZoomChange = { reportedZooms.append($0) }

        // 16:9 remote Mac screen in portrait phone bounds: default fit shows full width with vertical letterboxing.
        scroll.setCanvas(pixelWidth: 1920, pixelHeight: 1080)
        scroll.layoutIfNeeded()
        XCTAssertEqual(scroll.autoZoomMode, .fit)
        XCTAssertEqual(scroll.zoomScale, scroll.fitScale, accuracy: 0.001)
        XCTAssertEqual(scroll.contentView.frame.width, 402, accuracy: 1.0)
        XCTAssertLessThan(scroll.contentView.frame.height, 400)

        // Maximize -> fillToWindow scales edge-to-edge across the ENTIRE portrait screen (zero black bars),
        // keeps minimumZoomScale at fitScale so pinch-out still works, and reports relative zoom for sharp host capture!
        scroll.fillToWindow(aroundPercent: CGPoint(x: 50, y: 50))
        XCTAssertEqual(scroll.autoZoomMode, .fill)
        XCTAssertEqual(scroll.zoomScale, scroll.fillScale, accuracy: 0.001)
        XCTAssertEqual(scroll.minimumZoomScale, scroll.fitScale, accuracy: 0.001)
        XCTAssertGreaterThanOrEqual(scroll.contentView.frame.height, 873.5)
        XCTAssertGreaterThanOrEqual(scroll.contentView.frame.width, 402)
        XCTAssertEqual(scroll.contentInset.top, 0, accuracy: 0.001)
        XCTAssertEqual(scroll.contentInset.left, 0, accuracy: 0.001)
        XCTAssertGreaterThan(scroll.contentOffset.x, 100, "horizontally centered on cursor")
        XCTAssertGreaterThan(reportedZooms.last ?? 0, 3.0, "host informed of fill zoom factor for crisp encoding")

        // Rotating to landscape while maximized automatically re-fills 100% of the landscape bounds!
        scroll.frame = CGRect(x: 0, y: 0, width: 874, height: 402)
        scroll.setNeedsLayout()
        scroll.layoutIfNeeded()
        XCTAssertEqual(scroll.autoZoomMode, .fill)
        XCTAssertEqual(scroll.zoomScale, scroll.fillScale, accuracy: 0.001)
        XCTAssertGreaterThanOrEqual(scroll.contentView.frame.width, 873.5)
        XCTAssertGreaterThanOrEqual(scroll.contentView.frame.height, 402)
        XCTAssertGreaterThan(scroll.contentOffset.y, 10, "vertically centered on cursor in landscape fill")

        // Restore -> fitToWindow resets back to fitScale and relative zoom 1.0!
        scroll.fitToWindow()
        XCTAssertEqual(scroll.autoZoomMode, .fit)
        XCTAssertEqual(scroll.zoomScale, scroll.fitScale, accuracy: 0.001)
        XCTAssertEqual(reportedZooms.last ?? 0, 1.0, accuracy: 0.01)

        // Theme-aware background updates both scroll view and content canvas cleanly (fixes Light/White theme mismatch).
        let dayBG = TerminalTheme.uiColor(AppTheme.day.background)
        scroll.setCanvasBackground(dayBG)
        XCTAssertEqual(scroll.backgroundColor, dayBG)
        XCTAssertEqual(scroll.contentView.backgroundColor, dayBG)
    }

    /// Roadmap 1.7: the part of the computer's display that shows is told once the picture stands still, with a margin.
    func testDesktopScrollViewTellsWhichPartShows() {
        final class ZoomDelegate: NSObject, UIScrollViewDelegate {
            weak var target: UIView?
            func viewForZooming(in scrollView: UIScrollView) -> UIView? { target }
        }
        let scroll = DesktopScrollView(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        let delegate = ZoomDelegate()
        delegate.target = scroll.contentView
        scroll.delegate = delegate
        var told: [DesktopVideoPacket.Region?] = []
        scroll.onRegion = { told.append($0) }
        scroll.setCanvas(pixelWidth: 1920, pixelHeight: 1080)
        scroll.layoutIfNeeded()
        XCTAssertNil(scroll.shownRegion, "the whole screen")

        // Twice the size: half the width shows, and all of the height (portrait), plus a quarter of the width on the open side.
        scroll.zoomScale = scroll.fitScale * 2
        scroll.contentOffset = CGPoint(x: 0, y: scroll.contentOffset.y)
        scroll.layoutIfNeeded()
        let left = try? XCTUnwrap(scroll.shownRegion)
        XCTAssertEqual(left?.x ?? -1, 0, accuracy: 0.002)
        XCTAssertEqual(left?.w ?? -1, 0.625, accuracy: 0.002)
        XCTAssertEqual(left?.y ?? -1, 0, accuracy: 0.002)
        XCTAssertEqual(left?.h ?? -1, 1, accuracy: 0.002)
        scroll.contentOffset = CGPoint(x: scroll.contentSize.width - scroll.bounds.width, y: scroll.contentOffset.y)
        scroll.layoutIfNeeded()
        XCTAssertEqual(scroll.shownRegion?.x ?? -1, 0.375, accuracy: 0.002)
        XCTAssertEqual(scroll.shownRegion?.w ?? -1, 0.625, accuracy: 0.002)

        let settled = expectation(description: "told after it stood still")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { settled.fulfill() }
        wait(for: [settled], timeout: 2)
        XCTAssertEqual(told.count, 1, "only where it stopped, not every step on the way: \(told)")
        XCTAssertEqual(told.last??.x ?? -1, 0.375, accuracy: 0.002)

        scroll.zoomScale = scroll.fitScale * 1.2
        scroll.layoutIfNeeded()
        XCTAssertNil(scroll.shownRegion, "a little larger is still the whole screen")
        let back = expectation(description: "told that all of it shows again")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { back.fulfill() }
        wait(for: [back], timeout: 2)
        XCTAssertEqual(told.count, 2)
        XCTAssertNil(told.last ?? .some(.init(x: 9, y: 9, w: 9, h: 9)))
    }

    func testFilesModelStage5RejectsTraversalNamesLocally() async {
        let model = FilesModel(files: RemoteFiles(connection: { nil }))
        let fakeEntry = RemoteFiles.Entry(name: "a.txt", path: "/work/a.txt", kind: .file, size: 1, modified: nil)
        let renamed = await model.rename(fakeEntry, to: "../evil.txt")
        XCTAssertFalse(renamed)
        XCTAssertEqual(model.notice, .invalidName)
    }

    func testFolderScopeIsolatesCanvasToCurrentFolderWithoutKillingPTYsOrSpawningBlankTerminals() async throws {
        let world = HostSessionTests.World()
        world.workspaces = [
            ["id": "ws-a", "name": "Alpha", "path": "/tmp/alpha"],
            ["id": "ws-b", "name": "Beta", "path": "/tmp/beta"],
        ]
        world.sessions = [
            ["id": "a1", "name": "Alpha 1", "workspaceId": "ws-a"],
            ["id": "a2", "name": "Alpha 2", "workspaceId": "ws-a"],
            ["id": "b1", "name": "Beta 1", "workspaceId": "ws-b"],
            ["id": "loose-1", "name": "Loose", "cwd": "/tmp"],
        ]

        let profiles = ProfileStore(url: dir.appendingPathComponent("hosts.json"))
        let app = AppModel(store: profiles, secrets: InMemorySecretStore(), timing: fast, makeWire: { _ in world.make() })
        let mac = try app.add(HostDraft(name: "Mac", address: "http://10.0.0.2:2308", key: "sk-abcd1234-qrstuvwx-mnpqrstu", hostKey: ""))
        let s = try XCTUnwrap(app.session(for: mac.id, connect: false))
        await s.connect()

        // Opening a terminal in Folder Alpha scopes Canvas STRICTLY to Alpha (only a1 & a2, never b1 or loose-1).
        app.openTerminal("a2", on: mac, workspaceFolderID: "ws-a")
        let ws = try XCTUnwrap(app.workspace)
        XCTAssertEqual(ws.folderScope, .folder(id: "ws-a"))
        XCTAssertEqual(ws.activeFolderName, "Alpha")
        let alphaSIDs = Set(ws.workspace.blocks.compactMap(\.kind.terminalSessionID))
        XCTAssertEqual(alphaSIDs, ["a1", "a2"])
        XCTAssertEqual(ws.workspace.focused, ws.workspace.holder(of: "a2"))

        // Switching to Folder Beta swaps Canvas strictly to Beta (only b1), keeping Alpha's PTYs alive on host!
        app.openTerminal("b1", on: mac, workspaceFolderID: "ws-b")
        XCTAssertEqual(ws.folderScope, .folder(id: "ws-b"))
        XCTAssertEqual(Set(ws.workspace.blocks.compactMap(\.kind.terminalSessionID)), ["b1"])
        XCTAssertEqual(ws.workspace.focused, ws.workspace.holder(of: "b1"))
        XCTAssertTrue(world.wires[0].emitted("deleteSession").isEmpty, "switching folders must never kill remote PTYs")
        XCTAssertTrue(world.wires[0].emitted("createSession").isEmpty, "switching folders must never spawn blank terminals")

        // Creating a terminal inside Canvas while scoped to Beta creates it INSIDE ws-b (never leaking to Other terminals).
        await ws.createTerminalInActiveScope()
        let createdPayload = try XCTUnwrap(world.wires[0].emitted("createSession").last?.first as? [String: Any])
        XCTAssertEqual(createdPayload["workspaceId"] as? String, "ws-b")
        XCTAssertEqual(createdPayload["cwd"] as? String, "/tmp/beta")
        XCTAssertEqual(ws.workspace.blocks.compactMap(\.kind.terminalSessionID).count, 2)
    }

    func testResumeHistoryItemOpensExactResumedSessionWithZeroBlankTerminalsEvenWhenOtherFoldersExceedMaxBlocks() async throws {
        let world = HostSessionTests.World()
        world.workspaces = [
            ["id": "ws-huge", "name": "Huge", "path": "/tmp/huge"],
            ["id": "ws-target", "name": "Target", "path": "/tmp/target"],
        ]
        // 26 terminals in another folder (> Workspace.maxBlocks == 24) + 1 in target folder.
        var hostSessions: [[String: Any]] = (1...26).map { i in
            ["id": "huge-\(i)", "name": "Huge \(i)", "workspaceId": "ws-huge"]
        }
        hostSessions.append(["id": "target-1", "name": "Existing Target", "workspaceId": "ws-target"])
        world.sessions = hostSessions

        // Seed a stale saved workspace on disk containing dead session IDs (classic trigger for phantom blank terminals!).
        let profiles = ProfileStore(url: dir.appendingPathComponent("hosts.json"))
        let app = AppModel(store: profiles, secrets: InMemorySecretStore(), timing: fast, makeWire: { _ in world.make() })
        let mac = try app.add(HostDraft(name: "Mac", address: "http://10.0.0.2:2308", key: "sk-abcd1234-qrstuvwx-mnpqrstu", hostKey: ""))
        let wsStore = WorkspaceStore(beside: profiles)
        var staleSaved = Workspace.starting(with: .terminal(sessionID: "dead-old-1"))
        _ = staleSaved.add(.terminal(sessionID: "dead-old-2"))
        _ = staleSaved.add(.terminal(sessionID: "dead-old-3"))
        try wsStore.save(staleSaved, for: mac.id)

        let s = try XCTUnwrap(app.session(for: mac.id, connect: false))
        await s.connect()

        // Tap Resume on a past Claude conversation inside ws-target.
        let historyItem = TerminalSession.AgentHistoryItem(
            agent: "claude",
            sessionId: "conv-xyz",
            title: "Fix deploy bug",
            cwd: "/tmp/target",
            updatedAt: Date().timeIntervalSince1970 * 1000,
            resume: "claude --resume conv-xyz",
            isLive: false
        )
        let resumedID = await s.resumeHistoryItem(historyItem, workspaceId: "ws-target", cwd: "/tmp/target")
        let createdID = try XCTUnwrap(resumedID)
        app.openTerminal(createdID, on: mac, workspaceFolderID: "ws-target")
        try await Task.sleep(nanoseconds: 80_000_000)

        // Exactly ONE session created (the resumed one) — ZERO phantom blank terminals!
        XCTAssertEqual(world.wires[0].emitted("createSession").count, 1, "must create ONLY the single resumed session, zero blank terminals")
        let ws = try XCTUnwrap(app.workspace)
        XCTAssertEqual(ws.folderScope, .folder(id: "ws-target"))
        let canvasSIDs = Set(ws.workspace.blocks.compactMap(\.kind.terminalSessionID))
        XCTAssertEqual(canvasSIDs, ["target-1", createdID], "Canvas shows ONLY ws-target sessions")
        let resumedBlockID = try XCTUnwrap(ws.workspace.holder(of: createdID, on: nil))
        XCTAssertEqual(ws.workspace.focused, resumedBlockID, "resumed session must be opened and focused immediately")

        // Binding the resumed pane sends the resume command cleanly.
        let sink = HostSessionTests.Sink()
        let pane = try XCTUnwrap(ws.pane(for: resumedBlockID))
        await pane.bind(sink: sink, cols: 80, rows: 24)
        try await Task.sleep(nanoseconds: 450_000_000)
        let sentInputs = world.wires[0].emitted("input").compactMap { ($0.first as? [String: Any])?["data"] as? String }
        XCTAssertTrue(sentInputs.contains("claude --resume conv-xyz\r"), "resumed session must run its resume command")
    }

    func testTerminalContainerDefaultsAtBottomShowsJumpButtonWhenScrolledUpAndJumpsBack() {
        let termView = HostTerminalView(frame: CGRect(x: 0, y: 0, width: 360, height: 480),
                                        font: .monospacedSystemFont(ofSize: 14, weight: .regular))
        let container = TerminalContainerView(terminalView: termView)
        container.frame = CGRect(x: 0, y: 0, width: 384, height: 490)
        container.layoutIfNeeded()
        termView.layoutIfNeeded()

        // Feed 150 lines to create real scrollback taller than the viewport.
        let bulk = (1...150).map { "line-\($0) conversation output\r\n" }.joined()
        termView.feed(text: bulk)
        termView.scrollToBottom(animated: false)
        termView.layoutIfNeeded()

        XCTAssertGreaterThan(termView.maxScrollOffsetY, 100, "150 lines must produce scrollable history")
        XCTAssertEqual(termView.contentOffset.y, termView.maxScrollOffsetY, accuracy: 2.0, "defaults at very bottom")
        XCTAssertFalse(termView.isScrolledFromBottom)
        XCTAssertTrue(container.scrollToBottomButton.isHidden, "jump button stays hidden at bottom")

        // User scrolls up to read earlier history -> jump-to-bottom button appears immediately!
        termView.contentOffset = CGPoint(x: 0, y: 0)
        XCTAssertTrue(termView.isScrolledFromBottom)
        XCTAssertFalse(container.scrollToBottomButton.isHidden, "scrolling up reveals the jump-to-bottom button")

        // Jump button must be compact icon-only (no text label) and translucent so terminal text stays readable behind it.
        XCTAssertNil(container.scrollToBottomButton.configuration?.title, "jump button must not display text")
        XCTAssertNil(container.scrollToBottomButton.configuration?.attributedTitle, "jump button must not display attributed text")
        XCTAssertNotNil(container.scrollToBottomButton.configuration?.image, "jump button keeps its down-arrow icon")
        XCTAssertLessThanOrEqual(TerminalContainerView.jumpButtonSize, 38)
        XCTAssertLessThan(TerminalContainerView.jumpButtonVisibleAlpha, 0.70, "jump button stays highly translucent")

        // Tapping jump-to-bottom snaps back to the very bottom and hides the button.
        termView.scrollToBottom(animated: false)
        XCTAssertEqual(termView.contentOffset.y, termView.maxScrollOffsetY, accuracy: 2.0)
        XCTAssertFalse(termView.isScrolledFromBottom)
    }

    func testPreserveNativeCLIColorsAndThemeContrastKeepTerminalTextCrispAndNonGray() {
        let s = TerminalSettings()
        let prevPreserve = s.preserveNativeCLIColors
        let prevMode = s.appearanceMode
        let prevDay = s.dayThemeID
        let prevNight = s.nightThemeID
        defer {
            s.preserveNativeCLIColors = prevPreserve
            s.appearanceMode = prevMode
            s.dayThemeID = prevDay
            s.nightThemeID = prevNight
        }

        // Toggle persists across instances.
        s.preserveNativeCLIColors = false
        XCTAssertFalse(TerminalSettings().preserveNativeCLIColors)
        s.preserveNativeCLIColors = true
        XCTAssertTrue(TerminalSettings().preserveNativeCLIColors)

        // Assigning a theme to the non-active slot under Follow System preserves `.system` mode.
        s.appearanceMode = .system
        s.systemIsLight = false
        let everforestLight = TerminalTheme.byID("everforest-light")!
        s.assign(everforestLight, to: .day)
        XCTAssertEqual(s.appearanceMode, .system)
        XCTAssertEqual(s.dayThemeID, "everforest-light")

        // Every built-in theme must maintain strong foreground/background luminance contrast (never washed-out gray)
        // and vivid non-gray bright ANSI colors (e.g. Solarized Light bright green/cyan/blue).
        func luminance(_ hex: UInt32) -> Double {
            let r = Double((hex >> 16) & 0xFF) / 255.0
            let g = Double((hex >> 8) & 0xFF) / 255.0
            let b = Double(hex & 0xFF) / 255.0
            return 0.2126 * r + 0.7152 * g + 0.0722 * b
        }
        for theme in TerminalTheme.catalog {
            for keepCLI in [false, true] {
                let bgL = luminance(theme.background)
                let fgL = luminance(theme.effectiveForegroundHex(preserveNativeCLIColors: keepCLI))
                XCTAssertGreaterThan(abs(fgL - bgL), 0.45, "\(theme.id) (keepCLI=\(keepCLI)) must have high fg/bg contrast")
                let palette = theme.effectiveANSIHex(preserveNativeCLIColors: keepCLI)
                XCTAssertEqual(palette.count, 16)
                // ANSI 15 (bright white) must also stay clearly legible against the window background.
                XCTAssertGreaterThan(abs(luminance(palette[15]) - bgL), 0.45, "\(theme.id) ANSI 15 must never blend into background")
            }
        }

        // Native CLI mode preserves distinct high-contrast ANSI colors while keeping the chosen theme's window background.
        let solarized = TerminalTheme.byID("solarized-light")!
        XCTAssertEqual(solarized.effectiveForegroundHex(preserveNativeCLIColors: true), TerminalTheme.nativeCLILightForeground)
        XCTAssertEqual(solarized.effectiveANSIHex(preserveNativeCLIColors: true), TerminalTheme.nativeCLILightANSI)
        let apprentice = TerminalTheme.byID("apprentice")!
        XCTAssertEqual(apprentice.effectiveForegroundHex(preserveNativeCLIColors: true), TerminalTheme.nativeCLIDarkForeground)
        XCTAssertEqual(apprentice.effectiveANSIHex(preserveNativeCLIColors: true), TerminalTheme.nativeCLIDarkANSI)

        // HostTerminalView updates layer.backgroundColor, nativeForegroundColor, selectedTextForegroundColor and
        // preserves its applied colors across theme switches AND full RIS (\e c) reset!
        let termView = HostTerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 120),
                                        font: .monospacedSystemFont(ofSize: 15, weight: .regular))
        termView.layoutIfNeeded()
        termView.applyTerminalColors(
            background: solarized.backgroundColor,
            foreground: solarized.effectiveForegroundColor(preserveNativeCLIColors: true),
            palette: solarized.effectiveSwiftTermPalette(preserveNativeCLIColors: true),
            caret: solarized.accentColor,
            selectionBackground: solarized.selectionColor,
            isLight: solarized.isLight
        )
        XCTAssertEqual(termView.layer.backgroundColor, solarized.backgroundColor.cgColor, "layer background must match terminal theme")
        XCTAssertEqual(termView.nativeForegroundColor, solarized.effectiveForegroundColor(preserveNativeCLIColors: true))
        XCTAssertEqual(termView.selectedTextForegroundColor, solarized.effectiveForegroundColor(preserveNativeCLIColors: true))

        // Full terminal reset + reapply keeps theme foreground/background intact (never falls back to SwiftTerm's #8A8A8A default gray).
        termView.feed(text: "\u{1B}c")
        termView.reapplyTerminalColorsIfNeeded()
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        termView.nativeForegroundColor.getRed(&r, green: &g, blue: &b, alpha: &a)
        XCTAssertLessThan(r, 0.2, "light theme foreground stays crisp dark ink after reset, not gray")
    }

    func testRemoteDesktopModelKeepsStreamWarmAndCachedFrameAcrossTabSwitchesWithZeroReconnectOverlay() async throws {
        let world = HostSessionTests.World()
        let s = session(world)
        await s.connect()
        let model = s.tabDesktopModel
        model.hiddenGraceSeconds = 0.08

        model.appeared(hidden: false)
        model.viewportChanged(width: 390, dpr: 3)
        // Before Frame 1 arrives, notice is `.connecting` (clean pixel progress UI).
        XCTAssertEqual(model.notice, .connecting)

        // Simulate host sending screen-dimensions + Frame 1 tile -> transitions to `.streaming` and caches frame.
        world.wires[0].deliver("screen-dimensions", [[
            "width": 1280, "height": 720, "tileWidth": 640, "tileHeight": 360,
            "tileCount": 4, "scaleFactor": 1.0, "originalWidth": 1280, "originalHeight": 720
        ]])
        // Build a valid `tiles-bin-v2` packet with 1 tile so RemoteDesktopSession enters `.streaming`.
        var packet = Data()
        func appendLE(_ v: UInt32) { var le = v.littleEndian; packet.append(Data(bytes: &le, count: 4)) }
        appendLE(1) // tileCount
        var tsBE = Double(1000.0).bitPattern.bigEndian
        packet.append(Data(bytes: &tsBE, count: 8))
        let imgBytes = Data([0xFF, 0xD8, 0xFF, 0xD9])
        appendLE(0); appendLE(0); appendLE(0); appendLE(64); appendLE(64); appendLE(UInt32(imgBytes.count)); appendLE(12345)
        packet.append(imgBytes)
        world.wires[0].deliver("tiles-bin-v2", [packet])
        try await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertEqual(model.desktopState, .streaming)
        XCTAssertTrue(model.hasCachedFrame)

        // Even if the user switches away briefly (< grace window), stream stays warm and notice stays `.none`!
        model.hiddenChanged(true)
        try await Task.sleep(nanoseconds: 20_000_000)
        model.hiddenChanged(false)
        XCTAssertEqual(model.notice, .none, "fast tab switch within grace window must show zero reconnecting overlay")

        // Even after waiting past the grace window so capture pauses to save battery, cached frame keeps notice == `.none`!
        model.hiddenChanged(true)
        try await Task.sleep(nanoseconds: 140_000_000)
        XCTAssertEqual(model.desktopState, .idle, "capture paused after grace window to save battery")
        XCTAssertTrue(model.hasCachedFrame)
        XCTAssertEqual(model.notice, .none, "cached desktop frame stays visible with zero reconnecting overlay")
        model.hiddenChanged(false)
        XCTAssertEqual(model.notice, .none, "returning after grace window shows cached frame seamlessly while refreshing")
    }
}

private final class FakeVaultStore: @unchecked Sendable {
    private let lock = NSLock()
    private var revision = 0
    private var ciphertext: String?
    private var updatedAt: Int64 = 0
    private var pendingConflict: (rev: Int, ct: String)?
    private var conflictsTriggered = 0

    func currentCiphertext() -> String? {
        lock.lock(); defer { lock.unlock() }
        return ciphertext
    }

    func conflictCount() -> Int {
        lock.lock(); defer { lock.unlock() }
        return conflictsTriggered
    }

    func armConflictOnNextPut(conflictRevision: Int, conflictCiphertext: String) {
        lock.lock(); defer { lock.unlock() }
        pendingConflict = (conflictRevision, conflictCiphertext)
    }

    func handle(method: String, body: Data) -> (Int, [String: Any]) {
        lock.lock(); defer { lock.unlock() }
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        switch method {
        case "GET":
            guard let ciphertext else {
                return (200, ["exists": false, "revision": 0])
            }
            return (200, ["exists": true, "revision": revision, "ciphertext": ciphertext, "updatedAt": updatedAt])
        case "PUT":
            guard let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let nextCipher = obj["ciphertext"] as? String else {
                return (400, ["error": "bad body"])
            }
            if let injected = pendingConflict {
                pendingConflict = nil
                revision = injected.rev + 1
                ciphertext = injected.ct
                updatedAt = now
                conflictsTriggered += 1
                return (409, [
                    "error": "conflict",
                    "exists": true,
                    "revision": revision,
                    "ciphertext": injected.ct,
                    "updatedAt": updatedAt
                ])
            }
            let baseRev = (obj["baseRevision"] as? Int) ?? 0
            if baseRev != revision {
                conflictsTriggered += 1
                return (409, [
                    "error": "conflict",
                    "exists": ciphertext != nil,
                    "revision": revision,
                    "ciphertext": ciphertext ?? "",
                    "updatedAt": updatedAt
                ])
            }
            revision += 1
            ciphertext = nextCipher
            updatedAt = now
            return (200, ["ok": true, "revision": revision, "updatedAt": updatedAt])
        case "DELETE":
            let existed = ciphertext != nil
            ciphertext = nil
            revision = 0
            return (200, ["ok": true, "deleted": existed])
        default:
            return (405, ["error": "method not allowed"])
        }
    }
}

private final class FakeVaultURLProtocol: URLProtocol {
    nonisolated(unsafe) static var store: FakeVaultStore?

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.path == "/api/vault/workspace"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let client, let url = request.url, let store = Self.store else { return }
        // Verify auth signature headers are always attached.
        let hasAuth = request.value(forHTTPHeaderField: "x-9vibe-vault-pub") != nil
            && request.value(forHTTPHeaderField: "x-9vibe-vault-ts") != nil
            && request.value(forHTTPHeaderField: "x-9vibe-vault-sig") != nil
        let (code, payload): (Int, [String: Any])
        if !hasAuth {
            (code, payload) = (401, ["error": "missing auth headers"])
        } else {
            let body = Self.readBody(from: request)
            (code, payload) = store.handle(method: request.httpMethod ?? "GET", body: body)
        }
        let data = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data()
        let resp = HTTPURLResponse(url: url, statusCode: code, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        client.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        client.urlProtocol(self, didLoad: data)
        client.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private static func readBody(from request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var out = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let n = stream.read(&buf, maxLength: buf.count)
            if n <= 0 { break }
            out.append(buf, count: n)
        }
        return out
    }
}

@MainActor
final class RemoteDesktopVerticalCenteringAndAgentIconTests: XCTestCase {
    func testPortraitTabsRemoteDesktopCentersToScreenMidpoint() {
        // iPhone 16 Pro portrait (393x852): stacked Canvas top bar + sub-bar + RemoteDesktop topBar -> minY = 179pt,
        // bottom safe area = 34pt -> boundsHeight = 639pt, 16:10 remote desktop fitted height = 246pt.
        let insets = DesktopScrollView.verticalInsets(
            contentHeight: 246,
            boundsHeight: 639,
            viewMinYInWindow: 179,
            windowHeight: 852,
            centerInWindowVertically: true
        )
        let pictureCenterYInWindow = 179 + insets.top + 246 / 2
        XCTAssertEqual(pictureCenterYInWindow, 426, accuracy: 0.5, "Remote desktop should be vertically centered on screen")
        XCTAssertEqual(insets.top + insets.bottom, 639 - 246, accuracy: 0.5)
    }

    func testPortraitTabsVerticalCenteringClampsAboveTopBar() {
        // If top bars are very tall or picture is tall, top inset clamps at 0 instead of pushing under top bar.
        let insets = DesktopScrollView.verticalInsets(
            contentHeight: 420,
            boundsHeight: 480,
            viewMinYInWindow: 300,
            windowHeight: 800,
            centerInWindowVertically: true
        )
        XCTAssertEqual(insets.top, 0, accuracy: 0.01)
        XCTAssertEqual(insets.bottom, 60, accuracy: 0.01)
    }

    func testWindowModeCentersWithinOwnBoundsWhenFlagIsOff() {
        let insets = DesktopScrollView.verticalInsets(
            contentHeight: 200,
            boundsHeight: 400,
            viewMinYInWindow: 250,
            windowHeight: 852,
            centerInWindowVertically: false
        )
        XCTAssertEqual(insets.top, 100, accuracy: 0.01)
        XCTAssertEqual(insets.bottom, 100, accuracy: 0.01)
    }

    func testAgentKindRecognizesAllT3Providers() {
        XCTAssertEqual(AgentKind.from(agent: "claude"), .claude)
        XCTAssertEqual(AgentKind.from(agent: "codex"), .codex)
        XCTAssertEqual(AgentKind.from(agent: "openai"), .codex)
        XCTAssertEqual(AgentKind.from(agent: "antigravity"), .antigravity)
        XCTAssertEqual(AgentKind.from(agent: "agy"), .antigravity)
        XCTAssertEqual(AgentKind.from(agent: "opencode"), .opencode)
        XCTAssertEqual(AgentKind.from(agent: "cursor"), .cursor)
        XCTAssertEqual(AgentKind.from(agent: "grok"), .grok)
        XCTAssertEqual(AgentKind.from(agent: "gemini"), .gemini)
        XCTAssertEqual(AgentKind.from(agent: "kimi"), .kimi)
        XCTAssertEqual(AgentKind.from(agent: nil, title: "zsh"), .terminal)
    }

    func testSetFolderScopePreservesDesktopFocusWhenAddingScopedTerminals() async throws {
        let profile = HostProfile(
            id: UUID(),
            name: "Mac",
            serverURL: URL(string: "http://10.0.0.2:2308")!,
            apiKeyHead: "sk-abcd1234-qrstuvwx",
            hostX25519: nil,
            addedAt: Date()
        )
        let world = HostSessionTests.World()
        world.workspaces = [["id": "ws-1", "name": "remotecoding", "path": "/tmp/remotecoding"]]
        world.sessions = [["id": "session-1", "name": "1. ios app", "workspaceId": "ws-1"]]
        let secrets = InMemorySecretStore()
        try secrets.set("mnpqrstu", for: profile.secretAccount)
        let fast = HostSession.Timing(openTimeout: 0.3, probeTimeout: 0.2, reconnectDelays: [0.02])
        let s = HostSession(profile: profile, deviceId: "ios-test", secrets: secrets, makeWire: { _ in world.make() }, timing: fast)
        await s.connect()

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ws-desk-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = WorkspaceStore(directory: dir)

        var saved = Workspace.starting(with: .note(title: "便签", text: "notes"))
        saved.mode = .tabs
        let desktopID = try XCTUnwrap(saved.add(.desktop))
        saved.focus(desktopID)
        try store.save(saved, for: profile.id)

        let model = WorkspaceModel(session: s, store: store)
        model.setFolderScope(.folder(id: "ws-1"), preservingFocusOn: nil)

        XCTAssertEqual(model.workspace.activeTabID, desktopID, "Activating folder scope on cold start must keep focus on Remote Desktop")
        XCTAssertEqual(model.workspace.focused, desktopID)
        XCTAssertTrue(model.workspace.blocks.contains { $0.kind == .terminal(sessionID: "session-1") })
    }

    func testRemoteDesktopStartsImmediatelyOnColdStartBeforeViewportMeasures() async throws {
        let profile = HostProfile(
            id: UUID(),
            name: "Mac",
            serverURL: URL(string: "http://10.0.0.2:2308")!,
            apiKeyHead: "sk-abcd1234-qrstuvwx",
            hostX25519: nil,
            addedAt: Date()
        )
        let world = HostSessionTests.World()
        let secrets = InMemorySecretStore()
        try secrets.set("mnpqrstu", for: profile.secretAccount)
        let fast = HostSession.Timing(openTimeout: 0.3, probeTimeout: 0.2, reconnectDelays: [0.02])
        let s = HostSession(profile: profile, deviceId: "ios-test", secrets: secrets, makeWire: { _ in world.make() }, timing: fast)
        await s.connect()
        XCTAssertEqual(s.phase, .connected)

        let desktopModel = s.canvasDesktopModel
        let token = UUID()
        // Simulate cold-start Canvas appearance BEFORE UIKit DesktopScrollView.layoutSubviews reports bounds.
        desktopModel.appeared(token: token, hidden: false)
        XCTAssertEqual(desktopModel.desktopState, .waitingForHost, "Must start streaming immediately without blocking on viewer != nil")

        // Once layoutSubviews reports actual container width, viewport updates cleanly without resetting the stream.
        desktopModel.viewportChanged(width: 393, dpr: 3)
        XCTAssertEqual(desktopModel.desktopState, .waitingForHost)
        desktopModel.disappeared(token: token)
    }

    func testDesktopSurfaceHidesLocalCursorWhenHostAlreadyCapturesHardwareCursor() async throws {
        let profile = HostProfile(
            id: UUID(),
            name: "Mac",
            serverURL: URL(string: "http://10.0.0.2:2308")!,
            apiKeyHead: "sk-abcd1234-qrstuvwx",
            hostX25519: nil,
            addedAt: Date()
        )
        let world = HostSessionTests.World()
        let secrets = InMemorySecretStore()
        try secrets.set("mnpqrstu", for: profile.secretAccount)
        let fast = HostSession.Timing(openTimeout: 0.3, probeTimeout: 0.2, reconnectDelays: [0.02])
        let s = HostSession(profile: profile, deviceId: "ios-test", secrets: secrets, makeWire: { _ in world.make() }, timing: fast)
        await s.connect()

        let model = RemoteDesktopModel(host: s)
        model.mode = .touchpad
        let scrollView = DesktopScrollView(frame: CGRect(x: 0, y: 0, width: 390, height: 700))
        let coordinator = DesktopSurface(model: model).makeCoordinator()
        coordinator.attach(to: scrollView)

        let macScreen = RemoteDesktopSession.ScreenInfo(
            width: 2992, height: 1934, tileWidth: 128, tileHeight: 128, tileCount: 384,
            scaleFactor: 1, originalWidth: 1496, originalHeight: 967, cursorCaptured: false
        )
        coordinator.update(mode: .touchpad, screen: macScreen, fitRequest: 0, fillRequest: 0, zoomRequest: nil, keyboardVisible: false, streaming: true)
        XCTAssertFalse(scrollView.cursorView.isHidden, "Touchpad mode shows MacPointerView when host frame omits OS cursor")

        let fallbackScreen = RemoteDesktopSession.ScreenInfo(
            width: 2992, height: 1934, tileWidth: 128, tileHeight: 128, tileCount: 384,
            scaleFactor: 1, originalWidth: 1496, originalHeight: 967, cursorCaptured: true
        )
        coordinator.update(mode: .touchpad, screen: fallbackScreen, fitRequest: 0, fillRequest: 0, zoomRequest: nil, keyboardVisible: false, streaming: true)
        XCTAssertTrue(scrollView.cursorView.isHidden, "Must hide MacPointerView when host frame already captures OS cursor")

        coordinator.update(mode: .direct, screen: macScreen, fitRequest: 0, fillRequest: 0, zoomRequest: nil, keyboardVisible: false, streaming: true)
        XCTAssertTrue(scrollView.cursorView.isHidden, "Direct mode always hides local pointer")
        coordinator.teardown()
    }

    func testSharedRemoteDesktopSessionAcrossTabAndCanvasNeverStallsOrDropsMouseMoves() async throws {
        let profile = HostProfile(
            id: UUID(),
            name: "Mac",
            serverURL: URL(string: "http://10.0.0.2:2308")!,
            apiKeyHead: "sk-abcd1234-qrstuvwx",
            hostX25519: nil,
            addedAt: Date()
        )
        let world = HostSessionTests.World()
        let secrets = InMemorySecretStore()
        try secrets.set("mnpqrstu", for: profile.secretAccount)
        let fast = HostSession.Timing(openTimeout: 0.3, probeTimeout: 0.2, reconnectDelays: [0.02])
        let s = HostSession(profile: profile, deviceId: "ios-test", secrets: secrets, makeWire: { _ in world.make() }, timing: fast)
        await s.connect()

        func makeTilePacket(ts: Double) -> Data {
            var packet = Data()
            func appendLE(_ v: UInt32) { var le = v.littleEndian; packet.append(Data(bytes: &le, count: 4)) }
            appendLE(1)
            var tsBE = ts.bitPattern.bigEndian
            packet.append(Data(bytes: &tsBE, count: 8))
            let imgBytes = Data([0xFF, 0xD8, 0xFF, 0xD9])
            appendLE(0); appendLE(0); appendLE(0); appendLE(64); appendLE(64); appendLE(UInt32(imgBytes.count)); appendLE(12345)
            packet.append(imgBytes)
            return packet
        }

        let tabModel = s.tabDesktopModel
        let canvasModel = s.canvasDesktopModel
        tabModel.hiddenGraceSeconds = 0.05
        canvasModel.hiddenGraceSeconds = 0.05

        // 1. Start standalone Remote Desktop tab; verify Accessibility warning state + mouse move transmission.
        tabModel.appeared(hidden: false)
        tabModel.viewportChanged(width: 393, dpr: 3)
        world.wires[0].deliver("screen-dimensions", [[
            "width": 1280, "height": 720, "tileWidth": 640, "tileHeight": 360,
            "tileCount": 4, "scaleFactor": 1.0, "originalWidth": 1280, "originalHeight": 720,
            "cursorCaptured": false, "inputControlAllowed": false
        ]])
        world.wires[0].deliver("tiles-bin-v2", [makeTilePacket(ts: 100)])
        try await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertTrue(tabModel.isStreaming)
        XCTAssertTrue(tabModel.isMacInputBlockedByAccessibility, "Should detect missing Mac Accessibility permission")

        world.wires[0].deliver("screen-dimensions", [[
            "width": 1280, "height": 720, "tileWidth": 640, "tileHeight": 360,
            "tileCount": 4, "scaleFactor": 1.0, "originalWidth": 1280, "originalHeight": 720,
            "cursorCaptured": false, "inputControlAllowed": true
        ]])
        XCTAssertFalse(tabModel.isMacInputBlockedByAccessibility, "Accessibility warning clears immediately once granted")

        // 2. Canvas desktop block takes over and then pauses after grace window: tabModel must NOT remain stuck in stale `.streaming`.
        tabModel.hiddenChanged(true)
        canvasModel.appeared(hidden: false)
        XCTAssertEqual(tabModel.desktopState, .idle, "Previous owner must immediately leave .streaming when another desktop view takes over")
        canvasModel.hiddenChanged(true)
        try await Task.sleep(nanoseconds: 90_000_000)
        XCTAssertEqual(canvasModel.desktopState, .idle)

        // 3. Returning to standalone Remote Desktop tab MUST restart `start-streaming` and deliver live `mouse-move` events!
        let startsBefore = world.wires[0].emitted("start-streaming").count
        tabModel.hiddenChanged(false)
        let startsAfter = world.wires[0].emitted("start-streaming").count
        XCTAssertGreaterThan(startsAfter, startsBefore, "Returning to Remote Desktop tab must restart stream instead of stalling on stale state")

        world.wires[0].deliver("screen-dimensions", [[
            "width": 1280, "height": 720, "tileWidth": 640, "tileHeight": 360,
            "tileCount": 4, "scaleFactor": 1.0, "originalWidth": 1280, "originalHeight": 720,
            "cursorCaptured": false, "inputControlAllowed": true
        ]])
        world.wires[0].deliver("tiles-bin-v2", [makeTilePacket(ts: 200)])
        try await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertTrue(tabModel.isStreaming)

        let movesBefore = world.wires[0].emitted("mouse-move").count
        tabModel.setCursor(x: 42, y: 68)
        let movesAfter = world.wires[0].emitted("mouse-move").count
        XCTAssertGreaterThan(movesAfter, movesBefore, "Moving pointer on iOS must emit mouse-move to host")

        tabModel.disappeared()
        canvasModel.disappeared()
    }

    func testFolderScopedCanvasPreservesAllLiveAgentSessionTabsAcrossHostAndCloudSync() async throws {
        let profile = HostProfile(
            id: UUID(),
            name: "Mac",
            serverURL: URL(string: "http://10.0.0.2:2308")!,
            apiKeyHead: "sk-abcd1234-qrstuvwx",
            hostX25519: nil,
            addedAt: Date()
        )
        let world = HostSessionTests.World()
        world.sessions = [
            ["id": "zk-1", "name": "Zhimakankan 1", "workspaceId": "ws-zk", "workspacePath": "/Users/test/zk", "agent": "claude"],
            ["id": "zk-2", "name": "Zhimakankan 2", "workspaceId": "ws-zk", "workspacePath": "/Users/test/zk", "agent": "codex"],
            ["id": "rc-1", "name": "RemoteCoding 1", "workspaceId": "ws-rc", "workspacePath": "/Users/test/rc", "agent": "antigravity"],
            ["id": "rc-2", "name": "RemoteCoding 2", "workspaceId": "ws-rc", "workspacePath": "/Users/test/rc", "agent": "antigravity"],
            ["id": "rc-3", "name": "RemoteCoding 3", "workspaceId": "ws-rc", "workspacePath": "/Users/test/rc", "agent": "claude"]
        ]
        let secrets = InMemorySecretStore()
        try secrets.set("mnpqrstu", for: profile.secretAccount)
        let fast = HostSession.Timing(openTimeout: 0.3, probeTimeout: 0.2, reconnectDelays: [0.02])
        let s = HostSession(profile: profile, deviceId: "ios-test", secrets: secrets, makeWire: { _ in world.make() }, timing: fast)
        await s.connect()

        let model = WorkspaceModel(session: s, store: nil)
        _ = model.add(.files(path: "/Users/test/rc"))
        model.addNote(title: "Todo", text: "Check sync")
        model.setFolderScope(.folder(id: "ws-rc"), preservingFocusOn: "rc-2")

        let initialRCBlockIDs = Dictionary(uniqueKeysWithValues: model.workspace.blocks.compactMap { b -> (String, UUID)? in
            guard let sid = b.kind.terminalSessionID else { return nil }
            return (sid, b.id)
        })
        XCTAssertEqual(Set(initialRCBlockIDs.keys), ["rc-1", "rc-2", "rc-3"])
        let rc2BlockID = try XCTUnwrap(initialRCBlockIDs["rc-2"])
        XCTAssertEqual(model.workspace.activeTabID, rc2BlockID)

        // Build a remote / cloud workspace layout holding ONLY `.files`, `.note`, and the OTHER folder's (`ws-zk`) sessions!
        var otherFolderWorkspace = Workspace(mode: .tabs)
        let filesID = try XCTUnwrap(model.workspace.blocks.first(where: { if case .files = $0.kind { return true } else { return false } })?.id)
        let noteID = try XCTUnwrap(model.workspace.blocks.first(where: { $0.kind.isNote })?.id)
        _ = otherFolderWorkspace.add(.files(path: "/Users/test/zk"), id: filesID)
        _ = otherFolderWorkspace.add(.note(title: "Todo", text: "Updated note"), id: noteID)
        _ = otherFolderWorkspace.add(.terminal(sessionID: "zk-1"))
        _ = otherFolderWorkspace.add(.terminal(sessionID: "zk-2"))

        // 1. Simulate periodic 10s Cloud Vault sync (`applyCloudWorkspace`) while user is reading `rc-2`:
        model.applyCloudWorkspace(otherFolderWorkspace, state: WorkspaceSyncState(revision: 10, layoutUpdatedAt: 99_999_999))
        let afterCloudTerminalIDs = Set(model.workspace.blocks.compactMap(\.kind.terminalSessionID))
        XCTAssertEqual(afterCloudTerminalIDs, ["rc-1", "rc-2", "rc-3"], "Cloud sync with another folder's layout must NEVER wipe active folder session tabs to [.files, .note]")
        XCTAssertEqual(model.workspace.holder(of: "rc-2", on: nil), rc2BlockID, "Active session block UUID must stay stable so scroll state never resets")
        XCTAssertEqual(model.workspace.activeTabID, rc2BlockID, "Active tab focus must stay on rc-2")

        // 2. Simulate host `workspace:updated` broadcast with `otherFolderWorkspace`:
        let remoteDoc = WorkspaceSync.extractPrimaryDocument(
            workspace: otherFolderWorkspace,
            state: WorkspaceSyncState(revision: 12, layoutUpdatedAt: 120_000_000),
            deviceId: "other-device",
            now: 120_000_000
        )
        let docData = try JSONEncoder().encode(remoteDoc)
        model.applyRemoteUpdate(RemoteWorkspaceSync.LiveUpdate(revision: 12, originDeviceId: "other-device", docData: docData))

        let afterRemoteTerminalIDs = Set(model.workspace.blocks.compactMap(\.kind.terminalSessionID))
        XCTAssertEqual(afterRemoteTerminalIDs, ["rc-1", "rc-2", "rc-3"], "Host workspace sync must preserve all live session tabs in active folder")
        XCTAssertEqual(model.workspace.activeTabID, rc2BlockID)

        model.tearDownPanes()
    }

    func testConversationModelPaginationLimitsReachFullHistoryCeiling() {
        XCTAssertEqual(ConversationModel.baseItemLimit, 600)
        XCTAssertEqual(ConversationModel.maxItemLimit, 20000)
        XCTAssertEqual(ConversationModel.nextItemLimit(after: 300), 1000)
        XCTAssertEqual(ConversationModel.nextItemLimit(after: 1000), 3500)
        XCTAssertEqual(ConversationModel.nextItemLimit(after: 3500), 10000)
        XCTAssertEqual(ConversationModel.nextItemLimit(after: 10000), 20000)
    }
}

// MARK: 1.6: from a session to its window, typing that is followed

extension WorkspaceModelTests {
    /// A tab desktop model that streams from a Mac which can say where things are.
    private func assistedDesktop(_ world: HostSessionTests.World, windows: [[String: Any]]) async throws -> (HostSession, RemoteDesktopModel) {
        let s = session(world)
        await s.connect()
        let wire = world.wires[0]
        let earlier = wire.ackReply
        wire.ackReply = { event, items in
            switch event {
            case "desktop-windows": [["windows": windows] as [String: Any]]
            case "desktop-show": [["shown": ["monitorIndex": 0, "rect": ["x": 10, "y": 20, "w": 50, "h": 60]]] as [String: Any]]
            default: earlier?(event, items)
            }
        }
        let model = s.tabDesktopModel
        model.appeared(hidden: false)
        model.viewportChanged(width: 390, dpr: 3)
        wire.deliver("screen-dimensions", [[
            "width": 1280, "height": 720, "tileWidth": 640, "tileHeight": 360, "tileCount": 4, "scaleFactor": 1.0,
            "originalWidth": 1280, "originalHeight": 720, "clickAtOnce": true, "assist": ["width": 1280, "height": 720]
        ] as [String: Any]])
        var packet = Data()
        func appendLE(_ v: UInt32) { var le = v.littleEndian; packet.append(Data(bytes: &le, count: 4)) }
        appendLE(1)
        var ts = Double(1000).bitPattern.bigEndian
        packet.append(Data(bytes: &ts, count: 8))
        let image = Data([0xFF, 0xD8, 0xFF, 0xD9])
        appendLE(0); appendLE(0); appendLE(0); appendLE(64); appendLE(64); appendLE(UInt32(image.count)); appendLE(1)
        packet.append(image)
        wire.deliver("tiles-bin-v2", [packet])
        try await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertTrue(model.isStreaming)
        XCTAssertEqual(model.screen?.clickAtOnce, true)
        return (s, model)
    }

    func testGoingToTheWindowOfAProjectBringsItAndZoomsToIt() async throws {
        let world = HostSessionTests.World()
        let (_, model) = try await assistedDesktop(world, windows: [
            ["id": 1, "app": "Finder", "title": "Downloads"],
            ["id": 2, "app": "TAO", "bundle": "cc.9vibe.mac", "title": "9vibe"],
            ["id": 7, "app": "Code", "title": "DesktopZoom.swift — 9vibe"]
        ])
        model.goToWindow(of: ["/Users/me/src/9vibe/ios", "/Users/me/src/9vibe"])
        for _ in 0..<50 where model.zoomRequest == nil { try await Task.sleep(nanoseconds: 20_000_000) }
        let shown = world.wires[0].emitted("desktop-show").last?.first as? [String: Any]
        XCTAssertEqual(shown?["id"] as? Int, 7, "our own app's window is never the one for a project")
        XCTAssertEqual(model.zoomRequest?.reason, .window(DesktopRect(x: 10, y: 20, width: 50, height: 60)))
        XCTAssertNil(model.windowList)
    }

    func testNoWindowForTheProjectOpensTheListAndSaysWhich() async throws {
        let world = HostSessionTests.World()
        let (_, model) = try await assistedDesktop(world, windows: [["id": 1, "app": "Finder", "title": "Downloads"]])
        model.goToWindow(of: ["/Users/me/src/9vibe"])
        for _ in 0..<50 where model.windowList == nil { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(model.windowList?.missing, "9vibe")
        XCTAssertEqual(model.windowList?.windows.map(\.id), [1])
        XCTAssertTrue(world.wires[0].emitted("desktop-show").isEmpty)
    }

    func testTypingWhereTheComputerDoesNotSayFollowsTheLastClickAndEndsWithTheKeyboard() async throws {
        let world = HostSessionTests.World()
        let (_, model) = try await assistedDesktop(world, windows: [])
        model.autoZoom = true
        model.click(at: CGPoint(x: 40, y: 50))
        model.typingChanged(true)
        XCTAssertEqual((world.wires[0].emitted("typing-watch").last?.first as? [String: Any])?["on"] as? Bool, true)
        for _ in 0..<60 where model.zoomRequest == nil { try await Task.sleep(nanoseconds: 20_000_000) }
        guard case .typing(let place)? = model.zoomRequest?.reason else { return XCTFail("no typing zoom: \(String(describing: model.zoomRequest))") }
        XCTAssertEqual(place.rect.x, 40, accuracy: 0.001)
        XCTAssertEqual(place.rect.midY, 50, accuracy: 0.001)

        model.typingChanged(false)
        XCTAssertEqual(model.zoomRequest?.reason, .typingEnded)
        XCTAssertEqual((world.wires[0].emitted("typing-watch").last?.first as? [String: Any])?["on"] as? Bool, false)
    }

    func testTheSwitchForEnlargingStopsFollowingTyping() async throws {
        let world = HostSessionTests.World()
        let (_, model) = try await assistedDesktop(world, windows: [])
        model.autoZoom = false
        model.click(at: CGPoint(x: 40, y: 50))
        model.typingChanged(true)
        try await Task.sleep(nanoseconds: 750_000_000)
        XCTAssertNotEqual(model.zoomRequest.map { if case .typing = $0.reason { true } else { false } }, true)
        XCTAssertNotEqual((world.wires[0].emitted("typing-watch").last?.first as? [String: Any])?["on"] as? Bool, true)
        model.autoZoom = true
    }
}
