import Foundation
import SQLite3

/// Discovers the real models configured in or observed by each locally installed agent CLI on this Mac
/// (`~/.claude/settings.json`, `~/.codex/config.toml` + `model_catalog_json` + `models_cache.json`,
/// `~/.gemini/antigravity*`, `~/.local/share/opencode`, `~/.cursor`, `~/.gemini`, `~/.kimi-code`, `~/.grok`).
/// Never reads or exposes API keys or auth tokens.
public enum CLIModelDiscovery {
    public struct Catalog: Equatable, Sendable {
        public let agent: AgentKind
        public let models: [AgentKind.ModelOption]
        public let activeDefaultID: String?
        public let sourceSummary: String

        public init(agent: AgentKind, models: [AgentKind.ModelOption], activeDefaultID: String?, sourceSummary: String) {
            self.agent = agent
            self.models = models
            self.activeDefaultID = activeDefaultID
            self.sourceSummary = sourceSummary
        }
    }

    /// Discovers models for `agent` from local CLI config/cache/transcript directories under `homeDirectory`.
    public static func discover(
        for agent: AgentKind,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        observedSessionModel: String? = nil
    ) -> Catalog {
        var discovered: [AgentKind.ModelOption] = []
        var seen = Set<String>()
        var activeDefault: String? = nil
        var sources: [String] = []

        func appendOption(id: String, displayName: String? = nil, badge: String? = nil, switchCommand: String? = nil) {
            let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed != "<synthetic>", trimmed != "synthetic" else { return }
            let key = trimmed.lowercased()
            if seen.contains(key) { return }
            seen.insert(key)
            let label = Self.prettyModelName(displayName ?? trimmed)
            let cmd = switchCommand ?? Self.defaultSwitchCommand(for: agent, modelID: trimmed)
            discovered.append(AgentKind.ModelOption(id: trimmed, displayName: label, badge: badge, switchCommand: cmd))
        }

        if let observed = observedSessionModel?.trimmingCharacters(in: .whitespacesAndNewlines), !observed.isEmpty {
            appendOption(id: observed, badge: "Active")
            activeDefault = observed
        }

        switch agent.id {
        case "claude":
            let r = discoverClaude(home: homeDirectory)
            if activeDefault == nil { activeDefault = r.activeDefault }
            for item in r.models {
                appendOption(id: item.id, displayName: item.displayName, badge: item.badge, switchCommand: item.switchCommand)
            }
            sources.append(contentsOf: r.sources)

        case "codex":
            let r = discoverCodex(home: homeDirectory)
            if activeDefault == nil { activeDefault = r.activeDefault }
            for item in r.models {
                appendOption(id: item.id, displayName: item.displayName, badge: item.badge, switchCommand: item.switchCommand)
            }
            sources.append(contentsOf: r.sources)

        case "antigravity":
            let r = discoverAntigravity(home: homeDirectory)
            if activeDefault == nil { activeDefault = r.activeDefault }
            for item in r.models {
                appendOption(id: item.id, displayName: item.displayName, badge: item.badge, switchCommand: item.switchCommand)
            }
            sources.append(contentsOf: r.sources)

        case "opencode":
            let r = discoverOpenCode(home: homeDirectory)
            if activeDefault == nil { activeDefault = r.activeDefault }
            for item in r.models {
                appendOption(id: item.id, displayName: item.displayName, badge: item.badge, switchCommand: item.switchCommand)
            }
            sources.append(contentsOf: r.sources)

        case "cursor":
            let r = discoverCursor(home: homeDirectory)
            if activeDefault == nil { activeDefault = r.activeDefault }
            for item in r.models {
                appendOption(id: item.id, displayName: item.displayName, badge: item.badge, switchCommand: item.switchCommand)
            }
            sources.append(contentsOf: r.sources)

        case "gemini":
            let r = discoverGemini(home: homeDirectory)
            if activeDefault == nil { activeDefault = r.activeDefault }
            for item in r.models {
                appendOption(id: item.id, displayName: item.displayName, badge: item.badge, switchCommand: item.switchCommand)
            }
            sources.append(contentsOf: r.sources)

        case "kimi":
            let r = discoverKimi(home: homeDirectory)
            if activeDefault == nil { activeDefault = r.activeDefault }
            for item in r.models {
                appendOption(id: item.id, displayName: item.displayName, badge: item.badge, switchCommand: item.switchCommand)
            }
            sources.append(contentsOf: r.sources)

        case "grok":
            let r = discoverGrok(home: homeDirectory)
            if activeDefault == nil { activeDefault = r.activeDefault }
            for item in r.models {
                appendOption(id: item.id, displayName: item.displayName, badge: item.badge, switchCommand: item.switchCommand)
            }
            sources.append(contentsOf: r.sources)

        default:
            break
        }

        // Only fall back to static agent catalog when nothing was discovered locally.
        if discovered.isEmpty {
            for fallback in agent.models {
                appendOption(id: fallback.id, displayName: fallback.displayName, badge: fallback.badge, switchCommand: fallback.switchCommand)
            }
            if sources.isEmpty && !discovered.isEmpty {
                sources.append("defaults")
            }
        }

        if activeDefault == nil {
            activeDefault = discovered.first?.id
        }

        return Catalog(
            agent: agent,
            models: discovered,
            activeDefaultID: activeDefault,
            sourceSummary: sources.isEmpty ? "CLI" : sources.joined(separator: " + ")
        )
    }

    // MARK: - Per-CLI discovery

    private struct PartialResult {
        var models: [AgentKind.ModelOption] = []
        var activeDefault: String? = nil
        var sources: [String] = []
    }

    private static func discoverClaude(home: URL) -> PartialResult {
        var result = PartialResult()
        let claudeDir = home.appendingPathComponent(".claude")
        let settingsFiles = [
            claudeDir.appendingPathComponent("settings.local.json"),
            claudeDir.appendingPathComponent("settings.json"),
        ]

        var envMap: [String: String] = [:]
        var configuredModel: String? = nil
        var sawSettings = false

        for file in settingsFiles {
            guard let data = try? Data(contentsOf: file),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            sawSettings = true
            if configuredModel == nil, let m = json["model"] as? String, !m.isEmpty {
                configuredModel = m
            }
            if let env = json["env"] as? [String: Any] {
                for (k, v) in env {
                    if let s = v as? String, !s.isEmpty, envMap[k] == nil {
                        // Only copy model-related keys (never tokens/secrets).
                        if k.contains("MODEL") {
                            envMap[k] = s
                        }
                    }
                }
            }
        }

        if sawSettings {
            result.sources.append("~/.claude/settings.json")
        }

        let primary = configuredModel ?? envMap["ANTHROPIC_MODEL"]
        if let primary, !primary.isEmpty {
            result.activeDefault = primary
            result.models.append(AgentKind.ModelOption(
                id: primary,
                displayName: prettyModelName(primary),
                badge: "Default",
                switchCommand: "/model \(primary)"
            ))
        }

        let slotKeys: [(idKey: String, nameKey: String, badge: String)] = [
            ("ANTHROPIC_DEFAULT_OPUS_MODEL", "ANTHROPIC_DEFAULT_OPUS_MODEL_NAME", "Opus"),
            ("ANTHROPIC_DEFAULT_SONNET_MODEL", "ANTHROPIC_DEFAULT_SONNET_MODEL_NAME", "Sonnet"),
            ("ANTHROPIC_DEFAULT_HAIKU_MODEL", "ANTHROPIC_DEFAULT_HAIKU_MODEL_NAME", "Haiku"),
            ("ANTHROPIC_DEFAULT_FABLE_MODEL", "ANTHROPIC_DEFAULT_FABLE_MODEL_NAME", "Fable"),
            ("CLAUDE_CODE_SUBAGENT_MODEL", "", "Subagent"),
        ]
        for slot in slotKeys {
            guard let id = envMap[slot.idKey], !id.isEmpty else { continue }
            let name = envMap[slot.nameKey].flatMap { $0.isEmpty ? nil : $0 } ?? id
            result.models.append(AgentKind.ModelOption(
                id: id,
                displayName: prettyModelName(name),
                badge: slot.badge,
                switchCommand: "/model \(id)"
            ))
        }

        // Also include models observed in ~/.claude/stats-cache.json
        let statsURL = claudeDir.appendingPathComponent("stats-cache.json")
        if let data = try? Data(contentsOf: statsURL),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let usage = json["modelUsage"] as? [String: Any] {
            var added = false
            for modelID in usage.keys.sorted() where !modelID.isEmpty && modelID != "<synthetic>" {
                result.models.append(AgentKind.ModelOption(
                    id: modelID,
                    displayName: prettyModelName(modelID),
                    badge: "Recent",
                    switchCommand: "/model \(modelID)"
                ))
                added = true
            }
            if added { result.sources.append("stats-cache") }
        }

        // Scan most recent Claude transcripts for any newly used models not yet listed.
        let projectsDir = claudeDir.appendingPathComponent("projects")
        let recentModels = scanRecentJSONLModels(in: projectsDir, maxFiles: 12, extract: extractClaudeModelFromLine)
        for m in recentModels {
            result.models.append(AgentKind.ModelOption(
                id: m,
                displayName: prettyModelName(m),
                badge: "History",
                switchCommand: "/model \(m)"
            ))
        }

        // If user has standard Anthropic (no custom ANTHROPIC_DEFAULT_* env vars), also offer T3 manifest / standard aliases.
        if result.models.isEmpty {
            let manifest = readT3ManifestModels(home: home, driverKey: "claudeAgent")
            for m in manifest {
                result.models.append(AgentKind.ModelOption(id: m.slug, displayName: m.name, badge: nil, switchCommand: "/model \(m.slug)"))
            }
            if !manifest.isEmpty { result.sources.append("manifest") }
        }

        return result
    }

    private static func discoverCodex(home: URL) -> PartialResult {
        var result = PartialResult()
        let codexDir = home.appendingPathComponent(".codex")
        let configURL = codexDir.appendingPathComponent("config.toml")

        var configuredModel: String? = nil
        var customCatalogPath: String? = nil
        var providerName: String? = nil

        if let text = try? String(contentsOf: configURL, encoding: .utf8) {
            result.sources.append("~/.codex/config.toml")
            for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
                let line = rawLine.trimmingCharacters(in: .whitespaces)
                if line.hasPrefix("#") || line.isEmpty { continue }
                if line.hasPrefix("[") { break } // stop after top-level keys
                if let val = parseTomlStringValue(line, key: "model") {
                    configuredModel = val
                } else if let val = parseTomlStringValue(line, key: "model_catalog_json") {
                    customCatalogPath = val
                } else if let val = parseTomlStringValue(line, key: "model_provider") {
                    providerName = val
                }
            }
        }

        if let configuredModel, !configuredModel.isEmpty {
            result.activeDefault = configuredModel
        }

        // 1. Custom model_catalog_json (e.g. cc-switch-model-catalog.json) — highest priority when active.
        if let catalogPath = customCatalogPath {
            let expanded = (catalogPath as NSString).expandingTildeInPath
            let url = URL(fileURLWithPath: expanded)
            let entries = readCodexCatalogFile(url)
            if !entries.isEmpty {
                result.sources.append(url.lastPathComponent)
                for entry in entries {
                    let badge = entry.slug == configuredModel ? "Default" : (providerName?.capitalized)
                    result.models.append(AgentKind.ModelOption(
                        id: entry.slug,
                        displayName: entry.name,
                        badge: badge,
                        switchCommand: "/model \(entry.slug)"
                    ))
                }
            }
        }

        // Ensure configuredModel is present even if not in catalog.
        if let configuredModel, !configuredModel.isEmpty,
           !result.models.contains(where: { $0.id.caseInsensitiveCompare(configuredModel) == .orderedSame }) {
            result.models.insert(AgentKind.ModelOption(
                id: configuredModel,
                displayName: prettyModelName(configuredModel),
                badge: "Default",
                switchCommand: "/model \(configuredModel)"
            ), at: 0)
        }

        // 2. ~/.codex/models_cache.json (Codex CLI's live synced OpenAI model cache).
        let cacheURL = codexDir.appendingPathComponent("models_cache.json")
        let cachedEntries = readCodexCatalogFile(cacheURL)
        if !cachedEntries.isEmpty {
            result.sources.append("models_cache.json")
            for entry in cachedEntries {
                let badge = entry.slug == configuredModel ? "Default" : nil
                result.models.append(AgentKind.ModelOption(
                    id: entry.slug,
                    displayName: entry.name,
                    badge: badge,
                    switchCommand: "/model \(entry.slug)"
                ))
            }
        }

        // 3. Recently used models in ~/.codex/sessions/**/*.jsonl
        let sessionsDir = codexDir.appendingPathComponent("sessions")
        let recent = scanRecentJSONLModels(in: sessionsDir, maxFiles: 10, extract: extractCodexModelFromLine)
        for m in recent {
            result.models.append(AgentKind.ModelOption(
                id: m,
                displayName: prettyModelName(m),
                badge: "History",
                switchCommand: "/model \(m)"
            ))
        }

        return result
    }

    private static func discoverAntigravity(home: URL) -> PartialResult {
        var result = PartialResult()
        // Read T3 manifest for antigravity if present
        let manifest = readT3ManifestModels(home: home, driverKey: "antigravity")
        if !manifest.isEmpty {
            result.sources.append("manifest")
            for m in manifest {
                result.models.append(AgentKind.ModelOption(id: m.slug, displayName: m.name, badge: nil, switchCommand: "/model \(m.slug)"))
            }
        }
        // Also collect models observed in local Antigravity conversation SQLite DBs
        let observed = UsageEngine.recentAntigravityModels(homeDirectory: home, limit: 12)
        if !observed.isEmpty {
            result.sources.append("antigravity-cli")
            for m in observed {
                result.models.append(AgentKind.ModelOption(id: m, displayName: prettyModelName(m), badge: "Recent", switchCommand: "/model \(m)"))
            }
        }
        return result
    }

    private static func discoverOpenCode(home: URL) -> PartialResult {
        var result = PartialResult()
        let configPaths = [
            home.appendingPathComponent(".config/opencode/opencode.json"),
            home.appendingPathComponent(".opencode/config.json"),
        ]
        for url in configPaths {
            guard let data = try? Data(contentsOf: url),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            result.sources.append(url.lastPathComponent)
            if let model = json["model"] as? String, !model.isEmpty {
                result.activeDefault = model
                result.models.append(AgentKind.ModelOption(id: model, displayName: prettyModelName(model), badge: "Default", switchCommand: "/models"))
            }
            if let providers = json["provider"] as? [String: Any] {
                for (pid, raw) in providers {
                    guard let obj = raw as? [String: Any], let models = obj["models"] as? [String: Any] else { continue }
                    for (mid, mraw) in models {
                        let mobj = mraw as? [String: Any]
                        let name = (mobj?["name"] as? String) ?? mid
                        let full = mid.contains("/") ? mid : "\(pid)/\(mid)"
                        result.models.append(AgentKind.ModelOption(id: full, displayName: prettyModelName(name), badge: pid, switchCommand: "/models"))
                    }
                }
            }
        }
        // Also inspect recent OpenCode message JSONs
        let msgDir = home.appendingPathComponent(".local/share/opencode/storage/message")
        if let enumerator = FileManager.default.enumerator(at: msgDir, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]) {
            var jsonFiles: [(URL, Date)] = []
            for case let url as URL in enumerator where url.pathExtension == "json" {
                let mtime = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                jsonFiles.append((url, mtime))
                if jsonFiles.count >= 120 { break }
            }
            jsonFiles.sort { $0.1 > $1.1 }
            var foundAny = false
            for (url, _) in jsonFiles.prefix(30) {
                guard let data = try? Data(contentsOf: url),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                let modelID = (obj["modelID"] as? String)
                    ?? ((obj["model"] as? [String: Any])?["modelID"] as? String)
                    ?? ((obj["model"] as? [String: Any])?["id"] as? String)
                if let modelID, !modelID.isEmpty {
                    result.models.append(AgentKind.ModelOption(id: modelID, displayName: prettyModelName(modelID), badge: "Recent", switchCommand: "/models"))
                    foundAny = true
                }
            }
            if foundAny { result.sources.append("opencode history") }
        }
        return result
    }

    private static func discoverCursor(home: URL) -> PartialResult {
        var result = PartialResult()
        let stateURL = home.appendingPathComponent(".cursor/agent-cli-state.json")
        if let data = try? Data(contentsOf: stateURL),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            for key in ["model", "selectedModel", "defaultModel"] {
                if let m = json[key] as? String, !m.isEmpty {
                    result.activeDefault = m
                    result.models.append(AgentKind.ModelOption(id: m, displayName: prettyModelName(m), badge: "Default", switchCommand: "/model \(m)"))
                    result.sources.append("cli-state")
                }
            }
        }
        let manifest = readT3ManifestModels(home: home, driverKey: "cursor")
        if !manifest.isEmpty {
            result.sources.append("manifest")
            for m in manifest {
                result.models.append(AgentKind.ModelOption(id: m.slug, displayName: m.name, badge: nil, switchCommand: "/model \(m.slug)"))
            }
        }
        return result
    }

    private static func discoverGemini(home: URL) -> PartialResult {
        var result = PartialResult()
        let settingsURL = home.appendingPathComponent(".gemini/settings.json")
        if let data = try? Data(contentsOf: settingsURL),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let m = (json["model"] as? String) ?? ((json["model"] as? [String: Any])?["name"] as? String), !m.isEmpty {
                result.activeDefault = m
                result.models.append(AgentKind.ModelOption(id: m, displayName: prettyModelName(m), badge: "Default", switchCommand: "/model \(m)"))
                result.sources.append("~/.gemini/settings.json")
            }
        }
        return result
    }

    private static func discoverKimi(home: URL) -> PartialResult {
        var result = PartialResult()
        let configURL = home.appendingPathComponent(".kimi-code/config.toml")
        if let text = try? String(contentsOf: configURL, encoding: .utf8) {
            for rawLine in text.split(separator: "\n") {
                if let val = parseTomlStringValue(String(rawLine), key: "default_model") ?? parseTomlStringValue(String(rawLine), key: "model") {
                    result.activeDefault = val
                    result.models.append(AgentKind.ModelOption(id: val, displayName: prettyModelName(val), badge: "Default", switchCommand: "/model \(val)"))
                    result.sources.append("~/.kimi-code/config.toml")
                }
            }
        }
        return result
    }

    private static func discoverGrok(home: URL) -> PartialResult {
        var result = PartialResult()
        let configURL = home.appendingPathComponent(".grok/config.toml")
        if let text = try? String(contentsOf: configURL, encoding: .utf8) {
            for rawLine in text.split(separator: "\n") {
                if let val = parseTomlStringValue(String(rawLine), key: "model") {
                    result.activeDefault = val
                    result.models.append(AgentKind.ModelOption(id: val, displayName: prettyModelName(val), badge: "Default", switchCommand: "/model \(val)"))
                    result.sources.append("~/.grok/config.toml")
                }
            }
        }
        let manifest = readT3ManifestModels(home: home, driverKey: "grok")
        if !manifest.isEmpty {
            result.sources.append("manifest")
            for m in manifest {
                result.models.append(AgentKind.ModelOption(id: m.slug, displayName: m.name, badge: nil, switchCommand: "/model \(m.slug)"))
            }
        }
        return result
    }

    // MARK: - Helpers

    private static func readCodexCatalogFile(_ url: URL) -> [(slug: String, name: String)] {
        guard let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) else { return [] }
        let items: [[String: Any]]
        if let dict = json as? [String: Any], let models = dict["models"] as? [[String: Any]] {
            items = models
        } else if let array = json as? [[String: Any]] {
            items = array
        } else {
            return []
        }
        var out: [(String, String)] = []
        for item in items {
            if let vis = item["visibility"] as? String, vis.lowercased() == "hide" { continue }
            guard let slug = (item["slug"] as? String) ?? (item["id"] as? String), !slug.isEmpty else { continue }
            let name = (item["display_name"] as? String) ?? (item["name"] as? String) ?? slug
            out.append((slug, prettyModelName(name)))
        }
        return out
    }

    private static func readT3ManifestModels(home: URL, driverKey: String) -> [(slug: String, name: String)] {
        let url = home.appendingPathComponent(".t3/userdata/model-manifest.json")
        guard let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        let root = (json["manifest"] as? [String: Any]) ?? json
        let providers = (root["providers"] as? [String: Any]) ?? root
        guard let entry = providers[driverKey] else { return [] }
        let rawList: [[String: Any]]
        if let arr = entry as? [[String: Any]] {
            rawList = arr
        } else if let dict = entry as? [String: Any], let arr = dict["models"] as? [[String: Any]] {
            rawList = arr
        } else {
            return []
        }
        return rawList.compactMap { item in
            guard let slug = (item["slug"] as? String) ?? (item["id"] as? String), !slug.isEmpty else { return nil }
            let name = (item["name"] as? String) ?? (item["displayName"] as? String) ?? prettyModelName(slug)
            return (slug, name)
        }
    }

    private static func scanRecentJSONLModels(
        in directory: URL,
        maxFiles: Int,
        extract: (String) -> String?
    ) -> [String] {
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        var files: [(URL, Date)] = []
        for case let url as URL in enumerator where url.pathExtension == "jsonl" {
            let vals = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
            guard vals?.isRegularFile == true else { continue }
            files.append((url, vals?.contentModificationDate ?? .distantPast))
        }
        files.sort { $0.1 > $1.1 }

        var found: [String] = []
        var seen = Set<String>()
        for (url, _) in files.prefix(maxFiles) {
            guard let handle = try? FileHandle(forReadingFrom: url) else { continue }
            defer { try? handle.close() }
            // Read up to first 64 KB + last 64 KB to discover models quickly without loading multi-MB logs.
            let headData = (try? handle.read(upToCount: 65_536)) ?? Data()
            if let text = String(data: headData, encoding: .utf8) {
                for line in text.split(separator: "\n") {
                    if let m = extract(String(line)), !m.isEmpty, seen.insert(m.lowercased()).inserted {
                        found.append(m)
                    }
                }
            }
        }
        return found
    }

    private static func extractClaudeModelFromLine(_ line: String) -> String? {
        guard line.contains("\"model\"") else { return nil }
        guard let data = line.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let msg = obj["message"] as? [String: Any],
              let model = msg["model"] as? String,
              !model.isEmpty, model != "<synthetic>" else { return nil }
        return model
    }

    private static func extractCodexModelFromLine(_ line: String) -> String? {
        guard line.contains("\"turn_context\"") else { return nil }
        guard let data = line.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let payload = obj["payload"] as? [String: Any],
              let model = payload["model"] as? String,
              !model.isEmpty else { return nil }
        return model
    }

    static func parseTomlStringValue(_ line: String, key: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix(key) else { return nil }
        let afterKey = trimmed.dropFirst(key.count).trimmingCharacters(in: .whitespaces)
        guard afterKey.hasPrefix("=") else { return nil }
        let rhs = afterKey.dropFirst().trimmingCharacters(in: .whitespaces)
        guard rhs.hasPrefix("\"") || rhs.hasPrefix("'") else { return nil }
        let quote = rhs.first!
        let rest = rhs.dropFirst()
        guard let endIdx = rest.firstIndex(of: quote) else { return nil }
        return String(rest[..<endIdx])
    }

    public static func defaultSwitchCommand(for agent: AgentKind, modelID: String) -> String {
        switch agent.id {
        case "opencode": return "/models"
        default: return "/model \(modelID)"
        }
    }

    /// Formats a raw CLI model slug like `anthropic/claude-sonnet-5.5[1M]` into a clean readable name while keeping context suffix.
    public static func prettyModelName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return raw }
        // Strip leading vendor prefix like `anthropic/` for display only (model.id keeps full exact slug).
        let bare: String
        if let slash = trimmed.lastIndex(of: "/") {
            bare = String(trimmed[trimmed.index(after: slash)...])
        } else {
            bare = trimmed
        }
        // Extract optional `[1M]` suffix before checking whether the base name is already human-cased.
        var main = bare
        var suffix = ""
        if let open = bare.firstIndex(of: "[") {
            main = String(bare[..<open])
            suffix = " " + String(bare[open...])
        }
        // Preserve already-cased display names (like "GPT-5.5" or "DeepSeek V4 Flash").
        if main.contains(" ") || main.range(of: "[A-Z]", options: .regularExpression) != nil {
            return main + suffix
        }
        let parts = main.split(separator: "-")
        guard !parts.isEmpty else { return bare }
        var words: [String] = []
        var i = 0
        while i < parts.count {
            let p = String(parts[i])
            if p == "gpt" {
                words.append("GPT")
            } else if p == "claude" {
                words.append("Claude")
            } else if p == "gemini" {
                words.append("Gemini")
            } else if p == "deepseek" {
                words.append("DeepSeek")
            } else if p == "grok" {
                words.append("Grok")
            } else if p == "kimi" {
                words.append("Kimi")
            } else if i + 1 < parts.count,
                      p.allSatisfy(\.isNumber),
                      parts[i + 1].allSatisfy(\.isNumber),
                      parts[i + 1].count <= 2 {
                // Join version pairs like `5` + `5` -> `5.5`
                words.append("\(p).\(parts[i + 1])")
                i += 1
            } else {
                words.append(p.prefix(1).uppercased() + p.dropFirst())
            }
            i += 1
        }
        return words.joined(separator: " ") + suffix
    }
}
