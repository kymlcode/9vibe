# Android app

The native Android client (Kotlin, Jetpack Compose), the fourth implementation of the protocol after the host, the web client and the iOS/Mac apps. Nothing of the Swift code is reused; what is shared is the host (unchanged), `shared/protocol.md` and the golden vectors in `shared/vectors/9vibe/`, which the Android tests read directly so that every implementation computes the same.

Decided by the owner on 2026-12-14 (`roadmap.md`, section 安卓端): start now; the first version has pairing, remote desktop (video and the direct connection) and the terminal; conversation and files come after. The owner has a real Android phone for what an emulator cannot show (5G hole punching, hardware decoding).

## Layout

`android/` is one Gradle build (wrapper in the folder; JDK = Android Studio's bundled JBR 21):

| Module | What | Depends on |
|---|---|---|
| `protocol` | Pure Kotlin/JVM: session key, pairing code, pairing check and fingerprint, tail sealing. No network. | BouncyCastle |
| `transport` | Kotlin/JVM: backend `/api/connect`, Socket.IO connection, admission, pairing flow, terminal session. Testable on the Mac against a sandboxed host. | `protocol`, socket.io-client-java |
| `app` | The Android app: screens, terminal view, remote desktop, storage of the device secret. | `transport` |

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

How the app is distributed (APK, Google Play, other stores) is decided later.

## Commands

```sh
cd android
export JAVA_HOME="/Applications/Android Studio.app/Contents/jbr/Contents/Home"
./gradlew :protocol:test :transport:test        # offline; the live tests skip

# transport against a real sandboxed host and the backend stand-in (from the repo root)
node shared/tools/run-with-host.mjs --backend -- sh -c 'cd android && ./gradlew :transport:test'
```

## Log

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

