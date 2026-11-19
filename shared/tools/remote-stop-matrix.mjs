// Stop-method matrix for the macOS capture RAM disk: starts a SANDBOXED host (temp HOME, port 2399, loopback), streams the
// screen view-only with remote-view-probe.mjs, stops the host in one of the ways a user can, and reports what is left
// behind (mounted RAM disk, state file, frame files). A leftover is then offered to a second host start in the same sandbox.
// usage: node shared/tools/remote-stop-matrix.mjs [--port 2399] [--only sigint,sigterm+kill9,sigterm,kill9] [--idle-wait 22] [--repeat N] [--active-only]
//
// Why a replay and not the CLI start path: the CLI always uses port 2308 and its shutdown runs `lsof ... | xargs kill -9` on
// that port, which would kill whatever real host listens there. So the server child is started the way the CLI starts it
// (`node host/index.js`, host/cli/core/lifecycle.js) and the CLI's shutdownAll sequence is replayed on the sandbox port:
// SIGTERM to the child and, in the same synchronous run, the exact lsof|xargs kill -9 line (with the sandbox port).
//   sigint        Ctrl+C: SIGINT to the child's process group (the terminal sends it to every process of the foreground group)
//   sigterm+kill9 shutdownAll (SIGINT/SIGTERM/SIGHUP to the CLI, tray quit, `host-real.sh stop`): SIGTERM, then kill -9 on the port
//   sigterm       a plain `kill <pid>`
//   kill9         `kill -9 <pid>`
// Safety: refuses 2308 and 2208, only sends view events (the probe enforces it), only removes RAM disks whose mount point is
// inside this sandbox's own temp dir.
import { execFileSync, execSync, spawn } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { parsePlist } from "../../host/features/remote/adapters/macPlist.js";
import { HEAD, TAIL, createSandbox } from "./lib/sandbox.mjs";

const here = path.dirname(fileURLToPath(import.meta.url));
const argv = process.argv.slice(2);
const opt = (k, d) => { const i = argv.indexOf(k); return i > -1 ? argv[i + 1] : d; };
const PORT = Number(opt("--port", 2399));
const IDLE_WAIT_S = Number(opt("--idle-wait", 22));
const REPEAT = Number(opt("--repeat", 1));      // repeats of every case, to measure the race against the CLI's kill -9
const ACTIVE_ONLY = argv.includes("--active-only");
const ONLY = opt("--only", "sigint,sigterm+kill9,sigterm,kill9").split(",");
if (PORT === 2308 || PORT === 2208) { console.error("refusing the port of a real install"); process.exit(2); }
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const run = (bin, args) => execFileSync(bin, args, { encoding: "utf8" });

const listenerPid = () => Number(run("lsof", ["-nP", "-ti", `TCP:${PORT}`, "-sTCP:LISTEN"].concat([])).split("\n")[0]) || null;
// ps, not kill(pid, 0): a process that already exited but is not reaped yet (zombie, state Z) is gone for our purposes.
const stateOf = (pid) => { try { return run("ps", ["-o", "stat=", "-p", String(pid)]).trim(); } catch { return ""; } };
const alive = (pid) => { const st = stateOf(pid); return st !== "" && !st.startsWith("Z"); };

// What is left that belongs to this sandbox.
function leftovers(home) {
  const real = fs.realpathSync(home);
  const mounts = run("/sbin/mount", []).split("\n").filter((l) => l.includes(`${real}/vibe9-ram-`));
  const entries = fs.existsSync(home) ? fs.readdirSync(home).filter((n) => n.startsWith("vibe9-ram-") || n.startsWith("vibe9-cap-")) : [];
  const frames = [];
  for (const m of mounts) {
    const mp = m.split(" on ")[1].split(" (")[0];
    for (const f of fs.readdirSync(mp)) if (f !== ".metadata_never_index") frames.push(f);
  }
  for (const n of entries) {
    const p = path.join(home, n);
    if (n.endsWith(".dev") || !fs.statSync(p).isDirectory()) continue;
    if (!mounts.some((m) => m.includes(` ${p} `))) for (const f of fs.readdirSync(p)) frames.push(`(plain dir) ${f}`);
  }
  const names = entries.map((n) => n.replace(/-[A-Za-z0-9]+(\.dev)?$/, (m, d) => `-<random>${d ?? ""}`).replace(/vibe9-(ram|cap)-\d+/, "vibe9-$1-<pid>"));
  return { names, mounts: mounts.length, stateFiles: entries.filter((n) => n.endsWith(".dev")).length, dirs: entries.filter((n) => !n.endsWith(".dev")).length, frames: frames.length };
}

// Removes a leftover of THIS sandbox only: a ram:// image of this user (from `hdiutil info -plist`, parsed by the host's own tolerant
// parser) whose mount point is inside this sandbox's temp dir. Plain umount/detach first, -force only if that fails.
// Never a device number taken from `mount` text.
function forceClean(home) {
  const real = fs.realpathSync(home);
  const doc = parsePlist(run("/usr/bin/hdiutil", ["info", "-plist"]));
  for (const image of Array.isArray(doc.images) ? doc.images : []) {
    if (typeof image["image-path"] !== "string" || !image["image-path"].startsWith("ram://") || image["owner-uid"] !== process.getuid()) continue;
    for (const entity of image["system-entities"] ?? []) {
      const mp = entity["mount-point"];
      if (typeof mp !== "string" || !mp.startsWith(`${real}/vibe9-ram-`) || !/^\/dev\/disk\d+$/.test(entity["dev-entry"] ?? "")) continue;
      try { run("/sbin/umount", [mp]); } catch { try { run("/sbin/umount", ["-f", mp]); } catch { /* reported by the next leftovers() */ } }
      try { run("/usr/bin/hdiutil", ["detach", entity["dev-entry"]]); } catch { try { run("/usr/bin/hdiutil", ["detach", "-force", entity["dev-entry"]]); } catch { /* idem */ } }
    }
  }
}

function startProbe(sb, durationS) {
  const env = { ...process.env, VIBE_HOST_URL: sb.URL, VIBE_HEAD: HEAD, VIBE_TAIL: TAIL };
  const child = spawn(process.execPath, [path.join(here, "remote-view-probe.mjs"), "--duration", String(durationS), "--label", "stop-matrix"], { env, stdio: ["ignore", "pipe", "pipe"] });
  let out = "";
  child.stdout.on("data", (d) => { out += d; });
  child.stderr.on("data", (d) => { out += d; });
  const done = new Promise((r) => child.on("exit", () => r(out)));
  return { child, done };
}

async function waitFor(fn, ms) { const end = Date.now() + ms; while (Date.now() < end) { if (fn()) return true; await sleep(100); } return false; }

async function runCase(method, streamActive) {
  const sb = createSandbox({ port: PORT });
  const row = { method, stream: streamActive ? "active" : `stopped ${IDLE_WAIT_S} s earlier` };
  try {
    sb.startHost();
    if (!(await sb.waitHealthy())) throw new Error("host did not start");
    const hostPid = listenerPid();
    const probe = startProbe(sb, streamActive ? 120 : 4);
    if (streamActive) {
      row.mountedWhileStreaming = await waitFor(() => leftovers(sb.HOME).mounts === 1, 15000);
      await sleep(3000);
      row.during = leftovers(sb.HOME);
    } else {
      await probe.done;
      await sleep(IDLE_WAIT_S * 1000);
      row.beforeStop = leftovers(sb.HOME);
    }
    const t0 = Date.now();
    if (method === "sigint") process.kill(-hostPid, "SIGINT");
    else if (method === "sigterm+kill9") {
      process.kill(hostPid, "SIGTERM");
      // the exact line of host/cli/core/lifecycle.js killProcessOnPort, with the sandbox port
      execSync(`lsof -ti tcp:${PORT} -sTCP:LISTEN | xargs kill -9 2>/dev/null || true`, { stdio: "ignore" });
    } else if (method === "sigterm") process.kill(hostPid, "SIGTERM");
    else if (method === "kill9") process.kill(hostPid, "SIGKILL");
    const gone = await waitFor(() => !alive(hostPid), 20000);
    row.hostExitMs = gone ? Date.now() - t0 : null;
    if (!gone) row.hostStateAfter20s = stateOf(hostPid);
    await sleep(500);
    row.afterStop = leftovers(sb.HOME);
    probe.child.kill("SIGKILL");
    const left = row.afterStop.mounts + row.afterStop.stateFiles + row.afterStop.dirs;
    if (left > 0) {
      sb.startHost();
      const up = await sb.waitHealthy();
      await sleep(1500);
      row.afterNextStart = up ? leftovers(sb.HOME) : "second host did not start";
      const pid2 = listenerPid();
      if (pid2) { process.kill(pid2, "SIGTERM"); await waitFor(() => !alive(pid2), 6000); }
    }
  } catch (err) {
    row.error = err.message;
  } finally {
    const rest = fs.existsSync(sb.HOME) ? leftovers(sb.HOME) : null;
    if (rest && rest.mounts) { forceClean(sb.HOME); row.forceCleaned = true; }
    sb.cleanup();
    row.sandboxRemoved = !fs.existsSync(sb.HOME);
  }
  return row;
}

const results = [];
for (const method of ONLY) {
  for (const streamActive of ACTIVE_ONLY ? [true] : [true, false]) for (let rep = 0; rep < REPEAT; rep++) {
    const row = await runCase(method, streamActive);
    results.push(row);
    console.log(JSON.stringify(row));
  }
}
console.log("\n| stop method | stream | host gone after | disk mounted | state file | frame files | after next start |");
console.log("|---|---|---|---|---|---|---|");
for (const r of results) {
  const a = r.afterStop;
  const n = r.afterNextStart;
  const fmt = (o) => (o && typeof o === "object" ? `${o.mounts} mounted, ${o.stateFiles} state, ${o.frames} frames` : (o ?? "n/a"));
  console.log(`| ${r.method} | ${r.stream} | ${r.hostExitMs ?? "?"} ms | ${a?.mounts ?? "?"} | ${a?.stateFiles ?? "?"} | ${a?.frames ?? "?"} | ${n === undefined ? "nothing to sweep" : fmt(n)} |`);
}
