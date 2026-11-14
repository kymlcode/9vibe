// Start a sandboxed REAL host and keep it running, so a client under development (the Swift app, a spike) can
// connect to it. Everything is the same as in e2e-sandbox.mjs: temp HOME, remote off, no tunnel, dead worker URL.
// usage: node shared/tools/sandbox-host.mjs [--port 2399]
//   prints ONE json line when ready:  {"ready":true,"url":...,"head":...,"tail":...,"hostX25519":...,"hostEd25519":...,"workdir":...}
//   stops (and removes everything) on SIGINT / SIGTERM / stdin close. On exit it reports whether the real home changed.
import { HEAD, TAIL, createSandbox } from "./lib/sandbox.mjs";

const argv = process.argv.slice(2);
const i = argv.indexOf("--port");
const port = i > -1 ? Number(argv[i + 1]) : 2399;

let sb;
try { sb = createSandbox({ port }); } catch (e) { console.error(e.message); process.exit(2); }

let done = false;
function stop(code = 0) {
  if (done) return;
  done = true;
  sb.cleanup();
  const changed = sb.verifyRealHome();
  const left = sb.leftovers();
  console.error(JSON.stringify({ stopped: true, realHomeChanged: changed, dirRemoved: !left.dirExists, portFree: !left.portListening }));
  process.exit(changed.length || left.dirExists || left.portListening ? 1 : code);
}
for (const sig of ["SIGINT", "SIGTERM", "SIGHUP"]) process.on(sig, () => stop(0));
process.stdin.on("end", () => stop(0));
process.stdin.resume();

sb.startHost();
if (!(await sb.waitHealthy())) { console.error("host did not come up:\n" + sb.hostLog.slice(-600)); stop(1); }
console.log(JSON.stringify({ ready: true, url: sb.URL, head: HEAD, tail: TAIL, hostX25519: sb.XRAW, hostEd25519: sb.EDRAW, workdir: sb.WORKDIR }));
