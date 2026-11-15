// The sandbox must be able to get rid of a host that does not answer signals. A host stuck in a synchronous read (a pipe,
// /dev/random) never handles SIGTERM, and `pkill -f <HOME>` matches command lines while the host's HOME is in its
// environment, so such a host used to survive cleanup() and keep the sandbox port. SIGSTOP stands in for "stuck".
// Run: node shared/tools/sandbox-cleanup.test.mjs      (starts a sandboxed host on port 2396, loopback only)
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { createSandbox, portInUse } from "./lib/sandbox.mjs";

const PORT = 2396;
const pidOnPort = () => Number(spawnSync("lsof", ["-nP", "-ti", `TCP:${PORT}`, "-sTCP:LISTEN"]).stdout.toString().trim().split("\n")[0]) || null;
const alive = (pid) => { try { process.kill(pid, 0); return true; } catch { return false; } };

const sb = createSandbox({ port: PORT });
let pid = null;
try {
  sb.startHost();
  assert.ok(await sb.waitHealthy(), "the sandboxed host came up");
  pid = pidOnPort();
  assert.ok(pid, "the host listens on the sandbox port");
  process.kill(pid, "SIGSTOP");                       // an unresponsive host: pending SIGTERM is never delivered
} finally {
  sb.cleanup();
}
await new Promise((r) => setTimeout(r, 500));
const left = sb.leftovers();
const stuck = pid && alive(pid);
if (stuck) try { process.kill(pid, "SIGKILL"); } catch { /* gone */ }   // never leave the test's own mess behind
assert.equal(stuck, false, "the unresponsive host is dead after cleanup()");
assert.equal(left.portListening, false, "the sandbox port is free again");
assert.equal(left.dirExists, false, "the sandbox directory is gone");
assert.equal(portInUse(PORT), false);
console.log("sandbox cleanup removes an unresponsive host: ok");
