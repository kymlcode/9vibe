#!/bin/sh
# Run the iOS app in the simulator against a sandboxed REAL host, and save screenshots.
#   shared/tools/app-on-simulator.sh <simulatorUDID> <app bundle> <outDir> [lang]
# Debug builds read VIBE_DEV_* (ios/App/Sources/DevLaunch.swift): the app starts pointed at the host and types one
# command into the first terminal. Everything (host, its state, the simulator app data) is removed afterwards.
set -eu
SIM="${1:?simulator udid}"; APP="${2:?path to 9Vibe.app}"; OUT="${3:?output dir}"; LANGCODE="${4:-en}"
HERE="$(cd "$(dirname "$0")" && pwd)"
mkdir -p "$OUT"

xcrun simctl boot "$SIM" 2>/dev/null || true
xcrun simctl bootstatus "$SIM" -b >/dev/null 2>&1
xcrun simctl terminate "$SIM" cc.9vibe.ios 2>/dev/null || true
xcrun simctl uninstall "$SIM" cc.9vibe.ios 2>/dev/null || true      # no state from earlier runs
xcrun simctl install "$SIM" "$APP"

exec node "$HERE/run-with-host.mjs" -- sh -c '
  set -eu
  export SIMCTL_CHILD_VIBE_DEV_URL="$VIBE_HOST_URL"
  export SIMCTL_CHILD_VIBE_DEV_KEY="sk-abcd1234-qrstuvwx-$VIBE_TAIL"
  export SIMCTL_CHILD_VIBE_DEV_HOST_KEY="$VIBE_HOST_X25519"
  export SIMCTL_CHILD_VIBE_DEV_COMMAND="echo APP_E2E_\$((6*7)); uname -s"
  xcrun simctl launch --terminate-running-process "'"$SIM"'" cc.9vibe.ios -AppleLanguages "('"$LANGCODE"')" -AppleLocale "'"$LANGCODE"'" >/dev/null
  sleep 3
  xcrun simctl io "'"$SIM"'" screenshot "'"$OUT"'/1-waiting-or-connecting-'"$LANGCODE"'.png" >/dev/null 2>&1
  # The host asks its user: do what its own UI does.
  for i in 1 2 3 4 5 6 7 8 9 10; do
    P=$(curl -s "$VIBE_HOST_URL/api/device/pending" || true)
    SOCK=$(printf "%s" "$P" | node -e "let s=\"\";process.stdin.on(\"data\",d=>s+=d).on(\"end\",()=>{try{console.log((JSON.parse(s).pending||[])[0]?.socketId||\"\")}catch{console.log(\"\")}})")
    [ -n "$SOCK" ] && { curl -s -X POST -H "Content-Type: application/json" -d "{\"socketId\":\"$SOCK\"}" "$VIBE_HOST_URL/api/device/approve" >/dev/null; echo "approved pending device"; break; }
    sleep 1
  done
  sleep 5
  xcrun simctl io "'"$SIM"'" screenshot "'"$OUT"'/2-terminal-'"$LANGCODE"'.png" >/dev/null 2>&1
  echo "screenshots in '"$OUT"'"
'
