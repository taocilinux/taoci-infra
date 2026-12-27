# Sourced by push-signed.sh and sources.sh, after release.env. Not run on its own.
# good SIG RELEASE TMP: SIG (InRelease, or Release.gpg with RELEASE) is a valid Taoci signature of exactly RELEASE.
good() {
  if [ "${1##*/}" = InRelease ]; then
    gpgv --keyring "$HERE/taoci-archive-keyring.gpg" --output "$3/inline" "$1" 2>/dev/null && cmp -s "$3/inline" "$2"
  else gpgv --keyring "$HERE/taoci-archive-keyring.gpg" "$1" "$2" 2>/dev/null; fi
}
# signed DIR TMP: DIR/InRelease and DIR/Release.gpg belong to DIR/Release, after fetching them from CI if need be.
signed() {
  # Signatures already in place for this Release (a re-signed copy would only change the timestamp).
  if good "$1/InRelease" "$1/Release" "$2" && good "$1/Release.gpg" "$1/Release" "$2"; then return 0; fi
  sd="$2/${1##*/}"; mkdir -p "$sd"
  curl -fsSL --retry 3 -o "$sd/InRelease" "$SIGN_BASE/${1##*/}/InRelease" &&
    curl -fsSL --retry 3 -o "$sd/Release.gpg" "$SIGN_BASE/${1##*/}/Release.gpg" &&
    good "$sd/InRelease" "$1/Release" "$2" && good "$sd/Release.gpg" "$1/Release" "$2" &&
    cp "$sd/InRelease" "$sd/Release.gpg" "$1/"
}
r2_env() {
  set -a; . "$HOME/.r2-taoci"; set +a
  # NO_HEAD: after each upload rclone 1.60 asks for the new version by its id, R2 answers 501, and a good upload counted as failed.
  export RCLONE_CONFIG_R2_TYPE=s3 RCLONE_CONFIG_R2_PROVIDER=Cloudflare \
    RCLONE_CONFIG_R2_ACCESS_KEY_ID="$AWS_ACCESS_KEY_ID" RCLONE_CONFIG_R2_SECRET_ACCESS_KEY="$AWS_SECRET_ACCESS_KEY" \
    RCLONE_CONFIG_R2_ENDPOINT="$R2_ENDPOINT" RCLONE_CONFIG_R2_NO_CHECK_BUCKET=true RCLONE_CONFIG_R2_NO_HEAD=true
}
# Cloudflare keeps .gz and .bz2 for four hours unless told otherwise, so Packages.gz stayed old next to a new
# InRelease. apt reads by-hash and never noticed, debootstrap and mirrors would get a hash mismatch.
nocache="Cache-Control: no-cache"
