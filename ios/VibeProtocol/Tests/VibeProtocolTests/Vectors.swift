import Foundation

/// Loads golden vectors straight from the repo (`shared/vectors/<set>/<name>.json`);
/// they are generated from the Node implementation by `shared/tools/gen-vectors.mjs`.
enum Vectors {
    /// <repo>/ios/VibeProtocol/Tests/VibeProtocolTests/Vectors.swift -> <repo>
    static let repoRoot: URL = {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { url.deleteLastPathComponent() }
        return url
    }()

    static func load<T: Decodable>(_ set: String, _ name: String, as type: T.Type = T.self) throws -> T {
        let url = repoRoot.appendingPathComponent("shared/vectors/\(set)/\(name).json")
        return try JSONDecoder().decode(T.self, from: Data(contentsOf: url))
    }
}

struct TailSealVectors: Decodable {
    struct Sealed: Decodable { let epk, iv, ct: String }
    struct Case: Decodable {
        let name, tail, ephPrivRaw, sharedHex, keyHex: String
        let sealed: Sealed
    }
    let info, hostX25519PrivRaw, hostX25519Pub, hostEd25519Pub, hostFp2: String
    let cases: [Case]
}

struct PairingCheckVectors: Decodable {
    struct Row: Decodable { let name, tail, ed, x, check: String }
    let label: String
    let rows: [Row]
}

struct CodecVectors: Decodable {
    struct Frame: Decodable { let name, v1Text, v2FrameHex: String }
    struct Fragments: Decodable {
        struct Env: Decodable { let event, argBytesHex: String }
        let maxBytes: Int
        let fragId: String
        let envelope: Env
        let framesHex: [String]
    }
    let frames: [Frame]
    let fragments: Fragments
}
