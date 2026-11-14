// The pairing-input parser must keep accepting what it always accepted (6, 8-char codes, links) and now also the
// host's 10-character code (6 tempKey + 2 tail + 2 fp2).
// Run: node --import ./test/loader-alias.mjs test/parsePairingInput.test.mjs   (from web/)
import assert from "node:assert/strict";
import { parsePairingInput } from "../features/hosts/lib/parsePairingInput.js";

let pass = 0, fail = 0;
// Async tests are AWAITED: a rejected promise that nobody awaits is not a failure, it is a silent false pass.
const test = async (name, fn) => { try { await fn(); pass++; console.log(`  ✓ ${name}`); } catch (e) { fail++; console.error(`  ✗ ${name}\n    ${e.message}`); } };

await test("the 8-character code is unchanged: {tempKey, tail}, no fp2 key at all", () => {
  assert.deepEqual(parsePairingInput("ABCDEFxy"), { tempKey: "ABCDEF", tail: "XY" });
  assert.deepEqual(parsePairingInput("ABCDEF-xy"), { tempKey: "ABCDEF", tail: "XY" });
  assert.equal("fp2" in parsePairingInput("ABCDEFxy"), false);
});

await test("the 10-character code carries the fingerprint", () => {
  assert.deepEqual(parsePairingInput("ABCDEFXYRP"), { tempKey: "ABCDEF", tail: "XY", fp2: "RP" });
  assert.deepEqual(parsePairingInput("abcdefxyrp"), { tempKey: "ABCDEF", tail: "XY", fp2: "RP" }, "case-insensitive");
  assert.deepEqual(parsePairingInput("  ABCDEF-XY-RP \n"), { tempKey: "ABCDEF", tail: "XY", fp2: "RP" }, "dashes and whitespace");
});

await test("a link carries it in the fragment", () => {
  assert.deepEqual(parsePairingInput("https://9vibe.cc/login?k=ABCDEF#ABCDEFXYRP"), { tempKey: "ABCDEF", tail: "XY", fp2: "RP" });
  assert.deepEqual(parsePairingInput("https://9vibe.cc/login?k=ABCDEF#ABCDEFxy"), { tempKey: "ABCDEF", tail: "XY" }, "old link");
  assert.deepEqual(parsePairingInput("#ABCDEFXYRP"), { tempKey: "ABCDEF", tail: "XY", fp2: "RP" });
});

await test("only a bare ?k= link gives just the tempKey", () => {
  assert.deepEqual(parsePairingInput("https://9vibe.cc/login?k=ABCDEF"), { tempKey: "ABCDEF" });
  assert.deepEqual(parsePairingInput("ABCDEF"), { tempKey: "ABCDEF" });
});

await test("characters the host never produces are refused", () => {
  // fp2 alphabet has no I, O, 0, 1; a code ending in one of them is not a 10-char code (and is not 8 either)
  assert.equal(parsePairingInput("ABCDEFXYIO"), null);
  assert.equal(parsePairingInput("ABCDEFXY01"), null);
  assert.equal(parsePairingInput("ABCDEFXYR"), null, "9 characters");
  assert.equal(parsePairingInput("ABCDEFXYRPQ"), null, "11 characters");
  assert.equal(parsePairingInput("ABCDE0XY"), null, "0 is never in a tempKey");
  assert.equal(parsePairingInput(""), null);
  assert.equal(parsePairingInput(null), null);
});

await test("what the host actually mints always parses (generated with the host's own code)", async () => {
  const { generatePairingTail } = await import("../../host/lib/pairingCode.js");
  const { hostFp2Of } = await import("../../host/lib/tailSeal.js");
  const crypto = await import("node:crypto");
  const tempAlphabet = "ABCDEFGHIJKLMNPQRSTUVWXYZ123456789";
  for (let i = 0; i < 300; i++) {
    const temp = Array.from({ length: 6 }, () => tempAlphabet[crypto.randomInt(tempAlphabet.length)]).join("");
    const ed = crypto.randomBytes(32).toString("base64"), x = crypto.randomBytes(32).toString("base64");
    const code = `${temp}${generatePairingTail()}${hostFp2Of(ed, x)}`;
    const p = parsePairingInput(code);
    assert.ok(p, `must parse: ${code}`);
    assert.equal(p.tempKey + p.tail + p.fp2, code, code);
  }
});

console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
