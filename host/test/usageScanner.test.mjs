import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import test from "node:test";
import { decodeProtobuf, lookupRate, parseLiteLLMRates, scanUsageSummary } from "../features/quotaTracker/usageScanner.js";
import { Connection } from "../transport/Connection.js";

test("scanUsageSummary aggregates Claude and Codex JSONL logs with dedupe and pricing", () => {
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "9vibe-usage-scanner-"));
  try {
    const claudeDir = path.join(tmp, ".claude", "projects", "demo");
    const codexDir = path.join(tmp, ".codex", "sessions", "2026", "11", "26");
    fs.mkdirSync(claudeDir, { recursive: true });
    fs.mkdirSync(codexDir, { recursive: true });

    const now = new Date();
    const ts = new Date(now.getTime() - 120_000).toISOString();

    // Two Claude lines sharing message.id + requestId should dedupe keeping max per token channel
    const claudeLines = [
      JSON.stringify({
        type: "assistant",
        timestamp: ts,
        sessionId: "s1",
        requestId: "r1",
        message: {
          id: "m1",
          model: "claude-opus-5-5",
          usage: {
            input_tokens: 1000,
            cache_read_input_tokens: 5000,
            cache_creation_input_tokens: 2000,
            output_tokens: 500
          }
        }
      }),
      JSON.stringify({
        type: "assistant",
        timestamp: ts,
        sessionId: "s1",
        requestId: "r1",
        message: {
          id: "m1",
          model: "claude-opus-5-5",
          usage: {
            input_tokens: 1000,
            cache_read_input_tokens: 5000,
            cache_creation_input_tokens: 2000,
            output_tokens: 1500
          }
        }
      })
    ].join("\n");
    fs.writeFileSync(path.join(claudeDir, "chat.jsonl"), claudeLines, "utf8");

    const codexLines = [
      JSON.stringify({ type: "session_meta", timestamp: ts, payload: { id: "c1" } }),
      JSON.stringify({ type: "turn_context", timestamp: ts, payload: { model: "gpt-5.4" } }),
      JSON.stringify({
        type: "event_msg",
        timestamp: ts,
        payload: {
          type: "token_count",
          info: {
            last_token_usage: {
              input_tokens: 4000,
              cached_input_tokens: 1000,
              output_tokens: 600,
              reasoning_output_tokens: 200,
              total_tokens: 4600
            },
            total_token_usage: {
              input_tokens: 4000,
              cached_input_tokens: 1000,
              output_tokens: 600,
              reasoning_output_tokens: 200,
              total_tokens: 4600
            }
          }
        }
      })
    ].join("\n");
    fs.writeFileSync(path.join(codexDir, "rollout.jsonl"), codexLines, "utf8");

    const summary = scanUsageSummary({ windowDays: 7, force: true, homeDir: tmp, now });
    assert.equal(summary.success, true);
    assert.equal(summary.windowDays, 7);
    assert.equal(summary.isHourly, false);
    // Claude: 1000 + 5000 + 2000 + 1500 = 9500; Codex: 3000 + 1000 + 600 = 4600 -> 14100
    assert.equal(summary.totalTokens, 14100);
    assert.equal(summary.sessions, 2);
    assert.equal(summary.providers.length, 2);
    assert.equal(summary.models.length, 2);
    assert.ok(summary.costUsd > 0, "expected positive API cost estimate");
    assert.ok(summary.cacheSavingsUsd > 0, "expected positive cache savings");
    assert.equal(summary.periods.length, 7);
  } finally {
    fs.rmSync(tmp, { recursive: true, force: true });
  }
});

test("scanUsageSummary supports 24h hourly bucketing and empty home directories", () => {
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "9vibe-usage-empty-"));
  try {
    const summary = scanUsageSummary({ windowDays: 1, force: true, homeDir: tmp, now: new Date() });
    assert.equal(summary.success, true);
    assert.equal(summary.isHourly, true);
    assert.equal(summary.totalTokens, 0);
    assert.equal(summary.costUsd, 0);
    assert.equal(summary.providers.length, 0);
    assert.equal(summary.periods.length, 24);
  } finally {
    fs.rmSync(tmp, { recursive: true, force: true });
  }
});

test("parseLiteLLMRates overrides built-in rates with first-party bare aliases and preserves null cache fallback", () => {
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "9vibe-usage-rates-"));
  try {
    const t3Dir = path.join(tmp, ".t3", "userdata");
    const claudeDir = path.join(tmp, ".claude", "projects", "demo");
    fs.mkdirSync(t3Dir, { recursive: true });
    fs.mkdirSync(claudeDir, { recursive: true });

    const liteLLM = {
      "anthropic/claude-opus-4-6": {
        input_cost_per_token: 0.000005,
        output_cost_per_token: 0.000025,
        cache_read_input_token_cost: null,
        cache_creation_input_token_cost: 0.00000625
      },
      "openrouter/anthropic/claude-opus-4-6": {
        input_cost_per_token: 0.000099,
        output_cost_per_token: 0.000199
      }
    };
    fs.writeFileSync(path.join(t3Dir, "usage-model-rates.json"), JSON.stringify(liteLLM), "utf8");

    const parsed = parseLiteLLMRates(liteLLM);
    const hit = lookupRate("claude-opus-4-6", parsed);
    assert.ok(hit);
    assert.equal(hit.input, 0.000005);
    assert.equal(hit.output, 0.000025);
    // null cache_read_input_token_cost must fall back to input, NOT Number(null) === 0
    assert.equal(hit.cacheRead, 0.000005);

    const now = new Date();
    const ts = new Date(now.getTime() - 60_000).toISOString();
    fs.writeFileSync(
      path.join(claudeDir, "opus.jsonl"),
      JSON.stringify({
        type: "assistant",
        timestamp: ts,
        sessionId: "s-opus",
        requestId: "r-opus",
        message: {
          id: "m-opus",
          model: "claude-opus-4-6",
          usage: {
            input_tokens: 1_000_000,
            cache_read_input_tokens: 1_000_000,
            cache_creation_input_tokens: 0,
            output_tokens: 0
          }
        }
      }),
      "utf8"
    );

    const summary = scanUsageSummary({ windowDays: 7, force: true, homeDir: tmp, now });
    // 1M input ($5) + 1M cacheRead ($5 fallback when null) = $10.00
    assert.ok(Math.abs(summary.costUsd - 10.0) < 1e-9, `expected $10.00, got ${summary.costUsd}`);
  } finally {
    fs.rmSync(tmp, { recursive: true, force: true });
  }
});

test("decodeProtobuf decodes negative 10-byte int64 varints as signed negative numbers", () => {
  // Field 2 (tag 0x10), varint -1 (10 bytes: 9x 0xff, 1x 0x01)
  const buf = Buffer.from([0x10, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x01]);
  const decoded = decodeProtobuf(buf);
  assert.ok(decoded instanceof Map);
  assert.equal(decoded.get(2)?.[0]?.int, -1);
});

test("Connection.detach ignores stale carrier after reattach", () => {
  const conn = new Connection({ deviceId: "dev", peerId: "dev:ios-1" });
  const staleCarrier = { id: "old", ready: true, close() {} };
  const liveCarrier = { id: "new", ready: true, close() {} };
  conn.attach("ws", staleCarrier);
  conn.attach("ws", liveCarrier);
  // Stale socket closing later must NOT detach liveCarrier
  assert.equal(conn.detach("ws", staleCarrier), false);
  assert.equal(conn.carrier("ws"), liveCarrier);
  assert.equal(conn.hasCarrier("ws"), true);
  assert.equal(conn.detach("ws", liveCarrier), true);
  assert.equal(conn.hasCarrier("ws"), false);
});
