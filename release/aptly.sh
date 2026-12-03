#!/bin/sh
# Run aptly (Debian's package, in Docker) on the pool on the external drive, as the calling user.
# Mounts: the aptly root, this folder (/release, read-only), the verified Taoci APT cache (/taoci-apt, read-only).
# Scratch files go to /aptly/work.
HERE=$(cd "$(dirname "$0")" && pwd)
. "$HERE/release.env"
exec docker run --rm -i -u "$(id -u):$(id -g)" -e HOME=/aptly/home \
  -v "$APTLY_ROOT:/aptly" -v "$HERE/aptly.conf:/etc/aptly.conf:ro" -v "$HERE:/release:ro" \
  -v "$TAOCI_APT_CACHE:/taoci-apt:ro" \
  taoci-aptly "$@"
