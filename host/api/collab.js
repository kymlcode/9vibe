/**
 * Localhost-only multi-agent collaboration & provider health HTTP API.
 *
 * Allows sibling coding agents (via CLI/curl or MCP tools) and local apps to:
 *  - Inspect real-time local provider health & model availability (`GET /api/ai/providers`).
 *  - Discover sibling agent sessions with lifecycle state & completionSeq (`GET /api/collab/agents`).
 *  - Read canonical AppThread turns of any session (`GET /api/collab/turns?sessionId=...`).
 *  - Post/read/ack durable peer-to-peer mailbox messages (`POST /api/collab/send`,
 *    `GET /api/collab/inbox?sessionId=...`, `POST /api/collab/ack`).
 */
import { jsonOk, jsonErr, parseJsonBody } from "../lib/router.js";
import { getStatuses } from "../features/terminal/statusManager.js";
import { getTerminalSessions } from "../features/terminal/terminalSocket.js";
import { getCachedProviders, refreshProviderHealth } from "../features/ai/providerHealth.js";
import {
  buildCollabRoster,
  postCollabMessage,
  readCollabInbox,
  ackCollabMessage,
  readSessionTurns,
  drainMailboxForSession
} from "../features/ai/agentCollab.js";

let boundAiManager = null;
let boundDispatchPrompt = null;

export function bindCollabRuntime({ aiManager = null, dispatchPrompt = null } = {}) {
  if (aiManager) boundAiManager = aiManager;
  if (dispatchPrompt) boundDispatchPrompt = dispatchPrompt;
}

function queryParams(req) {
  try {
    return new URL(req.url || "/", "http://localhost").searchParams;
  } catch {
    return new URLSearchParams();
  }
}

export async function handleAiProvidersGet(req, res) {
  try {
    const params = queryParams(req);
    const force = params.get("force") === "1" || params.get("force") === "true";
    const providers = force
      ? await refreshProviderHealth({ force: true })
      : getCachedProviders();
    jsonOk(res, { providers });
  } catch (err) {
    jsonErr(res, 500, err.message);
  }
}

export function handleCollabAgentsGet(_req, res) {
  try {
    const agents = buildCollabRoster({
      aiManager: boundAiManager,
      terminalSessions: getTerminalSessions?.(),
      statuses: getStatuses?.() || {}
    });
    jsonOk(res, { agents });
  } catch (err) {
    jsonErr(res, 500, err.message);
  }
}

export function handleCollabInboxGet(req, res) {
  const params = queryParams(req);
  const sessionId = params.get("sessionId") || "";
  if (!sessionId) return jsonErr(res, 400, "sessionId required");
  const includeSettled = params.get("all") === "1" || params.get("all") === "true";
  const limit = Number(params.get("limit")) || 50;
  jsonOk(res, { sessionId, messages: readCollabInbox(sessionId, { includeSettled, limit }) });
}

export function handleCollabTurnsGet(req, res) {
  const params = queryParams(req);
  const sessionId = params.get("sessionId") || "";
  if (!sessionId) return jsonErr(res, 400, "sessionId required");
  const limit = Number(params.get("limit")) || 20;
  jsonOk(res, readSessionTurns(sessionId, { limit }));
}

export async function handleCollabSendPost(req, res) {
  const data = await parseJsonBody(req, res);
  if (!data) return;
  try {
    const entry = postCollabMessage({
      fromSessionId: data.fromSessionId || "local-cli",
      toSessionId: data.toSessionId,
      taskId: data.taskId || null,
      message: data.message,
      targetEngine: data.engine || data.targetEngine || null,
      model: data.model || null,
      effort: data.effort || null,
      replyToMessageId: data.replyToMessageId || null
    });

    // If the target session is currently idle and a prompt dispatcher is bound,
    // immediately wake & drain it in the background (non-blocking).
    const aiSess = boundAiManager?.getSession?.(entry.toSessionId);
    const shouldWake = data.autoDispatch !== false && boundDispatchPrompt && (!aiSess || !aiSess.isTurnRunning);
    if (shouldWake) {
      drainMailboxForSession(entry.toSessionId, boundDispatchPrompt).catch(() => {});
    }

    jsonOk(res, { message: entry, woken: Boolean(shouldWake) });
  } catch (err) {
    jsonErr(res, 400, err.message);
  }
}

export async function handleCollabAckPost(req, res) {
  const data = await parseJsonBody(req, res);
  if (!data) return;
  if (!data.messageId) return jsonErr(res, 400, "messageId required");
  const result = ackCollabMessage(data.messageId, {
    dispatchId: data.dispatchId || null,
    status: data.status || "completed",
    reply: data.reply ?? null,
    error: data.error ?? null
  });
  if (!result.ok) {
    return jsonErr(res, result.fenced ? 409 : 400, result.error);
  }
  jsonOk(res, result);
}
