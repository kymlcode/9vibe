import { test } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import net from "node:net";
import { spawn } from "node:child_process";
import { fileURLToPath } from "node:url";

// Always sandbox VIBE9_HOME before importing host modules so direct `node host/test/sessionStability.test.mjs`
// invocations can never overwrite the developer's live `~/.9vibe/state/sessions.json` or `terminalWorkspaces.json`.
const ownSandbox = !process.env.VIBE9_HOME;
const sandboxRoot = ownSandbox ? fs.mkdtempSync(path.join(os.tmpdir(), "9vibe-stability-")) : process.env.VIBE9_HOME;
if (ownSandbox) {
  process.env.VIBE9_HOME = sandboxRoot;
  process.on("exit", () => {
    try { fs.rmSync(sandboxRoot, { recursive: true, force: true }); } catch {}
  });
}

const { PATHS } = await import("../lib/constants.js");
const {
  loadSessionMetadata,
  loadSessionMetadataResult,
  saveSessionMetadata,
  saveSessionMetadataRaw,
  saveWorkspaces,
  loadWorkspaces,
} = await import("../features/terminal/ptyHelper.js");
const { reconcileDaemonSessions } = await import("../features/terminal/terminalSocket.js");

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const HOST_ENTRY = path.resolve(__dirname, "../index.js");

test("atomic session metadata & workspace writes never leave temp files or corrupt state", () => {
  const sessions = new Map([
    ["sess-alpha", { name: "Claude Task", autoNamed: false, createdAt: 1700000000000, shellId: "zsh", cwd: "/tmp/proj", workspacePath: "/tmp/proj", lastCols: 120, lastRows: 40, agent: "claude-ui" }],
    ["sess-beta", { name: "Codex Fix", autoNamed: true, createdAt: 1700000001000, shellId: "zsh", cwd: "/tmp/proj2", workspacePath: "/tmp/proj2", lastCols: 100, lastRows: 32, agent: "codex-ui" }],
  ]);

  for (let i = 0; i < 20; i++) {
    saveSessionMetadata(sessions);
  }

  const res = loadSessionMetadataResult();
  assert.equal(res.ok, true);
  assert.equal(res.exists, true);
  assert.equal(res.metadata["sess-alpha"].name, "Claude Task");
  assert.equal(res.metadata["sess-beta"].agent, "codex-ui");

  const stateFiles = fs.readdirSync(PATHS.STATE);
  assert.equal(stateFiles.filter((f) => f.endsWith(".tmp")).length, 0, "no leftover .tmp files");

  const wsMap = new Map([["ws-1", { id: "ws-1", name: "proj", path: "/tmp/proj", createdAt: 1 }]]);
  saveWorkspaces(wsMap, { "sess-alpha": "ws-1" }, ["sess-alpha"]);
  const loadedWs = loadWorkspaces();
  assert.equal(loadedWs.workspaces.length, 1);
  assert.deepEqual(loadedWs.sessionOrder, ["sess-alpha"]);
});

test("loadSessionMetadataResult flags truncated/corrupt JSON instead of pretending file is cleanly empty", () => {
  const metaFile = path.join(PATHS.STATE, "sessions.json");
  fs.mkdirSync(PATHS.STATE, { recursive: true });
  fs.writeFileSync(metaFile, "", "utf8");

  const corrupt = loadSessionMetadataResult();
  assert.equal(corrupt.ok, false);
  assert.equal(corrupt.exists, true);
  assert.deepEqual(corrupt.metadata, {});
  assert.deepEqual(loadSessionMetadata(), {});

  saveSessionMetadataRaw({ "s-1": { name: "Restored" } });
  const healed = loadSessionMetadataResult();
  assert.equal(healed.ok, true);
  assert.equal(healed.metadata["s-1"].name, "Restored");
});

test("reconcileDaemonSessions adopts live daemon PTYs instead of deleting them when metadata is empty or corrupt", () => {
  const daemonSessions = [
    { id: "pty-live-1", name: "Terminal 1", cwd: "/Users/dev/app", cols: 132, rows: 42, createdAt: 1700000010000 },
    { id: "pty-live-2", cwd: "/Users/dev/api", cols: 90, rows: 28, createdAt: 1700000020000 },
  ];

  // Case 1: sessions.json was wiped to `{}` — live daemon sessions must be adopted, never killed.
  const fromEmpty = reconcileDaemonSessions({
    daemonSessions,
    metadataResult: { ok: true, exists: true, metadata: {} },
    previousSessions: new Map(),
  });
  assert.equal(Object.keys(fromEmpty.mergedMeta).length, 2);
  assert.equal(fromEmpty.mergedMeta["pty-live-1"].cwd, "/Users/dev/app");
  assert.equal(fromEmpty.mergedMeta["pty-live-1"].cols, 132);
  assert.equal(fromEmpty.mergedMeta["pty-live-2"].cwd, "/Users/dev/api");

  // Case 2: sessions.json read failed (`ok: false`) during a concurrent write — both in-memory & daemon sessions survive.
  const prevSessions = new Map([
    ["pty-live-1", { name: "Pinned Agent Chat", autoNamed: false, createdAt: 1700000010000, cwd: "/Users/dev/app", workspacePath: "/Users/dev/app", agent: "claude-ui" }],
    ["meta-respawn-only", { name: "Saved Offline Chat", autoNamed: false, createdAt: 1700000005000, cwd: "/Users/dev/app", workspacePath: "/Users/dev/app", agent: "codex-ui" }],
  ]);
  const fromCorrupt = reconcileDaemonSessions({
    daemonSessions,
    metadataResult: { ok: false, exists: true, metadata: {} },
    previousSessions: prevSessions,
  });
  assert.equal(fromCorrupt.mergedMeta["pty-live-1"].name, "Pinned Agent Chat");
  assert.equal(fromCorrupt.mergedMeta["pty-live-1"].autoNamed, false);
  assert.equal(fromCorrupt.mergedMeta["pty-live-1"].agent, "claude-ui");
  assert.equal(fromCorrupt.mergedMeta["meta-respawn-only"].name, "Saved Offline Chat");
  assert.equal(fromCorrupt.liveById.has("meta-respawn-only"), false);
});

test("duplicate host/index.js hitting EADDRINUSE exits before touching sessions.json or spawning ptyDaemon", async () => {
  const tempHome = fs.mkdtempSync(path.join(os.tmpdir(), "vibe9-eaddr-"));
  const stateDir = path.join(tempHome, ".9vibe", "state");
  fs.mkdirSync(stateDir, { recursive: true });
  const sessionsFile = path.join(stateDir, "sessions.json");
  const sentinel = JSON.stringify({ "keep-open-1": { name: "Important Session", cwd: tempHome } }, null, 2);
  fs.writeFileSync(sessionsFile, sentinel, "utf8");

  const blocker = net.createServer();
  await new Promise((resolve) => blocker.listen(0, "127.0.0.1", resolve));
  const occupiedPort = blocker.address().port;

  try {
    const exitCode = await new Promise((resolve, reject) => {
      const child = spawn(process.execPath, [HOST_ENTRY], {
        cwd: tempHome,
        env: {
          ...process.env,
          HOME: tempHome,
          VIBE9_HOME: path.join(tempHome, ".9vibe"),
          VIBE9_BIND_HOST: "127.0.0.1",
          VIBE9_WORKER_URL: "http://127.0.0.1:9",
          PORT: String(occupiedPort),
        },
        stdio: "ignore",
      });
      child.on("error", reject);
      child.on("exit", (code) => resolve(code));
    });

    assert.equal(exitCode, 1, "duplicate server should fail fast with exit code 1");
    assert.equal(fs.readFileSync(sessionsFile, "utf8"), sentinel, "sessions.json must remain completely untouched");
    assert.equal(fs.existsSync(path.join(tempHome, ".9vibe", "daemon")), false, "must not touch or spawn ptyDaemon before binding HTTP port");
  } finally {
    await new Promise((resolve) => blocker.close(resolve));
    fs.rmSync(tempHome, { recursive: true, force: true });
  }
});
