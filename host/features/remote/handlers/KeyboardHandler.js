// Keyboard Handler for Remote Desktop
import { execFile } from "child_process";
import { REMOTE_CONFIG } from "../REMOTE_CONFIG.js";

// macOS Spaces switch — AppleScript bypasses macOS synthetic-event filter that blocks robotjs.
function macSpaceSwitch(combo) {
  let script;
  if (combo.type === "missionControl") {
    // Open Mission Control — user adds Space manually (no reliable AppleScript)
    script = `tell application "System Events" to key code 160`;
  } else {
    script = `tell application "System Events" to key code ${combo.keyCode} using ${combo.mods}`;
  }
  execFile("osascript", ["-e", script], (err) => { if (err) console.error("osascript error:", err.message); });
}

// Characters waiting to be typed for one client. Beyond it the newest request is refused (not the oldest typed one).
export const KEYBOARD_QUEUE_MAX_CHARS = 20000;

export class KeyboardHandler {
  constructor(robot, resourceManager) {
    this.robot = robot;
    this.resourceManager = resourceManager;
    this.lastKey = null;
    this.lastKeyPress = 0;
    // One ordered queue per client: text and key presses run strictly in the order they arrived. Typing text late
    // while a key press acted at once ("rm -rf ." + Enter before "/build") ran the command with the text missing.
    this.queues = new Map();
  }

  // Queue an action for this client. Returns false when the client already has too much waiting.
  _enqueue(socketId, chars, run) {
    let q = this.queues.get(socketId);
    if (!q) { q = { ops: [], chars: 0, running: false }; this.queues.set(socketId, q); }
    if (q.chars + chars > KEYBOARD_QUEUE_MAX_CHARS) {
      console.error(`Keyboard queue full for ${socketId}: request of ${chars} refused`);
      return false;
    }
    q.ops.push({ chars, run });
    q.chars += chars;
    if (!q.running) this._drain(socketId, q);
    return true;
  }

  async _drain(socketId, q) {
    q.running = true;
    while (q.ops.length > 0 && this.queues.get(socketId) === q) {
      const op = q.ops.shift();
      q.chars -= op.chars;
      try {
        op.run();
      } catch (error) {
        console.error("Keyboard action error:", error.message);
      }
      // Let the event loop breathe between actions (typing is synchronous and slow).
      await new Promise((resolve) => setImmediate(resolve));
    }
    q.running = false;
    if (this.queues.get(socketId) === q && q.ops.length === 0) this.queues.delete(socketId);
  }

  // The client went away: whatever it still had waiting is not typed into the computer afterwards.
  releaseClient(socketId) {
    this.queues.delete(socketId);
  }

  setupKeyboardHandlers(socket, requireAuth) {
    const robot = this.robot;

    socket.on("key-press", requireAuth((data) => {
      const now = Date.now();
      // Drop only true duplicates (same key re-emitted within 10ms by a client
      // race), not legit double-letter typing (c→o→m→m lands 25-100ms apart).
      const isDup = data.key === this.lastKey && now - this.lastKeyPress < 10;
      this.lastKey = data.key;
      this.lastKeyPress = now;
      if (isDup) return;
      if (!data.key || typeof data.key !== "string") return;

      this._enqueue(socket.id, 1, () => {
      try {
        const clientData = this.resourceManager.getClient(socket.id);

        let key = data.key;
        const modifier = data.modifier || [];
        if (key.length === 1) {
          // ctrl/alt/cmd combos (not shift) → keyTap. robotjs keyTap can't produce
          // uppercase or shifted symbols on its own (throws on "A"/"!"), so a plain
          // char — even with shift — goes through typeString which types it verbatim.
          const hard = modifier.filter((m) => m !== "shift");
          if (hard.length > 0) {
            robot.keyTap(key.toLowerCase(), modifier);
            for (const m of modifier) robot.keyToggle(m, "up");
          } else {
            robot.typeString(key);
          }
        } else {
          // Normalize common aliases → robotjs key names. All branches MUST pass
          // `modifier` so combos like Shift+Tab, Ctrl+Enter, Alt+F4 work.
          const alias = { return: "enter" };
          const normalized = alias[key.toLowerCase()] ?? key.toLowerCase();
          robot.keyTap(normalized, modifier);
        }

        // Reset idle counter to speed up streaming after keypress
        if (clientData) {
          clientData.idleFrameCount = 0;
        }
        this.resourceManager.updateClientActivity(socket.id);
      } catch (error) {
        console.error("Key press error:", error.message);
      }
      });
    }));

    socket.on("desktop-switch", requireAuth((data) => {
      try {
        const direction = data?.direction;
        const combo = REMOTE_CONFIG.desktopSwitch[process.platform]?.[direction];
        if (!combo) return;
        if (process.platform === "darwin") macSpaceSwitch(combo);
        else robot.keyTap(combo[0], combo[1]);
        const clientData = this.resourceManager.getClient(socket.id);
        if (clientData) clientData.idleFrameCount = 0;
        this.resourceManager.updateClientActivity(socket.id);
      } catch (error) {
        console.error("Desktop switch error:", error.message);
      }
    }));

    socket.on("type-text", requireAuth((data) => {
      // Never dropped for arriving soon after another: a dropped chunk typed a truncated command before Enter ran it.
      if (!data.text || typeof data.text !== "string") return;

      let text = data.text;
      if (text.length > REMOTE_CONFIG.throttling.maxTextLength) text = text.substring(0, REMOTE_CONFIG.throttling.maxTextLength);

      // One Return for CR LF or a lone CR (a Windows or pasted line break), not two; tab and LF are kept.
      const safeText = text.replace(/\r\n?/g, "\n").replace(/[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]/g, "");
      if (!safeText) return;

      this._enqueue(socket.id, safeText.length, () => {
        const clientData = this.resourceManager.getClient(socket.id);
        try {
          robot.typeString(safeText);
          this.resourceManager.updateClientActivity(socket.id);

          // Reset idle counter and clear cache for immediate screen update
          if (clientData) {
            clientData.idleFrameCount = 0;
            if (clientData.tileManager) {
              clientData.tileManager.clearScreenCache();
            }
          }
        } catch (typeError) {
          console.error("Robot typeString error:", typeError.message);
        }
      });
    }));
  }
}
