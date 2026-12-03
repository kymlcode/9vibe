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
function simulate({ seconds, kbps, rttMs, mode = "auto", busy = 1, controller = null, startAt = 0 }) {
  let now = startAt;
  const rate = controller ?? new VideoRateController(cfg, { mode, now: () => now });
  if (controller) controller.now = () => now;
  let credits = 3;
  rate.restarted(credits);
  let seq = rate.simSeq ?? 0, linkFreeAt = now, nextFrameAt = now, first = !controller;
  const acks = [], log = [];
  for (const end = now + seconds * 1000; now < end; now += 1) {
    const link = typeof kbps === "function" ? kbps((now - startAt) / 1000) : kbps;
    while (acks.length && acks[0].at <= now) {
      rate.acked(acks.shift().seq);
      rate.decide();
      credits += rate.grant();
    }
    if (now >= nextFrameAt && credits > 0) {
      const { bitrate, fps } = rate.settings();
      const bytes = first ? 150_000 : Math.round((bitrate * busy) / 8 / fps);
      credits -= 1;
      seq += 1;
      rate.sent(seq, bytes, first);
      first = false;
      linkFreeAt = Math.max(linkFreeAt, now) + (bytes * 8) / link;
      acks.push({ seq, at: linkFreeAt + rttMs });
      log.push({ at: (now - startAt) / 1000, latency: linkFreeAt + rttMs - now, bitrate, fps, scale: rate.settings().scale });
      nextFrameAt = now + 1000 / fps;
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
