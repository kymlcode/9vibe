import Foundation

/// Bidirectional text clipboard sync over `host/features/clipboard/clipboardSocket.js`
/// (`clipboard:sync` from host, `clipboard:set` to host) with echo-loop protection.
@MainActor
public enum RemoteClipboard {
    /// Maximum text size pushed to the host OS clipboard (512 KB UTF-8).
    public nonisolated static let maxTextBytes = 512 * 1024

    public enum ClipboardError: Error, Equatable, LocalizedError {
        case emptyText
        case tooLarge(maxBytes: Int)

        public var errorDescription: String? {
            switch self {
            case .emptyText: "Clipboard is empty."
            case .tooLarge(let max): "Clipboard text exceeds the \(max / 1024) KB limit."
            }
        }
    }

    /// Parses a `clipboard:sync` event payload (`{ text, origin }`) from the host.
    public nonisolated static func parseSync(_ items: [Any]) -> String? {
        guard let dict = items.first as? [String: Any],
              let text = dict["text"] as? String else { return nil }
        return text
    }

    /// Pushes UTF-8 text to the remote host's OS clipboard (`clipboard:set`).
    public static func push(_ text: String, on connection: HostConnection) throws {
        guard !text.isEmpty else { throw ClipboardError.emptyText }
        guard text.utf8.count <= maxTextBytes else { throw ClipboardError.tooLarge(maxBytes: maxTextBytes) }
        try connection.send("clipboard:set", ["text": text])
    }
}

/// Pure echo-loop guard shared by app sessions and unit tests so text received from the host is never echoed back,
/// and text pushed from the phone does not re-trigger a local pasteboard write on the host's next poll.
public struct ClipboardSyncGate: Equatable, Sendable {
    public private(set) var lastSyncedText: String?

    public init(lastSyncedText: String? = nil) {
        self.lastSyncedText = lastSyncedText
    }

    /// Returns true if incoming host clipboard text is new and should be applied locally.
    public mutating func acceptFromHost(_ text: String) -> Bool {
        guard !text.isEmpty, text != lastSyncedText else { return false }
        lastSyncedText = text
        return true
    }

    /// Returns true if local clipboard text is new and should be pushed to the host.
    public mutating func shouldPushToHost(_ text: String) -> Bool {
        guard !text.isEmpty, text.utf8.count <= RemoteClipboard.maxTextBytes, text != lastSyncedText else {
            return false
        }
        lastSyncedText = text
        return true
    }

    public mutating func reset() {
        lastSyncedText = nil
    }
}
