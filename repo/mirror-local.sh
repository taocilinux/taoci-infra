#!/bin/sh
# Copy a signed APT tree into the mirror served at https://au.repo.taocilinux.org (nginx on this host),
# in the order apt needs: packages first, then indexes, InRelease/Release.gpg last, old packages removed last.
#   mirror-local.sh SRC DST [suite to keep as it is ...]
# Suites named after DST keep their current copy (not signed yet). MIRROR_LINK=1 hard-links files instead of
# copying (SRC and DST on one filesystem: the release pool costs no extra disk). KEEP_POOL=1 skips the final
# removal of packages that SRC no longer has. Modes are forced world-readable (nginx serves as www-data).
set -eu
src=${1%/}; dst=${2%/}; shift 2
[ -d "$src/dists" ] || { echo "mirror-local: $src has no dists/" >&2; exit 1; }
mkdir -p "$dst"
link=""; [ "${MIRROR_LINK:-0}" = 1 ] && link="--link-dest=$src"
ex=""; for s in "$@"; do ex="$ex --exclude=/$s/"; done
# shellcheck disable=SC2086  # $link and $ex are option lists
rsync -a --chmod=D755,F644 $link --exclude=/dists/ --exclude=index.html "$src/" "$dst/"
# shellcheck disable=SC2086
rsync -a --chmod=D755,F644 --checksum --delete $ex --exclude=InRelease --exclude=Release.gpg "$src/dists/" "$dst/dists/"
# shellcheck disable=SC2086
rsync -a --chmod=D755,F644 --checksum $ex --include='*/' --include=InRelease --include=Release.gpg --exclude='*' "$src/dists/" "$dst/dists/"
if [ "${KEEP_POOL:-0}" != 1 ]; then
  # shellcheck disable=SC2086
  rsync -a --chmod=D755,F644 --delete $link --exclude=/dists/ --exclude=index.html "$src/" "$dst/"
fi
