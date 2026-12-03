#!/bin/sh
# Daily: bring the current release's -security and -updates suites up to date, then stage for signing.
#   -security: Debian security fixes. Debian testing has no security suite for most of its cycle, so fixes
#     are taken from testing itself: for each CVE the Debian security tracker marks resolved in testing at a
#     version newer than the release's, that source's binaries come from today's testing mirror. A binary apt
#     cannot install from the release's own suites (it needs newer libraries) is held back and logged. Once
#     Debian publishes <testing>-security, everything in it is added too.
#   -updates: Taoci's own packages (kernel, taoci-base, Glaze, extras) newer than the release's.
. "$(cd "$(dirname "$0")" && pwd)/lib.sh"
V=${1:-$TAOCI_RELEASE}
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
  old=$(awk -v p="$p" -v a="$a" '$1==p && $3==a {print $2}' "$W/taoci-rel.txt" | head -1)
  if [ -z "$old" ] || dpkg --compare-versions "$v" gt "$old"; then
    ap repo copy taoci "updates-$V-main" "Name (= $p), Version (= $v), \$Architecture (= $a)" >/dev/null && n=$((n+1))
  fi
done < "$W/taoci-now.txt"
log "updates: $n Taoci package(s) checked in"

# --- -security from Debian testing, by the security tracker
curl -fsSL --retry 3 -o "$W/tracker.json.new" https://security-tracker.debian.org/tracker/data/json && mv "$W/tracker.json.new" "$W/tracker.json"
pk=""; for s in "$V" "$V-updates" "$V-security"; do for f in "$pub/$s"/*/binary-amd64/Packages; do [ -f "$f" ] && pk="$pk /aptly/public/dists/${f#"$pub/"}"; done; done
ax python3 /release/security.py /aptly/work/tracker.json "$DEBIAN_SUITE" $pk > "$W/security-wanted.txt"
log "security: $(wc -l < "$W/security-wanted.txt") source package(s) have newer fixes in $DEBIAN_SUITE"
taken=0
while read -r src fixed; do
  for c in $COMPONENTS; do
    q="\$Source ($src), Version (>= $fixed)"
    ap mirror search "deb-$c" "$q" >/dev/null 2>&1 || continue
    ap repo import "deb-$c" "security-$V-$c" "$q" >/dev/null && taken=$((taken+1)) && echo "  $src >= $fixed ($c)"
  done
done < "$W/security-wanted.txt"
for c in $COMPONENTS; do
  has mirror "debsec-$c" && ap repo import "debsec-$c" "security-$V-$c" 'Name' >/dev/null 2>&1 || true
done
log "security: $taken source package(s) checked in"

# A fix built against newer libraries than the release has cannot be installed on 26.12: hold it back (remove it
# from -security again) and say so. It is tried again every day, and goes in once its dependencies are in.
ap publish update -skip-signing "$V-security" "$EP" >/dev/null
: > "$W/security-have.txt"
for c in $COMPONENTS; do
  ap repo search -format='{{.Package}} {{.Version}} {{.Architecture}}' "security-$V-$c" 'Name' >> "$W/security-have.txt" 2>/dev/null || true
done
if [ -s "$W/security-have.txt" ]; then
  ax sh /release/installable.sh "$V" /aptly/work/security-have.txt "$COMPONENTS" "$ARCHS" > "$W/security-held.txt"
  while read -r p v a; do
    for c in $COMPONENTS; do
      ap repo remove "security-$V-$c" "Name (= $p), Version (= $v), \$Architecture (= $a)" >/dev/null 2>&1 || true
    done
    log "security: held back $p $v ($a): its dependencies are not in $V"
  done < "$W/security-held.txt"
fi

for s in "$V-updates" "$V-security"; do ap publish update -skip-signing "$s" "$EP" | tail -1; done
for s in "$TAOCI_ALIAS-updates" "$TAOCI_ALIAS-security"; do
  # the alias publishes the same repos when it points at this release
  published "$s" && [ "$(ap publish show "$s" "$EP" 2>/dev/null | grep -c "$V")" -gt 0 ] && ap publish update -skip-signing "$s" "$EP" | tail -1
done
stage_for_signing
