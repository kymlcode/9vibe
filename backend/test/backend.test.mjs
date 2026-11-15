// Same scenarios as shared/tools/backend-stub.test.mjs, against the self-hosted backend (the unmodified web/app/api routes
// on SQLite) instead of the in-memory stand-in, with the HOST's OWN client code (cli/utils/token.js) as the caller.
// Run: node backend/test/backend.test.mjs
import assert from "node:assert/strict";
import crypto from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { test } from "node:test";

// The host reads its state dir at import time: sandbox it BEFORE importing anything from host/.
const HOME = fs.mkdtempSync(path.join(os.tmpdir(), "stub-test-"));
process.env.HOME = HOME;
process.env.VIBE9_WORKER_URL = "http://127.0.0.1:9";
fs.mkdirSync(path.join(HOME, ".9vibe", "config"), { recursive: true });
const { createBackend } = await import("../createBackend.js");
const token = await import("../../host/cli/utils/token.js");
const hostKey = await import("../../host/lib/hostKey.js");
const pairing = await import("../../host/lib/pairingCode.js");
const { pairingCheckOf } = await import("../../host/lib/tailSeal.js");

const KEY = "sk-abcd1234-qrstuvwx-mnpqrstu";
const HEAD = "sk-abcd1234-qrstuvwx";
let clock = Date.now();
// The host stamps signatures with the real clock (Date.now), and the backend refuses more than 5 minutes of drift, so the
// test clock starts at the real time and is only moved FORWARD to test expiry (host calls are done before that).
const realNow = Date.now;
Date.now = () => clock;                // host/cli/utils/token.js signs with Date.now(): keep both on the same clock
const backend = createBackend({ dbFile: ":memory:" });
const port = await backend.listen(0);
// Read-only views of the tables, shaped like the stand-in's maps so the scenarios read the same.
const sessionRow = (head) => backend.db.raw.prepare("SELECT * FROM sessions WHERE apiKey = ?").get(head);
const stub = {
  sessions: { get: sessionRow, has: (head) => !!sessionRow(head), [Symbol.iterator]: () => backend.db.raw.prepare("SELECT * FROM sessions").all().map((r) => [r.apiKey, r])[Symbol.iterator]() },
  tempKeys: { keys: () => backend.db.raw.prepare("SELECT temp_key FROM temp_keys").all().map((r) => r.temp_key)[Symbol.iterator](),
    has: (k) => !!backend.db.raw.prepare("SELECT 1 FROM temp_keys WHERE temp_key = ?").get(k),
    [Symbol.iterator]: () => backend.db.raw.prepare("SELECT * FROM temp_keys").all().map((r) => [r.temp_key, r])[Symbol.iterator]() },
  log: [],
  close: () => backend.close(),
};
const URL_ = `http://127.0.0.1:${port}`;
test.after(async () => { await stub.close(); fs.rmSync(HOME, { recursive: true, force: true }); });

const call = (method, p, body, headers = {}) => (stub.log.push({ route: `${method} ${p}`, body }), fetch(`${URL_}${p}`, {
  method, headers: { "Content-Type": "application/json", ...headers }, body: body ? JSON.stringify(body) : undefined,
}).then(async (r) => ({ status: r.status, json: await r.json().catch(() => null), headers: r.headers })));

// A second, unrelated "host": its own Ed25519 identity, signing mutations the way hostKey.js does.
function otherHost() {
  const ed = crypto.generateKeyPairSync("ed25519");
  const x = crypto.generateKeyPairSync("x25519");
  const pub = (k, t) => k.export({ type: "spki", format: "der" }).subarray(-32).toString("base64");
  const sign = (fields) => {
    const field = (v) => { const s = v == null ? "" : String(v); return `${s.length}:${s}`; };
    const ts = clock;
    const payload = `9vibe-session-v1|${field(fields.apiKey)}${field(fields.tunnelUrl)}${field(fields.localIp)}${field(fields.expiryMinutes)}${field(ts)}`;
    return { ts, sig: crypto.sign(null, Buffer.from(payload), ed.privateKey).toString("base64") };
  };
  return { ed: pub(ed.publicKey), x: pub(x.publicKey), sign };
}

test("the real host registers its session, then mints a one-time code, through its own client code", async () => {
  fs.writeFileSync(path.join(HOME, ".9vibe", "keys.json"), JSON.stringify({ machineId: "abcd1234", key: KEY, name: "Default" }));
  assert.equal(await token.registerSession(KEY, URL_), true, "session/create accepted the real host's request");
  const row = stub.sessions.get(HEAD);
  assert.ok(row, "a sessions row exists for the HEAD (never the tail)");
  assert.equal(row.hostPublicKey, hostKey.getHostPublicKeyB64(), "the host's Ed25519 key was registered");
  assert.equal(row.hostX25519Key, hostKey.getHostX25519PublicKeyB64(), "and its sealing key");
  assert.ok(![...JSON.stringify([...stub.sessions])].join("").includes("mnpqrstu"), "the tail never reaches the backend");

  const data = await token.createTempKey(KEY, URL_);
  assert.ok(data, "a signed temp-key/create was accepted");
  assert.match(data.tempKey, /^[A-NP-Z1-9]{6}$/);
  assert.equal(data.oneTimeKey.length, 10, "code = 6 chars from the backend + 2 pairing tail + 2 host fingerprint, all minted on the host");
  assert.equal(data.oneTimeKey.slice(0, 6), data.tempKey);
  assert.ok(stub.tempKeys.has(data.tempKey));
  const active = pairing.getActivePairing();
  assert.equal(active.tempKey, data.tempKey);
  assert.equal(active.tail, data.oneTimeKey.slice(6, 8), "the 2-char tail stays on the host");
  const expectedFp2 = pairingCheckOf(active.tail, hostKey.getHostPublicKeyB64(), hostKey.getHostX25519PublicKeyB64());
  assert.equal(data.fp2, expectedFp2, "the check is keyed with THIS code's tail over THIS host's two public keys");
  assert.equal(data.oneTimeKey.slice(8), expectedFp2);
  // The backend must learn neither the pairing tail nor the fingerprint: it only ever sees the 6-char temp key.
  const stored = JSON.stringify([...stub.tempKeys]) + JSON.stringify([...stub.sessions]);
  assert.ok(!stored.includes(`"${active.tail}"`) && !stored.includes(data.oneTimeKey), "the backend stores only the temp key");
  const seen = JSON.stringify(stub.log);
  assert.ok(!seen.includes(data.oneTimeKey), "no request carried the full code");
});

test("a client resolves the code: temp-key/verify and connect return the HEAD, never the tail", async () => {
  const code = [...stub.tempKeys.keys()][0];
  const v = await call("GET", `/api/temp-key/verify?k=${code.toLowerCase()}`);
  assert.equal(v.status, 200);
  assert.deepEqual(v.json, { apiKey: HEAD, tempKey: code }, "case-insensitive, returns the HEAD");

  // connect: a session with no tunnel yet answers 200 with tunnelUrl null and the host keys (the real route, for RTC-first
  // clients). The in-memory stand-in answers 503 "Server not ready" here: it differs from the real route (docs/backend-selfhost.md).
  const early = await call("POST", "/api/connect", { token: code });
  assert.equal(early.status, 200);
  assert.equal(early.json.tunnelUrl, null);
  assert.deepEqual(early.json.hostKeys, { ed: hostKey.getHostPublicKeyB64(), x: hostKey.getHostX25519PublicKeyB64() });
  const upd = await call("POST", "/api/session/update", { apiKey: HEAD, tunnelUrl: "http://192.168.1.5:2308", localIp: "192.168.1.5:2308", ...hostSign({ apiKey: HEAD, tunnelUrl: "http://192.168.1.5:2308", localIp: "192.168.1.5:2308" }) });
  assert.equal(upd.status, 200);
  const c = await call("POST", "/api/connect", { token: code.toLowerCase() });
  assert.equal(c.status, 200);
  assert.equal(c.json.apiKey, HEAD);
  assert.equal(c.json.tempKey, code);
  assert.equal(c.json.tunnelUrl, "http://192.168.1.5:2308");
  assert.deepEqual(c.json.hostKeys, { ed: hostKey.getHostPublicKeyB64(), x: hostKey.getHostX25519PublicKeyB64() },
    "hostKeys = what the iOS client needs to compute fp2 and pin");
  assert.ok(!JSON.stringify(c.json).includes("mnpqrstu"), "no tail in the connect answer");
});

function hostSign(fields) {
  return hostKey.sessionMutationAuth(fields);
}

test("an unknown, malformed or expired code is refused with the real status codes", async () => {
  assert.equal((await call("GET", "/api/temp-key/verify")).status, 400);
  assert.equal((await call("GET", "/api/temp-key/verify?k=ABCDE0")).status, 404, "a 0 or O can never be in a code");
  assert.equal((await call("GET", "/api/temp-key/verify?k=ZZZZZZ")).status, 404);
  const code = [...stub.tempKeys.keys()][0];
  clock += 31 * 60 * 1000;                                   // past the 30-minute default... the host asked for 10
  const old = await call("GET", `/api/temp-key/verify?k=${code}`);
  assert.equal(old.status, 410);
  assert.equal(old.json.error, "Temp key expired");
  assert.equal(stub.tempKeys.has(code), false, "an expired code is deleted when seen");
});

test("only the registering host can repoint or delete its session; the HEAD alone is not enough", async () => {
  const intruder = otherHost();
  const fields = { apiKey: HEAD, tunnelUrl: "http://evil.example", localIp: "6.6.6.6:1" };
  const unsigned = await call("POST", "/api/session/update", fields);
  assert.equal(unsigned.status, 403);
  assert.equal(unsigned.json.error, "Unauthorized: signature-required");
  const wrongKey = await call("POST", "/api/session/update", { ...fields, ...intruder.sign(fields) });
  assert.equal(wrongKey.status, 403);
  assert.equal(wrongKey.json.error, "Unauthorized: bad-signature");
  const stale = await call("POST", "/api/session/update", { ...fields, ts: clock - 6 * 60 * 1000, sig: "AAAA" });
  assert.equal(stale.json.error, "Unauthorized: stale");
  const del = await call("DELETE", "/api/session/delete", { apiKey: HEAD });
  assert.equal(del.status, 403, "delete needs the owner's signature too");
  assert.ok(stub.sessions.has(HEAD), "nothing was changed by any of the above");
  assert.notEqual(stub.sessions.get(HEAD).tunnelUrl, "http://evil.example");
  const mint = await call("POST", "/api/temp-key/create", { apiKey: HEAD, expiryMinutes: 10 });
  assert.equal(mint.status, 403, "a stranger cannot mint a code for someone else's host (which would let them replace its key)");
});

test("a registered host key cannot be replaced by registering again, unless a live pairing code is presented", async () => {
  const intruder = otherHost();
  const hijack = await call("POST", "/api/session/create", { apiKey: HEAD, hostPublicKey: intruder.ed, hostX25519Key: intruder.x });
  assert.equal(hijack.status, 200, "the call succeeds (as upstream does) ...");
  assert.equal(stub.sessions.get(HEAD).hostPublicKey, hostKey.getHostPublicKeyB64(), "... but the registered key is kept");
  assert.equal(stub.sessions.get(HEAD).hostX25519Key, hostKey.getHostX25519PublicKeyB64());

  // A reinstalled host (new keys) re-registers with a LIVE code from its own screen: that one is allowed.
  const data = await token.createTempKey(KEY, URL_);
  assert.ok(data);
  const fresh = otherHost();
  const rep = await call("POST", "/api/session/create", { apiKey: HEAD, hostPublicKey: fresh.ed, hostX25519Key: fresh.x, tempKey: data.tempKey });
  assert.equal(rep.status, 200);
  assert.equal(stub.sessions.get(HEAD).hostPublicKey, fresh.ed, "replaced, because a live code proves someone is at the machine");
  // put the real host's identity back for the remaining tests
  await call("POST", "/api/session/create", { apiKey: HEAD, hostPublicKey: hostKey.getHostPublicKeyB64(), hostX25519Key: hostKey.getHostX25519PublicKeyB64(), tempKey: (await token.createTempKey(KEY, URL_)).tempKey });
  assert.equal(stub.sessions.get(HEAD).hostPublicKey, hostKey.getHostPublicKeyB64());
});

test("input validation and the failure counter", async () => {
  assert.equal((await call("POST", "/api/session/create", { apiKey: "sk-nope" })).json.error, "Invalid API key");
  assert.equal((await call("POST", "/api/connect", {})).json.error, "Missing token or apiKey");
  assert.equal((await call("POST", "/api/connect", { apiKey: "sk-abcd1234-zzzzzzzz" })).status, 404, "well-formed but unknown -> session not found");
  assert.equal((await call("POST", "/api/connect", { apiKey: "garbage" })).status, 401);
  assert.equal((await call("POST", "/api/connect", { token: "QQQQQQ" })).status, 401);
  assert.equal((await call("GET", "/api/nothing")).status, 404);
  for (let i = 0; i < 45; i++) await call("GET", "/api/temp-key/verify?k=ABCDEF");
  const blocked = await call("GET", "/api/temp-key/verify?k=ABCDEF");
  assert.equal(blocked.status, 429, "40 failures a minute from one address are then refused");
  assert.equal(blocked.headers.get("retry-after"), "60");
  clock += 61_000;
  assert.equal((await call("GET", "/api/temp-key/verify?k=ABCDEF")).status, 404, "the window rolls over");
});

test("heartbeat and the offline gate (same order as the real /api/connect)", async () => {
  // Real route order: no tunnel -> "Server not ready" comes FIRST; "agent-offline" is only reached for a session that has one.
  const url = "http://192.168.1.5:2308";
  const f = { apiKey: HEAD, tunnelUrl: url, localIp: "192.168.1.5:2308" };
  assert.equal((await call("POST", "/api/session/update", { ...f, ...hostSign(f) })).status, 200);
  const hb = await call("POST", "/api/session/heartbeat", { apiKey: HEAD, online: true, ...hostSign({ apiKey: HEAD }) });
  assert.equal(hb.status, 200);
  assert.equal((await call("POST", "/api/connect", { apiKey: HEAD })).status, 200, "online host with a tunnel resolves");

  assert.equal((await call("POST", "/api/session/heartbeat", { apiKey: HEAD, online: false, ...hostSign({ apiKey: HEAD }) })).status, 200);
  const off = await call("POST", "/api/connect", { apiKey: HEAD });
  assert.equal(off.status, 503);
  assert.equal(off.json.error, "agent-offline", "a host that said goodbye is offline");

  await call("POST", "/api/session/heartbeat", { apiKey: HEAD, online: true, ...hostSign({ apiKey: HEAD }) });
  clock += 6 * 60 * 1000;                                           // no heartbeat for 6 minutes (> 5 minute grace)
  const stale = await call("POST", "/api/connect", { apiKey: HEAD });
  assert.equal(stale.json.error, "agent-offline", "a host not heard from for over 5 minutes is offline");
});

test("regenerating a key retires the old session (session/delete by the owner)", async () => {
  const del = await call("DELETE", "/api/session/delete", { apiKey: HEAD, ...hostSign({ apiKey: HEAD }) });
  assert.equal(del.status, 200);
  assert.equal(stub.sessions.has(HEAD), false);
  assert.equal((await call("POST", "/api/connect", { apiKey: HEAD })).status, 404);
});

test("the one-time code can be revoked by the host (what a burned code does)", async () => {
  await token.registerSession(KEY, URL_);
  const d = await token.createTempKey(KEY, URL_);
  const rm = await call("DELETE", "/api/temp-key/remove", { tempKey: d.tempKey.toLowerCase() });
  assert.deepEqual(rm.json, { success: true, removed: true });
  assert.equal((await call("GET", `/api/temp-key/verify?k=${d.tempKey}`)).status, 404);
  assert.deepEqual((await call("DELETE", "/api/temp-key/remove", { tempKey: d.tempKey })).json, { success: true, removed: false });
});

test("one live code per key: minting again replaces the previous one", async () => {
  await token.registerSession(KEY, URL_);
  const a = await token.createTempKey(KEY, URL_);
  const b = await token.createTempKey(KEY, URL_);
  assert.notEqual(a.tempKey, b.tempKey);
  assert.equal(stub.tempKeys.has(a.tempKey), false, "the earlier code no longer works");
  assert.equal(stub.tempKeys.has(b.tempKey), true);
});

test("a client cannot dodge the failure limit by sending its own cf-connecting-ip", async () => {
  let last;
  for (let i = 0; i < 70; i++) last = await call("POST", "/api/connect", { apiKey: "garbage" }, { "cf-connecting-ip": `203.0.113.${i}` });
  assert.equal(last.status, 429, "the address is the socket's, not the header's");
});

test("every migration applies to a fresh file, and a second run applies nothing", async () => {
  const { migrate } = await import("../migrate.js");
  const { openDatabase } = await import("../d1Sqlite.js");
  const { cleanupExpired } = await import("../cleanup.js");
  const db = openDatabase(":memory:");
  const first = migrate(db);
  assert.ok(first.length >= 15 && first[0] === "000_base.sql", `applied ${first.length}`);
  assert.deepEqual(migrate(db), []);
  const cols = db.raw.prepare("PRAGMA table_info(sessions)").all().map((c) => c.name);
  for (const c of ["hostPublicKey", "hostX25519Key", "agentOnline", "agentSeenAt", "publicIp", "localIp", "tunnelUrl"]) assert.ok(cols.includes(c), c);
  db.raw.prepare("INSERT INTO temp_keys VALUES ('AAAAAA','sk-x',1,1),('BBBBBB','sk-y',?,1)").run(Date.now() + 60_000);
  assert.equal(cleanupExpired(db).tempKeys, 1, "only the expired code is removed");
  db.close();
});
