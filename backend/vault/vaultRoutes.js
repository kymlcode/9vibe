// Stage 4b: zero-knowledge, Ed25519-authenticated encrypted workspace sync vault endpoints.
// The backend never decrypts or inspects workspace content; vault_id is bound to sha256(ed25519_pub)[0..16]
// so no caller can read, squat, or overwrite a vault without proving possession of its Ed25519 private key.
import crypto from "node:crypto";
import {
  VAULT_MAX_BODY_BYTES, VAULT_MAX_CIPHERTEXT_CHARS, VAULT_PATH, VAULT_PUB_HEADER,
  VAULT_SIG_HEADER, VAULT_SIGNATURE_LABEL, VAULT_SKEW_MS, VAULT_TS_HEADER, VAULT_WRITE_LIMIT,
} from "../constants.js";
import { createWriteLimiter } from "../writeLimiter.js";

// DER SubjectPublicKeyInfo prefix for a raw 32-byte Ed25519 public key (RFC 8410).
const ED25519_SPKI_PREFIX = Buffer.from("302a300506032b6570032100", "hex");
const BASE64_PATTERN = /^[A-Za-z0-9+/]+=*$/;

export function vaultIdForPublicKey(rawPubKey) {
  return crypto.createHash("sha256").update(rawPubKey).digest().subarray(0, 16).toString("hex");
}

export function buildVaultSigningMessage({ method, path, vaultId, timestampMs, bodyBuffer }) {
  const bodyHash = crypto.createHash("sha256").update(bodyBuffer || Buffer.alloc(0)).digest("hex");
  return Buffer.from(`${VAULT_SIGNATURE_LABEL}\n${method}\n${path}\n${vaultId}\n${timestampMs}\n${bodyHash}`, "utf8");
}

function decodeStrictBase64(text, expectedBytes) {
  if (typeof text !== "string" || text.length === 0 || text.length > 1024) return null;
  const trimmed = text.trim();
  if (!BASE64_PATTERN.test(trimmed)) return null;
  const buf = Buffer.from(trimmed, "base64");
  if (expectedBytes !== undefined && buf.length !== expectedBytes) return null;
  if (buf.toString("base64") !== trimmed) return null;
  return buf;
}

function headerValue(req, name) {
  const v = req.headers[name];
  return Array.isArray(v) ? v[0] : v;
}

async function readVaultBody(req) {
  const chunks = [];
  let size = 0;
  for await (const chunk of req) {
    size += chunk.length;
    if (size > VAULT_MAX_BODY_BYTES) throw Object.assign(new Error("Vault payload too large"), { status: 413 });
    chunks.push(chunk);
  }
  return Buffer.concat(chunks);
}

function sendJson(res, status, body, extraHeaders = {}) {
  res.writeHead(status, { "Content-Type": "application/json", "Cache-Control": "no-store", ...extraHeaders });
  res.end(JSON.stringify(body));
}

function verifyVaultAuth(req, path, bodyBuffer, now) {
  const pubHeader = headerValue(req, VAULT_PUB_HEADER);
  const tsHeader = headerValue(req, VAULT_TS_HEADER);
  const sigHeader = headerValue(req, VAULT_SIG_HEADER);
  if (!pubHeader || !tsHeader || !sigHeader) return { ok: false, status: 401, error: "Missing vault authentication headers" };

  const rawPub = decodeStrictBase64(pubHeader, 32);
  if (!rawPub) return { ok: false, status: 401, error: "Invalid vault public key" };

  if (!/^\d{10,16}$/.test(String(tsHeader).trim())) return { ok: false, status: 401, error: "Invalid vault timestamp" };
  const timestampMs = Number(String(tsHeader).trim());
  if (!Number.isSafeInteger(timestampMs) || Math.abs(now - timestampMs) > VAULT_SKEW_MS) {
    return { ok: false, status: 401, error: "Vault request timestamp expired" };
  }

  const rawSig = decodeStrictBase64(sigHeader, 64);
  if (!rawSig) return { ok: false, status: 401, error: "Invalid vault signature" };

  const vaultId = vaultIdForPublicKey(rawPub);
  const msg = buildVaultSigningMessage({ method: req.method, path, vaultId, timestampMs, bodyBuffer });
  const keyObj = crypto.createPublicKey({ key: Buffer.concat([ED25519_SPKI_PREFIX, rawPub]), format: "der", type: "spki" });
  const valid = crypto.verify(null, msg, keyObj, rawSig);
  if (!valid) return { ok: false, status: 401, error: "Vault signature verification failed" };

  return { ok: true, vaultId, pubKey: rawPub.toString("base64") };
}

export function createVaultHandler({ db, writeLimit = VAULT_WRITE_LIMIT, now = Date.now }) {
  const raw = db.raw;
  const writeLimiter = createWriteLimiter(writeLimit, now);

  return async function handleVault(req, res, { ip }) {
    if (req.method !== "GET" && req.method !== "PUT" && req.method !== "DELETE") {
      return sendJson(res, 405, { error: "Method not allowed" });
    }

    const isWrite = req.method === "PUT" || req.method === "DELETE";
    if (isWrite && !writeLimiter.allow(ip)) {
      return sendJson(res, 429, { error: "Too many vault updates. Try again shortly." }, { "Retry-After": "60" });
    }

    const bodyBuffer = req.method === "PUT" ? await readVaultBody(req) : Buffer.alloc(0);
    const currentNow = now();
    const auth = verifyVaultAuth(req, VAULT_PATH, bodyBuffer, currentNow);
    if (!auth.ok) return sendJson(res, auth.status, { error: auth.error });

    if (req.method === "GET") {
      const row = raw.prepare("SELECT revision, ciphertext, updated_at FROM sync_vaults WHERE vault_id = ? AND pub_key = ?")
        .get(auth.vaultId, auth.pubKey);
      if (!row) return sendJson(res, 200, { exists: false, vaultId: auth.vaultId, revision: 0 });
      return sendJson(res, 200, {
        exists: true,
        vaultId: auth.vaultId,
        revision: Number(row.revision),
        ciphertext: row.ciphertext,
        updatedAt: Number(row.updated_at),
      });
    }

    if (req.method === "DELETE") {
      const info = raw.prepare("DELETE FROM sync_vaults WHERE vault_id = ? AND pub_key = ?").run(auth.vaultId, auth.pubKey);
      return sendJson(res, 200, { deleted: Number(info.changes) > 0, vaultId: auth.vaultId });
    }

    // PUT: atomic optimistic compare-and-swap on revision.
    let parsed;
    try {
      parsed = JSON.parse(bodyBuffer.toString("utf8"));
    } catch {
      return sendJson(res, 400, { error: "Invalid JSON body" });
    }
    if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) {
      return sendJson(res, 400, { error: "Body must be an object" });
    }
    const { baseRevision, ciphertext } = parsed;
    if (typeof baseRevision !== "number" || !Number.isInteger(baseRevision) || baseRevision < 0 || baseRevision > Number.MAX_SAFE_INTEGER) {
      return sendJson(res, 400, { error: "Invalid baseRevision" });
    }
    if (typeof ciphertext !== "string" || ciphertext.length < 40 || ciphertext.length > VAULT_MAX_CIPHERTEXT_CHARS || !BASE64_PATTERN.test(ciphertext)) {
      return sendJson(res, 400, { error: "Invalid ciphertext" });
    }

    raw.exec("BEGIN IMMEDIATE");
    try {
      const existing = raw.prepare("SELECT pub_key, revision, ciphertext, updated_at FROM sync_vaults WHERE vault_id = ?").get(auth.vaultId);
      if (!existing) {
        if (baseRevision !== 0) {
          raw.exec("COMMIT");
          return sendJson(res, 409, { error: "conflict", exists: false, vaultId: auth.vaultId, revision: 0 });
        }
        raw.prepare("INSERT INTO sync_vaults (vault_id, pub_key, revision, ciphertext, updated_at) VALUES (?, ?, 1, ?, ?)")
          .run(auth.vaultId, auth.pubKey, ciphertext, currentNow);
        raw.exec("COMMIT");
        return sendJson(res, 200, { vaultId: auth.vaultId, revision: 1, updatedAt: currentNow });
      }

      if (existing.pub_key !== auth.pubKey) {
        raw.exec("COMMIT");
        return sendJson(res, 403, { error: "Vault key mismatch" });
      }

      const currentRev = Number(existing.revision);
      if (currentRev !== baseRevision) {
        raw.exec("COMMIT");
        return sendJson(res, 409, {
          error: "conflict",
          exists: true,
          vaultId: auth.vaultId,
          revision: currentRev,
          ciphertext: existing.ciphertext,
          updatedAt: Number(existing.updated_at),
        });
      }

      const nextRev = currentRev + 1;
      raw.prepare("UPDATE sync_vaults SET revision = ?, ciphertext = ?, updated_at = ? WHERE vault_id = ? AND pub_key = ?")
        .run(nextRev, ciphertext, currentNow, auth.vaultId, auth.pubKey);
      raw.exec("COMMIT");
      return sendJson(res, 200, { vaultId: auth.vaultId, revision: nextRev, updatedAt: currentNow });
    } catch (e) {
      if (raw.isTransaction) raw.exec("ROLLBACK");
      throw e;
    }
  };
}
