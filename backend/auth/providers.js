// Identity provider verification and OAuth 2.0 + PKCE exchanges for Apple, Google, and GitHub.
import crypto from "node:crypto";
import { AUTH_DEFAULT_APPLE_CLIENT_IDS } from "../constants.js";
import { b64urlDecodeToBuffer, sha256Hex } from "./tokens.js";

const APPLE_ISSUER = "https://appleid.apple.com";
const APPLE_JWKS_URL = "https://appleid.apple.com/auth/keys";
const GOOGLE_AUTH_URL = "https://accounts.google.com/o/oauth2/v2/auth";
const GOOGLE_TOKEN_URL = "https://oauth2.googleapis.com/token";
const GOOGLE_USERINFO_URL = "https://openidconnect.googleapis.com/v1/userinfo";
const GITHUB_AUTH_URL = "https://github.com/login/oauth/authorize";
const GITHUB_TOKEN_URL = "https://github.com/login/oauth/access_token";
const GITHUB_USER_URL = "https://api.github.com/user";
const GITHUB_EMAILS_URL = "https://api.github.com/user/emails";
const JWKS_CACHE_TTL_MS = 24 * 60 * 60 * 1000;

export function createIdentityProviders({ env = {}, fetchImpl = globalThis.fetch, now = Date.now, appleJwksOverride = null } = {}) {
  const appleClientIds = (env.APPLE_AUTH_CLIENT_IDS || "")
    .split(",")
    .map((s) => s.trim())
    .filter(Boolean);
  const allowedAppleAudiences = new Set(appleClientIds.length > 0 ? appleClientIds : AUTH_DEFAULT_APPLE_CLIENT_IDS);

  const googleClientId = env.GOOGLE_CLIENT_ID?.trim() || "";
  const googleClientSecret = env.GOOGLE_CLIENT_SECRET?.trim() || "";
  const githubClientId = env.GITHUB_CLIENT_ID?.trim() || "";
  const githubClientSecret = env.GITHUB_CLIENT_SECRET?.trim() || "";

  let cachedAppleKeys = null;
  let cachedAppleKeysAt = 0;

  async function fetchAppleKeys(forceRefresh = false) {
    if (appleJwksOverride) {
      return typeof appleJwksOverride === "function" ? await appleJwksOverride() : appleJwksOverride;
    }
    const currentNow = now();
    if (!forceRefresh && cachedAppleKeys && currentNow - cachedAppleKeysAt < JWKS_CACHE_TTL_MS) {
      return cachedAppleKeys;
    }
    const res = await fetchImpl(APPLE_JWKS_URL, { headers: { Accept: "application/json" } });
    if (!res.ok) throw Object.assign(new Error(`Apple JWKS fetch failed (HTTP ${res.status})`), { status: 502 });
    const data = await res.json();
    if (!Array.isArray(data?.keys)) throw Object.assign(new Error("Invalid Apple JWKS response"), { status: 502 });
    cachedAppleKeys = data.keys;
    cachedAppleKeysAt = currentNow;
    return cachedAppleKeys;
  }

  async function verifyAppleIdentityToken({ identityToken, rawNonce }) {
    if (typeof identityToken !== "string" || identityToken.length > 8192) {
      throw Object.assign(new Error("Invalid Apple identity token"), { status: 400 });
    }
    const parts = identityToken.split(".");
    if (parts.length !== 3) throw Object.assign(new Error("Malformed Apple identity token"), { status: 400 });
    const [hStr, pStr, sStr] = parts;
    const hBuf = b64urlDecodeToBuffer(hStr);
    const pBuf = b64urlDecodeToBuffer(pStr);
    const sBuf = b64urlDecodeToBuffer(sStr);
    if (!hBuf || !pBuf || !sBuf) throw Object.assign(new Error("Malformed Apple identity token encoding"), { status: 400 });

    let header;
    let payload;
    try {
      header = JSON.parse(hBuf.toString("utf8"));
      payload = JSON.parse(pBuf.toString("utf8"));
    } catch {
      throw Object.assign(new Error("Unparseable Apple identity token"), { status: 400 });
    }
    if (header?.alg !== "RS256" || typeof header?.kid !== "string" || !header.kid) {
      throw Object.assign(new Error("Unsupported Apple token header"), { status: 401 });
    }

    let keys = await fetchAppleKeys(false);
    let jwk = keys.find((k) => k.kid === header.kid);
    if (!jwk) {
      keys = await fetchAppleKeys(true);
      jwk = keys.find((k) => k.kid === header.kid);
    }
    if (!jwk) throw Object.assign(new Error("Unknown Apple signing key"), { status: 401 });

    const pubKey = crypto.createPublicKey({ key: jwk, format: "jwk" });
    const verified = crypto.verify("RSA-SHA256", Buffer.from(`${hStr}.${pStr}`, "utf8"), pubKey, sBuf);
    if (!verified) throw Object.assign(new Error("Apple token signature verification failed"), { status: 401 });

    const nowSec = Math.floor(now() / 1000);
    if (payload?.iss !== APPLE_ISSUER) throw Object.assign(new Error("Invalid Apple token issuer"), { status: 401 });
    const audList = Array.isArray(payload?.aud) ? payload.aud : [payload?.aud];
    if (!audList.some((a) => typeof a === "string" && allowedAppleAudiences.has(a))) {
      throw Object.assign(new Error("Apple token audience not allowed"), { status: 401 });
    }
    if (typeof payload?.exp !== "number" || payload.exp <= nowSec) {
      throw Object.assign(new Error("Apple token expired"), { status: 401 });
    }
    if (typeof payload?.iat === "number" && payload.iat > nowSec + 300) {
      throw Object.assign(new Error("Apple token issued in the future"), { status: 401 });
    }
    if (typeof payload?.sub !== "string" || !payload.sub) {
      throw Object.assign(new Error("Apple token missing subject"), { status: 401 });
    }
    if (payload.nonce !== undefined || rawNonce) {
      if (typeof rawNonce !== "string" || !rawNonce) {
        throw Object.assign(new Error("Missing Apple nonce"), { status: 401 });
      }
      const expectedHex = sha256Hex(rawNonce);
      if (payload.nonce !== expectedHex && payload.nonce !== rawNonce) {
        throw Object.assign(new Error("Apple nonce mismatch"), { status: 401 });
      }
    }

    const email = typeof payload.email === "string" && payload.email.includes("@")
      ? payload.email.trim().toLowerCase()
      : null;
    const emailVerified = payload.email_verified === true || payload.email_verified === "true";

    return {
      provider: "apple",
      providerSub: payload.sub,
      email,
      emailVerified: Boolean(email && emailVerified),
      displayName: null,
      avatarUrl: null,
    };
  }

  function isOAuthConfigured(provider) {
    if (provider === "google") return Boolean(googleClientId && googleClientSecret);
    if (provider === "github") return Boolean(githubClientId && githubClientSecret);
    return false;
  }

  function buildOAuthAuthorizeUrl({ provider, callbackUrl, state, codeChallenge }) {
    if (provider === "google") {
      if (!isOAuthConfigured("google")) throw Object.assign(new Error("Google sign-in is not configured"), { status: 503 });
      const u = new URL(GOOGLE_AUTH_URL);
      u.searchParams.set("client_id", googleClientId);
      u.searchParams.set("redirect_uri", callbackUrl);
      u.searchParams.set("response_type", "code");
      u.searchParams.set("scope", "openid email profile");
      u.searchParams.set("state", state);
      u.searchParams.set("code_challenge", codeChallenge);
      u.searchParams.set("code_challenge_method", "S256");
      u.searchParams.set("prompt", "select_account");
      return u.toString();
    }
    if (provider === "github") {
      if (!isOAuthConfigured("github")) throw Object.assign(new Error("GitHub sign-in is not configured"), { status: 503 });
      const u = new URL(GITHUB_AUTH_URL);
      u.searchParams.set("client_id", githubClientId);
      u.searchParams.set("redirect_uri", callbackUrl);
      u.searchParams.set("scope", "read:user user:email");
      u.searchParams.set("state", state);
      u.searchParams.set("code_challenge", codeChallenge);
      u.searchParams.set("code_challenge_method", "S256");
      return u.toString();
    }
    throw Object.assign(new Error("Unsupported OAuth provider"), { status: 400 });
  }

  async function exchangeOAuthCode({ provider, code, codeVerifier, callbackUrl }) {
    if (provider === "google") return exchangeGoogle({ code, codeVerifier, callbackUrl });
    if (provider === "github") return exchangeGitHub({ code, codeVerifier, callbackUrl });
    throw Object.assign(new Error("Unsupported OAuth provider"), { status: 400 });
  }

  async function exchangeGoogle({ code, codeVerifier, callbackUrl }) {
    const form = new URLSearchParams({
      code,
      client_id: googleClientId,
      client_secret: googleClientSecret,
      redirect_uri: callbackUrl,
      grant_type: "authorization_code",
      code_verifier: codeVerifier,
    });
    const tokenRes = await fetchImpl(GOOGLE_TOKEN_URL, {
      method: "POST",
      headers: { "Content-Type": "application/x-www-form-urlencoded", Accept: "application/json" },
      body: form.toString(),
    });
    if (!tokenRes.ok) throw Object.assign(new Error(`Google token exchange failed (HTTP ${tokenRes.status})`), { status: 502 });
    const tokenData = await tokenRes.json();
    const accessToken = tokenData?.access_token;
    if (typeof accessToken !== "string" || !accessToken) {
      throw Object.assign(new Error("Google token response missing access_token"), { status: 502 });
    }

    const userRes = await fetchImpl(GOOGLE_USERINFO_URL, {
      headers: { Authorization: `Bearer ${accessToken}`, Accept: "application/json" },
    });
    if (!userRes.ok) throw Object.assign(new Error(`Google userinfo failed (HTTP ${userRes.status})`), { status: 502 });
    const profile = await userRes.json();
    if (typeof profile?.sub !== "string" || !profile.sub) {
      throw Object.assign(new Error("Google profile missing subject"), { status: 502 });
    }
    const email = typeof profile.email === "string" && profile.email.includes("@")
      ? profile.email.trim().toLowerCase()
      : null;
    const emailVerified = profile.email_verified === true;
    return {
      provider: "google",
      providerSub: profile.sub,
      email,
      emailVerified: Boolean(email && emailVerified),
      displayName: typeof profile.name === "string" && profile.name.trim() ? profile.name.trim().slice(0, 80) : null,
      avatarUrl: typeof profile.picture === "string" && profile.picture.startsWith("https://") ? profile.picture : null,
    };
  }

  async function exchangeGitHub({ code, codeVerifier, callbackUrl }) {
    const tokenRes = await fetchImpl(GITHUB_TOKEN_URL, {
      method: "POST",
      headers: { "Content-Type": "application/json", Accept: "application/json" },
      body: JSON.stringify({
        client_id: githubClientId,
        client_secret: githubClientSecret,
        code,
        redirect_uri: callbackUrl,
        code_verifier: codeVerifier,
      }),
    });
    if (!tokenRes.ok) throw Object.assign(new Error(`GitHub token exchange failed (HTTP ${tokenRes.status})`), { status: 502 });
    const tokenData = await tokenRes.json();
    const accessToken = tokenData?.access_token;
    if (typeof accessToken !== "string" || !accessToken) {
      throw Object.assign(new Error(tokenData?.error_description || "GitHub token exchange returned no access_token"), { status: 502 });
    }

    const ghHeaders = {
      Authorization: `Bearer ${accessToken}`,
      Accept: "application/vnd.github+json",
      "User-Agent": "TAO-Auth/1.0",
    };
    const userRes = await fetchImpl(GITHUB_USER_URL, { headers: ghHeaders });
    if (!userRes.ok) throw Object.assign(new Error(`GitHub user fetch failed (HTTP ${userRes.status})`), { status: 502 });
    const profile = await userRes.json();
    if (profile?.id === undefined || profile?.id === null) {
      throw Object.assign(new Error("GitHub profile missing id"), { status: 502 });
    }

    // Fetch verified emails explicitly: never trust an unverified profile.email for account auto-merge.
    let verifiedEmail = null;
    const emailsRes = await fetchImpl(GITHUB_EMAILS_URL, { headers: ghHeaders }).catch(() => null);
    if (emailsRes?.ok) {
      const emails = await emailsRes.json().catch(() => null);
      if (Array.isArray(emails)) {
        const primaryVerified = emails.find((e) => e?.primary === true && e?.verified === true && typeof e?.email === "string");
        const anyVerified = emails.find((e) => e?.verified === true && typeof e?.email === "string");
        const chosen = primaryVerified || anyVerified;
        if (chosen) verifiedEmail = chosen.email.trim().toLowerCase();
      }
    }

    const displayName = (typeof profile.name === "string" && profile.name.trim())
      ? profile.name.trim().slice(0, 80)
      : (typeof profile.login === "string" && profile.login.trim() ? profile.login.trim().slice(0, 80) : null);

    return {
      provider: "github",
      providerSub: String(profile.id),
      email: verifiedEmail,
      emailVerified: Boolean(verifiedEmail),
      displayName,
      avatarUrl: typeof profile.avatar_url === "string" && profile.avatar_url.startsWith("https://") ? profile.avatar_url : null,
    };
  }

  return {
    verifyAppleIdentityToken,
    isOAuthConfigured,
    buildOAuthAuthorizeUrl,
    exchangeOAuthCode,
    appleEnabled: true,
    googleEnabled: isOAuthConfigured("google"),
    githubEnabled: isOAuthConfigured("github"),
  };
}
