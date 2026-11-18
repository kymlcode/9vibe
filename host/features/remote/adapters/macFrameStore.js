// Private RAM disk for macOS capture frames. screencapture can only write files, and an uncompressed
// 3456x2234 TIFF is 31 MB per frame: on the SSD that measured about 30 MB of disk traffic per capture
// (600 MB for 20 captures), i.e. several hundred MB/s while streaming. A RAM disk keeps the pixels in memory.
import { execFile as nodeExecFile, spawnSync as nodeSpawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";

const SECTOR_BYTES = 512;
const MOUNT_LINE = /^(\/dev\/disk\d+) on (\S+) \(hfs/;
const DEVICE = /^\/dev\/disk\d+$/;

function defaultExec(binary, args, timeoutMs) {
  return new Promise((resolve, reject) => {
    nodeExecFile(binary, args, { timeout: timeoutMs, windowsHide: true, maxBuffer: 1 << 20 }, (err, stdout) => {
      if (err) reject(err);
      else resolve(String(stdout));
    });
  });
}

// config: REMOTE_CONFIG.pipeline.macCapture.ramDisk. deps are for tests.
export function createRamDiskStore(config, deps = {}) {
  const exec = deps.exec ?? defaultExec;
  const spawnSync = deps.spawnSync ?? nodeSpawnSync;
  const tmpRoot = deps.tmpdir ?? os.tmpdir();
  const isAlive = deps.isAlive ?? ((pid) => {
    try { process.kill(pid, 0); return true; } catch (err) { return err.code === "EPERM"; }
  });
  const onExit = deps.onExit ?? ((fn) => process.on("exit", fn));
  const uid = process.getuid?.();

  let pending = null;
  let mounted = null;

  const run = (binary, args) => exec(binary, args, config.commandTimeoutMs);

  // Detaches RAM disks that a killed host left behind (mount point named with a pid that is gone).
  async function sweepStale() {
    const out = await run(config.mountBinary, []);
    for (const line of out.split("\n")) {
      const m = MOUNT_LINE.exec(line);
      if (!m) continue;
      const [, dev, mountPoint] = m;
      const named = new RegExp(`/${config.mountPrefix}(\\d+)-[A-Za-z0-9]+$`).exec(mountPoint);
      if (!named || isAlive(Number(named[1]))) continue;
      const st = fs.lstatSync(mountPoint, { throwIfNoEntry: false });
      if (!st || st.uid !== uid) continue;
      await run(config.umountBinary, ["-f", mountPoint]).catch(() => {});
      await run(config.hdiutilBinary, ["detach", "-force", dev]).catch(() => {});
      fs.rmdirSync(mountPoint, { throwIfNoEntry: false });
    }
  }

  async function teardownAsync(dev, mountPoint) {
    if (mountPoint) await run(config.umountBinary, ["-f", mountPoint]).catch(() => {});
    if (dev) await run(config.hdiutilBinary, ["detach", "-force", dev]).catch(() => {});
    if (mountPoint) fs.rmSync(mountPoint, { recursive: true, force: true });
  }

  async function setup() {
    await sweepStale().catch(() => {});
    const sectors = Math.round((config.sizeMb * 1024 * 1024) / SECTOR_BYTES);
    const dev = (await run(config.hdiutilBinary, ["attach", "-nomount", `ram://${sectors}`])).trim().split(/\s+/)[0];
    if (!DEVICE.test(dev)) throw new Error("hdiutil returned no device");
    let mountPoint = null;
    try {
      await run(config.newfsBinary, ["-v", config.volumeName, dev]);
      mountPoint = fs.mkdtempSync(path.join(tmpRoot, `${config.mountPrefix}${process.pid}-`));
      // nobrowse: hidden from Finder and the sidebar. Without noowners the 0700 below is enforced.
      await run(config.mountBinary, ["-t", "hfs", "-o", "nobrowse", dev, mountPoint]);
      fs.chmodSync(mountPoint, 0o700);
    } catch (err) {
      await teardownAsync(dev, mountPoint).catch(() => {});
      throw err;
    }
    mounted = { dev, mountPoint };
    onExit(() => {
      spawnSync(config.umountBinary, ["-f", mountPoint], { stdio: "ignore", timeout: config.commandTimeoutMs });
      spawnSync(config.hdiutilBinary, ["detach", "-force", dev], { stdio: "ignore", timeout: config.commandTimeoutMs });
      try { fs.rmdirSync(mountPoint); } catch { /* still mounted or gone */ }
    });
    return { dir: mountPoint };
  }

  return {
    // Resolves { dir } once the RAM disk is mounted, or rejects; the outcome is cached.
    get() {
      pending ??= setup();
      return pending;
    },
    async close() {
      if (!mounted) return;
      const { dev, mountPoint } = mounted;
      mounted = null;
      await teardownAsync(dev, mountPoint);
    },
    _mounted: () => mounted
  };
}
