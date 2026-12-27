#!/usr/bin/env python3
"""Write index.html listing pages for iso.taocilinux.org and repo.taocilinux.org.

    mkindex.py iso  /srv/iso          ASSETS_DIR
    mkindex.py repo /srv/mirrors/repo-r2 ASSETS_DIR
    mkindex.py taoci APTLY_PUBLIC ASSETS_DIR OUT_DIR
    mkindex.py source SOURCES_ROOT ASSETS_DIR OUT_DIR

ASSETS_DIR holds site.css, taoci-logo-full.svg, taoci-logo-full-on-dark.svg,
favicon.svg and stars.svg (copied from the taoci-site repo). They are copied to <root>/assets/.
Every directory under root (not dotfiles, not assets/) gets an index.html.

taoci, source: the pages of https://repo.taocilinux.org/taoci (or /source) go to OUT_DIR, because aptly owns the tree they describe. There
are over 40,000, so they share OUT_DIR/listing.css, and only pages that changed are written. It prints how many changed.
"""
import html, os, shutil, string, sys, time

SITE = "https://taocilinux.org/"
SITE_CSS = LISTING_CSS = ""
TEMPLATE = None
ASSET_FILES = ["site.css", "taoci-logo-full.svg", "taoci-logo-full-on-dark.svg", "favicon.svg", "stars.svg"]

HERE = os.path.dirname(os.path.abspath(__file__))


def size(n):
    for u in ("B", "KB", "MB", "GB", "TB"):
        if n < 1024 or u == "TB":
            return f"{n:.0f} {u}" if u == "B" else f"{n:.1f} {u}"
        n /= 1024


def esc(s):
    return html.escape(s, quote=True)


def page(kind, rel, body, css=None):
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
        site_css=css or SITE_CSS.replace("url(assets/", f"url({up}assets/"), listing_css="" if css else LISTING_CSS, up=up, site=SITE, heading=heading,
        crumbs=" / ".join(crumbs), body=body,
        iso_current=cur if kind == "iso" else "", repo_current=cur if kind == "repo" else "")


# What the two package trees are, next to their names on the front page of repo.taocilinux.org.
REPO_NOTES = {"apt": "packages built by Taoci", "taoci": "the complete release, used by installed systems"}

# Staging folders other tools fetch by URL; kept off the public ISO page.
HIDDEN = {"iso": {"extras", "kernel", "release-sign"}}


def listing(path, rel, kind=""):
    rows = []
    entries = []
    for name in os.listdir(path):
        if name.startswith(".") or name in ("index.html", "state.db") or (rel == "" and name in HIDDEN.get(kind, set()) | {"assets"}):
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
    if kind == "repo" and rel == "":
        # /taoci is uploaded by release/push-signed.sh and never on disk here
        rows = [r.replace("</a>", f'</a> <span class="note">{REPO_NOTES["apt"]}</span>') if 'href="apt/"' in r else r for r in rows]
        rows.append(f'<tr><td class="n"><a href="taoci/" class="dir">taoci</a> <span class="note">{REPO_NOTES["taoci"]}</span></td>'
                    '<td class="s"></td><td class="d"></td></tr>')
    elif not entries:
        rows.append('<tr><td class="n note" colspan="3">Nothing here yet.</td></tr>')
    return ('<table class="files"><thead><tr><th>Name</th><th class="s">Size</th><th class="d">Modified</th></tr></thead><tbody>'
            + "".join(rows) + "</tbody></table>")


def iso_intro(root):
    latest = os.path.join(root, "latest")
    if not os.path.isdir(latest):
        return ('<p class="lead">Live and install images of Taoci GNU/Linux, built every night from the beta branch. '
                'The first build has not been published yet.</p>')
    isos = sorted(f for f in os.listdir(latest) if f.endswith(".iso"))
    if not isos:
        return ""
    # the full image is the main download, the light one is offered below it
    isos.sort(key=lambda f: f.endswith("-light.iso"))
    iso = isos[0]
    build = os.readlink(latest) if os.path.islink(latest) else "latest"
    sha = {}
    sums = os.path.join(latest, "SHA256SUMS")
    if os.path.exists(sums):
        for line in open(sums):
            digest, _, name = line.strip().partition(" ")
            sha[name.strip(" *")] = digest

    def row(f, cls, label):
        n = os.stat(os.path.join(latest, f)).st_size
        return (f'<p><a class="{cls}" href="latest/{esc(f)}">{label}</a> <span class="note">{esc(f)}, {size(n)}, x86_64</span></p>\n'
                f'<p class="note">SHA-256: <span class="hash">{esc(sha.get(f, ""))}</span></p>')

    downloads = row(iso, "btn", "Download ISO")
    for f in isos[1:]:
        downloads += ('\n' + row(f, "btn", "Download light ISO") +
                      '\n<p class="note">The light image has the same desktop, Taoci apps and Firefox. LibreOffice, GIMP, Inkscape, '
                      'Thunderbird, VLC, KeePassXC and Transmission are left out, and you can install them later.</p>')
    return f"""<p class="lead">Live and install images of Taoci GNU/Linux, built every night from the beta branch. Older builds are kept for a few days.</p>
<section class="dl">
<h2>Latest build: {esc(build)}</h2>
{downloads}
<p class="note">Check the download, then write it to a USB stick (replace <code>/dev/sdX</code>; this erases it):</p>
<pre>sha256sum -c SHA256SUMS --ignore-missing
sudo dd if={esc(iso)} of=/dev/sdX bs=4M status=progress oflag=sync</pre>
</section>
<h2>All builds</h2>"""


def repo_intro(root):
    return '<p class="lead">Packages for Taoci GNU/Linux.</p>'


def write(path, text):
    """Write text to path unless it is there already. True when the file changed."""
    try:
        with open(path) as fh:
            if fh.read() == text:
                return False
    except FileNotFoundError:
        os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path + ".tmp", "w") as fh:
        fh.write(text)
    os.replace(path + ".tmp", path)
    return True


def tree_pages(name, root, out):
    changed = write(os.path.join(out, "listing.css"), SITE_CSS.replace("url(assets/", "url(../assets/") + LISTING_CSS)
    seen = set()
    for path, dirs, _files in os.walk(root, followlinks=False):
        rel = os.path.relpath(path, root)
        rel = "" if rel == "." else rel
        dirs[:] = [d for d in dirs if not d.startswith(".")]
        depth = len([p for p in rel.split("/") if p])
        full = f"{name}/{rel}" if rel else name
        css = f'@import url("{"../" * depth or "./"}listing.css");'
        changed += write(os.path.join(out, rel, "index.html"), page("repo", full, listing(path, full), css))
        seen.add(os.path.normpath(os.path.join(out, rel)))
    for path, _dirs, _files in os.walk(out, topdown=False):
        if os.path.normpath(path) not in seen:
            shutil.rmtree(path)
            changed += 1
    print(changed)


def main():
    global SITE_CSS
    kind, root, assets = sys.argv[1], os.path.abspath(sys.argv[2]), sys.argv[3]
    SITE_CSS = open(os.path.join(assets, "site.css")).read()
    global LISTING_CSS, TEMPLATE
    LISTING_CSS = open(os.path.join(HERE, "listing.css")).read()
    TEMPLATE = string.Template(open(os.path.join(HERE, "template.html")).read())
    if kind in ("taoci", "source"):
        tree_pages(kind, root, os.path.abspath(sys.argv[4]))
        return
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
        out = page(kind, rel, intro + listing(path, rel, kind))
        tmp = os.path.join(path, ".index.html.tmp")
        with open(tmp, "w") as fh:
            fh.write(out)
        os.replace(tmp, os.path.join(path, "index.html"))


if __name__ == "__main__":
    main()
