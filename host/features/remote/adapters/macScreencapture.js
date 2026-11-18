// macOS capture through /usr/sbin/screencapture. node-screenshots needs ~30 s per frame on macOS 26.
// Returns the same { buffer, width, height, channels, format } as captureFull (raw RGBA, pixel size).
import { execFile as nodeExecFile } from "node:child_process";
import fs from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import { REMOTE_CONFIG } from "../REMOTE_CONFIG.js";
import { remoteLog } from "../utils/remoteLog.js";
import { createRamDiskStore } from "./macFrameStore.js";

// Pixel size of a node-screenshots Monitor; darwin dims are points, TileManager multiplies by scaleFactor.
export function expectedPixelSize(monitor) {
  const scale = monitor.scaleFactor() || 1;
  return { width: Math.round(monitor.width() * scale), height: Math.round(monitor.height() * scale) };
}

// screencapture -D number (1 = main display) for a monitor, or null when it cannot be proven.
// A non-primary display is only mapped by list position when no other display has the same pixel
// size, so a wrong number always shows up as a size mismatch instead of the wrong screen.
export function resolveDisplayNumber(monitor, listMonitors) {
  if (monitor.isPrimary()) return 1;
  const monitors = listMonitors();
  const index = monitors.findIndex((m) => m.id() === monitor.id());
  if (index < 0) return null;
  const want = expectedPixelSize(monitor);
  const ambiguous = monitors.some((m) => {
    if (m.id() === monitor.id()) return false;
    const size = expectedPixelSize(m);
    return size.width === want.width && size.height === want.height;
  });
  return ambiguous ? null : index + 1;
}

// ignoreIcc: keep the stored pixel values (what node-screenshots returns); sharp would otherwise convert to sRGB.
async function decodeToRgba(file) {
  const { default: sharp } = await import("sharp");
  const { data, info } = await sharp(file, { sequentialRead: true, ignoreIcc: true })
    .ensureAlpha()
    .raw()
    .toBuffer({ resolveWithObject: true });
  return { buffer: data, width: info.width, height: info.height, channels: info.channels };
}

// Messages of this class never contain paths, so they are safe to log; other errors are logged by code only.
class CaptureError extends Error {}
const safeReason = (err) => (err instanceof CaptureError ? err.message : `${err?.code ?? err?.name ?? "error"}`);

function runScreencapture({ execFile, binary, args, timeoutMs, killGraceMs }) {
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
    const child = execFile(binary, args, { windowsHide: true, maxBuffer: 1 << 16 }, (err) => {
      if (timedOut) return settle(new CaptureError("screencapture timed out"));
      if (err) return settle(new CaptureError(`screencapture failed (${err.code ?? err.signal ?? "error"})`));
      settle();
    });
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
  const isEnabledByConfig = deps.isEnabled ?? (() => REMOTE_CONFIG.pipeline.macCaptureBackend === "screencapture");

  const store = config.ramDisk?.enabled ? (deps.store ?? createRamDiskStore(config.ramDisk, { tmpdir: tmpRoot })) : null;
  let storeResult;

  // { dir } of the RAM disk, or null (logged once) when it cannot be made: frames then go through the disk.
  async function getStore() {
    if (!store) return null;
    storeResult ??= store.get().catch((err) => {
      log.warn(`screencapture RAM disk unavailable (${safeReason(err)}); frames go through the disk as ${config.diskImageFormat}`);
      return null;
    });
    return storeResult;
  }

  let consecutiveFailures = 0;
  let disabled = false;
  let swept = false;
  // Monitor ids whose captured size did not match the expected size (display numbering differs).
  const unmappable = new Set();
  const slots = new Map();

  function active() {
    return isEnabledByConfig() && !disabled;
  }

  function recordFailure(reason) {
    consecutiveFailures += 1;
    log.warn(`screencapture failed (${consecutiveFailures}/${config.failureLimit}): ${reason}`);
    if (consecutiveFailures < config.failureLimit || disabled) return;
    disabled = true;
    log.warn("screencapture disabled after repeated failures; using node-screenshots (slow on macOS 26)");
  }

  // Removes leftover private dirs of a previous host that was killed mid-capture.
  async function sweepStale() {
    if (swept) return;
    swept = true;
    const names = await fs.readdir(tmpRoot).catch(() => []);
    const uid = process.getuid?.();
    for (const name of names) {
      if (!name.startsWith(config.tempDirPrefix)) continue;
      const dir = path.join(tmpRoot, name);
      const st = await fs.lstat(dir).catch(() => null);
      if (!st || !st.isDirectory() || st.uid !== uid) continue;
      if (Date.now() - st.mtimeMs < config.staleTempMs) continue;
      await fs.rm(dir, { recursive: true, force: true }).catch(() => {});
    }
  }

  async function grab(displayNumber) {
    const ram = await getStore();
    // RAM disk: the mount point is 0700 and holds one frame per display. Disk: a fresh mkdtemp dir (0700) per capture.
    const dir = ram ? ram.dir : await fs.mkdtemp(path.join(tmpRoot, config.tempDirPrefix));
    const format = ram ? config.imageFormat : (config.diskImageFormat ?? config.imageFormat);
    const file = path.join(dir, `frame-${displayNumber}.${format}`);
    try {
      if (!ram) await fs.chmod(dir, 0o700);
      // -x no sound, -r no dpi metadata, no -C so the cursor is not captured.
      const args = ["-x", "-r", "-t", format, "-D", String(displayNumber), file];
      await runScreencapture({
        execFile, binary: config.binary, args, timeoutMs: config.timeoutMs, killGraceMs: config.killGraceMs
      });
      const stat = await fs.stat(file).catch(() => null);
      if (!stat || stat.size === 0) throw new CaptureError("screencapture produced no image");
      const img = await decode(file);
      if (!img?.buffer?.length || !img.width || !img.height || img.channels !== 4) throw new CaptureError("screencapture image is empty");
      if (img.buffer.length !== img.width * img.height * 4) throw new CaptureError("screencapture image size is inconsistent");
      return img;
    } finally {
      const removal = ram ? fs.rm(file, { force: true }) : fs.rm(dir, { recursive: true, force: true });
      await removal.catch((err) => log.warn(`screencapture temp cleanup failed (${safeReason(err)})`));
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
    if (!active()) return null;
    await sweepStale();
    try {
      const img = await grab(displayNumber);
      consecutiveFailures = 0;
      return img;
    } catch (err) {
      recordFailure(safeReason(err));
      return null;
    }
  }

  // fallback: () => Promise<result>, the node-screenshots path; used at most once per call.
  // monitors: () => Monitor[], only called for a non-primary display.
  async function capture({ monitor, monitors, fallback }) {
    if (!active()) return fallback();
    let displayNumber;
    let expected;
    try {
      expected = expectedPixelSize(monitor);
      displayNumber = unmappable.has(monitor.id()) ? null : resolveDisplayNumber(monitor, monitors);
    } catch (err) {
      recordFailure(`monitor lookup (${safeReason(err)})`);
      return fallback();
    }
    if (displayNumber === null) return fallback();
    const img = await singleFlight(displayNumber);
    if (!img) return fallback();
    if (img.width !== expected.width || img.height !== expected.height) {
      unmappable.add(monitor.id());
      log.warn(`screencapture display ${displayNumber} is ${img.width}x${img.height}, expected ${expected.width}x${expected.height}; using node-screenshots for this display`);
      return fallback();
    }
    return { buffer: img.buffer, width: img.width, height: img.height, channels: 4, format: inputFormat };
  }

  return {
    capture,
    isActive: active,
    _state: () => ({ consecutiveFailures, disabled, unmappable: [...unmappable] })
  };
}

export const macCapture = createMacCapture();
