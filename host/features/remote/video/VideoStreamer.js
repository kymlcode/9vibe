// One viewer's hardware-encoded picture: starts the macOS capture program, passes its packets on, and steers it by what the
// viewer confirms. When the program cannot do the job, `onFail` says so once and the caller goes back to image tiles.
import { spawn } from "node:child_process";
import { HELPER_EVENT, HELPER_VIDEO, HelperReader, parseVideoHeader, writeVideoSequence } from "./videoPacket.js";
import { VideoRateController } from "./VideoRateController.js";
import { remoteLog } from "../utils/remoteLog.js";

const NO_PICTURE = "no picture";
const TIERS = [[0.95, "ultra"], [0.7, "high"], [0.5, "standard"], [0, "smooth"]];

export class VideoStreamer {
  /**
   * @param {object} options
   * @param {string} options.binary path of the capture program
   * @param {string} options.bounds the display as `x,y,w,h` in points
   * @param {string} options.codec hevc or h264
   * @param {number} options.maxFps
   * @param {string} options.mode auto, or a preset of config.rate.presets
   * @param {(packet: Buffer) => boolean} options.send false when the connection cannot take it
   * @param {() => boolean} options.isOpen false when the carrier for video is gone, not just busy
   * @param {{bitrate: number}|null} [options.learned] what `onLearned` was given by an earlier stream on this connection
   * @param {(learned: {bitrate: number}|null) => void} [options.onLearned]
   * @param {(quality: object) => void} options.onQuality
   * @param {(reason: string) => void} options.onFail
   * @param {() => void} [options.onMonitorCheck] look whether the display changed (then call setBounds): every
   *   config.monitorCheckMs, and at once when the program lost its display
   * @param {object} options.config REMOTE_CONFIG.video
   */
  constructor({ binary, bounds, codec, maxFps, mode, send, isOpen, learned, onLearned, onQuality, onFail, onMonitorCheck, config, spawnProcess = spawn, now = () => performance.now() }) {
    this.binary = binary;
    this.bounds = bounds;
    this.codec = codec;
    this.send = send;
    this.isOpen = isOpen;
    this.onLearned = onLearned;
    this.onMonitorCheck = onMonitorCheck;
    this.onQuality = onQuality;
    this.onFail = onFail;
    this.config = config;
    this.spawnProcess = spawnProcess;
    this.now = now;
    this.rate = new VideoRateController(config.rate, { mode, maxFps, learned, now });
    this.seq = 0;
    this.child = null;
    this.ended = false;
    this.needKey = true;
    this.endings = [];
    this.lastKeyAt = -Infinity;
    this.startedAt = -Infinity;
    this.timers = new Set();
    this.lastQuality = "";
    this.lastQualityAt = -Infinity;
  }

  /** Also called again by itself, for a program that ended or another display. */
  start() {
    const { bitrate, scale, fps } = this.rate.settings();
    const credits = this.config.firstCredits;
    let child;
    try {
      child = this.spawnProcess(this.binary, [
        "--bounds", this.bounds, "--codec", this.codec, "--bitrate", String(bitrate), "--scale", String(scale),
        "--fps", String(fps), "--credits", String(credits)
      ], { stdio: ["pipe", "pipe", "pipe"], env: { HOME: process.env.HOME, TMPDIR: process.env.TMPDIR } });
    } catch (err) {
      // A file that is no program for this computer throws; a missing one, or too many processes, is an "error" event.
      return this._fail(`spawn: ${err.code ?? err.message}`);
    }
    child.on("error", (err) => { if (this.child === child) this._fail(`spawn: ${err.code ?? err.message}`); });
    // Out of file descriptors: there is no process and there are no pipes, only the event.
    if (!child.stdout) return this._fail("spawn: no pipes");
    this.child = child;
    this.startedAt = this.now();
    if (this.onMonitorCheck) this.monitorTimer ??= setInterval(this.onMonitorCheck, this.config.monitorCheckMs);
    this.rate.restarted(credits);
    this.needKey = true;
    const reader = new HelperReader();
    const mine = () => this.child === child && !this.ended;
    let problem = null;
    child.stdout.on("data", (chunk) => {
      if (!mine()) return;
      let messages;
      try { messages = reader.push(chunk); } catch (err) { return this._fail(`protocol: ${err.message}`); }
      for (const { kind, body } of messages) {
        if (!mine()) return;
        if (kind === HELPER_VIDEO) this._picture(body);
        else if (kind === HELPER_EVENT) problem = this._event(body) ?? problem;
      }
    });
    child.stderr.on("data", (text) => remoteLog.warn(`desktop-stream: ${String(text).trim().slice(0, 300)}`));
    // The program can end between a check and a write; "close" handles that.
    child.stdin.on("error", () => {});
    // "close" and not "exit": what it wrote last says why it ended.
    child.on("close", (code) => { if (mine()) this._exited(problem, code); });
    this._expectPicture();
    this._reportQuality(true);
  }

  stop() {
    if (this.ended) return;
    this.ended = true;
    this.onLearned?.(this.rate.learned());
    for (const timer of this.timers) clearTimeout(timer);
    this.timers.clear();
    clearInterval(this.monitorTimer);
    this._end(this.child);
    this.child = null;
  }

  /** The viewer drew every picture up to `seq`. */
  ack(seq) {
    if (this.ended || !Number.isInteger(seq) || seq < 1 || seq > this.seq) return;
    if (!this.rate.acked(seq)) return;
    this._tune(this.rate.decide());
    this._grant();
    this._reportQuality(false);
  }

  /** The viewer cannot build on what it has. */
  requestKey() {
    // Without a program the next one is on its way, and starts with a key frame.
    if (this.ended || this.keyTimer || !this.child) return;
    const wait = this.lastKeyAt + this.config.keyEveryMs - this.now();
    if (wait > 0) {
      this.keyTimer = this._after(wait, () => { this.keyTimer = null; this.requestKey(); });
      return;
    }
    this.lastKeyAt = this.now();
    this._command({ op: "key" });
    this._expectPicture();
  }

  setMode(mode) {
    if (this.ended) return;
    this._tune(this.rate.setMode(mode));
    this._reportQuality(true);
  }

  /** Another display, or the same one with another size or place. @returns false when nothing changed */
  setBounds(bounds) {
    if (this.ended || bounds === this.bounds) return false;
    this.bounds = bounds;
    this._restartIn(this.startedAt + this.config.minStartIntervalMs - this.now());
    return true;
  }

  _picture(packet) {
    const head = parseVideoHeader(packet);
    if (!head) return this._fail("protocol: not a picture");
    this._pictureCame();
    // Everything after a picture that was not sent builds on it.
    if (this.needKey && !head.isKey) {
      this.rate.skipped();
      this._grant();
      return;
    }
    const seq = this.seq + 1;
    // The number belongs to the viewer's stream, which goes on when the program is started again.
    writeVideoSequence(packet, seq);
    if (!this.send(packet)) {
      if (!this.isOpen()) return this._fail("connection");
      this.needKey = true;
      this.rate.skipped();
      this.resend ??= this._after(this.config.resendMs, () => { this.resend = null; this._grant(); this.requestKey(); });
      return;
    }
    this.seq = seq;
    this.needKey = false;
    this.rate.sent(seq, packet.length, head.isKey);
    this._grant();
  }

  /** @returns what went wrong when the event says so */
  _event(body) {
    let event;
    try { event = JSON.parse(body.toString("utf8")); } catch { return null; }
    if (event.event === "error") return `${event.code}: ${event.message}`;
    if (event.event === "warning") remoteLog.warn(`desktop-stream: ${event.message}`);
    if (event.event === "stats") remoteLog.stats(`desktop-stream ${JSON.stringify(event)}`);
    return null;
  }

  _exited(problem, code) {
    const reason = problem ?? `exit ${code}`;
    // These are the same again a moment later, and a person who stopped the sharing meant it.
    if (reason.startsWith("permission") || reason.startsWith("user-stopped") || code === 2) return this._fail(reason);
    this._tryAgain(reason);
  }

  _tryAgain(reason) {
    const now = this.now();
    this.endings = this.endings.filter((at) => at > now - this.config.restartWindowMs);
    const { restartPausesMs } = this.config;
    // One that never showed anything gets one more try, and none after it was waited for in vain.
    const pauses = this.seq > 0 ? restartPausesMs : restartPausesMs.slice(0, reason === NO_PICTURE ? 0 : 1);
    if (this.endings.length >= pauses.length) return this._fail(reason);
    remoteLog.warn(`desktop-stream: ${reason}, starting it again`);
    this._restartIn(pauses[this.endings.length]);
    this.endings.push(now);
    // The display may be gone or have another size now.
    this.onMonitorCheck?.();
  }

  /** Once, with the display that is current by then. Nothing more of the old one goes out. */
  _restartIn(ms) {
    this._pictureCame();
    const old = this.child;
    this.child = null;
    this._end(old);
    if (this.restartTimer) return;
    if (ms <= 0) return this.start();
    this.restartTimer = this._after(ms, () => { this.restartTimer = null; this.start(); });
  }

  /** A picture must come now: the program just started, or was asked for one it has the credit to make. */
  _expectPicture() {
    this.pictureTimer ??= this._after(this.config.firstPictureMs, () => {
      this.pictureTimer = null;
      // Without credit it waits for the viewer, and rightly so.
      if (this.rate.unused === 0) return this._expectPicture();
      this._tryAgain(NO_PICTURE);
    });
  }

  _pictureCame() {
    if (!this.pictureTimer) return;
    this._cancel(this.pictureTimer);
    this.pictureTimer = null;
  }

  _fail(reason) {
    if (this.ended) return;
    remoteLog.warn(`video stream given up: ${reason}`);
    this.stop();
    this.onFail(reason);
  }

  _end(child) {
    if (!child || child.pid === undefined || child.exitCode !== null || child.signalCode !== null) return;
    // It ends when stdin closes; a capture service that hangs must not keep it alive.
    if (child.stdin.writable) child.stdin.end(`${JSON.stringify({ op: "stop" })}\n`);
    const timer = setTimeout(() => child.kill("SIGKILL"), this.config.killAfterMs);
    child.once("exit", () => clearTimeout(timer));
  }

  _grant() {
    const n = this.rate.grant();
    if (n > 0) this._command({ op: "credit", n });
  }

  _tune(settings) {
    if (!settings) return;
    this._command({ op: "tune", ...settings });
    this._reportQuality(true);
  }

  _command(command) {
    if (this.child?.stdin.writable) this.child.stdin.write(`${JSON.stringify(command)}\n`);
  }

  _reportQuality(changed) {
    if (!changed && this.now() - this.lastQualityAt < this.config.qualityEveryMs) return;
    const { bitrate, scale, fps } = this.rate.settings();
    const rttMs = this.rate.latencyMs === null ? null : Math.round(this.rate.latencyMs);
    const quality = {
      mode: this.rate.mode, tier: this.rate.mode === "auto" ? TIERS.find(([min]) => scale >= min)[1] : this.rate.mode,
      outputScale: scale, jpegQuality: 0, rttMs, codec: this.codec, bitrate, fps
    };
    const key = JSON.stringify(quality);
    if (key === this.lastQuality) return;
    this.lastQuality = key;
    this.lastQualityAt = this.now();
    this.onQuality(quality);
  }

  _after(ms, run) {
    const timer = setTimeout(() => { this.timers.delete(timer); run(); }, ms);
    this.timers.add(timer);
    return timer;
  }

  _cancel(timer) {
    clearTimeout(timer);
    this.timers.delete(timer);
  }
}
