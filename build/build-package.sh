#!/usr/bin/env bash
# Build one Debian source package against the Taoci release, in a clean container.
#   build/build-package.sh <source folder or .dsc> [--arch amd64|arm64] [--suite testing] [--arch-only] [--out DIR]
# --suite testing builds against today's Debian testing instead, for a package that belongs in the next release.
# --arch-only leaves out the architecture-independent packages (Architecture: all), as every arm64 build does.
# A folder needs its .orig tarball next to it, as fetch-source.sh leaves it (native packages need none).
# amd64 builds in Docker on x86_64 Linux, arm64 in Apple's container on Apple Silicon.
#
# Two containers from the same image (Dockerfile: packages of that suite only). The first has a network: it
# checks the source and downloads the build dependencies. The second has none: it installs them and builds.
# Output in DIR (default ./out/<source>_<version>_<arch>): .deb files, the source package, .buildinfo, .changes, the
# log, and SHA256SUMS for taoci-gnu-linux packages/stage-set.sh.
# Environment: TAOCI_BUILD_JOBS (default: all cores), DEB_BUILD_OPTIONS (e.g. nocheck), TAOCI_BUILD_MEM (Mac, 8G).
. "$(dirname "$0")/lib.sh"
SRC=""; OUT=""; WANT_ARCH=$ARCH
# Architecture-independent packages are built on amd64 only: two builds would give two files with one name.
[ "$ARCH" = amd64 ] && BUILD=binary || BUILD=any
while [ $# -gt 0 ]; do
  case "$1" in
    --arch) WANT_ARCH=${2:?--arch needs amd64 or arm64}; shift ;;
    --arch-only) BUILD=any ;;
    --out) OUT=${2:?--out needs a directory}; shift ;;
    --suite) SUITE=${2:?--suite needs testing or a release}; shift ;;
    -h|--help) sed -n '2,15p' "$0"; exit 0 ;;
    -*) die "unknown option $1" ;;
    *) [ -z "$SRC" ] || die "one source at a time"; SRC=$1 ;;
  esac
  shift
done
[ -n "$SRC" ] || die "usage: build-package.sh <source folder or .dsc> [--arch amd64|arm64] [--suite testing] [--arch-only] [--out DIR]"
[ "$WANT_ARCH" = "$ARCH" ] || die "this machine builds $ARCH, run it on $([ "$ARCH" = amd64 ] && echo 'the Mac' || echo 'the build host') for $WANT_ARCH"
if [ -d "$SRC" ]; then
  SRC=$(cd "$SRC" && pwd); [ -f "$SRC/debian/changelog" ] || die "$SRC has no debian/changelog"
  read -r NAME VER < <(sed -n '1s/^\([^ ]*\) (\([^)]*\)).*/\1 \2/p' "$SRC/debian/changelog")
elif [ -f "$SRC" ] && [ "${SRC%.dsc}" != "$SRC" ]; then
  SRC=$(cd "$(dirname "$SRC")" && pwd)/${SRC##*/}
  NAME=$(sed -n 's/^Source: //p' "$SRC" | head -1); VER=$(sed -n 's/^Version: //p' "$SRC" | head -1)
else die "$SRC is neither a source folder nor a .dsc"; fi
case "$NAME" in ''|*[!a-z0-9.+-]*) die "bad source name '$NAME'" ;; esac
case "$VER" in ''|*[!A-Za-z0-9.+~:-]*) die "bad version '$VER'" ;; esac
FVER=${VER#*:}   # file names carry no epoch
OUT=${OUT:-$PWD/out/${NAME}_${FVER}_$ARCH}
mkdir -p "$OUT"; OUT=$(cd "$OUT" && pwd)
[ -z "$(ls -A "$OUT")" ] || die "$OUT is not empty"
ensure_image
WORK=$(mktemp -d "$OUT.work.XXXXXX"); trap 'rm -rf "$WORK"' EXIT
mkdir "$WORK/source"
tree=()
if [ -d "$SRC" ]; then
  tree=(-v "$SRC":/tree:ro)
  for f in "$(dirname "$SRC")/${NAME}_${FVER%-*}".orig*.tar.*; do [ ! -f "$f" ] || cp "$f" "$WORK/source/"; done
else
  cp "$SRC" "$WORK/source/"
  awk '/^Files:/{f=1;next} /^[^ ]/{f=0} f&&NF==3{print $3}' "$SRC" | while read -r f; do
    case "$f" in */*) die "bad file name $f in ${SRC##*/}" ;; esac
    cp "$(dirname "$SRC")/$f" "$WORK/source/"
  done
fi
{
  in_container ${tree[@]+"${tree[@]}"} -v "$WORK":/work -e BUILD="$BUILD" -- prepare "$NAME" "$VER"
  in_container --network none -v "$WORK":/work -v "$OUT":/out -e BUILD="$BUILD" -e JOBS="${TAOCI_BUILD_JOBS:-}" \
    -e DEB_BUILD_OPTIONS="${DEB_BUILD_OPTIONS:-}" -- build "$NAME" "$VER"
} 2>&1 | tee "$OUT/${NAME}_${FVER}_$ARCH.log"
echo "$OUT"
