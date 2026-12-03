#!/bin/bash
# Cron, every 5 minutes: redeploy when taoci-infra or the main website changes on GitHub.
# Pull only: nothing on ari-mirror listens for webhooks.
set -euo pipefail
cd "$(dirname "$0")"
exec 9>.deploy.lock; flock -n 9 || exit 0
git fetch -q origin main
site=$(git ls-remote https://github.com/taocilinux/taocilinux.github.io.git refs/heads/main | cut -c1-12)
if [ "$(git rev-parse HEAD)" != "$(git rev-parse origin/main)" ] || [ "$site" != "$(cat .site-sha 2>/dev/null)" ]; then
  git reset -q --hard origin/main
  echo "$site" > .site-sha
  ./deploy.sh
fi
