#!/bin/sh
# Cut a Taoci release: freeze today's Debian testing plus Taoci's packages as release <version>
# and publish suites <version>, <version>-updates, <version>-security (and the alias, see --alias).
#   release/cut-release.sh 26.12            publish 26.12 (the alias stays where it is)
#   release/cut-release.sh --alias 26.12    publish 26.12 and point the alias (current*) at it
# Publishing happens on ari in $APTLY_ROOT/public, unsigned; push-signed.sh uploads each suite to R2 once
# taoci-apt CI has signed its Release. See RELEASES.md.
. "$(cd "$(dirname "$0")" && pwd)/lib.sh"
alias=0; [ "${1:-}" = --alias ] && { alias=1; shift; }
V=${1:?usage: cut-release.sh [--alias] <version>}
case "$V" in [0-9][0-9].[0-9][0-9]) ;; *) echo "version must look like 26.12" >&2; exit 2 ;; esac
has snapshot "main-$V" && { echo "release $V already exists" >&2; exit 1; }
cd "$HERE"; docker build -q -t taoci-aptly . >/dev/null

log "updating Debian $DEBIAN_SUITE mirrors and the Taoci repo"
update_mirrors
update_taoci_repo

log "snapshots for $V"
for c in $COMPONENTS; do ap snapshot create "deb-$c-$V" from mirror "deb-$c" | tail -1; done
ap snapshot create "taoci-$V" from repo taoci | tail -1
# Later snapshots win: Taoci's builds replace Debian's packages of the same name.
ap snapshot merge "main-$V" "deb-main-$V" "taoci-$V" | tail -1
snaps="main-$V"; for c in $COMPONENTS; do [ "$c" = main ] || snaps="$snaps deb-$c-$V"; done

# publish SUITE CODENAME: the release snapshots, and empty -updates/-security repos for it.
publish_release() {
  ap publish snapshot -skip-signing -acquire-by-hash -component="$(comps_csv)" -architectures="$ARCHS" \
    -distribution="$1" -suite="$1" -codename="$V" -origin=Taoci -label="Taoci GNU/Linux" $snaps "$EP" | tail -1
  for o in updates security; do
    repos=""; for c in $COMPONENTS; do
      has repo "$o-$V-$c" || ap repo create -component "$c" "$o-$V-$c" >/dev/null
      repos="$repos $o-$V-$c"
    done
    ap publish repo -skip-signing -acquire-by-hash -component="$(comps_csv)" -architectures="$ARCHS" \
      -distribution="$1-$o" -suite="$1-$o" -codename="$V-$o" -origin=Taoci -label="Taoci GNU/Linux" $repos "$EP" | tail -1
  done
}
publish_release "$V"
if [ "$alias" = 1 ]; then
  for s in "$TAOCI_ALIAS" "$TAOCI_ALIAS-updates" "$TAOCI_ALIAS-security"; do
    published "$s" && ap publish drop -skip-cleanup "$s" "$EP" | tail -1
  done
  publish_release "$TAOCI_ALIAS"
fi
stage_for_signing
log "release $V published unsigned; push-signed.sh uploads it once CI has signed it"
