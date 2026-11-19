// Tests for the tolerant plist parser used on `hdiutil info -plist` (macPlist.js).
// `plutil -convert json` refuses the whole document as soon as one <data> or <date> value appears anywhere in it, so the store
// cannot use it. This file runs a fixture with such values through the REAL /usr/bin/plutil (darwin only) and through the parser.
// Run: node test/macPlist.test.mjs   (from host/)
import { execFileSync } from "node:child_process";
import { parsePlist } from "../features/remote/adapters/macPlist.js";
import { plistFor } from "./fixtures/macFakeSystem.mjs";

let pass = 0, fail = 0;
const test = (name, fn) =>
  Promise.resolve().then(fn)
    .then(() => { pass++; console.log(`  ✓ ${name}`); })
    .catch((e) => { fail++; console.error(`  ✗ ${name}\n    ${e.stack || e.message}`); });
const assert = (c, m) => { if (!c) throw new Error(m || "assert"); };
const eq = (a, b, m) => assert(JSON.stringify(a) === JSON.stringify(b), `${m || "eq"}: ${JSON.stringify(a)} !== ${JSON.stringify(b)}`);
const darwin = process.platform === "darwin";
const PLUTIL = "/usr/bin/plutil";

const wrap = (body) => `<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict><key>images</key><array><dict><key>image-path</key><string>ram://1</string>${body}</dict></array></dict></plist>`;
const plutil = (args, input) => execFileSync(PLUTIL, args, { input, encoding: "utf8", stdio: ["pipe", "pipe", "pipe"] });
const sortKeys = (v) => (Array.isArray(v) ? v.map(sortKeys) : v && typeof v === "object" ? Object.fromEntries(Object.keys(v).sort().map((k) => [k, sortKeys(v[k])])) : v);

console.log("macPlist");

await test("P1 scalar types, entities, empty elements, CDATA, comments and the DOCTYPE", () => {
  const xml = wrap("<key>s</key><string>a &amp; b &lt;c&gt; &#x41;&#66; &quot;q&quot;</string><key>e</key><string/><key>i</key><integer>-7</integer><key>r</key><real>1.5</real><key>t</key><true/><key>f</key><false/><key>c</key><string><![CDATA[<raw & text>]]></string><!-- a comment --><key>u</key><string>读/写</string>");
  const d = parsePlist(xml).images[0];
  eq([d.s, d.e, d.i, d.r, d.t, d.f, d.c, d.u], ["a & b <c> AB \"q\"", "", -7, 1.5, true, false, "<raw & text>", "读/写"]);
});

await test("P2 <data> and <date> values are kept as text and do not stop the parse", () => {
  const d = parsePlist(wrap("<key>b</key><data>AAEC/w==</data><key>w</key><date>2026-11-19T01:02:03Z</date><key>after</key><string>still here</string>")).images[0];
  eq([d.b, d.w, d.after], ["AAEC/w==", "2026-11-19T01:02:03Z", "still here"]);
});

await test("P3 an unknown element is skipped, nested content included", () => {
  const d = parsePlist(wrap("<key>x</key><weird><a><b/></a>text</weird><key>after</key><integer>1</integer>")).images[0];
  eq([d.x, d.after], [null, 1]);
});

await test("P4 prototype pollution: __proto__ and constructor keys stay plain data", () => {
  const out = parsePlist(wrap("<key>__proto__</key><dict><key>polluted</key><true/></dict><key>constructor</key><string>x</string>")).images[0];
  assert(({}).polluted === undefined && Object.getPrototypeOf(out) === null, "no pollution");
  eq(out.constructor, "x");
});

await test("P5 malformed documents throw instead of returning half a result", () => {
  for (const bad of ["", "<plist>", "<dict><key>k</key></dict>", "<dict><string>no key</string></dict>", "<array><string>x</array>", "<dict><key>a</key><string>x</string>",
    `${"<array>".repeat(100)}${"</array>".repeat(100)}`]) {
    let threw = false;
    try { parsePlist(bad); } catch { threw = true; }
    assert(threw, `should throw: ${bad.slice(0, 40)}`);
  }
  let threw = false;
  try { parsePlist(null); } catch { threw = true; }
  assert(threw, "non-string input");
});

await test("P6 the fake hdiutil document (data, date, real, true, foreign images) parses; images and mount points come through", () => {
  const xml = plistFor([{ path: "ram://1000", uid: 501, dev: "/dev/disk4", mountPoint: "/a b/(hfs)/c" }, { path: "/x.dmg", uid: 501, dev: "/dev/disk5", mountPoint: null }]);
  const doc = parsePlist(xml);
  eq(doc.images.length, 2);
  eq(doc.images[0]["system-entities"][0], { "content-hint": "Apple_HFS", "dev-entry": "/dev/disk4", "mount-point": "/a b/(hfs)/c" });
  eq(doc.images[1]["system-entities"][0]["mount-point"], undefined);
  eq(doc.images[0]["owner-uid"], 501);
});

await test("P7 REAL plutil: the fixture with <data> is valid XML (-lint) but `-convert json` rejects it; the parser reads it", () => {
  if (!darwin) return;
  for (const body of ["<key>b</key><data>AAEC</data>", "<key>w</key><date>2026-11-19T00:00:00Z</date>"]) {
    const xml = wrap(body);
    plutil(["-lint", "-"], xml);
    let rejected = false;
    try { plutil(["-convert", "json", "-o", "-", "-"], xml); } catch (err) { rejected = /Invalid object in plist for JSON format/.test(String(err.stderr)); }
    assert(rejected, "plutil -convert json must refuse <data>/<date> (the reason plutil is not used)");
    eq(parsePlist(xml).images[0]["image-path"], "ram://1");
  }
});

await test("P8 REAL hdiutil + plutil on this Mac: the parser agrees with plutil's JSON whenever plutil can convert the document", () => {
  if (!darwin) return;
  const xml = execFileSync("/usr/bin/hdiutil", ["info", "-plist"], { encoding: "utf8" });
  const mine = parsePlist(xml);
  assert(Array.isArray(mine.images), "images array");
  let theirs = null;
  try { theirs = JSON.parse(plutil(["-convert", "json", "-o", "-", "-"], xml)); } catch { /* a <data>/<date> in some image: plutil cannot, the parser still did */ }
  if (theirs) eq(sortKeys(mine), sortKeys(theirs));
});

console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
