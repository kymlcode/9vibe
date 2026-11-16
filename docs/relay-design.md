# Relay design (v1: WebSocket only)

Replaces the `cloudflared` quick tunnel for the Socket.IO WebSocket carrier, which is not reliable from mainland China. It runs inside the self-hosted backend (`backend/relay/`) on the same server and domain. Read `docs/relay-notes.md` first: this answers its open questions.

## What it is
A reverse connection. The host dials OUT to the relay; a client dials the relay; the relay pairs them and copies WebSocket frames both ways without looking inside.

```
iPhone --wss--> Caddy -> backend /socket.io (relay) <--wss-- host data leg <-> ws://127.0.0.1:2308/socket.io
                                    ^
host control leg --wss--> /relay/host   ("a client wants in: open data leg <id>")
```

- The address published for a host is the backend's own origin (`https://9vibe.cc`), with no path, so the clients' address checks need no relaxing.
- **Client leg** `GET /socket.io/?EIO=4&transport=websocket`, routed by the key HEAD in header `x-9vibe-head` (browsers cannot set headers: query `h=` is accepted too). Only the HEAD form `sk-xxxxxxxx-xxxxxxxx` is accepted; a value with a TAIL is refused with 400 so a secret can never be logged or routed by mistake.
- **Control leg** `GET /relay/host`. The relay sends `{t:"challenge", nonce}`, the host answers `{t:"hello", head, sig}` where `sig` is its Ed25519 signature over `9vibe-relay-v1|<len>:<head><len>:<nonce>` (label distinct from `9vibe-session-v1`; length-prefixed). The relay verifies against `sessions.hostPublicKey`. No stored key, unknown HEAD or bad signature: closed (4401/4404). A fresh nonce per connection means no clock and no replay. A second authenticated control leg for the same HEAD replaces the first (old one closed 4409): the owner reconnecting after a network change must win.
- **Data leg** `GET /relay/data?id=<128-bit random>`. The id is sent only over the authenticated control leg, is one-time, and expires after 10 s. The relay then copies frames (text stays text, binary stays binary).
- The host side of the bridge dials `ws://127.0.0.1:<port>/socket.io/?EIO=4&transport=websocket` with a FIXED path and query, never the client's, and ALWAYS sets `cf-connecting-ip`. That header is how the host tells a remote socket from the machine's own UI (`isTunnel` in `host/transport/server.js`); without it a relayed client would get the loopback fast path.

## What it preserves (answers to `docs/relay-notes.md`)
- TAIL stays sealed to the host's X25519 key end to end; the relay forwards opaque frames. Device approval stays on the host; the relay adds no admission of its own.
- Engine.IO heartbeat (ping 12 s, timeout 30 s) passes through; the relay also pings both legs every 25 s and drops a leg that does not answer in 20 s.
- `permessage-deflate` is on for both relay legs (the long, expensive hop), off on the loopback hop.

## What it does NOT do (say so to users)
- **The relay can read terminal, file and screen data.** TLS ends at Caddy, and only the TAIL is sealed end to end. This is the same trust as the Cloudflare tunnel it replaces, now with us as the party that could look. Real end-to-end encryption of the stream is a separate piece of work.
- **It does not authenticate clients.** The HEAD is not a secret (`/api/connect` hands it out). The host's own gates (proof of TAIL, then approval by the person at the machine) decide who gets in. Consequence: anyone who knows a HEAD can make the relay ask that host to open data legs. Bounded by: 8 waiting opens and 16 live client legs per HEAD, 8 live and 30 new client connections per minute per address, a 10 s wait for the host to answer, 16 MB per frame. This limits the damage but cannot stop a determined many-address attacker from keeping a host busy.
- HTTP through the relay (the web client's `verify-key` and downloads), WebRTC and the signaling socket are not carried. iOS v1 uses only the WebSocket carrier.
- One backend process only (the hub is in memory).

## Offline behaviour
`/api/connect` asks the (previously stubbed) signaling room whether an agent is present; the relay answers with "a control leg is attached". The real route only asks when the heartbeat is stale (no beat for 5 minutes): then a host with a live control leg is still online, and one without is `agent-offline` (503). A host that registered but has published no address gets 200 with `tunnelUrl: null` (the app shows "not ready"). A host that beats normally but whose control leg is down gets its address and then HTTP 503 at the WebSocket upgrade; the host publishes the relay origin as its address, so this is the usual short gap while it reconnects.

## Host side
`host/cli/tunnel/relayClient.js` (library: control leg with its own keepalive and endless back-off reconnect, bridge per `open`). `spawnQuickTunnel` in `host/cli/utils/cloudflared.js` returns it behind the same `{child, tunnelUrl}` contract when `VIBE9_TUNNEL` is not `cloudflared`, so the four CLI modes are unchanged; `ensureCloudflared` returns without downloading. The client is a singleton per process (the restart handler, the background reconnect and the command poller all reach `spawnQuickTunnel`). Readiness is "control leg authenticated" (the spawn resolves only then); the old health probe still fetches `<url>/api/health`, which is now the backend's own, so it only proves the backend is reachable.

## Tests
- `backend/test/relay.test.mjs` (no `host/` code, runs on the server): auth, bad signature, keyless row, replay, replacement, one-time ids, no cross-HEAD leak, frame type and order, close propagation, 503 with no host, pending timeout, per-HEAD and per-address caps, tail-in-header refusal, backpressure, `/api/connect` presence.
- `host/test/relayClient.test.mjs`: bridge request is fixed, `cf-connecting-ip` always present, a relayed socket with a valid TAIL lands in pending approval (and goes red without the header), reconnect, singleton.
- `shared/tools/run-with-host.mjs --relay`: real sandbox host, real backend, the real `spawnQuickTunnel` branch in a child process, then the Swift live tests connect THROUGH the relay.
