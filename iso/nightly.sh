#!/bin/bash
# Nightly: build taocilinux/taoci-gnu-linux main and publish to iso.taocilinux.org.
# Skips when main has not changed since the last published build, or when
# another ISO build is running (shared docker volumes taoci-work/taoci-cargo).
set -euo pipefail
cd "$HOME/iso"
W=/srv/mirrors/build
exec 9>"$HOME/iso/.lock"; flock -n 9 || { echo "$(date -Is) another nightly is running"; exit 0; }
if pgrep -f "taoci-builder|build-iso.sh" >/dev/null; then echo "$(date -Is) an ISO build is already running; skip"; exit 0; fi
[ -d $W/src/.git ] || git clone -q https://github.com/taocilinux/taoci-gnu-linux.git $W/src
git -C $W/src fetch -q origin main && git -C $W/src reset -q --hard origin/main
head=$(git -C $W/src rev-parse --short HEAD)
[ "$(cat .last 2>/dev/null)" = "$head" ] && { echo "$(date -Is) main $head already published"; exit 0; }
rm -rf $W/out; mkdir -p $W/out
echo "$(date -Is) building $head"
TAOCI_OUT="$W/out" $W/src/build/x86/build-iso.sh
iso=$(ls $W/out/*.iso | head -1)
./publish.sh "$iso"
echo "$head" > .last
