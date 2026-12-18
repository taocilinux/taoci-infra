#!/usr/bin/env python3
"""Pick the Debian security fixes a frozen Taoci release needs.

Inputs: the Debian security tracker JSON (security-tracker.debian.org/tracker/data/json) and the Packages
files of the release's suites (release, -updates, -security). For every source package in the release
that has a CVE marked resolved in Debian testing at a version newer than the release's, print
"<source> <fixed version>" (the highest such fix). The caller pulls that source's binaries from the
current testing mirror when the mirror has reached the fixed version.

  security.py tracker.json SUITE Packages [Packages ...]
"""
import json
import subprocess
import sys


def newer(a, b):
    return subprocess.run(["dpkg", "--compare-versions", a, "gt", b]).returncode == 0


def valid(v):
    return subprocess.run(["dpkg", "--validate-version", v], capture_output=True).returncode == 0


def tracker_version(v):
    """The tracker sometimes writes "2.0.37-" (that upstream version, any Debian revision), which dpkg rejects.
    "2.0.37" sorts below every "2.0.37-N", so it keeps that meaning for newer() and for aptly's Version (>= ...)."""
    v = v.strip()
    if v.endswith("-"):
        v = v[:-1]
    return v if v and valid(v) else None


def release_sources(paths):
    """{source: highest version in the release's suites}"""
    have = {}
    for path in paths:
        with open(path, encoding="utf-8", errors="replace") as f:
            for para in f.read().split("\n\n"):
                fields = dict(l.split(": ", 1) for l in para.splitlines() if ": " in l and not l.startswith(" "))
                if "Package" not in fields:
                    continue
                src = fields.get("Source", fields["Package"])
                ver = fields["Version"]
                if " (" in src:                       # "Source: foo (1.2-3)" when binary and source versions differ
                    src, ver = src[:-1].split(" (", 1)
                if src not in have or newer(ver, have[src]):
                    have[src] = ver
    return have


def main():
    tracker, suite, *packages = sys.argv[1:]
    with open(tracker) as f:
        data = json.load(f)
    have = release_sources(packages)
    for src, cves in sorted(data.items()):
        if src not in have:
            continue
        best = None
        for info in cves.values():
            rel = info.get("releases", {}).get(suite, {})
            fixed = rel.get("fixed_version")
            if rel.get("status") != "resolved" or not fixed or fixed == "0":
                continue
            fixed = tracker_version(fixed)
            if fixed is None:
                print(f"security.py: {src}: skipping bad tracker version {rel.get('fixed_version')!r}", file=sys.stderr)
                continue
            if newer(fixed, have[src]) and (best is None or newer(fixed, best)):
                best = fixed
        if best:
            print(src, best)


if __name__ == "__main__":
    main()
