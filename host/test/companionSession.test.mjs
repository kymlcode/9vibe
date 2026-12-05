import { describe, it, after } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { setupSessionHandlers } from "../features/terminal/handlers/SessionHandler.js";
import { buildSessionMetadata } from "../features/terminal/ptyHelper.js";
import { resolveSessionConversation, ensureTerminalAgentRunning } from "../features/terminal/sessionMode.js";

function createFakeSocket() {
  const handlers = new Map();
  return {
    on(event, fn) { handlers.set(event, fn); },
    emit() {},
    invoke(event, payload) {
      return new Promise((resolve, reject) => {
        const fn = handlers.get(event);
        if (!fn) return reject(new Error(`No handler for ${event}`));
        const done = (v) => resolve(v);
        Promise.resolve(event === "getSessions" ? fn(done) : fn(payload, done)).catch(reject);
      });
    }
  };
}

const tick = () => new Promise((r) => setTimeout(r, 3));
const dir = fs.mkdtempSync(path.join(os.tmpdir(), "9vibe-companion-"));
const sessions = new Map();
const socket = createFakeSocket();
setupSessionHandlers(socket, null, sessions, new Map(), {}, []);

async function create(payload) {
  await tick(); // session ids are millisecond stamps
  return socket.invoke("createSession", { name: "T", cwd: dir, ...payload });
}

after(async () => {
  for (const id of [...sessions.keys()]) await socket.invoke("deleteSession", id);
});

describe("companion sessions (the shell under a conversation)", () => {
  it("is listed with the session it belongs to and persisted with it", async () => {
    const parent = await create({ agent: "claude-ui" });
    assert.equal(parent.success, true, JSON.stringify(parent));
    const shell = await create({ companionOf: parent.sessionId });
    assert.equal(shell.success, true, JSON.stringify(shell));

    const list = await socket.invoke("getSessions");
    assert.equal(list.find((s) => s.id === shell.sessionId)?.companionOf, parent.sessionId);
    assert.equal(list.find((s) => s.id === parent.sessionId)?.companionOf, null);
    assert.equal(buildSessionMetadata(sessions.get(shell.sessionId), shell.sessionId).companionOf, parent.sessionId);
    assert.equal("companionOf" in buildSessionMetadata(sessions.get(parent.sessionId), parent.sessionId), false);
  });

  it("refuses a companion of nothing, of a companion, or one that runs an agent", async () => {
    const parent = await create({});
    const shell = await create({ companionOf: parent.sessionId });
    const before = sessions.size;
    for (const bad of [{ companionOf: "session-0" }, { companionOf: shell.sessionId }, { companionOf: "" }, { companionOf: 7 },
      { companionOf: parent.sessionId, agent: "claude" }, { companionOf: parent.sessionId, replaces: parent.sessionId }]) {
      const r = await create(bad);
      assert.equal(r.success, false, JSON.stringify(bad));
    }
    assert.equal(sessions.size, before);
  });

  it("is closed together with its session", async () => {
    const parent = await create({});
    const shell = await create({ companionOf: parent.sessionId });
    const other = await create({});
    const r = await socket.invoke("deleteSession", parent.sessionId);
    assert.equal(r.success, true);
    assert.equal(sessions.has(shell.sessionId), false, "the companion must go with its session");
    assert.equal(sessions.has(other.sessionId), true, "unrelated sessions stay");
  });

  it("moves to the session that replaces its own", async () => {
    const parent = await create({});
    const shell = await create({ companionOf: parent.sessionId });
    const next = await create({ replaces: parent.sessionId });
    assert.equal(next.replaced, parent.sessionId);
    assert.equal(sessions.has(shell.sessionId), true, "the companion survives the swap");
    assert.equal(sessions.get(shell.sessionId).companionOf, next.sessionId);
  });

  it("is closed when its session ended some other way (its shell exited)", async () => {
    const parent = await create({});
    const shell = await create({ companionOf: parent.sessionId });
    // The parent's shell exits: the PTY exit handler drops it from the map, nothing else.
    sessions.get(parent.sessionId).pty.kill();
    for (let i = 0; i < 200 && sessions.has(parent.sessionId); i++) await tick();
    assert.equal(sessions.has(parent.sessionId), false, "the exit handler removed the parent");
    const list = await socket.invoke("getSessions");
    assert.equal(list.some((s) => s.id === shell.sessionId), false);
    assert.equal(sessions.has(shell.sessionId), false, "an orphaned companion is closed, not kept hidden");
  });

  it("never gets a conversation or an agent resumed in it", async () => {
    const parent = await create({});
    const shell = await create({ companionOf: parent.sessionId });
    // Stand-in for a conversation the folder scan would guess: the same id on both rows.
    for (const id of [parent.sessionId, shell.sessionId]) Object.assign(sessions.get(id), { conversationId: "conv-1", agent: "claude" });
    assert.notEqual(await resolveSessionConversation(parent.sessionId, sessions), null, "the ordinary session still resolves");
    assert.equal(await resolveSessionConversation(shell.sessionId, sessions), null);
    assert.equal((await ensureTerminalAgentRunning(shell.sessionId, sessions.get(shell.sessionId), { sessions })).launched, false);
  });
});
