// Unit tests for the macOS RAM disk frame store: a fake hdiutil/newfs/mount/umount world, real temp directories.
// Run: node test/macFrameStore.test.mjs   (from host/)
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { createRamDiskStore, parseRamImages, sweepStaleRamDisks } from "../features/remote/adapters/macFrameStore.js";
import { REMOTE_CONFIG } from "../features/remote/REMOTE_CONFIG.js";

let pass = 0, fail = 0;
const test = (name, fn) =>
  Promise.resolve().then(fn)
    .then(() => { pass++; console.log(`  ✓ ${name}`); })
    .catch((e) => { fail++; console.error(`  ✗ ${name}\n    ${e.stack || e.message}`); });
const assert = (c, m) => { if (!c) throw new Error(m || "assert"); };
const eq = (a, b, m) => assert(JSON.stringify(a) === JSON.stringify(b), `${m || "eq"}: ${JSON.stringify(a)} !== ${JSON.stringify(b)}`);
const tick = () => new Promise((r) => setImmediate(r));

const ROOT = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), "mac-store-test-")));
process.on("exit", () => fs.rmSync(ROOT, { recursive: true, force: true }));

const CFG = REMOTE_CONFIG.pipeline.macCapture.ramDisk;
const MY_UID = process.getuid();
const DEAD_PID = 2147483646;
const LIVE_PID = 1; // launchd: process.kill(1, 0) is EPERM for a normal user, which must count as alive

// ---- the fake world ----------------------------------------------------------------------------------------------
function makeSystem() {
  const sys = { images: [], calls: [], nextDisk: 4, failOn: () => null, attachGate: null };
  const infoJson = () => JSON.stringify({
    images: sys.images.map((i) => ({
      "image-path": i.path, "owner-uid": i.uid,
      "system-entities": [{ "dev-entry": i.dev, ...(i.mountPoint ? { "mount-point": i.mountPoint } : {}) }]
    }))
  });
  const handle = (binary, args) => {
    const name = path.basename(binary);
    sys.calls.push([name, ...args]);
    const failure = sys.failOn(name, args);
    if (failure) throw failure;
    if (name === "hdiutil" && args[0] === "info") return "PLIST";
    if (name === "plutil") return infoJson();
    if (name === "hdiutil" && args[0] === "attach") {
      const dev = `/dev/disk${sys.nextDisk++}`;
      sys.images.push({ dev, path: args.at(-1), uid: MY_UID, mountPoint: null });
      return `${dev}          \n`;
    }
    if (name === "newfs_hfs") return "";
    if (name === "mount") {
      const img = sys.images.find((i) => i.dev === args.at(-2));
      img.mountPoint = args.at(-1);
      fs.chmodSync(img.mountPoint, 0o755); // a fresh HFS root is 0755
      return "";
    }
    if (name === "umount") {
      const img = sys.images.find((i) => i.mountPoint === args.at(-1));
      if (img) { img.mountPoint = null; fs.rmSync(path.join(args.at(-1), CFG.noIndexFileName), { force: true }); }
      return "";
    }
    if (name === "hdiutil" && args[0] === "detach") {
      const idx = sys.images.findIndex((i) => i.dev === args.at(-1));
      if (idx >= 0 && sys.images[idx].mountPoint && !args.includes("-force")) throw Object.assign(new Error("busy"), { code: 16 });
      if (idx >= 0) sys.images.splice(idx, 1);
      return "";
    }
    throw new Error(`unexpected command ${name} ${args.join(" ")}`);
  };
  sys.spawnSync = handle;
  sys.exec = async (binary, args) => {
    if (sys.attachGate && args[0] === "attach") await sys.attachGate;
    return handle(binary, args);
  };
  sys.did = (name, first) => sys.calls.filter((c) => c[0] === name && (first === undefined || c[1] === first));
  return sys;
}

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
  const tmp = fs.realpathSync(fs.mkdtempSync(path.join(ROOT, "t-")));
  const timers = [];
  const clock = { t: 1_000_000 };
  const warns = [];
  const proc = fakeProc();
  const store = createRamDiskStore({ ...CFG, ...(over.config ?? {}) }, {
    exec: sys.exec, spawnSync: sys.spawnSync, tmpdir: over.tmpdir ?? tmp, log: { warn: (m) => warns.push(m) }, pid: 4242, uid: over.uid ?? MY_UID,
    now: () => clock.t, process: proc, isAlive: over.isAlive,
    setTimer: (fn, ms) => { const h = { fn, ms, cleared: false, unref() {} }; timers.push(h); return h; },
    clearTimer: (h) => { if (h) h.cleared = true; },
    isSeparateVolume: over.isSeparateVolume ?? ((dir) => sys.images.some((i) => i.mountPoint === dir))
  });
  const fire = (ms) => { for (const h of timers.filter((x) => !x.cleared && x.ms === ms)) { h.cleared = true; h.fn(); } };
  return { sys, tmp, store, timers, clock, warns, proc, fire };
}
const listTmp = (tmp) => fs.readdirSync(tmp).sort();

// An old host's RAM disk: state file, mount directory, and (optionally) the attached/mounted image.
function plant(tmp, sys, { pid = DEAD_PID, rand = "aB3dE9", dev = "/dev/disk7", mounted = true, attached = true, imagePath = "ram://524288", imageUid = MY_UID, mountAt } = {}) {
  const base = `vibe9-ram-${pid}-${rand}`;
  const dir = path.join(tmp, base);
  fs.mkdirSync(dir, { mode: 0o700 });
  fs.writeFileSync(`${dir}.dev`, JSON.stringify({ dev }), { mode: 0o600 });
  if (attached) sys.images.push({ dev, path: imagePath, uid: imageUid, mountPoint: mounted ? (mountAt ?? dir) : null });
  return { dir, state: `${dir}.dev`, dev };
}

console.log("macFrameStore");

await test("P1 parseRamImages keeps only ram:// images and tolerates odd data", () => {
  const out = parseRamImages({ images: [
    { "image-path": "ram://100", "owner-uid": 501, "system-entities": [{ "dev-entry": "/dev/disk4", "mount-point": "/x" }] },
    { "image-path": "/Users/me/a.dmg", "owner-uid": 501, "system-entities": [{ "dev-entry": "/dev/disk5" }] },
    { "owner-uid": 501 }, null
  ] });
  eq(out, [{ uid: 501, entities: [{ dev: "/dev/disk4", mountPoint: "/x" }] }]);
  eq(parseRamImages({}), []);
  eq(parseRamImages(null), []);
});

await test("S1 setup: exact commands, 0700 mount point, state file 0600 with the device, no-index marker", async () => {
  const w = make();
  const lease = await w.store.lease();
  const sectors = (256 * 1024 * 1024) / 512;
  eq(w.sys.did("hdiutil", "attach")[0], ["hdiutil", "attach", "-nomount", `ram://${sectors}`]);
  eq(w.sys.did("newfs_hfs")[0], ["newfs_hfs", "-v", "vibe9cap", "/dev/disk4"]);
  const mountCall = w.sys.did("mount")[0];
  eq(mountCall, ["mount", "-t", "hfs", "-o", "nobrowse,noatime", "/dev/disk4", lease.dir]);
  assert(!mountCall.join(" ").includes("noowners"), "ownership stays enforced");
  assert(path.dirname(lease.dir) === w.tmp && path.basename(lease.dir).startsWith("vibe9-ram-4242-"), "named with the pid, in the temp root");
  eq(fs.statSync(lease.dir).mode & 0o777, 0o700, "mount point 0700 after mount");
  const state = `${lease.dir}.dev`;
  eq(JSON.parse(fs.readFileSync(state, "utf8")), { dev: "/dev/disk4" });
  eq(fs.statSync(state).mode & 0o777, 0o600);
  assert(fs.existsSync(path.join(lease.dir, ".metadata_never_index")), "Spotlight marker");
  lease.done();
});

await test("S2 one setup for concurrent and later leases; hooks installed once", async () => {
  const w = make();
  const [a, b] = await Promise.all([w.store.lease(), w.store.lease()]);
  const c = await w.store.lease();
  eq(w.sys.did("hdiutil", "attach").length, 1);
  assert(a.dir === b.dir && b.dir === c.dir);
  eq(w.proc.listenerCount("SIGTERM"), 1);
  eq(w.proc.listenerCount("exit"), 1);
  [a, b, c].forEach((l) => l.done());
});

await test("S3 attach without a device: rejected, nothing left, no retry within the retry window, retry after it", async () => {
  const sys = makeSystem();
  const realHandle = sys.spawnSync;
  let broken = true;
  sys.exec = async (b, args) => (broken && args[0] === "attach" ? "hdiutil: attach failed\n" : realHandle(b, args));
  const w = make({ sys });
  await w.store.lease().then(() => assert(false, "should reject"), () => {});
  eq(listTmp(w.tmp), []);
  eq(w.sys.did("hdiutil", "detach").length, 0);
  await w.store.lease().then(() => assert(false), (e) => assert(/unavailable/.test(e.message), e.message));
  eq(w.sys.calls.filter((c) => c[1] === "attach").length, 0, "no attach attempted inside the window");
  broken = false;
  w.clock.t += 60_001;
  const lease = await w.store.lease();
  assert(lease.dir, "works again after the window");
  lease.done();
});

await test("S4 newfs failure: verified detach, directory and state file removed", async () => {
  const w = make();
  w.sys.failOn = (name) => (name === "newfs_hfs" ? new Error("newfs") : null);
  await w.store.lease().then(() => assert(false), () => {});
  eq(w.sys.did("hdiutil", "detach").length, 1);
  eq(w.sys.images, []);
  eq(listTmp(w.tmp), []);
  eq(w.proc.listenerCount("exit"), 0, "no hooks for a failed setup");
});

await test("S5 mount failure: detached, no leftovers", async () => {
  const w = make();
  w.sys.failOn = (name) => (name === "mount" ? new Error("mount") : null);
  await w.store.lease().then(() => assert(false), () => {});
  eq(w.sys.images, []);
  eq(listTmp(w.tmp), []);
});

await test("S6 setup over its time budget: caller falls back at once, the late finish cleans up after itself", async () => {
  const w = make();
  let open;
  w.sys.attachGate = new Promise((r) => { open = r; });
  const leased = w.store.lease().then(() => "leased", (e) => e.message);
  await tick();
  w.fire(CFG.setupTimeoutMs);
  assert(/timed out/.test(await leased), "rejected by the budget");
  open();
  await new Promise((r) => setTimeout(r, 30));
  eq(w.sys.images, [], "late disk detached again");
  eq(listTmp(w.tmp), [], "no state file or directory left");
});

await test("S7 idle detach: unmount first, then a plain detach; directory, state file and hooks gone", async () => {
  const w = make();
  const lease = await w.store.lease();
  const dir = lease.dir;
  w.sys.calls.length = 0;
  lease.done();
  w.fire(CFG.idleDetachMs);
  const order = w.sys.calls.filter((c) => c[0] === "umount" || (c[0] === "hdiutil" && c[1] === "detach"));
  eq(order, [["umount", dir], ["hdiutil", "detach", "/dev/disk4"]]);
  eq(w.sys.images, []);
  eq(listTmp(w.tmp), []);
  eq([w.proc.listenerCount("SIGTERM"), w.proc.listenerCount("SIGINT"), w.proc.listenerCount("SIGHUP"), w.proc.listenerCount("exit")], [0, 0, 0, 0]);
});

await test("S8 a capture in progress keeps the disk: the idle timer re-arms instead of detaching", async () => {
  const w = make();
  const lease = await w.store.lease();
  lease.done();
  const second = await w.store.lease();
  w.fire(CFG.idleDetachMs);
  eq(w.sys.did("umount").length, 0, "still mounted while a lease is out");
  second.done();
  w.fire(CFG.idleDetachMs);
  eq(w.sys.did("umount").length, 1);
});

await test("S8b two captures overlap: the first one finishing does not detach the disk under the second", async () => {
  const w = make();
  const a = await w.store.lease();
  const b = await w.store.lease();
  a.done();
  w.fire(CFG.idleDetachMs);
  eq(w.sys.did("umount").length, 0, "second capture still running");
  assert(w.sys.images.length === 1);
  b.done();
  w.fire(CFG.idleDetachMs);
  eq(w.sys.images, []);
});

await test("S9 after a release the next lease attaches a fresh disk", async () => {
  const w = make();
  (await w.store.lease()).done();
  w.fire(CFG.idleDetachMs);
  const again = await w.store.lease();
  eq(w.sys.did("hdiutil", "attach").length, 2);
  eq(w.sys.images.length, 1);
  again.done();
});

await test("S10 ejected behind our back: no more frames into the leftover directory, retry window, clean state", async () => {
  const w = make();
  const lease = await w.store.lease();
  lease.done();
  fs.rmSync(path.join(lease.dir, CFG.noIndexFileName)); // what an eject takes with it
  w.sys.images[0].mountPoint = null; // unmounted by someone else
  await w.store.lease().then(() => assert(false, "must reject"), () => {});
  assert(w.warns.some((m) => /behind our back/.test(m)), "logged");
  eq(w.sys.images, [], "our image detached after verification");
  eq(listTmp(w.tmp), []);
  await w.store.lease().then(() => assert(false), () => {});
  eq(w.sys.did("hdiutil", "attach").length, 1, "no re-attach inside the retry window");
  w.clock.t += 60_001;
  (await w.store.lease()).done();
  eq(w.sys.did("hdiutil", "attach").length, 2);
});

await test("S11 SIGTERM: our synchronous teardown runs BEFORE the host's handler; the host keeps control of exiting", async () => {
  const w = make();
  const order = [];
  w.proc.on("SIGTERM", () => order.push(["host handler", w.sys.images.length]));
  const lease = await w.store.lease();
  lease.done();
  w.proc.emit("SIGTERM");
  eq(order, [["host handler", 0]], "the disk was already gone when the host's handler ran");
  eq(w.proc.kills, [], "no re-raise: the host's handler decides");
  eq(w.sys.images, []);
});

await test("S11b after a stop signal no new RAM disk is attached and isShuttingDown says so (idle detach does not set it)", async () => {
  const w = make();
  (await w.store.lease()).done();
  eq(w.store.isShuttingDown(), false);
  w.fire(CFG.idleDetachMs);
  eq(w.store.isShuttingDown(), false, "an idle detach is not a shutdown");
  (await w.store.lease()).done();
  w.proc.emit("SIGTERM");
  eq(w.store.isShuttingDown(), true);
  await w.store.lease().then(() => assert(false, "must reject"), (e) => assert(/shutting down/.test(e.message), e.message));
  eq(w.sys.did("hdiutil", "attach").length, 2, "no attach after the signal");
});

await test("S12 SIGHUP with nobody else listening: teardown, then the signal is raised again for the default action", async () => {
  const w = make();
  (await w.store.lease()).done();
  w.proc.emit("SIGHUP");
  eq(w.sys.images, []);
  eq(w.proc.kills, [[4242, "SIGHUP"]]);
  eq(w.proc.listenerCount("SIGHUP"), 0, "default behaviour restored");
});

await test("S13 exit handler detaches too and a second release is harmless", async () => {
  const w = make();
  (await w.store.lease()).done();
  w.proc.emit("exit");
  eq(w.sys.images, []);
  w.store.release();
  eq(w.sys.did("hdiutil", "detach").length, 1, "idempotent");
});

await test("S14 plain umount and plain detach are tried first, force only when they fail", async () => {
  const w = make();
  const lease = await w.store.lease();
  lease.done();
  w.sys.calls.length = 0;
  w.sys.failOn = (name, args) => (name === "umount" && !args.includes("-f") ? new Error("busy") : null);
  w.store.release();
  eq(w.sys.did("umount").map((c) => c.slice(1, -1)), [[], ["-f"]]);
  eq(w.sys.did("hdiutil", "detach").map((c) => c.includes("-force")), [false], "detach worked without force");
  eq(w.sys.images, []);
});

await test("S15 teardown never detaches a device it cannot prove is its own ram image", async () => {
  // not ram://, other user, mounted elsewhere, info failing: no umount, no detach, state file kept for the next sweep
  const cases = {
    notRam: (sys) => { sys.images[0].path = "/Users/me/disk.dmg"; },
    otherUser: (sys) => { sys.images[0].uid = MY_UID + 1; },
    elsewhere: (sys) => { sys.images[0].mountPoint = "/Volumes/Photos"; },
    infoFails: (sys) => { sys.failOn = (name, args) => (name === "hdiutil" && args[0] === "info" ? new Error("info") : null); }
  };
  for (const [label, tamper] of Object.entries(cases)) {
    const w = make();
    const lease = await w.store.lease();
    lease.done();
    const state = `${lease.dir}.dev`;
    tamper(w.sys);
    w.sys.calls.length = 0;
    w.store.release();
    eq([w.sys.did("umount").length, w.sys.did("hdiutil", "detach").length], [0, 0], label);
    if (label === "infoFails" || label === "elsewhere") assert(fs.existsSync(state), `${label}: state file kept`);
  }
});

// ---- sweep -------------------------------------------------------------------------------------------------------
await test("W1 dead host, mounted: unmounted, detached, directory and state file removed", () => {
  const w = make();
  const old = plant(w.tmp, w.sys);
  eq(w.store.sweepStale(), 1);
  eq(w.sys.did("umount")[0], ["umount", old.dir]);
  eq(w.sys.images, []);
  eq(listTmp(w.tmp), []);
});

await test("W2 dead host, attached but never mounted: detached without any umount", () => {
  const w = make();
  plant(w.tmp, w.sys, { mounted: false });
  w.store.sweepStale();
  eq(w.sys.did("umount").length, 0);
  eq(w.sys.did("hdiutil", "detach").length, 1);
  eq(w.sys.images, []);
  eq(listTmp(w.tmp), []);
});

await test("W3 live hosts are left alone: this process, a pid that exists (default isAlive: EPERM counts as alive)", () => {
  const w = make({ isAlive: undefined });
  plant(w.tmp, w.sys, { pid: 4242, rand: "mine00", dev: "/dev/disk6" });
  plant(w.tmp, w.sys, { pid: LIVE_PID, rand: "live00", dev: "/dev/disk7" });
  assert(listTmp(w.tmp).length === 4);
  eq(w.store.sweepStale(), 0);
  eq(w.sys.images.length, 2);
  eq(listTmp(w.tmp).length, 4);
});

await test("W4 names that only look similar are ignored: hostile same-user volume, trailing text, leading text, no state file", () => {
  const w = make();
  const photos = path.join(w.tmp, `vibe9-ram-${DEAD_PID}-Photos`);
  fs.mkdirSync(photos);
  w.sys.images.push({ dev: "/dev/disk9", path: "ram://1000", uid: MY_UID, mountPoint: photos });
  const odd = path.join(w.tmp, `vibe9-ram-${DEAD_PID}-x (hfs)`);
  fs.mkdirSync(odd);
  for (const bad of [`vibe9-ram-${DEAD_PID}-x.dev.bak`, `xvibe9-ram-${DEAD_PID}-x.dev`, `vibe9-ram-${DEAD_PID}-x.dev `, `vibe9-ram-${DEAD_PID}-.dev`]) {
    fs.writeFileSync(path.join(w.tmp, bad), JSON.stringify({ dev: "/dev/disk9" }));
  }
  eq(w.store.sweepStale(), 0);
  eq(w.sys.calls.filter((c) => c[0] !== "hdiutil" || c[1] !== "info").length, 0, "no command touched anything");
  eq(w.sys.images.length, 1);
  assert(fs.existsSync(photos) && fs.existsSync(odd));
});

await test("W5 temp root with spaces and parentheses works (no parsing of mount output)", () => {
  const w0 = make();
  const odd = path.join(w0.tmp, "My Tmp (hfs) dir");
  fs.mkdirSync(odd);
  const w = make({ sys: w0.sys, tmpdir: odd });
  plant(odd, w.sys);
  eq(w.store.sweepStale(), 1);
  eq(w.sys.images, []);
});

await test("W6 foreign files and images: other uid state file, other uid image, symlinks are left alone", () => {
  const w = make({ uid: MY_UID + 1 });
  const foreign = plant(w.tmp, w.sys, { rand: "other1" });
  eq(w.store.sweepStale(), 0, "state file owned by someone else");
  eq(w.sys.did("hdiutil", "detach").length, 0);
  assert(fs.existsSync(foreign.state));
  const w2 = make();
  plant(w2.tmp, w2.sys, { imageUid: MY_UID + 1 });
  w2.store.sweepStale();
  eq(w2.sys.did("hdiutil", "detach").length + w2.sys.did("umount").length, 0, "image owned by someone else");
  // a state file of someone else's, with no directory and no image behind it: nothing may touch it (not even delete it)
  const w4 = make({ uid: MY_UID + 1 });
  const lone = plant(w4.tmp, w4.sys, { attached: false, mounted: false });
  fs.rmSync(lone.dir, { recursive: true });
  eq(w4.store.sweepStale(), 0);
  assert(fs.existsSync(lone.state), "a foreign-owned state file is never deleted");
  eq(w4.sys.calls, []);
  const w3 = make();
  const real = path.join(w3.tmp, "real.dev");
  fs.writeFileSync(real, JSON.stringify({ dev: "/dev/disk7" }));
  fs.symlinkSync(real, path.join(w3.tmp, `vibe9-ram-${DEAD_PID}-link00.dev`));
  w3.sys.images.push({ dev: "/dev/disk7", path: "ram://1", uid: MY_UID, mountPoint: null });
  eq(w3.store.sweepStale(), 0, "symlinked state file");
  eq(w3.sys.images.length, 1);
});

await test("W7 slice devices and malformed state are rejected", () => {
  const w = make();
  plant(w.tmp, w.sys, { rand: "slice1", dev: "/dev/disk4s1" });
  plant(w.tmp, w.sys, { rand: "wrong1", dev: "/dev/rdisk4" });
  const junk = path.join(w.tmp, `vibe9-ram-${DEAD_PID}-junk00.dev`);
  fs.writeFileSync(junk, "{not json");
  const big = path.join(w.tmp, `vibe9-ram-${DEAD_PID}-big000.dev`);
  fs.writeFileSync(big, JSON.stringify({ dev: "/dev/disk7", pad: "x".repeat(4000) }));
  w.sys.images.push({ dev: "/dev/disk7", path: "ram://1", uid: MY_UID, mountPoint: null });
  eq(w.store.sweepStale(), 0);
  eq(w.sys.did("hdiutil", "detach").length, 0);
  eq(w.sys.images.length, 3);
});

await test("W8 only a ram:// image counts: a disk image or a volume at the same device is left alone", () => {
  const w = make();
  plant(w.tmp, w.sys, { imagePath: "/Users/me/Photos.dmg" });
  w.store.sweepStale();
  eq(w.sys.did("umount").length + w.sys.did("hdiutil", "detach").length, 0, "no umount, no detach");
  eq(w.sys.images.length, 1, "the disk image is still attached");
});

await test("W9 mounted somewhere unexpected: left alone, state file kept", () => {
  const w = make();
  const old = plant(w.tmp, w.sys, { mountAt: "/Volumes/Photos" });
  eq(w.store.sweepStale(), 0);
  eq(w.sys.did("umount").length + w.sys.did("hdiutil", "detach").length, 0);
  assert(fs.existsSync(old.state) && fs.existsSync(old.dir));
});

await test("W10 a bad entry (EACCES state file) does not stop the sweep; it is logged once with a code only", () => {
  const w = make();
  const bad = plant(w.tmp, w.sys, { rand: "aaaaaa", dev: "/dev/disk6" });
  const good = plant(w.tmp, w.sys, { rand: "zzzzzz", dev: "/dev/disk7" });
  fs.chmodSync(bad.state, 0o000);
  try {
    eq(w.store.sweepStale(), 1);
  } finally { fs.chmodSync(bad.state, 0o600); }
  eq(w.sys.images.map((i) => i.dev), ["/dev/disk6"], "only the good one was detached");
  assert(!fs.existsSync(good.dir), "good entry removed");
  eq(w.warns.length, 1);
  assert(/EACCES/.test(w.warns[0]) && !w.warns[0].includes(w.tmp), `code only: ${w.warns[0]}`);
});

await test("W11 EBUSY mid-sweep: that entry is kept for the next start, the next entry is still handled", () => {
  const w = make();
  const busy = plant(w.tmp, w.sys, { rand: "aaaaaa", dev: "/dev/disk6" });
  const fine = plant(w.tmp, w.sys, { rand: "zzzzzz", dev: "/dev/disk7" });
  w.sys.failOn = (name, args) => ((name === "umount" || (name === "hdiutil" && args[0] === "detach")) && args.at(-1).includes("aaaaaa") ? Object.assign(new Error("busy"), { code: 16 }) : null);
  w.sys.failOn = ((orig) => (name, args) => {
    if (name === "umount" && args.at(-1) === busy.dir) return Object.assign(new Error("busy"), { code: 16 });
    return orig(name, args);
  })(w.sys.failOn);
  eq(w.store.sweepStale(), 1);
  assert(fs.existsSync(busy.state), "busy entry kept");
  assert(!fs.existsSync(fine.state), "other entry done");
  assert(w.warns.some((m) => /detach failed/.test(m)));
});

await test("W12 a mount directory with user data in it is never emptied (rmdir, not rm -rf)", () => {
  const w = make();
  const old = plant(w.tmp, w.sys, { mounted: false, attached: false });
  fs.writeFileSync(path.join(old.dir, "important.txt"), "keep me");
  w.store.sweepStale();
  assert(fs.existsSync(path.join(old.dir, "important.txt")), "data survived");
  assert(!fs.existsSync(old.state), "state file handled");
  assert(w.warns.some((m) => /ENOTEMPTY|EEXIST/.test(m)), "logged by code");
});

await test("W13 a directory with the mount-point name that is a symlink or a file is not touched", () => {
  const w = make();
  const old = plant(w.tmp, w.sys, { mounted: false, attached: false });
  fs.rmSync(old.dir, { recursive: true });
  const target = path.join(w.tmp, "target-dir");
  fs.mkdirSync(target);
  fs.symlinkSync(target, old.dir);
  w.store.sweepStale();
  assert(fs.existsSync(target), "symlink target untouched");
  assert(fs.lstatSync(old.dir).isSymbolicLink(), "symlink not followed or removed");
  assert(fs.existsSync(old.state), "and the entry is skipped as a whole, state file included");
});

await test("W13b an orphan mount directory (no state file) of a dead host is removed with rmdir; live, foreign-owned, non-empty and lookalikes stay", () => {
  const w = make();
  const orphan = path.join(w.tmp, `vibe9-ram-${DEAD_PID}-orph01`);
  const live = path.join(w.tmp, `vibe9-ram-${LIVE_PID}-live01`);
  const full = path.join(w.tmp, `vibe9-ram-${DEAD_PID}-full01`);
  const look = path.join(w.tmp, `vibe9-ram-${DEAD_PID}-x (hfs)`);
  for (const d of [orphan, live, full, look]) fs.mkdirSync(d);
  fs.writeFileSync(path.join(full, "keep.txt"), "x");
  eq(w.store.sweepStale(), 1);
  assert(!fs.existsSync(orphan), "orphan removed");
  assert(fs.existsSync(live) && fs.existsSync(look) && fs.existsSync(path.join(full, "keep.txt")), "others untouched");
  assert(w.warns.some((m) => /mount directory/.test(m) && /ENOTEMPTY|EEXIST/.test(m)), "non-empty one logged by code");
  eq(w.sys.calls, [], "no hdiutil/mount command for a directory alone");
  const foreign = make({ uid: MY_UID + 1 });
  const theirs = path.join(foreign.tmp, `vibe9-ram-${DEAD_PID}-them01`);
  fs.mkdirSync(theirs);
  eq(foreign.store.sweepStale(), 0);
  assert(fs.existsSync(theirs), "not ours, not removed");
});

await test("W14 nothing to do costs no command at all", () => {
  const w = make();
  eq(w.store.sweepStale(), 0);
  eq(w.sys.calls, []);
});

await test("W15 sweepStaleRamDisks is a no-op when the RAM disk is switched off", () => {
  const saved = CFG.enabled;
  CFG.enabled = false;
  try { eq(sweepStaleRamDisks(), 0); } finally { CFG.enabled = saved; }
});

await test("C1 production config: absolute tool paths, 256 MB, idle 15 s, setup bounded, switches", () => {
  for (const k of ["hdiutilBinary", "plutilBinary", "newfsBinary", "mountBinary", "umountBinary"]) assert(path.isAbsolute(CFG[k]), k);
  eq([CFG.sizeMb, CFG.idleDetachMs, CFG.setupTimeoutMs], [256, 15000, 10000]);
  eq(CFG.mountOptions, "nobrowse,noatime");
  eq(CFG.signals, ["SIGTERM", "SIGINT", "SIGHUP"]);
});

console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
