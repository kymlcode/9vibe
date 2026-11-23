import SwiftUI
import VibeTransport

/// Live streamed Remote Browser block backed by the host's Chrome engine (`RemoteBrowser` + `DesktopRenderer`).
struct RemoteBrowserView: View {
    let session: HostSession
    let initialURL: String?
    var hidden = false
    var onURLChanged: (String) -> Void = { _ in }

    @State private var renderer = DesktopRenderer()
    @State private var frameImage: CGImage?
    @State private var streamSize = CGSize(width: 390, height: 700)
    @State private var targetId: String?
    @State private var urlText = ""
    @State private var loading = true
    @State private var error: String?
    @State private var showingTextInput = false
    @State private var textDraft = ""
    @State private var lastDrag: CGPoint?

    var body: some View {
        VStack(spacing: 0) {
            browserBar
            GeometryReader { geo in
                ZStack {
                    Color.black
                    if let frameImage {
                        Image(decorative: frameImage, scale: 1)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: geo.size.width, height: geo.size.height)
                            .contentShape(Rectangle())
                            .gesture(
                                DragGesture(minimumDistance: 0)
                                    .onChanged { value in
                                        guard let tid = targetId else { return }
                                        let pt = mapPoint(value.location, in: geo.size)
                                        if let prev = lastDrag {
                                            let dx = -(pt.x - prev.x) * 1.4
                                            let dy = -(pt.y - prev.y) * 1.4
                                            if abs(dx) > 1 || abs(dy) > 1 {
                                                session.browser.scroll(targetId: tid, x: pt.x, y: pt.y, deltaX: dx, deltaY: dy)
                                            }
                                        }
                                        lastDrag = pt
                                    }
                                    .onEnded { value in
                                        defer { lastDrag = nil }
                                        guard let tid = targetId else { return }
                                        let dist = hypot(value.translation.width, value.translation.height)
                                        if dist < 10 {
                                            let pt = mapPoint(value.location, in: geo.size)
                                            session.browser.tap(targetId: tid, x: pt.x, y: pt.y)
                                        }
                                    }
                            )
                    } else if let error {
                        VStack(spacing: 10) {
                            Image(systemName: "globe").font(.largeTitle).foregroundStyle(.secondary)
                            Text("Could not start Remote browser").font(.headline)
                            Text(verbatim: error).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                            Button("Retry") { Task { await start(size: geo.size) } }.buttonStyle(.borderedProminent)
                        }
                        .padding(24)
                    } else {
                        VStack(spacing: 10) {
                            ProgressView().controlSize(.large)
                            Text("Starting Remote browser…").font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
                .onAppear {
                    if !hidden { Task { await start(size: geo.size) } }
                }
                .onChange(of: hidden) { _, now in
                    if now {
                        session.browser.stopStream()
                    } else {
                        Task { await start(size: geo.size) }
                    }
                }
                .onDisappear {
                    session.browser.stopStream()
                }
            }
        }
        .background(Color.black)
        .environment(\.colorScheme, .dark)
        .alert("Send text to browser", isPresented: $showingTextInput) {
            TextField("Text to type", text: $textDraft)
            Button("Send") {
                if let tid = targetId, !textDraft.isEmpty {
                    session.browser.typeText(targetId: tid, text: textDraft)
                }
                textDraft = ""
            }
            Button("Cancel", role: .cancel) { textDraft = "" }
        }
    }

    private var browserBar: some View {
        HStack(spacing: 6) {
            navButton("chevron.left", label: "Back") {
                guard let tid = targetId else { return }
                Task { try? await session.browser.back(targetId: tid) }
            }
            navButton("chevron.right", label: "Forward") {
                guard let tid = targetId else { return }
                Task { try? await session.browser.forward(targetId: tid) }
            }
            navButton("arrow.clockwise", label: "Reload") {
                guard let tid = targetId else { return }
                Task { try? await session.browser.reload(targetId: tid) }
            }
            TextField("URL or search", text: $urlText)
                .font(.system(size: 13))
                .foregroundStyle(.white)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
                .submitLabel(.go)
                .onSubmit { navigate() }
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            navButton("keyboard", label: "Keyboard") {
                showingTextInput = true
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Color(white: 0.08))
        .overlay(alignment: .bottom) { Color.white.opacity(0.1).frame(height: 0.5) }
    }

    private func navButton(_ symbol: String, label: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white.opacity(0.85))
                .frame(width: 28, height: 30)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func start(size: CGSize) async {
        guard session.phase == .connected else { return }
        loading = true
        error = nil
        let w = max(360, Int(size.width.rounded()))
        let h = max(480, Int(size.height.rounded()))
        renderer.onDirty = { [renderer] in
            renderer.snapshot { snap in
                if let img = snap.image { frameImage = img }
                if snap.timestamp > 0 { session.browser.ack(timestamp: snap.timestamp) }
            }
        }
        session.browser.onDimensions = { dims in
            streamSize = CGSize(width: dims.width, height: dims.height)
            renderer.reset(width: dims.width, height: dims.height)
        }
        session.browser.onBatch = { batch in
            renderer.draw(batch)
        }
        do {
            let tid: String
            if let existing = targetId {
                tid = existing
            } else {
                let startURL = initialURL ?? (urlText.isEmpty ? "https://www.google.com" : urlText)
                let tab = try await session.browser.openTab(url: startURL)
                tid = tab.id
                urlText = tab.url
                onURLChanged(tab.url)
            }
            streamSize = CGSize(width: w, height: h)
            renderer.reset(width: w, height: h)
            let live = try await session.browser.startStream(targetId: tid, width: w, height: h, scale: 1, mobile: true)
            targetId = live
            loading = false
        } catch {
            self.error = String(describing: error)
            loading = false
        }
    }

    private func navigate() {
        let normalized = RemoteBrowser.normalizeURL(urlText)
        urlText = normalized
        onURLChanged(normalized)
        guard let tid = targetId else { return }
        Task { try? await session.browser.navigate(targetId: tid, url: normalized) }
    }

    private func mapPoint(_ point: CGPoint, in container: CGSize) -> CGPoint {
        guard container.width > 0, container.height > 0, streamSize.width > 0, streamSize.height > 0 else { return .zero }
        let scale = min(container.width / streamSize.width, container.height / streamSize.height)
        let drawnW = streamSize.width * scale
        let drawnH = streamSize.height * scale
        let ox = (container.width - drawnW) / 2
        let oy = (container.height - drawnH) / 2
        let x = min(max((point.x - ox) / scale, 0), streamSize.width)
        let y = min(max((point.y - oy) / scale, 0), streamSize.height)
        return CGPoint(x: x, y: y)
    }
}
