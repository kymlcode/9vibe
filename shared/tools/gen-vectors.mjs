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
const { unsealTail, hostFp2Of } = await load("host/lib/tailSeal.js");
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

const big = { event: "blob", args: [crypto.createHash("sha256").update("frag").digest()] };
const fragFrames = codec.encodeFragments(big, 192 + 16, "frag-1");
const fragments = { maxBytes: 208, fragId: "frag-1", envelope: { event: "blob", argBytesHex: big.args[0].toString("hex") }, framesHex: fragFrames.map((f) => f.toString("hex")) };

mkdirSync(outDir, { recursive: true });
writeFileSync(path.join(outDir, "tailseal.json"), JSON.stringify(tailSeal, null, 2) + "\n");
writeFileSync(path.join(outDir, "codec.json"), JSON.stringify({ frames, fragments }, null, 2) + "\n");
console.log(`wrote ${tailSeal.cases.length} tailseal cases, ${frames.length} codec frames, ${fragFrames.length} fragments -> ${outDir}`);
