import CoreGraphics
import Foundation
import Observation
import VibeTransport

/// What the file browser shows: one folder at a time, one text file at a time. All strings from the computer (names,
/// paths, contents) are data: the views show them verbatim, never as markup or links.
@MainActor @Observable
final class FilesModel {
    enum Failure: Equatable {
        case notConnected
        case accessDenied
        case notFound
        /// A pipe, socket or device.
        case notAFile
        case timedOut
        /// A download stopped part way (the computer went quiet, said it was done early, or sent frames that broke the rules).
        case transferFailed
        /// The bytes arrived but are not a picture this iPhone can decode.
        case badImage
        /// A file or folder with that name already exists.
        case alreadyExists
        /// The supplied name is empty or contains path separators.
        case invalidName
        /// The computer's own message, verbatim.
        case host(String)
        case other
    }

    enum FolderState: Equatable {
        case loading
        case loaded(RemoteFiles.Listing)
        case failed(Failure)
    }

    enum TextState: Equatable {
        case loading
        case loaded(String)
        /// Not an error: nothing to show as text, and why.
        case unavailable(Unavailable)
        case failed(Failure)
    }

    enum Unavailable: Equatable { case binary, notAFile, tooLarge(bytes: Int?) }

    /// What the file viewer shows. Everything in it was decoded or cut down to a bounded size before it got here: the
    /// downloaded bytes themselves are never kept.
    enum Content: Equatable {
        case text(RemoteFiles.TextPreview)
        case image(DecodedImage)
    }

    enum ViewState: Equatable {
        case loading
        /// A download is running; the total is what the computer declared.
        case downloading(received: Int, total: Int)
        case loaded(Content)
        case unavailable(Unavailable)
        /// The person stopped it.
        case cancelled
        case failed(Failure)
    }

    enum SearchScope: String, CaseIterable, Identifiable {
        case folder
        case files
        case code

        var id: String { rawValue }
    }

    private(set) var folder: FolderState = .loading
    private var loadedListing: RemoteFiles.Listing? { if case .loaded(let l) = folder { return l } else { return nil } }
    /// Why the last attempt to open a folder failed, while the folder that was already showing stays on screen. Only a
    /// failure with nothing to fall back to replaces the screen (`folder == .failed`).
    var notice: Failure?
    /// The last folder that loaded: where the screen returns to when the next one cannot be opened.
    @ObservationIgnored private var lastGood: RemoteFiles.Listing?
    /// The path asked for last (nil = home); what Retry and refresh load.
    private(set) var requested: String?
    var showHidden = false

    // MARK: Stage 6 project-wide search state
    private(set) var fileSearchHits: [RemoteFiles.FileSearchHit] = []
    private(set) var codeSearchResults: [RemoteFiles.ContentSearchResult] = []
    private(set) var searching = false
    private(set) var searchError: Failure?
    @ObservationIgnored private var searchGeneration = 0

    @ObservationIgnored private let files: RemoteFiles
    /// Bumped by every load. A reply for an older load (the user tapped folder A, then B) is dropped, not shown.
    @ObservationIgnored private var generation = 0

    init(files: RemoteFiles) { self.files = files }

    /// Open a folder (`nil` = home). Returns when the reply for THIS request has been handled or dropped.
    func open(_ path: String?) async {
        requested = path
        await load(keepingWhatIsShown: false)
    }

    /// The same folder again: what is on screen stays until the new answer replaces it.
    func reload() async { await load(keepingWhatIsShown: true) }

    func toggleHidden() async {
        let before = showHidden
        showHidden.toggle()
        // If the new list cannot be loaded the old one stays on screen, so the switch must not claim the new state.
        if await !load(keepingWhatIsShown: true) { showHidden = before }
    }

    /// One level up, from the listing's own `parent` (the phone never edits paths).
    func up() async {
        guard case .loaded(let listing) = folder, !listing.isTop else { return }
        await open(listing.parent)
    }

    // MARK: Stage 5 file management & editing

    @discardableResult
    func createItem(named name: String, isFolder: Bool) async -> Bool {
        guard let listing = loadedListing else { notice = .notConnected; return false }
        guard let target = RemoteFiles.childPath(in: listing.path, named: name) else {
            notice = .invalidName
            return false
        }
        do {
            try await files.createItem(at: target, isFolder: isFolder)
            await reload()
            return true
        } catch {
            notice = Self.failure(for: error)
            return false
        }
    }

    @discardableResult
    func rename(_ entry: RemoteFiles.Entry, to newName: String) async -> Bool {
        guard let parent = RemoteFiles.parentPath(of: entry.path),
              let target = RemoteFiles.childPath(in: parent, named: newName) else {
            notice = .invalidName
            return false
        }
        if target == entry.path { return true }
        do {
            try await files.renameItem(from: entry.path, to: target)
            await reload()
            return true
        } catch {
            notice = Self.failure(for: error)
            return false
        }
    }

    @discardableResult
    func delete(_ entry: RemoteFiles.Entry) async -> Bool {
        do {
            try await files.deleteItem(at: entry.path)
            await reload()
            return true
        } catch {
            notice = Self.failure(for: error)
            return false
        }
    }

    /// Writes UTF-8 text back to `path` on the computer; returns `nil` on success or the failure reason.
    func saveText(path: String, content: String) async -> Failure? {
        do {
            try await files.writeText(path, content: content)
            await reload()
            return nil
        } catch {
            return Self.failure(for: error)
        }
    }

    // MARK: Stage 6 global project search

    func clearProjectSearch() {
        searchGeneration += 1
        searching = false
        searchError = nil
        fileSearchHits = []
        codeSearchResults = []
    }

    func runProjectSearch(query: String, scope: SearchScope, caseSensitive: Bool = false) async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard scope != .folder, let workspace = loadedListing?.path, !trimmed.isEmpty else {
            clearProjectSearch()
            return
        }
        if scope == .files && trimmed.count < 2 {
            searchGeneration += 1
            searching = false
            searchError = nil
            fileSearchHits = []
            return
        }
        searchGeneration += 1
        let mine = searchGeneration
        searching = true
        searchError = nil
        do {
            switch scope {
            case .folder:
                break
            case .files:
                let hits = try await files.searchFiles(workspace: workspace, query: trimmed)
                guard mine == searchGeneration else { return }
                fileSearchHits = hits
                codeSearchResults = []
            case .code:
                let results = try await files.searchInFiles(workspace: workspace, query: trimmed, caseSensitive: caseSensitive)
                guard mine == searchGeneration else { return }
                codeSearchResults = results
                fileSearchHits = []
            }
            searching = false
        } catch {
            guard mine == searchGeneration else { return }
            searching = false
            searchError = Self.failure(for: error)
            fileSearchHits = []
            codeSearchResults = []
        }
    }

    /// True unless this load failed. A load that was overtaken by a newer one counts as fine: the newer one decides.
    @discardableResult
    private func load(keepingWhatIsShown keep: Bool) async -> Bool {
        generation += 1
        let mine = generation
        // Navigating to another folder shows the spinner (another folder must not appear under the new folder's name);
        // a refresh of the same folder keeps what is on screen, unless there is nothing loaded to keep.
        if !(keep && loadedListing != nil) { folder = .loading }
        do {
            let listing = try await files.list(requested, showHidden: showHidden)
            guard mine == generation else { return true }
            folder = .loaded(listing)
            lastGood = listing
            notice = nil
            return true
        } catch {
            guard mine == generation else { return true }
            let failure = Self.failure(for: error)
            if let good = lastGood {
                // A folder the computer refuses (or that is gone) must not strand the person: stay where they were, say why.
                folder = .loaded(good)
                requested = good.path
                notice = failure
            } else {
                folder = .failed(failure)
            }
            return false
        }
    }

    /// Read one file for the viewer. Independent of the folder state, so going back keeps the listing.
    func readText(_ entry: RemoteFiles.Entry) async -> TextState {
        guard entry.kind == .file else { return .unavailable(.binary) }
        // No size means not a regular file (a pipe or a device): never ask the host to read it.
        guard entry.size != nil else { return .unavailable(.notAFile) }
        guard entry.canPreview else { return .unavailable(.tooLarge(bytes: entry.size)) }
        do {
            return .loaded(try await files.readText(entry.path).content)
        } catch RemoteFiles.FileError.binary {
            return .unavailable(.binary)
        } catch RemoteFiles.FileError.notAFile {
            return .unavailable(.notAFile)
        } catch RemoteFiles.FileError.tooLarge(let bytes) {
            return .unavailable(.tooLarge(bytes: bytes))
        } catch {
            return .failed(Self.failure(for: error))
        }
    }

    /// Open one file for the viewer (the decisions live in `RemoteFiles.open`, which `swift test` runs). `control` is what the
    /// screen's Cancel button and its disappearing act on: whatever the work was doing when they were used, the result is
    /// `.cancelled`, never a loaded or failed state the person has already walked away from. `progress` is called on the
    /// main actor while bytes arrive.
    func load(_ entry: RemoteFiles.Entry, control: RemoteFiles.OpenControl? = nil,
              progress: (@MainActor (_ received: Int, _ total: Int) -> Void)? = nil) async -> ViewState {
        Self.viewState(await files.open(entry, control: control, progress: progress))
    }

    static func viewState(_ opened: RemoteFiles.Opened) -> ViewState {
        switch opened {
        case .text(let preview): return .loaded(.text(preview))
        case .image(let image): return .loaded(.image(image))
        case .unavailable(.binary): return .unavailable(.binary)
        case .unavailable(.notAFile): return .unavailable(.notAFile)
        case .unavailable(.tooLarge(let bytes)): return .unavailable(.tooLarge(bytes: bytes))
        case .cancelled: return .cancelled
        case .failed(let error): return .failed(failure(for: error))
        }
    }

    static func failure(for error: Error) -> Failure {
        switch error {
        case RemoteFiles.FileError.stalled, RemoteFiles.FileError.incomplete, RemoteFiles.FileError.badTransfer: return .transferFailed
        case RemoteFiles.FileError.notConnected: return .notConnected
        case RemoteFiles.FileError.accessDenied: return .accessDenied
        case RemoteFiles.FileError.notFound: return .notFound
        case RemoteFiles.FileError.badImage: return .badImage
        case RemoteFiles.FileError.notAFile: return .notAFile
        case RemoteFiles.FileError.alreadyExists: return .alreadyExists
        case RemoteFiles.FileError.invalidName: return .invalidName
        case RemoteFiles.FileError.host(let text): return .host(text)
        case RemoteFiles.FileError.tooLarge: return .other
        case HostError.timeout: return .timedOut
        case HostError.notAdmitted, HostError.connectionLost: return .notConnected
        default: return .other
        }
    }
}
