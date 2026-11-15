// What the browser does with host keys from the backend, and where the pairing TAIL may travel.
// The failure class here is ORDER (a check that runs after the secret already left), so the main
// tests drive acceptConnectResponse with recording dependencies and assert what was NOT done.
// Run: cd web && node --import ./test/loader-alias.mjs test/connectTrust.test.mjs
import assert from "node:assert/strict";
import crypto from "node:crypto";

// Browser globals the trust store reads; must exist before the modules are imported.
const store = () => { const m = new Map(); return { getItem: (k) => (m.has(k) ? m.get(k) : null), setItem: (k, v) => m.set(k, String(v)), removeItem: (k) => m.delete(k) }; };
globalThis.window = globalThis;
globalThis.localStorage = store();
globalThis.sessionStorage = store();

const { decideHostKeys, acceptConnectResponse, connectRequestBody, connectTrustMessageKey, isAnchored, CONNECT_TRUST_ERROR } = await import("../shared/transport/lib/connectTrust.js");
const { sealTail, hostFp2Of, pairingCheckOf } = await import("../shared/transport/lib/tailSeal.js");
const hostNode = await import("../../host/lib/tailSeal.js");
const trustMod = await import("../shared/transport/lib/deviceTrust.js");
const { freshAuth } = await import("../shared/transport/adapters/freshAuth.js");
const { connectTrustDeps } = await import("../shared/transport/lib/connectTrustDeps.js");
const { unsealTail } = await import("../../host/lib/tailSeal.js");

let pass = 0, fail = 0;
const test = async (name, fn) => {
  try { globalThis.localStorage = store(); globalThis.sessionStorage = store(); await fn(); pass++; console.log(`  ✓ ${name}`); }
  catch (e) { fail++; console.error(`  ✗ ${name}\n    ${e.message}`); }
};

const raw32 = (k) => k.export({ type: "spki", format: "der" }).subarray(-32).toString("base64");
const newHost = () => {
  const x = crypto.generateKeyPairSync("x25519"), ed = crypto.generateKeyPairSync("ed25519");
  return { xPriv: x.privateKey, ed: raw32(ed.publicKey), x: raw32(x.publicKey) };
};
const HOST = newHost();
const OTHER = newHost();               // what a substituting backend would return
const HEAD = "sk-abcd1234-qrstuvwx";
const TAIL = "mnpqrstu";
const FP2 = await hostFp2Of(HOST.ed, HOST.x);            // unkeyed: what a pin stores
const PTAIL = "ZZ";                                      // a pairing code's 2-character tail
const CHECK = await pairingCheckOf(PTAIL, HOST.ed, HOST.x); // keyed: the last 2 characters of the code
const decide = (o) => decideHostKeys({ pairingCheck: pairingCheckOf, fingerprint: hostFp2Of, tail: PTAIL, ...o });
const keysOf = (h) => ({ ed: h.ed, x: h.x });

// Recording dependencies: what was written, sealed and sent, in order.
const recorder = (over = {}) => {
  const calls = [];
  const trust = {};
  return {
    calls,
    deps: {
      getTrust: (h) => trust[h] || null,
      setTrust: (h, p) => { calls.push(["setTrust", h, p]); trust[h] = { ...(trust[h] || {}), ...p }; },
      pairingCheck: pairingCheckOf,
      fingerprint: hostFp2Of,
      sealTail: async (t, k) => { calls.push(["sealTail"]); return sealTail(t, k); },
      verifyKey: async (url, body) => { calls.push(["verifyKey", url, body]); return true; },
      ...over
    },
    trust
  };
};
const connectData = (h, extra = {}) => ({ tunnelUrl: "https://tunnel.example", hostKeys: keysOf(h), ...extra });
const sent = (calls) => calls.filter((c) => c[0] === "verifyKey" || c[0] === "sealTail");

console.log("Suite 1: decideHostKeys");

await test("a code's fp2 that matches the returned keys pins them", async () => {
  const d = await decide({ trust: null, codeFp2: CHECK, hostKeys: keysOf(HOST) });
  assert.equal(d.action, "pin");
  assert.deepEqual(d.keys, { hostPubKey: HOST.ed, hostSealKey: HOST.x, fp2: FP2 }, "the pin stores the UNKEYED fingerprint, not the code's secret-dependent value");
});
await test("a substituted key pair is refused (the attack the fp2 exists for)", async () => {
  const d = await decide({ trust: null, codeFp2: CHECK, hostKeys: keysOf(OTHER) });
  assert.deepEqual([d.action, d.reason], ["refuse", CONNECT_TRUST_ERROR.fp2Mismatch]);
});
await test("a code with fp2 and no keys from the backend is refused, not trusted blind", async () => {
  for (const hostKeys of [null, undefined, {}, { ed: HOST.ed }, { ed: HOST.ed, x: null }]) {
    const d = await decide({ trust: null, codeFp2: CHECK, hostKeys });
    assert.deepEqual([d.action, d.reason], ["refuse", CONNECT_TRUST_ERROR.keysMissing], JSON.stringify(hostKeys));
  }
});
await test("fp2 is compared against BOTH keys: right ed with a substituted x is refused", async () => {
  const d = await decide({ trust: null, codeFp2: CHECK, hostKeys: { ed: HOST.ed, x: OTHER.x } });
  assert.equal(d.action, "refuse");
});
await test("a pinned host keeps being accepted with the same keys and refused with different ones", async () => {
  const trust = { hostPubKey: HOST.ed, hostSealKey: HOST.x, fp2: FP2 };
  assert.equal((await decide({ trust, codeFp2: null, hostKeys: keysOf(HOST) })).action, "keep");
  const changed = await decide({ trust, codeFp2: null, hostKeys: keysOf(OTHER) });
  assert.deepEqual([changed.action, changed.reason], ["refuse", CONNECT_TRUST_ERROR.keysChanged]);
  const edOnly = await decide({ trust, codeFp2: null, hostKeys: { ed: HOST.ed, x: OTHER.x } });
  assert.equal(edOnly.action, "refuse", "same ed with a different x is still a change");
  const none = await decide({ trust, codeFp2: null, hostKeys: null });
  assert.equal(none.action, "refuse", "a pinned host whose keys vanish is not trusted blind");
});
await test("re-pairing: a fresh code whose fp2 matches replaces the pin (recovery after a host reinstall)", async () => {
  const trust = { hostPubKey: OTHER.ed, hostSealKey: OTHER.x, fp2: await hostFp2Of(OTHER.ed, OTHER.x) };
  const d = await decide({ trust, codeFp2: CHECK, hostKeys: keysOf(HOST) });
  assert.equal(d.action, "pin");
});
await test("no anchor and no fp2 = trust on first use, as before (documented gap, not a refusal)", async () => {
  const d = await decide({ trust: { tail: "xx" }, codeFp2: null, hostKeys: keysOf(OTHER) });
  assert.equal(d.action, "tofu");
  assert.deepEqual(d.keys, { hostSealKey: OTHER.x, hostPubKey: OTHER.ed });
  assert.equal(isAnchored({ hostPubKey: HOST.ed, hostSealKey: HOST.x }), false, "keys without fp2 are not an anchor");
});

console.log("Suite 1b: the check is keyed with the tail (a backend that knows both public keys cannot prepare a swap)");

// A backend's best move: it knows the real public keys, so it grinds a substitute pair until the UNKEYED fingerprint
// matches. Against the unkeyed check that took ~100 ms and always worked. Retry only when the substitute happens to
// pass by chance (1 in 1024) so the assertion is deterministic in practice.
const grind = async (matches) => {
  for (let i = 0; i < 200000; i++) {
    const h = newHost();
    if (await matches(h)) return h;
  }
  throw new Error("grind did not converge");
};

await test("a substitute pair ground to the old UNKEYED fingerprint is now refused", async () => {
  for (let round = 0; round < 3; round++) {
    const fake = await grind(async (h) => (await hostFp2Of(h.ed, h.x)) === FP2 && (await pairingCheckOf(PTAIL, h.ed, h.x)) !== CHECK);
    const d = await decide({ trust: null, codeFp2: CHECK, hostKeys: keysOf(fake) });
    assert.deepEqual([d.action, d.reason], ["refuse", CONNECT_TRUST_ERROR.fp2Mismatch]);
  }
});
await test("a substitute pair ground for a GUESSED tail is refused when the guess is wrong", async () => {
  const guess = "KQ";                       // the backend cannot see PTAIL; it has to guess
  const target = await pairingCheckOf(PTAIL, HOST.ed, HOST.x);
  const fake = await grind(async (h) => (await pairingCheckOf(guess, h.ed, h.x)) === target && (await pairingCheckOf(PTAIL, h.ed, h.x)) !== target);
  const d = await decide({ trust: null, codeFp2: CHECK, hostKeys: keysOf(fake) });
  assert.equal(d.action, "refuse");
});
await test("the check depends on the tail, on both keys, and not on the tail's case", async () => {
  const seen = new Set();
  for (const t of ["AB", "AC", "AD", "AE", "AF", "AG", "AH", "AJ"]) seen.add(await pairingCheckOf(t, HOST.ed, HOST.x));
  assert.ok(seen.size >= 5, `eight different tails gave only ${seen.size} different checks`);
  assert.equal(await pairingCheckOf("zz", HOST.ed, HOST.x), await pairingCheckOf("ZZ", HOST.ed, HOST.x));
  assert.notEqual(await pairingCheckOf("ZZ", HOST.ed, OTHER.x), CHECK);
  assert.equal(await pairingCheckOf("", HOST.ed, HOST.x), null, "no tail, no check");
});
await test("web, host and the golden vectors agree on the check (Swift reads the same file)", async () => {
  const { readFileSync } = await import("node:fs");
  const v = JSON.parse(readFileSync(new URL("../../shared/vectors/9vibe/pairingcheck.json", import.meta.url), "utf8"));
  assert.equal(v.label, "9vibe-pairing-check-v1");
  assert.ok(v.rows.length >= 8);
  for (const r of v.rows) {
    assert.equal(await pairingCheckOf(r.tail, r.ed, r.x), r.check, `web: ${r.name}`);
    assert.equal(hostNode.pairingCheckOf(r.tail, r.ed, r.x), r.check, `host: ${r.name}`);
  }
});

await test("a code minted the OLD way (unkeyed fingerprint as its check) is refused even with the genuine keys", async () => {
  // This is what separates "compares the keyed check" from "compares something else": the genuine keys, a well-formed code,
  // and the only thing wrong is that its last two characters are the old unkeyed value. (Skip a host where the two coincide.)
  let tested = 0;
  for (let i = 0; i < 40 && tested < 12; i++) {
    const h = newHost();
    const oldStyle = await hostFp2Of(h.ed, h.x);
    if (oldStyle === (await pairingCheckOf(PTAIL, h.ed, h.x))) continue;
    tested++;
    const d = await decide({ trust: null, codeFp2: oldStyle, hostKeys: keysOf(h) });
    assert.deepEqual([d.action, d.reason], ["refuse", CONNECT_TRUST_ERROR.fp2Mismatch], "old-format code");
    const ok = await decide({ trust: null, codeFp2: await pairingCheckOf(PTAIL, h.ed, h.x), hostKeys: keysOf(h) });
    assert.equal(ok.action, "pin", "control: the same host with a new-format code is accepted");
  }
  assert.equal(tested, 12);
});

console.log("Suite 2: acceptConnectResponse order");

await test("fp2 mismatch: no trust write, no seal, and NOTHING sent to the backend's tunnel URL", async () => {
  const r = recorder();
  const out = await acceptConnectResponse({ head: HEAD, tempKey: "ABC126", tail: PTAIL, fp2: CHECK, data: connectData(OTHER) }, r.deps);
  assert.deepEqual(out, { ok: false, error: CONNECT_TRUST_ERROR.fp2Mismatch });
  assert.deepEqual(r.calls, [], "no write and no request may happen after a refusal");
});
await test("keys missing with an fp2 in the code: same, nothing happens", async () => {
  const r = recorder();
  const out = await acceptConnectResponse({ head: HEAD, tempKey: "ABC126", tail: PTAIL, fp2: CHECK, data: { tunnelUrl: "https://tunnel.example", hostKeys: null } }, r.deps);
  assert.equal(out.ok, false);
  assert.deepEqual(r.calls, []);
});
await test("pinned host answered with other keys: refused, pin untouched, nothing sent", async () => {
  const r = recorder();
  r.trust[HEAD] = { tail: TAIL, hostPubKey: HOST.ed, hostSealKey: HOST.x, fp2: FP2 };
  const out = await acceptConnectResponse({ head: HEAD, tempKey: null, tail: TAIL, fp2: null, data: connectData(OTHER) }, r.deps);
  assert.deepEqual(out, { ok: false, error: CONNECT_TRUST_ERROR.keysChanged });
  assert.deepEqual(r.calls, []);
  assert.equal(r.trust[HEAD].hostPubKey, HOST.ed, "the pin is still the old key");
});
await test("accepted by fp2: sealing works before the pin is written, the pin is written BEFORE anything is sent, and the tail goes out sealed only", async () => {
  const r = recorder();
  const out = await acceptConnectResponse({ head: HEAD, tempKey: "ABC126", tail: PTAIL, fp2: CHECK, data: connectData(HOST) }, r.deps);
  assert.deepEqual(out, { ok: true, verified: true });
  assert.deepEqual(r.calls.map((c) => c[0]), ["sealTail", "setTrust", "verifyKey"]);
  const body = r.calls[2][2];
  assert.equal("tail" in body, false, "no plain tail field in the request");
  assert.equal(JSON.stringify(body).includes(PTAIL), false, "the tail text does not appear in the request");
  assert.equal(body.tempKey, "ABC126");
  assert.equal(unsealTail(body.keyTailSealed, HOST.xPriv), PTAIL, "only the real host can read it (host implementation opens it)");
  assert.equal(r.calls[2][1], "https://tunnel.example");
});
await test("an attacker-chosen tunnel URL with GENUINE keys still never receives the tail in clear", async () => {
  const r = recorder();
  await acceptConnectResponse({ head: HEAD, tempKey: "ABC126", tail: PTAIL, fp2: CHECK, data: connectData(HOST, { tunnelUrl: "https://evil.example" }) }, r.deps);
  const bodies = r.calls.filter((c) => c[0] === "verifyKey").map((c) => JSON.stringify(c[2]));
  assert.equal(bodies.length, 1);
  assert.equal(bodies[0].includes(PTAIL), false);
  assert.equal(unsealTail(r.calls.find((c) => c[0] === "verifyKey")[2].keyTailSealed, OTHER.xPriv), null, "and a different key cannot open it");
});
await test("verified key but this browser cannot seal: refused up front, nothing written, nothing sent", async () => {
  const r = recorder({ sealTail: async () => null });
  const out = await acceptConnectResponse({ head: HEAD, tempKey: "ABC126", tail: PTAIL, fp2: CHECK, data: connectData(HOST) }, r.deps);
  assert.deepEqual(out, { ok: false, error: CONNECT_TRUST_ERROR.sealUnsupported });
  assert.deepEqual(r.calls, [], "no pin that can never be used, and no plain tail");
});
await test("a browser that cannot compute fp2 gets its own message, not 'the server may be attacking you'", async () => {
  const d = await decide({ trust: null, codeFp2: CHECK, hostKeys: keysOf(HOST), pairingCheck: async () => null });
  assert.deepEqual([d.action, d.reason], ["refuse", CONNECT_TRUST_ERROR.fp2Unavailable]);
  assert.notEqual(connectTrustMessageKey(CONNECT_TRUST_ERROR.fp2Unavailable), connectTrustMessageKey(CONNECT_TRUST_ERROR.fp2Mismatch));
});
await test("every refusal marker has a message key", () => {
  for (const m of ["fp2Mismatch", "keysMissing", "keysChanged", "fp2Unavailable", "sealUnsupported"]) {
    assert.match(connectTrustMessageKey(CONNECT_TRUST_ERROR[m]) || "", /^login\./, m);
  }
  assert.equal(connectTrustMessageKey(CONNECT_TRUST_ERROR.wrongTail), null);
});
await test("a wrong tail is reported as such after the keys were accepted", async () => {
  const r = recorder({ verifyKey: async () => false });
  const out = await acceptConnectResponse({ head: HEAD, tempKey: "ABC126", tail: PTAIL, fp2: CHECK, data: connectData(HOST) }, r.deps);
  assert.deepEqual(out, { ok: false, error: CONNECT_TRUST_ERROR.wrongTail });
});
await test("an unreachable host (verdict null) does not fail the login", async () => {
  const r = recorder({ verifyKey: async () => null });
  assert.equal((await acceptConnectResponse({ head: HEAD, tempKey: "ABC126", tail: PTAIL, fp2: CHECK, data: connectData(HOST) }, r.deps)).ok, true);
});
await test("legacy path (no fp2, never pinned): plain tail pre-check as before, flagged unverified", async () => {
  const r = recorder();
  const out = await acceptConnectResponse({ head: HEAD, tempKey: "ABC126", tail: TAIL, fp2: null, data: connectData(HOST) }, r.deps);
  assert.deepEqual(out, { ok: true, verified: false });
  assert.deepEqual(r.calls[1][2], { tail: TAIL, tempKey: "ABC126" });
});

console.log("Suite 2a: the real dependency wiring (the set the login hook uses)");

const realDeps = (verifyKey) => connectTrustDeps(verifyKey);
await test("real wiring: genuine keys and a new-format code are accepted, pinned with the UNKEYED fingerprint, tail sent sealed", async () => {
  const seen = [];
  const out = await acceptConnectResponse({ head: HEAD, tempKey: "ABC126", tail: PTAIL, fp2: CHECK, data: connectData(HOST) },
    realDeps(async (url, body) => { seen.push(body); return true; }));
  assert.deepEqual(out, { ok: true, verified: true });
  assert.deepEqual(trustMod.getTrust(HEAD), { hostPubKey: HOST.ed, hostSealKey: HOST.x, fp2: FP2 });
  assert.equal(seen.length, 1);
  assert.equal(unsealTail(seen[0].keyTailSealed, HOST.xPriv), PTAIL);
});
await test("real wiring: a ground substitute pair is refused, nothing is stored and nothing is sent", async () => {
  const seen = [];
  const fake = await grind(async (h) => (await hostFp2Of(h.ed, h.x)) === FP2 && (await pairingCheckOf(PTAIL, h.ed, h.x)) !== CHECK);
  const out = await acceptConnectResponse({ head: HEAD, tempKey: "ABC126", tail: PTAIL, fp2: CHECK, data: connectData(fake) },
    realDeps(async (url, body) => { seen.push(body); return true; }));
  assert.deepEqual(out, { ok: false, error: CONNECT_TRUST_ERROR.fp2Mismatch });
  assert.equal(trustMod.getTrust(HEAD), null);
  assert.deepEqual(seen, []);
});
await test("real wiring: an old-format code is refused with the genuine keys", async () => {
  const out = await acceptConnectResponse({ head: HEAD, tempKey: "ABC126", tail: PTAIL, fp2: FP2, data: connectData(HOST) }, realDeps(async () => true));
  assert.deepEqual(out, { ok: false, error: CONNECT_TRUST_ERROR.fp2Mismatch });
});

console.log("Suite 2b: what the backend is sent");

await test("/api/connect gets the routing values only: never the tail, never fp2", () => {
  const body = connectRequestBody({ token: "ABC126", tempKey: "ABC126", tail: TAIL, fp2: FP2, apiKey: undefined });
  assert.deepEqual(body, { apiKey: null, token: "ABC126", tempKey: "ABC126" }, "same shape the old spread produced, minus tail and fp2");
  const text = JSON.stringify(connectRequestBody({ apiKey: `${HEAD}-${TAIL}`, tail: TAIL, fp2: FP2 }));
  assert.equal(text.includes(TAIL), false, "a full key is cut to its HEAD");
  assert.equal(text.includes(FP2), false);
  assert.deepEqual(JSON.parse(text), { apiKey: HEAD });
});

console.log("Suite 3: other writers must not erase the pin");

await test("forgetRejectedTail drops the tail and keeps the pinned keys", () => {
  trustMod.setTrust(HEAD, { tail: TAIL, hostPubKey: HOST.ed, hostSealKey: HOST.x, fp2: FP2 });
  trustMod.forgetRejectedTail(HEAD);
  assert.deepEqual(trustMod.getTrust(HEAD), { hostPubKey: HOST.ed, hostSealKey: HOST.x, fp2: FP2 });
  trustMod.setTrust("ABC126", { tail: "ZZ" });
  trustMod.forgetRejectedTail("ABC126");
  assert.equal(trustMod.getTrust("ABC126"), null, "an entry that held only a tail is removed");
});
await test("seal-unreadable from the tunnel does not downgrade a pinned host to a plain tail", () => {
  trustMod.setTrust(HEAD, { hostPubKey: HOST.ed, hostSealKey: HOST.x, fp2: FP2 });
  const pm = { _auth: { apiKey: HEAD } };
  assert.equal(trustMod.handleDeviceAuthEvent(pm, "device:tailRejected", { reason: "seal-unreadable" }), true);
  assert.equal(trustMod.getTrust(HEAD).hostSealKey, HOST.x, "the sealing key stays");
});
await test("seal-unreadable for a host that was never pinned keeps the old fallback", () => {
  trustMod.setTrust(HEAD, { hostPubKey: HOST.ed, hostSealKey: HOST.x });
  trustMod.handleDeviceAuthEvent({ _auth: { apiKey: HEAD } }, "device:tailRejected", { reason: "seal-unreadable" });
  assert.equal(trustMod.getTrust(HEAD).hostSealKey, null);
});

console.log("Suite 4: freshAuth seals in a pairing session");

await test("pairing session: the tail is filed under the code, the pinned key under the HEAD; the handshake still seals", async () => {
  trustMod.setTrust(HEAD, { hostPubKey: HOST.ed, hostSealKey: HOST.x, fp2: FP2 });
  trustMod.setTrust("ABC126", { tail: "ZZ" });
  const auth = await freshAuth({ apiKey: HEAD, tempKey: "ABC126" }, "ws");
  assert.equal(auth.keyTail, undefined, "no plain tail in the handshake");
  assert.equal(unsealTail(auth.keyTailSealed, HOST.xPriv), "ZZ");
});
await test("pinned host and sealing fails: NO tail at all, on the handshake path (and so on the RTC proof path)", async () => {
  trustMod.setTrust(HEAD, { tail: TAIL, hostPubKey: HOST.ed, hostSealKey: "AAAA", fp2: FP2 });  // a key that no longer imports
  const auth = await freshAuth({ apiKey: HEAD }, "ws");
  assert.deepEqual([auth.keyTail, auth.keyTailSealed], [undefined, undefined]);
});
await test("a host that was never pinned and cannot be sealed to still gets the plain tail (old behaviour)", async () => {
  trustMod.setTrust(HEAD, { tail: TAIL, hostSealKey: "AAAA" });
  assert.equal((await freshAuth({ apiKey: HEAD }, "ws")).keyTail, TAIL);
});
await test("API-key login with a pinned host seals; with no pinned key it is plain (unchanged)", async () => {
  trustMod.setTrust(HEAD, { tail: TAIL, hostPubKey: HOST.ed, hostSealKey: HOST.x, fp2: FP2 });
  assert.equal(unsealTail((await freshAuth({ apiKey: HEAD }, "ws")).keyTailSealed, HOST.xPriv), TAIL);
  globalThis.localStorage = store();
  trustMod.setTrust(HEAD, { tail: TAIL });
  const plain = await freshAuth({ apiKey: HEAD }, "ws");
  assert.deepEqual([plain.keyTail, plain.keyTailSealed], [TAIL, undefined]);
});

console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
