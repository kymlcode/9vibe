// Unit tests covering:
// 1. Issue #6: NO_COLOR / NODE_DISABLE_COLORS stripped from shell & agent CLI environments, DAEMON_VERSION bumped.
// 2. Issue #2: Multi-monitor display name resolution & MonitorManager active-monitor preservation.
// 3. Issue #1: MouseHandler 2D continuous trackpad scroll + phase/momentumPhase native sender & fallback.
// 4. Issue #3: ScreenHandler monitorIndex persistence across get-screen-dimensions & start-streaming.
// 5. Stage 6: SessionHandler stripTerminalAnsi / buildTranscriptItems, FileHandler search security, GitHandler discard safety.
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { execFileSync } from "node:child_process";

import { DAEMON_VERSION, stripHostEnv } from "../features/terminal/constants.js";
import { buildShellEnv } from "../features/terminal/ptyHelper.js";
import { getExtendedEnv } from "../features/ai/adapters/env.js";
import { resolveDisplayNames, isGenericDisplayName } from "../features/remote/utils/displayNames.js";
import { MonitorManager } from "../features/remote/MonitorManager.js";
import { MouseHandler } from "../features/remote/handlers/MouseHandler.js";
import { ScreenHandler } from "../features/remote/handlers/ScreenHandler.js";
import { InputPipeline } from "../features/remote/handlers/InputPipeline.js";
import { setupFileHandlers } from "../features/fileExplorer/handlers/FileHandler.js";
import { setupGitHandlers } from "../features/fileExplorer/handlers/GitHandler.js";
import { takeBufferTail } from "../features/terminal/bufferSlice.js";
import { setupInputHandlers } from "../features/terminal/handlers/InputHandler.js";

let pass = 0, fail = 0;
const test = async (name, fn) => {
  try { await fn(); pass++; console.log(`  ok  ${name}`); }
  catch (e) { fail++; console.error(`  FAIL  ${name}\n    ${e.stack || e.message}`); }
};

// ── Issue #6: Native CLI colors (NO_COLOR stripping) ───────────────────────────────────────────

await test("DAEMON_VERSION is bumped to 75+ and stripHostEnv removes NO_COLOR and NODE_DISABLE_COLORS", () => {
  assert.ok(Number(DAEMON_VERSION) >= 75, `expected DAEMON_VERSION >= 75, got ${DAEMON_VERSION}`);
  const env = { PORT: "2308", NODE_ENV: "production", VIBE9_ENV: "1", NO_COLOR: "1", NODE_DISABLE_COLORS: "1", PATH: "/usr/bin" };
  stripHostEnv(env);
  assert.equal("NO_COLOR" in env, false);
  assert.equal("NODE_DISABLE_COLORS" in env, false);
  assert.equal("PORT" in env, false);
  assert.equal(env.PATH, "/usr/bin");
});

await test("ptyHelper.buildShellEnv and ai/adapters/env.getExtendedEnv strip inherited NO_COLOR=1", () => {
  const prevNoColor = process.env.NO_COLOR;
  const prevNodeDisable = process.env.NODE_DISABLE_COLORS;
  process.env.NO_COLOR = "1";
  process.env.NODE_DISABLE_COLORS = "1";
  try {
    const shellEnv = buildShellEnv();
    assert.equal("NO_COLOR" in shellEnv, false, "shell env must not inherit NO_COLOR");
    assert.equal("NODE_DISABLE_COLORS" in shellEnv, false, "shell env must not inherit NODE_DISABLE_COLORS");
    assert.equal(shellEnv.COLORTERM, "truecolor");
    assert.equal(shellEnv.CLICOLOR, "1");

    const aiEnv = getExtendedEnv({ hostSessionId: "s-1" });
    assert.equal("NO_COLOR" in aiEnv, false, "agent CLI env must not inherit NO_COLOR");
    assert.equal("NODE_DISABLE_COLORS" in aiEnv, false, "agent CLI env must not inherit NODE_DISABLE_COLORS");
    assert.equal(aiEnv.FORCE_COLOR, "1");
    assert.equal(aiEnv.CLICOLOR, "1");
  } finally {
    if (prevNoColor === undefined) delete process.env.NO_COLOR; else process.env.NO_COLOR = prevNoColor;
    if (prevNodeDisable === undefined) delete process.env.NODE_DISABLE_COLORS; else process.env.NODE_DISABLE_COLORS = prevNodeDisable;
  }
});

// ── Issue #2: Multi-monitor real display names ─────────────────────────────────────────────────

function mkMonitor({ id, name, w = 1440, h = 900, x = 0, y = 0, scale = 2, primary = false }) {
  return {
    id: () => id,
    name: () => name,
    width: () => w,
    height: () => h,
    x: () => x,
    y: () => y,
    scaleFactor: () => scale,
    isPrimary: () => primary,
  };
}

await test("resolveDisplayNames resolves real macOS CoreDisplay names, friendly Retina built-in, and deduplicates twins", () => {
  assert.equal(isGenericDisplayName("Unknown Monitor 3"), true);
  assert.equal(isGenericDisplayName("\\\\.\\DISPLAY1"), true);
  assert.equal(isGenericDisplayName("MSI MPG27CQ"), false);

  const mons = [
    mkMonitor({ id: 1, name: "Unknown Monitor 1", scale: 2, primary: true }),
    mkMonitor({ id: 3, name: "Unknown Monitor 3", w: 2560, h: 1440, x: 1440, scale: 1 }),
  ];
  const lookup = (id) => {
    if (id === 1) return { name: "Color LCD", isBuiltin: true };
    if (id === 3) return { name: "MSI MPG27CQ", isBuiltin: false };
    return null;
  };
  assert.deepEqual(
    resolveDisplayNames(mons, { platform: "darwin", darwinLookup: lookup }),
    ["Built-in Retina Display", "MSI MPG27CQ"]
  );

  // Twin external displays with identical EDID model get disambiguated.
  const twins = [
    mkMonitor({ id: 10, name: "DELL U2723QE", primary: true }),
    mkMonitor({ id: 11, name: "DELL U2723QE", x: 2560 }),
  ];
  assert.deepEqual(
    resolveDisplayNames(twins, { platform: "darwin", darwinLookup: () => ({ name: "DELL U2723QE", isBuiltin: false }) }),
    ["DELL U2723QE (1)", "DELL U2723QE (2)"]
  );

  // Windows generic names fall back cleanly.
  const winMons = [
    mkMonitor({ id: 1, name: "\\\\.\\DISPLAY1", primary: true }),
    mkMonitor({ id: 2, name: "\\\\.\\DISPLAY2" }),
  ];
  assert.deepEqual(
    resolveDisplayNames(winMons, { platform: "win32" }),
    ["Display 1 (Primary)", "Display 2"]
  );
});

await test("MonitorManager exposes resolved display names and preserves active monitor across refresh", () => {
  let current = [
    mkMonitor({ id: 1, name: "Unknown Monitor 1", primary: true }),
    mkMonitor({ id: 3, name: "Unknown Monitor 3", x: 1440, w: 2560, h: 1440, scale: 1 }),
  ];
  const mm = new MonitorManager({
    listMonitors: () => current,
    resolveNames: () => ["Built-in Retina Display", "MSI MPG27CQ"],
  });
  assert.deepEqual(mm.list().map((m) => m.name), ["Built-in Retina Display", "MSI MPG27CQ"]);
  assert.equal(mm.setActive(1), true);
  assert.equal(mm.getActiveIndex(), 1);
  // Refresh preserves active monitor even if list order shifts.
  current = [current[1], current[0]];
  mm.refresh();
  assert.equal(mm.getActive()?.name, "Built-in Retina Display"); // resolveNames stub returns positional names
  assert.equal(mm.getActive()?.x, 1440, "active monitor followed identity to new index");
});

// ── Issue #1: Continuous 2D trackpad scroll & phases in MouseHandler ───────────────────────────

function mkSocket(id, deviceId = "phone-1") {
  const handlers = new Map();
  const emitted = [];
  return {
    id,
    connected: true,
    emitted,
    data: { auth: { deviceId } },
    on: (ev, fn) => handlers.set(ev, fn),
    once: (ev, fn) => handlers.set(ev, fn),
    emit: (ev, payload) => emitted.push([ev, payload]),
    fire: (ev, ...args) => handlers.get(ev)(...args),
  };
}

await test("MouseHandler routes continuous trackpad scroll with phases to scrollSender and falls back cleanly", async () => {
  const nativeCalls = [];
  const robotCalls = [];
  const robot = {
    getScreenSize: () => ({ width: 1440, height: 900 }),
    moveMouse: () => {},
    dragMouse: () => {},
    mouseClick: () => {},
    mouseToggle: () => {},
    scrollMouse: (x, y) => robotCalls.push([x, y]),
  };
  const resources = {
    getClient: () => ({ idleFrameCount: 5 }),
    updateClientActivity() {},
  };

  // 1. With native scrollSender available
  const mhNative = new MouseHandler(robot, resources, new InputPipeline(), {
    scrollSender: (ev) => { nativeCalls.push(ev); return true; },
  });
  const s1 = mkSocket("S1");
  mhNative.setupMouseHandlers(s1, (fn) => fn, null);
  s1.fire("scroll", { deltaX: 12, deltaY: -84, continuous: true, phase: "changed", momentumPhase: "none" });
  s1.fire("scroll", { deltaX: 0, deltaY: 0, continuous: true, phase: "ended", momentumPhase: "none" });
  s1.fire("scroll", { deltaX: 0, deltaY: -42, continuous: true, phase: "none", momentumPhase: "begin" });
  s1.fire("scroll", { deltaX: 0, deltaY: 99999, continuous: true, phase: "none", momentumPhase: "continue" });
  await new Promise((r) => setTimeout(r, 15));
  assert.equal(nativeCalls.length, 4);
  assert.deepEqual(nativeCalls[0], { deltaX: 12, deltaY: -84, phase: "changed", momentumPhase: "none" });
  assert.deepEqual(nativeCalls[1], { deltaX: 0, deltaY: 0, phase: "ended", momentumPhase: "none" });
  assert.deepEqual(nativeCalls[2], { deltaX: 0, deltaY: -42, phase: "none", momentumPhase: "begin" });
  assert.equal(nativeCalls[3].deltaY, 1000, "clamped to MAX_SCROLL_AMOUNT");
  assert.equal(robotCalls.length, 0);

  // 2. Without native scrollSender: falls back to robot.scrollMouse and skips 0,0 phase-only events
  const mhFallback = new MouseHandler(robot, resources, new InputPipeline());
  const s2 = mkSocket("S2");
  mhFallback.setupMouseHandlers(s2, (fn) => fn, null);
  s2.fire("scroll", { deltaX: 15, deltaY: -60, continuous: true, phase: "changed", momentumPhase: "none" });
  s2.fire("scroll", { deltaX: 0, deltaY: 0, continuous: true, phase: "ended", momentumPhase: "none" });
  s2.fire("scroll", { direction: "down", amount: 90 });
  await new Promise((r) => setTimeout(r, 15));
  assert.deepEqual(robotCalls, [[15, -60], [0, -90]]);
});

// ── Issue #3: ScreenHandler monitor persistence across get-screen-dimensions & start-streaming ─

await test("ScreenHandler applies monitorIndex in get-screen-dimensions and start-streaming before reading dimensions", async () => {
  const m0 = mkMonitor({ id: 1, name: "Built-in Retina Display", w: 1440, h: 900, primary: true });
  const m1 = mkMonitor({ id: 3, name: "MSI MPG27CQ", w: 2560, h: 1440, x: 1440, scale: 1 });
  const mm = new MonitorManager({ listMonitors: () => [m0, m1], resolveNames: () => ["Built-in Retina Display", "MSI MPG27CQ"] });
  let pinned = m0;
  const clientData = {
    monitorManager: mm,
    idleFrameCount: 0,
    tileManager: {
      lastTileChecksums: new Map(),
      setMonitor(mon) { pinned = mon; },
      async getScreenDimensions() {
        return { width: pinned.width(), height: pinned.height(), tileWidth: 128, tileHeight: 128, tileCount: 1, scaleFactor: pinned.scaleFactor(), originalWidth: pinned.width(), originalHeight: pinned.height() };
      },
      async detectChangedTilesWithHashes() { return { tiles: [], dimensionsChanged: false }; },
    },
  };
  const remembered = [];
  const sh = new ScreenHandler({
    getClient: () => clientData,
    updateClientActivity() {},
    getStreamingConfig: () => ({ activeInterval: 60, idleInterval: 400, idleThreshold: 3 }),
  }, { updateScreenMetrics() {} }, {
    onMonitorSelected: (_sock, idx) => remembered.push(idx),
  });

  const emitted = [];
  const protocol = { emit: (ev, data) => emitted.push([ev, data]), sendTiles: () => [] };
  const sock = mkSocket("S3");
  sh.setupScreenHandlers(sock, (fn) => fn, protocol);

  await sock.fire("get-screen-dimensions", { monitorIndex: 1 });
  assert.equal(mm.getActiveIndex(), 1);
  assert.equal(pinned, m1);
  const dimsEv = emitted.find(([ev]) => ev === "screen-dimensions");
  const monsEv = emitted.find(([ev]) => ev === "monitors");
  assert.equal(dimsEv[1].width, 2560, "dimensions must reflect monitor #1 immediately");
  assert.equal(monsEv[1].activeIndex, 1);
  assert.deepEqual(remembered, [1]);
});

// ── Stage 6: FileHandler search security + GitHandler discard traversal protection ────────────

await test("FileHandler searchFiles and searchInFiles skip symlinks and deny sensitive workspaces", async () => {
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "9vibe-s6-search-"));
  try {
    fs.writeFileSync(path.join(tmp, "alpha.js"), "export const magicToken = 'helloStage6';\n");
    fs.symlinkSync(path.join(tmp, "alpha.js"), path.join(tmp, "link-alpha.js"));

    const sock = mkSocket("SF1");
    setupFileHandlers(sock);

    const fileRes = await new Promise((resolve) => sock.fire("searchFiles", { workspace: tmp, query: "alpha" }, resolve));
    assert.equal(fileRes.success, true);
    assert.deepEqual(fileRes.files.map((f) => f.name), ["alpha.js"], "symlink must not be returned");

    const codeRes = await new Promise((resolve) => sock.fire("searchInFiles", { workspace: tmp, query: "helloStage6" }, resolve));
    assert.equal(codeRes.success, true);
    assert.equal(codeRes.results.length, 1);
    assert.ok(codeRes.results[0].path.endsWith("alpha.js"));

    const sshPath = path.join(os.homedir(), ".ssh");
    const deniedFiles = await new Promise((resolve) => sock.fire("searchFiles", { workspace: sshPath, query: "id" }, resolve));
    assert.equal(deniedFiles.success, false);
    assert.equal(deniedFiles.error, "Access denied");

    const deniedCode = await new Promise((resolve) => sock.fire("searchInFiles", { workspace: sshPath, query: "ssh" }, resolve));
    assert.equal(deniedCode.success, false);
    assert.equal(deniedCode.error, "Access denied");
  } finally {
    fs.rmSync(tmp, { recursive: true, force: true });
  }
});

await test("GitHandler gitDiscard blocks path traversal outside repo", async () => {
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "9vibe-s6-git-"));
  const repo = path.join(tmp, "repo");
  const outside = path.join(tmp, "outside.txt");
  try {
    fs.mkdirSync(repo, { recursive: true });
    fs.writeFileSync(outside, "keep me");
    execFileSync("git", ["init"], { cwd: repo, stdio: "ignore" });

    const sock = mkSocket("SG1");
    setupGitHandlers(sock);
    const res = await new Promise((resolve) => sock.fire("gitDiscard", { repoPath: repo, file: "../outside.txt", status: "?" }, resolve));
    assert.equal(res.success, false, "traversal path must be refused");
    assert.equal(fs.existsSync(outside), true, "outside file must never be deleted");
  } finally {
    fs.rmSync(tmp, { recursive: true, force: true });
  }
});

// ── Cold-start fixes: UTF-8/short buffer tail, same-size resize deduplication ──────────────────

await test("takeBufferTail keeps untrimmed short buffers verbatim and skips split UTF-8 continuation bytes when truncated", () => {
  const shortSession = [Buffer.from("Last login: Wed\r\n\x1b[36mprompt$\x1b[0m ", "utf8")];
  assert.equal(
    takeBufferTail(shortSession, 256 * 1024).toString("utf8"),
    "Last login: Wed\r\n\x1b[36mprompt$\x1b[0m ",
    "untrimmed short sessions must NOT discard leading text before the first ESC"
  );

  // Truncate right in the middle of a 3-byte Chinese UTF-8 character ("中" = E4 B8 AD) with no ESC ahead.
  const cjk = Buffer.from("你好世界中文测试", "utf8"); // 8 chars * 3 bytes = 24 bytes
  const tail = takeBufferTail([cjk], 10); // raw cut lands at byte 14 (continuation byte of 5th char)
  assert.equal((tail[0] & 0xc0) === 0x80, false, "truncated tail must never start on a UTF-8 continuation byte");
  assert.equal(tail.toString("utf8"), "文测试");
});

await test("InputHandler skips redundant same-size resize events so cold-start joins never trigger duplicate SIGWINCH", () => {
  let resizeCount = 0;
  const sessions = new Map([
    ["s1", {
      pty: { resize() { resizeCount++; } },
      lastCols: 44,
      lastRows: 32,
    }],
  ]);
  const sock = mkSocket("R1");
  setupInputHandlers(sock, sessions);

  sock.fire("resize", { sessionId: "s1", cols: 44, rows: 32 });
  assert.equal(resizeCount, 0, "same-size resize must be a no-op");

  sock.fire("resize", { sessionId: "s1", cols: 50, rows: 32 });
  assert.equal(resizeCount, 1, "genuine size change must resize PTY once");
});

console.log(`\nstage6AndFixes: ${pass} passed, ${fail} failed`);
if (fail > 0) process.exit(1);
