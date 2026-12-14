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

// ~/.claude.json is rewritten by Claude Code itself all the time (counters, tips, per-project state), so hashing the whole
// file made every run that overlapped with a Claude Code session report "real home changed". What a host can do to it is
// register itself as an MCP server (the first unsandboxed run did exactly that), so compare only the MCP server entries, at
// the top level and per project. Claude Code adds a `projects[<dir>]` entry (with `mcpServers: {}`) for every directory a
// session starts in, so only projects that actually have MCP servers count: otherwise a new session elsewhere on the machine
// would still look like a host rewriting the file. Unparseable content (a write in progress) falls back to the raw bytes.
export function relevantPartOfClaudeJson(raw) {
  try {
    const j = JSON.parse(raw.toString("utf8"));
    const perProject = {};
    for (const [dir, v] of Object.entries(j.projects || {})) {
      const servers = v?.mcpServers;
      if (servers && typeof servers === "object" && Object.keys(servers).length > 0) perProject[dir] = servers;
    }
    return JSON.stringify({ mcpServers: j.mcpServers ?? null, perProject });
  } catch { return raw; }
}

export function portInUse(port) {
  return !!spawnSync("lsof", ["-nP", `-iTCP:${port}`, "-sTCP:LISTEN"]).stdout.toString().trim();
}

/**
 * @param {object} o
 * @param {number} o.port
 * @param {boolean} [o.lan] listen on every interface so another device (a phone) can reach it. Default false: loopback only.
 * @param {boolean} [o.backend] also run the self-hosted backend (backend/, in-memory SQLite; VIBE9_SANDBOX_STUB=1 picks the stand-in shared/tools/backend-stub.mjs) on a free loopback port and
 *   point the host at it with remote access ON. The host still starts no tunnel and reaches nothing outside this machine: the
 *   stub is told the host's own local URL as its "tunnel". Call `await sb.startBackend()` BEFORE `sb.startHost()`.
 */
export function createSandbox({ port, lan = false, backend = false }) {
  if (portInUse(port)) throw new Error(`port ${port} is already in use; refusing to run (pick another)`);
  const REAL = os.homedir();
  const fingerprint = () => Object.fromEntries(WATCH.map((rel) => {
    try {
      const raw = fs.readFileSync(path.join(REAL, rel));
      return [rel, crypto.createHash("sha256").update(rel === ".claude.json" ? relevantPartOfClaudeJson(raw) : raw).digest("hex")];
    } catch { return [rel, null]; }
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
  fs.writeFileSync(path.join(STATE, "config", "settings.json"), JSON.stringify({ remoteEnabled: backend, autoApprove: false, autoIntegrations: false }));
  const WORKDIR = path.join(HOME, "work");
  fs.mkdirSync(WORKDIR);

  let host = null, hostLog = "", stub = null, heartbeat = null;
  // Same signature the host puts on a mutation (host/lib/hostKey.js): the stub verifies it with the REAL checker, so a
  // mistake here fails loudly instead of passing quietly.
  const signMutation = (fields) => {
    const field = (v) => { const t = v == null ? "" : String(v); return `${t.length}:${t}`; };
    const ts = Date.now();
    const payload = `9vibe-session-v1|${field(fields.apiKey)}${field(fields.tunnelUrl)}${field(fields.localIp)}${field(fields.expiryMinutes)}${field(ts)}`;
    return { ts, sig: crypto.sign(null, Buffer.from(payload), ed.privateKey).toString("base64") };
  };
  const sb = {
    port, URL: `http://127.0.0.1:${port}`, HOME, STATE, WORKDIR,
    EDRAW: der(ed.publicKey, "spki").subarray(-32).toString("base64"),
    XRAW: der(x.publicKey, "spki").subarray(-32).toString("base64"),
    get hostLog() { return hostLog; },
    /** The in-process backend stand-in (only with `backend: true`, after startBackend()). */
    get stub() { return stub; },
    get BACKEND_URL() { return stub ? `http://127.0.0.1:${stub.port}` : null; },
    async startBackend() {
      if (!backend) throw new Error("createSandbox({ backend: true }) is required");
      // The self-hosted backend (the real web/app/api routes on SQLite) by default; VIBE9_SANDBOX_STUB=1 picks the in-memory stand-in.
      if (process.env.VIBE9_SANDBOX_STUB === "1") {
        const { createBackendStub } = await import("../backend-stub.mjs");
        stub = createBackendStub({});
      } else {
        const { createBackend } = await import("../../../backend/createBackend.js");
        stub = createBackend({ dbFile: ":memory:" });
      }
      stub.port = await stub.listen(0, "127.0.0.1");
      // The host boots from this file: step READY plus a permanent key is what a host with remote access already set up has.
      fs.mkdirSync(path.join(STATE, "state"), { recursive: true });
      fs.writeFileSync(path.join(STATE, "state", "ui-state.json"), JSON.stringify({ step: 5, permanentKey: KEY, workerUrl: sb.BACKEND_URL }));
    },
    /** What a running host does by itself once it has a tunnel: register its session and publish where it can be reached. */
    async publishSession(tunnelUrl = sb.URL) {
      const post = async (route, body) => {
        const r = await fetch(`${sb.BACKEND_URL}${route}`, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) });
        if (!r.ok) throw new Error(`${route} -> ${r.status} ${await r.text()}`);
      };
      await post("/api/session/create", { apiKey: HEAD, hostPublicKey: sb.EDRAW, hostX25519Key: sb.XRAW });
      const f = { apiKey: HEAD, tunnelUrl, localIp: null };
      await post("/api/session/update", { ...f, ...signMutation(f) });
      // What the CLI's tunnel code does every 2 minutes (host/cli/tunnel/urlSync.js) and the server alone does not: without
      // it the backend calls the host offline 5 minutes after this (web/app/api/connect), which cuts long manual runs short.
      const beat = () => { const h = { apiKey: HEAD, online: true }; return post("/api/session/heartbeat", { ...h, ...signMutation(h) }); };
      await beat();
      heartbeat = setInterval(() => { beat().catch(() => { /* the next one tries again */ }); }, 120_000);
      heartbeat.unref();
    },
    startHost() {
      const env = { PATH: process.env.PATH, HOME, USERPROFILE: HOME, TMPDIR: HOME, LANG: "en_US.UTF-8", SHELL: "/bin/sh", TERM: "xterm-256color",
        PORT: String(port), VIBE9_WORKER_URL: stub ? sb.BACKEND_URL : "http://127.0.0.1:9", VIBE9_AUTO_INTEGRATIONS: "0", NO_COLOR: "1",
        // Debug switch for the Mac capture backend (shared/tools/remote-view-probe.mjs compares both).
        ...(process.env.VIBE9_MAC_CAPTURE ? { VIBE9_MAC_CAPTURE: process.env.VIBE9_MAC_CAPTURE } : {}),
        ...(process.env.VIBE_PUNCH_LAB ? { VIBE_PUNCH_LAB: process.env.VIBE_PUNCH_LAB } : {}),
        ...(process.env.VIBE9_DESKTOP_STREAM ? { VIBE9_DESKTOP_STREAM: process.env.VIBE9_DESKTOP_STREAM } : {}),
        // Loopback only unless asked: the host listens on every interface by default (verified), and a sandbox host with
        // a fixture key must not be reachable from the network by accident.
        ...(lan ? {} : { VIBE9_BIND_HOST: "127.0.0.1" }) };
      host = spawn(process.execPath, [...(process.env.VIBE_PUNCH_LAB ? ["--import", path.join(REPO, "shared/tools/punch-lab.mjs")] : []), "index.js"], { cwd: path.join(REPO, "host"), env, detached: true, stdio: ["ignore", "pipe", "pipe"] });
      const keep = (d) => { hostLog += d; if (hostLog.length > 100_000) hostLog = hostLog.slice(-50_000); };
      host.stdout.on("data", keep); host.stderr.on("data", keep);
    },
    async waitHealthy(ms = 20000) {
      const end = Date.now() + ms;
      while (Date.now() < end) { try { if ((await fetch(`${sb.URL}/api/health`)).ok) return true; } catch { /* not up yet */ } await sleep(200); }
      return false;
    },
    cleanup() {
      if (heartbeat) clearInterval(heartbeat);
      if (stub) { try { stub.close(); } catch { /* gone */ } }
      if (host) { try { process.kill(-host.pid, "SIGTERM"); } catch { /* gone */ } }
      spawnSync("pkill", ["-TERM", "-f", "--", HOME], { stdio: "ignore" });
      spawnSync("sleep", ["1"]);
      spawnSync("pkill", ["-9", "-f", "--", HOME], { stdio: "ignore" });
      // A host stuck in a synchronous read never handles SIGTERM, and the pkill above matches COMMAND LINES while the host's
      // HOME lives in its environment, so neither reaches it. Its process group (it was started detached) takes SIGKILL.
      if (host) { try { process.kill(-host.pid, "SIGKILL"); } catch { /* gone */ } }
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
