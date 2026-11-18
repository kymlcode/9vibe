// MouseHandler and KeyboardHandler against a STUBBED robot: nothing here can move a real mouse or press a real key.
// What is checked is what a phone that drives the computer relies on: a held button belongs to one device and is
// released when that device goes away, typed text is never dropped and stays in order with key presses, a monitor's
// edge maps to its own last pixel.
//
// Run: node host/test/remoteInputHandlers.test.mjs
import { readFileSync } from "node:fs";
import { MouseHandler } from "../features/remote/handlers/MouseHandler.js";
import { KeyboardHandler, KEYBOARD_QUEUE_MAX_CHARS } from "../features/remote/handlers/KeyboardHandler.js";

let pass = 0, fail = 0;
const test = async (name, fn) => {
  try { await fn(); pass++; console.log(`  ok  ${name}`); }
  catch (e) { fail++; console.error(`  FAIL  ${name}\n    ${e.message}`); }
};
const assert = (c, m) => { if (!c) throw new Error(m || "assert"); };
const eq = (a, b, m) => assert(JSON.stringify(a) === JSON.stringify(b), `${m || "not equal"}: ${JSON.stringify(a)} vs ${JSON.stringify(b)}`);
const settle = (ms = 15) => new Promise((r) => setTimeout(r, ms));

function mkRobot(log) {
  return {
    getScreenSize: () => ({ width: 1000, height: 500 }),
    moveMouse: (x, y) => log.push(["moveMouse", x, y]),
    dragMouse: (x, y, b) => log.push(["dragMouse", x, y, b]),
    mouseClick: (b, d) => log.push(["mouseClick", b, d]),
    mouseToggle: (dir, b) => log.push(["mouseToggle", dir, b]),
    scrollMouse: () => {},
    keyTap: (k, m) => log.push(["keyTap", k, m]),
    keyToggle: () => {},
    typeString: (t) => log.push(["typeString", t]),
  };
}
function mkSocket(id) {
  const handlers = new Map();
  return { id, on: (ev, fn) => handlers.set(ev, fn), fire: (ev, data) => handlers.get(ev)(data) };
}
function mkResources(monitors = {}) {
  return {
    getClient: (id) => ({ idleFrameCount: 5, tileManager: { clearScreenCache() {} }, monitorManager: monitors[id] ? { getActive: () => monitors[id] } : null }),
    updateClientActivity() {},
  };
}
const passthrough = (fn) => fn;

function mouseRig(monitors) {
  const log = [];
  const handler = new MouseHandler(mkRobot(log), mkResources(monitors));
  const a = mkSocket("A"), b = mkSocket("B");
  handler.setupMouseHandlers(a, passthrough, null);
  handler.setupMouseHandlers(b, passthrough, null);
  return { log, handler, a, b };
}
function keyRig() {
  const log = [];
  const handler = new KeyboardHandler(mkRobot(log), mkResources());
  const a = mkSocket("A"), b = mkSocket("B");
  handler.setupKeyboardHandlers(a, passthrough);
  handler.setupKeyboardHandlers(b, passthrough);
  return { log, handler, a, b };
}
const kinds = (log, ...names) => log.filter((e) => names.includes(e[0]));

// ── mouse ───────────────────────────────────────────────────────────────────────────────────────

await test("a held button is released when its owner goes away", async () => {
  const { log, handler, a } = mouseRig();
  a.fire("mouse-press", { x: 10, y: 10, button: "left" });
  eq(kinds(log, "mouseToggle"), [["mouseToggle", "down", "left"]]);
  assert(handler.releaseHeldFor("A") === true, "released");
  eq(kinds(log, "mouseToggle"), [["mouseToggle", "down", "left"], ["mouseToggle", "up", "left"]]);
  assert(handler.buttonDown === null && handler.buttonOwner === null, "state cleared");
});

await test("after the owner is gone, moves from any device no longer drag", async () => {
  const { log, handler, a, b } = mouseRig();
  a.fire("mouse-press", { x: 10, y: 10, button: "left" });
  handler.releaseHeldFor("A");
  log.length = 0;
  b.fire("mouse-move", { x: 50, y: 50 });
  eq(kinds(log, "dragMouse"), [], "no drag");
  eq(kinds(log, "moveMouse").length, 1);
});

await test("releasing for a device that holds nothing does nothing, and never touches another device's button", async () => {
  const { log, handler, a } = mouseRig();
  assert(handler.releaseHeldFor("A") === false, "nothing held");
  a.fire("mouse-press", { x: 1, y: 1, button: "right" });
  assert(handler.releaseHeldFor("B") === false, "B did not press");
  eq(handler.buttonDown, "right");
  eq(kinds(log, "mouseToggle").length, 1, "no up event");
});

await test("another device's mouse-move does not drag while A holds a button, A's own does", async () => {
  const { log, a, b } = mouseRig();
  a.fire("mouse-press", { x: 10, y: 10, button: "left" });
  log.length = 0;
  b.fire("mouse-move", { x: 60, y: 60 });
  eq(kinds(log, "dragMouse"), [], "B moves, does not drag");
  eq(kinds(log, "moveMouse").length, 1);
  await settle(20);                                   // past the 8 ms move throttle
  a.fire("mouse-move", { x: 70, y: 70 });
  eq(kinds(log, "dragMouse").map((e) => e[3]), ["left"], "A drags with its own button");
});

await test("another device's release does not let go of A's button", async () => {
  const { log, handler, a, b } = mouseRig();
  a.fire("mouse-press", { x: 10, y: 10, button: "left" });
  log.length = 0;
  b.fire("mouse-release", { x: 20, y: 20, button: "left" });
  eq(log, [], "B's release is ignored entirely");
  eq(handler.buttonDown, "left");
  a.fire("mouse-release", { x: 20, y: 20, button: "left" });
  eq(kinds(log, "mouseToggle"), [["mouseToggle", "up", "left"]]);
  eq(handler.buttonOwner, null);
});

await test("a release with nothing held behaves as before (moves and lets go)", async () => {
  const { log, b } = mouseRig();
  b.fire("mouse-release", { x: 20, y: 20, button: "left" });
  eq(kinds(log, "mouseToggle"), [["mouseToggle", "up", "left"]]);
});

await test("a press by another device takes over ownership only after the first released", async () => {
  const { handler, a, b } = mouseRig();
  a.fire("mouse-press", { x: 1, y: 1, button: "left" });
  a.fire("mouse-release", { x: 1, y: 1, button: "left" });
  b.fire("mouse-press", { x: 1, y: 1, button: "right" });
  eq([handler.buttonDown, handler.buttonOwner], ["right", "B"]);
  assert(handler.releaseHeldFor("A") === false, "A no longer owns anything");
  assert(handler.releaseHeldFor("B") === true);
});

await test("on a non-primary monitor 100% is the monitor's last pixel, not its neighbour's first", async () => {
  const monitors = { A: { primary: false, x: 1440, y: 100, w: 2560, h: 1440 } };
  const { log, a } = mouseRig(monitors);
  a.fire("mouse-click", { x: 100, y: 100, button: "left" });
  eq(kinds(log, "moveMouse"), [["moveMouse", 1440 + 2560 - 1, 100 + 1440 - 1]]);
  log.length = 0;
  a.fire("mouse-click", { x: 0, y: 0, button: "left" });
  eq(kinds(log, "moveMouse"), [["moveMouse", 1440, 100]]);
  log.length = 0;
  a.fire("mouse-click", { x: -50, y: 250, button: "left" });
  eq(kinds(log, "moveMouse"), [["moveMouse", 1440, 100 + 1440 - 1]], "out-of-range percent is clamped too");
});

await test("on the primary monitor the old clamp still applies", async () => {
  const { log, a } = mouseRig({ A: { primary: true, x: 0, y: 0, w: 2000, h: 1000 } });
  a.fire("mouse-click", { x: 100, y: 100, button: "left" });
  eq(kinds(log, "moveMouse"), [["moveMouse", 999, 499]]);
});

await test("remoteSocket's cleanup releases the client's button and drops its queue (source check: the module cannot run here without a real robot)", async () => {
  const src = readFileSync(new URL("../features/remote/remoteSocket.js", import.meta.url), "utf8");
  const start = src.indexOf("const cleanup = () =>");
  assert(start > 0, "cleanup not found");
  const body = src.slice(start, src.indexOf("};", start));
  assert(body.includes("mouseHandler.releaseHeldFor(socket.id)"), "cleanup must release the held button");
  assert(body.includes("keyboardHandler.releaseClient(socket.id)"), "cleanup must drop the queued keys");
  assert(body.indexOf("releaseHeldFor") < body.indexOf("removeClient"), "release before the client is removed");
});

// ── keyboard ────────────────────────────────────────────────────────────────────────────────────

await test("two type-text calls 1 ms apart are both typed, in order (no 100 ms drop)", async () => {
  const { log, a } = keyRig();
  a.fire("type-text", { text: "rm -rf ." });
  await settle(1);
  a.fire("type-text", { text: "/build" });
  await settle();
  eq(kinds(log, "typeString").map((e) => e[1]), ["rm -rf .", "/build"]);
});

await test("text, then Enter: Enter waits for the text, even when it arrives while text is being typed", async () => {
  const { log, a } = keyRig();
  a.fire("type-text", { text: "ls" });
  a.fire("key-press", { key: "enter", modifier: [] });
  a.fire("type-text", { text: "pwd" });
  await settle(12);                                    // two Enters within 10 ms are a duplicate (old rule, kept)
  a.fire("key-press", { key: "enter", modifier: [] });
  await settle(40);
  eq(log.map((e) => [e[0], e[1]]), [["typeString", "ls"], ["keyTap", "enter"], ["typeString", "pwd"], ["keyTap", "enter"]]);
});

await test("a key press that arrives while earlier text is still waiting runs after it (rm -rf . + /build + Enter)", async () => {
  const { log, a } = keyRig();
  a.fire("type-text", { text: "rm -rf ." });
  a.fire("type-text", { text: "/build" });           // waits behind the first
  a.fire("key-press", { key: "enter", modifier: [] }); // must wait behind both
  await settle(40);
  eq(log.map((e) => [e[0], e[1]]), [["typeString", "rm -rf ."], ["typeString", "/build"], ["keyTap", "enter"]]);
});

await test("nothing is typed synchronously inside the handler; order is the arrival order", async () => {
  const { log, a } = keyRig();
  a.fire("key-press", { key: "escape", modifier: [] });
  a.fire("type-text", { text: "x" });
  a.fire("key-press", { key: "tab", modifier: [] });
  await settle(40);
  eq(log.map((e) => e[1]), ["escape", "x", "tab"]);
});

await test("each client has its own queue", async () => {
  const { log, a, b } = keyRig();
  a.fire("type-text", { text: "from A" });
  b.fire("type-text", { text: "from B" });
  await settle(40);
  eq(kinds(log, "typeString").map((e) => e[1]).sort(), ["from A", "from B"]);
});

await test("a request longer than 1000 characters is cut to 1000 and control characters are stripped", async () => {
  const { log, a } = keyRig();
  a.fire("type-text", { text: "a\u0001b\u0008c" + "x".repeat(2000) });
  await settle(30);
  const typed = kinds(log, "typeString")[0][1];
  assert(typed.startsWith("abc") && typed.length === 1000 - 2, `typed ${typed.length}`);
  assert(!/[\x00-\x08]/.test(typed));
});

await test("CR LF and a lone CR become one line feed each; tab and LF are kept", async () => {
  const { log, a } = keyRig();
  a.fire("type-text", { text: "a\r\nb\rc\nd\te" });
  await settle(30);
  eq(kinds(log, "typeString")[0][1], "a\nb\nc\nd\te");
});

await test("empty and non-string text is ignored", async () => {
  const { log, a } = keyRig();
  a.fire("type-text", { text: "" });
  a.fire("type-text", { text: 5 });
  a.fire("type-text", {});
  a.fire("type-text", { text: "\u0001\u0002" });
  await settle(20);
  eq(log, []);
});

await test("the queue is capped: the newest request over the cap is refused, the waiting ones are typed", async () => {
  const { log, a, handler } = keyRig();
  const orig = console.error; const errors = []; console.error = (...x) => errors.push(x.join(" "));
  try {
    // 1000 chars per request; the first one starts typing at once, the rest wait.
    for (let i = 0; i < 30; i++) a.fire("type-text", { text: String(i % 10).repeat(1000) });
    await settle(300);
  } finally { console.error = orig; }
  const typed = kinds(log, "typeString");
  assert(typed.length >= 20 && typed.length < 30, `typed ${typed.length} requests of 30`);
  assert(typed.length * 1000 <= KEYBOARD_QUEUE_MAX_CHARS + 1000, "never more than the cap plus the one already being typed");
  assert(errors.some((e) => e.includes("queue full")), "a refusal is logged");
  // The ones that were accepted are in arrival order.
  eq(typed.map((e) => e[1][0]), typed.map((_, i) => String(i % 10)));
  assert(handler.queues.size === 0, "queue cleaned up when empty");
});

await test("a client that went away loses what it still had waiting", async () => {
  const { log, a, handler } = keyRig();
  a.fire("type-text", { text: "first" });
  a.fire("type-text", { text: "second" });
  handler.releaseClient("A");
  await settle(30);
  assert(kinds(log, "typeString").length <= 1, `typed ${JSON.stringify(kinds(log, "typeString"))}`);
  assert(!kinds(log, "typeString").some((e) => e[1] === "second"), "the queued text is not typed afterwards");
});

await test("key-press: shift plus a single character is typed as given, ctrl plus a character is a shortcut", async () => {
  const { log, a } = keyRig();
  a.fire("key-press", { key: "C", modifier: ["shift"] });
  await settle(20);
  a.fire("key-press", { key: "c", modifier: ["control"] });
  await settle(20);
  eq(log.map((e) => [e[0], e[1]]), [["typeString", "C"], ["keyTap", "c"]]);
});

await test("a duplicate key within 10 ms is still dropped (unchanged behaviour)", async () => {
  const { log, a } = keyRig();
  a.fire("key-press", { key: "enter", modifier: [] });
  a.fire("key-press", { key: "enter", modifier: [] });
  await settle(20);
  eq(kinds(log, "keyTap").length, 1);
});

console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail > 0 ? 1 : 0);
