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

    private static func rect(_ raw: Any?) -> Rect? {
        guard let d = raw as? [String: Any] else { return nil }
        let values = ["x", "y", "width", "height"].compactMap { (d[$0] as? NSNumber)?.doubleValue }
        guard values.count == 4, values.allSatisfy(\.isFinite) else { return nil }
        return Rect(x: values[0], y: values[1], width: values[2], height: values[3])
    }

    /// What goes into the message to the assistant.
    public var composerText: String {
        func n(_ v: Double) -> String { String(Int(v.rounded())) }
        var lines = ["Element picked in the browser:"]
        lines.append("- Page: " + (pageTitle.isEmpty ? pageURL : "\(pageTitle) (\(pageURL))"))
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

    public static let script = #"""
    (() => {
      if (window.__taoPicker) return;
      const post = (m) => window.webkit.messageHandlers.taoPick.postMessage(m);
      const ATTRS = ["id", "class", "name", "type", "role", "href", "src", "alt", "title", "placeholder", "aria-label", "data-testid"];
      const STYLES = ["display", "position", "width", "height", "margin", "padding", "color", "background-color", "font-size", "font-weight", "border-radius"];
      let on = false, box = null, label = null, current = null, cursor = "";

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
        stop();
        post({ kind: "picked", element });
      }
      function key(e) { if (on && e.isTrusted && e.key === "Escape") { swallow(e); stop(); post({ kind: "cancelled" }); } }
      function start() {
        if (on) return true;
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
      function stop() {
        on = false;
        current = null;
        if (box) document.documentElement.style.cursor = cursor;
        box && box.remove();
        label && label.remove();
        box = label = null;
      }
      addEventListener("mousemove", move, true);
      for (const t of ["pointerdown", "mousedown", "pointerup", "mouseup", "dblclick", "contextmenu"]) addEventListener(t, swallow, true);
      addEventListener("click", click, true);
      addEventListener("keydown", key, true);
      // A page kept for Back and Forward comes back as it was left, so it must not come back still picking.
      addEventListener("pagehide", stop, true);
      window.__taoPicker = { start, stop };
    })();
    """#
}
