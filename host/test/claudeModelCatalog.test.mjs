// The Claude model list comes from the installed CLI's own handshake, not from a list in our code.
// Run: node host/test/claudeModelCatalog.test.mjs (a fake CLI and a temp HOME; no real `claude` is started)
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";

const home = fs.mkdtempSync(path.join(os.tmpdir(), "vibe9-claude-models-"));
process.env.HOME = home;
process.env.VIBE9_HOME = path.join(home, ".9vibe");
const fakeCli = path.join(home, "fake-claude");
const replyFile = path.join(home, "reply.json");
const callFile = path.join(home, "call.json");
process.env.VIBE9_CLAUDE_BIN = fakeCli;
fs.writeFileSync(fakeCli, `#!${process.execPath}
const fs = require("node:fs");
let input = "";
process.stdin.on("data", (d) => { input += d; });
process.stdin.on("end", () => {
  fs.writeFileSync(${JSON.stringify(callFile)}, JSON.stringify({ args: process.argv.slice(2), input }));
  if (!fs.existsSync(${JSON.stringify(replyFile)})) process.exit(1);
  process.stdout.write(fs.readFileSync(${JSON.stringify(replyFile)}, "utf8"));
});
`, { mode: 0o755 });

const { listModelOptions, listModelOptionsForAsync, parseClaudeModelFrames, resolveDefaultModel } =
  await import("../features/ai/models.js");

const EFFORTS = ["low", "medium", "high", "xhigh", "max"];
const frame = (models) => JSON.stringify({
  type: "control_response",
  response: { subtype: "success", request_id: "models", response: { models } }
}) + "\n";
const reported = [
  { value: "default", resolvedModel: "claude-sonnet-9", displayName: "Default (recommended)", supportedEffortLevels: EFFORTS },
  { value: "opus", resolvedModel: "claude-opus-9", displayName: "Opus 9", description: "Big", supportedEffortLevels: EFFORTS },
  { value: "sonnet", resolvedModel: "claude-sonnet-9", displayName: "Sonnet 9", supportedEffortLevels: EFFORTS },
  { value: "claude-opus-8", resolvedModel: "claude-opus-8", displayName: "Opus 8", supportedEffortLevels: ["low", "high"] },
  { value: "claude-haiku-7", resolvedModel: "claude-haiku-7", displayName: "Haiku 7" }
];
const settingsFile = path.join(home, ".claude", "settings.json");
const writeSettings = (value) => {
  fs.mkdirSync(path.dirname(settingsFile), { recursive: true });
  fs.writeFileSync(settingsFile, JSON.stringify(value));
};
const ids = (options) => options.map((o) => o.id);

let pass = 0, fail = 0;
const test = async (name, fn) => {
  try { await fn(); pass++; console.log(`  ✓ ${name}`); }
  catch (e) { fail++; console.error(`  ✗ ${name}\n    ${e.message}`); }
};

await test("a CLI that does not answer leaves the built-in list", async () => {
  const options = await listModelOptionsForAsync("claude");
  assert.ok(options.length >= 4);
  assert.ok(options.every((o) => o.id.startsWith("claude-") && o.label && o.efforts.length > 0));
});

await test("every model the CLI reports is offered once, its default first", async () => {
  fs.writeFileSync(replyFile, frame(reported));
  const options = await listModelOptionsForAsync("claude");
  assert.deepEqual(ids(options), ["claude-sonnet-9", "claude-opus-9", "claude-opus-8", "claude-haiku-7"]);
  assert.equal(options[1].label, "Opus 9");
  assert.equal(options[1].desc, "Big");
  assert.deepEqual(options[2].efforts, ["low", "high"]);
  assert.deepEqual(options[3].efforts, []);
  assert.equal(options[3].defaultEffort, "");
  assert.equal(resolveDefaultModel("claude"), "claude-sonnet-9");
});

await test("the handshake sends no message, runs no hooks and saves no session", () => {
  const call = JSON.parse(fs.readFileSync(callFile, "utf8"));
  const sent = call.input.trim().split("\n").map((l) => JSON.parse(l));
  assert.deepEqual(sent.map((m) => m.request?.subtype), ["initialize"]);
  assert.ok(call.args.includes("--no-session-persistence"));
  assert.ok(call.args.includes("--strict-mcp-config"));
  assert.equal(JSON.parse(call.args[call.args.indexOf("--settings") + 1]).disableAllHooks, true);
});

await test("a failed handshake keeps the last list", async () => {
  fs.rmSync(replyFile);
  assert.equal((await listModelOptionsForAsync("claude")).length, 4);
});

await test("a model set with /model comes first and does not hide the others", () => {
  writeSettings({ model: "opus", modelSettings: { "claude-opus-9": { effortLevel: "xhigh" } } });
  const options = listModelOptions();
  assert.deepEqual(ids(options), ["claude-opus-9", "claude-sonnet-9", "claude-opus-8", "claude-haiku-7"]);
  assert.equal(options[0].label, "Opus 9");
  assert.equal(options[0].defaultEffort, "xhigh");
  assert.equal(resolveDefaultModel("claude"), "claude-opus-9");
});

await test("a gateway's own model names stay the whole list", () => {
  writeSettings({ env: { ANTHROPIC_DEFAULT_OPUS_MODEL: "gw/big", ANTHROPIC_DEFAULT_SONNET_MODEL: "gw/mid" } });
  assert.deepEqual(ids(listModelOptions()), ["gw/big", "gw/mid"]);
  writeSettings({ model: "opus", env: { ANTHROPIC_DEFAULT_OPUS_MODEL: "gw/big" } });
  assert.deepEqual(ids(listModelOptions()), ["gw/big"], "the model set with /model is the gateway's only one");
  writeSettings({ model: "gw/x", env: { ANTHROPIC_MODEL: "gw/x" } });
  assert.deepEqual(ids(listModelOptions()), ["gw/x"]);
});

await test("a conversation that opens does not wait for the CLI", async () => {
  writeSettings({});
  fs.writeFileSync(fakeCli, `#!${process.execPath}\nsetTimeout(() => {}, 60000);\n`);
  const { setupAiHandlers } = await import("../features/ai/aiSocket.js");
  const { AiManager } = await import("../features/ai/aiManager.js");
  const handlers = new Map();
  setupAiHandlers({ on: (event, fn) => handlers.set(event, fn), emit() {} }, { broadcast() {} }, new AiManager());
  const ask = () => new Promise((resolve) => handlers.get("ai:models")({ engine: "claude" }, resolve));
  const from = Date.now();
  const reply = await ask();
  assert.ok(Date.now() - from < 2000, `${Date.now() - from} ms`);
  assert.deepEqual(ids(reply.modelOptions), ["claude-sonnet-9", "claude-opus-9", "claude-opus-8", "claude-haiku-7"]);
});

await test("output that is not the handshake yields nothing", () => {
  assert.deepEqual(parseClaudeModelFrames(""), []);
  assert.deepEqual(parseClaudeModelFrames("noise\n{\"type\":\"system\"}\n"), []);
  assert.deepEqual(parseClaudeModelFrames(JSON.stringify({ type: "control_response", response: { subtype: "error" } })), []);
});

fs.rmSync(home, { recursive: true, force: true });
console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
