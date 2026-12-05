// Switching one terminal between the agent CLI running in it and the chat UI.
// The host owns the switch: it knows the conversation and can move the daemon's AI
// session, neither of which a client may decide on its own.
import * as daemonClient from "./ptyDaemonClient.js";
import { globalAiManager } from "../ai/aiManager.js";
import { resumeCommand, listAgentSessions, matchLiveSessions } from "./agentHistory.js";
import { agentById, isShellProcess } from "./agentCatalog.js";
import { AUTO_NAME_RE } from "./constants.js";
import { broadcast } from "../../transport/broadcast.js";
import { createLogger } from "../../lib/logger.js";
import path from "path";
import {
  getConversation, getLiveConversations, getSessionAgent, setSessionAgent, setConversationId
} from "./statusManager.js";
import { MODE, engineFromAgent, modeFromAgent } from "./conversationModes.js";
import { recoverFromTranscript } from "../ai/transcript.js";
import { loadProviderHandoff, getProviderConversation, normalizeEngineId } from "../ai/providerHandoff.js";

const logger = createLogger("sessionMode");
// Maximum wait for a foreground TUI to exit to shell before handing the conversation over.
const CLI_EXIT_MS = 1200;
const pendingLeaveTimers = new Map();

function cancelPendingLeave(sessionId) {
  const timer = pendingLeaveTimers.get(sessionId);
  if (timer) {
    clearTimeout(timer);
    pendingLeaveTimers.delete(sessionId);
  }
}

async function readPtyForeground(sessionId, session) {
  if (session?.daemon && daemonClient.isConnected()) {
    const list = await daemonClient.listSessions().catch(() => []);
    return list.find((s) => s.id === sessionId)?.foregroundProcess || null;
  }
  if (session?.pty) {
    return path.basename(session.pty.process || "") || null;
  }
  return null;
}

async function waitForShellForeground(sessionId, session, maxMs = CLI_EXIT_MS) {
  const deadline = Date.now() + maxMs;
  while (Date.now() < deadline) {
    const fg = await readPtyForeground(sessionId, session);
    if (!fg || isShellProcess(fg)) return true;
    await new Promise((r) => setTimeout(r, 90));
  }
  const finalFg = await readPtyForeground(sessionId, session);
  return !finalFg || isShellProcess(finalFg);
}
// Engines whose CLI is daemon-owned, so the chat UI can drive it. Must list exactly
// the ids the web registry gives a `ui:` entry — an engine missing here is refused a
// switch, one listed without a registry entry renders as a plain terminal.
const UI_ENGINES = new Set(["claude", "codex", "opencode", "antigravity", "omp", "pi", "devin", "hermes"]);
// Whose id a session carries when status has not recorded the surface yet: only the
// chat engines resolve here, and claude is the one every host has.
const FALLBACK_ENGINE = "claude";

// Clear line sequence: Esc on Windows (cmd/powershell), Ctrl+E + Ctrl+U on Unix
export const CLEAR_LINE = process.platform === "win32" ? "\x1b" : "\x05\x15";

const TRANSCRIPT_PROBE_ENGINES = ["claude", "codex", "antigravity", "opencode", "pi", "omp", "devin", "hermes"];

/**
 * Determine which engine actually owns `conversationId` on disk (fast cached check).
 * Prevents pairing a Codex UUID (`01a216f9-...`) with Antigravity or Claude after a lazy switch!
 */
export function findTranscriptOwnerEngine(cwd, conversationId, preferredEngine = null) {
  if (!conversationId) return null;
  const normPref = normalizeEngineId(preferredEngine);
  const ordered = normPref && TRANSCRIPT_PROBE_ENGINES.includes(normPref)
    ? [normPref, ...TRANSCRIPT_PROBE_ENGINES.filter((e) => e !== normPref)]
    : TRANSCRIPT_PROBE_ENGINES;
  for (const eng of ordered) {
    try {
      const probe = recoverFromTranscript(eng, cwd, conversationId, null, { maxEvents: 4 });
      if (Array.isArray(probe) && probe.length > 0) return eng;
    } catch {}
  }
  return null;
}

// The conversation this terminal holds, resolved across statusManager, live AiSession,
// persisted session metadata, and on-disk transcript matching (same authority as getSessionTranscript).
// Never pairs `getSessionAgent` of a newly selected provider with another provider's `conversationId`.
export async function resolveSessionConversation(sessionId, sessions = null, expectedEngine = null, fallbackCwd = null) {
  const normExpected = normalizeEngineId(expectedEngine);
  const session = sessions?.get?.(sessionId) || null;
  // A companion is a plain shell: guessing a conversation for it from its folder would resume an agent inside it.
  if (session?.companionOf) return null;
  const cwd = session?.cwd || session?.workspacePath || fallbackCwd || null;

  if (normExpected) {
    const providerConvId = getProviderConversation(sessionId, normExpected, { requireCommitted: false });
    if (providerConvId) {
      const actualOwner = findTranscriptOwnerEngine(cwd, providerConvId, normExpected);
      if (!actualOwner || actualOwner === normExpected) {
        return { agent: normExpected, id: providerConvId };
      }
    }
  }

  const conv = getConversation(sessionId);
  if (conv?.id) {
    const convEng = engineFromAgent(conv.agent) || normalizeEngineId(conv.agent);
    const actualOwner = findTranscriptOwnerEngine(cwd, conv.id, convEng);
    const resolvedEng = actualOwner || convEng || conv.agent;
    if (!normExpected || resolvedEng === normExpected) {
      return { agent: resolvedEng, id: conv.id };
    }
  }

  const aiSession = globalAiManager.getSession(sessionId);
  const aiId = aiSession?.cliSessionId || aiSession?.threadId;
  if (aiId) {
    const aiEng = normalizeEngineId(aiSession?.engine) || FALLBACK_ENGINE;
    if (!normExpected || aiEng === normExpected) {
      return { agent: aiEng, id: aiId };
    }
  }

  if (session?.conversationId) {
    const metaEng = normalizeEngineId(session.conversationEngine) || engineFromAgent(session.agent);
    const actualOwner = findTranscriptOwnerEngine(cwd, session.conversationId, metaEng);
    const resolvedEng = actualOwner || metaEng || engineFromAgent(getSessionAgent(sessionId)) || FALLBACK_ENGINE;
    if (resolvedEng !== "tmux" && (!normExpected || resolvedEng === normExpected)) {
      return { agent: resolvedEng, id: session.conversationId };
    }
  }

  // T3 Code AppThread/ProviderThread ownership invariant:
  // NEVER run heuristic workspace directory scanning (`matchLiveSessions`) for:
  //   1. Structured Chat UI (`*-ui`) sessions, OR
  //   2. Any session that already has a cross-provider handoff ledger (`turns`/`segments`/`providerConversations`), OR
  //   3. Any session already bound to a `conversationId` (even on a different engine).
  // Otherwise switching a session to a provider it has never used before would steal a
  // completely unrelated transcript belonging to another session window in the same workspace!
  const currentSurface = getSessionAgent(sessionId) || session?.agent || "";
  if (modeFromAgent(currentSurface) === MODE.UI) return null;
  if (session?.conversationId || conv?.id || aiId) return null;
  const existingLedger = loadProviderHandoff(sessionId);
  if (existingLedger && (
    existingLedger.turns.length > 0
    || existingLedger.segments.length > 0
    || Object.keys(existingLedger.providerConversations || {}).length > 0
    || Object.values(existingLedger.providerThreads || {}).some((t) => Boolean(t?.nativeThreadId))
  )) {
    return null;
  }

  const candidateCwds = [];
  if (session?.cwd) candidateCwds.push(session.cwd);
  if (session?.workspacePath && session.workspacePath !== session?.cwd) candidateCwds.push(session.workspacePath);
  if (candidateCwds.length > 0 && sessions) {
    try {
      const liveBySession = new Map();
      for (const l of getLiveConversations()) {
        const s = sessions.get(l.sessionId);
        const ai = globalAiManager.getSession(l.sessionId);
        const autoNamed = s?.autoNamed === true || (s?.autoNamed !== false && AUTO_NAME_RE.test(s?.name || ""));
        liveBySession.set(l.sessionId, {
          ...l,
          agent: l.agent || ai?.engine || s?.agent || null,
          conversationId: l.conversationId || ai?.cliSessionId || ai?.threadId || s?.conversationId || null,
          title: (!autoNamed ? s?.name : (ai?.threadTitle || s?.name)) || "",
          isGenericName: AUTO_NAME_RE.test(s?.name || ""),
          startedAt: s?.createdAt || null,
          cwd: s?.cwd || s?.workspacePath || null,
          workspacePath: s?.workspacePath || null
        });
      }
      for (const [sid, s] of sessions.entries()) {
        if (liveBySession.has(sid)) continue;
        const ai = globalAiManager.getSession(sid);
        const agent = engineFromAgent(getSessionAgent(sid) || ai?.engine || s?.agent) || null;
        const conversationId = getConversation(sid)?.id || ai?.cliSessionId || ai?.threadId || s?.conversationId || null;
        if (!agent && !conversationId) continue;
        liveBySession.set(sid, {
          sessionId: sid,
          agent,
          conversationId,
          title: ai?.threadTitle || s?.name || "",
          isGenericName: AUTO_NAME_RE.test(s?.name || ""),
          startedAt: s?.createdAt || null,
          cwd: s?.cwd || s?.workspacePath || null,
          workspacePath: s?.workspacePath || null
        });
      }
      const liveRows = [...liveBySession.values()];
      for (const dir of candidateCwds) {
        const rows = await listAgentSessions({ cwd: dir, limit: 80 });
        const matched = matchLiveSessions(rows, liveRows).find((r) => r.openSessionId === sessionId);
        if (matched?.agent && matched?.sessionId && matched.agent !== "tmux") {
          if (normExpected && normalizeEngineId(matched.agent) !== normExpected) continue;
          session.conversationId = matched.sessionId;
          session.conversationEngine = normalizeEngineId(matched.agent) || matched.agent;
          setConversationId(sessionId, matched.agent, matched.sessionId, "resume");
          return { agent: matched.agent, id: matched.sessionId };
        }
      }
    } catch {}
  }
  return null;
}

export async function setSessionMode(sessionId, mode, { sessions, io } = {}) {
  const session = sessions?.get(sessionId);
  if (!session) return { success: false, error: "Session not found" };
  if (mode !== MODE.UI && mode !== MODE.TERMINAL) return { success: false, error: "Invalid mode" };
  const conv = await resolveSessionConversation(sessionId, sessions);

  const current = engineFromAgent(getSessionAgent(sessionId) || conv?.agent || session.agent);
  if (mode === MODE.UI) {
    if (!current || !UI_ENGINES.has(current)) return { success: false, error: `${current || "Session"} has no chat UI` };
  } else if (!current || !agentById(current)) {
    return { success: false, error: `${current || "Session"} has no agent CLI` };
  }

  const agentId = mode === MODE.UI ? `${current}-ui` : current;
  const convMatchesCurrent = conv?.id && (engineFromAgent(conv.agent) || normalizeEngineId(conv.agent)) === current;
  if ((session.agent || conv?.agent || "").endsWith("-ui") === (mode === MODE.UI)) {
    if (convMatchesCurrent) setConversationId(sessionId, agentId, conv.id, "resume");
    if (mode === MODE.TERMINAL) {
      const fg = await readPtyForeground(sessionId, session);
      const recentlyLaunched = Boolean(
        session.transitioningToTerminalUntil && Date.now() < session.transitioningToTerminalUntil
      );
      if ((!fg || isShellProcess(fg)) && !recentlyLaunched) {
        logger.info(`session ${sessionId}: terminal PTY idle at ${fg || "shell"}, launching ${current} ${convMatchesCurrent ? conv.id : "fresh"}`);
        setSessionAgent(sessionId, agentId, { forceSurfaceSwitch: true });
        session.agent = agentId;
        await leaveUi(sessionId, session, convMatchesCurrent ? conv : null);
        if (convMatchesCurrent) setConversationId(sessionId, agentId, conv.id, "resume");
        return { success: true, launched: true };
      }
    }
    logger.debug(`session ${sessionId} already ${mode}`);
    return { success: true, launched: false };
  }

  logger.info(`session ${sessionId}: ${mode} ← ${conv?.agent || session.agent} ${convMatchesCurrent ? conv.id : "fresh"}`);
  setSessionAgent(sessionId, agentId, { forceSurfaceSwitch: true });
  session.agent = agentId;

  if (mode === MODE.UI) {
    await enterUi(sessionId, session);
  } else {
    await leaveUi(sessionId, session, convMatchesCurrent ? conv : null);
  }

  if (convMatchesCurrent) {
    setConversationId(sessionId, agentId, conv.id, "resume");
  }

  broadcast(io, "sessionAgentChanged", { sessionId, agent: agentId });
  return { success: true, launched: mode === MODE.TERMINAL };
}

export function sendTerminalInput(sessionId, session, input) {
  if (session?.daemon && daemonClient.isConnected()) {
    // Fire-and-forget by contract: sendInput returns true/false (send() catches
    // its own write errors), and a session that died between the two exit-Tui
    // writes just yields false — nothing to reject.
    daemonClient.sendInput(sessionId, input);
    return true;
  }
  if (session?.pty) {
    session.pty.write(input);
    return true;
  }
  return false;
}

// Ctrl+C x2 into the PTY — how the TUI exits. Two separate writes, not one:
// omp's key matcher reads a whole chunk and demands exactly one byte, so a
// single "\x03\x03" write matches nothing and its TUI never exits.
function exitTui(sessionId, session) {
  const sent = sendTerminalInput(sessionId, session, "\x03");
  if (sent) setTimeout(() => sendTerminalInput(sessionId, session, "\x03"), 200);
  return sent;
}

// The chat's own CLI, which the daemon runs as a managed process. Stopping it is a
// route on the daemon, not on this agent: the process outlives an agent restart, while
// globalAiManager's registry does not — a stale map makes destroySession a silent no-op
// and leaves the CLI holding the conversation. procId is the session id (aiSession).
async function stopChatCli(sessionId) {
  globalAiManager.destroySession(sessionId);
  if (!daemonClient.isConnected()) return;
  await daemonClient.procStop(sessionId).catch(() => {});
}

// Exit any foreground TUI agent currently occupying the PTY (e.g. `codex resume <id>` or `claude`)
// so a structured UI session / cross-provider switch never collides with an active thread writer lock.
export async function exitPtyForegroundIfRunning(sessionId, session, maxMs = CLI_EXIT_MS) {
  if (!sessionId || !session) return false;
  cancelPendingLeave(sessionId);
  const fg = await readPtyForeground(sessionId, session);
  if (!fg || isShellProcess(fg)) return false;
  if (exitTui(sessionId, session)) {
    logger.info(`session ${sessionId}: exiting foreground PTY TUI (${fg}) for structured UI / provider switch`);
  }
  await waitForShellForeground(sessionId, session, maxMs);
  return true;
}

// Terminal → chat UI. If the PTY is already sitting at a bare shell (`zsh`/`bash`), skip
// Ctrl+C x2 and the 1200ms sleep completely (0ms switch, zero spurious ^C/newlines!).
async function enterUi(sessionId, session) {
  cancelPendingLeave(sessionId);
  await stopChatCli(sessionId);
  await exitPtyForegroundIfRunning(sessionId, session, CLI_EXIT_MS);
}

// Double-quoted so spaces survive; escape what a double-quoted string still reads.
function shellQuote(p) {
  return `"${p.replace(/(["\\$`])/g, "\\$1")}"`;
}

// Build the interactive TUI launch/resume command for terminal mode.
// For Codex, pass `--no-alt-screen` so the TUI runs in inline mode and preserves full
// native terminal scrollback history (matching T3 Code & SwiftTerm upward scrollback).
export function buildInteractiveResumeCommand(engine, conversationId = null, skipPermissions = true) {
  let line = conversationId
    ? resumeCommand(engine, conversationId, skipPermissions)
    : (agentById(engine)?.cmd || engine);
  if (!line) return null;
  if (engine === "codex" && !line.includes("--no-alt-screen")) {
    line = `${line} --no-alt-screen`;
  }
  return line;
}

/**
 * Ensures a terminal-mode AI agent session whose PTY is currently idle at a bare login shell
 * (e.g. `zsh`/`bash` after GUI-first open, restore, or TUI exit) immediately resumes its CLI.
 * Safe to invoke from `joinSession` and `setSessionMode("terminal")`: leaves already-running
 * CLIs untouched and debounces concurrent calls via `session.transitioningToTerminalUntil`.
 */
export async function ensureTerminalAgentRunning(sessionId, session, { sessions = null, io = null } = {}) {
  if (!session || session.companionOf) return { launched: false };
  const currentAgent = session.agent || getSessionAgent(sessionId) || "";
  if (currentAgent.endsWith("-ui")) return { launched: false };
  if (globalAiManager.getSession(sessionId)) return { launched: false };
  if (session.transitioningToTerminalUntil && Date.now() < session.transitioningToTerminalUntil) {
    return { launched: false };
  }
  const conv = await resolveSessionConversation(sessionId, sessions);
  const engine = engineFromAgent(conv?.agent || currentAgent);
  if (!engine || !agentById(engine)) return { launched: false };
  // Only auto-resume when we have a conversation to resume OR the session is explicitly tagged with an agent CLI.
  if (!conv?.id && !currentAgent) return { launched: false };
  const fg = await readPtyForeground(sessionId, session);
  if (fg && !isShellProcess(fg)) return { launched: false };

  logger.info(`session ${sessionId}: terminal PTY idle at ${fg || "shell"}, launching ${engine} ${conv?.id || "fresh"}`);
  setSessionAgent(sessionId, engine);
  session.agent = engine;
  await leaveUi(sessionId, session, conv);
  if (conv?.id) setConversationId(sessionId, engine, conv.id, "resume");
  return { launched: true, engine, conversationId: conv?.id || null };
}

async function leaveUi(sessionId, session, conv) {
  cancelPendingLeave(sessionId);
  // Guard `joinSession` -> `syncExternalConversationIfStale` from firing a duplicate resume line + `\r`!
  session.lastExternalSyncAt = Date.now();
  session.transitioningToTerminalUntil = Date.now() + 3500;
  const chatCwd = globalAiManager.getSession(sessionId)?.cwd || null;
  await stopChatCli(sessionId);
  const engine = engineFromAgent(conv?.agent || session.agent);
  const line = buildInteractiveResumeCommand(engine, conv?.id || null, true);
  if (!line) return;

  const needsCd = process.platform !== "win32" && chatCwd && session.cwd && chatCwd !== session.cwd;
  const full = needsCd ? `cd ${shellQuote(chatCwd)} && ${line}` : line;

  const fg = await readPtyForeground(sessionId, session);
  if (!fg || isShellProcess(fg)) {
    // PTY is already at bare shell: launch CLI immediately with zero ^C spam and zero 1200ms delay!
    session.lastExternalSyncAt = Date.now();
    sendTerminalInput(sessionId, session, `${CLEAR_LINE}${full}\r`);
    logger.debug(`session ${sessionId} → terminal instant (${engine} ${conv?.id || "fresh"})`);
    return;
  }

  // Only if a stale non-shell foreground process is present, exit it first and verify shell returned before typing.
  exitTui(sessionId, session);
  const timer = setTimeout(async () => {
    pendingLeaveTimers.delete(sessionId);
    if ((session.agent || "").endsWith("-ui")) return;
    const shellReady = await waitForShellForeground(sessionId, session, 600);
    if (!shellReady) return;
    session.lastExternalSyncAt = Date.now();
    sendTerminalInput(sessionId, session, `${CLEAR_LINE}${full}\r`);
  }, 350);
  pendingLeaveTimers.set(sessionId, timer);
  logger.debug(`session ${sessionId} → terminal (${engine} ${conv?.id || "fresh"})`);
}
