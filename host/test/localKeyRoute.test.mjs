// GET /api/key/local: this computer's own app gets the current key and the host's public keys; nobody else does.
// Run: node shared/tools/run-tests.mjs . host --only localKeyRoute
import { test, before, after } from "node:test";
import assert from "node:assert/strict";
import { createServer } from "node:http";
import { createRouter } from "../lib/router.js";
import { handleLocalKey } from "../api/key.js";
import { saveKey } from "../cli/utils/state.js";
import { getHostPublicKeyB64, getHostX25519PublicKeyB64 } from "../lib/hostKey.js";

const KEY = "sk-abcd1234-qrstuvwx-mnpqrstu";
let server, base;

before(async () => {
  const routes = [{ path: "/api/key/local", method: "GET", handler: handleLocalKey }];
  server = createServer(createRouter(routes, { fallback: (req, res) => { res.writeHead(404); res.end(); } }));
  await new Promise((r) => server.listen(0, "127.0.0.1", r));
  base = `http://127.0.0.1:${server.address().port}`;
});

after(() => server.close());

test("no key yet is a 404, not an empty key", async () => {
  assert.equal((await fetch(`${base}/api/key/local`)).status, 404);
});

test("the current key with the host's public keys, also after it was changed", async () => {
  for (const key of [KEY, "sk-abcd1234-otherkey-abcdefgh"]) {
    saveKey("abcd1234", key, "Default");
    const res = await fetch(`${base}/api/key/local`);
    assert.equal(res.status, 200);
    assert.equal(res.headers.get("cache-control"), "no-store");
    assert.deepEqual(await res.json(), { key, hostPublicKey: getHostPublicKeyB64(), hostX25519Key: getHostX25519PublicKeyB64() });
  }
});

test("a web page and a request through the tunnel are refused", async () => {
  for (const headers of [{ Origin: "https://evil.com" }, { "cf-connecting-ip": "203.0.113.9" }]) {
    const res = await fetch(`${base}/api/key/local`, { headers });
    assert.equal(res.status, 403);
    assert.ok(!(await res.text()).includes("sk-"), "the key went out anyway");
  }
});
