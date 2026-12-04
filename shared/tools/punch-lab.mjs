// Puts a sandboxed host into the situation a hole punch is for (shared/protocol.md 1b), on one computer:
//   VIBE_PUNCH_LAB=<address of a network card> node shared/tools/run-with-host.mjs --backend -- sh -c 'cd ios/VibeDirect && swift test --filter testAHolePunch'
// - STUN servers on this computer: two honest ones for the host, three for the device that each claim another port (a phone network).
// - No ordinary link: the host neither tells its addresses nor takes any, except of a pair that met.
// - The router in front of the host: a packet from a port the host has not sent to yet does not get in.
// - Private addresses may be probed, which a real host never does.
// It changes the source while it is loaded, in the host's process only (recognised by its entry file). Never for a real host.
import assert from "node:assert/strict";
import dgram from "node:dgram";
import { registerHooks } from "node:module";

const lan = process.env.VIBE_PUNCH_LAB;
const HONEST = [23961, 23962];
const PHONE = [23971, 23972, 23973];

const changes = {
  "/host/transport/holePunch.js": [
    ['["192.168.0.0", 16], ', ""],
    ['["10.0.0.0", 8], ', ""],
    ['["172.16.0.0", 12],', ""],
    ["    this.sent++;\n", "    this.sent++;\n    (this.triedPorts ??= new Set()).add(port);\n"],
    ["    if (!this.peer) {\n", "    if (!this.triedPorts?.has(from.port)) return;\n    if (!this.peer) {\n"]
  ],
  "/host/transport/directLink.js": [
    ["const usableCandidate = (candidate) => {\n", 'const usableCandidate = (candidate) => {\n  if (!candidate.startsWith("candidate:1 1 UDP 1694498815 ")) return false;\n'],
    ["if (type === \"answer\") ", 'sdp = sdp.replace(/a=(end-of-)?candidate.*\\r\\n/g, "");\n        if (type === "answer") ']
  ],
  "/host/lib/transportConstants.js": [
    [/stunServers: \[[^\]]*\]/, `stunServers: ${JSON.stringify(HONEST.map((port) => ({ host: lan, port })))}`]
  ]
};

function stun(port, claim) {
  const socket = dgram.createSocket("udp4");
  socket.on("message", (request, from) => {
    if (request.length < 20 || request.readUInt16BE(0) !== 1) return;
    const answer = Buffer.alloc(32);
    answer.writeUInt16BE(0x0101, 0);
    answer.writeUInt16BE(12, 2);
    request.copy(answer, 4, 4, 20);
    answer.writeUInt16BE(0x0020, 20);
    answer.writeUInt16BE(8, 22);
    answer[25] = 1;
    answer.writeUInt16BE(claim(from.port) ^ 0x2112, 26);
    answer.writeUInt32BE((from.address.split(".").reduce((n, part) => n * 256 + Number(part), 0) ^ 0x2112a442) >>> 0, 28);
    socket.send(answer, from.port, from.address);
  });
  socket.bind(port, lan);
  socket.unref();
}

if (lan && process.argv[1]?.endsWith("index.js")) {
  assert.notEqual(process.env.PORT ?? "2308", "2308", "punch-lab: that is the real host's port");
  registerHooks({
    load(url, context, next) {
      const loaded = next(url, context);
      const file = Object.keys(changes).find((name) => url.endsWith(name));
      if (!file) return loaded;
      let source = String(loaded.source);
      for (const [from, to] of changes[file]) {
        const changed = source.replace(from, to);
        assert.notEqual(changed, source, `punch-lab: ${file} has changed, adapt ${from}`);
        source = changed;
      }
      return { ...loaded, source };
    }
  });
  for (const port of HONEST) stun(port, (own) => own);
  PHONE.forEach((port, index) => stun(port, (own) => Math.max(1024, own - 100 * (index + 1))));
}
