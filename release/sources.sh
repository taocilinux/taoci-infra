#!/bin/sh
# Hourly: the source packages of the releases, at https://repo.taocilinux.org/source (suites <V>-source and
# current-source). sources.py finds and downloads them, taoci-apt CI signs the index like the other suites.
# It has its own folder, lock and upload, because the first one takes most of a day and refresh.sh must not wait.
#   SOURCES_BWLIMIT  upload limit for rclone (default 3500K a second, the home line has to serve the ISOs too)
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
. "$HERE/release.env"
. "$HERE/r2.sh"
export COMPONENTS DEBIAN_SUITE DEBIAN_MIRROR DEBIAN_KEYRING="$SOURCES_ROOT/debian.gpg"
log() { echo "$(date -Is) sources: $*"; }
py() { nice -n 15 ionice -c3 python3 "$HERE/sources.py" "$@"; }
mkdir -p "$SOURCES_ROOT"
exec 8>"$SOURCES_ROOT/.lock"; flock -n 8 || exit 0
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
pub="$APTLY_ROOT/public"
[ -s "$DEBIAN_KEYRING" ] || { docker run --rm taoci-aptly cat /usr/share/keyrings/debian-archive-keyring.gpg > "$tmp/k"; mv "$tmp/k" "$DEBIAN_KEYRING"; }

now=$(sed -n 's/^Codename: //p' "$pub/dists/$TAOCI_ALIAS/Release" 2>/dev/null || true)
for V in $(printf '%s\n' "$now" "$TAOCI_RELEASE" | sort -u); do
  # Only what users can download counts. While refresh.sh works, -security holds fixes it may take out again; its
  # signature is back once the final version is online.
  ready=1; for s in "$V" "$V-updates" "$V-security"; do good "$pub/dists/$s/InRelease" "$pub/dists/$s/Release" "$tmp" || ready=0; done
  if [ "$ready" = 1 ]; then
    sum=$(cat "$pub/dists/$V/Release" "$pub/dists/$V-updates/Release" "$pub/dists/$V-security/Release" | sha256sum | cut -c1-64)
    if [ "$sum" != "$(cat "$SOURCES_ROOT/.collected-$V" 2>/dev/null)" ]; then
      py collect "$SOURCES_ROOT" "$pub" "$V" && echo "$sum" > "$SOURCES_ROOT/.collected-$V" || log "$V: incomplete, trying again next hour"
    fi
  fi
  py index "$SOURCES_ROOT" "$V" "$V-source" $([ "$V" != "$now" ] || echo "$TAOCI_ALIAS-source")
done
for d in "$SOURCES_ROOT"/dists/*/; do
  cmp -s "$d/Release" "$SIGN_STAGE/$(basename "$d")/Release" && continue
  ( . "$HERE/lib.sh"; stage_for_signing ); break
done

r2_env
dst="r2:$R2_BUCKET/$SOURCES_R2_PATH"
# The packages first, 500 sources at a time, so an interrupted upload goes on where it was.
mkdir "$tmp/batch"
py pending "$SOURCES_ROOT" | awk -v d="$tmp/batch" '$1 != id {id = $1; n++} {print > (d "/" sprintf("%05d", (n - 1) / 500))}'
for b in "$tmp"/batch/*; do
  [ -f "$b" ] || break
  cut -d' ' -f2- "$b" > "$tmp/files"
  rclone copy "$SOURCES_ROOT" "$dst" --files-from-raw "$tmp/files" --no-traverse --size-only --transfers 12 --bwlimit "${SOURCES_BWLIMIT:-3500K}" -q
  cut -d' ' -f1 "$b" | sort -u | py uploaded "$SOURCES_ROOT"
  log "uploaded $(wc -l < "$tmp/files") file(s)"
done
# Then the indexes, each once CI has signed it, InRelease last.
new=0
for d in "$SOURCES_ROOT"/dists/*/; do
  d=${d%/}; s=${d##*/}
  signed "$d" "$tmp" || { log "$s waits for CI"; continue; }
  cmp -s "$d/InRelease" "$SOURCES_ROOT/.online-$s" && continue
  rclone sync "$d" "$dst/dists/$s" --checksum --header-upload "$nocache" --exclude index.html --exclude /InRelease --exclude /Release.gpg -q
  rclone copy "$d" "$dst/dists/$s" --checksum --header-upload "$nocache" --include /InRelease --include /Release.gpg -q
  cp "$d/InRelease" "$SOURCES_ROOT/.online-$s"; new=1; log "$s is online"
done
if [ "$new" = 1 ]; then
  pages="$HOME/repo/source-pages"; mkdir -p "$pages"
  python3 "$HOME/iso/web/mkindex.py" source "$SOURCES_ROOT" "$HOME/iso/web/assets" "$pages" >/dev/null
  rclone sync "$pages" "$dst" --checksum --header-upload "$nocache" --fast-list --transfers 32 --include index.html --include /listing.css -q
  rclone copy "$HERE/taoci-archive-keyring.gpg" "$dst/" --checksum -q
  log "folder pages are online"
fi
