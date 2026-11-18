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

    /// Open one file for the viewer: a small text file with one request, anything else a regular file up to
    /// `RemoteFiles.downloadLimit` by download. `progress` is called on the main actor while bytes arrive. Cancelling the
    /// calling task stops the download and tells the computer to stop sending; the result is then `.cancelled`.
    func load(_ entry: RemoteFiles.Entry, progress: (@MainActor (_ received: Int, _ total: Int) -> Void)? = nil) async -> ViewState {
        guard entry.kind == .file else { return .unavailable(.binary) }
        guard let size = entry.size else { return .unavailable(.notAFile) }      // a pipe or a device: never read
        if entry.isImage {
            guard entry.canDownload else { return .unavailable(.tooLarge(bytes: size)) }
            return await fetch(entry, progress: progress, asImage: true)
        }
        if entry.canPreview {
            switch await readText(entry) {
            case .loaded(let text):
                return .loaded(.text(RemoteFiles.TextPreview(text: text, shownBytes: text.utf8.count, totalBytes: text.utf8.count)))
            case .unavailable(.tooLarge(let bytes)) where bytes != nil:
                break                                    // it grew past 64 KiB since the listing: download it instead
            case .unavailable(let why): return .unavailable(why)
            case .failed(let failure): return .failed(failure)
            case .loading: return .loading
            }
        }
        guard entry.canDownload else { return .unavailable(.tooLarge(bytes: size)) }
        return await fetch(entry, progress: progress, asImage: false)
    }

    private func fetch(_ entry: RemoteFiles.Entry, progress: (@MainActor (Int, Int) -> Void)?, asImage: Bool) async -> ViewState {
        do {
            let download = try await files.download(entry.path, onProgress: progress)
            if Task.isCancelled { return .cancelled }
            if asImage {
                do { return .loaded(.image(try await RemoteImage.decodeAsync(download.data))) }
                catch { return .failed(.badImage) }
            }
            do { return .loaded(.text(try RemoteFiles.textPreview(download.data))) }
            catch RemoteFiles.FileError.binary { return .unavailable(.binary) }
        } catch is CancellationError {
            return .cancelled
        } catch RemoteFiles.FileError.notAFile {
            return .unavailable(.notAFile)
        } catch RemoteFiles.FileError.tooLarge(let bytes) {
            return .unavailable(.tooLarge(bytes: bytes))
        } catch {
            return .failed(Self.failure(for: error))
        }
    }

    /// A long text cut into pieces of a few hundred lines for a lazy stack: one `Text` holding half a megabyte makes the
    /// screen stall. Pieces are separated by a line break that is not in them; a single very long line is cut every
    /// `maxLine` characters (that is where it would wrap on a phone screen anyway).
    nonisolated static func chunks(of text: String, lines linesPerChunk: Int = 200, maxLine: Int = 4000) -> [String] {
        var out: [String] = []
        var current: [Substring] = []
        func flush() { if !current.isEmpty { out.append(current.joined(separator: "\n")); current = [] } }
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            var rest = line
            while rest.count > maxLine {
                let cut = rest.index(rest.startIndex, offsetBy: maxLine)
                current.append(rest[..<cut])
                rest = rest[cut...]
                if current.count >= linesPerChunk { flush() }
            }
            current.append(rest)
            if current.count >= linesPerChunk { flush() }
        }
        flush()
        return out
    }

    static func failure(for error: Error) -> Failure {
        switch error {
        case RemoteFiles.FileError.stalled, RemoteFiles.FileError.incomplete, RemoteFiles.FileError.badTransfer: return .transferFailed
        case RemoteFiles.FileError.notConnected: return .notConnected
        case RemoteFiles.FileError.accessDenied: return .accessDenied
        case RemoteFiles.FileError.notFound: return .notFound
        case RemoteFiles.FileError.notAFile: return .notAFile
        case RemoteFiles.FileError.host(let text): return .host(text)
        case HostError.timeout: return .timedOut
        case HostError.notAdmitted, HostError.connectionLost: return .notConnected
        default: return .other
        }
    }
}
