#!/usr/bin/env python3
"""release/upgrade_check.py against small made-up releases. Needs apt: run it in the taoci-aptly image.
    docker run --rm -v "$PWD:/r:ro" taoci-aptly python3 /r/tests/upgrade_check_test.py
"""
import hashlib
import os
import subprocess
import sys
import tempfile
import unittest

SCRIPT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "release", "upgrade_check.py")


def pkg(name, version, **fields):
    extra = "".join(f"{k.replace('_', '-')}: {v}\n" for k, v in fields.items())
    return (f"Package: {name}\nVersion: {version}\nArchitecture: amd64\nMaintainer: t\n{extra}"
            f"Filename: pool/{name}_{version}.deb\nSize: 1\nSHA256: {'0' * 64}\nDescription: t\n\n")


def publish(root, suite, *stanzas):
    d = f"{root}/dists/{suite}/main/binary-amd64"
    os.makedirs(d)
    data = "".join(stanzas).encode()
    with open(f"{d}/Packages", "wb") as f:
        f.write(data)
    with open(f"{root}/dists/{suite}/Release", "w", encoding="utf-8") as f:
        f.write(f"Origin: Taoci\nSuite: {suite}\nCodename: {suite}\nDate: Thu, 03 Dec 2026 00:00:00 UTC\n"
                f"Architectures: amd64\nComponents: main\nSHA256:\n"
                f" {hashlib.sha256(data).hexdigest()} {len(data)} main/binary-amd64/Packages\n")


def check(root, names, *args):
    return subprocess.run([sys.executable, SCRIPT, "1", "2", *args], input="\n".join(names), text=True,
                          capture_output=True, check=False,
                          env={**os.environ, "TAOCI_PUBLIC": root, "COMPONENTS": "main"})


class UpgradeCheck(unittest.TestCase):
    def setUp(self):
        t = tempfile.TemporaryDirectory()
        self.addCleanup(t.cleanup)
        self.root = t.name

    def test_new_library_beside_the_old_one_passes(self):
        publish(self.root, "1", pkg("app", "1", Depends="lib1"), pkg("lib1", "1"))
        publish(self.root, "2", pkg("app", "2", Depends="lib2"), pkg("lib2", "2"))
        r = check(self.root, ["app 1"])
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("1 upgraded, 1 new, 0 kept back", r.stdout)

    def test_upgrade_that_needs_a_removal_is_reported(self):
        publish(self.root, "1", pkg("app", "1"), pkg("plugin", "1"))
        publish(self.root, "2", pkg("app", "2", Conflicts="plugin"), pkg("other", "1"))
        r = check(self.root, ["app", "plugin"])
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertIn("kept back: app 1 -> 2", r.stdout)

    def test_desktop_packages_bring_their_recommendations(self):
        publish(self.root, "1", pkg("base", "1"), pkg("desk", "1", Recommends="theme"), pkg("theme", "1"))
        publish(self.root, "2", pkg("base", "1"), pkg("desk", "2", Conflicts="theme"), pkg("theme", "1"))
        r = check(self.root, ["base"], "--desktop", "desk")
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertIn("3 packages installed", r.stdout)

    def test_debs_folder_is_offered_on_top_of_the_new_release(self):
        publish(self.root, "1", pkg("app", "1"), pkg("plugin", "1"))
        publish(self.root, "2", pkg("app", "2", Conflicts="plugin"), pkg("plugin", "1"))
        d = f"{self.root}/debs"
        os.makedirs(f"{d}/x/DEBIAN")
        with open(f"{d}/x/DEBIAN/control", "w", encoding="utf-8") as f:
            f.write("Package: app\nVersion: 2+taoci1\nArchitecture: amd64\nMaintainer: t <t@t>\nDescription: t\n")
        subprocess.run(["dpkg-deb", "-b", f"{d}/x", f"{d}/app_2+taoci1_amd64.deb"], check=True, capture_output=True)
        self.assertEqual(check(self.root, ["app", "plugin"]).returncode, 1)
        r = check(self.root, ["app", "plugin"], "--debs", d)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)

    def test_updates_suite_counts_as_installed(self):
        publish(self.root, "1", pkg("app", "1"))
        publish(self.root, "1-updates", pkg("app", "3"))
        publish(self.root, "2", pkg("app", "2"))
        r = check(self.root, ["app"])
        self.assertIn("0 upgraded", r.stdout, r.stderr)

    def test_missing_release_is_an_error_and_not_a_pass(self):
        publish(self.root, "1", pkg("app", "1"))
        publish(self.root, "2-updates", pkg("app", "2"))
        r = check(self.root, ["app"])
        self.assertEqual(r.returncode, 2, r.stdout + r.stderr)
        self.assertIn("release 2 is not published", r.stderr)

    def test_unknown_names_are_listed_and_empty_input_is_an_error(self):
        publish(self.root, "1", pkg("app", "1"))
        publish(self.root, "2", pkg("app", "2"))
        self.assertIn("left out: gone", check(self.root, ["app", "gone"]).stdout)
        self.assertEqual(check(self.root, []).returncode, 2)


if __name__ == "__main__":
    unittest.main()
