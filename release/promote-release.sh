#!/bin/sh
# Give a cut release to every installed system: point the alias (current*) at it, after checking that a plain
# `apt upgrade` gets there from the release the alias points at now, for the ISO's packages and each desktop
# the installer offers.
#   release/promote-release.sh 27.06          check, then move the alias
#   release/promote-release.sh --check 27.06  check only
. "$(cd "$(dirname "$0")" && pwd)/lib.sh"
check=0; [ "${1:-}" = --check ] && { check=1; shift; }
V=${1:?usage: promote-release.sh [--check] <version>}
release_published "$V" || { echo "release $V is not published (cut-release.sh)" >&2; exit 1; }
cd "$HERE"; docker build -q -t taoci-aptly . >/dev/null
W="$APTLY_ROOT/work"
old=$(sed -n 's/^Codename: //p' "$APTLY_ROOT/public/dists/$TAOCI_ALIAS/Release" 2>/dev/null || true)
[ "$old" != "$V" ] || { log "$TAOCI_ALIAS is already $V"; exit 0; }

if [ -n "$old" ]; then
  docker run --rm -v "$(readlink -f "$ISO"):/iso:ro" taoci-aptly sh -c \
    'xorriso -osirrox on -indev /iso -extract /live/filesystem.packages /tmp/p >/dev/null 2>&1 && cat /tmp/p' > "$W/iso-packages.txt"
  [ -s "$W/iso-packages.txt" ] || { echo "no package list in $ISO" >&2; exit 1; }
  failed=""
  uc() { # NAME PACKAGES
    "$HERE/aptly.sh" python3 /release/upgrade_check.py "$old" "$V" --desktop "$2" < "$W/iso-packages.txt" > "$W/upgrade-$1.txt" 2>&1
  }
  log "upgrade check: $old to $V"
  uc glaze "" || failed=" glaze"
  cat "$W/upgrade-glaze.txt"
  while read -r name pkgs <&3; do
    case "$name" in ''|'#'*) continue ;; esac
    uc "$name" "$pkgs" || failed="$failed $name"
    echo "$name:"; cat "$W/upgrade-$name.txt"
  done 3< "$HERE/desktops"
  [ -z "$failed" ] || { log "not promoted, apt upgrade does not finish on:$failed"; exit 1; }
fi
[ "$check" = 0 ] || exit 0

if ! publish_release "$TAOCI_ALIAS" "$V"; then
  log "could not publish $V as $TAOCI_ALIAS${old:+, putting $old back}"
  [ -z "$old" ] || publish_release "$TAOCI_ALIAS" "$old"
  exit 1
fi
stage_for_signing
log "$TAOCI_ALIAS is now $V; systems get it with apt upgrade once push-signed.sh has uploaded it"
