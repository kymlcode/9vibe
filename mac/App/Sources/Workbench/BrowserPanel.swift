import AppKit
import SwiftUI
import VibeTransport
import WebKit
import WorkbenchCore

/// The workbench's built-in browser (roadmap 2.5): pages served by this Mac (a dev server on localhost) and addresses the
/// person typed. In pick mode a click on the page does not reach the page; it describes the element under the pointer, asks
/// the person for a note about it, and puts both, with a picture of the element, into the message being written to the
/// selected conversation as a chip (the element's markup goes to the assistant, not into the text).
///
/// One web view for the app, kept here, so switching panels does not reload the page.
@MainActor
@Observable
final class BrowserModel: NSObject {
    static let shared = BrowserModel()

    enum Notice: Equatable {
        case added
        case notAnAddress(String)
    }

    /// An element just picked, waiting for the person's note.
    struct Pending {
        let element: PickedElement
        var image: Data?
        /// The page it was picked on; when the page changes (a reload or a route of a single-page app) it is dropped.
        let url: URL?
        /// What the person has typed so far, kept here so that switching panels does not lose it.
        var note = ""
        /// Where the element is in the page's visible area now; the note popup sits beside it.
        var rect: PickedElement.Rect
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
    /// The pick the note popup is about; it stays outlined on the page until it is added or dropped.
    private(set) var pending: Pending?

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
            webView.observe(\.url, options: [.new]) { [weak self] v, _ in Task { @MainActor in self?.pageMoved(to: v.url) } },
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
        pending = nil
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

    /// Puts the pick and the note into the selected conversation's message, as a chip.
    func addPending(note: String, to model: WorkbenchModel) {
        guard let pending, let selection = model.selection, model.selectedRow != nil else { return }
        let item = ElementNote(element: pending.element, image: pending.image, note: note.trimmingCharacters(in: .whitespacesAndNewlines))
        model.elementNotes[selection, default: []].append(item)
        model.centerMode = .conversation
        dropPending()
        show(.added)
    }

    func setPendingNote(_ note: String) { pending?.note = note }

    private func pageMoved(to url: URL?) {
        if let pending, pending.url != url { dropPending() }
    }

    func dropPending() {
        pending = nil
        webView.callAsyncJavaScript(BrowserPicker.clearCall, arguments: [:], in: nil, in: world) { _ in }
    }

    private func show(_ notice: Notice) {
        self.notice = notice
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if !Task.isCancelled { self?.notice = nil }
        }
    }

    private func picked(_ element: PickedElement) {
        picking = false
        let r = element.rect
        let shown = CGRect(x: r.x, y: r.y, width: r.width, height: r.height).intersection(webView.bounds)
        pending = Pending(element: element, image: nil, url: webView.url, rect: element.rect)
        guard shown.width >= 2, shown.height >= 2 else { return reveal() }
        let config = WKSnapshotConfiguration()
        config.rect = shown
        // Large enough to read, small enough to send: at most 1600 pixels wide on a Retina screen.
        config.snapshotWidth = NSNumber(value: Double(min(shown.width, 800)))
        config.afterScreenUpdates = true
        webView.takeSnapshot(with: config) { [weak self] image, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.reveal()
                // Only for the pick it was taken for: a new pick or a dropped one does not get this picture.
                guard self.pending?.element == element else { return }
                let png = image.flatMap(Self.png)
                self.pending?.image = png.flatMap { $0.count <= TerminalSession.maxAttachmentBytes ? $0 : nil }
            }
        }
    }

    /// The picker hides the outline until the picture is taken, so that the picture shows the element as the page does.
    private func reveal() {
        webView.callAsyncJavaScript(BrowserPicker.revealCall, arguments: [:], in: nil, in: world) { _ in }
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
        } else if let rect = BrowserPicker.movedRect(message.body) {
            pending?.rect = rect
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
        pending = nil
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
    /// The note popup's height as last laid out, for placing it above an element when there is no room below.
    @State private var notePopupHeight: CGFloat = 190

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
                                   detail: "Opens pages on this Mac, like localhost:3000, and addresses you type. Press the pick button, click an element, and write a note for the assistant.") {
                        EmptyView()
                    }
                }
                noticeBar
            }
            .overlay {
                if let pending = browser.pending {
                    GeometryReader { area in
                        let frame = NotePlacement.frame(element: pending.rect, popupWidth: 340, popupHeight: Double(notePopupHeight),
                                                        areaWidth: area.size.width, areaHeight: area.size.height)
                        notePopup(pending, width: CGFloat(frame.width))
                            .offset(x: CGFloat(frame.x), y: CGFloat(frame.y))
                    }
                }
            }
        }
        .onAppear {
            browser.openLastIfIdle()
            if browser.pageURL == nil && browser.address.isEmpty { addressFocused = true }
        }
    }

    /// The note popup, right beside the picked element (`NotePlacement`); it follows the element when the page scrolls.
    private func notePopup(_ pending: BrowserModel.Pending, width: CGFloat) -> some View {
        ElementNoteEditor(
            element: pending.element,
            image: pending.image,
            initialNote: pending.note,
            isEditing: false,
            canSave: model.selectedRow != nil,
            onSave: { browser.addPending(note: $0, to: model) },
            onCancel: { browser.dropPending() },
            onNoteChange: { browser.setPendingNote($0) },
            width: width
        )
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.12)))
        .shadow(color: .black.opacity(0.18), radius: 14, y: 4)
        .fixedSize(horizontal: false, vertical: true)
        .background(GeometryReader { size in
            Color.clear
                .onAppear { notePopupHeight = size.size.height }
                .onChange(of: size.size.height) { _, height in notePopupHeight = height }
        })
        .id(pending.element.selector + pending.element.pageURL)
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
            .t3Tooltip(browser.picking ? "Stop picking (Esc)" : "Pick an element and add a note for the assistant")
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

/// The note about a picked element: in the browser right after the pick (“Add”), and from the element's chip in the
/// composer (“Save”). Enter saves, Shift-Enter starts a new line, Esc cancels; typing in Chinese is safe (the composer's editor).
struct ElementNoteEditor: View {
    let element: PickedElement
    let image: Data?
    let isEditing: Bool
    /// False while no conversation is selected: there is nowhere to add the element yet.
    let canSave: Bool
    let onSave: (String) -> Void
    let onCancel: () -> Void
    var onNoteChange: ((String) -> Void)? = nil
    var width: CGFloat = 340
    @State private var note: String
    @State private var escapeMonitor: Any?
    @State private var cursorUTF16 = 0
    @State private var editorHeight: CGFloat = 58
    @State private var isComposing = false
    @State private var editorController = ComposerEditorController()

    init(element: PickedElement, image: Data?, initialNote: String, isEditing: Bool, canSave: Bool = true,
         onSave: @escaping (String) -> Void, onCancel: @escaping () -> Void, onNoteChange: ((String) -> Void)? = nil,
         width: CGFloat = 340) {
        self.element = element
        self.image = image
        self.isEditing = isEditing
        self.canSave = canSave
        self.onSave = onSave
        self.onCancel = onCancel
        self.onNoteChange = onNoteChange
        self.width = width
        _note = State(initialValue: initialNote)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                ElementThumbnail(image: image, size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: element.shortLabel)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text(verbatim: element.pageTitle.isEmpty ? element.pageURL : element.pageTitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 0)
            }

            ZStack(alignment: .topLeading) {
                if note.isEmpty && !isComposing {
                    Text("What should change here? (optional)")
                        .font(.system(size: 13))
                        .foregroundStyle(.tertiary)
                        .padding(.leading, 5)
                        .padding(.top, 5)
                        .allowsHitTesting(false)
                }
                ComposerTextView(
                    text: $note,
                    cursorUTF16: $cursorUTF16,
                    measuredHeight: $editorHeight,
                    isComposing: $isComposing,
                    controller: editorController,
                    isCommandMenuOpen: false,
                    onSubmit: { if canSave { onSave(note) } },
                    onMenuMove: { _ in },
                    onMenuSelect: {},
                    onMenuDismiss: { onCancel() },
                    onPasteImage: { false },
                    onTapMention: { _ in }
                )
                .frame(height: min(max(editorHeight, 58), 140))
            }
            .padding(6)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.8))

            HStack(spacing: 8) {
                if canSave {
                    Text("⏎ Add · ⇧⏎ New line")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                } else {
                    Text("Select a conversation first")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.orange)
                }
                Spacer()
                Button("Cancel") { onCancel() }
                    .controlSize(.small)
                Button(isEditing ? "Save" : "Add") { onSave(note) }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(!canSave)
                    .t3Tooltip(isEditing ? "Save the note" : "Add the element and the note to the message", shortcut: "⏎")
            }
        }
        .padding(12)
        .frame(width: width)
        .onChange(of: note) { _, value in onNoteChange?(value) }
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { editorController.focus() }
            // Esc cancels only while the note has focus: the popup stays in the panel, and Esc elsewhere (a terminal) is not its.
            escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [editorController, onCancel] event in
                MainActor.assumeIsolated {
                    guard event.keyCode == 53, editorController.hasFocus, !editorController.isComposingText else { return event }
                    onCancel()
                    return nil
                }
            }
        }
        .onDisappear {
            if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
            escapeMonitor = nil
        }
    }
}

/// A picked element waiting in the composer: its note and a few words about it. The element's details are not in the text;
/// they go to the assistant with the message.
struct ComposerElementChip: View {
    let item: ElementNote
    let onUpdateNote: (String) -> Void
    let onRemove: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @State private var showingEditor = false

    private var accent: Color { colorScheme == .dark ? Color(hex: 0x93C5FD) : Color(hex: 0x1D4ED8) }

    var body: some View {
        HStack(spacing: 4) {
            Button { showingEditor = true } label: {
                HStack(spacing: 5) {
                    ElementThumbnail(image: item.image, size: 16)
                    Text(verbatim: item.chipLabel())
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .foregroundStyle(accent)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .t3Tooltip("Edit note")
            .popover(isPresented: $showingEditor, arrowEdge: .top) {
                ElementNoteEditor(element: item.element, image: item.image, initialNote: item.note, isEditing: true,
                                  onSave: { onUpdateNote($0.trimmingCharacters(in: .whitespacesAndNewlines)); showingEditor = false },
                                  onCancel: { showingEditor = false })
            }

            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 16, height: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .t3Tooltip("Remove element")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(accent.opacity(colorScheme == .dark ? 0.13 : 0.10)))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(accent.opacity(0.25), lineWidth: 0.7))
    }
}

private struct ElementThumbnail: View {
    let image: Data?
    let size: CGFloat

    var body: some View {
        if let image, let picture = NSImage(data: image) {
            Image(nsImage: picture)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size > 20 ? 6 : 3, style: .continuous))
        } else {
            Image(systemName: "cursorarrow.rays")
                .font(.system(size: size * 0.6))
                .frame(width: size, height: size)
        }
    }
}
