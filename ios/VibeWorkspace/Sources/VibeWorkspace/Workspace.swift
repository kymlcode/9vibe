import CoreGraphics
import Foundation

/// What a block shows. Each block is one live view of the computer.
public enum BlockKind: Codable, Equatable, Sendable {
    /// A terminal on the computer. `sessionID` is the host's terminal id, nil until one is picked; two blocks never
    /// show the same terminal (each joins it at its own size, and the host's PTY has one size).
    case terminal(sessionID: String?)
    /// The file browser, at a folder (nil: the computer's starting folder).
    case files(path: String?)
    /// The computer's screen. At most one per workspace per computer: the host streams one picture per client.
    case desktop
    /// A forwarded HTTP preview page for a loopback port on the computer (`number` nil until a port is chosen).
    case port(number: Int?, path: String?)
    /// A local workspace note block stored right inside the workspace layout file (works even offline).
    case note(title: String, text: String)

    public var isDesktop: Bool { self == .desktop }
    public var isNote: Bool { if case .note = self { true } else { false } }
    public var terminalSessionID: String? { if case .terminal(let id) = self { id } else { nil } }
}

public struct Block: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public var kind: BlockKind
    /// Which computer this block connects to. `nil` means the workspace's primary computer (keeps Stage 1 files compatible).
    public var computerID: UUID?

    public init(id: UUID = UUID(), kind: BlockKind, computerID: UUID? = nil) {
        self.id = id
        self.kind = kind
        self.computerID = computerID
    }
}

/// One computer's workspace: its blocks, laid out two ways at once. The tiled tree and the floating windows always hold
/// the same blocks, so switching modes keeps everything where it was in that mode.
///
/// Window frames are in unit coordinates (0...1 of the workspace's width and height), so a rotation or a different
/// screen keeps them on screen. Every change goes through a method here, and every method leaves the value valid:
/// each block is exactly once in the tree and once among the windows, at most one desktop, no terminal in two blocks.
public struct Workspace: Equatable, Sendable {
    public enum Mode: String, Codable, Sendable { case tabs, tiled, windows }

    public struct Window: Codable, Equatable, Sendable {
        public let id: UUID
        /// Unit coordinates.
        public var frame: CGRect
        public var minimised: Bool
    }

    /// Ready-made tiled shapes, applied to the blocks in their current order.
    public enum Arrangement: CaseIterable, Sendable {
        /// All side by side.
        case columns
        /// All stacked.
        case rows
        /// The first block on the left, the others stacked on the right.
        case mainAndStack
        /// Rows of two.
        case grid
    }

    /// Version of the saved form. A file written by a newer app (a higher number) is not read.
    public static let formatVersion = 1
    /// Upper bound on open blocks in one workspace.
    public static let maxBlocks = 24
    /// No split gives either side less than this share of its space.
    public static let minRatio = 0.15
    /// Smallest window, unit coordinates, whatever the caller asks for.
    public static let minWindowSize = CGSize(width: 0.15, height: 0.15)
    static let newWindowSize = CGSize(width: 0.7, height: 0.6)

    public private(set) var blocks: [Block]
    public private(set) var tree: SplitNode?
    /// Back to front: the last one is on top.
    public private(set) var windows: [Window]
    public var mode: Mode
    /// A block shown alone, over the whole workspace, in either mode.
    public private(set) var maximised: UUID?
    /// The block that takes touches: a desktop block controls the computer only while focused.
    public private(set) var focused: UUID?

    public init(mode: Mode = .tiled) {
        blocks = []
        tree = nil
        windows = []
        self.mode = mode
    }

    /// A workspace with one block, the way the app opens a computer the first time.
    public static func starting(with kind: BlockKind) -> Workspace {
        var w = Workspace()
        w.add(kind)
        return w
    }

    public func block(_ id: UUID) -> Block? { blocks.first { $0.id == id } }
    public func window(_ id: UUID) -> Window? { windows.first { $0.id == id } }
    public var hasDesktop: Bool { hasDesktop(on: nil) }

    /// Whether the given computer (`nil` = primary computer) already has a remote desktop block in this workspace.
    public func hasDesktop(on computerID: UUID?) -> Bool {
        blocks.contains { $0.kind.isDesktop && $0.computerID == computerID }
    }

    public func canAdd(_ kind: BlockKind, on computerID: UUID? = nil) -> Bool {
        blocks.count < Self.maxBlocks && !(kind.isDesktop && hasDesktop(on: computerID))
    }

    /// Distinct computers represented across all blocks (`nil` resolves to `defaultComputerID`), in order of first appearance.
    public func distinctComputers(default defaultComputerID: UUID) -> [UUID] {
        var result: [UUID] = []
        var seen = Set<UUID>()
        for b in blocks {
            let cid = b.computerID ?? defaultComputerID
            if seen.insert(cid).inserted { result.append(cid) }
        }
        return result
    }

    // MARK: blocks

    /// Adds a block next to `target` (default: the focused block, else the last one) and focuses it. Returns its id, or
    /// nil when refused (too many blocks, or a second desktop on that computer). A terminal already shown in another block
    /// on the same computer is added empty.
    @discardableResult
    public mutating func add(_ kind: BlockKind, on computerID: UUID? = nil, id: UUID = UUID(), beside target: UUID? = nil, edge: DockEdge = .trailing) -> UUID? {
        guard canAdd(kind, on: computerID), block(id) == nil else { return nil }
        var kind = kind
        if let session = kind.terminalSessionID, holder(of: session, on: computerID) != nil { kind = .terminal(sessionID: nil) }
        blocks.append(Block(id: id, kind: kind, computerID: computerID))
        if let tree {
            let anchor = target.flatMap { tree.leaves.contains($0) ? $0 : nil } ?? focused.flatMap { tree.leaves.contains($0) ? $0 : nil } ?? tree.leaves.last!
            self.tree = tree.inserting(id, beside: anchor, edge: edge)
        } else {
            tree = .leaf(id)
        }
        windows.append(Window(id: id, frame: cascadedFrame(), minimised: false))
        maximised = nil                               // the new block must be visible
        focused = id
        return id
    }

    public mutating func remove(_ id: UUID) {
        guard block(id) != nil else { return }
        blocks.removeAll { $0.id == id }
        tree = tree?.removing(id)
        windows.removeAll { $0.id == id }
        if maximised == id { maximised = nil }
        if focused == id { focused = nil }
    }

    /// Removes every block tied to a specific secondary computer (e.g., when that computer is deleted).
    public mutating func removeBlocks(on computerID: UUID) {
        let targets = blocks.filter { $0.computerID == computerID }.map(\.id)
        for id in targets { remove(id) }
    }

    /// Switches which computer a block belongs to. Refused (false) if this is a desktop block and the target computer
    /// already has a desktop block. Switching computers clears any computer-specific terminal session id or folder path.
    @discardableResult
    public mutating func setComputer(_ id: UUID, to computerID: UUID?) -> Bool {
        guard let index = blocks.firstIndex(where: { $0.id == id }) else { return false }
        if blocks[index].computerID == computerID { return true }
        if blocks[index].kind.isDesktop && hasDesktop(on: computerID) { return false }
        blocks[index].computerID = computerID
        switch blocks[index].kind {
        case .terminal: blocks[index].kind = .terminal(sessionID: nil)
        case .files: blocks[index].kind = .files(path: nil)
        case .port: blocks[index].kind = .port(number: nil, path: nil)
        case .desktop, .note: break
        }
        return true
    }

    /// Shows another terminal in a terminal block. Refused (false) when another block on the same computer already shows it.
    @discardableResult
    public mutating func setTerminal(_ id: UUID, sessionID: String?) -> Bool {
        guard let index = blocks.firstIndex(where: { $0.id == id }), case .terminal = blocks[index].kind else { return false }
        if let sessionID, let other = holder(of: sessionID, on: blocks[index].computerID), other != id { return false }
        blocks[index].kind = .terminal(sessionID: sessionID)
        return true
    }

    public mutating func setFilesPath(_ id: UUID, path: String?) {
        guard let index = blocks.firstIndex(where: { $0.id == id }), case .files = blocks[index].kind else { return }
        blocks[index].kind = .files(path: path)
    }

    public mutating func setPort(_ id: UUID, number: Int?, path: String?) {
        guard let index = blocks.firstIndex(where: { $0.id == id }), case .port = blocks[index].kind else { return }
        blocks[index].kind = .port(number: number, path: path)
    }

    public mutating func setNote(_ id: UUID, title: String? = nil, text: String? = nil) {
        guard let index = blocks.firstIndex(where: { $0.id == id }),
              case .note(let curTitle, let curText) = blocks[index].kind else { return }
        blocks[index].kind = .note(title: title ?? curTitle, text: text ?? curText)
    }

    /// The block showing this terminal on the given computer (`nil` = primary computer), if any.
    public func holder(of sessionID: String, on computerID: UUID? = nil) -> UUID? {
        blocks.first { $0.kind.terminalSessionID == sessionID && $0.computerID == computerID }?.id
    }

    // MARK: focus and maximise

    /// Focuses a block; in window mode it also comes to the front.
    public mutating func focus(_ id: UUID?) {
        guard let id else { focused = nil; return }
        guard block(id) != nil else { return }
        focused = id
        if mode == .windows { raise(id) }
    }

    public mutating func toggleMaximised(_ id: UUID) {
        guard block(id) != nil else { return }
        if maximised == id { maximised = nil; return }
        maximised = id
        if let index = windows.firstIndex(where: { $0.id == id }) { windows[index].minimised = false }
        focused = id
    }

    // MARK: tiled

    public mutating func setRatio(_ ratio: Double, at path: [Branch]) {
        tree = tree?.settingRatio(Self.clampRatio(ratio), at: path)
    }

    /// Moves a block to an edge of another one (dragged onto it). Nothing happens when dropped onto itself.
    public mutating func dock(_ id: UUID, onto target: UUID, edge: DockEdge) {
        guard id != target, let tree, tree.leaves.contains(id), tree.leaves.contains(target),
              let rest = tree.removing(id) else { return }
        self.tree = rest.inserting(id, beside: target, edge: edge)
        maximised = nil
    }

    public mutating func arrange(_ arrangement: Arrangement) {
        guard let order = tree?.leaves, !order.isEmpty else { return }
        tree = Self.shape(order, arrangement)
        mode = .tiled
        maximised = nil
    }

    static func shape(_ ids: [UUID], _ arrangement: Arrangement) -> SplitNode {
        func chain(_ ids: ArraySlice<UUID>, _ axis: Axis) -> SplitNode {
            guard ids.count > 1 else { return .leaf(ids.first!) }
            // Equal shares: the first takes 1/n, the rest share the remainder the same way.
            return .split(axis, ratio: 1 / Double(ids.count), first: .leaf(ids.first!), second: chain(ids.dropFirst(), axis))
        }
        switch arrangement {
        case .columns: return chain(ids[...], .horizontal)
        case .rows: return chain(ids[...], .vertical)
        case .mainAndStack:
            guard ids.count > 1 else { return .leaf(ids[0]) }
            return .split(.horizontal, ratio: 0.5, first: .leaf(ids[0]), second: chain(ids.dropFirst(), .vertical))
        case .grid:
            let rows = stride(from: 0, to: ids.count, by: 2).map { chain(ids[$0..<min($0 + 2, ids.count)], .horizontal) }
            func stack(_ rows: ArraySlice<SplitNode>) -> SplitNode {
                guard rows.count > 1 else { return rows.first! }
                return .split(.vertical, ratio: 1 / Double(rows.count), first: rows.first!, second: stack(rows.dropFirst()))
            }
            return stack(rows[...])
        }
    }

    /// Where the blocks go in tiled mode. `stacked` (a phone held upright) puts them one above the other in tree order,
    /// in equal shares, without dividers: side by side would be too narrow for a terminal.
    public func tiledLayout(in rect: CGRect, gap: CGFloat = 6, stacked: Bool = false) -> TiledLayout {
        var layout = TiledLayout()
        if let maximised { layout.frames = [.init(id: maximised, frame: rect)]; return layout }
        guard let tree else { return layout }
        if stacked {
            let ids = tree.leaves
            let h = max(0, rect.height - gap * CGFloat(ids.count - 1)) / CGFloat(ids.count)
            layout.frames = ids.enumerated().map { i, id in
                .init(id: id, frame: CGRect(x: rect.minX, y: rect.minY + CGFloat(i) * (h + gap), width: rect.width, height: h))
            }
            return layout
        }
        tree.layout(in: rect, gap: gap, into: &layout)
        return layout
    }

    /// True when the workspace is in tiled mode arranged as a pure top-to-bottom stack (e.g. `arrange(.rows)`).
    public var isVerticalStack: Bool {
        mode == .tiled && maximised == nil && blocks.count > 1 && (tree?.isAllVertical == true)
    }

    /// Scrollable vertical stack layout: sizes each pane so at most `maxVisiblePerScreen` (default 3) complete panes fit
    /// in one full viewport height, placing any remaining panes sequentially below for vertical scrolling.
    public func stackedScrollLayout(in viewport: CGRect, gap: CGFloat = 6, maxVisiblePerScreen: Int = 3) -> (contentHeight: CGFloat, frames: [TiledLayout.Placement]) {
        let ids = tree?.leaves ?? blocks.map(\.id)
        guard !ids.isEmpty else { return (viewport.height, []) }
        let visibleSlots = min(max(maxVisiblePerScreen, 1), ids.count)
        let slotHeight = max(0, (viewport.height - gap * CGFloat(visibleSlots - 1)) / CGFloat(visibleSlots))
        let frames: [TiledLayout.Placement] = ids.enumerated().map { index, id in
            let y = viewport.minY + CGFloat(index) * (slotHeight + gap)
            return .init(id: id, frame: CGRect(x: viewport.minX, y: y, width: viewport.width, height: slotHeight))
        }
        let contentHeight = viewport.minY * 2 + CGFloat(ids.count) * slotHeight + CGFloat(max(0, ids.count - 1)) * gap
        return (contentHeight, frames)
    }

    /// The single block shown full-screen in `.tabs` mode.
    public var activeTabID: UUID? {
        if let maximised, block(maximised) != nil { return maximised }
        if let focused, block(focused) != nil { return focused }
        return blocks.first?.id
    }

    /// In `.tabs` mode, only the active tab occupies the full workspace area; the top tab strip switches between blocks.
    public func tabLayout(in rect: CGRect) -> [TiledLayout.Placement] {
        guard let id = activeTabID else { return [] }
        return [.init(id: id, frame: rect)]
    }

    /// Blocks that are not on screen right now (inactive tabs, behind a maximised block, or minimised), at the frame they
    /// would have if shown. The app keeps their views alive there, invisible, so a terminal is neither torn down nor resized.
    public func hiddenPlacements(in rect: CGRect, gap: CGFloat = 6, stacked: Bool = false) -> [TiledLayout.Placement] {
        var unhidden = self
        unhidden.maximised = nil
        for i in unhidden.windows.indices { unhidden.windows[i].minimised = false }
        let shown: [TiledLayout.Placement], all: [TiledLayout.Placement]
        switch mode {
        case .tabs:
            shown = tabLayout(in: rect)
            all = blocks.map { .init(id: $0.id, frame: rect) }
        case .tiled:
            shown = tiledLayout(in: rect, gap: gap, stacked: stacked).frames
            all = unhidden.tiledLayout(in: rect, gap: gap, stacked: stacked).frames
        case .windows:
            shown = windowLayout(in: rect)
            all = unhidden.windowLayout(in: rect)
        }
        let visible = Set(shown.map(\.id))
        return all.filter { !visible.contains($0.id) }
    }

    // MARK: windows

    /// The windows on screen, back to front, in the workspace's coordinates. Minimised ones are left out (`minimisedIDs`).
    public func windowLayout(in rect: CGRect) -> [TiledLayout.Placement] {
        if let maximised { return [.init(id: maximised, frame: rect)] }
        return windows.filter { !$0.minimised }.map { w in
            .init(id: w.id, frame: CGRect(x: rect.minX + w.frame.minX * rect.width, y: rect.minY + w.frame.minY * rect.height,
                                          width: w.frame.width * rect.width, height: w.frame.height * rect.height))
        }
    }

    public var minimisedIDs: [UUID] { windows.filter(\.minimised).map(\.id) }

    /// Moves a window so its top-left corner is at `origin` (unit coordinates); it stays wholly inside the workspace.
    public mutating func moveWindow(_ id: UUID, to origin: CGPoint) {
        guard let i = windows.firstIndex(where: { $0.id == id }) else { return }
        var f = windows[i].frame
        f.origin = origin
        windows[i].frame = Self.clampFrame(f, minimum: Self.minWindowSize)
    }

    /// Resizes a window from its bottom-right corner. Never smaller than `minimum` (or `minWindowSize`), never past the edge.
    public mutating func resizeWindow(_ id: UUID, to size: CGSize, minimum: CGSize = .zero) {
        guard let i = windows.firstIndex(where: { $0.id == id }) else { return }
        let floor = CGSize(width: max(minimum.width, Self.minWindowSize.width), height: max(minimum.height, Self.minWindowSize.height))
        var f = windows[i].frame
        let w = Self.finite(size.width, else: f.width), h = Self.finite(size.height, else: f.height)
        f.size = CGSize(width: min(max(w, floor.width), 1 - f.minX), height: min(max(h, floor.height), 1 - f.minY))
        windows[i].frame = Self.clampFrame(f, minimum: floor)
    }

    public mutating func raise(_ id: UUID) {
        guard let i = windows.firstIndex(where: { $0.id == id }) else { return }
        windows.append(windows.remove(at: i))
    }

    public mutating func minimise(_ id: UUID) {
        guard let i = windows.firstIndex(where: { $0.id == id }) else { return }
        windows[i].minimised = true
        if focused == id { focused = nil }
        if maximised == id { maximised = nil }
    }

    public mutating func restore(_ id: UUID) {
        guard let i = windows.firstIndex(where: { $0.id == id }) else { return }
        windows[i].minimised = false
        raise(id)
        focused = id
    }

    private func cascadedFrame() -> CGRect {
        let step = 0.05 * Double(windows.count % 5)
        return Self.clampFrame(CGRect(x: 0.05 + step, y: 0.05 + step, width: Self.newWindowSize.width, height: Self.newWindowSize.height),
                               minimum: Self.minWindowSize)
    }

    // MARK: rules

    static func clampRatio(_ ratio: Double) -> Double {
        guard ratio.isFinite else { return 0.5 }
        return min(max(ratio, minRatio), 1 - minRatio)
    }

    private static func finite(_ value: CGFloat, else fallback: CGFloat) -> CGFloat { value.isFinite ? value : fallback }

    /// A frame of at least `minimum` and at most the whole workspace, wholly inside it.
    static func clampFrame(_ frame: CGRect, minimum: CGSize) -> CGRect {
        let w = min(max(finite(frame.width, else: newWindowSize.width), minimum.width), 1)
        let h = min(max(finite(frame.height, else: newWindowSize.height), minimum.height), 1)
        let x = min(max(finite(frame.minX, else: 0), 0), 1 - w)
        let y = min(max(finite(frame.minY, else: 0), 0), 1 - h)
        return CGRect(x: x, y: y, width: w, height: h)
    }

    private struct SessionKey: Hashable {
        let computerID: UUID?
        let sessionID: String
    }

    /// Brings a value read from disk back within the rules: a damaged or hand-edited file opens as the nearest valid
    /// workspace instead of failing. Repeated ids, a second desktop on the same computer, a terminal in two blocks on
    /// the same computer, and blocks past the limit are dropped or emptied; the tree and windows hold the rest.
    mutating func repair() {
        var seen = Set<UUID>(), sessions = Set<SessionKey>(), desktops = Set<UUID?>(), kept: [Block] = []
        for var b in blocks where kept.count < Self.maxBlocks && seen.insert(b.id).inserted {
            if b.kind.isDesktop { if !desktops.insert(b.computerID).inserted { continue } }
            if let s = b.kind.terminalSessionID, !sessions.insert(SessionKey(computerID: b.computerID, sessionID: s)).inserted {
                b.kind = .terminal(sessionID: nil)
            }
            kept.append(b)
        }
        blocks = kept
        let ids = Set(kept.map(\.id))
        tree = tree?.pruned(keeping: ids)
        for b in kept where !(tree?.leaves.contains(b.id) ?? false) {
            tree = tree.map { $0.inserting(b.id, beside: $0.leaves.last!, edge: .trailing) } ?? .leaf(b.id)
        }
        var seenWindows = Set<UUID>()
        windows = windows.filter { ids.contains($0.id) && seenWindows.insert($0.id).inserted }
            .map { Window(id: $0.id, frame: Self.clampFrame($0.frame, minimum: Self.minWindowSize), minimised: $0.minimised) }
        for b in kept where !seenWindows.contains(b.id) {
            windows.append(Window(id: b.id, frame: cascadedFrame(), minimised: false))
        }
        if let m = maximised, !ids.contains(m) || window(m)?.minimised == true { maximised = nil }
        if let f = focused, !ids.contains(f) { focused = nil }
    }

    /// Used internally by `WorkspaceSync.merge` to assemble a merged layout and restore all invariants via `repair()`.
    mutating func replaceContents(blocks: [Block], tree: SplitNode?, windows: [Window], maximised: UUID?, focused: UUID?) {
        self.blocks = blocks
        self.tree = tree
        self.windows = windows
        self.maximised = maximised
        self.focused = focused
        repair()
    }
}

// MARK: file format

extension Workspace: Codable {
    public enum FormatError: Error, Equatable { case newerVersion(Int) }

    private enum Keys: String, CodingKey { case version, blocks, tree, windows, mode, maximised, focused }

    /// A block of a kind this app does not know (written by a newer version) is skipped instead of failing the whole file.
    private struct LenientBlock: Decodable {
        let block: Block?
        init(from decoder: Decoder) throws { block = try? Block(from: decoder) }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        let version = try c.decode(Int.self, forKey: .version)
        guard version <= Self.formatVersion else { throw FormatError.newerVersion(version) }
        blocks = try c.decode([LenientBlock].self, forKey: .blocks).compactMap(\.block)
        tree = try c.decodeIfPresent(SplitNode.self, forKey: .tree)
        windows = try c.decodeIfPresent([Window].self, forKey: .windows) ?? []
        mode = (try? c.decode(Mode.self, forKey: .mode)) ?? .tiled
        maximised = try c.decodeIfPresent(UUID.self, forKey: .maximised)
        focused = try c.decodeIfPresent(UUID.self, forKey: .focused)
        repair()
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(Self.formatVersion, forKey: .version)
        try c.encode(blocks, forKey: .blocks)
        try c.encodeIfPresent(tree, forKey: .tree)
        try c.encode(windows, forKey: .windows)
        try c.encode(mode, forKey: .mode)
        try c.encodeIfPresent(maximised, forKey: .maximised)
        try c.encodeIfPresent(focused, forKey: .focused)
    }
}
