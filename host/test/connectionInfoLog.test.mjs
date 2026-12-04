// The pairing screen is for a person at a terminal. Written to a file it would leave the key and the code in a log.
// Run: node host/test/connectionInfoLog.test.mjs
import assert from "node:assert/strict";
import { printConnectionInfo } from "../cli/session/display.js";

const key = "sk-aaaaaaaa-bbbbbbbb-cccccccc";
const temp = { tempKey: "ABCDEF", oneTimeKey: "ABCDEFGHJK", fp2: "JK", expiresAt: Date.now() + 1000 };
const printed = (...args) => {
  const real = console.log, lines = [];
  console.log = (...a) => lines.push(a.join(" "));
  try { printConnectionInfo(...args); } finally { console.log = real; }
  return lines.join("\n");
};

for (const t of [temp, null]) {
  const log = printed(key, t, { isTTY: false });
  for (const secret of [key, "cccccccc", temp.oneTimeKey, temp.tempKey, "▄", "█"]) assert.ok(!log.includes(secret), secret);
  assert.ok(printed(key, t, { isTTY: true }).includes(key), "a person at a terminal sees it");
}
assert.ok(printed(key, temp, { isTTY: true }).includes(temp.oneTimeKey));
console.log("1 passed, 0 failed");
process.exit(0);
