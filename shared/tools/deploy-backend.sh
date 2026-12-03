#!/bin/sh
# Update the deployed backend: upload to a staging tree, run its tests there, and only if they pass copy it live and restart.
# usage: shared/tools/deploy-backend.sh        env: DEPLOY_HOST (default root@47.242.80.180), DEPLOY_KEY (default ~/.ssh/9vibe_relay_ed25519)
# Uploads the working tree, not a commit. First-time server setup is in docs/backend-selfhost.md and backend/deploy/.
set -eu
HOST="${DEPLOY_HOST:-root@47.242.80.180}"
KEY="${DEPLOY_KEY:-$HOME/.ssh/9vibe_relay_ed25519}"
SSH="ssh -i $KEY -o IdentitiesOnly=yes -o PasswordAuthentication=no"
cd "$(dirname "$0")/../.."
$SSH "$HOST" 'mkdir -p /opt/9vibe/staging/backend /opt/9vibe/staging/web/app/api /opt/9vibe/staging/web/shared /opt/9vibe/staging/web/migrations && ln -sfn /opt/9vibe/app/node_modules /opt/9vibe/staging/node_modules && cp /opt/9vibe/app/package.json /opt/9vibe/staging/package.json'
for dir in backend web/app/api web/shared web/migrations; do
  rsync -rlt --delete -e "$SSH" --exclude node_modules --exclude '*.sqlite*' --exclude '.DS_Store' "$dir/" "$HOST:/opt/9vibe/staging/$dir/"
done
$SSH "$HOST" 'set -eu
  chown -R root:root /opt/9vibe/staging; chmod -R go-w /opt/9vibe/staging
  status=0
  for t in hardening relay vault auth cloudConnect; do
    out=$(sudo -u vibe env HOME=/var/lib/9vibe /opt/node/current/bin/node --test-timeout=60000 /opt/9vibe/staging/backend/test/$t.test.mjs 2>&1) && code=0 || code=$?
    echo "$t: $(echo "$out" | grep -E "^(ℹ|#) (pass|fail)" | tr "\n" " ")"
    [ "$code" -eq 0 ] || status=$code
  done
  if [ "$status" -ne 0 ]; then echo "tests FAILED on the server (exit $status): nothing was deployed" >&2; exit 1; fi
  for dir in backend web/app/api web/shared web/migrations; do rsync -a --delete /opt/9vibe/staging/$dir/ /opt/9vibe/app/$dir/; done
  chown -R root:root /opt/9vibe/app; chmod -R go-w /opt/9vibe/app
  systemctl restart 9vibe-backend; sleep 2
  systemctl is-active 9vibe-backend
  curl -fsS http://127.0.0.1:2310/api/health; echo'
