// Tests TAO Cloud Connect broker (T3-Code-style trusted-broker DPoP-bound credential minting + 1st-phone-QR gate).
// Run: node --test backend/test/cloudConnect.test.mjs
import assert from "node:assert/strict";
import crypto from "node:crypto";
import { test } from "node:test";
import { WebSocket } from "ws";
import { createBackend } from "../createBackend.js";
import {
  b64urlEncode, publicKeyFromRawBase64, sha256Base64Url, verifyEdDsaJwt,
} from "../auth/tokens.js";
import { CLOUD_LINK_PROOF_LABEL, CLOUD_MINT_REQ_TYP, CLOUD_MINT_RES_TYP } from "../constants.js";

const HEAD_A = "sk-abcd1234-qrstuvwx";
const HEAD_B = "sk-efgh5678-mnpqrstu";

function newEd25519Keypair() {
  const { publicKey, privateKey } = crypto.generateKeyPairSync("ed25519");
  const rawPub = publicKey.export({ type: "spki", format: "der" }).subarray(-32);
  return {
    publicKey,
    privateKey,
    rawPub,
    pubB64: rawPub.toString("base64"),
    thumbprint: sha256Base64Url(rawPub),
  };
}

function newX25519PubB64() {
  const { publicKey } = crypto.generateKeyPairSync("x25519");
  return publicKey.export({ type: "spki", format: "der" }).subarray(-32).toString("base64");
}

function signRelayHello(id, head, nonce) {
  return crypto.sign(
    null,
    Buffer.from(`9vibe-relay-v1|${head.length}:${head}${nonce.length}:${nonce}`),
    id.privateKey
  ).toString("base64");
}

function signHostMintResponse(hostId, payload) {
  const header = { alg: "EdDSA", typ: CLOUD_MINT_RES_TYP };
  const input = `${b64urlEncode(JSON.stringify(header))}.${b64urlEncode(JSON.stringify(payload))}`;
  const sig = crypto.sign(null, Buffer.from(input, "utf8"), hostId.privateKey);
  return `${input}.${sig.toString("base64url")}`;
}

function signHostLinkProof(hostId, { userId, apiKeyHead, hasPairedPhone, ts }) {
  const msg = Buffer.from(`${CLOUD_LINK_PROOF_LABEL}|${userId}|${apiKeyHead}|${hasPairedPhone ? "1" : "0"}|${Math.trunc(ts)}`, "utf8");
  return {
    ts: Math.trunc(ts),
    sig: crypto.sign(null, msg, hostId.privateKey).toString("base64"),
  };
}

async function startEnv({ fetchImpl } = {}) {
  const sentOtps = [];
  const backend = createBackend({
    dbFile: ":memory:",
    env: { AUTH_ISSUER: "https://9vibe.cc" },
    authOverrides: {
      customOtpSender: async ({ email, code }) => { sentOtps.push({ email, code }); return {}; },
      ...(fetchImpl ? { fetchImpl } : {}),
    },
  });
  const port = await backend.listen(0);
  const httpBase = `http://127.0.0.1:${port}`;
  const wsBase = `ws://127.0.0.1:${port}`;

  async function req(method, pathname, { body, token } = {}) {
    const headers = {};
    if (body !== undefined) headers["Content-Type"] = "application/json";
    if (token) headers.Authorization = `Bearer ${token}`;
    const res = await fetch(`${httpBase}${pathname}`, {
      method,
      headers,
      body: body !== undefined ? JSON.stringify(body) : undefined,
    });
    const json = await res.json().catch(() => null);
    return { status: res.status, json };
  }

  async function signIn(email) {
    const start = await req("POST", "/api/auth/email/start", { body: { email } });
    assert.equal(start.status, 200);
    const otp = sentOtps.findLast((x) => x.email === email);
    assert.ok(otp?.code);
    const verified = await req("POST", "/api/auth/email/verify", {
      body: { email, code: otp.code, deviceId: `dev-${email}`, platform: "ios" },
    });
    assert.equal(verified.status, 200);
    return {
      user: verified.json.user,
      token: verified.json.session.accessToken,
      refreshToken: verified.json.session.refreshToken,
    };
  }

  function registerHostSession(head, hostId, { tunnelUrl = "https://9vibe.cc", xPub = newX25519PubB64(), agentOnline = 1 } = {}) {
    backend.db.raw.prepare(
      "INSERT OR REPLACE INTO sessions (machineId, apiKey, tunnelUrl, hostPublicKey, hostX25519Key, agentOnline, agentSeenAt) VALUES (?, ?, ?, ?, ?, ?, datetime('now'))"
    ).run(head.split("-")[1], head, tunnelUrl, hostId.pubB64, xPub, agentOnline);
    return { xPub };
  }

  async function attachRelayHost(head, hostId, onCloudMint) {
    const ws = new WebSocket(`${wsBase}/relay/host`);
    await new Promise((resolve, reject) => {
      ws.on("message", async (raw) => {
        const msg = JSON.parse(raw.toString());
        if (msg.t === "challenge") {
          ws.send(JSON.stringify({ t: "hello", head, sig: signRelayHello(hostId, head, msg.nonce) }));
        } else if (msg.t === "ready") {
          resolve();
        } else if (msg.t === "cloudMint" && onCloudMint) {
          const reply = await onCloudMint(msg);
          ws.send(JSON.stringify({ t: "cloudMintResult", reqId: msg.reqId, ...reply }));
        }
      });
      ws.once("close", (code) => reject(new Error(`host ws closed ${code}`)));
      ws.once("error", reject);
    });
    return ws;
  }

  return { backend, req, signIn, registerHostSession, attachRelayHost, close: () => backend.close() };
}

test("Cloud Connect enforces 1st-phone QR gate, then mints mutually-verified DPoP bootstrap tokens over relay", async () => {
  const env = await startEnv();
  const hostId = newEd25519Keypair();
  const phone2Key = newEd25519Keypair();
  let hostWs = null;
  try {
    const providers = await env.req("GET", "/api/auth/providers");
    assert.equal(providers.status, 200);
    assert.equal(providers.json.cloudMintPublicKey, providers.json.entitlementPublicKey);
    const relayMintPub = publicKeyFromRawBase64(providers.json.cloudMintPublicKey);

    const alice = await env.signIn("alice@example.com");
    const { xPub } = env.registerHostSession(HEAD_A, hostId);

    const mintedRequests = [];
    hostWs = await env.attachRelayHost(HEAD_A, hostId, async (msg) => {
      const claims = verifyEdDsaJwt(msg.proof, relayMintPub, {
        expectedHeaderTyp: CLOUD_MINT_REQ_TYP,
        expectedIssuer: "https://9vibe.cc",
        expectedAudience: `9vibe-host:${HEAD_A}`,
      });
      assert.ok(claims, "host verified relay JWT");
      mintedRequests.push(claims);
      const iat = Math.floor(Date.now() / 1000);
      const responseJwt = signHostMintResponse(hostId, {
        iss: `9vibe-host:${HEAD_A}`,
        aud: "https://9vibe.cc",
        sub: claims.sub,
        nonce: claims.nonce,
        jkt: claims.cnf.jkt,
        deviceId: claims.deviceId,
        bootstrapToken: "btok_0123456789abcdef0123456789abcdef",
        requiresApproval: false,
        iat,
        exp: iat + 180,
      });
      return { status: 200, body: { ok: true, responseJwt } };
    });

    // 1. Brand-new Mac links without any paired phone yet.
    const linked = await env.req("POST", "/api/me/hosts", {
      token: alice.token,
      body: { apiKeyHead: HEAD_A, label: "Alice's MacBook Pro", hasPairedPhone: false },
    });
    assert.equal(linked.status, 200);
    assert.equal(linked.json.firstMobilePairedAt, null);
    assert.equal(linked.json.hosts.length, 1);
    assert.equal(linked.json.hosts[0].online, true);
    assert.equal(linked.json.hosts[0].canAutoConnect, false);
    assert.deepEqual(linked.json.hosts[0].hostKeys, { ed: hostId.pubB64, x: xPub });

    // 2. Attempting Cloud Connect before 1st QR pairing is blocked with 403 first_qr_pairing_required.
    const blocked = await env.req("POST", `/api/me/hosts/${HEAD_A}/connect`, {
      token: alice.token,
      body: { deviceId: "iphone-1", deviceName: "Alice's iPhone", clientPublicKey: phone2Key.pubB64 },
    });
    assert.equal(blocked.status, 403);
    assert.equal(blocked.json.code, "first_qr_pairing_required");
    assert.equal(mintedRequests.length, 0, "relay must not even wake host when 1st QR gate blocks");

    // 3. First phone scans QR and confirms QR pairing on backend.
    const confirmed = await env.req("POST", `/api/me/hosts/${HEAD_A}/confirm-qr-pair`, {
      token: alice.token,
      body: { label: "Alice's MacBook Pro" },
    });
    assert.equal(confirmed.status, 200);
    assert.ok(confirmed.json.firstMobilePairedAt > 0);
    assert.equal(confirmed.json.hosts[0].canAutoConnect, true);
    assert.ok(confirmed.json.hosts[0].firstQrPairedAt > 0);

    // 4. Second device signs into Alice's account and auto-connects without scanning QR.
    const connected = await env.req("POST", `/api/me/hosts/${HEAD_A}/connect`, {
      token: alice.token,
      body: { deviceId: "ipad-2", deviceName: "Alice's iPad", clientPublicKey: phone2Key.pubB64 },
    });
    assert.equal(connected.status, 200);
    assert.equal(connected.json.ok, true);
    assert.equal(connected.json.apiKeyHead, HEAD_A);
    assert.equal(connected.json.label, "Alice's MacBook Pro");
    assert.equal(connected.json.tunnelUrl, "https://9vibe.cc");
    assert.deepEqual(connected.json.hostKeys, { ed: hostId.pubB64, x: xPub });
    assert.equal(connected.json.bootstrapToken, "btok_0123456789abcdef0123456789abcdef");
    assert.equal(connected.json.requiresApproval, false);
    assert.equal(mintedRequests.length, 1);
    assert.equal(mintedRequests[0].cnf.jkt, phone2Key.thumbprint);
    assert.equal(mintedRequests[0].sub, alice.user.id);
    assert.equal(mintedRequests[0].qrPaired, true);
  } finally {
    hostWs?.terminate();
    await env.close();
  }
});

test("Host-signed ownership proof with hasPairedPhone=true unlocks Cloud Connect; forged proof does not", async () => {
  const env = await startEnv();
  const realHost = newEd25519Keypair();
  const fakeHost = newEd25519Keypair();
  try {
    const bob = await env.signIn("bob@example.com");
    env.registerHostSession(HEAD_A, realHost);

    // Forged proof signed by attacker key must NOT unlock auto-connect.
    const forged = await env.req("POST", "/api/me/hosts", {
      token: bob.token,
      body: {
        apiKeyHead: HEAD_A,
        label: "Bob's Mac",
        hasPairedPhone: true,
        hostProof: signHostLinkProof(fakeHost, { userId: bob.user.id, apiKeyHead: HEAD_A, hasPairedPhone: true, ts: Date.now() }),
      },
    });
    assert.equal(forged.status, 200);
    assert.equal(forged.json.firstMobilePairedAt, null);
    assert.equal(forged.json.hosts[0].canAutoConnect, false);

    // Genuine proof signed by host's registered Ed25519 key unlocks auto-connect immediately.
    const genuine = await env.req("POST", "/api/me/hosts", {
      token: bob.token,
      body: {
        apiKeyHead: HEAD_A,
        label: "Bob's Mac",
        hasPairedPhone: true,
        hostProof: signHostLinkProof(realHost, { userId: bob.user.id, apiKeyHead: HEAD_A, hasPairedPhone: true, ts: Date.now() }),
      },
    });
    assert.equal(genuine.status, 200);
    assert.ok(genuine.json.firstMobilePairedAt > 0);
    assert.equal(genuine.json.hosts[0].canAutoConnect, true);
  } finally {
    await env.close();
  }
});

test("Security boundaries: unlinked user, tampered host response, host refusal, offline host, and cloudflared fallback", async () => {
  const hostA = newEd25519Keypair();
  const hostB = newEd25519Keypair();
  const wrongKey = newEd25519Keypair();
  const clientKey = newEd25519Keypair();

  let tunnelCalls = 0;
  let tunnelReplyMode = "ok";
  const env = await startEnv({
    fetchImpl: async (url, opts) => {
      tunnelCalls++;
      assert.equal(url, "https://demo-host.trycloudflare.com/api/cloud/mint");
      const body = JSON.parse(opts.body);
      const parts = body.proof.split(".");
      const claims = JSON.parse(Buffer.from(parts[1], "base64url").toString("utf8"));
      const iat = Math.floor(Date.now() / 1000);
      const signer = tunnelReplyMode === "tampered" ? wrongKey : hostB;
      const responseJwt = signHostMintResponse(signer, {
        iss: `9vibe-host:${HEAD_B}`,
        aud: "https://9vibe.cc",
        sub: claims.sub,
        nonce: claims.nonce,
        jkt: claims.cnf.jkt,
        deviceId: claims.deviceId,
        bootstrapToken: "btok_tunnel_0123456789abcdef0123456789",
        requiresApproval: true,
        iat,
        exp: iat + 180,
      });
      return new Response(JSON.stringify({ ok: true, responseJwt }), {
        status: 200,
        headers: { "Content-Type": "application/json" },
      });
    },
  });

  let hostWs = null;
  try {
    const alice = await env.signIn("alice2@example.com");
    const mallory = await env.signIn("mallory@example.com");
    env.registerHostSession(HEAD_A, hostA, { tunnelUrl: "https://9vibe.cc" });
    env.registerHostSession(HEAD_B, hostB, { tunnelUrl: "https://demo-host.trycloudflare.com" });

    // Confirm QR pair for Alice on both hosts.
    await env.req("POST", `/api/me/hosts/${HEAD_A}/confirm-qr-pair`, { token: alice.token, body: { label: "Mac A" } });
    await env.req("POST", `/api/me/hosts/${HEAD_B}/confirm-qr-pair`, { token: alice.token, body: { label: "Mac B" } });

    // 1. Mallory is not linked to HEAD_A -> 403 host_not_linked.
    const unlinked = await env.req("POST", `/api/me/hosts/${HEAD_A}/connect`, {
      token: mallory.token,
      body: { deviceId: "evil-1", clientPublicKey: clientKey.pubB64 },
    });
    assert.equal(unlinked.status, 403);
    assert.equal(unlinked.json.code, "host_not_linked");

    // 2. Host A is relay-backed (tunnelUrl === issuer) and offline -> 503 host_offline (never loops to itself!).
    const offline = await env.req("POST", `/api/me/hosts/${HEAD_A}/connect`, {
      token: alice.token,
      body: { deviceId: "phone-2", clientPublicKey: clientKey.pubB64 },
    });
    assert.equal(offline.status, 503);
    assert.equal(offline.json.code, "host_offline");
    assert.equal(tunnelCalls, 0);

    // 3. Host A attaches and refuses with 403 cloud_link_mismatch -> forwarded cleanly.
    hostWs = await env.attachRelayHost(HEAD_A, hostA, async () => ({
      status: 403,
      body: { error: "Host is linked to a different account", code: "cloud_link_mismatch" },
    }));
    const refused = await env.req("POST", `/api/me/hosts/${HEAD_A}/connect`, {
      token: alice.token,
      body: { deviceId: "phone-2", clientPublicKey: clientKey.pubB64 },
    });
    assert.equal(refused.status, 403);
    assert.equal(refused.json.code, "cloud_link_mismatch");

    // 4. Host B (cloudflared tunnel) returns tampered responseJwt -> 502 invalid_host_proof.
    tunnelReplyMode = "tampered";
    const tampered = await env.req("POST", `/api/me/hosts/${HEAD_B}/connect`, {
      token: alice.token,
      body: { deviceId: "phone-2", clientPublicKey: clientKey.pubB64 },
    });
    assert.equal(tampered.status, 502);
    assert.equal(tampered.json.code, "invalid_host_proof");

    // 5. Host B returns valid responseJwt -> 200 with requiresApproval: true.
    tunnelReplyMode = "ok";
    const okTunnel = await env.req("POST", `/api/me/hosts/${HEAD_B}/connect`, {
      token: alice.token,
      body: { deviceId: "phone-2", clientPublicKey: clientKey.pubB64 },
    });
    assert.equal(okTunnel.status, 200);
    assert.equal(okTunnel.json.bootstrapToken, "btok_tunnel_0123456789abcdef0123456789");
    assert.equal(okTunnel.json.requiresApproval, true);
    assert.equal(okTunnel.json.tunnelUrl, "https://demo-host.trycloudflare.com");
  } finally {
    hostWs?.terminate();
    await env.close();
  }
});
