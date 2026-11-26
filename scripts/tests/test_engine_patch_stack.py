"""Stacked engine patches (a later patch edits lines an earlier one added, as 0044/0047 do on 0022's and pending 0050
on 0009's): the "already applied" checks in scripts/build-codec-cef.sh and scripts/engine-source-state.py reverse the
whole list together, newest first, on a temp copy, instead of each patch alone. A throwaway git tree with three
patches, B on A's lines. No Mac needed.

Run: python3 -m unittest discover -s scripts/tests
"""
import importlib.util
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

SCRIPTS = Path(__file__).resolve().parent.parent
spec = importlib.util.spec_from_file_location("engine_source_state", SCRIPTS / "engine-source-state.py")
ess = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ess)

LOOP = "cef/libcef/browser/browser_message_loop.cc"
OTHER = "chrome/browser/other.cc"
BASE = {LOOP: "".join(f"loop line {i}\n" for i in range(1, 21)),
        OTHER: "".join(f"other line {i}\n" for i in range(1, 41)),
        "cef/patch/patch.cfg": "patches = []\n"}


def git(cwd, *args):
    return subprocess.run(["git", "-C", str(cwd), *args], capture_output=True, text=True, check=True).stdout


def old_per_patch_check(src, patches):
    """The check before stacking: each patch applies forward or reverses alone, or exit 3."""
    for p in patches:
        if subprocess.run(["git", "-C", str(src), "apply", "--check", "-p1", str(p)], capture_output=True).returncode == 0:
            git(src, "apply", "-p1", str(p))
        elif subprocess.run(["git", "-C", str(src), "apply", "--check", "--reverse", "-p1", str(p)],
                            capture_output=True).returncode != 0:
            return 3
    return 0


class PatchStackTest(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="patch-stack-test."))
        self.addCleanup(shutil.rmtree, self.tmp)
        self.src = self.tmp / "work/src/chromium/src"
        self.patch_dir = self.tmp / "patches"
        self.patch_dir.mkdir(parents=True)
        self.write(BASE)
        git(self.src, "init", "-q")
        git(self.src, "add", "-A")
        git(self.src, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "base")
        # A adds lines; B rewrites one of them (stacks on A); C edits two places in another file, far apart.
        loop = BASE[LOOP].splitlines(keepends=True)
        with_a = loop[:10] + ["a: pump returns when idle\n", "a: second line\n"] + loop[10:]
        with_b = with_a[:10] + ["b: microsecond schedule\n", "a: second line\n"] + loop[10:]
        other = BASE[OTHER].splitlines(keepends=True)
        with_c = other[:3] + ["c: first hunk\n"] + other[3:30] + ["c: second hunk\n"] + other[30:]
        self.patches = [self.make_patch("0001-a", {LOOP: "".join(with_a)}),
                        self.make_patch("0002-b", {LOOP: "".join(with_b)}),
                        self.make_patch("0003-c", {OTHER: "".join(with_c)})]
        self.c_first_hunk_only = "".join(other[:3] + ["c: first hunk\n"] + other[3:])

    def write(self, files):
        for name, text in files.items():
            (self.src / name).parent.mkdir(parents=True, exist_ok=True)
            (self.src / name).write_text(text)

    def make_patch(self, name, files):
        """Writes `files` over the tree, saves the diff as <name>.patch and leaves the tree so (patches build up)."""
        self.write(files)
        path = self.patch_dir / f"{name}.patch"
        path.write_text(git(self.src, "diff"))
        git(self.src, "add", "-A")
        return path

    def tree(self, *applied):
        """Resets the tree to the base commit, then applies the named patches in order."""
        git(self.src, "reset", "-q", "--hard", "HEAD")
        for p in applied:
            git(self.src, "apply", "-p1", str(p))

    def status(self):
        return git(self.src, "status", "--porcelain"), git(self.src, "diff")

    def test_old_check_refuses_the_stack_and_the_new_one_accepts_it(self):
        self.tree(*self.patches)
        self.assertEqual(old_per_patch_check(self.src, self.patches), 3)   # 0001 is under 0002: neither way alone
        before = self.status()
        self.assertIsNone(ess.not_applied(self.src, self.patches))
        self.assertEqual(self.status(), before)   # only a temp copy was touched

    def test_a_missing_patch_is_refused(self):
        self.tree(self.patches[0], self.patches[1])
        self.assertEqual(ess.not_applied(self.src, self.patches), self.patches[2])
        self.tree(self.patches[0], self.patches[2])   # B missing, C applied after it
        self.assertEqual(ess.not_applied(self.src, self.patches), self.patches[1])

    def test_a_half_applied_patch_is_refused(self):
        self.tree(self.patches[0], self.patches[1])
        self.write({OTHER: self.c_first_hunk_only})
        self.assertEqual(ess.not_applied(self.src, self.patches), self.patches[2])

    def run_source_state(self, *args):
        return subprocess.run([sys.executable, str(SCRIPTS / "engine-source-state.py"), str(self.src), *args,
                               *map(str, self.patches)], capture_output=True, text=True)

    def test_source_state_check_takes_the_stack_and_refuses_a_gap(self):
        self.tree(*self.patches)
        for args in ([], ["--official"], ["--patches-only"]):
            run = self.run_source_state(*args)
            self.assertEqual(run.returncode, 0, (args, run.stderr))
        self.tree(self.patches[0], self.patches[1])
        for args in ([], ["--patches-only"]):
            run = self.run_source_state(*args)
            self.assertEqual(run.returncode, 1, args)
            self.assertIn("0003-c.patch is not (fully) applied", run.stderr)

    @unittest.skipUnless(shutil.which("zsh"), "needs zsh")
    def test_build_script_gets_past_its_patch_loop_only_for_a_whole_list(self):
        """Runs build-codec-cef.sh's own patch loop in a fake checkout, up to the build (a fake autoninja exits 42)."""
        root = self.tmp / "root"
        (root / "scripts").mkdir(parents=True)
        for name in ("build-codec-cef.sh", "engine-source-state.py"):
            shutil.copy2(SCRIPTS / name, root / "scripts" / name)
        shutil.copytree(self.patch_dir, root / "docs/engine-cef-patches")
        work = self.tmp / "work"
        (work / "automate-git.py").write_text("")
        (self.src / "out/Release_GN_arm64").mkdir(parents=True)
        (work / "src/depot_tools").mkdir(parents=True)
        (work / "src/depot_tools/autoninja").write_text("#!/bin/sh\nexit 42\n")
        (work / "src/depot_tools/autoninja").chmod(0o755)

        def build():
            return subprocess.run(["zsh", str(root / "scripts/build-codec-cef.sh")], capture_output=True, text=True,
                                  env={**os.environ, "CEF_SOURCE_BUILD_DIR": str(work)})

        self.tree()   # fresh tree: every patch applies forward, as before
        run = build()
        self.assertEqual(run.returncode, 42, run.stdout + run.stderr)
        self.assertIn("applied 0002-b.patch", run.stdout)
        self.tree(*self.patches)   # the stack, already applied
        run = build()
        self.assertEqual(run.returncode, 42, run.stdout + run.stderr)
        self.assertIn("maybe applied 0001-a.patch", run.stdout)
        self.tree(self.patches[0], self.patches[1])   # C half applied: neither way alone, and the list won't reverse
        self.write({OTHER: self.c_first_hunk_only})
        run = build()
        self.assertEqual(run.returncode, 3, run.stdout + run.stderr)
        self.assertIn("patch does not apply", run.stderr)


if __name__ == "__main__":
    unittest.main()
