# Sourced by build-package.sh and fetch-source.sh. Not run on its own.
set -euo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
. "$HERE/../release/release.env"
die() { echo "${0##*/}: $*" >&2; exit 1; }
# One container engine per machine, building only its own architecture: an emulated build is slow and runs the
# test suite on something no user has.
case "$(uname -s)/$(uname -m)" in
  Linux/x86_64) ARCH=amd64; ENGINE=${TAOCI_DOCKER:-docker}; LIMITS=(); OWNER="$(id -u):$(id -g)" ;;
  Linux/aarch64) ARCH=arm64; ENGINE=${TAOCI_DOCKER:-docker}; LIMITS=(); OWNER="$(id -u):$(id -g)" ;;
  # Apple's container gives a VM one gigabyte unless told otherwise. Files it writes already belong to the caller.
  Darwin/arm64) ARCH=arm64; ENGINE=${TAOCI_CONTAINER:-container}; LIMITS=(-c "$(sysctl -n hw.ncpu)" -m "${TAOCI_BUILD_MEM:-8G}"); OWNER="" ;;
  *) die "builds run on Linux (Docker, amd64 or arm64) or Apple Silicon (container), not on $(uname -s) $(uname -m)" ;;
esac
SUITE=$TAOCI_RELEASE   # --suite testing: Debian testing, what the next release will be cut from
# The checksum in the tag makes an edited Dockerfile build a new image instead of reusing the old one.
ensure_image() {
  case "$SUITE" in testing|[0-9][0-9].[0-9][0-9]) ;; *) die "--suite is testing or a Taoci release, not '$SUITE'" ;; esac
  IMAGE="${TAOCI_BUILD_IMAGE:-taoci-build}:$SUITE-$(cksum < "$HERE/Dockerfile" | cut -d' ' -f1)"
  command -v "$ENGINE" >/dev/null || die "$ENGINE is not installed"
  [ "$(uname -s)" != Darwin ] || "$ENGINE" system status >/dev/null 2>&1 || die "start Apple's container service first: container system start"
  "$ENGINE" image inspect "$IMAGE" >/dev/null 2>&1 ||
    "$ENGINE" build -t "$IMAGE" --build-arg SUITE="$SUITE" --build-arg DEBIAN_SUITE="$DEBIAN_SUITE" -f "$HERE/Dockerfile" "$HERE/.."
}
# in_container [engine options] -- inside.sh arguments
in_container() {
  local opts=()
  while [ "$1" != -- ]; do opts+=("$1"); shift; done; shift
  # ${a[@]+...}: bash 3.2 on macOS calls an empty array unset
  "$ENGINE" run --rm ${LIMITS[@]+"${LIMITS[@]}"} ${opts[@]+"${opts[@]}"} -v "$HERE":/scripts:ro -e OWNER="$OWNER" \
    -e SUITE="$SUITE" -e DEBIAN_SUITE="$DEBIAN_SUITE" "$IMAGE" bash /scripts/inside.sh "$@"
}
