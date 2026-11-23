"""Tests for scripts/check-release-e2e.py: ReleaseE2E may differ from Release only by the test harness's condition.

Run: python3 -m unittest discover -s scripts/tests
"""
import importlib.util
from pathlib import Path
import unittest

SCRIPT = Path(__file__).resolve().parent.parent / "check-release-e2e.py"
spec = importlib.util.spec_from_file_location("check_release_e2e", SCRIPT)
check = importlib.util.module_from_spec(spec)
spec.loader.exec_module(check)


def dump(configuration, extra="", conditions="", optimization="-O"):
    return f"""Command line invocation:
    xcodebuild -alltargets -configuration {configuration} -showBuildSettings

Build settings for action build and target Dew:
    CONFIGURATION = {configuration}
    CONFIGURATION_BUILD_DIR = /tmp/dd/Build/Products/{configuration}
    CEF_ROOT = /src/ThirdParty/cef/current
    OTHER_LDFLAGS = /src/ThirdParty/cef/current/Release/x.a
    SWIFT_ACTIVE_COMPILATION_CONDITIONS = {conditions}
    SWIFT_OPTIMIZATION_LEVEL = {optimization}
{extra}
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
        }
        for name, (shipped, tested) in cases.items():
            with self.subTest(name):
                self.assertNotEqual(self.diff(shipped, tested), [])


if __name__ == "__main__":
    unittest.main()
