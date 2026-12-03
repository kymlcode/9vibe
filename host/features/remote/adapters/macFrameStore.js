// Private RAM disk for macOS capture frames. screencapture can only write files, and an uncompressed 3456x2234 TIFF is 31 MB:
// on the SSD that measured about 30 MB of disk traffic per capture.
//
// Principles (each one answers a failure mode that a review found):
//  * Fail safe, stop retrying. Any failure at or after the attach disables the RAM disk for the rest of the run (frames then go
//    through a private PNG directory); a failed teardown keeps the state file for the next host start. Nothing is retried on a timer.
//  * Identity is recorded, not guessed. Before the attach a state file <tmp>/vibe9-ram-<pid>-<random>.dev (0600) is written with
//    the exact image path `ram://<sectors>` (256 MB plus random sectors, so it is unique to this run), the mount point, the boot
//    session, and the owning pid with its start time. A device number is never trusted: macOS reuses them. The device to detach
//    is read from `hdiutil info -plist` for the image whose path equals the recorded one (owned by this user, exactly one).
//  * Plain before force. `umount` then `hdiutil detach` plain; `-force` only when that fails AND the image was seen mounted at our
//    own mount point. An image without a mount point of ours is never forced.
//  * Lifetime: attached on the first capture, detached idleDetachMs after the last one, so normally nothing is mounted at quit.
//    Stop signals and exit run the teardown synchronously with a time budget, before the host's own shutdown (macShutdown.js).
//  * Leftovers of a killed host are removed by sweepStale() (host start and first capture): dead pid (or a reused pid with another
//    start time), same boot session, same user, exactly the recorded image and mount point.
import { execFile as nodeExecFile, spawnSync as nodeSpawnSync } from "node:child_process";
import crypto from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { REMOTE_CONFIG } from "../REMOTE_CONFIG.js";
import { remoteLog } from "../utils/remoteLog.js";
import { parsePlist } from "./macPlist.js";
import { getShutdownHub } from "./macShutdown.js";

const RAM_IMAGE_PREFIX = "ram://";

function defaultExec(binary, args, { timeoutMs, maxBuffer }) {
  return new Promise((resolve, reject) => {
    nodeExecFile(binary, args, { timeout: timeoutMs, killSignal: "SIGKILL", maxBuffer, windowsHide: true }, (err, stdout) => {
      if (err) reject(err);
      else resolve(String(stdout));
    });
  });
}

function defaultSpawnSync(binary, args, { timeoutMs, maxBuffer }) {
  const r = nodeSpawnSync(binary, args, { timeout: timeoutMs, killSignal: "SIGKILL", maxBuffer, encoding: "utf8", windowsHide: true });
  if (r.error) throw r.error;
  if (r.status !== 0) throw Object.assign(new Error(`${path.basename(binary)} exited ${r.status}`), { code: r.status });
  return String(r.stdout ?? "");
}

// Parsed `hdiutil info -plist` -> RAM images only: [{ path, uid, entities: [{ dev, mountPoint|null }] }].
export function parseRamImages(plist) {
  const images = Array.isArray(plist?.images) ? plist.images : [];
  return images
    .filter((img) => typeof img?.["image-path"] === "string" && img["image-path"].startsWith(RAM_IMAGE_PREFIX))
    .map((img) => ({
      path: img["image-path"],
      uid: img["owner-uid"],
      entities: (Array.isArray(img["system-entities"]) ? img["system-entities"] : [])
        .map((e) => ({ dev: e?.["dev-entry"], mountPoint: e?.["mount-point"] ?? null }))
    }));
}

// Exported for the tests of the kill behaviour of the real command runner.
export const _spawnSyncForTest = defaultSpawnSync;

const defaultIsAlive = (pid) => {
  try { process.kill(pid, 0); return true; } catch (err) { return err.code !== "ESRCH"; }
};

const code = (err) => String(err?.code ?? err?.name ?? "error");

function resolveExistingTempDir() {
  const candidate = os.tmpdir();
  try {
    if (candidate && fs.existsSync(candidate) && fs.statSync(candidate).isDirectory()) return candidate;
  } catch {}
  return fs.existsSync("/private/tmp") ? "/private/tmp" : "/tmp";
}

// config: REMOTE_CONFIG.pipeline.macCapture.ramDisk. deps are for tests.
export function createRamDiskStore(config, deps = {}) {
  const exec = deps.exec ?? defaultExec;
  const spawnSync = deps.spawnSync ?? defaultSpawnSync;
  const log = deps.log ?? remoteLog;
  const hasExplicitTmp = Object.hasOwn(deps, "tmpdir") && deps.tmpdir !== undefined;
  const getTmpRoot = () => (hasExplicitTmp ? deps.tmpdir : resolveExistingTempDir());
  const tmpRoot = getTmpRoot();
  const hub = deps.hub ?? getShutdownHub();
  const isAlive = deps.isAlive ?? defaultIsAlive;
  const now = deps.now ?? (() => Date.now());
  const uid = deps.uid ?? process.getuid?.();
  const pid = deps.pid ?? process.pid;
  const random = deps.random ?? ((n) => crypto.randomInt(n));
  const setTimer = deps.setTimer ?? ((fn, ms) => setTimeout(fn, ms));
  const clearTimer = deps.clearTimer ?? ((t) => clearTimeout(t));
  const sweepRoots = deps.sweepRoots ?? [tmpRoot, ...config.extraSweepRoots];
  // True when `dir` is a volume of its own (st_dev differs from `root`'s): an unmounted or ejected one is a plain directory.
  const isVolume = deps.isSeparateVolume ?? ((dir, root) => fs.statSync(dir).dev !== fs.statSync(root).dev);
  const stateNameRe = new RegExp(config.stateNamePattern);
  const dirNameRe = new RegExp(config.dirNamePattern);
  const deviceRe = new RegExp(config.devicePattern);
  const imageRe = new RegExp(config.imagePathPattern);
  const ownFileRe = new RegExp(config.ownFilePattern);
  const cmd = { timeoutMs: config.commandTimeoutMs, maxBuffer: config.commandMaxBuffer };

  const warned = new Set();
  const warnOnce = (kind, message) => {
    if (warned.has(kind)) return;
    warned.add(kind);
    log.warn(message);
  };

  // Boot session and our own start time, read once.
  let bootCache;
  const bootSession = deps.bootSession ?? (() => {
    if (bootCache === undefined) {
      try { bootCache = spawnSync(config.sysctlBinary, ["-n", config.bootSessionKey], cmd).trim() || null; } catch { bootCache = null; }
    }
    return bootCache;
  });
  const startCache = new Map();
  const pidStartOf = deps.pidStartOf ?? ((p) => {
    if (p === pid && startCache.has(p)) return startCache.get(p);
    let out = null;
    try { out = spawnSync(config.psBinary, ["-o", "lstart=", "-p", String(p)], cmd).trim() || null; } catch { out = null; }
    if (p === pid) startCache.set(p, out);
    return out;
  });
  // hdiutil may report the mount point through another spelling of the same place (/var vs /private/var).
  const realOrSelf = (p) => { try { return fs.realpathSync(p); } catch { return p; } };
  const samePlace = (reported, ours) => reported === ours || realOrSelf(reported) === ours;

  const live = new Set();   // every RAM disk of this process that exists or is being set up
  let mounted = null;       // the one that is ready for captures
  let pending = null;
  let disabled = false;
  let active = 0;
  let idleTimer = null;
  let unsubscribe = null;

  const kept = (reason) => ({ done: false, reason });
  const report = (result) => {
    if (!result.done) warnOnce(`teardown-${result.reason}`, `screencapture RAM disk left for the next host start (${result.reason})`);
  };
  const disable = (kind, message) => {
    disabled = true;
    warnOnce(kind, `${message}; frames go through the disk as PNG for the rest of this run`);
  };

  // ---- drivers: the same step list runs synchronously (signal/exit) or asynchronously (everything else) -----------------
  const budgetError = () => Object.assign(new Error("time budget used up"), { code: "EBUDGET" });
  function runSync(gen, deadline) {
    let step = gen.next();
    while (!step.done) {
      const left = deadline - now();
      let res;
      if (left <= 0) res = { ok: false, err: budgetError() };
      else {
        try { res = { ok: true, out: spawnSync(step.value.bin, step.value.args, { ...cmd, timeoutMs: Math.min(cmd.timeoutMs, left) }) }; } catch (err) { res = { ok: false, err }; }
      }
      step = gen.next(res);
    }
    return step.value;
  }
  async function runAsync(gen, deadline) {
    let step = gen.next();
    while (!step.done) {
      const left = deadline - now();
      let res;
      if (left <= 0) res = { ok: false, err: budgetError() };
      else {
        try { res = { ok: true, out: await exec(step.value.bin, step.value.args, { ...cmd, timeoutMs: Math.min(cmd.timeoutMs, left) }) }; } catch (err) { res = { ok: false, err }; }
      }
      step = gen.next(res);
    }
    return step.value;
  }

  // ---- files ---------------------------------------------------------------------------------------------------------
  // Fail safe: anything but "the directory is plainly not a volume" counts as still mounted.
  function stillVolume(rec) {
    try { return isVolume(rec.mountPoint, rec.root); } catch (err) { return err.code !== "ENOENT"; }
  }

  // Deletes only what this code creates (frame files, screencapture's hidden temp file, the marker); owner-checked, no symlinks.
  function purgeOwnFiles(dir) {
    let names;
    try { names = fs.readdirSync(dir); } catch { return; }
    for (const name of names) {
      if (!ownFileRe.test(name)) continue;
      const file = path.join(dir, name);
      try {
        const st = fs.lstatSync(file);
        if (st.isFile() && st.uid === uid) fs.unlinkSync(file);
      } catch (err) {
        warnOnce(`purge-${code(err)}`, `screencapture leftover file not removed (${code(err)})`);
      }
    }
  }

  // The disk is gone: remove our directory and the state file. Never while the directory is still a volume.
  function finish(rec) {
    if (stillVolume(rec)) return kept("still mounted");
    purgeOwnFiles(rec.mountPoint);
    try { fs.rmdirSync(rec.mountPoint); } catch (err) {
      if (err.code !== "ENOENT") warnOnce(`rmdir-${code(err)}`, `screencapture mount directory not removed (${code(err)})`);
    }
    for (const file of [rec.stateFile, `${rec.stateFile}.tmp`]) {
      try { fs.unlinkSync(file); } catch (err) {
        if (err.code !== "ENOENT") warnOnce(`unlink-${code(err)}`, `screencapture state file not removed (${code(err)})`);
      }
    }
    return { done: true };
  }

  // ---- teardown steps ------------------------------------------------------------------------------------------------
  // rec: { image, mountPoint, stateFile, root, dev?, attachPending? }; own: created by this process (its in-memory device may be
  // used when `hdiutil info` itself is unusable and our private mount point is still a volume).
  function* reclaimSteps(rec, own) {
    let dev = null;
    let isMounted = false;
    const info = yield { bin: config.hdiutilBinary, args: ["info", "-plist"] };
    let images = null;
    if (info.ok) {
      try { images = parseRamImages(parsePlist(info.out)); } catch { images = null; }
    }
    if (images) {
      const found = images.filter((img) => img.uid === uid && img.path === rec.image);
      if (found.length > 1) return kept("ambiguous");
      if (found.length === 1) {
        const disks = found[0].entities.filter((e) => deviceRe.test(e.dev ?? ""));
        const points = found[0].entities.map((e) => e.mountPoint).filter(Boolean);
        if (disks.length !== 1) return kept("layout");
        if (points.some((p) => !samePlace(p, rec.mountPoint))) return kept("elsewhere");
        dev = disks[0].dev;
        isMounted = points.length > 0;
      } else if (rec.attachPending) {
        return kept("attach in flight");
      }
    }
    if (!dev && rec.dev) {
      // hdiutil info is unusable or does not show our image (no owner field, a spelling we do not know). The device was recorded
      // right after our own attach; the mount table is an independent witness that exactly this device is mounted on our private
      // directory (a pair no other process creates).
      const table = yield { bin: config.mountBinary, args: [] };
      const witness = table.ok && table.out.split("\n").some((line) => line.startsWith(`${rec.dev} on ${rec.mountPoint} (`));
      if (witness) {
        dev = rec.dev;
        isMounted = true;
      } else if (stillVolume(rec) || !images) {
        return kept("unverified");
      }
    } else if (!dev && !images) {
      return kept("unverified");
    }
    if (isMounted) {
      let u = yield { bin: config.umountBinary, args: [rec.mountPoint] };
      if (!u.ok) u = yield { bin: config.umountBinary, args: ["-f", rec.mountPoint] };
      if (!u.ok) return kept("umount");
    }
    if (dev) {
      let d = yield { bin: config.hdiutilBinary, args: ["detach", dev] };
      if (!d.ok && isMounted) d = yield { bin: config.hdiutilBinary, args: ["detach", "-force", dev] };
      if (!d.ok) return kept("detach");
    }
    return finish(rec);
  }

  // Signal and exit: synchronous, one shared time budget, before the host's own shutdown.
  function onShutdown() {
    clearTimer(idleTimer);
    idleTimer = null;
    const deadline = now() + config.signalTeardownBudgetMs;
    for (const rec of [...live]) {
      const result = runSync(reclaimSteps(rec, true), deadline);
      report(result);
      if (result.done) live.delete(rec);
    }
    mounted = null;
  }

  // ---- setup ---------------------------------------------------------------------------------------------------------
  const identity = (entry) => ({
    v: config.stateVersion, image: entry.image, mountPoint: entry.mountPoint, boot: bootSession(), pid, pidStart: pidStartOf(pid)
  });

  async function runSetup(abort) {
    const check = () => { if (abort.flag || hub.isShuttingDown()) throw new Error("setup aborted"); };
    const root = fs.realpathSync(getTmpRoot());
    const sectors = Math.round((config.sizeMb * 1024 * 1024) / config.sectorBytes) + random(config.sectorJitter);
    const mountPoint = fs.mkdtempSync(path.join(root, `${config.mountPrefix}${pid}-`));
    const entry = { image: `${RAM_IMAGE_PREFIX}${sectors}`, mountPoint, stateFile: `${mountPoint}${config.stateSuffix}`, root, dev: null, attachPending: false };
    live.add(entry);
    try {
      fs.chmodSync(mountPoint, config.dirMode);
      // Written BEFORE the attach: a kill from here on leaves a trail the sweep can follow by image path.
      fs.writeFileSync(entry.stateFile, JSON.stringify(identity(entry)), { flag: "wx", mode: 0o600 });
      check();
      entry.attachPending = true;
      let out;
      try {
        out = await exec(config.hdiutilBinary, ["attach", "-nomount", entry.image], cmd);
      } catch (err) {
        entry.attachPending = Boolean(err?.killed || err?.signal);   // a killed attach may still have completed
        throw err;
      }
      entry.attachPending = false;
      const dev = out.trim().split(/\s+/)[0];
      if (!deviceRe.test(dev)) throw new Error("hdiutil returned no device");
      entry.dev = dev;
      // Add the device to the state file (write + rename: a kill in between leaves the first version, which is still valid).
      const withDev = `${entry.stateFile}.tmp`;
      fs.writeFileSync(withDev, JSON.stringify({ ...identity(entry), dev }), { flag: "w", mode: 0o600 });
      fs.renameSync(withDev, entry.stateFile);
      check();
      await exec(config.newfsBinary, ["-v", config.volumeName, dev], cmd);
      check();
      await exec(config.mountBinary, ["-t", "hfs", "-o", config.mountOptions, dev, mountPoint], cmd);
      check();
      fs.chmodSync(mountPoint, config.dirMode);
      fs.writeFileSync(path.join(mountPoint, config.noIndexFileName), "", { mode: 0o600 });
      if (!isVolume(mountPoint, root)) throw new Error("mount point is not a separate volume");
      check();
      return entry;
    } catch (err) {
      const result = await runAsync(reclaimSteps(entry, true), now() + config.teardownBudgetMs);
      report(result);
      if (result.done) live.delete(entry);
      throw err;
    }
  }

  function setup() {
    const abort = { flag: false };
    const work = runSetup(abort);
    work.catch(() => {});
    return new Promise((resolve, reject) => {
      const timer = setTimer(() => { abort.flag = true; reject(new Error("RAM disk setup timed out")); }, config.setupTimeoutMs);
      work.then((v) => { clearTimer(timer); resolve(v); }, (e) => { clearTimer(timer); reject(e); });
    });
  }

  function maybeUnsubscribe() {
    if (unsubscribe && live.size === 0 && !pending) {
      unsubscribe();
      unsubscribe = null;
    }
  }

  async function start() {
    unsubscribe ??= hub.subscribe(onShutdown, { order: 1 });
    try {
      mounted = await setup();
    } finally {
      pending = null;
    }
  }

  // ---- release (idle, eject) -----------------------------------------------------------------------------------------
  async function release() {
    clearTimer(idleTimer);
    idleTimer = null;
    const rec = mounted;
    if (!rec) return;
    mounted = null;
    const result = await runAsync(reclaimSteps(rec, true), now() + config.teardownBudgetMs);
    report(result);
    if (result.done) live.delete(rec);
    else disable("release-failed", "screencapture RAM disk could not be detached");
    maybeUnsubscribe();
  }

  function armIdle() {
    clearTimer(idleTimer);
    idleTimer = setTimer(() => {
      idleTimer = null;
      if (active > 0) return armIdle();
      release().catch((err) => warnOnce("release-error", `screencapture RAM disk release failed (${code(err)})`));
    }, config.idleDetachMs);
    idleTimer?.unref?.();
  }

  // ---- sweep ---------------------------------------------------------------------------------------------------------
  function ownerIsDead(ownerPid, recPidStart) {
    if (ownerPid === pid) return false;
    if (!isAlive(ownerPid)) return true;
    // A live pid with another start time is a reused pid, not our dead host.
    if (!recPidStart) return false;
    const current = pidStartOf(ownerPid);
    return Boolean(current) && current !== recPidStart;
  }

  async function sweepState(root, name, ownerPid) {
    const stateFile = path.join(root, name);
    const st = fs.lstatSync(stateFile);
    if (!st.isFile() || st.uid !== uid || st.size > config.stateFileMaxBytes) return 0;
    const text = fs.readFileSync(stateFile, "utf8");   // a read error is an error (logged by code), not "invalid content"
    let rec;
    try { rec = JSON.parse(text); } catch { rec = null; }
    const mountPoint = path.join(root, name.slice(0, -config.stateSuffix.length));
    const valid = rec && rec.v === config.stateVersion && typeof rec.image === "string" && imageRe.test(rec.image)
      && rec.mountPoint === mountPoint && rec.pid === ownerPid && (rec.boot === null || typeof rec.boot === "string")
      && (rec.pidStart === null || typeof rec.pidStart === "string") && (rec.dev === undefined || typeof rec.dev === "string");
    if (!valid) {
      warnOnce("sweep-invalid", "screencapture RAM disk sweep skipped a state file it does not understand");
      return 0;
    }
    if (!ownerIsDead(ownerPid, rec.pidStart)) return 0;
    const dirStat = fs.lstatSync(mountPoint, { throwIfNoEntry: false });
    if (dirStat && (!dirStat.isDirectory() || dirStat.uid !== uid)) return 0;
    const bootNow = bootSession();
    if (!bootNow || !rec.boot) {
      warnOnce("sweep-boot", "screencapture RAM disk sweep cannot tell which boot a state file belongs to; left alone");
      return 0;
    }
    const full = { image: rec.image, mountPoint, stateFile, root, dev: typeof rec.dev === "string" && deviceRe.test(rec.dev) ? rec.dev : null };
    // Another boot: the RAM disk died with it, only our files are left.
    const result = rec.boot !== bootNow ? finish(full) : await runAsync(reclaimSteps(full, false), now() + config.teardownBudgetMs);
    report(result);
    return result.done ? 1 : 0;
  }

  // A mount directory without a state file (killed between mkdtemp and the first write): nothing can be mounted on it.
  function sweepOrphanDir(root, name, ownerPid) {
    if (ownerPid === pid || isAlive(ownerPid)) return 0;
    const dir = path.join(root, name);
    const st = fs.lstatSync(dir);
    if (!st.isDirectory() || st.uid !== uid || (st.mode & 0o077) !== 0) return 0;
    if (stillVolume({ mountPoint: dir, root })) return 0;
    purgeOwnFiles(dir);
    try { fs.rmdirSync(dir); return 1; } catch (err) {
      warnOnce(`sweep-dir-${code(err)}`, `screencapture RAM disk sweep skipped a mount directory (${code(err)})`);
      return 0;
    }
  }

  async function sweepStale() {
    const roots = [];
    for (const r of sweepRoots) {
      try {
        const real = fs.realpathSync(r);
        if (!roots.includes(real)) roots.push(real);
      } catch { /* a root that does not exist has no leftovers */ }
    }
    let removed = 0;
    for (const root of roots) {
      let names;
      try { names = fs.readdirSync(root); } catch (err) {
        warnOnce(`sweep-list-${code(err)}`, `screencapture RAM disk sweep could not list a temp dir (${code(err)})`);
        continue;
      }
      const nameSet = new Set(names);
      for (const name of names) {
        try {
          const stateMatch = stateNameRe.exec(name);
          const dirMatch = stateMatch ? null : dirNameRe.exec(name);
          if (stateMatch) removed += await sweepState(root, name, Number(stateMatch[1]));
          else if (dirMatch && !nameSet.has(`${name}${config.stateSuffix}`)) removed += sweepOrphanDir(root, name, Number(dirMatch[1]));
        } catch (err) {
          warnOnce(`sweep-${code(err)}`, `screencapture RAM disk sweep skipped an entry (${code(err)})`);
        }
      }
    }
    return removed;
  }

  // ---- lease ---------------------------------------------------------------------------------------------------------
  const healthy = (rec) => {
    try { return isVolume(rec.mountPoint, rec.root); } catch { return false; }
  };

  return {
    // { dir, done() } for one capture; rejects when the RAM disk is not available (the caller falls back to the disk).
    async lease() {
      if (hub.isShuttingDown()) throw new Error("host is shutting down");
      if (disabled) throw new Error("RAM disk disabled");
      if (mounted && !healthy(mounted)) {
        // Ejected behind our back: never write into the plain directory that is left, never try again.
        disable("ejected", "screencapture RAM disk was unmounted behind our back");
        release().catch((err) => warnOnce("release-error", `screencapture RAM disk release failed (${code(err)})`));
        throw new Error("RAM disk unmounted");
      }
      if (!mounted) {
        const waiting = (pending ??= start());
        try {
          await waiting;
        } catch (err) {
          if (pending === waiting) pending = null;
          disable("setup", `screencapture RAM disk unavailable (${code(err)})`);
          maybeUnsubscribe();
          throw err;
        }
      }
      active += 1;
      clearTimer(idleTimer);
      idleTimer = null;
      const entry = mounted;
      let finished = false;
      return {
        dir: entry.mountPoint,
        done() {
          if (finished) return;
          finished = true;
          active -= 1;
          if (mounted === entry && active === 0) armIdle();
        }
      };
    },
    // Detaches now (idempotent). What the idle timer runs.
    release,
    // What the stop signals and the exit event run (tests call it directly).
    shutdown: onShutdown,
    sweepStale,
    _state: () => ({ mounted: Boolean(mounted), disabled, live: live.size, active })
  };
}

let defaultStore = null;
export function getRamDiskStore() {
  defaultStore ??= createRamDiskStore(REMOTE_CONFIG.pipeline.macCapture.ramDisk);
  return defaultStore;
}

// Host start on darwin: a RAM disk left by a killed host disappears even if remote desktop is never used.
export async function sweepStaleRamDisks() {
  const { ramDisk } = REMOTE_CONFIG.pipeline.macCapture;
  if (!ramDisk.enabled) return 0;
  return getRamDiskStore().sweepStale();
}
