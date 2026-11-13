# Protocol spec (working draft)

Source of truth: upstream `decolua/9remote` @ `29ff890d6c96b60996fd2e4a9331c00198556ed6` (Apache-2.0).
Everything below was read from that source, not inferred. Items marked **OPEN** are not yet read.
Golden vectors: `shared/vectors/9vibe/*.json` is what the Swift client must match (HKDF info `9vibe-tail-seal-v1`); `shared/vectors/upstream/*.json` is the upstream-valued regression baseline. Regenerate with `shared/tools/gen-vectors.mjs <implRoot> <outDir>`.
NOTE: sections below quote upstream's strings (`9remote-*`) because they describe the baseline; in our tree they are `9vibe-*` (see §8b and `docs/debrand-decisions.md`).

## 1. Roles and transports
- **host** (Node, user's machine) and **client** (browser / iOS app). Control data never goes through the web backend.
- Two carriers for one logical connection: **WS** (Socket.IO, via tunnel) and **RTC** (WebRTC DataChannels).
  - RTC channels: `control`, `binary`, `file`, `mobile`, `browser` (`transportConstants.js` CHANNELS).
  - Terminal + file explorer default to WS; remote desktop uses RTC. RTC control payload ceiling 65536 B (sliced above that).
  - Liveness: control DC ping every 3 s, hang up after 9 s silence; route away from a peer silent for 6 s.
- Per-device admission state is held per **device**, not per socket, because WS and RTC are two carriers of one connection.

## 2. Wire codec (`host/transport/codec.js`) — vectors: `vectors/codec.json`
Envelope: `{event, args, ackId?}`.
- **v1 (text)**: JSON string; Buffers become `{"__b": "<base64>"}`.
- **v2 (binary)**: `[4B headerLen LE][header JSON][part0][part1]...`
  - header = `{event, args, ackId, lens[]}` with buffers lifted out of `args` as `{"__B": i}`; key order is `event,args,ackId,lens` (+ `frag,part,parts` when fragmented).
  - Used only after both sides announce `caps.env2`. DataChannel distinguishes text/binary frames, so v1 and v2 coexist.
- **Fragmentation**: a frame larger than the carrier limit is cut into slices of `maxBytes - 192`; each slice is re-wrapped as a v2 frame `{event, args:[slice]}` with `frag=<id>, part, parts`. Max 4096 parts; reassembler keeps at most 4 in-flight messages (oldest dropped).

## 3. Key model — **OPEN: read `cli/session/key.js`, `cli/utils/apiKey.js`**
- Session key v2 = **HEAD** + **TAIL**. Regex seen in signaling: `sk-[a-z0-9]{8}-[a-np-z1-9]{8}` is the HEAD; a full key adds `-[a-np-z1-9]{8}` (the TAIL).
- HEAD goes to the backend and names the signaling room. TAIL never reaches the backend; it is the proof that admits a device.
- Pairing via QR/one-time code: **OPEN** (`lib/pairingCode.js`).

## 4. Tail sealing (`host/lib/tailSeal.js`) — vectors: `vectors/tailseal.json`
Client seals the TAIL to the host's static X25519 key so the WS path (tunnel) cannot read it.
1. Ephemeral X25519 keypair per sealing.
2. `shared = X25519(ephPriv, hostPub)`.
3. `key = HKDF-SHA256(ikm=shared, salt = epkRaw(32) || hostPubRaw(32), info = "<brand>-tail-seal-v1", L=32)`.
4. AES-256-GCM, 12-byte random IV, no AAD; ciphertext = `ct || tag(16)`.
5. Wire object: `{epk, iv, ct}`, each **standard base64**; `epk` and host key are the **raw 32-byte** keys (not SPKI).
6. Handshake field: `auth.keyTailSealed = {epk,iv,ct}`; legacy plain field `auth.keyTail`. A sealed value that cannot be opened → `seal-unreadable`.
- **The HKDF `info` string carries the brand.** Changing it for our product is a wire change — it must change on host, web and iOS together, and the vectors regenerate.

## 5. Host identity (`host/lib/hostKey.js`)
- Ed25519 identity (signs SDP answers and session mutations) + X25519 sealing key, both stored in `hostKey.json`.
- Wire form is the raw 32-byte public key, base64.
- **fp2**: `sha256( u16be(len)||ed25519Raw || u16be(len)||x25519Raw )`, take bytes 0 and 1, each `% 32` into `ABCDEFGHJKLMNPQRSTUVWXYZ23456789`. Two characters shown on the host screen; the user compares them on the client. It anchors both keys.
- Session mutation signature: Ed25519 over `"<brand>-session-v1|" + for each of (apiKey, tunnelUrl, localIp, expiryMinutes, ts): "<len>:<value>"`. Brand-bearing prefix, same caveat as §4.

## 6. Admission (`lib/deviceAuth.js`, `transport/admissionFlow.js`)
Two gates, in order: **auth** (does the device hold the key TAIL?) then **authz** (does the host user allow the device?).
- Verdicts: `admit | hold | reject`. Effects: `open-auth-channel | ask-host | start-session | refuse`.
- A device in `hold/auth` is *not* refused: the proof travels over the channel being opened (closing it caused an RTC-first retry deadlock upstream).
- Tail check is constant-time. Failure rate limit per key HEAD: threshold 5 / hour, penalty `1 s * 2^(over-1)` capped at 60 s; ≤ 20 pending rejects. Proof deadline 20 s.
- Rejection reasons (wire strings): `mismatch`, `seal-unreadable`, `proof-timeout`; signaling errors `pending-approval`, `device-rejected`. Delivered as `device:tailRejected {reason}`.

## 7. Signaling (`web/durable-objects/SignalingDO.js`)
- WebSocket `/signaling/ws/<roomId>?role=agent|client&apiKey=<HEAD>&from=<peerId>`; presence probe `GET /signaling/presence/<roomId>`.
- Room id = key HEAD (a full key is stripped to its HEAD). Gate: a `sessions` row for the HEAD must exist.
- DO is a dumb relay: `{to, from, type, payload}`; `to:"agent"` or a `peerId` (`deviceId:tab`). `hb` is consumed, never forwarded. One agent per room (newer supersedes).
- `ping` → `pong` auto-reply (host pings every 10 s). Join storm breaker: 10 joins / 30 s per role; session gate rate limit 10 / 15 s per key.
- SDP answers are Ed25519-signed by the host so the relay cannot swap the peer.
- ICE servers are fetched from a backend endpoint with `X-API-Key`, response `{iceServers:[{urls,username,credential}]}`, 3 s timeout, STUN-only fallback. **This is where a mainland TURN service plugs in.**

## 8. Backend portability — findings for the dual-region plan
- Cloudflare-specific: Durable Object `SIGNALING_DO` (injected into the OpenNext worker by `scripts/injectSignalingDO.mjs`), D1 `DB` (`sessions` table, `agentSeenAt`), Worker secrets.
- The relay logic itself is small (~215 lines) and plain WebSocket routing; it ports to a Node `ws` server with an in-memory room map plus a SQL `sessions` lookup. Hibernation/auto-response features are Cloudflare cost optimisations, not protocol.
- The `/api/connect`, `/api/session/*`, `/api/webrtc` routes are **OPEN** — read before designing the storage adapter.

## 8b. Brand-bearing wire strings (complete list from the brand scan)
`9remote-tail-seal-v1` (HKDF info, §4), `9remote-session-v1` (signature prefix, §5; appears in host `hostKey.js`, web `hotRoutes.js` and `sessionMutationAuth.js`), HTTP header `x-9remote-session` (`host/features/artifact/constants.js`). All three change together with the product name; see `docs/debrand-decisions.md`.

## 9. OPEN list (next reading)
`cli/session/key.js`, `cli/utils/apiKey.js`, `lib/pairingCode.js`, `lib/deviceApproval.js`, `transport/ProtocolManager.js` (negotiation, `caps`), `transport/server.js` (approval), `SignalingClient.js`, `web/app/api/{connect,session,webrtc}`, `host/features/*/…Socket.js` event names (terminal, remote, fileExplorer), `web/shared/transport/` (client side), remote desktop capture/encode format.
