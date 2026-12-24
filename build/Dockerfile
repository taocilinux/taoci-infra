# Clean build root for build-package.sh and fetch-source.sh, made only of packages from the suite it builds for:
# a Taoci release with its -updates and -security, or Debian testing for the next release (SUITE=testing).
# The Debian image just runs mmdebstrap; nothing of it reaches the final image.
FROM debian:forky AS bootstrap
ARG SUITE DEBIAN_SUITE
RUN apt-get update && apt-get install -y --no-install-recommends mmdebstrap ca-certificates
COPY release/taoci-archive-keyring.gpg /usr/share/keyrings/taoci-archive-keyring.gpg
RUN if [ "$SUITE" = testing ]; then url=https://deb.debian.org/debian suites=$DEBIAN_SUITE key=debian-archive-keyring; \
    else url=https://repo.taocilinux.org/taoci suites="$SUITE $SUITE-updates $SUITE-security" key=taoci-archive-keyring; fi \
 && printf '%s\n' 'Types: deb' "URIs: $url" "Suites: $suites" 'Components: main contrib non-free non-free-firmware' \
      "Signed-By: /usr/share/keyrings/$key.gpg" > /build.sources \
 && mmdebstrap --mode=root --variant=buildd --include=ca-certificates,debian-archive-keyring,fakeroot,passwd \
      --setup-hook='mkdir -p "$1/usr/share/keyrings"' \
      --setup-hook="cp /usr/share/keyrings/$key.gpg \"\$1/usr/share/keyrings/\"" \
      "${suites%% *}" /rootfs /build.sources
FROM scratch
COPY --from=bootstrap /rootfs /
