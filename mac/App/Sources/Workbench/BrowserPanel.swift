import AppKit
import SwiftUI
import WebKit
import WorkbenchCore

/// The workbench's built-in browser (roadmap 2.5): pages served by this Mac (a dev server on localhost) and addresses the
/// person typed. In pick mode a click on the page does not reach the page; it describes the element under the pointer and
/// puts that, with a picture of it, into the message being written to the selected conversation.
///
/// One web view for the app, kept here, so switching panels does not reload the page.
@MainActor
@Observable
final class BrowserModel: NSObject {
    static let shared = BrowserModel()

    enum Notice: Equatable {
        case added
        case needsConversation
        case notAnAddress(String)
    }

    /// What the address bar shows; the page's address after each navigation.
    var address = ""
    private(set) var pageURL: URL?
    private(set) var title = ""
    private(set) var canGoBack = false
    private(set) var canGoForward = false
    private(set) var isLoading = false
    private(set) var picking = false
    /// A page the browser did not open, offered for the person's own browser.
    private(set) var blocked: URL?
    private(set) var notice: Notice?
    /// The last pick, kept so it can still be sent once a conversation is selected.
    private(set) var lastPick: (element: PickedElement, image: Data?)?

    @ObservationIgnored let webView: WKWebView
    @ObservationIgnored private var gate = BrowserGate()
    @ObservationIgnored private var watches: [NSKeyValueObservation] = []
    @ObservationIgnored private let world = WKContentWorld.world(name: BrowserPicker.worldName)
    @ObservationIgnored private var noticeTask: Task<Void, Never>?

    private static let lastAddressKey = "workbench.browser.lastAddress"

    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        webView = WKWebView(frame: .zero, configuration: config)
        super.init()
        config.userContentController.add(self, contentWorld: world, name: BrowserPicker.messageName)
        config.userContentController.addUserScript(WKUserScript(source: BrowserPicker.script, injectionTime: .atDocumentEnd,
                                                                forMainFrameOnly: true, in: world))
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.isInspectable = true
        webView.allowsBackForwardNavigationGestures = true
        watches = [
            webView.observe(\.canGoBack, options: [.initial, .new]) { [weak self] v, _ in Task { @MainActor in self?.canGoBack = v.canGoBack } },
            webView.observe(\.canGoForward, options: [.initial, .new]) { [weak self] v, _ in Task { @MainActor in self?.canGoForward = v.canGoForward } },
            webView.observe(\.isLoading, options: [.initial, .new]) { [weak self] v, _ in Task { @MainActor in self?.isLoading = v.isLoading } },
            webView.observe(\.title, options: [.initial, .new]) { [weak self] v, _ in Task { @MainActor in self?.title = v.title ?? "" } },
        ]
        address = UserDefaults.standard.string(forKey: Self.lastAddressKey) ?? ""
    }

    /// Opens what the person typed; typing an address is what lets the browser show that site.
    func open(typed: String) {
        guard let url = BrowserAddress.parse(typed) else {
            show(.notAnAddress(typed.trimmingCharacters(in: .whitespacesAndNewlines)))
            return
        }
        gate.typed(url)
        blocked = nil
        notice = nil
        address = url.absoluteString
        UserDefaults.standard.set(url.absoluteString, forKey: Self.lastAddressKey)
        webView.load(URLRequest(url: url))
    }

    /// Reopens the last typed address the first time the panel shows, if there is one.
    func openLastIfIdle() {
        guard pageURL == nil, !webView.isLoading, !address.isEmpty else { return }
        open(typed: address)
    }

    func reload() {
        if webView.isLoading { webView.stopLoading() } else { webView.reload() }
    }

    func togglePicking() {
        picking ? stopPicking() : startPicking()
    }

    func startPicking() {
        guard pageURL != nil else { return }
        picking = true
        notice = nil
        webView.callAsyncJavaScript(BrowserPicker.startCall, arguments: [:], in: nil, in: world) { [weak self] result in
            MainActor.assumeIsolated {
                if case .success(let started) = result, started as? Bool == true { return }
                self?.picking = false
            }
        }
        webView.window?.makeFirstResponder(webView)
    }

    func stopPicking() {
        picking = false
        webView.callAsyncJavaScript(BrowserPicker.stopCall, arguments: [:], in: nil, in: world) { _ in }
    }

    /// Only web addresses go to the person's browser: the page chose this address, and another scheme could start any app.
    func openBlockedOutside() {
        if let blocked, BrowserAddress.isWeb(blocked) { NSWorkspace.shared.open(blocked) }
        self.blocked = nil
    }

    func dismissBlocked() { blocked = nil }

    /// Puts the last pick into the selected conversation's message.
    func sendLastPick(to model: WorkbenchModel) {
        guard let lastPick else { return }
        guard let selection = model.selection else {
            show(.needsConversation)
            return
        }
        let text = lastPick.element.composerText
        let existing = model.composerInsert[selection] ?? ""
        model.composerInsert[selection] = existing.isEmpty ? text : existing + "\n\n" + text
        if let image = lastPick.image { model.composerImages[selection, default: []].append(image) }
        model.centerMode = .conversation
        self.lastPick = nil
        show(.added)
    }

    private func show(_ notice: Notice) {
        self.notice = notice
        noticeTask?.cancel()
        guard notice != .needsConversation else { return }
        noticeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if !Task.isCancelled { self?.notice = nil }
        }
    }

    private func picked(_ element: PickedElement) {
        picking = false
        let r = element.rect
        let shown = CGRect(x: r.x, y: r.y, width: r.width, height: r.height).intersection(webView.bounds)
        guard shown.width >= 2, shown.height >= 2 else {
            deliver(element, image: nil)
            return
        }
        let config = WKSnapshotConfiguration()
        config.rect = shown
        config.afterScreenUpdates = true
        webView.takeSnapshot(with: config) { [weak self] image, _ in
            MainActor.assumeIsolated { self?.deliver(element, image: image.flatMap(Self.png)) }
        }
    }

    private func deliver(_ element: PickedElement, image: Data?) {
        lastPick = (element, image)
        sendLastPick(to: WorkbenchModel.shared)
    }

    private static func png(_ image: NSImage) -> Data? {
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }
}

extension BrowserModel: WKScriptMessageHandler {
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, message.world.name == BrowserPicker.worldName else { return }
        if let element = PickedElement(message: message.body) {
            picked(element)
        } else if (message.body as? [String: Any])?["kind"] as? String == "cancelled" {
            picking = false
        }
    }
}

extension BrowserModel: WKNavigationDelegate, WKUIDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        // Frames inside a page that was allowed load what that page asks for; only what fills the window is checked.
        guard action.targetFrame?.isMainFrame ?? true, let url = action.request.url else { return decisionHandler(.allow) }
        if gate.allows(url) { return decisionHandler(.allow) }
        blocked = url
        decisionHandler(.cancel)
    }

    /// A link that asks for a new window opens here when it may, else it is offered for the person's browser.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        // An empty `window.open()` would only replace the page with a blank one.
        guard let url = action.request.url, url.absoluteString != "about:blank", !url.absoluteString.isEmpty else { return nil }
        if gate.allows(url) { webView.load(action.request) } else { blocked = url }
        return nil
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        picking = false
        pageURL = webView.url
        if let url = webView.url { address = url.absoluteString }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        pageURL = webView.url
    }
}

struct BrowserPanel: View {
    let model: WorkbenchModel
    @Bindable private var browser = BrowserModel.shared
    @FocusState private var addressFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            if let blocked = browser.blocked { blockedBar(blocked) }
            ZStack(alignment: .top) {
                BrowserWebView(webView: browser.webView)
                    .opacity(browser.pageURL == nil ? 0 : 1)
                if browser.pageURL == nil {
                    EmptyStateView(symbol: "globe", title: "Browser",
                                   detail: "Opens pages on this Mac, like localhost:3000, and addresses you type. Press the pick button, then click an element to send it to the assistant.") {
                        EmptyView()
                    }
                }
                noticeBar
            }
        }
        .onAppear {
            browser.openLastIfIdle()
            if browser.pageURL == nil && browser.address.isEmpty { addressFocused = true }
        }
    }

    private var toolbar: some View {
        HStack(spacing: 6) {
            Button { browser.webView.goBack() } label: { Image(systemName: "chevron.left") }
                .disabled(!browser.canGoBack)
                .t3Tooltip("Back")
            Button { browser.webView.goForward() } label: { Image(systemName: "chevron.right") }
                .disabled(!browser.canGoForward)
                .t3Tooltip("Forward")
            Button { browser.reload() } label: { Image(systemName: browser.isLoading ? "xmark" : "arrow.clockwise") }
                .disabled(browser.pageURL == nil && !browser.isLoading)
                .t3Tooltip(browser.isLoading ? "Stop" : "Reload")
            TextField("localhost:3000 or an address", text: $browser.address)
                .textFieldStyle(.roundedBorder)
                .focused($addressFocused)
                .onSubmit { browser.open(typed: browser.address) }
            Button { browser.togglePicking() } label: {
                Image(systemName: "scope")
                    .foregroundStyle(browser.picking ? Color.accentColor : Color.primary)
            }
            .disabled(browser.pageURL == nil)
            .t3Tooltip(browser.picking ? "Stop picking (Esc)" : "Pick an element and send it to the assistant")
            Button {
                if let url = browser.pageURL { NSWorkspace.shared.open(url) }
            } label: { Image(systemName: "arrow.up.forward.app") }
                .disabled(browser.pageURL == nil)
                .t3Tooltip("Open in your browser")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private func blockedBar(_ url: URL) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "hand.raised").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("Not opened here: this browser opens only this Mac's pages and addresses you type.")
                    .font(.caption)
                Text(url.absoluteString).font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 4)
            if BrowserAddress.isWeb(url) {
                Button("Open in your browser") { browser.openBlockedOutside() }
                    .controlSize(.small)
            }
            Button { browser.dismissBlocked() } label: { Image(systemName: "xmark") }
                .buttonStyle(.borderless)
                .t3Tooltip("Dismiss")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.orange.opacity(0.08))
    }

    @ViewBuilder
    private var noticeBar: some View {
        if browser.picking {
            capsule {
                Text("Click an element on the page · Esc to stop")
            }
        } else if let notice = browser.notice {
            capsule {
                switch notice {
                case .added:
                    Label("Added to the message", systemImage: "checkmark.circle")
                case .needsConversation:
                    HStack(spacing: 8) {
                        Text("Select a conversation, then send the element")
                        Button("Send") { browser.sendLastPick(to: model) }
                            .controlSize(.small)
                            .disabled(model.selection == nil)
                    }
                case .notAnAddress(let typed):
                    Text("“\(typed)” is not an address")
                }
            }
        }
    }

    private func capsule<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .font(.caption)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.1)))
            .padding(.top, 10)
    }
}

/// Shows the one web view the browser model keeps, inside a holder of its own, so that a panel made again takes the web view
/// over from the one going away instead of sharing it.
private struct BrowserWebView: NSViewRepresentable {
    let webView: WKWebView

    func makeNSView(context: Context) -> NSView {
        let holder = NSView()
        adopt(into: holder)
        return holder
    }

    func updateNSView(_ holder: NSView, context: Context) {
        if webView.superview !== holder { adopt(into: holder) }
    }

    private func adopt(into holder: NSView) {
        webView.removeFromSuperview()
        webView.frame = holder.bounds
        webView.autoresizingMask = [.width, .height]
        holder.addSubview(webView)
    }
}
