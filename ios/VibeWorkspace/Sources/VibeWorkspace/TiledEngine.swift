import CoreGraphics
import Foundation

/// User-adjusted proportions for structured tiled layouts (`Stacked`, `Grid`, `Main & Stack`).
/// Stored optionally inside `Workspace` so resized borders persist locally and sync across devices.
public struct TiledSizing: Codable, Equatable, Sendable {
    /// Relative height factor per row (`1.0` = default equal slot height).
    public var rowUnits: [Double]
    /// Left-column share (`0.25...0.75`, default `0.5`) per row in `Grid` mode.
    public var columnRatios: [Double]
    /// Left-column share (`0.28...0.72`, default `0.5`) of the main pane in `Main & Stack` mode.
    public var mainColumnRatio: Double

    public static let minRowUnit: Double = 0.42
    public static let maxRowUnit: Double = 2.40
    public static let minGridColumnRatio: Double = 0.25
    public static let maxGridColumnRatio: Double = 0.75
    public static let minMainColumnRatio: Double = 0.28
    public static let maxMainColumnRatio: Double = 0.72

    public init(rowUnits: [Double] = [], columnRatios: [Double] = [], mainColumnRatio: Double = 0.5) {
        self.rowUnits = rowUnits
        self.columnRatios = columnRatios
        self.mainColumnRatio = Self.clampMainRatio(mainColumnRatio)
    }

    public var isDefault: Bool {
        rowUnits.isEmpty && columnRatios.isEmpty && abs(mainColumnRatio - 0.5) < 1e-6
    }

    public func normalizedRowUnits(count: Int) -> [Double] {
        guard count > 0 else { return [] }
        return (0..<count).map { i in
            let v = i < rowUnits.count ? rowUnits[i] : 1.0
            return Self.clampRowUnit(v)
        }
    }

    public func normalizedColumnRatios(count: Int) -> [Double] {
        guard count > 0 else { return [] }
        return (0..<count).map { i in
            let v = i < columnRatios.count ? columnRatios[i] : 0.5
            return Self.clampGridColumnRatio(v)
        }
    }

    public static func clampRowUnit(_ value: Double) -> Double {
        guard value.isFinite else { return 1.0 }
        return min(max(value, minRowUnit), maxRowUnit)
    }

    public static func clampGridColumnRatio(_ value: Double) -> Double {
        guard value.isFinite else { return 0.5 }
        return min(max(value, minGridColumnRatio), maxGridColumnRatio)
    }

    public static func clampMainRatio(_ value: Double) -> Double {
        guard value.isFinite else { return 0.5 }
        return min(max(value, minMainColumnRatio), maxMainColumnRatio)
    }

    private enum Keys: String, CodingKey { case rowUnits, columnRatios, mainColumnRatio }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        rowUnits = (try c.decodeIfPresent([Double].self, forKey: .rowUnits) ?? []).map(Self.clampRowUnit)
        columnRatios = (try c.decodeIfPresent([Double].self, forKey: .columnRatios) ?? []).map(Self.clampGridColumnRatio)
        mainColumnRatio = Self.clampMainRatio(try c.decodeIfPresent(Double.self, forKey: .mainColumnRatio) ?? 0.5)
    }
}

/// A draggable border inside a structured tiled layout (`Stacked`, `Grid`, or `Main & Stack`).
public struct StructuredDivider: Identifiable, Equatable, Sendable {
    public enum Role: Equatable, Sendable {
        /// Horizontal divider between row `index` and `index + 1` out of `rowCount` total rows.
        case rowBoundary(index: Int, rowCount: Int)
        /// Vertical divider between the two columns of Grid row `rowIndex` out of `rowCount` total rows.
        case gridColumn(rowIndex: Int, rowCount: Int)
        /// Vertical divider separating the pinned left Main pane from the right scrollable stack.
        case mainColumn
    }

    public let id: String
    public let role: Role
    /// Split orientation (`.vertical` = horizontal line splitting top/bottom; `.horizontal` = vertical line splitting left/right).
    public let axis: Axis
    /// Gap frame where the divider handle sits (canvas coordinates for `pinnedDividers`, scroll-content coordinates for `scrollDividers`).
    public let frame: CGRect
    /// Default single-row slot height used to translate vertical drag points into `rowUnits`.
    public let baseSlotHeight: CGFloat
    /// Usable width of the split container used to translate horizontal drag points into column ratios.
    public let containerWidth: CGFloat
    public let gap: CGFloat
}

/// Complete, pure geometry output for structured tiled modes (`Stacked`, `Grid`, `Main & Stack`) that supports:
/// - Maximum visible rows per portrait screen (`3` in Stacked; `4` in Grid and Main & Stack's right stack)
/// - Smooth vertical scrolling when rows exceed the per-screen cap or are enlarged by the user
/// - Resizable horizontal & vertical borders in ALL three modes (synced across all borders by default, or single-border)
public struct StructuredTiledLayout: Equatable, Sendable {
    public let arrangement: Workspace.Arrangement
    /// Blocks pinned outside the scroll view (left Main block in `Main & Stack`; empty in `Stacked` and `Grid`).
    public let pinnedFrames: [TiledLayout.Placement]
    /// Dividers placed in canvas coordinates (center column divider in `Main & Stack`).
    public let pinnedDividers: [StructuredDivider]
    /// Viewport rectangle occupied by the scrollable region in canvas coordinates.
    public let scrollViewport: CGRect
    /// Total scrollable content size (height expands beyond `scrollViewport.height` when rows overflow).
    public let scrollContentSize: CGSize
    /// Blocks placed inside `scrollViewport` in scroll-content coordinates (origin `(0, 0)`).
    public let scrollFrames: [TiledLayout.Placement]
    /// Dividers placed inside `scrollViewport` in scroll-content coordinates.
    public let scrollDividers: [StructuredDivider]
    /// Default height of a single row slot before user scaling.
    public let baseSlotHeight: CGFloat
    /// Number of rows stacked vertically in the scrollable region.
    public let rowCount: Int

    public var isScrollable: Bool {
        scrollContentSize.height > scrollViewport.height + 1
    }

    /// All placed block frames (for lookup or testing). Note `scrollFrames` are in scroll-content coordinates.
    public var allIDs: [UUID] {
        pinnedFrames.map(\.id) + scrollFrames.map(\.id)
    }

    public func frame(of id: UUID) -> CGRect? {
        if let p = pinnedFrames.first(where: { $0.id == id }) { return p.frame }
        return scrollFrames.first(where: { $0.id == id })?.frame
    }
}

public extension SplitNode {
    /// True when the tree matches the canonical `Main & Stack` shape: left leaf + vertical right stack.
    var isMainAndStackShape: Bool {
        guard case .split(.horizontal, _, .leaf, let right) = self else { return false }
        return right.isAllVertical && right.leaves.count >= 2
    }

    /// True when the tree matches the canonical 2-column `Grid` shape: vertical stack of 1-or-2-leaf horizontal rows
    /// with at least one 2-column row.
    var isGridShape: Bool {
        func extractRows(_ node: SplitNode) -> [SplitNode]? {
            switch node {
            case .leaf:
                return [node]
            case .split(.horizontal, _, .leaf, .leaf):
                return [node]
            case .split(.vertical, _, let first, let second):
                guard let a = extractRows(first), let b = extractRows(second) else { return nil }
                return a + b
            default:
                return nil
            }
        }
        guard let rows = extractRows(self), rows.count >= 2 else { return false }
        let hasPair = rows.contains { row in
            if case .split(.horizontal, _, .leaf, .leaf) = row { return true }
            return false
        }
        return hasPair
    }
}

public extension Workspace {
    /// Default max visible vertical panes per portrait screen in single-column Stacked mode.
    static let maxStackedVisibleRows = 3
    /// Default max visible vertical rows per portrait screen in dual-column Grid and Main & Stack right stack.
    static let maxDualColumnVisibleRows = 4

    /// The structured tiled arrangement active for this workspace, either explicitly selected via `arrange(_:)`
    /// or inferred from the saved split tree shape (`rows`, `mainAndStack`, `grid`).
    var activeTiledArrangement: Arrangement? {
        guard mode == .tiled, maximised == nil, blocks.count > 1 else { return nil }
        if let tiledArrangement, tiledArrangement != .columns { return tiledArrangement }
        guard let tree else { return nil }
        if tree.isAllVertical { return .rows }
        if tree.isMainAndStackShape { return .mainAndStack }
        if tree.isGridShape { return .grid }
        return nil
    }

    /// Computes a clean, evenly distributed, scrollable + resizable layout for `Stacked`, `Grid`, or `Main & Stack`.
    /// Returns `nil` when not in a structured tiled mode (e.g., `Tabs`, `Windows`, maximised, single block, or custom docked tree).
    func structuredTiledLayout(
        in canvas: CGRect,
        gap: CGFloat = 10,
        margin: CGFloat = 8,
        maxStackedRows: Int = Workspace.maxStackedVisibleRows,
        maxDualColumnRows: Int = Workspace.maxDualColumnVisibleRows
    ) -> StructuredTiledLayout? {
        guard let arrangement = activeTiledArrangement else { return nil }
        let ids = tree?.leaves ?? blocks.map(\.id)
        guard ids.count > 1 else { return nil }

        let inner = CGRect(
            x: canvas.minX + margin,
            y: canvas.minY + margin,
            width: max(0, canvas.width - margin * 2),
            height: max(0, canvas.height - margin * 2)
        )

        switch arrangement {
        case .rows:
            return buildStackedLayout(ids: ids, canvas: canvas, inner: inner, gap: gap, margin: margin, maxVisible: maxStackedRows)
        case .grid:
            return buildGridLayout(ids: ids, canvas: canvas, inner: inner, gap: gap, margin: margin, maxVisibleRows: maxDualColumnRows)
        case .mainAndStack:
            return buildMainAndStackLayout(ids: ids, canvas: canvas, inner: inner, gap: gap, margin: margin, maxVisibleRight: maxDualColumnRows)
        case .columns:
            return nil
        }
    }

    /// Applies a divider drag starting from `startSizing`.
    /// - When `synced == true` (default): horizontal row dividers resize ALL rows uniformly with exact 1:1 finger tracking;
    ///   grid column dividers align ALL rows' column split together.
    /// - When `synced == false`: horizontal row dividers adjust ONLY the two adjacent rows; grid column dividers adjust ONLY that row.
    mutating func applyDividerDrag(
        _ divider: StructuredDivider,
        translation: CGSize,
        from startSizing: TiledSizing,
        synced: Bool
    ) {
        let baseH = max(Double(divider.baseSlotHeight), 1.0)
        // Guarantee every card stays comfortably legible (at least 96pt or minRowUnit).
        let floorUnit = max(TiledSizing.minRowUnit, 96.0 / baseH)

        switch divider.role {
        case .rowBoundary(let index, let rowCount):
            guard rowCount >= 2, index >= 0, index < rowCount - 1 else { return }
            var units = startSizing.normalizedRowUnits(count: rowCount)
            if synced {
                // Equalize ALL rows to the same uniform height while tracking divider `index` 1:1 with zero initial jump
                // (even if prior Single-mode drags left rows with different heights).
                let meanAbove = units[0...index].reduce(0, +) / Double(index + 1)
                let deltaUnit = Double(translation.height) / (Double(index + 1) * baseH)
                let targetUnit = min(max(meanAbove + deltaUnit, floorUnit), TiledSizing.maxRowUnit)
                units = Array(repeating: targetUnit, count: rowCount)
            } else {
                let rawDelta = Double(translation.height) / baseH
                let a0 = units[index]
                let b0 = units[index + 1]
                let minDelta = max(floorUnit - a0, b0 - TiledSizing.maxRowUnit)
                let maxDelta = min(TiledSizing.maxRowUnit - a0, b0 - floorUnit)
                let clamped = min(max(rawDelta, minDelta), maxDelta)
                units[index] = a0 + clamped
                units[index + 1] = b0 - clamped
            }
            tiledSizing.rowUnits = units

        case .gridColumn(let rowIndex, let rowCount):
            guard rowCount >= 1, rowIndex >= 0, rowIndex < rowCount else { return }
            let usableW = max(Double(divider.containerWidth - divider.gap), 1.0)
            var ratios = startSizing.normalizedColumnRatios(count: rowCount)
            let target = TiledSizing.clampGridColumnRatio(ratios[rowIndex] + Double(translation.width) / usableW)
            if synced {
                ratios = Array(repeating: target, count: rowCount)
            } else {
                ratios[rowIndex] = target
            }
            tiledSizing.columnRatios = ratios

        case .mainColumn:
            let usableW = max(Double(divider.containerWidth - divider.gap), 1.0)
            let target = TiledSizing.clampMainRatio(startSizing.mainColumnRatio + Double(translation.width) / usableW)
            tiledSizing.mainColumnRatio = target
        }
    }

    /// Resets all customized border proportions back to equal defaults (triggered by double-tapping a divider or menu action).
    mutating func resetTiledSizing() {
        tiledSizing = TiledSizing()
    }

    // MARK: builders

    private func buildStackedLayout(
        ids: [UUID],
        canvas: CGRect,
        inner: CGRect,
        gap: CGFloat,
        margin: CGFloat,
        maxVisible: Int
    ) -> StructuredTiledLayout {
        let count = ids.count
        let visibleSlots = min(max(maxVisible, 1), count)
        let rawSlotH = (inner.height - gap * CGFloat(visibleSlots - 1)) / CGFloat(visibleSlots)
        let baseSlotH = max(count > 1 ? 112 : 1, rawSlotH)
        let units = tiledSizing.normalizedRowUnits(count: count)
        let heights = units.map { baseSlotH * CGFloat($0) }

        var frames: [TiledLayout.Placement] = []
        var dividers: [StructuredDivider] = []
        var y = margin
        for (i, id) in ids.enumerated() {
            let h = heights[i]
            frames.append(.init(id: id, frame: CGRect(x: margin, y: y, width: inner.width, height: h)))
            if i < count - 1 {
                dividers.append(StructuredDivider(
                    id: "row-\(i)",
                    role: .rowBoundary(index: i, rowCount: count),
                    axis: .vertical,
                    frame: CGRect(x: margin, y: y + h, width: inner.width, height: gap),
                    baseSlotHeight: baseSlotH,
                    containerWidth: inner.width,
                    gap: gap
                ))
            }
            y += h + (i < count - 1 ? gap : 0)
        }
        let contentHeight = max(canvas.height, y + margin)
        return StructuredTiledLayout(
            arrangement: .rows,
            pinnedFrames: [],
            pinnedDividers: [],
            scrollViewport: canvas,
            scrollContentSize: CGSize(width: canvas.width, height: contentHeight),
            scrollFrames: frames,
            scrollDividers: dividers,
            baseSlotHeight: baseSlotH,
            rowCount: count
        )
    }

    private func buildGridLayout(
        ids: [UUID],
        canvas: CGRect,
        inner: CGRect,
        gap: CGFloat,
        margin: CGFloat,
        maxVisibleRows: Int
    ) -> StructuredTiledLayout {
        let rows: [[UUID]] = stride(from: 0, to: ids.count, by: 2).map { i in
            Array(ids[i..<min(i + 2, ids.count)])
        }
        let rowCount = rows.count
        let visibleRows = min(max(maxVisibleRows, 1), rowCount)
        let rawSlotH = (inner.height - gap * CGFloat(visibleRows - 1)) / CGFloat(visibleRows)
        let baseSlotH = max(rowCount > 1 ? 112 : 1, rawSlotH)
        let units = tiledSizing.normalizedRowUnits(count: rowCount)
        let colRatios = tiledSizing.normalizedColumnRatios(count: rowCount)
        let heights = units.map { baseSlotH * CGFloat($0) }

        var frames: [TiledLayout.Placement] = []
        var dividers: [StructuredDivider] = []
        var y = margin
        for (r, row) in rows.enumerated() {
            let h = heights[r]
            if row.count == 2 {
                let ratio = CGFloat(colRatios[r])
                let leftW = max(0, inner.width - gap) * ratio
                let rightW = max(0, inner.width - gap - leftW)
                frames.append(.init(id: row[0], frame: CGRect(x: margin, y: y, width: leftW, height: h)))
                frames.append(.init(id: row[1], frame: CGRect(x: margin + leftW + gap, y: y, width: rightW, height: h)))
                dividers.append(StructuredDivider(
                    id: "col-\(r)",
                    role: .gridColumn(rowIndex: r, rowCount: rowCount),
                    axis: .horizontal,
                    frame: CGRect(x: margin + leftW, y: y, width: gap, height: h),
                    baseSlotHeight: baseSlotH,
                    containerWidth: inner.width,
                    gap: gap
                ))
            } else if let lone = row.first {
                // Single trailing card on an odd count spans full width cleanly, matching `Workspace.shape(.grid)`.
                frames.append(.init(id: lone, frame: CGRect(x: margin, y: y, width: inner.width, height: h)))
            }
            if r < rowCount - 1 {
                dividers.append(StructuredDivider(
                    id: "row-\(r)",
                    role: .rowBoundary(index: r, rowCount: rowCount),
                    axis: .vertical,
                    frame: CGRect(x: margin, y: y + h, width: inner.width, height: gap),
                    baseSlotHeight: baseSlotH,
                    containerWidth: inner.width,
                    gap: gap
                ))
            }
            y += h + (r < rowCount - 1 ? gap : 0)
        }

        let contentHeight = max(canvas.height, y + margin)
        return StructuredTiledLayout(
            arrangement: .grid,
            pinnedFrames: [],
            pinnedDividers: [],
            scrollViewport: canvas,
            scrollContentSize: CGSize(width: canvas.width, height: contentHeight),
            scrollFrames: frames,
            scrollDividers: dividers,
            baseSlotHeight: baseSlotH,
            rowCount: rowCount
        )
    }

    private func buildMainAndStackLayout(
        ids: [UUID],
        canvas: CGRect,
        inner: CGRect,
        gap: CGFloat,
        margin: CGFloat,
        maxVisibleRight: Int
    ) -> StructuredTiledLayout {
        let mainID = ids[0]
        let rightIDs = Array(ids.dropFirst())
        let rightCount = rightIDs.count

        let mainRatio = CGFloat(TiledSizing.clampMainRatio(tiledSizing.mainColumnRatio))
        let leftW = max(0, inner.width - gap) * mainRatio
        let rightW = max(0, inner.width - gap - leftW)

        let mainFrame = CGRect(x: inner.minX, y: inner.minY, width: leftW, height: inner.height)
        let centerDivider = StructuredDivider(
            id: "main-split",
            role: .mainColumn,
            axis: .horizontal,
            frame: CGRect(x: mainFrame.maxX, y: inner.minY, width: gap, height: inner.height),
            baseSlotHeight: inner.height,
            containerWidth: inner.width,
            gap: gap
        )

        // Right column scrolls vertically independently while Main remains pinned full-height on the left.
        let rightViewport = CGRect(
            x: mainFrame.maxX + gap,
            y: canvas.minY,
            width: rightW + margin,
            height: canvas.height
        )
        let visibleSlots = min(max(maxVisibleRight, 1), rightCount)
        let rawSlotH = (inner.height - gap * CGFloat(visibleSlots - 1)) / CGFloat(visibleSlots)
        let baseSlotH = max(rightCount > 1 ? 112 : 1, rawSlotH)
        let units = tiledSizing.normalizedRowUnits(count: rightCount)
        let heights = units.map { baseSlotH * CGFloat($0) }

        var scrollFrames: [TiledLayout.Placement] = []
        var scrollDividers: [StructuredDivider] = []
        var y = margin
        for (i, id) in rightIDs.enumerated() {
            let h = heights[i]
            scrollFrames.append(.init(id: id, frame: CGRect(x: 0, y: y, width: rightW, height: h)))
            if i < rightCount - 1 {
                scrollDividers.append(StructuredDivider(
                    id: "row-\(i)",
                    role: .rowBoundary(index: i, rowCount: rightCount),
                    axis: .vertical,
                    frame: CGRect(x: 0, y: y + h, width: rightW, height: gap),
                    baseSlotHeight: baseSlotH,
                    containerWidth: rightW,
                    gap: gap
                ))
            }
            y += h + (i < rightCount - 1 ? gap : 0)
        }

        let contentHeight = max(rightViewport.height, y + margin)
        return StructuredTiledLayout(
            arrangement: .mainAndStack,
            pinnedFrames: [.init(id: mainID, frame: mainFrame)],
            pinnedDividers: [centerDivider],
            scrollViewport: rightViewport,
            scrollContentSize: CGSize(width: rightViewport.width, height: contentHeight),
            scrollFrames: scrollFrames,
            scrollDividers: scrollDividers,
            baseSlotHeight: baseSlotH,
            rowCount: rightCount
        )
    }
}
