import CryptoKit
import Foundation

/// Cross-platform (`iOS` + `macOS`) memory + disk avatar image cache keyed by URL.
/// Deduplicates in-flight fetches so Sidebar, TopBar, and Account views share one request and render instantaneously.
public actor AuthAvatarCache {
    public static let shared = AuthAvatarCache()

    private let session: URLSession
    private let diskDirectory: URL?
    private var memory: [String: Data] = [:]
    private var lruOrder: [String] = []
    private var inFlight: [String: Task<Data?, Never>] = [:]
    private let maxMemoryEntries = 64
    private let maxBytes = 1_048_576

    public init(session: URLSession = BackendClient.fastSession, diskDirectory: URL? = nil) {
        self.session = session
        if let diskDirectory {
            self.diskDirectory = diskDirectory
        } else {
            let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            self.diskDirectory = base?.appendingPathComponent("9Vibe/avatars", isDirectory: true)
        }
    }

    public func data(for urlString: String) async -> Data? {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else {
            return nil
        }

        if let hit = memory[trimmed] {
            touchLRU(trimmed)
            return hit
        }

        if let diskHit = readDisk(for: trimmed) {
            storeMemory(diskHit, for: trimmed)
            return diskHit
        }

        if let existingTask = inFlight[trimmed] {
            return await existingTask.value
        }

        let sessionRef = session
        let maxSize = maxBytes
        let task = Task<Data?, Never> {
            var req = URLRequest(url: url)
            req.timeoutInterval = 12
            req.cachePolicy = .returnCacheDataElseLoad
            req.setValue("image/png,image/jpeg,image/webp,image/gif,*/*;q=0.5", forHTTPHeaderField: "Accept")
            guard let (data, response) = try? await sessionRef.data(for: req),
                  let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  !data.isEmpty, data.count <= maxSize else {
                return nil
            }
            return data
        }
        inFlight[trimmed] = task
        let fetched = await task.value
        inFlight[trimmed] = nil

        if let fetched {
            storeMemory(fetched, for: trimmed)
            writeDisk(fetched, for: trimmed)
        }
        return fetched
    }

    public func clear() {
        memory.removeAll()
        lruOrder.removeAll()
        for t in inFlight.values { t.cancel() }
        inFlight.removeAll()
        if let dir = diskDirectory {
            try? FileManager.default.removeItem(at: dir)
        }
    }

    private func storeMemory(_ data: Data, for key: String) {
        memory[key] = data
        touchLRU(key)
        while lruOrder.count > maxMemoryEntries {
            let evicted = lruOrder.removeFirst()
            memory.removeValue(forKey: evicted)
        }
    }

    private func touchLRU(_ key: String) {
        if let idx = lruOrder.firstIndex(of: key) {
            lruOrder.remove(at: idx)
        }
        lruOrder.append(key)
    }

    private func diskFileURL(for key: String) -> URL? {
        guard let dir = diskDirectory else { return nil }
        let digest = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return dir.appendingPathComponent("\(digest).img")
    }

    private func readDisk(for key: String) -> Data? {
        guard let fileURL = diskFileURL(for: key),
              let data = try? Data(contentsOf: fileURL),
              !data.isEmpty, data.count <= maxBytes else {
            return nil
        }
        return data
    }

    private func writeDisk(_ data: Data, for key: String) {
        guard let dir = diskDirectory, let fileURL = diskFileURL(for: key) else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }
}
