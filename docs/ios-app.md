# iOS app (`ios/App`): state as of 2026-11-14

Bundle id `cc.9vibe.ios`, display name 9Vibe, iOS 17+, iPhone and iPad, English and Simplified Chinese.
Layers: `VibeProtocol` (wire formats, sealing) -> `VibeTransport` (connection, admission, terminal) -> `ios/App` (SwiftUI, Keychain, profile storage, SwiftTerm view). Why the transport library was chosen and what its risks are: `transport-decision.md`.

## What exists
- Computers list (add by typing address, key and optional host key; swipe to delete). Secrets (key TAIL) live in the Keychain (`AfterFirstUnlockThisDeviceOnly`), never in the profile file. Same key + address added twice updates the entry instead of duplicating it.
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
- 37 VibeProtocol tests (macOS), 56 VibeTransport tests (macOS; 6 are live-host tests that skip without a host), 6 live-host tests against a sandboxed real host (macOS and iOS simulator), 43 app tests on an iOS 26.2 simulator (1 skipped by design). Mutation checks: breaking `catchUp` or the listen-before-join order turns the matching test red.
- The app, run on the simulator against a real host: waiting-for-approval screen, approval through the host's own API, then a real terminal that executed a typed command on the Mac and showed its output (`APP_E2E_42`, `Darwin`). Screenshots were looked at in English and Simplified Chinese (list, waiting, terminal).
- A defect found by looking: the terminal page's status-bar time and title were invisible (dark text on the black terminal). Fixed with a dark navigation-bar style and re-checked in a new screenshot.

## NOT verified (do not assume these work)
- **A real iPhone or iPad.** Nothing here ran on a device: no Keychain on device, no local-network permission prompt, no plain-http connection to a LAN address (only loopback was exercised), no data-protection class on the profile file (the simulator cannot report it; the device-only test exists but was skipped).
- Screens never seen: add-computer form, list with entries, every error state, the reconnecting banner, the terminal menu, landscape, iPad layout, dark mode of the non-terminal screens, Dynamic Type, VoiceOver.
- Typing by hand: the soft keyboard and SwiftTerm's accessory row (Esc, Ctrl, Tab, arrows) were not exercised; the only input so far was a scripted command. The scripted command appears twice on screen (typed before the shell printed its prompt, probably echoed twice); not confirmed.
- Real mobile networks: background suspension, Wi-Fi to cellular, half-open sockets, `wss` through a tunnel or relay, mainland China.
- First pairing by one-time code or QR (needs the backend's `temp-key` endpoints and a camera screen); today a computer is added by typing its full key.
- Release readiness: no app icon, no launch screen artwork, no privacy policy, no App Privacy answers, the export-compliance question is left for the account holder (`docs/release-signing.md`), Starscream/SwiftTerm privacy manifests not reviewed.
