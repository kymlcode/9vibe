import Foundation

/// `v22.14.0` and friends. The host needs Node 22.14 or newer: `@julusian/jpeg-turbo` is built against Node-API 10 and
/// segfaults (rather than throwing) on anything older, so an older Node counts as no Node.
public struct NodeVersion: Comparable, Equatable, Sendable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int

    public static let minimum = NodeVersion(major: 22, minor: 14, patch: 0)

    public init(major: Int, minor: Int, patch: Int) { self.major = major; self.minor = minor; self.patch = patch }

    public static func parse(_ text: String) -> NodeVersion? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("v") { s.removeFirst() }
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, let a = Int(parts[0]), let b = Int(parts[1]), let c = Int(parts[2]), a >= 0, b >= 0, c >= 0 else { return nil }
        return NodeVersion(major: a, minor: b, patch: c)
    }

    public static func < (l: NodeVersion, r: NodeVersion) -> Bool { (l.major, l.minor, l.patch) < (r.major, r.minor, r.patch) }
    public var isSupported: Bool { self >= .minimum }
    public var description: String { "v\(major).\(minor).\(patch)" }
}

public struct NodeInstall: Equatable, Sendable {
    public let path: String
    public let version: NodeVersion
}

public enum NodeLocator {
    /// Where a usable Node is likely to be, in order of preference. Duplicates are removed.
    public static func candidatePaths(home: String, pathEnv: String, fileManager: FileManager = .default) -> [String] {
        var out: [String] = ["/opt/homebrew/bin/node", "/usr/local/bin/node"]
        out += pathEnv.split(separator: ":").map { "\($0)/node" }
        out.append("\(home)/.volta/bin/node")
        // nvm keeps one directory per version: newest first.
        for base in ["\(home)/.nvm/versions/node", "\(home)/.local/share/fnm/node-versions"] {
            let names = (try? fileManager.contentsOfDirectory(atPath: base)) ?? []
            let sorted = names.compactMap { n in NodeVersion.parse(n).map { (n, $0) } }.sorted { $0.1 > $1.1 }
            for (name, _) in sorted {
                out.append(base.hasSuffix("fnm/node-versions") ? "\(base)/\(name)/installation/bin/node" : "\(base)/\(name)/bin/node")
            }
        }
        var seen = Set<String>()
        return out.filter { seen.insert($0).inserted }
    }

    /// The first candidate that exists, answers `--version` and is new enough.
    public static func find(home: String, pathEnv: String, fileManager: FileManager = .default,
                            runVersion: (String) -> String? = NodeLocator.runVersion) -> NodeInstall? {
        for path in candidatePaths(home: home, pathEnv: pathEnv, fileManager: fileManager) where fileManager.isExecutableFile(atPath: path) {
            guard let text = runVersion(path), let v = NodeVersion.parse(text), v.isSupported else { continue }
            return NodeInstall(path: path, version: v)
        }
        return nil
    }

    /// `node --version`, with a hard stop after three seconds (a broken shim must not hang the app).
    public static func runVersion(_ path: String) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = ["--version"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 3, execute: killer)
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        killer.cancel()
        guard p.terminationStatus == 0 else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
