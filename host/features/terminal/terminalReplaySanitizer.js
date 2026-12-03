// Terminal replay sanitizer modeled on T3 Code (`terminal/Manager.ts`).
// Strips terminal query/reply escape sequences, erase-scrollback (`CSI 3 J`),
// and closes unterminated DEC 2026 synchronized-output frames so historical replays
// never freeze emulators (SwiftTerm / xterm.js), wipe scrollback, or echo garbage
// query replies (`XTVERSION`, `DA1/DA2`, `DSR`, `OSC 10/11/12`) into the live PTY.

const LONE_SHORT_RGB_SETTER =
  /^\d+;rgb:(?![\da-f]{4}\/[\da-f]{4}\/[\da-f]{4}$)[\da-f]{1,4}\/[\da-f]{1,4}\/[\da-f]{1,4}$/i;

function isCsiFinalByte(code) {
  return code >= 0x40 && code <= 0x7e;
}

function isCancel(code) {
  return code === 0x18 || code === 0x1a;
}

function shouldStripCsi(body, finalByte) {
  // Erase scrollback (`CSI 3 J`) inside historical redraws wipes the scrollback being rebuilt.
  if (finalByte === "J" && body === "3") return true;
  // Device Status Report (DSR) / Cursor Position Report (CPR) / Device Attributes (DA1/DA2).
  if (finalByte === "n") return true;
  if (finalByte === "R" && /^[0-9;?]*$/.test(body)) return true;
  if (finalByte === "c" && /^[>=0-9;?]*$/.test(body)) return true;
  // DECRQM / DECRPM queries (`$p`, `$y`).
  if ((finalByte === "p" || finalByte === "y") && /^[0-9;?]*\$$/.test(body)) return true;
  // XTVERSION query (`>q`). DECSCUSR (` q`) stays.
  if (finalByte === "q" && /^>[0-9;]*$/.test(body)) return true;
  // Kitty keyboard protocol query/reply (`?u`). Restore-cursor (bare `u`) stays.
  if (finalByte === "u" && body.startsWith("?")) return true;
  return false;
}

function shouldStripDcs(content) {
  // DECRQSS / XTGETTCAP query/reply traffic (`$q`, `$r`, `+q`, `+r`, `0$r`, `1$r`, etc.).
  return /^[01]?[$+][qr]/.test(content);
}

function isOscPaletteQuery(content) {
  if (!/^[\0-\x1f]*4/.test(content) || !content.includes("?")) return false;
  const [code, ...pairs] = content
    .replace(/[\0-\x1f]+/g, "")
    .split(";")
    .filter((f) => f !== "");
  return code === "4" && pairs.length > 1 && pairs.every((f, idx) => idx % 2 === 0 || f === "?");
}

function shouldStripOsc(content) {
  if (isOscPaletteQuery(content)) return true;
  return /^(10|11|12);(?:\?|rgb:)/.test(content) && !LONE_SHORT_RGB_SETTER.test(content);
}

/**
 * Sanitizes a UTF-8 terminal replay string:
 * - Strips terminal query CSI/DCS/OSC sequences so SwiftTerm/xterm never echo replies.
 * - Strips `ESC[3J` (erase scrollback) so historical scrollback survives redraw frames.
 * - Tracks DEC 2026 synchronized output (`?2026h` / `?2026l`) and closes unterminated blocks.
 */
export function sanitizeTerminalReplay(text) {
  if (!text || typeof text !== "string" || !text.includes("\x1b")) return text || "";
  const n = text.length;
  const out = [];
  let copyFrom = 0;
  let syncOpen = false;
  let i = 0;

  while (i < n) {
    if (text.charCodeAt(i) !== 0x1b) {
      i++;
      continue;
    }
    if (i + 1 >= n) break;
    const next = text.charCodeAt(i + 1);

    // CSI: ESC [
    if (next === 0x5b) {
      let j = i + 2;
      while (j < n) {
        const c = text.charCodeAt(j);
        if (isCsiFinalByte(c) || isCancel(c) || c === 0x1b) break;
        j++;
      }
      if (j < n && isCsiFinalByte(text.charCodeAt(j))) {
        const body = text.slice(i + 2, j);
        const finalByte = text[j];
        if (body === "?2026" && finalByte === "h") syncOpen = true;
        else if (body === "?2026" && finalByte === "l") syncOpen = false;
        if (shouldStripCsi(body, finalByte)) {
          if (i > copyFrom) out.push(text.slice(copyFrom, i));
          copyFrom = j + 1;
        }
        i = j + 1;
        continue;
      }
      i += 2;
      continue;
    }

    // OSC: ESC ] ... (BEL | ST)
    if (next === 0x5d) {
      let j = i + 2;
      let end = -1;
      while (j < n) {
        const c = text.charCodeAt(j);
        if (c === 0x07 || isCancel(c)) { end = j + 1; break; }
        if (c === 0x1b) {
          if (j + 1 < n && text.charCodeAt(j + 1) === 0x5c) { end = j + 2; break; }
          end = j;
          break;
        }
        j++;
      }
      if (end !== -1) {
        const rawEnd = text.charCodeAt(end - 1) === 0x07
          ? end - 1
          : (end >= i + 4 && text.charCodeAt(end - 2) === 0x1b && text.charCodeAt(end - 1) === 0x5c ? end - 2 : end);
        const content = text.slice(i + 2, rawEnd);
        if (shouldStripOsc(content)) {
          if (i > copyFrom) out.push(text.slice(copyFrom, i));
          copyFrom = end;
        }
        i = end;
        continue;
      }
      i += 2;
      continue;
    }

    // DCS: ESC P ... ST
    if (next === 0x50) {
      let j = i + 2;
      let end = -1;
      while (j < n) {
        const c = text.charCodeAt(j);
        if (isCancel(c)) { end = j + 1; break; }
        if (c === 0x1b) {
          if (j + 1 < n && text.charCodeAt(j + 1) === 0x5c) { end = j + 2; break; }
          end = j;
          break;
        }
        j++;
      }
      if (end !== -1) {
        const rawEnd = end >= i + 4 && text.charCodeAt(end - 2) === 0x1b && text.charCodeAt(end - 1) === 0x5c
          ? end - 2
          : end;
        const content = text.slice(i + 2, rawEnd);
        if (shouldStripDcs(content)) {
          if (i > copyFrom) out.push(text.slice(copyFrom, i));
          copyFrom = end;
        }
        i = end;
        continue;
      }
      i += 2;
      continue;
    }

    i += 2;
  }

  if (copyFrom === 0 && !syncOpen) return text;
  if (copyFrom < n) out.push(text.slice(copyFrom));
  if (syncOpen) out.push("\x1b[?2026l");
  return out.join("");
}

/** Buffer convenience wrapper for binary PTY replay streams. */
export function sanitizeTerminalReplayBuffer(buf) {
  if (!buf || !buf.length) return buf;
  if (!buf.includes(0x1b)) return buf;
  const input = buf.toString("utf8");
  const cleaned = sanitizeTerminalReplay(input);
  return cleaned === input ? buf : Buffer.from(cleaned, "utf8");
}
