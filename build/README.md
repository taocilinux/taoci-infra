# Package builder

Rebuilds and patches single Debian packages for Taoci, in a container that starts empty and gets every package from one suite: the Taoci release (default), or Debian testing with `--suite testing` for something that belongs in the next release. Nothing here runs from cron, and nothing is published.

amd64 builds in Docker on the build host, arm64 in Apple's `container` on an Apple Silicon Mac (`container system start` first). Each machine only builds its own architecture, there is no emulation.

```bash
build/fetch-source.sh zstd --out src/libzstd           # newest version in the release, or zstd=1.5.7+dfsg-4
build/build-package.sh src/libzstd/libzstd-1.6.0+dfsg  # or a .dsc; output in ./out/<source>_<version>_<arch>
build/build-fixes.sh --out fixes                       # everything in fixes/, against testing
```

- `fetch-source.sh` takes the source from Debian, or from snapshot.debian.org once Debian has moved on. APT checks it against a `Sources` index signed by Debian.
- `build-package.sh` uses two containers. The first has a network, checks the source and downloads the build dependencies. The second has none, installs them and builds.
- The output has the `.deb` files, the source package, `.buildinfo`, `.changes` and a log. `SHA256SUMS` lists what `packages/stage-set.sh` in taoci-gnu-linux may stage, so without debug symbols and installer udebs.
- Architecture-independent packages come from amd64 only, otherwise two different files would share one name. Build the `.dsc` from the amd64 output on the Mac, so both architectures have the same source.

## Changing a package

Put upstream changes in `debian/patches` and add a changelog entry with the Debian version plus `+taociN`. The builder compares each source with Debian's and refuses a changed one without that suffix.

`fixes/<source>/fix.patch` holds a change Taoci keeps. Its header names the Debian version and says why it exists. Remove it once Debian has the change.

## Who wins, Debian or us

`dpkg --compare-versions` sorts them like this:

| Debian publishes | Against our `1.2-3+taoci1` | What installed systems get |
|---|---|---|
| `1.2-3+b1` (rebuild) | lower | ours |
| `1.2-3+deb14u1` (security update of a stable release) | lower | ours, without the security fix |
| `1.2-3.1`, `1.2-4`, `1.3-1` | higher | Debian's, without our patch |

So a package with `+taociN` is ours to look after. For each Debian fix, rebuild on the fixed version. This lists the open CVEs in our packages and changes nothing:

```bash
release/security.py --owned tracker.json forky Packages...
```

`--fixed FILE` leaves out what one of our versions already fixes, one `<source> <CVE> <version>` per line. `tests/security_test.py` covers it.
