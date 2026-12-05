import Foundation
import VibeTransport
import XCTest
@testable import WorkbenchCore

/// This Mac's own connection against a real host in the sandbox, over the real socket library:
/// `node shared/tools/run-with-host.mjs -- sh -c 'cd mac/WorkbenchCore && swift test --filter LocalHostLiveTests'`
@MainActor
final class LocalHostLiveTests: XCTestCase {
    private struct Key: Decodable { let key: String; let hostPublicKey: String; let hostX25519Key: String }
    private struct Pending: Decodable { struct Device: Decodable { let socketId: String; let deviceId: String }; let pending: [Device] }

    private func hostURL() throws -> URL {
        guard let text = ProcessInfo.processInfo.environment["VIBE_HOST_URL"], let url = URL(string: text) else {
            throw XCTSkip("no sandboxed host (see run-with-host.mjs)")
        }
        return url
    }

    private func currentKey(_ host: URL) async -> LocalHostKey? {
        guard let (data, _) = try? await URLSession.shared.data(from: host.appendingPathComponent("api/key/local")),
              let k = try? JSONDecoder().decode(Key.self, from: data) else { return nil }
        return LocalHostKey(key: k.key, hostKeys: HostKeys(ed25519: k.hostPublicKey, x25519: k.hostX25519Key))
    }

    private func approve(_ deviceId: String, at host: URL) async throws {
        for _ in 0..<40 {
            let (data, _) = try await URLSession.shared.data(from: host.appendingPathComponent("api/device/pending"))
            if let mine = try JSONDecoder().decode(Pending.self, from: data).pending.first(where: { $0.deviceId == deviceId }) {
                var req = URLRequest(url: host.appendingPathComponent("api/device/approve"))
                req.httpMethod = "POST"
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.httpBody = try JSONSerialization.data(withJSONObject: ["socketId": mine.socketId])
                _ = try await URLSession.shared.data(for: req)
                return
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTFail("the device never asked")
    }

    func testAStaleKeyIsRenewedFromTheHostItselfAndConnects() async throws {
        let host = try hostURL()
        let current = await currentKey(host)
        let key = try XCTUnwrap(current)
        let secrets = InMemorySecretStore()
        let stale = ComputerProfile(name: "This Mac", kind: .thisMac, serverURL: host, apiKeyHead: "sk-abcd1234-retired1",
                                    hostX25519: key.hostKeys.x25519, hostEd25519: key.hostKeys.ed25519)
        try secrets.set("retired1", for: stale.secretAccount)
        let s = ComputerSession(profile: stale, deviceId: ComputerStore.newDeviceId(), secrets: secrets)
        s.currentLocalKey = { [weak self] in await self?.currentKey(host) }
        s.onAwaitingApproval = { [weak self] s in
            Task { do { try await self?.approve(s.deviceId, at: host) } catch { XCTFail("approve: \(error)") } }
        }
        let begun = Date()
        await s.connect()
        XCTAssertEqual(s.phase, .connected)
        XCTAssertEqual(s.profile.id, stale.id)
        XCTAssertEqual(s.profile.apiKeyHead, key.apiKeyHead)
        print("stale key to connected: \(Int(Date().timeIntervalSince(begun) * 1000)) ms")

        // The next start of the app: key right, device known.
        s.disconnect()
        let again = ComputerSession(profile: s.profile, deviceId: s.deviceId, secrets: secrets)
        let start = Date()
        await again.connect()
        XCTAssertEqual(again.phase, .connected)
        print("known key to connected: \(Int(Date().timeIntervalSince(start) * 1000)) ms")
        again.disconnect()
    }

    /// The shared conversation (ios/VibeConversation) with what a real host really sends, before and after a reconnect.
    func testAConversationReadsARealTerminalAndGoesOnAfterAReconnect() async throws {
        let host = try hostURL()
        let current = await currentKey(host)
        let key = try XCTUnwrap(current)
        let secrets = InMemorySecretStore()
        let profile = ComputerProfile(name: "This Mac", kind: .thisMac, serverURL: host, apiKeyHead: key.apiKeyHead,
                                      hostX25519: key.hostKeys.x25519, hostEd25519: key.hostKeys.ed25519)
        try secrets.set(key.tail, for: profile.secretAccount)
        let s = ComputerSession(profile: profile, deviceId: ComputerStore.newDeviceId(), secrets: secrets)
        s.onAwaitingApproval = { [weak self] s in
            Task { do { try await self?.approve(s.deviceId, at: host) } catch { XCTFail("approve: \(error)") } }
        }
        await s.connect()
        XCTAssertEqual(s.phase, .connected)
        let terminal = try await s.createTerminal(name: "live conversation", cwd: ProcessInfo.processInfo.environment["VIBE_WORKDIR"])
        await s.refreshTerminals()
        let conversation = ConversationModel(session: s, terminalID: terminal)
        conversation.startLive()
        defer { conversation.stopLive(); s.disconnect() }
        func shows(_ text: String) async throws -> Bool {
            for _ in 0..<80 {
                if conversation.allItems.contains(where: { $0.text.contains(text) }) { return true }
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            return false
        }
        try conversation.send("echo BEFORE_$((6*7))")
        let before = try await shows("BEFORE_42")
        XCTAssertTrue(before)

        s.disconnect()
        await s.connect()
        XCTAssertEqual(s.phase, .connected)
        try conversation.send("echo AFTER_$((6*7))")
        let after = try await shows("AFTER_42")
        XCTAssertTrue(after, "nothing arrives after a reconnect")
        XCTAssertEqual(Set(conversation.allItems.map(\.id)).count, conversation.allItems.count)
    }

    func testAPortNobodyListensOnIsGivenUpInSeconds() async throws {
        _ = try hostURL()
        let secrets = InMemorySecretStore()
        let nobody = ComputerProfile(name: "This Mac", kind: .thisMac, serverURL: URL(string: "http://127.0.0.1:9")!, apiKeyHead: "sk-abcd1234-qrstuvwx")
        try secrets.set("mnpqrstu", for: nobody.secretAccount)
        let s = ComputerSession(profile: nobody, deviceId: ComputerStore.newDeviceId(), secrets: secrets)
        s.reconnectDelays = []
        let begun = Date()
        await s.connect()
        XCTAssertEqual(s.phase, .failed(.unreachable))
        let took = Date().timeIntervalSince(begun)
        print("closed port given up after \(Int(took * 1000)) ms")
        XCTAssertLessThan(took, 4)
    }
}
