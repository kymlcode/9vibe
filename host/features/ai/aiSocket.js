import { AI_SOCKET_EVENTS } from "./constants.js";
import { globalAiManager, destroyDetachedChat } from "./aiManager.js";
import { broadcast } from "../../transport/broadcast.js";
import { createLogger } from "../../lib/logger.js";
import { listSkills } from "./skills.js";
import { listMcpServers } from "./mcp.js";
import { searchRepoFiles } from "./files.js";
import {
  listModelOptions,
  listModelOptionsForAsync,
  normalizeAntigravityModelAndEffort,
  resolveDefaultModel,
  resolveDefaultEffort,
  readAiPreferences,
  readFavoriteModels,
  setFavoriteModel,
  setFavoriteModels,
  saveAiPreference,
  getSessionModelSelection,
  saveSessionModelSelection
} from "./models.js";
import { readLatestSessionModel, recoverFromTranscript } from "./transcript.js";
import { runEngineDoctor, CARRIED_CLI_SUBTYPES } from "./aiSession.js";
import { EVENT_TO_STATE, restatesOverGate } from "./aiStatus.js";
import { broadcastAiStatus, listSessionRoots, getTerminalSessions } from "../terminal/terminalSocket.js";
import { getConversation, getSessionAgent, setSessionAgent, setConversationId, getStatus, touchWorking, requestAutoName } from "../terminal/statusManager.js";
import { resolveSessionConversation, exitPtyForegroundIfRunning, findTranscriptOwnerEngine } from "../terminal/sessionMode.js";
import { engineFromAgent } from "../terminal/conversationModes.js";
import { SESSION_ID_RE } from "../terminal/agentCatalog.js";
import { saveSessionMetadata } from "../terminal/ptyHelper.js";
import * as daemonClient from "../terminal/ptyDaemonClient.js";
import {
  normalizeEngineId,
  hasConversationEvents,
  loadProviderHandoff,
  saveProviderHandoff,
  clearProviderHandoff,
  getSessionAgentsUsed,
  recordProviderConversation,
  getProviderConversation,
  clearProviderNativeThread,
  recordSelectionOnly,
  recordTurnStart,
  recordTurnComplete,
  planProviderHandoffForPrompt,
  ensureTurnHandoffPlan,
  isForeignProviderConversation,
  markHandoffDelivery,
  consumePendingHandoff,
  mergeUnifiedEvents,
  withInlineContext
} from "./providerHandoff.js";
import {
  PROVIDER_ENGINE_SET,
  getCachedProviders,
  getProviderHealth,
  checkProviderAvailabilitySync,
  refreshProviderHealth,
  onProviderHealthChange,
  reportProviderRuntimeAuthFailure
} from "./providerHealth.js";
import { isUnresumableThreadError } from "./proc/codexAppServer.js";
import { ackCollabMessage, drainMailboxForSession } from "./agentCollab.js";
import { bindCollabRuntime } from "../../api/collab.js";
import { replayWindow, eventsSince, aiHistoryChunk } from "./aiEventSlice.js";
import { AI_REPLAY_BYTES, AI_SINCE_MAX_BYTES, AI_HISTORY_MAX_BYTES, AI_ENGINES, AI_MODEL_CACHE_TTL_MS } from "./constants.js";
import { rewindSupport, unsupportedReason, resolveRewindTarget } from "./rewind.js";
import { listRewindPoints, rewindable, previewRewind, applyRewind } from "./opencodeRewind.js";
import * as claudeRewind from "./claudeRewind.js";
import * as codexRewind from "./codexRewind.js";
import {
  isGitRepository,
  captureGitCheckpoint,
  listGitCheckpoints,
  previewGitCheckpoint,
  restoreGitCheckpoint,
  restoreFilesFromHistory,
  clearGitCheckpoints
} from "./gitCheckpoint.js";

const logger = createLogger("ai");

// The terminal's live cwd beats the client's copy — a chat must land where its terminal stands.
function liveTerminalCwd(sessionId) {
  return listSessionRoots().find((s) => s.id === sessionId)?.cwd || null;
}

// CLI refusals phrased as "reload and try again", not protocol errors handed back.
const REWIND_REFUSALS = {
  stale_target: "That turn is no longer in this conversation. Reload the chat and try again.",
  unseen_later_turn: "This chat has turns newer than the one being rewound. Reload and try again."
};

const CONVERSATION_ONLY_NOTE = "No file changes to restore — this rewinds the conversation only.";

function normalizePromptMatch(text) {
  return String(text || "").trim().replace(/\s+/g, " ");
}

function pointMatchesExpectedText(point, expectedText) {
  const a = normalizePromptMatch(point?.text || point?.preview || "");
  const b = normalizePromptMatch(expectedText);
  if (!a || !b) return false;
  const len = Math.min(48, Math.min(a.length, b.length));
  return a.slice(0, len) === b.slice(0, len);
}

// Resolves a rewind target across messageId, reverse turn index, and prompt text matching so minor turn-count
// differences between client windows and CLI stores never fail with "That turn is no longer in this conversation".
function matchTargetPoint(points, { messageId, index, expectedText } = {}) {
  if (!Array.isArray(points) || points.length === 0) return { target: undefined, forwardIdx: -1 };
  if (messageId && !String(messageId).startsWith("disk-") && !String(messageId).startsWith("hist-")) {
    const exactIdx = points.findIndex((p) => (p.messageId || p.id) === messageId);
    if (exactIdx !== -1) {
      return { target: points[exactIdx].messageId || points[exactIdx].id, forwardIdx: exactIdx };
    }
  }
  const numIdx = (index !== null && index !== undefined && index !== "") ? Number(index) : NaN;
  const idxFromEnd = Number.isInteger(numIdx) ? (points.length - 1 - numIdx) : -1;

  if (expectedText && normalizePromptMatch(expectedText)) {
    if (idxFromEnd >= 0 && idxFromEnd < points.length && pointMatchesExpectedText(points[idxFromEnd], expectedText)) {
      return { target: points[idxFromEnd].messageId || points[idxFromEnd].id, forwardIdx: idxFromEnd };
    }
    const anchor = idxFromEnd >= 0 ? idxFromEnd : points.length - 1;
    let bestIdx = -1;
    let bestDist = Infinity;
    for (let i = 0; i < points.length; i++) {
      if (!pointMatchesExpectedText(points[i], expectedText)) continue;
      const dist = Math.abs(i - anchor);
      if (dist < bestDist) {
        bestDist = dist;
        bestIdx = i;
      }
    }
    if (bestIdx !== -1) {
      return { target: points[bestIdx].messageId || points[bestIdx].id, forwardIdx: bestIdx };
    }
  }

  if (idxFromEnd >= 0 && idxFromEnd < points.length) {
    return { target: points[idxFromEnd].messageId || points[idxFromEnd].id, forwardIdx: idxFromEnd };
  }
  if (Number.isInteger(numIdx) && numIdx >= points.length) {
    return { target: points[0].messageId || points[0].id, forwardIdx: 0 };
  }
  const fallback = resolveRewindTarget(points, index);
  const fIdx = fallback ? points.findIndex((p) => (p.messageId || p.id) === fallback) : -1;
  return { target: fallback, forwardIdx: fIdx };
}

async function restoreTurnFiles({ cwd, sessionId, forwardIdx, cpSet, inGitRepo, preRewindEvents }) {
  if (!cwd || forwardIdx < 0) return false;
  if (cpSet?.has(forwardIdx)) {
    const gr = await restoreGitCheckpoint(cwd, sessionId, forwardIdx);
    if (gr?.ok) return true;
  }
  if (inGitRepo && Array.isArray(preRewindEvents) && preRewindEvents.length > 0) {
    const hr = await restoreFilesFromHistory(cwd, preRewindEvents, forwardIdx);
    if (hr?.ok) return true;
  }
  return false;
}

// Universal history-based rewind fallback for engines without native CLI rewind RPCs (Antigravity, Pi, Devin, Hermes)
// and for compacted/legacy threads whose live CLI store no longer indexes an older turn.
async function rewindViaSessionHistory({
  cb, session, cwd, sessionId, engine, cliSessionId, support,
  action, messageId, index, expectedText, files = true, cpSet = new Set(), inGitRepo = false
}) {
  const canFiles = Boolean(support?.files || cpSet.size > 0 || inGitRepo);
  const effectiveSupport = { ...support, conversation: true, files: canFiles };
  const sourceEvents = session?.history?.some((e) => e.event === "user_message")
    ? session.history
    : ((cliSessionId && cwd) ? (recoverFromTranscript(engine, cwd, cliSessionId, null, { full: true }) || []) : []);
  const histPoints = sourceEvents
    .filter((ev) => ev?.event === "user_message" && ev.data?.text)
    .map((ev, i) => ({
      messageId: `hist-${i}`,
      text: String(ev.data.text).slice(0, 200),
      preview: String(ev.data.text).slice(0, 200),
      hasFileCheckpoint: canFiles
    }));

  if (histPoints.length === 0) {
    const emptyErr = (!session && !cliSessionId)
      ? `This conversation is not one ${engine} can rewind.`
      : "This conversation has no turn to rewind to yet.";
    return cb?.({ ok: false, error: emptyErr, support: effectiveSupport, points: [] });
  }

  if (action === "list") {
    return cb?.({
      ok: true,
      support: effectiveSupport,
      points: histPoints
    });
  }

  const { forwardIdx } = matchTargetPoint(histPoints, { messageId, index, expectedText });
  if (forwardIdx < 0) {
    return cb?.({
      ok: false,
      error: "That turn is no longer in this conversation. Reload the chat and try again.",
      support: effectiveSupport
    });
  }
  const resolvedForward = forwardIdx;

  if (action === "preview") {
    if (files && resolvedForward >= 0 && cpSet.has(resolvedForward) && cwd) {
      const gp = await previewGitCheckpoint(cwd, sessionId, resolvedForward);
      if (gp.ok) return cb?.({ ok: true, support: effectiveSupport, files: gp.files, filesUnknown: false });
    }
    return cb?.({ ok: true, support: effectiveSupport, files: [], filesUnknown: false, note: CONVERSATION_ONLY_NOTE });
  }

  if (action === "apply") {
    if (!session) {
      return cb?.({ ok: false, error: "This chat has no active session to rewind.", support: effectiveSupport });
    }
    if (session.isTurnRunning) {
      return cb?.({ ok: false, error: "Stop the running turn before rewinding.", support: effectiveSupport });
    }
    const preRewindEvents = [...sourceEvents];
    const fallbackPrefill = histPoints[resolvedForward]?.text || expectedText || "";
    let filesRestored = false;
    if (files) {
      filesRestored = await restoreTurnFiles({
        cwd,
        sessionId,
        forwardIdx: resolvedForward,
        cpSet,
        inGitRepo,
        preRewindEvents
      });
    }
    // Reset resumable id when rewinding to 0 on turn-per-CLI engines so the edited prompt starts fresh.
    if (resolvedForward === 0 && !rewindSupport(engine).conversation) {
      session.cliSessionId = null;
      if (session.adapter) {
        if ("activeConversationId" in session.adapter) session.adapter.activeConversationId = null;
        if ("_resumeId" in session.adapter) session.adapter._resumeId = null;
        if (session.adapter.metadata) session.adapter.metadata.sessionId = "";
      }
    }
    session.reloadFromStore?.(null, resolvedForward);
    session.turnStartedAt = 0;
    session.lastTurnMs = 0;
    return cb?.({
      ok: true,
      support: effectiveSupport,
      conversation: true,
      prefillText: fallbackPrefill,
      filesRestored,
      remainingTurns: resolvedForward,
      session: publicSession(session)
    });
  }
  return cb?.({ ok: false, error: `Unknown rewind action: ${action}`, support: effectiveSupport });
}

// Codex rewind is its own protocol: turns read from the live thread, optional Git/history checkpoint restores files.
async function rewindForCodex({
  cb, session, cwd, sessionId, cliSessionId, support, points,
  action, messageId, index, expectedText, files = true, cpSet = new Set(), inGitRepo = false
}) {
  const canFiles = Boolean(support.files || cpSet.size > 0 || inGitRepo);
  const effectiveSupport = { ...support, conversation: true, files: canFiles };
  if (action === "list") {
    const annotated = points.map((p, i) => ({ ...p, hasFileCheckpoint: canFiles }));
    return cb?.({
      ok: annotated.length > 0,
      support: effectiveSupport,
      points: annotated,
      ...(annotated.length > 0 ? {} : { error: "This conversation has no turn to rewind to yet." })
    });
  }
  const { target, forwardIdx } = matchTargetPoint(points, { messageId, index, expectedText });
  if (!target) {
    return rewindViaSessionHistory({
      cb, session, cwd: cwd || session?.cwd, sessionId: sessionId || session?.id,
      engine: "codex", cliSessionId: cliSessionId || session?.threadId,
      support: effectiveSupport, action, messageId, index, expectedText, files, cpSet, inGitRepo
    });
  }
  if (action === "preview") {
    const targetCwd = cwd || session?.cwd || liveTerminalCwd(session?.id);
    if (files && forwardIdx >= 0 && cpSet.has(forwardIdx) && targetCwd && (sessionId || session?.id)) {
      const gp = await previewGitCheckpoint(targetCwd, sessionId || session.id, forwardIdx);
      if (gp.ok) return cb?.({ ok: true, support: effectiveSupport, messageId: target, files: gp.files, filesUnknown: false });
    }
    if (!session) {
      return cb?.({ ok: true, support: effectiveSupport, messageId: target, files: [], filesUnknown: false, note: CONVERSATION_ONLY_NOTE });
    }
    const res = await codexRewind.previewRewind(session, target);
    return cb?.({ ok: res.ok, support: effectiveSupport, ...res });
  }
  if (action === "apply") {
    if (!session) {
      return cb?.({ ok: false, error: "This chat has no active CLI session to rewind.", support: effectiveSupport });
    }
    // A running turn is outside the history being cut; rewinding under it would strand it.
    if (session.isTurnRunning) {
      return cb?.({ ok: false, error: "Stop the running turn before rewinding.", support: effectiveSupport });
    }
    const preRewindEvents = [...(session.history || [])];
    const fallbackPrefill = points[forwardIdx]?.preview || points[forwardIdx]?.text || expectedText || "";
    const result = await codexRewind.applyRewind(session, target);
    if (!result.ok) {
      return rewindViaSessionHistory({
        cb, session, cwd: cwd || session.cwd, sessionId: sessionId || session.id,
        engine: "codex", cliSessionId: cliSessionId || session.threadId,
        support: effectiveSupport, action, messageId, index, expectedText, files, cpSet, inGitRepo
      });
    }
    let filesRestored = false;
    if (files && forwardIdx >= 0) {
      filesRestored = await restoreTurnFiles({
        cwd: cwd || session.cwd,
        sessionId: sessionId || session.id,
        forwardIdx,
        cpSet,
        inGitRepo,
        preRewindEvents
      });
    }
    // Rebuild + reset broadcast, or clients keep rendering the discarded turns.
    session.reloadFromStore?.(null, forwardIdx >= 0 ? forwardIdx : null);
    session.turnStartedAt = 0;
    session.lastTurnMs = 0;
    return cb?.({
      ok: true,
      support: effectiveSupport,
      ...result,
      prefillText: result.prefillText || fallbackPrefill,
      filesRestored,
      remainingTurns: forwardIdx >= 0 ? forwardIdx : null,
      session: publicSession(session)
    });
  }
  cb?.({ ok: false, error: `Unknown rewind action: ${action}`, support: effectiveSupport });
}

// What this rewind WOULD restore, asked of the CLI; rewind_files is inclusive of the target turn.
async function claudePreview(session, target, { files = true } = {}) {
  // Conversation-only rewind skips the checkpoint walk — the answer is never shown.
  if (!files) {
    return { ok: true, messageId: target, files: [], filesUnknown: false, note: CONVERSATION_ONLY_NOTE };
  }
  const res = await session.adapter?.rewindFiles?.(target, { dryRun: true });
  if (!res) return { ok: false, error: "The CLI did not answer.", messageId: target };
  // A failure must not read as "nothing changes" — the dialog would invite a press on nothing.
  if (res.error) return { ok: false, error: res.error, messageId: target };
  // canRewind:false means no checkpoint for the session at all, not "this rewind changes nothing".
  if (res.canRewind === false) {
    return {
      ok: true,
      messageId: target,
      files: [],
      filesUnknown: true,
      note: "Claude Code has no file checkpoint for this session, so only the conversation is rewound."
    };
  }
  const changed = (res.filesChanged || []).map((file) => ({ file }));
  return {
    ok: true,
    messageId: target,
    files: changed,
    filesUnknown: false,
    note: changed.length > 0
      ? "These files go back to how they were at this prompt, and any file written after it is deleted. Files changed by a shell command are not tracked and stay as they are."
      : "No file changes: nothing has been written since this prompt. The conversation is what gets rewound."
  };
}

// Control requests to the owning CLI: it cuts its own memory and files — no second writer.
async function claudeApply(session, targets, target, { files = true } = {}) {
  const adapter = session.adapter;
  if (!adapter?.rewindConversation) return { ok: false, error: "This chat has no CLI to rewind.", messageId: target };
  // lastSeen = newest turn the caller rendered; the CLI refuses cuts that would drop unseen turns.
  const lastSeen = targets[targets.length - 1]?.messageId || target;
  // CUT first so a refusal costs nothing — files-first could leave a half-rewound state.
  const cut = await adapter.rewindConversation(target, lastSeen);
  if (!cut?.rewound) {
    // Log the refusal — rejected and never-ran look identical on screen otherwise.
    logger.debug(`[ai] rewind refused: target=${target} lastSeen=${lastSeen} reason=${cut?.reason || "-"} error=${cut?.error || "-"}`);
    return {
      ok: false,
      messageId: target,
      error: REWIND_REFUSALS[cut?.reason] || cut?.error || "The CLI did not rewind this conversation."
    };
  }
  // A file failure after the cut is reported as-is — ok:false would make clients revert dropped turns.
  if (files) {
    const done = await adapter.rewindFiles(target);
    if (done?.error) {
      logger.warn(`[ai] rewind: conversation cut, files not restored: ${done.error}`);
      return { ok: true, messageId: target, filesUnknown: true, prefillText: cut.prefillText || "", conversation: true, leaf: cut.precedingAssistantUuid || null };
    }
  }
  // The CLI's copy of the turn that went, for callers with no text of their own (the rewind modal).
  return { ok: true, messageId: target, prefillText: cut.prefillText || "", conversation: true, leaf: cut.precedingAssistantUuid || null };
}
const broadcastManagers = new WeakSet();
let providerHealthBroadcastUnsub = null;
// Session ids whose create/materialization is in flight — concurrent callers await it rather than race.
const creating = new Map();
// Active dispatch & collab message metadata per session (for completion recording, fencing, and mailbox drain).
const activeDispatchBySession = new Map();
const activeCollabBySession = new Map();
const AUTH_ERROR_RE = /not authenticated|auth login|invalid api key|unauthorized|\b401\b|please log in|authentication failed|login required/i;

// Running sub-agents and background tasks, as raw harness records. A task spawns and
// dies mid-turn, when no status transition fires, so the sidebar list hears it here —
// the client folds them with its own reader (web lib/harnessTasks).
function broadcastSessionTasks(io, sessionId, session) {
  const records = session?.taskRecords?.() || [];
  broadcast(io, "sessionTasks", { sessionId, records });
}

function tasksSnapshot(manager) {
  const out = {};
  for (const s of manager.sessions.values()) {
    const records = s.taskRecords?.() || [];
    if (records.length) out[s.id] = records;
  }
  return out;
}

// A chat session has no PTY feeding statusManager — this mirror is its only state writer.
function mirrorAiStatus(manager, sessionId, event, data, engine) {
  // Every event (replays included) is a sign of life — without this the reaper blanks a running turn.
  touchWorking(sessionId);
  // Replayed events carry old endings — mirrored they repaint a live turn as finished on every F5.
  if (data?.replay) return;
  const state = EVENT_TO_STATE[event];
  if (!state) return;
  const gateHeld = manager.getSession(sessionId)?.pendingPermission?.();
  if (restatesOverGate(event, getStatus(sessionId)?.state, gateHeld)) return;
  broadcastAiStatus?.(sessionId, state, engine, data);
}

// Ack order: rebuild from the CLI transcript first, then metadata into the surviving log — reversed, F5 loses restored turns or the catalog.
async function doorSession(session, engine = session.engine) {
  if (session._skipInitialDoorRefresh) {
    session._skipInitialDoorRefresh = false;
  } else {
    session.refreshFromStore();
  }
  return { ...await emitConnectMetadata(session, engine), session: publicSession(session) };
}

function numberUnifiedEvents(events) {
  if (!Array.isArray(events) || events.length === 0) return [];
  return events.map((ev, idx) => (ev && typeof ev.seq === "number" ? ev : { ...ev, seq: idx + 1 }));
}

// Replay window plus state a client cannot rebuild from it; only valid after doorSession's rebuild.
export function publicSession(session) {
  const { events, hasMore, fromSeq } = replayWindow(session.history, AI_REPLAY_BYTES);
  const term = getTerminalSessions?.()?.get?.(session.id);
  const agentsUsed = getSessionAgentsUsed(session.id, [term?.agentsUsed, session.engine]);
  return {
    engine: session.engine,
    agentsUsed,
    events,
    hasMore,
    fromSeq,
    isTurnRunning: session.isTurnRunning,
    asleep: Boolean(session.asleep),
    // Host-clock durations, so a mid-turn join counts from the real start, not its own join.
    elapsedMs: session.turnState().elapsedMs,
    lastTurnMs: session.lastTurnMs || null,
    // Highest seq, NOT length — the log sheds its head past AI_MAX_EVENTS.
    seq: session.history.at(-1)?.seq ?? 0,
    // Which log generation those seqs belong to — a client's watermark is only valid within it.
    epoch: session.logEpoch ?? null,
    permissionMode: session.permissionMode,
    // Outside the window: a task announced early in a long turn falls outside a 32KB tail.
    taskRecords: session.taskRecords(),
    // Outside the window — the tail cannot be trusted to carry the held gate.
    activePermission: session.pendingPermission?.() || null,
    model: session.model,
    // Empty means the CLI's config decides; only a user pick overrides.
    effort: session.effort || "",
    // The log holds events, not running totals — the status bar reads the adapter's counters.
    stats: session.adapter?.stats || null,
    queue: session.getQueue ? session.getQueue() : []
  };
}

// Two engines answer a catalog read by spawning a CLI — cache it across connects (non-blocking async).
const modelCache = new Map();

async function cachedModelOptionsFor(engine, { ttlMs = AI_MODEL_CACHE_TTL_MS, force = false } = {}) {
  // `claude` takes seconds to start. The health monitor asks it; a conversation that opens reads what it said last.
  if (engine === AI_ENGINES.CLAUDE && !force) return listModelOptions();
  const hit = modelCache.get(engine);
  const now = Date.now();
  if (hit && now - hit.at < ttlMs) return hit.options;
  const options = (await listModelOptionsForAsync(engine)) || [];
  if (options.length > 0 || !hit) {
    modelCache.set(engine, { at: now, options });
  }
  return options;
}

// Non-blocking default model lookup — avoids spawning `agy models` synchronously on the event loop.
function defaultModelFor(engine, cachedOptions = null) {
  const pref = readAiPreferences()?.[engine]?.model;
  if (typeof pref === "string" && pref.trim()) return pref.split("\t")[0].trim();
  if (engine === "antigravity") {
    const opts = Array.isArray(cachedOptions) ? cachedOptions : modelCache.get("antigravity")?.options;
    return opts?.[0]?.id || "";
  }
  return resolveDefaultModel(engine) || (Array.isArray(cachedOptions) ? cachedOptions[0]?.id || "" : "");
}

// Display only: forcing it into argv would override a project-level setting.
function defaultEffortFor(engine) {
  return resolveDefaultEffort(engine) || (engine === "codex" ? "xhigh" : "");
}

// Sent on every create, live sessions too — the replay log carries no modelOptions.
async function emitConnectMetadata(session, engine) {
  const skills = listSkills(engine, session.cwd);
  const mcpServers = listMcpServers(engine, session.cwd);
  // Live '/' menu feed the adapter already fetched (opencode, omp).
  const commands = session.adapter?.metadata?.commands;
  const modelOptions = await cachedModelOptionsFor(engine);
  const savedSelRaw = getSessionModelSelection(session.id);
  const savedSel = savedSelRaw && (!savedSelRaw.engine || savedSelRaw.engine === engine) ? savedSelRaw : null;
  // Kept on the session so a Clear can re-seed the log with the same metadata
  session.skills = skills;
  const knownConvId = session.cliSessionId || session.threadId || "";
  if (knownConvId) {
    mirrorAiConversation(session.id, "init", { sessionId: knownConvId }, engine);
  }
  const agentsUsed = getSessionAgentsUsed(session.id);
  // Append init once; broadcast every connect so joiners still see current metadata.
  session.emitNormalized("init", {
    engine,
    agentsUsed,
    skills,
    mcpServers,
    ...(commands?.length ? { commands } : {}),
    ...(knownConvId ? { sessionId: knownConvId, threadId: knownConvId } : {}),
    modelOptions,
    model: session.model || savedSel?.model || defaultModelFor(engine, modelOptions),
    // The session's pick wins; else the CLI's config is what the composer must show.
    effort: session.effort || savedSel?.effort || defaultEffortFor(engine)
  }, !session.hasRecordedInit());
  return { skills, mcpServers, modelOptions, agentsUsed };
}

// init is the only place a chat session's conversation id surfaces; persist the terminal's agent, not the engine's.
function mirrorAiConversation(sessionId, event, data, engine) {
  if (event !== "init" || !engine) return;
  const convId = data?.sessionId || data?.threadId;
  if (!convId || !SESSION_ID_RE.test(convId)) return;
  // Store as uncommitted until a real turn runs so an empty Codex `thread/start` ID
  // (which has no rollout file on disk yet) never poisons later `thread/resume` calls.
  recordProviderConversation(sessionId, engine, convId, { committed: false });
  // If the user already lazily switched this session to another provider, never let
  // an idle warm session overwrite `statusManager` / `sessions.json` back to the old engine!
  const selectedEngine = normalizeEngineId(getSessionModelSelection(sessionId)?.engine);
  if (selectedEngine && selectedEngine !== normalizeEngineId(engine)) return;
  const currentAgent = getSessionAgent(sessionId);
  const currentEngine = normalizeEngineId(currentAgent);
  const targetAgent = currentEngine === normalizeEngineId(engine) && currentAgent ? currentAgent : `${engine}-ui`;
  setConversationId(sessionId, targetAgent, convId, "hook");
}

// Only `thread/name/updated` signals a CLI-side rename; the transcript scan cannot see it.
function mirrorThreadName(sessionId, event, data) {
  if (event !== "init" || !data?.threadName) return;
  requestAutoName(sessionId);
}

/**
 * Materialize (swap or spawn) the backing AiSession for `targetEngine` right before
 * prompt dispatch (lazy switching) or when explicitly requested (`eager: true`).
 *
 * Implements T3 Code's ProviderSessionManager + ProviderTurnStartService + CodexAdapterV2:
 *  - Snapshots outgoing turns into the dual-layer AppThread/ProviderThread ledger.
 *  - Plans delta handoff (`delta_since_target_last_seen`) when returning to a committed
 *    native thread, or `full_thread_summary` for fresh/uncertain/fallback starts.
 *  - Awaits outgoing process teardown cleanly before spawning the replacement.
 *  - Recovers transparently from `no rollout found` / missing-thread / resume-timeout /
 *    external `active writer` locks by clearing the dead native ID, upgrading handoff
 *    to `full_thread_summary`, and spawning fresh (`forceFresh: true`).
 */
async function materializeTargetSession({
  manager,
  io,
  sessionId,
  targetEngine,
  model = "",
  effort = "",
  cwd = null,
  mock = false
}) {
  const recvAt = Date.now();
  if (creating.has(sessionId)) {
    await creating.get(sessionId).done.catch(() => {});
  }
  const existing = manager.getSession(sessionId);
  if (existing?.isTurnRunning) {
    throw new Error("Stop the current turn before switching providers.");
  }

  const terminalSessions = getTerminalSessions?.();
  const term = terminalSessions?.get?.(sessionId) || null;
  const resolvedCwd = liveTerminalCwd(sessionId) || existing?.cwd || cwd || term?.cwd || process.cwd();
  const cleanModel = typeof model === "string" ? model.split("\t")[0].trim() : "";
  const cleanEffort = typeof effort === "string" ? effort.trim() : "";
  const providerSnap = getProviderHealth(targetEngine);
  const cachedOptions = providerSnap?.modelOptions?.length
    ? providerSnap.modelOptions
    : (modelCache.get(targetEngine)?.options || []);
  const effectiveModel = cleanModel || defaultModelFor(targetEngine, cachedOptions);
  const effectiveEffort = cleanEffort || defaultEffortFor(targetEngine);

  // Same live engine: in-place option update, zero process restart.
  if (existing && existing.engine === targetEngine) {
    const needsModel = Boolean(effectiveModel && existing.model !== effectiveModel);
    const needsEffort = Boolean(effectiveEffort && existing.effort !== effectiveEffort);
    if (needsModel || needsEffort) {
      existing.setOptions({
        ...(needsModel ? { model: effectiveModel } : {}),
        ...(needsEffort ? { effort: effectiveEffort } : {})
      });
    }
    const agentsUsed = getSessionAgentsUsed(sessionId);
    if (term) {
      term.agentsUsed = agentsUsed;
      saveSessionMetadata(terminalSessions);
    }
    const handoffState = loadProviderHandoff(sessionId);
    const hasPendingHandoff = Boolean(handoffState?.pendingHandoff && !handoffState.pendingHandoff.delivered);
    return {
      session: existing,
      switched: false,
      agentsUsed,
      hasPendingHandoff,
      effectiveModel: existing.model || effectiveModel,
      effectiveEffort: existing.effort || effectiveEffort
    };
  }

  const fromEngine = normalizeEngineId(existing?.engine || getSessionAgent(sessionId) || term?.agent) || "";
  const prevHandoff = loadProviderHandoff(sessionId);
  const existingMatchesFrom = Boolean(existing && normalizeEngineId(existing.engine) === fromEngine);
  const prevConv = (existingMatchesFrom && (existing.cliSessionId || existing.threadId))
    ? { agent: fromEngine, id: existing.cliSessionId || existing.threadId }
    : (fromEngine ? await resolveSessionConversation(sessionId, terminalSessions, fromEngine, resolvedCwd) : null);
  const prevConvEngine = engineFromAgent(prevConv?.agent) || normalizeEngineId(prevConv?.agent);
  const fromConversationId = (prevConv?.id && (!fromEngine || !prevConvEngine || prevConvEngine === fromEngine) ? prevConv.id : null)
    || (fromEngine ? getProviderConversation(sessionId, fromEngine) : null)
    || null;
  const fromModel = existing?.model || getSessionModelSelection(sessionId)?.model || "";
  let fromEvents = hasConversationEvents(existing?.history) ? existing.history : [];
  if (fromEvents.length === 0 && fromEngine && fromConversationId) {
    fromEvents = recoverFromTranscript(fromEngine, resolvedCwd, fromConversationId, null, { full: true }) || [];
  }

  let plan = planProviderHandoffForPrompt(sessionId, {
    fromEngine,
    fromModel,
    fromConversationId,
    fromEvents,
    toEngine: targetEngine,
    toModel: effectiveModel,
    cwd: resolvedCwd
  });

  // Tear down previous provider process + foreground PTY TUI cleanly before spawning replacement.
  if (existing) {
    try {
      if (typeof manager.destroySessionAsync === "function") {
        await manager.destroySessionAsync(sessionId);
      } else {
        manager.destroySession(sessionId);
      }
    } catch {}
  }
  if (!mock && daemonClient.isConnected()) {
    await daemonClient.procStop(sessionId).catch(() => {});
    // Clear previous provider's daemon KV cache so a stale cross-engine conversation ID
    // can never be resurrected by `_restoreFromDaemonKv` when spawning the new provider!
    await daemonClient.kvSet(`ai:${sessionId}`, null).catch(() => {});
  }
  if (!mock && term) {
    await exitPtyForegroundIfRunning(sessionId, term, 1800).catch(() => {});
  }

  const baseSpawnOptions = {
    ...(effectiveModel ? { model: effectiveModel, defaultModel: effectiveModel } : {}),
    ...(effectiveEffort ? { effort: effectiveEffort, defaultEffort: effectiveEffort } : {}),
    mock
  };
  let activeResumeId = plan.resumeConversationId || null;
  if (activeResumeId) {
    const owner = findTranscriptOwnerEngine(resolvedCwd, activeResumeId, targetEngine);
    if ((owner && owner !== targetEngine) || isForeignProviderConversation(sessionId, targetEngine, activeResumeId)) {
      logger.warn(`[ai] materializeTargetSession: rejecting foreign native id ${activeResumeId} (owner=${owner || "other"}) for ${targetEngine}`);
      clearProviderNativeThread(sessionId, targetEngine);
      activeResumeId = null;
      plan = planProviderHandoffForPrompt(sessionId, {
        fromEngine,
        fromModel,
        fromConversationId: null,
        fromEvents: [],
        toEngine: targetEngine,
        toModel: effectiveModel,
        cwd: resolvedCwd,
        forceFullSummary: true
      });
    }
  }

  let releaseCreate;
  const createDone = new Promise((r) => { releaseCreate = r; });
  const createEntry = { session: null, done: createDone };
  creating.set(sessionId, createEntry);

  const spawnAndReady = async (opts) => {
    const sess = manager.createSession(sessionId, targetEngine, resolvedCwd, opts);
    sess._skipInitialDoorRefresh = true;
    createEntry.session = sess;
    try {
      await sess.ready;
      return sess;
    } catch (err) {
      try {
        if (typeof manager.destroySessionAsync === "function") {
          await manager.destroySessionAsync(sessionId);
        } else {
          manager.destroySession(sessionId);
        }
      } catch {}
      if (!mock && daemonClient.isConnected()) {
        await daemonClient.procStop(sessionId).catch(() => {});
      }
      throw err;
    }
  };

  const upgradeToFullSummaryAndSpawnFresh = async (reason) => {
    logger.warn(`[ai] materializeTargetSession: ${sessionId} (${targetEngine}) falling back to fresh thread (${reason})`);
    clearProviderNativeThread(sessionId, targetEngine);
    plan = planProviderHandoffForPrompt(sessionId, {
      fromEngine,
      fromModel,
      fromConversationId: null,
      fromEvents: [],
      toEngine: targetEngine,
      toModel: effectiveModel,
      cwd: resolvedCwd,
      forceFullSummary: true
    });
    activeResumeId = null;
    return await spawnAndReady({ ...baseSpawnOptions, cliSessionId: null, forceFresh: true });
  };

  let nextSession;
  try {
    try {
      nextSession = await spawnAndReady({
        ...baseSpawnOptions,
        ...(activeResumeId ? { cliSessionId: activeResumeId } : { cliSessionId: null, forceFresh: true })
      });
    } catch (firstErr) {
      const firstMsg = String(firstErr?.message || "");
      if (activeResumeId && (isUnresumableThreadError(firstErr) || /thread\/resume timed out|timed out/i.test(firstMsg))) {
        nextSession = await upgradeToFullSummaryAndSpawnFresh(firstMsg);
      } else if (/active writer/i.test(firstMsg)) {
        logger.warn(`[ai] materializeTargetSession lock contention on ${sessionId} (${targetEngine}), waiting for writer release...`);
        if (!mock && term) {
          await exitPtyForegroundIfRunning(sessionId, term, 1800).catch(() => {});
        }
        await new Promise((r) => setTimeout(r, 900));
        try {
          nextSession = await spawnAndReady({
            ...baseSpawnOptions,
            ...(activeResumeId ? { cliSessionId: activeResumeId } : { cliSessionId: null, forceFresh: true })
          });
        } catch (secondErr) {
          const secondMsg = String(secondErr?.message || "");
          if (activeResumeId && (/active writer/i.test(secondMsg) || isUnresumableThreadError(secondErr) || /timed out/i.test(secondMsg))) {
            nextSession = await upgradeToFullSummaryAndSpawnFresh(secondMsg);
          } else {
            throw secondErr;
          }
        }
      } else {
        throw firstErr;
      }
    }

    // If CodexAdapter fell back in-process from `thread/resume` -> `thread/start`, upgrade delta -> full summary!
    if (nextSession?.adapter?.resumeFallbackUsed) {
      clearProviderNativeThread(sessionId, targetEngine);
      plan = planProviderHandoffForPrompt(sessionId, {
        fromEngine,
        fromModel,
        fromConversationId: null,
        fromEvents: [],
        toEngine: targetEngine,
        toModel: effectiveModel,
        cwd: resolvedCwd,
        forceFullSummary: true
      });
    }

    nextSession.seedUnifiedHistory?.({
      fromEngine,
      toEngine: targetEngine,
      model: effectiveModel,
      emitSwitchNotice: Boolean(fromEngine && fromEngine !== targetEngine)
    });
  } catch (spawnErr) {
    if (prevHandoff) saveProviderHandoff(sessionId, prevHandoff);
    else clearProviderHandoff(sessionId);
    throw spawnErr;
  } finally {
    creating.delete(sessionId);
    releaseCreate();
  }

  const targetAgentId = `${targetEngine}-ui`;
  setSessionAgent(sessionId, targetAgentId);
  const effectiveConvId = nextSession.cliSessionId || nextSession.threadId || activeResumeId || null;
  if (effectiveConvId) {
    setConversationId(sessionId, targetAgentId, effectiveConvId, "resume");
  }
  if (term) {
    term.agent = targetAgentId;
    term.agentsUsed = plan.agentsUsed;
    if (effectiveConvId) {
      term.conversationId = effectiveConvId;
      term.conversationEngine = targetEngine;
    }
    saveSessionMetadata(terminalSessions);
  }
  saveSessionModelSelection(sessionId, {
    engine: targetEngine,
    ...(effectiveModel ? { model: effectiveModel } : {}),
    ...(effectiveEffort ? { effort: effectiveEffort } : {})
  });
  if (effectiveModel || effectiveEffort) {
    saveAiPreference(targetEngine, {
      ...(effectiveModel ? { model: effectiveModel } : {}),
      ...(effectiveEffort ? { effort: effectiveEffort } : {})
    });
  }

  logger.info(`[ai] materializeTargetSession: ${sessionId} ${fromEngine || "none"} → ${targetEngine} (model=${effectiveModel || "default"}, strategy=${plan.strategy}, handoff=${plan.hasPendingHandoff}, ${Date.now() - recvAt}ms)`);
  if (io) {
    broadcast(io, "sessionAgentChanged", {
      sessionId,
      agent: targetAgentId,
      engine: targetEngine,
      agentsUsed: plan.agentsUsed,
      model: nextSession.model || effectiveModel,
      effort: nextSession.effort || effectiveEffort
    });
  }

  return {
    session: nextSession,
    switched: true,
    agentsUsed: plan.agentsUsed,
    hasPendingHandoff: plan.hasPendingHandoff,
    strategy: plan.strategy,
    effectiveModel: nextSession.model || effectiveModel,
    effectiveEffort: nextSession.effort || effectiveEffort
  };
}

/**
 * Unified prompt dispatcher used by both `ai:prompt` and peer-to-peer `agentCollab`
 * mailbox drains. Performs lazy cross-provider materialization, real-time availability
 * gating, 2-phase delta/full context handoff delivery, and canonical turn recording.
 */
async function dispatchSessionPrompt({
  manager,
  io,
  sessionId,
  message,
  cwd = null,
  attachments = null,
  engine = null,
  model = "",
  effort = "",
  dispatchId = null,
  collabMessageId = null,
  mock = false
}) {
  const trimmedMessage = String(message || "").trim();
  if (creating.has(sessionId)) {
    await creating.get(sessionId).done.catch(() => {});
  }

  let session = manager.getSession(sessionId);
  const effectiveMock = Boolean(mock || session?.options?.mock);
  const savedSel = getSessionModelSelection(sessionId);
  const ledger = loadProviderHandoff(sessionId);
  const desiredEngine = normalizeEngineId(engine)
    || normalizeEngineId(savedSel?.engine)
    || normalizeEngineId(ledger?.activeEngine)
    || normalizeEngineId(session?.engine)
    || normalizeEngineId(getSessionAgent(sessionId))
    || AI_ENGINES.CLAUDE;
  const desiredModel = (typeof model === "string" && model.trim() ? model.split("\t")[0].trim() : "")
    || (savedSel?.engine === desiredEngine ? savedSel.model : "")
    || (ledger?.activeEngine === desiredEngine ? ledger.selectedModel : "")
    || "";
  const desiredEffort = (typeof effort === "string" && effort.trim() ? effort.trim() : "")
    || (savedSel?.engine === desiredEngine ? savedSel.effort : "")
    || (ledger?.activeEngine === desiredEngine ? ledger.selectedEffort : "")
    || "";

  // Real-time availability gate before materializing or sending (skip for /clear and mock tests).
  if (!effectiveMock && trimmedMessage !== "/clear") {
    const avail = checkProviderAvailabilitySync(desiredEngine);
    if (!avail.available) {
      throw new Error(avail.message || `${desiredEngine} is currently unavailable.`);
    }
  }

  // Lazy cross-provider materialization: only swap/spawn when the user actually dispatches a turn!
  const needsMaterialize = !session || (session.engine !== desiredEngine && trimmedMessage !== "/clear");
  if (needsMaterialize) {
    const mat = await materializeTargetSession({
      manager,
      io,
      sessionId,
      targetEngine: desiredEngine,
      model: desiredModel,
      effort: desiredEffort,
      cwd,
      mock: effectiveMock
    });
    session = mat.session;
  } else if (session && trimmedMessage !== "/clear" && !session.isTurnRunning) {
    const optPatch = {};
    if (desiredModel && session.model !== desiredModel) optPatch.model = desiredModel;
    if (desiredEffort && session.effort !== desiredEffort) optPatch.effort = desiredEffort;
    if (Object.keys(optPatch).length > 0) {
      session.setOptions(optPatch);
    }
  }

  if (!session) throw new Error(`AI session unavailable: ${sessionId}`);
  await session.ensureProcAlive?.();
  if (session.ready) await session.ready;

  logger.info(`[ai] prompt: ${sessionId} (engine: ${session.engine}): ${message?.slice(0, 60)}`);
  if (trimmedMessage === "/clear") {
    if (session.isTurnRunning) session.stop();
    clearGitCheckpoints(session.cwd, sessionId).catch(() => {});
  } else if (!session.isTurnRunning && session.cwd) {
    const turnIndex = (session.history || []).filter((e) => e.event === "user_message").length;
    captureGitCheckpoint(session.cwd, sessionId, turnIndex).catch(() => null);
  }

  const prevAgentsUsed = getSessionAgentsUsed(sessionId);
  const turnDispatchId = dispatchId || `disp-${Date.now()}-${Math.random().toString(36).slice(2, 8)}`;

  let wirePrompt = null;
  let handoffPending = false;
  if (trimmedMessage !== "/clear" && !trimmedMessage.startsWith("/") && !session.isTurnRunning) {
    // Port of T3 Code `ProviderTurnStartService`: ALWAYS evaluate turn-start handoff against
    // the canonical AppThread ledger (regardless of whether `ai:create` or `materializeTargetSession`
    // created the session!) so cross-provider context is NEVER skipped.
    ensureTurnHandoffPlan(sessionId, {
      targetEngine: session.engine,
      targetModel: session.model || desiredModel,
      nativeThreadId: session.cliSessionId || session.threadId || null,
      cwd: session.cwd,
      liveEvents: session.history
    });
    const handoff = consumePendingHandoff(sessionId, session.engine, {
      twoPhase: true,
      dispatchId: turnDispatchId
    });
    if (handoff) {
      handoffPending = true;
      wirePrompt = withInlineContext(handoff, message);
      logger.info(`[ai] prompt: injecting cross-provider context handoff (${handoff.length} chars) into ${session.engine} for ${sessionId}`);
    }
  }

  // If a turn-per-CLI adapter (e.g. Antigravity `agy --conversation <id>`) rejects a stale/deleted
  // conversation ID mid-turn, invalidate it, rebuild full-thread handoff, and retry fresh seamlessly!
  if (session.adapter && "onConversationNotFound" in session.adapter) {
    session.adapter.onConversationNotFound = (staleId) => {
      logger.warn(`[ai] prompt: ${session.engine} rejected conversation "${staleId}" on ${sessionId}; upgrading to fresh conversation with full handoff`);
      clearProviderNativeThread(sessionId, session.engine);
      if (session.engine === AI_ENGINES.CODEX) session.threadId = null;
      else session.cliSessionId = null;
      const rebuilt = ensureTurnHandoffPlan(sessionId, {
        targetEngine: session.engine,
        targetModel: session.model || desiredModel,
        nativeThreadId: null,
        cwd: session.cwd,
        liveEvents: session.history,
        forceFullSummary: true
      });
      const freshSummary = rebuilt?.hasPendingHandoff
        ? consumePendingHandoff(sessionId, session.engine, { twoPhase: true, dispatchId: turnDispatchId })
        : null;
      if (freshSummary) {
        markHandoffDelivery(sessionId, { status: "inline", nativeThreadId: null, dispatchId: turnDispatchId });
        return withInlineContext(freshSummary, message);
      }
      return message;
    };
  }

  if (trimmedMessage !== "/clear" && !session.isTurnRunning) {
    activeDispatchBySession.set(sessionId, turnDispatchId);
    if (collabMessageId) {
      activeCollabBySession.set(sessionId, { collabMessageId, dispatchId: turnDispatchId });
    }
    recordTurnStart(sessionId, {
      engine: session.engine,
      model: session.model || desiredModel,
      userText: message,
      nativeThreadId: session.cliSessionId || session.threadId || null,
      dispatchId: turnDispatchId
    });
    const nextAgentsUsed = getSessionAgentsUsed(sessionId);
    const terminalSessions = getTerminalSessions?.();
    const term = terminalSessions?.get?.(sessionId) || null;
    const agentsChanged = JSON.stringify(prevAgentsUsed) !== JSON.stringify(nextAgentsUsed);
    if (term && (agentsChanged || JSON.stringify(term.agentsUsed || []) !== JSON.stringify(nextAgentsUsed))) {
      term.agentsUsed = nextAgentsUsed;
      saveSessionMetadata(terminalSessions);
    }
    if (io && agentsChanged) {
      broadcast(io, "sessionAgentChanged", {
        sessionId,
        agent: getSessionAgent(sessionId) || `${session.engine}-ui`,
        engine: session.engine,
        agentsUsed: nextAgentsUsed,
        model: session.model || desiredModel,
        effort: session.effort || desiredEffort
      });
    }
  }

  let res;
  try {
    res = session.sendPrompt(message, attachments, wirePrompt ? { wirePrompt } : undefined);
  } catch (err) {
    if (handoffPending) {
      markHandoffDelivery(sessionId, { status: "ready", dispatchId: null });
    }
    activeDispatchBySession.delete(sessionId);
    activeCollabBySession.delete(sessionId);
    throw err;
  }

  if (handoffPending) {
    // Only transition `pending -> inline` if the turn is still in flight; if `sendPrompt`
    // already finished or failed synchronously, `recordTurnComplete` already finalized
    // (`delivered`) or re-armed (`ready`) `pendingHandoff` and must not be clobbered.
    const latestPending = loadProviderHandoff(sessionId)?.pendingHandoff;
    if (latestPending?.delivery?.status === "pending" && latestPending?.delivery?.dispatchId === turnDispatchId) {
      markHandoffDelivery(sessionId, {
        status: "inline",
        nativeThreadId: session.cliSessionId || session.threadId || null,
        dispatchId: turnDispatchId
      });
    }
  }
  return { ok: true, queued: Boolean(res?.queued), engine: session.engine, dispatchId: turnDispatchId };
}

export function setupAiHandlers(socket, io, manager = globalAiManager) {
  // Bind peer-to-peer collab HTTP API runtime to this manager + dispatcher.
  if (io) {
    bindCollabRuntime({
      aiManager: manager,
      dispatchPrompt: (opts) => dispatchSessionPrompt({ manager, io, ...opts })
    });
  }

  // Push live local provider health transitions (e.g. after `claude auth login`) to every client.
  if (io && !providerHealthBroadcastUnsub) {
    providerHealthBroadcastUnsub = onProviderHealthChange((providers) => {
      broadcast(io, AI_SOCKET_EVENTS.PROVIDERS_UPDATED, { providers, updatedAt: Date.now() });
    });
  }

  // 1. Forward events from AiManager to clients exactly ONCE per manager instance
  if (io && !broadcastManagers.has(manager)) {
    broadcastManagers.add(manager);
    manager.onEvent((sessionId, event, data, seq, epoch, eventEngine) => {
      if (event !== "delta" && event !== "thinking" && event !== "cli_event") logger.debug(`[ai] event: ${event} session: ${sessionId}`);
      const liveSession = manager.getSession(sessionId);
      const resolvedEngine = normalizeEngineId(eventEngine)
        || normalizeEngineId(liveSession?.engine)
        || normalizeEngineId(data?.engine)
        || normalizeEngineId(getSessionAgent(sessionId))
        || normalizeEngineId(getStatus(sessionId)?.tool)
        || "";
      if (event === "exit" && (data?.error || (data?.code != null && data.code !== 0))) {
        logger.warn(`[ai] exit: session=${sessionId} engine=${resolvedEngine || "unknown"} code=${data.code ?? "-"} error=${data.error || "-"}`);
      }
      if (event === "turn_complete" && data?.isError) {
        logger.warn(`[ai] turn failed: session=${sessionId} subtype=${data.subtype || "-"} result=${String(data.result || "").slice(0, 300)}`);
      }

      // Detect runtime authentication failures and immediately flip provider health to unavailable.
      if (resolvedEngine && !liveSession?.options?.mock && (event === "error" || (event === "turn_complete" && data?.isError))) {
        const errText = String(data?.message || data?.result || "").trim();
        if (errText && AUTH_ERROR_RE.test(errText)) {
          reportProviderRuntimeAuthFailure(resolvedEngine, errText);
        }
      }

      // Fence idle warm sessions belonging to a provider the user already switched away from:
      // late `init`, `goal`, `sleep`, or `exit` emissions from the superseded warm session must NEVER
      // broadcast to clients or overwrite `statusManager` / `sessions.json` back to the old model!
      const selectedEngine = normalizeEngineId(getSessionModelSelection(sessionId)?.engine);
      if (selectedEngine && resolvedEngine && resolvedEngine !== selectedEngine && !liveSession?.isTurnRunning) {
        return;
      }

      // Record canonical AppThread turn completion, settle collab message, and auto-drain queued mailbox work.
      if (event === "turn_complete" && !data?.replay && resolvedEngine) {
        const prevTurnAgents = getSessionAgentsUsed(sessionId);
        const dispatchId = activeDispatchBySession.get(sessionId) || null;
        activeDispatchBySession.delete(sessionId);
        recordTurnComplete(sessionId, {
          engine: resolvedEngine,
          model: liveSession?.model || "",
          assistantText: liveSession?._turnAssistantText || "",
          tools: liveSession?._turnTools || [],
          nativeThreadId: liveSession?.cliSessionId || liveSession?.threadId || null,
          dispatchId,
          isError: Boolean(data?.isError),
          error: data?.isError ? String(data?.result || "Turn failed") : null
        });
        const afterTurnAgents = getSessionAgentsUsed(sessionId);
        if (JSON.stringify(prevTurnAgents) !== JSON.stringify(afterTurnAgents)) {
          const terminalSessions = getTerminalSessions?.();
          const term = terminalSessions?.get?.(sessionId) || null;
          if (term) {
            term.agentsUsed = afterTurnAgents;
            saveSessionMetadata(terminalSessions);
          }
          broadcast(io, "sessionAgentChanged", {
            sessionId,
            agent: getSessionAgent(sessionId) || `${resolvedEngine}-ui`,
            engine: resolvedEngine,
            agentsUsed: afterTurnAgents,
            model: liveSession?.model || "",
            effort: liveSession?.effort || ""
          });
        }

        const collabMeta = activeCollabBySession.get(sessionId);
        if (collabMeta) {
          activeCollabBySession.delete(sessionId);
          ackCollabMessage(collabMeta.collabMessageId, {
            dispatchId: collabMeta.dispatchId,
            status: data?.isError ? "failed" : "completed",
            reply: liveSession?._turnAssistantText || "",
            error: data?.isError ? String(data?.result || "Turn failed") : null
          });
        }
        if (!data?.isError && !liveSession?.destroyed) {
          setImmediate(() => {
            const cur = manager.getSession(sessionId);
            if (cur?.isTurnRunning) return;
            drainMailboxForSession(sessionId, (opts) => dispatchSessionPrompt({ manager, io, ...opts })).catch(() => {});
          });
        }
      }

      // seq separates a replayed event from a new one — without it the same prompt arrives twice.
      broadcast(io, AI_SOCKET_EVENTS.EVENT, { sessionId, event, data, seq, epoch, timestamp: Date.now() });
      if (resolvedEngine) {
        mirrorAiStatus(manager, sessionId, event, data, resolvedEngine);
        mirrorAiConversation(sessionId, event, data, resolvedEngine);
      }
      mirrorThreadName(sessionId, event, data);
      if (event === "cli_event" && CARRIED_CLI_SUBTYPES.has(data?.subtype)) {
        broadcastSessionTasks(io, sessionId, liveSession);
      }
    });
  }

  // Fallback for tests or direct socket mocking
  if (!io || typeof io.emit !== "function") {
    const unsubscribe = manager.onEvent((sessionId, event, data, seq, epoch, eventEngine) => {
      try {
        const liveSession = manager.getSession(sessionId);
        const resolvedEngine = normalizeEngineId(eventEngine || liveSession?.engine || data?.engine);
        const selectedEngine = normalizeEngineId(getSessionModelSelection(sessionId)?.engine);
        if (selectedEngine && resolvedEngine && resolvedEngine !== selectedEngine && !liveSession?.isTurnRunning) {
          return;
        }
        socket.emit(AI_SOCKET_EVENTS.EVENT, { sessionId, event, data, seq, epoch });
      } catch {}
    });
    socket.on("disconnect", () => {
      unsubscribe?.();
    });
  }

  // 2. Client requests
  // Snapshot of every session's task records — the sidebar asks on bus ready (a
  // push at connect races the client's own listener registration).
  socket.on("getSessionTasks", (cb) => cb?.(tasksSnapshot(manager)));

  socket.on(AI_SOCKET_EVENTS.CREATE, async ({ sessionId, engine, cwd, options = {}, mock = false }, cb) => {
    const recvAt = Date.now();
    logger.info(`[ai] create recv: ${sessionId} engine=${engine} (syncClientSession)`);
    try {
      if (!sessionId || !engine) throw new Error("Missing sessionId or engine");
      const liveCwd = liveTerminalCwd(sessionId);
      if (liveCwd) cwd = liveCwd;
      // A create repeats per mount; re-creating would kill the live CLI and its in-flight turn.
      if (manager.getSession(sessionId)) {
        const existing = manager.getSession(sessionId);
        const pendingSel = getSessionModelSelection(sessionId);
        const selEngine = normalizeEngineId(pendingSel?.engine);
        if (selEngine && selEngine !== existing.engine && !existing.isTurnRunning) {
          logger.info(`[ai] create → warm session superseded by lazy selection ${selEngine} (${Date.now() - recvAt}ms)`);
          if (existing._skipInitialDoorRefresh) existing._skipInitialDoorRefresh = false;
          else existing.refreshFromStore();
          const skills = listSkills(selEngine, existing.cwd);
          const mcpServers = listMcpServers(selEngine, existing.cwd);
          const snap = getProviderHealth(selEngine);
          const selOpts = snap?.modelOptions?.length ? snap.modelOptions : (await cachedModelOptionsFor(selEngine));
          const selModel = pendingSel.model || defaultModelFor(selEngine, selOpts);
          const selEffort = pendingSel.effort || defaultEffortFor(selEngine);
          const agentsUsed = getSessionAgentsUsed(sessionId, [existing.engine, selEngine]);
          const unified = numberUnifiedEvents(mergeUnifiedEvents(sessionId, existing.engine, existing.history || []));
          const win = replayWindow(unified, AI_REPLAY_BYTES);
          const basePub = publicSession(existing);
          return cb?.({
            ok: true,
            sessionId,
            engine: selEngine,
            cwd: existing.cwd,
            skills,
            mcpServers,
            modelOptions: selOpts,
            agentsUsed,
            session: {
              ...basePub,
              engine: selEngine,
              model: selModel,
              effort: selEffort,
              agentsUsed,
              events: win.events.length > 0 ? win.events : basePub.events,
              hasMore: win.events.length > 0 ? win.hasMore : basePub.hasMore,
              fromSeq: win.events.length > 0 ? win.fromSeq : basePub.fromSeq,
              seq: unified.at(-1)?.seq ?? basePub.seq
            }
          });
        }
        // Heal an empty unbound session if a real on-disk conversation now resolves for this terminal.
        const isUnboundEmpty = !existing.cliSessionId && !existing.threadId && !existing.isTurnRunning
          && !(existing.history || []).some((e) => e.event === "user_message");
        const lateConv = isUnboundEmpty ? await resolveSessionConversation(sessionId, getTerminalSessions(), existing.engine) : null;
        if (lateConv?.id && (engineFromAgent(lateConv.agent) || lateConv.agent) === engine) {
          logger.info(`[ai] create → replacing unbound session ${sessionId} with conversation ${lateConv.id}`);
          try { manager.destroySession(sessionId); } catch {}
        } else {
          logger.info(`[ai] create → live session (${Date.now() - recvAt}ms)`);
          const door = await doorSession(existing, existing.engine);
          return cb?.({
            ok: true,
            sessionId,
            engine: existing.engine,
            cwd: existing.cwd,
            ...door
          });
        }
      }
      // A create in flight owns this id — wait for it rather than spawn a second CLI.
      if (creating.has(sessionId)) {
        const entry = creating.get(sessionId);
        logger.info(`[ai] create → waiting on in-flight create`);
        await entry.done;
        const settled = manager.getSession(sessionId) || entry.session;
        if (!settled) throw new Error("AI session failed to start.");
        logger.info(`[ai] create → in-flight create done (${Date.now() - recvAt}ms)`);
        return cb?.({
          ok: true,
          sessionId,
          engine: settled.engine,
          cwd: settled.cwd,
          ...await doorSession(settled)
        });
      }
      logger.info(`[ai] create session: ${sessionId} engine: ${engine} cwd: ${cwd}`);
      // Bind to a terminal's existing CLI conversation — resolve across statusManager, session metadata, provider handoff store, and on-disk transcripts.
      const conv = await resolveSessionConversation(sessionId, getTerminalSessions(), engine, cwd);
      const convEngine = engineFromAgent(conv?.agent) || conv?.agent;
      const storedEngineConvId = getProviderConversation(sessionId, engine);
      let resumeId = options.cliSessionId || (convEngine === engine ? conv?.id : null) || storedEngineConvId || null;
      // Strict T3 Code ProviderThread ownership guard: NEVER pass a conversation ID belonging
      // to a different engine (e.g. Claude UUID into Antigravity `agy --conversation`)!
      if (resumeId) {
        const owner = findTranscriptOwnerEngine(cwd, resumeId, engine);
        if ((owner && owner !== engine) || isForeignProviderConversation(sessionId, engine, resumeId)) {
          logger.warn(`[ai] create: rejecting cross-engine resumeId ${resumeId} (owner=${owner || "other"}) for ${engine} on ${sessionId}`);
          resumeId = null;
        }
      }
      if (resumeId && !getConversation(sessionId)) {
        setConversationId(sessionId, getSessionAgent(sessionId) || `${engine}-ui`, resumeId, "resume");
      }
      const savedSelRaw = getSessionModelSelection(sessionId) || {};
      const savedSel = (!savedSelRaw.engine || savedSelRaw.engine === engine) ? savedSelRaw : {};
      // Always pass `cliSessionId: resumeId || null` explicitly so `resumeId === null` marks
      // `explicitFresh = true` and prevents `_restoreFromDaemonKv` / old snapshots from resurrecting stale IDs.
      const spawnOptions = {
        ...savedSel,
        ...options,
        cliSessionId: resumeId || null,
        ...(resumeId ? {} : { forceFresh: true }),
        defaultModel: savedSel.model || defaultModelFor(engine),
        defaultEffort: savedSel.effort || defaultEffortFor(engine) || options.defaultEffort
      };
      let session = manager.createSession(sessionId, engine, cwd, { ...spawnOptions, mock });
      session._skipInitialDoorRefresh = true;
      let releaseCreate;
      creating.set(sessionId, { session, done: new Promise((r) => { releaseCreate = r; }) });
      try {
        try {
          await session.ready;
        } catch (firstErr) {
          const firstMsg = String(firstErr?.message || "");
          // Unresumable thread (e.g. unmaterialized Codex thread/start with no rollout on disk): recover transparently.
          if (resumeId && (isUnresumableThreadError(firstErr) || /thread\/resume timed out|timed out/i.test(firstMsg))) {
            logger.warn(`[ai] create unresumable thread ${resumeId} on ${sessionId} (${firstMsg}), starting fresh...`);
            try {
              if (typeof manager.destroySessionAsync === "function") await manager.destroySessionAsync(sessionId);
              else manager.destroySession(sessionId);
            } catch {}
            clearProviderNativeThread(sessionId, engine);
            session = manager.createSession(sessionId, engine, cwd, { ...spawnOptions, cliSessionId: null, forceFresh: true, mock });
            session._skipInitialDoorRefresh = true;
            creating.set(sessionId, { session, done: creating.get(sessionId)?.done });
            await session.ready;
          } else if (/active writer/i.test(firstMsg)) {
            logger.warn(`[ai] create lock contention on ${sessionId}, retrying after TUI exit...`);
            try {
              if (typeof manager.destroySessionAsync === "function") {
                await manager.destroySessionAsync(sessionId);
              } else {
                manager.destroySession(sessionId);
              }
            } catch {}
            const term = getTerminalSessions?.()?.get?.(sessionId);
            if (!mock && term) await exitPtyForegroundIfRunning(sessionId, term, 1500).catch(() => {});
            await new Promise((r) => setTimeout(r, 900));
            session = manager.createSession(sessionId, engine, cwd, { ...spawnOptions, mock });
            session._skipInitialDoorRefresh = true;
            creating.set(sessionId, { session, done: creating.get(sessionId)?.done });
            try {
              await session.ready;
            } catch (secondErr) {
              try {
                if (typeof manager.destroySessionAsync === "function") {
                  await manager.destroySessionAsync(sessionId);
                } else {
                  manager.destroySession(sessionId);
                }
              } catch {}
              throw secondErr;
            }
          } else {
            try {
              if (typeof manager.destroySessionAsync === "function") {
                await manager.destroySessionAsync(sessionId);
              } else {
                manager.destroySession(sessionId);
              }
            } catch {}
            throw firstErr;
          }
        }
        if (session?.adapter?.resumeFallbackUsed) {
          clearProviderNativeThread(sessionId, engine);
        }
        session.seedUnifiedHistory?.();
        logger.info(`[ai] create → spawned, ready in ${Date.now() - recvAt}ms`);
      } finally {
        creating.delete(sessionId);
        releaseCreate();
      }
      cb?.({
        ok: true,
        sessionId: session.id,
        engine: session.engine,
        cwd: session.cwd,
        ...await doorSession(session)
      });
    } catch (err) {
      logger.error(`[ai] create failed after ${Date.now() - recvAt}ms: ${err.message}`);
      cb?.({ ok: false, error: err.message });
    }
  });

  socket.on(AI_SOCKET_EVENTS.PROMPT, async ({ sessionId, message, cwd, attachments, engine = null, model = "", effort = "", mock = false }, cb) => {
    try {
      const res = await dispatchSessionPrompt({
        manager,
        io,
        sessionId,
        message,
        cwd,
        attachments,
        engine,
        model,
        effort,
        mock
      });
      cb?.({ ok: true, queued: Boolean(res?.queued), engine: res?.engine });
    } catch (err) {
      logger.error(`[ai] prompt failed: ${err.message}`);
      cb?.({ ok: false, error: err.message });
    }
  });

  socket.on(AI_SOCKET_EVENTS.QUEUE_REMOVE, ({ sessionId, id }, cb) => {
    try {
      const session = manager.getSession(sessionId);
      if (!session) throw new Error(`AI session not found: ${sessionId}`);
      const removed = session.removeQueueItem?.(id);
      cb?.({ ok: true, removed: Boolean(removed) });
    } catch (err) {
      cb?.({ ok: false, error: err.message });
    }
  });

  socket.on(AI_SOCKET_EVENTS.QUEUE_CLEAR, ({ sessionId }, cb) => {
    try {
      const session = manager.getSession(sessionId);
      if (!session) throw new Error(`AI session not found: ${sessionId}`);
      session.clearQueue?.();
      cb?.({ ok: true });
    } catch (err) {
      cb?.({ ok: false, error: err.message });
    }
  });

  socket.on(AI_SOCKET_EVENTS.PERMISSION, async ({ sessionId, requestId, behavior, message }, cb) => {
    try {
      const session = manager.getSession(sessionId);
      if (!session) throw new Error(`AI session not found: ${sessionId}`);
      if (!session.resolvePermission(requestId, behavior, message)) {
        // Saying stale beats silent ok — the client would drop its card over an answer that reached nobody.
        return cb?.({ ok: false, reason: "stale" });
      }
      cb?.({ ok: true });
    } catch (err) {
      logger.error(`[ai] permission failed: ${err.message}`);
      cb?.({ ok: false, error: err.message });
    }
  });

  socket.on(AI_SOCKET_EVENTS.QUESTION, async ({ sessionId, requestId, answers }, cb) => {
    try {
      const session = manager.getSession(sessionId);
      if (!session) throw new Error(`AI session not found: ${sessionId}`);
      if (!session.resolveQuestion(requestId, answers)) {
        return cb?.({ ok: false, reason: "stale" });
      }
      cb?.({ ok: true });
    } catch (err) {
      logger.error(`[ai] question failed: ${err.message}`);
      cb?.({ ok: false, error: err.message });
    }
  });

  socket.on(AI_SOCKET_EVENTS.STOP, async ({ sessionId }, cb) => {
    try {
      const session = manager.getSession(sessionId);
      if (session) {
        const stopped = session.stop();
        // Backstop for a stop that never reaches a `stopped` event.
        broadcastAiStatus?.(sessionId, "idle", session.engine);
      }
      cb?.({ ok: true });
    } catch (err) {
      cb?.({ ok: false, error: err.message });
    }
  });

  socket.on(AI_SOCKET_EVENTS.STOP_TASK, async ({ sessionId, taskId }, cb) => {
    try {
      const session = manager.getSession(sessionId);
      if (!session) throw new Error(`AI session not found: ${sessionId}`);
      // Saying unsupported beats ok over a request that reached nobody.
      if (!session.stopTask(taskId)) return cb?.({ ok: false, reason: "unsupported" });
      cb?.({ ok: true });
    } catch (err) {
      logger.error(`[ai] stopTask failed: ${err.message}`);
      cb?.({ ok: false, error: err.message });
    }
  });

  socket.on(AI_SOCKET_EVENTS.PEEK_SEQ, ({ sessionId, haveSeq, epoch: clientEpoch } = {}, cb) => {
    try {
      const session = manager.getSession(sessionId);
      if (!session) return cb?.({ ok: false, error: "not_found" });
      const seq = session.history.at(-1)?.seq ?? 0;
      // The lost-event signature: a client behind the host while its turn runs. Peeks
      // only fire on silence, so this line is evidence, not stream noise.
      if (typeof haveSeq === "number" && haveSeq < seq) {
        logger.warn(`[ai] peek gap: session=${sessionId} have=${haveSeq} host=${seq} epoch=${session.logEpoch ?? "-"} clientEpoch=${clientEpoch ?? "-"} turn=${session.isTurnRunning}`);
      }
      cb?.({
        ok: true,
        seq,
        epoch: session.logEpoch ?? null,
        isTurnRunning: Boolean(session.isTurnRunning),
        queueLength: session.promptQueue?.length || 0
      });
    } catch (err) {
      cb?.({ ok: false, error: err.message });
    }
  });

  // Missing-range patch: every recorded event after a watermark, within one log generation.
  socket.on(AI_SOCKET_EVENTS.SINCE, ({ sessionId, after = 0, epoch = null } = {}, cb) => {
    try {
      const session = manager.getSession(sessionId);
      if (!session) return cb?.({ ok: false, error: "not_found" });
      // A watermark from another generation indexes a different log — resync whole, not patch.
      if (epoch != null && session.logEpoch !== epoch) {
        return cb?.({ ok: true, resync: true, epoch: session.logEpoch ?? null, seq: session.history.at(-1)?.seq ?? 0, events: [] });
      }
      const { events, hasMore } = eventsSince(session.history, after, AI_SINCE_MAX_BYTES);
      cb?.({ ok: true, events, hasMore, epoch: session.logEpoch ?? null, seq: session.history.at(-1)?.seq ?? 0 });
    } catch (err) {
      cb?.({ ok: false, error: err.message });
    }
  });

  socket.on(AI_SOCKET_EVENTS.OPTIONS, async ({ sessionId, engine, options }, cb) => {
    try {
      const session = manager.getSession(sessionId);
      const resolvedEngine = session?.engine || engineFromAgent(engine || getSessionAgent(sessionId)) || "";
      let nextOptions = options && typeof options === "object" ? { ...options } : {};
      if (resolvedEngine === "antigravity" && typeof nextOptions.model === "string" && nextOptions.model) {
        const norm = normalizeAntigravityModelAndEffort(nextOptions.model, typeof nextOptions.effort === "string" ? nextOptions.effort : "");
        nextOptions.model = norm.model;
        if (nextOptions.effort === undefined && norm.effort) nextOptions.effort = norm.effort;
      }
      const saved = saveSessionModelSelection(sessionId, { ...nextOptions, ...(resolvedEngine ? { engine: resolvedEngine } : {}) });
      if (session) {
        session.setOptions(nextOptions);
      } else if (resolvedEngine && (saved?.model || typeof nextOptions.effort === "string")) {
        saveAiPreference(resolvedEngine, {
          ...(saved?.model ? { model: saved.model } : null),
          ...(typeof nextOptions.effort === "string" ? { effort: nextOptions.effort } : (saved?.effort ? { effort: saved.effort } : null))
        });
      }
      cb?.({
        ok: true,
        engine: resolvedEngine,
        model: session?.model || saved?.model || "",
        effort: session ? (session.effort || "") : (typeof nextOptions.effort === "string" ? nextOptions.effort : (saved?.effort || "")),
        permissionMode: session?.permissionMode || saved?.mode || ""
      });
    } catch (err) {
      cb?.({ ok: false, error: err.message });
    }
  });

  socket.on(AI_SOCKET_EVENTS.RESTART, async ({ sessionId }, cb) => {
    try {
      const session = manager.getSession(sessionId);
      if (session) {
        await session.restart();
        broadcastAiStatus?.(sessionId, "idle", session.engine);
      }
      cb?.({ ok: true });
    } catch (err) {
      logger.error(`[ai] restart failed: ${err.message}`);
      cb?.({ ok: false, error: err.message });
    }
  });

  socket.on(AI_SOCKET_EVENTS.FILES, ({ workspace, query, limit = 25 }, cb) => {
    try {
      const files = searchRepoFiles(workspace, query, limit);
      cb?.({ ok: true, files });
    } catch (err) {
      cb?.({ ok: false, error: err.message, files: [] });
    }
  });

  // Read-only live CLI model catalog & session/default model resolver without blocking the event loop.
  socket.on("ai:models", async ({ engine = "claude", sessionId = null, cwd = null, force = false } = {}, cb) => {
    try {
      if (force) modelCache.delete(engine);
      const modelOptions = (await cachedModelOptionsFor(engine, { force: Boolean(force) })) || [];
      const defaultModel = defaultModelFor(engine, modelOptions);
      const defaultEffort = defaultEffortFor(engine);
      let sessionModel = "";
      let sessionEffort = "";
      if (sessionId) {
        const savedRaw = getSessionModelSelection(sessionId);
        const saved = savedRaw && (!savedRaw.engine || savedRaw.engine === engine) ? savedRaw : null;
        const live = manager.getSession(sessionId);
        sessionModel = saved?.model || (live?.engine === engine ? live.model : "") || "";
        sessionEffort = saved?.effort || (live?.engine === engine ? live.effort : "") || "";
        if (!sessionModel) {
          const conv = getConversation(sessionId);
          const convId = conv?.id || null;
          const liveCwd = liveTerminalCwd(sessionId) || cwd || null;
          if (convId && (engineFromAgent(conv?.agent) || conv?.agent) === engine) {
            const fromDisk = readLatestSessionModel(engine, liveCwd, convId);
            if (fromDisk.model) sessionModel = fromDisk.model;
            if (!sessionEffort && fromDisk.effort) sessionEffort = fromDisk.effort;
          }
        }
      }
      cb?.({ ok: true, engine, modelOptions, defaultModel, defaultEffort, sessionModel, sessionEffort });
    } catch (err) {
      cb?.({ ok: false, error: err.message, modelOptions: [] });
    }
  });

  // Multi-provider model catalog with real-time local health & authentication status
  // (modeled on T3 Code's ProviderRegistry + providerStatusCache + ModelPickerSidebar).
  socket.on(AI_SOCKET_EVENTS.ALL_MODELS, async ({ sessionId = null, cwd = null, force = false, includeEngines = null, timeoutMs = 5500 } = {}, cb) => {
    try {
      const live = sessionId ? manager.getSession(sessionId) : null;
      const term = sessionId ? getTerminalSessions?.()?.get?.(sessionId) : null;
      const savedSelRaw = sessionId ? getSessionModelSelection(sessionId) : null;
      const ledger = sessionId ? loadProviderHandoff(sessionId) : null;
      const activeEngine = normalizeEngineId(
        savedSelRaw?.engine || ledger?.activeEngine || live?.engine || getSessionAgent(sessionId) || term?.agent
      ) || "";

      const requestedIds = Array.isArray(includeEngines)
        ? includeEngines.map(normalizeEngineId).filter((e) => e && PROVIDER_ENGINE_SET.has(e))
        : null;
      const perEngineBudget = Math.max(500, Math.min(Number(timeoutMs) || 5500, 12000));

      let providers = getCachedProviders({ includeEngines: requestedIds, activeEngine });
      const now = Date.now();
      const needsColdProbe = providers.length === 0 || providers.some((p) => p.installed && !p.checkedAt);
      const hasStaleEntry = providers.some((p) => p.installed && p.checkedAt > 0 && (now - p.checkedAt) > (3 * 60 * 1000));

      if (force || needsColdProbe) {
        providers = await refreshProviderHealth({
          engines: requestedIds && requestedIds.length > 0 ? requestedIds : null,
          force: Boolean(force),
          timeoutMs: perEngineBudget,
          activeEngine
        });
      } else if (hasStaleEntry) {
        // Stale-while-revalidate: answer immediately from cache (< 2ms) and push live updates if anything changed.
        refreshProviderHealth({
          engines: requestedIds && requestedIds.length > 0 ? requestedIds : null,
          force: false,
          timeoutMs: perEngineBudget,
          activeEngine
        }).catch(() => {});
      }

      // Keep every installed provider (including unavailable/unauthenticated ones so UI dims them with tooltips)
      // plus always include the session's active engine.
      providers = providers.filter((p) => p.installed || p.modelOptions.length > 0 || p.engine === activeEngine);

      // Keep local `modelCache` warm from health snapshots so `ai:models` and `doorSession` also stay instant.
      for (const p of providers) {
        if (Array.isArray(p.modelOptions) && p.modelOptions.length > 0) {
          modelCache.set(p.engine, { at: p.checkedAt || now, options: p.modelOptions });
        }
      }

      let activeModel = "";
      let activeEffort = "";
      if (sessionId && activeEngine) {
        const saved = savedSelRaw && (!savedSelRaw.engine || savedSelRaw.engine === activeEngine) ? savedSelRaw : null;
        activeModel = saved?.model
          || (ledger?.activeEngine === activeEngine ? ledger.selectedModel : "")
          || (live?.engine === activeEngine ? live.model : "")
          || "";
        activeEffort = saved?.effort
          || (ledger?.activeEngine === activeEngine ? ledger.selectedEffort : "")
          || (live?.engine === activeEngine ? live.effort : "")
          || "";
        if (!activeModel) {
          const conv = getConversation(sessionId);
          const convEngine = engineFromAgent(conv?.agent) || conv?.agent;
          const liveCwd = liveTerminalCwd(sessionId) || cwd || null;
          if (conv?.id && convEngine === activeEngine) {
            const fromDisk = readLatestSessionModel(activeEngine, liveCwd, conv.id);
            if (fromDisk.model) activeModel = fromDisk.model;
            if (!activeEffort && fromDisk.effort) activeEffort = fromDisk.effort;
          }
        }
        if (activeEngine === "antigravity" && activeModel) {
          const norm = normalizeAntigravityModelAndEffort(activeModel, activeEffort);
          activeModel = norm.model;
          activeEffort = norm.effort;
        }
        const activeProvider = providers.find((p) => p.engine === activeEngine);
        if (!activeModel && activeProvider) activeModel = activeProvider.defaultModel || "";
        if (!activeEffort && activeProvider) {
          const matchedOpt = activeProvider.modelOptions?.find((m) => m.id === activeModel);
          activeEffort = matchedOpt?.defaultEffort || activeProvider.defaultEffort || "";
        }
      }

      const agentsUsed = getSessionAgentsUsed(sessionId, [term?.agentsUsed, term?.agent, activeEngine]);
      const favoriteModels = readFavoriteModels();
      cb?.({
        ok: true,
        activeEngine,
        activeModel,
        activeEffort,
        agentsUsed,
        favoriteModels,
        providers
      });
    } catch (err) {
      logger.error(`[ai] allModels failed: ${err.message}`);
      cb?.({ ok: false, error: err.message, providers: [] });
    }
  });

  // Host-synced favorite models (persisted in `~/.9vibe/state/aiPreferences.json` and broadcast to Mac & iOS).
  socket.on(AI_SOCKET_EVENTS.FAVORITES, ({ engine, model, favorite = true, favoriteModels: list } = {}, cb) => {
    try {
      const next = Array.isArray(list)
        ? setFavoriteModels(list)
        : setFavoriteModel(engine, model, Boolean(favorite));
      if (io) {
        broadcast(io, AI_SOCKET_EVENTS.FAVORITES_UPDATED, { favoriteModels: next, updatedAt: Date.now() });
      }
      cb?.({ ok: true, favoriteModels: next });
    } catch (err) {
      cb?.({ ok: false, error: err.message, favoriteModels: readFavoriteModels() });
    }
  });

  // Zero-latency cross-provider model switch (modeled on T3 Code's `useApplyThreadModelPick`).
  // Default (`eager: false`): validates local availability immediately (< 2ms), updates per-session
  // selection metadata + `agentsUsed`, broadcasts `sessionAgentChanged`, and defers actual provider
  // process teardown/spawn/handoff to `ai:prompt` — keeping existing sessions warm across rapid toggles.
  // Passing `eager: true` materializes the target provider immediately (used by explicit callers/tests).
  socket.on(AI_SOCKET_EVENTS.SWITCH_PROVIDER, async ({
    sessionId,
    engine,
    model = "",
    effort = "",
    cwd = null,
    mock = false,
    eager = false
  } = {}, cb) => {
    const recvAt = Date.now();
    try {
      const targetEngine = normalizeEngineId(engine);
      if (!sessionId || !targetEngine || !PROVIDER_ENGINE_SET.has(targetEngine)) {
        return cb?.({ ok: false, error: `Unsupported provider engine: ${engine || "(empty)"}` });
      }
      if (creating.has(sessionId)) {
        await creating.get(sessionId).done.catch(() => {});
      }
      const existing = manager.getSession(sessionId);
      if (existing?.isTurnRunning) {
        return cb?.({ ok: false, error: "Stop the current turn before switching providers." });
      }

      // Real-time availability gate: fail fast on unauthenticated/unavailable providers without hanging.
      if (!mock) {
        const avail = checkProviderAvailabilitySync(targetEngine);
        if (!avail.available) {
          return cb?.({
            ok: false,
            unavailable: true,
            authStatus: avail.authStatus,
            error: avail.message || `${targetEngine} is currently unavailable.`
          });
        }
      }

      const terminalSessions = getTerminalSessions?.();
      const term = terminalSessions?.get?.(sessionId) || null;
      const resolvedCwd = liveTerminalCwd(sessionId) || existing?.cwd || cwd || term?.cwd || process.cwd();
      const prevSel = getSessionModelSelection(sessionId);
      const fromEngine = normalizeEngineId(prevSel?.engine || existing?.engine || getSessionAgent(sessionId) || term?.agent) || "";
      let cleanModel = typeof model === "string" ? model.split("\t")[0].trim() : "";
      let cleanEffort = typeof effort === "string" ? effort.trim() : "";
      if (targetEngine === "antigravity" && cleanModel) {
        const norm = normalizeAntigravityModelAndEffort(cleanModel, cleanEffort);
        cleanModel = norm.model;
        cleanEffort = norm.effort;
      }

      const providerSnap = getProviderHealth(targetEngine);
      const cachedOptions = providerSnap?.modelOptions?.length
        ? providerSnap.modelOptions
        : (modelCache.get(targetEngine)?.options || []);
      const effectiveModel = cleanModel || defaultModelFor(targetEngine, cachedOptions);
      const matchedOpt = cachedOptions.find((m) => m.id === effectiveModel);
      let effectiveEffort = cleanEffort || matchedOpt?.defaultEffort || defaultEffortFor(targetEngine);
      if (matchedOpt && Array.isArray(matchedOpt.efforts)) {
        if (matchedOpt.efforts.length === 0 && targetEngine === "antigravity") {
          effectiveEffort = "";
        } else if (!cleanEffort && effectiveEffort && matchedOpt.efforts.length > 0 && !matchedOpt.efforts.includes(effectiveEffort)) {
          effectiveEffort = matchedOpt.defaultEffort || matchedOpt.efforts[0] || "";
        }
      }

      // Same live provider: in-place option update with zero process restart.
      if (existing && existing.engine === targetEngine && !eager) {
        saveSessionModelSelection(sessionId, {
          engine: targetEngine,
          ...(effectiveModel ? { model: effectiveModel } : {}),
          ...(effectiveEffort ? { effort: effectiveEffort } : {})
        });
        const selRes = recordSelectionOnly(sessionId, {
          fromEngine,
          toEngine: targetEngine,
          model: effectiveModel,
          effort: effectiveEffort
        });
        if (cleanModel || cleanEffort) {
          existing.setOptions({
            ...(cleanModel ? { model: cleanModel } : {}),
            ...(cleanEffort ? { effort: cleanEffort } : {})
          });
        }
        const agentsUsed = selRes?.agentsUsed ?? getSessionAgentsUsed(sessionId);
        const targetAgentId = `${targetEngine}-ui`;
        setSessionAgent(sessionId, targetAgentId);
        if (!mock && fromEngine && fromEngine !== targetEngine && daemonClient.isConnected() && !existing?.isTurnRunning) {
          daemonClient.kvSet(`ai:${sessionId}`, null).catch(() => {});
        }
        if (term) {
          term.agent = targetAgentId;
          term.agentsUsed = agentsUsed;
          saveSessionMetadata(terminalSessions);
        }
        broadcast(io, "sessionAgentChanged", {
          sessionId,
          agent: targetAgentId,
          engine: targetEngine,
          agentsUsed,
          model: existing.model || effectiveModel,
          effort: existing.effort || effectiveEffort,
          lazy: true
        });
        return cb?.({
          ok: true,
          switched: fromEngine !== targetEngine,
          lazy: true,
          sessionId,
          engine: existing.engine,
          cwd: existing.cwd,
          model: existing.model || effectiveModel,
          effort: existing.effort || effectiveEffort,
          agentsUsed,
          hasPendingHandoff: false,
          modelOptions: cachedOptions,
          session: {
            ...publicSession(existing),
            engine: existing.engine,
            model: existing.model || effectiveModel,
            effort: existing.effort || effectiveEffort,
            agentsUsed
          }
        });
      }

      // Default zero-latency cross-provider switch: archive outgoing history on disk, update selection metadata, defer process swap to `ai:prompt`!
      if (!eager) {
        // Resolve outgoing conversation BEFORE `setSessionAgent` clears `statusManager`'s conversation map!
        const existingMatchesFrom = Boolean(existing && normalizeEngineId(existing.engine) === fromEngine);
        const prevConv = (existingMatchesFrom && (existing.cliSessionId || existing.threadId))
          ? { agent: fromEngine, id: existing.cliSessionId || existing.threadId }
          : (fromEngine ? await resolveSessionConversation(sessionId, terminalSessions, fromEngine, resolvedCwd) : null);
        const fromConversationId = prevConv?.id
          || (fromEngine ? getProviderConversation(sessionId, fromEngine) : null)
          || null;
        const fromModel = (prevSel?.engine && normalizeEngineId(prevSel.engine) === fromEngine ? prevSel.model : "")
          || (existingMatchesFrom ? existing.model : "")
          || "";
        let fromEvents = (existingMatchesFrom && hasConversationEvents(existing.history)) ? existing.history : [];
        if (fromEvents.length === 0 && fromEngine && fromConversationId) {
          fromEvents = recoverFromTranscript(fromEngine, resolvedCwd, fromConversationId, null, { full: true }) || [];
        }

        saveSessionModelSelection(sessionId, {
          engine: targetEngine,
          ...(effectiveModel ? { model: effectiveModel } : {}),
          ...(effectiveEffort ? { effort: effectiveEffort } : {})
        });
        if (effectiveModel || effectiveEffort) {
          saveAiPreference(targetEngine, {
            ...(effectiveModel ? { model: effectiveModel } : {}),
            ...(effectiveEffort ? { effort: effectiveEffort } : {})
          });
        }
        const selRes = recordSelectionOnly(sessionId, {
          fromEngine,
          fromModel,
          fromConversationId,
          fromEvents,
          toEngine: targetEngine,
          model: effectiveModel,
          effort: effectiveEffort
        });
        const agentsUsed = selRes?.agentsUsed ?? getSessionAgentsUsed(sessionId);
        const targetAgentId = `${targetEngine}-ui`;
        setSessionAgent(sessionId, targetAgentId);
        if (!mock && fromEngine && fromEngine !== targetEngine && daemonClient.isConnected() && !existing?.isTurnRunning) {
          daemonClient.kvSet(`ai:${sessionId}`, null).catch(() => {});
        }
        const targetStoredConvId = getProviderConversation(sessionId, targetEngine) || null;
        if (term) {
          term.agent = targetAgentId;
          term.agentsUsed = agentsUsed;
          if (targetStoredConvId) {
            term.conversationId = targetStoredConvId;
            term.conversationEngine = targetEngine;
          } else if (term.conversationId && !term.conversationEngine && fromEngine) {
            term.conversationEngine = fromEngine;
          }
          saveSessionMetadata(terminalSessions);
        }

        const ledger = selRes?.state || loadProviderHandoff(sessionId);
        const hasPriorConversation = hasConversationEvents(fromEvents)
          || Boolean(ledger?.turns?.length)
          || Boolean(ledger?.segments?.length);

        logger.info(`[ai] switchProvider (lazy): ${sessionId} ${fromEngine || "none"} → ${targetEngine} (model=${effectiveModel || "default"}, agentsUsed=${agentsUsed.join(",")}, ${Date.now() - recvAt}ms)`);
        broadcast(io, "sessionAgentChanged", {
          sessionId,
          agent: targetAgentId,
          engine: targetEngine,
          agentsUsed,
          model: effectiveModel,
          effort: effectiveEffort,
          lazy: true
        });

        const targetDiskEvents = targetStoredConvId
          ? (recoverFromTranscript(targetEngine, resolvedCwd, targetStoredConvId, null, { full: true }) || [])
          : [];
        const unified = numberUnifiedEvents(mergeUnifiedEvents(sessionId, targetEngine, targetDiskEvents));
        const win = replayWindow(unified, AI_REPLAY_BYTES);
        const pub = existing ? publicSession(existing) : null;
        const sessionPayload = pub ? {
          ...pub,
          engine: targetEngine,
          model: effectiveModel,
          effort: effectiveEffort,
          agentsUsed,
          events: win.events.length > 0 ? win.events : pub.events,
          hasMore: win.events.length > 0 ? win.hasMore : pub.hasMore,
          fromSeq: win.events.length > 0 ? win.fromSeq : pub.fromSeq,
          seq: unified.at(-1)?.seq ?? pub.seq
        } : {
          engine: targetEngine,
          agentsUsed,
          events: win.events,
          hasMore: win.hasMore,
          fromSeq: win.fromSeq,
          isTurnRunning: false,
          asleep: false,
          elapsedMs: 0,
          lastTurnMs: null,
          seq: unified.at(-1)?.seq ?? 0,
          epoch: null,
          permissionMode: "bypass",
          taskRecords: [],
          activePermission: null,
          model: effectiveModel,
          effort: effectiveEffort,
          stats: null,
          queue: []
        };

        return cb?.({
          ok: true,
          switched: fromEngine !== targetEngine,
          lazy: true,
          sessionId,
          engine: targetEngine,
          cwd: resolvedCwd,
          model: effectiveModel,
          effort: effectiveEffort,
          agentsUsed,
          hasPendingHandoff: hasPriorConversation && fromEngine !== targetEngine,
          modelOptions: cachedOptions,
          session: sessionPayload
        });
      }

      // Eager materialization path (explicit `eager: true`)
      const mat = await materializeTargetSession({
        manager,
        io,
        sessionId,
        targetEngine,
        model: effectiveModel,
        effort: effectiveEffort,
        cwd: resolvedCwd,
        mock
      });
      const door = await doorSession(mat.session, mat.session.engine);
      cb?.({
        ok: true,
        switched: mat.switched,
        lazy: false,
        sessionId: mat.session.id,
        engine: mat.session.engine,
        cwd: mat.session.cwd,
        agentsUsed: mat.agentsUsed,
        hasPendingHandoff: mat.hasPendingHandoff,
        ...door
      });
    } catch (err) {
      logger.error(`[ai] switchProvider failed after ${Date.now() - recvAt}ms: ${err.message}`);
      cb?.({ ok: false, error: err.message });
    }
  });

  // Static doctor spec, no session — constructing one would spawn a CLI to read a command name.
  socket.on(AI_SOCKET_EVENTS.DOCTOR, async ({ sessionId, engine = "claude", cwd }, cb) => {
    try {
      const res = await runEngineDoctor(engine, cwd || process.cwd());
      cb?.(res);
    } catch (err) {
      logger.error(`[ai] doctor failed: ${err.message}`);
      cb?.({ ok: false, error: err.message });
    }
  });

  socket.on(AI_SOCKET_EVENTS.DESTROY, async ({ sessionId }, cb) => {
    try {
      // A chat this run never loaded still owns a daemon proc + snapshot — clean both.
      if (sessionId && !manager.destroySession(sessionId)) await destroyDetachedChat(sessionId);
      // The sidebar's task rows key off records that die with the session — clear them.
      broadcastSessionTasks(io, sessionId, null);
      cb?.({ ok: true });
    } catch (err) {
      cb?.({ ok: false, error: err.message });
    }
  });

  socket.on(AI_SOCKET_EVENTS.LIST, (data, cb) => {
    try {
      cb?.({ ok: true, sessions: manager.listSessions() });
    } catch (err) {
      cb?.({ ok: false, error: err.message });
    }
  });

  socket.on(AI_SOCKET_EVENTS.HISTORY, ({ sessionId, before, maxBytes } = {}, cb) => {
    try {
      const session = manager.getSession(sessionId);
      if (!session) return cb?.({ ok: false, error: "Session not found", events: [], hasMore: false });
      const budget = Number.isFinite(maxBytes) && maxBytes > 0
        ? Math.min(Math.max(maxBytes, AI_REPLAY_BYTES), AI_HISTORY_MAX_BYTES)
        : AI_REPLAY_BYTES;
      const { events, hasMore } = aiHistoryChunk(session.history, before || 0, budget);
      cb?.({ ok: true, success: true, events, hasMore, epoch: session.logEpoch ?? null });
    } catch (err) {
      cb?.({ ok: false, error: err.message, events: [], hasMore: false });
    }
  });

  socket.on(AI_SOCKET_EVENTS.REWIND, async ({ sessionId, action = "list", messageId, index, expectedText, files = true }, cb) => {
    try {
      const session = manager.getSession(sessionId);
      const sessions = getTerminalSessions();
      const resolvedConv = (!session || (!session.cliSessionId && !session.threadId))
        ? await resolveSessionConversation(sessionId, sessions)
        : null;
      const termSession = sessions?.get?.(sessionId) || null;
      const engine = session?.engine
        || engineFromAgent(getSessionAgent(sessionId) || resolvedConv?.agent || termSession?.agent)
        || "claude";
      const cwd = session?.cwd || liveTerminalCwd(sessionId) || termSession?.cwd || termSession?.workspacePath || null;
      const cliSessionId = session?.cliSessionId || session?.threadId || resolvedConv?.id || null;
      if (session && cliSessionId && !session.cliSessionId && !session.threadId) {
        if (engine === AI_ENGINES.CODEX) session.threadId = cliSessionId;
        else session.cliSessionId = cliSessionId;
      }
      const baseSupport = rewindSupport(engine);
      const checkpoints = cwd ? await listGitCheckpoints(cwd, sessionId) : [];
      const cpSet = new Set(checkpoints.map((c) => c.turnIndex));
      const inGitRepo = cwd ? await isGitRepository(cwd) : false;
      const canFiles = Boolean(baseSupport.files || cpSet.size > 0 || inGitRepo);
      const support = { ...baseSupport, conversation: true, files: canFiles };

      // Engines without native CLI rewind RPCs (Antigravity, Pi, Devin, Hermes) rewind cleanly via session history + Git files.
      if (!baseSupport.conversation) {
        return rewindViaSessionHistory({
          cb, session, cwd, sessionId, engine, cliSessionId, support,
          action, messageId, index, expectedText, files, cpSet, inGitRepo
        });
      }

      const isClaude = engine === AI_ENGINES.CLAUDE;
      const isCodex = engine === AI_ENGINES.CODEX;
      if (session && (action === "apply" || (isCodex && action === "list"))) {
        await session.ensureStartedForRewind?.();
      }
      if (isCodex) {
        let points = [];
        if (session) {
          points = await codexRewind.listRewindPoints(session).catch(() => []);
        }
        if (points.length === 0 && cliSessionId && cwd) {
          const recovered = recoverFromTranscript("codex", cwd, cliSessionId, null, { full: true }) || [];
          points = recovered
            .filter((ev) => ev.event === "user_message" && ev.data?.text)
            .map((ev, i) => ({ messageId: `disk-${i}`, text: String(ev.data.text).slice(0, 200), preview: String(ev.data.text).slice(0, 120) }));
        }
        return rewindForCodex({
          cb, session, cwd, sessionId, cliSessionId, support: baseSupport, points,
          action, messageId, index, expectedText, files, cpSet, inGitRepo
        });
      }
      // omp branches its own session tree over the live RPC — fall back to history rewind if adapter has no branchPoints.
      if (engine === AI_ENGINES.OMP) {
        const adapter = session?.adapter;
        const rawPoints = await adapter?.branchPoints?.().catch(() => []) || [];
        if (rawPoints.length === 0) {
          return rewindViaSessionHistory({
            cb, session, cwd, sessionId, engine, cliSessionId, support,
            action, messageId, index, expectedText, files, cpSet, inGitRepo
          });
        }
        if (action === "list") {
          const points = rawPoints.map((p) => ({ ...p, hasFileCheckpoint: canFiles }));
          return cb?.({ ok: true, support, points });
        }
        const { target, forwardIdx } = matchTargetPoint(rawPoints, { messageId, index, expectedText });
        if (action === "preview") {
          if (files && forwardIdx >= 0 && cpSet.has(forwardIdx) && cwd) {
            const gp = await previewGitCheckpoint(cwd, sessionId, forwardIdx);
            if (gp.ok) return cb?.({ ok: true, support, files: gp.files, filesUnknown: false });
          }
          return cb?.({ ok: true, support, files: [], filesUnknown: false, note: CONVERSATION_ONLY_NOTE });
        }
        if (action === "apply") {
          if (!session) return cb?.({ ok: false, error: "This chat has no CLI to rewind.", support });
          if (session.isTurnRunning) return cb?.({ ok: false, error: "Stop the running turn before rewinding.", support });
          if (!target) {
            return rewindViaSessionHistory({
              cb, session, cwd, sessionId, engine, cliSessionId, support,
              action, messageId, index, expectedText, files, cpSet, inGitRepo
            });
          }
          const preRewindEvents = [...(session.history || [])];
          const fallbackPrefill = rawPoints[forwardIdx]?.preview || rawPoints[forwardIdx]?.text || expectedText || "";
          const done = await adapter?.rewindConversation?.(target);
          if (!done?.rewound) {
            return rewindViaSessionHistory({
              cb, session, cwd, sessionId, engine, cliSessionId, support,
              action, messageId, index, expectedText, files, cpSet, inGitRepo
            });
          }
          let filesRestored = false;
          if (files && forwardIdx >= 0) {
            filesRestored = await restoreTurnFiles({ cwd, sessionId, forwardIdx, cpSet, inGitRepo, preRewindEvents });
          }
          session.reloadFromStore?.(null, forwardIdx >= 0 ? forwardIdx : null);
          session.turnStartedAt = 0;
          session.lastTurnMs = 0;
          return cb?.({
            ok: true,
            support,
            conversation: true,
            prefillText: done.prefillText || fallbackPrefill,
            filesRestored,
            remainingTurns: forwardIdx >= 0 ? forwardIdx : null,
            session: publicSession(session)
          });
        }
      }
      // Prove the id: opencode's DB on one side, claude's transcript (with the uuids) on the other.
      const convId = isClaude
        ? (claudeRewind.findTranscript(cliSessionId) ? cliSessionId : null)
        : rewindable(engine, cliSessionId);
      if (!convId) {
        return rewindViaSessionHistory({
          cb, session, cwd, sessionId, engine, cliSessionId, support,
          action, messageId, index, expectedText, files, cpSet, inGitRepo
        });
      }
      const list = isClaude ? claudeRewind.listRewindPoints : listRewindPoints;
      if (action === "list") {
        const rawPoints = list(convId);
        const points = rawPoints.map((p) => ({ ...p, hasFileCheckpoint: canFiles }));
        if (points.length === 0) {
          return rewindViaSessionHistory({
            cb, session, cwd, sessionId, engine, cliSessionId, support,
            action, messageId, index, expectedText, files, cpSet, inGitRepo
          });
        }
        return cb?.({ ok: true, support, points });
      }
      const targets = list(convId);
      const { target, forwardIdx } = matchTargetPoint(targets, { messageId, index, expectedText });
      logger.debug(`[ai] rewind ${action}: session=${sessionId} ${engine} points=${targets.length} index=${index ?? "-"} → ${target || "UNRESOLVED"}`);
      if (!target) {
        return rewindViaSessionHistory({
          cb, session, cwd, sessionId, engine, cliSessionId, support,
          action, messageId, index, expectedText, files, cpSet, inGitRepo
        });
      }
      if (action === "preview") {
        if (isClaude) {
          const preview = session ? await claudePreview(session, target, { files }) : { ok: true, messageId: target, files: [], filesUnknown: true };
          if (files && preview.filesUnknown && forwardIdx >= 0 && cpSet.has(forwardIdx) && cwd) {
            const gp = await previewGitCheckpoint(cwd, sessionId, forwardIdx);
            if (gp.ok) return cb?.({ ok: true, support, messageId: target, files: gp.files, filesUnknown: false });
          }
          return cb?.({ ok: true, support, ...preview });
        }
        if (files && forwardIdx >= 0 && cpSet.has(forwardIdx) && cwd) {
          const gp = await previewGitCheckpoint(cwd, sessionId, forwardIdx);
          if (gp.ok) return cb?.({ ok: true, support, messageId: target, files: gp.files, filesUnknown: false });
        }
        return cb?.({ ok: true, support, ...(await previewRewind(convId, target, { files })) });
      }
      if (action === "apply") {
        if (!session) {
          return cb?.({ ok: false, error: "This chat has no CLI to rewind.", support });
        }
        if (session.isTurnRunning) {
          return cb?.({ ok: false, error: "Stop the running turn before rewinding.", support });
        }
        const preRewindEvents = [...(session.history || [])];
        const fallbackPrefill = targets[forwardIdx]?.preview || targets[forwardIdx]?.text || expectedText || "";
        const result = isClaude
          ? await claudeApply(session, targets, target, { files })
          : await applyRewind(convId, target, { files });
        if (!result.ok) {
          return rewindViaSessionHistory({
            cb, session, cwd, sessionId, engine, cliSessionId, support,
            action, messageId, index, expectedText, files, cpSet, inGitRepo
          });
        }
        let filesRestored = Boolean(files && isClaude && !result.filesUnknown);
        if (files && !filesRestored && forwardIdx >= 0) {
          filesRestored = await restoreTurnFiles({
            cwd,
            sessionId,
            forwardIdx,
            cpSet,
            inGitRepo,
            preRewindEvents
          });
        }
        const rebuilt = session.reloadFromStore?.(result.leaf || null, forwardIdx >= 0 ? forwardIdx : null);
        logger.debug(`[ai] rewind applied: session=${sessionId} target=${target} leaf=${result.leaf || "-"} rebuiltLog=${rebuilt} filesRestored=${filesRestored}`);
        if (!rebuilt) logger.warn(`[ai] rewind applied but the log did not rebuild: session=${sessionId}`);
        session.turnStartedAt = 0;
        session.lastTurnMs = 0;
        return cb?.({
          ok: true,
          support,
          ...result,
          prefillText: result.prefillText || fallbackPrefill,
          filesRestored,
          remainingTurns: forwardIdx >= 0 ? forwardIdx : null,
          session: publicSession(session)
        });
      }
      cb?.({ ok: false, error: `Unknown rewind action: ${action}`, support });
    } catch (err) {
      logger.error(`[ai] rewind failed: ${err.message}`);
      cb?.({ ok: false, error: err.message });
    }
  });
}
