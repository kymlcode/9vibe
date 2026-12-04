import Darwin
import Foundation
import ImageIO
import VibeProtocol
import XCTest
@testable import VibeTransport

/// Drives VibeTransport against a REAL host in a sandbox:
///   node shared/tools/run-with-host.mjs -- swift test --filter LiveHostTests          (macOS)
///   TEST_RUNNER_VIBE_HOST_URL=... xcodebuild test ...                                  (iOS simulator, see docs)
/// Without the VIBE_* variables every test here is skipped, so a plain `swift test` stays offline.
@MainActor
final class LiveHostTests: XCTestCase {
    struct Host {
        let url: URL, head: String, tail: String, x25519: String, workdir: String
        /// Set by `run-with-host.mjs --backend`: the in-memory backend stand-in the host is registered with.
        var backend: URL?
        var ed25519 = ""
        var endpoint: HostEndpoint { HostEndpoint(url: url) }
    }

    private func host() throws -> Host {
        let e = ProcessInfo.processInfo.environment
        guard let u = e["VIBE_HOST_URL"], let url = URL(string: u), let head = e["VIBE_HEAD"], let tail = e["VIBE_TAIL"],
              let x = e["VIBE_HOST_X25519"], let wd = e["VIBE_WORKDIR"] else {
            throw XCTSkip("needs a sandboxed host: run through shared/tools/run-with-host.mjs")
        }
        var h = Host(url: url, head: head, tail: tail, x25519: x, workdir: wd)
        h.backend = e["VIBE_BACKEND_URL"].flatMap { URL(string: $0) }
        h.ed25519 = e["VIBE_HOST_ED25519"] ?? ""
        return h
    }

    private func newDevice() -> DeviceIdentity { DeviceIdentity(deviceId: "xctest-\(UUID().uuidString.prefix(8))") }

    /// What the host's own UI does when its user taps "allow": ask which devices are pending, approve ours.
    private func approve(_ deviceId: String, on h: Host) async -> Bool {
        let end = Date().addingTimeInterval(15)
        while Date() < end {
            if let list = await api(h, "GET", "api/device/pending")?["pending"] as? [[String: Any]],
               let entry = list.first(where: { $0["deviceId"] as? String == deviceId }), let sock = entry["socketId"] as? String {
                return await api(h, "POST", "api/device/approve", ["socketId": sock])?["ok"] as? Bool == true
            }
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
        return false
    }

    private func api(_ h: Host, _ method: String, _ path: String, _ body: [String: Any]? = nil) async -> [String: Any]? {
        var req = URLRequest(url: h.url.appendingPathComponent(path))
        req.httpMethod = method
        if let body {
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        guard let (data, _) = try? await URLSession.shared.data(for: req) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private func credentials(_ h: Host, tail: String? = nil, pin: Bool = true, sealInfo: String = TailSeal.defaultInfo) -> Credentials {
        Credentials(apiKeyHead: h.head, tail: tail ?? h.tail, pinnedHostX25519: pin ? h.x25519 : nil, sealInfo: sealInfo)
    }

    /// Collect bytes until `needle` shows up (or time runs out).
    private func waitForText(_ needle: String, in box: Box, seconds: Double = 12) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if box.text.contains(needle) { return true }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return box.text.contains(needle)
    }
    final class Box { var data = Data(); var resets = 0; var text: String { String(decoding: data, as: UTF8.self) } }

    // MARK: admission

    func testWrongTailIsRejectedWithMismatch() async throws {
        let h = try host()
        let conn = HostConnection(endpoint: h.endpoint, identity: newDevice(), credentials: credentials(h, tail: "zzzzzzzz"))
        do {
            try await conn.open(timeout: 20)
            XCTFail("a wrong tail must not be admitted")
        } catch let e as HostError {
            XCTAssertEqual(e, .rejected(.mismatch))
        }
        XCTAssertEqual(conn.state, .rejected(.mismatch))
    }

    func testSealWithWrongInfoStringIsRefusedAsUnreadable() async throws {
        let h = try host()
        let conn = HostConnection(endpoint: h.endpoint, identity: newDevice(), credentials: credentials(h, sealInfo: "9remote-tail-seal-v1"))
        do { try await conn.open(timeout: 20); XCTFail("must be refused") } catch let e as HostError { XCTAssertEqual(e, .rejected(.sealUnreadable)) }
    }

    func testUnsealedTailIsAcceptedToo() async throws {
        let h = try host()
        let id = newDevice()
        let conn = HostConnection(endpoint: h.endpoint, identity: id, credentials: credentials(h, pin: false))
        // A plain Task, cancelled on the way out: `async let` would let a cancellation hide open()'s real error.
        let approver = Task { await approve(id.deviceId, on: h) }
        defer { approver.cancel() }
        do { try await conn.open(timeout: 30) } catch { return XCTFail("open() threw \(error); state \(conn.state)") }
        let ok = await approver.value
        XCTAssertTrue(ok)
        XCTAssertEqual(conn.state, .admitted)
        conn.close()
    }

    func testRequestsBeforeAdmissionAreRefused() async throws {
        let h = try host()
        let conn = HostConnection(endpoint: h.endpoint, identity: newDevice(), credentials: credentials(h))
        do { _ = try await conn.request("getSessions"); XCTFail() } catch let e as HostError { XCTAssertEqual(e, .notAdmitted) }
        XCTAssertThrowsError(try conn.send("input", ["x": 1]))
    }

    func testOpeningTimesOutWhenTheHostUserNeverAnswers() async throws {
        let h = try host()
        let conn = HostConnection(endpoint: h.endpoint, identity: newDevice(), credentials: credentials(h))
        var seen: [HostConnection.State] = []
        conn.onStateChange = { seen.append($0) }
        do { try await conn.open(timeout: 3); XCTFail("nobody approved") } catch let e as HostError { XCTAssertEqual(e, .timeout) }
        XCTAssertTrue(seen.contains(.awaitingHostApproval), "states: \(seen)")
        conn.close()
    }

    // MARK: files

    /// The contract RemoteFiles relies on, against the real handlers (they were read, never run, before this test).
    func testFileBrowsingAgainstTheRealHost() async throws {
        let h = try host()
        let id = newDevice()
        let conn = HostConnection(endpoint: h.endpoint, identity: id, credentials: credentials(h))
        let approver = Task { await approve(id.deviceId, on: h) }
        defer { approver.cancel() }
        do { try await conn.open(timeout: 30) } catch { return XCTFail("open() threw \(error)") }
        defer { conn.close() }
        let rf = RemoteFiles(connection: { conn })

        // Fixtures live in the sandbox: its HOME is the parent of the work dir, so ~/.ssh there is the host's real "sensitive" folder.
        let fm = FileManager.default
        let home = URL(fileURLWithPath: h.workdir).deletingLastPathComponent()
        let dir = URL(fileURLWithPath: h.workdir).appendingPathComponent("files-fixture-\(UUID().uuidString.prefix(6))")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        func put(_ name: String, _ bytes: Data) throws { try bytes.write(to: dir.appendingPathComponent(name)) }
        try put("empty.txt", Data())
        try put("small.txt", Data("héllo\n世界 ✓\n".utf8))
        try put("exactly64k.txt", Data(repeating: 0x61, count: 65_536))
        try put("over64k.txt", Data(repeating: 0x61, count: 65_537))
        try put("over1m.txt", Data(repeating: 0x61, count: 1_048_577))
        try put("archive.zip", Data([0x50, 0x4B, 3, 4, 0, 0]))
        try put("picture.png", Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 0x0D] + Array(repeating: 0, count: 32)))
        try put(".hidden", Data("h".utf8))
        try put(".env", Data("KEY=1".utf8))
        try fm.createDirectory(at: dir.appendingPathComponent("a-folder"), withIntermediateDirectories: false)
        try fm.createSymbolicLink(at: dir.appendingPathComponent("z-link-to-folder"), withDestinationURL: dir.appendingPathComponent("a-folder"))
        // A named pipe: the host lists it as type "file" with size null. It must never be read (a read of a pipe never ends).
        XCTAssertEqual(mkfifo(dir.appendingPathComponent("a-pipe").path, 0o644), 0, "mkfifo")
        let many = dir.appendingPathComponent("many")
        try fm.createDirectory(at: many, withIntermediateDirectories: false)
        for i in 0..<301 { try Data().write(to: many.appendingPathComponent(String(format: "f%03d.txt", i))) }
        let ssh = home.appendingPathComponent(".ssh")
        try fm.createDirectory(at: ssh, withIntermediateDirectories: true)
        try Data("not a real key".utf8).write(to: ssh.appendingPathComponent("id_fixture"))

        // Home: no path at all.
        let top = try await rf.list()
        XCTAssertEqual(URL(fileURLWithPath: top.path).standardizedFileURL.path, home.standardizedFileURL.path, "no path = the host's home")
        XCTAssertTrue(top.entries.contains { $0.name == "work" && $0.kind == .folder })
        XCTAssertFalse(top.entries.contains { $0.name == ".ssh" }, "dot-folders are hidden by default")

        // A folder: kinds, sizes, hidden handling, parent.
        let l = try await rf.list(dir.path)
        let byName = Dictionary(uniqueKeysWithValues: l.entries.map { ($0.name, $0) })
        XCTAssertEqual(l.parent, h.workdir)
        XCTAssertEqual(byName["small.txt"]?.kind, .file)
        XCTAssertEqual(byName["small.txt"]?.size, "héllo\n世界 ✓\n".utf8.count, "size is bytes, not characters")
        XCTAssertEqual(byName["empty.txt"]?.size, 0)
        XCTAssertEqual(byName["archive.zip"]?.kind, .binary)
        XCTAssertEqual(byName["picture.png"]?.kind, .file, "the host calls a .png a plain file")
        XCTAssertEqual(byName["a-folder"]?.kind, .folder)
        XCTAssertNil(byName["a-folder"]?.size)
        XCTAssertEqual(byName["z-link-to-folder"]?.kind, .folder, "a link to a folder is a folder by type, wherever it sorts")
        XCTAssertNil(byName[".hidden"], "hidden by default")
        XCTAssertNotNil(byName[".env"], ".env is the host's one exception")
        XCTAssertEqual(byName["a-pipe"]?.kind, .file, "the host calls a pipe a plain file")
        XCTAssertNil(byName["a-pipe"]?.size, "with no size: that is how a client tells a pipe from a file")
        XCTAssertEqual(byName["a-pipe"]?.canPreview, false)
        XCTAssertNotNil(byName["small.txt"]?.modified)
        XCTAssertLessThan(abs(byName["small.txt"]!.modified!.timeIntervalSinceNow), 300, "modified is epoch milliseconds")
        let folderCount = l.entries.prefix { $0.kind == .folder }.count
        XCTAssertGreaterThanOrEqual(folderCount, 1, "folders first")
        let withHidden = try await rf.list(dir.path, showHidden: true)
        XCTAssertTrue(withHidden.entries.contains { $0.name == ".hidden" })

        // Truncation at 300, with the flag.
        let big = try await rf.list(many.path)
        XCTAssertEqual(big.entries.count, 300)
        XCTAssertTrue(big.truncated)
        XCTAssertFalse(l.truncated)

        // Reading.
        let small = try await rf.readText(dir.appendingPathComponent("small.txt").path)
        XCTAssertEqual(small.content, "héllo\n世界 ✓\n")
        let empty = try await rf.readText(dir.appendingPathComponent("empty.txt").path)
        XCTAssertEqual(empty.content, "")
        let edge = try await rf.readText(dir.appendingPathComponent("exactly64k.txt").path)
        XCTAssertEqual(edge.content.utf8.count, 65_536, "64 KiB exactly still comes back in one reply")
        await assertFails(.tooLarge(bytes: 65_537)) { _ = try await rf.readText(dir.appendingPathComponent("over64k.txt").path) }
        await assertFails(.tooLarge(bytes: nil)) { _ = try await rf.readText(dir.appendingPathComponent("over1m.txt").path) }
        await assertFails(.binary) { _ = try await rf.readText(dir.appendingPathComponent("archive.zip").path) }
        await assertFails(.binary) { _ = try await rf.readText(dir.appendingPathComponent("picture.png").path) }
        XCTAssertTrue(byName["over64k.txt"]?.canPreview == false && byName["exactly64k.txt"]?.canPreview == true, "the entry says so before any request")

        // A pipe asked for anyway (a client that ignored `canPreview`): the host answers at once instead of blocking.
        let t0 = Date()
        await assertFails(.notAFile) { _ = try await rf.readText(dir.appendingPathComponent("a-pipe").path) }
        XCTAssertLessThan(Date().timeIntervalSince(t0), 3, "refused, not read")
        let stillAlive = try await rf.list(dir.path)
        XCTAssertFalse(stillAlive.entries.isEmpty, "the host is still answering after being asked to read a pipe")

        // Refusals.
        await assertFails(.accessDenied) { _ = try await rf.list(ssh.path) }
        await assertFails(.accessDenied) { _ = try await rf.readText(ssh.appendingPathComponent("id_fixture").path) }
        await assertFails(.accessDenied) { _ = try await rf.list("~/.ssh") }
        await assertFails(.notFound) { _ = try await rf.list(dir.appendingPathComponent("nope").path) }
        await assertFails(.notFound) { _ = try await rf.readText(dir.appendingPathComponent("nope.txt").path) }
        do { _ = try await rf.list(dir.appendingPathComponent("small.txt").path); XCTFail("a file is not a folder") }
        catch { if case .host = error as? RemoteFiles.FileError {} else { XCTFail("expected the host's own message, got \(error)") } }
        await assertFails(.notAFile) { _ = try await rf.readText(dir.path) }       // a folder is not a regular file either
    }

    /// Pseudo-random bytes that are the same on every run, so a wrong byte at a wrong place cannot hide in a run of one value.
    private static func pattern(_ count: Int, seed: UInt32 = 1) -> Data {
        var x = seed
        var out = [UInt8](repeating: 0, count: count)
        for i in 0..<count { x = x &* 1_664_525 &+ 1_013_904_223; out[i] = UInt8(truncatingIfNeeded: x >> 24) }
        return Data(out)
    }

#if os(macOS)
    /// A task gets a folder and a branch of its own; the session in it belongs to the project; deleting says what is lost first.
    func testAWorkingFolderForATaskAgainstTheRealHost() async throws {
        let h = try host()
        let id = newDevice()
        let conn = HostConnection(endpoint: h.endpoint, identity: id, credentials: credentials(h))
        let approver = Task { await approve(id.deviceId, on: h) }
        defer { approver.cancel(); conn.close() }
        try await conn.open(timeout: 30)

        let repo = h.workdir + "/shop"
        func git(_ args: String..., at dir: String? = nil) throws -> String {
            let p = Process(), out = Pipe()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            p.arguments = ["-C", dir ?? repo, "-c", "user.name=t", "-c", "user.email=t@example.invalid", "-c", "commit.gpgsign=false"] + args
            p.standardOutput = out
            p.standardError = Pipe()
            try p.run()
            let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            p.waitUntilExit()
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        try FileManager.default.createDirectory(atPath: repo + "/web", withIntermediateDirectories: true)
        _ = try git("init", "-q", "-b", "main")
        try Data("one".utf8).write(to: URL(fileURLWithPath: repo + "/web/a.txt"))
        _ = try git("add", "-A")
        _ = try git("commit", "-q", "-m", "first")
        XCTAssertFalse(try git("rev-parse", "HEAD").isEmpty)

        let remote = RemoteGit(connection: { conn })
        let plain = try await remote.taskFolderOffer(for: h.workdir)
        XCTAssertNil(plain, "a folder in no repository has nothing to offer")
        let offer = try await remote.taskFolderOffer(for: repo + "/web")
        XCTAssertEqual(offer?.current, "main")
        let workspace = try await TerminalSession.createWorkspace(on: conn, name: "Shop", path: repo)

        var folder: RemoteGit.NewTaskFolder?
        let session = try await remote.withTaskFolder(of: repo + "/web", name: "Fix the menu", base: nil) { made in
            folder = made
            return try await TerminalSession.create(on: conn, name: "Fix the menu", cwd: made.cwd, workspaceId: workspace.id)
        }
        let made = try XCTUnwrap(folder)
        XCTAssertEqual(made.branch, "tao/fix-the-menu")
        XCTAssertTrue(made.cwd.hasSuffix("/shop/fix-the-menu/web"), made.cwd)

        let row = try await TerminalSession.list(on: conn).first { $0.id == session.id }
        XCTAssertEqual(row?.workspaceId, workspace.id, "the session stays with its project")
        XCTAssertEqual(row?.ownBranch, "fix-the-menu")
        XCTAssertEqual(row?.taskFolder?.path, made.path)
        XCTAssertEqual(row?.taskFolder?.main.hasSuffix(repo), true, "git gives the real path, /private/tmp for /tmp")
        XCTAssertEqual(try git("status", "--porcelain"), "", "the project itself is untouched")

        try Data("two".utf8).write(to: URL(fileURLWithPath: made.path + "/web/b.txt"))
        let losses = try await remote.losses(removing: made.path, of: repo)
        XCTAssertEqual(losses.changedFiles, 1)
        XCTAssertEqual(losses.sessions.map(\.id), [session.id])
        do {
            try await remote.removeWorktree(made.path, of: repo, branch: made.branch, agreedTo: nil)
            XCTFail("a folder with changes must not go unasked")
        } catch {}
        let stillThere = try await TerminalSession.list(on: conn).contains { $0.id == session.id }
        XCTAssertTrue(stillThere, "a refused removal leaves the session running")

        _ = try git("add", "-A", at: made.path)
        _ = try git("commit", "-q", "-m", "menu", at: made.path)
        let committed = try await remote.losses(removing: made.path, of: repo)
        XCTAssertEqual(committed.changedFiles, 0)
        XCTAssertEqual(committed.ownCommits, 1)
        let kept = try await remote.removeWorktree(made.path, of: repo, branch: made.branch, agreedTo: nil)
        XCTAssertTrue(kept, "a branch with commits of its own stays")
        XCTAssertFalse(FileManager.default.fileExists(atPath: made.path))
        XCTAssertFalse(try git("rev-parse", "--verify", "tao/fix-the-menu").isEmpty)
        let again = try await remote.withTaskFolder(of: repo + "/web", name: "Second", base: nil) { made in
            try await TerminalSession.create(on: conn, name: "Second", cwd: made.cwd)
        }
        let second = try await TerminalSession.list(on: conn).first { $0.id == again.id }
        XCTAssertEqual(second?.workspaceId, workspace.id, "also when the app did not say which workspace")
        let gone = try await TerminalSession.list(on: conn).contains { $0.id == session.id }
        XCTAssertFalse(gone, "the session in the folder ended with it")
    }
#endif

    /// `download:start` and the `file-bin` frames, against the real handlers: the bytes that arrive are compared with the
    /// bytes written to disk. Fixtures live inside the sandbox work dir.
    func testDownloadingFilesAgainstTheRealHost() async throws {
        let h = try host()
        let id = newDevice()
        let conn = HostConnection(endpoint: h.endpoint, identity: id, credentials: credentials(h))
        let approver = Task { await approve(id.deviceId, on: h) }
        defer { approver.cancel() }
        do { try await conn.open(timeout: 30) } catch { return XCTFail("open() threw \(error)") }
        defer { conn.close() }
        let rf = RemoteFiles(connection: { conn })

        let fm = FileManager.default
        let home = URL(fileURLWithPath: h.workdir).deletingLastPathComponent()
        let dir = URL(fileURLWithPath: h.workdir).appendingPathComponent("download-fixture-\(UUID().uuidString.prefix(6))")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        func put(_ name: String, _ bytes: Data) throws -> String { try bytes.write(to: dir.appendingPathComponent(name)); return dir.appendingPathComponent(name).path }

        // Observe what the frames really are (the type of the binary attachment is the point of this first check).
        var frameTypes = Set<String>()
        let spy = conn.on("file-bin") { items in frameTypes.insert(items.first.map { "\(type(of: $0))" } ?? "nothing") }
        defer { spy.cancel() }

        let text100k = Data(String(repeating: "héllo wörld 世界 line of text\n", count: 3300).utf8)          // ~100 KB
        let text1m = Data(String(repeating: "a line of ordinary log text, number 12345\n", count: 25_000).utf8)  // ~1.07 MB: over readFile's 1 MiB limit
        let cases: [(String, Data)] = [
            ("empty.txt", Data()),
            ("tiny.txt", Data("héllo\n".utf8)),
            ("exactly64k.txt", Self.pattern(65_536, seed: 2)),
            ("over64k.txt", Self.pattern(65_537, seed: 3)),                        // 64 KiB + 1: readFile says streamInstead
            ("text100k.txt", text100k),
            ("text1m.txt", text1m),
            ("several-frames.bin", Self.pattern(3 * 65_528 + 17, seed: 4)),         // frame payload is 64 KiB - 8
            ("big4m.dat", Self.pattern(4_000_000, seed: 5)),
        ]
        for (name, bytes) in cases {
            let path = try put(name, bytes)
            var lastProgress = 0
            let d = try await rf.download(path, onProgress: { received, total in
                XCTAssertEqual(total, bytes.count); XCTAssertGreaterThanOrEqual(received, lastProgress); lastProgress = received
            })
            XCTAssertEqual(d.data.count, bytes.count, name)
            XCTAssertTrue(d.data == bytes, "\(name): the bytes received differ from the bytes on disk")
            XCTAssertEqual(d.fileName, name)
        }
        print("LIVE download frame item types: \(frameTypes.sorted())")
        XCTAssertEqual(frameTypes, ["Data"], "the binary attachment arrives in onEvent items as Data")

        // A real PNG written by ImageIO decodes after a round trip through the host.
        let png = try RemoteImageTests.encode(RemoteImageTests.bitmap(300, 200, noisy: true), as: .png)
        let pngPath = try put("picture.png", png)
        let got = try await rf.download(pngPath)
        XCTAssertTrue(got.data == png)
        let image = try RemoteImage.decode(got.data)
        XCTAssertEqual(image.width, 300)
        XCTAssertEqual(image.height, 200)

        // The phone's own cap: 27 MB is allowed by the host (50 MiB) and refused here, and the host is told to stop.
        let huge = try put("huge27m.dat", Self.pattern(27 * 1_000_000, seed: 6))
        await assertFails(.tooLarge(bytes: 27_000_000)) { _ = try await rf.download(huge) }

        // Cancel in the middle of a 24 MB file: the task ends, and the host and the connection are fine afterwards.
        let long = try put("long24m.dat", Self.pattern(24_000_000, seed: 7))
        final class Flag { var seen = false }
        let flag = Flag()
        let task = Task { try await rf.download(long, onProgress: { _, _ in flag.seen = true }) }
        let started = Date()
        while !flag.seen, Date().timeIntervalSince(started) < 15 { try? await Task.sleep(nanoseconds: 2_000_000) }
        XCTAssertTrue(flag.seen, "progress was reported")
        task.cancel()
        let cancelled = await task.result
        switch cancelled {
        case .failure(let e): XCTAssertTrue(e is CancellationError, "\(e)")
        case .success: print("LIVE note: the 24 MB file finished before the cancel could land")
        }
        try? await Task.sleep(nanoseconds: 300_000_000)
        let after = try await rf.download(try put("after-cancel.txt", Data("still works".utf8)))
        XCTAssertEqual(String(decoding: after.data, as: UTF8.self), "still works")

        // Refusals: a folder (the host would zip it; we refuse and tell it to stop), a pipe, a denied folder, a missing file.
        let folder = dir.appendingPathComponent("a-folder")
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        _ = try put("a-folder/inside.txt", Data("x".utf8))
        await assertFails(.notAFile) { _ = try await rf.download(folder.path) }
        XCTAssertEqual(mkfifo(dir.appendingPathComponent("a-pipe").path, 0o644), 0)
        await assertFails(.notAFile) { _ = try await rf.download(dir.appendingPathComponent("a-pipe").path) }
        let ssh = home.appendingPathComponent(".ssh")
        try fm.createDirectory(at: ssh, withIntermediateDirectories: true)
        try Data("not a real key".utf8).write(to: ssh.appendingPathComponent("id_fixture"))
        await assertFails(.accessDenied) { _ = try await rf.download(ssh.appendingPathComponent("id_fixture").path) }
        await assertFails(.accessDenied) { _ = try await rf.download(ssh.path) }
        await assertFails(.notFound) { _ = try await rf.download(dir.appendingPathComponent("nope.txt").path) }

        // The connection is still healthy after all of that.
        let listing = try await rf.list(dir.path)
        XCTAssertTrue(listing.entries.contains { $0.name == "tiny.txt" })
        XCTAssertEqual(conn.pendingRequestCount, 0)
    }

    /// What the host's other two image routes really answer (read by the docs; the app uses `download:start`, see docs/ios-app.md).
    func testImageRoutesOfTheRealHostProbe() async throws {
        let h = try host()
        let id = newDevice()
        let conn = HostConnection(endpoint: h.endpoint, identity: id, credentials: credentials(h))
        let approver = Task { await approve(id.deviceId, on: h) }
        defer { approver.cancel() }
        do { try await conn.open(timeout: 30) } catch { return XCTFail("open() threw \(error)") }
        defer { conn.close() }
        let dir = URL(fileURLWithPath: h.workdir).appendingPathComponent("image-fixture-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let png = try RemoteImageTests.encode(RemoteImageTests.bitmap(300, 200, noisy: true), as: .png)
        let path = dir.appendingPathComponent("picture.png").path
        try png.write(to: URL(fileURLWithPath: path))
        var frames = 0, bytes = 0
        let spy = conn.on("file-bin") { items in if let d = items.first as? Data { frames += 1; bytes += max(d.count - 8, 0) } }
        defer { spy.cancel() }

        let media = try await conn.request("streamMedia:start", ["filePath": path], timeout: 15) as? [String: Any] ?? [:]
        print("LIVE streamMedia:start ack: \(media)")
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        print("LIVE streamMedia frames: \(frames), payload bytes: \(bytes), file on disk: \(png.count)")
        let image = try await conn.request("readImage", ["filePath": path], timeout: 15) as? [String: Any] ?? [:]
        print("LIVE readImage ack keys: \(image.keys.sorted()), mime: \(image["mime"] ?? "-"), dataUrl prefix: \((image["dataUrl"] as? String)?.prefix(30) ?? "-")")
        let dl = try await conn.request("download:start", ["filePath": path], timeout: 15) as? [String: Any] ?? [:]
        print("LIVE download:start ack: \(dl)")
        XCTAssertEqual(dl["success"] as? Bool, true)
        XCTAssertEqual(dl["size"] as? Int, png.count)
        XCTAssertNotNil(dl["downloadId"])
        XCTAssertEqual(dl["fileName"] as? String, "picture.png")
    }

    private func assertFails(_ expected: RemoteFiles.FileError, file: StaticString = #filePath, line: UInt = #line,
                             _ body: () async throws -> Void) async {
        do { try await body(); XCTFail("expected \(expected)", file: file, line: line) }
        catch { XCTAssertEqual(error as? RemoteFiles.FileError, expected, file: file, line: line) }
    }

    // MARK: the whole journey

    func testFirstConnectApprovalTerminalReconnectAndReplay() async throws {
        let h = try host()
        let id = newDevice()

        // 1. first connection: key proven, then the host's user approves
        let conn = HostConnection(endpoint: h.endpoint, identity: id, credentials: credentials(h))
        var states: [HostConnection.State] = []
        conn.onStateChange = { states.append($0) }
        let approver = Task { await approve(id.deviceId, on: h) }
        defer { approver.cancel() }
        // XCTFail with the real reason: XCTest reports a rethrown error from an async test as "CancellationError".
        do { try await conn.open(timeout: 30) } catch { return XCTFail("open() threw \(error); state \(conn.state)") }
        let didApprove = await approver.value
        XCTAssertTrue(didApprove, "the host listed us as pending and accepted the approval")
        XCTAssertEqual(states, [.connecting, .awaitingHostApproval, .admitted])

        // 2. a terminal
        let before = try await TerminalSession.list(on: conn)
        XCTAssertTrue(before.isEmpty)
        let term = try await TerminalSession.create(on: conn, name: "xctest", cwd: h.workdir)
        let box = Box()
        term.onData = { box.data.append($0) }
        term.onReset = { box.resets += 1 }
        var seqs: [Int] = []
        let spy = conn.on("output") { items in
            if let d = items.first as? [String: Any], d["replay"] as? Bool != true, let s = d["seq"] as? Int { seqs.append(s) }
        }
        let info = try await term.join(cols: 100, rows: 30)
        XCTAssertGreaterThanOrEqual(info.total, 0)
        XCTAssertEqual(box.resets, 1, "the terminal is reset once before the replay")

        try term.input("echo XCT_$((6*7))\n")
        let found = await waitForText("XCT_42", in: box)
        XCTAssertTrue(found, "output: \(box.text.suffix(200))")
        XCTAssertFalse(seqs.isEmpty)
        XCTAssertTrue(zip(seqs, seqs.dropFirst()).allSatisfy { $1 == $0 + 1 }, "contiguous: \(seqs)")

        // a burst bigger than one frame
        try term.input("head -c 60000 /dev/zero | tr '\\0' 'y'; echo; echo XCT_BIG_DONE\n")
        let big = await waitForText("XCT_BIG_DONE", in: box, seconds: 20)
        XCTAssertTrue(big)
        XCTAssertGreaterThanOrEqual(box.text.filter { $0 == "y" }.count, 60000, "no byte lost in the burst")
        XCTAssertTrue(zip(seqs, seqs.dropFirst()).allSatisfy { $1 == $0 + 1 }, "still contiguous after the burst")

        try term.resize(cols: 90, rows: 25)
        let pos = try await term.livePosition()
        XCTAssertGreaterThanOrEqual(pos, seqs.max() ?? 0)
        spy.cancel()

        // 3. drop the connection; the PTY must survive on the host
        term.detach()
        conn.close()
        try await Task.sleep(nanoseconds: 600_000_000)

        // 4. reconnect as the same device: already approved, so no waiting this time
        let conn2 = HostConnection(endpoint: h.endpoint, identity: id, credentials: credentials(h))
        var states2: [HostConnection.State] = []
        conn2.onStateChange = { states2.append($0) }
        try await conn2.open(timeout: 20)
        XCTAssertEqual(states2, [.connecting, .admitted], "an approved device is not asked about again")
        let sessions = try await TerminalSession.list(on: conn2)
        XCTAssertTrue(sessions.contains { $0.id == term.id }, "session survived: \(sessions)")

        let again = TerminalSession.attach(to: term.id, on: conn2)
        let box2 = Box()
        again.onData = { box2.data.append($0) }
        again.onReset = { box2.resets += 1 }
        let info2 = try await again.join(cols: 100, rows: 30)
        XCTAssertGreaterThan(info2.replaySize, 0)
        let replayed = await waitForText("XCT_42", in: box2)
        XCTAssertTrue(replayed, "scrollback replayed after the reconnect: \(box2.text.suffix(160))")
        XCTAssertEqual(box2.resets, 1)

        // live output after the replay still flows and is not duplicated
        let marker = box2.data.count
        try again.input("echo XCT_AFTER_$((1+1))\n")
        let after = await waitForText("XCT_AFTER_2", in: box2)
        XCTAssertTrue(after)
        XCTAssertEqual(box2.text.components(separatedBy: "XCT_AFTER_2").count - 1, 1, "typed once, shown once (the command line shows $((1+1)))")
        XCTAssertGreaterThan(box2.data.count, marker)

        try await again.destroy()
        let left = try await TerminalSession.list(on: conn2)
        XCTAssertFalse(left.contains { $0.id == term.id })
        conn2.close()
    }

    // MARK: remote desktop (VIEW ONLY)

    /// Streams the sandboxed host's screen and decodes what arrives. It never sends mouse, key, text or scroll events:
    /// a sandboxed host still captures the real screen and moves the real mouse. Skips when the host cannot stream
    /// (no Screen Recording permission, headless, robotjs missing) or no tile arrives in time.
    func testRemoteDesktopViewOnlyAgainstTheRealHost() async throws {
        let h = try host()
        let id = newDevice()
        let conn = HostConnection(endpoint: h.endpoint, identity: id, credentials: credentials(h))
        let approver = Task { await approve(id.deviceId, on: h) }
        defer { approver.cancel() }
        do { try await conn.open(timeout: 30) } catch { return XCTFail("open() threw \(error)") }
        defer { conn.close() }

        var attachmentTypes: Set<String> = []
        let spy = conn.on("tiles-bin-v2") { items in attachmentTypes.insert(items.first.map { String(describing: type(of: $0)) } ?? "none") }
        defer { spy.cancel() }
        var timing = RemoteDesktopSession.Timing()
        // VIBE_DESKTOP_WAIT (seconds): a host whose capture is slow (30 s per capture was measured on macOS 26) needs minutes.
        let wait = Double(ProcessInfo.processInfo.environment["VIBE_DESKTOP_WAIT"] ?? "") ?? 14
        timing.noFrameRetry = 3; timing.slowHint = wait; timing.noFrameTimeout = wait
        let session = RemoteDesktopSession(connection: { conn }, timing: timing)
        var batches: [TileBatch] = []
        var arrivals: [(at: Date, bytes: Int)] = []
        session.onBatch = { batch in
            batches.append(batch)
            arrivals.append((Date(), batch.tiles.reduce(0) { $0 + $1.image.count }))
            session.acknowledge(timestamp: batch.timestamp)
        }
        let began = Date()
        try session.start(viewerWidth: 390, dpr: 3)

        func gaveUp() -> Bool { if case .unavailable = session.state { return true } else { return false } }
        let end = Date().addingTimeInterval(wait)
        while Date() < end, batches.count < 3, !gaveUp() {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        defer { session.stop() }
        guard let screen = session.screen, !batches.isEmpty else {
            throw XCTSkip("the host streamed no tile (state \(session.state)): needs Screen Recording and Accessibility for the host process")
        }

        XCTAssertEqual(session.state, .streaming)
        if let first = arrivals.first, let last = arrivals.last {
            let span = last.at.timeIntervalSince(first.at)
            let total = arrivals.reduce(0) { $0 + $1.bytes }
            print("LIVE-DESKTOP first tile after \(String(format: "%.1f", first.at.timeIntervalSince(began))) s; \(batches.count) messages, \(batches.flatMap(\.tiles).count) tiles, \(total) image bytes, first message \(first.bytes) bytes / \(batches[0].tiles.count) tiles over \(String(format: "%.1f", span)) s; screen \(screen.width)x\(screen.height) scale \(screen.scaleFactor)")
        }
        XCTAssertGreaterThan(screen.width, 0)
        XCTAssertGreaterThan(screen.height, 0)
        XCTAssertEqual(attachmentTypes, ["Data"], "the binary attachment arrives as Foundation.Data")
        XCTAssertEqual(session.malformedFrames, 0)
        XCTAssertEqual(batches.map(\.skipped).reduce(0, +), 0, "the host's own frames parse without a skipped tile")
        for tile in batches.flatMap(\.tiles) {
            XCTAssertLessThanOrEqual(tile.x, screen.width, "tile starts inside the canvas")
            XCTAssertLessThanOrEqual(tile.y, screen.height)
            guard let src = CGImageSourceCreateWithData(tile.image as CFData, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
                XCTFail("tile \(tile.index) does not decode (\(tile.image.count) bytes)"); continue
            }
            XCTAssertGreaterThan(img.width, 0)
            XCTAssertLessThanOrEqual(img.width, tile.width, "the encoded image is never larger than its rect")
        }
        session.stop()
        XCTAssertEqual(session.state, .idle)
        let after = batches.count
        try await Task.sleep(nanoseconds: 700_000_000)
        XCTAssertEqual(batches.count, after, "nothing is delivered once the session is stopped")
    }

    // MARK: pairing with a one-time code (needs `run-with-host.mjs --backend`)

    private func backendHost() throws -> (Host, BackendClient) {
        let h = try host()
        guard let b = h.backend else { throw XCTSkip("needs the backend stand-in: run through shared/tools/run-with-host.mjs --backend") }
        return (h, BackendClient(baseURL: b))
    }

    /// What the host's own screen shows: its UI asks the host for a one-time code.
    private func mintCode(_ h: Host) async throws -> String {
        let reply = await api(h, "POST", "api/key/one-time")
        let code = try XCTUnwrap(reply?["oneTimeKey"] as? String, "host answered \(String(describing: reply))")
        XCTAssertEqual(code.count, 10, "6 temp key + 2 tail + 2 fingerprint")
        XCTAssertEqual(reply?["fp2"] as? String, String(code.suffix(2)))
        return code
    }

    func testPairWithTheCodeThenLogInWithoutIt() async throws {
        let (h, backend) = try backendHost()
        let code = try await mintCode(h)

        // The app resolves the code through the backend and checks the keys it gets against the fingerprint in the code.
        let paired = try await PairingFlow.pair(code: code, backend: backend)
        XCTAssertEqual(paired.hostKeys.x25519, h.x25519, "the real host's sealing key")
        XCTAssertEqual(paired.hostKeys.ed25519, h.ed25519, "the real host's signing key")
        XCTAssertEqual(paired.apiKeyHead, h.head)
        XCTAssertEqual(paired.tunnelURL.absoluteString, h.url.absoluteString)
        XCTAssertEqual(paired.tempKey + paired.codeTail + HostFingerprint.pairingCheck(tail: paired.codeTail, ed25519PublicKey: h.ed25519, x25519PublicKey: h.x25519)!, code, "the real host mints the keyed check")

        // First connection: the code's tail (sealed to the verified key) plus the temp key; then the host's user approves.
        let id = newDevice()
        let first = HostConnection(endpoint: HostEndpoint(url: paired.tunnelURL), identity: id,
                                   credentials: Credentials(apiKeyHead: paired.apiKeyHead, tail: paired.codeTail,
                                                            pinnedHostX25519: paired.hostKeys.x25519, tempKey: paired.tempKey))
        var issued: String?
        first.onKeyIssued = { issued = $0 }
        let approver = Task { await approve(id.deviceId, on: h) }
        defer { approver.cancel() }
        do { try await first.open(timeout: 30) } catch { return XCTFail("open() threw \(error); state \(first.state)") }
        XCTAssertEqual(first.state, .admitted)
        for _ in 0..<60 where issued == nil { try? await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertEqual(issued, h.tail, "the host hands over the long-term key tail")
        first.close()

        // Later: no code. The backend only says where the computer is; the keys it names must be the pinned ones.
        let again = try await backend.resolve(apiKeyHead: paired.apiKeyHead)
        XCTAssertNoThrow(try PairingFlow.confirmPinned(again, pinned: paired.hostKeys))
        let second = HostConnection(endpoint: HostEndpoint(url: again.tunnelURL), identity: id,
                                    credentials: Credentials(apiKeyHead: paired.apiKeyHead, tail: try XCTUnwrap(issued), pinnedHostX25519: paired.hostKeys.x25519))
        let approver2 = Task { await approve(id.deviceId, on: h) }
        defer { approver2.cancel() }
        do { try await second.open(timeout: 30) } catch { return XCTFail("second open() threw \(error); state \(second.state)") }
        XCTAssertEqual(second.state, .admitted)
        second.close()
    }

    func testAWrongCodeTailBurnsTheCode() async throws {
        let (h, backend) = try backendHost()
        let code = try await mintCode(h)
        let paired = try await PairingFlow.pair(code: code, backend: backend)
        let wrong = paired.codeTail == "AA" ? "BB" : "AA"
        let bad = HostConnection(endpoint: HostEndpoint(url: paired.tunnelURL), identity: newDevice(),
                                 credentials: Credentials(apiKeyHead: paired.apiKeyHead, tail: wrong, pinnedHostX25519: paired.hostKeys.x25519, tempKey: paired.tempKey))
        do { try await bad.open(timeout: 20); XCTFail("a wrong tail must not be admitted") }
        catch let e as HostError { XCTAssertEqual(e, .rejected(.mismatch)) }

        // One guess only: the right tail on the same code no longer works, and the backend forgot the code too.
        let retry = HostConnection(endpoint: HostEndpoint(url: paired.tunnelURL), identity: newDevice(),
                                   credentials: Credentials(apiKeyHead: paired.apiKeyHead, tail: paired.codeTail, pinnedHostX25519: paired.hostKeys.x25519, tempKey: paired.tempKey))
        do { try await retry.open(timeout: 20); XCTFail("the code was burned") }
        catch let e as HostError { guard case .rejected = e else { return XCTFail("\(e)") } }
        do { _ = try await PairingFlow.pair(code: code, backend: backend); XCTFail("the backend must have dropped it") }
        catch { XCTAssertEqual(error as? PairingError, .backend(.invalidCode)) }
    }

    func testTheRealCodeRefusesSwappedKeysAndMistypedFingerprints() async throws {
        let (h, backend) = try backendHost()
        let code = try await mintCode(h)
        let input = try XCTUnwrap(PairingInput.parse(code))
        let real = try await backend.resolve(tempKey: input.tempKey)
        XCTAssertNoThrow(try PairingFlow.verify(input, real), "control: the genuine answer is accepted")

        // A backend (or anyone between) that answers with its own keys.
        var attacker = HostKeys(ed25519: real.hostKeys!.ed25519, x25519: real.hostKeys!.x25519)
        var n = 0
        repeat {   // pick keys whose fingerprint differs (1 in 1024 would collide)
            attacker = HostKeys(ed25519: Data((0..<32).map { _ in UInt8.random(in: 0...255) }).base64EncodedString(),
                                x25519: Data((0..<32).map { _ in UInt8.random(in: 0...255) }).base64EncodedString())
            n += 1
        } while HostFingerprint.pairingCheck(tail: input.tail!, ed25519PublicKey: attacker.ed25519, x25519PublicKey: attacker.x25519) == input.fp2 && n < 50
        let tampered = ResolvedHost(tunnelURL: real.tunnelURL, apiKeyHead: real.apiKeyHead, tempKey: real.tempKey, hostKeys: attacker)
        XCTAssertThrowsError(try PairingFlow.verify(input, tampered)) { XCTAssertEqual($0 as? PairingError, .fingerprintMismatch) }

        // A person who misread one fingerprint character gets the same refusal from the genuine backend.
        let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        let other = String(alphabet.first { $0 != input.fp2!.first! }!)
        let typo = String(code.dropLast(2)) + other + String(input.fp2!.last!)
        do { _ = try await PairingFlow.pair(code: typo, backend: backend); XCTFail("must refuse") }
        catch { XCTAssertEqual(error as? PairingError, .fingerprintMismatch) }
    }
}
