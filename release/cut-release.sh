#!/bin/sh
# Cut a Taoci release: freeze today's Debian testing plus Taoci's packages as release <version>
# and publish suites <version>, <version>-updates, <version>-security. Installed systems follow the alias
# (current*), which stays where it is: promote-release.sh moves it.
#   release/cut-release.sh 26.12
# Publishing happens on ari in $APTLY_ROOT/public, unsigned; push-signed.sh uploads each suite to R2 once
# taoci-apt CI has signed its Release. See RELEASES.md.
. "$(cd "$(dirname "$0")" && pwd)/lib.sh"
V=${1:?usage: cut-release.sh <version>}
case "$V" in [0-9][0-9].[0-9][0-9]) ;; *) echo "version must look like 26.12" >&2; exit 2 ;; esac
release_published "$V" && { echo "release $V already exists" >&2; exit 1; }
cd "$HERE"; docker build -q -t taoci-aptly . >/dev/null

if has snapshot "main-$V"; then
  log "snapshots for $V are there from an earlier try that was not published, publishing those"
else
  log "updating Debian $DEBIAN_SUITE mirrors and the Taoci repo"
  update_mirrors
  update_taoci_repo

  log "snapshots for $V"
  for c in $COMPONENTS; do ap1 snapshot create "deb-$c-$V" from mirror "deb-$c"; done
  ap1 snapshot create "taoci-$V" from repo taoci
  # Patched builds of Debian packages in $APTLY_ROOT/fixes: the higher version wins, so a newer Debian one ends the fix.
  base="deb-main-$V"
  if ls "$APTLY_ROOT"/fixes/*.deb >/dev/null 2>&1; then
    ! has repo fixes || ap1 repo drop -force fixes
    ap1 repo create -component main fixes >/dev/null
    ap1 repo add fixes /aptly/fixes
    ap1 snapshot create "fixes-$V" from repo fixes
    ap1 snapshot merge -latest "fixed-$V" "$base" "fixes-$V"
    base="fixed-$V"
  fi
  # Later snapshots win: Taoci's builds replace Debian's packages of the same name.
  ap1 snapshot merge "main-$V" "$base" "taoci-$V"
fi
publish_release "$V" "$V"
stage_for_signing
log "release $V published unsigned; push-signed.sh uploads it once CI has signed it. Next: promote-release.sh $V"
