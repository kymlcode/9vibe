# Pairing: how the app knows it is talking to the right computer (decision, 2026-11-15)

**Problem.** A one-time code names a computer only through the backend (6-character temp key). The backend then returns the
computer's public keys. If the app believed them, a compromised or impersonated backend could hand over its own keys; the
app would seal the key tail to the attacker and the attacker would be "the computer". Upstream 9remote's web client accepts
the keys on first use (trust on first use) and never wired the 2-character fingerprint (`hostFp2Of`) that exists in its code.

**What the other projects do.** 9remote: trust the backend on first use. Vibe42: scan a QR and trust it. Both are "just scan",
and neither protects against the backend.

**Decision.** Keep "just scan or type one code", but make the code carry the check. The host appends a check (2 characters,
called `fp2` in code; first built as an unkeyed hash of both public keys, now keyed with the tail, see "Fix" below) to the code it
shows: `tempKey(6) + tail(2) + check(2)`. The backend never sees tail or check. The app computes the check over the keys the
backend returns, with the tail from the code, and refuses a mismatch before sending anything to anyone. After pairing both keys
are pinned; every later login resolves the new address through the backend and requires exactly the pinned keys.

**Why not something stronger now.** A longer fingerprint or a signature chain would need either a longer code to type or a
trusted key distribution we do not have. The QR carries the same 10 characters, so scanning gives the same protection as typing,
with no extra step.

**What the unkeyed fp2 did not protect against (found by review 2026-11-15, reproduced the same day; fixed the same day, see "Fix" below).** FP2 was 10 bits of a hash of the two
public keys and has no secret input. The backend stores both public keys (the host registers them, `/api/connect` returns them),
so it can compute the genuine FP2 and search for a substitute key pair with the same value: about 1000 tries, 51 to 165 ms
measured. The earlier claim here that a substitute "passes 1 in 1024" and "every failure is shown to the person" holds only for a
backend that does NOT know the real keys. Against one that does, the check as built is a typo and accident detector, not a
defence. The same holds for upstream's own fp2, which is why upstream's design relied on a property it does not have ("two
characters read off the agent's own screen, the one channel the server cannot reach": the channel is private, the inputs are
not secret). A web page is also served by the same backend, so the web check could never defend against a malicious Worker, only
against a tampered API or database answer. What does hold today: the tail is never sent to the backend by the web client (since
this change), and it only travels sealed to a key that matched the code.

**Consequences.**
- Hosts built before this change (8-character codes) cannot be paired by the iOS app; the app says so. The host is ours, so this is an update, not a loss.
- The web client verifies FP2 too (`web/shared/transport/lib/connectTrust.js`, tests `web/test/connectTrust.test.mjs`). It differs from iOS in one way, deliberately: an 8-character code, or a host that was never paired with a 10-character code, stays trust-on-first-use (iOS refuses those). Reason: older hosts and existing browser sessions would otherwise lock out; the cost is that the protection only exists for hosts paired with a new code. Owner decision to revisit: refuse FP2-less codes in the web client as well once older hosts are gone.
- Checking the keys was not enough on its own. Two paths still sent the tail in clear to an address the backend chose (the pre-login `/api/verify-key` check, and the handshake of a pairing session because the sealing key was looked up under the wrong entry); both are fixed, and `/api/verify-key` now accepts a sealed tail. A rejection arriving over the tunnel can no longer erase the pin or push a pinned host to a plain tail.
- Known gap left alone: for a host that is NOT pinned (TOFU), `device:tailRejected seal-unreadable` still makes the web client retry with a plain tail, so whoever terminates the tunnel can force that downgrade.
- The code is a one-time secret with ONE guess: a wrong tail burns it. Anyone who can read the screen while it is shown can use it.
- Re-pairing the same computer (new keys after a reinstall) replaces the old entry; a silent key change on a paired computer is refused.

Tests: `shared/tools/backend-stub.test.mjs`, `web/test/parsePairingInput.test.mjs`, `ios/VibeProtocol/.../PairingInputTests`,
`ios/VibeTransport/.../PairingFlowTests` + live tests, `ios/App/Tests/PairingTests`, UI tests (see `docs/ios-app.md`).

**Fix (2026-11-15): the check in the code is keyed with the tail.** `check = HMAC-SHA256(key = upper(tail), msg = label || both keys)`,
first two bytes mapped to the same alphabet (`shared/protocol.md` section 5). The tail is a secret the backend never sees (it is
minted on the host, typed or scanned on the client, and no client sends it to the backend), so the backend, which holds both
public keys, cannot choose a substitute pair that passes for sure. The tail has 34 x 34 = 1156 values and the check 32 x 32 = 1024,
so a pair prepared in advance passes for about one tail in a thousand by luck, and an attacker can search for pairs that pass for
MORE tails: measured by review, one pair covering 7 of 1156 tails (0.6%) after 20 s on one core, estimated about 1% with more
compute (estimate, not run). So the honest figure is "about 1% of attempts at best", not 1 in 1024, and every miss is shown to
the person. Do not retry the same code after a mismatch message: a refused attempt burns nothing on the host (nothing reaches
it), so a retry gives a dishonest backend another independent chance with a different pair. Mint a new code instead. Same code
length, same typing, same QR. Which tests actually pin the construction (found by mutation, not assumed): the genuine-keys-accepted tests, the
"a code minted the OLD unkeyed way is refused even with the genuine keys" tests (web `connectTrust.test.mjs`, Swift
`PairingFlowTests`), and the three-way agreement on `shared/vectors/9vibe/pairingcheck.json`. The tests that grind a substitute pair
to the old unkeyed value illustrate the attack but would also pass for a client that refuses everything, so they are not what
protects the change.
Costs and limits, stated plainly:
- Still 10 bits. It is a tripwire with a secret input, not a signature. An attacker who ever sees the full code (screen, URL
  fragment, a malicious page script) can use it; and the check value leaks the tail to anyone who has it and the public keys
  (about 1000 candidates to test), so it must never be logged or stored.
- Old codes (unkeyed) are refused as a mismatch by new clients. No host has shipped, so this is a one-time update of host, web
  and iOS together.
- The web check protects against a tampered API or database answer, not a malicious Worker (it serves the page's JavaScript).
- Not changed: after pairing, nothing the host sends over WS is verified against the pinned Ed25519 key (only the RTC answer
  is). What holds: the tail is sealed to the pinned X25519 key, so the carrier cannot read it, and the backend never receives it.

**Open, not fixed (review 2026-11-15): the host id a pairing pin is stored under comes from the backend.** On a pairing login the web
client files the verified keys under `data.apiKey`, the HEAD the backend answers with (`web/shared/hooks/useAuth.js`,
`connectTrust.js`), and a fresh code replaces an existing pin by design (it is the recovery path after a host reinstall). A backend
that answers a pairing for host A with the HEAD of host B and A's genuine keys therefore replaces B's pin: B is then refused
(`host-keys-changed`) until the user pairs B again. Impact: lockout and confusion, not a leak (the tail is only ever sealed to a key
that matched a code, and the unthrottled guessing oracle that made it worse is closed). A fix needs a "replace the existing pin for
this host?" confirmation on BOTH clients, because re-pairing must keep working; the iOS client has the same shape (it takes the HEAD
from the backend's answer). Decide before the first public release.

**Not verified in a browser (2026-11-15):** nothing automated loads `web/app/login/page.js`, `AddHostModal.js`, `useAgentBus.js` or
the body of the `useAuth` hook. They were checked by reading, lint, and by the tests of the logic they call (`connectTrust`,
`freshAuth`, `deviceTrust`); the stash of the full code in `sessionStorage`, the message mapping on the login page and the
seal-unreadable session end have never run in a real page.

