import CoreImage
import Darwin
import Foundation
import XCTest
@testable import MacCore

final class PortProbeTests: XCTestCase {
    func listener() -> (fd: Int32, port: Int) {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var addr = sockaddr_in(); addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1"); addr.sin_port = 0
        _ = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        listen(fd, 4)
        var bound = sockaddr_in(); var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &bound) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) } }
        return (fd, Int(UInt16(bigEndian: bound.sin_port)))
    }

    func testSeesAListenerAndNotAClosedPort() {
        let l = listener()
        XCTAssertTrue(PortProbe.isListening(port: l.port))
        close(l.fd)
        XCTAssertFalse(PortProbe.isListening(port: l.port))
    }

    func testProbingNeverTakesThePort() {
        let l = listener()
        defer { close(l.fd) }
        for _ in 0..<5 { XCTAssertTrue(PortProbe.isListening(port: l.port, timeoutMs: 100)) }
    }

    func testAListenerWhoseQueueIsFullStillCountsAsInUse() {
        // Nobody accepts: after the backlog (4) is used up, further connects hang. That is a busy server, not a free port.
        let l = listener()
        defer { close(l.fd) }
        var held: [Int32] = []
        defer { held.forEach { close($0) } }
        for _ in 0..<40 {
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL, 0) | O_NONBLOCK)
            var a = sockaddr_in(); a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); a.sin_family = sa_family_t(AF_INET)
            a.sin_addr.s_addr = inet_addr("127.0.0.1"); a.sin_port = in_port_t(UInt16(l.port)).bigEndian
            _ = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
            held.append(fd)
        }
        XCTAssertTrue(PortProbe.isListening(port: l.port, timeoutMs: 150))
    }
}

final class QRCodeTests: XCTestCase {
    func decode(_ image: CGImage) -> String? {
        let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])
        return (detector?.features(in: CIImage(cgImage: image)).first as? CIQRCodeFeature)?.messageString
    }

    func testTheCodeScansBackToTheSameText() throws {
        for text in ["https://9vibe.cc/c?k=ABCDEFGHJK&t=ab12", "ABCDEFGHJK", "中文 pairing 码"] {
            let image = try XCTUnwrap(QRCode.image(for: text, scale: 6), text)
            XCTAssertEqual(image.width, image.height)
            XCTAssertEqual(decode(image), text)
        }
    }

    func testEmptyTextOrScaleGivesNoImage() {
        XCTAssertNil(QRCode.image(for: ""))
        XCTAssertNil(QRCode.image(for: "x", scale: 0))
    }

    func testDifferentTextsGiveDifferentImages() throws {
        let a = try XCTUnwrap(QRCode.image(for: "AAAAAAAAAA")), b = try XCTUnwrap(QRCode.image(for: "BBBBBBBBBB"))
        XCTAssertNotEqual(a.dataProvider?.data as Data?, b.dataProvider?.data as Data?)
    }
}

/// HostProcess against a stand-in "CLI" script run by the real node: arguments, environment, log, stop, and a child that
/// ignores the polite request. Nothing here is the real host, and nothing listens on 2308.
final class HostProcessTests: XCTestCase {
    var dir = ""
    let nodePath = "/opt/homebrew/bin/node"
    var node: NodeInstall { NodeInstall(path: nodePath, version: NodeVersion(major: 24, minor: 0, patch: 0)) }

    override func setUpWithError() throws {
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: nodePath), "no node at \(nodePath)")
        dir = NSTemporaryDirectory() + "maccore-proc-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: "\(dir)/host/cli", withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(atPath: dir) }

    func script(_ body: String) throws { try body.write(toFile: "\(dir)/host/cli/index.js", atomically: true, encoding: .utf8) }
    func log() -> String { (try? String(contentsOfFile: "\(dir)/app.log", encoding: .utf8)) ?? "" }
    func wait(_ what: String, seconds: Double = 5, _ cond: () -> Bool) { let end = Date().addingTimeInterval(seconds); while !cond(), Date() < end { Thread.sleep(forTimeInterval: 0.05) }; XCTAssertTrue(cond(), what) }

    func testStartsTheCliWithStartAndTheGivenEnvironmentAndLogsItsOutput() throws {
        try script(#"console.log("ARGS=" + process.argv.slice(2).join(",")); console.log("TUNNEL=" + process.env.VIBE9_TUNNEL + " PORT=" + process.env.PORT); setInterval(()=>{}, 1000)"#)
        let p = HostProcess(logURL: URL(fileURLWithPath: "\(dir)/app.log"))
        try p.start(node: node, root: dir, environment: ["VIBE9_TUNNEL": "relay", "PATH": "/usr/bin"]) { _ in }
        wait("the script wrote to the log") { log().contains("TUNNEL=relay") }
        XCTAssertTrue(log().contains("ARGS=start"), log())
        XCTAssertTrue(log().contains("PORT=undefined"), "only the given environment is passed on")
        XCTAssertTrue(p.isRunning)
        XCTAssertTrue(p.stop())
        XCTAssertFalse(p.isRunning)
    }

    func testASecondStartWhileRunningIsRefused() throws {
        try script("setInterval(()=>{}, 1000)")
        let p = HostProcess(logURL: URL(fileURLWithPath: "\(dir)/app.log"))
        try p.start(node: node, root: dir, environment: [:]) { _ in }
        defer { p.stop() }
        XCTAssertThrowsError(try p.start(node: node, root: dir, environment: [:]) { _ in }) { XCTAssertEqual($0 as? HostProcess.StartError, .alreadyRunning) }
    }

    func testReportsTheExitStatus() throws {
        try script("process.exit(3)")
        let p = HostProcess(logURL: URL(fileURLWithPath: "\(dir)/app.log"))
        let box = Box()
        try p.start(node: node, root: dir, environment: [:]) { box.status = $0 }
        wait("exit reported") { box.status != nil }
        XCTAssertEqual(box.status, 3)
        XCTAssertFalse(p.isRunning)
    }

    func testAChildThatIgnoresTheRequestIsForcedAfterTheGrace() throws {
        try script(#"process.on("SIGTERM", () => {}); console.log("READY"); setInterval(()=>{}, 1000)"#)
        let p = HostProcess(logURL: URL(fileURLWithPath: "\(dir)/app.log"))
        try p.start(node: node, root: dir, environment: [:]) { _ in }
        wait("handler installed") { log().contains("READY") }
        let started = Date()
        XCTAssertTrue(p.stop(grace: 0.6))
        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
        XCTAssertFalse(p.isRunning)
    }

    func testStopWithNothingRunningIsHarmless() {
        let p = HostProcess(logURL: URL(fileURLWithPath: "\(dir)/app.log"))
        XCTAssertTrue(p.stop())
        XCTAssertNil(p.pid)
    }

    func testTheLogIsPrivate() throws {
        try script("setInterval(()=>{}, 1000)")
        let p = HostProcess(logURL: URL(fileURLWithPath: "\(dir)/app.log"))
        try p.start(node: node, root: dir, environment: [:]) { _ in }
        defer { p.stop() }
        let mode = (try FileManager.default.attributesOfItem(atPath: "\(dir)/app.log")[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(mode, 0o600)
    }

    final class Box: @unchecked Sendable { var status: Int32? }
}
