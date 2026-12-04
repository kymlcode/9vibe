import DesktopStreamCore
import Foundation

// One process captures the screens of this computer for every viewer. Commands come on stdin (Command.swift), messages go to
// stdout (HelperMessage in Wire.swift). It ends when stdin closes.
//
// One for all, because macOS takes 2 to 4 s to end a capture, refuses one that another process of the same program starts
// meanwhile, and ends the captures of all of them when one process goes away (measured on 26.6, docs/host-real.md).

setvbuf(stderr, nil, _IONBF, 0)
signal(SIGPIPE, SIG_IGN)

let hub = Hub(output: OutputPipe())

signal(SIGTERM, SIG_IGN)
let terminate = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
terminate.setEventHandler { hub.stop() }
terminate.resume()

Thread.detachNewThread {
    var lines = LineBuffer()
    var isOpen = true
    while isOpen {
        // This thread lives as long as the process, and nothing else would free what reading and parsing leave behind.
        autoreleasepool {
            let data = FileHandle.standardInput.availableData
            isOpen = !data.isEmpty
            for line in lines.append(data) { if let (viewer, command) = Command.parse(line) { hub.handle(command, for: viewer) } }
        }
    }
    hub.stop()
}
dispatchMain()
