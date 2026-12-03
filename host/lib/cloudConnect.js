// TAO Cloud Connect (host side) — T3-Code-style trusted-broker DPoP-bound credential minting.
// Permanent host key TAIL never leaves this machine to the cloud; the relay only vouches for the
// authenticated account via a short-lived Ed25519 JWT bound to the client's public key thumbprint (jkt).
import crypto from "crypto";
import { existsSync, mkdirSync, readFileSync, unlinkSync } from "fs";
import { join } from "path";
import { writeJsonAtomic } from "./atomicFile.js";
import { PATHS, LOCAL_UI_DEVICE_ID } from "./constants.js";
import { getApprovedDevices } from "./deviceApproval.js";
import { getHostKey } from "./hostKey.js";
import { createLogger } from "./logger.js";
import { headOf } from "../cli/utils/apiKey.js";
import { loadKey } from "../cli/utils/state.js";

const logger = createLogger("cloudConnect");

const ED25519_SPKI_PREFIX = Buffer.from("302a300506032b6570032100", "hex");
const CLOUD_LINK_FILE = join(PATHS.CONFIG, "cloudLink.json");
const CLOUD_DEVICES_FILE = join(PATHS.CONFIG, "cloudDevices.json");

export const CLOUD_MINT_REQ_TYP = "9vibe-cloud-mint-req+jwt";
export const CLOUD_MINT_RES_TYP = "9vibe-cloud-mint-res+jwt";
export const CLOUD_LINK_PROOF_LABEL = "9vibe-cloud-link-v1";
export const CLOUD_REDEEM_PROOF_LABEL = "9vibe-cloud-redeem-v1";
export const CLOUD_BOOTSTRAP_TTL_MS = 180 * 1000;
const CLOUD_REDEEM_SKEW_MS = 5 * 60 * 1000;
const CLOUD_REPLAY_TTL_MS = 10 * 60 * 1000;
const MAX_MINT_CLOCK_SKEW_SEC = 60;
const MAX_MINT_LIFETIME_SEC = 300;
const MAX_PENDING_BOOTSTRAPS = 256;

const LOCAL_WORKBENCH_SELF_LABELS = new Set([
  "tao workbench (this mac)",
  "tao 工作台（本机）",
  "tao 工作台(本机)",
  "9vibe workbench (this mac)",
  "9vibe 工作台（本机）",
  "9vibe 工作台(本机)",
]);

// RAM-only single-use bootstrap tokens (keyed by sha256Hex(token)) and replay guards (jti / nonce).
const pendingBootstraps = new Map();
const seenReplayKeys = new Map();

function ensureConfigDir() {
  if (!existsSync(PATHS.CONFIG)) mkdirSync(PATHS.CONFIG, { recursive: true });
}

function b64urlEncode(input) {
  const buf = Buffer.isBuffer(input) ? input : Buffer.from(String(input), "utf8");
  return buf.toString("base64url");
}

function b64urlDecode(str) {
  if (typeof str !== "string" || str.length === 0 || !/^[A-Za-z0-9_-]+$/.test(str)) return null;
  try {
    return Buffer.from(str, "base64url");
  } catch {
    return null;
  }
}

export function sha256Hex(value) {
  return crypto.createHash("sha256").update(value).digest("hex");
}

export function sha256Base64Url(value) {
  return crypto.createHash("sha256").update(value).digest("base64url");
}

function parseRawEd25519Key(pubB64) {
  if (typeof pubB64 !== "string") return null;
  const trimmed = pubB64.trim();
  if (trimmed.length < 40 || trimmed.length > 64 || !/^[A-Za-z0-9+/]+=*$/.test(trimmed)) return null;
  const raw = Buffer.from(trimmed, "base64");
  if (raw.length !== 32 || raw.toString("base64") !== trimmed) return null;
  try {
    const keyObject = crypto.createPublicKey({
      key: Buffer.concat([ED25519_SPKI_PREFIX, raw]),
      format: "der",
      type: "spki",
    });
    return { raw, normalizedB64: trimmed, keyObject, thumbprint: sha256Base64Url(raw) };
  } catch {
    return null;
  }
}

function normalizeIssuer(issuer) {
  if (typeof issuer !== "string") return null;
  const trimmed = issuer.trim().replace(/\/+$/, "");
  if (!trimmed) return null;
  try {
    const parsed = new URL(trimmed);
    if (parsed.protocol !== "https:" && parsed.protocol !== "http:") return null;
    return trimmed;
  } catch {
    return null;
  }
}

export function getCloudLink() {
  try {
    if (!existsSync(CLOUD_LINK_FILE)) return null;
    const raw = JSON.parse(readFileSync(CLOUD_LINK_FILE, "utf8"));
    if (!raw || typeof raw !== "object") return null;
    if (typeof raw.userId !== "string" || !raw.userId.trim()) return null;
    const issuer = normalizeIssuer(raw.issuer);
    const pub = parseRawEd25519Key(raw.relayMintPublicKey);
    if (!issuer || !pub) return null;
    return {
      userId: raw.userId.trim(),
      issuer,
      relayMintPublicKey: pub.normalizedB64,
      requireDeviceApproval: Boolean(raw.requireDeviceApproval),
      linkedAt: Number(raw.linkedAt) || 0,
    };
  } catch {
    return null;
  }
}

export function setCloudLink({ userId, issuer, relayMintPublicKey, requireDeviceApproval }) {
  const cleanUserId = typeof userId === "string" ? userId.trim() : "";
  const cleanIssuer = normalizeIssuer(issuer);
  const pub = parseRawEd25519Key(relayMintPublicKey);
  if (!cleanUserId || cleanUserId.length > 128) throw new Error("Invalid userId");
  if (!cleanIssuer) throw new Error("Invalid issuer");
  if (!pub) throw new Error("Invalid relayMintPublicKey");

  const existing = getCloudLink();
  const next = {
    userId: cleanUserId,
    issuer: cleanIssuer,
    relayMintPublicKey: pub.normalizedB64,
    requireDeviceApproval: typeof requireDeviceApproval === "boolean"
      ? requireDeviceApproval
      : (existing?.userId === cleanUserId ? Boolean(existing.requireDeviceApproval) : false),
    linkedAt: existing?.userId === cleanUserId && existing.linkedAt ? existing.linkedAt : Date.now(),
  };
  ensureConfigDir();
  writeJsonAtomic(CLOUD_LINK_FILE, next);
  logger.info(`cloud link configured for user=${cleanUserId.slice(0, 8)} requireApproval=${next.requireDeviceApproval}`);
  return next;
}

export function setRequireDeviceApproval(enabled) {
  const existing = getCloudLink();
  if (!existing) return null;
  const next = { ...existing, requireDeviceApproval: Boolean(enabled) };
  ensureConfigDir();
  writeJsonAtomic(CLOUD_LINK_FILE, next);
  logger.info(`cloud device approval requirement set to ${next.requireDeviceApproval}`);
  return next;
}

export function clearCloudLink() {
  pendingBootstraps.clear();
  try {
    if (existsSync(CLOUD_LINK_FILE)) unlinkSync(CLOUD_LINK_FILE);
  } catch {}
  logger.info("cloud link cleared");
}

function loadTrustedCloudDevices() {
  try {
    if (!existsSync(CLOUD_DEVICES_FILE)) return {};
    const parsed = JSON.parse(readFileSync(CLOUD_DEVICES_FILE, "utf8"));
    return parsed && typeof parsed === "object" && !Array.isArray(parsed) ? parsed : {};
  } catch {
    return {};
  }
}

export function isCloudThumbprintTrusted(thumbprint) {
  if (typeof thumbprint !== "string" || !thumbprint) return false;
  const all = loadTrustedCloudDevices();
  return Boolean(all[thumbprint]);
}

export function trustCloudThumbprint(thumbprint, { deviceId = null, label = null } = {}) {
  if (typeof thumbprint !== "string" || !thumbprint) return;
  const all = loadTrustedCloudDevices();
  all[thumbprint] = {
    trustedAt: Date.now(),
    ...(deviceId ? { deviceId } : {}),
    ...(label ? { label: String(label).slice(0, 80) } : {}),
  };
  ensureConfigDir();
  writeJsonAtomic(CLOUD_DEVICES_FILE, all);
}

/** True when at least one external/mobile client (excluding local-ui & this Mac's own Workbench) is approved. */
export function hasExternalApprovedDevice(ownDeviceId = null) {
  const own = typeof ownDeviceId === "string" ? ownDeviceId.trim() : "";
  const approved = getApprovedDevices();
  return approved.some((d) => {
    const id = typeof d?.deviceId === "string" ? d.deviceId.trim() : "";
    if (!id || id === LOCAL_UI_DEVICE_ID || (own && id === own)) return false;
    if (id.toLowerCase().startsWith("mac-")) {
      const label = typeof d?.label === "string" ? d.label.trim().toLowerCase() : "";
      if (LOCAL_WORKBENCH_SELF_LABELS.has(label)) return false;
    }
    return true;
  });
}

export function signCloudLinkOwnership({ userId, hasPairedPhone = false, nowMs = Date.now() }) {
  const head = headOf(loadKey()?.key || "");
  if (!head) return null;
  const ts = Math.trunc(nowMs);
  const msg = Buffer.from(`${CLOUD_LINK_PROOF_LABEL}|${userId}|${head}|${hasPairedPhone ? "1" : "0"}|${ts}`, "utf8");
  const sig = crypto.sign(null, msg, getHostKey().privateKey).toString("base64");
  return { ts, sig, hasPairedPhone: Boolean(hasPairedPhone) };
}

function pruneCaches(nowMs) {
  for (const [key, exp] of seenReplayKeys) {
    if (exp <= nowMs) seenReplayKeys.delete(key);
  }
  for (const [hash, entry] of pendingBootstraps) {
    if (entry.expiresAt <= nowMs) pendingBootstraps.delete(hash);
  }
}

function signHostMintResponseJwt(payload) {
  const header = { alg: "EdDSA", typ: CLOUD_MINT_RES_TYP };
  const input = `${b64urlEncode(JSON.stringify(header))}.${b64urlEncode(JSON.stringify(payload))}`;
  const sig = crypto.sign(null, Buffer.from(input, "utf8"), getHostKey().privateKey);
  return `${input}.${sig.toString("base64url")}`;
}

export function handleMintRequest(proofJwt, { nowMs = Date.now() } = {}) {
  const link = getCloudLink();
  if (!link) {
    return { ok: false, status: 404, body: { error: "Cloud Connect is not linked on this computer", code: "cloud_link_unconfigured" } };
  }
  const head = headOf(loadKey()?.key || "");
  if (!head) {
    return { ok: false, status: 503, body: { error: "Host key is not initialized", code: "host_key_missing" } };
  }
  if (typeof proofJwt !== "string" || proofJwt.length === 0 || proofJwt.length > 4096) {
    return { ok: false, status: 400, body: { error: "Missing or invalid proof", code: "invalid_proof" } };
  }

  const parts = proofJwt.split(".");
  if (parts.length !== 3) {
    return { ok: false, status: 401, body: { error: "Malformed proof JWT", code: "invalid_proof" } };
  }
  const [hStr, pStr, sStr] = parts;
  const hBuf = b64urlDecode(hStr);
  const pBuf = b64urlDecode(pStr);
  const sBuf = b64urlDecode(sStr);
  if (!hBuf || !pBuf || !sBuf || sBuf.length !== 64) {
    return { ok: false, status: 401, body: { error: "Malformed proof JWT encoding", code: "invalid_proof" } };
  }

  let header;
  let payload;
  try {
    header = JSON.parse(hBuf.toString("utf8"));
    payload = JSON.parse(pBuf.toString("utf8"));
  } catch {
    return { ok: false, status: 401, body: { error: "Invalid proof JWT JSON", code: "invalid_proof" } };
  }
  if (header?.alg !== "EdDSA" || header?.typ !== CLOUD_MINT_REQ_TYP) {
    return { ok: false, status: 401, body: { error: "Unsupported proof JWT header", code: "invalid_proof" } };
  }

  const relayKey = parseRawEd25519Key(link.relayMintPublicKey);
  if (!relayKey) {
    return { ok: false, status: 500, body: { error: "Invalid configured relay mint key", code: "cloud_link_invalid" } };
  }
  if (!crypto.verify(null, Buffer.from(`${hStr}.${pStr}`, "utf8"), relayKey.keyObject, sBuf)) {
    return { ok: false, status: 401, body: { error: "Relay proof signature invalid", code: "invalid_signature" } };
  }

  const nowSec = Math.floor(nowMs / 1000);
  if (payload?.iss !== link.issuer) {
    return { ok: false, status: 403, body: { error: "Proof issuer mismatch", code: "issuer_mismatch" } };
  }
  if (payload?.aud !== `9vibe-host:${head}`) {
    return { ok: false, status: 403, body: { error: "Proof audience mismatch", code: "audience_mismatch" } };
  }
  if (payload?.sub !== link.userId) {
    return { ok: false, status: 403, body: { error: "Computer is linked to a different TAO account", code: "cloud_link_mismatch" } };
  }
  if (typeof payload.iat !== "number" || typeof payload.exp !== "number") {
    return { ok: false, status: 401, body: { error: "Missing proof timestamps", code: "invalid_proof" } };
  }
  if (payload.exp <= nowSec || payload.iat > nowSec + MAX_MINT_CLOCK_SKEW_SEC || payload.exp - payload.iat > MAX_MINT_LIFETIME_SEC) {
    return { ok: false, status: 401, body: { error: "Proof token expired or lifetime out of bounds", code: "proof_expired" } };
  }
  if (!Array.isArray(payload.scope) || !payload.scope.includes("host:connect")) {
    return { ok: false, status: 403, body: { error: "Proof missing required host:connect scope", code: "insufficient_scope" } };
  }
  const jti = typeof payload.jti === "string" ? payload.jti.trim() : "";
  const nonce = typeof payload.nonce === "string" ? payload.nonce.trim() : "";
  const deviceId = typeof payload.deviceId === "string" ? payload.deviceId.trim() : "";
  if (!jti || !nonce || !deviceId || deviceId.length > 128) {
    return { ok: false, status: 400, body: { error: "Missing required proof fields", code: "invalid_proof" } };
  }
  const clientKey = parseRawEd25519Key(payload.clientPublicKey);
  if (!clientKey || payload?.cnf?.jkt !== clientKey.thumbprint) {
    return { ok: false, status: 400, body: { error: "Client public key does not match thumbprint", code: "invalid_client_key" } };
  }

  pruneCaches(nowMs);
  if (seenReplayKeys.has(`jti:${jti}`) || seenReplayKeys.has(`nonce:${nonce}`)) {
    return { ok: false, status: 401, body: { error: "Proof token already used", code: "replay_detected" } };
  }

  // Enforce the 1st-phone-QR rule on the host too: require either backend-attested qrPaired or a local paired phone.
  if (payload.qrPaired !== true && !hasExternalApprovedDevice()) {
    return {
      ok: false,
      status: 403,
      body: {
        error: "Scan the QR code on your computer to pair your first phone before auto-connecting new devices.",
        code: "first_qr_pairing_required",
      },
    };
  }

  seenReplayKeys.set(`jti:${jti}`, nowMs + CLOUD_REPLAY_TTL_MS);
  seenReplayKeys.set(`nonce:${nonce}`, nowMs + CLOUD_REPLAY_TTL_MS);

  const bootstrapToken = `btok_${crypto.randomBytes(32).toString("base64url")}`;
  const tokenHash = sha256Hex(bootstrapToken);
  const expiresAt = nowMs + CLOUD_BOOTSTRAP_TTL_MS;
  const requiresApproval = Boolean(link.requireDeviceApproval) && !isCloudThumbprintTrusted(clientKey.thumbprint);
  const deviceName = typeof payload.deviceName === "string" && payload.deviceName.trim()
    ? payload.deviceName.trim().slice(0, 80)
    : null;

  if (pendingBootstraps.size >= MAX_PENDING_BOOTSTRAPS) {
    const oldestKey = pendingBootstraps.keys().next().value;
    if (oldestKey) pendingBootstraps.delete(oldestKey);
  }
  pendingBootstraps.set(tokenHash, {
    thumbprint: clientKey.thumbprint,
    clientPublicKey: clientKey.normalizedB64,
    deviceId,
    deviceName,
    userId: link.userId,
    requiresApproval,
    expiresAt,
  });

  const responseJwt = signHostMintResponseJwt({
    iss: `9vibe-host:${head}`,
    aud: link.issuer,
    sub: link.userId,
    nonce,
    jkt: clientKey.thumbprint,
    deviceId,
    bootstrapToken,
    requiresApproval,
    iat: nowSec,
    exp: Math.floor(expiresAt / 1000),
  });

  logger.info(`minted cloud bootstrap token for device=${deviceId.slice(0, 8)} requiresApproval=${requiresApproval}`);
  return { ok: true, status: 200, body: { ok: true, responseJwt } };
}

export function redeemCloudBootstrap({ deviceId, cloudBootstrap, nowMs = Date.now() }) {
  if (!deviceId || !cloudBootstrap || typeof cloudBootstrap !== "object") {
    return { ok: false, reason: "invalid-payload" };
  }
  const token = typeof cloudBootstrap.token === "string" ? cloudBootstrap.token.trim() : "";
  const clientPubStr = typeof cloudBootstrap.clientPublicKey === "string" ? cloudBootstrap.clientPublicKey.trim() : "";
  const sigStr = typeof cloudBootstrap.sig === "string" ? cloudBootstrap.sig.trim() : "";
  const ts = Number(cloudBootstrap.ts);
  if (!token || !clientPubStr || !sigStr || !Number.isFinite(ts)) {
    return { ok: false, reason: "invalid-payload" };
  }
  if (Math.abs(nowMs - ts) > CLOUD_REDEEM_SKEW_MS) {
    return { ok: false, reason: "clock-skew" };
  }

  const head = headOf(loadKey()?.key || "");
  if (!head) return { ok: false, reason: "host-key-missing" };

  pruneCaches(nowMs);
  const tokenHash = sha256Hex(token);
  const entry = pendingBootstraps.get(tokenHash);
  if (!entry) return { ok: false, reason: "unknown-or-used-token" };
  // Single-use: consume immediately even if verification fails so a leaked token cannot be probed repeatedly.
  pendingBootstraps.delete(tokenHash);

  if (entry.expiresAt <= nowMs) return { ok: false, reason: "token-expired" };
  if (entry.deviceId !== deviceId) return { ok: false, reason: "device-mismatch" };
  if (entry.clientPublicKey !== clientPubStr) return { ok: false, reason: "key-mismatch" };

  const clientKey = parseRawEd25519Key(clientPubStr);
  if (!clientKey) return { ok: false, reason: "invalid-client-key" };

  let sigBuf;
  try {
    sigBuf = Buffer.from(sigStr, "base64");
  } catch {
    return { ok: false, reason: "invalid-signature" };
  }
  if (sigBuf.length !== 64) return { ok: false, reason: "invalid-signature" };

  const msg = Buffer.from(`${CLOUD_REDEEM_PROOF_LABEL}|${head}|${deviceId}|${tokenHash}|${Math.trunc(ts)}`, "utf8");
  if (!crypto.verify(null, msg, clientKey.keyObject, sigBuf)) {
    logger.warn(`cloud bootstrap PoP signature rejected for device=${deviceId.slice(0, 8)}`);
    return { ok: false, reason: "bad-pop-signature" };
  }

  logger.info(`cloud bootstrap redeemed for device=${deviceId.slice(0, 8)} requiresApproval=${entry.requiresApproval}`);
  return {
    ok: true,
    thumbprint: entry.thumbprint,
    deviceId: entry.deviceId,
    deviceName: entry.deviceName,
    userId: entry.userId,
    requiresApproval: entry.requiresApproval,
  };
}

export function resetCloudConnectMemoryForTests() {
  pendingBootstraps.clear();
  seenReplayKeys.clear();
}
