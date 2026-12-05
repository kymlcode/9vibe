// What one viewer gets to know about the desktop besides its picture: whether a click would hit something too small for a finger,
// where the person types, and which windows there are (shared/protocol.md 11a-3). The capture program knows; this turns its
// points of the whole desktop into percent of the display the viewer sees.
import { isPlainObject, finiteNumber } from "../handlers/InputPipeline.js";

/** The size below which a finger misses, in percent of the screen, as `mouse-click { smallest: { w, h } }` says it; or null. */
export function readSmallest(value) {
  if (!isPlainObject(value)) return null;
  const w = finiteNumber(value.w), h = finiteNumber(value.h);
  return w > 0 && h > 0 ? { w, h } : null;
}

const readRect = (value) => (Array.isArray(value) && value.length === 4 && value.every(Number.isFinite) ? value : null);

export class DesktopAssist {
  /**
   * @param {object} options
   * @param {import("../video/CaptureProgram.js").CaptureProgram} options.program
   * @param {import("../MonitorManager.js").MonitorManager} options.monitors
   * @param {object} options.config REMOTE_CONFIG.assist
   * @param {(event: string, data: object) => void} options.emit
   */
  constructor({ program, monitors, config, emit }) {
    this.program = program;
    this.monitors = monitors;
    this.config = config;
    this.emit = emit;
    this.unwatch = null;
    this.listing = null;
  }

  /** The size of the display in points, for `screen-dimensions`. */
  describe() {
    const display = this.monitors.getActive();
    return display ? { width: display.w, height: display.h } : undefined;
  }

  _percent([x, y, w, h], display) {
    return { x: ((x - display.x) / display.w) * 100, y: ((y - display.y) / display.h) * 100, w: (w / display.w) * 100, h: (h / display.h) * 100 };
  }

  /**
   * What a click at `point` (percent) would hit when that is too small: `{ rect }`, or `{}` when the app does not say; else null.
   * `{ moved: true }` when another display was chosen while the answer was awaited.
   */
  async smallTarget(point, smallest) {
    const display = this.monitors.getActive();
    if (!display) return null;
    const hit = await this.program.ask({ op: "hit", x: display.x + (point.x / 100) * display.w, y: display.y + (point.y / 100) * display.h }, this.config.hitTimeoutMs);
    // The person now looks at another display: the click was meant for one that is gone from view.
    if (this.monitors.getActive() !== display) return { moved: true };
    if (hit?.kind === "unknown") return (smallest.h / 100) * display.h > this.config.unknownControlSize ? {} : null;
    const rect = hit?.kind === "control" ? readRect(hit.rect) : null;
    if (!rect) return null;
    const target = this._percent(rect, display);
    return target.w < smallest.w || target.h < smallest.h ? { rect: target } : null;
  }

  /** `typing-place` events from now on, or no more. */
  watchTyping(on) {
    if (on === Boolean(this.unwatch)) return;
    this.unwatch?.();
    this.unwatch = on ? this.program.watchTyping((event) => this._typing(event)) : null;
  }

  _typing(event) {
    const display = this.monitors.getActive();
    const rect = readRect(event.rect);
    this.emit("typing-place", display && rect ? { field: event.field, rect: this._percent(rect, display), caret: event.caret === true } : {});
  }

  /** One listing at a time: each walks every app, and a viewer that asks again gets the one under way. */
  windows() {
    this.listing ??= this._windows().finally(() => { this.listing = null; });
    return this.listing;
  }

  async _windows() {
    const answer = await this.program.ask({ op: "windows" }, this.config.windowsTimeoutMs);
    if (!Array.isArray(answer?.windows)) return null;
    return answer.windows.map(({ id, app, bundle, title, minimized }) => ({ id, app, bundle, title, minimized }));
  }

  /** Brings a window to the front. @returns where it is then, `{ monitorIndex, rect }`, or null */
  async show(id) {
    const rect = readRect((await this.program.ask({ op: "show", window: id }, this.config.showTimeoutMs))?.rect);
    if (!rect) return null;
    const [x, y, w, h] = rect;
    const overlap = (d) => Math.max(0, Math.min(x + w, d.x + d.w) - Math.max(x, d.x)) * Math.max(0, Math.min(y + h, d.y + d.h) - Math.max(y, d.y));
    const display = this.monitors.list().map((d) => ({ index: d.index, x: d.x, y: d.y, w: d.width, h: d.height }))
      .reduce((best, d) => (!best || overlap(d) > overlap(best) ? d : best), null);
    return display && overlap(display) > 0 ? { monitorIndex: display.index, rect: this._percent(rect, display) } : null;
  }

  stop() { this.watchTyping(false); }
}
