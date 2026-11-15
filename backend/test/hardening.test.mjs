// What the review of the self-hosted backend found: proxy IP trust, body limits, bind rules, shutdown, stale sessions.
// Run: node backend/test/hardening.test.mjs
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { test } from "node:test";
import { cleanupExpired } from "../cleanup.js";
import { MAX_BODY_BYTES } from "../constants.js";
import { createBackend, clientIpOf } from "../createBackend.js";
import { openDatabase } from "../d1Sqlite.js";
import { migrate } from "../migrate.js";

const DIR = fs.mkdtempSync(path.join(os.tmpdir(), "backend-hardening-"));
const HEAD = "sk-abcd1234-qrstuvwx";
const post = (base, route, body, headers = {}) => fetch(`${base}${route}`, {
  method: "POST", headers: { "Content-Type": "application/json", ...headers }, body: typeof body === "string" ? body : JSON.stringify(body),
}).then(async (r) => ({ status: r.status, json: await r.json().catch(() => null), headers: r.headers }));

async function start(opts = {}) {
  const backend = createBackend({ dbFile: path.join(DIR, `${Math.random().toString(36).slice(2)}.sqlite`), ...opts });
  const port = await backend.listen(0);
  return { backend, base: `http://127.0.0.1:${port}` };
}
test.after(() => fs.rmSync(DIR, { recursive: true, force: true }));

const fakeReq = (peer, headers = {}) => ({ socket: { remoteAddress: peer }, headers });

test("client IP: x-real-ip only from a loopback peer, only as an IP, only with trustProxy", () => {
  assert.equal(clientIpOf(fakeReq("127.0.0.1", { "x-real-ip": "203.0.113.9" }), true), "203.0.113.9");
  assert.equal(clientIpOf(fakeReq("::ffff:127.0.0.1", { "x-real-ip": "2001:db8::1" }), true), "2001:db8::1");
  assert.equal(clientIpOf(fakeReq("198.51.100.7", { "x-real-ip": "203.0.113.9" }), true), "198.51.100.7", "a non-loopback peer cannot choose its address");
  assert.equal(clientIpOf(fakeReq("127.0.0.1", { "x-real-ip": "203.0.113.9" }), false), "127.0.0.1", "trustProxy off ignores the header");
  for (const bad of [undefined, "", "not-an-ip", "1.2.3.4, 5.6.7.8"]) {
    assert.throws(() => clientIpOf(fakeReq("127.0.0.1", bad === undefined ? {} : { "x-real-ip": bad }), true), { status: 400 }, `loopback peer with ${JSON.stringify(bad)}`);
  }
});

test("behind a proxy, each x-real-ip has its own failure bucket, and a forged header cannot reset a bucket", async () => {
  const { backend, base } = await start({ trustProxy: true });
  try {
    let last;
    for (let i = 0; i < 65; i++) last = await post(base, "/api/connect", { apiKey: "garbage" }, { "x-real-ip": "203.0.113.50" });
    assert.equal(last.status, 429, "one client address is limited after 60 failures");
    const other = await post(base, "/api/connect", { apiKey: "garbage" }, { "x-real-ip": "203.0.113.51" });
    assert.equal(other.status, 401, "another address is not affected");
    assert.equal((await post(base, "/api/connect", { apiKey: "garbage" }, { "x-real-ip": "203.0.113.50", "cf-connecting-ip": "198.51.100.1" })).status, 429, "cf-connecting-ip does not move it");
    assert.equal((await post(base, "/api/connect", { apiKey: "garbage" })).status, 400, "no proxy header on a trusted-proxy backend is refused, not pooled");
  } finally { await backend.close(); }
});

test("request limits, malformed input, unknown routes and methods", async () => {
  const { backend, base } = await start();
  try {
    const big = await post(base, "/api/connect", "x".repeat(MAX_BODY_BYTES + 10));
    assert.equal(big.status, 413);
    assert.equal((await post(base, "/api/connect", "{not json")).status, 500, "malformed JSON answers, the process stays up");
    assert.equal((await post(base, "/api/connect", { apiKey: HEAD })).status, 404, "and still serves");
    assert.equal((await fetch(`${base}/api/nope`)).status, 404);
    assert.equal((await fetch(`${base}/api/connect`)).status, 405);
    assert.equal((await fetch(`${base}/api/connect`, { method: "OPTIONS" })).status, 200, "CORS preflight");
    assert.equal((await fetch(`${base}/api/health`)).status, 200);
    assert.equal((await fetch(`${base}/__proto__`)).status, 404);
    assert.equal((await fetch(`${base}/api/constructor`)).status, 404);
  } finally { await backend.close(); }
});

test("host-status and version routes work on SQLite and take their values from the env passed in", async () => {
  const { backend, base } = await start({ env: { BUILD_VERSION: "9.9.9", MIN_APP_VERSION_IOS: "1.2.3", APP_SECRET: "s" } });
  try {
    await post(base, "/api/session/create", { apiKey: HEAD });
    const hs = await post(base, "/api/host-status", { heads: [HEAD, "sk-zzzz0000-qrstuvwx"] });
    assert.equal(hs.status, 200);
    assert.deepEqual(Object.keys(hs.json.hosts), [HEAD], "only known heads are listed");
    const v = await (await fetch(`${base}/api/version?platform=ios`)).json();
    assert.equal(v.version, "9.9.9");
    assert.equal(v.minAppVersion, "1.2.3");
    assert.ok(!JSON.stringify(v).includes("APP_SECRET"), "no secret in the answer");
  } finally { await backend.close(); }
});

test("D1 bind rules: undefined and objects are refused, as D1 does", async () => {
  const { backend, base } = await start();
  try {
    await post(base, "/api/session/create", { apiKey: HEAD });
    assert.notEqual((await post(base, "/api/session/delete", {})).status, 200, "a missing apiKey is not a silent success");
    assert.throws(() => backend.db.prepare("SELECT ?").bind({ a: 1 }), /D1_TYPE_ERROR/);
    assert.throws(() => backend.db.prepare("SELECT ?").bind(undefined), /D1_TYPE_ERROR/);
  } finally { await backend.close(); }
});

test("close() twice is safe, and a file database leaves no WAL files behind", async () => {
  const { backend } = await start();
  const file = backend.db.raw.location();
  await Promise.all([backend.close(), backend.close()]);
  await backend.close();
  assert.ok(fs.existsSync(file));
  assert.ok(!fs.existsSync(`${file}-wal`) && !fs.existsSync(`${file}-shm`));
});

test("cleanup drops long-idle sessions, keeps a host that heartbeats, and does not trust old expiresAt", async () => {
  const { backend, base } = await start();
  try {
    const live = "sk-live0000-qrstuvwx", idle = "sk-idle0000-qrstuvwx", fresh = "sk-new00000-qrstuvwx";
    for (const k of [live, idle, fresh]) await post(base, "/api/session/create", { apiKey: k });
    const set = (k, seen, access) => backend.db.raw.prepare("UPDATE sessions SET agentSeenAt = ?, lastAccessAt = ?, expiresAt = datetime('now','-90 days') WHERE apiKey = ?").run(seen, access, k);
    set(live, new Date(Date.now() - 60_000).toISOString().slice(0, 19).replace("T", " "), "2000-01-01 00:00:00");
    set(idle, null, "2000-01-01 00:00:00");
    assert.equal(cleanupExpired(backend.db).sessions, 1);
    const left = backend.db.raw.prepare("SELECT apiKey FROM sessions ORDER BY apiKey").all().map((r) => r.apiKey);
    assert.deepEqual(left, [fresh, live].sort());
  } finally { await backend.close(); }
});

test("a failing migration rolls everything back and names the file", () => {
  const db = openDatabase(":memory:");
  migrate(db);
  db.raw.exec("DROP TABLE schema_migrations; ALTER TABLE sessions ADD COLUMN tunnelId2 TEXT; ALTER TABLE sessions DROP COLUMN tunnelId;");
  assert.throws(() => migrate(db), /migration \S+ failed/);
  assert.equal(db.raw.isTransaction, false, "no transaction is left open");
  assert.equal(db.raw.prepare("SELECT COUNT(*) AS n FROM schema_migrations").get().n, 0, "nothing was recorded");
  db.close();
});
