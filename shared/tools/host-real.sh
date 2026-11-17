#!/bin/sh
# Run the 9Vibe host FOR REAL on this Mac (your real HOME: the terminal on the phone is your own shell, with your own claude).
# This is NOT a sandbox. Only for the machine's owner, in their own Terminal window. Details: docs/host-real.md
#   shared/tools/host-real.sh            start the terminal UI (shows the pairing code, asks you to approve each new device)
#   shared/tools/host-real.sh stop       stop the host, its Vite, its Chrome, and LAST its terminal daemon (closes every phone terminal)
#   shared/tools/host-real.sh status     what of ours is running
# Never touches upstream 9remote (~/.9remote, port 2208, its cloudflared): every process is picked by its exact script path
# (and the node ones also by HOME in their environment), so sandboxed test hosts from this checkout are left alone too.
set -eu
REPO=$(cd "$(dirname "$0")/../.." && pwd -P)
HOME_REAL=$(cd "$HOME" && pwd -P)
STATE="$HOME_REAL/.9vibe"
PORT=2308         # host/lib/constants.js SERVER_PORT: at start the host kills the process listening on it
VITE_PORT=5173    # host/lib/constants.js VITE_DEV_PORT: the host UI is served through Vite (a checkout has no built UI)

# "pid role" for each process of ours. ps -A (not pgrep) so the shell's own ancestors count: it works from a phone terminal.
# Limits: paths with spaces and node started with extra flags are not recognised (the host does neither).
ours() {
  ps -A -o pid=,args= | awk -v repo="$REPO" -v state="$STATE" '
    function isnode(x) { return x ~ /(^|\/)node$/ }
    isnode($2) && $3 == repo "/host/cli/index.js"                              { print $1, "cli"; next }
    isnode($2) && $3 == repo "/host/index.js"                                  { print $1, "server"; next }
    isnode($2) && $3 == repo "/node_modules/.bin/vite" && $5 == repo "/host/vite.config.js" { print $1, "vite"; next }
    isnode($2) && index($3, state "/daemon/") == 1 && $3 ~ /\/ptyDaemon\.js$/  { print $1, "daemon"; next }
    $0 ~ /^ *[0-9]+ [^-]*(Chrome|Chromium|chrome|chromium)[^ ]* / {
      for (i = 3; i <= NF; i++) if (index($i, "--user-data-dir=" state "/browser-profiles/") == 1) { print $1, "browser"; next }
    }
  ' | while read -r pid role; do
    case "$role" in
      daemon|browser) echo "$pid $role" ;;   # their path is under our own state dir: no sandbox has it
      *) h=$(ps eww -o command= -p "$pid" 2>/dev/null | tr ' ' '\n' | sed -n 's/^HOME=//p' | head -1 | sed 's:/*$::')
         if [ -n "$h" ] && { [ "$h" = "${HOME%/}" ] || [ "$h" = "$HOME_REAL" ]; }; then echo "$pid $role"; fi ;;
    esac
  done
}
pids_of() { ours | awk -v want=" $* " 'index(want, " " $2 " ") {print $1}'; }   # pids_of cli server ...
show() { for p in "$@"; do ps -o pid=,command= -p "$p" 2>/dev/null | cut -c1-150; done; }
# The host's own process (CLI, server, Vite). The daemon and Chrome outlive it on purpose; a new host reattaches to the daemon.
host_pids() { pids_of cli server vite; }

# The host signals the pid in these files at start without checking what it is now: drop files that do not name ours.
clean_pid_files() {
  for f in "$STATE/pids/agent.pid" "$STATE/pids/cloudflared.pid" "$STATE/cloudflared.pid"; do
    [ -f "$f" ] || continue
    pid=$(tr -dc 0-9 < "$f")
    if [ -z "$pid" ] || ! ours | awk '{print $1}' | grep -qx "$pid"; then rm -f "$f"; echo "removed stale ${f#"$STATE"/} (pid ${pid:-none} is not ours)"; fi
  done
}

stop_these() {   # TERM, wait up to 10 s, KILL; prints survivors and returns 1 if any
  [ -n "$*" ] || return 0
  kill -TERM "$@" 2>/dev/null || true
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    alive=""; for p in "$@"; do kill -0 "$p" 2>/dev/null && alive="$alive $p"; done
    [ -z "$alive" ] && return 0; sleep 1
  done
  echo "still running after 10 s, forcing:"; show $alive; kill -KILL $alive 2>/dev/null || true; sleep 1
  left=""; for p in $alive; do kill -0 "$p" 2>/dev/null && left="$left $p"; done
  [ -z "$left" ] && return 0
  echo "NOT stopped:" >&2; show $left >&2; return 1
}

# Is this shell running inside our terminal daemon (a phone terminal)?
inside_daemon() {
  d=" $(pids_of daemon | tr '\n' ' ') "; p=$$
  while [ -n "$p" ] && [ "$p" -gt 1 ]; do case "$d" in *" $p "*) return 0 ;; esac; p=$(ps -o ppid= -p "$p" | tr -d ' '); done
  return 1
}

case "${1:-start}" in
  status)
    list=$(ours)
    if [ -z "$list" ]; then echo "nothing of ours is running"; else echo "$list" | while read -r pid role; do printf '%-8s ' "$role"; show "$pid"; done; fi
    exit 0 ;;
  stop)
    [ -z "$(ours)" ] && { echo "nothing of ours is running"; clean_pid_files; exit 0; }
    ours | sed 's/^/stopping /'
    status=0
    stop_these $(pids_of cli server vite browser) || status=1
    clean_pid_files
    daemon=$(pids_of daemon)
    if [ -n "$daemon" ] && inside_daemon; then
      echo "now stopping the terminal daemon: this terminal closes too; run '$0 status' afterwards from a Mac terminal to confirm"
      [ "$status" -eq 0 ] || echo "(see NOT stopped above)" >&2
      # Detached, so it finishes even though this shell dies with the daemon.
      nohup sh -c "kill -TERM $daemon; sleep 10; kill -KILL $daemon 2>/dev/null" >/dev/null 2>&1 &
      exit "$status"
    fi
    stop_these $daemon || status=1
    [ "$status" -eq 0 ] && echo "stopped"
    exit "$status" ;;
  start) ;;
  *) echo "usage: $0 [start|stop|status]" >&2; exit 2 ;;
esac

[ -t 0 ] || { echo "run this in a Terminal window: it asks you, at the keyboard, to approve each device" >&2; exit 2; }
[ -z "$(host_pids)" ] || { echo "9Vibe is already running (see: $0 status). Stop it first: $0 stop" >&2; exit 1; }
# A .env file fills in any variable that is not set (host/lib/loadEnv.js), which would undo the choices below.
for f in "$STATE/.env" "$REPO/host/.env"; do
  [ -f "$f" ] && { echo "refusing: $f exists and could override the settings this script fixes. Move it away first." >&2; exit 1; }
done
# The host kills whatever LISTENS on 2308 at start, and Vite needs 5173: refuse if something else listens there.
# Clients of 2308 (a browser tab on localhost:2308 still retrying) are harmless: the host kills listeners only.
busy=$(lsof -nP -iTCP:"$PORT" -sTCP:LISTEN -t 2>/dev/null || true; lsof -nP -iTCP:"$VITE_PORT" -sTCP:LISTEN -t 2>/dev/null || true)
if [ -n "$busy" ]; then
  echo "refusing: something else listens on port $PORT or $VITE_PORT (the host would kill it, or its UI cannot start):" >&2
  show $(echo "$busy" | sort -u) >&2; exit 1
fi
clean_pid_files
if [ -f "$STATE/config/settings.json" ] && grep -q '"autoApprove"[[:space:]]*:[[:space:]]*true' "$STATE/config/settings.json"; then
  echo "WARNING: auto-approve is ON: any device with a valid key gets in without asking you. Turn it off: menu > Manage Devices." >&2
fi
[ -n "$(pids_of daemon)" ] && echo "the terminal daemon from the last run is still up: open terminals come back"

cd "$REPO/host"
# Explicit values, not unset: an unset variable is what a .env file or a default would fill in.
#   no writes into other tools' configs, no self-update, our relay (not cloudflared), our backend, loopback only.
unset VIBE9_SIGNALING_DO_URL VIBE9_LOCAL_API_PORT VIBE9_BROWSER_PROFILES_DIR VIBE9_SESSION_ID VIBE9_DESKTOP MACHINE_ID_SALT NODE_OPTIONS PORT AGENT_DEBUG
export VIBE9_AUTO_INTEGRATIONS=0 VIBE9_AUTO_UPDATE=0 VIBE9_TUNNEL=relay VIBE9_HOME="$STATE"
export VIBE9_ENV=development VIBE9_BIND_HOST=127.0.0.1 VIBE9_WORKER_URL=https://9vibe.cc
exec node "$REPO/host/cli/index.js" tui
