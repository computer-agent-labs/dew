"""scripts/url-scheme.sh on the app's own Info.plist: a published build takes the `dew` scheme, a dev build doesn't.

Run: python3 -m unittest discover -s scripts/tests
"""
import os
import plistlib
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "scripts" / "url-scheme.sh"
INFO = ROOT / "Config" / "App-Info.plist"


@unittest.skipUnless(Path("/usr/libexec/PlistBuddy").exists(), "needs PlistBuddy (macOS)")
class UrlSchemeTests(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.tmp)
        self.plist = self.tmp / "Info.plist"
        shutil.copy(INFO, self.plist)

    def run_script(self, version):
        env = {**os.environ, "CURRENT_PROJECT_VERSION": version}
        subprocess.run([str(SCRIPT), str(self.plist)], env=env, check=True)
        with self.plist.open("rb") as f:
            return [s for t in plistlib.load(f).get("CFBundleURLTypes", []) for s in t.get("CFBundleURLSchemes", [])]

    def test_dev_build_has_no_dew_scheme(self):
        schemes = self.run_script("0")
        self.assertNotIn("dew", schemes)
        self.assertIn("https", schemes, "the web schemes stay")

    def test_published_build_takes_dew_once(self):
        self.run_script("1234")
        schemes = self.run_script("1234")  # an incremental build runs it again
        self.assertEqual(schemes.count("dew"), 1)
        self.assertIn("https", schemes, "the web schemes stay")


if __name__ == "__main__":
    unittest.main()
