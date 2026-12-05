/**
 * PTY session list/delete handlers (localhost-only)
 */

import * as daemonClient from "../features/terminal/ptyDaemonClient.js";
import { getStatuses, getSessionAgent } from "../features/terminal/statusManager.js";
import { getTerminalSessions } from "../features/terminal/terminalSocket.js";
import { agentIdFromProcess } from "../features/terminal/agentCatalog.js";
import { getSessionAgentsUsed } from "../features/ai/providerHandoff.js";
import { jsonOk, jsonErr, parseJsonBody } from "../lib/router.js";

export function enrichSessionsWithStatuses(rawSessions, statuses = getStatuses(), terminalSessions = getTerminalSessions?.()) {
  const list = Array.isArray(rawSessions) ? rawSessions : [];
  const map = statuses && typeof statuses === "object" ? statuses : {};
  return list.map((s) => {
    const st = map[s.id];
    const term = terminalSessions?.get?.(s.id) || null;
    const procAgent = agentIdFromProcess(s.foregroundProcess);
    const resolvedAgent = st?.tool || getSessionAgent(s.id) || term?.agent || procAgent || null;
    const agentsUsed = getSessionAgentsUsed(s.id, [
      term?.agentsUsed,
      term?.agent,
      st?.tool,
      getSessionAgent(s.id),
      procAgent
    ]);
    return {
      ...s,
      agent: resolvedAgent,
      agentsUsed,
      agentStatus: st?.state || "idle",
      agentMessage: st?.message || null,
      conversationId: st?.conversationId || term?.conversationId || null,
      companionOf: term?.companionOf || null,
    };
  });
}

export async function handleSessionsList(req, res) {
  try {
    const rawSessions = await daemonClient.listSessions();
    const sessions = enrichSessionsWithStatuses(rawSessions, getStatuses());
    jsonOk(res, { sessions });
  } catch (e) {
    jsonErr(res, 500, e.message);
  }
}

export async function handleSessionDelete(req, res) {
  const data = await parseJsonBody(req, res);
  if (!data) return;
  if (!data.sessionId) return jsonErr(res, 400, "sessionId required");
  try {
    await daemonClient.deleteSession(data.sessionId);
    jsonOk(res);
  } catch (e) {
    jsonErr(res, 500, e.message);
  }
}
