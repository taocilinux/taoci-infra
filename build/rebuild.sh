#!/usr/bin/env bash
# Rebuild an unchanged Debian testing source for the current Taoci release, for a security fix that Debian built
# against newer libraries than the release has.
#   build/rebuild.sh <source>=<version> [--out DIR]     (default DIR: ./out/<source>)
# The result is <version>~<release>+taoci1. That sorts below Debian's version, so the next release replaces it.
# DIR gets what build-package.sh writes. It stays empty on arm64 for a source with only Architecture: all packages.
. "$(dirname "$0")/lib.sh"
WANT=""; OUT=""
while [ $# -gt 0 ]; do
  case "$1" in
    --out) OUT=${2:?--out needs a directory}; shift ;;
    -h|--help) sed -n '2,7p' "$0"; exit 0 ;;
    -*) die "unknown option $1" ;;
    *) [ -z "$WANT" ] || die "one source at a time"; WANT=$1 ;;
  esac
  shift
done
NAME=${WANT%%=*}; VER=${WANT#*=}
[ -n "$NAME" ] && [ "$NAME" != "$WANT" ] || die "usage: rebuild.sh <source>=<version> [--out DIR]"
OUT=${OUT:-out/$NAME}; mkdir -p "$OUT"; OUT=$(cd "$OUT" && pwd)
W=$(mktemp -d "$OUT.src.XXXXXX"); trap 'rm -rf "$W"' EXIT
"$HERE/fetch-source.sh" "$NAME=$VER" --suite testing --out "$W/src"
tree=$(dirname "$(dirname "$(ls -d "$W"/src/*/debian/changelog)")")
got=$(sed -n '1s/^\([^ ]*\) (\([^)]*\)).*/\1=\2/p' "$tree/debian/changelog")
[ "$got" = "$WANT" ] || die "asked for $WANT, got $got"
# they are published in main
! grep -qE '^Section: *(contrib|non-free|non-free-firmware)/' "$tree/debian/control" || die "$NAME is not in main"
if [ "$ARCH" = arm64 ] && grep -qx 'Architecture: all' "$W"/src/*.dsc; then
  echo "$NAME has only architecture-independent packages, amd64 builds them"; exit 0
fi
# The date is Debian's: the same source gives the same package on both machines.
{
  printf '%s (%s~%s+taoci1) unstable; urgency=medium\n\n  * Rebuild for Taoci %s, no source changes.\n\n' "$NAME" "$VER" "$SUITE" "$SUITE"
  printf ' -- Taoci GNU/Linux <noreply@taocilinux.org>  %s\n\n' "$(sed -n 's/^ -- .*>  //p' "$tree/debian/changelog" | head -1)"
  cat "$tree/debian/changelog"
} > "$W/changelog"
cat "$W/changelog" > "$tree/debian/changelog"
"$HERE/build-package.sh" "$tree" --out "$OUT"
