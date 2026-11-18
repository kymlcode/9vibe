// macOS capture through /usr/sbin/screencapture. node-screenshots needs ~30 s per frame on macOS 26.
// Returns the same { buffer, width, height, channels, format } as captureFull (raw RGBA, pixel size).
import { execFile as nodeExecFile } from "node:child_process";
import crypto from "node:crypto";
import fs from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import { REMOTE_CONFIG } from "../REMOTE_CONFIG.js";
import { remoteLog } from "../utils/remoteLog.js";
import { getRamDiskStore } from "./macFrameStore.js";

const FRAME_NAME_BYTES = 6;

// Same identity MonitorManager uses (a Monitor id changes per run, and a pinned handle can go stale).
export function monitorIdentity(m) {
  return `${m.name()}|${m.width()}x${m.height()}|${m.x()},${m.y()}|scale=${m.scaleFactor()}`;
}

// Pixel size of a node-screenshots Monitor; darwin dims are points, TileManager multiplies by scaleFactor.
export function expectedPixelSize(monitor) {
  const scale = monitor.scaleFactor() || 1;
  return { width: Math.round(monitor.width() * scale), height: Math.round(monitor.height() * scale) };
}

// screencapture -D number for a monitor of a FRESH Monitor.all() list, or null when it cannot be told apart.
// -D 1 is the main display (the same CGDisplayIsMain notion as isPrimary()); the others follow in list order, so with one
// secondary display its number is 2 by definition. With more displays the order is not verified, so a display is only
// mapped when no other display has the same pixel size: a wrong number then shows up as a size mismatch.
export function resolveDisplayNumber(monitor, fresh) {
  const identity = monitorIdentity(monitor);
  const entry = fresh.find((m) => monitorIdentity(m) === identity);
  if (!entry) return null;
  if (entry.isPrimary()) return 1;
  const want = expectedPixelSize(entry);
  const twin = fresh.some((m) => {
    if (m === entry) return false;
    const size = expectedPixelSize(m);
    return size.width === want.width && size.height === want.height;
  });
  if (twin) return null;
  const secondaries = fresh.filter((m) => !m.isPrimary());
  return 2 + secondaries.indexOf(entry);
}

// ignoreIcc: keep the stored pixel values (what node-screenshots returns); sharp would otherwise convert to sRGB.
// depth uchar: a 16-bit TIFF must not turn into 16-bit raw data.
async function decodeToRgba(file) {
  const { default: sharp } = await import("sharp");
  const { data, info } = await sharp(file, { sequentialRead: true, ignoreIcc: true })
    .ensureAlpha()
    .raw({ depth: "uchar" })
    .toBuffer({ resolveWithObject: true });
  return { buffer: data, width: info.width, height: info.height, channels: info.channels };
}

// Messages of this class never contain paths, so they are safe to log; other errors are logged by code only.
class CaptureError extends Error {}
const safeReason = (err) => (err instanceof CaptureError ? err.message : `${err?.code ?? err?.name ?? "error"}`);

function runScreencapture({ execFile, binary, args, timeoutMs, killGraceMs, umask }) {
  return new Promise((resolve, reject) => {
    let settled = false;
    let timedOut = false;
    let timer = null;
    let graceTimer = null;
    const settle = (err) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      clearTimeout(graceTimer);
      if (err) reject(err);
      else resolve();
    };
    // The child inherits the umask at spawn: its hidden temp file and the frame are created 0600 (measured: 0644 without this).
    const previousUmask = umask(0o077);
    let child;
    try {
      child = execFile(binary, args, { windowsHide: true, maxBuffer: 1 << 16 }, (err) => {
        if (timedOut) return settle(new CaptureError("screencapture timed out"));
        if (err) return settle(new CaptureError(`screencapture failed (${err.code ?? err.signal ?? "error"})`));
        settle();
      });
    } finally {
      umask(previousUmask);
    }
    timer = setTimeout(() => {
      timedOut = true;
      child.kill("SIGKILL");
      // A child that ignores SIGKILL must not hang the capture forever.
      graceTimer = setTimeout(() => settle(new CaptureError("screencapture timed out")), killGraceMs);
    }, timeoutMs);
  });
}

export function createMacCapture(deps = {}) {
  const config = deps.config ?? REMOTE_CONFIG.pipeline.macCapture;
  const inputFormat = deps.inputFormat ?? REMOTE_CONFIG.pipeline.inputFormat;
  const execFile = deps.execFile ?? nodeExecFile;
  const decode = deps.decode ?? decodeToRgba;
  const log = deps.log ?? remoteLog;
  const tmpRoot = deps.tmpdir ?? os.tmpdir();
  const now = deps.now ?? (() => Date.now());
  const umask = deps.umask ?? ((mask) => process.umask(mask));
  const uid = deps.uid ?? process.getuid?.();
  const isEnabledByConfig = deps.isEnabled ?? (() => REMOTE_CONFIG.pipeline.macCaptureBackend === "screencapture");
  const store = "store" in deps ? deps.store : (config.ramDisk?.enabled ? getRamDiskStore() : null);

  if (deps.envInvalid ?? REMOTE_CONFIG.pipeline.macCaptureEnvInvalid) {
    log.warn("VIBE9_MAC_CAPTURE has an unknown value; using the default (screencapture). Known: screencapture, nodescreenshots");
  }

  let swept = false;
  const warned = new Set();
  const warnOnce = (kind, message) => {
    if (warned.has(kind)) return;
    warned.add(kind);
    log.warn(message);
  };
  // Per display number: consecutive failures and the cool-down before the next try.
  const displays = new Map();
  // Monitor identity -> time until which its captured size is not trusted (display numbering differs).
  const unmappable = new Map();
  const slots = new Map();
  const fallbackFlights = new Map();

  const displayState = (n) => {
    if (!displays.has(n)) displays.set(n, { failures: 0, backoffMs: 0, disabledUntil: 0 });
    return displays.get(n);
  };

  function recordFailure(n, reason) {
    const state = displayState(n);
    state.failures += 1;
    log.warn(`screencapture failed (display ${n}, ${state.failures}/${config.failureLimit}): ${reason}`);
    if (state.failures < config.failureLimit) return;
    state.backoffMs = state.backoffMs ? Math.min(state.backoffMs * 2, config.retryMaxMs) : config.retryInitialMs;
    state.disabledUntil = now() + state.backoffMs;
    log.warn(`screencapture paused for display ${n} for ${Math.round(state.backoffMs / 1000)} s; using node-screenshots meanwhile (slow on macOS 26)`);
  }

  function recordSuccess(n) {
    const state = displayState(n);
    state.failures = 0;
    state.backoffMs = 0;
    state.disabledUntil = 0;
  }

  // Removes leftover private dirs of a previous host that was killed mid-capture (disk fallback path only).
  async function sweepStale() {
    if (swept) return;
    swept = true;
    let names = [];
    try {
      names = await fs.readdir(tmpRoot);
    } catch (err) {
      warnOnce("temp-list", `screencapture temp sweep could not list the temp dir (${safeReason(err)})`);
      return;
    }
    for (const name of names) {
      if (!name.startsWith(config.tempDirPrefix)) continue;
      const dir = path.join(tmpRoot, name);
      try {
        const st = await fs.lstat(dir);
        if (!st.isDirectory() || st.uid !== uid) continue;
        if (now() - st.mtimeMs < config.staleTempMs) continue;
        await fs.rm(dir, { recursive: true, force: true });
      } catch (err) {
        warnOnce(`temp-${safeReason(err)}`, `screencapture temp sweep skipped an entry (${safeReason(err)})`);
      }
    }
  }

  async function removeQuietly(target, options) {
    try {
      await fs.rm(target, { force: true, ...options });
    } catch (err) {
      warnOnce(`cleanup-${safeReason(err)}`, `screencapture temp cleanup failed (${safeReason(err)})`);
    }
  }

  async function grab(displayNumber) {
    let lease = null;
    if (store) {
      try { lease = await store.lease(); } catch { /* the store logged it; the frame goes through a private temp dir */ }
    }
    // RAM disk: a 0700 mount point. Disk: a fresh mkdtemp dir (0700) per capture, PNG so it stays small.
    const dir = lease ? lease.dir : await fs.mkdtemp(path.join(tmpRoot, config.tempDirPrefix));
    const format = lease ? config.imageFormat : config.diskImageFormat;
    // A unique name per capture: a child that outlives its timeout cannot write into the next capture's file.
    const file = path.join(dir, `frame-${displayNumber}-${crypto.randomBytes(FRAME_NAME_BYTES).toString("hex")}.${format}`);
    try {
      if (!lease) await fs.chmod(dir, 0o700);
      // -x no sound, -r no dpi metadata, no -C so the cursor is not captured.
      const args = ["-x", "-r", "-t", format, "-D", String(displayNumber), file];
      await runScreencapture({
        execFile, binary: config.binary, args, timeoutMs: config.timeoutMs, killGraceMs: config.killGraceMs, umask
      });
      // screencapture creates the file with the umask; the directory (0700) is what keeps others out in the meantime.
      await fs.chmod(file, config.frameFileMode).catch((err) => { if (err.code !== "ENOENT") throw err; });
      const stat = await fs.stat(file).catch(() => null);
      if (!stat || stat.size === 0) throw new CaptureError("screencapture produced no image");
      let img;
      try {
        img = await decode(file);
      } finally {
        // The pixels are in memory now; the file goes right away.
        await removeQuietly(file);
      }
      if (!img?.buffer?.length || !img.width || !img.height || img.channels !== 4) throw new CaptureError("screencapture image is empty");
      if (img.buffer.length !== img.width * img.height * 4) throw new CaptureError("screencapture image size is inconsistent");
      return img;
    } finally {
      await removeQuietly(lease ? file : dir, lease ? {} : { recursive: true });
      lease?.done();
    }
  }

  // One screencapture per display at a time; callers arriving meanwhile share a single follow-up run.
  // The run resolves to the image, or null after logging a failure; every caller checks the size itself.
  function singleFlight(key) {
    const slot = slots.get(key) ?? { running: null, next: null };
    slots.set(key, slot);
    const start = () => {
      const p = run(key).finally(() => {
        if (slot.running === p) slot.running = null;
      });
      slot.running = p;
      return p;
    };
    if (slot.next) return slot.next;
    if (!slot.running) return start();
    slot.next = slot.running.then(() => {
      slot.next = null;
      return start();
    });
    return slot.next;
  }

  async function run(displayNumber) {
    if (!isEnabledByConfig() || store?.isShuttingDown?.()) return null;
    await sweepStale();
    try {
      const img = await grab(displayNumber);
      recordSuccess(displayNumber);
      return img;
    } catch (err) {
      recordFailure(displayNumber, safeReason(err));
      return null;
    }
  }

  // The node-screenshots fallback takes ~30 s: callers arriving during one share its result instead of starting more.
  function sharedFallback(key, fallback) {
    // Host is stopping: a 30 s node-screenshots job in the thread pool would hold process.exit for that long.
    if (store?.isShuttingDown?.()) return Promise.reject(new Error("host is shutting down"));
    const running = fallbackFlights.get(key);
    if (running) return running;
    const p = Promise.resolve().then(fallback).finally(() => {
      if (fallbackFlights.get(key) === p) fallbackFlights.delete(key);
    });
    fallbackFlights.set(key, p);
    return p;
  }

  // fallback: () => Promise<result>, the node-screenshots path; used at most once per call.
  // monitors: () => Monitor[], a fresh listing (called on every capture, ~1 ms).
  async function capture({ monitor, monitors, fallback }) {
    if (!isEnabledByConfig()) return fallback();
    let identity;
    let expected;
    let displayNumber;
    try {
      identity = monitorIdentity(monitor);
      expected = expectedPixelSize(monitor);
      displayNumber = resolveDisplayNumber(monitor, monitors());
    } catch (err) {
      recordFailure(0, `monitor lookup (${safeReason(err)})`);
      return sharedFallback(identity ?? "unknown", fallback);
    }
    const untrustedUntil = unmappable.get(identity) ?? 0;
    if (untrustedUntil && untrustedUntil <= now()) unmappable.delete(identity);
    if (displayNumber === null || untrustedUntil > now()) return sharedFallback(identity, fallback);
    if (displayState(displayNumber).disabledUntil > now()) return sharedFallback(identity, fallback);
    const img = await singleFlight(displayNumber);
    if (!img) return sharedFallback(identity, fallback);
    if (img.width !== expected.width || img.height !== expected.height) {
      unmappable.set(identity, now() + config.unmappableTtlMs);
      log.warn(`screencapture display ${displayNumber} is ${img.width}x${img.height}, expected ${expected.width}x${expected.height}; using node-screenshots for this display for a while`);
      return sharedFallback(identity, fallback);
    }
    return { buffer: img.buffer, width: img.width, height: img.height, channels: 4, format: inputFormat };
  }

  return {
    capture,
    isActive: isEnabledByConfig,
    _state: () => ({
      displays: Object.fromEntries([...displays].map(([n, s]) => [n, { ...s }])),
      unmappable: [...unmappable.keys()]
    })
  };
}

export const macCapture = createMacCapture();
