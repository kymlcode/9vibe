import { describe, it, beforeEach, afterEach } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { EventEmitter } from "node:events";
import { AiManager } from "../features/ai/aiManager.js";
import { setupAiHandlers } from "../features/ai/aiSocket.js";
import { AI_SOCKET_EVENTS } from "../features/ai/constants.js";
import { registerProtocol, unregisterProtocol } from "../transport/broadcast.js";
import {
  getSessionModelSelection,
  clearSessionModelSelection,
  parseAntigravityModelsOutput,
  normalizeAntigravityModelAndEffort,
  readFavoriteModels
} from "../features/ai/models.js";
import { setupSessionHandlers } from "../features/terminal/handlers/SessionHandler.js";
import {
  getSessionAgent,
  setSessionAgent,
  setConversationId,
  onProcessChange,
  forgetSession
} from "../features/terminal/statusManager.js";
import { resolveSessionConversation } from "../features/terminal/sessionMode.js";
import { AntigravityAdapter } from "../features/ai/adapters/antigravityAdapter.js";
import {
  buildHandoffContext,
  withInlineContext,
  stripInlineHandoffContext,
  prepareProviderSwitch,
  planProviderHandoffForPrompt,
  recordTurnStart,
  recordTurnComplete,
  recordTurnInterrupted,
  canAutoRecoverCrash,
  recordAutoRecoveryAttempt,
  mergeUnifiedEvents,
  consumePendingHandoff,
  clearProviderHandoff,
  loadProviderHandoff,
  getSessionAgentsUsed
} from "../features/ai/providerHandoff.js";
import {
  setProviderHealthProber,
  resetProviderHealthForTests,
  refreshProviderHealth,
  getProviderHealth,
  reportProviderRuntimeAuthFailure
} from "../features/ai/providerHealth.js";
import { isUnresumableThreadError } from "../features/ai/proc/codexAppServer.js";
import { LocalProc } from "../features/ai/proc/localProc.js";
import {
  postCollabMessage,
  readCollabInbox,
  claimNextCollabMessage,
  ackCollabMessage,
  requeueInFlightForSession,
  resetCollabMailboxForTests
} from "../features/ai/agentCollab.js";
import { enrichSessionsWithStatuses } from "../api/sessions.js";

function createFakeSocket() {
  const handlers = new Map();
  const emitted = [];
  return {
    emitted,
    on(event, fn) { handlers.set(event, fn); },
    emit(event, data) { emitted.push({ event, data }); },
    invoke(event, payload) {
      return new Promise((resolve, reject) => {
        const fn = handlers.get(event);
        if (!fn) return reject(new Error(`No handler for ${event}`));
        Promise.resolve(fn(payload, resolve)).catch(reject);
      });
    }
  };
}

const TEST_SIDS = [
  "sess-switch-1",
  "sess-switch-2",
  "sess-switch-lock",
  "sess-handoff-unit",
  "sess-lazy-zero",
  "sess-unavail-gate",
  "sess-no-rollout",
  "sess-delta-handoff",
  "sess-crash-recover",
  "sess-collab-a",
  "sess-history-keep",
  "sess-empty-ui",
  "sess-anti-revert",
  "sess-no-cross-window",
  "sess-alt-turns",
  "sess-fail-rearm"
];

describe("Cross-provider seamless model switching, real-time availability, delta handoff & collab", () => {
  beforeEach(() => {
    resetProviderHealthForTests();
    resetCollabMailboxForTests();
    for (const sid of TEST_SIDS) {
      clearProviderHandoff(sid);
      clearSessionModelSelection(sid);
      forgetSession(sid);
    }
  });

  afterEach(() => {
    setProviderHealthProber(null);
  });

  it("builds bounded handoff context and strips inline wrapper on replay", () => {
    const events = [
      { event: "user_message", data: { text: "Inspect AuthRoutes and fix TAO logo" } },
      { event: "tool_start", data: { name: "read_file", input: { file_path: "backend/auth/authRoutes.js" } } },
      { event: "delta", data: { text: "Updated the SVG lockup " } },
      { event: "delta", data: { text: "with the violet spark block." } },
      { event: "turn_complete", data: {} }
    ];
    const summary = buildHandoffContext(events, {
      fromEngine: "claude",
      toEngine: "codex",
      cwd: "/tmp/project"
    });
    assert.match(summary, /Previous provider: claude → Current provider: codex/);
    assert.match(summary, /Inspect AuthRoutes and fix TAO logo/);
    assert.match(summary, /read_file\(backend\/auth\/authRoutes\.js\)/);
    assert.match(summary, /Updated the SVG lockup with the violet spark block\./);

    const wrapped = withInlineContext(summary, "Now run the backend tests.");
    assert.ok(wrapped.includes("<tao_context_handoff>"));
    assert.equal(stripInlineHandoffContext(wrapped), "Now run the backend tests.");
  });

  it("preserves unified history across Claude -> Codex -> Claude without duplicating turns", () => {
    const sid = "sess-handoff-unit";
    const claudeEvents = [
      { event: "user_message", data: { text: "Turn 1 on Claude" }, timestamp: 1000 },
      { event: "delta", data: { text: "Claude reply 1" }, timestamp: 1001 },
      { event: "turn_complete", data: {}, timestamp: 1002 }
    ];
    const sw1 = prepareProviderSwitch(sid, {
      fromEngine: "claude",
      fromModel: "claude-opus-4-6",
      fromConversationId: "conv-claude-1",
      fromEvents: claudeEvents,
      toEngine: "codex",
      toModel: "gpt-5.3-codex",
      cwd: "/tmp/repo"
    });
    assert.deepEqual(sw1.agentsUsed, ["claude"], "codex has not sent a prompt yet so only claude is in agentsUsed");
    assert.equal(sw1.hasPendingHandoff, true);

    const consumed = consumePendingHandoff(sid, "codex");
    assert.ok(consumed && consumed.includes("Turn 1 on Claude"));
    assert.equal(consumePendingHandoff(sid, "codex"), null);

    const codexEvents = [
      { event: "user_message", data: { text: withInlineContext(consumed, "Turn 2 on Codex") }, timestamp: 2000 },
      { event: "delta", data: { text: "Codex reply 2" }, timestamp: 2001 },
      { event: "turn_complete", data: {}, timestamp: 2002 }
    ];

    const sw2 = prepareProviderSwitch(sid, {
      fromEngine: "codex",
      fromModel: "gpt-5.3-codex",
      fromConversationId: "conv-codex-1",
      fromEvents: codexEvents,
      toEngine: "claude",
      toModel: "claude-sonnet-4-6",
      cwd: "/tmp/repo"
    });
    assert.equal(sw2.resumeConversationId, "conv-claude-1");
    assert.deepEqual(sw2.agentsUsed, ["claude", "codex"]);

    const claudeDiskEvents = [
      ...claudeEvents,
      { event: "user_message", data: { text: "Turn 3 back on Claude" }, timestamp: 3000 },
      { event: "delta", data: { text: "Claude reply 3" }, timestamp: 3001 },
      { event: "turn_complete", data: {}, timestamp: 3002 }
    ];
    const merged = mergeUnifiedEvents(sid, "claude", claudeDiskEvents);
    const userTurns = merged.filter((e) => e.event === "user_message").map((e) => e.data.text);
    assert.deepEqual(userTurns, ["Turn 1 on Claude", "Turn 2 on Codex", "Turn 3 back on Claude"]);
  });

  it("delivers delta-only handoff when returning to a provider with a committed native thread", () => {
    const sid = "sess-delta-handoff";
    // Turns 1 & 2 on Codex
    recordTurnStart(sid, { engine: "codex", model: "gpt-6.2-sol", userText: "Turn 1 on Codex", nativeThreadId: "codex-t1", dispatchId: "d1" });
    recordTurnComplete(sid, { engine: "codex", model: "gpt-6.2-sol", assistantText: "Codex answer 1", nativeThreadId: "codex-t1", dispatchId: "d1" });
    recordTurnStart(sid, { engine: "codex", model: "gpt-6.2-sol", userText: "Turn 2 on Codex", nativeThreadId: "codex-t1", dispatchId: "d2" });
    recordTurnComplete(sid, { engine: "codex", model: "gpt-6.2-sol", assistantText: "Codex answer 2", nativeThreadId: "codex-t1", dispatchId: "d2" });

    // Switch to Antigravity: full summary covering Turns 1 & 2
    const toAgy = planProviderHandoffForPrompt(sid, {
      fromEngine: "codex",
      fromConversationId: "codex-t1",
      toEngine: "antigravity",
      toModel: "gemini-4-neon",
      cwd: "/tmp/repo"
    });
    assert.equal(toAgy.strategy, "full_thread_summary");
    assert.equal(toAgy.resumeConversationId, null);
    assert.match(toAgy.summary, /Turn 1 on Codex/);
    assert.match(toAgy.summary, /Turn 2 on Codex/);
    consumePendingHandoff(sid, "antigravity");

    // Turn 3 on Antigravity
    recordTurnStart(sid, { engine: "antigravity", model: "gemini-4-neon", userText: "Turn 3 on Gemini", nativeThreadId: "agy-t1", dispatchId: "d3" });
    recordTurnComplete(sid, { engine: "antigravity", model: "gemini-4-neon", assistantText: "Gemini answer 3", nativeThreadId: "agy-t1", dispatchId: "d3" });

    // Return to Codex: resumes native thread `codex-t1` and injects ONLY delta Turn 3!
    const backToCodex = planProviderHandoffForPrompt(sid, {
      fromEngine: "antigravity",
      fromConversationId: "agy-t1",
      toEngine: "codex",
      toModel: "gpt-6.2-sol",
      cwd: "/tmp/repo"
    });
    assert.equal(backToCodex.strategy, "delta_since_target_last_seen");
    assert.equal(backToCodex.resumeConversationId, "codex-t1");
    assert.equal(backToCodex.coveredFromOrdinal, 3);
    assert.equal(backToCodex.coveredToOrdinal, 3);
    assert.match(backToCodex.summary, /Turn 3 on Gemini/);
    assert.doesNotMatch(backToCodex.summary, /Turn 1 on Codex/);
    assert.doesNotMatch(backToCodex.summary, /Turn 2 on Codex/);

    // Verify monotonic completionSeq incremented strictly for the 3 completed turns
    assert.equal(loadProviderHandoff(sid).completionSeq, 3);
  });

  it("detects real-time provider availability, protects against transient timeouts, and rejects unavailable switches immediately", async () => {
    let claudeProbeCalls = 0;
    let codexTransient = false;
    setProviderHealthProber(async (engine) => {
      if (engine === "claude") {
        claudeProbeCalls += 1;
        return {
          engine: "claude",
          label: "Claude Code",
          short: "Claude",
          installed: true,
          available: false,
          status: "error",
          authStatus: "unauthenticated",
          authLabel: "",
          version: "2.1.0",
          message: "Claude Code is not authenticated. Run `claude auth login` and try again.",
          checkedAt: Date.now(),
          defaultModel: "claude-opus-4-6",
          defaultEffort: "high",
          modelOptions: [{ id: "claude-opus-4-6", label: "Opus 4.6", short: "Opus 4.6", desc: "", efforts: ["high"], defaultEffort: "high" }]
        };
      }
      if (engine === "codex") {
        if (codexTransient) {
          return {
            engine: "codex",
            label: "Codex",
            short: "Codex",
            installed: true,
            available: false,
            status: "warning",
            authStatus: "unknown",
            authLabel: "",
            version: "0.154.0",
            message: "Timed out checking Codex.",
            checkedAt: Date.now(),
            defaultModel: "",
            defaultEffort: "xhigh",
            modelOptions: [],
            transientFailure: true
          };
        }
        return {
          engine: "codex",
          label: "Codex",
          short: "Codex",
          installed: true,
          available: true,
          status: "ready",
          authStatus: "custom",
          authLabel: "sub2api",
          version: "0.154.0",
          message: "",
          checkedAt: Date.now(),
          defaultModel: "gpt-6.2-sol",
          defaultEffort: "xhigh",
          modelOptions: [{ id: "gpt-6.2-sol", label: "GPT-6.2 Sol", short: "GPT-6.2 Sol", desc: "", efforts: ["high", "xhigh"], defaultEffort: "xhigh" }]
        };
      }
      return {
        engine,
        label: "Antigravity",
        short: "Antigravity",
        installed: true,
        available: true,
        status: "ready",
        authStatus: "authenticated",
        authLabel: "Google",
        version: "1.5.22",
        message: "",
        checkedAt: Date.now(),
        defaultModel: "gemini-4-neon",
        defaultEffort: "",
        modelOptions: [{ id: "gemini-4-neon", label: "Gemini 4 Neon", short: "Gemini 4 Neon", desc: "", efforts: [], defaultEffort: "" }]
      };
    });

    const list = await refreshProviderHealth({ engines: ["claude", "codex", "antigravity"], force: true });
    assert.equal(claudeProbeCalls, 1);
    const claudeSnap = list.find((p) => p.engine === "claude");
    const codexSnap = list.find((p) => p.engine === "codex");
    assert.equal(claudeSnap.available, false);
    assert.equal(claudeSnap.authStatus, "unauthenticated");
    assert.match(claudeSnap.message, /claude auth login/);
    assert.equal(codexSnap.available, true);
    assert.equal(codexSnap.authStatus, "custom");

    // Transient probe failure on previously-ready Codex must retain usable models instead of graying it out.
    codexTransient = true;
    await refreshProviderHealth({ engines: ["codex"], force: true });
    const retainedCodex = getProviderHealth("codex");
    assert.equal(retainedCodex.available, true);
    assert.equal(retainedCodex.modelOptions.length, 1);

    // Wire socket and verify unauthenticated Claude switch is refused in < 20ms without hanging or poisoning state.
    const manager = new AiManager();
    const socket = createFakeSocket();
    const io = new EventEmitter();
    io.emit = () => {};
    setupAiHandlers(socket, io, manager);

    const sid = "sess-unavail-gate";
    const t0 = Date.now();
    const rejected = await socket.invoke(AI_SOCKET_EVENTS.SWITCH_PROVIDER, {
      sessionId: sid,
      engine: "claude",
      model: "claude-opus-4-6",
      mock: false
    });
    const elapsed = Date.now() - t0;
    assert.equal(rejected.ok, false);
    assert.equal(rejected.unavailable, true);
    assert.match(rejected.error, /claude auth login/);
    assert.ok(elapsed < 100, `expected instant rejection, got ${elapsed}ms`);

    // Switching to an available provider immediately afterwards succeeds with 0ms lazy switch!
    const okSwitch = await socket.invoke(AI_SOCKET_EVENTS.SWITCH_PROVIDER, {
      sessionId: sid,
      engine: "antigravity",
      model: "gemini-4-neon",
      mock: false
    });
    assert.equal(okSwitch.ok, true);
    assert.equal(okSwitch.lazy, true);
    assert.equal(okSwitch.engine, "antigravity");

    // Runtime auth failure flips provider availability immediately.
    reportProviderRuntimeAuthFailure("antigravity", "Antigravity login expired");
    assert.equal(getProviderHealth("antigravity").available, false);
  });

  it("performs zero-latency lazy switches across providers without spawning/killing until prompt dispatch", async () => {
    const manager = new AiManager();
    const socket = createFakeSocket();
    const broadcasts = [];
    const fakePm = {
      _deviceId: "test-peer-lazy",
      type: "ws",
      hasReadyAdapter: () => true,
      emit: (ev, payload) => broadcasts.push({ ev, payload })
    };
    registerProtocol(fakePm);
    const io = new EventEmitter();
    io.emit = () => {};
    setupAiHandlers(socket, io, manager);

    try {
      const sid = "sess-lazy-zero";
      const created = await socket.invoke(AI_SOCKET_EVENTS.CREATE, {
        sessionId: sid,
        engine: "codex",
        cwd: process.cwd(),
        mock: true
      });
      assert.equal(created.ok, true);
      const initialCodexSession = manager.getSession(sid);
      assert.ok(initialCodexSession);

      let spawnCount = 0;
      const origCreate = manager.createSession.bind(manager);
      manager.createSession = (...args) => {
        spawnCount += 1;
        return origCreate(...args);
      };

      // Rapid toggles Codex -> Antigravity -> Codex with 0 prompts sent:
      // ZERO spawns, ZERO destroys, < 50ms total, and original warm Codex session stays intact!
      const t0 = Date.now();
      const sw1 = await socket.invoke(AI_SOCKET_EVENTS.SWITCH_PROVIDER, {
        sessionId: sid,
        engine: "antigravity",
        model: "gemini-4-neon",
        mock: true
      });
      const sw2 = await socket.invoke(AI_SOCKET_EVENTS.SWITCH_PROVIDER, {
        sessionId: sid,
        engine: "codex",
        model: "gpt-6.2-sol",
        mock: true
      });
      const elapsed = Date.now() - t0;

      assert.equal(sw1.ok, true);
      assert.equal(sw1.lazy, true);
      assert.equal(sw2.ok, true);
      assert.equal(sw2.lazy, true);
      assert.equal(spawnCount, 0, "lazy switches must never spawn or kill provider processes");
      assert.strictEqual(manager.getSession(sid), initialCodexSession, "warm Codex session preserved across toggle");
      assert.ok(elapsed < 100, `expected <100ms for rapid cross-provider toggles, got ${elapsed}ms`);

      // Now switch lazily to Antigravity and ACTUALLY send a prompt -> materializes Antigravity right on dispatch!
      await socket.invoke(AI_SOCKET_EVENTS.SWITCH_PROVIDER, {
        sessionId: sid,
        engine: "antigravity",
        model: "gemini-4-neon",
        mock: true
      });
      const p1 = await socket.invoke(AI_SOCKET_EVENTS.PROMPT, {
        sessionId: sid,
        message: "Hello Gemini after lazy switch",
        mock: true
      });
      assert.equal(p1.ok, true);
      assert.equal(p1.engine, "antigravity");
      assert.equal(spawnCount, 1, "target provider materializes exactly once on prompt dispatch");
      assert.equal(manager.getSession(sid).engine, "antigravity");

      await manager.destroySessionAsync(sid);
    } finally {
      unregisterProtocol(fakePm);
    }
  });

  it("handles ai:allModels and ai:switchProvider end-to-end on socket with clean timeline & agentsUsed", async () => {
    setProviderHealthProber(async (engine) => ({
      engine,
      label: engine === "claude" ? "Claude Code" : "Codex",
      short: engine === "claude" ? "Claude" : "Codex",
      installed: true,
      available: true,
      status: "ready",
      authStatus: "authenticated",
      authLabel: "",
      version: "1.0.0",
      message: "",
      checkedAt: Date.now(),
      defaultModel: engine === "claude" ? "claude-opus-4-6" : "gpt-6.2-sol",
      defaultEffort: "high",
      modelOptions: [{ id: engine === "claude" ? "claude-opus-4-6" : "gpt-6.2-sol", label: engine, short: engine, desc: "", efforts: ["high"], defaultEffort: "high" }]
    }));

    const manager = new AiManager();
    const socket = createFakeSocket();
    const broadcasts = [];
    const fakePm = {
      _deviceId: "test-peer-1",
      type: "ws",
      hasReadyAdapter: () => true,
      emit: (ev, payload) => broadcasts.push({ ev, payload })
    };
    registerProtocol(fakePm);
    const io = new EventEmitter();
    io.emit = () => {};
    setupAiHandlers(socket, io, manager);

    try {
      const sid = "sess-switch-1";
      const created = await socket.invoke(AI_SOCKET_EVENTS.CREATE, {
        sessionId: sid,
        engine: "claude",
        cwd: process.cwd(),
        mock: true
      });
      assert.equal(created.ok, true);
      assert.equal(created.engine, "claude");

      const p1 = await socket.invoke(AI_SOCKET_EVENTS.PROMPT, {
        sessionId: sid,
        message: "Hello from Claude",
        mock: true
      });
      assert.equal(p1.ok, true);

      const catalog = await socket.invoke(AI_SOCKET_EVENTS.ALL_MODELS, {
        sessionId: sid,
        includeEngines: ["claude", "codex"],
        timeoutMs: 1500
      });
      assert.equal(catalog.ok, true);
      assert.equal(catalog.activeEngine, "claude");
      assert.ok(catalog.providers.some((p) => p.engine === "claude" && p.available === true));
      assert.ok(catalog.providers.some((p) => p.engine === "codex" && p.available === true));

      const switched = await socket.invoke(AI_SOCKET_EVENTS.SWITCH_PROVIDER, {
        sessionId: sid,
        engine: "codex",
        model: "gpt-5.3-codex",
        effort: "high",
        mock: true
      });
      assert.equal(switched.ok, true);
      assert.equal(switched.switched, true);
      assert.equal(switched.lazy, true);
      assert.equal(switched.engine, "codex");
      assert.deepEqual(switched.agentsUsed, ["claude"], "lazy switch without sending a prompt must not add codex to agentsUsed");
      assert.equal(switched.hasPendingHandoff, true);

      const eventsAfterSwitch = switched.session.events;
      assert.ok(eventsAfterSwitch.some((e) => e.event === "user_message" && e.data?.text === "Hello from Claude"));

      const agentBroadcast = [...broadcasts].reverse().find((b) => b.ev === "sessionAgentChanged" && b.payload?.sessionId === sid);
      assert.ok(agentBroadcast);
      assert.equal(agentBroadcast.payload.engine, "codex");
      assert.deepEqual(agentBroadcast.payload.agentsUsed, ["claude"]);

      const enrichedBeforePrompt = enrichSessionsWithStatuses(
        [{ id: sid, name: "Multi-Model Session", foregroundProcess: "zsh" }],
        { [sid]: { state: "idle", tool: "codex-ui" } }
      );
      assert.deepEqual(enrichedBeforePrompt[0].agentsUsed, ["claude"]);
      assert.deepEqual(getSessionAgentsUsed(sid), ["claude"]);

      // Now ACTUALLY send a prompt on Codex -> `agentsUsed` adds `codex` and broadcasts `sessionAgentChanged`!
      const codexPrompt = await socket.invoke(AI_SOCKET_EVENTS.PROMPT, {
        sessionId: sid,
        engine: "codex",
        message: "Now actually converse on Codex",
        mock: true
      });
      assert.equal(codexPrompt.ok, true);
      const enrichedAfterPrompt = enrichSessionsWithStatuses(
        [{ id: sid, name: "Multi-Model Session", foregroundProcess: "zsh" }],
        { [sid]: { state: "idle", tool: "codex-ui" } }
      );
      assert.deepEqual(enrichedAfterPrompt[0].agentsUsed, ["claude", "codex"]);
      assert.deepEqual(getSessionAgentsUsed(sid), ["claude", "codex"]);

      manager.destroySession(sid);
    } finally {
      unregisterProtocol(fakePm);
    }
  });

  it("recovers transparently from Codex `no rollout found for thread id` by starting fresh with full handoff context", async () => {
    assert.equal(isUnresumableThreadError(new Error("no rollout found for thread id 01a236e9-0557-7bb3-b8df-d5c18fc7d4bb")), true);
    assert.equal(isUnresumableThreadError(new Error("thread 01a236e9 already has an active writer")), false);

    const manager = new AiManager();
    const socket = createFakeSocket();
    const io = new EventEmitter();
    io.emit = () => {};
    setupAiHandlers(socket, io, manager);

    const sid = "sess-no-rollout";
    await socket.invoke(AI_SOCKET_EVENTS.CREATE, {
      sessionId: sid,
      engine: "codex",
      cwd: process.cwd(),
      options: { cliSessionId: "01a236e9-0557-7bb3-b8df-d5c18fc7d4bb" },
      mock: true
    });
    await socket.invoke(AI_SOCKET_EVENTS.PROMPT, { sessionId: sid, message: "Codex turn 1", mock: true });

    // Switch to Antigravity and run a turn so Codex gets torn down
    await socket.invoke(AI_SOCKET_EVENTS.SWITCH_PROVIDER, {
      sessionId: sid,
      engine: "antigravity",
      model: "gemini-4-neon",
      mock: true
    });
    await socket.invoke(AI_SOCKET_EVENTS.PROMPT, { sessionId: sid, message: "Gemini turn 2", mock: true });

    // Switch back to Codex; simulate the exact bug where Codex fails with `no rollout found for thread id ...`
    await socket.invoke(AI_SOCKET_EVENTS.SWITCH_PROVIDER, {
      sessionId: sid,
      engine: "codex",
      model: "gpt-6.2-sol",
      mock: true
    });

    const origCreate = manager.createSession.bind(manager);
    let resumeFailedCount = 0;
    let freshSpawnWithForceFresh = 0;
    let capturedWirePrompt = "";
    manager.createSession = (id, eng, cwd, opts = {}) => {
      const sess = origCreate(id, eng, cwd, opts);
      if (eng === "codex" && opts.cliSessionId === "01a236e9-0557-7bb3-b8df-d5c18fc7d4bb") {
        resumeFailedCount += 1;
        sess.ready = Promise.reject(new Error("no rollout found for thread id 01a236e9-0557-7bb3-b8df-d5c18fc7d4bb"));
      } else if (eng === "codex" && opts.forceFresh === true && opts.cliSessionId === null) {
        freshSpawnWithForceFresh += 1;
        const origSend = sess.sendPrompt.bind(sess);
        sess.sendPrompt = (msg, att, extra) => {
          capturedWirePrompt = extra?.wirePrompt || msg;
          return origSend(msg, att, extra);
        };
      }
      return sess;
    };

    const p3 = await socket.invoke(AI_SOCKET_EVENTS.PROMPT, {
      sessionId: sid,
      message: "Back to GPT now",
      mock: true
    });
    assert.equal(p3.ok, true);
    assert.equal(p3.engine, "codex");
    assert.equal(resumeFailedCount, 1, "failed unresumable thread/resume once");
    assert.equal(freshSpawnWithForceFresh, 1, "recovered transparently with forceFresh fresh Codex thread");
    // Must have upgraded to full_thread_summary containing BOTH Turn 1 and Turn 2!
    assert.match(capturedWirePrompt, /Codex turn 1/);
    assert.match(capturedWirePrompt, /Gemini turn 2/);
    assert.match(capturedWirePrompt, /Back to GPT now/);

    await manager.destroySessionAsync(sid);
  });

  it("recovers from external active-writer thread lock on eager switch or prompt materialization", async () => {
    const manager = new AiManager();
    const socket = createFakeSocket();
    const io = new EventEmitter();
    io.emit = () => {};
    setupAiHandlers(socket, io, manager);

    const sid = "sess-switch-lock";
    await socket.invoke(AI_SOCKET_EVENTS.CREATE, {
      sessionId: sid,
      engine: "codex",
      cwd: process.cwd(),
      options: { cliSessionId: "01a216f9-8588-78b3-8c23-dc4f5dc0bb52" },
      mock: true
    });
    await socket.invoke(AI_SOCKET_EVENTS.PROMPT, { sessionId: sid, message: "Keep this history safe", mock: true });
    const toAgy = await socket.invoke(AI_SOCKET_EVENTS.SWITCH_PROVIDER, {
      sessionId: sid,
      engine: "antigravity",
      model: "gemini-4-neon-low",
      mock: true,
      eager: true
    });
    assert.equal(toAgy.ok, true);

    const origCreate = manager.createSession.bind(manager);
    let resumeAttempts = 0;
    let freshAttempts = 0;
    manager.createSession = (id, eng, cwd, opts = {}) => {
      const sess = origCreate(id, eng, cwd, opts);
      if (eng === "codex" && opts.cliSessionId === "01a216f9-8588-78b3-8c23-dc4f5dc0bb52") {
        resumeAttempts += 1;
        sess.adapter = { stop: async () => {} };
        sess.ready = Promise.reject(new Error("thread 01a216f9-8588-78b3-8c23-dc4f5dc0bb52 already has an active writer"));
      } else if (eng === "codex") {
        freshAttempts += 1;
      }
      return sess;
    };

    const back = await socket.invoke(AI_SOCKET_EVENTS.SWITCH_PROVIDER, {
      sessionId: sid,
      engine: "codex",
      model: "gpt-6.2-sol",
      mock: true,
      eager: true
    });
    assert.equal(back.ok, true);
    assert.equal(back.engine, "codex");
    assert.equal(resumeAttempts, 2, "retries resuming locked thread once before fresh fallback");
    assert.equal(freshAttempts, 1, "falls back seamlessly to a fresh Codex thread");
    assert.ok(back.hasPendingHandoff, "full prior conversation handoff remains armed for next turn");
    assert.ok(back.session.events.some((e) => e.event === "user_message" && e.data?.text === "Keep this history safe"));

    await manager.destroySessionAsync(sid);
  });

  it("supports mid-turn crash recovery with loop guard and awaits real child exit in LocalProc.stop()", async () => {
    const sid = "sess-crash-recover";
    recordTurnStart(sid, { engine: "antigravity", model: "gemini-4-neon", userText: "Refactor router", nativeThreadId: "agy-crash", dispatchId: "d-crash" });
    const interrupted = recordTurnInterrupted(sid, {
      engine: "antigravity",
      reason: "agy exited (code 137)",
      dispatchId: "d-crash",
      partialAssistantText: "Started inspecting router.js..."
    });
    assert.equal(interrupted.engine, "antigravity");

    const plan = planProviderHandoffForPrompt(sid, {
      fromEngine: "antigravity",
      toEngine: "codex",
      cwd: "/tmp/repo"
    });
    assert.match(plan.summary, /Recovery note:/);
    assert.match(plan.summary, /Refactor router/);
    assert.match(plan.summary, /Started inspecting router\.js/);

    // T3 Code RestartContinuation loop guard: max 3 auto-recoveries within 5 min window
    const t = Date.now();
    assert.equal(canAutoRecoverCrash(sid, t), true);
    assert.equal(recordAutoRecoveryAttempt(sid, t), true);
    assert.equal(recordAutoRecoveryAttempt(sid, t + 1000), true);
    assert.equal(recordAutoRecoveryAttempt(sid, t + 2000), true);
    assert.equal(canAutoRecoverCrash(sid, t + 3000), false);
    assert.equal(recordAutoRecoveryAttempt(sid, t + 3000), false);

    // LocalProc.stop() must genuinely wait for child exit instead of fire-and-forget SIGINT
    const proc = new LocalProc();
    let readyResolve;
    const readyPromise = new Promise((r) => { readyResolve = r; });
    proc.onLine = (line) => { if (String(line).includes("READY")) readyResolve(); };
    await proc.start({
      bin: process.execPath,
      args: ["-e", "process.on('SIGINT', () => setTimeout(() => process.exit(0), 90)); console.log('READY'); setInterval(() => {}, 1000);"],
      cwd: process.cwd(),
      keepStdin: true
    });
    await readyPromise;
    const stopStart = Date.now();
    await proc.stop(1500);
    assert.ok(Date.now() - stopStart >= 60, "LocalProc.stop() awaited child exit");
    assert.notEqual(proc.child.exitCode, null, "child process has exited cleanly");
  });

  it("supports durable multi-agent mailbox queuing, dispatchId fencing, and crash requeue", () => {
    const m1 = postCollabMessage({
      fromSessionId: "sess-planner",
      toSessionId: "sess-collab-a",
      taskId: "task-42",
      targetEngine: "codex",
      model: "gpt-6.2-sol",
      message: "Implement the parser unit tests"
    });
    assert.equal(m1.status, "queued");
    assert.equal(readCollabInbox("sess-collab-a").length, 1);

    const claimed = claimNextCollabMessage("sess-collab-a", "disp-live-1");
    assert.equal(claimed.id, m1.id);
    assert.equal(claimed.dispatchId, "disp-live-1");
    // Only one in-flight collab message per session at a time
    assert.equal(claimNextCollabMessage("sess-collab-a"), null);

    // Orca fencing: stale worker ack with wrong dispatchId MUST be rejected
    const staleAck = ackCollabMessage(m1.id, { dispatchId: "disp-stale-0", status: "completed", reply: "stale" });
    assert.equal(staleAck.ok, false);
    assert.equal(staleAck.fenced, true);

    // Crash requeue puts the in-flight item back into queued state cleanly
    assert.equal(requeueInFlightForSession("sess-collab-a", "worker died"), 1);
    const reclaimed = claimNextCollabMessage("sess-collab-a", "disp-live-2");
    assert.equal(reclaimed.id, m1.id);
    assert.equal(reclaimed.dispatchId, "disp-live-2");

    // Matching dispatchId succeeds
    const validAck = ackCollabMessage(m1.id, { dispatchId: "disp-live-2", status: "completed", reply: "All 12 tests pass" });
    assert.equal(validAck.ok, true);
    assert.equal(validAck.message.status, "completed");
    assert.equal(readCollabInbox("sess-collab-a").length, 0);
  });

  it("destroySessionAsync awaits async adapter.stop() before resolving", async () => {
    const manager = new AiManager();
    const sess = manager.createSession("sess-async-stop", "codex", process.cwd(), { mock: true });
    sess.options = { ...sess.options, mock: false };
    let stopFinished = false;
    sess.adapter = {
      stop: () => new Promise((resolve) => setTimeout(() => { stopFinished = true; resolve(); }, 60))
    };
    const ok = await manager.destroySessionAsync("sess-async-stop");
    assert.equal(ok, true);
    assert.equal(stopFinished, true);
    assert.equal(manager.getSession("sess-async-stop"), undefined);
  });

  it("preserves full on-disk conversation history across lazy provider switch and never leaks raw PTY welcome banner in *-ui mode", async () => {
    const sid = "sess-history-keep";
    const emptyUiSid = "sess-empty-ui";
    const codexConvId = "01b99999-8588-78b3-8c23-dc4f5dc0bb52";
    const workspaceDir = path.join(os.homedir(), "proj-history-keep");
    fs.mkdirSync(workspaceDir, { recursive: true });

    const codexRolloutDir = path.join(os.homedir(), ".codex", "sessions", "2026", "12", "03");
    fs.mkdirSync(codexRolloutDir, { recursive: true });
    const rolloutPath = path.join(codexRolloutDir, `rollout-2026-12-03T01-00-00-${codexConvId}.jsonl`);
    const rolloutLines = [
      { type: "session_meta", timestamp: "2026-12-03T01:00:00Z", payload: { id: codexConvId, cwd: workspaceDir } },
      { type: "response_item", timestamp: "2026-12-03T01:00:01Z", payload: { type: "message", role: "user", content: [{ type: "input_text", text: "项目开发学习第一轮：请梳理模块结构" }] } },
      { type: "response_item", timestamp: "2026-12-03T01:00:02Z", payload: { type: "message", role: "assistant", content: [{ type: "output_text", text: "这是完整的项目架构分析与模块职责列表。" }] } }
    ];
    fs.writeFileSync(rolloutPath, rolloutLines.map((r) => JSON.stringify(r)).join("\n") + "\n", "utf8");

    const rawAgyBanner = [
      "Welcome to the Antigravity CLI. You are currently not signed in.",
      "Warning: \"Gemini 4 Argon (Medium)\" is no longer available. Using \"Gemini 4 Neon (High)\"."
    ];

    const sessionsMap = new Map([
      [sid, {
        daemon: false,
        pty: { process: "agy", write: () => {} },
        name: "项目开发学习",
        cwd: workspaceDir,
        workspacePath: workspaceDir,
        agent: "codex-ui",
        conversationId: codexConvId,
        buffer: rawAgyBanner
      }],
      [emptyUiSid, {
        daemon: false,
        pty: { process: "agy", write: () => {} },
        name: "Brand New UI Session",
        cwd: workspaceDir,
        workspacePath: workspaceDir,
        agent: "antigravity-ui",
        conversationId: null,
        buffer: rawAgyBanner
      }]
    ]);
    setSessionAgent(sid, "codex-ui", { forceSurfaceSwitch: true });
    setConversationId(sid, "codex-ui", codexConvId, "hook");
    setSessionAgent(emptyUiSid, "antigravity-ui", { forceSurfaceSwitch: true });

    const manager = new AiManager();
    const socket = createFakeSocket();
    const io = new EventEmitter();
    io.emit = () => {};
    setupAiHandlers(socket, io, manager);
    setupSessionHandlers(socket, null, sessionsMap, new Map(), {}, []);

    // Lazy cross-provider switch BEFORE any AiSession was spawned (`existing === undefined`):
    // must archive outgoing Codex transcript and return unified events immediately!
    const switched = await socket.invoke(AI_SOCKET_EVENTS.SWITCH_PROVIDER, {
      sessionId: sid,
      engine: "antigravity",
      model: "gemini-4-neon",
      effort: "high",
      cwd: workspaceDir,
      mock: true
    });
    assert.equal(switched.ok, true);
    assert.equal(switched.lazy, true);
    assert.equal(switched.engine, "antigravity");
    assert.equal(switched.model, "gemini-4-neon");
    assert.ok(switched.session, "lazy switch returns session payload even when no live AiSession existed");
    assert.ok(
      switched.session.events.some((e) => e.event === "user_message" && e.data?.text?.includes("项目开发学习第一轮")),
      "lazy switch payload preserves prior user turn"
    );
    assert.ok(
      switched.session.events.some((e) => e.event === "delta" && e.data?.text?.includes("完整的项目架构分析")),
      "lazy switch payload preserves prior assistant reply"
    );

    // Subsequent `getSessionTranscript` polls must return the preserved conversation under `antigravity`
    // (`source: "transcript"`), NEVER falling back to raw PTY scrollback!
    const transcriptAfterSwitch = await socket.invoke("getSessionTranscript", { sessionId: sid, maxItems: 100 });
    assert.equal(transcriptAfterSwitch.success, true);
    assert.equal(transcriptAfterSwitch.source, "transcript");
    assert.equal(transcriptAfterSwitch.agent, "antigravity");
    assert.equal(transcriptAfterSwitch.model, "gemini-4-neon");
    assert.ok(transcriptAfterSwitch.items.some((it) => it.role === "user" && it.text.includes("项目开发学习第一轮")));
    assert.ok(transcriptAfterSwitch.items.some((it) => it.role === "assistant" && it.text.includes("完整的项目架构分析")));
    assert.equal(
      transcriptAfterSwitch.items.some((it) => it.text.includes("Welcome to the Antigravity CLI")),
      false,
      "must never leak raw PTY CLI banner into Chat UI timeline"
    );

    // Brand-new `*-ui` session with 0 turns must also return `source: "transcript", items: []`, never `source: "pty"`.
    const emptyTranscript = await socket.invoke("getSessionTranscript", { sessionId: emptyUiSid, maxItems: 100 });
    assert.equal(emptyTranscript.success, true);
    assert.equal(emptyTranscript.source, "transcript");
    assert.deepEqual(emptyTranscript.items, []);

    // Creating an Antigravity AiSession on `sid` must NOT contaminate Antigravity with Codex's UUID!
    let passedCliSessionId = "UNSET";
    const origCreate = manager.createSession.bind(manager);
    manager.createSession = (id, eng, cwd, opts = {}) => {
      passedCliSessionId = opts.cliSessionId ?? null;
      return origCreate(id, eng, cwd, opts);
    };
    const createdAgy = await socket.invoke(AI_SOCKET_EVENTS.CREATE, {
      sessionId: sid,
      engine: "antigravity",
      cwd: workspaceDir,
      mock: true
    });
    assert.equal(createdAgy.ok, true);
    assert.equal(passedCliSessionId, null, "Codex UUID must never be passed as Antigravity cliSessionId");

    await manager.destroySessionAsync(sid);
  });

  it("blocks background PTY detections, warm superseded AiSession events, and reconnects from reverting selected model/provider", async () => {
    const sid = "sess-anti-revert";
    const manager = new AiManager();
    const socket = createFakeSocket();
    const broadcasts = [];
    const fakePm = {
      _deviceId: "test-peer-antirevert",
      type: "ws",
      hasReadyAdapter: () => true,
      emit: (ev, payload) => broadcasts.push({ ev, payload })
    };
    registerProtocol(fakePm);
    const io = new EventEmitter();
    io.emit = () => {};
    setupAiHandlers(socket, io, manager);

    try {
      await socket.invoke(AI_SOCKET_EVENTS.CREATE, {
        sessionId: sid,
        engine: "antigravity",
        cwd: process.cwd(),
        options: { model: "gemini-4-neon" },
        mock: true
      });
      const warmAgy = manager.getSession(sid);
      assert.ok(warmAgy);

      // User lazily switches from Antigravity (`gemini-4-neon`) to Codex (`gpt-6.2-sol`)
      const sw = await socket.invoke(AI_SOCKET_EVENTS.SWITCH_PROVIDER, {
        sessionId: sid,
        engine: "codex",
        model: "gpt-6.2-sol",
        effort: "xhigh",
        mock: true
      });
      assert.equal(sw.ok, true);
      assert.equal(getSessionAgent(sid), "codex-ui");

      // 1. Background PTY process / OSC title / hook scans from an idle `agy` TUI in the background PTY
      // MUST NOT overwrite `codex-ui` back to `antigravity`!
      setSessionAgent(sid, "antigravity");
      onProcessChange(sid, "agy");
      setConversationId(sid, "antigravity", "conv-bg-agy-999", "hook");
      assert.equal(getSessionAgent(sid), "codex-ui", "PTY background agent scans must never downgrade or hijack a *-ui session");

      // 2. Late `init` emitted by the still-warm `warmAgy` AiSession MUST be fenced (zero broadcast, zero statusManager revert)!
      const beforeCount = broadcasts.filter((b) => b.ev === AI_SOCKET_EVENTS.EVENT && b.payload?.sessionId === sid).length;
      warmAgy.emitNormalized("init", {
        engine: "antigravity",
        model: "gemini-4-neon",
        sessionId: "conv-warm-agy-1"
      }, false);
      const afterCount = broadcasts.filter((b) => b.ev === AI_SOCKET_EVENTS.EVENT && b.payload?.sessionId === sid).length;
      assert.equal(afterCount, beforeCount, "superseded warm AiSession events must be fenced from broadcasting");
      assert.equal(getSessionAgent(sid), "codex-ui");
      assert.equal(loadProviderHandoff(sid)?.activeEngine, "codex");

      // 3. Re-attaching via `ai:create` while `warmAgy` is still warm in memory must return `codex` / `gpt-6.2-sol`
      // without letting `doorSession(warmAgy)` overwrite `handoff.activeEngine` back to `antigravity`!
      const reattach = await socket.invoke(AI_SOCKET_EVENTS.CREATE, {
        sessionId: sid,
        engine: "codex",
        cwd: process.cwd(),
        mock: true
      });
      assert.equal(reattach.ok, true);
      assert.equal(reattach.engine, "codex");
      assert.equal(reattach.session.model, "gpt-6.2-sol");
      assert.equal(loadProviderHandoff(sid)?.activeEngine, "codex");

      // 4. Clearing in-memory selection map (simulating host restart while handoff JSON persists on disk)
      // still hydrates `{ engine: "codex", model: "gpt-6.2-sol", effort: "xhigh" }` from disk!
      clearSessionModelSelection(sid);
      const hydratedSel = getSessionModelSelection(sid);
      assert.equal(hydratedSel?.engine, "codex");
      assert.equal(hydratedSel?.model, "gpt-6.2-sol");
      assert.equal(hydratedSel?.effort, "xhigh");

      await manager.destroySessionAsync(sid);
    } finally {
      unregisterProtocol(fakePm);
    }
  });

  it("never steals another session window's transcript from the same workspace when switching providers", async () => {
    const sid = "sess-no-cross-window";
    const workspaceDir = path.join(os.homedir(), "shared-workspace-isolation");
    fs.mkdirSync(workspaceDir, { recursive: true });

    // Own Claude transcript for Session A
    const ownClaudeId = "3287a856-927b-4830-bc15-a85da2f50795";
    const claudeProjDir = path.join(os.homedir(), ".claude", "projects", workspaceDir.replace(/[^a-zA-Z0-9]/g, "-"));
    fs.mkdirSync(claudeProjDir, { recursive: true });
    const claudeRows = [
      { type: "user", uuid: "u1", parentUuid: null, sessionId: ownClaudeId, message: { content: "解释 Cloudflare 隧道的作用" } },
      { type: "assistant", uuid: "a1", parentUuid: "u1", sessionId: ownClaudeId, message: { content: [{ type: "text", text: "Cloudflare 隧道负责让无公网 IP 的电脑连出到公网。" }] } }
    ];
    fs.writeFileSync(path.join(claudeProjDir, `${ownClaudeId}.jsonl`), claudeRows.map((r) => JSON.stringify(r)).join("\n") + "\n", "utf8");

    // Stranger's brand-new Codex transcript in the EXACT SAME workspace directory (newer mtime!)
    const strangerCodexId = "01a232d6-a797-71f1-8d01-523571aea47f";
    const codexDir = path.join(os.homedir(), ".codex", "sessions", "2026", "12", "03");
    fs.mkdirSync(codexDir, { recursive: true });
    const strangerRows = [
      { type: "session_meta", timestamp: "2026-12-03T03:50:00Z", payload: { id: strangerCodexId, cwd: workspaceDir } },
      { type: "response_item", timestamp: "2026-12-03T03:50:01Z", payload: { type: "message", role: "user", content: [{ type: "input_text", text: "其他窗口的私密任务：重构全部中继" }] } },
      { type: "response_item", timestamp: "2026-12-03T03:50:02Z", payload: { type: "message", role: "assistant", content: [{ type: "output_text", text: "智能体怎么沟通？这是另一个会话窗口的回复。" }] } }
    ];
    fs.writeFileSync(path.join(codexDir, `rollout-2026-12-03T03-50-00-${strangerCodexId}.jsonl`), strangerRows.map((r) => JSON.stringify(r)).join("\n") + "\n", "utf8");

    const sessionsMap = new Map([
      [sid, {
        daemon: false,
        pty: { process: "zsh", write: () => {} },
        name: "项目开发学习",
        autoNamed: false,
        createdAt: Date.now() - 3_600_000,
        cwd: workspaceDir,
        workspacePath: workspaceDir,
        agent: "claude-ui",
        conversationId: ownClaudeId,
        conversationEngine: "claude",
        buffer: []
      }]
    ]);
    setSessionAgent(sid, "claude-ui", { forceSurfaceSwitch: true });
    setConversationId(sid, "claude-ui", ownClaudeId, "resume");

    const manager = new AiManager();
    const socket = createFakeSocket();
    const io = new EventEmitter();
    io.emit = () => {};
    setupAiHandlers(socket, io, manager);
    setupSessionHandlers(socket, null, sessionsMap, new Map(), {}, []);

    // Toggle Claude -> Codex -> Antigravity -> Codex without running turns
    await socket.invoke(AI_SOCKET_EVENTS.SWITCH_PROVIDER, { sessionId: sid, engine: "codex", model: "gpt-6.2-sol", cwd: workspaceDir, mock: true });
    await socket.invoke(AI_SOCKET_EVENTS.SWITCH_PROVIDER, { sessionId: sid, engine: "antigravity", model: "gemini-4-neon-high", cwd: workspaceDir, mock: true });
    await socket.invoke(AI_SOCKET_EVENTS.SWITCH_PROVIDER, { sessionId: sid, engine: "codex", model: "gpt-6.2-sol", cwd: workspaceDir, mock: true });

    // `resolveSessionConversation` for codex MUST return null (never steal `strangerCodexId`!)
    const resolvedCodex = await resolveSessionConversation(sid, sessionsMap, "codex", workspaceDir);
    assert.equal(resolvedCodex, null, "must never steal another window's Codex conversation from the workspace");

    const handoff = loadProviderHandoff(sid);
    assert.equal(handoff.providerConversations.claude, ownClaudeId);
    assert.equal(handoff.providerConversations.codex, undefined);
    assert.equal(handoff.providerConversations.antigravity, undefined);

    const transcript = await socket.invoke("getSessionTranscript", { sessionId: sid, maxItems: 100 });
    assert.equal(transcript.success, true);
    assert.equal(transcript.source, "transcript");
    assert.ok(transcript.items.some((i) => i.text.includes("Cloudflare 隧道")));
    assert.equal(transcript.items.some((i) => i.text.includes("另一个会话窗口")), false, "must never leak another window's messages");
    assert.equal(transcript.items.some((i) => i.text.includes("其他窗口的私密任务")), false);
  });

  it("delivers full and delta handoff across alternating Claude -> Antigravity -> Codex -> Antigravity turns even when ai:create precedes ai:prompt, and re-arms handoff on failed turns", async () => {
    const sid = "sess-alt-turns";
    const workspaceDir = path.join(os.homedir(), "proj-alt-turns");
    fs.mkdirSync(workspaceDir, { recursive: true });

    const ownClaudeId = "4487a856-927b-4830-bc15-a85da2f50795";
    const claudeProjDir = path.join(os.homedir(), ".claude", "projects", workspaceDir.replace(/[^a-zA-Z0-9]/g, "-"));
    fs.mkdirSync(claudeProjDir, { recursive: true });
    const claudeRows = [
      { type: "user", uuid: "au1", parentUuid: null, sessionId: ownClaudeId, message: { content: "解释 Cloudflare 隧道和 TURN 的区别" } },
      { type: "assistant", uuid: "aa1", parentUuid: "au1", sessionId: ownClaudeId, message: { content: [{ type: "text", text: "Cloudflare 隧道用于长期转发，TURN 仅在 WebRTC 直连失败时兜底。" }] } }
    ];
    fs.writeFileSync(path.join(claudeProjDir, `${ownClaudeId}.jsonl`), claudeRows.map((r) => JSON.stringify(r)).join("\n") + "\n", "utf8");

    setSessionAgent(sid, "claude-ui", { forceSurfaceSwitch: true });
    setConversationId(sid, "claude-ui", ownClaudeId, "resume");

    const manager = new AiManager();
    const socket = createFakeSocket();
    const io = new EventEmitter();
    io.emit = () => {};
    setupAiHandlers(socket, io, manager);

    const capturedPrompts = [];
    const spawnIds = [];
    const customReplies = new Map([
      ["上一轮对话内容总结成100字以内", { nativeId: "agy-native-conv-2", reply: "总结：Cloudflare 隧道常驻中继，TURN 仅直连失败时兜底。" }],
      ["基于总结画一个流程图", { nativeId: "codex-native-thread-3", reply: "流程图：Phone -> Signaling -> WebRTC (fallback TURN/Tunnel) -> Mac" }],
      ["Try once", { isError: true, reply: "" }]
    ]);
    const origCreate = manager.createSession.bind(manager);
    manager.createSession = (id, eng, cwd, opts = {}) => {
      spawnIds.push({ eng, cliSessionId: opts.cliSessionId ?? null });
      const sess = origCreate(id, eng, cwd, opts);
      const origSend = sess.sendPrompt.bind(sess);
      sess.sendPrompt = (msg, att, extra) => {
        capturedPrompts.push({ eng, msg, wirePrompt: extra?.wirePrompt || msg });
        const spec = customReplies.get(msg);
        if (spec) {
          sess.isTurnRunning = true;
          sess.emitNormalized("user_message", { text: msg, attachments: [] });
          if (spec.nativeId) {
            sess.emitNormalized("init", eng === "codex"
              ? { threadId: spec.nativeId, engine: eng }
              : { sessionId: spec.nativeId, engine: eng });
          }
          if (spec.reply) sess.emitNormalized("delta", { text: spec.reply });
          sess.emitNormalized("turn_complete", spec.isError
            ? { isError: true, result: "transient error" }
            : { isError: false });
          return;
        }
        return origSend(msg, att, extra);
      };
      return sess;
    };

    // 1. Lazy switch Claude -> Antigravity, then call `ai:create` BEFORE `ai:prompt` (Mac/iOS attach path!)
    const sw1 = await socket.invoke(AI_SOCKET_EVENTS.SWITCH_PROVIDER, {
      sessionId: sid,
      engine: "antigravity",
      model: "gemini-4-neon-high",
      cwd: workspaceDir,
      mock: true
    });
    assert.equal(sw1.ok, true);
    const createdAgy = await socket.invoke(AI_SOCKET_EVENTS.CREATE, {
      sessionId: sid,
      engine: "antigravity",
      cwd: workspaceDir,
      mock: true
    });
    assert.equal(createdAgy.ok, true);
    assert.equal(spawnIds.at(-1).cliSessionId, null, "Antigravity must start fresh, never inheriting Claude's UUID");
    assert.ok(createdAgy.session.events.some((e) => e.event === "user_message" && e.data?.text?.includes("Cloudflare 隧道")));

    // Send Turn 2 on Antigravity: `ensureTurnHandoffPlan` MUST inject Turn 1 even though `ai:create` already spawned!
    const p2 = await socket.invoke(AI_SOCKET_EVENTS.PROMPT, {
      sessionId: sid,
      engine: "antigravity",
      message: "上一轮对话内容总结成100字以内",
      cwd: workspaceDir,
      mock: true
    });
    assert.equal(p2.ok, true);
    assert.match(capturedPrompts.at(-1).wirePrompt, /<tao_context_handoff>/);
    assert.match(capturedPrompts.at(-1).wirePrompt, /Cloudflare 隧道和 TURN 的区别/);
    assert.match(capturedPrompts.at(-1).wirePrompt, /WebRTC 直连失败时兜底/);

    // 2. Switch lazily Antigravity -> Codex and send Turn 3 directly via `ai:prompt`
    await socket.invoke(AI_SOCKET_EVENTS.SWITCH_PROVIDER, {
      sessionId: sid,
      engine: "codex",
      model: "gpt-6.2-sol",
      cwd: workspaceDir,
      mock: true
    });
    const p3 = await socket.invoke(AI_SOCKET_EVENTS.PROMPT, {
      sessionId: sid,
      engine: "codex",
      message: "基于总结画一个流程图",
      cwd: workspaceDir,
      mock: true
    });
    assert.equal(p3.ok, true);
    assert.equal(spawnIds.at(-1).eng, "codex");
    assert.equal(spawnIds.at(-1).cliSessionId, null, "Codex must start fresh on first turn in this session");
    assert.match(capturedPrompts.at(-1).wirePrompt, /Cloudflare 隧道和 TURN 的区别/);
    assert.match(capturedPrompts.at(-1).wirePrompt, /Cloudflare 隧道常驻中继/);

    // 3. Switch back Codex -> Antigravity and send Turn 4:
    // MUST resume Antigravity's OWN `agy-native-conv-2` and deliver DELTA ONLY (Turn 3 Codex, NOT Turn 1 Claude!)
    await socket.invoke(AI_SOCKET_EVENTS.SWITCH_PROVIDER, {
      sessionId: sid,
      engine: "antigravity",
      model: "gemini-4-neon-high",
      cwd: workspaceDir,
      mock: true
    });
    const p4 = await socket.invoke(AI_SOCKET_EVENTS.PROMPT, {
      sessionId: sid,
      engine: "antigravity",
      message: "把流程图转成 Mermaid",
      cwd: workspaceDir,
      mock: true
    });
    assert.equal(p4.ok, true);
    assert.equal(spawnIds.at(-1).eng, "antigravity");
    assert.equal(spawnIds.at(-1).cliSessionId, "agy-native-conv-2", "returning to Antigravity resumes its OWN committed native ID");
    assert.match(capturedPrompts.at(-1).wirePrompt, /delta handoff/i);
    assert.match(capturedPrompts.at(-1).wirePrompt, /基于总结画一个流程图/);
    assert.doesNotMatch(capturedPrompts.at(-1).wirePrompt, /Cloudflare 隧道和 TURN 的区别/);

    // 4. Verify failed turn (`isError: true`) does NOT consume handoff or mark provider committed,
    // and the immediate retry STILL delivers the full handoff context!
    const failSid = "sess-fail-rearm";
    recordTurnStart(failSid, { engine: "claude", userText: "Important prior question", nativeThreadId: "c-fail-1", dispatchId: "df1" });
    recordTurnComplete(failSid, { engine: "claude", assistantText: "Important prior answer", nativeThreadId: "c-fail-1", dispatchId: "df1", isError: false });
    await socket.invoke(AI_SOCKET_EVENTS.SWITCH_PROVIDER, { sessionId: failSid, engine: "antigravity", model: "gemini-4-neon-high", mock: true });
    await socket.invoke(AI_SOCKET_EVENTS.PROMPT, { sessionId: failSid, engine: "antigravity", message: "Try once", mock: true });
    const afterFail = loadProviderHandoff(failSid);
    assert.equal(afterFail.providerThreads.antigravity?.hasCommittedTurns, false, "failed turn must not mark provider committed");
    assert.equal(afterFail.pendingHandoff?.delivered, false, "failed turn must re-arm pendingHandoff for next retry");
    await socket.invoke(AI_SOCKET_EVENTS.PROMPT, { sessionId: failSid, engine: "antigravity", message: "Retry after transient failure", mock: true });
    assert.match(capturedPrompts.at(-1).wirePrompt, /<tao_context_handoff>/);
    assert.match(capturedPrompts.at(-1).wirePrompt, /Important prior question/);
    assert.match(capturedPrompts.at(-1).wirePrompt, /Important prior answer/);

    await manager.destroySessionAsync(sid);
    await manager.destroySessionAsync(failSid);
  });

  it("AntigravityAdapter auto-recovers transparently when `agy --conversation <id>` fails with `conversation not found`", async () => {
    const startCalls = [];
    const emitted = [];
    const fakeProc = {
      onLine: null,
      onExit: null,
      async start(spec) {
        startCalls.push(spec.args);
        const callIndex = startCalls.length;
        return {
          commit(feed) {
            if (callIndex === 1) {
              feed('error: conversation "3287a856-927b-4830-bc15-a85da2f50795" not found');
              feed(JSON.stringify({
                event: "result",
                result: { status: "ERROR", error: 'conversation "3287a856-927b-4830-bc15-a85da2f50795" not found' }
              }));
              fakeProc.onExit?.({ code: 1, error: null });
            } else {
              feed(JSON.stringify({ event: "init", conversation_id: "agy-fresh-recovered-99", init: { model: "gemini-4-neon" } }));
              feed(JSON.stringify({ event: "step_update", step_update: { step_type: "agent_response", text_delta: "已成功恢复并总结上一轮内容。" } }));
              feed(JSON.stringify({ event: "result", result: { status: "SUCCESS" } }));
              fakeProc.onExit?.({ code: 0, error: null });
            }
          }
        };
      }
    };

    const adapter = new AntigravityAdapter({
      cwd: process.cwd(),
      conversationId: "3287a856-927b-4830-bc15-a85da2f50795",
      model: "gemini-4-neon",
      proc: fakeProc,
      onEvent: (ev, data) => emitted.push({ ev, data })
    });
    let recoveredFromStaleId = null;
    adapter.onConversationNotFound = (staleId, origPrompt) => {
      recoveredFromStaleId = staleId;
      return `<tao_context_handoff>Prior context</tao_context_handoff>\n\n${origPrompt}`;
    };

    adapter.sendPrompt("请总结上一轮");
    await new Promise((r) => setTimeout(r, 30));

    assert.equal(recoveredFromStaleId, "3287a856-927b-4830-bc15-a85da2f50795");
    assert.equal(startCalls.length, 2, "must transparently retry once on conversation not found");
    assert.ok(startCalls[0].includes("--conversation"));
    assert.equal(startCalls[1].includes("--conversation"), false, "retry must omit stale --conversation flag");
    assert.ok(startCalls[1].some((a) => a.includes("<tao_context_handoff>")), "retry carries rebuilt handoff prompt");
    assert.equal(adapter.activeConversationId, "agy-fresh-recovered-99");
    assert.equal(emitted.some((e) => e.ev === "error"), false, "must suppress transient not-found error from UI");
    assert.equal(emitted.some((e) => e.ev === "ansi"), false, "must suppress raw stderr not-found banner from UI");
    assert.ok(emitted.some((e) => e.ev === "delta" && e.data?.text?.includes("已成功恢复")));
    assert.ok(emitted.some((e) => e.ev === "turn_complete" && e.data?.isError === false));
  });

  it("tracks conversed-only agentsUsed, collapses Antigravity base models + xhigh efforts, and syncs favorite models over socket", async () => {
    // 1. Antigravity model grouping & legacy normalization
    const rawAgy = [
      "gemini-4-neon-high\tGemini 4 Neon (High)",
      "gemini-4-neon-xhigh\tGemini 4 Neon (XHigh)",
      "gemini-4-neon-medium\tGemini 4 Neon (Medium)",
      "gemini-4-neon-low\tGemini 4 Neon (Low)",
      "gemini-pro-orchestrator-neon\tOrchestrator (Neon)",
      "claude-opus-5-5-high\tClaude Opus 5.5 (High)",
      "claude-opus-5-5-low\tClaude Opus 5.5 (Low)"
    ].join("\n");
    const grouped = parseAntigravityModelsOutput(rawAgy);
    assert.deepEqual(grouped.map((m) => m.id), ["gemini-4-neon", "gemini-pro-orchestrator-neon", "claude-opus-5-5"]);
    assert.equal(grouped[0].label, "Gemini 4 Neon");
    assert.deepEqual(grouped[0].efforts, ["low", "medium", "high", "xhigh"]);
    assert.equal(grouped[0].defaultEffort, "high");
    assert.deepEqual(grouped[1].efforts, []);
    assert.deepEqual(grouped[2].efforts, ["low", "high"]);

    assert.deepEqual(normalizeAntigravityModelAndEffort("gemini-4-neon-xhigh", ""), { model: "gemini-4-neon", effort: "xhigh" });

    // AntigravityAdapter accepts xhigh and clears effort on ""
    const adapter = new AntigravityAdapter({ cwd: process.cwd(), model: "gemini-4-neon" });
    adapter.setOptions({ model: "gemini-4-neon", effort: "xhigh" });
    const xhighArgs = adapter.buildArgs("hello");
    assert.deepEqual(xhighArgs.slice(xhighArgs.indexOf("--model"), xhighArgs.indexOf("--model") + 2), ["--model", "gemini-4-neon"]);
    assert.deepEqual(xhighArgs.slice(xhighArgs.indexOf("--effort"), xhighArgs.indexOf("--effort") + 2), ["--effort", "xhigh"]);
    adapter.setOptions({ model: "gemini-pro-orchestrator-neon", effort: "" });
    assert.equal(adapter.buildArgs("hello").includes("--effort"), false);

    // 2. Host-synced favorite models + conversed-only agentsUsed across multi-switches
    const manager = new AiManager();
    const socket = createFakeSocket();
    const broadcasts = [];
    const fakePm = {
      hasReadyAdapter: () => true,
      emit(ev, payload) {
        broadcasts.push({ ev, payload });
      }
    };
    const io = new EventEmitter();
    io.emit = (ev, payload) => broadcasts.push({ ev, payload });
    registerProtocol(fakePm);
    try {
      setupAiHandlers(socket, io, manager);

      // Favorite toggle normalizes legacy Antigravity ID, persists, broadcasts, and surfaces in ai:allModels
      const favAdd = await socket.invoke(AI_SOCKET_EVENTS.FAVORITES, {
        engine: "antigravity",
        model: "gemini-4-neon-high",
        favorite: true
      });
      assert.equal(favAdd.ok, true);
      assert.deepEqual(favAdd.favoriteModels, [{ engine: "antigravity", model: "gemini-4-neon" }]);
      assert.ok(broadcasts.some((b) => b.ev === AI_SOCKET_EVENTS.FAVORITES_UPDATED));

      await socket.invoke(AI_SOCKET_EVENTS.FAVORITES, { engine: "codex", model: "gpt-6.2-sol", favorite: true });
      const allRes = await socket.invoke(AI_SOCKET_EVENTS.ALL_MODELS, { includeEngines: ["codex", "antigravity"], timeoutMs: 1200 });
      assert.equal(allRes.ok, true);
      assert.deepEqual(allRes.favoriteModels, [
        { engine: "antigravity", model: "gemini-4-neon" },
        { engine: "codex", model: "gpt-6.2-sol" }
      ]);

      const favRm = await socket.invoke(AI_SOCKET_EVENTS.FAVORITES, { engine: "antigravity", model: "gemini-4-neon", favorite: false });
      assert.deepEqual(favRm.favoriteModels, [{ engine: "codex", model: "gpt-6.2-sol" }]);
      assert.deepEqual(readFavoriteModels(), [{ engine: "codex", model: "gpt-6.2-sol" }]);

      // Conversed-only agentsUsed: Claude sends Turn 1 -> switch Antigravity (NO prompt!) -> switch Codex (send Turn 2!)
      const sid = "sess-conversed-only-logos";
      await socket.invoke(AI_SOCKET_EVENTS.CREATE, { sessionId: sid, engine: "claude", cwd: process.cwd(), mock: true });
      assert.deepEqual(getSessionAgentsUsed(sid), [], "opening a 0-turn session must not add claude before any prompt is sent");

      await socket.invoke(AI_SOCKET_EVENTS.PROMPT, { sessionId: sid, engine: "claude", message: "Turn 1 on Claude", mock: true });
      assert.deepEqual(getSessionAgentsUsed(sid), ["claude"]);

      const swAgy = await socket.invoke(AI_SOCKET_EVENTS.SWITCH_PROVIDER, { sessionId: sid, engine: "antigravity", model: "gemini-4-neon", mock: true });
      assert.equal(swAgy.ok, true);
      assert.deepEqual(swAgy.agentsUsed, ["claude"], "merely switching to Antigravity without sending a prompt must NOT add its logo");

      const swCodex = await socket.invoke(AI_SOCKET_EVENTS.SWITCH_PROVIDER, { sessionId: sid, engine: "codex", model: "gpt-6.2-sol", mock: true });
      assert.equal(swCodex.ok, true);
      assert.deepEqual(swCodex.agentsUsed, ["claude"], "merely switching again to Codex must STILL keep only claude");

      const pCodex = await socket.invoke(AI_SOCKET_EVENTS.PROMPT, { sessionId: sid, engine: "codex", message: "Turn 2 on Codex", mock: true });
      assert.equal(pCodex.ok, true);
      assert.deepEqual(getSessionAgentsUsed(sid), ["claude", "codex"], "only Claude and Codex conversed — Antigravity logo must never appear");

      await manager.destroySessionAsync(sid);
    } finally {
      unregisterProtocol(fakePm);
    }
  });
});
