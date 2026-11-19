import Foundation

/// Why the app will not start the host. Each one is something the person can fix, and none of them is "try anyway":
/// the host's start path kills whatever LISTENS on port 2308 (a hard-coded port, whatever the environment says).
public enum StartRefusal: Equatable, Sendable {
    case nodeMissing
    case hostFolderMissing
    case envFileWouldOverride([String])
    /// Something that is not a 9Vibe host listens on the port. Starting would kill it.
    case portUsedByOtherProgram
}

public enum HostPreflight {
    /// Decides whether starting is safe. `isListening` and `isHealthy` come from the caller so the rule is testable:
    /// a healthy host on the port is not a refusal (the app attaches to it instead), a listener that is not a host is.
    public static func check(node: NodeInstall?, root: String?, home: String, portListening: Bool, hostHealthy: Bool,
                             fileManager: FileManager = .default) -> StartRefusal? {
        guard node != nil else { return .nodeMissing }
        guard let root, HostLocator.isHostRoot(root, fileManager: fileManager) else { return .hostFolderMissing }
        if portListening && !hostHealthy { return .portUsedByOtherProgram }
        let files = HostEnvironment.overridingEnvFiles(home: home, root: root, fileManager: fileManager)
        if !files.isEmpty { return .envFileWouldOverride(files) }
        return nil
    }
}

/// The host process the app started itself. It owns exactly one child and never signals anything else.
public final class HostProcess: @unchecked Sendable {
    public enum StartError: Error, Equatable { case alreadyRunning, couldNotLaunch(String) }

    private let lock = NSLock()
    private var process: Process?
    public let logURL: URL

    public init(logURL: URL) { self.logURL = logURL }

    public var isRunning: Bool { lock.withLock { process?.isRunning ?? false } }
    public var pid: Int32? { lock.withLock { (process?.isRunning ?? false) ? process?.processIdentifier : nil } }

    /// Starts `node <root>/host/cli/index.js start` with `environment`. Output goes to the log file, never to a pipe nobody reads.
    public func start(node: NodeInstall, root: String, environment: [String: String], onExit: @escaping @Sendable (Int32) -> Void) throws {
        try lock.withLock {
            if process?.isRunning == true { throw StartError.alreadyRunning }
            try FileManager.default.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: logURL.path) { FileManager.default.createFile(atPath: logURL.path, contents: nil, attributes: [.posixPermissions: 0o600]) }
            let log = try FileHandle(forWritingTo: logURL)
            try log.seekToEnd()
            let p = Process()
            p.executableURL = URL(fileURLWithPath: node.path)
            p.arguments = ["\(root)/host/cli/index.js", "start"]
            p.currentDirectoryURL = URL(fileURLWithPath: root)
            p.environment = environment
            p.standardInput = FileHandle.nullDevice
            p.standardOutput = log
            p.standardError = log
            p.terminationHandler = { proc in try? log.close(); onExit(proc.terminationStatus) }
            do { try p.run() } catch { try? log.close(); throw StartError.couldNotLaunch("\(error)") }
            process = p
        }
    }

    /// Asks the child to quit (the CLI stops its server and relay), waits up to `grace`, then forces it.
    /// Returns true when the child is gone. The terminal daemon is a separate process on purpose and keeps running.
    @discardableResult
    public func stop(grace: TimeInterval = 10) -> Bool {
        let p = lock.withLock { process }
        guard let p, p.isRunning else { return true }
        p.terminate()
        let end = Date().addingTimeInterval(grace)
        while p.isRunning, Date() < end { Thread.sleep(forTimeInterval: 0.1) }
        if p.isRunning { kill(p.processIdentifier, SIGKILL); Thread.sleep(forTimeInterval: 0.3) }
        return !p.isRunning
    }
}
