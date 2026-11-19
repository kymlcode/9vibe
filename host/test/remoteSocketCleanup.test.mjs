// The REAL setupRemoteHandlers (host/features/remote/remoteSocket.js) driven with a fake socket and a stubbed robot:
// a button a phone held is let go when its connection ends, the cleanup follows the RTC grace rule, and a socket that is
// already dead (or dies while the modules load) leaves nothing registered behind. The stubs (remoteSocketStubs.mjs) replace
// robotjs, node-screenshots, the clipboard reader and the display waker, so nothing here touches the real machine.
//
// Run: node host/test/remoteSocketCleanup.test.mjs
import { register } from "node:module";
import { existsSync, rmSync } from "node:fs";
import { EventEmitter } from "node:events";

const robotLog = [];
globalThis.__robotLog = robotLog;
globalThis.__robot = new Proxy({
  getScreenSize: () => ({ width: 1000, height: 500 }),
  setMouseDelay() {}, setKeyboardDelay() {}, updateScreenMetrics() {},
  screen: { capture() { throw new Error("capture must never be called in this test"); } },
}, {
  get: (t, k) => (k in t ? t[k] : (...args) => { robotLog.push([String(k), ...args]); }),
});
register(new URL("./remoteSocketStubs.mjs", import.meta.url));

const hostTemp = new URL("../temp", import.meta.url);
const tempExisted = existsSync(hostTemp);

const { checkRemoteAvailable, setupRemoteHandlers, getResourceManager } = await import("../features/remote/remoteSocket.js");
const { inputPipeline } = await import("../features/remote/handlers/InputPipeline.js");
const { ADAPTER_STATE } = await import("../lib/transportConstants.js");

let pass = 0, fail = 0;
const test = async (name, fn) => {
  try { await fn(); pass++; console.log(`  ok  ${name}`); }
  catch (e) { fail++; console.error(`  FAIL  ${name}\n    ${e.message}`); }
};
const assert = (c, m) => { if (!c) throw new Error(m || "assert"); };
const eq = (a, b, m) => assert(JSON.stringify(a) === JSON.stringify(b), `${m || "not equal"}: ${JSON.stringify(a)} vs ${JSON.stringify(b)}`);
const settle = (ms = 30) => new Promise((r) => setTimeout(r, ms));
const toggles = () => robotLog.filter((e) => e[0] === "mouseToggle").map((e) => `${e[1]} ${e[2]}`);

function mkSocket(id, { rtc = null } = {}) {
  const bus = new EventEmitter();
  const handlers = new Map();
  const protocol = { emit() {}, sendTiles() { return []; }, close() {}, _adapters: new Map(rtc ? [["rtc", rtc]] : []), _host: { peerId: id } };
  return {
    id, connected: true, handlers, protocol,
    data: { auth: { deviceId: "phone", apiKey: "k" }, protocol },
    handshake: { auth: { deviceId: "phone", apiKey: "k" }, headers: {} },
    on(ev, fn) { handlers.set(ev, fn); bus.on(ev, fn); return this; },
    emit() { return true; },
    fire(ev, ...args) { return handlers.get(ev)?.(...args); },
  };
}
function mkRtc() {
  const rtc = new EventEmitter();
  rtc.ready = true;
  return rtc;
}

assert(await checkRemoteAvailable() === true, "the stubbed robot makes remote available");

await test("disconnect on a plain socket lets go of the button its connection pressed, exactly once", async () => {
  robotLog.length = 0;
  const s = mkSocket("sock-1");
  await setupRemoteHandlers(s, "k");
  assert(s.handlers.has("mouse-press") && s.handlers.has("disconnect"), "handlers registered");
  s.fire("mouse-press", { x: 10, y: 10, button: "left" });
  await settle();
  eq(toggles(), ["down left"]);
  s.fire("disconnect", "transport close");
  eq(toggles(), ["down left", "up left"], "released at disconnect");
  s.fire("disconnect", "again");
  await settle();
  eq(toggles(), ["down left", "up left"], "once");
  assert(getResourceManager().getClient("sock-1") === undefined, "the client entry is gone");
  assert(!inputPipeline.hooks.has(s), "and so is the pipeline hook");
});

await test("a connection that holds nothing releases nothing when it disconnects", async () => {
  robotLog.length = 0;
  const s = mkSocket("sock-2");
  await setupRemoteHandlers(s, "k");
  s.fire("mouse-click", { x: 1, y: 1, button: "left" });
  await settle();
  s.fire("disconnect", "x");
  eq(toggles(), []);
});

await test("a pending queue is dropped at disconnect: text still waiting is not typed afterwards", async () => {
  robotLog.length = 0;
  const s = mkSocket("sock-3");
  await setupRemoteHandlers(s, "k");
  s.fire("type-text", { text: "first" });
  s.fire("type-text", { text: "second" });
  s.fire("type-text", { text: "third" });
  s.fire("disconnect", "x");
  await settle(60);
  assert(!robotLog.some((e) => e[0] === "typeString" && e[1] === "third"), "waiting text was dropped");
});

await test("RTC grace: with an RTC channel still ready the button is NOT let go at the WebSocket disconnect, but when the RTC channel closes", async () => {
  robotLog.length = 0;
  const rtc = mkRtc();
  const s = mkSocket("sock-4", { rtc });
  await setupRemoteHandlers(s, "k");
  s.fire("mouse-press", { x: 5, y: 5, button: "right" });
  await settle();
  s.fire("disconnect", "transport close");
  eq(toggles(), ["down right"], "the session lives on over RTC");
  rtc.emit("stateChange", ADAPTER_STATE.closed);
  eq(toggles(), ["down right", "up right"], "released when the RTC channel is gone");
  assert(!inputPipeline.hooks.has(s));
});

await test("a socket that is already dead when setup is called registers nothing", async () => {
  const s = mkSocket("sock-5");
  s.connected = false;
  await setupRemoteHandlers(s, "k");
  eq([...s.handlers.keys()], [], "no handler registered");
  assert(getResourceManager().getClient("sock-5") === undefined, "no client entry");
  assert(!inputPipeline.hooks.has(s), "no pipeline hook");
});

await test("a socket that disconnects DURING the await leaves nothing behind (no live entry, no hook, no leaked client)", async () => {
  const s = mkSocket("sock-6");
  const done = setupRemoteHandlers(s, "k");
  s.connected = false;                                    // it dies while the function is suspended at its first await
  await done;
  eq([...s.handlers.keys()], [], "no handler registered");
  assert(getResourceManager().getClient("sock-6") === undefined, "no client entry");
  assert(!inputPipeline.hooks.has(s), "no pipeline hook");
});

await test("two sessions of the same peer id (RTC ids repeat): the old one's disconnect does not release the new one's button", async () => {
  robotLog.length = 0;
  const oldS = mkSocket("rtc-peer");
  await setupRemoteHandlers(oldS, "k");
  oldS.fire("disconnect", "x");                           // the old session ends first
  const newS = mkSocket("rtc-peer");
  await setupRemoteHandlers(newS, "k");
  newS.fire("mouse-press", { x: 5, y: 5, button: "left" });
  await settle();
  oldS.fire("disconnect", "late");                        // and its cleanup runs again, late
  eq(toggles(), ["down left"], "the new session's button is untouched");
  newS.fire("disconnect", "x");
  eq(toggles(), ["down left", "up left"]);
});

if (!tempExisted && existsSync(hostTemp)) rmSync(hostTemp, { recursive: true, force: true });
console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail > 0 ? 1 : 0);
