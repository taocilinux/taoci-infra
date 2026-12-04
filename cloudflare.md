# Cloudflare (zone taocilinux.org)

| Kind | Setting |
|---|---|
| DNS | `taocilinux.org` A 185.199.108-111.153 (GitHub Pages), `www` CNAME taocilinux.github.io, DNS only |
| DNS | `iso` A home IP, DNS only, kept current by `repo/ddns.sh` |
| DNS | `au.repo` A home IP, DNS only (secondary APT mirror on ari, nginx), created and kept current by `repo/ddns.sh` |
| R2 | Bucket `taoci-repo`, custom domain `repo.taocilinux.org` (Cloudflare adds the proxied CNAME) |
| Transform rule (URL rewrite) | host `repo.taocilinux.org` and path ends with `/`: path = path + `index.html` |
| Single redirect | host `repo.taocilinux.org` and path in `/apt /releases /assets`: 301 to path + `/` |
| R2 API token | `taoci-repo-upload`: Object Read & Write on `taoci-repo` only; keys in `~/.r2-taoci` |
