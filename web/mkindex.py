#!/usr/bin/env python3
"""Write index.html listing pages for iso.taocilinux.org and repo.taocilinux.org.

    mkindex.py iso  /srv/iso          ASSETS_DIR
    mkindex.py repo /srv/mirrors/repo-r2 ASSETS_DIR

ASSETS_DIR holds site.css, taoci-logo-full.svg, taoci-logo-full-on-dark.svg and
favicon.svg (copied from the taoci-site repo). They are copied to <root>/assets/.
Every directory under root (not dotfiles, not assets/) gets an index.html.
"""
import html, os, shutil, string, sys, time

SITE = "https://taocilinux.org/"
SITE_CSS = LISTING_CSS = ""
TEMPLATE = None
ASSET_FILES = ["site.css", "taoci-logo-full.svg", "taoci-logo-full-on-dark.svg", "favicon.svg"]

HERE = os.path.dirname(os.path.abspath(__file__))


def size(n):
    for u in ("B", "KB", "MB", "GB", "TB"):
        if n < 1024 or u == "TB":
            return f"{n:.0f} {u}" if u == "B" else f"{n:.1f} {u}"
        n /= 1024


def esc(s):
    return html.escape(s, quote=True)


def page(kind, rel, body):
    up = "../" * len([p for p in rel.split("/") if p])
    host = "iso.taocilinux.org" if kind == "iso" else "repo.taocilinux.org"
    title = "ISO images" if kind == "iso" else "Package repository"
    parts = [p for p in rel.split("/") if p]
    crumbs = [f'<a href="{up or "./"}">{host}</a>']
    for i, p in enumerate(parts):
        href = "../" * (len(parts) - i - 1) or "./"
        crumbs.append(f'<a href="{href}">{esc(p)}</a>')
    heading = esc(parts[-1]) if parts else title
    cur = ' aria-current="page"'
    return TEMPLATE.substitute(
        site_css=SITE_CSS, listing_css=LISTING_CSS, up=up, site=SITE, heading=heading,
        crumbs=" / ".join(crumbs), body=body,
        iso_current=cur if kind == "iso" else "", repo_current=cur if kind == "repo" else "")


def listing(path, rel):
    rows = []
    entries = []
    for name in os.listdir(path):
        if name.startswith(".") or name == "index.html" or (rel == "" and name == "assets"):
            continue
        full = os.path.join(path, name)
        try:
            st = os.stat(full)
        except FileNotFoundError:
            continue
        entries.append((not os.path.isdir(full), name, full, st))
    # directories first; dated build folders newest first
    entries.sort(key=lambda e: e[1])
    dated = [e for e in entries if e[1][:1].isdigit()]
    dated.reverse()
    rest = [e for e in entries if not e[1][:1].isdigit()]
    entries = sorted(rest + dated, key=lambda e: (e[0], e[1] != "latest", not e[1][:1].isdigit()))
    if rel:
        rows.append('<tr><td class="n"><a href="../">Parent folder</a></td><td class="s"></td><td class="d"></td></tr>')
    for is_file, name, full, st in entries:
        label = esc(name)
        if os.path.islink(full):
            label += f' <span class="note">→ {esc(os.readlink(full))}</span>'
        href = esc(name) + ("" if is_file else "/")
        cls = "" if is_file else ' class="dir"'
        sz = size(st.st_size) if is_file else ""
        when = time.strftime("%Y-%m-%d %H:%M UTC", time.gmtime(st.st_mtime))
        rows.append(f'<tr><td class="n"><a href="{href}"{cls}>{label}</a></td><td class="s">{sz}</td><td class="d">{when}</td></tr>')
    if not entries:
        rows.append('<tr><td class="n note" colspan="3">Nothing here yet.</td></tr>')
    return ('<table class="files"><thead><tr><th>Name</th><th class="s">Size</th><th class="d">Modified</th></tr></thead><tbody>'
            + "".join(rows) + "</tbody></table>")


def iso_intro(root):
    latest = os.path.join(root, "latest")
    if not os.path.isdir(latest):
        return ('<p class="lead">Live and install images of Taoci GNU/Linux, built every night from the main branch. '
                'The first build has not been published yet.</p>')
    isos = sorted(f for f in os.listdir(latest) if f.endswith(".iso"))
    if not isos:
        return ""
    iso = isos[0]
    build = os.readlink(latest) if os.path.islink(latest) else "latest"
    st = os.stat(os.path.join(latest, iso))
    sha = ""
    sums = os.path.join(latest, "SHA256SUMS")
    if os.path.exists(sums):
        for line in open(sums):
            if line.strip().endswith(iso):
                sha = line.split()[0]
    return f"""<p class="lead">Live and install images of Taoci GNU/Linux, built every night from the main branch. Older builds are kept for a few days.</p>
<section class="dl">
<h2>Latest build: {esc(build)}</h2>
<p><a class="btn" href="latest/{esc(iso)}">Download ISO</a> <span class="note">{esc(iso)}, {size(st.st_size)}, x86_64</span></p>
<p class="note">SHA-256: <span class="hash">{esc(sha)}</span></p>
<p class="note">Check the download, then write it to a USB stick (replace <code>/dev/sdX</code>; this erases it):</p>
<pre>sha256sum -c SHA256SUMS --ignore-missing
sudo dd if={esc(iso)} of=/dev/sdX bs=4M status=progress oflag=sync</pre>
</section>
<h2>All builds</h2>"""


def repo_intro(root):
    dists = os.path.join(root, "apt", "dists")
    suites = sorted(d for d in os.listdir(dists) if os.path.isdir(os.path.join(dists, d))) if os.path.isdir(dists) else []
    keys = sorted(f for f in os.listdir(os.path.join(root, "apt")) if f.endswith((".gpg", ".asc"))) if os.path.isdir(os.path.join(root, "apt")) else []
    if not suites:
        return ('<p class="lead">APT packages for Taoci GNU/Linux: the Glaze desktop, the Taoci kernel and tools, '
                'and extras. Taoci systems come with this repository set up. The packages are being moved here now; until then they are at <a href="https://taocilinux.org/taoci-apt/">taocilinux.org/taoci-apt</a>.</p>')
    suite = "forky" if "forky" in suites else suites[0]
    others = [x for x in suites if x != suite]
    key = "taoci-archive-keyring.gpg" if "taoci-archive-keyring.gpg" in keys else (keys[0] if keys else "taoci-archive-keyring.gpg")
    also = f" Older installs on {', '.join(others)} use that suite name instead." if others else ""
    return f"""<p class="lead">APT packages for Taoci GNU/Linux: the Glaze desktop, the Taoci kernel and tools, and extras. Taoci is built on Debian testing ({esc(suite)}), for amd64 and arm64. Taoci systems come with this repository set up.</p>
<p>URL <code>https://repo.taocilinux.org/apt</code> &nbsp; Suite <code>{esc(suite)}</code> &nbsp; Component <code>main</code>.{esc(also)}</p>
<p>To add it to another Debian testing system:</p>
<pre>sudo curl -fsSLo /usr/share/keyrings/taoci.gpg https://repo.taocilinux.org/apt/{esc(key)}
echo "deb [signed-by=/usr/share/keyrings/taoci.gpg] https://repo.taocilinux.org/apt {esc(suite)} main" | \\
  sudo tee /etc/apt/sources.list.d/taoci.list
sudo apt update</pre>
<h2>Files</h2>"""


def main():
    global SITE_CSS
    kind, root, assets = sys.argv[1], os.path.abspath(sys.argv[2]), sys.argv[3]
    SITE_CSS = open(os.path.join(assets, "site.css")).read()
    global LISTING_CSS, TEMPLATE
    LISTING_CSS = open(os.path.join(HERE, "listing.css")).read()
    TEMPLATE = string.Template(open(os.path.join(HERE, "template.html")).read())
    os.makedirs(os.path.join(root, "assets"), exist_ok=True)
    for f in ASSET_FILES:
        shutil.copyfile(os.path.join(assets, f), os.path.join(root, "assets", f))
    for path, dirs, _files in os.walk(root, followlinks=False):
        rel = os.path.relpath(path, root)
        rel = "" if rel == "." else rel
        dirs[:] = [d for d in dirs if not d.startswith(".") and not (rel == "" and d == "assets")]
        intro = (iso_intro(root) if kind == "iso" else repo_intro(root)) if rel == "" else ""
        if kind == "repo" and rel == "apt" and not os.path.isdir(os.path.join(path, "dists")):
            intro = ('<p class="lead">The APT repository is moving here. Until it does, it lives at '
                     '<a href="https://taocilinux.org/taoci-apt/">taocilinux.org/taoci-apt</a>, '
                     'with setup instructions on that page.</p>')
        out = page(kind, rel, intro + listing(path, rel))
        tmp = os.path.join(path, ".index.html.tmp")
        with open(tmp, "w") as fh:
            fh.write(out)
        os.replace(tmp, os.path.join(path, "index.html"))


if __name__ == "__main__":
    main()
