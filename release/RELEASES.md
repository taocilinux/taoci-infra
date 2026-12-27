# Taoci releases

Taoci GNU/Linux ships frozen releases instead of tracking Debian testing live. A release (`26.12`)
is a snapshot of Debian testing (forky) on the day it is cut, merged with Taoci's own packages
(kernel, taoci-base, Glaze, extras, grub-btrfs). Installed systems use only
`https://repo.taocilinux.org/taoci`, suites `current`, `current-updates` and `current-security`, so every
update arrives with `apt upgrade`, a new release included:

| Suite | What | Changes |
|---|---|---|
| `26.12` | the release: Debian testing of the cut day + Taoci packages | never |
| `26.12-security` | Debian security fixes (see below) | daily |
| `26.12-updates` | Taoci's packages newer than the release's | daily |
| `current`, `current-updates`, `current-security` | alias of the newest release (Codename = its version) | at each release |

Components: `main contrib non-free non-free-firmware`; architectures amd64 and arm64.
`main` holds Taoci's packages, which replace Debian's of the same name.

## Where it runs

Everything runs on ari-mirror with [aptly](https://www.aptly.info/) (Debian's package, in Docker:
`release/Dockerfile`, wrapper `release/aptly.sh`). The aptly database, pool and published tree live on
the external drive at `/srv/mirrors/build/aptly` (`public/` is the tree served as `/taoci`).

The Taoci archive key never comes to ari. Signing is split:

1. ari publishes each suite **unsigned** and copies its `Release` to `/srv/iso/release-sign/<suite>/`
   (`https://iso.taocilinux.org/release-sign/`, list in `SUITES`), with `Release.sig`: an OpenSSH signature by
   ari's staging key (`~/.taoci-stage-key`, namespace `taoci-release`).
2. taocilinux/taoci-apt CI (hourly, `scripts/sign-releases.sh`) signs each one (`InRelease`,
   `Release.gpg`) and publishes the signatures on Pages under `release-sign/`. It signs only files whose
   `Origin` is Taoci and whose `Suite` matches the name.
3. ari (`push-signed.sh`, hourly) fetches the signatures, checks each against the local `Release` and
   the public key in `release/taoci-archive-keyring.gpg`, and uploads to R2 (`r2:taoci-repo/taoci`):
   packages first, indexes next, signatures last. A suite whose `Release` changed but is not signed yet
   keeps its previous signed copy on R2. `repo/r2-push.sh` never touches `/taoci/`.

Trust note: CI signs only a `Release` whose `Release.sig` verifies against the staging key pinned in
taoci-apt (`keys/stage-allowed-signers`, namespace `taoci-release`), whose `Origin` is Taoci and whose `Suite`
matches, and whose `Date` is not older than the copy it signed before. Taking over the web server or DNS is
not enough to get an index signed; the staging key on ari is. Whoever controls ari controls the release
contents, as with any build host.

## Sources (`sources.sh`, hourly)

`https://repo.taocilinux.org/source` has the source packages of a release, in the suites `26.12-source` and
`current-source`, about 125 GB. It covers every Debian package in the release and its `-security` and `-updates`,
and the sources built into them (`Built-Using`). Replaced security fixes stay, because they were distributed.

`sources.py` finds them in the index Debian signed on the day of the release, then in today's, and the rest on
snapshot.debian.org. It lives next to aptly, in `/srv/mirrors/build/sources`, with its own lock and upload, so a long
upload never holds up a security fix. The index goes online once all its files are and CI has signed it.

Taoci's own packages are not in there, their source is on GitHub. The log (`~/taoci-sources.log`) lists them as "not in
Debian".

## Daily: security and updates (`refresh.sh`, 04:10)

Debian testing has no security suite for most of its cycle (Debian fixes it by letting fixed
versions migrate from unstable). So `refresh.sh`:

- updates the Debian mirrors (`deb-<component>`) and the Taoci repo (from the verified copy of
  `repo.taocilinux.org/apt`, `~/repo/apt-cache`);
- reads the Debian security tracker (`security-tracker.debian.org/tracker/data/json`) and, for each
  source package of the release with a CVE resolved in testing at a newer version (`security.py`), copies
  that source's binaries from today's testing into `<release>-security`;
- brings along the packages listed in `companions.txt`, for a fix that needs one newer library that is not a security
  fix itself, and holds back any fix that still cannot be installed on the release;
- takes in the fixes that were held back before and are rebuilt for the release by now, see
  [build/README.md](../build/README.md#rebuilt-security-fixes);
- looks for release packages that a fix breaks (`rdeps.py`), and brings in testing's build of those;
- once Debian publishes `forky-security` (near the freeze), adds everything in it too;
- copies Taoci packages newer than the release's into `<release>-updates`;
- republishes those suites and stages them for signing.

Unattended-upgrades on installed systems takes `*-security` and `*-updates` from origin Taoci
(`taoci-base`: `/etc/apt/apt.conf.d/51taoci-release-origins`).

## Cutting the next release

Releases are named `YY.MM`. To cut `27.06`:

1. In taocilinux/taoci-gnu-linux: set `VERSION_ID=27.06` (and `PRETTY_NAME`, `VERSION`) in taoci-base's
   `usr/lib/os-release` and bump taoci-base to `27.06-1`. The suites stay `current*`. Merge, and let taoci-apt
   CI publish that taoci-base (so it is in the Taoci repo). `refresh.sh` keeps it out of `26.12-updates`. From
   here until step 5, 26.12 gets no more taoci-base fixes, and the daily version check in taoci-gnu-linux fails
   after two days because `current` is still on 26.12.
2. On ari: `~/taoci-infra/release/cut-release.sh 27.06`. This freezes Debian testing and the Taoci repo and
   publishes `27.06` with empty `27.06-updates` and `27.06-security`. Nobody gets it yet.
3. Set `TAOCI_RELEASE=27.06` in `release/release.env` (merge to main) so the daily refresh works on it.
   Until step 5 it refreshes the release `current*` points at as well. After that, run `refresh.sh 26.12` by
   hand if the old one still needs fixes.
4. Wait for the next taoci-apt CI run and `push-signed.sh` (within the hour; `~/taoci-release.log`), then
   build the ISO, which is built from the release it ships, and test it.
5. `~/taoci-infra/release/promote-release.sh 27.06` moves `current*` to it. Every installed system gets the
   release with its next `apt upgrade`, so this is the point of no return. Unattended security updates stop on a
   system until its user has run that `apt upgrade`, because they only take the release that is installed.

`promote-release.sh` first simulates that upgrade for the ISO's packages and for each desktop the installer
offers (`release/desktops`), and stops if anything is kept back. `apt upgrade` never removes a package, so an
update that conflicts with an old one stays behind and needs a patched build. Put its `.deb` files in
`$APTLY_ROOT/fixes` before cutting, they go into the release unless Debian has a newer version by then. To see
the problems before cutting, compare with today's Debian testing and those fixes:

    release/aptly.sh python3 /release/upgrade_check.py 26.12 debian --debs /aptly/fixes < iso-packages.txt

`iso-packages.txt` is `live/filesystem.packages` from the ISO. The simulation covers dependencies on amd64 only,
maintainer scripts and the running desktop still need a real upgrade in a VM.

## First-time setup on ari

    docker build -t taoci-aptly ~/taoci-infra/release
    ~/taoci-infra/release/cut-release.sh 26.12
    ~/taoci-infra/release/promote-release.sh 26.12
