import Observation
import SwiftUI
import VibeTransport
import WorkbenchCore

/// Isolated `@Observable` visibility tracker for timeline entries so `onAppear`/`onDisappear`
/// during scrolling ONLY updates `TimelineMinimap` (coalesced every 65ms) and NEVER invalidates
/// `ConversationView.body` or individual message rows.
@MainActor
@Observable
final class TimelineVisibilityTracker {
    private(set) var visibleEntryIDs: Set<String> = []
    @ObservationIgnored private var pendingIDs: Set<String> = []
    @ObservationIgnored private var flushTask: Task<Void, Never>?

    func markVisible(_ id: String) {
        if pendingIDs.insert(id).inserted {
            scheduleFlush()
        }
    }

    func markHidden(_ id: String) {
        if pendingIDs.remove(id) != nil {
            scheduleFlush()
        }
    }

    func setVisible(_ visible: Bool, id: String) {
        if visible {
            markVisible(id)
        } else {
            markHidden(id)
        }
    }

    func reset() {
        flushTask?.cancel()
        flushTask = nil
        pendingIDs.removeAll()
        if !visibleEntryIDs.isEmpty {
            visibleEntryIDs.removeAll()
        }
    }

    private func scheduleFlush() {
        guard flushTask == nil else { return }
        flushTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 50_000_000)
            guard let self, !Task.isCancelled else { return }
            self.flushTask = nil
            if self.visibleEntryIDs != self.pendingIDs {
                self.visibleEntryIDs = self.pendingIDs
            }
        }
    }
}

extension View {
    /// Tracks real scroll-viewport visibility on macOS 15+ (no LazyVStack prefetch false-positives,
    /// accurately follows tall expanded Thinking blocks) with an `onAppear`/`onDisappear` fallback on macOS 14.
    @ViewBuilder
    func trackTimelineVisibility(id: String, tracker: TimelineVisibilityTracker) -> some View {
        if #available(macOS 15.0, *) {
            self
                .onScrollVisibilityChange(threshold: 0.001) { isVisible in
                    tracker.setVisible(isVisible, id: id)
                }
                .onDisappear {
                    tracker.markHidden(id)
                }
        } else {
            self
                .onAppear { tracker.markVisible(id) }
                .onDisappear { tracker.markHidden(id) }
        }
    }
}

/// One turn item displayed as a horizontal strip on the T3 Code `TimelineMinimap`.
struct TimelineMinimapItem: Identifiable, Equatable {
    let id: String
    let entryID: String
    /// Every timeline entry belonging to this turn (user prompt + thinking blocks + tool groups + assistant replies)
    /// so scrolling deep inside a long Thinking block or response keeps this turn accurately highlighted.
    let turnEntryIDs: Set<String>
    let userText: String
    let assistantText: String?

    /// Derives turn minimap items from timeline entries (each user message + all entries up to the next user turn),
    /// matching T3 Code's `deriveTimelineMinimapItems` in `timelineMinimapItems.ts`.
    static func build(from entries: [TimelineEntry]) -> [TimelineMinimapItem] {
        var out: [TimelineMinimapItem] = []
        for idx in entries.indices {
            guard case .message(let item) = entries[idx], item.role == .user else { continue }
            var finalAssistant: String? = nil
            var turnIDs: Set<String> = [entries[idx].id]
            if idx + 1 < entries.count {
                for j in (idx + 1)..<entries.count {
                    if case .message(let next) = entries[j], next.role == .user {
                        break
                    }
                    turnIDs.insert(entries[j].id)
                    if case .message(let next) = entries[j], next.role == .assistant {
                        finalAssistant = next.text
                    }
                }
            }
            let cleanUser = compactPreview(item.text)
            let cleanAssistant = finalAssistant.map(compactPreview).flatMap { $0.isEmpty ? nil : $0 }
            out.append(TimelineMinimapItem(
                id: entries[idx].id,
                entryID: entries[idx].id,
                turnEntryIDs: turnIDs,
                userText: cleanUser.isEmpty ? String(appLocalized: "User message") : cleanUser,
                assistantText: cleanAssistant
            ))
        }
        return out
    }

    /// Computes which minimap turn indices intersect the current viewport.
    static func visibleTurnIndices(items: [TimelineMinimapItem], visibleEntryIDs: Set<String>) -> Set<Int> {
        guard !visibleEntryIDs.isEmpty else { return [] }
        var out = Set<Int>()
        for (idx, item) in items.enumerated() where !visibleEntryIDs.isDisjoint(with: item.turnEntryIDs) {
            out.insert(idx)
        }
        return out
    }

    private static func compactPreview(_ raw: String) -> String {
        let prefix = raw.prefix(600)
        return prefix
            .replacingOccurrences(of: "```", with: "")
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "`", with: "")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }
}

/// 1:1 SwiftUI replication of T3 Code's `TimelineMinimap` (`TimelineMinimap.tsx` + `MessagesTimeline.logic.ts`):
/// - Floating vertical rail of horizontal `2pt × 24pt` rounded strips in the conversation gutter (`items.count >= 2`).
/// - Continuous pointer-tracking fisheye hover scaling (`1.0` / `0.667` / `0.417` / `0.333`).
/// - Lit in-view highlight on currently visible turns (tracking user, thinking, tool, and assistant entries).
/// - Floating glass preview card showing the hovered turn's user prompt + 3-line assistant reply.
/// - Previous / Next turn chevron navigation buttons above & below the rail, plus click-to-jump.
struct TimelineMinimap: View {
    let items: [TimelineMinimapItem]
    let visibility: TimelineVisibilityTracker
    let onSelect: (TimelineMinimapItem) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var hoveredIndex: Int? = nil
    @State private var railHovered = false
    @State private var lastResolvedIndex: Int? = nil

    private let itemSpacing: CGFloat = 8
    private let stripWidth: CGFloat = 24
    private let stripHeight: CGFloat = 2

    private var visibleIndices: Set<Int> {
        TimelineMinimapItem.visibleTurnIndices(items: items, visibleEntryIDs: visibility.visibleEntryIDs)
    }

    private var currentIndex: Int? {
        if let first = visibleIndices.min() {
            return first
        }
        if let lastResolvedIndex, lastResolvedIndex >= 0, lastResolvedIndex < items.count {
            return lastResolvedIndex
        }
        return items.isEmpty ? nil : items.count - 1
    }

    private var previousItem: TimelineMinimapItem? {
        guard let currentIndex, currentIndex > 0, currentIndex - 1 < items.count else { return nil }
        return items[currentIndex - 1]
    }

    private var nextItem: TimelineMinimapItem? {
        guard let currentIndex, currentIndex + 1 < items.count else { return nil }
        return items[currentIndex + 1]
    }

    var body: some View {
        if items.count >= 2 {
            GeometryReader { geo in
                let maxRailHeight = max(64, geo.size.height - 220)
                let naturalHeight = max(16, CGFloat(items.count - 1) * itemSpacing)
                let railHeight = min(naturalHeight, maxRailHeight)
                let centerY = geo.size.height / 2
                let railTop = centerY - railHeight / 2

                ZStack(alignment: .topLeading) {
                    // Previous turn chevron button above the rail
                    if let prev = previousItem {
                        minimapNavButton(symbol: "chevron.up", help: "Previous turn") {
                            onSelect(prev)
                        }
                        .opacity(railHovered ? 1 : 0)
                        .position(x: 24, y: max(20, railTop - 16))
                    }

                    // Interactive strip rail
                    ZStack(alignment: .topLeading) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                            let progress: CGFloat = items.count <= 1 ? 0 : CGFloat(index) / CGFloat(items.count - 1)
                            let y = progress * railHeight
                            let distance = hoveredIndex.map { abs(index - $0) }
                            let scaleX: CGFloat = switch distance {
                            case 0: 1.0
                            case 1: 0.667
                            case 2: 0.417
                            default: 0.333
                            }
                            let isInView = visibleIndices.contains(index) || currentIndex == index
                            let isActive = distance == 0

                            ZStack(alignment: .leading) {
                                Capsule()
                                    .fill(Color.secondary.opacity(isActive ? 0.6 : 0.28))
                                if isInView {
                                    Capsule()
                                        .fill(Color.primary.opacity(0.62))
                                }
                            }
                            .frame(width: stripWidth, height: stripHeight)
                            .scaleEffect(x: scaleX, y: 1, anchor: .leading)
                            .animation(.easeOut(duration: 0.14), value: hoveredIndex)
                            .animation(.easeOut(duration: 0.15), value: isInView)
                            .offset(x: 16, y: y - stripHeight / 2)
                        }
                    }
                    .frame(width: 48, height: railHeight + 16, alignment: .topLeading)
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let loc):
                            railHovered = true
                            let clamped = max(0, min(1, loc.y / max(1, railHeight)))
                            let idx = Int((clamped * CGFloat(items.count - 1)).rounded())
                            hoveredIndex = max(0, min(items.count - 1, idx))
                        case .ended:
                            hoveredIndex = nil
                            railHovered = false
                        }
                    }
                    .onTapGesture { location in
                        let clamped = max(0, min(1, location.y / max(1, railHeight)))
                        let idx = max(0, min(items.count - 1, Int((clamped * CGFloat(items.count - 1)).rounded())))
                        onSelect(items[idx])
                    }
                    .t3PointerCursor()
                    .offset(y: railTop)

                    // Next turn chevron button below the rail
                    if let next = nextItem {
                        minimapNavButton(symbol: "chevron.down", help: "Next turn") {
                            onSelect(next)
                        }
                        .opacity(railHovered ? 1 : 0)
                        .position(x: 24, y: min(geo.size.height - 20, railTop + railHeight + 16))
                    }

                    // Floating glass turn preview tooltip (matching T3 Code `w-80 rounded-xl p-3 shadow-xl`)
                    if let hoveredIndex, hoveredIndex < items.count {
                        let item = items[hoveredIndex]
                        let progress: CGFloat = items.count <= 1 ? 0 : CGFloat(hoveredIndex) / CGFloat(items.count - 1)
                        let rawY = railTop + progress * railHeight
                        let clampedY = max(56, min(geo.size.height - 56, rawY))

                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.userText)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            if let reply = item.assistantText {
                                Text(reply)
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(3)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .padding(11)
                        .frame(width: 290, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(WorkbenchTheme.popoverSurface(for: colorScheme).opacity(0.96))
                                .shadow(color: .black.opacity(colorScheme == .dark ? 0.42 : 0.16), radius: 14, y: 4)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(WorkbenchTheme.composerBorder(for: colorScheme), lineWidth: 1)
                        )
                        .allowsHitTesting(false)
                        .position(x: 52 + 145, y: clampedY)
                        .transition(.opacity)
                    }
                }
            }
            .allowsHitTesting(true)
            .onChange(of: visibleIndices) { _, next in
                if let first = next.min() {
                    lastResolvedIndex = first
                }
            }
            .onChange(of: items.count) { _, count in
                if let last = lastResolvedIndex, last >= count {
                    lastResolvedIndex = count > 0 ? count - 1 : nil
                }
            }
        }
    }

    private func minimapNavButton(symbol: String, help: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
                    .onHover { inside in
                        if inside { railHovered = true }
                    }
                    .t3Tooltip(help, side: .right)
    }
}
