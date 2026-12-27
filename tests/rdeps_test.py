#!/usr/bin/env python3
"""release/rdeps.py on made-up suites: python3 tests/rdeps_test.py (needs dpkg)"""
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).parent.parent / "release" / "rdeps.py"


def pkg(name, version, **fields):
    return f"Package: {name}\nVersion: {version}\n" + "".join(f"{k.replace('_', '-')}: {v}\n" for k, v in fields.items())


RELEASE = [pkg("libz1", "1.5-4", Source="libz"), pkg("python3-z", "0.25-1+b3", Source="python-z (0.25-1)", Depends="libz1 (>= 1.5~), libz1 (<< 1.6~)"),
           pkg("ftpd", "1.3.9-1", Provides="ftpd-abi-1.3.9e"), pkg("ftpd-mod-x", "1-1", Depends="ftpd-abi-1.3.9e"),
           pkg("web-core", "6.11-4", Source="web", Depends="web-data (= 6.11-4)"), pkg("web-data", "6.11-4", Source="web"),
           pkg("never", "1-1", Depends="nowhere"), pkg("fine", "1-1", Depends="libz1 (>= 1.5) | nowhere"),
           pkg("old-plugin", "1-1"), pkg("mta-a", "1-1", Conflicts="mta-b"), pkg("mta-b", "1-1")]


class Rdeps(unittest.TestCase):
    def run_script(self, security):
        with tempfile.TemporaryDirectory() as d:
            for suite, packages in (("26.12", RELEASE), ("26.12-security", security)):
                p = Path(d, suite, "main/binary-amd64/Packages")
                p.parent.mkdir(parents=True)
                p.write_text("\n".join(packages))
            r = subprocess.run([sys.executable, SCRIPT, d, "26.12", "main contrib", "amd64"], capture_output=True, text=True)
            self.assertEqual(r.returncode, 0, r.stderr)
            return [l.split()[:2] for l in r.stdout.splitlines()]

    def test_no_update_breaks_nothing(self):
        self.assertEqual(self.run_script([]), [])

    def test_update_that_a_release_package_cannot_use(self):
        self.assertEqual(self.run_script([pkg("libz1", "1.6-1", Source="libz")]), [["take", "python-z"]])
        self.assertEqual(self.run_script([pkg("libz1", "1.6-1", Source="libz"), pkg("python3-z", "0.25-1+b4", Source="python-z (0.25-1)", Depends="libz1 (>= 1.6)")]), [])

    def test_provided_name_that_goes_away(self):
        self.assertEqual(self.run_script([pkg("ftpd", "1.3.10-1", Provides="ftpd-abi-1.3.10")]), [["take", "ftpd-mod-x"]])

    def test_half_a_source(self):
        self.assertEqual(self.run_script([pkg("web-data", "6.14-2", Source="web")]), [["drop", "web"]])

    def test_breaks(self):
        self.assertEqual(self.run_script([pkg("fine", "1-2", Breaks="old-plugin (<< 2)")]), [["take", "old-plugin"]])
        self.assertEqual(self.run_script([pkg("mta-a", "1-2", Conflicts="mta-b")]), [])


if __name__ == "__main__":
    unittest.main()
