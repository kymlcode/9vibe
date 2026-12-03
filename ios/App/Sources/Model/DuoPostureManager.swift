import Foundation
import Observation
import SwiftUI
import UIKit

/// Hardware hinge posture reported by Apple's iOS 27.1+ `UIHingeInteraction` API.
enum DuoHingeStatus: String, Equatable, Sendable {
    case unavailable
    case unknown
    case closed
    case partiallyOpen
    case fullyOpen
}

/// Logical display surface derived from hardware identity, `UIHinge.Status`, and viewport dimensions.
enum DuoDisplaySurface: String, Equatable, Sendable {
    /// Standard slab iPhone or iPad (non-foldable).
    case standard
    /// iPhone Duo cover (outer) display (`466 × 678 pt` @3x when folded closed).
    case duoOuter
    /// iPhone Duo inner display fully unfolded (`669 × 951 pt` @3x).
    case duoInnerFull
    /// iPhone Duo inner display half-folded (~90°–145° Flex / Laptop posture).
    case duoInnerHalfFolded
}

/// Where the floating primary navigation dock sits in `HomeHubView`.
enum DuoNavBarPlacement: String, Equatable, Sendable {
    case bottomBar
    case leadingRail
    case trailingRail
}

/// Which physical screen edge hosts iPhone Duo's iOS 27.1+ system vertical bar / control region.
enum DuoVerticalBarEdge: String, Equatable, Sendable {
    case none
    case leading
    case trailing
}

/// Live geometry of iPhone Duo's system-reserved vertical control region (the right-hand column
/// beneath the outer screen's camera cutout, vertical clock, and Wi-Fi arc).
struct DuoVerticalBarMetrics: Equatable, Sendable {
    let edge: DuoVerticalBarEdge
    /// Width of the system-reserved vertical control strip (e.g. ~84.33 pt on iPhone Duo outer display).
    let stripWidth: CGFloat
    /// Bottom Y (in window coordinates) of the top camera / vertical status bar occlusion inside the strip.
    let topOcclusionMaxY: CGFloat
    /// Distance from the physical outer screen edge to the vertical status bar / camera optical centerline
    /// (e.g. ~48 pt from the trailing edge on iPhone Duo outer screen, aligning directly with camera/clock/Dock).
    let axisOffsetFromOuterEdge: CGFloat?

    static let none = DuoVerticalBarMetrics(
        edge: .none,
        stripWidth: 0,
        topOcclusionMaxY: 0,
        axisOffsetFromOuterEdge: nil
    )

    /// True whenever iOS reserves a dedicated vertical control column wide enough to host the navigation rail.
    var isActive: Bool {
        edge != .none && stripWidth >= 48
    }

    /// Distance from the physical outer screen edge to the optical center of controls placed in the strip.
    var resolvedAxisOffsetFromOuterEdge: CGFloat {
        if let axis = axisOffsetFromOuterEdge, axis >= 24, axis <= max(stripWidth, 24) {
            return axis
        }
        // On iPhone Duo's 466 pt outer screen (84.33 pt trailing strip), Apple aligns camera/clock/Dock
        // ~48 pt from the outer edge (slightly inside the rounded display corner bezel).
        return stripWidth >= 72 ? min(48, stripWidth * 0.57) : stripWidth * 0.5
    }
}

/// Resolved layout geometry & navigation rules for the current device, fold posture, and orientation.
struct DuoLayoutState: Equatable, Sendable {
    let displaySurface: DuoDisplaySurface
    let isLandscape: Bool
    let navigationPlacement: DuoNavBarPlacement
    /// True ONLY on iPhone Duo inner screen half-folded in portrait; consumed EXCLUSIVELY by Remote Desktop
    /// (`RemoteDesktopView`) so upper half shows the Mac screen and lower half holds trackpad/controls/keyboard,
    /// while all other pages remain identical to the flat unfolded state.
    let isFlexLaptopMode: Bool
    let hingeSplitRatio: CGFloat
    let hingeGutterHeight: CGFloat

    var isDuoDevice: Bool { displaySurface != .standard }
    var isNavVertical: Bool { navigationPlacement != .bottomBar }
    var isNavTrailing: Bool { navigationPlacement == .trailingRail }
    var isNavLeading: Bool { navigationPlacement == .leadingRail }
    var isNavBottom: Bool { navigationPlacement == .bottomBar }
}

/// Pure, deterministic layout policy for iPhone Duo and standard iPhone/iPad devices.
///
/// Product rules on iPhone Duo:
/// 1. Outer display (`.duoOuter`): navigation bar docks on the trailing (right) vertical control region in BOTH
///    portrait and landscape, leaving the entire left content area unobstructed.
/// 2. Inner display fully unfolded (`.duoInnerFull`) or half-folded (`.duoInnerHalfFolded`):
///    - Landscape -> navigation bar moves to the **right-edge sidebar rail**.
///    - Portrait -> navigation bar stays at the **bottom**.
/// 3. Inner display half-folded in portrait -> activates **Remote Desktop Flex Mode** (`isFlexLaptopMode`),
///    used ONLY by Remote Desktop (upper half = remote Mac screen, lower half = controls/trackpad/keyboard).
///    All other tabs & screens (Sessions, Settings, Conversation, Terminal) stay identical to flat unfolded mode.
/// 4. Non-Duo devices (iPhone / iPad): preserves existing layout (left rail only in landscape Remote Desktop; bottom bar everywhere else).
enum DuoLayoutPolicy {
    /// Outer screen short side is 466 pt; inner screen short side is 669 pt. Threshold at 560 pt separates them cleanly.
    static let innerShortSideThreshold: CGFloat = 560
    static let flexHingeGutterHeight: CGFloat = 18
    static let flexUpperSplitRatio: CGFloat = 0.50

    static func resolve(
        isDuoHardware: Bool,
        hingeStatus: DuoHingeStatus,
        size: CGSize,
        activeTabIsDesktop: Bool
    ) -> DuoLayoutState {
        let isLandscape = size.width > size.height
        let hasLiveHinge = hingeStatus == .closed || hingeStatus == .partiallyOpen || hingeStatus == .fullyOpen
        let isDuo = isDuoHardware || hasLiveHinge

        let surface: DuoDisplaySurface
        if !isDuo {
            surface = .standard
        } else {
            switch hingeStatus {
            case .closed:
                surface = .duoOuter
            case .partiallyOpen:
                surface = .duoInnerHalfFolded
            case .fullyOpen:
                surface = .duoInnerFull
            case .unknown, .unavailable:
                let shortSide = min(size.width, size.height)
                if shortSide > 0 && shortSide < innerShortSideThreshold {
                    surface = .duoOuter
                } else {
                    surface = .duoInnerFull
                }
            }
        }

        let placement: DuoNavBarPlacement
        switch surface {
        case .duoOuter:
            // Rule 1: Outer screen ALWAYS docks navigation on the trailing (right) sidebar in portrait & landscape.
            placement = .trailingRail
        case .duoInnerFull, .duoInnerHalfFolded:
            // Rule 2: Inner screen docks navigation on the trailing (right) sidebar in landscape, bottom in portrait.
            placement = isLandscape ? .trailingRail : .bottomBar
        case .standard:
            // Standard iPhone / iPad: keep existing behavior intact.
            placement = (activeTabIsDesktop && isLandscape) ? .leadingRail : .bottomBar
        }

        // Rule 3: Inner screen half-folded in portrait activates Flex Laptop Mode.
        let flexLaptop = (surface == .duoInnerHalfFolded) && !isLandscape

        return DuoLayoutState(
            displaySurface: surface,
            isLandscape: isLandscape,
            navigationPlacement: placement,
            isFlexLaptopMode: flexLaptop,
            hingeSplitRatio: flexLaptop ? flexUpperSplitRatio : 1.0,
            hingeGutterHeight: flexLaptop ? flexHingeGutterHeight : 0
        )
    }

    /// Detects Apple's iPhone Duo hardware identifier (`iPhone19,4`) on both real hardware and Simulator.
    static func detectDuoHardwareIdentifier(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        if let simModel = environment["SIMULATOR_MODEL_IDENTIFIER"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           isDuoModelIdentifier(simModel) {
            return true
        }
        var systemInfo = utsname()
        uname(&systemInfo)
        let machine = withUnsafePointer(to: &systemInfo.machine) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: Int(_SYS_NAMELEN)) {
                String(cString: $0)
            }
        }
        return isDuoModelIdentifier(machine)
    }

    static func isDuoModelIdentifier(_ modelID: String) -> Bool {
        let lower = modelID.lowercased()
        return lower == "iphone19,4" || lower.contains("duo")
    }

    /// Resolves iPhone Duo's system-reserved vertical control region geometry from the live trait edge,
    /// window safe area insets, and optional top occlusion rects (camera cutout + vertical status bar).
    static func resolveVerticalBarMetrics(
        verticalBarEdge: DuoVerticalBarEdge,
        windowSize: CGSize,
        safeAreaInsets: UIEdgeInsets,
        occlusionRects: [CGRect] = [],
        isDuoOuterFallback: Bool = false
    ) -> DuoVerticalBarMetrics {
        guard windowSize.width > 0, windowSize.height > 0 else { return .none }

        let resolvedEdge: DuoVerticalBarEdge
        switch verticalBarEdge {
        case .leading, .trailing:
            resolvedEdge = verticalBarEdge
        case .none:
            // Fallback when trait hasn't arrived yet on an outer display that clearly has a wide side control inset.
            if isDuoOuterFallback {
                if safeAreaInsets.right >= 52 && safeAreaInsets.right > safeAreaInsets.left {
                    resolvedEdge = .trailing
                } else if safeAreaInsets.left >= 52 && safeAreaInsets.left > safeAreaInsets.right {
                    resolvedEdge = .leading
                } else {
                    resolvedEdge = .none
                }
            } else {
                resolvedEdge = .none
            }
        }

        guard resolvedEdge != .none else { return .none }

        let stripWidth = resolvedEdge == .trailing ? safeAreaInsets.right : safeAreaInsets.left
        guard stripWidth >= 48 else { return .none }

        let stripMinX: CGFloat = resolvedEdge == .trailing ? (windowSize.width - stripWidth) : 0
        let stripMaxX: CGFloat = resolvedEdge == .trailing ? windowSize.width : stripWidth

        // Find top-half system occlusion elements inside the vertical bar column (camera cutout + vertical status bar).
        let topHalfLimit = windowSize.height * 0.45
        let stripOcclusions = occlusionRects.filter { rect in
            rect.width > 0 && rect.height > 0
                && rect.maxX > stripMinX - 8
                && rect.minX < stripMaxX + 8
                && rect.minY < topHalfLimit
        }

        let topOcclusionMaxY = stripOcclusions.map(\.maxY).max() ?? 0
        let axisOffsetFromOuterEdge: CGFloat? = {
            guard !stripOcclusions.isEmpty else { return nil }
            let union = stripOcclusions.reduce(stripOcclusions[0]) { $0.union($1) }
            let centerX = union.midX
            return resolvedEdge == .trailing ? (windowSize.width - centerX) : centerX
        }()

        return DuoVerticalBarMetrics(
            edge: resolvedEdge,
            stripWidth: stripWidth,
            topOcclusionMaxY: topOcclusionMaxY,
            axisOffsetFromOuterEdge: axisOffsetFromOuterEdge
        )
    }
}

/// Live observable foldable posture manager shared across the entire iOS app.
@MainActor @Observable
final class DuoPostureManager {
    static let shared = DuoPostureManager()

    private(set) var isDuoHardware: Bool
    private(set) var hingeStatus: DuoHingeStatus = .unavailable
    private(set) var hingeAngleRadians: CGFloat? = nil
    private(set) var viewportSize: CGSize = UIScreen.main.bounds.size
    private(set) var verticalBarMetrics: DuoVerticalBarMetrics = .none
    /// Optional debug/test override (also configurable via launch env `VIBE_DUO_POSTURE=outer|inner_full|inner_half`).
    var overrideHingeStatus: DuoHingeStatus? = nil

    init(
        isDuoHardware: Bool = DuoLayoutPolicy.detectDuoHardwareIdentifier(),
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        self.isDuoHardware = isDuoHardware
        #if DEBUG
        if let raw = environment["VIBE_DUO_POSTURE"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            switch raw {
            case "outer", "closed":
                self.isDuoHardware = true
                self.overrideHingeStatus = .closed
            case "inner_half", "half", "flex", "laptop", "partially_open":
                self.isDuoHardware = true
                self.overrideHingeStatus = .partiallyOpen
            case "inner_full", "full", "open", "fully_open":
                self.isDuoHardware = true
                self.overrideHingeStatus = .fullyOpen
            default:
                break
            }
        }
        #endif
    }

    var effectiveHingeStatus: DuoHingeStatus {
        overrideHingeStatus ?? hingeStatus
    }

    func updateHinge(status: DuoHingeStatus, angleRadians: CGFloat?) {
        if status == .closed || status == .partiallyOpen || status == .fullyOpen {
            isDuoHardware = true
        }
        if hingeStatus != status {
            hingeStatus = status
        }
        if hingeAngleRadians != angleRadians {
            hingeAngleRadians = angleRadians
        }
    }

    func updateViewportSize(_ size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        if abs(viewportSize.width - size.width) > 0.5 || abs(viewportSize.height - size.height) > 0.5 {
            viewportSize = size
        }
    }

    func updateVerticalBarMetrics(_ metrics: DuoVerticalBarMetrics) {
        if verticalBarMetrics != metrics {
            verticalBarMetrics = metrics
        }
    }

    func layoutState(for size: CGSize? = nil, activeTabIsDesktop: Bool = false) -> DuoLayoutState {
        let effectiveSize = (size.map { $0.width > 0 && $0.height > 0 ? $0 : viewportSize }) ?? viewportSize
        return DuoLayoutPolicy.resolve(
            isDuoHardware: isDuoHardware,
            hingeStatus: effectiveHingeStatus,
            size: effectiveSize,
            activeTabIsDesktop: activeTabIsDesktop
        )
    }

    var isFlexLaptopMode: Bool {
        layoutState().isFlexLaptopMode
    }
}

/// Transparent background helper view that attaches Apple's official iOS 27.1+ `UIHingeInteraction`
/// and vertical bar region observation to the live window hierarchy, keeping `DuoPostureManager.shared` synced.
struct DuoHingeObserverView: UIViewRepresentable {
    let posture: DuoPostureManager

    func makeUIView(context: Context) -> HingeTrackingHostView {
        let view = HingeTrackingHostView(posture: posture)
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ uiView: HingeTrackingHostView, context: Context) {
        uiView.syncWindowMetrics()
    }

    final class HingeTrackingHostView: UIView {
        private weak var posture: DuoPostureManager?
        private var installedInteraction = false
        private var verticalBarTraitRegistration: (any UITraitChangeRegistration)?

        init(posture: DuoPostureManager) {
            self.posture = posture
            super.init(frame: .zero)
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            installHingeInteractionIfAvailable()
            installVerticalBarTraitObserverIfAvailable()
            syncWindowMetrics()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            syncWindowMetrics()
        }

        override func safeAreaInsetsDidChange() {
            super.safeAreaInsetsDidChange()
            syncWindowMetrics()
        }

        func syncWindowMetrics() {
            let targetView: UIView = window ?? self
            let size = targetView.bounds.size
            if size.width > 0 && size.height > 0 {
                posture?.updateViewportSize(size)
            }

            let insets = targetView.safeAreaInsets
            var edge: DuoVerticalBarEdge = .none
            var occlusionRects: [CGRect] = []
            #if compiler(>=6.0)
            if #available(iOS 27.1, *) {
                switch targetView.traitCollection.verticalBarEdge {
                case .leading:
                    edge = .leading
                case .trailing:
                    edge = .trailing
                case .unspecified:
                    edge = .none
                @unknown default:
                    edge = .none
                }
                occlusionRects = targetView.reservedRegions(kind: .occlusion).map(\.frame)
            }
            #endif

            let isOuterFallback = posture?.layoutState(for: size).displaySurface == .duoOuter
            let metrics = DuoLayoutPolicy.resolveVerticalBarMetrics(
                verticalBarEdge: edge,
                windowSize: size,
                safeAreaInsets: insets,
                occlusionRects: occlusionRects,
                isDuoOuterFallback: isOuterFallback
            )
            posture?.updateVerticalBarMetrics(metrics)
        }

        private func installVerticalBarTraitObserverIfAvailable() {
            guard verticalBarTraitRegistration == nil else { return }
            #if compiler(>=6.0)
            if #available(iOS 27.1, *) {
                verticalBarTraitRegistration = registerForTraitChanges(
                    UITraitCollection.systemTraitsAffectingVerticalBarEdge
                ) { (self: HingeTrackingHostView, _) in
                    self.syncWindowMetrics()
                }
            }
            #endif
        }

        private func installHingeInteractionIfAvailable() {
            guard !installedInteraction else { return }
            installedInteraction = true
            #if compiler(>=6.0)
            if #available(iOS 27.1, *) {
                let interaction = UIHingeInteraction { [weak self] _, update in
                    guard let self, let posture = self.posture else { return }
                    guard let hinge = update.hinge else {
                        posture.updateHinge(status: .unavailable, angleRadians: nil)
                        return
                    }
                    let mapped: DuoHingeStatus
                    switch hinge.status {
                    case .closed: mapped = .closed
                    case .partiallyOpen: mapped = .partiallyOpen
                    case .fullyOpen: mapped = .fullyOpen
                    case .unknown: mapped = .unknown
                    @unknown default: mapped = .unknown
                    }
                    posture.updateHinge(status: mapped, angleRadians: hinge.angle)
                    self.syncWindowMetrics()
                }
                addInteraction(interaction)
            }
            #endif
        }
    }
}
