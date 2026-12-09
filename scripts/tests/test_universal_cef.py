"""scripts/universal-cef.py on two small dists with real Mach-O files (clang builds them for each arch).

Run: python3 -m unittest discover -s scripts/tests
"""
import os
import plistlib
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "universal-cef.py"
FW = "Release/Chromium Embedded Framework.framework"
HAVE_TOOLS = all(shutil.which(tool) for tool in ("clang", "lipo", "libtool"))


@unittest.skipUnless(HAVE_TOOLS, "needs clang, lipo and libtool")
class UniversalCefTests(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.tmp)
        (self.tmp / "a.c").write_text("int dew_engine(void) { return 1; }\n")
        self.arm = self.dist("arm64", "macosarm64")
        self.x64 = self.dist("x86_64", "macosx64")
        self.out = self.tmp / "cef_binary_1_macosuniversal_codecs_patched_official"

    def compile(self, arch, out, kind):
        if kind == "static":
            obj = out.with_suffix(".o")
            subprocess.run(["clang", "-arch", arch, "-c", str(self.tmp / "a.c"), "-o", str(obj)], check=True)
            subprocess.run(["libtool", "-static", "-o", str(out), str(obj)], check=True, capture_output=True)
            obj.unlink()
        else:
            subprocess.run(["clang", "-arch", arch, "-dynamiclib", str(self.tmp / "a.c"), "-o", str(out)], check=True)

    def dist(self, arch, platform):
        """What build-codec-cef.sh --official --arch makes, in small."""
        d = self.tmp / f"cef_binary_1_{platform}_codecs_patched_official"
        for folder in (f"{FW}/Libraries", f"{FW}/Resources", "build/libcef_dll_wrapper", "include", "symbols/x.dSYM"):
            (d / folder).mkdir(parents=True)
        self.compile(arch, d / FW / "Chromium Embedded Framework", "dylib")
        self.compile(arch, d / FW / "Libraries/libvulkan.dylib", "dylib")
        self.compile(arch, d / "build/libcef_dll_wrapper/libcef_dll_wrapper.a", "static")
        (d / FW / "Libraries/vk_swiftshader_icd.json").write_text("{}\n")
        (d / FW / f"Resources/v8_context_snapshot.{arch}.bin").write_text(arch)
        (d / FW / "Resources/resources.pak").write_text("same\n")
        (d / "include/cef_app.h").write_text("// same\n")
        (d / "SOURCE-STATE.diff").write_text("the same source\n")
        (d / "SOURCE-INPUTS.sha256").write_text(f"inputs of {arch}\n")
        (d / "symbols/x.dSYM/dwarf").write_text(arch)
        with open(d / FW / "Resources/Info.plist", "wb") as f:
            plistlib.dump({"CFBundleIdentifier": "org.cef.framework", "DewChromiumPatches": ["0001-a"],
                           "DewEngineBuild": "official", "DewSourceInputsSHA256": f"sha-{arch}",
                           "DewPGOProfile": f"chrome-{arch}.profdata"}, f)
        return d

    def run_script(self):
        return subprocess.run(["python3", "-I", str(SCRIPT), str(self.arm), str(self.x64), str(self.out)],
                              capture_output=True, text=True)

    def archs(self, rel):
        return sorted(subprocess.run(["lipo", "-archs", str(self.out / rel)], capture_output=True, text=True,
                                     check=True).stdout.split())

    def test_mach_o_files_get_both_slices_and_the_per_arch_records_are_both_kept(self):
        run = self.run_script()
        self.assertEqual(run.returncode, 0, run.stderr)
        for rel in (f"{FW}/Chromium Embedded Framework", f"{FW}/Libraries/libvulkan.dylib",
                    "build/libcef_dll_wrapper/libcef_dll_wrapper.a"):
            self.assertEqual(self.archs(rel), ["arm64", "x86_64"], rel)
        for arch in ("arm64", "x86_64"):
            self.assertEqual((self.out / FW / f"Resources/v8_context_snapshot.{arch}.bin").read_text(), arch)
        self.assertEqual((self.out / "SOURCE-INPUTS.sha256").read_text(), "inputs of arm64\n")
        self.assertEqual((self.out / "SOURCE-INPUTS-x86_64.sha256").read_text(), "inputs of x86_64\n")
        with open(self.out / FW / "Resources/Info.plist", "rb") as f:
            plist = plistlib.load(f)
        self.assertEqual((plist["DewPGOProfile"], plist["DewPGOProfile-x86_64"]),
                         ("chrome-arm64.profdata", "chrome-x86_64.profdata"))
        self.assertEqual((plist["DewSourceInputsSHA256"], plist["DewSourceInputsSHA256-x86_64"]),
                         ("sha-arm64", "sha-x86_64"))
        self.assertFalse((self.out / "symbols").exists(), "the symbols stay in each arch's dist")
        self.assertFalse(self.out.with_name(self.out.name + ".partial").exists())

    def test_dists_that_dont_make_one_engine_leave_nothing_and_say_every_reason(self):
        (self.x64 / "SOURCE-STATE.diff").write_text("other source\n")                   # not the same source
        (self.x64 / FW / "Resources/resources.pak").write_text("other\n")              # a shared file that differs
        shutil.copy2(self.arm / FW / "Libraries/libvulkan.dylib",                       # the arm64 binary in x64's
                     self.x64 / FW / "Libraries/libvulkan.dylib")
        (self.x64 / FW / "Resources/v8_context_snapshot.arm64.bin").write_text("x")     # another arch's name
        (self.arm / FW / "Libraries/libEGL.dylib").write_bytes(                          # a binary only one has
            (self.arm / FW / "Libraries/libvulkan.dylib").read_bytes())
        with open(self.x64 / FW / "Resources/Info.plist", "rb") as f:
            plist = plistlib.load(f)
        plist["DewChromiumPatches"] = ["0001-a", "0002-b"]                               # other patches
        with open(self.x64 / FW / "Resources/Info.plist", "wb") as f:
            plistlib.dump(plist, f)
        self.out.mkdir()
        (self.out / "old").write_text("an older universal dist")
        run = self.run_script()
        self.assertEqual(run.returncode, 1)
        for reason in ("SOURCE-STATE.diff: the two dists' differ", "resources.pak: the two dists' differ",
                       "libvulkan.dylib: the x86_64 dist's is ['arm64']",
                       "v8_context_snapshot.arm64.bin: the two dists' differ",
                       "libEGL.dylib: a Mach-O file only the arm64 dist has",
                       "Info.plist: differs in DewChromiumPatches"):
            self.assertIn(reason, run.stderr)
        self.assertEqual(os.listdir(self.out), ["old"], "a failed run leaves the old dist as it was")
        self.assertFalse(self.out.with_name(self.out.name + ".partial").exists())

    def test_each_arch_s_wrapper_build_tree_and_a_debug_framework_are_left_out(self):
        for d, arch in ((self.arm, "arm64"), (self.x64, "x86_64")):   # what bootstrap's CMake leaves in build/
            (d / "build/CMakeFiles/3.31/CompilerIdC").mkdir(parents=True)
            (d / "build/CMakeCache.txt").write_text(f"CMAKE_OSX_ARCHITECTURES={arch}\n")
            (d / "build/.ninja_log").write_text(f"{arch} log\n")
            (d / "build/rules.ninja").write_text(f"{arch} rules\n")
            self.compile("arm64", d / "build/CMakeFiles/3.31/CompilerIdC/a.out", "dylib")   # CMake's host probe
            (d / "Debug/Chromium Embedded Framework.framework").mkdir(parents=True)
            self.compile(arch, d / "Debug/Chromium Embedded Framework.framework/Chromium Embedded Framework", "dylib")
        run = self.run_script()
        self.assertEqual(run.returncode, 0, run.stderr)
        self.assertEqual(self.archs("build/libcef_dll_wrapper/libcef_dll_wrapper.a"), ["arm64", "x86_64"])
        self.assertEqual(sorted(str(p.relative_to(self.out)) for p in (self.out / "build").rglob("*") if p.is_file()),
                         ["build/libcef_dll_wrapper/libcef_dll_wrapper.a"])
        self.assertFalse((self.out / "Debug").exists())

    def test_a_file_only_one_dist_has_must_carry_its_arch_in_its_name(self):
        (self.x64 / "README.x64-only.txt").write_text("x")
        (self.x64 / FW / "Resources/webui_code_cache.x86_64.pak").write_text("x")
        run = self.run_script()
        self.assertEqual(run.returncode, 1)
        self.assertIn("README.x64-only.txt: only the x86_64 dist has it, and its name doesn't say x86_64", run.stderr)
        self.assertNotIn("webui_code_cache", run.stderr)


if __name__ == "__main__":
    unittest.main()
