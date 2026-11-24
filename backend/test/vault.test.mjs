import assert from "node:assert/strict";
import crypto from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import test from "node:test";
import { cleanupExpired } from "../cleanup.js";
import {
  VAULT_IDLE_DAYS, VAULT_MAX_BODY_BYTES, VAULT_PATH, VAULT_PUB_HEADER, VAULT_SIG_HEADER, VAULT_TS_HEADER,
} from "../constants.js";
import { createBackend } from "../createBackend.js";
import { buildVaultSigningMessage, vaultIdForPublicKey } from "../vault/vaultRoutes.js";

function makeKeyPair() {
  const { publicKey, privateKey } = crypto.generateKeyPairSync("ed25519");
  const spki = publicKey.export({ format: "der", type: "spki" });
  const rawPub = spki.subarray(spki.length - 32);
  return { rawPub, pubBase64: rawPub.toString("base64"), privateKey, vaultId: vaultIdForPublicKey(rawPub) };
}

async function signedRequest(baseUrl, keyPair, method, bodyObj, { ts = Date.now(), sigOverride, pubOverride } = {}) {
  const bodyBuf = bodyObj !== undefined ? Buffer.from(JSON.stringify(bodyObj), "utf8") : Buffer.alloc(0);
  const msg = buildVaultSigningMessage({ method, path: VAULT_PATH, vaultId: keyPair.vaultId, timestampMs: ts, bodyBuffer: bodyBuf });
  const sig = sigOverride ?? crypto.sign(null, msg, keyPair.privateKey).toString("base64");
  const res = await fetch(`${baseUrl}${VAULT_PATH}`, {
    method,
    headers: {
      ...(bodyObj !== undefined ? { "Content-Type": "application/json" } : {}),
      [VAULT_PUB_HEADER]: pubOverride ?? keyPair.pubBase64,
      [VAULT_TS_HEADER]: String(ts),
      [VAULT_SIG_HEADER]: sig,
    },
    body: bodyObj !== undefined ? bodyBuf : undefined,
  });
  return { status: res.status, json: await res.json() };
}

const sampleCiphertext = Buffer.from("encrypted-workspace-blob-payload-at-least-32-bytes-long").toString("base64");
const updatedCiphertext = Buffer.from("updated-encrypted-workspace-blob-payload-at-least-32-bytes").toString("base64");

test("vault enforces Ed25519 auth, supports GET/PUT/CAS-409/DELETE, and isolates vaults", async () => {
  const backend = createBackend({ dbFile: ":memory:" });
  const port = await backend.listen(0);
  const baseUrl = `http://127.0.0.1:${port}`;
  try {
    const alice = makeKeyPair();
    const bob = makeKeyPair();

    // Unauthenticated request rejected.
    const unauth = await fetch(`${baseUrl}${VAULT_PATH}`);
    assert.equal(unauth.status, 401);

    // Expired timestamp rejected.
    const stale = await signedRequest(baseUrl, alice, "GET", undefined, { ts: Date.now() - 10 * 60 * 1000 });
    assert.equal(stale.status, 401);

    // Wrong signature rejected.
    const badSig = await signedRequest(baseUrl, alice, "GET", undefined, { sigOverride: Buffer.alloc(64, 7).toString("base64") });
    assert.equal(badSig.status, 401);

    // Empty vault returns exists: false.
    const empty = await signedRequest(baseUrl, alice, "GET");
    assert.equal(empty.status, 200);
    assert.equal(empty.json.exists, false);
    assert.equal(empty.json.revision, 0);
    assert.equal(empty.json.vaultId, alice.vaultId);

    // First PUT with wrong baseRevision fails with 409.
    const badInit = await signedRequest(baseUrl, alice, "PUT", { baseRevision: 3, ciphertext: sampleCiphertext });
    assert.equal(badInit.status, 409);
    assert.equal(badInit.json.revision, 0);

    // First PUT with baseRevision 0 succeeds -> revision 1.
    const put1 = await signedRequest(baseUrl, alice, "PUT", { baseRevision: 0, ciphertext: sampleCiphertext });
    assert.equal(put1.status, 200);
    assert.equal(put1.json.revision, 1);

    // GET returns the exact opaque ciphertext.
    const fetched1 = await signedRequest(baseUrl, alice, "GET");
    assert.equal(fetched1.status, 200);
    assert.equal(fetched1.json.exists, true);
    assert.equal(fetched1.json.revision, 1);
    assert.equal(fetched1.json.ciphertext, sampleCiphertext);

    // Bob's vault is completely isolated.
    const bobGet = await signedRequest(baseUrl, bob, "GET");
    assert.equal(bobGet.status, 200);
    assert.equal(bobGet.json.exists, false);

    // Concurrent device pushing stale baseRevision 0 gets 409 with current revision & ciphertext.
    const conflict = await signedRequest(baseUrl, alice, "PUT", { baseRevision: 0, ciphertext: updatedCiphertext });
    assert.equal(conflict.status, 409);
    assert.equal(conflict.json.revision, 1);
    assert.equal(conflict.json.ciphertext, sampleCiphertext);

    // Pushing with matching baseRevision 1 succeeds -> revision 2.
    const put2 = await signedRequest(baseUrl, alice, "PUT", { baseRevision: 1, ciphertext: updatedCiphertext });
    assert.equal(put2.status, 200);
    assert.equal(put2.json.revision, 2);

    // DELETE removes vault cleanly.
    const del = await signedRequest(baseUrl, alice, "DELETE");
    assert.equal(del.status, 200);
    assert.equal(del.json.deleted, true);

    const afterDel = await signedRequest(baseUrl, alice, "GET");
    assert.equal(afterDel.status, 200);
    assert.equal(afterDel.json.exists, false);
  } finally {
    await backend.close();
  }
});

test("vault rejects oversized bodies, malformed ciphertext, and cleans up dormant rows on disk", async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "vibe-vault-test-"));
  const dbFile = path.join(dir, "backend.sqlite");
  const alice = makeKeyPair();
  let backend = createBackend({ dbFile });
  try {
    const port = await backend.listen(0);
    const baseUrl = `http://127.0.0.1:${port}`;

    // Non-base64 ciphertext rejected.
    const badCt = await signedRequest(baseUrl, alice, "PUT", { baseRevision: 0, ciphertext: "not valid base64 !!! @@@ ### $$$ %%% ^^^ &&& ***" });
    assert.equal(badCt.status, 400);

    // Oversized body (>512 KiB) rejected with 413.
    const huge = Buffer.alloc(VAULT_MAX_BODY_BYTES, 65).toString("base64");
    const bigRes = await signedRequest(baseUrl, alice, "PUT", { baseRevision: 0, ciphertext: huge });
    assert.equal(bigRes.status, 413);

    // Store valid ciphertext, reopen DB, confirm persisted across restarts.
    const ok = await signedRequest(baseUrl, alice, "PUT", { baseRevision: 0, ciphertext: sampleCiphertext });
    assert.equal(ok.status, 200);
    await backend.close();

    backend = createBackend({ dbFile });
    const port2 = await backend.listen(0);
    const fetched = await signedRequest(`http://127.0.0.1:${port2}`, alice, "GET");
    assert.equal(fetched.status, 200);
    assert.equal(fetched.json.ciphertext, sampleCiphertext);

    // Cleanup removes vaults idle beyond VAULT_IDLE_DAYS while preserving fresh ones.
    const kept = cleanupExpired(backend.db, Date.now());
    assert.equal(kept.vaults, 0);
    const purged = cleanupExpired(backend.db, Date.now() + (VAULT_IDLE_DAYS + 1) * 24 * 60 * 60 * 1000);
    assert.equal(purged.vaults, 1);
  } finally {
    await backend.close();
    fs.rmSync(dir, { recursive: true, force: true });
  }
});
