// Smoke test of a DEPLOYED backend with the host's own client code: register a throwaway session, mint a code, resolve it,
// then delete the session and the code. Uses a temp state dir, never a real host's. Run: node shared/tools/backend-live-check.mjs https://9vibe.cc
import assert from "node:assert/strict";
import crypto from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";

const base = process.argv[2];
if (!base?.startsWith("https://")) { console.error("usage: backend-live-check.mjs https://<backend host>"); process.exit(2); }

// The host reads its state dir at import time: sandbox it first, and never use the real home.
const HOME = fs.mkdtempSync(path.join(os.tmpdir(), "live-check-"));
process.env.HOME = HOME;
process.env.VIBE9_HOME = path.join(HOME, ".9vibe");   // wins over HOME in the host: never a real state dir
process.env.VIBE9_WORKER_URL = base;
fs.mkdirSync(path.join(HOME, ".9vibe", "config"), { recursive: true });
const token = await import("../../host/cli/utils/token.js");
const hostKey = await import("../../host/lib/hostKey.js");
const { buildVaultSigningMessage, vaultIdForPublicKey } = await import("../../backend/vault/vaultRoutes.js");
const { VAULT_PATH, VAULT_PUB_HEADER, VAULT_SIG_HEADER, VAULT_TS_HEADER } = await import("../../backend/constants.js");

const pick = (alphabet, n) => Array.from(crypto.randomBytes(n), (b) => alphabet[b % alphabet.length]).join("");
const head = `sk-${pick("abcdefghijklmnopqrstuvwxyz0123456789", 8)}-${pick("abcdefghijklmnpqrstuvwxyz123456789", 8)}`;
const key = `${head}-${pick("abcdefghijklmnpqrstuvwxyz123456789", 8)}`;
const tunnel = "https://relay-check.9vibe.invalid";
const call = async (method, route, body) => {
  const r = await fetch(`${base}${route}`, { method, headers: { "Content-Type": "application/json" }, body: body ? JSON.stringify(body) : undefined });
  return { status: r.status, json: await r.json().catch(() => null) };
};
const steps = [];
let codeMinted = null;
const ok = (name) => { steps.push(name); console.log(`ok  ${name}`); };

try {
  assert.equal((await call("GET", "/api/health")).status, 200); ok("health");
  assert.equal(await token.registerSession(key, base, tunnel), true); ok("host registered a session (session/create + signed session/update)");
  const code = await token.createTempKey(key, base);
  codeMinted = code.tempKey;
  assert.equal(code.oneTimeKey.length, 10); ok("signed temp-key/create, code is 10 characters");
  const v = await call("GET", `/api/temp-key/verify?k=${code.tempKey.toLowerCase()}`);
  assert.deepEqual(v.json, { apiKey: head, tempKey: code.tempKey }); ok("temp-key/verify returns the HEAD only");
  const c = await call("POST", "/api/connect", { token: code.tempKey });
  assert.equal(c.status, 200);
  assert.equal(c.json.tunnelUrl, tunnel);
  assert.deepEqual(c.json.hostKeys, { ed: hostKey.getHostPublicKeyB64(), x: hostKey.getHostX25519PublicKeyB64() });
  assert.ok(!JSON.stringify(c.json).includes(key.slice(-8)), "no tail in the answer"); ok("connect returns tunnel + host keys, no tail");
  assert.equal((await call("POST", "/api/session/update", { apiKey: head, tunnelUrl: "https://evil.example" })).status, 403); ok("an unsigned session/update is refused");
} finally {
  const del = await call("DELETE", "/api/session/delete", { apiKey: head, ...hostKey.sessionMutationAuth({ apiKey: head }) });
  const rm = codeMinted ? await call("DELETE", "/api/temp-key/remove", { tempKey: codeMinted }) : { status: "-" };
  console.log(`cleanup: session/delete -> ${del.status}, temp-key/remove -> ${rm.status}`);
  fs.rmSync(HOME, { recursive: true, force: true });
}
assert.equal((await call("POST", "/api/connect", { apiKey: head })).status, 404); ok("session is gone after delete");

// Stage 4b encrypted sync vault smoke check (throwaway Ed25519 keypair, cleaned up via DELETE).
const { publicKey: vaultPubKey, privateKey: vaultPrivKey } = crypto.generateKeyPairSync("ed25519");
const vaultSpki = vaultPubKey.export({ format: "der", type: "spki" });
const vaultRawPub = vaultSpki.subarray(vaultSpki.length - 32);
const vaultPubB64 = vaultRawPub.toString("base64");
const vaultId = vaultIdForPublicKey(vaultRawPub);
const callVault = async (method, bodyObj) => {
  const ts = Date.now();
  const bodyBuf = bodyObj !== undefined ? Buffer.from(JSON.stringify(bodyObj), "utf8") : Buffer.alloc(0);
  const msg = buildVaultSigningMessage({ method, path: VAULT_PATH, vaultId, timestampMs: ts, bodyBuffer: bodyBuf });
  const sig = crypto.sign(null, msg, vaultPrivKey).toString("base64");
  const r = await fetch(`${base}${VAULT_PATH}`, {
    method,
    headers: {
      ...(bodyObj !== undefined ? { "Content-Type": "application/json" } : {}),
      [VAULT_PUB_HEADER]: vaultPubB64,
      [VAULT_TS_HEADER]: String(ts),
      [VAULT_SIG_HEADER]: sig,
    },
    body: bodyObj !== undefined ? bodyBuf : undefined,
  });
  return { status: r.status, json: await r.json().catch(() => null) };
};
try {
  assert.equal((await fetch(`${base}${VAULT_PATH}`)).status, 401); ok("vault unauthenticated GET refused (401)");
  const g0 = await callVault("GET");
  assert.equal(g0.status, 200);
  assert.equal(g0.json.exists, false); ok("vault signed GET empty");
  const ct = Buffer.from("live-smoke-check-opaque-ciphertext-payload-32-bytes").toString("base64");
  const p1 = await callVault("PUT", { baseRevision: 0, ciphertext: ct });
  assert.equal(p1.status, 200);
  assert.equal(p1.json.revision, 1); ok("vault signed PUT saved rev 1");
  const g1 = await callVault("GET");
  assert.equal(g1.status, 200);
  assert.equal(g1.json.ciphertext, ct); ok("vault signed GET returned exact ciphertext");
  const conflict = await callVault("PUT", { baseRevision: 0, ciphertext: ct });
  assert.equal(conflict.status, 409);
  assert.equal(conflict.json.revision, 1); ok("vault stale baseRevision refused with CAS 409");
} finally {
  const del = await callVault("DELETE");
  assert.equal(del.status, 200);
  const g2 = await callVault("GET");
  assert.equal(g2.json.exists, false); ok("vault deleted and cleaned up");
}
console.log(`${steps.length} checks passed against ${base}`);
