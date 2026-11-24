import CoreGraphics
import Foundation
import XCTest
@testable import VibeWorkspace

final class WorkspaceTests: XCTestCase {
    let screen = CGRect(x: 0, y: 0, width: 1000, height: 600)

    /// Every block exactly once in the tree and once among the windows: what every operation must leave behind.
    func assertConsistent(_ w: Workspace, file: StaticString = #filePath, line: UInt = #line) {
        let ids = w.blocks.map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count, "unique block ids", file: file, line: line)
        XCTAssertEqual((w.tree?.leaves ?? []).sorted { $0.uuidString < $1.uuidString }, ids.sorted { $0.uuidString < $1.uuidString },
                       "tree holds exactly the blocks", file: file, line: line)
        XCTAssertEqual(w.windows.map(\.id).sorted { $0.uuidString < $1.uuidString }, ids.sorted { $0.uuidString < $1.uuidString },
                       "windows hold exactly the blocks", file: file, line: line)
        let desktopsByComputer = Dictionary(grouping: w.blocks.filter { $0.kind.isDesktop }, by: \.computerID)
        for (_, group) in desktopsByComputer {
            XCTAssertLessThanOrEqual(group.count, 1, "at most one desktop per computer", file: file, line: line)
        }
        let sessionPairs = w.blocks.compactMap { b -> String? in
            guard let sid = b.kind.terminalSessionID else { return nil }
            return "\(b.computerID?.uuidString ?? "primary"):\(sid)"
        }
        XCTAssertEqual(Set(sessionPairs).count, sessionPairs.count, "no terminal in two blocks on the same computer", file: file, line: line)
        func ratios(_ node: SplitNode?) -> [Double] {
            guard case .split(_, let r, let a, let b)? = node else { return [] }
            return [r] + ratios(a) + ratios(b)
        }
        for r in ratios(w.tree) {
            XCTAssertTrue(r >= Workspace.minRatio && r <= 1 - Workspace.minRatio, "ratio \(r) within limits", file: file, line: line)
        }
        for window in w.windows {
            XCTAssertTrue(CGRect(x: 0, y: 0, width: 1, height: 1).insetBy(dx: -1e-9, dy: -1e-9).contains(window.frame),
                          "window inside the workspace: \(window.frame)", file: file, line: line)
        }
    }

    // MARK: adding and removing

    func testAddingSplitsTheFocusedBlockAndFocusesTheNewOne() {
        var w = Workspace.starting(with: .terminal(sessionID: "s1"))
        let first = w.blocks[0].id
        let second = w.add(.files(path: nil))!
        XCTAssertEqual(w.focused, second)
        XCTAssertEqual(w.tree, .split(.horizontal, ratio: 0.5, first: .leaf(first), second: .leaf(second)))
        let third = w.add(.desktop, edge: .bottom)!
        // The focused block (second) was split, not the first one.
        XCTAssertEqual(w.tree, .split(.horizontal, ratio: 0.5, first: .leaf(first),
                                      second: .split(.vertical, ratio: 0.5, first: .leaf(second), second: .leaf(third))))
        assertConsistent(w)
    }

    func testFramesShareTheSpaceAndLeaveTheGap() {
        var w = Workspace.starting(with: .terminal(sessionID: nil))
        let a = w.blocks[0].id
        let b = w.add(.files(path: nil))!
        let layout = w.tiledLayout(in: screen, gap: 10)
        XCTAssertEqual(layout.frame(of: a), CGRect(x: 0, y: 0, width: 495, height: 600))
        XCTAssertEqual(layout.frame(of: b), CGRect(x: 505, y: 0, width: 495, height: 600))
        XCTAssertEqual(layout.dividers.count, 1)
        XCTAssertEqual(layout.dividers[0].frame, CGRect(x: 495, y: 0, width: 10, height: 600))
    }

    func testASecondDesktopAndTooManyBlocksAreRefused() {
        var w = Workspace.starting(with: .desktop)
        XCTAssertFalse(w.canAdd(.desktop))
        XCTAssertNil(w.add(.desktop))
        for _ in 1..<Workspace.maxBlocks { XCTAssertNotNil(w.add(.terminal(sessionID: nil))) }
        XCTAssertNil(w.add(.terminal(sessionID: nil)), "the limit")
        XCTAssertEqual(w.blocks.count, Workspace.maxBlocks)
        assertConsistent(w)
    }

    func testRemovingABlockGivesItsSpaceToItsSibling() {
        var w = Workspace.starting(with: .terminal(sessionID: nil))
        let a = w.blocks[0].id
        let b = w.add(.files(path: nil))!
        let c = w.add(.terminal(sessionID: nil), beside: b, edge: .bottom)!
        w.toggleMaximised(c)
        w.remove(c)
        XCTAssertNil(w.maximised)
        XCTAssertNil(w.focused)
        XCTAssertEqual(w.tree, .split(.horizontal, ratio: 0.5, first: .leaf(a), second: .leaf(b)))
        w.remove(a)
        XCTAssertEqual(w.tree, .leaf(b))
        XCTAssertEqual(w.tiledLayout(in: screen).frame(of: b), screen)
        w.remove(b)
        XCTAssertNil(w.tree)
        XCTAssertTrue(w.windows.isEmpty)
        assertConsistent(w)
    }

    func testATerminalIsNeverInTwoBlocks() {
        var w = Workspace.starting(with: .terminal(sessionID: "s1"))
        let a = w.blocks[0].id
        let b = w.add(.terminal(sessionID: "s1"))!
        XCTAssertEqual(w.block(b)?.kind, .terminal(sessionID: nil), "added empty, the app picks another")
        XCTAssertFalse(w.setTerminal(b, sessionID: "s1"))
        XCTAssertTrue(w.setTerminal(b, sessionID: "s2"))
        XCTAssertTrue(w.setTerminal(a, sessionID: "s1"), "a block may be set to what it already shows")
        XCTAssertTrue(w.setTerminal(a, sessionID: nil))
        XCTAssertTrue(w.setTerminal(b, sessionID: "s1"), "free again")
        XCTAssertEqual(w.holder(of: "s1"), b)
        let files = w.add(.files(path: nil))!
        XCTAssertFalse(w.setTerminal(files, sessionID: "s9"), "not a terminal block")
        w.setFilesPath(files, path: "/tmp")
        XCTAssertEqual(w.block(files)?.kind, .files(path: "/tmp"))
    }

    // MARK: tiled

    func testDraggingADividerChangesThatSplitOnlyAndIsClamped() {
        var w = Workspace.starting(with: .terminal(sessionID: nil))
        let a = w.blocks[0].id
        let b = w.add(.files(path: nil))!
        let c = w.add(.terminal(sessionID: nil), beside: b, edge: .bottom)!
        let inner = w.tiledLayout(in: screen, gap: 0).dividers.first { $0.path == [.second] }!
        XCTAssertEqual(inner.axis, .vertical)
        // Drag the inner divider to y = 150 of the 600 high right column: a quarter.
        w.setRatio(inner.ratio(at: CGPoint(x: 700, y: 150)), at: inner.path)
        let layout = w.tiledLayout(in: screen, gap: 0)
        XCTAssertEqual(layout.frame(of: b)?.height ?? 0, 150, accuracy: 0.001)
        XCTAssertEqual(layout.frame(of: c)?.minY ?? 0, 150, accuracy: 0.001)
        XCTAssertEqual(layout.frame(of: a)?.width ?? 0, 500, accuracy: 0.001, "the outer split is untouched")
        // Dragged past the edge: stops at the minimum share.
        w.setRatio(inner.ratio(at: CGPoint(x: 700, y: -500)), at: inner.path)
        XCTAssertEqual(w.tiledLayout(in: screen, gap: 0).frame(of: b)?.height ?? 0, 600 * Workspace.minRatio, accuracy: 0.001)
        w.setRatio(.nan, at: [])
        XCTAssertEqual(w.tiledLayout(in: screen, gap: 0).frame(of: a)?.width ?? 0, 500, accuracy: 0.001, "a NaN ratio becomes half")
    }

    func testTheDividerRatioAccountsForTheGap() {
        var w = Workspace.starting(with: .terminal(sessionID: nil))
        let a = w.blocks[0].id
        w.add(.files(path: nil))
        let divider = w.tiledLayout(in: screen, gap: 10).dividers[0]
        // A finger on the middle of the divider where it is now must not move it.
        XCTAssertEqual(divider.ratio(at: CGPoint(x: divider.frame.midX, y: 300)), 0.5, accuracy: 1e-9)
        w.setRatio(divider.ratio(at: CGPoint(x: 300, y: 300)), at: [])
        XCTAssertEqual(w.tiledLayout(in: screen, gap: 10).frame(of: a)?.maxX ?? 0, 295, accuracy: 0.001, "divider centred on the finger")
    }

    func testDockingMovesABlockToAnEdgeOfAnother() {
        var w = Workspace.starting(with: .terminal(sessionID: nil))
        let a = w.blocks[0].id
        let b = w.add(.files(path: nil))!
        let c = w.add(.terminal(sessionID: nil), beside: b, edge: .bottom)!
        w.dock(a, onto: c, edge: .bottom)
        XCTAssertEqual(w.tree, .split(.vertical, ratio: 0.5, first: .leaf(b),
                                      second: .split(.vertical, ratio: 0.5, first: .leaf(c), second: .leaf(a))))
        let before = w
        w.dock(a, onto: a, edge: .top)
        XCTAssertEqual(w, before, "dropped onto itself: nothing")
        w.dock(b, onto: c, edge: .leading)
        XCTAssertEqual(w.tree?.leaves, [b, c, a])
        assertConsistent(w)
    }

    func testTheDropTargetIsTheNearestEdgeOfTheBlockUnderTheFinger() {
        var w = Workspace.starting(with: .terminal(sessionID: nil))
        let a = w.blocks[0].id
        let b = w.add(.files(path: nil))!
        let layout = w.tiledLayout(in: screen, gap: 0)
        XCTAssertEqual(layout.dropTarget(at: CGPoint(x: 20, y: 300))?.edge, .leading)
        XCTAssertEqual(layout.dropTarget(at: CGPoint(x: 250, y: 580))?.edge, .bottom)
        XCTAssertEqual(layout.dropTarget(at: CGPoint(x: 250, y: 10))?.id, a)
        XCTAssertEqual(layout.dropTarget(at: CGPoint(x: 990, y: 300))?.edge, .trailing)
        XCTAssertEqual(layout.dropTarget(at: CGPoint(x: 990, y: 300))?.id, b)
        XCTAssertNil(layout.dropTarget(at: CGPoint(x: 2000, y: 300)))
    }

    func testArrangementsGiveEqualShares() {
        var w = Workspace(mode: .windows)
        let ids = (0..<4).map { _ in w.add(.terminal(sessionID: nil))! }
        w.arrange(.grid)
        XCTAssertEqual(w.mode, .tiled, "an arrangement is a tiled layout")
        var layout = w.tiledLayout(in: screen, gap: 0)
        XCTAssertEqual(layout.frame(of: ids[0]), CGRect(x: 0, y: 0, width: 500, height: 300))
        XCTAssertEqual(layout.frame(of: ids[3]), CGRect(x: 500, y: 300, width: 500, height: 300))
        w.arrange(.columns)
        layout = w.tiledLayout(in: screen, gap: 0)
        for (i, id) in ids.enumerated() { XCTAssertEqual(layout.frame(of: id)?.minX ?? -1, CGFloat(i) * 250, accuracy: 0.001) }
        w.arrange(.mainAndStack)
        layout = w.tiledLayout(in: screen, gap: 0)
        XCTAssertEqual(layout.frame(of: ids[0]), CGRect(x: 0, y: 0, width: 500, height: 600))
        XCTAssertEqual(layout.frame(of: ids[2])?.minY ?? -1, 200, accuracy: 0.001)
        w.arrange(.rows)
        XCTAssertEqual(w.tiledLayout(in: screen, gap: 0).frame(of: ids[3])?.minY ?? -1, 450, accuracy: 0.001)
        // Five in a grid: the last row has one block, full width.
        w.add(.files(path: nil))
        w.arrange(.grid)
        XCTAssertEqual(w.tiledLayout(in: screen, gap: 0).frame(of: w.tree!.leaves.last!)?.width, 1000)
        assertConsistent(w)
    }

    func testAnUprightPhoneStacksTheBlocksInOrder() {
        var w = Workspace.starting(with: .terminal(sessionID: nil))
        let a = w.blocks[0].id
        let b = w.add(.files(path: nil))!
        let c = w.add(.desktop, beside: a, edge: .leading)!
        let phone = CGRect(x: 0, y: 0, width: 390, height: 700)
        let layout = w.tiledLayout(in: phone, gap: 10, stacked: true)
        XCTAssertEqual(layout.frames.map(\.id), [c, a, b], "the tree's reading order")
        XCTAssertEqual(layout.frames.map(\.frame.height), [226.66666666666666, 226.66666666666666, 226.66666666666666].map { CGFloat($0) })
        XCTAssertEqual(layout.frames[2].frame.maxY, 700, accuracy: 0.001)
        XCTAssertTrue(layout.dividers.isEmpty)
    }

    func testAMaximisedBlockFillsTheWorkspaceInBothModes() {
        var w = Workspace.starting(with: .terminal(sessionID: nil))
        let b = w.add(.files(path: nil))!
        w.minimise(b)
        w.toggleMaximised(b)
        XCTAssertEqual(w.window(b)?.minimised, false, "maximising a minimised window brings it back")
        XCTAssertEqual(w.tiledLayout(in: screen).frames, [.init(id: b, frame: screen)])
        w.mode = .windows
        XCTAssertEqual(w.windowLayout(in: screen), [.init(id: b, frame: screen)])
        w.toggleMaximised(b)
        XCTAssertNil(w.maximised)
        XCTAssertEqual(w.windowLayout(in: screen).count, 2)
    }

    // MARK: windows

    func testWindowsMoveAndResizeButStayInsideAndUsable() {
        var w = Workspace(mode: .windows)
        let a = w.add(.terminal(sessionID: nil))!
        w.moveWindow(a, to: CGPoint(x: 0.9, y: -3))
        let moved = w.window(a)!.frame
        XCTAssertEqual(moved.maxX, 1, accuracy: 1e-9, "pushed back inside")
        XCTAssertEqual(moved.minY, 0)
        w.moveWindow(a, to: .zero)
        w.resizeWindow(a, to: CGSize(width: 0.01, height: 5), minimum: CGSize(width: 0.3, height: 0))
        XCTAssertEqual(w.window(a)!.frame.size, CGSize(width: 0.3, height: 1), "at least the minimum, at most the workspace")
        w.resizeWindow(a, to: CGSize(width: 0.3, height: 0.3))
        w.moveWindow(a, to: CGPoint(x: 0.5, y: 0.5))
        w.resizeWindow(a, to: CGSize(width: 0.9, height: 0.9))
        XCTAssertEqual(w.window(a)!.frame, CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5), "a resize does not cross the edge")
        w.resizeWindow(a, to: CGSize(width: CGFloat.nan, height: CGFloat.infinity))
        XCTAssertEqual(w.window(a)!.frame, CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5), "garbage sizes change nothing")
        let placed = w.windowLayout(in: CGRect(x: 0, y: 100, width: 1000, height: 600))
        XCTAssertEqual(placed, [.init(id: a, frame: CGRect(x: 500, y: 400, width: 500, height: 300))])
        assertConsistent(w)
    }

    func testFocusRaisesAndMinimisedWindowsGoToTheDock() {
        var w = Workspace(mode: .windows)
        let a = w.add(.terminal(sessionID: nil))!
        let b = w.add(.files(path: nil))!
        XCTAssertEqual(w.windows.map(\.id), [a, b])
        XCTAssertNotEqual(w.window(a)!.frame, w.window(b)!.frame, "new windows are cascaded, not stacked exactly")
        w.focus(a)
        XCTAssertEqual(w.windows.map(\.id), [b, a], "focused window on top")
        w.minimise(a)
        XCTAssertNil(w.focused)
        XCTAssertEqual(w.minimisedIDs, [a])
        XCTAssertEqual(w.windowLayout(in: screen).map(\.id), [b])
        w.restore(a)
        XCTAssertEqual(w.focused, a)
        XCTAssertEqual(w.windows.last?.id, a)
        XCTAssertTrue(w.minimisedIDs.isEmpty)
    }

    func testFocusInTiledModeDoesNotReorderWindows() {
        var w = Workspace()
        let a = w.add(.terminal(sessionID: nil))!
        let b = w.add(.files(path: nil))!
        w.focus(a)
        XCTAssertEqual(w.windows.map(\.id), [a, b])
        w.focus(UUID())
        XCTAssertEqual(w.focused, a, "an unknown id changes nothing")
        w.focus(nil)
        XCTAssertNil(w.focused)
    }

    func testSwitchingModesKeepsBothLayouts() {
        var w = Workspace.starting(with: .terminal(sessionID: nil))
        let a = w.blocks[0].id
        let b = w.add(.files(path: nil))!
        w.setRatio(0.3, at: [])
        w.mode = .windows
        w.moveWindow(b, to: CGPoint(x: 0.2, y: 0.2))
        w.mode = .tiled
        XCTAssertEqual(w.tiledLayout(in: screen, gap: 0).frame(of: a)?.width ?? 0, 300, accuracy: 0.001)
        w.mode = .windows
        XCTAssertEqual(w.window(b)?.frame.origin, CGPoint(x: 0.2, y: 0.2))
    }

    // MARK: file format

    func testSavedAndReadBackUnchanged() throws {
        var w = Workspace.starting(with: .terminal(sessionID: "s1"))
        let b = w.add(.files(path: "/Users/me"))!
        w.add(.desktop, beside: b, edge: .top)
        w.setRatio(0.3, at: [])
        w.mode = .windows
        w.moveWindow(b, to: CGPoint(x: 0.25, y: 0.125))
        w.minimise(b)
        let data = try JSONEncoder().encode(w)
        XCTAssertEqual(try JSONDecoder().decode(Workspace.self, from: data), w)
    }

    func testAFileFromANewerAppIsNotRead() throws {
        let json = #"{"version": 99, "blocks": [], "windows": [], "mode": "tiled"}"#
        XCTAssertThrowsError(try JSONDecoder().decode(Workspace.self, from: Data(json.utf8))) { error in
            XCTAssertEqual(error as? Workspace.FormatError, .newerVersion(99))
        }
    }

    func testABlockOfAnUnknownKindIsSkippedNotFatal() throws {
        let a = UUID(), n = UUID()
        let json = """
        {"version": 1, "mode": "tiled",
         "blocks": [{"id": "\(a)", "kind": {"terminal": {"sessionID": "s1"}}}, {"id": "\(n)", "kind": {"note": {"text": "hi"}}}],
         "tree": {"axis": "horizontal", "ratio": 0.5, "first": {"leaf": "\(a)"}, "second": {"leaf": "\(n)"}},
         "windows": []}
        """
        let w = try JSONDecoder().decode(Workspace.self, from: Data(json.utf8))
        XCTAssertEqual(w.blocks.map(\.id), [a])
        XCTAssertEqual(w.tree, .leaf(a), "the unknown block's leaf is gone too")
        assertConsistent(w)
    }

    func testADamagedFileOpensAsTheNearestValidWorkspace() throws {
        let a = UUID(), b = UUID(), d1 = UUID(), d2 = UUID(), ghost = UUID()
        let json = """
        {"version": 1, "mode": "sideways", "maximised": "\(ghost)", "focused": "\(ghost)",
         "blocks": [
           {"id": "\(a)", "kind": {"terminal": {"sessionID": "s1"}}},
           {"id": "\(a)", "kind": {"files": {}}},
           {"id": "\(b)", "kind": {"terminal": {"sessionID": "s1"}}},
           {"id": "\(d1)", "kind": {"desktop": {}}},
           {"id": "\(d2)", "kind": {"desktop": {}}}],
         "tree": {"axis": "vertical", "ratio": 7, "first": {"leaf": "\(a)"},
                  "second": {"axis": "horizontal", "ratio": 0.5, "first": {"leaf": "\(ghost)"}, "second": {"leaf": "\(b)"}}},
         "windows": [{"id": "\(a)", "frame": [[-5, 0.9], [3, 0.5]], "minimised": false},
                     {"id": "\(ghost)", "frame": [[0, 0], [0.5, 0.5]], "minimised": false}]}
        """
        let w = try JSONDecoder().decode(Workspace.self, from: Data(json.utf8))
        XCTAssertEqual(w.blocks.map(\.id), [a, b, d1], "repeated id and second desktop dropped")
        XCTAssertEqual(w.block(b)?.kind, .terminal(sessionID: nil), "the terminal already shown by a is emptied")
        XCTAssertEqual(w.mode, .tiled, "an unknown mode falls back")
        XCTAssertNil(w.maximised)
        XCTAssertNil(w.focused)
        XCTAssertEqual(w.tree?.leaves.first, a)
        if case .split(_, let ratio, _, _)? = w.tree { XCTAssertEqual(ratio, 1 - Workspace.minRatio) } else { XCTFail("a split") }
        XCTAssertEqual(w.window(a)?.frame, CGRect(x: 0, y: 0.5, width: 1, height: 0.5))
        assertConsistent(w)
    }

    func testMaxBlocksEnforcedEvenFromAFile() throws {
        let ids = (0..<(Workspace.maxBlocks + 3)).map { _ in UUID() }
        let blocks = ids.map { #"{"id": "\#($0)", "kind": {"terminal": {}}}"# }.joined(separator: ",")
        let json = #"{"version": 1, "blocks": [\#(blocks)], "windows": []}"#
        let w = try JSONDecoder().decode(Workspace.self, from: Data(json.utf8))
        XCTAssertEqual(w.blocks.map(\.id), Array(ids.prefix(Workspace.maxBlocks)))
        assertConsistent(w)
    }

    func testTabsModeGivesActiveTabFullScreenAndKeepsOthersHiddenAtFullSize() {
        var w = Workspace(mode: .tabs)
        let a = w.add(.terminal(sessionID: "s1"))!
        let b = w.add(.terminal(sessionID: "s2"))!
        XCTAssertEqual(w.tabLayout(in: screen), [.init(id: b, frame: screen)])
        XCTAssertEqual(w.hiddenPlacements(in: screen), [.init(id: a, frame: screen)])
        w.focus(a)
        XCTAssertEqual(w.tabLayout(in: screen), [.init(id: a, frame: screen)])
        XCTAssertEqual(w.hiddenPlacements(in: screen), [.init(id: b, frame: screen)])
    }

    func testHiddenBlocksKeepTheFrameTheyWouldHave() {
        var w = Workspace.starting(with: .terminal(sessionID: nil))
        let a = w.blocks[0].id
        let b = w.add(.files(path: nil))!
        XCTAssertTrue(w.hiddenPlacements(in: screen, gap: 0).isEmpty, "nothing hidden")
        let before = w.tiledLayout(in: screen, gap: 0).frame(of: b)
        w.toggleMaximised(a)
        XCTAssertEqual(w.hiddenPlacements(in: screen, gap: 0), [.init(id: b, frame: before!)], "behind the maximised block, same size")
        w.toggleMaximised(a)
        w.mode = .windows
        let window = w.windowLayout(in: screen).first { $0.id == b }!.frame
        w.minimise(b)
        XCTAssertEqual(w.hiddenPlacements(in: screen), [.init(id: b, frame: window)], "minimised, at its window frame")
        w.toggleMaximised(a)
        XCTAssertEqual(Set(w.hiddenPlacements(in: screen).map(\.id)), [b])
    }

    // MARK: stage 2 — multiple computers in one workspace

    func testMultipleComputersCanEachHaveADesktopAndSameTerminalID() throws {
        let macB = UUID()
        let linuxC = UUID()
        var w = Workspace.starting(with: .terminal(sessionID: "s1"))
        let primaryDesktop = w.add(.desktop)
        XCTAssertNotNil(primaryDesktop)
        XCTAssertFalse(w.canAdd(.desktop), "primary already has a desktop")
        XCTAssertTrue(w.canAdd(.desktop, on: macB), "second computer may have its own desktop")
        let macBDesktop = w.add(.desktop, on: macB)
        XCTAssertNotNil(macBDesktop)
        XCTAssertFalse(w.canAdd(.desktop, on: macB), "second desktop on macB refused")

        let macBTerm = w.add(.terminal(sessionID: "s1"), on: macB)
        XCTAssertNotNil(macBTerm)
        XCTAssertEqual(w.block(macBTerm!)?.kind, .terminal(sessionID: "s1"), "same session id allowed on a different computer")
        XCTAssertEqual(w.holder(of: "s1", on: nil), w.blocks[0].id)
        XCTAssertEqual(w.holder(of: "s1", on: macB), macBTerm)

        let linuxTerm = w.add(.terminal(sessionID: "s1"), on: linuxC)
        XCTAssertNotNil(linuxTerm)
        let primaryID = UUID()
        XCTAssertEqual(w.distinctComputers(default: primaryID), [primaryID, macB, linuxC])
        assertConsistent(w)

        // Round-trips cleanly through JSON and keeps computerIDs intact.
        let data = try JSONEncoder().encode(w)
        let decoded = try JSONDecoder().decode(Workspace.self, from: data)
        XCTAssertEqual(decoded, w)

        w.removeBlocks(on: macB)
        XCTAssertEqual(w.distinctComputers(default: primaryID), [primaryID, linuxC])
        assertConsistent(w)
    }

    func testSwitchingABlockComputerResetsSessionAndRespectsDesktopLimit() {
        let macB = UUID()
        var w = Workspace.starting(with: .terminal(sessionID: "s1"))
        let t = w.blocks[0].id
        let f = w.add(.files(path: "/Users/me"))!
        let d1 = w.add(.desktop)!
        let d2 = w.add(.desktop, on: macB)!

        XCTAssertTrue(w.setComputer(t, to: macB))
        XCTAssertEqual(w.block(t)?.computerID, macB)
        XCTAssertEqual(w.block(t)?.kind, .terminal(sessionID: nil), "terminal session cleared on computer switch")

        XCTAssertTrue(w.setComputer(f, to: macB))
        XCTAssertEqual(w.block(f)?.kind, .files(path: nil), "files path cleared on computer switch")

        XCTAssertFalse(w.setComputer(d1, to: macB), "macB already has a desktop block")
        XCTAssertEqual(w.block(d1)?.computerID, nil)
        XCTAssertEqual(w.block(d2)?.computerID, macB)
        assertConsistent(w)
    }

    // MARK: stage 3 — port pages and notes

    func testPortAndNoteBlocksUpdatePersistAndResetPortOnComputerSwitch() throws {
        let macB = UUID()
        var w = Workspace(mode: .tabs)
        let p = w.add(.port(number: 3000, path: "/dashboard"))!
        let n = w.add(.note(title: "Deploy Checklist", text: "1. Run tests\n2. Ship"))!
        XCTAssertTrue(w.block(n)?.kind.isNote == true)

        w.setPort(p, number: 5173, path: "/app")
        XCTAssertEqual(w.block(p)?.kind, .port(number: 5173, path: "/app"))

        w.setNote(n, title: "Release Notes", text: "All green")
        XCTAssertEqual(w.block(n)?.kind, .note(title: "Release Notes", text: "All green"))

        let data = try JSONEncoder().encode(w)
        let decoded = try JSONDecoder().decode(Workspace.self, from: data)
        XCTAssertEqual(decoded, w)

        XCTAssertTrue(w.setComputer(p, to: macB))
        XCTAssertEqual(w.block(p)?.kind, .port(number: nil, path: nil), "port cleared when moving to another computer")
        assertConsistent(w)
    }

    func testStackedScrollLayoutShowsThreePerScreenAndExpandsVerticallyForMore() {
        var w = Workspace(mode: .tiled)
        for i in 1...5 { w.add(.terminal(sessionID: "s\(i)")) }
        w.arrange(.rows)
        XCTAssertTrue(w.isVerticalStack)

        let viewport = CGRect(x: 3, y: 3, width: 387, height: 612)
        let layout = w.stackedScrollLayout(in: viewport, gap: 6, maxVisiblePerScreen: 3)
        XCTAssertEqual(layout.frames.count, 5)
        // Exactly 3 complete windows fill one screen: (612 - 12) / 3 = 200 pt each
        XCTAssertEqual(layout.frames[0].frame.height, 200, accuracy: 0.5)
        XCTAssertEqual(layout.frames[2].frame.maxY, viewport.maxY, accuracy: 0.5)
        // Remaining 2 windows sit cleanly below viewport.maxY
        XCTAssertGreaterThan(layout.frames[3].frame.minY, viewport.maxY)
        XCTAssertGreaterThan(layout.contentHeight, viewport.height)

        // Switching to grid is NOT a pure vertical stack
        w.arrange(.grid)
        XCTAssertFalse(w.isVerticalStack)
    }
}
