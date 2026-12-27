#!/bin/bash
# Nightly: build taocilinux/taoci-gnu-linux (branch beta, the default) and publish to iso.taocilinux.org.
# Skips when neither the branch nor the packages in the updates and security suites changed since the
# last published build, or when another ISO build is running (they share the docker work volume).
set -euo pipefail
cd "$HOME/iso"
mkdir -p logs
W=/srv/mirrors/build
BRANCH="${TAOCI_BRANCH:-beta}"
exec 9>"$HOME/iso/.lock"; flock -n 9 || { echo "$(date -Is) another nightly is running"; exit 0; }
# Ask docker, not pgrep: a leftover shell that only mentions build-iso.sh blocked this for days.
if [ -n "$(docker ps -q -f name=^taoci-work)" ]; then echo "$(date -Is) an ISO build is already running; skip"; exit 0; fi
[ -d $W/src/.git ] || git clone -q https://github.com/taocilinux/taoci-gnu-linux.git $W/src
git -C $W/src fetch -q origin "$BRANCH" && git -C $W/src reset -q --hard "origin/$BRANCH"
head=$(git -C $W/src rev-parse --short HEAD)
# The images take their packages from the archive, so a new kernel or security fix needs a new image too.
# Package lists only: the InRelease date changes at every refresh.
packages() {
  local s
  for s in current-updates current-security; do
    curl -fsS --retry 3 --max-time 60 "https://repo.taocilinux.org/taoci/dists/$s/InRelease" || return 1
  done | grep -E '^ [0-9a-f]{64} .*/binary-amd64/Packages$' | sha256sum | cut -c1-12
}
last_head="" last_packages=""
if [ -f .last ]; then read -r last_head last_packages < .last || true; fi
if ! packages=$(packages); then
  echo "$(date -Is) could not read the package lists, looking at the branch only"; packages=${last_packages:-unknown}
fi
if [ "$last_head $last_packages" = "$head $packages" ]; then
  echo "$(date -Is) $BRANCH $head with packages $packages already published"; exit 0
fi
rm -rf $W/out; mkdir -p $W/out
echo "$(date -Is) building $BRANCH $head with packages $packages"
# live-build's full log is in out/, which the retry and the next run wipe: keep the last 10 in logs/
keep_log() {
  mkdir -p logs
  [ -f $W/out/lb-build.log ] && cp $W/out/lb-build.log "logs/lb-$(date -u +%Y%m%dT%H%M)-$head-$1.log"
  ls -1t logs/lb-*.log 2>/dev/null | tail -n +11 | xargs -r rm -f --
}
# One retry: the build fetches repo.taocilinux.org/apt, which R2 can be mid-republish for a minute
# ("File has unexpected size"). A second failure is real and stops here.
export TAOCI_SQUASHFS_LEVEL=19 TAOCI_OUT="$W/out"   # slower to build than the default, about 8% smaller to download
build() {   # name [build-iso.sh option]
  local name=$1; shift
  if ! $W/src/build/x86/build-iso.sh "$@"; then
    keep_log "$name-1"
    echo "$(date -Is) $name build failed; retrying once in 10 minutes"
    sleep 600; rm -f $W/out/lb-build.log
    $W/src/build/x86/build-iso.sh "$@" || { keep_log "$name-2"; return 1; }
  fi
}
build full || exit 1
iso=$W/out/taoci-gnulinux-amd64.iso
# Boot it before anyone downloads it. A failed check keeps the previous build online and is tried again tomorrow.
if ! ./boot-check.sh "$iso" "$HOME/iso/logs/boot-latest.png"; then
  echo "$(date -Is) $BRANCH $head failed the boot check: not published ($iso)"; exit 1
fi
# The light image goes along when it is good. The full one does not wait for it.
light=$W/out/taoci-gnulinux-amd64-light.iso
if build light --light && ./boot-check.sh "$light" "$HOME/iso/logs/boot-latest-light.png"; then
  set -- "$iso" "$light"
else
  echo "$(date -Is) $BRANCH $head: no light image today"; set -- "$iso"
fi
./publish.sh "$@"
echo "$head $packages" > .last
