import CoreGraphics
import DesktopStreamCore
import Foundation

// desktop-stream --bounds x,y,w,h --codec hevc|h264 --bitrate N --scale 0..1 --fps N --credits N
// Commands come on stdin (Command.swift), messages go to stdout (HelperMessage in Wire.swift). It ends when stdin closes.

setvbuf(stderr, nil, _IONBF, 0)
signal(SIGPIPE, SIG_IGN)

func usage(_ why: String) -> Never {
    FileHandle.standardError.write(Data("desktop-stream: \(why)\n".utf8))
    exit(2)
}

func options(from arguments: [String]) -> Options {
    var values: [String: String] = [:]
    var i = 0
    while i + 1 < arguments.count {
        guard arguments[i].hasPrefix("--") else { usage("unexpected \(arguments[i])") }
        values[String(arguments[i].dropFirst(2))] = arguments[i + 1]
        i += 2
    }
    let numbers = (values["bounds"] ?? "").split(separator: ",").compactMap { Double($0) }
    guard numbers.count == 4, numbers[2] > 0, numbers[3] > 0 else { usage("--bounds x,y,w,h is required") }
    guard let codec = VideoCodec(name: values["codec"] ?? "hevc") else { usage("--codec hevc or h264") }
    func int(_ name: String, _ fallback: Int, _ range: ClosedRange<Int>) -> Int {
        min(max(values[name].flatMap(Int.init) ?? fallback, range.lowerBound), range.upperBound)
    }
    let scale = values["scale"].flatMap(Double.init) ?? 1
    return Options(bounds: CGRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3]), codec: codec,
                   bitrate: int("bitrate", 12_000_000, Command.bitrateRange),
                   scale: min(max(scale.isFinite ? scale : 1, Command.scaleRange.lowerBound), Command.scaleRange.upperBound),
                   fps: int("fps", 60, Command.fpsRange), credits: int("credits", 3, 1...64))
}

let output = OutputPipe()
let streamer = Streamer(options: options(from: Array(CommandLine.arguments.dropFirst())), output: output)

signal(SIGTERM, SIG_IGN)
let terminate = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
terminate.setEventHandler { streamer.stop() }
terminate.resume()

Thread.detachNewThread {
    var lines = LineBuffer()
    while true {
        let data = FileHandle.standardInput.availableData
        if data.isEmpty { break }
        for line in lines.append(data) { if let command = Command.parse(line) { streamer.handle(command) } }
    }
    streamer.stop()
}

Task {
    do { try await streamer.start() } catch {
        output.event(["event": "error", "code": (error as? StreamError)?.code ?? "capture", "message": "\(error)"])
        output.finish { exit(3) }
    }
}
dispatchMain()
