import Foundation

/// The workbench's built-in browser (roadmap 2.5) opens only this Mac's own pages and the addresses the person typed.
/// What it may open, and how a typed address becomes a URL, is decided here so it can be tested without a window.
public enum BrowserAddress {
    /// A URL for what was typed into the address bar, or nil when it is not an address (the browser does not search).
    /// `3000` means `http://localhost:3000`; without a scheme this Mac, IP addresses and `.local` names get http, others https.
    public static func parse(_ typed: String) -> URL? {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return nil }
        if let port = Int(text) { return (1...65535).contains(port) ? URL(string: "http://localhost:\(port)") : nil }
        let withScheme: String
        if let schemeEnd = text.range(of: "://") {
            guard ["http", "https"].contains(text[..<schemeEnd.lowerBound].lowercased()) else { return nil }
            withScheme = text
        } else {
            guard let probe = URL(string: "http://" + text), let host = probe.host, !host.isEmpty else { return nil }
            withScheme = (isLoopback(host: host) || isIPAddress(host) || host.lowercased().hasSuffix(".local") ? "http://" : "https://") + text
        }
        guard let url = URL(string: withScheme), let host = url.host, !host.isEmpty, isWeb(url) else { return nil }
        return url
    }

    /// http or https.
    public static func isWeb(_ url: URL) -> Bool { ["http", "https"].contains(url.scheme?.lowercased() ?? "") }

    /// A page served by this Mac: `localhost`, `*.localhost`, 127.0.0.0/8, `::1` or `0.0.0.0` (what dev servers print).
    public static func isLoopback(_ url: URL) -> Bool { isWeb(url) && url.host.map(isLoopback(host:)) == true }

    public static func isLoopback(host raw: String) -> Bool {
        let host = bare(raw)
        if host == "localhost" || host.hasSuffix(".localhost") || host == "::1" || host == "0.0.0.0" { return true }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts[0] == "127" && parts.allSatisfy { UInt8($0) != nil }
    }

    static func isIPAddress(_ raw: String) -> Bool {
        let host = bare(raw)
        if host.contains(":") { return true }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { UInt8($0) != nil }
    }

    /// Lowercased, without the brackets of an IPv6 address and without a trailing dot.
    static func bare(_ host: String) -> String {
        var h = host.lowercased()
        if h.hasPrefix("["), h.hasSuffix("]") { h = String(h.dropFirst().dropLast()) }
        if h.hasSuffix(".") { h = String(h.dropLast()) }
        return h
    }
}

/// Which pages the browser may show in its window: this Mac's, and the sites whose address the person typed in this run
/// (any page of such a site, and its `www.` twin, so a redirect from `example.com` to `www.example.com` still opens).
/// Everything else is not opened; the panel offers the person's own browser for it instead.
public struct BrowserGate: Equatable, Sendable {
    public private(set) var typedHosts: Set<String> = []

    public init() {}

    /// The person typed this address; its site may be shown from now on.
    public mutating func typed(_ url: URL) {
        guard BrowserAddress.isWeb(url), let host = url.host else { return }
        typedHosts.insert(Self.site(host))
    }

    public func allows(_ url: URL) -> Bool {
        if url.absoluteString == "about:blank" { return true }
        guard BrowserAddress.isWeb(url), let host = url.host, !host.isEmpty else { return false }
        return BrowserAddress.isLoopback(host: host) || typedHosts.contains(Self.site(host))
    }

    static func site(_ host: String) -> String {
        let h = BrowserAddress.bare(host)
        return h.hasPrefix("www.") ? String(h.dropFirst(4)) : h
    }
}

/// An element the person clicked in pick mode, as the picker script reports it.
public struct PickedElement: Equatable, Sendable {
    public struct Rect: Equatable, Sendable {
        public var x: Double, y: Double, width: Double, height: Double
        public init(x: Double, y: Double, width: Double, height: Double) { (self.x, self.y, self.width, self.height) = (x, y, width, height) }
    }

    public var pageURL: String
    public var pageTitle: String
    public var tag: String
    public var selector: String
    public var text: String
    public var html: String
    public var attributes: [(String, String)]
    public var styles: [(String, String)]
    /// Where it is in the page's visible area, in CSS pixels (the same as the web view's points at zoom 1).
    public var rect: Rect
    public var viewport: Rect

    public static func == (a: PickedElement, b: PickedElement) -> Bool {
        a.pageURL == b.pageURL && a.tag == b.tag && a.selector == b.selector && a.text == b.text && a.html == b.html
            && a.rect == b.rect && a.attributes.map { [$0.0, $0.1] } == b.attributes.map { [$0.0, $0.1] }
            && a.styles.map { [$0.0, $0.1] } == b.styles.map { [$0.0, $0.1] }
    }

    /// Longest text kept from the page for each part; the page decides what is in them, so nothing is unbounded.
    static let limits = (url: 500, title: 200, tag: 40, selector: 400, text: 300, html: 1200, value: 200, count: 16)

    /// The script's message body, or nil when it is not one (the page cannot reach the picker's world, but stay strict).
    public init?(message body: Any) {
        guard let dict = body as? [String: Any], dict["kind"] as? String == "picked",
              let element = dict["element"] as? [String: Any],
              let url = element["url"] as? String, let tag = element["tag"] as? String,
              let selector = element["selector"] as? String,
              let rect = Self.rect(element["rect"]) else { return nil }
        let l = Self.limits
        pageURL = Self.oneLine(url, l.url)
        pageTitle = Self.oneLine(element["title"] as? String ?? "", l.title)
        self.tag = Self.oneLine(tag.lowercased(), l.tag)
        self.selector = Self.oneLine(selector, l.selector)
        text = Self.oneLine(element["text"] as? String ?? "", l.text)
        html = String((element["html"] as? String ?? "").prefix(l.html))
        attributes = Self.pairs(element["attributes"])
        styles = Self.pairs(element["styles"])
        self.rect = rect
        viewport = Self.rect(element["viewport"]) ?? Rect(x: 0, y: 0, width: 0, height: 0)
    }

    public init(pageURL: String, pageTitle: String, tag: String, selector: String, text: String, html: String,
                attributes: [(String, String)] = [], styles: [(String, String)] = [], rect: Rect, viewport: Rect) {
        (self.pageURL, self.pageTitle, self.tag, self.selector, self.text, self.html) = (pageURL, pageTitle, tag, selector, text, html)
        (self.attributes, self.styles, self.rect, self.viewport) = (attributes, styles, rect, viewport)
    }

    /// `[[name, value], ...]` in the script's order.
    private static func pairs(_ raw: Any?) -> [(String, String)] {
        guard let list = raw as? [[Any]] else { return [] }
        return list.prefix(limits.count).compactMap { pair in
            guard pair.count == 2, let name = pair[0] as? String, let value = pair[1] as? String, !name.isEmpty else { return nil }
            return (oneLine(name, 40), oneLine(value, limits.value))
        }
    }

    /// Page text for a line of the message: no line breaks or control characters (they could start a code block or a new
    /// list item of their own), runs of space as one, cut to `limit`.
    static func oneLine(_ text: String, _ limit: Int) -> String {
        let flat = text.unicodeScalars.map { CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0) ? " " : String($0) }.joined()
        return String(flat.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ").prefix(limit))
    }

    static func rect(_ raw: Any?) -> Rect? {
        guard let d = raw as? [String: Any] else { return nil }
        let values = ["x", "y", "width", "height"].compactMap { (d[$0] as? NSNumber)?.doubleValue }
        guard values.count == 4, values.allSatisfy(\.isFinite) else { return nil }
        return Rect(x: values[0], y: values[1], width: values[2], height: values[3])
    }

    /// What the assistant is told about the element: where it is, what it is, and its markup.
    public var details: String {
        func n(_ v: Double) -> String { String(Int(v.rounded())) }
        var lines = ["- Page: " + (pageTitle.isEmpty ? pageURL : "\(pageTitle) (\(pageURL))")]
        lines.append("- Element: <\(tag)> " + Self.code(selector))
        if !text.isEmpty { lines.append("- Text: \"\(text)\"") }
        if !attributes.isEmpty { lines.append("- Attributes: " + attributes.map { "\($0.0)=\"\($0.1)\"" }.joined(separator: " ")) }
        var place = "- Box: \(n(rect.width)) × \(n(rect.height)) at \(n(rect.x)), \(n(rect.y))"
        if viewport.width > 0 { place += " in a \(n(viewport.width)) × \(n(viewport.height)) view" }
        lines.append(place)
        if !styles.isEmpty { lines.append("- Styles: " + styles.map { "\($0.0): \($0.1)" }.joined(separator: "; ")) }
        if !html.isEmpty {
            let fence = Self.fence(for: html)
            lines.append("")
            lines.append(fence + "html")
            lines.append(html)
            lines.append(fence)
        }
        return lines.joined(separator: "\n")
    }

    /// A few words that name the element for the person: its tag and its text, else the end of its selector.
    public var shortLabel: String {
        let name = text.isEmpty ? String(selector.split(separator: " ").last ?? Substring(tag)) : "“\(text)”"
        return "<\(tag)> " + ElementNote.short(name, 32)
    }

    /// Inline code that the text cannot end early.
    static func code(_ text: String) -> String {
        let fence = String(repeating: "`", count: longestBacktickRun(text) + 1)
        return fence + (text.hasPrefix("`") || text.hasSuffix("`") ? " \(text) " : text) + fence
    }

    static func fence(for text: String) -> String { String(repeating: "`", count: max(3, longestBacktickRun(text) + 1)) }

    private static func longestBacktickRun(_ text: String) -> Int {
        var (best, run) = (0, 0)
        for c in text { run = c == "`" ? run + 1 : 0; best = max(best, run) }
        return best
    }
}

/// The script that lets the person point at an element. It runs in its own JavaScript world: it shares the page's DOM but
/// not its variables, and the page cannot call the message handler it posts to, so a page cannot fake a pick.
public enum BrowserPicker {
    public static let worldName = "tao-picker"
    public static let messageName = "taoPick"
    /// Returns true when picking started (false before the script is on the page, while it is still loading).
    public static let startCall = "return !!(window.__taoPicker && window.__taoPicker.start())"
    public static let stopCall = "window.__taoPicker && window.__taoPicker.stop()"
    /// Takes away the outline the picker leaves on the picked element while the person writes a note about it.
    public static let clearCall = "window.__taoPicker && window.__taoPicker.clear()"
    /// Shows that outline; it stays hidden after the pick until the picture of the element has been taken.
    public static let revealCall = "window.__taoPicker && window.__taoPicker.reveal()"

    /// Where the picked element is now, from the script's message after the page scrolled or changed size.
    public static func movedRect(_ body: Any) -> PickedElement.Rect? {
        guard let dict = body as? [String: Any], dict["kind"] as? String == "moved" else { return nil }
        return PickedElement.rect(dict["rect"])
    }

    public static let script = #"""
    (() => {
      if (window.__taoPicker) return;
      const post = (m) => window.webkit.messageHandlers.taoPick.postMessage(m);
      const ATTRS = ["id", "class", "name", "type", "role", "href", "src", "alt", "title", "placeholder", "aria-label", "data-testid"];
      const STYLES = ["display", "position", "width", "height", "margin", "padding", "color", "background-color", "font-size", "font-weight", "border-radius"];
      let on = false, box = null, label = null, current = null, held = null, cursor = "", lastRect = "";

      const unique = (sel) => { try { return document.querySelectorAll(sel).length === 1; } catch (e) { return false; } };
      function selectorOf(el) {
        if (el.id && unique("#" + CSS.escape(el.id))) return "#" + CSS.escape(el.id);
        const parts = [];
        for (let node = el; node && node.nodeType === 1 && node !== document.documentElement && parts.length < 6; node = node.parentElement) {
          if (node !== el && node.id && unique("#" + CSS.escape(node.id))) { parts.unshift("#" + CSS.escape(node.id)); break; }
          let part = node.localName;
          const classes = [...node.classList].filter((c) => /^[A-Za-z_][\w-]{0,31}$/.test(c)).slice(0, 2);
          if (classes.length) part += "." + classes.map((c) => CSS.escape(c)).join(".");
          const parent = node.parentElement;
          if (parent) {
            const same = [...parent.children].filter((c) => c.localName === node.localName);
            if (same.length > 1) part += ":nth-of-type(" + (same.indexOf(node) + 1) + ")";
          }
          parts.unshift(part);
          if (unique(parts.join(" > "))) break;
        }
        return parts.join(" > ");
      }
      function describe(el) {
        const r = el.getBoundingClientRect();
        const cs = getComputedStyle(el);
        return {
          url: location.href, title: document.title, tag: el.localName, selector: selectorOf(el),
          text: (el.innerText || el.textContent || "").replace(/\s+/g, " ").trim().slice(0, 300),
          html: el.outerHTML.slice(0, 1200),
          attributes: ATTRS.filter((a) => el.hasAttribute(a)).map((a) => [a, el.getAttribute(a).replace(/\s+/g, " ").trim().slice(0, 200)]),
          styles: STYLES.map((s) => [s, cs.getPropertyValue(s)]).filter((p) => p[1] && p[1] !== "none" && p[1] !== "normal" && p[1] !== "auto"),
          rect: { x: r.x, y: r.y, width: r.width, height: r.height },
          viewport: { x: 0, y: 0, width: innerWidth, height: innerHeight },
        };
      }
      function place(el) {
        current = el;
        const r = el.getBoundingClientRect();
        Object.assign(box.style, { left: r.x + "px", top: r.y + "px", width: r.width + "px", height: r.height + "px", display: "block" });
        label.textContent = el.localName + (el.id ? "#" + el.id : "") + "  " + Math.round(r.width) + "×" + Math.round(r.height);
        Object.assign(label.style, { left: Math.max(0, r.x) + "px", top: (r.y > 22 ? r.y - 22 : r.y + r.height + 2) + "px", display: "block" });
      }
      const target = (e) => { const el = e.composedPath ? e.composedPath()[0] : e.target; return el && el.nodeType === 1 ? el : null; };
      // Events the page makes itself are not the person's: they are kept from the page but never pick or cancel anything.
      const swallow = (e) => { if (!on) return; e.preventDefault(); e.stopImmediatePropagation(); };
      function move(e) { if (!on || !e.isTrusted) return; const el = target(e); if (el && el !== box && el !== label) place(el); }
      function click(e) {
        if (!on) return;
        swallow(e);
        if (!e.isTrusted) return;
        const el = target(e) || current;
        if (!el) return;
        const element = describe(el);
        hold(el);
        post({ kind: "picked", element });
      }
      function key(e) { if (on && e.isTrusted && e.key === "Escape") { swallow(e); stop(); post({ kind: "cancelled" }); } }
      function start() {
        if (on) return true;
        clear();
        on = true;
        box = document.createElement("div");
        label = document.createElement("div");
        Object.assign(box.style, { position: "fixed", zIndex: 2147483647, pointerEvents: "none", display: "none", boxSizing: "border-box",
          border: "2px solid #3b82f6", background: "rgba(59,130,246,0.12)", borderRadius: "2px" });
        Object.assign(label.style, { position: "fixed", zIndex: 2147483647, pointerEvents: "none", display: "none", padding: "2px 6px",
          font: "11px -apple-system, sans-serif", color: "#fff", background: "#3b82f6", borderRadius: "3px", whiteSpace: "nowrap" });
        document.documentElement.append(box, label);
        cursor = document.documentElement.style.cursor;
        document.documentElement.style.cursor = "crosshair";
        return true;
      }
      // Picking ends; the picked element keeps its outline until the app clears it, hidden until the app has its picture.
      function hold(el) {
        document.documentElement.style.cursor = cursor;
        on = false;
        place(el);
        box.style.visibility = label.style.visibility = "hidden";
        current = null;
        const r = el.getBoundingClientRect();
        lastRect = JSON.stringify({ x: r.x, y: r.y, width: r.width, height: r.height });
        held = el;
      }
      function reveal() { if (held && box) box.style.visibility = label.style.visibility = ""; }
      function clear() {
        held = null;
        box && box.remove();
        label && label.remove();
        box = label = null;
      }
      function stop() {
        if (on) document.documentElement.style.cursor = cursor;
        on = false;
        current = null;
        clear();
      }
      // The outline follows the element, and the app is told where it is now, so the note popup can stay beside it.
      // An element the page took away keeps its last place (its box would read as the top-left corner).
      function report() {
        if (!held || !box || !held.isConnected) return;
        place(held);
        current = null;
        const r = held.getBoundingClientRect();
        const rect = { x: r.x, y: r.y, width: r.width, height: r.height };
        const key = JSON.stringify(rect);
        if (key === lastRect) return;
        lastRect = key;
        post({ kind: "moved", rect });
      }
      let following = null;
      const follow = () => {
        if (!held || following) return;
        following = setTimeout(() => { following = null; report(); }, 30);
      };
      addEventListener("scroll", follow, true);
      addEventListener("resize", follow);
      // It can also move with no scroll: content above it grows, or the page draws itself again.
      setInterval(() => { if (held) report(); }, 250);
      addEventListener("mousemove", move, true);
      for (const t of ["pointerdown", "mousedown", "pointerup", "mouseup", "dblclick", "contextmenu"]) addEventListener(t, swallow, true);
      addEventListener("click", click, true);
      addEventListener("keydown", key, true);
      // A page kept for Back and Forward comes back as it was left, so it must not come back still picking.
      addEventListener("pagehide", stop, true);
      window.__taoPicker = { start, stop, clear, reveal };
    })();
    """#
}

/// A picked element and the person's note about it, waiting in the message as a chip. The chip shows a few words; the
/// details and the markup go to the assistant only when the message is sent, so they never fill the text being written.
public struct ElementNote: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var element: PickedElement
    /// A picture of the element as the page showed it (PNG), sent with the message.
    public var image: Data?
    public var note: String

    public init(id: UUID = UUID(), element: PickedElement, image: Data? = nil, note: String = "") {
        self.id = id
        self.element = element
        self.image = image
        self.note = note
    }

    /// The chip's text: the note first, then the element.
    public func chipLabel(noteLimit: Int = 40) -> String {
        let note = Self.short(self.note, noteLimit)
        return note.isEmpty ? element.shortLabel : "\(note) · \(element.shortLabel)"
    }

    /// The composer's text, then the elements, as one prompt. The elements come last so that a message shown in the
    /// conversation can be cut where they begin (`displayParts`).
    public static func composePrompt(notes: [ElementNote], body: String) -> String {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !notes.isEmpty else { return trimmed }
        var sections = trimmed.isEmpty ? [] : [trimmed]
        sections += notes.enumerated().map { index, item in
            var lines = [notes.count > 1 ? "[Browser element \(index + 1)]" : "[Browser element]"]
            let note = item.note.trimmingCharacters(in: .whitespacesAndNewlines)
            if !note.isEmpty { lines.append("Note: " + note) }
            lines.append(item.element.details)
            return lines.joined(separator: "\n")
        }
        return sections.joined(separator: "\n\n")
    }

    /// A sent message as the conversation shows it: the text the person wrote, and for each element its note (else its
    /// tag) instead of its details. Text with no elements comes back as it is. Markup inside the fenced block is skipped,
    /// so a page cannot add elements to what is shown.
    public static func displayParts(of text: String) -> (body: String, elements: [String]) {
        let lines = text.components(separatedBy: "\n")
        func isHeader(_ i: Int) -> Bool {
            guard i == 0 || lines[i - 1].isEmpty else { return false }
            let l = lines[i]
            if l == "[Browser element]" { return true }
            guard l.hasPrefix("[Browser element "), l.hasSuffix("]") else { return false }
            return Int(l.dropFirst("[Browser element ".count).dropLast()) != nil
        }
        guard let start = lines.indices.first(where: isHeader) else { return (text, []) }
        var elements: [String] = []
        var note: [String]? = nil, tag = "", fence: String? = nil, inNote = false
        func flush() {
            guard let current = note else { return }
            let words = PickedElement.oneLine(current.joined(separator: " "), Int.max)
            elements.append(words.isEmpty ? (tag.isEmpty ? "<element>" : "<\(tag)>") : short(words, 60))
        }
        for i in start..<lines.count {
            let l = lines[i]
            if let f = fence {
                if l == f { fence = nil }
                continue
            }
            if isHeader(i) {
                flush()
                (note, tag, inNote) = ([], "", true)
            } else if inNote && l.hasPrefix("- Page: ") {
                inNote = false
            } else if inNote {
                let first = note?.isEmpty == true
                note?.append(first && l.hasPrefix("Note: ") ? String(l.dropFirst(6)) : l)
                continue
            }
            if !inNote, l.hasPrefix("- Element: <"), let close = l.firstIndex(of: ">") {
                tag = String(l[l.index(l.startIndex, offsetBy: 12)..<close])
            } else if l.hasSuffix("html"), l.count >= 7, l.dropLast(4).allSatisfy({ $0 == "`" }) {
                fence = String(l.dropLast(4))
            }
        }
        flush()
        return (lines[..<start].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines), elements)
    }

    static func short(_ text: String, _ limit: Int) -> String {
        let flat = PickedElement.oneLine(text, Int.max)
        return flat.count > limit ? flat.prefix(limit) + "…" : flat
    }
}

/// Where the note popup goes: right below the picked element, or right above it when there is no room below, lined up
/// with its left edge, and always whole inside the page area (an element half scrolled away still gets a popup in view).
public enum NotePlacement {
    public static func frame(element: PickedElement.Rect, popupWidth: Double, popupHeight: Double,
                             areaWidth: Double, areaHeight: Double, gap: Double = 8, margin: Double = 8) -> PickedElement.Rect {
        let width = max(0, min(popupWidth, areaWidth - 2 * margin))
        let x = clamp(element.x, margin, areaWidth - width - margin)
        let below = element.y + element.height + gap
        let above = element.y - gap - popupHeight
        let bottom = areaHeight - margin
        let y: Double
        if below + popupHeight <= bottom { y = below }
        else if above >= margin { y = above }
        // Neither fits (a tall element): the side with more room, then kept inside.
        else { y = bottom - below >= element.y - gap - margin ? below : above }
        return PickedElement.Rect(x: x, y: clamp(y, margin, areaHeight - popupHeight - margin), width: width, height: popupHeight)
    }

    private static func clamp(_ v: Double, _ low: Double, _ high: Double) -> Double { max(low, min(v, max(low, high))) }
}
