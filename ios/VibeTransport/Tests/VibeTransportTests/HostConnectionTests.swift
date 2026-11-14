import CryptoKit
import VibeProtocol
import VibeTransportTesting
import XCTest
@testable import VibeTransport

/// The connection state machine, against a scripted host (no network). The live-host tests prove the same flows
/// against the real thing; these pin down the edge cases that are hard to provoke there.
@MainActor
final class HostConnectionTests: XCTestCase {
    let endpoint = HostEndpoint(url: URL(string: "http://127.0.0.1:2308")!)
    let identity = DeviceIdentity(deviceId: "dev-1", instance: "t")
    let head = "sk-abcd1234-qrstuvwx"

    func credentials(tail: String? = "mnpqrstu", pinned: String? = nil, tempKey: String? = nil) -> Credentials {
        Credentials(apiKeyHead: head, tail: tail, pinnedHostX25519: pinned, tempKey: tempKey)
    }

    func connection(_ wire: FakeWire, _ creds: Credentials? = nil) -> HostConnection {
        HostConnection(endpoint: endpoint, identity: identity, credentials: creds ?? credentials(), wire: wire)
    }

    /// Poll the main actor until `condition` holds.
    func until(_ seconds: Double = 2, _ condition: @escaping @MainActor () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        return condition()
    }

    // MARK: handshake payload

    func testAuthIsSealedWhenTheHostKeyIsPinned() async throws {
        let hostKey = Curve25519.KeyAgreement.PrivateKey()
        let wire = FakeWire.admitting()
        let conn = connection(wire, credentials(pinned: B64.encode(hostKey.publicKey.rawRepresentation)))
        try await conn.open(timeout: 2)
        let auth = try XCTUnwrap(wire.receivedAuth)
        XCTAssertEqual(auth["deviceId"] as? String, "dev-1")
        XCTAssertEqual(auth["peerId"] as? String, "dev-1:t")
        XCTAssertEqual(auth["apiKey"] as? String, head)
        XCTAssertNil(auth["keyTail"], "a pinned key means the tail never travels in clear")
        XCTAssertNil(auth["connectionMode"], "the host never reads it")
        let sealed = try XCTUnwrap(auth["keyTailSealed"] as? [String: String])
        XCTAssertEqual(Set(sealed.keys), ["epk", "iv", "ct"])
        let opened = TailSeal.open(.init(epk: sealed["epk"]!, iv: sealed["iv"]!, ct: sealed["ct"]!), hostPrivateKey: hostKey)
        XCTAssertEqual(opened, "mnpqrstu", "only the pinned host can read it")
    }

    func testEveryAttemptSealsFreshly() async throws {
        let hostKey = Curve25519.KeyAgreement.PrivateKey()
        let creds = credentials(pinned: B64.encode(hostKey.publicKey.rawRepresentation))
        let a = creds.handshakeAuth(identity: identity)["keyTailSealed"] as? [String: String]
        let b = creds.handshakeAuth(identity: identity)["keyTailSealed"] as? [String: String]
        XCTAssertNotNil(a)
        XCTAssertNotEqual(a?["epk"], b?["epk"], "a fresh ephemeral key per attempt")
        XCTAssertNotEqual(a?["ct"], b?["ct"])
    }

    func testAuthFallsBackToThePlainTailWithoutAPinnedKey() async throws {
        let wire = FakeWire.admitting()
        try await connection(wire).open(timeout: 2)
        XCTAssertEqual(wire.receivedAuth?["keyTail"] as? String, "mnpqrstu")
        XCTAssertNil(wire.receivedAuth?["keyTailSealed"])
    }

    func testAnUnusablePinnedKeyAlsoFallsBackInsteadOfSendingNothing() {
        let auth = credentials(pinned: "not-a-key").handshakeAuth(identity: identity)
        XCTAssertEqual(auth["keyTail"] as? String, "mnpqrstu")
    }

    func testPairingSendsTheTempKeyAndNoTailWhenThereIsNone() async throws {
        let auth = credentials(tail: nil, tempKey: "ABC123").handshakeAuth(identity: identity)
        XCTAssertEqual(auth["tempKey"] as? String, "ABC123")
        XCTAssertNil(auth["keyTail"]); XCTAssertNil(auth["keyTailSealed"])
        XCTAssertNil(credentials(tail: "").handshakeAuth(identity: identity)["keyTail"], "an empty tail is no tail")
    }

    func testCapsAndReadyAreSentOnlyAfterTheConnectionIsUp() async throws {
        let wire = FakeWire.admitting()
        let conn = connection(wire)
        try await conn.open(timeout: 2)
        XCTAssertEqual(wire.droppedEmits, [], "the real library drops anything emitted earlier")
        XCTAssertEqual(wire.emitted.map(\.event), ["caps", "device:clientReady"], "capabilities first, then ready")
        XCTAssertEqual((wire.emitted[0].items.first as? [String: Any])?["binOut"] as? Bool, true)
    }

    // MARK: admission

    func testAdmissionNeedsBothEventsInEitherOrder() async throws {
        for order in [["terminal:ready", "device:approved"], ["device:approved", "terminal:ready"]] {
            let wire = FakeWire()
            wire.onEmit = { [unowned wire] e, _ in if e == "device:clientReady" { order.forEach { wire.deliver($0) } } }
            let conn = connection(wire)
            try await conn.open(timeout: 2)
            XCTAssertEqual(conn.state, .admitted, "\(order)")
        }
        // Only one of them is not enough.
        let wire = FakeWire()
        wire.onEmit = { [unowned wire] e, _ in if e == "device:clientReady" { wire.deliver("device:approved") } }
        let conn = connection(wire)
        do { try await conn.open(timeout: 0.2); XCTFail("must not be admitted") } catch let e as HostError { XCTAssertEqual(e, .timeout) }
        XCTAssertNotEqual(conn.state, .admitted)
    }

    func testWaitsForTheHostUserThenIsAdmitted() async throws {
        let host = FakeWire.requiringApproval()
        let conn = connection(host.wire)
        var states: [HostConnection.State] = []
        conn.onStateChange = { states.append($0) }
        let opening = Task { try await conn.open(timeout: 5) }
        let reached1 = await until { conn.state == .awaitingHostApproval }
        XCTAssertTrue(reached1)
        XCTAssertFalse(conn.state == .admitted)
        host.approve()
        try await opening.value
        XCTAssertEqual(states, [.connecting, .awaitingHostApproval, .admitted])
    }

    func testTheHostUserCanRefuse() async throws {
        let host = FakeWire.requiringApproval()
        let conn = connection(host.wire)
        let opening = Task { try await conn.open(timeout: 5) }
        let reached2 = await until { conn.state == .awaitingHostApproval }
        XCTAssertTrue(reached2)
        host.hostUserSaysNo()
        do { try await opening.value; XCTFail() } catch let e as HostError { XCTAssertEqual(e, .rejected(.deviceRejected)) }
        XCTAssertEqual(conn.state, .rejected(.deviceRejected))
    }

    func testEveryRejectionReasonIsMapped() async throws {
        let cases: [(String, RejectReason)] = [("mismatch", .mismatch), ("seal-unreadable", .sealUnreadable),
                                               ("proof-timeout", .proofTimeout), ("something-new", .other("something-new"))]
        for (wireReason, expected) in cases {
            let conn = connection(FakeWire.rejecting(wireReason))
            do { try await conn.open(timeout: 2); XCTFail(wireReason) } catch let e as HostError { XCTAssertEqual(e, .rejected(expected), wireReason) }
            XCTAssertEqual(conn.state, .rejected(expected))
        }
    }

    func testARejectionKeepsItsReasonEvenThoughTheHostThenHangsUp() async throws {
        let wire = FakeWire.rejecting("mismatch")
        let conn = connection(wire)
        _ = try? await conn.open(timeout: 2)
        wire.drop("server namespace disconnect")      // the host closes the socket after refusing
        XCTAssertEqual(conn.state, .rejected(.mismatch), "the disconnect must not overwrite why we were refused")
    }

    func testKeyIssuedDuringPairingIsHandedToTheOwner() async throws {
        let wire = FakeWire.admitting()
        let conn = connection(wire, credentials(tail: "ABCD", tempKey: "XYZ789"))
        var issued: String?
        conn.onKeyIssued = { issued = $0 }
        try await conn.open(timeout: 2)
        wire.deliver("device:keyIssued", [["tail": "longtermt"]])
        XCTAssertEqual(issued, "longtermt")
    }

    // MARK: failure and misuse

    func testOpenTimesOutWhenTheServerIsUnreachable() async throws {
        let wire = FakeWire()
        wire.refuseConnect = true
        let conn = connection(wire)
        do { try await conn.open(timeout: 0.1); XCTFail() } catch let e as HostError { XCTAssertEqual(e, .timeout) }
        XCTAssertEqual(wire.connectCount, 1)
    }

    func testOpenCannotBeCalledTwice() async throws {
        let conn = connection(FakeWire.admitting())
        try await conn.open(timeout: 2)
        do { try await conn.open(timeout: 2); XCTFail() } catch let e as HostError { XCTAssertEqual(e, .notAdmitted) }
    }

    func testClosingWhileOpeningFailsTheOpen() async throws {
        let host = FakeWire.requiringApproval()
        let conn = connection(host.wire)
        let opening = Task { try await conn.open(timeout: 5) }
        let reached3 = await until { conn.state == .awaitingHostApproval }
        XCTAssertTrue(reached3)
        conn.close()
        do { try await opening.value; XCTFail() } catch let e as HostError { XCTAssertEqual(e, .connectionLost("closed by client")) }
        XCTAssertEqual(conn.state, .closed("closed by client"))
    }

    func testRequestsAndSendsAreRefusedBeforeAdmission() async throws {
        let conn = connection(FakeWire.admitting())
        do { _ = try await conn.request("getSessions"); XCTFail() } catch let e as HostError { XCTAssertEqual(e, .notAdmitted) }
        XCTAssertThrowsError(try conn.send("input", ["x": 1]))
    }

    func testRequestReturnsTheFirstAckArgument() async throws {
        let wire = FakeWire.admitting()
        wire.ackReply = { event, _ in
            switch event {
            case "getShells": return [["platform": "darwin", "shells": []] as [String: Any]]
            case "deleteSession": return []                         // a handler that calls callback() with nothing
            default: return nil
            }
        }
        let conn = connection(wire)
        try await conn.open(timeout: 2)
        let shells = try await conn.request("getShells") as? [String: Any]
        XCTAssertEqual(shells?["platform"] as? String, "darwin")
        let empty = try await conn.request("deleteSession", "session-1")
        XCTAssertTrue(empty is NSNull, "an empty ack is NSNull, not an error")
    }

    func testAMissingAckIsATimeoutNotAHang() async throws {
        let wire = FakeWire.admitting()
        let conn = connection(wire)
        try await conn.open(timeout: 2)
        do { _ = try await conn.request("getSessions", nil, timeout: 5); XCTFail() } catch let e as HostError { XCTAssertEqual(e, .timeout) }
    }

    func testALostConnectionClosesTheStateAndStopsRequests() async throws {
        let wire = FakeWire.admitting()
        let conn = connection(wire)
        try await conn.open(timeout: 2)
        wire.drop("ping timeout")
        XCTAssertEqual(conn.state, .closed("ping timeout"))
        do { _ = try await conn.request("getSessions"); XCTFail() } catch let e as HostError { XCTAssertEqual(e, .notAdmitted) }
    }

    // MARK: events

    func testListenersReceiveEventsUntilCancelled() async throws {
        let wire = FakeWire.admitting()
        let conn = connection(wire)
        try await conn.open(timeout: 2)
        var seen: [String] = []
        let sub = conn.on("notificationState") { items in seen.append(String(describing: items.first ?? "-")) }
        wire.deliver("notificationState", ["a"])
        sub.cancel()
        wire.deliver("notificationState", ["b"])
        XCTAssertEqual(seen, ["a"])
    }

    func testWireErrorsAreSurfacedNotSwallowed() async throws {
        let wire = FakeWire.admitting()
        let conn = connection(wire)
        var errors: [[Any]] = []
        conn.onWireError = { errors.append($0) }
        wire.deliver("wire:error", ["boom"])
        XCTAssertEqual(errors.count, 1)
    }
}
