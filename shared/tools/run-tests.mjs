// Sandboxed runner for the host/ and web/ test files. Run from outside the tree.
// usage: node run-tests.mjs <root> <host|web> [--out results.json] [--timeout 90] [--only substr] [--include-e2e]
//
// Safety, because some upstream tests drive real tools:
//  * every test file gets a fresh temp HOME / VIBE9_HOME, so nothing lands in the real home;
//  * the child gets a MINIMAL environment (PATH, locale, temp dirs, VIBE9_*); no API keys, tokens
//    or proxy settings are inherited;
//  * tests whose name contains "e2e" (they start real claude/codex/pi CLIs) are skipped unless asked;
//  * VIBE9_WORKER_URL points at a dead loopback port, so nothing can reach a real backend;
//  * the whole process group is killed on timeout, and anything still running from the temp dir after
//    a test (a PTY daemon, say) is killed by that unique path.
import { spawn, spawnSync } from "node:child_process";
import { mkdtempSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import os from "node:os";
import path from "node:path";

const argv = process.argv.slice(2);
const [rootArg, suite] = argv;
const flag = (k) => { const i = argv.indexOf(k); return i > -1 ? argv[i + 1] : null; };
if (!rootArg || !["host", "web"].includes(suite)) {
  console.error("usage: node run-tests.mjs <root> <host|web> [--out file] [--timeout s] [--only substr] [--include-e2e]");
  process.exit(2);
}
const root = path.resolve(rootArg);
const cwd = path.join(root, suite);
const timeoutMs = Number(flag("--timeout") || 90) * 1000;
const only = flag("--only");
const wanted = flag("--files") ? new Set(flag("--files").split(",")) : null; // exact file names
const includeE2e = argv.includes("--include-e2e");
const outFile = flag("--out");

const all = readdirSync(path.join(cwd, "test")).filter((f) => f.endsWith(".test.mjs")).sort();
const skipped = includeE2e ? [] : all.filter((f) => /e2e/i.test(f));
const files = all.filter((f) => !skipped.includes(f) && (!only || f.includes(only)) && (!wanted || wanted.has(f)));

function killTree(child) { try { process.kill(-child.pid, "SIGKILL"); } catch { /* already gone */ } }

async function runOne(file) {
  const tmp = mkdtempSync(path.join(os.tmpdir(), "vibe9-rt-"));
  const env = {
    PATH: process.env.PATH, LANG: "en_US.UTF-8", LC_ALL: "en_US.UTF-8",
    HOME: tmp, USERPROFILE: tmp, TMPDIR: tmp, TMP: tmp, TEMP: tmp,
    // VIBE9_HOME is deliberately NOT set. The host's state dir defaults to $HOME/.9vibe, and many tests
    // set their own HOME and write fixtures to HOME/.9vibe/...; overriding the state dir here moved it away
    // from those fixtures and produced false failures (admissionGate: keys.json "missing" => everything admitted).
    VIBE9_WORKER_URL: "http://127.0.0.1:9",
    NREMOTE_WORKER_URL: "http://127.0.0.1:9", // same guard when this runner is pointed at an upstream copy
    VIBE9_AUTO_INTEGRATIONS: "0",
    NO_COLOR: "1", CI: "1",
  };
  const args = suite === "web" ? ["--import", "./test/loader-alias.mjs", `test/${file}`] : [`test/${file}`];
  const t0 = Date.now();
  return await new Promise((resolve) => {
    const child = spawn(process.execPath, args, { cwd, env, detached: true, stdio: ["ignore", "pipe", "pipe"] });
    let out = "";
    const keep = (d) => { out += d; if (out.length > 200_000) out = out.slice(-100_000); };
    child.stdout.on("data", keep); child.stderr.on("data", keep);
    let timedOut = false;
    const timer = setTimeout(() => { timedOut = true; killTree(child); }, timeoutMs);
    child.on("close", (code, signal) => {
      clearTimeout(timer);
      killTree(child);
      // Anything the test left running from its own temp dir (daemons, watchers).
      spawnSync("pkill", ["-9", "-f", "--", tmp], { stdio: "ignore" });
      try { rmSync(tmp, { recursive: true, force: true }); } catch { /* best effort */ }
      const clean = out.replace(/\x1b\[[0-9;]*m/g, "");
      resolve({ file, code: timedOut ? "timeout" : (code ?? signal), ms: Date.now() - t0, tail: clean.trim().split("\n").slice(-12).join("\n") });
    });
  });
}

const results = [];
for (const f of files) {
  const r = await runOne(f);
  results.push(r);
  process.stdout.write(r.code === 0 ? "." : "F");
}
console.log("");
const failed = results.filter((r) => r.code !== 0);
console.log(`${suite}: ${results.length - failed.length}/${results.length} files passed` +
  (skipped.length ? `, ${skipped.length} e2e skipped` : "") + `, ${(results.reduce((s, r) => s + r.ms, 0) / 1000).toFixed(1)}s`);
for (const r of failed) console.log(`  FAIL ${r.file} (exit ${r.code}, ${r.ms}ms)`);
if (outFile) writeFileSync(outFile, JSON.stringify({ suite, skipped, results: results.map(({ file, code, ms, tail }) => ({ file, code, ms, tail })) }, null, 1));
