"""scripts/engine-link-inputs.py: the phony target it writes builds what a link takes, and not the link.

Run: python3 -m unittest discover -s scripts/tests
"""
import importlib.util
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "engine-link-inputs.py"
spec = importlib.util.spec_from_file_location("engine_link_inputs", SCRIPT)
links = importlib.util.module_from_spec(spec)
spec.loader.exec_module(links)

# A small out dir laid out as GN writes Chromium's: build.ninja takes each target's file in as a subninja, and the
# framework's link line names its objects, an implicit input and an order-only one, with escaped spaces in its outputs.
BUILD = """rule cp
  command = cp $in $out
rule link
  command = cat $in > $out
rule touch
  command = touch $out
build a.o: cp ../a.c
build b$ c.o: cp ../b.c
build res.stamp: touch
build implicit.a: cp ../a.c
subninja obj/cef/cef_framework_shared_library.ninja
build all: phony Chromium$ Embedded$ Framework
"""
FRAMEWORK = """build obj/cef/cef_framework_shared_library/Chromium$ Embedded$ Framework ./Chromium$ Embedded$ Framework.TOC: $
    link a.o b$ c.o | implicit.a || res.stamp
build Chromium$ Embedded$ Framework: cp obj/cef/cef_framework_shared_library/Chromium$ Embedded$ Framework
"""


class LinkInputsTests(unittest.TestCase):
    def test_the_links_inputs_of_every_kind_as_written(self):
        self.assertEqual(links.link_inputs(FRAMEWORK), ["a.o", "b$ c.o", "implicit.a", "res.stamp"])

    def test_no_such_link_or_a_variable_is_refused(self):
        with self.assertRaisesRegex(ValueError, "no build line"):
            links.link_inputs(FRAMEWORK, "obj/other")
        with self.assertRaisesRegex(ValueError, "variable"):
            links.link_inputs(FRAMEWORK.replace("a.o b", "$objs b"))

    @unittest.skipUnless(shutil.which("ninja"), "needs ninja")
    def test_ninja_builds_the_inputs_and_not_the_link(self):
        tmp = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, tmp)
        out = tmp / "out"
        (out / "obj/cef").mkdir(parents=True)
        (tmp / "a.c").write_text("a\n")
        (tmp / "b.c").write_text("b\n")
        (out / "build.ninja").write_text(BUILD)
        (out / links.MANIFEST).write_text(FRAMEWORK)
        made = subprocess.run(["python3", str(SCRIPT), str(out)], capture_output=True, text=True, check=True).stdout
        # The out dir's manifest comes in as a subninja: siso, which autoninja runs, refuses `include`.
        self.assertEqual(made.splitlines()[0], "subninja build.ninja")
        self.assertFalse([line for line in made.splitlines() if line.startswith("include ")])
        (out / "dew-link-inputs.ninja").write_text(made)
        subprocess.run(["ninja", "-C", str(out), "-f", "dew-link-inputs.ninja", links.TARGET], check=True,
                       capture_output=True)
        for name in ("a.o", "b c.o", "implicit.a", "res.stamp"):
            self.assertTrue((out / name).exists(), name)
        self.assertFalse((out / links.OUTPUT).exists())
        # The full build then has only the link (and what follows it) left.
        steps = subprocess.run(["ninja", "-C", str(out), "-n", "all"], capture_output=True, text=True,
                               check=True).stdout
        self.assertIn("[1/2]", steps)
        self.assertIn("2/2]", steps)


if __name__ == "__main__":
    unittest.main()
