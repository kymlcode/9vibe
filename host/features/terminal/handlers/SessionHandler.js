import pty from "node-pty";
import * as daemonClient from "../ptyDaemonClient.js";
import { getDefaultShell, getDefaultCwd, buildShellEnv, saveSessionBuffer, loadSessionBuffer, deleteSessionBuffer, saveSessionMetadata, saveWorkspaces, loadSessionNote, saveSessionNote, deleteSessionNote, UPLOAD_DIR } from "../ptyHelper.js";
import { resolveShell, getShellList, SESSION_NAME_MAX, AUTO_NAME_RE, OUTPUT_SLICE_BYTES } from "../constants.js";
import { createLogger } from "../../../lib/logger.js";

const capsLogger = createLogger("terminal");
import { detectAgentClis, agentRenameCommand, agentIdFromProcess, isShellProcess } from "../agentCatalog.js";
import { listAgentSessions, matchLiveSessions, conversationTitle, deleteAgentSession, searchAgentSessions, getConversationUpdatedAt, clearHistoryCache } from "../agentHistory.js";
import { getLiveConversations, forgetSession, claimResumedConversation, getConversation, getSessionAgent, setSessionAgent, getStatus, getLastOutputAt, getLastInputAt, STATES } from "../statusManager.js";
import { setSessionMode, resolveSessionConversation, sendTerminalInput, ensureTerminalAgentRunning, buildInteractiveResumeCommand, CLEAR_LINE } from "../sessionMode.js";
import { sanitizeTerminalReplayBuffer } from "../terminalReplaySanitizer.js";
import { ptyBufferHasConversationHistory, renderTranscriptForTerminal } from "../terminalHistoryRenderer.js";
import { engineFromAgent, modeFromAgent } from "../conversationModes.js";
import { isCodespaces } from "../codespaceManager.js";
import { broadcast } from "../../../transport/broadcast.js";
import { isSensitivePath } from "../../fileExplorer/pathGuard.js";
import { placeOfTask, readCheckout } from "../../fileExplorer/taskWorktree.js";
import { currentSeq, getGap, clearSession } from "../seqStore.js";
import { globalAiManager } from "../../ai/aiManager.js";
import { recoverFromTranscript, readLatestSessionModel } from "../../ai/transcript.js";
import {
  normalizeEngineId,
  loadProviderHandoff,
  getSessionAgentsUsed,
  mergeUnifiedEvents,
  clearProviderHandoff
} from "../../ai/providerHandoff.js";
import { getSessionModelSelection, resolveDefaultModel, resolveDefaultEffort } from "../../ai/models.js";
import { queueSkillInstall } from "../../browserUse/skill.js";
import { aiHistoryChunk } from "../../ai/aiEventSlice.js";
import { AI_REPLAY_BYTES, AI_HISTORY_MAX_BYTES } from "../../ai/constants.js";
import fs from "fs";
import path from "path";

const MAX_BUFFER = 8 * 1024 * 1024;
const JOIN_REPLAY_SIZE = 256 * 1024; // 256KB tail on join — keep join latency low
const PERSISTENCE_MODE = "daemon";
const RESPAWN_DEFAULT_COLS = 80;
const RESPAWN_DEFAULT_ROWS = 24;
const RESPAWN_MIN_COLS = 10;
const RESPAWN_MIN_ROWS = 2;

// Export destroyer so non-socket callers tear down sessions through the same code path.
let sessionDestroyer = null;
export async function destroySessionById(sessionId) {
  if (!sessionDestroyer) return false;
  return await sessionDestroyer(sessionId);
}

// Resolve cols/rows for respawned PTY, falling back to 80x24 if missing or below minimum.
export function pickRespawnSize(session) {
  const cols = session?.lastCols;
  const rows = session?.lastRows;
  if (Number.isInteger(cols) && Number.isInteger(rows) && cols >= RESPAWN_MIN_COLS && rows >= RESPAWN_MIN_ROWS) {
    return { cols, rows };
  }
  return { cols: RESPAWN_DEFAULT_COLS, rows: RESPAWN_DEFAULT_ROWS };
}

// Check if terminal name was auto-generated rather than user-assigned.
function isAutoNamed(session) {
  if (session?.autoNamed === true) return true;
  if (session?.autoNamed === false) return false;
  return AUTO_NAME_RE.test(session?.name || "");
}

function fitName(title) {
  const text = String(title || "").trim();
  if (!text) return "";
  return text.length > SESSION_NAME_MAX ? `${text.slice(0, SESSION_NAME_MAX - 1)}\u2026` : text;
}

// Live terminals shaped for matchLiveSessions: merges statusManager, live AiSession, and persisted
// session metadata so open workspace windows (both PTY and `*-ui` GUI) always tag their history row.
function liveHistoryRows(sessions) {
  const bySession = new Map();
  for (const l of getLiveConversations()) {
    const session = sessions.get(l.sessionId);
    const ai = globalAiManager.getSession(l.sessionId);
    bySession.set(l.sessionId, {
      ...l,
      agent: l.agent || ai?.engine || session?.agent || null,
      conversationId: l.conversationId || ai?.cliSessionId || ai?.threadId || session?.conversationId || null,
      title: (!isAutoNamed(session) ? session?.name : (ai?.threadTitle || session?.name)) || "",
      isGenericName: AUTO_NAME_RE.test(session?.name || ""),
      startedAt: session?.createdAt || null,
      cwd: session?.cwd || session?.workspacePath || null,
      workspacePath: session?.workspacePath || null
    });
  }
  for (const [sessionId, session] of sessions.entries()) {
    if (bySession.has(sessionId)) continue;
    const ai = globalAiManager.getSession(sessionId);
    const agent = getSessionAgent(sessionId) || ai?.engine || session?.agent || null;
    const conversationId = getConversation(sessionId)?.id || ai?.cliSessionId || ai?.threadId || session?.conversationId || null;
    if (!agent && !conversationId) continue;
    bySession.set(sessionId, {
      sessionId,
      agent,
      conversationId,
      title: ai?.threadTitle || session?.name || "",
      isGenericName: AUTO_NAME_RE.test(session?.name || ""),
      startedAt: session?.createdAt || null,
      cwd: session?.cwd || session?.workspacePath || null,
      workspacePath: session?.workspacePath || null
    });
  }
  return [...bySession.values()];
}

async function nameOneSession(io, sessions, sessionId) {
  const session = sessions.get(sessionId);
  if (!session || !isAutoNamed(session)) return false;
  const conv = getConversation(sessionId);
  const agent = conv?.agent || getSessionAgent(sessionId);
  const cwd = session.cwd || session.workspacePath;
  if (!agent || !cwd) return false;
  // Rescan sessions cache only if conversation is missing.
  const rows = await listAgentSessions({ cwd });
  // The engine, not the surface: a chat UI session records "claude-ui", which is no
  // store's id — the transcript source is keyed by engine.
  const engine = engineFromAgent(agent) || agent;
  // Prefer CLI-reported thread name over initial prompt from transcript.
  const named = globalAiManager.getSession(sessionId)?.threadTitle;
  // With a recorded id the title is exact; without one (hook reports no id) the
  // history list's prompt/cwd heuristic is the only signal — same single-candidate
  // rule the modal itself tags rows with.
  const matched = conv
    ? conversationTitle(engine, conv.id, cwd)
    : matchLiveSessions(rows, liveHistoryRows(sessions)).find((r) => r.openSessionId === sessionId)?.title || "";
  let title = named || matched;
  if (!title && conv) {
    await listAgentSessions({ cwd, fresh: true });
    title = conversationTitle(engine, conv.id, cwd);
  }
  if (!title) {
    title = matchLiveSessions(rows, liveHistoryRows(sessions)).find((r) => r.openSessionId === sessionId)?.title || "";
  }
  const name = fitName(title);
  if (!name || name === session.name) return false;
  session.name = name;
  session.autoNamed = true;
  broadcast(io, "session-renamed", { sessionId, name });
  return true;
}

// Sync auto-named terminal titles with their active conversation names.
export async function syncAutoNames(io, sessions, sessionId = null) {
  const ids = sessionId ? [sessionId] : [...sessions.keys()];
  let changed = false;
  for (const id of ids) {
    if (await nameOneSession(io, sessions, id)) changed = true;
  }
  if (changed) saveSessionMetadata(sessions);
}

// The conversation follows the terminal's new name: through the adapter when the
// chat pane owns the CLI, else as the TUI's own rename command typed into the PTY.
// Terminal-mode needs a tracked conversation (its CLI still owns the terminal) and
// an engine with a TUI rename — anything else keeps the name on our side only.
async function pushRenameToConversation(sessions, sessionId, rawName) {
  // The name rides a PTY input line and RPC payloads — control chars are noise there.
  const name = String(rawName || "").replace(/[\x00-\x1f\x7f]/g, " ").replace(/\s+/g, " ").trim().slice(0, SESSION_NAME_MAX);
  if (!name) return;
  const ai = globalAiManager.getSession(sessionId);
  if (ai) {
    await ai.renameConversation(name);
    return;
  }
  const conv = getConversation(sessionId);
  if (!conv) return;
  const agentId = engineFromAgent(conv.agent) || conv.agent;
  const cmd = agentRenameCommand(agentId);
  if (!cmd) return;
  const session = sessions.get(sessionId);
  // The tracked conversation can outlive its TUI (exit → the shell reading is not
  // confirmed yet), and a live agent's own tool can hold the foreground — only
  // the agent TUI itself in front may take the line; a miss just skips the sync.
  const foreground = session?.daemon && daemonClient.isConnected()
    ? (await daemonClient.listSessions().catch(() => [])).find((s) => s.id === sessionId)?.foregroundProcess
    : session?.pty ? path.basename(session.pty.process || "") : null;
  if (agentIdFromProcess(foreground) !== agentId) return;
  // Metachars are worthless in a title and lethal if a guard miss ever lands the
  // line in a shell — drop them from the typed line only (adapters get the full name).
  const safeName = name.replace(/[;&|`$<>\\()]/g, " ").replace(/\s+/g, " ").trim();
  if (!safeName) return;
  // CLEAR_LINE wipes whatever the user is mid-typing so the command lands whole.
  sendTerminalInput(sessionId, session, `${CLEAR_LINE}${cmd} ${safeName}\r`);
}

// Walk chunks from the end — avoid joining full ≤2MB buffer just to keep a tail
function takeBufferTail(chunks, maxLen) {
  if (!chunks?.length || maxLen <= 0) return "";
  let remaining = maxLen;
  const parts = [];
  for (let i = chunks.length - 1; i >= 0 && remaining > 0; i--) {
    const chunk = chunks[i];
    if (chunk.length <= remaining) {
      parts.push(chunk);
      remaining -= chunk.length;
    } else {
      parts.push(chunk.slice(chunk.length - remaining));
      remaining = 0;
    }
  }
  parts.reverse();
  let tail = parts.join("");
  // The byte cut can land mid-ANSI-sequence — the head then starts with a fragment (e.g.
  // ";36;138;61m" missing "\x1b[38;2") which xterm mis-parses. Skip to the next ESC so the replay
  // starts on a clean boundary. Bounded so we never discard a large prefix.
  if (tail.length > 1 && tail.charCodeAt(0) !== 0x1b) {
    const limit = Math.min(tail.length, 512);
    for (let i = 1; i < limit; i++) {
      if (tail.charCodeAt(i) === 0x1b) { tail = tail.slice(i); break; }
    }
  }
  return tail;
}

function attachPtyListeners(ptyProcess, sessionId, sessionData, io, sessions) {
  let saveTimeout = null;

  ptyProcess.onData((data) => {
    sessionData.buffer.push(data);
    // Trim by char length keeping the tail — avoids cutting whole chunks mid-ANSI
    const size = sessionData.buffer.reduce((s, c) => s + c.length, 0);
    if (size > MAX_BUFFER) sessionData.buffer = [takeBufferTail(sessionData.buffer, MAX_BUFFER)];
    broadcast(io, "output", { sessionId, data: Buffer.from(data, "utf-8") });
    if (PERSISTENCE_MODE === "buffer") {
      if (saveTimeout) clearTimeout(saveTimeout);
      saveTimeout = setTimeout(() => saveSessionBuffer(sessionId, sessionData.buffer, PERSISTENCE_MODE), 2000);
    }
  });

  ptyProcess.onExit(({ exitCode }) => {
    console.log(`PTY exited: sessionId=${sessionId}, code=${exitCode}`);
    if (PERSISTENCE_MODE === "buffer" && sessionData.buffer.length > 0) {
      saveSessionBuffer(sessionId, sessionData.buffer, PERSISTENCE_MODE);
    }
    sessions.delete(sessionId);
    deleteSessionBuffer(sessionId);
    clearSession(sessionId); // drop seq counter + gap ring
    forgetSession(sessionId);
    broadcast(io, "sessionClosed", sessionId);
  });
}

const TRANSCRIPT_MAX_BYTES = 1024 * 1024;
const TRANSCRIPT_EXTENDED_MAX_BYTES = 4 * 1024 * 1024;
const TRANSCRIPT_DEFAULT_ITEMS = 600;
const TRANSCRIPT_MAX_ITEMS = 20000;
const TRANSCRIPT_PTY_MAX_CHUNKS = 32;
const TRANSCRIPT_THINKING_MAX_CHARS = 12000;
const TRANSCRIPT_DETAIL_MAX_CHARS = 4000;

// Strip ANSI escape sequences and collapse spinner carriage-returns into readable text.
export function stripTerminalAnsi(raw) {
  if (!raw) return "";
  let text = String(raw);
  // Strip OSC (ESC ] ... BEL/ST), DCS/APC/PM (ESC P/_/^ ... ST), CSI (ESC [ ... final),
  // ECMA-48 nF charset/mode sequences (e.g. ESC ( B, ESC ) 0, ESC # 8), and 2-byte ESC sequences.
  text = text
    .replace(/\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)/g, "")
    .replace(/\x1b[P_^][\s\S]*?\x1b\\/g, "")
    .replace(/\x1b\[[0-?]*[ -/]*[@-~]/g, "")
    .replace(/\x1b[ -/]+[0-~]/g, "")
    .replace(/\x1b[@-Z\\-_]/g, "");
  // Normalize CRLF -> LF, then resolve bare CR overwrites per line so progress spinners collapse cleanly.
  text = text.replace(/\r\n/g, "\n");
  const outLines = [];
  for (const line of text.split("\n")) {
    const resolved = line.includes("\r") ? line.split("\r").pop() : line;
    const cleaned = resolved.replace(/[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]/g, "");
    outLines.push(cleaned);
  }
  // Collapse runs of >2 blank lines while preserving intentional paragraph breaks.
  const compacted = [];
  let blanks = 0;
  for (const line of outLines) {
    if (!line.trim()) {
      blanks++;
      if (blanks <= 2) compacted.push("");
    } else {
      blanks = 0;
      compacted.push(line);
    }
  }
  return compacted.join("\n").trim();
}

function summarizeToolInput(input) {
  if (!input || typeof input !== "object") return "";
  const candidate = input.command || input.file_path || input.path || input.Path || input.CommandLine || input.query || input.pattern || input.url;
  if (typeof candidate === "string" && candidate.trim()) return candidate.trim().slice(0, 320);
  try {
    const json = JSON.stringify(input);
    return json && json !== "{}" ? json.slice(0, 320) : "";
  } catch {
    return "";
  }
}

const STRUCTURED_PROGRESS_TOOLS = new Set([
  "todowrite",
  "todo_write",
  "todo_list",
  "todo",
  "taskcreate",
  "task_create",
  "taskupdate",
  "task_update",
  "update_plan",
  "update_steps",
  "exitplanmode",
  "write_plan"
]);

function extractTimestampMs(ev) {
  const raw = ev?.timestamp ?? ev?.data?.timestamp;
  if (typeof raw === "number" && Number.isFinite(raw)) return raw;
  if (typeof raw === "string" && raw) {
    const ms = Date.parse(raw);
    if (Number.isFinite(ms)) return ms;
  }
  return undefined;
}

// Compact recovered AI transcript events into clean display items bounded by size and count.
// Supports optional cursor pagination via `beforeIndex` so clients can load arbitrarily large
// histories all the way back to Turn 1 without hitting single-payload byte ceilings.
export function buildTranscriptItems(events, maxItems = TRANSCRIPT_DEFAULT_ITEMS, beforeIndex = null) {
  if (!Array.isArray(events) || events.length === 0) {
    return { items: [], totalCount: 0, startIndex: 0, truncated: false };
  }
  const rawItems = [];
  const toolById = new Map();
  let assistantBuf = "";
  let assistantTs;
  const flushAssistant = () => {
    const trimmed = assistantBuf.trim();
    const ts = assistantTs;
    assistantBuf = "";
    assistantTs = undefined;
    if (trimmed) rawItems.push({ role: "assistant", text: trimmed, ...(ts !== undefined ? { timestamp: ts } : {}) });
  };

  for (const ev of events) {
    if (!ev || !ev.event) continue;
    const d = ev.data || {};
    const ts = extractTimestampMs(ev);
    const tsObj = ts !== undefined ? { timestamp: ts } : {};
    if (ev.event === "user_message") {
      flushAssistant();
      const text = String(d.text || "").trim();
      if (text) rawItems.push({ role: "user", text, ...tsObj });
    } else if (ev.event === "delta") {
      if (typeof d.text === "string" && d.text) {
        if (!assistantBuf && ts !== undefined) assistantTs = ts;
        assistantBuf += d.text;
      }
    } else if (ev.event === "turn_complete") {
      flushAssistant();
    } else if (ev.event === "thinking") {
      flushAssistant();
      const text = String(d.text || "").trim();
      if (text) {
        const last = rawItems[rawItems.length - 1];
        if (last && last.role === "thinking") {
          const merged = `${last.text}\n\n${text}`;
          last.text = merged.slice(0, TRANSCRIPT_THINKING_MAX_CHARS);
        } else {
          rawItems.push({ role: "thinking", text: text.slice(0, TRANSCRIPT_THINKING_MAX_CHARS), ...tsObj });
        }
      }
    } else if (ev.event === "tool_start" || ev.event === "tool_use" || ev.event === "tool_child") {
      flushAssistant();
      const callId = typeof d.id === "string" && d.id ? d.id : null;
      const title = String(d.name || "tool");
      const summary = summarizeToolInput(d.input);
      let rawInput;
      if (STRUCTURED_PROGRESS_TOOLS.has(title.toLowerCase()) && d.input && typeof d.input === "object") {
        try {
          const json = JSON.stringify(d.input);
          if (json && json.length <= 16384) rawInput = json;
        } catch {}
      }
      if (callId && toolById.has(callId)) {
        const existing = toolById.get(callId);
        if (summary && !existing.text) existing.text = summary;
        if (rawInput && !existing.rawInput) existing.rawInput = rawInput;
      } else {
        const item = {
          role: "tool",
          title,
          text: summary,
          status: "done",
          ...tsObj,
          ...(rawInput ? { rawInput } : {})
        };
        if (callId) toolById.set(callId, item);
        rawItems.push(item);
      }
    } else if (ev.event === "tool_result" || ev.event === "tool_result_child") {
      const callId = typeof d.id === "string" && d.id ? d.id : null;
      const output = String(d.error || d.output || "").trim();
      const isErr = Boolean(d.error) || d.status === "error";
      const target = (callId && toolById.get(callId))
        || (rawItems[rawItems.length - 1]?.role === "tool" ? rawItems[rawItems.length - 1] : null);
      if (target) {
        if (isErr) target.status = "error";
        else if (d.status) target.status = String(d.status);
        if (output && !target.detail) target.detail = output.slice(0, TRANSCRIPT_DETAIL_MAX_CHARS);
      } else if (output) {
        rawItems.push({
          role: "tool",
          title: String(d.name || "tool"),
          text: output.slice(0, TRANSCRIPT_DETAIL_MAX_CHARS),
          status: isErr ? "error" : "done",
          ...tsObj
        });
      }
    } else if (ev.event === "diff") {
      const diffBody = String(d.patch || d.content || "").trim();
      const file = String(d.file || "").trim();
      if (diffBody) {
        const last = rawItems[rawItems.length - 1];
        if (last && last.role === "tool") {
          const combined = last.detail ? `${last.detail}\n\n${diffBody}` : diffBody;
          last.detail = combined.slice(0, TRANSCRIPT_DETAIL_MAX_CHARS);
        } else {
          rawItems.push({
            role: "tool",
            title: "Diff",
            text: file || "File change",
            detail: diffBody.slice(0, TRANSCRIPT_DETAIL_MAX_CHARS),
            status: "done",
            ...tsObj
          });
        }
      }
    } else if (ev.event === "error" || ev.event === "prompt_refused") {
      flushAssistant();
      const msg = String(d.message || d.reason || "").trim();
      if (msg) {
        rawItems.push({ role: "terminal", title: "Error", text: msg.slice(0, TRANSCRIPT_DETAIL_MAX_CHARS), ...tsObj });
      }
    }
  }
  flushAssistant();

  const totalCount = rawItems.length;
  const endIndex = Number.isInteger(beforeIndex) && beforeIndex >= 0 && beforeIndex < totalCount
    ? beforeIndex
    : totalCount;
  const cap = Number.isFinite(maxItems) && maxItems > 0 ? Math.min(maxItems, TRANSCRIPT_MAX_ITEMS) : TRANSCRIPT_DEFAULT_ITEMS;
  const maxBytes = cap > 600 ? TRANSCRIPT_EXTENDED_MAX_BYTES : TRANSCRIPT_MAX_BYTES;
  const sliceStart = Math.max(0, endIndex - cap);
  const sliced = rawItems.slice(sliceStart, endIndex);

  // Enforce a UTF-8 byte ceiling from the tail of the requested page so huge transcripts never stall mobile sockets.
  let bytes = 0;
  const bounded = [];
  for (let i = sliced.length - 1; i >= 0; i--) {
    const item = sliced[i];
    const sz = Buffer.byteLength(item.text || "", "utf8") + Buffer.byteLength(item.detail || "", "utf8") + 64;
    if (bounded.length > 0 && bytes + sz > maxBytes) {
      break;
    }
    bytes += sz;
    bounded.push(item);
  }
  bounded.reverse();
  const startIndex = sliceStart + (sliced.length - bounded.length);
  const truncated = startIndex > 0;
  return { items: bounded, totalCount, startIndex, truncated };
}

// Read full conversation history (AI disk transcript when available, else full 2MB daemon log).
export function setupSessionHandlers(socket, io, sessions, workspaces, sessionWorkspaces, sessionOrder = [], joiningSockets = null) {
  const persist = () => saveWorkspaces(workspaces, sessionWorkspaces, sessionOrder);
  const trackJoinSocket = (sessionId) => {
    if (!joiningSockets || !sessionId) return () => {};
    let set = joiningSockets.get(sessionId);
    if (!set) { set = new Set(); joiningSockets.set(sessionId, set); }
    set.add(socket);
    return () => {
      const cur = joiningSockets.get(sessionId);
      if (!cur) return;
      cur.delete(socket);
      if (cur.size === 0) joiningSockets.delete(sessionId);
    };
  };

  // Both names are broadcast during transition so clients on previous versions refresh.
  const broadcastChanged = () => {
    broadcast(io, "workspacesChanged");
    broadcast(io, "groupsChanged");
  };

  // Tear down a session across daemon/PTY paths without broadcasting.
  const destroySession = async (sessionId) => {
    const session = sessions.get(sessionId);
    if (!session) return false;
    globalAiManager.destroySession(sessionId);
    if (session.daemon && daemonClient.isConnected()) {
      try {
        await daemonClient.deleteSession(sessionId);
      } catch (e) {
        return false;
      }
    } else if (session.pty) {
      session.pty.kill();
      deleteSessionBuffer(sessionId);
    }
    sessions.delete(sessionId);
    clearSession(sessionId); // drop seq counter + gap ring
    forgetSession(sessionId);
    clearProviderHandoff(sessionId);
    if (sessionWorkspaces[sessionId]) { delete sessionWorkspaces[sessionId]; persist(); }
    deleteSessionNote(sessionId);
    saveSessionMetadata(sessions);
    // A companion terminal belongs to its session and goes with it.
    for (const [id, s] of [...sessions.entries()]) {
      if (s.companionOf === sessionId && await destroySession(id)) broadcast(io, "sessionClosed", id);
    }
    return true;
  };
  sessionDestroyer = destroySession;

  // A session can also end without destroySession (its shell exits, its workspace is deleted, it was deleted while its
  // companion was being made). Its companions then belong to nothing and no list shows them, so they are closed here.
  const closeOrphanCompanions = async () => {
    for (const [id, s] of [...sessions.entries()]) {
      if (s.companionOf && !sessions.has(s.companionOf) && await destroySession(id)) broadcast(io, "sessionClosed", id);
    }
  };

  socket.on("getSessions", async (callback) => {
    capsLogger.info("[diag] getSessions arrived (socket ready to answer)");
    try {
      await closeOrphanCompanions();
      // Refresh live daemon cwds in ONE batched listSessions IPC call instead of N per-session round-trips.
      const useDaemon = PERSISTENCE_MODE === "daemon" && daemonClient.isConnected();
      const liveCwdById = new Map();
      if (useDaemon && sessions.size > 0) {
        const daemonList = await daemonClient.listSessions().catch(() => []);
        for (const row of daemonList) {
          if (row?.id && row?.cwd) liveCwdById.set(row.id, row.cwd);
        }
      }
      // Several sessions usually share a folder.
      const checkouts = new Map();
      const checkoutOf = (dir) => {
        if (!checkouts.has(dir)) checkouts.set(dir, readCheckout(dir));
        return checkouts.get(dir);
      };
      const list = [...sessions.entries()].map(([id, session]) => {
        let cwd = session.cwd;
        const liveCwd = liveCwdById.get(id);
        if (liveCwd) { cwd = liveCwd; if (session.cwd !== liveCwd) session.cwd = liveCwd; }
        const workspaceId = sessionWorkspaces[id] || null;
        return {
          id, name: session.name, createdAt: session.createdAt, restored: session.restored || false,
          shellId: session.shellId, shellLabel: session.shellLabel, cwd,
          workspaceId,
          // workspacePath is fixed at creation: a `cd` must not move a terminal to another
          // workspace. cwd above is the live one, for display only.
          workspacePath: session.workspacePath || workspaces.get(workspaceId)?.path || null,
          git: checkoutOf(cwd),
          groupId: workspaceId, // legacy field, drop at 2.6
          agent: session.agent || getSessionAgent(id) || null,
          agentsUsed: getSessionAgentsUsed(id, [session.agentsUsed, session.agent, getSessionAgent(id)]),
          companionOf: session.companionOf || null
        };
      });
      // Sort by persisted order; unranked ids (new sessions) fall to the end, stable
      const rank = new Map(sessionOrder.map((id, i) => [id, i]));
      list.sort((a, b) => (rank.has(a.id) ? rank.get(a.id) : Infinity) - (rank.has(b.id) ? rank.get(b.id) : Infinity));
      callback(list); capsLogger.info(`[diag] getSessions ack → ${list.length} sessions`);
    } catch (error) {
      console.error("Failed to list sessions:", error);
      callback([]);
    }
  });

  socket.on("getShells", (callback) => {
    callback({ platform: process.platform, shells: getShellList() });
  });

  const listWorkspaces = (callback) => {
    capsLogger.info(`[diag] getWorkspaces arrived+ack → ${workspaces.size} workspaces`);
    callback(Array.from(workspaces.values()));
  };

  const createWorkspace = ({ name, path: wsPath }, callback) => {
    // Validate path points to a real directory if supplied.
    let resolvedPath = null;
    if (wsPath) {
      if (isSensitivePath(wsPath)) return callback({ success: false, error: "Access denied" });
      try {
        if (!fs.existsSync(wsPath) || !fs.statSync(wsPath).isDirectory()) {
          return callback({ success: false, error: "Path is not a directory" });
        }
        resolvedPath = path.resolve(wsPath);
      } catch (error) {
        return callback({ success: false, error: error.message });
      }
    }
    const existing = resolvedPath && [...workspaces.values()].find((w) => w.path === resolvedPath);
    if (existing) return callback({ success: true, workspace: existing, group: existing });

    const id = `ws-${Date.now()}`;
    const workspace = {
      id,
      name: name || (resolvedPath ? path.basename(resolvedPath) : "Workspace"),
      path: resolvedPath,
      createdAt: Date.now()
    };
    workspaces.set(id, workspace);
    persist();
    broadcastChanged();
    callback({ success: true, workspace, group: workspace });
  };

  const renameWorkspace = ({ workspaceId, groupId, name }, callback) => {
    const workspace = workspaces.get(workspaceId || groupId);
    if (!workspace) return callback({ success: false, error: "Workspace not found" });
    workspace.name = name;
    persist();
    broadcastChanged();
    callback({ success: true });
  };

  const deleteWorkspace = async ({ workspaceId, groupId }, callback) => {
    const id = workspaceId || groupId;
    if (!workspaces.delete(id)) return callback({ success: false, error: "Workspace not found" });
    try {
      const targetIds = Object.keys(sessionWorkspaces).filter((sid) => sessionWorkspaces[sid] === id);
      for (const sid of targetIds) {
        const session = sessions.get(sid);
        // Clean up AI session alongside terminal so process does not orphan.
        globalAiManager.destroySession(sid);
        if (session) {
          if (session.daemon && daemonClient.isConnected()) {
            try { await daemonClient.deleteSession(sid); } catch {}
          } else if (session.pty) {
            session.pty.kill();
            deleteSessionBuffer(sid);
          }
          sessions.delete(sid);
          clearSession(sid); // drop seq counter + gap ring
          forgetSession(sid);
          broadcast(io, "sessionClosed", sid);
        }
        delete sessionWorkspaces[sid];
      }
      persist();
      broadcastChanged();
      callback({ success: true });
    } catch (error) {
      console.error("Failed to delete workspace:", error);
      callback({ success: false, error: error.message });
    }
  };

  const moveSession = ({ sessionId, workspaceId, groupId }, callback) => {
    const id = workspaceId ?? groupId;
    if (id && workspaces.has(id)) {
      sessionWorkspaces[sessionId] = id;
      const session = sessions.get(sessionId);
      if (session) session.workspacePath = workspaces.get(id).path || null;
    } else {
      delete sessionWorkspaces[sessionId];
    }
    persist();
    broadcastChanged();
    callback({ success: true });
  };

  // Repos the user marked as reference-only. Stored per workspace on the agent, so the
  // choice follows the machine rather than one browser.
  const setHiddenRepos = ({ workspaceId, paths }, callback) => {
    const workspace = workspaces.get(workspaceId);
    if (!workspace) return callback?.({ success: false, error: "Workspace not found" });
    workspace.hiddenRepos = Array.isArray(paths) ? [...new Set(paths.filter((p) => typeof p === "string"))] : [];
    persist();
    broadcastChanged();
    callback?.({ success: true, hiddenRepos: workspace.hiddenRepos });
  };

  socket.on("setWorkspaceHiddenRepos", setHiddenRepos);
  socket.on("getWorkspaces", listWorkspaces);
  socket.on("createWorkspace", createWorkspace);
  socket.on("renameWorkspace", renameWorkspace);
  socket.on("deleteWorkspace", deleteWorkspace);
  socket.on("moveSession", moveSession);

  // Legacy group aliases — a client on the previous version still works. Drop at 2.6.
  socket.on("getGroups", listWorkspaces);
  socket.on("createGroup", createWorkspace);
  socket.on("renameGroup", renameWorkspace);
  socket.on("deleteGroup", deleteWorkspace);

  socket.on("reorderSession", (payload, callback) => {
    const orderedIds = payload?.orderedIds;
    if (!Array.isArray(orderedIds)) return callback?.({ success: false, error: "orderedIds required" });
    const moving = new Set(orderedIds);
    // Rebuild global order: keep others in place, splice the workspace's ids into their first slot
    const rest = sessionOrder.filter((id) => !moving.has(id));
    const others = [...sessions.keys()].filter((id) => !moving.has(id) && !rest.includes(id));
    sessionOrder.length = 0;
    sessionOrder.push(...rest, ...others, ...orderedIds);
    persist();
    broadcastChanged();
    callback?.({ success: true });
  });

  // TUI agent CLIs detected on PATH (cached) — powers the new-terminal modal
  socket.on("getAgentClis", (_payload, callback) => {
    if (typeof _payload === "function") callback = _payload; // bare-emit legacy shape
    callback?.({ success: true, agents: detectAgentClis() });
  });

  // List past agent CLI conversations for a directory to resume in place.
  socket.on("getAgentSessions", async ({ cwd, limit, fresh } = {}, callback) => {
    const rows = await listAgentSessions({ cwd, limit, fresh: Boolean(fresh) });
    callback?.({ success: true, sessions: matchLiveSessions(rows, liveHistoryRows(sessions)) });
    syncAutoNames(io, sessions);
  });

  // Global conversation search: every directory's transcripts, content included.
  socket.on("searchAgentSessions", async ({ query } = {}, callback) => {
    const { sessions: found, truncated } = await searchAgentSessions({ query });
    callback?.({ success: true, sessions: matchLiveSessions(found, liveHistoryRows(sessions)), truncated });
  });

  // Reload an idle resumed agent CLI in place if its external transcript on disk advanced strictly
  // AFTER this PTY's last local activity (e.g., another turn happened in IDE/local terminal outside 9Vibe).
  const EXTERNAL_SYNC_MARGIN_MS = 3000;
  const EXTERNAL_SYNC_IDLE_MS = 4000;
  const EXTERNAL_SYNC_COOLDOWN_MS = 8000;

  const isReloadableForeground = (fg, engine) => {
    if (!fg) return true;
    if (isShellProcess(fg)) return true;
    if (agentIdFromProcess(fg) === engine) return true;
    const lower = String(fg).toLowerCase();
    // Node/Python/Bun wrappers commonly host agent CLIs (claude, codex, opencode, agy).
    return lower === "node" || lower === "bun" || lower === "deno" || lower === "python" || lower === "python3";
  };

  const syncExternalConversationIfStale = async (sessionId, session, { force = false } = {}) => {
    if (!session) return false;
    // Never touch PTY input while Structured AI (`*-ui`) owns the session or while `leaveUi` is handing off!
    if ((session.agent || getSessionAgent(sessionId) || "").endsWith("-ui")) return false;
    if (globalAiManager.getSession(sessionId)) return false;
    if (session.transitioningToTerminalUntil && Date.now() < session.transitioningToTerminalUntil) return false;
    const conv = getConversation(sessionId);
    if (!conv || !conv.id || conv.agent === "tmux") return false;
    const engine = engineFromAgent(conv.agent) || conv.agent;
    const line = buildInteractiveResumeCommand(engine, conv.id, true);
    if (!line) return false;

    const now = Date.now();
    if (!force && session.lastExternalSyncAt && now - session.lastExternalSyncAt < EXTERNAL_SYNC_COOLDOWN_MS) return false;
    if (getStatus(sessionId)?.state === STATES.WORKING) return false;

    const localActivityAt = Math.max(
      getLastOutputAt(sessionId),
      getLastInputAt(sessionId),
      session.lastExternalSyncAt || 0,
      session.createdAt || 0
    );
    if (!force && now - localActivityAt < EXTERNAL_SYNC_IDLE_MS) return false;

    const externalAt = getConversationUpdatedAt(engine, conv.id, session.cwd || session.workspacePath);
    if (!externalAt || externalAt <= localActivityAt + EXTERNAL_SYNC_MARGIN_MS) return false;

    const readForeground = async () => {
      if (session.daemon && daemonClient.isConnected()) {
        return (await daemonClient.listSessions().catch(() => [])).find((s) => s.id === sessionId)?.foregroundProcess || null;
      }
      return session.pty ? path.basename(session.pty.process || "") : null;
    };

    const fg = await readForeground();
    if (!isReloadableForeground(fg, engine)) return false;

    session.lastExternalSyncAt = Date.now();
    capsLogger.info(`[sync] external transcript newer by ${Math.round((externalAt - localActivityAt) / 1000)}s for ${sessionId} (${engine}:${conv.id}); refreshing CLI in place`);

    if (isShellProcess(fg)) {
      sendTerminalInput(sessionId, session, `${CLEAR_LINE}${line}\r`);
      return true;
    }

    // Exit stale TUI cleanly (Ctrl+C x2), wait until shell prompt actually returns, then re-launch resume command.
    sendTerminalInput(sessionId, session, "\x03");
    setTimeout(() => sendTerminalInput(sessionId, session, "\x03"), 180);
    (async () => {
      const deadline = Date.now() + 2000;
      let returnedToShell = false;
      while (Date.now() < deadline) {
        await new Promise((r) => setTimeout(r, 150));
        if (!sessions.has(sessionId)) return;
        const curFg = await readForeground();
        if (isShellProcess(curFg)) {
          returnedToShell = true;
          break;
        }
      }
      // Never inject `${line}\r` into a TUI that refused to exit!
      if (!returnedToShell || !sessions.has(sessionId)) return;
      if ((session.agent || getSessionAgent(sessionId) || "").endsWith("-ui")) return;
      session.lastExternalSyncAt = Date.now();
      sendTerminalInput(sessionId, session, `${CLEAR_LINE}${line}\r`);
    })().catch(() => {});
    return true;
  };

  // Claim conversation immediately on resume rather than waiting for first CLI hook.
  socket.on("claimAgentSession", ({ sessionId, agent, conversationId } = {}, callback) => {
    claimResumedConversation(sessionId, { agent, sessionId: conversationId });
    const session = sessions.get(sessionId);
    if (session) {
      if (!session.agent && agent && agent !== "tmux") session.agent = agent;
      saveSessionMetadata(sessions);
      clearHistoryCache(session.cwd || session.workspacePath || null);
    }
    queueSkillInstall(engineFromAgent(agent) || agent);
    syncAutoNames(io, sessions, sessionId);
    callback?.({ success: true });
  });

  // On-demand external transcript freshness check when a warm tab becomes visible again.
  socket.on("syncSessionHistory", async ({ sessionId, force } = {}, callback) => {
    const session = sessions.get(sessionId);
    if (!session) return callback?.({ success: false, reloaded: false });
    try {
      const reloaded = await syncExternalConversationIfStale(sessionId, session, { force: Boolean(force) });
      callback?.({ success: true, reloaded });
    } catch (e) {
      callback?.({ success: false, reloaded: false, error: e.message });
    }
  });

  // Move a terminal between the agent CLI in it and the chat UI, on the exact
  // conversation it is already running.
  socket.on("setSessionMode", async ({ sessionId, mode } = {}, callback) => {
    try {
      const res = await setSessionMode(sessionId, mode, { sessions, io });
      if (res.success) saveSessionMetadata(sessions);
      callback?.(res);
    } catch (err) {
      capsLogger.error(`setSessionMode failed: ${err.message}`);
      callback?.({ success: false, error: err.message });
    }
  });

  socket.on("deleteAgentSession", async ({ agent, sessionId, cwd } = {}, callback) => {
    try {
      const ok = await deleteAgentSession({ agent, sessionId, cwd });
      callback?.({ success: ok });
    } catch (err) {
      callback?.({ success: false, error: err?.message });
    }
  });

  socket.on("createSession", async (payload, callback) => {
    const { name, shellId, workspaceId, groupId, cwd, nameIsAuto, agent, replaces, claim, companionOf: companionRequest } = payload ?? {};
    // A companion is a plain shell that belongs to another session (the terminal under a conversation): lists hide it,
    // and it is closed with that session. Only a top-level session can have one.
    const companionOf = typeof companionRequest === "string" && companionRequest ? companionRequest : null;
    if (companionRequest != null && (!companionOf || !sessions.has(companionOf) || sessions.get(companionOf).companionOf || agent || replaces)) {
      return callback({ success: false, error: "Invalid companion session" });
    }
    const sessionId = `session-${Date.now()}`;
    const wsId = workspaceId ?? groupId;
    // A task's folder is elsewhere on disk; its terminal is still listed with the project.
    const workspace = workspaces.get(wsId ?? placeOfTask(cwd, [...workspaces.values()])?.workspaceId) ?? null;
    const agentId = typeof agent === "string" ? agent : agent?.id || null;
    // Just-in-time browserUse skill — installs only if the feature is enabled.
    if (agentId) queueSkillInstall(engineFromAgent(agentId) || agentId);

    try {
      const shellConfig = resolveShell(shellId);
      const shellEnv = buildShellEnv();
      shellEnv.VIBE9_SESSION_ID = sessionId;
      // cwd comes from the client (a folder picked in the tree, or the last session's cwd);
      // validate at this trust boundary — fall back to the workspace root, then the default.
      let resolvedCwd = getDefaultCwd(isCodespaces());
      // A malformed cwd (NUL byte, non-string) makes existsSync throw
      const usable = (dir) => {
        try { return dir && !isSensitivePath(dir) && fs.existsSync(dir); } catch { return false; }
      };
      if (usable(workspace?.path)) resolvedCwd = workspace.path;
      if (usable(cwd)) resolvedCwd = cwd;
      const workspacePath = workspace?.path || null;

      // Auto-named terminals track conversation title; user-named terminals are not renamed.
      const autoNamed = !name || nameIsAuto === true;
      const autoName = name || `Term ${sessions.size + 1}`;

      // A replacement is one transaction: the new terminal exists before the old one
      // is announced as gone, so no client ever sees a list (or a pane row) without it.
      // The retired id travels on the ack so the caller can hand its slot over.
      const retire = async (result) => {
        // The replacement takes over the old session's companions, so they survive the swap.
        if (replaces && replaces !== result.sessionId) {
          for (const s of sessions.values()) if (s.companionOf === replaces) s.companionOf = result.sessionId;
        }
        const retired = replaces && replaces !== result.sessionId && await destroySession(replaces);
        broadcast(io, "sessionsChanged");
        callback({ ...result, replaced: retired ? replaces : null });
        if (retired) broadcast(io, "sessionClosed", replaces);
      };

      if (PERSISTENCE_MODE === "daemon" && daemonClient.isConnected()) {
        const result = await daemonClient.createSession(autoName, 80, 24, shellId, sessionId, resolvedCwd);
        if (result.success) {
          if (agentId) setSessionAgent(result.sessionId, agentId);
          if (claim?.agent && claim?.conversationId) {
            claimResumedConversation(result.sessionId, { agent: claim.agent, sessionId: claim.conversationId });
            clearHistoryCache(resolvedCwd);
          }
          sessions.set(result.sessionId, { daemon: true, name: autoName, autoNamed, createdAt: Date.now(), cwd: result.cwd, workspacePath, shellId: result.shellId, shellLabel: result.shellLabel, agent: agentId, companionOf });
          if (workspace) { sessionWorkspaces[result.sessionId] = workspace.id; persist(); }
          saveSessionMetadata(sessions);
          await retire({ success: true, sessionId: result.sessionId, shellLabel: result.shellLabel });
        } else {
          callback({ success: false, error: result.error });
        }
        return;
      }

      const ptyProcess = pty.spawn(shellConfig.path, shellConfig.args, { name: "xterm-256color", cols: 80, rows: 24, cwd: resolvedCwd, env: shellEnv, useConpty: false });
      if (agentId) setSessionAgent(sessionId, agentId);
      if (claim?.agent && claim?.conversationId) {
        claimResumedConversation(sessionId, { agent: claim.agent, sessionId: claim.conversationId });
        clearHistoryCache(resolvedCwd);
      }
      const sessionData = { pty: ptyProcess, name: autoName, autoNamed, createdAt: Date.now(), buffer: [], cwd: resolvedCwd, workspacePath, shellId: shellConfig.id, shellLabel: shellConfig.label, agent: agentId, companionOf };

      attachPtyListeners(ptyProcess, sessionId, sessionData, io, sessions);
      sessions.set(sessionId, sessionData);
      if (workspace) { sessionWorkspaces[sessionId] = workspace.id; persist(); }
      await retire({ success: true, sessionId, shellLabel: shellConfig.label });
    } catch (error) {
      console.error("Failed to create session:", error);
      callback({ success: false, error: error.message });
    }
  });

  // Build an ANSI-formatted conversation history preamble from the authoritative on-disk transcript
  // whenever the live PTY buffer does not already contain those conversation turns (e.g. bare shell
  // before CLI resume, newly resumed `agy`/`claude`/`codex`, or after a daemon respawn).
  const buildTerminalHistoryPreamble = async (sessionId, session, rawPtySample) => {
    try {
      if (!session) return null;
      const hadConvId = Boolean(session.conversationId);
      const conv = await resolveSessionConversation(sessionId, sessions);
      if (!hadConvId && session.conversationId) {
        saveSessionMetadata(sessions);
      }
      if (!conv?.id || conv.agent === "tmux") return null;
      const engine = engineFromAgent(conv.agent) || conv.agent;
      const cwd = session.cwd || session.workspacePath || null;
      const events = recoverFromTranscript(engine, cwd, conv.id, null, { full: true, maxEvents: 40000 });
      if (!Array.isArray(events) || events.length === 0) return null;
      const { items, totalCount } = buildTranscriptItems(events, TRANSCRIPT_MAX_ITEMS);
      if (!items.length) return null;
      if (rawPtySample && rawPtySample.length > 0 && ptyBufferHasConversationHistory(rawPtySample, items)) {
        return null;
      }
      const rendered = renderTranscriptForTerminal(items, {
        agent: engine,
        title: session.name || "",
        totalCount
      });
      return rendered ? Buffer.from(rendered, "utf8") : null;
    } catch {
      return null;
    }
  };

  const emitReplayPreamble = (sessionId, preambleBuf) => {
    if (!preambleBuf || !preambleBuf.length) return;
    const seq = currentSeq(sessionId);
    for (let off = 0; off < preambleBuf.length; off += OUTPUT_SLICE_BYTES) {
      const piece = preambleBuf.subarray(off, off + OUTPUT_SLICE_BYTES);
      // Marked `modeRestore: true` so clients render it directly ahead of PTY replay in scrollback
      // without skewing daemon `replaySize` / `requestHistory` byte-offset accounting.
      socket.emit("output", { sessionId, enc: "bin", data: piece, replay: true, modeRestore: true, seq });
    }
  };

  socket.on("joinSession", async (payload, callback) => {
    // Accept {sessionId, cols, rows} or legacy bare sessionId; use client size for respawned PTY.
    const sessionId = typeof payload === "string" ? payload : payload?.sessionId;
    const joinCols = typeof payload === "object" ? payload?.cols : undefined;
    const joinRows = typeof payload === "object" ? payload?.rows : undefined;
    let session = sessions.get(sessionId);

    // Session gone (daemon killed / restarted, metadata lost) → recreate a fresh PTY in the same tab
    if (!session && PERSISTENCE_MODE === "daemon" && daemonClient.isConnected()) {
      try {
        const autoName = `Term ${sessions.size + 1}`;
        const cwd = getDefaultCwd(isCodespaces());
        const { cols, rows } = pickRespawnSize({ lastCols: joinCols, lastRows: joinRows });
        const created = await daemonClient.createSession(autoName, cols, rows, undefined, sessionId, cwd);
        if (!created.success) return callback({ success: false, error: created.error });
        session = { daemon: true, name: autoName, createdAt: Date.now(), cwd: created.cwd, shellId: created.shellId, shellLabel: created.shellLabel, lastCols: cols, lastRows: rows };
        sessions.set(sessionId, session);
        saveSessionMetadata(sessions);
        const releaseJoin = trackJoinSocket(sessionId);
        let result;
        try {
          result = await daemonClient.joinSession(sessionId);
        } finally {
          releaseJoin();
        }
        return callback({ success: result.success, name: session.name, cwd: result.cwd || session.cwd, recreated: true, error: result.error });
      } catch (e) {
        return callback({ success: false, error: e.message });
      }
    }

    if (!session) return callback({ success: false, error: "Session not found" });

    if (session.daemon && daemonClient.isConnected()) {
      try {
        // Session lost after daemon respawn → recreate PTY with same id + title + prior cwd (buffer gone, metadata kept)
        if (session.needsRespawn) {
          const { cols, rows } = pickRespawnSize({ lastCols: joinCols ?? session.lastCols, lastRows: joinRows ?? session.lastRows });
          const created = await daemonClient.createSession(session.name, cols, rows, session.shellId, sessionId, session.cwd);
          if (!created.success) return callback({ success: false, error: created.error });
          delete session.needsRespawn;
          session.cwd = created.cwd;
          session.shellLabel = created.shellLabel;
          session.lastCols = cols;
          session.lastRows = rows;
          saveSessionMetadata(sessions);
        }
        // Peek the live PTY tail so we can prepend an ANSI-formatted historical transcript into
        // scrollback when the PTY buffer sits at bare shell or a CLI that omits prior turns.
        const sample = await daemonClient.requestHistory(sessionId, 0).catch(() => null);
        const sampleBuf = sample?.prefix ? Buffer.from(sample.prefix, "base64") : Buffer.alloc(0);
        const preambleBuf = await buildTerminalHistoryPreamble(sessionId, session, sampleBuf);
        if (preambleBuf) {
          emitReplayPreamble(sessionId, preambleBuf);
        }
        const releaseJoin = trackJoinSocket(sessionId);
        let result;
        try {
          result = await daemonClient.joinSession(sessionId);
        } finally {
          releaseJoin();
        }
        // Apply client viewport dimensions only when they actually changed so cold-start rejoins at the
        // same phone width never send a spurious SIGWINCH redraw storm on top of the replayed scrollback.
        const sizeChanged = Number.isInteger(joinCols) && Number.isInteger(joinRows) &&
          joinCols >= RESPAWN_MIN_COLS && joinRows >= RESPAWN_MIN_ROWS &&
          (joinCols !== session.lastCols || joinRows !== session.lastRows);
        // Ack IMMEDIATELY after replay is emitted — never stall cold-start join behind disk transcript
        // freshness checks or delayed resize redraws.
        const ackSeq = currentSeq(sessionId);
        if (result.cwd && result.cwd !== session.cwd) { session.cwd = result.cwd; saveSessionMetadata(sessions); }
        callback({ success: result.success, name: session.name, cwd: result.cwd || session.cwd, total: result.total || 0, replaySize: result.replaySize || 0, seq: ackSeq, syncingExternal: false, error: result.error });
        if (sizeChanged) {
          daemonClient.resizeSession(sessionId, joinCols, joinRows);
          session.lastCols = joinCols;
          session.lastRows = joinRows;
          saveSessionMetadata(sessions);
        }
        setImmediate(async () => {
          try {
            // Immediately resume idle bare-shell agent PTYs (fixes all restored/GUI-first sessions
            // on both Mac and iOS clients without requiring an external transcript timestamp bump).
            const res = await ensureTerminalAgentRunning(sessionId, session, { sessions, io });
            if (!res?.launched) {
              await syncExternalConversationIfStale(sessionId, session);
            }
          } catch {}
        });
      } catch (e) {
        callback({ success: false, error: e.message });
      }
      return;
    }

    if (session.needsRestore && PERSISTENCE_MODE === "buffer") {
      try {
        const shell = getDefaultShell();
        const shellArgs = process.platform === "win32" ? [] : ["-l"];
        const cwd = getDefaultCwd(isCodespaces());
        const ptyProcess = pty.spawn(shell, shellArgs, { name: "xterm-256color", cols: 80, rows: 24, cwd, env: buildShellEnv(), useConpty: false });

        session.pty = ptyProcess;
        session.needsRestore = false;
        session.cwd = cwd;

        const saved = loadSessionBuffer(sessionId, PERSISTENCE_MODE);
        if (saved) session.buffer = [saved];

        attachPtyListeners(ptyProcess, sessionId, session, io, sessions);
        console.log(`✅ Restored PTY session: ${sessionId}`);
      } catch (error) {
        console.error("Failed to restore session:", error);
        return callback({ success: false, error: "Failed to restore session" });
      }
    }

    const rawTail = session.buffer?.length > 0
      ? sanitizeTerminalReplayBuffer(Buffer.from(takeBufferTail(session.buffer, JOIN_REPLAY_SIZE), "utf-8"))
      : Buffer.alloc(0);
    const preambleBuf = await buildTerminalHistoryPreamble(sessionId, session, rawTail);
    if (preambleBuf) {
      emitReplayPreamble(sessionId, preambleBuf);
    }
    if (rawTail.length > 0) {
      // enc:"bin" routes it through the send door's capability check like every
      // other output — a legacy peer gets b64 there instead of a raw Buffer.
      socket.emit("output", { sessionId, enc: "bin", data: rawTail });
    }
    // Return current live seq so client can resync lastSeq after reset+replay.
    callback({ success: true, name: session.name, cwd: session.cwd, seq: currentSeq(sessionId) });
    setImmediate(() => {
      ensureTerminalAgentRunning(sessionId, session, { sessions, io }).catch(() => {});
    });
  });

  // Handle client capability announcement (fragOut, fragCtl) and reply with server caps.
  socket.on("caps", (caps = {}) => {
    capsLogger.debug(`[caps] client announced: ${JSON.stringify(caps)}`);
    if (caps?.fragOut) socket.data.fragOut = true;
    if (caps?.fragCtl) socket.data.fragCtl = true;
    socket.emit("srvCaps", { env2: 1, fragCtl: 1 });
  });

  // Scroll-up history fetch: emit older prefix only to the requesting socket.
  socket.on("requestHistory", async ({ sessionId, have } = {}, callback) => {
    const session = sessions.get(sessionId);
    if (!session) return callback?.({ success: false, error: "Session not found" });
    if (!session.daemon || !daemonClient.isConnected()) return callback?.({ success: false, error: "History unavailable" });
    try {
      const result = await daemonClient.requestHistory(sessionId, have || 0);
      if (!result.success) return callback?.({ success: false, error: result.error });
      if (result.prefix) {
        let raw = sanitizeTerminalReplayBuffer(Buffer.from(result.prefix, "base64"));
        // When the client reaches the very oldest byte of the daemon buffer, keep the formatted
        // conversation transcript at the top if the daemon scrollback does not already contain it.
        if (!result.remaining || result.remaining <= 0) {
          const preambleBuf = await buildTerminalHistoryPreamble(sessionId, session, raw);
          if (preambleBuf) {
            raw = Buffer.concat([preambleBuf, raw]);
          }
        }
        // Slice into SCTP-safe fragments with part markers for clients supporting fragOut.
        if (socket.data?.fragOut) {
          const parts = Math.max(1, Math.ceil(raw.length / OUTPUT_SLICE_BYTES));
          for (let part = 0; part < parts; part++) {
            const piece = raw.subarray(part * OUTPUT_SLICE_BYTES, (part + 1) * OUTPUT_SLICE_BYTES);
            socket.emit("output", { sessionId, enc: "bin", isHistoryPrefix: true, part, parts, data: piece });
          }
        } else {
          socket.emit("output", { sessionId, enc: "b64", isHistoryPrefix: true, data: raw.toString("base64") });
        }
      }
      callback?.({ success: true, prefixLen: result.prefixLen || 0, total: result.total || 0, remaining: result.remaining || 0 });
    } catch (e) {
      callback?.({ success: false, error: e.message });
    }
  });

  // Scroll-up history fetch for the chat pane: the events older than the oldest seq
  // the client holds. Same one-socket-only contract as requestHistory above.
  socket.on("aiHistory", ({ sessionId, before, maxBytes } = {}, callback) => {
    try {
      const session = globalAiManager.getSession(sessionId);
      if (!session) return callback?.({ success: false, error: "Session not found" });
      const budget = Number.isFinite(maxBytes) && maxBytes > 0
        ? Math.min(Math.max(maxBytes, AI_REPLAY_BYTES), AI_HISTORY_MAX_BYTES)
        : AI_REPLAY_BYTES;
      const { events, hasMore } = aiHistoryChunk(session.history, before || 0, budget);
      callback?.({ success: true, events, hasMore });
    } catch (e) {
      callback?.({ success: false, error: e.message });
    }
  });

  // Peek live seq on visibility change to detect gaps without waiting for new output.
  socket.on("peekSeq", ({ sessionId } = {}, callback) => {
    callback?.({ seq: currentSeq(sessionId) });
  });

  // Gap recovery: emit missing chunk range without full reset+replay; miss falls back to rejoin.
  socket.on("requestGap", ({ sessionId, fromSeq, toSeq } = {}, callback) => {
    if (!Number.isFinite(fromSeq) || !Number.isFinite(toSeq)) return callback?.({ hit: false });
    const chunks = getGap(sessionId, fromSeq, toSeq);
    if (!chunks) return callback?.({ hit: false });
    for (const c of chunks) {
      socket.emit("output", { sessionId, fromSeq: c.fromSeq, seq: c.seq, enc: c.enc, data: c.data, gap: true });
    }
    callback?.({ hit: true, count: chunks.length });
  });

  socket.on("deleteSession", async (sessionId, callback) => {
    if (!sessions.has(sessionId)) return callback({ success: false, error: "Session not found" });
    const ok = await destroySession(sessionId);
    if (!ok) return callback({ success: false, error: "Could not close session" });
    broadcast(io, "sessionClosed", sessionId);
    callback({ success: true });
  });

  socket.on("renameSession", async (payload, callback) => {
    const { sessionId, name, skipConversationSync } = payload ?? {};
    const session = sessions.get(sessionId);
    if (!session) return callback({ success: false, error: "Session not found" });

    try {
      session.name = name;
      // The user named this terminal: its conversation's title stops driving it.
      session.autoNamed = false;
      // And the conversation takes the name too, into its own CLI's store where it can
      // (skipped when syncing an already-matching history title so we never inject `/rename` noise).
      if (!skipConversationSync) pushRenameToConversation(sessions, sessionId, name);
      broadcast(io, "session-renamed", { sessionId, name });
      saveSessionMetadata(sessions);
      callback({ success: true });
    } catch (error) {
      callback({ success: false, error: error.message });
    }
  });

  // Fast conversation history reader: returns tail (or cursor-paginated slice via `beforeIndex`) of on-disk AI
  // transcript (Claude, Codex, Antigravity, OpenCode, etc.) + real active model/effort, or bounded daemon PTY log.
  socket.on("getSessionTranscript", async ({ sessionId, maxItems, beforeIndex } = {}, callback) => {
    if (typeof callback !== "function") return;
    const session = sessions.get(sessionId);
    if (!session) return callback({ success: false, error: "Session not found" });
    try {
      const cwd = session.cwd || session.workspacePath || null;
      const limit = Number.isFinite(maxItems) && maxItems > 0 ? maxItems : TRANSCRIPT_DEFAULT_ITEMS;
      const cursor = Number.isInteger(beforeIndex) && beforeIndex >= 0 ? beforeIndex : null;
      const savedSel = getSessionModelSelection(sessionId);
      const liveAi = globalAiManager.getSession(sessionId);

      const surface = getSessionAgent(sessionId) || session.agent || "";
      const isUiMode = modeFromAgent(surface) === "ui";
      const handoff = loadProviderHandoff(sessionId);
      const selectedEngine = normalizeEngineId(savedSel?.engine || handoff?.activeEngine || surface) || null;

      const resolveModelAndEffort = (targetEng, diskConvId = null) => {
        const fromDisk = (targetEng && diskConvId) ? readLatestSessionModel(targetEng, cwd, diskConvId) : { model: null, effort: null };
        const selMatches = Boolean(savedSel && (!savedSel.engine || normalizeEngineId(savedSel.engine) === targetEng));
        const model = (selMatches ? savedSel?.model : null)
          || (liveAi && normalizeEngineId(liveAi.engine) === targetEng ? liveAi.model : null)
          || fromDisk.model
          || (targetEng && targetEng !== "antigravity" ? resolveDefaultModel(targetEng) : "")
          || null;
        const effort = (selMatches ? savedSel?.effort : null)
          || (liveAi && normalizeEngineId(liveAi.engine) === targetEng ? liveAi.effort : null)
          || fromDisk.effort
          || (targetEng ? resolveDefaultEffort(targetEng) : "")
          || null;
        return { model, effort };
      };

      const hadConvId = Boolean(session.conversationId);
      // 1. Resolve conversation for the currently selected engine first (never pairing another engine's UUID!).
      const conv = await resolveSessionConversation(sessionId, sessions, selectedEngine);
      if (!hadConvId && session.conversationId) {
        saveSessionMetadata(sessions);
      }
      const agentsUsed = getSessionAgentsUsed(sessionId, [
        session.agentsUsed,
        surface,
        selectedEngine,
        conv?.agent
      ]);
      if (conv && conv.id && conv.agent !== "tmux") {
        const convEngine = engineFromAgent(conv.agent) || conv.agent;
        const displayEngine = selectedEngine || convEngine;
        // Always recover the full transcript event stream (with mtime/size cache) so buildTranscriptItems
        // computes the exact totalCount + startIndex + truncated flag instead of prematurely clipping at 200 raw events.
        const rawEvents = recoverFromTranscript(convEngine, cwd, conv.id, null, { full: true, maxEvents: 40000 }) || [];
        const events = mergeUnifiedEvents(sessionId, convEngine, rawEvents);
        const { model, effort } = resolveModelAndEffort(displayEngine, displayEngine === convEngine ? conv.id : null);
        if (Array.isArray(events) && events.length > 0) {
          const { items, totalCount, startIndex, truncated } = buildTranscriptItems(events, limit, cursor);
          if (items.length > 0) {
            return callback({
              success: true,
              source: "transcript",
              agent: displayEngine,
              agentsUsed,
              model,
              effort,
              title: session.name,
              totalCount,
              startIndex,
              truncated,
              items
            });
          }
        }
      }

      // 2. If this session switched providers before the new provider has written its first turn to disk,
      // serve the archived cross-provider timeline (+ any live in-memory history) so the user never sees a blank chat!
      const liveForSelected = (liveAi && (!selectedEngine || normalizeEngineId(liveAi.engine) === selectedEngine))
        ? (liveAi.history || [])
        : [];
      let archivedOnly = mergeUnifiedEvents(sessionId, selectedEngine, liveForSelected);
      if (archivedOnly.length === 0 && liveAi?.history?.length) {
        archivedOnly = mergeUnifiedEvents(sessionId, normalizeEngineId(liveAi.engine), liveAi.history);
      }
      if (archivedOnly.length > 0) {
        const displayEngine = selectedEngine || normalizeEngineId(liveAi?.engine) || engineFromAgent(surface) || null;
        const { model, effort } = resolveModelAndEffort(displayEngine, null);
        const { items, totalCount, startIndex, truncated } = buildTranscriptItems(archivedOnly, limit, cursor);
        if (items.length > 0) {
          return callback({
            success: true,
            source: "transcript",
            agent: displayEngine || session.agent || null,
            agentsUsed,
            model,
            effort,
            title: session.name,
            totalCount,
            startIndex,
            truncated,
            items
          });
        }
      }

      // 3. Fallback for sessions switched across providers before archival or holding a persisted
      // `conversationId` / `providerConversations` entry from an earlier engine: locate the true
      // owning engine on disk and return its conversation under the newly selected provider!
      const anyConv = selectedEngine ? await resolveSessionConversation(sessionId, sessions, null) : null;
      const priorCandidates = [];
      if (anyConv?.id && anyConv.agent !== "tmux") {
        priorCandidates.push({ engine: engineFromAgent(anyConv.agent) || anyConv.agent, id: anyConv.id });
      }
      if (handoff?.providerConversations) {
        for (const [eng, cid] of Object.entries(handoff.providerConversations).reverse()) {
          if (cid && !priorCandidates.some((c) => c.engine === eng && c.id === cid)) {
            priorCandidates.push({ engine: eng, id: cid });
          }
        }
      }
      for (const cand of priorCandidates) {
        const priorRaw = recoverFromTranscript(cand.engine, cwd, cand.id, null, { full: true, maxEvents: 40000 }) || [];
        if (priorRaw.length === 0) continue;
        const merged = mergeUnifiedEvents(sessionId, cand.engine, priorRaw);
        const { items, totalCount, startIndex, truncated } = buildTranscriptItems(merged, limit, cursor);
        if (items.length === 0) continue;
        const displayEngine = selectedEngine || cand.engine;
        const { model, effort } = resolveModelAndEffort(displayEngine, displayEngine === cand.engine ? cand.id : null);
        return callback({
          success: true,
          source: "transcript",
          agent: displayEngine,
          agentsUsed: getSessionAgentsUsed(sessionId, [agentsUsed, cand.engine]),
          model,
          effort,
          title: session.name,
          totalCount,
          startIndex,
          truncated,
          items
        });
      }

      // 4. Structured Chat UI sessions (`*-ui`) NEVER dump raw PTY terminal scrollback (such as CLI
      // welcome banners or shell prompts) into the Chat timeline when 0 messages have been sent yet!
      if (isUiMode) {
        const displayEngine = selectedEngine || engineFromAgent(surface) || surface || null;
        const { model, effort } = resolveModelAndEffort(displayEngine, null);
        return callback({
          success: true,
          source: "transcript",
          agent: displayEngine,
          agentsUsed,
          model,
          effort,
          title: session.name,
          totalCount: 0,
          startIndex: 0,
          truncated: false,
          items: []
        });
      }

      // Fallback (terminal-mode sessions only): collect recent daemon PTY tail (capped to 4 chunks for sub-20ms sidebar switching).
      const engine = selectedEngine || engineFromAgent(surface) || null;
      const { model, effort } = resolveModelAndEffort(engine, null);

      let rawText = "";
      if (session.daemon && daemonClient.isConnected()) {
        const chunks = [];
        let have = 0;
        const maxChunks = limit > 600 ? TRANSCRIPT_PTY_MAX_CHUNKS : Math.min(TRANSCRIPT_PTY_MAX_CHUNKS, 4);
        for (let step = 0; step < maxChunks; step++) {
          const res = await daemonClient.requestHistory(sessionId, have);
          if (!res?.success || !res.prefix || !res.prefixLen) break;
          chunks.unshift(Buffer.from(res.prefix, "base64"));
          have += res.prefixLen;
          if (!res.remaining || res.remaining <= 0) break;
        }
        rawText = chunks.length ? Buffer.concat(chunks).toString("utf8") : "";
      } else if (session.buffer?.length) {
        rawText = session.buffer.join("");
      }

      const clean = stripTerminalAnsi(rawText);
      if (!clean) {
        return callback({ success: true, source: "pty", agent: session.agent || null, model, effort, title: session.name, totalCount: 0, truncated: false, items: [] });
      }
      const lines = clean.split("\n");
      const BLOCK_LINES = 80;
      const items = [];
      for (let i = 0; i < lines.length; i += BLOCK_LINES) {
        const block = lines.slice(i, i + BLOCK_LINES).join("\n");
        if (block.trim()) items.push({ role: "terminal", text: block });
      }
      // Cap total UTF-8 size from tail to stay well inside socket limits.
      const ptyMaxBytes = limit > 600 ? TRANSCRIPT_EXTENDED_MAX_BYTES : TRANSCRIPT_MAX_BYTES;
      let bytes = 0;
      const bounded = [];
      let truncated = false;
      for (let i = items.length - 1; i >= 0; i--) {
        const sz = Buffer.byteLength(items[i].text, "utf8") + 32;
        if (bounded.length > 0 && bytes + sz > ptyMaxBytes) { truncated = true; break; }
        bytes += sz;
        bounded.push(items[i]);
      }
      bounded.reverse();
      const ptyStartIndex = Math.max(0, items.length - bounded.length);
      callback({
        success: true,
        source: "pty",
        agent: session.agent || null,
        model,
        effort,
        title: session.name,
        totalCount: items.length,
        startIndex: ptyStartIndex,
        truncated: ptyStartIndex > 0,
        items: bounded
      });
    } catch (error) {
      callback({ success: false, error: error.message });
    }
  });

  // Per-session note (free-form text, persisted server-side, survives restarts)
  socket.on("getNote", ({ sessionId } = {}, callback) => {
    if (typeof callback !== "function") return;
    callback({ success: true, text: loadSessionNote(sessionId) });
  });

  socket.on("saveNote", ({ sessionId, text } = {}, callback) => {
    if (typeof callback !== "function") return;
    const ok = saveSessionNote(sessionId, text);
    callback({ success: ok });
  });
}
