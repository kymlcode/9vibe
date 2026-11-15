import Foundation
import VibeProtocol

// Interop helper: exposes the Swift protocol code to scripts, so a real host can be asked to
// accept what the Swift side produced. Output is JSON on stdout, errors go to stderr.
//
//   vibe-protocol-cli seal <hostX25519PublicKeyB64(raw 32 bytes)> <tail> [hkdfInfo]
//   vibe-protocol-cli fp2  <ed25519PublicKeyB64(raw)> <x25519PublicKeyB64(raw)>
//   vibe-protocol-cli frame <event> <argJSON>     -> hex of the v2 frame carrying one JSON argument

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(2)
}

let args = Array(CommandLine.arguments.dropFirst())
guard let command = args.first else { fail("usage: vibe-protocol-cli seal|fp2|frame ...") }

switch command {
case "seal":
    guard args.count >= 3 else { fail("usage: seal <hostPubB64> <tail> [info]") }
    let info = args.count > 3 ? args[3] : TailSeal.defaultInfo
    guard let sealed = TailSeal.seal(tail: args[2], hostPublicKey: args[1], info: info) else { fail("cannot seal: bad key or empty tail") }
    let data = try JSONEncoder().encode(sealed)
    print(String(decoding: data, as: UTF8.self))
case "fp2":
    guard args.count == 3 else { fail("usage: fp2 <edPubB64> <xPubB64>") }
    print(HostFingerprint.fp2(ed25519PublicKey: args[1], x25519PublicKey: args[2]))
case "pairing-check":
    guard args.count == 4 else { fail("usage: pairing-check <tail> <edPubB64> <xPubB64>") }
    guard let c = HostFingerprint.pairingCheck(tail: args[1], ed25519PublicKey: args[2], x25519PublicKey: args[3]) else { fail("empty tail") }
    print(c)
case "frame":
    guard args.count == 3 else { fail("usage: frame <event> <argJSON>") }
    let arg = try JSONParser.parseForCLI(Data(args[2].utf8))
    print(Hex.encode(try Codec.encodeFrame(WireEnvelope(event: args[1], args: [arg]))))
default:
    fail("unknown command \(command)")
}
