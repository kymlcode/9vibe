// Renders a session's authoritative on-disk conversation transcript into a crisp,
// readable ANSI-formatted scrollback preamble for TUI terminals whose PTY buffer lacks
// prior conversation turns (bare shell before resume, newly resumed `agy`/`claude`/`codex`,
// or after a daemon respawn).

const DEFAULT_MAX_BYTES = 192 * 1024;
const MAX_ASSISTANT_CHARS = 6000;
const MAX_USER_CHARS = 3000;
const MAX_THINKING_CHARS = 240;
const MAX_TOOL_SUMMARY_CHARS = 140;
const MAX_ERROR_CHARS = 600;

const AGENT_LABELS = Object.freeze({
  claude: "Claude Code",
  codex: "Codex",
  antigravity: "Antigravity",
  opencode: "OpenCode",
  cursor: "Cursor",
  grok: "Grok",
  kimi: "Kimi",
  omp: "OMP",
  pi: "Pi",
  devin: "Devin",
  hermes: "Hermes"
});

const RESET = "\x1b[0m";
const BOLD = "\x1b[1m";
const DIM = "\x1b[2m";
const ITALIC = "\x1b[3m";
const RED = "\x1b[31m";
const GREEN = "\x1b[32m";
const CYAN = "\x1b[36m";
const BOLD_CYAN = "\x1b[1;36m";

function stripAnsiLight(raw) {
  if (!raw) return "";
  return String(raw)
    .replace(/\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)/g, "")
    .replace(/\x1b[P_^][\s\S]*?\x1b\\/g, "")
    .replace(/\x1b\[[0-?]*[ -/]*[@-~]/g, "")
    .replace(/\x1b[@-Z\\-_]/g, "")
    .replace(/\r/g, "");
}

function normalizeForMatch(text) {
  return String(text || "").replace(/\s+/g, " ").trim().toLowerCase();
}

function escapeTerminalControl(text) {
  // Neutralize any embedded ESC/C0 bytes from untrusted transcript text so they cannot inject control sequences.
  return String(text || "")
    .replace(/\r\n/g, "\n")
    .replace(/\r/g, "\n")
    .replace(/[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]/g, "");
}

function toCrLf(text) {
  return escapeTerminalControl(text).replace(/\n/g, "\r\n");
}

function collapseOneLine(text, maxChars) {
  const flat = escapeTerminalControl(text).replace(/\s+/g, " ").trim();
  if (!flat) return "";
  return flat.length > maxChars ? `${flat.slice(0, maxChars - 1)}…` : flat;
}

function truncateMultiline(text, maxChars) {
  const clean = escapeTerminalControl(text).trim();
  if (clean.length <= maxChars) return clean;
  return `${clean.slice(0, maxChars).trimEnd()}\n… (${clean.length - maxChars} chars omitted — switch to Conversation view for full text)`;
}

function formatSingleItem(item) {
  if (!item || !item.role) return "";
  switch (item.role) {
    case "user": {
      const text = truncateMultiline(item.text || "", MAX_USER_CHARS);
      if (!text) return "";
      const lines = text.split("\n");
      const first = `${BOLD_CYAN}❯${RESET} ${BOLD}${lines[0]}${RESET}`;
      const rest = lines.slice(1).map((l) => `  ${BOLD}${l}${RESET}`);
      return `\r\n${[first, ...rest].join("\r\n")}\r\n`;
    }
    case "thinking": {
      const preview = collapseOneLine(item.text || "", MAX_THINKING_CHARS);
      if (!preview) return "";
      return `${DIM}${ITALIC}  ○ ${preview}${RESET}\r\n`;
    }
    case "tool": {
      const title = collapseOneLine(item.title || "Tool", 48);
      const summary = collapseOneLine(item.text || "", MAX_TOOL_SUMMARY_CHARS);
      const isErr = item.status === "error";
      const bullet = isErr ? `${RED}✗${RESET}` : `${GREEN}●${RESET}`;
      let line = `  ${bullet} ${BOLD}${title}${RESET}${summary ? ` ${DIM}${summary}${RESET}` : ""}\r\n`;
      if (isErr && item.detail) {
        const errSnippet = collapseOneLine(item.detail, 180);
        if (errSnippet) line += `    ${RED}${errSnippet}${RESET}\r\n`;
      }
      return line;
    }
    case "assistant": {
      const text = truncateMultiline(item.text || "", MAX_ASSISTANT_CHARS);
      if (!text) return "";
      return `\r\n${toCrLf(text)}\r\n`;
    }
    case "terminal": {
      const text = truncateMultiline(item.text || "", MAX_ERROR_CHARS);
      if (!text) return "";
      const label = item.title ? `${collapseOneLine(item.title, 32)}: ` : "";
      const color = (item.title || "").toLowerCase() === "error" ? RED : DIM;
      return `  ${color}⚠ ${label}${toCrLf(text)}${RESET}\r\n`;
    }
    default:
      return "";
  }
}

/**
 * Checks whether the current PTY scrollback buffer already contains the conversation's
 * historical turns. Returns `false` when the PTY sits at a bare shell, was freshly resumed
 * by a CLI that doesn't print history (`agy --conversation`, `claude --resume`), or only
 * holds recent redraws/banners without the conversation's user turns.
 */
export function ptyBufferHasConversationHistory(rawPtyBuffer, items) {
  if (!Array.isArray(items) || items.length === 0) return true;
  const rawStr = Buffer.isBuffer(rawPtyBuffer) ? rawPtyBuffer.toString("utf8") : String(rawPtyBuffer || "");
  if (!rawStr) return false;
  const plain = normalizeForMatch(stripAnsiLight(rawStr));
  // Bare shell prompts or tiny banners never contain conversation history.
  if (plain.length < 1200) return false;

  const userAnchors = items
    .filter((it) => it?.role === "user")
    .map((it) => normalizeForMatch(it.text))
    .filter((t) => t.length >= 6);
  const anchors = userAnchors.length > 0
    ? userAnchors
    : items
        .filter((it) => it?.role === "assistant")
        .map((it) => normalizeForMatch(it.text))
        .filter((t) => t.length >= 12);

  if (anchors.length === 0) return true;

  const probeMatches = (text) => {
    // Check a concise prefix snippet (up to 24 chars) so terminal line-wrapping doesn't break matching.
    const snippet = text.slice(0, Math.min(24, text.length)).trim();
    if (snippet.length < 6) return false;
    return plain.includes(snippet);
  };

  const first = anchors[0];
  const last = anchors[anchors.length - 1];
  if (anchors.length === 1) return probeMatches(first);
  // Require at least the latest turn AND either the first or a middle turn so a PTY holding
  // only a fresh banner or 1 recent resumed turn still gets the full historical preamble.
  const hasLast = probeMatches(last);
  const hasFirst = probeMatches(first);
  if (hasLast && hasFirst) return true;
  if (anchors.length >= 3) {
    const mid = anchors[Math.floor(anchors.length / 2)];
    if (hasLast && probeMatches(mid)) return true;
  }
  return false;
}

/**
 * Renders structured transcript items into a clean, bounded ANSI scrollback block
 * terminated cleanly with SGR reset + separator so live PTY output starts cleanly below it.
 */
export function renderTranscriptForTerminal(items, {
  agent = "",
  title = "",
  totalCount = null,
  maxBytes = DEFAULT_MAX_BYTES
} = {}) {
  if (!Array.isArray(items) || items.length === 0) return "";
  const budget = Math.max(4096, maxBytes);
  const footer = `\r\n${DIM}── Live Terminal ──${RESET}\r\n`;
  const footerBytes = Buffer.byteLength(footer, "utf8");

  const blocks = [];
  let usedBytes = footerBytes + 256; // reserve room for header
  let includedCount = 0;

  // Walk backwards from the latest item so the most recent turns are always preserved first.
  for (let i = items.length - 1; i >= 0; i--) {
    const rendered = formatSingleItem(items[i]);
    if (!rendered) continue;
    const sz = Buffer.byteLength(rendered, "utf8");
    if (blocks.length > 0 && usedBytes + sz > budget) break;
    blocks.push({ index: i, role: items[i].role, text: rendered, bytes: sz });
    usedBytes += sz;
    includedCount++;
  }
  if (blocks.length === 0) return "";
  blocks.reverse();

  // If truncated, snap forward to the first `user` turn in the kept slice so the preamble
  // opens cleanly on a user prompt rather than mid-tool-output (unless no user turn fits).
  const firstIdx = blocks[0].index;
  if (firstIdx > 0) {
    const firstUserPos = blocks.findIndex((b) => b.role === "user");
    if (firstUserPos > 0 && firstUserPos < blocks.length - 1) {
      blocks.splice(0, firstUserPos);
      includedCount = blocks.length;
    }
  }

  const total = Number.isInteger(totalCount) && totalCount >= items.length ? totalCount : items.length;
  const agentLabel = AGENT_LABELS[String(agent || "").toLowerCase()] || (agent ? String(agent) : "Agent");
  const cleanTitle = collapseOneLine(title || "", 60);
  const omitted = blocks[0].index > 0 || total > items.length;
  const userTurnsTotal = items.filter((it) => it?.role === "user").length;
  const userTurnsShown = blocks.filter((b) => b.role === "user").length;
  const metaParts = [agentLabel];
  if (cleanTitle && cleanTitle.toLowerCase() !== agentLabel.toLowerCase()) metaParts.push(cleanTitle);
  if (omitted && userTurnsTotal > userTurnsShown && userTurnsShown > 0) {
    metaParts.push(`latest ${userTurnsShown}/${userTurnsTotal} turns`);
  } else if (userTurnsTotal > 0) {
    metaParts.push(`${userTurnsTotal} ${userTurnsTotal === 1 ? "turn" : "turns"}`);
  }

  const header = `${DIM}── Conversation History (${metaParts.join(" · ")}) ──${RESET}\r\n`;
  return header + blocks.map((b) => b.text).join("") + footer;
}
