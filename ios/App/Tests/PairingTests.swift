import CryptoKit
import VibeProtocol
import VibeTransport
import VibeTransportTesting
import XCTest
@testable import VibeApp

/// Pairing as the app does it: AppModel.pair (check, then save) and HostSession's first and later connections,
/// against a scripted backend and a scripted host.
@MainActor
final class PairingTests: XCTestCase {
    static let head = "sk-abcd1234-qrstuvwx"
    let backendURL = URL(string: "https://backend.test")!
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("pairing-\(UUID().uuidString).json")
    override func tearDown() { try? FileManager.default.removeItem(at: file) }

    struct Identity {
        let keys: HostKeys
        func fp2(_ tail: String = "QZ") -> String { HostFingerprint.pairingCheck(tail: tail, ed25519PublicKey: keys.ed25519, x25519PublicKey: keys.x25519)! }
        init() {
            keys = HostKeys(ed25519: Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString(),
                            x25519: Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation.base64EncodedString())
        }
    }

    func answer(_ keys: HostKeys?, url: String = "http://192.168.1.5:2308", tempKey: String? = nil) -> Data {
        var o: [String: Any] = ["tunnelUrl": url, "apiKey": Self.head]
        if let tempKey { o["tempKey"] = tempKey }
        if let keys { o["hostKeys"] = ["ed": keys.ed25519, "x": keys.x25519] }
        return try! JSONSerialization.data(withJSONObject: o)
    }

    func model(secrets: SecretStore = InMemorySecretStore(), id: Identity, url: String = "http://192.168.1.5:2308") -> AppModel {
        _ = FakeBackend.client { _ in (200, self.answer(id.keys, url: url, tempKey: "ABCDEF")) }
        return AppModel(store: ProfileStore(url: file), secrets: secrets, backendURL: backendURL,
                        makeBackend: { _ in FakeBackend.client { _ in (200, self.answer(id.keys, url: url, tempKey: "ABCDEF")) } })
    }

    // MARK: AppModel.pair

    func testPairingSavesTheComputerWithItsKeysPinnedAndTheCodeTailAsTheSecret() async throws {
        let id = Identity(), secrets = InMemorySecretStore()
        let app = model(secrets: secrets, id: id)
        let p = try await app.pair(code: "ABCDEFQZ\(id.fp2())", name: " Desk ")
        XCTAssertEqual(p.name, "Desk")
        XCTAssertEqual(p.hostX25519, id.keys.x25519)
        XCTAssertEqual(p.hostEd25519, id.keys.ed25519)
        XCTAssertEqual(p.backendURL, backendURL)
        XCTAssertEqual(p.pendingTempKey, "ABCDEF")
        XCTAssertEqual(p.apiKeyHead, Self.head)
        XCTAssertEqual(try secrets.get(p.secretAccount), "QZ", "until the computer hands over the real key, the secret is the code's tail")
        XCTAssertEqual(ProfileStore(url: file).load().profiles, [p], "saved to disk")
    }

    func testAKeySwapLeavesNoTraceOnThePhone() async throws {
        let real = Identity(), attacker = Identity()
        let secrets = InMemorySecretStore()
        let app = model(secrets: secrets, id: attacker)             // the backend answers with the attacker's keys
        do { _ = try await app.pair(code: "ABCDEFQZ\(real.fp2())", name: ""); XCTFail("must refuse") }
        catch { XCTAssertEqual(error as? PairingError, .fingerprintMismatch) }
        XCTAssertTrue(app.profiles.isEmpty)
        XCTAssertTrue(secrets.items.isEmpty, "the code's tail was not stored anywhere")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path) && !ProfileStore(url: file).load().profiles.isEmpty)
    }

    func testACodeWithoutAFingerprintIsRefusedWithoutAskingTheBackend() async throws {
        let id = Identity()
        let app = model(id: id)
        FakeBackend.requests = []
        do { _ = try await app.pair(code: "ABCDEFQZ", name: ""); XCTFail() }
        catch { XCTAssertEqual(error as? PairingError, .missingFingerprint) }
        XCTAssertTrue(FakeBackend.requests.isEmpty)
    }

    func testPairingAgainReplacesTheEntryAndKeepsItsIdentity() async throws {
        let first = Identity(), second = Identity()
        let secrets = InMemorySecretStore()
        let app = model(secrets: secrets, id: first)
        let a = try await app.pair(code: "ABCDEFQZ\(first.fp2())", name: "Desk")
        let b = try await model(secrets: secrets, id: second).pair(code: "ABCDEFWX\(second.fp2("WX"))", name: "")
        XCTAssertNotEqual(a.hostX25519, b.hostX25519)
        // a different AppModel instance over the same file sees one computer, not two
        let reopened = AppModel(store: ProfileStore(url: file), secrets: secrets)
        XCTAssertEqual(reopened.profiles.count, 1)
        XCTAssertEqual(reopened.profiles[0].id, a.id)
        XCTAssertEqual(reopened.profiles[0].hostX25519, second.keys.x25519)
        XCTAssertEqual(reopened.profiles[0].name, "Desk", "the name survives when none is given")
    }

    func testAKeychainFailureIsReportedAsStorageNotAsAWrongCode() async throws {
        final class Broken: SecretStore {
            func get(_ a: String) throws -> String? { nil }
            func set(_ v: String, for a: String) throws { throw SecretStoreError.keychain(-34018) }
            func remove(_ a: String) throws {}
        }
        let id = Identity()
        let app = model(secrets: Broken(), id: id)
        do { _ = try await app.pair(code: "ABCDEFQZ\(id.fp2())", name: ""); XCTFail() }
        catch { XCTAssertTrue(error is PairingStorageError) }
        XCTAssertTrue(app.profiles.isEmpty, "no half-added computer")
    }

    // MARK: HostSession: first connection

    func pairedProfile(_ id: Identity, pending: Bool = true) -> HostProfile {
        HostProfile(id: UUID(), name: "Desk", serverURL: URL(string: "http://192.168.1.5:2308")!, apiKeyHead: Self.head,
                    hostX25519: id.keys.x25519, addedAt: Date(), backendURL: backendURL, hostEd25519: id.keys.ed25519,
                    pendingTempKey: pending ? "ABCDEF" : nil)
    }

    @MainActor final class Host {
        var wires: [FakeWire] = []
        var endpoints: [URL] = []
        var reply: (FakeWire) -> Void = { $0.deliver("terminal:ready"); $0.deliver("device:approved") }
        func make(_ e: HostEndpoint) -> FakeWire {
            endpoints.append(e.url)
            let w = FakeWire()
            w.onEmit = { [unowned w] e, _ in if e == "device:clientReady" { self.reply(w) } }
            w.ackReply = { e, _ in e == "getSessions" ? [[["id": "s1", "name": "work"]] as [[String: Any]]] : e == "joinSession" ? [["success": true] as [String: Any]] : nil }
            wires.append(w)
            return w
        }
    }

    let fast = HostSession.Timing(openTimeout: 0.5, probeTimeout: 0.2, reconnectDelays: [0.02, 0.02, 0.02])

    func session(_ p: HostProfile, secret: String, host: Host, backend: BackendClient, secrets: InMemorySecretStore? = nil) -> (HostSession, InMemorySecretStore) {
        let store = secrets ?? InMemorySecretStore()
        try? store.set(secret, for: p.secretAccount)
        return (HostSession(profile: p, deviceId: "ios-test", secrets: store, makeWire: { host.make($0) }, makeBackend: { _ in backend }, timing: fast), store)
    }

    // MARK: the direct connection of the remote desktop

    final class DoorLink: DirectLink {
        static let url = URL(string: "http://127.0.0.1:50123")!
        var path: DirectPath? = .sameNetwork
        var isUsable: Bool { !closed }
        var onClosed: (() -> Void)?
        var closed = false
        func open() async throws -> HostEndpoint { HostEndpoint(url: Self.url, extraHeaders: ["x-9vibe-direct": "t"]) }
        func close() { closed = true }
    }

    func testTheDesktopMovesToTheDirectConnectionAndBack() async throws {
        let id = Identity(), host = Host()
        host.reply = { w in
            w.deliver("serverInfo", [["version": "1", "caps": ["direct": 1]]])
            w.deliver("terminal:ready"); w.deliver("device:approved")
        }
        let p = pairedProfile(id, pending: false)
        let store = InMemorySecretStore()
        try store.set("longtail", for: p.secretAccount)
        var links: [DoorLink] = []
        var keys: [String] = []
        let s = HostSession(profile: p, deviceId: "ios-test", secrets: store, makeWire: { host.make($0) },
                            makeBackend: { _ in FakeBackend.client { _ in (200, self.answer(id.keys)) } },
                            makeDirectLink: { _, key in keys.append(key); links.append(DoorLink()); return links.last! }, timing: fast)
        await s.connect()
        XCTAssertEqual(host.wires.count, 1, "nobody looks at the desktop, so there is no second connection")

        let desktop = s.tabDesktopModel
        desktop.appeared(hidden: false)
        XCTAssertEqual(host.wires[0].emitted("start-streaming").count, 1, "starts at once, through the relay")
        for _ in 0..<200 where host.wires.count < 2 || host.wires[1].emitted("start-streaming").isEmpty { try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertEqual(keys, [id.keys.ed25519])
        XCTAssertEqual(host.endpoints.last, DoorLink.url)
        XCTAssertEqual(host.wires[1].receivedAuth?["deviceId"] as? String, "ios-test")
        XCTAssertNotNil(host.wires[1].receivedAuth?["keyTailSealed"], "proves the key like any other connection")
        XCTAssertEqual(host.wires[1].emitted("start-streaming").count, 1)
        XCTAssertEqual(host.wires[0].emitted("stop-streaming").count, 1, "the relay does not go on carrying pictures nobody sees")

        // The relay connection drops: the picture does not care, and a drag goes on.
        host.wires[1].deliver("screen-dimensions", [["width": 1280, "height": 800, "logicalWidth": 1280, "logicalHeight": 800]])
        let tile: [UInt8] = [1, 0, 0, 0] + [0x3F, 0xF0, 0, 0, 0, 0, 0, 0] + [0, 0, 0, 0] + [UInt8](repeating: 0, count: 8)
            + [16, 0, 0, 0, 16, 0, 0, 0, 4, 0, 0, 0, 0, 0, 0, 0, 0xFF, 0xD8, 0xFF, 0xD9]
        host.wires[1].deliver("tiles-bin-v2", [Data(tile)])
        XCTAssertTrue(desktop.isStreaming)
        desktop.beginDrag(at: CGPoint(x: 10, y: 10))
        XCTAssertEqual(host.wires[1].emitted("mouse-press").count, 1)
        host.wires[0].drop("relay restarted")
        XCTAssertTrue(s.isDesktopAdmitted)
        XCTAssertNotEqual(desktop.notice, .reconnecting)
        for _ in 0..<200 where s.phase != .connected { try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertEqual(host.wires.count, 3)
        XCTAssertTrue(host.wires[2].emitted("start-streaming").isEmpty)
        XCTAssertEqual(host.wires[1].emitted("start-streaming").count, 1)
        XCTAssertTrue(host.wires[1].emitted("mouse-release").isEmpty, "the person still holds it")
        desktop.endDrag()
        XCTAssertEqual(host.wires[1].emitted("mouse-release").count, 1)

        // The direct link breaks: back to the relay, at once.
        links[0].onClosed?()
        XCTAssertEqual(host.wires[2].emitted("start-streaming").count, 1)
        XCTAssertNil(s.direct.connection)

        // The screen is closed: nothing is tried any more.
        desktop.disappeared()
        XCTAssertFalse(s.direct.isWanted)
        s.disconnect()
    }

    func testFirstConnectionRedeemsTheCodeThenLaterOnesDoNot() async throws {
        let id = Identity(), host = Host()
        let p = pairedProfile(id)
        let backend = FakeBackend.client { _ in (200, self.answer(id.keys, url: "http://192.168.1.77:2308")) }
        let (s, store) = session(p, secret: "QZ", host: host, backend: backend)
        var saved: [HostProfile] = []
        s.onProfileChanged = { saved.append($0) }
        host.reply = { w in
            w.deliver("device:keyIssued", [["tail": "longtail"]])
            w.deliver("terminal:ready"); w.deliver("device:approved")
        }
        await s.connect()
        XCTAssertEqual(s.phase, .connected)
        XCTAssertEqual(host.endpoints, [URL(string: "http://192.168.1.77:2308")!], "the address the backend gave NOW, not the one stored")
        let auth = try XCTUnwrap(host.wires[0].receivedAuth)
        XCTAssertEqual(auth["tempKey"] as? String, "ABCDEF")
        XCTAssertNotNil(auth["keyTailSealed"], "the code's tail is sealed to the pinned key")
        XCTAssertNil(auth["keyTail"], "never in clear")
        XCTAssertEqual(try store.get(p.secretAccount), "longtail", "the real key replaced the code's tail")
        XCTAssertEqual(saved.count, 1)
        XCTAssertNil(saved[0].pendingTempKey)
        XCTAssertNil(s.profile.pendingTempKey)

        // The connection drops and the app comes back: no code this time, and the new key.
        s.disconnect()
        host.reply = { w in w.deliver("terminal:ready"); w.deliver("device:approved") }
        await s.connect()
        let again = try XCTUnwrap(host.wires.last?.receivedAuth)
        XCTAssertNil(again["tempKey"], "a spent code is never sent again")
        XCTAssertEqual(saved.count, 1, "the profile is saved once")
    }

    func testAWrongOrUsedCodeIsReportedAsSuchAndNotRetried() async throws {
        let id = Identity(), host = Host()
        host.reply = { $0.deliver("device:tailRejected", [["reason": "mismatch"]]) }
        let backend = FakeBackend.client { _ in (200, self.answer(id.keys)) }
        let (s, _) = session(pairedProfile(id), secret: "QZ", host: host, backend: backend)
        await s.connect()
        XCTAssertEqual(s.phase, .failed(.codeRefused))
        try? await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(host.wires.count, 1, "a burned code must not be tried again")
        // The same refusal on an ordinary paired computer is a wrong key, not a code problem.
        let (t, _) = session(pairedProfile(id, pending: false), secret: "longtail", host: Host(), backend: backend)
        let h2 = Host(); h2.reply = host.reply
        let (u, _) = session(pairedProfile(id, pending: false), secret: "longtail", host: h2, backend: backend)
        _ = t
        await u.connect()
        XCTAssertEqual(u.phase, .failed(.rejected(.mismatch)))
    }

    // MARK: HostSession: later connections

    func testKeysTheBackendSwapsInLaterAreRefusedBeforeAnythingIsSent() async throws {
        let id = Identity(), attacker = Identity(), host = Host()
        let backend = FakeBackend.client { _ in (200, self.answer(attacker.keys, url: "https://evil.example.com")) }
        let (s, _) = session(pairedProfile(id, pending: false), secret: "longtail", host: host, backend: backend)
        await s.connect()
        XCTAssertEqual(s.phase, .failed(.hostKeyChanged))
        try? await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertTrue(host.wires.isEmpty, "no connection was opened, so no key material went anywhere")
        XCTAssertEqual(s.phase, .failed(.hostKeyChanged), "and it is not retried")
    }

    func testBackendAnswersMapToWhatThePersonSees() async throws {
        let id = Identity()
        let cases: [(Int, String, HostSession.Failure)] = [
            (404, "Session not found or expired", .computerGone), (401, "Invalid API key", .computerGone),
            (503, "agent-offline", .hostOffline), (503, "Server not ready. Please wait...", .hostOffline), (429, "x", .unreachable),
        ]
        for (status, message, expected) in cases {
            let host = Host()
            let backend = FakeBackend.client { _ in (status, try! JSONSerialization.data(withJSONObject: ["error": message])) }
            let timing = HostSession.Timing(openTimeout: 0.5, probeTimeout: 0.2, reconnectDelays: [])    // no automatic retries here
            let store = InMemorySecretStore(); let p = pairedProfile(id, pending: false); try store.set("longtail", for: p.secretAccount)
            let s = HostSession(profile: p, deviceId: "t", secrets: store, makeWire: { host.make($0) }, makeBackend: { _ in backend }, timing: timing)
            await s.connect()
            XCTAssertEqual(s.phase, .failed(expected), "\(status) \(message)")
            XCTAssertTrue(host.wires.isEmpty)
        }
    }

    func testAComputerThatIsOfflineForAMomentIsRetried() async throws {
        let id = Identity(), host = Host()
        var calls = 0
        let backend = FakeBackend.client { _ in
            calls += 1
            return calls < 3 ? (503, try! JSONSerialization.data(withJSONObject: ["error": "agent-offline"])) : (200, self.answer(id.keys))
        }
        let (s, _) = session(pairedProfile(id, pending: false), secret: "longtail", host: host, backend: backend)
        await s.connect()
        XCTAssertEqual(s.phase, .failed(.hostOffline))
        for _ in 0..<200 where s.phase != .connected { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(s.phase, .connected)
        XCTAssertEqual(calls, 3)
    }

    func testLeavingWhileTheBackendIsAnsweringOpensNothing() async throws {
        let id = Identity(), host = Host()
        let backend = FakeBackend.client { _ in Thread.sleep(forTimeInterval: 0.3); return (200, self.answer(id.keys)) }
        let (s, _) = session(pairedProfile(id, pending: false), secret: "longtail", host: host, backend: backend)
        let task = Task { await s.connect() }
        try? await Task.sleep(nanoseconds: 80_000_000)
        s.disconnect()
        await task.value
        XCTAssertEqual(s.phase, .idle)
        XCTAssertTrue(host.wires.isEmpty)
    }

    func testAComputerAddedByAddressDoesNotTouchTheBackend() async throws {
        let host = Host()
        FakeBackend.requests = []
        let backend = FakeBackend.client { _ in XCTFail("no backend call expected"); return (500, Data()) }
        let p = HostProfile(id: UUID(), name: "Mac", serverURL: URL(string: "http://10.0.0.2:2308")!, apiKeyHead: Self.head, hostX25519: nil, addedAt: Date())
        let (s, _) = session(p, secret: "mnpqrstu", host: host, backend: backend)
        await s.connect()
        XCTAssertEqual(s.phase, .connected)
        XCTAssertEqual(host.endpoints, [p.serverURL])
        XCTAssertTrue(FakeBackend.requests.isEmpty)
    }

    func testFastCachedReconnectSkipsBackendRoundTripAndFallsBackIfTunnelURLChanged() async throws {
        let id = Identity(), host = Host()
        var resolveCalls = 0
        var advertisedURL = "http://192.168.1.50:2308"
        var brokenURLs: Set<String> = []
        let backend = FakeBackend.client { _ in
            resolveCalls += 1
            return (200, self.answer(id.keys, url: advertisedURL))
        }
        let store = InMemorySecretStore()
        let p = pairedProfile(id, pending: false)
        try store.set("longtail", for: p.secretAccount)
        let timing = HostSession.Timing(openTimeout: 0.4, probeTimeout: 0.15, reconnectDelays: [0.02], fastDirectTimeout: 0.25)
        let s = HostSession(profile: p, deviceId: "ios-test", secrets: store, makeWire: { endpoint in
            let w = host.make(endpoint)
            if brokenURLs.contains(endpoint.url.absoluteString) { w.refuseConnect = true }
            return w
        }, makeBackend: { _ in backend }, timing: timing)

        // 1. Initial connect resolves via backend (1 call) and caches tunnel URL.
        await s.connect()
        XCTAssertEqual(s.phase, .connected)
        XCTAssertEqual(resolveCalls, 1)
        XCTAssertEqual(host.endpoints.last?.absoluteString, "http://192.168.1.50:2308")

        // 2. Transient drop -> fast reconnect dials cached URL DIRECTLY (still 1 backend call = zero backend round-trip!).
        host.wires.last?.drop("wifi blip")
        for _ in 0..<100 where s.phase != .connected { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(s.phase, .connected)
        XCTAssertEqual(resolveCalls, 1, "in-session reconnect reuses verified tunnel URL without extra backend round-trip")
        XCTAssertEqual(host.endpoints.last?.absoluteString, "http://192.168.1.50:2308")

        // 3. Old tunnel URL stops responding (host restarted on a new tunnel URL) -> falls back seamlessly to backend!
        brokenURLs.insert("http://192.168.1.50:2308")
        advertisedURL = "http://192.168.1.99:2308"
        host.wires.last?.drop("host restarted")
        for _ in 0..<150 where s.phase != .connected { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(s.phase, .connected)
        XCTAssertEqual(resolveCalls, 2, "stale tunnel URL triggers automatic backend re-resolution")
        XCTAssertEqual(host.endpoints.last?.absoluteString, "http://192.168.1.99:2308")
    }

    /// Through the relay a dial takes longer than the head start of the remembered address. The backend names the same
    /// address, so the dial goes on: starting it again made every return to the app twice as slow.
    func testASlowDialToTheAddressTheBackendConfirmsIsNotStartedAgain() async throws {
        let id = Identity(), host = Host()
        let backend = FakeBackend.client { _ in (200, self.answer(id.keys)) }
        let store = InMemorySecretStore()
        let p = pairedProfile(id, pending: false)
        try store.set("longtail", for: p.secretAccount)
        let timing = HostSession.Timing(openTimeout: 5, probeTimeout: 0.15, reconnectDelays: [0.02], fastDirectTimeout: 0.1, silentDialTimeout: 2)
        let s = HostSession(profile: p, deviceId: "ios-test", secrets: store, makeWire: { host.make($0) }, makeBackend: { _ in backend }, timing: timing)
        await s.connect()
        XCTAssertEqual(host.wires.count, 1)

        host.reply = { w in
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 500_000_000)
                w.deliver("terminal:ready"); w.deliver("device:approved")
            }
        }
        host.wires[0].drop("the phone slept")
        for _ in 0..<150 where s.phase != .connected { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(s.phase, .connected)
        XCTAssertEqual(host.wires.count, 2, "one dial, not one that is given up and another")

        // It is given up when nothing answers at all, also by the second attempt, which has no remembered address.
        host.reply = { _ in }
        let short = HostSession.Timing(openTimeout: 30, probeTimeout: 0.15, reconnectDelays: [], fastDirectTimeout: 0.1, silentDialTimeout: 0.3)
        let t = HostSession(profile: p, deviceId: "ios-test", secrets: store, makeWire: { host.make($0) }, makeBackend: { _ in backend }, timing: short)
        await t.connect()
        XCTAssertEqual(t.phase, .failed(.unreachable))
        let from = Date()
        await t.retry()
        XCTAssertEqual(t.phase, .failed(.unreachable))
        XCTAssertLessThan(Date().timeIntervalSince(from), 3)
    }

    func testCloudBootstrapConnectsWithoutPreStoredTailAndSavesIssuedPermanentTail() async throws {
        let id = Identity(), host = Host()
        host.reply = { w in
            w.deliver("device:keyIssued", [["tail": "mnpqrstu"]])
            w.deliver("terminal:ready"); w.deliver("device:approved")
        }
        let backend = FakeBackend.client { _ in (200, self.answer(id.keys, url: "http://192.168.1.55:2308")) }
        let store = InMemorySecretStore()
        let p = pairedProfile(id, pending: false)
        XCTAssertNil(try store.get(p.secretAccount))

        let proofIdentity = CloudProofIdentity()
        let bootstrap = try proofIdentity.makeRedeemBootstrap(
            apiKeyHead: p.apiKeyHead,
            deviceId: "ios-second-device",
            bootstrapToken: "btok_second_device_0123456789abcdef"
        )
        var qrCompletedCount = 0
        let s = HostSession(profile: p, deviceId: "ios-second-device", secrets: store,
                            makeWire: { host.make($0) }, makeBackend: { _ in backend }, timing: fast)
        s.pendingCloudBootstrap = bootstrap
        s.onQRPairingCompleted = { _ in qrCompletedCount += 1 }

        await s.connect()
        XCTAssertEqual(s.phase, .connected)
        XCTAssertNil(s.pendingCloudBootstrap, "single-use bootstrap must be cleared after connect")
        XCTAssertEqual(try store.get(p.secretAccount), "mnpqrstu", "permanent TAIL received via device:keyIssued is persisted in Keychain")
        XCTAssertEqual(qrCompletedCount, 0, "Cloud Connect bootstrap must not fire QR-pairing completion callback")
        let auth = try XCTUnwrap(host.wires.first?.receivedAuth)
        let cb = try XCTUnwrap(auth["cloudBootstrap"] as? [String: Any])
        XCTAssertEqual(cb["token"] as? String, bootstrap.token)
        XCTAssertNil(auth["keyTail"])
        XCTAssertNil(auth["keyTailSealed"])

        // Next connect uses the stored permanent TAIL (sealed) and never sends cloudBootstrap again.
        s.disconnect()
        host.reply = { w in w.deliver("terminal:ready"); w.deliver("device:approved") }
        await s.connect()
        XCTAssertEqual(s.phase, .connected)
        let nextAuth = try XCTUnwrap(host.wires.last?.receivedAuth)
        XCTAssertNil(nextAuth["cloudBootstrap"])
        XCTAssertNotNil(nextAuth["keyTailSealed"])
    }

    func testQRPairingFiresOnQRPairingCompletedWhenKeyIssued() async throws {
        let id = Identity(), host = Host()
        host.reply = { w in
            w.deliver("device:keyIssued", [["tail": "mnpqrstu"]])
            w.deliver("terminal:ready"); w.deliver("device:approved")
        }
        let backend = FakeBackend.client { _ in (200, self.answer(id.keys, url: "http://192.168.1.56:2308")) }
        let store = InMemorySecretStore()
        let p = pairedProfile(id, pending: true)
        try store.set("QZ", for: p.secretAccount)

        var confirmedHeads: [String] = []
        let s = HostSession(profile: p, deviceId: "ios-first-device", secrets: store,
                            makeWire: { host.make($0) }, makeBackend: { _ in backend }, timing: fast)
        s.onQRPairingCompleted = { confirmedHeads.append($0.apiKeyHead) }

        await s.connect()
        XCTAssertEqual(s.phase, .connected)
        XCTAssertEqual(try store.get(p.secretAccount), "mnpqrstu")
        XCTAssertEqual(confirmedHeads, [p.apiKeyHead])
    }
}
