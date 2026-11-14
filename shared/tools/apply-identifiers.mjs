// Second de-branding pass: identifiers the first scan could not see, plus the default port.
// Dry-run unless --apply.  usage: node apply-identifiers.mjs <root> [--apply]   (run from outside the tree)
//
// Why these matter: 9Vibe and a real 9remote install on the same machine would otherwise share
// the same env var, the same OpenCode plugin file name, the same JS global in the desktop shell
// and, worst, the same port (the host CLI runs `lsof -ti:<port> | xargs kill -9` at start).
//
// Not touched on purpose: gitbook/ and host/README.md (docs phase), Cargo.lock / package-lock.json,
// the Rust crate names (nine_remote_desktop_lib / nine-remote-desktop: rename needs `cargo check`,
// and Rust is not installed here; do it in the desktop phase).
import { readdirSync, readFileSync, statSync, writeFileSync } from "node:fs";
import path from "node:path";

const root = process.argv[2];
const apply = process.argv.includes("--apply");
if (!root) { console.error("usage: node apply-identifiers.mjs <root> [--apply]"); process.exit(2); }

const NEW_PORT = "2308";
const DIRS = ["host", "web", "desktop", "scripts"];
const SKIP_DIRS = new Set(["node_modules", ".git", ".next", ".open-next", "dist", "target"]);
const SKIP_FILES = new Set(["host/README.md", "desktop/src-tauri/Cargo.lock", "package-lock.json"]);
const BINARY = /\.(png|jpe?g|gif|webp|ico|icns|woff2?|ttf|otf|mp4|mov|zip|gz|wasm|bin|pdf|dmg|exe|node)$/i;

const RULES = [
  ["env NINE_REMOTE_*", /NINE_REMOTE_/g, "VIBE9_"],
  ["opencode plugin nineRemoteNotify", /nineRemoteNotify/g, "vibe9Notify"],
  ["zsh fn NineRemoteOsc7", /NineRemoteOsc7/g, "Vibe9Osc7"],
  ["desktop global __9R_DESKTOP__", /__9R_DESKTOP__/g, "__VIBE9_DESKTOP__"],
  // Found by the extended scan. Kept distinct from the host's VIBE9_ENV: upstream used two separate
  // variables (NREMOTE_ENV for the host, NINEREMOTE_ENV for the Tauri shell), and merging them would
  // make one flag flip both.
  ["tauri env NINEREMOTE_ENV", /NINEREMOTE_ENV/g, "VIBE9_TAURI_ENV"],
  ["chromeShell env NINEREMOTE_WEB_URL", /NINEREMOTE_WEB_URL/g, "VIBE9_WEB_URL"],
  ["page globals __9r_*", /__9r_/g, "__vibe9_"],
  // 22080 is the "lookalike of the port" fixture in originGuard.test.mjs; keep it a lookalike of the NEW port.
  ["port lookalike 22080", /\b22080\b/g, "23080"],
  ["port 2208", /\b2208\b/g, NEW_PORT],
];

const perRule = Object.fromEntries(RULES.map(([n]) => [n, 0]));
const changed = [];
const portLines = [];

function run(full) {
  const rel = path.relative(root, full).split(path.sep).join("/");
  if (SKIP_FILES.has(rel)) return;
  let text;
  try { text = readFileSync(full, "utf8"); } catch { return; }
  let out = text;
  for (const [name, re, to] of RULES) {
    const n = (out.match(re) || []).length;
    if (n) { perRule[name] += n; out = out.replace(re, to); }
  }
  if (out === text) return;
  changed.push(rel);
  const a = text.split("\n"), b = out.split("\n");
  for (let i = 0; i < a.length; i++) {
    if (a[i] !== b[i] && /\b2208\b|\b22080\b/.test(a[i])) portLines.push(`${rel}:${i + 1}  ${a[i].trim().slice(0, 110)}`);
  }
  if (apply) writeFileSync(full, out);
}
function walk(dir) {
  for (const n of readdirSync(dir)) {
    if (SKIP_DIRS.has(n)) continue;
    const f = path.join(dir, n); const st = statSync(f);
    if (st.isDirectory()) walk(f); else if (!BINARY.test(n) && st.size < 2_000_000) run(f);
  }
}
for (const d of DIRS) walk(path.join(root, d));

console.log(apply ? "APPLIED" : "DRY RUN (nothing written)");
console.log(`files changed: ${changed.length}`);
for (const [k, v] of Object.entries(perRule)) console.log(`  ${String(v).padStart(4)}  ${k}`);
console.log(`\nevery line where the port changes (${portLines.length}):`);
for (const l of portLines) console.log("  " + l);
