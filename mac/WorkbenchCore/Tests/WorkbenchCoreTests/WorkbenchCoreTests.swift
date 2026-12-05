import XCTest
import VibeProtocol
import VibeTransport
import VibeTransportTesting
@testable import VibeConversation
@testable import WorkbenchCore

final class PureLogicTests: XCTestCase {
    func testPairedThisMacDialsLoopbackWithoutBackendAndRemoteKeepsBackend() {
        let keys = HostKeys(ed25519: String(repeating: "A", count: 43) + "=", x25519: String(repeating: "B", count: 43) + "=")
        let backend = URL(string: "https://9vibe.cc")!
        let tunnel = URL(string: "https://x.trycloudflare.com")!
        let local = ComputerProfile.paired(apiKeyHead: "sk-abcd1234-qrstuvwx", tunnelURL: tunnel, hostKeys: keys, tempKey: "ABC123",
                                           name: "This Mac", kind: .thisMac, backendURL: backend)
        XCTAssertEqual(local.serverURL.absoluteString, "http://127.0.0.1:2308")
        XCTAssertNil(local.backendURL, "this Mac is reached on loopback, never through the backend")
        XCTAssertEqual(local.pendingTempKey, "ABC123")
        XCTAssertEqual(local.hostX25519, keys.x25519)
        XCTAssertEqual(local.hostEd25519, keys.ed25519)

        let remote = ComputerProfile.paired(apiKeyHead: "sk-abcd1234-qrstuvwx", tunnelURL: tunnel, hostKeys: keys, tempKey: "ABC123",
                                            name: "Studio", kind: .remote, backendURL: backend)
        XCTAssertEqual(remote.serverURL.absoluteString, "https://x.trycloudflare.com")
        XCTAssertEqual(remote.backendURL, backend)
    }

    func testComputerStoreRoundTripsAndMovesCorruptFileAside() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = ComputerStore(url: dir.appendingPathComponent("w.json"))
        let fresh = store.load()
        XCTAssertTrue(fresh.deviceId.hasPrefix("mac-"))
        XCTAssertTrue(fresh.computers.isEmpty)
        let profile = ComputerProfile(name: "Studio", kind: .remote, serverURL: URL(string: "https://a.example")!,
                                      apiKeyHead: "sk-abcd1234-qrstuvwx", backendURL: URL(string: "https://9vibe.cc")!)
        try store.save(.init(deviceId: fresh.deviceId, computers: [profile]))
        XCTAssertEqual(store.load(), .init(deviceId: fresh.deviceId, computers: [profile]))
        let attrs = try FileManager.default.attributesOfItem(atPath: store.url.path)
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)

        try Data("{not json".utf8).write(to: store.url)
        let recovered = store.load()
        XCTAssertTrue(recovered.computers.isEmpty)
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertTrue(names.contains { $0.contains("corrupt") }, "an unreadable file is kept aside, never overwritten")
    }

    func testAgentResolutionAndApprovalKeystrokes() {
        XCTAssertEqual(AgentKind.resolve("Claude"), .claude)
        XCTAssertEqual(AgentKind.resolve("claude-ui"), .claude)
        XCTAssertEqual(AgentKind.resolve("codex-ui"), .codex)
        XCTAssertEqual(AgentKind.resolve("antigravity-ui"), .antigravity)
        XCTAssertEqual(AgentKind.resolve("agy"), .antigravity)
        XCTAssertEqual(AgentKind.resolve("cursor-agent"), .cursor)
        XCTAssertNil(AgentKind.resolve(""))
        XCTAssertNil(AgentKind.resolve("vim"))

        XCTAssertEqual(ApprovalKeys.keys(for: .allowOnce, agent: .claude), "1")
        XCTAssertEqual(ApprovalKeys.keys(for: .allowAlways, agent: .claude), "2")
        XCTAssertEqual(ApprovalKeys.keys(for: .allowOnce, agent: .codex), "y")
        XCTAssertEqual(ApprovalKeys.keys(for: .allowAlways, agent: .codex), "a")
        XCTAssertEqual(ApprovalKeys.keys(for: .deny, agent: .codex), "\u{1b}")
        XCTAssertEqual(ApprovalKeys.keys(for: .allowOnce, agent: nil), "\r")
        XCTAssertNil(ApprovalKeys.keys(for: .allowAlways, agent: .opencode), "no such option: the button is hidden")
        XCTAssertEqual(ApprovalKeys.interrupt(agent: .claude), "\u{1b}")
        XCTAssertEqual(ApprovalKeys.interrupt(agent: .shell), "\u{03}")
        XCTAssertEqual(ApprovalKeys.interrupt(agent: nil), "\u{03}")
    }

    func testSessionGroupingOrdersSectionsAndFilters() {
        let cid = UUID()
        func row(_ id: String, _ state: TerminalSession.AgentStatus.State?, created: Double?, agent: String? = "claude", cwd: String? = nil) -> SessionRow {
            SessionRow(computerID: cid,
                       summary: .init(id: id, name: "Session \(id)", cwd: cwd, agent: agent, createdAt: created),
                       status: state.map { TerminalSession.AgentStatus(state: $0, message: $0 == .blocked ? "Allow Bash?" : nil) })
        }
        let rows = [row("a", .working, created: 1), row("b", .blocked, created: 2), row("c", nil, created: 3, agent: nil),
                    row("d", .done, created: 4), row("e", .working, created: 5, cwd: "/repo/app")]
        let sections = SessionGrouping.sections(rows)
        XCTAssertEqual(sections.map(\.section), [.needsInput, .working, .done, .idle])
        XCTAssertEqual(sections[1].rows.map(\.terminalID), ["e", "a"], "newest first inside a section")
        XCTAssertEqual(SessionGrouping.attentionCount(rows), 1)
        XCTAssertEqual(SessionGrouping.filter(rows, query: "allow").map(\.terminalID), ["b"])
        XCTAssertEqual(SessionGrouping.filter(rows, query: "/repo").map(\.terminalID), ["e"])
        XCTAssertEqual(SessionGrouping.filter(rows, query: "  ").count, 5)
        XCTAssertEqual(rows[2].agent, nil)
        XCTAssertEqual(rows[0].agent, .claude)
    }

    func testRowsShowABranchOnlyInAWorkingFolderOfTheirOwn() {
        func row(_ id: String, _ git: RemoteGit.Checkout?) -> SessionRow {
            SessionRow(computerID: UUID(), summary: .init(id: id, name: id, cwd: "/repo", git: git), status: nil)
        }
        let task = RemoteGit.Worktree(path: "/home/me/.tao/worktrees/app/fix-login", main: "/repo", isTask: true)
        let own = RemoteGit.Worktree(path: "/repo-hotfix", main: "/repo", isTask: false)
        let rows = [row("a", nil), row("b", .init(branch: "main")), row("c", .init(branch: "tao/fix-login", worktree: task)),
                    row("d", .init(branch: "hotfix", worktree: own))]
        XCTAssertEqual(rows.map(\.ownBranch), [nil, nil, "fix-login", "hotfix"])
        XCTAssertEqual(rows.map(\.taskFolder), [nil, nil, task, nil], "a folder the person made is never offered for deletion")
        XCTAssertEqual(SessionGrouping.filter(rows, query: "LOGIN").map(\.terminalID), ["c"])
        XCTAssertTrue(SessionGrouping.filter(rows, query: "main").isEmpty, "every other session is on the project's branch")
    }

    func testUnifiedDiffParsesFilesHunksAndLineNumbers() {
        let diff = """
        diff --git a/src/app.swift b/src/app.swift
        index 1111111..2222222 100644
        --- a/src/app.swift
        +++ b/src/app.swift
        @@ -10,4 +10,5 @@ struct App {
             let a = 1
        -    let b = 2
        +    let b = 3
        +    let c = 4
             let d = 5
        \\ No newline at end of file
        diff --git a/new.txt b/new.txt
        new file mode 100644
        --- /dev/null
        +++ b/new.txt
        @@ -0,0 +1 @@
        +hello
        diff --git a/img.png b/img.png
        Binary files a/img.png and b/img.png differ

        """
        let files = UnifiedDiff.parse(diff)
        XCTAssertEqual(files.count, 3)
        XCTAssertEqual(files[0].path, "src/app.swift")
        XCTAssertEqual(files[0].additions, 2)
        XCTAssertEqual(files[0].deletions, 1)
        let lines = files[0].hunks[0].lines
        XCTAssertEqual(lines.first?.kind, .context)
        XCTAssertEqual(lines.first?.oldNumber, 10)
        XCTAssertEqual(lines.first?.newNumber, 10)
        XCTAssertEqual(lines[1].kind, .deletion)
        XCTAssertEqual(lines[1].oldNumber, 11)
        XCTAssertEqual(lines[2].newNumber, 11)
        XCTAssertEqual(lines[3].newNumber, 12)
        XCTAssertEqual(lines[4].oldNumber, 12)
        XCTAssertEqual(lines[4].newNumber, 13)
        XCTAssertEqual(lines.last?.kind, .note)
        XCTAssertNil(files[1].oldPath)
        XCTAssertEqual(files[1].newPath, "new.txt")
        XCTAssertEqual(files[1].hunks[0].lines.map(\.text), ["hello"])
        XCTAssertTrue(files[2].isBinary)
        let starts = UnifiedDiff.hunkStarts("@@ -3 +7,2 @@")
        XCTAssertEqual(starts.0, 3)
        XCTAssertEqual(starts.1, 7)
        XCTAssertTrue(UnifiedDiff.parse("").isEmpty)
    }

    func testReviewCommentsBecomeAgentPrompt() {
        var c = ReviewComment(path: "src/app.swift", lineRange: 11...12, snippet: "let b = 3\nlet c = 4\n", note: " Use a constant ")
        XCTAssertEqual(c.location, "src/app.swift:11-12")
        XCTAssertEqual(c.promptText, "`src/app.swift:11-12`\n```\nlet b = 3\nlet c = 4\n```\nUse a constant")
        c.note = ""
        let single = ReviewComment(path: "a.txt", lineRange: 3...3, snippet: "x")
        XCTAssertEqual(single.location, "a.txt:3")
        let prompt = ReviewComment.prompt(for: [c, single], preface: "Please fix:")
        XCTAssertTrue(prompt.hasPrefix("Please fix:\n\n`src/app.swift:11-12`"))
        XCTAssertTrue(prompt.hasSuffix("`a.txt:3`\n```\nx\n```"))
    }

    func testTimelineFoldsConsecutiveToolSteps() {
        typealias Item = TerminalSession.TranscriptItem
        let items = [Item(id: 0, role: .user, text: "fix it"), Item(id: 1, role: .tool, title: "Read", text: "a"),
                     Item(id: 2, role: .tool, title: "Edit", text: "b"), Item(id: 3, role: .assistant, text: "done"),
                     Item(id: 4, role: .tool, title: "Bash", text: "c")]
        let entries = TimelineEntry.build(items)
        XCTAssertEqual(entries.count, 4)
        if case .tools(let run) = entries[1] { XCTAssertEqual(run.map(\.id), [1, 2]) } else { XCTFail("expected a tool run") }
        if case .tools(let run) = entries[3] { XCTAssertEqual(run.map(\.id), [4]) } else { XCTFail("expected a tool run") }
    }

    func testPendingPromptsClearOnceTranscriptShowsThem() {
        typealias Item = TerminalSession.TranscriptItem
        let items = [Item(id: 0, role: .user, text: "add   tests\nplease"), Item(id: 1, role: .assistant, text: "ok")]
        XCTAssertEqual(ConversationModel.unconfirmed(["add tests please", "second"], against: items), ["second"])
        XCTAssertEqual(ConversationModel.unconfirmed([], against: items), [])
    }

    func testComposerTriggerDetectorSupportsAtFileHashSkillAndSlashCommand() {
        // @ file mention anywhere
        let atMatch = ComposerTriggerDetector.detect(in: "please check @src/app", cursorUTF16: 21)
        XCTAssertEqual(atMatch?.kind, .file)
        XCTAssertEqual(atMatch?.query, "src/app")
        XCTAssertEqual(atMatch?.utf16Range, NSRange(location: 13, length: 8))

        // # skill trigger (replacing T3 Code's $)
        let hashMatch = ComposerTriggerDetector.detect(in: "use #fire", cursorUTF16: 9)
        XCTAssertEqual(hashMatch?.kind, .skill)
        XCTAssertEqual(hashMatch?.query, "fire")
        XCTAssertEqual(hashMatch?.utf16Range, NSRange(location: 4, length: 5))

        // / slash command only at line start, not mid-sentence paths
        let slashStart = ComposerTriggerDetector.detect(in: "/mod", cursorUTF16: 4)
        XCTAssertEqual(slashStart?.kind, .command)
        XCTAssertEqual(slashStart?.query, "mod")

        let slashMid = ComposerTriggerDetector.detect(in: "open /etc/hosts", cursorUTF16: 15)
        XCTAssertNil(slashMid)

        let slashNewline = ComposerTriggerDetector.detect(in: "hi\n/com", cursorUTF16: 7)
        XCTAssertEqual(slashNewline?.kind, .command)
        XCTAssertEqual(slashNewline?.query, "com")
    }

    func testCLIModelDiscoveryReadsClaudeAndCodexConfigs() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let claudeDir = tmp.appendingPathComponent(".claude")
        let codexDir = tmp.appendingPathComponent(".codex")
        try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: codexDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let claudeSettings = """
        {
          "env": {
            "ANTHROPIC_MODEL": "anthropic/claude-sonnet-5.5[1M]",
            "ANTHROPIC_DEFAULT_OPUS_MODEL": "anthropic/claude-opus-5.5[1M]",
            "ANTHROPIC_DEFAULT_HAIKU_MODEL": "anthropic/claude-haiku-5.5[1M]"
          }
        }
        """
        try Data(claudeSettings.utf8).write(to: claudeDir.appendingPathComponent("settings.json"))

        let claudeCat = CLIModelDiscovery.discover(for: .claude, homeDirectory: tmp)
        XCTAssertEqual(claudeCat.activeDefaultID, "anthropic/claude-sonnet-5.5[1M]")
        XCTAssertTrue(claudeCat.models.map(\.id).contains("anthropic/claude-opus-5.5[1M]"))
        XCTAssertTrue(claudeCat.models.map(\.id).contains("anthropic/claude-haiku-5.5[1M]"))

        let customCatalogURL = codexDir.appendingPathComponent("custom-catalog.json")
        try Data(#"{"models":[{"slug":"deepseek-v4-pro","display_name":"DeepSeek V4 Pro","visibility":"list"},{"slug":"hidden-one","display_name":"Hidden","visibility":"hide"}]}"#.utf8)
            .write(to: customCatalogURL)
        let codexConfig = """
        model_provider = "custom"
        model = "deepseek-v4-pro"
        model_catalog_json = "\(customCatalogURL.path)"
        """
        try Data(codexConfig.utf8).write(to: codexDir.appendingPathComponent("config.toml"))
        try Data(#"{"models":[{"slug":"gpt-5.5","display_name":"GPT-5.5","visibility":"list"}]}"#.utf8)
            .write(to: codexDir.appendingPathComponent("models_cache.json"))

        let codexCat = CLIModelDiscovery.discover(for: .codex, homeDirectory: tmp)
        XCTAssertEqual(codexCat.activeDefaultID, "deepseek-v4-pro")
        XCTAssertEqual(codexCat.models.map(\.id), ["deepseek-v4-pro", "gpt-5.5"])
    }

    func testSkillScannerReadsProjectAndPersonalSkills() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let home = tmp.appendingPathComponent("home")
        let repo = tmp.appendingPathComponent("repo")
        let pSkill = home.appendingPathComponent(".claude/skills/deploy")
        let rSkill = repo.appendingPathComponent(".agents/skills/build-ios")
        try FileManager.default.createDirectory(at: pSkill, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: rSkill, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        try Data("---\nname: deploy\ndescription: Deploy service cleanly\n---\nBody".utf8)
            .write(to: pSkill.appendingPathComponent("SKILL.md"))
        try Data("---\nname: build-ios\ndescription: \"Build and install iOS app\"\n---\nBody".utf8)
            .write(to: rSkill.appendingPathComponent("SKILL.md"))

        let skills = SkillScanner.scan(workspaceRoot: repo.path, homeDirectory: home)
        XCTAssertEqual(skills.map(\.name), ["build-ios", "deploy"])
        XCTAssertEqual(skills[0].source, .project)
        XCTAssertEqual(skills[0].description, "Build and install iOS app")
        XCTAssertEqual(skills[1].source, .personal)
    }

    func testSkillScannerHandlesMultilineBlockScalarAndNestedInputs() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let home = tmp.appendingPathComponent("home")
        let s1 = home.appendingPathComponent(".claude/skills/firecrawl-company-directories")
        let s2 = home.appendingPathComponent(".claude/skills/folded-skill")
        let s3 = home.appendingPathComponent(".claude/skills/body-fallback")
        for dir in [s1, s2, s3] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        defer { try? FileManager.default.removeItem(at: tmp) }

        let yamlWithNestedInputs = """
        ---
        name: firecrawl-company-directories
        description: |
          Search company directories for business info.
          Returns structured JSON results.
        inputs:
          - name: FIRECRAWL_API_KEY
            description: Nested API key description that must not overwrite top-level description
        ---
        # Body
        """
        try Data(yamlWithNestedInputs.utf8).write(to: s1.appendingPathComponent("SKILL.md"))

        let foldedYaml = """
        ---
        name: folded-skill
        description: >-
          Folded summary line one
          and line two
        ---
        Body
        """
        try Data(foldedYaml.utf8).write(to: s2.appendingPathComponent("SKILL.md"))

        let bodyOnly = """
        ---
        name: body-fallback
        ---

        # Heading

        First paragraph description from body when frontmatter omits description.
        """
        try Data(bodyOnly.utf8).write(to: s3.appendingPathComponent("SKILL.md"))

        let skills = SkillScanner.scan(workspaceRoot: nil, homeDirectory: home)
        let byName = Dictionary(uniqueKeysWithValues: skills.map { ($0.name, $0) })
        XCTAssertEqual(byName["firecrawl-company-directories"]?.description,
                       "Search company directories for business info. Returns structured JSON results.")
        XCTAssertNil(byName["FIRECRAWL_API_KEY"], "nested inputs name must never overwrite top-level skill name")
        XCTAssertEqual(byName["folded-skill"]?.description, "Folded summary line one and line two")
        XCTAssertEqual(byName["body-fallback"]?.description,
                       "First paragraph description from body when frontmatter omits description.")
    }

    func testUsageEngineParsesClaudeCodexAndAggregatesCosts() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let claudeProj = tmp.appendingPathComponent(".claude/projects/demo")
        let codexSess = tmp.appendingPathComponent(".codex/sessions/2026/11/26")
        try FileManager.default.createDirectory(at: claudeProj, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: codexSess, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let now = Date()
        let iso = ISO8601DateFormatter().string(from: now.addingTimeInterval(-120))
        // Two Claude lines sharing message.id + requestId: deduped keeping max per channel.
        let claudeJSONL = """
        {"type":"assistant","timestamp":"\(iso)","sessionId":"s1","requestId":"r1","message":{"id":"m1","model":"claude-opus-5-5","usage":{"input_tokens":1000,"cache_read_input_tokens":5000,"cache_creation_input_tokens":2000,"output_tokens":500}}}
        {"type":"assistant","timestamp":"\(iso)","sessionId":"s1","requestId":"r1","message":{"id":"m1","model":"claude-opus-5-5","usage":{"input_tokens":1000,"cache_read_input_tokens":5000,"cache_creation_input_tokens":2000,"output_tokens":1500}}}
        """
        try Data(claudeJSONL.utf8).write(to: claudeProj.appendingPathComponent("chat.jsonl"))

        let codexJSONL = """
        {"type":"session_meta","timestamp":"\(iso)","payload":{"id":"c1"}}
        {"type":"turn_context","timestamp":"\(iso)","payload":{"model":"gpt-5.4"}}
        {"type":"event_msg","timestamp":"\(iso)","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":4000,"cached_input_tokens":1000,"output_tokens":600,"reasoning_output_tokens":200,"total_tokens":4600},"total_token_usage":{"input_tokens":4000,"cached_input_tokens":1000,"output_tokens":600,"reasoning_output_tokens":200,"total_tokens":4600}}}}
        """
        try Data(codexJSONL.utf8).write(to: codexSess.appendingPathComponent("rollout.jsonl"))

        let engine = UsageEngine()
        let summary = engine.readSummary(window: .days7, homeDirectory: tmp, now: now, forceRescan: true)
        // Claude: 1000 + 5000 + 2000 + 1500 = 9500; Codex: 3000 + 1000 + 600 = 4600 -> total 14100
        XCTAssertEqual(summary.totalTokens, 14_100)
        XCTAssertEqual(summary.sessions, 2)
        XCTAssertEqual(summary.providers.count, 2)
        XCTAssertEqual(summary.models.count, 2)
        XCTAssertGreaterThan(summary.costUsd, 0)
        XCTAssertGreaterThan(summary.cacheSavingsUsd, 0)
    }
}

@MainActor
final class ComputerSessionTests: XCTestCase {
    private func makeSession(kind: ComputerProfile.Kind = .thisMac, pending: String? = "ABC123",
                             wire: FakeWire, secrets: InMemorySecretStore = InMemorySecretStore()) throws -> ComputerSession {
        let profile = ComputerProfile(name: "This Mac", kind: kind, serverURL: URL(string: "http://127.0.0.1:2308")!,
                                      apiKeyHead: "sk-abcd1234-qrstuvwx", hostX25519: nil, hostEd25519: nil,
                                      backendURL: nil, pendingTempKey: pending)
        try secrets.set(pending == nil ? "mnpqrstu" : "q7", for: profile.secretAccount)
        let s = ComputerSession(profile: profile, deviceId: "mac-test-device", secrets: secrets, makeWire: { _ in wire })
        s.launchDelay = 0.05
        s.reconnectDelays = []
        return s
    }

    func testThisMacPairsOverLoopbackStoresIssuedTailAndClearsCode() async throws {
        let wire = FakeWire.admitting()
        wire.ackReply = { event, _ in
            switch event {
            case "getSessions": return [[["id": "t1", "name": "Claude", "agent": "claude", "cwd": "/repo"]]]
            case "getWorkspaces": return [[]]
            default: return [["success": true]]
            }
        }
        let secrets = InMemorySecretStore()
        let session = try makeSession(wire: wire, secrets: secrets)
        var saved: ComputerProfile?
        session.onProfileChanged = { saved = $0 }
        wire.onEmit = { [unowned wire] event, _ in
            guard event == "device:clientReady" else { return }
            wire.deliver("device:keyIssued", [["tail": "zzzzzzzz"]])
            wire.deliver("terminal:ready")
            wire.deliver("device:approved")
        }
        await session.connect()
        XCTAssertEqual(session.phase, .connected)
        XCTAssertEqual(wire.receivedAuth?["tempKey"] as? String, "ABC123")
        XCTAssertEqual(wire.receivedAuth?["deviceId"] as? String, "mac-test-device")
        XCTAssertEqual(try secrets.get(session.profile.secretAccount), "zzzzzzzz")
        XCTAssertNil(session.profile.pendingTempKey)
        XCTAssertNil(saved?.pendingTempKey)
        XCTAssertEqual(session.terminals.map(\.id), ["t1"])
        XCTAssertEqual(session.rows.first?.agent, .claude)
        XCTAssertEqual(wire.emitted("getStatusState").count, 1)
    }

    func testAwaitingApprovalFiresHookThenConnectsWhenAllowed() async throws {
        let host = FakeWire.requiringApproval()
        host.wire.ackReply = { event, _ in event == "getSessions" || event == "getWorkspaces" ? [[]] : [["success": true]] }
        let session = try makeSession(pending: nil, wire: host.wire)
        var asked = 0
        session.onAwaitingApproval = { _ in
            asked += 1
            host.approve()                          // what the app does for this Mac via the loopback API
        }
        await session.connect()
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(session.phase, .connected)
    }

    // MARK: this Mac's own host

    private func localKey(tail: String, x25519: String = "X") throws -> LocalHostKey {
        try XCTUnwrap(LocalHostKey(key: "sk-abcd1234-newhead1-\(tail)", hostKeys: HostKeys(ed25519: "E", x25519: x25519)))
    }

    private func session(tail: String?, wires: [FakeWire], secrets: InMemorySecretStore, x25519: String? = nil,
                         lists: SessionListCache? = nil) throws -> ComputerSession {
        let profile = ComputerProfile(name: "This Mac", kind: .thisMac, serverURL: URL(string: "http://127.0.0.1:2308")!,
                                      apiKeyHead: "sk-abcd1234-oldhead1", hostX25519: x25519)
        if let tail { try secrets.set(tail, for: profile.secretAccount) }
        var left = wires
        let s = ComputerSession(profile: profile, deviceId: "mac-test-device", secrets: secrets,
                                makeWire: { _ in left.count > 1 ? left.removeFirst() : left[0] }, lists: lists)
        s.reconnectDelays = []
        return s
    }

    private func answering(_ wire: FakeWire) -> FakeWire {
        wire.ackReply = { event, _ in
            switch event {
            case "getSessions": return [[["id": "t1", "name": "Claude", "agent": "claude", "cwd": "/repo"]]]
            case "getWorkspaces": return [[["id": "w1", "name": "repo", "path": "/repo"]]]
            default: return [["success": true]]
            }
        }
        return wire
    }

    func testLocalKeyIsSplitIntoItsRoutingAndSecretPart() throws {
        let key = try localKey(tail: "mnpqrstu")
        XCTAssertEqual(key.apiKeyHead, "sk-abcd1234-newhead1")
        XCTAssertEqual(key.tail, "mnpqrstu")
        for bad in ["", "sk-abcd1234-newhead1", "xx-abcd1234-newhead1-mnpqrstu", "sk-abcd1234-newhead1-mnp"] {
            XCTAssertNil(LocalHostKey(key: bad, hostKeys: HostKeys(ed25519: "E", x25519: "X")), bad)
        }
    }

    func testARegeneratedKeyIsTakenOverFromThisMacsHostAndTheComputerStaysTheSame() async throws {
        let secrets = InMemorySecretStore()
        let good = answering(.admitting())
        let s = try session(tail: "oldtail1", wires: [.rejecting("mismatch"), good], secrets: secrets)
        let id = s.profile.id
        var saved: ComputerProfile?
        s.onProfileChanged = { saved = $0 }
        let fresh = try localKey(tail: "newtail1")
        s.currentLocalKey = { fresh }
        await s.connect()
        XCTAssertEqual(s.phase, .connected)
        XCTAssertEqual(s.profile.id, id)
        XCTAssertEqual(saved?.apiKeyHead, "sk-abcd1234-newhead1")
        XCTAssertEqual(try secrets.get(s.profile.secretAccount), "newtail1")
    }

    func testAMissingKeyIsTakenOverToo() async throws {
        let secrets = InMemorySecretStore()
        let s = try session(tail: nil, wires: [answering(.admitting())], secrets: secrets)
        let fresh = try localKey(tail: "newtail1")
        s.currentLocalKey = { fresh }
        await s.connect()
        XCTAssertEqual(s.phase, .connected)
    }

    func testTheSameKeyRefusedAgainIsFinalAndAskedForOnce() async throws {
        let refusing = FakeWire.rejecting("mismatch")
        let s = try session(tail: "oldtail1", wires: [refusing], secrets: InMemorySecretStore())
        var asked = 0
        let same = try localKey(tail: "oldtail1")
        s.currentLocalKey = { asked += 1; return same }
        await s.connect()
        XCTAssertEqual(s.phase, .failed(.rejected("mismatch")))
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(refusing.connectCount, 1)
    }

    func testAHostWithOtherKeysThanThePinnedOnesGetsNoNewTrust() async throws {
        let secrets = InMemorySecretStore()
        let pinned = Data(repeating: 9, count: 32).base64EncodedString()
        let s = try session(tail: "oldtail1", wires: [.rejecting("mismatch"), answering(.admitting())], secrets: secrets, x25519: pinned)
        let other = try localKey(tail: "newtail1", x25519: "someone else")
        s.currentLocalKey = { other }
        await s.connect()
        XCTAssertNotEqual(s.phase, .connected)
        XCTAssertEqual(try secrets.get(s.profile.secretAccount), "oldtail1")
        XCTAssertEqual(s.profile.hostX25519, pinned)
    }

    func testADialBegunBeforeTheHostListensEndsSoonAndTheHostComingUpConnectsAtOnce() async throws {
        let deaf = FakeWire()
        deaf.refuseConnect = true
        let s = try session(tail: "mnpqrstu", wires: [deaf, answering(.admitting())], secrets: InMemorySecretStore())
        XCTAssertEqual(s.silentDialTimeout, 2)
        s.silentDialTimeout = 0.05
        await s.connect()
        XCTAssertEqual(s.phase, .failed(.unreachable))

        s.silentDialTimeout = 60
        let s2 = try session(tail: "mnpqrstu", wires: [deaf, answering(.admitting())], secrets: InMemorySecretStore())
        s2.silentDialTimeout = 60
        let stuck = Task { await s2.connect() }
        while deaf.connectCount < 2 { await Task.yield() }
        await s2.hostIsUp()
        XCTAssertEqual(s2.phase, .connected)
        await stuck.value
        XCTAssertEqual(s2.phase, .connected, "the abandoned dial must not overwrite the new connection")
    }

    func testPausesBetweenReconnectsGrow() async throws {
        let deaf = FakeWire()
        deaf.refuseConnect = true
        let s = try session(tail: "mnpqrstu", wires: [deaf], secrets: InMemorySecretStore())
        s.silentDialTimeout = 0.02
        s.reconnectDelays = [0.02, 60]
        await s.connect()
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(deaf.connectCount, 2, "the first dial, one after the short pause, and then the long pause")
        XCTAssertTrue(s.isReconnecting)
        s.disconnect()
    }

    func testAReconnectThatDropsAtOnceIsTriedAgain() async throws {
        let first = answering(.admitting())
        let flaky = FakeWire.admitting()
        flaky.ackReply = { [unowned flaky] _, _ in flaky.drop(); return nil }
        let s = try session(tail: "mnpqrstu", wires: [first, flaky, answering(.admitting())], secrets: InMemorySecretStore())
        s.reconnectDelays = [0.02]
        await s.connect()
        XCTAssertEqual(s.phase, .connected)
        var connected = 0
        s.onConnected = { _ in connected += 1 }
        first.drop()
        for _ in 0..<100 where connected == 0 { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(connected, 1)
        XCTAssertEqual(s.phase, .connected)
        XCTAssertFalse(s.isReconnecting)
    }

    func testAHeldBackRefusalDoesNotHideARegeneratedKey() async throws {
        let silent = FakeWire()
        silent.refuseConnect = true
        let s = try session(tail: "oldtail1", wires: [silent, answering(.admitting())], secrets: InMemorySecretStore())
        s.silentDialTimeout = 0.05
        let fresh = try localKey(tail: "newtail1")
        s.currentLocalKey = { fresh }
        await s.connect()
        XCTAssertEqual(s.phase, .connected)
    }

    func testWaitingForThePersonIsNotCutShortBySilence() async throws {
        let host = FakeWire.requiringApproval()
        _ = answering(host.wire)
        let s = try session(tail: "mnpqrstu", wires: [host.wire], secrets: InMemorySecretStore())
        s.silentDialTimeout = 0.05
        s.onAwaitingApproval = { _ in
            Task { try? await Task.sleep(nanoseconds: 200_000_000); host.approve() }
        }
        await s.connect()
        XCTAssertEqual(s.phase, .connected)
    }

    func testALinkThatDropsWhileTheListsLoadIsNotCalledConnected() async throws {
        let wire = FakeWire.admitting()
        wire.ackReply = { [unowned wire] event, _ in
            if event == "getSessions" { wire.drop() }
            return nil
        }
        let s = try session(tail: "mnpqrstu", wires: [wire], secrets: InMemorySecretStore())
        await s.connect()
        XCTAssertEqual(s.phase, .failed(.lost))
    }

    func testTheListsFromLastTimeAreThereBeforeTheConnection() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = SessionListCache(directory: dir)
        let secrets = InMemorySecretStore()
        let first = try session(tail: "mnpqrstu", wires: [answering(.admitting())], secrets: secrets, lists: cache)
        XCTAssertFalse(first.showsRememberedLists)
        await first.connect()
        XCTAssertFalse(first.showsRememberedLists, "connected: these are the real ones")

        let next = ComputerSession(profile: first.profile, deviceId: "mac-test-device", secrets: secrets, makeWire: { _ in FakeWire() }, lists: cache)
        XCTAssertEqual(next.terminals, first.terminals)
        XCTAssertEqual(next.workspaces, first.workspaces)
        XCTAssertTrue(next.showsRememberedLists)
        cache.remove(for: first.profile.id)
        XCTAssertNil(cache.load(for: first.profile.id))
    }

    func testRejectedCodeAndMissingKeyAreFinal() async throws {
        let session = try makeSession(wire: .rejecting("mismatch"))
        await session.connect()
        XCTAssertEqual(session.phase, .failed(.codeRefused))
        XCTAssertFalse(session.isReconnecting)

        let empty = InMemorySecretStore()
        let profile = ComputerProfile(name: "x", kind: .remote, serverURL: URL(string: "http://10.0.0.2:2308")!, apiKeyHead: "sk-abcd1234-qrstuvwx")
        let s2 = ComputerSession(profile: profile, deviceId: "mac-x", secrets: empty, makeWire: { _ in FakeWire.admitting() })
        await s2.connect()
        XCTAssertEqual(s2.phase, .failed(.noKey))
    }

    func testStatusesHydrateSilentlyThenReportTransitions() async throws {
        let wire = FakeWire.admitting()
        wire.ackReply = { event, _ in event == "getSessions" || event == "getWorkspaces" ? [[]] : [["success": true]] }
        let session = try makeSession(pending: nil, wire: wire)
        var transitions: [(String, TerminalSession.AgentStatus.State)] = []
        session.onStatusTransition = { sid, _, next in transitions.append((sid, next.state)) }
        await session.connect()
        wire.deliver("statusState", [["t1": ["state": "working", "tool": "claude"]]])
        XCTAssertTrue(transitions.isEmpty, "the first snapshot is a baseline, not news")
        XCTAssertEqual(session.status(for: "t1")?.state, .working)
        wire.deliver("statusChange", [["sessionId": "t1", "state": "blocked", "message": "Allow Bash?"]])
        XCTAssertEqual(transitions.last?.1, .blocked)
        XCTAssertEqual(session.status(for: "t1")?.tool, "claude", "the tool survives a change that omits it")
        wire.deliver("statusChange", [["sessionId": "t1", "state": "done"]])
        session.markSeen("t1")
        XCTAssertEqual(session.status(for: "t1")?.state, .idle)
        XCTAssertEqual(wire.emitted("clearStatus").last?.first as? String, "t1")
    }

    func testCreateAgentTerminalTypesLaunchCommandAndConversationSendsPrompt() async throws {
        let wire = FakeWire.admitting()
        wire.ackReply = { event, _ in
            switch event {
            case "createSession": return [["success": true, "sessionId": "new-1"]]
            case "getSessions": return [[["id": "new-1", "name": "Codex", "agent": "codex"]]]
            case "getWorkspaces": return [[]]
            case "getSessionTranscript":
                return [["success": true, "source": "transcript", "agent": "codex", "title": "Codex", "totalCount": 2,
                         "truncated": false, "items": [["role": "user", "text": "hi"], ["role": "assistant", "text": "hello"]]]]
            default: return [["success": true]]
            }
        }
        let session = try makeSession(pending: nil, wire: wire)
        await session.connect()
        let id = try await session.createTerminal(name: "Codex", cwd: "/repo", agent: .codex)
        XCTAssertEqual(id, "new-1")
        let create = wire.emitted("createSession").first?.first as? [String: Any]
        XCTAssertEqual(create?["agent"] as? String, "codex")
        XCTAssertEqual(create?["cwd"] as? String, "/repo")
        try await Task.sleep(nanoseconds: 200_000_000)
        let inputs = wire.emitted("input").compactMap { ($0.first as? [String: Any])?["data"] as? String }
        XCTAssertEqual(inputs, ["codex\r"])

        let convo = ConversationModel(session: session, terminalID: id)
        await convo.refresh()
        XCTAssertTrue(convo.hasConversation)
        XCTAssertEqual(convo.items.map(\.text), ["hi", "hello"])
        XCTAssertEqual(convo.agent, .codex)
        try convo.send("line one\nline two")
        try convo.answer(.allowAlways)
        try await Task.sleep(nanoseconds: 250_000_000)
        let after = wire.emitted("input").compactMap { ($0.first as? [String: Any])?["data"] as? String }
        XCTAssertEqual(Array(after.dropFirst()), ["\u{1b}[200~line one\nline two\u{1b}[201~", "a", "\r"])
        XCTAssertEqual(convo.pendingPrompts, ["line one\nline two"])
    }

    /// A conversation without messages is read again and again; only the first read may show the loading screen.
    func testAnEmptyConversationDoesNotReloadWithEveryPoll() async throws {
        let wire = FakeWire.admitting()
        var answers = true
        wire.ackReply = { event, _ in
            switch event {
            case "getSessions": return [[["id": "empty", "name": "Claude", "agent": "claude"]]]
            case "getWorkspaces": return [[]]
            case "getSessionTranscript":
                return answers ? [["success": true, "source": "transcript", "agent": "claude", "totalCount": 0, "truncated": false, "items": [[String: Any]]()] as [String: Any]] : nil
            default: return [["success": true]]
            }
        }
        let session = try makeSession(pending: nil, wire: wire)
        await session.connect()
        var convo = ConversationModel(session: session, terminalID: "empty")

        func statesDuring(_ work: @escaping @MainActor () async -> Void) async -> [ConversationModel.Load] {
            wire.holdAcks = true
            let task = Task { await work() }
            for _ in 0..<50 where wire.heldAckCount == 0 { try? await Task.sleep(nanoseconds: 2_000_000) }
            let during = convo.load
            wire.holdAcks = false
            wire.releaseHeldAcks(Array(0..<wire.heldAckCount))
            await task.value
            return [during, convo.load]
        }
        var seen = await statesDuring { await convo.refresh() }
        XCTAssertEqual(seen, [.loading, .loaded])
        seen = await statesDuring { await convo.refresh() }
        XCTAssertEqual(seen, [.loaded, .loaded], "a poll changes nothing on screen")
        answers = false
        await convo.refresh()
        XCTAssertEqual(convo.load, .loaded, "one poll without an answer is not an error page")

        convo = ConversationModel(session: session, terminalID: "other")
        await convo.refresh()
        guard case .failed = convo.load else { return XCTFail("a first read without an answer is one") }
        answers = true
        seen = await statesDuring { await convo.retry() }
        XCTAssertEqual(seen, [.loading, .loaded], "the Retry button does show the loading screen")
    }

    func testLostConnectionIsReportedAndSessionDisconnectsCleanly() async throws {
        let wire = FakeWire.admitting()
        wire.ackReply = { event, _ in event == "getSessions" || event == "getWorkspaces" ? [[]] : [["success": true]] }
        let session = try makeSession(pending: nil, wire: wire)
        await session.connect()
        wire.drop()
        XCTAssertEqual(session.phase, .failed(.lost))
        session.disconnect()
        XCTAssertEqual(session.phase, .idle)
        XCTAssertNil(session.liveConnection)
    }

    func testWorkspaceGroupingMatchesIOSLogicAndCleanTitle() {
        let cid = UUID()
        let ws1 = TerminalSession.HostWorkspace(id: "ws-1", name: "9vibe", path: "/repo/9vibe")
        let ws2 = TerminalSession.HostWorkspace(id: "ws-2", name: "empty", path: "/repo/empty")
        let rows = [
            SessionRow(computerID: cid, summary: .init(id: "s1", name: "✳ Fix auth", cwd: "/repo/9vibe", workspaceId: "ws-1", agent: "claude"), status: nil),
            SessionRow(computerID: cid, summary: .init(id: "s2", name: "Shell", cwd: "/tmp", workspaceId: nil, agent: nil), status: nil),
        ]
        let groups = SessionGrouping.byWorkspace(rows: rows, workspaces: [ws1, ws2])
        XCTAssertEqual(groups.map(\.id), ["ws-1", "ws-2", "__other__"])
        XCTAssertEqual(groups[0].rows.map(\.terminalID), ["s1"])
        XCTAssertTrue(groups[1].rows.isEmpty)
        XCTAssertEqual(groups[2].title, "Other terminals")
        XCTAssertEqual(groups[2].rows.map(\.terminalID), ["s2"])

        let noWsGroups = SessionGrouping.byWorkspace(rows: [rows[1]], workspaces: [])
        XCTAssertEqual(noWsGroups.count, 1)
        XCTAssertEqual(noWsGroups[0].title, "Workspace")

        XCTAssertEqual(AgentKind.cleanTitle("✳ Fix auth", agent: .claude), "Fix auth")
        XCTAssertEqual(AgentKind.cleanTitle("✳ Fix auth", agent: .codex), "✳ Fix auth")
        XCTAssertFalse(AgentKind.claude.models.isEmpty)
        XCTAssertFalse(AgentKind.codex.models.isEmpty)
    }

    func testReorderTerminalsEmitsReorderSessionAndUpdatesOrder() async throws {
        let wire = FakeWire.admitting()
        var currentOrder = [["id": "a", "name": "A"], ["id": "b", "name": "B"]]
        wire.ackReply = { event, payload in
            switch event {
            case "getSessions": return [currentOrder]
            case "getWorkspaces": return [[]]
            case "reorderSession":
                if let ids = (payload.first as? [String: Any])?["orderedIds"] as? [String] {
                    currentOrder = ids.map { ["id": $0, "name": $0.uppercased()] }
                }
                return [["success": true]]
            default: return [["success": true]]
            }
        }
        let session = try makeSession(pending: nil, wire: wire)
        await session.connect()
        XCTAssertEqual(session.terminals.map(\.id), ["a", "b"])
        try await session.reorderTerminals(["b", "a"])
        XCTAssertEqual(session.terminals.map(\.id), ["b", "a"])
        let emitted = wire.emitted("reorderSession").first?.first as? [String: Any]
        XCTAssertEqual(emitted?["orderedIds"] as? [String], ["b", "a"])
    }

    func testStructuredAIModelSwitchDoesNotSendPromptAndStopUsesAIStop() async throws {
        let wire = FakeWire.admitting()
        wire.ackReply = { event, _ in
            switch event {
            case "getSessions":
                return [[["id": "ai-1", "name": "Claude", "agent": "claude-ui", "cwd": "/repo"]]]
            case "getWorkspaces":
                return [[]]
            case "ai:create":
                return [[
                    "ok": true,
                    "sessionId": "ai-1",
                    "engine": "claude",
                    "cwd": "/repo",
                    "modelOptions": [
                        ["id": "claude-opus-5-5", "label": "Opus 5.5", "efforts": ["low", "medium", "high"], "defaultEffort": "high"],
                        ["id": "claude-sonnet-5-5", "label": "Sonnet 5.5", "efforts": ["low", "medium", "high"], "defaultEffort": "medium"]
                    ],
                    "session": [
                        "model": "claude-sonnet-5-5",
                        "effort": "medium",
                        "isTurnRunning": false,
                        "events": []
                    ]
                ]]
            case "ai:options":
                return [["ok": true]]
            case "ai:prompt":
                return [["ok": true]]
            case "ai:stop":
                return [["ok": true]]
            default:
                return [["success": true]]
            }
        }
        let session = try makeSession(pending: nil, wire: wire)
        await session.connect()
        let convo = ConversationModel(session: session, terminalID: "ai-1")
        await convo.attachStructuredAI(forceModeSwitch: false)

        XCTAssertTrue(convo.isStructuredAI)
        XCTAssertEqual(convo.activeModel, "claude-sonnet-5-5")
        XCTAssertEqual(convo.modelOptions.count, 2)

        // Switching model calls ai:options and NEVER emits input or ai:prompt
        try await convo.switchModel("claude-opus-5-5", effort: "high")
        XCTAssertEqual(convo.activeModel, "claude-opus-5-5")
        XCTAssertEqual(convo.activeEffort, "high")
        XCTAssertEqual(wire.emitted("ai:options").count, 1)
        XCTAssertEqual(wire.emitted("ai:prompt").count, 0)
        XCTAssertEqual(wire.emitted("input").count, 0)

        // Sending a prompt emits ai:prompt and appends user message immediately
        try await convo.sendPrompt("Fix the build")
        XCTAssertEqual(wire.emitted("ai:prompt").count, 1)
        XCTAssertTrue(convo.isTurnRunning)

        // Stopping emits ai:stop immediately
        try await convo.stopTurn()
        XCTAssertEqual(wire.emitted("ai:stop").count, 1)
        XCTAssertFalse(convo.isTurnRunning)
    }

    func testPTYSessionModelSwitchPersistsViaAIOptionsWithoutModeTeardownOrPrompt() async throws {
        let wire = FakeWire.admitting()
        wire.ackReply = { event, _ in
            switch event {
            case "getSessions":
                return [[["id": "pty-1", "name": "Codex", "agent": "codex", "cwd": "/repo"]]]
            case "getWorkspaces":
                return [[]]
            case "getSessionTranscript":
                return [[
                    "success": true,
                    "source": "transcript",
                    "agent": "codex",
                    "model": "gpt-5.4",
                    "effort": "medium",
                    "title": "Codex",
                    "totalCount": 1,
                    "truncated": false,
                    "items": [["role": "user", "text": "hello"]]
                ]]
            case "ai:models":
                return [[
                    "ok": true,
                    "engine": "codex",
                    "sessionModel": "gpt-5.4",
                    "sessionEffort": "medium",
                    "defaultModel": "gpt-5.4",
                    "defaultEffort": "high",
                    "modelOptions": [
                        ["id": "gpt-5.4", "label": "GPT-5.4", "efforts": ["low", "medium", "high"], "defaultEffort": "high"],
                        ["id": "deepseek-v4-pro", "label": "DeepSeek V4 Pro", "efforts": ["low", "medium", "high"], "defaultEffort": "high"]
                    ]
                ]]
            case "ai:options":
                return [["ok": true, "model": "deepseek-v4-pro", "effort": "high"]]
            default:
                return [["success": true]]
            }
        }
        let session = try makeSession(pending: nil, wire: wire)
        await session.connect()
        let convo = ConversationModel(session: session, terminalID: "pty-1")
        await convo.refresh()
        await convo.refreshModelCatalog()

        XCTAssertFalse(convo.isStructuredAI)
        XCTAssertEqual(convo.activeModel, "gpt-5.4")
        XCTAssertEqual(convo.activeEffort, "medium")
        XCTAssertEqual(convo.timelineEntries.count, 1)

        try await convo.switchModel("deepseek-v4-pro", effort: "high")
        XCTAssertEqual(convo.activeModel, "deepseek-v4-pro")
        XCTAssertEqual(convo.activeEffort, "high")
        XCTAssertEqual(wire.emitted("ai:options").count, 1)
        XCTAssertEqual(wire.emitted("setSessionMode").count, 0, "must NOT tear down running PTY TUI on model switch")
        XCTAssertEqual(wire.emitted("ai:prompt").count, 0)
        XCTAssertEqual(wire.emitted("input").count, 0)

        let optionsPayload = wire.emitted("ai:options").first?.first as? [String: Any]
        XCTAssertEqual(optionsPayload?["engine"] as? String, "codex")
        XCTAssertEqual((optionsPayload?["options"] as? [String: Any])?["model"] as? String, "deepseek-v4-pro")

        // Background transcript refresh with stale model must NOT overwrite explicit user selection
        await convo.refresh()
        XCTAssertEqual(convo.activeModel, "deepseek-v4-pro")
    }

    func testUsageEngineConvertsRemoteSummaryWithProviderFilter() throws {
        let raw: [String: Any] = [
            "success": true,
            "windowDays": 7,
            "generatedAt": Date().timeIntervalSince1970 * 1000,
            "isHourly": false,
            "totalTokens": 1000,
            "costUsd": 1.0,
            "cacheSavingsUsd": 0.2,
            "unpricedShare": 0.0,
            "sessions": 2,
            "tokens": ["uncachedInputTokens": 600, "cachedInputTokens": 200, "cacheCreationTokens": 0, "outputTokens": 200, "reasoningTokens": 0],
            "categoryCost": ["input": 0.5, "cacheRead": 0.1, "cacheWrite": 0.0, "output": 0.4, "unsplit": 0.0],
            "providers": [
                ["provider": "claude", "totalTokens": 600, "costUsd": 0.7, "sessions": 1, "tokenShare": 0.6, "costShare": 0.7,
                 "tokens": ["uncachedInputTokens": 400, "cachedInputTokens": 100, "cacheCreationTokens": 0, "outputTokens": 100, "reasoningTokens": 0]],
                ["provider": "codex", "totalTokens": 400, "costUsd": 0.3, "sessions": 1, "tokenShare": 0.4, "costShare": 0.3,
                 "tokens": ["uncachedInputTokens": 200, "cachedInputTokens": 100, "cacheCreationTokens": 0, "outputTokens": 100, "reasoningTokens": 0]]
            ],
            "periods": [],
            "models": [],
            "scannedFiles": 2
        ]
        let remote = try RemoteUsage.parse(raw)
        let filtered = UsageEngine.summary(from: remote, window: .days7, hiddenProviders: [.codex])
        XCTAssertEqual(filtered.providers.map(\.provider), [.claude])
        XCTAssertEqual(filtered.totalTokens, 600)
        XCTAssertEqual(filtered.costUsd, 0.7, accuracy: 0.0001)
    }

    func testLiteLLMRateAliasesNullCacheFallbackAndFreshDevicePeerID() throws {
        let json = """
        {
          "anthropic/claude-opus-4-6": {
            "input_cost_per_token": 0.000005,
            "output_cost_per_token": 0.000025,
            "cache_read_input_token_cost": null,
            "cache_creation_input_token_cost": 0.00000625
          },
          "openrouter/anthropic/claude-opus-4-6": {
            "input_cost_per_token": 0.000099,
            "output_cost_per_token": 0.000199
          }
        }
        """.data(using: .utf8)!
        let parsed = try XCTUnwrap(UsageEngine.parseLiteLLMRatesJSON(json))
        let opus = try XCTUnwrap(parsed["claude-opus-4-6"])
        XCTAssertEqual(opus.standard.inputPerToken, 0.000005, accuracy: 1e-12)
        XCTAssertEqual(opus.standard.outputPerToken, 0.000025, accuracy: 1e-12)
        XCTAssertEqual(opus.standard.cacheReadPerToken, 0.000005, accuracy: 1e-12)

        let id1 = DeviceIdentity.fresh(deviceId: "dev-uuid", prefix: "ios")
        let id2 = DeviceIdentity.fresh(deviceId: "dev-uuid", prefix: "ios")
        XCTAssertEqual(id1.deviceId, "dev-uuid")
        XCTAssertTrue(id1.peerId.hasPrefix("dev-uuid:ios-"))
        XCTAssertNotEqual(id1.peerId, id2.peerId)
    }

    func testConversationModelRetainsHistoryAndSelectedModelAcrossProviderSwitchAndStaleEvents() async throws {
        let wire = FakeWire.admitting()
        var returnRawPtyOnNextTranscript = false
        wire.ackReply = { event, payload in
            switch event {
            case "getSessions":
                return [[["id": "s-learn", "name": "项目开发学习", "agent": "codex-ui", "cwd": "/repo"]]]
            case "getWorkspaces":
                return [[]]
            case "getSessionTranscript":
                if returnRawPtyOnNextTranscript {
                    return [[
                        "success": true,
                        "source": "pty",
                        "agent": "antigravity",
                        "title": "项目开发学习",
                        "totalCount": 1,
                        "startIndex": 0,
                        "truncated": false,
                        "items": [["id": 0, "role": "terminal", "text": "Welcome to the Antigravity CLI. You are currently not signed in."]]
                    ]]
                }
                return [[
                    "success": true,
                    "source": "transcript",
                    "agent": "codex",
                    "model": "gpt-6.2-sol",
                    "effort": "high",
                    "title": "项目开发学习",
                    "totalCount": 2,
                    "startIndex": 0,
                    "truncated": false,
                    "items": [
                        ["id": 0, "role": "user", "text": "项目开发学习第一轮"],
                        ["id": 1, "role": "assistant", "text": "这是完整的项目架构解析。"]
                    ]
                ]]
            case "ai:switchProvider":
                let req = payload.first as? [String: Any]
                let eng = (req?["engine"] as? String) ?? "antigravity"
                let mod = (req?["model"] as? String) ?? "gemini-4-neon"
                let eff = (req?["effort"] as? String) ?? "high"
                return [[
                    "ok": true,
                    "switched": true,
                    "lazy": true,
                    "sessionId": "s-learn",
                    "engine": eng,
                    "cwd": "/repo",
                    "model": mod,
                    "effort": eff,
                    "agentsUsed": ["codex", "antigravity"],
                    "hasPendingHandoff": true,
                    "modelOptions": [["id": "gemini-4-neon", "label": "Gemini 4 Neon", "short": "4 Neon", "desc": ""]],
                    "session": [
                        "engine": eng,
                        "model": mod,
                        "effort": eff,
                        "agentsUsed": ["codex", "antigravity"],
                        "events": [
                            ["seq": 1, "event": "user_message", "data": ["text": "项目开发学习第一轮"]],
                            ["seq": 2, "event": "delta", "data": ["text": "这是完整的项目架构解析。"]],
                            ["seq": 3, "event": "turn_complete", "data": [:]]
                        ],
                        "hasMore": false,
                        "fromSeq": 1,
                        "isTurnRunning": false
                    ]
                ]]
            default:
                return [["success": true, "ok": true]]
            }
        }

        let session = try makeSession(pending: nil, wire: wire)
        await session.connect()
        XCTAssertEqual(session.phase, .connected)

        let model = ConversationModel(session: session, terminalID: "s-learn")
        await model.refresh()
        XCTAssertEqual(model.items.map(\.role), [.user, .assistant])
        XCTAssertEqual(model.items.first?.text, "项目开发学习第一轮")
        XCTAssertEqual(model.activeModel, "gpt-6.2-sol")

        // Switch cross-provider to Antigravity (`gemini-4-neon`)
        try await model.switchProvider("antigravity", model: "gemini-4-neon", effort: "high")
        XCTAssertEqual(model.engineId, "antigravity")
        XCTAssertEqual(model.activeModel, "gemini-4-neon")
        XCTAssertEqual(model.activeEffort, "high")
        XCTAssertEqual(model.items.map(\.role), [.user, .assistant], "prior conversation turns must remain intact on lazy switch")

        // 1. Stale live `init` from superseded provider (`codex`) must be ignored completely.
        model.applyStructuredEvent(RemoteAI.WireEvent(
            sessionId: "s-learn",
            event: "init",
            data: ["engine": "codex", "model": "gpt-6.2-sol", "effort": "xhigh"],
            seq: 10
        ), isReplay: false)
        XCTAssertEqual(model.engineId, "antigravity")
        XCTAssertEqual(model.activeModel, "gemini-4-neon")
        XCTAssertEqual(model.activeEffort, "high")

        // 2. Live `init` from same provider (`antigravity`) with CLI fallback default (`gemini-4-argon`)
        // must NOT overwrite the user's explicit `gemini-4-neon` pick!
        model.applyStructuredEvent(RemoteAI.WireEvent(
            sessionId: "s-learn",
            event: "init",
            data: ["engine": "antigravity", "model": "gemini-4-argon", "effort": "medium"],
            seq: 11
        ), isReplay: false)
        XCTAssertEqual(model.engineId, "antigravity")
        XCTAssertEqual(model.activeModel, "gemini-4-neon")
        XCTAssertEqual(model.activeEffort, "high")

        // 3. Background `refresh()` receiving raw PTY scrollback must NOT overwrite chat turns or revert engine/model!
        returnRawPtyOnNextTranscript = true
        await model.refresh()
        XCTAssertEqual(model.items.map(\.role), [.user, .assistant])
        XCTAssertEqual(model.items.first?.text, "项目开发学习第一轮")
        XCTAssertEqual(model.engineId, "antigravity")
        XCTAssertEqual(model.activeModel, "gemini-4-neon")
    }

    func testModelPickerPrioritizesActiveProviderAndSelectedModel() {
        struct MockProv { let engine: String; let available: Bool }
        let input = [
            MockProv(engine: "claude", available: false),
            MockProv(engine: "codex", available: true),
            MockProv(engine: "antigravity", available: true),
            MockProv(engine: "opencode", available: false),
        ]

        // When Antigravity is active: Antigravity -> Codex (available) -> Claude & OpenCode (unavailable)
        let forAgy = RemoteAI.prioritizeProviders(input, activeEngine: "antigravity-ui", engineOf: \.engine, isAvailable: \.available)
        XCTAssertEqual(forAgy.map(\.engine), ["antigravity", "codex", "claude", "opencode"])

        // When Codex is active: Codex -> Antigravity (available) -> Claude & OpenCode (unavailable)
        let forCodex = RemoteAI.prioritizeProviders(input, activeEngine: "codex", engineOf: \.engine, isAvailable: \.available)
        XCTAssertEqual(forCodex.map(\.engine), ["codex", "antigravity", "claude", "opencode"])

        // Selected model floats to index 0 while preserving the natural order of remaining models.
        let models = ["gemini-4-neon-low", "gemini-4-neon-medium", "gemini-4-neon-high", "claude-opus-5-5"]
        let ordered = RemoteAI.prioritizeSelectedModel(models, selectedModelID: "gemini-4-neon-high", idOf: { $0 })
        XCTAssertEqual(ordered, ["gemini-4-neon-high", "gemini-4-neon-low", "gemini-4-neon-medium", "claude-opus-5-5"])

        let switched = RemoteAI.prioritizeSelectedModel(models, selectedModelID: "claude-opus-5-5", idOf: { $0 })
        XCTAssertEqual(switched, ["claude-opus-5-5", "gemini-4-neon-low", "gemini-4-neon-medium", "gemini-4-neon-high"])

        // T3 Code favorites sorting floats favorited models to the top while preserving natural order.
        let favs: Set<String> = ["claude-opus-5-5", "gemini-4-neon-high"]
        let favSorted = RemoteAI.prioritizeModelsWithFavorites(models) { favs.contains($0) }
        XCTAssertEqual(favSorted, ["gemini-4-neon-high", "claude-opus-5-5", "gemini-4-neon-low", "gemini-4-neon-medium"])

        // T3 Code short names, effort column titles, effort labels, and legacy Antigravity normalization.
        XCTAssertEqual(RemoteAI.shortModelName("Gemini 4 Neon"), "4 Neon")
        XCTAssertEqual(RemoteAI.shortModelName("Claude Opus 5.5"), "Opus 5.5")
        XCTAssertEqual(RemoteAI.shortModelName("GPT-6.2 Sol"), "6.2 Sol")
        XCTAssertEqual(RemoteAI.effortColumnTitle(for: "antigravity"), "Thinking Level")
        XCTAssertEqual(RemoteAI.effortColumnTitle(for: "codex"), "Reasoning")
        XCTAssertEqual(RemoteAI.effortDisplayLabel("xhigh", for: "antigravity"), "Extra")
        XCTAssertEqual(RemoteAI.effortDisplayLabel("xhigh", for: "codex"), "Extra High")
        let norm = RemoteAI.normalizeLegacyModelSelection(engine: "antigravity", model: "gemini-4-neon-xhigh", effort: "")
        XCTAssertEqual(norm.model, "gemini-4-neon")
        XCTAssertEqual(norm.effort, "xhigh")

        // Stacked agent logos must ONLY show conversed providers in `agentsUsed` and NOT stack uncommitted `agent`!
        let conversedOnly = AgentKind.resolveAll(agentsUsed: ["claude"], agent: "antigravity-ui", foregroundProcess: "agy")
        XCTAssertEqual(conversedOnly.map(\.id), ["claude"])
        let zeroTurnFallback = AgentKind.resolveAll(agentsUsed: [], agent: "antigravity-ui", foregroundProcess: "zsh")
        XCTAssertEqual(zeroTurnFallback.map(\.id), ["antigravity"])
    }
}
