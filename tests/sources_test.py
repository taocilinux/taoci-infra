#!/usr/bin/env python3
"""release/sources.py on made-up packages, without a network: python3 tests/sources_test.py"""
import contextlib
import gzip
import hashlib
import io
import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent.parent / "release"))
import sources  # noqa: E402

PACKAGES = """Package: samba
Version: 2:4.25.4+dfsg-1

Package: libldb2
Source: samba (2:4.25.4+dfsg-1)
Version: 2:2.11.0+samba4.25.4+dfsg-1

Package: mercurial
Version: 7.2.6-2~26.12+taoci1

Package: age
Version: 1.3.1-2+b4
Source: age (1.3.1-2)
Static-Built-Using: golang-1.27 (= 1.27.1-1), rust-cc (= 1.2.3-1)
Description: x
 Built-Using: fake (= 1)
"""
DSC = b"""-----BEGIN PGP SIGNED MESSAGE-----
Hash: SHA512

Format: 3.0 (quilt)
Source: age
Version: 1.3.1-2
Checksums-Sha1:
 aa 5 age_1.3.1.orig.tar.gz
Checksums-Sha256:
 %s 5 age_1.3.1.orig.tar.gz
Files:
 bb 5 age_1.3.1.orig.tar.gz

-----BEGIN PGP SIGNATURE-----
zzz
-----END PGP SIGNATURE-----
""" % hashlib.sha256(b"hello").hexdigest().encode()


class Sources(unittest.TestCase):
    def setUp(self):
        t = tempfile.TemporaryDirectory()
        self.addCleanup(t.cleanup)
        self.root = t.name

    def test_wanted(self):
        p = Path(self.root, "Packages")
        p.write_text(PACKAGES)
        self.assertEqual(sources.wanted_sources([str(p)])[0], {
            ("samba", "2:4.25.4+dfsg-1"), ("mercurial", "7.2.6-2"), ("age", "1.3.1-2"), ("golang-1.27", "1.27.1-1"), ("rust-cc", "1.2.3-1")})

    def test_binaries_in_built_using(self):
        p = Path(self.root, "Packages")
        p.write_text("Package: librust-libc-dev\nSource: rust-libc (0.2.186-1)\nVersion: 0.2.186-1+b1\n\n"
                     "Package: openrgb\nVersion: 1.0-1\nBuilt-Using: librust-libc-dev (= 0.2.186-1+b1), gone-dev (= 2-1), openrgb (= 1.0-1)\n")
        want, renamed = sources.wanted_sources([str(p)])
        self.assertEqual(want, {("rust-libc", "0.2.186-1"), ("openrgb", "1.0-1"), ("gone-dev", "2-1")})
        self.assertEqual(renamed, {("librust-libc-dev", "0.2.186-1+b1"): ("rust-libc", "0.2.186-1")})

    def test_file_names_stay_in_the_pool(self):
        for name in ("../../x", "a/b", ".bashrc"):
            with self.assertRaises(ValueError):
                sources.files_of(f"Checksums-Sha256:\n aa 1 {name}")

    def test_snapshot_paragraph(self):
        sha1 = hashlib.sha1(DSC).hexdigest()
        info = {"fileinfo": {sha1: [{"archive_name": "debian", "name": "age_1.3.1-2.dsc", "path": "/pool/main/a/age", "first_seen": "20260101T000000Z"}]}}
        urls = {f"{sources.SNAPSHOT}/file/{sha1}": DSC, f"{sources.SNAPSHOT}/mr/package/age/1.3.1-2/srcfiles?fileinfo=1": json.dumps(info).encode()}
        self.addCleanup(setattr, sources, "fetch", sources.fetch)
        sources.fetch = lambda url, tries=5: urls.get(url)
        component, para, base = sources.from_snapshot("age", "1.3.1-2")
        self.assertEqual((component, base[-16:]), ("main", "20260101T000000Z"))
        self.assertEqual(sources.files_of(para), {"age_1.3.1-2.dsc": (hashlib.sha256(DSC).hexdigest(), len(DSC)),
                                                  "age_1.3.1.orig.tar.gz": (hashlib.sha256(b"hello").hexdigest(), 5)})
        self.assertTrue(para.startswith("Format: 3.0 (quilt)\nPackage: age\n") and para.endswith("\nDirectory: pool/main/a/age"))
        self.assertNotIn("PGP", para)
        self.assertIsNone(sources.from_snapshot("age", "9"))
        # a binary's name and version lead to its source
        urls[f"{sources.SNAPSHOT}/mr/binary/age-dev/"] = b'{"result": [{"binary_version": "1.3.1-2+b4", "source": "age", "version": "1.3.1-2"}]}'
        self.assertEqual(sources.from_snapshot("age-dev", "1.3.1-2+b4"), (component, para, base))
        self.assertIsNone(sources.from_snapshot("age-dev", "1.3.1-2+b5"))

    def test_index_and_upload_list(self):
        db = sources.database(self.root)
        with db:
            for n, v in (("age", "1"), ("age", "2"), ("zoo", "1")):
                db.execute("insert into source(name, version, component, para) values(?,?,'main',?)",
                           (n, v, f"Package: {n}\nVersion: {v}\nDirectory: pool/main/{n}\nChecksums-Sha256:\n aa 1 {n}_{v}.dsc"))
                db.execute("insert into wanted values(?,?,?)", ("26.12" if n == "age" else "27.06", n, v))
        with contextlib.redirect_stdout(io.StringIO()):
            sources.index(self.root, "26.12", ["26.12-source", "current-source"])
        d = Path(self.root, "dists/current-source")
        text = (d / "main/source/Sources").read_text()
        self.assertEqual((text.count("Package: age"), text.count("zoo")), (2, 0))
        self.assertEqual(gzip.decompress((d / "main/source/Sources.gz").read_bytes()).decode(), text)
        release = (d / "Release").read_text()
        self.assertIn("Suite: current-source\nCodename: 26.12-source\n", release)
        self.assertIn(hashlib.sha256(text.encode()).hexdigest(), release)
        (d / "Release").write_text(release.replace("Date: ", "Date: old "))
        with contextlib.redirect_stdout(io.StringIO()):
            sources.index(self.root, "26.12", ["current-source"])
        self.assertIn("Date: old", (d / "Release").read_text(), "unchanged contents keep the signed Release")
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            sources.pending(self.root)
        self.assertEqual(out.getvalue().splitlines(), ["1 pool/main/age/age_1.dsc", "2 pool/main/age/age_2.dsc", "3 pool/main/zoo/zoo_1.dsc"])
        self.addCleanup(setattr, sys, "stdin", sys.stdin)
        sys.stdin = io.StringIO("1\n3\n")
        sources.uploaded(self.root)
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            sources.pending(self.root)
        self.assertEqual(out.getvalue(), "2 pool/main/age/age_2.dsc\n")


if __name__ == "__main__":
    unittest.main()
