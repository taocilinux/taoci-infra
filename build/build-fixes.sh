#!/usr/bin/env bash
# Build every package fix in fixes/ for the next Taoci release.
#   build/build-fixes.sh [--arch amd64|arm64] [--suite testing] [--out DIR] [source...]     (default DIR: ./out/fixes)
# fixes/<source>/fix.patch is a patch on the unpacked Debian source. Its header names the Debian version it applies
# to, optionally the only (architecture-dependent) packages wanted from the build, and why Taoci needs it. "Suite:
# release" builds it against the current release, for a package its users have to get before they upgrade. The patch
# adds the changelog entry with the +taociN version.
# The wanted .deb files go to DIR, the source package, .buildinfo, .changes and log to DIR/<source>/.
. "$(dirname "$0")/lib.sh"
OUT=out/fixes; SUITE=testing; WANT_ARCH=$ARCH; PICK=
while [ $# -gt 0 ]; do
  case "$1" in
    --arch) WANT_ARCH=${2:?--arch needs amd64 or arm64}; shift ;;
    --suite) SUITE=${2:?--suite needs testing or a release}; shift ;;
    --out) OUT=${2:?--out needs a directory}; shift ;;
    -h|--help) sed -n '2,9p' "$0"; exit 0 ;;
    -*) die "unknown option $1" ;;
    *) [ -f "$HERE/fixes/$1/fix.patch" ] || die "no fixes/$1/fix.patch"; PICK="$PICK $1" ;;
  esac
  shift
done
mkdir -p "$OUT"; OUT=$(cd "$OUT" && pwd)
W=$(mktemp -d "$OUT/.build.XXXXXX"); trap 'rm -rf "$W"' EXIT
for fix in "$HERE"/fixes/*/fix.patch; do
  src=$(basename "$(dirname "$fix")")
  case "${PICK:- $src} " in *" $src "*) ;; *) continue ;; esac
  ver=$(sed -n 's/^Debian-Version: //p' "$fix"); only=$(sed -n 's/^Only-Packages: //p' "$fix")
  suite=(--suite "$SUITE"); ! grep -qx 'Suite: release' "$fix" || suite=()
  "$HERE/fetch-source.sh" "$src=$ver" ${suite[@]+"${suite[@]}"} --out "$W/$src"
  tree=$(dirname "$(dirname "$(ls -d "$W/$src"/*/debian/changelog)")")
  patch -d "$tree" -p1 --forward < "$fix"
  "$HERE/build-package.sh" "$tree" --arch "$WANT_ARCH" ${suite[@]+"${suite[@]}"} ${only:+--arch-only} --out "$W/$src-out"
  for deb in $(awk '$2 ~ /\.deb$/ {print $2}' "$W/$src-out/SHA256SUMS"); do
    case " ${only:-${deb%%_*}} " in *" ${deb%%_*} "*) mv "$W/$src-out/$deb" "$OUT/" ;; esac
  done
  mkdir -p "$OUT/$src"
  find "$W/$src-out" -type f ! -name '*.deb' ! -name '*.udeb' ! -name SHA256SUMS -exec mv {} "$OUT/$src/" \;
  rm -rf "${W:?}/$src" "$W/$src-out"
done
ls "$OUT"
