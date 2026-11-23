// Socket handlers for Stage 4 host-side workspace layout & notes sync across devices.
// Registered ONLY inside setupSessionFeatures (after both admission gates pass) and wrapped
// by guardSocketHandlers. Broadcasts go exclusively to admitted workspace-sync peers (never
// to pending/unapproved sockets).

import path from "node:path";
import { PATHS } from "../../lib/constants.js";
import { readJsonSafe, writeJsonAtomic } from "../../lib/atomicFile.js";
import {
  mergeWorkspaceDocuments,
  sanitizeWorkspaceDocument,
} from "./workspaceSyncPolicy.js";

const DEFAULT_FILE = () => path.join(PATHS.STATE, "workspace-layout.json");

// Admitted sockets subscribed to workspace sync on this host process.
// Because setupWorkspaceSyncHandlers only runs after dual admission gates pass,
// pending or rejected sockets are never added here and can never receive private notes.
const admittedPeers = new Set();

function loadStoredDocument(filePath, now) {
  const raw = readJsonSafe(filePath, null);
  if (!raw) return null;
  const checked = sanitizeWorkspaceDocument(raw, now);
  return checked.ok ? checked.doc : null;
}

function saveStoredDocument(filePath, doc) {
  writeJsonAtomic(filePath, doc, { mode: 0o600, spaces: 2 });
}

function deviceIdOf(socket) {
  return socket?.data?.auth?.deviceId || socket?.handshake?.auth?.deviceId || null;
}

/**
 * Creates a workspace sync store + socket installer (factory allows isolated tests).
 */
export function createWorkspaceSyncService(overrides = {}) {
  const filePath = overrides.filePath || DEFAULT_FILE();
  const nowFn = overrides.now || (() => Date.now());
  const peers = overrides.peers || admittedPeers;
  const load = overrides.load || (() => loadStoredDocument(filePath, nowFn()));
  const save = overrides.save || ((doc) => saveStoredDocument(filePath, doc));

  let cachedDoc = undefined; // undefined = not yet loaded from disk

  function getDoc() {
    if (cachedDoc === undefined) cachedDoc = load();
    return cachedDoc;
  }

  function broadcastUpdate(senderSocket, doc, originDeviceId) {
    const payload = {
      revision: doc.revision,
      originDeviceId: originDeviceId || null,
      doc,
    };
    for (const peer of peers) {
      if (peer === senderSocket) continue;
      if (peer.connected === false) {
        peers.delete(peer);
        continue;
      }
      try {
        peer.emit("workspace:updated", payload);
      } catch {}
    }
  }

  function setupHandlers(socket) {
    peers.add(socket);
    const cleanup = () => { peers.delete(socket); };
    if (typeof socket.once === "function") {
      socket.once("disconnect", cleanup);
    } else if (typeof socket.on === "function") {
      socket.on("disconnect", cleanup);
    }

    socket.on("workspace:get", (_payload, callback) => {
      const reply = typeof callback === "function" ? callback : () => {};
      const doc = getDoc();
      reply({
        ok: true,
        exists: Boolean(doc),
        revision: doc?.revision ?? 0,
        doc: doc ?? null,
      });
    });

    socket.on("workspace:set", (payload, callback) => {
      const reply = typeof callback === "function" ? callback : () => {};
      if (!payload || typeof payload !== "object") {
        reply({ ok: false, error: "Invalid workspace:set payload" });
        return;
      }
      const current = getDoc();
      const originDeviceId = deviceIdOf(socket);
      const result = mergeWorkspaceDocuments(current, payload.doc, {
        baseRevision: payload.baseRevision ?? 0,
        deviceId: originDeviceId,
        now: nowFn(),
      });
      if (!result.ok) {
        reply({ ok: false, error: result.error });
        return;
      }
      if (result.changed) {
        try {
          save(result.doc);
        } catch (err) {
          reply({ ok: false, error: err?.message || "Could not persist workspace layout" });
          return;
        }
        cachedDoc = result.doc;
        broadcastUpdate(socket, result.doc, originDeviceId);
      }
      reply({
        ok: true,
        changed: result.changed,
        merged: result.merged,
        revision: result.doc.revision,
        doc: result.doc,
      });
    });
  }

  return { setupHandlers, getDoc, peers };
}

let defaultService = null;

export function setupWorkspaceSyncHandlers(socket) {
  if (!defaultService) defaultService = createWorkspaceSyncService();
  defaultService.setupHandlers(socket);
}
