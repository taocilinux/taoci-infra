#!/usr/bin/env python3
"""build/rebuilds.py and release/rebuilds.sh on made-up packages: python3 tests/rebuilds_test.py (needs dpkg)"""
import os
import subprocess
import sys
import tarfile
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).parent.parent
sys.path.insert(0, str(ROOT / "build"))
import rebuilds  # noqa: E402


class Rebuilds(unittest.TestCase):
    def setUp(self):
        t = tempfile.TemporaryDirectory()
        self.addCleanup(t.cleanup)
        self.d = Path(t.name)

    def files(self, *names):
        return [str(self.d / n) for n in names]

    def test_matrix(self):
        (self.d / "HELD").write_text("a1 1-1\nb1 2-1\nc1 3-1\n")
        (self.d / "INDEX").write_text("# head\nsum a1 1-1 a1.amd64.tar\nsum b1 1-9 b1.amd64.tar\n")
        (self.d / "FAILED").write_text("# head\nc1 3-1\n")
        got = rebuilds.matrix(*self.files("HELD", "INDEX", "FAILED"))
        self.assertEqual([(m["source"], m["version"], m["arch"]) for m in got], [("b1", "2-1", "amd64"), ("b1", "2-1", "arm64")])
        (self.d / "HELD").write_text("a1 $(id)\n")
        with self.assertRaises(SystemExit):
            rebuilds.matrix(*self.files("HELD", "INDEX", "FAILED"))

    def test_half_a_source_is_a_failure(self):
        for n in ("a1.amd64.tar", "a1.arm64.tar", "b1.amd64.tar"):
            (self.d / n).write_bytes(b"x")
        wanted = [{"source": s, "version": "2-1", "arch": a} for s in ("a1", "b1") for a in rebuilds.RUNNERS]
        up = rebuilds.take_in(wanted, self.d, *self.files("INDEX", "FAILED"))
        self.assertEqual([Path(u).name for u in up], ["a1.amd64.tar", "a1.arm64.tar"])
        self.assertEqual(rebuilds.rows(self.d / "FAILED"), [["b1", "2-1"]])
        self.assertEqual([r[1:] for r in rebuilds.rows(self.d / "INDEX")], [["a1", "2-1", "a1.amd64.tar"], ["a1", "2-1", "a1.arm64.tar"]])

    def deb(self, package, version, source=None):
        c = self.d / "tree" / "DEBIAN"
        c.mkdir(parents=True, exist_ok=True)
        (c / "control").write_text(f"Package: {package}\nVersion: {version}\nArchitecture: amd64\nMaintainer: x <x@example.org>\n"
                                   + (f"Source: {source}\n" if source else "") + "Description: x\n")
        out = self.d / f"{package}.deb"
        subprocess.run(["dpkg-deb", "-b", str(c.parent), str(out)], check=True, capture_output=True)
        return out

    def test_fetch_takes_only_the_rebuild(self):
        rel = self.d / "web" / "rebuilds-26.12"
        rel.mkdir(parents=True)
        debs = [self.deb("a1", "1:2-1~26.12+taoci1"), self.deb("liba", "9~26.12+taoci1", "a1 (1:2-1~26.12+taoci1)"),
                self.deb("bash", "9-1"), self.deb("other", "1:2-1~26.12+taoci1")]
        for name in ("a1.amd64.tar", "a1.arm64.tar"):
            with tarfile.open(rel / name, "w") as t:
                for p in debs if "amd64" in name else []:
                    t.add(p, p.name)
        (rel / "b1.amd64.tar").write_bytes(b"changed")
        rebuilds.take_in([{"source": "a1", "version": "1:2-1"}], rel, str(rel / "INDEX"), str(rel / "FAILED"))
        with open(rel / "INDEX", "a") as f:
            f.write(f"{'0' * 64} b1 1-1 b1.amd64.tar\n{'0' * 64} c1 1-1 ../../c1.amd64.tar\n")
        env = {**os.environ, "REBUILDS_URL": f"file://{self.d}/web"}
        for _ in range(2):       # the second time from what is there already
            r = subprocess.run(["sh", ROOT / "release/rebuilds.sh", "26.12", self.d / "out"], env=env, capture_output=True, text=True)
            self.assertEqual(r.returncode, 0, r.stderr)
            self.assertEqual(sorted(p.name for p in (self.d / "out/debs").iterdir()), ["a1.deb", "liba.deb"], r.stdout)
            self.assertIn("b1.amd64.tar does not match its checksum", r.stdout)
            self.assertIn("bad file name ../../c1.amd64.tar", r.stdout)


if __name__ == "__main__":
    unittest.main()
