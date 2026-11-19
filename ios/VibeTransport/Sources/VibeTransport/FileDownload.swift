import Foundation

/// Reassembly of one file the host streams as `file-bin` frames (shared/protocol.md section 10):
/// `[downloadId u32 LE][offset u32 LE][payload]`.
///
/// Everything that arrives here is untrusted bytes. The rules, each pinned by a test:
/// - the size is fixed up front and checked against the phone's own limit BEFORE anything is allocated;
/// - a frame for another id, or too short to carry a header, or with no payload, is ignored;
/// - bytes past the declared size are never kept: a frame that starts inside the file but ends past it (the file grew
///   while it was being sent: the host declares `stat.size`, then reads the file to its end) is cut at `size`, and a frame
///   that starts at or past `size` is ignored (it is not counted as activity, so a host that only sends those stalls out);
/// - frames may arrive in any order and more than once: the first bytes written at a position win, so a repeated or
///   overlapping frame can neither corrupt nor double-count;
/// - the buffer is never written outside `0..<size`, and the bookkeeping is bounded (`maxRanges`).
public struct DownloadAssembler {
    public enum Violation: Error, Equatable {
        /// The declared size is negative or over the limit.
        case badSize(Int)
        /// So many separate pieces that the bookkeeping would grow without bound.
        case tooFragmented
    }

    public enum Outcome: Equatable {
        /// Not ours, malformed, empty, or bytes already held.
        case ignored
        case accepted(newBytes: Int)
    }

    public static let headerSize = 8
    /// Most separate gaps tracked at once. The host sends ~64 KiB chunks in order, so one or two is normal.
    public static let maxRanges = 4096

    public let id: UInt32
    public let size: Int
    public private(set) var received = 0
    private var buffer: Data
    /// Sorted, disjoint, non-adjacent ranges of `buffer` that hold real bytes.
    private var covered: [Range<Int>] = []

    public init(id: UInt32, size: Int, limit: Int) throws {
        guard size >= 0, size <= limit else { throw Violation.badSize(size) }
        self.id = id
        self.size = size
        buffer = Data(count: size)
    }

    public var isComplete: Bool { received == size }

    /// How many bytes from the start have arrived with no gap. This is what the host is told (`download:ack`): the host
    /// sends no more than one window beyond it.
    public var contiguousPrefix: Int {
        guard let first = covered.first, first.lowerBound == 0 else { return 0 }
        return first.upperBound
    }

    /// The file. Only meaningful once `isComplete`.
    public var bytes: Data { buffer }

    /// Splits a frame into its header fields and payload; nil when it is too short to hold a header.
    public static func parse(_ frame: Data) -> (id: UInt32, offset: Int, payload: Data)? {
        guard frame.count >= headerSize else { return nil }
        func word(_ at: Int) -> UInt32 {
            let i = frame.startIndex + at
            return UInt32(frame[i]) | UInt32(frame[i + 1]) << 8 | UInt32(frame[i + 2]) << 16 | UInt32(frame[i + 3]) << 24
        }
        return (word(0), Int(word(4)), frame.dropFirst(headerSize))
    }

    public mutating func accept(_ frame: Data) throws -> Outcome {
        guard let f = Self.parse(frame), f.id == id, !f.payload.isEmpty else { return .ignored }
        guard f.offset < size else { return .ignored }
        // Int is 64-bit here: a u32 offset plus a frame cannot overflow. Past `size` nothing is kept.
        let end = min(f.offset + f.payload.count, size)

        // Only the parts not held yet are written (first write wins).
        var gaps: [Range<Int>] = []
        var cursor = f.offset
        for r in covered {
            if r.upperBound <= cursor { continue }
            if r.lowerBound >= end { break }
            if r.lowerBound > cursor { gaps.append(cursor..<r.lowerBound) }
            cursor = max(cursor, r.upperBound)
            if cursor >= end { break }
        }
        if cursor < end { gaps.append(cursor..<end) }
        if gaps.isEmpty { return .ignored }

        let merged = Self.merge(covered, f.offset..<end)
        guard merged.count <= Self.maxRanges else { throw Violation.tooFragmented }

        var added = 0
        let base = f.payload.startIndex - f.offset
        for gap in gaps {
            buffer.replaceSubrange(gap, with: f.payload[(base + gap.lowerBound)..<(base + gap.upperBound)])
            added += gap.count
        }
        covered = merged
        received += added
        return .accepted(newBytes: added)
    }

    private static func merge(_ ranges: [Range<Int>], _ new: Range<Int>) -> [Range<Int>] {
        var out: [Range<Int>] = []
        var current = new
        var placed = false
        for r in ranges {
            if r.upperBound < current.lowerBound {
                out.append(r)
            } else if r.lowerBound > current.upperBound {
                if !placed { out.append(current); placed = true }
                out.append(r)
            } else {
                current = min(r.lowerBound, current.lowerBound)..<max(r.upperBound, current.upperBound)
            }
        }
        if !placed { out.append(current) }
        return out
    }
}

/// One `download:start` transfer, from the request to the last byte. Main-actor only, like the connection.
///
/// Why it is built this way:
/// - Frames and `download:done` can arrive before the task that asked has seen the acknowledgement (they are separate
///   events on one socket), so everything is listened for BEFORE asking and early events are held (bounded) until the
///   id is known.
/// - It finishes when every byte is present, not when the host says done: the done event is only used to give up
///   sooner when bytes are missing after it.
/// - The connection dropping, the task being cancelled, a silence longer than `stallTimeout` and a host error each end
///   it at once; the host is told to stop (`download:cancel`) whenever it is still sending and we are the ones leaving.
@MainActor
final class FileDownloadSession {
    private let connection: HostConnection
    private let path: String
    private let limit: Int
    private let stallTimeout: TimeInterval
    private let onProgress: (@MainActor (Int, Int) -> Void)?

    private var continuation: CheckedContinuation<RemoteFiles.Download, Error>?
    private var subscriptions: [HostConnection.Subscription] = []
    private var watchdog: Task<Void, Never>?

    private var assembler: DownloadAssembler?
    private var id: UInt32?
    private var fileName = ""
    private var finished = false
    private var cancelled = false
    private var lastActivity = Date()
    private var giveUpAt: Date?
    private var lastReported = 0
    /// The host has said it is finished with our id (nothing left to stop).
    private var hostDone = false

    // Held until the acknowledgement names the id.
    private var earlyFrames: [Data] = []
    private var earlyBytes = 0
    /// The host agreed to hold back after one window of unacknowledged bytes (`flow` in its answer); older hosts ignore the request.
    private var flowControlled = false
    private var lastAckedOffset = 0
    /// An acknowledgement per this many new bytes: small next to the host's window, so the host never waits long for one.
    static let ackStep = 64 * 1024
    private var earlyDone: Set<UInt32> = []
    private var earlyErrors: [UInt32: String] = [:]
    /// Both bounds apply: payload bytes held (the normal case is a few 64 KiB frames) and the number of frames (a
    /// stream of tiny ones must not grow an array).
    static let earlyByteLimit = 4 * 1024 * 1024
    static let earlyFrameLimit = 128
    private static let earlyIdLimit = 64
    /// How long after the host says "done" the missing bytes are waited for.
    private static let doneGrace: TimeInterval = 2

    init(connection: HostConnection, path: String, limit: Int, stallTimeout: TimeInterval,
         onProgress: (@MainActor (Int, Int) -> Void)?) {
        self.connection = connection
        self.path = path
        self.limit = limit
        self.stallTimeout = stallTimeout
        self.onProgress = onProgress
    }

    func run() async throws -> RemoteFiles.Download {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<RemoteFiles.Download, Error>) in
                continuation = c
                start()
            }
        } onCancel: {
            Task { @MainActor in self.cancel() }
        }
    }

    // MARK: start

    private func start() {
        if cancelled || Task.isCancelled { finish(.failure(CancellationError())); return }
        guard connection.state == .admitted else { finish(.failure(HostError.notAdmitted)); return }
        subscriptions = [
            connection.on("file-bin") { [weak self] items in self?.frame(items) },
            connection.on("download:done") { [weak self] items in self?.done(items) },
            connection.on("download:error") { [weak self] items in self?.error(items) },
            connection.onClosed { [weak self] reason in self?.finish(.failure(HostError.connectionLost(reason))) },
        ]
        Task { await requestAcknowledgement() }
    }

    private func requestAcknowledgement() async {
        do {
            let reply = try await connection.request("download:start", ["filePath": path, "flow": true], timeout: 15)
            acknowledged(reply)
        } catch {
            finish(.failure(error))
        }
    }

    private func acknowledged(_ reply: Any) {
        guard let dict = reply as? [String: Any] else { finish(.failure(HostError.badReply("download:start: \(reply)"))); return }
        guard dict["success"] as? Bool == true else {
            finish(.failure(RemoteFiles.error(for: dict["error"] as? String ?? "")))
            return
        }
        guard let rawId = RemoteFiles.int(dict["downloadId"]), let id = UInt32(exactly: rawId) else {
            finish(.failure(HostError.badReply("download:start: \(dict)")))
            return
        }
        // The user may have left while the host was answering: it has already started sending, so stop it.
        if finished || cancelled { sendCancel(id); finish(.failure(CancellationError())); return }
        // `size` is null for a folder, which the host starts zipping as soon as it has answered. Never ask for that.
        if dict["size"] == nil || dict["size"] is NSNull {
            sendCancel(id)
            finish(.failure(RemoteFiles.FileError.notAFile))
            return
        }
        // Anything else that is not a whole number that fits an Int (1e300, NaN, "12") is a broken answer, not a folder.
        guard let size = RemoteFiles.int(dict["size"]) else {
            sendCancel(id)
            finish(.failure(HostError.badReply("download:start: \(dict)")))
            return
        }
        guard size >= 0, size <= limit else {
            sendCancel(id)
            finish(.failure(size < 0 ? HostError.badReply("download:start: \(dict)") : RemoteFiles.FileError.tooLarge(bytes: size)))
            return
        }
        guard let assembler = try? DownloadAssembler(id: id, size: size, limit: limit) else {
            sendCancel(id)
            finish(.failure(RemoteFiles.FileError.tooLarge(bytes: size)))
            return
        }
        self.id = id
        self.assembler = assembler
        flowControlled = dict["flow"] as? Bool == true
        fileName = dict["fileName"] as? String ?? ""
        lastActivity = Date()
        hostDone = earlyDone.contains(id)
        // A file with no bytes sends no frames: nothing to wait for.
        if assembler.isComplete { succeed(); return }
        startWatchdog()

        let frames = earlyFrames
        earlyFrames = []
        for data in frames where !finished { process(data) }
        if finished { return }
        if let text = earlyErrors[id] { finish(.failure(RemoteFiles.error(for: text))); return }
        if earlyDone.contains(id) { hostSaidDone() }
    }

    // MARK: events

    private func frame(_ items: [Any]) {
        guard !finished, let data = items.first as? Data else { return }
        if assembler == nil {
            // Before the acknowledgement the id is unknown. Keep only what could be ours: a well-formed frame, not one
            // of a download this connection already told the host to stop, within both bounds (anything beyond is
            // lost, and the watchdog then ends the transfer instead of the buffer growing).
            guard let f = DownloadAssembler.parse(data), !f.payload.isEmpty,
                  !connection.abandonedDownloadIds.contains(f.id),
                  earlyFrames.count < Self.earlyFrameLimit, earlyBytes + f.payload.count <= Self.earlyByteLimit else { return }
            earlyFrames.append(data)
            earlyBytes += f.payload.count
            return
        }
        process(data)
    }

    private func process(_ data: Data) {
        guard !finished, assembler != nil else { return }
        do {
            guard case .accepted = try assembler!.accept(data) else { return }
        } catch {
            if let id { sendCancel(id) }
            finish(.failure(RemoteFiles.FileError.badTransfer("\(error)")))
            return
        }
        lastActivity = Date()
        giveUpAt = giveUpAt.map { max($0, Date().addingTimeInterval(Self.doneGrace)) }
        let a = assembler!
        if a.isComplete { succeed(); return }
        acknowledgeProgress(a)
        if a.received == a.size || a.received - lastReported >= max(a.size / 100, 1) {
            lastReported = a.received
            onProgress?(a.received, a.size)
        }
    }

    private func acknowledgeProgress(_ a: DownloadAssembler) {
        guard flowControlled, let id, !finished else { return }
        let prefix = a.contiguousPrefix
        guard prefix - lastAckedOffset >= Self.ackStep else { return }
        lastAckedOffset = prefix
        // A link that is down is the watchdog's business: a lost acknowledgement just means the host waits.
        try? connection.send("download:ack", ["downloadId": Int(id), "offset": prefix])
    }

    private func done(_ items: [Any]) {
        guard !finished, let raw = RemoteFiles.int((items.first as? [String: Any])?["downloadId"]), let got = UInt32(exactly: raw) else { return }
        guard let id else { if earlyDone.count < Self.earlyIdLimit { earlyDone.insert(got) }; return }
        if got == id { hostSaidDone() }
    }

    private func error(_ items: [Any]) {
        guard !finished, let dict = items.first as? [String: Any],
              let raw = RemoteFiles.int(dict["downloadId"]), let got = UInt32(exactly: raw) else { return }
        let text = dict["error"] as? String ?? ""
        guard let id else { if earlyErrors.count < Self.earlyIdLimit { earlyErrors[got] = text }; return }
        if got == id { finish(.failure(RemoteFiles.error(for: text))) }
    }

    private func hostSaidDone() {
        hostDone = true
        // Every byte present would have ended the transfer already: the host believes it sent everything and some is missing.
        if giveUpAt == nil { giveUpAt = Date().addingTimeInterval(Self.doneGrace) }
    }

    // MARK: ending

    private func startWatchdog() {
        let tick = UInt64(max(min(stallTimeout / 4, 0.5), 0.01) * 1_000_000_000)
        watchdog = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: tick)
                guard let self, !self.finished else { return }
                let now = Date()
                if let end = self.giveUpAt, now >= end { self.abandon(RemoteFiles.FileError.incomplete); return }
                if now.timeIntervalSince(self.lastActivity) > self.stallTimeout { self.abandon(RemoteFiles.FileError.stalled); return }
            }
        }
    }

    /// We give up on a transfer the host may still be running.
    private func abandon(_ error: Error) {
        if let id { sendCancel(id) }
        finish(.failure(error))
    }

    private func cancel() {
        cancelled = true
        guard !finished else { return }
        // Before the acknowledgement the id is unknown: `acknowledged` tells the host to stop when it arrives.
        if let id { sendCancel(id) }
        finish(.failure(CancellationError()))
    }

    private func sendCancel(_ id: UInt32) {
        connection.noteAbandoned(downloadId: id)
        // Best effort: if the link is already gone the host has stopped by itself.
        try? connection.send("download:cancel", ["downloadId": Int(id)])
    }

    private func succeed() {
        guard let a = assembler else { return }
        // The file may still be growing on the computer (or be a pseudo-file that never ends): we have what was declared,
        // so tell the host to stop unless it already said it was done.
        if let id, !hostDone { sendCancel(id) }
        finish(.success(RemoteFiles.Download(path: path, fileName: fileName, data: a.bytes)))
    }

    private func finish(_ result: Result<RemoteFiles.Download, Error>) {
        guard !finished else { return }
        finished = true
        for s in subscriptions { s.cancel() }
        subscriptions = []
        watchdog?.cancel()
        watchdog = nil
        earlyFrames = []
        let c = continuation
        continuation = nil
        c?.resume(with: result)
    }
}

extension RemoteFiles {
    /// A whole file held in memory.
    public struct Download: Equatable, Sendable {
        public var path: String
        /// The host's name for it (the last path component).
        public var fileName: String
        public var data: Data
    }

    /// The most the phone will hold for one download, whatever the host declares (the host itself allows 50 MiB).
    public nonisolated static let downloadLimit = 25 * 1024 * 1024

    /// Fetches a regular file with `download:start` and returns its bytes. Works for any size up to `downloadLimit`; the
    /// listing's `size` is the only thing known beforehand, the host's own answer (and the phone's limit) decides.
    ///
    /// Cancelling the calling task stops the transfer and tells the computer to stop sending. A folder is refused
    /// (`FileError.notAFile`): the host would zip it, and nothing here wants that. `onProgress(received, total)` is
    /// called on the main actor, at most about once per percent.
    public func download(_ path: String, stallTimeout: TimeInterval = 20,
                         onProgress: (@MainActor (_ received: Int, _ total: Int) -> Void)? = nil) async throws -> Download {
        try await download(path, limit: Self.downloadLimit, stallTimeout: stallTimeout, onProgress: onProgress)
    }

    /// Same with an explicit limit, for tests (the public one cannot be asked to hold more than `downloadLimit`).
    func download(_ path: String, limit: Int, stallTimeout: TimeInterval,
                  onProgress: (@MainActor (Int, Int) -> Void)?) async throws -> Download {
        guard let conn = connection() else { throw FileError.notConnected }
        return try await FileDownloadSession(connection: conn, path: path, limit: min(limit, Self.downloadLimit),
                                             stallTimeout: stallTimeout, onProgress: onProgress).run()
    }
}
