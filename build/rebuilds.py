#!/usr/bin/env python3
"""Bookkeeping for .github/workflows/rebuild.yml.

  rebuilds.py list HELD INDEX FAILED        the build matrix (JSON) for the held-back fixes not built or tried yet
  rebuilds.py index MATRIX DIR INDEX FAILED take in the tars DIR/<source>.<arch>.tar, print the ones to upload

HELD (from refresh.sh) and FAILED have "<source> <version>" lines, INDEX "<sha256> <source> <version> <file>".
# starts a comment; the files begin with one, because GitHub takes no empty file.
A source counts as built when every architecture is there, half of one would be held back again.
"""
import hashlib
import json
import re
import sys
from pathlib import Path

RUNNERS = {"amd64": "ubuntu-24.04", "arm64": "ubuntu-24.04-arm"}
SOURCE, VERSION = re.compile(r"[a-z0-9][a-z0-9.+-]+"), re.compile(r"[0-9][A-Za-z0-9.+~:-]*")


def rows(path):
    p = Path(path)
    return [l.split() for l in p.read_text().splitlines() if l.strip() and l[0] != "#"] if p.exists() else []


def matrix(held, index, failed):
    seen = {(s, v) for _, s, v, _ in rows(index)} | {(s, v) for s, v in rows(failed)}
    out = []
    for s, v in rows(held):
        if not SOURCE.fullmatch(s) or not VERSION.fullmatch(v):
            sys.exit(f"rebuilds.py: bad line in {held}: {s} {v}")
        if (s, v) not in seen:
            out += [{"source": s, "version": v, "arch": a, "runner": r} for a, r in RUNNERS.items()]
    return out


def take_in(wanted, folder, index, failed):
    have, bad, upload = rows(index), rows(failed), []
    for s, v in sorted({(w["source"], w["version"]) for w in wanted}):
        tars = [Path(folder, f"{s}.{a}.tar") for a in RUNNERS]
        if not all(t.exists() for t in tars):
            bad = [b for b in bad if b[0] != s] + [[s, v]]
            continue
        have = [h for h in have if h[1] != s] + [[hashlib.sha256(t.read_bytes()).hexdigest(), s, v, t.name] for t in tars]
        bad = [b for b in bad if b[0] != s]
        upload += map(str, tars)
    for path, head, lines in ((index, "# sha256 source version file", have), (failed, "# source version", bad)):
        Path(path).write_text(head + "\n" + "".join(" ".join(l) + "\n" for l in lines))
    return upload


if __name__ == "__main__":
    match sys.argv[1:]:
        case ["list", *files] if len(files) == 3:
            print(json.dumps(matrix(*files)))
        case ["index", wanted, *files] if len(files) == 3:
            print("\n".join(take_in(json.loads(Path(wanted).read_text()), *files)))
        case _:
            sys.exit(__doc__)
