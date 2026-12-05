// One viewer's hardware-encoded picture: asks the macOS capture program for it, passes the packets on, and steers them by what
// the viewer confirms. When the program cannot do the job, `onFail` says so once and the caller goes back to image tiles.
import { parseVideoHeader, writeVideoSequence } from "./videoPacket.js";
import { VideoRateController } from "./VideoRateController.js";
import { remoteLog } from "../utils/remoteLog.js";

const NO_PICTURE = "no picture";
const TIERS = [[0.95, "ultra"], [0.7, "high"], [0.5, "standard"], [0, "smooth"]];

export class VideoStreamer {
  /**
   * @param {object} options
   * @param {import("./CaptureProgram.js").CaptureProgram} options.program
   * @param {string} options.bounds the display as `x,y,w,h` in points
   * @param {string} options.codec hevc or h264
   * @param {number} options.maxFps
   * @param {string} options.mode auto, or a preset of config.rate.presets
   * @param {{x: number, y: number, w: number, h: number}|null} [options.region] only this part of the display (readVideoRegion)
   * @param {(packet: Buffer) => boolean} options.send false when the connection cannot take it
   * @param {() => boolean} options.isOpen false when the carrier for video is gone, not just busy
   * @param {{bitrate: number}|null} [options.learned] what `onLearned` was given by an earlier stream on this connection
   * @param {(learned: {bitrate: number}|null) => void} [options.onLearned]
   * @param {(quality: object) => void} options.onQuality
   * @param {(reason: string) => void} options.onFail
   * @param {() => void} [options.onShowing] once, when the first picture went out
   * @param {() => void} [options.onMonitorCheck] look whether the display changed (then call setBounds): every
   *   config.monitorCheckMs, and at once when the display was lost
   * @param {object} options.config REMOTE_CONFIG.video
   */
  constructor({ program, bounds, codec, maxFps, mode, region = null, send, isOpen, learned, onLearned, onQuality, onFail, onShowing, onMonitorCheck, config, now = () => performance.now() }) {
    this.program = program;
    this.bounds = bounds;
    this.codec = codec;
    this.send = send;
    this.isOpen = isOpen;
    this.onLearned = onLearned;
    this.onMonitorCheck = onMonitorCheck;
    this.onQuality = onQuality;
    this.onFail = onFail;
    this.onShowing = onShowing;
    this.config = config;
    this.now = now;
    this.rate = new VideoRateController(config.rate, { mode, maxFps, learned, now });
    this.seq = 0;
    this.source = null;
    this.ended = false;
    this.needKey = true;
    this.endings = [];
    this.lastKeyAt = -Infinity;
    this.startedAt = -Infinity;
    this.run = null;                    // { from, to }: first and last picture since the last start
    this.timers = new Set();
    this.lastQuality = "";
    this.lastQualityAt = -Infinity;
    this.stats = null;                  // { at, seq, bytes } at the last line in the log
    this.shownAt = null;                // when the first picture went out
    this.region = region;
  }

  /** The viewer has been sent a picture of this stream. */
  get isShowing() { return this.seq > 0; }

  /** How long ago the first picture went out, 0 before. */
  shownForMs() { return this.shownAt === null ? 0 : this.now() - this.shownAt; }

  /** Also called again by itself, after a failure or for another display. */
  start() {
    const credits = this.config.firstCredits;
    this.startedAt = this.now();
    this.run = null;
    if (this.onMonitorCheck) this.monitorTimer ??= setInterval(this.onMonitorCheck, this.config.monitorCheckMs);
    this.rate.restarted(credits);
    this.needKey = true;
    const source = this.program.open({ bounds: this.bounds, codec: this.codec, ...this.rate.settings(), credits }, {
      onPicture: (packet) => { if (this.source === source) this._picture(packet); },
      onEnd: (reason) => {
        if (this.source !== source) return;
        this.source = null;
        this._ended(reason);
      }
    });
    this.source = source;
    if (this.region) this._sendRegion();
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
    this.source?.close();
    this.source = null;
  }

  /**
   * The viewer asked again (it does when it is not sure that it was heard). What runs goes on, with a key frame.
   * @returns false when this stream is not what it asks for now
   */
  resume({ codec, maxFps, bounds, mode, region = null, ...callbacks }) {
    if (this.ended || codec !== this.codec || maxFps !== this.rate.maxFps) return false;
    Object.assign(this, callbacks);
    this.lastQuality = "";
    this.setMode(mode);
    this.setRegion(region);
    if (this.setBounds(bounds) || !this.source) return true;
    this.needKey = true;
    // It may never confirm what was on the way when it started over.
    this.rate.restarted(this.rate.unused);
    this._grant();
    this.requestKey();
    return true;
  }

  /** The viewer drew every picture up to `seq`. */
  ack(seq) {
    if (this.ended || !Number.isInteger(seq) || seq < 1 || seq > this.seq) return;
    if (!this.rate.acked(seq)) return;
    this._logStats(seq);
    this._tune(this.rate.decide());
    this._grant();
    this._reportQuality(false);
  }

  /** The viewer cannot build on what it has. */
  requestKey() {
    // Without a source the next one is on its way, and starts with a key frame.
    if (this.ended || this.keyTimer || !this.source) return;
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

  /** Only this part of the display from now on (readVideoRegion), null for all of it. The program answers with a key frame. */
  setRegion(region) {
    if (this.ended) return;
    const same = (a, b) => (a === null || b === null ? a === b : a.x === b.x && a.y === b.y && a.w === b.w && a.h === b.h);
    if (same(this.region, region ?? null)) return;
    this.region = region ?? null;
    this._sendRegion();
  }

  _sendRegion() {
    const r = this.region;
    this._command(r ? { op: "region", rect: `${r.x},${r.y},${r.w},${r.h}` } : { op: "region" });
  }

  /** Another display, or the same one with another size or place. @returns false when nothing changed */
  setBounds(bounds) {
    if (this.ended || bounds === this.bounds) return false;
    this.bounds = bounds;
    this.source?.close();
    this.source = null;
    this._startIn(this.startedAt + this.config.minStartIntervalMs - this.now());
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
    const at = this.now();
    this.run = { from: this.run?.from ?? at, to: at };
    this.needKey = false;
    this.rate.sent(seq, packet.length, head.isKey);
    this._grant();
    if (this.shownAt !== null) return;
    this.shownAt = at;
    this.onShowing?.();
  }

  _ended(reason) {
    // These are the same again a moment later, and a person who stopped the sharing meant it.
    if (/^(permission|user-stopped|spawn|protocol|exit 2$)/.test(reason)) return this._fail(reason);
    this._tryAgain(reason);
  }

  _tryAgain(reason) {
    const now = this.now();
    this.endings = this.endings.filter((at) => at > now - this.config.restartWindowMs);
    const { restartPausesMs } = this.config;
    // One that never showed anything gets one more try, and none after it was waited for in vain. But macOS refuses a capture while
    // it is still ending that of a host that was restarted, and that takes seconds.
    const isPatient = this.seq > 0 || reason.startsWith("capture");
    const pauses = isPatient ? restartPausesMs : restartPausesMs.slice(0, reason === NO_PICTURE ? 0 : 1);
    // The capture service can fall silent again and again while each start brings the picture back. Tiles use the same service.
    const isWorthIt = reason.startsWith("capture") && this.run !== null && this.run.to - this.run.from >= this.config.goodRunMs;
    if (!isWorthIt && this.endings.length >= pauses.length) return this._fail(reason);
    remoteLog.warn(`desktop-stream: ${reason}, starting it again`);
    if (reason === NO_PICTURE) this.source?.giveUp();
    this.source = null;
    this._startIn(isWorthIt ? pauses[0] : pauses[this.endings.length]);
    if (!isWorthIt) this.endings.push(now);
    // The display may be gone or have another size now.
    this.onMonitorCheck?.();
  }

  /** Once, with the display that is current by then. Nothing more of the old one goes out. */
  _startIn(ms) {
    this._pictureCame();
    if (this.restartTimer) return;
    if (ms <= 0) return this.start();
    this.restartTimer = this._after(ms, () => { this.restartTimer = null; this.start(); });
  }

  /** A picture must come now: it just started, or was asked for one it has the credit to make. */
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
    if (reason === NO_PICTURE) this.source?.giveUp();
    this.stop();
    this.onFail(reason);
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
    this.source?.send(command);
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

  _logStats(seq) {
    const now = this.now();
    if (!this.stats) {
      remoteLog.video(`video: first picture confirmed ${Math.round(now - this.startedAt)} ms after the start`);
      this.stats = { at: now, seq, bytes: this.rate.sentBytes };
      return;
    }
    const seconds = (now - this.stats.at) / 1000;
    if (seconds * 1000 < this.config.statsEveryMs) return;
    const { bitrate, scale, fps } = this.rate.settings();
    const [half, most] = this.rate.takeLatencies();
    remoteLog.video(`video: ${((seq - this.stats.seq) / seconds).toFixed(1)} pictures/s (at most ${fps}), ` +
      `${Math.round(((this.rate.sentBytes - this.stats.bytes) * 8) / seconds / 1000)} of ${Math.round(bitrate / 1000)} kbps, scale ${scale}, ` +
      `confirmed after ${half} ms (95%: ${most}, least ${Math.round(this.rate.roundTripMs)}, queue ${Math.round(this.rate.standingQueueMs)})`);
    this.stats = { at: now, seq, bytes: this.rate.sentBytes };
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
