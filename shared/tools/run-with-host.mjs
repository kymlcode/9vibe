// Run any command against a sandboxed REAL host, then tear everything down.
// usage: node shared/tools/run-with-host.mjs [--port 2399] [--backend] -- <command> [args...]
//   --backend  also run the self-hosted backend (backend/, in-memory SQLite; VIBE9_SANDBOX_STUB=1 picks the old stand-in) and turn the host's remote access ON against it (no tunnel, nothing leaves
//              this machine); adds VIBE_BACKEND_URL. The backend is told the host's own local URL as its "tunnel".
// The command inherits these variables:
//   VIBE_HOST_URL  VIBE_HEAD  VIBE_TAIL  VIBE_HOST_X25519 (raw 32 bytes, base64)  VIBE_HOST_ED25519  VIBE_WORKDIR
// Exit code = the command's, or 1 if the sandbox could not be cleaned or the real home changed.
import { spawn } from "node:child_process";
import { HEAD, TAIL, createSandbox } from "./lib/sandbox.mjs";

const argv = process.argv.slice(2);
const dash = argv.indexOf("--");
if (dash < 0 || dash === argv.length - 1) { console.error("usage: run-with-host.mjs [--port N] -- <command> [args]"); process.exit(2); }
const pi = argv.indexOf("--port");
const port = pi > -1 && pi < dash ? Number(argv[pi + 1]) : 2399;
const withBackend = argv.slice(0, dash).includes("--backend");
const cmd = argv.slice(dash + 1);

let sb;
try { sb = createSandbox({ port, backend: withBackend }); } catch (e) { console.error(e.message); process.exit(2); }

let childCode = 1;
try {
  if (withBackend) await sb.startBackend();
  sb.startHost();
  if (!(await sb.waitHealthy())) { console.error("host did not come up:\n" + sb.hostLog.slice(-600)); throw new Error("host down"); }
  if (withBackend) await sb.publishSession();
  const env = { ...process.env, VIBE_HOST_URL: sb.URL, VIBE_HEAD: HEAD, VIBE_TAIL: TAIL, VIBE_HOST_X25519: sb.XRAW, VIBE_HOST_ED25519: sb.EDRAW, VIBE_WORKDIR: sb.WORKDIR,
    ...(withBackend ? { VIBE_BACKEND_URL: sb.BACKEND_URL } : {}) };
  childCode = await new Promise((resolve) => {
    const child = spawn(cmd[0], cmd.slice(1), { env, stdio: "inherit" });
    child.on("exit", (code, sig) => resolve(code ?? (sig ? 1 : 0)));
    child.on("error", (e) => { console.error("cannot start command:", e.message); resolve(127); });
  });
} catch (e) {
  if (e.message !== "host down") console.error(e);
} finally {
  sb.cleanup();
}
const changed = sb.verifyRealHome();
const left = sb.leftovers();
const clean = changed.length === 0 && !left.dirExists && !left.portListening;
console.error(`\n[sandbox] command exit ${childCode}; real home unchanged: ${changed.length === 0}${changed.length ? " (" + changed.join(", ") + ")" : ""}; sandbox removed: ${!left.dirExists}; port free: ${!left.portListening}`);
process.exit(childCode !== 0 ? childCode : clean ? 0 : 1);
