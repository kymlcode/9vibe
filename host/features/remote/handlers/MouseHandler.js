// Mouse Handler for Remote Desktop
import { REMOTE_CONFIG } from "../REMOTE_CONFIG.js";
import { getResizeShape } from "../utils/winCursorShape.js";
import { createLogger } from "../../../lib/logger.js";
import { DragMeter } from "../utils/dragMeter.js";
import { remoteLog } from "../utils/remoteLog.js";
import { inputPipeline, isPlainObject, finiteNumber } from "./InputPipeline.js";
import { readSmallest } from "../assist/DesktopAssist.js";

const log = createLogger("cursorShape");

const BUTTONS = new Set(["left", "right", "middle"]);
const DIRECTIONS = new Set(["up", "down", "left", "right"]);
const SCROLL_PHASES = new Set(["none", "began", "changed", "ended", "cancelled", "mayBegin"]);
const MOMENTUM_PHASES = new Set(["none", "begin", "continue", "end"]);
// Clamp per-event pixel delta so a malformed payload cannot inject absurd scroll jumps.
const MAX_SCROLL_AMOUNT = 1000;

export class MouseHandler {
  constructor(robot, resourceManager, pipeline = inputPipeline, options = {}) {
    this.robot = robot;
    this.resourceManager = resourceManager;
    this.pipeline = pipeline;
    this.scrollSender = typeof options.scrollSender === "function" ? options.scrollSender : null;
    this.lastMouseMove = 0;
    // The one button that is down, if any: { button, owner, socket, meter }. The pointer is shared by every connected device, so
    // a held button belongs to ONE device (`owner`) and to the connection that PRESSED it (`socket`, an instance: ids
    // repeat when a peer reconnects). The rules:
    //  - only that connection's moves drag; a newer connection of the same device moves plainly, it never adopts a hold
    //    it did not press (the phone may have lifted its finger into a dead link, and nobody would ever release it);
    //  - a release from ANY connection of the owning device lets go at once (a reconnected phone sends its owed release);
    //  - when the pressing connection ends, the button is ALWAYS let go, exactly once, whoever else of the device is here.
    this.held = null;
    // Presses accepted but not yet performed, per connection: a release is only queued for a device that holds a button
    // or has a press waiting (a flood of releases from a device that holds nothing queues nothing).
    this.pressesWaiting = new Map();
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

  // Only the connection that pressed drags.
  _isDragging(socket) { return !!this.held && this.held.socket === socket; }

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
    const { button, meter } = this.held;
    this.held = null;
    const summary = meter.summary();
    if (summary) remoteLog.video(summary);
    try {
      this.robot.mouseToggle("up", button);
    } catch (error) {
      console.error("Mouse release error:", error.message);
    }
  }

  // The connection of the remote session ended (after its grace period). A button THIS connection pressed is let go,
  // always, exactly once. A device's other connections do not inherit a hold: whether the finger is still down is unknown.
  releaseHeldFor(socket) {
    this.pressesWaiting.delete(socket);
    if (!this.held || this.held.socket !== socket) return false;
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

  _submit(socket, run, { force = false, release = false } = {}) {
    return this.pipeline.submit(socket, {
      force,
      release,
      run,
      onRefuse: (epoch) => { try { socket.emit("input:rejected", { reason: "queue-full", epoch }); } catch { /* the link is gone */ } }
    });
  }

  setupMouseHandlers(socket, requireAuth, protocol) {
    const robot = this.robot;
    this.pipeline.onEnd(socket, () => this.releaseHeldFor(socket));

    socket.on("mouse-move", requireAuth((data) => {
      if (!isPlainObject(data)) return;
      const x = finiteNumber(data.x), y = finiteNumber(data.y);
      if (x === null || y === null) return;
      const now = Date.now();
      const throttle = process.platform === "win32" && this._isDragging(socket)
        ? REMOTE_CONFIG.throttling.dragMouseThrottleWin
        : REMOTE_CONFIG.throttling.mouseThrottle;
      if (this._isDragging(socket)) this.held.meter.moved(now);

      // Never ahead of a click that was sent before it: behind queued actions it waits its turn.
      this.pipeline.submitMove(socket, () => {
        try {
          this.lastMouseMove = Date.now();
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
      }, this.lastMouseMove + throttle - now);
    }));

    socket.on("mouse-click", requireAuth((data) => {
      if (!isPlainObject(data)) return;
      const x = finiteNumber(data.x), y = finiteNumber(data.y);
      if (x === null || y === null) return;
      const button = BUTTONS.has(data.button) ? data.button : "left";
      const double = data.double === true;
      // A double click is never held back: the person aimed at that place twice.
      const smallest = double ? null : readSmallest(data.smallest);
      this._submit(socket, async () => {
        try {
          const clientData = this.resourceManager.getClient(socket.id);
          if (!clientData) return;

          // Too small to be hit with a finger at this zoom: the viewer zooms in and asks again (shared/protocol.md 11a-3).
          if (smallest && clientData.assist) {
            const small = await clientData.assist.smallTarget({ x, y }, smallest);
            if (small && !small.moved) protocol?.emit?.("click-withheld", { x, y, ...small });
            if (small || this.resourceManager.getClient(socket.id) !== clientData) return;
          }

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
      const accepted = this._submit(socket, () => {
        this.pressesWaiting.set(socket, Math.max(0, (this.pressesWaiting.get(socket) || 1) - 1));
        try {
          const clientData = this.resourceManager.getClient(socket.id);
          if (!clientData) return;

          // Whatever is held, by anyone, is let go BEFORE this press takes over: two buttons down at once, or a button
          // left down for ever by a takeover, is never the intent.
          if (this.held) this._letGo();
          const { x: finalX, y: finalY } = this._resolvePoint(socket, x, y);
          robot.moveMouse(finalX, finalY);
          robot.mouseToggle("down", button);
          this.held = { button, owner: this._owner(socket), socket, meter: new DragMeter(Date.now()) };

          this.resourceManager.updateClientActivity(socket.id);
        } catch (error) {
          console.error("Mouse press error:", error.message);
        }
      });
      if (accepted) this.pressesWaiting.set(socket, (this.pressesWaiting.get(socket) || 0) + 1);
    }));

    // A release is never refused for a full queue: a button left down is worse than any overflow.
    socket.on("mouse-release", requireAuth((data) => {
      if (!isPlainObject(data)) return;
      const x = finiteNumber(data.x), y = finiteNumber(data.y);
      // Queued only for a device that holds a button or has a press waiting; at most one release waits (see InputPipeline).
      const holds = this.held?.owner === this._owner(socket) || (this.pressesWaiting.get(socket) || 0) > 0;
      if (!holds) return;
      this._submit(socket, () => {
        try {
          const clientData = this.resourceManager.getClient(socket.id);
          if (!clientData) return;

          // Nothing held, or held by another device: this release is not for it, and there is nothing to let go of.
          if (!this.held || this.held.owner !== this._owner(socket)) return;
          if (x !== null && y !== null) {
            const { x: finalX, y: finalY } = this._resolvePoint(socket, x, y);
            robot.moveMouse(finalX, finalY);
          }
          this._letGo();

          this.resourceManager.updateClientActivity(socket.id);
        } catch (error) {
          console.error("Mouse release error:", error.message);
        }
      }, { force: true, release: true });
    }));

    socket.on("scroll", requireAuth((data) => {
      if (!isPlainObject(data)) return;
      const hasTrackpadDeltas = data.deltaX !== undefined || data.deltaY !== undefined;
      let deltaX = 0;
      let deltaY = 0;
      let continuous = false;
      let phase = "none";
      let momentumPhase = "none";

      if (hasTrackpadDeltas) {
        const dx = data.deltaX === undefined ? 0 : finiteNumber(data.deltaX);
        const dy = data.deltaY === undefined ? 0 : finiteNumber(data.deltaY);
        if (dx === null || dy === null) return;
        deltaX = Math.max(-MAX_SCROLL_AMOUNT, Math.min(MAX_SCROLL_AMOUNT, dx));
        deltaY = Math.max(-MAX_SCROLL_AMOUNT, Math.min(MAX_SCROLL_AMOUNT, dy));
        continuous = data.continuous === true;
        if (typeof data.phase === "string" && SCROLL_PHASES.has(data.phase)) phase = data.phase;
        if (typeof data.momentumPhase === "string" && MOMENTUM_PHASES.has(data.momentumPhase)) momentumPhase = data.momentumPhase;
      } else {
        const direction = data.direction;
        if (!DIRECTIONS.has(direction)) return;
        const requested = data.amount === undefined ? 60 : finiteNumber(data.amount);
        if (requested === null) return;
        const amount = Math.max(-MAX_SCROLL_AMOUNT, Math.min(MAX_SCROLL_AMOUNT, requested));
        const horizontal = data.horizontal === true;
        if (horizontal || direction === "left" || direction === "right") {
          deltaX = direction === "right" ? amount : -amount;
        } else {
          deltaY = direction === "down" ? -amount : amount;
        }
      }

      this._submit(socket, () => {
        try {
          const clientData = this.resourceManager.getClient(socket.id);
          if (!clientData) return;

          const sentNative = continuous && this.scrollSender
            ? this.scrollSender({ deltaX, deltaY, phase, momentumPhase })
            : false;

          if (!sentNative) {
            const rx = Math.round(deltaX);
            const ry = Math.round(deltaY);
            if (rx !== 0 || ry !== 0) {
              robot.scrollMouse(rx, ry);
            }
          }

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
