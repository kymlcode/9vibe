import CoreGraphics
import Foundation

/// Which way a split divides its space.
public enum Axis: String, Codable, Sendable {
    /// Side by side: the first child on the left.
    case horizontal
    /// Stacked: the first child on top.
    case vertical
}

/// The side of a block another block is docked against.
public enum DockEdge: String, Codable, CaseIterable, Sendable {
    case leading, trailing, top, bottom

    var axis: Axis { self == .leading || self == .trailing ? .horizontal : .vertical }
    /// The docked block becomes the first child (left or top).
    var placesFirst: Bool { self == .leading || self == .top }
}

/// One step down a split tree: into the first (left/top) or the second (right/bottom) child.
public enum Branch: Int, Sendable { case first = 0, second = 1 }

/// The tiled layout: a binary tree whose leaves are blocks. Each split gives `ratio` of its space to the first child.
public indirect enum SplitNode: Equatable, Sendable {
    case leaf(UUID)
    case split(Axis, ratio: Double, first: SplitNode, second: SplitNode)

    /// Blocks in reading order (left to right, top to bottom within each split).
    public var leaves: [UUID] {
        switch self {
        case .leaf(let id): [id]
        case .split(_, _, let first, let second): first.leaves + second.leaves
        }
    }

    /// True when every split in this subtree is `.vertical` (a pure top-to-bottom stack).
    public var isAllVertical: Bool {
        switch self {
        case .leaf: true
        case .split(let axis, _, let first, let second):
            axis == .vertical && first.isAllVertical && second.isAllVertical
        }
    }

    /// The tree without `id`; its sibling takes the parent's place. Nil when `id` was the only block.
    func removing(_ id: UUID) -> SplitNode? {
        switch self {
        case .leaf(let leaf):
            return leaf == id ? nil : self
        case .split(let axis, let ratio, let first, let second):
            let a = first.removing(id), b = second.removing(id)
            switch (a, b) {
            case (nil, nil): return nil
            case (let a?, nil): return a
            case (nil, let b?): return b
            case (let a?, let b?): return .split(axis, ratio: ratio, first: a, second: b)
            }
        }
    }

    /// The tree with `target`'s leaf split in half, `id` on the given edge of it. Unchanged when `target` is not a leaf here.
    func inserting(_ id: UUID, beside target: UUID, edge: DockEdge) -> SplitNode {
        switch self {
        case .leaf(let leaf):
            guard leaf == target else { return self }
            let new = SplitNode.leaf(id)
            return edge.placesFirst ? .split(edge.axis, ratio: 0.5, first: new, second: self)
                                    : .split(edge.axis, ratio: 0.5, first: self, second: new)
        case .split(let axis, let ratio, let first, let second):
            return .split(axis, ratio: ratio, first: first.inserting(id, beside: target, edge: edge),
                          second: second.inserting(id, beside: target, edge: edge))
        }
    }

    /// The split at `path` with a new ratio. Unchanged when the path does not lead to a split.
    func settingRatio(_ ratio: Double, at path: [Branch]) -> SplitNode {
        guard case .split(let axis, let old, let first, let second) = self else { return self }
        guard let step = path.first else { return .split(axis, ratio: ratio, first: first, second: second) }
        let rest = Array(path.dropFirst())
        return step == .first ? .split(axis, ratio: old, first: first.settingRatio(ratio, at: rest), second: second)
                              : .split(axis, ratio: old, first: first, second: second.settingRatio(ratio, at: rest))
    }

    /// The same shape with every leaf id replaced through `map`.
    func mapLeaves(_ map: (UUID) -> UUID) -> SplitNode {
        switch self {
        case .leaf(let id): .leaf(map(id))
        case .split(let axis, let ratio, let first, let second):
            .split(axis, ratio: ratio, first: first.mapLeaves(map), second: second.mapLeaves(map))
        }
    }

    /// The same tree with leaves not in `keep`, and every repeat of a leaf, removed; nil when nothing is left.
    func pruned(keeping keep: Set<UUID>) -> SplitNode? {
        var seen = Set<UUID>()
        func walk(_ node: SplitNode) -> SplitNode? {
            switch node {
            case .leaf(let id):
                guard keep.contains(id), seen.insert(id).inserted else { return nil }
                return node
            case .split(let axis, let ratio, let first, let second):
                let a = walk(first), b = walk(second)
                switch (a, b) {
                case (nil, nil): return nil
                case (let a?, nil): return a
                case (nil, let b?): return b
                case (let a?, let b?): return .split(axis, ratio: Workspace.clampRatio(ratio), first: a, second: b)
                }
            }
        }
        return walk(self)
    }

    // MARK: geometry

    func layout(in rect: CGRect, gap: CGFloat, path: [Branch] = [], into layout: inout TiledLayout) {
        switch self {
        case .leaf(let id):
            layout.frames.append(.init(id: id, frame: rect))
        case .split(let axis, let ratio, let first, let second):
            let r = CGFloat(ratio)
            let a: CGRect, b: CGRect, line: CGRect
            switch axis {
            case .horizontal:
                let w = max(0, rect.width - gap) * r
                a = CGRect(x: rect.minX, y: rect.minY, width: w, height: rect.height)
                line = CGRect(x: a.maxX, y: rect.minY, width: gap, height: rect.height)
                b = CGRect(x: line.maxX, y: rect.minY, width: max(0, rect.maxX - line.maxX), height: rect.height)
            case .vertical:
                let h = max(0, rect.height - gap) * r
                a = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: h)
                line = CGRect(x: rect.minX, y: a.maxY, width: rect.width, height: gap)
                b = CGRect(x: rect.minX, y: line.maxY, width: rect.width, height: max(0, rect.maxY - line.maxY))
            }
            layout.dividers.append(.init(path: path, axis: axis, frame: line, container: rect, gap: gap))
            first.layout(in: a, gap: gap, path: path + [.first], into: &layout)
            second.layout(in: b, gap: gap, path: path + [.second], into: &layout)
        }
    }
}

/// Where each visible block goes on screen in tiled mode, and the dividers between them.
public struct TiledLayout: Equatable, Sendable {
    public struct Placement: Equatable, Sendable {
        public let id: UUID
        public let frame: CGRect
    }

    /// A line between the two halves of a split. Dragging it changes that split's ratio (`ratio(at:)`).
    public struct Divider: Equatable, Sendable {
        public let path: [Branch]
        public let axis: Axis
        /// The gap between the two halves.
        public let frame: CGRect
        /// The whole area the split divides.
        public let container: CGRect
        let gap: CGFloat

        /// The ratio that puts the divider at `point` (a finger dragging it), clamped to the allowed range.
        public func ratio(at point: CGPoint) -> Double {
            let span = axis == .horizontal ? container.width - gap : container.height - gap
            guard span > 0 else { return 0.5 }
            let offset = axis == .horizontal ? point.x - container.minX - gap / 2 : point.y - container.minY - gap / 2
            return Workspace.clampRatio(Double(offset / span))
        }
    }

    public var frames: [Placement] = []
    public var dividers: [Divider] = []

    public init(frames: [Placement] = [], dividers: [Divider] = []) {
        self.frames = frames
        self.dividers = dividers
    }

    public func frame(of id: UUID) -> CGRect? { frames.first { $0.id == id }?.frame }

    /// The block under `point`, and which of its edges the point is nearest to: where a dragged block would dock.
    public func dropTarget(at point: CGPoint) -> (id: UUID, edge: DockEdge)? {
        guard let hit = frames.first(where: { $0.frame.contains(point) }) else { return nil }
        let f = hit.frame
        guard f.width > 0, f.height > 0 else { return nil }
        // Distance to each edge as a share of the block's size, so a tall narrow block docks sideways as readily as a wide one.
        let candidates: [(DockEdge, CGFloat)] = [
            (.leading, (point.x - f.minX) / f.width), (.trailing, (f.maxX - point.x) / f.width),
            (.top, (point.y - f.minY) / f.height), (.bottom, (f.maxY - point.y) / f.height),
        ]
        let nearest = candidates.min { $0.1 < $1.1 }!
        return (hit.id, nearest.0)
    }
}

// MARK: file format

extension SplitNode: Codable {
    private enum Keys: String, CodingKey { case leaf, axis, ratio, first, second }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        if let id = try c.decodeIfPresent(UUID.self, forKey: .leaf) { self = .leaf(id); return }
        self = .split(try c.decode(Axis.self, forKey: .axis), ratio: try c.decode(Double.self, forKey: .ratio),
                      first: try c.decode(SplitNode.self, forKey: .first), second: try c.decode(SplitNode.self, forKey: .second))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        switch self {
        case .leaf(let id):
            try c.encode(id, forKey: .leaf)
        case .split(let axis, let ratio, let first, let second):
            try c.encode(axis, forKey: .axis)
            try c.encode(ratio, forKey: .ratio)
            try c.encode(first, forKey: .first)
            try c.encode(second, forKey: .second)
        }
    }
}
