// Live check of the host's pre-login tail check (POST /api/verify-key) with a tail the BROWSER code really sealed.
// Run: node shared/tools/run-with-host.mjs -- node shared/tools/verify-key-live.mjs
// Needs VIBE_HOST_URL, VIBE_TAIL, VIBE_HOST_X25519 (set by run-with-host.mjs).
import crypto from "node:crypto";
import { sealTail } from "../../web/shared/transport/lib/tailSeal.js";

const { VIBE_HOST_URL: URL_, VIBE_TAIL: TAIL, VIBE_HOST_X25519: HOST_X } = process.env;
if (!URL_ || !TAIL || !HOST_X) { console.error("run through shared/tools/run-with-host.mjs"); process.exit(2); }

const post = async (body) => (await fetch(`${URL_}/api/verify-key`, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) })).json();
const other = crypto.generateKeyPairSync("x25519").publicKey.export({ type: "spki", format: "der" }).subarray(-32).toString("base64");

let bad = 0;
const check = async (name, body, wantOk) => {
  const t0 = Date.now(); const r = await post(body); const ok = r.ok === wantOk;
  if (!ok) bad++;
  console.log(`${ok ? "✓" : "✗"} ${name}: ok=${r.ok} (${Date.now() - t0} ms)`);
};

await check("plain right tail (unchanged behaviour)", { tail: TAIL, tempKey: null }, true);
await check("SEALED right tail", { keyTailSealed: await sealTail(TAIL, HOST_X), tempKey: null }, true);
await check("sealed WRONG tail", { keyTailSealed: await sealTail("badtail1", HOST_X), tempKey: null }, false);
await check("sealed to a DIFFERENT host key (unreadable)", { keyTailSealed: await sealTail(TAIL, other), tempKey: null }, false);
await check("malformed seal (string)", { keyTailSealed: "mnpqrstu", tempKey: null }, false);
await check("malformed seal (object, junk fields)", { keyTailSealed: { epk: "x", iv: "y", ct: "z" }, tempKey: null }, false);
await check("sealed right tail with a junk plain tail beside it: the sealed one wins", { keyTailSealed: await sealTail(TAIL, HOST_X), tail: "junkjunk", tempKey: null }, true);
await check("unreadable seal with the RIGHT plain tail beside it: not read as plain", { keyTailSealed: await sealTail(TAIL, other), tail: TAIL, tempKey: null }, false);
console.log(bad ? `${bad} FAILED` : "all passed");
process.exit(bad ? 1 : 0);
