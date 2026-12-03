import Foundation

/// Browsing, editing, and project-wide search over the computer's files (shared/protocol.md section 10).
///
/// It holds a way to FIND the connection, not a connection: the app replaces its `HostConnection` on every reconnect,
/// so an object bound to one would go stale after the first drop. Every call asks for the current one and fails with
/// `FileError.notConnected` when there is none. Names and contents are host strings: the UI shows them as plain text.
@MainActor
public struct RemoteFiles {
    public enum Kind: Hashable, Sendable { case folder, file, binary }

    public struct Entry: Hashable, Sendable, Identifiable {
        public var name: String
        /// Absolute path on the computer. Opaque here: never built or edited on the phone, always taken from a listing.
        public var path: String
        public var kind: Kind
        /// Bytes; nil for a folder.
        public var size: Int?
        public var modified: Date?
        public var id: String { path }

        public init(name: String, path: String, kind: Kind, size: Int?, modified: Date?) {
            self.name = name; self.path = path; self.kind = kind; self.size = size; self.modified = modified
        }

        /// A regular text file the host will return in one reply. `size` is nil for everything that is not a regular file
        /// (the host sends `null` for pipes, sockets and devices, not only for folders): such an entry must never be read,
        /// because a read of a pipe or /dev/random does not end and blocks the host.
        public var canPreview: Bool {
            guard kind == .file, let size else { return false }
            return size <= RemoteFiles.previewLimit
        }

        /// A regular file the phone is willing to download (`download`): it has a size (not a pipe or a device), and the
        /// size is within `RemoteFiles.downloadLimit`. Whether it can then be SHOWN is another question.
        public var canDownload: Bool {
            guard kind == .file, let size else { return false }
            return size <= RemoteFiles.downloadLimit
        }

        /// By extension, which is all the host's listing gives (it calls a .png a plain file): a picture the phone tries
        /// to decode. SVG is not here on purpose: it is text, and the phone has no safe way to render it.
        public var isImage: Bool { RemoteFiles.imageExtensions.contains((name as NSString).pathExtension.lowercased()) }
    }

    public struct Listing: Equatable, Sendable {
        public var path: String
        public var parent: String
        /// In the order the host sent them (folders first). Use `kind`, not position: a link to a folder is not sorted with folders.
        public var entries: [Entry]
        /// The host caps a listing (300 entries) and gives no way to ask for more.
        public var truncated: Bool
        /// At the top there is no parent: the host answers with the folder itself.
        public var isTop: Bool { parent == path }
    }

    public struct TextFile: Equatable, Sendable {
        public var path: String
        public var content: String
    }

    public struct FileSearchHit: Hashable, Sendable, Identifiable {
        public var name: String
        public var path: String
        public var relativePath: String
        public var kind: Kind
        public var size: Int?
        public var id: String { path }

        public init(name: String, path: String, relativePath: String, kind: Kind = .file, size: Int? = nil) {
            self.name = name
            self.path = path
            self.relativePath = relativePath
            self.kind = kind
            self.size = size
        }

        public var asEntry: Entry {
            Entry(name: name, path: path, kind: kind, size: size, modified: nil)
        }
    }

    public struct ContentMatch: Hashable, Sendable, Identifiable {
        public var line: Int
        public var column: Int
        public var lineText: String
        public var matchLength: Int
        public var id: String { "\(line):\(column)" }

        public init(line: Int, column: Int, lineText: String, matchLength: Int) {
            self.line = line
            self.column = column
            self.lineText = lineText
            self.matchLength = matchLength
        }
    }

    public struct ContentSearchResult: Hashable, Sendable, Identifiable {
        public var path: String
        public var relativePath: String
        public var matches: [ContentMatch]
        public var id: String { path }

        public init(path: String, relativePath: String, matches: [ContentMatch]) {
            self.path = path
            self.relativePath = relativePath
            self.matches = matches
        }

        public var asEntry: Entry {
            let name = (path as NSString).lastPathComponent
            return Entry(name: name.isEmpty ? path : name, path: path, kind: .file, size: 1, modified: nil)
        }
    }

    public enum FileError: Error, Equatable {
        case notConnected
        case accessDenied
        case notFound
        case binary
        /// A pipe, socket or device: the host refuses to read it.
        case notAFile
        /// Over what one reply can carry (64 KiB), the host's limit (1 MiB for `readFile`, 50 MiB for a download: `bytes`
        /// is nil then) or the phone's own (`downloadLimit`).
        case tooLarge(bytes: Int?)
        /// The computer stopped sending in the middle of a download.
        case stalled
        /// The computer said it was done but bytes are missing.
        case incomplete
        /// A download frame broke the rules (more bytes than declared, absurd fragmentation). The text is for logs.
        case badTransfer(String)
        /// The bytes are not a picture this system can decode.
        case badImage
        /// A file or folder with that name already exists.
        case alreadyExists
        /// The supplied file or folder name is empty or contains path separators.
        case invalidName
        /// Any other host message, verbatim.
        case host(String)
    }

    public nonisolated static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "bmp", "tif", "tiff", "avif"]

    /// The largest text file the host sends in one reply (`CONTROL_RTC_MAX_BYTES`); above it the host answers with an empty
    /// body and `streamInstead`, which is not an empty file.
    public nonisolated static let previewLimit = 65_536
    /// Maximum UTF-8 byte count written through `writeFile`.
    public nonisolated static let writeLimit = 524_288

    let connection: @MainActor () -> HostConnection?

    public init(connection: @escaping @MainActor () -> HostConnection?) { self.connection = connection }

    /// `path == nil` lists the home folder. The host wants an OBJECT: a bare string is read as "no path" and lists home.
    public func list(_ path: String? = nil, showHidden: Bool = false, timeout: TimeInterval = 15) async throws -> Listing {
        var payload: [String: Any] = ["showHidden": showHidden]
        if let path { payload["dirPath"] = path }
        let dict = try await ask("getFiles", payload, timeout: timeout)
        guard let current = dict["currentPath"] as? String, let parent = dict["parentPath"] as? String,
              let rows = dict["files"] as? [[String: Any]] else { throw HostError.badReply("getFiles: \(dict)") }
        return Listing(path: current, parent: parent, entries: rows.compactMap(Self.entry(from:)),
                       truncated: dict["truncated"] as? Bool == true)
    }

    /// Reads one text file. Check `Entry.canPreview` first to avoid a round trip that can only fail.
    public func readText(_ path: String, timeout: TimeInterval = 15) async throws -> TextFile {
        let dict = try await ask("readFile", ["filePath": path], timeout: timeout)
        if dict["streamInstead"] as? Bool == true { throw FileError.tooLarge(bytes: Self.int(dict["size"])) }
        guard let content = dict["content"] as? String else { throw HostError.badReply("readFile: \(dict)") }
        // The host tells binary files apart by extension only, so a .png or .pdf arrives as "text". It decodes as UTF-8
        // with replacement characters; a NUL byte or a lot of replacement characters means it is not text.
        if Self.looksBinary(content) { throw FileError.binary }
        return TextFile(path: path, content: content)
    }

    /// Writes UTF-8 text back to an existing or newly created regular file (guarded by the host's `isSensitivePath`).
    public func writeText(_ path: String, content: String, timeout: TimeInterval = 15) async throws {
        let bytes = content.utf8.count
        guard bytes <= Self.writeLimit else { throw FileError.tooLarge(bytes: bytes) }
        _ = try await ask("writeFile", ["filePath": path, "content": content], timeout: timeout)
    }

    /// Creates a new empty file or folder at `path`.
    public func createItem(at path: String, isFolder: Bool, timeout: TimeInterval = 15) async throws {
        _ = try await ask("createItem", ["itemPath": path, "type": isFolder ? "folder" : "file"], timeout: timeout)
    }

    /// Renames or moves a file/folder on the host.
    public func renameItem(from oldPath: String, to newPath: String, timeout: TimeInterval = 15) async throws {
        _ = try await ask("renameItem", ["oldPath": oldPath, "newPath": newPath], timeout: timeout)
    }

    /// Deletes a file or folder (recursively for folders) on the host.
    public func deleteItem(at path: String, timeout: TimeInterval = 15) async throws {
        _ = try await ask("deleteItem", ["itemPath": path], timeout: timeout)
    }

    /// Recursively searches file names under `workspace` (guarded by `isSensitivePath` and symlink checks on the host).
    public func searchFiles(workspace: String, query: String, timeout: TimeInterval = 15) async throws -> [FileSearchHit] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return [] }
        let dict = try await ask("searchFiles", ["workspace": workspace, "query": trimmed], timeout: timeout)
        guard let rows = dict["files"] as? [[String: Any]] else { throw HostError.badReply("searchFiles: \(dict)") }
        return rows.compactMap { row in
            guard let name = row["name"] as? String, let path = row["path"] as? String else { return nil }
            let kind: Kind = (row["type"] as? String) == "binary" ? .binary : .file
            let size = Self.int(row["size"]).flatMap { $0 >= 0 ? $0 : nil }
            return FileSearchHit(
                name: name,
                path: path,
                relativePath: Self.relativePath(of: path, from: workspace),
                kind: kind,
                size: size
            )
        }
    }

    /// Searches text contents across files under `workspace` (uses ripgrep when available, guarded by `isSensitivePath`).
    public func searchInFiles(workspace: String, query: String, caseSensitive: Bool = false,
                              timeout: TimeInterval = 20) async throws -> [ContentSearchResult] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let dict = try await ask(
            "searchInFiles",
            ["workspace": workspace, "query": trimmed, "caseSensitive": caseSensitive],
            timeout: timeout
        )
        guard let rows = dict["results"] as? [[String: Any]] else { throw HostError.badReply("searchInFiles: \(dict)") }
        return rows.compactMap { row in
            guard let path = row["path"] as? String, !path.isEmpty,
                  let rawMatches = row["matches"] as? [[String: Any]] else { return nil }
            let matches: [ContentMatch] = rawMatches.compactMap { m in
                guard let line = Self.int(m["line"]), line > 0 else { return nil }
                let col = Self.int(m["column"]) ?? 1
                let text = (m["lineText"] as? String) ?? ""
                let len = Self.int(m["matchLength"]) ?? 0
                return ContentMatch(line: line, column: col, lineText: text, matchLength: len)
            }
            guard !matches.isEmpty else { return nil }
            return ContentSearchResult(
                path: path,
                relativePath: Self.relativePath(of: path, from: workspace),
                matches: matches
            )
        }
    }

    public nonisolated static func relativePath(of path: String, from root: String) -> String {
        let trimmedRoot = root.hasSuffix("/") || root.hasSuffix("\\") ? String(root.dropLast()) : root
        if path.hasPrefix(trimmedRoot + "/") || path.hasPrefix(trimmedRoot + "\\") {
            return String(path.dropFirst(trimmedRoot.count + 1))
        }
        return path
    }

    /// Safely joins a single child name onto `parentDir`, refusing path separators, `.`/`..`, and NUL bytes.
    public nonisolated static func childPath(in parentDir: String, named rawName: String) -> String? {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != ".", name != "..",
              !name.contains("/"), !name.contains("\\"), !name.contains("\u{0}") else { return nil }
        let sep = parentDir.contains("\\") && !parentDir.hasPrefix("/") ? "\\" : "/"
        if parentDir.hasSuffix(sep) { return parentDir + name }
        return parentDir + sep + name
    }

    /// Parent directory of an entry path (for sibling rename targets).
    public nonisolated static func parentPath(of path: String) -> String? {
        let sep: Character = path.contains("\\") && !path.hasPrefix("/") ? "\\" : "/"
        let trimmed = path.count > 1 && path.last == sep ? String(path.dropLast()) : path
        guard let idx = trimmed.lastIndex(of: sep) else { return nil }
        if idx == trimmed.startIndex { return String(sep) }
        return String(trimmed[..<idx])
    }

    // MARK: wire

    private func ask(_ event: String, _ payload: [String: Any], timeout: TimeInterval) async throws -> [String: Any] {
        guard let conn = connection() else { throw FileError.notConnected }
        let reply = try await conn.request(event, payload, timeout: timeout)
        guard let dict = reply as? [String: Any] else { throw HostError.badReply("\(event): \(reply)") }
        guard dict["success"] as? Bool == true else {
            throw Self.error(for: dict["error"] as? String ?? "")
        }
        return dict
    }

    /// The host reports failures as text; the strings below are the ones its handlers use, anything else is passed on as is.
    nonisolated static func error(for message: String) -> FileError {
        switch message {
        case "Access denied": return .accessDenied
        // `download:start` words its refusals differently from `readFile`: "Not found", "Not a file".
        case "Directory not found", "File not found", "Not found", "Item not found": return .notFound
        case "Item already exists", "Target already exists": return .alreadyExists
        case "Cannot open binary file": return .binary
        case "Not a regular file", "Not a file": return .notAFile
        default:
            // Privacy protection (macOS Desktop, Documents, Downloads) and plain permissions come back as raw errno text.
            if message.hasPrefix("EACCES") || message.hasPrefix("EPERM") { return .accessDenied }
            if message.hasPrefix("File too large") { return .tooLarge(bytes: nil) }
            return .host(message)
        }
    }

    nonisolated static func entry(from row: [String: Any]) -> Entry? {
        guard let name = row["name"] as? String, let path = row["path"] as? String else { return nil }
        let kind: Kind
        switch row["type"] as? String {
        case "folder": kind = .folder
        case "binary": kind = .binary
        default: kind = .file
        }
        // A negative size is nonsense: treat it like "no size" (never read). A modified time outside +-1e14 ms (about 3000
        // years) is dropped rather than shown.
        let size = int(row["size"]).flatMap { $0 >= 0 ? $0 : nil }
        let modified = double(row["modified"]).flatMap { abs($0) <= 1e14 ? Date(timeIntervalSince1970: $0 / 1000) : nil }
        return Entry(name: name, path: path, kind: kind, size: size, modified: modified)
    }

    nonisolated static func looksBinary(_ text: String) -> Bool {
        var scalars = 0, replaced = 0
        for u in text.unicodeScalars {
            if u == "\u{0}" { return true }
            scalars += 1
            if u == "\u{FFFD}" { replaced += 1 }
        }
        return scalars > 0 && replaced * 20 > scalars       // more than 5 %
    }

    /// Socket.IO numbers arrive as Int, Double or NSNumber depending on the value. A host can send any JSON number: one
    /// that is not finite or does not fit an Int is "no number" (converting it would trap), a fraction is cut toward zero.
    nonisolated static func int(_ any: Any?) -> Int? {
        if let i = any as? Int { return i }
        if let d = any as? Double, d.isFinite { return Int(exactly: d.rounded(.towardZero)) }
        return nil
    }

    /// Finite numbers only (NaN and infinity are "no number").
    nonisolated static func double(_ any: Any?) -> Double? {
        if let d = any as? Double { return d.isFinite ? d : nil }
        if let i = any as? Int { return Double(i) }
        return nil
    }
}
