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

## Verified (2026-11-16)
- `node backend/test/relay.test.mjs`: 16 tests (the hub over real sockets with a fake host: frame type and order, a 5 MB frame byte for byte, close codes both ways, routing and refusals, the proof (wrong signature, unknown HEAD, row with no key, replay, wrong label), replacement, data-leg ids (one-time, no cross-HEAD), pair timeout, the caps, frame size limit, back-pressure, `/api/connect` presence, shutdown). Also run on the server by the deploy gate.
- `(cd host && node test/relayClient.test.mjs)`: 10 tests (the host's own key code signs a proof the real backend accepts; the local URL is FIXED; `cf-connecting-ip` is always present and is the relay's address, never the client's; malformed ids and addresses; reconnect after a drop and after a backend restart; takeover back-off; no key yet; stop() tears bridges down).
- `node shared/tools/relay-live.mjs`: a real sandboxed host, the backend with its relay, the REAL `spawnQuickTunnel` relay branch in its own process, a Socket.IO client connecting to the backend only: the relayed device is held for approval, approval through the host's local API works, `createSession`, `joinSession` and a typed command round-trip, and after the control leg is cut the host re-authenticates by itself while the running session keeps working. **Without `cf-connecting-ip` the same script fails: the relayed device is treated as local and admitted with no approval.**
- `node shared/tools/relay-live-check.mjs https://9vibe.cc`: the deployed relay over the public internet with a throwaway identity (9 checks, including a 512 KB binary frame and the refusals). Its text round trip from this Mac took 621 ms; that says nothing about a phone in China.
- Mutations that turned tests red: skipping the signature check, accepting a row with no key, reusable data-leg ids, all frames as binary, no back-pressure, no per-HEAD / per-address / pending caps, accepting a key with a TAIL, using the session label for the proof, not closing the replaced control leg; on the host: no `cf-connecting-ip`, trusting the relay's address, no id check, an unfixed local URL, no takeover back-off, bridges left open on stop.
- Host suite: 20 files red, the same 20 that are red at the commit before the relay work (checked by running them there); `relayClient.test.mjs` passes.

## NOT verified
- A phone, any mobile network, any network in China; latency and throughput through the relay; behaviour with many hosts or clients; Caddy's idle timeouts on a WebSocket that stays quiet for minutes (Engine.IO pings every 12 s keep it busy, but this was not observed over hours).
- The iOS app against the relay (the header rule has unit tests; the live path was exercised with a Node client).
- The web client (the browser cannot set the routing header; the query form `?h=` exists in the relay, and nothing in the web client uses it).
- Not mounted: HTTP through the relay, the signaling WebSocket and TURN. A host that is only reachable over RTC is still not found.
- Windows and Linux hosts (the code has no OS-specific part, but only macOS was run).
