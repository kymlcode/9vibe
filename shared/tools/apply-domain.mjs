// Swaps the 9vibe.invalid placeholder host for the real domain and fixes bundle ids.
// Dry-run unless --apply.  usage: node apply-domain.mjs <root> <domain> [--apply]   (run from outside the tree)
// Protected on purpose (left as placeholders):
//   * GitHub owner slot:  <anything>/9vibe.invalid/9vibe  and  9vibe.invalid\/9vibe  (not our domain; org name undecided)
//   * VAPID contact:      mailto:admin@9vibe.invalid       (needs a real mailbox first)
import { readdirSync, readFileSync, statSync, writeFileSync } from "node:fs";
import path from "node:path";

const [rootArg, domain] = process.argv.slice(2);
const apply = process.argv.includes("--apply");
if (!rootArg || !domain || !/^[a-z0-9.-]+\.[a-z]{2,}$/.test(domain)) {
  console.error("usage: node apply-domain.mjs <root> <domain> [--apply]"); process.exit(2);
}
const root = path.resolve(rootArg);
const DIRS = ["host", "web", "desktop", "scripts"];
const SKIP = new Set(["node_modules", ".git", ".next", ".open-next", "dist", "target"]);
const BINARY = /\.(png|jpe?g|gif|webp|ico|icns|woff2?|ttf|otf|mp4|mov|zip|gz|wasm|bin|pdf|dmg|exe|node)$/i;

const MASKS = [
  [/9vibe\.invalid(\\?\/9vibe)/g, "\u0001GH$1"],       // github.com/9vibe.invalid/9vibe, repos/9vibe.invalid\/9vibe
  [/mailto:admin@9vibe\.invalid/g, "\u0001MAILTO"],
];
const UNMASK = [[/\u0001GH/g, "9vibe.invalid"], [/\u0001MAILTO/g, "mailto:admin@9vibe.invalid"]];
const BUNDLE = [[/\bapp\.9vibe\.(desktop|agent|chromeshell)\b/g, "cc.9vibe.$1"]];

const stats = { domain: 0, bundle: 0, protectedHits: 0 };
const changed = [];
function run(full) {
  let text; try { text = readFileSync(full, "utf8"); } catch { return; }
  let out = text;
  for (const [re, to] of MASKS) { stats.protectedHits += (out.match(re) || []).length; out = out.replace(re, to); }
  stats.domain += (out.match(/9vibe\.invalid/g) || []).length;
  out = out.replace(/9vibe\.invalid/g, domain);
  for (const [re, to] of UNMASK) out = out.replace(re, to);
  for (const [re, to] of BUNDLE) { stats.bundle += (out.match(re) || []).length; out = out.replace(re, to); }
  if (out === text) return;
  changed.push(path.relative(root, full));
  if (apply) writeFileSync(full, out);
}
function walk(dir) {
  for (const n of readdirSync(dir)) {
    if (SKIP.has(n)) continue;
    const f = path.join(dir, n); const st = statSync(f);
    if (st.isDirectory()) walk(f); else if (!BINARY.test(n) && st.size < 2_000_000) run(f);
  }
}
for (const d of DIRS) walk(path.join(root, d));
console.log(apply ? "APPLIED" : "DRY RUN (nothing written)");
console.log(`files: ${changed.length} | domain swaps: ${stats.domain} | bundle-id swaps: ${stats.bundle} | protected placeholders kept: ${stats.protectedHits}`);
