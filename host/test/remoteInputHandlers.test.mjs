// MouseHandler, KeyboardHandler and InputPipeline against a STUBBED robot: nothing here can move a real mouse or press a
// real key. What is checked is what a phone that drives the computer relies on: a held button belongs to one DEVICE and is
// released when that device goes away (not when a replaced connection of it is reaped late), typed text and mouse actions
// run in the order they arrived and are never dropped for arriving soon after another, a full queue refuses everything
// until it has drained, and no payload a client can send makes a handler throw.
//
// Run: node host/test/remoteInputHandlers.test.mjs
import { readFileSync } from "node:fs";
import { MouseHandler } from "../features/remote/handlers/MouseHandler.js";
import { KeyboardHandler } from "../features/remote/handlers/KeyboardHandler.js";
import { ScreenHandler } from "../features/remote/handlers/ScreenHandler.js";
import { InputPipeline, INPUT_QUEUE_MAX_PENDING } from "../features/remote/handlers/InputPipeline.js";

let pass = 0, fail = 0;
const test = async (name, fn) => {
  try { await fn(); pass++; console.log(`  ok  ${name}`); }
  catch (e) { fail++; console.error(`  FAIL  ${name}\n    ${e.message}`); }
};
const assert = (c, m) => { if (!c) throw new Error(m || "assert"); };
const eq = (a, b, m) => assert(JSON.stringify(a) === JSON.stringify(b), `${m || "not equal"}: ${JSON.stringify(a)} vs ${JSON.stringify(b)}`);
const settle = (ms = 15) => new Promise((r) => setTimeout(r, ms));

function mkRobot(log, slowTypeMs = 0) {
  return {
    getScreenSize: () => ({ width: 1000, height: 500 }),
    moveMouse: (x, y) => log.push(["moveMouse", x, y]),
    dragMouse: (x, y, b) => log.push(["dragMouse", x, y, b]),
    mouseClick: (b, d) => log.push(["mouseClick", b, d]),
    mouseToggle: (dir, b) => log.push(["mouseToggle", dir, b]),
    scrollMouse: (x, y) => log.push(["scrollMouse", x, y]),
    keyTap: (k, m) => log.push(["keyTap", k, m]),
    keyToggle: () => {},
    typeString: (t) => { log.push(["typeString", t]); if (slowTypeMs) { const end = Date.now() + slowTypeMs; while (Date.now() < end) { /* typing is slow and blocking */ } } },
  };
}
// `deviceId` is what the host reads from socket.data.auth (the same for socket.io sockets and RTC sessions).
function mkSocket(id, deviceId) {
  const handlers = new Map();
  const emitted = [];
  const s = {
    id, emitted,
    data: { auth: deviceId === undefined ? undefined : { deviceId } },
    on: (ev, fn) => handlers.set(ev, fn),
    emit: (ev, payload) => emitted.push([ev, payload]),
    fire: (ev, ...args) => handlers.get(ev)(...args),
    events: () => [...handlers.keys()],
  };
  return s;
}
function mkResources(monitors = {}) {
  return {
    getClient: (id) => ({ idleFrameCount: 5, tileManager: { clearScreenCache() {} }, monitorManager: monitors[id] ? { getActive: () => monitors[id] } : null }),
    updateClientActivity() {},
  };
}
const passthrough = (fn) => fn;

function rig({ monitors, maxPending, slowTypeMs } = {}) {
  const log = [];
  const pipeline = new InputPipeline(maxPending ? { maxPending } : {});
  const robot = mkRobot(log, slowTypeMs);
  const resources = mkResources(monitors);
  const mouse = new MouseHandler(robot, resources, pipeline);
  const keys = new KeyboardHandler(robot, resources, pipeline);
  const connect = (id, deviceId) => {
    const s = mkSocket(id, deviceId);
    mouse.setupMouseHandlers(s, passthrough, null);
    keys.setupKeyboardHandlers(s, passthrough);
    return s;
  };
  return { log, pipeline, mouse, keys, connect, robot, resources };
}
const kinds = (log, ...names) => log.filter((e) => names.includes(e[0]));
const toggles = (log) => kinds(log, "mouseToggle").map((e) => `${e[1]} ${e[2]}`);

// ── held button: owned by the device ─────────────────────────────────────────────────────────────

await test("a held button is released when its owner goes away", async () => {
  const { log, mouse, connect } = rig();
  const a = connect("A", "phone");
  a.fire("mouse-press", { x: 10, y: 10, button: "left" });
  eq(toggles(log), ["down left"]);
  mouse.endSession(a);
  eq(toggles(log), ["down left", "up left"]);
  assert(mouse.held === null && mouse.buttonDown === null, "state cleared");
});

await test("after the owner is gone, moves from any device no longer drag", async () => {
  const { log, mouse, connect } = rig();
  const a = connect("A", "phone"), b = connect("B", "tablet");
  a.fire("mouse-press", { x: 10, y: 10, button: "left" });
  mouse.endSession(a);
  log.length = 0;
  b.fire("mouse-move", { x: 50, y: 50 });
  eq(kinds(log, "dragMouse"), [], "no drag");
  eq(kinds(log, "moveMouse").length, 1);
});

await test("a socket that never pressed, and another device's disconnect, release nothing", async () => {
  const { log, mouse, connect } = rig();
  const a = connect("A", "phone"), b = connect("B", "tablet"), c = connect("C", "phone");
  assert(mouse.releaseHeldFor(a) === false, "nothing held");
  b.fire("mouse-press", { x: 1, y: 1, button: "right" });
  mouse.endSession(a);                                  // the phone never pressed
  mouse.endSession(c);                                  // another socket of the phone, never pressed
  eq(toggles(log), ["down right"], "the tablet's button is untouched");
  eq(mouse.buttonDown, "right");
});

await test("another device's move does not drag while A holds a button, A's own and A's other connection do", async () => {
  const { log, connect } = rig();
  const a = connect("A", "phone"), a2 = connect("A2", "phone"), b = connect("B", "tablet");
  a.fire("mouse-press", { x: 10, y: 10, button: "left" });
  log.length = 0;
  b.fire("mouse-move", { x: 60, y: 60 });
  eq(kinds(log, "dragMouse"), [], "the tablet moves, does not drag");
  eq(kinds(log, "moveMouse").length, 1);
  await settle(20);                                     // past the 8 ms move throttle
  a.fire("mouse-move", { x: 70, y: 70 });
  eq(kinds(log, "dragMouse").map((e) => e[3]), ["left"], "the phone drags with its own button");
  await settle(20);
  a2.fire("mouse-move", { x: 71, y: 71 });
  eq(kinds(log, "dragMouse").length, 2, "and so does its newer connection");
});

await test("another device's release does not let go of A's button", async () => {
  const { log, mouse, connect } = rig();
  const a = connect("A", "phone"), b = connect("B", "tablet");
  a.fire("mouse-press", { x: 10, y: 10, button: "left" });
  log.length = 0;
  b.fire("mouse-release", { x: 20, y: 20, button: "left" });
  eq(log, [], "the tablet's release is ignored entirely");
  eq(mouse.buttonDown, "left");
  a.fire("mouse-release", { x: 20, y: 20, button: "left" });
  await settle();
  eq(toggles(log), ["up left"]);
  eq(mouse.held, null);
});

await test("a release with nothing held, and a second release, do nothing", async () => {
  const { log, connect } = rig();
  const a = connect("A", "phone");
  a.fire("mouse-release", { x: 20, y: 20, button: "left" });
  eq(log, [], "nothing held: not even a move");
  a.fire("mouse-press", { x: 1, y: 1, button: "left" });
  a.fire("mouse-release", { x: 1, y: 1, button: "left" });
  a.fire("mouse-release", { x: 1, y: 1, button: "left" });
  await settle();
  eq(toggles(log), ["down left", "up left"], "released exactly once");
});

await test("a press from another device first lets go of the button that is held (no button left down for ever)", async () => {
  const { log, mouse, connect } = rig();
  const a = connect("A", "phone"), b = connect("B", "tablet");
  a.fire("mouse-press", { x: 1, y: 1, button: "left" });
  b.fire("mouse-press", { x: 2, y: 2, button: "right" });
  eq(toggles(log), ["down left", "up left", "down right"]);
  eq(mouse.buttonDown, "right");
  b.fire("mouse-release", { x: 2, y: 2, button: "right" });
  await settle();
  eq(toggles(log), ["down left", "up left", "down right", "up right"]);
});

await test("a second press from the same device also lets go of the first", async () => {
  const { log, connect } = rig();
  const a = connect("A", "phone");
  a.fire("mouse-press", { x: 1, y: 1, button: "left" });
  a.fire("mouse-press", { x: 2, y: 2, button: "left" });
  await settle();
  eq(toggles(log), ["down left", "up left", "down left"]);
});

// ── a reconnect of the same device ───────────────────────────────────────────────────────────────

await test("press on A, A drops, release on B of the same device: released exactly once, and A's late reap adds nothing", async () => {
  const { log, mouse, connect } = rig();
  const a = connect("old", "phone");
  a.fire("mouse-press", { x: 10, y: 10, button: "left" });
  const b = connect("new", "phone");                    // the phone reconnected; A's socket lives on until it is reaped
  b.fire("mouse-release", { x: 10, y: 10, button: "left" });     // the owed release
  await settle();
  eq(toggles(log), ["down left", "up left"], "honoured at once, not ignored for 42 s");
  mouse.endSession(a);                                  // the old socket is reaped much later
  eq(toggles(log), ["down left", "up left"], "no extra mouseToggle");
});

await test("A reaped while its device's newer connection is live: no release, the newer one inherits the hold", async () => {
  const { log, mouse, connect } = rig();
  const a = connect("old", "phone");
  a.fire("mouse-press", { x: 10, y: 10, button: "left" });
  const b = connect("new", "phone");
  mouse.endSession(a);
  eq(toggles(log), ["down left"], "the device is still here: nothing is let go behind its back");
  assert(mouse.held && mouse.held.socket === b, "the hold moved to the live connection");
  mouse.endSession(b);                                  // now the device is gone
  eq(toggles(log), ["down left", "up left"]);
});

await test("A reaped AFTER B pressed again: B's button stays down", async () => {
  const { log, mouse, connect } = rig();
  const a = connect("old", "phone");
  a.fire("mouse-press", { x: 10, y: 10, button: "left" });
  const b = connect("new", "phone");
  b.fire("mouse-release", { x: 10, y: 10, button: "left" });
  b.fire("mouse-press", { x: 30, y: 30, button: "left" });
  await settle();
  mouse.endSession(a);
  eq(toggles(log), ["down left", "up left", "down left"], "the old socket's reap does not release B's new button");
  eq(mouse.held.socket, b);
});

await test("a newer connection of the device that moves takes over the hold from the stale one", async () => {
  const { log, mouse, connect } = rig();
  const a = connect("old", "phone");
  a.fire("mouse-press", { x: 10, y: 10, button: "left" });
  const b = connect("new", "phone");
  b.fire("mouse-move", { x: 40, y: 40 });
  assert(mouse.held.socket === b, "adopted by the move");
  mouse.endSession(a);
  eq(toggles(log), ["down left"], "and the stale socket's reap changes nothing");
});

await test("RTC sessions: an old session object with the same id must not release or flush the new session's work", async () => {
  const { log, mouse, connect } = rig();
  const oldSession = connect("rtc-peer1", "phone");          // HostBus ids repeat per peer
  const newSession = connect("rtc-peer1", "phone");
  newSession.fire("mouse-press", { x: 5, y: 5, button: "left" });
  await settle();
  newSession.fire("type-text", { text: "one" });
  newSession.fire("type-text", { text: "two" });             // waits behind "one"
  mouse.endSession(oldSession);
  await settle(30);
  eq(toggles(log), ["down left"], "the old session's cleanup did not release the new session's button");
  eq(kinds(log, "typeString").map((e) => e[1]), ["one", "two"], "nor drop the new session's queue");
});

await test("a connection without a device id owns its button by itself", async () => {
  const { log, mouse, connect } = rig();
  const a = connect("A", undefined), b = connect("B", undefined);
  a.fire("mouse-press", { x: 1, y: 1, button: "left" });
  b.fire("mouse-release", { x: 1, y: 1, button: "left" });
  await settle();
  eq(toggles(log), ["down left"], "B is not A");
  mouse.endSession(a);
  eq(toggles(log), ["down left", "up left"]);
});

// ── monitor edge ─────────────────────────────────────────────────────────────────────────────────

await test("on a non-primary monitor 100% is the monitor's last pixel, not its neighbour's first", async () => {
  const { log, connect } = rig({ monitors: { A: { primary: false, x: 1440, y: 100, w: 2560, h: 1440 } } });
  const a = connect("A", "phone");
  a.fire("mouse-click", { x: 100, y: 100, button: "left" });
  await settle();
  eq(kinds(log, "moveMouse"), [["moveMouse", 1440 + 2560 - 1, 100 + 1440 - 1]]);
  log.length = 0;
  a.fire("mouse-click", { x: 0, y: 0, button: "left" });
  await settle();
  eq(kinds(log, "moveMouse"), [["moveMouse", 1440, 100]]);
  log.length = 0;
  a.fire("mouse-click", { x: -50, y: 250, button: "left" });
  await settle();
  eq(kinds(log, "moveMouse"), [["moveMouse", 1440, 100 + 1440 - 1]], "out-of-range percent is clamped too");
});

await test("on the primary monitor the old clamp still applies", async () => {
  const { log, connect } = rig({ monitors: { A: { primary: true, x: 0, y: 0, w: 2000, h: 1000 } } });
  connect("A", "phone").fire("mouse-click", { x: 100, y: 100, button: "left" });
  eq(kinds(log, "moveMouse"), [["moveMouse", 999, 499]]);
});

// ── order: text, keys, clicks, scrolls, moves ────────────────────────────────────────────────────

await test("two type-text calls 1 ms apart are both typed, in order (no 100 ms drop)", async () => {
  const { log, connect } = rig();
  const a = connect("A", "phone");
  a.fire("type-text", { text: "rm -rf ." });
  await settle(1);
  a.fire("type-text", { text: "/build" });
  await settle();
  eq(kinds(log, "typeString").map((e) => e[1]), ["rm -rf .", "/build"]);
});

await test("a key press that arrives while earlier text is still waiting runs after it (rm -rf . + /build + Enter)", async () => {
  const { log, connect } = rig();
  const a = connect("A", "phone");
  a.fire("type-text", { text: "rm -rf ." });
  a.fire("type-text", { text: "/build" });
  a.fire("key-press", { key: "enter", modifier: [] });
  await settle(40);
  eq(log.map((e) => [e[0], e[1]]), [["typeString", "rm -rf ."], ["typeString", "/build"], ["keyTap", "enter"]]);
});

await test("a click sent after a paste does not overtake the rest of the paste", async () => {
  const { log, connect } = rig();
  const a = connect("A", "phone");
  a.fire("type-text", { text: "cd /tmp" });
  a.fire("key-press", { key: "enter", modifier: [] });
  a.fire("type-text", { text: "rm -rf build" });
  a.fire("key-press", { key: "tab", modifier: [] });
  a.fire("mouse-click", { x: 50, y: 50, button: "left" });
  await settle(60);
  eq(log.map((e) => e[0]), ["typeString", "keyTap", "typeString", "keyTap", "moveMouse", "mouseClick"], "the click comes last");
});

await test("press, scroll and drag-select are ordered behind queued text too", async () => {
  const { log, connect } = rig();
  const a = connect("A", "phone");
  a.fire("type-text", { text: "t1" });
  a.fire("type-text", { text: "t2" });
  a.fire("scroll", { direction: "down", amount: 60 });
  a.fire("mouse-drag-select", { startX: 1, startY: 1, endX: 5, endY: 5 });
  a.fire("mouse-press", { x: 9, y: 9, button: "left" });
  a.fire("mouse-release", { x: 9, y: 9, button: "left" });
  await settle(60);
  eq(log.map((e) => e[0]), ["typeString", "typeString", "scrollMouse", "moveMouse", "mouseToggle", "dragMouse", "mouseToggle",
    "moveMouse", "mouseToggle", "moveMouse", "mouseToggle"]);
});

await test("a drag selection while a button is held does not press a second one", async () => {
  const { log, connect } = rig();
  const a = connect("A", "phone");
  a.fire("mouse-press", { x: 1, y: 1, button: "right" });
  a.fire("mouse-drag-select", { startX: 1, startY: 1, endX: 5, endY: 5 });
  await settle();
  eq(toggles(log), ["down right"], "no extra down or up");
  eq(kinds(log, "dragMouse"), []);
});

await test("a mouse move never overtakes a click sent before it, and only the newest waiting move is kept", async () => {
  const { log, connect } = rig({ slowTypeMs: 12 });                  // typing blocks, so the actions behind it really wait
  const a = connect("A", "phone");
  a.fire("type-text", { text: "t1" });                               // typed at once (12 ms)
  a.fire("type-text", { text: "t2" });                               // waits
  a.fire("mouse-click", { x: 10, y: 10, button: "left" });           // waits behind the text
  a.fire("mouse-move", { x: 80, y: 80 });                            // sent after the click: must act after it
  const t = Date.now(); while (Date.now() - t < 10) { /* past the 8 ms move throttle, still in the same tick */ }
  a.fire("mouse-move", { x: 90, y: 90 });                            // replaces the move that still waits
  await settle(80);
  eq(log.map((e) => e[0]), ["typeString", "typeString", "moveMouse", "mouseClick", "moveMouse"], "one trailing move after the click");
  eq(log[2], ["moveMouse", 100, 50], "the click went to its own place (10%, 10%)");
  eq(log[4], ["moveMouse", 900, 450], "and the last move is the newest one");
});

await test("with nothing waiting a move is immediate", async () => {
  const { log, connect } = rig();
  connect("A", "phone").fire("mouse-move", { x: 50, y: 50 });
  eq(kinds(log, "moveMouse"), [["moveMouse", 500, 250]]);
});

await test("each client has its own queue", async () => {
  const { log, connect } = rig();
  const a = connect("A", "phone"), b = connect("B", "tablet");
  a.fire("type-text", { text: "from A" });
  b.fire("type-text", { text: "from B" });
  await settle(40);
  eq(kinds(log, "typeString").map((e) => e[1]).sort(), ["from A", "from B"]);
});

await test("a request longer than 1000 characters is cut to 1000 and control characters are stripped", async () => {
  const { log, connect } = rig();
  connect("A", "phone").fire("type-text", { text: "a\u0001b\u0008c" + "x".repeat(2000) });
  await settle(30);
  const typed = kinds(log, "typeString")[0][1];
  assert(typed.startsWith("abc") && typed.length === 1000 - 2, `typed ${typed.length}`);
});

await test("CR LF and a lone CR become one line feed each; tab and LF are kept", async () => {
  const { log, connect } = rig();
  connect("A", "phone").fire("type-text", { text: "a\r\nb\rc\nd\te" });
  await settle(30);
  eq(kinds(log, "typeString")[0][1], "a\nb\nc\nd\te");
});

await test("a client that went away loses what it still had waiting", async () => {
  const { log, mouse, connect } = rig();
  const a = connect("A", "phone");
  a.fire("type-text", { text: "first" });
  a.fire("type-text", { text: "second" });
  mouse.endSession(a);
  await settle(30);
  assert(!kinds(log, "typeString").some((e) => e[1] === "second"), "the queued text is not typed afterwards");
});

await test("key-press: shift plus a single character is typed as given, ctrl plus a character is a shortcut; modifiers are filtered", async () => {
  const { log, connect } = rig();
  const a = connect("A", "phone");
  a.fire("key-press", { key: "C", modifier: ["shift"] });
  await settle(20);
  a.fire("key-press", { key: "c", modifier: ["control", "bogus", 5, null] });
  await settle(20);
  eq(log.map((e) => [e[0], e[1], e[2]]), [["typeString", "C", undefined], ["keyTap", "c", ["control"]]]);
});

await test("a duplicate key within 10 ms is still dropped (unchanged behaviour)", async () => {
  const { log, connect } = rig();
  const a = connect("A", "phone");
  a.fire("key-press", { key: "enter", modifier: [] });
  a.fire("key-press", { key: "enter", modifier: [] });
  await settle(20);
  eq(kinds(log, "keyTap").length, 1);
});

// ── a full queue refuses everything until it has drained ─────────────────────────────────────────

await test("the exact sequence: 19 000 characters waiting, 'rm -rf .' accepted, a 1000-character request refused, Enter refused", async () => {
  const { log, connect } = rig();
  const a = connect("A", "phone");
  const orig = console.error; console.error = () => {};
  try {
    for (let i = 0; i < 20; i++) a.fire("type-text", { text: "q".repeat(1000) });   // the first runs, 19 000 wait
    a.fire("type-text", { text: "rm -rf ." });                                       // fits (19 008)
    a.fire("type-text", { text: "/b" + "x".repeat(998) });                           // 20 008 > 20 000: refused
    a.fire("key-press", { key: "enter", modifier: [] });                             // must be refused too
    a.fire("type-text", { text: "y" });                                              // and so must a tiny one
    await settle(400);
  } finally { console.error = orig; }
  const typed = kinds(log, "typeString").map((e) => e[1]);
  assert(typed.includes("rm -rf ."), "the accepted request is typed");
  assert(!typed.some((t) => t.startsWith("/b")) && !typed.includes("y"), "the refused ones are not");
  eq(kinds(log, "keyTap"), [], "Enter was refused, so the truncated command is NOT run");
  eq(a.emitted.filter((e) => e[0] === "input:rejected").length, 1, "the client is told once per episode");
  eq(a.emitted[0], ["input:rejected", { reason: "queue-full" }]);
  assert(INPUT_QUEUE_MAX_PENDING === 20000);
});

await test("once the queue has drained, the client is accepted again", async () => {
  const { log, connect } = rig({ maxPending: 100 });
  const a = connect("A", "phone");
  a.fire("type-text", { text: "a".repeat(60) });       // runs at once
  a.fire("type-text", { text: "b".repeat(60) });       // waits (60)
  a.fire("type-text", { text: "c".repeat(60) });       // 120 > 100: refused
  a.fire("key-press", { key: "tab", modifier: [] });   // refused with it
  await settle(50);
  eq(log.map((e) => e[0]), ["typeString", "typeString"]);
  a.fire("key-press", { key: "tab", modifier: [] });   // drained: accepted
  await settle(20);
  eq(log.map((e) => e[0]), ["typeString", "typeString", "keyTap"]);
});

await test("clicks, scrolls and drags are refused too while the queue is refusing", async () => {
  const { log, connect } = rig({ maxPending: 100 });
  const a = connect("A", "phone");
  a.fire("type-text", { text: "a".repeat(60) });
  a.fire("type-text", { text: "b".repeat(60) });
  a.fire("type-text", { text: "c".repeat(60) });       // refused: the episode starts
  a.fire("mouse-click", { x: 1, y: 1, button: "left" });
  a.fire("scroll", { direction: "down" });
  a.fire("mouse-drag-select", { startX: 1, startY: 1, endX: 2, endY: 2 });
  await settle(50);
  eq(log.map((e) => e[0]), ["typeString", "typeString"]);
});

await test("a mouse release is never refused: a button left down is worse than an overflow", async () => {
  const { log, mouse, connect } = rig({ maxPending: 100 });
  const a = connect("A", "phone");
  a.fire("mouse-press", { x: 1, y: 1, button: "left" });
  a.fire("type-text", { text: "a".repeat(60) });
  a.fire("type-text", { text: "b".repeat(60) });
  a.fire("type-text", { text: "c".repeat(60) });       // refused: the episode starts
  a.fire("mouse-release", { x: 1, y: 1, button: "left" });
  await settle(50);
  eq(toggles(log), ["down left", "up left"]);
  eq(mouse.held, null);
});

await test("moves are not refused for a full queue and not counted against it", async () => {
  const { log, connect } = rig({ maxPending: 100 });
  const a = connect("A", "phone");
  a.fire("type-text", { text: "a".repeat(60) });
  a.fire("type-text", { text: "b".repeat(60) });
  a.fire("type-text", { text: "c".repeat(60) });
  a.fire("mouse-move", { x: 10, y: 10 });
  await settle(50);
  eq(kinds(log, "moveMouse").length, 1);
});

// ── the trust boundary: no payload makes a handler throw or touch the computer ───────────────────

const HOSTILE = [undefined, null, "text", "", 5, 0, NaN, true, [], [1, 2], () => {}];

await test("no mouse or keyboard handler throws or acts on a payload that is not an object", async () => {
  const { log, connect } = rig();
  const a = connect("A", "phone");
  const events = a.events();
  for (const ev of ["mouse-move", "mouse-click", "mouse-press", "mouse-release", "scroll", "mouse-drag-select", "key-press", "type-text", "desktop-switch"]) {
    assert(events.includes(ev), `${ev} is registered`);
    for (const payload of HOSTILE) {
      try { await a.fire(ev, payload); } catch (e) { throw new Error(`${ev}(${String(payload)}) threw: ${e.message}`); }
    }
    try { await a.fire(ev); } catch (e) { throw new Error(`${ev}() threw: ${e.message}`); }
  }
  await settle(30);
  eq(log, [], "the stubbed robot was never called");
});

await test("objects with unusable fields do not act either (wrong types, NaN, Infinity, unknown names)", async () => {
  const { log, connect } = rig();
  const a = connect("A", "phone");
  const bad = { x: "1", y: NaN, startX: null, endY: Infinity, key: 5, text: 5, direction: "sideways", amount: "60", modifier: "control" };
  for (const ev of ["mouse-move", "mouse-click", "mouse-press", "mouse-drag-select", "scroll", "key-press", "type-text", "desktop-switch"]) {
    await a.fire(ev, bad);
    await a.fire(ev, { ...bad, x: Infinity, y: 5 });
    await a.fire(ev, { key: {}, text: {}, direction: {}, x: [], y: {} });
  }
  await a.fire("key-press", { key: "x".repeat(500) });
  await a.fire("type-text", { text: "\u0001\u0002" });
  await settle(30);
  eq(log, []);
});

await test("a scroll amount is bounded, a button name must be known", async () => {
  const { log, connect } = rig();
  const a = connect("A", "phone");
  a.fire("scroll", { direction: "down", amount: 1e9 });
  await settle(10);
  eq(log[0], ["scrollMouse", 0, -1000]);
  log.length = 0;
  a.fire("mouse-click", { x: 10, y: 10, button: "constructor", double: "yes" });
  await settle(10);
  eq(kinds(log, "mouseClick"), [["mouseClick", "left", false]]);
});

await test("the screen handlers do not throw on any payload either", async () => {
  const calls = [];
  const tileManager = new Proxy({ lastTileChecksums: new Map(), pickProfile: () => null }, {
    get: (t, k) => (k in t ? t[k] : (...args) => { calls.push([String(k), ...args]); return Promise.resolve({ tiles: [] }); }),
  });
  const client = { tileManager, monitorManager: { setActive: () => false, getActive: () => null, list: () => [], getActiveIndex: () => 0, refresh: () => false } };
  const resources = { getClient: () => client, updateClientActivity() {}, getStreamingConfig: () => ({ activeInterval: 50, idleInterval: 50, idleThreshold: 5 }) };
  const handler = new ScreenHandler(resources, { updateScreenMetrics() {} });
  const socket = mkSocket("S", "phone");
  handler.setupScreenHandlers(socket, passthrough, { emit() {}, sendTiles() { return []; } });
  for (const ev of ["select_monitor", "request-screen-with-hashes", "tile-ack", "set-focus", "boost-stream"]) {
    assert(socket.events().includes(ev), `${ev} is registered`);
    for (const payload of HOSTILE) {
      try { await socket.fire(ev, payload); } catch (e) { throw new Error(`${ev}(${String(payload)}) threw: ${e.message}`); }
    }
    try { await socket.fire(ev); } catch (e) { throw new Error(`${ev}() threw: ${e.message}`); }
  }
  // A focus rectangle must be four finite numbers; anything else clears the focus.
  calls.length = 0;
  await socket.fire("set-focus", { rect: "huge", zoom: 1 });
  await socket.fire("set-focus", { rect: { x: 1, y: 2, w: NaN, h: 4 } });
  await socket.fire("set-focus", { rect: [1, 2, 3, 4] });
  eq(calls.filter((c) => c[0] === "setFocusRect").map((c) => c[1]), [null, null, null]);
  await socket.fire("set-focus", { rect: { x: 1, y: 2, w: 3, h: 4 } });
  eq(calls.filter((c) => c[0] === "setFocusRect").at(-1)[1], { x: 1, y: 2, w: 3, h: 4 });
  // Hashes must be an array.
  calls.length = 0;
  await socket.fire("request-screen-with-hashes", { tileHashes: "not a list" });
  eq(calls.find((c) => c[0] === "compareClientTileHashes")[1], []);
});

await test("over a real socket.io connection, emit('type-text') and emit('key-press', null) from a client do not crash the process", async () => {
  // The crash that was reproduced: a handler that throws inside socket.io's nextTick is an uncaught exception, and the
  // host shuts down on one. Real server and client on loopback, real handlers, stubbed robot.
  const { createServer } = await import("node:http");
  const { Server } = await import("socket.io");
  const { io: connectClient } = await import("socket.io-client");
  const crashes = [];
  const onCrash = (e) => crashes.push(e.message);
  process.on("uncaughtException", onCrash);
  const http = createServer();
  const server = new Server(http);
  const { log, mouse, keys } = rig();
  server.on("connection", (socket) => {
    socket.data.auth = { deviceId: "phone" };
    mouse.setupMouseHandlers(socket, passthrough, null);
    keys.setupKeyboardHandlers(socket, passthrough);
  });
  await new Promise((r) => http.listen(0, "127.0.0.1", r));
  const client = connectClient(`http://127.0.0.1:${http.address().port}`, { transports: ["websocket"] });
  try {
    await new Promise((r) => client.on("connect", r));
    for (const ev of ["type-text", "key-press", "mouse-move", "mouse-click", "mouse-press", "mouse-release", "scroll", "mouse-drag-select", "desktop-switch"]) {
      client.emit(ev);
      client.emit(ev, null);
      client.emit(ev, "str");
      client.emit(ev, 7);
      client.emit(ev, [1, 2]);
    }
    await settle(300);
    eq(crashes, [], "no uncaught exception");
    eq(log, [], "and nothing reached the robot");
    client.emit("type-text", { text: "still alive" });
    await settle(100);
    eq(kinds(log, "typeString").map((e) => e[1]), ["still alive"]);
  } finally {
    process.off("uncaughtException", onCrash);
    client.close(); server.close(); http.close();
  }
});

// ── the session cleanup is wired ─────────────────────────────────────────────────────────────────

await test("remoteSocket's disconnect cleanup ends the connection's input session (a source check: the module cannot run here without a real robot)", async () => {
  const src = readFileSync(new URL("../features/remote/remoteSocket.js", import.meta.url), "utf8");
  const start = src.indexOf("const cleanup = () =>");
  assert(start > 0, "cleanup not found");
  const body = src.slice(start, src.indexOf("};", start));
  assert(body.includes("mouseHandler.endSession(socket)"), "cleanup must end the input session of THIS connection (the instance, not its id)");
  assert(!/releaseHeldFor\(socket\.id\)/.test(src), "never by id: ids repeat when a peer reconnects");
  assert(body.indexOf("endSession") < body.indexOf("removeClient"), "before the client is removed");
});

await test("endSession is what releases: a stubbed robot sees the button go up and the queue dropped", async () => {
  // The same call remoteSocket's cleanup makes, on the real handler objects.
  const { log, mouse, connect } = rig();
  const a = connect("A", "phone");
  a.fire("mouse-press", { x: 3, y: 3, button: "left" });
  a.fire("type-text", { text: "one" });
  a.fire("type-text", { text: "two" });
  mouse.endSession(a);
  await settle(30);
  eq(toggles(log), ["down left", "up left"]);
  eq(kinds(log, "typeString"), [], "what was still waiting is not typed afterwards");
});

console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail > 0 ? 1 : 0);
