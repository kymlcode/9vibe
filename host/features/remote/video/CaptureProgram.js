// The macOS capture program: one process for all viewers of this computer (why one: host/native/desktop-stream/Sources/
// desktop-stream/main.swift). It starts with the first viewer, and ends a while after the last one left.
import { spawn } from "node:child_process";
import { REMOTE_CONFIG } from "../REMOTE_CONFIG.js";
import { HELPER_EVENT, HELPER_VIDEO, HelperReader } from "./videoPacket.js";
import { remoteLog } from "../utils/remoteLog.js";

export class CaptureProgram {
  /**
   * @param {object} options
   * @param {string} options.binary
   * @param {object} options.config REMOTE_CONFIG.video
   */
  constructor({ binary, config, spawnProcess = spawn }) {
    this.binary = binary;
    this.config = config;
    this.spawnProcess = spawnProcess;
    this.child = null;
    this.viewers = new Map();
    this.lastNumber = 0;
    this.pingTimer = null;
  }

  /**
   * A stream for one viewer. `onPicture(packet)` for every picture; `onEnd(reason)` once, never during this call, when there will
   * be no more. Neither is called after `close()`.
   * @param {{bounds: string, codec: string, bitrate: number, scale: number, fps: number, credits: number}} request
   * @returns {{send: (command: object) => void, close: () => void, giveUp: () => void}}
   */
  open(request, { onPicture, onEnd }) {
    const viewer = this.lastNumber = this.lastNumber + 1;
    this.viewers.set(viewer, { onPicture, onEnd });
    clearTimeout(this.idleTimer);
    this._start();
    this._write({ op: "open", viewer, ...request });
    const close = () => {
      if (!this.viewers.delete(viewer)) return;
      this._write({ op: "close", viewer });
      this._left();
    };
    return {
      send: (command) => { if (this.viewers.has(viewer)) this._write({ ...command, viewer }); },
      close,
      // This viewer waited in vain.
      giveUp: () => {
        close();
        if (this.viewers.size === 0) this._end(this.child, 0);
        else this._ping(viewer);
      }
    };
  }

  // The others may be looking at a still screen, where no news is normal. A program that does not answer takes them along.
  _ping(viewer) {
    if (this.pingTimer || !this.child) return;
    const child = this.child;
    this.pingTimer = setTimeout(() => { this.pingTimer = null; this._end(child, 0); }, this.config.pingMs);
    this.pingTimer.unref();
    this._write({ op: "ping", viewer });
  }

  _gotPong() {
    clearTimeout(this.pingTimer);
    this.pingTimer = null;
  }

  _start() {
    if (this.child) return;
    let child;
    try {
      child = this.spawnProcess(this.binary, [], { stdio: ["pipe", "pipe", "pipe"], env: { HOME: process.env.HOME, TMPDIR: process.env.TMPDIR } });
    } catch (err) {
      // A file that is no program for this computer throws; a missing one, or too many processes, is an "error" event.
      queueMicrotask(() => this._endAll(`spawn: ${err.code ?? err.message}`));
      return;
    }
    this.child = child;
    const gone = (reason) => {
      if (this.child !== child) return;
      this.child = null;
      this._gotPong();
      this._endAll(reason);
    };
    child.on("error", (err) => gone(`spawn: ${err.code ?? err.message}`));
    // Out of file descriptors: there is no process and there are no pipes, only the event.
    if (!child.stdout) return;
    const reader = new HelperReader();
    child.stdout.on("data", (chunk) => {
      if (this.child !== child) return;
      let messages;
      try { messages = reader.push(chunk); } catch (err) {
        this._end(child, 0);
        return gone(`protocol: ${err.message}`);
      }
      for (const { kind, viewer, body } of messages) {
        if (kind === HELPER_VIDEO) this.viewers.get(viewer)?.onPicture(body);
        else if (kind === HELPER_EVENT) this._event(viewer, body);
      }
    });
    child.stderr.on("data", (text) => remoteLog.warn(`desktop-stream: ${String(text).trim().slice(0, 300)}`));
    // The program can end between a check and a write; "close" handles that.
    child.stdin.on("error", () => {});
    // "close" and not "exit": what it wrote last comes before it.
    child.on("close", (code) => gone(`exit ${code}`));
  }

  _event(number, body) {
    let event;
    try { event = JSON.parse(body.toString("utf8")); } catch { return; }
    if (event.event === "warning") remoteLog.warn(`desktop-stream: ${event.message}`);
    if (event.event === "pong") this._gotPong();
    if (event.event === "stats") remoteLog.stats(`desktop-stream ${number} ${JSON.stringify(event)}`);
    if (event.event !== "error") return;
    const viewer = this.viewers.get(number);
    if (!viewer) return;
    this.viewers.delete(number);
    this._left();
    // A process does not notice that it was allowed since it asked.
    if (event.code === "permission" && this.viewers.size === 0) this._retire();
    viewer.onEnd(`${event.code}: ${event.message}`);
  }

  _endAll(reason) {
    const viewers = [...this.viewers.values()];
    this.viewers.clear();
    clearTimeout(this.idleTimer);
    for (const viewer of viewers) viewer.onEnd(reason);
  }

  _left() {
    clearTimeout(this.idleTimer);
    if (this.viewers.size > 0 || !this.child) return;
    this.idleTimer = setTimeout(() => this._retire(), this.config.programIdleMs);
    this.idleTimer.unref();
  }

  /** It ends in its own time, and the next viewer gets a new one. */
  _retire() {
    clearTimeout(this.idleTimer);
    this._gotPong();
    const child = this.child;
    this.child = null;
    this._end(child, this.config.killAfterMs);
  }

  /** It ends when stdin closes; one that hangs is killed. */
  _end(child, killAfterMs) {
    if (!child || child.pid === undefined || child.exitCode !== null || child.signalCode !== null) return;
    child.stdin.end();
    const timer = setTimeout(() => child.kill("SIGKILL"), killAfterMs);
    child.once("exit", () => clearTimeout(timer));
  }

  _write(command) {
    if (this.child?.stdin?.writable) this.child.stdin.write(`${JSON.stringify(command)}\n`);
  }
}

const programs = new Map();

/** @returns {CaptureProgram} always the same one for the same file */
export function captureProgram(binary) {
  if (!programs.has(binary)) programs.set(binary, new CaptureProgram({ binary, config: REMOTE_CONFIG.video }));
  return programs.get(binary);
}
