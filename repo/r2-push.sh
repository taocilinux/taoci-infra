#!/bin/sh
# Rebuild the listing pages of the repo staging tree and mirror it to the R2
# bucket behind https://repo.taocilinux.org.  Usage: r2-push.sh [staging dir]
set -eu
SRC=${1:-$HOME/repo/r2}
set -a; . "$HOME/.r2-taoci"; set +a
# NO_HEAD: after each upload rclone 1.60 asks for the new version by its id, R2 answers 501, and a good upload counted as failed.
export RCLONE_CONFIG_R2_TYPE=s3 RCLONE_CONFIG_R2_PROVIDER=Cloudflare \
  RCLONE_CONFIG_R2_ACCESS_KEY_ID="$AWS_ACCESS_KEY_ID" RCLONE_CONFIG_R2_SECRET_ACCESS_KEY="$AWS_SECRET_ACCESS_KEY" \
  RCLONE_CONFIG_R2_ENDPOINT="$R2_ENDPOINT" RCLONE_CONFIG_R2_NO_CHECK_BUCKET=true RCLONE_CONFIG_R2_NO_HEAD=true
# /taoci/ (release snapshots, ~100 GB) and /source/ (their sources, ~125 GB) are uploaded by release/push-signed.sh and
# release/sources.sh straight from the external drive: never pulled here, and excluded from the sync so they are never deleted.
# Pull files other tools uploaded to the bucket (only ones missing here, so newer local files win), so the sync never deletes them.
rclone copy "r2:$R2_BUCKET" "$SRC" --ignore-existing --exclude "/taoci/**" --exclude "/source/**" --exclude "index.html" --exclude "**/index.html" -q
python3 "$HOME/iso/web/mkindex.py" repo "$SRC" "$HOME/iso/web/assets"
# Cloudflare keeps .gz files for hours unless told not to, and an old Packages.gz next to a new InRelease breaks apt.
# The sync below skips these files, they are already the same.
rclone copy "$SRC/apt/dists" "r2:$R2_BUCKET/apt/dists" --checksum --header-upload "Cache-Control: no-cache" -q
rclone sync "$SRC" "r2:$R2_BUCKET" --exclude "/taoci/**" --exclude "/source/**" --exclude ".*" --checksum --fast-list -q
echo "pushed $SRC to r2:$R2_BUCKET"
