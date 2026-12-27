#!/usr/bin/env python3
"""The other direction of installable.sh: release packages that a security update breaks.

  rdeps.py DISTS V COMPONENTS ARCHS

Compares the release and its -updates with and without V-security (DISTS/<suite>/<component>/binary-<arch>/Packages) and
prints one line per source:

  take <source> <why>    its package installed before -security and does not now; refresh.sh gets testing's newer build
  drop <source> <why>    the package and what it misses are from this one source, so -security has only half of it
"""
import functools
import re
import subprocess
import sys
from pathlib import Path

OPS = {"=": "eq", ">=": "ge", "<<": "lt", ">>": "gt", "<=": "le", "<": "le", ">": "ge"}
RELATION = re.compile(r"\s*([a-zA-Z0-9][a-zA-Z0-9.+-]+)(?::\w+)?(?:\s*\(\s*([<>=]+)\s*([^)\s]+)\s*\))?")
FIELDS = re.compile(r"^(Package|Version|Source|Depends|Pre-Depends|Provides|Breaks|Conflicts): (.*)$", re.M)


@functools.lru_cache(None)
def holds(version, op, wanted):
    return subprocess.run(["dpkg", "--compare-versions", version, OPS[op], wanted]).returncode == 0


def relations(text):
    """[[(name, op, version), ...alternatives], ...]"""
    return [[m.groups() for alt in part.split("|") if (m := RELATION.match(alt))] for part in text.split(",") if part.strip()]


def source(pkg):
    return pkg.get("Source", pkg["Package"]).split()[0]


class Suite:
    """The newest version of every package in some Packages files."""

    def __init__(self, paths, below=None):
        self.packages = dict(below.packages) if below else {}
        for path in paths:
            if not path.exists():
                continue
            for para in path.read_text(encoding="utf-8", errors="replace").split("\n\n"):
                pkg = dict(FIELDS.findall(para))
                old = self.packages.get(pkg.get("Package"))
                if pkg and (not old or holds(pkg["Version"], ">>", old["Version"])):
                    self.packages[pkg["Package"]] = pkg
        self.provided = {}
        for pkg in self.packages.values():
            for (name, _, version), *_ in relations(pkg.get("Provides", "")):
                self.provided.setdefault(name, []).append(version)

    def has(self, name, op, version):
        if name in self.packages and (not op or holds(self.packages[name]["Version"], op, version)):
            return True
        return any(not op or (v and holds(v, op, version)) for v in self.provided.get(name, []))

    def missing(self, pkg):
        """the dependencies of PKG that nothing here satisfies"""
        deps = relations(pkg.get("Pre-Depends", "")) + relations(pkg.get("Depends", ""))
        return [d for d in deps if d and not any(self.has(*alt) for alt in d)]

    def broken_by(self, pkg):
        """{name: relation} of the packages here that PKG breaks at their version. Without a version it is a choice
        between two packages, and that was so before."""
        rels = relations(pkg.get("Breaks", "")) + relations(pkg.get("Conflicts", ""))
        return {n: (n, op, v) for (n, op, v), *_ in filter(None, rels)
                if op and n != pkg["Package"] and n in self.packages and holds(self.packages[n]["Version"], op, v)}


def text(alternatives):
    return " | ".join(n + (f" ({op} {v})" if op else "") for n, op, v in alternatives)


def broken(before, after):
    out = {}
    new = {n for n, p in after.packages.items() if before.packages.get(n, {}).get("Version") != p["Version"]}
    for name, pkg in after.packages.items():
        if name in new:                      # installable.sh has tried those
            was = before.broken_by(before.packages[name]) if name in before.packages else {}
            for other, rel in after.broken_by(pkg).items():
                if other not in new and other not in was:
                    out.setdefault(source(after.packages[other]), ("take", f"{name} {pkg['Version']} breaks {text([rel])}"))
            continue
        missing = after.missing(pkg)
        if not missing:
            continue
        for dep in missing:
            if any(before.has(*alt) for alt in dep):
                half = any(n in new and source(after.packages[n]) == source(pkg) for n, _, _ in dep)
                why = f"{name} {pkg['Version']} needs {text(dep)}"
                if half or source(pkg) not in out:
                    out[source(pkg)] = ("drop" if half else "take", why)
    return out


def main():
    if len(sys.argv) != 5:
        sys.exit(__doc__)
    dists, v, components, archs = sys.argv[1:]
    found = {}
    for arch in archs.replace(",", " ").split():
        def files(suite):
            return [Path(dists, suite, c, f"binary-{arch}", "Packages") for c in components.split()]
        before = Suite(files(v) + files(f"{v}-updates"))
        for src, (action, why) in broken(before, Suite(files(f"{v}-security"), before)).items():
            if src not in found or action == "drop":
                found[src] = (action, f"{why} ({arch})")
    for src, (action, why) in sorted(found.items()):
        print(action, src, why)


if __name__ == "__main__":
    main()
