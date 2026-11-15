// Live check, over HTTP against a real sandboxed host, that a one-time code's TAIL cannot be guessed for free.
// Run: node shared/tools/run-with-host.mjs --backend -- node shared/tools/pairing-oracle-live.mjs
// Needs VIBE_HOST_URL and VIBE_BACKEND_URL (set by run-with-host.mjs --backend).
import { pairingCheckOf } from "../../host/lib/tailSeal.js";

const { VIBE_HOST_URL: HOST, VIBE_BACKEND_URL: BACKEND, VIBE_HOST_X25519: X, VIBE_HOST_ED25519: ED } = process.env;
if (!HOST || !BACKEND) { console.error("run through shared/tools/run-with-host.mjs --backend"); process.exit(2); }

const post = async (path, body) => (await fetch(`${HOST}${path}`, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body ?? {}) })).json();
const verify = (body) => post("/api/verify-key", body);
let bad = 0;
const check = (name, ok, extra = "") => { if (!ok) bad++; console.log(`${ok ? "✓" : "✗"} ${name}${extra ? ` (${extra})` : ""}`); };
const mint = async () => { const r = await post("/api/key/one-time"); return { code: r.oneTimeKey, temp: r.oneTimeKey.slice(0, 6), tail: r.oneTimeKey.slice(6, 8), check: r.oneTimeKey.slice(8) }; };

// 1. The host mints the keyed check, and a client that knows the tail recomputes exactly it.
let c = await mint();
check("code is 10 characters", c.code.length === 10, c.code.replace(/./g, "*"));
check("the host's check equals the keyed check recomputed from tail + public keys", c.check === pairingCheckOf(c.tail, ED, X));

// 2. Guessing the live tail under a made-up code name: never accepted, nothing learned, code stays alive.
// (The host also delays every wrong answer, 5 free per hour and then 1 s, 2 s, ... up to 60 s, so a few guesses are enough
// to show the point; the RIGHT tail is tried first, while answers are still immediate.)
const ALPHABET = "ABCDEFGHIJKLMNPQRSTUVWXYZ123456789".split("");        // the tail alphabet (34 characters, 1156 tails)
const first = await verify({ tail: c.tail, tempKey: "STALE9" });
check("the RIGHT tail under a made-up code name is refused (no free oracle)", first.ok === false);
let accepted = 0;
for (const t of ["ZZ", "AB", "99"]) if ((await verify({ tail: t, tempKey: "STALE9" })).ok) accepted++;
check("wrong guesses under a made-up name are refused too, so the answer says nothing", accepted === 0);
const own = await verify({ tail: c.tail, tempKey: c.temp });
check("the live code is still alive and its own name with the right tail is accepted", own.ok === true);

// 3. Naming the live code and guessing wrong burns it: the right tail no longer works.
c = await mint();
const wrong = ["ZZ", "AB"].find((t) => t !== c.tail);
check("a wrong tail that names the live code is refused", (await verify({ tail: wrong, tempKey: c.temp })).ok === false);
check("and the code is burned: the right tail is refused afterwards", (await verify({ tail: c.tail, tempKey: c.temp })).ok === false);

console.log(bad ? `${bad} FAILED` : "all passed");
process.exit(bad ? 1 : 0);
