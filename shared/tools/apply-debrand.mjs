// Applies the de-branding rules (done 2026-11-13, kept for a future upstream import). Dry-run unless --apply.
// usage: node apply-debrand.mjs <root> [--apply]     (run from outside the tree)
// Only touches: host web desktop scripts + root package.json/.gitignore/eslint.config.mjs.
// Deliberately NOT touched: gitbook/ and host/README.md (docs phase), LICENSE, NOTICE, docs/, shared/.
import { readdirSync, readFileSync, statSync, writeFileSync } from "node:fs";
import path from "node:path";

const root = process.argv[2];
const apply = process.argv.includes("--apply");
if (!root) { console.error("usage: node apply-debrand.mjs <root> [--apply]"); process.exit(2); }

const TARGET_DIRS = ["host", "web", "desktop", "scripts"];
const TARGET_FILES = ["package.json", ".gitignore", "eslint.config.mjs"];
const SKIP_DIRS = new Set(["node_modules", ".git", ".next", ".open-next", "dist", "target"]);
const SKIP_FILES = new Set(["host/README.md"]);
const BINARY = /\.(png|jpe?g|gif|webp|ico|icns|woff2?|ttf|otf|mp4|mov|zip|gz|wasm|bin|pdf|dmg|exe|node)$/i;

// Placeholder owner/host that can never resolve or exist (RFC 2606 `.invalid`; GitHub names cannot contain dots).
// Ordered: specific before generic.
const RULES = [
  ["github-repo (plain)", /decolua\/9remote/g, "9vibe.invalid/9vibe"],
  ["github-repo (regex-escaped)", /decolua\\\/9remote/g, "9vibe.invalid\\/9vibe"],
  ["bundle id", /\bcc\.9remote\./g, "app.9vibe."],
  ["pages.dev project", /9remote-docs\.pages\.dev/g, "9vibe-docs.invalid"],
  ["domain 9remote.cc", /9remote\.cc/g, "9vibe.invalid"],
  ["legacy env prefix", /\bNREMOTE_/g, "VIBE9_"],
  ["legacy lowercase prefix", /\bnremote-/g, "vibe9-"],
  ["brand UPPER", /9REMOTE/g, "9VIBE"],
  ["brand Title", /9Remote/g, "9Vibe"],
  ["brand lower", /9remote/g, "9vibe"],
];

const perRule = Object.fromEntries(RULES.map(([n]) => [n, 0]));
const touched = [];
const sample = [];

function processFile(full) {
  const rel = path.relative(root, full).split(path.sep).join("/");
  if (SKIP_FILES.has(rel)) return;
  let text;
  try { text = readFileSync(full, "utf8"); } catch { return; }
  let out = text;
  for (const [name, re, to] of RULES) {
    const n = (out.match(re) || []).length;
    if (!n) continue;
    perRule[name] += n;
    out = out.replace(re, to);
  }
  if (out === text) return;
  touched.push(rel);
  if (sample.length < 12) {
    const i = text.split("\n").findIndex((l, k) => l !== out.split("\n")[k]);
    sample.push(`${rel}:${i + 1}\n  - ${text.split("\n")[i].trim().slice(0, 140)}\n  + ${out.split("\n")[i].trim().slice(0, 140)}`);
  }
  if (apply) writeFileSync(full, out);
}

function walk(dir) {
  for (const name of readdirSync(dir)) {
    if (SKIP_DIRS.has(name)) continue;
    const full = path.join(dir, name);
    const st = statSync(full);
    if (st.isDirectory()) { walk(full); continue; }
    if (BINARY.test(name) || st.size > 2_000_000) continue;
    processFile(full);
  }
}

for (const d of TARGET_DIRS) walk(path.join(root, d));
for (const f of TARGET_FILES) { try { processFile(path.join(root, f)); } catch {} }

console.log(apply ? "APPLIED" : "DRY RUN (no files written)");
console.log(`files changed: ${touched.length}`);
for (const [k, v] of Object.entries(perRule)) console.log(`  ${String(v).padStart(5)}  ${k}`);
console.log("\nsamples:\n" + sample.join("\n"));
