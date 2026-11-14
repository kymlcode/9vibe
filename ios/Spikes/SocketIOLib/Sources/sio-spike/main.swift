import Foundation
import SocketIO
import VibeProtocol

// Drives a sandboxed real host (see shared/tools/run-with-host.mjs) through the same scenarios as
// shared/tools/e2e-sandbox.mjs, but with socket.io-client-swift. Prints PASS/FAIL lines; exit 1 on any FAIL.

let env = ProcessInfo.processInfo.environment
func need(_ k: String) -> String {
    guard let v = env[k], !v.isEmpty else { FileHandle.standardError.write(Data("missing env \(k) (run through run-with-host.mjs)\n".utf8)); exit(2) }
    return v
}
let hostURL = URL(string: need("VIBE_HOST_URL"))!
let head = need("VIBE_HEAD"), tail = need("VIBE_TAIL"), hostX = need("VIBE_HOST_X25519"), workdir = need("VIBE_WORKDIR")
let useCompress = env["SPIKE_COMPRESS"] != "0"

var failures = 0
func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
    if !ok { failures += 1 }
    print("  \(ok ? "PASS" : "FAIL")  \(name)\(ok ? "" : "  -> " + detail())")
}

/// Pump the main run loop (socket.io-client-swift delivers callbacks on the main queue).
@discardableResult
func wait(_ seconds: Double, until cond: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
        if cond() { return true }
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    }
    return cond()
}

final class Client {
    let manager: SocketManager
    let socket: SocketIOClient
    var events: [(name: String, items: [Any])] = []
    var connected = false
    var disconnected = false

    init(compress: Bool) {
        var cfg: SocketIOClientConfiguration = [.log(false), .forceWebsockets(true), .reconnects(false), .version(.three)]
        if compress { cfg.insert(.compress) }
        manager = SocketManager(socketURL: hostURL, config: cfg)
        socket = manager.defaultSocket
        socket.on(clientEvent: .connect) { [unowned self] _, _ in connected = true }
        socket.on(clientEvent: .disconnect) { [unowned self] _, _ in disconnected = true }
        socket.onAny { [unowned self] e in events.append((e.event, e.items ?? [])) }
    }

    func connect(auth: [String: Any]) {
        socket.connect(withPayload: auth)
    }
    func has(_ name: String) -> Bool { events.contains { $0.name == name } }
    func first(_ name: String) -> [Any]? { events.first { $0.name == name }?.items }
    func ack(_ event: String, _ payload: [String: Any]? = nil, timeout: Double = 8) -> [Any]? {
        var result: [Any]?
        var done = false
        let cb: ([Any]) -> Void = { result = $0; done = true }
        if let payload { socket.emitWithAck(event, payload).timingOut(after: timeout, callback: cb) }
        else { socket.emitWithAck(event).timingOut(after: timeout, callback: cb) }
        wait(timeout + 1) { done }
        // A timeout delivers the string "NO ACK" as the only item.
        if let s = result?.first as? String, s == SocketAckStatus.noAck.rawValue { return nil }
        return result
    }
    func close() { socket.disconnect(); manager.disconnect() }
}

func auth(device: String, extra: [String: Any] = [:]) -> [String: Any] {
    var a: [String: Any] = ["deviceId": device, "peerId": "\(device):t1", "apiKey": head, "connectionMode": "local"]
    for (k, v) in extra { a[k] = v }
    return a
}
func sealedAuth() -> [String: Any] {
    let s = TailSeal.seal(tail: tail, hostPublicKey: hostX)!
    return ["keyTailSealed": ["epk": s.epk, "iv": s.iv, "ct": s.ct]]
}
func bytes(_ item: Any?) -> Data? {
    if let d = item as? Data { return d }
    if let s = item as? String { return Data(base64Encoded: s) }
    return nil
}

// The host's own (localhost-only) API: what its "allow this device?" prompt calls. Not part of the iOS app.
func hostAPI(_ method: String, _ path: String, _ body: [String: Any]? = nil) -> [String: Any]? {
    var req = URLRequest(url: hostURL.appendingPathComponent(path))
    req.httpMethod = method
    if let body {
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    }
    var result: [String: Any]?
    var done = false
    URLSession.shared.dataTask(with: req) { data, _, _ in
        if let data { result = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] }
        done = true
    }.resume()
    wait(5) { done }
    return result
}
/// Wait for `deviceId` to show up as pending on the host, then approve its socket. Returns false on timeout.
func approvePending(deviceId: String) -> Bool {
    let end = Date().addingTimeInterval(10)
    while Date() < end {
        let list = (hostAPI("GET", "api/device/pending")?["pending"] as? [[String: Any]]) ?? []
        if let entry = list.first(where: { ($0["deviceId"] as? String) == deviceId }), let sock = entry["socketId"] as? String {
            return (hostAPI("POST", "api/device/approve", ["socketId": sock])?["ok"] as? Bool) == true
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
    }
    return false
}

print("socket.io-client-swift 16.1.1 against \(hostURL.absoluteString)  (compress=\(useCompress))")

// 1. wrong tail
do {
    let c = Client(compress: useCompress)
    c.connect(auth: auth(device: "spike-bad", extra: ["keyTail": "zzzzzzzz"]))
    let rejected = wait(10) { c.has("device:tailRejected") }
    let reason = (c.first("device:tailRejected")?.first as? [String: Any])?["reason"] as? String
    check("wrong tail -> device:tailRejected {reason:'mismatch'}", rejected && reason == "mismatch", "reason=\(String(describing: reason)) events=\(c.events.map(\.name))")
    check("... and the host closes the connection", wait(5) { c.disconnected })
    check("... and never approved", !c.has("device:approved"))
    c.close()
}

// 2. admitted with a SWIFT-sealed tail (auth payload carried in the Socket.IO CONNECT packet)
let device = "spike-\(UUID().uuidString.prefix(8))"
let A = Client(compress: useCompress)
A.connect(auth: auth(device: device, extra: sealedAuth()))
check("socket.io CONNECT with auth payload succeeds", wait(10) { A.connected }, "events=\(A.events.map(\.name))")
A.socket.emit("device:clientReady")
// A real phone is not loopback, so the host asks its user. (Starscream's Origin is "ws://...", which the host's
// loopback shortcut does not accept either, so this is the path this client always takes.)
check("tail proven -> device:pendingApproval (host asks its user)", wait(10) { A.has("device:pendingApproval") }, "events=\(A.events.map(\.name))")
check("... not approved before the host says so", !A.has("device:approved") && !A.has("terminal:ready"))
check("host user approves via the local API (GET pending -> POST approve)", approvePending(deviceId: device))
let admitted = wait(10) { A.has("terminal:ready") && A.has("device:approved") && A.has("tunnel:updated") }
check("approved: terminal:ready, device:approved, tunnel:updated arrive", admitted, "events=\(A.events.map(\.name))")
let capsEvents = A.events.filter { $0.name == "srvCaps" }.compactMap { $0.items.first as? [String: Any] }
check("srvCaps twice: {env2:1} then {env2:1, fragCtl:1}", capsEvents.count >= 2 && capsEvents.first?["fragCtl"] == nil && (capsEvents.last?["fragCtl"] as? Int) == 1, "\(capsEvents)")
if let tun = A.first("tunnel:updated")?.first as? [String: Any] {
    check("tunnel:updated parses as a dictionary {status, tunnelUrl, localIp}", tun["status"] != nil && tun.keys.contains("tunnelUrl") && tun["localIp"] is String, "\(tun)")
}

// 3. terminal, with binary output
A.socket.emit("caps", ["binOut": true])
RunLoop.main.run(until: Date().addingTimeInterval(0.2))
let shells = A.ack("getShells") as? [[String: Any]]
check("ack with a dictionary payload (getShells)", (shells?.first?["platform"] as? String) != nil, "\(String(describing: shells))")
let none = A.ack("getSessions")
check("ack with an empty array payload (getSessions -> [])", (none?.first as? [Any])?.isEmpty == true, "\(String(describing: none))")
let created = (A.ack("createSession", ["name": "spike", "cwd": workdir])?.first as? [String: Any])
let sid = created?["sessionId"] as? String
check("createSession -> {success:true, sessionId}", (created?["success"] as? Bool) == true && sid != nil, "\(String(describing: created))")
if let sid {
    let joined = (A.ack("joinSession", ["sessionId": sid, "cols": 100, "rows": 30])?.first as? [String: Any])
    check("joinSession -> success with total/replaySize", (joined?["success"] as? Bool) == true && joined?["total"] is Int, "\(String(describing: joined))")
    A.socket.emit("input", ["sessionId": sid, "data": "echo SPIKE_$((6*7))\n"])
    func outputs() -> [[String: Any]] { A.events.filter { $0.name == "output" }.compactMap { $0.items.first as? [String: Any] }.filter { ($0["sessionId"] as? String) == sid } }
    func text() -> String { outputs().compactMap { bytes($0["data"]) }.map { String(decoding: $0, as: UTF8.self) }.joined() }
    let got = wait(10) { text().contains("SPIKE_42") }
    check("input executed in the PTY: output contains 'SPIKE_42'", got, String(text().suffix(160)))
    let live = outputs().filter { ($0["replay"] as? Bool) != true }
    check("binary attachment arrives as Foundation Data (enc 'bin')", !live.isEmpty && live.allSatisfy { ($0["enc"] as? String) == "bin" && $0["data"] is Data }, "enc=\(live.first?["enc"] ?? "?") type=\(type(of: live.first?["data"] as Any))")
    let seqs = live.compactMap { $0["seq"] as? Int }
    check("seq numbers are Ints and contiguous", !seqs.isEmpty && zip(seqs, seqs.dropFirst()).allSatisfy { $1 == $0 + 1 }, "\(seqs)")
    // a larger transfer, to exercise multi-frame binary payloads and compression
    A.socket.emit("input", ["sessionId": sid, "data": "head -c 60000 /dev/zero | tr '\\0' 'x'; echo; echo SPIKE_BIG_DONE\n"])
    let big = wait(15) { text().contains("SPIKE_BIG_DONE") }
    check("60 KB of terminal output arrives intact (ends with SPIKE_BIG_DONE)", big && text().filter({ $0 == "x" }).count >= 60000, "x count=\(text().filter { $0 == "x" }.count)")
    let allSeqs = outputs().filter { ($0["replay"] as? Bool) != true }.compactMap { $0["seq"] as? Int }
    check("seq stays contiguous across the large burst", zip(allSeqs, allSeqs.dropFirst()).allSatisfy { $1 == $0 + 1 }, "\(allSeqs.count) chunks")

    // 4. reconnect as the same device on a fresh manager, no binOut -> base64 replay
    A.close()
    RunLoop.main.run(until: Date().addingTimeInterval(0.5))
    let B = Client(compress: useCompress)
    B.connect(auth: auth(device: device, extra: sealedAuth()))
    // This library DROPS emits made before the connection is up and reports them as an `error` event, so wait first.
    check("reconnect: socket.io CONNECT succeeds", wait(10) { B.connected }, "events=\(B.events.map(\.name))")
    B.socket.emit("device:clientReady")
    check("reconnect with the same deviceId is admitted", wait(10) { B.has("terminal:ready") && B.has("device:approved") }, "events=\(B.events.map(\.name))")
    let list = B.ack("getSessions")?.first as? [[String: Any]]
    check("session survived the reconnect", list?.contains { ($0["id"] as? String) == sid } == true, "\(String(describing: list))")
    let j2 = B.ack("joinSession", ["sessionId": sid, "cols": 100, "rows": 30])?.first as? [String: Any]
    check("rejoin -> replaySize > 0", ((j2?["replaySize"] as? Int) ?? 0) > 0, "\(String(describing: j2))")
    let replay = wait(5) { B.events.contains { $0.name == "output" && (($0.items.first as? [String: Any])?["replay"] as? Bool) == true } }
    let rItem = B.events.first { $0.name == "output" && (($0.items.first as? [String: Any])?["replay"] as? Bool) == true }?.items.first as? [String: Any]
    check("without caps the replay is enc 'b64' (String)", replay && (rItem?["enc"] as? String) == "b64" && rItem?["data"] is String, "enc=\(String(describing: rItem?["enc"]))")
    let replayText = B.events.filter { $0.name == "output" && (($0.items.first as? [String: Any])?["replay"] as? Bool) == true }
        .compactMap { bytes(($0.items.first as? [String: Any])?["data"]) }.map { String(decoding: $0, as: UTF8.self) }.joined()
    check("replay contains 'SPIKE_42' (base64 decodes to what was typed)", replayText.contains("SPIKE_42"))
    _ = B.ack("deleteSession", nil)  // shape differs (bare string); cleanup is done via sandbox teardown anyway
    B.close()
} else {
    A.close()
}

print("\n\(failures == 0 ? "all checks passed" : "\(failures) check(s) FAILED")")
exit(failures == 0 ? 0 : 1)
