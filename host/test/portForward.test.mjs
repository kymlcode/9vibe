// Security & functional tests for Stage 3 loopback-only HTTP port forwarding.
// Run: node host/test/portForward.test.mjs

import { EventEmitter } from "node:events";
import http from "node:http";
import {
  MAX_RESPONSE_BODY_BYTES,
  parseMethod,
  parsePath,
  parseValidPort,
  sanitizeAllowList,
  validateRedirectLocation,
} from "../features/portForward/portForwardPolicy.js";
import { setupPortForwardHandlers } from "../features/portForward/portForwardSocket.js";

let pass = 0, fail = 0;
const test = async (name, fn) => {
  try { await fn(); pass++; console.log(`  ok  ${name}`); }
  catch (e) { fail++; console.error(`  FAIL  ${name}\n    ${e.message}`); }
};
const assert = (c, m) => { if (!c) throw new Error(m || "assert"); };
const eq = (a, b, m) => assert(JSON.stringify(a) === JSON.stringify(b), `${m || "not equal"}: ${JSON.stringify(a)} vs ${JSON.stringify(b)}`);

function emitAck(emitter, event, payload) {
  return new Promise((resolve) => {
    emitter.emit(event, payload, resolve);
  });
}

// MARK: pure security policy tests

await test("parseValidPort enforces 1024..65535 and refuses the host control port", () => {
  assert(parseValidPort(3000, 2308).ok);
  assert(parseValidPort("5173", 2308).ok);
  assert(!parseValidPort(80, 2308).ok, "privileged port refused");
  assert(!parseValidPort(1023, 2308).ok);
  assert(!parseValidPort(65536, 2308).ok);
  assert(!parseValidPort(2308, 2308).ok, "own host control port refused");
  assert(!parseValidPort("3000abc", 2308).ok);
  assert(!parseValidPort(NaN, 2308).ok);
  assert(!parseValidPort(null, 2308).ok);
});

await test("parsePath accepts relative paths and refuses protocol-relative or CRLF injection", () => {
  eq(parsePath(undefined), { ok: true, path: "/" });
  eq(parsePath("/api/items?a=1"), { ok: true, path: "/api/items?a=1" });
  assert(!parsePath("//evil.com/steal").ok, "protocol-relative blocked");
  assert(!parsePath("/\\evil.com").ok, "backslash trick blocked");
  assert(!parsePath("http://127.0.0.1:3000/").ok, "absolute URL blocked");
  assert(!parsePath("/foo\r\nHost: evil.com").ok, "CRLF injection blocked");
  assert(!parsePath("/foo\0bar").ok, "NUL blocked");
});

await test("parseMethod allows standard HTTP verbs and rejects arbitrary ones", () => {
  eq(parseMethod(undefined), { ok: true, method: "GET" });
  eq(parseMethod("post"), { ok: true, method: "POST" });
  assert(!parseMethod("CONNECT").ok);
  assert(!parseMethod("TRACE").ok);
  assert(!parseMethod(42).ok);
});

await test("validateRedirectLocation permits only same-port loopback http redirects", () => {
  eq(validateRedirectLocation("/login?next=/app", 3000), { ok: true, path: "/login?next=/app" });
  eq(validateRedirectLocation("http://127.0.0.1:3000/dash", 3000), { ok: true, path: "/dash" });
  eq(validateRedirectLocation("http://localhost:3000/home#top", 3000), { ok: true, path: "/home#top" });

  // Security controls — all of these MUST be blocked:
  assert(!validateRedirectLocation("https://example.com/phish", 3000).ok, "off-machine HTTPS blocked");
  assert(!validateRedirectLocation("http://169.254.169.254/latest/meta-data/", 3000).ok, "cloud metadata IP blocked");
  assert(!validateRedirectLocation("http://192.168.1.1/admin", 3000).ok, "LAN IP blocked");
  assert(!validateRedirectLocation("http://127.0.0.1:2308/api/device/approve", 3000).ok, "cross-port to host control blocked");
  assert(!validateRedirectLocation("http://127.0.0.1:4000/other", 3000).ok, "cross-port loopback blocked");
  assert(!validateRedirectLocation("file:///etc/passwd", 3000).ok, "file scheme blocked");
  assert(!validateRedirectLocation("//evil.com/x", 3000).ok, "protocol-relative off-machine blocked");
});

await test("sanitizeAllowList dedupes, sorts, caps, and drops invalid or host control port", () => {
  eq(sanitizeAllowList([5173, 3000, 2308, 80, 3000, "8080", "bad"], 2308), [3000, 5173, 8080]);
});

// MARK: live loopback HTTP server tests

const server = http.createServer((req, res) => {
  if (req.url === "/hello") {
    res.writeHead(200, { "content-type": "text/html; charset=utf-8", "x-custom": "ok" });
    res.end("<h1>Hello 9Vibe</h1>");
    return;
  }
  if (req.url === "/echo" && req.method === "POST") {
    const chunks = [];
    req.on("data", (c) => chunks.push(c));
    req.on("end", () => {
      res.writeHead(201, { "content-type": "application/json" });
      res.end(JSON.stringify({ received: Buffer.concat(chunks).toString("utf8"), hdr: req.headers["x-test"] || null }));
    });
    return;
  }
  if (req.url === "/redirect-same") {
    res.writeHead(302, { location: "/hello" });
    res.end();
    return;
  }
  if (req.url === "/redirect-external") {
    res.writeHead(302, { location: "https://example.com/escape" });
    res.end();
    return;
  }
  if (req.url === "/redirect-host-port") {
    res.writeHead(302, { location: "http://127.0.0.1:2308/api/sessions" });
    res.end();
    return;
  }
  if (req.url === "/too-big") {
    res.writeHead(200, { "content-type": "application/octet-stream" });
    res.end(Buffer.alloc(MAX_RESPONSE_BODY_BYTES + 1024, 0x61));
    return;
  }
  res.writeHead(404);
  res.end("not found");
});

await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
const testPort = server.address().port;

try {
  let stored = {};
  const bus = new EventEmitter();
  setupPortForwardHandlers(bus, {
    loadSettings: () => stored,
    saveSettings: (patch) => { stored = { ...stored, ...patch }; return stored; },
    getHostPort: () => 2308,
  });

  await test("unallowed port is strictly refused until added to allow-list", async () => {
    const refused = await emitAck(bus, "port:fetch", { port: testPort, path: "/hello" });
    assert(!refused.ok && refused.error.includes("allow-list"), JSON.stringify(refused));

    const hostRefused = await emitAck(bus, "port:allow", { port: 2308 });
    assert(!hostRefused.ok, "cannot allow host control port");

    const allowed = await emitAck(bus, "port:allow", { port: testPort });
    assert(allowed.ok && allowed.ports.includes(testPort));

    const listed = await emitAck(bus, "port:list", {});
    assert(listed.ok && listed.statuses.some((s) => s.port === testPort && s.listening === true), JSON.stringify(listed));
  });

  await test("GET and POST over loopback return exact status, headers, and body", async () => {
    const getRes = await emitAck(bus, "port:fetch", { port: testPort, path: "/hello" });
    assert(getRes.ok && getRes.status === 200, JSON.stringify(getRes));
    eq(Buffer.from(getRes.bodyBase64, "base64").toString("utf8"), "<h1>Hello 9Vibe</h1>");
    eq(getRes.headers["x-custom"], "ok");

    const postRes = await emitAck(bus, "port:fetch", {
      port: testPort,
      method: "POST",
      path: "/echo",
      headers: { "x-test": "abc", host: "evil.com" },
      body: "ping-payload",
    });
    assert(postRes.ok && postRes.status === 201, JSON.stringify(postRes));
    eq(JSON.parse(Buffer.from(postRes.bodyBase64, "base64").toString("utf8")), { received: "ping-payload", hdr: "abc" });
  });

  await test("same-port redirect is rewritten safely; external and cross-port redirects are blocked", async () => {
    const same = await emitAck(bus, "port:fetch", { port: testPort, path: "/redirect-same" });
    assert(same.ok && same.status === 302 && same.redirectPath === "/hello", JSON.stringify(same));

    const ext = await emitAck(bus, "port:fetch", { port: testPort, path: "/redirect-external" });
    assert(!ext.ok && ext.blocked === true && ext.error.includes("Off-machine"), JSON.stringify(ext));

    const cross = await emitAck(bus, "port:fetch", { port: testPort, path: "/redirect-host-port" });
    assert(!cross.ok && cross.blocked === true && cross.error.includes("Cross-port"), JSON.stringify(cross));
  });

  await test("oversized response (>4 MiB) is rejected without buffering infinitely", async () => {
    const big = await emitAck(bus, "port:fetch", { port: testPort, path: "/too-big" });
    assert(!big.ok && big.error.includes("too large"), JSON.stringify(big));
  });

  await test("disallow removes port and subsequent fetch is refused again", async () => {
    const rm = await emitAck(bus, "port:disallow", { port: testPort });
    assert(rm.ok && !rm.ports.includes(testPort));
    const after = await emitAck(bus, "port:fetch", { port: testPort, path: "/hello" });
    assert(!after.ok);
  });

  await test("malformed payloads never throw", async () => {
    for (const bad of [null, undefined, "str", 123, []]) {
      const r1 = await emitAck(bus, "port:fetch", bad);
      assert(!r1.ok);
      const r2 = await emitAck(bus, "port:allow", bad);
      assert(!r2.ok);
    }
  });
} finally {
  server.close();
}

console.log(`\nportForward.test.mjs: ${pass} passed, ${fail} failed`);
if (fail > 0) process.exit(1);
