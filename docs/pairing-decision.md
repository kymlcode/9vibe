# Pairing: how the app knows it is talking to the right computer (decision, 2026-11-15)

**Problem.** A one-time code names a computer only through the backend (6-character temp key). The backend then returns the
computer's public keys. If the app believed them, a compromised or impersonated backend could hand over its own keys; the
app would seal the key tail to the attacker and the attacker would be "the computer". Upstream 9remote's web client accepts
the keys on first use (trust on first use) and never wired the 2-character fingerprint (`hostFp2Of`) that exists in its code.

**What the other projects do.** 9remote: trust the backend on first use. Vibe42: scan a QR and trust it. Both are "just scan",
and neither protects against the backend.

**Decision.** Keep "just scan or type one code", but make the code carry the check. The host appends FP2 (2 characters over a
hash of both its public keys) to the code it shows: `tempKey(6) + tail(2) + fp2(2)`. The backend never sees tail or fp2. The app
computes FP2 over the keys the backend returns and refuses a mismatch before sending anything to anyone. After pairing both keys
are pinned; every later login resolves the new address through the backend and requires exactly the pinned keys.

**Why not something stronger now.** A longer fingerprint or a signature chain would need either a longer code to type or a
trusted key distribution we do not have. 10 bits is a tripwire: a blind substitute passes 1 in 1024 and every failure is shown
to the person. The QR carries the same 10 characters, so scanning gives the same protection as typing, with no extra step.

**Consequences.**
- Hosts built before this change (8-character codes) cannot be paired by the iOS app; the app says so. The host is ours, so this is an update, not a loss.
- The web client does not verify FP2 yet (TOFU). Wiring it is a follow-up; the parser already accepts the longer code.
- The code is a one-time secret with ONE guess: a wrong tail burns it. Anyone who can read the screen while it is shown can use it.
- Re-pairing the same computer (new keys after a reinstall) replaces the old entry; a silent key change on a paired computer is refused.

Tests: `shared/tools/backend-stub.test.mjs`, `web/test/parsePairingInput.test.mjs`, `ios/VibeProtocol/.../PairingInputTests`,
`ios/VibeTransport/.../PairingFlowTests` + live tests, `ios/App/Tests/PairingTests`, UI tests (see `docs/ios-app.md`).
