// Unit tests covering GUI transcript completeness & TUI historical conversation display:
// - Claude multi-block textOf, image-only turns, compaction logicalParentUuid, and stale last-prompt healing
// - Codex reasoning_text / raw_content extraction + deduplication + web_search_call + timestamps
// - Antigravity parallel same-name tool_calls unique IDs + terminal ERROR_MESSAGE + timestamps
// - buildTranscriptItems parallel tool_result matching by callId, diff/error items, and beforeIndex cursor pagination
// - terminalReplaySanitizer (T3 Code query/ESC[3J/DEC 2026 sanitization)
// - terminalHistoryRenderer (ANSI preamble rendering & ptyBufferHasConversationHistory detection)
// - ensureTerminalAgentRunning + buildInteractiveResumeCommand (codex --no-alt-screen, bare-shell launch, debounce)
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";

const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "tui-hydration-"));
process.env.HOME = tmp;
process.env.USERPROFILE = tmp;
process.env.ANTIGRAVITY_HOME = path.join(tmp, ".gemini", "antigravity-cli");

const { recoverFromClaudeTranscript, textOf } = await import("../features/ai/claudeTranscript.js");
const { recoverFromCodexTranscript, recoverFromAntigravityTranscript } = await import("../features/ai/transcript.js");
const { buildTranscriptItems, setupSessionHandlers, stripTerminalAnsi } = await import("../features/terminal/handlers/SessionHandler.js");
const { sanitizeTerminalReplay, sanitizeTerminalReplayBuffer } = await import("../features/terminal/terminalReplaySanitizer.js");
const { ptyBufferHasConversationHistory, renderTranscriptForTerminal } = await import("../features/terminal/terminalHistoryRenderer.js");
const { ensureTerminalAgentRunning, buildInteractiveResumeCommand, resolveSessionConversation } = await import("../features/terminal/sessionMode.js");

let pass = 0;
let fail = 0;
async function test(name, fn) {
  try {
    await fn();
    pass++;
    console.log(`  ✓ ${name}`);
  } catch (err) {
    fail++;
    console.error(`  ✗ ${name}\n    ${err.stack || err.message}`);
  }
}

try {
  // 1. Claude textOf multi-block + image-only
  await test("Claude textOf joins multiple text blocks, skips leading injected blocks, and preserves image-only turns", () => {
    const multi = {
      type: "user",
      message: {
        content: [
          { type: "text", text: "<command-name>/clear</command-name>" },
          { type: "text", text: "Actual user prompt line 1" },
          { type: "text", text: "Actual user prompt line 2" }
        ]
      }
    };
    assert.equal(textOf(multi), "Actual user prompt line 1\nActual user prompt line 2");

    const imgOnly = {
      type: "user",
      message: {
        content: [
          { type: "image", source: { type: "base64", data: "AAAA" } },
          { type: "image", source: { type: "base64", data: "BBBB" } }
        ]
      }
    };
    assert.equal(textOf(imgOnly), "[Image #1] [Image #2]");
  });

  // 2. Claude stale last-prompt healing vs genuine rewind + logicalParentUuid compaction
  await test("Claude liveTurns heals stale last-prompt leafUuid while keeping genuine rewinds cut", () => {
    const projectsDir = path.join(tmp, ".claude", "projects", "-tmp-repo");
    fs.mkdirSync(projectsDir, { recursive: true });

    const staleId = "11111111-aaaa-4bbb-cccc-111111111111";
    const lines = [
      { type: "user", uuid: "u1", parentUuid: null, message: { content: "first turn" } },
      { type: "assistant", uuid: "a1", parentUuid: "u1", message: { content: [{ type: "text", text: "reply 1" }] } },
      { type: "system", subtype: "compact_boundary", uuid: "cb1", parentUuid: null, logicalParentUuid: "a1" },
      { type: "user", uuid: "u2", parentUuid: "cb1", message: { content: "second turn after compaction" } },
      { type: "assistant", uuid: "a2", parentUuid: "u2", message: { content: [{ type: "text", text: "reply 2" }] } },
      { type: "user", uuid: "u3", parentUuid: "a2", message: { content: "third turn with network details" } },
      { type: "assistant", uuid: "a3", parentUuid: "u3", message: { content: [{ type: "text", text: "reply 3" }] } },
      // Stale trailing last-prompt whose lastPrompt names u3 while leafUuid lags at a1!
      { type: "last-prompt", leafUuid: "a1", lastPrompt: "third turn with network details" }
    ];
    fs.writeFileSync(path.join(projectsDir, `${staleId}.jsonl`), lines.map((l) => JSON.stringify(l)).join("\n"));

    const recovered = recoverFromClaudeTranscript("/tmp/repo", staleId);
    assert.deepEqual(
      recovered.filter((e) => e.event === "user_message").map((e) => e.data.text),
      ["first turn", "second turn after compaction", "third turn with network details"]
    );
    assert.deepEqual(
      recovered.filter((e) => e.event === "delta").map((e) => e.data.text),
      ["reply 1", "reply 2", "reply 3"]
    );

    // Genuine rewind: lastPrompt matches u1 (on a1's chain) -> u2/u3 MUST remain cut.
    const rewindId = "22222222-aaaa-4bbb-cccc-222222222222";
    const rewound = [
      ...lines.slice(0, 7),
      { type: "last-prompt", leafUuid: "a1", lastPrompt: "first turn" }
    ];
    fs.writeFileSync(path.join(projectsDir, `${rewindId}.jsonl`), rewound.map((l) => JSON.stringify(l)).join("\n"));
    const cut = recoverFromClaudeTranscript("/tmp/repo", rewindId);
    assert.deepEqual(cut.filter((e) => e.event === "user_message").map((e) => e.data.text), ["first turn"]);
  });

  // 3. Codex reasoning_text / raw_content + dedupe + web_search_call + timestamps
  await test("Codex recovers reasoning_text without duplication, maps web_search_call, and preserves timestamps", () => {
    const codexId = "01a23456-7890-7abc-def0-123456789abc";
    const codexCwd = "/tmp/codex-work";
    const codexDir = path.join(tmp, ".codex", "sessions", "2026", "12", "02");
    fs.mkdirSync(codexDir, { recursive: true });
    const rows = [
      { timestamp: "2026-12-02T01:00:00Z", type: "session_meta", payload: { cwd: codexCwd } },
      { timestamp: "2026-12-02T01:00:01Z", type: "response_item", payload: { type: "message", role: "user", content: [{ type: "text", text: "diagnose error" }] } },
      { timestamp: "2026-12-02T01:00:02Z", type: "event_msg", payload: { type: "item_completed", item: { type: "Reasoning", id: "r1", summary_text: [], raw_content: ["Inspecting logs first."] } } },
      { timestamp: "2026-12-02T01:00:02Z", type: "response_item", payload: { type: "reasoning", id: "r1", summary: [], content: [{ type: "reasoning_text", text: "Inspecting logs first." }] } },
      { timestamp: "2026-12-02T01:00:03Z", type: "response_item", payload: { type: "reasoning", id: "r2", summary: [], content: [{ type: "reasoning_text", text: "Found root cause." }] } },
      { timestamp: "2026-12-02T01:00:04Z", type: "response_item", payload: { type: "web_search_call", id: "ws1", action: { type: "search", query: "codex no-alt-screen" } } },
      { timestamp: "2026-12-02T01:00:05Z", type: "response_item", payload: { type: "message", role: "assistant", content: [{ type: "text", text: "Fixed it." }] } }
    ];
    fs.writeFileSync(path.join(codexDir, `rollout-2026-12-02T01-00-00-${codexId}.jsonl`), rows.map((r) => JSON.stringify(r)).join("\n"));

    const evs = recoverFromCodexTranscript(codexCwd, codexId, { full: true });
    const thinking = evs.filter((e) => e.event === "thinking").map((e) => e.data.text);
    assert.deepEqual(thinking, ["Inspecting logs first.", "Found root cause."]);
    const searches = evs.filter((e) => e.event === "tool_start" && e.data.name === "web_search");
    assert.equal(searches.length, 1);
    assert.equal(searches[0].data.input.query, "codex no-alt-screen");
    assert.equal(evs[0].timestamp, Date.parse("2026-12-02T01:00:01Z"));
  });

  // 4. Antigravity parallel same-name tool_calls + terminal ERROR_MESSAGE + timestamps
  await test("Antigravity disambiguates parallel same-name tool calls and keeps non-retry errors", () => {
    const agyId = "33333333-4444-5555-6666-777777777777";
    const logsDir = path.join(process.env.ANTIGRAVITY_HOME, "brain", agyId, ".system_generated", "logs");
    fs.mkdirSync(logsDir, { recursive: true });
    const rows = [
      { step_index: 0, type: "USER_INPUT", content: "read both files", created_at: "2026-12-02T02:00:00Z" },
      {
        step_index: 1,
        type: "PLANNER_RESPONSE",
        created_at: "2026-12-02T02:00:01Z",
        tool_calls: [
          { name: "read_file", args: { Path: "\"/a.txt\"" } },
          { name: "read_file", args: { Path: "\"/b.txt\"" } }
        ]
      },
      { step_index: 2, type: "GENERIC", content: "contents of a", created_at: "2026-12-02T02:00:02Z" },
      { step_index: 3, type: "GENERIC", content: "contents of b", created_at: "2026-12-02T02:00:02Z" },
      { step_index: 4, type: "ERROR_MESSAGE", error: "API error (attempt 1): EOF", created_at: "2026-12-02T02:00:03Z" },
      { step_index: 5, type: "ERROR_MESSAGE", error: "Quota exceeded.", created_at: "2026-12-02T02:00:04Z" },
      { step_index: 6, type: "PLANNER_RESPONSE", content: "Done.", created_at: "2026-12-02T02:00:05Z" }
    ];
    fs.writeFileSync(path.join(logsDir, "transcript_full.jsonl"), rows.map((r) => JSON.stringify(r)).join("\n"));

    const evs = recoverFromAntigravityTranscript("/tmp", agyId, { full: true });
    const starts = evs.filter((e) => e.event === "tool_start");
    assert.deepEqual(starts.map((e) => e.data.id), ["read_file-1-0", "read_file-1-1"]);
    const results = evs.filter((e) => e.event === "tool_result");
    assert.deepEqual(results.map((e) => [e.data.id, e.data.output]), [
      ["read_file-1-0", "contents of a"],
      ["read_file-1-1", "contents of b"]
    ]);
    const errs = evs.filter((e) => e.event === "error").map((e) => e.data.message);
    assert.deepEqual(errs, ["Quota exceeded."]);
    assert.equal(evs[0].timestamp, Date.parse("2026-12-02T02:00:00Z"));
  });

  // 5. buildTranscriptItems parallel tool_result matching + diff/error + beforeIndex cursor pagination
  await test("buildTranscriptItems matches parallel tool results by callId and paginates with beforeIndex", () => {
    const evs = [
      { event: "user_message", data: { text: "turn 1" } },
      { event: "tool_start", data: { id: "c1", name: "read_file", input: { path: "/a.js" } } },
      { event: "tool_start", data: { id: "c2", name: "read_file", input: { path: "/b.js" } } },
      { event: "tool_result", data: { id: "c1", name: "read_file", output: "out-A" } },
      { event: "tool_result", data: { id: "c2", name: "read_file", error: "ENOENT" } },
      { event: "diff", data: { file: "/a.js", patch: "-old\n+new" } },
      { event: "error", data: { message: "Tool pipeline warning" } },
      { event: "delta", data: { text: "answer 1" } },
      { event: "turn_complete", data: {} }
    ];
    const full = buildTranscriptItems(evs, 50);
    assert.equal(full.startIndex, 0);
    assert.equal(full.truncated, false);
    const tools = full.items.filter((x) => x.role === "tool");
    assert.equal(tools.length, 2);
    assert.equal(tools[0].detail, "out-A");
    assert.equal(tools[0].status, "done");
    assert.equal(tools[1].status, "error");
    assert.match(tools[1].detail, /ENOENT/);
    assert.match(tools[1].detail, /\+new/);
    assert.ok(full.items.some((x) => x.role === "terminal" && x.title === "Error" && x.text === "Tool pipeline warning"));

    // Cursor pagination walks backwards in chunks all the way to index 0.
    const page1 = buildTranscriptItems(evs, 2);
    assert.equal(page1.items.length, 2);
    assert.equal(page1.startIndex, full.totalCount - 2);
    assert.equal(page1.truncated, true);
    const page2 = buildTranscriptItems(evs, 2, page1.startIndex);
    assert.equal(page2.items.length, 2);
    assert.equal(page2.startIndex, page1.startIndex - 2);
    const page3 = buildTranscriptItems(evs, 10, page2.startIndex);
    assert.equal(page3.startIndex, 0);
    assert.equal(page3.truncated, false);
    assert.equal(page3.items.length + page2.items.length + page1.items.length, full.totalCount);
  });

  // 6. terminalReplaySanitizer strips queries, ESC[3J, closes dangling DEC 2026
  await test("terminalReplaySanitizer strips terminal queries & ESC[3J and closes unterminated DEC 2026", () => {
    const dirty = [
      "\x1b[32mHello\x1b[0m",
      "\x1b[3J",
      "\x1b[6n",
      "\x1b[c",
      "\x1b[>0q",
      "\x1b[?2026$p",
      "\x1b[?u",
      "\x1bP$qm\x1b\\",
      "\x1b]10;?\x07",
      "\x1b]4;0;?;1;?\x1b\\",
      "\x1b[?2026hLine after sync"
    ].join("");
    const cleaned = sanitizeTerminalReplay(dirty);
    assert.equal(cleaned, "\x1b[32mHello\x1b[0m\x1b[?2026hLine after sync\x1b[?2026l");
    const bufCleaned = sanitizeTerminalReplayBuffer(Buffer.from(dirty, "utf8")).toString("utf8");
    assert.equal(bufCleaned, cleaned);
  });

  // 7. terminalHistoryRenderer detection & ANSI preamble rendering
  await test("terminalHistoryRenderer detects missing PTY history and renders clean bounded ANSI preamble", () => {
    const items = [
      { role: "user", text: "How do we deploy TAO safely?" },
      { role: "thinking", text: "Checking backend-selfhost.md first." },
      { role: "tool", title: "read_file", text: "docs/backend-selfhost.md", status: "done" },
      { role: "assistant", text: "Run the sandboxed verifier first.\x1b[2JNo injection." }
    ];
    assert.equal(ptyBufferHasConversationHistory("➜  remotecoding ", items), false);
    assert.equal(ptyBufferHasConversationHistory("Antigravity CLI 1.5.20\n> Auto mode\n".repeat(80), items), false);
    assert.equal(
      ptyBufferHasConversationHistory("x".repeat(1300) + "\nHow do we deploy TAO safely?\n", items),
      true
    );
    const rendered = renderTranscriptForTerminal(items, { agent: "claude", title: "Deploy check" });
    assert.match(rendered, /Conversation History \(Claude Code · Deploy check · 1 turn\)/);
    assert.match(rendered, /How do we deploy TAO safely\?/);
    assert.match(rendered, /read_file/);
    assert.match(rendered, /Run the sandboxed verifier first\./);
    assert.match(rendered, /── Live Terminal ──/);
    // Embedded ESC in assistant text must be neutralized (not raw ESC[2J).
    assert.ok(!rendered.includes("\x1b[2J"));
  });

  // 8. ensureTerminalAgentRunning + buildInteractiveResumeCommand
  await test("ensureTerminalAgentRunning launches bare-shell codex with --no-alt-screen and debounces repeats", async () => {
    assert.equal(
      buildInteractiveResumeCommand("codex", "conv-123", true),
      "codex resume conv-123 --dangerously-bypass-approvals-and-sandbox --no-alt-screen"
    );
    const writes = [];
    const mockPty = { process: "zsh", write: (d) => writes.push(d) };
    const session = { pty: mockPty, agent: "codex", conversationId: "conv-123", cwd: "/tmp" };
    const sessions = new Map([["s1", session]]);
    const r1 = await ensureTerminalAgentRunning("s1", session, { sessions });
    assert.equal(r1.launched, true);
    assert.equal(writes.length, 1);
    assert.ok(writes[0].includes("codex resume conv-123"));
    assert.ok(writes[0].includes("--no-alt-screen"));

    const r2 = await ensureTerminalAgentRunning("s1", session, { sessions });
    assert.equal(r2.launched, false);
    assert.equal(writes.length, 1);

    session.transitioningToTerminalUntil = 0;
    mockPty.process = "codex";
    const r3 = await ensureTerminalAgentRunning("s1", session, { sessions });
    assert.equal(r3.launched, false);
    assert.equal(writes.length, 1);
  });

  // 9. End-to-end Socket.IO handler test (setupSessionHandlers):
  //    Verifies getSessionTranscript cursor pagination + joinSession ANSI preamble + bare-shell auto-resume!
  await test("setupSessionHandlers emits ANSI history preamble & auto-resumes on joinSession and paginates getSessionTranscript", async () => {
    const claudeDir = path.join(tmp, ".claude", "projects", "-tmp-e2e-proj");
    fs.mkdirSync(claudeDir, { recursive: true });
    const convId = "44444444-5555-6666-7777-888888888888";
    const e2eRows = [];
    for (let t = 1; t <= 5; t++) {
      e2eRows.push({ type: "user", uuid: `eu${t}`, parentUuid: t === 1 ? null : `ea${t - 1}`, message: { content: `Question number ${t} about architecture` } });
      e2eRows.push({ type: "assistant", uuid: `ea${t}`, parentUuid: `eu${t}`, message: { content: [{ type: "text", text: `Detailed answer for question ${t}` }] } });
    }
    fs.writeFileSync(path.join(claudeDir, `${convId}.jsonl`), e2eRows.map((r) => JSON.stringify(r)).join("\n"));

    const handlers = new Map();
    const emitted = [];
    const fakeSocket = {
      id: "sock-e2e",
      data: { approved: true, fragOut: true },
      on: (ev, fn) => handlers.set(ev, fn),
      emit: (ev, payload) => emitted.push({ ev, payload })
    };
    const ptyWrites = [];
    const fakePty = { process: "zsh", write: (d) => ptyWrites.push(d) };
    const e2eSession = {
      daemon: false,
      pty: fakePty,
      name: "E2E Claude",
      cwd: "/tmp/e2e-proj",
      workspacePath: "/tmp/e2e-proj",
      agent: "claude",
      conversationId: convId,
      buffer: ["\x1b[3J\x1b[6n➜  e2e-proj "]
    };
    const e2eSessions = new Map([["sess-e2e", e2eSession]]);
    setupSessionHandlers(fakeSocket, null, e2eSessions, new Map(), {}, []);

    // A) getSessionTranscript cursor pagination
    const getTranscript = (req) => new Promise((resolve) => handlers.get("getSessionTranscript")(req, resolve));
    const pageTail = await getTranscript({ sessionId: "sess-e2e", maxItems: 4 });
    assert.equal(pageTail.success, true);
    assert.equal(pageTail.totalCount, 10);
    assert.equal(pageTail.startIndex, 6);
    assert.equal(pageTail.truncated, true);
    assert.equal(pageTail.items.length, 4);

    const pagePrev = await getTranscript({ sessionId: "sess-e2e", maxItems: 4, beforeIndex: pageTail.startIndex });
    assert.equal(pagePrev.startIndex, 2);
    assert.equal(pagePrev.truncated, true);
    assert.equal(pagePrev.items.length, 4);

    const pageFirst = await getTranscript({ sessionId: "sess-e2e", maxItems: 4, beforeIndex: pagePrev.startIndex });
    assert.equal(pageFirst.startIndex, 0);
    assert.equal(pageFirst.truncated, false);
    assert.equal(pageFirst.items.length, 2);
    assert.equal(pageFirst.items[0].text, "Question number 1 about architecture");

    // B) joinSession emits sanitized replay + ANSI conversation history preamble AND launches bare-shell resume!
    const joinAck = await new Promise((resolve) => handlers.get("joinSession")({ sessionId: "sess-e2e", cols: 100, rows: 30 }, resolve));
    assert.equal(joinAck.success, true);

    const preamblePackets = emitted.filter((e) => e.ev === "output" && e.payload.replay === true && e.payload.modeRestore === true);
    assert.ok(preamblePackets.length >= 1, "joinSession must emit ANSI conversation history preamble for bare-shell session");
    const preambleText = Buffer.concat(preamblePackets.map((e) => e.payload.data)).toString("utf8");
    assert.match(preambleText, /Question number 1 about architecture/);
    assert.match(preambleText, /Detailed answer for question 5/);
    assert.match(preambleText, /Live Terminal/);

    const tailPackets = emitted.filter((e) => e.ev === "output" && !e.payload.modeRestore);
    const tailText = Buffer.concat(tailPackets.map((e) => e.payload.data)).toString("utf8");
    assert.ok(!tailText.includes("\x1b[3J"), "ESC[3J must be stripped from replayed tail");
    assert.ok(!tailText.includes("\x1b[6n"), "DSR query ESC[6n must be stripped from replayed tail");

    // Give setImmediate a tick to run ensureTerminalAgentRunning.
    await new Promise((r) => setTimeout(r, 40));
    assert.equal(ptyWrites.length, 1, "bare-shell agent session must auto-launch CLI resume on joinSession");
    assert.ok(ptyWrites[0].includes(`claude --resume ${convId}`));
  });

  // 10. Missing conversationId recovery via truncated session title + ESC(B charset stripping in PTY fallback
  await test("resolveSessionConversation recovers missing conversationId by truncated title and stripTerminalAnsi strips ESC(B", async () => {
    const cwd = path.join(tmp, "video-proj");
    fs.mkdirSync(cwd, { recursive: true });
    const encoded = cwd.replace(/[/\\:]/g, "-");
    const claudeDir = path.join(tmp, ".claude", "projects", encoded);
    fs.mkdirSync(claudeDir, { recursive: true });

    const missingConvId = "5c7b9af3-2efc-4a1e-bf03-114b1947e5bb";
    const otherConvId = "4c0adc50-8689-43cd-a694-20956e886f3d";
    const fullPrompt = "① 定规格\n制作一条关于【生命与时间】的短片。\n\n时长【30秒】，1920×1080横屏，30fps。";
    fs.writeFileSync(
      path.join(claudeDir, `${missingConvId}.jsonl`),
      [
        JSON.stringify({ type: "user", uuid: "v1", parentUuid: null, cwd, message: { content: [{ type: "text", text: fullPrompt }] } }),
        JSON.stringify({ type: "assistant", uuid: "v2", parentUuid: "v1", message: { content: [{ type: "text", text: "好的，先为你规划 30 秒分镜脚本。" }] } }),
        JSON.stringify({ type: "last-prompt", leafUuid: "v2", lastPrompt: fullPrompt })
      ].join("\n")
    );
    fs.writeFileSync(
      path.join(claudeDir, `${otherConvId}.jsonl`),
      [
        JSON.stringify({ type: "user", uuid: "o1", parentUuid: null, cwd, message: { content: "另一个对话的开头问题" } }),
        JSON.stringify({ type: "assistant", uuid: "o2", parentUuid: "o1", message: { content: [{ type: "text", text: "另一个回复" }] } }),
        JSON.stringify({ type: "last-prompt", leafUuid: "o2", lastPrompt: "另一个对话的开头问题" })
      ].join("\n")
    );

    const sessions = new Map([
      ["sess-other", { name: "另一个对话", autoNamed: true, createdAt: Date.now() - 10000, cwd, agent: "claude", conversationId: otherConvId }],
      ["sess-missing", {
        name: "① 定规格 制作一条关于【生命与时间】的短片。 时长【30秒】，1920×10…",
        autoNamed: true,
        createdAt: Date.now() - 5000,
        cwd,
        agent: "claude",
        buffer: ["\x1b(B\x1b[0m\x1b)0"]
      }]
    ]);

    const conv = await resolveSessionConversation("sess-missing", sessions);
    assert.deepEqual(conv, { agent: "claude", id: missingConvId });
    assert.equal(sessions.get("sess-missing").conversationId, missingConvId);

    // PTY ANSI sanitizer must strip ECMA-48 charset designators (ESC ( B / ESC ) 0) so "(B" never leaks as a bubble.
    assert.equal(stripTerminalAnsi("\x1b(B\x1b[0m\x1b)0"), "");
    assert.equal(stripTerminalAnsi("\x1b(BHello\x1b(B World\x1b#8"), "Hello World");
  });
} finally {
  fs.rmSync(tmp, { recursive: true, force: true });
}

console.log(`\n=== tuiAndTranscriptHydration: ${pass} passed, ${fail} failed ===`);
process.exit(fail ? 1 : 0);
