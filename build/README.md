# Package builder

Rebuilds and patches single Debian packages for Taoci, in a container that starts empty and gets every package from
one suite: the Taoci release, or Debian testing with `--suite testing` for something that belongs in the next
release. It is run by hand and publishes nothing, except for the rebuilt security fixes below.

amd64 builds in Docker on the build host, arm64 in Apple's `container` on an Apple Silicon Mac (`container system
start` first) or in Docker on arm64 Linux. Each machine builds only its own architecture, there is no emulation.

```bash
build/fetch-source.sh zstd --out src/zstd              # newest version in the release, or zstd=1.5.7+dfsg-4
build/build-package.sh src/zstd/libzstd-1.6.0+dfsg     # or a .dsc; output in ./out/<source>_<version>_<arch>
build/build-fixes.sh --out fixes                       # everything in fixes/, against Debian testing
```

- `fetch-source.sh` takes the source from Debian, or from snapshot.debian.org once Debian has moved on. APT checks
  it against a `Sources` index signed by Debian.
- `build-package.sh` uses two containers. The first has a network, checks the source and downloads the build
  dependencies. The second has none, installs them and builds.
- The output is the `.deb` files, the source package, `.buildinfo`, `.changes` and a log. `SHA256SUMS` lists what
  `packages/stage-set.sh` in taoci-gnu-linux may stage, so it leaves out debug symbols and installer udebs.
- `Architecture: all` packages come from amd64 only, two builds would give two different files with one name.

## Rebuilt security fixes

Debian builds its fixes against newer libraries than a release has, so some of them do not install on it.
`release/refresh.sh` holds those back and lists them in `HELD-<release>`. `.github/workflows/rebuild.yml` builds
their unchanged source against the release every day, on GitHub's amd64 and arm64 runners, and puts the packages in the
GitHub release `rebuilds-<release>`. The next `refresh.sh` fetches them (`release/rebuilds.sh`) and tests them like
every other fix.

The version is Debian's plus `~26.12+taoci1`, which sorts below Debian's, so the next release replaces it. A source that
does not build is listed in `FAILED` and not tried again until Debian has a newer version, or until the workflow is
started with "Try the failed ones again". For one source by hand:

```bash
build/rebuild.sh mercurial=7.2.6-2 --out out/mercurial
```

## Changing a package

Put upstream changes in `debian/patches` and add a changelog entry with the Debian version plus `+taociN`. The
builder compares each source with Debian's and refuses a changed one without that suffix.

`fixes/<source>/fix.patch` holds a change the next release needs. Its header names the Debian version and says why.
With `Suite: release` it is built against the current release and published through taoci-apt, because users need it
before they upgrade. The built packages go to `$APTLY_ROOT/fixes` before the cut, see [RELEASES.md](../release/RELEASES.md). Delete the
folder once Debian has the change.

## When Debian publishes a newer version

This is how `dpkg --compare-versions` sorts against our `1.2-3+taoci1`:

| Debian publishes | Sorts | Installed systems get |
|---|---|---|
| `1.2-3+b1` (rebuild) | lower | ours |
| `1.2-3+deb14u1` (security update) | lower | ours, without the security fix |
| `1.2-3.1`, `1.2-4`, `1.3-1` | higher | Debian's, without our patch |

So the security fixes of a changed package are our job. This lists its open CVEs and changes nothing:

```bash
release/security.py --owned tracker.json forky Packages...
```

With `--fixed FILE` it leaves out what our own version already fixes, one `<source> <CVE> <version>` per line.
