import Foundation

/// What the host says on stdin, one JSON object per line.
public enum Command: Equatable, Sendable {
    /// The viewer may receive this many more pictures.
    case credit(Int)
    /// The viewer lost the picture (or is new): the next one must stand on its own.
    case key
    /// New limits; a missing field keeps its value.
    case tune(bitrate: Int?, scale: Double?, fps: Int?)
    case stop

    public static let bitrateRange = 200_000...120_000_000
    public static let scaleRange = 0.2...1.0
    public static let fpsRange = 1...120

    public static func parse(_ line: String) -> Command? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              let op = object["op"] as? String else { return nil }
        switch op {
        case "credit":
            guard let n = object["n"] as? Int, (1...1000).contains(n) else { return nil }
            return .credit(n)
        case "key": return .key
        case "stop": return .stop
        case "tune":
            return .tune(bitrate: (object["bitrate"] as? Int).map { min(max($0, bitrateRange.lowerBound), bitrateRange.upperBound) },
                         scale: (object["scale"] as? Double).flatMap { $0.isFinite ? min(max($0, scaleRange.lowerBound), scaleRange.upperBound) : nil },
                         fps: (object["fps"] as? Int).map { min(max($0, fpsRange.lowerBound), fpsRange.upperBound) })
        default: return nil
        }
    }
}

/// Splits stdin into lines; what comes after the last line break waits for the next read.
public struct LineBuffer {
    private var rest = Data()
    public static let maxLine = 64 * 1024
    public init() {}

    public mutating func append(_ data: Data) -> [String] {
        rest.append(data)
        var lines: [String] = []
        while let i = rest.firstIndex(of: 0x0A) {
            lines.append(String(decoding: rest[rest.startIndex..<i], as: UTF8.self))
            rest = Data(rest[rest.index(after: i)...])
        }
        if rest.count > Self.maxLine { rest.removeAll() }
        return lines
    }
}
