#!/bin/sh
# Runs in the aptly container (refresh.sh). Prints the "package version arch" lines of LIST that apt cannot
# install from the published release suites (<V>, <V>-updates, <V>-security) on an empty system, per
# architecture ("all" is checked on amd64). Used to hold back a security fix whose dependencies are not in
# the release yet.
#   installable.sh V LIST COMPONENTS ARCHS
set -eu
V=$1; list=$2; comps=$3; archs=$4
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
: > "$T/status"
for a in $(echo "$archs" | tr ',' ' '); do
  mkdir -p "$T/$a/lists/partial" "$T/$a/cache/archives/partial"
  for s in "$V" "$V-updates" "$V-security"; do
    [ -f "/aptly/public/dists/$s/Release" ] && echo "deb [trusted=yes arch=$a] file:/aptly/public $s $comps"
  done > "$T/$a/src"
  set -- -o Debug::NoLocking=1 -o Dir::State="$T/$a" -o Dir::State::Lists="$T/$a/lists" -o Dir::State::status="$T/status" \
    -o Dir::Cache="$T/$a/cache" -o Dir::Cache::Archives="$T/$a/cache/archives" -o Dir::Etc::SourceList="$T/$a/src" -o Dir::Etc::SourceParts=/nonexistent \
    -o Dir::Etc::Preferences=/dev/null -o Dir::Etc::PreferencesParts=/nonexistent \
    -o APT::Architecture="$a" -o APT::Architectures="$a"
  apt-get "$@" -qq update >/dev/null 2>&1
  # one apt run per package: eight at a time, a pass over 1300 packages took 49 minutes in a row
  # shellcheck disable=SC2016
  awk -v a="$a" '$3 == a || ($3 == "all" && a == "amd64")' "$list" | xargs -r -d '\n' -n1 -P"${JOBS:-8}" sh -c '
    for line; do :; done
    n=$#; i=0
    for x; do i=$((i+1)); shift; [ "$i" -lt "$n" ] && set -- "$@" "$x"; done
    p=${line%% *}; v=${line#* }; v=${v%% *}
    apt-get "$@" -s -qq install --no-install-recommends "$p=$v" >/dev/null 2>&1 || echo "$line"' sh "$@"
done
