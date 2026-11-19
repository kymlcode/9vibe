// The web client's answer to the host's `input:rejected {epoch}`: drop pending text, echo `input:resume {epoch}`.
// The behaviour is a pure function (tested here); the React wiring is checked as source contracts, like the other remote
// tests (there is no React renderer in this suite, so the hooks themselves are NOT run).
//
// Run: node --import ./test/loader-alias.mjs web/test/remoteInputResume.test.mjs   (from the repo root: cd web first)
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { answerInputRejected, INPUT_REJECTED_EVENT } from "../features/remote/lib/inputRejection.js";

let pass = 0, fail = 0;
const test = (name, fn) => {
  try { fn(); pass++; console.log(`  ✓ ${name}`); }
  catch (e) { fail++; console.error(`  ✗ ${name}\n    ${e.message}`); }
};
const dir = fileURLToPath(new URL(".", import.meta.url));
const read = (rel) => readFileSync(dir + rel, "utf8");

const fakeBus = () => { const sent = []; return { sent, emit: (...a) => sent.push(a) }; };

test("the epoch the host sent is echoed in input:resume, exactly the payload the host reads", () => {
  const bus = fakeBus();
  assert.equal(answerInputRejected(bus, { reason: "queue-full", epoch: 7 }, () => {}), true);
  assert.deepEqual(bus.sent, [["input:resume", { epoch: 7 }]]);
});

test("pending text is dropped first, and also when there is no usable epoch", () => {
  const bus = fakeBus();
  let dropped = 0;
  answerInputRejected(bus, { epoch: 1 }, () => dropped++);
  answerInputRejected(bus, { reason: "queue-full" }, () => dropped++);       // an older host: no epoch
  assert.equal(dropped, 2);
  assert.equal(bus.sent.length, 1, "no resume without an epoch");
});

test("an epoch the host could not have sent is not echoed", () => {
  const bus = fakeBus();
  for (const bad of [undefined, null, "7", -1, 1.5, NaN, Infinity, 2 ** 60, {}, []]) answerInputRejected(bus, { epoch: bad }, () => {});
  answerInputRejected(bus, null, () => {});
  answerInputRejected(bus, undefined, () => {});
  answerInputRejected(null, { epoch: 3 }, () => {});
  assert.deepEqual(bus.sent, []);
});

test("useRemoteBus listens for input:rejected and removes the listener on cleanup", () => {
  const src = read("../features/remote/hooks/useRemoteBus.js");
  assert.match(src, /bus\.on\("input:rejected"/);
  assert.match(src, /bus\.off\("input:rejected"/);
  assert.match(src, /answerInputRejected\(bus, data/);
  assert.match(src, /INPUT_REJECTED_EVENT/);
});

test("useInput drops its pending text when the page is told, and unsubscribes", () => {
  const src = read("../features/remote/hooks/useInput.js");
  assert.match(src, /addEventListener\(INPUT_REJECTED_EVENT/);
  assert.match(src, /removeEventListener\(INPUT_REJECTED_EVENT/);
  const at = src.indexOf("addEventListener(INPUT_REJECTED_EVENT");
  const body = src.slice(src.lastIndexOf("useEffect", at), at);
  assert.match(body, /directBufRef\.current = ""/, "the buffer is emptied");
  assert.match(body, /clearTimeout\(directTimerRef\.current\)/, "and its flush timer cancelled");
});

test("the event name is shared by both hooks", () => {
  assert.equal(INPUT_REJECTED_EVENT, "remote:input-rejected");
});

console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail > 0 ? 1 : 0);
