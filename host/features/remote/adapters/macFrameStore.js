// Private RAM disk for macOS capture frames. screencapture can only write files, and an uncompressed
// 3456x2234 TIFF is 31 MB per frame: on the SSD that measured about 30 MB of disk traffic per capture.
//
// Lifetime: the RAM disk exists only while someone is capturing. It is attached on the first capture and detached
// idleDetachMs after the last capture finished (so normally nothing is mounted when the host quits). A kill -9 or a
// SIGKILL that wins the race against the signal handlers leaves it behind; it is found again by its state file
// (<tmp>/vibe9-ram-<pid>-<random>.dev, written right after the attach) and removed by the next host's sweep.
//
// Nothing is ever force-detached on the strength of a device number alone: hdiutil info must confirm that the device is a
// ram:// image of this user whose mount point is the one we recorded.
import { execFile as nodeExecFile, spawnSync as nodeSpawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { REMOTE_CONFIG } from "../REMOTE_CONFIG.js";
import { remoteLog } from "../utils/remoteLog.js";

const RAM_IMAGE_PREFIX = "ram://";

function defaultExec(binary, args, { timeoutMs, maxBuffer, input }) {
  return new Promise((resolve, reject) => {
    const child = nodeExecFile(binary, args, { timeout: timeoutMs, windowsHide: true, maxBuffer }, (err, stdout) => {
      if (err) reject(err);
      else resolve(String(stdout));
    });
    if (input !== undefined) child.stdin.end(input);
  });
}

function defaultSpawnSync(binary, args, { timeoutMs, maxBuffer, input }) {
  const r = nodeSpawnSync(binary, args, { timeout: timeoutMs, maxBuffer, input, encoding: "utf8", windowsHide: true });
  if (r.error) throw r.error;
  if (r.status !== 0) throw Object.assign(new Error(`${path.basename(binary)} exited ${r.status}`), { code: r.status });
  return String(r.stdout ?? "");
}

// hdiutil info JSON -> [{ image path, entities: [{ dev, mountPoint|null }], uid }] for RAM images only.
export function parseRamImages(json) {
  const images = Array.isArray(json?.images) ? json.images : [];
  return images
    .filter((img) => typeof img?.["image-path"] === "string" && img["image-path"].startsWith(RAM_IMAGE_PREFIX))
    .map((img) => ({
      uid: img["owner-uid"],
      entities: (Array.isArray(img["system-entities"]) ? img["system-entities"] : [])
        .map((e) => ({ dev: e?.["dev-entry"], mountPoint: e?.["mount-point"] ?? null }))
    }));
}

const defaultIsAlive = (pid) => {
  try { process.kill(pid, 0); return true; } catch (err) { return err.code !== "ESRCH"; }
};

// config: REMOTE_CONFIG.pipeline.macCapture.ramDisk. deps are for tests.
export function createRamDiskStore(config, deps = {}) {
  const exec = deps.exec ?? defaultExec;
  const spawnSync = deps.spawnSync ?? defaultSpawnSync;
  const log = deps.log ?? remoteLog;
  const tmpRoot = deps.tmpdir ?? os.tmpdir();
  const isAlive = deps.isAlive ?? defaultIsAlive;
  const now = deps.now ?? (() => Date.now());
  const uid = deps.uid ?? process.getuid?.();
  const pid = deps.pid ?? process.pid;
  const proc = deps.process ?? process;
  const setTimer = deps.setTimer ?? ((fn, ms) => setTimeout(fn, ms));
  const clearTimer = deps.clearTimer ?? ((t) => clearTimeout(t));
  // True when `dir` is a volume of its own (st_dev differs from `root`'s): an unmounted or ejected one is a plain directory.
  const isSeparateVolume = deps.isSeparateVolume ?? ((dir, root) => fs.statSync(dir).dev !== fs.statSync(root).dev);
  const stateNameRe = new RegExp(config.stateNamePattern);
  const dirNameRe = new RegExp(config.dirNamePattern);
  const deviceRe = new RegExp(config.devicePattern);
  const cmd = { timeoutMs: config.commandTimeoutMs, maxBuffer: config.commandMaxBuffer };

  const warned = new Set();
  const warnOnce = (kind, message) => {
    if (warned.has(kind)) return;
    warned.add(kind);
    log.warn(message);
  };
  const code = (err) => String(err?.code ?? err?.name ?? "error");

  let mounted = null;      // { dev, mountPoint, stateFile, root }
  let pending = null;      // setup in flight
  let failedUntil = 0;
  let active = 0;
  let idleTimer = null;
  let signalHandlers = null;
  let exitHandler = null;
  let shuttingDown = false;

  // ---- hdiutil info ------------------------------------------------------------------------------------------------
  const parseInfo = (jsonText) => parseRamImages(JSON.parse(jsonText));
  const toJsonArgs = ["-convert", "json", "-o", "-", "-"];
  const infoSync = () => {
    const plist = spawnSync(config.hdiutilBinary, ["info", "-plist"], cmd);
    return parseInfo(spawnSync(config.plutilBinary, toJsonArgs, { ...cmd, input: plist }));
  };
  const info = async () => {
    const plist = await exec(config.hdiutilBinary, ["info", "-plist"], cmd);
    return parseInfo(await exec(config.plutilBinary, toJsonArgs, { ...cmd, input: plist }));
  };
  // The RAM image of this user that owns `dev`, or null.
  const findImage = (images, dev) => images.find((img) => img.uid === uid && img.entities.some((e) => e.dev === dev)) ?? null;
  const mountPointsOf = (image) => image.entities.map((e) => e.mountPoint).filter(Boolean);

  // ---- teardown (synchronous: runs from signal and exit handlers too) ----------------------------------------------
  function unmountAndDetach(dev, mountPoint) {
    if (mountPoint) {
      try { spawnSync(config.umountBinary, [mountPoint], cmd); } catch {
        spawnSync(config.umountBinary, ["-f", mountPoint], cmd);
      }
    }
    try { spawnSync(config.hdiutilBinary, ["detach", dev], cmd); } catch {
      spawnSync(config.hdiutilBinary, ["detach", "-force", dev], cmd);
    }
  }

  // Detaches `dev` if it is still our RAM image, then removes the mount directory and the state file. Never throws.
  function teardown({ dev, mountPoint, stateFile }) {
    let image = null;
    try {
      image = findImage(infoSync(), dev);
    } catch (err) {
      // Cannot verify: leave everything (state file included) for the next sweep.
      warnOnce("verify", `screencapture RAM disk not verified, left for the next sweep (${code(err)})`);
      return false;
    }
    if (image) {
      const points = mountPointsOf(image);
      if (points.some((p) => p !== mountPoint)) {
        warnOnce("elsewhere", "screencapture RAM disk is mounted somewhere unexpected, left alone");
        return false;
      }
      try {
        unmountAndDetach(dev, points.length ? mountPoint : null);
      } catch (err) {
        warnOnce("detach", `screencapture RAM disk detach failed (${code(err)}); the next host start retries`);
        return false;
      }
    }
    try { fs.rmdirSync(mountPoint); } catch (err) {
      if (err.code !== "ENOENT") warnOnce("rmdir", `screencapture mount directory not removed (${code(err)})`);
    }
    try { fs.unlinkSync(stateFile); } catch (err) {
      if (err.code !== "ENOENT") warnOnce("unlink", `screencapture state file not removed (${code(err)})`);
    }
    return true;
  }

  // ---- signal / exit hooks -----------------------------------------------------------------------------------------
  function installHooks() {
    // prependListener: our synchronous teardown runs BEFORE the host's own (async) shutdown starts.
    signalHandlers = new Map();
    for (const sig of config.signals) {
      const handler = () => {
        shuttingDown = true;
        // releaseNow removes our listeners; if nobody else listens for this signal, Node is back to the default
        // action (exit) and the signal is raised again so the process still ends the way it would have.
        releaseNow();
        if (proc.listenerCount(sig) === 0) proc.kill(pid, sig);
      };
      signalHandlers.set(sig, handler);
      proc.prependListener(sig, handler);
    }
    exitHandler = () => { shuttingDown = true; releaseNow(); };
    proc.on("exit", exitHandler);
  }
  function removeHooks() {
    if (signalHandlers) for (const [sig, handler] of signalHandlers) proc.removeListener(sig, handler);
    signalHandlers = null;
    if (exitHandler) proc.removeListener("exit", exitHandler);
    exitHandler = null;
  }

  function releaseNow() {
    clearTimer(idleTimer);
    idleTimer = null;
    const m = mounted;
    mounted = null;
    pending = null;
    removeHooks();
    if (m) teardown(m);
  }

  // ---- setup -------------------------------------------------------------------------------------------------------
  async function runSetup(isAborted) {
    const check = () => { if (isAborted()) throw new Error("setup timed out"); };
    const root = fs.realpathSync(tmpRoot);
    const mountPoint = fs.mkdtempSync(path.join(root, `${config.mountPrefix}${pid}-`));
    const stateFile = `${mountPoint}${config.stateSuffix}`;
    const entry = { dev: null, mountPoint, stateFile, root };
    try {
      fs.chmodSync(mountPoint, 0o700);
      const sectors = Math.round((config.sizeMb * 1024 * 1024) / config.sectorBytes);
      const dev = (await exec(config.hdiutilBinary, ["attach", "-nomount", `${RAM_IMAGE_PREFIX}${sectors}`], cmd)).trim().split(/\s+/)[0];
      if (!deviceRe.test(dev)) throw new Error("hdiutil returned no device");
      entry.dev = dev;
      // Written first thing after the attach: a kill from here on leaves a trail the sweep can follow.
      fs.writeFileSync(stateFile, JSON.stringify({ dev }), { flag: "wx", mode: 0o600 });
      check();
      await exec(config.newfsBinary, ["-v", config.volumeName, dev], cmd);
      check();
      await exec(config.mountBinary, ["-t", "hfs", "-o", config.mountOptions, dev, mountPoint], cmd);
      check();
      fs.chmodSync(mountPoint, 0o700);
      fs.writeFileSync(path.join(mountPoint, config.noIndexFileName), "", { mode: 0o600 });
      const image = findImage(await info(), dev);
      check();
      if (!image || !mountPointsOf(image).includes(mountPoint)) throw new Error("RAM disk is not mounted where expected");
      if (!isSeparateVolume(mountPoint, root)) throw new Error("mount point is not a separate volume");
      return entry;
    } catch (err) {
      if (entry.dev) teardown(entry);
      else { try { fs.rmdirSync(mountPoint); } catch { /* nothing was created in it */ } }
      throw err;
    }
  }

  function setup() {
    let aborted = false;
    const work = runSetup(() => aborted);
    // A setup that outlives its time budget cleans up after itself when it finally returns.
    const bounded = new Promise((resolve, reject) => {
      const timer = setTimer(() => { aborted = true; reject(new Error("RAM disk setup timed out")); }, config.setupTimeoutMs);
      work.then((v) => { clearTimer(timer); resolve(v); }, (e) => { clearTimer(timer); reject(e); });
    });
    work.catch(() => {});
    return bounded;
  }

  // Still our mounted volume? (an eject from Finder or diskutil turns it into a plain directory on the real disk)
  function stillMounted(m) {
    try {
      return isSeparateVolume(m.mountPoint, m.root);
    } catch {
      return false;
    }
  }

  function armIdleTimer() {
    clearTimer(idleTimer);
    idleTimer = setTimer(() => {
      idleTimer = null;
      if (active > 0) return armIdleTimer();
      releaseNow();
    }, config.idleDetachMs);
    idleTimer?.unref?.();
  }

  return {
    // { dir, done() } for one capture; rejects when the RAM disk is not available (the caller falls back to the disk).
    async lease() {
      if (shuttingDown) throw new Error("host is shutting down");
      if (now() < failedUntil) throw new Error("RAM disk unavailable");
      if (mounted && !stillMounted(mounted)) {
        warnOnce("ejected", "screencapture RAM disk was unmounted behind our back; frames use the disk for a while");
        releaseNow();
        failedUntil = now() + config.setupRetryMs;
        throw new Error("RAM disk unmounted");
      }
      if (!mounted) {
        pending ??= setup();
        try {
          const ready = await pending;
          if (!mounted) {
            mounted = ready;
            installHooks();
          }
        } catch (err) {
          pending = null;
          failedUntil = now() + config.setupRetryMs;
          warnOnce("setup", `screencapture RAM disk unavailable (${code(err)}); frames go through the disk instead`);
          throw err;
        }
      }
      active += 1;
      clearTimer(idleTimer);
      idleTimer = null;
      const lease = mounted;
      let finished = false;
      return {
        dir: lease.mountPoint,
        done() {
          if (finished) return;
          finished = true;
          active -= 1;
          if (mounted === lease) armIdleTimer();
        }
      };
    },
    // True once a stop signal or the exit handler tore the disk down: captures still in flight then fail, and the caller must
    // not start a 30 s node-screenshots fallback (process.exit waits for that thread-pool job).
    isShuttingDown: () => shuttingDown,
    // Detaches now (idempotent). Also what the idle timer, the signal handlers and the exit handler run.
    release: releaseNow,
    // Removes the RAM disks of dead hosts (see the header). Synchronous, never throws, one bad entry does not stop it.
    sweepStale() {
      let root;
      let names;
      try {
        root = fs.realpathSync(tmpRoot);
        names = fs.readdirSync(root);
      } catch (err) {
        warnOnce("sweep-list", `screencapture RAM disk sweep could not list the temp dir (${code(err)})`);
        return 0;
      }
      let removed = 0;
      const nameSet = new Set(names);
      for (const name of names) {
        // A mount directory without a state file: killed between mkdtemp and the attach. Nothing is mounted on it; rmdir only.
        const dirMatch = dirNameRe.exec(name);
        if (dirMatch && !nameSet.has(`${name}${config.stateSuffix}`) && Number(dirMatch[1]) !== pid && !isAlive(Number(dirMatch[1]))) {
          const dir = path.join(root, name);
          try {
            const dst = fs.lstatSync(dir);
            if (dst.isDirectory() && dst.uid === uid && !isSeparateVolume(dir, root)) { fs.rmdirSync(dir); removed += 1; }
          } catch (err) {
            warnOnce(`sweep-dir-${code(err)}`, `screencapture RAM disk sweep skipped a mount directory (${code(err)})`);
          }
          continue;
        }
        const match = stateNameRe.exec(name);
        if (!match) continue;
        const ownerPid = Number(match[1]);
        if (ownerPid === pid || isAlive(ownerPid)) continue;
        const stateFile = path.join(root, name);
        try {
          const st = fs.lstatSync(stateFile);
          if (!st.isFile() || st.uid !== uid || st.size > config.stateFileMaxBytes) continue;
          const dev = JSON.parse(fs.readFileSync(stateFile, "utf8"))?.dev;
          if (typeof dev !== "string" || !deviceRe.test(dev)) continue;
          const mountPoint = path.join(root, name.slice(0, -config.stateSuffix.length));
          const dirStat = fs.lstatSync(mountPoint, { throwIfNoEntry: false });
          if (dirStat && (!dirStat.isDirectory() || dirStat.uid !== uid)) continue;
          if (teardown({ dev, mountPoint, stateFile })) removed += 1;
        } catch (err) {
          warnOnce(`sweep-${code(err)}`, `screencapture RAM disk sweep skipped an entry (${code(err)})`);
        }
      }
      return removed;
    },
    _mounted: () => mounted
  };
}

let defaultStore = null;
export function getRamDiskStore() {
  defaultStore ??= createRamDiskStore(REMOTE_CONFIG.pipeline.macCapture.ramDisk);
  return defaultStore;
}

// Called once at host start on darwin: a RAM disk left by a killed host disappears even if remote desktop is never used.
export function sweepStaleRamDisks() {
  const { ramDisk } = REMOTE_CONFIG.pipeline.macCapture;
  if (!ramDisk.enabled) return 0;
  return getRamDiskStore().sweepStale();
}
