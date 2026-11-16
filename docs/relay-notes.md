> Status 2026-11-16: the relay exists (`docs/relay-design.md`). This file stays as the list of what a relay must preserve.

# Notes for the domestic relay (starting point, not a design)

Why it is needed: the host exposes its WebSocket carrier through a `cloudflared` account-less quick tunnel (`trycloudflare.com`), which upstream itself rate-limits and which is not reliable from mainland China (shared/protocol.md section 0). The user plans to move to a relay in China; this lists what such a relay must preserve, from the code and the live runs.

## What the client does today (verified)
- One Socket.IO (EIO4) WebSocket to `<base>/socket.io`, no polling. Auth is the Socket.IO CONNECT payload (`deviceId`, `peerId`, `apiKey` HEAD, `keyTail` or `keyTailSealed`, optional `tempKey`).
- Binary frames are used for terminal output and file/tile data; `permessage-deflate` is negotiated by default.
- Heartbeat: Engine.IO ping every 12 s, timeout 30 s (host settings). A relay that buffers or idles out connections shorter than ~40 s will cause reconnect storms.

## What the host expects from the path
- The host treats a request carrying `cf-connecting-ip` as coming through the tunnel (`isTunnel`) and never gives it the loopback shortcut. A relay that terminates the client connection on the host's machine (frp-like) must keep that distinction, or remote clients could look like local ones. **Security-relevant: decide this explicitly.**
- The host reads `x-forwarded-for` for display and logging only.
- The host's tail check does not depend on the path. Over this carrier the tail is sealed to the host's pinned X25519 key, so the relay cannot read it; keep it that way (never terminate the secret at the relay).
- Device approval is on the host; the relay must not add its own admission that could mask a rejected device.

## Open questions for the relay design
- Who authenticates a client to the relay before it reaches a host (the key HEAD is not a secret: `/api/connect` returns it)? Options: relay-issued token in `HostEndpoint.extraHeaders`, tied to the session row.
- Registration: today the host publishes its tunnel URL with a signed `session/update`. A relay changes this to "host dials out to the relay" (reverse connection), which also removes the need for a public tunnel URL.
- ICP filing and where the relay runs (Hong Kong needs none; mainland does). Data in transit is end-to-end encrypted only for the tail; terminal data is not encrypted beyond TLS today.
- RTC/TURN is a separate path (`/api/webrtc/turn-credentials`) and needs its own mainland TURN.
