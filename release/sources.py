#!/usr/bin/env python3
"""The source archive: the source of every Debian package a Taoci release distributes.

  sources.py collect ROOT PUBLIC V    find the sources of release V's packages and download the missing ones
  sources.py index ROOT V SUITE...    write dists/SUITE (Release and Sources) for what is complete
  sources.py pending ROOT             files not uploaded yet, as "<source id> <path>" lines
  sources.py uploaded ROOT < ids      mark those source ids as uploaded

ROOT holds pool/, dists/ and state.db. PUBLIC is the published binary tree. Wanted are the Source and version of every
binary in V, V-updates and V-security, and what they name in Built-Using and Static-Built-Using, because code from
those sources is inside our binaries too. Nothing is ever dropped: a replaced security fix was distributed once.

A source is looked up in the Sources index Debian had on the day of the release, then in today's; both are signed by
Debian. What neither has comes from snapshot.debian.org by name and version, checked against its .dsc.
Taoci's own packages are not Debian's, they are listed as "not in Debian".
"""
import concurrent.futures as cf
import datetime as dt
import email.utils
import gzip
import hashlib
import json
import lzma
import os
import re
import sqlite3
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request

COMPONENTS = os.environ.get("COMPONENTS", "main contrib non-free non-free-firmware").split()
SUITE = os.environ.get("DEBIAN_SUITE", "forky")
MIRROR = os.environ.get("DEBIAN_MIRROR", "http://deb.debian.org/debian")
SNAPSHOT = "https://snapshot.debian.org"
KEYRING = os.environ.get("DEBIAN_KEYRING", "/usr/share/keyrings/debian-archive-keyring.gpg")
AGENT = {"User-Agent": "taoci-sources/1"}
snapshot_slots = threading.Semaphore(3)      # snapshot.debian.org turns busy clients away


def log(*a):
    print(dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S+00:00"), "sources:", *a, flush=True)


def fetch(url, tries=5):
    """The body of URL, or None when it does not exist."""
    for n in range(tries):
        try:
            with urllib.request.urlopen(urllib.request.Request(url, headers=AGENT), timeout=90) as r:
                return r.read()
        except urllib.error.HTTPError as e:
            if e.code in (404, 410):
                return None
            err = e
        except (OSError, EOFError) as e:
            err = e
        time.sleep(3 * 2 ** n)
    raise OSError(f"{url}: {err}")


def paragraphs(text):
    for para in re.split(r"\n\s*\n", text):
        if para.strip():
            yield para.strip("\n")


def field(para, name):
    m = re.search(rf"^{re.escape(name)}:[ \t]*(.*(?:\n[ \t].*)*)", para, re.M | re.I)
    return m.group(1) if m else ""


def files_of(para):
    """{name: (sha256, size)} from a Sources paragraph or a .dsc"""
    out = {}
    for line in field(para, "Checksums-Sha256").splitlines():
        parts = line.split()
        if len(parts) == 3:
            if "/" in parts[2] or parts[2].startswith("."):
                raise ValueError(f"bad file name {parts[2]!r}")
            out[parts[2]] = (parts[0], int(parts[1]))
    return out


def wanted_sources(paths):
    """{(source, version)} of the binaries in these Packages files, with what is built into them, and {(binary, version)
    named as built in: its source}. Built-Using has to name sources, but some packages name librust-libc-dev."""
    want, inside, binaries = set(), set(), {}
    for path in paths:
        with open(path, encoding="utf-8", errors="replace") as f:
            for para in paragraphs(f.read()):
                src, ver = field(para, "Source") or field(para, "Package"), field(para, "Version")
                m = re.fullmatch(r"(\S+)\s+\((\S+)\)", src)
                src, ver = m.groups() if m else (src, ver)
                source = src, re.sub(r"~\d\d\.\d\d\+taoci\d+$", "", ver)      # our rebuild of Debian's source (build/rebuild.sh)
                want.add(source)
                binaries[field(para, "Package"), field(para, "Version")] = source
                for f_ in ("Built-Using", "Static-Built-Using"):
                    inside.update(re.findall(r"([a-z0-9][a-z0-9.+-]+)\s+\(=\s*([^)\s]+)\)", field(para, f_)))
    renamed = {t: binaries[t] for t in inside - want if t in binaries}
    return want | {renamed.get(t, t) for t in inside}, renamed


def debian_index(base):
    """{(source, version): (component, paragraph)} of the Sources that Debian signed at BASE"""
    signed = fetch(f"{base}/dists/{SUITE}/InRelease")
    if signed is None:
        raise OSError(f"no InRelease at {base}")
    r = subprocess.run(["gpgv", "--keyring", KEYRING, "--output", "-"], input=signed, capture_output=True)
    if r.returncode:
        raise ValueError(f"{base}: InRelease is not signed by Debian: {r.stderr.decode()[-300:]}")
    hashes = {p[2]: p[0] for p in (l.split() for l in field(r.stdout.decode(), "SHA256").splitlines()) if len(p) == 3}
    out = {}
    for c in COMPONENTS:
        name = f"{c}/source/Sources.xz"
        if name not in hashes:
            continue
        data = fetch(f"{base}/dists/{SUITE}/{c}/source/by-hash/SHA256/{hashes[name]}") or fetch(f"{base}/dists/{SUITE}/{name}")
        if data is None or hashlib.sha256(data).hexdigest() != hashes[name]:
            raise ValueError(f"{base}: {name} does not match its signed checksum")
        for para in paragraphs(lzma.decompress(data).decode("utf-8", "replace")):
            out[field(para, "Package"), field(para, "Version")] = (c, para)
    return out


def from_snapshot(src, ver):
    """(component, paragraph, base) for a source no index has, or None. The paragraph is made from its .dsc."""
    q = urllib.parse.quote
    with snapshot_slots:
        data = fetch(f"{SNAPSHOT}/mr/package/{q(src)}/{q(ver, safe='')}/srcfiles?fileinfo=1")
    if data is None:                         # a binary in Built-Using that the release itself does not have any more
        with snapshot_slots:
            data = fetch(f"{SNAPSHOT}/mr/binary/{q(src)}/")
        for b in json.loads(data or b"{}").get("result", []):
            if b["binary_version"] == ver and (b["source"], b["version"]) != (src, ver):
                return from_snapshot(b["source"], b["version"])
        return None
    for sha1, infos in json.loads(data).get("fileinfo", {}).items():
        for i in infos:
            if i["archive_name"] != "debian" or not i["name"].endswith(".dsc"):
                continue
            with snapshot_slots:
                dsc = fetch(f"{SNAPSHOT}/file/{sha1}")
            if dsc is None or hashlib.sha1(dsc).hexdigest() != sha1:
                continue
            text = re.sub(r"\A-----BEGIN PGP SIGNED MESSAGE-----\n.*?\n\n|\n-----BEGIN PGP SIGNATURE-----.*", "",
                          dsc.decode("utf-8", "replace"), flags=re.S)
            if (field(text, "Source"), field(text, "Version")) != (src, ver) or not files_of(text):
                continue
            path = i["path"].strip("/")
            para = "\n".join(p for p in paragraphs(text))
            para = re.sub(r"^Source:", "Package:", para, count=1, flags=re.M)
            para = re.sub(r"^Checksums-Sha1:.*(?:\n[ \t].*)*\n?", "", para, flags=re.M)
            para = re.sub(r"^(Files:)[ \t]*$", rf"\1\n {hashlib.md5(dsc).hexdigest()} {len(dsc)} {i['name']}", para, flags=re.M)
            para = re.sub(r"^(Checksums-Sha256:)[ \t]*$", rf"\1\n {hashlib.sha256(dsc).hexdigest()} {len(dsc)} {i['name']}",
                          para, flags=re.M)
            para = para.rstrip("\n") + f"\nDirectory: {path}"
            m = re.match(r"pool/([^/]+)/", path + "/")
            if m and m.group(1) in COMPONENTS:
                return m.group(1), para, f"{SNAPSHOT}/archive/debian/{i['first_seen']}"
    return None


def get_file(root, directory, name, sha256, size, bases):
    """Download one file into the pool, from the first base that has it. False when none does."""
    dest = os.path.join(root, directory, name)
    if os.path.exists(dest) and os.path.getsize(dest) == size:
        return True                          # it was checked before it got this name
    os.makedirs(os.path.dirname(dest), exist_ok=True)
    tmp = f"{dest}.{threading.get_ident()}.part"
    for base in bases:
        url = f"{base}/{directory}/{urllib.parse.quote(name)}"
        slot = snapshot_slots if base.startswith(SNAPSHOT) else threading.Semaphore()
        for n in range(4):
            try:
                h = hashlib.sha256()
                with slot, urllib.request.urlopen(urllib.request.Request(url, headers=AGENT), timeout=90) as r, open(tmp, "wb") as f:
                    while block := r.read(1 << 20):
                        h.update(block)
                        f.write(block)
                if h.hexdigest() == sha256 and os.path.getsize(tmp) == size:
                    os.replace(tmp, dest)
                    return True
            except urllib.error.HTTPError as e:
                if e.code in (404, 410):
                    break
            except (OSError, EOFError):
                pass
            time.sleep(3 * 2 ** n)
    if os.path.exists(tmp):
        os.remove(tmp)
    return False


def database(root):
    os.makedirs(root, exist_ok=True)
    db = sqlite3.connect(os.path.join(root, "state.db"), timeout=60)
    db.executescript("""
      create table if not exists source(id integer primary key, name, version, component, para, uploaded default 0,
        unique(name, version));
      create table if not exists wanted(release, name, version, primary key(release, name, version)) without rowid;""")
    return db


def collect(root, public, release):
    db = database(root)
    paths = [p for s in (release, f"{release}-updates", f"{release}-security") for c in COMPONENTS for a in ("amd64", "arm64")
             if os.path.exists(p := f"{public}/dists/{s}/{c}/binary-{a}/Packages")]
    if not paths:
        sys.exit(f"sources: release {release} is not published in {public}")
    want, renamed = wanted_sources(paths)
    with db:
        db.executemany("insert or ignore into wanted values(?,?,?)", ((release, *w) for w in want))
        db.executemany("delete from wanted where release = ? and name = ? and version = ?", ((release, *r) for r in renamed))
    todo = set(db.execute("""select name, version from wanted w where release = ? and not exists
      (select 1 from source s where s.name = w.name and s.version = w.version)""", (release,)))
    log(f"{release}: {len(todo)} source(s) to get")
    ours = {t for t in todo if "taoci" in t[1]}
    todo -= ours
    if not todo:
        return
    with open(f"{public}/dists/{release}/Release", encoding="utf-8") as f:
        day = email.utils.parsedate_to_datetime(field(f.read(), "Date").replace("UTC", "+0000"))
    then = f"{SNAPSHOT}/archive/debian/{day:%Y%m%dT%H%M%SZ}"
    jobs = {}
    for base in (MIRROR, then):
        if todo - jobs.keys():
            have = debian_index(base)
            for t in todo - jobs.keys():
                if t in have:
                    jobs[t] = (*have[t], base)
            log(f"{release}: {len(jobs)} of them known after {base}")
    failed, unknown, rows, done, size = [], [], [], 0, 0

    def save():
        with db:
            db.executemany("insert or ignore into source(name, version, component, para) values(?,?,?,?)", rows)
        rows.clear()

    def one(t):
        found = jobs.get(t) or from_snapshot(*t)
        if not found:
            return t, None, 0
        component, para, base = found
        directory = field(para, "Directory")
        if not re.fullmatch(r"pool/[a-z0-9.+/-]+", directory) or ".." in directory:
            raise ValueError(f"{t}: bad directory {directory!r}")
        files = files_of(para)
        ok = bool(files) and all(get_file(root, directory, n, h, s, dict.fromkeys((MIRROR, base, then))) for n, (h, s) in files.items())
        return t, (component, para) if ok else False, sum(s for _, s in files.values())

    with cf.ThreadPoolExecutor(int(os.environ.get("JOBS", "8"))) as pool:
        for fut in cf.as_completed([pool.submit(one, t) for t in sorted(todo)]):
            try:
                t, got, n = fut.result()
            except Exception as e:           # one bad source must not stop the other 40,000
                log(f"error: {e}")
                failed.append(str(e)[:80])
                continue
            if got:
                rows.append((*t, *got))
                done, size = done + 1, size + n
                if len(rows) == 200:         # each commit waits for the external disk
                    save()
                if done % 1000 == 0:
                    log(f"{release}: {done} done, {size / 1e9:.1f} GB")
            else:
                (failed if got is False else unknown).append(" ".join(t))
    save()
    log(f"{release}: got {done} source(s), {size / 1e9:.1f} GB; {len(failed)} failed: {', '.join(failed[:20])}")
    log(f"{release}: {len(ours) + len(unknown)} not in Debian: {', '.join(sorted([' '.join(o) for o in ours] + unknown)[:60])}")
    if failed:
        sys.exit(1)


def index(root, release, suites):
    db = database(root)
    contents = {}
    for c in COMPONENTS:
        rows = db.execute("""select para from source s join wanted w using(name, version)
          where w.release = ? and s.component = ? order by name, version""", (release, c))
        text = "".join(p + "\n\n" for p, in rows).encode()
        contents[f"{c}/source/Sources"] = text
        contents[f"{c}/source/Sources.xz"] = lzma.compress(text, preset=6)
        contents[f"{c}/source/Sources.gz"] = gzip.compress(text, 6, mtime=0)
    sums = "".join(f" {hashlib.sha256(d).hexdigest()} {len(d):>9} {n}\n" for n, d in contents.items())
    for suite in suites:
        d = os.path.join(root, "dists", suite)
        try:
            with open(f"{d}/Release", encoding="utf-8") as f:
                if f.read().endswith("SHA256:\n" + sums):
                    continue                 # same contents: keep the signed Release
        except FileNotFoundError:
            pass
        for name, data in contents.items():
            folder = os.path.join(d, os.path.dirname(name))
            os.makedirs(f"{folder}/by-hash/SHA256", exist_ok=True)
            for path in (f"{folder}/by-hash/SHA256/{hashlib.sha256(data).hexdigest()}", os.path.join(d, name)):
                with open(path + ".new", "wb") as f:
                    f.write(data)
                os.replace(path + ".new", path)
            for old in os.scandir(f"{folder}/by-hash/SHA256"):       # a client may be reading last week's index
                if time.time() - old.stat().st_mtime > 7 * 86400:
                    os.remove(old.path)
        with open(f"{d}/Release.new", "w", encoding="utf-8") as f:
            f.write(f"Origin: Taoci\nLabel: Taoci GNU/Linux\nSuite: {suite}\nCodename: {release}-source\n"
                    f"Date: {dt.datetime.now(dt.timezone.utc):%a, %d %b %Y %H:%M:%S} UTC\nArchitectures: source\n"
                    f"Components: {' '.join(COMPONENTS)}\nAcquire-By-Hash: yes\n"
                    f"Description: Source packages of Taoci {release}\nSHA256:\n{sums}")
        os.replace(f"{d}/Release.new", f"{d}/Release")
        log(f"{suite}: new index")


def pending(root):
    for i, para in database(root).execute("select id, para from source where not uploaded order by id"):
        for name in files_of(para):
            print(i, f"{field(para, 'Directory')}/{name}")


def uploaded(root):
    db = database(root)
    with db:
        db.executemany("update source set uploaded = 1 where id = ?", ((int(l),) for l in sys.stdin if l.strip()))


def main():
    match sys.argv[1:]:
        case ["collect", root, public, release]:
            collect(root, public, release)
        case ["index", root, release, *suites] if suites:
            index(root, release, suites)
        case ["pending", root]:
            pending(root)
        case ["uploaded", root]:
            uploaded(root)
        case _:
            sys.exit(__doc__)


if __name__ == "__main__":
    main()
