import AppKit
import AVFoundation
import AVKit
import PDFKit
import QuickLookUI
import SwiftUI
import UniformTypeIdentifiers
import VibeTransport
import WorkbenchCore

/// 1:1 T3 Code `FilePreviewPanel` + `FileExplorerPane` with Universal Format Support & Dual-Panel Slot Isolation:
/// - Supports TWO independent `FilesPanel` instances simultaneously (`slot: .primary` & `slot: .secondary`).
/// - Opens ANY file format without `tooLarge` or `binary` errors:
///   - Video & Audio (`mp4`, `mov`, `m4v`, `webm`, `mkv`, `mp3`, `m4a`, `wav`, `flac`, `aac`, `ogg`, etc.) via native `AVPlayerView`.
///   - Images (`png`, `jpg`, `gif`, `webp`, `heic`, `bmp`, `tiff`, `icns`, `svg`, etc.) with zoom controls.
///   - PDF documents via native `PDFView` (continuous zoomable pages + text selection).
///   - Office docs, archives, fonts, 3D models & binaries via macOS `QLPreviewView` + Hex/Metadata Inspector + Open in Default App.
///   - Text/code/logs of any size (editable up to 2 MB; instant head+tail preview for multi-hundred-MB logs).
struct FilesPanel: View {
    enum Slot: String {
        case primary
        case secondary
    }

    private enum PreviewItem {
        case text(path: String, content: String, readOnlyNote: String?)
        case image(path: String, image: NSImage, localURL: URL?)
        case media(path: String, url: URL, isAudioOnly: Bool)
        case pdf(path: String, url: URL)
        case quickLook(path: String, url: URL, fileSize: Int64?, hexPreview: String)
    }

    @Bindable var model: WorkbenchModel
    let session: ComputerSession
    let startPath: String?
    var slot: Slot = .primary

    @AppStorage("workbenchFileExplorerWidth") private var savedExplorerWidth: Double = 215
    @State private var showExplorer = true
    @State private var dragStartExplorerWidth: CGFloat?

    @State private var rootListing: RemoteFiles.Listing?
    @State private var childrenByPath: [String: [RemoteFiles.Entry]] = [:]
    @State private var expandedFolders: Set<String> = []
    @State private var loadingFolders: Set<String> = []
    @State private var selectedPath: String?
    @State private var error: String?
    @State private var loading = false
    @State private var loadingFile = false
    @State private var transferProgress: (received: Int, total: Int)? = nil
    @State private var openPreview: PreviewItem?
    @State private var showHexForQuickLook = false
    @State private var imageZoom: CGFloat = 1.0
    @State private var editText = ""
    @State private var savedContent = ""
    @State private var saving = false
    @State private var showHidden = false
    @State private var query = ""
    @State private var openTask: Task<Void, Never>?

    private var files: RemoteFiles { session.files }

    private static let videoExtensions: Set<String> = [
        "mp4", "mov", "m4v", "webm", "mkv", "avi", "mpg", "mpeg", "3gp", "ts"
    ]
    private static let audioExtensions: Set<String> = [
        "mp3", "m4a", "wav", "aac", "flac", "ogg", "oga", "opus", "caf", "aiff", "aif", "wma"
    ]
    private static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "bmp", "tiff", "tif", "ico", "icns", "avif"
    ]
    private static let quickLookBinaryExtensions: Set<String> = [
        "doc", "docx", "xls", "xlsx", "ppt", "pptx", "pages", "numbers", "key", "rtf", "rtfd",
        "zip", "tar", "gz", "tgz", "bz2", "xz", "7z", "rar", "dmg", "pkg", "iso",
        "usdz", "scn", "dae", "obj", "stl", "ttf", "otf", "woff", "woff2",
        "sqlite", "sqlite3", "db", "wasm", "dylib", "so", "a", "o", "pyc", "class", "jar", "ipa", "apk"
    ]

    private var hasPreview: Bool {
        openPreview != nil || loadingFile
    }

    private var activePreviewPath: String? {
        switch openPreview {
        case .text(let path, _, _),
             .image(let path, _, _),
             .media(let path, _, _),
             .pdf(let path, _),
             .quickLook(let path, _, _, _):
            return path
        case nil:
            return nil
        }
    }

    private var targetPathBindingValue: String? {
        slot == .primary ? model.filesTargetPath : model.files2TargetPath
    }

    private func clearTargetPathBinding() {
        if slot == .primary {
            model.filesTargetPath = nil
        } else {
            model.files2TargetPath = nil
        }
    }

    /// The path currently represented by the breadcrumb bar (open file > selected tree item > current root folder).
    private var breadcrumbPath: String {
        activePreviewPath ?? selectedPath ?? rootListing?.path ?? startPath ?? "/"
    }

    private var breadcrumbIsFile: Bool {
        if activePreviewPath != nil { return true }
        if let sel = selectedPath, let entry = findEntry(at: sel) { return entry.kind != .folder }
        return false
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                if model.dualFilesSplit && model.openInspectorTabs.contains(.files) && model.openInspectorTabs.contains(.files2) {
                    Text(slot == .primary ? "1" : "2")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 16, height: 16)
                        .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        .padding(.leading, 8)
                }

                FileBreadcrumbBar(
                    fullPath: breadcrumbPath,
                    rootPath: rootListing?.path ?? startPath,
                    isFile: breadcrumbIsFile,
                    canGoUp: !(rootListing?.isTop ?? true),
                    onGoUp: {
                        if let l = rootListing, !l.isTop {
                            selectedPath = l.parent
                            Task { await loadRoot(l.parent) }
                        }
                    },
                    onNavigateFolder: { targetFolder in
                        selectedPath = targetFolder
                        Task { await loadRoot(targetFolder) }
                    }
                )

                // Exact T3 Code `FilePreviewPanel` FolderTree toggle button (only shown while a file preview is open)
                if hasPreview {
                    Button {
                        withAnimation(.easeInOut(duration: 0.14)) { showExplorer.toggle() }
                    } label: {
                        Image(systemName: "sidebar.right")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(showExplorer ? Color.primary : Color.secondary)
                            .frame(width: 24, height: 22)
                            .background(
                                showExplorer ? Color.primary.opacity(0.09) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .t3Tooltip(showExplorer ? "Hide file explorer" : "Show file explorer", side: .bottom)
                    .padding(.trailing, 8)
                }
            }
            .background(WorkbenchTheme.canvas)

            Divider()

            GeometryReader { geo in
                let totalWidth = geo.size.width
                let minExplorerWidth: CGFloat = 150
                let minContentWidth: CGFloat = 210
                let maxExplorerWidth = max(minExplorerWidth, min(480, totalWidth - minContentWidth))
                let effectiveExplorerWidth = min(maxExplorerWidth, max(minExplorerWidth, CGFloat(savedExplorerWidth)))

                HStack(spacing: 0) {
                    if hasPreview {
                        filePreviewColumn
                            .frame(minWidth: minContentWidth, maxWidth: .infinity, maxHeight: .infinity)
                    }

                    if !hasPreview || showExplorer {
                        if hasPreview {
                            explorerResizeHandle(minWidth: minExplorerWidth, maxWidth: maxExplorerWidth, currentWidth: effectiveExplorerWidth)
                        }

                        treeBrowser
                            .frame(width: hasPreview ? effectiveExplorerWidth : nil)
                            .frame(maxWidth: hasPreview ? effectiveExplorerWidth : .infinity, maxHeight: .infinity)
                    }
                }
            }
        }
        .task { await loadInitial() }
        .onDisappear { openTask?.cancel() }
        .onChange(of: targetPathBindingValue) { _, target in
            guard let target else { return }
            clearTargetPathBinding()
            openTask?.cancel()
            openTask = Task { await navigate(to: target) }
        }
    }

    /// Resizable hairline divider on the left edge of `FileExplorerPane` (zero push/pop cursor leaks!).
    private func explorerResizeHandle(minWidth: CGFloat, maxWidth: CGFloat, currentWidth: CGFloat) -> some View {
        ZStack {
            Rectangle()
                .fill(Color(nsColor: .separatorColor))
                .frame(width: 1)
            Color.clear
                .frame(width: 7)
                .contentShape(Rectangle())
                .t3Cursor(.resizeLeftRight)
                .gesture(
                    DragGesture(minimumDistance: 1, coordinateSpace: .global)
                        .onChanged { value in
                            if dragStartExplorerWidth == nil {
                                T3TooltipController.shared.beginSplitterDrag(.resizeLeftRight)
                                dragStartExplorerWidth = currentWidth
                            }
                            let start = dragStartExplorerWidth ?? currentWidth
                            let next = min(maxWidth, max(minWidth, start - value.translation.width))
                            savedExplorerWidth = Double(next)
                        }
                        .onEnded { _ in
                            dragStartExplorerWidth = nil
                            T3TooltipController.shared.endSplitterDrag()
                        }
                )
        }
        .frame(width: 1)
        .zIndex(10)
    }

    @ViewBuilder
    private var filePreviewColumn: some View {
        if loadingFile && openPreview == nil {
            VStack(spacing: 10) {
                TaoGeometricLoader(size: .small)
                if let prog = transferProgress, prog.total > 0 {
                    let pct = Int((Double(prog.received) / Double(prog.total) * 100).rounded())
                    Text("Streaming file… \(pct)% (\(ByteCountFormatter.string(fromByteCount: Int64(prog.received), countStyle: .file)))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    ProgressView(value: Double(prog.received), total: Double(prog.total))
                        .frame(width: 180)
                } else {
                    Text("Loading file…").font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let preview = openPreview {
            switch preview {
            case .text(let path, _, let readOnlyNote):
                editor(path: path, readOnlyNote: readOnlyNote)
            case .image(let path, let image, let localURL):
                imageViewer(path: path, image: image, localURL: localURL)
            case .media(let path, let url, let isAudioOnly):
                mediaPlayerViewer(path: path, url: url, isAudioOnly: isAudioOnly)
            case .pdf(let path, let url):
                pdfViewer(path: path, url: url)
            case .quickLook(let path, let url, let fileSize, let hexPreview):
                quickLookOrBinaryViewer(path: path, url: url, fileSize: fileSize, hexPreview: hexPreview)
            }
        }
    }

    // MARK: expandable file tree with vertical indent guide lines

    private struct TreeNode: Identifiable {
        let entry: RemoteFiles.Entry
        let depth: Int
        var id: String { entry.path }
    }

    private var visibleNodes: [TreeNode] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var out: [TreeNode] = []
        func walk(_ list: [RemoteFiles.Entry], depth: Int) {
            let sorted = list.sorted { lhs, rhs in
                if lhs.kind != rhs.kind { return lhs.kind == .folder }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
            for entry in sorted {
                let matches = q.isEmpty || entry.name.localizedCaseInsensitiveContains(q)
                let isExpanded = expandedFolders.contains(entry.path)
                if matches {
                    out.append(TreeNode(entry: entry, depth: depth))
                }
                if entry.kind == .folder && isExpanded, let kids = childrenByPath[entry.path] {
                    walk(kids, depth: depth + 1)
                }
            }
        }
        walk(rootListing?.entries ?? [], depth: 0)
        return out
    }

    private var treeBrowser: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass").font(.caption).foregroundStyle(.secondary)
                    TextField("Filter files", text: $query)
                        .textFieldStyle(.plain)
                        .font(.callout)
                        .t3IBeamCursor()
                    if !query.isEmpty {
                        Button { query = "" } label: {
                            Image(systemName: "xmark.circle.fill").font(.caption).foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .t3Tooltip("Clear filter")
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 6, style: .continuous))

                Toggle("Hidden", isOn: $showHidden)
                    .toggleStyle(.checkbox)
                    .font(.caption)
                    .t3Tooltip("Show or hide dotfiles")
                    .onChange(of: showHidden) { _, _ in Task { await refreshAll() } }

                if loading { TaoGeometricLoader(size: .mini) }

                Button { Task { await refreshAll() } } label: {
                    Image(systemName: "arrow.clockwise").font(.caption)
                }
                .buttonStyle(.borderless)
                .t3Tooltip("Refresh folder")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)

            Divider()

            if let error {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(error).font(.caption).foregroundStyle(.red).lineLimit(3)
                    Spacer()
                    Button { self.error = nil } label: {
                        Image(systemName: "xmark").font(.caption2)
                    }
                    .buttonStyle(.plain)
                    .t3PointerCursor()
                }
                .padding(10)
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(visibleNodes) { node in
                        fileTreeRow(node)
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }

    private func fileTreeRow(_ node: TreeNode) -> some View {
        let entry = node.entry
        let isFolder = entry.kind == .folder
        let isExpanded = expandedFolders.contains(entry.path)
        let isSelected = selectedPath == entry.path
        let isBusy = loadingFolders.contains(entry.path)
        let indentStep: CGFloat = 16

        return HStack(spacing: 0) {
            if node.depth > 0 {
                HStack(spacing: 0) {
                    ForEach(0..<node.depth, id: \.self) { level in
                        ZStack(alignment: .leading) {
                            Color.clear.frame(width: indentStep)
                            Rectangle()
                                .fill(Color.primary.opacity(level == node.depth - 1 ? 0.16 : 0.09))
                                .frame(width: 1)
                                .padding(.leading, 7)
                        }
                    }
                }
                .frame(maxHeight: .infinity)
            }

            HStack(spacing: 6) {
                if isFolder {
                    if isBusy {
                        TaoGeometricLoader(size: .mini).frame(width: 12, height: 12)
                    } else {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 12)
                    }
                } else {
                    Spacer().frame(width: 12)
                }

                fileIcon(for: entry, expanded: isExpanded)
                    .frame(width: 15)

                Text(entry.name)
                    .font(.callout)
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Spacer(minLength: 6)

                if !isFolder, let size = entry.size {
                    Text(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.leading, 6)
            .padding(.trailing, 10)
            .padding(.vertical, 4.5)
        }
        .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
        .background(isSelected ? Color.accentColor.opacity(0.14) : Color.clear)
        .contentShape(Rectangle())
        .t3PointerCursor()
        // IMPORTANT: Put double-click (`count: 2`) BEFORE single-click AND handle BOTH folders & files!
        .onTapGesture(count: 2) {
            selectedPath = entry.path
            if isFolder {
                Task { await loadRoot(entry.path) }
            } else {
                openFileEntry(entry)
            }
        }
        .onTapGesture {
            selectedPath = entry.path
            if isFolder {
                toggleFolder(entry)
            } else {
                openFileEntry(entry)
            }
        }
        .contextMenu {
            if isFolder {
                Button(isExpanded ? "Collapse" : "Expand") { toggleFolder(entry) }
                Button("Open as Root Folder") {
                    selectedPath = entry.path
                    Task { await loadRoot(entry.path) }
                }
                if !model.openInspectorTabs.contains(.files2) || !model.dualFilesSplit {
                    Button("Open in Second Files Panel") {
                        model.openInspectorPanel(.files2, focusPath: entry.path)
                        model.dualFilesSplit = true
                    }
                }
            } else {
                Button("Open") { openFileEntry(entry) }
                if slot == .primary {
                    Button("Open in Second Files Panel") {
                        model.openInspectorPanel(.files2, focusPath: entry.path)
                        model.dualFilesSplit = true
                    }
                }
            }
            if session.profile.kind == .thisMac {
                Button("Open in Default App") {
                    NSWorkspace.shared.open(URL(fileURLWithPath: entry.path))
                }
                Button("Reveal in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: entry.path)])
                }
            }
            Divider()
            Button("Mention in Composer") { mention(entry.path) }
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(entry.path, forType: .string)
            }
        }
    }

    // MARK: Preview Header & Universal Viewers (Text / Video & Audio / Image / PDF / QuickLook + Hex)

    private func previewHeaderBar<Trailing: View>(path: String, localURL: URL?, @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: 6) {
            PierreFileIconView(path: path, size: 14)
            Text((path as NSString).lastPathComponent)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer(minLength: 4)

            trailing()

            if let url = localURL {
                Button {
                    NSWorkspace.shared.open(url)
                } label: {
                    Image(systemName: "arrow.up.forward.app")
                        .font(.system(size: 11))
                }
                .buttonStyle(.borderless)
                .t3Tooltip("Open in Default App")
            }

            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(path, forType: .string)
            } label: {
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 11))
            }
            .buttonStyle(.borderless)
            .t3Tooltip("Copy Path")

            Button("Mention") { mention(path) }
                .controlSize(.small)
                .t3Tooltip("Reference this file in composer")

            Button {
                openTask?.cancel()
                openPreview = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .t3Tooltip("Close file preview")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    private func editor(path: String, readOnlyNote: String?) -> some View {
        let localURL = session.profile.kind == .thisMac ? URL(fileURLWithPath: path) : nil
        let isReadOnly = (readOnlyNote != nil)
        return VStack(spacing: 0) {
            previewHeaderBar(path: path, localURL: localURL) {
                if !isReadOnly && editText != savedContent {
                    Circle().fill(Color.orange).frame(width: 6, height: 6)
                        .t3Tooltip("Unsaved changes")
                }
                if !isReadOnly {
                    Button {
                        saveEditedText(path: path)
                    } label: {
                        if saving { TaoGeometricLoader(size: .small) } else { Text("Save") }
                    }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut("s", modifiers: .command)
                    .t3Tooltip("Save file changes", shortcut: "⌘S")
                    .disabled(editText == savedContent || saving)
                }
            }

            if let note = readOnlyNote {
                HStack(spacing: 6) {
                    Image(systemName: "info.circle").foregroundStyle(.secondary)
                    Text(note).font(.caption2).foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Color.primary.opacity(0.04))
            }
            Divider()

            if isReadOnly {
                ScrollView {
                    Text(verbatim: editText)
                        .font(.system(size: 12, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                }
                .background(Color(nsColor: .textBackgroundColor))
                .t3IBeamCursor()
            } else {
                TextEditor(text: $editText)
                    .font(.system(size: 12, design: .monospaced))
                    .scrollContentBackground(.hidden)
                    .background(Color(nsColor: .textBackgroundColor))
                    .t3IBeamCursor()
            }
        }
    }

    private func imageViewer(path: String, image: NSImage, localURL: URL?) -> some View {
        VStack(spacing: 0) {
            previewHeaderBar(path: path, localURL: localURL) {
                HStack(spacing: 4) {
                    Button { imageZoom = max(0.25, imageZoom - 0.25) } label: {
                        Image(systemName: "minus.magnifyingglass").font(.system(size: 11))
                    }
                    .buttonStyle(.borderless)
                    .t3Tooltip("Zoom out")

                    Button { imageZoom = 1.0 } label: {
                        Text("\(Int((imageZoom * 100).rounded()))%")
                            .font(.caption2.monospacedDigit())
                    }
                    .buttonStyle(.borderless)
                    .t3Tooltip("Reset zoom")

                    Button { imageZoom = min(5.0, imageZoom + 0.25) } label: {
                        Image(systemName: "plus.magnifyingglass").font(.system(size: 11))
                    }
                    .buttonStyle(.borderless)
                    .t3Tooltip("Zoom in")
                }
            }
            Divider()
            ScrollView([.horizontal, .vertical]) {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: 680 * imageZoom, maxHeight: 540 * imageZoom)
                    .padding(16)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .textBackgroundColor))
        }
    }

    private func mediaPlayerViewer(path: String, url: URL, isAudioOnly: Bool) -> some View {
        VStack(spacing: 0) {
            previewHeaderBar(path: path, localURL: url) { EmptyView() }
            Divider()
            ZStack {
                Color.black.opacity(isAudioOnly ? 0.04 : 0.92)
                if isAudioOnly {
                    VStack(spacing: 16) {
                        Image(systemName: "waveform.circle.fill")
                            .font(.system(size: 52))
                            .foregroundStyle(Color.accentColor)
                        Text((path as NSString).lastPathComponent)
                            .font(.callout.weight(.medium))
                            .foregroundStyle(.primary)
                        NativeAVPlayerView(url: url)
                            .frame(maxWidth: 460, minHeight: 54, maxHeight: 72)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .padding(24)
                } else {
                    NativeAVPlayerView(url: url)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func pdfViewer(path: String, url: URL) -> some View {
        VStack(spacing: 0) {
            previewHeaderBar(path: path, localURL: url) { EmptyView() }
            Divider()
            NativePDFPreview(url: url)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func quickLookOrBinaryViewer(path: String, url: URL, fileSize: Int64?, hexPreview: String) -> some View {
        VStack(spacing: 0) {
            previewHeaderBar(path: path, localURL: url) {
                if let fileSize {
                    Text(ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Button(showHexForQuickLook ? "Preview" : "Hex") {
                    showHexForQuickLook.toggle()
                }
                .controlSize(.small)
                .t3Tooltip(showHexForQuickLook ? "Show system QuickLook preview" : "Inspect raw hexadecimal bytes")
            }
            Divider()
            if showHexForQuickLook {
                ScrollView {
                    Text(verbatim: hexPreview)
                        .font(.system(size: 11.5, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .textBackgroundColor))
                .t3IBeamCursor()
            } else {
                NativeQuickLookPreview(url: url)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    // MARK: Actions & Universal File Loader

    private func saveEditedText(path: String) {
        saving = true
        let text = editText
        let isLocal = session.profile.kind == .thisMac
        Task {
            do {
                if isLocal && text.utf8.count > RemoteFiles.writeLimit {
                    try text.write(toFile: path, atomically: true, encoding: .utf8)
                } else {
                    try await files.writeText(path, content: text)
                }
                savedContent = text
                self.error = nil
            } catch {
                self.error = Self.describeFileError(error)
            }
            saving = false
        }
    }

    private func loadInitial() async {
        if let target = targetPathBindingValue {
            clearTargetPathBinding()
            await navigate(to: target)
        } else {
            await loadRoot(startPath)
        }
    }

    private func navigate(to path: String) async {
        do {
            let folderListing = try await files.list(path, showHidden: showHidden)
            rootListing = folderListing
            childrenByPath = [:]
            expandedFolders = []
            selectedPath = folderListing.path
            self.error = nil
        } catch {
            await openFileAtPath(path, ensureTreeLoaded: true)
        }
    }

    private func openFileEntry(_ entry: RemoteFiles.Entry) {
        openTask?.cancel()
        openTask = Task {
            await openFileAtPath(entry.path, knownSize: entry.size, ensureTreeLoaded: false)
        }
    }

    private func openFileAtPath(_ path: String, knownSize: Int? = nil, ensureTreeLoaded: Bool) async {
        loadingFile = true
        transferProgress = nil
        imageZoom = 1.0
        showHexForQuickLook = false
        self.error = nil
        defer {
            loadingFile = false
            transferProgress = nil
        }
        selectedPath = path

        if ensureTreeLoaded {
            await ensureTreeContains(filePath: path)
        }
        guard !Task.isCancelled else { return }

        let ext = (path as NSString).pathExtension.lowercased()
        let isVideo = Self.videoExtensions.contains(ext)
        let isAudio = Self.audioExtensions.contains(ext)
        let isImage = Self.imageExtensions.contains(ext)
        let isPDF = (ext == "pdf")
        let isKnownBinaryDoc = Self.quickLookBinaryExtensions.contains(ext)

        // 1. Local Mac fast-path: zero network overhead, zero 500 MB cap, direct OS media/PDF/QuickLook/large-file access!
        if session.profile.kind == .thisMac {
            let localURL = URL(fileURLWithPath: path)
            guard FileManager.default.fileExists(atPath: path) else {
                self.error = String(appLocalized: "File not found: \((path as NSString).lastPathComponent)")
                return
            }
            if isVideo || isAudio {
                openPreview = .media(path: path, url: localURL, isAudioOnly: isAudio)
                return
            }
            if isPDF {
                openPreview = .pdf(path: path, url: localURL)
                return
            }
            if isImage, let img = NSImage(contentsOf: localURL) {
                openPreview = .image(path: path, image: img, localURL: localURL)
                return
            }
            if isKnownBinaryDoc {
                let info = Self.inspectLocalBinary(url: localURL)
                openPreview = .quickLook(path: path, url: localURL, fileSize: info.size, hexPreview: info.hex)
                return
            }
            // Inspect local file bytes: decode as text if text, else QuickLook + Hex!
            switch Self.readLocalTextOrBinary(url: localURL) {
            case .editableText(let text):
                editText = text
                savedContent = text
                openPreview = .text(path: path, content: text, readOnlyNote: nil)
            case .largeTextPreview(let preview, let note):
                editText = preview
                savedContent = preview
                openPreview = .text(path: path, content: preview, readOnlyNote: note)
            case .binary(let size, let hex):
                openPreview = .quickLook(path: path, url: localURL, fileSize: size, hexPreview: hex)
            }
            return
        }

        // 2. Remote computer path: fast `readText` for small text files; `downloadToFile` (`streamMedia:start` up to 500 MB) for media/PDF/images/binaries/large files!
        let shouldStreamDirectly = isVideo || isAudio || isPDF || isImage || isKnownBinaryDoc
            || (knownSize ?? 0) > RemoteFiles.previewLimit
        if !shouldStreamDirectly {
            do {
                let text = try await files.readText(path)
                guard !Task.isCancelled else { return }
                editText = text.content
                savedContent = text.content
                openPreview = .text(path: path, content: text.content, readOnlyNote: nil)
                return
            } catch RemoteFiles.FileError.binary, RemoteFiles.FileError.tooLarge {
                // Fall through to streaming disk preview below!
            } catch {
                self.error = Self.describeFileError(error)
                return
            }
        }

        do {
            let tempURL = Self.makeRemoteCacheURL(for: path)
            let downloadedURL = try await files.downloadToFile(path, destination: tempURL) { received, total in
                transferProgress = (received, total)
            }
            guard !Task.isCancelled else { return }
            if isVideo || isAudio {
                openPreview = .media(path: path, url: downloadedURL, isAudioOnly: isAudio)
                return
            }
            if isPDF {
                openPreview = .pdf(path: path, url: downloadedURL)
                return
            }
            if isImage, let img = NSImage(contentsOf: downloadedURL) {
                openPreview = .image(path: path, image: img, localURL: downloadedURL)
                return
            }
            if !isKnownBinaryDoc {
                switch Self.readLocalTextOrBinary(url: downloadedURL) {
                case .editableText(let text):
                    editText = text
                    savedContent = text
                    openPreview = .text(path: path, content: text, readOnlyNote: nil)
                    return
                case .largeTextPreview(let preview, let note):
                    editText = preview
                    savedContent = preview
                    openPreview = .text(path: path, content: preview, readOnlyNote: note)
                    return
                case .binary(let size, let hex):
                    openPreview = .quickLook(path: path, url: downloadedURL, fileSize: size, hexPreview: hex)
                    return
                }
            }
            let info = Self.inspectLocalBinary(url: downloadedURL)
            openPreview = .quickLook(path: path, url: downloadedURL, fileSize: info.size, hexPreview: info.hex)
        } catch is CancellationError {
            return
        } catch {
            self.error = Self.describeFileError(error)
        }
    }

    private enum LocalReadClassification {
        case editableText(String)
        case largeTextPreview(String, String)
        case binary(size: Int64?, hex: String)
    }

    private static func readLocalTextOrBinary(url: URL) -> LocalReadClassification {
        let maxEditableBytes: Int64 = 2 * 1024 * 1024 // 2 MB editable threshold
        let attrSize = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
        guard let fh = try? FileHandle(forReadingFrom: url) else {
            return .binary(size: attrSize, hex: "")
        }
        defer { try? fh.close() }

        let probe = (try? fh.read(upToCount: min(Int(max(attrSize, 8192)), 8192))) ?? Data()
        if probe.contains(0) {
            return .binary(size: attrSize, hex: formatHexDump(probe))
        }

        if attrSize <= maxEditableBytes {
            try? fh.seek(toOffset: 0)
            let data = (try? fh.readToEnd()) ?? Data()
            if let str = decodeText(data), !looksMostlyBinary(str) {
                return .editableText(str)
            }
            return .binary(size: attrSize, hex: formatHexDump(data.prefix(4096)))
        } else {
            // Multi-MB text/log file: read first 384 KB + last 128 KB instantaneously!
            try? fh.seek(toOffset: 0)
            let headData = (try? fh.read(upToCount: 384 * 1024)) ?? Data()
            let tailOffset = UInt64(max(Int64(0), attrSize - 128 * 1024))
            try? fh.seek(toOffset: tailOffset)
            let tailData = (try? fh.readToEnd()) ?? Data()
            if let headStr = decodeText(headData), !looksMostlyBinary(headStr) {
                let tailStr = decodeText(tailData) ?? ""
                let sizeLabel = ByteCountFormatter.string(fromByteCount: attrSize, countStyle: .file)
                let combined = "\(headStr)\n\n" + String(appLocalized: "… [\(sizeLabel) file — middle omitted for instant preview] …") + "\n\n\(tailStr)"
                let note = String(appLocalized: "Read-only preview (\(sizeLabel)). Click the Open in Default App icon above to edit the full file.")
                return .largeTextPreview(combined, note)
            }
            return .binary(size: attrSize, hex: formatHexDump(headData.prefix(4096)))
        }
    }

    private static func inspectLocalBinary(url: URL) -> (size: Int64?, hex: String) {
        let attrSize = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
        guard let fh = try? FileHandle(forReadingFrom: url) else { return (attrSize, "") }
        defer { try? fh.close() }
        let sample = (try? fh.read(upToCount: 4096)) ?? Data()
        return (attrSize, formatHexDump(sample))
    }

    private static func decodeText(_ data: Data) -> String? {
        if let utf8 = String(data: data, encoding: .utf8) { return utf8 }
        if let utf16 = String(data: data, encoding: .utf16) { return utf16 }
        return String(data: data, encoding: .isoLatin1)
    }

    private static func looksMostlyBinary(_ text: String) -> Bool {
        var total = 0, bad = 0
        for s in text.unicodeScalars.prefix(4096) {
            if s == "\u{0}" { return true }
            total += 1
            if s == "\u{FFFD}" || (s.value < 32 && s != "\n" && s != "\r" && s != "\t") {
                bad += 1
            }
        }
        return total > 0 && bad * 12 > total
    }

    private static func formatHexDump(_ data: Data.SubSequence) -> String {
        guard !data.isEmpty else { return String(appLocalized: "(Empty file)") }
        var lines: [String] = []
        let bytes = Array(data)
        var i = 0
        while i < bytes.count {
            let chunk = bytes[i..<min(i + 16, bytes.count)]
            let hex = chunk.map { String(format: "%02x", $0) }.joined(separator: " ")
            let paddedHex = hex.padding(toLength: 47, withPad: " ", startingAt: 0)
            let ascii = chunk.map { b -> Character in
                (b >= 32 && b < 127) ? Character(UnicodeScalar(b)) : "."
            }
            lines.append(String(format: "%08x  %@  |%@|", i, paddedHex, String(ascii)))
            i += 16
        }
        return lines.joined(separator: "\n")
    }

    private static func makeRemoteCacheURL(for remotePath: String) -> URL {
        let baseDir = FileManager.default.temporaryDirectory.appendingPathComponent("9vibe-preview-cache", isDirectory: true)
        let name = (remotePath as NSString).lastPathComponent
        let safeName = name.isEmpty ? "preview.bin" : name
        let hash = abs(remotePath.hashValue)
        return baseDir.appendingPathComponent("\(hash)-\(safeName)")
    }

    private static func describeFileError(_ error: Error) -> String {
        if let fe = error as? RemoteFiles.FileError {
            switch fe {
            case .notConnected: return String(appLocalized: "Computer is not connected.")
            case .accessDenied: return String(appLocalized: "Access denied by macOS or path protection.")
            case .notFound: return String(appLocalized: "File or folder not found.")
            case .binary: return String(appLocalized: "Binary file cannot be edited as plain text.")
            case .notAFile: return String(appLocalized: "Item is a special file or socket and cannot be read.")
            case .tooLarge(let bytes):
                if let bytes {
                    let s = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
                    return String(appLocalized: "File (\(s)) exceeds the remote streaming limit (500 MB).")
                }
                return String(appLocalized: "File exceeds the remote streaming limit (500 MB).")
            case .stalled: return String(appLocalized: "File transfer timed out.")
            case .incomplete: return String(appLocalized: "File transfer ended before all bytes arrived.")
            case .badTransfer(let t): return t
            case .badImage: return String(appLocalized: "Could not decode image.")
            case .alreadyExists: return String(appLocalized: "An item with that name already exists.")
            case .invalidName: return String(appLocalized: "Invalid file name.")
            case .host(let msg): return msg
            }
        }
        return error.localizedDescription
    }

    private func ensureTreeContains(filePath: String) async {
        let normFile = (filePath as NSString).standardizingPath
        let workspaceBase = (rootListing?.path ?? startPath).map { ($0 as NSString).standardizingPath }
        if let base = workspaceBase, !base.isEmpty, normFile.hasPrefix(base + "/") {
            if rootListing == nil {
                rootListing = try? await files.list(base, showHidden: showHidden)
            }
            let rel = String(normFile.dropFirst(base.count + 1))
            let comps = rel.split(separator: "/").map(String.init)
            if comps.count > 1 {
                var acc = base
                for dir in comps.dropLast() {
                    acc = (acc as NSString).appendingPathComponent(dir)
                    expandedFolders.insert(acc)
                    if childrenByPath[acc] == nil, let sub = try? await files.list(acc, showHidden: showHidden) {
                        childrenByPath[acc] = sub.entries
                    }
                }
            }
            return
        }
        let parent = (normFile as NSString).deletingLastPathComponent
        if rootListing?.path != parent {
            if let listing = try? await files.list(parent, showHidden: showHidden) {
                rootListing = listing
                childrenByPath = [:]
                expandedFolders = []
            }
        }
    }

    private func loadRoot(_ path: String?) async {
        loading = true
        defer { loading = false }
        do {
            let result = try await files.list(path, showHidden: showHidden)
            rootListing = result
            childrenByPath = [:]
            expandedFolders = []
            if activePreviewPath == nil {
                selectedPath = result.path
            }
            self.error = nil
        } catch {
            self.error = Self.describeFileError(error)
        }
    }

    private func refreshAll() async {
        let currentRoot = rootListing?.path ?? startPath
        let previouslyExpanded = expandedFolders
        await loadRoot(currentRoot)
        for folderPath in previouslyExpanded {
            if let sub = try? await files.list(folderPath, showHidden: showHidden) {
                childrenByPath[folderPath] = sub.entries
                expandedFolders.insert(folderPath)
            }
        }
        if let openPath = activePreviewPath {
            await openFileAtPath(openPath, ensureTreeLoaded: false)
        }
    }

    private func toggleFolder(_ entry: RemoteFiles.Entry) {
        if expandedFolders.contains(entry.path) {
            expandedFolders.remove(entry.path)
            return
        }
        expandedFolders.insert(entry.path)
        if childrenByPath[entry.path] != nil { return }
        loadingFolders.insert(entry.path)
        Task {
            defer { loadingFolders.remove(entry.path) }
            if let sub = try? await files.list(entry.path, showHidden: showHidden) {
                childrenByPath[entry.path] = sub.entries
            }
        }
    }

    private func findEntry(at path: String) -> RemoteFiles.Entry? {
        if let hit = rootListing?.entries.first(where: { $0.path == path }) { return hit }
        for list in childrenByPath.values {
            if let hit = list.first(where: { $0.path == path }) { return hit }
        }
        return nil
    }

    private func mention(_ path: String) {
        guard let selection = model.selection else { return }
        let existing = model.composerInsert[selection] ?? ""
        model.composerInsert[selection] = existing.isEmpty ? "`\(path)`" : existing + " `\(path)`"
        model.centerMode = .conversation
    }

    @ViewBuilder
    private func fileIcon(for entry: RemoteFiles.Entry, expanded: Bool) -> some View {
        PierreFileIconView(
            path: entry.name,
            isDirectory: entry.kind == .folder,
            isExpanded: expanded,
            size: 15
        )
    }
}

// MARK: - Native AppKit Media / PDF / QuickLook Embedders

private struct NativeAVPlayerView: NSViewRepresentable {
    let url: URL

    final class Coordinator {
        var currentURL: URL?
        var player: AVPlayer?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.showsFullScreenToggleButton = true
        let player = AVPlayer(url: url)
        context.coordinator.currentURL = url
        context.coordinator.player = player
        view.player = player
        return view
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {
        if context.coordinator.currentURL != url {
            context.coordinator.player?.pause()
            let next = AVPlayer(url: url)
            context.coordinator.currentURL = url
            context.coordinator.player = next
            nsView.player = next
        }
    }

    static func dismantleNSView(_ nsView: AVPlayerView, coordinator: Coordinator) {
        coordinator.player?.pause()
        nsView.player = nil
        coordinator.player = nil
    }
}

private struct NativePDFPreview: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displaysPageBreaks = true
        view.document = PDFDocument(url: url)
        return view
    }

    func updateNSView(_ nsView: PDFView, context: Context) {
        if nsView.document?.documentURL != url {
            nsView.document = PDFDocument(url: url)
        }
    }
}

private struct NativeQuickLookPreview: NSViewRepresentable {
    let url: URL

    final class ItemBox: NSObject, QLPreviewItem {
        let previewItemURL: URL?
        init(url: URL) { self.previewItemURL = url }
    }

    final class Coordinator {
        var currentURL: URL?
        var item: ItemBox?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero, style: .normal) ?? QLPreviewView()
        view.autostarts = true
        let box = ItemBox(url: url)
        context.coordinator.currentURL = url
        context.coordinator.item = box
        view.previewItem = box
        return view
    }

    func updateNSView(_ nsView: QLPreviewView, context: Context) {
        if context.coordinator.currentURL != url {
            let box = ItemBox(url: url)
            context.coordinator.currentURL = url
            context.coordinator.item = box
            nsView.previewItem = box
        }
    }

    static func dismantleNSView(_ nsView: QLPreviewView, coordinator: Coordinator) {
        nsView.close()
        coordinator.item = nil
    }
}

// MARK: - Interactive Breadcrumb Navigation Bar

struct FileBreadcrumbBar: View {
    let fullPath: String
    let rootPath: String?
    let isFile: Bool
    let canGoUp: Bool
    let onGoUp: () -> Void
    let onNavigateFolder: (String) -> Void

    private struct Crumb: Identifiable {
        let id: String
        let name: String
        let path: String
        let isRootChip: Bool
    }

    private var crumbs: (ancestorsAboveRoot: [Crumb], visible: [Crumb]) {
        let normalized = (fullPath as NSString).standardizingPath
        let parts = normalized.split(separator: "/").map(String.init)
        var all: [Crumb] = [Crumb(id: "/", name: "/", path: "/", isRootChip: false)]
        var acc = ""
        for part in parts {
            acc += "/" + part
            all.append(Crumb(id: acc, name: part, path: acc, isRootChip: false))
        }

        if let rootPath, !rootPath.isEmpty {
            let normRoot = (rootPath as NSString).standardizingPath
            if normalized == normRoot || normalized.hasPrefix(normRoot + "/"),
               let rootIndex = all.firstIndex(where: { $0.path == normRoot }) {
                let above = Array(all.prefix(rootIndex))
                var visible = Array(all.suffix(from: rootIndex))
                if let first = visible.first {
                    visible[0] = Crumb(id: first.id, name: first.name, path: first.path, isRootChip: true)
                }
                return (above, visible)
            }
        }
        return ([], all)
    }

    var body: some View {
        let data = crumbs
        HStack(spacing: 4) {
            Button(action: onGoUp) {
                Image(systemName: "chevron.up")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.borderless)
            .t3Tooltip("Go to parent folder", side: .bottom)
            .disabled(!canGoUp)

            if !data.ancestorsAboveRoot.isEmpty {
                Menu {
                    ForEach(data.ancestorsAboveRoot.reversed()) { parent in
                        Button {
                            onNavigateFolder(parent.path)
                        } label: {
                            Label(parent.name, systemImage: "folder")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 3)
                        .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .t3Tooltip("Navigate to ancestor folders", side: .bottom)

                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }

            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 3) {
                        ForEach(Array(data.visible.enumerated()), id: \.element.id) { index, crumb in
                            let isLast = index == data.visible.count - 1
                            if index > 0 {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            if isLast && isFile {
                                HStack(spacing: 4) {
                                    PierreFileIconView(path: crumb.name, size: 13)
                                    Text(crumb.name)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                                .id(crumb.id)
                            } else {
                                Button {
                                    onNavigateFolder(crumb.path)
                                } label: {
                                    HStack(spacing: 4) {
                                        if crumb.isRootChip {
                                            Image(systemName: "folder.fill")
                                                .font(.system(size: 10.5))
                                                .foregroundStyle(Color.accentColor)
                                        }
                                        Text(crumb.name)
                                            .font(.caption.weight(isLast ? .semibold : .regular))
                                            .foregroundStyle(isLast ? .primary : .secondary)
                                            .lineLimit(1)
                                    }
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 3)
                                    .background(
                                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                                            .fill(isLast ? Color.primary.opacity(0.07) : Color.clear)
                                    )
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .t3Tooltip(verbatim: crumb.path, side: .bottom)
                                .id(crumb.id)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
                .onChange(of: fullPath) { _, _ in
                    if let last = data.visible.last {
                        proxy.scrollTo(last.id, anchor: .trailing)
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(WorkbenchTheme.canvas)
    }
}
