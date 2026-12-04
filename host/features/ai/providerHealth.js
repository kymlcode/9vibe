/**
 * Real-time local AI provider health, authentication, and model catalog registry.
 *
 * Modeled on T3 Code's ProviderRegistry + ClaudeProvider + CodexProvider +
 * AntigravityProvider + providerStatusCache:
 *  - Hydrates immediately from atomic disk cache on startup (0ms cold read).
 *  - Runs non-blocking async per-provider health & auth probes (never spawnSync).
 *  - Accurately detects logged-out / unauthenticated providers (e.g. Claude Code
 *    when `claude auth status` reports `loggedIn: false`, Codex when `account/read`
 *    reports `requiresOpenaiAuth: true` without an account, Antigravity when
 *    Google sign-in is missing) while respecting custom endpoints / API keys /
 *    custom `model_provider` entries in `~/.codex/config.toml` and `~/.claude/settings.json`.
 *  - Protects previously-ready providers against transient probe timeouts (retains
 *    models and schedules a fast 30s recheck) while immediately surfacing explicit
 *    unauthenticated states.
 *  - Watches local auth/config directories (debounced) + periodic background refresh
 *    and emits live `providersUpdated` notifications to connected clients.
 */
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { spawn } from "node:child_process";
import { PATHS } from "../../lib/constants.js";
import { writeJsonAtomic } from "../../lib/atomicFile.js";
import { createLogger } from "../../lib/logger.js";
import { AI_ENGINES, claudeBin } from "./constants.js";
import { getExtendedEnv } from "./adapters/env.js";
import { detectAgentClis, agentById } from "../terminal/agentCatalog.js";
import {
  listModelOptions,
  listModelOptionsForAsync,
  parseOpencodeVerboseModels,
  parseAntigravityModelsOutput,
  groupAntigravityModelOptions,
  normalizeAntigravityModelAndEffort,
  resolveDefaultModel,
  resolveDefaultEffort,
  readAiPreferences
} from "./models.js";
import { normalizeEngineId } from "./providerHandoff.js";

const logger = createLogger("provider-health");

export const PROVIDER_ENGINE_ORDER = Object.freeze([
  AI_ENGINES.CLAUDE,
  AI_ENGINES.CODEX,
  AI_ENGINES.ANTIGRAVITY,
  AI_ENGINES.OPENCODE,
  AI_ENGINES.OMP,
  AI_ENGINES.PI,
  AI_ENGINES.DEVIN,
  AI_ENGINES.HERMES
]);

export const PROVIDER_ENGINE_SET = new Set(PROVIDER_ENGINE_ORDER);

const DEFAULT_PROBE_TIMEOUT_MS = 6_000;
const CODEX_PROBE_TIMEOUT_MS = 10_000;
const ANTIGRAVITY_PROBE_TIMEOUT_MS = 9_000;
const CACHE_FRESH_TTL_MS = 3 * 60 * 1000;
const PERIODIC_REFRESH_MS = 5 * 60 * 1000;
const TRANSIENT_RECHECK_MS = 30 * 1000;
const WATCH_DEBOUNCE_MS = 850;
const MAX_PROBE_BYTES = 2 * 1024 * 1024;

function cacheFilePath() {
  return path.join(PATHS.STATE, "providerStatusCache.json");
}

function probeEnv() {
  return {
    ...getExtendedEnv(),
    MISE_OFFLINE: "1",
    CLAUDE_CODE_AUTO_CONNECT_IDE: "0",
    CLAUDE_CODE_IDE_SKIP_AUTO_INSTALL: "1"
  };
}

// Non-blocking subprocess collector with SIGINT -> SIGKILL cleanup.
function runProbeCommand(cmd, args, { timeoutMs = DEFAULT_PROBE_TIMEOUT_MS, input = null, env = null } = {}) {
  return new Promise((resolve) => {
    let stdout = "";
    let stderr = "";
    let settled = false;
    let timedOut = false;
    let child;
    const finish = (result) => {
      if (settled) return;
      settled = true;
      resolve(result);
    };
    try {
      child = spawn(cmd, args, {
        env: env || probeEnv(),
        stdio: [input != null ? "pipe" : "ignore", "pipe", "pipe"]
      });
    } catch (err) {
      return finish({ code: null, stdout: "", stderr: "", timedOut: false, error: err });
    }
    let killTimer = null;
    const timer = setTimeout(() => {
      timedOut = true;
      try { child.kill("SIGINT"); } catch {}
      killTimer = setTimeout(() => {
        try { child.kill("SIGKILL"); } catch {}
      }, 600);
      killTimer.unref?.();
      finish({ code: null, stdout, stderr, timedOut: true, error: null });
    }, timeoutMs);
    timer.unref?.();
    child.stdout?.on("data", (chunk) => {
      if (stdout.length < MAX_PROBE_BYTES) stdout += chunk.toString("utf8");
    });
    child.stderr?.on("data", (chunk) => {
      if (stderr.length < MAX_PROBE_BYTES) stderr += chunk.toString("utf8");
    });
    child.on("error", (err) => {
      clearTimeout(timer);
      if (killTimer) clearTimeout(killTimer);
      finish({ code: null, stdout, stderr, timedOut, error: err });
    });
    child.on("close", (code) => {
      clearTimeout(timer);
      if (killTimer) clearTimeout(killTimer);
      finish({ code, stdout, stderr, timedOut, error: null });
    });
    if (input != null && child.stdin) {
      try { child.stdin.end(input); } catch {}
    }
  });
}

function parseVersionText(text) {
  const m = /(?:^|\s)v?(\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?)(?=\s|$)/.exec(String(text || ""));
  return m ? m[1] : null;
}

function readJsonFileSafe(filePath) {
  try {
    return JSON.parse(fs.readFileSync(filePath, "utf8"));
  } catch {
    return null;
  }
}

function defaultModelForProvider(engine, modelOptions) {
  const pref = readAiPreferences()?.[engine]?.model;
  if (typeof pref === "string" && pref.trim()) return pref.split("\t")[0].trim();
  if (engine === AI_ENGINES.ANTIGRAVITY) {
    return modelOptions?.[0]?.id || "";
  }
  const fromConfig = resolveDefaultModel(engine);
  if (fromConfig) return fromConfig;
  return modelOptions?.[0]?.id || "";
}

function defaultEffortForProvider(engine, modelOptions, defaultModel) {
  const fromPref = resolveDefaultEffort(engine);
  if (fromPref) return fromPref;
  const matched = (modelOptions || []).find((m) => m.id === defaultModel);
  if (matched?.defaultEffort) return matched.defaultEffort;
  return engine === AI_ENGINES.CODEX ? "xhigh" : "";
}

function formatClaudeAuthLabel(parsed) {
  if (!parsed || typeof parsed !== "object") return "";
  const method = String(parsed.authMethod || "").toLowerCase();
  if (method.includes("api") || method.includes("key")) return "Claude API Key";
  const sub = String(parsed.subscriptionType || "").toLowerCase().replace(/[\s_-]+/g, "");
  if (sub.includes("max20")) return "Claude Ultra Subscription";
  if (sub.includes("max")) return "Claude Max Subscription";
  if (sub.includes("pro")) return "Claude Pro Subscription";
  if (sub.includes("team")) return "Claude Team Subscription";
  if (sub.includes("enterprise")) return "Claude Enterprise Subscription";
  if (parsed.apiProvider === "bedrock") return "Amazon Bedrock";
  if (parsed.apiProvider === "vertex") return "Google Vertex AI";
  return parsed.email ? `Claude (${parsed.email})` : "Claude Account";
}

function isCustomAnthropicEndpoint(rawUrl) {
  const trimmed = String(rawUrl || "").trim();
  if (!trimmed) return false;
  try {
    const parsed = new URL(trimmed);
    return parsed.hostname !== "api.anthropic.com";
  } catch {
    return false;
  }
}

function detectClaudeCustomAuth() {
  const settings = readJsonFileSafe(path.join(os.homedir(), ".claude", "settings.json")) || {};
  const settingsEnv = settings.env && typeof settings.env === "object" ? settings.env : {};
  const merged = { ...process.env, ...settingsEnv };
  const baseUrl = merged.ANTHROPIC_BASE_URL || "";
  if (isCustomAnthropicEndpoint(baseUrl)) {
    return { authenticated: true, label: "Custom API endpoint" };
  }
  if (String(merged.CLAUDE_CODE_USE_BEDROCK || "").trim() === "1") {
    return { authenticated: true, label: "Amazon Bedrock" };
  }
  if (String(merged.CLAUDE_CODE_USE_VERTEX || "").trim() === "1") {
    return { authenticated: true, label: "Google Vertex AI" };
  }
  if (String(merged.CLAUDE_CODE_USE_FOUNDRY || "").trim() === "1") {
    return { authenticated: true, label: "Azure Foundry" };
  }
  if (String(merged.ANTHROPIC_API_KEY || "").trim() || String(merged.ANTHROPIC_AUTH_TOKEN || "").trim()) {
    return { authenticated: true, label: "Claude API Key" };
  }
  return { authenticated: false, label: "" };
}

export async function probeClaudeProvider(installed) {
  const meta = agentById(AI_ENGINES.CLAUDE);
  const label = meta?.label || "Claude Code";
  const short = meta?.short || "Claude";
  const checkedAt = Date.now();

  if (!installed) {
    const modelOptions = listModelOptions();
    const defaultModel = defaultModelForProvider(AI_ENGINES.CLAUDE, modelOptions);
    const defaultEffort = defaultEffortForProvider(AI_ENGINES.CLAUDE, modelOptions, defaultModel);
    return {
      engine: AI_ENGINES.CLAUDE,
      label,
      short,
      installed: false,
      available: false,
      status: "error",
      authStatus: "unknown",
      authLabel: "",
      version: null,
      message: "Claude Agent CLI (`claude`) was not found on PATH.",
      checkedAt,
      defaultModel,
      defaultEffort,
      modelOptions
    };
  }

  const bin = claudeBin();
  const customAuth = detectClaudeCustomAuth();
  const [authRes, verRes, modelOptions] = await Promise.all([
    runProbeCommand(bin, ["auth", "status"], { timeoutMs: DEFAULT_PROBE_TIMEOUT_MS }),
    runProbeCommand(bin, ["--version"], { timeoutMs: 4_000 }),
    listModelOptionsForAsync(AI_ENGINES.CLAUDE)
  ]);
  const defaultModel = defaultModelForProvider(AI_ENGINES.CLAUDE, modelOptions);
  const defaultEffort = defaultEffortForProvider(AI_ENGINES.CLAUDE, modelOptions, defaultModel);
  const version = parseVersionText(verRes.stdout || verRes.stderr);

  let parsed = null;
  if (authRes.stdout) {
    try { parsed = JSON.parse(authRes.stdout.trim()); } catch {}
  }

  if (customAuth.authenticated) {
    return {
      engine: AI_ENGINES.CLAUDE,
      label,
      short,
      installed: true,
      available: true,
      status: "ready",
      authStatus: "authenticated",
      authLabel: customAuth.label,
      version,
      message: "",
      checkedAt,
      defaultModel,
      defaultEffort,
      modelOptions
    };
  }

  if (parsed && typeof parsed === "object") {
    const nonFirstParty = parsed.apiProvider && parsed.apiProvider !== "firstParty";
    const loggedIn = parsed.loggedIn === true || nonFirstParty || (parsed.authMethod && parsed.authMethod !== "none");
    if (loggedIn) {
      return {
        engine: AI_ENGINES.CLAUDE,
        label,
        short,
        installed: true,
        available: true,
        status: "ready",
        authStatus: "authenticated",
        authLabel: formatClaudeAuthLabel(parsed),
        version,
        message: "",
        checkedAt,
        defaultModel,
        defaultEffort,
        modelOptions
      };
    }
    return {
      engine: AI_ENGINES.CLAUDE,
      label,
      short,
      installed: true,
      available: false,
      status: "error",
      authStatus: "unauthenticated",
      authLabel: "",
      version,
      message: "Claude Code is not authenticated. Run `claude auth login` and try again.",
      checkedAt,
      defaultModel,
      defaultEffort,
      modelOptions
    };
  }

  if (authRes.timedOut) {
    return {
      engine: AI_ENGINES.CLAUDE,
      label,
      short,
      installed: true,
      available: false,
      status: "warning",
      authStatus: "unknown",
      authLabel: "",
      version,
      message: "Timed out while checking Claude Code authentication status.",
      checkedAt,
      transientFailure: true,
      defaultModel,
      defaultEffort,
      modelOptions
    };
  }

  // Fallback for older Claude CLI builds without `claude auth status`: inspect local auth files.
  const claudeJson = readJsonFileSafe(path.join(os.homedir(), ".claude.json"));
  const credsJson = readJsonFileSafe(path.join(os.homedir(), ".claude", ".credentials.json"));
  const hasLocalCreds = Boolean(claudeJson?.oauthAccount || credsJson?.claudeAiOauth?.accessToken);
  if (hasLocalCreds) {
    return {
      engine: AI_ENGINES.CLAUDE,
      label,
      short,
      installed: true,
      available: true,
      status: "ready",
      authStatus: "authenticated",
      authLabel: "Claude Account",
      version,
      message: "",
      checkedAt,
      defaultModel,
      defaultEffort,
      modelOptions
    };
  }

  return {
    engine: AI_ENGINES.CLAUDE,
    label,
    short,
    installed: true,
    available: false,
    status: "error",
    authStatus: "unauthenticated",
    authLabel: "",
    version,
    message: "Claude Code is not authenticated. Run `claude auth login` and try again.",
    checkedAt,
    defaultModel,
    defaultEffort,
    modelOptions
  };
}

function readCodexCustomProviderHint() {
  const codexHome = process.env.CODEX_HOME?.trim() || path.join(os.homedir(), ".codex");
  try {
    const text = fs.readFileSync(path.join(codexHome, "config.toml"), "utf8");
    const top = text.split(/^\s*\[/m)[0] || "";
    const provider = /^\s*model_provider\s*=\s*"([^"]+)"/m.exec(top)?.[1]?.trim() || "";
    if (provider && provider !== "openai") {
      return { customProvider: provider };
    }
    const baseUrl = /^\s*openai_base_url\s*=\s*"([^"]+)"/m.exec(top)?.[1]?.trim() || "";
    if (baseUrl) {
      return { customProvider: baseUrl };
    }
  } catch {}
  if (String(process.env.OPENAI_API_KEY || "").trim()) {
    return { customProvider: "OpenAI API Key" };
  }
  return { customProvider: "" };
}

function formatCodexAccountLabel(account, customHint = "") {
  if (!account) return customHint ? `Custom provider (${customHint})` : "";
  if (account.type === "apiKey") return "OpenAI API Key";
  if (account.type === "amazonBedrock") return "Amazon Bedrock";
  if (account.type === "chatgpt") {
    const plan = String(account.planType || "").toLowerCase();
    if (plan === "pro") return "ChatGPT Pro";
    if (plan === "plus") return "ChatGPT Plus";
    if (plan === "team" || plan === "business") return "ChatGPT Business";
    if (plan === "enterprise") return "ChatGPT Enterprise";
    return account.email ? `ChatGPT (${account.email})` : "ChatGPT";
  }
  return customHint || "Codex";
}

// Ephemeral JSON-RPC probe mirroring T3 Code's `probeCodexAppServerProvider`:
// sends `initialize` -> `initialized` notification -> `account/read`, then exits cleanly.
function probeCodexAppServerAccount(timeoutMs = CODEX_PROBE_TIMEOUT_MS) {
  return new Promise((resolve) => {
    let settled = false;
    let child;
    let buf = "";
    let initId = 1;
    let accountId = 2;
    let version = null;
    let killTimer = null;
    let hardKillTimer = null;

    const cleanup = () => {
      if (killTimer) clearTimeout(killTimer);
      if (hardKillTimer) clearTimeout(hardKillTimer);
      if (child && child.exitCode == null && child.signalCode == null) {
        try { child.stdin?.end(); } catch {}
        try { child.kill("SIGINT"); } catch {}
        hardKillTimer = setTimeout(() => {
          try { child.kill("SIGKILL"); } catch {}
        }, 700);
        hardKillTimer.unref?.();
      }
    };

    const finish = (res) => {
      if (settled) return;
      settled = true;
      cleanup();
      resolve(res);
    };

    try {
      child = spawn("codex", ["app-server"], {
        env: probeEnv(),
        stdio: ["pipe", "pipe", "pipe"]
      });
    } catch (err) {
      return finish({ ok: false, error: err.message, timedOut: false });
    }

    killTimer = setTimeout(() => {
      finish({ ok: false, error: "Timed out checking Codex app-server status.", timedOut: true });
    }, timeoutMs);
    killTimer.unref?.();

    const writeMsg = (obj) => {
      try {
        if (child.stdin?.writable) child.stdin.write(JSON.stringify(obj) + "\n");
      } catch {}
    };

    child.stdin?.on("error", () => {});
    child.on("error", (err) => finish({ ok: false, error: err.message, timedOut: false }));
    child.on("close", (code) => {
      finish({ ok: false, error: `Codex app-server exited (code ${code ?? "?"})`, timedOut: false });
    });

    child.stdout?.on("data", (chunk) => {
      buf += chunk.toString("utf8");
      const lines = buf.split("\n");
      buf = lines.pop() ?? "";
      for (const line of lines) {
        const trimmed = line.trim();
        if (!trimmed) continue;
        let msg;
        try { msg = JSON.parse(trimmed); } catch { continue; }
        if (msg.id === initId) {
          if (msg.error) {
            return finish({ ok: false, error: msg.error.message || "Codex initialize failed", timedOut: false });
          }
          const ua = String(msg.result?.userAgent || "");
          const vm = /\/([^\s]+)/.exec(ua);
          version = vm ? vm[1] : null;
          // Mandatory JSON-RPC handshake notification required by Codex app-server.
          writeMsg({ jsonrpc: "2.0", method: "initialized", params: {} });
          writeMsg({ jsonrpc: "2.0", id: accountId, method: "account/read", params: {} });
        } else if (msg.id === accountId) {
          if (msg.error) {
            return finish({ ok: false, error: msg.error.message || "account/read failed", timedOut: false, version });
          }
          return finish({ ok: true, accountResponse: msg.result || {}, version });
        }
      }
    });

    writeMsg({
      jsonrpc: "2.0",
      id: initId,
      method: "initialize",
      params: {
        clientInfo: { name: "9vibe", title: "9Vibe", version: "1.0.0" },
        capabilities: { experimentalApi: true, requestAttestation: false }
      }
    });
  });
}

export async function probeCodexProvider(installed) {
  const meta = agentById(AI_ENGINES.CODEX);
  const label = meta?.label || "Codex";
  const short = meta?.short || "Codex";
  const checkedAt = Date.now();

  if (!installed) {
    return {
      engine: AI_ENGINES.CODEX,
      label,
      short,
      installed: false,
      available: false,
      status: "error",
      authStatus: "unknown",
      authLabel: "",
      version: null,
      message: "Codex CLI (`codex`) was not found on PATH.",
      checkedAt,
      defaultModel: "",
      defaultEffort: "xhigh",
      modelOptions: []
    };
  }

  const customHint = readCodexCustomProviderHint().customProvider;
  const [rpcRes, modelOptions] = await Promise.all([
    probeCodexAppServerAccount(CODEX_PROBE_TIMEOUT_MS),
    listModelOptionsForAsync(AI_ENGINES.CODEX).catch(() => [])
  ]);
  const defaultModel = defaultModelForProvider(AI_ENGINES.CODEX, modelOptions);
  const defaultEffort = defaultEffortForProvider(AI_ENGINES.CODEX, modelOptions, defaultModel);

  if (rpcRes.ok) {
    const acc = rpcRes.accountResponse || {};
    if (acc.account) {
      return {
        engine: AI_ENGINES.CODEX,
        label,
        short,
        installed: true,
        available: true,
        status: "ready",
        authStatus: "authenticated",
        authLabel: formatCodexAccountLabel(acc.account, customHint),
        version: rpcRes.version,
        message: "",
        checkedAt,
        defaultModel,
        defaultEffort,
        modelOptions
      };
    }
    if (acc.requiresOpenaiAuth === false) {
      return {
        engine: AI_ENGINES.CODEX,
        label,
        short,
        installed: true,
        available: true,
        status: "ready",
        authStatus: "authenticated",
        authLabel: formatCodexAccountLabel(null, customHint),
        version: rpcRes.version,
        message: "",
        checkedAt,
        defaultModel,
        defaultEffort,
        modelOptions
      };
    }
    return {
      engine: AI_ENGINES.CODEX,
      label,
      short,
      installed: true,
      available: false,
      status: "error",
      authStatus: "unauthenticated",
      authLabel: "",
      version: rpcRes.version,
      message: "Codex CLI is not authenticated. Run `codex login` and try again.",
      checkedAt,
      defaultModel,
      defaultEffort,
      modelOptions
    };
  }

  // Fallback when app-server probe fails/times out: respect custom provider / `codex login status`.
  const [loginRes, verRes] = await Promise.all([
    runProbeCommand("codex", ["login", "status"], { timeoutMs: 3_500 }),
    runProbeCommand("codex", ["--version"], { timeoutMs: 3_500 })
  ]);
  const version = rpcRes.version || parseVersionText(verRes.stdout || verRes.stderr);
  const loginText = `${loginRes.stdout}\n${loginRes.stderr}`.trim();
  if (customHint) {
    return {
      engine: AI_ENGINES.CODEX,
      label,
      short,
      installed: true,
      available: true,
      status: "ready",
      authStatus: "authenticated",
      authLabel: `Custom provider (${customHint})`,
      version,
      message: "",
      checkedAt,
      defaultModel,
      defaultEffort,
      modelOptions
    };
  }
  if (/not logged in|unauthenticated|login required/i.test(loginText) || loginRes.code !== 0) {
    return {
      engine: AI_ENGINES.CODEX,
      label,
      short,
      installed: true,
      available: false,
      status: "error",
      authStatus: "unauthenticated",
      authLabel: "",
      version,
      message: "Codex CLI is not authenticated. Run `codex login` and try again.",
      checkedAt,
      defaultModel,
      defaultEffort,
      modelOptions
    };
  }
  return {
    engine: AI_ENGINES.CODEX,
    label,
    short,
    installed: true,
    available: true,
    status: rpcRes.timedOut ? "warning" : "ready",
    authStatus: "authenticated",
    authLabel: "Codex",
    version,
    message: rpcRes.timedOut ? "Codex app-server probe timed out; using CLI login state." : "",
    checkedAt,
    transientFailure: Boolean(rpcRes.timedOut),
    defaultModel,
    defaultEffort,
    modelOptions
  };
}

function parseAgyModelsText(out) {
  return parseAntigravityModelsOutput(out);
}

export async function probeAntigravityProvider(installed) {
  const meta = agentById(AI_ENGINES.ANTIGRAVITY);
  const label = meta?.label || "Antigravity";
  const short = meta?.short || "Antigravity";
  const checkedAt = Date.now();

  if (!installed) {
    return {
      engine: AI_ENGINES.ANTIGRAVITY,
      label,
      short,
      installed: false,
      available: false,
      status: "error",
      authStatus: "unknown",
      authLabel: "",
      version: null,
      message: "Antigravity CLI (`agy`) was not found on PATH.",
      checkedAt,
      defaultModel: "",
      defaultEffort: "",
      modelOptions: []
    };
  }

  const [modelsRes, verRes] = await Promise.all([
    runProbeCommand("agy", ["models"], { timeoutMs: ANTIGRAVITY_PROBE_TIMEOUT_MS }),
    runProbeCommand("agy", ["--version"], { timeoutMs: 4_000 })
  ]);
  const version = parseVersionText(verRes.stdout || verRes.stderr);
  const modelOptions = modelsRes.code === 0 ? parseAgyModelsText(modelsRes.stdout) : [];
  const defaultModel = defaultModelForProvider(AI_ENGINES.ANTIGRAVITY, modelOptions);
  const defaultEffort = defaultEffortForProvider(AI_ENGINES.ANTIGRAVITY, modelOptions, defaultModel);

  if (modelOptions.length > 0) {
    return {
      engine: AI_ENGINES.ANTIGRAVITY,
      label,
      short,
      installed: true,
      available: true,
      status: "ready",
      authStatus: "authenticated",
      authLabel: "Google account",
      version,
      message: "",
      checkedAt,
      defaultModel,
      defaultEffort,
      modelOptions
    };
  }

  const combinedErr = `${modelsRes.stderr}\n${modelsRes.stdout}`.trim();
  if (/not authenticated|unauthenticated|sign in|login|auth|401|403|unauthorized/i.test(combinedErr)) {
    return {
      engine: AI_ENGINES.ANTIGRAVITY,
      label,
      short,
      installed: true,
      available: false,
      status: "error",
      authStatus: "unauthenticated",
      authLabel: "",
      version,
      message: "Antigravity is not authenticated. Run `agy auth login` or sign in with Google and try again.",
      checkedAt,
      defaultModel,
      defaultEffort,
      modelOptions: []
    };
  }

  return {
    engine: AI_ENGINES.ANTIGRAVITY,
    label,
    short,
    installed: true,
    available: false,
    status: modelsRes.timedOut ? "warning" : "error",
    authStatus: "unknown",
    authLabel: "",
    version,
    message: modelsRes.timedOut
      ? "Timed out while checking Antigravity models."
      : (combinedErr.split("\n")[0]?.slice(0, 180) || "Antigravity could not load models. Sign in with Google and try again."),
    checkedAt,
    transientFailure: Boolean(modelsRes.timedOut),
    defaultModel,
    defaultEffort,
    modelOptions: []
  };
}

function readOpencodeAuthCount() {
  try {
    const authPath = path.join(os.homedir(), ".local", "share", "opencode", "auth.json");
    if (!fs.existsSync(authPath)) return 0;
    const raw = JSON.parse(fs.readFileSync(authPath, "utf8"));
    if (!raw || typeof raw !== "object") return 0;
    return Object.keys(raw).filter((k) => raw[k] && typeof raw[k] === "object").length;
  } catch {
    return 0;
  }
}

function hasOpencodeConfiguredProvider() {
  if (readOpencodeAuthCount() > 0) return true;
  const configCandidates = [
    path.join(os.homedir(), ".config", "opencode", "opencode.json"),
    path.join(os.homedir(), ".config", "opencode", "config.json")
  ];
  for (const file of configCandidates) {
    try {
      if (!fs.existsSync(file)) continue;
      const cfg = JSON.parse(fs.readFileSync(file, "utf8"));
      if (cfg?.provider && typeof cfg.provider === "object" && Object.keys(cfg.provider).length > 0) {
        return true;
      }
    } catch {}
  }
  const env = probeEnv();
  return Boolean(
    env.OPENROUTER_API_KEY?.trim() ||
    env.OPENAI_API_KEY?.trim() ||
    env.ANTHROPIC_API_KEY?.trim() ||
    env.GEMINI_API_KEY?.trim() ||
    env.OPENCODE_API_KEY?.trim()
  );
}

export async function probeOpencodeProvider(installed) {
  const meta = agentById(AI_ENGINES.OPENCODE);
  const label = meta?.label || "OpenCode";
  const short = meta?.short || "OpenCode";
  const checkedAt = Date.now();

  if (!installed) {
    return {
      engine: AI_ENGINES.OPENCODE,
      label,
      short,
      installed: false,
      available: false,
      status: "error",
      authStatus: "unknown",
      authLabel: "",
      version: null,
      message: "OpenCode CLI (`opencode`) was not found on PATH.",
      checkedAt,
      defaultModel: "",
      defaultEffort: "",
      modelOptions: []
    };
  }

  const [verRes, modelsRes] = await Promise.all([
    runProbeCommand("opencode", ["--version"], { timeoutMs: 4_000 }),
    hasOpencodeConfiguredProvider()
      ? runProbeCommand("opencode", ["models", "--verbose"], { timeoutMs: 5_000 })
      : Promise.resolve({ code: 1, stdout: "", stderr: "", timedOut: false })
  ]);
  const version = parseVersionText(verRes.stdout || verRes.stderr);

  if (!hasOpencodeConfiguredProvider()) {
    return {
      engine: AI_ENGINES.OPENCODE,
      label,
      short,
      installed: true,
      available: false,
      status: "error",
      authStatus: "unauthenticated",
      authLabel: "",
      version,
      message: "OpenCode is not authenticated. Run `opencode auth login` and try again.",
      checkedAt,
      defaultModel: "",
      defaultEffort: "",
      modelOptions: []
    };
  }

  const modelOptions = modelsRes.code === 0 ? parseOpencodeVerboseModels(modelsRes.stdout) : [];
  const defaultModel = defaultModelForProvider(AI_ENGINES.OPENCODE, modelOptions);
  const defaultEffort = defaultEffortForProvider(AI_ENGINES.OPENCODE, modelOptions, defaultModel);

  if (modelOptions.length > 0) {
    return {
      engine: AI_ENGINES.OPENCODE,
      label,
      short,
      installed: true,
      available: true,
      status: "ready",
      authStatus: "authenticated",
      authLabel: "OpenCode",
      version,
      message: "",
      checkedAt,
      defaultModel,
      defaultEffort,
      modelOptions
    };
  }

  return {
    engine: AI_ENGINES.OPENCODE,
    label,
    short,
    installed: true,
    available: false,
    status: "error",
    authStatus: "unauthenticated",
    authLabel: "",
    version,
    message: "OpenCode has no available models. Run `opencode auth login` and try again.",
    checkedAt,
    defaultModel,
    defaultEffort,
    modelOptions: []
  };
}

export async function probeGenericProvider(engine, installed) {
  const meta = agentById(engine);
  const label = meta?.label || engine;
  const short = meta?.short || label;
  const cmd = meta?.cmd || engine;
  const checkedAt = Date.now();

  if (!installed) {
    return {
      engine,
      label,
      short,
      installed: false,
      available: false,
      status: "error",
      authStatus: "unknown",
      authLabel: "",
      version: null,
      message: `${label} CLI (\`${cmd}\`) was not found on PATH.`,
      checkedAt,
      defaultModel: "",
      defaultEffort: "",
      modelOptions: []
    };
  }

  const modelOptions = await listModelOptionsForAsync(engine).catch(() => []);
  const defaultModel = defaultModelForProvider(engine, modelOptions);
  const defaultEffort = defaultEffortForProvider(engine, modelOptions, defaultModel);

  if (modelOptions.length > 0) {
    return {
      engine,
      label,
      short,
      installed: true,
      available: true,
      status: "ready",
      authStatus: "authenticated",
      authLabel: label,
      version: null,
      message: "",
      checkedAt,
      defaultModel,
      defaultEffort,
      modelOptions
    };
  }

  const loginHint = engine === AI_ENGINES.OPENCODE
    ? "OpenCode has no authenticated providers. Run `opencode auth login` and try again."
    : `${label} is installed but has no authenticated models. Sign in via \`${cmd}\` and try again.`;
  return {
    engine,
    label,
    short,
    installed: true,
    available: false,
    status: "error",
    authStatus: "unauthenticated",
    authLabel: "",
    version: null,
    message: loginHint,
    checkedAt,
    defaultModel,
    defaultEffort,
    modelOptions: []
  };
}

async function probeEngine(engine, installed) {
  if (engine === AI_ENGINES.CLAUDE) return probeClaudeProvider(installed);
  if (engine === AI_ENGINES.CODEX) return probeCodexProvider(installed);
  if (engine === AI_ENGINES.ANTIGRAVITY) return probeAntigravityProvider(installed);
  if (engine === AI_ENGINES.OPENCODE) return probeOpencodeProvider(installed);
  return probeGenericProvider(engine, installed);
}

// ── In-memory + Atomic Disk Registry ────────────────────────────────────────

const snapshots = new Map();
const inFlightByEngine = new Map();
const changeListeners = new Set();
let diskHydrated = false;
let monitorStarted = false;
let periodicTimer = null;
let recheckTimers = new Map();
let watchers = [];
let watchDebounceTimer = null;
let customProber = null;

/** Test seam: replace engine prober cleanly without touching real host CLIs. */
export function setProviderHealthProber(fn) {
  customProber = typeof fn === "function" ? fn : null;
}

export function resetProviderHealthForTests() {
  snapshots.clear();
  inFlightByEngine.clear();
  for (const t of recheckTimers.values()) clearTimeout(t);
  recheckTimers.clear();
  diskHydrated = false;
  customProber = null;
  try {
    const file = cacheFilePath();
    if (fs.existsSync(file)) fs.unlinkSync(file);
  } catch {}
}

export function onProviderHealthChange(listener) {
  changeListeners.add(listener);
  return () => changeListeners.delete(listener);
}

function stripInternal(entry) {
  if (!entry) return null;
  const { transientFailure: _tf, ...clean } = entry;
  return clean;
}

function snapshotsSignature(list) {
  return JSON.stringify(
    list.map((p) => ({
      engine: p.engine,
      installed: p.installed,
      available: p.available,
      status: p.status,
      authStatus: p.authStatus,
      message: p.message,
      defaultModel: p.defaultModel,
      modelCount: p.modelOptions?.length || 0,
      modelIds: (p.modelOptions || []).slice(0, 8).map((m) => m.id)
    }))
  );
}

function notifyListeners() {
  if (changeListeners.size === 0) return;
  const list = getCachedProviders();
  for (const fn of changeListeners) {
    try { fn(list); } catch {}
  }
}

function hydrateFromDiskOnce() {
  if (diskHydrated) return;
  diskHydrated = true;
  try {
    const parsed = JSON.parse(fs.readFileSync(cacheFilePath(), "utf8"));
    if (!parsed || !Array.isArray(parsed.providers)) return;
    for (const row of parsed.providers) {
      const eng = normalizeEngineId(row?.engine);
      if (!eng || !PROVIDER_ENGINE_SET.has(eng)) continue;
      if (!snapshots.has(eng)) {
        const rawOptions = Array.isArray(row.modelOptions) ? row.modelOptions : [];
        const modelOptions = eng === AI_ENGINES.ANTIGRAVITY ? groupAntigravityModelOptions(rawOptions) : rawOptions;
        let defModel = row.defaultModel || "";
        let defEffort = row.defaultEffort || "";
        if (eng === AI_ENGINES.ANTIGRAVITY) {
          const norm = normalizeAntigravityModelAndEffort(defModel, defEffort);
          defModel = norm.model || modelOptions[0]?.id || "";
          defEffort = norm.effort || modelOptions.find((m) => m.id === defModel)?.defaultEffort || "";
        }
        snapshots.set(eng, {
          engine: eng,
          label: row.label || agentById(eng)?.label || eng,
          short: row.short || agentById(eng)?.short || eng,
          installed: Boolean(row.installed),
          available: Boolean(row.available),
          status: row.status || (row.available ? "ready" : "warning"),
          authStatus: row.authStatus || "unknown",
          authLabel: row.authLabel || "",
          version: row.version || null,
          message: row.message || "",
          checkedAt: Number(row.checkedAt) || 0,
          defaultModel: defModel,
          defaultEffort: defEffort,
          modelOptions
        });
      }
    }
  } catch {}
}

function persistToDisk() {
  try {
    const list = getCachedProviders();
    writeJsonAtomic(cacheFilePath(), {
      version: 2,
      updatedAt: Date.now(),
      providers: list
    });
  } catch {}
}

function scheduleTransientRecheck(engine) {
  if (recheckTimers.has(engine)) return;
  const timer = setTimeout(() => {
    recheckTimers.delete(engine);
    refreshProviderHealth({ engines: [engine], force: true }).catch(() => {});
  }, TRANSIENT_RECHECK_MS);
  timer.unref?.();
  recheckTimers.set(engine, timer);
}

function mergeWithPrevious(previous, next) {
  // T3 Code transient-failure guard: if a previously-ready provider merely timed out
  // (NOT explicitly unauthenticated or uninstalled), preserve its usable models and schedule a 30s recheck.
  if (
    previous &&
    previous.available &&
    previous.status === "ready" &&
    next.transientFailure &&
    next.installed &&
    next.authStatus !== "unauthenticated"
  ) {
    scheduleTransientRecheck(next.engine);
    return {
      ...previous,
      checkedAt: next.checkedAt,
      modelsRetained: true
    };
  }
  return stripInternal(next);
}

export function getCachedProviders({ includeEngines = null, activeEngine = null } = {}) {
  hydrateFromDiskOnce();
  const installedIds = new Set((detectAgentClis() || []).map((c) => normalizeEngineId(c.id)).filter(Boolean));
  const requested = Array.isArray(includeEngines) && includeEngines.length > 0
    ? new Set(includeEngines.map(normalizeEngineId).filter((e) => e && PROVIDER_ENGINE_SET.has(e)))
    : null;
  const normActive = normalizeEngineId(activeEngine);

  const out = [];
  for (const eng of PROVIDER_ENGINE_ORDER) {
    if (requested && !requested.has(eng) && eng !== normActive) continue;
    const cached = snapshots.get(eng);
    const isInstalled = installedIds.has(eng);
    if (!requested && !isInstalled && eng !== normActive && !cached?.installed) continue;
    if (cached) {
      out.push(stripInternal(cached));
    } else if (isInstalled || eng === normActive) {
      const meta = agentById(eng);
      out.push({
        engine: eng,
        label: meta?.label || eng,
        short: meta?.short || meta?.label || eng,
        installed: isInstalled,
        available: isInstalled,
        status: isInstalled ? "warning" : "error",
        authStatus: "unknown",
        authLabel: "",
        version: null,
        message: isInstalled ? `Checking ${meta?.label || eng} availability…` : `${meta?.label || eng} CLI was not found on PATH.`,
        checkedAt: 0,
        defaultModel: defaultModelForProvider(eng, []),
        defaultEffort: defaultEffortForProvider(eng, [], ""),
        modelOptions: []
      });
    }
  }
  return out;
}

export function getProviderHealth(engine) {
  hydrateFromDiskOnce();
  const norm = normalizeEngineId(engine);
  if (!norm) return null;
  return stripInternal(snapshots.get(norm) || null);
}

/**
 * Fast availability gate for switch/prompt:
 * - Returns `{ available: true }` if ready or not yet probed (optimistic until proven unavailable).
 * - Returns `{ available: false, message }` when probed as unavailable/unauthenticated/not installed.
 */
export function checkProviderAvailabilitySync(engine) {
  hydrateFromDiskOnce();
  const norm = normalizeEngineId(engine);
  if (!norm || !PROVIDER_ENGINE_SET.has(norm)) {
    return { available: false, status: "error", authStatus: "unknown", message: `Unsupported provider engine: ${engine || "(empty)"}` };
  }
  const snap = snapshots.get(norm);
  if (!snap) {
    return { available: true, status: "warning", authStatus: "unknown", message: "" };
  }
  if (!snap.available && (snap.status === "error" || snap.authStatus === "unauthenticated" || !snap.installed)) {
    return {
      available: false,
      status: snap.status,
      authStatus: snap.authStatus,
      message: snap.message || `${snap.label || norm} is currently unavailable.`
    };
  }
  return {
    available: true,
    status: snap.status,
    authStatus: snap.authStatus,
    message: snap.message || ""
  };
}

/**
 * Refresh provider health & model catalogs asynchronously (coalesced per engine).
 */
export async function refreshProviderHealth({
  engines = null,
  force = false,
  timeoutMs = 10_000,
  activeEngine = null
} = {}) {
  hydrateFromDiskOnce();
  const installedClis = detectAgentClis(force) || [];
  const installedIds = new Set(installedClis.map((c) => normalizeEngineId(c.id)).filter(Boolean));
  const normActive = normalizeEngineId(activeEngine);

  const requestedList = Array.isArray(engines) && engines.length > 0
    ? engines.map(normalizeEngineId).filter((e) => e && PROVIDER_ENGINE_SET.has(e))
    : PROVIDER_ENGINE_ORDER.filter((eng) => installedIds.has(eng) || eng === normActive);

  if (requestedList.length === 0) {
    requestedList.push(AI_ENGINES.CLAUDE);
  }

  const now = Date.now();
  const beforeSig = snapshotsSignature(getCachedProviders());

  const tasks = requestedList.map((eng) => {
    const existing = snapshots.get(eng);
    if (!force && existing && existing.checkedAt > 0 && (now - existing.checkedAt) < CACHE_FRESH_TTL_MS) {
      return Promise.resolve(existing);
    }
    if (inFlightByEngine.has(eng)) {
      return inFlightByEngine.get(eng);
    }
    const isInstalled = installedIds.has(eng);
    const run = (async () => {
      try {
        const probed = customProber
          ? await customProber(eng, isInstalled)
          : await probeEngine(eng, isInstalled);
        if (probed) {
          const merged = mergeWithPrevious(snapshots.get(eng), probed);
          snapshots.set(eng, merged);
          return merged;
        }
        return snapshots.get(eng) || null;
      } catch (err) {
        logger.debug(`[provider-health] probe failed for ${eng}: ${err.message}`);
        return snapshots.get(eng) || null;
      } finally {
        inFlightByEngine.delete(eng);
      }
    })();
    inFlightByEngine.set(eng, run);
    return run;
  });

  const budget = Math.max(500, Math.min(Number(timeoutMs) || 10_000, 15_000));
  let timer;
  const deadline = new Promise((resolve) => {
    timer = setTimeout(resolve, budget);
    timer.unref?.();
  });
  try {
    await Promise.race([Promise.allSettled(tasks), deadline]);
  } finally {
    clearTimeout(timer);
  }

  const afterList = getCachedProviders();
  const afterSig = snapshotsSignature(afterList);
  if (afterSig !== beforeSig) {
    persistToDisk();
    notifyListeners();
  }
  return getCachedProviders({ includeEngines: engines, activeEngine });
}

/**
 * Called immediately when a live turn fails with an authentication error so every
 * connected client sees the provider switch to unavailable in real time.
 */
export function reportProviderRuntimeAuthFailure(engine, errorMessage = "") {
  const norm = normalizeEngineId(engine);
  if (!norm || !PROVIDER_ENGINE_SET.has(norm)) return;
  const prev = snapshots.get(norm);
  const meta = agentById(norm);
  const label = prev?.label || meta?.label || norm;
  const defaultMsg = norm === AI_ENGINES.CLAUDE
    ? "Claude Code is not authenticated. Run `claude auth login` and try again."
    : norm === AI_ENGINES.CODEX
      ? "Codex CLI is not authenticated. Run `codex login` and try again."
      : `${label} authentication failed. Please sign in and try again.`;
  snapshots.set(norm, {
    ...(prev || {
      engine: norm,
      label,
      short: meta?.short || label,
      installed: true,
      version: null,
      defaultModel: "",
      defaultEffort: "",
      modelOptions: []
    }),
    available: false,
    status: "error",
    authStatus: "unauthenticated",
    authLabel: "",
    message: errorMessage || defaultMsg,
    checkedAt: Date.now()
  });
  persistToDisk();
  notifyListeners();
  // Confirm asynchronously in background.
  refreshProviderHealth({ engines: [norm], force: true }).catch(() => {});
}

export function startProviderHealthMonitor() {
  if (monitorStarted) return;
  if (process.env.VIBE9_DISABLE_PROVIDER_PROBES === "1") return;
  monitorStarted = true;
  hydrateFromDiskOnce();

  // Warm background probe shortly after server start (never blocks boot).
  const bootTimer = setTimeout(() => {
    refreshProviderHealth({ force: true, timeoutMs: 12_000 }).catch(() => {});
  }, 600);
  bootTimer.unref?.();

  periodicTimer = setInterval(() => {
    refreshProviderHealth({ force: true, timeoutMs: 12_000 }).catch(() => {});
  }, PERIODIC_REFRESH_MS);
  periodicTimer.unref?.();

  // Lightweight debounced fs.watch on local provider config/auth dirs so running
  // `claude auth login` or `codex login` flips availability in real time (~1s).
  const home = os.homedir();
  const watchSpecs = [
    { dir: path.join(home, ".claude"), engine: AI_ENGINES.CLAUDE },
    { dir: process.env.CODEX_HOME?.trim() || path.join(home, ".codex"), engine: AI_ENGINES.CODEX },
    { dir: process.env.ANTIGRAVITY_HOME?.trim() || path.join(home, ".gemini", "antigravity-cli"), engine: AI_ENGINES.ANTIGRAVITY },
    { dir: path.join(home, ".local", "state", "opencode"), engine: AI_ENGINES.OPENCODE },
    { dir: path.join(home, ".local", "share", "opencode"), engine: AI_ENGINES.OPENCODE },
    { dir: path.join(home, ".config", "opencode"), engine: AI_ENGINES.OPENCODE }
  ];
  const pendingEngines = new Set();
  const triggerWatchedRefresh = (engine) => {
    pendingEngines.add(engine);
    if (watchDebounceTimer) clearTimeout(watchDebounceTimer);
    watchDebounceTimer = setTimeout(() => {
      watchDebounceTimer = null;
      const targets = [...pendingEngines];
      pendingEngines.clear();
      refreshProviderHealth({ engines: targets, force: true, timeoutMs: 10_000 }).catch(() => {});
    }, WATCH_DEBOUNCE_MS);
    watchDebounceTimer.unref?.();
  };

  for (const { dir, engine } of watchSpecs) {
    try {
      if (!fs.existsSync(dir)) continue;
      const w = fs.watch(dir, { persistent: false }, (_eventType, filename) => {
        const f = String(filename || "").toLowerCase();
        if (!f) return;
        // Ignore high-churn session transcript/log files; react only to auth/config/model files.
        if (f.endsWith(".jsonl") || f.endsWith(".log") || f.endsWith(".tmp") || f.endsWith(".lock") || f.includes("sqlite")) return;
        if (
          f.includes("auth") ||
          f.includes("cred") ||
          f.includes("settings") ||
          f.includes("config") ||
          f.includes("model") ||
          f.includes("token") ||
          f.includes("account")
        ) {
          triggerWatchedRefresh(engine);
        }
      });
      w.on("error", () => {});
      watchers.push(w);
    } catch {}
  }
}

export function stopProviderHealthMonitor() {
  if (periodicTimer) { clearInterval(periodicTimer); periodicTimer = null; }
  if (watchDebounceTimer) { clearTimeout(watchDebounceTimer); watchDebounceTimer = null; }
  for (const t of recheckTimers.values()) clearTimeout(t);
  recheckTimers.clear();
  for (const w of watchers) { try { w.close(); } catch {} }
  watchers = [];
  monitorStarted = false;
}
