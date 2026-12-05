import XCTest
import VibeTransport
@testable import WorkbenchCore

final class WorkbenchLayoutTests: XCTestCase {
    private let tabs: Set<String> = ["diff", "files", "files2", "review", "desktop", "quota"]

    private func freshStore() -> (WorkbenchLayoutStore, UserDefaults, String) {
        let suite = "WorkbenchLayoutTests.\(UUID().uuidString)"
        return (WorkbenchLayoutStore(suiteName: suite), UserDefaults(suiteName: suite)!, suite)
    }

    func testRoundTripKeepsEveryField() {
        let (store, _, suite) = freshStore()
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        var layout = WorkbenchLayout()
        layout.sidebarVisible = false
        layout.sidebarWidth = 300
        layout.inspectorVisible = true
        layout.inspectorWidth = 700
        layout.inspectorMaximized = true
        layout.inspectorTabs = ["review", "files", "files2"]
        layout.activeInspectorTab = "files"
        layout.dualFilesSplit = true
        layout.dualSplitRatio = 0.6
        layout.terminalOpenSessions = ["s1", "s2"]
        layout.terminalShare = 0.5
        store.save(layout)
        XCTAssertEqual(store.load(knownTabs: tabs), layout)
    }

    func testNothingSavedGivesDefaults() {
        let (store, _, suite) = freshStore()
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        XCTAssertEqual(store.load(knownTabs: tabs), WorkbenchLayout())
    }

    func testDamagedOrPartialDataFallsBackPerField() throws {
        let (store, defaults, suite) = freshStore()
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        defaults.set(Data("not json".utf8), forKey: WorkbenchLayoutStore.defaultKey)
        XCTAssertEqual(store.load(knownTabs: tabs), WorkbenchLayout())

        // An older copy with only some keys, one of them the wrong type.
        defaults.set(Data(#"{"sidebarWidth":"wide","terminalOpenSessions":["s1"],"inspectorWidth":800}"#.utf8),
                     forKey: WorkbenchLayoutStore.defaultKey)
        let loaded = store.load(knownTabs: tabs)
        XCTAssertEqual(loaded.sidebarWidth, WorkbenchLayout().sidebarWidth)
        XCTAssertEqual(loaded.terminalOpenSessions, ["s1"])

        // The first build kept one flag for every session; it is dropped, so no session opens with a terminal.
        defaults.set(Data(#"{"terminalOpen":true}"#.utf8), forKey: WorkbenchLayoutStore.defaultKey)
        XCTAssertEqual(store.load(knownTabs: tabs).terminalOpenSessions, [])
        XCTAssertEqual(loaded.inspectorWidth, 800)
    }

    func testSanitizedClampsSizesAndDropsUnknownOrRepeatedTabs() {
        var layout = WorkbenchLayout()
        layout.sidebarWidth = 5000
        layout.inspectorWidth = -3
        layout.dualSplitRatio = .nan
        layout.terminalShare = 0.01
        layout.inspectorTabs = ["review", "gone", "review", "diff"]
        layout.activeInspectorTab = "gone"
        layout.inspectorVisible = false
        layout.inspectorMaximized = true
        let out = layout.sanitized(knownTabs: tabs)
        XCTAssertEqual(out.sidebarWidth, WorkbenchLayout.sidebarWidthRange.upperBound)
        XCTAssertEqual(out.inspectorWidth, WorkbenchLayout.inspectorWidthRange.lowerBound)
        XCTAssertEqual(out.dualSplitRatio, WorkbenchLayout().dualSplitRatio)
        XCTAssertEqual(out.terminalShare, WorkbenchLayout.terminalShareRange.lowerBound)
        XCTAssertEqual(out.inspectorTabs, ["review", "diff"])
        XCTAssertNil(out.activeInspectorTab)
        XCTAssertFalse(out.inspectorMaximized)
    }

    func testOpenTerminalsAreUniqueNonEmptyAndCapped() {
        XCTAssertEqual(WorkbenchLayout.openTerminals(["a", "", "b", "a"]), ["b", "a"], "a repeat counts where it was last")
        let many = (0..<100).map { "s\($0)" }
        let kept = WorkbenchLayout.openTerminals(many)
        XCTAssertEqual(kept.count, WorkbenchLayout.maxOpenTerminals)
        XCTAssertEqual(kept.last, "s99", "the newest are kept")
        var layout = WorkbenchLayout()
        layout.terminalOpenSessions = ["x", "x", ""]
        XCTAssertEqual(layout.sanitized(knownTabs: tabs).terminalOpenSessions, ["x"])
    }

    func testActiveTabKeptWhenOpen() {
        var layout = WorkbenchLayout()
        layout.inspectorTabs = ["diff", "review"]
        layout.activeInspectorTab = "review"
        XCTAssertEqual(layout.sanitized(knownTabs: tabs).activeInspectorTab, "review")
    }
}

final class CompanionMergeTests: XCTestCase {
    private func row(_ id: String, of parent: String? = nil) -> TerminalSession.Summary {
        TerminalSession.Summary(id: id, name: id, companionOf: parent)
    }

    func testAListAskedBeforeTheCompanionExistedKeepsIt() {
        // The drawer just made "c1" for "p"; a list from before has neither.
        let (pairs, recent) = ComputerSession.mergeCompanions(list: [row("p")], recent: ["p": "c1"])
        XCTAssertEqual(pairs, ["p": "c1"], "the drawer must not think its shell is gone and make another")
        XCTAssertEqual(recent, ["p": "c1"])
    }

    func testRecentIsDroppedOnceAListHasIt() {
        let (pairs, recent) = ComputerSession.mergeCompanions(list: [row("p"), row("c1", of: "p")], recent: ["p": "c1"])
        XCTAssertEqual(pairs, ["p": "c1"])
        XCTAssertEqual(recent, [:])
    }

    func testAnOldHostListsItAsAnOrdinaryTerminal() {
        // A host without companions: the made terminal comes back with no companionOf.
        let (pairs, recent) = ComputerSession.mergeCompanions(list: [row("p"), row("c1")], recent: ["p": "c1"])
        XCTAssertEqual(pairs, [:], "it is not kept as the companion; ComputerSession then reports hostTooOld")
        XCTAssertEqual(recent, [:])
    }

    func testAShellThatEndedIsGone() {
        let (pairs, _) = ComputerSession.mergeCompanions(list: [row("p")], recent: [:])
        XCTAssertEqual(pairs, [:])
    }
}
