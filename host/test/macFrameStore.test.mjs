// Unit tests for the macOS RAM disk frame store (hdiutil/newfs/mount stubbed, real temp dirs).
// Run: node test/macFrameStore.test.mjs   (from host/)
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { createRamDiskStore } from "../features/remote/adapters/macFrameStore.js";
import { createMacCapture } from "../features/remote/adapters/macScreencapture.js";
import { REMOTE_CONFIG } from "../features/remote/REMOTE_CONFIG.js";

let pass = 0, fail = 0;
const test = (name, fn) =>
  Promise.resolve().then(fn)
    .then(() => { pass++; console.log(`  ✓ ${name}`); })
    .catch((e) => { fail++; console.error(`  ✗ ${name}\n    ${e.stack || e.message}`); });
const assert = (c, m) => { if (!c) throw new Error(m || "assert"); };
const eq = (a, b, m) => assert(JSON.stringify(a) === JSON.stringify(b), `${m || "eq"}: ${JSON.stringify(a)} !== ${JSON.stringify(b)}`);

const ROOT = fs.mkdtempSync(path.join(os.tmpdir(), "mac-store-test-"));
process.on("exit", () => fs.rmSync(ROOT, { recursive: true, force: true }));

const CFG = {
  enabled: true, sizeMb: 256, volumeName: "vibe9cap", mountPrefix: "vibe9-ram-", commandTimeoutMs: 1000,
  hdiutilBinary: "/usr/bin/hdiutil", newfsBinary: "/sbin/newfs_hfs", mountBinary: "/sbin/mount", umountBinary: "/sbin/umount"
};

// exec stub: script(binary, args) returns stdout or throws.
function harness(script = () => "", extra = {}) {
  const tmp = fs.mkdtempSync(path.join(ROOT, "t-"));
  const h = { tmp, calls: [], sync: [], exits: [] };
  const exec = async (binary, args) => {
    h.calls.push([path.basename(binary), ...args]);
    return script(binary, args, h);
  };
  const spawnSync = (binary, args) => { h.sync.push([path.basename(binary), ...args]); return { status: 0 }; };
  h.store = createRamDiskStore(CFG, { exec, spawnSync, tmpdir: tmp, onExit: (fn) => h.exits.push(fn), isAlive: extra.isAlive ?? (() => true) });
  return h;
}
// Mounting a fresh HFS volume gives its root mode 0755 (seen on macOS 26), so the stub does the same.
const okScript = (binary, args) => {
  if (binary.endsWith("/mount") && args[0] === "-t") fs.chmodSync(args.at(-1), 0o755);
  return binary.endsWith("hdiutil") && args[0] === "attach" ? "/dev/disk9          \t\n" : "";
};
const dirs = (tmp) => fs.readdirSync(tmp);

console.log("macFrameStore");

await test("S1 setup runs attach, newfs, mount with the exact arguments; 0700 mount point named with the pid", async () => {
  const h = harness(okScript);
  const { dir } = await h.store.get();
  const mountCall = h.calls.find((c) => c[0] === "mount" && c[1] === "-t");
  eq(h.calls.filter((c) => c[0] === "hdiutil")[0], ["hdiutil", "attach", "-nomount", `ram://${256 * 1024 * 2}`]);
  eq(h.calls.find((c) => c[0] === "newfs_hfs"), ["newfs_hfs", "-v", "vibe9cap", "/dev/disk9"]);
  eq(mountCall, ["mount", "-t", "hfs", "-o", "nobrowse", "/dev/disk9", dir]);
  assert(!mountCall.includes("noowners"), "permissions must stay enforced");
  assert(path.dirname(dir) === h.tmp && path.basename(dir).startsWith(`vibe9-ram-${process.pid}-`), "name has the pid");
  eq(fs.statSync(dir).mode & 0o777, 0o700);
});

await test("S2 setup happens once however often get() is called", async () => {
  const h = harness(okScript);
  const [a, b] = await Promise.all([h.store.get(), h.store.get()]);
  assert(a === b || a.dir === b.dir);
  await h.store.get();
  eq(h.calls.filter((c) => c[0] === "hdiutil" && c[1] === "attach").length, 1);
  eq(h.exits.length, 1);
});

await test("S3 a device-less hdiutil answer rejects and leaves nothing behind", async () => {
  const h = harness((binary, args) => (args[0] === "attach" ? "hdiutil: attach failed\n" : ""));
  let err = null;
  await h.store.get().catch((e) => { err = e; });
  assert(err, "rejected");
  eq(dirs(h.tmp), []);
  eq(h.calls.filter((c) => c[1] === "detach").length, 0, "nothing to detach");
});

await test("S4 newfs failure detaches the device", async () => {
  const h = harness((binary, args) => {
    if (binary.endsWith("newfs_hfs")) throw Object.assign(new Error("newfs"), { code: 1 });
    return okScript(binary, args);
  });
  await h.store.get().then(() => assert(false, "should reject"), () => {});
  eq(h.calls.filter((c) => c[1] === "detach"), [["hdiutil", "detach", "-force", "/dev/disk9"]]);
  eq(dirs(h.tmp), []);
  eq(h.exits.length, 0);
});

await test("S5 mount failure unmounts, detaches and removes the mount point", async () => {
  const h = harness((binary, args) => {
    if (binary.endsWith("mount") && args[0] === "-t") throw Object.assign(new Error("mount"), { code: 1 });
    return okScript(binary, args);
  });
  await h.store.get().then(() => assert(false, "should reject"), () => {});
  assert(h.calls.some((c) => c[1] === "detach" && c[3] === "/dev/disk9"), "detached");
  eq(dirs(h.tmp), []);
});

await test("S6 the exit hook force-unmounts and detaches synchronously", async () => {
  const h = harness(okScript);
  const { dir } = await h.store.get();
  eq(h.sync, []);
  h.exits[0]();
  eq(h.sync, [["umount", "-f", dir], ["hdiutil", "detach", "-force", "/dev/disk9"]]);
});

await test("S7 close() unmounts, detaches and removes the directory", async () => {
  const h = harness(okScript);
  const { dir } = await h.store.get();
  await h.store.close();
  assert(h.calls.some((c) => c[0] === "umount" && c[2] === dir), "umount");
  assert(h.calls.some((c) => c[0] === "hdiutil" && c[1] === "detach"), "detach");
  assert(!fs.existsSync(dir), "dir removed");
  eq(h.store._mounted(), null);
});

await test("S8 stale RAM disks of a dead host are detached; live, foreign and non-hfs mounts are left alone", async () => {
  const tmp = fs.mkdtempSync(path.join(ROOT, "t-"));
  const stale = path.join(tmp, "vibe9-ram-999999-aB3dE9");
  const live = path.join(tmp, "vibe9-ram-4242-zZ9yX8");
  const foreign = path.join(tmp, "someone-else");
  for (const d of [stale, live, foreign]) fs.mkdirSync(d);
  const calls = [];
  const exec = async (binary, args) => {
    calls.push([path.basename(binary), ...args]);
    if (binary.endsWith("/mount") && args.length === 0) {
      return [
        `/dev/disk3s1s1 on / (apfs, sealed, local, read-only, journaled)`,
        `/dev/disk5 on ${stale} (hfs, local, nodev, nosuid, mounted by me)`,
        `/dev/disk6 on ${live} (hfs, local, nodev, nosuid, mounted by me)`,
        `/dev/disk7 on ${foreign} (hfs, local, nodev, nosuid, mounted by me)`,
        `/dev/disk8 on ${path.join(tmp, "vibe9-ram-888-abcdef")} (apfs, local)`
      ].join("\n");
    }
    return okScript(binary, args);
  };
  const store = createRamDiskStore(CFG, { exec, spawnSync: () => ({}), tmpdir: tmp, onExit() {}, isAlive: (pid) => pid === 4242 });
  await store.get();
  const detached = calls.filter((c) => c[1] === "detach").map((c) => c[3]);
  assert(detached.includes("/dev/disk5"), "stale detached");
  assert(!detached.includes("/dev/disk6"), "live host's disk kept");
  assert(!detached.includes("/dev/disk7") && !detached.includes("/dev/disk8"), "foreign and non-hfs kept");
  assert(calls.some((c) => c[0] === "umount" && c[2] === stale), "stale unmounted");
  assert(!fs.existsSync(stale) && fs.existsSync(live) && fs.existsSync(foreign), "only the stale mount point removed");
});

// ---- integration with the capture module -------------------------------------------------------------------------
const CAP = {
  binary: "/usr/sbin/screencapture", imageFormat: "tiff", diskImageFormat: "png", timeoutMs: 100, killGraceMs: 50,
  failureLimit: 3, tempDirPrefix: "vibe9-cap-", staleTempMs: 60000, ramDisk: CFG
};
const mon = { id: () => 1, width: () => 4, height: () => 2, scaleFactor: () => 2, isPrimary: () => true };
const decode = async () => ({ buffer: Buffer.alloc(8 * 4 * 4), width: 8, height: 4, channels: 4 });

function capHarness(store, behave) {
  const tmp = fs.mkdtempSync(path.join(ROOT, "t-"));
  const h = { tmp, warns: [], args: [], files: [] };
  const execFile = (binary, args, opts, cb) => {
    h.args.push(args);
    const file = args[args.length - 1];
    h.files.push(file);
    behave(file, cb);
    return { kill() {} };
  };
  h.mc = createMacCapture({ config: CAP, inputFormat: "rgba", execFile, decode, tmpdir: tmp, store, isEnabled: () => true, log: { warn: (m) => h.warns.push(m) } });
  h.run = () => h.mc.capture({ monitor: mon, monitors: () => [mon], fallback: async () => ({ fallback: true }) });
  return h;
}
const writeOk = (file, cb) => { fs.writeFileSync(file, "x"); setImmediate(() => cb(null)); };

await test("I1 with a RAM disk the frame is a TIFF inside the mount, never in tmp, and removed after", async () => {
  const mount = fs.mkdtempSync(path.join(ROOT, "ram-"));
  const h = capHarness({ get: async () => ({ dir: mount }) }, writeOk);
  const res = await h.run();
  assert(res.width === 8, "frame returned");
  eq(path.dirname(h.files[0]), mount);
  eq(h.args[0].slice(0, 4), ["-x", "-r", "-t", "tiff"]);
  eq(fs.readdirSync(mount), [], "frame removed from the RAM disk");
  eq(fs.readdirSync(h.tmp), [], "nothing created in tmp");
});

await test("I2 the RAM disk frame is removed after a failed capture too", async () => {
  const mount = fs.mkdtempSync(path.join(ROOT, "ram-"));
  const h = capHarness({ get: async () => ({ dir: mount }) }, (file, cb) => { fs.writeFileSync(file, "partial"); setImmediate(() => cb(Object.assign(new Error("x"), { code: 1 }))); });
  eq(await h.run(), { fallback: true });
  eq(fs.readdirSync(mount), []);
});

await test("I3 RAM disk unavailable: PNG through a private tmp dir, one log line, no TIFF on disk", async () => {
  const h = capHarness({ get: async () => { throw Object.assign(new Error("no ram"), { code: 1 }); } }, writeOk);
  await h.run();
  await h.run();
  eq(h.args[0].slice(0, 4), ["-x", "-r", "-t", "png"]);
  assert(h.files.every((f) => f.endsWith(".png") && f.startsWith(h.tmp)), "png files in tmp");
  eq(h.warns.filter((w) => /RAM disk unavailable/.test(w)).length, 1, "logged once");
  assert(h.warns.every((w) => !w.includes(ROOT)), "no path logged");
  eq(fs.readdirSync(h.tmp), []);
});

await test("I4 ramDisk disabled in config: no store is created, TIFF-or-disk format rules apply", async () => {
  let created = false;
  const h = capHarness(null, writeOk);
  const mc = createMacCapture({ config: { ...CAP, ramDisk: { ...CFG, enabled: false } }, inputFormat: "rgba", execFile: (b, a, o, cb) => { created = true; writeOk(a.at(-1), cb); return { kill() {} }; }, decode, tmpdir: h.tmp, isEnabled: () => true, log: { warn() {} } });
  await mc.capture({ monitor: mon, monitors: () => [mon], fallback: async () => ({ fallback: true }) });
  assert(created, "captured");
  eq(fs.readdirSync(h.tmp), []);
});

await test("I5 production config: RAM disk on, 256 MB, absolute tool paths, PNG for the disk path", () => {
  const c = REMOTE_CONFIG.pipeline.macCapture;
  eq(c.ramDisk.enabled, true);
  eq(c.ramDisk.sizeMb, 256);
  eq(c.diskImageFormat, "png");
  for (const k of ["hdiutilBinary", "newfsBinary", "mountBinary", "umountBinary"]) assert(path.isAbsolute(c.ramDisk[k]), k);
});

console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
