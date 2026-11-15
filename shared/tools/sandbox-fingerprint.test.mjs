// What the sandbox's "real home changed" check compares for ~/.claude.json. Runs on FIXTURE JSON only: the real file is written
// by every Claude Code session on the machine, so a test must never edit it.
// Run: node shared/tools/sandbox-fingerprint.test.mjs
import assert from "node:assert/strict";
import { relevantPartOfClaudeJson as part } from "./lib/sandbox.mjs";

const base = { numStartups: 1, tipsHistory: {}, mcpServers: { matte: { url: "x" } },
  projects: { "/a": { mcpServers: {}, allowedTools: [] }, "/b": { mcpServers: { foo: { url: "y" } } } } };
const same = (a, b, why) => assert.equal(part(Buffer.from(JSON.stringify(a))).toString(), part(Buffer.from(JSON.stringify(b))).toString(), why);
const differ = (a, b, why) => assert.notEqual(part(Buffer.from(JSON.stringify(a))).toString(), part(Buffer.from(JSON.stringify(b))).toString(), why);

// Churn Claude Code causes by itself must NOT look like a host rewriting the file.
same(base, { ...base, numStartups: 99, tipsHistory: { t: 1 } }, "counters and tips");
same(base, { ...base, projects: { ...base.projects, "/new/dir": { mcpServers: {}, allowedTools: [], lastCost: 3 } } }, "a new project entry with no MCP servers");
same(base, { ...base, projects: { ...base.projects, "/a": { mcpServers: {}, allowedTools: ["Bash"], hasTrustDialogAccepted: true } } }, "other per-project state");
same(base, { ...base, projects: { "/b": base.projects["/b"] } }, "a project with no servers disappearing");

// What a host registering itself looks like MUST be seen.
differ(base, { ...base, mcpServers: { ...base.mcpServers, "9vibe": { url: "http://127.0.0.1:2308/mcp" } } }, "a top-level MCP entry appears");
differ(base, { ...base, mcpServers: {} }, "a top-level MCP entry disappears");
differ(base, { ...base, projects: { ...base.projects, "/a": { mcpServers: { "9vibe": {} } } } }, "an MCP entry appears in a project that had none");
differ(base, { ...base, projects: { ...base.projects, "/b": { mcpServers: { foo: { url: "y" }, "9vibe": {} } } } }, "an MCP entry appears in a project that had one");
differ(base, { ...base, projects: { ...base.projects, "/c": { mcpServers: { "9vibe": {} } } } }, "an MCP entry in a brand-new project");

// Not valid JSON (a write in progress): the raw bytes are compared, so it reads as a change rather than hiding one.
assert.ok(Buffer.isBuffer(part(Buffer.from("{ not json"))));
console.log("sandbox claude.json fingerprint: ok");
