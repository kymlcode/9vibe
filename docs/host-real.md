# Running the host for real on your Mac

`shared/tools/host-real.sh` starts the 9Vibe host on your own machine with your real home directory, so the terminal on the phone is your own shell (your `claude`, your files). It is not a sandbox: anything you can do at this Mac, an approved phone can do. Run it yourself, in a Terminal window.

```sh
cd ~/remotecoding/9vibe
shared/tools/host-real.sh           # start: terminal menu with a QR code and a 10-character one-time key (30 minutes)
shared/tools/host-real.sh status    # what of ours is running
shared/tools/host-real.sh stop      # stop the host, Vite, its Chrome, and last the terminal daemon (closes every phone terminal)
```

## Pairing a phone

1. Start it. The screen shows a QR code and `One-Time Key  XXXXXXXXXX  (expires in 30m)`.
2. In the iOS app: add a computer, backend `9vibe.cc`, type the key (or scan the QR).
3. Back in the Terminal window the host asks whether to allow the device, with its id and address. Answer yes only if it is your phone.
4. The phone gets a long-term key; next time it connects without a code. Devices are managed in the menu under Manage Devices. Auto-approve is off unless someone turned it on there; the script warns at start if it is on. Keep it off.

Quitting the menu (or Ctrl-C) stops the host but leaves the terminal daemon running on purpose: the next start reattaches and open terminals come back. `stop` is what ends them.

## The web page on port 2308

`http://localhost:2308` redirects to `/workspace`, which answers `{"error":"Not found"}` in a source checkout: the web workspace (Next.js, `web/`) is only there after `node scripts/buildWebStatic.mjs`, which writes `web/out` (the host serves it from there). Use the older host dashboard instead: **`http://localhost:2308/logs`** (devices, approvals, logs). Approvals also appear in the Terminal window.

Building the workspace fails today (2026-11-18): `web/scripts/patchIos15Regex.mjs` (upstream's, for iOS 15 Safari) expects `mdast-util-gfm-autolink-literal` 2.0.1, our lockfile has 2.1.0 (upstream never committed a lockfile), and in 2.1.0 the word-boundary check lives only in the lookbehinds the patch removes, so it cannot simply be re-pointed. An npm `overrides` pin to 2.0.1 did not take (npm kept 2.1.0, then dropped the package when its lock entry was removed); reverted. Open item.

## What it sets, and why

- Your real `HOME`, state in `~/.9vibe` (`VIBE9_HOME` fixed to it).
- `VIBE9_TUNNEL=relay`, `VIBE9_WORKER_URL=https://9vibe.cc`: the phone reaches the Mac through our relay in Hong Kong; no cloudflared.
- `VIBE9_BIND_HOST=127.0.0.1`: nothing on your Wi-Fi can reach port 2308 directly.
- `VIBE9_AUTO_INTEGRATIONS=0`: never writes into `~/.claude`, `~/.codex` or other tools' configs on its own.
- `VIBE9_AUTO_UPDATE=0`: no self-update.
- `VIBE9_ENV=development`: needed because a source checkout has no built UI (the host UI is served by Vite on 5173). Side effects: debug lines in `~/.9vibe/logs/agent.log`, and a Chrome started by the browser feature is left running when the host stops.

## What it refuses, and what it never touches

- Refuses without a Terminal window (approvals happen at the keyboard), when the host itself (CLI, server, Vite) is already running, when `~/.9vibe/.env` or `host/.env` exists (either would fill in variables over the choices above), and when something else listens on port 2308 or 5173 (the host kills the listener of 2308 at start; the script names it instead). A browser tab still connected to `localhost:2308` (the menu's Open Web UI) does not block a start: the host kills listeners only.
- Removes `~/.9vibe/pids/agent.pid`, `pids/cloudflared.pid` and the legacy `cloudflared.pid` when they do not name one of its processes (the host signals that pid at start without checking).
- Clears inherited variables that would move things or change the machine id (`VIBE9_SIGNALING_DO_URL`, `VIBE9_BROWSER_PROFILES_DIR`, `MACHINE_ID_SALT`, `NODE_OPTIONS`, ...).
- Picks its processes by exact script path, the node ones also by `HOME` in their environment (with or without a trailing slash), Chrome only when the program is Chrome and its profile is under `~/.9vibe/browser-profiles/`: upstream 9remote (`~/.9remote`, port 2208, its cloudflared), sandboxed test hosts from this checkout, and editors or shells that mention the repo are not stopped. Known limits: paths with spaces, node started with extra flags, and a process that fakes `HOME=` inside another environment variable.
- `stop` stops everything else first and reports `NOT stopped` with any survivor; the daemon goes last. Run from a phone terminal, it says so and stops the daemon in the background (that terminal closes), so confirm with `status` from the Mac.
- Do not run it together with `shared/tools/phone-test-host.mjs`: both use port 2308.

## Verified (2026-11-17/18, in a temp HOME under a pseudo-terminal)

- Start reached the menu with QR and a 30-minute key; relay control leg up; 2308 on 127.0.0.1 only.
- `status` and `stop` with a different HOME saw and touched nothing; `stop` with the right HOME stopped CLI, server, daemon and Vite.
- After an ordinary quit (TERM to the CLI) only the daemon was left, a new start was accepted and reused the same daemon; HOME with and without a trailing slash found the same processes.
- Refused: a second start while the host ran, a start without a terminal, a start while something listened on 2308. Not refused (2026-11-18): a start while another process only held a client connection to 2308.
- Survived: a shell mentioning the repo path, a shell carrying `--user-data-dir=<state>/browser-profiles/x`, a sandboxed host on 2396, upstream 9remote. A stale `agent.pid` naming an unrelated process was removed and that process survived.
- `stop` launched as a child of a stand-in daemon (a node process at the daemon path) printed the warning and the daemon got SIGTERM.

Not verified: a run with the real HOME (that is the point of the script, and the owner's call), approval at the keyboard with a real phone, `stop` from a real phone terminal, a real browser-feature Chrome, Linux.

## Remote desktop capture on macOS (2026-11-19)

**Finding.** On macOS 26.6.2 (Apple Silicon, built-in 3456x2234 display, a 4K external attached for part of the session) `Monitor.captureImage()` and `captureImageSync()` from `node-screenshots` 0.2.8 (the latest npm version) take 30.0 s per call (30046, 30049, 30060 ms in this session; 30053 and 30015 ms earlier), with Screen Recording granted and real pixels returned. `/usr/sbin/screencapture` takes 0.09-0.11 s for the same screen. A host built on `node-screenshots` therefore sends one frame per 30 s. Monitor enumeration (`Monitor.all()`, 1.2 ms) is fast and unchanged. The cause inside node-screenshots / xcap was not investigated; it is only measured.

**Fix.** `host/features/remote/adapters/macScreencapture.js` (capture) and `macFrameStore.js` (RAM disk), called from `captureFull` in `captureAdapter.js` on darwin:
- Runs `/usr/sbin/screencapture -x -r -t tiff -D <n> <file>` through `execFile` with an argument array (no shell; nothing from the client is part of the command; `-C` is not passed so the cursor is not captured; `-x` no sound). The child is spawned under `umask 077` (restored right after the spawn).
- **Not a pipe.** `screencapture` cannot write to a pipe on this macOS (`-`, `/dev/stdout` and `/dev/fd/1` all fail with "cannot write file to intended destination"; `-` creates a file named `-`), so the frame has to be a file.
- Format (3456x2234, this Mac, capture + read + decode to raw RGBA with sharp, 4 runs each): TIFF 100-113 ms total (capture ~95, decode ~10); JPG 116-124 ms (lossy, not chosen: it is no faster and loses text sharpness); PNG 395-413 ms; BMP is not readable by sharp. The decode keeps the stored pixel values (`ignoreIcc`; see "Pixels").
- Display: `-D 1` is the main display. The monitor is looked up by identity (name, size, position, scale, as `MonitorManager` does) in a FRESH `Monitor.all()` on every capture, so a stale `isPrimary()` on a pinned handle does not matter. The primary maps to 1. A non-primary display maps to 2 plus its position among the non-primary displays, only when no other display has the same pixel size (the same rule refuses a primary-sized twin). After the capture the image size must equal `width*scaleFactor x height*scaleFactor` of the monitor (what `TileManager` computes), checked by every caller; a mismatch leaves that display on `node-screenshots` for 60 s and then tries again. Screen size, tile size and tile count in `screen-dimensions` are identical to the old path (3456x2234, tile 278, 117 tiles, the same numbers in every probe run).
- Robustness: 5 s timeout, SIGKILL on timeout (and a 1 s grace so an unkillable child cannot hang the call); one `screencapture` per display at a time (callers arriving meanwhile share one follow-up run); on failure, timeout, empty or inconsistent image, or a throwing monitor lookup, the same call falls back once to `node-screenshots`, and callers arriving during that 30 s fallback share it instead of starting more. Failures are counted per display: after 3 in a row that display is not tried for 30 s, then once more; the pause doubles up to 5 min and a success clears it. Logs carry error codes only, never a path. While the host is stopping, a failed capture does not start a `node-screenshots` fallback (it would hold `process.exit` for up to 30 s: measured, see "Stop methods").
- Switches: `VIBE9_MAC_CAPTURE=nodescreenshots` forces the old path (an unknown value is logged once and the default is kept); `VIBE9_MAC_RAMDISK=0` keeps `screencapture` but writes PNG through a private temp directory on the real disk. Settings are in `REMOTE_CONFIG.pipeline.macCaptureBackend` / `macCapture`; the sandbox passes both variables through.

### The RAM disk: what exists, for how long, who can read it

- **Why.** An uncompressed 3456x2234 TIFF is 31 MB. Written to the SSD it measured 29.7 MB of disk traffic per capture (`iostat`, 20 captures: 594 MB; PNG 4.3 MB per capture, JPG 1.2 MB), about 5 GB in one 22 s stream of an active screen. A RAM disk keeps the pixels off the SSD.
- **Cost.** 256 MB of RAM is set aside (`ram://524288`) while the disk exists; the host process's RSS does not show it. The host's own RSS was 235-278 MB during streaming (the old path's 360 MB is not comparable: that path was idle for 30 s per frame, and the number leaves out this 256 MB).
- **Lifetime.** Created on the first capture: a state file is written FIRST, then `hdiutil attach -nomount ram://<sectors>` (256 MB plus up to 65536 random sectors, so the exact image path is unique to this run), `newfs_hfs`, `mount -t hfs -o nobrowse,noatime` on a `mkdtemp` directory `<tmp>/vibe9-ram-<pid>-<random>` (no root needed, hidden from Finder). Detached (unmount, then plain `hdiutil detach`; `-force` only when the plain one fails and the image was seen mounted at our directory) 15 s after the last capture finished, so when the phone view is closed nothing is mounted. It is attached again on demand. **Any failure at or after the attach (a setup that takes more than 10 s, a failed command, a final check that cannot verify the disk, a detach that fails, a volume ejected behind our back) turns the RAM disk OFF for the rest of the run**: frames go through a private PNG folder, nothing is retried on a timer, and one log line says so. A failed teardown keeps the state file for the next host start; the state file and the directory are never removed while the directory is still a separate volume.
- **At quit.** The host's own SIGINT/SIGTERM/exit handlers cannot be relied on: `shutdownAll` in `host/cli/core/lifecycle.js` sends SIGTERM to the server and, in the same synchronous run, `lsof ... | xargs kill -9` on port 2308, and the server waits 500 ms or more before it exits, so the server can be SIGKILLed before its handlers run (the review's reading of the code; in my replays it never was, see the table). So `macShutdown.js` registers one set of handlers FIRST (`prependListener`) for SIGTERM, SIGINT, SIGHUP and `exit`, from the moment a setup starts (not only after it finished). On a stop the capture module kills a running `screencapture` and removes the PNG folder of an in-flight capture, then the store tears the disk down synchronously within a 2 s total budget (every command runs with SIGKILL as its kill signal; what does not fit is left for the next start), then the signal goes on to the host's own handler, or is raised again when nobody else listens, so the default action still ends the process. From that moment no capture starts, no RAM disk is attached, no PNG is written and no `node-screenshots` fallback is started (a 30 s job there would hold `process.exit`). Idle detach, eject handling and setup failure run asynchronously with their own 10 s budget; only the stop signals and the exit event use the synchronous path. Whether this wins against the CLI's kill -9 is measured under "Stop methods".
- **After a kill -9** (or a SIGKILL that wins the race) the disk stays mounted: nothing can run. The state file `<tmp>/vibe9-ram-<pid>-<random>.dev` (mode 0600, written before the attach, then rewritten with the device) records the exact image path `ram://<sectors>`, the mount point, `kern.bootsessionuuid`, the host pid and its start time (`ps -o lstart`). **The sweep** runs when the remote feature module loads at host start (`sweepAtHostStart` in `macScreencapture.js`, called from `remoteSocket.js`) and, if that did not happen, once at the first capture; it also removes stale `vibe9-cap-` PNG folders. It looks in `os.tmpdir()` and `/private/tmp` (a host started over ssh has another TMPDIR; a third TMPDIR is not searched). For every state file it requires ALL of: a name and content of the exact form this code writes (an unexpected state file is skipped, logged once), owner = this user, the recorded pid dead (or alive with another start time: a reused pid; EPERM counts as alive), the same boot session (another boot: the RAM disk died with it, only our files are removed), and then `hdiutil info -plist` (read with our own tolerant parser, `plutil -convert json` refuses any plist that contains a `<data>` or `<date>` value anywhere, measured) must show exactly one `ram://` image of this user whose path equals the recorded one and whose mount point, if any, is the recorded directory. A device number is never trusted on its own: when `hdiutil info` does not show the image, the recorded device is used only if `mount` shows exactly that device mounted at exactly our directory. An image that is not mounted at our directory is detached with a plain `hdiutil detach` only, never `-force`. Anything it cannot prove stays where it is, with one log line per kind of failure (codes only). It also removes an orphan mount directory of a dead pid (a kill between `mkdtemp` and the first write): only our own frame files inside it, then `rmdir`, only for a real directory owned by this user with mode 0700 that is not a volume. Cost: one `sysctl` and one `hdiutil info` plus parsing when a state file exists, nothing when none does.
- **Who can read the frames.** The frames are pixels of the whole screen. For a few tens of milliseconds per capture they exist as files on the RAM disk, then they are deleted right after the decode. Measured in a sandboxed stream (`shared/tools/remote-frame-stat.mjs`): the mount point is `drwx------`, owner = the host's user, and the volume is mounted with ownership enforced (no `noowners`; mount line `hfs, local, nodev, nosuid, noatime, nobrowse`); the frame files (the final one and the hidden temp file `screencapture` makes first) are `-rw-------`, owner = the host's user; the state file and the Spotlight marker `.metadata_never_index` are `-rw-------`. Without the `umask 077` the frame files were `-rw-r--r--` (measured), still inside the 0700 directory. So another local user cannot read them; root can; **any process running as the same user can**, for those milliseconds, and for as long as a disk is left behind after a kill. Before this change the pixels never touched a file. That other users cannot open the volume was concluded from these modes and the mount flags, not tried with a second account. Time Machine and Spotlight are kept out by `nobrowse` and the marker file; not observed either way.
- **If the RAM disk is unavailable** (policy, failed setup, ejected behind our back): one log line, and frames go through a fresh private `mkdtemp` directory (0700) on the real disk as PNG, removed after every capture, and the RAM disk is not tried again in this run. If someone ejects the volume, the host notices (the mount point's st_dev equals its parent's) before writing, stops writing into the leftover directory, and also turns the RAM disk off.

### Stop methods (measured 2026-11-19, sandbox, `shared/tools/remote-stop-matrix.mjs`; the table is from the run on the code after review 2)

The CLI cannot be started in a sandbox (port 2308 is fixed and its shutdown kills whatever listens there), so each case starts `node host/index.js` (the server child the CLI spawns) in a temp HOME on port 2399, streams view-only with the probe, and stops it the way a user does:
- `sigint`: Ctrl+C (SIGINT to the process group);
- `sigterm+kill9`: the CLI's `shutdownAll` (SIGINT/SIGTERM/SIGHUP to the CLI, tray or UI quit): SIGTERM to the server and, in the same synchronous run, the exact `lsof ... | xargs kill -9` line of `killProcessOnPort`;
- `sigterm`: `kill <pid>`, which is also what `host-real.sh stop` sends first;
- `kill9`: `kill -9 <pid>`.

"stream active" = the probe was streaming, the RAM disk mounted with frames passing through it; "stopped 22 s earlier" = the probe ended and 22 s passed (the disk detaches after 15 s).

| stop method | stream | host gone after | RAM disk still mounted | state file left | frame files left | after the NEXT host start |
|---|---|---|---|---|---|---|
| sigint | active | 644 ms | no | no | no | nothing to sweep |
| sigint | stopped 22 s earlier | 565 ms | no | no | no | nothing to sweep |
| sigterm+kill9 | active | 624 ms | no | no | no | nothing to sweep |
| sigterm+kill9 | stopped 22 s earlier | 548 ms | no | no | no | nothing to sweep |
| sigterm | active | 682 ms | no | no | no | nothing to sweep |
| sigterm | stopped 22 s earlier | 570 ms | no | no | no | nothing to sweep |
| **kill9** | **active** | 111 ms | **yes** | **yes** | **yes (1)** | **removed: 0 mounted, 0 state files, 0 frames** |
| kill9 | stopped 22 s earlier | 118 ms | no | no | no | nothing to sweep |

A different problem showed up first, and was fixed: with the store's teardown running in the signal handler, 5 of 10 active-stream stops (2 of 5 `sigterm+kill9`, 3 of 5 `sigint`) did not exit within 20 s (state `Ss`, no leftovers). The host sat in `process.exit` waiting for a 30 s `node-screenshots` job that a capture failing under the vanishing disk had started as its fallback (`sample` of the hung process: main thread in `uv_thread_join`, a `libuv-worker` inside `node-screenshots`). In none of the replays did the `kill -9` land before the teardown, so the race against it that the review predicted was not observed; why (the server closes its listening socket first, so `lsof` may find nothing to kill) was not checked. After the "no fallback while stopping" rule: 12 further active-stream stops (6 `sigterm+kill9`, 6 `sigint`) all exited in 553-672 ms and left nothing mounted, no state file and no frame file. Timing can still differ on a loaded machine: a SIGKILL that arrives before the synchronous teardown has finished (its duration was not measured) leaves the disk, and the next host start removes it, exactly as in the `kill9` row.


**Pixels.** The TIFF carries the display's ICC profile (the built-in display's is a Display P3 profile). sharp converts to sRGB by default, which made the result differ from `node-screenshots` (mean absolute difference 4.2 on 0-255, B up to 20 off on saturated orange). The decode therefore uses `ignoreIcc: true`, which keeps the stored values: mean absolute difference to `node-screenshots` 0.12 on the same screen (a sample of 1 pixel in 7919; the two captures were taken a few hundred ms apart on a live screen), and 4 ms faster per frame (6 ms vs 10 ms). Colour handling is the same as before; whether the stored values should be treated as sRGB or P3 was not examined. `raw({ depth: "uchar" })` is also set; on sharp 0.33.5 a 16-bit TIFF already comes out as 8-bit without it (a test pins the output), so that option is a guard, not a fix.

**Measured with `shared/tools/remote-view-probe.mjs`** (sandboxed host, view-only events, 20 s stream, nothing moved by me). Column 2 is the first design (TIFF written to the SSD), on an idle desktop; columns 3 and 4 had something on the screen changing (8-9 changed frames/s), so frame rate and bytes are not comparable with the idle columns. Column 4 is the final code (RAM disk with idle detach, per-display cool-down, umask, fresh monitor list on every capture).

| | node-screenshots (`VIBE9_MAC_CAPTURE=nodescreenshots`, 100 s window, idle) | screencapture, TIFF on SSD (3 runs, idle) | screencapture, RAM disk, first version (2 runs) | screencapture, code after review 1 (3 runs) |
|---|---|---|---|---|
| first `screen-dimensions` | 30046 ms | 218 / 205 / 167 ms | 272 / 265 ms | 289 / 253 / 281 ms (includes creating the RAM disk) |
| first `tiles-bin-v2` after `start-streaming` | 60094 ms | 366 / 369 / 368 ms | 258 / 284 ms | 257 / 296 / 291 ms |
| frames with changes | 2 in 100 s (0.02/s) | 2 / 7 / 7 in 20 s | 175 / 168 in 20 s (8.75 / 8.4/s) | 173 / 165 / 166 in 20 s (8.65 / 8.25 / 8.3/s) |
| tiles per later frame | 2 | 1 (max 1-4) | 6.5 / 6.3 | 3.6 / 3.6 / 3.6 (2-6) |
| bytes/s over the window | 5.8 KB/s | 30-34 KB/s (mostly the first frame) | 358 / 337 KB/s | 132 / 128 / 127 KB/s |
| host CPU (ps cputime deltas, 2 s samples) | avg 11% (max 21%) | avg 26-27% (max 43-52%) | avg 40 / 38% (max 46 / 45%) | avg 35.1 / 35.1 / 35.6% (max 44 / 41 / 42%) |
| host RSS (without the 256 MB RAM disk) | up to 360 MB | up to 275 MB | up to 278 MB | 273-274 MB |
| whole-machine CPU while streaming | 78% idle | 78-82% idle | 77-79% idle | 76-81% idle |
| disk traffic | not measured | about 5 GB for one 22 s stream | about 140 MB for two streams | not measured again |

**After review 2** (state file with identity, tolerant plist parser, handlers at setup start, bounded teardown; 3 runs of 20 s, the desktop was much calmer this time, 1.2-1.85 changed frames/s, so frame rate, bytes and CPU are not comparable with the table above): first `screen-dimensions` 276 / 271 / 297 ms, first `tiles-bin-v2` 290 / 305 / 297 ms, 33 / 37 / 24 changed frames in 20 s, 25 / 56 / 39 KB/s, host CPU avg 18.9 / 20.5 / 18.2% (max 34-41%), RSS 262-276 MB. Latency to the first tile is unchanged by the rework.

The screen content differed between runs (a moving area of the desktop), so the bytes and tile counts of columns 3 and 4 are not a like-for-like comparison; what the last column shows is that the fixes did not slow streaming down (first tile 257-296 ms, 8.3-8.65 changed frames/s, host CPU 35%). "Frames" counts only frames that had changed tiles: an idle desktop sends the full first frame and then about one tile every few seconds, so the dirty-tile logic still works. The old path's low CPU is only because it sat idle for 30 s per frame.

**Not verified.**
- Other macOS versions (the 30 s may be specific to macOS 26), Intel Macs, Windows and Linux (unchanged code path; the darwin branch is the only new one).
- The shipped CLI start path itself. `host/cli/index.js start` always uses port 2308, `shutdownAll` runs `lsof ... kill -9` on that port, and a real host listens there on the development machine, so it was not started. The stop methods were replayed on a sandbox port against `node host/index.js` (what the CLI spawns), with the exact `lsof | xargs kill -9` line of `killProcessOnPort`. The CLI has no separate `stop` command (only `host-real.sh stop`: SIGTERM, then SIGKILL after 10 s, i.e. the "sigterm" row), and a tray or UI quit goes through the same `shutdownAll` (the "sigterm+kill9" row). Not run: closing the terminal window (SIGHUP to the CLI), a tray quit, a macOS shutdown or logout, a crash of the host.
- More than one display with a non-primary monitor. Earlier in the session, with the external 4K attached, `captureFull(monitor)` returned 3456x2234 for the built-in and 3840x2160 for the external, matching `Monitor.all()` (and `-D 1`, `-D 2` gave the same sizes), but only sizes were compared: pixel-level proof that `-D 2` shows the same screen as the second `Monitor` was not obtained. The external was disconnected before the final code ran, so the final code only ran on one display. How `isPrimary()` behaves on a pinned `Monitor` handle after a real change of the main display was not tested; the code does not depend on it (the fresh list decides) and a unit test pins that. Mirrored displays and hot-plugging were not tested.
- Screen Recording denied: not tested (it would need changing system settings). From general knowledge `screencapture` then returns the desktop without other apps' windows rather than an error, so no failure is raised and the image is not obviously blank; the code has no signal to detect that and does not try.
- The RAM disk on other setups: a Mac that restricts `hdiutil`/`mount` for non-admin users or an MDM policy (the PNG-on-disk path is covered by a stub test, never run for real), a very large display (a 6K frame is about 80 MB; two fit the 256 MB disk, a bigger one would fail the capture and count toward the per-display failure limit), a real second user trying to read the volume, and the memory pressure of the 256 MB on a Mac with little free RAM.
- The sweep identity rule was exercised with a fake `hdiutil`/`mount` world and with the real `hdiutil info -plist` output of this Mac (parser equality), and end to end only for the `kill9` row of the stop table (one real leftover, removed by the next start). Never run for real: another boot (reboot with the state file kept), a reused pid, a foreign `ram://` image that reuses the recorded device number (unit test only), two hosts of the same user at the same time.
- `hdiutil` or `mount` hanging for longer than the budgets (3 s per command, 2 s total in signal handlers) is covered by a unit test of the budget and by a real child that ignores SIGTERM (`spawnSync` killed with SIGKILL), not by a real hung `hdiutil`.
- Three mutants of the new tests stay green by design: the outer "stopping" checks before `grab` (it re-checks itself, so the outer ones are defence in depth), and "purge ignores the file owner" (needs a file owned by another user inside a directory owned by us; not creatable without root).
- The TMPDIR of a third kind (not `os.tmpdir()`, not `/private/tmp`) is not searched for leftovers.
- The host's CPU load on a busy screen beyond a changing area of the desktop, the phone-side experience over the relay, and a locked screen / display asleep.

## 2026-12-03 — Local Host restart

- Sent `SIGTERM` to the Host listening on `127.0.0.1:2308`. The existing supervisor started PID `228` in place of PID `60717`.
- Verified `/api/health` returned `ok`, all eight session IDs were preserved, and the PTY daemon remained at PID `13770`. Interactive terminal input was not part of the restart check.

## 2026-12-04 — Remote desktop as hardware video (macOS)

Wire format and rules: `shared/protocol.md` 11a-2. The tile path (previous section) is unchanged and stays the fallback.

- `host/native/desktop-stream` is a small Swift program: ScreenCaptureKit captures the display, VideoToolbox encodes it (HEVC or H.264, low-latency rate control), and it writes packets to stdout. One process serves all viewers (see the next section). It takes one-line JSON commands on stdin (`open`, `credit`, `key`, `tune`, `close`, each with the viewer's number) and ends when stdin closes. A picture is encoded only when the host gave it a credit, so a slow link drops pictures before they cost bandwidth.
- `host/features/remote/video/`: `startVideo.js` decides whether a viewer gets video, `CaptureProgram.js` runs the program, `VideoStreamer.js` is one viewer's stream, `VideoRateController.js` (pure) turns ack times into bitrate, size and frame rate, `videoPacket.js` reads the headers. Tunables: `REMOTE_CONFIG.video`.
- Build the program once per checkout: `(cd host/native/desktop-stream && swift build -c release)`. TAO.app carries its own copy in `Contents/Helpers/desktop-stream` and passes the path in `VIBE9_DESKTOP_STREAM`. Without the program, on Windows and Linux, and for the web client the host sends tiles as before.

Measured 2026-12-04 through a real sandboxed host on an M4 Max (macOS 26.6.2, main display 2992x1934, a window of scrolling text) with `shared/tools/remote-view-probe.mjs --video …`. The slow links are a local TCP proxy that limits the rate and adds delay. The probe acknowledges but does not draw. The rows for 0.6 and 0.3 Mbit/s and the second local one were measured after the changes from the review (small first picture); the others before them.

| Run | Pictures/s | Notes |
|---|---|---|
| Tiles, same content (`VIBE9_DESKTOP_STREAM=off`) | 3.2 | host CPU about 30 % |
| HEVC, local | 56.9 | 2271 kbit/s, capture to encoded 15 ms median, 18.4 ms p95, first picture after 544 ms |
| H.264, local | 56.8 | 3591 kbit/s |
| HEVC, acks 150 ms late | 56.5 | host CPU about 3.7 % |
| HEVC, 4 Mbit/s, 40 ms round trip | 52.8 | settles at 0.75 size, ack round trip 60 to 200 ms |
| HEVC, 1.5 Mbit/s, 100 ms round trip | 27.9 | settles at 0.4 size |
| HEVC, 0.6 Mbit/s, 120 ms round trip | 27.9 | first picture after 1.5 s (before: 2.8 s); settles at 0.4 size |
| HEVC, 0.3 Mbit/s, 120 ms round trip | 5.4 | below what this is made for (the lowest bitrate is 0.4 Mbit/s): first picture after 2.3 s (before: 5.7 s), pictures 0.3 to 1.2 s late |
| HEVC, local | 56.3 | first picture after 522 ms, full size from the second key frame on |
| HEVC, 30 Mbit/s dropping to 2 Mbit/s after 8 s, 50 ms round trip | 56.9 | this content needs only about 2.1 Mbit/s |

Verified:
- `node shared/tools/run-tests.mjs . host --files videoRate.test.mjs,videoStream.test.mjs`: the rate logic in a simulated link (11 checks); the streamer and the real socket handlers against fake programs (24 checks: numbering across restarts, a refused send, key-frame throttling, a lost display, quick display changes, a program that cannot be started, one that goes silent, "Stop Sharing", giving up, stop, the fallback conditions).
- `(cd host/native/desktop-stream && swift test)`: 7 tests.
- On a still screen ScreenCaptureKit keeps calling at the frame rate with "nothing changed" (measured on both displays). The program uses that: no call for 5 s while the display is awake means that capture has died. Its viewers are told, and the host opens a new one; the program itself goes on (since the next section). That path itself was not provoked.
- The whole host suite, run before the changes from the review: 122 of 144 files passed. `browserHostFeature` is flaky and passed when run again. The other 21 (`aiDaemonSession`, `aiHookSessionEnv`, `aiModels`, `aiTurnSpan`, `browserOneShot`, `browserOneShotLong`, `browserUse`, `browserUseCases`, `browserUseEval`, `claudeSessionState`, `codexRewind`, `mdnsResolver`, `opencodeAdapterCommands`, `opencodeGates`, `opencodeModels`, `opencodeModes`, `opencodeServerCommands`, `originGuard`, `pathGuard`, `portScan`, `proxySession`) fail on the commit before this change too. Web: 80 of 83, the three known ones. After the changes from the review the remote-desktop files were run again (6 files plus the two video ones, all pass), not the whole suite.

NOT verified:
- A phone, the relay, a real mobile network, and how the picture looks.
- The program started by a host that TAO.app started. Screen Recording permission belongs to the app that started the host, which is how `screencapture` already works; the measurements ran under a terminal that has the permission.
- Permission denied, a locked screen, display sleep, plugging a display in or out while streaming, Intel Macs, macOS 14 and 15.

## 2026-12-04 — One capture process for all viewers, and true colours

Seen in the iPhone simulator: the app sometimes got tiles instead of video, and black looked grey.

**Why tiles.** The first version started one capture program per viewer. The app asks twice when it connects (`remote` handlers ready), so the host started a program, ended it 90 ms later and started the next. Measured on macOS 26.6.2 with several copies of that program:

| What | Result |
|---|---|
| Two start within about 0.15 s of each other | both are refused ("connection interrupted", `SCStreamError -3801`) or never show anything |
| One ends (`stopCapture`) | takes 2 to 4 s. The program left after 1 s, the host killed it after 1.5 s |
| One starts while another ends | refused, or 2 to 4 s late |
| One goes away, ended properly or not | the others lose their capture too, some seconds later |
| The same things inside ONE process | no error, nobody else notices; a start waits while another capture ends |

During part of these runs macOS had its question "… is requesting to bypass the system private window picker" open on the screen, so how much of it comes from that is not known. The design below does not depend on it.

**Now.** One process for the computer. Each display is captured once, in the largest size and rate somebody wants. Every viewer has its own encoder, size, bitrate and credit; one that wants less gets the picture made smaller on the GPU. The capture goes on for 15 s after its last viewer left, without encoding or sending anything, so a phone that lost its connection or a person who switches displays has a picture at once. macOS shows its screen-recording sign for that time. The process ends 60 s after the last viewer. A repeated `start-streaming` goes on with the stream that runs.

Measured with the host's real `VideoStreamer` and `CaptureProgram` and the real program (first picture after the start, main display 2992x1934):

| What | ms |
|---|---|
| The very first viewer | 830 to 850 |
| The same phone back after 0 to 2.5 s, 6 times | 25 to 70 |
| A second device joins | 27 to 46 |
| Both leave and come back together, 3 times | 25 to 50 |
| Back exactly while macOS ends the capture | 1050 and 1860 |

No retry and no failure in any of them. Four viewers at once with four sizes and two codecs: each got its own size, and three of them leaving did not interrupt the fourth.

**Colours.** The capture and the encoder said "BT.709 curve". The two ends disagree about what that means for dark tones, and black (10 of 255) arrived as 21. They say sRGB now. One decoded picture against a screenshot of the same moment, flat areas only: white -0.4, light grey up to +5, dark grey and black -1 to -5. The old tiles show the display's own values as if they were sRGB, so they are more pale or more vivid than the screen, depending on the display.

**After the review** (one independent pass; all of it without capturing a screen):

| Found | Now |
|---|---|
| The program kept about 16 KB for every command it read: 947 MB after 60 000 commands | 3 MB. The reading loop frees what it read |
| On a still screen, a viewer whose quality went up kept the small picture for good | The larger one comes at once and is sharpened |
| A viewer that wants 30 pictures/s of a display captured at 60 got 57, half of them repeats (20: got 38) | 30.3 and 20.3, none twice, and the last state always arrives (`FramePacer`) |
| A viewer that waited in vain ended the program for another one that looked at a still screen | The host asks the program whether it is there (`ping`) and ends it only without an answer in 2 s |
| macOS refuses a capture for seconds after a host was restarted, and the host tried only once more | Three times over 4.8 s |
| A program that was refused the Screen Recording permission stayed for the next viewer, and may not notice that it was allowed since | The next viewer gets a new one |

The numbers come from the program's real reading loop, viewer, encoder and shrinker with pictures painted in memory (1600x1000, HEVC) behind a stand-in for the capture.

Then once with a real capture (one process, agreed with the person at the Mac; main display, ordinary desktop content, 46 s):

| What | Result |
|---|---|
| Three viewers that want 60, 30 and 20 pictures/s, 10 s | 23.7, 20.5 and 18.1/s (the screen did not change more often), no picture twice, no retry |
| A second and a third device join | 34 and 37 ms |
| Quality from `smooth` to `ultra` | 1256x812 to 2992x1934 after 81 ms |
| `ping` | answered |
| Memory before and after 3000 more commands | 42.6 and 42.7 MB |
| Back after 1.5 s | 32 ms |
| The process ends when stdin closes | 2.6 s, exit code 0 |
| **The very first picture** | **5.0 s** (830 to 850 ms in the runs before) |

The slow start has a reason in the system log: a phone was watching the same Mac through the old host at that moment, whose tiles come from `/usr/sbin/screencapture`. `SCShareableContent` took 4.0 s to answer. It went the other way too: that host's `screencapture` timed out or failed, on and off, until the phone left, 94 s after our process had ended. So **tiles and video at the same time on one Mac disturb each other**: a browser (always tiles) next to a phone with video is such a case. 5.0 s is inside the 7 s limit for the first picture, but not by much. Not solved yet.

Known and left as it is: when one viewer's picture size changes, the new encoder takes about 50 ms, and the other viewers wait for it.

**Verified:** `videoStream.test.mjs` (29 checks) and `videoRate.test.mjs` (11), `swift test` (9), and the Mac app builds, all after the review. Before the review: the measurements above, and the app in the iPhone simulator against a sandboxed host: five starts, every one on video (HEVC 2992x1934, 36 to 40 pictures/s, delay 33 to 38 ms). The two end-to-end measurements of the section before were not repeated.

**NOT verified:** a browser and a phone watching at the same time, two displays at once, "Stop Sharing" with the new program, a display that changes its resolution or goes away while streaming, and everything the section before lists.

**For whoever tests this next:** every process that captures counts as the app it was started from. Starting many of them from a terminal puts many of those macOS questions on the screen of the person who sits there. Ask first.

## 2026-12-04 — A working folder and branch per task

Roadmap item 2.1. Wire format: `shared/protocol.md` 10a. Code: `features/fileExplorer/taskWorktree.js` (new), the worktree events in `GitHandler.js`, the `git` field and the workspace of a new session in `SessionHandler.js`, `assignOrphanSessions` in `workspaceMigration.js` (`matchWorkspacePath` moved there from `terminalSocket.js`).

What the host guarantees when a folder is deleted, so that a client cannot lose work by mistake:

- Uncommitted changes go only with `force`, and only as many as the client says the person saw. Worktrees that an agent made inside the folder count too, also where git ignores them (`.claude/worktrees`).
- No commit is lost. A task branch is deleted only when all its commits are also on another branch, tag or remote; commits on no branch (a detached HEAD, an interrupted rebase) get a branch `tao/saved-…`. Submodule commits that were not pushed live in the folder only, so they count as changes.
- A refusal comes before the sessions inside are closed. It is checked once more after they ended.
- Files that git ignores (`.env`, `node_modules`) do go with the folder. The apps say so.

**Verified** (macOS, temp homes, real git): `host/test/taskWorktree.test.mjs` (17 checks, through the socket handlers where it matters: failing checkout, failing hook, detached HEAD, nested and locked worktrees, submodules, symlinked paths, a branch of the person's own), `workspaceMigration.test.mjs`, `gitRepoScan.test.mjs`, `jarvisTools.test.mjs`. `LiveHostTests/testAWorkingFolderForATaskAgainstTheRealHost` runs the whole way from the Swift client against a sandboxed host: make the folder, start a session in it, find it in the list with its branch and its project, be refused, delete. The whole host suite: 124 of 145 files pass, and the 21 that fail are exactly the known-red list (run before the last edit, which makes every path in a reply a real path; the four files above ran again after it).

**Known limits**

- A name without Latin letters becomes `task-MMDD`.
- Ignored files are not copied into the new folder, so a project that needs `.env` or `npm install` needs that again there.
- An agent started in terminal mode may ask whether it can trust the new folder.
- When the connection drops between making the folder and starting the session, the folder stays. It is in the list of working folders.
- A list entry of a worktree inside the folder that cannot be removed stays in git until `git worktree prune`.

**Not verified:** Windows and Linux, git older than the one on this Mac, repositories with git-lfs.

## 2026-12-04 — After the first run on a real iPhone: rate control over a relay, and Claude's own model list

The owner measured about 30 pictures/s and 250 ms on Wi-Fi, 20 pictures/s and 450 ms on 5G, both through the relay (`docs/roadmap.md`).

**Rate control** (`remote/video/VideoRateController.js`, `REMOTE_CONFIG.video.rate`):
- It took a delay that varies for a link that is too slow, and went down to the smallest picture and bitrate. Now the shortest wait of the last 400 ms and of at least the last 8 pictures counts. One wait above 500 ms is enough by itself.
- At most 16 pictures could be on the way, which is 37 pictures/s at 420 ms. Now 32.
- What is on the way is also limited to 700 KB, and the bitrate with it: otherwise a link that collapses on a long round trip would have made the viewer wait twice as long as before.

Simulated links, pictures that change all the time, the mean after 20 s:

| Link | Before | Now |
|---|---|---|
| 180 to 330 ms, 30 Mbit/s | 26 pictures/s, scale 0.4, 0.4 Mbit/s | 51 pictures/s, full size, 14 Mbit/s |
| 350 to 500 ms, 20 Mbit/s | 29 pictures/s | 54 pictures/s, scale 0.93 |
| 420 ms, steady | about 37 pictures/s | 59 pictures/s, full size |
| 180 to 330 ms, 5 small pictures/s (typing) | scale 0.4, 0.4 Mbit/s | full size |
| 450 ms, drops to 2 Mbit/s | worst delay 2.9 s | 2.5 s |

Known limit: when a link with a 450 ms round trip drops to 1 Mbit/s, the delay needs about 12 s to settle (6 s before); its worst value is a little lower than before (4.7 s instead of 5.5 s).

The host writes one line every 10 s into `agent.log` (`[remote] video: …`): pictures/s, data rate, picture scale, time to the ack, smallest round trip, queue; and the time from the start to the first confirmed picture.

**Claude models** (`ai/models.js`, `providerHealth.js`, `aiSocket.js`): the list was three old models in our code. Now the installed `claude` is asked: the `initialize` request of its stream-json mode answers with the models of the signed-in account. No message is sent, no hook or MCP server runs, no session is saved. The health monitor asks (at the start, then regularly); a conversation that opens reads the last answer and does not wait. Without an answer there is a built-in list of the four current models. Model names in `env` of `~/.claude/settings.json` (a gateway) stay the whole list.

**Verified:** `videoRate.test.mjs` (19 checks, the relay, typing and collapse cases are new), `videoStream.test.mjs`, `claudeModelCatalog.test.mjs` (8 checks with a fake CLI, new), `aiSocket`, `providerSwitch`, and every file whose name has `ai`, `claude`, `codex`, `provider`, `remote` or `video`: the 6 red ones (`aiDaemonSession`, `aiHookSessionEnv`, `aiModels`, `aiTurnSpan`, `claudeSessionState`, `codexRewind`) are on the known list, and `aiModels` fails in the same one of 12 checks without this change. The real `claude` on this Mac answered the handshake with 13 models. The whole host suite was not run again.

**Not verified:** the real relay and 5G (the numbers above are a simulation), and the host that runs on the owner's Mac, which does not have this version yet.

## 2026-12-04 — Direct connection from a phone

`transport/directLink.js` (the links), `DataChannelSocket.js` (a DataChannel as a Node stream), `stunProbe.js` (which STUN server answers, and on which network card when a proxy program owns the routes). Wire format and limits: `shared/protocol.md` 1b. `serverInfo.caps.direct` is there only when `node-datachannel` loads.

The streams go to an HTTP server of their own that knows nothing but WebSocket upgrades on `/socket.io/`. The address they carry is never a loopback one, so no check that trusts this computer lets them through.

**Verified**
- `host/test/directLink.test.mjs`: 15 tests with real DataChannels on this Mac.
- The whole host suite: 128 of 149 files passed. The other 21 are the known ones of the list above. It ran before the last changes from the review; the 15 files that use the changed code were run again afterwards and passed.
- On this Mac, where a proxy program owns the routes, asking STUN through the real network card gave the true public address.

**On a real iPhone** (0.1.51, owner's Mac): on the same Wi-Fi the link comes up (`here=host there=host`), 47 to 53 pictures/s, confirmed after about 15 ms. On 5G none of the attempts connected; reasons in `docs/roadmap.md`, third round. Since then a link that never connected logs which kinds of addresses both sides had, without the addresses (16 tests; the owner's Mac does not have this yet).

**Not verified:** a link over the internet, and Windows and Linux hosts. IPv6 is not going to be the answer for 5G (the owner's decision, `docs/roadmap.md`).

## 2026-12-04 — The way to the relay past a proxy program

The host times its way to the relay through and past a proxy program and takes the quicker one. How, and what was verified: `docs/relay-design.md`, "Which way the host dials". `stunProbe.js` uses the same lookup of real addresses (`lib/publicDns.js`), so the direct connection finds STUN servers when the proxy program fakes DNS.

**Verified:** `relayRoute` (11), `relayClient` (15), `directLink` (16) and `cloudConnect` pass. The owner's Mac runs it and chose the way past the proxy. The whole suite was not run again. **Not verified:** a phone on 5G.

## 2026-12-04 — Hole punch for devices on phone networks

`transport/holePunch.js` (the port, the packets, which ports to try), `direct:punch` in `directLink.js`, `askMappings` in `stunProbe.js`. Wire format and limits: `shared/protocol.md` 1b. `agent.log` gets one line per attempt: `punch ended: … (used, met after 146 packets)` or `(given up by the device, not met after 2048 packets)`.

It always uses the real network card when a proxy program owns the routes, also on a computer with IPv6.

**Verified**
- `host/test/directLink.test.mjs`: 23 tests, 7 of them for this. One finds a pair by probing and runs a link over exactly these two ports.
- Over the internet, with the Hong Kong server playing a device with 128 random ports (64 in one run) behind a firewall that lets in only who was asked first: 6 of 6 attempts met (after 122 to 756 packets where that was counted). Two went on to a WebRTC link through the real `DirectLinks` code: round trip 88 to 90 ms, 52 Mbit/s from home in the one that was measured.
- The whole way with the app's own code and a real sandboxed host, on one Mac: `VIBE_PUNCH_LAB=<address of a network card> node shared/tools/run-with-host.mjs --backend -- sh -c 'cd ios/VibeDirect && swift test --filter testAHolePunch'`. `shared/tools/punch-lab.mjs` makes the ordinary link impossible and keeps out what the host has not sent to. 3 of 3 after the last change, link up about 3 s after the start (2.5 s of it is the wait for the ordinary link), about 500 Mbit/s.
- The whole host suite, on the code as committed: 127 of 150 files passed. 21 of the other 23 are the known ones of the list above. `browserHostFeature` is the flaky one (2 of 3 when run again). `aiSocket` passed its 9 checks but its process had not ended after 90 s while the machine was busy; run again it passed 3 of 3.

**Not verified:** a real phone network, and what the carrier thinks of 128 new connections at once; other home routers; Windows and Linux hosts.

## 2026-12-04 — Video: a stall is not a slow link when the picture needs little

On the owner's 5G (fifth round) the picture needed about 0.4 Mbit/s, but the controller took the stalls of the network for a link that is too slow, went down to 0.4 to 1 Mbit/s, which also means 30 pictures a second, and needed 5 s of very even delay to rise. `VideoRateController.js`, `REMOTE_CONFIG.js` (`lowQueueShare`, `lightBitrate`, `lightIncrease`):

- When the usual picture is small for the bitrate, waits do not bring it below 2 Mbit/s, and it returns there within seconds. The size of the pictures decides, not what was sent: on a link that is really too slow little is sent too, but of pictures of full size.
- What counts as calm grows with the round trip.
- The smaller picture sizes of a preset need less for 60 pictures a second ("smooth" was held at 30 up to 1.95 of its 2 Mbit/s).

**Verified**
- `videoRate.test.mjs`: 26 tests, 7 of them new. The three "phone network that varies and stalls" tests fail with the old controller. The three "collapses to 500 / 600 / 800 kbps" tests are from the review, which found that a first version took such a link for a quiet picture (queue up to 2 s); the old and the final controller give the same there.
- In a simulation of round five the case with heavy jitter went from 25 to 28 pictures a second (cap 30) to about 45 to 51 (cap 60).
- The host test files with `video` or `remote` in their name: all pass. The whole suite was not run again.

**Not verified:** a phone on 5G. Where the real network differs from the simulated one is not known. Whether a hole punch itself disturbs the relayed picture is still open: there were dips around both attempts, and others without any.

## 2026-12-05 — The newest move counts, and a hole punch that finds its pair sooner

After the sixth round on the owner's 5G (direct connection up, about 50 pictures/s and 55 ms, but only after 84 s, and a dragged window behind the finger).

- **Moves** (`InputPipeline.js`, `MouseHandler.js`): a move less than 8 ms after the last one was dropped. On a phone network several arrive at once, so the oldest of them counted. Now the first acts at once and the newest one 8 ms later, always before a click, key or scroll that follows. On Windows the same with its 40 ms while dragging.
- **Hole punch** (`holePunch.js`, `transportConstants.js`): 4096 ports at 1000 a second, those near the seen ones mixed with random ones. The STUN server is chosen when a device is admitted and remembered for 5 minutes.
- **Log:** `drag: 180 moves, apart 17 ms (95%: 30, longest 80), 10% bunched` after each drag; `confirmed after 38 ms (95%: 120, least 30, queue 2)` for the video; `on the way: … packets arrived, 0.4% lost` from what the phone counts (`direct:stats`, punched links only); `punch ended: … met after 351 packets, 29 ports from the nearest one seen`. No positions and no port numbers.

**Verified**
- `remoteInputHandlers` (47 tests, 3 new), `directLink` (23), `videoRate` (26), and the files with `remote`, `video`, `nput` or `relay` in their name. The whole suite was not run again.
- Over the internet with the Hong Kong server as the device: 5 of 5 met, 158 to 875 ms after the first probe (256 and 128 ports).
- A simulated phone network that holds one move in ten back for about 40 ms: the pointer is 37 instead of 40 ms behind on average, 69 instead of 80 ms in the worst tenth. So this is not the whole difference to Wi-Fi.
- Two peers over a lossy relay on this Mac (30 ms round trip, 1.3 Mbit/s of pictures): half of them arrive within 19 ms without loss, 20 at 1 % and 50 at 3 %, where a tenth needs 170 ms and more. Other congestion control modules, a larger first window and no delayed acknowledgements made no clear difference.

**Not verified:** a phone on 5G, and whether it really loses packets; two full rounds (8192 ports) on small home routers; Windows.

## 2026-12-05 — A capture that falls silent again and again, but works in between

Seventh round, 18:58 to 19:05 UTC: the macOS capture service stopped calling five times in two and a half minutes, and `screencapture` timed out too. Each restart of the capture brought pictures back for 5 to 50 s, but after three restarts in a minute the video was given up and the viewer got tiles, which use the same service and showed next to nothing.

`VideoStreamer.js`, `REMOTE_CONFIG.js` (`goodRunMs`): a capture that went on showing pictures for 2 s does not count as one of the three restarts. One that shows a single picture per start, or none, is given up as before.

**Verified:** `videoStream.test.mjs`, 30 tests, one new with the three cases above.

**Not verified:** the real case. Why the service fell silent is not known; the display had just been off and on, and three simulators had played an animation for three hours (WindowServer at 94 % of a core).

## 2026-12-05 — Help for a small screen: what is under a click, where one types, which windows there are

Roadmap 1.6; wire in `shared/protocol.md` 11a-3.

- The capture program (`host/native/desktop-stream`) answers four new commands through macOS Accessibility: `hit` (the control at a point and its frame, or `unknown`), `typing` (watch the focused text field and its insertion point; one event per change), `windows` (front to back, TAO's own included and marked by bundle) and `show` (unminimise, raise, activate). New: `Sources/DesktopStreamCore/Assist.swift` (the pure parts: which element of a chain counts as the target, whether a caret frame is believable, window order), `Sources/desktop-stream/Assist.swift`.
- `video/CaptureProgram.js`: `ask(question, timeoutMs)` gives null when no program runs, it is late, or the process goes; `watchTyping(onPlace)` is repeated for a new process.
- `assist/DesktopAssist.js` turns the program's points of the whole desktop into percent of the shown display, and back. `ScreenHandler.js` adds `clickAtOnce` and `assist` to `screen-dimensions` (assist only while this viewer gets video and with the Accessibility permission) and answers `typing-watch`, `desktop-windows` and `desktop-show`. `MouseHandler.js` holds a click back as `click-withheld` when `smallest` says the control is too small (150 ms at most for the answer; none means click). `REMOTE_CONFIG.assist` has the times and the 30-point rule for apps that say nothing.
- Found on the way: `remoteSocket.js` told viewers about a changed Accessibility permission through `resourceManager.clients`, which does not exist, so nobody was ever told. It uses `activeClients` and the same `screen-dimensions` as everywhere now.
- `videoStream.test.mjs` had a test that failed now and then ("nobody loses a still screen"), already at the previous commit: the second fake capture process now shows a picture, 16 runs in a row passed.

- After the review (`ios-app.md`, same day): `desktop-show` goes through the input pipeline (`ScreenHandler` takes `options.pipeline`), `DesktopAssist.windows()` shares one listing under way, `smallTarget` answers `{ moved: true }` when the display changed meanwhile (the click is dropped), and the capture program refuses non-finite or absurd Accessibility frames (`CGRect.isUsable`) and gives each app 1 s for its window list.

**Verified:** `desktop-stream` release build without warnings, 14 tests (10 new in `AssistTests`); `remoteInputHandlers` (3 new tests: held-back clicks, a display changed while waiting, `desktop-show` in order behind a click that waits and `{shown: null}` for bad ids, one window listing for three questions; the ordering test fails when `desktop-show` is handled at once), `videoStream` (32 tests, 2 new), `remoteSocketCleanup`, `stage6` and all 6 files matching "remote" pass; eslint clean.

**Not verified:** the Accessibility answers of real apps (this terminal is not trusted for Accessibility), raising a window on a real Mac, and the host change on the running Mac (it takes effect at its next start).
