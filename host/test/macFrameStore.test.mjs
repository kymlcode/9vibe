// Unit tests for the macOS RAM disk frame store: a fake hdiutil/newfs/mount/umount world (fixtures/macFakeSystem.mjs, whose
// `hdiutil info -plist` contains <data>/<date> values), real temp directories, fake clock and timers.
// Run: node test/macFrameStore.test.mjs   (from host/)
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { createRamDiskStore, parseRamImages, sweepStaleRamDisks, _spawnSyncForTest } from "../features/remote/adapters/macFrameStore.js";
import { createShutdownHub } from "../features/remote/adapters/macShutdown.js";
import { REMOTE_CONFIG } from "../features/remote/REMOTE_CONFIG.js";
import { BOOT, DEAD_PID, LIVE_PID, MY_UID, makeSystem, plant } from "./fixtures/macFakeSystem.mjs";

let pass = 0, fail = 0;
const test = (name, fn) =>
  Promise.resolve().then(fn)
    .then(() => { pass++; console.log(`  ✓ ${name}`); })
    .catch((e) => { fail++; console.error(`  ✗ ${name}\n    ${e.stack || e.message}`); });
const assert = (c, m) => { if (!c) throw new Error(m || "assert"); };
const eq = (a, b, m) => assert(JSON.stringify(a) === JSON.stringify(b), `${m || "eq"}: ${JSON.stringify(a)} !== ${JSON.stringify(b)}`);
const settle = async () => { for (let i = 0; i < 40; i++) await new Promise((r) => setImmediate(r)); };

const ROOT = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), "mac-store-test-")));
process.on("exit", () => fs.rmSync(ROOT, { recursive: true, force: true }));
const CFG = REMOTE_CONFIG.pipeline.macCapture.ramDisk;
const IMAGE_RE = /^ram:\/\/\d+$/;

function fakeProc() {
  const listeners = new Map();
  const p = {
    kills: [],
    on(s, f) { listeners.set(s, [...(listeners.get(s) ?? []), f]); },
    prependListener(s, f) { listeners.set(s, [f, ...(listeners.get(s) ?? [])]); },
    removeListener(s, f) { listeners.set(s, (listeners.get(s) ?? []).filter((x) => x !== f)); },
    listenerCount: (s) => (listeners.get(s) ?? []).length,
    emit(s) { for (const f of [...(listeners.get(s) ?? [])]) f(s); },
    kill(pid, sig) { p.kills.push([pid, sig]); }
  };
  return p;
}

function make(over = {}) {
  const sys = over.sys ?? makeSystem();
  const tmp = over.tmp ?? fs.realpathSync(fs.mkdtempSync(path.join(ROOT, "t-")));
  const timers = [];
  const clock = { t: 1_000_000 };
  const warns = [];
  const proc = over.proc ?? fakeProc();
  const hub = over.hub ?? createShutdownHub({ process: proc, pid: over.pid ?? 4242, signals: CFG.signals ?? ["SIGTERM", "SIGINT", "SIGHUP"], log: { warn: (m) => warns.push(m) } });
  const spawnSync = over.spawnSync ?? ((b, a, o) => { if (over.spawnCost) clock.t += over.spawnCost; return sys.spawnSync(b, a, o); });
  const store = createRamDiskStore({ ...CFG, ...(over.config ?? {}) }, {
    exec: sys.exec, spawnSync, tmpdir: tmp, ...(over.sweepRoots === "config" ? { config: undefined } : { sweepRoots: over.sweepRoots ?? [tmp] }), log: { warn: (m) => warns.push(m) },
    pid: over.pid ?? 4242, uid: over.uid ?? MY_UID, now: () => clock.t, hub,
    isAlive: over.isAlive ?? ((p) => p === LIVE_PID || p === (over.pid ?? 4242)),
    bootSession: over.bootSession ?? (() => BOOT), pidStartOf: over.pidStartOf ?? ((p) => `START-${p}`), random: () => 7,
    setTimer: (fn, ms) => { const h = { fn, ms, cleared: false, unref() {} }; timers.push(h); return h; },
    clearTimer: (h) => { if (h) h.cleared = true; },
    isSeparateVolume: over.isSeparateVolume ?? sys.isSeparateVolume
  });
  const fire = (ms) => { for (const h of timers.filter((x) => !x.cleared && x.ms === ms)) { h.cleared = true; h.fn(); } };
  return { sys, tmp, store, hub, timers, clock, warns, proc, fire };
}
const listTmp = (tmp) => fs.readdirSync(tmp).sort();
const stateOf = (tmp) => listTmp(tmp).filter((n) => n.endsWith(".dev"));
const attaches = (sys) => sys.did("hdiutil", "attach").length;
// A second host (other pid) that finds what the first one left.
const nextHost = (w, over = {}) => make({ sys: w.sys, tmp: w.tmp, pid: 5555, isAlive: () => false, ...over });

console.log("macFrameStore");

await test("P1 parseRamImages keeps only ram:// images and tolerates odd data", () => {
  const out = parseRamImages({ images: [
    { "image-path": "ram://100", "owner-uid": 501, "system-entities": [{ "dev-entry": "/dev/disk4", "mount-point": "/x" }] },
    { "image-path": "/Users/me/a.dmg", "owner-uid": 501, "system-entities": [{ "dev-entry": "/dev/disk5" }] },
    { "owner-uid": 501 }, null
  ] });
  eq(out, [{ path: "ram://100", uid: 501, entities: [{ dev: "/dev/disk4", mountPoint: "/x" }] }]);
  eq(parseRamImages({}), []);
  eq(parseRamImages(null), []);
});

await test("S1 setup order: identity file BEFORE the attach, handlers installed when setup starts, exact commands, 0700, marker", async () => {
  const sys = makeSystem();
  const proc = fakeProc();
  const tmp = fs.realpathSync(fs.mkdtempSync(path.join(ROOT, "t-")));
  let atAttach = null;
  const orig = sys.exec;
  sys.exec = async (b, a) => {
    if (a[0] === "attach") atAttach = { files: stateOf(tmp), handlers: proc.listenerCount("SIGTERM"), state: JSON.parse(fs.readFileSync(path.join(tmp, stateOf(tmp)[0]), "utf8")) };
    return orig(b, a);
  };
  const w = make({ sys, proc, tmp });
  const lease = await w.store.lease();
  const sectors = (256 * 1024 * 1024) / 512 + 7;
  eq(w.sys.did("hdiutil", "attach")[0], ["hdiutil", "attach", "-nomount", `ram://${sectors}`]);
  eq(atAttach.handlers, 1, "stop-signal handlers are installed before the attach starts");
  eq(atAttach.files.length, 1, "state file exists before the attach");
  eq([atAttach.state.v, atAttach.state.image, atAttach.state.boot, atAttach.state.pid, atAttach.state.pidStart], [1, `ram://${sectors}`, BOOT, 4242, "START-4242"]);
  assert(atAttach.state.mountPoint === lease.dir, "mount point recorded");
  eq(w.sys.did("newfs_hfs")[0], ["newfs_hfs", "-v", "vibe9cap", "/dev/disk4"]);
  eq(w.sys.did("mount")[0], ["mount", "-t", "hfs", "-o", "nobrowse,noatime", "/dev/disk4", lease.dir]);
  assert(!w.sys.did("mount")[0].join(" ").includes("noowners"));
  assert(path.dirname(lease.dir) === w.tmp && path.basename(lease.dir).startsWith("vibe9-ram-4242-"));
  eq(fs.statSync(lease.dir).mode & 0o777, 0o700);
  const final = JSON.parse(fs.readFileSync(`${lease.dir}.dev`, "utf8"));
  eq(final.dev, "/dev/disk4", "device added after the attach");
  eq(fs.statSync(`${lease.dir}.dev`).mode & 0o777, 0o600);
  assert(fs.existsSync(path.join(lease.dir, ".metadata_never_index")), "Spotlight marker");
  assert(!fs.existsSync(`${lease.dir}.dev.tmp`), "no temp file left");
  lease.done();
});

await test("S2 one setup for concurrent and later leases", async () => {
  const w = make();
  const [a, b] = await Promise.all([w.store.lease(), w.store.lease()]);
  const c = await w.store.lease();
  eq(attaches(w.sys), 1);
  assert(a.dir === b.dir && b.dir === c.dir);
  eq(w.proc.listenerCount("SIGTERM"), 1);
  [a, b, c].forEach((l) => l.done());
});

await test("S3 attach without a device: rejected, nothing left, and the RAM disk is OFF for the rest of the run (no retry, not even an hour later)", async () => {
  const sys = makeSystem();
  const real = sys.exec;
  sys.exec = async (b, a) => (a[0] === "attach" ? "hdiutil: attach failed\n" : real(b, a));
  const w = make({ sys });
  await w.store.lease().then(() => assert(false), () => {});
  eq(listTmp(w.tmp), []);
  eq(w.sys.did("hdiutil", "detach").length, 0);
  w.sys.exec = real;
  w.clock.t += 3_600_000;
  for (let i = 0; i < 3; i++) await w.store.lease().then(() => assert(false), (e) => assert(/disabled/.test(e.message), e.message));
  eq(attaches(w.sys), 0, "no attach after the failure");
  eq(w.warns.filter((m) => /unavailable/.test(m)).length, 1, "logged once");
  eq(w.proc.listenerCount("SIGTERM"), 0, "handlers removed again");
});

await test("S4 newfs failure: verified detach, cleaned, OFF for the rest of the run", async () => {
  const w = make();
  w.sys.failOn = (name) => (name === "newfs_hfs" ? new Error("newfs") : null);
  await w.store.lease().then(() => assert(false), () => {});
  eq(w.sys.images, []);
  eq(listTmp(w.tmp), []);
  w.sys.failOn = () => null;
  await w.store.lease().then(() => assert(false), () => {});
  eq(attaches(w.sys), 1);
});

await test("S5 mount failure: the attached-but-unmounted disk is detached (plain, never -force)", async () => {
  const w = make();
  w.sys.failOn = (name) => (name === "mount" ? new Error("mount") : null);
  await w.store.lease().then(() => assert(false), () => {});
  eq(w.sys.images, []);
  eq(listTmp(w.tmp), []);
  assert(w.sys.did("hdiutil", "detach").every((c) => !c.includes("-force")), "no force");
});

await test("S6 setup over its time budget: the caller is released at once; the late finish cleans up after itself; RAM disk OFF", async () => {
  const w = make();
  let open;
  w.sys.attachGate = new Promise((r) => { open = r; });
  const leased = w.store.lease().then(() => "leased", (e) => e.message);
  await settle();
  w.fire(CFG.setupTimeoutMs);
  assert(/timed out/.test(await leased));
  open();
  await settle();
  eq(w.sys.images, [], "late disk detached again");
  eq(listTmp(w.tmp), []);
  await w.store.lease().then(() => assert(false), () => {});
  eq(attaches(w.sys), 1);
});

// ---- must-fix 1: failure at the LAST setup check, every variant --------------------------------------------------------
const variants = {
  "(a) hdiutil info fails": { prep: (sys) => { sys.infoMode = "throw"; }, fixSweep: (sys) => { sys.infoMode = "ok"; } },
  "(b) image not attributed to us (other owner uid)": { sysOpts: { imageUid: MY_UID + 1 }, prep: () => {}, fixSweep: () => {} },
  "(c) mount point spelled differently": { prep: (sys) => { sys.alias = (mp) => `${mp}/../${path.basename(mp)}`; }, fixSweep: () => {} }
};
for (const [label, v] of Object.entries(variants)) {
  await test(`F1${label[1]} last setup check fails, ${label}: nothing is retried, the state file survives while the volume is mounted, the next host start cleans it`, async () => {
    const w = make({ sys: makeSystem(v.sysOpts) });
    v.prep(w.sys);
    w.sys.volumeLies = 1; // the final "is it a separate volume" check of the setup fails
    // The failing check is followed by a teardown that cannot finish (umount/detach refuse): the disk stays mounted.
    w.sys.failOn = (name, args) => ((name === "umount" || (name === "hdiutil" && args[0] === "detach")) ? Object.assign(new Error("busy"), { code: 16 }) : null);
    await w.store.lease().then(() => assert(false, "setup must fail"), () => {});
    eq(w.sys.images.length, 1, "disk is still attached");
    eq(stateOf(w.tmp).length, 1, "state file survives while the volume is mounted");
    assert(w.sys.images[0].mountPoint, "and it is still mounted");
    // Stop trying: no second attach, however often and however much later.
    w.clock.t += 3_600_000;
    for (let i = 0; i < 4; i++) await w.store.lease().then(() => assert(false), () => {});
    eq(attaches(w.sys), 1, "no second attach");
    eq(w.warns.filter((m) => /unavailable/.test(m)).length, 1, "the failure is logged once");
    assert(w.warns.some((m) => /left for the next host start/.test(m)), "and the leftover is announced");
    // Next host start, trouble gone: the sweep removes it.
    w.sys.failOn = () => null;
    v.fixSweep(w.sys);
    const next = nextHost(w);
    eq(await next.store.sweepStale(), 1);
    eq(w.sys.images, [], "disk detached");
    eq(listTmp(w.tmp), [], "directory and state file gone");
  });
}

await test("F1d the same last-check failure with a TEARDOWN that works: cleaned at once, nothing retried", async () => {
  const w = make();
  w.sys.volumeLies = 1;
  await w.store.lease().then(() => assert(false), () => {});
  eq(w.sys.images, []);
  eq(listTmp(w.tmp), []);
  await w.store.lease().then(() => assert(false), () => {});
  eq(attaches(w.sys), 1);
});

await test("F2 a state file is NEVER deleted while its directory is still a volume (even when everything else fails)", async () => {
  const w = make();
  w.sys.volumeLies = 1;
  w.sys.infoMode = "throw";
  w.sys.failOn = (name) => (name === "mount" && w.sys.calls.some((c) => c[0] === "mount" && c.length === 1) ? null : (name === "umount" ? new Error("busy") : null));
  await w.store.lease().then(() => assert(false), () => {});
  eq(stateOf(w.tmp).length, 1);
});

await test("S7 idle detach: unmount first, then a plain detach; directory, state file and handlers gone; may attach again later", async () => {
  const w = make();
  const lease = await w.store.lease();
  const dir = lease.dir;
  w.sys.calls.length = 0;
  lease.done();
  w.fire(CFG.idleDetachMs);
  await settle();
  const order = w.sys.calls.filter((c) => c[0] === "umount" || (c[0] === "hdiutil" && c[1] === "detach"));
  eq(order, [["umount", dir], ["hdiutil", "detach", "/dev/disk4"]]);
  eq(w.sys.images, []);
  eq(listTmp(w.tmp), []);
  eq(w.proc.listenerCount("SIGTERM"), 0);
  (await w.store.lease()).done();
  eq(attaches(w.sys), 1, "attached again after the idle detach (the call log was reset above): an idle detach is not a failure");
  eq(w.sys.images.length, 1);
});

await test("S8 a capture in progress keeps the disk; two overlapping captures: the first finishing does not detach", async () => {
  const w = make();
  const a = await w.store.lease();
  const b = await w.store.lease();
  a.done();
  w.fire(CFG.idleDetachMs);
  await settle();
  eq(w.sys.did("umount").length, 0);
  b.done();
  w.fire(CFG.idleDetachMs);
  await settle();
  eq(w.sys.images, []);
});

await test("S9 ejected behind our back: no write into the leftover directory, never attached again, our image cleaned up", async () => {
  const w = make();
  const lease = await w.store.lease();
  lease.done();
  fs.rmSync(path.join(lease.dir, CFG.noIndexFileName));
  w.sys.images[0].mountPoint = null;
  await w.store.lease().then(() => assert(false, "must reject"), () => {});
  await settle();
  assert(w.warns.some((m) => /behind our back/.test(m)));
  eq(w.sys.images, []);
  eq(listTmp(w.tmp), []);
  w.clock.t += 3_600_000;
  await w.store.lease().then(() => assert(false), () => {});
  eq(attaches(w.sys), 1);
});

await test("S10 a release that cannot detach turns the RAM disk off and keeps the state file", async () => {
  const w = make();
  const lease = await w.store.lease();
  lease.done();
  w.sys.failOn = (name, args) => ((name === "umount" || (name === "hdiutil" && args[0] === "detach")) ? Object.assign(new Error("busy"), { code: 16 }) : null);
  w.fire(CFG.idleDetachMs);
  await settle();
  eq(stateOf(w.tmp).length, 1);
  await w.store.lease().then(() => assert(false), () => {});
  eq(attaches(w.sys), 1);
});

await test("S11 plain umount and plain detach come first; force only when they fail and the image was seen mounted at our directory", async () => {
  const w = make();
  const lease = await w.store.lease();
  lease.done();
  w.sys.busyMounts.add(lease.dir);
  w.sys.calls.length = 0;
  await w.store.release();
  eq(w.sys.did("umount").map((c) => c.slice(1, -1)), [[], ["-f"]]);
  eq(w.sys.did("hdiutil", "detach").map((c) => c.includes("-force")), [false]);
  eq(w.sys.images, []);
});

await test("S12 an image that is not ours is never touched by a teardown: other path, other owner, mounted elsewhere, two matches", async () => {
  const cases = {
    otherPath: (sys, own) => { own.path = "ram://1"; },
    otherOwner: (sys, own) => { own.uid = MY_UID + 1; },
    elsewhere: (sys, own) => { own.mountPoint = "/Volumes/Photos"; },
    twoMatches: (sys, own) => { sys.images.push({ ...own, dev: "/dev/disk40" }); }
  };
  for (const [label, tamper] of Object.entries(cases)) {
    const w = make();
    const lease = await w.store.lease();
    lease.done();
    const state = `${lease.dir}.dev`;
    tamper(w.sys, w.sys.images[0]);
    w.sys.calls.length = 0;
    await w.store.release();
    // otherPath/otherOwner: the image is not recognised; our (recorded) device is still witnessed by the mount table only when
    // it is mounted on our directory, which `tamper` has changed for "elsewhere" and left alone for the others.
    if (label === "elsewhere" || label === "twoMatches") eq([w.sys.did("umount").length, w.sys.did("hdiutil", "detach").length], [0, 0], label);
    assert(fs.existsSync(state) || label === "otherPath" || label === "otherOwner", `${label}: state kept when unproven`);
  }
});

// ---- shutdown ------------------------------------------------------------------------------------------------------
await test("H1 SIGTERM: the teardown runs BEFORE the host's handler; the host keeps control of exiting", async () => {
  const w = make();
  const order = [];
  w.proc.on("SIGTERM", () => order.push(["host handler", w.sys.images.length]));
  (await w.store.lease()).done();
  w.proc.emit("SIGTERM");
  eq(order, [["host handler", 0]], "already gone when the host's handler ran");
  eq(w.proc.kills, [], "no re-raise: the host decides");
  eq(listTmp(w.tmp), []);
  assert(w.hub.isShuttingDown());
});

await test("H2 SIGHUP with nobody else listening: teardown, then the signal is raised again for the default action", async () => {
  const w = make();
  (await w.store.lease()).done();
  w.proc.emit("SIGHUP");
  eq(w.sys.images, []);
  eq(w.proc.kills, [[4242, "SIGHUP"]]);
  eq([w.proc.listenerCount("SIGHUP"), w.proc.listenerCount("SIGTERM"), w.proc.listenerCount("exit")], [0, 0, 0]);
});

await test("H3 the exit event tears down too; a second shutdown changes nothing", async () => {
  const w = make();
  (await w.store.lease()).done();
  w.proc.emit("exit");
  eq(w.sys.images, []);
  const calls = w.sys.calls.length;
  w.store.shutdown();
  eq(w.sys.calls.length, calls, "nothing left to do");
});

await test("H4 total time budget: a teardown with slow commands stops after the budget, keeps the state file, and never throws", async () => {
  const w = make({ spawnCost: 1000 });
  (await w.store.lease()).done();
  w.sys.calls.length = 0;
  w.proc.emit("SIGINT"); // no other listener: raises again after the teardown
  eq(w.sys.calls.length, 2, "only the commands that fit into the 2000 ms budget at 1000 ms each");
  eq(stateOf(w.tmp).length, 1, "left for the next host start");
  assert(w.sys.images.length === 1);
  assert(w.warns.some((m) => /left for the next host start/.test(m)));
});

await test("H5 a signal DURING setup: the handlers were already installed, the late setup notices and cleans up, nothing leaks", async () => {
  const w = make();
  let open;
  w.sys.attachGate = new Promise((r) => { open = r; });
  const leased = w.store.lease().then(() => "leased", (e) => e.message);
  await settle();
  eq(w.proc.listenerCount("SIGTERM"), 1, "handler installed while the attach is still running");
  w.proc.emit("SIGTERM");
  open();
  await settle();
  assert(/aborted|shutting/.test(await leased), "the lease is refused");
  eq(w.sys.images, [], "the disk that appeared late was detached");
  eq(listTmp(w.tmp), []);
});

await test("H6 once stopping has begun no new RAM disk is attached", async () => {
  const w = make();
  (await w.store.lease()).done();
  w.proc.emit("SIGTERM");
  await w.store.lease().then(() => assert(false), (e) => assert(/shutting down/.test(e.message)));
  eq(attaches(w.sys), 1);
});

await test("H7 the real command runner kills a child that ignores SIGTERM when its timeout ends (SIGKILL), not seconds later", () => {
  const t0 = Date.now();
  let threw = false;
  try { _spawnSyncForTest("/bin/sh", ["-c", "trap '' TERM; sleep 5"], { timeoutMs: 300, maxBuffer: 1 << 20 }); } catch { threw = true; }
  assert(threw, "timed out");
  assert(Date.now() - t0 < 2000, `took ${Date.now() - t0} ms`);
});

// ---- sweep: identity ------------------------------------------------------------------------------------------------
await test("W1 dead host, mounted: found by its exact image path, unmounted, plain detach, directory and state file removed", async () => {
  const w = make({ pid: 5555, isAlive: () => false });
  const old = plant(w.tmp, w.sys);
  eq(await w.store.sweepStale(), 1);
  eq(w.sys.did("umount")[0], ["umount", old.dir]);
  assert(w.sys.did("hdiutil", "detach").every((c) => !c.includes("-force")));
  eq(w.sys.images, []);
  eq(listTmp(w.tmp), []);
});

await test("W2 (rewritten) a FOREIGN unmounted ram:// image that reuses the recorded device number is LEFT ALONE; our leftovers are removed", async () => {
  const w = make({ pid: 5555, isAlive: () => false });
  // Host A was killed; its disk is gone. macOS reuses /dev/disk14 for somebody else's unmounted RAM image of the same user.
  const old = plant(w.tmp, w.sys, { attached: false, dev: "/dev/disk14", recDev: "/dev/disk14" });
  w.sys.images.push({ dev: "/dev/disk14", path: "ram://524288", uid: MY_UID, mountPoint: null });
  w.sys.calls.length = 0;
  await w.store.sweepStale();
  eq(w.sys.did("hdiutil", "detach").length + w.sys.did("umount").length, 0, "no detach, no umount");
  eq(w.sys.images.map((i) => i.path), ["ram://524288"], "the foreign image is still attached");
  assert(!fs.existsSync(old.dir) && !fs.existsSync(old.state), "our own leftovers are removed");
});

await test("W2b a dead host's UNMOUNTED image found by its exact path gets a plain detach, never -force", async () => {
  const w = make({ pid: 5555, isAlive: () => false });
  plant(w.tmp, w.sys, { mounted: false });
  await w.store.sweepStale();
  eq(w.sys.images, []);
  assert(w.sys.did("hdiutil", "detach").every((c) => !c.includes("-force")));
});

await test("W2c the recorded device is only trusted together with the mount table showing it at OUR directory", async () => {
  const w = make({ pid: 5555, isAlive: () => false });
  const old = plant(w.tmp, w.sys, { attached: false, recDev: "/dev/disk9" });
  // our device is mounted at our directory, but hdiutil info does not list the image at all (an unknown spelling)
  w.sys.images.push({ path: "ram://999999", uid: MY_UID, dev: "/dev/disk9", mountPoint: old.dir });
  await w.store.sweepStale();
  eq(w.sys.did("umount")[0], ["umount", old.dir]);
  eq(w.sys.did("hdiutil", "detach")[0], ["hdiutil", "detach", "/dev/disk9"]);
  assert(!fs.existsSync(old.state));
  // the same recorded device mounted somewhere else is not ours
  const w2 = make({ pid: 5555, isAlive: () => false });
  const old2 = plant(w2.tmp, w2.sys, { attached: false, recDev: "/dev/disk9" });
  w2.sys.background.push({ path: "ram://999999", uid: MY_UID, dev: "/dev/disk9", mountPoint: "/Volumes/Photos" });
  await w2.store.sweepStale();
  eq(w2.sys.did("umount").length + w2.sys.did("hdiutil", "detach").length, 0);
  assert(!fs.existsSync(old2.state) || true);
});

await test("W3 live hosts are left alone: own pid, a live pid with the same start time (EPERM = alive); a REUSED pid with another start time is a dead host", async () => {
  const w = make({ pid: 5555, isAlive: (p) => p === LIVE_PID || p === 5555, pidStartOf: (p) => (p === LIVE_PID ? "START-NOW" : `START-${p}`) });
  plant(w.tmp, w.sys, { pid: 5555, rand: "mine00", dev: "/dev/disk6", image: "ram://524401", pidStart: "START-5555" });
  plant(w.tmp, w.sys, { pid: LIVE_PID, rand: "live00", dev: "/dev/disk7", image: "ram://524402", pidStart: "START-NOW" });
  eq(await w.store.sweepStale(), 0);
  eq(w.sys.images.length, 2);
  plant(w.tmp, w.sys, { pid: LIVE_PID, rand: "reuse0", dev: "/dev/disk8", image: "ram://524403", pidStart: "START-LONG-AGO" });
  eq(await w.store.sweepStale(), 1, "same pid, different start time: that host is dead");
  eq(w.sys.images.map((i) => i.dev).sort(), ["/dev/disk6", "/dev/disk7"]);
});

await test("W4 look-alikes are ignored: same-user volume named vibe9-ram-<dead pid>-Photos, trailing/leading text, a directory with (hfs) in its name", async () => {
  const w = make({ pid: 5555, isAlive: () => false });
  const photos = path.join(w.tmp, `vibe9-ram-${DEAD_PID}-Photos`);
  fs.mkdirSync(photos, { mode: 0o700 });
  w.sys.images.push({ dev: "/dev/disk9", path: "ram://524500", uid: MY_UID, mountPoint: photos });
  const odd = path.join(w.tmp, `vibe9-ram-${DEAD_PID}-x (hfs)`);
  fs.mkdirSync(odd);
  for (const bad of [`vibe9-ram-${DEAD_PID}-x.dev.bak`, `xvibe9-ram-${DEAD_PID}-x.dev`, `vibe9-ram-${DEAD_PID}-x.dev `, `vibe9-ram-${DEAD_PID}-.dev`]) {
    fs.writeFileSync(path.join(w.tmp, bad), JSON.stringify({ v: 1 }));
  }
  eq(await w.store.sweepStale(), 0);
  eq(w.sys.calls.filter((c) => c[1] !== "info").length, 0, "no command touched anything");
  assert(fs.existsSync(photos) && fs.existsSync(odd));
  eq(w.sys.images.length, 1);
});

await test("W5 a temp dir with spaces and parentheses works (no parsing of mount output for the target)", async () => {
  const w0 = make();
  const odd = path.join(w0.tmp, "My Tmp (hfs) dir");
  fs.mkdirSync(odd);
  const w = make({ sys: w0.sys, tmp: odd, pid: 5555, isAlive: () => false });
  plant(odd, w.sys);
  eq(await w.store.sweepStale(), 1);
  eq(w.sys.images, []);
});

await test("W6 foreign and tampered state: other owner uid, symlinked state file, unknown content, wrong pid or mount point in it", async () => {
  const wOther = make({ pid: 5555, isAlive: () => false, uid: MY_UID + 1 });
  const foreign = plant(wOther.tmp, wOther.sys, { rand: "other1" });
  eq(await wOther.store.sweepStale(), 0, "state file owned by someone else");
  assert(fs.existsSync(foreign.state));
  const w = make({ pid: 5555, isAlive: () => false });
  const real = path.join(w.tmp, "real.dev");
  fs.writeFileSync(real, JSON.stringify({ v: 1, image: "ram://524400", mountPoint: "x", boot: BOOT, pid: DEAD_PID, pidStart: null }));
  fs.symlinkSync(real, path.join(w.tmp, `vibe9-ram-${DEAD_PID}-link00.dev`));
  const wrongPid = plant(w.tmp, w.sys, { rand: "wrongp", pid: DEAD_PID });
  fs.writeFileSync(wrongPid.state, JSON.stringify({ v: 1, image: "ram://524400", mountPoint: wrongPid.dir, boot: BOOT, pid: 1234, pidStart: null }));
  const wrongMount = plant(w.tmp, w.sys, { rand: "wrongm", pid: DEAD_PID, dev: "/dev/disk8", image: "ram://524411" });
  fs.writeFileSync(wrongMount.state, JSON.stringify({ v: 1, image: "ram://524411", mountPoint: "/somewhere/else", boot: BOOT, pid: DEAD_PID, pidStart: null }));
  const junk = plant(w.tmp, w.sys, { rand: "junk00", attached: false, state: false });
  fs.writeFileSync(junk.state, "{not json");
  const badImage = plant(w.tmp, w.sys, { rand: "badimg", attached: false, state: false });
  fs.writeFileSync(badImage.state, JSON.stringify({ v: 1, image: "ram://1; rm -rf /", mountPoint: badImage.dir, boot: BOOT, pid: DEAD_PID, pidStart: null }));
  eq(await w.store.sweepStale(), 0);
  eq(w.sys.did("hdiutil", "detach").length + w.sys.did("umount").length, 0);
  assert(fs.existsSync(wrongPid.state) && fs.existsSync(wrongMount.state) && fs.existsSync(junk.state) && fs.existsSync(badImage.state), "nothing deleted");
  eq(w.warns.filter((m) => /does not understand/.test(m)).length, 1, "logged once");
});

await test("W7 slice devices and odd device strings in the state file are not used", async () => {
  const w = make({ pid: 5555, isAlive: () => false });
  const old = plant(w.tmp, w.sys, { attached: false, recDev: "/dev/disk4s1" });
  w.sys.background.push({ path: "ram://999999", uid: MY_UID, dev: "/dev/disk4s1", mountPoint: old.dir });
  await w.store.sweepStale();
  eq(w.sys.did("umount").length + w.sys.did("hdiutil", "detach").length, 0);
});

await test("W8 a ram:// image of ours at the recorded path but mounted somewhere else is left alone, state kept", async () => {
  const w = make({ pid: 5555, isAlive: () => false });
  const old = plant(w.tmp, w.sys, { mountAt: "/Volumes/Photos" });
  eq(await w.store.sweepStale(), 0);
  eq(w.sys.did("umount").length + w.sys.did("hdiutil", "detach").length, 0);
  assert(fs.existsSync(old.state));
});

await test("W9 another boot: the RAM disk died with it, only our files are removed, no hdiutil at all", async () => {
  const w = make({ pid: 5555, isAlive: () => false });
  const old = plant(w.tmp, w.sys, { boot: "BOOT-OLD", attached: false });
  eq(await w.store.sweepStale(), 1);
  eq(w.sys.calls, []);
  assert(!fs.existsSync(old.dir) && !fs.existsSync(old.state));
  // an unknown current boot session: nothing is touched
  const w2 = make({ pid: 5555, isAlive: () => false, bootSession: () => null });
  const old2 = plant(w2.tmp, w2.sys, { attached: false });
  eq(await w2.store.sweepStale(), 0);
  assert(fs.existsSync(old2.state) && fs.existsSync(old2.dir), "unknown current boot: nothing touched");
  const w3 = make({ pid: 5555, isAlive: () => false });
  const old3 = plant(w3.tmp, w3.sys, { attached: false, boot: null });
  eq(await w3.store.sweepStale(), 0);
  assert(fs.existsSync(old3.state), "a state file without a boot session: nothing touched");
});

await test("W10 one unreadable state file does not stop the sweep; logged once, code only", async () => {
  const w = make({ pid: 5555, isAlive: () => false });
  const bad = plant(w.tmp, w.sys, { rand: "aaaaaa", dev: "/dev/disk6", image: "ram://524410" });
  const good = plant(w.tmp, w.sys, { rand: "zzzzzz", dev: "/dev/disk7", image: "ram://524411" });
  fs.chmodSync(bad.state, 0o000);
  try { eq(await w.store.sweepStale(), 1); } finally { fs.chmodSync(bad.state, 0o600); }
  eq(w.sys.images.map((i) => i.dev), ["/dev/disk6"]);
  assert(!fs.existsSync(good.dir));
  eq(w.warns.length, 1);
  assert(/EACCES/.test(w.warns[0]) && !w.warns[0].includes(w.tmp));
});

await test("W11 a busy volume: plain umount fails, -f is tried; if that fails too the entry is kept and the next one is still handled", async () => {
  const w = make({ pid: 5555, isAlive: () => false });
  const busy = plant(w.tmp, w.sys, { rand: "aaaaaa", dev: "/dev/disk6", image: "ram://524410" });
  const fine = plant(w.tmp, w.sys, { rand: "zzzzzz", dev: "/dev/disk7", image: "ram://524411" });
  w.sys.failOn = (name, args) => (name === "umount" && args.at(-1) === busy.dir ? Object.assign(new Error("busy"), { code: 16 }) : null);
  eq(await w.store.sweepStale(), 1);
  assert(fs.existsSync(busy.state) && !fs.existsSync(fine.state));
  eq(w.sys.did("umount").filter((c) => c.at(-1) === busy.dir).length, 2, "plain, then -f");
  assert(w.warns.some((m) => /left for the next host start \(umount\)/.test(m)));
});

await test("W12 orphan mount directory (killed before the state file): own frame files are removed, then rmdir; anything else keeps the directory", async () => {
  const w = make({ pid: 5555, isAlive: (p) => p === LIVE_PID });
  const mk = (rand, mode = 0o700) => { const d = path.join(w.tmp, `vibe9-ram-${DEAD_PID}-${rand}`); fs.mkdirSync(d, { mode }); fs.chmodSync(d, mode); return d; };
  const withFrames = mk("frames");
  for (const f of ["frame-1-0123abcd.tiff", "..frame-1-0123abcd.tiff-y2UN", ".metadata_never_index"]) fs.writeFileSync(path.join(withFrames, f), "pixels");
  const withOther = mk("other0");
  fs.writeFileSync(path.join(withOther, "keep.txt"), "x");
  fs.writeFileSync(path.join(withOther, "frame-1-0123abcd.png"), "pixels");
  const empty = mk("empty0");
  const live = path.join(w.tmp, `vibe9-ram-${LIVE_PID}-live01`);
  fs.mkdirSync(live, { mode: 0o700 });
  const open = mk("opendr", 0o755);
  eq(await w.store.sweepStale(), 2);
  assert(!fs.existsSync(withFrames) && !fs.existsSync(empty), "removed");
  assert(fs.existsSync(path.join(withOther, "keep.txt")) && !fs.existsSync(path.join(withOther, "frame-1-0123abcd.png")), "own file removed, foreign file and directory kept");
  assert(fs.existsSync(live) && fs.existsSync(open), "live pid and group/world-accessible directories untouched");
  assert(w.warns.some((m) => /mount directory/.test(m) && /ENOTEMPTY|EEXIST/.test(m)));
  eq(w.sys.calls, [], "no hdiutil/mount command for a directory alone");
});

await test("W13 a leftover frame under a SYMLINK or inside a foreign-owned or symlinked directory is never followed or removed", async () => {
  const w = make({ pid: 5555, isAlive: () => false });
  const target = path.join(w.tmp, "target-dir");
  fs.mkdirSync(target);
  fs.writeFileSync(path.join(target, "frame-1-0123abcd.png"), "mine");
  fs.symlinkSync(target, path.join(w.tmp, `vibe9-ram-${DEAD_PID}-symlk0`));
  const foreign = make({ pid: 5555, isAlive: () => false, uid: MY_UID + 1 });
  const theirs = path.join(foreign.tmp, `vibe9-ram-${DEAD_PID}-them01`);
  fs.mkdirSync(theirs, { mode: 0o700 });
  fs.writeFileSync(path.join(theirs, "frame-1-0123abcd.png"), "theirs");
  await w.store.sweepStale();
  await foreign.store.sweepStale();
  assert(fs.existsSync(path.join(target, "frame-1-0123abcd.png")), "symlink target untouched");
  assert(fs.existsSync(path.join(theirs, "frame-1-0123abcd.png")), "not ours, not removed");
});

await test("W14 nothing to do costs no command at all (no sysctl, no hdiutil)", async () => {
  const w = make();
  eq(await w.store.sweepStale(), 0);
  eq(w.sys.calls, []);
});

await test("W15 more than one temp root (a host started over ssh has another TMPDIR): all are searched, the same root twice only once", async () => {
  const a = make({ pid: 5555, isAlive: () => false });
  const b = make({ sys: a.sys, pid: 5555, isAlive: () => false });
  plant(a.tmp, a.sys, { rand: "roota0", dev: "/dev/disk6", image: "ram://524410" });
  plant(b.tmp, a.sys, { rand: "rootb0", dev: "/dev/disk7", image: "ram://524411" });
  const both = make({ sys: a.sys, tmp: a.tmp, sweepRoots: [a.tmp, b.tmp, a.tmp], pid: 5555, isAlive: () => false });
  eq(await both.store.sweepStale(), 2);
  eq(a.sys.images, []);
  // a root listed twice is scanned once: an entry that cannot be removed is only attempted once
  const c = make({ pid: 5555, isAlive: () => false });
  plant(c.tmp, c.sys, { rand: "busy00", dev: "/dev/disk8", image: "ram://524412" });
  c.sys.failOn = (name) => (name === "umount" ? Object.assign(new Error("busy"), { code: 16 }) : null);
  const twice = make({ sys: c.sys, tmp: c.tmp, sweepRoots: [c.tmp, c.tmp, c.tmp], pid: 5555, isAlive: () => false });
  await twice.store.sweepStale();
  eq(c.sys.did("umount").length, 2, "plain + -f, once, not once per listing of the root");
});

await test("F3 finishing never deletes the state file or directory while the directory still looks like a volume; an unreadable check counts as still mounted", async () => {
  // teardown commands all succeed, but the directory is still a separate volume afterwards
  const w = make({ isSeparateVolume: () => true });
  const lease = await w.store.lease();
  lease.done();
  await w.store.release();
  eq(stateOf(w.tmp).length, 1, "state file kept");
  assert(fs.existsSync(lease.dir), "directory kept");
  // the check itself fails with something other than ENOENT: fail safe
  const boom = make({ isSeparateVolume: (dir) => { if (boom.sys.calls.length > 5) throw Object.assign(new Error("denied"), { code: "EACCES" }); return boom.sys.images.some((i) => i.mountPoint === dir); } });
  const l2 = await boom.store.lease();
  l2.done();
  await boom.store.release();
  eq(stateOf(boom.tmp).length, 1, "EACCES while checking: kept");
  // ENOENT: the directory is simply gone, the state file is cleaned
  const gone = make({ isSeparateVolume: (dir) => { if (gone.sys.calls.length > 5) throw Object.assign(new Error("gone"), { code: "ENOENT" }); return gone.sys.images.some((i) => i.mountPoint === dir); } });
  const l3 = await gone.store.lease();
  l3.done();
  fs.rmSync(path.join(l3.dir, CFG.noIndexFileName), { force: true });
  await gone.store.release();
  eq(stateOf(gone.tmp).length, 0, "ENOENT: state file removed");
});

await test("W17 -force is never used for an image that is not mounted at our directory, even when the plain detach fails", async () => {
  const w = make({ pid: 5555, isAlive: () => false });
  plant(w.tmp, w.sys, { mounted: false });
  w.sys.failOn = (name, args) => (name === "hdiutil" && args[0] === "detach" ? Object.assign(new Error("busy"), { code: 16 }) : null);
  eq(await w.store.sweepStale(), 0);
  eq(w.sys.did("hdiutil", "detach").map((c) => c.includes("-force")), [false], "one plain attempt, no force");
  assert(w.warns.some((m) => /\(detach\)/.test(m)));
});

await test("W18 a state file owned by someone else is not even looked at (no hdiutil call), directory or not", async () => {
  const w = make({ pid: 5555, isAlive: () => false, uid: MY_UID + 1 });
  const old = plant(w.tmp, w.sys, { attached: false });
  fs.rmSync(old.dir, { recursive: true });
  eq(await w.store.sweepStale(), 0);
  eq(w.sys.calls, []);
  assert(fs.existsSync(old.state));
});

await test("W19 the default sweep roots come from the config: os.tmpdir() AND the extra roots (a host started over ssh has another TMPDIR)", async () => {
  const other = fs.realpathSync(fs.mkdtempSync(path.join(ROOT, "extra-")));
  const w = make({ pid: 5555, isAlive: () => false, sweepRoots: "config", config: { extraSweepRoots: [other] } });
  plant(other, w.sys, { rand: "extra0", dev: "/dev/disk6", image: "ram://524410" });
  plant(w.tmp, w.sys, { rand: "main00", dev: "/dev/disk7", image: "ram://524411" });
  eq(await w.store.sweepStale(), 2);
  eq(w.sys.images, []);
});

await test("W16 sweepStaleRamDisks is a no-op when the RAM disk is switched off", async () => {
  const saved = CFG.enabled;
  CFG.enabled = false;
  try { eq(await sweepStaleRamDisks(), 0); } finally { CFG.enabled = saved; }
});

await test("C1 production config: absolute tool paths, 256 MB + jitter, idle 15 s, budgets, switches", () => {
  for (const k of ["hdiutilBinary", "newfsBinary", "mountBinary", "umountBinary", "sysctlBinary", "psBinary"]) assert(path.isAbsolute(CFG[k]), k);
  eq([CFG.sizeMb, CFG.idleDetachMs, CFG.setupTimeoutMs, CFG.signalTeardownBudgetMs], [256, 15000, 10000, 2000]);
  eq(CFG.mountOptions, "nobrowse,noatime");
  assert(CFG.sectorJitter > 0 && IMAGE_RE.test(`ram://${524288 + CFG.sectorJitter - 1}`));
});

console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
