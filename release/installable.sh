#!/bin/sh
# Runs in the aptly container (refresh.sh). Prints the "package version arch source" lines of LIST that apt cannot
# install from the published release suites (<V>, <V>-updates, <V>-security) on an empty system, per
# architecture ("all" is checked on amd64). Used to hold back a security fix whose dependencies are not in
# the release yet.
# Only the causes are printed. A broken qt6-multimedia also breaks zxing-cpp-tools, which installs fine with the
# release's own qt6-multimedia. Holding both back took libzxing4 away from the GStreamer fix.
#   installable.sh V LIST COMPONENTS ARCHS
set -eu
V=$1; list=$2; comps=$3; archs=$(echo "$4" | tr ',' ' ')
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
: > "$T/status"; : > "$T/prefs"
for a in $archs; do
  mkdir -p "$T/$a/lists/partial" "$T/$a/cache/archives/partial"
  for s in "$V" "$V-updates" "$V-security"; do
    [ -f "/aptly/public/dists/$s/Release" ] && echo "deb [trusted=yes arch=$a] file:/aptly/public $s $comps"
  done > "$T/$a/src"
  cat > "$T/$a/conf" <<EOF
Debug::NoLocking "1";
Dir::State "$T/$a"; Dir::State::Lists "$T/$a/lists"; Dir::State::status "$T/status";
Dir::Cache "$T/$a/cache"; Dir::Cache::Archives "$T/$a/cache/archives";
Dir::Etc::SourceList "$T/$a/src"; Dir::Etc::SourceParts "/nonexistent";
Dir::Etc::Preferences "$T/prefs"; Dir::Etc::PreferencesParts "/nonexistent";
APT::Architecture "$a"; APT::Architectures { "$a"; };
EOF
  APT_CONFIG="$T/$a/conf" apt-get -qq update >/dev/null 2>&1
done
# failing FILE: the lines of FILE that do not install
failing() {
  for a in $archs; do
    # one apt run per package: eight at a time, a pass over 1300 packages took 49 minutes in a row
    # shellcheck disable=SC2016
    awk -v a="$a" '$3 == a || ($3 == "all" && a == "amd64")' "$1" | APT_CONFIG="$T/$a/conf" xargs -r -d '\n' -n1 -P"${JOBS:-8}" sh -c '
      p=${1%% *}; v=${1#* }; v=${v%% *}
      apt-get -s -qq install --no-install-recommends "$p=$v" >/dev/null 2>&1 || echo "$1"' sh
  done
}
# by_source FILE: its lines with "source_version" in front. aptly prints "<no value>" for a package built from a source
# of the same name and version, and "name (version)" when the source's version differs.
by_source() {
  awk '{s = $4; v = $2; if (s == "" || s == "<no") s = $1; if ($5 ~ /^\(.*\)$/) v = substr($5, 2, length($5) - 2); print s "_" v, $0}' "$1"
}
failing "$list" > "$T/bad"
by_source "$list" > "$T/all.src"; by_source "$T/bad" > "$T/bad.src"
cut -d' ' -f1 "$T/bad.src" | sort -u > "$T/causes"
# A source that installs while the other failing ones are out of the way is not a cause. Clearing one can clear the
# next, so go round until nothing changes. The last one left is tried with nothing out of the way, so one always stays.
again=1
while [ "$again" = 1 ]; do
  again=0
  for s in $(cat "$T/causes"); do
    awk -v s="$s" 'NR == FNR {c[$1]; next} $1 != s && ($1 in c) {printf "Package: %s\nPin: version %s\nPin-Priority: -1\n\n", $2, $3}' \
      "$T/causes" "$T/all.src" > "$T/prefs"
    awk -v s="$s" '$1 == s {sub(/^[^ ]+ /, ""); print}' "$T/bad.src" > "$T/try"
    [ -z "$(failing "$T/try")" ] || continue
    awk -v s="$s" '$1 != s' "$T/causes" > "$T/causes.new"; mv "$T/causes.new" "$T/causes"
    again=1
  done
done
awk 'NR == FNR {c[$1]; next} $1 in c {sub(/^[^ ]+ /, ""); print}' "$T/causes" "$T/bad.src"
