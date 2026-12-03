/**
 * Multi-agent collaboration mailbox & dispatch fencing store.
 *
 * Combines:
 *  - ErwinWu000's Persistent Mailbox Queue (async peer-to-peer agent coordination
 *    without coordinator bottleneck) + Orca Task/Dispatch ID fencing (stale worker
 *    acks/completions cannot overwrite newer state).
 *  - Herdr's agent-aware runtime introspection (`list` active agents with status,
 *    cwd, engine, monotonic `completionSeq`; `prompt` / `read` / `ack` across
 *    live sessions).
 *
 * Persisted atomically to `PATHS.AI_SESSIONS/collab-mailbox.json` so queued
 * handoff/collab messages survive host restarts and engine crashes.
 */
import fs from "node:fs";
import path from "node:path";
import crypto from "node:crypto";
import { PATHS } from "../../lib/constants.js";
import { writeJsonAtomic } from "../../lib/atomicFile.js";
import { loadProviderHandoff, normalizeEngineId } from "./providerHandoff.js";

const MAX_MAILBOX_MESSAGES = 300;
const MAX_DELIVERED_HISTORY = 120;

let mailboxCache = null;
const activeDrains = new Set();

export function collabMailboxPath() {
  return path.join(PATHS.AI_SESSIONS, "collab-mailbox.json");
}

function defaultStore() {
  return {
    version: 1,
    nextSeq: 1,
    messages: [],
    updatedAt: Date.now()
  };
}

function loadStore() {
  if (mailboxCache) return mailboxCache;
  try {
    const raw = fs.readFileSync(collabMailboxPath(), "utf8");
    const parsed = JSON.parse(raw);
    if (parsed && typeof parsed === "object" && Array.isArray(parsed.messages)) {
      mailboxCache = {
        version: 1,
        nextSeq: Number(parsed.nextSeq) || (parsed.messages.length + 1),
        messages: parsed.messages,
        updatedAt: Number(parsed.updatedAt) || Date.now()
      };
      return mailboxCache;
    }
  } catch {}
  mailboxCache = defaultStore();
  return mailboxCache;
}

function saveStore(store) {
  // Prune oldest completed/acked messages if over cap while always keeping queued/in_flight items.
  if (store.messages.length > MAX_MAILBOX_MESSAGES) {
    const active = store.messages.filter((m) => m.status === "queued" || m.status === "in_flight");
    const settled = store.messages.filter((m) => m.status !== "queued" && m.status !== "in_flight").slice(-MAX_DELIVERED_HISTORY);
    store.messages = [...settled, ...active];
  }
  store.updatedAt = Date.now();
  mailboxCache = store;
  try {
    writeJsonAtomic(collabMailboxPath(), store);
  } catch {}
}

export function resetCollabMailboxForTests() {
  mailboxCache = null;
  activeDrains.clear();
  try {
    const p = collabMailboxPath();
    if (fs.existsSync(p)) fs.unlinkSync(p);
  } catch {}
}

/**
 * Enqueue a durable peer-to-peer message for `toSessionId`.
 * Supports optional `targetEngine` / `model` so one agent can hand a subtask
 * directly to a sibling session running (or switching to) a different model family.
 */
export function postCollabMessage({
  fromSessionId = "system",
  toSessionId,
  taskId = null,
  message,
  targetEngine = null,
  model = null,
  effort = null,
  replyToMessageId = null
} = {}) {
  const target = String(toSessionId || "").trim();
  const body = String(message || "").trim();
  if (!target) throw new Error("toSessionId is required");
  if (!body) throw new Error("message is required");

  const store = loadStore();
  const seq = store.nextSeq++;
  const id = `msg-${seq}-${crypto.randomBytes(4).toString("hex")}`;
  const entry = {
    id,
    seq,
    fromSessionId: String(fromSessionId || "system").trim(),
    toSessionId: target,
    taskId: taskId ? String(taskId).trim() : null,
    targetEngine: targetEngine ? normalizeEngineId(targetEngine) : null,
    model: typeof model === "string" && model.trim() ? model.trim() : null,
    effort: typeof effort === "string" && effort.trim() ? effort.trim() : null,
    replyToMessageId: replyToMessageId ? String(replyToMessageId).trim() : null,
    message: body,
    status: "queued", // queued | in_flight | completed | failed | cancelled
    dispatchId: null,
    reply: null,
    error: null,
    createdAt: Date.now(),
    dispatchedAt: null,
    completedAt: null
  };
  store.messages.push(entry);
  saveStore(store);
  return { ...entry };
}

export function readCollabInbox(sessionId, { includeSettled = false, limit = 50 } = {}) {
  const target = String(sessionId || "").trim();
  if (!target) return [];
  const store = loadStore();
  const matching = store.messages.filter((m) => {
    if (m.toSessionId !== target) return false;
    if (!includeSettled && m.status !== "queued" && m.status !== "in_flight") return false;
    return true;
  });
  const cap = Math.max(1, Math.min(Number(limit) || 50, 200));
  return matching.slice(-cap).map((m) => ({ ...m }));
}

export function getCollabMessage(messageId) {
  const id = String(messageId || "").trim();
  if (!id) return null;
  const store = loadStore();
  const found = store.messages.find((m) => m.id === id);
  return found ? { ...found } : null;
}

/**
 * Claim the oldest queued message for `sessionId` and attach a monotonic `dispatchId`
 * (Orca fencing token) so stale/dying workers cannot ack or mutate it later.
 */
export function claimNextCollabMessage(sessionId, dispatchId = null) {
  const target = String(sessionId || "").trim();
  if (!target) return null;
  const store = loadStore();
  // One in-flight collab message per session at a time to preserve FIFO order.
  if (store.messages.some((m) => m.toSessionId === target && m.status === "in_flight")) {
    return null;
  }
  const next = store.messages.find((m) => m.toSessionId === target && m.status === "queued");
  if (!next) return null;
  next.status = "in_flight";
  next.dispatchId = dispatchId || `collab-${next.seq}-${crypto.randomBytes(4).toString("hex")}`;
  next.dispatchedAt = Date.now();
  saveStore(store);
  return { ...next };
}

/**
 * Acknowledge / settle an in-flight mailbox message with strict `dispatchId` fencing.
 */
export function ackCollabMessage(messageId, { dispatchId = null, status = "completed", reply = null, error = null } = {}) {
  const id = String(messageId || "").trim();
  if (!id) return { ok: false, error: "messageId required" };
  const store = loadStore();
  const msg = store.messages.find((m) => m.id === id);
  if (!msg) return { ok: false, error: "Message not found" };
  if (dispatchId && msg.dispatchId && msg.dispatchId !== dispatchId) {
    return { ok: false, fenced: true, error: `Stale dispatchId ${dispatchId} (expected ${msg.dispatchId})` };
  }
  const nextStatus = status === "failed" || status === "cancelled" || status === "queued" ? status : "completed";
  msg.status = nextStatus;
  if (nextStatus === "queued") {
    msg.dispatchId = null;
    msg.dispatchedAt = null;
  } else {
    msg.completedAt = Date.now();
    if (reply != null) msg.reply = String(reply).slice(0, 8000);
    if (error != null) msg.error = String(error).slice(0, 1000);
  }
  saveStore(store);
  return { ok: true, message: { ...msg } };
}

/**
 * Re-queue any in-flight messages belonging to a crashed session so a restarted or
 * switched engine automatically picks them up without losing work.
 */
export function requeueInFlightForSession(sessionId, reason = "Session interrupted") {
  const target = String(sessionId || "").trim();
  if (!target) return 0;
  const store = loadStore();
  let count = 0;
  for (const m of store.messages) {
    if (m.toSessionId === target && m.status === "in_flight") {
      m.status = "queued";
      m.dispatchId = null;
      m.dispatchedAt = null;
      m.error = reason;
      count += 1;
    }
  }
  if (count > 0) saveStore(store);
  return count;
}

/**
 * Drain the next queued peer-to-peer message for an idle session using `dispatchFn`.
 */
export async function drainMailboxForSession(sessionId, dispatchFn) {
  const target = String(sessionId || "").trim();
  if (!target || typeof dispatchFn !== "function") return null;
  if (activeDrains.has(target)) return null;
  const claimed = claimNextCollabMessage(target);
  if (!claimed) return null;

  activeDrains.add(target);
  try {
    const prefix = claimed.fromSessionId && claimed.fromSessionId !== "system"
      ? `[Peer agent message from session ${claimed.fromSessionId}${claimed.taskId ? ` (task ${claimed.taskId})` : ""}]\n\n`
      : "";
    const res = await dispatchFn({
      sessionId: target,
      message: `${prefix}${claimed.message}`,
      engine: claimed.targetEngine,
      model: claimed.model,
      effort: claimed.effort,
      dispatchId: claimed.dispatchId,
      collabMessageId: claimed.id
    });
    if (res && res.ok === false) {
      ackCollabMessage(claimed.id, {
        dispatchId: claimed.dispatchId,
        status: "failed",
        error: res.error || "Dispatch failed"
      });
    }
    return { claimed, result: res };
  } catch (err) {
    ackCollabMessage(claimed.id, {
      dispatchId: claimed.dispatchId,
      status: "failed",
      error: err?.message || String(err)
    });
    return { claimed, error: err?.message || String(err) };
  } finally {
    activeDrains.delete(target);
  }
}

/**
 * Read canonical AppThread turns for a session (Herdr-style `agent read`).
 */
export function readSessionTurns(sessionId, { limit = 20 } = {}) {
  const state = loadProviderHandoff(sessionId);
  if (!state) return { sessionId, engine: null, completionSeq: 0, turns: [] };
  const cap = Math.max(1, Math.min(Number(limit) || 20, 100));
  return {
    sessionId,
    engine: state.activeEngine,
    selectedModel: state.selectedModel || "",
    agentsUsed: state.agentsUsed || [],
    completionSeq: state.completionSeq || 0,
    activeDispatch: state.activeDispatch || null,
    interruptedDispatch: state.interruptedDispatch || null,
    turns: (state.turns || []).slice(-cap)
  };
}

/**
 * Build a live Herdr-style roster of active sessions + mailbox depth + completionSeq.
 */
export function buildCollabRoster({ aiManager = null, terminalSessions = null, statuses = {} } = {}) {
  const ids = new Set();
  if (aiManager?.sessions) {
    for (const id of aiManager.sessions.keys()) ids.add(id);
  }
  if (terminalSessions) {
    for (const id of terminalSessions.keys()) ids.add(id);
  }
  if (statuses && typeof statuses === "object") {
    for (const id of Object.keys(statuses)) ids.add(id);
  }
  const store = loadStore();
  for (const m of store.messages) {
    if (m.status === "queued" || m.status === "in_flight") ids.add(m.toSessionId);
  }

  const agents = [];
  for (const id of ids) {
    const aiSess = aiManager?.getSession?.(id) || null;
    const term = terminalSessions?.get?.(id) || null;
    const st = statuses?.[id] || null;
    const ledger = loadProviderHandoff(id);
    const queuedCount = store.messages.filter((m) => m.toSessionId === id && m.status === "queued").length;
    const inFlight = store.messages.find((m) => m.toSessionId === id && m.status === "in_flight") || null;

    let lifecycle = "idle";
    if (aiSess?.isTurnRunning || st?.state === "running" || st?.state === "working") {
      lifecycle = "working";
    } else if (aiSess?.pendingApproval || st?.state === "approval" || st?.state === "blocked") {
      lifecycle = "blocked";
    } else if (ledger?.interruptedDispatch) {
      lifecycle = "interrupted";
    } else if ((ledger?.completionSeq || 0) > 0) {
      lifecycle = "done";
    }

    agents.push({
      sessionId: id,
      name: term?.name || id,
      cwd: aiSess?.cwd || term?.cwd || "",
      engine: aiSess?.engine || ledger?.activeEngine || normalizeEngineId(st?.tool || term?.agent) || null,
      model: aiSess?.options?.model || ledger?.selectedModel || "",
      agentsUsed: ledger?.agentsUsed || [],
      lifecycle,
      completionSeq: ledger?.completionSeq || 0,
      turnCount: ledger?.turns?.length || 0,
      queuedMessages: queuedCount,
      inFlightMessageId: inFlight?.id || null
    });
  }
  return agents;
}
