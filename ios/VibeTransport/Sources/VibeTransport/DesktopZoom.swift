import Foundation

/// A rectangle in percent of the computer's screen (the host's numbers) or in points.
public struct DesktopRect: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        (self.x, self.y, self.width, self.height) = (x, y, width, height)
    }

    public var midX: Double { x + width / 2 }
    public var midY: Double { y + height / 2 }

    /// `{x, y, w, h}` from the host. A window may reach over the edge of the screen; nothing is much larger than it.
    init?(wire any: Any?) {
        guard let d = any as? [String: Any], let x = WireNumber.double(d["x"], in: -1000...1000), let y = WireNumber.double(d["y"], in: -1000...1000),
              let w = WireNumber.double(d["w"], in: 0...1000), let h = WireNumber.double(d["h"], in: 0...1000) else { return nil }
        self.init(x: x, y: y, width: w, height: h)
    }
}

/// How the picture of a large screen is moved and enlarged on a small one, so that what matters can be hit and read. All sizes
/// are points on this device, except where they say "computer": points of the computer's screen.
public struct DesktopZoom: Equatable, Sendable {
    public struct Size: Equatable, Sendable {
        public var width: Double
        public var height: Double
        public init(width: Double, height: Double) { (self.width, self.height) = (width, height) }
    }

    public struct Point: Equatable, Sendable {
        public var x: Double
        public var y: Double
        public init(x: Double, y: Double) { (self.x, self.y) = (x, y) }
    }

    /// What is smaller than this is missed by a finger too often.
    public static let smallestTarget = 14.0
    /// What such a target is enlarged to, if that does not take more than `largestScale`.
    static let goodTarget = 30.0
    static let largestScale = 1.6
    /// Assumed for a thing whose size the computer does not know.
    static let usualControl = 22.0
    /// A line of text is enlarged to this height while somebody types...
    static let goodLine = 15.0
    /// ...unless it is at least this high already.
    static let readableLine = 11.0
    static let largestTypingScale = 1.2
    static let usualLine = 18.0
    /// A higher rectangle is not a line but a whole field, whose caret the computer does not know.
    static let highestLine = 60.0

    /// The computer's screen in its own points, and the window on this device that shows it.
    public var computer: Size
    public var view: Size

    public init(computer: Size, view: Size) { (self.computer, self.view) = (computer, view) }

    private var isValid: Bool {
        [computer.width, computer.height, view.width, view.height].allSatisfy { $0.isFinite && $0 > 0 }
    }

    /// What a click sends along: the size below which the computer asks to zoom first, in percent of its screen. Nil when there is
    /// no need to ask, because everything is at least as large here as on the computer.
    /// - Parameter scale: points here per point of the computer.
    public func smallestTarget(at scale: Double) -> Size? {
        guard isValid, scale.isFinite, scale > 0, scale < 1 else { return nil }
        return Size(width: Self.smallestTarget / scale / computer.width * 100, height: Self.smallestTarget / scale / computer.height * 100)
    }

    /// The scale that makes a target (percent; nil when unknown) easy to hit.
    public func scale(forTarget target: DesktopRect?, from current: Double) -> Double {
        var size = Self.usualControl
        if let target, isValid { size = max(min(target.width / 100 * computer.width, target.height / 100 * computer.height), 1) }
        return max(min(Self.goodTarget / size, Self.largestScale), current, 1)
    }

    /// The scale that makes a line of text (percent) readable; the one there is, when it already does.
    public func scale(forLine line: DesktopRect, from current: Double) -> Double {
        guard isValid else { return current }
        let height = line.height / 100 * computer.height
        let points = height >= 4 && height <= Self.highestLine ? height : Self.usualLine
        guard points * current < Self.readableLine else { return current }
        return max(min(Self.goodLine / points, Self.largestTypingScale), current)
    }

    /// The scale at which a window (percent) fills the view, not larger than the computer shows it and not smaller than the whole screen.
    public func scale(forWindow window: DesktopRect) -> Double {
        guard isValid, window.width > 0, window.height > 0 else { return 0 }
        let fit = min(view.width / computer.width, view.height / computer.height)
        return max(min(view.width / (window.width / 100 * computer.width), view.height / (window.height / 100 * computer.height), 1), fit)
    }

    /// The corner of the picture at the corner of the view, so that `point` (percent) lies at `anchor` in the view, without showing
    /// anything beyond the picture's edges. Along a side where the picture is smaller than the view it is 0.
    public func offset(of point: Point, at anchor: Point, scale: Double) -> Point {
        guard isValid, scale.isFinite, scale > 0 else { return Point(x: 0, y: 0) }
        func along(_ percent: Double, _ anchor: Double, _ picture: Double, _ view: Double) -> Double {
            min(max(percent / 100 * picture - anchor, 0), max(picture - view, 0))
        }
        return Point(x: along(point.x, anchor.x, computer.width * scale, view.width), y: along(point.y, anchor.y, computer.height * scale, view.height))
    }

    /// The same for the place where somebody types: nothing moves while it is well inside the view, and then only as far as needed,
    /// so that the picture does not run along with every letter. What lies before the caret is what one wants to see.
    public func offset(following caret: DesktopRect, from now: Point, scale: Double) -> Point {
        guard isValid, scale.isFinite, scale > 0 else { return now }
        // Of a whole field, its upper left corner: that is where the text begins.
        let isLine = caret.height / 100 * computer.height <= Self.highestLine
        let left = caret.x / 100 * computer.width * scale, top = caret.y / 100 * computer.height * scale
        let width = isLine ? caret.width / 100 * computer.width * scale : 0
        let height = (isLine ? caret.height / 100 * computer.height : Self.usualLine) * scale
        func along(_ start: Double, _ length: Double, _ now: Double, _ view: Double, _ picture: Double, before: Double, after: Double) -> Double {
            var offset = now
            if start < offset + view * before { offset = start - view * before }
            if start + length > offset + view * (1 - after) { offset = start + length - view * (1 - after) }
            return min(max(offset, 0), max(picture - view, 0))
        }
        return Point(x: along(left, width, now.x, view.width, computer.width * scale, before: 0.15, after: 0.2),
                     y: along(top, height, now.y, view.height, computer.height * scale, before: 0.2, after: 0.3))
    }
}

/// A window on the computer, in the order they lie on its screen, front first.
public struct DesktopWindow: Equatable, Sendable, Identifiable {
    public var id: Int
    public var app: String
    public var bundle: String
    /// Empty for an app without a window here.
    public var title: String
    public var isMinimized: Bool

    public init(id: Int, app: String, bundle: String = "", title: String, isMinimized: Bool = false) {
        (self.id, self.app, self.bundle, self.title, self.isMinimized) = (id, app, bundle, title, isMinimized)
    }

    public static let maxCount = 80

    static func list(wire any: Any?) -> [DesktopWindow]? {
        guard let rows = any as? [[String: Any]] else { return nil }
        return rows.prefix(maxCount).compactMap { row in
            guard let id = WireNumber.int(row["id"], in: 0...Int(Int32.max)), let app = row["app"] as? String else { return nil }
            return DesktopWindow(id: id, app: String(app.prefix(100)), bundle: String((row["bundle"] as? String ?? "").prefix(200)),
                                 title: String((row["title"] as? String ?? "").prefix(200)), isMinimized: row["minimized"] as? Bool == true)
        }
    }

    /// Our own app on the computer shows the conversation one comes from.
    static let ownBundle = "cc.9vibe.mac"

    /// The windows that belong to a project: their title has the name of one of its folders as a word of its own. Best first: one
    /// with the first name before one with the second, one on the screen before one in the Dock, then as they lie.
    /// - Parameter folders: full paths, the most exact one first.
    public static func belonging(to folders: [String], in windows: [DesktopWindow]) -> [DesktopWindow] {
        let names = folders.map { ($0 as NSString).lastPathComponent.lowercased() }.filter { $0.count > 1 && $0 != "~" }
        let ranked: [(Int, Int, DesktopWindow)] = windows.enumerated().compactMap { index, window in
            guard window.bundle != ownBundle, let name = names.firstIndex(where: { contains($0, in: window.title.lowercased()) }) else { return nil }
            return (name * 2 + (window.isMinimized ? 1 : 0), index, window)
        }
        return ranked.sorted { ($0.0, $0.1) < ($1.0, $1.1) }.map(\.2)
    }

    private static func contains(_ name: String, in title: String) -> Bool {
        func isPart(_ c: Character?) -> Bool { c.map { $0.isASCII && ($0.isLetter || $0.isNumber) || $0 == "_" || $0 == "-" } ?? false }
        var from = title.startIndex
        while let found = title.range(of: name, range: from..<title.endIndex) {
            let before = found.lowerBound > title.startIndex ? title[title.index(before: found.lowerBound)] : nil
            let after = found.upperBound < title.endIndex ? title[found.upperBound] : nil
            if !isPart(before), !isPart(after) { return true }
            from = title.index(after: found.lowerBound)
        }
        return false
    }
}
