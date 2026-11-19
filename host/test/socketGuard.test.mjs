// guardSocketHandlers: a handler that throws, or whose promise rejects, must not become an uncaught exception (the host
// shuts down on one). Checked on a plain emitter, on the real HostBus class, and over a real socket.io loopback connection
// with handlers of the exact shapes the host has (a destructured parameter, an async destructured parameter, an ack callback).
//
// Run: node host/test/socketGuard.test.mjs
import { EventEmitter } from "node:events";
import { mkdtempSync, readFileSync, existsSync } from "node:fs";
import { createServer } from "node:http";
import os from "node:os";
import path from "node:path";
import { Server } from "socket.io";
import { io as connectClient } from "socket.io-client";

// The logger writes to the state directory: point it at a temp one BEFORE anything imports it (a run by hand must not
// write into the real ~/.9vibe).
if (!process.env.VIBE9_HOME || !process.env.VIBE9_HOME.startsWith(os.tmpdir())) process.env.VIBE9_HOME = mkdtempSync(path.join(os.tmpdir(), "guard-test-"));
const { guardSocketHandlers, handlerFailureCounts, resetHandlerFailureCounts } = await import("../lib/socketGuard.js");
const { HostBus } = await import("../transport/HostBus.js");
const { LOG_FILE_PATH, initLogger } = await import("../lib/logger.js");
initLogger();                                              // creates the log directory, as the host does at start-up
const logText = () => (existsSync(LOG_FILE_PATH) ? readFileSync(LOG_FILE_PATH, "utf8") : "");

let pass = 0, fail = 0;
const test = async (name, fn) => {
  try { await fn(); pass++; console.log(`  ok  ${name}`); }
  catch (e) { fail++; console.error(`  FAIL  ${name}\n    ${e.message}`); }
};
const assert = (c, m) => { if (!c) throw new Error(m || "assert"); };
const eq = (a, b, m) => assert(JSON.stringify(a) === JSON.stringify(b), `${m || "not equal"}: ${JSON.stringify(a)} vs ${JSON.stringify(b)}`);
const settle = (ms = 20) => new Promise((r) => setTimeout(r, ms));
const PAYLOADS = [undefined, null, "str", 7, [], [1, 2], true, NaN];

// What counts as the process dying: the two ways a handler's failure escapes.
const escaped = [];
const onEscape = (e) => escaped.push(e?.message || String(e));
process.on("uncaughtException", onEscape);
process.on("unhandledRejection", onEscape);

// The shapes found in the host: destructured, async destructured, destructured with an ack, ack called without one.
const shapes = {
  syncDestructured: ({ orderedIds }) => orderedIds.length,
  asyncDestructured: async ({ text, origin }) => { if (typeof text !== "string") return; return origin.length; },
  withAck: ({ dirPath, showHidden }, callback) => callback({ ok: true, dirPath, showHidden }),
  ackWithoutCallback: (data, callback) => callback({ success: true }),
  asyncThrows: async () => { throw new Error("rejected"); },
};

function register(target) {
  for (const [name, fn] of Object.entries(shapes)) target.on(name, fn);
}

await test("a handler that throws, or rejects, is contained, logged once per event, and counted", async () => {
  resetHandlerFailureCounts();
  const lines = [];
  const orig = console.error; console.error = (...a) => lines.push(a.join(" "));
  try {
    const bus = guardSocketHandlers(new EventEmitter());
    register(bus);
    for (let i = 0; i < 5; i++) {
      for (const name of Object.keys(shapes)) bus.emit(name, null);
    }
    await settle();
  } finally { console.error = orig; }
  eq(escaped, [], "nothing escaped");
  const counts = handlerFailureCounts();
  assert(counts.syncDestructured === 5 && counts.asyncDestructured === 5 && counts.withAck === 5 && counts.ackWithoutCallback === 5 && counts.asyncThrows === 5, JSON.stringify(counts));
});

await test("a failure is not silent: the first one of each event name is written to the log file with its reason, later ones are only counted", async () => {
  resetHandlerFailureCounts();
  const bus = guardSocketHandlers(new EventEmitter());
  bus.on("boom-event", () => { throw new Error("the-reason-text"); });
  bus.on("boom-async", async () => { throw new Error("async-reason-text"); });
  for (let i = 0; i < 20; i++) { bus.emit("boom-event"); bus.emit("boom-async"); }
  await settle(50);
  const text = logText();
  const sync = text.split("\n").filter((l) => l.includes('"boom-event" failed'));
  const asyncLines = text.split("\n").filter((l) => l.includes('"boom-async" failed'));
  eq(sync.length, 1, "logged once for 20 failures");
  eq(asyncLines.length, 1);
  assert(sync[0].includes("the-reason-text") && asyncLines[0].includes("async-reason-text"), "with the reason");
  eq([handlerFailureCounts()["boom-event"], handlerFailureCounts()["boom-async"]], [20, 20]);
});

await test("return values, `this`, extra arguments and chaining are preserved; reserved events are untouched", async () => {
  const bus = guardSocketHandlers(new EventEmitter());
  let seen;
  const chained = bus.on("sum", function (a, b, cb) { seen = [this === bus, a, b]; cb(a + b); return "result"; });
  assert(chained === bus, "on() still returns the emitter");
  let answer;
  bus.emit("sum", 2, 3, (v) => { answer = v; });
  eq(seen, [true, 2, 3]);
  eq(answer, 5);
  const reserved = () => {};
  bus.on("disconnect", reserved);
  assert(bus.listeners("disconnect")[0] === reserved, "disconnect is registered as given");
});

await test("calling it twice wraps once; once() and off() still work with the original function", async () => {
  const bus = guardSocketHandlers(guardSocketHandlers(new EventEmitter()));
  let n = 0;
  const handler = () => { n++; };
  bus.on("e", handler);
  bus.emit("e");
  eq(n, 1, "not run twice");
  bus.off("e", handler);
  bus.emit("e");
  eq(n, 1, "removed through the original function");
  bus.once("o", () => { n += 10; throw new Error("x"); });
  bus.emit("o"); bus.emit("o");
  eq(n, 11, "once ran once and its failure was contained");
});

await test("non-function handlers and sockets without `on` are left alone", async () => {
  assert(guardSocketHandlers(null) === null);
  const bare = {};
  assert(guardSocketHandlers(bare) === bare);
});

await test("the real HostBus (RTC sessions) is guarded: every payload shape, no escape", async () => {
  const bus = new HostBus({ deviceId: "d", peerId: "p", apiKey: "k" });
  register(bus);
  for (const name of Object.keys(shapes)) {
    for (const payload of PAYLOADS) {
      for (const fn of bus.listeners(name)) fn(payload);          // what PM's RTC dispatch does
      EventEmitter.prototype.emit.call(bus, name, payload);       // and what a local emit does
    }
  }
  await settle();
  eq(escaped, [], "nothing escaped");
});

await test("over a real socket.io connection, no payload of any shape takes the process down, and the server keeps answering", async () => {
  const http = createServer();
  const server = new Server(http);
  server.on("connection", (socket) => {
    guardSocketHandlers(socket);                                  // as transport/server.js does, first thing
    register(socket);
    socket.on("ping-me", (data, cb) => cb({ pong: true }));
  });
  await new Promise((r) => http.listen(0, "127.0.0.1", r));
  const client = connectClient(`http://127.0.0.1:${http.address().port}`, { transports: ["websocket"] });
  try {
    await new Promise((r) => client.on("connect", r));
    for (const name of Object.keys(shapes)) {
      client.emit(name);
      for (const payload of PAYLOADS) if (typeof payload !== "number" || !Number.isNaN(payload)) client.emit(name, payload);
    }
    await settle(300);
    eq(escaped, [], "no uncaught exception and no unhandled rejection");
    const pong = await new Promise((resolve) => { client.emit("ping-me", {}, resolve); setTimeout(() => resolve(null), 2000); });
    eq(pong, { pong: true }, "the connection and the server are still alive");
  } finally { client.close(); server.close(); http.close(); }
});

await test("the same handlers WITHOUT the guard do crash (the test would not notice otherwise)", async () => {
  const http = createServer();
  const server = new Server(http);
  let seen = null;
  const stop = (e) => { seen = e?.message || String(e); };
  process.removeListener("uncaughtException", onEscape);
  process.removeListener("unhandledRejection", onEscape);
  process.on("uncaughtException", stop);
  process.on("unhandledRejection", stop);
  server.on("connection", (socket) => { register(socket); });
  await new Promise((r) => http.listen(0, "127.0.0.1", r));
  const client = connectClient(`http://127.0.0.1:${http.address().port}`, { transports: ["websocket"] });
  try {
    await new Promise((r) => client.on("connect", r));
    client.emit("syncDestructured", null);
    await settle(200);
  } finally {
    client.close(); server.close(); http.close();
    process.removeListener("uncaughtException", stop);
    process.removeListener("unhandledRejection", stop);
    process.on("uncaughtException", onEscape);
    process.on("unhandledRejection", onEscape);
  }
  assert(seen !== null, "an unguarded destructuring handler fed null escapes as an uncaught exception");
});

await test("the guard is installed where connections are created (a source check, the server cannot be started here)", async () => {
  const server = readFileSync(new URL("../transport/server.js", import.meta.url), "utf8");
  const at = server.indexOf('io.on("connection", (socket) => {');
  assert(at > 0, "connection handler not found");
  const first = server.slice(at, at + 400);
  assert(first.includes("guardSocketHandlers(socket)"), "the guard must be the first thing the connection handler does");
  assert(first.indexOf("guardSocketHandlers(socket)") < first.indexOf("registerAuthHandlers") || !first.includes("registerAuthHandlers"), "before any handler is registered");
  const bus = readFileSync(new URL("../transport/HostBus.js", import.meta.url), "utf8");
  assert(bus.includes("guardSocketHandlers(this)"), "HostBus must guard itself");
});

process.removeListener("uncaughtException", onEscape);
process.removeListener("unhandledRejection", onEscape);
console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail > 0 ? 1 : 0);
