import Foundation

/// The user's login-shell environment, for a host started from a GUI app. A Finder/Dock launch inherits launchd's minimal
/// PATH (`/usr/bin:/bin:/usr/sbin:/sbin`), so the host would not find `git`, Homebrew tools or the agent CLIs it detects.
/// The shell is run once as `$SHELL -ilc` with a timeout, and the result is cached (mode 0600) for the next launch.
public enum ShellEnvironment {
    /// Variables taken from the login shell. Only lookup paths and locale: never credentials or anything that moves state.
    public static let imported = ["PATH", "LANG", "LC_ALL", "LC_CTYPE", "MANPATH", "HOMEBREW_PREFIX", "NVM_DIR", "VOLTA_HOME", "PNPM_HOME", "BUN_INSTALL"]

    /// Parses `env -0` output (NUL-separated `KEY=value`).
    public static func parse(_ data: Data) -> [String: String] {
        var out: [String: String] = [:]
        for chunk in data.split(separator: 0) {
            guard let s = String(data: Data(chunk), encoding: .utf8), let eq = s.firstIndex(of: "="), eq != s.startIndex else { continue }
            out[String(s[..<eq])] = String(s[s.index(after: eq)...])
        }
        return out
    }

    /// PATH entries of `login` first, then any of `current` not already present (order kept, no duplicates, no empties).
    public static func mergedPATH(current: String?, login: String?) -> String {
        var seen = Set<String>()
        var parts: [String] = []
        for entry in (login ?? "").split(separator: ":") + (current ?? "").split(separator: ":") {
            let e = String(entry)
            guard !e.isEmpty, seen.insert(e).inserted else { continue }
            parts.append(e)
        }
        return parts.joined(separator: ":")
    }

    /// `base` with the imported login-shell variables applied (PATH merged rather than replaced),
    /// and a stale inherited `TMPDIR` reset to `/tmp/` so child tools never fail with `ENOENT`.
    public static func apply(_ login: [String: String], to base: [String: String]) -> [String: String] {
        var env = base
        for key in imported where key != "PATH" {
            if let value = login[key], !value.isEmpty { env[key] = value }
        }
        env["PATH"] = mergedPATH(current: base["PATH"], login: login["PATH"])
        if let tmp = env["TMPDIR"], !tmp.isEmpty {
            var isDir: ObjCBool = false
            if !FileManager.default.fileExists(atPath: tmp, isDirectory: &isDir) || !isDir.boolValue {
                env["TMPDIR"] = "/tmp/"
            }
        }
        return env
    }

    /// Runs the login shell (interactive + login, so `.zshrc` / `.zprofile` both apply). Nil on timeout or failure.
    public static func capture(shell: String, timeout: TimeInterval = 5) -> [String: String]? {
        guard FileManager.default.isExecutableFile(atPath: shell) else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell)
        process.arguments = ["-ilc", "/usr/bin/env -0"]
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        var env = ProcessInfo.processInfo.environment
        env["TERM"] = "dumb"
        process.environment = env
        do { try process.run() } catch { return nil }
        let deadline = Date().addingTimeInterval(timeout)
        let group = DispatchGroup()
        group.enter()
        var data = Data()
        DispatchQueue.global().async {
            data = out.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        while process.isRunning && Date() < deadline { usleep(20_000) }
        if process.isRunning {
            process.terminate()
            return nil
        }
        _ = group.wait(timeout: .now() + 1)
        let parsed = parse(data)
        return parsed["PATH"] == nil ? nil : parsed.filter { imported.contains($0.key) }
    }

    /// Cached result when present, else a fresh capture (written to the cache). Refreshed in the background by callers.
    public static func cachedOrCapture(shell: String, cacheURL: URL, maxAge: TimeInterval = 24 * 3600) -> [String: String]? {
        if let attrs = try? FileManager.default.attributesOfItem(atPath: cacheURL.path),
           let modified = attrs[.modificationDate] as? Date, Date().timeIntervalSince(modified) < maxAge,
           let data = try? Data(contentsOf: cacheURL),
           let cached = try? JSONDecoder().decode([String: String].self, from: data), cached["PATH"] != nil {
            return cached
        }
        guard let fresh = capture(shell: shell) else { return nil }
        store(fresh, at: cacheURL)
        return fresh
    }

    /// The cached capture, whatever its age (nil when none). Never runs the shell.
    public static func cached(at url: URL) -> [String: String]? {
        guard let data = try? Data(contentsOf: url),
              let env = try? JSONDecoder().decode([String: String].self, from: data), env["PATH"] != nil else { return nil }
        return env
    }

    public static func store(_ env: [String: String], at url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(env) else { return }
        try? data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
