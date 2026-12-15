"""Stacked engine patches (a later patch edits lines an earlier one added, as 0044/0047 do on 0022's and 0050 on
0009's): scripts/build-codec-cef.sh and scripts/engine-source-state.py replay the list in order on a temp copy of the
files as they were before Dew's patches (HEAD, plus CEF's own patches) and compare the tree with each step, instead of
reversing patches. Throwaway git trees; no Mac needed.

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
from unittest import mock

SCRIPTS = Path(__file__).resolve().parent.parent
spec = importlib.util.spec_from_file_location("engine_source_state", SCRIPTS / "engine-source-state.py")
ess = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ess)

LOOP = "cef/libcef/browser/browser_message_loop.cc"
OTHER = "chrome/browser/other.cc"
CAFE = "chrome/browser/café.cc"
NAIVE = "chrome/browser/naïve.sh"   # only CEF changes it: its mode
INACTIVE = "chrome/browser/inactive.cc"   # only an inactive conditional CEF entry would change it
# CEF's gn_args.py as far as build-codec-cef.sh uses it: on this (arm64) Mac, an x64 config only when asked.
GN_ARGS = """import os
def GetAllPlatformConfigs(build_args, quiet=False):
    cpus = ["arm64"] + (["x64"] if os.environ.get("CEF_ENABLE_AMD64") == "1" else [])
    return {"Release_GN_" + c: [("target_cpu", c), ("defines", os.environ.get("GN_DEFINES", ""))] for c in cpus}
def GetConfigFileContents(args):
    return "\\n".join(k + '="' + v + '"' for k, v in args)
"""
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


# Stands in for engine-source-state.py in a fake checkout: for --applied-count, it suspends its whole process group
# (the build), then runs the real check. A process outside the group resumes it: from half a second on, every 0.1 s
# (for 30 s at most) until the stand-in has written its marker (after the stop), so a stand-in that stops late can't
# leave the group stopped.
RESUMER = ("import os, signal, sys, time\n"
           "time.sleep(0.5)\n"
           "for _ in range(300):\n"
           "    if os.path.exists(sys.argv[2]): break\n"
           "    try: os.killpg(int(sys.argv[1]), signal.SIGCONT)\n"
           "    except ProcessLookupError: break\n"
           "    time.sleep(0.1)\n")
SUSPENDING_CHECK = """import os, signal, subprocess, sys
here = os.path.dirname(os.path.abspath(__file__))
if "--applied-count" in sys.argv:
    marker = os.path.join(here, "resumed")
    subprocess.Popen([sys.executable, "-c", %r, str(os.getpgrp()), marker], start_new_session=True)
    os.killpg(os.getpgrp(), signal.SIGSTOP)
    open(marker, "w").close()
os.execv(sys.executable, [sys.executable, os.path.join(here, "engine-source-state-real.py"), *sys.argv[1:]])
""" % RESUMER
# Stands in for engine-source-state.py: for --applied-count, it interrupts its whole process group (the build), as
# Ctrl-C would.
INTERRUPTING_CHECK = """import os, signal, sys, time
if "--applied-count" in sys.argv:
    os.killpg(os.getpgrp(), signal.SIGINT)
    time.sleep(5)
"""


class PatchStackTest(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="patch-stack-test."))
        self.addCleanup(shutil.rmtree, self.tmp)
        self.src = self.tmp / "work/src/chromium/src"
        self.patch_dir = self.tmp / "patches"
        self.patch_dir.mkdir(parents=True)

    def base(self, files, cef_patches=()):
        """Commits FILES ({path: text or bytes}) as HEAD, with patch.cfg listing CEF_PATCHES ((name, diff text[,
        condition variable])). CEF's patches go on uncommitted, as CEF's checkout does (skipping one whose condition
        variable isn't in the environment; committed meanwhile, while Dew's patches are made on them)."""
        cfg = "".join(f"{{'name': '{c[0]}'" + (f", 'condition': '{c[2]}'" if len(c) > 2 else "") + "}," for c in cef_patches)
        self.write({"cef/patch/patch.cfg": f"patches = [{cfg}]\n",
                    **{f"cef/patch/patches/{c[0]}.patch": c[1] for c in cef_patches}, **FAKE_TOOLS, **files})
        git(self.src.parent, "init", "-q", self.src.name)
        git(self.src, "add", "-A")
        git(self.src, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "base")
        self.cef = [self.src / f"cef/patch/patches/{c[0]}.patch" for c in cef_patches if len(c) < 3 or c[2] in os.environ]
        self.over_base = 0
        if self.cef:
            self.tree()
            git(self.src, "add", "-A")
            git(self.src, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "cef")
            self.over_base = 1

    def environ(self, values):
        patcher = mock.patch.dict(os.environ, values)
        patcher.start()
        self.addCleanup(patcher.stop)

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
        return ess.applied_prefix(self.src, patches if patches is not None else self.patches)

    def patch_from(self, name, before, after, *diff_args):
        """<name>.patch: the diff from BEFORE to AFTER ({path: text or None}), made in a scratch repository."""
        scratch = self.tmp / f"scratch-{name}"
        for path, text in before.items():
            (scratch / path).parent.mkdir(parents=True, exist_ok=True)
            (scratch / path).write_text(text)
        git(scratch.parent, "init", "-q", scratch.name)
        git(scratch, "add", "-A")
        git(scratch, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "before")
        for path, text in after.items():
            if text is None:
                (scratch / path).unlink()
            else:
                if (scratch / path).is_dir():
                    shutil.rmtree(scratch / path)   # a folder emptied above
                (scratch / path).parent.mkdir(parents=True, exist_ok=True)
                (scratch / path).write_text(text)
        git(scratch, "add", "-A")
        path = self.patch_dir / f"{name}.patch"
        path.write_text(git(scratch, "diff", "--cached", "--src-prefix=a/", "--dst-prefix=b/", *diff_args))
        return path

    def status(self):
        return git(self.src, "status", "--porcelain"), git(self.src, "diff")

    def test_old_check_refuses_the_stack_and_the_new_one_accepts_it(self):
        self.stack()
        self.tree(*self.patches)
        self.assertEqual(old_per_patch_check(self.src, self.patches), 3)   # 0001 is under 0002: neither way alone
        before = self.status()
        self.assertEqual(self.check(), (3, None))
        self.assertEqual(self.status(), before)   # only a temp copy was touched

    def test_a_tree_holding_the_first_patches_is_a_prefix_and_anything_else_is_refused(self):
        self.stack()
        self.tree()
        self.assertEqual(self.check(), (0, None))
        self.tree(self.patches[0])
        self.assertEqual(self.check(), (1, None))
        self.tree(self.patches[0], self.patches[2])   # B missing in the middle
        k, why = self.check()
        self.assertIsNone(k)
        self.assertIn("at different points of the list", why)
        self.tree(self.patches[0], self.patches[1])
        self.write({OTHER: self.c_first_hunk_only})   # C half applied
        self.assertEqual(self.check(), (None, f"{OTHER} matches no point of the listed patches (before them, or after "
                                              "any of them in order): a patch applied twice or a change outside the "
                                              "listed patches"))

    def test_a_change_outside_the_list_is_found(self):
        self.stack()
        self.tree(*self.patches)
        with self.assertRaisesRegex(ValueError, "0002-b.patch doesn't apply to the files as they were before Dew's "
                                                "patches plus the 0 listed before it: a broken patch set"):
            self.check(self.patches[1:])   # A in the tree, only [B, C] listed: B has nothing to go on
        self.write({OTHER: (self.src / OTHER).read_text() + "a stray edit\n"})
        self.assertIn(f"{OTHER} matches no point", self.check()[1])

    def twin(self):
        """B's lines match a second block, so a loop that forward-applies whatever applies puts B on twice."""
        block = ["c1\n", "c2\n", "c3\n", "c4\n", "c5\n", "c6\n"]
        twin = block[:3] + ["a: new\n"] + block[3:]
        top, filler, end = lines("top", 5), lines("filler", 10), lines("end", 5)   # a hunk at line 1 only matches there
        self.base({LOOP: "".join(top + block + filler + twin + end)})
        self.patches = [self.make_patch("0001-a", {LOOP: "".join(top + twin + filler + twin + end)}),
                        self.make_patch("0002-b", {LOOP: "".join(top + block[:3] + ["b: new\n"] + block[3:] + filler + twin
                                                                 + end)})]
        self.reset_to_base()

    def test_a_twin_block_is_accepted_once_and_found_twice(self):
        self.twin()
        self.tree(*self.patches)
        self.assertEqual(self.check(), (2, None))
        self.assertEqual(old_per_patch_check(self.src, self.patches), 0, "the old loop reapplies B at the twin block")
        self.assertEqual((self.src / LOOP).read_text().count("b: new"), 2)
        self.assertIn(f"{LOOP} matches no point", self.check()[1])
        run = self.source_state("--official")
        self.assertEqual(run.returncode, 1)
        self.assertIn("a patch applied twice or a change outside the listed patches", run.stderr)

    def test_an_offset_patch_whose_reverse_picks_an_earlier_identical_block_is_accepted(self):
        block = ["c1\n", "c2\n", "c3\n", "c4\n", "c5\n", "c6\n"]
        twin = block[:3] + ["new\n"] + block[3:]
        top, filler, end = lines("top", 5), lines("filler", 10), lines("end", 5)
        base = top + twin + filler + block + end
        self.base({LOOP: "".join(base)})
        more = top[:1] + lines("a", 30) + top[1:]
        self.patches = [self.patch_from("0001-a", {LOOP: "".join(base)}, {LOOP: "".join(more + twin + filler + block + end)}),
                        self.patch_from("0002-p", {LOOP: "".join(base)}, {LOOP: "".join(top + twin + filler + twin + end)})]
        self.tree(*self.patches)   # P goes on 30 lines below where it was written, at the only block it fits
        self.assertEqual((self.src / LOOP).read_text(), "".join(more + twin + filler + twin + end))
        reversed_ = self.tmp / "reversed"
        shutil.copytree(self.src, reversed_)
        git(reversed_, "apply", "--reverse", "-p1", str(self.patches[1]))
        self.assertEqual((reversed_ / LOOP).read_text(), "".join(more + block + filler + twin + end),
                         "reversing P takes the earlier identical block (nearer where P was written)")
        self.assertEqual(self.check(), (2, None))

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
        self.assertEqual(self.check(), (2, None))
        self.tree(self.patches[0])   # the mode change missing: a prefix
        self.assertEqual(self.check(), (1, None))
        self.tree(*self.patches)
        self.write({"old.cc": "".join(lines("old", 20))})   # the rename's old side is still there
        k, why = self.check()
        self.assertIsNone(k)
        self.assertIn("old.cc not at its end", why)

    def test_unsupported_forms_and_paths_outside_the_tree_are_refused_by_name(self):
        self.base({"a.cc": "".join(lines("a", 20)), "d/x.cc": "x\n"})
        copy = self.patch_from("0001-copy", {"a.cc": "".join(lines("a", 20))},
                               {"a.cc": "".join(lines("a", 20)), "b.cc": "".join(lines("a", 20))},
                               "-C", "--find-copies-harder")
        self.assertIn("copy from a.cc", copy.read_text())
        with self.assertRaisesRegex(ValueError, "0001-copy.patch: git copy patches aren't supported"):
            self.check([copy])
        edit = self.patch_from("0003-mail", {"a.cc": "".join(lines("a", 20))}, {"a.cc": "".join(lines("a", 20)) + "z\n"})
        mail = self.patch_dir / "0003-mail.patch"   # git format-patch: a message line may read like a header
        mail.write_text("From 0000000000000000000000000000000000000000 Mon Sep 17 00:00:00 2001\nFrom: t <t@t>\n"
                        "Subject: [PATCH] mail\n\ncopy from the old pump\nrename from its first name\n---\n a.cc | 1 +\n\n"
                        + edit.read_text() + "-- \n2.43.0\n")
        self.assertEqual(self.check([mail]), (0, None))
        self.tree(mail)
        self.assertEqual(self.check([mail]), (1, None))
        self.tree()
        folder = self.patch_from("0002-folder", {"d/x.cc": "x\n"}, {"d/x.cc": None, "d": "now a file\n"})
        with self.assertRaisesRegex(ValueError, "d is a directory and a file in the listed patches: a patch that turns "
                                                "a directory into a file \\(or back\\) isn't supported"):
            self.check([folder])
        outside = self.patch_dir / "0009-up.patch"
        outside.write_text("diff --git a/../up.cc b/../up.cc\n--- a/../up.cc\n+++ b/../up.cc\n@@ -1 +1 @@\n-x\n+y\n")
        with self.assertRaisesRegex(ValueError, "outside the tree|can't read it"):
            self.check([outside])
        run = self.source_state("--patches-only", patches=[copy])
        self.assertEqual(run.returncode, 1)
        self.assertIn("ERROR: 0001-copy.patch: git copy patches aren't supported", run.stderr)

    def test_a_file_cef_patches_too_is_compared_with_head_plus_cef(self):
        other = lines("other", 40)
        cef_other = other[:20] + ["cef: its own line\n"] + other[20:]
        scratch = self.tmp / "scratch"   # CEF's patches, -p0 as CEF writes them
        (scratch / Path(OTHER).parent).mkdir(parents=True)
        (scratch / OTHER).write_text("".join(other))
        cafe, quoted = lines("cafe", 30), '"chrome/browser/caf\\303\\251.cc"'   # git quotes a non-ASCII path
        cef_cafe = cafe[:20] + ["cef: set but empty\n"] + cafe[20:]
        (scratch / CAFE).write_text("".join(cafe))
        git(scratch.parent, "init", "-q", scratch.name)
        git(scratch, "add", "-A")
        (scratch / OTHER).write_text("".join(cef_other))
        (scratch / CAFE).write_text("".join(cef_cafe))
        cef, cef_empty = git(scratch, "diff", "--no-prefix", "--", OTHER), git(scratch, "diff", "--no-prefix", "--", CAFE)
        self.assertIn(quoted, cef_empty)
        cef_mode = f"diff --git {OTHER} {OTHER}\nold mode 100644\nnew mode 100755\n"   # a mode-only CEF patch
        cafe_mode = f"diff --git {quoted} {quoted}\nold mode 100644\nnew mode 100755\n"   # the same, on a quoted path
        naive = '"chrome/browser/na\\303\\257ve.sh"'
        naive_mode = f"diff --git {naive} {naive}\nold mode 100644\nnew mode 100755\n"
        inactive = f"diff --git {INACTIVE} {INACTIVE}\n--- {INACTIVE}\n+++ {INACTIVE}\n@@ -1 +1 @@\n-inactive\n+stale\n"
        self.environ({"PATCH_TEST_SET_EMPTY": ""})   # CEF's patcher applies an entry whose variable is set, even to ""
        self.base({OTHER: "".join(other), CAFE: "".join(cafe), NAIVE: "echo\n", INACTIVE: "inactive\n"},
                  cef_patches=[("chrome_other", cef), ("chrome_other_mode", cef_mode), ("chrome_cafe_mode", cafe_mode),
                               ("chrome_naive_mode", naive_mode), ("inactive", inactive, "PATCH_TEST_UNSET"),
                               ("set_but_empty", cef_empty, "PATCH_TEST_SET_EMPTY"),
                               ("not_here", cef.replace("its own", "a conditional"),
                                "PATCH_TEST_OTHER_UNSET")])   # skipped, as CEF's patcher skips it
        self.assertEqual((self.src / OTHER).read_text(), "".join(cef_other))
        self.assertTrue(os.access(self.src / OTHER, os.X_OK))
        self.assertTrue(os.access(self.src / CAFE, os.X_OK))
        with_c = cef_other[:3] + ["c: dew's line\n"] + cef_other[3:]
        self.patches = [self.make_patch("0001-c", {OTHER: "".join(with_c), CAFE: "dew's line\n" + "".join(cef_cafe)})]
        self.reset_to_base()
        self.tree(*self.patches)
        self.assertEqual(self.check(), (1, None))
        self.assertTrue(os.access(self.src / NAIVE, os.X_OK))
        run = self.source_state("--official")   # the whole gate: a CEF-only mode change is CEF's
        self.assertEqual(run.returncode, 0, run.stderr)
        self.write({INACTIVE: "stale\n"})   # an inactive entry's change gets no credit
        run = self.source_state("--official")
        self.assertEqual(run.returncode, 1)
        self.assertIn(f"ERROR: {INACTIVE} is changed, but no listed patch or CEF patch touches it", run.stderr)
        self.tree(*self.patches)
        (self.src / CAFE).chmod(0o644)   # CEF's mode change on the quoted path missing
        self.assertIn(f"{CAFE} matches no point", self.check()[1])
        self.tree(*self.patches)
        self.write({CAFE: "dew's line\n" + "".join(cafe)})   # the set-but-empty entry's change missing
        (self.src / CAFE).chmod(0o755)
        self.assertIn(f"{CAFE} matches no point", self.check()[1])
        self.tree(*self.patches)
        self.write({OTHER: "".join(other[:3] + ["c: dew's line\n"] + other[3:])})   # CEF's change missing
        self.assertIn(f"{OTHER} matches no point", self.check()[1])
        self.tree(*self.patches)
        (self.src / OTHER).chmod(0o644)   # CEF's mode change missing
        self.assertIn(f"{OTHER} matches no point", self.check()[1])

    def test_a_dew_patch_on_a_cef_renamed_path_is_refused_by_name(self):
        self.base({"moved.cc": "".join(lines("moved", 10))}, cef_patches=[
            ("chrome_move", "diff --git moved.cc renamed.cc\nsimilarity index 100%\nrename from moved.cc\n"
                            "rename to renamed.cc\n")])
        self.assertTrue((self.src / "renamed.cc").is_file())
        to = self.make_patch("0001-to", {"renamed.cc": "".join(lines("moved", 10)) + "dew\n"})   # the new side
        back = self.make_patch("0002-back", {"moved.cc": "dew's own\n"})   # the old side, made again
        self.reset_to_base()
        for patch, name in ((to, "renamed.cc"), (back, "moved.cc")):
            with self.assertRaisesRegex(ValueError, f"{name} is a side of a rename or copy in CEF's chrome_move.patch: "
                                                    "a Dew patch touching a CEF-renamed path isn't supported"):
                self.check([patch])

    def test_a_cef_rename_or_copy_fails_closed_where_one_side_is_named_twice(self):
        self.base({"api.cc": "".join(lines("api", 10)), "from.cc": "".join(lines("from", 10))}, cef_patches=[
            ("chrome_redo", "diff --git api.cc impl.cc\nsimilarity index 100%\nrename from api.cc\nrename to impl.cc\n"
                            "diff --git api.cc api.cc\nnew file mode 100644\n--- /dev/null\n+++ api.cc\n@@ -0,0 +1 @@\n"
                            "+made again\n"),   # renamed away, then made again: both directions name api.cc
            ("chrome_copy", "diff --git from.cc to.cc\nsimilarity index 100%\ncopy from from.cc\ncopy to to.cc\n")])
        self.assertEqual((self.src / "api.cc").read_text(), "made again\n")
        dew = self.make_patch("0001-api", {"api.cc": "made again\ndew\n"})
        self.reset_to_base()
        with self.assertRaisesRegex(ValueError, "CEF's chrome_redo.patch renames or copies a file and touches api.cc"):
            self.check([dew])
        self.write({"from.cc": "stray\n"})   # the copy leaves its source alone: no credit for an edit there
        run = self.source_state("--official", patches=[])
        self.assertEqual(run.returncode, 1)
        self.assertIn("CEF's chrome_copy.patch renames or copies a file", run.stderr)

    def source_state(self, *args, patches=None):
        return subprocess.run([sys.executable, str(SCRIPTS / "engine-source-state.py"), str(self.src), *args,
                               *map(str, patches if patches is not None else self.patches)],
                              capture_output=True, text=True)

    def test_source_state_check_takes_the_stack_and_refuses_the_rest(self):
        self.stack()
        self.tree(*self.patches)
        for args in ([], ["--official"], ["--patches-only"], ["--patches-only", "--official"]):
            run = self.source_state(*args)
            self.assertEqual(run.returncode, 0, (args, run.stderr))
        self.assertEqual(self.source_state("--applied-count").stdout, "3\n")
        self.tree(self.patches[0], self.patches[1])   # a prefix: fine to count, not to build
        self.assertEqual(self.source_state("--applied-count").stdout, "2\n")
        for args in ([], ["--patches-only"]):
            run = self.source_state(*args)
            self.assertEqual(run.returncode, 1, args)
            self.assertIn("only the first 2 listed patches are in the tree: 0003-c.patch", run.stderr)
        self.tree(*self.patches)   # a stray edit: an error only for official builds
        self.write({OTHER: (self.src / OTHER).read_text() + "a stray edit\n"})
        run = self.source_state("--patches-only")
        self.assertEqual(run.returncode, 0)
        self.assertIn("WARNING", run.stderr)
        self.assertEqual(self.source_state("--patches-only", "--official").returncode, 1)
        self.assertEqual(self.source_state("--applied-count").returncode, 1)

    def build(self, official=False, *args, arch="arm64", with_stock=True, suspend_check=False, interrupt_check=False,
              gn="exit 0"):
        """Runs build-codec-cef.sh in a fake checkout, up to the build: a fake autoninja (dev) or the PGO download
        (--official) exits 42. ARGS go to the script (--pending NAME). ARCH: --arch, and the stock dist made for it
        (none without WITH_STOCK). The fake autoninja and gn write what they were asked to self.tmp / "tools.log".
        SUSPEND_CHECK: the whole build is suspended while it checks which patches the tree holds, and resumed, as
        Ctrl-Z then fg would; INTERRUPT_CHECK: it's interrupted there, as Ctrl-C would (either way it runs in a process
        group of its own). GN: the fake gn's last line, after it logs. Its TMPDIR is self.tmp / "scratch"."""
        root = self.tmp / "root"
        shutil.rmtree(root, ignore_errors=True)
        (root / "scripts").mkdir(parents=True)
        for name in ("build-codec-cef.sh", "engine-source-state.py"):
            shutil.copy2(SCRIPTS / name, root / "scripts" / name)
        if suspend_check or interrupt_check:
            (root / "scripts/engine-source-state.py").rename(root / "scripts/engine-source-state-real.py")
            stand_in = SUSPENDING_CHECK if suspend_check else INTERRUPTING_CHECK
            (root / "scripts/engine-source-state.py").write_text(stand_in)
        (self.tmp / "scratch").mkdir(exist_ok=True)
        shutil.copytree(self.patch_dir, root / "docs/engine-cef-patches")
        platform = {"arm64": "macosarm64", "x64": "macosx64"}.get(arch, arch)
        stock = root / f"ThirdParty/cef/cef_binary_158.0.7+g8900448+chromium-158.0.8127.108_{platform}"
        for name in ("include/cef_app.h", "build/libcef_dll_wrapper/libcef_dll_wrapper.a") if with_stock else ():
            (stock / name).parent.mkdir(parents=True, exist_ok=True)
            (stock / name).write_text("")
        work = self.tmp / "work"
        (work / "automate-git.py").write_text("")
        (self.src / "out/Release_GN_arm64").mkdir(parents=True, exist_ok=True)
        (work / "src/depot_tools").mkdir(parents=True, exist_ok=True)
        log = self.tmp / "tools.log"
        for tool, end in (("autoninja", "exit 42"), ("gn", gn)):
            (work / "src/depot_tools" / tool).write_text(f'#!/bin/sh\necho "{tool} $*" >> "{log}"\n{end}\n')
            (work / "src/depot_tools" / tool).chmod(0o755)
        return subprocess.run(["zsh", str(root / "scripts/build-codec-cef.sh"), *(["--official"] if official else []),
                               *(["--arch", arch] if arch != "arm64" else []), *args],
                              capture_output=True, text=True, timeout=120, start_new_session=True,
                              env={**os.environ, "CEF_SOURCE_BUILD_DIR": str(work),
                                   "TMPDIR": str(self.tmp / "scratch")})

    @unittest.skipUnless(shutil.which("zsh"), "needs zsh")
    def test_a_build_suspended_and_resumed_during_the_patch_check_goes_on(self):
        self.stack()
        for official in (False, True):
            self.tree(*self.patches[:1])
            run = self.build(official, suspend_check=True)
            self.assertEqual(run.returncode, 42, (official, run.stdout + run.stderr))
            self.assertIn("already applied: the first 1 of 3 patches", run.stdout)
            self.assertNotIn("aren't at any point", run.stderr)

    @unittest.skipUnless(shutil.which("zsh"), "needs zsh")
    def test_a_build_interrupted_during_the_patch_check_leaves_no_scratch_files(self):
        self.stack()
        self.tree()
        run = self.build(interrupt_check=True)
        self.assertEqual(run.returncode, 130, run.stdout + run.stderr)
        self.assertEqual(list((self.tmp / "scratch").iterdir()), [])

    @unittest.skipUnless(shutil.which("zsh"), "needs zsh")
    def test_a_build_interrupted_or_failing_inside_a_function_leaves_no_scratch_files(self):
        """gn gen runs inside write_args (an x64 dev build's own args): zsh can skip the EXIT trap there both for a
        signal whose trap exits and for a set -e failure."""
        loop = lines("loop", 20)
        self.base({LOOP: "".join(loop), ".gitignore": "/out/\n", "cef/tools/gn_args.py": GN_ARGS})
        self.patches = [self.make_patch("0001-a", {LOOP: "".join(loop[:10] + ["a: new\n"] + loop[10:])})]
        self.reset_to_base()
        self.tree(*self.patches)
        for gn, code in (("kill -INT 0; sleep 5", 130), ("exit 7", 7)):
            (self.src / "out/Release_GN_x64/args.gn").unlink(missing_ok=True)
            (self.tmp / "tools.log").unlink(missing_ok=True)
            run = self.build(arch="x64", gn=gn)
            self.assertEqual(run.returncode, code, (gn, run.stdout + run.stderr))
            self.assertIn("gn gen out/Release_GN_x64", (self.tmp / "tools.log").read_text())
            self.assertEqual(list((self.tmp / "scratch").iterdir()), [], gn)

    @unittest.skipUnless(shutil.which("zsh"), "needs zsh")
    def test_build_script_applies_what_the_tree_lacks_and_stops_otherwise(self):
        self.stack()
        whole = None
        for start, official in ((0, False), (1, False), (3, False), (1, True), (3, True)):
            self.tree(*self.patches[:start])
            run = self.build(official)
            self.assertEqual(run.returncode, 42, (start, official, run.stdout + run.stderr))
            for p in self.patches[start:]:
                self.assertIn(f"applied {p.name}", run.stdout)
            if start:
                self.assertIn(f"already applied: the first {start} of 3 patches", run.stdout)
            whole = whole or self.status()
            self.assertEqual(self.status(), whole, "the tree ends up holding the whole list")
        self.tree(self.patches[0], self.patches[1])   # C half applied
        self.write({OTHER: self.c_first_hunk_only})
        run = self.build(official=True)
        self.assertEqual(run.returncode, 3, run.stdout + run.stderr)
        self.assertIn("patch does not apply: the tree's patched files aren't at any point of the patch list", run.stderr)
        run = self.build()   # dev: the old loop, with a warning; C neither applies nor reverses
        self.assertEqual(run.returncode, 3, run.stdout + run.stderr)
        self.assertIn("WARNING: the tree's patched files aren't at any point", run.stderr)
        self.assertIn("patch does not apply: ", run.stderr)
        (self.patch_dir / "0004-broken.patch").write_text(   # its context is nowhere: the list doesn't replay
            f"diff --git a/{OTHER} b/{OTHER}\n--- a/{OTHER}\n+++ b/{OTHER}\n@@ -1,2 +1,2 @@\n not\n-there\n+here\n")
        self.tree(*self.patches)
        self.assertEqual(self.source_state("--applied-count", patches=sorted(self.patch_dir.glob("*.patch"))).returncode, 2)
        for official in (False, True):
            run = self.build(official)
            self.assertEqual(run.returncode, 3, run.stdout + run.stderr)
            self.assertIn("the patch list doesn't replay, or has a form the check refuses", run.stderr)
            self.assertNotIn("aren't at any point", run.stderr)

    @unittest.skipUnless(shutil.which("zsh"), "needs zsh")
    def test_a_pending_update_takes_its_top_level_patchs_place_and_the_old_version_never_goes_on(self):
        self.stack()
        loop = lines("loop", 20)
        with_a = loop[:10] + ["a: pump returns when idle\n", "a: second line\n"] + loop[10:]
        with_b2 = loop[:10] + ["b: updated schedule\n", "a: second line\n"] + loop[10:]
        pending = self.patch_dir / "pending"
        pending.mkdir()
        update = self.patch_from("update-of-0002-b", {LOOP: "".join(with_a)}, {LOOP: "".join(with_b2)})
        update = update.rename(pending / "0002-b.patch")   # a full replacement: on 0001-a, as 0002-b was
        old_b = self.patches[1]
        for official in (False, True):
            self.tree(self.patches[0], old_b)   # a tree built with the old version
            run = self.build(official, "--pending", "0002-b")
            self.assertEqual(run.returncode, 3, run.stdout + run.stderr)   # the old one is in: no point of the new list
            self.tree()
            run = self.build(official, "--pending", "0002-b.patch")
            self.assertEqual(run.returncode, 42, run.stdout + run.stderr)
            self.assertIn("pending/0002-b.patch updates the top-level 0002-b.patch", run.stdout)
            self.assertEqual([l for l in run.stdout.splitlines() if l.startswith("applied ")],
                             ["applied 0001-a.patch", "applied 0002-b.patch", "applied 0003-c.patch"])
            text = (self.src / LOOP).read_text()
            self.assertIn("b: updated schedule", text)
            self.assertNotIn("b: microsecond schedule", text, "the old version never goes on")
        # Both versions in one list is refused by name, before anything is compared.
        both = [self.patches[0], old_b, update, self.patches[2]]
        run = self.source_state("--applied-count", patches=both)
        self.assertEqual(run.returncode, 2, run.stderr)
        self.assertIn("0002-b.patch is listed twice", run.stderr)
        # The same number under another name is a mistake, not an update.
        update.rename(pending / "0002-other.patch")
        self.tree()
        run = self.build(False, "--pending", "0002-other")
        self.assertEqual(run.returncode, 2, run.stdout + run.stderr)
        self.assertIn("pending/0002-other.patch has the number of top-level 0002-b.patch under another name",
                      run.stderr)

    @unittest.skipUnless(shutil.which("zsh"), "needs zsh")
    def test_an_x64_build_has_its_own_out_dir_and_stock_and_fetches_both_arches_pgo_profiles(self):
        log = self.tmp / "tools.log"
        loop = lines("loop", 20)
        self.base({LOOP: "".join(loop), ".gitignore": "/out/\n/chrome/build/pgo_profiles/\n",   # as Chromium's
                   # The fake tools, in the base commit so the official build's source check counts them as HEAD.
                   "tools/update_pgo_profiles.py": f"import sys\nopen({str(log)!r}, 'a').write(sys.argv[1] + '\\n')\n",
                   "v8/tools/builtins-pgo/download_profiles.py": "",
                   "cef/tools/gn_args.py": GN_ARGS})
        self.patches = [self.make_patch("0001-a", {LOOP: "".join(loop[:10] + ["a: new\n"] + loop[10:])})]
        self.reset_to_base()
        self.tree(*self.patches)
        (self.src / "out/Official_GN_arm64").mkdir(parents=True)
        (self.src / "out/Official_GN_arm64/args.gn").write_text("the arm64 out dir's own\n")
        profiles = self.src / "chrome/build/pgo_profiles"
        profiles.mkdir(parents=True)
        old_profile = profiles / "chrome-mac-old.profdata"
        old_profile.write_text("x64's profile, unused for days")
        for official, out, pgo in ((True, "out/Official_GN_x64", "is_official_build=true"),
                                   (False, "out/Release_GN_x64", "chrome_pgo_phase=0")):
            log.unlink(missing_ok=True)
            os.utime(old_profile, (1_000_000_000, 1_000_000_000))
            run = self.build(official, arch="x64")
            self.assertEqual(run.returncode, 42, run.stdout + run.stderr)
            args = (self.src / out / "args.gn").read_text()
            self.assertIn('target_cpu="x64"', args)
            self.assertIn(pgo, args)
            done = log.read_text()
            self.assertIn(f"gn gen {out}", done)
            self.assertIn(f"autoninja -C {out} cefsimple", done)
            self.assertEqual("--target=mac-arm\n--target=mac\n" in done, official,
                             "an official build fetches both arches' Chrome profiles; a dev build neither")
            self.assertEqual((self.src / "out/Official_GN_arm64/args.gn").read_text(), "the arm64 out dir's own\n")
            stat = old_profile.stat()
            self.assertEqual((stat.st_atime > 1_000_000_000, stat.st_mtime), (official, 1_000_000_000),
                             "an official build marks every profile used before any download, and never moves its mtime")
        log.unlink()
        self.assertEqual(self.build(False, arch="x64").returncode, 42)
        self.assertNotIn("gn gen", log.read_text(), "unchanged args leave the out dir's build state alone")
        run = self.build(False, arch="x64", with_stock=False)
        self.assertEqual(run.returncode, 2, run.stdout + run.stderr)
        self.assertIn("an x64 build needs the stock dist", run.stderr)
        self.assertEqual(self.build(False, arch="arm32").returncode, 2)

    @unittest.skipUnless(shutil.which("zsh"), "needs zsh")
    def test_build_script_never_puts_a_twin_block_patch_on_twice(self):
        self.twin()
        for official in (False, True):
            self.tree(*self.patches)
            run = self.build(official)
            self.assertEqual(run.returncode, 42, run.stdout + run.stderr)
            self.assertEqual((self.src / LOOP).read_text().count("b: new"), 1)
        self.tree(*self.patches)
        old_per_patch_check(self.src, self.patches)   # B on twice
        run = self.build(official=True)
        self.assertEqual(run.returncode, 3, run.stdout + run.stderr)
        self.assertIn("a patch applied twice or a change outside the listed patches", run.stderr)


if __name__ == "__main__":
    unittest.main()
