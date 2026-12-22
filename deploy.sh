#!/bin/bash
# Install this repo's scripts on ari-mirror and rebuild the iso./repo. pages.
# Run as ari from the checkout (~/taoci-infra). Root-only files (iso/setup-iso-root.sh,
# iso/move-to-drive-root.sh) are copied but never run here: run them with sudo by hand.
set -euo pipefail
cd "$(dirname "$0")"
SITE_RAW=https://raw.githubusercontent.com/taocilinux/taocilinux.github.io/main
mkdir -p "$HOME/iso/web/assets" "$HOME/repo"
install -m 755 iso/*.sh "$HOME/iso/"
install -m 755 repo/*.sh "$HOME/repo/"
install -m 755 web/mkindex.py "$HOME/iso/web/"
install -m 644 web/template.html web/listing.css "$HOME/iso/web/"
# Site look comes from the main website, so a UI change there reaches iso. and repo. too.
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
for f in site.css assets/taoci-logo-full.svg assets/taoci-logo-full-on-dark.svg assets/favicon.svg assets/stars.svg; do
  curl -fsSL --retry 3 -o "$tmp/$(basename "$f")" "$SITE_RAW/$f"
done
cp "$tmp"/* "$HOME/iso/web/assets/"
crontab crontab.txt
[ -d /srv/iso ] && python3 "$HOME/iso/web/mkindex.py" iso /srv/iso "$HOME/iso/web/assets"
"$HOME/repo/r2-push.sh" >/dev/null 2>&1 || echo "deploy: r2-push failed" >&2
echo "$(date -Is) deployed $(git rev-parse --short HEAD), site $(cat .site-sha 2>/dev/null || echo ?)"
