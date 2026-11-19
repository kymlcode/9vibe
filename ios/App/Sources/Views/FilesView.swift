import SwiftUI
import VibeTransport

/// Browse the computer's files, read-only: folders, then a text file or a picture. Shown in a workspace block (`embedded`;
/// a file opens in a sheet over the workspace) or on its own in a sheet. Names and contents come from the computer and are
/// shown with `Text(verbatim:)`: no markup, no links, nothing tappable inside them.
struct FilesView: View {
    let session: HostSession
    var embedded = false
    /// The folder to open first (nil: the computer's starting folder). A folder that is gone falls back to that.
    var startPath: String? = nil
    /// Runs with each folder that loads, so a block can remember where it was.
    var onPathChange: ((String) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var model: FilesModel
    @State private var viewing: RemoteFiles.Entry?

    init(session: HostSession, embedded: Bool = false, startPath: String? = nil, onPathChange: ((String) -> Void)? = nil) {
        self.session = session
        self.embedded = embedded
        self.startPath = startPath
        self.onPathChange = onPathChange
        _model = State(initialValue: FilesModel(files: session.files))
    }

    var body: some View {
        Group {
            if embedded { inBlock } else { inSheet }
        }
        .task {
            await model.open(startPath)
            if startPath != nil, case .failed = model.folder { await model.open(nil) }
        }
        .onChange(of: loadedPath) { _, path in if let path { onPathChange?(path) } }
        // The connection was replaced while it was open: bring the list up to date instead of leaving stale content.
        .onChange(of: session.phase) { _, phase in if phase == .connected { Task { await model.reload() } } }
    }

    private var loadedPath: String? { if case .loaded(let listing) = model.folder { listing.path } else { nil } }

    /// In a block: a slim bar instead of a navigation bar (the workspace already has one); a file opens in a sheet.
    private var inBlock: some View {
        VStack(spacing: 0) {
            HStack {
                Text(verbatim: title).font(.subheadline.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 8)
                menu
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            content
        }
        .sheet(item: $viewing) { entry in
            NavigationStack {
                FileTextView(entry: entry, model: model)
                    .toolbar { ToolbarItem(placement: .topBarLeading) { Button("Done") { viewing = nil }.accessibilityIdentifier("file-done") } }
            }
        }
        .alert("Couldn't load this folder", isPresented: noticeShown, presenting: model.notice) { _ in
            Button("OK", role: .cancel) {}
        } message: { failure in
            FailureText(failure)
        }
    }

    private var noticeShown: Binding<Bool> {
        Binding(get: { model.notice != nil }, set: { if !$0 { model.notice = nil } })
    }

    private var inSheet: some View {
        NavigationStack {
            content
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) { Button("Done") { dismiss() }.accessibilityIdentifier("files-done") }
                    ToolbarItem(placement: .topBarTrailing) { menu }
                }
                .navigationDestination(item: $viewing) { entry in FileTextView(entry: entry, model: model) }
                .alert("Couldn't load this folder", isPresented: noticeShown, presenting: model.notice) { _ in
                    Button("OK", role: .cancel) {}
                } message: { failure in
                    FailureText(failure)
                }
        }
    }

    private var title: String {
        if case .loaded(let listing) = model.folder { return Self.leaf(of: listing.path) }
        return String(localized: "Files")
    }

    /// The last path component for the title; the whole path is shown above the list.
    static func leaf(of path: String) -> String {
        let last = path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init)
        return last ?? path
    }

    @ViewBuilder
    private var content: some View {
        switch model.folder {
        case .loading:
            ProgressView().controlSize(.large).frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityIdentifier("files-loading")
        case .failed(let failure):
            VStack(spacing: 14) {
                FailureText(failure).multilineTextAlignment(.center)
                Button("Retry") { Task { await model.reload() } }.buttonStyle(.borderedProminent).accessibilityIdentifier("files-retry")
            }
            .padding(28).frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityIdentifier("files-failed")
        case .loaded(let listing):
            list(listing)
        }
    }

    private func list(_ listing: RemoteFiles.Listing) -> some View {
        List {
            Section {
                if !listing.isTop {
                    Button { Task { await model.up() } } label: { Label("Parent folder", systemImage: "arrow.up.left") }
                        .accessibilityIdentifier("files-up")
                }
                ForEach(listing.entries) { entry in row(entry) }
                if listing.entries.isEmpty { Text("No items to show").foregroundStyle(.secondary) }
            } header: {
                Text(verbatim: listing.path).lineLimit(2).truncationMode(.middle).textCase(nil)
                    .accessibilityIdentifier("files-path")
            } footer: {
                if listing.truncated { Text("Showing the first 300 items. The computer does not send more.") }
            }
        }
        .accessibilityIdentifier("files-list")
        .refreshable { await model.reload() }
    }

    private func row(_ entry: RemoteFiles.Entry) -> some View {
        Button {
            switch entry.kind {
            case .folder: Task { await model.open(entry.path) }
            case .file, .binary: viewing = entry
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: entry.isImage && entry.kind == .file ? "photo" : Self.symbol(for: entry.kind)).foregroundStyle(entry.kind == .folder ? Color.accentColor : .secondary).frame(width: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: entry.name).foregroundStyle(.primary).lineLimit(2)
                    if let detail = Self.detail(entry) { Text(verbatim: detail).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 0)
                if entry.kind == .folder { Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.tertiary) }
            }
        }
        // Plain: the default button style tints the whole label with the accent colour, which made every name look disabled.
        .buttonStyle(.plain)
        .accessibilityIdentifier("file-\(entry.name)")
    }

    static func symbol(for kind: RemoteFiles.Kind) -> String {
        switch kind {
        case .folder: "folder"
        case .file: "doc.text"
        case .binary: "doc.zipper"
        }
    }

    static func detail(_ entry: RemoteFiles.Entry) -> String? {
        var parts: [String] = []
        if let size = entry.size { parts.append(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)) }
        if let date = entry.modified { parts.append(date.formatted(date: .abbreviated, time: .shortened)) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var menu: some View {
        Menu {
            Toggle(isOn: Binding(get: { model.showHidden }, set: { _ in Task { await model.toggleHidden() } })) {
                Label("Show hidden files", systemImage: "eye")
            }
            Button { Task { await model.reload() } } label: { Label("Refresh", systemImage: "arrow.clockwise") }
        } label: {
            Image(systemName: "ellipsis.circle").accessibilityLabel("More").accessibilityIdentifier("files-menu")
        }
    }
}

/// One file: a text (small ones with one request, big ones downloaded with a progress bar) or a picture. Starts when it
/// appears and stops when it goes away (the download is cancelled and the computer told to stop sending); a file that
/// cannot be shown says why instead of showing nothing. Nothing is written to the phone's storage.
struct FileTextView: View {
    let entry: RemoteFiles.Entry
    let model: FilesModel
    @State private var state: FilesModel.ViewState = .loading
    @State private var job: Task<Void, Never>?
    @State private var control = RemoteFiles.OpenControl()

    var body: some View {
        content
            .navigationTitle(entry.name)
            .navigationBarTitleDisplayMode(.inline)
            .task { start() }
            .onDisappear { control.leave(); job?.cancel() }
    }

    private func start() {
        control.leave()                           // an older run for this screen has nobody to show its result to
        job?.cancel()
        let mine = RemoteFiles.OpenControl()
        control = mine
        // A file that will be downloaded shows its progress bar and Cancel from the start, not after the first bytes.
        if let size = entry.size, entry.isImage || !entry.canPreview { state = .downloading(received: 0, total: size) } else { state = .loading }
        job = Task {
            let result = await model.load(entry, control: mine) { received, total in
                guard control === mine else { return }
                switch state {
                case .loading, .downloading: state = .downloading(received: received, total: total)
                default: break
                }
            }
            // Only a screen that went away (or was restarted) has no use for the result: a Cancel tap is an answer too.
            guard !mine.leftScreen else { return }
            state = result
        }
    }

    private func cancelTapped() {
        control.cancel()
        job?.cancel()
    }

    @ViewBuilder
    private var content: some View {
        switch state {
        case .loading:
            ProgressView().controlSize(.large).frame(maxWidth: .infinity, maxHeight: .infinity)
        case .downloading(let received, let total):
            progress(received, total)
        case .loaded(.text(let preview)):
            TextBody(preview: preview)
        case .loaded(.image(let image)):
            ImageBody(image: image, name: entry.name)
        case .cancelled:
            VStack(spacing: 14) {
                Text("Download cancelled").foregroundStyle(.secondary)
                Button("Retry") { start() }.buttonStyle(.borderedProminent).accessibilityIdentifier("file-retry")
            }
            .padding(28).frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityIdentifier("file-cancelled")
        case .unavailable(.binary):
            note { Text("This file can't be shown as text.") }
        case .unavailable(.notAFile):
            note { Text("This is not a regular file (a pipe or a device), so it can't be opened.") }
        case .unavailable(.tooLarge(let bytes)):
            note {
                let limit = ByteCountFormatter.string(fromByteCount: Int64(RemoteFiles.downloadLimit), countStyle: .file)
                if let bytes {
                    Text("This file is too large to open (\(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))). Files up to \(limit) can be opened.")
                } else {
                    Text("This file is too large to open. Files up to \(limit) can be opened.")
                }
            }
        case .failed(let failure):
            VStack(spacing: 14) {
                FailureText(failure).multilineTextAlignment(.center)
                Button("Retry") { start() }.buttonStyle(.borderedProminent).accessibilityIdentifier("file-retry")
            }
            .padding(28).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func progress(_ received: Int, _ total: Int) -> some View {
        VStack(spacing: 16) {
            ProgressView(value: Double(received), total: Double(max(total, 1)))
                .accessibilityIdentifier("file-progress")
            Text("\(ByteCountFormatter.string(fromByteCount: Int64(received), countStyle: .file)) of \(ByteCountFormatter.string(fromByteCount: Int64(total), countStyle: .file))")
                .font(.footnote).foregroundStyle(.secondary).monospacedDigit()
            Button("Cancel", role: .cancel) { cancelTapped() }
                .buttonStyle(.bordered).accessibilityIdentifier("file-cancel")
        }
        .padding(28).frame(maxWidth: 420).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func note<T: View>(@ViewBuilder _ text: () -> T) -> some View {
        text().foregroundStyle(.secondary).multilineTextAlignment(.center).padding(28)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityIdentifier("file-unavailable")
    }
}

/// Plain text in pieces: the pieces are built lazily, so half a megabyte does not stall the screen. No markup, no links.
private struct TextBody: View {
    let preview: RemoteFiles.TextPreview
    private let pieces: [RemoteFiles.TextPiece]

    init(preview: RemoteFiles.TextPreview) {
        self.preview = preview
        pieces = RemoteFiles.textPieces(of: preview.text)
    }

    var body: some View {
        ScrollView {
            if preview.text.isEmpty {
                Text("This file is empty").foregroundStyle(.secondary).padding()
            } else {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if preview.isTruncated {
                        Text("Showing the first \(ByteCountFormatter.string(fromByteCount: Int64(preview.shownBytes), countStyle: .file)) of \(ByteCountFormatter.string(fromByteCount: Int64(preview.totalBytes), countStyle: .file)).")
                            .font(.footnote).foregroundStyle(.secondary).padding(.bottom, 10)
                            .accessibilityIdentifier("file-truncated")
                    }
                    ForEach(Array(pieces.enumerated()), id: \.offset) { _, piece in
                        Text(verbatim: piece.text)
                            .font(.system(.footnote, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding()
            }
        }
        .accessibilityIdentifier("file-text")
    }
}

/// A picture, pinch to zoom, double-tap to zoom in and out. It cannot be saved or shared from here.
private struct ImageBody: View {
    let image: DecodedImage
    let name: String

    var body: some View {
        ZoomableImage(image: UIImage(cgImage: image.cgImage), label: name)
            .ignoresSafeArea(edges: .bottom)
            .overlay(alignment: .bottom) {
                if image.wasShrunk {
                    Text("Shown at reduced size (the original is \(image.originalWidth) × \(image.originalHeight) pixels).")
                        .font(.caption).multilineTextAlignment(.center).padding(8)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 8)).padding()
                }
            }
    }
}

private struct ZoomableImage: UIViewRepresentable {
    let image: UIImage
    let label: String

    func makeUIView(context: Context) -> ZoomScrollView { ZoomScrollView(image: image, label: label) }
    func updateUIView(_ view: ZoomScrollView, context: Context) {}
}

final class ZoomScrollView: UIScrollView, UIScrollViewDelegate {
    private let imageView: UIImageView

    init(image: UIImage, label: String) {
        imageView = UIImageView(image: image)
        super.init(frame: .zero)
        delegate = self
        minimumZoomScale = 1
        maximumZoomScale = 8
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        backgroundColor = .systemBackground
        imageView.contentMode = .scaleAspectFit
        addSubview(imageView)
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(toggleZoom(_:)))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)
        isAccessibilityElement = true
        accessibilityLabel = label
        accessibilityTraits = .image
        accessibilityIdentifier = "file-image"
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        // At rest the picture fills the view (aspect fit); while zoomed UIKit owns the geometry.
        if zoomScale == minimumZoomScale, imageView.frame.size != bounds.size {
            imageView.frame = bounds
            contentSize = bounds.size
        }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

    @objc private func toggleZoom(_ tap: UITapGestureRecognizer) {
        if zoomScale > minimumZoomScale {
            setZoomScale(minimumZoomScale, animated: true)
            return
        }
        let target: CGFloat = 3
        let point = tap.location(in: imageView)
        let size = CGSize(width: bounds.width / target, height: bounds.height / target)
        zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height), animated: true)
    }
}

private struct FailureText: View {
    let failure: FilesModel.Failure
    init(_ failure: FilesModel.Failure) { self.failure = failure }

    var body: some View {
        switch failure {
        case .notConnected: Text("Not connected to the computer. This works again once the connection is back.")
        case .accessDenied: Text("The computer does not allow access to this location.")
        case .notFound: Text("This item no longer exists.")
        case .notAFile: Text("This is not a regular file (a pipe or a device), so it can't be opened.")
        case .timedOut: Text("The computer did not answer in time.")
        case .transferFailed: Text("The computer stopped sending this file. Check the connection and try again.")
        case .badImage: Text("This image can't be shown. It may be damaged, or in a format this iPhone does not support.")
        case .host(let text): Text(verbatim: text)
        case .other: Text("Something went wrong.")
        }
    }
}
