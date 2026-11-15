#!/bin/sh
# Update the deployed backend: upload the sources it needs, run its tests there, restart it.
# usage: shared/tools/deploy-backend.sh        env: DEPLOY_HOST (default root@47.242.80.180), DEPLOY_KEY (default ~/.ssh/9vibe_relay_ed25519)
# First-time server setup (Node, user, systemd, Caddy) is described in docs/backend-selfhost.md.
set -eu
HOST="${DEPLOY_HOST:-root@47.242.80.180}"
KEY="${DEPLOY_KEY:-$HOME/.ssh/9vibe_relay_ed25519}"
SSH="ssh -i $KEY -o IdentitiesOnly=yes -o PasswordAuthentication=no"
cd "$(dirname "$0")/../.."
rsync -azR --delete -e "$SSH" --exclude node_modules --exclude '*.sqlite*' --exclude '.DS_Store' \
  backend web/app/api web/shared web/migrations "$HOST:/opt/9vibe/app/"
$SSH "$HOST" 'chown -R root:root /opt/9vibe/app && chmod -R go-w /opt/9vibe/app &&
  sudo -u vibe env HOME=/var/lib/9vibe /opt/node/current/bin/node /opt/9vibe/app/backend/test/hardening.test.mjs 2>&1 | grep -E "^ℹ (pass|fail)" &&
  systemctl restart 9vibe-backend && sleep 2 && systemctl is-active 9vibe-backend && curl -fsS http://127.0.0.1:2310/api/health'
