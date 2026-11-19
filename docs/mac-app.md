# The Mac app (menu bar)

`mac/` is a native SwiftUI app for the computer side. It replaces `shared/tools/host-real.sh` and the terminal menu for everyday use:
it starts and stops the host, shows the pairing code and QR code, asks you to approve each new phone, lists and removes phones,
and shows whether Screen Recording and Accessibility (what remote desktop needs) are on. Why SwiftUI and not Tauri (what upstream
9remote ships): no Rust toolchain, nothing to build for a web UI, and the two macOS permissions are granted to **this app** when it
starts the host (the host is its child), not to Terminal or `node`. Windows and Linux are not covered; upstream's Tauri shell in
`desktop/` is untouched and is still the only route there (its host install step downloads an npm package named `9vibe` that does not exist: see `desktop/README.md`).

- `mac/MacCore`: the logic, as a Swift package with tests (`cd mac/MacCore && swift test`, 40 tests): finding Node (22.14 or newer) and the host folder, the host's environment, the preflight rules, the host's local API client, the port probe, the QR code, the child process.
- `mac/App`: the app (`project.yml` is the source of truth; regenerate with XcodeGen 2.46.0 like `ios/App`, see `docs/ios-app.md`). Menu bar item, a window with the same panel (menu bar icons can be hidden on a crowded or notch menu bar: open from the menu, by opening the app again, or with `--window`).
- Build: `xcodebuild -project mac/App/9VibeMac.xcodeproj -scheme NineVibeMac -configuration Debug -destination 'platform=macOS' -allowProvisioningUpdates build` (signed with the Apple Development certificate of team AQ63PRVMQC, so the permission grants stay with the app across rebuilds).

## What it does at start

1. If a 9Vibe host already answers on port 2308 (for example one started with `host-real.sh`), the app **attaches** to it and never stops or restarts it. Quitting the app leaves it running.
2. If the port is free, and Node 22.14+ and the host folder are found, and no `~/.9vibe/.env` or `host/.env` exists, it starts `node host/cli/index.js start` with the same environment `host-real.sh` fixes (`HostEnvironment`: relay tunnel, `VIBE9_BIND_HOST=127.0.0.1`, no integrations writes, no self-update, a few inherited variables removed) and stops it again when the app quits. The terminal daemon (the phone's open terminals) is a separate process and keeps running.
3. If **anything else** listens on 2308 it refuses and says so. This is a hard rule: the host's start path runs `kill -9` on whatever listens on 2308 (the port is hard-coded; `PORT` is ignored), and a busy listener whose queue is full counts as in use.

New phones: the app asks (Deny is the default button; nothing is approved by timing out) and shows the first 12 characters of the device id and the address, the same as the terminal menu. If both the terminal menu and the app run, either can answer.

## Where the host comes from (first version)

The app starts the host from a **source checkout** (`~/remotecoding/9vibe`, `~/9vibe`, `~/Developer/9vibe`, a folder you choose once, or a copy bundled in the app's Resources under `9vibe/`). It does not yet bundle Node or the host, so it is not an installable product for other people: packaging (host with production dependencies and Node inside the app, Developer ID signing, notarization) is the next step. No Mac App Store: the app starts Node, the host captures the screen and moves the mouse, none of which the sandbox allows.

## Verified (2026-11-20) and NOT verified

Verified: `swift test` in `mac/MacCore` (40 tests; 8 mutations of the safety rules each turned a test red: starting over a foreign listener, keeping `PORT`, binding all interfaces, treating any HTTP 200 as a host, decoding the permanent key, allowing auto-update, accepting an old Node, calling a busy port free); the app builds, is signed, runs as a menu bar app, **attached to a real running host without touching it** (same processes before and after, health still ok after quitting), read its state (phone listed, both permissions shown as the host reports them) and showed the panel in Chinese; the QR code scans back to the same text (CoreImage detector).

NOT verified: **the app starting the host itself** (needs port 2308 free; the real host was running, and starting a second CLI there would have killed it: that happened once during this work, see the memory note), the start/stop of a real child in the app (only against a stand-in script in the tests), the permission prompts when the app is the one running the host and whether macOS attributes the child's capture and input to the app as expected, making a pairing code (the button makes a real one-time key on the live backend: not pressed), the approval dialog with a real phone, launch at login, the menu bar icon itself (hidden on this Mac's crowded menu bar), a build for another Mac, signing for distribution, notarization, an installable package, Intel Macs, macOS older than 26.
