"""Tests for scripts/unit-tests-for-change.py, on a small made-up repository shaped like Dew's.

Run: python3 -m unittest discover -s scripts/tests
"""
import contextlib
import importlib.util
import io
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parent.parent / "unit-tests-for-change.py"
spec = importlib.util.spec_from_file_location("unit_tests_for_change", SCRIPT)
selector = importlib.util.module_from_spec(spec)
spec.loader.exec_module(selector)

SCANS = {f"DewCoreTests/{c}" for c in selector.SOURCE_SCANS}
# A code change that declares nothing other files could name. A comment is no change to what compiles (comments only).
EDIT = "private let edited = 1\n"

FILES = {
    "project.yml": "name: Dew\n",
    "Makefile": "test:\n",
    "docs/testing.md": "# Testing\n",
    "Tests/E2E/tools/run.mjs": "//\n",
    # DewCore: a shared folder, a leaf area with its tests, another area.
    "Sources/DewCore/Model/Workspace.swift": "public struct Workspace {}\n",
    "Sources/DewCore/DesignSystem/Resources/DesignSystem.xcassets/Contents.json": "{}\n",
    # Shell: a panel state a few files use, its tests, and a user's tests in another folder (one step out).
    "Sources/DewCore/Shell/RightPanelState.swift": "public final class RightPanelState {\n  var view = SideViewType.home\n}\n",
    "Sources/DewCore/Shell/SideViewType.swift": "public enum SideViewType {\n  case home\n}\n",
    "Sources/DewCore/Services/ActionEffects.swift": "struct ActionEffects {\n  let panel: RightPanelState\n}\n",
    "Tests/DewCoreTests/Shell/RightPanelTests.swift": (
        "import XCTest\nfinal class RightPanelTests: XCTestCase {\n  func testIt() { _ = RightPanelState() }\n}\n"),
    "Tests/DewCoreTests/Actions/ActionEffectsTests.swift": "import XCTest\nfinal class ActionEffectsTests: XCTestCase {}\n",
    "Sources/DewShared/DewWire.swift": "public enum DewWire {}\n",
    "Sources/DewCore/Search/QueryRanker.swift": "struct QueryRanker {\n  func rank() {}\n}\nfunc rankAll() {}\n",
    "Sources/DewCore/Search/SearchHistory.swift": "final class SearchHistory {}\n",
    "Sources/DewCore/Search/Resources/engines.json": "[]\n",
    "Sources/DewCore/Search/SearchEngines.swift": 'let engineList = "engines.json"\nstruct SearchEngines {}\n',
    "Sources/DewCore/Hindsight/HindsightStore.swift": "final class HindsightStore {}\n",
    "Sources/DewCore/UI/Tag.swift": "extension HindsightStore {\n  func tag() {}\n}\n",
    "Tests/DewCoreTests/Fixtures.swift": "func makeFixture() {}\n",
    "Tests/DewCoreTests/Search/QueryRankerTests.swift": "import XCTest\nfinal class QueryRankerTests: XCTestCase {}\n",
    "Tests/DewCoreTests/Search/SearchEnginesTests.swift": "import XCTest\nfinal class SearchEnginesTests: XCTestCase {}\n",
    "Tests/DewCoreTests/Search/SearchHistoryTests.swift": (
        "import XCTest\n@MainActor\nfinal class SearchHistoryTests: XCTestCase {\n  func testIt() { _ = SearchHistory() }\n}\n"),
    "Tests/DewCoreTests/Commands/PaletteTests.swift": (
        "import XCTest\nfinal class PaletteTests: XCTestCase {\n  func testRanks() { rankAll() }\n}\n"),
    "Tests/DewCoreTests/Hindsight/HindsightStoreTests.swift": (
        "import XCTest\nfinal class HindsightStoreTests: XCTestCase {\n  func testTag() { HindsightStore().tag() }\n}\n"),
    "Tests/DewCoreTests/Help/HelpPagesTests.swift": (
        "import XCTest\nfinal class HelpPagesTests: XCTestCase {\n  static var pagesFolder: URL { URL(fileURLWithPath: \"/\") }\n}\n"),
    "Tests/DewCoreTests/Help/HelpGuideTests.swift": (
        "import XCTest\nfinal class HelpGuideTests: XCTestCase {\n  func testIt() { _ = HelpPagesTests.pagesFolder }\n}\n"),
    "Tests/DewCoreTests/Help/DewPointerActionsTests.swift": "import XCTest\nfinal class DewPointerActionsTests: XCTestCase {}\n",
    "Tests/DewCoreTests/Help/HelpShortcutLiveTests.swift": (
        "import XCTest\nfinal class HelpShortcutLiveTests: XCTestCase {}\n"),
    "Tests/DewCoreTests/UI/UIAnchorCatalogTests.swift": (
        "import XCTest\nfinal class UIAnchorCatalogTests: XCTestCase {\n"
        "  static var repositoryRoot: URL { URL(fileURLWithPath: #filePath) }\n}\n"),
    # Passwords: a script built from another file's source string, a matcher a leftover-pages file calls.
    "Sources/DewCore/Autofill/FieldDetector.swift": 'public enum FieldDetector {\n  public static let source = "x"\n}\n',
    "Sources/DewCore/Autofill/FieldDetectorPatterns.swift": (
        'extension FieldDetector {\n  static let chromiumPatterns = "p"\n}\n'),
    "Sources/DewCore/Passwords/PasswordsPageScript.swift": (
        "public enum PasswordsPageScript {\n  public static let source: String = FieldDetector.source + login\n}\n"),
    "Tests/DewCoreTests/Passwords/PasswordsPageScriptDOMTests.swift": (
        "import XCTest\nfinal class PasswordsPageScriptDOMTests: XCTestCase {\n  func testIt() { _ = PasswordsPageScript.source }\n}\n"),
    "Sources/DewCore/Passwords/SiteMatching.swift": "enum SiteMatching {\n  static func host() {}\n}\n",
    "Tests/DewCoreTests/Passwords/SiteMatchingTests.swift": (
        "import XCTest\nfinal class SiteMatchingTests: XCTestCase {\n  func testIt() { SiteMatching.host() }\n}\n"),
    # A test helper with no class of its own that calls SiteMatching, and a test elsewhere that only names the helper.
    "Tests/DewCoreTests/Passwords/PasswordsTestSupport.swift": (
        "func makeVault() -> Bool {\n  SiteMatching.host()\n  return true\n}\n"),
    "Tests/DewCoreTests/Sync/VaultSyncTests.swift": (
        "import XCTest\nfinal class VaultSyncTests: XCTestCase {\n  func testIt() { _ = makeVault() }\n}\n"),
    "Sources/DewCore/Leftovers/LeftoverPages.swift": "struct LeftoverPages {\n  func close() { SiteMatching.host() }\n}\n",
    "Tests/DewCoreTests/Leftovers/LeftoverPagesTests.swift": (
        "import XCTest\nfinal class LeftoverPagesTests: XCTestCase {\n  func testIt() { LeftoverPages().close() }\n}\n"),
    # Fixtures the tests read: inside a test target, and in Tests/Fixtures; engine fixtures no unit test reads.
    "Tests/DewCoreTests/Cookies/Fixtures/store.binarycookies": "cookies\n",
    "Tests/Fixtures/autofill/login.html": "<form></form>\n",
    "Tests/Fixtures/engine/page.html": "<p></p>\n",
    # A test that only passes #filePath on as XCTest's `file:`: reads no repository file.
    "Tests/DewCoreTests/Search/RankAssertTests.swift": (
        "import XCTest\nfinal class RankAssertTests: XCTestCase {\n"
        "  func check(file: StaticString = #filePath, line: UInt = #line) {}\n}\n"),
    "Tests/DewCoreTests/Shell/ShellTestCase.swift": "import XCTest\nclass ShellTestCase: XCTestCase {\n  func setUpShell() {}\n}\n",
    "Tests/DewCoreTests/Shell/LayoutTests.swift": "final class LayoutTests: ShellTestCase {\n  func testIt() {}\n}\n",
    "Tests/DewCoreTests/Backend/SyncTestSupport.swift": "final class FakeSync {\n  func go() {}\n}\n",
    "Tests/DewCoreTests/Backend/RecordsFixtureTests.swift": "import XCTest\nfinal class RecordsFixtureTests: XCTestCase {}\n",
    "Tests/DewCoreTests/Autofill/AutofillCoreTests.swift": (
        "import XCTest\nfinal class AutofillCoreTests: XCTestCase {}\nfinal class AutofillMatchTests: XCTestCase {}\n"),
    # The classes the readers map names (Private/scripts/unit_test_paths.py's included, when the checkout has it).
    **{f"Tests/DewCoreTests/Readers/{c}.swift": f"import XCTest\nfinal class {c}: XCTestCase {{}}\n" for c in (
        "SettingsSearchSourceTests", *selector.FIXTURE_READERS,
        *sorted({c for _, _, cs in selector.private_paths()[0] for c in cs}))},
    # The app: compiled by no unit test, read by the source scans and the Help tests.
    "Sources/DewApp/Sidebar/SidebarView.swift": "struct SidebarView {}\n",
    "Sources/DewApp/Sidebar/Sidebar.swift": "final class Sidebar {}\n",
    "Sources/DewApp/Resources/Help/split-view.md": "# Split view\n",
    "Sources/DewApp/Resources/AppIcon.png": "png\n",
    # The engine: one header the engine tests include, one they don't.
    "Sources/DewEngine/Internal/DewPumpWatch.h": '#include "DewPumpWatchClock.h"\n',
    "Sources/DewEngine/Internal/DewPumpWatchClock.h": "#include <atomic>\n",
    "Sources/DewEngine/Internal/DewBrowser.mm": "// CEF\n",
    "Tests/DewEngineTests/PumpWatchTests.mm": '#include "DewPumpWatch.h"\n@interface PumpWatchTests : XCTestCase\n@end\n',
}


# The made-up repository's Help/ test classes (each reads the Help pages).
HELP = {f"DewCoreTests/{c}" for path, text in FILES.items() if path.startswith(selector.HELP_TESTS)
        for c in re.findall(r"class (\w+): XCTestCase", text)}


class SelectorTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.old_cwd = os.getcwd()
        os.chdir(self.temp.name)
        self.git("init", "-q", "-b", "main")
        self.git("config", "user.email", "t@example.com")
        self.git("config", "user.name", "t")
        self.git("config", "maintenance.auto", "false")   # a commit's detached maintenance outlives tearDown's rmtree
        for path, text in FILES.items():
            self.write(path, text)
        self.commit("base")
        self.base = self.git("rev-parse", "HEAD").strip()

    def tearDown(self):
        os.chdir(self.old_cwd)
        self.temp.cleanup()

    def git(self, *args):
        return subprocess.run(["git", *args], capture_output=True, text=True, check=True).stdout

    def write(self, path, text):
        Path(path).parent.mkdir(parents=True, exist_ok=True)
        Path(path).write_text(text)

    def commit(self, message):
        self.git("add", "-A")
        self.git("commit", "-q", "-m", message)
        return self.git("rev-parse", "HEAD").strip()

    def run_selector(self, committed=True):
        head = self.commit("change") if committed else None
        verdict, classes, reasons, all_reasons = selector.select(self.base, head)
        return verdict, classes, all_reasons

    # The main cases.

    def test_a_change_in_one_area_runs_that_areas_tests(self):
        self.write("Sources/DewCore/Search/QueryRanker.swift", "struct QueryRanker {\n  func rank() { }\n}\nfunc rankAll() {}\n")
        verdict, classes, _ = self.run_selector()
        self.assertEqual(verdict, "SOME")
        self.assertEqual(classes, {
            "DewCoreTests/QueryRankerTests",    # named after it
            "DewCoreTests/PaletteTests",        # names rankAll, which it declares
            "DewCoreTests/SearchHistoryTests",  # same folder
            "DewCoreTests/SearchEnginesTests",
            "DewCoreTests/RankAssertTests",
        } | SCANS)
        self.assertNotIn("DewCoreTests/HindsightStoreTests", classes)

    def test_a_change_in_shared_code_runs_everything(self):
        for path in ("Sources/DewShared/DewWire.swift", "project.yml", "Makefile", "Tests/DewCoreTests/Fixtures.swift",
                     "Sources/DewCore/DesignSystem/Resources/DesignSystem.xcassets/Contents.json"):
            with self.subTest(path=path):
                self.write(path, Path(path).read_text() + EDIT)
                verdict, _, why = self.run_selector()
                self.assertEqual(verdict, "ALL")
                self.assertIn(path, why[0])
                if ".xcassets/" in path:   # the folder entry, not the resource rule matching its stem by chance
                    self.assertIn("shared: DewCore/" + selector.ASSET_CATALOG, why[0])
                self.base = self.git("rev-parse", "HEAD").strip()

    def test_a_file_many_dewcore_files_use_is_shared(self):
        # In any folder, Model/ included: a hub is a file, not the folder it's in. A file extending it counts as it, and
        # a change to either that only touches comments and whitespace runs only what reads its text: the source scans.
        scans = "comments only: " + ", ".join(sorted(selector.SOURCE_SCANS))
        for path, name, text in (("Sources/DewCore/Search/SearchHistory.swift", "SearchHistory",
                                  "final class SearchHistory { var n = 0 }\n"),
                                 ("Sources/DewCore/Model/Workspace.swift", "Workspace",
                                  "public struct Workspace { var n = 0 }\n")):
            with self.subTest(path=path):
                extension = f"Sources/DewCore/Sidebar/{name}+More.swift"
                for i in range(selector.HUB_USERS - 1):   # and the extension
                    self.write(f"Sources/DewCore/Sidebar/User{i}.swift", f"struct User{i} {{ let h: {name} }}\n")
                self.write(extension, f"extension {name} {{\n  var more: Int {{ 1 }}\n}}\n")
                self.base = self.commit("users")
                for changed, edit, expected in (
                        (path, text, f"shared: what it declares is used by {selector.HUB_USERS} other DewCore files"),
                        (extension, f"extension {name} {{\n  var more: Int {{ 2 }}\n}}\n",
                         f"extends {name}, declared in {path} (shared"),
                        (path, f"/// Kept for the strip.\n{text}", scans),
                        (extension, f"extension {name} {{\n  /// Also in the sheet.\n  var more: Int {{ 2 }}\n}}\n",
                         scans)):
                    self.write(changed, edit)
                    verdict, classes, why = self.run_selector()
                    if expected == scans:
                        self.assertEqual((verdict, classes), ("SOME", SCANS), changed)
                        reasons = selector.select(self.base, self.git("rev-parse", "HEAD").strip())[2]
                        self.assertEqual(reasons, [("M", changed, "SOME", len(SCANS), scans)])
                    else:
                        self.assertEqual(verdict, "ALL")
                        self.assertIn(f"{changed}: {expected}", why[0])
                    self.base = self.git("rev-parse", "HEAD").strip()

    def test_a_file_in_a_folder_much_of_dewcore_uses_goes_by_its_own_use(self):
        # Shell/ is used across DewCore, but RightPanelState only by a few files: its tests, one step out, Shell/'s.
        self.write("Sources/DewCore/Shell/RightPanelState.swift",
                   "public final class RightPanelState {\n  var view = SideViewType.home\n  var open = false\n}\n")
        verdict, classes, _ = self.run_selector()
        self.assertEqual(verdict, "SOME")
        self.assertEqual(classes, {
            "DewCoreTests/RightPanelTests",      # names RightPanelState
            "DewCoreTests/ActionEffectsTests",   # named after ActionEffects, which uses it
            "DewCoreTests/LayoutTests",          # Shell/'s tests
        } | SCANS)

    def test_comments_and_whitespace_only_run_only_what_reads_the_file(self):
        # Each row's texts are committed one after another onto the base; True: comments and whitespace only.
        path = "Sources/DewCore/Search/SearchHistory.swift"
        before = ('final class SearchHistory {\n  let link = "https://example.com/a"\n'
                  '  let script = """\n    // a script comment\n    """\n'
                  '  let pattern = #"\\d+ // "#\n  let label = "\\(count("// one")) of them"\n'
                  '  let call = g /* one */ (1)\n  let apart = g /* two\n  */ (2)\n'
                  '  func `opens http://a`() { f(1) }\n}\n')
        self.write(path, before)
        start = self.base = self.commit("strings")
        self.write(path, before.replace("{\n", "{\n  var limit = 1\n", 1))
        code_change = self.run_selector()[:2]   # what a code change in this file runs
        self.assertIn("DewCoreTests/SearchHistoryTests", code_change[1])
        for name, texts, comments in (
                ("doc, line and nested block comments, blank lines and indent",
                 ["/// What was searched.\n" + before.replace("  let link", "  // The newest first.\n\n    let link")
                  .replace("}\n", "} /* kept /* nested */ */\n")], True),
                ("a comment added and a code change", ["// Old.\n" + before.replace("{\n", "{\n  var limit = 1\n", 1)],
                 False),
                ("a // inside a string", [before.replace("example.com/a", "example.com/b")], False),
                ("a // inside a multi-line string", [before.replace("script comment", "script comments")], False),
                ("a // inside a raw string", [before.replace("// \"#", "// x\"#")], False),
                ("a // inside an interpolation's string", [before.replace("// one", "// two")], False),
                ("a comment that doesn't close", ["/* Searches.\n" + before], False),
                ("text in a comment that spans lines", [before.replace("/* two\n", "/* two, three\n")], True),
                # A comment that spans lines is a line break: g(1) becomes g and a separate (1), and back.
                ("a comment in a call made to span lines", [before.replace("/* one */", "/* one\n  */")], False),
                ("a comment between two statements made one line", [before.replace("/* two\n  */", "/* two */")], False),
                ("code after a // in a name in backticks", [before.replace("f(1)", "f(2)")], False),
                ("a code change made and undone in the change", [before.replace("https", "http"), "// Again.\n" + before],
                 False)):
            with self.subTest(name):
                self.git("reset", "-q", "--hard", start)
                for text in texts:
                    self.write(path, text)
                    head = self.commit(name)
                verdict, classes, reasons, _ = selector.select(start, head)
                self.assertEqual((verdict, classes), ("SOME", SCANS) if comments else code_change)
                self.assertEqual(reasons[0][4].startswith("comments only: "), comments)
        # Where it can't follow Swift it gives up, a real change: a bare /regex/, which can hold a quote. A lone \r ends
        # a // comment and breaks a line, as in Swift.
        self.assertIsNone(selector.swift_code('let r = /"/; let u = "http://a"\n'))
        self.assertIsNone(selector.swift_code('let r = /= "/ ; let s = "http://a"\n'))   # x /= 2 gives up too
        self.assertNotEqual(selector.swift_code("let a = 1 // one\rlet b = 2\n"),
                            selector.swift_code("let a = 1 // one\rlet b = 3\n"))
        self.assertEqual(selector.swift_code("let a = 1 /* one\r */ let b = 2"), selector.swift_code("let a = 1\rlet b = 2"))

    def test_a_file_with_no_mapping_runs_everything(self):
        self.write("Sources/DewCore/Search/Lonely.swift", "struct Lonely {}\n")
        self.base = self.commit("lonely")
        self.write("Sources/DewCore/Search/Lonely.swift", "struct Lonely { var x = 1 }\n")
        verdict, _, why = self.run_selector()
        self.assertEqual(verdict, "ALL")
        self.assertIn("no test maps to it", why[0])

    def test_a_reader_class_no_test_declares_runs_everything(self):
        os.remove("Tests/DewCoreTests/Readers/SettingsSearchSourceTests.swift")
        self.base = self.commit("scan test gone")
        self.write("Sources/DewApp/Sidebar/SidebarView.swift", "struct SidebarView { var x = 1 }\n")
        verdict, _, why = self.run_selector()
        self.assertEqual(verdict, "ALL")
        self.assertIn("no test declares DewCoreTests/SettingsSearchSourceTests", why[0])

    def test_a_new_file_inside_a_unit_target_maps_like_a_changed_one(self):
        # A new source: the tests named after it, the tests naming what it declares (a changed test here), one step
        # out, its folder's tests and the scans. A new test file: its own classes and the tests naming what it declares.
        self.write("Sources/DewCore/Search/Spelling.swift", "struct Spelling {}\n")
        self.write("Sources/DewCore/Hindsight/StoreFit.swift", "enum StoreFit {\n  static func width() {}\n}\n")
        self.write("Tests/DewCoreTests/Search/SpellingTests.swift",
                   "import XCTest\nfinal class SpellingTests: XCTestCase {\n  func testIt() { _ = Spelling() }\n}\n")
        self.write("Tests/DewCoreTests/Hindsight/HindsightStoreTests.swift",
                   "import XCTest\nfinal class HindsightStoreTests: XCTestCase {\n  func testFit() { StoreFit.width() }\n}\n")
        self.write("Sources/DewCore/Leftovers/LeftoverPages.swift",
                   "struct LeftoverPages {\n  func close() { SiteMatching.host(); StoreFit.width() }\n}\n")
        verdict, classes, _ = self.run_selector()
        self.assertEqual(verdict, "SOME")
        self.assertEqual(classes, {
            "DewCoreTests/SpellingTests",       # named after Spelling, and new itself
            "DewCoreTests/HindsightStoreTests",  # names StoreFit
            "DewCoreTests/LeftoverPagesTests",   # one step out: LeftoverPages uses StoreFit
            "DewCoreTests/QueryRankerTests", "DewCoreTests/SearchHistoryTests",   # Spelling's folder
            "DewCoreTests/SearchEnginesTests", "DewCoreTests/RankAssertTests",
        } | SCANS)

    def test_a_new_file_no_test_maps_to_or_new_test_support_runs_everything(self):
        for path, text, reason in (
                ("Sources/DewCore/Search/Lonely.swift", "struct Lonely {}\n", "no test maps to it"),
                ("Tests/DewCoreTests/Search/SpellingFixtures.swift", "func makeSpelling() {}\n", "test support"),
                ("Tests/DewCoreTests/Search/SpellingHelper.swift", "func spell() {}\n", "no test class of its own")):
            with self.subTest(path=path):
                self.write(path, text)
                verdict, _, why = self.run_selector()
                self.assertEqual(verdict, "ALL")
                self.assertIn(reason, why[0])
                self.base = self.git("rev-parse", "HEAD").strip()

    def test_a_new_file_outside_the_unit_targets_runs_only_its_readers(self):
        self.write("Sources/DewApp/Sidebar/NewRow.swift", "struct NewRow {}\n")
        self.write("docs/new.md", "# New\n")
        self.assertEqual(self.run_selector()[:2], ("SOME", SCANS))

    def test_a_deleted_file_runs_everything(self):
        for path in ("Sources/DewCore/Search/SearchHistory.swift", "Tests/DewCoreTests/Search/QueryRankerTests.swift"):
            with self.subTest(path=path):
                os.remove(path)
                verdict, _, why = self.run_selector()
                self.assertEqual(verdict, "ALL")
                self.assertIn("deleted", why[0])
                self.base = self.git("rev-parse", "HEAD").strip()

    def test_a_rename_is_a_delete_and_runs_everything(self):
        self.git("mv", "Sources/DewCore/Search/SearchHistory.swift", "Sources/DewCore/Search/History.swift")
        verdict, _, _ = self.run_selector()
        self.assertEqual(verdict, "ALL")

    def test_an_app_only_change_runs_only_what_reads_it(self):
        self.write("Sources/DewApp/Sidebar/SidebarView.swift", "struct SidebarView { var x = 1 }\n")
        self.write("Sources/DewApp/Sidebar/Sidebar.swift", "final class Sidebar { var x = 1 }\n")
        self.assertEqual(self.run_selector()[:2], ("SOME", SCANS))

    def test_an_app_resource_runs_nothing_and_a_help_page_runs_its_readers(self):
        self.write("Sources/DewApp/Resources/AppIcon.png", "png2\n")
        self.assertEqual(self.run_selector()[:2], ("SOME", set()))
        self.base = self.git("rev-parse", "HEAD").strip()
        self.write("Sources/DewApp/Resources/Help/split-view.md", "# Split view\nkeywords: two\n")
        self.assertEqual(self.run_selector()[1], {"DewCoreTests/HelpPagesTests", "DewCoreTests/HelpGuideTests",
                                                  "DewCoreTests/DewPointerActionsTests",
                                                  "DewCoreTests/HelpShortcutLiveTests"})

    def test_a_test_file_change_runs_that_file(self):
        self.write("Tests/DewCoreTests/Search/QueryRankerTests.swift",
                   "import XCTest\nfinal class QueryRankerTests: XCTestCase {\n  func testNew() {}\n}\n")
        self.assertEqual(self.run_selector()[:2], ("SOME", {"DewCoreTests/QueryRankerTests"}))
        # Comments only, in a test file or test support: nothing reads its text, so nothing runs.
        self.base = self.git("rev-parse", "HEAD").strip()
        for path in ("Tests/DewCoreTests/Search/QueryRankerTests.swift", "Tests/DewCoreTests/Fixtures.swift"):
            self.write(path, "// Ranks.\n" + Path(path).read_text())
        self.assertEqual(self.run_selector()[:2], ("SOME", set()))

    def test_a_test_file_others_use_runs_them_too(self):
        self.write("Tests/DewCoreTests/Help/HelpPagesTests.swift", FILES["Tests/DewCoreTests/Help/HelpPagesTests.swift"] + EDIT)
        self.assertEqual(self.run_selector()[1], {"DewCoreTests/HelpPagesTests", "DewCoreTests/HelpGuideTests"})

    # The rest of the map.

    def test_docs_and_e2e_run_nothing(self):
        self.write("docs/testing.md", "# Testing\nmore\n")
        self.write("Tests/E2E/tools/run.mjs", "// more\n")
        self.write("LICENSE", "Mozilla Public License\n")
        self.write("NOTICE", "Copyright\n")
        self.write(".github/CODEOWNERS", "/LICENSE @someone\n")
        self.assertEqual(self.run_selector()[:2], ("SOME", set()))

    def test_the_selector_alone_runs_nothing_and_a_change_to_its_code_with_any_other_file_everything(self):
        # Its Python tests cover the selector. Any other file in the change is judged by the changed selector: a change
        # to its code runs everything, one to its rule tables' rows (or comments, docstrings, its tests) goes by them
        # and the base's, so a row it drops still counts for the change's own files.
        script, paths, tests = ("scripts/unit-tests-for-change.py", "Private/scripts/unit_test_paths.py",
                                "scripts/tests/test_unit_tests_for_change.py")
        fixtures = ('UNIT_TEST_FIXTURES = ("Tests/Fixtures/autofill/", ',
                    'UNIT_TEST_FIXTURES = ("Tests/Fixtures/autofill/", "Tests/Fixtures/engine/", ')
        self.write(script, SCRIPT.read_text().replace(*fixtures))
        self.write(paths, 'NAMES = ["HelpPagesTests"]\nREADERS = [("server/", None, NAMES)]\n'
                          'NOTHING_COMPILES = ("server/",)\n\n\ndef rows():\n    return READERS\n')
        self.base = self.commit("the selector")
        code = {script: ("HUB_USERS = ", "HUB_USERS = 1 + ")}
        row = {script: ('"Tests/E2E/", ', '"Tests/E2E/", "Elsewhere/", ')}
        built = {script: ('NOTHING_COMPILES_FILES = ("README.md", ', 'NOTHING_COMPILES_FILES = tuple(("README.md", '),
                 tests: None}
        prose = {script: ('"""Which unit test classes', '# More.\n"""Which of the unit test classes')}
        doc, app, test = "docs/testing.md", "Sources/DewApp/Sidebar/Sidebar.swift", (
            "Tests/DewCoreTests/Search/QueryRankerTests.swift")
        code_changed = "the selector's code changed, and it judges this change's other files"
        tables = ("the selector's rule tables: its Python tests cover them, and the change's other files go by the new "
                  "rows")
        for name, edits, other, expect in (
                ("its code alone", code, None, set()),
                ("its tests and its private paths' code", {tests: None, paths: ("return READERS", "return ()")},
                 None, set()),
                ("its code and a doc", code, doc, f"{script}: {code_changed} ({doc})"),
                ("its private paths' code and an app file", {paths: ("return ()", "return NAMES")}, app,
                 f"{paths}: {code_changed} ({app})"),
                ("a row and an app file", row, app, SCANS),
                ("a private row, its tests, a comment and a docstring, and a doc",
                 {paths: ('("server/",)', '("server/", "site/")'), tests: None, **prose}, doc, set()),
                ("a fixture row dropped and a fixture it covered", {script: fixtures[::-1]},
                 "Tests/Fixtures/engine/page.html",
                 "Tests/Fixtures/engine/page.html: test support (a fixture unit tests read) (by the base's rules)"),
                ("a table built by code and a comment in a test file", built, test, f"{script}: {code_changed} ({test})")):
            with self.subTest(name):
                for path, change in {**edits, **({other: None} if other else {})}.items():
                    old = Path(path).read_text() if Path(path).exists() else ""
                    self.write(path, old.replace(*change) if change else
                               ("// More.\n" + old) if path.endswith(".swift") else old + "# more\n")
                head = self.commit(name)
                verdict, classes, reasons, why = selector.select(self.base, head)
                if isinstance(expect, str):
                    self.assertEqual(verdict, "ALL")
                    self.assertIn(expect, why)
                else:
                    self.assertEqual((verdict, classes), ("SOME", expect))
                    self.assertLessEqual({r[4] for r in reasons if r[1] in edits}, {
                        "the selector itself: its Python tests cover it", tables})
                    self.assertIn(tables if other else "the selector itself: its Python tests cover it",
                                  {r[4] for r in reasons if r[1] in (script, paths)})
                self.base = head

    def test_an_unknown_path_runs_everything(self):
        self.write("Somewhere/new.txt", "?\n")
        verdict, _, why = self.run_selector()
        self.assertEqual(verdict, "ALL")
        self.assertIn("no rule knows this path", why[0])

    def test_an_extension_runs_the_tests_of_the_type_it_extends(self):
        self.write("Sources/DewCore/UI/Tag.swift", "extension HindsightStore {\n  func tag() { }\n}\n")
        _, classes, _ = self.run_selector()
        self.assertIn("DewCoreTests/HindsightStoreTests", classes)

    def test_a_dewcore_resource_runs_what_the_source_that_names_it_runs(self):
        self.write("Sources/DewCore/Search/Resources/engines.json", "[1]\n")
        verdict, classes, _ = self.run_selector()
        self.assertEqual(verdict, "SOME")
        self.assertIn("DewCoreTests/SearchEnginesTests", classes)
        self.assertNotIn("DewCoreTests/HindsightStoreTests", classes)

    def test_any_engine_change_runs_the_engine_tests(self):
        self.write("Sources/DewEngine/Internal/DewBrowser.mm", "// CEF more\n")
        self.assertEqual(self.run_selector()[:2], ("SOME", {"DewEngineTests/PumpWatchTests"}))

    def test_the_working_tree_counts_uncommitted_and_untracked_files(self):
        self.write("Tests/DewCoreTests/Search/QueryRankerTests.swift", FILES["Tests/DewCoreTests/Search/QueryRankerTests.swift"] + EDIT)
        self.write("Sources/DewApp/Sidebar/Untracked.swift", "struct Untracked {}\n")
        verdict, classes, _ = self.run_selector(committed=False)
        self.assertEqual((verdict, classes), ("SOME", {"DewCoreTests/QueryRankerTests"} | SCANS))

    def test_the_xcodebuild_line(self):
        self.write("Tests/DewCoreTests/Search/QueryRankerTests.swift", FILES["Tests/DewCoreTests/Search/QueryRankerTests.swift"] + EDIT)
        head = self.commit("change")
        out = subprocess.run(["python3", str(SCRIPT), "--xcodebuild", self.base, head], capture_output=True, text=True)
        self.assertEqual(out.stdout, "-only-testing:DewCoreTests/QueryRankerTests\n")
        out = subprocess.run(["python3", str(SCRIPT), "--xcodebuild", head, head], capture_output=True, text=True)
        self.assertEqual(out.stdout, "NONE\n")
        self.write("Makefile", "test: gen\n")
        later = self.commit("make")
        out = subprocess.run(["python3", str(SCRIPT), "--xcodebuild", head, later], capture_output=True, text=True)
        self.assertEqual(out.stdout, "ALL\n")
        self.assertIn("Makefile: build or test setup", out.stderr)

    # The fail-safe rules.

    def private(self, *args):
        return subprocess.run(["git", "-C", "Private", "-c", "user.email=t@example.com", "-c", "user.name=t",
                               "-c", "maintenance.auto=false", *args],
                              capture_output=True, text=True, check=True).stdout

    def private_checkout(self):
        """Private/ as a checkout of its own on its main, ignored by the public one, as Dew's checkouts have it."""
        with open(".git/info/exclude", "a") as f:
            f.write("/Private/\n")
        for path, text in {
            "Private/Sources/DewCore/Search/QuerySpeller.swift": "struct QuerySpeller {}\n",
            "Private/Sources/DewCore/Help/TipDeck.swift": "enum TipDeck {\n  static let all = 1\n}\n",
            "Private/Tests/DewCoreTests/Help/TipDeckTests.swift": (
                "import XCTest\nfinal class TipDeckTests: XCTestCase {\n  func testIt() { _ = TipDeck.all }\n}\n"),
            "Private/Tests/DewCoreTests/Search/RankSpellTests.swift": (
                "import XCTest\nfinal class RankSpellTests: XCTestCase {\n  func testIt() { rankAll() }\n}\n"),
            "Private/Sources/DewApp/Chat.swift": "final class Chat {}\n",
            "Private/Tests/Fixtures/agents/fake-agent.py": "print()\n",
            "Private/docs/notes.md": "# Notes\n",
            # The bridge DewExtras finds by name, and a store only it uses.
            "Private/Sources/DewCore/Extras/Bridge.swift": "final class Bridge {\n  func on() -> Bool { CardStore.on }\n}\n",
            "Private/Sources/DewCore/Help/CardStore.swift": "enum CardStore {\n  static let on = true\n}\n",
            "Private/Tests/DewCoreTests/Help/CardStoreTests.swift": (
                "import XCTest\nfinal class CardStoreTests: XCTestCase {\n  func testIt() { _ = CardStore.on }\n}\n"),
        }.items():
            self.write(path, text)
        self.private("init", "-q", "-b", "main")
        self.private("add", "-A")
        self.private("commit", "-q", "-m", "base")

    def test_a_private_checkout_maps_its_own_changes(self):
        # A Private/ folder that isn't a checkout of its own (ignored here) is no part of the change.
        with open(".git/info/exclude", "a") as f:
            f.write("/Private/\n")
        self.write("Private/notes.txt", "x\n")
        self.assertEqual(selector.select(self.base)[:2], ("SOME", set()), "a Private/ that isn't a checkout")
        self.private_checkout()
        query_ranker = FILES["Tests/DewCoreTests/Search/QueryRankerTests.swift"]
        self.write("Tests/DewCoreTests/Search/QueryRankerTests.swift", query_ranker + EDIT)
        head = self.commit("change")

        def run():
            out = subprocess.run(["python3", str(SCRIPT), "--xcodebuild", self.base, head], capture_output=True, text=True)
            return out.stdout, out.stderr

        selective = "-only-testing:DewCoreTests/QueryRankerTests\n"
        self.assertEqual(run()[0], selective, "a clean private checkout")
        # Committed on a branch and uncommitted: a DewCore source in its folder, a new private test, an app file.
        self.private("switch", "-q", "-c", "work")
        self.write("Private/Sources/DewCore/Help/TipDeck.swift", "enum TipDeck {\n  static let all = 2\n}\n")
        self.private("commit", "-q", "-am", "cards")
        self.write("Private/Tests/DewCoreTests/Search/SpellTests.swift",
                   "import XCTest\nfinal class SpellTests: XCTestCase {\n  func testIt() { _ = QuerySpeller() }\n}\n")
        self.write("Private/Sources/DewApp/Chat.swift", "final class Chat { var x = 1 }\n")
        self.write("Private/docs/notes.md", "# Notes\nmore\n")
        out, err = run()
        self.assertEqual(set(out.split()), {f"-only-testing:{c}" for c in {
            "DewCoreTests/QueryRankerTests",
            "DewCoreTests/TipDeckTests",   # names TipDeck
            # Help/ in both trees: Private's other class and the public folder's (HELP)
            "DewCoreTests/CardStoreTests",
            "DewCoreTests/SpellTests",       # a new private test: its own class
        } | HELP | SCANS})                   # the app file under Private/'s Sources: read by the scans
        self.assertIn("Private/ ", err)
        self.assertIn("M Private/Sources/DewCore/Help/TipDeck.swift", err)
        self.assertIn("A Private/Tests/DewCoreTests/Search/SpellTests.swift", err)
        self.assertIn("M Private/docs/notes.md: 0", err)
        # A fixture the private tests read is test support, as public's are.
        self.write("Private/Tests/Fixtures/agents/fake-agent.py", "print(1)\n")
        out, err = run()
        self.assertEqual(out, "ALL\n")
        self.assertIn("Private/Tests/Fixtures/agents/fake-agent.py: test support", err)

    def test_private_history_maps_reverts_and_runs_everything_for_deletes_and_strays(self):
        self.private_checkout()
        self.write("docs/testing.md", "# Testing\nmore\n")
        self.commit("docs")
        self.private("switch", "-q", "-c", "work")
        cards = "Private/Sources/DewCore/Help/TipDeck.swift"
        self.write(cards, "enum TipDeck {\n  static let all = 2\n}\n")
        self.private("commit", "-q", "-am", "cards")
        self.write(cards, "enum TipDeck {\n  static let all = 1\n}\n")
        self.private("commit", "-q", "-am", "cards back")
        verdict, classes, reasons, _ = selector.select(self.base)
        self.assertEqual(verdict, "SOME", "changed and changed back: no net diff, but its tests still run")
        self.assertIn("DewCoreTests/TipDeckTests", classes)
        self.assertIn(("M", cards), {(r[0], r[1]) for r in reasons})
        # A deleted private source, as a public one: everything.
        os.remove("Private/Sources/DewCore/Search/QuerySpeller.swift")
        verdict, _, _, why = selector.select(self.base)
        self.assertEqual(verdict, "ALL")
        self.assertIn("QuerySpeller.swift: deleted or renamed inside a unit target", why[0])
        self.private("checkout", "--", ".")
        # The bridge, and a file only the bridge uses: its callers reach both without naming them.
        for path, text, reason in (
                ("Private/Sources/DewCore/Extras/Bridge.swift",
                 "final class Bridge {\n  func on() -> Bool { !CardStore.on }\n}\n", "shared: DewCore/Extras/"),
                ("Private/Sources/DewCore/Help/CardStore.swift",
                 "enum CardStore {\n  static let on = false\n}\n", "used by Private/Sources/DewCore/Extras/Bridge.swift")):
            with self.subTest(path=path):
                self.write(path, text)
                verdict, _, _, why = selector.select(self.base)
                self.assertEqual(verdict, "ALL")
                self.assertIn(reason, why[0])
                self.private("checkout", "--", ".")
        # History with no commit in common with its main.
        self.private("switch", "-q", "--orphan", "stray")
        self.private("commit", "-q", "--allow-empty", "-m", "stray")
        verdict, _, _, why = selector.select(self.base)
        self.assertEqual(verdict, "ALL")
        self.assertIn("no commit in common with its main", why[0])

    def test_a_public_change_runs_the_private_tests_that_name_it(self):
        self.private_checkout()
        self.write("Sources/DewCore/Search/QueryRanker.swift", "struct QueryRanker {\n  func rank() { }\n}\nfunc rankAll() {}\n")
        verdict, classes, _ = self.run_selector()
        self.assertEqual(verdict, "SOME")
        self.assertIn("DewCoreTests/RankSpellTests", classes)   # names rankAll, and in Search/ in Private's tree
        self.assertNotIn("DewCoreTests/TipDeckTests", classes)

    def test_a_private_checkout_with_no_main_runs_everything(self):
        self.private_checkout()
        self.private("branch", "-m", "main", "trunk")
        self.write("docs/testing.md", "# Testing\nmore\n")
        verdict, _, why = self.run_selector()
        self.assertEqual(verdict, "ALL")
        self.assertIn("no main to compare with", why[0])

    def test_a_base_that_cant_be_resolved_runs_everything(self):
        out = subprocess.run(["python3", str(SCRIPT), "--xcodebuild", "no-such-commit"], capture_output=True, text=True)
        self.assertEqual((out.returncode, out.stdout), (0, "ALL\n"))
        self.assertIn("can't resolve", out.stderr)

    def test_xcodebuild_for_a_head_the_checkout_doesnt_have_runs_everything(self):
        self.write("docs/testing.md", "# Testing\nmore\n")
        head = self.commit("docs")
        self.git("checkout", "-q", self.base)
        out = subprocess.run(["python3", str(SCRIPT), "--xcodebuild", self.base, head], capture_output=True, text=True)
        self.assertEqual(out.stdout, "ALL\n")
        self.assertIn("not " + head[:9], out.stderr)

    def test_test_support_runs_everything(self):
        for path in ("Tests/DewCoreTests/Shell/ShellTestCase.swift", "Tests/DewCoreTests/Backend/SyncTestSupport.swift"):
            with self.subTest(path=path):
                self.write(path, Path(path).read_text() + EDIT)
                verdict, _, why = self.run_selector()
                self.assertEqual(verdict, "ALL")
                self.assertIn("test support", why[0])
                self.base = self.git("rev-parse", "HEAD").strip()

    def test_a_test_file_named_fixture_tests_is_a_test_file(self):
        self.write("Tests/DewCoreTests/Backend/RecordsFixtureTests.swift",
                   FILES["Tests/DewCoreTests/Backend/RecordsFixtureTests.swift"] + EDIT)
        self.assertEqual(self.run_selector()[:2], ("SOME", {"DewCoreTests/RecordsFixtureTests"}))

    def test_a_file_with_several_classes_runs_them_all(self):
        self.write("Tests/DewCoreTests/Autofill/AutofillCoreTests.swift",
                   FILES["Tests/DewCoreTests/Autofill/AutofillCoreTests.swift"] + EDIT)
        self.assertEqual(self.run_selector()[1], {"DewCoreTests/AutofillCoreTests", "DewCoreTests/AutofillMatchTests"})

    def test_a_subclass_of_a_base_class_runs_alone(self):
        self.write("Tests/DewCoreTests/Shell/LayoutTests.swift", FILES["Tests/DewCoreTests/Shell/LayoutTests.swift"] + EDIT)
        self.assertEqual(self.run_selector()[1], {"DewCoreTests/LayoutTests"})

    def test_a_deleted_file_outside_the_unit_targets_runs_only_its_readers(self):
        os.remove("Sources/DewApp/Resources/AppIcon.png")
        os.remove("docs/testing.md")
        self.assertEqual(self.run_selector()[:2], ("SOME", set()))
        self.base = self.git("rev-parse", "HEAD").strip()
        os.remove("Sources/DewApp/Sidebar/SidebarView.swift")
        self.assertEqual(self.run_selector()[:2], ("SOME", SCANS))
        # A folder the change moves, with its row: the old files go by the base's rules, which know them, and a page a
        # test read runs that test, the base's reader. A deleted file neither side's rules know runs everything.
        script = SCRIPT.read_text()
        self.write("scripts/unit-tests-for-change.py", script.replace('"Tests/E2E/", ', '"Tests/E2E/", "Tests/OldGame/", ')
                   .replace("READERS = [\n", 'READERS = [\n    ("Sources/DewApp/Resources/OldGame.html", None, '
                                             '["SettingsSearchSourceTests"]),\n'))
        self.write("Tests/OldGame/game.test.mjs", "//\n")
        self.write("Sources/DewApp/Resources/OldGame.html", "<p></p>\n")
        self.write("Somewhere/old.txt", "?\n")
        self.base = self.commit("the game")
        self.write("scripts/unit-tests-for-change.py", script)
        self.git("mv", "Tests/OldGame", "Tests/E2E/game")
        os.remove("Sources/DewApp/Resources/OldGame.html")
        self.assertEqual(self.run_selector()[:2], ("SOME", {"DewCoreTests/SettingsSearchSourceTests"}))
        self.base = self.git("rev-parse", "HEAD").strip()
        os.remove("Somewhere/old.txt")
        verdict, _, why = self.run_selector()
        self.assertEqual(verdict, "ALL")
        self.assertEqual(why, ["Somewhere/old.txt: no rule knows this path"])
        # A base whose tables it can't read (one built by code) leaves the head's alone, which don't know the old folder.
        self.write("scripts/unit-tests-for-change.py", script.replace('"Tests/E2E/", ', '"Tests/E2E/", "Tests/OldGame/", ')
                   .replace('NOTHING_COMPILES_FILES = ("README.md", ', 'NOTHING_COMPILES_FILES = tuple(("README.md", ')
                   .replace('".gitignore")\n', '".gitignore"))\n'))
        self.write("Tests/OldGame/game.test.mjs", "//\n")
        self.base = self.commit("the game, again")
        self.write("scripts/unit-tests-for-change.py", script)
        os.remove("Tests/OldGame/game.test.mjs")
        verdict, _, why = self.run_selector()
        self.assertEqual(verdict, "ALL")
        self.assertIn("Tests/OldGame/game.test.mjs: no rule knows this path", why)

    def test_the_private_paths_run_their_readers(self):
        rows = selector.private_paths()[0]
        if not rows:
            self.skipTest("this checkout has no Private/scripts/unit_test_paths.py")
        for prefix, ext, classes in rows:
            with self.subTest(prefix=prefix):
                self.write(prefix + "x" + (ext or ".json") if prefix.endswith("/") else prefix, "{\"a\": 1}\n")
                verdict, selected, _ = self.run_selector()
                self.assertEqual(verdict, "SOME")
                self.assertLessEqual({f"DewCoreTests/{c}" for c in classes}, selected)
                self.base = self.git("rev-parse", "HEAD").strip()

    def test_private_paths_read_their_file_and_none_without_it(self):
        rows = 'READERS = [("Elsewhere/fixtures/", None, ["RecordsFixtureTests"])]\nNOTHING_COMPILES = ("Elsewhere/",)\n'
        self.write("unit_test_paths.py", rows + 'FIXTURE_READERS = ["RecordsFixtureTests"]\n')
        self.assertEqual(selector.private_paths(Path("unit_test_paths.py").resolve()),
                         ([("Elsewhere/fixtures/", None, ["RecordsFixtureTests"])], ("Elsewhere/",),
                          ["RecordsFixtureTests"]))
        self.write("older_paths.py", rows)   # a file from before FIXTURE_READERS: none
        self.assertEqual(selector.private_paths(Path("older_paths.py").resolve())[2], [])
        self.assertEqual(selector.private_paths(Path("missing.py").resolve()), ([], (), []))

    def test_untracked_files_count_when_head_is_the_checkout(self):
        self.write("Somewhere/new.txt", "?\n")
        head = self.git("rev-parse", "HEAD").strip()
        verdict, _, _, why = selector.select(self.base, head)
        self.assertEqual(verdict, "ALL")
        self.assertIn("Somewhere/new.txt", why[0])

    # Changed files mapped to the tests that read them.

    def test_a_dewcore_file_runs_the_tests_of_the_files_that_use_it(self):
        # PasswordsPageScript.source is FieldDetector.source + …; its DOM tests name PasswordsPageScript only.
        self.write("Sources/DewCore/Autofill/FieldDetector.swift",
                   'public enum FieldDetector {\n  public static let source = "y"\n}\n')
        verdict, classes, _ = self.run_selector()
        self.assertEqual(verdict, "SOME")
        self.assertIn("DewCoreTests/PasswordsPageScriptDOMTests", classes)
        self.assertIn("DewCoreTests/FieldDetectorTests", classes)
        self.assertNotIn("DewCoreTests/SiteMatchingTests", classes)

    def test_a_file_that_only_extends_a_type_runs_what_the_type_runs(self):
        # FieldDetectorPatterns only extends FieldDetector; its patterns reach the passwords page script.
        self.write("Sources/DewCore/Autofill/FieldDetectorPatterns.swift",
                   'extension FieldDetector {\n  static let chromiumPatterns = "q"\n}\n')
        verdict, classes, _ = self.run_selector()
        self.assertEqual(verdict, "SOME")
        self.assertIn("DewCoreTests/PasswordsPageScriptDOMTests", classes)
        self.assertIn("DewCoreTests/FieldDetectorTests", classes)
        # The type's own file changing only its comments beside it: the extension still runs what the type runs.
        self.base = self.git("rev-parse", "HEAD").strip()
        self.write("Sources/DewCore/Autofill/FieldDetectorPatterns.swift",
                   'extension FieldDetector {\n  static let chromiumPatterns = "r"\n}\n')
        self.write("Sources/DewCore/Autofill/FieldDetector.swift",
                   '/// Finds the fields.\n' + FILES["Sources/DewCore/Autofill/FieldDetector.swift"])
        verdict, classes, _ = self.run_selector()
        self.assertEqual(verdict, "SOME")
        self.assertIn("DewCoreTests/PasswordsPageScriptDOMTests", classes)

    def test_a_dewcore_file_runs_the_tests_named_after_its_users(self):
        # LeftoverPages calls SiteMatching; LeftoverPagesTests is in another folder and never names SiteMatching.
        self.write("Sources/DewCore/Passwords/SiteMatching.swift", "enum SiteMatching {\n  static func host() { }\n}\n")
        verdict, classes, _ = self.run_selector()
        self.assertEqual(verdict, "SOME")
        self.assertIn("DewCoreTests/LeftoverPagesTests", classes)
        # A test helper names it (makeVault calls SiteMatching): the tests that use the helper run too.
        self.assertIn("DewCoreTests/VaultSyncTests", classes)

    def test_fixtures_the_unit_tests_read_are_test_support(self):
        # A fixture inside a test target, and Tests/Fixtures the unit tests read, run everything.
        for path in ("Tests/DewCoreTests/Cookies/Fixtures/store.binarycookies", "Tests/Fixtures/autofill/login.html"):
            with self.subTest(path=path):
                self.write(path, Path(path).read_text() + "more\n")
                verdict, _, why = self.run_selector()
                self.assertEqual(verdict, "ALL")
                self.assertIn("test support", why[0])
                self.base = self.git("rev-parse", "HEAD").strip()
        self.write("Tests/Fixtures/engine/page.html", "<p>more</p>\n")
        self.assertEqual(self.run_selector()[:2], ("SOME", set()))

    def test_every_class_in_the_help_folder_reads_the_help_pages(self):
        # A new Help test class is a reader without a READERS edit.
        self.write("Tests/DewCoreTests/Help/HelpIndexTests.swift", "import XCTest\nfinal class HelpIndexTests: XCTestCase {}\n")
        self.base = self.commit("new help test")
        self.write("Sources/DewApp/Resources/Help/split-view.md", "# Split view\nmore\n")
        self.assertIn("DewCoreTests/HelpIndexTests", self.run_selector()[1])

    def test_a_test_that_reads_repository_files_unlisted_runs_everything(self):
        # A reader nobody listed: changes outside the test files can't be mapped, so they run everything.
        self.write("Tests/DewCoreTests/Search/DocsLinkTests.swift",
                   "import XCTest\nfinal class DocsLinkTests: XCTestCase {\n"
                   "  let root = URL(fileURLWithPath: #filePath).appendingPathComponent(\"../../docs\")\n}\n")
        self.base = self.commit("an unlisted reader")
        self.write("docs/testing.md", "# Testing\nmore\n")
        verdict, _, why = self.run_selector()
        self.assertEqual(verdict, "ALL")
        self.assertIn("DocsLinkTests.swift", why[0])
        self.base = self.git("rev-parse", "HEAD").strip()
        # A change to a test file still maps to its classes.
        self.write("Tests/DewCoreTests/Search/QueryRankerTests.swift",
                   FILES["Tests/DewCoreTests/Search/QueryRankerTests.swift"] + EDIT)
        self.assertEqual(self.run_selector()[:2], ("SOME", {"DewCoreTests/QueryRankerTests"}))

    def test_a_test_that_reads_through_test_checkout_unlisted_runs_everything(self):
        # How tests find the checkout now: TestCheckout.file, .root or .privateRoot, each a reader of its own.
        for n, call in enumerate(('TestCheckout.file("docs/testing.md")',
                                  'TestCheckout.root.appendingPathComponent("docs")',
                                  'TestCheckout.privateRoot.appendingPathComponent("docs")')):
            with self.subTest(call):
                self.write("Tests/DewCoreTests/Search/DocsLinkTests.swift",
                           f"import XCTest\nfinal class DocsLinkTests: XCTestCase {{\n  let root = {call}\n}}\n")
                self.base = self.commit(f"an unlisted reader: {call}")
                self.write(f"docs/testing-{n}.md", "# Testing\nmore\n")   # a doc only that reader might read
                verdict, _, why = self.run_selector()
                self.assertEqual(verdict, "ALL")
                self.assertIn("DocsLinkTests.swift", why[0])

    def test_this_repository_lists_every_test_that_reads_its_files(self):
        # The same check on the real repository: a test that reads repository files must be in READERS/FIXTURE_READERS.
        os.chdir(self.old_cwd)
        root = subprocess.run(["git", "-C", str(SCRIPT.parent), "rev-parse", "--show-toplevel"], capture_output=True,
                              text=True, check=True).stdout.strip()
        os.chdir(root)
        tree = selector.Tree("HEAD")
        private = selector.private_checkout()
        if isinstance(private, tuple):   # Private/'s tests join DewCoreTests
            tree.nest(selector.Tree("HEAD", private[0], selector.PRIVATE))
        repo = selector.Repo(tree, tree)
        self.assertTrue(repo.test_classes)
        self.assertEqual(repo.unlisted_readers, [], "add their classes to READERS or FIXTURE_READERS")
        self.assertEqual({c for c in repo.help_classes}, {f"DewCoreTests/{c}" for p in repo.test_files
                         if p.startswith(selector.HELP_TEST_FOLDERS) for c in repo.classes_in.get(p, ())})


class DefaultBaseTests(SelectorTests):
    """The base a plain `make test` uses (--default-base), and the Makefile's mode choice end to end."""

    def branch_with(self, path, text):
        self.git("checkout", "-q", "-b", "work")
        self.write(path, text)
        return self.commit("change")

    def test_on_main_it_runs_everything(self):
        self.assertEqual(selector.default_base(), ("ALL", None, f"HEAD {self.base[:9]} is on main, no change to select for"))

    def test_on_main_a_change_of_privates_own_diffs_public_at_its_head(self):
        self.private_checkout()
        pbase = self.private("rev-parse", "HEAD").strip()
        self.git("checkout", "-q", "-b", "work")
        on_main = f"HEAD {self.base[:9]} is on main"
        self.assertEqual(selector.default_base(), ("ALL", None, f"{on_main}, no change to select for"), "a clean Private/")
        why = f"{on_main}; Private/ has a change of its own since {pbase[:9]}, its merge-base with its main"
        self.write("Private/docs/notes.md", "# Notes\nmore\n")
        self.assertEqual(selector.default_base(), ("BASE", self.base, why), "uncommitted")
        self.private("switch", "-q", "-c", "work")
        self.private("commit", "-q", "-am", "notes")
        self.assertEqual(selector.default_base(), ("BASE", self.base, why), "committed")
        self.assertEqual(selector.select(self.base)[:2], ("SOME", set()), "a private doc: no unit test")
        # Private/'s main branch out, ahead of its origin/main: its commits are main's, as public's would be.
        self.private("update-ref", "refs/remotes/origin/main", pbase)
        self.private("branch", "-f", "main", "HEAD")
        self.private("switch", "-q", "main")
        verdict, base, why = selector.default_base()
        self.assertEqual((verdict, base), ("ALL", None))
        self.assertIn("Private/ has main out", why)

    def test_a_branch_without_an_origin_uses_its_merge_base_with_main(self):
        self.branch_with("docs/testing.md", "# Testing\nmore\n")
        self.assertEqual(selector.default_base(), ("BASE", self.base, "the merge-base of HEAD and main"))

    def test_origin_main_comes_before_a_stale_main(self):
        self.git("remote", "add", "origin", "git@github.com:example/dew.git")
        self.write("docs/testing.md", "# Testing\nnewer main\n")
        newer = self.commit("main moved")
        self.git("update-ref", "refs/remotes/origin/main", newer)
        self.git("branch", "-f", "stale", self.base)
        self.git("checkout", "-q", "-b", "work")
        self.git("branch", "-f", "main", self.base)   # the local main is behind origin's
        self.write("docs/testing.md", "# Testing\nwork\n")
        self.commit("work")
        self.assertEqual(selector.default_base(), ("BASE", newer, "the merge-base of HEAD and origin/main"))

    def test_the_main_branch_out_runs_everything_even_ahead_of_origin_main(self):
        # Local main ahead of origin/main has a merge-base that isn't HEAD, but its commits are main's.
        self.git("remote", "add", "origin", "git@github.com:example/dew.git")
        self.git("update-ref", "refs/remotes/origin/main", self.base)
        self.write("Sources/DewCore/Search/SearchHistory.swift", "final class SearchHistory {}\n// ahead\n")
        ahead = self.commit("main, not pushed yet")
        self.assertEqual(selector.default_base(), ("ALL", None, f"the checkout has main out, {ahead[:9]}, ahead of "
                                                                 "origin/main: its commits are main's"))
        self.git("branch", "-m", "main", "master")
        self.assertEqual(selector.default_base()[:2], ("ALL", None))
        self.git("checkout", "-q", "-b", "work")   # the same commit on a branch is a change to select for
        self.assertEqual(selector.default_base(), ("BASE", self.base, "the merge-base of HEAD and origin/main"))

    def test_a_revert_of_a_newer_main_change_on_a_stale_base_still_runs_its_tests(self):
        # Main changes SearchHistory.swift; the branch, made from that newer main, reverts it. With a stale
        # origin/main the merge-base is before main's change, so the net diff has no SearchHistory.swift at all.
        self.git("remote", "add", "origin", "git@github.com:example/dew.git")
        self.git("update-ref", "refs/remotes/origin/main", self.base)   # stale: not fetched since
        path = "Sources/DewCore/Search/SearchHistory.swift"
        self.write(path, "final class SearchHistory { var limit = 50 }\n")
        self.commit("newer main")
        self.git("checkout", "-q", "-b", "work")
        self.write(path, FILES[path])
        self.write("docs/testing.md", "# Testing\nmore\n")
        self.commit("revert the limit")
        self.assertEqual(selector.default_base()[:2], ("BASE", self.base))
        self.assertNotIn(path, {p for _, p in selector.name_status(self.base)})   # the net diff misses it
        verdict, classes, reasons, _ = selector.select(self.base)
        self.assertEqual(verdict, "SOME")
        self.assertIn("DewCoreTests/SearchHistoryTests", classes)
        self.assertIn(("M", path), {(r[0], r[1]) for r in reasons})

    def test_an_origin_without_main_falls_back_to_main(self):
        self.git("remote", "add", "origin", "https://github.com/example/dew.git")
        self.branch_with("docs/testing.md", "# Testing\nmore\n")
        self.assertEqual(selector.default_base(), ("BASE", self.base, "the merge-base of HEAD and main"))

    def test_a_copy_whose_origin_is_a_folder_runs_everything(self):
        # A clone of a local checkout, or a copy of a bare base.git: their main can be hundreds of commits old.
        for url in ("/Users/me/src/dew", "../base.git", "file:///Users/me/build/base.git"):
            self.git("remote", "remove", "origin") if url != "/Users/me/src/dew" else None
            self.git("remote", "add", "origin", url)
            self.git("update-ref", "refs/remotes/origin/main", self.base)
            verdict, base, why = selector.default_base()
            self.assertEqual((verdict, base), ("ALL", None), url)
            self.assertIn(f"origin is {url}", why)

    def test_no_main_runs_everything(self):
        self.git("branch", "-m", "main", "trunk")
        self.assertEqual(selector.default_base(), ("ALL", None, "no main in this checkout"))
        self.git("remote", "add", "origin", "https://github.com/example/dew.git")
        self.assertEqual(selector.default_base(), ("ALL", None, "no origin/main or main in this checkout"))

    def test_the_default_base_line(self):
        self.branch_with("docs/testing.md", "# Testing\nmore\n")
        out = subprocess.run(["python3", str(SCRIPT), "--default-base"], capture_output=True, text=True)
        self.assertEqual((out.returncode, out.stdout), (0, self.base + "\n"))
        self.assertEqual(out.stderr, f"unit tests: selective, base {self.base[:9]} (the merge-base of HEAD and main); "
                                     "UNIT_ALL=1 runs everything\n")
        self.git("checkout", "-q", "main")
        out = subprocess.run(["python3", str(SCRIPT), "--default-base"], capture_output=True, text=True)
        self.assertEqual(out.stdout, "ALL\n")
        self.assertIn("unit tests: full run (HEAD", out.stderr)

    # The Makefile: the real one and the real selector in the made-up repository, xcodegen and xcodebuild stubbed.

    def make_test(self, *args, env=None):
        stubs = Path(self.temp.name) / ".stubs"
        stubs.mkdir(exist_ok=True)
        for tool, body in (("xcodegen", "exit 0"), ("xcodebuild", 'echo "XCODEBUILD $*" >&2')):
            (stubs / tool).write_text(f"#!/bin/sh\n{body}\n")
            (stubs / tool).chmod(0o755)
        run_env = {**os.environ, "PATH": f"{stubs}:{os.environ['PATH']}", **(env or {})}
        out = subprocess.run(["make", "--no-print-directory", "test", *args], stdout=subprocess.PIPE,
                             stderr=subprocess.STDOUT, text=True, env=run_env)
        lines = [l for l in out.stdout.splitlines() if l.startswith(("unit tests:", "XCODEBUILD"))]
        self.make_lines = lines
        return lines[0], [l for l in lines if l.startswith("XCODEBUILD")]

    def make_repo_with_the_makefile(self):
        root = SCRIPT.parent.parent
        self.write("Makefile", (root / "Makefile").read_text())
        self.write("scripts/unit-tests-for-change.py", SCRIPT.read_text())
        self.write("scripts/lint.py", "print('lint: ok (stub)')\n")   # make lint has its own tests (test_lint.py)
        self.write("scripts/check-release-e2e.py", "print('release e2e: ok (stub)')\n")   # test_check_release_e2e.py
        self.write(".gitignore", ".stubs/\nbuild/\n")
        self.base = self.commit("the real Makefile")

    @unittest.skipUnless(subprocess.run(["sh", "-c", "command -v make"], capture_output=True).returncode == 0, "no make")
    def test_the_makefile_chooses_the_mode(self):
        self.make_repo_with_the_makefile()
        mode, runs = self.make_test()
        self.assertEqual(mode, f"unit tests: full run (HEAD {self.base[:9]} is on main, no change to select for)")
        self.assertEqual(len(runs), 1)
        self.assertNotIn("-only-testing", runs[0])

        self.branch_with("Sources/DewCore/Search/SearchHistory.swift", "final class SearchHistory {}\n" + EDIT)
        mode, runs = self.make_test()
        self.assertEqual(mode, f"unit tests: selective, from the PR's base {self.base[:9]} (the merge-base of HEAD and "
                               "main); UNIT_ALL=1 runs everything")
        self.assertIn("-only-testing:DewCoreTests/SearchHistoryTests", runs[0])
        selective = runs[0]
        # The stubbed run left no results: nothing to credit, and it says so.
        self.assertTrue(any("not credited (make test): no test results" in l for l in self.make_lines), self.make_lines)

        mode, runs = self.make_test("UNIT_ALL=1")
        self.assertEqual(mode, "unit tests: full run (UNIT_ALL=1)")
        self.assertNotIn("-only-testing", runs[0])

        mode, _ = self.make_test("UNIT_ALL=0")
        self.assertIn("selective", mode)
        mode, _ = self.make_test(env={"UNIT_ALL": "1", "UNIT_BASE": "HEAD"})   # never from the environment
        self.assertIn("(the merge-base of HEAD and main)", mode)

        mode, runs = self.make_test(f"UNIT_BASE={self.base}")
        self.assertEqual(mode, f"unit tests: selective, base {self.base} (UNIT_BASE); UNIT_ALL=1 runs everything")
        self.assertIn("-only-testing:DewCoreTests/SearchHistoryTests", runs[0])

        mode, runs = self.make_test(f"UNIT_BASE={self.base}", "UNIT_ALL=1")   # the explicit ask for more wins
        self.assertEqual(mode, "unit tests: full run (UNIT_ALL=1)")
        self.assertEqual(len(runs), 1)
        self.assertNotIn("-only-testing", runs[0])

        # A pass of that pick (as the run's results would credit it): the next make test starts there.
        first = self.git("rev-parse", "HEAD").strip()
        picked = [f.split(":", 1)[1].split("/")[1] for f in selective.split() if f.startswith("-only-testing:")]
        with contextlib.redirect_stdout(io.StringIO()):
            selector.record_run((first, None), 0, test_results(*picked), [f"-only-testing:DewCoreTests/{c}" for c in picked],
                                "make test")
        self.write("docs/testing.md", "# Testing\nmore\n")
        self.commit("docs")
        mode, runs = self.make_test()
        self.assertTrue(mode.startswith(f"unit tests: selective, from the last head that passed, {first[:9]} (make test, "),
                        mode)
        self.assertEqual(len(runs), 1)
        self.assertIn("build-for-testing", runs[0], "a docs change since the pass: nothing to run, the scheme built")

        self.git("remote", "add", "origin", "/Users/me/src/dew")
        mode, runs = self.make_test()
        self.assertTrue(mode.startswith("unit tests: full run (origin is /Users/me/src/dew"), mode)
        self.assertNotIn("-only-testing", runs[0])


def test_results(*classes, failed=(), not_run=(), bundle="DewCoreTests"):
    """`xcresulttool get test-results tests` JSON: one test case per class ('Class' in `bundle`, or 'Bundle/Class'),
    Passed unless failed or not run."""
    def result(c):
        return "Failed" if c in failed else "Not Run" if c in not_run else "Passed"
    bundles = {}
    for c in classes:
        b, _, name = c.rpartition("/")
        bundles.setdefault(b or bundle, []).append(name)
    return {"testNodes": [{"name": "Dew", "nodeType": "Test Plan", "children": [
        {"name": f"{b}.xctest", "nodeType": "Unit test bundle", "children": [
            {"name": c, "nodeType": "Test Suite", "children": [
                {"name": "testIt()", "nodeType": "Test Case", "result": result(c)}]}
            for c in names]} for b, names in bundles.items()]}]}


# A full run's results: every class of the made-up repository's DewCoreTests and DewEngineTests.
EVERY_CLASS = {f"DewCoreTests/{c}" for path, text in FILES.items() if path.startswith("Tests/DewCoreTests/")
               for c in re.findall(r"class (\w+): \w+", text)} | {
               f"DewEngineTests/{c}" for path, text in FILES.items() if path.startswith("Tests/DewEngineTests/")
               for c in re.findall(r"@interface (\w+) : XCTestCase", text)}


class LastPassTests(unittest.TestCase):
    """A pick with no base starts at the last head whose pick passed (the record), or at the PR's base."""

    # The made-up repository, without SelectorTests' own tests.
    git, write, commit = SelectorTests.git, SelectorTests.write, SelectorTests.commit
    private, private_checkout, tearDown = SelectorTests.private, SelectorTests.private_checkout, SelectorTests.tearDown

    SEARCH = ("Sources/DewCore/Search/SearchHistory.swift", "final class SearchHistory {}\n" + EDIT)
    SITES = ("Sources/DewCore/Passwords/SiteMatching.swift", "enum SiteMatching {\n  static func host() {}\n}\n" + EDIT)

    def setUp(self):
        SelectorTests.setUp(self)
        self.git("checkout", "-q", "-b", "work")

    def call(self, *argv):
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            rc = selector.main(list(argv))
        return rc, out.getvalue(), err.getvalue()

    def pick(self):
        """(the classes picked, or ALL / NONE; the first line, the whole of stderr)."""
        rc, out, err = self.call("--xcodebuild")
        self.assertEqual(rc, 0, err)
        out = out.strip()
        picked = out if out in ("ALL", "NONE") else {f.split(":", 1)[1] for f in out.split()}
        return picked, err.splitlines()[0], err

    def change(self, path_text, message="change"):
        self.write(*path_text)
        return self.commit(message)

    def run_of(self, picked, failed=(), not_run=(), rc=None, flags=None, label="host T1", reported=None,
               local=False):
        """A run of `picked` (a set, or ALL for the whole suite) on HEAD, recorded; returns what it said. reported: the
        classes its results list, when not every one it ran (a bundle that crashed)."""
        head = self.git("rev-parse", "HEAD").strip()
        classes = sorted(EVERY_CLASS | {f"DewCoreTests/{c}" for c in failed}) if picked == "ALL" else sorted(picked)
        if flags is None:
            flags = [] if picked == "ALL" else [f"-only-testing:{c}" for c in classes]
        results = test_results(*(classes if reported is None else reported), failed=failed, not_run=not_run)
        rc = (1 if failed else 0) if rc is None else rc
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            selector.record_run((head, None), rc, results, flags, label, local=local)
        return out.getvalue().strip()

    def test_a_pass_moves_the_next_pick_to_its_head(self):
        first = self.change(self.SEARCH)
        picked, line, _ = self.pick()
        self.assertEqual(line, f"unit tests: selective, from the PR's base {self.base[:9]} (the merge-base of HEAD and "
                               "main); UNIT_ALL=1 runs everything")
        self.assertIn("DewCoreTests/SearchHistoryTests", picked)
        said = self.run_of(picked)
        self.assertTrue(said.startswith(f"unit tests: remembered {first[:9]} as passed (host T1, "), said)

        second = self.change(self.SITES)
        picked, line, _ = self.pick()
        self.assertTrue(line.startswith(f"unit tests: selective, from the last head that passed, {first[:9]} (host T1, "),
                        line)
        self.assertTrue(line.endswith(f"), on base {self.base[:9]}; UNIT_ALL=1 runs everything"), line)
        self.assertEqual(picked, selector.select(first, second)[1], "only what changed since the pass")
        self.assertIn("DewCoreTests/SiteMatchingTests", picked)
        self.assertNotIn("DewCoreTests/SearchHistoryTests", picked)

    def test_everything_stays_everything_only_when_the_new_change_needs_it(self):
        self.change(("Makefile", "test: gen\n"))
        self.assertEqual(self.pick()[0], "ALL")
        self.assertIn("remembered", self.run_of("ALL"))
        self.change(("docs/testing.md", "# Testing\nmore\n"))
        self.assertEqual(self.pick()[0], "NONE", "a docs fix after the full run passed")
        self.change(("project.yml", "name: Dew\nmore: 1\n"))
        picked, _, err = self.pick()
        self.assertEqual(picked, "ALL", "a build change since the pass")
        self.assertIn("project.yml: build or test setup", err)

    def test_the_head_that_passed_picks_nothing(self):
        first = self.change(self.SEARCH)
        self.run_of(self.pick()[0])
        picked, _, err = self.pick()
        self.assertEqual(picked, "NONE")
        self.assertIn(f"NONE: nothing changed since {first[:9]} passed", err)

    def test_it_falls_back_to_the_base_and_says_why(self):
        first = self.change(self.SEARCH)
        self.run_of(self.pick()[0])
        # History rewritten: the pass isn't in HEAD's history.
        self.write(*self.SITES)
        self.git("commit", "-q", "-a", "--amend", "-m", "amended")
        picked, line, _ = self.pick()
        self.assertIn(f"from the PR's base {self.base[:9]}", line)
        self.assertIn(f"not from the last pass: {first[:9]} passed, but HEAD doesn't descend from it", line)
        self.assertIn("DewCoreTests/SearchHistoryTests", picked, "the whole change again")
        self.run_of(picked)
        # A new base: main moved on and was merged in.
        self.git("checkout", "-q", "main")
        self.write("docs/testing.md", "# Testing\nnewer main\n")
        newer = self.commit("main moved")
        self.git("checkout", "-q", "work")
        self.git("merge", "-q", "--no-edit", "main")
        picked, line, _ = self.pick()
        self.assertIn(f"from the PR's base {newer[:9]}", line)
        self.assertIn(f"passed on base {self.base[:9]}, not this one", line)
        self.assertIn("DewCoreTests/SearchHistoryTests", picked)

    def test_a_flaky_failure_counts_once_a_rerun_on_the_same_head_passes(self):
        first = self.change(self.SEARCH)
        picked = self.pick()[0]
        said = self.run_of(picked, failed=("SearchHistoryTests",))
        self.assertIn(f"{first[:9]} not passed yet (host T1): it still owes SearchHistoryTests", said)
        # The next pick on that head is what it still owes.
        again, _, err = self.pick()
        self.assertEqual(again, {"DewCoreTests/SearchHistoryTests"})
        self.assertIn("it still owes 1 class(es), and runs only those", err)
        said = self.run_of(again, label="host T2")
        self.assertIn(f"remembered {first[:9]} as passed (host T2, ", said)
        self.assertIn("after a rerun of SearchHistoryTests", said)
        self.change(self.SITES)
        self.assertIn("after a rerun of SearchHistoryTests", self.pick()[1])

    def test_a_flaky_failure_in_a_full_run_owes_only_its_classes(self):
        self.change(("Makefile", "test: gen\n"))
        self.assertEqual(self.pick()[0], "ALL")
        self.assertIn("it still owes SearchHistoryTests", self.run_of("ALL", failed=("SearchHistoryTests",)))
        self.assertEqual(self.pick()[0], {"DewCoreTests/SearchHistoryTests"}, "not the whole suite again")
        self.assertIn("remembered", self.run_of({"DewCoreTests/SearchHistoryTests"}))

    def test_a_failed_full_run_still_owes_the_classes_it_never_reported(self):
        self.change(("Makefile", "test: gen\n"))
        self.assertEqual(self.pick()[0], "ALL")
        # One failed class and nothing else: the rest never ran (a bundle that crashed or never loaded).
        said = self.run_of("ALL", failed=("SearchHistoryTests",), reported=["DewCoreTests/SearchHistoryTests"])
        self.assertIn("not passed yet", said)
        owed = self.pick()[0]
        self.assertEqual(owed, EVERY_CLASS - {"DewCoreTests/ShellTestCase"},
                         "every class but a base class with no tests of its own: only the failed one ran")
        self.assertIn("not passed yet", self.run_of({"DewCoreTests/SearchHistoryTests"}, label="host T2"))
        # DewEngineTests missing, one DewCoreTests failure: the engine bundle is still owed.
        self.change(("Makefile", "test: gen2\n"))
        self.pick()
        core = [c for c in EVERY_CLASS if c.startswith("DewCoreTests/")]
        self.run_of("ALL", failed=("SearchHistoryTests",), reported=core)
        self.assertEqual(self.pick()[0], {"DewCoreTests/SearchHistoryTests", "DewEngineTests/PumpWatchTests"})
        # A full run that passes settles what is owed.
        self.assertIn("remembered", self.run_of("ALL", label="host T3"))

    def test_a_local_run_credits_nothing_when_the_checkout_changed_during_it(self):
        self.change(self.SEARCH)
        picked = self.pick()[0]
        self.write("Sources/DewCore/Search/SearchHistory.swift", "final class SearchHistory { }\n")
        said = self.run_of(picked, label="make test", local=True)
        self.assertIn("not credited (make test): the checkout changed during the run", said)
        self.git("checkout", "--", ".")
        self.assertIn("remembered", self.run_of(picked, label="make test", local=True))

    def test_a_run_that_didnt_run_everything_credits_nothing(self):
        self.change(self.SEARCH)
        picked = self.pick()[0]
        said = self.run_of(picked, not_run=("SearchHistoryTests",), rc=1)
        self.assertIn("not credited (host T1)", said)
        self.assertEqual(self.pick()[0], picked, "it still owes the whole pick")
        # A failed run with no failed test (it stopped before the results), and a run of no tests: nothing either.
        self.assertIn("with no failed test", self.run_of(picked, rc=65))
        head = self.git("rev-parse", "HEAD").strip()
        with contextlib.redirect_stdout(io.StringIO()) as out:
            selector.record_run((head, None), 0, None, [f"-only-testing:{c}" for c in picked], "make test")
        self.assertIn("no test results", out.getvalue())
        # A full run that skipped a class doesn't settle a pick of everything.
        self.change(("Makefile", "test: gen\n"))
        self.pick()
        self.run_of("ALL", flags=["-skip-testing:DewCoreTests/SearchHistoryTests"])
        self.assertEqual(self.pick()[0], "ALL")

    def test_a_filter_it_cant_read_credits_nothing(self):
        # A run narrowed in a form it doesn't read looks like the whole suite: the classes it left out are just absent.
        one = {"DewCoreTests/SearchHistoryTests"}
        two_words = ["-only-testing", "DewCoreTests/SearchHistoryTests"]
        self.change(self.SEARCH)
        picked = self.pick()[0]
        for flags in (two_words, ["-only-testing:@classes.txt"], ["-testPlan", "Quick"]):
            self.assertIn("not credited (host T1): its test filter", self.run_of(one, flags=flags))
        self.assertEqual(self.pick()[0], picked, "it still owes the whole pick")
        self.change(("Makefile", "test: gen\n"))
        self.assertEqual(self.pick()[0], "ALL")
        self.assertIn("not credited", self.run_of(one, flags=two_words))
        self.assertEqual(self.pick()[0], "ALL")
        self.change(self.SITES)   # no pick made for this head
        self.assertIn("not remembered: its test filter", self.run_of(one, flags=two_words))
        self.assertIn("from the PR's base", self.pick()[1])

    def test_a_run_of_part_of_the_pick_credits_that_part(self):
        self.change(self.SEARCH)
        picked = self.pick()[0]
        self.assertIn("not passed yet", self.run_of({"DewCoreTests/SearchHistoryTests"}))
        self.assertEqual(self.pick()[0], picked - {"DewCoreTests/SearchHistoryTests"})

    def test_uncommitted_edits_arent_remembered(self):
        self.change(self.SEARCH)
        self.write("docs/testing.md", "# Testing\nmore\n")
        _, line, _ = self.pick()
        self.assertIn("uncommitted edits: a pass of this pick won't be remembered", line)
        rc, out, err = self.call("--tested-heads")
        self.assertEqual((rc, out), (3, ""))
        self.git("checkout", "--", ".")
        rc, out, _ = self.call("--tested-heads")
        self.assertEqual((rc, out), (0, self.git("rev-parse", "HEAD")))

    def test_an_explicit_base_ignores_the_record_and_writes_none(self):
        self.change(self.SEARCH)
        self.run_of(self.pick()[0])
        second = self.change(self.SITES)
        rc, out, _ = self.call("--xcodebuild", self.base, "HEAD")
        self.assertIn("-only-testing:DewCoreTests/SearchHistoryTests", out)
        said = self.run_of(selector.select(self.base, second)[1])
        self.assertIn("not remembered: no pick with no base was made for it", said)

    def test_a_full_run_with_no_pick_is_remembered(self):
        first = self.change(self.SEARCH)
        self.assertIn(f"remembered {first[:9]} as passed", self.run_of("ALL"))
        self.change(self.SITES)
        self.assertIn(f"from the last head that passed, {first[:9]}", self.pick()[1])

    def test_an_older_head_finishing_late_keeps_the_newer_record(self):
        first = self.change(self.SEARCH)
        picked = self.pick()[0]
        second = self.change(self.SITES)
        self.run_of(self.pick()[0])   # the newer head first (it picked from the base: everything since)
        self.git("checkout", "-q", first)
        said = self.run_of(picked)
        self.assertIn(f"the record stays at {second[:9]}", said)
        self.assertEqual(selector.read_record(selector.PASSED_FILE)["head"], second)

    def test_a_record_it_cant_read_is_no_record(self):
        self.change(self.SEARCH)
        selector.state_path(selector.PASSED_FILE).write_text(json.dumps({"version": 99, "head": "x"}))
        self.assertIn(f"from the PR's base {self.base[:9]} (the merge-base of HEAD and main); UNIT_ALL", self.pick()[1])
        selector.state_path(selector.PASSED_FILE).write_text("{")
        self.assertIn("from the PR's base", self.pick()[1])

    def test_on_main_it_runs_everything_and_remembers_nothing(self):
        self.git("checkout", "-q", "main")
        picked, line, _ = self.pick()
        self.assertEqual(picked, "ALL")
        self.assertTrue(line.startswith("unit tests: full run (HEAD"), line)
        self.assertIn("not remembered", self.run_of("ALL"))

    def test_private_starts_from_its_head_that_passed(self):
        self.private_checkout()
        self.change(("docs/testing.md", "# Testing\nmore\n"))
        self.private("switch", "-q", "-c", "work")
        cards = "Private/Sources/DewCore/Help/TipDeck.swift"
        self.write(cards, "enum TipDeck {\n  static let all = 2\n}\n")
        self.private("commit", "-q", "-am", "cards")
        picked = self.pick()[0]
        self.assertIn("DewCoreTests/TipDeckTests", picked)
        head = self.git("rev-parse", "HEAD").strip()
        phead = self.private("rev-parse", "HEAD").strip()
        self.assertEqual(self.call("--tested-heads")[1], f"{head},{phead}\n")
        with contextlib.redirect_stdout(io.StringIO()) as out:
            selector.record_run((head, phead), 0, test_results(*[c.split("/")[1] for c in picked]),
                                [f"-only-testing:{c}" for c in picked], "host T1")
        self.assertIn("remembered", out.getvalue())
        # A Private/ fix elsewhere picks only its own diff.
        self.write("Private/Tests/DewCoreTests/Search/RankSpellTests.swift",
                   "import XCTest\nfinal class RankSpellTests: XCTestCase {\n  func testIt() { rankAll(); rankAll() }\n}\n")
        self.private("commit", "-q", "-am", "speller")
        picked, line, err = self.pick()
        self.assertIn(f"from the last head that passed, {head[:9]}", line)
        self.assertIn(f"Private/ {phead[:9]}..its working tree", err)
        self.assertNotIn("DewCoreTests/TipDeckTests", picked)
        self.assertIn("DewCoreTests/RankSpellTests", picked)
        # Private/'s history rewritten: from the bases again.
        self.private("commit", "-q", "--amend", "-m", "speller, amended", "--reset-author")
        self.private("reset", "-q", "--soft", "HEAD~2")
        self.private("commit", "-q", "-m", "squashed")
        picked, line, _ = self.pick()
        self.assertIn(f"Private/ doesn't descend from {phead[:9]}", line)
        self.assertIn("DewCoreTests/TipDeckTests", picked)

    def test_a_change_only_private_has_picks_from_publics_head_and_is_remembered(self):
        # Public's HEAD is on main: only Private/'s own change is selected for, and a pass of it records both heads.
        self.private_checkout()
        self.private("switch", "-q", "-c", "work")
        self.write("Private/docs/notes.md", "# Notes\nmore\n")
        self.private("commit", "-q", "-am", "notes")
        picked, line, _ = self.pick()
        self.assertEqual(picked, "NONE", "a private doc")
        self.assertIn(f"from the PR's base {self.base[:9]} (HEAD {self.base[:9]} is on main; Private/ has", line)
        self.write("Private/Tests/DewCoreTests/Search/RankSpellTests.swift",
                   "import XCTest\nfinal class RankSpellTests: XCTestCase {\n  func testIt() { rankAll(); rankAll() }\n}\n")
        self.private("commit", "-q", "-am", "speller")
        self.assertEqual(self.pick()[0], {"DewCoreTests/RankSpellTests"})
        heads = (self.base, self.private("rev-parse", "HEAD").strip())
        self.assertEqual(self.call("--tested-heads")[1], f"{heads[0]},{heads[1]}\n")
        with contextlib.redirect_stdout(io.StringIO()) as out:
            selector.record_run(heads, 0, test_results("RankSpellTests"), ["-only-testing:DewCoreTests/RankSpellTests"],
                                "host T1")
        self.assertIn(f"remembered {self.base[:9]} as passed", out.getvalue())
        self.write("Private/docs/notes.md", "# Notes\nmore\nagain\n")
        self.private("commit", "-q", "-am", "notes again")
        picked, line, err = self.pick()
        self.assertEqual(picked, "NONE")
        self.assertIn(f"from the last head that passed, {self.base[:9]}", line)
        self.assertIn(f"Private/ {heads[1][:9]}..its working tree", err)

class RunCheckTests(unittest.TestCase):
    @staticmethod
    def results(*suites, cases=None):
        """cases: {suite: [result, …]}; any other suite has one Passed test."""
        cases = cases or {}
        return {"testNodes": [{"name": "Dew", "nodeType": "Test Plan", "children": [
            {"name": "DewCoreTests", "nodeType": "Unit test bundle", "children": [
                {"name": s, "nodeType": "Test Suite", "children": [
                    {"name": f"test{i}()", "nodeType": "Test Case", "result": r}
                    for i, r in enumerate(cases.get(s, ["Passed"]))]}
                for s in suites]}]}]}

    def test_every_selected_class_ran(self):
        flags = ["-only-testing:DewCoreTests/ATests", "-only-testing:DewCoreTests/BTests"]
        self.assertEqual(selector.run_problems(self.results("ATests", "BTests"), flags), [])

    def test_a_missing_class_fails(self):
        problems = selector.run_problems(self.results("ATests"), ["-only-testing:DewCoreTests/ATests",
                                                                  "-only-testing:DewCoreTests/Gone"])
        self.assertEqual(len(problems), 1)
        self.assertIn("DewCoreTests/Gone", problems[0])

    def test_failed_tests_are_listed_for_the_green_check(self):
        results = self.results("ATests")
        results["testNodes"][0]["children"][0]["children"][0]["children"][0]["result"] = "Failed"
        self.assertEqual(selector.failed_tests(results), ["ATests/test0()"])

    def test_a_class_whose_tests_were_not_run_fails(self):
        # A selected class that shows up with only "Not Run" cases did not run.
        flags = ["-only-testing:DewCoreTests/ATests", "-only-testing:DewCoreTests/BTests"]
        problems = selector.run_problems(self.results("ATests", "BTests", cases={"BTests": ["Not Run", "Not Run"]}), flags)
        self.assertEqual(len(problems), 1)
        self.assertIn("missing from the run", problems[0])
        self.assertIn("DewCoreTests/BTests", problems[0])

    def test_a_class_only_partly_run_fails(self):
        # Some cases ran, one didn't.
        flags = ["-only-testing:DewCoreTests/ATests"]
        problems = selector.run_problems(self.results("ATests", cases={"ATests": ["Passed", "Not Run"]}), flags)
        self.assertEqual(len(problems), 1)
        self.assertIn("only partly run", problems[0])

    def test_failed_and_skipped_tests_ran(self):
        # A failure is a run (the FAIL lines judge it); an XCTSkip opt-in skip is a run too.
        flags = ["-only-testing:DewCoreTests/ATests", "-only-testing:DewCoreTests/LiveTests"]
        results = self.results("ATests", "LiveTests", cases={"ATests": ["Passed", "Failed", "Expected Failure"],
                                                            "LiveTests": ["Skipped", "Skipped"]})
        self.assertEqual(selector.run_problems(results, flags), [])

    def test_a_run_of_only_not_run_tests_ran_no_test(self):
        problems = selector.run_problems(self.results("ATests", cases={"ATests": ["Not Run"]}),
                                         ["-only-testing:DewCoreTests/ATests"])
        self.assertIn("the run ran no test", problems)

    def test_a_selected_class_the_run_skips_is_not_missing(self):
        # -skip-testing (CI's XCODEBUILD_FLAGS) leaves a skipped class or test out of the results altogether.
        flags = ["-skip-testing:DewEngineTests/PumpBoundTests", "-skip-testing:DewCoreTests/ATests/test1()",
                 "-only-testing:DewCoreTests/ATests", "-only-testing:DewEngineTests/PumpBoundTests"]
        self.assertEqual(selector.run_problems(self.results("ATests"), flags), [])

    def test_a_run_whose_every_selected_class_is_skipped_ran_nothing_it_had_to(self):
        flags = ["-skip-testing:DewEngineTests/PumpBoundTests", "-only-testing:DewEngineTests/PumpBoundTests"]
        self.assertEqual(selector.run_problems({"testNodes": []}, flags), [])

    def test_no_tests_fails(self):
        self.assertIn("the run ran no test", selector.run_problems({"testNodes": []}, ["-only-testing:DewCoreTests/A"]))


if __name__ == "__main__":
    unittest.main()
