import SwiftUI
import VibeTransport

/// Browse the computer's files, read-only: styled identically to Hub's `DirectoryPickerSheet` with clickable
/// breadcrumbs, Up/Home buttons, search & path-jump bar, `RECENT` workspace folder chips, and a clean plain list
/// (opening text files and pictures in a viewer sheet). Names and contents come from the computer and are shown
/// with `Text(verbatim:)`: no markup, no links, nothing tappable inside them.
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
    @State private var query = ""
    @State private var creatingFolder: Bool? = nil
    @State private var newItemName = ""
    @State private var renamingEntry: RemoteFiles.Entry? = nil
    @State private var renameText = ""
    @State private var deletingEntry: RemoteFiles.Entry? = nil

    private var theme: AppTheme { TerminalSettings.shared.appTheme }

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
        .background(theme.swiftUIBackground)
        .task {
            await model.open(startPath)
            if startPath != nil, case .failed = model.folder { await model.open(nil) }
        }
        .onChange(of: loadedPath) { _, path in if let path { onPathChange?(path) } }
        // The connection was replaced while it was open: bring the list up to date instead of leaving stale content.
        .onChange(of: session.phase) { _, phase in if phase == .connected { Task { await model.reload() } } }
    }

    private var loadedPath: String? { if case .loaded(let listing) = model.folder { listing.path } else { nil } }

    private var recentPaths: [TerminalSession.HostWorkspace] {
        session.workspaces.filter { $0.path?.isEmpty == false }
    }

    /// Breadcrumb segments for Unix (`/`), Windows (`C:\`), or fallback paths.
    private func breadcrumbs(for path: String) -> [(label: String, path: String)] {
        guard !path.isEmpty else { return [] }
        if path.hasPrefix("/") {
            let parts = path.split(separator: "/").map(String.init)
            var acc = ""
            var out: [(String, String)] = [("/", "/")]
            for part in parts {
                acc += "/" + part
                out.append((part, acc))
            }
            return out
        }
        let parts = path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).map(String.init)
        guard !parts.isEmpty else { return [(path, path)] }
        var out: [(String, String)] = []
        let sep = path.contains("\\") ? "\\" : "/"
        var acc = ""
        for (idx, part) in parts.enumerated() {
            acc = idx == 0 ? part : acc + sep + part
            out.append((part, acc))
        }
        return out
    }

    private func filteredEntries(from listing: RemoteFiles.Listing) -> [RemoteFiles.Entry] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !q.hasPrefix("/"), !q.hasPrefix("~") else { return listing.entries }
        return listing.entries.filter { $0.name.localizedCaseInsensitiveContains(q) }
    }

    /// In a canvas block: matches `DirectoryPickerSheet`'s clean breadcrumb + search + recent + plain list layout.
    private var inBlock: some View {
        browserBody(showTrailingMenu: true)
            .sheet(item: $viewing) { entry in
                NavigationStack {
                    FileTextView(entry: entry, model: model)
                        .toolbar { ToolbarItem(placement: .topBarLeading) { Button("Done") { viewing = nil }.accessibilityIdentifier("file-done") } }
                }
            }
            .modifier(fileActionDialogs)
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
            browserBody(showTrailingMenu: false)
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) { Button("Done") { dismiss() }.accessibilityIdentifier("files-done") }
                    ToolbarItem(placement: .topBarTrailing) { menu }
                }
                .navigationDestination(item: $viewing) { entry in FileTextView(entry: entry, model: model) }
                .modifier(fileActionDialogs)
                .alert("Couldn't load this folder", isPresented: noticeShown, presenting: model.notice) { _ in
                    Button("OK", role: .cancel) {}
                } message: { failure in
                    FailureText(failure)
                }
        }
    }

    private var fileActionDialogs: FileActionDialogsModifier {
        FileActionDialogsModifier(
            creatingFolder: $creatingFolder,
            newItemName: $newItemName,
            renamingEntry: $renamingEntry,
            renameText: $renameText,
            deletingEntry: $deletingEntry,
            onCreate: { name, isFolder in
                Task { await model.createItem(named: name, isFolder: isFolder) }
            },
            onRename: { entry, newName in
                Task { await model.rename(entry, to: newName) }
            },
            onDelete: { entry in
                Task { await model.delete(entry) }
            }
        )
    }

    private var title: String {
        if case .loaded(let listing) = model.folder { return Self.leaf(of: listing.path) }
        return String(localized: "Files")
    }

    /// The last path component for the title; the whole path is shown in the breadcrumb strip.
    static func leaf(of path: String) -> String {
        let last = path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init)
        return last ?? path
    }

    @ViewBuilder
    private func browserBody(showTrailingMenu: Bool) -> some View {
        switch model.folder {
        case .loading:
            VStack(spacing: 0) {
                if showTrailingMenu {
                    HStack {
                        Spacer()
                        menu
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                }
                ProgressView()
                    .controlSize(.large)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityIdentifier("files-loading")
            }
            .background(theme.swiftUIBackground)
        case .failed(let failure):
            VStack(spacing: 14) {
                FailureText(failure).multilineTextAlignment(.center)
                Button("Retry") { Task { await model.reload() } }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("files-retry")
            }
            .padding(28)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(theme.swiftUIBackground)
            .accessibilityIdentifier("files-failed")
        case .loaded(let listing):
            loadedBrowser(listing, showTrailingMenu: showTrailingMenu)
        }
    }

    private func loadedBrowser(_ listing: RemoteFiles.Listing, showTrailingMenu: Bool) -> some View {
        let crumbs = breadcrumbs(for: listing.path)
        let entries = filteredEntries(from: listing)

        return GeometryReader { geo in
            let isCompact = geo.size.height < 260
            VStack(spacing: 0) {
                // Breadcrumb bar: Up, Home, clickable path segments, optional trailing menu (matches DirectoryPickerSheet)
                HStack(spacing: isCompact ? 6 : 8) {
                    Button {
                        query = ""
                        Task { await model.up() }
                    } label: {
                        Image(systemName: "arrow.up")
                            .font(.system(size: isCompact ? 12.5 : 14, weight: .medium))
                            .foregroundStyle(!listing.isTop ? theme.swiftUIForeground.opacity(0.88) : theme.swiftUIMuted.opacity(0.4))
                            .frame(width: isCompact ? 24 : 28, height: isCompact ? 24 : 28)
                    }
                    .buttonStyle(.plain)
                    .disabled(listing.isTop)
                    .accessibilityLabel("Parent folder")
                    .accessibilityIdentifier("files-up")

                    Button {
                        query = ""
                        Task { await model.open(nil) }
                    } label: {
                        Image(systemName: "house")
                            .font(.system(size: isCompact ? 12.5 : 14, weight: .medium))
                            .foregroundStyle(theme.swiftUIForeground.opacity(0.88))
                            .frame(width: isCompact ? 24 : 28, height: isCompact ? 24 : 28)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Home folder")
                    .accessibilityIdentifier("files-home")

                    ScrollViewReader { proxy in
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 4) {
                                ForEach(Array(crumbs.enumerated()), id: \.offset) { idx, crumb in
                                    if idx > 0 {
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 9, weight: .semibold))
                                            .foregroundStyle(theme.swiftUIMuted)
                                    }
                                    let isLast = idx == crumbs.count - 1
                                    Button {
                                        query = ""
                                        Task { await model.open(crumb.path) }
                                    } label: {
                                        Text(verbatim: crumb.label)
                                            .font(.caption.weight(isLast ? .semibold : .regular))
                                            .foregroundStyle(isLast ? theme.swiftUIForeground : theme.swiftUIMuted)
                                    }
                                    .buttonStyle(.plain)
                                    .id(idx)
                                }
                            }
                        }
                        .onChange(of: listing.path) { _, _ in
                            if !crumbs.isEmpty { proxy.scrollTo(crumbs.count - 1, anchor: .trailing) }
                        }
                        .onAppear {
                            if !crumbs.isEmpty { proxy.scrollTo(crumbs.count - 1, anchor: .trailing) }
                        }
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel(Text(verbatim: listing.path))
                    .accessibilityIdentifier("files-path")

                    if showTrailingMenu {
                        menu
                            .frame(width: isCompact ? 24 : 28, height: isCompact ? 24 : 28)
                    }
                }
                .padding(.horizontal, isCompact ? 10 : 14)
                .padding(.vertical, isCompact ? 4 : 8)

                // Search / jump bar (matches DirectoryPickerSheet; compact when inside small grid/stack tiles)
                if geo.size.height >= 135 {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(theme.swiftUIMuted)
                            .font(isCompact ? .caption : .subheadline)
                        TextField("Search files, or enter path like /Users/me", text: $query)
                            .font(isCompact ? .caption : .subheadline)
                            .foregroundStyle(theme.swiftUIForeground)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .submitLabel(.go)
                            .onSubmit {
                                let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
                                if q.hasPrefix("/") || q.hasPrefix("~") {
                                    Task {
                                        await model.open(q)
                                        if model.notice == nil { query = "" }
                                    }
                                }
                            }
                        if !query.isEmpty {
                            Button { query = "" } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(theme.swiftUIMuted)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, isCompact ? 9 : 12)
                    .frame(height: isCompact ? 28 : 36)
                    .background(theme.swiftUISurfaceElevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 1))
                    .padding(.horizontal, isCompact ? 10 : 14)
                    .padding(.bottom, isCompact ? 5 : 10)
                }

                // Recent workspace shortcuts (matches DirectoryPickerSheet; shown when enough vertical room)
                if !isCompact && !recentPaths.isEmpty && query.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("RECENT")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(theme.swiftUIMuted)
                            .padding(.horizontal, 16)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(recentPaths) { ws in
                                    if let path = ws.path {
                                        Button {
                                            query = ""
                                            Task { await model.open(path) }
                                        } label: {
                                            HStack(spacing: 7) {
                                                Image(systemName: "folder")
                                                    .font(.caption)
                                                    .foregroundStyle(theme.swiftUIMuted)
                                                VStack(alignment: .leading, spacing: 1) {
                                                    Text(verbatim: ws.name)
                                                        .font(.caption.weight(.medium))
                                                        .foregroundStyle(theme.swiftUIForeground)
                                                        .lineLimit(1)
                                                    Text(verbatim: path)
                                                        .font(.system(size: 10, design: .monospaced))
                                                        .foregroundStyle(theme.swiftUIMuted)
                                                        .lineLimit(1)
                                                        .truncationMode(.head)
                                                }
                                            }
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 7)
                                            .frame(maxWidth: 170, alignment: .leading)
                                            .background(theme.swiftUISurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(theme.swiftUIBorder, lineWidth: 1))
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                            .padding(.horizontal, 14)
                        }
                    }
                    .padding(.bottom, 8)
                }

                // Plain file & folder list (matches DirectoryPickerSheet's clean unboxed rows)
                Group {
                    if entries.isEmpty {
                        VStack(spacing: 6) {
                            Spacer()
                            Image(systemName: "folder")
                                .font(.title2)
                                .foregroundStyle(theme.swiftUIMuted)
                            Text(query.isEmpty ? "No items to show" : "No matching items")
                                .font(.subheadline)
                                .foregroundStyle(theme.swiftUIMuted)
                            Spacer()
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        List {
                            ForEach(entries) { entry in
                                row(entry, compact: isCompact)
                                    .listRowBackground(Color.clear)
                                    .listRowSeparator(.hidden)
                                    .listRowInsets(EdgeInsets(
                                        top: isCompact ? 3 : 5,
                                        leading: isCompact ? 10 : 16,
                                        bottom: isCompact ? 3 : 5,
                                        trailing: isCompact ? 10 : 16
                                    ))
                            }
                            if listing.truncated {
                                Text("Showing the first 300 items. The computer does not send more.")
                                    .font(.caption)
                                    .foregroundStyle(theme.swiftUIMuted)
                                    .listRowBackground(Color.clear)
                                    .listRowSeparator(.hidden)
                            }
                        }
                        .listStyle(.plain)
                        .scrollContentBackground(.hidden)
                        .refreshable { await model.reload() }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityIdentifier("files-list")
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .clipped()
            .background(theme.swiftUIBackground)
        }
    }

    private func row(_ entry: RemoteFiles.Entry, compact: Bool = false) -> some View {
        Button {
            switch entry.kind {
            case .folder:
                query = ""
                Task { await model.open(entry.path) }
            case .file, .binary:
                viewing = entry
            }
        } label: {
            HStack(spacing: compact ? 8 : 12) {
                Image(systemName: entry.isImage && entry.kind == .file ? "photo" : Self.symbol(for: entry.kind))
                    .font(compact ? .subheadline : .body)
                    .foregroundStyle(entry.kind == .folder ? theme.swiftUIAccent : theme.swiftUIMuted)
                    .frame(width: compact ? 20 : 24)
                VStack(alignment: .leading, spacing: compact ? 1 : 2) {
                    Text(verbatim: entry.name)
                        .font(compact ? .subheadline : .body)
                        .foregroundStyle(theme.swiftUIForeground.opacity(0.94))
                        .lineLimit(compact ? 1 : 2)
                    if !compact, let detail = Self.detail(entry) {
                        Text(verbatim: detail)
                            .font(.caption)
                            .foregroundStyle(theme.swiftUIMuted)
                    }
                }
                Spacer(minLength: 0)
                if entry.kind == .folder {
                    Image(systemName: "chevron.right")
                        .font(.caption2)
                        .foregroundStyle(theme.swiftUIMuted.opacity(0.65))
                }
            }
            .padding(.vertical, compact ? 1 : 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("file-\(entry.name)")
        .contextMenu {
            Button {
                renameText = entry.name
                renamingEntry = entry
            } label: {
                Label("Rename", systemImage: "pencil")
            }
            Button {
                UIPasteboard.general.string = entry.path
            } label: {
                Label("Copy path", systemImage: "doc.on.doc")
            }
            Divider()
            Button(role: .destructive) {
                deletingEntry = entry
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                deletingEntry = entry
            } label: {
                Label("Delete", systemImage: "trash")
            }
            Button {
                renameText = entry.name
                renamingEntry = entry
            } label: {
                Label("Rename", systemImage: "pencil")
            }
            .tint(theme.swiftUIAccent)
        }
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
            Button {
                newItemName = ""
                creatingFolder = false
            } label: {
                Label("New file", systemImage: "doc.badge.plus")
            }
            .accessibilityIdentifier("files-new-file")

            Button {
                newItemName = ""
                creatingFolder = true
            } label: {
                Label("New folder", systemImage: "folder.badge.plus")
            }
            .accessibilityIdentifier("files-new-folder")

            Divider()

            Toggle(isOn: Binding(get: { model.showHidden }, set: { _ in Task { await model.toggleHidden() } })) {
                Label("Show hidden files", systemImage: "eye")
            }
            Button { Task { await model.reload() } } label: { Label("Refresh", systemImage: "arrow.clockwise") }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(theme.swiftUIForeground.opacity(0.85))
                .accessibilityLabel("More")
                .accessibilityIdentifier("files-menu")
        }
    }
}

private struct FileActionDialogsModifier: ViewModifier {
    @Binding var creatingFolder: Bool?
    @Binding var newItemName: String
    @Binding var renamingEntry: RemoteFiles.Entry?
    @Binding var renameText: String
    @Binding var deletingEntry: RemoteFiles.Entry?
    let onCreate: (String, Bool) -> Void
    let onRename: (RemoteFiles.Entry, String) -> Void
    let onDelete: (RemoteFiles.Entry) -> Void

    func body(content: Content) -> some View {
        content
            .alert(creatingFolder == true ? "New folder" : "New file", isPresented: Binding(
                get: { creatingFolder != nil },
                set: { if !$0 { creatingFolder = nil } }
            )) {
                TextField(creatingFolder == true ? "Folder name" : "File name", text: $newItemName)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                Button("Create") {
                    let isFolder = creatingFolder == true
                    let name = newItemName
                    creatingFolder = nil
                    onCreate(name, isFolder)
                }
                Button("Cancel", role: .cancel) { creatingFolder = nil }
            }
            .alert("Rename", isPresented: Binding(
                get: { renamingEntry != nil },
                set: { if !$0 { renamingEntry = nil } }
            )) {
                TextField("New name", text: $renameText)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                Button("Save") {
                    if let target = renamingEntry {
                        let next = renameText
                        renamingEntry = nil
                        onRename(target, next)
                    }
                }
                Button("Cancel", role: .cancel) { renamingEntry = nil }
            }
            .confirmationDialog(
                deletingEntry.map { String(localized: "Delete \"\($0.name)\"?") } ?? "",
                isPresented: Binding(
                    get: { deletingEntry != nil },
                    set: { if !$0 { deletingEntry = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let target = deletingEntry {
                    Button("Delete", role: .destructive) {
                        deletingEntry = nil
                        onDelete(target)
                    }
                }
                Button("Cancel", role: .cancel) { deletingEntry = nil }
            } message: {
                if deletingEntry?.kind == .folder {
                    Text("This permanently deletes the folder and everything inside it on the computer.")
                } else {
                    Text("This permanently deletes the file on the computer.")
                }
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
    @State private var isEditing = false
    @State private var draftText = ""
    @State private var saving = false
    @State private var saveError: FilesModel.Failure?

    private var theme: AppTheme { TerminalSettings.shared.appTheme }

    private var editablePreview: RemoteFiles.TextPreview? {
        if case .loaded(.text(let preview)) = state, !preview.isTruncated { return preview }
        return nil
    }

    var body: some View {
        content
            .navigationTitle(entry.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if isEditing {
                        Button("Cancel") {
                            isEditing = false
                        }
                        .disabled(saving)
                        .accessibilityIdentifier("file-edit-cancel")

                        Button {
                            Task { await saveEdits() }
                        } label: {
                            if saving {
                                ProgressView().controlSize(.small)
                            } else {
                                Text("Save").fontWeight(.semibold)
                            }
                        }
                        .disabled(saving)
                        .accessibilityIdentifier("file-save")
                    } else {
                        if case .loaded(.text(let preview)) = state {
                            ShareLink(item: preview.text, subject: Text(verbatim: entry.name)) {
                                Image(systemName: "square.and.arrow.up")
                            }
                            .accessibilityLabel("Share")
                            .accessibilityIdentifier("file-share")

                            if !preview.isTruncated {
                                Button("Edit") {
                                    draftText = preview.text
                                    isEditing = true
                                }
                                .accessibilityIdentifier("file-edit")
                            }
                        } else if case .loaded(.image(let decoded)) = state {
                            let img = Image(uiImage: UIImage(cgImage: decoded.cgImage))
                            ShareLink(item: img, preview: SharePreview(entry.name, image: img)) {
                                Image(systemName: "square.and.arrow.up")
                            }
                            .accessibilityLabel("Share")
                            .accessibilityIdentifier("file-share")
                        }
                    }
                }
            }
            .alert("Couldn't save file", isPresented: Binding(
                get: { saveError != nil },
                set: { if !$0 { saveError = nil } }
            ), presenting: saveError) { _ in
                Button("OK", role: .cancel) {}
            } message: { failure in
                FailureText(failure)
            }
            .task { start() }
            .onDisappear { control.leave(); job?.cancel() }
    }

    private func saveEdits() async {
        saving = true
        let err = await model.saveText(path: entry.path, content: draftText)
        saving = false
        if let err {
            saveError = err
        } else {
            let bytes = draftText.utf8.count
            state = .loaded(.text(RemoteFiles.TextPreview(text: draftText, shownBytes: bytes, totalBytes: bytes)))
            isEditing = false
        }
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
            if isEditing {
                TextEditor(text: $draftText)
                    .font(.system(.footnote, design: .monospaced))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .padding(10)
                    .scrollContentBackground(.hidden)
                    .background(theme.swiftUIBackground)
                    .foregroundStyle(theme.swiftUIForeground)
                    .accessibilityIdentifier("file-editor")
            } else {
                TextBody(preview: preview)
            }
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
        case .alreadyExists: Text("An item with this name already exists.")
        case .invalidName: Text("Enter a valid name without slashes.")
        case .host(let text): Text(verbatim: text)
        case .other: Text("Something went wrong.")
        }
    }
}
