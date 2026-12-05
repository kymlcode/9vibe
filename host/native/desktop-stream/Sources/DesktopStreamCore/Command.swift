import CoreGraphics
import Foundation

/// What a viewer wants to see.
public struct Request: Equatable, Sendable {
    /// The display's rectangle in the global desktop space, in points: how the host and this process name a display.
    public var bounds: CGRect
    public var codec: VideoCodec
    public var bitrate: Int
    /// Of the display's own pixels.
    public var scale: Double
    public var fps: Int
    public var credits: Int

    public init(bounds: CGRect, codec: VideoCodec, bitrate: Int, scale: Double, fps: Int, credits: Int) {
        (self.bounds, self.codec, self.bitrate, self.scale, self.fps, self.credits) = (bounds, codec, bitrate, scale, fps, credits)
    }
}

/// What the host says on stdin, one JSON object per line, each with the number of the `viewer` it is about.
/// A question has a number of its own in its place, and the answer comes back with it.
public enum Command: Equatable, Sendable {
    /// A new viewer. Everything about it comes back with its number.
    case open(Request)
    /// The viewer may receive this many more pictures.
    case credit(Int)
    /// The viewer lost the picture (or is new): the next one must stand on its own.
    case key
    /// New limits; a missing field keeps its value.
    case tune(bitrate: Int?, scale: Double?, fps: Int?)
    case close
    /// Is the program still there? Answered with the event `pong`.
    case ping
    /// What is at this place of the desktop? Answered with `hit`.
    case hit(CGPoint)
    /// Say where the person types (`typing`), now and whenever it changes, until told otherwise.
    case typing(Bool)
    /// Which windows are there? Answered with `windows`.
    case windows
    /// Bring this window of the list to the front. Answered with `shown`.
    case show(Int)
    /// Only this part of the display from now on, nil for all of it (roadmap 1.7).
    case region(Region?)

    public static let bitrateRange = 200_000...120_000_000
    public static let scaleRange = 0.2...1.0
    public static let fpsRange = 1...120

    public static func parse(_ line: String) -> (viewer: UInt32, command: Command)? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              let viewer = (object["viewer"] as? Int).flatMap(UInt32.init(exactly:)), viewer > 0,
              let command = command(object) else { return nil }
        return (viewer, command)
    }

    private static func command(_ object: [String: Any]) -> Command? {
        let bitrate = (object["bitrate"] as? Int).map { min(max($0, bitrateRange.lowerBound), bitrateRange.upperBound) }
        let scale = (object["scale"] as? Double).flatMap { $0.isFinite ? min(max($0, scaleRange.lowerBound), scaleRange.upperBound) : nil }
        let fps = (object["fps"] as? Int).map { min(max($0, fpsRange.lowerBound), fpsRange.upperBound) }
        switch object["op"] as? String {
        case "open":
            let numbers = (object["bounds"] as? String ?? "").split(separator: ",").compactMap { Double($0) }
            guard numbers.count == 4, numbers.allSatisfy(\.isFinite), numbers[2] > 0, numbers[3] > 0, let bitrate, let scale, let fps,
                  let codec = VideoCodec(name: object["codec"] as? String ?? ""),
                  let credits = object["credits"] as? Int, (1...64).contains(credits) else { return nil }
            return .open(Request(bounds: CGRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3]), codec: codec,
                                 bitrate: bitrate, scale: scale, fps: fps, credits: credits))
        case "credit":
            guard let n = object["n"] as? Int, (1...1000).contains(n) else { return nil }
            return .credit(n)
        case "key": return .key
        case "close": return .close
        case "ping": return .ping
        case "windows": return .windows
        case "show": return (object["window"] as? Int).map(Command.show)
        case "typing": return (object["on"] as? Bool).map(Command.typing)
        case "hit":
            guard let x = object["x"] as? Double, let y = object["y"] as? Double, abs(x) < 100_000, abs(y) < 100_000 else { return nil }
            return .hit(CGPoint(x: x, y: y))
        case "tune": return .tune(bitrate: bitrate, scale: scale, fps: fps)
        // Anything that is no part of the display is all of it.
        case "region": return .region((object["rect"] as? String).flatMap(Region.parse))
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
