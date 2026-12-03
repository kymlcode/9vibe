// Unit tests for Mac companion host localhost endpoints:
// 1. host/api/sessions.js: enrichSessionsWithStatuses attaches agent/status/message/conversationId cleanly.
// 2. host/features/quotaTracker/quotaTrackerSocket.js: getQuotaSnapshot export & TTL cache contract.
// 3. host/index.js: /api/quota route stays localhost-only (must NEVER carry public: true).
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

import { enrichSessionsWithStatuses } from "../api/sessions.js";
import { applyEvent, setConversationId, forgetSession, getStatuses } from "../features/terminal/statusManager.js";
import { getQuotaSnapshot } from "../features/quotaTracker/quotaTrackerSocket.js";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
let pass = 0, fail = 0;
const test = async (name, fn) => {
  try { await fn(); pass++; console.log(`  ok  ${name}`); }
  catch (e) { fail++; console.error(`  FAIL  ${name}\n    ${e.stack || e.message}`); }
};

await test("enrichSessionsWithStatuses merges live agent status, message, and conversationId while defaulting idle", () => {
  const s1 = "mac-test-s1";
  const s2 = "mac-test-s2";
  try {
    applyEvent({ type: "working", sessionId: s1, tool: "claude" });
    applyEvent({ type: "blocked", sessionId: s1, tool: "claude", message: "Approve rm -rf?" });
    setConversationId(s1, "claude", "conv-abc-123", "hook");

    const enriched = enrichSessionsWithStatuses([
      { id: s1, name: "Workspace", cwd: "/tmp/proj", foregroundProcess: "claude" },
      { id: s2, name: "Shell", cwd: "/tmp", foregroundProcess: "zsh" },
    ], getStatuses());

    assert.equal(enriched.length, 2);
    assert.equal(enriched[0].agent, "claude");
    assert.equal(enriched[0].agentStatus, "blocked");
    assert.equal(enriched[0].agentMessage, "Approve rm -rf?");
    assert.equal(enriched[0].conversationId, "conv-abc-123");
    assert.equal(enriched[0].cwd, "/tmp/proj");

    assert.equal(enriched[1].agent, null);
    assert.equal(enriched[1].agentStatus, "idle");
    assert.equal(enriched[1].agentMessage, null);
    assert.equal(enriched[1].conversationId, null);
  } finally {
    forgetSession(s1);
    forgetSession(s2);
  }
});

await test("getQuotaSnapshot is exported as an async function returning structured snapshot", async () => {
  assert.equal(typeof getQuotaSnapshot, "function");
  const snap = await getQuotaSnapshot();
  assert.equal(typeof snap.success, "boolean");
  if (snap.success) {
    assert.equal(typeof snap.providers, "object");
    assert.ok(snap.providers !== null);
    assert.ok("claude" in snap.providers);
    assert.ok("codex" in snap.providers);
  }
});

await test("/api/quota route in host/index.js is registered and strictly localhost-only (not public)", () => {
  const indexSrc = fs.readFileSync(path.join(__dirname, "..", "index.js"), "utf8");
  const quotaLine = indexSrc.split("\n").find((l) => l.includes('"/api/quota"'));
  assert.ok(quotaLine, "expected /api/quota route in host/index.js");
  assert.equal(/\bpublic\s*:\s*true\b/.test(quotaLine), false, "/api/quota must NOT be marked public: true");
});

console.log(`\nmacHostApi: ${pass} passed, ${fail} failed`);
if (fail > 0) process.exit(1);
