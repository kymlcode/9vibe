// Pure validation, sanitization, and per-block Last-Writer-Wins (LWW) merge rules
// for Stage 4 host-side workspace layout & notes sync.

export const SYNC_SCHEMA_VERSION = 1;
export const WORKSPACE_FORMAT_VERSION = 1;
export const MAX_PAYLOAD_BYTES = 512 * 1024; // 512 KiB max serialized sync document
export const MAX_BLOCKS = 24;
export const MAX_TOMBSTONES = 200;
export const TOMBSTONE_TTL_MS = 30 * 24 * 60 * 60 * 1000; // 30 days
export const MAX_NOTE_TITLE_CHARS = 200;
export const MAX_NOTE_TEXT_CHARS = 100_000;
export const MAX_STRING_FIELD_CHARS = 4096;

const VALID_MODES = new Set(["tabs", "tiled", "windows"]);
const VALID_ARRANGEMENTS = new Set(["columns", "rows", "mainAndStack", "grid"]);
const VALID_KINDS = new Set(["terminal", "files", "desktop", "port", "note"]);
const VALID_AXES = new Set(["horizontal", "vertical"]);

function sanitizeTiledSizing(raw) {
  if (!isPlainObject(raw)) return undefined;
  const clampNum = (v, lo, hi, fallback) => {
    if (typeof v !== "number" || !Number.isFinite(v)) return fallback;
    return Math.min(Math.max(v, lo), hi);
  };
  const rowUnits = Array.isArray(raw.rowUnits)
    ? raw.rowUnits.slice(0, MAX_BLOCKS).map((v) => clampNum(v, 0.42, 2.4, 1.0))
    : [];
  const columnRatios = Array.isArray(raw.columnRatios)
    ? raw.columnRatios.slice(0, MAX_BLOCKS).map((v) => clampNum(v, 0.25, 0.75, 0.5))
    : [];
  const mainColumnRatio = clampNum(raw.mainColumnRatio, 0.28, 0.72, 0.5);
  if (rowUnits.length === 0 && columnRatios.length === 0 && Math.abs(mainColumnRatio - 0.5) < 1e-6) {
    return undefined;
  }
  return { rowUnits, columnRatios, mainColumnRatio };
}

function isPlainObject(v) {
  return v !== null && typeof v === "object" && !Array.isArray(v);
}

function safeTimestamp(v) {
  if (typeof v !== "number" || !Number.isFinite(v) || v < 0) return 0;
  return Math.min(Math.floor(v), Number.MAX_SAFE_INTEGER);
}

function safeRevision(v) {
  if (typeof v !== "number" || !Number.isInteger(v) || v < 0) return 0;
  return Math.min(v, Number.MAX_SAFE_INTEGER);
}

function clampString(v, maxChars) {
  if (typeof v !== "string") return "";
  return v.length > maxChars ? v.slice(0, maxChars) : v;
}

function optionalString(v, maxChars = MAX_STRING_FIELD_CHARS) {
  if (v === null || v === undefined) return undefined;
  if (typeof v !== "string") return undefined;
  return v.length > maxChars ? v.slice(0, maxChars) : v;
}

function canonicalBlockId(v) {
  if (typeof v !== "string") return null;
  const trimmed = v.trim();
  if (!trimmed || trimmed.length > 64) return null;
  // Reject control characters or whitespace inside ids
  if (/[\s\x00-\x1f]/.test(trimmed)) return null;
  return trimmed;
}

function idKey(id) {
  return id.toLowerCase();
}

function sanitizeBlockKind(rawKind) {
  if (!isPlainObject(rawKind)) return null;
  const keys = Object.keys(rawKind);
  if (keys.length !== 1 || !VALID_KINDS.has(keys[0])) return null;
  const kindName = keys[0];
  const body = rawKind[kindName];
  if (!isPlainObject(body)) return null;

  switch (kindName) {
    case "terminal": {
      const sid = optionalString(body.sessionID, 256);
      return { terminal: sid !== undefined ? { sessionID: sid } : {} };
    }
    case "files": {
      const p = optionalString(body.path, MAX_STRING_FIELD_CHARS);
      return { files: p !== undefined ? { path: p } : {} };
    }
    case "desktop":
      return { desktop: {} };
    case "browser": {
      const u = optionalString(body.url, MAX_STRING_FIELD_CHARS);
      return { browser: u !== undefined ? { url: u } : {} };
    }
    case "port": {
      const out = {};
      if (typeof body.number === "number" && Number.isInteger(body.number) && body.number >= 1024 && body.number <= 65535) {
        out.number = body.number;
      }
      const p = optionalString(body.path, MAX_STRING_FIELD_CHARS);
      if (p !== undefined) out.path = p;
      return { port: out };
    }
    case "note":
      return {
        note: {
          title: clampString(body.title ?? "", MAX_NOTE_TITLE_CHARS),
          text: clampString(body.text ?? "", MAX_NOTE_TEXT_CHARS),
        },
      };
    default:
      return null;
  }
}

function isDesktopKind(kind) {
  return isPlainObject(kind) && Object.prototype.hasOwnProperty.call(kind, "desktop");
}

function terminalSessionIdOf(kind) {
  if (!isPlainObject(kind) || !isPlainObject(kind.terminal)) return null;
  return typeof kind.terminal.sessionID === "string" && kind.terminal.sessionID.length > 0
    ? kind.terminal.sessionID
    : null;
}

function clampRatio(v) {
  if (typeof v !== "number" || !Number.isFinite(v)) return 0.5;
  return Math.min(Math.max(v, 0.15), 0.85);
}

function sanitizeSplitNode(node, depth = 0) {
  if (!isPlainObject(node) || depth > 32) return null;
  if (typeof node.leaf === "string") {
    const id = canonicalBlockId(node.leaf);
    return id ? { leaf: id } : null;
  }
  if (VALID_AXES.has(node.axis)) {
    const first = sanitizeSplitNode(node.first, depth + 1);
    const second = sanitizeSplitNode(node.second, depth + 1);
    if (!first && !second) return null;
    if (!first) return second;
    if (!second) return first;
    return { axis: node.axis, ratio: clampRatio(node.ratio), first, second };
  }
  return null;
}

function pruneSplitNode(node, keptIdMap, seen = new Set()) {
  if (!node) return null;
  if (typeof node.leaf === "string") {
    const key = idKey(node.leaf);
    const canonical = keptIdMap.get(key);
    if (!canonical || seen.has(key)) return null;
    seen.add(key);
    return { leaf: canonical };
  }
  const a = pruneSplitNode(node.first, keptIdMap, seen);
  const b = pruneSplitNode(node.second, keptIdMap, seen);
  if (!a && !b) return null;
  if (!a) return b;
  if (!b) return a;
  return { axis: node.axis, ratio: clampRatio(node.ratio), first: a, second: b };
}

function leavesOf(node, out = []) {
  if (!node) return out;
  if (typeof node.leaf === "string") {
    out.push(node.leaf);
    return out;
  }
  leavesOf(node.first, out);
  leavesOf(node.second, out);
  return out;
}

function insertTrailingLeaf(node, leafId) {
  if (!node) return { leaf: leafId };
  if (typeof node.leaf === "string") {
    return { axis: "horizontal", ratio: 0.5, first: node, second: { leaf: leafId } };
  }
  return { axis: node.axis, ratio: node.ratio, first: node.first, second: insertTrailingLeaf(node.second, leafId) };
}

function sanitizeWindowFrame(frame) {
  // Swift CGRect encodes as [[x, y], [w, h]]
  if (
    Array.isArray(frame) &&
    frame.length === 2 &&
    Array.isArray(frame[0]) &&
    frame[0].length === 2 &&
    Array.isArray(frame[1]) &&
    frame[1].length === 2
  ) {
    const rawW = Number(frame[1][0]);
    const rawH = Number(frame[1][1]);
    const rawX = Number(frame[0][0]);
    const rawY = Number(frame[0][1]);
    const w = Math.min(Math.max(Number.isFinite(rawW) ? rawW : 0.7, 0.15), 1);
    const h = Math.min(Math.max(Number.isFinite(rawH) ? rawH : 0.6, 0.15), 1);
    const x = Math.min(Math.max(Number.isFinite(rawX) ? rawX : 0.05, 0), 1 - w);
    const y = Math.min(Math.max(Number.isFinite(rawY) ? rawY : 0.05, 0), 1 - h);
    return [[x, y], [w, h]];
  }
  return [[0.05, 0.05], [0.7, 0.6]];
}

function repairWorkspace(raw) {
  const mode = VALID_MODES.has(raw.mode) ? raw.mode : "tabs";
  const seenIds = new Set();
  const seenSessions = new Set();
  let hasDesktop = false;
  const blocks = [];

  for (const b of Array.isArray(raw.blocks) ? raw.blocks : []) {
    if (blocks.length >= MAX_BLOCKS) break;
    if (!isPlainObject(b)) continue;
    // Host sync stores ONLY this computer's blocks (computerID == null/undefined).
    // Secondary-computer blocks hold device-local profile UUIDs and remain local on each client.
    if (b.computerID !== undefined && b.computerID !== null) continue;
    const id = canonicalBlockId(b.id);
    if (!id) continue;
    const key = idKey(id);
    if (seenIds.has(key)) continue;

    let kind = sanitizeBlockKind(b.kind);
    if (!kind) continue;
    if (isDesktopKind(kind)) {
      if (hasDesktop) continue;
      hasDesktop = true;
    }
    const sid = terminalSessionIdOf(kind);
    if (sid) {
      if (seenSessions.has(sid)) {
        kind = { terminal: {} };
      } else {
        seenSessions.add(sid);
      }
    }
    seenIds.add(key);
    blocks.push({ id, kind });
  }

  const keptMap = new Map(blocks.map((b) => [idKey(b.id), b.id]));
  let tree = pruneSplitNode(sanitizeSplitNode(raw.tree), keptMap);
  const treeLeaves = new Set(leavesOf(tree).map(idKey));
  for (const b of blocks) {
    if (!treeLeaves.has(idKey(b.id))) {
      tree = insertTrailingLeaf(tree, b.id);
      treeLeaves.add(idKey(b.id));
    }
  }

  const seenWin = new Set();
  const windows = [];
  for (const w of Array.isArray(raw.windows) ? raw.windows : []) {
    if (!isPlainObject(w)) continue;
    const id = canonicalBlockId(w.id);
    if (!id) continue;
    const key = idKey(id);
    const canonical = keptMap.get(key);
    if (!canonical || seenWin.has(key)) continue;
    seenWin.add(key);
    windows.push({
      id: canonical,
      frame: sanitizeWindowFrame(w.frame),
      minimised: Boolean(w.minimised),
    });
  }
  for (const b of blocks) {
    const key = idKey(b.id);
    if (!seenWin.has(key)) {
      const step = 0.05 * (windows.length % 5);
      windows.push({
        id: b.id,
        frame: [[0.05 + step, 0.05 + step], [0.7, 0.6]],
        minimised: false,
      });
    }
  }

  const winByKey = new Map(windows.map((w) => [idKey(w.id), w]));
  let maximised = undefined;
  const maxRaw = canonicalBlockId(raw.maximised);
  if (maxRaw) {
    const k = idKey(maxRaw);
    if (keptMap.has(k) && !winByKey.get(k)?.minimised) maximised = keptMap.get(k);
  }
  let focused = undefined;
  const focRaw = canonicalBlockId(raw.focused);
  if (focRaw && keptMap.has(idKey(focRaw))) {
    focused = keptMap.get(idKey(focRaw));
  }

  const tiledArrangement = VALID_ARRANGEMENTS.has(raw.tiledArrangement) ? raw.tiledArrangement : undefined;
  const tiledSizing = sanitizeTiledSizing(raw.tiledSizing);

  const result = {
    version: WORKSPACE_FORMAT_VERSION,
    blocks,
    windows,
    mode,
  };
  if (tree) result.tree = tree;
  if (tiledArrangement) result.tiledArrangement = tiledArrangement;
  if (tiledSizing) result.tiledSizing = tiledSizing;
  if (maximised) result.maximised = maximised;
  if (focused) result.focused = focused;
  return result;
}

function sanitizeTimestampMap(raw, maxEntries) {
  if (!isPlainObject(raw)) return {};
  const entries = [];
  for (const [k, v] of Object.entries(raw)) {
    const id = canonicalBlockId(k);
    const ts = safeTimestamp(v);
    if (!id || ts <= 0) continue;
    entries.push([idKey(id), ts]);
  }
  entries.sort((a, b) => b[1] - a[1] || (a[0] < b[0] ? -1 : a[0] > b[0] ? 1 : 0));
  const out = {};
  for (const [k, ts] of entries.slice(0, maxEntries)) {
    out[k] = ts;
  }
  return out;
}

function pruneTombstones(tombstones, now) {
  const cutoff = now > TOMBSTONE_TTL_MS ? now - TOMBSTONE_TTL_MS : 0;
  const entries = Object.entries(tombstones).filter(([, ts]) => ts >= cutoff);
  entries.sort((a, b) => b[1] - a[1] || (a[0] < b[0] ? -1 : a[0] > b[0] ? 1 : 0));
  const out = {};
  for (const [k, ts] of entries.slice(0, MAX_TOMBSTONES)) {
    out[k] = ts;
  }
  return out;
}

/**
 * Validates and normalizes an incoming workspace sync document.
 * @returns {{ ok: true, doc: object } | { ok: false, error: string }}
 */
export function sanitizeWorkspaceDocument(raw, now = Date.now()) {
  if (!isPlainObject(raw)) {
    return { ok: false, error: "Invalid workspace sync document" };
  }
  let serializedBytes = 0;
  try {
    serializedBytes = Buffer.byteLength(JSON.stringify(raw), "utf8");
  } catch {
    return { ok: false, error: "Workspace document is not JSON-serializable" };
  }
  if (serializedBytes > MAX_PAYLOAD_BYTES) {
    return { ok: false, error: `Workspace document exceeds ${MAX_PAYLOAD_BYTES} bytes` };
  }
  if (raw.schemaVersion !== undefined && raw.schemaVersion !== SYNC_SCHEMA_VERSION) {
    return { ok: false, error: `Unsupported sync schema version: ${raw.schemaVersion}` };
  }
  if (!isPlainObject(raw.workspace)) {
    return { ok: false, error: "Missing workspace payload" };
  }
  if (raw.workspace.version !== undefined && raw.workspace.version !== WORKSPACE_FORMAT_VERSION) {
    return { ok: false, error: `Unsupported workspace format version: ${raw.workspace.version}` };
  }

  const workspace = repairWorkspace(raw.workspace);
  const layoutUpdatedAt = safeTimestamp(raw.layoutUpdatedAt) || safeTimestamp(now);
  const blockTimestamps = sanitizeTimestampMap(raw.blockTimestamps, MAX_BLOCKS * 4);
  for (const b of workspace.blocks) {
    const k = idKey(b.id);
    if (!blockTimestamps[k]) blockTimestamps[k] = layoutUpdatedAt;
  }
  // Keep blockTimestamps only for live blocks so maps stay bounded.
  const liveKeys = new Set(workspace.blocks.map((b) => idKey(b.id)));
  const cleanBlockTimestamps = {};
  for (const k of [...liveKeys].sort()) {
    cleanBlockTimestamps[k] = blockTimestamps[k] || layoutUpdatedAt;
  }

  const tombstones = pruneTombstones(sanitizeTimestampMap(raw.tombstones, MAX_TOMBSTONES * 2), now);
  const updatedBy = optionalString(raw.updatedBy, 128) ?? null;

  return {
    ok: true,
    doc: {
      schemaVersion: SYNC_SCHEMA_VERSION,
      revision: safeRevision(raw.revision),
      updatedBy,
      layoutUpdatedAt,
      blockTimestamps: cleanBlockTimestamps,
      tombstones,
      workspace,
    },
  };
}

function stableSemanticSnapshot(doc) {
  return JSON.stringify({
    workspace: doc.workspace,
    tombstones: doc.tombstones,
  });
}

/**
 * Merges an incoming workspace sync document into the current stored document using
 * deterministic per-block Last-Writer-Wins (LWW) semantics + deletion tombstones.
 */
export function mergeWorkspaceDocuments(current, incomingRaw, { baseRevision = 0, deviceId = null, now = Date.now() } = {}) {
  const checked = sanitizeWorkspaceDocument(incomingRaw, now);
  if (!checked.ok) return checked;
  const incoming = checked.doc;
  const writer = optionalString(deviceId, 128) ?? incoming.updatedBy ?? null;

  // First write ever on this host.
  if (!current) {
    const first = {
      ...incoming,
      revision: 1,
      updatedBy: writer,
    };
    return { ok: true, changed: true, merged: false, doc: first };
  }

  // Fast path: client wrote directly on top of the current host revision (no concurrent conflict).
  if (safeRevision(baseRevision) === current.revision) {
    const mergedTombstones = { ...current.tombstones };
    for (const [k, ts] of Object.entries(incoming.tombstones)) {
      mergedTombstones[k] = Math.max(mergedTombstones[k] || 0, ts);
    }
    const candidate = {
      ...incoming,
      tombstones: pruneTombstones(mergedTombstones, now),
      revision: current.revision + 1,
      updatedBy: writer,
    };
    if (stableSemanticSnapshot(candidate) === stableSemanticSnapshot(current)) {
      return { ok: true, changed: false, merged: false, doc: current };
    }
    return { ok: true, changed: true, merged: false, doc: candidate };
  }

  // Concurrent write or offline catch-up: per-block LWW merge!
  const curBlocks = new Map(current.workspace.blocks.map((b) => [idKey(b.id), b]));
  const incBlocks = new Map(incoming.workspace.blocks.map((b) => [idKey(b.id), b]));
  const allKeys = [];
  const seen = new Set();
  for (const b of current.workspace.blocks) {
    const k = idKey(b.id);
    if (!seen.has(k)) { seen.add(k); allKeys.push(k); }
  }
  for (const b of incoming.workspace.blocks) {
    const k = idKey(b.id);
    if (!seen.has(k)) { seen.add(k); allKeys.push(k); }
  }
  for (const k of Object.keys(current.tombstones)) {
    if (!seen.has(k)) { seen.add(k); allKeys.push(k); }
  }
  for (const k of Object.keys(incoming.tombstones)) {
    if (!seen.has(k)) { seen.add(k); allKeys.push(k); }
  }

  const nextBlocks = [];
  const nextBlockTs = {};
  const nextTombstones = {};

  for (const k of allKeys) {
    const curBlock = curBlocks.get(k) || null;
    const incBlock = incBlocks.get(k) || null;
    const curEditTs = curBlock ? (current.blockTimestamps[k] || current.layoutUpdatedAt || 0) : 0;
    const incEditTs = incBlock ? (incoming.blockTimestamps[k] || incoming.layoutUpdatedAt || 0) : 0;
    const curDelTs = current.tombstones[k] || 0;
    const incDelTs = incoming.tombstones[k] || 0;
    const maxDelTs = Math.max(curDelTs, incDelTs);
    const maxEditTs = Math.max(curEditTs, incEditTs);

    if (maxDelTs > 0 && maxDelTs >= maxEditTs) {
      nextTombstones[k] = maxDelTs;
      continue;
    }

    if (curBlock && incBlock) {
      // Strictly newer incoming edit wins; ties keep current host state for deterministic convergence.
      const winner = incEditTs > curEditTs ? incBlock : curBlock;
      nextBlocks.push(winner);
      nextBlockTs[k] = maxEditTs;
    } else if (incBlock) {
      nextBlocks.push(incBlock);
      nextBlockTs[k] = incEditTs;
    } else if (curBlock) {
      nextBlocks.push(curBlock);
      nextBlockTs[k] = curEditTs;
    }
    if (maxDelTs > 0 && maxEditTs > maxDelTs) {
      // A newer edit superseded an old tombstone; no tombstone needed.
    }
  }

  const incomingLayoutNewer = incoming.layoutUpdatedAt > current.layoutUpdatedAt;
  const layoutOwner = incomingLayoutNewer ? incoming.workspace : current.workspace;
  const repaired = repairWorkspace({
    ...layoutOwner,
    blocks: nextBlocks,
  });

  const liveKeys = new Set(repaired.blocks.map((b) => idKey(b.id)));
  const cleanBlockTimestamps = {};
  for (const k of [...liveKeys].sort()) {
    cleanBlockTimestamps[k] = nextBlockTs[k] || Math.max(current.layoutUpdatedAt, incoming.layoutUpdatedAt);
  }

  const mergedDoc = {
    schemaVersion: SYNC_SCHEMA_VERSION,
    revision: current.revision + 1,
    updatedBy: writer,
    layoutUpdatedAt: Math.max(current.layoutUpdatedAt, incoming.layoutUpdatedAt),
    blockTimestamps: cleanBlockTimestamps,
    tombstones: pruneTombstones(nextTombstones, now),
    workspace: repaired,
  };

  if (stableSemanticSnapshot(mergedDoc) === stableSemanticSnapshot(current)) {
    return { ok: true, changed: false, merged: true, doc: current };
  }
  return { ok: true, changed: true, merged: true, doc: mergedDoc };
}
