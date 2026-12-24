#!/usr/bin/env bash
# Fetch the Debian source of a package at the version the Taoci release ships, and unpack it.
#   build/fetch-source.sh <package>[=version] [--suite testing] [--out DIR]     (default DIR: ./<source>_<version>)
# <package> is a source or binary name; without a version it is the newest one in the release's suites, or in
# Debian testing with --suite testing.
# The source comes from Debian, or from snapshot.debian.org once Debian has moved on. Either way APT checks it
# against a Sources index signed by Debian (inside.sh, fetch_debian).
. "$(dirname "$0")/lib.sh"
WANT=""; OUT=""
while [ $# -gt 0 ]; do
  case "$1" in
    --out) OUT=${2:?--out needs a directory}; shift ;;
    --suite) SUITE=${2:?--suite needs testing or a release}; shift ;;
    -h|--help) sed -n '2,8p' "$0"; exit 0 ;;
    -*) die "unknown option $1" ;;
    *) [ -z "$WANT" ] || die "one package at a time"; WANT=$1 ;;
  esac
  shift
done
[ -n "$WANT" ] || die "usage: fetch-source.sh <package>[=version] [--suite testing] [--out DIR]"
ensure_image
if [ -n "$OUT" ]; then mkdir -p "$(dirname "$OUT")"; OUT=$(cd "$(dirname "$OUT")" && pwd)/${OUT##*/}; fi
TMP=$(mktemp -d "${OUT:-$PWD/source}.fetch.XXXXXX"); trap 'rm -rf "$TMP"' EXIT
in_container -v "$TMP":/out -- fetch "$WANT"
OUT=${OUT:-$PWD/$(cat "$TMP/.name")}; rm "$TMP/.name"
[ ! -e "$OUT" ] || rmdir "$OUT" 2>/dev/null || die "$OUT exists and is not empty"
mv "$TMP" "$OUT"; chmod 755 "$OUT"
echo "$OUT"; ls "$OUT"
