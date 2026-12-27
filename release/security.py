#!/usr/bin/env python3
"""Pick the Debian security fixes a frozen Taoci release needs.

Inputs: the Debian security tracker JSON (security-tracker.debian.org/tracker/data/json) and the Packages
files of the release's suites (release, -updates, -security). For every source package in the release
that has a CVE marked resolved in Debian testing at a version newer than the release's, print
"<source> <fixed version>" (the highest such fix). The caller pulls that source's binaries from the
current testing mirror when the mirror has reached the fixed version.

  security.py tracker.json SUITE Packages [Packages ...]

With --owned it instead reports the CVEs that are open in packages Taoci changed (a version that carries
"taoci"), and refresh.sh takes no part in it. Debian's fixed version does not always replace those: apt sorts
1.2-3+deb14u1 below our 1.2-3+taoci1. So each CVE is compared with the Debian version ours was made from.
FILE lists what a +taociN version already fixed itself, one "<source> <CVE> <our version>" per line.

  security.py --owned [--fixed FILE] tracker.json SUITE Packages [Packages ...]

One line per CVE: "<source> <our version> <CVE> <urgency> <Debian version with the fix, or none>"
"""
import json
import re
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


def debian_version(v):
    """Our unchanged rebuild 1.2-3~26.12+taoci1 (build/rebuild.sh) has the fixes of Debian's 1.2-3."""
    return re.sub(r"~\d\d\.\d\d\+taoci\d+$", "", v)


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
                ver = debian_version(ver)
                if src not in have or newer(ver, have[src]):
                    have[src] = ver
    return have


def owned_report(data, suite, have, fixed_here):
    """CVEs open in the sources of `have` whose version carries "taoci", as printable lines."""
    lines = []
    for src, ver in sorted(have.items()):
        if "taoci" not in ver:
            continue
        base = re.sub(r"\+?taoci\d*$", "", ver)
        name = src if src in data else src.removesuffix("-taoci")     # our kernel's source is linux-taoci
        if name not in data:
            print(f"security.py: {src} {ver}: not in Debian's tracker, watch its upstream", file=sys.stderr)
            continue
        for cve, info in sorted(data[name].items()):
            rel = info.get("releases", {}).get(suite, {})
            done = fixed_here.get((src, cve))
            if rel.get("urgency") == "unimportant" or (done and not newer(done, ver)):
                continue
            if rel.get("status") == "resolved":
                fix = tracker_version(rel.get("fixed_version") or "0")
                if fix is None or fix == "0" or not newer(fix, base):
                    continue
            elif rel.get("status") == "open":        # unfixed in testing; unstable may have the fix to take over
                sid = info["releases"].get("sid", {})
                fix = sid.get("fixed_version") if sid.get("status") == "resolved" else None
            else:
                continue
            lines.append(f"{src} {ver} {cve} {rel.get('urgency') or 'unknown'} {fix or 'none'}".replace("not yet assigned", "unassigned"))
    return lines


def main():
    args = sys.argv[1:]
    owned = args[:1] == ["--owned"]
    fixed_here = {}
    if owned:
        args = args[1:]
        if args[:1] == ["--fixed"]:
            with open(args[1]) as f:
                rows = [l.split() for l in f if l.strip() and not l.startswith("#")]
            fixed_here = {(src, cve): ver for src, cve, ver in rows}
            args = args[2:]
    tracker, suite, *packages = args
    with open(tracker) as f:
        data = json.load(f)
    have = release_sources(packages)
    if owned:
        for line in owned_report(data, suite, have, fixed_here):
            print(line)
        return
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
