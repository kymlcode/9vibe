// A fake hdiutil / newfs_hfs / mount / umount world for the macOS RAM disk tests. `hdiutil info -plist` answers with a real XML
// plist that contains <data>, <date>, <real> and <true/> values (which `plutil -convert json` refuses), and a few images that
// are not ours. Used by host/test/macFrameStore.test.mjs and by the child process of host/test/macShutdownHub.test.mjs.
import fs from "node:fs";
import path from "node:path";

export const MY_UID = process.getuid();
export const DEAD_PID = 2147483646;
export const LIVE_PID = 1; // launchd: process.kill(1, 0) is EPERM for a normal user, which must count as alive
export const BOOT = "BOOT-A";

const esc = (s) => String(s).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");

export function plistFor(images, alias = (mp) => mp) {
  const entity = (e) => `<dict><key>content-hint</key><string>Apple_HFS</string><key>dev-entry</key><string>${e.dev}</string>${e.mountPoint ? `<key>mount-point</key><string>${esc(alias(e.mountPoint))}</string>` : ""}</dict>`;
  const image = (i) => `<dict><key>autodiskmount</key><false/><key>image-path</key><string>${esc(i.path)}</string><key>image-type</key><string>读/写</string>`
    + `<key>icon-data</key><data>AAEC/w==</data><key>last-used</key><date>2026-11-19T01:02:03Z</date><key>scale</key><real>1.5</real><key>writeable</key><true/>`
    + `${i.uid === undefined ? "" : `<key>owner-uid</key><integer>${i.uid}</integer>`}`
    + `<key>system-entities</key><array>${(i.entities ?? [{ dev: i.dev, mountPoint: i.mountPoint }]).map(entity).join("")}</array></dict>`;
  return `<?xml version="1.0" encoding="UTF-8"?>\n<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n<plist version="1.0"><dict><key>framework</key><string>600.0.0</string><key>images</key><array>${images.map(image).join("")}</array></dict></plist>`;
}

export function makeSystem({ imageUid = MY_UID } = {}) {
  const sys = {
    // Images of other people that are always there: a disk image with data/date noise, a foreign RAM disk.
    background: [
      { path: "/Users/someone/Library/Photos.dmg", uid: MY_UID, dev: "/dev/disk20", mountPoint: "/Volumes/Photos" },
      { path: "ram://999", uid: MY_UID + 1, dev: "/dev/disk21", mountPoint: null }
    ],
    images: [], calls: [], nextDisk: 4, alias: (mp) => mp, failOn: () => null, attachGate: null, busyMounts: new Set(), volumeLies: 0, infoMode: "ok"
  };
  const handle = (binary, args) => {
    const name = path.basename(binary);
    sys.calls.push([name, ...args]);
    const failure = sys.failOn(name, args);
    if (failure) throw failure;
    if (name === "hdiutil" && args[0] === "info") {
      if (sys.infoMode === "throw") throw Object.assign(new Error("timeout"), { killed: true, signal: "SIGKILL" });
      return plistFor([...sys.background, ...sys.images], sys.alias);
    }
    if (name === "mount" && args.length === 0) {
      const mounted = [...sys.background, ...sys.images].filter((i) => i.mountPoint);
      return `/dev/disk3s1s1 on / (apfs, sealed, local, read-only, journaled)\n${mounted.map((i) => `${i.dev} on ${i.mountPoint} (hfs, local, nodev, nosuid, noatime, nobrowse, mounted by test)`).join("\n")}\n`;
    }
    if (name === "hdiutil" && args[0] === "attach") {
      const dev = `/dev/disk${sys.nextDisk++}`;
      sys.images.push({ dev, path: args.at(-1), uid: imageUid, mountPoint: null });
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
      const mp = args.at(-1);
      const img = sys.images.find((i) => i.mountPoint === mp);
      if (!img) throw Object.assign(new Error("not a mount point"), { code: 1 });
      if (sys.busyMounts.has(mp) && !args.includes("-f")) throw Object.assign(new Error("busy"), { code: 1 });
      img.mountPoint = null;
      for (const f of fs.readdirSync(mp)) fs.rmSync(path.join(mp, f), { recursive: true, force: true }); // the volume's files go with it
      return "";
    }
    if (name === "hdiutil" && args[0] === "detach") {
      const idx = sys.images.findIndex((i) => i.dev === args.at(-1));
      if (idx < 0) throw Object.assign(new Error("no such device"), { code: 1 });
      if (sys.images[idx].mountPoint && !args.includes("-force")) throw Object.assign(new Error("busy"), { code: 16 });
      sys.images.splice(idx, 1);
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
  // st_dev stand-in: a directory is a volume while an image is mounted on it (volumeLies: the first N answers say "no").
  sys.isSeparateVolume = (dir) => {
    if (sys.volumeLies > 0) { sys.volumeLies -= 1; return false; }
    return sys.images.some((i) => i.mountPoint === dir);
  };
  sys.ramImages = () => sys.images.map((i) => i.path);
  return sys;
}

// An old host's RAM disk: state file, mount directory, and (optionally) the attached/mounted image.
export function plant(tmp, sys, o = {}) {
  const { pid = DEAD_PID, rand = "aB3dE9", dev = "/dev/disk7", mounted = true, attached = true, image = "ram://524400", imageUid = MY_UID,
    boot = BOOT, pidStart = null, mountAt, state = true, mode = 0o700, recDev } = o;
  const dir = path.join(tmp, `vibe9-ram-${pid}-${rand}`);
  fs.mkdirSync(dir, { mode });
  fs.chmodSync(dir, mode);
  const stateFile = `${dir}.dev`;
  if (state) fs.writeFileSync(stateFile, JSON.stringify({ v: 1, image, mountPoint: dir, boot, pid, pidStart, ...(recDev ? { dev: recDev } : {}) }), { mode: 0o600 });
  if (attached) sys.images.push({ dev, path: image, uid: imageUid, mountPoint: mounted ? (mountAt ?? dir) : null });
  return { dir, state: stateFile, dev, image };
}
