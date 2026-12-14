// Read-only brand scanner: finds upstream brand strings and classifies them so the
// rename can be done deliberately. Never writes into <root>.
// usage: node scan-brand.mjs <root> [--md <reportPath>] [--allow <relPathPrefix,...>]
import { readdirSync, readFileSync, statSync, writeFileSync } from "node:fs";
import path from "node:path";

const args = process.argv.slice(2);
const root = args[0];
if (!root) { console.error("usage: node scan-brand.mjs <root> [--md <report>] [--allow a,b]"); process.exit(2); }
const opt = (k) => { const i = args.indexOf(k); return i > -1 ? args[i + 1] : null; };
const mdOut = opt("--md");
const allow = (opt("--allow") || "LICENSE,NOTICE,MODIFICATIONS.md,docs,shared,ios/VibeProtocol/Tests,android/protocol/src/test,android/transport/src/test").split(",");

const SKIP_DIRS = new Set(["node_modules", ".git", ".next", ".open-next", "dist", "target", ".build", ".swiftpm", "build", ".gradle"]);   // build, .gradle: Gradle output (android), never tracked
const BINARY = /\.(png|jpe?g|gif|webp|ico|icns|woff2?|ttf|otf|mp4|mov|zip|gz|wasm|bin|pdf|dmg|exe|node)$/i;
// "nremote" is upstream's legacy prefix (NREMOTE_* env vars); 9router is the author's other project.
// Word boundary on the legacy prefix: without it "onRemote"/"enRemote" are false hits.
// Also upstream-internal spellings the plain brand search used to miss: NINE_REMOTE_* env vars,
// nineRemoteNotify / NineRemoteOsc7 identifiers, nine-remote crate names, the __9R_DESKTOP__ global.
const BRAND = /9remote|\bnremote|nine[-_]?remote|__9R_/i;
const AUTHOR = /decolua|9router/i;
// Upstream's default port. A 9Vibe host and a real 9remote on one machine must not share it
// (the host CLI kills whatever listens on its port at start). Ours is 2308.
const LEGACY_PORT = /\b2208\b/;

// Ordered: first matching class wins for a line (most specific first).
const CLASSES = [
  ["legacy-port", LEGACY_PORT],
  ["wire-protocol", /["'`]9remote-[a-z0-9-]*v\d["'`]|9remote-(?:tail-seal|session)/i],
  ["url-or-domain", /(?:https?:\/\/|\/\/)[^\s"'`]*9remote|9remote\.(?:cc|com|app|io|dev|net)|[a-z0-9-]+\.9remote\./i],
  ["state-dir", /[~$.]\/?\.9remote|["'`]\.9remote["'`]|\.9remote[/\\]|\bPATHS\b.*9remote/i],
  ["package-or-cli", /npm\s+(?:i|install|publish|run)[^\n]*9remote|npx\s+9remote|["'`]9remote["']\s*:|"name"\s*:\s*"9remote|\bbin\b[^\n]*9remote|\$\s*9remote\b/i],
  ["env-or-constant", /\b9REMOTE_[A-Z0-9_]+|\bNREMOTE_[A-Z0-9_]+|\bNINE_REMOTE|process\.env\.[A-Z_]*(?:9|N)REMOTE/i],
  ["i18n-or-ui-text", /\.json:|locales?[/\\]|["'`][^"'`\n]*9Remote[^"'`\n]*["'`]/],
  ["comment-or-doc", /^\s*(?:\/\/|\/\*|\*|#|<!--)|\.md:/],
];
const classify = (line, file) => {
  for (const [name, re] of CLASSES) if (re.test(line) || (name === "i18n-or-ui-text" && /locales?[/\\]/.test(file))) return name;
  return "other";
};

const results = [];
function walk(dir) {
  for (const name of readdirSync(dir)) {
    if (SKIP_DIRS.has(name)) continue;
    const full = path.join(dir, name);
    const st = statSync(full);
    if (st.isDirectory()) { walk(full); continue; }
    if (BINARY.test(name) || st.size > 2_000_000) continue;
    let text;
    try { text = readFileSync(full, "utf8"); } catch { continue; }
    const rel = path.relative(root, full);
    // File *names* can carry the brand too.
    if (BRAND.test(name)) results.push({ rel, line: 0, cls: "file-name", text: name });
    if (!BRAND.test(text) && !AUTHOR.test(text) && !LEGACY_PORT.test(text)) continue;
    const lines = text.split("\n");
    for (let i = 0; i < lines.length; i++) {
      const hit = BRAND.test(lines[i]) || LEGACY_PORT.test(lines[i]);
      if (!hit && !AUTHOR.test(lines[i])) continue;
      const cls = !hit ? "author-name" : classify(lines[i], rel);
      results.push({ rel, line: i + 1, cls, text: lines[i].trim().slice(0, 160) });
    }
  }
}
walk(path.resolve(root));

const allowed = (r) => allow.some((p) => r.rel === p || r.rel.startsWith(p.endsWith("/") ? p : p + "/") || r.rel === p);
const live = results.filter((r) => !allowed(r));
const by = (arr, key) => arr.reduce((m, r) => ((m[key(r)] = (m[key(r)] || 0) + 1), m), {});
const sortDesc = (o) => Object.entries(o).sort((a, b) => b[1] - a[1]);

const files = new Set(live.map((r) => r.rel));
const out = [];
out.push(`# De-branding scan`, ``, `Root: \`${path.resolve(root)}\``, `Allowed locations (not counted): ${allow.join(", ")}`, ``);
out.push(`**${live.length} occurrences in ${files.size} files** (${results.length - live.length} more in allowed locations).`, ``);
out.push(`## By class`, ``, `| class | count |`, `|---|---|`, ...sortDesc(by(live, (r) => r.cls)).map(([k, v]) => `| ${k} | ${v} |`), ``);
out.push(`## By top-level dir`, ``, `| dir | count |`, `|---|---|`, ...sortDesc(by(live, (r) => r.rel.split(path.sep)[0])).map(([k, v]) => `| ${k} | ${v} |`), ``);
out.push(`## Top 25 files`, ``, ...sortDesc(by(live, (r) => r.rel)).slice(0, 25).map(([k, v]) => `- ${v}  ${k}`), ``);

const section = (cls, title, limit) => {
  const rows = live.filter((r) => r.cls === cls);
  if (!rows.length) return;
  out.push(`## ${title} (${rows.length})`, ``);
  for (const r of rows.slice(0, limit)) out.push(`- \`${r.rel}:${r.line}\` ${r.text}`);
  if (rows.length > limit) out.push(`- ... ${rows.length - limit} more`);
  out.push(``);
};
section("legacy-port", "Upstream default port 2208 (must be 2308)", 60);
section("wire-protocol", "Wire protocol strings (must change on all clients together)", 40);
section("url-or-domain", "URLs and domains (need a decision, each is infrastructure)", 60);
section("state-dir", "On-disk state directory names", 40);
section("package-or-cli", "Package / CLI names", 40);
section("env-or-constant", "Env vars and constants", 40);
section("file-name", "File names containing the brand", 40);
section("author-name", "References to the upstream author", 40);

if (mdOut) { writeFileSync(mdOut, out.join("\n") + "\n"); console.log(`report -> ${mdOut}`); }
console.log(out.slice(0, 40).join("\n"));
