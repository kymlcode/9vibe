/**
 * Dual-layer cross-provider session ledger & context handoff store.
 *
 * Synthesizes T3 Code's AppThread/ProviderThread separation, ContextHandoffService,
 * ContextHandoffDelivery (2-phase delivery + delta handoff), and RestartContinuation
 * loop guard, together with Herdr's monotonic completion sequence and Erwin's
 * transactional outbox / dispatch fencing:
 *
 *  1. AppThread layer: canonical ordered `turns[]` (`ordinal`, `engine`, `model`,
 *     `userText`, `assistantText`, `tools`, `status`, `dispatchId`), `agentsUsed`,
 *     `selectedEngine`/`selectedModel`/`selectedEffort`, `contextBoundaryOrdinal`,
 *     and monotonic `completionSeq` (increments ONLY on real completed turns).
 *  2. ProviderThread layer: per-engine `{ nativeThreadId, lastSeenTurnOrdinal,
 *     hasCommittedTurns, status }`. Crucially, `hasCommittedTurns` is ONLY true
 *     after a provider actually ran a turn — preventing unmaterialized Codex
 *     `thread/start` IDs from ever failing later with "no rollout found".
 *  3. Delta handoff: returning to a provider with a committed native thread injects
 *     ONLY turns with `ordinal > lastSeenTurnOrdinal` (`delta_since_target_last_seen`),
 *     preserving native prompt cache & tool memory. When native resume fails or
 *     prior delivery is uncertain (crash recovery), upgrades cleanly to
 *     `full_thread_summary`.
 *  4. 2-phase delivery & crash continuity: records `delivery.status`
 *     (`ready` -> `pending` -> `inline` | `delivered`) and `activeDispatch` /
 *     `interruptedDispatch` atomically before spawning/sending so engine switches
 *     or process crashes mid-turn resume seamlessly without losing context.
 */
import fs from "node:fs";
import path from "node:path";
import { PATHS } from "../../lib/constants.js";
import { writeJsonAtomic } from "../../lib/atomicFile.js";

const HANDOFF_TAG_OPEN = "<tao_context_handoff>";
const HANDOFF_TAG_CLOSE = "</tao_context_handoff>";
const MAX_SEGMENTS = 16;
const MAX_EVENTS_PER_SEGMENT = 800;
const MAX_TURNS = 120;
const DEFAULT_HANDOFF_MAX_CHARS = 24_000;
const RECOVERY_WINDOW_MS = 5 * 60 * 1000;
const MAX_RECOVERIES_IN_WINDOW = 3;

const ARCHIVABLE_EVENTS = new Set([
  "user_message",
  "thinking",
  "tool_start",
  "tool_use",
  "tool_child",
  "tool_result",
  "tool_result_child",
  "delta",
  "diff",
  "turn_complete",
  "provider_switched",
  "error"
]);

const CONVERSATION_CONTENT_EVENTS = new Set([
  "user_message",
  "thinking",
  "tool_start",
  "tool_use",
  "tool_child",
  "tool_result",
  "tool_result_child",
  "delta",
  "diff",
  "error"
]);

export function hasConversationEvents(events) {
  if (!Array.isArray(events) || events.length === 0) return false;
  return events.some((ev) => ev && CONVERSATION_CONTENT_EVENTS.has(ev.event));
}

export function normalizeEngineId(raw) {
  if (typeof raw !== "string") return null;
  let value = raw.trim().toLowerCase();
  if (!value) return null;
  if (value.endsWith("-ui")) value = value.slice(0, -3);
  if (value.endsWith(".exe")) value = value.slice(0, -4);
  if (value === "agy") return "antigravity";
  if (value === "claude-code" || value === "claudecode") return "claude";
  if (value === "cursor-agent") return "cursor";
  if (value === "qwen") return "qwen-code";
  if (value === "kiro-cli") return "kiro";
  if (value === "zsh" || value === "bash" || value === "sh" || value === "fish" || value === "login" || value === "tmux" || value === "terminal") {
    return null;
  }
  return value;
}

export function handoffFilePath(sessionId) {
  const safe = String(sessionId || "").replace(/[^a-zA-Z0-9_-]/g, "_");
  return path.join(PATHS.AI_SESSIONS, `handoff-${safe}.json`);
}

function emptyState(sessionId) {
  return {
    version: 2,
    sessionId,
    activeEngine: null,
    selectedModel: "",
    selectedEffort: "",
    selectedMode: "",
    agentsUsed: [],
    providerConversations: {},
    providerThreads: {},
    turns: [],
    nextTurnOrdinal: 1,
    contextBoundaryOrdinal: 0,
    completionSeq: 0,
    activeDispatch: null,
    interruptedDispatch: null,
    recoveryHistory: [],
    segments: [],
    pendingHandoff: null,
    updatedAt: Date.now()
  };
}

function normalizeProviderThreads(rawThreads, legacyConversations = {}) {
  const out = {};
  if (rawThreads && typeof rawThreads === "object") {
    for (const [key, val] of Object.entries(rawThreads)) {
      const eng = normalizeEngineId(key);
      if (!eng || !val || typeof val !== "object") continue;
      out[eng] = {
        nativeThreadId: typeof val.nativeThreadId === "string" && val.nativeThreadId.trim() ? val.nativeThreadId.trim() : null,
        lastSeenTurnOrdinal: Number(val.lastSeenTurnOrdinal) || 0,
        hasCommittedTurns: Boolean(val.hasCommittedTurns),
        status: typeof val.status === "string" ? val.status : "idle",
        updatedAt: Number(val.updatedAt) || Date.now()
      };
    }
  }
  if (legacyConversations && typeof legacyConversations === "object") {
    for (const [key, convId] of Object.entries(legacyConversations)) {
      const eng = normalizeEngineId(key);
      if (!eng || typeof convId !== "string" || !convId.trim()) continue;
      if (!out[eng]) {
        out[eng] = {
          nativeThreadId: convId.trim(),
          lastSeenTurnOrdinal: 0,
          hasCommittedTurns: true,
          status: "idle",
          updatedAt: Date.now()
        };
      } else if (!out[eng].nativeThreadId) {
        out[eng].nativeThreadId = convId.trim();
      }
    }
  }
  return out;
}

export function loadProviderHandoff(sessionId) {
  if (!sessionId) return null;
  try {
    const raw = fs.readFileSync(handoffFilePath(sessionId), "utf8");
    const parsed = JSON.parse(raw);
    if (!parsed || typeof parsed !== "object") return null;
    const providerConversations = parsed.providerConversations && typeof parsed.providerConversations === "object"
      ? { ...parsed.providerConversations }
      : {};
    const turns = Array.isArray(parsed.turns) ? parsed.turns : [];
    const maxOrdinal = turns.reduce((m, t) => Math.max(m, Number(t?.ordinal) || 0), 0);
    return {
      version: 2,
      sessionId,
      activeEngine: normalizeEngineId(parsed.activeEngine),
      selectedModel: typeof parsed.selectedModel === "string" ? parsed.selectedModel : "",
      selectedEffort: typeof parsed.selectedEffort === "string" ? parsed.selectedEffort : "",
      selectedMode: typeof parsed.selectedMode === "string" ? parsed.selectedMode : "",
      agentsUsed: Array.isArray(parsed.agentsUsed)
        ? [...new Set(parsed.agentsUsed.map(normalizeEngineId).filter(Boolean))]
        : [],
      providerConversations,
      providerThreads: normalizeProviderThreads(parsed.providerThreads, providerConversations),
      turns,
      nextTurnOrdinal: Math.max(Number(parsed.nextTurnOrdinal) || 1, maxOrdinal + 1),
      contextBoundaryOrdinal: Number(parsed.contextBoundaryOrdinal) || 0,
      completionSeq: Number(parsed.completionSeq) || 0,
      activeDispatch: parsed.activeDispatch && typeof parsed.activeDispatch === "object"
        ? { ...parsed.activeDispatch }
        : null,
      interruptedDispatch: parsed.interruptedDispatch && typeof parsed.interruptedDispatch === "object"
        ? { ...parsed.interruptedDispatch }
        : null,
      recoveryHistory: Array.isArray(parsed.recoveryHistory)
        ? parsed.recoveryHistory.filter((t) => Number.isFinite(Number(t))).map(Number)
        : [],
      segments: Array.isArray(parsed.segments) ? parsed.segments : [],
      pendingHandoff: parsed.pendingHandoff && typeof parsed.pendingHandoff === "object"
        ? { ...parsed.pendingHandoff }
        : null,
      updatedAt: Number(parsed.updatedAt) || Date.now()
    };
  } catch {
    return null;
  }
}

export function saveProviderHandoff(sessionId, state) {
  if (!sessionId || !state) return false;
  try {
    const next = {
      ...state,
      version: 2,
      sessionId,
      updatedAt: Date.now()
    };
    writeJsonAtomic(handoffFilePath(sessionId), next);
    return true;
  } catch {
    return false;
  }
}

export function clearProviderHandoff(sessionId) {
  if (!sessionId) return;
  try {
    const file = handoffFilePath(sessionId);
    if (fs.existsSync(file)) fs.unlinkSync(file);
  } catch {}
}

export function recordSessionAgentUsed(sessionId, rawAgent, { updateActive = true } = {}) {
  const engine = normalizeEngineId(rawAgent);
  if (!sessionId) return engine ? [engine] : [];
  const state = loadProviderHandoff(sessionId) || emptyState(sessionId);
  let changed = false;
  if (engine && !state.agentsUsed.includes(engine)) {
    state.agentsUsed.push(engine);
    changed = true;
  }
  if (updateActive && engine && state.activeEngine !== engine) {
    state.activeEngine = engine;
    changed = true;
  }
  if (changed) saveProviderHandoff(sessionId, state);
  return [...state.agentsUsed];
}

export function getSessionAgentsUsed(sessionId, fallbacks = []) {
  const ordered = [];
  const seen = new Set();
  const push = (raw) => {
    const norm = normalizeEngineId(raw);
    if (!norm || seen.has(norm)) return;
    seen.add(norm);
    ordered.push(norm);
  };
  const state = sessionId ? loadProviderHandoff(sessionId) : null;
  if (state) {
    // Only providers that actually sent/produced conversation turns belong in `agentsUsed`.
    // Never merge uncommitted lazy-selected `fallbacks` (like a newly selected `session.agent`).
    if (Array.isArray(state.agentsUsed)) {
      for (const a of state.agentsUsed) push(a);
    }
    if (Array.isArray(state.turns)) {
      for (const t of state.turns) {
        if (t?.status !== "failed" || t?.assistantText) push(t?.engine);
      }
    }
    if (Array.isArray(state.segments)) {
      for (const seg of state.segments) {
        if (hasConversationEvents(seg?.events)) push(seg?.engine);
      }
    }
    if (state.providerThreads && typeof state.providerThreads === "object") {
      for (const [eng, thread] of Object.entries(state.providerThreads)) {
        if (thread?.hasCommittedTurns) push(eng);
      }
    }
    return ordered;
  }
  // Legacy sessions without a handoff ledger yet: take ONLY the first valid fallback source
  // (never combine mismatched fallback hints into fake multi-agent stacks).
  for (const fb of fallbacks) {
    if (Array.isArray(fb)) {
      for (const item of fb) push(item);
      if (ordered.length > 0) return ordered;
    } else {
      push(fb);
      if (ordered.length > 0) return ordered;
    }
  }
  return ordered;
}

function isIdOwnedByOtherEngine(state, engine, conversationId) {
  const normEngine = normalizeEngineId(engine);
  const id = typeof conversationId === "string" ? conversationId.trim() : "";
  if (!state || !normEngine || !id) return false;
  for (const [eng, cid] of Object.entries(state.providerConversations || {})) {
    const norm = normalizeEngineId(eng);
    if (norm && norm !== normEngine && cid === id) return true;
  }
  for (const [eng, thread] of Object.entries(state.providerThreads || {})) {
    const norm = normalizeEngineId(eng);
    if (norm && norm !== normEngine && thread?.status !== "invalidated" && thread?.nativeThreadId === id) {
      return true;
    }
  }
  return false;
}

/**
 * Check whether `conversationId` is already owned by a DIFFERENT provider in this session's
 * handoff ledger (prevents cross-engine native ID contamination such as passing Claude's UUID to `agy`).
 */
export function isForeignProviderConversation(sessionId, rawEngine, conversationId) {
  const state = sessionId ? loadProviderHandoff(sessionId) : null;
  return isIdOwnedByOtherEngine(state, rawEngine, conversationId);
}

/**
 * Record a provider's native thread / conversation ID.
 * Passing `committed: false` stores the ID in `providerThreads` without claiming
 * disk rollout persistence yet (prevents resuming an empty Codex `thread/start` ID).
 */
export function recordProviderConversation(sessionId, rawEngine, conversationId, { committed = true, lastSeenTurnOrdinal = null } = {}) {
  const engine = normalizeEngineId(rawEngine);
  const id = typeof conversationId === "string" ? conversationId.trim() : "";
  if (!sessionId || !engine || !id) return;
  const state = loadProviderHandoff(sessionId) || emptyState(sessionId);
  if (isIdOwnedByOtherEngine(state, engine, id)) return;
  const prev = state.providerThreads[engine] || {
    nativeThreadId: null,
    lastSeenTurnOrdinal: 0,
    hasCommittedTurns: false,
    status: "idle",
    updatedAt: Date.now()
  };
  const sameId = prev.nativeThreadId === id;
  const nextCommitted = committed ? true : (sameId ? Boolean(prev.hasCommittedTurns) : false);
  const nextOrdinal = Number.isFinite(Number(lastSeenTurnOrdinal))
    ? Math.max(sameId ? prev.lastSeenTurnOrdinal : 0, Number(lastSeenTurnOrdinal))
    : (sameId ? prev.lastSeenTurnOrdinal : 0);

  let changed = false;
  if (!sameId || prev.hasCommittedTurns !== nextCommitted || prev.lastSeenTurnOrdinal !== nextOrdinal || prev.status === "invalidated") {
    state.providerThreads[engine] = {
      nativeThreadId: id,
      lastSeenTurnOrdinal: nextOrdinal,
      hasCommittedTurns: nextCommitted,
      status: "active",
      updatedAt: Date.now()
    };
    changed = true;
  }
  if (nextCommitted && state.providerConversations[engine] !== id) {
    state.providerConversations[engine] = id;
    changed = true;
  }
  if (nextCommitted && !state.agentsUsed.includes(engine)) {
    state.agentsUsed.push(engine);
    changed = true;
  }
  if (changed) saveProviderHandoff(sessionId, state);
}

export function getProviderConversation(sessionId, rawEngine, { requireCommitted = true } = {}) {
  const engine = normalizeEngineId(rawEngine);
  if (!sessionId || !engine) return null;
  const state = loadProviderHandoff(sessionId);
  if (!state) return null;
  const thread = state.providerThreads?.[engine];
  if (thread) {
    if (thread.status === "invalidated") return null;
    if (requireCommitted && !thread.hasCommittedTurns) return null;
    if (thread.nativeThreadId) return thread.nativeThreadId;
  }
  return state.providerConversations?.[engine] || null;
}

export function clearProviderNativeThread(sessionId, rawEngine) {
  const engine = normalizeEngineId(rawEngine);
  if (!sessionId || !engine) return;
  const state = loadProviderHandoff(sessionId);
  if (!state) return;
  delete state.providerConversations[engine];
  if (state.providerThreads[engine]) {
    state.providerThreads[engine] = {
      ...state.providerThreads[engine],
      nativeThreadId: null,
      hasCommittedTurns: false,
      status: "invalidated",
      updatedAt: Date.now()
    };
  }
  saveProviderHandoff(sessionId, state);
}

/**
 * Zero-latency lazy selection persist (modeled on T3 Code's `useApplyThreadModelPick`),
 * PLUS immediate archival of outgoing conversation events so `getSessionTranscript`,
 * `ai:create`, and `ai:switchProvider` always preserve full cross-provider history
 * without spawning or killing any provider subprocess.
 */
export function recordSelectionOnly(sessionId, {
  fromEngine = null,
  fromModel = "",
  fromConversationId = null,
  fromEvents = [],
  toEngine,
  model = "",
  effort = "",
  mode = ""
} = {}) {
  const prevEngine = normalizeEngineId(fromEngine);
  const nextEngine = normalizeEngineId(toEngine);
  if (!sessionId || !nextEngine) return null;
  const state = loadProviderHandoff(sessionId) || emptyState(sessionId);

  // Archive outgoing turns immediately (pure in-memory/disk JSON — 0 subprocesses)
  // so switching providers never loses prior conversation in Chat UI or transcripts.
  // Only providers that ACTUALLY sent/produced conversation turns are recorded in `agentsUsed`;
  // merely selecting `toEngine` without sending a message must NOT add its logo!
  if (prevEngine && prevEngine !== nextEngine) {
    const archivedEvents = compactArchivableEvents(fromEvents, prevEngine, fromModel);
    const prevProducedConversation = archivedEvents.length > 0 && hasConversationEvents(archivedEvents);
    const prevHasCommittedTurns = Boolean(state.providerThreads[prevEngine]?.hasCommittedTurns);
    if ((prevProducedConversation || prevHasCommittedTurns) && !state.agentsUsed.includes(prevEngine)) {
      state.agentsUsed.push(prevEngine);
    }
    if (prevProducedConversation) {
      const lastSeg = state.segments[state.segments.length - 1];
      const lastKey = lastSeg && lastSeg.engine === prevEngine
        ? JSON.stringify(lastSeg.events.slice(-2).map((e) => [e.event, e.data?.text || ""]))
        : "";
      const curKey = JSON.stringify(archivedEvents.slice(-2).map((e) => [e.event, e.data?.text || ""]));
      if (!lastSeg || lastKey !== curKey) {
        state.segments.push({
          engine: prevEngine,
          model: fromModel || "",
          conversationId: fromConversationId || null,
          archivedAt: Date.now(),
          events: archivedEvents
        });
        if (state.segments.length > MAX_SEGMENTS) {
          state.segments = state.segments.slice(-MAX_SEGMENTS);
        }
      }
      syncTurnsFromArchivedEvents(state, archivedEvents, prevEngine, fromModel);
    }
    if (fromConversationId && !isIdOwnedByOtherEngine(state, prevEngine, fromConversationId)) {
      const prevThread = state.providerThreads[prevEngine];
      const hasTurns = prevProducedConversation || Boolean(prevThread?.hasCommittedTurns);
      if (hasTurns) {
        state.providerConversations[prevEngine] = fromConversationId;
        state.providerThreads[prevEngine] = {
          nativeThreadId: fromConversationId,
          lastSeenTurnOrdinal: Math.max(prevThread?.lastSeenTurnOrdinal || 0, (state.nextTurnOrdinal || 1) - 1),
          hasCommittedTurns: true,
          status: "idle",
          updatedAt: Date.now()
        };
      }
    }
  }

  state.activeEngine = nextEngine;
  if (typeof model === "string") state.selectedModel = model.split("\t")[0].trim();
  if (typeof effort === "string") state.selectedEffort = effort.trim();
  if (typeof mode === "string" && mode.trim()) state.selectedMode = mode.trim();
  saveProviderHandoff(sessionId, state);
  return {
    state,
    agentsUsed: [...state.agentsUsed],
    archivedTimeline: flattenArchivedSegments(state.segments)
  };
}

/**
 * Record the start of a canonical AppThread turn & transactional activeDispatch.
 */
export function recordTurnStart(sessionId, {
  engine,
  model = "",
  userText = "",
  nativeThreadId = null,
  dispatchId = null
} = {}) {
  const normEngine = normalizeEngineId(engine);
  if (!sessionId || !normEngine) return null;
  const state = loadProviderHandoff(sessionId) || emptyState(sessionId);
  const cleanUser = stripInlineHandoffContext(String(userText || "").trim());
  const ordinal = state.nextTurnOrdinal || 1;
  state.nextTurnOrdinal = ordinal + 1;

  const turn = {
    ordinal,
    engine: normEngine,
    model: String(model || "").trim(),
    userText: cleanUser.slice(0, 4000),
    assistantText: "",
    tools: [],
    status: "running",
    dispatchId: dispatchId || null,
    startedAt: Date.now(),
    completedAt: null,
    error: null
  };
  state.turns.push(turn);
  if (state.turns.length > MAX_TURNS) {
    state.turns = state.turns.slice(-MAX_TURNS);
  }
  if (!state.agentsUsed.includes(normEngine)) {
    state.agentsUsed.push(normEngine);
  }
  state.activeEngine = normEngine;
  state.activeDispatch = {
    dispatchId: dispatchId || `turn-${ordinal}`,
    ordinal,
    engine: normEngine,
    model: turn.model,
    prompt: cleanUser.slice(0, 1200),
    status: "running",
    startedAt: turn.startedAt
  };

  // Keep `hasCommittedTurns` and `lastSeenTurnOrdinal` unchanged until the turn genuinely
  // completes (`recordTurnComplete` with `!isError`), matching T3 Code's ContextHandoffDelivery:
  // a failed/refused turn must NEVER claim the provider committed or saw the handoff context!
  const prevThread = state.providerThreads[normEngine] || {
    nativeThreadId: null,
    lastSeenTurnOrdinal: 0,
    hasCommittedTurns: false,
    status: "active",
    updatedAt: Date.now()
  };
  const candidateId = (typeof nativeThreadId === "string" && nativeThreadId.trim())
    ? nativeThreadId.trim()
    : null;
  const safeCandidateId = candidateId && !isIdOwnedByOtherEngine(state, normEngine, candidateId)
    ? candidateId
    : null;
  const resolvedNativeId = safeCandidateId || prevThread.nativeThreadId || null;
  state.providerThreads[normEngine] = {
    nativeThreadId: resolvedNativeId,
    lastSeenTurnOrdinal: prevThread.lastSeenTurnOrdinal || 0,
    hasCommittedTurns: Boolean(prevThread.hasCommittedTurns),
    status: "active",
    updatedAt: Date.now()
  };

  saveProviderHandoff(sessionId, state);
  return { ordinal, dispatchId: state.activeDispatch.dispatchId, state };
}

/**
 * Record completion of a canonical AppThread turn. Increments Herdr-style monotonic
 * `completionSeq` ONLY on real completed turns (never on startup, switch, or failure).
 */
export function recordTurnComplete(sessionId, {
  engine,
  model = "",
  assistantText = "",
  tools = [],
  nativeThreadId = null,
  dispatchId = null,
  isError = false,
  error = null
} = {}) {
  const normEngine = normalizeEngineId(engine);
  if (!sessionId || !normEngine) return null;
  const state = loadProviderHandoff(sessionId) || emptyState(sessionId);

  // Fence stale completions from a superseded dispatch.
  if (dispatchId && state.activeDispatch?.dispatchId && state.activeDispatch.dispatchId !== dispatchId) {
    return { fenced: true, completionSeq: state.completionSeq };
  }

  let turn = null;
  for (let i = state.turns.length - 1; i >= 0; i--) {
    const candidate = state.turns[i];
    if (dispatchId && candidate.dispatchId === dispatchId) {
      turn = candidate;
      break;
    }
    if (!dispatchId && candidate.engine === normEngine && candidate.status === "running") {
      turn = candidate;
      break;
    }
  }

  const now = Date.now();
  if (turn) {
    if (assistantText) turn.assistantText = String(assistantText).trim().slice(0, 6000);
    if (Array.isArray(tools) && tools.length > 0) turn.tools = tools.slice(0, 12);
    if (model) turn.model = String(model).trim();
    turn.status = isError ? "failed" : "completed";
    turn.completedAt = now;
    turn.error = isError ? String(error || "Turn failed") : null;
  }

  const latestOrdinal = turn?.ordinal || Math.max(0, (state.nextTurnOrdinal || 1) - 1);
  const prevThread = state.providerThreads[normEngine] || {
    nativeThreadId: null,
    lastSeenTurnOrdinal: 0,
    hasCommittedTurns: false,
    status: "idle",
    updatedAt: now
  };
  const candidateId = (typeof nativeThreadId === "string" && nativeThreadId.trim())
    ? nativeThreadId.trim()
    : null;
  const safeCandidateId = candidateId && !isIdOwnedByOtherEngine(state, normEngine, candidateId)
    ? candidateId
    : null;
  const resolvedNativeId = safeCandidateId || prevThread.nativeThreadId || null;

  if (isError) {
    // T3 Code `unsent` semantics: a failed turn did NOT commit the native thread or consume
    // the handoff — preserve prior `hasCommittedTurns`/`lastSeenTurnOrdinal` and re-arm any
    // in-flight `pendingHandoff` so the very next retry delivers full context cleanly!
    state.providerThreads[normEngine] = {
      ...prevThread,
      nativeThreadId: prevThread.hasCommittedTurns ? prevThread.nativeThreadId : null,
      status: "idle",
      updatedAt: now
    };
    if (!prevThread.hasCommittedTurns && !assistantText) {
      const hasOtherConversedTurn = state.turns.some((t) => t.engine === normEngine && (t.status === "completed" || Boolean(t.assistantText)))
        || state.segments.some((seg) => normalizeEngineId(seg.engine) === normEngine && hasConversationEvents(seg.events));
      if (!hasOtherConversedTurn) {
        state.agentsUsed = state.agentsUsed.filter((a) => a !== normEngine);
      }
    }
    const failedDispatchId = dispatchId || turn?.dispatchId || null;
    const isSameDelivery = Boolean(
      failedDispatchId && state.pendingHandoff?.delivery?.dispatchId === failedDispatchId
    );
    if (
      state.pendingHandoff
      && normalizeEngineId(state.pendingHandoff.toEngine) === normEngine
      && (!state.pendingHandoff.deliveredAt || isSameDelivery || !prevThread.hasCommittedTurns)
    ) {
      state.pendingHandoff = {
        ...state.pendingHandoff,
        delivered: false,
        deliveredAt: null,
        delivery: {
          ...(state.pendingHandoff.delivery || {}),
          status: "ready",
          dispatchId: null,
          updatedAt: now
        }
      };
    }
  } else {
    state.providerThreads[normEngine] = {
      nativeThreadId: resolvedNativeId,
      lastSeenTurnOrdinal: Math.max(prevThread.lastSeenTurnOrdinal || 0, latestOrdinal),
      hasCommittedTurns: true,
      status: "idle",
      updatedAt: now
    };
    if (resolvedNativeId) {
      state.providerConversations[normEngine] = resolvedNativeId;
    }
    if (state.pendingHandoff && normalizeEngineId(state.pendingHandoff.toEngine) === normEngine) {
      state.pendingHandoff = {
        ...state.pendingHandoff,
        delivered: true,
        deliveredAt: now,
        delivery: {
          ...(state.pendingHandoff.delivery || {}),
          status: "delivered",
          nativeThreadId: resolvedNativeId || state.pendingHandoff.delivery?.nativeThreadId || null,
          updatedAt: now
        }
      };
    }
    state.interruptedDispatch = null;
    state.completionSeq = (Number(state.completionSeq) || 0) + 1;
  }

  state.activeDispatch = null;
  saveProviderHandoff(sessionId, state);
  return { fenced: false, completionSeq: state.completionSeq, ordinal: latestOrdinal };
}

/**
 * Record an unexpected mid-turn crash / interruption so the next turn (on the same
 * or a different provider) automatically receives crash-recovery context.
 */
export function recordTurnInterrupted(sessionId, {
  engine,
  reason = "Provider process exited unexpectedly",
  dispatchId = null,
  partialAssistantText = ""
} = {}) {
  const normEngine = normalizeEngineId(engine);
  if (!sessionId) return null;
  const state = loadProviderHandoff(sessionId);
  if (!state) return null;
  if (dispatchId && state.activeDispatch?.dispatchId && state.activeDispatch.dispatchId !== dispatchId) {
    return null;
  }
  const now = Date.now();
  let interruptedTurn = null;
  for (let i = state.turns.length - 1; i >= 0; i--) {
    if (state.turns[i].status === "running") {
      interruptedTurn = state.turns[i];
      interruptedTurn.status = "interrupted";
      interruptedTurn.completedAt = now;
      interruptedTurn.error = String(reason || "Interrupted");
      if (partialAssistantText) {
        interruptedTurn.assistantText = String(partialAssistantText).trim().slice(0, 6000);
      }
      break;
    }
  }
  state.interruptedDispatch = {
    dispatchId: state.activeDispatch?.dispatchId || dispatchId || null,
    ordinal: interruptedTurn?.ordinal || state.activeDispatch?.ordinal || null,
    engine: normEngine || state.activeDispatch?.engine || state.activeEngine || "",
    prompt: state.activeDispatch?.prompt || interruptedTurn?.userText || "",
    reason: String(reason || "Interrupted"),
    interruptedAt: now
  };
  state.activeDispatch = null;
  // Leave pendingHandoff delivery as "pending" if it was never confirmed delivered,
  // triggering automatic uncertain-delivery fallback on next prompt.
  if (state.pendingHandoff?.delivery?.status === "inline") {
    state.pendingHandoff = {
      ...state.pendingHandoff,
      delivered: false,
      delivery: {
        ...state.pendingHandoff.delivery,
        status: "pending",
        updatedAt: now
      }
    };
  }
  saveProviderHandoff(sessionId, state);
  return state.interruptedDispatch;
}

/**
 * T3 Code RestartContinuation loop guard: cap auto-recovery attempts to 3 within 5 min.
 */
export function canAutoRecoverCrash(sessionId, now = Date.now()) {
  if (!sessionId) return true;
  const state = loadProviderHandoff(sessionId);
  if (!state) return true;
  const recent = (state.recoveryHistory || []).filter((ts) => (now - ts) < RECOVERY_WINDOW_MS);
  return recent.length < MAX_RECOVERIES_IN_WINDOW;
}

export function recordAutoRecoveryAttempt(sessionId, now = Date.now()) {
  if (!sessionId) return false;
  const state = loadProviderHandoff(sessionId) || emptyState(sessionId);
  const recent = (state.recoveryHistory || []).filter((ts) => (now - ts) < RECOVERY_WINDOW_MS);
  if (recent.length >= MAX_RECOVERIES_IN_WINDOW) return false;
  recent.push(now);
  state.recoveryHistory = recent;
  saveProviderHandoff(sessionId, state);
  return true;
}

export function bumpContextBoundary(sessionId) {
  if (!sessionId) return;
  const state = loadProviderHandoff(sessionId);
  if (!state) return;
  state.contextBoundaryOrdinal = Math.max(0, (state.nextTurnOrdinal || 1) - 1);
  state.pendingHandoff = null;
  state.interruptedDispatch = null;
  saveProviderHandoff(sessionId, state);
}

/**
 * Strip the injected handoff wrapper from a user message recovered from a CLI's
 * on-disk transcript so the user timeline stays clean across restarts.
 */
export function stripInlineHandoffContext(text) {
  if (typeof text !== "string" || !text.includes(HANDOFF_TAG_OPEN)) return text;
  const start = text.indexOf(HANDOFF_TAG_OPEN);
  const end = text.indexOf(HANDOFF_TAG_CLOSE, start);
  if (start === -1 || end === -1) return text;
  const before = text.slice(0, start).trim();
  const after = text.slice(end + HANDOFF_TAG_CLOSE.length).trim();
  if (before && after) return `${before}\n\n${after}`;
  return after || before;
}

/**
 * Wrap the user's message with compact prior conversation context for the newly
 * selected provider (modeled on T3 Code's `withInlineContext`).
 */
export function withInlineContext(handoffSummary, userMessage) {
  const summary = String(handoffSummary || "").trim();
  const message = String(userMessage || "");
  if (!summary) return message;
  return `${HANDOFF_TAG_OPEN}\n${summary}\n${HANDOFF_TAG_CLOSE}\n\n${message}`;
}

function summarizeToolCall(data) {
  const name = String(data?.name || "tool");
  const input = data?.input;
  if (!input || typeof input !== "object") return name;
  const detail = input.file_path || input.path || input.Path || input.command || input.CommandLine || input.query || "";
  const clean = typeof detail === "string" ? detail.trim().replace(/\s+/g, " ").slice(0, 120) : "";
  return clean ? `${name}(${clean})` : name;
}

function extractTurnsFromEvents(events, fallbackEngine = "") {
  if (!Array.isArray(events) || events.length === 0) return [];
  const turns = [];
  let current = null;
  let assistantChunks = [];

  const flush = () => {
    if (!current) return;
    const reply = assistantChunks.join("").trim();
    if (reply) current.assistantText = reply;
    if (current.userText || current.assistantText || current.tools.length > 0) {
      turns.push(current);
    }
    current = null;
    assistantChunks = [];
  };

  for (const ev of events) {
    if (!ev || !ev.event) continue;
    const d = ev.data || {};
    if (ev.event === "user_message") {
      flush();
      const text = stripInlineHandoffContext(String(d.text || "").trim());
      if (!text) continue;
      current = {
        engine: normalizeEngineId(d._engine) || normalizeEngineId(fallbackEngine) || "",
        userText: text,
        assistantText: "",
        tools: [],
        status: "completed"
      };
    } else if (ev.event === "delta") {
      if (typeof d.text === "string" && d.text) {
        if (!current) current = { engine: normalizeEngineId(fallbackEngine) || "", userText: "", assistantText: "", tools: [], status: "completed" };
        // Separate distinct assistant message blocks inside one user turn with a blank line
        // without splitting one user prompt into multiple fractured orphan turns!
        if (assistantChunks.length > 0 && current._sawIntermediateComplete) {
          assistantChunks.push("\n\n");
          current._sawIntermediateComplete = false;
        }
        assistantChunks.push(d.text);
      }
    } else if (ev.event === "tool_start" || ev.event === "tool_use") {
      if (!current) current = { engine: normalizeEngineId(fallbackEngine) || "", userText: "", assistantText: "", tools: [], status: "completed" };
      if (current.tools.length < 8) current.tools.push(summarizeToolCall(d));
    } else if (ev.event === "turn_complete") {
      // Claude/Codex transcripts emit `turn_complete` after intermediate assistant/tool steps
      // within a single user turn; keep accumulating until the next `user_message`.
      if (current && assistantChunks.length > 0) {
        current._sawIntermediateComplete = true;
      }
    }
  }
  flush();
  return turns.map(({ _sawIntermediateComplete, ...rest }) => rest);
}

function renderTurnsDigest(turns, {
  fromEngine = "",
  toEngine = "",
  cwd = "",
  strategy = "full_thread_summary",
  interruptedDispatch = null,
  maxChars = DEFAULT_HANDOFF_MAX_CHARS
} = {}) {
  if (!Array.isArray(turns) || turns.length === 0) {
    if (!interruptedDispatch) return "";
  }

  const isDelta = strategy === "delta_since_target_last_seen";
  const headerLines = [
    isDelta
      ? "Conversation delta handoff: while this thread used another AI provider, the following new turn(s) occurred in the same workspace."
      : "Conversation handoff: this session was seamlessly switched from another AI provider in the same workspace.",
    fromEngine && toEngine ? `Previous provider: ${fromEngine} → Current provider: ${toEngine}.` : null,
    cwd ? `Working directory: ${cwd}` : null,
    interruptedDispatch
      ? `Recovery note: the previous turn on ${interruptedDispatch.engine || "the prior provider"} was interrupted (${interruptedDispatch.reason || "process exited"}) while working on: "${String(interruptedDispatch.prompt || "").slice(0, 240)}". Continue smoothly from where it stopped.`
      : null,
    "Continue helping the user seamlessly with full awareness of the prior turns below. Do not mention this handoff wrapper unless asked."
  ].filter(Boolean);

  const sectionTitle = isDelta ? "### Turns Since Your Last Reply" : "### Prior Conversation";
  const header = headerLines.join("\n") + `\n\n${sectionTitle}\n`;
  if (!Array.isArray(turns) || turns.length === 0) return header.trim();

  const budget = Math.max(2000, maxChars - header.length);
  const formatted = turns.map((t, idx) => {
    const parts = [];
    const turnNum = t.ordinal || (idx + 1);
    const tag = t.engine ? ` [${t.engine}]` : "";
    const statusNote = t.status === "interrupted" ? " [interrupted]" : t.status === "failed" ? " [failed]" : "";
    if (t.userText) parts.push(`User (Turn ${turnNum}): ${String(t.userText).slice(0, 2000)}`);
    if (Array.isArray(t.tools) && t.tools.length > 0) parts.push(`Tools used: ${t.tools.join(", ")}`);
    if (t.assistantText) parts.push(`Assistant${tag}${statusNote}: ${String(t.assistantText).slice(0, 3200)}`);
    else if (statusNote) parts.push(`Assistant${tag}${statusNote}: ${t.error || "no reply before interruption"}`);
    return parts.join("\n");
  });

  // Port of T3 Code `handoffBudget.ts#selectHistory`: always prioritize the newest turn,
  // newest assistant reply, and the opening user turn anchor, then fill newest-to-oldest.
  const selected = new Set();
  let used = 0;
  const tryAdd = (index) => {
    if (index < 0 || index >= formatted.length || selected.has(index)) return;
    const extra = formatted[index].length + 2;
    if (selected.size > 0 && used + extra > budget) return;
    selected.add(index);
    used += extra;
  };
  let lastUserIdx = -1;
  let lastAssistantIdx = -1;
  let firstUserIdx = -1;
  for (let i = 0; i < turns.length; i++) {
    if (turns[i].userText) {
      if (firstUserIdx === -1) firstUserIdx = i;
      lastUserIdx = i;
    }
    if (turns[i].assistantText) lastAssistantIdx = i;
  }
  tryAdd(formatted.length - 1);
  tryAdd(lastUserIdx);
  tryAdd(lastAssistantIdx);
  tryAdd(firstUserIdx);
  for (let i = formatted.length - 1; i >= 0; i--) tryAdd(i);

  const keptIndices = [...selected].sort((a, b) => a - b);
  const kept = keptIndices.map((i) => formatted[i]);
  const omitted = formatted.length - kept.length;
  const note = omitted > 0 ? `[${omitted} earlier turn(s) omitted for brevity]\n\n` : "";
  return `${header}${note}${kept.join("\n\n")}`.trim();
}

/**
 * Build a bounded markdown digest of prior conversation turns for cross-provider
 * handoff (modeled on T3 Code's `renderHistory` in ContextHandoffDelivery.ts).
 */
export function buildHandoffContext(events, { fromEngine = "", toEngine = "", cwd = "", maxChars = DEFAULT_HANDOFF_MAX_CHARS } = {}) {
  const turns = extractTurnsFromEvents(events, fromEngine);
  if (turns.length === 0) return "";
  return renderTurnsDigest(turns, { fromEngine, toEngine, cwd, strategy: "full_thread_summary", maxChars });
}

function compactArchivableEvents(events, engine, model) {
  if (!Array.isArray(events) || events.length === 0) return [];
  const out = [];
  for (const ev of events) {
    if (!ev || !ARCHIVABLE_EVENTS.has(ev.event)) continue;
    if (ev._archivedSegment || ev.data?._archivedSegment) continue;
    let data = ev.data && typeof ev.data === "object" ? { ...ev.data } : {};
    if (ev.event === "user_message" && typeof data.text === "string") {
      data.text = stripInlineHandoffContext(data.text);
    }
    if (engine && !data._engine) data._engine = engine;
    if (model && !data._model && (ev.event === "delta" || ev.event === "turn_complete")) {
      data._model = model;
    }
    const last = out[out.length - 1];
    if (last && last.event === ev.event && (ev.event === "delta" || ev.event === "thinking")) {
      last.data = { ...last.data, text: `${last.data?.text || ""}${data.text || ""}` };
    } else {
      out.push({
        event: ev.event,
        data,
        timestamp: ev.timestamp || Date.now()
      });
    }
  }
  return out.length > MAX_EVENTS_PER_SEGMENT ? out.slice(-MAX_EVENTS_PER_SEGMENT) : out;
}

/**
 * Sync canonical `state.turns` from newly archived events when turns weren't already
 * recorded via `recordTurnStart` / `recordTurnComplete` (e.g., PTY-backed turns or unit tests).
 */
function syncTurnsFromArchivedEvents(state, archivedEvents, engine, model) {
  const extracted = extractTurnsFromEvents(archivedEvents, engine);
  if (extracted.length === 0) return;
  const existingKeys = new Set(
    state.turns.map((t) => `${normalizeEngineId(t.engine) || ""}|${String(t.userText || "").trim()}`)
  );
  let lastAddedOrdinal = 0;
  for (const t of extracted) {
    const tEngine = normalizeEngineId(t.engine) || normalizeEngineId(engine) || "";
    const key = `${tEngine}|${String(t.userText || "").trim()}`;
    if (t.userText && existingKeys.has(key)) {
      // Update assistant text if previously empty on an in-flight turn.
      const match = [...state.turns].reverse().find(
        (cand) => (normalizeEngineId(cand.engine) || "") === tEngine && String(cand.userText || "").trim() === String(t.userText || "").trim()
      );
      if (match && !match.assistantText && t.assistantText) {
        match.assistantText = t.assistantText.slice(0, 6000);
        if (t.tools.length) match.tools = t.tools.slice(0, 12);
        match.status = "completed";
      }
      if (match) lastAddedOrdinal = Math.max(lastAddedOrdinal, match.ordinal);
      continue;
    }
    const ordinal = state.nextTurnOrdinal || 1;
    state.nextTurnOrdinal = ordinal + 1;
    state.turns.push({
      ordinal,
      engine: tEngine,
      model: String(model || "").trim(),
      userText: String(t.userText || "").slice(0, 4000),
      assistantText: String(t.assistantText || "").slice(0, 6000),
      tools: Array.isArray(t.tools) ? t.tools.slice(0, 12) : [],
      status: "completed",
      dispatchId: null,
      startedAt: Date.now(),
      completedAt: Date.now(),
      error: null
    });
    existingKeys.add(key);
    lastAddedOrdinal = ordinal;
  }
  if (state.turns.length > MAX_TURNS) {
    state.turns = state.turns.slice(-MAX_TURNS);
  }
  if (engine && lastAddedOrdinal > 0) {
    const prev = state.providerThreads[engine] || {
      nativeThreadId: state.providerConversations[engine] || null,
      lastSeenTurnOrdinal: 0,
      hasCommittedTurns: false,
      status: "idle",
      updatedAt: Date.now()
    };
    state.providerThreads[engine] = {
      ...prev,
      lastSeenTurnOrdinal: Math.max(prev.lastSeenTurnOrdinal || 0, lastAddedOrdinal),
      hasCommittedTurns: true,
      updatedAt: Date.now()
    };
  }
}

/**
 * Plan cross-provider handoff & native thread resume strategy right before materializing
 * `targetEngine` (T3 Code's `ContextHandoffService.planHandoff` + `prepareProviderSwitch`).
 */
export function planProviderHandoffForPrompt(sessionId, {
  fromEngine = null,
  fromModel = "",
  fromConversationId = null,
  fromEvents = [],
  toEngine,
  toModel = "",
  cwd = "",
  forceFullSummary = false
} = {}) {
  const prevEngine = normalizeEngineId(fromEngine);
  const nextEngine = normalizeEngineId(toEngine);
  const state = loadProviderHandoff(sessionId) || emptyState(sessionId);

  const archivedEvents = compactArchivableEvents(fromEvents, prevEngine, fromModel);
  const prevProducedConversation = archivedEvents.length > 0 && hasConversationEvents(archivedEvents);
  const prevHasCommittedTurns = Boolean(prevEngine && state.providerThreads[prevEngine]?.hasCommittedTurns);

  if (prevEngine && (prevProducedConversation || prevHasCommittedTurns) && !state.agentsUsed.includes(prevEngine)) {
    state.agentsUsed.push(prevEngine);
  }

  if (prevProducedConversation) {
    // Avoid duplicating an identical trailing segment if already archived.
    const lastSeg = state.segments[state.segments.length - 1];
    const lastKey = lastSeg && lastSeg.engine === (prevEngine || "")
      ? JSON.stringify(lastSeg.events.slice(-2).map((e) => [e.event, e.data?.text || ""]))
      : "";
    const curKey = JSON.stringify(archivedEvents.slice(-2).map((e) => [e.event, e.data?.text || ""]));
    if (!lastSeg || lastKey !== curKey) {
      state.segments.push({
        engine: prevEngine || "",
        model: fromModel || "",
        conversationId: fromConversationId || null,
        archivedAt: Date.now(),
        events: archivedEvents
      });
      if (state.segments.length > MAX_SEGMENTS) {
        state.segments = state.segments.slice(-MAX_SEGMENTS);
      }
    }
    syncTurnsFromArchivedEvents(state, archivedEvents, prevEngine, fromModel);
  }

  // Only record outgoing native conversation ID as resumable if that provider actually
  // committed turns (never poison `providerConversations.codex` with an empty `thread/start` ID
  // or a foreign ID already owned by another engine).
  if (prevEngine && fromConversationId && !isIdOwnedByOtherEngine(state, prevEngine, fromConversationId)) {
    const prevThread = state.providerThreads[prevEngine];
    const hasTurns = prevProducedConversation || Boolean(prevThread?.hasCommittedTurns);
    if (hasTurns) {
      state.providerConversations[prevEngine] = fromConversationId;
      state.providerThreads[prevEngine] = {
        nativeThreadId: fromConversationId,
        lastSeenTurnOrdinal: Math.max(prevThread?.lastSeenTurnOrdinal || 0, (state.nextTurnOrdinal || 1) - 1),
        hasCommittedTurns: true,
        status: "idle",
        updatedAt: Date.now()
      };
    } else {
      state.providerThreads[prevEngine] = {
        nativeThreadId: fromConversationId,
        lastSeenTurnOrdinal: prevThread?.lastSeenTurnOrdinal || 0,
        hasCommittedTurns: false,
        status: "idle",
        updatedAt: Date.now()
      };
    }
  }

  const allPriorEvents = flattenArchivedSegments(state.segments);
  const boundary = Number(state.contextBoundaryOrdinal) || 0;
  const eligibleTurns = state.turns.filter((t) => (Number(t.ordinal) || 0) > boundary);

  const targetThread = nextEngine ? state.providerThreads[nextEngine] : null;
  const uncertainDelivery = Boolean(
    state.pendingHandoff &&
    normalizeEngineId(state.pendingHandoff.toEngine) === nextEngine &&
    state.pendingHandoff.delivery?.status === "pending"
  );
  const canResumeNative = Boolean(
    !forceFullSummary &&
    !uncertainDelivery &&
    targetThread &&
    targetThread.status !== "invalidated" &&
    targetThread.hasCommittedTurns &&
    targetThread.nativeThreadId
  );

  const resumeConversationId = canResumeNative ? targetThread.nativeThreadId : null;
  let strategy = "full_thread_summary";
  let turnsForDigest = eligibleTurns;

  if (canResumeNative && eligibleTurns.length > 0) {
    const lastSeen = Math.max(boundary, Number(targetThread.lastSeenTurnOrdinal) || 0);
    const deltaTurns = eligibleTurns.filter((t) => (Number(t.ordinal) || 0) > lastSeen);
    strategy = "delta_since_target_last_seen";
    turnsForDigest = deltaTurns;
  }

  let summary = "";
  if (turnsForDigest.length > 0 || state.interruptedDispatch) {
    summary = renderTurnsDigest(turnsForDigest, {
      fromEngine: prevEngine || "",
      toEngine: nextEngine || "",
      cwd,
      strategy,
      interruptedDispatch: state.interruptedDispatch
    });
  } else if (!canResumeNative && allPriorEvents.length > 0) {
    summary = buildHandoffContext(allPriorEvents, {
      fromEngine: prevEngine || "",
      toEngine: nextEngine || "",
      cwd
    });
  }

  const coveredFromOrdinal = turnsForDigest.length > 0 ? (turnsForDigest[0].ordinal || 0) : 0;
  const coveredToOrdinal = turnsForDigest.length > 0 ? (turnsForDigest[turnsForDigest.length - 1].ordinal || 0) : 0;

  state.activeEngine = nextEngine || state.activeEngine;
  if (toModel) state.selectedModel = String(toModel).split("\t")[0].trim();
  state.pendingHandoff = summary
    ? {
        fromEngine: prevEngine || "",
        toEngine: nextEngine || "",
        toModel: toModel || "",
        strategy,
        coveredFromOrdinal,
        coveredToOrdinal,
        summary,
        createdAt: Date.now(),
        delivered: false,
        delivery: {
          status: "ready",
          nativeThreadId: resumeConversationId,
          dispatchId: null,
          updatedAt: Date.now()
        }
      }
    : null;

  saveProviderHandoff(sessionId, state);
  return {
    state,
    agentsUsed: [...state.agentsUsed],
    resumeConversationId,
    strategy,
    coveredFromOrdinal,
    coveredToOrdinal,
    summary,
    archivedTimeline: allPriorEvents,
    hasPendingHandoff: Boolean(state.pendingHandoff)
  };
}

/**
 * Backward-compatible alias used by existing callers/tests.
 */
export function prepareProviderSwitch(sessionId, opts) {
  return planProviderHandoffForPrompt(sessionId, opts);
}

/**
 * Port of T3 Code `ProviderTurnStartService` turn-start handoff check:
 * Evaluates on EVERY prompt dispatch (even when `ai:create` spawned the session before `ai:prompt`!)
 * whether `targetEngine` is missing prior AppThread turns (either fresh native thread -> `full_thread_summary`,
 * or committed native thread behind `lastSeenTurnOrdinal` -> `delta_since_target_last_seen`), and ensures
 * `state.pendingHandoff` is populated before `consumePendingHandoff` runs.
 */
export function ensureTurnHandoffPlan(sessionId, {
  targetEngine,
  targetModel = "",
  nativeThreadId = null,
  cwd = "",
  liveEvents = [],
  forceFullSummary = false
} = {}) {
  const normTarget = normalizeEngineId(targetEngine);
  if (!sessionId || !normTarget) return { hasPendingHandoff: false, summary: "", strategy: null };
  const state = loadProviderHandoff(sessionId);
  if (!state) return { hasPendingHandoff: false, summary: "", strategy: null };

  // If a ready/pending handoff already exists for this exact target engine and wasn't delivered yet,
  // keep it unless `forceFullSummary` demands upgrading a delta handoff to full summary.
  if (
    !forceFullSummary &&
    state.pendingHandoff &&
    normalizeEngineId(state.pendingHandoff.toEngine) === normTarget &&
    (!state.pendingHandoff.delivered || state.pendingHandoff.delivery?.status === "pending") &&
    String(state.pendingHandoff.summary || "").trim()
  ) {
    return {
      hasPendingHandoff: true,
      strategy: state.pendingHandoff.strategy,
      summary: state.pendingHandoff.summary,
      state
    };
  }

  // Ensure archived segments are reflected in canonical `turns[]` (handles legacy v1 handoff files).
  const allPriorEvents = flattenArchivedSegments(state.segments);
  if (state.turns.length === 0 && allPriorEvents.length > 0) {
    syncTurnsFromArchivedEvents(state, allPriorEvents, state.segments.at(-1)?.engine || "", "");
  }
  if (Array.isArray(liveEvents) && liveEvents.length > 0) {
    const nonArchivedLive = liveEvents.filter((ev) => !ev?._archivedSegment && !ev?.data?._archivedSegment);
    if (hasConversationEvents(nonArchivedLive)) {
      syncTurnsFromArchivedEvents(state, compactArchivableEvents(nonArchivedLive, normTarget, targetModel), normTarget, targetModel);
    }
  }

  const boundary = Number(state.contextBoundaryOrdinal) || 0;
  // Exclude failed empty turns so a failed prior attempt never obscures real prior context.
  const eligibleTurns = state.turns.filter((t) =>
    (Number(t.ordinal) || 0) > boundary &&
    t.status !== "failed" &&
    (Boolean(t.userText) || Boolean(t.assistantText) || (Array.isArray(t.tools) && t.tools.length > 0))
  );
  if (eligibleTurns.length === 0 && !state.interruptedDispatch) {
    return { hasPendingHandoff: false, summary: "", strategy: null, state };
  }

  const targetThread = state.providerThreads?.[normTarget] || null;
  const effectiveNativeId = (typeof nativeThreadId === "string" && nativeThreadId.trim() && !isIdOwnedByOtherEngine(state, normTarget, nativeThreadId))
    ? nativeThreadId.trim()
    : (targetThread?.status !== "invalidated" ? targetThread?.nativeThreadId : null);
  const canUseDelta = Boolean(
    !forceFullSummary &&
    targetThread &&
    targetThread.status !== "invalidated" &&
    targetThread.hasCommittedTurns &&
    effectiveNativeId
  );

  let strategy = "full_thread_summary";
  let turnsForDigest = eligibleTurns;
  if (canUseDelta) {
    const lastSeen = Math.max(boundary, Number(targetThread.lastSeenTurnOrdinal) || 0);
    turnsForDigest = eligibleTurns.filter((t) => (Number(t.ordinal) || 0) > lastSeen);
    strategy = "delta_since_target_last_seen";
  }

  if (turnsForDigest.length === 0 && !state.interruptedDispatch) {
    return { hasPendingHandoff: false, summary: "", strategy: null, state };
  }

  const prevEngine = turnsForDigest.at(-1)?.engine || state.segments.at(-1)?.engine || "";
  const summary = renderTurnsDigest(turnsForDigest, {
    fromEngine: prevEngine,
    toEngine: normTarget,
    cwd,
    strategy,
    interruptedDispatch: state.interruptedDispatch
  });
  if (!summary) return { hasPendingHandoff: false, summary: "", strategy: null, state };

  state.pendingHandoff = {
    fromEngine: prevEngine,
    toEngine: normTarget,
    toModel: targetModel || state.selectedModel || "",
    strategy,
    coveredFromOrdinal: turnsForDigest[0]?.ordinal || 0,
    coveredToOrdinal: turnsForDigest.at(-1)?.ordinal || 0,
    summary,
    createdAt: Date.now(),
    delivered: false,
    delivery: {
      status: "ready",
      nativeThreadId: canUseDelta ? effectiveNativeId : null,
      dispatchId: null,
      updatedAt: Date.now()
    }
  };
  saveProviderHandoff(sessionId, state);
  return {
    hasPendingHandoff: true,
    strategy,
    summary,
    state
  };
}

/**
 * 2-phase delivery state update (`ready` -> `pending` -> `inline` | `delivered`).
 * If a crash occurs while `status === "pending"`, the next turn detects uncertain
 * delivery and falls back to `full_thread_summary`.
 */
export function markHandoffDelivery(sessionId, { status, nativeThreadId = null, dispatchId = null } = {}) {
  if (!sessionId || !status) return null;
  const state = loadProviderHandoff(sessionId);
  if (!state?.pendingHandoff) return null;
  const now = Date.now();
  state.pendingHandoff = {
    ...state.pendingHandoff,
    delivered: status === "inline" || status === "delivered",
    deliveredAt: (status === "inline" || status === "delivered") ? now : null,
    delivery: {
      ...(state.pendingHandoff.delivery || {}),
      status,
      nativeThreadId: nativeThreadId || state.pendingHandoff.delivery?.nativeThreadId || null,
      dispatchId: status === "ready" ? null : (dispatchId || state.pendingHandoff.delivery?.dispatchId || null),
      updatedAt: now
    }
  };
  saveProviderHandoff(sessionId, state);
  return state.pendingHandoff;
}

export function flattenArchivedSegments(segments) {
  if (!Array.isArray(segments) || segments.length === 0) return [];
  const out = [];
  for (let idx = 0; idx < segments.length; idx++) {
    const seg = segments[idx];
    if (!Array.isArray(seg?.events) || seg.events.length === 0) continue;
    for (const ev of seg.events) {
      out.push({
        event: ev.event,
        data: { ...(ev.data || {}), _archivedSegment: true },
        timestamp: ev.timestamp || seg.archivedAt || Date.now(),
        _archivedSegment: true
      });
    }
  }
  return out;
}

/**
 * Return archived events from previous provider segments concatenated ahead of
 * the current provider's live/recovered events (with inline handoff wrappers stripped).
 */
export function mergeUnifiedEvents(sessionId, currentEngine, currentEvents = []) {
  const cleanCurrent = (Array.isArray(currentEvents) ? currentEvents : [])
    .filter((ev) => !ev?._archivedSegment && !ev?.data?._archivedSegment)
    .map((ev) => {
      if (ev?.event === "user_message" && typeof ev.data?.text === "string" && ev.data.text.includes(HANDOFF_TAG_OPEN)) {
        return {
          ...ev,
          data: { ...ev.data, text: stripInlineHandoffContext(ev.data.text) }
        };
      }
      return ev;
    });

  const state = sessionId ? loadProviderHandoff(sessionId) : null;
  if (!state?.segments?.length) return cleanCurrent;

  const archived = flattenArchivedSegments(state.segments);
  if (archived.length === 0) return cleanCurrent;

  const normCurrent = normalizeEngineId(currentEngine);
  const archivedUserTexts = new Set();
  for (const seg of state.segments) {
    if (normalizeEngineId(seg.engine) !== normCurrent) continue;
    for (const ev of seg.events || []) {
      if (ev.event === "user_message" && ev.data?.text) {
        archivedUserTexts.add(String(ev.data.text).trim());
      }
    }
  }

  let startAt = 0;
  if (archivedUserTexts.size > 0 && cleanCurrent.length > 0) {
    let skipping = false;
    for (let i = 0; i < cleanCurrent.length; i++) {
      const ev = cleanCurrent[i];
      if (ev.event === "user_message") {
        const key = String(ev.data?.text || "").trim();
        if (archivedUserTexts.has(key)) {
          archivedUserTexts.delete(key);
          skipping = true;
          startAt = i + 1;
        } else {
          skipping = false;
          startAt = i;
          break;
        }
      } else if (skipping) {
        startAt = i + 1;
      }
    }
  }

  const tail = startAt > 0 ? cleanCurrent.slice(startAt) : cleanCurrent;
  return [...archived, ...tail];
}

/**
 * Consume pending cross-provider handoff context (if undelivered for `targetEngine`).
 * Supports 2-phase delivery: pass `{ twoPhase: true, dispatchId }` to mark `"pending"`
 * before dispatch and call `markHandoffDelivery(sessionId, { status: "inline" })` once
 * `sendPrompt` succeeds.
 */
export function consumePendingHandoff(sessionId, targetEngine, { twoPhase = false, dispatchId = null } = {}) {
  const engine = normalizeEngineId(targetEngine);
  if (!sessionId || !engine) return null;
  const state = loadProviderHandoff(sessionId);
  const pending = state?.pendingHandoff;
  if (!pending) return null;
  if (pending.delivered && pending.delivery?.status !== "pending") return null;
  if (pending.toEngine && normalizeEngineId(pending.toEngine) !== engine) return null;
  const summary = String(pending.summary || "").trim();
  if (!summary) return null;
  const now = Date.now();
  state.pendingHandoff = {
    ...pending,
    delivered: !twoPhase,
    deliveredAt: twoPhase ? null : now,
    delivery: {
      ...(pending.delivery || {}),
      status: twoPhase ? "pending" : "delivered",
      dispatchId: dispatchId || pending.delivery?.dispatchId || null,
      updatedAt: now
    }
  };
  saveProviderHandoff(sessionId, state);
  return summary;
}
