import Foundation

/// How the workbench window is laid out: which panes are open and how big they are. Saved on every change and read back
/// at launch, so the window comes back as it was left. Unknown, missing or out-of-range values fall back to defaults,
/// so a damaged or older saved copy never breaks the window.
public struct WorkbenchLayout: Codable, Equatable, Sendable {
    public static let sidebarWidthRange: ClosedRange<Double> = 230...420
    public static let inspectorWidthRange: ClosedRange<Double> = 360...1100
    public static let splitRatioRange: ClosedRange<Double> = 0.22...0.78
    /// The terminal under the conversation, as a share of the center column's height.
    public static let terminalShareRange: ClosedRange<Double> = 0.15...0.8
    /// How many sessions keep their terminal-open flag; the oldest drop off first.
    public static let maxOpenTerminals = 64

    public var sidebarVisible = true
    public var sidebarWidth = 286.0
    public var inspectorVisible = false
    public var inspectorWidth = 560.0
    public var inspectorMaximized = false
    /// Raw names of the open right-panel tabs, in order.
    public var inspectorTabs: [String] = []
    public var activeInspectorTab: String?
    public var dualFilesSplit = false
    public var dualSplitRatio = 0.5
    /// The sessions (terminal ids) whose terminal under the conversation is open, oldest first. Each session has its
    /// own; a session not listed shows none.
    public var terminalOpenSessions: [String] = []
    public var terminalShare = 0.35

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = WorkbenchLayout()
        sidebarVisible = (try? c.decodeIfPresent(Bool.self, forKey: .sidebarVisible)) ?? d.sidebarVisible
        sidebarWidth = (try? c.decodeIfPresent(Double.self, forKey: .sidebarWidth)) ?? d.sidebarWidth
        inspectorVisible = (try? c.decodeIfPresent(Bool.self, forKey: .inspectorVisible)) ?? d.inspectorVisible
        inspectorWidth = (try? c.decodeIfPresent(Double.self, forKey: .inspectorWidth)) ?? d.inspectorWidth
        inspectorMaximized = (try? c.decodeIfPresent(Bool.self, forKey: .inspectorMaximized)) ?? d.inspectorMaximized
        inspectorTabs = (try? c.decodeIfPresent([String].self, forKey: .inspectorTabs)) ?? d.inspectorTabs
        activeInspectorTab = (try? c.decodeIfPresent(String.self, forKey: .activeInspectorTab)) ?? nil
        dualFilesSplit = (try? c.decodeIfPresent(Bool.self, forKey: .dualFilesSplit)) ?? d.dualFilesSplit
        dualSplitRatio = (try? c.decodeIfPresent(Double.self, forKey: .dualSplitRatio)) ?? d.dualSplitRatio
        terminalOpenSessions = (try? c.decodeIfPresent([String].self, forKey: .terminalOpenSessions)) ?? d.terminalOpenSessions
        terminalShare = (try? c.decodeIfPresent(Double.self, forKey: .terminalShare)) ?? d.terminalShare
    }

    /// The same layout with sizes inside their ranges and tabs limited to `knownTabs` (no repeats). The active tab must
    /// be one of the open ones; a maximized panel needs a visible panel.
    public func sanitized(knownTabs: Set<String>) -> WorkbenchLayout {
        var out = self
        out.sidebarWidth = Self.clamp(sidebarWidth, Self.sidebarWidthRange, default: WorkbenchLayout().sidebarWidth)
        out.inspectorWidth = Self.clamp(inspectorWidth, Self.inspectorWidthRange, default: WorkbenchLayout().inspectorWidth)
        out.dualSplitRatio = Self.clamp(dualSplitRatio, Self.splitRatioRange, default: WorkbenchLayout().dualSplitRatio)
        out.terminalShare = Self.clamp(terminalShare, Self.terminalShareRange, default: WorkbenchLayout().terminalShare)
        var seen = Set<String>()
        out.inspectorTabs = inspectorTabs.filter { knownTabs.contains($0) && seen.insert($0).inserted }
        if let active = activeInspectorTab, !out.inspectorTabs.contains(active) { out.activeInspectorTab = nil }
        if !out.inspectorVisible { out.inspectorMaximized = false }
        out.terminalOpenSessions = Self.openTerminals(terminalOpenSessions)
        return out
    }

    /// `ids` without empty or repeated entries (the later one counts), at most `maxOpenTerminals`, newest kept.
    public static func openTerminals(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        let unique = ids.reversed().filter { !$0.isEmpty && seen.insert($0).inserted }
        return Array(unique.prefix(maxOpenTerminals).reversed())
    }

    private static func clamp(_ value: Double, _ range: ClosedRange<Double>, default fallback: Double) -> Double {
        guard value.isFinite else { return fallback }
        return min(range.upperBound, max(range.lowerBound, value))
    }
}

/// Reads and writes the layout in `UserDefaults` under one key, as JSON.
public struct WorkbenchLayoutStore: Sendable {
    public static let defaultKey = "workbench.layout.v1"
    private let key: String
    private let suiteName: String?

    public init(key: String = defaultKey, suiteName: String? = nil) {
        self.key = key
        self.suiteName = suiteName
    }

    private var defaults: UserDefaults { suiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard }

    public func load(knownTabs: Set<String>) -> WorkbenchLayout {
        guard let data = defaults.data(forKey: key),
              let layout = try? JSONDecoder().decode(WorkbenchLayout.self, from: data) else { return WorkbenchLayout() }
        return layout.sanitized(knownTabs: knownTabs)
    }

    public func save(_ layout: WorkbenchLayout) {
        guard let data = try? JSONEncoder().encode(layout) else { return }
        defaults.set(data, forKey: key)
    }
}
