// Rebuilds past codex/opencode conversations from CLI stores for resume history.
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { createRequire } from "node:module";
import { stripHarnessWrapping, isInjectedTurn } from "../terminal/agentHistory.js";
import { recoverFromClaudeTranscript, recoverClaudeBundle, CLAUDE_SESSION_ID_RE } from "./claudeTranscript.js";
import { codexItemEvents } from "./codexItems.js";
import { opencodePartEvents, diffFor } from "./opencodePart.js";
import { antigravityEditDiff, ANTIGRAVITY_PARAM_ALIASES, ANTIGRAVITY_HEADLESS_NOTE_RE } from "./adapters/antigravityAdapter.js";
import { toolStart, toolResult } from "./toolEvent.js";

const require = createRequire(import.meta.url);

const MAX_EVENTS = 200;
const FULL_MAX_EVENTS = 40000;

function eventCapFor(opts = {}) {
  if (Number.isFinite(opts?.maxEvents) && opts.maxEvents > 0) return Math.min(opts.maxEvents, 40000);
  return opts?.full ? FULL_MAX_EVENTS : MAX_EVENTS;
}

// node:sqlite requires Node 22.5+; yields null on older runtimes.
let sqliteModule;
function loadSqlite() {
  if (sqliteModule === undefined) {
    try { sqliteModule = require("node:sqlite"); } catch { sqliteModule = null; }
  }
  return sqliteModule;
}

const HARNESS_TURN_RE = /^\s*<(environment_context|turn_aborted)>/;
// Filter out harness/injected turns to prevent synthetic prompts appearing as user messages.
const isHarnessTurn = (text) => HARNESS_TURN_RE.test(text) || isInjectedTurn(text);

// ── Codex: ~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl ──

// Memoize rollout paths since thread IDs map 1:1 to immutable rollout files.
const rolloutPathCache = new Map();

function findCodexRollout(sessionId, cwd) {
  const key = `${cwd}\n${sessionId}`;
  if (rolloutPathCache.has(key)) return rolloutPathCache.get(key);

  const root = process.env.CODEX_HOME?.trim() || path.join(os.homedir(), ".codex");
  const sessionsDir = path.join(root, "sessions");
  if (!fs.existsSync(sessionsDir)) return null;

  // Match exact suffix to prevent short session IDs matching unintended files.
  const suffix = `-${sessionId}.jsonl`;
  const years = fs.readdirSync(sessionsDir).filter((y) => /^\d{4}$/.test(y)).sort().reverse();
  for (const year of years) {
    const months = safeReadDir(path.join(sessionsDir, year)).sort().reverse();
    for (const month of months) {
      const days = safeReadDir(path.join(sessionsDir, year, month)).sort().reverse();
      for (const day of days) {
        const dir = path.join(sessionsDir, year, month, day);
        for (const name of safeReadDir(dir)) {
          if (!name.endsWith(suffix)) continue;
          const file = path.join(dir, name);
          if (cwd && !rolloutMatchesCwd(file, cwd)) continue;
          rolloutPathCache.set(key, file);
          return file;
        }
      }
    }
  }
  return null;
}

function safeReadDir(dir) {
  try { return fs.readdirSync(dir); } catch { return []; }
}

// Validate cwd in session_meta so same-named sessions from other projects are rejected.
function rolloutMatchesCwd(file, cwd) {
  try {
    const first = fs.readFileSync(file, "utf8").split("\n", 1)[0];
    const rec = JSON.parse(first);
    return !rec?.payload?.cwd || sameDir(rec.payload.cwd, cwd);
  } catch {
    return true;
  }
}

// Compare canonical realpaths to handle macOS symlinks (e.g. /tmp -> /private/tmp).
function sameDir(a, b) {
  const real = (p) => { try { return fs.realpathSync(p); } catch { return path.resolve(p); } };
  return real(a) === real(b);
}

// Cache rollout lines keyed by mtime/size to avoid re-reading growing rollout files.
// Bounded, LRU: whole-file line arrays are heavy, and an unbounded map is a slow leak.
const ROLLOUT_CACHE_MAX = 24;
const codexRolloutCache = new Map();

function readRolloutLines(file) {
  let stat;
  try { stat = fs.statSync(file); } catch { return null; }
  const hit = codexRolloutCache.get(file);
  if (hit && hit.mtimeMs === stat.mtimeMs && hit.size === stat.size) {
    codexRolloutCache.delete(file);
    codexRolloutCache.set(file, hit);
    return hit.lines;
  }
  let lines;
  try { lines = fs.readFileSync(file, "utf8").trim().split("\n"); } catch { return null; }
  codexRolloutCache.delete(file);
  codexRolloutCache.set(file, { mtimeMs: stat.mtimeMs, size: stat.size, lines });
  if (codexRolloutCache.size > ROLLOUT_CACHE_MAX) {
    codexRolloutCache.delete(codexRolloutCache.keys().next().value);
  }
  return lines;
}

export function readCodexFileChanges(cwd, sessionId) {
  if (!cwd || !sessionId) return null;
  const file = findCodexRollout(sessionId, cwd);
  if (!file) return null;

  const lines = readRolloutLines(file);
  if (!lines) return null;

  const out = {};
  for (const line of lines) {
    if (!line.includes('"FileChange"')) continue;
    let rec;
    try { rec = JSON.parse(line); } catch { continue; }
    const item = rec.payload?.item;
    if (item?.type !== "FileChange") continue;
    for (const [p, change] of Object.entries(item.changes || {})) {
      out[p] = { patch: change.unified_diff || "", content: change.content || "" };
    }
  }
  return out;
}

// Rollout file contains parsed_cmd omitted from the live exec --json stream.
export function readCodexParsedCommands(cwd, sessionId) {
  if (!cwd || !sessionId) return null;
  const file = findCodexRollout(sessionId, cwd);
  if (!file) return null;

  const lines = readRolloutLines(file);
  if (!lines) return null;

  const out = {};
  for (const line of lines) {
    if (!line.includes("parsed_cmd")) continue;
    let item;
    try { item = JSON.parse(line).payload?.item; } catch { continue; }
    if (item?.id && Array.isArray(item.parsed_cmd)) out[item.id] = item.parsed_cmd;
  }
  return out;
}

const CODEX_EVENTS_CACHE_MAX = 12;
const codexEventsCache = new Map();

const parseEventTs = (raw) => {
  if (typeof raw === "number" && Number.isFinite(raw)) return raw;
  if (typeof raw === "string" && raw) {
    const ms = Date.parse(raw);
    if (Number.isFinite(ms)) return ms;
  }
  return undefined;
};

function extractCodexReasoningText(payload) {
  if (!payload || typeof payload !== "object") return "";
  const parts = [];
  const collect = (arr) => {
    if (!Array.isArray(arr)) return;
    for (const entry of arr) {
      if (typeof entry === "string" && entry.trim()) parts.push(entry.trim());
      else if (entry && typeof entry.text === "string" && entry.text.trim()) parts.push(entry.text.trim());
    }
  };
  // Modern Codex puts full reasoning text in `content` (`reasoning_text`) or `raw_content` (on item_completed)
  // while `summary` / `summary_text` is often empty; prefer full content when present, fall back to summary.
  collect(payload.content);
  if (parts.length === 0) collect(payload.raw_content);
  if (parts.length === 0) collect(payload.summary);
  if (parts.length === 0) collect(payload.summary_text);
  return parts.join("\n\n").trim();
}

export function recoverFromCodexTranscript(cwd, sessionId, opts = {}) {
  if (!cwd || !sessionId) return null;
  const file = findCodexRollout(sessionId, cwd);
  if (!file) return null;

  let stat;
  try { stat = fs.statSync(file); } catch { return null; }
  const cached = codexEventsCache.get(file);
  if (cached && cached.mtimeMs === stat.mtimeMs && cached.size === stat.size) {
    codexEventsCache.delete(file);
    codexEventsCache.set(file, cached);
    return tailFromLastUser(cached.events, eventCapFor(opts));
  }

  const lines = readRolloutLines(file);
  if (!lines) return null;

  const recs = [];
  for (const line of lines) {
    if (!line.trim()) continue;
    try { recs.push(JSON.parse(line)); } catch {}
  }

  // Merge tool calls and item_completed by kind/order to deduplicate mismatched IDs.
  const itemsAhead = new Map();
  const itemAt = new Map();
  const calls = [];
  let hasResponseMessages = false;
  let hasWebSearchItem = false;
  for (let i = 0; i < recs.length; i++) {
    const p = recs[i].payload || {};
    if (recs[i].type === "event_msg" && p.type === "item_completed" && p.item) {
      if (p.item.type === "WebSearch" || p.item.type === "web_search") hasWebSearchItem = true;
      const kind = codexToolKind(itemToolName(p.item));
      if (!itemsAhead.has(kind)) itemsAhead.set(kind, []);
      itemsAhead.get(kind).push(i);
      if (p.item.id) itemAt.set(p.item.id, i);
    } else if (recs[i].type === "response_item" && (p.type === "function_call" || p.type === "custom_tool_call")) {
      calls.push({ at: i, id: p.call_id || p.id, kind: codexToolKind(p.name) });
    } else if (recs[i].type === "response_item" && p.type === "message" && (p.role === "user" || p.role === "assistant")) {
      hasResponseMessages = true;
    }
  }

  // Match calls to items by ID first, then fallback to nearest unclaimed item by kind.
  const claimed = new Set();
  const matchOf = new Map();
  for (const call of calls) {
    const j = itemAt.get(call.id);
    if (j === undefined || claimed.has(j)) continue;
    claimed.add(j);
    matchOf.set(call.at, j);
  }
  for (const call of calls) {
    if (matchOf.has(call.at)) continue;
    let pick;
    let best = Infinity;
    for (const j of itemsAhead.get(call.kind) || []) {
      if (claimed.has(j)) continue;
      const d = Math.abs(j - call.at);
      if (d < best) { best = d; pick = j; }
    }
    if (pick === undefined) continue;
    claimed.add(pick);
    matchOf.set(call.at, pick);
  }

  const events = [];
  let seq = 1;
  // Tracks call names or "covered" marker for deduplicated items.
  const byCallId = new Map();
  const seenReasoningIds = new Set();
  const push = (ev, ts) => events.push({ seq: seq++, ...(ts !== undefined ? { timestamp: ts } : {}), ...ev });

  for (let i = 0; i < recs.length; i++) {
    const rec = recs[i];
    const p = rec.payload || {};
    const ts = parseEventTs(rec.timestamp);

    if (rec.type === "event_msg") {
      if (p.type === "item_completed" && p.item) {
        const itemType = p.item.type;
        if (itemType === "Reasoning" || itemType === "reasoning") {
          const rid = p.item.id || "";
          if (!rid || !seenReasoningIds.has(rid)) {
            const text = extractCodexReasoningText(p.item);
            if (text) {
              if (rid) seenReasoningIds.add(rid);
              push({ event: "thinking", data: { text } }, ts);
            }
          }
          continue;
        }
        if (!hasResponseMessages && (itemType === "UserMessage" || itemType === "AgentMessage")) {
          const text = (p.item.content || [])
            .map((c) => c?.text || (typeof c === "string" ? c : ""))
            .join("");
          if (text.trim()) {
            if (itemType === "UserMessage") {
              if (!isHarnessTurn(text)) {
                const clean = stripHarnessWrapping(text);
                if (clean) push({ event: "user_message", data: { text: clean } }, ts);
              }
            } else {
              const clean = stripHarnessWrapping(text);
              if (clean) {
                push({ event: "delta", data: { text: clean } }, ts);
                push({ event: "turn_complete", data: { stats: {} } }, ts);
              }
            }
          }
          continue;
        }
        for (const ev of codexItemEvents(p)) push(ev, ts);
      }
      continue;
    }

    if (rec.type !== "response_item") continue;

    if (p.type === "message") {
      // Skip developer-role messages (skills and MCP instructions).
      if (p.role !== "user" && p.role !== "assistant") continue;
      const text = (p.content || [])
        .map((c) => c?.text || (typeof c === "string" ? c : ""))
        .join("");
      if (!text.trim()) continue;
      if (p.role === "user") {
        if (isHarnessTurn(text)) continue;
        const clean = stripHarnessWrapping(text);
        if (!clean) continue;
        push({ event: "user_message", data: { text: clean } }, ts);
      } else {
        const clean = stripHarnessWrapping(text);
        if (!clean) continue;
        push({ event: "delta", data: { text: clean } }, ts);
        push({ event: "turn_complete", data: { stats: {} } }, ts);
      }
    } else if (p.type === "reasoning") {
      const rid = p.id || "";
      if (rid && seenReasoningIds.has(rid)) continue;
      const text = extractCodexReasoningText(p);
      if (text) {
        if (rid) seenReasoningIds.add(rid);
        push({ event: "thinking", data: { text } }, ts);
      }
    } else if (p.type === "web_search_call" && !hasWebSearchItem) {
      const id = p.id || `web_search-${i}`;
      const query = p.action?.query || p.action?.url || p.query || "";
      push(toolStart({ id, name: "web_search", input: query ? { query } : {} }), ts);
      push(toolResult({ id, name: "web_search", output: p.action?.url || "" }), ts);
    } else if (p.type === "function_call" || p.type === "custom_tool_call") {
      const id = p.call_id || p.id;
      // Skip function call if an item already describes it.
      if (matchOf.has(i)) {
        byCallId.set(id, "covered");
        continue;
      }
      byCallId.set(id, p.name || "");
      push(codexCallStart(id, p.name, p.arguments ?? p.input), ts);
    } else if (p.type === "function_call_output" || p.type === "custom_tool_call_output") {
      const id = p.call_id || p.id;
      const name = byCallId.get(id) || "";
      byCallId.delete(id);
      if (name === "covered") continue;
      push(codexCallResult(id, name, p.output), ts);
    }
  }

  if (events.length === 0) return null;
  const normalized = events.map((e, i) => ({ ...e, seq: i + 1 }));
  codexEventsCache.delete(file);
  codexEventsCache.set(file, { mtimeMs: stat.mtimeMs, size: stat.size, events: normalized });
  if (codexEventsCache.size > CODEX_EVENTS_CACHE_MAX) {
    codexEventsCache.delete(codexEventsCache.keys().next().value);
  }
  return tailFromLastUser(normalized, eventCapFor(opts));
}

// ── Codex's fallback source: the `response_item` tool records ──
// Maps raw response_item function calls to wire tool events when items are absent.

/** The wire tool name an item type maps to, or "" when it is not a tool at all. */
function itemToolName(item) {
  return codexItemEvents({ ...item, status: "started" })[0]?.data?.name || "";
}

/** The wire tool name a CLI call name produces. */
function codexToolKind(name) {
  return name === "exec_command" || name === "shell" ? "command"
    : name === "apply_patch" || name === "exec" ? "file_change"
    : name || "tool";
}

/** Paths an apply_patch script names, in the order it names them. */
function patchPaths(text) {
  const out = [];
  for (const m of String(text || "").matchAll(/^\*\*\* (?:Add|Update|Delete) File: (.+)$/gm)) out.push(m[1].trim());
  return out;
}

/** The same argument object the item log would have carried, for the two mapped names. */
function codexCallInput(name, raw) {
  if (name === "exec_command" || name === "shell") {
    let args = raw;
    try { args = JSON.parse(raw); } catch {}
    return { command: typeof args === "string" ? args : args?.cmd || args?.command || "" };
  }
  if (name === "apply_patch" || name === "exec") {
    const paths = patchPaths(raw);
    return paths.length ? { file_path: paths[0], path: paths[0], paths } : { input: String(raw || "") };
  }
  // An MCP call arrives as `mcp__<server>__<tool>`; its arguments are JSON.
  try { return JSON.parse(raw) ?? {}; } catch { return {}; }
}

function codexCallStart(id, name, raw) {
  return toolStart({ id, name: codexToolKind(name), input: codexCallInput(name, raw) });
}

function codexCallResult(id, name, output) {
  const tool = codexToolKind(name);
  const text = Array.isArray(output) ? output.map((c) => c?.text || "").join("") : (output ?? "");
  return toolResult({ id, name: tool, output: typeof text === "string" ? text : JSON.stringify(text) });
}

// Normalize Antigravity PascalCase tool parameters to lowercase wire names — the shared
// map lives in the adapter, so the live stream and this recovery read agree on one shape.
function normalizeAntigravityArgs(args) {
  const out = {};
  for (const [key, value] of Object.entries(args || {})) {
    // Strip enclosing quotes from compact transcript values.
    const clean = typeof value === "string" && value.startsWith('"')
      ? value.replace(/^"|"$/g, "")
      : value;
    out[ANTIGRAVITY_PARAM_ALIASES[key] || key] = clean;
  }
  return out;
}

// ── Antigravity: ~/.gemini/antigravity-cli/brain/<id>/.system_generated/logs/transcript.jsonl ──
const ANTIGRAVITY_CACHE_MAX = 12;
const antigravityEventsCache = new Map();

export function recoverFromAntigravityTranscript(cwd, sessionId, opts = {}) {
  // Validate sessionId before using as path segment; cwd is ignored (store is keyed by ID).
  if (!sessionId || !CLAUDE_SESSION_ID_RE.test(sessionId)) return null;
  const root = process.env.ANTIGRAVITY_HOME?.trim() || path.join(os.homedir(), ".gemini", "antigravity-cli");
  const logsDir = path.join(root, "brain", sessionId, ".system_generated", "logs");
  // Prefer transcript_full.jsonl over quoted transcript.jsonl when present.
  const file = ["transcript_full.jsonl", "transcript.jsonl"]
    .map((name) => path.join(logsDir, name))
    .find((p) => fs.existsSync(p));
  if (!file) return null;

  let stat;
  try { stat = fs.statSync(file); } catch { return null; }
  const cached = antigravityEventsCache.get(file);
  if (cached && cached.mtimeMs === stat.mtimeMs && cached.size === stat.size) {
    antigravityEventsCache.delete(file);
    antigravityEventsCache.set(file, cached);
    return tailFromLastUser(cached.events, eventCapFor(opts));
  }

  let lines;
  try {
    lines = fs.readFileSync(file, "utf8").trim().split("\n");
  } catch {
    return null;
  }

  const events = [];
  const pending = [];
  let seq = 1;
  let lastErrorText = "";
  const pushAgy = (ev, ts) => events.push({ seq: seq++, ...(ts !== undefined ? { timestamp: ts } : {}), ...ev });
  for (let idx = 0; idx < lines.length; idx++) {
    const line = lines[idx];
    if (!line.trim()) continue;
    let rec;
    try { rec = JSON.parse(line); } catch { continue; }
    const ts = parseEventTs(rec.created_at || rec.timestamp);

    if (rec.type === "USER_INPUT") {
      lastErrorText = "";
      // Strip harness context wrapper, then the adapter's own headless note — the bubble
      // must show what the user typed, not the plumbing that rode along.
      const text = stripHarnessWrapping(rec.content || "").replace(ANTIGRAVITY_HEADLESS_NOTE_RE, "");
      if (text) pushAgy({ event: "user_message", data: { text } }, ts);
      continue;
    }
    if (rec.type === "ERROR_MESSAGE") {
      const errMsg = String(rec.error || rec.content || "").trim();
      // Skip transient retry attempts (attempt N) when the very next record is another retry/recovery;
      // preserve terminal/non-retry errors so real failures are visible in history.
      const isRetryAttempt = /\(attempt \d+\)/i.test(errMsg);
      if (errMsg && !isRetryAttempt && errMsg !== lastErrorText) {
        lastErrorText = errMsg;
        pushAgy({ event: "error", data: { message: errMsg } }, ts);
      }
      continue;
    }
    if (rec.type !== "PLANNER_RESPONSE" && rec.type !== "GENERIC") continue;
    lastErrorText = "";

    if (rec.thinking?.trim()) pushAgy({ event: "thinking", data: { text: rec.thinking } }, ts);

    const calls = rec.tool_calls || [];
    for (let cIdx = 0; cIdx < calls.length; cIdx++) {
      const call = calls[cIdx];
      // Disambiguate parallel calls to the same tool within one PLANNER_RESPONSE (e.g., 3x read_file)
      // so structured clients keying by callId never collapse multiple parallel calls into one row.
      const id = calls.length > 1 ? `${call.name}-${rec.step_index}-${cIdx}` : `${call.name}-${rec.step_index}`;
      pending.push({ id, call });
      pushAgy({ event: "tool_start", data: { id, name: call.name, input: normalizeAntigravityArgs(call.args) } }, ts);
    }
    // GENERIC step pairs with the oldest pending tool call in FIFO order.
    if (rec.type === "GENERIC" && pending.length) {
      const settled = pending.shift();
      pushAgy({ event: "tool_result", data: { id: settled.id, name: settled.call.name, output: rec.content || "" } }, ts);
      // Emit diff event for landed edits matching live stream behavior.
      const diff = antigravityEditDiff(settled.call.name, normalizeAntigravityArgs(settled.call.args));
      if (diff) pushAgy({ event: "diff", data: diff }, ts);
      continue;
    }
    if (rec.content?.trim()) {
      pushAgy({ event: "delta", data: { text: rec.content } }, ts);
      pushAgy({ event: "turn_complete", data: { stats: {} } }, ts);
    }
  }

  if (events.length === 0) return null;
  antigravityEventsCache.delete(file);
  antigravityEventsCache.set(file, { mtimeMs: stat.mtimeMs, size: stat.size, events });
  if (antigravityEventsCache.size > ANTIGRAVITY_CACHE_MAX) {
    antigravityEventsCache.delete(antigravityEventsCache.keys().next().value);
  }
  return tailFromLastUser(events, eventCapFor(opts));
}

// ── OpenCode: ~/.local/share/opencode/opencode.db (message + part tables) ──

export function recoverFromOpencodeTranscript(cwd, sessionId, opts = {}) {
  if (!cwd || !sessionId) return null;
  const sqlite = loadSqlite();
  if (!sqlite) return null;

  const dbPath = path.join(os.homedir(), ".local", "share", "opencode", "opencode.db");
  if (!fs.existsSync(dbPath)) return null;

  let db;
  try {
    db = new sqlite.DatabaseSync(dbPath, { readOnly: true });
    // Validate session directory matches cwd to prevent cross-project resume.
    const session = db.prepare("SELECT directory FROM session WHERE id = ?").get(sessionId);
    if (!session) return null;
    if (cwd && session.directory && path.resolve(session.directory) !== path.resolve(cwd)) return null;

    const parts = db.prepare(
      "SELECT p.message_id AS mid, p.data AS pdata, m.data AS mdata " +
      "FROM part p JOIN message m ON m.id = p.message_id " +
      "WHERE p.session_id = ? ORDER BY p.rowid"
    ).all(sessionId);
    if (!parts.length) return null;

    const events = [];
    let seq = 1;
    for (const row of parts) {
      let pd, md;
      try { pd = JSON.parse(row.pdata); md = JSON.parse(row.mdata); } catch { continue; }
      const role = md?.role;
      if (pd.type === "text" && typeof pd.text === "string" && pd.text.trim()) {
        if (role === "user") {
          if (isHarnessTurn(pd.text)) continue;
          const clean = stripHarnessWrapping(pd.text);
          if (!clean) continue;
          events.push({ seq: seq++, event: "user_message", data: { text: clean } });
        } else if (role === "assistant") {
          const clean = stripHarnessWrapping(pd.text);
          if (!clean) continue;
          events.push({ seq: seq++, event: "delta", data: { text: clean } });
          events.push({ seq: seq++, event: "turn_complete", data: { stats: {} } });
        }
      } else if (pd.type === "reasoning" && typeof pd.text === "string" && pd.text.trim()) {
        events.push({ seq: seq++, event: "thinking", data: { text: pd.text } });
      } else if (pd.type === "tool") {
        for (const ev of opencodePartEvents(pd)) events.push({ seq: seq++, ...ev });
      }
    }
    if (events.length === 0) return null;
    return tailFromLastUser(events, eventCapFor(opts));
  } catch {
    return null;
  } finally {
    try { db?.close(); } catch {}
  }
}

// Keep the tail only when exceeding `limit`, starting at a user turn so a replay never opens mid-reply.
function tailFromLastUser(events, limit = MAX_EVENTS) {
  if (events.length <= limit) {
    return events.map((e, i) => ({ ...e, seq: i + 1 }));
  }
  let slice = events.slice(-limit);
  const firstUser = slice.findIndex((e) => e.event === "user_message");
  if (firstUser > 0) slice = slice.slice(firstUser);
  return slice.map((e, i) => ({ ...e, seq: i + 1 }));
}


// omp (oh-my-pi) sessions are append-only JSONL under ~/.omp/agent/sessions:
// a {type:"session", id, cwd} header, then {type:"message", message:{role,
// content}} entries (measured on 18.2.6). The pane replays the same cards the
// live adapter drew: text, thinking, tool calls/results and write diffs.
// omp and pi share session format v3 (pi owns that wire) — one reader, two roots.
export function recoverFromOmpTranscript(cwd, sessionId, root = path.join(os.homedir(), ".omp", "agent", "sessions")) {
  if (!cwd || !sessionId) return null;
  if (!fs.existsSync(root)) return null;
  const candidates = [];
  const walk = (dir, depth) => {
    if (depth > 4 || candidates.length > 200) return;
    let names;
    try { names = fs.readdirSync(dir, { withFileTypes: true }); } catch { return; }
    for (const n of names) {
      const full = path.join(dir, n.name);
      if (n.isDirectory()) walk(full, depth + 1);
      else if (n.name.endsWith(".jsonl")) candidates.push(full);
    }
  };
  walk(root, 0);
  let file = null;
  for (const f of candidates) {
    try {
      for (const line of fs.readFileSync(f, "utf8").split("\n").slice(0, 5)) {
        const rec = JSON.parse(line);
        if (rec?.type === "session" && rec.id === sessionId) {
          // Same rule as the opencode reader: no cross-project resume.
          if (cwd && rec.cwd && path.resolve(rec.cwd) !== path.resolve(cwd)) return null;
          file = f;
          break;
        }
      }
    } catch {}
    if (file) break;
  }
  if (!file) return null;

  const events = [];
  const argsById = new Map();
  const textOf = (content) => typeof content === "string"
    ? content
    : (Array.isArray(content) ? content.filter((c) => c?.type === "text").map((c) => c.text).join("") : "");
  for (const line of fs.readFileSync(file, "utf8").split("\n")) {
    let rec;
    try { rec = JSON.parse(line); } catch { continue; }
    if (rec?.type !== "message") continue;
    const msg = rec.message || {};
    if (msg.role === "user") {
      const text = textOf(msg.content);
      if (text.trim()) events.push({ event: "user_message", data: { text } });
    } else if (msg.role === "assistant") {
      const parts = Array.isArray(msg.content) ? msg.content : [];
      for (const part of parts) {
        if (part?.type === "text" && part.text) {
          events.push({ event: "delta", data: { text: part.text } });
          events.push({ event: "turn_complete", data: { stats: { inputTokens: 0, outputTokens: 0, reasoningTokens: 0, totalTurns: 1 }, result: "", isError: false, subtype: "" } });
        } else if (part?.type === "thinking" && part.thinking) {
          events.push({ event: "thinking", data: { text: part.thinking } });
        } else if (part?.type === "toolCall" && part.id) {
          argsById.set(part.id, part);
          events.push({ event: "tool_start", data: { id: part.id, name: part.name || "tool", input: part.arguments || {}, status: "running" } });
        }
      }
    } else if (msg.role === "toolResult") {
      const args = argsById.get(msg.toolCallId);
      const failed = Boolean(msg.isError);
      const output = textOf(msg.content);
      events.push({ event: "tool_result", data: failed
        ? { id: msg.toolCallId, name: msg.toolName || "tool", error: output || "Tool failed.", status: "error" }
        : { id: msg.toolCallId, name: msg.toolName || "tool", output, status: "done" } });
      if (!failed && args && (msg.toolName === "write" || msg.toolName === "edit")) {
        const diff = diffFor(msg.toolName, args.arguments || {});
        if (diff) events.push({ event: "diff", data: diff });
      }
    }
  }
  return events.length ? events : null;
}

// Devin keeps conversations in a SQLite node chain (sessions.db message_nodes);
// every process spawn re-parents a fresh copy, so the rows alone would show the
// same turns many times. The NEWEST node's parent chain is the whole
// conversation as the CLI itself holds it. Text-only v1: tool calls stay in the TUI.
export function recoverFromDevinTranscript(sessionId, opts = {}) {
  if (!sessionId) return null;
  const sqlite = loadSqlite();
  if (!sqlite) return null;
  const dbPath = path.join(os.homedir(), ".local", "share", "devin", "cli", "sessions.db");
  if (!fs.existsSync(dbPath)) return null;
  let db;
  try {
    db = new sqlite.DatabaseSync(dbPath, { readOnly: true });
    const rows = db.prepare(
      "SELECT node_id, parent_node_id, chat_message FROM message_nodes WHERE session_id = ? ORDER BY row_id ASC"
    ).all(sessionId);
    if (!rows.length) return null;
    // Walk the newest node's parents to the root — that chain is the latest full copy.
    const byId = new Map(rows.map((r) => [r.node_id, r]));
    const chain = [];
    let cur = rows[rows.length - 1];
    const limit = eventCapFor(opts);
    while (cur && chain.length < limit) {
      chain.push(cur);
      cur = cur.parent_node_id == null ? null : byId.get(cur.parent_node_id);
    }
    chain.reverse();

    const events = [];
    for (const row of chain) {
      let msg = null;
      try { msg = JSON.parse(row.chat_message || ""); } catch { continue; }
      const text = String(msg?.content || "").trim();
      if (!text || msg?.role === "system") continue;
      if (msg.role === "user") {
        // Pasted images ride as "[Image N: path]" lines — the file is gone by resume time.
        const clean = text.split("\n").filter((l) => !/^\[Image \d+:/.test(l)).join("\n").trim();
        if (clean && !isInjectedTurn(clean)) events.push({ event: "user_message", data: { text: clean } });
      } else if (msg.role === "assistant") {
        events.push({ event: "delta", data: { text } });
        events.push({ event: "turn_complete", data: { stats: { inputTokens: 0, outputTokens: 0, totalTurns: 1 }, result: "", isError: false, subtype: "end_turn" } });
      }
    }
    return events.length ? events : null;
  } catch {
    return null;
  } finally {
    try { db?.close(); } catch {}
  }
}

// Hermes keeps the conversation in state.db (messages table) — resume replays the
// chat rows; reasoning rides the thought column, tool rows stay out like devin's.
export function recoverFromHermesTranscript(sessionId, opts = {}) {
  if (!sessionId) return null;
  const sqlite = loadSqlite();
  if (!sqlite) return null;
  const dbPath = path.join(os.homedir(), ".hermes", "state.db");
  if (!fs.existsSync(dbPath)) return null;
  let db;
  try {
    db = new sqlite.DatabaseSync(dbPath, { readOnly: true });
    const rows = db.prepare(
      "SELECT role, content, reasoning FROM messages WHERE session_id = ? ORDER BY timestamp ASC, id ASC LIMIT ?"
    ).all(sessionId, eventCapFor(opts));
    const events = [];
    for (const row of rows) {
      const text = typeof row?.content === "string" ? row.content.trim() : "";
      const thought = typeof row?.reasoning === "string" ? row.reasoning.trim() : "";
      if (row.role === "user") {
        if (text && !isInjectedTurn(text)) events.push({ event: "user_message", data: { text } });
      } else if (row.role === "assistant") {
        if (thought) events.push({ event: "thinking", data: { text: thought } });
        if (text) {
          events.push({ event: "delta", data: { text } });
          events.push({ event: "turn_complete", data: { stats: { inputTokens: 0, outputTokens: 0, totalTurns: 1 }, result: "", isError: false, subtype: "end_turn" } });
        }
      }
    }
    return events.length ? events : null;
  } catch {
    return null;
  } finally {
    try { db?.close(); } catch {}
  }
}

// Dispatches transcript recovery by engine; leafOverride is Claude-specific for rewind.
// Engine → rebuild its event log from the CLI's own transcript; an engine with no
// reader has nothing to recover from.
const TRANSCRIPT_RECOVERERS = {
  claude: (cwd, sessionId, leafOverride) => recoverFromClaudeTranscript(cwd, sessionId, 1, leafOverride),
  codex: (cwd, sessionId, _leaf, opts) => recoverFromCodexTranscript(cwd, sessionId, opts),
  opencode: (cwd, sessionId, _leaf, opts) => recoverFromOpencodeTranscript(cwd, sessionId, opts),
  antigravity: (cwd, sessionId, _leaf, opts) => recoverFromAntigravityTranscript(cwd, sessionId, opts),
  omp: (cwd, sessionId) => recoverFromOmpTranscript(cwd, sessionId),
  pi: (cwd, sessionId) => recoverFromOmpTranscript(cwd, sessionId, path.join(os.homedir(), ".pi", "agent", "sessions")),
  devin: (_cwd, sessionId, _leaf, opts) => recoverFromDevinTranscript(sessionId, opts),
  hermes: (_cwd, sessionId, _leaf, opts) => recoverFromHermesTranscript(sessionId, opts)
};

export function recoverFromTranscript(engine, cwd, sessionId, leafOverride = null, opts = {}) {
  return TRANSCRIPT_RECOVERERS[engine]?.(cwd, sessionId, leafOverride, opts) ?? null;
}

/**
 * The log AND the session state from one read of the CLI's store. Only claude keeps
 * state worth reading out of a transcript; every other engine answers with the log
 * alone, which is all it ever had.
 */
export function recoverBundleFromTranscript(engine, cwd, sessionId, leafOverride = null) {
  if (engine === "claude") return recoverClaudeBundle(cwd, sessionId, { leafOverride });
  return { events: TRANSCRIPT_RECOVERERS[engine]?.(cwd, sessionId, leafOverride, { full: true }) ?? null, state: null };
}

function readTailText(file, maxBytes = 160 * 1024) {
  let fd;
  try {
    const size = fs.statSync(file).size;
    if (size <= 0) return "";
    const len = Math.min(size, maxBytes);
    const buf = Buffer.allocUnsafe(len);
    fd = fs.openSync(file, "r");
    const n = fs.readSync(fd, buf, 0, len, size - len);
    return buf.subarray(0, n).toString("utf8");
  } catch {
    return "";
  } finally {
    if (fd !== undefined) try { fs.closeSync(fd); } catch {}
  }
}

function findClaudeTranscriptFile(cwd, cliSessionId) {
  if (!cliSessionId || !CLAUDE_SESSION_ID_RE.test(cliSessionId)) return null;
  const projectsDir = path.join(os.homedir(), ".claude", "projects");
  if (cwd) {
    const safeCwd = String(cwd).replace(/[/\\:]/g, "-");
    for (const candidate of [
      path.join(projectsDir, safeCwd, `${cliSessionId}.jsonl`),
      path.join(projectsDir, `-${safeCwd}`, `${cliSessionId}.jsonl`)
    ]) {
      if (fs.existsSync(candidate)) return candidate;
    }
  }
  for (const entry of safeReadDir(projectsDir)) {
    const candidate = path.join(projectsDir, entry, `${cliSessionId}.jsonl`);
    if (fs.existsSync(candidate)) return candidate;
  }
  return null;
}

/**
 * Fast tail-only lookup of the actual model (and reasoning effort) used by the latest turn
 * in an existing CLI conversation, without parsing multi-megabyte transcripts from byte 0.
 */
export function readLatestSessionModel(engine, cwd, sessionId) {
  if (!engine || !sessionId) return { model: "", effort: "" };
  try {
    if (engine === "claude") {
      const file = findClaudeTranscriptFile(cwd, sessionId);
      if (!file) return { model: "", effort: "" };
      const lines = readTailText(file).split("\n");
      for (let i = lines.length - 1; i >= 0; i--) {
        const line = lines[i];
        if (!line || !line.includes('"model"')) continue;
        try {
          const rec = JSON.parse(line);
          const m = rec?.message?.model;
          if (typeof m === "string" && m.trim() && m !== "<synthetic>") {
            return { model: m.trim(), effort: "" };
          }
        } catch {}
      }
      return { model: "", effort: "" };
    }
    if (engine === "codex") {
      const file = findCodexRollout(sessionId, cwd);
      if (!file) return { model: "", effort: "" };
      const lines = readTailText(file).split("\n");
      let model = "";
      let effort = "";
      for (let i = lines.length - 1; i >= 0; i--) {
        const line = lines[i];
        if (!line || !line.includes('"turn_context"')) continue;
        try {
          const rec = JSON.parse(line);
          if (rec?.type === "turn_context") {
            const p = rec.payload || {};
            if (!model && typeof p.model === "string" && p.model.trim()) model = p.model.trim();
            const e = p.effort || p.reasoning_effort || p.collaboration_mode?.settings?.reasoning_effort || "";
            if (!effort && typeof e === "string" && e.trim()) effort = e.trim();
            if (model) break;
          }
        } catch {}
      }
      return { model, effort };
    }
    if (engine === "antigravity") {
      if (!CLAUDE_SESSION_ID_RE.test(sessionId)) return { model: "", effort: "" };
      const root = process.env.ANTIGRAVITY_HOME?.trim() || path.join(os.homedir(), ".gemini", "antigravity-cli");
      const logsDir = path.join(root, "brain", sessionId, ".system_generated", "logs");
      const file = ["transcript_full.jsonl", "transcript.jsonl"]
        .map((name) => path.join(logsDir, name))
        .find((p) => fs.existsSync(p));
      if (file) {
        const lines = readTailText(file).split("\n");
        for (let i = lines.length - 1; i >= 0; i--) {
          const line = lines[i];
          if (!line || !line.includes('"model"')) continue;
          try {
            const rec = JSON.parse(line);
            const m = rec?.model || rec?.metadata?.model;
            if (typeof m === "string" && m.trim()) return { model: m.trim(), effort: "" };
          } catch {}
        }
      }
      return { model: "", effort: "" };
    }
    if (engine === "opencode") {
      const sqlite = loadSqlite();
      const dbPath = path.join(os.homedir(), ".local", "share", "opencode", "opencode.db");
      if (sqlite && fs.existsSync(dbPath)) {
        const db = new sqlite.DatabaseSync(dbPath, { readOnly: true });
        try {
          const row = db.prepare("SELECT data FROM message WHERE session_id = ? ORDER BY rowid DESC LIMIT 6").all(sessionId);
          for (const r of row) {
            try {
              const d = JSON.parse(r.data);
              const pid = d?.providerID || d?.model?.providerID;
              const mid = d?.modelID || d?.model?.modelID || d?.model?.id;
              if (mid) return { model: pid && !mid.includes("/") ? `${pid}/${mid}` : mid, effort: "" };
            } catch {}
          }
        } finally {
          try { db.close(); } catch {}
        }
      }
    }
  } catch {}
  return { model: "", effort: "" };
}
