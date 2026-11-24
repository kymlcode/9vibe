# Workspace: a canvas of live blocks (stage 1 built 2026-11-20, packaged as 0.1.6 on 2026-11-23)

**State.** All three owner decisions below were confirmed on 2026-11-23:
1. Stage 1 (one computer, local layout, tiled + windows, terminal/files/desktop blocks) shipped as 0.1.6 and iterated through 0.1.13 on a real iPhone.
2. iPhone portrait now supports full-screen Tabs mode plus all tiled split modes and floating windows.
3. **Stage 2 (several computers in one workspace)** implemented 2026-11-24 (`Block.computerID`, per-computer desktop & terminal uniqueness in `VibeWorkspace`, concurrent multi-session pool in `AppModel`, per-block session resolution & computer switcher in `WorkspaceModel`/`BlockView`/`WorkspaceView`, simultaneous multi-computer Hub connections in `HomeHubView`).
4. **Stage 3 (port pages & notes)** implemented 2026-11-24 (host-side loopback-only HTTP port forwarding with allow-list & strict redirect blocking in `host/features/portForward`, `RemotePort` in `VibeTransport`, `BlockKind.port` & `BlockKind.note` in `VibeWorkspace`, `PortPageView` `WKWebView` + `WKURLSchemeHandler` & offline `NoteBlockView` in `ios/App`).
5. **Stage 4a (host-side workspace & notes sync across devices)** implemented 2026-11-24 (`host/features/workspaceSync` storing versioned `~/.9vibe/state/workspace-layout.json` with per-block LWW merge, tombstones, and admitted-only `workspace:updated` broadcasts; `WorkspaceSync` in `VibeWorkspace`; `RemoteWorkspaceSync` in `VibeTransport`; live debounced push, pull-on-connect, pristine device adoption, and sync status indicator in `ios/App`).
6. **Stage 4b (backend-side end-to-end encrypted cross-computer workspace & notes sync)** implemented 2026-11-24 as a zero-knowledge, accountless **Cloud Sync Vault** (`backend/vault/vaultRoutes.js`, `backend/schema/001_sync_vaults.sql`, `SyncVaultCrypto` in `VibeProtocol`, `CloudWorkspaceSync` in `VibeWorkspace`, `VaultSyncClient` in `VibeTransport`, Keychain-backed `AppModel` sync engine & Settings -> Cloud Sync UI in `ios/App`): keyed by a user-generated 256-bit `9VSYNC-...` key (HKDF-SHA256 -> Ed25519 request auth + AES-256-GCM vault-bound encryption), translating local computer profile UUIDs through stable `apiKeyHead` keys so multi-computer blocks and offline notes sync across phones/iPads even while hosts are offline, with zero PII or accounts on the backend.
7. **Stage 5 (remote file management, inline code/text editor & native Share/Export)** implemented 2026-11-25 (`RemoteFiles` `writeText`/`createItem`/`renameItem`/`deleteItem` + traversal-safe path joining in `VibeTransport`, `FilesModel` mutations in `ios/App`, New File / New Folder menu items, swipe & context-menu Rename / Copy Path / Delete with confirmation, inline monospaced UTF-8 code/text editor with live save back to host, and native iOS `ShareLink` for text files and images in `FilesView`).

Built: `ios/VibeWorkspace` (the layout rules and geometry, pure Swift), `TerminalPane` in `HostSession` (one
terminal per block), `WorkspaceModel`/`WorkspaceStore` (layout saved per computer in `Application Support/9Vibe/workspaces/`),
`WorkspaceView`/`BlockView`. What was verified and what was not: `docs/ios-app.md`, "Workspace". Differences from the design
as written below:
- At most 6 blocks and one remote desktop block per workspace (`Workspace.maxBlocks`); a second desktop block is refused at
  the add menu rather than shown "in use".
- A desktop block has no separate full-screen mode: maximise fills the workspace (under the navigation bar). The old
  full-screen cover and the Files sheet were removed from the toolbar; both are blocks now.
- Docking is by dragging a block's title bar onto another block (the nearest edge of the block under the finger is
  highlighted); there are no presets "one"/"three", but four arrangements (side by side, stacked, one large with the others
  stacked, grid) that apply to however many blocks there are.
- Two blocks never show the same terminal (the PTY has one size); the terminal menu lists a terminal another block shows as
  not selectable.


Wish (2026-11-20): the iOS app's terminal screen becomes a workspace you can lay out yourself, tiled or as floating windows, with a
block able to be a terminal, a file browser, a **remote desktop** you can use right inside the block, later port pages and notes,
from more than one computer, kept in sync between devices. The product this is modelled on says its terminals run on tmux and stay
resident, and that one workspace mixes terminals, files, remote desktops, port pages and notes of several computers, synced across devices.

## What exists today (checked in the code)

- **Persistence of terminals**: not tmux. The host runs its own PTY daemon (`host/features/terminal`, a separate process on a unix socket); phone terminals and their scrollback survive a phone disconnect and a host restart. So "terminals stay resident" is already true. Real tmux (attach the sessions you already have) would be a separate, optional feature.
- **One terminal at a time on the phone**: `HostSession` holds one `TerminalSession`, one `TerminalSink`, one size. A menu switches the active terminal. Files is a sheet, remote desktop a full-screen cover (and `RemoteDesktopSession` is one-owner-per-computer by design).
- **One computer at a time**: the app opens one `HostSession` from the list.
- **No port pages, no notes, no layout storage** anywhere (phone or host). The host has a `workspaces` concept, but it only groups terminals by project folder.

## Design

**Blocks.** A block is `{id, kind, computerId, params, frame}`; `kind` is `terminal(sessionId)`, `files(path)`, `desktop(monitor)`, later `port(number)` and `note(text)`. Each block owns its own session object (a `TerminalPane` per terminal, the existing `RemoteDesktopSession`, a `RemoteFiles` view model), so blocks neither share a size nor a sink. This is the one invasive change: `HostSession`'s single `terminal`/`sink`/`size` becomes a set of panes, each with its own reconnect, replay-dropping and gap-fill (the logic that exists today for one terminal, moved, not rewritten).

**Layouts.** Two modes over the same block list: *tiled* (a binary split tree: drag a divider to resize, drag a block onto another's edge to re-dock; presets one, two side by side, two stacked, three, 2x2) and *windows* (free frames: drag by the title bar, resize from a corner, tap to raise, minimise to a dock). A button switches the mode and keeps the blocks. A block can be maximised to the full screen and back. On a phone in portrait the tiled mode stacks, in landscape it can show two or three; the iPad gets the full canvas.

**Remote desktop in a block.** The picture and gestures move into a reusable view (today's `RemoteDesktopView` minus its full-screen chrome). Touch gestures already take the whole surface, so inside a block a *focus* tap first selects the block (a border) and only then does it control the computer; otherwise a scroll across the workspace would move the mouse. Only one desktop block per computer is live at a time (the host streams one picture per client); a second one shows "in use by another block" with a button to move it.

**Storage.** Stage 1: a JSON file on the phone (workspaces, blocks, frames). Sync between devices of the same computer: the host stores the layout (`workspace:get|set` socket events, one JSON file under `~/.9vibe`, versioned, last-writer-wins per block) because every device of that computer already reaches it. A workspace that mixes several computers needs a place all of them can reach: the self-hosted backend (`backend/`, SQLite, keyed by an account the product does not have yet). That is the real reason multi-computer sync is a later stage.

**Several computers.** Stage 2 keeps one `HostSession` alive per computer used in the workspace, with the connect, approval and reconnect behaviour it has now, and shows a per-block connection state ("reconnecting" on the block, not on the screen).

## Stages (each ends in something you can use and test on the phone)

1. **One computer, local layout.** Panes refactor; tiled and window modes; block kinds terminal, files, desktop; layout saved on the phone. Needs: panes refactor in `HostSession` (largest risk: it is the code that works today), block host views, layout engine, gestures, tests (the layout engine is pure and testable with `swift test`; panes against the fake wire; gestures only on the phone).
2. **Several computers in one workspace.** One session per computer, block-level connection state, a computer picker for each block.
3. **Port pages and notes.** Port page: the host forwards HTTP for a port on this Mac to the phone (a new host feature; needs an allow-list of ports the person opens, loopback only, no redirects off the machine: an open proxy to the Mac's network would be a security hole). Notes: a text block (stored with the layout).
4. **Sync.** Layout and notes stored on the host and pushed to every connected device; then backend-side storage for cross-computer workspaces (needs accounts).

## Not planned / decided against

- tmux as the engine: the PTY daemon already gives persistence and works on Windows/Linux hosts too. Revisit only if you want your existing tmux sessions to show up as blocks.
- A web client for the workspace: the iOS app first.

## Decisions for the owner

1. Is stage 1 the right first step (one computer, local layout, terminal + files + remote desktop)?
2. On iPhone, is tiled in landscape plus stacked in portrait enough, with the full canvas for iPad?
3. Port pages and notes after stages 1 and 2, or before?
