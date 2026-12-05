import CoreGraphics
import Foundation

/// What the system's accessibility service says about one thing on the screen.
public struct ElementLook: Equatable, Sendable {
    public var role: String
    public var frame: CGRect?
    /// Has the action a click performs.
    public var canPress: Bool
    public var hasChildren: Bool

    public init(role: String, frame: CGRect?, canPress: Bool = false, hasChildren: Bool = false) {
        (self.role, self.frame, self.canPress, self.hasChildren) = (role, frame, canPress, hasChildren)
    }
}

/// What a finger would hit.
public enum HitTarget: Equatable, Sendable {
    /// Something to click, with its place on the screen.
    case control(CGRect)
    /// An app that does not say what is inside its window (many that are built on a browser).
    case unknown
    /// Nothing that has to be hit exactly: text, a window, an empty place.
    case background

    /// Clicking one of these does something.
    static let controls: Set<String> = [
        "AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton", "AXMenuItem", "AXMenuBarItem", "AXLink", "AXDisclosureTriangle",
        "AXIncrementor", "AXSlider", "AXColorWell", "AXTextField", "AXComboBox", "AXRow", "AXCell", "AXDockItem", "AXSwitch", "AXSplitter",
    ]
    static let places: Set<String> = ["AXTextArea", "AXWindow", "AXSheet", "AXDrawer", "AXApplication", "AXMenu", "AXMenuBar", "AXScrollBar", "AXWebArea"]
    static let containers: Set<String> = ["AXGroup", "AXUnknown", "AXWebArea", "AXScrollArea", "AXWindow"]

    /// `chain`: the thing under the finger, what it lies in, and so on outwards.
    public static func of(_ chain: [ElementLook]) -> HitTarget {
        for look in chain {
            if controls.contains(look.role) || (look.canPress && !places.contains(look.role)) {
                guard let frame = look.frame, frame.isUsable, frame.width > 0, frame.height > 0 else { return .unknown }
                return .control(frame)
            }
            if places.contains(look.role) { break }
        }
        guard let first = chain.first else { return .unknown }
        return containers.contains(first.role) && !first.hasChildren ? .unknown : .background
    }
}

public enum Caret {
    /// The answers of an app for the place of its caret can be empty, far away or as large as the whole text.
    public static func isPlausible(_ rect: CGRect, in field: CGRect?) -> Bool {
        guard [rect.minX, rect.minY, rect.width, rect.height].allSatisfy(\.isFinite), (4...200).contains(rect.height), (0...200).contains(rect.width) else { return false }
        guard let field else { return rect.origin != .zero }
        return field.insetBy(dx: -20, dy: -20).contains(CGPoint(x: rect.midX, y: rect.midY))
    }
}

/// A window somebody can ask for, as the viewer lists it.
public struct WindowLook: Equatable, Sendable {
    public var id: Int
    public var app: String
    public var bundle: String
    /// Empty for an app that has no window here (it may have one in another space).
    public var title: String
    public var frame: CGRect?
    public var isMinimized: Bool

    public init(id: Int, app: String, bundle: String, title: String, frame: CGRect?, isMinimized: Bool) {
        (self.id, self.app, self.bundle, self.title, self.frame, self.isMinimized) = (id, app, bundle, title, frame, isMinimized)
    }

    public static let maxTitle = 200
    public static let maxCount = 80

    /// The order of the list: as the windows lie on the screen, front first, then the ones that are not on it.
    public static func ordered(_ windows: [(pid: Int32, look: WindowLook)], onScreen: [(pid: Int32, frame: CGRect)]) -> [WindowLook] {
        func depth(_ window: (pid: Int32, look: WindowLook)) -> Int {
            guard let frame = window.look.frame, !window.look.isMinimized else { return .max }
            return onScreen.firstIndex { $0.pid == window.pid && isSame($0.frame, frame) } ?? onScreen.count
        }
        let sorted = windows.enumerated().map { (depth($0.element), $0.offset, $0.element.look) }.sorted { ($0.0, $0.1) < ($1.0, $1.1) }
        return Array(sorted.prefix(maxCount).map { $0.2 })
    }

    static func isSame(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 2 && abs(a.minY - b.minY) < 2 && abs(a.width - b.width) < 2 && abs(a.height - b.height) < 2
    }

    public var fields: [String: Any] {
        var out: [String: Any] = ["id": id, "app": String(app.prefix(Self.maxTitle)), "bundle": bundle, "title": String(title.prefix(Self.maxTitle)), "minimized": isMinimized]
        if let frame { out["rect"] = frame.numbers }
        return out
    }
}

extension CGRect {
    /// Points, to a tenth, which is how the host gets them.
    public var numbers: [Double] { [minX, minY, width, height].map { (Double($0) * 10).rounded() / 10 } }

    /// What another app says about its geometry can be anything; a number that is not finite would end this program when it is
    /// written out as JSON.
    public var isUsable: Bool { [minX, minY, width, height].allSatisfy { $0.isFinite && abs($0) < 1_000_000 } }
}
