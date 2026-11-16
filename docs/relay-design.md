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
- **Control leg** `GET /relay/host`. The relay sends `{t:"challenge", nonce}`, the host answers `{t:"hello", head, sig}` where `sig` is its Ed25519 signature over `9vibe-relay-v1|<len>:<head><len>:<nonce>` (label distinct from `9vibe-session-v1`; length-prefixed). The relay verifies against `sessions.hostPublicKey`. No stored key, unknown HEAD or bad signature: closed (4401/4404). A fresh nonce per connection means no clock and no replay. A second authenticated control leg for the same HEAD replaces the first (old one closed 4409): the owner reconnecting after a network change must win. The control leg is served by its own WebSocket server: frames over 4 KB close it with 1009, no compression is negotiated, only the FIRST message is looked at (whatever follows a refusal is not parsed), at most 64 sockets may be waiting for their hello at once (503 beyond that), 60 new control connections a minute per address (429), 10 s to send the hello.
- **Data leg** `GET /relay/data?id=<128-bit random>`. The id is sent only over the authenticated control leg, is one-time, and expires after 10 s. A data leg whose handshake is broken (ws never calls back for one) releases the waiting client at once with 1013, instead of leaving it to the timer. The relay then copies frames (text stays text, binary stays binary).
- The host side of the bridge dials `ws://127.0.0.1:<port>/socket.io/?EIO=4&transport=websocket` with a FIXED path and query, never the client's, and ALWAYS sets `cf-connecting-ip`. That header is how the host tells a remote socket from the machine's own UI (`isTunnel` in `host/transport/server.js`); without it a relayed client would get the loopback fast path.

## What it preserves (answers to `docs/relay-notes.md`)
- TAIL stays sealed to the host's X25519 key end to end; the relay forwards opaque frames. Device approval stays on the host; the relay adds no admission of its own.
- Engine.IO heartbeat (ping 12 s, timeout 30 s) passes through; the relay also pings every leg every 25 s and drops a leg that has not answered the previous ping by the next tick, so a dead connection goes after 25 to 50 s. A leg that is paused for back-pressure cannot read its pong; in practice Engine.IO's own 42 s heartbeat fails first.
- `permessage-deflate` is on for both relay legs (the long, expensive hop), off on the loopback hop.

## What it does NOT do (say so to users)
- **The relay can read terminal, file and screen data.** TLS ends at Caddy, and only the TAIL is sealed end to end. This is the same trust as the Cloudflare tunnel it replaces, now with us as the party that could look. Real end-to-end encryption of the stream is a separate piece of work.
- **It does not authenticate clients.** The HEAD is not a secret (`/api/connect` hands it out). The host's own gates (proof of TAIL, then approval by the person at the machine) decide who gets in. Consequence: anyone who knows a HEAD can make the relay ask that host to open data legs. Bounded by: 8 waiting opens and 16 live client legs per HEAD; 8 client legs per address counting those still WAITING for their host (the first version counted only paired legs, and a review showed 16 waiting legs holding 263 MB); 512 client legs in total; 30 new client connections a minute per address; a 10 s wait for the host to answer; 16 MB per frame. A waiting client is not read at all (its socket is paused): what it sends meanwhile waits in the kernel's bounded buffer and is delivered after pairing (tested, including a 300 KB frame that arrived together with the upgrade). This limits the damage but cannot stop a determined many-address attacker from keeping a host busy.
- HTTP through the relay (the web client's `verify-key` and downloads), WebRTC and the signaling socket are not carried. iOS v1 uses only the WebSocket carrier.
- One backend process only (the hub is in memory).

## Offline behaviour
`/api/connect` asks the (previously stubbed) signaling room whether an agent is present; the relay answers with "a control leg is attached". The real route only asks when the heartbeat is stale (no beat for 5 minutes): then a host with a live control leg is still online, and one without is `agent-offline` (503). A host that registered but has published no address gets 200 with `tunnelUrl: null` (the app shows "not ready"). A host that beats normally but whose control leg is down gets its address and then HTTP 503 at the WebSocket upgrade; the host publishes the relay origin as its address, so this is the usual short gap while it reconnects.

## Host side
`host/cli/tunnel/relayClient.js` (library: control leg with its own keepalive and endless back-off reconnect, bridge per `open`). `spawnQuickTunnel` in `host/cli/utils/cloudflared.js` returns it behind the same `{child, tunnelUrl}` contract when `VIBE9_TUNNEL` is not `cloudflared`, so the four CLI modes keep their shape; `ensureCloudflared` returns without downloading unless asked to (`force`). The client is a singleton per process (the restart handler, the background reconnect and the command poller all reach `spawnQuickTunnel`).
- **Spawn does not wait.** It resolves at once; the relay reconnects by itself every 1 to 30 s. (The first version waited 30 s and then failed the spawn, which sent the callers into the quick-tunnel retry loop whose back-off is 60 s doubling to 15 minutes: a backend that was down at boot would have delayed the host for up to 15 minutes after it came back.)
- **Readiness is the control leg**, not a probe: `waitForTunnelReady` and the tunnel health watchdog ask whether the control leg is authenticated, instead of resolving the backend's name through 1.1.1.1 / 8.8.8.8 and fetching `/api/health` (unreliable in the regions this is for, and impossible for a bare-IP backend).
- **The relay is not counted by `hasLiveTunnel()`**: the background retry loop must still run its follow-up (publish the address, move the UI to READY), and spawning twice is harmless.
- **Stop means detached**: `handleStop` calls `stopRelayTunnel()` even when no tunnel object is held (a start that gave up waiting drops it). Turning remote access off while the host runs is still enforced the old way, by the host refusing remote sockets (`server.js`).
- **A regenerated key is followed**: the client re-reads the key every 5 s; when the HEAD changed it cuts the control leg and re-proves under the new one. Live bridges are left alone (their clients hold the retired key).
- The reconnect and wait timers are NOT unref'd: a process that only waits for the relay must not exit silently (a review found the end-to-end script's child doing exactly that).
- A second host process with the same key replaces the first (close 4409); the loser waits 60 s instead of fighting.

## Verified (2026-11-16)
- `node backend/test/relay.test.mjs`: 23 tests (the hub over real sockets with a fake host: frame type and order, a 5 MB frame byte for byte, close codes both ways, routing and refusals, the proof (wrong signature, unknown HEAD, row with no key, replay, wrong label), replacement, data-leg ids (one-time, no cross-HEAD), pair timeout, the caps, frame size limit, back-pressure, `/api/connect` presence, shutdown). Also run on the server by the deploy gate.
- `(cd host && node test/relayClient.test.mjs)`: 14 tests (the host's own key code signs a proof the real backend accepts; the local URL is FIXED; `cf-connecting-ip` is always present and is the relay's address, never the client's; malformed ids and addresses; reconnect after a drop and after a backend restart; takeover back-off; no key yet; stop() tears bridges down).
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

## Second review (2026-11-16): what was found and what was done
Fixed, each with a test that goes red without the fix: waiting legs counted and not read; control leg on its own small server with caps and one-hello; key follows a regenerate; spawn no longer fails on a slow backend; readiness and health no longer use public DNS; Stop detaches; a broken data-leg handshake releases its client; the listener leak on every pause; the lookup of a data leg's client is a map; paused legs are resumed before they are closed. Corrected: the keepalive numbers above (the first doc said 25 s / 20 s; it was 45 to 90 s), `shared/protocol.md` (the relay entry and the header), `EndpointTests` (the old test could not fail) and the iOS rule (only a key HEAD can become the header).
Not fixed, on purpose: after a session purge, whoever re-registers a HEAD first owns its routing and the real host gets 4401 forever (visible only in its log); this is not a new hole (that owner could already set the address, and the TAIL stays sealed), but a host should say so in its UI one day.
