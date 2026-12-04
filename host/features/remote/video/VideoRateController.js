// How much the viewer's link carries, learned from the time between sending a picture and the viewer's `video-ack`.
//
// That time is the round trip plus whatever waited in front of the picture. The smallest value of the last half minute is
// taken as the round trip; the rest is the queue. On a link that is too slow every picture waits; on one that only varies
// (a relay, a phone network) some still come through at once. So what counts is the shortest wait of the last moments, over
// enough pictures that chance cannot make all of them late (a person who types causes two or three a second). When that grows
// the bitrate is above what the link carries, and the bytes in front of that picture divided by its wait say what it does carry.
//
// A picture that changes little needs far less than the bitrate allows. Then a wait is not the bitrate's doing, and the few bytes in
// front of a picture say nothing about the link: the bitrate does not go below `lightBitrate` for it, and returns there soon.
// The size of the pictures tells, not what was sent: on a link that is too slow little is sent too, but of pictures of full size.
//
// What is on the way when a link collapses is what the viewer then waits for, and on a long round trip much is on the way. So
// the bytes on the way have a limit, and with it the bitrate.
//
// Pure logic: no timers, no I/O, the clock is passed in.

export class VideoRateController {
  /**
   * @param {object} config REMOTE_CONFIG.video.rate
   * @param {object} options `mode` (auto or a preset name), `maxFps`, `learned` (what an earlier stream on this connection
   *   found out), `now`
   */
  constructor(config, { mode = "auto", maxFps = 60, learned = null, now = () => performance.now() } = {}) {
    this.config = config;
    this.now = now;
    this.maxFps = maxFps;
    this.inFlight = new Map();          // seq -> { sentAt, bytes, ahead, behindKey }
    this.inFlightBytes = 0;
    this.sentBytes = 0;
    this.unused = 0;                    // pictures the encoder may still produce
    this.minimums = [];                 // { at, value }, ascending in both: the window minimum is the first
    this.queues = [];                   // { at, queue, ahead } of the last moments
    this.latencyMs = null;
    this.latencies = [];                // since the last `takeLatencies`, for the log
    this.sentLog = [];                  // { at, bytes } of the last second
    this.pictureBytes = null;           // of a usual picture, smoothed; key frames do not count
    this.changedAt = -Infinity;
    this.scaleChangedAt = -Infinity;
    this.calmSince = null;
    this.bitrate = learned?.bitrate ?? config.startBitrate;
    this.scale = 1;
    this.fps = maxFps;
    // Nothing is known about the link: a small first picture is there soon on any of them, and its ack says what comes next.
    this.probing = !learned;
    this.setMode(mode);
  }

  /** For the next stream on this connection; null when nothing was confirmed yet. */
  learned() { return this.probing || this.latencyMs === null ? null : { bitrate: this.bitrate }; }

  get roundTripMs() { return this.minimums[0]?.value ?? null; }

  get standingQueueMs() { return this._standing()?.queue ?? 0; }

  settings() {
    const bitrate = this.probing ? Math.min(this.bitrate, this.config.probeBitrate) : this.bitrate;
    return { bitrate, scale: this.scale, fps: this.fps };
  }

  /** @returns the new settings when the mode changed them, else null */
  setMode(mode) {
    const preset = this.config.presets[mode] ?? null;
    const next = preset ? mode : "auto";
    // A viewer repeats its mode with every zoom; that must not skip the pauses between two changes of size.
    if (next === this.mode) return null;
    this.mode = next;
    this.maxBitrate = preset?.bitrate ?? this.config.maxBitrate;
    this.fixedScale = preset?.scale ?? null;
    // What the link was found to carry stays true; only the ceiling moves.
    return this._apply(Math.min(this.bitrate, this.maxBitrate), true);
  }

  /** The program that made the pictures is new: nothing it was allowed or sent before counts. */
  restarted(credits) {
    this.inFlight.clear();
    this.inFlightBytes = 0;
    this.unused = credits;
  }

  sent(seq, bytes, isKey) {
    const now = this.now();
    this.unused = Math.max(0, this.unused - 1);
    const behindKey = isKey || [...this.inFlight.values()].some((p) => p.isKey);
    this.inFlightBytes += bytes;
    this.sentBytes += bytes;
    this.inFlight.set(seq, { sentAt: now, bytes, isKey, behindKey, ahead: this.inFlightBytes });
    if (!isKey) this.pictureBytes = this.pictureBytes === null ? bytes : this.pictureBytes + this.config.smoothing * (bytes - this.pictureBytes);
    this.sentLog.push({ at: now, bytes });
    while (this.sentLog.length && this.sentLog[0].at < now - 1000) this.sentLog.shift();
  }

  /** A picture was made but not sent: the viewer will never confirm it. */
  skipped() {
    this.unused = Math.max(0, this.unused - 1);
  }

  /** The viewer has drawn every picture up to `seq`. @returns false when nothing new was confirmed */
  acked(seq) {
    const now = this.now();
    let newest = null;
    for (const [s, picture] of this.inFlight) {
      if (s > seq) break;
      this.inFlight.delete(s);
      this.inFlightBytes -= picture.bytes;
      newest = picture;
    }
    if (!newest) return false;
    const latency = Math.max(0, now - newest.sentAt);
    this.latencies.push(latency);
    this.firstAck ??= { bytes: newest.ahead, latency };
    this._observeMinimum(now, latency);
    this.latencyMs = this.latencyMs === null ? latency : this.latencyMs + this.config.smoothing * (latency - this.latencyMs);
    const queue = latency - this.roundTripMs;
    // A key frame is ten times a normal picture: it takes long on a link that is fine for everything else.
    if (!newest.behindKey || queue > this.config.keyQueueMs) {
      this.queues.push({ at: now, queue, ahead: newest.ahead });
      const enough = queue > this.config.surelyQueueMs ? 1 : this.config.standingPictures;
      while (this.queues.length > enough && this.queues[0].at < now - this.config.standingMs) this.queues.shift();
    }
    return true;
  }

  /** Half of the pictures were confirmed within the first, 95 % within the second number (ms). */
  takeLatencies() {
    const sorted = this.latencies.sort((a, b) => a - b);
    this.latencies = [];
    return [0.5, 0.95].map((share) => Math.round(sorted[Math.floor(sorted.length * share)] ?? 0));
  }

  /** The picture that waited least of the last moments. */
  _standing() {
    return this.queues.reduce((least, q) => (least && least.queue <= q.queue ? least : q), null);
  }

  /** How many more pictures may be made now. Counts them as handed out. */
  grant() {
    if (this.inFlight.size > 0 && this.inFlightBytes >= this._byteWindow()) return 0;
    const n = this._window() - this.inFlight.size - this.unused;
    if (n <= 0) return 0;
    this.unused += n;
    return n;
  }

  /** @returns new settings when the link asks for a change, else null */
  decide() {
    const now = this.now();
    const c = this.config;
    if (this.probing && this.latencyMs !== null) {
      const before = this.settings();
      this.probing = false;
      const { bytes, latency } = this.firstAck;
      const carries = (bytes * 8000) / Math.max(latency, 1);
      return this._apply(latency <= c.probeFastMs ? this.bitrate : Math.min(this.bitrate, carries * c.headroom), true, before);
    }
    const standing = this._standing();
    if (!standing) return null;
    const sentBits = this.sentLog.reduce((sum, e) => sum + (e.at >= now - 1000 ? e.bytes * 8 : 0), 0);
    const limited = sentBits >= this.bitrate * c.usedShare;
    const light = this.pictureBytes !== null && this.pictureBytes * 8 * this.fps < Math.min(this.bitrate, c.lightBitrate) * c.usedShare;
    if (standing.queue > c.highQueueMs) {
      this.calmSince = null;
      // The effect of the last change shows only after a round trip.
      if (now - this.changedAt < Math.max(c.decreaseEveryMs, this.latencyMs)) return null;
      const carries = (standing.ahead * 8000) / standing.queue;
      const next = Math.min(Math.max(carries * c.headroom, this.bitrate * c.maxDecrease), this.bitrate * c.minDecrease);
      return this._apply(light ? Math.max(next, Math.min(this.bitrate, c.lightBitrate)) : next);
    }
    const mayRise = now - this.changedAt >= c.increaseEveryMs && this.bitrate < this._ceiling();
    if (light && mayRise && this.bitrate < c.lightBitrate) return this._apply(Math.min(this.bitrate * c.lightIncrease, c.lightBitrate));
    // A long way varies more than a short one.
    if (standing.queue > Math.max(c.lowQueueMs, this.roundTripMs * c.lowQueueShare)) { this.calmSince = null; return null; }
    this.calmSince ??= now;
    if (!mayRise) return null;
    // A still screen proves nothing about the link, so without traffic the bitrate only returns to where it started.
    const recovering = this.bitrate < c.startBitrate && now - this.calmSince >= c.recoverAfterMs;
    if (!limited && !recovering) return null;
    return this._apply(this.bitrate * c.increase);
  }

  _window() {
    const c = this.config;
    const roundTrip = this.roundTripMs ?? c.assumedRoundTripMs;
    const frames = Math.ceil(((roundTrip + c.windowMarginMs) * this.fps) / 1000) + 1;
    const n = Math.min(Math.max(frames, c.minWindow), c.maxWindow);
    return this.standingQueueMs > c.shrinkQueueMs ? Math.max(2, Math.floor(n / 2)) : n;
  }

  _byteWindow() {
    const c = this.config;
    const roundTrip = this.roundTripMs ?? c.assumedRoundTripMs;
    return Math.min(Math.max(c.minWindowBytes, (this.bitrate / 8000) * (roundTrip + c.byteWindowMarginMs)), c.maxWindowBytes);
  }

  /** The highest bitrate whose pictures fit into the bytes that may be on the way. */
  _ceiling() {
    const c = this.config;
    const roundTrip = this.roundTripMs ?? c.assumedRoundTripMs;
    return Math.min(this.maxBitrate, (c.maxWindowBytes * 8000) / (roundTrip + c.byteWindowMarginMs));
  }

  _observeMinimum(now, value) {
    while (this.minimums.length && this.minimums.at(-1).value >= value) this.minimums.pop();
    this.minimums.push({ at: now, value });
    while (this.minimums[0].at < now - this.config.roundTripWindowMs) this.minimums.shift();
  }

  _apply(bitrate, modeChanged = false, before = this.settings()) {
    const c = this.config;
    const now = this.now();
    this.bitrate = Math.round(Math.min(Math.max(bitrate, c.minBitrate), this._ceiling()));
    if (this.bitrate !== before.bitrate) this.changedAt = now;
    // Smaller pictures need less for the same number of them.
    const fullFps = c.fullFpsBitrate * (this.fixedScale ?? 1);
    const fullFrom = this.fps === this.maxFps || modeChanged ? fullFps : fullFps * c.scaleUpMargin;
    this.fps = this.bitrate < fullFrom ? Math.min(c.lowFps, this.maxFps) : this.maxFps;
    if (this.fixedScale !== null) this.scale = this.fixedScale;
    else if (this.probing) this.scale = c.probeScale;
    else if (modeChanged || now - this.scaleChangedAt >= c.scaleEveryMs) {
      const next = this._scaleFor(this.bitrate, modeChanged);
      if (next !== this.scale) { this.scale = next; this.scaleChangedAt = now; }
    }
    const after = this.settings();
    return after.bitrate === before.bitrate && after.scale === before.scale && after.fps === before.fps ? null : after;
  }

  // A smaller picture at the same bitrate is sharper in motion. Every change costs a key frame, so going back up needs a margin.
  _scaleFor(bitrate, fresh) {
    const { scales, scaleUpMargin } = this.config;
    const tier = scales.find((s) => bitrate >= s.minBitrate) ?? scales.at(-1);
    if (fresh || tier.scale <= this.scale) return tier.scale;
    const withMargin = scales.find((s) => bitrate >= s.minBitrate * scaleUpMargin) ?? scales.at(-1);
    return Math.max(withMargin.scale, this.scale);
  }
}
