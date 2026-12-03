// Self-hosted user authentication, identity linking, session management, host binding, and entitlement endpoints.
// Zero changes under web/; mounted directly by backend/createBackend.js.
import crypto from "node:crypto";
import {
  AUTH_ALLOWED_CALLBACK_SCHEMES, AUTH_IP_LIMIT, AUTH_ISSUER_DEFAULT, AUTH_MAX_BODY_BYTES,
  AUTH_OAUTH_CODE_TTL_MS, AUTH_OAUTH_PROVIDERS, AUTH_OAUTH_STATE_TTL_MS, AUTH_OTP_EMAIL_LIMIT,
  AUTH_OTP_IP_LIMIT, AUTH_OTP_LENGTH, AUTH_OTP_MAX_ATTEMPTS, AUTH_OTP_RESEND_COOLDOWN_MS,
  AUTH_OTP_TTL_MS, AUTH_POLL_IP_LIMIT, AUTH_REFRESH_TTL_MS, AUTH_VALID_PLATFORMS,
  AUTH_VALID_PROVIDERS, CLOUD_CONNECT_IP_LIMIT, CLOUD_MINT_TIMEOUT_MS, RELAY_HEAD_PATTERN,
} from "../constants.js";
import { createWriteLimiter } from "../writeLimiter.js";
import { createOtpMailer } from "./mailer.js";
import { createIdentityProviders } from "./providers.js";
import {
  computeEd25519Thumbprint, computeEntitlementState, hashOtpCode, issueAccessToken,
  issueEntitlementToken, loadOrCreateAuthSigningKey, randomToken, sha256Base64Url, sha256Hex,
  signCloudMintRequestJwt, timingSafeEqualHex, verifyCloudMintResponseJwt, verifyEdDsaJwt,
  verifyHostLinkOwnershipProof, verifyPkceS256,
} from "./tokens.js";

const EMAIL_PATTERN = /^[^\s@]+@[^\s@]+\.[^\s@]{2,}$/;
const PKCE_CHALLENGE_PATTERN = /^[A-Za-z0-9_-]{43,128}$/;
const ALLOWED_AVATAR_MIMES = new Set(["image/png", "image/jpeg", "image/webp", "image/gif"]);
const MAX_AVATAR_BYTES = 512 * 1024;
const AVATAR_FETCH_TIMEOUT_MS = 6000;

function isSafeExternalAvatarUrl(rawUrl, allowPrivateForTests = false) {
  if (typeof rawUrl !== "string" || rawUrl.length > 2048) return false;
  let parsed;
  try {
    parsed = new URL(rawUrl);
  } catch {
    return false;
  }
  if (parsed.protocol !== "https:") return false;
  if (allowPrivateForTests) return true;
  const host = parsed.hostname.toLowerCase();
  if (
    host === "localhost"
    || host === "::1"
    || host.endsWith(".local")
    || host.endsWith(".internal")
    || /^127\./.test(host)
    || /^10\./.test(host)
    || /^192\.168\./.test(host)
    || /^169\.254\./.test(host)
    || /^172\.(1[6-9]|2\d|3[01])\./.test(host)
  ) {
    return false;
  }
  return true;
}

function isLivePaidEntitlement(row, nowMs) {
  if (!row) return false;
  if (!["active", "trialing", "grace_period"].includes(row.status)) return false;
  const expiry = row.status === "trialing" ? (row.trial_ends_at ?? row.current_period_end) : row.current_period_end;
  return expiry == null || Number(expiry) > nowMs;
}

function sendJson(res, status, body, extraHeaders = {}) {
  res.writeHead(status, {
    "Content-Type": "application/json",
    "Cache-Control": "no-store",
    Pragma: "no-cache",
    ...extraHeaders,
  });
  res.end(JSON.stringify(body));
}

function sendRedirect(res, location) {
  res.writeHead(302, {
    Location: location,
    "Cache-Control": "no-store",
    Pragma: "no-cache",
  });
  res.end();
}

function escapeHtml(s) {
  return String(s).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");
}

// Authentic TAO horizontal brand lockup extracted from
// docs/brand/tao-brand-assets-kit/02_in_app_ui/tao-horizontal-for-{light,dark}-bg.svg.
const TAO_BRAND_LOCKUP_SVG = `<svg class="brand-lockup" viewBox="48 52 1100 256" fill="none" xmlns="http://www.w3.org/2000/svg" role="img" aria-label="TAO">
  <g transform="translate(220,180) scale(0.62) translate(-535.8,-408.6)">
    <rect x="677.21" y="211.35" width="126.51" height="126.51" rx="15.48" ry="15.48" fill="var(--tao-spark)"/>
    <g fill="var(--tao-ink)">
      <rect x="267.91" y="513.49" width="83.35" height="81.86" rx="4"/>
      <rect x="351.26" y="427.16" width="86.33" height="86.33" rx="4"/>
      <path d="M 437.58,333.4 L 650.42,333.4 L 650.42,605.77 L 549.21,605.77 L 549.21,427.16 L 437.58,427.16 Z" stroke="var(--tao-ink)" stroke-width="6" stroke-linejoin="round"/>
    </g>
  </g>
  <g transform="translate(790,180) scale(1.38) translate(-526.14,-785.86)" fill="var(--tao-ink)" fill-rule="evenodd">
    <path d="M 272.37,735.26 L 370.6,735.26 L 370.6,755.5 L 331.91,755.5 L 331.91,836.47 L 311.07,836.47 L 311.07,755.5 L 272.37,755.5 Z"/>
    <path d="M 494.14,735.26 L 553.67,735.26 L 574.51,756.09 L 574.51,836.47 L 553.67,836.47 L 553.67,800.74 L 494.14,800.74 L 494.14,836.47 L 473.3,836.47 L 473.3,756.09 Z M 501.58,755.5 L 546.23,755.5 L 553.67,762.94 L 553.67,781.4 L 494.14,781.4 L 494.14,762.94 Z"/>
    <path d="M 699.53,735.26 L 759.07,735.26 L 779.91,756.09 L 779.91,815.63 L 759.07,836.47 L 699.53,836.47 L 678.7,815.63 L 678.7,756.09 Z M 706.98,756.09 L 751.63,756.09 L 759.07,763.53 L 759.07,808.19 L 751.63,815.63 L 706.98,815.63 L 699.53,808.19 L 699.53,763.53 Z"/>
  </g>
</svg>`;

const TAO_FAVICON_DATA_URI = "data:image/svg+xml," + encodeURIComponent(
  `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 512 512"><rect width="512" height="512" rx="112" fill="#14151B"/><g transform="translate(256,256) scale(0.74) translate(-535.8,-408.6)"><rect x="677.21" y="211.35" width="126.51" height="126.51" rx="15.48" ry="15.48" fill="#A15FFC"/><g fill="#FFFFFF"><rect x="267.91" y="513.49" width="83.35" height="81.86" rx="4"/><rect x="351.26" y="427.16" width="86.33" height="86.33" rx="4"/><path d="M 437.58,333.4 L 650.42,333.4 L 650.42,605.77 L 549.21,605.77 L 549.21,427.16 L 437.58,427.16 Z" stroke="#FFFFFF" stroke-width="6" stroke-linejoin="round"/></g></g></svg>`
);

const TAO_PIXEL_CHECK_SVG = `<svg width="22" height="22" viewBox="0 0 11 11" fill="none" xmlns="http://www.w3.org/2000/svg" shape-rendering="crispEdges" aria-hidden="true">
  <rect x="8" y="2" width="1" height="1" fill="currentColor"/>
  <rect x="7" y="3" width="1" height="1" fill="currentColor"/>
  <rect x="6" y="4" width="1" height="1" fill="currentColor"/>
  <rect x="5" y="5" width="1" height="1" fill="currentColor"/>
  <rect x="4" y="6" width="1" height="1" fill="currentColor"/>
  <rect x="3" y="5" width="1" height="1" fill="currentColor"/>
  <rect x="2" y="4" width="1" height="1" fill="currentColor"/>
  <rect x="4" y="7" width="1" height="1" fill="currentColor"/>
  <rect x="5" y="6" width="1" height="1" fill="currentColor"/>
  <rect x="6" y="5" width="1" height="1" fill="currentColor"/>
  <rect x="7" y="4" width="1" height="1" fill="currentColor"/>
  <rect x="8" y="3" width="1" height="1" fill="currentColor"/>
</svg>`;

const TAO_PIXEL_ALERT_SVG = `<svg width="22" height="22" viewBox="0 0 11 11" fill="none" xmlns="http://www.w3.org/2000/svg" shape-rendering="crispEdges" aria-hidden="true">
  <rect x="5" y="2" width="1" height="5" fill="currentColor"/>
  <rect x="5" y="8" width="1" height="1" fill="currentColor"/>
</svg>`;

const TAO_AUTH_PAGE_CSS = `
      :root {
        color-scheme: light dark;
        --bg: #f8f7f4;
        --dot: rgba(17, 17, 19, 0.085);
        --card: #ffffff;
        --card-border: rgba(17, 17, 19, 0.09);
        --card-shadow: 0 24px 60px -20px rgba(17, 17, 19, 0.12), 0 2px 10px rgba(17, 17, 19, 0.04);
        --fg: #111113;
        --tao-ink: #14151b;
        --tao-spark: #8b46f6;
        --muted: #686870;
        --subtle: #9a9aa2;
        --badge-bg: rgba(17, 17, 19, 0.05);
        --badge-border: rgba(17, 17, 19, 0.08);
        --cta-bg: #111113;
        --cta-fg: #ffffff;
        --cta-hover: #26262a;
        --status-dot: #1f9d55;
        --err-dot: #c93b3b;
        font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "PingFang SC", "Hiragino Sans GB", "Segoe UI", sans-serif;
      }
      @media (prefers-color-scheme: dark) {
        :root {
          --bg: #0a0a0c;
          --dot: rgba(255, 255, 255, 0.075);
          --card: #131316;
          --card-border: rgba(255, 255, 255, 0.09);
          --card-shadow: 0 32px 72px -16px rgba(0, 0, 0, 0.72), 0 1px 0 rgba(255, 255, 255, 0.04) inset;
          --fg: #f5f5f7;
          --tao-ink: #ffffff;
          --tao-spark: #a15ffc;
          --muted: #9898a2;
          --subtle: #666670;
          --badge-bg: rgba(255, 255, 255, 0.06);
          --badge-border: rgba(255, 255, 255, 0.10);
          --cta-bg: #f5f5f7;
          --cta-fg: #0b0b0d;
          --cta-hover: #e2e2e7;
          --status-dot: #34d399;
          --err-dot: #f87171;
        }
      }
      * { box-sizing: border-box; }
      body {
        min-height: 100vh;
        margin: 0;
        display: grid;
        place-items: center;
        padding: 32px 20px;
        background-color: var(--bg);
        background-image: radial-gradient(var(--dot) 1px, transparent 1px);
        background-size: 20px 20px;
        color: var(--fg);
        -webkit-font-smoothing: antialiased;
      }
      main {
        width: min(100%, 440px);
        border: 1px solid var(--card-border);
        border-radius: 22px;
        background: var(--card);
        box-shadow: var(--card-shadow);
        padding: 28px 28px 30px;
        animation: tao-enter 260ms cubic-bezier(0.22, 1, 0.36, 1) both;
      }
      @keyframes tao-enter {
        from { opacity: 0; transform: translateY(8px) scale(0.985); }
        to { opacity: 1; transform: translateY(0) scale(1); }
      }
      .top {
        display: flex;
        align-items: center;
        justify-content: space-between;
        gap: 12px;
        margin-bottom: 28px;
      }
      .brand {
        display: inline-flex;
        align-items: center;
      }
      .brand-lockup {
        height: 26px;
        width: auto;
        display: block;
      }
      .status-pill {
        display: inline-flex;
        align-items: center;
        gap: 6px;
        padding: 5px 10px;
        border-radius: 999px;
        background: var(--badge-bg);
        border: 1px solid var(--badge-border);
        font-family: ui-monospace, "SF Mono", Menlo, monospace;
        font-size: 10.5px;
        font-weight: 600;
        letter-spacing: 0.08em;
        color: var(--muted);
        text-transform: uppercase;
      }
      .pixel-dot {
        width: 6px;
        height: 6px;
        background: var(--status-dot);
        display: inline-block;
      }
      .pixel-dot.error { background: var(--err-dot); }
      .emblem {
        width: 48px;
        height: 48px;
        border-radius: 14px;
        background: var(--badge-bg);
        border: 1px solid var(--badge-border);
        display: grid;
        place-items: center;
        color: var(--fg);
        margin-bottom: 18px;
      }
      .emblem.error { color: var(--err-dot); }
      h1 {
        margin: 0;
        font-size: 24px;
        font-weight: 650;
        line-height: 1.22;
        letter-spacing: -0.025em;
        color: var(--fg);
      }
      .sub-en {
        margin: 5px 0 0;
        font-family: ui-monospace, "SF Mono", Menlo, monospace;
        font-size: 11px;
        letter-spacing: 0.1em;
        text-transform: uppercase;
        color: var(--subtle);
      }
      .description {
        margin: 14px 0 0;
        font-size: 14px;
        line-height: 1.65;
        color: var(--muted);
      }
      .description-en {
        margin: 6px 0 0;
        font-size: 12.5px;
        line-height: 1.55;
        color: var(--subtle);
      }
      .actions {
        margin-top: 26px;
        display: flex;
        align-items: center;
        gap: 12px;
        flex-wrap: wrap;
      }
      .btn {
        display: inline-flex;
        align-items: center;
        justify-content: center;
        gap: 8px;
        width: 100%;
        height: 46px;
        padding: 0 22px;
        border-radius: 999px;
        background: var(--cta-bg);
        color: var(--cta-fg);
        text-decoration: none;
        font-size: 14.5px;
        font-weight: 600;
        letter-spacing: -0.01em;
        transition: background-color 140ms ease, transform 120ms ease;
      }
      .btn:hover { background: var(--cta-hover); }
      .btn:active { transform: scale(0.988); }
      .footnote {
        margin: 14px 0 0;
        text-align: center;
        font-size: 12px;
        color: var(--subtle);
      }
`;

function sendOAuthErrorHtml(res, status, message) {
  res.writeHead(status, {
    "Content-Type": "text/html; charset=utf-8",
    "Cache-Control": "no-store",
    "Referrer-Policy": "no-referrer",
    "X-Content-Type-Options": "nosniff",
  });
  res.end(`<!doctype html>
<html lang="zh-Hans">
  <head>
    <meta charset="utf-8" />
    <meta name="viewport" content="width=device-width,initial-scale=1" />
    <meta name="color-scheme" content="light dark" />
    <link rel="icon" type="image/svg+xml" href="${TAO_FAVICON_DATA_URI}" />
    <title>TAO</title>
    <style>${TAO_AUTH_PAGE_CSS}</style>
  </head>
  <body>
    <main>
      <div class="top">
        <div class="brand">${TAO_BRAND_LOCKUP_SVG}</div>
        <span class="status-pill"><span class="pixel-dot error"></span>Error</span>
      </div>
      <div class="emblem error">${TAO_PIXEL_ALERT_SVG}</div>
      <h1>登录授权未完成</h1>
      <p class="sub-en">Sign-in did not complete</p>
      <p class="description">${escapeHtml(message)}</p>
      <p class="footnote">请关闭此页面并返回 TAO 重试。</p>
    </main>
  </body>
</html>`);
}

function sendDesktopBridgeHtml(res, { loopbackUrl, appSchemeUrl, errorMessage = null }) {
  const isError = Boolean(errorMessage);
  const safeAppUrl = escapeHtml(appSchemeUrl);
  const jsLoopback = JSON.stringify(loopbackUrl);
  const jsAppUrl = JSON.stringify(appSchemeUrl);
  const statusLabel = isError ? "Error" : "Connected";
  const heading = isError ? "登录授权未完成" : "登录授权已完成";
  const subEn = isError ? "Authorization error" : "Authorization complete";
  const descZh = isError
    ? `${escapeHtml(errorMessage)} 请返回 TAO 重试。`
    : "正在自动返回 TAO，你可以直接关闭此标签页；若未自动跳转，请点击下方按钮。";
  const descEn = isError
    ? "Return to TAO to try again."
    : "Returning you to TAO automatically. If nothing happens, click below.";
  const buttonLabel = isError ? "返回 TAO" : "返回 TAO · 开掏！";

  res.writeHead(200, {
    "Content-Type": "text/html; charset=utf-8",
    "Cache-Control": "no-store",
    Pragma: "no-cache",
    "Referrer-Policy": "no-referrer",
    "X-Content-Type-Options": "nosniff",
  });
  res.end(`<!doctype html>
<html lang="zh-Hans">
  <head>
    <meta charset="utf-8" />
    <meta name="viewport" content="width=device-width, initial-scale=1" />
    <meta name="color-scheme" content="light dark" />
    <link rel="icon" type="image/svg+xml" href="${TAO_FAVICON_DATA_URI}" />
    <title>TAO</title>
    <style>${TAO_AUTH_PAGE_CSS}</style>
  </head>
  <body>
    <main>
      <div class="top">
        <div class="brand">${TAO_BRAND_LOCKUP_SVG}</div>
        <span class="status-pill"><span class="pixel-dot${isError ? " error" : ""}"></span>${statusLabel}</span>
      </div>
      <div class="emblem${isError ? " error" : ""}">${isError ? TAO_PIXEL_ALERT_SVG : TAO_PIXEL_CHECK_SVG}</div>
      <h1>${heading}</h1>
      <p class="sub-en">${subEn}</p>
      <p class="description">${descZh}</p>
      <p class="description-en">${descEn}</p>
      <div class="actions">
        <a class="btn" id="open-app" href="${safeAppUrl}">${buttonLabel}</a>
      </div>
      ${isError ? "" : '<p class="footnote">现在可以安全关闭此页面</p>'}
    </main>
    <script>
      (function () {
        var loopback = ${jsLoopback};
        var appUrl = ${jsAppUrl};
        try { fetch(loopback, { mode: "no-cors", keepalive: true }).catch(function () {}); } catch (e) {}
        setTimeout(function () {
          try { window.location.href = appUrl; } catch (e) {}
        }, 120);
        ${isError ? "" : 'setTimeout(function () { try { window.close(); } catch (e) {} }, 1200);'}
      })();
    </script>
  </body>
</html>`);
}

async function readJsonBody(req) {
  const chunks = [];
  let size = 0;
  for await (const chunk of req) {
    size += chunk.length;
    if (size > AUTH_MAX_BODY_BYTES) throw Object.assign(new Error("Request body too large"), { status: 413 });
    chunks.push(chunk);
  }
  const rawText = Buffer.concat(chunks).toString("utf8").trim();
  if (!rawText) return {};
  try {
    const parsed = JSON.parse(rawText);
    if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) {
      throw Object.assign(new Error("Body must be a JSON object"), { status: 400 });
    }
    return parsed;
  } catch (e) {
    if (e.status) throw e;
    throw Object.assign(new Error("Invalid JSON body"), { status: 400 });
  }
}

function normalizeEmail(value) {
  if (typeof value !== "string") return null;
  const normalized = value.trim().toLowerCase();
  if (normalized.length < 5 || normalized.length > 254 || !EMAIL_PATTERN.test(normalized)) return null;
  return normalized;
}

function normalizeDeviceMeta(body) {
  const deviceId = typeof body?.deviceId === "string" && body.deviceId.trim().length > 0 && body.deviceId.trim().length <= 128
    ? body.deviceId.trim()
    : `dev-${crypto.randomUUID()}`;
  const rawPlat = typeof body?.platform === "string" ? body.platform.trim().toLowerCase() : "ios";
  const platform = AUTH_VALID_PLATFORMS.has(rawPlat) ? rawPlat : "ios";
  const deviceName = typeof body?.deviceName === "string" && body.deviceName.trim()
    ? body.deviceName.trim().slice(0, 80)
    : null;
  return { deviceId, platform, deviceName };
}

export function isAllowedClientRedirectUri(uri) {
  if (typeof uri !== "string" || uri.length > 512) return false;
  let parsed;
  try {
    parsed = new URL(uri);
  } catch {
    return false;
  }
  if (AUTH_ALLOWED_CALLBACK_SCHEMES.has(parsed.protocol)) {
    return parsed.hostname === "auth" && (parsed.pathname === "/callback" || parsed.pathname === "");
  }
  if (parsed.protocol === "http:" && parsed.hostname === "127.0.0.1" && parsed.pathname === "/callback") {
    const port = Number(parsed.port);
    return Number.isInteger(port) && port >= 1024 && port <= 65535;
  }
  return false;
}

function bearerTokenFrom(req) {
  const raw = req.headers.authorization;
  const value = Array.isArray(raw) ? raw[0] : raw;
  if (typeof value !== "string" || !value.startsWith("Bearer ")) return null;
  const token = value.slice(7).trim();
  return token.length > 0 ? token : null;
}

function isSafeExternalTunnelUrl(rawUrl, issuerOrigin, allowPrivateForTests = false) {
  if (!isSafeExternalAvatarUrl(rawUrl, allowPrivateForTests)) return false;
  try {
    const parsed = new URL(rawUrl);
    if (issuerOrigin && parsed.origin === issuerOrigin) return false;
    return true;
  } catch {
    return false;
  }
}

function parseSqliteTimestampMs(value) {
  if (typeof value === "number" && Number.isFinite(value)) return value;
  if (typeof value !== "string" || !value.trim()) return null;
  const trimmed = value.trim();
  const normalized = /^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}/.test(trimmed)
    ? `${trimmed.replace(" ", "T")}Z`
    : trimmed;
  const ms = Date.parse(normalized);
  return Number.isFinite(ms) ? ms : null;
}

export function createAuthHandler({
  db,
  env = {},
  hub = null,
  now = Date.now,
  fetchImpl = globalThis.fetch,
  customOtpSender = null,
  appleJwksOverride = null,
} = {}) {
  const raw = db.raw;
  const issuer = (env.AUTH_ISSUER || AUTH_ISSUER_DEFAULT).replace(/\/+$/, "");
  let issuerOrigin = null;
  try { issuerOrigin = new URL(issuer).origin; } catch {}
  const signingKey = loadOrCreateAuthSigningKey({ db, env, now });
  const mailer = createOtpMailer({ env, fetchImpl, customSender: customOtpSender });
  const providers = createIdentityProviders({ env, fetchImpl, now, appleJwksOverride });

  const ipLimiter = createWriteLimiter(AUTH_IP_LIMIT, now);
  const pollIpLimiter = createWriteLimiter(AUTH_POLL_IP_LIMIT, now);
  const otpIpLimiter = createWriteLimiter(AUTH_OTP_IP_LIMIT, now);
  const otpEmailLimiter = createWriteLimiter(AUTH_OTP_EMAIL_LIMIT, now);
  const cloudConnectIpLimiter = createWriteLimiter(CLOUD_CONNECT_IP_LIMIT, now);

  // ---- DB helpers ----

  function serializeUser(userRow) {
    const cachedAvatarUrl = userRow.avatar_blob && userRow.avatar_updated_at
      ? `${issuer}/api/auth/avatar/${encodeURIComponent(userRow.id)}?v=${Number(userRow.avatar_updated_at)}`
      : null;
    return {
      id: userRow.id,
      email: userRow.email || null,
      emailVerified: userRow.email_verified_at != null,
      displayName: userRow.display_name || null,
      avatarUrl: cachedAvatarUrl || userRow.avatar_url || null,
      status: userRow.status,
      createdAt: Number(userRow.created_at),
      firstMobilePairedAt: userRow.first_mobile_paired_at != null ? Number(userRow.first_mobile_paired_at) : null,
    };
  }

  // Downloads and caches a user's OAuth profile picture inside SQLite so clients in all regions load it reliably.
  async function ensureUserAvatarCached(userId, preferredSourceUrl = null, currentNow = now()) {
    try {
      const user = raw.prepare(
        "SELECT id, avatar_url, avatar_blob, avatar_updated_at FROM users WHERE id = ? AND deleted_at IS NULL AND status = 'active'"
      ).get(userId);
      if (!user) return;
      const isCustomFetch = fetchImpl !== globalThis.fetch;
      let sourceUrl = preferredSourceUrl || user.avatar_url || null;
      if (!sourceUrl) {
        const idRow = raw.prepare(
          "SELECT avatar_url FROM user_identities WHERE user_id = ? AND avatar_url IS NOT NULL ORDER BY last_used_at DESC LIMIT 1"
        ).get(userId);
        sourceUrl = idRow?.avatar_url || null;
      }
      if (!sourceUrl || !isSafeExternalAvatarUrl(sourceUrl, isCustomFetch)) return;
      // Avoid unnecessary upstream refetches when already cached for the same URL.
      if (user.avatar_blob && user.avatar_url === sourceUrl && Number(user.avatar_updated_at || 0) > 0) {
        return;
      }
      const controller = new AbortController();
      const timer = setTimeout(() => controller.abort(), AVATAR_FETCH_TIMEOUT_MS);
      let res;
      try {
        res = await fetchImpl(sourceUrl, {
          headers: { Accept: "image/png,image/jpeg,image/webp,image/gif,*/*;q=0.5", "User-Agent": "TAO-AvatarCache/1.0" },
          signal: controller.signal,
        });
      } finally {
        clearTimeout(timer);
      }
      if (!res?.ok) return;
      const rawMime = (res.headers?.get?.("content-type") || "").split(";")[0].trim().toLowerCase();
      const mime = rawMime === "image/jpg" ? "image/jpeg" : rawMime;
      if (!ALLOWED_AVATAR_MIMES.has(mime)) return;
      const buf = Buffer.from(await res.arrayBuffer());
      if (buf.length === 0 || buf.length > MAX_AVATAR_BYTES) return;
      raw.prepare(
        "UPDATE users SET avatar_url = ?, avatar_blob = ?, avatar_mime = ?, avatar_updated_at = ?, updated_at = ? WHERE id = ? AND deleted_at IS NULL"
      ).run(sourceUrl, buf, mime, currentNow, currentNow, userId);
    } catch {
      // Avatar caching is strictly best-effort; never fail auth or profile loads if an upstream CDN times out.
    }
  }

  function listIdentities(userId) {
    return raw.prepare(
      "SELECT provider, email, display_name, avatar_url, created_at, last_used_at FROM user_identities WHERE user_id = ? ORDER BY created_at ASC"
    ).all(userId).map((r) => ({
      provider: r.provider,
      email: r.email || null,
      displayName: r.display_name || null,
      avatarUrl: r.avatar_url || null,
      linkedAt: Number(r.created_at),
      lastUsedAt: Number(r.last_used_at),
    }));
  }

  function isHostSessionOnline(apiKeyHead, sessionRow, currentNow = now()) {
    if (hub?.presence?.(apiKeyHead)) return true;
    if (!sessionRow?.tunnelUrl) return false;
    // Relay-backed hosts only count as online while attached to the relay control leg.
    try {
      if (issuerOrigin && new URL(sessionRow.tunnelUrl).origin === issuerOrigin) return false;
    } catch {}
    if (!sessionRow.agentOnline) return false;
    const seenMs = parseSqliteTimestampMs(sessionRow.agentSeenAt);
    if (seenMs == null) return false;
    return currentNow - seenMs <= 3 * 60 * 1000;
  }

  function getUserFirstMobilePairedAt(userId) {
    const row = raw.prepare("SELECT first_mobile_paired_at FROM users WHERE id = ?").get(userId);
    return row?.first_mobile_paired_at != null ? Number(row.first_mobile_paired_at) : null;
  }

  function listUserHosts(userId, currentNow = now(), userFirstMobilePairedAtOverride = undefined) {
    const userPairedAt = userFirstMobilePairedAtOverride !== undefined
      ? userFirstMobilePairedAtOverride
      : getUserFirstMobilePairedAt(userId);
    return raw.prepare(
      `SELECT uh.api_key_head, uh.label, uh.linked_at, uh.last_seen_at, uh.first_qr_paired_at,
              s.tunnelUrl, s.hostPublicKey, s.hostX25519Key, s.agentOnline, s.agentSeenAt
       FROM user_hosts uh
       LEFT JOIN sessions s ON s.apiKey = uh.api_key_head
       WHERE uh.user_id = ?
       ORDER BY uh.linked_at DESC`
    ).all(userId).map((r) => {
      const firstQrPairedAt = r.first_qr_paired_at != null ? Number(r.first_qr_paired_at) : null;
      const online = isHostSessionOnline(r.api_key_head, r, currentNow);
      const hostKeys = (r.hostPublicKey && r.hostX25519Key)
        ? { ed: r.hostPublicKey, x: r.hostX25519Key }
        : null;
      return {
        apiKeyHead: r.api_key_head,
        label: r.label || null,
        linkedAt: Number(r.linked_at),
        lastSeenAt: Number(r.last_seen_at),
        firstQrPairedAt,
        online,
        canAutoConnect: firstQrPairedAt != null || userPairedAt != null,
        hostKeys,
      };
    });
  }

  function loadAccountSnapshot(userId, currentNow = now()) {
    const user = raw.prepare("SELECT * FROM users WHERE id = ? AND deleted_at IS NULL AND status = 'active'").get(userId);
    if (!user) return null;
    const entRow = raw.prepare("SELECT * FROM entitlements WHERE user_id = ?").get(userId);
    const entitlement = computeEntitlementState({ user, row: entRow, nowMs: currentNow });
    const entitlementToken = issueEntitlementToken({ userId: user.id, entitlement, issuer, signingKey, nowMs: currentNow });
    const userPairedAt = user.first_mobile_paired_at != null ? Number(user.first_mobile_paired_at) : null;
    return {
      user: serializeUser(user),
      identities: listIdentities(user.id),
      entitlement,
      entitlementToken,
      hosts: listUserHosts(user.id, currentNow, userPairedAt),
    };
  }

  function createSessionForUser({ userId, deviceId, platform, deviceName, ip, familyId = null, currentNow = now() }) {
    const sessionId = crypto.randomUUID();
    const tokenFamilyId = familyId || crypto.randomUUID();
    const refreshToken = randomToken(32, "9vr_");
    const refreshHash = sha256Hex(refreshToken);
    const expiresAt = currentNow + AUTH_REFRESH_TTL_MS;
    raw.prepare(
      `INSERT INTO auth_sessions
         (id, user_id, device_id, platform, device_name, refresh_token_hash, token_family_id, created_at, last_used_at, expires_at, ip_address)
       VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`
    ).run(sessionId, userId, deviceId, platform, deviceName, refreshHash, tokenFamilyId, currentNow, currentNow, expiresAt, ip || null);

    const access = issueAccessToken({ userId, sessionId, deviceId, platform, issuer, signingKey, nowMs: currentNow });
    return {
      id: sessionId,
      accessToken: access.accessToken,
      refreshToken,
      expiresIn: access.expiresIn,
      expiresAt: access.expiresAt,
    };
  }

  // Upserts or links an authenticated identity atomically (prevents race conditions & unverified email account takeover).
  function resolveOrLinkIdentity({ provider, providerSub, email, emailVerified, displayName, avatarUrl, linkUserId = null, currentNow = now() }) {
    raw.exec("BEGIN IMMEDIATE");
    try {
      const existingIdentity = raw.prepare(
        "SELECT id, user_id FROM user_identities WHERE provider = ? AND provider_sub = ?"
      ).get(provider, providerSub);

      if (linkUserId) {
        const targetUser = raw.prepare("SELECT * FROM users WHERE id = ? AND deleted_at IS NULL AND status = 'active'").get(linkUserId);
        if (!targetUser) throw Object.assign(new Error("Account not found"), { status: 404 });

        const sameProviderOther = raw.prepare(
          "SELECT id FROM user_identities WHERE user_id = ? AND provider = ? AND provider_sub != ?"
        ).get(linkUserId, provider, providerSub);
        if (sameProviderOther) {
          throw Object.assign(new Error("A different account is already linked for this sign-in method. Unlink it first."), { status: 409 });
        }

        let mergedSourceUser = null;
        if (existingIdentity && existingIdentity.user_id !== linkUserId) {
          const otherUserId = existingIdentity.user_id;
          mergedSourceUser = raw.prepare("SELECT * FROM users WHERE id = ?").get(otherUserId);
          const targetEnt = raw.prepare("SELECT * FROM entitlements WHERE user_id = ?").get(linkUserId);
          const otherEnt = raw.prepare("SELECT * FROM entitlements WHERE user_id = ?").get(otherUserId);
          if (isLivePaidEntitlement(targetEnt, currentNow) && isLivePaidEntitlement(otherEnt, currentNow)) {
            throw Object.assign(new Error("Both accounts have active subscriptions and cannot be merged automatically."), { status: 409 });
          }

          // Reassign the freshly verified identity to the signed-in account.
          raw.prepare(
            "UPDATE user_identities SET user_id = ?, email = COALESCE(?, email), display_name = COALESCE(?, display_name), avatar_url = COALESCE(?, avatar_url), last_used_at = ? WHERE id = ?"
          ).run(linkUserId, email || null, displayName || null, avatarUrl || null, currentNow, existingIdentity.id);

          // Preserve earliest non-null trial_used_at so merging cannot reset 3-day free trial eligibility.
          const trials = [targetUser.trial_used_at, mergedSourceUser?.trial_used_at].filter((v) => v != null).map(Number);
          if (trials.length > 0) {
            const earliestTrial = Math.min(...trials);
            if (targetUser.trial_used_at == null || earliestTrial < Number(targetUser.trial_used_at)) {
              raw.prepare("UPDATE users SET trial_used_at = ?, updated_at = ? WHERE id = ?")
                .run(earliestTrial, currentNow, linkUserId);
            }
          }

          // Preserve earliest non-null first_mobile_paired_at so merging keeps Cloud Connect unlocked.
          const pairedTimes = [targetUser.first_mobile_paired_at, mergedSourceUser?.first_mobile_paired_at]
            .filter((v) => v != null).map(Number);
          if (pairedTimes.length > 0) {
            const earliestPaired = Math.min(...pairedTimes);
            if (targetUser.first_mobile_paired_at == null || earliestPaired < Number(targetUser.first_mobile_paired_at)) {
              raw.prepare("UPDATE users SET first_mobile_paired_at = ?, updated_at = ? WHERE id = ?")
                .run(earliestPaired, currentNow, linkUserId);
            }
          }

          const remainingOnOther = Number(
            raw.prepare("SELECT COUNT(*) AS c FROM user_identities WHERE user_id = ?").get(otherUserId)?.c || 0
          );
          if (remainingOnOther === 0) {
            // Migrate linked hosts, non-conflicting entitlement/billing records, and archive the orphaned duplicate account.
            raw.prepare(
              `INSERT INTO user_hosts (user_id, api_key_head, label, linked_at, last_seen_at, first_qr_paired_at)
               SELECT ?, api_key_head, label, linked_at, last_seen_at, first_qr_paired_at FROM user_hosts WHERE user_id = ?
               ON CONFLICT(user_id, api_key_head) DO UPDATE SET
                 label = COALESCE(user_hosts.label, excluded.label),
                 last_seen_at = MAX(user_hosts.last_seen_at, excluded.last_seen_at),
                 first_qr_paired_at = COALESCE(user_hosts.first_qr_paired_at, excluded.first_qr_paired_at)`
            ).run(linkUserId, otherUserId);
            raw.prepare("DELETE FROM user_hosts WHERE user_id = ?").run(otherUserId);

            if (otherEnt && !isLivePaidEntitlement(targetEnt, currentNow)) {
              raw.prepare("DELETE FROM entitlements WHERE user_id = ?").run(linkUserId);
              raw.prepare("UPDATE entitlements SET user_id = ?, updated_at = ? WHERE user_id = ?")
                .run(linkUserId, currentNow, otherUserId);
            } else {
              raw.prepare("DELETE FROM entitlements WHERE user_id = ?").run(otherUserId);
            }
            raw.prepare("UPDATE billing_customers SET user_id = ? WHERE user_id = ?").run(linkUserId, otherUserId);
            raw.prepare("UPDATE auth_sessions SET revoked_at = COALESCE(revoked_at, ?) WHERE user_id = ?").run(currentNow, otherUserId);
            raw.prepare("DELETE FROM oauth_exchange_codes WHERE user_id = ?").run(otherUserId);
            raw.prepare("DELETE FROM oauth_states WHERE link_user_id = ?").run(otherUserId);
            raw.prepare("DELETE FROM email_otp_codes WHERE user_id = ?").run(otherUserId);
            raw.prepare(
              "UPDATE users SET email = NULL, email_verified_at = NULL, avatar_blob = NULL, avatar_mime = NULL, avatar_updated_at = NULL, status = 'merged', deleted_at = ?, updated_at = ? WHERE id = ?"
            ).run(currentNow, currentNow, otherUserId);
          } else if (provider === "email_otp" && email && emailVerified && mergedSourceUser?.email === email) {
            raw.prepare("UPDATE users SET email = NULL, email_verified_at = NULL, updated_at = ? WHERE id = ?")
              .run(currentNow, otherUserId);
          }
        } else if (existingIdentity) {
          raw.prepare(
            "UPDATE user_identities SET email = COALESCE(?, email), display_name = COALESCE(?, display_name), avatar_url = COALESCE(?, avatar_url), last_used_at = ? WHERE id = ?"
          ).run(email || null, displayName || null, avatarUrl || null, currentNow, existingIdentity.id);
        } else {
          raw.prepare(
            "INSERT INTO user_identities (id, user_id, provider, provider_sub, email, display_name, avatar_url, created_at, last_used_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)"
          ).run(crypto.randomUUID(), linkUserId, provider, providerSub, email || null, displayName || null, avatarUrl || null, currentNow, currentNow);
        }

        const bestName = displayName || mergedSourceUser?.display_name || null;
        const bestAvatarUrl = avatarUrl || mergedSourceUser?.avatar_url || null;
        if (bestName || bestAvatarUrl) {
          raw.prepare(
            "UPDATE users SET display_name = COALESCE(display_name, ?), avatar_url = COALESCE(avatar_url, ?), updated_at = ? WHERE id = ?"
          ).run(bestName, bestAvatarUrl, currentNow, linkUserId);
        }
        if (!targetUser.avatar_blob && mergedSourceUser?.avatar_blob) {
          raw.prepare(
            "UPDATE users SET avatar_blob = ?, avatar_mime = ?, avatar_updated_at = ?, updated_at = ? WHERE id = ? AND avatar_blob IS NULL"
          ).run(mergedSourceUser.avatar_blob, mergedSourceUser.avatar_mime, mergedSourceUser.avatar_updated_at || currentNow, currentNow, linkUserId);
        }
        if (email && emailVerified && !targetUser.email) {
          const conflict = raw.prepare("SELECT id FROM users WHERE email = ? AND deleted_at IS NULL AND id != ?").get(email, linkUserId);
          if (!conflict) {
            raw.prepare("UPDATE users SET email = ?, email_verified_at = ?, updated_at = ? WHERE id = ?")
              .run(email, currentNow, currentNow, linkUserId);
          }
        }
        raw.exec("COMMIT");
        return linkUserId;
      }

      // Login mode:
      let userId = null;
      if (existingIdentity) {
        const u = raw.prepare("SELECT id, status, deleted_at FROM users WHERE id = ?").get(existingIdentity.user_id);
        if (!u || u.deleted_at != null || u.status !== "active") {
          throw Object.assign(new Error("Account is no longer active"), { status: 403 });
        }
        userId = u.id;
        raw.prepare(
          "UPDATE user_identities SET email = COALESCE(?, email), display_name = COALESCE(?, display_name), avatar_url = COALESCE(?, avatar_url), last_used_at = ? WHERE id = ?"
        ).run(email || null, displayName || null, avatarUrl || null, currentNow, existingIdentity.id);
        if (displayName || avatarUrl) {
          raw.prepare(
            "UPDATE users SET display_name = COALESCE(display_name, ?), avatar_url = COALESCE(avatar_url, ?), updated_at = ? WHERE id = ?"
          ).run(displayName || null, avatarUrl || null, currentNow, userId);
        }
        raw.exec("COMMIT");
        return userId;
      }

      // Auto-merge ONLY when the identity provider cryptographically verified the email address.
      if (email && emailVerified) {
        const byEmail = raw.prepare("SELECT id, status FROM users WHERE email = ? AND deleted_at IS NULL").get(email);
        if (byEmail) {
          if (byEmail.status !== "active") throw Object.assign(new Error("Account is suspended"), { status: 403 });
          userId = byEmail.id;
          raw.prepare(
            "UPDATE users SET email_verified_at = COALESCE(email_verified_at, ?), display_name = COALESCE(display_name, ?), avatar_url = COALESCE(avatar_url, ?), updated_at = ? WHERE id = ?"
          ).run(currentNow, displayName || null, avatarUrl || null, currentNow, userId);
        }
      }

      if (!userId) {
        userId = crypto.randomUUID();
        raw.prepare(
          "INSERT INTO users (id, email, email_verified_at, display_name, avatar_url, status, created_at, updated_at) VALUES (?, ?, ?, ?, ?, 'active', ?, ?)"
        ).run(
          userId,
          email && emailVerified ? email : null,
          email && emailVerified ? currentNow : null,
          displayName || (email ? email.split("@")[0].slice(0, 60) : null),
          avatarUrl || null,
          currentNow,
          currentNow
        );
      }

      raw.prepare(
        "INSERT INTO user_identities (id, user_id, provider, provider_sub, email, display_name, avatar_url, created_at, last_used_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)"
      ).run(crypto.randomUUID(), userId, provider, providerSub, email || null, displayName || null, avatarUrl || null, currentNow, currentNow);

      raw.exec("COMMIT");
      return userId;
    } catch (e) {
      if (raw.isTransaction) raw.exec("ROLLBACK");
      throw e;
    }
  }

  function authenticateRequest(req) {
    const token = bearerTokenFrom(req);
    if (!token) return null;
    const payload = verifyEdDsaJwt(token, signingKey.publicKey, {
      expectedIssuer: issuer,
      expectedAudience: "9vibe-api",
      expectedType: "access",
      nowMs: now(),
    });
    if (!payload?.sub || !payload?.sid) return null;
    const session = raw.prepare(
      "SELECT id, user_id, revoked_at, rotated_at, expires_at FROM auth_sessions WHERE id = ? AND user_id = ?"
    ).get(payload.sid, payload.sub);
    if (!session || session.revoked_at != null || session.rotated_at != null || Number(session.expires_at) <= now()) {
      return null;
    }
    const user = raw.prepare("SELECT id, status, deleted_at FROM users WHERE id = ?").get(payload.sub);
    if (!user || user.deleted_at != null || user.status !== "active") return null;
    return { userId: payload.sub, sessionId: payload.sid, deviceId: payload.dev, platform: payload.plat };
  }

  function requireAuth(req) {
    const auth = authenticateRequest(req);
    if (!auth) throw Object.assign(new Error("Authentication required"), { status: 401 });
    return auth;
  }

  // ---- Route handlers ----

  async function handleProviders(req, res) {
    if (req.method !== "GET") return sendJson(res, 405, { error: "Method not allowed" });
    return sendJson(res, 200, {
      issuer,
      entitlementPublicKey: signingKey.publicKeyB64,
      cloudMintPublicKey: signingKey.publicKeyB64,
      requireAuth: false,
      requireSubscription: false,
      providers: {
        emailOtp: mailer.isConfigured,
        apple: providers.appleEnabled,
        google: providers.googleEnabled,
        github: providers.githubEnabled,
      },
    });
  }

  async function handleEmailStart(req, res, ip) {
    if (req.method !== "POST") return sendJson(res, 405, { error: "Method not allowed" });
    if (!otpIpLimiter.allow(ip)) return sendJson(res, 429, { error: "Too many verification code requests. Try again later." }, { "Retry-After": "60" });

    const body = await readJsonBody(req);
    const email = normalizeEmail(body.email);
    if (!email) return sendJson(res, 400, { error: "Invalid email address" });
    const purpose = body.purpose === "link" ? "link" : "login";
    let linkUserId = null;
    if (purpose === "link") {
      const auth = requireAuth(req);
      linkUserId = auth.userId;
      const sameProviderOther = raw.prepare(
        "SELECT id FROM user_identities WHERE user_id = ? AND provider = 'email_otp' AND provider_sub != ?"
      ).get(linkUserId, email);
      if (sameProviderOther) {
        return sendJson(res, 409, { error: "A different email is already linked. Unlink it first." });
      }
      const existing = raw.prepare("SELECT user_id FROM user_identities WHERE provider = 'email_otp' AND provider_sub = ?").get(email);
      if (existing && existing.user_id !== linkUserId) {
        const currentNow = now();
        const targetEnt = raw.prepare("SELECT * FROM entitlements WHERE user_id = ?").get(linkUserId);
        const otherEnt = raw.prepare("SELECT * FROM entitlements WHERE user_id = ?").get(existing.user_id);
        if (isLivePaidEntitlement(targetEnt, currentNow) && isLivePaidEntitlement(otherEnt, currentNow)) {
          return sendJson(res, 409, { error: "Both accounts have active subscriptions and cannot be merged automatically." });
        }
      }
    }

    if (!otpEmailLimiter.allow(email)) {
      return sendJson(res, 429, { error: "Too many codes sent to this email. Please wait a few minutes." }, { "Retry-After": "60" });
    }
    const currentNow = now();
    const recent = raw.prepare(
      "SELECT created_at FROM email_otp_codes WHERE email = ? ORDER BY created_at DESC LIMIT 1"
    ).get(email);
    if (recent && currentNow - Number(recent.created_at) < AUTH_OTP_RESEND_COOLDOWN_MS) {
      const waitSec = Math.ceil((AUTH_OTP_RESEND_COOLDOWN_MS - (currentNow - Number(recent.created_at))) / 1000);
      return sendJson(res, 429, { error: `Please wait ${waitSec}s before requesting another code`, retryAfterSeconds: waitSec }, { "Retry-After": String(waitSec) });
    }

    const maxCode = 10 ** AUTH_OTP_LENGTH;
    const code = String(crypto.randomInt(0, maxCode)).padStart(AUTH_OTP_LENGTH, "0");
    const codeHash = hashOtpCode(signingKey.otpSecret, email, code);
    const otpId = crypto.randomUUID();
    const expiresAt = currentNow + AUTH_OTP_TTL_MS;

    // Send first so a misconfigured or unreachable mail provider does not burn cooldown or store dead rows.
    const delivery = await mailer.sendOtp({ email, code, ttlMinutes: Math.round(AUTH_OTP_TTL_MS / 60000), purpose });
    raw.prepare("UPDATE email_otp_codes SET consumed_at = ? WHERE email = ? AND purpose = ? AND consumed_at IS NULL")
      .run(currentNow, email, purpose);
    raw.prepare(
      "INSERT INTO email_otp_codes (id, email, code_hash, purpose, user_id, attempts, max_attempts, created_at, expires_at, request_ip) VALUES (?, ?, ?, ?, ?, 0, ?, ?, ?, ?)"
    ).run(otpId, email, codeHash, purpose, linkUserId, AUTH_OTP_MAX_ATTEMPTS, currentNow, expiresAt, ip);

    return sendJson(res, 200, {
      ok: true,
      email,
      expiresInSeconds: Math.round(AUTH_OTP_TTL_MS / 1000),
      resendAfterSeconds: Math.round(AUTH_OTP_RESEND_COOLDOWN_MS / 1000),
      ...(delivery.devCode ? { devCode: delivery.devCode } : {}),
    });
  }

  async function handleEmailVerify(req, res, ip) {
    if (req.method !== "POST") return sendJson(res, 405, { error: "Method not allowed" });
    if (!ipLimiter.allow(ip)) return sendJson(res, 429, { error: "Too many attempts. Try again later." }, { "Retry-After": "60" });

    const body = await readJsonBody(req);
    const email = normalizeEmail(body.email);
    const code = typeof body.code === "string" ? body.code.replace(/\s+/g, "") : "";
    if (!email || !/^\d{6}$/.test(code)) return sendJson(res, 400, { error: "Invalid email or 6-digit code" });
    const purpose = body.purpose === "link" ? "link" : "login";
    let linkUserId = null;
    if (purpose === "link") {
      linkUserId = requireAuth(req).userId;
    }

    const currentNow = now();
    const row = raw.prepare(
      "SELECT * FROM email_otp_codes WHERE email = ? AND purpose = ? AND consumed_at IS NULL ORDER BY created_at DESC LIMIT 1"
    ).get(email, purpose);
    if (!row) return sendJson(res, 401, { error: "Verification code is invalid or already used" });
    if (Number(row.expires_at) <= currentNow) return sendJson(res, 401, { error: "Verification code expired" });
    if (Number(row.attempts) >= Number(row.max_attempts)) {
      return sendJson(res, 429, { error: "Too many wrong attempts. Please request a new code." });
    }
    if (purpose === "link" && row.user_id && row.user_id !== linkUserId) {
      return sendJson(res, 403, { error: "Verification code belongs to a different session" });
    }

    const candidateHash = hashOtpCode(signingKey.otpSecret, email, code);
    if (!timingSafeEqualHex(candidateHash, row.code_hash)) {
      raw.prepare("UPDATE email_otp_codes SET attempts = attempts + 1 WHERE id = ?").run(row.id);
      return sendJson(res, 401, { error: "Incorrect verification code" });
    }

    const updated = raw.prepare("UPDATE email_otp_codes SET consumed_at = ? WHERE id = ? AND consumed_at IS NULL").run(currentNow, row.id);
    if (Number(updated.changes) !== 1) return sendJson(res, 401, { error: "Verification code already used" });

    const userId = resolveOrLinkIdentity({
      provider: "email_otp",
      providerSub: email,
      email,
      emailVerified: true,
      displayName: null,
      avatarUrl: null,
      linkUserId,
      currentNow,
    });
    await ensureUserAvatarCached(userId, null, currentNow);

    const snapshot = loadAccountSnapshot(userId, currentNow);
    if (purpose === "link") {
      return sendJson(res, 200, { linked: true, provider: "email_otp", ...snapshot });
    }
    const meta = normalizeDeviceMeta(body);
    const session = createSessionForUser({ userId, ...meta, ip, currentNow });
    return sendJson(res, 200, { ...snapshot, session });
  }

  async function handleAppleAuth(req, res, ip) {
    if (req.method !== "POST") return sendJson(res, 405, { error: "Method not allowed" });
    if (!ipLimiter.allow(ip)) return sendJson(res, 429, { error: "Too many requests" }, { "Retry-After": "60" });

    const body = await readJsonBody(req);
    const mode = body.mode === "link" ? "link" : "login";
    let linkUserId = null;
    if (mode === "link") linkUserId = requireAuth(req).userId;

    const verified = await providers.verifyAppleIdentityToken({
      identityToken: body.identityToken,
      rawNonce: typeof body.nonce === "string" ? body.nonce : undefined,
    });
    const suppliedName = typeof body.displayName === "string" && body.displayName.trim()
      ? body.displayName.trim().slice(0, 80)
      : null;

    const currentNow = now();
    const userId = resolveOrLinkIdentity({
      ...verified,
      displayName: suppliedName || verified.displayName,
      linkUserId,
      currentNow,
    });
    await ensureUserAvatarCached(userId, null, currentNow);
    const snapshot = loadAccountSnapshot(userId, currentNow);
    if (mode === "link") {
      return sendJson(res, 200, { linked: true, provider: "apple", ...snapshot });
    }
    const meta = normalizeDeviceMeta(body);
    const session = createSessionForUser({ userId, ...meta, ip, currentNow });
    return sendJson(res, 200, { ...snapshot, session });
  }

  function createOAuthFlowState({ provider, clientChallenge, clientState, redirectUri, mode, linkUserId, deviceMeta, currentNow }) {
    if (!AUTH_OAUTH_PROVIDERS.has(provider)) throw Object.assign(new Error("Unsupported OAuth provider"), { status: 400 });
    if (!providers.isOAuthConfigured(provider)) throw Object.assign(new Error(`${provider} sign-in is not configured`), { status: 503 });
    if (!PKCE_CHALLENGE_PATTERN.test(String(clientChallenge || ""))) throw Object.assign(new Error("Invalid client PKCE challenge"), { status: 400 });
    if (typeof clientState !== "string" || clientState.length < 8 || clientState.length > 128) {
      throw Object.assign(new Error("Invalid client state"), { status: 400 });
    }
    if (!isAllowedClientRedirectUri(redirectUri)) throw Object.assign(new Error("Invalid redirect URI"), { status: 400 });

    const state = randomToken(32);
    const codeVerifier = randomToken(32);
    const providerChallenge = sha256Base64Url(codeVerifier);
    const callbackUrl = `${issuer}/api/auth/oauth/${provider}/callback`;

    raw.prepare(
      `INSERT INTO oauth_states
         (state, provider, code_verifier, client_challenge, client_state, redirect_uri, mode, link_user_id, device_id, platform, device_name, created_at, expires_at)
       VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`
    ).run(
      state, provider, codeVerifier, clientChallenge, clientState, redirectUri, mode, linkUserId || null,
      deviceMeta?.deviceId || null, deviceMeta?.platform || null, deviceMeta?.deviceName || null,
      currentNow, currentNow + AUTH_OAUTH_STATE_TTL_MS
    );

    const authorizeUrl = providers.buildOAuthAuthorizeUrl({ provider, callbackUrl, state, codeChallenge: providerChallenge });
    return { state, authorizeUrl };
  }

  async function handleOAuthStart(req, res, url, provider, ip) {
    if (req.method === "POST") {
      if (!ipLimiter.allow(ip)) return sendJson(res, 429, { error: "Too many sign-in attempts. Try again shortly." }, { "Retry-After": "60" });
      const body = await readJsonBody(req);
      const { authorizeUrl } = createOAuthFlowState({
        provider,
        clientChallenge: body.clientChallenge,
        clientState: body.clientState,
        redirectUri: body.redirectUri || "ninevibe://auth/callback",
        mode: "login",
        linkUserId: null,
        deviceMeta: normalizeDeviceMeta(body),
        currentNow: now(),
      });
      return sendJson(res, 200, { authorizeUrl });
    }
    if (req.method !== "GET") return sendJson(res, 405, { error: "Method not allowed" });
    if (!ipLimiter.allow(ip)) return sendOAuthErrorHtml(res, 429, "Too many sign-in attempts. Try again shortly.");
    const clientChallenge = url.searchParams.get("client_challenge") || "";
    const clientState = url.searchParams.get("client_state") || "";
    const redirectUri = url.searchParams.get("redirect_uri") || "ninevibe://auth/callback";
    const deviceMeta = normalizeDeviceMeta({
      deviceId: url.searchParams.get("device_id"),
      platform: url.searchParams.get("platform"),
      deviceName: url.searchParams.get("device_name"),
    });
    const { authorizeUrl } = createOAuthFlowState({
      provider, clientChallenge, clientState, redirectUri, mode: "login", linkUserId: null, deviceMeta, currentNow: now(),
    });
    return sendRedirect(res, authorizeUrl);
  }

  async function handleOAuthLinkStart(req, res, provider, ip) {
    if (req.method !== "POST") return sendJson(res, 405, { error: "Method not allowed" });
    if (!ipLimiter.allow(ip)) return sendJson(res, 429, { error: "Too many requests" }, { "Retry-After": "60" });
    const auth = requireAuth(req);
    const body = await readJsonBody(req);
    const { authorizeUrl } = createOAuthFlowState({
      provider,
      clientChallenge: body.clientChallenge,
      clientState: body.clientState,
      redirectUri: body.redirectUri || "ninevibe://auth/callback",
      mode: "link",
      linkUserId: auth.userId,
      deviceMeta: normalizeDeviceMeta(body),
      currentNow: now(),
    });
    return sendJson(res, 200, { authorizeUrl });
  }

  async function handleOAuthCallback(req, res, url, provider) {
    if (req.method !== "GET") return sendJson(res, 405, { error: "Method not allowed" });
    const stateParam = url.searchParams.get("state") || "";
    const providerError = url.searchParams.get("error");
    const code = url.searchParams.get("code") || "";
    if (!stateParam) return sendOAuthErrorHtml(res, 400, "Missing OAuth state.");

    const currentNow = now();
    const stateRow = raw.prepare("SELECT * FROM oauth_states WHERE state = ? AND provider = ? AND consumed_at IS NULL").get(stateParam, provider);
    if (!stateRow || Number(stateRow.expires_at) <= currentNow) {
      return sendOAuthErrorHtml(res, 400, "Sign-in session expired or already used. Please try again from TAO.");
    }
    const consumed = raw.prepare("UPDATE oauth_states SET consumed_at = ? WHERE state = ? AND consumed_at IS NULL").run(currentNow, stateParam);
    if (Number(consumed.changes) !== 1) return sendOAuthErrorHtml(res, 400, "Sign-in session already used.");

    const redirectBack = (params) => {
      const target = new URL(stateRow.redirect_uri);
      const appTarget = new URL("ninevibe://auth/callback");
      for (const [k, v] of Object.entries(params)) {
        target.searchParams.set(k, v);
        appTarget.searchParams.set(k, v);
      }
      target.searchParams.set("state", stateRow.client_state);
      target.searchParams.set("provider", provider);
      appTarget.searchParams.set("state", stateRow.client_state);
      appTarget.searchParams.set("provider", provider);

      if (target.protocol === "http:" && target.hostname === "127.0.0.1") {
        return sendDesktopBridgeHtml(res, {
          loopbackUrl: target.toString(),
          appSchemeUrl: appTarget.toString(),
          errorMessage: params.error ? (params.error_description || params.error) : null,
        });
      }
      return sendRedirect(res, target.toString());
    };

    const recordError = (errCode, errDesc) => {
      raw.prepare("UPDATE oauth_states SET result_error = ?, result_error_description = ? WHERE state = ?")
        .run(errCode, errDesc, stateParam);
      return redirectBack({ error: errCode, error_description: errDesc });
    };

    if (providerError) {
      return recordError(providerError, url.searchParams.get("error_description") || "Authorization cancelled");
    }
    if (!code) return recordError("missing_code", "Provider did not return an authorization code");

    try {
      const callbackUrl = `${issuer}/api/auth/oauth/${provider}/callback`;
      const identity = await providers.exchangeOAuthCode({
        provider,
        code,
        codeVerifier: stateRow.code_verifier,
        callbackUrl,
      });
      const userId = resolveOrLinkIdentity({
        ...identity,
        linkUserId: stateRow.mode === "link" ? stateRow.link_user_id : null,
        currentNow,
      });
      // Kick off avatar caching without delaying the OAuth redirect; handleOAuthExchange also awaits it.
      void ensureUserAvatarCached(userId, identity.avatarUrl || null, currentNow);
      const exchangeCode = randomToken(32, "9vc_");
      raw.prepare(
        `INSERT INTO oauth_exchange_codes
           (code, user_id, provider, mode, client_challenge, device_id, platform, device_name, created_at, expires_at)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`
      ).run(
        exchangeCode, userId, provider, stateRow.mode, stateRow.client_challenge,
        stateRow.device_id, stateRow.platform, stateRow.device_name,
        currentNow, currentNow + AUTH_OAUTH_CODE_TTL_MS
      );
      raw.prepare("UPDATE oauth_states SET result_code = ? WHERE state = ?").run(exchangeCode, stateParam);
      return redirectBack({ code: exchangeCode, mode: stateRow.mode });
    } catch (e) {
      return recordError("auth_failed", (e?.message || "Authentication failed").slice(0, 160));
    }
  }

  async function handleOAuthPoll(req, res, ip) {
    if (req.method !== "POST") return sendJson(res, 405, { error: "Method not allowed" });
    if (!pollIpLimiter.allow(ip)) return sendJson(res, 429, { error: "Too many poll requests" }, { "Retry-After": "10" });
    const body = await readJsonBody(req);
    const clientState = typeof body.clientState === "string" ? body.clientState.trim() : "";
    const codeVerifier = typeof body.codeVerifier === "string" ? body.codeVerifier.trim() : "";
    if (!clientState || !codeVerifier) return sendJson(res, 400, { error: "Missing clientState or codeVerifier" });

    const currentNow = now();
    const row = raw.prepare(
      "SELECT * FROM oauth_states WHERE client_state = ? ORDER BY created_at DESC LIMIT 1"
    ).get(clientState);
    if (!row || !verifyPkceS256(codeVerifier, row.client_challenge)) {
      return sendJson(res, 401, { error: "Invalid OAuth poll session" });
    }
    if (row.result_code) {
      const codeRow = raw.prepare("SELECT consumed_at, expires_at FROM oauth_exchange_codes WHERE code = ?").get(row.result_code);
      if (!codeRow || Number(codeRow.expires_at) <= currentNow) {
        return sendJson(res, 200, { status: "expired", provider: row.provider, mode: row.mode });
      }
      if (codeRow.consumed_at != null) {
        return sendJson(res, 200, { status: "consumed", provider: row.provider, mode: row.mode });
      }
      return sendJson(res, 200, {
        status: "ready",
        code: row.result_code,
        provider: row.provider,
        mode: row.mode,
      });
    }
    if (row.result_error) {
      return sendJson(res, 200, {
        status: "error",
        error: row.result_error,
        errorDescription: row.result_error_description || row.result_error,
        provider: row.provider,
        mode: row.mode,
      });
    }
    if (Number(row.expires_at) <= currentNow) {
      return sendJson(res, 200, { status: "expired", provider: row.provider, mode: row.mode });
    }
    return sendJson(res, 200, { status: "pending", provider: row.provider, mode: row.mode });
  }

  async function handleOAuthExchange(req, res, ip) {
    if (req.method !== "POST") return sendJson(res, 405, { error: "Method not allowed" });
    if (!ipLimiter.allow(ip)) return sendJson(res, 429, { error: "Too many requests" }, { "Retry-After": "60" });
    const body = await readJsonBody(req);
    const code = typeof body.code === "string" ? body.code.trim() : "";
    const codeVerifier = typeof body.codeVerifier === "string" ? body.codeVerifier.trim() : "";
    if (!code || !codeVerifier) return sendJson(res, 400, { error: "Missing code or codeVerifier" });

    const currentNow = now();
    const row = raw.prepare("SELECT * FROM oauth_exchange_codes WHERE code = ? AND consumed_at IS NULL").get(code);
    if (!row || Number(row.expires_at) <= currentNow) {
      return sendJson(res, 401, { error: "Exchange code is invalid or expired" });
    }
    if (!verifyPkceS256(codeVerifier, row.client_challenge)) {
      return sendJson(res, 401, { error: "PKCE verification failed" });
    }
    const consumed = raw.prepare("UPDATE oauth_exchange_codes SET consumed_at = ? WHERE code = ? AND consumed_at IS NULL").run(currentNow, code);
    if (Number(consumed.changes) !== 1) return sendJson(res, 401, { error: "Exchange code already used" });

    await ensureUserAvatarCached(row.user_id, null, currentNow);
    const snapshot = loadAccountSnapshot(row.user_id, currentNow);
    if (!snapshot) return sendJson(res, 403, { error: "Account is no longer active" });
    if (row.mode === "link") {
      return sendJson(res, 200, { linked: true, provider: row.provider, ...snapshot });
    }
    const meta = normalizeDeviceMeta({
      deviceId: body.deviceId || row.device_id,
      platform: body.platform || row.platform,
      deviceName: body.deviceName || row.device_name,
    });
    const session = createSessionForUser({ userId: row.user_id, ...meta, ip, currentNow });
    return sendJson(res, 200, { ...snapshot, session });
  }

  async function handleRefresh(req, res, ip) {
    if (req.method !== "POST") return sendJson(res, 405, { error: "Method not allowed" });
    const body = await readJsonBody(req);
    const refreshToken = typeof body.refreshToken === "string" ? body.refreshToken.trim() : "";
    if (!refreshToken || refreshToken.length > 256) return sendJson(res, 400, { error: "Missing refreshToken" });

    const currentNow = now();
    const hash = sha256Hex(refreshToken);
    raw.exec("BEGIN IMMEDIATE");
    try {
      const row = raw.prepare("SELECT * FROM auth_sessions WHERE refresh_token_hash = ?").get(hash);
      if (!row) {
        raw.exec("COMMIT");
        return sendJson(res, 401, { error: "Invalid refresh token" });
      }
      // Refresh token reuse detection: if already rotated or revoked, revoke the whole family immediately.
      if (row.revoked_at != null || row.rotated_at != null) {
        raw.prepare("UPDATE auth_sessions SET revoked_at = COALESCE(revoked_at, ?) WHERE token_family_id = ?")
          .run(currentNow, row.token_family_id);
        raw.exec("COMMIT");
        return sendJson(res, 401, { error: "Refresh token has been revoked" });
      }
      if (Number(row.expires_at) <= currentNow) {
        raw.prepare("UPDATE auth_sessions SET revoked_at = ? WHERE id = ?").run(currentNow, row.id);
        raw.exec("COMMIT");
        return sendJson(res, 401, { error: "Session expired" });
      }
      const user = raw.prepare("SELECT id, status, deleted_at FROM users WHERE id = ?").get(row.user_id);
      if (!user || user.deleted_at != null || user.status !== "active") {
        raw.prepare("UPDATE auth_sessions SET revoked_at = ? WHERE token_family_id = ?").run(currentNow, row.token_family_id);
        raw.exec("COMMIT");
        return sendJson(res, 401, { error: "Account is no longer active" });
      }

      raw.prepare("UPDATE auth_sessions SET rotated_at = ?, last_used_at = ? WHERE id = ?").run(currentNow, currentNow, row.id);
      const nextSession = createSessionForUser({
        userId: row.user_id,
        deviceId: row.device_id,
        platform: row.platform,
        deviceName: typeof body.deviceName === "string" && body.deviceName.trim() ? body.deviceName.trim().slice(0, 80) : row.device_name,
        ip,
        familyId: row.token_family_id,
        currentNow,
      });
      raw.exec("COMMIT");

      const snapshot = loadAccountSnapshot(row.user_id, currentNow);
      return sendJson(res, 200, { ...snapshot, session: nextSession });
    } catch (e) {
      if (raw.isTransaction) raw.exec("ROLLBACK");
      throw e;
    }
  }

  async function handleLogout(req, res) {
    if (req.method !== "POST") return sendJson(res, 405, { error: "Method not allowed" });
    const currentNow = now();
    const auth = authenticateRequest(req);
    const body = await readJsonBody(req);
    let revoked = 0;
    if (auth) {
      revoked += Number(raw.prepare("UPDATE auth_sessions SET revoked_at = COALESCE(revoked_at, ?) WHERE id = ? AND user_id = ?")
        .run(currentNow, auth.sessionId, auth.userId).changes);
    }
    if (typeof body.refreshToken === "string" && body.refreshToken.trim()) {
      const hash = sha256Hex(body.refreshToken.trim());
      revoked += Number(raw.prepare("UPDATE auth_sessions SET revoked_at = COALESCE(revoked_at, ?) WHERE refresh_token_hash = ?")
        .run(currentNow, hash).changes);
    }
    return sendJson(res, 200, { ok: true, revoked: revoked > 0 });
  }

  async function handleLogoutAll(req, res) {
    if (req.method !== "POST") return sendJson(res, 405, { error: "Method not allowed" });
    const auth = requireAuth(req);
    const body = await readJsonBody(req);
    const keepCurrent = body.keepCurrent === true;
    const currentNow = now();
    const info = keepCurrent
      ? raw.prepare("UPDATE auth_sessions SET revoked_at = COALESCE(revoked_at, ?) WHERE user_id = ? AND id != ? AND revoked_at IS NULL")
          .run(currentNow, auth.userId, auth.sessionId)
      : raw.prepare("UPDATE auth_sessions SET revoked_at = COALESCE(revoked_at, ?) WHERE user_id = ? AND revoked_at IS NULL")
          .run(currentNow, auth.userId);
    return sendJson(res, 200, { ok: true, revokedCount: Number(info.changes) });
  }

  async function handleSessions(req, res, sessionIdParam) {
    const auth = requireAuth(req);
    const currentNow = now();
    if (!sessionIdParam && req.method === "GET") {
      const rows = raw.prepare(
        `SELECT id, device_id, platform, device_name, created_at, last_used_at, expires_at, ip_address
         FROM auth_sessions
         WHERE user_id = ? AND revoked_at IS NULL AND rotated_at IS NULL AND expires_at > ?
         ORDER BY last_used_at DESC`
      ).all(auth.userId, currentNow);
      return sendJson(res, 200, {
        sessions: rows.map((r) => ({
          id: r.id,
          deviceId: r.device_id,
          platform: r.platform,
          deviceName: r.device_name || null,
          ipAddress: r.ip_address || null,
          createdAt: Number(r.created_at),
          lastUsedAt: Number(r.last_used_at),
          expiresAt: Number(r.expires_at),
          current: r.id === auth.sessionId,
        })),
      });
    }
    if (sessionIdParam && req.method === "DELETE") {
      const info = raw.prepare(
        "UPDATE auth_sessions SET revoked_at = COALESCE(revoked_at, ?) WHERE id = ? AND user_id = ? AND revoked_at IS NULL"
      ).run(currentNow, sessionIdParam, auth.userId);
      return sendJson(res, 200, { ok: true, revoked: Number(info.changes) > 0 });
    }
    return sendJson(res, 405, { error: "Method not allowed" });
  }

  async function handleUnlinkIdentity(req, res, provider) {
    if (req.method !== "DELETE") return sendJson(res, 405, { error: "Method not allowed" });
    const auth = requireAuth(req);
    if (!AUTH_VALID_PROVIDERS.has(provider)) return sendJson(res, 400, { error: "Invalid provider" });
    raw.exec("BEGIN IMMEDIATE");
    try {
      const all = raw.prepare("SELECT id, provider FROM user_identities WHERE user_id = ?").all(auth.userId);
      const target = all.find((r) => r.provider === provider);
      if (!target) {
        raw.exec("COMMIT");
        return sendJson(res, 404, { error: "Sign-in method is not linked" });
      }
      if (all.length <= 1) {
        raw.exec("COMMIT");
        return sendJson(res, 400, { error: "Cannot unlink your only sign-in method" });
      }
      raw.prepare("DELETE FROM user_identities WHERE id = ?").run(target.id);
      raw.exec("COMMIT");
    } catch (e) {
      if (raw.isTransaction) raw.exec("ROLLBACK");
      throw e;
    }
    return sendJson(res, 200, { ok: true, ...loadAccountSnapshot(auth.userId) });
  }

  async function handleAvatar(req, res, userId) {
    if (req.method !== "GET" && req.method !== "HEAD") return sendJson(res, 405, { error: "Method not allowed" });
    if (!userId || userId.length > 128) return sendJson(res, 404, { error: "Avatar not found" });
    const row = raw.prepare(
      "SELECT avatar_blob, avatar_mime, avatar_updated_at FROM users WHERE id = ? AND deleted_at IS NULL AND status = 'active'"
    ).get(userId);
    if (!row || !row.avatar_blob) {
      res.writeHead(404, { "Content-Type": "application/json", "Cache-Control": "no-store" });
      return res.end(JSON.stringify({ error: "Avatar not found" }));
    }
    const etag = `"av-${Number(row.avatar_updated_at || 0)}"`;
    const headers = {
      "Content-Type": row.avatar_mime || "image/png",
      "Cache-Control": "public, max-age=86400",
      ETag: etag,
      "X-Content-Type-Options": "nosniff",
    };
    if (req.headers["if-none-match"] === etag) {
      res.writeHead(304, headers);
      return res.end();
    }
    const buf = Buffer.from(row.avatar_blob);
    headers["Content-Length"] = String(buf.length);
    res.writeHead(200, headers);
    return res.end(req.method === "HEAD" ? undefined : buf);
  }

  async function handleMe(req, res) {
    const auth = requireAuth(req);
    const currentNow = now();
    if (req.method === "GET") {
      await ensureUserAvatarCached(auth.userId, null, currentNow);
      const snapshot = loadAccountSnapshot(auth.userId, currentNow);
      if (!snapshot) return sendJson(res, 404, { error: "Account not found" });
      return sendJson(res, 200, snapshot);
    }
    if (req.method === "PATCH") {
      const body = await readJsonBody(req);
      if (typeof body.displayName !== "string") return sendJson(res, 400, { error: "Missing displayName" });
      const trimmed = body.displayName.trim();
      if (trimmed.length === 0 || trimmed.length > 80) return sendJson(res, 400, { error: "Display name must be 1 to 80 characters" });
      raw.prepare("UPDATE users SET display_name = ?, updated_at = ? WHERE id = ? AND deleted_at IS NULL")
        .run(trimmed, currentNow, auth.userId);
      return sendJson(res, 200, loadAccountSnapshot(auth.userId, currentNow));
    }
    return sendJson(res, 405, { error: "Method not allowed" });
  }

  async function requestHostCloudMint({ apiKeyHead, session, proofJwt }) {
    if (hub?.presence?.(apiKeyHead)) {
      try {
        const result = await hub.requestCloudMint(apiKeyHead, proofJwt, CLOUD_MINT_TIMEOUT_MS);
        return { ok: true, status: result.status, body: result.body, error: result.error, via: "relay" };
      } catch (e) {
        const code = e?.code || "host_unreachable";
        return { ok: false, status: code === "host_timeout" ? 504 : 503, code, error: e?.message || "Computer is currently offline" };
      }
    }

    const isCustomFetch = fetchImpl !== globalThis.fetch;
    if (session?.tunnelUrl && isSafeExternalTunnelUrl(session.tunnelUrl, issuerOrigin, isCustomFetch)) {
      const targetUrl = `${session.tunnelUrl.replace(/\/+$/, "")}/api/cloud/mint`;
      const controller = new AbortController();
      const timer = setTimeout(() => controller.abort(), CLOUD_MINT_TIMEOUT_MS);
      try {
        const resp = await fetchImpl(targetUrl, {
          method: "POST",
          headers: { "Content-Type": "application/json", Accept: "application/json" },
          body: JSON.stringify({ proof: proofJwt }),
          redirect: "manual",
          signal: controller.signal,
        });
        if (resp.status >= 300 && resp.status < 400) {
          return { ok: false, status: 502, code: "host_redirect_rejected", error: "Host returned an unexpected redirect" };
        }
        let body = null;
        try { body = await resp.json(); } catch {}
        return { ok: true, status: resp.status, body, error: body?.error || null, via: "tunnel" };
      } catch (e) {
        const isTimeout = e?.name === "AbortError";
        return {
          ok: false,
          status: isTimeout ? 504 : 503,
          code: isTimeout ? "host_timeout" : "host_offline",
          error: isTimeout ? "Computer timed out responding to Cloud Connect" : "Computer is currently offline",
        };
      } finally {
        clearTimeout(timer);
      }
    }

    return { ok: false, status: 503, code: "host_offline", error: "Computer is currently offline" };
  }

  async function handleMeHosts(req, res, headParam, actionParam, ip) {
    const auth = requireAuth(req);
    const currentNow = now();

    if (!headParam && !actionParam && req.method === "GET") {
      const firstMobilePairedAt = getUserFirstMobilePairedAt(auth.userId);
      return sendJson(res, 200, {
        ok: true,
        firstMobilePairedAt,
        hosts: listUserHosts(auth.userId, currentNow, firstMobilePairedAt),
      });
    }

    if (!headParam && !actionParam && req.method === "POST") {
      const body = await readJsonBody(req);
      const head = typeof body.apiKeyHead === "string" ? body.apiKeyHead.trim() : "";
      if (!RELAY_HEAD_PATTERN.test(head)) return sendJson(res, 400, { error: "Invalid apiKeyHead" });
      const label = typeof body.label === "string" && body.label.trim() ? body.label.trim().slice(0, 80) : null;
      const hasPairedPhone = body.hasPairedPhone === true;

      let verifiedPairedProof = false;
      if (hasPairedPhone && body.hostProof) {
        const session = raw.prepare("SELECT hostPublicKey FROM sessions WHERE apiKey = ?").get(head);
        if (session?.hostPublicKey) {
          verifiedPairedProof = verifyHostLinkOwnershipProof({
            hostPublicKeyB64: session.hostPublicKey,
            userId: auth.userId,
            apiKeyHead: head,
            hasPairedPhone: true,
            proof: body.hostProof,
            nowMs: currentNow,
          });
        }
      }

      raw.exec("BEGIN IMMEDIATE");
      try {
        raw.prepare(
          `INSERT INTO user_hosts (user_id, api_key_head, label, linked_at, last_seen_at, first_qr_paired_at)
           VALUES (?, ?, ?, ?, ?, ?)
           ON CONFLICT(user_id, api_key_head) DO UPDATE SET
             label = COALESCE(excluded.label, user_hosts.label),
             last_seen_at = excluded.last_seen_at,
             first_qr_paired_at = COALESCE(user_hosts.first_qr_paired_at, excluded.first_qr_paired_at)`
        ).run(auth.userId, head, label, currentNow, currentNow, verifiedPairedProof ? currentNow : null);
        if (verifiedPairedProof) {
          raw.prepare(
            "UPDATE users SET first_mobile_paired_at = COALESCE(first_mobile_paired_at, ?), updated_at = ? WHERE id = ? AND deleted_at IS NULL"
          ).run(currentNow, currentNow, auth.userId);
        }
        raw.exec("COMMIT");
      } catch (e) {
        if (raw.isTransaction) raw.exec("ROLLBACK");
        throw e;
      }

      const firstMobilePairedAt = getUserFirstMobilePairedAt(auth.userId);
      return sendJson(res, 200, {
        ok: true,
        firstMobilePairedAt,
        hosts: listUserHosts(auth.userId, currentNow, firstMobilePairedAt),
      });
    }

    if (headParam && actionParam === "confirm-qr-pair" && req.method === "POST") {
      if (!RELAY_HEAD_PATTERN.test(headParam)) return sendJson(res, 400, { error: "Invalid apiKeyHead" });
      const body = await readJsonBody(req);
      const label = typeof body.label === "string" && body.label.trim() ? body.label.trim().slice(0, 80) : null;

      raw.exec("BEGIN IMMEDIATE");
      try {
        raw.prepare(
          `INSERT INTO user_hosts (user_id, api_key_head, label, linked_at, last_seen_at, first_qr_paired_at)
           VALUES (?, ?, ?, ?, ?, ?)
           ON CONFLICT(user_id, api_key_head) DO UPDATE SET
             label = COALESCE(excluded.label, user_hosts.label),
             last_seen_at = excluded.last_seen_at,
             first_qr_paired_at = COALESCE(user_hosts.first_qr_paired_at, excluded.first_qr_paired_at)`
        ).run(auth.userId, headParam, label, currentNow, currentNow, currentNow);
        raw.prepare(
          "UPDATE users SET first_mobile_paired_at = COALESCE(first_mobile_paired_at, ?), updated_at = ? WHERE id = ? AND deleted_at IS NULL"
        ).run(currentNow, currentNow, auth.userId);
        raw.exec("COMMIT");
      } catch (e) {
        if (raw.isTransaction) raw.exec("ROLLBACK");
        throw e;
      }

      const firstMobilePairedAt = getUserFirstMobilePairedAt(auth.userId);
      return sendJson(res, 200, {
        ok: true,
        firstMobilePairedAt,
        hosts: listUserHosts(auth.userId, currentNow, firstMobilePairedAt),
      });
    }

    if (headParam && actionParam === "connect" && req.method === "POST") {
      if (!cloudConnectIpLimiter.allow(ip)) {
        return sendJson(res, 429, { error: "Too many connection attempts. Try again shortly.", code: "rate_limited" }, { "Retry-After": "60" });
      }
      if (!RELAY_HEAD_PATTERN.test(headParam)) return sendJson(res, 400, { error: "Invalid apiKeyHead", code: "invalid_head" });
      const body = await readJsonBody(req);
      const deviceId = typeof body.deviceId === "string" ? body.deviceId.trim() : "";
      if (!deviceId || deviceId.length > 128) {
        return sendJson(res, 400, { error: "Invalid deviceId", code: "invalid_device_id" });
      }
      const deviceName = typeof body.deviceName === "string" && body.deviceName.trim()
        ? body.deviceName.trim().slice(0, 80)
        : null;
      const clientKey = computeEd25519Thumbprint(body.clientPublicKey);
      if (!clientKey) {
        return sendJson(res, 400, { error: "Invalid clientPublicKey", code: "invalid_client_key" });
      }

      const hostLink = raw.prepare(
        "SELECT api_key_head, label, first_qr_paired_at FROM user_hosts WHERE user_id = ? AND api_key_head = ?"
      ).get(auth.userId, headParam);
      if (!hostLink) {
        return sendJson(res, 403, { error: "Computer is not linked to your account", code: "host_not_linked" });
      }
      const userPairedAt = getUserFirstMobilePairedAt(auth.userId);
      if (hostLink.first_qr_paired_at == null && userPairedAt == null) {
        return sendJson(res, 403, {
          error: "Scan the QR code on your computer to pair your first phone before auto-connecting new devices.",
          code: "first_qr_pairing_required",
        });
      }

      const session = raw.prepare(
        "SELECT tunnelUrl, hostPublicKey, hostX25519Key FROM sessions WHERE apiKey = ?"
      ).get(headParam);
      if (!session?.hostPublicKey || !session?.hostX25519Key) {
        return sendJson(res, 503, { error: "Computer encryption keys are not registered yet", code: "host_keys_missing" });
      }

      const reqProof = signCloudMintRequestJwt({
        userId: auth.userId,
        apiKeyHead: headParam,
        thumbprint: clientKey.thumbprint,
        clientPublicKey: clientKey.normalizedB64,
        deviceId,
        deviceName,
        qrPaired: true,
        issuer,
        signingKey,
        nowMs: currentNow,
      });

      const rpc = await requestHostCloudMint({ apiKeyHead: headParam, session, proofJwt: reqProof.jwt });
      if (!rpc.ok) {
        return sendJson(res, rpc.status, { error: rpc.error, code: rpc.code });
      }
      if (rpc.status < 200 || rpc.status >= 300) {
        const errCode = typeof rpc.body?.code === "string" ? rpc.body.code : "host_mint_rejected";
        const errMsg = typeof rpc.body?.error === "string" ? rpc.body.error : (rpc.error || "Computer declined Cloud Connect");
        const statusOut = [400, 401, 403, 404, 409, 429, 503].includes(rpc.status) ? rpc.status : 502;
        return sendJson(res, statusOut, { error: errMsg, code: errCode });
      }

      const verified = verifyCloudMintResponseJwt(rpc.body?.responseJwt, session.hostPublicKey, {
        expectedHead: headParam,
        expectedIssuer: issuer,
        expectedUserId: auth.userId,
        expectedNonce: reqProof.nonce,
        expectedThumbprint: clientKey.thumbprint,
        expectedDeviceId: deviceId,
        nowMs: now(),
      });
      if (!verified) {
        return sendJson(res, 502, { error: "Computer returned an invalid Cloud Connect proof", code: "invalid_host_proof" });
      }

      const resolvedTunnelUrl = session.tunnelUrl || (rpc.via === "relay" ? issuer : null);
      if (!resolvedTunnelUrl) {
        return sendJson(res, 503, { error: "Computer tunnel address is unavailable", code: "host_tunnel_missing" });
      }

      raw.prepare("UPDATE user_hosts SET last_seen_at = ? WHERE user_id = ? AND api_key_head = ?")
        .run(now(), auth.userId, headParam);

      return sendJson(res, 200, {
        ok: true,
        apiKeyHead: headParam,
        label: hostLink.label || null,
        tunnelUrl: resolvedTunnelUrl,
        hostKeys: { ed: session.hostPublicKey, x: session.hostX25519Key },
        bootstrapToken: verified.bootstrapToken,
        expiresAt: verified.expiresAt,
        requiresApproval: verified.requiresApproval,
      });
    }

    if (headParam && !actionParam && req.method === "DELETE") {
      const info = raw.prepare("DELETE FROM user_hosts WHERE user_id = ? AND api_key_head = ?").run(auth.userId, headParam);
      const firstMobilePairedAt = getUserFirstMobilePairedAt(auth.userId);
      return sendJson(res, 200, {
        ok: true,
        removed: Number(info.changes) > 0,
        firstMobilePairedAt,
        hosts: listUserHosts(auth.userId, currentNow, firstMobilePairedAt),
      });
    }
    return sendJson(res, 405, { error: "Method not allowed" });
  }

  async function handleDeleteAccount(req, res) {
    if (req.method !== "DELETE") return sendJson(res, 405, { error: "Method not allowed" });
    const auth = requireAuth(req);
    const body = await readJsonBody(req);
    if (body.confirm !== "DELETE") {
      return sendJson(res, 400, { error: "Account deletion requires confirm: 'DELETE'" });
    }
    const currentNow = now();
    raw.exec("BEGIN IMMEDIATE");
    try {
      raw.prepare("DELETE FROM user_identities WHERE user_id = ?").run(auth.userId);
      raw.prepare("DELETE FROM auth_sessions WHERE user_id = ?").run(auth.userId);
      raw.prepare("DELETE FROM user_hosts WHERE user_id = ?").run(auth.userId);
      raw.prepare("DELETE FROM oauth_exchange_codes WHERE user_id = ?").run(auth.userId);
      raw.prepare("DELETE FROM oauth_states WHERE link_user_id = ?").run(auth.userId);
      raw.prepare("DELETE FROM email_otp_codes WHERE user_id = ?").run(auth.userId);
      raw.prepare("DELETE FROM entitlements WHERE user_id = ?").run(auth.userId);
      raw.prepare("DELETE FROM billing_customers WHERE user_id = ?").run(auth.userId);
      raw.prepare(
        "UPDATE users SET email = NULL, email_verified_at = NULL, display_name = NULL, avatar_url = NULL, avatar_blob = NULL, avatar_mime = NULL, avatar_updated_at = NULL, status = 'deleted', deleted_at = ?, updated_at = ? WHERE id = ?"
      ).run(currentNow, currentNow, auth.userId);
      raw.exec("COMMIT");
    } catch (e) {
      if (raw.isTransaction) raw.exec("ROLLBACK");
      throw e;
    }
    return sendJson(res, 200, { ok: true, deleted: true });
  }

  async function handle(req, res, { ip, url }) {
    const pathname = url.pathname;
    if (pathname === "/api/auth/providers") return await handleProviders(req, res);
    if (pathname === "/api/auth/email/start") return await handleEmailStart(req, res, ip);
    if (pathname === "/api/auth/email/verify") return await handleEmailVerify(req, res, ip);
    if (pathname === "/api/auth/apple") return await handleAppleAuth(req, res, ip);
    if (pathname === "/api/auth/oauth/exchange") return await handleOAuthExchange(req, res, ip);
    if (pathname === "/api/auth/oauth/poll") return await handleOAuthPoll(req, res, ip);
    if (pathname === "/api/auth/refresh") return await handleRefresh(req, res, ip);
    if (pathname === "/api/auth/logout") return await handleLogout(req, res);
    if (pathname === "/api/auth/logout-all") return await handleLogoutAll(req, res);
    if (pathname === "/api/auth/account") return await handleDeleteAccount(req, res);
    if (pathname === "/api/auth/sessions") return await handleSessions(req, res, null);
    if (pathname.startsWith("/api/auth/avatar/")) {
      const uid = decodeURIComponent(pathname.slice("/api/auth/avatar/".length));
      return await handleAvatar(req, res, uid);
    }
    if (pathname.startsWith("/api/auth/sessions/")) {
      const sid = decodeURIComponent(pathname.slice("/api/auth/sessions/".length));
      return await handleSessions(req, res, sid);
    }
    if (pathname.startsWith("/api/auth/identities/")) {
      const provider = decodeURIComponent(pathname.slice("/api/auth/identities/".length));
      return await handleUnlinkIdentity(req, res, provider);
    }

    const oauthMatch = /^\/api\/auth\/oauth\/(google|github)\/(start|link-start|callback)$/.exec(pathname);
    if (oauthMatch) {
      const [, provider, action] = oauthMatch;
      if (action === "start") return await handleOAuthStart(req, res, url, provider, ip);
      if (action === "link-start") return await handleOAuthLinkStart(req, res, provider, ip);
      if (action === "callback") return await handleOAuthCallback(req, res, url, provider);
    }

    if (pathname === "/api/me") return await handleMe(req, res);
    if (pathname === "/api/me/hosts") return await handleMeHosts(req, res, null, null, ip);
    if (pathname.startsWith("/api/me/hosts/")) {
      const rest = pathname.slice("/api/me/hosts/".length);
      const parts = rest.split("/").filter((s) => s.length > 0);
      if (parts.length === 1) {
        return await handleMeHosts(req, res, decodeURIComponent(parts[0]), null, ip);
      }
      if (parts.length === 2 && (parts[1] === "connect" || parts[1] === "confirm-qr-pair")) {
        return await handleMeHosts(req, res, decodeURIComponent(parts[0]), parts[1], ip);
      }
      return sendJson(res, 404, { error: "Not found" });
    }

    return sendJson(res, 404, { error: "Not found" });
  }

  return {
    handle,
    authenticateRequest,
    publicKeyB64: signingKey.publicKeyB64,
    issuer,
  };
}
