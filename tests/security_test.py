#!/usr/bin/env python3
"""release/security.py on made-up tracker data: python3 tests/security_test.py (needs dpkg)"""
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).parent.parent / "release" / "security.py"


def cve(status, fixed=None, urgency="medium", sid=None):
    forky = {"status": status, "urgency": urgency, **({"fixed_version": fixed} if fixed else {})}
    return {"releases": {"forky": forky, **({"sid": {"status": "resolved", "fixed_version": sid}} if sid else {})}}


TRACKER = {
    # ours is 1.2-3+taoci1, made from Debian's 1.2-3
    "ours": {
        "CVE-1-NEXT-REVISION": cve("resolved", "1.2-4"),
        "CVE-1-STABLE-UPDATE": cve("resolved", "1.2-3+deb14u1"),     # sorts below +taoci1
        "CVE-1-OPEN": cve("open"),
        "CVE-1-OPEN-FIXED-IN-SID": cve("open", sid="1.3-1"),
        "CVE-1-ALREADY-IN-BASE": cve("resolved", "1.2-3"),
        "CVE-1-OLDER": cve("resolved", "1.1-1"),
        "CVE-1-NOT-AFFECTED": cve("resolved", "0"),
        "CVE-1-UNIMPORTANT": cve("open", urgency="unimportant"),
        "CVE-1-BACKPORTED": cve("resolved", "1.2-5"),
    },
    "debians": {"CVE-2-FIXED": cve("resolved", "2.0-2"), "CVE-2-OPEN": cve("open")},
    "linux": {"CVE-3-KERNEL": cve("resolved", "7.3.8-1")},
}
PACKAGES = """\
Package: libours1
Source: ours
Version: 1.2-3+taoci1

Package: debians
Version: 2.0-1

Package: linux-image-7.3.6-taoci
Source: linux-taoci
Version: 7.3.6-1+taoci1

Package: grub-btrfs
Version: 4.14-1taoci1
"""


class Security(unittest.TestCase):
    def run_script(self, *options, fixed=None, packages=PACKAGES):
        with tempfile.TemporaryDirectory() as d:
            d = Path(d)
            (d / "tracker.json").write_text(json.dumps(TRACKER))
            (d / "Packages").write_text(packages)
            if fixed:
                (d / "fixed").write_text(fixed)
                options += ("--fixed", str(d / "fixed"))
            return subprocess.run([sys.executable, SCRIPT, *options, d / "tracker.json", "forky", d / "Packages"],
                                  capture_output=True, text=True, check=True)

    def flagged(self, **kw):
        return {line.split()[2]: line for line in self.run_script("--owned", **kw).stdout.splitlines()}

    def test_flags_what_is_open_in_ours(self):
        self.assertEqual(set(self.flagged()), {
            "CVE-1-NEXT-REVISION", "CVE-1-STABLE-UPDATE", "CVE-1-OPEN", "CVE-1-OPEN-FIXED-IN-SID", "CVE-1-BACKPORTED",
            "CVE-3-KERNEL"})

    def test_line_format(self):
        lines = self.flagged()
        self.assertEqual(lines["CVE-1-STABLE-UPDATE"], "ours 1.2-3+taoci1 CVE-1-STABLE-UPDATE medium 1.2-3+deb14u1")
        self.assertEqual(lines["CVE-1-OPEN"], "ours 1.2-3+taoci1 CVE-1-OPEN medium none")
        self.assertEqual(lines["CVE-1-OPEN-FIXED-IN-SID"], "ours 1.2-3+taoci1 CVE-1-OPEN-FIXED-IN-SID medium 1.3-1")

    def test_our_own_fix_counts_from_the_version_that_has_it(self):
        self.assertNotIn("CVE-1-BACKPORTED", self.flagged(fixed="ours CVE-1-BACKPORTED 1.2-3+taoci1\n"))
        self.assertIn("CVE-1-BACKPORTED", self.flagged(fixed="# not out yet\nours CVE-1-BACKPORTED 1.2-3+taoci2\n"))

    def test_debians_newer_version_replaces_ours(self):
        newer = PACKAGES + "\nPackage: libours1\nSource: ours\nVersion: 1.2-6\n"
        self.assertNotIn("CVE-1-OPEN", self.flagged(packages=newer))

    def test_package_debian_does_not_track_is_named(self):
        self.assertIn("grub-btrfs 4.14-1taoci1: not in Debian's tracker", self.run_script("--owned").stderr)

    def test_list_for_refresh_is_unchanged(self):
        # what refresh.sh reads: "<source> <fixed version>", from the versions as apt compares them
        self.assertEqual(self.run_script().stdout, "debians 2.0-2\nours 1.2-5\n")

    def test_rebuild_has_debians_fixes(self):
        rebuilt = "Package: debians\nVersion: {}~26.12+taoci1\n"
        self.assertEqual(self.run_script(packages=rebuilt.format("2.0-2")).stdout, "")
        self.assertEqual(self.run_script(packages=rebuilt.format("2.0-1")).stdout, "debians 2.0-2\n")
        self.assertEqual(self.run_script("--owned", packages=rebuilt.format("2.0-2")).stdout, "")


if __name__ == "__main__":
    unittest.main()
