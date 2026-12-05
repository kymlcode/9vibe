// PTY shell environment + buffer/session persistence helpers
import os from "os";
import fs from "fs";
import path from "path";
import { conversationMetadata, getSessionAgent } from "./statusManager.js";
import { engineFromAgent } from "./conversationModes.js";
import { getSessionAgentsUsed } from "../ai/providerHandoff.js";
import { PATHS } from "../../lib/constants.js";
// Definition lives in constants.js — the daemon needs it without this module's
// agent-side deps. Imported rather than bare-re-exported: the mkdir below needs the
// binding in scope, and `export ... from` creates none.
import { UPLOAD_DIR, stripHostEnv } from "./constants.js";

export { UPLOAD_DIR };

const BUFFER_DIR = PATHS.BUFFERS;
const SESSION_METADATA_FILE = path.join(PATHS.STATE, "sessions.json");
const GROUPS_FILE = path.join(PATHS.STATE, "terminalGroups.json");
const WORKSPACES_FILE = path.join(PATHS.STATE, "terminalWorkspaces.json");
const NOTES_DIR = path.join(PATHS.STATE, "notes");

// Ensure upload dir exists on import
if (!fs.existsSync(UPLOAD_DIR)) fs.mkdirSync(UPLOAD_DIR, { recursive: true });

// ============================================
// Shell environment
// ============================================

export function getDefaultShell() {
  if (process.platform === "win32") return process.env.COMSPEC || "powershell.exe";
  return process.env.SHELL || "/bin/zsh";
}

export function getDefaultCwd(isCodespaces) {
  return isCodespaces ? "/workspaces" : os.homedir();
}

export function buildShellEnv() {
  const home = os.homedir();
  const user = os.userInfo().username;
  const shell = getDefaultShell();
  const env = stripHostEnv({ ...process.env });

  Object.assign(env, {
    HOME: home,
    USER: user,
    LOGNAME: user,
    SHELL: shell,
    TERM: "xterm-256color",
    COLORTERM: "truecolor",
    CLICOLOR: "1",
    LANG: "en_US.UTF-8",
    LC_ALL: "en_US.UTF-8",
    LC_CTYPE: "en_US.UTF-8",
    PWD: home,
    OLDPWD: home,
    TMPDIR: env.TMPDIR || (process.platform === "win32" ? env.TEMP || env.TMP : "/tmp"),
    __CF_USER_TEXT_ENCODING: env.__CF_USER_TEXT_ENCODING,
    XPC_FLAGS: env.XPC_FLAGS,
    XPC_SERVICE_NAME: env.XPC_SERVICE_NAME,
    SSH_AUTH_SOCK: env.SSH_AUTH_SOCK,
    TERM_PROGRAM: "9Vibe",
    TERM_PROGRAM_VERSION: "1.0.0",
    ITERM_SESSION_ID: `9vibe-${Date.now()}`,
    SHLVL: "1"
  });

  // Inject shell integration to track working directory via OSC 7
  if (shell.includes("bash")) {
    const existingPrompt = env.PROMPT_COMMAND || "";
    env.PROMPT_COMMAND = `printf "\\e]7;file://%s\\a" "\${HOSTNAME}\${PWD}"${existingPrompt ? `; ${existingPrompt}` : ""}`;
  }

  return env;
}

// ============================================
// Buffer persistence (buffer mode only)
// ============================================

function ensureBufferDir() {
  if (!fs.existsSync(BUFFER_DIR)) fs.mkdirSync(BUFFER_DIR, { recursive: true });
}

export function saveSessionBuffer(sessionId, buffer, persistenceMode) {
  if (persistenceMode !== "buffer") return;
  ensureBufferDir();
  try {
    fs.writeFileSync(path.join(BUFFER_DIR, `${sessionId}.buf`), buffer.join(""), "utf8");
  } catch (error) {
    console.log(`⚠️  Failed to save buffer for ${sessionId}:`, error.message);
  }
}

export function loadSessionBuffer(sessionId, persistenceMode) {
  if (persistenceMode !== "buffer") return null;
  const filePath = path.join(BUFFER_DIR, `${sessionId}.buf`);
  try {
    if (fs.existsSync(filePath)) return fs.readFileSync(filePath, "utf8");
  } catch (error) {
    console.log(`⚠️  Failed to load buffer for ${sessionId}:`, error.message);
  }
  return null;
}

export function deleteSessionBuffer(sessionId) {
  const filePath = path.join(BUFFER_DIR, `${sessionId}.buf`);
  try {
    if (fs.existsSync(filePath)) fs.unlinkSync(filePath);
  } catch {
    // Ignore
  }
}

export function listSavedBufferSessions() {
  ensureBufferDir();
  try {
    return fs.readdirSync(BUFFER_DIR)
      .filter(f => f.endsWith(".buf"))
      .map(f => f.replace(".buf", ""));
  } catch {
    return [];
  }
}

// ============================================
// Session metadata persistence
// ============================================

// Write JSON atomically via temp file + rename so concurrent readers never observe a truncated file.
function writeJsonAtomic(filePath, value) {
  const dir = path.dirname(filePath);
  if (!fs.existsSync(dir)) fs.mkdirSync(dir, { recursive: true });
  const suffix = `${process.pid}.${Date.now()}.${Math.random().toString(36).slice(2, 8)}`;
  const tmpFile = `${filePath}.${suffix}.tmp`;
  try {
    fs.writeFileSync(tmpFile, JSON.stringify(value, null, 2), "utf8");
    fs.renameSync(tmpFile, filePath);
  } catch (err) {
    try { if (fs.existsSync(tmpFile)) fs.unlinkSync(tmpFile); } catch {}
    throw err;
  }
}

export function loadSessionMetadataResult() {
  if (!fs.existsSync(SESSION_METADATA_FILE)) {
    return { ok: true, exists: false, metadata: {} };
  }
  try {
    const parsed = JSON.parse(fs.readFileSync(SESSION_METADATA_FILE, "utf8"));
    if (parsed && typeof parsed === "object" && !Array.isArray(parsed)) {
      return { ok: true, exists: true, metadata: parsed };
    }
    return { ok: false, exists: true, metadata: {} };
  } catch (error) {
    console.log("⚠️  Failed to load session metadata:", error.message);
    return { ok: false, exists: true, metadata: {} };
  }
}

export function loadSessionMetadata() {
  return loadSessionMetadataResult().metadata;
}

// Serialize a single session to its metadata record. Exported for testing.
// Persist cols/rows (from client's last resize) so a respawned PTY after an agent
// restart inherits the real terminal size instead of falling back to 80×24.
export function buildSessionMetadata(session, sessionId) {
  // The agent CLI and conversation this terminal is running: the PTY survives
  // an agent restart, so the link to its chat has to survive with it.
  const conv = sessionId ? conversationMetadata(sessionId) : null;
  const finalAgent = session.agent || (sessionId ? getSessionAgent(sessionId) : null) || conv?.agent || null;
  const finalEngine = finalAgent ? (engineFromAgent(finalAgent) || finalAgent) : null;
  const convId = conv?.conversationId || session.conversationId || null;
  const convEngine = conv?.conversationId
    ? (engineFromAgent(conv.agent) || conv.agent || null)
    : (session.conversationEngine || finalEngine || null);
  const agentsUsed = getSessionAgentsUsed(sessionId, [
    session.agentsUsed,
    session.agent,
    sessionId ? getSessionAgent(sessionId) : null,
    conv?.agent
  ]);
  return {
    name: session.name,
    // Whether the name is still ours to change: an auto-named terminal follows
    // its conversation's title, a user-named one never does.
    autoNamed: session.autoNamed !== false,
    createdAt: session.createdAt,
    shellId: session.shellId,
    cwd: session.cwd,
    // Fixed workspace root, unlike cwd which follows the user's `cd`
    workspacePath: session.workspacePath ?? null,
    cols: session.lastCols ?? session.cols ?? null,
    rows: session.lastRows ?? session.rows ?? null,
    ...(conv || {}),
    ...(convId && !conv?.conversationId ? { conversationId: convId } : {}),
    ...(convId && convEngine && convEngine !== finalEngine ? { conversationEngine: convEngine } : {}),
    // Last, and the SURFACE outranks the engine the conversation runs on: the pane
    // picks chat vs terminal by this string, so a chat written back as its bare
    // engine (conversationMetadata's `agent`) reopens as an ordinary terminal.
    agent: finalAgent,
    ...(agentsUsed.length > 0 ? { agentsUsed } : {}),
    ...(session.companionOf ? { companionOf: session.companionOf } : {})
  };
}

// Write an already-built metadata object. Used by the group->workspace migration, which
// runs before the live session map exists.
export function saveSessionMetadataRaw(metadata) {
  try {
    writeJsonAtomic(SESSION_METADATA_FILE, metadata);
  } catch (error) {
    console.log("⚠️  Failed to save session metadata:", error.message);
  }
}

export function saveSessionMetadata(sessions) {
  try {
    const metadata = {};
    for (const [id, session] of sessions) {
      metadata[id] = buildSessionMetadata(session, id);
    }
    writeJsonAtomic(SESSION_METADATA_FILE, metadata);
  } catch (error) {
    console.log("⚠️  Failed to save session metadata:", error.message);
  }
}

// ============================================
// Terminal groups persistence (agent-managed)
// ============================================

// Returns { groups: [{id,name,createdAt}], sessionGroups: { sessionId: groupId }, sessionOrder: [sessionId] }
export function loadGroups() {
  try {
    if (fs.existsSync(GROUPS_FILE)) {
      const data = JSON.parse(fs.readFileSync(GROUPS_FILE, "utf8"));
      return { groups: data.groups || [], sessionGroups: data.sessionGroups || {}, sessionOrder: data.sessionOrder || [] };
    }
  } catch (error) {
    console.log("⚠️  Failed to load groups:", error.message);
  }
  return { groups: [], sessionGroups: {}, sessionOrder: [] };
}

export function saveGroups(groups, sessionGroups, sessionOrder = []) {
  try {
    const data = { groups: Array.from(groups.values()), sessionGroups, sessionOrder };
    writeJsonAtomic(GROUPS_FILE, data);
  } catch (error) {
    console.log("⚠️  Failed to save groups:", error.message);
  }
}

// ============================================
// Terminal workspaces persistence (replaces groups)
// ============================================

// Returns { workspaces: [{id,name,path,createdAt}], sessionWorkspaces: { sessionId: workspaceId }, sessionOrder: [] }
// null when the file is absent → caller runs the group migration instead.
export function loadWorkspaces() {
  try {
    if (!fs.existsSync(WORKSPACES_FILE)) return null;
    const data = JSON.parse(fs.readFileSync(WORKSPACES_FILE, "utf8"));
    return {
      workspaces: data.workspaces || [],
      sessionWorkspaces: data.sessionWorkspaces || {},
      sessionOrder: data.sessionOrder || []
    };
  } catch (error) {
    console.log("⚠️  Failed to load workspaces:", error.message);
    return null;
  }
}

export function saveWorkspaces(workspaces, sessionWorkspaces, sessionOrder = []) {
  try {
    const data = { workspaces: Array.from(workspaces.values()), sessionWorkspaces, sessionOrder };
    writeJsonAtomic(WORKSPACES_FILE, data);
  } catch (error) {
    console.log("⚠️  Failed to save workspaces:", error.message);
  }
}

const MAX_NOTE_BYTES = 64 * 1024;

// Per-session note (free-form text). Persisted to STATE/notes/<id>.json, survives restarts.
function notePath(sessionId) {
  return path.join(NOTES_DIR, `${sessionId}.json`);
}

export function loadSessionNote(sessionId) {
  if (!sessionId) return "";
  try {
    const file = notePath(sessionId);
    if (!fs.existsSync(file)) return "";
    const data = JSON.parse(fs.readFileSync(file, "utf8"));
    return typeof data.text === "string" ? data.text : "";
  } catch (error) {
    console.log("⚠️  Failed to load note:", error.message);
    return "";
  }
}

export function saveSessionNote(sessionId, text) {
  if (!sessionId) return false;
  try {
    const value = typeof text === "string" ? text : "";
    // Hard cap: reject oversized payload rather than truncate silently.
    if (Buffer.byteLength(value, "utf8") > MAX_NOTE_BYTES) return false;
    writeJsonAtomic(notePath(sessionId), { text: value });
    return true;
  } catch (error) {
    console.log("⚠️  Failed to save note:", error.message);
    return false;
  }
}

export function deleteSessionNote(sessionId) {
  if (!sessionId) return;
  try {
    const file = notePath(sessionId);
    if (fs.existsSync(file)) fs.unlinkSync(file);
  } catch (error) {
    console.log("⚠️  Failed to delete note:", error.message);
  }
}
