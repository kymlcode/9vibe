package cc.ninevibe.transport

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.io.File
import java.util.Base64
import java.util.concurrent.TimeUnit

/**
 * The page script of [PortBodyShim] run by Node in a bare `vm` context with stand-ins for the web view's objects (a `fetch`,
 * `XMLHttpRequest` and form that record what they are asked). It cannot say how a real web view behaves (see the A10 notes), only
 * that the script does what it claims: records bodies through the bridge, puts the id where [PortProxy] looks for it, takes the
 * bridge out of the page, and leaves other origins alone. Skipped when `node` is not installed.
 */
class PortBodyShimTest {
    private val node: String? = listOf("/opt/homebrew/bin/node", "/usr/local/bin/node", "/usr/bin/node").firstOrNull { File(it).canExecute() }

    private val harness = """
const vm = require("vm"), fs = require("fs");
const src = fs.readFileSync(process.argv[2], "utf8");
const log = [];
const origin = "https://port-3000.testscope1.9vibe.invalid";
class FakeXhr { open(m, u) { this.m = m; this.u = u; this.h = {}; } setRequestHeader(k, v) { this.h[k] = v; } send(b) { log.push({ kind: "xhr", method: this.m, url: this.u, headers: this.h, sent: typeof b === "string" ? b : b === undefined || b === null ? null : "[object]" }); } abort() { this.aborted = true; } }
class FakeForm {
  constructor(attrs, fields) { this.attrs = attrs; this.fields = fields; }
  getAttribute(n) { return n in this.attrs ? this.attrs[n] : null; }
  setAttribute(n, v) { this.attrs[n] = String(v); }
  removeAttribute(n) { delete this.attrs[n]; }
  get action() { return new URL(this.attrs.action || "", origin + "/page").href; }
  submit() { log.push({ kind: "submit", attrs: Object.assign({}, this.attrs) }); }
}
const listeners = {};
const jar = [], cookieStoreCalls = [];
class FakeDocument { get cookie() { return jar.join("; "); } set cookie(v) { jar.push(String(v)); } }
class ServiceWorkerContainer { register() { log.push({ kind: "sw-registered" }); return Promise.resolve("registered"); } }
class CookieStore { set(a, b) { cookieStoreCalls.push(typeof a === "string" ? { name: a, value: b } : a); return Promise.resolve("set"); } }
const ctx = {
  ServiceWorkerContainer, CookieStore, FakeDocument, DOMException,
  console, URL, URLSearchParams, Headers, Request, Response, Blob, TextEncoder, btoa, Promise, Uint8Array, ArrayBuffer, WeakMap, Object, String, Array, Error, setTimeout,
  crypto: globalThis.crypto,
  location: { origin },
  Document: FakeDocument,
  document: Object.assign(new FakeDocument(), { baseURI: origin + "/page", addEventListener: (t, f) => { listeners[t] = f; } }),
  FormData: class extends FormData { constructor(form) { super(); if (form && form.fields) for (const [k, v] of form.fields) this.append(k, v); } },
  FileReader: class { readAsDataURL(b) { b.arrayBuffer().then(buf => { this.result = "data:;base64," + Buffer.from(buf).toString("base64"); this.onload(); }, e => { this.error = e; this.onerror(); }); } },
  HTMLFormElement: FakeForm,
  XMLHttpRequest: FakeXhr,
  fetch: (input, init) => { const req = new Request(input, init); log.push({ kind: "fetch", url: req.url, method: req.method, headers: Object.fromEntries(req.headers) }); return Promise.resolve("sent"); },
};
Object.defineProperty(ctx.HTMLFormElement.prototype, "action", { get: Object.getOwnPropertyDescriptor(FakeForm.prototype, "action").get, configurable: true });
const puts = [];
if (!process.env.NOBRIDGE) ctx.NineVibeBody = { put(id, type, b64) { puts.push({ id, type, text: Buffer.from(b64, "base64").toString(), b64 }); return process.env.REFUSE ? false : true; } };
ctx.window = ctx;
vm.createContext(ctx);
vm.runInContext(src, ctx);
const wait = () => new Promise(r => setTimeout(r, 30));
(async () => {
  const out = { bridgeLeft: typeof ctx.NineVibeBody };
  const sc = process.argv[3];
  if (sc === "fetch") {
    await ctx.fetch(origin + "/api", { method: "POST", body: JSON.stringify({ a: 1 }), headers: { "content-type": "application/json" } });
    await ctx.fetch("https://cdn.example.com/x", { method: "POST", body: "secret" });
    await ctx.fetch(origin + "/get");
    await ctx.fetch(origin + "/del", { method: "DELETE" });
  } else if (sc === "xhr") {
    const a = new ctx.XMLHttpRequest(); a.open("POST", origin + "/x"); a.setRequestHeader("Content-Type", "application/json"); a.send('{"b":2}');
    const b = new ctx.XMLHttpRequest(); b.open("PUT", "https://other.example/x"); b.send("zzz");
    const c = new ctx.XMLHttpRequest(); c.open("GET", origin + "/g"); c.send();
    const d = new ctx.XMLHttpRequest(); d.open("POST", origin + "/fd"); const fd = new ctx.FormData(); fd.append("k", "v"); d.send(fd);
    const e = new ctx.XMLHttpRequest(); e.open("POST", origin + "/empty"); e.send();
    const f = new ctx.XMLHttpRequest(); f.open("POST", origin + "/abort"); const fd2 = new ctx.FormData(); fd2.append("k", "v"); f.send(fd2); f.abort();
  } else if (sc === "guards") {
    try { await new ServiceWorkerContainer().register("/sw.js"); out.sw = "registered"; } catch (e) { out.sw = e.name; }
    for (const c of ["a=1", "b=2; Path=/; Domain=9vibe.invalid", "c=3;domain = .invalid", "d=4; Secure", "e=5; subdomain=x", "f=6; Max-Age=5; DOMAIN=x"]) ctx.document.cookie = c;
    out.jar = jar.slice(); out.read = ctx.document.cookie;
    const store = new CookieStore();
    out.cs = [];
    for (const call of [() => store.set("n", "v"), () => store.set({ name: "n", value: "v" }), () => store.set({ name: "n", value: "v", domain: "9vibe.invalid" }), () => store.set({ name: "n", value: "v", domain: null })]) {
      try { out.cs.push(await call()); } catch (e) { out.cs.push(e.name); }
    }
    out.csCalls = cookieStoreCalls.length;
  } else if (sc === "form") {
    const form = new FakeForm({ method: "post", action: "/login?next=1#top" }, [["user", "a b"], ["pw", "é&="]]);
    const ev = { target: form, defaultPrevented: false, submitter: null, preventDefault() { this.defaultPrevented = true; } };
    listeners.submit(ev);
    out.prevented = ev.defaultPrevented;
    const get = new FakeForm({ method: "get", action: "/s" }, [["q", "1"]]);
    const ev2 = { target: get, defaultPrevented: false, preventDefault() { this.defaultPrevented = true; } };
    listeners.submit(ev2); out.getPrevented = ev2.defaultPrevented;
    const away = new FakeForm({ method: "post", action: "https://other.example/in" }, [["q", "1"]]);
    const ev3 = { target: away, defaultPrevented: false, preventDefault() { this.defaultPrevented = true; } };
    listeners.submit(ev3); out.awayPrevented = ev3.defaultPrevented;
    const js = new FakeForm({ method: "post", action: "/js" }, [["x", "1"]]);
    ctx.HTMLFormElement.prototype.submit.call(js);
    out.jsAttrs = js.attrs;
  }
  await wait();
  out.log = log; out.puts = puts;
  console.log(JSON.stringify(out));
})();
"""

    private fun run(scenario: String, refuse: Boolean = false, noBridge: Boolean = false): JSONObject {
        assumeTrue("node is not installed", node != null)
        val dir = java.nio.file.Files.createTempDirectory("shim").toFile()
        try {
            val script = File(dir, "shim.js").apply { writeText(PortBodyShim.script()) }
            val h = File(dir, "harness.js").apply { writeText(harness) }
            val pb = ProcessBuilder(node, h.path, script.path, scenario).redirectErrorStream(true)
            if (refuse) pb.environment()["REFUSE"] = "1"
            if (noBridge) pb.environment()["NOBRIDGE"] = "1"
            val p = pb.start()
            val text = p.inputStream.bufferedReader().readText()
            assertTrue("node did not finish", p.waitFor(30, TimeUnit.SECONDS))
            assertEquals(text, 0, p.exitValue())
            return JSONObject(text.trim().lines().last())
        } finally { dir.deleteRecursively() }
    }

    private fun JSONObject.entries(kind: String) = (0 until getJSONArray("log").length()).map { getJSONArray("log").getJSONObject(it) }.filter { it.getString("kind") == kind }
    private fun JSONObject.puts() = (0 until getJSONArray("puts").length()).map { getJSONArray("puts").getJSONObject(it) }

    @Test fun theBridgeIsTakenOutOfThePageAtOnce() {
        val out = run("none")
        assertEquals("undefined", out.getString("bridgeLeft"))
    }

    @Test fun serviceWorkersCannotBeRegisteredAndWiderCookiesAreIgnoredWithOrWithoutTheBridge() {
        for (noBridge in listOf(false, true)) {
            val out = run("guards", noBridge = noBridge)
            assertEquals("SecurityError", out.getString("sw"))
            assertEquals(0, out.entries("sw-registered").size)
            val jar = out.getJSONArray("jar")
            assertEquals(listOf("a=1", "d=4; Secure", "e=5; subdomain=x"), (0 until jar.length()).map { jar.getString(it) })
            assertEquals("a=1; d=4; Secure; e=5; subdomain=x", out.getString("read"))
            assertEquals(listOf("set", "set", "TypeError", "set"), (0 until out.getJSONArray("cs").length()).map { out.getJSONArray("cs").getString(it) })
            assertEquals(3, out.getInt("csCalls"))
        }
    }

    @Test fun theIdsFollowTheShapeTheStoreAccepts() {
        val out = run("fetch")
        assertTrue(out.puts().isNotEmpty())
        for (p in out.puts()) assertTrue(p.getString("id"), BodyStore.ID.matches(p.getString("id")))
    }

    @Test fun fetchRecordsItsBodyAndSendsTheIdInTheHeader() {
        val out = run("fetch")
        val puts = out.puts()
        assertEquals(2, puts.size)                                        // the POST and the (empty) DELETE; not the other origin, not the GET
        assertEquals("{\"a\":1}", puts[0].getString("text")); assertEquals("application/json", puts[0].getString("type"))
        assertEquals("", puts[1].getString("text"))
        val fetches = out.entries("fetch")
        assertEquals(listOf("/api", "https://cdn.example.com/x", "/get", "/del"), fetches.map { it.getString("url").removePrefix("https://port-3000.testscope1.9vibe.invalid") })
        assertEquals(puts[0].getString("id"), fetches[0].getJSONObject("headers").getString(BodyStore.HEADER))
        assertEquals("POST", fetches[0].getString("method"))
        assertFalse("the id must never go to another origin", fetches[1].getJSONObject("headers").has(BodyStore.HEADER))
        assertFalse(fetches[2].getJSONObject("headers").has(BodyStore.HEADER))
        assertEquals(puts[1].getString("id"), fetches[3].getJSONObject("headers").getString(BodyStore.HEADER))
    }

    @Test fun aRefusedBodyLeavesTheRequestWithoutAnId() {
        val out = run("fetch", refuse = true)
        val fetches = out.entries("fetch")
        assertEquals(4, fetches.size)
        assertFalse(fetches[0].getJSONObject("headers").has(BodyStore.HEADER))
    }

    @Test fun xhrRecordsStringsAndFormsAndSkipsOtherOriginsAndGets() {
        val out = run("xhr")
        val xhr = out.entries("xhr")
        val byUrl = xhr.associateBy { it.getString("url") }
        val base = "https://port-3000.testscope1.9vibe.invalid"
        val a = byUrl.getValue("$base/x")
        assertEquals("{\"b\":2}", a.getString("sent"))
        assertTrue(a.getJSONObject("headers").has(BodyStore.HEADER))
        val rec = out.puts().first { it.getString("id") == a.getJSONObject("headers").getString(BodyStore.HEADER) }
        assertEquals("{\"b\":2}", rec.getString("text")); assertEquals("application/json", rec.getString("type"))
        assertFalse(byUrl.getValue("https://other.example/x").getJSONObject("headers").has(BodyStore.HEADER))
        assertFalse(byUrl.getValue("$base/g").getJSONObject("headers").has(BodyStore.HEADER))
        // FormData is read first, then sent: multipart body with its boundary type.
        val fd = byUrl.getValue("$base/fd")
        val fdRec = out.puts().first { it.getString("id") == fd.getJSONObject("headers").getString(BodyStore.HEADER) }
        assertTrue(fdRec.getString("type"), fdRec.getString("type").startsWith("multipart/form-data; boundary="))
        assertTrue(fdRec.getString("text").contains("name=\"k\"") && fdRec.getString("text").contains("\r\n\r\nv\r\n"))
        // No body at all still records an (empty) body, so the proxy can tell it from a lost one.
        val empty = byUrl.getValue("$base/empty")
        val emptyRec = out.puts().first { it.getString("id") == empty.getJSONObject("headers").getString(BodyStore.HEADER) }
        assertEquals("", emptyRec.getString("text"))
        // An aborted request is not sent late.
        assertFalse(byUrl.containsKey("$base/abort"))
    }

    @Test fun aFormPostIsRecordedAndSubmittedWithTheIdInItsAddress() {
        val out = run("form")
        assertTrue(out.getBoolean("prevented"))                           // the original submission is held back and redone
        assertFalse(out.getBoolean("getPrevented")); assertFalse(out.getBoolean("awayPrevented"))
        val puts = out.puts()
        val login = puts.first { it.getString("type").startsWith("application/x-www-form-urlencoded") }
        assertEquals("user=a+b&pw=%C3%A9%26%3D", login.getString("text"))
        val submits = out.entries("submit")
        val first = submits.first().getJSONObject("attrs")
        assertEquals("https://port-3000.testscope1.9vibe.invalid/login?next=1&${PortBodyShim.PARAM}=${login.getString("id")}", first.getString("action"))
        assertEquals("post", first.getString("method"))
        // The form's own attributes are put back afterwards (the live object is logged as a copy, so check the js one below).
        val js = out.getJSONObject("jsAttrs")
        assertEquals("post", js.getString("method"))
        assertNotNull(submits.size)
        assertEquals(2, submits.size)                                      // the event form and the form.submit() form
        assertTrue(submits[1].getJSONObject("attrs").getString("action").startsWith("https://port-3000.testscope1.9vibe.invalid/js?${PortBodyShim.PARAM}="))
    }
}
