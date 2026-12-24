#!/bin/sh
# Hourly: fetch the signatures taoci-apt CI made for the staged Release files, check each one against the
# Release published here and the Taoci archive key (kept in this folder; the private key never comes here),
# then upload the release tree to R2 (https://repo.taocilinux.org/taoci). A suite whose Release changed but is
# not signed yet keeps its previous, signed copy on R2.
LOCK_NOWAIT=1
. "$(cd "$(dirname "$0")" && pwd)/lib.sh"
pub="$APTLY_ROOT/public"
[ -d "$pub/dists" ] || exit 0
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
key="$HERE/taoci-archive-keyring.gpg"
signed=""; pending=""
# good SIG RELEASE: SIG (InRelease, or Release.gpg with RELEASE) is a valid Taoci signature of exactly RELEASE.
good() {
  if [ "${1##*/}" = InRelease ]; then
    gpgv --keyring "$key" --output "$tmp/inline" "$1" 2>/dev/null && cmp -s "$tmp/inline" "$2"
  else gpgv --keyring "$key" "$1" "$2" 2>/dev/null; fi
}
for d in "$pub"/dists/*/; do
  s=$(basename "$d"); d=${d%/}
  # Signatures already in place for this Release (a re-signed copy would only change the timestamp).
  if good "$d/InRelease" "$d/Release" && good "$d/Release.gpg" "$d/Release"; then signed="$signed $s"; continue; fi
  mkdir -p "$tmp/$s"
  if curl -fsSL --retry 3 -o "$tmp/$s/InRelease" "$SIGN_BASE/$s/InRelease" &&
     curl -fsSL --retry 3 -o "$tmp/$s/Release.gpg" "$SIGN_BASE/$s/Release.gpg" &&
     good "$tmp/$s/InRelease" "$d/Release" && good "$tmp/$s/Release.gpg" "$d/Release"; then
    cp "$tmp/$s/InRelease" "$tmp/$s/Release.gpg" "$d/"
    signed="$signed $s"
  else
    pending="$pending $s"
  fi
done
[ -n "$signed" ] || { log "push-signed: nothing signed yet (pending:$pending)"; exit 0; }

# Secondary mirror https://au.repo.taocilinux.org/taoci (nginx here), same order and same pending suites as R2.
cp "$HERE/taoci-archive-keyring.gpg" "$pub/"
if [ -d "$MIRROR_ROOT" ] && [ -w "$MIRROR_ROOT" ]; then
  # shellcheck disable=SC2086  # $pending is a list of suite names
  MIRROR_LINK=1 KEEP_POOL=$([ -n "$pending" ] && echo 1 || echo 0) "$HOME/repo/mirror-local.sh" "$pub" "$MIRROR_ROOT/taoci" $pending ||
    log "push-signed: local mirror update failed"
fi

set -a; . "$HOME/.r2-taoci"; set +a
# NO_HEAD: after each upload rclone 1.60 asks for the new version by its id, R2 answers 501, and a good upload counted as failed.
export RCLONE_CONFIG_R2_TYPE=s3 RCLONE_CONFIG_R2_PROVIDER=Cloudflare \
  RCLONE_CONFIG_R2_ACCESS_KEY_ID="$AWS_ACCESS_KEY_ID" RCLONE_CONFIG_R2_SECRET_ACCESS_KEY="$AWS_SECRET_ACCESS_KEY" \
  RCLONE_CONFIG_R2_ENDPOINT="$R2_ENDPOINT" RCLONE_CONFIG_R2_NO_CHECK_BUCKET=true RCLONE_CONFIG_R2_NO_HEAD=true
dst="r2:$R2_BUCKET/$R2_PATH"
ex=""; for s in $pending; do ex="$ex --exclude /$s/**"; done
# Packages first, then the indexes that point at them; old packages go only when every suite is signed.
# Pool files never change once written (the name carries package, version and arch, and the indexes pin their
# hashes), so name and size are enough: --checksum re-read all 170 GB every run, took over an hour and kept the
# release lock away from refresh.sh.
rclone copy "$pub/pool" "$dst/pool" --size-only --fast-list --transfers 16 -q
rclone copy "$pub/taoci-archive-keyring.gpg" "$dst/" --checksum -q
# Cloudflare keeps .gz and .bz2 for four hours unless told otherwise, so Packages.gz stayed old next to a new
# InRelease. apt reads by-hash and never noticed, debootstrap and mirrors would get a hash mismatch.
nocache="Cache-Control: no-cache"
# InRelease last within each suite, so a client never sees a signature for indexes that are not there yet.
rclone sync "$pub/dists" "$dst/dists" --checksum --header-upload "$nocache" --fast-list $ex --exclude index.html --exclude "*/InRelease" --exclude "*/Release.gpg" -q
for s in $signed; do
  rclone copy "$pub/dists/$s" "$dst/dists/$s" --checksum --header-upload "$nocache" --include "/InRelease" --include "/Release.gpg" -q
done
[ -z "$pending" ] && rclone sync "$pub/pool" "$dst/pool" --size-only --fast-list --exclude index.html -q
# Folder pages, so the release can be browsed. R2 lists no folders by itself. Only when every suite is signed, so the
# pages match what is online. The marker is gone while an upload is due, so a failed one is tried again.
if [ -z "$pending" ]; then
  # on the SSD: 41,000 small files take an hour to compare on the external disk
  pages="$HOME/repo/taoci-pages"
  mkdir -p "$pages"
  n=$(python3 "$HOME/iso/web/mkindex.py" taoci "$pub" "$HOME/iso/web/assets" "$pages") || n=failed
  case "$n" in 0) ;; failed) log "push-signed: folder pages failed" ;; *) rm -f "$pages.uploaded" ;; esac
  if [ "$n" != failed ] && [ ! -e "$pages.uploaded" ]; then
    rclone sync "$pages" "$dst" --checksum --header-upload "$nocache" --fast-list --transfers 32 --include index.html --include /listing.css -q &&
      touch "$pages.uploaded" && log "push-signed: $n folder page(s) changed"
  fi
fi
log "push-signed: uploaded$signed${pending:+ (waiting for CI:$pending)}"
