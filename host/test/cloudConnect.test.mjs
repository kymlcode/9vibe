// Sandboxed host + backend end-to-end tests for TAO Cloud Connect (T3-Code-style trusted-broker DPoP minting).
// Run via: node shared/tools/run-tests.mjs . host --files cloudConnect.test.mjs
import assert from "node:assert/strict";
import crypto from "node:crypto";
import fs from "node:fs";
import http from "node:http";
import os from "node:os";
import path from "node:path";
import { test } from "node:test";

// Sandbox HOME / VIBE9_HOME BEFORE importing any host/ module.
const HOME = fs.mkdtempSync(path.join(os.tmpdir(), "cloud-connect-host-test-"));
process.env.HOME = HOME;
process.env.VIBE9_HOME = path.join(HOME, ".9vibe");
process.env.VIBE9_WORKER_URL = "http://127.0.0.1:9";
fs.mkdirSync(path.join(HOME, ".9vibe", "config"), { recursive: true });

const API_KEY = "sk-abcd1234-qrstuvwx-mnpqrstu";
const HEAD = "sk-abcd1234-qrstuvwx";
fs.writeFileSync(path.join(HOME, ".9vibe", "keys.json"), JSON.stringify({ key: API_KEY }));

const { createBackend } = await import("../../backend/createBackend.js");
const { signCloudMintRequestJwt, verifyCloudMintResponseJwt } = await import("../../backend/auth/tokens.js");
const hostKey = await import("../lib/hostKey.js");
const deviceApproval = await import("../lib/deviceApproval.js");
const deviceAuth = await import("../lib/deviceAuth.js");
const cloudConnect = await import("../lib/cloudConnect.js");
const { handleCloudMintPost } = await import("../api/cloud.js");
const { createRelayClient } = await import("../cli/tunnel/relayClient.js");

test.after(() => fs.rmSync(HOME, { recursive: true, force: true }));

function newEd25519Keypair() {
  const { publicKey, privateKey } = crypto.generateKeyPairSync("ed25519");
  const rawPub = publicKey.export({ type: "spki", format: "der" }).subarray(-32);
  return {
    privateKey,
    pubB64: rawPub.toString("base64"),
    thumbprint: cloudConnect.sha256Base64Url(rawPub),
  };
}

function signClientRedeem(clientKey, { head, deviceId, bootstrapToken, ts }) {
  const tokenHash = cloudConnect.sha256Hex(bootstrapToken);
  const msg = Buffer.from(`${cloudConnect.CLOUD_REDEEM_PROOF_LABEL}|${head}|${deviceId}|${tokenHash}|${Math.trunc(ts)}`, "utf8");
  return crypto.sign(null, msg, clientKey.privateKey).toString("base64");
}

test("host handleMintRequest enforces cloud link, user match, replay protection, 1st-QR gate, and PoP redemption", () => {
  cloudConnect.clearCloudLink();
  cloudConnect.resetCloudConnectMemoryForTests();
  deviceApproval.loadApprovedDevices();

  const relaySigning = (() => {
    const kp = newEd25519Keypair();
    return { kid: "v1", privateKey: kp.privateKey, publicKeyB64: kp.pubB64 };
  })();
  const clientKey = newEd25519Keypair();
  const wrongClientKey = newEd25519Keypair();

  const makeProof = (overrides = {}) => signCloudMintRequestJwt({
    userId: "user-alice",
    apiKeyHead: HEAD,
    thumbprint: clientKey.thumbprint,
    clientPublicKey: clientKey.pubB64,
    deviceId: "iphone-second",
    deviceName: "Alice's iPhone 16",
    qrPaired: true,
    issuer: "https://9vibe.cc",
    signingKey: relaySigning,
    ...overrides,
  });

  // 1. Unconfigured host rejects with 404.
  assert.equal(cloudConnect.handleMintRequest(makeProof().jwt).status, 404);

  // 2. Link host to user-alice.
  cloudConnect.setCloudLink({
    userId: "user-alice",
    issuer: "https://9vibe.cc",
    relayMintPublicKey: relaySigning.publicKeyB64,
    requireDeviceApproval: false,
  });

  // 3. Different user is rejected with 403 cloud_link_mismatch.
  const wrongUser = cloudConnect.handleMintRequest(makeProof({ userId: "user-mallory" }).jwt);
  assert.equal(wrongUser.status, 403);
  assert.equal(wrongUser.body.code, "cloud_link_mismatch");

  // 4. Wrong audience is rejected with 403 audience_mismatch.
  const wrongAud = cloudConnect.handleMintRequest(makeProof({ apiKeyHead: "sk-zzzz0000-qrstuvwx" }).jwt);
  assert.equal(wrongAud.status, 403);
  assert.equal(wrongAud.body.code, "audience_mismatch");

  // 5. Expired proof is rejected with 401 proof_expired.
  const expired = cloudConnect.handleMintRequest(makeProof({ nowMs: Date.now() - 10 * 60 * 1000 }).jwt);
  assert.equal(expired.status, 401);
  assert.equal(expired.body.code, "proof_expired");

  // 6. First-QR gate on host: Mac's own workbench self-device does NOT satisfy external paired phone check.
  deviceApproval.approveDevice("mac-self-123");
  deviceApproval.setDeviceLabel("mac-self-123", "TAO Workbench (This Mac)");
  assert.equal(cloudConnect.hasExternalApprovedDevice(), false);
  const needsQr = cloudConnect.handleMintRequest(makeProof({ qrPaired: false }).jwt);
  assert.equal(needsQr.status, 403);
  assert.equal(needsQr.body.code, "first_qr_pairing_required");

  // 7. Valid proof mints responseJwt and rejects replay of the same JWT.
  const validReq = makeProof({ qrPaired: true });
  const minted = cloudConnect.handleMintRequest(validReq.jwt);
  assert.equal(minted.status, 200);
  const verified = verifyCloudMintResponseJwt(minted.body.responseJwt, hostKey.getHostPublicKeyB64(), {
    expectedHead: HEAD,
    expectedIssuer: "https://9vibe.cc",
    expectedUserId: "user-alice",
    expectedNonce: validReq.nonce,
    expectedThumbprint: clientKey.thumbprint,
    expectedDeviceId: "iphone-second",
  });
  assert.ok(verified);
  assert.equal(verified.requiresApproval, false);

  const replayed = cloudConnect.handleMintRequest(validReq.jwt);
  assert.equal(replayed.status, 401);
  assert.equal(replayed.body.code, "replay_detected");

  // 8. PoP redemption succeeds once and cannot be replayed.
  const ts = Date.now();
  const sig = signClientRedeem(clientKey, { head: HEAD, deviceId: "iphone-second", bootstrapToken: verified.bootstrapToken, ts });
  const redeemed = cloudConnect.redeemCloudBootstrap({
    deviceId: "iphone-second",
    cloudBootstrap: { token: verified.bootstrapToken, clientPublicKey: clientKey.pubB64, ts, sig },
  });
  assert.equal(redeemed.ok, true);
  assert.equal(redeemed.thumbprint, clientKey.thumbprint);
  assert.equal(redeemed.requiresApproval, false);

  const secondRedeem = cloudConnect.redeemCloudBootstrap({
    deviceId: "iphone-second",
    cloudBootstrap: { token: verified.bootstrapToken, clientPublicKey: clientKey.pubB64, ts, sig },
  });
  assert.equal(secondRedeem.ok, false);

  // 9. Bad PoP signature rejects AND burns the single-use token.
  const req2 = makeProof({ qrPaired: true });
  const minted2 = cloudConnect.handleMintRequest(req2.jwt);
  const ver2 = verifyCloudMintResponseJwt(minted2.body.responseJwt, hostKey.getHostPublicKeyB64(), {
    expectedHead: HEAD,
    expectedIssuer: "https://9vibe.cc",
    expectedUserId: "user-alice",
    expectedNonce: req2.nonce,
    expectedThumbprint: clientKey.thumbprint,
    expectedDeviceId: "iphone-second",
  });
  const badSig = signClientRedeem(wrongClientKey, { head: HEAD, deviceId: "iphone-second", bootstrapToken: ver2.bootstrapToken, ts });
  const badRedeem = cloudConnect.redeemCloudBootstrap({
    deviceId: "iphone-second",
    cloudBootstrap: { token: ver2.bootstrapToken, clientPublicKey: clientKey.pubB64, ts, sig: badSig },
  });
  assert.equal(badRedeem.ok, false);
  const goodSigAfterBad = signClientRedeem(clientKey, { head: HEAD, deviceId: "iphone-second", bootstrapToken: ver2.bootstrapToken, ts });
  assert.equal(
    cloudConnect.redeemCloudBootstrap({
      deviceId: "iphone-second",
      cloudBootstrap: { token: ver2.bootstrapToken, clientPublicKey: clientKey.pubB64, ts, sig: goodSigAfterBad },
    }).ok,
    false,
    "failed PoP burns single-use token"
  );

  // 10. Optional strict mode requireDeviceApproval = true remembers trusted thumbprint after approval.
  cloudConnect.setRequireDeviceApproval(true);
  const strictReq1 = makeProof({ qrPaired: true });
  const strictRes1 = verifyCloudMintResponseJwt(cloudConnect.handleMintRequest(strictReq1.jwt).body.responseJwt, hostKey.getHostPublicKeyB64(), {
    expectedHead: HEAD,
    expectedIssuer: "https://9vibe.cc",
    expectedUserId: "user-alice",
    expectedNonce: strictReq1.nonce,
    expectedThumbprint: clientKey.thumbprint,
    expectedDeviceId: "iphone-second",
  });
  assert.equal(strictRes1.requiresApproval, true);
  cloudConnect.trustCloudThumbprint(clientKey.thumbprint, { deviceId: "iphone-second", label: "Alice's iPhone 16" });

  const strictReq2 = makeProof({ qrPaired: true });
  const strictRes2 = verifyCloudMintResponseJwt(cloudConnect.handleMintRequest(strictReq2.jwt).body.responseJwt, hostKey.getHostPublicKeyB64(), {
    expectedHead: HEAD,
    expectedIssuer: "https://9vibe.cc",
    expectedUserId: "user-alice",
    expectedNonce: strictReq2.nonce,
    expectedThumbprint: clientKey.thumbprint,
    expectedDeviceId: "iphone-second",
  });
  assert.equal(strictRes2.requiresApproval, false, "trusted thumbprint bypasses repeat approval");

  // 11. Even if a reinstalled device previously failed TAIL proof in RAM, a verified Cloud Connect socket (provenSocket=true) is admitted.
  assert.equal(deviceAuth.submitTailProof("reinstalled-phone", "wrongtail"), false);
  deviceApproval.approveDevice("reinstalled-phone");
  const cloudGateVerdict = deviceAuth.admissionGate("reinstalled-phone", undefined, { provenSocket: true });
  assert.equal(cloudGateVerdict.decision, "admit");
});

test("end-to-end: real Backend + real relayClient + real host /api/cloud/mint + PoP redemption", async () => {
  cloudConnect.clearCloudLink();
  cloudConnect.resetCloudConnectMemoryForTests();

  const sentOtps = [];
  const backend = createBackend({
    dbFile: ":memory:",
    env: { AUTH_ISSUER: "https://9vibe.cc" },
    authOverrides: {
      customOtpSender: async ({ email, code }) => { sentOtps.push({ email, code }); return {}; },
    },
  });
  const backendPort = await backend.listen(0);
  const backendHttp = `http://127.0.0.1:${backendPort}`;

  // Register real host keys on backend.
  backend.db.raw.prepare(
    "INSERT OR REPLACE INTO sessions (machineId, apiKey, tunnelUrl, hostPublicKey, hostX25519Key, agentOnline, agentSeenAt) VALUES (?, ?, ?, ?, ?, 1, datetime('now'))"
  ).run("abcd1234", HEAD, "https://9vibe.cc", hostKey.getHostPublicKeyB64(), hostKey.getHostX25519PublicKeyB64());

  // Local HTTP server exposing the real host /api/cloud/mint handler.
  const localServer = http.createServer((req, res) => {
    if (req.method === "POST" && req.url === "/api/cloud/mint") {
      handleCloudMintPost(req, res);
      return;
    }
    res.writeHead(404);
    res.end();
  });
  await new Promise((resolve) => localServer.listen(0, "127.0.0.1", resolve));
  const localPort = localServer.address().port;

  const relay = createRelayClient({
    relayUrl: `ws://127.0.0.1:${backendPort}`,
    localPort,
    getHead: () => HEAD,
    sign: hostKey.signRelayChallenge,
    timing: { baseMs: 20, maxMs: 100, replacedMs: 200, jitter: 0 },
  });

  try {
    await relay.waitReady(3000);

    // 1. Discover relay mint public key and sign in as Alice.
    const providers = await (await fetch(`${backendHttp}/api/auth/providers`)).json();
    await fetch(`${backendHttp}/api/auth/email/start`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ email: "e2e@example.com" }),
    });
    const code = sentOtps.at(-1).code;
    const verifiedAuth = await (await fetch(`${backendHttp}/api/auth/email/verify`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ email: "e2e@example.com", code, deviceId: "mac-e2e", platform: "mac" }),
    })).json();
    const token = verifiedAuth.session.accessToken;
    const userId = verifiedAuth.user.id;

    // 2. Mac configures local cloudLink.json and links host on backend with hasPairedPhone: false.
    cloudConnect.setCloudLink({
      userId,
      issuer: providers.issuer,
      relayMintPublicKey: providers.cloudMintPublicKey,
      requireDeviceApproval: false,
    });
    const linkRes = await fetch(`${backendHttp}/api/me/hosts`, {
      method: "POST",
      headers: { "Content-Type": "application/json", Authorization: `Bearer ${token}` },
      body: JSON.stringify({ apiKeyHead: HEAD, label: "E2E Mac Studio", hasPairedPhone: false }),
    });
    assert.equal(linkRes.status, 200);

    // 3. 1st phone cannot skip QR.
    const phone2Key = newEd25519Keypair();
    const blockedRes = await fetch(`${backendHttp}/api/me/hosts/${HEAD}/connect`, {
      method: "POST",
      headers: { "Content-Type": "application/json", Authorization: `Bearer ${token}` },
      body: JSON.stringify({ deviceId: "iphone-2", deviceName: "iPhone 16 Pro", clientPublicKey: phone2Key.pubB64 }),
    });
    assert.equal(blockedRes.status, 403);
    assert.equal((await blockedRes.json()).code, "first_qr_pairing_required");

    // 4. 1st phone pairs via QR and confirms.
    const confirmRes = await fetch(`${backendHttp}/api/me/hosts/${HEAD}/confirm-qr-pair`, {
      method: "POST",
      headers: { "Content-Type": "application/json", Authorization: `Bearer ${token}` },
      body: JSON.stringify({ label: "E2E Mac Studio" }),
    });
    assert.equal(confirmRes.status, 200);

    // 5. 2nd phone connects via Cloud Connect over real relay control WS -> host /api/cloud/mint!
    const connectRes = await fetch(`${backendHttp}/api/me/hosts/${HEAD}/connect`, {
      method: "POST",
      headers: { "Content-Type": "application/json", Authorization: `Bearer ${token}` },
      body: JSON.stringify({ deviceId: "iphone-2", deviceName: "iPhone 16 Pro", clientPublicKey: phone2Key.pubB64 }),
    });
    assert.equal(connectRes.status, 200);
    const connectJson = await connectRes.json();
    assert.equal(connectJson.ok, true);
    assert.equal(connectJson.apiKeyHead, HEAD);
    assert.equal(connectJson.hostKeys.ed, hostKey.getHostPublicKeyB64());
    assert.equal(connectJson.hostKeys.x, hostKey.getHostX25519PublicKeyB64());
    assert.equal(connectJson.requiresApproval, false);
    assert.ok(connectJson.bootstrapToken.startsWith("btok_"));
    assert.ok(!JSON.stringify(connectJson).includes("mnpqrstu"), "permanent TAIL must NEVER appear in cloud response");

    // 6. 2nd phone redeems bootstrapToken with Ed25519 PoP on the host.
    const ts = Date.now();
    const sig = signClientRedeem(phone2Key, { head: HEAD, deviceId: "iphone-2", bootstrapToken: connectJson.bootstrapToken, ts });
    const redeemed = cloudConnect.redeemCloudBootstrap({
      deviceId: "iphone-2",
      cloudBootstrap: { token: connectJson.bootstrapToken, clientPublicKey: phone2Key.pubB64, ts, sig },
    });
    assert.equal(redeemed.ok, true);
    assert.equal(redeemed.deviceName, "iPhone 16 Pro");
    assert.equal(redeemed.requiresApproval, false);
  } finally {
    relay.stop();
    localServer.close();
    await backend.close();
  }
});
