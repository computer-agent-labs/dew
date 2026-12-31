"""Tests for scripts/check-release-e2e.py: ReleaseE2E may differ from Release only by the test harness's condition.

Run: python3 -m unittest discover -s scripts/tests
"""
import importlib.util
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest import mock

SCRIPT = Path(__file__).resolve().parent.parent / "check-release-e2e.py"
spec = importlib.util.spec_from_file_location("check_release_e2e", SCRIPT)
check = importlib.util.module_from_spec(spec)
spec.loader.exec_module(check)


RELEASE_EXCLUDES = ("    EXCLUDED_SOURCE_FILE_NAMES = */Sources/DewApp/Testing/* */Sources/DewApp/Testing/*/*\n"
                    "    DEPLOYMENT_POSTPROCESSING = YES\n")
STRIPS = "    STRIP_INSTALLED_PRODUCT = YES\n"  # in every config (project.yml), so not a difference


def dump(configuration, extra="", conditions="", optimization="-O", excludes=None, strips=STRIPS):
    if excludes is None:
        excludes = RELEASE_EXCLUDES if configuration == "Release" else ""
    return f"""Command line invocation:
    xcodebuild -alltargets -configuration {configuration} -showBuildSettings

Build settings for action build and target Dew:
    CONFIGURATION = {configuration}
    CONFIGURATION_BUILD_DIR = /tmp/dd/Build/Products/{configuration}
    CEF_ROOT = /src/ThirdParty/cef/current
    OTHER_LDFLAGS = /src/ThirdParty/cef/current/Release/x.a
    SWIFT_ACTIVE_COMPILATION_CONDITIONS = {conditions}
    SWIFT_OPTIMIZATION_LEVEL = {optimization}
{excludes}{strips}{extra}
Build settings for action build and target "Dew Helper":
    CONFIGURATION = {configuration}
    SWIFT_OPTIMIZATION_LEVEL = -O
"""


class Twins(unittest.TestCase):
    def diff(self, shipped, tested):
        return check.differences(check.parse(shipped), check.parse(tested))

    def test_the_condition_and_folders_named_after_the_config_are_allowed(self):
        tested = dump("ReleaseE2E", extra="    DEW_E2E_CONDITION = DEW_E2E\n", conditions="DEW_E2E")
        self.assertEqual(self.diff(dump("Release"), tested), [])

    def test_anything_else_is_a_difference(self):
        cases = {
            "optimization": dump("ReleaseE2E", conditions="DEW_E2E", optimization="-Onone"),
            "another condition": dump("ReleaseE2E", conditions="DEW_E2E DEBUG"),
            "a setting only one has": dump("ReleaseE2E", conditions="DEW_E2E", extra="    ENABLE_TESTABILITY = YES\n"),
            "a target only one has": dump("ReleaseE2E", conditions="DEW_E2E").split('Build settings for action build and target "Dew Helper"')[0],
        }
        for name, tested in cases.items():
            with self.subTest(name):
                self.assertNotEqual(self.diff(dump("Release"), tested), [])

    def test_the_condition_in_release_or_missing_from_ReleaseE2E_is_a_difference(self):
        e2e = dump("ReleaseE2E", conditions="DEW_E2E")
        cases = {
            "a condition Release has and ReleaseE2E lacks": (dump("Release", conditions="DEW_MAX_GLASS_LAB"), e2e),
            # Both twins, so only the rule on the condition itself can tell: the harness would ship.
            "Release compiles with DEW_E2E": (dump("Release", extra="    DEW_E2E_CONDITION = DEW_E2E\n", conditions="DEW_E2E"),
                                              dump("ReleaseE2E", extra="    DEW_E2E_CONDITION = DEW_E2E\n", conditions="DEW_E2E")),
            "ReleaseE2E lost DEW_E2E": (dump("Release"), dump("ReleaseE2E")),
            # PR 3: the harness's sources out of Release, in ReleaseE2E, and PR 2's stopgap gone from Release.
            "Release compiles the harness's sources": (dump("Release", excludes=""), e2e),
            "Release leaves out only the top level": (dump("Release", excludes="    EXCLUDED_SOURCE_FILE_NAMES = */Sources/DewApp/Testing/*\n"), e2e),
            "ReleaseE2E leaves out the harness": (dump("Release"), dump("ReleaseE2E", conditions="DEW_E2E", excludes=RELEASE_EXCLUDES)),
            "Release compiles with DEW_HARNESS_IN_RELEASE": (dump("Release", conditions="DEW_HARNESS_IN_RELEASE"),
                                                             dump("ReleaseE2E", conditions="DEW_E2E DEW_HARNESS_IN_RELEASE")),
            "Release leaves out something else too": (dump("Release", excludes=RELEASE_EXCLUDES.replace("/*/*\n", "/*/* */Other/*\n")), e2e),
            # The strip: Release stripped, ReleaseE2E not, is the only allowed way round.
            "Release isn't stripped": (dump("Release", excludes=RELEASE_EXCLUDES.replace("    DEPLOYMENT_POSTPROCESSING = YES\n", "")), e2e),
            # STRIP_INSTALLED_PRODUCT off in both: the configs are equal, and Release strips nothing.
            "Release strips nothing (STRIP_INSTALLED_PRODUCT off everywhere)": (dump("Release", strips=""), dump("ReleaseE2E", conditions="DEW_E2E", strips="")),
            "ReleaseE2E is stripped too": (dump("Release"), dump("ReleaseE2E", conditions="DEW_E2E", excludes="    DEPLOYMENT_POSTPROCESSING = YES\n")),
        }
        for name, (shipped, tested) in cases.items():
            with self.subTest(name):
                self.assertNotEqual(self.diff(shipped, tested), [])


class WhereXcodebuildWrites(unittest.TestCase):
    def test_packages_and_logs_stay_in_the_checkouts_build_folder(self):
        # Xcode's default DerivedData gets a folder per checkout path (about 0.9 GB of packages) that nothing removes.
        with tempfile.TemporaryDirectory() as root:
            project = Path(root, "Dew.xcodeproj")
            done = subprocess.CompletedProcess([], 0, stdout=dump("Release"), stderr="")
            with mock.patch.object(check.subprocess, "run", return_value=done) as run:
                check.settings(str(project), "Release")
            args = run.call_args.args[0]
            build = Path(root).resolve() / "build"
            packages = Path(args[args.index("-clonedSourcePackagesDirPath") + 1])
            logs = Path(next(a for a in args if a.startswith("-IDECustomDerivedDataLocation=")).split("=", 1)[1])
            for path in (packages, logs):
                self.assertTrue(path.is_relative_to(build), path)
            # Where `make build` resolves them, so a checkout that has built reuses its packages.
            self.assertEqual(packages, build / "DerivedData" / "SourcePackages")


if __name__ == "__main__":
    unittest.main()
