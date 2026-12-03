# Taoci releases

Taoci GNU/Linux ships frozen releases instead of tracking Debian testing live. A release (`26.12`)
is a snapshot of Debian testing (forky) on the day it is cut, merged with Taoci's own packages
(kernel, taoci-base, Glaze, extras, grub-btrfs). Installed systems use only
`https://repo.taocilinux.org/taoci`:

| Suite | What | Changes |
|---|---|---|
| `26.12` | the release: Debian testing of the cut day + Taoci packages | never |
| `26.12-security` | Debian security fixes (see below) | daily |
| `26.12-updates` | Taoci's packages newer than the release's | daily |
| `current`, `current-updates`, `current-security` | alias of the newest release (Codename = its version) | at each release |

Components: `main contrib non-free non-free-firmware`; architectures amd64 and arm64; no sources.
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

## Daily: security and updates (`refresh.sh`, 04:10)

Debian testing has no security suite for most of its cycle (Debian fixes it by letting fixed
versions migrate from unstable). So `refresh.sh`:

- updates the Debian mirrors (`deb-<component>`) and the Taoci repo (from the verified copy of
  `repo.taocilinux.org/apt`, `~/repo/apt-cache`);
- reads the Debian security tracker (`security-tracker.debian.org/tracker/data/json`) and, for each
  source package of the release with a CVE resolved in testing at a newer version (`security.py`), copies
  that source's binaries from today's testing into `<release>-security`;
- once Debian publishes `forky-security` (near the freeze), adds everything in it too;
- copies Taoci packages newer than the release's into `<release>-updates`;
- republishes those suites and stages them for signing.

Unattended-upgrades on installed systems takes `*-security` and `*-updates` from origin Taoci
(`taoci-base`: `/etc/apt/apt.conf.d/51taoci-release-origins`).

## Cutting the next release

Releases are named `YY.MM`. To cut `27.06`:

1. In taocilinux/taoci-gnu-linux: set `VERSION_ID=27.06` (and `PRETTY_NAME`, `VERSION`) in taoci-base's
   `usr/lib/os-release`, the suites in `etc/apt/sources.list.d/taoci.sources`, bump taoci-base to
   `27.06-1`. Merge, and let taoci-apt CI publish that taoci-base (so it is in the Taoci repo).
2. On ari: `~/taoci-infra/release/cut-release.sh --alias 27.06`. This freezes Debian testing and
   the Taoci repo, publishes `27.06`, empty `27.06-updates` / `27.06-security`, and moves `current*` to it.
3. Set `TAOCI_RELEASE=27.06` in `release/release.env` (merge to main) so the daily refresh works on it.
   The previous release keeps its suites; run `refresh.sh 26.12` by hand if it still needs fixes.
4. Wait for the next taoci-apt CI run and `push-signed.sh` (within the hour; `~/taoci-release.log`),
   then build and publish the ISO, which is built from the release it ships.

Users move with `taoci release-upgrade`: it reads the signed `current` suite, takes a Snapper snapshot,
rewrites the suites in `taoci.sources` and runs a full upgrade.

## First-time setup on ari

    docker build -t taoci-aptly ~/taoci-infra/release
    ~/taoci-infra/release/cut-release.sh --alias 26.12
