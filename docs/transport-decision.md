# iOS transport: decision record (2026-11-14)

## Decision
Use **socket.io-client-swift 16.1.1** (MIT, WebSocket only) with **Starscream 4.0.8** (Apache-2.0), both pinned **exactly**, behind our own `WireSocket` protocol (`ios/VibeTransport`). Only `SocketIOWire.swift` imports the library. Nothing above it (connection, admission, terminal, UI) knows it exists, so it can be replaced without touching them.

## Evidence it works against our host (real host process, sandboxed)
- Spike (`ios/Spikes/SocketIOLib`): 25 checks, same result with permessage-deflate on and off. It covers handshake auth in the Socket.IO CONNECT packet, binary attachments as `Data`, acks with dictionary/array/empty payloads, 60 KB bursts with contiguous `seq`, reconnect and base64 replay.
- `ios/VibeTransport`: 14 sequencer unit tests + 6 live-host tests (wrong tail, wrong seal info, unsealed tail, approval flow, host user never answers, create/join/input/resize/burst/reconnect/replay/destroy). **20/20 on macOS and on an iOS 26.2 simulator.** Negative controls: a wrong tail makes the journey test fail with the real reason; a wrong HKDF info is refused.
- Run: `node shared/tools/run-with-host.mjs -- swift test --filter LiveHostTests` (see `docs/dev-setup.md`).

## Why not write our own now
Possible (Socket.IO v4 over `URLSessionWebSocketTask` is ~400 lines for the subset we use, and the spike + live tests are a ready-made conformance suite), but it costs time and risks subtle framing bugs while a verified option exists. The boundary is kept so this can still be done later.

## Risks (read before relying on it)
- **The library is dormant.** Last upstream commit 2024-10-01 (v16.1.1), 260 open issues. Starscream: last commit 2024-05, an open issue (2025-10) reports no callback after a network interruption. PR #1527 proposes a "17" rewrite on `URLSessionWebSocketTask` with no third-party dependencies, but it comes from a third-party fork (401 unreviewed commits, single maintainer) and is not merged. **Do not adopt that fork without an audit.**
- **Liveness on mobile is ours to handle.** The library has no reconnect here (`.reconnects(false)`); the app layer must reconnect on foreground/network change, call `peekSeq` after resuming, and rejoin when the sequencer says `needRejoin`. Engine.IO ping/pong (host: 12 s interval, 30 s timeout) detects dead links, but this was only tested on loopback.
- **Not tested yet:** background/foreground suspension on a device, Wi-Fi to cellular handover, half-open sockets, TLS (`wss`) through a real tunnel or relay, a real iPhone. Loopback proves protocol compatibility, not mobile-network behaviour.
- **App Store:** Starscream ships a privacy manifest and an unhandled `Info.plist` (a harmless SwiftPM warning). Check the manifests when preparing the first submission.

## The direct connection (2026-12-04)
Through the relay every picture goes to the server and back, also when phone and computer are on the same Wi-Fi: about 200 ms at the least, and 0.7 to 1 Mbit/s in bad moments. So the phone also connects directly, with WebRTC data channels (`shared/protocol.md` 1b).
- **Library on the phone:** Google's WebRTC as built by `stasel/WebRTC`, pinned to 158.0.0 (BSD; the binary is pinned by the checksum in that tag). LiveKit's build was not taken: 655 MB to download. Only `ios/VibeDirect` imports it; the Mac app does not contain it. The host uses `node-datachannel`, which it already had.
- **Not the existing RTC carrier** of the web client: it needs a signaling server our backend does not have, and a second implementation of the codec on the phone. A byte stream below Socket.IO needs neither, and the proof of the key and the admission stay the only ones there are.
- **Loopback door on the phone:** Starscream connects to an address and nothing else, so `LocalBridge` listens on 127.0.0.1 and passes the bytes on. Other apps on the phone could connect to it: only a request with a random header of that link gets through, and what is behind it still asks for the key.
- **Fallback:** the relay connection is always there. The desktop starts over it at once and moves when the direct connection is ready; when that breaks (silence is noticed after 2 to 5 s, measured with a stopped host; a change of network at once), it moves back and tries again after 5, 15 and 60 s and then every 15 minutes (until 2026-12-04 it went on every minute; on 5G each attempt that could not succeed made the relayed picture stall), on a new relay connection, and after a change of network.
- **Hole punch for phone networks** (2026-12-04, `shared/protocol.md` 1b): on the owner's 5G every destination sees another port of the phone, so the ordinary link cannot work. The phone opens 256 ports towards one port of the computer and the computer tries 4096 ports of the phone's address within 4 s. By the numbers half of each would meet in 98 % of the cases (the birthday paradox, as Tailscale describes it; EasyTier, LGPL-3.0, does the like; nothing was copied). It is tried only when the STUN servers saw different ports on the network the phone really uses, 1.2 s after the ordinary link got its answer. On the phone `PunchedPath` passes packets between the WebRTC library, which opens its own sockets, and the socket that met. Its port for the library is on 127.0.0.1 and that link uses nothing but loopback: on a phone network, a point-to-point interface, a packet to one's own address leaves the device and is lost, so the first version (0.1.52) met the computer on the owner's 5G in 2 of 2 attempts and then never got a link. When no pair meets it starts again at once with other ports, and after that second failure once more after a minute and then every 15 minutes.
  - Not covered: the computer behind such a network too (an office, a phone's hotspot), and networks that block UDP. They stay on the relay. Also not covered yet: the phone on an ordinary network and the computer behind a hard one, where the roles would have to be swapped.
  - A proxy app (VPN) on the phone takes the packets like any others; nothing goes around it.
- **App Store:** the library contains code for calls, so `Info.plist` has a microphone text. The app never asks for the microphone.
- **Later:** let the rest of the app use it too (phase 2), our own STUN server, TURN.

## Library behaviours found while testing
1. Emitting before the connection is up is **dropped and reported as an `error` event**. `HostConnection` therefore sends `caps` and `device:clientReady` from the connect callback only.
2. Starscream sends `Origin: ws://host:port`. The host's "same-machine fast path" only accepts `http://` UI origins, so a native client **always** goes through host approval, which is also what a real phone does (it is never loopback). Node's client sends no Origin, which is why the earlier Node runs were admitted without a prompt. Tests approve through the host API, like its own UI does.
3. A missing ack arrives as the string `"NO ACK"`; the wrapper turns it into a timeout.
4. Callbacks run on the main queue; the wrapper is `@MainActor`.
5. `SocketData` only: values that are not String/number/Data/Array/Dictionary are refused (debug assertion).

## Moving to a domestic relay
Everything that varies is in `HostEndpoint` (`url`, `path`, `extraHeaders`, `compress`): point `url` at the relay, put its access token in `extraHeaders`, `compress` is off by default since 0.1.1 (Starscream sets RSV1 on PONG under permessage-deflate, docs/relay-design.md). If the relay speaks something other than Socket.IO, implement `WireSocket` for it. See `docs/relay-notes.md` for what the relay must preserve (the host currently reaches clients through a Cloudflare quick tunnel).
