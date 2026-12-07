#!/usr/bin/env node
// Translations of the apps' string catalogs (ios/App/Sources/Resources/Localizable.xcstrings,
// mac/App/Resources/Localizable.xcstrings). The keys are the English text; each language is filled from a JSON file
// {"<English key>": "<translation>"} and every translation must keep the key's format specifiers, or the app can crash
// or show the wrong value when it fills them in.
//
//   node shared/tools/xcstrings.mjs stats   <catalog>
//   node shared/tools/xcstrings.mjs missing <catalog> <lang> [--with zh-Hans]   prints {"key": ""} (or the other language's text) for what <lang> lacks
//   node shared/tools/xcstrings.mjs apply   <catalog> <lang> <file.json> [--add] adds or replaces those translations; rejects bad ones
//                                                                               (--add: a key the catalog lacks is added, for new texts)
//   node shared/tools/xcstrings.mjs check   <catalog>                           every translation's specifiers against its key; exit 1 on a problem
//
// The catalog is written back in Xcode's layout (`"key" : value`, two spaces), keys in their existing order and the
// languages of each key sorted, so Xcode opening it changes nothing.
import fs from "node:fs";

const SPEC = /%(?:(\d+)\$)?[-+ #0]*\d*(?:\.\d+)?(?:ll|l|h|hh|q|z|t|j)?([@dDuUxXoOfFeEgGcCsSpaAi%])/g;

// The specifiers of a string in order, `%%` left out; each as {pos, type} with pos set only when written `%n$`.
export function specifiers(text) {
  const out = [];
  for (const m of text.matchAll(SPEC)) {
    if (m[2] === "%") continue;
    const length = m[0].includes("ll") ? "ll" : m[0].includes("l") ? "l" : "";
    out.push({ pos: m[1] ? Number(m[1]) : null, type: length + m[2] });
  }
  return out;
}

// Why `translation` cannot stand for `key`, or null. Positional specifiers (`%2$@ … %1$@`) may reorder the values
// as long as each position keeps its type; otherwise the order and types must be the key's.
export function specifierProblem(key, translation) {
  const want = specifiers(key);
  const got = specifiers(translation);
  if ((key.match(/%%/g) || []).length !== (translation.match(/%%/g) || []).length) return "a literal %% was added or lost";
  if (got.length !== want.length) return `has ${got.length} value(s), the key has ${want.length}`;
  const positional = got.some((s) => s.pos !== null);
  if (positional && got.some((s) => s.pos === null)) return "mixes numbered and plain specifiers";
  for (let i = 0; i < got.length; i++) {
    const index = positional ? got[i].pos - 1 : i;
    const expected = want[index];
    if (!expected) return `specifier %${got[i].pos}$ has no value`;
    if (expected.type !== got[i].type) return `value ${index + 1} is %${got[i].type}, the key has %${expected.type}`;
  }
  if (positional && new Set(got.map((s) => s.pos)).size !== got.length) return "a numbered value is used twice";
  return null;
}

function load(path) {
  return JSON.parse(fs.readFileSync(path, "utf8"));
}

// Xcode's layout: two-space indent and " : " between key and value.
export function serialize(value, indent = "") {
  const inner = indent + "  ";
  if (Array.isArray(value)) {
    if (!value.length) return "[]";
    return "[\n" + value.map((v) => inner + serialize(v, inner)).join(",\n") + "\n" + indent + "]";
  }
  if (value && typeof value === "object") {
    const keys = Object.keys(value);
    if (!keys.length) return "{\n\n" + indent + "}";
    return "{\n" + keys.map((k) => inner + JSON.stringify(k) + " : " + serialize(value[k], inner)).join(",\n") + "\n" + indent + "}";
  }
  return JSON.stringify(value);
}

function save(path, catalog) {
  for (const entry of Object.values(catalog.strings)) {
    if (!entry.localizations) continue;
    entry.localizations = Object.fromEntries(Object.keys(entry.localizations).sort().map((l) => [l, entry.localizations[l]]));
  }
  fs.writeFileSync(path, serialize(catalog) + "\n");
}

function translated(entry, lang) {
  const value = entry?.localizations?.[lang]?.stringUnit?.value;
  return typeof value === "string" && value.length ? value : null;
}

function main(argv) {
  const [command, path, lang, file] = argv;
  if (!command || !path) {
    console.error("usage: xcstrings.mjs stats|missing|apply|check <catalog> [lang] [file]");
    return 2;
  }
  const catalog = load(path);
  const keys = Object.keys(catalog.strings).filter((k) => catalog.strings[k].shouldTranslate !== false);

  if (command === "stats") {
    const counts = {};
    for (const k of keys) for (const l of Object.keys(catalog.strings[k].localizations || {})) counts[l] = (counts[l] || 0) + (translated(catalog.strings[k], l) ? 1 : 0);
    console.log(`${keys.length} keys`);
    for (const [l, n] of Object.entries(counts).sort()) console.log(`${l.padEnd(8)} ${n}${n < keys.length ? `  (${keys.length - n} missing)` : ""}`);
    return 0;
  }

  if (command === "missing") {
    if (!lang) return main([]);
    const withIndex = argv.indexOf("--with");
    const other = withIndex > 0 ? argv[withIndex + 1] : null;
    const out = {};
    for (const k of keys) if (!translated(catalog.strings[k], lang)) out[k] = other ? translated(catalog.strings[k], other) ?? "" : "";
    process.stdout.write(JSON.stringify(out, null, 2) + "\n");
    return 0;
  }

  if (command === "apply") {
    if (!lang || !file) return main([]);
    const incoming = load(file);
    let added = 0;
    const rejected = [];
    for (const [k, value] of Object.entries(incoming)) {
      if (!(k in catalog.strings)) {
        if (!argv.includes("--add")) { rejected.push([k, "not a key of this catalog (--add adds it)"]); continue; }
        catalog.strings[k] = { extractionState: "manual", localizations: {} };
      }
      if (typeof value !== "string" || !value.trim()) { rejected.push([k, "empty"]); continue; }
      const problem = specifierProblem(k, value);
      if (problem) { rejected.push([k, problem]); continue; }
      const entry = catalog.strings[k];
      entry.localizations ??= {};
      entry.localizations[lang] = { stringUnit: { state: "translated", value } };
      added++;
    }
    save(path, catalog);
    console.log(`${lang}: ${added} written, ${rejected.length} rejected`);
    for (const [k, why] of rejected) console.log(`  rejected ${JSON.stringify(k)}: ${why}`);
    return rejected.length ? 1 : 0;
  }

  if (command === "check") {
    let problems = 0;
    for (const k of keys) {
      for (const [l, loc] of Object.entries(catalog.strings[k].localizations || {})) {
        const value = loc?.stringUnit?.value;
        if (typeof value !== "string") continue;
        const problem = specifierProblem(k, value);
        if (problem) { problems++; console.log(`${l} ${JSON.stringify(k)}: ${problem}`); }
      }
    }
    console.log(problems ? `${problems} problem(s)` : "ok");
    return problems ? 1 : 0;
  }
  return main([]);
}

if (import.meta.url === `file://${process.argv[1]}`) process.exitCode = main(process.argv.slice(2));
