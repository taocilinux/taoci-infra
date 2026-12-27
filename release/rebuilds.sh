#!/bin/sh
# Fetch the rebuilt fixes of release V (.github/workflows/rebuild.yml) into DIR, the packages in DIR/debs.
#   rebuilds.sh V DIR
# Only what INDEX lists with the right checksum, and only packages with a rebuild's version, so nothing else from
# there can get into the suite. What is downloaded already stays.
set -eu
. "$(cd "$(dirname "$0")" && pwd)/release.env"
V=$1; D=$2; url="$REBUILDS_URL/rebuilds-$V"
log() { echo "$(date -Is) rebuilds: $*"; }
mkdir -p "$D/tars"; rm -rf "$D/debs" "$D/new"; mkdir "$D/debs"
curl -fsSL --retry 3 -o "$D/INDEX" "$url/INDEX" || { log "no rebuilt fixes for $V"; exit 0; }
grep -v '^#' "$D/INDEX" | while read -r sum src ver file; do
  case "$file" in "$src".amd64.tar|"$src".arm64.tar) ;; *) log "bad file name $file"; continue ;; esac
  case "$src$sum" in *[!a-z0-9.+-]*) log "bad line for $file"; continue ;; esac
  t="$D/tars/$file"
  echo "$sum  $t" | sha256sum -c --status 2>/dev/null || curl -fsSL --retry 3 -o "$t" "$url/$file" || { log "cannot fetch $file"; continue; }
  echo "$sum  $t" | sha256sum -c --status || { log "$file does not match its checksum"; rm -f "$t"; continue; }
  rm -rf "$D/new"; mkdir "$D/new"; tar xf "$t" -C "$D/new" --no-same-owner --no-same-permissions
  find "$D/new" -maxdepth 1 -type f -name '*.deb' | while read -r deb; do
    s=$(dpkg-deb -f "$deb" Source); s=${s:-$(dpkg-deb -f "$deb" Package)}; v=$(dpkg-deb -f "$deb" Version)
    case "$s" in *" ("*) v=${s##*\(}; v=${v%\)} ;; esac      # libldb2 has its own version, samba's is in Source
    if [ "${s%% *} $v" = "$src $ver~$V+taoci1" ]; then mv "$deb" "$D/debs/"; else log "$file: ${deb##*/} is not from $src $ver, left out"; fi
  done
done
rm -rf "$D/new"
log "$(find "$D/debs" -name '*.deb' | wc -l) package(s) for $V"
