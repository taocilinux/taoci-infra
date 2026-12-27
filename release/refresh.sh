#!/bin/sh
# Daily: bring the current release's -security and -updates suites up to date, then stage for signing.
#   -security: Debian security fixes. Debian testing has no security suite for most of its cycle, so fixes
#     are taken from testing itself: for each CVE the Debian security tracker marks resolved in testing at a
#     version newer than the release's, that source's binaries come from today's testing mirror. A binary apt
#     cannot install from the release's own suites (it needs newer libraries) is held back and logged. Once
#     Debian publishes <testing>-security, everything in it is added too.
#   -updates: Taoci's own packages (kernel, taoci-base, Glaze, extras) newer than the release's.
# Without an argument: the release installed systems follow (the alias) and TAOCI_RELEASE. They differ between
# cutting a release and promoting it, and both need their fixes then.
if [ $# = 0 ]; then
  . "$(cd "$(dirname "$0")" && pwd)/release.env"
  now=$(sed -n 's/^Codename: //p' "$APTLY_ROOT/public/dists/$TAOCI_ALIAS/Release" 2>/dev/null)
  rc=0
  for v in $(printf '%s\n' "$now" "$TAOCI_RELEASE" | sort -u); do "$0" "$v" || rc=1; done
  exit $rc
fi
. "$(cd "$(dirname "$0")" && pwd)/lib.sh"
V=$1
has snapshot "main-$V" || { echo "release $V not cut (cut-release.sh)" >&2; exit 1; }
cd "$HERE"; docker build -q -t taoci-aptly . >/dev/null
W="$APTLY_ROOT/work"
log "refresh $V: mirrors"
update_mirrors
update_taoci_repo
pub="$APTLY_ROOT/public/dists"

# --- -updates: every Taoci package newer than the release's copy (or new since the release)
ap repo search -format='{{.Package}} {{.Version}} {{.Architecture}}' taoci 'Name' > "$W/taoci-now.txt" 2>/dev/null || true
ap snapshot search -format='{{.Package}} {{.Version}} {{.Architecture}}' "taoci-$V" 'Name' > "$W/taoci-rel.txt" 2>/dev/null || true
n=0
while read -r p v a; do
  # taoci-base carries the release number (os-release). The one of the next release is published before that release
  # is cut, and this release must not turn into it.
  if [ "$p" = taoci-base ] && dpkg --compare-versions "${v%-*}" gt "$V"; then
    log "updates: taoci-base $v belongs to a later release, not for $V"; continue
  fi
  old=$(awk -v p="$p" -v a="$a" '$1==p && $3==a {print $2}' "$W/taoci-rel.txt" | head -1)
  if [ -z "$old" ] || dpkg --compare-versions "$v" gt "$old"; then
    ap repo copy taoci "updates-$V-main" "Name (= $p), Version (= $v), \$Architecture (= $a)" >/dev/null && n=$((n+1))
  fi
done < "$W/taoci-now.txt"
log "updates: $n Taoci package(s) checked in"

# by_source FILE COMMAND...: one aptly command for all the "<source> <relation> <version>" lines of FILE. Every aptly run
# opens the database on the slow disk again: one run per source and component took four minutes a source.
by_source() {
  f=$1; shift
  [ -s "$f" ] || return 0
  while read -r src rel ver; do set -- "$@" "\$Source ($src), \$SourceVersion ($rel $ver)"; done < "$f"
  ap "$@"
}
# --- -security from Debian testing, by the security tracker
curl -fsSL --retry 3 -o "$W/tracker.json.new" https://security-tracker.debian.org/tracker/data/json && mv "$W/tracker.json.new" "$W/tracker.json"
pk=""; for s in "$V" "$V-updates" "$V-security"; do for f in "$pub/$s"/*/binary-amd64/Packages; do [ -f "$f" ] && pk="$pk /aptly/public/dists/${f#"$pub/"}"; done; done
ax python3 /release/security.py /aptly/work/tracker.json "$DEBIAN_SUITE" $pk > "$W/security-wanted.txt"
log "security: $(wc -l < "$W/security-wanted.txt") source package(s) have newer fixes in $DEBIAN_SUITE"
sed 's/^/  /' "$W/security-wanted.txt"
# The tracker gives source versions, and a binary can have its own: samba 2:4.25.4 builds libldb2 2:2.11.0+samba4.25.4.
# Asking for Version left those out, and samba was held back for weeks because its own libraries were missing.
awk '{print $1, ">=", $2}' "$W/security-wanted.txt" > "$W/security-take.txt"
# what companions.txt brings along with a source that has a fix
awk 'NR == FNR {fix[$1]; next} !/^#/ && $1 in fix {print $2, "=", $3}' "$W/security-wanted.txt" "$HERE/companions.txt" > "$W/security-along.txt"
sed 's/^/  comes along: /' "$W/security-along.txt"
cat "$W/security-along.txt" >> "$W/security-take.txt"
taken=0
for c in $COMPONENTS; do
  by_source "$W/security-take.txt" repo import "deb-$c" "security-$V-$c" > "$W/import.txt"
  taken=$((taken + $(grep -c ' imported$' "$W/import.txt" || true)))
done
# fixes that did not install on the release, rebuilt for it by .github/workflows/rebuild.yml
if "$HERE/rebuilds.sh" "$V" "$W/rebuilds" && [ -n "$(ls "$W/rebuilds/debs" 2>/dev/null)" ]; then
  ap repo add "security-$V-main" /aptly/work/rebuilds/debs | grep -c "added$" | sed "s/$/ rebuilt package(s) checked in/" || true
fi
for c in $COMPONENTS; do
  has mirror "debsec-$c" && ap repo import "debsec-$c" "security-$V-$c" 'Name' >/dev/null 2>&1 || true
done
log "security: $taken package(s) checked in"

# A fix built against newer libraries than the release has cannot be installed on 26.12: hold it back (remove it
# from -security again) and say so. It is tried again every day, and goes in once its dependencies are in.
# Holding back works on the whole source package: dropping one binary (libasound2-data) while keeping its siblings
# (libasound2t64, which needs the new data) leaves the suite uninstallable and broke every ISO build from 2026-12-06.
# Repeated until a pass holds nothing: holding ffmpeg back takes libavcodec63 away from qt6-multimedia and freerdp3,
# which passed while it was there. One pass left both in, and KDE and GNOME uninstallable.
security_have() {
  for c in $COMPONENTS; do
    ap repo search -format='{{.Package}} {{.Version}} {{.Architecture}} {{.Source}}' "security-$V-$c" 'Name' 2>/dev/null || true
  done
}
pass=0; : > "$W/HELD-$V.new"; : > "$W/security-tried.txt"
while :; do
  pass=$((pass+1))
  ap publish update -skip-signing "$V-security" "$EP" >/dev/null; drop_stale_sigs "$V-security"
  security_have > "$W/security-have.txt"
  [ -s "$W/security-have.txt" ] || break
  ax sh /release/installable.sh "$V" /aptly/work/security-have.txt "$COMPONENTS" "$ARCHS" > "$W/security-held.txt"
  if [ ! -s "$W/security-held.txt" ]; then
    # Everything in -security installs. Now the other way round: libzstd 1.6 is fine, but python3-zstandard of the
    # release wants 1.5. Testing has a build that fits, unless it needs something newer itself; then the next pass
    # takes it out again, and it is only named here.
    ax python3 /release/rdeps.py /aptly/public/dists "$V" "$COMPONENTS" "$ARCHS" > "$W/security-breaks.txt"
    while read -r action src why; do
      if grep -qxF "$src" "$W/security-tried.txt"; then log "security: still broken by a fix: $why"; continue; fi
      echo "$src" >> "$W/security-tried.txt"
      for c in $COMPONENTS; do
        if [ "$action" = drop ]; then ap repo remove "security-$V-$c" "\$Source ($src)" >/dev/null 2>&1 || true
        elif ap mirror search "deb-$c" "\$Source ($src)" >/dev/null 2>&1; then
          ap repo import "deb-$c" "security-$V-$c" "\$Source ($src)" >/dev/null
        fi
      done
      log "security: $action $src: $why"
    done < "$W/security-breaks.txt"
    security_have | cmp -s - "$W/security-have.txt" && break
    continue
  fi
  if [ "$pass" -gt 10 ]; then
    log "security: packages still not installable after $((pass-1)) passes, not staging: $(cut -d' ' -f1 "$W/security-held.txt" | sort -u | tr '\n' ' ')"
    exit 1
  fi
  # installable.sh passes the source (4th field) through: aptly prints "<no value>" for a package built from a
  # source of the same name and version, and "name (version)" when the source's version differs (a binNMU, libldb2)
  while read -r p v a src; do
    case "$src" in *" ("*")") v=${src##*\(}; v=${v%\)};; esac
    src=${src%% *}; case "$src" in ""|"<no") src=$p;; esac
    echo "$src $v"
  done < "$W/security-held.txt" | sort -u > "$W/security-out.txt"
  awk '{print $1, "=", $2}' "$W/security-out.txt" > "$W/security-remove.txt"
  for c in $COMPONENTS; do by_source "$W/security-remove.txt" repo remove "security-$V-$c" >/dev/null; done
  while read -r src v; do
    case "$v" in *taoci*) ;; *) echo "$src $v" >> "$W/HELD-$V.new" ;; esac
    log "security: held back source $src $v and all its packages (pass $pass): some of them need packages that are not in $V"
  done < "$W/security-out.txt"
done

for s in "$V-updates" "$V-security"; do ap publish update -skip-signing "$s" "$EP" | tail -1; drop_stale_sigs "$s"; done
for s in "$TAOCI_ALIAS-updates" "$TAOCI_ALIAS-security"; do
  # the alias publishes the same repos when it points at this release
  published "$s" && [ "$(ap publish show "$s" "$EP" 2>/dev/null | grep -c "$V")" -gt 0 ] && ap publish update -skip-signing "$s" "$EP" | tail -1 && drop_stale_sigs "$s"
done
mv "$W/HELD-$V.new" "$W/HELD-$V"   # rebuild.yml builds these for the release
stage_for_signing
