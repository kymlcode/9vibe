// The automatic pass that edits other tools' config files must be off unless asked for.
// Run: node test/autoIntegrations.test.mjs
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { test } from "node:test";

// Sandbox the state dir BEFORE the modules load: PATHS is computed at import time.
const HOME = fs.mkdtempSync(path.join(os.tmpdir(), "vibe9-integ-"));
process.env.VIBE9_HOME = HOME;
delete process.env.VIBE9_AUTO_INTEGRATIONS;
const { isAutoIntegrationEnabled } = await import("../lib/integrations.js");
const SETTINGS = path.join(HOME, "config", "settings.json");
const writeSettings = (text) => { fs.mkdirSync(path.dirname(SETTINGS), { recursive: true }); fs.writeFileSync(SETTINGS, text); };

const never = () => { throw new Error("settings must not be read when the env decides"); };

test("off by default: no env, empty settings", () => {
  assert.equal(isAutoIntegrationEnabled({}, () => ({})), false);
});

test("off when the setting is missing, false, or not exactly true", () => {
  for (const v of [undefined, false, null, 0, "true", "1", 1, "yes"]) {
    assert.equal(isAutoIntegrationEnabled({}, () => ({ autoIntegrations: v })), false, `setting ${JSON.stringify(v)}`);
  }
});

test("on only when the setting is exactly true", () => {
  assert.equal(isAutoIntegrationEnabled({}, () => ({ autoIntegrations: true })), true);
});

test("env 1 forces on, without reading settings", () => {
  assert.equal(isAutoIntegrationEnabled({ VIBE9_AUTO_INTEGRATIONS: "1" }, never), true);
});

test("env 0 forces off even if the setting says on", () => {
  assert.equal(isAutoIntegrationEnabled({ VIBE9_AUTO_INTEGRATIONS: "0" }, never), false);
});

test("any other env value falls back to the setting", () => {
  assert.equal(isAutoIntegrationEnabled({ VIBE9_AUTO_INTEGRATIONS: "true" }, () => ({ autoIntegrations: true })), true);
  assert.equal(isAutoIntegrationEnabled({ VIBE9_AUTO_INTEGRATIONS: "" }, () => ({})), false);
});

test("real settings file: absent is off, true is on, corrupt is off", () => {
  assert.equal(isAutoIntegrationEnabled({}), false, "no file yet");
  writeSettings(JSON.stringify({ autoIntegrations: true }));
  assert.equal(isAutoIntegrationEnabled({}), true, "file says true");
  writeSettings(JSON.stringify({ autoIntegrations: "true" }));
  assert.equal(isAutoIntegrationEnabled({}), false, "a string is not opt-in");
  writeSettings("{ not json");
  assert.equal(isAutoIntegrationEnabled({}), false, "corrupt file must not turn it on");
});

test.after(() => fs.rmSync(HOME, { recursive: true, force: true }));
