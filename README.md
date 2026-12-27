# taoci-infra

Scripts and config for the Taoci download hosts. Deployed to `ari@ari-mirror`, which pulls
this repo every 5 minutes (`autodeploy.sh`) and redeploys on any change here or on the
`main` branch of [taocilinux.github.io](https://github.com/taocilinux/taocilinux.github.io),
whose `site.css` and logos style the listing pages.

| Path | What |
|---|---|
| `web/template.html` | Page layout for iso. and repo. (header, nav, footer); `${...}` slots are filled by mkindex.py |
| `web/listing.css` | Extra styles for those pages, on top of the main site's site.css |
| `web/mkindex.py` | Fills the template with the file listings and the download/setup box. Also writes the folder pages of repo. `/taoci` and `/source`, which `release/push-signed.sh` and `release/sources.sh` upload |
| `iso/publish.sh` | Publishes the built ISOs to `/srv/iso/<date>/`, `latest` link, keeps 3 |
| `iso/nightly.sh` | 02:30 build of `taoci-gnu-linux` beta (the default branch), full and light image, boot check, then publish |
| `iso/setup-iso-root.sh` | Root, by hand: nginx (hardened), TLS, fail2ban, ufw, key-only SSH |
| `iso/move-to-drive-root.sh` | Root, by hand: `/srv/iso` and Docker data onto the external drive |
| `repo/sync-apt.sh` | Hourly: copies the signed APT tree from Pages, verifies it, pushes to R2 |
| `repo/r2-push.sh` | Rebuilds listing pages and syncs `~/repo/r2` to the R2 bucket `taoci-repo` |
| `repo/mirror-local.sh` | Copies a signed APT tree into `/srv/mirrors/au-repo`, the secondary mirror https://au.repo.taocilinux.org (`/apt` from sync-apt.sh, `/taoci` from push-signed.sh). Root setup: `sudo bash ~/iso/setup-au-repo-root.sh` |
| `repo/ddns.sh` | Keeps `iso.taocilinux.org` on the current home IP |
| `release/` | Taoci release snapshots with aptly: `cut-release.sh`, `promote-release.sh`, daily `refresh.sh` (security, updates), hourly `push-signed.sh` to R2 `/taoci`. Hourly `sources.sh`: the source packages, to R2 `/source`. See [release/RELEASES.md](release/RELEASES.md) |
| `build/` | By hand: rebuilds and patches Debian packages for a release, amd64 and arm64. See [build/README.md](build/README.md) |
| `crontab.txt` | ari's crontab, installed by `deploy.sh`. It also starts two jobs from `taoci-gnu-linux`: `kernel/nightly-kernel.sh` (01:00, from `~/taoci-kernel/src`) and `packages/desktop/nightly.sh` (06:20, from `~/taoci-desktop`), which rebuild the kernel, Glaze and the Taoci apps when their sources change |
| `cloudflare.md` | Cloudflare settings that live outside this repo |

Secrets are never in this repo: `~/.cf-token` and `~/.r2-taoci` on ari-mirror (mode 600).
To change a host: edit here, merge to `main`, and it is live within 5 minutes
(`~/taoci-infra/deploy.log`).
