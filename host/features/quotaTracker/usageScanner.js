// Local AI CLI usage & cost scanner (port of UsageEngine.swift / T3 Code UsageService)
// exposing Cost & Token statistics over Socket.IO (`usage:get`) for Mac remote & iOS clients.
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { createRequire } from "node:module";

const require = createRequire(import.meta.url);

const PROVIDER_ORDER = ["codex", "claude", "antigravity", "opencode", "cursor", "grok", "gemini", "kimi"];

const ANTIGRAVITY_MODEL_IDS = {
  246: "gemini-2.5-pro", 312: "gemini-2.5-flash", 313: "gemini-2.5-flash-thinking",
  329: "gemini-2.5-flash-thinking", 330: "gemini-2.5-flash-lite",
  281: "claude-sonnet-4", 282: "claude-sonnet-4", 290: "claude-opus-4", 291: "claude-opus-4",
  333: "claude-sonnet-4-5", 334: "claude-sonnet-4-5", 340: "claude-haiku-4-5", 341: "claude-haiku-4-5",
  342: "gpt-oss-120b-medium", 1026: "claude-opus-4-6", 1035: "claude-sonnet-4-6",
  1016: "gemini-3.1-pro", 1036: "gemini-3.1-pro", 1037: "gemini-3.1-pro",
  1018: "gemini-3-flash-preview", 1084: "gemini-3-flash-preview", 1047: "gemini-3-flash-preview",
  1020: "gemini-3.5-flash-medium", 1021: "gemini-3.1-flash-image", 1050: "gemini-3.1-flash-lite",
  1071: "gemini-3.6-flash-high", 1072: "gemini-3.6-flash-medium", 1073: "gemini-3.6-flash-low",
  1132: "gemini-3.5-flash-high", 1133: "gemini-3.5-flash-high", 1187: "gemini-3.5-flash-extra-low",
  1196: "gemini-3.6-flash", 1266: "gemini-3.6-flash",
  1298: "gemini-3.7-flash-high", 1299: "gemini-3.7-flash-medium", 1300: "gemini-3.7-flash-low", 1301: "gemini-3.7-flash-tiered",
  1318: "gemini-3.8-flash-high", 1319: "gemini-3.8-flash-medium", 1320: "gemini-3.8-flash-low", 1322: "gemini-3.8-flash-tiered",
  1402: "claude-opus-5-5",
  1417: "gemini-4-argon", 1418: "gemini-4-argon", 1419: "gemini-4-argon",
  1427: "gemini-4-carbon", 1437: "gemini-4-carbon",
  1525: "gemini-4-hydrogen", 1526: "gemini-4-hydrogen", 1527: "gemini-4-hydrogen",
  1532: "gemini-4-neon", 1533: "gemini-4-neon",
  1537: "gemini-pro-orchestrator-neon", 1667: "gemini-pro-orchestrator", 1669: "gemini-4-hydrogen-orchestrator"
};

const ANTIGRAVITY_SUFFIXES = [
  "-extra-low", "-low", "-medium", "-high", "-tiered", "-control",
  "-thinking", "-agent", "-orchestrator", "-trial", "-n", "-r"
];

const FIRST_PARTY_VENDORS = new Set(["anthropic", "deepseek", "gemini", "meta", "mistral", "openai", "xai"]);

const fileCache = new Map();
let cachedRates = null;

function makeRate(inM, outM, cacheReadM = null, cacheWriteM = null) {
  const input = inM / 1_000_000;
  const output = outM / 1_000_000;
  const cacheRead = (cacheReadM ?? inM * 0.1) / 1_000_000;
  const cacheWrite = (cacheWriteM ?? inM * 1.25) / 1_000_000;
  return { input, output, cacheRead, cacheWrite, cacheWrite1h: cacheWrite };
}

function builtInRates() {
  return {
    "claude-opus-5-5": makeRate(5, 25, 0.5, 6.25),
    "claude-opus-5.5": makeRate(5, 25, 0.5, 6.25),
    "claude-sonnet-5-5": makeRate(3, 15, 0.3, 3.75),
    "claude-sonnet-5.5": makeRate(3, 15, 0.3, 3.75),
    "claude-haiku-5-5": makeRate(0.8, 4, 0.08, 1.0),
    "claude-haiku-5.5": makeRate(0.8, 4, 0.08, 1.0),
    "claude-opus-4-6": makeRate(5, 25, 0.5, 6.25),
    "claude-opus-4-5": makeRate(5, 25, 0.5, 6.25),
    "claude-opus-4-1": makeRate(15, 75, 1.5, 18.75),
    "claude-opus-4": makeRate(15, 75, 1.5, 18.75),
    "claude-sonnet-4-6": makeRate(3, 15, 0.3, 3.75),
    "claude-sonnet-4-5": makeRate(3, 15, 0.3, 3.75),
    "claude-sonnet-4": makeRate(3, 15, 0.3, 3.75),
    "claude-haiku-4-5": makeRate(0.8, 4, 0.08, 1.0),
    "gpt-5.5": makeRate(2.5, 15, 0.25, 2.5),
    "gpt-5.4": makeRate(2.5, 15, 0.25, 2.5),
    "gpt-5.4-mini": makeRate(0.75, 4.5, 0.075, 0.75),
    "gpt-5.3-codex": makeRate(1.75, 14, 0.175, 1.75),
    "gpt-5.2": makeRate(1.75, 14, 0.175, 1.75),
    "gpt-5": makeRate(1.25, 10, 0.125, 1.25),
    "o3": makeRate(2.0, 8.0, 0.5, 2.0),
    "gemini-2.5-pro": makeRate(1.25, 10, 0.31, 1.25),
    "gemini-2.5-flash": makeRate(0.3, 2.5, 0.075, 0.3),
    "gemini-3.1-pro": makeRate(2.0, 12, 0.2, 2.0),
    "gemini-3-flash-preview": makeRate(0.5, 3.0, 0.05, 0.5),
    "gemini-4-neon": makeRate(1.25, 10, 0.31, 1.25),
    "gemini-4-carbon": makeRate(1.25, 10, 0.31, 1.25),
    "gemini-4-argon": makeRate(0.5, 3.0, 0.05, 0.5),
    "gemini-4-hydrogen": makeRate(0.3, 2.5, 0.075, 0.3),
    "deepseek-v4-pro": makeRate(0.28, 0.42, 0.028, 0.28),
    "deepseek-flash": makeRate(0.14, 0.28, 0.014, 0.14),
    "deepseek-chat": makeRate(0.27, 1.1, 0.07, 0.27),
    "deepseek-reasoner": makeRate(0.55, 2.19, 0.14, 0.55),
    "grok-4": makeRate(3.0, 15.0, 0.75, 3.0),
    "kimi-k2": makeRate(0.6, 2.5, 0.15, 0.6)
  };
}

export function parseLiteLLMRates(raw) {
  const doc = raw?.document && typeof raw.document === "object" ? raw.document : raw;
  if (!doc || typeof doc !== "object") return null;
  const parsed = {};
  const aliases = [];
  for (const [name, entry] of Object.entries(doc)) {
    if (!entry || typeof entry !== "object") continue;
    const input = finiteNum(entry.input_cost_per_token);
    const output = finiteNum(entry.output_cost_per_token);
    if (input === null || output === null) continue;
    const cacheRead = finiteNum(entry.cache_read_input_token_cost) ?? input;
    const cacheWrite = finiteNum(entry.cache_creation_input_token_cost) ?? input;
    const cacheWrite1h = finiteNum(entry.cache_creation_input_token_cost_above_1hr) ?? cacheWrite;
    const rate = { input, output, cacheRead, cacheWrite, cacheWrite1h };
    const key = String(name).trim().toLowerCase();
    if (!key) continue;
    parsed[key] = rate;
    const slash = key.lastIndexOf("/");
    if (slash > 0) {
      const prefix = key.slice(0, slash);
      const bare = key.slice(slash + 1);
      if (bare && bare !== key) aliases.push({ bare, rate, firstParty: FIRST_PARTY_VENDORS.has(prefix) });
    }
  }
  for (const a of aliases) {
    if (a.firstParty && !parsed[a.bare]) parsed[a.bare] = a.rate;
  }
  for (const a of aliases) {
    if (!a.firstParty && !parsed[a.bare]) parsed[a.bare] = a.rate;
  }
  return parsed;
}

function loadRateTable(homeDir) {
  if (cachedRates) return cachedRates;
  const table = builtInRates();
  const candidates = [
    path.join(homeDir, "Library", "Application Support", "9Vibe", "usage-model-rates.json"),
    path.join(homeDir, ".t3", "userdata", "usage-model-rates.json")
  ];
  for (const file of candidates) {
    let raw;
    try {
      raw = JSON.parse(fs.readFileSync(file, "utf8"));
    } catch {
      continue;
    }
    const parsed = parseLiteLLMRates(raw);
    if (parsed && Object.keys(parsed).length > 0) {
      Object.assign(table, parsed);
      break;
    }
  }
  cachedRates = table;
  return table;
}

export function lookupRate(model, table) {
  let key = String(model || "").trim().toLowerCase();
  const bracket = key.indexOf("[");
  if (bracket >= 0) key = key.slice(0, bracket);
  const probe = (candidate) => {
    if (!candidate) return null;
    if (table[candidate]) return table[candidate];
    const dashed = candidate.replace(/\./g, "-");
    if (table[dashed]) return table[dashed];
    const dotted = candidate.replace(/-5-5/g, "-5.5").replace(/-4-6/g, "-4.6").replace(/-4-5/g, "-4.5");
    if (table[dotted]) return table[dotted];
    if (candidate.length > 9 && /^-\d{8}$/.test(candidate.slice(-9))) {
      const stem = candidate.slice(0, -9);
      if (table[stem]) return table[stem];
      const stemDashed = stem.replace(/\./g, "-");
      if (table[stemDashed]) return table[stemDashed];
    }
    return null;
  };
  const direct = probe(key);
  if (direct) return direct;
  const firstSlash = key.indexOf("/");
  const lastSlash = key.lastIndexOf("/");
  if (firstSlash >= 0 && firstSlash !== lastSlash) {
    const mid = probe(key.slice(firstSlash + 1));
    if (mid) return mid;
  }
  if (lastSlash >= 0) {
    const bare = probe(key.slice(lastSlash + 1));
    if (bare) return bare;
  }
  return null;
}

function posInt(v) {
  const n = Number(v);
  return Number.isFinite(n) && n > 0 ? Math.trunc(n) : 0;
}

function finiteNum(v) {
  if (v === null || v === undefined || v === "") return null;
  const n = Number(v);
  return Number.isFinite(n) ? n : null;
}

function parseTimestampMs(val) {
  if (typeof val === "number" && Number.isFinite(val) && val > 0) {
    return val > 1e12 ? Math.trunc(val) : Math.trunc(val * 1000);
  }
  if (typeof val === "string" && val.trim()) {
    const t = Date.parse(val);
    if (Number.isFinite(t) && t > 0) return t;
  }
  return null;
}

function totalOf(t) {
  return t.uncachedInputTokens + t.cachedInputTokens + t.cacheCreationTokens + t.outputTokens;
}

function zeroTokens() {
  return { uncachedInputTokens: 0, cachedInputTokens: 0, cacheCreationTokens: 0, outputTokens: 0, reasoningTokens: 0 };
}

function addTokens(dst, src) {
  dst.uncachedInputTokens += src.uncachedInputTokens;
  dst.cachedInputTokens += src.cachedInputTokens;
  dst.cacheCreationTokens += src.cacheCreationTokens;
  dst.outputTokens += src.outputTokens;
  dst.reasoningTokens += src.reasoningTokens;
}

function listFiles(root, { suffix = null, exactFileName = null, mtimeCutoffMs = 0 } = {}) {
  if (!fs.existsSync(root)) return [];
  const out = [];
  const stack = [root];
  while (stack.length) {
    const dir = stack.pop();
    let entries;
    try {
      entries = fs.readdirSync(dir, { withFileTypes: true });
    } catch {
      continue;
    }
    for (const ent of entries) {
      if (ent.name.startsWith(".")) continue;
      const full = path.join(dir, ent.name);
      if (ent.isDirectory()) {
        stack.push(full);
        continue;
      }
      if (!ent.isFile()) continue;
      if (exactFileName && ent.name !== exactFileName) continue;
      if (suffix && !ent.name.endsWith(suffix)) continue;
      let st;
      try {
        st = fs.statSync(full);
      } catch {
        continue;
      }
      if (mtimeCutoffMs > 0 && st.mtimeMs < mtimeCutoffMs) continue;
      out.push({ path: full, size: st.size, mtimeMs: st.mtimeMs });
    }
  }
  return out;
}

function cachedRead(file, prefix, parse) {
  const key = `${prefix}:${file.path}`;
  const hit = fileCache.get(key);
  if (hit && hit.size === file.size && hit.mtimeMs === file.mtimeMs) {
    return hit.records;
  }
  const records = parse();
  fileCache.set(key, { size: file.size, mtimeMs: file.mtimeMs, records });
  return records;
}

// 1. Claude Code (~/.claude/projects/**/*.jsonl)
export function parseClaudeLines(content) {
  const out = [];
  for (const line of String(content || "").split("\n")) {
    if (!line.includes("\"usage\"")) continue;
    let rec;
    try {
      rec = JSON.parse(line);
    } catch {
      continue;
    }
    if (rec?.type !== "assistant" || !rec.message?.usage) continue;
    const ts = parseTimestampMs(rec.timestamp);
    const model = typeof rec.message.model === "string" ? rec.message.model : "";
    if (!ts || !model || model === "<synthetic>") continue;
    const usage = rec.message.usage;
    const sessionId = typeof rec.sessionId === "string" ? rec.sessionId : "";
    const msgId = typeof rec.message.id === "string" ? rec.message.id : null;
    const reqId = typeof rec.requestId === "string" ? rec.requestId : null;
    const dedupeKey = msgId || reqId ? `${msgId || ""}:${reqId || ""}` : null;
    const reportedCostUsd = finiteNum(rec.costUSD);
    const cache1h = posInt(usage.cache_creation?.ephemeral_1h_input_tokens);
    out.push({
      provider: "claude",
      timestampMs: ts,
      model,
      rateModel: null,
      sessionId,
      totals: {
        uncachedInputTokens: posInt(usage.input_tokens),
        cachedInputTokens: posInt(usage.cache_read_input_tokens),
        cacheCreationTokens: posInt(usage.cache_creation_input_tokens),
        outputTokens: posInt(usage.output_tokens),
        reasoningTokens: 0
      },
      cacheCreation1hTokens: cache1h,
      reportedCostUsd,
      dedupeKey
    });
    if (Array.isArray(usage.iterations)) {
      usage.iterations.forEach((iter, idx) => {
        if (iter?.type !== "advisor_message") return;
        const advModel = typeof iter.model === "string" ? iter.model : "";
        if (!advModel || advModel === "<synthetic>") return;
        out.push({
          provider: "claude",
          timestampMs: ts,
          model: advModel,
          rateModel: null,
          sessionId,
          totals: {
            uncachedInputTokens: posInt(iter.input_tokens),
            cachedInputTokens: posInt(iter.cache_read_input_tokens),
            cacheCreationTokens: posInt(iter.cache_creation_input_tokens),
            outputTokens: posInt(iter.output_tokens),
            reasoningTokens: 0
          },
          cacheCreation1hTokens: posInt(iter.cache_creation?.ephemeral_1h_input_tokens),
          reportedCostUsd: null,
          dedupeKey: dedupeKey ? `${dedupeKey}:advisor:${idx}` : null
        });
      });
    }
  }
  return out;
}

// 2. Codex (~/.codex/sessions/**/*.jsonl)
function readCodexTotals(raw) {
  if (!raw || raw.input_tokens === undefined || raw.output_tokens === undefined) return null;
  const input = posInt(raw.input_tokens);
  const cached = posInt(raw.cached_input_tokens);
  const cacheWrite = posInt(raw.cache_write_input_tokens);
  const output = posInt(raw.output_tokens);
  const reasoning = posInt(raw.reasoning_output_tokens);
  if (cached + cacheWrite > input) return null;
  return {
    uncachedInputTokens: Math.max(0, input - cached - cacheWrite),
    cachedInputTokens: cached,
    cacheCreationTokens: cacheWrite,
    outputTokens: output,
    reasoningTokens: Math.min(output, reasoning)
  };
}

export function parseCodexLines(content) {
  let model = "";
  let sessionId = "";
  let sawMeta = false;
  let suppressingFork = false;
  let forkAnchorMs = 0;
  let requestLedgerActive = false;
  let lastCumulative = null;
  let lastSig = null;
  const out = [];

  const isForkCopy = (ts) => {
    if (!suppressingFork) return false;
    if (ts - forkAnchorMs < 1000) {
      forkAnchorMs = ts;
      return true;
    }
    suppressingFork = false;
    lastSig = null;
    return false;
  };

  for (const line of String(content || "").split("\n")) {
    if (!line.includes("\"token_count\"") && !line.includes("\"token_usage_record\"") && !line.includes("\"turn_context\"") && !line.includes("\"session_meta\"")) {
      continue;
    }
    let rec;
    try {
      rec = JSON.parse(line);
    } catch {
      continue;
    }
    const payload = rec?.payload;
    if (!payload || typeof payload !== "object") continue;

    if (rec.type === "session_meta") {
      if (sawMeta) continue;
      sawMeta = true;
      sessionId = payload.id || payload.session_id || "";
      const ts = parseTimestampMs(rec.timestamp);
      if (ts && typeof payload.forked_from_id === "string") {
        suppressingFork = true;
        forkAnchorMs = ts;
      }
      continue;
    }
    if (rec.type === "turn_context") {
      requestLedgerActive = false;
      if (typeof payload.model === "string" && payload.model) model = payload.model;
      continue;
    }
    if (rec.type === "token_usage_record") {
      const ts = parseTimestampMs(rec.timestamp);
      const totals = readCodexTotals(payload.usage);
      if (!ts || !model || !totals || totalOf(totals) <= 0 || isForkCopy(ts)) continue;
      if (typeof payload.response_id === "string" && payload.response_id) {
        requestLedgerActive = true;
        out.push({
          provider: "codex",
          timestampMs: ts,
          model,
          rateModel: null,
          sessionId,
          totals,
          cacheCreation1hTokens: 0,
          reportedCostUsd: null,
          dedupeKey: `codex:${sessionId}:${payload.response_id}`
        });
      }
      continue;
    }
    if (payload.type === "token_count") {
      const ts = parseTimestampMs(rec.timestamp);
      if (!ts || !model || !payload.info || isForkCopy(ts) || requestLedgerActive) continue;
      const totals = readCodexTotals(payload.info.last_token_usage);
      if (!totals || totalOf(totals) <= 0) continue;
      const tot = payload.info.total_token_usage;
      const cum = tot ? posInt(tot.input_tokens) + posInt(tot.output_tokens) : null;
      if (cum !== null && lastCumulative !== null && cum <= lastCumulative) continue;
      const sig = `${totals.uncachedInputTokens}:${totals.cachedInputTokens}:${totals.cacheCreationTokens}:${totals.outputTokens}:${totals.reasoningTokens}`;
      if (cum === null && sig === lastSig) continue;
      if (cum !== null) lastCumulative = cum;
      lastSig = sig;
      out.push({
        provider: "codex",
        timestampMs: ts,
        model,
        rateModel: null,
        sessionId,
        totals,
        cacheCreation1hTokens: 0,
        reportedCostUsd: null,
        dedupeKey: null
      });
    }
  }
  return out;
}

// 3. Antigravity SQLite + Protobuf scanner
export function decodeProtobuf(buf) {
  if (!buf || !buf.length) return {};
  const result = new Map();
  let offset = 0;
  const len = buf.length;
  const readVarint = () => {
    let val = 0n;
    let shift = 0n;
    while (shift < 70n) {
      if (offset >= len) return null;
      const b = buf[offset++];
      val |= BigInt(b & 0x7f) << shift;
      if (b < 0x80) return Number(BigInt.asIntN(64, val));
      shift += 7n;
    }
    return null;
  };
  while (offset < len) {
    const tag = readVarint();
    if (tag === null) return null;
    const field = Math.floor(tag / 8);
    const wire = tag & 0x07;
    if (field <= 0) return null;
    if (wire === 0) {
      const v = readVarint();
      if (v === null) return null;
      if (!result.has(field)) result.set(field, []);
      result.get(field).push({ int: v });
    } else if (wire === 1) {
      if (offset + 8 > len) return null;
      offset += 8;
    } else if (wire === 5) {
      if (offset + 4 > len) return null;
      offset += 4;
    } else if (wire === 2) {
      const subLen = readVarint();
      if (subLen === null || subLen < 0 || offset + subLen > len) return null;
      const sub = buf.subarray(offset, offset + subLen);
      offset += subLen;
      if (!result.has(field)) result.set(field, []);
      result.get(field).push({ bytes: sub });
    } else {
      return null;
    }
  }
  return result;
}

function antigravityRateModel(model) {
  let base = model;
  for (const s of ANTIGRAVITY_SUFFIXES) {
    if (base.endsWith(s)) {
      base = base.slice(0, -s.length);
      break;
    }
  }
  if (model.startsWith("gemini-3-flash-agent") || model === "gemini-3-flash-a" || model === "gemini-3-flash-b") return "gemini-3.5-flash";
  if (model === "gemini-3.7-flash-safety-le") return "gemini-3.7-flash";
  if (model === "gemini-pro-orchestrator-neon") return "gemini-4-neon";
  if (model === "gemini-pro-orchestrator-g1-pro") return "gemini-4-argon";
  if (model === "gemini-pro-orchestrator") return "gemini-4-carbon";
  if (base === "gemini-3-flash") return "gemini-3-flash-preview";
  return base;
}

function parseAntigravityDb(dbPath) {
  let DatabaseSync;
  try {
    ({ DatabaseSync } = require("node:sqlite"));
  } catch {
    return [];
  }
  let db;
  try {
    db = new DatabaseSync(dbPath, { readOnly: true });
  } catch {
    return [];
  }
  try {
    const tables = new Set(
      db.prepare("SELECT name FROM sqlite_master WHERE type = 'table'").all().map((r) => r.name)
    );
    if (!tables.has("gen_metadata") && !tables.has("steps")) return [];
    const sessionId = path.basename(dbPath, path.extname(dbPath));
    let fallbackMs = Date.now();
    try { fallbackMs = Math.trunc(fs.statSync(dbPath).mtimeMs); } catch {}

    const numAt = (m, k) => (m?.get(k)?.[0]?.int ?? 0);
    const bytesAt = (m, k) => (m?.get(k)?.[0]?.bytes ?? null);
    const nested = (m, k) => {
      const b = bytesAt(m, k);
      return b ? decodeProtobuf(b) : null;
    };
    const textAt = (m, k) => {
      const b = bytesAt(m, k);
      return b ? Buffer.from(b).toString("utf8").trim() : "";
    };
    const protoTs = (m) => {
      const secs = numAt(m, 1);
      if (secs <= 0) return null;
      return secs * 1000 + Math.floor(numAt(m, 2) / 1_000_000);
    };
    const normalizeModel = (raw) => {
      if (!raw) return "";
      let s = raw.toLowerCase();
      const open = s.lastIndexOf("(");
      const close = s.lastIndexOf(")");
      if (open >= 0 && close > open) {
        s = `${s.slice(0, open).trim()}-${s.slice(open + 1, close).trim()}`;
      }
      s = s.split(/\s+/).filter(Boolean).join("-");
      if (s.startsWith("claude-")) s = s.replace(/\./g, "-");
      return s;
    };
    const isConcrete = (m) => (m.startsWith("gemini-") || m.startsWith("claude-") || m.startsWith("gpt-")) && !m.startsWith("gemini-3-flash-agent");

    const decodeMeta = (blob, step) => {
      const root = decodeProtobuf(blob);
      if (!root) return null;
      const data = step ? root : nested(root, 1);
      if (!data) return null;
      const modelFields = step ? nested(data, 24) : data;
      const usages = [];
      const primary = nested(data, step ? 9 : 4);
      if (primary) usages.push(primary);
      for (const rv of data.get(step ? 28 : 17) || []) {
        if (!rv.bytes) continue;
        const rf = decodeProtobuf(rv.bytes);
        const ru = nested(rf, 2);
        if (ru) usages.push(ru);
      }
      const names = [textAt(modelFields, step ? 12 : 19), textAt(modelFields, step ? 8 : 21)].map(normalizeModel);
      const chosenModel = names.find(isConcrete) || names.find((n) => n && !n.startsWith("model_") && !n.startsWith("model-")) || "";
      const primaryId = usages[0] ? numAt(usages[0], 1) : 0;
      const modelId = numAt(modelFields, step ? 1 : 3);
      const ts = step
        ? (protoTs(nested(data, 8)) ?? protoTs(nested(data, 1)))
        : protoTs(nested(nested(data, 9), 4));
      return { model: chosenModel, modelId: modelId || primaryId, timestampMs: ts, usages };
    };

    let trajectoryTs = null;
    if (tables.has("trajectory_metadata_blob")) {
      try {
        const row = db.prepare("SELECT data FROM trajectory_metadata_blob LIMIT 1").get();
        if (row?.data) {
          const root = decodeProtobuf(Buffer.from(row.data));
          trajectoryTs = protoTs(nested(root, 2));
        }
      } catch {}
    }

    const readRows = (sql, step) => {
      const list = [];
      try {
        for (const r of db.prepare(sql).all()) {
          if (!r?.blob) continue;
          const m = decodeMeta(Buffer.from(r.blob), step);
          if (m) list.push([r.idx, m]);
        }
      } catch {}
      return list;
    };

    const generations = tables.has("gen_metadata") ? readRows("SELECT idx, data AS blob FROM gen_metadata ORDER BY rowid", false) : [];
    const steps = tables.has("steps") ? readRows("SELECT idx, metadata AS blob FROM steps WHERE metadata IS NOT NULL ORDER BY rowid", true) : [];

    const learned = new Map();
    for (const [, e] of [...generations, ...steps]) {
      if (e.modelId > 0 && isConcrete(e.model)) learned.set(e.modelId, e.model);
    }
    const genByIdx = new Map();
    for (const [idx, e] of generations) {
      if (!genByIdx.has(idx)) genByIdx.set(idx, e);
    }

    const records = [];
    for (const [source, list] of [["step", steps], ["generation", generations]]) {
      list.forEach(([idx, entry], rowIndex) => {
        entry.usages.forEach((usage, uIdx) => {
          const uModelId = numAt(usage, 1);
          const modelId = uModelId || entry.modelId;
          const gen = source === "step" ? genByIdx.get(idx) : null;
          let rawModel = "";
          if (entry.model && (modelId === 0 || entry.modelId === modelId)) rawModel = entry.model;
          else if (gen?.model && (modelId === 0 || gen.modelId === modelId)) rawModel = gen.model;
          else if (learned.has(modelId)) rawModel = learned.get(modelId);
          else if (ANTIGRAVITY_MODEL_IDS[modelId]) rawModel = ANTIGRAVITY_MODEL_IDS[modelId];
          else rawModel = modelId > 0 ? `antigravity-model-${modelId}` : "antigravity-unknown";

          const outTokens = Math.max(numAt(usage, 3), numAt(usage, 9) + numAt(usage, 10));
          const totals = {
            uncachedInputTokens: posInt(numAt(usage, 2)),
            cachedInputTokens: posInt(numAt(usage, 5)),
            cacheCreationTokens: posInt(numAt(usage, 4)),
            outputTokens: posInt(outTokens),
            reasoningTokens: Math.min(posInt(outTokens), posInt(numAt(usage, 9)))
          };
          if (totalOf(totals) <= 0) return;
          let idKey = "";
          for (const k of [11, 12, 7]) {
            const t = textAt(usage, k);
            if (t) { idKey = `antigravity:${k}:${t}`; break; }
          }
          if (!idKey) idKey = `antigravity:${sessionId}:${source}:${rowIndex}:${uIdx}`;
          const rm = antigravityRateModel(rawModel);
          records.push({
            provider: "antigravity",
            timestampMs: entry.timestampMs ?? trajectoryTs ?? fallbackMs,
            model: rawModel,
            rateModel: rm === rawModel ? null : rm,
            sessionId,
            totals,
            cacheCreation1hTokens: 0,
            reportedCostUsd: null,
            dedupeKey: idKey
          });
        });
      });
    }
    return records;
  } finally {
    try { db.close(); } catch {}
  }
}

function scanAntigravity(homeDir, sinceMs) {
  const roots = [
    path.join(homeDir, ".gemini", "antigravity", "conversations"),
    path.join(homeDir, ".gemini", "antigravity-cli", "conversations"),
    path.join(homeDir, ".gemini", "antigravity-ide", "conversations"),
    path.join(homeDir, ".gemini", "antigravity-backup", "conversations"),
    path.join(homeDir, ".config", "antigravity", "conversations")
  ];
  const t3Ag = path.join(homeDir, ".t3", "userdata", "providers", "antigravity");
  try {
    for (const child of fs.readdirSync(t3Ag)) {
      roots.push(path.join(t3Ag, child, "antigravity-acp", "conversations"));
    }
  } catch {}

  const seenDirs = new Set();
  const seenFiles = new Set();
  const records = [];
  let scanned = 0;

  for (const root of roots) {
    let real;
    try { real = fs.realpathSync(root); } catch { continue; }
    if (seenDirs.has(real)) continue;
    seenDirs.add(real);
    for (const file of listFiles(real, { suffix: ".db", mtimeCutoffMs: 0 })) {
      if (path.basename(file.path) === "conversation_summaries.db") continue;
      let canonical = file.path;
      try { canonical = fs.realpathSync(file.path); } catch {}
      if (seenFiles.has(canonical)) continue;
      seenFiles.add(canonical);
      scanned++;
      let walSize = 0;
      let walMtime = 0;
      try {
        const st = fs.statSync(`${canonical}-wal`);
        walSize = st.size;
        walMtime = st.mtimeMs;
      } catch {}
      const composite = { path: canonical, size: file.size + walSize, mtimeMs: Math.max(file.mtimeMs, walMtime) };
      const parsed = cachedRead(composite, "antigravity", () => parseAntigravityDb(canonical));
      for (const r of parsed) {
        if (r.timestampMs >= sinceMs) records.push(r);
      }
    }
  }
  return { records, scanned };
}

function parseOpenCodeMessageJson(source, fallbackId = "", fallbackSessionId = "", fallbackTimestampMs = null) {
  let msg;
  try {
    msg = typeof source === "string" ? JSON.parse(source) : source;
  } catch {
    return null;
  }
  if (!msg || typeof msg !== "object") return null;
  if (msg.role && msg.role !== "assistant") return null;
  const tokens = msg.tokens;
  if (!tokens || typeof tokens !== "object") return null;
  const model = msg.model?.id || msg.model?.modelID || msg.modelID || "";
  const ts = parseTimestampMs(msg.time?.created) ?? fallbackTimestampMs;
  if (!model || !ts) return null;
  const reasoning = posInt(tokens.reasoning);
  const totals = {
    uncachedInputTokens: posInt(tokens.input),
    cachedInputTokens: posInt(tokens.cache?.read),
    cacheCreationTokens: posInt(tokens.cache?.write),
    outputTokens: posInt(tokens.output) + reasoning,
    reasoningTokens: reasoning
  };
  if (totalOf(totals) <= 0) return null;
  const id = fallbackId || msg.id || "";
  const sessionId = fallbackSessionId || msg.sessionID || "";
  const cost = finiteNum(msg.cost);
  return {
    provider: "opencode",
    timestampMs: ts,
    model,
    rateModel: null,
    sessionId,
    totals,
    cacheCreation1hTokens: 0,
    reportedCostUsd: cost && cost > 0 ? cost : null,
    dedupeKey: id ? `opencode:${id}` : null
  };
}

function parseOpenCodeDb(dbPath) {
  let DatabaseSync;
  try {
    ({ DatabaseSync } = require("node:sqlite"));
  } catch {
    return [];
  }
  let db;
  try {
    db = new DatabaseSync(dbPath, { readOnly: true });
  } catch {
    return [];
  }
  try {
    const out = [];
    for (const table of ["message", "session_message"]) {
      let rows;
      try {
        rows = db.prepare(`SELECT id, session_id, time_created, data FROM ${table}`).all();
      } catch {
        continue;
      }
      for (const r of rows) {
        if (!r?.data) continue;
        const fallbackTs = parseTimestampMs(r.time_created);
        const rec = parseOpenCodeMessageJson(
          typeof r.data === "string" ? r.data : Buffer.from(r.data).toString("utf8"),
          r.id || "",
          r.session_id || "",
          fallbackTs
        );
        if (rec) out.push(rec);
      }
    }
    return out;
  } finally {
    try { db.close(); } catch {}
  }
}

// 4. OpenCode + Grok + Gemini CLI scanners
function scanOpenCode(homeDir, sinceMs, mtimeCutoffMs) {
  const root = path.join(homeDir, ".local", "share", "opencode");
  const records = [];
  let scanned = 0;

  // SQLite DBs (opencode*.db) + WAL composite fingerprint
  try {
    for (const ent of fs.readdirSync(root, { withFileTypes: true })) {
      if (!ent.isFile() || !ent.name.startsWith("opencode") || !ent.name.endsWith(".db")) continue;
      const dbPath = path.join(root, ent.name);
      let st;
      try { st = fs.statSync(dbPath); } catch { continue; }
      let walSize = 0;
      let walMtime = 0;
      try {
        const wst = fs.statSync(`${dbPath}-wal`);
        walSize = wst.size;
        walMtime = wst.mtimeMs;
      } catch {}
      scanned++;
      const composite = { path: dbPath, size: st.size + walSize, mtimeMs: Math.max(st.mtimeMs, walMtime) };
      const recs = cachedRead(composite, "opencode-db", () => parseOpenCodeDb(dbPath));
      for (const r of recs) if (r.timestampMs >= sinceMs) records.push(r);
    }
  } catch {}

  const legacyDir = path.join(root, "storage", "message");
  for (const file of listFiles(legacyDir, { suffix: ".json", mtimeCutoffMs })) {
    scanned++;
    const recs = cachedRead(file, "opencode-json", () => {
      try {
        const rec = parseOpenCodeMessageJson(
          fs.readFileSync(file.path, "utf8"),
          path.basename(file.path, ".json")
        );
        return rec ? [rec] : [];
      } catch {
        return [];
      }
    });
    for (const r of recs) if (r.timestampMs >= sinceMs) records.push(r);
  }
  return { records, scanned };
}

function scanGrok(homeDir, mtimeCutoffMs) {
  const dir = path.join(homeDir, ".grok", "sessions");
  const files = listFiles(dir, { exactFileName: "updates.jsonl", mtimeCutoffMs });
  const records = [];
  for (const file of files) {
    const recs = cachedRead(file, "grok", () => {
      let text = "";
      try { text = fs.readFileSync(file.path, "utf8"); } catch { return []; }
      const out = [];
      for (const line of text.split("\n")) {
        if (!line.includes("\"turn_completed\"")) continue;
        let rec;
        try { rec = JSON.parse(line); } catch { continue; }
        const update = rec?.params?.update;
        if (update?.sessionUpdate !== "turn_completed" || !update.usage) continue;
        const ts = parseTimestampMs(rec.params?._meta?.agentTimestampMs) ?? parseTimestampMs(rec.timestamp);
        if (!ts) continue;
        const sid = rec.params?.sessionId || "";
        const pid = update.prompt_id || null;
        const toRec = (model, d) => {
          const inp = posInt(d.inputTokens);
          const cached = posInt(d.cachedReadTokens);
          const cw = posInt(d.cacheCreationTokens);
          const outT = posInt(d.outputTokens);
          const reas = posInt(d.reasoningTokens);
          const totals = {
            uncachedInputTokens: Math.max(0, inp - cached - cw),
            cachedInputTokens: cached,
            cacheCreationTokens: cw,
            outputTokens: outT,
            reasoningTokens: Math.min(outT, reas)
          };
          if (totalOf(totals) <= 0) return;
          const ticks = finiteNum(d.costUsdTicks);
          out.push({
            provider: "grok",
            timestampMs: ts,
            model,
            rateModel: null,
            sessionId: sid,
            totals,
            cacheCreation1hTokens: 0,
            reportedCostUsd: ticks !== null ? ticks / 10_000_000_000 : null,
            dedupeKey: pid ? `${sid}:${pid}:${ts}:${model}` : null
          });
        };
        if (update.usage.modelUsage && typeof update.usage.modelUsage === "object" && Object.keys(update.usage.modelUsage).length) {
          for (const [m, md] of Object.entries(update.usage.modelUsage)) {
            if (m && md && typeof md === "object") toRec(m, md);
          }
        } else {
          toRec("grok", update.usage);
        }
      }
      return out;
    });
    records.push(...recs);
  }
  return { records, scanned: files.length };
}

function scanGemini(homeDir, mtimeCutoffMs) {
  const dir = path.join(homeDir, ".gemini", "tmp");
  const files = listFiles(dir, { suffix: ".json", mtimeCutoffMs }).filter((f) => f.path.includes(`${path.sep}chats${path.sep}`));
  const records = [];
  for (const file of files) {
    const recs = cachedRead(file, "gemini", () => {
      let json;
      try { json = JSON.parse(fs.readFileSync(file.path, "utf8")); } catch { return []; }
      if (!Array.isArray(json?.messages)) return [];
      const sid = json.sessionId || path.basename(file.path, ".json");
      const out = [];
      json.messages.forEach((msg, idx) => {
        if (msg?.type !== "gemini" || !msg.tokens) return;
        const model = msg.model || "gemini-2.5-pro";
        const ts = parseTimestampMs(msg.timestamp) ?? Date.now();
        const input = posInt(msg.tokens.input);
        const cached = posInt(msg.tokens.cached);
        const thoughts = posInt(msg.tokens.thoughts);
        const output = posInt(msg.tokens.output) + thoughts;
        const totals = {
          uncachedInputTokens: Math.max(0, input - cached),
          cachedInputTokens: cached,
          cacheCreationTokens: 0,
          outputTokens: output,
          reasoningTokens: thoughts
        };
        if (totalOf(totals) <= 0) return;
        out.push({
          provider: "gemini",
          timestampMs: ts,
          model,
          rateModel: null,
          sessionId: sid,
          totals,
          cacheCreation1hTokens: 0,
          reportedCostUsd: null,
          dedupeKey: `gemini:${sid}:${idx}`
        });
      });
      return out;
    });
    records.push(...recs);
  }
  return { records, scanned: files.length };
}

function pad2(n) {
  return String(n).padStart(2, "0");
}

function dayKey(d) {
  return `${d.getFullYear()}-${pad2(d.getMonth() + 1)}-${pad2(d.getDate())}`;
}

function hourKey(d) {
  return `${dayKey(d)}T${pad2(d.getHours())}`;
}

function buildBuckets(windowDays, now) {
  if (windowDays === 1) {
    const cur = new Date(now.getFullYear(), now.getMonth(), now.getDate(), now.getHours(), 0, 0, 0);
    const start = new Date(cur.getTime() - 23 * 3600 * 1000);
    const keys = [];
    const dates = new Map();
    for (let i = 0; i < 24; i++) {
      const d = new Date(start.getTime() + i * 3600 * 1000);
      const k = hourKey(d);
      keys.push(k);
      dates.set(k, d.getTime());
    }
    return { sinceMs: start.getTime(), keys, dates, isHourly: true };
  }
  if (windowDays >= 3650) {
    return { sinceMs: 0, keys: [], dates: new Map(), isHourly: false };
  }
  const days = Math.max(1, Math.min(365, Math.trunc(windowDays)));
  const today = new Date(now.getFullYear(), now.getMonth(), now.getDate(), 0, 0, 0, 0);
  const start = new Date(today.getTime() - (days - 1) * 86400 * 1000);
  const keys = [];
  const dates = new Map();
  for (let i = 0; i < days; i++) {
    const d = new Date(start.getFullYear(), start.getMonth(), start.getDate() + i, 0, 0, 0, 0);
    const k = dayKey(d);
    keys.push(k);
    dates.set(k, d.getTime());
  }
  return { sinceMs: start.getTime(), keys, dates, isHourly: false };
}

function priceRecord(rec, rates) {
  const rate = (rec.rateModel && lookupRate(rec.rateModel, rates)) || lookupRate(rec.model, rates);
  if (!rate) {
    if (rec.reportedCostUsd !== null) {
      return {
        costUsd: rec.reportedCostUsd,
        cacheSavingsUsd: 0,
        categoryCost: { input: 0, cacheRead: 0, cacheWrite: 0, output: 0, unsplit: rec.reportedCostUsd },
        unpriced: false
      };
    }
    return {
      costUsd: 0,
      cacheSavingsUsd: 0,
      categoryCost: { input: 0, cacheRead: 0, cacheWrite: 0, output: 0, unsplit: 0 },
      unpriced: true
    };
  }
  const oneHour = Math.min(rec.cacheCreation1hTokens || 0, rec.totals.cacheCreationTokens);
  const inputC = rec.totals.uncachedInputTokens * rate.input;
  const cacheReadC = rec.totals.cachedInputTokens * rate.cacheRead;
  const cacheWriteC = (rec.totals.cacheCreationTokens - oneHour) * rate.cacheWrite + oneHour * rate.cacheWrite1h;
  const outputC = rec.totals.outputTokens * rate.output;
  const listCost = inputC + cacheReadC + cacheWriteC + outputC;
  const finalCost = rec.reportedCostUsd !== null ? rec.reportedCostUsd : listCost;
  const scale = rec.reportedCostUsd !== null && listCost > 0 ? finalCost / listCost : 1;
  const categoryCost = {
    input: inputC * scale,
    cacheRead: cacheReadC * scale,
    cacheWrite: cacheWriteC * scale,
    output: outputC * scale,
    unsplit: rec.reportedCostUsd !== null && listCost <= 0 ? finalCost : 0
  };
  const cacheSavingsUsd = Math.max(0, rec.totals.cachedInputTokens * (rate.input - rate.cacheRead));
  return { costUsd: finalCost, cacheSavingsUsd, categoryCost, unpriced: false };
}

export function aggregateUsageRecords(records, { windowDays = 7, rates = builtInRates(), scannedFiles = 0, now = new Date() } = {}) {
  const { sinceMs, keys: initialKeys, dates: initialDates, isHourly } = buildBuckets(windowDays, now);
  const nowMs = now.getTime() + 60_000;

  // Dedupe within window
  const deduped = [];
  const byKey = new Map();
  for (const rec of records) {
    if (rec.timestampMs < sinceMs || rec.timestampMs > nowMs) continue;
    if (totalOf(rec.totals) <= 0) continue;
    if (rec.dedupeKey) {
      const fk = `${rec.provider}\0${rec.dedupeKey}`;
      const idx = byKey.get(fk);
      if (idx !== undefined) {
        const prev = deduped[idx];
        deduped[idx] = {
          ...prev,
          timestampMs: Math.min(prev.timestampMs, rec.timestampMs),
          model: prev.model || rec.model,
          rateModel: prev.rateModel || rec.rateModel,
          sessionId: prev.sessionId || rec.sessionId,
          totals: {
            uncachedInputTokens: Math.max(prev.totals.uncachedInputTokens, rec.totals.uncachedInputTokens),
            cachedInputTokens: Math.max(prev.totals.cachedInputTokens, rec.totals.cachedInputTokens),
            cacheCreationTokens: Math.max(prev.totals.cacheCreationTokens, rec.totals.cacheCreationTokens),
            outputTokens: Math.max(prev.totals.outputTokens, rec.totals.outputTokens),
            reasoningTokens: Math.max(prev.totals.reasoningTokens, rec.totals.reasoningTokens)
          },
          cacheCreation1hTokens: Math.max(prev.cacheCreation1hTokens || 0, rec.cacheCreation1hTokens || 0),
          reportedCostUsd: prev.reportedCostUsd !== null && rec.reportedCostUsd !== null
            ? Math.max(prev.reportedCostUsd, rec.reportedCostUsd)
            : (prev.reportedCostUsd ?? rec.reportedCostUsd)
        };
        continue;
      }
      byKey.set(fk, deduped.length);
    }
    deduped.push(rec);
  }

  let periodKeys = initialKeys;
  const periodDates = new Map(initialDates);
  if (windowDays >= 3650) {
    const today = new Date(now.getFullYear(), now.getMonth(), now.getDate(), 0, 0, 0, 0);
    let earliest = null;
    for (const r of deduped) {
      if (earliest === null || r.timestampMs < earliest) earliest = r.timestampMs;
    }
    const earliestDay = earliest !== null
      ? new Date(new Date(earliest).getFullYear(), new Date(earliest).getMonth(), new Date(earliest).getDate(), 0, 0, 0, 0)
      : new Date(today.getTime() - 29 * 86400 * 1000);
    const spanDays = Math.max(7, Math.min(365, Math.round((today.getTime() - earliestDay.getTime()) / 86400_000) + 1));
    periodKeys = [];
    for (let i = 0; i < spanDays; i++) {
      const d = new Date(today.getFullYear(), today.getMonth(), today.getDate() - (spanDays - 1) + i, 0, 0, 0, 0);
      const k = dayKey(d);
      periodKeys.push(k);
      periodDates.set(k, d.getTime());
    }
  }

  const grandTokens = zeroTokens();
  let grandCost = 0;
  let grandCacheSavings = 0;
  let grandUnpriced = 0;
  const grandCategoryCost = { input: 0, cacheRead: 0, cacheWrite: 0, output: 0, unsplit: 0 };
  const allSessions = new Set();
  const provAcc = new Map();
  const periodAcc = new Map();
  const modelAcc = new Map();

  for (const rec of deduped) {
    const priced = priceRecord(rec, rates);
    const recTokens = totalOf(rec.totals);
    addTokens(grandTokens, rec.totals);
    grandCost += priced.costUsd;
    grandCacheSavings += priced.cacheSavingsUsd;
    if (priced.unpriced) grandUnpriced++;
    grandCategoryCost.input += priced.categoryCost.input;
    grandCategoryCost.cacheRead += priced.categoryCost.cacheRead;
    grandCategoryCost.cacheWrite += priced.categoryCost.cacheWrite;
    grandCategoryCost.output += priced.categoryCost.output;
    grandCategoryCost.unsplit += priced.categoryCost.unsplit;

    const sessKey = rec.sessionId ? `${rec.provider}:${rec.sessionId}` : `${rec.provider}:${Math.floor(rec.timestampMs / 60000)}`;
    allSessions.add(sessKey);

    let p = provAcc.get(rec.provider);
    if (!p) {
      p = { tokens: zeroTokens(), cost: 0, sessions: new Set() };
      provAcc.set(rec.provider, p);
    }
    addTokens(p.tokens, rec.totals);
    p.cost += priced.costUsd;
    p.sessions.add(sessKey);

    const recDate = new Date(rec.timestampMs);
    const pKey = isHourly ? hourKey(recDate) : dayKey(recDate);
    let pa = periodAcc.get(pKey);
    if (!pa) {
      pa = { totalTokens: 0, costUsd: 0, byProvider: {} };
      periodAcc.set(pKey, pa);
    }
    pa.totalTokens += recTokens;
    pa.costUsd += priced.costUsd;
    if (!pa.byProvider[rec.provider]) pa.byProvider[rec.provider] = { totalTokens: 0, costUsd: 0 };
    pa.byProvider[rec.provider].totalTokens += recTokens;
    pa.byProvider[rec.provider].costUsd += priced.costUsd;

    const mKey = `${rec.provider}:${rec.model}`;
    let m = modelAcc.get(mKey);
    if (!m) {
      m = {
        provider: rec.provider,
        model: rec.model,
        tokens: zeroTokens(),
        unpricedTokens: 0,
        costUsd: 0,
        cacheSavingsUsd: 0,
        sessions: new Set(),
        anyPriced: false
      };
      modelAcc.set(mKey, m);
    }
    addTokens(m.tokens, rec.totals);
    if (priced.unpriced) m.unpricedTokens += recTokens;
    else m.anyPriced = true;
    m.costUsd += priced.costUsd;
    m.cacheSavingsUsd += priced.cacheSavingsUsd;
    m.sessions.add(sessKey);
  }

  const totalTokens = totalOf(grandTokens);
  const providers = [];
  for (const kind of PROVIDER_ORDER) {
    const acc = provAcc.get(kind);
    if (!acc) continue;
    const tt = totalOf(acc.tokens);
    if (tt <= 0 && acc.cost <= 0) continue;
    providers.push({
      provider: kind,
      tokens: acc.tokens,
      totalTokens: tt,
      costUsd: acc.cost,
      sessions: acc.sessions.size,
      tokenShare: totalTokens > 0 ? tt / totalTokens : 0,
      costShare: grandCost > 0 ? acc.cost / grandCost : 0
    });
  }

  const periods = periodKeys.map((key) => {
    const acc = periodAcc.get(key) || { totalTokens: 0, costUsd: 0, byProvider: {} };
    return {
      key,
      dateMs: periodDates.get(key) ?? now.getTime(),
      totalTokens: acc.totalTokens,
      costUsd: acc.costUsd,
      byProvider: acc.byProvider
    };
  });

  const models = [...modelAcc.values()].map((m) => {
    const tt = totalOf(m.tokens);
    return {
      provider: m.provider,
      model: m.model,
      tokens: m.tokens,
      totalTokens: tt,
      unpricedTokens: m.unpricedTokens,
      costUsd: m.costUsd,
      cacheSavingsUsd: m.cacheSavingsUsd,
      sessions: m.sessions.size,
      tokenShare: totalTokens > 0 ? tt / totalTokens : 0,
      costShare: grandCost > 0 ? m.costUsd / grandCost : 0,
      isCostUnknown: !m.anyPriced && m.costUsd <= 0
    };
  }).sort((a, b) => (b.costUsd - a.costUsd) || (b.totalTokens - a.totalTokens));

  return {
    success: true,
    windowDays,
    generatedAt: now.getTime(),
    isHourly,
    tokens: grandTokens,
    totalTokens,
    costUsd: grandCost,
    cacheSavingsUsd: grandCacheSavings,
    unpricedShare: deduped.length > 0 ? grandUnpriced / deduped.length : 0,
    sessions: allSessions.size,
    categoryCost: grandCategoryCost,
    providers,
    periods,
    models,
    scannedFiles
  };
}

export function scanUsageSummary({ windowDays = 7, force = false, homeDir = os.homedir(), now = new Date() } = {}) {
  if (force) {
    fileCache.clear();
    cachedRates = null;
  }
  const rates = loadRateTable(homeDir);
  const { sinceMs } = buildBuckets(windowDays, now);
  const mtimeCutoffMs = windowDays >= 3650 ? 0 : sinceMs - 36 * 3600 * 1000;

  const allRecords = [];
  let scannedFiles = 0;

  // 1. Claude
  for (const file of listFiles(path.join(homeDir, ".claude", "projects"), { suffix: ".jsonl", mtimeCutoffMs })) {
    scannedFiles++;
    const recs = cachedRead(file, "claude", () => {
      try { return parseClaudeLines(fs.readFileSync(file.path, "utf8")); } catch { return []; }
    });
    allRecords.push(...recs);
  }

  // 2. Codex
  const codexRoot = process.env.CODEX_HOME?.trim() || path.join(homeDir, ".codex");
  for (const file of listFiles(path.join(codexRoot, "sessions"), { suffix: ".jsonl", mtimeCutoffMs })) {
    scannedFiles++;
    const recs = cachedRead(file, "codex", () => {
      try { return parseCodexLines(fs.readFileSync(file.path, "utf8")); } catch { return []; }
    });
    allRecords.push(...recs);
  }

  // 3. Antigravity
  const ag = scanAntigravity(homeDir, sinceMs);
  allRecords.push(...ag.records);
  scannedFiles += ag.scanned;

  // 4. OpenCode
  const oc = scanOpenCode(homeDir, sinceMs, mtimeCutoffMs);
  allRecords.push(...oc.records);
  scannedFiles += oc.scanned;

  // 5. Grok
  const gr = scanGrok(homeDir, mtimeCutoffMs);
  allRecords.push(...gr.records);
  scannedFiles += gr.scanned;

  // 6. Gemini CLI
  const gm = scanGemini(homeDir, mtimeCutoffMs);
  allRecords.push(...gm.records);
  scannedFiles += gm.scanned;

  return aggregateUsageRecords(allRecords, { windowDays, rates, scannedFiles, now });
}
