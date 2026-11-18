// Mouse Handler for Remote Desktop
import { REMOTE_CONFIG } from "../REMOTE_CONFIG.js";
import { getResizeShape } from "../utils/winCursorShape.js";
import { createLogger } from "../../../lib/logger.js";
import { inputPipeline, isPlainObject, finiteNumber } from "./InputPipeline.js";

const log = createLogger("cursorShape");

const BUTTONS = new Set(["left", "right", "middle"]);
const DIRECTIONS = new Set(["up", "down", "left", "right"]);
// One wheel step is 60; a client may ask for a few at once, not millions.
const MAX_SCROLL_AMOUNT = 1000;

export class MouseHandler {
  constructor(robot, resourceManager, pipeline = inputPipeline) {
    this.robot = robot;
    this.resourceManager = resourceManager;
    this.pipeline = pipeline;
    this.lastMouseMove = 0;
    // The one button that is down, if any: { button, owner, socket }. The pointer is shared by every connected device, so
    // a held button belongs to ONE device (`owner`) and to the live connection of that device that last acted
    // (`socket`, an instance: ids repeat when a peer reconnects). Only that device's moves drag, only its release lets go.
    this.held = null;
    // Connections that can still act, to tell "the device is gone" from "one of its connections was replaced".
    this.live = new Set();
    // OS cursor shape sync — last emitted resize direction + emit timestamp.
    this.lastShape = null;
    this.lastShapeEmit = 0;
  }

  /** The held button's name (kept for callers that only ask whether one is down). */
  get buttonDown() { return this.held ? this.held.button : null; }

  // Who a connection is: its device when it has one (so a reconnect of the same phone is the same owner), else the connection.
  _owner(socket) {
    const id = socket?.data?.auth?.deviceId ?? socket?.handshake?.auth?.deviceId;
    return typeof id === "string" && id !== "" ? `device:${id}` : socket;
  }

  // A newer connection of the device that holds the button takes over the hold from the stale one.
  _adopt(socket) {
    if (this.held && this.held.owner === this._owner(socket)) this.held.socket = socket;
  }

  _isDragging(socket) { return !!this.held && this.held.owner === this._owner(socket); }

  // Map client percent (0-100) → host pixel. With a MonitorManager available
  // (multi-monitor + DPI-aware process), use the active monitor's physical
  // origin+dims so coords are correct on any display. Otherwise fall back to
  // the legacy primary logical mapping.
  _resolvePoint(socket, percentX, percentY) {
    const clientData = this.resourceManager.getClient(socket.id);
    const active = clientData?.monitorManager?.getActive();
    // Off-primary display: node-screenshots origin+dims give the correct rect.
    // On the primary, keep the legacy robot.getScreenSize() path — that's the
    // coordinate space robotjs moveMouse uses, so single-monitor + scaled
    // primary stays accurate (the multi-monitor path is off-by-DPI there).
    if (active && !active.primary) {
      // Clamped to the monitor's last pixel: 100% would otherwise land one pixel into the neighbouring display.
      return {
        x: Math.max(active.x, Math.min(active.x + active.w - 1, Math.round((percentX / 100) * active.w + active.x))),
        y: Math.max(active.y, Math.min(active.y + active.h - 1, Math.round((percentY / 100) * active.h + active.y)))
      };
    }
    const d = this.robot.getScreenSize();
    return {
      x: Math.max(0, Math.min(d.width - 1, Math.round((percentX / 100) * d.width))),
      y: Math.max(0, Math.min(d.height - 1, Math.round((percentY / 100) * d.height)))
    };
  }

  _letGo() {
    const button = this.held.button;
    this.held = null;
    try {
      this.robot.mouseToggle("up", button);
    } catch (error) {
      console.error("Mouse release error:", error.message);
    }
  }

  // A connection of the remote session ended (after its grace period). Its device's button is let go ONLY when this was
  // the connection that held it and the device has no other live connection: a replaced connection that is reaped late
  // must not release a button its device's newer connection now holds (or is about to release itself).
  releaseHeldFor(socket) {
    this.live.delete(socket);
    if (!this.held || this.held.socket !== socket) return false;
    const successor = [...this.live].find((s) => this._owner(s) === this.held.owner);
    if (successor) {
      this.held.socket = successor;     // the device is still here: its release is owed to this connection
      return false;
    }
    this._letGo();
    return true;
  }

  /** The connection's session is over (called from the remote session's cleanup): drop what it queued, let its button go. */
  endSession(socket) { this.pipeline.end(socket); }

  // Sync OS resize-cursor direction to the client. Piggybacks on remote
  // mouse-move (no polling). Emits only on change, throttled so a rapid
  // shape flicker can't spam. Win-only — getResizeShape() is null elsewhere.
  _emitResizeShape(protocol, now) {
    const shape = getResizeShape();
    if (shape === this.lastShape) return;
    const passed = now - this.lastShapeEmit >= REMOTE_CONFIG.cursorShape.throttleMs;
    if (!passed) return;
    this.lastShape = shape;
    this.lastShapeEmit = now;
    log.info(`emit shape=${shape} (was ${this.lastShape})`);
    protocol?.emit?.("cursor-shape", { shape });
  }

  _submit(socket, run, { force = false } = {}) {
    return this.pipeline.submit(socket, {
      force,
      run,
      onRefuse: () => { try { socket.emit("input:rejected", { reason: "queue-full" }); } catch { /* the link is gone */ } }
    });
  }

  setupMouseHandlers(socket, requireAuth, protocol) {
    const robot = this.robot;
    this.live.add(socket);
    this.pipeline.onEnd(socket, () => this.releaseHeldFor(socket));

    socket.on("mouse-move", requireAuth((data) => {
      if (!isPlainObject(data)) return;
      const x = finiteNumber(data.x), y = finiteNumber(data.y);
      if (x === null || y === null) return;
      const now = Date.now();
      const throttle = process.platform === "win32" && this._isDragging(socket)
        ? REMOTE_CONFIG.throttling.dragMouseThrottleWin
        : REMOTE_CONFIG.throttling.mouseThrottle;
      if (now - this.lastMouseMove < throttle) return;
      this.lastMouseMove = now;

      // Never ahead of a click that was sent before it: behind queued actions it waits its turn.
      this.pipeline.submitMove(socket, () => {
        try {
          this._adopt(socket);
          const { x: finalX, y: finalY } = this._resolvePoint(socket, x, y);

          // macOS needs kCGEventLeftMouseDragged (not kCGEventMouseMoved) to drag a
          // window mid-press. dragMouse posts the correct event type; on Linux/Win
          // it falls back to moveMouse so behavior is unchanged.
          if (this._isDragging(socket)) robot.dragMouse(finalX, finalY, this.held.button);
          else robot.moveMouse(finalX, finalY);
          this._emitResizeShape(protocol, now);
          this.resourceManager.updateClientActivity(socket.id);
        } catch (error) {
          console.error("Mouse move error:", error.message);
        }
      });
    }));

    socket.on("mouse-click", requireAuth((data) => {
      if (!isPlainObject(data)) return;
      const x = finiteNumber(data.x), y = finiteNumber(data.y);
      if (x === null || y === null) return;
      const button = BUTTONS.has(data.button) ? data.button : "left";
      const double = data.double === true;
      this._submit(socket, () => {
        try {
          const clientData = this.resourceManager.getClient(socket.id);
          if (!clientData) return;

          const { x: finalX, y: finalY } = this._resolvePoint(socket, x, y);
          robot.moveMouse(finalX, finalY);
          robot.mouseClick(button, double);

          // Reset idle counter to speed up streaming after action
          clientData.idleFrameCount = 0;
          this.resourceManager.updateClientActivity(socket.id);
        } catch (error) {
          console.error("Mouse click error:", error.message);
        }
      });
    }));

    socket.on("mouse-press", requireAuth((data) => {
      if (!isPlainObject(data)) return;
      const x = finiteNumber(data.x), y = finiteNumber(data.y);
      if (x === null || y === null) return;
      const button = BUTTONS.has(data.button) ? data.button : "left";
      this._submit(socket, () => {
        try {
          const clientData = this.resourceManager.getClient(socket.id);
          if (!clientData) return;

          // Whatever is held, by anyone, is let go BEFORE this press takes over: two buttons down at once, or a button
          // left down for ever by a takeover, is never the intent.
          if (this.held) this._letGo();
          const { x: finalX, y: finalY } = this._resolvePoint(socket, x, y);
          robot.moveMouse(finalX, finalY);
          robot.mouseToggle("down", button);
          this.held = { button, owner: this._owner(socket), socket };

          this.resourceManager.updateClientActivity(socket.id);
        } catch (error) {
          console.error("Mouse press error:", error.message);
        }
      });
    }));

    // A release is never refused for a full queue: a button left down is worse than any overflow.
    socket.on("mouse-release", requireAuth((data) => {
      if (!isPlainObject(data)) return;
      const x = finiteNumber(data.x), y = finiteNumber(data.y);
      this._submit(socket, () => {
        try {
          const clientData = this.resourceManager.getClient(socket.id);
          if (!clientData) return;

          // Nothing held, or held by another device: this release is not for it, and there is nothing to let go of.
          if (!this.held || this.held.owner !== this._owner(socket)) return;
          this._adopt(socket);
          if (x !== null && y !== null) {
            const { x: finalX, y: finalY } = this._resolvePoint(socket, x, y);
            robot.moveMouse(finalX, finalY);
          }
          this._letGo();

          this.resourceManager.updateClientActivity(socket.id);
        } catch (error) {
          console.error("Mouse release error:", error.message);
        }
      }, { force: true });
    }));

    socket.on("scroll", requireAuth((data) => {
      if (!isPlainObject(data)) return;
      const direction = data.direction;
      if (!DIRECTIONS.has(direction)) return;
      const requested = data.amount === undefined ? 60 : finiteNumber(data.amount);
      if (requested === null) return;
      const amount = Math.max(-MAX_SCROLL_AMOUNT, Math.min(MAX_SCROLL_AMOUNT, requested));
      const horizontal = data.horizontal === true;
      this._submit(socket, () => {
        try {
          const clientData = this.resourceManager.getClient(socket.id);
          if (!clientData) return;

          let scrollX = 0;
          let scrollY = 0;

          if (horizontal || direction === "left" || direction === "right") {
            scrollX = direction === "right" ? amount : -amount;
          } else {
            scrollY = direction === "down" ? -amount : amount;
          }

          robot.scrollMouse(scrollX, scrollY);

          // Reset idle counter to speed up streaming after scroll
          clientData.idleFrameCount = 0;
          this.resourceManager.updateClientActivity(socket.id);
        } catch (error) {
          console.error("Scroll error:", error.message);
        }
      });
    }));

    socket.on("mouse-drag-select", requireAuth((data) => {
      if (!isPlainObject(data)) return;
      const sx = finiteNumber(data.startX), sy = finiteNumber(data.startY);
      const ex = finiteNumber(data.endX), ey = finiteNumber(data.endY);
      if (sx === null || sy === null || ex === null || ey === null) return;
      this._submit(socket, () => {
        try {
          // A button is already down (a drag in progress): this would press a second one.
          if (this.held) return;
          const from = this._resolvePoint(socket, sx, sy);
          const to = this._resolvePoint(socket, ex, ey);

          robot.moveMouse(from.x, from.y);
          robot.mouseToggle("down", "left");
          robot.dragMouse(to.x, to.y);
          robot.mouseToggle("up", "left");

          this.resourceManager.updateClientActivity(socket.id);
        } catch (error) {
          console.error("Drag selection error:", error.message);
        }
      });
    }));
  }
}
