# Sourced by the release scripts. Not run on its own.
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
. "$HERE/release.env"
log() { echo "$(date -Is) $*"; }
# publish update -skip-signing rewrites Release but leaves the signed InRelease/Release.gpg that push-signed.sh copied
# in, which now sign a different file: apt (installable.sh, the local mirror) then sees a hash mismatch. Drop them;
# push-signed.sh puts the CI signature of the new Release back.
drop_stale_sigs() {
  d="$APTLY_ROOT/public/dists/$1"
  [ -f "$d/InRelease" ] || [ -f "$d/Release.gpg" ] || return 0
  if ! { gpgv --keyring "$HERE/taoci-archive-keyring.gpg" --output - "$d/InRelease" 2>/dev/null | cmp -s - "$d/Release"; }; then
    rm -f "$d/InRelease" "$d/Release.gpg"
  fi
}
# aptly.sh runs docker with -i: without </dev/null each call would eat the rest of a `while read` loop's input,
# so only the first security fix (or Taoci package) of each run was ever checked in.
ap() { "$HERE/aptly.sh" aptly -config=/etc/aptly.conf "$@" </dev/null; }
# The last line of what an aptly command prints, or all of it when it fails. (`ap ... | tail -1` hides the failure.)
ap1() {
  out=$(ap "$@" 2>&1) || { printf '%s\n' "$out" >&2; return 1; }
  printf '%s\n' "$out" | tail -1
}
ax() { "$HERE/aptly.sh" "$@" </dev/null; }   # any command in the aptly container
mkdir -p "$APTLY_ROOT/work" "$APTLY_ROOT/home"
# One release job at a time (cut, refresh, push). LOCK_NOWAIT=1: leave quietly when another one runs.
exec 9>"$APTLY_ROOT/.lock"
flock ${LOCK_NOWAIT:+-n} 9 || { log "another release job is running"; exit 0; }
DEBKEY=-keyring=/usr/share/keyrings/debian-archive-keyring.gpg
EP=filesystem:taoci:.                     # publish endpoint: $APTLY_ROOT/public = https://repo.taocilinux.org/taoci
comps_csv() { echo "$COMPONENTS" | tr ' ' ','; }
has() { ap "$1" show "$2" >/dev/null 2>&1; }   # has mirror|repo|snapshot NAME
published() { ap publish list -raw 2>/dev/null | grep -q " $1$"; }
release_published() {   # V: all three suites are in the public tree
  for s in "$1" "$1-updates" "$1-security"; do [ -f "$APTLY_ROOT/public/dists/$s/Release" ] || return 1; done
}

# Debian mirrors, one per component (aptly snapshots carry no component, so each is published as its own).
update_mirrors() {
  for c in $COMPONENTS; do
    has mirror "deb-$c" || ap mirror create $DEBKEY -architectures="$ARCHS" "deb-$c" "$DEBIAN_MIRROR" "$DEBIAN_SUITE" "$c"
    ap mirror update $DEBKEY -max-tries=5 "deb-$c" | tail -1
    # Debian starts security support for testing only near its freeze: the mirror exists once the suite has the component.
    has mirror "debsec-$c" || ap mirror create $DEBKEY -architectures="$ARCHS" "debsec-$c" "$DEBIAN_SECURITY" "$DEBIAN_SUITE-security" "$c" \
      >/dev/null 2>&1 || continue
    ap mirror update $DEBKEY -max-tries=5 "debsec-$c" | tail -1
  done
}

# Taoci's own packages (kernel, taoci-base, Glaze, extras) from the verified copy of repo.taocilinux.org/apt (forky).
update_taoci_repo() {
  has repo taoci || ap repo create -comment "Taoci packages from repo.taocilinux.org/apt" -distribution "$DEBIAN_SUITE" -component main taoci
  ax sh -c 'cd /taoci-apt && for p in dists/'"$DEBIAN_SUITE"'/main/binary-*/Packages; do sed -n "s/^Filename: //p" "$p"; done | sort -u |
    sed "s#^#/taoci-apt/#" > /aptly/work/taoci-debs.txt'
  [ -s "$APTLY_ROOT/work/taoci-debs.txt" ] || { log "no Taoci packages in $TAOCI_APT_CACHE"; exit 1; }
  ax sh -c 'xargs aptly -config=/etc/aptly.conf repo add taoci < /aptly/work/taoci-debs.txt' | grep -v "^Loading\|already exists" || true
}

# Copy each published Release to the signing stage (iso.taocilinux.org/release-sign/<suite>/Release), with
# Release.sig: this host's staging key (OpenSSH, namespace taoci-release), which taoci-apt CI checks against
# keys/stage-allowed-signers before it signs with the archive key. SUITES lists the suites.
stage_for_signing() {
  key=${TAOCI_STAGE_KEY:-$HOME/.taoci-stage-key}
  [ -f "$key" ] || { log "no staging key $key"; exit 1; }
  tmp=$(mktemp -d "$SIGN_STAGE.new.XXXXXX"); suites=""
  for d in "$APTLY_ROOT"/public/dists/*/ "$SOURCES_ROOT"/dists/*/; do
    [ -d "$d" ] || continue
    # a cut that failed halfway leaves a folder without a Release; it must not stop the other suites' updates
    s=$(basename "$d"); [ -f "$d/Release" ] || { log "$s is not published, left out"; continue; }
    mkdir -p "$tmp/$s"; cp "$d/Release" "$tmp/$s/Release"
    ssh-keygen -q -Y sign -f "$key" -n taoci-release "$tmp/$s/Release"   # writes Release.sig
    suites="$suites$s
"
  done
  printf '%s' "$suites" > "$tmp/SUITES"
  for f in "$APTLY_ROOT"/work/HELD-*; do [ ! -f "$f" ] || cp "$f" "$tmp/"; done   # for taoci-infra's rebuild.yml
  chmod -R a+rX "$tmp"; rm -rf "$SIGN_STAGE.old"
  mv "$SIGN_STAGE" "$SIGN_STAGE.old" 2>/dev/null || true; mv "$tmp" "$SIGN_STAGE"; rm -rf "$SIGN_STAGE.old"
  log "staged for signing: $(tr '\n' ' ' < "$SIGN_STAGE/SUITES")"
}

# publish_release SUITE V: publish the snapshots of release V as SUITE, with SUITE-updates and SUITE-security from
# V's repos, replacing what is published under these names. SUITE is V itself, or the alias.
publish_release() {
  for s in "$1" "$1-updates" "$1-security"; do
    ! published "$s" || ap1 publish drop -skip-cleanup "$s" "$EP" || return 1
  done
  snaps="main-$2"; for c in $COMPONENTS; do [ "$c" = main ] || snaps="$snaps deb-$c-$2"; done
  ap1 publish snapshot -skip-signing -acquire-by-hash -component="$(comps_csv)" -architectures="$ARCHS" \
    -distribution="$1" -suite="$1" -codename="$2" -origin=Taoci -label="Taoci GNU/Linux" $snaps "$EP" || return 1
  for o in updates security; do
    repos=""; for c in $COMPONENTS; do
      has repo "$o-$2-$c" || ap1 repo create -component "$c" "$o-$2-$c" >/dev/null || return 1
      repos="$repos $o-$2-$c"
    done
    ap1 publish repo -skip-signing -acquire-by-hash -component="$(comps_csv)" -architectures="$ARCHS" \
      -distribution="$1-$o" -suite="$1-$o" -codename="$2-$o" -origin=Taoci -label="Taoci GNU/Linux" $repos "$EP" || return 1
  done
}
