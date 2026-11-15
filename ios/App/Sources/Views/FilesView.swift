import SwiftUI
import VibeTransport

/// Browse the computer's files, read-only: folders, then a text file. Presented as a sheet over the terminal so the
/// terminal's layout (and so its size on the host) is untouched. Names and contents come from the computer and are
/// shown with `Text(verbatim:)`: no markup, no links, nothing tappable inside them.
struct FilesView: View {
    let session: HostSession
    @Environment(\.dismiss) private var dismiss
    @State private var model: FilesModel
    @State private var viewing: RemoteFiles.Entry?

    init(session: HostSession) {
        self.session = session
        _model = State(initialValue: FilesModel(files: session.files))
    }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) { Button("Done") { dismiss() }.accessibilityIdentifier("files-done") }
                    ToolbarItem(placement: .topBarTrailing) { menu }
                }
                .navigationDestination(item: $viewing) { entry in FileTextView(entry: entry, model: model) }
                .alert("Couldn't load this folder", isPresented: Binding(get: { model.notice != nil }, set: { if !$0 { model.notice = nil } }),
                       presenting: model.notice) { _ in
                    Button("OK", role: .cancel) {}
                } message: { failure in
                    FailureText(failure)
                }
        }
        .task { await model.open(nil) }
        // The connection was replaced while the sheet was open: bring the list up to date instead of leaving stale content.
        .onChange(of: session.phase) { _, phase in if phase == .connected { Task { await model.reload() } } }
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
                Image(systemName: Self.symbol(for: entry.kind)).foregroundStyle(entry.kind == .folder ? Color.accentColor : .secondary).frame(width: 26)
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

/// One text file. Reads when it appears; a file that cannot be shown says why instead of showing nothing.
struct FileTextView: View {
    let entry: RemoteFiles.Entry
    let model: FilesModel
    @State private var state: FilesModel.TextState = .loading

    var body: some View {
        content
            .navigationTitle(entry.name)
            .navigationBarTitleDisplayMode(.inline)
            .task { state = await model.readText(entry) }
    }

    @ViewBuilder
    private var content: some View {
        switch state {
        case .loading:
            ProgressView().controlSize(.large).frame(maxWidth: .infinity, maxHeight: .infinity)
        case .loaded(let text):
            ScrollView {
                if text.isEmpty {
                    Text("This file is empty").foregroundStyle(.secondary).padding()
                } else {
                    Text(verbatim: text)
                        .font(.system(.footnote, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding()
                }
            }
            .accessibilityIdentifier("file-text")
        case .unavailable(.binary):
            note { Text("This file can't be shown as text.") }
        case .unavailable(.notAFile):
            note { Text("This is not a regular file (a pipe or a device), so it can't be opened.") }
        case .unavailable(.tooLarge(let bytes)):
            note {
                if let bytes {
                    Text("This file is too large to preview (\(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))). Files up to 64 KB can be shown.")
                } else {
                    Text("This file is too large to preview. Files up to 64 KB can be shown.")
                }
            }
        case .failed(let failure):
            VStack(spacing: 14) {
                FailureText(failure).multilineTextAlignment(.center)
                Button("Retry") { Task { state = .loading; state = await model.readText(entry) } }.buttonStyle(.borderedProminent)
            }
            .padding(28).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func note<T: View>(@ViewBuilder _ text: () -> T) -> some View {
        text().foregroundStyle(.secondary).multilineTextAlignment(.center).padding(28)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityIdentifier("file-unavailable")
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
        case .host(let text): Text(verbatim: text)
        case .other: Text("Something went wrong.")
        }
    }
}
