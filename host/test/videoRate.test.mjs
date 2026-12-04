// VideoRateController against a simulated link: a queue that drains at a fixed rate behind a fixed round trip.
// Run: node host/test/videoRate.test.mjs
import { VideoRateController } from "../features/remote/video/VideoRateController.js";
import { REMOTE_CONFIG } from "../features/remote/REMOTE_CONFIG.js";

let pass = 0, fail = 0;
const test = (name, fn) => {
  try { fn(); pass++; console.log(`  ok  ${name}`); }
  catch (e) { fail++; console.error(`  FAIL  ${name}\n    ${e.message}`); }
};
const assert = (c, m) => { if (!c) throw new Error(m || "assert"); };
const cfg = REMOTE_CONFIG.video.rate;

// The encoder makes a picture of bitrate/fps bytes whenever it has a credit; `busy` is the share of the bitrate the screen needs.
// `jitterMs`: every picture takes up to this much longer, and none overtakes another (one TCP connection).
// `lightBits`: the screen changes all the time but needs at most this many bits per picture. `stallMs`: about every 20 s nothing
// arrives for this long, and then everything does (a phone network).
// `typingFrom`: from this second on the screen changes only `typingRate` times a second, by 6 KB.
function simulate({ seconds, kbps, rttMs, jitterMs = 0, mode = "auto", busy = 1, controller = null, startAt = 0, typingFrom = Infinity, typingRate = 5, lightBits = Infinity, stallMs = 0 }) {
  let now = startAt;
  const rate = controller ?? new VideoRateController(cfg, { mode, now: () => now });
  if (controller) controller.now = () => now;
  let credits = 3;
  rate.restarted(credits);
  let seq = rate.simSeq ?? 0, linkFreeAt = now, nextFrameAt = now, first = !controller;
  const acks = [], log = [];
  let random = 7, lastAckAt = 0, stallAt = stallMs ? startAt + 20_000 : Infinity;
  const jitter = () => ((random = (random * 16807) % 2147483647) / 2147483647) * jitterMs;
  for (const end = now + seconds * 1000; now < end; now += 1) {
    if (now >= stallAt) { lastAckAt = Math.max(lastAckAt, now + stallMs + rttMs / 2); stallAt += 20_000; }
    const link = typeof kbps === "function" ? kbps((now - startAt) / 1000) : kbps;
    while (acks.length && acks[0].at <= now) {
      rate.acked(acks.shift().seq);
      rate.decide();
      credits += rate.grant();
    }
    if (now >= nextFrameAt && credits > 0) {
      const { bitrate, fps } = rate.settings();
      const typing = (now - startAt) / 1000 >= typingFrom;
      const bytes = first ? 150_000 : typing ? 6_000 : Math.round(Math.min((bitrate * busy) / fps, lightBits) / 8);
      credits -= 1;
      seq += 1;
      rate.sent(seq, bytes, first);
      first = false;
      linkFreeAt = Math.max(linkFreeAt, now) + (bytes * 8) / link;
      lastAckAt = Math.max(lastAckAt, linkFreeAt + rttMs + jitter());
      acks.push({ seq, at: lastAckAt });
      log.push({ at: (now - startAt) / 1000, latency: lastAckAt - now, bitrate, fps, scale: rate.settings().scale });
      nextFrameAt = now + 1000 / (typing ? typingRate : fps);
    }
  }
  rate.simSeq = seq;
  return { rate, log, now };
}
const mean = (a) => a.reduce((s, v) => s + v, 0) / a.length;
const p95 = (a) => [...a].sort((x, y) => x - y)[Math.floor(a.length * 0.95)];
const tail = (log, from) => log.filter((e) => e.at >= from);

test("a fast link: full size, 60 pictures/s, and the bitrate climbs", () => {
  const { log, rate } = simulate({ seconds: 20, kbps: 200_000, rttMs: 4 });
  assert(log.length / 20 > 55, `pictures/s ${log.length / 20}`);
  assert(rate.settings().scale === 1 && rate.settings().fps === 60, JSON.stringify(rate.settings()));
  assert(rate.settings().bitrate === cfg.maxBitrate, `bitrate ${rate.settings().bitrate}`);
  assert(p95(log.map((e) => e.latency)) < 30, "latency");
});

for (const [kbps, rttMs] of [[10_000, 40], [5_000, 80], [2_500, 60], [1_200, 120]]) {
  test(`a link of ${kbps} kbps with ${rttMs} ms: settles under it, and the picture stays current`, () => {
    const { log } = simulate({ seconds: 40, kbps, rttMs });
    const late = tail(log, 15);
    const used = mean(late.map((e) => e.bitrate)) / 1000;
    assert(used < kbps * 1.1, `bitrate ${Math.round(used)} on ${kbps}`);
    assert(used > kbps * 0.4, `bitrate ${Math.round(used)} wastes ${kbps}`);
    const worst = p95(late.map((e) => e.latency - rttMs));
    assert(worst < 260, `queue p95 ${Math.round(worst)} ms`);
    assert(late.length / 25 > 20, `pictures/s ${late.length / 25}`);
  });
}

for (const [kbps, rttMs, jitterMs] of [[30_000, 180, 150], [20_000, 350, 150], [20_000, 420, 0]]) {
  test(`through a relay (${rttMs} to ${rttMs + jitterMs} ms, ${kbps} kbps): a delay that varies is not a slow link`, () => {
    const late = tail(simulate({ seconds: 60, kbps, rttMs, jitterMs }).log, 20);
    assert(late.length / 40 > 45, `pictures/s ${late.length / 40}`);
    assert(mean(late.map((e) => e.scale)) > 0.75, `scale ${mean(late.map((e) => e.scale))}`);
    assert(p95(late.map((e) => e.latency)) < rttMs + jitterMs + 60, `latency ${p95(late.map((e) => e.latency))}`);
  });
}

for (const typingRate of [1, 2, 5, 10]) {
  test(`through a relay, ${typingRate} small pictures/s (a person types): the text stays full size`, () => {
    for (const rttMs of [180, 350]) {
      const late = tail(simulate({ seconds: 80, kbps: 30_000, rttMs, jitterMs: 150, typingFrom: 20, typingRate }).log, 30);
      assert(mean(late.map((e) => e.scale)) > 0.85, `${rttMs} ms: scale ${mean(late.map((e) => e.scale))}`);
      assert(mean(late.map((e) => e.bitrate)) > 5_000_000, `${rttMs} ms: bitrate ${mean(late.map((e) => e.bitrate))}`);
    }
  });
}

for (const mode of ["auto", "ultra", "smooth"]) {
  test(`a phone network that varies and stalls, and a picture that changes little (${mode}): never down to 30 pictures/s`, () => {
    const { log } = simulate({ seconds: 200, kbps: 30_000, rttMs: 185, jitterMs: 160, stallMs: 900, lightBits: 14_000, mode });
    const late = tail(log, 10);
    assert(late.every((e) => e.fps === 60), `at 30: ${late.filter((e) => e.fps < 60).length} of ${late.length}`);
    assert(late.length / 190 > 40, `pictures/s ${late.length / 190}`);
  });
}

test("a link that collapses while the picture changes little: the next full picture is followed as fast as on any slow link", () => {
  const calm = simulate({ seconds: 30, kbps: (t) => (t < 10 ? 30_000 : 1_000), rttMs: 185, jitterMs: 60, lightBits: 14_000 });
  const { log } = simulate({ seconds: 20, kbps: 1_000, rttMs: 185, jitterMs: 60, controller: calm.rate, startAt: calm.now });
  const worst = Math.max(...log.map((e) => e.latency - 185));
  assert(worst < 2500, `worst ${Math.round(worst)}`);
  assert(p95(tail(log, 6).map((e) => e.latency - 185)) < 450, `after 6 s: ${p95(tail(log, 6).map((e) => e.latency - 185))}`);
});

for (const [kbps, rttMs] of [[800, 185], [600, 185], [500, 50]]) {
  test(`a link that collapses to ${kbps} kbps with ${rttMs} ms: pictures held back by it are not a picture that changes little`, () => {
    const { log } = simulate({ seconds: 120, kbps: (t) => (t < 20 ? 30_000 : kbps), rttMs });
    const late = tail(log, 60);
    assert(mean(late.map((e) => e.bitrate)) < kbps * 1150, `bitrate ${mean(late.map((e) => e.bitrate))}`);
    assert(p95(late.map((e) => e.latency - rttMs)) < 260, `queue p95 ${p95(late.map((e) => e.latency - rttMs))}`);
    assert(late.length / 60 > 25, `pictures/s ${late.length / 60}`);
  });
}

test("a link that collapses on a long round trip: what was on the way is at most three seconds", () => {
  for (const rttMs of [250, 450]) {
    const { log } = simulate({ seconds: 50, kbps: (t) => (t < 20 ? 40_000 : 2_000), rttMs, jitterMs: 60 });
    const worst = Math.max(...log.map((e) => e.latency - rttMs));
    assert(worst < 3000, `${rttMs} ms: worst ${Math.round(worst)}`);
    const after = p95(tail(log, 28).map((e) => e.latency - rttMs));
    assert(after < 450, `${rttMs} ms: after 8 s ${Math.round(after)}`);
  }
});

test("a link that collapses is followed within seconds, and the queue never reaches many seconds", () => {
  const { log } = simulate({ seconds: 30, kbps: (t) => (t < 10 ? 30_000 : 2_000), rttMs: 50 });
  assert(Math.max(...log.map((e) => e.latency)) < 2500, `worst ${Math.max(...log.map((e) => e.latency))}`);
  assert(p95(tail(log, 16).map((e) => e.latency)) < 350, `after 6 s: ${p95(tail(log, 16).map((e) => e.latency))}`);
});

test("after a bad time the bitrate comes back, also when the screen hardly moves", () => {
  const first = simulate({ seconds: 15, kbps: 1_500, rttMs: 50 });
  const low = first.rate.settings();
  assert(low.bitrate < 2_000_000, `low ${low.bitrate}`);
  const { rate } = simulate({ seconds: 90, kbps: 100_000, rttMs: 50, busy: 0.05, controller: first.rate, startAt: first.now });
  assert(rate.settings().bitrate >= cfg.startBitrate * 0.9, `back to ${rate.settings().bitrate}`);
  assert(rate.settings().scale === 1, `scale ${rate.settings().scale}`);
});

test("a still screen does not push the bitrate above the start value", () => {
  const { rate } = simulate({ seconds: 60, kbps: 100_000, rttMs: 20, busy: 0.02 });
  assert(rate.settings().bitrate === cfg.startBitrate, `${rate.settings().bitrate}`);
});

test("the picture size changes at most every scaleEveryMs on a link at the edge between two sizes", () => {
  const { log } = simulate({ seconds: 60, kbps: 5_600, rttMs: 60 });
  let changes = 0;
  for (let i = 1; i < log.length; i++) if (log[i].scale !== log[i - 1].scale) changes++;
  assert(changes <= 6, `${changes} size changes in a minute`);
});

test("a preset fixes the size and caps the bitrate, which still follows the link", () => {
  const { rate } = simulate({ seconds: 20, kbps: 200_000, rttMs: 4, mode: "standard" });
  assert(rate.settings().scale === 0.6 && rate.settings().bitrate === 6_000_000, JSON.stringify(rate.settings()));
  const slow = simulate({ seconds: 20, kbps: 2_000, rttMs: 40, mode: "ultra" }).rate.settings();
  assert(slow.scale === 1 && slow.bitrate < 2_600_000, JSON.stringify(slow));
  const changed = rate.setMode("auto");
  assert(changed?.scale === 1 && rate.mode === "auto", JSON.stringify(changed));
  assert(rate.setMode("nonsense") === null && rate.mode === "auto", "an unknown mode is auto");
});

test("credits: never more on the way than the window, none while unconfirmed bytes fill it, all back after a restart", () => {
  let now = 0;
  const rate = new VideoRateController(cfg, { now: () => now });
  rate.restarted(3);
  for (let i = 1; i <= 3; i++) rate.sent(i, 5_000, i === 1);
  const n = rate.grant();
  assert(n === 4, `assumed 50 ms round trip: window 7, got ${n}`);
  assert(rate.grant() === 0, "handed out once");
  rate.sent(4, 2_000_000, false);
  now = 30;
  rate.acked(2);
  assert(rate.grant() === 0, "2 MB on the way");
  assert(rate.acked(2) === false, "confirmed twice");
  rate.restarted(3);
  assert(rate.inFlight.size === 0 && rate.inFlightBytes === 0 && rate.unused === 3);
});

console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
