import VibeTransportTesting
import XCTest
@testable import VibeTransport

/// When the direct connection is made, dropped and tried again. The links are scripted; the real one is tested in `VibeDirect`.
@MainActor
final class DirectRouteTests: XCTestCase {
    final class FakeLink: DirectLink {
        var path: DirectPath? = .sameNetwork
        var isUsable: Bool { !closed }
        var onClosed: (() -> Void)?
        var closed = false
        private var waiting: CheckedContinuation<HostEndpoint, Error>?
        func open() async throws -> HostEndpoint {
            try await withCheckedThrowingContinuation { waiting = $0 }
        }
        func succeed() { waiting?.resume(returning: HostEndpoint(url: URL(string: "http://127.0.0.1:1")!)); waiting = nil }
        func fail(_ error: Error = HostError.timeout) { waiting?.resume(throwing: error); waiting = nil }
        func close() {
            closed = true
            fail()
        }
    }

    var relay: HostConnection?
    var relayWires: [FakeWire] = []
    var links: [FakeLink] = []
    var wires: [FakeWire] = []
    var now: TimeInterval = 1000
    var changes = 0
    let sleeper = Sleeper()

    /// Sleeps that end when the test says so.
    final class Sleeper: @unchecked Sendable {
        private let lock = NSLock()
        private var waits: [(TimeInterval, CheckedContinuation<Void, Never>)] = []
        var asked: [TimeInterval] = []
        func sleep(_ t: TimeInterval) async {
            await withCheckedContinuation { c in lock.withLock { waits.append((t, c)); asked.append(t) } }
        }
        func wakeAll() { for (_, c) in lock.withLock({ defer { waits = [] }; return waits }) { c.resume() } }
        var last: TimeInterval? { lock.withLock { asked.last } }
        var count: Int { lock.withLock { asked.count } }
    }

    func identity() -> DeviceIdentity { DeviceIdentity(deviceId: "d") }
    let credentials = Credentials(apiKeyHead: "sk-abcdefgh-abcdefgh", tail: "x")
    let endpoint = HostEndpoint(url: URL(string: "http://127.0.0.1:1")!)

    func connectRelay(direct: Bool = true) async throws {
        let wire = FakeWire()
        wire.onEmit = { [unowned wire] event, _ in
            guard event == "device:clientReady" else { return }
            wire.deliver("serverInfo", [["version": "1", "caps": direct ? ["direct": 1] : [:]]])
            wire.deliver("terminal:ready")
            wire.deliver("device:approved")
        }
        relayWires.append(wire)
        let conn = HostConnection(endpoint: endpoint, identity: identity(), credentials: credentials, wire: wire)
        try await conn.open(timeout: 2)
        relay = conn
    }

    func makeRoute() -> DirectRoute {
        let route = DirectRoute(
            relay: { [unowned self] in relay },
            makeLink: { [unowned self] _ in links.append(FakeLink()); return links.last! },
            makeConnection: { [unowned self] endpoint in
                wires.append(.admitting())
                return HostConnection(endpoint: endpoint, identity: identity(), credentials: credentials, wire: wires.last!)
            },
            clock: { [unowned self] in now },
            sleep: { [sleeper] in await sleeper.sleep($0) })
        route.onChange = { [unowned self] in changes += 1 }
        return route
    }

    @nonobjc func until(_ what: String, _ condition: () -> Bool, line: UInt = #line) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 2_000_000)
        }
        XCTFail("not in time: \(what)", line: line)
    }
    func settle() async throws { try await Task.sleep(nanoseconds: 30_000_000) }

    func connected() async throws -> DirectRoute {
        try await connectRelay()
        let route = makeRoute()
        route.isWanted = true
        try await until("a link") { links.count == 1 }
        links[0].succeed()
        try await until("connected") { route.connection != nil }
        return route
    }

    func testNothingHappensUntilItIsWanted() async throws {
        try await connectRelay()
        let route = makeRoute()
        route.relayReady()
        route.networkChanged()
        try await settle()
        XCTAssertTrue(links.isEmpty)
        XCTAssertNil(route.connection)
    }

    func testConnectsAndLetsGo() async throws {
        let route = try await connected()
        XCTAssertEqual(route.connection?.state, .admitted)
        XCTAssertEqual(route.path, .sameNetwork)
        XCTAssertEqual(changes, 1)
        route.isWanted = false
        XCTAssertNil(route.connection)
        XCTAssertNil(route.path)
        XCTAssertTrue(links[0].closed)
        XCTAssertFalse(wires[0].isConnected)
        try await settle()
        XCTAssertEqual(links.count, 1, "nobody wants another one")
    }

    func testAHostThatDoesNotKnowItIsNotAsked() async throws {
        try await connectRelay(direct: false)
        let route = makeRoute()
        route.isWanted = true
        route.relayReady()
        try await settle()
        XCTAssertTrue(links.isEmpty)
        relayWires[0].deliver("serverInfo", [["caps": ["direct": 1]]])       // it was updated and says so
        route.relayReady()
        try await until("asked now") { links.count == 1 }
    }

    func testWantedBeforeTheRelayIsThere() async throws {
        let route = makeRoute()
        route.isWanted = true
        try await settle()
        XCTAssertTrue(links.isEmpty)
        try await connectRelay()
        route.relayReady()
        try await until("starts") { links.count == 1 }
    }

    func testFailuresWaitLongerAndLonger() async throws {
        try await connectRelay()
        let route = makeRoute()
        route.isWanted = true
        for (index, pause) in [5.0, 15, 60, 900, 900].enumerated() {
            try await until("attempt \(index)") { links.count == index + 1 }
            links[index].fail()
            try await until("pause \(index)") { sleeper.count == index + 1 }
            XCTAssertEqual(sleeper.last, pause)
            route.relayReady()                                                // the same relay: no reason to hurry
            try await settle()
            XCTAssertEqual(links.count, index + 1)
            sleeper.wakeAll()
        }
        XCTAssertNil(route.connection)
        XCTAssertEqual(changes, 0)
    }

    func testWhenEveryWayWasTriedItIsTriedOnceMoreAndThenRarely() async throws {
        try await connectRelay()
        let route = makeRoute()
        route.isWanted = true
        for (index, pause) in [60.0, 900, 900].enumerated() {
            try await until("attempt \(index)") { links.count == index + 1 }
            links[index].fail(DirectLinkUnlikely())
            try await until("pause \(index)") { sleeper.count == index + 1 }
            XCTAssertEqual(sleeper.last, pause)
            sleeper.wakeAll()
        }
    }

    func testANewRelayConnectionEndsThePause() async throws {
        try await connectRelay()
        let route = makeRoute()
        route.isWanted = true
        try await until("attempt") { links.count == 1 }
        links[0].fail()
        try await until("pause") { sleeper.count == 1 }
        try await connectRelay()
        route.relayReady()
        try await until("at once") { links.count == 2 }
        sleeper.wakeAll()                                                     // the old pause ends: it must not start a third
        try await settle()
        XCTAssertEqual(links.count, 2)
    }

    func testABrokenLinkGoesBackToTheRelayAndTriesAgain() async throws {
        let route = try await connected()
        now += 40
        links[0].onClosed?()
        XCTAssertNil(route.connection)
        XCTAssertEqual(changes, 2)
        try await until("pause") { sleeper.count == 1 }
        XCTAssertEqual(sleeper.last, 5)
        sleeper.wakeAll()
        try await until("again") { links.count == 2 }
        links[1].succeed()
        try await until("connected") { route.connection != nil }
        wires[1].drop()                                                       // the connection itself ends at once this time
        XCTAssertNil(route.connection)
        try await until("pause") { sleeper.count == 2 }
        XCTAssertEqual(sleeper.last, 15, "it did not last, so it counts as a failure")
        XCTAssertTrue(links[1].closed)
    }

    func testTheRelayMayDropWhileTheDirectConnectionGoesOn() async throws {
        let route = try await connected()
        relayWires[0].drop()
        relay = nil
        try await settle()
        XCTAssertEqual(route.connection?.state, .admitted)
        try await connectRelay()
        route.relayReady()
        try await settle()
        XCTAssertEqual(links.count, 1)
        XCTAssertEqual(changes, 1)
    }

    func testAChangeOfNetworkMakesANewLinkBesideTheOldOne() async throws {
        let route = try await connected()
        let first = route.connection
        route.networkChanged()
        route.networkChanged()
        try await until("settles") { sleeper.count == 2 }
        sleeper.wakeAll()
        try await until("one new link") { links.count == 2 }
        XCTAssertTrue(route.connection === first, "the old one is used until the new one is there")
        XCTAssertFalse(links[0].closed)
        var seen: HostConnection.State?
        route.onChange = { seen = first?.state }
        links[1].succeed()
        try await until("moved") { route.connection !== first }
        XCTAssertEqual(seen, .admitted, "the old one could still be told goodbye")
        XCTAssertTrue(links[0].closed)
        XCTAssertNotEqual(first?.state, .admitted)
    }

    func testTheOldLinkBreaksWhileTheNewOneIsMade() async throws {
        let route = try await connected()
        route.networkChanged()
        try await until("settles") { sleeper.count == 1 }
        sleeper.wakeAll()
        try await until("new link") { links.count == 2 }
        links[0].onClosed?()
        XCTAssertNil(route.connection)
        links[1].succeed()
        try await until("moved") { route.connection != nil }
        XCTAssertEqual(links.count, 2)
    }

    func testAConnectionThatEndsInTheMomentItIsAdmittedIsNotTaken() async throws {
        try await connectRelay()
        var first = true
        let route = DirectRoute(
            relay: { [unowned self] in relay },
            makeLink: { [unowned self] _ in links.append(FakeLink()); return links.last! },
            makeConnection: { [unowned self] endpoint in
                let wire = FakeWire()
                let dies = first
                first = false
                wire.onEmit = { [unowned wire] event, _ in
                    guard event == "device:clientReady" else { return }
                    wire.deliver("terminal:ready")
                    wire.deliver("device:approved")
                    if dies { wire.drop() }
                }
                wires.append(wire)
                return HostConnection(endpoint: endpoint, identity: identity(), credentials: credentials, wire: wire)
            }, sleep: { [sleeper] in await sleeper.sleep($0) })
        route.isWanted = true
        try await until("a link") { links.count == 1 }
        links[0].succeed()
        try await until("counts as a failure") { sleeper.count == 1 }
        XCTAssertNil(route.connection)
        sleeper.wakeAll()
        try await until("again") { links.count == 2 }
        links[1].succeed()
        try await until("connected") { route.connection != nil }
    }

    /// Returns with a second link that is ready while the owner still works over the first.
    func replacedWhileInUse() async throws -> (DirectRoute, HostConnection) {
        let route = try await connected()
        let first = try XCTUnwrap(route.connection)
        inUse = first
        route.isInUse = { [unowned self] in inUse === $0 }
        route.networkChanged()
        try await until("settles") { sleeper.count == 1 }
        sleeper.wakeAll()
        try await until("new link") { links.count == 2 }
        links[1].succeed()
        try await until("there") { route.connection !== first }
        XCTAssertEqual(first.state, .admitted, "the owner is in the middle of something")
        XCTAssertFalse(links[0].closed)
        return (route, first)
    }
    var inUse: HostConnection?

    func testAReplacedConnectionIsClosedWhenItsOwnerHasMoved() async throws {
        let (route, first) = try await replacedWhileInUse()
        let before = changes
        inUse = route.connection
        try await until("waits") { sleeper.count == 2 }
        sleeper.wakeAll()
        try await until("closed") { links[0].closed }
        XCTAssertNotEqual(first.state, .admitted)
        XCTAssertEqual(changes, before)
    }

    func testAReplacedConnectionThatBreaksTellsItsOwner() async throws {
        let (route, first) = try await replacedWhileInUse()
        let before = changes
        links[0].onClosed?()
        XCTAssertNotEqual(first.state, .admitted)
        try await until("waits") { sleeper.count == 2 }
        sleeper.wakeAll()
        try await until("told") { changes == before + 1 }
        XCTAssertEqual(route.connection?.state, .admitted)
    }

    func testLettingGoClosesAReplacedConnectionToo() async throws {
        let (route, first) = try await replacedWhileInUse()
        route.isWanted = false
        XCTAssertNotEqual(first.state, .admitted)
        XCTAssertTrue(links[0].closed && links[1].closed)
    }

    func testLettingGoDuringAnAttempt() async throws {
        try await connectRelay()
        let route = makeRoute()
        route.isWanted = true
        try await until("attempt") { links.count == 1 }
        route.isWanted = false
        try await settle()
        XCTAssertTrue(links[0].closed)
        XCTAssertNil(route.connection)
        XCTAssertEqual(changes, 0)
        XCTAssertEqual(sleeper.count, 0)
        route.isWanted = true
        try await until("a fresh one") { links.count == 2 }
        links[1].succeed()
        try await until("connected") { route.connection != nil }
    }

    func testWhichAddressesAreTheSameNetwork() {
        for (local, remote) in [("192.168.1.9", "192.168.1.102"), ("10.0.0.1", "10.9.9.9"), ("172.16.0.1", "172.31.2.2"), ("fe80::1%en0", "fe80::2"),
                                ("2001:db8:1:2::5", "2001:db8:1:2:aaaa::6"), ("fd00::1", "fd00::2")] {
            XCTAssertEqual(DirectPath.between(local: local, remote: remote), .sameNetwork, remote)
        }
        for (local, remote) in [("10.0.0.1", "203.0.113.5"), ("192.168.1.9", "172.32.0.1"), ("2001:db8:1:2::5", "2001:db8:1:3::5"), ("", "")] {
            XCTAssertEqual(DirectPath.between(local: local, remote: remote), .internet, remote)
        }
    }
}
