import SwiftUI
import UserNotifications
import XCTest
@testable import VibeApp
import VibeProtocol
import VibeTransport
import VibeTransportTesting

@MainActor
final class Stage8Tests: XCTestCase {
    private func makeSession(wire: FakeWire) async throws -> HostSession {
        let profile = HostProfile(
            id: UUID(),
            name: "Stage 8 Mac",
            serverURL: URL(string: "http://127.0.0.1:2308")!,
            apiKeyHead: "sk-abcd1234-qrstuvwx",
            hostX25519: nil,
            addedAt: Date()
        )
        let secrets = InMemorySecretStore()
        try secrets.set("mnpqrstu", for: profile.secretAccount)
        let session = HostSession(profile: profile, deviceId: "ios-s8-app", secrets: secrets, makeWire: { _ in wire })
        await session.connect()
        return session
    }

    func testAgentNotificationPolicySuppressesActiveViewDuplicatesAndDisabledRules() {
        let full = AgentNotificationPolicy(notifyOnDone: true, notifyOnBlocked: true)

        // Fresh working -> done / blocked notify when user is NOT staring at that exact terminal.
        XCTAssertTrue(full.shouldNotify(previous: .working, next: .done, isViewingSameTerminal: false))
        XCTAssertTrue(full.shouldNotify(previous: .working, next: .blocked, isViewingSameTerminal: false))
        XCTAssertTrue(full.shouldNotify(previous: nil, next: .blocked, isViewingSameTerminal: false))

        // Actively viewing the exact same terminal suppresses banners cleanly.
        XCTAssertFalse(full.shouldNotify(previous: .working, next: .done, isViewingSameTerminal: true))
        XCTAssertFalse(full.shouldNotify(previous: .working, next: .blocked, isViewingSameTerminal: true))

        // Repeated identical states & non-alert states never notify.
        XCTAssertFalse(full.shouldNotify(previous: .done, next: .done, isViewingSameTerminal: false))
        XCTAssertFalse(full.shouldNotify(previous: .blocked, next: .blocked, isViewingSameTerminal: false))
        XCTAssertFalse(full.shouldNotify(previous: .idle, next: .working, isViewingSameTerminal: false))
        XCTAssertFalse(full.shouldNotify(previous: .working, next: .idle, isViewingSameTerminal: false))
        XCTAssertFalse(full.shouldNotify(previous: .working, next: .sleep, isViewingSameTerminal: false))

        // Individual category toggles are respected.
        let blockedOnly = AgentNotificationPolicy(notifyOnDone: false, notifyOnBlocked: true)
        XCTAssertFalse(blockedOnly.shouldNotify(previous: .working, next: .done, isViewingSameTerminal: false))
        XCTAssertTrue(blockedOnly.shouldNotify(previous: .working, next: .blocked, isViewingSameTerminal: false))

        let doneOnly = AgentNotificationPolicy(notifyOnDone: true, notifyOnBlocked: false)
        XCTAssertTrue(doneOnly.shouldNotify(previous: .working, next: .done, isViewingSameTerminal: false))
        XCTAssertFalse(doneOnly.shouldNotify(previous: .working, next: .blocked, isViewingSameTerminal: false))
    }

    func testAgentNotificationManagerDispatchesRequestsLogsFeedAndClearsDelivered() async {
        let manager = AgentNotificationManager()
        var scheduled: [UNNotificationRequest] = []
        var cleared: [[String]] = []
        manager.scheduleSystemNotification = { req in scheduled.append(req) }
        manager.clearDeliveredNotifications = { ids in cleared.append(ids) }

        let computerID = UUID()
        let settings = TerminalSettings()
        settings.notifyOnAgentDone = true
        settings.notifyOnAgentBlocked = true
        settings.notifySoundEnabled = true

        // 1. Blocked transition schedules a time-sensitive notification with jump-to-session userInfo.
        manager.handleTransition(
            computerID: computerID,
            computerName: "Studio Mac",
            terminalID: "term-7",
            terminalTitle: "Claude Code",
            agent: "claude",
            previous: .working,
            next: TerminalSession.AgentStatus(state: .blocked, tool: "claude", message: "Run npm test?"),
            isViewingSameTerminal: false,
            settings: settings
        )
        try? await Task.sleep(nanoseconds: 30_000_000)

        XCTAssertEqual(manager.recentAlerts.count, 1)
        XCTAssertEqual(manager.recentAlerts.first?.state, .blocked)
        XCTAssertEqual(scheduled.count, 1)
        let blockedReq = scheduled[0]
        XCTAssertEqual(blockedReq.identifier, AgentNotificationPolicy.identifier(computerID: computerID, terminalID: "term-7"))
        XCTAssertEqual(blockedReq.content.subtitle, "Studio Mac")
        XCTAssertEqual(blockedReq.content.body, "Run npm test?")
        XCTAssertEqual(blockedReq.content.interruptionLevel, .timeSensitive)
        XCTAssertEqual(blockedReq.content.userInfo["computerID"] as? String, computerID.uuidString)
        XCTAssertEqual(blockedReq.content.userInfo["terminalID"] as? String, "term-7")

        // 2. Active-terminal suppression drops a subsequent completion alert cleanly.
        manager.handleTransition(
            computerID: computerID,
            computerName: "Studio Mac",
            terminalID: "term-7",
            terminalTitle: "Claude Code",
            agent: "claude",
            previous: .working,
            next: TerminalSession.AgentStatus(state: .done, tool: "claude"),
            isViewingSameTerminal: true,
            settings: settings
        )
        try? await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertEqual(scheduled.count, 1, "active view suppresses local notification")

        // 3. Clearing delivered alerts removes the exact terminal identifier.
        manager.clearDelivered(computerID: computerID, terminalID: "term-7")
        XCTAssertEqual(cleared.last, [AgentNotificationPolicy.identifier(computerID: computerID, terminalID: "term-7")])
    }

    func testHostSessionSkipsInitialHydrationAlertsFiresOnLiveTransitionAndUpdatesServerInfo() async throws {
        let wire = FakeWire.admitting()
        wire.ackReply = { event, items in
            switch event {
            case "getSessions":
                return [[["id": "t-1", "name": "Claude", "agent": "claude"]]]
            case "getWorkspaces":
                return [[]]
            case "setArtifactEnabled":
                let enabled = (items.first as? [String: Any])?["enabled"] as? Bool ?? false
                return [["success": true, "enabled": enabled]]
            default:
                return [["success": true]]
            }
        }
        let session = try await makeSession(wire: wire)
        defer { session.disconnect() }

        var transitions: [(String, TerminalSession.AgentStatus.State?, TerminalSession.AgentStatus.State)] = []
        session.onAgentStatusTransition = { tid, prev, next in
            transitions.append((tid, prev, next.state))
        }

        // Initial hydration with an already-done session must NOT spam a notification.
        wire.deliver("statusState", [["t-1": ["state": "done", "tool": "claude"]]])
        XCTAssertTrue(transitions.isEmpty, "initial statusState hydration establishes baseline silently")

        // Live transitions fire `onAgentStatusTransition`.
        wire.deliver("statusChange", [["sessionId": "t-1", "state": "working", "tool": "claude"]])
        wire.deliver("statusChange", [["sessionId": "t-1", "state": "blocked", "tool": "claude", "message": "Approve edit?"]])
        XCTAssertEqual(transitions.count, 2)
        XCTAssertEqual(transitions.last?.0, "t-1")
        XCTAssertEqual(transitions.last?.1, .working)
        XCTAssertEqual(transitions.last?.2, .blocked)

        // Live serverInfo + Artifact MCP toggle + graceful restart.
        wire.deliver("serverInfo", [["version": "1.9.4", "platform": "darwin", "daemonMode": true, "artifactEnabled": false]])
        XCTAssertEqual(session.hostServerInfo?.version, "1.9.4")
        XCTAssertEqual(session.hostServerInfo?.artifactEnabled, false)

        let updated = try await session.setArtifactEnabled(true)
        XCTAssertTrue(updated)
        XCTAssertEqual(session.hostServerInfo?.artifactEnabled, true)

        try session.requestHostRestart()
        XCTAssertEqual(wire.emitted("requestRestart").count, 1)
    }

    func testCanvasTerminalDefaultsToGUIAndTogglesPerBlock() async throws {
        let wire = FakeWire.admitting()
        wire.ackReply = { event, _ in
            switch event {
            case "getSessions": return [[["id": "t-1", "name": "Claude", "agent": "claude"], ["id": "t-2", "name": "Codex", "agent": "codex"]]]
            case "getWorkspaces": return [[]]
            default: return [["success": true]]
            }
        }
        let session = try await makeSession(wire: wire)
        defer { session.disconnect() }

        let model = WorkspaceModel(session: session, store: nil)
        let firstID = try XCTUnwrap(model.workspace.blocks.first?.id)
        XCTAssertTrue(model.add(.terminal(sessionID: "t-2")))
        let secondID = try XCTUnwrap(model.workspace.blocks.first(where: { $0.id != firstID })?.id)

        XCTAssertEqual(model.displayMode(for: firstID), .gui, "canvas terminal windows default to GUI mode")
        XCTAssertEqual(model.displayMode(for: secondID), .gui)

        model.toggleDisplayMode(for: firstID)
        XCTAssertEqual(model.displayMode(for: firstID), .cli)
        XCTAssertEqual(model.displayMode(for: secondID), .gui, "toggling one window leaves other windows unchanged")

        model.setDisplayMode(.gui, for: firstID)
        XCTAssertEqual(model.displayMode(for: firstID), .gui)
    }

    func testIOSRemoteSkillParserAndComposerHelpersMatchDesktop() {
        let yaml = """
        ---
        name: firecrawl-crawl
        description: |
          Crawl websites recursively.
          Returns clean Markdown output.
        inputs:
          - name: FIRECRAWL_API_KEY
            description: Nested secret description must not win
        ---
        # Body
        """
        let parsed = IOSRemoteSkill.parseSkillFrontmatter(yaml, fallbackName: "fallback")
        XCTAssertEqual(parsed.name, "firecrawl-crawl")
        XCTAssertEqual(parsed.description, "Crawl websites recursively. Returns clean Markdown output.")

        let triggerAt = IOSComposerTrigger.detect(in: "check @src/app.swift")
        XCTAssertEqual(triggerAt?.kind, .file)
        XCTAssertEqual(triggerAt?.query, "src/app.swift")

        let triggerHash = IOSComposerTrigger.detect(in: "use #firecrawl")
        XCTAssertEqual(triggerHash?.kind, .skill)
        XCTAssertEqual(triggerHash?.query, "firecrawl")

        let triggerSlash = IOSComposerTrigger.detect(in: "/mod")
        XCTAssertEqual(triggerSlash?.kind, .command)
        XCTAssertEqual(triggerSlash?.query, "mod")

        let mentions = IOSInlineMention.extract(from: "Inspect @src/a.swift with #deploy now")
        XCTAssertEqual(mentions.map(\.kind), [.file, .skill])
        XCTAssertEqual(mentions.map(\.value), ["src/a.swift", "deploy"])

        let composed = IOSChatCitation.composePrompt(
            citations: [
                IOSChatCitation(entryID: "m1", quotedText: "let x = 1", comment: "Use constant"),
                IOSChatCitation(entryID: "m2", quotedText: "let y = 2", comment: "")
            ],
            body: "Please refactor"
        )
        XCTAssertTrue(composed.contains("[Citation 1]\n> let x = 1\nNote: Use constant"))
        XCTAssertTrue(composed.contains("[Citation 2]\n> let y = 2"))
        XCTAssertTrue(composed.hasSuffix("Please refactor"))
    }

    /// A conversation without messages is read again and again; only the first read may show the loading screen.
    func testAnEmptyConversationDoesNotReloadWithEveryPoll() async throws {
        let wire = FakeWire.admitting()
        var answers = true
        wire.ackReply = { event, _ in
            switch event {
            case "getSessions": return [[["id": "empty", "name": "Claude", "agent": "claude", "cwd": "/repo"]]]
            case "getWorkspaces": return [[]]
            case "getSessionTranscript":
                return answers ? [["success": true, "source": "transcript", "agent": "claude", "totalCount": 0, "truncated": false, "items": [[String: Any]]()] as [String: Any]] : nil
            default: return [["success": true]]
            }
        }
        let profile = HostProfile(id: UUID(), name: "Mac", serverURL: URL(string: "http://10.0.0.2:2308")!,
                                  apiKeyHead: "sk-abcd1234-qrstuvwx", hostX25519: nil, addedAt: Date())
        let secrets = InMemorySecretStore()
        try secrets.set("mnpqrstu", for: profile.secretAccount)
        let session = HostSession(profile: profile, deviceId: "ios-test", secrets: secrets, makeWire: { _ in wire })
        await session.connect()
        var convo = session.conversation(for: "empty")

        func statesDuring(_ work: @escaping @MainActor () async -> Void) async -> [IOSConversationModel.Load] {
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

        convo = session.conversation(for: "other")
        await convo.refresh()
        guard case .failed = convo.load else { return XCTFail("a first read without an answer is one") }
        answers = true
        seen = await statesDuring { await convo.retry() }
        XCTAssertEqual(seen, [.loading, .loaded], "the Retry button does show the loading screen")

        answers = false
        convo = session.conversation(for: "third")
        await convo.refresh()
        wire.drop("the network changed")
        await convo.retry()
        guard case .failed = convo.load else { return XCTFail("without a connection Retry leaves the error page, not an empty conversation") }
    }

    func testIOSConversationModelSilentSwitchAndTimelineFolding() async throws {
        let wire = FakeWire.admitting()
        wire.ackReply = { event, _ in
            switch event {
            case "getSessions":
                return [[["id": "ios-c1", "name": "Codex", "agent": "codex", "cwd": "/repo"]]]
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
                    "totalCount": 4,
                    "truncated": false,
                    "items": [
                        ["role": "user", "text": "Fix layout"],
                        ["role": "tool", "title": "Read", "text": "a.swift"],
                        ["role": "tool", "title": "Edit", "text": "a.swift"],
                        ["role": "assistant", "text": "Done"]
                    ]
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
                        ["id": "deepseek-v4", "label": "DeepSeek V4", "efforts": ["low", "medium", "high"], "defaultEffort": "high"]
                    ]
                ]]
            case "ai:options":
                return [["ok": true, "model": "deepseek-v4", "effort": "high"]]
            default:
                return [["success": true]]
            }
        }
        let session = try await makeSession(wire: wire)
        defer { session.disconnect() }

        let convo = session.conversation(for: "ios-c1")
        await convo.refresh()
        await convo.refreshModelCatalog()

        XCTAssertEqual(convo.activeModel, "gpt-5.4")
        XCTAssertEqual(convo.activeEffort, "medium")
        XCTAssertEqual(convo.timelineEntries.count, 3, "consecutive tool calls fold into one work-log entry")

        try await convo.switchModel("deepseek-v4", effort: "high")
        XCTAssertEqual(convo.activeModel, "deepseek-v4")
        XCTAssertEqual(convo.activeEffort, "high")
        XCTAssertEqual(wire.emitted("ai:options").count, 1)
        XCTAssertEqual(wire.emitted("setSessionMode").count, 0)
        XCTAssertEqual(wire.emitted("ai:prompt").count, 0)
        XCTAssertEqual(wire.emitted("input").count, 0)

        await convo.refresh()
        XCTAssertEqual(convo.activeModel, "deepseek-v4", "stale transcript refresh must not clobber explicit selection")
    }

    // MARK: Canvas GUI history window & stray-terminal fixes (2026-11-27)

    func testEmptyPollAndAttachKeepHistoryUntilExplicitReset() async throws {
        let wire = FakeWire.admitting()
        var rows = [["role": "assistant", "text": "Existing answer"]]
        wire.ackReply = { event, _ in
            switch event {
            case "getSessions": return [[["id": "thread", "name": "Codex", "agent": "codex"]]]
            case "getSessionTranscript": return [["success": true, "source": "transcript", "items": rows]]
            case "ai:create": return [["ok": true, "session": ["events": []]]]
            default: return [["success": true]]
            }
        }
        let session = try await makeSession(wire: wire)
        defer { session.disconnect() }
        let convo = session.conversation(for: "thread")
        await convo.refresh()
        rows = []
        await convo.refresh()
        XCTAssertEqual(convo.items.last?.text, "Existing answer")
        await convo.forceRefresh()
        XCTAssertEqual(convo.timelineEntries.count, 1)
        let attached = await convo.attachStructuredAI(forceModeSwitch: false)
        XCTAssertTrue(attached)
        XCTAssertEqual(convo.items.last?.text, "Existing answer")
        wire.deliver("ai:event", [["sessionId": "thread", "event": "user_message", "data": ["text": "Next"]]])
        XCTAssertEqual(Set(convo.items.map(\.id)).count, 2)
        wire.deliver("ai:event", [["sessionId": "thread", "event": "conversation_reset"]])
        XCTAssertTrue(convo.timelineEntries.isEmpty)
    }

    func testNarrowConversationShowsLatestRowAfterHistoryAndLongMessageArrive() async throws {
        let wire = FakeWire.admitting()
        var rows: [[String: String]] = []
        wire.ackReply = { event, _ in
            switch event {
            case "getSessions": return [[["id": "thread", "name": "Codex", "agent": "codex"]]]
            case "getSessionTranscript": return [["success": true, "source": "transcript", "items": rows]]
            case "ai:create", "ai:prompt": return [["ok": true]]
            default: return [["success": true]]
            }
        }
        let session = try await makeSession(wire: wire)
        defer { session.disconnect() }
        let convo = session.conversation(for: "thread")
        let pane = session.pane(UUID(), preferring: "thread", autoCreate: false)
        let chat = IOSConversationView(session: session, conversation: convo, pane: pane, onSwitchToCLI: {})
        let width: CGFloat = 280
        let host = UIHostingController(rootView: chat.frame(width: width, height: 440))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        window.layoutIfNeeded()
        func descendants(_ view: UIView) -> [UIView] {
            [view] + view.subviews.flatMap(descendants)
        }
        func assertVisibleTail(_ text: String, line: UInt = #line) async throws {
            let deadline = ContinuousClock.now + .seconds(4)
            repeat {
                window.layoutIfNeeded()
                let views = descendants(host.view)
                if let row = views.compactMap({ $0 as? UITextView }).first(where: { $0.text == text }),
                   let scroll = views.compactMap({ $0 as? UIScrollView }).first(where: {
                       !($0 is UITextView) && row.isDescendant(of: $0) && $0.contentSize.height > $0.bounds.height
                   }) {
                    let rect = row.convert(row.bounds, to: scroll)
                    if rect.intersects(scroll.bounds), rect.maxY <= scroll.bounds.maxY + 2 {
                        XCTAssertLessThanOrEqual(scroll.bounds.width, width + 1, line: line)
                        XCTAssertLessThanOrEqual(scroll.contentSize.width, scroll.bounds.width + 1, line: line)
                        XCTAssertGreaterThanOrEqual(rect.minX, scroll.bounds.minX - 1, line: line)
                        XCTAssertLessThanOrEqual(rect.maxX, scroll.bounds.maxX + 1, line: line)
                        return
                    }
                }
                try await Task.sleep(for: .milliseconds(30))
            } while ContinuousClock.now < deadline
            XCTFail("Latest row was not visible above the composer", line: line)
        }

        rows = (0..<80).map { ["role": "assistant", "text": "历史消息 \($0)"] }
        await convo.refresh()
        try await assertVisibleTail("历史消息 79")
        let longPrompt = String(repeating: "没有空格的长指令", count: 35)
        try await convo.sendPrompt(longPrompt)
        XCTAssertEqual(wire.emitted("ai:prompt").count, 1)
        wire.deliver("ai:event", [["sessionId": "thread", "event": "user_message", "data": ["text": longPrompt]]])
        try await assertVisibleTail(longPrompt)
        let reply = "流式回复"
        wire.deliver("ai:event", [["sessionId": "thread", "event": "delta", "data": ["text": reply]]])
        try await assertVisibleTail(reply)
        let more = String(repeating: "继续输出", count: 60)
        wire.deliver("ai:event", [["sessionId": "thread", "event": "delta", "data": ["text": more]]])
        try await assertVisibleTail(reply + more)
    }

    func testWorkspaceKeepsChatAndComposerInsidePhoneWhileAgentIsWorking() async throws {
        let wire = FakeWire.admitting()
        let firstPrompt = "你是什么模型？"
        let reply = "我是 Google 开发的 **Gemini 4 Neon** 大语言模型。"
        let nextPrompt = "你是什么模型"
        wire.ackReply = { event, _ in
            switch event {
            case "getSessions":
                return [[["id": "thread", "name": "Codex", "agent": "codex", "workspaceId": "project"]]]
            case "getWorkspaces":
                return [[["id": "project", "name": "remotecoding", "path": "/tmp/remotecoding"]]]
            case "getSessionTranscript":
                return [["success": true, "source": "transcript",
                         "items": [["role": "user", "text": firstPrompt], ["role": "assistant", "text": reply]]]]
            case "ai:create", "ai:prompt": return [["ok": true]]
            default: return [["success": true]]
            }
        }
        let session = try await makeSession(wire: wire)
        defer { session.disconnect() }
        let storeURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = ProfileStore(url: storeURL)
        defer { try? FileManager.default.removeItem(at: storeURL) }
        var otherProfile = session.profile
        otherProfile.id = UUID()
        try store.save(.init(deviceId: "test-device", profiles: [session.profile, otherProfile]))
        let app = AppModel(store: store, secrets: InMemorySecretStore())
        let workspace = WorkspaceModel(session: session, store: nil)
        XCTAssertTrue(workspace.add(.note(title: "Notes", text: "")))
        workspace.openTerminal("thread")
        let host = UIHostingController(rootView: SessionView(session: session, workspace: workspace).environment(app))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let parent = UIViewController()
        window.rootViewController = parent
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        parent.addChild(host)
        parent.view.addSubview(host.view)
        host.view.frame = CGRect(x: 0, y: 0, width: 375, height: 640)
        host.didMove(toParent: parent)
        func textViews(in view: UIView) -> [UITextView] {
            if let textView = view as? UITextView { return [textView] }
            return view.subviews.flatMap { textViews(in: $0) }
        }
        let conversation = session.conversation(for: "thread")
        let historyDisplayed = await until {
            host.view.layoutIfNeeded()
            return textViews(in: host.view).contains { $0.text == firstPrompt }
        }
        XCTAssertTrue(historyDisplayed)
        let composer = try XCTUnwrap(KeyboardTapDismiss.keepKeyboardViews.allObjects.first { $0.window === window })
        let composerBefore = composer.convert(composer.bounds, to: host.view)

        try await conversation.sendPrompt(nextPrompt)
        wire.deliver("ai:event", [["sessionId": "thread", "event": "user_message", "data": ["text": nextPrompt]]])
        wire.deliver("statusChange", [["sessionId": "thread", "state": "working", "tool": "codex"]])
        let promptDisplayed = await until {
            host.view.layoutIfNeeded()
            return textViews(in: host.view).contains { $0.text == nextPrompt }
        }
        XCTAssertTrue(promptDisplayed)
        XCTAssertEqual(session.agentStatus(for: "thread")?.state, .working)
        let texts = textViews(in: host.view)
        let question = try XCTUnwrap(texts.first { $0.text == nextPrompt })
        let answer = try XCTUnwrap(texts.first { $0.text.contains("Gemini 4 Neon") })
        let composerAfter = composer.convert(composer.bounds, to: host.view)
        let questionRect = question.convert(question.bounds, to: host.view)
        let answerRect = answer.convert(answer.bounds, to: host.view)
        let bounds = host.view.bounds
        XCTContext.runActivity(named: "Working state in a 375 pt workspace") { activity in
            let geometry = "composer before \(composerBefore), composer working \(composerAfter), prompt \(questionRect), reply \(answerRect)"
            let measured = XCTAttachment(string: geometry)
            measured.name = "Workspace geometry"
            measured.lifetime = .keepAlways
            activity.add(measured)
            let rendering = UIGraphicsImageRenderer(bounds: bounds).image { _ in
                host.view.drawHierarchy(in: bounds, afterScreenUpdates: true)
            }
            let attachment = XCTAttachment(image: rendering)
            attachment.name = "Working conversation"
            attachment.lifetime = .keepAlways
            activity.add(attachment)
        }
        XCTAssertEqual(composerAfter.minX, composerBefore.minX, accuracy: 1)
        XCTAssertEqual(composerAfter.maxX, composerBefore.maxX, accuracy: 1)
        XCTAssertGreaterThanOrEqual(composerAfter.minX, bounds.minX + 8)
        XCTAssertLessThanOrEqual(composerAfter.maxX, bounds.maxX - 8)
        XCTAssertGreaterThanOrEqual(answerRect.minX, bounds.minX + 10)
        XCTAssertLessThanOrEqual(answerRect.maxX, bounds.maxX - 10)
        XCTAssertGreaterThan(questionRect.minX, bounds.midX)
        XCTAssertLessThanOrEqual(questionRect.maxX, bounds.maxX - 20)
    }

    func testConversationItemIDsStayStableAcrossSlidingAndGrowingWindows() {
        typealias Item = TerminalSession.TranscriptItem
        // The host numbers the returned tail 0..<n; 300 items exist in total.
        let tail = (0..<120).map { Item(id: $0, role: $0 % 2 == 0 ? .user : .assistant, text: "m\($0 + 180)") }
        let first = IOSConversationModel.stabilizedItems(tail, totalCount: 300)
        XCTAssertEqual(first.first?.id, 180)
        XCTAssertEqual(first.last?.id, 299)
        // One more item arrived: the same texts must keep the same ids.
        let slid = (0..<120).map { Item(id: $0, role: $0 % 2 == 0 ? .assistant : .user, text: "m\($0 + 181)") }
        let second = IOSConversationModel.stabilizedItems(slid, totalCount: 301)
        XCTAssertEqual(second.first(where: { $0.text == "m200" })?.id, first.first(where: { $0.text == "m200" })?.id)
        // A larger window (older history) keeps every already-shown id.
        let grown = (0..<301).map { Item(id: $0, role: .assistant, text: "m\($0)") }
        let third = IOSConversationModel.stabilizedItems(grown, totalCount: 301)
        XCTAssertEqual(third.first(where: { $0.text == "m250" })?.id, second.first(where: { $0.text == "m250" })?.id)
        // A complete transcript is returned untouched.
        XCTAssertEqual(IOSConversationModel.stabilizedItems(grown, totalCount: 301), grown)

        XCTAssertEqual(IOSConversationModel.nextItemLimit(after: 300), 1000)
        XCTAssertEqual(IOSConversationModel.nextItemLimit(after: 1000), 3500)
        XCTAssertEqual(IOSConversationModel.nextItemLimit(after: 3500), 10000)
        XCTAssertEqual(IOSConversationModel.nextItemLimit(after: 10000), 20000)
        XCTAssertEqual(IOSConversationModel.nextItemLimit(after: 20000), 20000)
    }

    func testConversationLoadOlderAsksForALargerWindow() async throws {
        let wire = FakeWire.admitting()
        wire.ackReply = { event, items in
            switch event {
            case "getSessions": return [[["id": "c-1", "name": "Claude", "agent": "claude"]]]
            case "getWorkspaces": return [[]]
            case "getSessionTranscript":
                let limit = (items.first as? [String: Any])?["maxItems"] as? Int ?? 300
                let count = min(limit, 1500)
                let rows: [[String: Any]] = (0..<count).map { ["role": $0 % 2 == 0 ? "user" : "assistant", "text": "row \(1500 - count + $0)"] }
                return [["success": true, "source": "transcript", "agent": "claude", "totalCount": 1500, "truncated": count < 1500, "items": rows]]
            default: return [["success": true]]
            }
        }
        let session = try await makeSession(wire: wire)
        defer { session.disconnect() }

        let convo = session.conversation(for: "c-1")
        await convo.refresh()
        XCTAssertEqual(convo.items.count, 600)
        XCTAssertTrue(convo.canLoadOlder)
        let newestID = convo.items.last?.id
        await convo.loadOlder()
        XCTAssertEqual(convo.itemLimit, 1000)
        XCTAssertEqual(convo.items.count, 1000)
        XCTAssertEqual(convo.items.last?.id, newestID, "the newest row keeps its identity while older rows load above it")
        await convo.loadOlder()
        XCTAssertEqual(convo.items.count, 1500)
        XCTAssertFalse(convo.canLoadOlder, "everything is loaded")
        let limits = wire.emitted("getSessionTranscript").compactMap { ($0.first as? [String: Any])?["maxItems"] as? Int }
        XCTAssertEqual(limits, [600, 1000, 3500])
    }

    func testConversationLoadOlderPaginatesByCursorAllTheWayToTurnOne() async throws {
        let wire = FakeWire.admitting()
        wire.ackReply = { event, items in
            switch event {
            case "getSessions": return [[["id": "c-2", "name": "Claude", "agent": "claude"]]]
            case "getWorkspaces": return [[]]
            case "getSessionTranscript":
                let req = items.first as? [String: Any]
                let limit = req?["maxItems"] as? Int ?? 600
                let end = (req?["beforeIndex"] as? Int).map { min(max($0, 0), 1500) } ?? 1500
                let start = max(0, end - limit)
                let rows: [[String: Any]] = (start..<end).map { ["role": $0 % 2 == 0 ? "user" : "assistant", "text": "row \($0)"] }
                return [[
                    "success": true, "source": "transcript", "agent": "claude",
                    "totalCount": 1500, "startIndex": start, "truncated": start > 0, "items": rows
                ]]
            default: return [["success": true]]
            }
        }
        let session = try await makeSession(wire: wire)
        defer { session.disconnect() }

        let convo = session.conversation(for: "c-2")
        await convo.refresh()
        XCTAssertEqual(convo.items.count, 600)
        XCTAssertEqual(convo.items.first?.id, 900)
        XCTAssertTrue(convo.canLoadOlder)

        await convo.loadOlder()
        XCTAssertEqual(convo.items.count, 1200)
        XCTAssertEqual(convo.items.first?.id, 300)
        XCTAssertTrue(convo.canLoadOlder)

        // Background tail refresh must NOT wipe out already-paginated older items!
        await convo.refresh()
        XCTAssertEqual(convo.items.count, 1200)
        XCTAssertEqual(convo.items.first?.id, 300)

        await convo.loadOlder()
        XCTAssertEqual(convo.items.count, 1500)
        XCTAssertEqual(convo.items.first?.id, 0)
        XCTAssertFalse(convo.canLoadOlder)
    }

    func testCanvasNeverAutoCreatesOrAdoptsTerminalsOutsideTheActiveFolder() async throws {
        let box = ScopedHostBox()
        let wire = FakeWire.admitting()
        wire.ackReply = { [box] event, items in box.reply(event, items) }
        let session = try await makeSession(wire: wire)
        defer { session.disconnect() }

        // The Canvas reopens scoped to folder A (restored scope), whose only terminal is gone: its block is a placeholder.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("s8-scope-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let key = "workspaceFolderScope.\(session.profile.id.uuidString.lowercased())"
        UserDefaults.standard.set("folder:ws-a", forKey: key)
        defer { UserDefaults.standard.removeObject(forKey: key) }
        let model = WorkspaceModel(session: session, store: WorkspaceStore(directory: dir))
        XCTAssertEqual(model.folderScope, .folder(id: "ws-a"))

        let created = await until { !box.created.isEmpty }
        XCTAssertTrue(created)
        let pane = try XCTUnwrap(model.workspace.blocks.first.flatMap { model.pane(for: $0.id) })
        XCTAssertNotEqual(pane.terminalID, "t-outside", "a terminal from another folder is never adopted")
        XCTAssertEqual(box.created.count, 1)
        XCTAssertEqual(box.created.first?["workspaceId"] as? String, "ws-a", "an auto-created terminal goes into the active folder")
        XCTAssertEqual(box.created.first?["cwd"] as? String, "/tmp/ws-a")
    }

    func testWelcomeOnboardingSkipAndAuthGateChaining() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("s8-onboard-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let model = AppModel(
            store: ProfileStore(url: dir.appendingPathComponent("profiles.json")),
            secrets: InMemorySecretStore()
        )

        // Default signed-out launch opens the initial Welcome/Sign-In screen and blocks host features.
        XCTAssertTrue(model.shouldShowWelcomeAuth)
        XCTAssertFalse(model.canUseConnectedFeatures)

        // Skipping lets the user browse the whole app starting on Workspace, while staying gated.
        model.skipAuthOnboarding()
        XCTAssertFalse(model.shouldShowWelcomeAuth)
        XCTAssertFalse(model.canUseConnectedFeatures)
        XCTAssertEqual(model.activeTab, .sessions)

        // Requesting Add Computer while signed out opens the Sign-In gate instead of AddHostView.
        model.requestAddComputer()
        XCTAssertTrue(model.showingAuthSheet)
        XCTAssertFalse(model.showingAddComputer)
        XCTAssertNotNil(model.authGatePrompt)

        // Once authentication succeeds, the deferred Add Computer action fires automatically.
        model.completePostAuthTransition()
        XCTAssertFalse(model.showingAuthSheet)
        XCTAssertNil(model.authGatePrompt)
        XCTAssertTrue(model.showingAddComputer)

        // T3 Settings deep-link navigation pushes onto settingsPath cleanly.
        model.openCloudSyncSettings()
        XCTAssertEqual(model.activeTab, .settings)
        XCTAssertEqual(model.settingsPath, [.sync])

        // Signing out resets navigation and brings the user back to the initial Welcome screen.
        await model.signOutAndResetSession()
        XCTAssertTrue(model.settingsPath.isEmpty)
        XCTAssertEqual(model.activeTab, .sessions)
        XCTAssertTrue(model.shouldShowWelcomeAuth)
    }

    private func until(_ condition: () -> Bool, timeout: TimeInterval = 3) async -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return condition()
    }
}

/// A host with two folders and one terminal in folder B, recording every terminal the app creates.
@MainActor
private final class ScopedHostBox {
    var sessions: [[String: Any]] = [["id": "t-outside", "name": "Other", "workspaceId": "ws-b", "cwd": "/tmp/ws-b"]]
    var created: [[String: Any]] = []

    func reply(_ event: String, _ items: [Any]) -> [Any]? {
        switch event {
        case "getSessions": return [sessions]
        case "getWorkspaces": return [[["id": "ws-a", "name": "A", "path": "/tmp/ws-a"], ["id": "ws-b", "name": "B", "path": "/tmp/ws-b"]]]
        case "createSession":
            let payload = items.first as? [String: Any] ?? [:]
            created.append(payload)
            let id = "t-new-\(created.count)"
            var row: [String: Any] = ["id": id, "name": payload["name"] as? String ?? "t"]
            if let ws = payload["workspaceId"] as? String { row["workspaceId"] = ws }
            sessions.append(row)
            return [["success": true, "sessionId": id] as [String: Any]]
        case "joinSession": return [["success": true, "name": "t", "total": 0, "replaySize": 0] as [String: Any]]
        default: return [["success": true] as [String: Any]]
        }
    }
}

