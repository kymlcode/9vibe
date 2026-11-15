// readFile / readMedia / readImage on something that is not a regular file (a named pipe, a device) must be refused,
// not read: the handlers trust stat.size (0 for these) and then readFileSync until EOF, which never comes, so the
// whole host (one event loop) stops answering. getFiles lists such entries with `size: null` and type "file", so a
// phone that taps one reaches this. Each case runs in a child process with a hard timeout because the failure mode
// is a synchronous block that no in-process timer can interrupt.
import { test, after } from "node:test";
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdtempSync, writeFileSync, mkdirSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { pathToFileURL } from "node:url";

// No named pipes on Windows: nothing to test there.
const skip = process.platform === "win32" ? "no mkfifo on Windows" : false;
const home = mkdtempSync(join(tmpdir(), "vibe9-fnr-"));
after(() => rmSync(home, { recursive: true, force: true }));    // also when run by hand, not only under the runner's temp dir
const dir = join(home, "work");
mkdirSync(dir);
const fifo = join(dir, "pipe");
if (!skip) assert.equal(spawnSync("mkfifo", [fifo]).status, 0, "mkfifo");
writeFileSync(join(dir, "plain.txt"), "hello");
const handlerUrl = pathToFileURL(join(import.meta.dirname, "../features/fileExplorer/handlers/FileHandler.js")).href;

function call(event, filePath) {
  const script = `
    import { setupFileHandlers } from ${JSON.stringify(handlerUrl)};
    import { EventEmitter } from "node:events";
    const handlers = {};
    const socket = Object.assign(new EventEmitter(), { emit() { return true; }, data: {}, id: "t", handshake: { auth: {} } });
    const on = socket.on.bind(socket);
    socket.on = (e, fn) => { handlers[e] = fn; return on(e, fn); };
    setupFileHandlers(socket);
    const reply = await new Promise((resolve) => handlers[${JSON.stringify(event)}]({ filePath: ${JSON.stringify(filePath)} }, resolve));
    process.stdout.write(JSON.stringify({ success: reply.success, error: reply.error ?? null }));
    process.exit(0);
  `;
  const r = spawnSync(process.execPath, ["--input-type=module", "-e", script], {
    env: { PATH: process.env.PATH, HOME: home, USERPROFILE: home }, timeout: 8000, killSignal: "SIGKILL", encoding: "utf8"
  });
  if (r.error || r.signal) return { blocked: true, detail: String(r.error?.code || r.signal) };
  return { blocked: false, status: r.status, ...JSON.parse(r.stdout || "{}"), stderr: r.stderr.slice(0, 300) };
}

for (const event of ["readFile", "readMedia", "readImage"]) {
  test(`${event} refuses a named pipe instead of blocking the host`, { skip }, () => {
    const r = call(event, fifo);
    assert.equal(r.blocked, false, `the host blocked reading a FIFO through ${event} (${r.detail})`);
    assert.equal(r.success, false);
    assert.equal(r.error, "Not a regular file");
  });
}

test("a regular file is still read (control)", { skip }, () => {
  const r = call("readFile", join(dir, "plain.txt"));
  assert.equal(r.blocked, false);
  assert.equal(r.success, true, JSON.stringify(r));
});

test("a directory is still refused (it was before this change too: EISDIR; this only checks nothing broke)", { skip }, () => {
  const r = call("readFile", dir);
  assert.equal(r.blocked, false);
  assert.equal(r.success, false);
});
