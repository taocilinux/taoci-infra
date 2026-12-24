#!/usr/bin/env python3
"""Can installed systems move to a newer release with a plain `apt upgrade`?

`apt upgrade` never removes a package, so an update that needs a removal is kept back. This simulates an
up-to-date system on release FROM moving to TO and lists every package TO has a newer version of that is not
upgraded. full-upgrade is no yardstick: it keeps some of these back too. Runs in the aptly container:
    release/aptly.sh python3 /release/upgrade_check.py 26.12 27.06 < package-names
    release/aptly.sh python3 /release/upgrade_check.py 26.12 debian < package-names
TO=debian checks today's Debian testing plus the Taoci packages, before a release is cut. The names come from
an ISO's live/filesystem.packages; --desktop adds packages the way the installer's Desktop page does, with
their recommendations. Exit status: 0 nothing kept back, 1 something is, 2 the check could not run.
"""
import argparse
import hashlib
import os
import re
import subprocess
import sys
import tempfile

COMPONENTS = os.environ.get("COMPONENTS", "main contrib non-free non-free-firmware")
PUBLIC = os.environ.get("TAOCI_PUBLIC", "/aptly/public")
DROP = ("Filename:", "Size:", "MD5sum:", "SHA1:", "SHA256:", "Description-md5:")


def release_sources(version, arch):
    if not os.path.isfile(f"{PUBLIC}/dists/{version}/Release"):
        print(f"upgrade-check: release {version} is not published in {PUBLIC}", file=sys.stderr)
        sys.exit(2)
    return [f"deb [trusted=yes arch={arch}] file:{PUBLIC} {s} {COMPONENTS}"
            for s in (version, f"{version}-updates", f"{version}-security")
            if os.path.isfile(f"{PUBLIC}/dists/{s}/Release")]


def folder_source(folder, base, arch):
    """A package source for the .deb files in FOLDER, to try fixes before they are in a release."""
    os.makedirs(f"{base}/debs")
    with open(f"{base}/debs/Packages", "w", encoding="utf-8") as f:
        for name in sorted(os.listdir(folder)):
            if name.endswith((f"_{arch}.deb", "_all.deb")):
                deb = os.path.join(folder, name)
                control = subprocess.run(["dpkg-deb", "-f", deb], capture_output=True, text=True, check=True).stdout
                with open(deb, "rb") as d:
                    digest = hashlib.sha256(d.read()).hexdigest()
                f.write(f"{control}Filename: ./{name}\nSize: {os.path.getsize(deb)}\nSHA256: {digest}\n\n")
    return [f"deb [trusted=yes] file:{base}/debs ./"]


def debian_sources(arch):
    key = "/usr/share/keyrings/debian-archive-keyring.gpg"
    return [f"deb [signed-by={key} arch={arch}] {os.environ.get('DEBIAN_MIRROR', 'http://deb.debian.org/debian')} "
            f"{os.environ.get('DEBIAN_SUITE', 'forky')} {COMPONENTS}",
            f"deb [trusted=yes arch={arch}] file:/taoci-apt {os.environ.get('DEBIAN_SUITE', 'forky')} main"]


class Apt:
    def __init__(self, base, name, arch, sources, status):
        self.dir = os.path.join(base, name)
        for d in ("lists/partial", "cache/archives/partial"):
            os.makedirs(os.path.join(self.dir, d))
        src = os.path.join(self.dir, "sources.list")
        with open(src, "w", encoding="utf-8") as f:
            f.write("\n".join(sources) + "\n")
        opts = {"Debug::NoLocking": 1, "Dir::State": self.dir, "Dir::State::Lists": f"{self.dir}/lists",
                "Dir::Cache": f"{self.dir}/cache",
                "Dir::Cache::Archives": f"{self.dir}/cache/archives", "Dir::Etc::SourceList": src,
                "Dir::Etc::SourceParts": "/nonexistent", "Dir::Etc::Preferences": "/dev/null",
                "Dir::Etc::PreferencesParts": "/nonexistent", "APT::Architecture": arch, "APT::Architectures": arch,
                "APT::Sandbox::User": "", "Acquire::Languages": "none"}
        self.opts = [x for k, v in opts.items() for x in ("-o", f"{k}={v}")]
        self.status = status
        self.run("apt-get", "-qq", "update")

    def run(self, tool, *args):
        p = subprocess.run([tool, *self.opts, "-o", f"Dir::State::status={self.status}", *args], capture_output=True, text=True, check=False,
                           env={**os.environ, "LC_ALL": "C"})
        if p.returncode:
            sys.stderr.write(p.stdout[-1500:] + p.stderr[-3000:])
            print(f"upgrade-check: {tool} {args[0]} failed", file=sys.stderr)
            sys.exit(2)
        return p.stdout


def planned(out):
    """Inst lines as {package: (old version or None, new version)}, and the removed packages."""
    inst, gone = {}, []
    for line in out.splitlines():
        if m := re.match(r"Inst (\S+) (?:\[([^]]*)\] )?\((\S+)", line):
            inst[m[1].split(":")[0]] = (m[2], m[3])
        elif m := re.match(r"Remv (\S+)", line):
            gone.append(m[1].split(":")[0])
    return inst, gone


def write_status(apt, installed, path):
    wanted = {f"{p}={v[1]}" for p, v in installed.items()}
    names, seen = sorted(wanted), set()
    with open(path, "w", encoding="utf-8") as f:
        for i in range(0, len(names), 400):
            for stanza in apt.run("apt-cache", "show", *names[i:i + 400]).split("\n\n"):
                fields = dict(re.findall(r"^(Package|Version): (.*)$", stanza, re.M))
                key = f"{fields.get('Package')}={fields.get('Version')}"
                if key not in wanted or key in seen:
                    continue
                seen.add(key)
                keep = [ln for ln in stanza.strip().splitlines() if not ln.startswith(DROP)]
                f.write("\n".join([keep[0], "Status: install ok installed", *keep[1:]]) + "\n\n")
    return len(seen)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("old")
    ap.add_argument("new")
    ap.add_argument("--arch", default="amd64")
    ap.add_argument("--debs", help="folder of .deb files to offer on top of the new release")
    ap.add_argument("--desktop", default="", help="extra packages, installed with their recommendations")
    a = ap.parse_args()
    names = sorted({ln.split()[0].split(":")[0] for ln in sys.stdin if ln.strip()})
    if not names:
        print("upgrade-check: no package names on standard input", file=sys.stderr)
        return 2
    with tempfile.TemporaryDirectory() as t:
        empty, status = f"{t}/empty", f"{t}/status"
        open(empty, "w", encoding="utf-8").close()
        old = Apt(t, "old", a.arch, release_sources(a.old, a.arch), empty)
        known = set(old.run("apt-cache", "pkgnames").split())
        unknown = [n for n in names if n not in known]
        installed, _ = planned(old.run("apt-get", "-s", "install", "--no-install-recommends",
                                       *[n for n in names if n in known]))
        count = write_status(old, installed, status)
        if a.desktop:
            old.status = status
            added, _ = planned(old.run("apt-get", "-s", "install", "--install-recommends", *a.desktop.split()))
            old.status = empty
            installed.update(added)
            count = write_status(old, installed, status)
        if count != len(installed):
            print(f"upgrade-check: {len(installed)} packages planned, {count} described", file=sys.stderr)
            return 2
        sources = debian_sources(a.arch) if a.new == "debian" else release_sources(a.new, a.arch)
        if a.debs:
            sources += folder_source(a.debs, t, a.arch)
        new = Apt(t, "new", a.arch, sources, status)
        plain, gone = planned(new.run("apt", "-s", "upgrade"))
        newer = re.findall(r"^([^/\s]+)/\S+ (\S+) \S+ \[upgradable from: ([^]]+)\]",
                           new.run("apt", "list", "--upgradable"), re.M)
    upgraded = {p for p, v in plain.items() if v[0]}
    behind = sorted((p, v, was) for p, v, was in newer if p not in upgraded)
    print(f"{a.old} to {a.new} on {a.arch}: {count} packages installed, {len(upgraded)} upgraded, "
          f"{len(plain) - len(upgraded)} new, {len(behind)} kept back by apt upgrade")
    if unknown:
        print(f"not in {a.old}, left out: {' '.join(unknown)}")
    if gone:
        print(f"apt upgrade removes: {' '.join(sorted(gone))}")
    for p, v, was in behind:
        print(f"  kept back: {p} {was} -> {v}")
    return 1 if behind else 0


if __name__ == "__main__":
    sys.exit(main())
