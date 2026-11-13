# De-branding scan

Root: `/Users/zhimakankan/remotecoding/9vibe`
Allowed locations (not counted): LICENSE, NOTICE, MODIFICATIONS.md, docs, shared, gitbook, host/README.md

**10 occurrences in 6 files** (290 more in allowed locations).

## By class

| class | count |
|---|---|
| author-name | 10 |

## By top-level dir

| dir | count |
|---|---|
| host | 8 |
| web | 2 |

## Top 25 files

- 3  host/features/ai/models.js
- 3  host/test/aiModels.test.mjs
- 1  host/features/ai/adapters/ompAdapter.js
- 1  host/features/terminal/opencodeStt.js
- 1  web/features/ai/lib/modelSections.js
- 1  web/features/jarvis/components/JarvisChatPanel.jsx

## References to the upstream author (10)

- `host/features/ai/adapters/ompAdapter.js:117` const displayLabel = m.provider === "9router" ? m.id : (m.name || `${m.provider}/${m.id}`);
- `host/features/ai/models.js:465` const displayLabel = m.provider === "9router" ? m.id : (m.name || m.id);
- `host/features/ai/models.js:515` // 9router in TUI displays m.id (e.g. ag/claude-sonnet-4-6, bzl/...); others use m.name || m.id
- `host/features/ai/models.js:516` const displayLabel = m.provider === "9router" ? m.id : (m.name || m.id);
- `host/features/terminal/opencodeStt.js:4` // session headers. Recipe verified against live probes (mirrors 9router's
- `host/test/aiModels.test.mjs:97` { id: "ag/gemini-3.8-flash-high", provider: "9router", contextWindow: 128000 },
- `host/test/aiModels.test.mjs:104` "9router/ag/gemini-3.8-flash-high",
- `host/test/aiModels.test.mjs:107` assert.equal(options[0].label, "ag/gemini-3.8-flash-high", "9router shows its raw id");
- `web/features/ai/lib/modelSections.js:14` if (provider === "9router") return "9Router";
- `web/features/jarvis/components/JarvisChatPanel.jsx:72` Chat to coordinate — e.g. “create a demo task in 9router”, “who is free?”, “what is that worker doing?”

