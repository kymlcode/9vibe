// Tests for Phase 1 self-hosted authentication (Email OTP, Sign in with Apple, Google OAuth, GitHub OAuth,
// refresh token rotation & reuse detection, identity linking/unlinking, host binding, account deletion,
// Ed25519 offline-verifiable entitlement tokens, and expired auth artifact cleanup).
import assert from "node:assert/strict";
import crypto from "node:crypto";
import test from "node:test";
import { cleanupExpired } from "../cleanup.js";
import { createBackend } from "../createBackend.js";
import {
  b64urlEncode, publicKeyFromRawBase64, sha256Base64Url, sha256Hex, verifyEdDsaJwt,
} from "../auth/tokens.js";

function makeRsaAppleSigner(kid = "apple-test-kid-1") {
  const { privateKey, publicKey } = crypto.generateKeyPairSync("rsa", { modulusLength: 2048 });
  const jwk = { ...publicKey.export({ format: "jwk" }), kid, alg: "RS256", use: "sig" };
  const sign = (payload, overrideHeader = {}) => {
    const header = { alg: "RS256", kid, typ: "JWT", ...overrideHeader };
    const input = `${b64urlEncode(JSON.stringify(header))}.${b64urlEncode(JSON.stringify(payload))}`;
    const sig = crypto.sign("RSA-SHA256", Buffer.from(input, "utf8"), privateKey);
    return `${input}.${sig.toString("base64url")}`;
  };
  return { jwk, sign };
}

async function startAuthBackend({ env = {}, clock = { now: Date.now() }, fetchImpl, customOtpSender, appleJwksOverride } = {}) {
  const sentOtps = [];
  const backend = createBackend({
    dbFile: ":memory:",
    env: {
      AUTH_ISSUER: "https://9vibe.cc",
      GOOGLE_CLIENT_ID: "google-cid",
      GOOGLE_CLIENT_SECRET: "google-csec",
      GITHUB_CLIENT_ID: "github-cid",
      GITHUB_CLIENT_SECRET: "github-csec",
      ...env,
    },
    authOverrides: {
      now: () => clock.now,
      fetchImpl,
      appleJwksOverride,
      customOtpSender: customOtpSender !== undefined ? customOtpSender : async (item) => { sentOtps.push(item); },
    },
  });
  const port = await backend.listen(0, "127.0.0.1");
  const base = `http://127.0.0.1:${port}`;
  const req = async (method, pathname, { body, token, redirect = "manual" } = {}) => {
    const headers = {};
    if (body !== undefined) headers["Content-Type"] = "application/json";
    if (token) headers["Authorization"] = `Bearer ${token}`;
    const res = await fetch(`${base}${pathname}`, {
      method,
      headers,
      redirect,
      body: body !== undefined ? JSON.stringify(body) : undefined,
    });
    const text = await res.text();
    let json = null;
    try { json = JSON.parse(text); } catch { /* non-JSON */ }
    return { status: res.status, headers: res.headers, json, text };
  };
  return { backend, base, req, sentOtps, clock };
}

test("providers discovery, email OTP full flow, cooldown, wrong-code lockout, and Ed25519 entitlement verification", async () => {
  const clock = { now: 1_760_000_000_000 };
  const { backend, req, sentOtps } = await startAuthBackend({ clock });
  try {
    const prov = await req("GET", "/api/auth/providers");
    assert.equal(prov.status, 200);
    assert.equal(prov.json.providers.emailOtp, true);
    assert.equal(prov.json.providers.apple, true);
    assert.equal(prov.json.providers.google, true);
    assert.equal(prov.json.providers.github, true);
    assert.equal(prov.json.requireSubscription, false);
    const pubKey = publicKeyFromRawBase64(prov.json.entitlementPublicKey);

    // Invalid email rejected
    assert.equal((await req("POST", "/api/auth/email/start", { body: { email: "not-an-email" } })).status, 400);

    // Send OTP
    const s1 = await req("POST", "/api/auth/email/start", { body: { email: "Alice@Example.com" } });
    assert.equal(s1.status, 200);
    assert.equal(s1.json.email, "alice@example.com");
    assert.equal(sentOtps.length, 1);
    assert.match(sentOtps[0].code, /^\d{6}$/);

    // Resend within 45s cooldown rejected
    const sCooldown = await req("POST", "/api/auth/email/start", { body: { email: "alice@example.com" } });
    assert.equal(sCooldown.status, 429);

    // Wrong OTP 5 times locks out code
    for (let i = 0; i < 5; i++) {
      const wrong = await req("POST", "/api/auth/email/verify", {
        body: { email: "alice@example.com", code: sentOtps[0].code === "000000" ? "111111" : "000000", deviceId: "ios-1", platform: "ios" },
      });
      assert.equal(wrong.status, 401);
    }
    const locked = await req("POST", "/api/auth/email/verify", {
      body: { email: "alice@example.com", code: sentOtps[0].code, deviceId: "ios-1", platform: "ios" },
    });
    assert.equal(locked.status, 429);

    // Advance past cooldown, send new OTP, verify cleanly
    clock.now += 50_000;
    const s2 = await req("POST", "/api/auth/email/start", { body: { email: "alice@example.com" } });
    assert.equal(s2.status, 200);
    assert.equal(sentOtps.length, 2);

    const verified = await req("POST", "/api/auth/email/verify", {
      body: { email: "alice@example.com", code: sentOtps[1].code, deviceId: "ios-abc", platform: "ios", deviceName: "Alice iPhone" },
    });
    assert.equal(verified.status, 200);
    assert.equal(verified.json.user.email, "alice@example.com");
    assert.equal(verified.json.user.emailVerified, true);
    assert.equal(verified.json.identities.length, 1);
    assert.equal(verified.json.identities[0].provider, "email_otp");
    assert.equal(verified.json.entitlement.status, "none");
    assert.equal(verified.json.entitlement.trialEligible, true);
    assert.equal(verified.json.entitlement.isEntitled, false);
    assert.ok(verified.json.session.accessToken);
    assert.ok(verified.json.session.refreshToken.startsWith("9vr_"));

    // Replay same OTP fails
    const replay = await req("POST", "/api/auth/email/verify", {
      body: { email: "alice@example.com", code: sentOtps[1].code, deviceId: "ios-abc", platform: "ios" },
    });
    assert.equal(replay.status, 401);

    // Verify offline Ed25519 entitlement token
    const claims = verifyEdDsaJwt(verified.json.entitlementToken, pubKey, {
      expectedIssuer: "https://9vibe.cc",
      expectedAudience: "9vibe-entitlement",
      expectedType: "entitlement",
      nowMs: clock.now,
    });
    assert.equal(claims.sub, verified.json.user.id);
    assert.equal(claims.trialEligible, true);
    assert.equal(claims.isEntitled, false);

    // Simulate a Phase 2 3-day trial entitlement row in SQLite and confirm GET /api/me reflects active -> expired cleanly
    const trialEnd = clock.now + 3 * 24 * 60 * 60 * 1000;
    backend.db.raw.prepare(
      "INSERT INTO entitlements (user_id, tier, status, provider, plan_id, auto_renew, trial_started_at, trial_ends_at, current_period_end, updated_at) VALUES (?, 'pro', 'trialing', 'creem', 'pro_monthly', 1, ?, ?, ?, ?)"
    ).run(verified.json.user.id, clock.now, trialEnd, trialEnd, clock.now);
    backend.db.raw.prepare("UPDATE users SET trial_used_at = ? WHERE id = ?").run(clock.now, verified.json.user.id);

    const meTrial = await req("GET", "/api/me", { token: verified.json.session.accessToken });
    assert.equal(meTrial.status, 200);
    assert.equal(meTrial.json.entitlement.status, "trialing");
    assert.equal(meTrial.json.entitlement.isEntitled, true);
    assert.equal(meTrial.json.entitlement.provider, "creem");
    assert.equal(meTrial.json.entitlement.trialEligible, false);

    // Advance past 3-day trial -> computed status flips to expired
    clock.now = trialEnd + 1000;
    // Refresh token to obtain fresh access token after 3 days
    const refAfter = await req("POST", "/api/auth/refresh", { body: { refreshToken: verified.json.session.refreshToken } });
    assert.equal(refAfter.status, 200);
    assert.equal(refAfter.json.entitlement.status, "expired");
    assert.equal(refAfter.json.entitlement.isEntitled, false);
  } finally {
    await backend.close();
  }
});

test("Sign in with Apple verifies RS256 JWKS, audience, nonce, and merges verified email safely", async () => {
  const clock = { now: 1_760_100_000_000 };
  const apple = makeRsaAppleSigner("kid-apple-1");
  const { backend, req, sentOtps } = await startAuthBackend({
    clock,
    appleJwksOverride: [apple.jwk],
  });
  try {
    const rawNonce = "my-random-apple-nonce-12345";
    const nowSec = Math.floor(clock.now / 1000);

    // Bad audience rejected
    const badAudToken = apple.sign({
      iss: "https://appleid.apple.com", aud: "com.evil.app", sub: "apple-sub-1",
      email: "bob@example.com", email_verified: true, nonce: sha256Hex(rawNonce),
      iat: nowSec, exp: nowSec + 600,
    });
    assert.equal((await req("POST", "/api/auth/apple", { body: { identityToken: badAudToken, nonce: rawNonce } })).status, 401);

    // Wrong nonce rejected
    const goodToken = apple.sign({
      iss: "https://appleid.apple.com", aud: "cc.9vibe.ios", sub: "apple-sub-1",
      email: "bob@example.com", email_verified: true, nonce: sha256Hex(rawNonce),
      iat: nowSec, exp: nowSec + 600,
    });
    assert.equal((await req("POST", "/api/auth/apple", { body: { identityToken: goodToken, nonce: "wrong-nonce" } })).status, 401);

    // Tampered payload rejected
    const tampered = `${goodToken.slice(0, -4)}AAAA`;
    assert.equal((await req("POST", "/api/auth/apple", { body: { identityToken: tampered, nonce: rawNonce } })).status, 401);

    // First sign in via Email OTP for bob@example.com
    await req("POST", "/api/auth/email/start", { body: { email: "bob@example.com" } });
    const otpLogin = await req("POST", "/api/auth/email/verify", {
      body: { email: "bob@example.com", code: sentOtps[0].code, deviceId: "mac-1", platform: "mac" },
    });
    assert.equal(otpLogin.status, 200);

    // Now sign in with Apple for bob@example.com -> merges into same user
    const appleLogin = await req("POST", "/api/auth/apple", {
      body: { identityToken: goodToken, nonce: rawNonce, displayName: "Bob Dev", deviceId: "ios-1", platform: "ios" },
    });
    assert.equal(appleLogin.status, 200);
    assert.equal(appleLogin.json.user.id, otpLogin.json.user.id);
    assert.deepEqual(appleLogin.json.identities.map((i) => i.provider).sort(), ["apple", "email_otp"]);

    // Unlink email_otp succeeds while apple remains; unlinking last identity (apple) fails 400
    const unlinkEmail = await req("DELETE", "/api/auth/identities/email_otp", { token: appleLogin.json.session.accessToken });
    assert.equal(unlinkEmail.status, 200);
    assert.deepEqual(unlinkEmail.json.identities.map((i) => i.provider), ["apple"]);
    const unlinkLast = await req("DELETE", "/api/auth/identities/apple", { token: appleLogin.json.session.accessToken });
    assert.equal(unlinkLast.status, 400);
  } finally {
    await backend.close();
  }
});

test("Google & GitHub double-PKCE OAuth login, open-redirect block, wrong PKCE rejection, and unverified GitHub email isolation", async () => {
  const clock = { now: 1_760_200_000_000 };
  let githubEmailVerified = true;
  const mockFetch = async (urlStr) => {
    const u = String(urlStr);
    if (u === "https://oauth2.googleapis.com/token") {
      return new Response(JSON.stringify({ access_token: "g-tok" }), { status: 200 });
    }
    if (u === "https://openidconnect.googleapis.com/v1/userinfo") {
      return new Response(JSON.stringify({
        sub: "google-sub-42", email: "carol@example.com", email_verified: true,
        name: "Carol", picture: "https://lh3.googleusercontent.com/carol.png",
      }), { status: 200 });
    }
    if (u === "https://github.com/login/oauth/access_token") {
      return new Response(JSON.stringify({ access_token: "gh-tok" }), { status: 200 });
    }
    if (u === "https://api.github.com/user") {
      return new Response(JSON.stringify({
        id: 9001, login: "carol-gh", name: "Carol GH", email: "carol@example.com",
        avatar_url: "https://avatars.githubusercontent.com/u/9001",
      }), { status: 200 });
    }
    if (u === "https://api.github.com/user/emails") {
      return new Response(JSON.stringify([
        { email: "carol@example.com", primary: true, verified: githubEmailVerified },
      ]), { status: 200 });
    }
    if (u === "https://lh3.googleusercontent.com/carol.png") {
      return new Response(Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]), {
        status: 200,
        headers: { "Content-Type": "image/png" },
      });
    }
    if (u === "https://avatars.githubusercontent.com/u/9001") {
      return new Response(Buffer.from([0xff, 0xd8, 0xff, 0xe0]), {
        status: 200,
        headers: { "Content-Type": "image/jpeg" },
      });
    }
    throw new Error(`Unexpected fetch: ${u}`);
  };

  const { backend, req } = await startAuthBackend({ clock, fetchImpl: mockFetch });
  try {
    const clientVerifier = "a".repeat(64);
    const clientChallenge = sha256Base64Url(clientVerifier);

    // Open redirect rejected
    const evilStart = await req(
      "GET",
      `/api/auth/oauth/google/start?client_challenge=${clientChallenge}&client_state=st12345678&redirect_uri=https://evil.example/cb`
    );
    assert.equal(evilStart.status, 400);

    // Valid Google start redirects to accounts.google.com
    const gStart = await req(
      "GET",
      `/api/auth/oauth/google/start?client_challenge=${clientChallenge}&client_state=st12345678&redirect_uri=${encodeURIComponent("ninevibe://auth/callback")}&device_id=mac-g&platform=mac`
    );
    assert.equal(gStart.status, 302);
    const gLoc = new URL(gStart.headers.get("location"));
    assert.equal(gLoc.origin, "https://accounts.google.com");
    const serverState = gLoc.searchParams.get("state");
    assert.ok(serverState);

    // Callback redirects to ninevibe://auth/callback with 1-time exchange code
    const gCb = await req("GET", `/api/auth/oauth/google/callback?code=g-code-1&state=${encodeURIComponent(serverState)}`);
    assert.equal(gCb.status, 302);
    const appCbUrl = new URL(gCb.headers.get("location"));
    assert.equal(appCbUrl.protocol, "ninevibe:");
    assert.equal(appCbUrl.searchParams.get("state"), "st12345678");
    const exchangeCode = appCbUrl.searchParams.get("code");
    assert.ok(exchangeCode.startsWith("9vc_"));

    // Wrong PKCE verifier rejected (code stays unconsumed until valid or expired)
    const badEx = await req("POST", "/api/auth/oauth/exchange", { body: { code: exchangeCode, codeVerifier: "b".repeat(64) } });
    assert.equal(badEx.status, 401);

    // Correct PKCE verifier succeeds
    const gEx = await req("POST", "/api/auth/oauth/exchange", { body: { code: exchangeCode, codeVerifier: clientVerifier } });
    assert.equal(gEx.status, 200);
    assert.equal(gEx.json.user.email, "carol@example.com");
    assert.equal(gEx.json.user.displayName, "Carol");

    // Replaying exchange code fails
    assert.equal((await req("POST", "/api/auth/oauth/exchange", { body: { code: exchangeCode, codeVerifier: clientVerifier } })).status, 401);

    // GitHub with UNVERIFIED email must NOT hijack Carol's existing account
    githubEmailVerified = false;
    const ghStart = await req(
      "GET",
      `/api/auth/oauth/github/start?client_challenge=${clientChallenge}&client_state=ghstate123&redirect_uri=${encodeURIComponent("ninevibe://auth/callback")}`
    );
    assert.equal(ghStart.status, 302);
    const ghState = new URL(ghStart.headers.get("location")).searchParams.get("state");
    const ghCb = await req("GET", `/api/auth/oauth/github/callback?code=gh-code-1&state=${encodeURIComponent(ghState)}`);
    const ghCode = new URL(ghCb.headers.get("location")).searchParams.get("code");
    const ghEx = await req("POST", "/api/auth/oauth/exchange", { body: { code: ghCode, codeVerifier: clientVerifier } });
    assert.equal(ghEx.status, 200);
    assert.notEqual(ghEx.json.user.id, gEx.json.user.id, "unverified GitHub email must create isolated user, never merge");
    assert.equal(ghEx.json.user.email, null);
  } finally {
    await backend.close();
  }
});

test("refresh rotation, reuse detection revokes family, sessions/hosts management, account deletion, and cleanup", async () => {
  const clock = { now: 1_760_300_000_000 };
  const { backend, req, sentOtps } = await startAuthBackend({ clock });
  try {
    await req("POST", "/api/auth/email/start", { body: { email: "dan@example.com" } });
    const login1 = await req("POST", "/api/auth/email/verify", {
      body: { email: "dan@example.com", code: sentOtps[0].code, deviceId: "mac-1", platform: "mac", deviceName: "MacBook Pro" },
    });
    assert.equal(login1.status, 200);

    // Rotate refresh token once
    const rot1 = await req("POST", "/api/auth/refresh", { body: { refreshToken: login1.json.session.refreshToken } });
    assert.equal(rot1.status, 200);
    assert.notEqual(rot1.json.session.refreshToken, login1.json.session.refreshToken);

    // Old access token is now invalid (session rotated)
    assert.equal((await req("GET", "/api/me", { token: login1.json.session.accessToken })).status, 401);
    // New access token works
    assert.equal((await req("GET", "/api/me", { token: rot1.json.session.accessToken })).status, 200);

    // Replay old refresh token -> detects theft and revokes the entire token family (including rot1!)
    const replay = await req("POST", "/api/auth/refresh", { body: { refreshToken: login1.json.session.refreshToken } });
    assert.equal(replay.status, 401);
    assert.equal((await req("GET", "/api/me", { token: rot1.json.session.accessToken })).status, 401);
    assert.equal((await req("POST", "/api/auth/refresh", { body: { refreshToken: rot1.json.session.refreshToken } })).status, 401);

    // Fresh sign-in on two devices, list sessions, bind host, update profile, then delete account
    clock.now += 60_000;
    await req("POST", "/api/auth/email/start", { body: { email: "dan@example.com" } });
    const sMac = await req("POST", "/api/auth/email/verify", {
      body: { email: "dan@example.com", code: sentOtps[1].code, deviceId: "mac-1", platform: "mac", deviceName: "Mac Studio" },
    });
    clock.now += 60_000;
    await req("POST", "/api/auth/email/start", { body: { email: "dan@example.com" } });
    const sPhone = await req("POST", "/api/auth/email/verify", {
      body: { email: "dan@example.com", code: sentOtps[2].code, deviceId: "ios-1", platform: "ios", deviceName: "iPhone 17" },
    });

    const list = await req("GET", "/api/auth/sessions", { token: sMac.json.session.accessToken });
    assert.equal(list.status, 200);
    assert.equal(list.json.sessions.length, 2);
    assert.equal(list.json.sessions.filter((s) => s.current).length, 1);

    // Revoke phone session from Mac
    const rev = await req("DELETE", `/api/auth/sessions/${sPhone.json.session.id}`, { token: sMac.json.session.accessToken });
    assert.equal(rev.status, 200);
    assert.equal((await req("GET", "/api/me", { token: sPhone.json.session.accessToken })).status, 401);

    // Profile update + host binding
    const patch = await req("PATCH", "/api/me", { token: sMac.json.session.accessToken, body: { displayName: "Dan Studio" } });
    assert.equal(patch.status, 200);
    assert.equal(patch.json.user.displayName, "Dan Studio");

    const head = "sk-abc12345-abcdefgh";
    const bind = await req("POST", "/api/me/hosts", { token: sMac.json.session.accessToken, body: { apiKeyHead: head, label: "Office Mac" } });
    assert.equal(bind.status, 200);
    assert.equal(bind.json.hosts.length, 1);
    assert.equal(bind.json.hosts[0].apiKeyHead, head);

    // Cleanup removes expired OTPs & old revoked/rotated sessions before account cascade delete
    const cleanedBefore = cleanupExpired(backend.db, clock.now + 30 * 24 * 60 * 60 * 1000);
    assert.ok(cleanedBefore.emailOtps >= 3);
    assert.ok(cleanedBefore.authSessions >= 2);

    // Account deletion requires confirm === "DELETE"
    assert.equal((await req("DELETE", "/api/auth/account", { token: sMac.json.session.accessToken, body: { confirm: "NO" } })).status, 400);
    const del = await req("DELETE", "/api/auth/account", { token: sMac.json.session.accessToken, body: { confirm: "DELETE" } });
    assert.equal(del.status, 200);
    assert.equal((await req("GET", "/api/me", { token: sMac.json.session.accessToken })).status, 401);
  } finally {
    await backend.close();
  }
});

test("POST OAuth start (loopback URI), cached avatar serving + ETag/304, and safe verified account merge", async () => {
  const clock = { now: 1_760_400_000_000 };
  const apple = makeRsaAppleSigner("kid-merge-1");
  const googlePng = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0x00, 0x01]);
  const mockFetch = async (urlStr) => {
    const u = String(urlStr);
    if (u === "https://oauth2.googleapis.com/token") return new Response(JSON.stringify({ access_token: "g-tok-2" }), { status: 200 });
    if (u === "https://openidconnect.googleapis.com/v1/userinfo") {
      return new Response(JSON.stringify({
        sub: "google-merge-sub", email: "user.google@example.com", email_verified: true,
        name: "Google Avatar User", picture: "https://lh3.googleusercontent.com/merge-avatar.png",
      }), { status: 200 });
    }
    if (u === "https://github.com/login/oauth/access_token") return new Response(JSON.stringify({ access_token: "gh-tok-2" }), { status: 200 });
    if (u === "https://api.github.com/user") {
      return new Response(JSON.stringify({
        id: 7777, login: "gh-only-user", name: "GH User", avatar_url: null,
      }), { status: 200 });
    }
    if (u === "https://api.github.com/user/emails") return new Response(JSON.stringify([]), { status: 200 });
    if (u === "https://lh3.googleusercontent.com/merge-avatar.png") {
      return new Response(googlePng, { status: 200, headers: { "Content-Type": "image/png" } });
    }
    throw new Error(`Unexpected fetch: ${u}`);
  };

  const { backend, base, req } = await startAuthBackend({ clock, fetchImpl: mockFetch, appleJwksOverride: [apple.jwk] });
  try {
    const verifier = "v".repeat(64);
    const challenge = sha256Base64Url(verifier);
    const loopbackUri = "http://127.0.0.1:49152/callback";

    // 1. User A signs in with Google via POST /api/auth/oauth/google/start (loopback redirect) -> bridge HTML + poll + avatar cached!
    const gStart = await req("POST", "/api/auth/oauth/google/start", {
      body: { clientChallenge: challenge, clientState: "st-google-1", redirectUri: loopbackUri, deviceId: "mac-a", platform: "mac" },
    });
    assert.equal(gStart.status, 200);
    const gAuthUrl = new URL(gStart.json.authorizeUrl);
    assert.equal(gAuthUrl.origin, "https://accounts.google.com");
    // Poll before callback returns pending; wrong verifier returns 401
    assert.equal((await req("POST", "/api/auth/oauth/poll", { body: { clientState: "st-google-1", codeVerifier: "x".repeat(64) } })).status, 401);
    const pollPending = await req("POST", "/api/auth/oauth/poll", { body: { clientState: "st-google-1", codeVerifier: verifier } });
    assert.equal(pollPending.status, 200);
    assert.equal(pollPending.json.status, "pending");

    const gCb = await req("GET", `/api/auth/oauth/google/callback?code=g1&state=${encodeURIComponent(gAuthUrl.searchParams.get("state"))}`);
    assert.equal(gCb.status, 200);
    assert.ok(gCb.text.includes("http://127.0.0.1:49152/callback"), "desktop bridge HTML must notify loopback");
    assert.ok(gCb.text.includes("ninevibe://auth/callback"), "desktop bridge HTML must trigger ninevibe:// deep link");

    // Poll after callback returns ready with exchange code
    const pollReady = await req("POST", "/api/auth/oauth/poll", { body: { clientState: "st-google-1", codeVerifier: verifier } });
    assert.equal(pollReady.status, 200);
    assert.equal(pollReady.json.status, "ready");
    assert.ok(pollReady.json.code.startsWith("9vc_"));
    const gEx = await req("POST", "/api/auth/oauth/exchange", { body: { code: pollReady.json.code, codeVerifier: verifier } });
    assert.equal(gEx.status, 200);
    // Poll after exchange returns consumed
    const pollConsumed = await req("POST", "/api/auth/oauth/poll", { body: { clientState: "st-google-1", codeVerifier: verifier } });
    assert.equal(pollConsumed.status, 200);
    assert.equal(pollConsumed.json.status, "consumed");
    const userA = gEx.json.user;
    assert.ok(userA.avatarUrl.startsWith(`https://9vibe.cc/api/auth/avatar/${userA.id}?v=`));

    // Verify GET /api/auth/avatar/:userId serves exact PNG bytes and supports ETag 304
    const avRes1 = await fetch(`${base}/api/auth/avatar/${userA.id}`);
    assert.equal(avRes1.status, 200);
    assert.equal(avRes1.headers.get("content-type"), "image/png");
    const etag = avRes1.headers.get("etag");
    assert.ok(etag);
    assert.deepEqual(Buffer.from(await avRes1.arrayBuffer()), googlePng);
    const avRes304 = await fetch(`${base}/api/auth/avatar/${userA.id}`, { headers: { "If-None-Match": etag } });
    assert.equal(avRes304.status, 304);

    // Record a host and trial_used_at on User A so merge preserves both
    const hostHeadA = "sk-hostaaaa-12345678";
    await req("POST", "/api/me/hosts", { token: gEx.json.session.accessToken, body: { apiKeyHead: hostHeadA, label: "Mac A" } });
    backend.db.raw.prepare("UPDATE users SET trial_used_at = ? WHERE id = ?").run(clock.now - 10_000, userA.id);

    // 2. User B signs in separately with GitHub (no email, no avatar)
    const ghStart = await req("POST", "/api/auth/oauth/github/start", {
      body: { clientChallenge: challenge, clientState: "st-github-1", redirectUri: loopbackUri, deviceId: "mac-b", platform: "mac" },
    });
    assert.equal(ghStart.status, 200);
    const ghCb = await req("GET", `/api/auth/oauth/github/callback?code=gh1&state=${encodeURIComponent(new URL(ghStart.json.authorizeUrl).searchParams.get("state"))}`);
    assert.equal(ghCb.status, 200);
    const ghPoll = await req("POST", "/api/auth/oauth/poll", { body: { clientState: "st-github-1", codeVerifier: verifier } });
    assert.equal(ghPoll.json.status, "ready");
    const ghEx = await req("POST", "/api/auth/oauth/exchange", {
      body: { code: ghPoll.json.code, codeVerifier: verifier },
    });
    assert.equal(ghEx.status, 200);
    const userB = ghEx.json.user;
    assert.notEqual(userB.id, userA.id);
    assert.equal(userB.avatarUrl, null);

    // 3. User B links Google (previously owned by User A) -> safe verified account merge succeeds!
    const linkStart = await req("POST", "/api/auth/oauth/google/link-start", {
      token: ghEx.json.session.accessToken,
      body: { clientChallenge: challenge, clientState: "st-link-g", redirectUri: loopbackUri, deviceId: "mac-b", platform: "mac" },
    });
    assert.equal(linkStart.status, 200);
    const linkCb = await req("GET", `/api/auth/oauth/google/callback?code=g2&state=${encodeURIComponent(new URL(linkStart.json.authorizeUrl).searchParams.get("state"))}`);
    assert.equal(linkCb.status, 200);
    const linkPoll = await req("POST", "/api/auth/oauth/poll", { body: { clientState: "st-link-g", codeVerifier: verifier } });
    assert.equal(linkPoll.json.status, "ready");
    assert.equal(linkPoll.json.mode, "link");
    const linkEx = await req("POST", "/api/auth/oauth/exchange", {
      body: { code: linkPoll.json.code, codeVerifier: verifier },
    });
    assert.equal(linkEx.status, 200);
    assert.equal(linkEx.json.linked, true);
    assert.deepEqual(linkEx.json.identities.map((i) => i.provider).sort(), ["github", "google"]);
    assert.equal(linkEx.json.hosts.length, 1);
    assert.equal(linkEx.json.hosts[0].apiKeyHead, hostHeadA);
    assert.equal(linkEx.json.entitlement.trialEligible, false, "merged trial_used_at must prevent resetting trial");
    assert.ok(linkEx.json.user.avatarUrl.startsWith(`https://9vibe.cc/api/auth/avatar/${userB.id}?v=`));

    // User A's old session is now revoked
    assert.equal((await req("GET", "/api/me", { token: gEx.json.session.accessToken })).status, 401);

    // 4. User C signs in via Apple; User B links Apple -> merges cleanly too!
    const nowSec = Math.floor(clock.now / 1000);
    const rawNonce = "merge-apple-nonce-1";
    const appleTok = apple.sign({
      iss: "https://appleid.apple.com", aud: "cc.9vibe.mac", sub: "apple-merge-sub",
      email: "hidden@privaterelay.appleid.com", email_verified: true, nonce: sha256Hex(rawNonce),
      iat: nowSec, exp: nowSec + 600,
    });
    const userC = await req("POST", "/api/auth/apple", { body: { identityToken: appleTok, nonce: rawNonce } });
    assert.equal(userC.status, 200);
    assert.notEqual(userC.json.user.id, userB.id);

    const linkApple = await req("POST", "/api/auth/apple", {
      token: ghEx.json.session.accessToken,
      body: { identityToken: appleTok, nonce: rawNonce, mode: "link" },
    });
    assert.equal(linkApple.status, 200);
    assert.deepEqual(linkApple.json.identities.map((i) => i.provider).sort(), ["apple", "github", "google"]);

    // 5. Conflicting active paid entitlements refuse auto-merge with 409
    const paidAppleSub = "apple-paid-conflict-sub";
    const paidTok = apple.sign({
      iss: "https://appleid.apple.com", aud: "cc.9vibe.mac", sub: paidAppleSub,
      nonce: sha256Hex(rawNonce), iat: nowSec, exp: nowSec + 600,
    });
    const paidUser = await req("POST", "/api/auth/apple", { body: { identityToken: paidTok, nonce: rawNonce } });
    assert.equal(paidUser.status, 200);
    const futureEnd = clock.now + 30 * 24 * 60 * 60 * 1000;
    backend.db.raw.prepare(
      "INSERT INTO entitlements (user_id, tier, status, provider, current_period_end, updated_at) VALUES (?, 'pro', 'active', 'creem', ?, ?)"
    ).run(userB.id, futureEnd, clock.now);
    backend.db.raw.prepare(
      "INSERT INTO entitlements (user_id, tier, status, provider, current_period_end, updated_at) VALUES (?, 'pro', 'active', 'apple', ?, ?)"
    ).run(paidUser.json.user.id, futureEnd, clock.now);
    // Unlink existing apple from userB first so same-provider guard isn't hit before paid-conflict guard
    await req("DELETE", "/api/auth/identities/apple", { token: ghEx.json.session.accessToken });
    const conflictMerge = await req("POST", "/api/auth/apple", {
      token: ghEx.json.session.accessToken,
      body: { identityToken: paidTok, nonce: rawNonce, mode: "link" },
    });
    assert.equal(conflictMerge.status, 409);
  } finally {
    await backend.close();
  }
});
