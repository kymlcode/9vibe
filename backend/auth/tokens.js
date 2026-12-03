// Ed25519 JWT signing/verification (access + offline-verifiable entitlement tokens), opaque refresh tokens, and PKCE helpers.
import crypto from "node:crypto";
import {
  AUTH_ACCESS_AUDIENCE, AUTH_ACCESS_TTL_SEC, AUTH_ENTITLED_STATUSES, AUTH_ENTITLEMENT_AUDIENCE,
  AUTH_ENTITLEMENT_TTL_SEC, AUTH_ISSUER_DEFAULT, CLOUD_LINK_PROOF_LABEL, CLOUD_LINK_PROOF_SKEW_MS,
  CLOUD_MINT_REQ_TYP, CLOUD_MINT_RES_TYP, CLOUD_MINT_TTL_SEC,
} from "../constants.js";

const ED25519_SPKI_PREFIX = Buffer.from("302a300506032b6570032100", "hex");
const KEY_ID_DEFAULT = "v1";

export function b64urlEncode(input) {
  const buf = Buffer.isBuffer(input) ? input : Buffer.from(String(input), "utf8");
  return buf.toString("base64url");
}

export function b64urlDecodeToBuffer(str) {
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

export function randomToken(bytes = 32, prefix = "") {
  return `${prefix}${crypto.randomBytes(bytes).toString("base64url")}`;
}

export function timingSafeEqualHex(a, b) {
  if (typeof a !== "string" || typeof b !== "string" || a.length !== b.length) return false;
  return crypto.timingSafeEqual(Buffer.from(a, "utf8"), Buffer.from(b, "utf8"));
}

export function extractRawEd25519PublicKey(publicKeyObj) {
  const spki = publicKeyObj.export({ format: "der", type: "spki" });
  return spki.subarray(spki.length - 32);
}

export function publicKeyFromRawBase64(pubB64) {
  const raw = Buffer.from(pubB64, "base64");
  if (raw.length !== 32) throw new Error("Invalid Ed25519 public key length");
  return crypto.createPublicKey({ key: Buffer.concat([ED25519_SPKI_PREFIX, raw]), format: "der", type: "spki" });
}

// Loads Ed25519 signing key from env (AUTH_SIGNING_PRIVATE_KEY PEM) or persists a generated key in SQLite auth_keys.
export function loadOrCreateAuthSigningKey({ db, env = {}, now = Date.now }) {
  const envPem = env.AUTH_SIGNING_PRIVATE_KEY?.trim();
  if (envPem) {
    const normalized = envPem.replace(/\\n/g, "\n");
    const privateKey = crypto.createPrivateKey(normalized);
    const publicKey = crypto.createPublicKey(privateKey);
    const publicKeyB64 = extractRawEd25519PublicKey(publicKey).toString("base64");
    const otpSecret = crypto.createHash("sha256").update(`9vibe-otp-hmac-v1:${normalized}`).digest();
    return { kid: KEY_ID_DEFAULT, privateKey, publicKey, publicKeyB64, otpSecret };
  }

  const raw = db.raw;
  const existing = raw.prepare("SELECT kid, private_key_pem, public_key_b64 FROM auth_keys WHERE kid = ?").get(KEY_ID_DEFAULT);
  if (existing) {
    const privateKey = crypto.createPrivateKey(existing.private_key_pem);
    const publicKey = crypto.createPublicKey(privateKey);
    const otpSecret = crypto.createHash("sha256").update(`9vibe-otp-hmac-v1:${existing.private_key_pem}`).digest();
    return { kid: existing.kid, privateKey, publicKey, publicKeyB64: existing.public_key_b64, otpSecret };
  }

  const { publicKey, privateKey } = crypto.generateKeyPairSync("ed25519");
  const privatePem = privateKey.export({ format: "pem", type: "pkcs8" });
  const publicKeyB64 = extractRawEd25519PublicKey(publicKey).toString("base64");
  raw.prepare("INSERT OR IGNORE INTO auth_keys (kid, private_key_pem, public_key_b64, created_at) VALUES (?, ?, ?, ?)")
    .run(KEY_ID_DEFAULT, privatePem, publicKeyB64, now());
  const row = raw.prepare("SELECT kid, private_key_pem, public_key_b64 FROM auth_keys WHERE kid = ?").get(KEY_ID_DEFAULT);
  const finalPrivate = crypto.createPrivateKey(row.private_key_pem);
  const finalPublic = crypto.createPublicKey(finalPrivate);
  const otpSecret = crypto.createHash("sha256").update(`9vibe-otp-hmac-v1:${row.private_key_pem}`).digest();
  return { kid: row.kid, privateKey: finalPrivate, publicKey: finalPublic, publicKeyB64: row.public_key_b64, otpSecret };
}

export function hashOtpCode(otpSecret, email, code) {
  return crypto.createHmac("sha256", otpSecret).update(`${email.toLowerCase()}:${code}`).digest("hex");
}

export function signEdDsaJwt(payload, signingKey, { typ = "JWT" } = {}) {
  const header = { alg: "EdDSA", typ, ...(signingKey.kid ? { kid: signingKey.kid } : {}) };
  const signingInput = `${b64urlEncode(JSON.stringify(header))}.${b64urlEncode(JSON.stringify(payload))}`;
  const sig = crypto.sign(null, Buffer.from(signingInput, "utf8"), signingKey.privateKey);
  return `${signingInput}.${sig.toString("base64url")}`;
}

export function verifyEdDsaJwt(
  token,
  publicKey,
  { expectedIssuer, expectedAudience, expectedType, expectedHeaderTyp, nowMs = Date.now() }
) {
  if (typeof token !== "string" || token.length > 4096) return null;
  const parts = token.split(".");
  if (parts.length !== 3) return null;
  const [hStr, pStr, sStr] = parts;
  const hBuf = b64urlDecodeToBuffer(hStr);
  const pBuf = b64urlDecodeToBuffer(pStr);
  const sBuf = b64urlDecodeToBuffer(sStr);
  if (!hBuf || !pBuf || !sBuf || sBuf.length !== 64) return null;

  let header;
  let payload;
  try {
    header = JSON.parse(hBuf.toString("utf8"));
    payload = JSON.parse(pBuf.toString("utf8"));
  } catch {
    return null;
  }
  if (header?.alg !== "EdDSA") return null;
  if (expectedHeaderTyp && header?.typ !== expectedHeaderTyp) return null;

  const signingInput = Buffer.from(`${hStr}.${pStr}`, "utf8");
  if (!crypto.verify(null, signingInput, publicKey, sBuf)) return null;

  const nowSec = Math.floor(nowMs / 1000);
  if (typeof payload?.exp !== "number" || payload.exp <= nowSec) return null;
  if (typeof payload?.iat !== "number" || payload.iat > nowSec + 300) return null;
  if (expectedIssuer && payload.iss !== expectedIssuer) return null;
  if (expectedAudience && payload.aud !== expectedAudience) return null;
  if (expectedType && payload.typ !== expectedType) return null;
  return payload;
}

export function issueAccessToken({ userId, sessionId, deviceId, platform, issuer = AUTH_ISSUER_DEFAULT, signingKey, nowMs = Date.now() }) {
  const iat = Math.floor(nowMs / 1000);
  const exp = iat + AUTH_ACCESS_TTL_SEC;
  const token = signEdDsaJwt({
    iss: issuer,
    aud: AUTH_ACCESS_AUDIENCE,
    typ: "access",
    sub: userId,
    sid: sessionId,
    dev: deviceId,
    plat: platform,
    iat,
    exp,
  }, signingKey);
  return { accessToken: token, expiresIn: AUTH_ACCESS_TTL_SEC, expiresAt: exp * 1000 };
}

export function computeEntitlementState({ user, row, nowMs = Date.now() }) {
  const trialEligible = user?.trial_used_at == null;
  if (!row) {
    return {
      tier: "free",
      status: "none",
      provider: null,
      planId: null,
      autoRenew: false,
      isEntitled: false,
      trialEligible,
      trialStartedAt: null,
      trialEndsAt: null,
      currentPeriodStart: null,
      currentPeriodEnd: null,
    };
  }
  let status = row.status || "none";
  const periodEnd = row.current_period_end != null ? Number(row.current_period_end) : null;
  const trialEndsAt = row.trial_ends_at != null ? Number(row.trial_ends_at) : null;
  const effectiveEnd = status === "trialing" ? (trialEndsAt ?? periodEnd) : periodEnd;
  if (AUTH_ENTITLED_STATUSES.has(status) && effectiveEnd !== null && effectiveEnd <= nowMs) {
    status = "expired";
  }
  const isEntitled = AUTH_ENTITLED_STATUSES.has(status);
  return {
    tier: isEntitled ? (row.tier || "pro") : "free",
    status,
    provider: row.provider || null,
    planId: row.plan_id || null,
    autoRenew: Boolean(row.auto_renew),
    isEntitled,
    trialEligible,
    trialStartedAt: row.trial_started_at != null ? Number(row.trial_started_at) : null,
    trialEndsAt,
    currentPeriodStart: row.current_period_start != null ? Number(row.current_period_start) : null,
    currentPeriodEnd: periodEnd,
  };
}

export function issueEntitlementToken({ userId, entitlement, issuer = AUTH_ISSUER_DEFAULT, signingKey, nowMs = Date.now() }) {
  const iat = Math.floor(nowMs / 1000);
  const exp = iat + AUTH_ENTITLEMENT_TTL_SEC;
  return signEdDsaJwt({
    iss: issuer,
    aud: AUTH_ENTITLEMENT_AUDIENCE,
    typ: "entitlement",
    sub: userId,
    tier: entitlement.tier,
    status: entitlement.status,
    provider: entitlement.provider,
    planId: entitlement.planId,
    autoRenew: entitlement.autoRenew,
    isEntitled: entitlement.isEntitled,
    trialEligible: entitlement.trialEligible,
    trialEndsAt: entitlement.trialEndsAt,
    currentPeriodEnd: entitlement.currentPeriodEnd,
    iat,
    exp,
  }, signingKey);
}

export function verifyPkceS256(verifier, challenge) {
  if (typeof verifier !== "string" || typeof challenge !== "string") return false;
  if (verifier.length < 43 || verifier.length > 128 || !/^[A-Za-z0-9\-._~]+$/.test(verifier)) return false;
  const computed = sha256Base64Url(verifier);
  return timingSafeEqualHex(computed, challenge);
}

// Strict 32-byte raw Ed25519 public key (standard base64) -> canonical base64 + SHA-256 base64url thumbprint (jkt).
export function computeEd25519Thumbprint(pubB64) {
  if (typeof pubB64 !== "string") return null;
  const trimmed = pubB64.trim();
  if (trimmed.length < 40 || trimmed.length > 64 || !/^[A-Za-z0-9+/]+=*$/.test(trimmed)) return null;
  const raw = Buffer.from(trimmed, "base64");
  if (raw.length !== 32) return null;
  const normalizedB64 = raw.toString("base64");
  if (normalizedB64 !== trimmed) return null;
  try {
    // Confirm Node crypto accepts the raw 32-byte key as a valid Ed25519 SPKI key.
    crypto.createPublicKey({ key: Buffer.concat([ED25519_SPKI_PREFIX, raw]), format: "der", type: "spki" });
  } catch {
    return null;
  }
  return { raw, normalizedB64, thumbprint: sha256Base64Url(raw) };
}

export function signCloudMintRequestJwt({
  userId,
  apiKeyHead,
  thumbprint,
  clientPublicKey,
  deviceId,
  deviceName = null,
  qrPaired = false,
  issuer = AUTH_ISSUER_DEFAULT,
  signingKey,
  nowMs = Date.now(),
}) {
  const iat = Math.floor(nowMs / 1000);
  const exp = iat + CLOUD_MINT_TTL_SEC;
  const jti = crypto.randomUUID();
  const nonce = randomToken(24);
  const payload = {
    iss: issuer,
    sub: userId,
    aud: `9vibe-host:${apiKeyHead}`,
    jti,
    nonce,
    iat,
    exp,
    scope: ["host:connect"],
    cnf: { jkt: thumbprint },
    deviceId,
    ...(deviceName ? { deviceName: String(deviceName).slice(0, 80) } : {}),
    clientPublicKey,
    qrPaired: Boolean(qrPaired),
  };
  const jwt = signEdDsaJwt(payload, signingKey, { typ: CLOUD_MINT_REQ_TYP });
  return { jwt, jti, nonce, iat, exp };
}

export function verifyCloudMintResponseJwt(
  responseJwt,
  hostPublicKeyB64,
  { expectedHead, expectedIssuer, expectedUserId, expectedNonce, expectedThumbprint, expectedDeviceId, nowMs = Date.now() }
) {
  if (typeof responseJwt !== "string" || typeof hostPublicKeyB64 !== "string") return null;
  let hostPubKey;
  try {
    hostPubKey = publicKeyFromRawBase64(hostPublicKeyB64);
  } catch {
    return null;
  }
  const payload = verifyEdDsaJwt(responseJwt, hostPubKey, {
    expectedHeaderTyp: CLOUD_MINT_RES_TYP,
    expectedIssuer: `9vibe-host:${expectedHead}`,
    expectedAudience: expectedIssuer,
    nowMs,
  });
  if (!payload) return null;
  if (payload.sub !== expectedUserId) return null;
  if (payload.nonce !== expectedNonce) return null;
  if (payload.jkt !== expectedThumbprint) return null;
  if (payload.deviceId !== expectedDeviceId) return null;
  if (typeof payload.bootstrapToken !== "string" || payload.bootstrapToken.length < 24 || payload.bootstrapToken.length > 256) {
    return null;
  }
  if (payload.exp - payload.iat > 600) return null;
  return {
    bootstrapToken: payload.bootstrapToken,
    requiresApproval: Boolean(payload.requiresApproval),
    expiresAt: payload.exp * 1000,
  };
}

export function verifyHostLinkOwnershipProof({
  hostPublicKeyB64,
  userId,
  apiKeyHead,
  hasPairedPhone,
  proof,
  nowMs = Date.now(),
}) {
  if (!hostPublicKeyB64 || !proof || typeof proof !== "object") return false;
  const ts = Number(proof.ts);
  if (!Number.isFinite(ts) || Math.abs(nowMs - ts) > CLOUD_LINK_PROOF_SKEW_MS) return false;
  if (typeof proof.sig !== "string" || proof.sig.length < 64 || proof.sig.length > 128) return false;
  let sigBuf;
  let pubKey;
  try {
    sigBuf = Buffer.from(proof.sig, "base64");
    if (sigBuf.length !== 64) return false;
    pubKey = publicKeyFromRawBase64(hostPublicKeyB64);
  } catch {
    return false;
  }
  const msg = Buffer.from(
    `${CLOUD_LINK_PROOF_LABEL}|${userId}|${apiKeyHead}|${hasPairedPhone ? "1" : "0"}|${Math.trunc(ts)}`,
    "utf8"
  );
  return crypto.verify(null, msg, pubKey, sigBuf);
}
