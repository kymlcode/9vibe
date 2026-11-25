// Keyboard Handler for Remote Desktop
import { execFile } from "child_process";
import { REMOTE_CONFIG } from "../REMOTE_CONFIG.js";
import { inputPipeline, isPlainObject } from "./InputPipeline.js";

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

const CONTROL_KEY_NAMES = { "\r": "enter", "\n": "enter", "\t": "tab", "\u001b": "escape", "\b": "backspace", "\u007f": "backspace" };
const MODIFIERS = new Set(["control", "command", "alt", "shift"]);
const SWITCH_DIRECTIONS = new Set(["prev", "next", "new"]);
// The longest robotjs key name is "audio_pause"; a single character is 1 (or 2 UTF-16 units).
const MAX_KEY_LENGTH = 32;

export class KeyboardHandler {
  constructor(robot, resourceManager, pipeline = inputPipeline) {
    this.robot = robot;
    this.resourceManager = resourceManager;
    // Text, key presses and mouse actions of one client run in one ordered pipeline (InputPipeline.js): text typed late
    // while a key press acted at once ("rm -rf ." + Enter before "/build") ran the command with the text missing.
    this.pipeline = pipeline;
    this.lastKey = null;
    this.lastKeyPress = 0;
  }

  _submit(socket, cost, run) {
    return this.pipeline.submit(socket, {
      cost,
      run,
      onRefuse: (epoch) => { try { socket.emit("input:rejected", { reason: "queue-full", epoch }); } catch { /* the link is gone */ } }
    });
  }

  setupKeyboardHandlers(socket, requireAuth) {
    const robot = this.robot;

    // The client saw `input:rejected {epoch}` and dropped what it had pending: input is accepted again.
    socket.on("input:resume", requireAuth((data) => {
      if (!isPlainObject(data) || !Number.isSafeInteger(data.epoch)) return;
      this.pipeline.resume(socket, data.epoch);
    }));

    socket.on("key-press", requireAuth((data) => {
      // The payload is checked here, at the edge: a null or odd payload must never throw out of a socket handler.
      if (!isPlainObject(data) || typeof data.key !== "string" || data.key === "" || data.key.length > MAX_KEY_LENGTH) return;
      // A single control character is the key it stands for (Enter, Tab, Escape, Backspace) or nothing; typed raw it would
      // be what type-text strips.
      const key = CONTROL_KEY_NAMES[data.key] ?? data.key;
      if (key.length === 1 && /[\x00-\x1F\x7F]/.test(key)) return;
      const modifier = Array.isArray(data.modifier)
        ? [...new Set(data.modifier.filter((m) => typeof m === "string" && MODIFIERS.has(m)))]
        : [];
      const raw = data.raw === true;

      const now = Date.now();
      // Drop only true duplicates (same key re-emitted within 10ms by a client
      // race), not legit double-letter typing (c→o→m→m lands 25-100ms apart).
      const isDup = key === this.lastKey && now - this.lastKeyPress < 10;
      this.lastKey = key;
      this.lastKeyPress = now;
      if (isDup) return;

      this._submit(socket, 1, () => {
        try {
          const clientData = this.resourceManager.getClient(socket.id);

          if (key.length === 1) {
            // ctrl/alt/cmd combos (not shift) → keyTap. When raw=true on a plain
            // ASCII letter/digit, also route through keyTap so the host OS's active
            // input method (Chinese/Japanese/Korean IME) receives physical keystrokes.
            const hard = modifier.filter((m) => m !== "shift");
            if (hard.length > 0 || (raw && /^[a-zA-Z0-9]$/.test(key))) {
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
      if (!isPlainObject(data) || !SWITCH_DIRECTIONS.has(data.direction)) return;
      const direction = data.direction;
      this._submit(socket, 1, () => {
        try {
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
      });
    }));

    socket.on("type-text", requireAuth((data) => {
      // Never dropped for arriving soon after another: a dropped chunk typed a truncated command before Enter ran it.
      if (!isPlainObject(data) || typeof data.text !== "string" || data.text === "") return;

      let text = data.text;
      if (text.length > REMOTE_CONFIG.throttling.maxTextLength) text = text.substring(0, REMOTE_CONFIG.throttling.maxTextLength);

      // One Return for CR LF or a lone CR (a Windows or pasted line break), not two; tab and LF are kept.
      const safeText = text.replace(/\r\n?/g, "\n").replace(/[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]/g, "");
      if (!safeText) return;

      this._submit(socket, safeText.length, () => {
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
