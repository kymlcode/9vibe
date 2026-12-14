# Android app

The native Android client (Kotlin, Jetpack Compose), the fourth implementation of the protocol after the host, the web client and the iOS/Mac apps. Nothing of the Swift code is reused; what is shared is the host (unchanged), `shared/protocol.md` and the golden vectors in `shared/vectors/9vibe/`, which the Android tests read directly so that every implementation computes the same.

Decided by the owner on 2026-12-14 (`roadmap.md`, section 安卓端): start now; the first version has pairing, remote desktop (video and the direct connection) and the terminal; conversation and files come after. The owner has a real Android phone for what an emulator cannot show (5G hole punching, hardware decoding).

## Layout

`android/` is one Gradle build (wrapper in the folder; JDK = Android Studio's bundled JBR 21). Toolchain, pinned: Gradle 9.9.3 (distribution checksum pinned), Android Gradle Plugin 9.5.3 (Kotlin built in; only the Compose compiler plugin is applied), Kotlin 2.5.0, Compose BOM 2026.12.00, compile SDK 37.2, min SDK 26, target SDK 36. These follow what the terminal view `org.connectbot:termlib` is built with (it needs compile SDK 37; the Compose BOM needs 37.1 or later). The installed Android Studio (2024.3) is too old to open an AGP 9 project: build from the command line.

| Module | What | Depends on |
|---|---|---|
| `protocol` | Pure Kotlin/JVM: session key, pairing code, pairing check and fingerprint, tail sealing. No network. | BouncyCastle |
| `transport` | Kotlin/JVM: backend `/api/connect`, Socket.IO connection, admission, pairing flow, terminal session. Testable on the Mac against a sandboxed host. | `protocol`, socket.io-client-java |
| `direct` | Android library: the WebRTC part of the direct connection (`WebRTCLink`, the library's data channels, factories). Everything that can be tested on the JVM is in `transport` instead. | `transport`, `io.getstream:stream-webrtc-android` |
| `app` | The Android app (`cc.ninevibe.android`, Jetpack Compose): computers list, pairing (typed code or QR), connection with back-off, terminals, remote desktop. | `transport`, `direct`, termlib, zxing-android-embedded |

### App structure

- `store/`: `Computer` (what iOS's `HostProfile` holds: id, name, address, key HEAD, pinned X25519 and Ed25519 keys, backend, the one-time code until it is redeemed) in `files/computers.json`, replaced whole on every change. The TAIL is in `KeystoreSecrets`: AES-256-GCM under a key that lives in the Android Keystore (the account name is the associated data), the sealed bytes in private preferences. Backup and device transfer are off for the whole app. `DeviceId`: a random UUID, kept for the life of the install (the host remembers its approval by it).
- `model/AppModel`: pairing (`PairingFlow.pair`; the same HEAD reuses the entry and keeps its name), rename, remove. The backend is `https://9vibe.cc`; a debug build can point it elsewhere (a field on the pairing screen), a release build cannot.
- `model/ComputerSession`: one computer on screen, the port of the iOS `HostSession` without the parts v1 does not have (direct connection, workspaces, conversations, cached address). Connect = resolve by HEAD, refuse unless the backend names exactly the pinned keys, dial with a fresh seal; 8 s without a word from the computer closes the dial, 180 s for the person to allow it. A drop retries after 0.05, 0.35, 1, 2.5, 5 and 10 s (the iOS steps), then offers Retry; a refusal or a missing key never retries by itself, and the ones only a new pairing fixes offer "Pair again". The code's tail is replaced by the long-term key the moment the computer hands it over (on the wire thread, before anything else). Terminals: the host's list without companion sessions; one is created if there is none; `sessionsChanged`, `sessionClosed` and `session-renamed` refresh it. Only the terminal on screen is joined; switching tabs detaches the other (its shell keeps running).
- `term/TerminalController`: the termlib emulator of one terminal, kept across reconnects. `onReset` writes `ESC c ESC[3J` (termlib keeps scrollback through a plain reset); the join waits for the view's first size (at most 400 ms) so the replay is drawn at the width it is shown at. Answers the emulator gives to queries inside the replayed scrollback are dropped (a flag set by a main-thread post before the parse and cleared by one after it, since the emulator posts its answers to the main thread during the parse). The host already strips those queries from the replay (`host/features/terminal/terminalReplaySanitizer.js`), so this is a second layer.
- `ui/`: computers, pairing, one computer (status card or terminals with tabs, plus a row with Esc, a sticky Ctrl that also applies to the next keyboard key through termlib's `ModifierManager`, Tab, arrows and Paste; the arrows go through the emulator so they follow the program's cursor-key mode). Strings in English and Simplified Chinese (`values-zh-rCN`); the other languages of the iOS app are not done.
- Network: cleartext only to `localhost` and `127.0.0.1` (sandbox tests through `adb reverse`); everything else is https (and `BackendClient` already refuses http for non-local addresses).

BouncyCastle's lightweight API is used for X25519, Ed25519, HKDF and AES-GCM instead of the platform providers: the same code then runs in the JVM tests and on every Android version (the platform has X25519 and Ed25519 only from API 33).

The RTC codec of protocol section 2 is not ported: the iOS app does not use that carrier either (it uses Socket.IO over the relay and over the direct link).

## Stages

| Stage | Content | Done when |
|---|---|---|
| A1 | `protocol` | Its tests pass on all rows of `apikeys.json`, `pairing.json`, `pairingcheck.json`, `tailseal.json` |
| A2 | `transport` | Pairing, reconnect with the stored key and a terminal round trip work against a sandboxed host (`run-with-host.mjs --backend`) |
| A3 | App: pairing (typed code and QR), computers, terminal | Works on an emulator against a sandboxed host, then on the owner's phone against the owner's Mac |
| A4 | Remote desktop: image tiles, then hardware video (MediaCodec, HEVC and H.264), zoom crop of 1.7, input | Picture and input on the phone; the same numbers as the iPhone's data panel |
| A5 | Direct connection: WebRTC DataChannels, answer signature check, hole punching | Same Wi-Fi without the relay; 5G direct where the iPhone gets it |
| A6 | Owner's phone, Wi-Fi and 5G | Measured like the iPhone rounds in `roadmap.md` |
| A7 | Home and workspaces: hub (grid and list), several computers, canvas layouts (stacked, main and stack, grid, windows), notes, tabs, host-side workspace sync | Same screens and gestures as the iPhone app |
| A8 | Conversation: a Kotlin port of `VibeConversation` (all engines, model picker and favourites, rewind, paging, attachments), usage and quota sheets, global session search, transcript viewer | Same as the iPhone app against the same host |
| A9 | Files (browse, edit, pictures) and Git (status, commit, PR) | Same as the iPhone app |
| A10 | Remote browser and dev-server ports | Same as the iPhone app |
| A11 | Account (email code, Google, GitHub; Apple through its web sign-in), end-to-end encrypted cloud sync, cloud connect | Signing in on Android and iPhone shows the same computers and workspaces |
| A12 | Look and settings: welcome animation, app and terminal themes and gallery, terminal settings, 24 languages, task alerts, clipboard sync, foldable phones (the iPhone Duo layouts) | Screenshots side by side with the iPhone app |
| A13 | Release: licence screen, release signing, distribution | Installable by people other than the owner |

**Parity (owner, 2026-12-14):** after the phone test the owner asked for every feature of the iPhone app, the same on Android. A7 to A13 cover it. Same features, layout, colours, icons and wording; the parts the system owns (back gesture, share sheet, keyboard, permission prompts, notifications) behave as Android does. Features added to the iPhone app from now on need an Android counterpart too. Scale: the iPhone app and its packages are about 56,000 lines of Swift; the Android code is about 2,800 lines of Kotlin today.

How the app is distributed (APK, Google Play, other stores) is decided later.

## Commands

```sh
cd android
export JAVA_HOME="/Applications/Android Studio.app/Contents/jbr/Contents/Home"
./gradlew :protocol:test :transport:test :app:testDebugUnitTest   # offline; the live tests skip
./gradlew :app:assembleDebug                    # app/build/outputs/apk/debug/app-debug.apk

# transport against a real sandboxed host and the backend stand-in (from the repo root)
node shared/tools/run-with-host.mjs --backend -- sh -c 'cd android && ./gradlew :transport:test'
```

## Log

### 2026-12-14 — A5: the direct connection (code complete; WebRTC and hole punching not run on a phone)

Port of `ios/VibeDirect` and `DirectRoute`, same behaviour; the iOS names are kept where there is a counterpart.

- `protocol`: `DirectAnswer` (the signed text `"9vibe-direct-v1\n" + hex(sha256(offer)) + "\n" + answer` and the Ed25519 check against the pinned key; BouncyCastle, as the rest of the module).
- `transport` (JVM, all tested): `DirectRoute` (when to try, 5 / 15 / 60 / 900 s pauses, `DirectLinkUnlikely` counts as three failures, 30 s makes a link a good one, 0.7 s settle after a network change, a replaced connection stays while the desktop still uses it), `DirectPath.between`, `HostServerInfo` (`caps.direct`, `caps.punch`, kept as `HostConnection.lastServerInfo`), `PunchingLink` (ordinary first; punch only after `notOpened` on a hard network with `caps.punch`; two rounds; `hard NAT` and `not met` end the tries), `HolePunch` (21-byte packets, 256 connected UDP channels, 0.5 s rounds, 6 s), `PunchedPath` (loopback door for the library, `RecordCounter` of DTLS record numbers, late punch packets never reach the library), `PublicAddresses` (STUN candidates, "hard" = one own port seen with several public ports), `LocalBridge` + `ByteStream` (loopback listener on 127.0.0.1, only a request with the secret header `x-9vibe-direct` gets through and the header is removed, 5 s for the whole head, 16 KB head, 4 connections), `ChannelStream` (held until open, 16 KB messages, pause above 1 MB buffered, resume below 256 KB), `DirectIds`.
- `direct`: `WebRTCLink` (offer over the relay, `direct:ice` both ways, signature check, reliable ordered data channels labelled `stream`, `direct:stats` every 10 s for a punched link, `direct:close`), `RtcChannel`, `RtcLibrary` (an ordinary factory and a loopback-only one for a punched pair), `DirectLinks`.
- `app`: `DirectSupport` (links and a `NetworkCallback` that tells of a change of way out: network, interface, gateways), `ComputerSession` (a `DirectRoute`, `desktopConnection`, wanted while the desktop is on screen and the computer has a pinned Ed25519 key, a backend and no pending code), `RemoteDesktopModel` (`connectionChanged`, `directPath`, wants the direct connection between `start` and `pause`), the stats line says "Direct, same network" / "Direct, over the internet" / "Through the relay" (`StreamStats.direct`, shown only while the stream runs on the connection the route names).

Library: `io.getstream:stream-webrtc-android` 1.3.10 (Maven Central, 2025-09-11; the wrapper is Apache-2.0 by its POM; the libwebrtc inside is BSD-3-Clause, `docs/legal.md` section 4). Chosen because it is a maintained prebuilt libwebrtc for Android on Maven Central (last release 1.3.10, 2025-09); its Java API (`PeerConnectionFactory.Options`, `RTCConfiguration.iceUnwritableTimeMs`, `getStats`) has what the iOS code uses. It adds about 44 MB of native code to the debug APK (four ABIs): 34 MB to 78 MB.

Verified (2026-12-14):
- `./gradlew :protocol:test :transport:test :direct:testDebugUnitTest :app:testDebugUnitTest :app:assembleDebug` (after the review fixes below): protocol 15, transport 198 (10 live skipped), app 21, 0 failures. New: `DirectAnswerTest` 4 (the fixed example of `host/test/directLink.test.mjs` verifies; any change breaks it), `DirectRouteTest` 17 (the iOS `DirectRouteTests`, plus network change resets the waiting), `DirectTypesTest` 6 (same-network table of iOS, `serverInfo`, `RecordCounter` with the iOS sequences, `PublicAddresses`), `HolePunchTest` 7 (bytes of the host's hello, 20 sockets each from its own port, the heard one is kept, give up, cancel, no resolver, the loopback pair both ways, lost-packet count through the pair), `LocalBridgeTest` 7, `ChannelStreamTest` 5, `PunchingLinkTest` 9 (iOS `PunchingLinkTests`, the `direct:punch` request and meeting against a scripted host and a UDP socket, refusals, a caller cancelled after the pair met or while the new link opens closes that link), `LibraryGateTest` 7.
- Mutations that the tests catch: the token not compared; the signature check returning true; punch tried on a network that is not hard; the record counter never starting again; the network change not resetting the failures.
- `node shared/tools/run-with-host.mjs --port 2398 --backend -- sh -c 'cd android && ./gradlew :transport:test --rerun-tasks'`: `LiveBridgeTest` 2 of 2 and `LiveHostTest` 8 of 8 against the real host: socket.io-client-java connects through the `LocalBridge` with the secret header (plain TCP to the host stands in for a data channel), the host asks its user, admits the device, `serverInfo` says `caps.direct`, a terminal is created and listed over it; a client without the secret never opens a stream. Sandbox report clean (real home unchanged, port free).

Review fixes (2026-12-14, same day; JVM tests where the code is JVM; the rest compiled only):
- Relay drop no longer ends the direct link: `ComputerScreen` keeps the desktop up while the relay reconnects (phase Connecting, or Failed with the back-off running) if the direct connection is admitted (`ComputerSession.directLive`, set from `DirectRoute.onChange`) or a picture is on screen (`RemoteDesktopModel.hasCachedFrame`), as `HomeHubView` does; `DesktopScreen` gets the real `connected` (`hasDesktopConnection` = relay connected or direct admitted), so `pause()` and `wantDirect(false)` are not called by a relay blip. Not run on a phone; no UI test.
- `WebRTCLink`: every call into the library (`createDataChannel`, `createOffer`, `setLocal/RemoteDescription`, `addIceCandidate`, `getStats`) and the disposal run one after another on the link's single queue through `LibraryGate` (transport, JVM, `LibraryGateTest` 7); a call that comes after the gate closed is not made; `newStream` (the bridge's pipe) returns null once closed. `close()` fails every wait that is open (`offer`, `setLocal`, `setRemote`, `getStats`, the answer of the computer, and `untilOpen` started after the close) with `Closed`, so `open()` never hangs. The disposal waits for the call that is running; native behaviour itself is not run.
- `RemoteDesktopModel.start` (so `connectionChanged` and the watchdog) does not move to another connection while `RemoteDesktopSession.mustStayOnConnection` (busy, streaming, bound connection admitted); the 2.5 s watchdog now also calls `start` when the stream is not on the current connection (`needsStart`), which moves it once the drag is over (`RemoteDesktopSessionTest` has the property; the model itself has no JVM test).
- `PunchingLink.openPunched`: a link made by `meet` is closed when the caller is cancelled afterwards, when the link was closed meanwhile, or when its `open()` fails or is cancelled (two tests).

Not verified:
- Nothing of `direct` (the WebRTC part) has run: not on a phone, not on an emulator, not against a host. The library's offer, ICE, data channel and `getStats` calls were checked only by compiling against its API (1.3.10 sources). The first run on the phone is the first run.
- Hole punching on Android is not run at all (no 5G, no phone). It is built as on iOS: the device opens 256 connected UDP channels (NIO instead of BSD sockets), `PunchedPath` is a loopback pair with the library, the link uses a factory that ignores every network adapter but loopback (`networkIgnoreMask` and `disableNetworkMonitor` of `PeerConnectionFactory.Options`, the counterpart of the iOS `ignore...NetworkAdapter` options). That the Android build of libwebrtc then really enumerates the loopback interface and sends from it is an assumption; if it does not, the punched link fails with `not opened` and the relay carries on (as for any failed attempt), but 5G direct would not work.
- The chosen path (`getStats` selected pair) is read as on iOS; when the statistics give no pair the line says "Through the relay" although a direct connection is up (as on iOS).
- The "Direct" line, the switch of the screen between relay and direct, and the retirement of the replaced connection have no UI test; the route itself is tested with scripted links.
- The network watcher (`ConnectivityManager.registerDefaultNetworkCallback`) tells `DirectRoute.networkChanged`; its route string differs from iOS's `NWPath` one (network handle, interface, gateways).
- Android's default audio module is created with the factory (the library needs one); it is never started, so no microphone permission is asked, but this was not checked on a device.

### 2026-12-14 — A4: remote desktop (code complete, not run yet)

Done:
- `transport`: `RemoteDesktopSession` (port of the iOS session: start/stop, tile and video acks, video-key pacing, input queue, owed releases, `input:rejected`, monitors, quality, `click-withheld`, `typing-place`/`typing-watch`, `desktop-windows`/`desktop-show`), `DesktopFrames` (tiles-bin-v2, video-bin-v1, `TileImageGuard`, stats), `DesktopInput` (touch policy, taps, long-press drag, two-finger gesture, trackpad scroll and momentum, pointer acceleration, modifier latch, refused shortcuts), `DesktopZoom`.
- `app/desktop`: `DesktopScreen` laid out after the iPhone's `RemoteDesktopView` (top bar with pointer mode, clarity, more, maximise, keyboard; touchpad and direct modes; pinch zoom; momentum scroll; key row; landscape rail; maximised mode with draggable restore button; notices, accessibility banner, image-mode hint, stats readout; clarity / more / windows sheets; auto zoom for withheld clicks and typing). `LandscapeKeyboard` + `PinyinIme` (port of `LandscapeDesktopKeyboardView` and `PinyinIMEEngine`). `DesktopVideoPlayer` (MediaCodec, HEVC with a hardware decoder, H.264), `TileCanvas` (capped at 8 MP, 16 queued batches). Settings use the iPhone's keys.
- One reviewer pass; fixed: tile canvas size cap and queue cap (OOM / 100 MB draw limit), button left down when a drag gesture was cancelled, surface released while the decoder drew into it, unbounded video queue, unanswered video pictures (1.5 s sweep), long press with a still finger, stray video-key after video-stopped.

Verified: `./gradlew :transport:test :app:testDebugUnitTest :app:assembleDebug` green (transport 137 tests, 8 live skipped; PinyinIme 13).

Not verified: nothing of A4 has run on a phone or against a host; no picture seen. Owner decided to test everything together after all stages.

Not done (later): video region / zoom crop (1.7) is not sent; switching computer inside the desktop (with A7); 20 s grace when the screen is hidden; typing-follow fallback to the last click; the "Direct" path line in stats (A5); `connected` of `DesktopScreen` is now real (relay connected or direct admitted).

### 2026-12-14 — A3: the app (pairing, computers, terminal)

What was built: the `app` module above; the toolchain moved from Gradle 8.11.1 / AGP 8 to the versions above (protocol and transport unchanged apart from two warnings: results of `runCatching` that were ignored, now `try`/`catch`; `okhttp` is now part of the transport module's API since `BackendClient` takes an `OkHttpClient`; socket.io-client's own copy of `org.json` is no longer bundled, Android has it). The sandbox tool now sends the host's heartbeat every 2 minutes like the CLI does (`shared/tools/lib/sandbox.mjs`): without it the backend called the sandbox host offline 5 minutes after the start, which the first emulator run hit.

Third-party: terminal view `org.connectbot:termlib` 0.3.15 (Apache-2.0, libvterm inside); QR scanner `zxing-android-embedded` 4.3.0 (Apache-2.0). Termux's terminal libraries were rejected for their unclear licence (`docs/legal.md` section 4, which lists every bundled library).

Verified (2026-12-14):
- `./gradlew :protocol:test :transport:test :app:testDebugUnitTest`: protocol 11, transport 68 (8 live skipped), app 8 (`ComputerStoreTest` 4, `FailureTest` 4), 0 failures.
- `JAVA_HOME=… node shared/tools/run-with-host.mjs --port 2398 --backend -- sh -c 'cd android && ./gradlew :transport:test --rerun-tasks'`: 68 tests, 0 failures, LiveHostTest 8 of 8; sandbox report clean.
- `./gradlew :app:assembleDebug`: builds (debug APK about 34 MB, four ABIs of termlib's native library).
- On the Android 16 emulator (Pixel 8 Pro image, arm64), against a sandboxed host and backend (`run-with-host.mjs --backend`, ports passed in with `adb reverse`), driven through the device panel:
  - pairing with a one-time code minted by the host (`POST /api/key/one-time`, what its own screen does): the host asked for approval, the approval (through `api/device/approve`) admitted the phone, a terminal was created and showed the shell prompt;
  - typing reached the shell (`echo` came back); `stty size` gave 59 × 67, so the view's size reached the PTY; Ctrl (on-screen, then a keyboard letter) sent ^C and stopped a `sleep`; ↑ recalled the last command;
  - leaving and opening the computer again: no new approval, the scrollback replayed once (no duplicated lines), live output after it fine;
  - a second terminal: tab row appears, each tab replays its own scrollback when chosen, closing one asks first and removes it on the host;
  - a dropped link (`adb reconnect`): "Cannot reach the computer · Reconnecting…", then Retry when the steps ran out with the ports still gone, then a working terminal after Retry; with the ports back during the steps it reconnected by itself;
  - the app killed and started again: the computer is still listed, the stored entry no longer holds the one-time code, the preferences hold only the sealed key, and the connection is admitted without asking;
  - a new sandbox host (new keys) under the same HEAD and backend address: "The computer's keys have changed. For your safety nothing was sent", no automatic retry; pairing again replaced the one entry (name kept);
  - Chinese (`cmd locale set-app-locales … zh-CN`) and dark mode render; a well-formed unknown code gives the "wrong or used" message.
- Review (one pass, reviewer agent) found no break of the security or lifecycle criteria; fixed after it: coming back to the foreground now probes the link with `getSessions` (1.2 s, as iOS) and treats no answer as a drop, and retries a "nobody allowed it in time" failure too (before, a link that died while the phone slept looked connected until the socket library noticed); backing out of the pairing screen while the key was being written could leave a re-paired computer with the code's tail but no code (the write and the entry update are now finished regardless); the code field is a password field to the keyboard so it does not learn the code; a terminal closed while on screen (`exit`) could hand a key to the closed emulator and crash (the emulator now closes a moment after the controller); the keyboard padding counted the navigation bar twice; the pairing screen could stay disabled after the activity was recreated; packaging no longer drops licence files; the licence table gained the missing entries. Not fixed: no automated test of `ComputerSession`'s lifecycle or of `TerminalController` (the connection is built with the real socket wire, nothing to inject yet); the emulator run is the only check of criterion "no stale callback, back-off stops, code cleared". The Retry button shows "Connecting" instead of keeping the failure card steady as iOS does.
- After the fixes, on the emulator: `exit` in a terminal on screen closes its tab without a crash (no `FATAL` in logcat); switching to another app and back, typing still reaches the shell.
- A build with the replay-answer gate disabled leaked nothing either (shell prompt and `cat -v` both clean after a replay that contained `ESC[6n`), because the host strips the query from the replay; the gate is kept as a second layer and is untested in practice.

Not verified:
- The soft keyboard: the device tool replaces the input method with its own invisible one, and the emulator has a hardware keyboard, so neither the on-screen keyboard nor the layout above it (`imePadding`) was seen. The IME's own suggestions/auto-correct in the terminal are not checked either.
- QR scanning (no camera picture in the emulator) and the camera permission prompt.
- (Superseded the same day, see below.) Anything over the real relay, a tunnel or the real backend; a real phone; the owner's Mac.

Owner's phone (2026-12-14): the debug APK (`app-debug.apk`, built from `4eb2843`, sent as a file) installed on the owner's Android phone and run against the owner's Mac through the real backend and relay; the owner reported it worked with no problems. The owner did not list which of the suggested checks (QR scan, soft keyboard, extra keys, minutes in the background, Wi-Fi and 5G) were done, so those stay unconfirmed one by one.
- Background behaviour over minutes or with the screen off (whether Android keeps the socket, the probe on return finding a dead link, catch-up of missed output); only a short switch to another app was tried.
- Paste, Esc, Tab and the left/right arrows were not pressed in the run; the other languages of the iOS app; tablets and landscape.
- No in-app licence notices yet (needed before the APK goes to anyone else).

### 2026-12-14 — A1 and A2: protocol and transport

What was built:
- `protocol`: `ApiKey` (parse, folding case and spaces like iOS; masked form), `PairingInput` (port of the Swift/web parser, `?k=` links included), `TailSeal` (X25519 → HKDF-SHA256 → AES-256-GCM, info `9vibe-tail-seal-v1`), `HostFingerprint` (`fp2` and the keyed pairing check).
- `transport`: `BackendClient` (`/api/connect` by temp key or by HEAD; only https addresses, http only for local ones), `PairingFlow` (pair, verify, confirm pinned keys), `HostEndpoint` (relay HEAD header only for the backend's own origin), `Credentials` (fresh seal per attempt), `SocketIoWire` (socket.io-client-java, WebSocket only, no reconnection of its own), `HostConnection` (admission needs `device:approved` and `terminal:ready`, refusal reasons, `keyIssued`, requests with acks and timeouts), `OutputSequencer` (exact port), `TerminalSession` (create, attach, join with replay, input, resize, `peekSeq`, catch-up, gap requests, destroy).
- The client sends `Origin: ws(s)://host:port`, what the iOS socket library sends (`shared/protocol.md` 11c2). Without an Origin, a loopback client that presents the host's own key is taken for the host's local workspace (`host/transport/server.js`, `originOk`) and admitted without asking; the first live run showed it (the approval tests failed because nobody was asked). An `http://` Origin would be no better: on port 2308 it is one of the host's own UI origins. A phone never reaches the host on loopback (the relay sets `cf-connecting-ip`), so this matters for tests on the Mac and for `adb reverse`.
- Review (one pass, reviewer agent) found, and these were fixed: after a failed `open()` the state never became closed and close listeners were not told (the wire removed its listeners before the library reported its own disconnect; the wire now reports it); the Origin was `http://` instead of iOS's `ws://`; every connection left a timer thread behind (one shared timer now); `catchUp` read and requested in two steps (one now); `Credentials`, `PairedHost`, `PairingInput` and `ApiKey` printed the tail in `toString()`; a cancelled second `open()` could close the first one; `TerminalSession`'s gap, rejoin and catch-up paths had no test (the iOS `TerminalSessionTests` are ported). The Gradle wrapper jar copied from another project did not match Gradle's published checksum; it was regenerated by Gradle 8.11.1 (sha256 `2db75c40…`, as published) and the distribution checksum is pinned.

Verified (2026-12-14):
- `./gradlew :protocol:test`: ApiKeyTest 3, HostFingerprintTest 3, PairingInputTest 1 (642 rows), TailSealTest 4 (9vibe and upstream vectors), 0 failures. Mutations: swapping the HKDF salt order fails both tail-seal tests; dropping the upper-casing of the tail fails the pairing-check tests.
- `./gradlew :transport:test` offline: EndpointTest 4, HostConnectionTest 11 (on a hand-driven wire), OutputSequencerTest 16, PairingFlowTest 12 (JDK HTTP server as the backend), TerminalSessionTest 17 (scripted host: replay racing the join, gaps, flood → one rejoin, catch-up, coalesced gap packet), 0 failures; LiveHostTest 8 skipped.
- `node shared/tools/run-with-host.mjs --backend -- sh -c 'cd android && ./gradlew :transport:test'` (after the review fixes): 68 tests, 0 failures, LiveHostTest 8 of 8 against the real host: wrong tail → mismatch; wrong seal info → seal-unreadable; plain tail accepted; no approval → timeout after waiting for approval, then the state is closed; first connect asks the host's user, a terminal echoes, output `seq` contiguous, a 60 000-byte burst arrives whole, reconnect as the same device is not asked again, the scrollback is replayed once (the marker appears once), live output after it is not duplicated, destroy removes the session; pairing with a real one-time code (keys match the check, the host hands over the long-term tail, a later login by HEAD with pinned keys); a wrong code tail burns the code at the host and the backend; swapped keys and a mistyped check are refused. Sandbox report: real home unchanged, sandbox removed, port free.

Not verified:
- Nothing runs on Android yet: these are JVM tests on the Mac. The Android runtime's own `org.json` and threads are only met in A3.
- Not run through the real relay or a tunnel (`cf-connecting-ip`), only on loopback.
- Catch-up and gap requests are tested against a scripted host only; the live run produces no gap on loopback.

