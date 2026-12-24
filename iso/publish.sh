#!/bin/sh
# Publish built ISOs to https://iso.taocilinux.org
# Usage: publish.sh path/to/taoci.iso [path/to/taoci-light.iso]
# Makes /srv/iso/<UTC date-time>/ with the ISOs and SHA256SUMS, points
# /srv/iso/latest at it, and keeps the newest $ISO_KEEP builds (default 3).
set -eu
[ $# -gt 0 ] || { echo "usage: publish.sh file.iso..." >&2; exit 2; }
root=${ISO_ROOT:-/srv/iso}
keep=${ISO_KEEP:-3}
for iso in "$@"; do [ -f "$iso" ] || { echo "publish: no such file: $iso" >&2; exit 1; }; done
stamp=$(date -u +%Y%m%d-%H%M)
tmp="$root/.incoming-$stamp"   # dotfiles are hidden by nginx
mkdir -p "$tmp"
cp -- "$@" "$tmp/"
(cd "$tmp" && sha256sum -- *.iso > SHA256SUMS)
mv -- "$tmp" "$root/$stamp"
ln -sfn "$stamp" "$root/.latest" && mv -T "$root/.latest" "$root/latest"
ls -1d "$root"/2[0-9]*-[0-9]* 2>/dev/null | sort -r | tail -n +"$((keep + 1))" | xargs -r rm -rf --
python3 "$HOME/iso/web/mkindex.py" iso "$root" "$HOME/iso/web/assets"
echo "published $root/$stamp"
