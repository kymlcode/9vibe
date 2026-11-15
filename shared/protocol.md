# Protocol spec (working draft v2)

Source of truth: upstream `decolua/9remote` @ `29ff890d6c96b60996fd2e4a9331c00198556ed6` (Apache-2.0), read from our de-branded tree (same logic, brand strings differ).
Everything below was read from source, not inferred. Items marked **OPEN** are not read yet (§12).
Golden vectors: `shared/vectors/9vibe/*.json` is what the Swift client must match (HKDF info `9vibe-tail-seal-v1`); `shared/vectors/upstream/*.json` is the upstream-valued regression baseline. Regenerate with `shared/tools/gen-vectors.mjs <implRoot> <outDir>`.
Brand-bearing wire strings (our values): `9vibe-tail-seal-v1`, `9vibe-session-v1`, header `x-9vibe-session`. See `docs/debrand-decisions.md`.

## 0. Findings that change the plan
1. **Remote desktop is NOT a WebRTC video track.** The host sends changed *image tiles* (WebP on macOS/Linux, JPEG on Windows) as binary messages over a DataChannel or the Socket.IO socket. The iOS client must decode tiles and composite them into a canvas; `RTCMTLVideoView` is not used for the desktop. (WebRTC is used only for its DataChannels.)
2. **The WS carrier rides a Cloudflare *quick tunnel*** (`cloudflared`, account-less, `trycloudflare.com`). It is rate-limited upstream (`host/lib/constants.js`, `host/cli/config.js` throttle respawns) and unreliable in mainland China. For a mainland-capable product the WS path needs our own relay, or RTC+TURN must carry everything. Plan item for phase 4.
3. **Android emulator mirroring exists, iOS Simulator streaming does not.** `host/features/mobile` is adb + scrcpy 3.1 (H.264). There is no `simctl`/Simulator code anywhere in the host, although the upstream README advertises it. "1:1 including iOS Simulator" is not reproducible from the open source; it would be new work. **Decision (owner, 2026-11-13): build it as new development**, scheduled after the core features and started with a feasibility spike (screen capture of the Simulator window and, the hard part, touch injection into it, are both host-side macOS work with no upstream code to follow).
4. The official iOS/Android app (Expo) is closed source and not needed: everything it must talk to is in this open protocol.
5. `web/app/api/iap/*` (App Store purchase verification) exists upstream: their monetisation. Out of scope for us for now; decide before reusing.

## 1. Roles and transports
- **host** (Node, user's machine) and **client** (browser / iOS app). Terminal, file and screen data never go through our backend.
- A *connection* is a **device's** presence on the host, not one socket. Two carriers underneath it, either or both: **WS** (Socket.IO over the tunnel) and **RTC** (WebRTC DataChannels). State is per device (`Connection`: `authenticating → awaitingHost → active → closed`).
- RTC channels (`CHANNELS`): `control`, `binary`, `file`, `mobile`, `browser`. Over WS the same traffic uses Socket.IO events: control = named events, binary = `tiles-bin-v2`, `browser:tiles-bin`, file+mobile = `file-bin`.
- Carrier choice per channel by priority: control prefers WS (100 vs 50); binary/file/mobile/browser prefer RTC (100 vs 10). RTC control payload ceiling 65536 B (sliced above). Control DC ping every 3 s, closed after 9 s silence; control is routed away from an RTC peer silent for 6 s.
- Terminal and file explorer default to WS; remote desktop uses RTC DataChannels for latency, falling back to WS.

### 1a. Socket.IO server (`host/transport/server.js`)
- socket.io **v4** server, `allowEIO3: true`, transports `["websocket","polling"]`, path `/socket.io`.
- `pingInterval 12000`, `pingTimeout 30000`, `maxHttpBufferSize 1e8` (100 MB), `perMessageDeflate {threshold 1024}`.
- Web client connects `transports:["websocket"]`, `path:"/socket.io"`, and passes `auth` as a **function**, re-evaluated on every (re)connect attempt (the tail may be learned mid-session).
- Swift: a Socket.IO v4 client (e.g. socket.io-client-swift 16.x) is needed; verify its EIO4 + binary-attachment support against our host before committing to it.

## 2. Wire codec (`host/transport/codec.js`) — vectors: `vectors/*/codec.json`
Envelope `{event, args, ackId?}` for the non-Socket.IO carrier (RTC). Socket.IO carries events natively.
- **v1 (text)**: JSON; Buffers become `{"__b":"<base64>"}`.
- **v2 (binary)**: `[4B headerLen LE][header JSON][part0][part1]…`; header = `{event, args, ackId, lens[]}` (+ `frag, part, parts`), buffers lifted out of `args` as `{"__B": i}`. Used only after both sides announce `env2`; the host announces `srvCaps {env2:1, fragCtl:1}` after admission.
- **Fragmentation**: slices of `maxBytes − 192`, each re-wrapped as a v2 frame `{event, args:[slice]}` + `frag/part/parts`; ≤ 4096 parts; reassembler keeps ≤ 4 in flight (oldest dropped).
- Client → host capability message: event `caps` (`binOut`, `fragOut`, `fragCtl`). **Verified over WS:** a client that never sends `caps {binOut:true}` receives terminal `output` as `enc:"b64"` base64 **strings**; after `caps {binOut:true}` it receives `enc:"bin"` with Buffer `data`. The host answers `caps` with `srvCaps {env2:1, fragCtl:1}`. The Swift terminal must handle **both** encodings (replays and gap chunks keep the encoding of the connection that asks).

## 3. Keys and pairing
### 3a. Session key v2
- Format `sk-{machineId8}-{rand8}-{rand8}`. `machineId8` = first 8 chars of the machine id, lower-case. `rand8` characters come from `abcdefghijklmnpqrstuvwxyz123456789` (no `o`, no `0`), drawn with `crypto.randomInt`.
- **HEAD** = `sk-{machineId8}-{rand8}` (first two segments) = routing id; sent to the backend; names the signaling room. **TAIL** = third segment = device secret that admits a device; never sent to our backend.
- Backend accepts either shape: `^sk-[a-z0-9]{8}-[a-np-z1-9]{8}(-[a-np-z1-9]{8})?$`; a full key is normalised to its HEAD. v1 keys (`sk-xxxxxxxx-xxxx-hhhhhh`) are retired and refused.

### 3b. Pairing by one-time code (QR / typed)
1. Host signs and POSTs `/api/temp-key/create` (§8). Backend mints a **tempKey**: 6 chars from `ABCDEFGHIJKLMNPQRSTUVWXYZ123456789`, rejection-sampled (no modulo bias), stored with expiry (host asks for 10 min; server default 30).
2. Host mints a local **pairing TAIL**: 2 chars from the same alphabet, and computes the **check** (called `fp2` in code and parsers) = `pairingCheckOf(tail, ed25519Pub, x25519Pub)` (§5), keyed with that tail. The backend never sees the tail or the check.
3. Shown/typed code = `tempKey + tail + check` (**10 chars**, no separator; 9Vibe change, upstream builds 8 and its unkeyed fp2 was never wired in). QR/link = `{base}/login?k=<tempKey>#<tempKey><tail><fp2>`; the whole code rides the URL **fragment** so it never reaches a server. `?k=` is a legacy duplicate of the bare tempKey. Parsers (`web/.../parsePairingInput.js`, Swift `PairingInput`) accept 6, 8 and 10 characters; golden vectors `vectors/9vibe/pairing.json` are the web parser's own answers.
4. Client resolves the tempKey via `POST /api/connect {token: <tempKey>}` (≤ 10 alnum chars is treated as a tempKey). **The answer's `hostKeys` come from the backend and are not trusted by themselves**: the iOS client computes `pairingCheckOf(tail, hostKeys)` with the tail from the code and refuses unless it equals the check in the code (nothing is sent to anyone on a mismatch; the code's tail and check are never sent to the backend, by either client). Only then does it connect with handshake `auth.tempKey = <tempKey>` and the pairing tail (sealed to the now-verified X25519 key, §4).
5. Host judges the tail with `consumePairingTail`: constant-time, case-insensitive. **A wrong tail burns the code** (cleared locally and revoked at the backend), so a guess gets exactly one try; a stale code's wrong tail does not burn the live one. **The tail is only compared when the presenter names the LIVE code** (`matchesPairingTail(tail, tempKey)`, in `consumePairingTail` and in the connection gate). Before 2026-11-15 the tail was compared first, so a made-up code name was a free, unthrottled guessing oracle for the live tail (reproduced: tail recovered in 55 and 511 guesses, code still alive); the same order is in upstream `29ff890`. A made-up name now gets no comparison, no burn and no information; a wrong tail that names the live code still burns it, so a blind guess succeeds once in 1156 (34 x 34 tails) and otherwise kills the code in front of the user.
6. On success the host emits `device:keyIssued {tail}` carrying the **long-term key TAIL**; the client stores it and pins the verified host keys (Ed25519 + X25519). Later logins send no code: the client resolves the HEAD with `POST /api/connect {apiKey}` (the tunnel address changes) and requires the returned `hostKeys` to equal the pinned ones, else it refuses before opening any connection.
- Strength: the check is 2 characters of a 32-letter alphabet = 10 bits, **keyed with the code's tail**. The earlier unkeyed form (`hostFp2Of`) had no secret input: the backend stores both public keys, so it could compute it and grind a substitute pair in about 1000 tries (51 to 165 ms measured, 2026-11-15). With the tail as key the backend cannot choose keys that pass for sure; one prepared pair passes for a few of the 1156 possible tails (measured 7 after 20 s on one core), so about 1% of attempts at best, and a failed try is visible to the person pairing. Do not retry the same code after a mismatch (nothing reaches the host, so nothing burns; mint a new code). Still 10 bits: it is a tripwire with a secret, not a signature. The check is as secret as the tail, so nothing may log or persist it. A code from before this change (unkeyed) is refused as a mismatch. See `docs/pairing-decision.md`.
- Web client (`web/shared/transport/lib/connectTrust.js`): a 10-character code must match the keys `/api/connect` returns (check keyed with the code's tail; the web page itself is served by the same backend, so this protects against a tampered API or database answer, not against a malicious Worker serving different JavaScript), else the login is refused before anything is written or sent (`pairing-fp2-mismatch`; no keys at all is `host-keys-missing`). The matching keys are pinned together with their unkeyed fingerprint (the RTC answer check compares against that form). A host pinned that way is only accepted with exactly those keys on later logins (`host-keys-changed` otherwise; pair again with a new code to replace the pin), `forgetRejectedTail` keeps the pin, and `device:tailRejected` with `seal-unreadable` no longer drops it to a plain tail. **Still trust-on-first-use in the web client:** an 8-character code (older host) or a host never paired with a 10-character code, and the tail pre-check for those is sent in clear to the tunnel address the backend gave. The iOS client refuses codes with no FP2 (8-character codes from older hosts, bare `?k=` links).
- Pre-login tail check `POST <host>/api/verify-key`: body `{tail, tempKey}` (plain) or `{keyTailSealed, tempKey}` (sealed to the host's X25519 key, same construction as §4; the sealed form wins when both are present, an unreadable or malformed seal is never read as a plain tail and answers `ok:false`; on this endpoint it neither burns the code nor adds a delay, unlike the WS and RTC paths). The web client sends the sealed form whenever the host keys were verified, and refuses the login (`host-seal-unsupported`, before anything is written) when its browser cannot seal, rather than send the tail in clear to an address the backend chose. Before this, a pairing session's handshake also sent the tail in clear because the sealing key (filed under the HEAD) was looked up in the entry filed under the code.
- The comment in `createTempKey` used to say "TEMPKEY-FP2" while the code built `tempKey + pairingTail`; it now builds what it says.

### 3c. QR / login token (alternative to a code)
`POST /api/connect {token}` with a longer token is decrypted server-side: `CryptoJS.AES.decrypt(decodeURIComponent(token), APP_SECRET)` → JSON `{key, exp}`. It is **opaque to the client**: the Swift app just forwards it and never implements CryptoJS. The host and web must share `APP_SECRET`.

## 4. Tail sealing (`host/lib/tailSeal.js`) — vectors: `vectors/9vibe/tailseal.json`
Client seals the TAIL to the host's static X25519 key so the tunnel path cannot read it.
1. Ephemeral X25519 keypair per sealing. 2. `shared = X25519(ephPriv, hostPub)`.
3. `key = HKDF-SHA256(ikm=shared, salt = epkRaw(32) ‖ hostPubRaw(32), info = "9vibe-tail-seal-v1", L=32)`.
4. AES-256-GCM, 12-byte random IV, no AAD; `ct = ciphertext ‖ tag(16)`.
5. Wire object `{epk, iv, ct}`, standard base64; keys are **raw 32 bytes**, not SPKI.
6. Handshake: `auth.keyTailSealed = {epk,iv,ct}`; legacy `auth.keyTail` (plain). A sealed value the host cannot open → reject reason `seal-unreadable` (client drops its pin and retries plain).
- Sealing only happens when the client holds a host X25519 key: one **verified** by a pairing code's check (an anchored pin), or, in the web client only, one learned from `/api/connect → hostKeys.x` on first use (not verified). With no key the tail goes plain and the host accepts it. For an anchored pin the web client never falls back to a plain tail.
- Brand string in `info`: changing it is a wire change on host, web, iOS together.

## 5. Host identity (`host/lib/hostKey.js`)
- Ed25519 identity (signs SDP answers and session mutations) + X25519 sealing key in `hostKey.json`. Wire form: raw 32-byte public key, base64. Registered with the backend at `session/create` as `hostPublicKey`, `hostX25519Key`.
- **fp2** (unkeyed): `sha256( u16be(len)‖ed25519Raw ‖ u16be(len)‖x25519Raw )`; bytes 0 and 1 each `% 32` into `ABCDEFGHJKLMNPQRSTUVWXYZ23456789`. Two characters shown on the host screen; the user compares them on the client. No secret input, so it proves nothing to a party that knows the keys.
- **Pairing check** (keyed, the last two characters of a pairing code): `HMAC-SHA256(key = utf8(upper(tail)), msg = utf8("9vibe-pairing-check-v1") ‖ u16be(len)‖ed25519Raw ‖ u16be(len)‖x25519Raw )`; bytes 0 and 1 each `% 32` into the same alphabet. Host `pairingCheckOf`, web `pairingCheckOf` (WebCrypto; null without it), Swift `HostFingerprint.pairingCheck`; golden vectors `vectors/9vibe/pairingcheck.json` (all three read it).
- Session mutation signature: Ed25519 over `"9vibe-session-v1|" + for each of (apiKey, tunnelUrl, localIp, expiryMinutes, ts): "<utf8 length>:<value>"` (null → empty). Accepted skew ±5 min. Only the host that registered the key can repoint/delete a session.

## 6. Admission (`lib/deviceAuth.js`, `transport/admissionFlow.js`, `transport/server.js`)
Two gates, in order: **auth** (device holds the key/pairing TAIL) then **authz** (host user allows the device).
### 6a. Handshake `auth` object (client → host, Socket.IO `auth`)
`deviceId` (stable per install), `peerId` (`deviceId:tab`, used for RTC/signaling addressing), `apiKey` (HEAD), `tempKey` (pairing only), `keyTailSealed` or `keyTail`, `connectionMode`. `localToken` is for the host's own loopback UI only and must never be sent by a remote client.
### 6b. Events
- Allowed **before** admission (`AUTH_EVENTS`): `device:tailProof`, `device:clientReady`, `disconnect`. Everything else is refused with "Device not approved".
- Client → host: `device:tailProof {keyTailSealed|keyTail, tempKey?}` (proof over an already-open channel; the key rides the channel being opened, which avoids the RTC-first deadlock), `device:clientReady` (client listeners are bound; host waits for it before sending state).
- Host → client: `device:pendingApproval`, `device:approved`, `device:rejected`, `device:tailRejected {reason}`, `device:keyIssued {tail}`.
- **Verified order for an admitted WS connection** (live run, `shared/tools/e2e-sandbox.mjs`; corrects an earlier draft that put `terminal:ready` last): 1) as soon as the session is built, before the client says anything: `srvCaps {env2:1}`, `serverInfo`, `remote:ready`, `monitors`, **`terminal:ready`**, `mobile:devicesChanged`; 2) after the client emits `device:clientReady` (about 2 ms later in the run): `clipboard:sync`, **`device:approved`**, `serverInfo` again, `srvCaps {env2:1, fragCtl:1}`, `tunnel:updated {status, tunnelUrl, localIp}`; later and unprompted: `browser:agentTabs`. A client must bind all listeners before connecting and must not wait for `device:approved` to start using terminal events. `tunnel:updated.localIp` is the host's LAN address and port (so it is visible to any admitted device).
- **WS limitation (verified)**: a tail sent as `device:tailProof` on an open WS channel is **ignored**; the handler exists only for RTC and already-admitted sockets. A WS client must put the tail in the handshake `auth`. If none is presented, nothing is sent and after the 20 s deadline the host emits `device:tailRejected {reason:"proof-timeout"}` and closes.
- A Swift-produced sealed tail was accepted by the live host; the same seal with the old `9remote-tail-seal-v1` info string was refused with `seal-unreadable` (negative control).
- Verdicts `admit | hold | reject`; effects `open-auth-channel | ask-host | start-session | refuse`.
- A device with no `deviceId` cannot prove anything and is disconnected. Remote access switched off → remote sockets are disconnected at connect.
### 6c. Rules
- Tail compare is constant-time. Wrong-tail penalty per key HEAD: 5 failures/hour free, then `1 s · 2^(over−1)` capped 60 s; ≤ 20 pending rejects; proof deadline 20 s.
- Reasons (wire strings): `mismatch`, `seal-unreadable`, `proof-timeout`. Signaling errors: `pending-approval`, `device-rejected`.
- Host approval is persisted per device in `approvedDevices.json`; a **kicked** device must be re-approved even with auto-approve on; **rejected** is RAM-only; the loopback workspace is admitted per-run only (never persisted).
- Approval ("host allows device") and proof ("device holds TAIL") are separate; proof is recorded as the key HEAD it was made against, so regenerating the key retires every old proof.

## 7. Signaling (`web/durable-objects/SignalingDO.js`, host `SignalingClient.js`)
- WebSocket `{wss}/signaling/ws/<roomId>?role=agent|client&apiKey=<HEAD>&from=<peerId>`; presence probe `GET /signaling/presence/<roomId>`.
- Room id = key HEAD. Gate: a `sessions` row for the HEAD must exist; per-key rate limit 10 / 15 s; join storm breaker 10 joins / 30 s per role.
- DO is a dumb relay of `{to, from, type, payload}`; `to:"agent"` or a client `peerId`. `hb` consumed. One agent per room (newer supersedes). `"ping"` → `"pong"` auto-reply; host pings every 10 s.
- Message types: `offer {sdp}`, `answer {sdp, pub, xpub, sig}`, `ice {candidate, mid}`, `error {message}`. The **answer carries the host's Ed25519 `pub` and `sig`** over the SDP so the relay cannot swap the peer; the client verifies against the pinned host key.
- Client reconnect: exponential backoff 1 s → 30 s with jitter; gives up after 5 pre-open failures; 10 s handshake stall timeout.

## 8. Backend REST API (`web/app/api/*`, Cloudflare Worker + D1)
All JSON, CORS-enabled, rate-limited. HEAD = key head.
| Route | Caller | Purpose |
|---|---|---|
| `POST session/create {apiKey(HEAD), hostPublicKey, hostX25519Key, tempKey?}` | host | Upsert `sessions` row (7-day expiry), clear stale tunnelUrl. A registered host key is only replaceable with a live pairing tempKey. |
| `POST session/update {apiKey, tunnelUrl, ts, sig}` | host (signed) | Publish the current tunnel URL. |
| `POST session/heartbeat`, `DELETE session/delete` | host (signed) | Liveness (`agentSeenAt`, 120 s beat) / revoke. |
| `POST temp-key/create {apiKey, expiryMinutes, ts, sig}` | host (signed) | Mint tempKey; returns `{tempKey, expiresAt}`; also marks agent online. |
| `GET temp-key/verify?k=` | client | Validate a tempKey; failures counted per IP. |
| `DELETE temp-key/remove {tempKey}` | host | Revoke a code. |
| `POST connect {token\|apiKey\|tempKey}` | client | Resolve → `{tunnelUrl, apiKey(HEAD), tempKey, localIp, hostKeys:{ed,x}}`. Errors: 401 invalid, 410 expired, 404 no session, 503 `Server not ready` / `agent-offline`. Uses the DO presence probe when no tunnel. |
| `GET webrtc/turn-credentials` (`X-API-Key`) | host | `{iceServers:[…]}`; scope by request `Origin` (dev/prod); empty list when no TURN key (STUN-only). **Plug-in point for our mainland TURN.** |
| `host-status`, `version`, `cleanup`, `ota/*`, `iap/*`, `admin/*` | various | **OPEN** (not needed for the core flow). |
- D1 tables seen: `sessions` (machineId, apiKey, hostPublicKey, hostX25519Key, tunnelUrl, localIp, lastAccessAt, expiresAt, agentOnline, agentSeenAt), `temp_keys` (temp_key, api_key, expires_at ms, created_at).
- Cloudflare-specific: Durable Object `SIGNALING_DO` (injected by `scripts/injectSignalingDO.mjs`), D1 `DB`, Worker secrets (`APP_SECRET`, TURN keys). The relay logic itself is ~215 lines of WebSocket routing and ports to Node `ws` + SQL; hibernation and auto-response are cost optimisations, not protocol.

## 9. Terminal (`host/features/terminal`)
Events client → host: `getSessions`, `createSession {name, shellId, workspaceId|groupId, cwd, nameIsAuto, agent, replaces}` (ack), `joinSession {sessionId, cols, rows}` or legacy bare id (ack `{success, name, cwd, seq}`), `input {sessionId, data}`, `resize {sessionId, cols, rows}` (sanity-limited; insane sizes are ignored), `requestHistory {sessionId, have}`, `peekSeq {sessionId}` (ack `{seq}`), `requestGap {sessionId, fromSeq, toSeq}`, `renameSession`, `deleteSession`, `moveSession`, `reorderSession`, workspace/group CRUD, `getShells`, `getAgentClis`, `getAgentSessions`, `session-resume`, `upload-file`, `clipboard-attach`, `visibilityChange`, push (`getVapidKey`, `pushSubscribe`, `pushUnsubscribe`), hooks (`enableHook`, `disableHook`, `getHookStatus`), notes, voice (`voice:transcribe`), background jobs (`bg:*`).
Host → client: `output {sessionId, enc:"bin"|"b64", data, seq, replay?, gap?, isHistoryPrefix?, part?, parts?}`, `notificationState`, `statusState`, `serverInfo`, `srvCaps`.
**Acks verified live (daemon mode, the default):** `getShells` → `{platform, shells[]}` and `shells` is **empty off Windows** (the host just uses `$SHELL`); `getSessions` → array of `{id, name, createdAt, restored, shellId, shellLabel, cwd, workspaceId, workspacePath, groupId, agent}`; `createSession {name, cwd}` → `{success, sessionId:"session-<ms>", shellLabel}`; `joinSession {sessionId, cols, rows}` → `{success, name, cwd, total, replaySize}` — **no `seq` in daemon mode** (the `{success, name, cwd, seq}` shape only comes from the non-daemon path), so a client learns the live position from `peekSeq`; `peekSeq {sessionId}` → `{seq}`; `deleteSession <id>` acknowledges. After a reconnect the session still exists (PTY daemon), `joinSession` reports `replaySize > 0`, replays scrollback as `output {replay:true}` and `peekSeq` is ≥ the last seq seen before the drop. Live `seq` values are contiguous (+1); `requestGap {sessionId, fromSeq, toSeq}` re-sends the identical bytes with `gap:true`.
- Sessions live in a PTY **daemon** reachable over a unix socket, so they survive host restarts.
- **Sequencing**: every live `output` slice carries a contiguous `seq`; replay on (re)join carries the current seq so the client can resync; gaps are detected by the client and filled with `requestGap` (host keeps a per-session ring of recent chunks). `peekSeq` lets a returning client check for loss without waiting for new output. Terminal bytes are UTF-8 PTY output; the iOS terminal view (SwiftTerm) is fed `data` directly.

## 10. File explorer (`host/features/fileExplorer`) — path jail in `pathGuard.js`
Events client → host: `getFileTree`, `getFiles`, `readFile`, `writeFile`, `readImage`, `readMedia`, `streamMedia:start`, `createItem`, `copyItem`, `renameItem`, `deleteItem`, `searchFiles`, `searchInFiles`, `replaceInFiles`, `watchDir`, `unwatchDir`, `getSystemInfo`, `openInTerminal`, `revealInOS`, `preview:start|end`, git: `gitStatus`, `gitDiff`, `gitLog`, `gitAdd`, `gitCommit`, `gitDiscard`, `gitReset`, `gitPull`, `gitPush`, `gitBranch*`, `gitWorktree*`, `gitScanRepos`, `gitRefreshRepos`, `gitChangedCount`, `gitFileStatus`, `gitShowMedia`.
Transfers: `upload:start|end|cancel`, `download:start|cancel`; host emits `upload:ack|done|error`, `download:done|error`, `fileChange`.
- **File frame** on `file-bin` / file DataChannel: `[uploadId u32 LE][offset u32 LE][payload]` (8-byte header).
- Everything must stay inside the host's path jail; the Swift client must not assume absolute paths outside it.

## 11. Remote desktop and mobile mirroring
### 11a. Desktop (`host/features/remote`) — tiles, not video
- Client → host: `get-screen-dimensions`, `request-screen`, `request-screen-with-hashes`, `start-streaming`, `stop-streaming`, `select_monitor {index}`, `boost-stream`, `tile-ack`, `set-focus`; input: `mouse-move`, `mouse-click`, `mouse-press`, `mouse-release`, `mouse-drag-select`, `scroll`, `key-press`, `type-text`; lock screen: `get-unlock-state`, `desktop-unlock`, `desktop-switch`.
- Host → client: `screen-dimensions {width, height, tileWidth, …}`, `remote:ready`, `remote:unavailable`, `unlock-result`, and frames on `tiles-bin-v2`.
- **Frame (batch)**: `[u32 LE tileCount][f64 **BE** timestamp]` then `tileCount` tiles. The mixed endianness is the real wire format.
- **Tile**: 28-byte little-endian header `tileIndex, x, y, width, height, imageSize, hash` (7 × u32) followed by `imageSize` bytes of image. macOS: WebP, tile 128 px; Windows: JPEG, tile 256 px; Linux: WebP, tile 256 px. Quality 50 by default, adaptive tiers up to 85 with output scale 0.25–1.0.
- `hash` is a per-tile change checksum (sampled grid); `request-screen-with-hashes` lets a reconnecting client send known hashes so only changed tiles are resent.
- **Flow control**: at most `ackWindow = 2` frames in flight, cleared by `tile-ack` (or a per-frame timeout 1500 ms). DataChannel is unordered (`dcOrdered:false`), reliable, ≤ 32 tiles per frame, chunk size 8, max message 65536 B (fragmented via §2).
- iOS decode: WebP is natively decodable by ImageIO on iOS 14+; JPEG too. Composite tiles into a canvas at `(x,y)`; swap canvas on `screen-dimensions`.
### 11b. Android emulator mirroring (`host/features/mobile`) — H.264 over the file channel
- scrcpy server 3.1, defaults `maxSize 1280`, `bitRate 12 Mbps`, `maxFps 60`, `keyFrameInterval 1`.
- Events (bus): `mobile:list|start|stop|input|rotate|screenshot|install|launch|logcat*|avd*|sdk*|image*|…` (40+; AVD and SDK management included).
- **Mobile frame** (big-endian) multiplexed on the file channel: `[magic u32 = 0xFFFFFFFF][frameSeq u32][chunkIdx u16][chunkCount u16][flags u8 (KEY=1, CONFIG=2)][reserved u8][ptsMs u32][payload]`, 18-byte header. `magic` occupies the file frame's `uploadId` slot with a value upload ids never reach. Reassemble chunks by `frameSeq`; decode H.264 access units with VideoToolbox.
- No iOS Simulator streaming exists in the host (see §0).
### 11c. Browser streaming (`host/features/browser`)
Reuses the tile format verbatim over channel `browser` / event `browser:tiles-bin`. Details **OPEN**.

## 11c2. Native client behaviour (verified with socket.io-client-swift 16.1.1)
- Handshake `auth` is carried in the Socket.IO CONNECT packet and arrives in the host's `socket.handshake.auth` unchanged (nested objects such as `keyTailSealed` included). `connectionMode`, which the web client sends, is never read by the host and is omitted.
- Order that works: connect → emit `caps {binOut:true}` → emit `device:clientReady`. Anything emitted before the connect callback is dropped by the library.
- A native client sends `Origin: ws://<host>:<port>`; the host's loopback fast path accepts only `http://` UI origins, so such a client always gets `device:pendingApproval` and waits for the host's user. The host's own UI approves through `GET /api/device/pending` → `{pending:[{socketId, deviceId, ip, …}]}` and `POST /api/device/approve {socketId}` → `{ok}` (localhost-only routes). After approval the device is remembered (`approvedDevices.json`): the next connection skips the prompt. Observed state sequence for a client: `connecting → awaitingHostApproval → admitted` the first time, `connecting → admitted` afterwards.
- `device:approved` and `terminal:ready` can arrive in either order relative to each other; a client must wait for both.

## 11d. Verified by live interop
`node shared/tools/e2e-sandbox.mjs --swift-cli ios/VibeProtocol/.build/debug/vibe-protocol-cli` starts a real host in a throw-away HOME (remote off, no tunnel, dead worker URL) and drives it with a Node Socket.IO client: wrong tail → `mismatch`; plain, Node-sealed and **Swift-sealed** tails admitted; wrong-info Swift seal refused; 20 s `proof-timeout`; pre-admission events blocked; terminal create/join/input/output/resize/peekSeq/requestGap/reconnect/replay/delete; fp2 agreement between Swift and the host. 41 checks, and it fails if any AI-tool config in the real home changes. Not yet covered: pairing by one-time code (needs a backend for `temp-key`), RTC, file explorer, remote-desktop tiles. The Swift client (`ios/VibeTransport`) has its own 6 live-host tests with the same sandbox (`run-with-host.mjs`), passing on macOS and on an iOS 26.2 simulator.

## 12. OPEN — not read yet
- `ProtocolManager` negotiation details beyond §1/§2 (how `caps` fields map to behaviour; `prefer` config), `WebRtcProtocol` offer/answer **message shapes, DataChannel labels and options**, and the web `LocalFirstAdapter` (direct LAN carrier, no tunnel).
- Payload shapes of `serverInfo`, `getSessions`, `getShells`, `getWorkspaces`, `tunnel:updated`.
- Features not needed for the core cut: AI handlers (`setupAiHandlers`), jarvis, browserUse, clipboard, quota tracker, background jobs, artifact preview server (`x-9vibe-session`), codespace/WebDAV, `iap/*`, `ota/*`, `admin/*`.
- Client-side trust store format (`deviceTrust.js`) and the fp2 verification UX.
