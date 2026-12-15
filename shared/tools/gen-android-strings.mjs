#!/usr/bin/env node
// The Android app's translations, taken from the iPhone app's catalog (ios/App/Sources/Resources/Localizable.xcstrings).
//
//   node shared/tools/gen-android-strings.mjs [--check]
//
// For every language of the catalog this writes
//   android/app/src/main/res/values-<qualifier>/<file>.xml    the strings of values/<file>.xml whose English text is a key of the catalog,
//                                                             for strings.xml, strings_hub.xml, strings_account.xml, strings_conversation.xml and strings_tools.xml
//   android/app/src/main/assets/apptext/<tag>.json            the texts the JVM modules look up by their English text (AppText)
// and, once, android/app/src/main/res/xml/locales_config.xml and docs/android-english-only-strings.md (what has no iPhone twin).
//
// A string is matched by its English text: the Android placeholders (%1$s, %2$d) become the catalog's (%@, %lld) in order, and the
// brand is "TAO" in both apps (the product name; an earlier stage wrote "9Vibe" and swapped it). Placeholders in the translation are written
// with the type the Android string has at that position (an Android %s may stand where the iPhone has %lld). A string without a twin
// is left out, so Android falls back to English, except in Simplified Chinese, whose hand-written texts of earlier stages are kept:
// they are read from the files written last time.
//
// --check writes nothing and exits 1 when a file is not what a run would write.
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../..");
const catalogPath = path.join(root, "ios/App/Sources/Resources/Localizable.xcstrings");
const res = path.join(root, "android/app/src/main/res");
const assets = path.join(root, "android/app/src/main/assets/apptext");
const checkOnly = process.argv.includes("--check");

// [iPhone language, Android resource qualifiers, BCP 47 tag for the app locale list]. Hebrew and Indonesian also get the legacy
// qualifiers (iw, in) that older Android versions still use for them.
const LANGUAGES = [
  ["zh-Hans", ["b+zh+Hans"], "zh-Hans"], ["zh-Hant", ["b+zh+Hant"], "zh-Hant"], ["ja", ["ja"], "ja"], ["ko", ["ko"], "ko"], ["de", ["de"], "de"],
  ["es", ["es"], "es"], ["fr", ["fr"], "fr"], ["it", ["it"], "it"], ["pt", ["pt"], "pt"], ["nl", ["nl"], "nl"], ["sv", ["sv"], "sv"],
  ["pl", ["pl"], "pl"], ["ru", ["ru"], "ru"], ["uk", ["uk"], "uk"], ["tr", ["tr"], "tr"], ["ar", ["ar"], "ar"], ["he", ["he", "iw"], "he"],
  ["fa", ["fa"], "fa"], ["hi", ["hi"], "hi"], ["th", ["th"], "th"], ["vi", ["vi"], "vi"], ["id", ["id", "in"], "id"], ["ms", ["ms"], "ms"],
];

const catalog = JSON.parse(fs.readFileSync(catalogPath, "utf8")).strings;
const SPEC = /%(?:(\d+)\$)?[-+ #0]*\d*(?:\.\d+)?(ll|l|h|hh|q|z|t|j)?([@dDuUxXoOfFeEgGcCsSpaAi%])/g;

function unescapeAndroid(raw) {
  return raw.replace(/&lt;/g, "<").replace(/&gt;/g, ">").replace(/&quot;/g, '"').replace(/&apos;/g, "'").replace(/&amp;/g, "&")
    .replace(/\\u([0-9a-fA-F]{4})/g, (_, h) => String.fromCharCode(parseInt(h, 16)))
    .replace(/\\(.)/g, (_, c) => (c === "n" ? "\n" : c === "t" ? "\t" : c));
}
function escapeAndroid(text) {
  let out = text.replace(/\\/g, "\\\\").replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/'/g, "\\'")
    .replace(/"/g, '\\"').replace(/\n/g, "\\n");
  if (/^[@?]/.test(out)) out = "\\" + out;
  return out;
}

// The Android placeholders of a text, in order of appearance: [{pos, type}] with type s or d.
function androidSpecs(text) {
  const out = [];
  let n = 0;
  for (const m of text.matchAll(/%(?:(\d+)\$)?([sd])/g)) out.push({ pos: m[1] ? Number(m[1]) : ++n, type: m[2] });
  return out;
}

// The catalog key an Android text would have: placeholders in order of appearance.
function toKey(text) {
  return text.replace(/%(?:(\d+)\$)?([sd])/g, (_, _p, t) => (t === "s" ? "%@" : "%lld"));
}
const skeleton = (key) => key.replace(/%@|%lld/g, "%");

const bySkeleton = new Map();
for (const key of Object.keys(catalog)) {
  const s = skeleton(key);
  (bySkeleton.get(s) ?? bySkeleton.set(s, []).get(s)).push(key);
}

// The catalog entry for an Android text, and whether the brand was swapped; null when there is none.
function findEntry(text) {
  const key = toKey(text);
  const tries = [[key, false]];
  for (const [k, brand] of tries) if (catalog[k]) return { key: k, brand };
  // The same text with another placeholder type (an Android %s where the iPhone has %lld).
  for (const [k, brand] of tries) {
    const found = bySkeleton.get(skeleton(k));
    if (found?.length === 1) return { key: found[0], brand };
  }
  return null;
}

// The iPhone translation as Android text: placeholders positional and typed as the Android string has them.
function convert(translation, specs, brand) {
  let t = translation;
  let n = 0;
  let bad = false;
  const byPos = new Map(specs.map((s) => [s.pos, s.type]));
  t = t.replace(SPEC, (m, p, _len, conv) => {
    if (conv === "%") return "%%";
    const pos = p ? Number(p) : ++n;
    const type = byPos.get(pos);
    if (!type) { bad = true; return m; }
    return `%${pos}$${type}`;
  });
  if (bad) return null;
  // Every placeholder the Android string has must still be there.
  const used = new Set([...t.matchAll(/%(\d+)\$[sd]/g)].map((m) => Number(m[1])));
  for (const s of specs) if (!used.has(s.pos)) return null;
  return t;
}

function readStrings(file) {
  if (!fs.existsSync(file)) return new Map();
  const out = new Map();
  const text = fs.readFileSync(file, "utf8");
  for (const m of text.matchAll(/<string name="([^"]+)"([^>]*)>([\s\S]*?)<\/string>/g)) {
    out.set(m[1], { raw: m[3], translatable: !/translatable="false"/.test(m[2]) });
  }
  return out;
}

// The string files of values/ that are translated, in the order their strings are listed.
const STRING_FILES = ["strings.xml", "strings_hub.xml", "strings_account.xml", "strings_conversation.xml", "strings_tools.xml"];
const entries = [];
for (const file of STRING_FILES) {
  for (const [name, v] of readStrings(path.join(res, "values", file))) {
    if (v.translatable) entries.push({ file, name, text: unescapeAndroid(v.raw), match: findEntry(unescapeAndroid(v.raw)) });
  }
}

const written = new Map();
const emptied = [];                 // translated files that a run would leave empty: they are removed
const write = (file, content) => written.set(file, content);

const handwritten = new Map();      // language -> [names kept from before]
for (const [lang, qualifiers] of LANGUAGES) {
  for (const file of STRING_FILES) {
    const previous = readStrings(path.join(res, `values-${qualifiers[0]}/${file}`));
    const lines = [];
    for (const e of entries.filter((x) => x.file === file)) {
      let value = null;
      if (e.match) {
        const unit = catalog[e.match.key].localizations?.[lang]?.stringUnit?.value;
        if (unit) value = convert(unit, androidSpecs(e.text), e.match.brand);
        if (value !== null) value = escapeAndroid(value);
      }
      if (value === null && lang === "zh-Hans" && previous.has(e.name)) {
        value = previous.get(e.name).raw;
        (handwritten.get(lang) ?? handwritten.set(lang, []).get(lang)).push(e.name);
      }
      if (value !== null) lines.push(`    <string name="${e.name}">${value}</string>`);
    }
    // A language with nothing to say in a file has no file (Android falls back to English).
    if (!lines.length) {
      for (const q of qualifiers) {
        const stale = path.join(res, `values-${q}/${file}`);
        if (fs.existsSync(stale)) emptied.push(stale);
      }
      continue;
    }
    const xml = `<?xml version="1.0" encoding="utf-8"?>\n<!-- Generated by shared/tools/gen-android-strings.mjs from the iPhone catalog. Do not edit by hand. -->\n<resources>\n${lines.join("\n")}\n</resources>\n`;
    for (const q of qualifiers) write(path.join(res, `values-${q}/${file}`), xml);
  }
}

// The texts the JVM modules look up by their English text.
const srcDirs = ["app", "transport", "workspace", "conversation", "direct", "protocol"].map((d) => path.join(root, "android", d, "src/main"));
function* ktFiles(dir) {
  if (!fs.existsSync(dir)) return;
  for (const f of fs.readdirSync(dir, { withFileTypes: true })) {
    const p = path.join(dir, f.name);
    if (f.isDirectory()) yield* ktFiles(p);
    else if (f.name.endsWith(".kt")) yield p;
  }
}
const appTextKeys = new Set();
for (const dir of srcDirs) {
  for (const file of ktFiles(dir)) {
    const text = fs.readFileSync(file, "utf8");
    for (const m of text.matchAll(/AppText\.string\(\s*"((?:[^"\\]|\\.)*)"/g)) appTextKeys.add(unescapeKotlin(m[1]));
  }
}
function unescapeKotlin(s) { return s.replace(/\\u([0-9a-fA-F]{4})/g, (_, h) => String.fromCharCode(parseInt(h, 16))).replace(/\\(["\\$'])/g, "$1").replace(/\\n/g, "\n"); }
// The texts of the conversation module that reach the screen by another way than a literal (listed by hand).
const extra = path.join(root, "android/app/src/main/assets/apptext/extra-keys.json");
if (fs.existsSync(extra)) for (const k of JSON.parse(fs.readFileSync(extra, "utf8"))) appTextKeys.add(k);
const appTextKeyList = [...appTextKeys].sort();

const noTwinApp = [];
for (const [lang, , tag] of LANGUAGES) {
  const file = path.join(assets, `${tag}.json`);
  const before = fs.existsSync(file) ? JSON.parse(fs.readFileSync(file, "utf8")) : {};
  const out = {};
  for (const key of appTextKeyList) {
    const specs = androidSpecs(key);
    const found = findEntry(key);
    const unit = found && catalog[found.key].localizations?.[lang]?.stringUnit?.value;
    let value = unit ? convert(unit, specs, found.brand) : null;
    if (value === null && lang === "zh-Hans" && before[key] != null) value = before[key];
    if (value !== null) out[key] = value;
    else if (lang === "zh-Hans") noTwinApp.push(key);
  }
  write(file, JSON.stringify(out, null, 1) + "\n");
}

// The list of app languages for the system's per-app language setting (Android 13 and later).
write(path.join(res, "xml/locales_config.xml"), `<?xml version="1.0" encoding="utf-8"?>\n<!-- Generated by shared/tools/gen-android-strings.mjs. -->\n<locale-config xmlns:android="http://schemas.android.com/apk/res/android">\n    <locale android:name="en" />\n${LANGUAGES.map(([, , tag]) => `    <locale android:name="${tag}" />`).join("\n")}\n</locale-config>\n`);

// What has no iPhone twin.
const noTwin = entries.filter((e) => !e.match);
const report = [
  "# Android strings that are English only (outside Simplified Chinese)",
  "",
  "Generated by `node shared/tools/gen-android-strings.mjs`. These strings of `android/app/src/main/res/values/strings*.xml` have no text in the",
  "iPhone catalog (`Localizable.xcstrings`) to take a translation from, so every language but Simplified Chinese shows them in English. Simplified",
  "Chinese has hand-written texts for most of them (earlier stages); they were not checked by a native speaker.",
  "",
  `${noTwin.length} of ${entries.length} strings have no iPhone twin; ${(handwritten.get("zh-Hans") ?? []).length} of them have a hand-written Simplified Chinese text.`,
  "",
  "| File | Name | English | zh-Hans |",
  "|---|---|---|---|",
  ...noTwin.map((e) => `| \`${e.file}\` | \`${e.name}\` | ${e.text.replace(/\|/g, "\\|").replace(/\n/g, " ")} | ${(handwritten.get("zh-Hans") ?? []).includes(e.name) ? "hand-written" : "English"} |`),
  "",
  `Texts of the JVM modules (\`AppText\`) with no iPhone twin and no hand-written Simplified Chinese: ${noTwinApp.length}.`,
  "",
  ...noTwinApp.map((k) => `- ${JSON.stringify(k)}`),
  "",
].join("\n");
write(path.join(root, "docs/android-english-only-strings.md"), report);

let different = 0;
for (const file of emptied) {
  different++;
  if (checkOnly) console.log(`stale: ${path.relative(root, file)}`);
  else fs.rmSync(file);
}
for (const [file, content] of written) {
  const current = fs.existsSync(file) ? fs.readFileSync(file, "utf8") : null;
  if (current === content) continue;
  different++;
  if (checkOnly) { console.log(`differs: ${path.relative(root, file)}`); continue; }
  fs.mkdirSync(path.dirname(file), { recursive: true });
  fs.writeFileSync(file, content);
}
const matched = entries.length - noTwin.length;
console.log(`${entries.length} Android strings, ${matched} with an iPhone twin, ${noTwin.length} without; ${appTextKeyList.length} AppText keys; ${written.size} files, ${different} ${checkOnly ? "differ" : "written"}`);
process.exitCode = checkOnly && different ? 1 : 0;
