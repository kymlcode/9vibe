import CoreGraphics
import UIKit
import XCTest
@testable import VibeApp

@MainActor
final class DuoLayoutPolicyTests: XCTestCase {
    private let duoOuterPortrait = CGSize(width: 466, height: 678)
    private let duoOuterLandscape = CGSize(width: 678, height: 466)
    private let duoInnerPortrait = CGSize(width: 669, height: 951)
    private let duoInnerLandscape = CGSize(width: 951, height: 669)
    private let standardPhonePortrait = CGSize(width: 402, height: 874)
    private let standardPhoneLandscape = CGSize(width: 874, height: 402)
    private let ipadPortrait = CGSize(width: 1032, height: 1376)
    private let ipadLandscape = CGSize(width: 1376, height: 1032)

    func testDuoOuterScreenAlwaysPlacesNavigationOnRightEdgeInPortraitAndLandscape() {
        let portrait = DuoLayoutPolicy.resolve(
            isDuoHardware: true,
            hingeStatus: .closed,
            size: duoOuterPortrait,
            activeTabIsDesktop: false
        )
        XCTAssertEqual(portrait.displaySurface, .duoOuter)
        XCTAssertFalse(portrait.isLandscape)
        XCTAssertEqual(portrait.navigationPlacement, .trailingRail)
        XCTAssertFalse(portrait.isFlexLaptopMode)

        let landscape = DuoLayoutPolicy.resolve(
            isDuoHardware: true,
            hingeStatus: .closed,
            size: duoOuterLandscape,
            activeTabIsDesktop: false
        )
        XCTAssertEqual(landscape.displaySurface, .duoOuter)
        XCTAssertTrue(landscape.isLandscape)
        XCTAssertEqual(landscape.navigationPlacement, .trailingRail)
        XCTAssertFalse(landscape.isFlexLaptopMode)

        let desktopLandscape = DuoLayoutPolicy.resolve(
            isDuoHardware: true,
            hingeStatus: .closed,
            size: duoOuterLandscape,
            activeTabIsDesktop: true
        )
        XCTAssertEqual(desktopLandscape.navigationPlacement, .trailingRail)
    }

    func testDuoInnerFullyUnfoldedUsesBottomInPortraitAndRightRailInLandscape() {
        let portrait = DuoLayoutPolicy.resolve(
            isDuoHardware: true,
            hingeStatus: .fullyOpen,
            size: duoInnerPortrait,
            activeTabIsDesktop: false
        )
        XCTAssertEqual(portrait.displaySurface, .duoInnerFull)
        XCTAssertFalse(portrait.isLandscape)
        XCTAssertEqual(portrait.navigationPlacement, .bottomBar)
        XCTAssertFalse(portrait.isFlexLaptopMode)

        let landscape = DuoLayoutPolicy.resolve(
            isDuoHardware: true,
            hingeStatus: .fullyOpen,
            size: duoInnerLandscape,
            activeTabIsDesktop: false
        )
        XCTAssertEqual(landscape.displaySurface, .duoInnerFull)
        XCTAssertTrue(landscape.isLandscape)
        XCTAssertEqual(landscape.navigationPlacement, .trailingRail)
        XCTAssertFalse(landscape.isFlexLaptopMode)
    }

    func testDuoInnerHalfFoldedActivatesFlexLaptopInPortraitAndRightRailInLandscape() {
        let halfPortrait = DuoLayoutPolicy.resolve(
            isDuoHardware: true,
            hingeStatus: .partiallyOpen,
            size: duoInnerPortrait,
            activeTabIsDesktop: false
        )
        XCTAssertEqual(halfPortrait.displaySurface, .duoInnerHalfFolded)
        XCTAssertFalse(halfPortrait.isLandscape)
        XCTAssertEqual(halfPortrait.navigationPlacement, .bottomBar)
        XCTAssertTrue(halfPortrait.isFlexLaptopMode)
        XCTAssertEqual(halfPortrait.hingeSplitRatio, 0.50, accuracy: 0.001)
        XCTAssertGreaterThan(halfPortrait.hingeGutterHeight, 0)

        let halfLandscape = DuoLayoutPolicy.resolve(
            isDuoHardware: true,
            hingeStatus: .partiallyOpen,
            size: duoInnerLandscape,
            activeTabIsDesktop: false
        )
        XCTAssertEqual(halfLandscape.displaySurface, .duoInnerHalfFolded)
        XCTAssertTrue(halfLandscape.isLandscape)
        XCTAssertEqual(halfLandscape.navigationPlacement, .trailingRail)
        XCTAssertFalse(halfLandscape.isFlexLaptopMode)
    }

    func testDuoHardwareBeforeFirstHingeCallbackInfersOuterVsInnerFromViewportShortSide() {
        let outerGuess = DuoLayoutPolicy.resolve(
            isDuoHardware: true,
            hingeStatus: .unknown,
            size: duoOuterPortrait,
            activeTabIsDesktop: false
        )
        XCTAssertEqual(outerGuess.displaySurface, .duoOuter)
        XCTAssertEqual(outerGuess.navigationPlacement, .trailingRail)

        let innerPortraitGuess = DuoLayoutPolicy.resolve(
            isDuoHardware: true,
            hingeStatus: .unknown,
            size: duoInnerPortrait,
            activeTabIsDesktop: false
        )
        XCTAssertEqual(innerPortraitGuess.displaySurface, .duoInnerFull)
        XCTAssertEqual(innerPortraitGuess.navigationPlacement, .bottomBar)

        let innerLandscapeGuess = DuoLayoutPolicy.resolve(
            isDuoHardware: true,
            hingeStatus: .unknown,
            size: duoInnerLandscape,
            activeTabIsDesktop: false
        )
        XCTAssertEqual(innerLandscapeGuess.displaySurface, .duoInnerFull)
        XCTAssertEqual(innerLandscapeGuess.navigationPlacement, .trailingRail)
    }

    func testStandardIPhoneAndIPadPreserveExistingNavigationPlacement() {
        let phonePortrait = DuoLayoutPolicy.resolve(
            isDuoHardware: false,
            hingeStatus: .unavailable,
            size: standardPhonePortrait,
            activeTabIsDesktop: false
        )
        XCTAssertEqual(phonePortrait.displaySurface, .standard)
        XCTAssertEqual(phonePortrait.navigationPlacement, .bottomBar)
        XCTAssertFalse(phonePortrait.isFlexLaptopMode)

        let phoneDesktopLandscape = DuoLayoutPolicy.resolve(
            isDuoHardware: false,
            hingeStatus: .unavailable,
            size: standardPhoneLandscape,
            activeTabIsDesktop: true
        )
        XCTAssertEqual(phoneDesktopLandscape.navigationPlacement, .leadingRail)
        XCTAssertFalse(phoneDesktopLandscape.isFlexLaptopMode)

        let ipadLandscapeTabs = DuoLayoutPolicy.resolve(
            isDuoHardware: false,
            hingeStatus: .unavailable,
            size: ipadLandscape,
            activeTabIsDesktop: false
        )
        XCTAssertEqual(ipadLandscapeTabs.displaySurface, .standard)
        XCTAssertEqual(ipadLandscapeTabs.navigationPlacement, .bottomBar)

        let ipadPortraitTabs = DuoLayoutPolicy.resolve(
            isDuoHardware: false,
            hingeStatus: .unavailable,
            size: ipadPortrait,
            activeTabIsDesktop: false
        )
        XCTAssertEqual(ipadPortraitTabs.navigationPlacement, .bottomBar)
    }

    func testHardwareIdentifierDetectionRecognizesIPhone19_4() {
        XCTAssertTrue(DuoLayoutPolicy.isDuoModelIdentifier("iPhone19,4"))
        XCTAssertFalse(DuoLayoutPolicy.isDuoModelIdentifier("iPhone18,2"))
        XCTAssertFalse(DuoLayoutPolicy.isDuoModelIdentifier("iPad16,6"))
    }

    func testVerticalBarMetricsResolvesDuoOuterTrailingControlRegionAndOcclusionAxis() {
        let cameraAndStatus = CGRect(x: 398, y: 29, width: 40, height: 125)
        let metrics = DuoLayoutPolicy.resolveVerticalBarMetrics(
            verticalBarEdge: .trailing,
            windowSize: duoOuterPortrait,
            safeAreaInsets: UIEdgeInsets(top: 0, left: 0, bottom: 0, right: 84.33),
            occlusionRects: [cameraAndStatus],
            isDuoOuterFallback: true
        )
        XCTAssertTrue(metrics.isActive)
        XCTAssertEqual(metrics.edge, .trailing)
        XCTAssertEqual(metrics.stripWidth, 84.33, accuracy: 0.01)
        XCTAssertEqual(metrics.topOcclusionMaxY, 154, accuracy: 0.01)
        // Center X of camera/status is 418 -> 466 - 418 = 48 pt from trailing screen edge.
        XCTAssertEqual(metrics.resolvedAxisOffsetFromOuterEdge, 48, accuracy: 0.01)

        // Fallback before verticalBarEdge trait arrives still detects outer trailing control strip.
        let fallback = DuoLayoutPolicy.resolveVerticalBarMetrics(
            verticalBarEdge: .none,
            windowSize: duoOuterPortrait,
            safeAreaInsets: UIEdgeInsets(top: 0, left: 0, bottom: 0, right: 84.33),
            occlusionRects: [],
            isDuoOuterFallback: true
        )
        XCTAssertTrue(fallback.isActive)
        XCTAssertEqual(fallback.edge, .trailing)
        XCTAssertEqual(fallback.resolvedAxisOffsetFromOuterEdge, 48, accuracy: 0.5)

        // Leading vertical bar (180-degree rotated / RTL) resolves leading strip cleanly.
        let leading = DuoLayoutPolicy.resolveVerticalBarMetrics(
            verticalBarEdge: .leading,
            windowSize: duoOuterPortrait,
            safeAreaInsets: UIEdgeInsets(top: 0, left: 84, bottom: 0, right: 0),
            occlusionRects: [CGRect(x: 28, y: 29, width: 40, height: 125)],
            isDuoOuterFallback: true
        )
        XCTAssertTrue(leading.isActive)
        XCTAssertEqual(leading.edge, .leading)
        XCTAssertEqual(leading.resolvedAxisOffsetFromOuterEdge, 48, accuracy: 0.01)

        // Standard iPhone / inner display with no vertical bar inset reports inactive.
        let inner = DuoLayoutPolicy.resolveVerticalBarMetrics(
            verticalBarEdge: .none,
            windowSize: duoInnerLandscape,
            safeAreaInsets: UIEdgeInsets(top: 0, left: 0, bottom: 20, right: 0),
            occlusionRects: [],
            isDuoOuterFallback: false
        )
        XCTAssertFalse(inner.isActive)
        XCTAssertEqual(inner.edge, .none)
    }

    func testAgentKindResolveAllDeduplicatesMultiModelSessions() {
        let multi = AgentKind.resolveAll(
            agentsUsed: ["claude-ui", "codex", "antigravity", "claude"],
            agent: "codex-ui",
            title: "Multi"
        )
        XCTAssertEqual(multi, [.claude, .codex, .antigravity])

        // Switching active agent without conversing must NOT stack the uncommitted agent onto conversed `agentsUsed`.
        let conversedOnly = AgentKind.resolveAll(
            agentsUsed: ["claude"],
            agent: "antigravity-ui",
            title: "Switched Only"
        )
        XCTAssertEqual(conversedOnly, [.claude])

        let single = AgentKind.resolveAll(agentsUsed: nil, agent: "agy", title: "Antigravity")
        XCTAssertEqual(single, [.antigravity])
    }
}
