// Tests for Stage 4 host-side workspace layout & notes sync (policy + multi-device push).
import test from "node:test";
import assert from "node:assert/strict";
import { EventEmitter } from "node:events";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import {
  MAX_BLOCKS,
  MAX_NOTE_TEXT_CHARS,
  MAX_PAYLOAD_BYTES,
  SYNC_SCHEMA_VERSION,
  mergeWorkspaceDocuments,
  sanitizeWorkspaceDocument,
} from "../features/workspaceSync/workspaceSyncPolicy.js";
import { createWorkspaceSyncService } from "../features/workspaceSync/workspaceSyncSocket.js";

function makeDoc({ blocks, mode = "tabs", layoutUpdatedAt = 1000, blockTimestamps = {}, tombstones = {}, revision = 0 } = {}) {
  return {
    schemaVersion: SYNC_SCHEMA_VERSION,
    revision,
    layoutUpdatedAt,
    blockTimestamps,
    tombstones,
    workspace: {
      version: 1,
      mode,
      blocks,
      windows: blocks.map((b) => ({ id: b.id, frame: [[0.05, 0.05], [0.7, 0.6]], minimised: false })),
    },
  };
}

class FakePeer extends EventEmitter {
  constructor(deviceId) {
    super();
    this.connected = true;
    this.data = { auth: { deviceId } };
    this.outbound = [];
  }
  emit(event, ...args) {
    if (event === "workspace:updated") {
      this.outbound.push({ event, payload: args[0] });
      return true;
    }
    return super.emit(event, ...args);
  }
  call(event, payload) {
    return new Promise((resolve) => {
      super.emit(event, payload, (reply) => resolve(reply));
    });
  }
  disconnect() {
    this.connected = false;
    super.emit("disconnect");
  }
}

test("sanitizeWorkspaceDocument validates structure, caps sizes, and strips secondary-computer blocks", () => {
  const idA = "11111111-1111-1111-1111-111111111111";
  const idB = "22222222-2222-2222-2222-222222222222";
  const secondaryComputer = "99999999-9999-9999-9999-999999999999";

  const raw = makeDoc({
    blocks: [
      { id: idA, kind: { note: { title: "Ops", text: "Deploy checklist" } } },
      { id: idB, computerID: secondaryComputer, kind: { terminal: { sessionID: "remote-1" } } },
    ],
    layoutUpdatedAt: 2000,
  });

  const res = sanitizeWorkspaceDocument(raw, 2000);
  assert.equal(res.ok, true);
  assert.equal(res.doc.workspace.blocks.length, 1, "secondary-computer block stripped from host document");
  assert.equal(res.doc.workspace.blocks[0].id, idA);
  assert.equal(res.doc.workspace.blocks[0].kind.note.title, "Ops");
});

test("sanitizeWorkspaceDocument rejects malformed or oversized payloads", () => {
  assert.equal(sanitizeWorkspaceDocument(null).ok, false);
  assert.equal(sanitizeWorkspaceDocument({ workspace: null }).ok, false);
  assert.equal(sanitizeWorkspaceDocument({ schemaVersion: 99, workspace: { version: 1, blocks: [] } }).ok, false);
  assert.equal(sanitizeWorkspaceDocument({ schemaVersion: 1, workspace: { version: 99, blocks: [] } }).ok, false);

  const huge = makeDoc({
    blocks: [{ id: "11111111-1111-1111-1111-111111111111", kind: { note: { title: "Big", text: "x".repeat(MAX_PAYLOAD_BYTES + 1024) } } }],
  });
  const res = sanitizeWorkspaceDocument(huge);
  assert.equal(res.ok, false);
  assert.match(res.error, /exceeds/i);
});

test("sanitizeWorkspaceDocument enforces single desktop and max blocks limit", () => {
  const blocks = [];
  for (let i = 0; i < MAX_BLOCKS + 5; i++) {
    blocks.push({
      id: `00000000-0000-0000-0000-${String(i).padStart(12, "0")}`,
      kind: i < 2 ? { desktop: {} } : { note: { title: `N${i}`, text: "" } },
    });
  }
  const res = sanitizeWorkspaceDocument(makeDoc({ blocks }), 5000);
  assert.equal(res.ok, true);
  assert.equal(res.doc.workspace.blocks.length, MAX_BLOCKS);
  const desktops = res.doc.workspace.blocks.filter((b) => Object.prototype.hasOwnProperty.call(b.kind, "desktop"));
  assert.equal(desktops.length, 1, "at most one desktop per computer");
});

test("per-block LWW merge combines concurrent edits from two devices without data loss", () => {
  const note1 = "11111111-1111-1111-1111-111111111111";
  const note2 = "22222222-2222-2222-2222-222222222222";
  const port1 = "33333333-3333-3333-3333-333333333333";

  // Seed rev 1 with note1
  const seed = mergeWorkspaceDocuments(
    null,
    makeDoc({
      blocks: [{ id: note1, kind: { note: { title: "v1", text: "init" } } }],
      layoutUpdatedAt: 1000,
      blockTimestamps: { [note1]: 1000 },
    }),
    { baseRevision: 0, deviceId: "iphone-a", now: 1000 }
  );
  assert.equal(seed.ok, true);
  assert.equal(seed.doc.revision, 1);

  // Device A edits note1 AND adds note2 (rev 2)
  const afterA = mergeWorkspaceDocuments(
    seed.doc,
    makeDoc({
      blocks: [
        { id: note1, kind: { note: { title: "v2-A", text: "from A" } } },
        { id: note2, kind: { note: { title: "A-only", text: "keep me" } } },
      ],
      layoutUpdatedAt: 2000,
      blockTimestamps: { [note1]: 2000, [note2]: 2000 },
    }),
    { baseRevision: 1, deviceId: "iphone-a", now: 2000 }
  );
  assert.equal(afterA.doc.revision, 2);

  // Device B (still on baseRevision 1!) edited note1 LATER (ts 3000) AND added port1 (ts 2500)
  const afterB = mergeWorkspaceDocuments(
    afterA.doc,
    makeDoc({
      blocks: [
        { id: note1, kind: { note: { title: "v3-B", text: "newer B" } } },
        { id: port1, kind: { port: { number: 5173, path: "/ui" } } },
      ],
      mode: "tiled",
      layoutUpdatedAt: 3000,
      blockTimestamps: { [note1]: 3000, [port1]: 2500 },
    }),
    { baseRevision: 1, deviceId: "ipad-b", now: 3000 }
  );

  assert.equal(afterB.ok, true);
  assert.equal(afterB.merged, true);
  assert.equal(afterB.doc.revision, 3);
  assert.equal(afterB.doc.workspace.mode, "tiled", "newer layoutUpdatedAt wins mode");
  const byId = new Map(afterB.doc.workspace.blocks.map((b) => [b.id, b]));
  assert.equal(byId.size, 3, "both devices' new blocks survive");
  assert.equal(byId.get(note1).kind.note.title, "v3-B", "newer edit wins per block");
  assert.equal(byId.get(note2).kind.note.title, "A-only", "Device A's new note preserved");
  assert.equal(byId.get(port1).kind.port.number, 5173, "Device B's new port block preserved");
});

test("tombstone deletion beats older edit, while strictly newer edit wins over older tombstone", () => {
  const note1 = "11111111-1111-1111-1111-111111111111";
  const term1 = "44444444-4444-4444-4444-444444444444";

  const seed = mergeWorkspaceDocuments(
    null,
    makeDoc({
      blocks: [
        { id: term1, kind: { terminal: { sessionID: "s1" } } },
        { id: note1, kind: { note: { title: "Temp", text: "x" } } },
      ],
      layoutUpdatedAt: 1000,
      blockTimestamps: { [term1]: 1000, [note1]: 1000 },
    }),
    { baseRevision: 0, deviceId: "dev-a", now: 1000 }
  ).doc;

  // Device A deletes note1 at ts=2000
  const deleted = mergeWorkspaceDocuments(
    seed,
    makeDoc({
      blocks: [{ id: term1, kind: { terminal: { sessionID: "s1" } } }],
      layoutUpdatedAt: 2000,
      blockTimestamps: { [term1]: 1000 },
      tombstones: { [note1]: 2000 },
    }),
    { baseRevision: 1, deviceId: "dev-a", now: 2000 }
  ).doc;

  // Stale Device B still has note1 edited at ts=1500 -> deletion at 2000 wins
  const staleRes = mergeWorkspaceDocuments(
    deleted,
    makeDoc({
      blocks: [
        { id: term1, kind: { terminal: { sessionID: "s1" } } },
        { id: note1, kind: { note: { title: "Stale edit", text: "old" } } },
      ],
      layoutUpdatedAt: 1500,
      blockTimestamps: { [term1]: 1000, [note1]: 1500 },
    }),
    { baseRevision: 1, deviceId: "dev-b", now: 2500 }
  );
  assert.equal(staleRes.doc.workspace.blocks.length, 1);
  assert.equal(staleRes.doc.workspace.blocks[0].id, term1);
  assert.equal(staleRes.changed, false, "no semantic change when stale edit loses to tombstone");

  // Device C edited note1 at ts=3000 (> tombstone 2000) -> edit wins
  const newerRes = mergeWorkspaceDocuments(
    deleted,
    makeDoc({
      blocks: [
        { id: term1, kind: { terminal: { sessionID: "s1" } } },
        { id: note1, kind: { note: { title: "Rescued", text: "newer" } } },
      ],
      layoutUpdatedAt: 3000,
      blockTimestamps: { [term1]: 1000, [note1]: 3000 },
    }),
    { baseRevision: 1, deviceId: "dev-c", now: 3000 }
  );
  assert.equal(newerRes.changed, true);
  assert.equal(newerRes.doc.workspace.blocks.length, 2);
  assert.equal(newerRes.doc.workspace.blocks.find((b) => b.id === note1).kind.note.title, "Rescued");
});

test("workspaceSyncSocket persists atomically to disk, broadcasts only to other admitted peers, and cleans up on disconnect", async () => {
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "9vibe-ws-sync-"));
  const filePath = path.join(tmpDir, "workspace-layout.json");
  try {
    const peers = new Set();
    let clock = 10_000;
    const svc = createWorkspaceSyncService({ filePath, peers, now: () => (clock += 100) });

    const peerA = new FakePeer("ios-phone-a");
    const peerB = new FakePeer("ios-ipad-b");
    const unadmittedPeer = new FakePeer("ios-unapproved"); // NEVER passed to setupHandlers

    svc.setupHandlers(peerA);
    svc.setupHandlers(peerB);

    // Initial get returns empty
    const empty = await peerA.call("workspace:get", {});
    assert.equal(empty.ok, true);
    assert.equal(empty.exists, false);
    assert.equal(empty.revision, 0);

    // Peer A saves a workspace with a Note
    const noteId = "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa";
    const pushA = await peerA.call("workspace:set", {
      baseRevision: 0,
      doc: makeDoc({
        blocks: [{ id: noteId, kind: { note: { title: "Sync test", text: "Hello iPad" } } }],
        layoutUpdatedAt: 10_100,
        blockTimestamps: { [noteId]: 10_100 },
      }),
    });
    assert.equal(pushA.ok, true);
    assert.equal(pushA.changed, true);
    assert.equal(pushA.revision, 1);

    // Peer A did NOT get echoed back; Peer B DID receive workspace:updated; unadmittedPeer got NOTHING.
    assert.equal(peerA.outbound.length, 0, "sender should not receive its own broadcast echo");
    assert.equal(peerB.outbound.length, 1, "other admitted peer receives live push");
    assert.equal(peerB.outbound[0].payload.revision, 1);
    assert.equal(peerB.outbound[0].payload.originDeviceId, "ios-phone-a");
    assert.equal(peerB.outbound[0].payload.doc.workspace.blocks[0].kind.note.text, "Hello iPad");
    assert.equal(unadmittedPeer.outbound.length, 0, "unadmitted socket must never receive workspace updates");

    // Re-pushing the exact same document produces no change & no duplicate broadcast
    const dup = await peerA.call("workspace:set", {
      baseRevision: 1,
      doc: pushA.doc,
    });
    assert.equal(dup.ok, true);
    assert.equal(dup.changed, false);
    assert.equal(dup.revision, 1);
    assert.equal(peerB.outbound.length, 1, "no redundant broadcast when unchanged");

    // Peer B disconnects -> removed from peer registry
    peerB.disconnect();
    assert.equal(peers.has(peerB), false);

    // Fresh service instance reloads persisted document from disk cleanly
    const svcReloaded = createWorkspaceSyncService({ filePath, peers: new Set() });
    const peerC = new FakePeer("ios-mac-c");
    svcReloaded.setupHandlers(peerC);
    const loaded = await peerC.call("workspace:get", {});
    assert.equal(loaded.ok, true);
    assert.equal(loaded.exists, true);
    assert.equal(loaded.revision, 1);
    assert.equal(loaded.doc.workspace.blocks[0].kind.note.text, "Hello iPad");

    // Malformed payload rejected cleanly without throwing
    const bad = await peerC.call("workspace:set", "not-an-object");
    assert.equal(bad.ok, false);
  } finally {
    fs.rmSync(tmpDir, { recursive: true, force: true });
  }
});

test("sanitizeWorkspaceDocument clamps overly long note fields safely", () => {
  const res = sanitizeWorkspaceDocument(
    makeDoc({
      blocks: [
        {
          id: "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb",
          kind: { note: { title: "t".repeat(500), text: "a".repeat(MAX_NOTE_TEXT_CHARS + 500) } },
        },
      ],
    }),
    5000
  );
  assert.equal(res.ok, true);
  assert.equal(res.doc.workspace.blocks[0].kind.note.title.length, 200);
  assert.equal(res.doc.workspace.blocks[0].kind.note.text.length, MAX_NOTE_TEXT_CHARS);
});
