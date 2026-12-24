#!/bin/bash
# Nightly: build taocilinux/taoci-gnu-linux (branch beta, the default) and publish to iso.taocilinux.org.
# Skips when the branch has not changed since the last published build, or when
# another ISO build is running (they share the docker work volume).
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
[ "$(cat .last 2>/dev/null)" = "$head" ] && { echo "$(date -Is) $BRANCH $head already published"; exit 0; }
rm -rf $W/out; mkdir -p $W/out
echo "$(date -Is) building $BRANCH $head"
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
echo "$head" > .last
