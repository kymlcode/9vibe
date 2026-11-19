// Flow-controlled file download (download:start with flow:true, download:ack): the sender keeps at most one window of bytes on the way.
// Why: socket buffers hide megabytes on a relay path, and everything in them sits in front of answers and pings.
//
// Run: node host/test/transferDownloadFlow.test.mjs
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { TransferManager } from "../features/fileExplorer/transfer/TransferManager.js";
import { FILE_TRANSFER } from "../lib/transportConstants.js";

let pass = 0, fail = 0;
const test = async (name, fn) => {
  try { await fn(); pass++; console.log(`  ok  ${name}`); } catch (e) { fail++; console.error(`  FAIL ${name}\n    ${e.message}`); }
};
const assert = (c, m) => { if (!c) throw new Error(m || "assertion failed"); };
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const WINDOW = FILE_TRANSFER.downloadWindowBytes;

const dir = fs.mkdtempSync(path.join(os.tmpdir(), "vibe9-dlflow-"));
const file = path.join(dir, "big.bin");
fs.writeFileSync(file, Buffer.alloc(WINDOW * 4 + 12345, 7));
process.on("exit", () => fs.rmSync(dir, { recursive: true, force: true }));

function rig() {
  const emitted = [];
  const frames = [];      // { offset, length }
  const socket = {
    data: { protocol: { sendBinary: (_ch, buf) => { const b = Buffer.from(buf.buffer, buf.byteOffset, buf.byteLength); frames.push({ offset: b.readUInt32LE(4), length: b.length - 8 }); return true; } } },
    emit: (ev, payload) => emitted.push({ ev, payload }),
  };
  const tx = new TransferManager(socket);
  const start = (payload) => new Promise((res) => tx.startDownload(payload, res));
  const sentBytes = () => frames.reduce((n, f) => n + f.length, 0);
  return { tx, start, frames, emitted, sentBytes };
}

await test("without flow control the whole file is sent at once (old clients, the web, are unchanged)", async () => {
  const { start, sentBytes, emitted } = rig();
  const ack = await start({ filePath: file });
  assert(ack.success && !ack.flow, `ack ${JSON.stringify(ack)}`);
  await sleep(300);
  assert(sentBytes() === fs.statSync(file).size, `sent ${sentBytes()}`);
  assert(emitted.some((e) => e.ev === "download:done"), "done");
});

await test("with flow:true the ack says so and no more than one window goes out before an acknowledgement", async () => {
  const { start, sentBytes } = rig();
  const ack = await start({ filePath: file, flow: true });
  assert(ack.success && ack.flow === true, `ack ${JSON.stringify(ack)}`);
  await sleep(300);
  const s = sentBytes();
  assert(s >= WINDOW && s < WINDOW + FILE_TRANSFER.chunkSize + 1, `sent ${s} bytes without any ack (window ${WINDOW})`);
});

await test("acknowledgements move the window forward until the file is complete, and download:done follows", async () => {
  const { tx, start, sentBytes, emitted } = rig();
  const ack = await start({ filePath: file, flow: true });
  const size = fs.statSync(file).size;
  for (let i = 0; i < 40 && !emitted.some((e) => e.ev === "download:done"); i++) {
    await sleep(30);
    tx.ackDownload({ downloadId: ack.downloadId, offset: sentBytes() });
  }
  assert(sentBytes() === size, `sent ${sentBytes()} of ${size}`);
  assert(emitted.some((e) => e.ev === "download:done"), "done");
});

await test("an acknowledgement never reaches beyond what was sent, and a smaller or bogus one changes nothing", async () => {
  const { tx, start, sentBytes } = rig();
  const ack = await start({ filePath: file, flow: true });
  await sleep(200);
  const before = sentBytes();
  tx.ackDownload({ downloadId: ack.downloadId, offset: 0 });
  tx.ackDownload({ downloadId: ack.downloadId, offset: -5 });
  tx.ackDownload({ downloadId: ack.downloadId, offset: NaN });
  tx.ackDownload({ downloadId: ack.downloadId, offset: "99999999" });
  tx.ackDownload(null);
  tx.ackDownload(undefined);
  tx.ackDownload({ downloadId: 999999, offset: 10 });
  await sleep(150);
  assert(sentBytes() === before, `bogus acks released data: ${before} -> ${sentBytes()}`);
  tx.ackDownload({ downloadId: ack.downloadId, offset: 1e15 });   // far beyond: counts as what was sent, not as credit for more
  await sleep(150);
  assert(sentBytes() <= before + WINDOW + FILE_TRANSFER.chunkSize, `an absurd ack opened more than one window: ${before} -> ${sentBytes()}`);
});

await test("a cancel stops the stream and the stall timer; nothing is sent after it", async () => {
  const { tx, start, sentBytes, emitted } = rig();
  const ack = await start({ filePath: file, flow: true });
  await sleep(150);
  await new Promise((r) => tx.cancelDownload({ downloadId: ack.downloadId }, r));
  const at = sentBytes();
  tx.ackDownload({ downloadId: ack.downloadId, offset: at });
  await sleep(150);
  assert(sentBytes() === at, "sent after cancel");
  assert(!emitted.some((e) => e.ev === "download:done" || e.ev === "download:error"), `events after cancel: ${JSON.stringify(emitted)}`);
});

await test("a client that stops acknowledging is dropped with download:error (no stream left open)", async () => {
  const saved = FILE_TRANSFER.downloadAckStallMs;
  FILE_TRANSFER.downloadAckStallMs = 120;
  try {
    const { start, emitted, tx } = rig();
    const ack = await start({ filePath: file, flow: true });
    await sleep(400);
    const err = emitted.find((e) => e.ev === "download:error");
    assert(err && err.payload.downloadId === ack.downloadId, `events: ${JSON.stringify(emitted)}`);
    assert(!tx._downloads.has(ack.downloadId), "download still registered");
  } finally { FILE_TRANSFER.downloadAckStallMs = saved; }
});

console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
