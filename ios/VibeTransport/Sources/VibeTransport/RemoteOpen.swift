import Foundation

/// Opening one file for the viewer, the decisions in one place (and testable with `swift test`): which route a file takes,
/// what comes back, and what a Cancel tap or leaving the screen turns the outcome into.
extension RemoteFiles {
    /// Why a file cannot be shown. Not an error: nothing is wrong, there is just nothing to show.
    public enum Unavailable: Equatable, Sendable {
        case binary
        /// A pipe, socket or device.
        case notAFile
        /// `bytes` is nil when the computer did not say.
        case tooLarge(bytes: Int?)
    }

    public enum Opened {
        case text(TextPreview)
        case image(DecodedImage)
        case unavailable(Unavailable)
        /// The person pressed Cancel, or left the screen. Whatever else happened, nothing is shown.
        case cancelled
        case failed(Error)
    }

    /// Set from the screen; read when the work ends. A Cancel tap that races the end of the work (the last frame was
    /// already in, the picture was being decoded, the download had just failed) must still end in `.cancelled`, never in
    /// a screen that waits for something that is no longer running.
    @MainActor
    public final class OpenControl {
        public enum Request: Sendable { case none, cancel, leave }
        public private(set) var request: Request = .none
        public init() {}
        /// The person pressed Cancel.
        public func cancel() { if request == .none { request = .cancel } }
        /// The screen went away: the result has no one to show it to.
        public func leave() { request = .leave }
        public var leftScreen: Bool { request == .leave }
    }

    /// Opens `entry`: a small text file with one request, anything else that is a regular file up to `downloadLimit` by
    /// download. `control` is how the screen stops it; cancelling the calling task has the same effect on the transfer.
    public func open(_ entry: Entry, control: OpenControl? = nil,
                     progress: (@MainActor (_ received: Int, _ total: Int) -> Void)? = nil) async -> Opened {
        let result = await openUnchecked(entry, progress: progress)
        if let control, control.request != .none { return .cancelled }
        if Task.isCancelled { return .cancelled }
        return result
    }

    private func openUnchecked(_ entry: Entry, progress: (@MainActor (Int, Int) -> Void)?) async -> Opened {
        guard entry.kind == .file else { return .unavailable(.binary) }
        guard let size = entry.size else { return .unavailable(.notAFile) }      // a pipe or a device: never read
        if entry.isImage {
            guard entry.canDownload else { return .unavailable(.tooLarge(bytes: size)) }
            return await fetch(entry, asImage: true, progress: progress)
        }
        if entry.canPreview {
            do {
                let text = try await readText(entry.path).content
                return .text(TextPreview(text: text, shownBytes: text.utf8.count, totalBytes: text.utf8.count))
            } catch FileError.tooLarge {
                // It grew past 64 KiB (or past the host's 1 MiB read limit) since the listing: download it instead.
            } catch FileError.binary {
                return .unavailable(.binary)
            } catch FileError.notAFile {
                return .unavailable(.notAFile)
            } catch is CancellationError {
                return .cancelled
            } catch {
                return .failed(error)
            }
        }
        guard entry.canDownload else { return .unavailable(.tooLarge(bytes: size)) }
        return await fetch(entry, asImage: false, progress: progress)
    }

    private func fetch(_ entry: Entry, asImage: Bool, progress: (@MainActor (Int, Int) -> Void)?) async -> Opened {
        do {
            let download = try await self.download(entry.path, onProgress: progress)
            if asImage {
                do { return .image(try await RemoteImage.decodeAsync(download.data)) }
                catch { return .failed(FileError.badImage) }
            }
            do { return .text(try Self.textPreview(download.data)) }
            catch FileError.binary { return .unavailable(.binary) }
            catch { return .failed(error) }
        } catch is CancellationError {
            return .cancelled
        } catch FileError.notAFile {
            return .unavailable(.notAFile)
        } catch FileError.tooLarge(let bytes) {
            return .unavailable(.tooLarge(bytes: bytes))
        } catch {
            return .failed(error)
        }
    }
}
