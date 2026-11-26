"""Stacked engine patches (a later patch edits lines an earlier one added, as 0044/0047 do on 0022's and pending 0050
on 0009's): the "already applied" checks in scripts/build-codec-cef.sh and scripts/engine-source-state.py reverse the
whole list together, newest first, on a temp copy, instead of each patch alone, and the files must then be exactly as
they were before Dew's patches (HEAD, plus CEF's own patches). Throwaway git trees; no Mac needed.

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
FAKE_TOOLS = {"tools/update_pgo_profiles.py": "import sys\nsys.exit(42)\n", "cef/tools/gn_args.py": ""}


def lines(prefix, n):
    return [f"{prefix} line {i}\n" for i in range(1, n + 1)]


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

    def base(self, files, cef_patches=()):
        """Commits FILES ({path: text or bytes}) as HEAD, with patch.cfg listing CEF_PATCHES ((name, diff text)). CEF's
        patches go on uncommitted, as CEF's checkout does (committed meanwhile, while Dew's patches are made on them)."""
        self.write({"cef/patch/patch.cfg": "patches = [" + "".join(f"{{'name': '{n}'}}," for n, _ in cef_patches) + "]\n",
                    **{f"cef/patch/patches/{n}.patch": text for n, text in cef_patches}, **FAKE_TOOLS, **files})
        git(self.src.parent, "init", "-q", self.src.name)
        git(self.src, "add", "-A")
        git(self.src, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "base")
        self.cef = [self.src / f"cef/patch/patches/{n}.patch" for n, _ in cef_patches]
        self.over_base = 0
        if self.cef:
            self.tree()
            git(self.src, "add", "-A")
            git(self.src, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "cef")
            self.over_base = 1

    def write(self, files):
        for name, data in files.items():
            path = self.src / name
            path.parent.mkdir(parents=True, exist_ok=True)
            if data is None:
                path.unlink()
            else:
                path.write_bytes(data if isinstance(data, bytes) else data.encode())

    def make_patch(self, name, files, binary=False):
        """Writes `files` over the tree (None deletes), saves the diff as <name>.patch and keeps the tree so."""
        self.write(files)
        git(self.src, "add", "-A")
        path = self.patch_dir / f"{name}.patch"
        path.write_text(git(self.src, "diff", "--cached", "--src-prefix=a/", "--dst-prefix=b/",
                            *(["--binary"] if binary else []), "HEAD"))
        git(self.src, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", name)   # the next one stacks on it
        self.over_base += 1
        return path

    def tree(self, *applied):
        """The tree at HEAD plus CEF's patches, then the named Dew patches applied in order."""
        git(self.src, "reset", "-q", "--hard", "HEAD")
        git(self.src, "clean", "-qfd", "-e", "out")
        for p in getattr(self, "cef", []):
            git(self.src, "apply", "-p0", str(p))
        for p in applied:
            git(self.src, "apply", "-p1", str(p))

    def stack(self):
        """A adds lines; B rewrites one of them (stacks on A); C edits two places in another file, far apart."""
        loop, other = lines("loop", 20), lines("other", 40)
        self.base({LOOP: "".join(loop), OTHER: "".join(other)})
        with_a = loop[:10] + ["a: pump returns when idle\n", "a: second line\n"] + loop[10:]
        with_b = loop[:10] + ["b: microsecond schedule\n", "a: second line\n"] + loop[10:]
        with_c = other[:3] + ["c: first hunk\n"] + other[3:30] + ["c: second hunk\n"] + other[30:]
        self.patches = [self.make_patch("0001-a", {LOOP: "".join(with_a)}),
                        self.make_patch("0002-b", {LOOP: "".join(with_b)}),
                        self.make_patch("0003-c", {OTHER: "".join(with_c)})]
        self.reset_to_base()
        self.c_first_hunk_only = "".join(other[:3] + ["c: first hunk\n"] + other[3:])

    def reset_to_base(self):
        git(self.src, "reset", "-q", "--hard", f"HEAD~{self.over_base}")
        self.over_base = 0
        self.tree()

    def check(self, patches=None):
        return ess.check_stack(self.src, patches if patches is not None else self.patches)

    def status(self):
        return git(self.src, "status", "--porcelain"), git(self.src, "diff")

    def test_old_check_refuses_the_stack_and_the_new_one_accepts_it(self):
        self.stack()
        self.tree(*self.patches)
        self.assertEqual(old_per_patch_check(self.src, self.patches), 3)   # 0001 is under 0002: neither way alone
        before = self.status()
        self.assertEqual(self.check(), (None, []))
        self.assertEqual(self.status(), before)   # only a temp copy was touched

    def test_a_missing_or_half_applied_patch_is_refused(self):
        self.stack()
        self.tree(self.patches[0], self.patches[1])
        self.assertIn("0003-c.patch is not (fully) applied", self.check()[0])
        self.tree(self.patches[0], self.patches[2])   # B missing, C applied after it
        self.assertIn("0002-b.patch is not (fully) applied", self.check()[0])
        self.tree(self.patches[0], self.patches[1])
        self.write({OTHER: self.c_first_hunk_only})
        self.assertIn("0003-c.patch is not (fully) applied", self.check()[0])

    def test_a_change_outside_the_list_is_found(self):
        self.stack()
        self.tree(*self.patches)
        self.assertEqual(self.check(self.patches[1:]), (None, [LOOP]))   # A in the tree, only [B, C] listed
        self.write({OTHER: (self.src / OTHER).read_text() + "a stray edit\n"})
        self.assertEqual(self.check(), (None, [OTHER]))

    def test_a_patch_applied_twice_is_found(self):
        """B's lines match a second block, so a loop that applies whatever applies forward puts B on twice."""
        block = ["c1\n", "c2\n", "c3\n", "c4\n", "c5\n", "c6\n"]
        twin = block[:3] + ["a: new\n"] + block[3:]
        top, filler, end = lines("top", 5), lines("filler", 10), lines("end", 5)   # a hunk at line 1 only matches there
        self.base({LOOP: "".join(top + block + filler + twin + end)})
        self.patches = [self.make_patch("0001-a", {LOOP: "".join(top + twin + filler + twin + end)}),
                        self.make_patch("0002-b", {LOOP: "".join(top + block[:3] + ["b: new\n"] + block[3:] + filler + twin
                                                                 + end)})]
        self.reset_to_base()
        self.tree(*self.patches)
        self.assertEqual(old_per_patch_check(self.src, self.patches), 0, "the old loop reapplies B at the twin block")
        self.assertEqual((self.src / LOOP).read_text().count("b: new"), 2)
        self.assertEqual(self.check(), (None, [LOOP]))
        run = self.source_state("--official")
        self.assertEqual(run.returncode, 1)
        self.assertIn("a patch applied twice or a change outside the listed patches", run.stderr)

    def test_every_patch_form_is_read_both_sides_of_a_rename_included(self):
        self.base({"old.cc": "".join(lines("old", 20)), "moved.cc": "moved\n", "img.bin": b"bin\0ary",
                   "run.sh": "echo\n", "plain.cc": "plain\n"})
        self.patches = [self.make_patch("0001-forms", {
            "old.cc": None, "new.cc": "".join(lines("old", 20)) + "edited\n",   # a rename with an edit
            "moved.cc": None, "moved2.cc": "moved\n",                            # a pure rename
            "img.bin": b"bin\0ary2", "empty.h": "",                              # binary; an empty file added
            "plain.cc": None, "café é.cc": "plain\n"}, binary=True)]   # a quoted path
        (self.src / "run.sh").chmod(0o755)   # mode only
        self.patches.append(self.make_patch("0002-mode", {}))
        self.reset_to_base()
        text = self.patches[0].read_text()
        for header in ("rename from old.cc", "rename from moved.cc", "GIT binary patch", "new file mode",
                       '"b/caf\\303\\251 \\303\\251.cc"'):
            self.assertIn(header, text)
        self.assertIn("new mode 100755", self.patches[1].read_text())
        self.assertEqual(ess.patch_paths(self.src, self.patches[0]),
                         {"old.cc", "new.cc", "moved.cc", "moved2.cc", "img.bin", "empty.h", "plain.cc",
                          "café é.cc"})
        self.assertEqual(ess.patch_paths(self.src, self.patches[1]), {"run.sh"})
        self.tree(*self.patches)
        self.assertEqual(self.check(), (None, []))
        self.write({"old.cc": "".join(lines("old", 20))})   # the rename's old side is still there
        self.assertIn("0001-forms.patch is not (fully) applied", self.check()[0])
        self.tree(self.patches[0])   # the mode change missing: git apply reverses it anyway, the replay finds it
        self.assertEqual(self.check(), (None, ["run.sh"]))

    def test_a_path_outside_the_tree_is_refused(self):
        self.stack()
        outside = self.patch_dir / "0009-up.patch"
        outside.write_text("diff --git a/../up.cc b/../up.cc\n--- a/../up.cc\n+++ b/../up.cc\n@@ -1 +1 @@\n-x\n+y\n")
        missing, differing = self.check([outside])
        self.assertTrue("outside the tree" in missing or "can't read it" in missing, missing)
        self.assertEqual(differing, [])

    def test_a_file_cef_patches_too_is_compared_with_head_plus_cef(self):
        other = lines("other", 40)
        cef_other = other[:20] + ["cef: its own line\n"] + other[20:]
        scratch = self.tmp / "scratch"   # CEF's patch, -p0 as CEF writes them
        (scratch / Path(OTHER).parent).mkdir(parents=True)
        (scratch / OTHER).write_text("".join(other))
        git(scratch.parent, "init", "-q", scratch.name)
        git(scratch, "add", "-A")
        (scratch / OTHER).write_text("".join(cef_other))
        cef = git(scratch, "diff", "--no-prefix")
        self.base({OTHER: "".join(other)}, cef_patches=[("chrome_other", cef)])
        self.assertEqual((self.src / OTHER).read_text(), "".join(cef_other))
        with_c = cef_other[:3] + ["c: dew's line\n"] + cef_other[3:]
        self.patches = [self.make_patch("0001-c", {OTHER: "".join(with_c)})]
        self.reset_to_base()
        self.tree(*self.patches)
        self.assertEqual(self.check(), (None, []))
        self.write({OTHER: "".join(other[:3] + ["c: dew's line\n"] + other[3:])})   # CEF's change missing
        self.assertEqual(self.check(), (None, [OTHER]))

    def source_state(self, *args, patches=None):
        return subprocess.run([sys.executable, str(SCRIPTS / "engine-source-state.py"), str(self.src), *args,
                               *map(str, patches if patches is not None else self.patches)],
                              capture_output=True, text=True)

    def test_source_state_check_takes_the_stack_and_refuses_a_gap(self):
        self.stack()
        self.tree(*self.patches)
        for args in ([], ["--official"], ["--patches-only"], ["--patches-only", "--official"]):
            run = self.source_state(*args)
            self.assertEqual(run.returncode, 0, (args, run.stderr))
        self.tree(self.patches[0], self.patches[1])
        for args in ([], ["--patches-only"]):
            run = self.source_state(*args)
            self.assertEqual(run.returncode, 1, args)
            self.assertIn("0003-c.patch is not (fully) applied", run.stderr)
        self.tree(*self.patches)   # A applied, only [B, C] listed: an error only for official builds
        self.assertEqual(self.source_state("--patches-only", patches=self.patches[1:]).returncode, 0)
        self.assertIn("WARNING", self.source_state("--patches-only", patches=self.patches[1:]).stderr)
        self.assertEqual(self.source_state("--patches-only", "--official", patches=self.patches[1:]).returncode, 1)

    def build(self, official=False):
        """Runs build-codec-cef.sh in a fake checkout, up to the build: a fake autoninja (dev) or the PGO download
        (--official) exits 42."""
        root = self.tmp / "root"
        if not root.exists():
            (root / "scripts").mkdir(parents=True)
            for name in ("build-codec-cef.sh", "engine-source-state.py"):
                shutil.copy2(SCRIPTS / name, root / "scripts" / name)
            shutil.copytree(self.patch_dir, root / "docs/engine-cef-patches")
            stock = root / "ThirdParty/cef/cef_binary_158.0.3+g8c29be2+chromium-158.0.8127.18_macosarm64"
            for name in ("include/cef_app.h", "build/libcef_dll_wrapper/libcef_dll_wrapper.a"):
                (stock / name).parent.mkdir(parents=True, exist_ok=True)
                (stock / name).write_text("")
        work = self.tmp / "work"
        (work / "automate-git.py").write_text("")
        (self.src / "out/Release_GN_arm64").mkdir(parents=True, exist_ok=True)
        (work / "src/depot_tools").mkdir(parents=True, exist_ok=True)
        (work / "src/depot_tools/autoninja").write_text("#!/bin/sh\nexit 42\n")
        (work / "src/depot_tools/autoninja").chmod(0o755)
        return subprocess.run(["zsh", str(root / "scripts/build-codec-cef.sh"), *(["--official"] if official else [])],
                              capture_output=True, text=True, env={**os.environ, "CEF_SOURCE_BUILD_DIR": str(work)})

    @unittest.skipUnless(shutil.which("zsh"), "needs zsh")
    def test_build_script_gets_past_its_patch_loop_only_for_a_whole_list(self):
        self.stack()
        self.tree()   # fresh tree: every patch applies forward, as before
        run = self.build()
        self.assertEqual(run.returncode, 42, run.stdout + run.stderr)
        self.assertIn("applied 0002-b.patch", run.stdout)
        self.tree(*self.patches)   # the stack, already applied
        run = self.build()
        self.assertEqual(run.returncode, 42, run.stdout + run.stderr)
        self.assertIn("maybe applied 0001-a.patch", run.stdout)
        self.tree(self.patches[0], self.patches[1])   # C half applied: neither way alone, and the list won't reverse
        self.write({OTHER: self.c_first_hunk_only})
        run = self.build()
        self.assertEqual(run.returncode, 3, run.stdout + run.stderr)
        self.assertIn("patch does not apply: the listed patches don't reverse together", run.stderr)

    @unittest.skipUnless(shutil.which("zsh"), "needs zsh")
    def test_official_build_script_takes_the_stack_and_refuses_a_patch_applied_twice(self):
        self.stack()
        self.tree(*self.patches)
        run = self.build(official=True)
        self.assertEqual(run.returncode, 42, run.stdout + run.stderr)
        shutil.rmtree(self.tmp / "root")
        shutil.rmtree(self.patch_dir)
        self.patch_dir.mkdir()
        shutil.rmtree(self.src)
        self.test_a_patch_applied_twice_is_found()   # leaves A, then B twice
        run = self.build(official=True)
        self.assertEqual(run.returncode, 3, run.stdout + run.stderr)
        self.assertIn("a patch applied twice or a change outside the listed patches", run.stderr)


if __name__ == "__main__":
    unittest.main()
