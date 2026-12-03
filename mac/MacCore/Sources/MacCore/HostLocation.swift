import Foundation

/// Where the host code lives. The app starts `<root>/host/cli/index.js`; a checkout of the repository is a valid root.
public enum HostLocator {
    public static func isHostRoot(_ root: String, fileManager: FileManager = .default) -> Bool {
        fileManager.fileExists(atPath: "\(root)/host/cli/index.js") && fileManager.fileExists(atPath: "\(root)/host/index.js")
    }

    public static func candidates(home: String, bundledResources: String?) -> [String] {
        var out: [String] = []
        if let bundledResources { out.append("\(bundledResources)/9vibe") }
        out += ["\(home)/remotecoding/9vibe", "\(home)/9vibe", "\(home)/Developer/9vibe"]
        return out
    }

    /// The user's saved choice wins, then the bundled copy, then the usual places.
    public static func find(saved: String?, home: String, bundledResources: String?, fileManager: FileManager = .default) -> String? {
        var list: [String] = []
        if let saved, !saved.isEmpty { list.append(saved) }
        list += candidates(home: home, bundledResources: bundledResources)
        return list.first { isHostRoot($0, fileManager: fileManager) }
    }
}

/// The environment the host runs with when the app starts it. It is the same set `shared/tools/host-real.sh` fixes, for the
/// same reasons (docs/host-real.md): the phone reaches the Mac through our relay, nothing but this Mac can reach port 2308,
/// the host never writes into other tools' configs and never updates itself.
public enum HostEnvironment {
    public static let port = 2308
    public static let defaultWorkerURL = "https://9vibe.cc"

    /// Variables that would move the host's state, change the machine id or its port, or inject code into Node.
    static let removed = ["VIBE9_SIGNALING_DO_URL", "VIBE9_LOCAL_API_PORT", "VIBE9_BROWSER_PROFILES_DIR", "VIBE9_SESSION_ID",
                          "VIBE9_DESKTOP", "MACHINE_ID_SALT", "NODE_OPTIONS", "PORT", "AGENT_DEBUG"]

    /// `captureProgram`: the app's own copy of the remote desktop capture program; without one the host looks in its checkout.
    public static func make(base: [String: String], home: String, workerURL: String = defaultWorkerURL,
                            captureProgram: String? = nil) -> [String: String] {
        var env = base
        for key in removed { env[key] = nil }
        env["HOME"] = home
        env["VIBE9_HOME"] = "\(home)/.9vibe"
        env["VIBE9_TUNNEL"] = "relay"
        env["VIBE9_WORKER_URL"] = workerURL
        env["VIBE9_BIND_HOST"] = "127.0.0.1"
        env["VIBE9_AUTO_INTEGRATIONS"] = "0"
        env["VIBE9_AUTO_UPDATE"] = "0"
        // A source checkout has no built server; `development` makes the CLI run host/index.js directly.
        env["VIBE9_ENV"] = "development"
        env["NO_COLOR"] = "1"
        env["VIBE9_DESKTOP_STREAM"] = captureProgram
        return env
    }

    /// Files that would fill in variables over the choices above: the host reads them at start. Returns the ones that exist.
    public static func overridingEnvFiles(home: String, root: String, fileManager: FileManager = .default) -> [String] {
        ["\(home)/.9vibe/.env", "\(root)/host/.env"].filter { fileManager.fileExists(atPath: $0) }
    }
}
