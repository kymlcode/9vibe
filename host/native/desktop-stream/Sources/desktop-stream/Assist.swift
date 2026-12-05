import AppKit
import ApplicationServices
import DesktopStreamCore
import Foundation

/// Answers what lies where on the screen, through the accessibility service: what a finger would hit, where the person types, and
/// which windows there are. It reads places, names of apps and titles of windows, never what is inside them.
///
/// Asks other apps, which may be slow or hang: nothing here runs on the queue of the pictures, and every question has a time limit.
final class Assist {
    private let output: OutputPipe
    // One each, so that a list of windows that takes long does not hold up a click.
    private let hits = DispatchQueue(label: "desktop-stream.hits", qos: .userInteractive, autoreleaseFrequency: .workItem)
    private let typing = DispatchQueue(label: "desktop-stream.typing", qos: .userInitiated, autoreleaseFrequency: .workItem)
    private let lists = DispatchQueue(label: "desktop-stream.windows", qos: .userInitiated, autoreleaseFrequency: .workItem)

    private static let hitTimeout: Float = 0.08
    private static let timeout: Float = 0.25
    private static let maxDepth = 6
    private static let typingInterval = 0.2
    private static let maxKeptWindows = 400

    init(output: OutputPipe) { self.output = output }

    // MARK: what a finger would hit

    func hit(_ point: CGPoint, for id: UInt32) {
        hits.async { [self] in
            switch target(at: point) {
            case .control(let frame): output.event(["event": "hit", "kind": "control", "rect": frame.numbers], to: id)
            case .unknown: output.event(["event": "hit", "kind": "unknown"], to: id)
            case .background: output.event(["event": "hit", "kind": "background"], to: id)
            }
        }
    }

    private func target(at point: CGPoint) -> HitTarget {
        guard AXIsProcessTrusted() else { return .background }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, Self.hitTimeout)
        var found: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &found) == .success, var element = found else { return .unknown }
        var chain: [ElementLook] = []
        let end = DispatchTime.now().uptimeNanoseconds + 100_000_000
        while chain.count < Self.maxDepth, DispatchTime.now().uptimeNanoseconds < end {
            AXUIElementSetMessagingTimeout(element, Self.hitTimeout)
            var actions: CFArray?
            AXUIElementCopyActionNames(element, &actions)
            var children: CFIndex = 0
            AXUIElementGetAttributeValueCount(element, kAXChildrenAttribute as CFString, &children)
            chain.append(ElementLook(role: element.string(kAXRoleAttribute) ?? "AXUnknown", frame: element.frame,
                                     canPress: (actions as? [String])?.contains(kAXPressAction) == true, hasChildren: children > 0))
            guard let parent = element.element(kAXParentAttribute) else { break }
            element = parent
        }
        return HitTarget.of(chain)
    }

    // MARK: where the person types

    private var watchers: Set<UInt32> = []
    private var timer: DispatchSourceTimer?
    private var field: (element: AXUIElement, number: Int)?
    private var lastTyping: TypingPlace?

    private struct TypingPlace: Equatable {
        var field: Int
        var rect: CGRect
        var isCaret: Bool
    }

    func watchTyping(_ on: Bool, for id: UInt32) {
        typing.async { [self] in
            guard on else {
                watchers.remove(id)
                if watchers.isEmpty { timer?.cancel(); timer = nil; field = nil; lastTyping = nil }
                return
            }
            watchers.insert(id)
            if timer == nil {
                let new = DispatchSource.makeTimerSource(queue: typing)
                new.schedule(deadline: .now(), repeating: Self.typingInterval, leeway: .milliseconds(20))
                new.setEventHandler { [weak self] in self?.lookAtTyping() }
                timer = new
                new.resume()
            } else {
                report(lastTyping, to: id)
            }
        }
    }

    private func lookAtTyping() {
        let now = typingPlace()
        guard now != lastTyping else { return }
        lastTyping = now
        for id in watchers { report(now, to: id) }
    }

    private func report(_ place: TypingPlace?, to id: UInt32) {
        guard let place else { return output.event(["event": "typing"], to: id) }
        output.event(["event": "typing", "field": place.field, "rect": place.rect.numbers, "caret": place.isCaret], to: id)
    }

    private func typingPlace() -> TypingPlace? {
        guard AXIsProcessTrusted() else { return nil }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, Self.timeout)
        var element = system.element(kAXFocusedUIElementAttribute)
        if element == nil, let app = system.element(kAXFocusedApplicationAttribute) {
            AXUIElementSetMessagingTimeout(app, Self.timeout)
            element = app.element(kAXFocusedUIElementAttribute)
        }
        guard let element else { return nil }
        AXUIElementSetMessagingTimeout(element, Self.timeout)
        let role = element.string(kAXRoleAttribute) ?? ""
        let selection = element.range(kAXSelectedTextRangeAttribute)
        guard selection != nil || ["AXTextField", "AXTextArea", "AXComboBox"].contains(role) else { return nil }
        let frame = element.frame
        let number: Int
        if let field, CFEqual(field.element, element) { number = field.number } else {
            number = (field?.number ?? 0) + 1
            field = (element, number)
        }
        if let caret = caret(of: element, at: selection, in: frame) { return TypingPlace(field: number, rect: caret, isCaret: true) }
        guard let frame, frame.width > 0, frame.height > 0 else { return nil }
        return TypingPlace(field: number, rect: frame, isCaret: false)
    }

    private func caret(of element: AXUIElement, at selection: CFRange?, in field: CGRect?) -> CGRect? {
        if let selection {
            let end = selection.location + selection.length
            if let rect = element.bounds(of: CFRange(location: end, length: 0)), Caret.isPlausible(rect, in: field) { return rect }
            // Some only know where a character is: the caret stands behind the one before it.
            if end > 0, let rect = element.bounds(of: CFRange(location: end - 1, length: 1)) {
                let caret = CGRect(x: rect.maxX, y: rect.minY, width: 0, height: rect.height)
                if Caret.isPlausible(caret, in: field) { return caret }
            }
        }
        // Text in web pages has markers instead of positions.
        guard let markers = element.value("AXSelectedTextMarkerRange"),
              let rect = element.rect("AXBoundsForTextMarkerRange", of: markers), Caret.isPlausible(rect, in: field) else { return nil }
        return rect
    }

    // MARK: windows

    /// What the numbers in the last lists stand for; a window is nil when the app has none here.
    private var kept: [Int: (app: pid_t, window: AXUIElement?)] = [:]
    private var lastNumber = 0

    func windows(for id: UInt32) {
        lists.async { [self] in
            guard AXIsProcessTrusted() else { return output.event(["event": "windows", "windows": [[String: Any]]()], to: id) }
            let onScreen = Self.windowPlaces([.optionOnScreenOnly, .excludeDesktopElements])
            let apps = Self.apps(onScreen.map(\.pid) + Self.windowPlaces([.optionAll, .excludeDesktopElements]).map(\.pid))
            var found = [[(AXUIElement, String, CGRect?, Bool)]](repeating: [], count: apps.count)
            found.withUnsafeMutableBufferPointer { slots in
                nonisolated(unsafe) let slots = slots
                DispatchQueue.concurrentPerform(iterations: apps.count) { i in slots[i] = Self.windows(of: apps[i].processIdentifier) }
            }
            if kept.count > Self.maxKeptWindows { kept = [:] }
            var all: [(pid: Int32, look: WindowLook)] = []
            for (app, windows) in zip(apps, found) {
                let pid = app.processIdentifier, name = app.localizedName ?? "", bundle = app.bundleIdentifier ?? ""
                func add(_ window: AXUIElement?, _ title: String, _ frame: CGRect?, _ isMinimized: Bool) {
                    lastNumber += 1
                    kept[lastNumber] = (pid, window)
                    all.append((pid, WindowLook(id: lastNumber, app: name, bundle: bundle, title: title, frame: frame, isMinimized: isMinimized)))
                }
                if windows.isEmpty { add(nil, "", nil, false) }
                for (window, title, frame, isMinimized) in windows { add(window, title, frame, isMinimized) }
            }
            output.event(["event": "windows", "windows": WindowLook.ordered(all, onScreen: onScreen).map(\.fields)], to: id)
        }
    }

    private static func windowPlaces(_ options: CGWindowListOption) -> [(pid: Int32, frame: CGRect)] {
        let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { window in
            guard window[kCGWindowLayer as String] as? Int == 0, let pid = window[kCGWindowOwnerPID as String] as? Int32,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary, let frame = CGRect(dictionaryRepresentation: bounds) else { return nil }
            return (pid, frame)
        }
    }

    /// The ones with an icon in the Dock. Asked one by one: the workspace's own list stands still in a process without a run loop.
    private static func apps(_ pids: [Int32]) -> [NSRunningApplication] {
        var seen: Set<Int32> = []
        return pids.filter { seen.insert($0).inserted }.compactMap { NSRunningApplication(processIdentifier: $0) }.filter { $0.activationPolicy == .regular }
    }

    private static func windows(of pid: pid_t) -> [(AXUIElement, String, CGRect?, Bool)] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, timeout)
        // An app that hangs halfway would hold up the whole list: what it said by then has to do.
        let deadline = Date().addingTimeInterval(1)
        return app.elements(kAXWindowsAttribute).prefix(WindowLook.maxCount).compactMap { window in
            guard Date() < deadline else { return nil }
            AXUIElementSetMessagingTimeout(window, timeout)
            guard [kAXStandardWindowSubrole, kAXDialogSubrole].contains(window.string(kAXSubroleAttribute)) else { return nil }
            return (window, window.string(kAXTitleAttribute) ?? "", window.frame, window.bool(kAXMinimizedAttribute))
        }
    }

    /// Brings a window of the last lists to the front and says where it is then. Without a place when it is gone or will not come.
    func show(_ number: Int, for id: UInt32) {
        lists.async { [self] in
            guard AXIsProcessTrusted(), let (pid, window) = kept[number], let running = NSRunningApplication(processIdentifier: pid), !running.isTerminated else {
                return output.event(["event": "shown"], to: id)
            }
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, Self.timeout)
            if let window {
                AXUIElementSetMessagingTimeout(window, Self.timeout)
                if window.bool(kAXMinimizedAttribute) { AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse) }
                AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
                AXUIElementPerformAction(window, kAXRaiseAction as CFString)
            }
            running.unhide()
            AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
            running.activate()
            wait(for: window, of: app, tries: 12, last: nil, then: id)
        }
    }

    /// A window that comes out of the Dock or with its space moves for a moment: it has arrived when it is at the same place twice.
    private func wait(for window: AXUIElement?, of app: AXUIElement, tries: Int, last: CGRect?, then id: UInt32) {
        lists.asyncAfter(deadline: .now() + 0.1) { [self] in
            let now = (window ?? app.element(kAXFocusedWindowAttribute)).flatMap(\.frame)
            if let now, now == last { return output.event(["event": "shown", "rect": now.numbers], to: id) }
            guard tries > 0 else { return output.event(["event": "shown"], to: id) }
            wait(for: window, of: app, tries: tries - 1, last: now, then: id)
        }
    }
}

private extension AXUIElement {
    func value(_ name: String) -> CFTypeRef? {
        var out: CFTypeRef?
        return AXUIElementCopyAttributeValue(self, name as CFString, &out) == .success ? out : nil
    }

    func string(_ name: String) -> String? { value(name) as? String }
    func bool(_ name: String) -> Bool { value(name) as? Bool ?? false }
    func elements(_ name: String) -> [AXUIElement] { value(name) as? [AXUIElement] ?? [] }

    func element(_ name: String) -> AXUIElement? {
        guard let found = value(name), CFGetTypeID(found) == AXUIElementGetTypeID() else { return nil }
        return (found as! AXUIElement)
    }

    private func unpack<T: BitwiseCopyable>(_ any: CFTypeRef?, _ type: AXValueType, _ empty: T) -> T? {
        guard let any, CFGetTypeID(any) == AXValueGetTypeID() else { return nil }
        var out = empty
        return AXValueGetValue(any as! AXValue, type, &out) ? out : nil
    }

    var frame: CGRect? {
        guard let origin = unpack(value(kAXPositionAttribute), .cgPoint, CGPoint.zero), let size = unpack(value(kAXSizeAttribute), .cgSize, CGSize.zero) else { return nil }
        let frame = CGRect(origin: origin, size: size)
        return frame.isUsable ? frame : nil
    }

    func range(_ name: String) -> CFRange? { unpack(value(name), .cfRange, CFRange()) }

    func rect(_ name: String, of parameter: CFTypeRef) -> CGRect? {
        var out: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(self, name as CFString, parameter, &out) == .success else { return nil }
        return unpack(out, .cgRect, CGRect.zero).flatMap { $0.isUsable ? $0 : nil }
    }

    func bounds(of range: CFRange) -> CGRect? {
        var range = range
        guard let value = AXValueCreate(.cfRange, &range) else { return nil }
        return rect(kAXBoundsForRangeParameterizedAttribute, of: value)
    }
}
