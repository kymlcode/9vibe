// Looks at the macOS capture RAM disk of a SANDBOXED host while it streams (view-only): mount line, mount point owner and
// mode, a frame file's owner and mode as it exists for a few ms, the state file, and whether ownership is enforced.
// usage: node shared/tools/remote-frame-stat.mjs [--port 2399] [--seconds 12]
import { execFileSync, spawn } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { HEAD, TAIL, createSandbox } from "./lib/sandbox.mjs";

const here = path.dirname(fileURLToPath(import.meta.url));
const argv = process.argv.slice(2);
const opt = (k, d) => { const i = argv.indexOf(k); return i > -1 ? argv[i + 1] : d; };
const PORT = Number(opt("--port", 2399));
const SECONDS = Number(opt("--seconds", 12));
if (PORT === 2308 || PORT === 2208) { console.error("refusing the port of a real install"); process.exit(2); }
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const octal = (st) => (st.mode & 0o7777).toString(8);

const sb = createSandbox({ port: PORT });
const seen = { frames: new Map(), mount: null, stateFile: null, mountLine: null, noIndex: null };
try {
  sb.startHost();
  if (!(await sb.waitHealthy())) throw new Error("host did not start");
  const home = fs.realpathSync(sb.HOME);
  const env = { ...process.env, VIBE_HOST_URL: sb.URL, VIBE_HEAD: HEAD, VIBE_TAIL: TAIL };
  const probe = spawn(process.execPath, [path.join(here, "remote-view-probe.mjs"), "--duration", String(SECONDS)], { env, stdio: "ignore" });
  const end = Date.now() + (SECONDS + 3) * 1000;
  let lastMountCheck = 0;
  while (Date.now() < end) {
    let names = [];
    try { names = fs.readdirSync(home).filter((n) => n.startsWith("vibe9-ram-")); } catch { /* racing */ }
    for (const n of names) {
      const p = path.join(home, n);
      try {
        if (n.endsWith(".dev")) {
          const st = fs.statSync(p);
          seen.stateFile ??= { name: n.replace(/-[A-Za-z0-9]+\.dev$/, "-<random>.dev"), uid: st.uid, mode: octal(st), content: fs.readFileSync(p, "utf8") };
          continue;
        }
        const st = fs.statSync(p);
        seen.mount ??= { uid: st.uid, gid: st.gid, mode: octal(st), myUid: process.getuid() };
        for (const f of fs.readdirSync(p)) {
          const fst = fs.statSync(path.join(p, f));
          if (f === ".metadata_never_index") seen.noIndex = { uid: fst.uid, mode: octal(fst) };
          else if (!seen.frames.has(f.replace(/-[0-9a-f]{12}\./, "-<random>."))) seen.frames.set(f.replace(/-[0-9a-f]{12}\./, "-<random>."), { uid: fst.uid, mode: octal(fst), size: fst.size });
        }
      } catch { /* the file was deleted between readdir and stat: that is the point */ }
    }
    if (Date.now() - lastMountCheck > 1000) {
      lastMountCheck = Date.now();
      const line = execFileSync("/sbin/mount", [], { encoding: "utf8" }).split("\n").find((l) => l.includes(`${home}/vibe9-ram-`));
      if (line) seen.mountLine = line.replace(home, "<sandbox>").replace(/vibe9-ram-\d+-[A-Za-z0-9]+/, "vibe9-ram-<pid>-<random>");
    }
    await sleep(15);
  }
  probe.kill("SIGKILL");
} finally {
  sb.cleanup();
}
const flags = seen.mountLine?.match(/\(([^)]*)\)/)?.[1] ?? "";
console.log(JSON.stringify({
  mountLine: seen.mountLine,
  ownershipEnforced: seen.mountLine ? !/noowners|ignore ownership/i.test(flags) : null,
  mountPoint: seen.mount, stateFile: seen.stateFile, noIndexMarker: seen.noIndex,
  frameFilesSeen: Object.fromEntries(seen.frames)
}, null, 2));
