// Throw-away sandbox for running a REAL host safely. Shared by e2e-sandbox.mjs and sandbox-host.mjs.
//
//  * HOME is a fresh temp dir, so everything the host writes (state, hooks, PTY daemon, browser profiles) lands there;
//  * the host gets a minimal environment, a dead worker URL and remote access OFF (no tunnel, no signaling);
//  * the real home's AI-tool configs are fingerprinted at creation; verifyRealHome() reports any change;
//  * cleanup() kills the host, its PTY daemon and anything else running from the temp dir, then deletes it;
//  * creation refuses when the port is already taken, so it can never end up talking to someone else's host.
import { spawn, spawnSync } from "node:child_process";
import crypto from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

const here = path.dirname(fileURLToPath(import.meta.url));
export const REPO = path.resolve(here, "../../..");

// Fixture credentials. HEAD routes, TAIL admits (see shared/protocol.md section 3).
export const KEY = "sk-abcd1234-qrstuvwx-mnpqrstu";
export const HEAD = "sk-abcd1234-qrstuvwx";
export const TAIL = "mnpqrstu";

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const WATCH = [".claude.json", ".claude/settings.json", ".codex/config.toml", ".codex/hooks.json", ".cursor/mcp.json",
  ".cursor/hooks.json", ".config/opencode/opencode.json", ".config/opencode/plugin/nineRemoteNotify.js",
  ".config/opencode/plugin/vibe9Notify.js", ".gemini/config/hooks.json"];

export function portInUse(port) {
  return !!spawnSync("lsof", ["-nP", `-iTCP:${port}`, "-sTCP:LISTEN"]).stdout.toString().trim();
}

export function createSandbox({ port }) {
  if (portInUse(port)) throw new Error(`port ${port} is already in use; refusing to run (pick another)`);
  const REAL = os.homedir();
  const fingerprint = () => Object.fromEntries(WATCH.map((rel) => {
    try { return [rel, crypto.createHash("sha256").update(fs.readFileSync(path.join(REAL, rel))).digest("hex")]; } catch { return [rel, null]; }
  }));
  const realBefore = fingerprint();
  const dotNineVibeExisted = fs.existsSync(path.join(REAL, ".9vibe"));

  const HOME = fs.mkdtempSync("/tmp/vibe9-e2e-");   // short path: unix socket paths are limited to ~104 bytes
  const STATE = path.join(HOME, ".9vibe");
  fs.mkdirSync(path.join(STATE, "config"), { recursive: true });
  const ed = crypto.generateKeyPairSync("ed25519"), x = crypto.generateKeyPairSync("x25519");
  const der = (k, t) => k.export({ type: t, format: "der" });
  fs.writeFileSync(path.join(STATE, "config", "hostKey.json"), JSON.stringify({
    privateKey: der(ed.privateKey, "pkcs8").toString("base64"), publicKey: der(ed.publicKey, "spki").toString("base64"),
    x25519PrivateKey: der(x.privateKey, "pkcs8").toString("base64"), x25519PublicKey: der(x.publicKey, "spki").toString("base64"),
  }));
  fs.writeFileSync(path.join(STATE, "keys.json"), JSON.stringify({ machineId: "abcd1234", key: KEY, name: "Default", createdAt: new Date().toISOString() }));
  fs.writeFileSync(path.join(STATE, "config", "settings.json"), JSON.stringify({ remoteEnabled: false, autoApprove: false, autoIntegrations: false }));
  const WORKDIR = path.join(HOME, "work");
  fs.mkdirSync(WORKDIR);

  let host = null, hostLog = "";
  const sb = {
    port, URL: `http://127.0.0.1:${port}`, HOME, STATE, WORKDIR,
    EDRAW: der(ed.publicKey, "spki").subarray(-32).toString("base64"),
    XRAW: der(x.publicKey, "spki").subarray(-32).toString("base64"),
    get hostLog() { return hostLog; },
    startHost() {
      const env = { PATH: process.env.PATH, HOME, USERPROFILE: HOME, TMPDIR: HOME, LANG: "en_US.UTF-8", SHELL: "/bin/sh", TERM: "xterm-256color",
        PORT: String(port), VIBE9_WORKER_URL: "http://127.0.0.1:9", VIBE9_AUTO_INTEGRATIONS: "0", NO_COLOR: "1" };
      host = spawn(process.execPath, ["index.js"], { cwd: path.join(REPO, "host"), env, detached: true, stdio: ["ignore", "pipe", "pipe"] });
      const keep = (d) => { hostLog += d; if (hostLog.length > 100_000) hostLog = hostLog.slice(-50_000); };
      host.stdout.on("data", keep); host.stderr.on("data", keep);
    },
    async waitHealthy(ms = 20000) {
      const end = Date.now() + ms;
      while (Date.now() < end) { try { if ((await fetch(`${sb.URL}/api/health`)).ok) return true; } catch { /* not up yet */ } await sleep(200); }
      return false;
    },
    cleanup() {
      if (host) { try { process.kill(-host.pid, "SIGTERM"); } catch { /* gone */ } }
      spawnSync("pkill", ["-TERM", "-f", "--", HOME], { stdio: "ignore" });
      spawnSync("sleep", ["1"]);
      spawnSync("pkill", ["-9", "-f", "--", HOME], { stdio: "ignore" });
      try { fs.rmSync(HOME, { recursive: true, force: true }); } catch { /* best effort */ }
    },
    /** Names of watched real-home files that changed since creation, plus ~/.9vibe if it appeared. */
    verifyRealHome() {
      const after = fingerprint();
      const changed = WATCH.filter((p) => realBefore[p] !== after[p]);
      if (!dotNineVibeExisted && fs.existsSync(path.join(REAL, ".9vibe"))) changed.push("~/.9vibe (created)");
      return changed;
    },
    leftovers() {
      return { dirExists: fs.existsSync(HOME), portListening: portInUse(port) };
    },
  };
  return sb;
}
