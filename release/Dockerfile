# aptly from Debian testing, with the Debian archive keyring to verify the mirrors dpkg for version compares and
# xorriso to read an ISO's package list.
FROM debian:forky
RUN apt-get update && apt-get install -y --no-install-recommends aptly debian-archive-keyring gnupg gpgv \
      ca-certificates xz-utils bzip2 python3 xorriso \
 && rm -rf /var/lib/apt/lists/*
