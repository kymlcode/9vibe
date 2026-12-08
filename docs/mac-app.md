# The Mac app (menu bar)

`mac/` is a native SwiftUI app for the computer side. It replaces `shared/tools/host-real.sh` and the terminal menu for everyday use:
it starts and stops the host, shows the pairing code and QR code, asks you to approve each new phone, lists and removes phones,
and shows whether Screen Recording and Accessibility (what remote desktop needs) are on. Why SwiftUI and not Tauri (what upstream
9remote ships): no Rust toolchain, nothing to build for a web UI, and the two macOS permissions are granted to **this app** when it
starts the host (the host is its child), not to Terminal or `node`. Windows and Linux are not covered; upstream's Tauri shell in
`desktop/` is untouched and is still the only route there (its host install step downloads an npm package named `9vibe` that does not exist: see `desktop/README.md`).

- `mac/MacCore`: the logic, as a Swift package with tests (`cd mac/MacCore && swift test`, 44 tests): finding Node (22.14 or newer) and the host folder, the host's environment, the preflight rules, the host's local API client (`127.0.0.1` loopback-only: state/transport, connections, pending/approved/rejected devices, rename/disconnect/auto-approve, live sessions + agent status, system stats, sleep inhibit, remote/desktop toggles, logs, live AI quota), the port probe, the QR code, the child process, and the LaunchAgent watchdog supervisor.
- `mac/App`: the native macOS app (`project.yml` is the source of truth, v0.1.30; regenerate with XcodeGen 2.46.0 like `ios/App`, see `docs/ios-app.md`). Features a compact menu bar popover (live agent activity pills, inline pending approval banner, quick-jump pills, QR pairing, quick Remote Access / Remote Desktop toggles, and **Open Dashboard**) plus a resizable `NavigationSplitView` **Dashboard window** (open from the popover, `⌘O`, by opening the app again, or with `--window`) with 5 sections:
  1. **Overview**: host telemetry card (hostname, LAN URL copy, connected clients, terminal count, signaling state, host RAM, uptime), inline pending approvals, side-by-side QR pairing & permissions/remote toggles.
  2. **Devices**: pending approvals, approved phones with live online/WS/RTC badges, rename sheet, disconnect, remove, rejected devices (approve/clear), and auto-approve toggle.
  3. **Sessions & Agents**: summary counters (`Total`, `Working`, `Needs input`, `Done`), live terminal & AI agent rows with foreground process, status badge, working directory, Reveal in Finder, and Close terminal confirmation.
  4. **AI Quota**: live `/api/quota` usage bars (5h Session, Weekly, Monthly) with threshold colors and reset countdowns across configured CLI subscriptions.
  5. **Logs & Settings**: host startup/watchdog/sleep-prevention controls, checkout folder picker, native macOS local task alerts (`UNUserNotificationCenter` when an agent finishes or needs input, with test alert button), and searchable live host logs viewer.
- Build: `xcodebuild -project mac/App/9VibeMac.xcodeproj -scheme NineVibeMac -configuration Debug -destination 'platform=macOS' -allowProvisioningUpdates build` (signed with the Apple Development certificate of team AQ63PRVMQC, so the permission grants stay with the app across rebuilds; `-configuration Release` builds the release bundle identically).

## What it does at start

1. If a 9Vibe host already answers on port 2308 (for example one started with `host-real.sh`), the app **attaches** to it and never stops or restarts it. Quitting the app leaves it running.
2. If the port is free, and Node 22.14+ and the host folder are found, and no `~/.9vibe/.env` or `host/.env` exists, it starts `node host/cli/index.js start` with the same environment `host-real.sh` fixes (`HostEnvironment`: relay tunnel, `VIBE9_BIND_HOST=127.0.0.1`, no integrations writes, no self-update, a few inherited variables removed) and stops it again when the app quits. The terminal daemon (the phone's open terminals) is a separate process and keeps running.
3. If **anything else** listens on 2308 it refuses and says so. This is a hard rule: the host's start path runs `kill -9` on whatever listens on 2308 (the port is hard-coded; `PORT` is ignored), and a busy listener whose queue is full counts as in use.

New phones: the app asks (Deny is the default button; nothing is approved by timing out) and shows the first 12 characters of the device id and the address, the same as the terminal menu. If both the terminal menu and the app run, either can answer.

## Where the host comes from (first version)

The app starts the host from a **source checkout** (`~/remotecoding/9vibe`, `~/9vibe`, `~/Developer/9vibe`, a folder you choose once, or a copy bundled in the app's Resources under `9vibe/`). It does not yet bundle Node or the host, so it is not an installable product for other people: packaging (host with production dependencies and Node inside the app, Developer ID signing, notarization) is the next step. No Mac App Store: the app starts Node, the host captures the screen and moves the mouse, none of which the sandbox allows.

## Verified (2026-11-26, v0.1.30) and NOT verified

Verified:
- `swift test` in `mac/MacCore`: **44/44 tests passing** (covering all 8 safety invariants including never decoding `permanentKey` and loopback-only requests, plus all new `HostAPI` v0.1.30 endpoints: `/api/version`, `/api/connections`, `/api/device/rejected`, `/api/device/approve-rejected`, `/api/device/clear-rejected`, `/api/device/disconnect`, `/api/device/label`, `/api/device/auto-approve`, `/api/desktop/toggle`, `/api/remote/enabled`, `/api/sleep-inhibit`, `/api/sessions`, `/api/sessions/delete`, `/api/system/stats`, `/api/logs`, `/api/logs/clear`, `/api/quota` + countdown formatting & provider ordering).
- Host localhost API tests: `host/test/macHostApi.test.mjs` (3/3 passing: `/api/sessions` agent status enrichment, `getQuotaSnapshot()` export, and assertion that `/api/quota` remains localhost-only without `public: true`), `host/test/stage6AndFixes.test.mjs` (10/10), `host/test/statusManager.test.mjs`, and ESLint clean across all modified host JS files.
- `NineVibeMac` v0.1.30 builds cleanly with **zero Swift warnings** in both **Debug** and **Release** (`xcodebuild -scheme NineVibeMac -destination 'platform=macOS' -allowProvisioningUpdates build`, signed with Apple Development cert `L3DBWXB3WM`) with Simplified Chinese (`zh-Hans`) localization for the redesigned popover and 5-section Dashboard window.
- Earlier live attach verification (2026-11-20): attached to a real running host without touching it, read state/devices/permissions in Chinese, and QR code scanned back cleanly via CoreImage.

NOT verified: **restarting the live host on port 2308** (left the user's running host PID 12450 and running menu bar app untouched; restarting the host activates the newly added `/api/quota` route and `/api/sessions` agent status fields on port 2308), live interactive clicking through the new v0.1.30 Dashboard window against the running host, live macOS `UNUserNotificationCenter` banner delivery during an agent transition, making a real one-time pairing code against the live backend, approval dialog with a real phone, Developer ID signing/notarization/DMG distribution, Intel Macs, macOS older than 14.

## Workbench window (v0.2.0, 2026-11-26) — modelled on T3 Code

Reference: `pingdotgg/t3code` (MIT) cloned read-only to `/Users/zhimakankan/remotecoding/reference/t3code` (outside every repository; commit `d878f7b`). Only architecture and interaction patterns were taken, no code, names, icons or visual identity. Comparison report: conversation artifact `t3code-vs-9vibe-mac.md`.

The Mac app is now also a **client**: a three-column workbench window (opened from the menu bar "Open Workbench", `⇧⌘W`, by opening the app again / clicking its Dock icon, or `--workbench`). While it is open the app takes a Dock icon (badged with the sessions waiting for you) and a real menu bar (App / Edit / Window, so ⌘C ⌘V ⌘A work in text fields); closing it returns to menu-bar-only.

- `mac/WorkbenchCore` (new Swift package, depends on `ios/VibeTransport` + `ios/VibeProtocol` unchanged; `swift test`: **14/14**):
  - `ComputerProfile` / `ComputerStore` (`~/Library/Application Support/9Vibe/mac-workbench.json`, mode 0600, atomic, corrupt file moved aside) / `KeychainSecretStore` (service `cc.9vibe.mac.workbench.credentials`, this device only). Device id `mac-<uuid>`.
  - `ComputerSession`: connect / first pairing / reconnect loop (0.3 → 20 s, repeats only for lost/unreachable/offline), live terminals, workspaces and agent statuses (`statusState` hydrates silently, later changes are reported), create/close/rename terminals, start an agent (types its command after 2 s), resume a past conversation (claimed), transcripts, files/git/quota/desktop accessors.
  - `ConversationModel` (TUI → GUI): polls the host's structured transcript (`getSessionTranscript`: user / assistant / thinking / tool) — 1.2 s while working, 2 s while blocked, 6 s idle; prompts go into the same PTY (multi-line as bracketed paste, then Enter); approval answers and interrupts are keystrokes (`ApprovalKeys`: Claude/Antigravity/Gemini/Kimi `1`/`2`, Codex `y`/`a`, others Enter; deny = Esc; interrupt = Esc, Ctrl-C for a shell). `TimelineEntry` folds consecutive tool steps into one work-log row.
  - `SessionGrouping` (sidebar sections Needs you / Working / Finished / Idle, filter, Dock badge count), `UnifiedDiff` parser, `ReviewComment` (diff line comments → one agent message).
- `mac/App/Sources/Workbench/*`: sidebar (computers → sessions by lifecycle, context menu: open as conversation/terminal, rename, copy path, reveal in Finder, close), conversation view (Markdown + copyable code cards, collapsible thinking and tool steps, pending prompts, working timer, **approval banner** with Allow / Always Allow / Deny and an inline terminal), composer (Enter sends, Shift-Enter new line, quick keys Esc ⌃C ↑ ↓ Tab ⏎, review-comment chips), embedded **SwiftTerm terminal** (⌘1 / ⌘2 toggle; replay with `ESC[3J` stripped, 50 000-line scrollback, query answers during replay dropped), inspector (⌥⌘I) with **Review** (branch switch, pull/push, history, changed files, colored diff with old/new line numbers, click/shift-click lines → comment, stage/unstage/discard, commit, "Ask Agent" to review / commit / push), **Files** (browse, filter, edit + ⌘S save, mention path in composer), **Remote Desktop** (any connected computer; `DesktopRenderer` shared from `ios/App` via project.yml; mouse, right click, double click, trackpad scroll with phases, keyboard incl. ⌘-shortcuts; quality and monitor pickers; pop-out window; this Mac flagged as its own screen), **AI Quota**. ⌘K command palette, ⌘N new agent sheet (agent grid, folder/workspace/folder picker, resume past conversations), Add Computer sheet (one-time code or link).
- Adding this Mac: the workbench takes the host's current key and public keys from the loopback API (`GET /api/key/local`) and dials `http://127.0.0.1:2308` (no loopback shortcut: TAIL proof + approval as usual). It approves **its own** pending device id via `/api/device/approve` and labels it "TAO Workbench (this Mac)"; the menu bar approval alert skips that one device id only while this Mac's session is connecting/awaiting approval. Needs neither the internet nor remote access (until 2026-12-04 it used a one-time code from the backend).
- Notifications: banners for other computers come from `WorkbenchNotifications` (skipped while that session is focused, one per session, click opens the workbench on it); this Mac's banners still come from the menu bar poll, now suppressed while the workbench shows that session and clickable too.
- Host robustness (from T3's desktop shell): the host is started with the login-shell PATH (`MacCore/ShellEnvironment`: `$SHELL -ilc env -0`, 5 s timeout, only PATH/locale/tool-home variables imported, cache `~/.9vibe/shell-env-cache.json` mode 0600, never blocks the main thread); recovery card after 3 failed starts (Retry / Copy Log / Open Log); **permission guide panel** pinned under System Settings with a draggable app icon, closing itself once granted.
- Version 0.2.0. +236 zh-Hans strings in `mac/App/Resources/Localizable.xcstrings`. Build now needs `-skipPackagePluginValidation` (SwiftTerm's plugin, as for iOS).

Verified (2026-11-26):
- `swift test` in `mac/WorkbenchCore`: **14/14** (pairing profile shape, store round trip + 0600 + corrupt file aside, agent/approval keys, grouping/filter/badge, diff parsing incl. new/binary files and line numbers, review prompt, tool folding, pending prompt confirmation; against `FakeWire`: this-Mac pairing over loopback with `tempKey` + issued tail stored + code cleared, approval hook then admitted, refused code and missing key final, status hydration vs transitions + `clearStatus`, agent launch command typed after create, conversation transcript + bracketed-paste send + Codex "always" key, lost connection).
- `swift test` in `mac/MacCore`: **48/48** (+4 `ShellEnvironmentTests`, including a real `/bin/sh` capture).
- `xcodebuild -project mac/App/9VibeMac.xcodeproj -scheme NineVibeMac -configuration Debug -destination 'platform=macOS' -allowProvisioningUpdates -skipPackagePluginValidation build` and `-configuration Release`: both **BUILD SUCCEEDED** with **zero Swift warnings**; `node shared/tools/scan-brand.mjs` reports **0** occurrences under `mac/`.

### Workbench UI polish (2026-11-26 follow-up)
- **Flush borderless 3-column layout** (`WorkbenchView.swift`, `WorkbenchWindow.swift`): replaced macOS `NavigationSplitView` + `.inspector` floating card borders with a flat resizable 3-pane `HStack` separated only by crisp 1px hairline dividers, plus transparent unified titlebar (`titleVisibility = .hidden`).
- **iOS-consistent Workspace sidebar + Connected Mobile Devices** (`SidebarView.swift`, `WorkbenchCore/SessionGrouping.swift`, `ComputerSession.swift`):
  - Rebuilt the left sidebar around the iOS `HomeHubView` workspace model: collapsible Computer header (with blocked/working/done activity chips, `+folder`, Files shortcut) → collapsible Workspace folders (uppercase header, count, inline **History** toggle with Resume/Attach, `+` new session in workspace, Rename/Delete folder, Close all ungrouped) → iOS-style session rows (pulsing status dot, agent logo, cleaned title, status badge, Move to Workspace menu) + `+ New terminal` row.
  - Added a **Connected Mobile Devices** section reading live `host.connections` (excluding the workbench's own `deviceId`) and showing sessions running on connected phones (auto-pairing this Mac when clicked if not yet paired).
  - Moved **Settings / Host Dashboard (`⌘,`)** into the bottom-left footer beside Add Computer.
- **Agent logos** (`AgentIconView.swift`): Claude Code uses the exact iOS 16×10 pixel-art terracotta mascot (`ClaudePixelMascot`); Codex (OpenAI), Antigravity, Cursor, OpenCode, and Grok use T3 Code's exact vector/PNG artwork; Gemini & Kimi & Shell get crisp vector badges.
- **T3-style Right Panel interaction** (`WorkbenchModel.swift`, `InspectorPanels.swift`, `FilesPanel.swift`):
  - Right sidebar starts closed; top-right shows a single **Open right sidebar (`⌥⌘I`)** toggle button (plus Maximize/Restore when open). Opening it displays T3's centered **Open a panel** surface picker (`D`/`F`/`G`/`R`/`Q`) and multi-tab closable strip with `+` menu.
  - Added a dedicated **Code Diff** panel (`DiffChangesPanel`) with All Changes / Additions / New Files filters, `+N −M` totals, collapsible changed-file strip, Jump-to-Files, and line-selection review comments.
  - Added an interactive IDE-style **Breadcrumb Navigation Bar** (`FileBreadcrumbBar`) to `FilesPanel` (clickable workspace root chip, ancestor overflow menu, per-directory segments, and active file chip).
  - +76 zh-Hans strings added to `Localizable.xcstrings` (456 total).

Verified (2026-11-26 follow-up):
- `swift test` in `mac/WorkbenchCore`: **16/16** (added `testWorkspaceGroupingMatchesIOSLogicAndCleanTitle` and `testReorderTerminalsEmitsReorderSessionAndUpdatesOrder`).
- `swift test` in `ios/VibeWorkspace`: **38/38**.
- `xcodebuild -project mac/App/9VibeMac.xcodeproj -scheme NineVibeMac -configuration Release -destination 'platform=macOS' -allowProvisioningUpdates -skipPackagePluginValidation build`: **BUILD SUCCEEDED** with **zero Swift warnings**.
- `xcodebuild -project ios/App/9Vibe.xcodeproj -scheme VibeApp -configuration Debug -destination 'platform=iOS Simulator,id=25547D9B-BEF2-4F59-928A-1E39FFFF7FA9' -skipPackagePluginValidation build`: **BUILD SUCCEEDED** and installed onto booted iPhone 17 Pro simulator.
- Relaunched live `Release/9Vibe.app --workbench` against the running host on port `2308` (`ApplicationType=Foreground`, PID `19830`, host `/api/health` OK).

### Workbench 6-point interactive follow-up (2026-11-26)
- **Right panel `+` button fixed + automatic nested Git repo resolution** (`InspectorPanels.swift`): moved `WindowDragArea()` to `.background` and replaced the swallowed `Menu` inside `ScrollView` with a reliable SwiftUI `.popover` button; added `GitRepoResolver.resolve` so multi-repo parent workspaces (e.g. `remotecoding/` containing `9vibe/`) automatically enter the active child Git repository on open with a top-bar repo switcher pill instead of reporting "Not a Git repository".
- **Sidebar list/window modes, section ordering & cross-device drag-to-reorder** (`SidebarView.swift`, `TerminalSession.swift`, `ComputerSession.swift`, `Workspace.swift`, `HostSession.swift`, `WorkspaceModel.swift`, `HomeHubView.swift`, `WorkspaceView.swift`): added List vs. Window-card browse mode toggle in the Mac sidebar header; moved Computer workspaces above Connected Mobile Devices; wired drag-to-reorder across Mac Sidebar (List + Window), iOS Hub (List + Grid), and iOS Canvas top tab bar through the host's persisted `reorderSession` + `sessionsChanged` broadcast.
- **Hierarchical file tree with vertical indent guide lines** (`FilesPanel.swift`): replaced flat directory list with lazily expandable folder tree rendering 1px vertical indent guide lines at every nesting level while keeping the clickable top `FileBreadcrumbBar` synchronized.
- **T3-style Composer model switcher & image upload** (`ConversationView.swift`, `AgentCatalog.swift`): added searchable per-agent model picker popover (`/model ...`), reasoning effort selector, image upload button (`NSOpenPanel`), clipboard image paste button, drag-and-drop image support, and thumbnail preview chips uploaded via host `clipboard-attach`.
- **T3-style AI Usage & Limits panel** (`InspectorPanels.swift` `QuotaPanel`): replicated T3 Code's `UsageLimits` / `UsagePage` with KPI summary strip (Active CLIs, Lowest Left, Next Reset), provider filter chips, remaining-% pace-marked rolling window bars (vertical even-spending pace tick with transparent bar gap), pace status icons, reset countdown + clock time, and local host fallback.
- +41 zh-Hans entries added to `mac/App/Resources/Localizable.xcstrings` (497 total).

NOT verified: live interactive drag-and-drop between physical iPhone and Mac over WAN, live image attachment paste into every CLI TUI, live `/model` switching inside each agent TUI, live quota pace bar rendering against non-empty provider limits, notarization.

## 2026-11-26 — T3 Code 1:1 Center Pane, Synced CLI Models, Unified Sidebar Theme & Real AI Usage ("用量") Panel

What changed:
- **Unified sidebar theme & iOS-matching Window cards** (`mac/App/Sources/Workbench/WorkbenchTheme.swift`, `WorkbenchView.swift`, `SidebarView.swift`, `FilesPanel.swift`):
  - Removed mismatched `.underPageBackgroundColor` tinting on the left sidebar and file breadcrumbs so Left Sidebar, Center Pane, and Right Drawer share one unified window background (`WorkbenchTheme.canvas`) separated only by hairline dividers.
  - Styled `SidebarView.sessionWindowCard` using exact iOS `AppTheme` Night/Day colors (`0x0A0A0D` / `0x1A1A22` / `0x2C2C36` in Dark, `0xF4F4F7` / `0xFFFFFF` / `0xD5D5DC` in Light) matching `ios/App/Sources/Views/HomeHubView.swift` (`sessionGridCard`).
- **Fixed composer keyboard editing & live CLI model synchronization** (`mac/App/Sources/Workbench/WorkbenchWindow.swift`, `ComposerTextView.swift`, `mac/WorkbenchCore/Sources/WorkbenchCore/CLIModelDiscovery.swift`):
  - `AppMenu.ensureInstalled()` now re-asserts the macOS Edit menu on `windowDidBecomeKey`, and `ComposerTextView` wraps a native AppKit `NSTextView` handling `⌘C` / `⌘V` / `⌘X` / `⌘A` / `⌘Z` / `⇧⌘Z` directly in `performKeyEquivalent` (plus `⌘V` image paste & IME-safe Return/Shift-Return).
  - `CLIModelDiscovery` dynamically discovers real configured & observed models from local CLIs (`~/.claude/settings.json` + `stats-cache.json` + recent JSONL, `~/.codex/config.toml` + custom `model_catalog_json` + `models_cache.json`, Antigravity DBs/manifest, OpenCode, Cursor, Gemini, Kimi, Grok) with zero secret exposure.
- **1:1 T3 Code Center Pane GUI, `@`/`#`/`/` drawer, Stop button & `TimelineMinimap`** (`ConversationView.swift`, `TimelineViews.swift`, `TimelineMinimap.swift`, `mac/WorkbenchCore/Sources/WorkbenchCore/SkillScanner.swift`):
  - Replaced the composer with T3 Code's floating `rounded-2xl` surface: Paperclip attach button on the left, synced CLI model/effort trigger + circular Send (`↑`) / immediate red Stop (`■`) buttons on the right.
  - Added attached command drawer directly above the composer for `@` file references, `#` skills (replacing T3 Code's `$`, backed by `SkillScanner`), and `/` CLI slash commands with `↑↓` / `Enter` / `Tab` / `Esc` navigation.
  - Replicated T3 Code's `TimelineMinimap` (`2pt × 24pt` left-gutter strips with continuous pointer fisheye scaling `1.0 / 0.667 / 0.417 / 0.333`, in-view highlighting, previous/next turn buttons, glass turn preview card, and click-to-jump).
  - Updated user bubbles, assistant markdown/code cards, and collapsible thinking/work-log rows to match T3 Code's visual styling.
- **1:1 T3 Code AI Usage ("用量") engine & panel** (`mac/WorkbenchCore/Sources/WorkbenchCore/UsageEngine.swift`, `mac/WorkbenchCore/Package.swift`, `mac/App/Sources/Workbench/UsagePanel.swift`, `InspectorPanels.swift`, `WorkbenchModel.swift`, `mac/App/Resources/Localizable.xcstrings`):
  - Ported T3 Code's local transcript usage engine (Claude Code JSONL, Codex JSONL, Antigravity SQLite protobuf blobs via system `sqlite3`, OpenCode SQLite/JSON, Grok JSONL, Gemini JSON) + LiteLLM pricing loader + incremental `(size, mtime)` cache.
  - Replaced legacy `QuotaPanel` with 1:1 T3 Code `UsagePanel`: breadcrumb + provider filter popover, `24h` / `7d` / `30d` / `All` periods, `Cost` / `Tokens` / `Limits` tabs, hero figure + ranked provider rows, Fritsch–Carlson monotone cubic area chart with interactive hover tooltip, 5-metric `Totals` strip, `Tokens/Cost by type` share bar, `Model` / `Day-or-Hour` breakdown table with click-to-open model detail sheet, and T3 `UsageLimits` pace bars.
  - Added 71 `zh-Hans` translations in `mac/App/Resources/Localizable.xcstrings` (568 total entries).

Verified:
- `(cd mac/WorkbenchCore && swift test)`: **20/20 passed** (including `CLIModelDiscovery`, `SkillScanner`, `ComposerTriggerDetector`, and `UsageEngine` tests).
- Live local smoke check on this Mac confirmed real discovery & scanning: Claude Code (10 synced models from `~/.claude/settings.json` + `stats-cache`), Codex (8 synced models from `config.toml` + `cc-switch-model-catalog.json` + `models_cache.json`), Antigravity (18 models), 49 local skills, and 30d Usage scanning 105 files / 53 sessions / `1.69B` tokens / `$731.92` estimated cost (`$3,431` cache savings) across Claude Code, Antigravity, and Codex.
- `NineVibeMac` Release build (`xcodebuild ... -configuration Release -allowProvisioningUpdates -skipPackagePluginValidation build`): **BUILD SUCCEEDED**, 0 Swift warnings under `mac/`, `scan-brand.mjs`: 0 hits under `mac/`.
- Relaunched `Release/9Vibe.app` cleanly into `Foreground` without touching live host PID `13728`.

NOT verified: live manual click-through of every composer keyboard shortcut (`⌘C`/`⌘V`/`⌘A`/`⌘Z`) and `@`/`#`/`/` dropdown inside the running macOS window, live Stop button interruption of an active Claude/Codex stream, visual hover inspection of `TimelineMinimap` & `UsagePanel` charts in both Light and Dark macOS appearances.

## 2026-11-27 — T3 Code 1:1 UX, IME Fix, Multi-Citations, Structured AI Protocol & Unified Usage Statistics

What changed:
- **Top-left `9Vibe` reflection & collapsed sidebar expand button + centered neutral top switcher** (`mac/App/Sources/Workbench/WorkbenchWindow.swift`, `SidebarView.swift`, `WorkbenchView.swift`):
  - Fixed macOS 26 transparent titlebar ghost/reflection text by applying `.fullSizeContentView` `styleMask` before hiding title and clearing `w.title = ""`.
  - Moved `WindowDragArea()` strictly behind top-bar controls and placed the collapsed sidebar expand button (`sidebar.left`) at `zIndex(5)` clear of traffic lights so it is unobstructed and clickable.
  - Horizontally centered the `Conversation` / `Terminal` segmented switcher in `centerTopBar` and replaced system accent blue with a T3-neutral capsule pill.
- **Scroll-to-end button + text selection Cite + multi-annotation workflow** (`mac/App/Sources/Workbench/ChatCitations.swift`, `TimelineViews.swift`, `ConversationView.swift`, `WorkbenchModel.swift`):
  - Added floating `"Scroll to end"` button tracked via `TimelineScrollObserver` observing enclosing `NSScrollView` offset.
  - Added native read-only AppKit `SelectableMessageTextView` across user/assistant/code/terminal blocks: selecting text reveals floating `"Cite"` toolbar -> annotation popover (`CitationCommentEditorView`) -> multi-annotation chips (`ComposerCitationChip`) in composer.
  - Clicking a citation chip scrolls directly to the cited message and plays T3's 2-pulse + hold + fade highlight animation over the exact quoted text; clicking the right-side pencil button opens an edit-annotation popover.
- **Chinese & multilingual IME input fix** (`mac/App/Sources/Workbench/ComposerTextView.swift`):
  - Guarded `updateNSView`, `textDidChange`, `textViewDidChangeSelection`, `keyDown`, and `performKeyEquivalent` with `hasMarkedText()` + `isEditingFromTextView` so SwiftUI re-renders never overwrite active IME composition (Chinese Pinyin, Japanese, Korean, dead keys).
- **Command drawer scroll stability + interactive `@file` / `#skill` / image hyperlinks** (`mac/App/Sources/Workbench/ComposerTextView.swift`, `ChatCitations.swift`, `ConversationView.swift`):
  - Decoupled hover highlight from keyboard-triggered `scrollTo` via `menuKeyboardScrollNonce` so moving the pointer over `@`/`#`/`/` items no longer oscillates the scroll bar.
  - Styled `@file` and `#skill` inline references as clickable underlined links via non-destructive `NSLayoutManager` temporary attributes alongside interactive chips: clicking `@file` opens the file in the right-sidebar Files panel, clicking an image opens `ExpandedImageLightboxOverlay`, and clicking `#skill` opens `SkillQuickPreviewPopover` (title, description, source badge, and `"View instructions"` button opening `SKILL.md` in the right sidebar).
- **Live CLI model catalog, silent immediate model switching, structured `ai:*` send/stream/stop** (`host/features/ai/models.js`, `host/features/ai/aiSocket.js`, `ios/VibeTransport/Sources/VibeTransport/RemoteAI.swift`, `TerminalSession.swift`, `mac/WorkbenchCore/Sources/WorkbenchCore/AgentCatalog.swift`, `ComputerSession.swift`, `ConversationModel.swift`, `WorkbenchModel.swift`, `ConversationView.swift`):
  - Passed `getExtendedEnv()` to CLI discovery `spawnSync` calls, added read-only `ai:models` Socket.IO endpoint, preserved Codex `profiles` provider metadata while enriching with live `codex debug models` metadata, and stripped `-ui` suffix in `AgentKind.resolve`.
  - Wired `ConversationModel` to the host's structured `ai:*` protocol (`ai:create`, `ai:models`, `ai:options`, `ai:prompt`, `ai:stop`, `ai:event`) with automatic `setSessionMode("ui")` promotion for PTY AI sessions: model/effort switches now call `ai:options` immediately without sending `/model` prompts, slash commands / `#skills` / `@files` / base64 attachments execute and stream cleanly, plain shell PTY output displays in conversation view, and Stop interrupts immediately via `ai:stop` (or Esc + Ctrl-C in PTY).
- **Removed rolling `Limits` tab & unified Cost/Tokens Usage across Workbench and Dashboard** (`mac/App/Sources/Workbench/UsagePanel.swift`, `mac/App/Sources/DashboardWindowView.swift`, `mac/App/Sources/MenuContent.swift`, `mac/App/Sources/Workbench/Sheets.swift`, `mac/WorkbenchCore/Sources/WorkbenchCore/UsageEngine.swift`, `host/features/quotaTracker/usageScanner.js`, `quotaTrackerSocket.js`, `ios/VibeTransport/Sources/VibeTransport/RemoteUsage.swift`, `mac/App/Resources/Localizable.xcstrings`):
  - Removed the `Limits` ("额度") tab (Antigravity exposes no local rolling quota endpoint) and kept Cost & Tokens statistics everywhere.
  - Replaced `DashboardWindowView.quotaPane` with shared `UsagePanel` so "Open Dashboard" ("打开控制台") renders full Cost & Token charts, totals, share bars, and model/day breakdowns, and added remote `usage:get` support for remote computers.
  - Added 23 `zh-Hans` entries to `mac/App/Resources/Localizable.xcstrings` and regenerated `mac/App/9VibeMac.xcodeproj` via XcodeGen.

Verified:
- `npx eslint` on `host/features/ai/models.js`, `aiSocket.js`, `host/features/quotaTracker/usageScanner.js`, `quotaTrackerSocket.js`, `host/test/usageScanner.test.mjs`: 0 errors.
- Host sandboxed tests: `usageScanner.test.mjs` + `aiSocket.test.mjs` passed via `run-tests.mjs`; `aiModels.test.mjs` passed 12/12 in a temp `$HOME` with fixture `.codex/config.toml`.
- SwiftPM tests: `VibeTransport` (`390` tests, 15 live-host skipped, 0 failures, incl. new `RemoteAIAndUsageTests`), `WorkbenchCore` (`22/22` passed, incl. structured `ai:options` silent model switch, `ai:stop`, `-ui` resolution, and remote `UsageEngine.summary`), `MacCore` (`50/50` passed).
- `NineVibeMac` Release build (`xcodebuild -project mac/App/9VibeMac.xcodeproj -scheme NineVibeMac -configuration Release -destination 'platform=macOS' -allowProvisioningUpdates -skipPackagePluginValidation build`): **BUILD SUCCEEDED**.
- Regenerated `MODIFICATIONS.md` and verified 0 upstream brand hits across all edited files.

NOT verified: live visual verification in the running macOS GUI of Chinese IME composition, top-left titlebar/sidebar collapse rendering on macOS 26, text selection Cite pulse animation, `@`/`#`/`/` hover scroll feel, interactive file/image/skill previews, live model switching/streaming/Stop against a freshly restarted host (running live host PID `13728` was not disturbed and needs restart to pick up `ai:models` and `usage:get`), and notarization.

## 2026-11-27 (follow-up) — 1:1 T3 Code Model Switch, Fast Session Switching, Positioned Cite Toolbar, Skill YAML Fix, Outside-Click Drawer Dismiss & 120 FPS Scroll Optimization

What changed:
- **1:1 T3 Code non-blocking model catalog, real per-session model detection & silent model switching without disconnects** (`host/features/ai/models.js`, `host/features/ai/transcript.js`, `host/features/ai/aiSocket.js`, `host/features/terminal/sessionMode.js`, `host/features/terminal/handlers/SessionHandler.js`, `ios/VibeTransport/Sources/VibeTransport/TerminalSession.swift`, `RemoteAI.swift`, `mac/WorkbenchCore/Sources/WorkbenchCore/ConversationModel.swift`, `mac/App/Sources/Workbench/ConversationView.swift`):
  - Replaced blocking `spawnSync` catalog discovery in socket handlers with async `listModelOptionsForAsync(engine)` (in-flight promise deduplication) so `agy models` (4.9s) and `codex debug models` never freeze the Node.js event loop or drop Socket.IO connections ("重新连接电脑").
  - Merged Codex custom `model_catalog_json` profiles with `~/.codex/models_cache.json` official models cleanly.
  - Added tail-only `readLatestSessionModel(engine, cwd, sessionId)` (< 2ms, last 160 KB) and per-session model persistence (`saveSessionModelSelection` / `getSessionModelSelection`): `getSessionTranscript` and `ai:models` now return the real active `model` & `effort` for every session.
  - Upgraded `ai:options` to persist per-session model/effort even while a session is still in PTY mode without tearing down the running TUI (`ConversationModel.switchModel` no longer calls `attachStructuredAI(forceModeSwitch: true)` or kills live Codex/Claude TUIs); increased `enterUi` TUI exit wait to `1200ms` and added a 900ms lock-release retry in `ai:create` for Codex `already has an active writer`.
- **Fast session switching & instant cached hydration** (`host/features/terminal/handlers/SessionHandler.js`, `mac/WorkbenchCore/Sources/WorkbenchCore/ConversationModel.swift`, `mac/App/Sources/Workbench/WorkbenchModel.swift`, `ConversationView.swift`):
  - `getSessionTranscript` resolves `session.conversationId` directly before scanning disk, defaults `maxItems` to `120` (avoiding full 2,000-event parses per click), and caps PTY fallback history pulls to 4 chunks instead of 32 sequential IPC calls.
  - Added shared `WorkbenchModel` caches (`skills(for:force:)`, `localModelCatalog(for:force:)`) and guarded `ConversationModel.refresh()` so switching back to a loaded session never flashes "正在加载对话".
- **Floating "Cite / 引用" toolbar anchored directly beside selected text** (`mac/App/Sources/Workbench/ChatCitations.swift`, `ConversationView.swift`):
  - Captured start/end selection window rects + `mouseUp` pointer location in `SelectableMessageTextView`, mapped them into center-pane overlay coordinates via `ViewAnchorCapture`, and positioned `FloatingCiteButton` + `CitationCommentEditorView` popover ~22pt above the selection (flipping below near the top edge, clamped inside bounds, auto-dismissed on scroll).
- **Skill YAML frontmatter parsing & description preview fix** (`mac/WorkbenchCore/Sources/WorkbenchCore/SkillScanner.swift`, `mac/App/Sources/Workbench/ConversationView.swift`):
  - Fixed `SkillScanner.parseSkillFrontmatter` to match only column-0 top-level `name:`/`description:` keys (preventing nested `inputs:` entries from clobbering skill metadata), added full YAML block scalar (`|`, `|-`, `|+`, `>`, `>-`, `>+`) and indented continuation line support, raised read buffer to 16 KB, added first-paragraph body fallback, and broadened `findSkill(named:)` to match directory basename and lazy-load from cache.
- **Click anywhere outside to dismiss `@`/`#`/`/` command drawer** (`mac/App/Sources/Workbench/ChatCitations.swift`, `ConversationView.swift`):
  - Added `OutsideClickDismissMonitor` (active local mouse-down monitor only while the drawer is open, excluding the drawer and composer text editor boxes) so clicking anywhere outside immediately closes the popup without swallowing the click.
- **Eliminated 99.1% idle CPU spin & chat scroll stutter** (`mac/App/Sources/Workbench/TimelineViews.swift`, `ChatCitations.swift`, `TimelineMinimap.swift`, `ConversationView.swift`, `mac/WorkbenchCore/Sources/WorkbenchCore/ConversationModel.swift`):
  - Removed `frameDidChangeNotification` observer from `TimelineScrollObserver` (which formed an infinite layout loop with `invalidateIntrinsicContentSize`) and replaced continuous pixel `@State distanceFromBottom` with hysteresis-guarded `isNearBottom` boolean transitions.
  - Isolated `TimelineMinimap` visibility updates into `TimelineVisibilityTracker` (65ms coalesced flush) so scrolling never re-evaluates `ConversationView.body`.
  - Memoized `ConversationModel.timelineEntries` and `cachedMinimapItems`, added `MarkdownRenderCache` (`NSCache` for parsed blocks and `NSAttributedString`), made `TimelineEntryView` `Equatable` with row-scoped highlights, and cached `AutoSizingMessageNSTextView.measuredSize(forWidth:)` + O(1) raw-text diffing in `SelectableMessageTextView`.

Verified:
- `npx eslint` on all 6 modified host JS/test files: 0 errors.
- Sandboxed host tests via `shared/tools/run-tests.mjs`: `aiSocket.test.mjs` + `usageScanner.test.mjs` (`2/2` files passed, including per-session PTY `ai:options` -> `ai:models` -> `ai:create` persistence); `aiModels.test.mjs` (`12/12` passed in temp `$HOME`).
- SwiftPM tests: `VibeTransport` (`390` tests, 15 live-host skipped, 0 failures), `WorkbenchCore` (`24/24` passed, including `testSkillScannerHandlesMultilineBlockScalarAndNestedInputs` and `testPTYSessionModelSwitchPersistsViaAIOptionsWithoutModeTeardownOrPrompt`).
- `NineVibeMac` Release build (`xcodebuild -project mac/App/9VibeMac.xcodeproj -scheme NineVibeMac -configuration Release -destination 'platform=macOS' -allowProvisioningUpdates -skipPackagePluginValidation build`): **BUILD SUCCEEDED**.
- Regenerated `MODIFICATIONS.md` (`modified 334, added 43, identical 1174, omitted 0`) and confirmed `scan-brand.mjs`: 0 hits under `mac/`.
- Live local host restarted cleanly under CLI supervisor PID `13708` (new server PID `40637`, `/api/health` OK, PTY daemon PID `13770` intact) and relaunched newly built `Release/9Vibe.app` (PID `40758`).

NOT verified: live manual mouse-click verification inside the running macOS GUI window for text-selection Cite positioning across multi-line/edge selections, outside-click dismissal of `@`/`#`/`/` drawer, live visual inspection of `#skill` preview popovers, live model switch propagation into the next Codex/Claude/Antigravity prompt turn, and 120Hz trackpad scroll feel in a 100+ turn thread.

## 2026-11-27 (UI & layout polish) — Cite Popover Anchor, Slim Scrollbars, Composer TextKit Fix & T3 Side-by-Side Files Panel

What changed:
- **Anchored Citation annotation popover right beside selected text** (`mac/App/Sources/Workbench/ConversationView.swift`):
  - Replaced `.offset(x:y:)` on the popover anchor (which did not move SwiftUI layout geometry, causing macOS `NSPopover` to open at top-left) with real `.padding(.leading, ...).padding(.top, ...)` + `attachmentAnchor: .rect(.bounds)` and dynamic `.top`/`.bottom` `arrowEdge`.
- **Removed left sidebar scrollbar & slimmed center timeline scrollbar** (`mac/App/Sources/Workbench/SidebarView.swift`, `ChatCitations.swift`):
  - Hid the left sidebar scrollbar (`ScrollView(showsIndicators: false)` + `.scrollIndicators(.hidden)`).
  - Installed custom `SlimTimelineScroller` (`6pt` width, transparent slot, `3.5pt` rounded capsule knob, overlay style) on the center timeline `NSScrollView` via `TimelineScrollObserver`.
- **Fixed center composer overlapping / garbled text layout** (`mac/App/Sources/Workbench/ComposerTextView.swift`):
  - Replaced default zero-frame `NSTextView` inside plain `NSScrollView` with an explicit TextKit 1 stack (`NSTextContainer(width: 480, height: .greatestFiniteMagnitude)`), `ComposerScrollView` keeping `textView.frame.width` and `textContainer.containerSize` synchronized on every `layout()` / `setFrameSize(_:)`, explicit `defaultParagraphStyle` (`lineSpacing: 3.0`, `minimumLineHeight: 18.5`, `.byWordWrapping`), `typingAttributes`, and `SlimTimelineScroller`.
- **1:1 T3 Code side-by-side Files panel (`FilePreviewPanel` + `FileExplorerPane`)** (`mac/App/Sources/Workbench/FilesPanel.swift`, `WorkbenchView.swift`, `mac/App/Resources/Localizable.xcstrings`):
  - Replicated T3 Code's split Files layout: when a file is opened, File Details / Editor (or image preview) stays on the left while the persistent hierarchical File Tree (`FileExplorerPane`) remains visible on the right with a draggable hairline resize divider (`@AppStorage("workbenchFileExplorerWidth")`) and a top-bar Show/Hide file explorer toggle button; when no file is open, the tree expands to full width.
  - Added automatic ancestor directory expansion (`ensureTreeContains`) when jumping to nested files (e.g. `@file` or `#skill` instructions) and raised default right-inspector width to `560pt` (`max 1100pt`). Added 4 `zh-Hans` strings.

Verified:
- `NineVibeMac` Release build (`xcodebuild -project mac/App/9VibeMac.xcodeproj -scheme NineVibeMac -configuration Release -destination 'platform=macOS' -allowProvisioningUpdates -skipPackagePluginValidation build`): **BUILD SUCCEEDED**.
- `(cd mac/WorkbenchCore && swift test)`: **24/24 passed**.
- Relaunched newly built `Release/9Vibe.app` (PID `16905`, idle CPU **1.3%**, live host `/api/health` OK).

NOT verified: live visual/interactive verification inside the running macOS GUI of the citation popover anchor position, slim center scrollbar appearance, multi-line CJK/Latin composer wrapping, and side-by-side Files split resizing.

## 2026-11-27 (layout fix) — Pure TextKit 1 Timeline Overlap Fix & Below-Selection Cite Popover

What changed:
- **Eliminated vertical text overlap across timeline rows** (`mac/App/Sources/Workbench/ChatCitations.swift`, `TimelineViews.swift`):
  - Root cause: `AutoSizingMessageNSTextView()` defaulted to TextKit 2 on macOS 14+/26 and downgraded mid-layout when `layoutManager` was accessed while `widthTracksTextView = true` and `isVerticallyResizable = true` allowed `NSTextView` to self-resize past SwiftUI's `LazyVStack` slot height (`clipsToBounds = false`), drawing overflowing lines over subsequent messages.
  - Fix: constructed an explicit pure TextKit 1 stack (`NSTextStorage` + `NSLayoutManager` + `NSTextContainer` with `widthTracksTextView = false`, `heightTracksTextView = false`), disabled `isVerticallyResizable`/`isHorizontallyResizable`, enabled `clipsToBounds = true`, guarded `sizeThatFits` against `.infinity`/`0` proposals, synchronized `containerSize.width` in `setFrameSize`/`layout()`, measured exact height using `max(glyphBounds.maxY, used.maxY, used.height) + 4` (with `fitContentWidth: true` for snug `UserBubble`s), and added `.fixedSize(horizontal: false, vertical: true)` + `minimumLineHeight` on all timeline message blocks.
- **Anchored Citation annotation popover strictly BELOW selected text** (`mac/App/Sources/Workbench/ChatCitations.swift`, `ConversationView.swift`):
  - Unioned start & end selection rects into a full `selectionOverlayRect` (`topY ... bottomY`) and attached `.popover(..., attachmentAnchor: .rect(.bounds), arrowEdge: .bottom)` directly to that exact rect (+6pt gap) so the annotation editor always opens cleanly beneath the quoted passage without obscuring it.

Verified:
- `NineVibeMac` Release build (`xcodebuild -project mac/App/9VibeMac.xcodeproj -scheme NineVibeMac -configuration Release -destination 'platform=macOS' -allowProvisioningUpdates -skipPackagePluginValidation build`): **BUILD SUCCEEDED**.
- Relaunched newly built `Release/9Vibe.app` (PID `36684`, idle CPU **0.2%**).

NOT verified: live visual verification inside the running macOS window of long 40+ line CJK/Markdown messages and below-selection popover placement across edge-of-viewport selections.

## 2026-11-27 (9-point UX & 1:1 T3 Code polish) — Titlebar Maximize, Right `+` Hug, Tight User Bubbles, Shared T3 Tooltips/Pointer Cursor, Equal Grid Columns, Non-Overlapping Center Header & 80 T3 Pierre File Icons

What changed:
- **Double-click top bar maximize / restore** (`mac/App/Sources/Workbench/WorkbenchWindow.swift`, `WorkbenchView.swift`, `SidebarView.swift`):
  - Subclassed `NSWindow` as `WorkbenchNSWindow` with deterministic `toggleMaximize()` (saving & restoring `savedWindowedFrame`, overriding `zoom(_:)`, plus `windowWillUseStandardFrame` and Window → Zoom menu item).
  - Handled `event.clickCount == 2` in `WindowDragArea.DragView.mouseDown(with:)` and marked non-interactive header labels (sidebar `9Vibe` badge & center session title) `.allowsHitTesting(false)` so double-clicking anywhere along the top bar toggles maximized ↔ windowed cleanly.
- **Right sidebar `+` button hugging tabs** (`mac/App/Sources/Workbench/InspectorPanels.swift`):
  - Replaced unconditionally expanding `ScrollView` with `ViewThatFits(in: .horizontal)` (intrinsic `HStack` first, horizontal `ScrollView` fallback on overflow) so the `+` new-panel popover button always sits right beside the last open tab instead of far right.
- **Dynamic content-hugging user chat bubbles** (`mac/App/Sources/Workbench/ChatCitations.swift`, `TimelineViews.swift`):
  - Replaced `NSLayoutManager.boundingRect(forGlyphRange:in:)` (which returned the full 560pt container width on TextKit 1) with `lm.enumerateLineFragments(forGlyphRange:)` tight `usedRect.maxX` measurement and lowered width guards to `12pt`; moved `.frame(maxWidth: 586, alignment: .trailing)` outside the bubble's `.background(...)` in `UserBubble` so short prompts shrink tightly while long messages wrap at `560pt` (`max-w-[80%]`).
- **1:1 T3 Code pointing-hand cursor & shared hover tooltip system on every button** (`mac/App/Sources/Workbench/T3Tooltip.swift`, `ChatCitations.swift`, `WorkbenchView.swift`, `SidebarView.swift`, `InspectorPanels.swift`, `FilesPanel.swift`, `ConversationView.swift`, `TimelineViews.swift`, `TimelineMinimap.swift`, `DesktopPanel.swift`, `UsagePanel.swift`, `Sheets.swift`, `DashboardWindowView.swift`, `MenuContent.swift`, `PermissionGuide.swift`, `mac/App/Resources/Localizable.xcstrings`):
  - Ported T3 Code's `SharedTooltipProvider` + `TooltipPopup` + `Button` (`cursor-pointer`) 1:1 (`OPEN_DELAY_MS = 600ms`, `REOPEN_WINDOW_MS = 400ms`, `CLOSE_GRACE_MS = 100ms`, single non-activating click-through `NSPanel`, auto-flip collision clamping, instant dismiss on click/scroll/key/unmount, and leak-free AppKit `resetCursorRects()` + `.cursorUpdate` pointing-hand cursor).
  - Applied `.t3Tooltip(...)` to `ScrollToEndButton` and every button & menu trigger across Workbench, Dashboard, Menu Bar popover, and Permission Guide (+125 `zh-Hans` tooltip translations, 720 total entries).
- **Equal-width sidebar grid columns during live resize** (`mac/App/Sources/Workbench/WorkbenchView.swift`, `SidebarView.swift`):
  - Passed `sidebarWidth` into `SidebarView` and replaced `GridItem(.adaptive(minimum: 112))` with deterministic `columnCount` and equal pixel `GridItem(.fixed(cardWidth))` + `.frame(width: cardWidth)` on every `sessionWindowCard`.
- **Non-overlapping center top bar** (`mac/App/Sources/Workbench/WorkbenchView.swift`):
  - Implemented `CenterTopBarLayout: Layout` so the session title truncates smoothly before `CenterModeSwitcher` and never collides with the switcher or trailing icons at any pane width.
- **1:1 T3 Code Pierre file-type icons (80 icons)** (`mac/App/Resources/FileIcons/pierre_*.png`, `mac/App/Sources/Workbench/PierreFileIcons.swift`, `FilesPanel.swift`, `InspectorPanels.swift`, `ConversationView.swift`, `ChatCitations.swift`):
  - Bundled all 64 `@pierre/trees` monochrome-alpha PNGs from T3 Code plus 16 additional `T3_FILE_ICON_SPRITE` symbols (`pdf`, `word`, `spreadsheet`, `slides`, `epub`, `dart`, `haskell`, `java`, `lua`, `php`, `powershell`, `r`, `scala`, `toml`, `xml`, `diff`) rendered at `64×64` via `sips`, ported T3 Code's exact filename + multi-segment extension resolver & light/dark `ICON_COLORS` palette, and wired `PierreFileIconView` across `FilesPanel` (file tree, editor/image headers, breadcrumb bar), `DiffChangesPanel`, `ReviewPanel`, `DiffFileView`, `@` file drawer, and file mention chips. Regenerated `mac/App/9VibeMac.xcodeproj` via XcodeGen.

Verified:
- `(cd mac/MacCore && swift test)`: **50/50 passed**; `(cd mac/WorkbenchCore && swift test)`: **24/24 passed**; `(cd ios/VibeWorkspace && swift test)`: **38/38 passed**.
- `NineVibeMac` Release build (`xcodebuild -project mac/App/9VibeMac.xcodeproj -scheme NineVibeMac -configuration Release -destination 'platform=macOS' -allowProvisioningUpdates -skipPackagePluginValidation build`): **BUILD SUCCEEDED** with **0 Swift warnings and 0 Swift errors**; verified **80/80** `pierre_*.png` bundled inside `Release/9Vibe.app/Contents/Resources/`.
- Relaunched newly built `Release/9Vibe.app --workbench` (PID `96505`), live host PID `40637` untouched (`/api/health` OK).

NOT verified: live manual mouse-hover visual inspection inside the running macOS window of double-click titlebar maximize/restore, T3 floating tooltip positioning/timing across every button, live sidebar divider drag in multi-column grid mode, center top bar narrowing, short vs. long user bubble sizing, and visual inspection of all 80 Pierre file icons in light & dark themes.

## 2026-11-27 (10-item T3 Code parity & UX batch) — Inline Rename, Markdown Composer, Activity Feed & Task Panel, Edit/Copy/Revert Checkpoints, Terminal Padding, Minimap Tracking & Tooltip Polish

What changed:
- **Center top bar inline session rename** (`mac/App/Sources/Workbench/WorkbenchView.swift`):
  - Replaced non-interactive center title label with `SessionTitleInlineEditor` featuring pointing-hand hover, `.t3Tooltip("Click to rename session", side: .bottom)`, single-click inline `TextField` committing via `session.renameTerminal`, Esc cancel, and focus-loss commit, while keeping empty top bar area draggable and double-clickable for maximize/restore.
- **1:1 T3 Code Markdown composer** (`mac/WorkbenchCore/Sources/WorkbenchCore/ComposerMarkdown.swift`, `mac/App/Sources/Workbench/ComposerTextView.swift`):
  - Ported T3 Code's ordered/unordered/task/blockquote list continuation & sibling renumbering, `Tab`/`Shift+Tab` indent/outdent, fenced code block newline indentation, inline wrap shortcuts (`⌘B`, `⌘I`, `⌘E`, `⇧⌘X`), selection auto-surround, and IME-safe (`!hasMarkedText()`) live `NSLayoutManager` temporary attribute highlighting.
- **1:1 T3 Code Activity Feed / Work Log & Task Progress Panel** (`host/features/ai/claudeTranscript.js`, `host/features/terminal/handlers/SessionHandler.js`, `host/features/ai/aiSocket.js`, `ios/VibeTransport/Sources/VibeTransport/TerminalSession.swift`, `RemoteAI.swift`, `mac/WorkbenchCore/Sources/WorkbenchCore/ActivityFeedModel.swift`, `ConversationModel.swift`, `mac/App/Sources/Workbench/ActivityFeedViews.swift`, `TimelineViews.swift`, `ConversationView.swift`):
  - Preserved `timestamp`, `status`, and structured `rawInput` on transcript/wire events for progress & plan tools (`TodoWrite`, `TaskCreate`, `TaskUpdate`, `update_plan`, `update_steps`, `ExitPlanMode`, `write_plan`).
  - Added collapsible `WorkLogGroupView` (live `Working for Xm Ys` / completed `Worked for Xm Ys · N steps`), docked `TaskProgressPanel` above composer, and `ProposedPlanCardView` with Markdown copy & expand/collapse.
- **1:1 T3 Code User Bubble Edit & Copy + `"Edit from here?"` Modal + Isolated Git Checkpoints** (`host/features/ai/gitCheckpoint.js`, `host/features/ai/aiSocket.js`, `ios/VibeTransport/Sources/VibeTransport/RemoteAI.swift`, `mac/WorkbenchCore/Sources/WorkbenchCore/ConversationModel.swift`, `mac/App/Sources/Workbench/ActivityFeedViews.swift`, `TimelineViews.swift`, `ConversationView.swift`):
  - Implemented isolated `GIT_INDEX_FILE` pre-turn checkpoint capture/list/preview/restore (`refs/9vibe/checkpoints/<session>/t-<n>`) that cleanly reverts modified files and removes post-checkpoint untracked files without ever touching the user's real `.git/index` or `HEAD`.
  - Added hover bottom action row (Edit, Copy, timestamp) on `UserBubble` and `"Edit from here?"` confirmation modal (`Revert files too` / `Revert and keep changes` / `Cancel`) that restores the original prompt into the composer focused at the end.
- **CLI terminal padding, Minimap accuracy, Sidebar toggle & Tooltip response** (`mac/App/Sources/Workbench/TerminalPaneView.swift`, `TimelineMinimap.swift`, `ConversationView.swift`, `SidebarView.swift`, `T3Tooltip.swift`, `mac/App/Resources/Localizable.xcstrings`):
  - Wrapped `TerminalPaneView` in `TerminalPaddedContainerView` (`NSEdgeInsets(top: 10, left: 16, bottom: 10, right: 16)`).
  - Updated `TimelineMinimap` to track all entry IDs within each turn (user + thinking/workLog + tools + plan + assistant) via `.onScrollVisibilityChange(threshold: 0.001)` (macOS 15+) and fallback preservation of `lastResolvedIndex`.
  - Fixed top-left `"Switch to list mode"` button background (`active: false`).
  - Accelerated `T3Tooltip` pointing-hand cursor response with synchronous `mouseEntered`/`mouseMoved`/`mouseExited` + `.assumeInside` tracking and increased tooltip spacing (`sideOffset = 12`, `bottomSideOffset = 15`).
  - Added 35 `zh-Hans` strings (755 total), regenerated `mac/App/9VibeMac.xcodeproj` and `MODIFICATIONS.md`.

Verified:
- `host` sandboxed tests (`node shared/tools/run-tests.mjs . host --files gitCheckpoint.test.mjs,claudeRewind.test.mjs,aiSocket.test.mjs,claudeTranscriptCache.test.mjs,codexRewind.test.mjs,opencodeRewind.test.mjs`): **6/6 files passed** (including new `gitCheckpoint.test.mjs`).
- `swift test` in `ios/VibeTransport`, `ios/VibeWorkspace`, `mac/MacCore` (**50/50 passed**), and `mac/WorkbenchCore` (**34/34 passed**, including 10 new `ComposerAndActivityFeedTests`).
- `NineVibeMac` Release build (`xcodebuild -project mac/App/9VibeMac.xcodeproj -scheme NineVibeMac -configuration Release -destination 'platform=macOS' -allowProvisioningUpdates -skipPackagePluginValidation build`): **BUILD SUCCEEDED**.
- `shared/tools/scan-brand.mjs`: **0 brand hits** across all touched/new files; `MODIFICATIONS.md` regenerated.
- Relaunched newly built `Release/9Vibe.app --workbench` (PID `85869`); live host untouched (restart host from menu bar to load new `host/` JS modules).

NOT verified: live interactive mouse/keyboard testing inside the running macOS window of inline session rename, live Markdown composer typing/IME, streaming Activity Feed/Task Progress updates, end-to-end `"Edit from here?"` file revert against a live restarted host, minimap highlight across long Thinking sections, and visual inspection of tooltip gap & cursor latency.

## 2026-11-27 (hover-actions fix) — User Bubble Edit/Copy No Longer Vanish & 1:1 T3 Code "Edit from here?" Flow

Root cause of "Edit/Copy flash and disappear": `UserBubble` (and `AssistantMessage`) put SwiftUI `.onHover` on an `HStack` whose hit area was only the bubble (the `Spacer`, the 4 pt `VStack` gap and empty lane are not hit-testable). Moving the pointer from the bubble down to the actions crossed the gap → `hovered = false` → the action row faded to `opacity(0)`, which also makes it non-hit-testable, so it could never be reached again. The invisible buttons also kept their `T3HoverTrackingNSView` overlays (pointer cursor + "Edit from here" tooltip over empty space).

What changed:
- `mac/App/Sources/Workbench/T3Tooltip.swift`: new `.t3GroupHover { }` (CSS `group` / `group-hover:`): a click-through background `NSView` with a geometric `NSTrackingArea` (`.inVisibleRect`, `.assumeInside` resync on layout/scroll, deferred state writes) covering the whole row, so children (`NSTextView`, tooltip trackers, the tooltip panel) and the fading row can never cause exit/enter loops.
- `mac/App/Sources/Workbench/TimelineViews.swift`: `UserBubble` mirrors T3 `TimelineUserMessageRow.tsx` — full-width row hover, action row always laid out (timestamp · Edit · Copy, `gap-x-2` / `gap-0.5`), revealed with `opacity` only (`ACTIONS_REVEAL_CLASS_NAME`: 200 ms `cubic-bezier(0.4,0,0.2,1)`), hit-testing/tooltips/pointer only while revealed; new `TimelineGhostIconButton` (T3 `Button size="xs" variant="ghost"`, own hover fill); Copy = T3 `MessageCopyButton` (label "Copy message", accent ✓ and disabled for `ANCHORED_COPY_TOAST_TIMEOUT_MS` 1000 ms). Edit button shown only when the engine can roll back (T3 `revertTurnCount` only with `supportsConversationRollback`), disabled while working/reverting (T3 `RevertUserMessageButton`). `AssistantMessage` uses the same group hover. `TimelineRowTimestampView` gained `tooltipEnabled`.
- `mac/App/Sources/Workbench/ActivityFeedViews.swift`: `EditFromHereModal` is now T3 `RevertConfirmHost` 1:1: title "Edit from here?", T3's description text, footer Cancel (outline) · "Revert files too" (destructive-outline, disabled until the host reports a file checkpoint for that turn) · "Revert and keep changes" (primary, Return); Esc cancels, backdrop clicks do nothing, composer focus is released; no preview/icon/extra notes. New `T3DialogButtonStyle`.
- `mac/App/Sources/Workbench/ConversationView.swift`: T3 `useTimelineRewind` flow — refusals become the thread error ("This provider does not support reverting conversation history. Start a new thread instead.", "Reconnect … before reverting checkpoints.", "Interrupt the current turn before reverting checkpoints."); confirm closes the dialog first, rewinds, then sets the composer to `current draft + "\n\n" + recalled prompt` (T3 `rewindToMessage`) and focuses at the end; failures → thread error ("Failed to revert thread state." fallback). Removed the success toast.
- `mac/WorkbenchCore/Sources/WorkbenchCore/ConversationRewind.swift` (new, pure): user-turn index mapping (host `ai:rewind` reverse index), kept-turn count, truncation (edited message + everything after it removed), stale-reload detection, recalled prompt (timeline text first, CLI prefill fallback), composer merge. `ConversationModel.revertToUserMessage` now truncates the timeline locally right after a successful `ai:rewind apply`, refreshes from the host and re-applies the cut if the reload is stale; added `isConnected` / `computerName`. Host files untouched (the existing isolated Git checkpoint restore in `host/features/ai/gitCheckpoint.js` / `aiSocket.js` already implements "Revert files too").
- `mac/App/Resources/Localizable.xcstrings`: +6 zh-Hans strings (761 total). No new files under `mac/App/Sources`, so no XcodeGen regeneration.

Verified:
- `(cd mac/WorkbenchCore && swift test)`: **40/40 passed** (+6 new `ConversationRewindTests`).
- `xcodebuild -project mac/App/9VibeMac.xcodeproj -scheme NineVibeMac -configuration Release -destination 'platform=macOS' -allowProvisioningUpdates -skipPackagePluginValidation build`: **BUILD SUCCEEDED**, 0 Swift warnings.

NOT verified: live mouse hovering / clicking in the running Workbench window (the user's running app and host were not relaunched or touched), the full dialog → `ai:rewind apply` → file restore round trip against a live host, and the T3GroupHover behaviour while wheel-scrolling under a stationary pointer.

## 2026-11-27 (center timeline 3-bug fix & 1:1 T3 Code replication) — Window-Safe Rewind Without Blank/Scrambled Chats, Full History Pagination (`Load earlier turns`), and Dismissible Active-Turn Task Progress

Root causes fixed:
1. **Prompt Edit ("Edit from here") scrambled or blanked sessions**:
   - `ConversationModel.inspectRewindCapability` previously called `attachStructuredAI(forceModeSwitch: true)` on modal open (sending `Ctrl+C` ×2 before confirmation), while `sessionMode.js` and `aiSocket.js` (`ai:create`) only checked `getConversation(sessionId)` without falling back to `session.conversationId` or `listAgentSessions` + `matchLiveSessions` — spawning an empty unbound session (`items = []`) and blanking the GUI.
   - `doorSession()` called `session.refreshFromStore()` without preserving `reloadFromStore`'s `leafOverride` / post-cut turn count, resurrecting pre-flush turns ~2 ms after `ai:rewind apply`, and `ConversationModel.revertToUserMessage` then sliced the reloaded tail window using window-relative `keptTurns`, scrambling multi-turn windows or wiping them to `[]` when editing the top visible turn.
   - `TranscriptItem.id` reset to `0..N` / `1..N` across mode switches and window shifts, reusing `"m<id>"` across different rows.
2. **Unable to view all conversation history**:
   - `recoverBundleFromTranscript` in `host/features/ai/transcript.js` omitted `{ full: true }`, capping non-Claude structured sessions to 200 events; `SessionHandler.js` capped `buildTranscriptItems` at 2,000 items / 512 KB; and `ConversationModel` / `ConversationView` never paginated `aiHistory` or offered a load-more control.
3. **Stuck, uncloseable Task Progress popup after turn stopped**:
   - `ActivityFeedParser.extractTaskProgress` scanned all historical turns across the session, never settled `.inProgress` spinners when a turn stopped, and `TaskProgressPanel` stayed docked forever with no Close (`×`) button.

What changed:
- **Host conversation binding, rewind & history** (`host/features/terminal/terminalSocket.js`, `host/features/terminal/sessionMode.js`, `host/features/terminal/handlers/SessionHandler.js`, `host/features/ai/constants.js`, `host/features/ai/transcript.js`, `host/features/ai/aiSession.js`, `host/features/ai/aiSocket.js`):
  - Added unified `resolveSessionConversation(sessionId, sessions)` used across `setSessionMode`, `getSessionTranscript`, `ai:create`, and `ai:rewind` so PTY → Structured AI transitions always resume the real CLI conversation instead of opening blank.
  - Enabled read-only `ai:rewind` (`list` / `preview`) directly from disk transcripts + `listGitCheckpoints` when a session is still in PTY mode; preserved `_rewindLeafOverride` + `_rewindExpectedTurns` across `reloadFromStore` / `refreshFromStore` (including 0-turn rewinds) and returned `remainingTurns` + `fromSeq`.
  - Passed `{ full: true }` in `recoverBundleFromTranscript` (`FULL_MAX_EVENTS = 10000`), added `ai:history` + `maxBytes` support (`AI_HISTORY_MAX_BYTES = 128 KB`), raised `buildTranscriptItems` ceiling to `20000` items / `2 MB`, and recognized `todo_list` / `todo` / `task_create` / `task_update` progress tools.
- **Mac & transport timeline rewind, pagination & Task Progress UX** (`ios/VibeTransport/Sources/VibeTransport/TerminalSession.swift`, `ios/VibeTransport/Sources/VibeTransport/RemoteAI.swift`, `mac/WorkbenchCore/Sources/WorkbenchCore/ConversationRewind.swift`, `mac/WorkbenchCore/Sources/WorkbenchCore/ActivityFeedModel.swift`, `mac/WorkbenchCore/Sources/WorkbenchCore/ConversationModel.swift`, `mac/App/Sources/Workbench/ChatCitations.swift`, `mac/App/Sources/Workbench/TimelineViews.swift`, `mac/App/Sources/Workbench/ActivityFeedViews.swift`, `mac/App/Sources/Workbench/ConversationView.swift`, `mac/App/Resources/Localizable.xcstrings`):
  - Removed destructive `attachStructuredAI` from `inspectRewindCapability`, added exact `messageId` + preview matching (`ConversationRewind.matchRewindPoint`), window-safe `itemsBefore(entryID:)` + `trimToRemainingTurns`, blank-screen fallback protection in `attachStructuredAI`, and stable non-colliding IDs (`idOffset + idx` for transcripts, `1_000_000 + seq` for structured events, `lastEntryID` tracking in `SelectableMessageTextView`, stable `WorkLogGroup.id`).
  - Added `RemoteAI.history`, `ConversationModel.loadEarlierHistory()` (chunked `aiHistory` prepending + progressive `2500 -> 8000 -> 20000` transcript expansion, plus automatic initial backfill when a heavy final turn leaves `< 4` user turns in the 32 KB window), and 1:1 T3 Code `TimelineHistoryControlView` (`── Load earlier turns ──`) preserving scroll anchor.
  - Scoped `extractCurrentTurnTaskProgress` strictly to the latest turn, settled `.inProgress` steps immediately on `stopTurn`/`interrupt`/turn end, auto-hid the docked `TaskProgressPanel` whenever the turn is not running (or all tasks complete), added an explicit `×` Close button (`Close task progress`), and rendered `Checklist` steps (`✓ / ◉ / ○`) inline inside `WorkLogEntryRow` matching T3 Code `V2ItemInspector.tsx`. Added 6 `zh-Hans` strings (767 total).

Verified:
- `host` sandboxed tests (`node shared/tools/run-tests.mjs . host --files aiSocket.test.mjs,aiEventSlice.test.mjs,claudeRewind.test.mjs,codexRewind.test.mjs,opencodeRewind.test.mjs,gitCheckpoint.test.mjs,sessionMode.test.mjs`): **6/6 runnable files passed** (`0 failures`).
- `(cd ios/VibeTransport && swift test)`: **390 executed, 15 skipped (live-host/backend offline), 0 failures**.
- `(cd mac/WorkbenchCore && swift test)`: **42/42 passed** (+2 new `ConversationRewindTests` covering windowed tail rewind & shifted index matching, +current-turn/stopped-turn assertions in `ComposerAndActivityFeedTests`).
- `NineVibeMac` Release build (`xcodebuild -project mac/App/9VibeMac.xcodeproj -scheme NineVibeMac -configuration Release -destination 'platform=macOS' -allowProvisioningUpdates -skipPackagePluginValidation build`): **BUILD SUCCEEDED**.
- Regenerated `MODIFICATIONS.md` (`modified 335, added 45, identical 1173, omitted 0`); `scan-brand.mjs`: 0 hits in `mac/`.
- Gracefully restarted live `host/index.js` child on `127.0.0.1:2308` (new PID `86301`, `/api/health` OK, PTY daemon intact) and relaunched `Release/9Vibe.app --workbench` (PID `86407`).

NOT verified: live manual mouse interaction inside the relaunched macOS Workbench window for multi-page `Load earlier turns` scroll-anchor stability, live end-to-end `"Edit from here?"` prompt edit + re-send across Claude/Codex/OpenCode sessions, and visual inspection of clicking `×` on `TaskProgressPanel` during an active turn.

## 2026-11-27 (4-bug follow-up fix) — Rewind Target Resolution & Wakeup, Git-Repo File Restore, Modal I-Beam Cursor Shield & Universal User-Message Edit Button

Root causes fixed:
1. **`"That turn is no longer in this conversation. Reload the chat and try again."` on clicking "仅退回对话" (`Revert and keep changes`)**:
   - Sleeping/idle-killed `Codex` (`appServer == null`) or `Claude` sessions returned `points = []` on `ai:rewind apply`, `codexRewind.listRewindPoints` capped at `50` oldest turns, `aiSession.js` checked only `this.cliSessionId` (null on Codex where ID lives in `this.threadId`), `ai:create` reused unbound empty `AiSession`s, and minor turn-count differences between client and CLI caused strict index lookup to miss.
2. **“同时还原文件” (`Revert files too`) disabled / unclickable**:
   - `hasFileCheckpoint` previously required pre-existing `refs/9vibe/checkpoints` refs or `baseSupport.files == true`, leaving Codex, Antigravity, OpenCode, and PTY-entered turns disabled even inside Git repositories.
3. **Blinking I-beam (`|`) cursor flickering over modal footer buttons (`仅退回对话` / `同时还原文件` / `取消`)**:
   - `EditFromHereModal` sat in a SwiftUI `ZStack` over `AutoSizingMessageNSTextView` and `ComposerNSTextView` (`NSTextView` subclasses), whose AppKit cursor rects and `.inVisibleRect` `NSTrackingArea`s continuously emitted `NSCursor.iBeam` right through the SwiftUI backdrop and buttons (leaving only narrow gaps between underlying bubbles showing `pointingHand`), compounded by `.textSelection(.enabled)` on the modal description text.
4. **Missing Edit (`pencil`) button under all user messages in some session windows**:
   - `ConversationModel` dropped `t.agent` from `getSessionTranscript` (leaving `engineId == nil` on shell-launched or idle resumed sessions) and restricted `rewindableEngines` to 4 engines (excluding Antigravity, Pi, Devin, Hermes).

What changed:
- **Host rewind wakeup, target matching & Git file restore** (`host/features/ai/codexRewind.js`, `host/features/ai/gitCheckpoint.js`, `host/features/ai/aiSession.js`, `host/features/ai/aiSocket.js`, `host/features/terminal/handlers/InputHandler.js`, `host/test/gitCheckpoint.test.mjs`):
  - Added `AiSession.ensureStartedForRewind()` to wake sleeping Codex `appServer` / Claude sessions before `ai:rewind`, fixed `this.cliSessionId || this.threadId` in `refreshFromStore`/`reloadFromStore`, raised `codexRewind` turn limit to `500`, healed unbound empty `AiSession`s on `ai:create`, added `matchTargetPoint` (`messageId` + reverse index + `expectedText` matching), and added `rewindViaSessionHistory` fallback across all 8 engines.
  - Enabled `files: true` / `hasFileCheckpoint: true` in Git repositories (`isGitRepository(cwd)`), added PTY prompt Git checkpoint capture in `InputHandler.js`, and implemented `restoreFilesFromHistory` (reversing discarded turn string edits and restoring/removing discarded turn touched files against `HEAD` while leaving unrelated user edits untouched).
- **Modal cursor shield & universal Edit button** (`mac/App/Sources/Workbench/T3Tooltip.swift`, `mac/App/Sources/Workbench/ActivityFeedViews.swift`, `mac/App/Sources/Workbench/ChatCitations.swift`, `mac/App/Sources/Workbench/ComposerTextView.swift`, `ios/VibeTransport/Sources/VibeTransport/RemoteAI.swift`, `mac/WorkbenchCore/Sources/WorkbenchCore/ConversationModel.swift`):
  - Added `pushModalShield()` / `popModalShield()` and `shouldSuppressTextCursor` (`modalShieldCount > 0 || isHoveringPointerTarget`) on `T3TooltipController`, overriding `resetCursorRects`, `cursorUpdate`, `mouseMoved`, and `mouseEntered` in both `AutoSizingMessageNSTextView` and `ComposerNSTextView` so underlying `NSTextView`s can never emit `NSCursor.iBeam` over modal dialogs or hovered buttons; removed `.textSelection(.enabled)` from `EditFromHereModal` description and moved `.t3PointerCursor` inside `T3DialogButtonStyle`.
  - Stored `transcriptAgent` from `getSessionTranscript` / `ai:create` in `ConversationModel`, expanded `rewindableEngines` to all 8 AI engines plus transcript-backed sessions, and forwarded `expectedText` in `RemoteAI.rewindApply`.

Verified:
- `host` sandboxed tests (`node shared/tools/run-tests.mjs . host --files aiSocket.test.mjs,claudeRewind.test.mjs,codexRewind.test.mjs,opencodeRewind.test.mjs,gitCheckpoint.test.mjs`): **5/5 passed** (+new `restoreFilesFromHistory` test in `gitCheckpoint.test.mjs`).
- `(cd mac/WorkbenchCore && swift test)`: **42/42 passed**.
- `NineVibeMac` Release build (`xcodebuild -project mac/App/9VibeMac.xcodeproj -scheme NineVibeMac -configuration Release -destination 'platform=macOS' -allowProvisioningUpdates -skipPackagePluginValidation build`): **BUILD SUCCEEDED**.
- Regenerated `MODIFICATIONS.md` (`modified 336, added 45, identical 1172, omitted 0`); `scan-brand.mjs`: 0 hits in `mac/`.
- Gracefully restarted live `host/index.js` child on `127.0.0.1:2308` (PID `57952`, `/api/health` OK) and relaunched `Release/9Vibe.app --workbench` (PID `58134`).

NOT verified: live manual mouse verification inside the relaunched macOS window of steady `pointingHand` cursor across all three `EditFromHereModal` buttons, live click of both "仅退回对话" and "同时还原文件" on existing Codex/Claude/Antigravity sessions, and hover Edit button visibility across previously shell-launched session windows.


## 2026-11-27 (11-item desktop + iOS + shared parity pass) — Mac Center Scroll-to-End Auto-Hide, T3 Lucide Icons, Live Elapsed & Streaming Thinking, Seamless GUI/CLI Sync + Smart Copy, Hidden Sidebar Scroller, Usage Parity & Deduped History

What changed:
- **Scroll-to-bottom auto-hide (`mac/App/Sources/Workbench/ChatCitations.swift`, `ConversationView.swift`)**: Added `TimelineScrollController.scrollToEnd()` with multi-pass `LazyVStack` clipView settling, updated `TimelineScrollObserver` with `dist <= 200` synchronous `0 ms` hide (accounting for the `165 pt` bottom breathing spacer plus T3's `40 px` threshold) and `150 ms` show debounce, added macOS 15+ `onScrollVisibilityChange` sentinel fallback, and switched `ScrollToEndButton` to T3's Lucide `chevronDown`.
- **1:1 T3 Code Lucide icons & Edit prompt icon (`mac/App/Sources/Workbench/ActivityFeedViews.swift`, `TimelineViews.swift`)**: Added `T3LucideIcon` / `T3LucideIconView` rendering T3 Code's 24×24 vector strokes (`pencil`, `copy`, `check`, `brain`, `hammer`, `wrench`, `terminal`, `eye`, `squarePen`, `search`, `globe`, `listTodo`, `bot`, `code`, `browser`, `smartphone`, `pullRequest`, `messageCircle`, `zap`, `circleAlert`, `x`, `chevronRight`, `chevronDown`) and updated user-row `"Edit from here"` to T3's exact `PencilIcon` (`12 pt`).
- **Fast turn start + live elapsed (`已工作 xx秒`) + streaming thinking (`ActivityFeedModel.swift`, `ActivityFeedViews.swift`, `ConversationView.swift`, `ConversationModel.swift`, `ComputerSession.swift`, `aiSocket.js`, `claudeAdapter.js`, `codexAppServer.js`, `codexAdapter.js`, `antigravityAdapter.js`, `Localizable.xcstrings`)**: Made `captureGitCheckpoint` concurrent (`0 ms` prompt dispatch stall), removed duplicate `refreshFromStore` on `ai:create`, added optimistic `pendingPrompts` + `turnStartedAt`, extracted live `thinking` blocks across Claude / Codex / Antigravity adapters, and added `T3PendingTurnIndicatorView` (`Working for Xs` / `已工作 X秒` + `Thinking` / `思考中` shimmer + up to 4 live-evolving thought lines).
- **GUI <-> CLI sync without extra Enter (`\r`) + CLI `⌘C` / `Ctrl+C` copy (`sessionMode.js`, `SessionHandler.js`, `ConversationModel.swift`, `WorkbenchModel.swift`, `TerminalPaneView.swift`)**: Inspected PTY foreground process before sending `\x03\x03` or waiting `1200 ms`, cancelled pending timers across mode switches to eliminate duplicate `${CLEAR_LINE}${line}\r` injections, added `detachStructuredAIForTerminalMode()` / `syncOnReturnFromTerminal()` + live `"output"` transcript refresh, and subclassed `WorkbenchTerminalView` + `clipboardCopy` delegate for `⌘C`/`⌘V`/`⌘A`, smart `Ctrl+C` copy-when-selected (`\x03` when empty), `Ctrl+Shift+C`/`V`, and context menu.
- **Left sidebar scroller removal (`SidebarView.swift`)**: Added `SidebarScrollerHider` disabling `NSScrollView` scrollers at the AppKit level across frame and system scroller-style changes.
- **Usage & Cost parity + no open sessions in History (`usageScanner.js`, `UsageEngine.swift`, `statusManager.js`, `agentHistory.js`, `SessionHandler.js`, `ComputerSession.swift`, `SidebarView.swift`, `Sheets.swift`)**: Aligned Claude `usage.iterations`, OpenCode SQLite `-wal` cache key & SQLite timestamp parsing, Gemini-4 fallback rates, `CODEX_HOME`, `rateTable` reset on rescan, `engineFromAgent` surface normalization in `statusManager`, and `isHistoryItemOpen` / `visibleHistory` filtering.

Verified:
- `node shared/tools/run-tests.mjs . host --files agentHistory.test.mjs,conversationId.test.mjs,conversationModes.test.mjs,aiSocket.test.mjs,claudeRewind.test.mjs,gitCheckpoint.test.mjs,claudeAdapterAdopt.test.mjs,claudeHarnessEvents.test.mjs,antigravityParity.test.mjs,searchAgentSessions.test.mjs,usageScanner.test.mjs,statusManager.test.mjs` — **12/12 files passed**.
- `(cd mac/WorkbenchCore && swift test)` — **42 tests passed, 0 failures**.
- `(cd mac/MacCore && swift test)` — **50 tests passed (48 XCTest + 2 Swift Testing), 0 failures**.
- `(cd ios/VibeTransport && swift test)` — **390 tests passed, 15 skipped, 0 failures**.
- `node shared/tools/scan-brand.mjs .` & `node shared/tools/gen-modifications.mjs ../upstream/9remote-baseline .` — clean, `MODIFICATIONS.md` regenerated (`modified 337, added 45`).
- `NineVibeMac` Release `xcodebuild` + live host child respawn on `127.0.0.1:2308` + `9Vibe.app --workbench` relaunch.

NOT verified: live interactive user testing of `Ctrl+C` selection copy vs. empty-selection SIGINT inside an active TUI session, live streaming thinking rows on a multi-minute Claude/Codex/Antigravity turn, and side-by-side dollar comparison on a physical iPhone vs. Mac after force-rescan.


## 2026-11-28 (7-item desktop + iOS + usage parity pass) — Global Mac Cursors, Continuous Rich-Text & Cross-Row Selection, Dual Files Panels + Universal Media/QuickLook Preview & 1:1 Usage Cost Parity

What changed:
- **Context-appropriate mouse cursors across all desktop scenarios (`mac/App/Sources/Workbench/T3Tooltip.swift`, `ComposerTextView.swift`, `ChatCitations.swift`, `WorkbenchView.swift`, `ActivityFeedViews.swift`, `ConversationView.swift`, `SidebarView.swift`, `Sheets.swift`, `DesktopPanel.swift`, `DashboardWindowView.swift`, `MenuContent.swift`, `UsagePanel.swift`)**: Added `T3CursorKind` (`.pointingHand`, `.iBeam`, `.resizeLeftRight`, `.resizeUpDown`, `.arrow`), `beginSplitterDrag`/`endSplitterDrag`, `.t3IBeamCursor()`, `.t3Cursor(_:)`, and `showArrowWhenDisabled` (fixing `.t3Tooltip` before `.disabled` modifier order) so selectable prose and inputs show `.iBeam`, enabled controls show `.pointingHand`, splitters show `.resizeLeftRight`/`.resizeUpDown` without `NSCursor` stack leaks, and disabled controls show `.arrow`.
- **Continuous drag text selection across differently formatted Markdown & adjacent rows (`mac/App/Sources/Workbench/ChatCitations.swift`, `TimelineViews.swift`)**: Added `RichMessageLayoutManager`, `MarkdownBlocks.richRendered(...)`, and `CodeBlockCopyButtonView` so headings, bold/italic, inline code pills, lists, blockquotes, horizontal rules, and fenced code cards render inside a single unified `AutoSizingMessageNSTextView` per message; added `TimelineSelectionCoordinator` so vertical drags highlight and `⌘C`-copy seamlessly across multiple timeline rows.
- **Simultaneous dual Files panels + universal file format preview/playback (`mac/App/Sources/Workbench/WorkbenchModel.swift`, `InspectorPanels.swift`, `FilesPanel.swift`, `ios/VibeTransport/Sources/VibeTransport/FileDownload.swift`, `host/features/fileExplorer/transfer/TransferManager.js`)**: Added `InspectorTab.files2` (`Files 2`), `dualFilesSplit` side-by-side split mode with draggable `.resizeLeftRight` divider, and `"Open in Second Files Panel"`; fixed double-click precedence on file rows; extended `startStreamMedia` (`raw`, `flow`, up to `500 MB`) and added `RemoteFiles.downloadToFile` streaming directly to disk (`FileHandle`) plus `AVPlayerView` (video/audio), `PDFView` (PDF), zoomable `NSImage` (images), `QLPreviewView` + hex dump toggle (Office/archives/QuickLook/binaries), and head+tail large log preview so right-click `"Open"` and double-click never fail with `tooLarge`.
- **1:1 AI Usage & Cost parity (`host/features/quotaTracker/usageScanner.js`, `mac/WorkbenchCore/Sources/WorkbenchCore/UsageEngine.swift`, `mac/App/Sources/Workbench/UsagePanel.swift`, `mac/WorkbenchCore/Sources/WorkbenchCore/ComputerSession.swift`)**: Fixed `parseLiteLLMRates` in `usageScanner.js` so LiteLLM first-party bare aliases (`anthropic/claude-opus-4-6`, etc.) override `builtInRates()` identically to `UsageEngine.swift`, fixed `null` `cache_read_input_token_cost` falling back to `input` instead of `Number(null) === 0`, aligned Claude Opus 4.5/4.6/5.5 fallback rates (`$5/$25/$0.50/$6.25`), signed 64-bit protobuf varint decoding (`BigInt.asIntN(64, val)`), multi-slash `lookupRate`, OpenCode SQLite `time_created` parsing, Codex `cum <= lastCumulative`, and `DeviceIdentity.fresh` per-attempt `peerId`.

Verified:
- `node shared/tools/run-tests.mjs . host --only usageScanner` — **1/1 file passed (5/5 unit tests)** including LiteLLM bare-alias override, `null` cache fallback, signed negative protobuf varint, and `Connection.detach` stale-carrier guard; `npx eslint` clean.
- `(cd mac/WorkbenchCore && swift test)` — **43 tests passed, 0 failures**.
- `(cd mac/MacCore && swift test)` — **50 tests passed, 0 failures**.
- `(cd ios/VibeTransport && swift test)` — **390 tests passed, 15 skipped, 0 failures**.
- `NineVibeMac` Release build (`xcodebuild -project mac/App/9VibeMac.xcodeproj -scheme NineVibeMac -configuration Release -destination 'platform=macOS' -allowProvisioningUpdates -skipPackagePluginValidation build`): **BUILD SUCCEEDED** with **0 Swift warnings**.
- Regenerated `MODIFICATIONS.md` (`node shared/tools/gen-modifications.mjs ../upstream/9remote-baseline .`) and ran `scan-brand.mjs` (0 occurrences in `mac/`).
- Gracefully respawned live `host/index.js` child on `127.0.0.1:2308` (`PID 36563`, `/api/health` OK) and relaunched `Release/9Vibe.app --workbench` (`PID 36648`).

NOT verified: live interactive mouse drag across mixed Markdown + code blocks and cross-row `⌘C` in the running Workbench window, live video/PDF/QuickLook playback of >50 MB remote files over WAN relay, and side-by-side live iPhone vs. Mac Usage screen inspection after force-refresh.


## 2026-11-29 — Fix Open Sessions Auto-Closing Into History (Port-First Host Boot, Atomic Metadata & Supervisor Guard)

What changed:
- **Root cause found in live `~/.9vibe/logs/agent.log` & `ps -ef`**: Two orphaned `node host/cli/index.js start` supervisors (`PPID 1`, `fail#680` / `fail#263`) were respawning duplicate `host/index.js` processes every 60 s. Because `host/index.js` ran `initializeTerminal()` and `startTransportServer()` BEFORE `server.listen(2308)` hit `EADDRINUSE`, concurrent non-atomic `fs.writeFileSync` calls on `~/.9vibe/state/sessions.json` caused `loadSessionMetadata()` to read `{}` during truncation, triggering `daemonClient.deleteSession(s.id)` in `_syncDaemonSessions()` and broadcasting `sessionClosed` to both `9Vibe.app` and `VibeApp` (and stealing the Cloudflare `4409` signaling socket every 60 s).
- **Fixes (`host/index.js`, `host/features/terminal/ptyHelper.js`, `host/features/terminal/terminalSocket.js`, `host/cli/core/lifecycle.js`, `host/test/sessionStability.test.mjs`)**:
  - Bound `server.listen(port)` first in `host/index.js` (returning `503 {"status":"starting"}` until `initializeTerminal()` and `startTransportServer()` finish) so duplicate processes exit on `EADDRINUSE` before touching `ptyDaemon`, `sessions.json`, `vite`, or signaling.
  - Switched `saveSessionMetadata`, `saveSessionMetadataRaw`, `saveGroups`, `saveWorkspaces`, and `saveSessionNote` to atomic write-temp-rename (`writeJsonAtomic`), added `loadSessionMetadataResult()` corruption detection, and changed `_syncDaemonSessions()` (`reconcileDaemonSessions`) to adopt live `ptyDaemon` PTYs rather than deleting them (persisting metadata deletion on genuine `sessionClosed`).
  - Added `isHealthyHostRunning` and `ownsServer` guards in `lifecycle.js` so duplicate/orphaned CLI supervisors exit cleanly when another healthy 9Vibe server owns port `2308` without killing port `2308` or `cloudflared`.
  - Terminated the two rogue orphaned `host/cli/index.js start` processes and leaked `vite` processes on the dev Mac without disturbing `ptyDaemon` (`PID 13770`) or upstream `~/.9remote` (`PID 41794`), then rebuilt and relaunched `Release/9Vibe.app --workbench` (`PID 5143` -> `5194` -> `5219`).

Verified:
- `node shared/tools/run-tests.mjs . host --files sessionStability.test.mjs,statusManager.test.mjs,agentHistory.test.mjs,conversationModes.test.mjs,aiSocket.test.mjs,usageScanner.test.mjs` — **6/6 files passed**; `npx eslint` clean.
- `(cd mac/WorkbenchCore && swift test)` — **43 tests passed, 0 failures**; `(cd mac/MacCore && swift test)` — **50 tests passed, 0 failures**.
- `NineVibeMac` Release `xcodebuild` — **`** BUILD SUCCEEDED **`**.
- Regenerated `MODIFICATIONS.md` (`modified 338, added 46, identical 1170, omitted 0`) and verified live `http://127.0.0.1:2308/api/health` (`{"status":"ok"}`) with a single clean supervisor tree (`5143 -> 5194 -> 5219`).

NOT verified: multi-hour soak observation of open sessions inside the relaunched `9Vibe.app` Workbench window across macOS sleep/wake cycles.


## 2026-11-30 — Ephemeral `TMPDIR` Self-Healing & Remote Desktop `cursorCaptured` Metadata

What changed:
- **Root cause found in live `~/.9vibe/logs/agent.log` & `ps eww`**: When `9Vibe.app` spawned `node host/cli/index.js start`, `ShellEnvironment.apply` inherited an ephemeral caller `TMPDIR` that was later deleted, causing `macFrameStore` and `macScreencapture` (`os.tmpdir()`) to fail with `ENOENT` and fall back to `node-screenshots` (`XCap`), which captures the macOS hardware cursor into tiles (`cursorCaptured: true`) while iOS simultaneously rendered its local `MacPointerView` cursor.
- **Fixes (`mac/MacCore/Sources/MacCore/ShellEnvironment.swift`, `host/features/remote/adapters/macFrameStore.js`, `host/features/remote/adapters/macScreencapture.js`, `host/features/remote/adapters/captureAdapter.js`, `host/features/remote/TileManager.js`, `host/features/remote/handlers/ScreenHandler.js`)**:
  - Updated `ShellEnvironment.apply(_:to:)` to validate `TMPDIR` on disk and fall back to `"/tmp/"` whenever missing or stale.
  - Added dynamic `resolveExistingTempDir()` fallback (`/private/tmp` / `/tmp`) in `macFrameStore.js` and `macScreencapture.js` when `os.tmpdir()` no longer exists.
  - Propagated `cursorCaptured` through `captureAdapter` -> `TileManager` -> `ScreenHandler` (`screen-dimensions`, including live `dimensionsChanged` re-emission when the capture backend flips) and clean-rebuilt `NineVibeMac` against the updated `VibeTransport.RemoteDesktopSession.ScreenInfo` layout.
  - Cleanly restarted `Release/9Vibe.app --workbench` (`PID 58142 -> 58207 -> 58320`) with `TMPDIR=/tmp/`, preserving all 4 live `ptyDaemon` sessions.

Verified:
- `node shared/tools/run-tests.mjs . host --only mac` — **5/5 files passed**; `npx eslint` on all modified host remote files — **0 warnings, 0 errors**.
- `(cd mac/MacCore && swift test)` — **50 tests passed, 0 failures**; `(cd mac/WorkbenchCore && swift test)` — **43 tests passed, 0 failures**; `(cd ios/VibeTransport && swift test)` — **390 tests passed, 15 skipped, 0 failures**.
- `xcodebuild -project mac/App/9VibeMac.xcodeproj -scheme NineVibeMac -configuration Release -destination 'platform=macOS,arch=arm64' -allowProvisioningUpdates -skipPackagePluginValidation clean build` — **`** CLEAN SUCCEEDED **` / `** BUILD SUCCEEDED **`**.
- Regenerated `MODIFICATIONS.md` (`modified 338, added 46, identical 1170, omitted 0`), verified live `http://127.0.0.1:2308/api/health` (`{"status":"ok"}`), `TMPDIR=/tmp/` on `host/index.js`, and `~/.9vibe/logs/agent.log` (`vImageResize init: ok`, `getSessions ack -> 4 sessions`, zero `ENOENT`).

NOT verified: live multi-monitor switching between a primary display using `screencapture` and an external display falling back to `node-screenshots` on physical hardware.



## 2026-11-30 — Persistent Release TCC Signing (`CODE_SIGN_INJECT_BASE_ENTITLEMENTS = NO`) & Workbench Permission Banner

- **What changed**:
  - Updated `mac/App/project.yml` (`Release` config: `CODE_SIGN_INJECT_BASE_ENTITLEMENTS: NO`) and regenerated `mac/App/9VibeMac.xcodeproj` via XcodeGen (`2.46.0`) so `Release/9Vibe.app` no longer carries `com.apple.security.get-task-allow = true`. Without `get-task-allow`, macOS TCC anchors Accessibility & Screen Recording grants to `cc.9vibe.mac`'s Apple Development Designated Requirement instead of a per-build CDHash, preventing future rebuilds from invalidating remote mouse/keyboard control.
  - Added a dismissible top permission banner in `mac/App/Sources/Workbench/WorkbenchView.swift` (+ `zh-Hans` strings in `mac/App/Resources/Localizable.xcstrings`) whenever `!host.accessibilityGranted || !host.screenRecordingGranted` with 1-click `Allow Accessibility…`, `Allow Screen Recording…`, and `Recheck` actions.
- **Verified**:
  - `xcodebuild -project mac/App/9VibeMac.xcodeproj -scheme NineVibeMac -configuration Release -destination 'platform=macOS' -allowProvisioningUpdates -skipPackagePluginValidation build`: **`** BUILD SUCCEEDED **`**.
  - Verified `codesign -d --entitlements -` on `Release/9Vibe.app` contains only `com.apple.security.automation.apple-events = true` (zero `get-task-allow`) and `codesign -dr -` shows certificate-anchored Designated Requirement for `cc.9vibe.mac`.
  - Gracefully restarted `Release/9Vibe.app --workbench` (`PID 20448`) and its owned `host/index.js` on port `2308` (`PID 20469`, `/api/health` OK, `ptyDaemon` `PID 13770` and all 9 saved sessions preserved).
- **NOT verified**: Clicking `Allow Accessibility…` inside macOS System Settings -> Privacy & Security -> Accessibility (requires interactive human approval in macOS TCC) and subsequent live mouse/keyboard movement from a physical iPhone.


## 2026-11-30 — Phase 1 Self-Hosted User Login & Account Management (Email OTP + Apple + Google + GitHub)

- **What changed**:
  - **macOS Native Auth & Account UI (`mac/App/Sources/Workbench/MacAuthPlatformBridge.swift`, `MacAccountViews.swift`, `WorkbenchModel.swift`, `SidebarView.swift`, `WorkbenchView.swift`, `DashboardWindowView.swift`, `mac/App/project.yml`, `Localizable.xcstrings`)**:
    - Wired shared `VibeTransport.AuthManager` (backed by Mac `KeychainSecretStore`) into `WorkbenchModel`, with automatic `apiKeyHead` host binding (`syncThisMacHostWithAccount`) when signed in.
    - Added T3-style Account / `Sign In` trigger in the Workbench bottom-left sidebar footer (`SidebarView.footer`) + `MacAuthSheet` (Email 6-digit OTP primary + Sign in with Apple + Google + GitHub via native `ASAuthorizationAppleIDProvider` / `ASWebAuthenticationSession`) + `MacAccountSheet` & new `Account` section in `DashboardWindowView` (profile edit, Phase 2 Plan & 3-Day Trial status card, linked sign-in methods, active devices/sessions revocation, linked computers, Sign Out, and Delete Account).
    - Registered `CFBundleURLTypes` (`ninevibe://auth/callback`), enabled `com.apple.developer.applesignin` in `mac/App/App.entitlements`, added +72 `zh-Hans` strings, and regenerated `9VibeMac.xcodeproj` via XcodeGen (`2.46.0`). No forced login/paywall gate yet.
- **Verified**:
  - `(cd ios/VibeTransport && swift test)`: **394 executed, 15 skipped, 0 failures**; `(cd mac/WorkbenchCore && swift test)`: **43/43**; `(cd mac/MacCore && swift test)`: **50/50**.
  - `xcodebuild -project mac/App/9VibeMac.xcodeproj -scheme NineVibeMac -configuration Release -destination 'platform=macOS' -allowProvisioningUpdates -allowProvisioningDeviceRegistration -authenticationKeyPath ... -skipPackagePluginValidation build`: **`** BUILD SUCCEEDED **`** with **0 Swift warnings** in all new/edited auth files; embedded `Mac Team Provisioning Profile: cc.9vibe.mac` (`81ea9bfb-991d-49d9-97ae-f6d732a46464`); `codesign -d --entitlements -` confirms `com.apple.developer.applesignin = ["Default"]` and `com.apple.security.automation.apple-events = true` (zero `get-task-allow`); `scan-brand.mjs`: 0 hits.
  - Gracefully relaunched newly signed `Release/9Vibe.app --workbench` (`PID 96014`) with live `host/index.js` (`PID 20469`, `/api/health` OK) and `ptyDaemon` (`PID 13770`) preserved untouched.
- **NOT verified**: Interactive GUI testing of Email OTP / Sign in with Apple / Google / GitHub login flows inside `MacAuthSheet` & `MacAccountPane` against live `https://9vibe.cc`.


## 2026-11-30 — Mac Auth & Account Overhaul: Loopback Browser Tab OAuth, Cached Avatars, Account Merge Feedback & 1:1 T3 Code UI + Official Logos

- **What changed**:
  - **Default-browser tab OAuth via ephemeral `127.0.0.1` loopback (`mac/App/Sources/Workbench/MacAuthPlatformBridge.swift`, `ios/VibeTransport/Sources/VibeTransport/Auth/{AuthClient,AuthManager}.swift`)**: Replaced `ASWebAuthenticationSession` (which spawned a standalone Safari popup window and stalled on `about:blank`) with `LoopbackOAuthServer` (`Network.NWListener` bound strictly to `127.0.0.1:0`), pre-minted `POST /api/auth/oauth/:provider/start` (`prepareOAuthLoginAsync`), `NSWorkspace.shared.open(authorizeURL)` (opens a new tab inside the user's running default browser), T3-styled bilingual HTML completion page (modeled on `reference/t3code/apps/server/src/cloud/cliAuthHtml.ts`), explicit cancellation (`cancelActiveOAuth`), and `NSApp.activate` refocus on callback. Retained `ASAuthorizationController` strongly across Sign in with Apple flows. Fixed `+`-encoded `error_description` decoding in `AuthManager.completeOAuthCallback`.
  - **Cached user avatars (`ios/VibeTransport/Sources/VibeTransport/Auth/AuthAvatarCache.swift`, `MacAccountViews.swift`, `SidebarView.swift`)**: Added shared memory + disk (`Caches/9Vibe/avatars`) `AuthAvatarCache` actor and `MacUserAvatarView` in the Workbench sidebar footer and Account profile view.
  - **1:1 T3 Code / Clerk Auth & Account UI + exact platform logos (`MacAccountViews.swift`, `mac/App/Resources/Localizable.xcstrings`)**: Redesigned `MacAuthSheet` (T3 `clerkAppearance.ts` / `index.css` colors & radii, left-aligned header, horizontal Apple/Google/GitHub social button row with exact vector logos from T3 Code `Icons.tsx` Apple path + 4-color Google G + GitHub Octocat, centered `or` divider, crisp email field + T3 blue `Continue` button, 6-box segmented OTP code input, browser-waiting strip with Cancel) and `MacAccountSheet` / `MacAccountPane` (Clerk 2-column UserProfile modal with left nav rail `Profile`/`Security`/`Subscription`/`Computers`, `ClerkUserProfilePage` header + Refresh button, `ClerkUserProfileRow` bordered icon tiles, top-placed dismissible error/success banners, and safe duplicate-provider dictionary handling). Added +48 `zh-Hans` strings.
- **Verified**:
  - `(cd ios/VibeTransport && swift test)` (incl. `AuthClientTests 4/4` testing `prepareOAuthLoginAsync` against a real Node backend), `(cd mac/WorkbenchCore && swift test)`, `(cd mac/MacCore && swift test)`: **all passed, 0 failures**.
  - Signed Release build (`xcodebuild -project mac/App/9VibeMac.xcodeproj -scheme NineVibeMac -configuration Release -destination 'platform=macOS,arch=arm64' -skipPackagePluginValidation -allowProvisioningUpdates ... build`): **`** BUILD SUCCEEDED **`**; `codesign -d --entitlements :-` verified `com.apple.developer.applesignin` present and zero `get-task-allow`.
  - Gracefully relaunched `Release/9Vibe.app --workbench` (`PID 97000`) while keeping `host/index.js` (`PID 20469`), `ptyDaemon` (`PID 13770`), and upstream `9remote` (`PID 41794`) untouched.
- **NOT verified**: Live interactive click-through inside the running macOS app of Google/GitHub default-browser new-tab OAuth callback, Sign in with Apple sheet, provider linking/merging with real accounts, and visual inspection of avatar image rendering.


## 2026-11-30 — Reliable Browser-to-Mac OAuth Return (Loopback + `ninevibe://` URL Scheme + Server Poll)

- **What changed**:
  - **Shared OAuth polling & deduplication (`ios/VibeTransport/Sources/VibeTransport/Auth/{AuthModels,AuthClient,AuthManager}.swift`, `AuthClientTests.swift`)**: Added `OAuthPollResponse`, `AuthPendingOAuth`, `AuthClient.pollOAuthStatus(clientState:codeVerifier:)`, `AuthManager.handleIncomingOAuthCallbackURL(_:)`, `pollPendingOAuthOnce()`, and `waitForOAuthPoll(...)` with single-flight `completedOAuthStates` deduplication across concurrent delivery channels.
  - **3-channel macOS OAuth return & `LSUIElement` refocus (`mac/App/Sources/Workbench/MacAuthPlatformBridge.swift`, `NineVibeApp.swift`, `WorkbenchModel.swift`, `MacAccountViews.swift`)**: Converted `MacAuthCoordinator` to a shared singleton racing `LoopbackOAuthServer` + `ninevibe://auth/callback` URL scheme (`application(_:open:)`) + `POST /api/auth/oauth/poll` (15-min timeout), added `bringAppToFront()` using `NSRunningApplication.current.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])` + `orderFrontRegardless()` so `LSUIElement = true` reliably foregrounds 9Vibe above Chrome/Safari, and removed `.onDisappear` auto-cancel on the auth sheet so switching to the browser never cancels an in-flight login.
- **Verified**:
  - `(cd ios/VibeTransport && swift test)` (incl. `AuthClientTests 4/4` covering `pollOAuthStatus`), `(cd mac/WorkbenchCore && swift test)`, `(cd mac/MacCore && swift test)`: **all passed, 0 failures**.
  - Signed Release build (`xcodebuild -project mac/App/9VibeMac.xcodeproj -scheme NineVibeMac -configuration Release -destination 'platform=macOS,arch=arm64' -skipPackagePluginValidation -allowProvisioningUpdates ... build`): **`** BUILD SUCCEEDED **`**, re-registered with LaunchServices (`lsregister -f`), and cleanly relaunched `Release/9Vibe.app --workbench` (`PID 45835`) with `host/index.js` (`PID 20469`), `ptyDaemon` (`PID 13770`), and upstream `9remote` (`PID 41794`) preserved untouched.
- **NOT verified**: Live interactive click-through in a real desktop browser entering username + password on Google/GitHub and observing automatic tab-to-app foregrounding on macOS.


## 2026-12-01 — TAO Brand Assets Integration (`tao-brand-assets-kit`)

- **What changed**:
  - **macOS Asset Catalog (`mac/App/Resources/Assets.xcassets/`)**:
    - Replaced all 10 `AppIcon.appiconset` PNGs (`16x16@1x`..`512x512@2x`) from `docs/brand/tao-brand-assets-kit/06_macos_dock/tao-macos-dock-{128,256,512,1024}.png` (native macOS Dock squircle & drop shadow).
    - Added `TaoMenuBarTemplate.imageset` (`taoTemplate.png/@2x/@3x` with `template-rendering-intent: "template"`), `TaoMenuBarActive.imageset` (dark/light menu bar variants), and adaptive vector SVG image sets (`TaoMark`, `TaoHorizontal`, `TaoVertical`, `TaoWordmark`) automatically switching between light-bg and dark-bg variants with macOS appearance.
  - **macOS UI Integration (`NineVibeApp.swift`, `MenuContent.swift`, `SidebarView.swift`, `MacAccountViews.swift`, `DashboardWindowView.swift`)**:
    - Switched `MenuBarExtra` icon to `TaoMenuBarTemplate` (`.renderingMode(.template)` so macOS adapts automatically to any dark/light wallpaper; dimmed when stopped/starting; alert SF symbols kept for pending approval & problem states).
    - Replaced legacy `"9Vibe"` / `"9V"` headers in `MenuContent` popover (squircle `TaoMark` + status dot + `TaoWordmark`), Workbench `SidebarView.sidebarTopHeader` (`TaoHorizontal` + status dot), `MacAuthSheet` (`TaoHorizontal`), and `DashboardWindowView` sidebar footer (`TaoMark` + status dot).
- **Verified**:
  - `xcodebuild -project mac/App/9VibeMac.xcodeproj -scheme NineVibeMac -configuration Debug -destination 'platform=macOS' -allowProvisioningUpdates -skipPackagePluginValidation build`: **`** BUILD SUCCEEDED **`** with **0 `actool` warnings**.
  - `(cd mac/MacCore && swift test)`: **50/50 passed**; `(cd mac/WorkbenchCore && swift test)`: **43/43 passed**.
- **NOT verified**: Relaunching the user's running macOS app to visually inspect the live menu bar icon, Dock icon, popover, and Workbench sidebar across macOS Light/Dark appearances and wallpapers (left the user's live macOS app & host untouched).


## 2026-12-01 — Full Product Rebrand to TAO（掏）+ "开掏！" Touchpoints

- **What changed**:
  - Updated `mac/App/project.yml` (`CFBundleDisplayName: TAO`, `NSAppleEventsUsageDescription`, `NSLocalNetworkUsageDescription`) and regenerated `mac/App/9VibeMac.xcodeproj` & `mac/App/Info.plist` via XcodeGen `2.46.0` (preserving `PRODUCT_BUNDLE_IDENTIFIER = cc.9vibe.mac`, `PRODUCT_NAME = 9Vibe`, `ninevibe://`, `9VibeWorkbench` autosave key, `~/.9vibe`, and `Application Support/9Vibe` for zero-disruption upgrades).
  - Replaced all user-facing `"9Vibe"` copy across `MenuContent`, `DashboardWindowView`, `PermissionGuide`, `MacAccountViews`, `Sheets`, `SidebarView`, `WorkbenchModel`, `WorkbenchView`, `WorkbenchWindow`, `HostModel`, `MacNotifications`, `NineVibeApp`, and `mac/App/Resources/Localizable.xcstrings` with `TAO`.
  - Upgraded `WorkbenchView.WelcomeView` with the `TaoVertical` brand lockup + `"欢迎使用 TAO 工作台"` + `"连接本机，准备开掏！"`, and updated the Workbench composer placeholder in `zh-Hans` to `"发条指令，开掏！(@ 文件 · # 技能 · / 命令)"`.
  - Documented the pre-launch domain cutover checklist in `docs/tao-domain-migration.md` (keeping `9vibe.cc` untouched until the new TAO domain is acquired).
- **Verified**:
  - `xcodebuild -project mac/App/9VibeMac.xcodeproj -scheme NineVibeMac -configuration Debug -destination 'platform=macOS' -allowProvisioningUpdates -skipPackagePluginValidation build`: **`** BUILD SUCCEEDED **`**.
- **NOT verified**: Relaunching the live running macOS app to inspect menu bar / Dock / Workbench UI in person (left the user's running macOS app & host untouched).


## 2026-12-02 — Complete Desktop & Menu Bar TAO Logo Polish, Signed Release Rebuild & Clean Host Restart

- **What changed**:
  - **Top macOS Menu Bar (`mac/App/Sources/NineVibeApp.swift`)**: Switched the active running `MenuBarExtra` icon to `TaoMenuBarActive` (`tao-active-dark-menubar.png/@2x` & `tao-active-light-menubar.png/@2x` with `.renderingMode(.original)` so macOS automatically matches dark/light menu bar wallpaper luminosity while displaying the white/obsidian stepped arch + TAO violet cube), keeping `TaoMenuBarTemplate` (`.renderingMode(.template).opacity(0.45)`) for stopped/starting states.
  - **Optical sizing & seamless UI logo integration (`SidebarView.swift`, `MenuContent.swift`, `DashboardWindowView.swift`, `WorkbenchView.swift`, `MacAccountViews.swift`, `Sheets.swift`)**:
    - Scaled `TaoHorizontal` in `SidebarView.sidebarTopHeader` to `height: 24` with `74pt` traffic-light clearance so the mark and `T A O` wordmark sit cleanly beside the traffic lights without crowding.
    - Upgraded `MenuContent.header` to a `32×32` squircle holding `24×24` `TaoMark` + `height: 16` `TaoWordmark`.
    - Added a `TaoHorizontal` (`height: 24`) brand header to `DashboardWindowView.sidebar`, wrapped the footer `TaoMark` (`21×21`) in a matching `28×28` squircle, replaced generic `desktopcomputer` in `hostTelemetryCard` (`28×28` `TaoMark` in a `40×40` monochrome squircle) and stopped-host empty card (`68×68` `TaoVertical`).
    - Upgraded `WorkbenchView` empty center canvas (`"Pick a session"`) to display `78×78` `TaoVertical` and bumped `WelcomeView` `TaoVertical` to `92×92`.
    - Upgraded `MacAuthSheet` (`TaoHorizontal` `height: 28`), added `TaoHorizontal` (`height: 20`) to `MacAccountPane.leftNavRail`, replaced generic `person.crop.circle` in `MacAccountPane.signedOutPane` with `34×34` `TaoMark`, and added a `30×30` `TaoMark` squircle header to `AddComputerSheet`.
  - **App Menu & About Name (`mac/App/project.yml`, `mac/App/Info.plist`, `mac/App/9VibeMac.xcodeproj`)**: Added `CFBundleName: TAO` alongside `CFBundleDisplayName: TAO` (keeping `PRODUCT_NAME: 9Vibe` & `cc.9vibe.mac` intact to preserve macOS TCC grants) and regenerated `9VibeMac.xcodeproj` via XcodeGen `2.46.0`.
- **Verified**:
  - `(cd mac/MacCore && swift test)`: **50/50 passed**; `(cd mac/WorkbenchCore && swift test)`: **43/43 passed**.
  - Signed Release build (`xcodebuild -project mac/App/9VibeMac.xcodeproj -scheme NineVibeMac -configuration Release -destination 'platform=macOS,arch=arm64' -allowProvisioningUpdates -allowProvisioningDeviceRegistration ... -skipPackagePluginValidation build`): **`** BUILD SUCCEEDED **`**, **0 `actool` warnings**, `CFBundleDisplayName = TAO`, `CFBundleName = TAO`, `codesign -d --entitlements -` confirmed `com.apple.developer.applesignin = ["Default"]` and zero `get-task-allow`.
  - Re-registered `Release/9Vibe.app` with LaunchServices (`lsregister -f`), cleanly restarted the host and relaunched `Release/9Vibe.app --workbench` with `TMPDIR=/tmp/` (`PID 51466 -> 51530 -> 51557 -> 51589`, `http://127.0.0.1:2308/api/health` -> `{"status":"ok"}`, `ptyDaemon` `PID 13770` & all 9 live sessions + upstream `9remote` `PID 41794` preserved untouched).
  - Visually verified live desktop screenshots (`mac-menubar-2.png`, `mac-workbench.png`, `mac-workbench-connected.png`): crisp white + purple `TaoMenuBarActive` icon in the dark-wallpaper macOS menu bar, clean `TaoHorizontal` sidebar header, and `TaoVertical` empty center canvas.
- **NOT verified**: Visual inspection in macOS Dark System Appearance across Dashboard, Menu Bar popover, and Account modal (live verification was captured in Light System Appearance with dark-wallpaper menu bar).

## 2026-12-02 — Blank CLI Session Fix, `TAO.app` Bundle Rename, Desktop-First Launch & Full-Window Login / Auth-Gate / Post-Login QR Pairing Flow

- **What changed**:
  - **Fix blank CLI (`Terminal`) sessions when GUI (`Conversation`) shows full transcripts (`host/features/terminal/sessionMode.js`, `host/test/conversationModes.test.mjs`, `mac/App/Sources/Workbench/WorkbenchModel.swift`, `WorkbenchView.swift`)**:
    - Root cause diagnosed live on `~/.9vibe/pty-daemon.sock`: agent sessions with `agent = "claude" | "codex" | "antigravity"` (not `-ui`) and a valid `conversationId` had bare `zsh` in their PTY while GUI read full disk transcripts via `getSessionTranscript`.
    - Updated `setSessionMode(sessionId, "terminal")` so any catalog agent whose PTY foreground process is a bare shell (`!fg || isShellProcess(fg)`) invokes `leaveUi` to launch its resume CLI command (`claude --resume ...`, `codex resume ...`, `agy --conversation ...`) in place (guarded by a 3.5s `transitioningToTerminalUntil` cooldown), while leaving an already-running CLI TUI untouched.
    - Added `WorkbenchModel.ensureTerminalAgentReady(for:)` and wired it into `centerModeChanged(to: .terminal)`, `selectionChanged(from:)` when in `.terminal` mode, and `TerminalPaneView.onAppear`.
  - **Rename Mac app bundle & menu-bar title to `TAO` (`mac/App/project.yml`, `mac/App/Resources/en.lproj/InfoPlist.strings`, `mac/App/Resources/zh-Hans.lproj/InfoPlist.strings`, `WorkbenchWindow.swift`, `LaunchAgentSupervisor.swift`, `LaunchAgentSupervisorTests.swift`)**:
    - Switched `PRODUCT_NAME: TAO` (`TAO.app` / `Contents/MacOS/TAO`), set `LSHasLocalizedDisplayName: true` with `InfoPlist.strings` (`CFBundleDisplayName = "TAO"; CFBundleName = "TAO";`), updated app menu title to `"TAO"`, and kept `PRODUCT_BUNDLE_IDENTIFIER: cc.9vibe.mac` so Keychain, UserDefaults, `ninevibe://` callbacks, and TCC grants survive.
    - Updated `LaunchAgentSupervisor` to dynamically derive `pgrep -f '/<BundleName>.app/Contents/MacOS/<AppName>'` from `appBundlePath` and pass `--args --background` to `/usr/bin/open -g`.
  - **Desktop-first launch (`mac/App/project.yml`, `NineVibeApp.swift`, `WorkbenchWindow.swift`)**:
    - Set `LSUIElement: false` and changed `AppDelegate.applicationDidFinishLaunching` so clicking/opening `TAO.app` opens `WorkbenchWindow.show()` directly (keeping `.regular` activation policy on window close so Dock/icon clicks reopen Workbench), while `--background` launches (from LaunchAgent watchdog) stay `.accessory` menu-bar-only.
  - **Unified Full-Window Login (shared iOS WebGL `LoginHero.html`), Skip Browsing, Feature Auth-Gating & Post-Login QR Pairing (`MacLoginHeroView.swift`, `MacWelcomeAuthView.swift`, `MacPostLoginPairingView.swift`, `WorkbenchModel.swift`, `WorkbenchView.swift`, `SidebarView.swift`, `ConversationView.swift`, `MenuContent.swift`, `MacAccountViews.swift`, `HostModel.swift`, `Localizable.xcstrings`)**:
    - Bundled `ios/App/Sources/Resources/LoginHero.html` (`566K`) into `TAO.app` and built `MacLoginHeroView` (`WKWebView` with pointer passthrough, transparent background, RGB canvas sync) + `MacWelcomeAuthView` matching iOS (`Skip` in `.initialLanding`, contextual reason badge + `Continue Browsing` in `.authGate`, monochrome Google/Apple/GitHub capsule pills, inline Email -> 6-digit `MacSegmentedOTPField`, browser-waiting banner).
    - Wired `WorkbenchModel` auth-gating (`requireSignIn(reason:then:)`) across New Agent, Command Palette, Inspector/Remote Desktop, Add Computer, Connect This Mac, New Workspace Folder, Resume History, Conversation send, and Menu Bar/Dashboard QR generation & Remote Access/Desktop toggles.
    - Wired `AuthManager.onAccountChange` so completing sign-in transitions directly to `MacPostLoginPairingView` (step strip `登录账号 ✓ ▪▪▪ 扫码配对`, automatic host start + `host.newCode()` live QR code + inline approval card + `"Pair later, open Workbench"` escape). Fixed an initial-poll race by committing `approved` and `state` atomically in `HostModel.refreshHostData()` and snapshotting `baselineApprovedIDs` only after `host.isRunning && host.state != nil`.
    - Added 43 Simplified Chinese (`zh-Hans`) entries to `mac/App/Resources/Localizable.xcstrings` and regenerated `9vibe/MODIFICATIONS.md`.
- **Verified**:
  - `node shared/tools/run-tests.mjs . host --files conversationModes.test.mjs,sessionStability.test.mjs,aiSocket.test.mjs,macHostApi.test.mjs`: **4/4 files passed** (including 3 new assertions in `conversationModes.test.mjs` for bare-`zsh` relaunch, cooldown dedup, and running-TUI preservation); `npx eslint host/features/terminal/sessionMode.js host/test/conversationModes.test.mjs`: **0 errors**.
  - `(cd mac/MacCore && swift test)`: **50/50 passed** (including updated `LaunchAgentSupervisor` tests); `(cd mac/WorkbenchCore && swift test)`: **43/43 passed**.
  - Signed Release build of `TAO.app`: **`** BUILD SUCCEEDED **`**; verified `TAO.app/Contents/MacOS/TAO`, `LoginHero.html` (`566K`), `en.lproj` & `zh-Hans.lproj` `InfoPlist.strings`, `CFBundleName = TAO`, `CFBundleDisplayName = TAO`, `LSUIElement = false`, `com.apple.developer.applesignin = ["Default"]`.
  - Cleanly removed stale `Debug/9Vibe.app`, restarted host into `Release/TAO.app` with `TMPDIR=/tmp/` (`http://127.0.0.1:2308/api/health` -> `{"status":"ok"}`, `ptyDaemon` `PID 13770` & upstream `9remote` `PID 41794` untouched), verified watchdog plist updated automatically to `TAO.app --args --background`, and verified `System Events` reports `TAO, TAO, cc.9vibe.mac`.
  - Visually verified via live screenshots:
    - Top menu bar displays ` TAO   显示   窗口   帮助` (`mac-tao-menubar-left.png`).
    - Zero-argument launch opens the Desktop window directly to `MacWelcomeAuthView` with live WebGL `LoginHero.html` pixel-art animation, centered `TAO` logo, `"跳过"` button, and monochrome OAuth/Email pills (`mac-tao-welcome-login.png`, `mac-tao-normal-launch.png`).
    - `MacPostLoginPairingView` (`--show-pairing`) renders the step strip, live generated QR code (`SBBBX8XIV4`), countdown, Copy/Refresh pills, and `"稍后配对，先进入工作台"` cleanly (`mac-tao-postlogin-pairing-final.png`).
- **NOT verified**: Interactive OAuth/OTP end-to-end login + physical-iPhone QR scan on Mac (only `--show-pairing` and signed-out default landing were screenshot-verified because this dev Mac had no signed-in TAO session and agent shell lacks TCC Accessibility permission for synthetic cross-app clicks), Dark appearance screenshots of `MacWelcomeAuthView`/`MacPostLoginPairingView`, and clicking a live bare-`zsh` agent session into CLI inside the Mac UI (host logic verified via unit tests and live `sessionMode.js` deployment).


## 2026-12-02 — Complete GUI Transcript Hydration & TUI Historical Conversation Display (Host + VibeTransport + Mac)

- **What changed**:
  - **GUI Conversation Completeness (`host/features/ai/claudeTranscript.js`, `host/features/ai/transcript.js`, `host/features/ai/constants.js`, `host/features/ai/adapters/antigravityAdapter.js`, `host/features/terminal/handlers/SessionHandler.js`, `ios/VibeTransport/Sources/VibeTransport/TerminalSession.swift`, `mac/WorkbenchCore/Sources/WorkbenchCore/ConversationModel.swift`, `ComputerSession.swift`)**:
    - **Claude (`claudeTranscript.js`)**: Fixed `textOf()` to join all non-injected `text` blocks instead of `.find()` and preserve image-only turns (`[Image]`). Fixed `liveTurns()` to follow `logicalParentUuid` across compaction boundaries and heal stale trailing `last-prompt.leafUuid` pointers when `lastPrompt` matches a descendant turn (restoring the previously dropped final 3 turns / 9 assistant replies / 9 tool calls on live session `4c0adc50`, while preserving genuine rewinds).
    - **Codex (`transcript.js`)**: Extracted reasoning (`thinking`) from `response_item:reasoning` (`content` `reasoning_text` + `summary`) and `event_msg:item_completed` `Reasoning` (`raw_content` + `summary_text`) with `id`-based deduplication (restoring 14/14 and 12/12 reasoning blocks on live Codex sessions `01a216ee` / `01a216f9`), added `web_search_call` mapping, and preserved ISO timestamps.
    - **Antigravity (`transcript.js`, `antigravityAdapter.js`)**: Disambiguated parallel same-name `tool_calls` IDs (`${name}-${step_index}-${idx}`) so multi-tool turns no longer collapse in clients, preserved terminal non-retry `ERROR_MESSAGE` records and `created_at` timestamps, and passed `{ full: true }` in `_readHiddenTools()`.
    - **Transcript Pagination & Parallel Tool Matching (`SessionHandler.js`, `constants.js`, `TerminalSession.swift`, `ConversationModel.swift`, `ComputerSession.swift`)**: Fixed `buildTranscriptItems()` to match `tool_result` by `callId` (`Map`) instead of only `rawItems.last` (fixing 790/792 parallel tools on `863d898b`), included `diff`, `error`, and child tool events, raised caps (`TRANSCRIPT_DEFAULT_ITEMS=600`, `TRANSCRIPT_MAX_BYTES=1MB`, `TRANSCRIPT_EXTENDED_MAX_BYTES=4MB`, `AI_MAX_EVENTS=20000`, `AI_HISTORY_MAX_BYTES=256KB`), and added `beforeIndex` / `startIndex` (`hasExplicitStartIndex`) cursor pagination so `ConversationModel` pages all the way to Turn 1 without losing already-loaded older pages during background refreshes, plus 3-chunk auto-pull on Structured AI attach and `diff` rendering.
  - **TUI Historical Conversation Display & Auto-Resume (modeled on `reference/t3code` `terminal/Manager.ts`: `host/features/terminal/terminalReplaySanitizer.js`, `terminalHistoryRenderer.js`, `sessionMode.js`, `terminalSocket.js`, `handlers/SessionHandler.js`, `handlers/InputHandler.js`, `ios/VibeTransport/Sources/VibeTransport/TerminalReplaySanitizer.swift`, `mac/App/Sources/Workbench/TerminalPaneView.swift`)**:
    - Added T3-Code-inspired replay sanitizers on both Host and `VibeTransport` (`CSI 3 J`, `DSR`/`CPR`/`DA`/`DECRQM`/`XTVERSION`/Kitty `?u`, `DCS DECRQSS/XTGETTCAP`, `OSC 10/11/12` & `OSC 4` queries, unterminated DEC 2026 `?2026h` closure).
    - Added `renderTranscriptForTerminal` + `ptyBufferHasConversationHistory` so `joinSession` (and the oldest `requestHistory` chunk when `remaining === 0`) prepends a clean, bounded ANSI-formatted conversation history preamble (marked `replay: true, modeRestore: true` so daemon `have` byte offsets stay exact) whenever the live PTY buffer lacks historical turns (bare shell, freshly resumed `agy`/`claude`/`codex`, or respawned daemon).
    - Added `ensureTerminalAgentRunning` (called from `joinSession` regardless of `externalAt <= createdAt`, as well as `setSessionMode("terminal")`) and appended `--no-alt-screen` to interactive `codex` resume commands so Codex runs in inline mode with full native scrollback.
    - Upgraded Mac `TerminalPaneView` to use `TerminalReplaySanitizer.sanitize(_:)` and automatically fetch full earlier PTY scrollback via `requestOlderHistory(loadAll: true)` whenever `total > replaySize`.
  - **Test Isolation Hardening (`host/test/sessionStability.test.mjs`, `host/test/tuiAndTranscriptHydration.test.mjs`, `ios/VibeTransport/Tests/VibeTransportTests/TerminalReplaySanitizerTests.swift`)**:
    - Sandboxed `sessionStability.test.mjs` with an isolated temp `VIBE9_HOME` before dynamic imports so direct test runs can never touch `~/.9vibe/state/sessions.json`.
    - Added 9 new host tests (including `setupSessionHandlers` E2E) and 3 new `VibeTransport` tests covering every fix.
- **Verified**:
  - Host tests: `tuiAndTranscriptHydration.test.mjs` (**9/9**), `recoverTranscript.test.mjs` (**ok**), `antigravityTranscript.test.mjs` (**7/7**), `claudeRewind.test.mjs` (**11/11**), `conversationModes.test.mjs` (**ok**), `sessionStability.test.mjs` (**4/4**, verified live `~/.9vibe/state/sessions.json` untouched), `claudeTranscriptCache.test.mjs` (**9/9**), `codexItems.test.mjs` (**11/11**).
  - Live data check against all 9 real on-disk sessions confirmed `4c0adc50` restored `84` user / `128` assistant / `79` tool / `10` thinking items, `01a216ee` & `01a216f9` restored `14` & `12` Codex thinking items, and `863d898b` matched `790/792` parallel tools with cursor pagination back to `startIndex = 0`.
  - Swift packages: `VibeTransportTests` (**397/397**, 0 failures), `WorkbenchCoreTests` (**43/43**, 0 failures), `MacCoreTests` (**50/50**, 0 failures).
  - Signed Release `TAO.app` build succeeded (`** BUILD SUCCEEDED **`), cleanly restarted `TAO.app` (`PID 70126`) + live host (`PID 70205`, `http://127.0.0.1:2308/api/health` -> `{"status":"ok"}`, `ptyDaemon` `PID 13770` & all 9 live sessions + upstream `9remote` `PID 41794` preserved).
  - Regenerated `9vibe/MODIFICATIONS.md`.
- **NOT verified**: Interactive GUI/TUI click-through inside the signed-in Mac `TAO.app` Workbench window (running `TAO.app` is currently on the signed-out Welcome screen and `osascript` lacks Accessibility permission to click past Skip automatically).


## 2026-12-02 — Mac Login Hero Desktop Proportions & Skip Post-Login Pairing When Already Paired

- **What changed**:
  - **Responsive Desktop Login Hero Scaling (`ios/App/Hero/src/{config.js,main.js,pixelScenes.js,scene.js}`, rebuilt `ios/App/Sources/Resources/LoginHero.html`, `mac/App/Sources/Workbench/MacLoginHeroView.swift`)**:
    - Passed `"platform":"mac"` from `MacLoginHeroView.HeroState.configJSON` into the shared `LoginHero.html` WebGL scene.
    - Added a responsive desktop layout branch in `scene.js` (activating on `platform === "mac"` with `width >= 540, stageH >= 300`, or wide viewports `width >= 680, stageH >= 320`, while keeping iOS phone layouts 100% pixel-identical): upgrades the logical pixel grid `cell` from `3` to `4` on larger windows, scales up the pixel-art viewfinder (`180×84` -> up to `~328×152`), typewriter typography card (`370×122` -> up to `~622×205`), 8-agent pixel keycaps (`36px` -> up to `56px`, dock width `~567px`), bus traces, progress pips, and Bayer aura/dot-matrix field proportionally with a vertical fit-guard so nothing clips at any Mac window size.
    - Upgraded `createTypewriterCard()` (`pixelScenes.js`) to 2× HiDPI (`1480×488` backing canvas) so large desktop Retina headlines stay razor-sharp.
    - Kept `MacWelcomeAuthView`'s bottom sign-in pill column width (`frame(maxWidth: 368)`, height `44`) completely unchanged.
  - **Skip Post-Login QR Pairing When a Phone/External Device Is Already Paired (`mac/MacCore/Sources/MacCore/{HostAPI.swift,PostLoginPairingPolicy.swift}`, `mac/MacCore/Tests/MacCoreTests/PostLoginPairingPolicyTests.swift`, `mac/App/Sources/Workbench/{WorkbenchModel.swift,MacPostLoginPairingView.swift}`)**:
    - Added `PostLoginPairingPolicy` in `MacCore` to determine whether this Mac already has an approved external/mobile client (excluding this Mac's own `deviceId`, reserved `local-ui`, and orphaned local-workbench self-entries), consulting live `HostModel.shared.approved` once polled and falling back instantaneously to `~/.9vibe/config/approvedDevices.json` (honoring `VIBE9_HOME`) if sign-in completes before the host's first status poll.
    - Updated `WorkbenchModel.completePostAuthTransition()` to enter the Workbench directly (and execute any queued `pendingPostAuthAction`) when `hasPairedExternalDevice` is `true`, only showing `MacPostLoginPairingView` when no external device has paired yet; also added an async live `/api/device/approved` + `MacPostLoginPairingView.captureBaselineIfReady()` guard (preserving explicit `--show-pairing` preview mode).
- **Verified**:
  - Rebuilt `ios/App/Sources/Resources/LoginHero.html` (`567 KB`) via `node ios/App/Hero/build.mjs`.
  - `(cd mac/MacCore && swift test)`: **57/57 passed** (55 XCTest incl. 7 new `PostLoginPairingPolicyTests` + 2 Swift Testing, 0 failures).
  - `(cd mac/WorkbenchCore && swift test)`: **43/43 passed** (0 failures).
  - Signed Release `TAO.app` build (`xcodebuild -project mac/App/9VibeMac.xcodeproj -scheme NineVibeMac -configuration Release -skipPackagePluginValidation build`): **`** BUILD SUCCEEDED **`**.
  - Visually verified live `TAO.app` welcome screen screenshots (`mac-tao-welcome-scaled-v1.png`, `mac-tao-welcome-scaled-v2.png`, `mac-tao-welcome-scaled-hold1.png`): enlarged pixel viewfinder, crisp 2× Retina typewriter headline, 56px 8-agent keycap dock, balanced upper-canvas dot matrix/aura, and unchanged `368px` sign-in pills.
  - Restarted live `Release/TAO.app` cleanly without `--show-welcome` (`PID 6852`, `http://127.0.0.1:2308/api/health` -> `{"status":"ok"}`, `ptyDaemon` `PID 13770` & upstream `9remote` `PID 41794` preserved untouched).
- **NOT verified**: Live interactive OAuth/OTP sign-in transition inside the running Mac GUI (verified via `PostLoginPairingPolicyTests` and code-path audit; live end-to-end login requires human browser/Apple auth), Dark appearance screenshot of the scaled Mac login screen, and iOS Simulator visual spot-check of the rebuilt `LoginHero.html` (mobile `< 600px` layout path unchanged).


## 2026-12-02 — TAO Cloud Connect (Host + MacCore + Mac App, 1st-Phone-QR Gate)

- **What changed**:
  - **Host Cloud Connect (`host/lib/cloudConnect.js`, `host/api/cloud.js`, `host/index.js`, `host/cli/tunnel/relayClient.js`, `host/transport/server.js`, `host/lib/deviceAuth.js`, `host/test/cloudConnect.test.mjs`)**:
    - Persists host cloud-link config in `~/.9vibe/config/cloudLink.json` (`userId`, `issuer`, `relayMintPublicKey`, `requireDeviceApproval: false`) and trusted cloud device thumbprints in `~/.9vibe/config/cloudDevices.json`.
    - Mounted localhost-only `GET/POST/DELETE /api/cloud/link` + `POST /api/cloud/device-approval`, and Relay-JWT-authenticated `POST /api/cloud/mint`.
    - Updated `relayClient.js` to bridge `{ t: "cloudMint", reqId, proof }` frames from `/relay/host` to local `POST /api/cloud/mint` and reply `{ t: "cloudMintResult" }`.
    - Updated `transport/server.js` to redeem single-use Ed25519 PoP `cloudBootstrap` on Socket.IO connect, auto-approve & trust thumbprint when `requireDeviceApproval == false` (default, matching T3 Code), and deliver permanent `TAIL` directly via `device:keyIssued` (never touching the cloud). Updated `deviceAuth.admissionGate` so a verified `provenSocket` is not blocked by a stale RAM `TAIL_VERDICT.rejected`.
  - **MacCore & Mac App (`mac/MacCore/Sources/MacCore/HostAPI.swift`, `APITests.swift`, `mac/App/Sources/HostModel.swift`, `mac/App/Sources/Workbench/{WorkbenchModel,MacAccountViews}.swift`, `Localizable.xcstrings`)**:
    - Added `HostAPI` Cloud Connect endpoints (`cloudLinkStatus`, `setCloudLink`, `clearCloudLink`, `setRequireCloudDeviceApproval`).
    - Upgraded `WorkbenchModel.syncThisMacHostWithAccount()` to configure `cloudLink.json` and submit host-signed `hostProof` + `hasPairedPhone` whenever signing in, when the host becomes healthy (`onHostBecameHealthy`), or when approved devices change (`onHostApprovedDevicesChanged`), and clear `cloudLink.json` on sign-out or unlink.
    - Updated `MacAccountViews.computersTab` with online/offline + auto-connect status pills and optional `"Require approval on this Mac for new account devices"` toggle (`zh-Hans` localized).
- **Verified**:
  - `node shared/tools/run-tests.mjs . host --files cloudConnect.test.mjs,relayClient.test.mjs,admissionGate.test.mjs,sessionStability.test.mjs`: **4/4 files passed** (incl. real Backend <-> RelayClient <-> Host `/api/cloud/mint` + PoP redemption E2E).
  - `(cd mac/MacCore && swift test)`: **58/58 passed**; `(cd mac/WorkbenchCore && swift test)`: **all passed**.
  - Signed Release `TAO.app` build (`xcodebuild -project mac/App/9VibeMac.xcodeproj -scheme NineVibeMac -configuration Release -skipPackagePluginValidation build`): **`** BUILD SUCCEEDED **`**.
  - Safely restarted live `Release/TAO.app` (`PID 18680`) + `host/index.js` (`PID 18758`, `TMPDIR=/tmp/`, preserving `ptyDaemon` `PID 13770` & upstream `9remote` `PID 41794`), verified `GET /api/health` (`ok`) and `GET /api/cloud/link` (`{"ok":true,"linked":false,"apiKeyHead":"sk-23ef335f-n6jw44a9","hasPairedPhone":true,"cloudLink":null}`).
  - Regenerated `9vibe/MODIFICATIONS.md`.
- **NOT verified**: Live interactive click-through signing into a TAO account on `TAO.app` and toggling `requireDeviceApproval` inside the Mac GUI.


## 2026-12-02 — 7-Item Polish & Bugfix Pass (Settings/Avatar Dedup, T3 Fade & Borderless Footer, Geometric Loader, Title Copy/Blur & Missing GUI History `(B` Fix)

- **What changed**:
  - **Missing GUI History (`(B` bug) (`host/features/terminal/sessionMode.js`, `host/features/terminal/agentHistory.js`, `host/features/terminal/handlers/SessionHandler.js`, `host/test/tuiAndTranscriptHydration.test.mjs`)**:
    - Fixed `resolveSessionConversation` to populate `title`, `isGenericName`, `conversationId`, and `workspacePath` across all `sessions` (matching `liveHistoryRows` and checking both `cwd` & `workspacePath` up to 80 rows), persisting newly discovered `conversationId` via `saveSessionMetadata(sessions)` in `SessionHandler.js` and stripping trailing `…` / `...` in `titlesMatch`.
    - Fixed `stripTerminalAnsi` to strip ECMA-48 nF charset/mode sequences (`\x1b[ -/]+[0-~]`, e.g. `ESC ( B` / `ESC ) 0`) so raw `(B` never appears as a fallback chat bubble.
  - **Filled Geometric Morphing Loader (`mac/App/Sources/Workbench/WorkbenchTheme.swift` + 15 Mac views)**:
    - Added GPU-composited `TaoGeometricLoader` (two solid filled rounded-square plates continuously rotating while morphing smoothly between a rounded square and an 8-point chamfered diamond-star) and replaced all 37 indeterminate circular `ProgressView()` spinners across `mac/App/Sources/` (preserving determinate file-transfer `ProgressView(value:total:)`).
  - **Bottom-Left Settings vs. Avatar Dedup (`mac/App/Sources/DashboardWindowView.swift`)**:
    - Removed the duplicate `.account` tab from `DashboardSection` / `DashboardWindowView` so bottom-left Avatar exclusively opens Account (`MacAccountSheet`) and bottom-left Settings gear exclusively opens Host Dashboard & Settings (`Overview`, `Devices`, `Sessions & Agents`, `Usage`, `Logs & Settings`).
  - **T3 Code Borderless Scroll-Fade Header & Seamless Sidebar Footer (`mac/App/Sources/Workbench/{WorkbenchTheme,WorkbenchView,ConversationView,SidebarView}.swift`)**:
    - Removed hard horizontal `Divider()` lines beneath `centerTopBar`, `subHeader`, `searchField`, and above `SidebarView.footer`; added `TopbarScrollFadeOverlay` (matching T3 Code's 7-stop 24pt `topbar-scroll-fade`) over the conversation timeline and `SidebarScrollEdgeFade` top/bottom masks over the sidebar list so the bottom-left footer integrates seamlessly into the sidebar surface.
  - **Session Title `⌘C`/`Ctrl+C` Copy & Outside-Click Edit Exit (`mac/App/Sources/Workbench/WorkbenchView.swift`, `Localizable.xcstrings`)**:
    - Replaced SwiftUI `TextField` inside `SessionTitleInlineEditor` with AppKit-backed `SessionTitleTextField` (auto-selects all text on enter, directly handles `⌘C`, `Ctrl+C`, `⌘X`/`Ctrl+X`, `⌘V`/`Ctrl+V`, `⌘A`, `⌘Z`, `Enter`, and `Escape` via a scoped local key monitor independent of `MenuBarExtra` main-menu swaps, and exits edit mode immediately on any outside mouse click or window resign), plus right-click `"Copy Title"` / `"Rename Session"` context menu in display mode.
  - **Cloud Connect Post-Login Pairing Guard (`mac/App/Sources/Workbench/WorkbenchModel.swift`)**:
    - Updated `completePostAuthTransition()` to also treat `auth.user?.firstMobilePairedAt != nil || auth.hosts.contains(where: \.isAutoConnectEnabled)` as already paired so 2nd Macs never flash `MacPostLoginPairingView`.
- **Verified**:
  - Verified live read-only resolution of `session-1795968592125` (`① 定规格...`) -> `5c7b9af3-2efc-4a1e-bf03-114b1947e5bb` recovering **462 items / 1,791 events** in `107 ms`, and `stripTerminalAnsi("\x1b(B\x1b[0m\x1b)0") === ""`.
  - `node shared/tools/run-tests.mjs . host --files tuiAndTranscriptHydration.test.mjs,cloudConnect.test.mjs,conversationModes.test.mjs,sessionStability.test.mjs`: **4/4 files passed** (including new Test #10 for missing-`conversationId` title recovery & `ESC(B` stripping).
  - `(cd ios/VibeTransport && swift test)`, `(cd mac/MacCore && swift test)`, `(cd mac/WorkbenchCore && swift test)`: **all passed (0 failures)**.
  - Canonical signed Release `TAO.app` build (`NineVibeMac`): **`** BUILD SUCCEEDED **`**; safely restarted live `TAO.app` (`PID 21747`) + `host/index.js` (`PID 21844`, `TMPDIR=/tmp/`, `/api/health` OK, preserving `ptyDaemon` `PID 13770` and upstream `9remote` `PID 41794`).
  - Regenerated `9vibe/MODIFICATIONS.md`.
- **NOT verified**: Interactive mouse click-through inside the running Mac `TAO.app` Workbench window (visual inspection of gradient fades, `TaoGeometricLoader` animation, title `Ctrl+C`/`Cmd+C` copy, outside-click blur, and opening the recovered `① 定规格...` GUI session).


## 2026-12-02 — Seamless Multi-Provider Model Switching, Context Handoff & Real/Stacked Model Logos

- **What changed**:
  - **Host Seamless Cross-Provider Switching & Context Handoff (`host/features/ai/{providerHandoff.js,constants.js,models.js,aiSession.js,aiSocket.js}`, `host/features/terminal/{ptyHelper.js,terminalSocket.js,handlers/SessionHandler.js}`, `host/api/sessions.js`, `host/test/providerSwitch.test.mjs`)**:
    - Modeled on `reference/t3code`'s `ProviderModelPicker` + `ContextHandoffDelivery`: added `~/.9vibe/ai-sessions/handoff-<sessionId>.json` store tracking unified multi-provider transcripts, per-provider native CLI conversation IDs (so switching back resumes natively), pending handoff context, and `agentsUsed` history.
    - Added `ai:allModels` (5-min warm cache, 5.5s bounded per-engine probe, returning only locally configured providers with available models plus the active engine) and `ai:switchProvider` (hot-swapping `AiSession` in place, preparing XML handoff context injected only into `wirePrompt` while keeping clean user messages in UI history, recording `agentsUsed`, and broadcasting `sessionAgentChanged`).
    - Updated `enrichSessionsWithStatuses` in `host/api/sessions.js` to expose accurate `agent` and `agentsUsed` across `statusManager`, `terminalSessions`, `providerHandoff`, and `foregroundProcess` (fixing `claude.exe` / `zsh` misattribution).
  - **Shared Contracts (`ios/VibeTransport/Sources/VibeTransport/{RemoteAI.swift,TerminalSession.swift}`, `mac/MacCore/Sources/MacCore/HostAPI.swift`, `mac/WorkbenchCore/Sources/WorkbenchCore/{AgentCatalog.swift,ComputerSession.swift,ConversationModel.swift}`)**:
    - Added `ProviderCatalog`, `AllModelsCatalog`, `allModels(...)`, `switchProvider(...)`, `agentsUsed` on session summaries/transcripts/`HostSessionItem`, and `AgentKind.resolveAll` (including `.exe` normalization and `omp`/`pi`/`devin`/`hermes` support).
  - **Mac App UI (`mac/App/Sources/DashboardWindowView.swift`, `mac/App/Sources/Workbench/{AgentIconView.swift,SidebarView.swift,ConversationView.swift}`)**:
    - Added `StackedAgentIconsView` rendering real provider/model logos and overlapping ringed stacked badges whenever a session window has used multiple models.
    - Replaced generic SF Symbols (`sparkles` / `</>` / `paperplane.fill`) in Settings -> **"终端与智能体"** (`DashboardWindowView.sessionRow`) and sidebar session rows/cards with `StackedAgentIconsView`.
    - Upgraded `SyncedModelPickerPopover` in `ConversationView.swift` to a cross-provider T3-style picker with `All` + per-provider logo chips, unified search, and seamless `switchProvider` / `switchModel` switching inside any active session window.
- **Verified**:
  - Sandboxed host tests (`node shared/tools/run-tests.mjs . host --files providerSwitch.test.mjs,tuiAndTranscriptHydration.test.mjs,macHostApi.test.mjs,cloudConnect.test.mjs,conversationModes.test.mjs,sessionStability.test.mjs`): **6/6 files passed (2.0s)**.
  - `(cd ios/VibeTransport && swift test)`: **400/400 passed (15 skipped, 0 failures)**.
  - `(cd mac/MacCore && swift test)`: **58/58 passed (0 failures)**; `(cd mac/WorkbenchCore && swift test)`: **43/43 passed (0 failures)**.
  - Canonical signed Release `TAO.app` build (`NineVibeMac`): **`** BUILD SUCCEEDED **`**.
  - Safely restarted live `Release/TAO.app` with `TMPDIR=/tmp/` (preserving `ptyDaemon` `PID 13770` and upstream `9remote` `PID 41794`), verified `GET http://127.0.0.1:2308/api/health` (`ok`) and `GET /api/sessions` returning all 9 live sessions with accurate `agent` + `agentsUsed`.
  - Regenerated `9vibe/MODIFICATIONS.md`.
- **NOT verified**: Interactive click-through inside the running Mac GUI to switch live between two real LLM CLIs (e.g. Claude -> Codex) and visually inspect the live overlapping stacked icons in **"终端与智能体"** and the model picker popover.


## 2026-12-02 — Fix Provider-Switch Blank Timeline, Codex `already has an active writer`, and Phantom `claude` Pollution

- **What changed**:
  - **Host Writer-Lock Teardown & Recovery (`host/features/terminal/sessionMode.js`, `host/features/ai/{aiSession.js,aiManager.js,providerHandoff.js,aiSocket.js}`, `host/test/providerSwitch.test.mjs`)**:
    - Exported `exitPtyForegroundIfRunning(...)` from `sessionMode.js` and invoked it during `ai:switchProvider` (plus `await manager.destroySessionAsync(sessionId)` which awaits `adapter.stop()` and `daemonClient.procStop(sessionId)`) so live PTY TUIs (e.g. `codex resume <id>`) and persistent `codex app-server` processes release their exclusive thread writer lock cleanly before any provider switch.
    - Added active-writer retry + seamless external-lock fallback in `ai:switchProvider`: if a thread remains locked by an external process outside our PTY even after retry, `switchProvider` automatically opens a fresh target thread carrying the full prior `pendingHandoff` context digest instead of failing, and always destroys failed sessions so zero orphan `codex app-server` processes remain.
    - Passed `engine` explicitly through `AiSession` -> `AiManager.broadcastEvent` -> `aiSocket.js` (`onEvent`) and guarded `AiSession._restoreFromDaemonKv()` on `saved.engine === this.engine` so synchronous constructor `init` events never default to `"claude"` or leak a prior engine's `threadId`/`cliSessionId` into another provider.
    - Guarded `ai:switchProvider` with `hasConversationEvents(existing?.history)` before skipping disk transcript recovery, and stopped `prepareProviderSwitch` from archiving empty `provider_switched`-only segments on rapid back-and-forth switches.
  - **Mac Blank-Screen & Scroll-Clamp Fixes (`mac/WorkbenchCore/Sources/WorkbenchCore/ConversationModel.swift`, `mac/App/Sources/Workbench/{ChatCitations.swift,ConversationView.swift}`)**:
    - Added `switchingProvider` guard in `ConversationModel.refresh()` (before & after `await session.transcript(...)`) so an in-flight background transcript poll can never overwrite or blank a freshly switched session.
    - Auto-pulled earlier `aiHistory` chunks (up to 8 × 256 KB) inside `ConversationModel.switchProvider(...)` so switching providers preserves the full visible conversation instead of collapsing to a tiny 32 KB tail, strengthened drawable-item blank-screen protection, and bumped `layoutResetNonce`.
    - Fixed `TimelineScrollObserver.Coordinator.snapClipViewToEnd` (clamping `origin.y` to `0` when `docH <= clipH` instead of returning early) and added `clampScrollBoundsIfNeeded()` wired to `ConversationView`'s `timelineEntries.count` & `layoutResetNonce` changes so macOS `NSScrollView` + `LazyVStack` can never strand the viewport in blank whitespace.
- **Verified**:
  - Sandboxed Host regression suite (`node shared/tools/run-tests.mjs . host --files providerSwitch.test.mjs,tuiAndTranscriptHydration.test.mjs,macHostApi.test.mjs,conversationModes.test.mjs,sessionStability.test.mjs`): **5/5 files passed (4.3s)**, including 3 new tests covering rapid `Codex -> Antigravity -> Codex` zero-claude-pollution, external active-writer lock recovery, and `destroySessionAsync`.
  - `(cd mac/WorkbenchCore && swift test)`: **43/43 passed**; `(cd ios/VibeTransport && swift test)`: **400/400 passed (15 skipped, 0 failures)**.
  - Signed Release `TAO.app` build (`NineVibeMac`): **`** BUILD SUCCEEDED **`**.
  - Repaired prior corrupted `session-1796005844764` metadata (`agentsUsed: ["codex", "antigravity"]`, removed phantom `"claude"`), restarted live `Release/TAO.app` (`TMPDIR=/tmp/`, preserving `ptyDaemon` `PID 13770` and `9remote` `PID 41794`), and verified `/api/health` (`ok`) + `/api/sessions`.
  - Regenerated `9vibe/MODIFICATIONS.md`.
- **NOT verified**: Live interactive click-through in the running Mac `TAO.app` GUI switching `session-1796005844764` back and forth between Codex and Antigravity.


## 2026-12-03 — Zero-Latency Lazy Cross-Provider Switching, Real-Time Provider Availability, Dual-Layer Delta Handoff, Crash Recovery & Multi-Agent Mailbox

- **What changed**:
  - **Real-Time Local Provider Health & Auth Monitor (`host/features/ai/{providerHealth.js,models.js,constants.js,aiSocket.js}`, `host/index.js`)**:
    - Added T3 Code-style `providerHealth.js` with atomic disk cache (`~/.9vibe/state/providerStatusCache.json`), non-blocking async probes (`claude auth status` + settings/env overrides, Codex `app-server` `initialize`+`initialized`+`account/read` supporting custom `model_provider` with `requiresOpenaiAuth: false`, Antigravity `agy models`, OpenCode auth/models, plus generic probes for OMP/Pi/Devin/Hermes), transient-timeout model retention + 30s recheck, debounced `fs.watch` on local auth/config dirs, runtime auth-failure detection (`reportProviderRuntimeAuthFailure`), and live `ai:providersUpdated` broadcasts.
    - Eliminated synchronous `spawnSync` in `models.js` (`listAllOpencodeModelOptions`, `devin`) and fixed OpenCode cold-probe latency (dropped from 38.7s server poll to ~5s parallel total across all 4 installed CLIs, `< 2ms` warm cache).
  - **Zero-Latency Lazy Cross-Provider Switching & Codex/Process Bug Fixes (`host/features/ai/{aiSocket.js,aiSession.js,aiManager.js}`, `host/features/ai/proc/{localProc.js,codexAppServer.js}`, `host/features/ai/adapters/{codexAdapter.js,claudeAdapter.js}`)**:
    - Converted `ai:switchProvider` to T3 Code's lazy model selection (`lazy: true` by default): validates real-time availability immediately (`< 2ms`), updates selection metadata + `agentsUsed`, keeps warm backing processes alive across rapid toggles (`Codex -> Antigravity -> Codex` = 0 spawns, 0 kills, `< 2ms`), and defers actual provider materialization to `ai:prompt`.
    - Fixed Codex `no rollout found for thread id` and `thread/resume timed out after 15000ms`:
      - `mirrorAiConversation` now stores startup `threadId` as `committed: false` so unmaterialized `thread/start` IDs never poison `providerConversations`.
      - `CodexAppServer` now sends the required `initialized` notification after `initialize`, passes `excludeTurns: true` on `thread/resume`, and auto-recovers archived (`thread/unarchive`) and closing (`600ms` retry) threads.
      - `CodexAdapter` + `materializeTargetSession` + `ai:create` detect `isUnresumableThreadError` and resume timeouts, purge dead native IDs (`clearProviderNativeThread`), respawn with `forceFresh: true, cliSessionId: null` (fixing `aiSession.js`'s stale snapshot resurrection), and automatically upgrade handoff to `full_thread_summary`.
      - Fixed `LocalProc.stop()` to close stdin and await child exit (`SIGINT` -> `SIGTERM` -> `SIGKILL`), added `AiManager` session-instance event fencing, and added `ClaudeAdapter` pre-init auth-failure detection.
  - **Dual-Layer `AppThread`/`ProviderThread` Delta Handoff, Crash Recovery & Multi-Agent Mailbox (`host/features/ai/{providerHandoff.js,agentCollab.js}`, `host/api/collab.js`, `host/index.js`)**:
    - Upgraded `providerHandoff.js` to v2 canonical turn ledger (`turns[]`, `providerThreads`, `completionSeq`, `activeDispatch`, `interruptedDispatch`, 2-phase `pending` -> `inline` -> `delivered` handoff delivery, and T3 Code's RestartContinuation loop guard max 3/5m). Returning to a committed native thread injects ONLY delta turns (`delta_since_target_last_seen`); crashes/fallbacks upgrade to `full_thread_summary` with recovery notes.
    - Added durable peer-to-peer mailbox (`agentCollab.js`) with Orca `dispatchId` fencing, Herdr lifecycle roster & monotonic `completionSeq`, auto-drain on `turn_complete`, crash requeue, and localhost-only endpoints (`/api/ai/providers`, `/api/collab/{agents,inbox,turns,send,ack}`).
  - **Shared Transport & Mac UI (`ios/VibeTransport/Sources/VibeTransport/{RemoteAI.swift,Endpoint.swift}`, `mac/WorkbenchCore/Sources/WorkbenchCore/ConversationModel.swift`, `mac/App/Sources/Workbench/ConversationView.swift`)**:
    - Extended `ProviderCatalog` with real-time availability/auth/reason fields, `subscribeProvidersUpdated`, `CreateResult.lazy`, `sendPrompt(engine:model:effort:)`, and `HostError: LocalizedError`.
    - Upgraded `ConversationModel` with `switchGeneration` coalescing, instant local unavailability rejection, zero-flicker `result.lazy` handling (no timeline wipe/pull/scroll reset), complete rollback on error, `attachStructuredAI` switch guard, `ai:providersUpdated` live updates, and `options_changed` handling.
    - Upgraded `SyncedModelPickerPopover` in `ConversationView.swift` to dim unavailable providers with red status dot, T3-style hover tooltips (`"{short}: 不可用。{reason}"`), inline login guidance banner, disabled unavailable model rows & Enter/custom-submit guards, and non-blocking refresh on open.
- **Verified**:
  - Sandboxed host AI suite (`node shared/tools/run-tests.mjs . host --files providerSwitch.test.mjs,codexAppServer.test.mjs,codexAdapterAppServer.test.mjs,codexSharedParity.test.mjs,aiSocket.test.mjs,aiProcess.test.mjs,aiProcessLifecycle.test.mjs,aiDaemonKv.test.mjs,tuiAndTranscriptHydration.test.mjs,macHostApi.test.mjs,sessionStability.test.mjs`): **11/11 files passed (80.0s)**; re-ran `providerSwitch.test.mjs` (**11/11 subtests passed, 3.2s**); `npx eslint` on all 15 modified/created host files: **0 errors**.
  - `(cd ios/VibeTransport && swift test)`: **400 executed, 15 skipped, 0 failures**; `(cd mac/WorkbenchCore && swift test)`: **43/43 passed**; `(cd mac/MacCore && swift test)`: **58/58 passed**.
  - Signed Release `TAO.app` build (`NineVibeMac`): **`** BUILD SUCCEEDED **`**; regenerated `9vibe/MODIFICATIONS.md`.
  - Reloaded live `TAO.app` & host cleanly (preserving `ptyDaemon` `PID 13770` and upstream `9remote` `PID 41794`) and verified live `GET http://127.0.0.1:2308/api/health` (`ok`), `GET /api/ai/providers` (`claude`: unauthenticated with `claude auth login` message; `codex`: ready `Custom provider (sub2api)` 19 models; `antigravity`: ready `Google account` 20 models; `opencode`: unauthenticated), and `GET /api/collab/agents` (`9` sessions).
- **NOT verified**: Interactive click-through inside the running Mac `TAO.app` GUI to hover over the dimmed Claude chip tooltip and dispatch consecutive live turns across Codex -> Antigravity -> Codex.


## 2026-12-03 — Fix Cross-Provider History Loss, Raw PTY Banner Leak & Automatic Model Revert

- **What changed**:
  - **Host History Preservation & PTY/Warm-Session Anti-Revert (`host/features/ai/{providerHandoff.js,models.js,aiSocket.js}`, `host/features/terminal/{statusManager.js,sessionMode.js,terminalSocket.js,ptyHelper.js}`, `host/features/terminal/handlers/SessionHandler.js`, `host/test/providerSwitch.test.mjs`)**:
    - **Immediate archival on lazy switch**: `recordSelectionOnly` + `ai:switchProvider` now archive outgoing conversation turns (from live `AiSession.history` or on-disk transcript) into `handoff-<sessionId>.json` before switching `sessionAgent`, and return numbered unified `events` even when switching a transcript-only session with no spawned `AiSession` yet.
    - **Cross-engine `conversationId` isolation**: Added `findTranscriptOwnerEngine` in `sessionMode.js` and engine-scoped `resolveSessionConversation(..., expectedEngine, fallbackCwd)`, `replayConversation`, and `buildSessionMetadata` (`conversationEngine`) so switching providers can never pair a Codex/Claude UUID with Antigravity (or vice versa).
    - **Zero raw PTY leak in `*-ui` mode (`SessionHandler.js`)**: `getSessionTranscript` now resolves unified/archived/prior-engine transcripts under the newly selected provider and returns `source: "transcript", items: []` for 0-turn `*-ui` sessions — never falling back to raw `source: "pty"` CLI welcome banners.
    - **Anti-revert fencing**: `statusManager.setSessionAgent` & `setConversationId` block all bare PTY process/OSC-title/hook scans (`modeFromAgent !== "ui"`) from hijacking or downgrading any `*-ui` session; `aiSocket.js` fences idle superseded warm `AiSession` events from broadcasting or mirroring into `statusManager`, skips `doorSession(existing)` overwrite on `ai:create` when superseded by a lazy selection, and hydrates `getSessionModelSelection` from `handoff-<sessionId>.json` across host restarts.
  - **Mac `ConversationModel` Anti-Revert & Timeline Guard (`mac/WorkbenchCore/Sources/WorkbenchCore/ConversationModel.swift`, `mac/WorkbenchCore/Tests/WorkbenchCoreTests/WorkbenchCoreTests.swift`)**:
    - Fixed the `"init"` boolean bug (`(!isReplay || !hasExplicitModelSelection || ...)` -> `(!hasExplicitModelSelection || ...)`) and ignored stale live `"init"` events whose `engine` differs from `activeEngineOverride`.
    - Added `userLockedUIMode`, prevented `refresh()` from overwriting chat turns with `source == .pty` scrollback or reverting `transcriptAgent`, and hydrated archived `result.events` on lazy `switchProvider` if the timeline had no chat turns yet.
- **Verified**:
  - `T=$(mktemp -d) && HOME=$T VIBE9_HOME=$T/.9vibe VIBE9_WORKER_URL=http://127.0.0.1:9 node --test host/test/providerSwitch.test.mjs`: **13/13 passed (2.1s)** (including 2 new regression tests for lazy-switch history retention, `*-ui` raw PTY banner blocking, cross-engine UUID isolation, PTY scan / warm-`AiSession` anti-revert, and restart hydration); sandboxed host suite (`11/11 files passed`); `npx eslint` on all 9 modified JS files: **0 errors**.
  - `(cd mac/WorkbenchCore && swift test)`: **56/56 passed** (including `testConversationModelRetainsHistoryAndSelectedModelAcrossProviderSwitchAndStaleEvents`); `(cd mac/MacCore && swift test)`: **all passed**; `(cd ios/VibeTransport && swift test)`: **400 executed, 15 skipped, 0 failures**.
  - Signed Release `TAO.app` build (`NineVibeMac`): **`** BUILD SUCCEEDED **`**.
  - Repaired live contaminated `~/.9vibe/state/{sessions.json,conversationModes.json}` and `~/.9vibe/ai-sessions/*` (re-linking `session-1796005839267` `"项目开发学习"` to its true Claude transcript `3287a856-927b-4830-bc15-a85da2f50795` with 45 archived turns / 51 items under `antigravity-ui` `gemini-4-neon-high`, `session-1796005844764` to `01a216f9-...`, and `session-1796005852585` to `863d898b-...`), relaunched `Release/TAO.app`, and verified `/api/health` (`ok`), `/api/sessions` stability after 5s (zero revert while `fg=agy` runs in background PTY, `ptyDaemon` `PID 13770` and `9remote` `PID 41794` untouched), and `getSessionTranscript` (`51`, `50`, and `1056` clean transcript items).
  - Regenerated `9vibe/MODIFICATIONS.md`.
- **NOT verified**: Live interactive manual model picker click-through inside the running Mac `TAO.app` GUI window.


## 2026-12-03 (T3 Code Parity) — Dynamic Active-Provider & Selected-Model Top Sorting, Strict Per-Session Thread Ownership & Unified Turn-Start Context Handoff

- **What changed**:
  - **Dynamic Active-Provider & Selected-Model Sorting (`ios/VibeTransport/Sources/VibeTransport/RemoteAI.swift`, `mac/App/Sources/Workbench/ConversationView.swift`, `mac/WorkbenchCore/Tests/WorkbenchCoreTests/WorkbenchCoreTests.swift`)**:
    - Added shared `RemoteAI.prioritizeProviders(_:activeEngine:engineOf:isAvailable:)` and `RemoteAI.prioritizeSelectedModel(_:selectedModelID:idOf:)` and wired both into `SyncedModelPickerPopover.providerSections` so both the vendor filter chips and the model sections list automatically place the currently selected provider at index 0 (followed by other available providers, with unavailable providers last) and the selected model at row #1.
  - **Eliminated Cross-Window Transcript Contamination & Foreign-UUID Poisoning (`host/features/terminal/sessionMode.js`, `host/features/ai/{providerHandoff.js,aiSession.js,aiSocket.js}`, `host/features/ai/adapters/antigravityAdapter.js`)**:
    - Blocked heuristic workspace directory scanning (`matchLiveSessions`) in `resolveSessionConversation` whenever a session is in `*-ui` mode, already has a bound `conversationId`/`aiId`, or already has a `providerHandoff` ledger — preventing a newly selected provider from hijacking another session window's conversation in the same workspace.
    - Added `isForeignProviderConversation` cross-engine ownership guards across `providerHandoff.js`, `aiSession.js` (constructor, `_restoreFromDaemonKv`, `init` event, with strict `threadId` for Codex vs `cliSessionId` for non-Codex), and `aiSocket.js` (`ai:create`, `materializeTargetSession`, `ai:switchProvider`, clearing daemon KV `ai:<sessionId>` on cross-provider switch/materialization).
    - Fixed `extractTurnsFromEvents` in `providerHandoff.js` so intermediate `turn_complete` frames no longer split one user turn into empty-user orphan turns; ported T3 Code `handoffBudget.ts#selectHistory` priority selection (24,000-char budget) and T3 Code `ContextHandoffDelivery` failure semantics (`recordTurnStart` never flips `hasCommittedTurns = true` early; `recordTurnComplete(isError: true)` preserves prior commit state and re-arms `pendingHandoff` for immediate retry; `dispatchSessionPrompt` avoids clobbering synchronously completed/failed deliveries).
    - Ported T3 Code `ProviderTurnStartService` via `ensureTurnHandoffPlan(...)` called unconditionally inside `dispatchSessionPrompt` (so cross-provider full or delta handoff is ALWAYS injected even when `ai:create` ran before `ai:prompt`), and added transparent single-retry fresh-conversation recovery in `AntigravityAdapter` when `agy --conversation <id>` exits with `conversation "..." not found`.
    - Updated `ConversationModel.sendPrompt()` (`mac/WorkbenchCore/Sources/WorkbenchCore/ConversationModel.swift`) to dispatch directly to `session.ai.sendPrompt(...)` for UI-locked / switched sessions instead of issuing a redundant pre-prompt `ai:create`.
- **Verified**:
  - `T=$(mktemp -d) && HOME=$T VIBE9_HOME=$T/.9vibe VIBE9_WORKER_URL=http://127.0.0.1:9 node --test host/test/providerSwitch.test.mjs`: **16/16 passed** (including 3 new regression tests: zero cross-window transcript theft, alternating `Claude -> Antigravity -> Codex -> Antigravity` full+delta handoff with `ai:create` pre-spawn & failed-turn re-arming, and `AntigravityAdapter` `conversation not found` transparent auto-recovery).
  - Sandboxed host suite (`node shared/tools/run-tests.mjs . host --files providerSwitch.test.mjs,antigravityAdapter.test.mjs,antigravityTranscript.test.mjs,antigravityParity.test.mjs,conversationId.test.mjs,conversationModes.test.mjs,tuiAndTranscriptHydration.test.mjs,sessionMetadata.test.mjs,aiSocket.test.mjs,aiDaemonKv.test.mjs,codexAppServer.test.mjs,codexAdapterAppServer.test.mjs,codexSharedParity.test.mjs,macHostApi.test.mjs,sessionStability.test.mjs`): **15/15 files passed (76.4s)**; `npx eslint` on all 6 modified JS files: **0 errors**.
  - `(cd ios/VibeTransport && swift test)`, `(cd mac/WorkbenchCore && swift test)` (including new `testModelPickerPrioritizesActiveProviderAndSelectedModel`), and `(cd mac/MacCore && swift test)`: **all passed, 0 failures**.
  - Signed Release `TAO.app` build (`NineVibeMac`): **`** BUILD SUCCEEDED **`**.
  - Stopped `TAO.app` then `host/index.js`, removed poisoned snapshots (`antigravity-session-1796005839267.json`, `codex-session-1796005839267.json`), cleared stale daemon KV (`ai:session-1796005839267`, `ai:session-1796005844764`), rebuilt `handoff-session-1796005839267.json` cleanly from only its true 17-turn Claude transcript (`3287a856-...`) with `full_thread_summary` armed for `antigravity`, cleaned `handoff-session-1796005844764.json`, set explicit `conversationEngine` in `~/.9vibe/state/sessions.json`, cleanly reloaded signed Release `TAO.app` (`PID 73939`) & `host/index.js` (`PID 73958`), and verified `/api/health` (`ok`), `/api/sessions` (all 5 `remotecoding` sessions clean with zero cross-window contamination, `ptyDaemon` `PID 13770` and `9remote` `PID 41794` untouched), and `agent.log` (`mac-5990` admitted, `9 sessions` acked, zero errors).
  - Regenerated `9vibe/MODIFICATIONS.md`.
- **NOT verified**: Live interactive click-through inside the running Mac `TAO.app` GUI window to visually inspect the reordered model picker popover and dispatch real multi-turn prompts alternating Antigravity <-> Codex against live LLM APIs.


## 2026-12-03 (T3 Code 1:1 Model Picker, Favorites & Conversed-Only Stacked Logos)

- **What changed**:
  - **Conversed-Only Stacked Agent Logos (`host/features/ai/{providerHandoff.js,aiSocket.js}`, `mac/WorkbenchCore/Sources/WorkbenchCore/{AgentCatalog.swift,ComputerSession.swift,ConversationModel.swift}`)**:
    - Restricted `agentsUsed` across Host (`recordSelectionOnly`, `recordProviderConversation`, `planProviderHandoffForPrompt`, `getSessionAgentsUsed`, `emitConnectMetadata`, `materializeTargetSession`, `ai:switchProvider`, `dispatchSessionPrompt`, `recordTurnComplete`) and Mac (`ConversationModel`, `ComputerSession`, `AgentKind.resolveAll`) so merely switching providers without sending a message NEVER adds its logo to stacked badges.
    - `dispatchSessionPrompt` now syncs `term.agentsUsed` and broadcasts `sessionAgentChanged` immediately when a real user prompt starts (even when `needsMaterialize === false`), and `recordTurnComplete(isError: true)` rolls back an uncommitted engine's logo if its first-ever attempt fails with no reply. `AgentKind.resolveAll` only falls back to active `agent` / `foregroundProcess` when `agentsUsed` is empty.
  - **Grouped Base Models + Independent Thinking Levels & Host-Synced Favorites (`host/features/ai/{models.js,providerHealth.js,constants.js,aiSession.js,aiSocket.js}`, `host/features/ai/adapters/antigravityAdapter.js`, `ios/VibeTransport/Sources/VibeTransport/RemoteAI.swift`)**:
    - Unified `agy models` parsing into `parseAntigravityModelsOutput` / `groupAntigravityModelOptions` (collapsing 20 flat tier-suffixed Antigravity rows into 8 clean base models like `gemini-4-neon` with `efforts: ["low", "medium", "high", "xhigh"]`, leaving tierless `Orchestrator` rows at `efforts: []`), bumped `providerStatusCache.json` to v2, normalized legacy suffixed preferences (`normalizeAntigravityModelAndEffort`), extended `AntigravityAdapter` to support `xhigh`/`max` and explicit `effort: ""` clearing.
    - Added host-synced `favoriteModels` persisted in `~/.9vibe/state/aiPreferences.json` (`ai:favorites` RPC + `ai:favoritesUpdated` broadcast + `ai:allModels.favoriteModels`) and shared `RemoteAI` helpers (`FavoriteModel`, `setFavoriteModel`, `subscribeFavoritesUpdated`, `prioritizeModelsWithFavorites`, `shortModelName`, `effortColumnTitle`, `effortDisplayLabel`, `normalizeLegacyModelSelection`).
  - **1:1 T3 Code 3-Pane Model Picker on Mac (`mac/App/Sources/Workbench/ConversationView.swift`, `mac/WorkbenchCore/Sources/WorkbenchCore/ConversationModel.swift`)**:
    - Rebuilt `SyncedModelPickerPopover` as T3 Code's exact `552×346 pt` 3-pane docked popover:
      - Pane 1 (`44 pt` left rail, auto-hides while searching): `★` Favorites category tab pinned at top + divider + provider icon tabs with right-edge T3 primary blue indicator pill (`3×20 pt`) and dimmed unavailable provider hover tooltips (`side: .left`). Opens to `★` Favorites automatically when pickable favorites exist.
      - Pane 2 (`315 pt` middle): Search input (`搜索模型...`) with T3 blue focus underline + scrollable model rows (`Provider logo + Name + inline checkmark + ★/☆ star toggle + ⌘1–⌘9 shortcut pills & real keyboard shortcuts`). Favorited models automatically sort at the top of provider tabs and search results.
      - Pane 3 (`192 pt` right): Independent Thinking Level / Reasoning column (`Thinking Level | 4 Neon`, `Low / Medium / High / Extra`, `✓` + `Default` hints). Selecting a model keeps the popover open so model and thinking level can be picked independently in one open.
- **Verified**:
  - `T=$(mktemp -d) && HOME=$T VIBE9_HOME=$T/.9vibe VIBE9_WORKER_URL=http://127.0.0.1:9 node --test host/test/providerSwitch.test.mjs`: **17/17 passed** (including new test verifying conversed-only `agentsUsed`, Antigravity base-model + `xhigh` grouping, and host-synced `ai:favorites` + `ai:favoritesUpdated`).
  - Sandboxed host suite (`node shared/tools/run-tests.mjs . host --files providerSwitch.test.mjs,antigravityAdapter.test.mjs,antigravityTranscript.test.mjs,antigravityParity.test.mjs,conversationId.test.mjs,conversationModes.test.mjs,tuiAndTranscriptHydration.test.mjs,sessionMetadata.test.mjs,aiSocket.test.mjs,aiDaemonKv.test.mjs,codexAppServer.test.mjs,codexAdapterAppServer.test.mjs,codexSharedParity.test.mjs,macHostApi.test.mjs,sessionStability.test.mjs`): **15/15 files passed (76.7s)**; `npx eslint` on all 9 modified JS files: **0 errors**.
  - `(cd ios/VibeTransport && swift test)`, `(cd mac/WorkbenchCore && swift test)` (expanded `testModelPickerPrioritizesActiveProviderAndSelectedModel` covering favorites sorting, short names, effort labels, legacy normalization, and conversed-only `AgentKind.resolveAll`), and `(cd mac/MacCore && swift test)`: **all passed, 0 failures**.
  - Signed Release `TAO.app` build (`NineVibeMac`): **`** BUILD SUCCEEDED **`** (0 warnings in modified files).
  - Stopped `TAO.app` then `host/index.js`, pruned un-conversed providers from live `handoff-*.json` & `sessions.json`, normalized `aiPreferences.json`, cleared v1 `providerStatusCache.json`, cleanly relaunched `Release/TAO.app` (`PID 60714`) & `host/index.js` (`PID 60717`, preserving `ptyDaemon` `PID 13770` & `9remote` `PID 41794`), and verified live `/api/health` (`ok`), `/api/sessions` (conversed-only `agentsUsed`: `["claude","codex"]` on `session-1796005839267`, single conversed logos on the other 3 switched sessions), and `/api/ai/providers` (8 grouped Antigravity base models with independent `efforts`).
  - Regenerated `9vibe/MODIFICATIONS.md`.
- **NOT verified**: Interactive click-through inside the live Mac `TAO.app` GUI window to visually inspect hover states, `⌘1`–`⌘9` keyboard selection, star toggling, and left-side tooltips on the 3-pane popover.

## 2026-12-03 — Open conversations at the latest message

- The Workbench timeline uses a native bottom anchor and explicitly scrolls to the latest row when opening a cached thread, receiving its initial history or sending a prompt. Streaming row insertions follow without stacking scroll animations.
- `xcodebuild build -project mac/App/9VibeMac.xcodeproj -scheme NineVibeMac -configuration Debug -destination 'platform=macOS,arch=arm64' -disableAutomaticPackageResolution -skipPackagePluginValidation` succeeded. `swift test` in `mac/WorkbenchCore` passed all 45 tests. Interactive verification in the running Mac app remains outstanding.

## 2026-12-04 — Appearance settings finished, remote desktop video, the capture program in the bundle

- **Appearance**: `main` did not compile since `e8d4cce`. Settings storage (`MacCore/MacAppearance.swift`), the six themes and their use in `WorkbenchTheme` were there, the panel they open (`DesktopAppearancePanel`) was not. It exists now (`mac/App/Sources/Workbench/DesktopAppearancePanel.swift`): colour mode, a theme for light and one for dark, contrast, glass opacity, chat width, panel animation, terminal font and size, restore defaults. Ranges follow T3 Code's settings.
- The terminal pane now reads the terminal font and size, also while it is open. The stored default size was 14 and unused; it is 12.5 now, which is what the terminal already showed.
- **Remote desktop panel**: draws the hardware video of `shared/protocol.md` 11a-2, with a button for the same readout as on the phone.
- **Bundle**: the Xcode target `desktop-stream` builds `host/native/desktop-stream` into `TAO.app/Contents/Helpers/`, and `HostEnvironment` passes its path to the host as `VIBE9_DESKTOP_STREAM`. A host that TAO.app did not start does not get it.

Verified:
- Release build of `NineVibeMac` into a separate DerivedData folder: `BUILD SUCCEEDED`; `codesign --verify --deep --strict` passes, the helper is signed with the team and hardened runtime.
- `(cd mac/MacCore && swift test)`: 0 failures.
- The appearance panel rendered off screen in light and dark at 720 pt width and looked at.

NOT verified: the new build was not launched, because the user's TAO.app and host were running and were left alone. So: clicking through the appearance panel, a font change in an open terminal, the video panel on screen, and the host finding and starting the bundled program with the app's Screen Recording permission.

## 2026-12-04 — A working folder and branch per task

Roadmap item 2.1; what the host does is in `docs/host-real.md` of the same day.

- **New Agent** has a switch "Work in a separate folder" when the folder is in a git repository and the host can do it, with the branch to start from. The choice is remembered (`newAgentSeparateFolder`); it is off when the folder already is a task's own one. Start waits for the computer's answer when it is not there yet, and reports a lost connection, rather than starting the agent in the project. Closing the sheet while the folder is being made removes the folder again.
- **Sidebar:** rows and cards of a session in a working folder show its branch (without `tao/`); the search finds it. Other sessions show no branch, because they all stand on the project's.
- **Close Session…** on a session with a task folder says what is in the folder and offers "Keep Folder" and "Delete Folder". When the host refuses the deletion, the session goes on.
- **Working Folders…** in a workspace's menu lists all worktrees of the project: start an agent there, or delete the ones made for a task. The person's own worktrees have no delete button.

Files: `Workbench/WorkingFolders.swift` (new), `Sheets.swift`, `SidebarView.swift`, `WorkbenchModel.swift`, `WorkbenchCore/SessionGrouping.swift`. The calls, the types and the text of the question are shared with iOS: `ios/VibeTransport/.../RemoteWorktrees.swift`.

**Verified:** Release build; `WorkbenchCore` 46 tests and `MacCore` 57 pass; `VibeTransport` tests (see `docs/ios-app.md`). **Not verified:** nobody has clicked through the new sheet, the dialogs and the list. It needs a host with this version.

## 2026-12-04 — The running Mac moved to this version

With the owner's consent: `TAO.app` (Release, same signing identity) and the host were stopped, the bundle replaced and started again. The terminal daemon (v75) went on. All 8 sessions are there, and `sessions.json` and the workspace files did not change. The host now has `VIBE9_DESKTOP_STREAM` pointing into the bundle, and the relay is connected.

Start the app with a clean environment (`env -i HOME=… PATH=… TMPDIR="$(getconf DARWIN_USER_TEMP_DIR)" open TAO.app`): `open` hands on the caller's variables, and the host and its terminals would inherit them.

**Found, fixed the same day:** the host that the app starts printed the pairing screen, with the full key and the one-time code, into `~/.9vibe/logs/mac-app-host.log`. `printConnectionInfo` (`host/cli/session/display.js`) now prints it only to a terminal; `host/test/connectionInfoLog.test.mjs`.

**Not verified:** the first capture by the program in the bundle, under the app's Screen Recording permission.

## 2026-12-04 — An empty conversation no longer reloads

`ConversationModel.refresh()` showed the loading screen with every poll of a conversation without messages. Only the first read and the new `retry()` (the Retry button) do that now. `AgentCatalog` has the four current Claude models for a host that sends no list. The same change as on iOS (`docs/ios-app.md`).

**Verified:** `WorkbenchCore` 47 tests pass, Release build into a separate DerivedData folder. **Not verified:** the new build was not started; the running TAO.app is the one before.

## 2026-12-04 — The running Mac moved to the 0.1.50 state, and a new connection key

With the owner's consent: `TAO.app` and the host were replaced and restarted as described above; the terminal daemon went on and all 9 sessions are there. The key was then regenerated (`POST /api/key/regenerate`), because the old one had been in a log, and the app and host were started once more.

**Verified:** the backend answers 404 for the old key and 200 for the new one; the new key is in neither `agent.log` nor `mac-app-host.log`; the relay leg is up; the host reports 13 Claude, 17 Codex and 8 Antigravity models.

**Known:** a new key is a new computer for a phone. The old entry stays in the phone's list until the person deletes it.

**Not verified:** pairing a real phone with the new key, and the remote desktop from this build.

## 2026-12-04 — This Mac is usable as soon as its host answers

The owner's window kept showing "Connecting" to the computer it runs on. Two causes:

1. The window dialled port 2308 before the host it had just started was listening. Such a dial hears nothing, and the only limit was the 180 s meant for waiting for a person (app started 12:57:41, host listening 12:57:46, first word to the host 13:00:44).
2. The connection key had been regenerated that day. The window keeps its own copy, was refused (`mismatch`) and never tried anything else.

Changed:

- **Order.** The window dials this Mac only when `HostModel` sees the host healthy, and then at once (`ComputerSession.hostIsUp`). While the host starts, health is asked every 0.1 s. The app starts the host at once when it opens (there was a 2 s pause meant for a host that keeps dying), and `host/cli/modes/auto.js` starts the server before it registers with the backend. The exit handler is registered together with the server, so a stop during that wait takes the server along.
- **Silence.** A dial without any word ends after 2 s on this Mac and 8 s elsewhere. Waiting for approval keeps its 180 s. The pauses between reconnects now really grow; before, each failure began again at 0.3 s.
- **A regenerated key** is taken over from the host itself (`GET /api/key/local`, guarded like `/api/ui/state`, which already held the key). Only for this Mac, only when the host's public keys are the pinned ones, once per try. The computer keeps its id, so selection and conversations stay.
- **The window is never empty.** The sessions and folders of the last time are shown, dimmed and not clickable, until the connection is there (`SessionListCache`, names and paths only). The session that was open last is opened again. A host that does not run says so, with a Start button.
- **Found in review:** `URLSession.shared` kept the host's answers, with the connection key, in `~/Library/Caches/cc.9vibe.mac/Cache.db`. The loopback API now has a session without a cache, both routes send `no-store`, and the app deletes the old file when it starts.

**Verified:** `WorkbenchCore` 61 tests (2 need a host), `MacCore` 59, `host/test/localKeyRoute.test.mjs`. `LocalHostLiveTests` against a sandboxed real host over the real socket library: stale key to connected including the approval about 0.1 s, known key about 0.01 s, a port nobody listens on given up at once. Whole host suite before the fixes from the review: 129 of 148 files, the failing ones are all on the known-red list. Release build.

**On the running Mac** (updated with the owner's consent, all 9 sessions kept, terminal daemon went on): app opened 14:00:35.1, CLI 14:00:36.3, host listening 14:00:37.5, stale key refused 37.742, renewed key accepted 37.766. So 2.7 s from opening to connected, of which 0.25 s after the host listened; the relay leg came up 3 s later. The old `Cache.db` is gone.

**Not verified:** the window by eye (the owner looks at it), starting without internet, and a stop during the wait for the backend.

## 2026-12-04 — A phone with a direct connection is shown once

A phone that shows the desktop directly has two connections to the host. The menu bar app lists it once (`ActiveConnection.withoutSecondConnections`). The text for the local network question names the phone too, because the host now also answers a phone on the same Wi-Fi.

**Verified:** `MacCore` 60 tests, `WorkbenchCore` 61 tests (2 need a host).

**On the running Mac** (updated with the owner's consent): host healthy about 2.5 s after the app was opened, the 10 sessions are the same, the terminal daemon went on, the relay is connected.

**Not verified:** a phone with a direct connection in the list, and whether macOS asks about the local network.

## 2026-12-05 — The conversation model is shared with the iPhone

`ConversationModel`, `AgentCatalog`, `ActivityFeedModel`, `ConversationRewind`, `ChatCitation` and the detection of `@`, `#` and `/` moved from `mac/WorkbenchCore` to `ios/VibeConversation` (older sections still name the old place). `WorkbenchCore` re-exports the package; `ComputerSession+Conversation.swift` is the connection between the two. What was found and fixed on the way, and what was verified, is in `ios-app.md`, section 2026-12-05 of the same topic.

**Not verified:** the Mac app by hand.

## 2026-12-05 — The capture program gets a new file

The Mac app builds `host/native/desktop-stream` into its bundle. Roadmap 1.6 added `Sources/desktop-stream/Assist.swift` and `Sources/DesktopStreamCore/Assist.swift` (what is under a click, where one types, the windows: `host-real.md`), so `mac/App/9VibeMac.xcodeproj` was regenerated with XcodeGen 2.46.0. **Verified:** the app builds (Release). **Not verified:** the new commands inside the installed app; the running Mac still has the previous app.

## 2026-12-05 — The running Mac moved to the 2.2 + 1.6 state

TAO.app rebuilt from `003ae3a` and restarted (quit, start with a clean environment). Host up after about 3 s, the same 8 sessions, relay leg up past the proxy program. **Not verified:** the Mac's conversation (2.2) by hand, and the capture program's new Accessibility commands on this Mac.

## 2026-12-05 — 2.3 and 2.4: terminal beside the conversation, layout kept, pull requests

Roadmap 2.3 and 2.4.

- **Layout kept across launches** (`WorkbenchCore/WorkbenchLayout.swift`, `UserDefaults` key `workbench.layout.v1`): sidebar shown and width, right panel width, open tabs and the active one, maximized, the two Files panels side by side and their split, the terminal under the conversation and its height. A damaged or older copy falls back field by field; sizes are clamped. The right panel reopens only once sign-in is known, because it is for signed-in use.
- **Terminal under the conversation** (⌘J, or the terminal button in the top bar): a plain shell in the session's folder that belongs to that session (host `createSession {companionOf}`, `shared/protocol.md` 9). It is made on first open, the same one comes back every time, the session lists of the Mac, the iPhone and the menu bar leave it out, and it is closed with its session (and with a deleted task folder, where the delete dialog does not name it). Draggable divider, close button; it stays open when switching sessions, each session with its own shell. With the right panel (Code Diff or Git & Review) that gives conversation, terminal and changes side by side.
- **Pull requests** (Git & Review): Push on a branch that was never pushed (every task folder's branch) now sets its upstream instead of failing. "Create PR" pushes and opens the pull request with the GitHub CLI signed in on that computer (title empty = from the commits; description, target branch, draft); the branch's open pull request shows as "PR #n" and opens in the browser. A computer without `gh`, or with `gh` not signed in, gets a sentence saying what to do. Host side `host/features/fileExplorer/gitPublish.js`, `shared/protocol.md` 10b.

**One review (Opus), findings handled without a second review:** (1) against a host older than companions the drawer made a new terminal each time the list came back: the Mac now keeps a companion it just made until a list has it, and when the host lists it as an ordinary terminal closes it and says the host is too old (`ComputerSession.mergeCompanions`, `CompanionMergeTests` 4); (2) a companion whose session ended without `deleteSession` (shell exit, workspace delete, delete during creation) stayed hidden for ever: `getSessions` now closes such orphans (test with a real PTY exit, mutation-checked); (3) a drawer opened before the computer connected stayed on the error: it asks again once connected; (4) the PR button kept the old branch's pull request after a checkout: it follows the branch; (5) `companionOf` with `replaces` made a session its own companion: refused; (6) a non-web link from the PR status reached the browser button: only http(s) is kept; (7) `gh pr view <branch>` took a branch named `42` for PR 42: `gh pr list --head`; (8) a push could wait on a hidden credential prompt and gh lookups ran on every call while missing: prompts off, lookup at most every 30 s, gh 45 s, client 180 s; (9) a companion adopted after a metadata race lost its field: copied; (10) the `noRemote` text and the signed-out case (gh's own words are shown). Not done: nothing on the host limits a session to one companion (two Macs can each make one), and the layout restore and the signed-out rule in `WorkbenchModel` have no test.

**Verified:** host `gitPublish.test.mjs` 12 and `companionSession.test.mjs` 5 (each mutation-checked: `--title` as two arguments, push without `--set-upstream`, no cascade, no hand-over on replace); `VibeTransport` 465 tests (17 skipped), new `RemoteGitPublishTests` 6 and `CompanionSessionTests` 1; `WorkbenchCore` 63 (3 skipped) with `WorkbenchLayoutTests` 5 and `CompanionMergeTests` 4; the whole host suite 130 of 152 files, the 22 red are the 21 known ones plus `aiSocket` (times out at 90 s, and does the same on `cfb0963`, the commit before this work); `MacCore` 60; Mac app Debug build; iOS app build for the simulator SDK (not run).

**Not verified:** nothing of this by hand in the app; `gh pr create` against real GitHub (the tests stand in a fake `gh`); a host restart with a companion open (its field is written to `sessions.json` and read back by both restore paths, not run); the web client lists companions as ordinary terminals, and so does an iPhone with 0.1.55 or older.

## 2026-12-05 — The running Mac moved to the 2.3 + 2.4 state

TAO.app rebuilt (Release) from the 2.3/2.4 commits and restarted (quit, start with a clean environment). Host up after about 3 s, the same 8 sessions, terminal daemon and the separate 9remote install untouched. **Not verified:** the new terminal drawer, the kept layout and "Create PR" by hand.

## 2026-12-05 — After the owner's test of 2.3/2.4: per-session terminal, real pull request

The owner checked the four points: layout kept and the divider were fine; two problems, and "Create PR" was left to me.

- **The terminal under the conversation stayed open when switching to another session** (same folder or not), and **every switch added an empty line** to the shell. Now each session has its own open/closed state (`WorkbenchModel.terminalOpenSessions`, saved in the layout as `terminalOpenSessions`, at most 64, newest kept); a session that never had it open shows none, and the old single `terminalOpen` flag of the first build is dropped, so nothing opens by itself after the update. The empty line came from joining at the pane's placeholder size: the shell was resized to it and back, and zsh prints its prompt again on each resize. `TerminalPaneView` now joins after the first real layout (half a second as a fallback), so a pane shown again at the same size resizes nothing. This also applies to the full terminal view of a session.
- **A risk found on the way:** the host's "resume the agent of this session" step (`resolveSessionConversation`, `ensureTerminalAgentRunning`, and the transcript preamble on join) can guess a conversation from the folder, so it could have resumed an agent or replayed a transcript inside a companion shell. Companions are now excluded from both (`sessionMode.js`; test in `companionSession.test.mjs`, each guard mutation-checked). The owner's four companions had no conversation attached.
- **"Create PR" against real GitHub** (`kymlcode/9vibe`, through `createPr` / `prStatus` of the host module with the real `gh` and `git`, not through the app's button): the first run found a bug. A branch made from `origin/main` has `origin/main` as its upstream, the plain `git push` was refused by git (nothing was pushed). `pushBranch` now pushes such a branch under its own name and sets its upstream there (test added, mutation-checked; `shared/protocol.md` 10b). TAO's own task folders were not affected (`--no-track`). Second run: pushed and opened draft PR #1 in about 8 s, the status then showed PR #1, asking again returned the same PR, `main` on GitHub unchanged. PR #1 was closed and the test branch deleted on GitHub and locally.

**Verified:** host `companionSession` 6, `gitPublish` 13; the host files that import the changed modules or are about git/sessions/terminals: all pass except `aiSocket`, `pathGuard`, `aiDaemonSession`, `aiHookSessionEnv`, `claudeSessionState`, `proxySession` (all on the known-red list); `WorkbenchCore` 64 (3 skipped); Mac app Release build; eslint clean. The running Mac was restarted on this code: host up after about 3 s, 8 sessions and the 4 companions kept (so a host restart with companions open is now seen working), terminal daemon and 9remote untouched.

**Not verified:** the terminal fixes by hand (no empty line on switching, closed in other sessions); the "Create PR" button and form in the app (the host part ran against GitHub, the button did not); a pull request with a typed title and description against GitHub (that path is only covered by the argument test).

## 2026-12-06 — 2.5: a browser in the right panel, pick an element for the assistant

Roadmap 2.5. A new right-panel surface **Browser** (globe, in the "Open a panel" launcher and the `+` menu); it works without a connected computer, because it shows this Mac's own pages.

- **What it opens** (`WorkbenchCore/BrowserRules.swift`, `BrowserAddress` and `BrowserGate`): pages of this Mac (`localhost`, `*.localhost`, 127.0.0.0/8, `::1`, `0.0.0.0`, any port) and the sites whose address the person typed into its address bar in this run (any page of that site and its `www.` twin, any scheme or port; no other names under it). Typing `3000` opens `http://localhost:3000`; without a scheme, this Mac, IP addresses and `.local` names get http, everything else https; text with spaces is refused ("is not an address"), there is no search. Only http(s): `file:`, `data:`, `javascript:` and other schemes never open. Anything else that would fill the window (a link, a script changing the address, a link that asks for a new window) is not opened; a bar names it and, for http(s) addresses only, offers "Open in your browser" (the person's default browser; other schemes such as `vnc:` or `smb:` could start any app, and the page chose the address). An empty `window.open()` is ignored. Only what fills the window is checked: frames inside an allowed page load what that page asks for, so an allowed page can still show another site inside a frame. The last typed address is kept (`workbench.browser.lastAddress`) and opened again the first time the panel shows. One web view for the app (`BrowserModel.shared`), so switching panels does not reload the page; cookies are kept in the app's own web data store. Web Inspector is on (right click, Inspect Element).
- **Picking** (the scope button; Esc stops): the picker script (`BrowserPicker.script`) runs in its own JavaScript world (`tao-picker`), sharing the page's DOM but not its variables; the message handler exists only in that world, so a page cannot post a fake pick (tested). While picking, a blue box follows the pointer and the page gets no clicks or presses. Only the person's own mouse and keys pick or cancel: events a page makes itself (`isTrusted` false) are kept from the page but do nothing. Leaving the page stops picking, so a page kept for Back and Forward does not come back picking. The pick button turns itself off again when the page has no picker yet (still loading). A click reports the page address and title, tag, the shortest unique CSS selector (at most six steps), visible text (300 characters), a few attributes, eleven computed styles, the outer HTML (1200 characters) and the box. The panel puts a text block (`PickedElement.composerText`, since 2026-12-07 `details` behind a note popup, see below: a list plus the HTML in a fence that the page's own backticks cannot close; every one-line part has its line breaks and control characters flattened, so page text cannot start a code block or a list item of its own) into the selected conversation's message, and a PNG of the element (the visible part, `WKWebView.takeSnapshot`) as an attachment, then switches the middle column to the conversation. The browser model sends it itself, so a pick is not lost when the panel went away meanwhile. With no conversation selected the pick is kept and a "Send" button waits for one.
- **Composer**: new `WorkbenchModel.composerImages` (replaced 2026-12-07 by `elementNotes`) beside `composerInsert`; the conversation view now also takes both when it appears, so text or a picture put in while the terminal view was showing is no longer left behind.
- **App settings**: `NSAppTransportSecurity / NSAllowsArbitraryLoadsInWebContent` so plain-http pages show in the web view (dev servers, typed http addresses); which addresses open at all is the gate's decision, the app's own connections keep the default rules. Project regenerated with XcodeGen 2.46.0 (the diff is only the new file and the Info.plist key). Chinese text for the new strings added.

**One review (Opus), all findings fixed without a second review:** (1) "Open in your browser" handed any scheme the page chose to the system (`vnc:`, `smb:`, app links): http(s) only; (2) a page could fake a pick or a cancel with events it dispatched itself, which the picker's world still receives: `isTrusted` checks, and the test now clicks with real mouse and key events; (3) line breaks in an attribute value could open a code block in the message: flattened in the script and again in Swift; (4) pick mode survived Back/Forward (the page cache keeps the old document with its picker on, so the next click would have been sent): `pagehide` stops it; (5) the roadmap row claimed more than the gate does (frames): reworded. Small ones also fixed: empty `window.open()` replaced the page with a blank one; the pick button stayed on when pressed before the page had its picker; a pick could be lost if the panel went away before the picture was taken. Left: text or a picture put into a session whose conversation has ended stays in memory until the app quits; switching sessions drops an unsent draft, as before.

**Verified:** `WorkbenchCore` 68 tests (3 skipped), new `BrowserTests` 4: typed addresses, the gate (this Mac, typed sites, look-alike hosts such as `127.0.0.1.evil.com` and `localhost.evil.com`, other schemes), the message text, its limits and flattening, and the picker in a real `WKWebView` in an unshown window with a page made in memory, driven by real `NSEvent` mouse and key events (the page cannot reach the handler; overlay shown; a click and an Escape the page makes do nothing and do not reach the page; a real click is reported with the right selector, text and 200 × 60 box and never reaches the page; overlay removed and the page's cursor restored; an attribute with line breaks stays on its line; clicks reach the page again after picking; a real Escape reports a cancel; `pagehide` stops picking). Five mutations caught: the site rule widened to "any name under the typed domain", the click no longer swallowed, the `isTrusted` check removed, the `pagehide` stop removed, the Swift flattening removed. Mac app Debug build (no new warnings).

**Not verified:** nothing of this by hand in the app (the panel, the address bar, the blocked bar, the picture of the element, the text arriving in the composer); the navigation checks inside `BrowserModel` (redirects, links, new windows) only through the tested `BrowserGate`, not with a web view; a real dev server; a page with frames from other sites; picking inside frames (only the main page's elements can be picked); the conversation is not told about React component names or source files (T3 Code does this; not done). The browser is this Mac's: with a remote computer selected, `localhost` is still this Mac.

## 2026-12-06 — The running Mac moved to the 1.7 + 2.5 state

With the owner's consent. The running TAO was an Xcode Debug build (Xcode's default build folder, signed with the Apple Development certificate); it was rebuilt in place with the same signing (so the Screen Recording and Accessibility permissions keep applying), quit, and started again with a clean environment. Host up after about 2.5 s, the same 12 sessions, terminal daemon (v75) went on, relay leg up. The bundle has the new capture program (regions, 1.7) and the browser panel (2.5). **Not verified:** the browser panel and video regions by hand.

## 2026-12-07 — Owner test of 2.5: paste in the address bar, a note popup, the element as a chip

The owner tested the browser panel on the running Mac: local pages open, but ⌘V did nothing in the address bar, and a pick put the element's whole description and markup into the text of the message. Asked for: a note popup after the pick (type a note, press Add), then the element and the note go into the message with the code hidden.

- **⌘V/⌘C/⌘X/⌘A/⌘Z in other fields.** Key equivalents go to every view of the window, not only the focused one, and the conversation composer (`ComposerTextView`), the terminal (`TerminalPaneView`) and the message text views (`ChatCitations`, `AutoSizingMessageNSTextView`) handled them without asking whether they had focus: ⌘V in the address bar pasted into the composer. Each now acts only when it is the first responder (the message views: when any message view is). A small AppKit check showed `WKWebView` itself does not take ⌘V from a focused text field.
- **Note popup.** After a click the picker keeps the element outlined (hidden until the picture of the element is taken, so the picture shows the element as the page does; the outline follows scrolling) and the panel shows a popup away from the element: picture, `<tag> “text”`, page, a note field (the composer's IME-safe editor; ⏎ adds, ⇧⏎ new line, Esc cancels only while the note has focus), Cancel and Add. Add is disabled with "Select a conversation first" while no session is selected. The typed note is kept in the browser model, so switching panels does not lose it. A new pick, a new page, or a change of address (also a single-page app's route) drops the pending pick and its outline. The picture is at most 800 points wide and dropped if over the 10 MB attachment limit.
- **The element as a chip.** Add puts an `ElementNote` (element, picture, note) into `WorkbenchModel.elementNotes` for the selected session; the composer shows it as a chip beside the citation chips (picture, note · `<tag> “text”`; click edits the note, × removes it); nothing goes into the text. On send, `ElementNote.composePrompt` puts the typed text first and then each element (`[Browser element N]`, `Note:`, the details and the fenced markup), and the pictures go as `element-N.png` attachments; on a failed send the chips come back. The conversation shows a user message through `ElementNote.displayParts`: the text before the first `[Browser element]` header and, for each element, its note (else its tag) as a small label; this applies to the waiting bubble and to the message the host sends back, which is the whole prompt. Markup inside the fenced block is skipped, so a page cannot add labels. "Edit from here" starts from the written text only (an element cannot be turned back into a chip).

**Verified:** `WorkbenchCore` 69 tests (3 skipped); `BrowserTests` 5: the chip label, the prompt (text first, elements after), what is shown (text and notes; a header-like line, a fence and a fake note inside the markup do not count), and in the real `WKWebView` the outline kept and hidden after a pick, shown by `reveal`, a click while it shows picks nothing, and `clear` removes it. Mutations caught: picking ends with `stop` instead of keeping the outline; `clear` doing nothing; the fence not skipped in `displayParts`. Mac app Debug build succeeded. One review (Opus): its findings fixed (outline in the picture, markup shown once the host repeats the message, a window-wide Esc, the picture's size, a route change not dropping the pick, the note lost on a panel switch, Add with no session row); not changed: focus moving to the composer when a failed send brings the chips back, notes kept for sessions that ended. **The running Mac** was rebuilt in place and restarted (host up, 12 sessions). **Not verified:** any of this by hand (paste, the popup, the chip, what the agent receives, the label in a sent message), and the iPhone app, which shows a sent message with elements as the full text (it has no browser).

## 2026-12-07 — 2.6 (first part): a streamed piece no longer costs more the longer the conversation is

Shared package `ios/VibeConversation`, so the iPhone, iPad and Mac apps all have it.

- **Measured first** (new `LongConversationTests`, a model fed live events directly, no host): a turn = a question, 20 thinking pieces, 6 tools with 40-line results, 120 answer pieces. Every event rebuilt the whole timeline from all items, and the activity feed (Mac) looked through every message for a proposed plan each time. Cost per event, debug build: Mac style 0.015 ms at turn 1, 1.8 ms at turn 100, **7.2 ms at turn 400** (release 5.5 ms); phone style 1.15 ms at turn 400. Each streamed piece also makes SwiftUI compare the whole entry list, so a long conversation got slower to stream and to scroll in while an answer came in. Memory of the model itself: about 22 MB after 400 such turns (every live event is kept as the source of the timeline): not the problem.
- **Changed**: `rebuildTimelineEntries` builds the entries of everything up to the last question once and keeps them (`settledEntries`); a question ends what came before it, so only the turn being answered is built again on each event, and the kept entries are not copied (`replaceSubrange`). They are built again when anything up to the question is different: code that changes `items` other than at their end (a transcript read, paging older messages, `conversation_reset`, replays, rewind, the provider-switch restore, a tool result or a settled tool of an earlier turn) bumps `itemsRevision`, and then the kept items are compared with the current ones.
- **After**, debug build, turn 400: Mac style **0.061 ms** per event (about 120 times less), phone style 0.013 ms. What still grows is once per turn (the question builds the kept part again; the end of a turn looks at all tools once).

**Verified:** `VibeConversation` 34 tests (3 new): after every event of many turns, a late result of an older call, a plan before the question, older messages put in front, a running and a stopped turn, a tool of an earlier turn still running when the next question comes and settled by a stop, an older call told again, a reset, and three transcript reads (same count, an earlier tool finished; the question back with another time), the timeline equals building all of it; and the late turns of 300 cost less than 12 times the early ones (they measure about 3 times; before about 50). Mutations caught: the question left out of the kept part (the review found this: its time ends the work log before it), and each of the bumps for a settled tool, a tool told again, and a transcript read removed. Mac app Debug build and iOS app build succeeded. One review (Opus): its bug and its two missing tests are fixed. **Not verified:** scrolling and memory in the running apps with a really long conversation (a second TAO cannot run beside the owner's without touching their host), and transcript mode at its 600-item window, where the window moves on every poll and everything is still built again (as before).

## 2026-12-07 — Owner's second test of the browser: shortcuts in the address bar, the note popup beside the element

The owner tested `d74d344` on the running Mac: the address bar still took typing but not ⌘C/⌘X/⌘V, and the note popup appeared at the top or bottom of the panel, far from the element.

- **Edit shortcuts for every text field.** The guards of the earlier fix kept the composer from taking the keys, but nothing then did the work: a plain SwiftUI field gets ⌘C/⌘V only from the Edit menu, and the menu bar app's lifecycle can take that menu away (`AppMenu.ensureInstalled` only puts it back when a window becomes key). `AppMenu.installEditKeys` (one app-wide key monitor, installed with the menu) now sends ⌘X ⌘C ⌘V ⌘A to the focused text view (a field's editor is one), ⌘Z and ⇧⌘Z to its undo manager. Each only when the Edit menu would allow it (`validateUserInterfaceItem`): with nothing selected ⌘C passes on instead of emptying the clipboard, Cut and Paste in a read-only message pass on. Not while an input method is composing. On a layout with other letters (Russian, Greek) the key position is used, as the menu does. The terminal, the remote screen and web pages are not text views and keep their keys; the composer's own paste (pictures) and markdown keys still run (its `paste(_:)` is the one called).
- **The popup beside the element.** `NotePlacement.frame` puts it 8 pt below the element, lined up with its left edge; above it when there is no room below; for an element taller than the room, on the side with more room; always whole inside the page area. The picker script reports where the element is now (`moved`) after a scroll or a resize, and every 250 ms when it moved for another reason (content above it grew, the page drew itself again); an element the page removed is not reported, so the popup stays where it was instead of jumping to the corner. The popup's height is measured, and the note field grows with the note (58 to 140 pt).

**Verified:** `WorkbenchCore` 70 tests (3 skipped). `BrowserTests` 6: nine placements (below, above, taller than the room, edges, a narrow panel), the `moved` message parsed, and in a real `WKWebView` the outline and the reported place after a scroll, after content above grew, nothing for a removed element and the place again once it is back. Mutations caught: no 250 ms check; reporting a removed element. The key monitor in a scratch AppKit program with a real field editor and a read-only text view (it put test text on the real clipboard): ⌘C with nothing selected passes on and keeps the clipboard; ⌘V, ⌘A, ⌘C, ⌘X in the field; the V key on a Russian layout pastes; ⌘X and ⌘V in the read-only view pass on, ⌘C copies. Mac app Debug build succeeded. One review (Opus): the clipboard being emptied, the keyboard layout, the note field held at its smallest height, an element moving with no scroll, a removed element, and the "more room" sum leaning 8 pt to above, all fixed. Not changed: on its first frame the popup is placed with an estimated height (190 pt) and may move once when the real height is measured. **Not verified:** any of this by hand in the running app (the shortcuts, where the popup sits and that the page under it still takes clicks).

## 2026-12-07 — 2.6 (second part): a long conversation takes less memory

In the shared conversation package, so the Mac has it too: the streamed pieces of an answer are put together once a turn ended (400 synthetic turns: 23.4 → 8.5 MB, 61,600 → 6,400 kept events), and a piece the computer tells twice is no longer shown twice. Details and what was verified: `docs/ios-app.md`, same date. The Mac keeps one conversation model per session that was opened, so this counts once per session. **Not verified:** the memory of the running TAO with a real long conversation (its footprint was being sampled every 5 minutes from 15:57: 104–105 MB in the first ten minutes).

## 2026-12-07 — Language picked in the app (multi-language, first part)

Appearance panel, first row: "System" or a language the app has (today English and 简体中文); applies at once to every window, the menu bar extra, tooltips and the main menu (rebuilt on `AppLanguage.didChange`), and after a restart to the system's parts. Shared with iOS; details, what was measured and verified in `ios-app.md` (same date). Here: the Mac app builds; the setting was not clicked in the app.

## 2026-12-08 — All 24 languages (multi-language, third part)

The Mac catalog's 1,181 keys and `InfoPlist.strings` in all 23 languages besides English, shared wording with iOS; logos and agent icons no longer mirrored in Arabic, Hebrew and Persian. Details, review and what was verified in `ios-app.md` (same date). Here: `NineVibeMac` Debug builds and bundles 24 `.lproj`; no window was looked at in a new language.

## 2026-12-08 — The running Mac moved to the 24-language state

TAO.app (Xcode Debug build in its default build folder, Apple Development signing of team AQ63PRVMQC, as before) rebuilt in place from `f157855`, quit and started again with a clean environment (`HOME`, `PATH=/usr/bin:/bin:/usr/sbin:/sbin`, `TMPDIR`). Quitting the app stopped its host; the new one was up within seconds with the same 12 sessions, the terminal daemon (v75) went on, `/api/ui/state` reports the tunnel healthy and remote available. The host code was not changed since the last host start. **Not verified:** the Mac app in a new language by hand.
