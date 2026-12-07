import SwiftUI
import UIKit
import VibeTransport
import WebKit

/// Forwarded loopback HTTP preview page (`127.0.0.1:<port>` on the remote computer).
/// Uses `WKWebView` + a custom `WKURLSchemeHandler` (`vibe-port://port-<N>/...`) so every HTML page, CSS/JS asset,
/// image and `fetch()` call rides the encrypted 9Vibe connection, enforces the host's port allow-list, and blocks any
/// external or cross-port navigation.
struct PortPageView: View {
    let session: HostSession
    let initialPort: Int?
    let initialPath: String?
    let onChange: (_ port: Int?, _ path: String?) -> Void

    @State private var activePort: Int?
    @State private var pathText: String
    @State private var allowedStatuses: [RemotePort.PortStatus] = []
    @State private var discoveredSites: [RemotePort.LocalSite] = []
    @State private var hostPort: Int?
    @State private var newPortInput = ""
    @State private var loadingList = false
    @State private var scanningSites = false
    @State private var errorMessage: String?
    @State private var blockedBanner: String?
    @State private var reloadToken = 0
    @State private var navAction: PortWebView.NavAction?
    @State private var canGoBack = false
    @State private var canGoForward = false
    @State private var pageLoading = false
    @State private var activeMenuSheet: VibeMenuSpec?

    private var theme: AppTheme { TerminalSettings.shared.appTheme }
    private static let quickPorts = [3000, 5173, 8000, 8080, 8888]

    init(session: HostSession, port: Int?, path: String?, onChange: @escaping (_ port: Int?, _ path: String?) -> Void) {
        self.session = session
        self.initialPort = port
        self.initialPath = path
        self.onChange = onChange
        _activePort = State(initialValue: port)
        _pathText = State(initialValue: RemotePort.normalizePath(path))
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar

            if let blockedBanner {
                HStack(spacing: 6) {
                    Image(systemName: "hand.raised.fill")
                        .font(.caption)
                    Text(verbatim: blockedBanner)
                        .font(.caption)
                        .lineLimit(2)
                    Spacer()
                    Button { self.blockedBanner = nil } label: {
                        Image(systemName: "xmark").font(.caption2)
                    }
                    .buttonStyle(.plain)
                }
                .foregroundStyle(.orange)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.orange.opacity(0.14))
            }

            if let port = activePort, allowedStatuses.contains(where: { $0.port == port }) {
                PortWebView(
                    ports: session.ports,
                    port: port,
                    path: pathText,
                    reloadToken: reloadToken,
                    navAction: $navAction,
                    canGoBack: $canGoBack,
                    canGoForward: $canGoForward,
                    isLoading: $pageLoading,
                    onPathChanged: { newPath in
                        if newPath != pathText {
                            pathText = newPath
                            onChange(port, newPath)
                        }
                    },
                    onBlocked: { msg in
                        blockedBanner = msg
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityIdentifier("port-webview")
            } else {
                setupView
            }
        }
        .background(theme.swiftUIBackground)
        .task { await refreshPorts() }
        .sheet(item: $activeMenuSheet) { spec in
            VibeMenuSheet(spec: spec)
        }
    }

    // MARK: top bar

    private var topBar: some View {
        HStack(spacing: 6) {
            // Port switcher menu
            Button {
                var sections: [VibeMenuSection] = []
                if !allowedStatuses.isEmpty {
                    let allowedItems = allowedStatuses.map { item in
                        VibeMenuItem(
                            id: "port-allowed-\(item.port)",
                            title: ":\(item.port) " + (item.listening ? "●" : "○"),
                            symbol: "network",
                            tint: item.listening ? .green : theme.swiftUIMuted,
                            isSelected: item.port == activePort
                        ) {
                            selectPort(item.port)
                        }
                    }
                    sections.append(VibeMenuSection(title: String(appLocalized: "Allowed ports"), items: allowedItems))
                }
                let extraSites = discoveredSites.filter { site in !allowedStatuses.contains(where: { $0.port == site.port }) }
                if !extraSites.isEmpty {
                    let discoveredItems = extraSites.map { site in
                        VibeMenuItem(
                            id: "port-site-\(site.port)",
                            title: "\(site.name) (:\(site.port))",
                            symbol: "bolt.horizontal.circle"
                        ) {
                            Task { await allowAndOpen(port: site.port) }
                        }
                    }
                    sections.append(VibeMenuSection(title: String(appLocalized: "Detected dev servers"), items: discoveredItems))
                }
                var actionItems: [VibeMenuItem] = []
                if let activePort {
                    actionItems.append(VibeMenuItem(
                        title: String(appLocalized: "Remove :\(activePort) from allow-list"),
                        symbol: "trash",
                        isDestructive: true
                    ) {
                        Task { await disallowPort(activePort) }
                    })
                    actionItems.append(VibeMenuItem(
                        title: String(appLocalized: "Manage ports…"),
                        symbol: "slider.horizontal.3"
                    ) {
                        self.activePort = nil
                        onChange(nil, nil)
                    })
                }
                actionItems.append(VibeMenuItem(
                    title: String(appLocalized: "Refresh ports"),
                    symbol: "arrow.clockwise"
                ) {
                    Task { await refreshPorts() }
                })
                sections.append(VibeMenuSection(items: actionItems))
                activeMenuSheet = VibeMenuSpec(
                    title: String(appLocalized: "Select port"),
                    symbol: "network",
                    accessibilityID: "port-picker-sheet",
                    sections: sections
                )
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "network")
                        .font(.system(size: 11, weight: .semibold))
                    Text(verbatim: activePort.map { ":\($0)" } ?? String(appLocalized: "Port"))
                        .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                }
                .foregroundStyle(activePort != nil ? .white : theme.swiftUIForeground)
                .padding(.horizontal, 9)
                .frame(height: 30)
                .background(activePort != nil ? theme.swiftUIAccent : theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("port-picker")

            // Path bar
            HStack(spacing: 4) {
                TextField("/", text: $pathText)
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(theme.swiftUIForeground)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .submitLabel(.go)
                    .onSubmit {
                        let clean = RemotePort.normalizePath(pathText)
                        pathText = clean
                        onChange(activePort, clean)
                        reloadToken += 1
                    }
                    .accessibilityIdentifier("port-path-input")

                if pageLoading {
                    TaoGeometricLoader(size: .mini)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 30)
            .background(theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 0.7))

            Button { navAction = .back } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(canGoBack ? theme.swiftUIForeground : theme.swiftUIMuted.opacity(0.45))
                    .frame(width: 26, height: 30)
            }
            .buttonStyle(.plain)
            .disabled(!canGoBack)

            Button { navAction = .forward } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(canGoForward ? theme.swiftUIForeground : theme.swiftUIMuted.opacity(0.45))
                    .frame(width: 26, height: 30)
            }
            .buttonStyle(.plain)
            .disabled(!canGoForward)

            Button {
                if activePort != nil { reloadToken += 1 }
                else { Task { await refreshPorts() } }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(theme.swiftUIForeground)
                    .frame(width: 28, height: 30)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Reload")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(theme.swiftUISurface)
        .overlay(alignment: .bottom) { theme.swiftUIBorder.frame(height: 0.5) }
    }

    // MARK: allow-list & port picker landing

    private var setupView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Port preview")
                        .font(.headline)
                        .foregroundStyle(theme.swiftUIForeground)
                    Text("Forward an HTTP port running on \(session.profile.name) (loopback 127.0.0.1 only; off-machine redirects are blocked).")
                        .font(.caption)
                        .foregroundStyle(theme.swiftUIMuted)
                }

                if let errorMessage {
                    Text(verbatim: errorMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                }

                // Add & open port row
                HStack(spacing: 8) {
                    TextField("Port (e.g. 3000)", text: $newPortInput)
                        .keyboardType(.numberPad)
                        .font(.system(size: 14, design: .monospaced))
                        .padding(.horizontal, 12)
                        .frame(height: 38)
                        .background(theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 0.8))
                        .accessibilityIdentifier("port-number-input")

                    Button("Open") {
                        Task { await allowAndOpenInput() }
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .frame(height: 38)
                    .background(theme.swiftUIAccent, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("port-open-button")
                }

                // Auto-discovered live local dev servers on the host (Stage 7: `getLocalSites`)
                if !discoveredSites.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Detected on \(session.profile.name)")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(theme.swiftUIMuted)
                            Spacer()
                            if scanningSites {
                                TaoGeometricLoader(size: .mini)
                            }
                        }
                        ForEach(discoveredSites) { site in
                            HStack(spacing: 10) {
                                Circle()
                                    .fill(Color.green)
                                    .frame(width: 8, height: 8)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(verbatim: site.name)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(theme.swiftUIForeground)
                                        .lineLimit(1)
                                    Text(verbatim: "\(site.protocolName)://127.0.0.1:\(site.port)")
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(theme.swiftUIMuted)
                                }
                                Spacer()
                                Button("Open") {
                                    Task { await allowAndOpen(port: site.port) }
                                }
                                .font(.caption.weight(.semibold))
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                .accessibilityIdentifier("port-discovered-\(site.port)")
                            }
                            .padding(10)
                            .background(theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 0.8))
                        }
                    }
                } else if scanningSites {
                    HStack(spacing: 8) {
                        TaoGeometricLoader(size: .mini)
                        Text("Scanning local dev servers…")
                            .font(.caption)
                            .foregroundStyle(theme.swiftUIMuted)
                    }
                }

                // Quick dev port presets
                VStack(alignment: .leading, spacing: 8) {
                    Text("Common dev ports")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(theme.swiftUIMuted)
                    HStack(spacing: 8) {
                        ForEach(Self.quickPorts, id: \.self) { p in
                            Button {
                                Task { await allowAndOpen(port: p) }
                            } label: {
                                Text(verbatim: ":\(p)")
                                    .font(.caption.weight(.medium).monospaced())
                                    .foregroundStyle(theme.swiftUIForeground)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(theme.swiftUISurfaceElevated, in: Capsule())
                                    .overlay(Capsule().strokeBorder(theme.swiftUIBorder, lineWidth: 0.8))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                // Allowed ports list
                if !allowedStatuses.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Allowed ports")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(theme.swiftUIMuted)
                        ForEach(allowedStatuses) { item in
                            HStack(spacing: 10) {
                                Circle()
                                    .fill(item.listening ? Color.green : theme.swiftUIMuted.opacity(0.45))
                                    .frame(width: 8, height: 8)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(verbatim: "http://127.0.0.1:\(item.port)")
                                        .font(.subheadline.weight(.medium).monospaced())
                                        .foregroundStyle(theme.swiftUIForeground)
                                    Text(item.listening ? "Listening" : "Not listening")
                                        .font(.caption2)
                                        .foregroundStyle(item.listening ? .green : theme.swiftUIMuted)
                                }
                                Spacer()
                                Button("Open") { selectPort(item.port) }
                                    .font(.caption.weight(.semibold))
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.small)
                                Button(role: .destructive) {
                                    Task { await disallowPort(item.port) }
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.caption)
                                        .foregroundStyle(theme.swiftUIMuted)
                                        .frame(width: 28, height: 28)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(10)
                            .background(theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 0.8))
                        }
                    }
                } else if loadingList {
                    TaoGeometricLoader(size: .regular).frame(maxWidth: .infinity).padding()
                }
            }
            .padding(16)
        }
    }

    // MARK: actions

    private func selectPort(_ port: Int) {
        errorMessage = nil
        blockedBanner = nil
        activePort = port
        let clean = RemotePort.normalizePath(pathText)
        pathText = clean
        onChange(port, clean)
        reloadToken += 1
    }

    private func refreshPorts() async {
        loadingList = true
        scanningSites = true
        defer {
            loadingList = false
            scanningSites = false
        }
        async let listTask: Result<RemotePort.PortListResult, Error> = {
            do { return .success(try await session.ports.list()) }
            catch { return .failure(error) }
        }()
        async let sitesTask: [RemotePort.LocalSite]? = try? session.ports.discoverLocalSites()
        switch await listTask {
        case .success(let result):
            allowedStatuses = result.statuses
            hostPort = result.hostPort
            errorMessage = nil
        case .failure(let error):
            errorMessage = error.localizedDescription
        }
        if let sites = await sitesTask {
            discoveredSites = sites
        }
    }

    private func allowAndOpenInput() async {
        let trimmed = newPortInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let port = Int(trimmed), RemotePort.isValidPort(port) else {
            errorMessage = RemotePort.PortError.invalidPort.localizedDescription
            return
        }
        newPortInput = ""
        await allowAndOpen(port: port)
    }

    private func allowAndOpen(port: Int) async {
        errorMessage = nil
        do {
            _ = try await session.ports.allow(port: port)
            await refreshPorts()
            selectPort(port)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func disallowPort(_ port: Int) async {
        do {
            _ = try await session.ports.disallow(port: port)
            if activePort == port {
                activePort = nil
                onChange(nil, nil)
            }
            await refreshPorts()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: WKWebView + WKURLSchemeHandler

private struct PortWebView: UIViewRepresentable {
    enum NavAction: Equatable { case back, forward }

    let ports: RemotePort
    let port: Int
    let path: String
    let reloadToken: Int
    @Binding var navAction: NavAction?
    @Binding var canGoBack: Bool
    @Binding var canGoForward: Bool
    @Binding var isLoading: Bool
    let onPathChanged: (String) -> Void
    let onBlocked: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(ports: ports, activePort: port, onPathChanged: onPathChanged, onBlocked: onBlocked, parent: self)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.setURLSchemeHandler(context.coordinator, forURLScheme: RemotePort.customScheme)
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.allowsBackForwardNavigationGestures = true
        web.isOpaque = false
        web.backgroundColor = .clear
        context.coordinator.webView = web
        if let url = RemotePort.customURL(port: port, path: path) {
            context.coordinator.lastLoaded = (port, path, reloadToken)
            web.load(URLRequest(url: url))
        }
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        let c = context.coordinator
        c.parent = self
        c.activePort = port
        if let action = navAction {
            DispatchQueue.main.async { navAction = nil }
            switch action {
            case .back: if web.canGoBack { web.goBack() }
            case .forward: if web.canGoForward { web.goForward() }
            }
            return
        }
        if c.lastLoaded?.0 != port || c.lastLoaded?.1 != path || c.lastLoaded?.2 != reloadToken {
            c.lastLoaded = (port, path, reloadToken)
            if let url = RemotePort.customURL(port: port, path: path) {
                web.load(URLRequest(url: url))
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, WKURLSchemeHandler, WKNavigationDelegate {
        let ports: RemotePort
        var activePort: Int
        let onPathChanged: (String) -> Void
        let onBlocked: (String) -> Void
        var parent: PortWebView
        weak var webView: WKWebView?
        var lastLoaded: (Int, String, Int)?
        private var inflight: [ObjectIdentifier: Task<Void, Never>] = [:]

        init(ports: RemotePort, activePort: Int, onPathChanged: @escaping (String) -> Void,
             onBlocked: @escaping (String) -> Void, parent: PortWebView) {
            self.ports = ports
            self.activePort = activePort
            self.onPathChanged = onPathChanged
            self.onBlocked = onBlocked
            self.parent = parent
        }

        // MARK: WKURLSchemeHandler

        nonisolated func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
            let taskID = ObjectIdentifier(urlSchemeTask as AnyObject)
            let request = urlSchemeTask.request
            Task { @MainActor [weak self] in
                guard let self else { return }
                let runner = Task { @MainActor [weak self] in
                    guard let self else { return }
                    await self.handle(urlSchemeTask, request: request, id: taskID)
                }
                self.inflight[taskID] = runner
            }
        }

        nonisolated func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
            let taskID = ObjectIdentifier(urlSchemeTask as AnyObject)
            Task { @MainActor [weak self] in
                self?.inflight.removeValue(forKey: taskID)?.cancel()
            }
        }

        private func handle(_ schemeTask: any WKURLSchemeTask, request: URLRequest, id: ObjectIdentifier) async {
            defer { inflight.removeValue(forKey: id) }
            guard let url = request.url, let parsed = RemotePort.parseCustomURL(url), parsed.port == activePort else {
                guard !Task.isCancelled else { return }
                onBlocked(String(appLocalized: "Blocked request outside allowed port"))
                schemeTask.didFailWithError(URLError(.noPermissionsToReadFile))
                return
            }
            var headers: [String: String] = [:]
            for (k, v) in request.allHTTPHeaderFields ?? [:] { headers[k] = v }
            do {
                let res = try await ports.fetch(
                    port: parsed.port,
                    path: parsed.path,
                    method: request.httpMethod ?? "GET",
                    headers: headers,
                    body: request.httpBody
                )
                guard !Task.isCancelled else { return }

                // Same-port redirect: navigate smoothly inside our custom scheme.
                if let redirectPath = res.redirectPath, (300...399).contains(res.status),
                   let nextURL = RemotePort.customURL(port: parsed.port, path: redirectPath) {
                    var respHeaders = res.headers
                    respHeaders["Location"] = nextURL.absoluteString
                    if let httpResp = HTTPURLResponse(url: url, statusCode: res.status, httpVersion: "HTTP/1.1", headerFields: respHeaders) {
                        schemeTask.didReceive(httpResp)
                        schemeTask.didReceive(res.body)
                        schemeTask.didFinish()
                        return
                    }
                }

                var respHeaders = res.headers
                if respHeaders["content-type"] == nil && respHeaders["Content-Type"] == nil {
                    respHeaders["Content-Type"] = res.contentType
                }
                let response = HTTPURLResponse(url: url, statusCode: res.status, httpVersion: "HTTP/1.1", headerFields: respHeaders)
                    ?? URLResponse(url: url, mimeType: res.contentType, expectedContentLength: res.body.count, textEncodingName: nil)
                schemeTask.didReceive(response)
                schemeTask.didReceive(res.body)
                schemeTask.didFinish()
            } catch let err as RemotePort.PortError {
                guard !Task.isCancelled else { return }
                if case .blockedRedirect(let msg) = err { onBlocked(msg) }
                let html = """
                <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
                <style>
                :root{color-scheme:light dark;}
                body{font-family:-apple-system,system-ui,sans-serif;margin:0;padding:28px 20px;background:#0e0f12;color:#f2f3f5;line-height:1.5;}
                .card{max-width:420px;margin:12vh auto 0;padding:20px;border-radius:16px;background:rgba(255,255,255,0.05);border:1px solid rgba(255,255,255,0.1);}
                h3{margin:0 0 8px;font-size:17px;font-weight:600;}
                p{margin:0;font-size:14px;color:rgba(242,243,245,0.72);}
                @media (prefers-color-scheme: light){
                  body{background:#f5f6f8;color:#14161a;}
                  .card{background:#ffffff;border-color:rgba(20,22,26,0.09);}
                  p{color:rgba(20,22,26,0.68);}
                }
                </style></head><body><div class="card"><h3>Port :\(parsed.port)</h3><p>\(Self.escapeHTML(err.localizedDescription))</p></div></body></html>
                """
                let data = Data(html.utf8)
                let resp = HTTPURLResponse(url: url, statusCode: 502, httpVersion: "HTTP/1.1",
                                           headerFields: ["Content-Type": "text/html; charset=utf-8"])
                    ?? URLResponse(url: url, mimeType: "text/html", expectedContentLength: data.count, textEncodingName: "utf-8")
                schemeTask.didReceive(resp)
                schemeTask.didReceive(data)
                schemeTask.didFinish()
            } catch {
                guard !Task.isCancelled else { return }
                schemeTask.didFailWithError(error)
            }
        }

        // MARK: WKNavigationDelegate — strictly block any navigation off the allowed loopback port

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let url = navigationAction.request.url else { decisionHandler(.cancel); return }
            if let parsed = RemotePort.parseCustomURL(url), parsed.port == activePort {
                decisionHandler(.allow)
                return
            }
            if url.absoluteString == "about:blank" {
                decisionHandler(.allow)
                return
            }
            onBlocked(String(appLocalized: "External navigation blocked: \(url.host ?? url.absoluteString)"))
            decisionHandler(.cancel)
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            syncNavState(webView, loading: true)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            syncNavState(webView, loading: false)
            if let url = webView.url, let parsed = RemotePort.parseCustomURL(url) {
                lastLoaded = (parsed.port, parsed.path, parent.reloadToken)
                onPathChanged(parsed.path)
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
            syncNavState(webView, loading: false)
        }

        private func syncNavState(_ webView: WKWebView, loading: Bool) {
            parent.isLoading = loading
            parent.canGoBack = webView.canGoBack
            parent.canGoForward = webView.canGoForward
        }

        private static func escapeHTML(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
        }
    }
}
