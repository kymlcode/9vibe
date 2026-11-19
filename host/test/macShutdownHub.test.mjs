// Tests for the shutdown hub (macShutdown.js), including REAL child processes that receive real signals.
// Run: node test/macShutdownHub.test.mjs   (from host/)
import { spawn } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { createShutdownHub } from "../features/remote/adapters/macShutdown.js";

let pass = 0, fail = 0;
const test = (name, fn) =>
  Promise.resolve().then(fn)
    .then(() => { pass++; console.log(`  ✓ ${name}`); })
    .catch((e) => { fail++; console.error(`  ✗ ${name}\n    ${e.stack || e.message}`); });
const assert = (c, m) => { if (!c) throw new Error(m || "assert"); };
const eq = (a, b, m) => assert(JSON.stringify(a) === JSON.stringify(b), `${m || "eq"}: ${JSON.stringify(a)} !== ${JSON.stringify(b)}`);

const here = path.dirname(fileURLToPath(import.meta.url));
const CHILD = path.join(here, "fixtures", "macShutdownChild.mjs");
const SIGNALS = ["SIGTERM", "SIGINT", "SIGHUP"];
const NUMBER = { SIGHUP: 1, SIGINT: 2, SIGTERM: 15 };

function fakeProc() {
  const listeners = new Map();
  return {
    kills: [],
    on(s, f) { listeners.set(s, [...(listeners.get(s) ?? []), f]); },
    prependListener(s, f) { listeners.set(s, [f, ...(listeners.get(s) ?? [])]); },
    removeListener(s, f) { listeners.set(s, (listeners.get(s) ?? []).filter((x) => x !== f)); },
    listenerCount: (s) => (listeners.get(s) ?? []).length,
    emit(s) { for (const f of [...(listeners.get(s) ?? [])]) f(s); },
    kill(pid, sig) { this.kills.push([pid, sig]); }
  };
}

// Starts the child, waits for READY, sends the signal, reports exit code/signal, time and what the child printed.
function runChild(mode, signal, { hostHandler = false } = {}) {
  return new Promise((resolve, reject) => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), "mac-hub-child-"));
    const marker = path.join(dir, "marker");
    const child = spawn(process.execPath, [CHILD, mode, marker, hostHandler ? "host" : "none"], { stdio: ["ignore", "pipe", "pipe"] });
    let out = "";
    let sentAt = 0;
    child.stdout.on("data", (d) => {
      out += d;
      if (sentAt === 0 && out.includes("READY")) { sentAt = Date.now(); child.kill(signal); }
    });
    child.stderr.on("data", (d) => { out += d; });
    const guard = setTimeout(() => { child.kill("SIGKILL"); reject(new Error(`child did not exit: ${out}`)); }, 8000);
    child.on("exit", (code, sig) => {
      clearTimeout(guard);
      const state = fs.existsSync(marker) ? fs.readFileSync(marker, "utf8") : null;
      fs.rmSync(dir, { recursive: true, force: true });
      resolve({ code, sig, ms: Date.now() - sentAt, out, state });
    });
  });
}

console.log("macShutdownHub");

await test("U1 handlers are installed (prepended) by the first subscriber and removed with the last", () => {
  const proc = fakeProc();
  const hub = createShutdownHub({ process: proc, pid: 9, signals: SIGNALS, log: { warn() {} } });
  const order = [];
  proc.on("SIGTERM", () => order.push("host"));
  const off1 = hub.subscribe(() => order.push("a"));
  const off2 = hub.subscribe(() => order.push("b"));
  eq(SIGNALS.map((s) => proc.listenerCount(s)), [2, 1, 1]);
  eq(proc.listenerCount("exit"), 1);
  off1();
  eq(proc.listenerCount("exit"), 1, "still one subscriber");
  off2();
  eq([...SIGNALS, "exit"].map((s) => proc.listenerCount(s)), [1, 0, 0, 0]);
});

await test("U2 subscribers run by order, before the host's own listener; one that throws does not stop the others", () => {
  const proc = fakeProc();
  const warns = [];
  const hub = createShutdownHub({ process: proc, pid: 9, signals: SIGNALS, log: { warn: (m) => warns.push(m) } });
  const order = [];
  proc.on("SIGTERM", () => order.push("host"));
  hub.subscribe(() => { order.push("late"); }, { order: 5 });
  hub.subscribe(() => { order.push("boom"); throw Object.assign(new Error("x"), { code: "EBOOM" }); }, { order: 1 });
  hub.subscribe(() => order.push("first"), { order: 0 });
  proc.emit("SIGTERM");
  eq(order, ["first", "boom", "late", "host"]);
  eq(warns, ["shutdown step failed (EBOOM)"]);
  assert(hub.isShuttingDown());
});

await test("U3 after the signal our listeners are gone; nobody else listening: the signal is raised again once, otherwise not", () => {
  for (const [others, kills] of [[false, 1], [true, 0]]) {
    const proc = fakeProc();
    const hub = createShutdownHub({ process: proc, pid: 77, signals: SIGNALS, log: { warn() {} } });
    if (others) proc.on("SIGINT", () => {});
    hub.subscribe(() => {});
    proc.emit("SIGINT");
    eq(proc.kills.length, kills);
    if (kills) eq(proc.kills[0], [77, "SIGINT"]);
    eq(SIGNALS.map((s) => proc.listenerCount(s)), [0, others ? 1 : 0, 0]);
  }
});

await test("U4 once stopping has begun the hub never installs handlers again", () => {
  const proc = fakeProc();
  const hub = createShutdownHub({ process: proc, pid: 9, signals: SIGNALS, log: { warn() {} } });
  hub.subscribe(() => {});
  proc.emit("SIGTERM");
  hub.subscribe(() => {});
  eq(SIGNALS.map((s) => proc.listenerCount(s)), [0, 0, 0]);
  assert(hub.isShuttingDown());
});

// ---- real processes -------------------------------------------------------------------------------------------------
for (const signal of SIGNALS) {
  await test(`R1 REAL child, a disk mounted, ONLY our handlers: ${signal} runs the teardown once and the process still dies from the signal (default action)`, async () => {
    const r = await runChild("mounted", signal);
    eq(r.state, "teardown-ran", "teardown ran");
    eq([r.code, r.sig], [null, signal], "ended by the signal, not by a hand-made exit");
    assert(r.ms < 2000, `took ${r.ms} ms`);
  });

  await test(`R2 REAL child, NOTHING mounted: the handlers are inert, ${signal} ends it by default behaviour`, async () => {
    const r = await runChild("idle", signal);
    eq(r.state, null, "no teardown ran");
    eq([r.code, r.sig], [null, signal]);
    assert(r.ms < 2000, `took ${r.ms} ms`);
  });

  await test(`R3 REAL child with the host's own handler: ${signal} runs our teardown FIRST, then the host's handler decides the exit code`, async () => {
    const r = await runChild("mounted", signal, { hostHandler: true });
    eq(r.state, "teardown-ran>host-handler", "order");
    eq([r.code, r.sig], [40 + NUMBER[signal], null], "the host's handler exited");
    assert(r.ms < 2000, `took ${r.ms} ms`);
  });
}

await test("R4 REAL child: process exit without a signal runs the teardown from the exit event", async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "mac-hub-child-"));
  const marker = path.join(dir, "marker");
  const code = await new Promise((resolve) => spawn(process.execPath, [CHILD, "exit", marker, "none"], { stdio: "ignore" }).on("exit", resolve));
  eq(code, 0);
  eq(fs.readFileSync(marker, "utf8"), "teardown-ran");
  fs.rmSync(dir, { recursive: true, force: true });
});

console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
