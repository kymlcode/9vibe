// Model options discovered dynamically from CLI configurations and local catalogs.
import fs from "fs";
import os from "os";
import path from "path";
import { spawn, spawnSync } from "node:child_process";
import { createRequire } from "node:module";
import { PATHS } from "../../lib/constants.js";
import { writeJsonAtomic } from "../../lib/atomicFile.js";
import { getExtendedEnv } from "./adapters/env.js";
import { AI_MODEL_CACHE_TTL_MS, claudeBin } from "./constants.js";

const require = createRequire(import.meta.url);

// Env slots for Claude models; [1m] context suffix is preserved.
const SLOTS = [
  ["ANTHROPIC_CUSTOM_MODEL_OPTION", "Custom"],
  ["ANTHROPIC_DEFAULT_FABLE_MODEL", "Fable"],
  ["ANTHROPIC_DEFAULT_OPUS_MODEL", "Opus"],
  ["ANTHROPIC_DEFAULT_SONNET_MODEL", "Sonnet"],
  ["ANTHROPIC_DEFAULT_HAIKU_MODEL", "Haiku"],
];

const CLAUDE_EFFORTS = ["low", "medium", "high", "xhigh", "max"];

// Shown until the installed CLI has reported its own list. `alias` is the name `/model` accepts.
const FALLBACK = [
  { id: "claude-opus-5-5", alias: "opus", label: "Opus 5.5", short: "Opus 5.5", desc: "", provider: "claude", efforts: CLAUDE_EFFORTS, defaultEffort: "high" },
  { id: "claude-sonnet-5-5", alias: "sonnet", label: "Sonnet 5.5", short: "Sonnet 5.5", desc: "", provider: "claude", efforts: CLAUDE_EFFORTS, defaultEffort: "high" },
  { id: "claude-fable-5-2", alias: "fable", label: "Fable 5.2", short: "Fable 5.2", desc: "", provider: "claude", efforts: CLAUDE_EFFORTS, defaultEffort: "high" },
  { id: "claude-haiku-5-5", alias: "haiku", label: "Haiku 5.5", short: "Haiku 5.5", desc: "", provider: "claude", efforts: CLAUDE_EFFORTS, defaultEffort: "high" },
];

// The stream-json handshake lists the models of the signed-in account; stdin closes after it, so no message is sent.
const CLAUDE_CATALOG_ARGS = [
  "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
  "--no-session-persistence", "--strict-mcp-config", "--setting-sources", "user",
  "--settings", JSON.stringify({ disableAllHooks: true }), "--tools", ""
];
const CLAUDE_CATALOG_REQUEST = JSON.stringify({
  type: "control_request", request_id: "models", request: { subtype: "initialize" }
}) + "\n";
const CLAUDE_CATALOG_TIMEOUT_MS = 6000;

// Last list the CLI reported; kept when a later handshake fails.
let claudeCliModels = [];

const CODEX_CATALOG_TIMEOUT_MS = 5000;
const OPENCODE_CATALOG_TIMEOUT_MS = 10000;

function readClaudeSettings() {
  try {
    const file = path.join(os.homedir(), ".claude", "settings.json");
    return JSON.parse(fs.readFileSync(file, "utf8"));
  } catch {
    return {};
  }
}

function claudeModelEffort(settings, modelId) {
  const map = settings?.modelSettings;
  if (map && typeof map === "object") {
    const bare = String(modelId || "").split("/").pop().replace(/\[[^\]]*\]$/, "").replace(/\./g, "-");
    const direct = map[modelId]?.effortLevel || map[bare]?.effortLevel;
    if (typeof direct === "string" && direct.trim()) return direct.trim();
  }
  return typeof settings?.effortLevel === "string" ? settings.effortLevel.trim() : "";
}

export function parseClaudeModelFrames(stdout) {
  for (const line of String(stdout || "").split("\n")) {
    let frame;
    try { frame = JSON.parse(line); } catch { continue; }
    const models = frame?.type === "control_response" ? frame.response?.response?.models : null;
    if (!Array.isArray(models)) continue;
    const options = [];
    for (const m of models) {
      const id = String(m?.resolvedModel || m?.value || "").trim();
      // "default" only names the recommended model; the model has its own row.
      if (!id || m.value === "default" || options.some((o) => o.id === id)) continue;
      const label = m.displayName || id;
      options.push({
        id,
        alias: m.value || id,
        label,
        short: label,
        desc: m.description || "",
        provider: "claude",
        efforts: Array.isArray(m.supportedEffortLevels) ? m.supportedEffortLevels : []
      });
    }
    // The first option is what a new conversation runs, so it has to be the CLI's own default.
    const recommended = models.find((m) => m?.value === "default")?.resolvedModel;
    const at = options.findIndex((o) => o.id === recommended);
    if (at > 0) options.unshift(...options.splice(at, 1));
    return options;
  }
  return [];
}

async function refreshClaudeCliModels() {
  const out = await spawnStdoutAsync(claudeBin(), CLAUDE_CATALOG_ARGS, {
    input: CLAUDE_CATALOG_REQUEST,
    timeoutMs: CLAUDE_CATALOG_TIMEOUT_MS
  });
  const models = parseClaudeModelFrames(out);
  if (models.length > 0) claudeCliModels = models;
}

function claudeCatalogEntry(name) {
  const clean = String(name || "").trim().toLowerCase();
  const catalog = claudeCliModels.length > 0 ? claudeCliModels : FALLBACK;
  return catalog.find((m) => m.id.toLowerCase() === clean || m.alias.toLowerCase() === clean) || null;
}

export function listModelOptions() {
  const settings = readClaudeSettings();
  const env = settings.env || {};
  const options = [];
  const seen = new Set();
  const pushOption = (id, label, desc = "", efforts = CLAUDE_EFFORTS) => {
    const clean = typeof id === "string" ? id.trim() : "";
    if (!clean || seen.has(clean.toLowerCase())) return;
    seen.add(clean.toLowerCase());
    options.push({
      id: clean,
      label: label || clean,
      short: label || clean,
      desc,
      provider: "claude",
      efforts,
      defaultEffort: efforts.length > 0 ? claudeModelEffort(settings, clean) || "high" : ""
    });
  };

  if (typeof settings.model === "string" && settings.model.trim()) {
    const alias = settings.model.trim();
    const slot = SLOTS.find(([, label]) => label.toLowerCase() === alias.toLowerCase());
    const custom = (slot && typeof env[slot[0]] === "string") ? env[slot[0]].trim() : "";
    const known = custom ? null : claudeCatalogEntry(alias);
    const resolved = custom || known?.id || alias;
    const slotName = slot ? env[`${slot[0]}_NAME`] : "";
    const label = (typeof slotName === "string" && slotName.trim()) || known?.label || resolved;
    pushOption(resolved, label, "Default in ~/.claude/settings.json", known?.efforts);
  }
  if (typeof env.ANTHROPIC_MODEL === "string" && env.ANTHROPIC_MODEL.trim()) {
    pushOption(env.ANTHROPIC_MODEL.trim(), env.ANTHROPIC_MODEL.trim(), "ANTHROPIC_MODEL");
  }
  for (const [key, fallbackLabel] of SLOTS) {
    const id = typeof env[key] === "string" ? env[key].trim() : "";
    if (!id) continue;
    const customName = typeof env[`${key}_NAME`] === "string" ? env[`${key}_NAME`].trim() : "";
    pushOption(id, customName || id, fallbackLabel);
  }

  // Models named in env mean a gateway with ids of its own; the account's list does not apply there.
  if (["ANTHROPIC_MODEL", ...SLOTS.map(([key]) => key)].some((key) => typeof env[key] === "string" && env[key].trim())) return options;
  for (const m of claudeCliModels.length > 0 ? claudeCliModels : FALLBACK) {
    pushOption(m.id, m.label, m.desc, m.efforts);
  }
  return options;
}

const FALLBACK_CODEX_MODELS = [
  { id: "gpt-5.6-sol", label: "GPT-5.6-Sol", short: "5.6 Sol", provider: "openai", desc: "Flagship reasoning model for complex engineering" },
  { id: "gpt-5.6-terra", label: "GPT-5.6-Terra", short: "5.6 Terra", provider: "openai", desc: "High-throughput balanced model" },
  { id: "gpt-5.6-luna", label: "GPT-5.6-Luna", short: "5.6 Luna", provider: "openai", desc: "Fast, lightweight reasoning model" },
  { id: "gpt-5.5", label: "GPT-5.5", short: "5.5", provider: "openai", desc: "Advanced reasoning and coding model" },
  { id: "gpt-5.3-codex", label: "GPT-5.3-Codex", short: "5.3 Codex", provider: "openai", desc: "Specialized code generation & editing model" },
  { id: "gpt-5.1-codex-max", label: "GPT-5.1-Codex-Max", short: "5.1 Max", provider: "openai", desc: "Large-context deep reasoning model" },
  { id: "gpt-5.1-codex-mini", label: "GPT-5.1-Codex-Mini", short: "5.1 Mini", provider: "openai", desc: "Fast, cost-effective coding model" },
  { id: "gpt-6-astra", label: "GPT-6-Astra", short: "6 Astra", provider: "openai", desc: "Our most capable model for complex, demanding work" },
];

// Read custom profiles from ~/.codex/*.config.toml and ~/.codex/config.toml
function readCodexProfiles() {
  const codexHome = process.env.CODEX_HOME?.trim() || path.join(os.homedir(), ".codex");
  const options = [];
  const seenIds = new Set();

  // 1. Standalone profile files ~/.codex/<name>.config.toml
  try {
    const files = fs.readdirSync(codexHome);
    for (const f of files) {
      if (f.endsWith(".config.toml") && f !== "config.toml") {
        const name = f.replace(/\.config\.toml$/, "");
        try {
          const text = fs.readFileSync(path.join(codexHome, f), "utf8");
          const model = /^\s*model\s*=\s*"([^"]+)"/m.exec(text)?.[1] || "";
          const effort = /^\s*model_reasoning_effort\s*=\s*"([^"]+)"/m.exec(text)?.[1] || "";
          const id = model || name;
          if (id && !seenIds.has(id)) {
            seenIds.add(id);
            options.push({
              id,
              label: id,
              short: id,
              desc: `Profile: ${name}`,
              provider: "profiles",
              efforts: effort ? [effort] : [],
              defaultEffort: effort || ""
            });
          }
        } catch {}
      }
    }
  } catch {}

  // 2. Default model and in-file profiles from ~/.codex/config.toml
  try {
    const text = fs.readFileSync(path.join(codexHome, "config.toml"), "utf8");
    const sections = text.split(/^\s*\[/m);
    const top = sections[0] || "";
    const topModel = /^\s*model\s*=\s*"([^"]+)"/m.exec(top)?.[1];
    const topEffort = /^\s*model_reasoning_effort\s*=\s*"([^"]+)"/m.exec(top)?.[1] || "";
    if (topModel && !seenIds.has(topModel)) {
      seenIds.add(topModel);
      options.push({
        id: topModel,
        label: topModel,
        short: topModel,
        desc: "Default in ~/.codex/config.toml",
        provider: "profiles",
        efforts: topEffort ? [topEffort] : [],
        defaultEffort: topEffort
      });
    }

    for (const section of sections.slice(1)) {
      const header = (section.slice(0, section.indexOf("]")) || "").trim();
      const profileMatch = /^profiles\.([^.\]]+)$/.exec(header);
      if (profileMatch) {
        const name = profileMatch[1];
        const model = /^\s*model\s*=\s*"([^"]+)"/m.exec(section)?.[1];
        const effort = /^\s*model_reasoning_effort\s*=\s*"([^"]+)"/m.exec(section)?.[1] || "";
        const id = model || name;
        if (id && !seenIds.has(id)) {
          seenIds.add(id);
          options.push({
            id,
            label: id,
            short: id,
            desc: `Profile: ${name}`,
            provider: "profiles",
            efforts: effort ? [effort] : [],
            defaultEffort: effort
          });
        }
      }
    }
  } catch {}

  return options;
}

function readCodexCacheModels() {
  const codexHome = process.env.CODEX_HOME?.trim() || path.join(os.homedir(), ".codex");
  try {
    const raw = JSON.parse(fs.readFileSync(path.join(codexHome, "models_cache.json"), "utf8"));
    const list = Array.isArray(raw?.models) ? raw.models : [];
    const out = [];
    for (const m of list) {
      if (!m?.slug || m.visibility === "hide") continue;
      out.push({
        id: m.slug,
        label: m.display_name || m.slug,
        short: m.display_name || m.slug,
        desc: m.description || "",
        provider: "openai",
        defaultEffort: m.default_reasoning_level || "",
        efforts: (m.supported_reasoning_levels || []).map((r) => r.effort),
        contextWindow: Math.round((m.context_window || 0) * ((m.effective_context_window_percent ?? 100) / 100)) || 0
      });
    }
    return out;
  } catch {
    return [];
  }
}

function mergeCodexOptions(profileOptions, liveModels) {
  const officialModels = [];
  const officialIds = new Set();
  const pushOfficial = (m) => {
    if (!m?.id || officialIds.has(m.id)) return;
    officialIds.add(m.id);
    officialModels.push(m);
  };

  if (Array.isArray(liveModels) && liveModels.length > 0) {
    for (const m of liveModels) {
      if (!m?.slug || m.visibility !== "list") continue;
      pushOfficial({
        id: m.slug,
        label: m.display_name || m.slug,
        short: m.display_name || m.slug,
        desc: m.description || "",
        provider: "openai",
        defaultEffort: m.default_reasoning_level || "",
        efforts: (m.supported_reasoning_levels || []).map((r) => r.effort),
        contextWindow: Math.round((m.context_window || 0) * ((m.effective_context_window_percent ?? 100) / 100)) || 0
      });
    }
  }

  // Merge Codex's synced OpenAI cache so custom model_catalog_json setups still surface official slugs too.
  for (const cached of readCodexCacheModels()) pushOfficial(cached);

  // Fallback only covers a failed/timeout `codex debug models` + empty cache.
  if (officialModels.length === 0) {
    for (const fb of FALLBACK_CODEX_MODELS) pushOfficial(fb);
  }

  // Enrich profile entries with rich display_name/efforts/contextWindow from the live catalog when IDs match.
  const officialById = new Map(officialModels.map((m) => [m.id, m]));
  const seenIds = new Set();
  const result = [];
  for (const p of profileOptions) {
    if (seenIds.has(p.id)) continue;
    seenIds.add(p.id);
    const live = officialById.get(p.id);
    result.push(live ? {
      ...live,
      provider: p.provider,
      desc: live.desc || p.desc,
      defaultEffort: p.defaultEffort || live.defaultEffort,
      efforts: live.efforts?.length ? live.efforts : p.efforts
    } : p);
  }
  for (const m of officialModels) {
    if (!seenIds.has(m.id)) {
      seenIds.add(m.id);
      result.push(m);
    }
  }

  return result;
}

// List Codex model options: custom profiles on top, followed by official OpenAI models.
export function listCodexModelOptions() {
  const profileOptions = readCodexProfiles();

  let liveModels = [];
  try {
    const res = spawnSync("codex", ["debug", "models"], {
      encoding: "utf8",
      env: getExtendedEnv(),
      timeout: CODEX_CATALOG_TIMEOUT_MS
    });
    if (!res.error && res.status === 0) {
      liveModels = JSON.parse(res.stdout || "{}").models || [];
    }
  } catch {}

  return mergeCodexOptions(profileOptions, liveModels);
}

// List OpenCode models and supported reasoning variants via `opencode models --verbose`.
export function listOpencodeModelOptions() {
  let out = "";
  try {
    const res = spawnSync("opencode", ["models", "--verbose"], {
      encoding: "utf8",
      env: getExtendedEnv(),
      timeout: OPENCODE_CATALOG_TIMEOUT_MS
    });
    if (!res.error && res.status === 0) out = res.stdout || "";
  } catch {
    return [];
  }

  const options = [];
  const lines = out.split("\n");
  for (let i = 0; i < lines.length; i++) {
    const id = lines[i].trim();
    if (!/^[\w.-]+\/[\w.-]+$/.test(id) || lines[i + 1]?.trim() !== "{") continue;
    let json = "", depth = 0;
    for (let j = i + 1; j < lines.length; j++) {
      json += lines[j];
      for (const ch of lines[j]) {
        if (ch === "{") depth++;
        else if (ch === "}") depth--;
      }
      if (depth === 0) { i = j; break; }
    }
    let model = null;
    try {
      model = JSON.parse(json);
    } catch {
    }
    const raw = model?.variants || {};
    options.push({
      id,
      label: id,
      short: id,
      efforts: Object.keys(raw),
      // 'default' is an OpenCode marker, not a reasoning level; fallback to medium.
      defaultEffort: raw.medium ? "medium" : Object.keys(raw).find((k) => k !== "default") || ""
    });
  }
  return options;
}

const AGY_TIER_SUFFIX_RE = /-(low|medium|high|xhigh|max)$/i;
const AGY_LABEL_TIER_RE = /\s*\((low|medium|high|xhigh|extra|max)\)\s*$/i;
const AGY_EFFORT_ORDER = ["low", "medium", "high", "xhigh", "max"];

/**
 * Normalize legacy Antigravity tier-suffixed model IDs (e.g. `gemini-4-neon-low` + `""`)
 * into separate `{ model: "gemini-4-neon", effort: "low" }` so base models and thinking levels
 * can be selected independently (matching T3 Code).
 */
export function normalizeAntigravityModelAndEffort(model = "", effort = "") {
  const cleanModel = String(model || "").split("\t")[0].trim();
  const cleanEffort = String(effort || "").trim().toLowerCase();
  const m = cleanModel.match(AGY_TIER_SUFFIX_RE);
  if (!m) return { model: cleanModel, effort: cleanEffort };
  const baseId = cleanModel.slice(0, -m[0].length);
  const inferredEffort = m[1].toLowerCase();
  return {
    model: baseId,
    effort: cleanEffort || inferredEffort
  };
}

/**
 * Collapse flat Antigravity tier variants (`gemini-4-neon-low/medium/high/xhigh`) into one
 * base model option (`gemini-4-neon`) with an ordered `efforts` array & `defaultEffort`,
 * while leaving tierless models (`gemini-pro-orchestrator-*`) untouched.
 */
export function groupAntigravityModelOptions(rawItems = []) {
  const order = [];
  const groups = new Map();
  for (const item of Array.isArray(rawItems) ? rawItems : []) {
    const rawId = String(item?.id || "").split("\t")[0].trim();
    if (!rawId) continue;
    const rawLabel = String(item?.label || item?.short || rawId).trim();
    // Already grouped (e.g. hydrated from cache v2)
    if (Array.isArray(item?.efforts) && item.efforts.length > 0 && !AGY_TIER_SUFFIX_RE.test(rawId)) {
      if (!groups.has(rawId)) {
        order.push(rawId);
        groups.set(rawId, {
          id: rawId,
          label: rawLabel,
          short: String(item.short || rawLabel).trim(),
          desc: String(item.desc || ""),
          efforts: [...item.efforts],
          defaultEffort: String(item.defaultEffort || item.efforts[0] || "")
        });
      }
      continue;
    }
    const m = rawId.match(AGY_TIER_SUFFIX_RE);
    if (!m) {
      if (!groups.has(rawId)) {
        order.push(rawId);
        groups.set(rawId, {
          id: rawId,
          label: rawLabel,
          short: rawLabel,
          desc: String(item?.desc || ""),
          efforts: [],
          defaultEffort: ""
        });
      }
      continue;
    }
    const tier = m[1].toLowerCase();
    const baseId = rawId.slice(0, -m[0].length);
    const baseLabel = rawLabel.replace(AGY_LABEL_TIER_RE, "").trim() || baseId;
    let group = groups.get(baseId);
    if (!group) {
      order.push(baseId);
      group = {
        id: baseId,
        label: baseLabel,
        short: baseLabel,
        desc: String(item?.desc || ""),
        effortsSet: new Set(),
        firstTier: tier
      };
      groups.set(baseId, group);
    }
    if (group.effortsSet) {
      group.effortsSet.add(tier);
    } else if (Array.isArray(group.efforts) && !group.efforts.includes(tier)) {
      group.efforts.push(tier);
    }
  }
  return order.map((id) => {
    const g = groups.get(id);
    if (!g.effortsSet) return g;
    const efforts = AGY_EFFORT_ORDER.filter((lvl) => g.effortsSet.has(lvl));
    const defaultEffort = (g.firstTier && efforts.includes(g.firstTier))
      ? g.firstTier
      : (efforts.includes("high") ? "high" : (efforts.includes("medium") ? "medium" : (efforts[0] || "")));
    return {
      id: g.id,
      label: g.label,
      short: g.short,
      desc: g.desc,
      efforts,
      defaultEffort
    };
  });
}

export function parseAntigravityModelsOutput(out) {
  const flat = String(out || "").split("\n")
    .map((l) => l.trim())
    .filter((l) => Boolean(l) && !/^fetching/i.test(l))
    .map((line) => {
      const [id, ...rest] = line.split("\t");
      const cleanId = (id || "").trim();
      const label = rest.join(" ").trim() || cleanId;
      return { id: cleanId, label, short: label, desc: "", efforts: [], defaultEffort: "" };
    })
    .filter((m) => Boolean(m.id));
  return groupAntigravityModelOptions(flat);
}

const AI_PREFERENCES_FILE = path.join(PATHS.STATE, "aiPreferences.json");

export function readAiPreferences() {
  try {
    return JSON.parse(fs.readFileSync(AI_PREFERENCES_FILE, "utf8")) || {};
  } catch {
    return {};
  }
}

function normalizeFavoriteEntry(entry) {
  if (!entry || typeof entry !== "object") return null;
  const rawEngine = String(entry.engine || entry.provider || "").trim().toLowerCase().replace(/-ui$/, "");
  const rawModel = String(entry.model || entry.id || "").split("\t")[0].trim();
  if (!rawEngine || !rawModel) return null;
  const model = rawEngine === "antigravity"
    ? normalizeAntigravityModelAndEffort(rawModel, "").model
    : rawModel;
  return model ? { engine: rawEngine, model } : null;
}

function dedupeFavoriteModels(entries) {
  const out = [];
  const seen = new Set();
  for (const raw of Array.isArray(entries) ? entries : []) {
    const norm = normalizeFavoriteEntry(raw);
    if (!norm) continue;
    const key = `${norm.engine}::${norm.model.toLowerCase()}`;
    if (seen.has(key)) continue;
    seen.add(key);
    out.push(norm);
  }
  return out;
}

export function readFavoriteModels() {
  const prefs = readAiPreferences();
  return dedupeFavoriteModels(prefs.favoriteModels);
}

export function setFavoriteModel(engine, model, favorite = true) {
  const norm = normalizeFavoriteEntry({ engine, model });
  if (!norm) return readFavoriteModels();
  const prefs = readAiPreferences();
  const current = dedupeFavoriteModels(prefs.favoriteModels);
  const targetKey = `${norm.engine}::${norm.model.toLowerCase()}`;
  const filtered = current.filter((item) => `${item.engine}::${item.model.toLowerCase()}` !== targetKey);
  const next = favorite ? [...filtered, norm] : filtered;
  try {
    prefs.favoriteModels = next;
    writeJsonAtomic(AI_PREFERENCES_FILE, prefs);
  } catch {}
  return next;
}

export function setFavoriteModels(entries) {
  const next = dedupeFavoriteModels(entries);
  try {
    const prefs = readAiPreferences();
    prefs.favoriteModels = next;
    writeJsonAtomic(AI_PREFERENCES_FILE, prefs);
  } catch {}
  return next;
}

export function saveAiPreference(engine, patch) {
  if (!engine || !patch || typeof patch !== "object") return;
  try {
    const current = readAiPreferences();
    const existing = current[engine] || {};
    let cleanModel = patch.model !== undefined
      ? String(patch.model || "").split("\t")[0].trim()
      : undefined;
    let cleanEffort = patch.effort !== undefined ? String(patch.effort || "").trim() : undefined;
    if (engine === "antigravity" && cleanModel !== undefined) {
      const norm = normalizeAntigravityModelAndEffort(cleanModel, cleanEffort ?? "");
      cleanModel = norm.model;
      if (cleanEffort === undefined && norm.effort) cleanEffort = norm.effort;
    }
    const updated = {
      ...existing,
      ...(cleanModel !== undefined ? { model: cleanModel } : null),
      ...(cleanEffort !== undefined ? { effort: cleanEffort } : null)
    };
    current[engine] = updated;
    writeJsonAtomic(AI_PREFERENCES_FILE, current);
  } catch {}
}

// Resolve default model from preferences or CLI configuration.
// Engine → its model catalog reader; an engine with no entry has no catalog to offer.
const MODEL_LISTERS = {
  claude: listModelOptions,
  codex: listCodexModelOptions,
  opencode: listOpencodeModelOptions,
  antigravity: listAntigravityModelOptions,
  omp: listOmpModelOptions,
  pi: listPiModelOptions,
  devin: listDevinModelOptions,
  hermes: listHermesModelOptions
};

export function listModelOptionsFor(engine) {
  return MODEL_LISTERS[engine]?.() ?? null;
}

// Engine → its own default-model reader; an engine with no entry has no CLI default to read.
let piFirstModel = { at: 0, id: "" };
const DEFAULT_MODEL_READERS = {
  claude() {
    const settings = readClaudeSettings();
    const env = settings.env || {};
    const alias = typeof settings.model === "string" ? settings.model.trim() : "";
    if (alias) {
      const slot = SLOTS.find(([, label]) => label.toLowerCase() === alias.toLowerCase());
      return (slot && typeof env[slot[0]] === "string" && env[slot[0]].trim()) || claudeCatalogEntry(alias)?.id || alias;
    }
    if (typeof env.ANTHROPIC_MODEL === "string" && env.ANTHROPIC_MODEL.trim()) {
      return env.ANTHROPIC_MODEL.trim();
    }
    if (typeof env.ANTHROPIC_DEFAULT_SONNET_MODEL === "string" && env.ANTHROPIC_DEFAULT_SONNET_MODEL.trim()) {
      return env.ANTHROPIC_DEFAULT_SONNET_MODEL.trim();
    }
    return listModelOptions()[0]?.id || "";
  },
  codex() {
    try {
      const file = path.join(os.homedir(), ".codex", "config.toml");
      const text = fs.readFileSync(file, "utf8");
      const top = text.split(/^\s*\[/m)[0] || "";
      return /^\s*model\s*=\s*"([^"]+)"/m.exec(top)?.[1] || "";
    } catch {
      return "";
    }
  },
  antigravity() {
    return listAntigravityModelOptions()[0]?.id || "";
  },
  opencode() {
    // Read last used model from OpenCode state file.
    try {
      const file = path.join(os.homedir(), ".local", "state", "opencode", "model.json");
      const recent = JSON.parse(fs.readFileSync(file, "utf8")).recent || [];
      const { providerID, modelID } = recent[0] || {};
      if (!providerID || !modelID) return "";
      const id = `${providerID}/${modelID}`;
      const catalog = listOpencodeModelOptions();
      return catalog.length === 0 || catalog.some((m) => m.id === id) ? id : "";
    } catch {
      return "";
    }
  },
  omp() {
    try {
      const file = path.join(os.homedir(), ".omp", "agent", "config.yml");
      const text = fs.readFileSync(file, "utf8");
      const match = /^\s*default:\s*([^\s\n]+)/m.exec(text);
      if (match?.[1]) return match[1].trim();
    } catch {
      return "";
    }
  },
  // pi keeps no default in its config; a fresh session starts on the catalog's
  // first model so the composer and the spawn agree. Cached — the read spawns the CLI.
  pi() {
    const now = Date.now();
    if (piFirstModel.id && now - piFirstModel.at < AI_MODEL_CACHE_TTL_MS) return piFirstModel.id;
    const id = listPiModelOptions()[0]?.id || "";
    if (id) piFirstModel = { at: now, id };
    return id;
  },
  devin() {
    // The CLI's own record: the model its newest session actually ran — never a canned id.
    try {
      const { DatabaseSync } = require("node:sqlite");
      const dbPath = path.join(os.homedir(), ".local", "share", "devin", "cli", "sessions.db");
      if (!fs.existsSync(dbPath)) return "";
      const db = new DatabaseSync(dbPath, { readOnly: true });
      try {
        const row = db.prepare(
          "SELECT model FROM sessions WHERE model IS NOT NULL AND model != '' ORDER BY last_activity_at DESC LIMIT 1"
        ).get();
        return row?.model || "";
      } finally {
        db.close();
      }
    } catch {
      return "";
    }
  }
};

export function resolveDefaultModel(engine) {
  const saved = readAiPreferences()[engine]?.model;
  if (typeof saved === "string" && saved) {
    const clean = saved.split("\t")[0].trim();
    return engine === "antigravity" ? normalizeAntigravityModelAndEffort(clean, "").model : clean;
  }
  return DEFAULT_MODEL_READERS[engine]?.() || "";
}

// Resolve default reasoning effort from preferences or CLI configuration.
// Engine → its own default-effort reader; an engine with no entry has none to read.
const DEFAULT_EFFORT_READERS = {
  claude() {
    const level = readClaudeSettings().effortLevel;
    return typeof level === "string" ? level.trim() : "";
  },
  codex() {
    try {
      const text = fs.readFileSync(path.join(os.homedir(), ".codex", "config.toml"), "utf8");
      const top = text.split(/^\s*\[/m)[0] || "";
      return /^\s*model_reasoning_effort\s*=\s*"([^"]+)"/m.exec(top)?.[1] || "";
    } catch {
      return "";
    }
  },
  hermes() {
    // Scoped to the agent: block — a loose match catches reasoning_effort under
    // other sections (summaries, image description) that this engine never reads.
    return /^\s*reasoning_effort:\s*["']?([\w-]+)/m.exec(yamlBlock(readHermesConfig(), "agent"))?.[1] || "";
  }
};

export function resolveDefaultEffort(engine) {
  const entry = readAiPreferences()[engine];
  if (typeof entry?.effort === "string" && entry.effort) return entry.effort;
  if (engine === "antigravity" && typeof entry?.model === "string" && entry.model) {
    const norm = normalizeAntigravityModelAndEffort(entry.model, "");
    if (norm.effort) return norm.effort;
  }
  return DEFAULT_EFFORT_READERS[engine]?.() || "";
}

// The serve server's own model list (GET /api/model): the only source that
// carries limit.context, so the pane gets a real context-window denominator.
// Falls back to [] (caller keeps the CLI spawn path as last resort).
export async function listOpencodeModelOptionsFromServer() {
  try {
    const { ensureServer } = await import("./opencodeServer.js");
    const base = await ensureServer();
    const res = await fetch(`${base}/api/model`, { signal: AbortSignal.timeout(10000) });
    if (!res.ok) return [];
    const body = await res.json();
    const models = Array.isArray(body?.data) ? body.data : [];
    return models
      .filter((m) => m?.id && m?.providerID)
      .map((m) => {
        const variants = Object.keys(m.variants || {});
        const efforts = variants.filter((v) => v !== "default");
        return {
          id: `${m.providerID}/${m.id}`,
          label: m.name || `${m.providerID}/${m.id}`,
          short: m.name || m.id,
          desc: "",
          efforts,
          // 'default' is a marker, not a reasoning level; medium is OpenCode's own middle.
          defaultEffort: m.variants?.medium ? "medium" : efforts[0] || "",
          contextWindow: m.limit?.context || 0
        };
      });
  } catch {
    return [];
  }
}

// Antigravity model ids come straight from `agy models` (format: `<id>\t<label>`),
// collapsed into base models with independent `efforts` tiers (matching T3 Code).
export function listAntigravityModelOptions() {
  let out = "";
  try {
    const res = spawnSync("agy", ["models"], {
      encoding: "utf8",
      env: getExtendedEnv(),
      timeout: OPENCODE_CATALOG_TIMEOUT_MS
    });
    if (!res.error && res.status === 0) out = res.stdout || "";
  } catch {
    return [];
  }
  return parseAntigravityModelsOutput(out);
}

// List pi models over its rpc pipe — one spawnSync round trip, stdin carries the
// command, stdout the id-correlated response (`pi --list-models` has no JSON).
export function parsePiModelFrames(stdout) {
  const models = [];
  for (const line of String(stdout || "").split("\n")) {
    let frame;
    try { frame = JSON.parse(line); } catch { continue; }
    if (frame?.type !== "response" || frame.id !== "m1" || frame.success === false) continue;
    for (const m of Array.isArray(frame.data?.models) ? frame.data.models : []) {
      if (!m?.id || !m.provider) continue;
      const displayLabel = m.provider === "9router" ? m.id : (m.name || m.id);
      models.push({
        id: `${m.provider}/${m.id}`,
        provider: m.provider,
        label: displayLabel,
        short: displayLabel,
        desc: "",
        efforts: [],
        defaultEffort: "",
        contextWindow: m.contextWindow || 0
      });
    }
  }
  return models.sort((a, b) => a.provider.localeCompare(b.provider) || a.label.localeCompare(b.label));
}

export function listPiModelOptions() {
  let out = "";
  try {
    const res = spawnSync("pi", ["--mode", "rpc", "--no-session"], {
      input: JSON.stringify({ id: "m1", type: "get_available_models" }) + "\n",
      encoding: "utf8",
      env: getExtendedEnv(),
      timeout: OPENCODE_CATALOG_TIMEOUT_MS
    });
    if (!res.error && res.status === 0) out = res.stdout || "";
  } catch {
    return [];
  }
  return parsePiModelFrames(out);
}

// List OMP models via `omp models --json`; omp already filters to providers with auth.
export function listOmpModelOptions() {
  let out = "";
  try {
    const res = spawnSync("omp", ["models", "--json"], {
      encoding: "utf8",
      env: getExtendedEnv(),
      timeout: OPENCODE_CATALOG_TIMEOUT_MS
    });
    if (!res.error && res.status === 0) out = res.stdout || "";
  } catch {
    return [];
  }
  let models = [];
  try {
    models = JSON.parse(out).models || [];
  } catch {
    return [];
  }
  return models
    .filter((m) => m?.id && m.provider)
    .map((m) => {
      const id = m.selector || `${m.provider}/${m.id}`;
      // 9router in TUI displays m.id (e.g. ag/claude-sonnet-4-6, bzl/...); others use m.name || m.id
      const displayLabel = m.provider === "9router" ? m.id : (m.name || m.id);
      return {
        id,
        provider: m.provider,
        label: displayLabel,
        short: displayLabel,
        desc: "",
        efforts: Array.isArray(m.thinking) ? m.thinking : [],
        defaultEffort: "",
        contextWindow: m.contextWindow || 0
      };
    })
    .sort((a, b) => a.provider.localeCompare(b.provider) || a.label.localeCompare(b.label));
}

// List Devin models via `devin models list --format json`: families carry the
// provider label, each variant (reasoning level baked into the uid) one option.
export function listDevinModelOptions() {
  let out = "";
  try {
    const res = spawnSync("devin", ["models", "list", "--format", "json"], {
      encoding: "utf8",
      env: getExtendedEnv(),
      timeout: OPENCODE_CATALOG_TIMEOUT_MS
    });
    if (!res.error && res.status === 0) out = res.stdout || "";
  } catch {
    return [];
  }
  let families = [];
  try {
    families = JSON.parse(out).families || [];
  } catch {
    return [];
  }
  const options = [];
  for (const family of families) {
    for (const v of family.variants || []) {
      if (!v.model_uid) continue;
      options.push({
        id: v.model_uid,
        provider: family.family_label || family.slug || "Devin",
        label: v.label || v.model_uid,
        short: v.label || v.model_uid,
        desc: v.cost_summary || "",
        efforts: [],
        defaultEffort: "",
        // The catalog carries no window; usage_update reports the live one.
        contextWindow: 0
      });
    }
  }
  return options.sort((a, b) => a.provider.localeCompare(b.provider) || a.label.localeCompare(b.label));
}

// Merge models matching OpenCode TUI structure:
// Recent at the top, followed by OpenCode Go and OpenCode Zen.
// Non-blocking async variant so the Node.js event loop and Socket.IO heartbeats never stall.
export function parseOpencodeVerboseModels(out) {
  const options = [];
  const lines = String(out || "").split("\n");
  for (let i = 0; i < lines.length; i++) {
    const id = lines[i].trim();
    if (!/^[\w.-]+\/[\w.-]+$/.test(id) || lines[i + 1]?.trim() !== "{") continue;
    let json = "", depth = 0;
    for (let j = i + 1; j < lines.length; j++) {
      json += lines[j];
      for (const ch of lines[j]) {
        if (ch === "{") depth++;
        else if (ch === "}") depth--;
      }
      if (depth === 0) { i = j; break; }
    }
    let model = null;
    try { model = JSON.parse(json); } catch {}
    const raw = model?.variants || {};
    options.push({
      id,
      label: id,
      short: id,
      efforts: Object.keys(raw),
      defaultEffort: raw.medium ? "medium" : Object.keys(raw).find((k) => k !== "default") || ""
    });
  }
  return options;
}

function parseDevinModelsJson(out) {
  let families = [];
  try {
    families = JSON.parse(out).families || [];
  } catch {
    return [];
  }
  const options = [];
  for (const family of families) {
    for (const v of family.variants || []) {
      if (!v.model_uid) continue;
      options.push({
        id: v.model_uid,
        provider: family.family_label || family.slug || "Devin",
        label: v.label || v.model_uid,
        short: v.label || v.model_uid,
        desc: v.cost_summary || "",
        efforts: [],
        defaultEffort: "",
        contextWindow: 0
      });
    }
  }
  return options.sort((a, b) => a.provider.localeCompare(b.provider) || a.label.localeCompare(b.label));
}

export async function listAllOpencodeModelOptions({ includeServer = true, timeoutMs = OPENCODE_CATALOG_TIMEOUT_MS } = {}) {
  const byId = new Map();
  const recentIds = [];

  // 1. Read recent models from OpenCode state file
  try {
    const stateFile = path.join(os.homedir(), ".local", "state", "opencode", "model.json");
    const state = JSON.parse(fs.readFileSync(stateFile, "utf8"));
    for (const r of state?.recent || []) {
      if (r?.providerID && r?.modelID) {
        recentIds.push(`${r.providerID}/${r.modelID}`);
      }
    }
  } catch {}

  // 2. Read CLI models asynchronously (`opencode models --verbose`)
  const cliOut = await spawnStdoutAsync("opencode", ["models", "--verbose"], { timeoutMs });
  for (const m of parseOpencodeVerboseModels(cliOut)) {
    const provider = m.id.startsWith("opencode-go/") ? "opencode-go" : "opencode";
    byId.set(m.id, {
      ...m,
      provider,
      label: m.label || m.id,
      short: m.short || m.id,
      desc: m.desc || "",
      contextWindow: m.contextWindow || 0
    });
  }

  // 3. Read server models (GET /api/model) carrying contextWindow and display names
  if (includeServer) {
    const serverModels = await listOpencodeModelOptionsFromServer();
    for (const m of serverModels) {
      const existing = byId.get(m.id);
      const provider = m.id.startsWith("opencode-go/") ? "opencode-go" : "opencode";
      byId.set(m.id, {
        ...existing,
        ...m,
        provider,
        label: m.label || existing?.label || m.id,
        short: m.short || existing?.short || m.id
      });
    }
  }

  // 4. Attach recent info
  const all = Array.from(byId.values()).map((m) => {
    const recIdx = recentIds.indexOf(m.id);
    return {
      ...m,
      recent: recIdx >= 0,
      recentRank: recIdx >= 0 ? recIdx : 999
    };
  });

  return all;
}

// ── Hermes ──────────────────────────────────────────────────────────────────
// hermes_constants.py VALID_REASONING_EFFORTS (0.21.4); "none" disables thinking.
export const HERMES_EFFORTS = new Set(["none", "minimal", "low", "medium", "high", "xhigh", "max", "ultra"]);

const hermesConfigPath = () => path.join(os.homedir(), ".hermes", "config.yaml");
const readHermesConfig = () => {
  try { return fs.readFileSync(hermesConfigPath(), "utf8"); } catch { return ""; }
};

// Top-level `key:` block of a YAML file — a loose key match anywhere would catch
// the same name nested under another section.
function yamlBlock(text, key) {
  const m = new RegExp(`^${key}:\\s*$`, "m").exec(text);
  if (!m) return "";
  const rest = text.slice(m.index + m[0].length);
  const next = /^[A-Za-z_]/m.exec(rest);
  return next ? rest.slice(0, next.index) : rest;
}

// The wire has no reasoning switch — config.yaml is the only door and it is read
// once per session build, so a change costs a config write + process recycle.
export function setHermesReasoningEffort(effort) {
  const file = hermesConfigPath();
  const text = fs.readFileSync(file, "utf8");
  const head = /^agent:[ \t]*$/m.exec(text);
  if (!head) throw new Error("No agent: block in ~/.hermes/config.yaml");
  const start = head.index + head[0].length;
  const rest = text.slice(start);
  const next = /^[A-Za-z_]/m.exec(rest);
  const end = next ? start + next.index : text.length;
  const block = text.slice(start, end);
  if (!/^[ \t]*reasoning_effort:/m.test(block)) throw new Error("No agent.reasoning_effort key in ~/.hermes/config.yaml");
  const patched = block.replace(/^([ \t]*reasoning_effort:\s*).*$/m, `$1${effort}`);
  fs.writeFileSync(file, text.slice(0, start) + patched + text.slice(end));
}

// The live catalog the running adapter absorbed from session/new — the connect ack
// serves it, so a reconnect never trades the full menu for the config fallback.
let hermesLiveCatalog = null;
export function setHermesLiveCatalog(options) {
  hermesLiveCatalog = Array.isArray(options) && options.length ? options : null;
}

export function listHermesModelOptions() {
  if (hermesLiveCatalog) return hermesLiveCatalog;
  const modelBlock = yamlBlock(readHermesConfig(), "model");
  const model = /^\s*default:\s*["']?([^"'\n]+)/m.exec(modelBlock)?.[1]?.trim() || "";
  if (!model) return [];
  const provider = /^\s*provider:\s*["']?([^"'\n]+)/m.exec(modelBlock)?.[1]?.trim() || "";
  // ids are "provider:model" on this wire (the picker's own encoding), so the
  // fallback row must match or a pick from it would 404 the session/set_model.
  const id = provider && !model.startsWith(`${provider}:`) ? `${provider}:${model}` : model;
  return [{ id, label: id, short: id, desc: "", efforts: [], defaultEffort: "", contextWindow: 0 }];
}

// Non-blocking child-process runner so CLI catalog probes (especially `agy models`, ~4.9s)
// never freeze the Node.js event loop or drop Socket.IO heartbeats.
function spawnStdoutAsync(cmd, args, { input = null, timeoutMs = OPENCODE_CATALOG_TIMEOUT_MS } = {}) {
  return new Promise((resolve) => {
    let stdout = "";
    let settled = false;
    const finish = (out) => {
      if (settled) return;
      settled = true;
      resolve(out);
    };
    let child;
    try {
      child = spawn(cmd, args, { env: getExtendedEnv(), stdio: [input != null ? "pipe" : "ignore", "pipe", "ignore"] });
    } catch {
      return finish("");
    }
    const timer = setTimeout(() => {
      try { child.kill("SIGKILL"); } catch {}
      finish("");
    }, timeoutMs);
    child.stdout?.on("data", (chunk) => { stdout += chunk.toString("utf8"); });
    child.on("error", () => { clearTimeout(timer); finish(""); });
    child.on("close", (code) => { clearTimeout(timer); finish(code === 0 ? stdout : ""); });
    if (input != null && child.stdin) {
      try { child.stdin.end(input); } catch {}
    }
  });
}

const inFlightCatalogs = new Map();

export async function listModelOptionsForAsync(engine) {
  if (!engine) return [];
  if (inFlightCatalogs.has(engine)) return inFlightCatalogs.get(engine);
  const run = (async () => {
    switch (engine) {
      case "claude":
        await refreshClaudeCliModels();
        return listModelOptions();
      case "codex": {
        const profileOptions = readCodexProfiles();
        const out = await spawnStdoutAsync("codex", ["debug", "models"], { timeoutMs: CODEX_CATALOG_TIMEOUT_MS });
        let liveModels = [];
        try { liveModels = JSON.parse(out || "{}").models || []; } catch {}
        return mergeCodexOptions(profileOptions, liveModels);
      }
      case "antigravity": {
        const out = await spawnStdoutAsync("agy", ["models"], { timeoutMs: OPENCODE_CATALOG_TIMEOUT_MS });
        return parseAntigravityModelsOutput(out);
      }
      case "opencode":
        return await listAllOpencodeModelOptions({ includeServer: true, timeoutMs: OPENCODE_CATALOG_TIMEOUT_MS });
      case "pi": {
        const out = await spawnStdoutAsync("pi", ["--mode", "rpc", "--no-session"], {
          input: JSON.stringify({ id: "m1", type: "get_available_models" }) + "\n",
          timeoutMs: OPENCODE_CATALOG_TIMEOUT_MS
        });
        return parsePiModelFrames(out);
      }
      case "omp": {
        const out = await spawnStdoutAsync("omp", ["models", "--json"], { timeoutMs: OPENCODE_CATALOG_TIMEOUT_MS });
        let models = [];
        try { models = JSON.parse(out).models || []; } catch {}
        return models
          .filter((m) => m?.id && m.provider)
          .map((m) => {
            const id = m.selector || `${m.provider}/${m.id}`;
            const displayLabel = m.provider === "9router" ? m.id : (m.name || m.id);
            return {
              id,
              provider: m.provider,
              label: displayLabel,
              short: displayLabel,
              desc: "",
              efforts: Array.isArray(m.thinking) ? m.thinking : [],
              defaultEffort: "",
              contextWindow: m.contextWindow || 0
            };
          })
          .sort((a, b) => a.provider.localeCompare(b.provider) || a.label.localeCompare(b.label));
      }
      case "devin": {
        const out = await spawnStdoutAsync("devin", ["models", "list", "--format", "json"], {
          timeoutMs: OPENCODE_CATALOG_TIMEOUT_MS
        });
        return parseDevinModelsJson(out);
      }
      case "hermes":
        return listHermesModelOptions();
      default:
        return [];
    }
  })();
  inFlightCatalogs.set(engine, run);
  try {
    return await run;
  } finally {
    inFlightCatalogs.delete(engine);
  }
}

import { loadProviderHandoff } from "./providerHandoff.js";

// Per-session model & effort selection store (1:1 with T3 Code's per-thread modelSelection),
// hydrated from disk (`handoff-<sessionId>.json`) across host restarts so a chosen provider/model
// never silently reverts to an earlier engine.
const sessionModelSelections = new Map();

export function getSessionModelSelection(sessionId) {
  if (!sessionId) return null;
  if (sessionModelSelections.has(sessionId)) {
    return sessionModelSelections.get(sessionId);
  }
  const disk = loadProviderHandoff(sessionId);
  if (disk && (disk.activeEngine || disk.selectedModel || disk.selectedEffort || disk.selectedMode)) {
    const hydrated = {
      ...(disk.activeEngine ? { engine: disk.activeEngine } : {}),
      ...(disk.selectedModel ? { model: disk.selectedModel } : {}),
      ...(disk.selectedEffort ? { effort: disk.selectedEffort } : {}),
      ...(disk.selectedMode ? { mode: disk.selectedMode } : {})
    };
    if (Object.keys(hydrated).length > 0) {
      sessionModelSelections.set(sessionId, hydrated);
      return hydrated;
    }
  }
  return null;
}

export function saveSessionModelSelection(sessionId, patch) {
  if (!sessionId || !patch || typeof patch !== "object") return null;
  const prev = sessionModelSelections.get(sessionId) || {};
  const nextEngine = typeof patch.engine === "string" && patch.engine.trim() ? patch.engine.trim().toLowerCase() : null;
  const engineChanged = Boolean(nextEngine && prev.engine && prev.engine !== nextEngine);
  const next = engineChanged ? { engine: nextEngine } : { ...prev };
  if (nextEngine) next.engine = nextEngine;
  if (typeof patch.model === "string" && patch.model.trim()) {
    next.model = patch.model.split("\t")[0].trim();
  } else if (engineChanged) {
    delete next.model;
  }
  if (typeof patch.effort === "string" && patch.effort.trim()) {
    next.effort = patch.effort.trim();
  } else if (patch.effort === "" || engineChanged) {
    delete next.effort;
  }
  if (typeof patch.mode === "string" && patch.mode.trim()) {
    next.mode = patch.mode.trim();
  }
  sessionModelSelections.set(sessionId, next);
  return next;
}

export function clearSessionModelSelection(sessionId) {
  if (sessionId) sessionModelSelections.delete(sessionId);
}
