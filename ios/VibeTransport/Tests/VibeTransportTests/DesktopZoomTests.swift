import XCTest
@testable import VibeTransport

final class DesktopZoomTests: XCTestCase {
    /// A MacBook on an iPhone held upright, where the whole screen is a quarter of its size.
    private let zoom = DesktopZoom(computer: .init(width: 1500, height: 1000), view: .init(width: 375, height: 700))
    private let fit = 0.25

    private func rect(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> DesktopRect {
        DesktopRect(x: x / 15, y: y / 10, width: w / 15, height: h / 10)
    }

    func testSmallestTarget() {
        // 14 points here are 56 of the computer's at a quarter of its size.
        let smallest = zoom.smallestTarget(at: fit)
        XCTAssertEqual(smallest?.width ?? 0, 56 / 15, accuracy: 1e-9)
        XCTAssertEqual(smallest?.height ?? 0, 56 / 10, accuracy: 1e-9)
        XCTAssertNil(zoom.smallestTarget(at: 1), "as large as on the computer: nothing to ask")
        for bad in [0, -1, Double.nan, .infinity] { XCTAssertNil(zoom.smallestTarget(at: bad)) }
        XCTAssertNil(DesktopZoom(computer: .init(width: 0, height: 10), view: .init(width: 1, height: 1)).smallestTarget(at: 0.5))
    }

    func testScaleForATarget() {
        XCTAssertEqual(zoom.scale(forTarget: rect(0, 0, 300, 20), from: fit), 1.5, accuracy: 1e-9)
        XCTAssertEqual(zoom.scale(forTarget: rect(0, 0, 8, 8), from: fit), 1.6, "not larger than this, however small it is")
        XCTAssertEqual(zoom.scale(forTarget: nil, from: fit), 30.0 / 22, accuracy: 1e-9)
        XCTAssertEqual(zoom.scale(forTarget: rect(0, 0, 50, 50), from: fit), 1, "a second tap must not be asked for again")
        XCTAssertEqual(zoom.scale(forTarget: rect(0, 0, 20, 20), from: 3), 3, "never smaller than it is")
        // Whatever is withheld at one scale is large enough at the scale it asks for.
        for size in stride(from: 9.0, through: 55, by: 1) {
            let scale = zoom.scale(forTarget: rect(0, 0, size, size), from: fit)
            XCTAssertNil(zoom.smallestTarget(at: scale), "\(size)")
        }
    }

    func testScaleForTyping() {
        XCTAssertEqual(zoom.scale(forLine: rect(0, 0, 0, 20), from: fit), 0.75, accuracy: 1e-9)
        XCTAssertEqual(zoom.scale(forLine: rect(0, 0, 0, 20), from: 0.6), 0.6, "readable already")
        XCTAssertEqual(zoom.scale(forLine: rect(0, 0, 0, 10), from: fit), 1.2)
        XCTAssertEqual(zoom.scale(forLine: rect(0, 0, 900, 700), from: fit), 15.0 / 18, accuracy: 1e-9, "a whole field has usual lines")
    }

    func testScaleForAWindow() {
        XCTAssertEqual(zoom.scale(forWindow: rect(0, 0, 750, 500)), 0.5, accuracy: 1e-9)
        XCTAssertEqual(zoom.scale(forWindow: rect(0, 0, 100, 100)), 1)
        XCTAssertEqual(zoom.scale(forWindow: rect(0, 0, 3000, 2000)), fit)
    }

    func testOffsetKeepsThePointUnderTheFinger() {
        // At its own size the middle of the screen is at (750, 500); the finger is at (100, 300).
        XCTAssertEqual(zoom.offset(of: .init(x: 50, y: 50), at: .init(x: 100, y: 300), scale: 1), .init(x: 650, y: 200))
        XCTAssertEqual(zoom.offset(of: .init(x: 1, y: 1), at: .init(x: 100, y: 300), scale: 1), .init(x: 0, y: 0), "not beyond the edge")
        XCTAssertEqual(zoom.offset(of: .init(x: 100, y: 100), at: .init(x: 0, y: 0), scale: 1), .init(x: 1125, y: 300))
        XCTAssertEqual(zoom.offset(of: .init(x: 100, y: 100), at: .init(x: 0, y: 0), scale: 0.5), .init(x: 375, y: 0), "lower than the view")
        XCTAssertEqual(zoom.offset(of: .init(x: 50, y: 50), at: .init(x: 0, y: 0), scale: .nan), .init(x: 0, y: 0))
    }

    func testThePictureFollowsTheCaretOnlyWhenItLeaves() {
        let view = DesktopZoom(computer: .init(width: 1500, height: 1000), view: .init(width: 400, height: 300))
        func follow(_ x: Double, _ y: Double, from now: DesktopZoom.Point, height: Double = 20) -> DesktopZoom.Point {
            let o = view.offset(following: rect(x, y, 0, height), from: now, scale: 1)
            return .init(x: (o.x * 1000).rounded() / 1000, y: (o.y * 1000).rounded() / 1000)
        }
        let here = DesktopZoom.Point(x: 500, y: 400)
        XCTAssertEqual(follow(600, 500, from: here), here, "well inside")
        XCTAssertEqual(follow(819, 500, from: here), here)
        XCTAssertEqual(follow(850, 500, from: here), .init(x: 530, y: 400), "a fifth of the view stays free to the right")
        XCTAssertEqual(follow(510, 500, from: here), .init(x: 450, y: 400), "and some of what is before it to the left")
        XCTAssertEqual(follow(600, 650, from: here), .init(x: 500, y: 460))
        XCTAssertEqual(follow(600, 400, from: here), .init(x: 500, y: 340))
        XCTAssertEqual(follow(0, 0, from: here), .init(x: 0, y: 0))
        XCTAssertEqual(follow(1500, 980, from: here), .init(x: 1100, y: 700))
        let field = view.offset(following: rect(700, 600, 700, 400), from: here, scale: 1)
        XCTAssertEqual(field, .init(x: 500, y: 408), "a field whose caret is not known: where its text begins")
    }

    func testRectanglesFromTheHost() {
        XCTAssertEqual(DesktopRect(wire: ["x": -2, "y": 1.5, "w": 10, "h": 0]), DesktopRect(x: -2, y: 1.5, width: 10, height: 0))
        for bad: [String: Any] in [[:], ["x": 1, "y": 1, "w": 1], ["x": 1, "y": 1, "w": -1, "h": 1], ["x": Double.nan, "y": 1, "w": 1, "h": 1], ["x": "1", "y": 1, "w": 1, "h": 1e9]] {
            XCTAssertNil(DesktopRect(wire: bad))
        }
    }

    func testTheWindowsOfAProject() {
        func window(_ id: Int, _ title: String, minimized: Bool = false, bundle: String = "other") -> DesktopWindow {
            DesktopWindow(id: id, app: "App", bundle: bundle, title: title, isMinimized: minimized)
        }
        let windows = [window(1, "shop-old — notes.txt"), window(2, "Shop — main.swift", minimized: true), window(3, "~/code/shop (zsh)"),
                       window(4, "", bundle: "cc.9vibe.mac"), window(5, "Shop", bundle: "cc.9vibe.mac"), window(6, "workshop"), window(7, "index.js — shop — Code"),
                       window(8, "web - task")]
        func found(_ folders: String...) -> [Int] { DesktopWindow.belonging(to: folders, in: windows).map(\.id) }
        XCTAssertEqual(found("/Users/a/code/shop"), [3, 7, 2])
        XCTAssertEqual(found("/Users/a/worktrees/web", "/Users/a/code/shop"), [8, 3, 7, 2])
        XCTAssertEqual(found("/", "", "~"), [])
        XCTAssertEqual(DesktopWindow.belonging(to: ["/x/商店"], in: [window(1, "商店项目 — 微信")]).map(\.id), [1])
        XCTAssertNil(DesktopWindow.list(wire: NSNull()))
        XCTAssertEqual(DesktopWindow.list(wire: [["id": 3, "app": "A"], ["id": -1, "app": "A"], ["id": 4], ["id": 5, "app": "B", "bundle": "b", "title": "t", "minimized": true] as [String: Any]]),
                       [DesktopWindow(id: 3, app: "A", title: ""), DesktopWindow(id: 5, app: "B", bundle: "b", title: "t", isMinimized: true)])
        XCTAssertEqual(DesktopWindow.list(wire: (0..<500).map { ["id": $0, "app": "A"] })?.count, DesktopWindow.maxCount)
    }
}
