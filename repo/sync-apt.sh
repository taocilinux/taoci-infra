#!/bin/sh
# Publish the signed Taoci APT repo to R2 (repo.taocilinux.org/apt).
# Source: the repo built and signed by taocilinux/taoci-apt CI on GitHub Pages. No signing key on this machine:
# InRelease is checked against the published keyring and every index/package hash is verified before upload.
# http is fine for the fetch (apt-style: trust comes from the signature and hashes, not the transport).
set -eu
BASE=${TAOCI_APT_BASE:-http://taocilinux.org/taoci-apt}
CACHE=${TAOCI_APT_CACHE:-$HOME/repo/apt-cache}
REMOTE=${TAOCI_APT_REMOTE:-r2:taoci-repo/apt}
SUITES=${TAOCI_APT_SUITES:-forky trixie}
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
get() { curl -fsSL --retry 3 --create-dirs -o "$tmp/$1" "$BASE/$1"; }
for SUITE in $SUITES; do
  for f in taoci-archive-keyring.gpg taoci-archive-keyring.asc index.html dists/$SUITE/InRelease dists/$SUITE/Release dists/$SUITE/Release.gpg; do get "$f"; done
  gpgv --keyring "$tmp/taoci-archive-keyring.gpg" "$tmp/dists/$SUITE/InRelease" 2>/dev/null || { echo "sync-apt: InRelease signature does not verify; keeping the old copy" >&2; exit 1; }
  awk '/^SHA256:/{s=1;next} /^[^ ]/{s=0} s{print $3}' "$tmp/dists/$SUITE/Release" | while read -r f; do
      get "dists/$SUITE/$f" 2>/dev/null || true
  done
  ( cd "$tmp/dists/$SUITE" && awk '/^SHA256:/{s=1;next} /^[^ ]/{s=0} s && $2>0{print $1"  "$3}' Release | while read -r sum f; do [ -f "$f" ] && echo "$sum  $f"; done | sha256sum -c --quiet )
done
# Reuse a cached pool file only when its hash still matches the index.
find "$tmp/dists" -name Packages | xargs awk '/^Filename: /{f=$2} /^SHA256: /{print $2" "f}' | sort -u -k2,2 | while read -r h p; do
    if [ -f "$CACHE/$p" ] && [ "$(sha256sum < "$CACHE/$p" | cut -d" " -f1)" = "$h" ]; then
        mkdir -p "$tmp/$(dirname "$p")"; cp -p "$CACHE/$p" "$tmp/$p"
    else get "$p"; fi
done
find "$tmp/dists" -name Packages | xargs awk '/^Filename: /{f=$2} /^SHA256: /{print $2"  "f}' | (cd "$tmp" && sha256sum -c --quiet)
mkdir -p "$CACHE"
rsync -a --delete "$tmp/" "$CACHE/"
# Secondary mirror https://au.repo.taocilinux.org/apt (nginx on this host), when its folder exists.
MIRROR_ROOT=${MIRROR_ROOT:-/srv/mirrors/au-repo}
if [ -d "$MIRROR_ROOT" ] && [ -w "$MIRROR_ROOT" ]; then
  "$HOME/repo/mirror-local.sh" "$CACHE" "$MIRROR_ROOT/apt" || echo "sync-apt: local mirror update failed" >&2
fi
# Publish through r2-push.sh: styled listings (mkindex.py) + rclone sync of ~/repo/r2.
# The curl SigV4 uploader below stays as the fallback when rclone fails.
mkdir -p "$HOME/repo/r2/apt"
rsync -a --delete --exclude index.html "$CACHE/" "$HOME/repo/r2/apt/"
if "$HOME/repo/r2-push.sh"; then exit 0; fi
echo "sync-apt: r2-push.sh failed, using the curl uploader" >&2
# Upload with curl SigV4 (the packaged rclone 1.60 gets 501 from R2 on PUT). Credentials from ~/.r2-taoci, never echoed.
set -a; . "$HOME/.r2-taoci"; set +a
url() { printf '%s/%s/apt/%s' "$R2_ENDPOINT" "$R2_BUCKET" "$1"; }
s3() { curl -fsS --retry 3 --aws-sigv4 "aws:amz:auto:s3" --user "$AWS_ACCESS_KEY_ID:$AWS_SECRET_ACCESS_KEY" "$@"; }
put() {
    case "$1" in *.html) ct=text/html;; *.asc|*Release|*InRelease|*/Packages) ct=text/plain;; *.gz) ct=application/gzip;;
                 *.deb) ct=application/vnd.debian.binary-package;; *) ct=application/octet-stream;; esac
    case "$1" in pool/*) cc="public, max-age=31536000, immutable";; *) cc="no-cache";; esac   # indexes must never be served stale next to a new InRelease
    s3 -o /dev/null -H "Content-Type: $ct" -H "Cache-Control: $cc" -T "$CACHE/$1" "$(url "$1")"
}
cd "$CACHE"
state="$HOME/repo/apt-uploaded.sha256"; touch "$state"
find . -type f | sed 's#^\./##' | sort > "$tmp/local.list"
xargs sha256sum < "$tmp/local.list" > "$tmp/now.sha256"
# Order: packages, then indexes, then Release/InRelease last, so clients never see a Release naming missing files.
{ grep '^pool/' "$tmp/local.list"; grep -v '^pool/' "$tmp/local.list" | grep -v 'Release$\|Release\.gpg$'; grep 'Release$\|Release\.gpg$' "$tmp/local.list"; } |
while read -r f; do grep -qxF "$(grep "  $f\$" "$tmp/now.sha256")" "$state" || put "$f"; done
# Remove files that left the repo (in the previous upload state but gone now).
awk '{print $2}' "$state" | sort | comm -23 - "$tmp/local.list" | while read -r f; do s3 -o /dev/null -X DELETE "$(url "$f")"; done
cp "$tmp/now.sha256" "$state"

# Refresh the listing pages (index.html) for any new folders.
"$HOME/repo/r2-push.sh" >/dev/null 2>&1 || echo "r2-push failed" >&2
