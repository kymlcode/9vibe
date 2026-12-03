import XCTest
@testable import VibeTransport
import VibeTransportTesting

@MainActor
final class RemoteAIAndUsageTests: XCTestCase {
    func testRemoteAINormalizedEngineStripsUISuffixAndAliases() {
        XCTAssertEqual(RemoteAI.normalizedEngine(from: "claude-ui"), "claude")
        XCTAssertEqual(RemoteAI.normalizedEngine(from: "codex-ui"), "codex")
        XCTAssertEqual(RemoteAI.normalizedEngine(from: "antigravity-ui"), "antigravity")
        XCTAssertEqual(RemoteAI.normalizedEngine(from: "agy"), "antigravity")
        XCTAssertEqual(RemoteAI.normalizedEngine(from: "claude-code"), "claude")
        XCTAssertNil(RemoteAI.normalizedEngine(from: "zsh"))
        XCTAssertNil(RemoteAI.normalizedEngine(from: ""))
    }

    func testRemoteAIModelsOptionsPromptAndStopWirePayloads() async throws {
        let wire = FakeWire.admitting()
        wire.ackReply = { event, _ in
            switch event {
            case "ai:models":
                return [[
                    "ok": true,
                    "engine": "codex",
                    "defaultModel": "gpt-5.4",
                    "defaultEffort": "high",
                    "modelOptions": [
                        [
                            "id": "gpt-5.4",
                            "label": "GPT-5.4",
                            "short": "5.4",
                            "desc": "Flagship",
                            "efforts": ["low", "medium", "high", "xhigh"],
                            "defaultEffort": "high",
                            "contextWindow": 272000
                        ]
                    ]
                ]]
            case "ai:options":
                return [["ok": true]]
            case "ai:prompt":
                return [["ok": true]]
            case "ai:stop":
                return [["ok": true]]
            default:
                return [["ok": true]]
            }
        }
        let conn = HostConnection(
            endpoint: HostEndpoint(url: URL(string: "http://127.0.0.1:2308")!),
            identity: DeviceIdentity(deviceId: "test-dev"),
            credentials: Credentials(apiKeyHead: "sk-12345678-abcdefgh", tail: "zzzzzzzz"),
            wire: wire
        )
        try await conn.open(timeout: 2)
        let ai = RemoteAI { conn }

        let cat = try await ai.models(engine: "codex")
        XCTAssertEqual(cat.defaultModel, "gpt-5.4")
        XCTAssertEqual(cat.defaultEffort, "high")
        XCTAssertEqual(cat.modelOptions.first?.efforts, ["low", "medium", "high", "xhigh"])
        XCTAssertEqual(cat.modelOptions.first?.contextWindow, 272000)

        try await ai.setOptions(sessionId: "s1", model: "gpt-5.4", effort: "xhigh")
        let optPayload = wire.emitted("ai:options").first?.first as? [String: Any]
        XCTAssertEqual(optPayload?["sessionId"] as? String, "s1")
        XCTAssertEqual((optPayload?["options"] as? [String: Any])?["model"] as? String, "gpt-5.4")
        XCTAssertEqual((optPayload?["options"] as? [String: Any])?["effort"] as? String, "xhigh")

        let att = RemoteAI.Attachment(filename: "shot.png", mimeType: "image/png", data: Data([0x89, 0x50, 0x4E, 0x47]))
        try await ai.sendPrompt(sessionId: "s1", message: "Inspect this", cwd: "/repo", attachments: [att])
        let promptPayload = wire.emitted("ai:prompt").first?.first as? [String: Any]
        XCTAssertEqual(promptPayload?["message"] as? String, "Inspect this")
        let wireAtts = promptPayload?["attachments"] as? [[String: Any]]
        XCTAssertEqual(wireAtts?.first?["filename"] as? String, "shot.png")
        XCTAssertEqual(wireAtts?.first?["type"] as? String, "image/png")
        XCTAssertEqual(wireAtts?.first?["content"] as? String, Data([0x89, 0x50, 0x4E, 0x47]).base64EncodedString())

        try await ai.stop(sessionId: "s1")
        let stopPayload = wire.emitted("ai:stop").first?.first as? [String: Any]
        XCTAssertEqual(stopPayload?["sessionId"] as? String, "s1")
    }

    func testRemoteUsageParseAndFormatters() throws {
        let nowMs = Date().timeIntervalSince1970 * 1000
        let raw: [String: Any] = [
            "success": true,
            "windowDays": 7,
            "generatedAt": nowMs,
            "isHourly": false,
            "totalTokens": 14100,
            "costUsd": 0.425,
            "cacheSavingsUsd": 0.08,
            "unpricedShare": 0.0,
            "sessions": 2,
            "tokens": [
                "uncachedInputTokens": 4000,
                "cachedInputTokens": 6000,
                "cacheCreationTokens": 2000,
                "outputTokens": 2100,
                "reasoningTokens": 200
            ],
            "categoryCost": [
                "input": 0.1,
                "cacheRead": 0.02,
                "cacheWrite": 0.05,
                "output": 0.255,
                "unsplit": 0.0
            ],
            "providers": [
                [
                    "provider": "claude",
                    "totalTokens": 9500,
                    "costUsd": 0.35,
                    "sessions": 1,
                    "tokenShare": 0.673,
                    "costShare": 0.823,
                    "tokens": ["uncachedInputTokens": 1000, "cachedInputTokens": 5000, "cacheCreationTokens": 2000, "outputTokens": 1500, "reasoningTokens": 0]
                ]
            ],
            "periods": [
                [
                    "key": "2026-11-26",
                    "dateMs": nowMs,
                    "totalTokens": 14100,
                    "costUsd": 0.425,
                    "byProvider": ["claude": ["totalTokens": 9500, "costUsd": 0.35]]
                ]
            ],
            "models": [
                [
                    "provider": "claude",
                    "model": "claude-opus-5-5",
                    "totalTokens": 9500,
                    "unpricedTokens": 0,
                    "costUsd": 0.35,
                    "cacheSavingsUsd": 0.07,
                    "sessions": 1,
                    "tokenShare": 0.673,
                    "costShare": 0.823,
                    "isCostUnknown": false,
                    "tokens": ["uncachedInputTokens": 1000, "cachedInputTokens": 5000, "cacheCreationTokens": 2000, "outputTokens": 1500, "reasoningTokens": 0]
                ]
            ],
            "scannedFiles": 2
        ]
        let summary = try RemoteUsage.parse(raw)
        XCTAssertEqual(summary.windowDays, 7)
        XCTAssertEqual(summary.totalTokens, 14100)
        XCTAssertEqual(summary.providers.first?.displayName, "Claude Code")
        XCTAssertEqual(summary.models.first?.model, "claude-opus-5-5")
        XCTAssertEqual(RemoteUsage.formatTokens(1_500_000), "1.5M")
        XCTAssertEqual(RemoteUsage.formatUsd(0.425), "$0.42")
        XCTAssertEqual(RemoteUsage.formatPercent(0.004), "<1%")
    }
}
