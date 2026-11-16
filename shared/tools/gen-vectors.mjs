// Generates golden vectors for the Swift port from a Node implementation of the protocol.
// usage: node gen-vectors.mjs <implRoot> <outDir>   (run from outside the tree; implRoot = repo root with host/)
//   upstream baseline -> shared/vectors/upstream   (regression baseline, upstream's HKDF info)
//   9vibe tree        -> shared/vectors/9vibe       (what the Swift client must match)
// Deterministic: fixed key seeds and IVs, so the output is stable and diffable.
import crypto from "node:crypto";
import { mkdirSync, readFileSync, writeFileSync } from "node:fs";
import path from "node:path";
import { pathToFileURL } from "node:url";

const [upstreamRoot, outDir] = process.argv.slice(2);
if (!upstreamRoot || !outDir) {
  console.error("usage: node gen-vectors.mjs <upstreamRoot> <outDir>");
  process.exit(2);
}

const load = (rel) => import(pathToFileURL(path.join(path.resolve(upstreamRoot), rel)).href);
const { unsealTail, hostFp2Of, pairingCheckOf, PAIRING_CHECK_LABEL } = await load("host/lib/tailSeal.js");
const codec = await load("host/transport/codec.js");

const X25519_PKCS8 = Buffer.from("302e020100300506032b656e04220420", "hex");
const ED25519_PKCS8 = Buffer.from("302e020100300506032b657004220420", "hex");
const seed = (label) => crypto.createHash("sha256").update(label).digest();
const privOf = (prefix, s) => crypto.createPrivateKey({ key: Buffer.concat([prefix, s]), format: "der", type: "pkcs8" });
const rawPub = (priv) => crypto.createPublicKey(priv).export({ type: "spki", format: "der" }).subarray(-32);

// The HKDF info string is brand-bearing, so it is read from the implementation under
// test rather than hardcoded: pointing this at upstream or at 9vibe yields vectors
// that match that implementation byte for byte (checked below via its own unsealTail).
const UPSTREAM_INFO = /HKDF_INFO\s*=\s*"([^"]+)"/.exec(readFileSync(path.join(path.resolve(upstreamRoot), "host/lib/tailSeal.js"), "utf8"))?.[1];
if (!UPSTREAM_INFO) throw new Error("could not read HKDF_INFO from host/lib/tailSeal.js");

function sealWith({ tail, hostPriv, ephPriv, iv, info }) {
  const hostPub = rawPub(hostPriv);
  const epk = rawPub(ephPriv);
  const hostPubKey = crypto.createPublicKey(hostPriv);
  const shared = crypto.diffieHellman({ privateKey: ephPriv, publicKey: hostPubKey });
  const key = Buffer.from(crypto.hkdfSync("sha256", shared, Buffer.concat([epk, hostPub]), Buffer.from(info), 32));
  const c = crypto.createCipheriv("aes-256-gcm", key, iv);
  const ct = Buffer.concat([c.update(tail, "utf8"), c.final(), c.getAuthTag()]);
  return { shared, key, sealed: { epk: epk.toString("base64"), iv: iv.toString("base64"), ct: ct.toString("base64") } };
}

const hostPriv = privOf(X25519_PKCS8, seed("vector-host-x25519"));
const edPub = rawPub(privOf(ED25519_PKCS8, seed("vector-host-ed25519")));

const tailSeal = {
  info: UPSTREAM_INFO,
  hostX25519PrivRaw: seed("vector-host-x25519").toString("base64"),
  hostX25519Pub: rawPub(hostPriv).toString("base64"),
  hostEd25519Pub: edPub.toString("base64"),
  hostFp2: hostFp2Of(edPub.toString("base64"), rawPub(hostPriv).toString("base64")),
  cases: []
};

for (const [name, tail] of [["ascii", "mnpqrstu"], ["utf8", "密钥-tail-✓"], ["long", "x".repeat(200)]]) {
  const ephSeed = seed(`vector-eph-${name}`);
  const ephPriv = privOf(X25519_PKCS8, ephSeed);
  const iv = seed(`vector-iv-${name}`).subarray(0, 12);
  const { shared, key, sealed } = sealWith({ tail, hostPriv, ephPriv, iv, info: UPSTREAM_INFO });
  // Proof that this generator is byte-compatible with the real implementation.
  const opened = unsealTail(sealed, hostPriv);
  if (opened !== tail) throw new Error(`upstream unseal mismatch for case ${name}`);
  tailSeal.cases.push({
    name, tail, ephPrivRaw: ephSeed.toString("base64"), sharedHex: shared.toString("hex"), keyHex: key.toString("hex"), sealed
  });
}

const buf = (...b) => Buffer.from(b);
const envelopes = [
  { name: "plain", envelope: { event: "ping", args: [], ackId: null } },
  { name: "withBufferAndAck", envelope: { event: "terminal:data", args: [{ id: 1, data: buf(1, 2, 3, 255) }, "x"], ackId: 7 } },
  { name: "nestedBuffers", envelope: { event: "file:chunk", args: [[buf(9, 8), { inner: buf(7) }], { n: 1 }], ackId: null } }
];
const frames = envelopes.map(({ name, envelope }) => {
  const frame = codec.encodeFrame(envelope);
  const back = codec.decodeFrame(frame);
  if (back.event !== envelope.event) throw new Error(`codec roundtrip failed for ${name}`);
  return { name, envelope: JSON.parse(codec.encode(envelope)), v1Text: codec.encode(envelope), v2FrameHex: frame.toString("hex") };
});

// 400 deterministic bytes against a 256-byte limit: the frame (~460 B) must really be sliced
// (64 B per slice after the 192 B header reserve). An earlier version used 32 bytes, fit in one
// frame, and silently tested nothing, so this now fails loudly if it ever stops fragmenting.
const FRAG_MAX_BYTES = 192 + 64;
const bigBytes = Buffer.concat(Array.from({ length: 13 }, (_, i) => crypto.createHash("sha256").update(`frag${i}`).digest())).subarray(0, 400);
const big = { event: "blob", args: [bigBytes] };
const fragFrames = codec.encodeFragments(big, FRAG_MAX_BYTES, "frag-1");
if (!fragFrames || fragFrames.length < 4) throw new Error(`fragment vector is not fragmented (${fragFrames?.length} frames)`);
// Prove the Node reassembler rebuilds the original from these exact frames, in a shuffled order.
{
  const re = codec.createReassembler();
  let done = null;
  for (const f of [...fragFrames].reverse()) done = re.push(codec.decodeFrame(f)) || done;
  if (!done || done.event !== "blob" || !Buffer.from(done.args[0]).equals(bigBytes)) throw new Error("upstream reassembly of the fragment vector failed");
}
const fragments = { maxBytes: FRAG_MAX_BYTES, fragId: "frag-1", envelope: { event: "blob", argBytesHex: bigBytes.toString("hex") }, framesHex: fragFrames.map((f) => f.toString("hex")) };

// API keys: generated by the host's own generator, judged by its own validators. Swift must agree on every row.
const apiKeyMod = await load("host/cli/utils/apiKey.js");
const machineChars = "abcdefghijklmnopqrstuvwxyz0123456789";
const rnd = (n, set) => Array.from({ length: n }, () => set[crypto.randomInt(set.length)]).join("");
const validKeys = Array.from({ length: 150 }, () => apiKeyMod.generateApiKeyV2(rnd(8, machineChars)));
const invalidKeys = [
  "", "sk-", "sk-abcd1234", "sk-abcd1234-qrstuvwx-mnpqrstu-extra", "sk-abcd123-qrstuvwx-mnpqrstu", "sk-abcd1234-qrstuvw-mnpqrstu",
  "sk-abcd1234-qrstuvwx-mnpqrst", "sk-abcd1234-qrstuvwo-mnpqrstu", "sk-abcd1234-qrstuv0x-mnpqrstu", "pk-abcd1234-qrstuvwx-mnpqrstu",
  "sk-abcd1234-abcd-0123ab", "sk--qrstuvwx-mnpqrstu", "sk-ABCD1234-qrstuvwx-mnpqrstu", "sk-abcd1234-qrstuvwx-mnpqrst!",
];
const rows = [...validKeys, ...validKeys.slice(0, 40).map((k) => k.split("-").slice(0, 3).join("-")), ...invalidKeys].map((key) => {
  const ok = apiKeyMod.isApiKeyV2(key) || /^sk-[a-z0-9]{8}-[a-np-z1-9]{8}$/.test(key);
  return { key, valid: ok, head: ok ? apiKeyMod.headOf(key) : null, tail: ok ? apiKeyMod.tailOf(key) : null };
});
if (rows.filter((r) => r.valid).length !== validKeys.length + 40) throw new Error("host validators disagree with the generator");

// Pairing input: what a person types, pastes or scans -> { tempKey, tail?, fp2? } or null. The expected value of every row is
// whatever the WEB client's own parser returns, and the codes are minted by the HOST's own generators, so Swift is checked
// against the two implementations it must agree with. (Against the upstream baseline the 10-character rows come out null.)
const { parsePairingInput } = await load("web/features/hosts/lib/parsePairingInput.js");
const { generatePairingTail } = await load("host/lib/pairingCode.js");
const tempAlphabet = "ABCDEFGHIJKLMNPQRSTUVWXYZ123456789";
const pairingInputs = [
  "ABCDEFxy", "ABCDEF-xy", "ABCDEFXYRP", "abcdefxyrp", "  ABCDEF-XY-RP \n", "ABCDEF-XYRP", "ABCDEFXY-RP",
  "https://9vibe.cc/login?k=ABCDEF#ABCDEFXYRP", "https://9vibe.cc/login?k=ABCDEF#ABCDEFxy", "#ABCDEFXYRP",
  "https://9vibe.cc/login?k=ABCDEF", "https://9vibe.cc/login?k=ABCDEF&x=1", "https://9vibe.cc/login?x=1&k=abcdef", "ABCDEF", "abcdef",
  "ABCDEFXYIO", "ABCDEFXY01", "ABCDEFXYIR", "ABCDEFXYRI", "ABCDEFXYR1", "ABCDEFXYOR", "ABCDEFXYRO", "ABCDEFXY1R", "ABCDEFXY0R", "ABCDEFXYir", "ABCDEFXYRP-", "-ABCDEFXYRP", "ABCDEF---XY", "ABCDEFIOXY", "ABCDEF-IO", "ABCDEFXYR", "ABCDEFXYRPQ", "ABCDE0XY", "ABCDEFGH1", "", "   ", "sk-abcd1234-qrstuvwx-mnpqrstu",
  "https://9vibe.cc/login?k=ABCDE#ABCDEFXYRP", "https://9vibe.cc/login#ABCDEFXYRP", "ABCDEF XY RP", "ABCDEF\tXY", "ABCDEF--XY"
];
for (let i = 0; i < 150; i++) {
  const temp = Array.from({ length: 6 }, () => tempAlphabet[crypto.randomInt(tempAlphabet.length)]).join("");
  const fp = hostFp2Of(crypto.randomBytes(32).toString("base64"), crypto.randomBytes(32).toString("base64"));
  const code = `${temp}${generatePairingTail()}${fp}`;
  pairingInputs.push(code, code.toLowerCase(), `${code.slice(0, 6)}-${code.slice(6, 8)}-${code.slice(8)}`, `https://9vibe.cc/login?k=${temp}#${code}`);
}
const pairing = { rows: pairingInputs.map((input) => ({ input, parsed: parsePairingInput(input) })) };

// Pairing check (keyed with the code's tail): deterministic, so this file is stable and can be copied alone.
// Only the 9vibe tree has it; the upstream baseline has no such function.
const pairingCheck = typeof pairingCheckOf === "function" ? (() => {
  const ed = edPub.toString("base64"), x = rawPub(hostPriv).toString("base64");
  const otherX = rawPub(privOf(X25519_PKCS8, seed("vector-other-x25519"))).toString("base64");
  const rows = [];
  for (const tail of ["AB", "XY", "MP", "29", "ZZ", "A2", "2A", "KQ"]) rows.push({ name: `tail ${tail}`, tail, ed, x, check: pairingCheckOf(tail, ed, x) });
  rows.push({ name: "lower-case tail = upper-case tail", tail: "xy", ed, x, check: pairingCheckOf("xy", ed, x) });
  rows.push({ name: "other sealing key", tail: "XY", ed, x: otherX, check: pairingCheckOf("XY", ed, otherX) });
  rows.push({ name: "keys swapped", tail: "XY", ed: x, x: ed, check: pairingCheckOf("XY", x, ed) });
  return { label: PAIRING_CHECK_LABEL, rows };
})() : null;

// Relay control-leg proof (docs/relay-design.md): Ed25519 over "9vibe-relay-v1|<len>:<head><len>:<nonce>". Ed25519 is
// deterministic, so the file is stable. The payload is written here from the SPEC, not by calling the host or backend code:
// both of them are checked against it (host/test/relayClient.test.mjs, backend/test/relay.test.mjs).
const relayEdPriv = privOf(ED25519_PKCS8, seed("vector-host-ed25519"));
const relayField = (v) => `${String(v).length}:${v}`;
const relaySign = (label, head, nonce) => crypto.sign(null, Buffer.from(`${label}|${relayField(head)}${relayField(nonce)}`, "utf8"), relayEdPriv).toString("base64");
const relayHead = "sk-abcd1234-qrstuvwx";
const relayNonce = crypto.createHash("sha256").update("vector-relay-nonce").digest().toString("base64url");
const relayProof = {
  label: "9vibe-relay-v1",
  ed: edPub.toString("base64"),
  rows: [
    { name: "valid", head: relayHead, nonce: relayNonce, sig: relaySign("9vibe-relay-v1", relayHead, relayNonce), valid: true },
    { name: "another head", head: "sk-wxyz5678-mnpqrstu".slice(0, 20), nonce: relayNonce, sig: relaySign("9vibe-relay-v1", relayHead, relayNonce), valid: false },
    { name: "another nonce", head: relayHead, nonce: relayNonce.slice(1) + "A", sig: relaySign("9vibe-relay-v1", relayHead, relayNonce), valid: false },
    { name: "signed under the session-mutation label", head: relayHead, nonce: relayNonce, sig: relaySign("9vibe-session-v1", relayHead, relayNonce), valid: false },
    { name: "fields not length-prefixed", head: relayHead, nonce: relayNonce, sig: crypto.sign(null, Buffer.from(`9vibe-relay-v1|${relayHead}${relayNonce}`, "utf8"), relayEdPriv).toString("base64"), valid: false },
    { name: "empty signature", head: relayHead, nonce: relayNonce, sig: "", valid: false },
  ],
};

mkdirSync(outDir, { recursive: true });
writeFileSync(path.join(outDir, "relayproof.json"), JSON.stringify(relayProof, null, 1) + "\n");
if (pairingCheck) writeFileSync(path.join(outDir, "pairingcheck.json"), JSON.stringify(pairingCheck, null, 1) + "\n");
writeFileSync(path.join(outDir, "pairing.json"), JSON.stringify(pairing, null, 1) + "\n");
writeFileSync(path.join(outDir, "apikeys.json"), JSON.stringify({ rows }, null, 1) + "\n");
writeFileSync(path.join(outDir, "tailseal.json"), JSON.stringify(tailSeal, null, 2) + "\n");
writeFileSync(path.join(outDir, "codec.json"), JSON.stringify({ frames, fragments }, null, 2) + "\n");
console.log(`wrote ${tailSeal.cases.length} tailseal cases, ${frames.length} codec frames, ${fragFrames.length} fragments -> ${outDir}`);
