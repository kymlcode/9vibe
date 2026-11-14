# iOS app (`ios/App`): state as of 2026-11-15

Bundle id `cc.9vibe.ios`, display name 9Vibe, iOS 17+, iPhone and iPad, English and Simplified Chinese.
Layers: `VibeProtocol` (wire formats, sealing) -> `VibeTransport` (connection, admission, terminal) -> `ios/App` (SwiftUI, Keychain, profile storage, SwiftTerm view). Why the transport library was chosen and what its risks are: `transport-decision.md`.

## What exists
- **Pairing by one-time code** (typed, pasted, or scanned from the computer's QR; `docs/pairing-decision.md`): the code carries a 2-character fingerprint of the computer's keys, the app asks the backend where the computer is and **refuses unless the keys it returns match that fingerprint** (nothing is sent to anyone on a mismatch), pins both keys, then redeems the code on the first connection. Later logins re-resolve the address through the backend and require the pinned keys. Codes without a fingerprint (older hosts) are refused with an explanation.
- Computers list (also: add by typing address, key and optional host key; swipe to delete). Secrets (key TAIL) live in the Keychain (`AfterFirstUnlockThisDeviceOnly`), never in the profile file. Same key + address added twice updates the entry instead of duplicating it.
- Open a computer: connect, seal the tail to the pinned host key (or send it in clear if none is pinned, and the list says so), wait for the person at the computer to approve, then a SwiftTerm terminal. Multiple terminals (menu: switch / new / close).
- Staying connected: automatic reconnect with back-off (1, 2, 4, 8, 15 s) for lost/unreachable connections, never for a refused key. On returning to the foreground it probes the link with a real request and patches missed output (`catchUp`), or reconnects at once.
- Terminal safety: programs in the terminal cannot read or write the clipboard (OSC 52 ignored), and only http/https links open, only when tapped.

## How to build, test, run
```sh
# 1. XcodeGen builds the project from ios/App/project.yml (the .xcodeproj is committed, so this is only needed after editing project.yml)
git clone --depth 1 --branch 2.46.0 https://github.com/yonaskolb/XcodeGen.git /tmp/xg && swift build --package-path /tmp/xg -c release --product xcodegen
/tmp/xg/.build/release/xcodegen generate --spec ios/App/project.yml --project ios/App --project-root ios/App
# 2. Tests on a simulator (several runtimes are installed: pick an iOS 26.2 iPhone by id)
xcodebuild -scheme VibeApp -showdestinations -project ios/App/9Vibe.xcodeproj -skipPackagePluginValidation | grep "OS:26.2"
xcodebuild test -project ios/App/9Vibe.xcodeproj -scheme VibeApp -destination 'platform=iOS Simulator,id=<ID>' -skipPackagePluginValidation CODE_SIGNING_ALLOWED=NO
# 3. The app against a REAL host in a sandbox, with screenshots (Debug build; reads ios/App/Sources/DevLaunch.swift)
shared/tools/app-on-simulator.sh <ID> <path/to/9Vibe.app> <outDir> [en|zh-Hans]
```
- `-skipPackagePluginValidation` is needed on the command line only: SwiftTerm has a build-tool plugin (`SwiftTermBuildInfoPlugin`, runs a tool that reads the package's git tag/commit and writes a Swift file; read in full before allowing it).
- **SwiftTerm needs Apple's Metal Toolchain** (Xcode 26 ships it as a separate download): `xcodebuild -downloadComponent MetalToolchain` (about 690 MB; remove with `-deleteComponent`). Installed on this machine on 2026-11-14.
- Third-party versions are exact and recorded: `ios/App/9Vibe.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved` (SwiftTerm 1.20.0, socket.io-client-swift 16.1.1, Starscream 4.0.8, swift-argument-parser 1.8.2 which is SwiftTerm's own). Verified: a pin older than the newest release is kept by a clean resolve. XcodeGen keeps the file when regenerating. An app build also rewrites `ios/VibeTransport/Package.resolved` (adds SwiftTerm and argument-parser, changes the hash); building that package alone undoes the extra entries but not the hash, so `git checkout ios/VibeTransport/Package.resolved` before committing.

## Verified (with what was actually run)
Last full run 2026-11-15: **VibeProtocol 42, VibeTransport 71 (9 of them against a real host, 3 of those through the backend stand-in), app 58 unit tests (1 skipped by design) + 15 UI tests**, all green; the UI suite takes about 220 s. Everything below ran in the iOS 26.2 **simulator**, against a **real host process in a sandbox** (temp HOME, no tunnel, auto-deleted; the real home and the user's own 9remote were checked untouched after every run).
- Add-computer form, driven by a UI test that taps and types: disabled Add while empty, a bad address and a head-only key each give a message, the message is **visible above the keyboard** (compared by frame), a LAN address becomes plain http, the key is not shown anywhere in the list, delete returns to the empty state. Also in Simplified Chinese.
- **The real Keychain and the real profile file** (not the in-memory stores): add a computer, kill the app, relaunch, it is still there; Keychain round trip/update/remove, "this device only after first unlock", other services cannot read it.
- Connect: waiting-for-approval screen; the host's own API approves; a terminal opens; **typing on the on-screen keyboard runs on the Mac** (a file written by the typed command was read back); the accessory row (esc, ctrl, tab, arrows) is present; a typed command runs exactly once; terminal menu creates and switches terminals; landscape layout.
- Failures a person meets: wrong key -> explained, Retry is a real button; unreachable host -> explained within seconds; **the host's user disconnects the device -> the app reconnects by itself, asks again, and the terminal comes back**.
- CPU 0 % and about 225 MB resident with an idle open terminal (simulator, one sample of 10 s).
- **Pairing, end to end in the simulator against a real sandboxed host registered with the backend stand-in** (`shared/tools/backend-stub.mjs`, which runs the real backend validators; nothing leaves the machine, no tunnel): a person types the code the host minted, the app waits for approval, the host's own API approves, a terminal opens and a typed command ran on the host. Same flow at transport level: the first connection returns the long-term key (`device:keyIssued`), a second login without any code works, a wrong code tail is refused and **burns the code** (the right tail then fails too, and the backend forgot it).
- **The attack the fingerprint exists for**: a backend answering with its own keys, one mistyped fingerprint character, a code with no fingerprint, and an address the backend makes up (`http` to a public host) are each refused. In the UI test the host's pending-device list stays empty (nothing reached it) and no computer is saved. A later login whose keys differ from the pinned ones fails as "keys changed" without opening a connection and is not retried.
- Mutation / negative controls (pairing): skipping the fingerprint comparison, skipping the pin check, accepting `http` for any host, sending the tail to the backend, never clearing the spent code, not abandoning an attempt when the user leaves, and the `I`/`1` characters in the fingerprint alphabet each turn tests red (the last one first went undetected, which showed a missing test vector; added). Mutation / negative controls: breaking `catchUp` or the listen-before-join order turns tests red; putting the form's error message back below the fields makes the visibility test fail; a pin older than the newest release is honoured by a clean dependency resolve.

## Defects found by running or looking, and fixed
1. Terminal page: status-bar time and title invisible (dark on black). Fixed, re-checked in a screenshot.
2. Form: after a failed Add the error message was **behind the software keyboard**, so Add seemed to do nothing. Moved above the fields; `isHittable` could not see this (a negative control showed it said yes), so the test compares frames.
3. Form: iOS offered **"Save Password?"** (iCloud Keychain) when the form closed, because the key was a secure field next to other fields; accepting would sync a this-device-only secret to other devices. `.textContentType(.oneTimeCode)` did NOT stop it; the key field is now a plain field (visible while typed; pasting or scanning is the intended way in).
4. Reconnect: the "Reconnecting" state flashed off for an instant; foreground return did not probe the link when no terminal was open; host-name case made duplicates; dates lost sub-second precision on a round trip. All fixed with tests.
5. **UI-test typing took 4.65 s per key** (26 keys in 121 s). Cause, measured: the blinking caret is a never-ending animation, and XCUITest waits for the app to be idle after every key. Not a problem for people (CPU 0 %), so the product keeps the blinking caret; automated runs (`VIBE_DEV_EPHEMERAL`, Debug only) use a steady one: 0.03 s per key, a guard test fails if it comes back.
6. A command that appeared twice in an early screenshot was the script typing before the shell was ready (tty echo + shell echo), not a rendering bug; a command typed at the prompt appears once, on screen and on the host.

## NOT verified (do not assume these work)
- **A real iPhone or iPad.** The user is away from the Mac, so nothing ran on a device: not the Keychain on device, not the local-network permission prompt, not plain http to a real LAN address (only loopback), not the data-protection class on the profile file (the simulator cannot report it; the device-only test is skipped here), not performance or battery on real hardware.
- Real mobile networks: background suspension (the simulator does not suspend sockets like iOS does), Wi-Fi to cellular handover, half-open sockets, `wss` through a tunnel or relay, mainland China.
- Not yet looked at: iPad layout, Dynamic Type, VoiceOver, dark appearance of the non-terminal screens, the reconnecting banner on screen (the behaviour is tested, the banner was never screenshotted), the error screens other than wrong key and unreachable.
- Keyboard input beyond ASCII: IME (Chinese input), paste of long text, hardware keyboard shortcuts, selecting and copying terminal text, the accessory row's keys actually being pressed (it was only seen present).
- **Scanning a QR code.** The simulator has no camera, so only the no-camera notice was seen (screenshot); the real scanner (AVFoundation, the camera permission prompt) has never run. Typing or pasting the code is what was tested.
- **A real backend.** Pairing was tested against a local stand-in running the real validators, not against a deployed Worker. The app's default backend `https://9vibe.cc` does not exist yet (`docs/relay-notes.md`), so on a phone pairing fails with "Could not reach the pairing server" until it does. Debug builds take `VIBE_DEV_BACKEND`.
- Strength of the check: 10 bits (1 in 1024 for a blind substitute), and the web client still trusts the backend on first use. A pairing code is a one-time secret with one try: anyone who can read the screen while it is shown can use it.
- A first pairing that the computer accepted but whose reply the phone missed (connection dropped at that instant) leaves a spent code; the person adds the computer again with a new code.
- Release readiness: no app icon, no launch screen artwork, no privacy policy, no App Privacy answers, export compliance left to the account holder (`docs/release-signing.md`), Starscream/SwiftTerm privacy manifests not reviewed.

## Running the UI tests
```sh
# build once (Debug, simulator), then run against a sandboxed host; the host's address and key arrive as VIBE_* variables
node shared/tools/run-with-host.mjs --backend -- sh -c 'cd ios/App && \
  TEST_RUNNER_VIBE_BACKEND_URL="$VIBE_BACKEND_URL" \
  TEST_RUNNER_VIBE_HOST_URL="$VIBE_HOST_URL" TEST_RUNNER_VIBE_HEAD="$VIBE_HEAD" TEST_RUNNER_VIBE_TAIL="$VIBE_TAIL" \
  TEST_RUNNER_VIBE_HOST_X25519="$VIBE_HOST_X25519" TEST_RUNNER_VIBE_WORKDIR="$VIBE_WORKDIR" TEST_RUNNER_VIBE_SHOTS=/tmp/shots \
  xcodebuild test -project 9Vibe.xcodeproj -scheme VibeApp -destination "platform=iOS Simulator,id=<ID>" -skipPackagePluginValidation'
```
Screenshots land in `$VIBE_SHOTS`. `--backend` also starts the in-memory backend stand-in and turns the sandbox host's remote access on against it (still no tunnel); without it the pairing tests skip. Transport live tests: `node shared/tools/run-with-host.mjs --backend -- sh -c 'cd ios/VibeTransport && swift test'`. The Keychain tests need the build to be code-signed (omit `CODE_SIGNING_ALLOWED=NO`; a simulator build is signed ad hoc and that is enough). Several simulator runtimes are installed: always select a device by id.
