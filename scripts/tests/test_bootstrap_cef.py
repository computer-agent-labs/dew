"""scripts/bootstrap-cef.sh's downloads, suspended and resumed while they run (Ctrl-Z then fg), in a fake checkout with
a stand-in curl.

Run: python3 -m unittest discover -s scripts/tests
"""
import hashlib
import os
import re
import shutil
import subprocess
import tarfile
import tempfile
import unittest
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parents[1]
CEF_VERSION = re.search(r'^CEF_VERSION="([^"]+)"', (SCRIPTS / "bootstrap-cef.sh").read_text(), re.M).group(1)
UUID = "4C4C4418-5555-3144-A119-0123456789AB"
# Resumes the process group argv[1] from half a second on, every 0.1 s (for 30 s at most), until the file argv[2] is
# there.
RESUMER = ("import os, signal, sys, time\n"
           "time.sleep(0.5)\n"
           "for _ in range(300):\n"
           "    if os.path.exists(sys.argv[2]): break\n"
           "    try: os.killpg(int(sys.argv[1]), signal.SIGCONT)\n"
           "    except ProcessLookupError: break\n"
           "    time.sleep(0.1)\n")

# Stands in for curl: copies $FAKE_CURL_FROM to its -o file, prints 200 for -w, and halfway suspends its whole process
# group (the script). A process outside the group resumes it: from half a second on, every 0.1 s until the stand-in has
# written its marker (after the stop), so a stand-in that stops late can't leave the group stopped.
FAKE_CURL = """#!/usr/bin/env python3
import os, shutil, signal, subprocess, sys
args = sys.argv[1:]
out = args[args.index("-o") + 1]
marker = out + ".resumed"
subprocess.Popen([sys.executable, "-c", %r, str(os.getpgrp()), marker], start_new_session=True)
os.killpg(os.getpgrp(), signal.SIGSTOP)
open(marker, "w").close()
shutil.copyfile(os.environ["FAKE_CURL_FROM"], out)
if "-w" in args:
    print("200", end="")
""" % RESUMER


@unittest.skipUnless(shutil.which("zsh"), "needs zsh")
class BootstrapSuspendTests(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.tmp)
        self.root = self.tmp / "root"
        (self.root / "scripts").mkdir(parents=True)
        (self.root / "Config").mkdir()
        shutil.copy2(SCRIPTS / "bootstrap-cef.sh", self.root / "scripts")
        self.bin = self.tmp / "bin"
        self.bin.mkdir()
        (self.bin / "curl").write_text(FAKE_CURL)
        (self.bin / "curl").chmod(0o755)

    def archive(self, name, dist, mode):
        """An archive at self.tmp / NAME holding an empty dist folder DIST (its engine has no Mach-O slice)."""
        folder = self.tmp / "content" / dist / "Release"
        folder.mkdir(parents=True)
        path = self.tmp / name
        with tarfile.open(path, f"w:{mode}") as tar:
            tar.add(self.tmp / "content" / dist, arcname=dist)
        return path

    def run_bootstrap(self, archive, *args):
        env = {**os.environ, "PATH": f"{self.bin}:{os.environ['PATH']}", "FAKE_CURL_FROM": str(archive)}
        return subprocess.run(["zsh", str(self.root / "scripts/bootstrap-cef.sh"), *args], capture_output=True,
                              text=True, timeout=60, start_new_session=True, env=env)

    def test_a_suspended_stock_download_is_kept(self):
        name = "cef_binary_1.2.3+gabc+chromium-1.0.0.1_macosarm64"
        run = self.run_bootstrap(self.archive("stock.tar.bz2", name, "bz2"), "--stock", "1.2.3+gabc+chromium-1.0.0.1")
        self.assertNotIn("couldn't download", run.stderr, run.stdout + run.stderr)
        self.assertTrue((self.root / "ThirdParty/cef" / name).is_dir(), run.stdout + run.stderr)
        self.assertIn(f"{name}'s engine has no arm64 slice", run.stderr)   # the empty dist, unpacked

    def test_a_suspended_pinned_engine_download_is_used(self):
        dist = f"cef_binary_{CEF_VERSION}_macosarm64_codecs_patched_official"
        archive = self.archive("engine.tar.gz", dist, "gz")
        sha = hashlib.sha256(archive.read_bytes()).hexdigest()
        pin = (f"cef_version={CEF_VERSION}\nurl=https://example.invalid/engine.tar.gz\nsha256={sha}\ndist={dist}\n"
               f"uuid={UUID}\n")
        (self.root / "Config/public-engine").write_text(pin)
        run = self.run_bootstrap(archive, "--engine", "published")
        self.assertIn(f"Engine (arm64): Dew's release engine {UUID}", run.stderr, run.stdout + run.stderr)
        self.assertIn(f"{dist}'s engine has no arm64 slice: not linked as current", run.stderr)


if __name__ == "__main__":
    unittest.main()
