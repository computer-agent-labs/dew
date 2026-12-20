#!/usr/bin/env python3
"""Which unit test classes a change can break: the selective unit run (HACKING.md, "Unit tests").

    scripts/unit-tests-for-change.py                    what a plain `make test` runs, and why, file by file: from
                                                        the last head whose run of it passed, or the PR's base
                                                        (--default-base); its first line says which, and why
    scripts/unit-tests-for-change.py --xcodebuild       the same as one line: ALL, NONE or the -only-testing: flags
                                                        (the reasons go to stderr)
    scripts/unit-tests-for-change.py BASE [HEAD]        what to run from BASE, and why, file by file
    scripts/unit-tests-for-change.py --xcodebuild BASE [HEAD]
                                                        one line for `make test UNIT_BASE=…`: ALL, NONE or the
                                                        -only-testing: flags (the reasons go to stderr)
    scripts/unit-tests-for-change.py --default-base     the base a plain `make test` uses: the merge-base of HEAD
                                                        with origin/main (main without an origin); HEAD itself
                                                        when it is on main and Private/ has a change of its own;
                                                        or ALL (HEAD on main with none, the main branch out, no
                                                        such ref, or an origin that is a folder); the mode line
                                                        goes to stderr
    scripts/unit-tests-for-change.py --check-run DERIVED_DATA FLAGS…
                                                        after the run: fails when it ran no test, or when a selected
                                                        class didn't run every one of its tests (passed, failed and
                                                        XCTSkip-skipped count as run; "Not Run" doesn't). FLAGS are
                                                        the run's: a class its -skip-testing: leaves out isn't owed
    scripts/unit-tests-for-change.py --tested-heads     the heads a run of this checkout tests (public HEAD, and
                                                        Private/'s after a comma), or exit 3 when either half has
                                                        uncommitted edits
    scripts/unit-tests-for-change.py --record-run --tested HEADS --exit RC (--results JSON | --derived DIR)
                                     [--label TEXT] FLAGS…
                                                        after a run of a pick with no base: credits the classes it
                                                        passed and remembers the head when nothing is owed (below)

The change is every file that differs between BASE and HEAD, plus the checkout's uncommitted edits and untracked files
when HEAD is what the checkout has out (or no HEAD is given), since the build compiles the working tree. A rename counts
as a delete plus an add. Every file a commit in BASE..HEAD touched counts too (a merge's own resolutions as well), even
when the net diff has it unchanged: a stale origin/main can put the base before a newer main's change that the branch
then reverts, and that revert must still run the file's tests.

Private/, when it is a checkout of its own (Private/.git, docs/public-repo.md), is part of every change: what it has
that its own main doesn't (since the merge-base of its HEAD with its origin/main, or main), committed, uncommitted or
untracked, whatever public range is asked about, since the build compiles its working tree. Its files go by the same
rules: project.yml compiles its Sources/DewCore and Sources/DewShared into DewCore and its Tests/DewCoreTests into
DewCoreTests, so its sources and tests are DewCore's and its test classes are found with public's; its other files
are matched by their path inside Private/, whose layout mirrors public's (a Swift file under its Sources is read by
the source scans as one under Sources/ is), and by Private/scripts/unit_test_paths.py's rows.

What the tests build and read (project.yml, and the TestCheckout lookups in Tests/DewCoreTests):
- DewCoreTests compiles Tests/DewCoreTests and links only DewCore (Sources/DewCore and Sources/DewShared), with
  no test host, each with Private/'s own when the checkout has it. DewEngineTests compiles Tests/DewEngineTests
  against Sources/DewEngine's headers (and, through its module map, DewEngine's). Nothing compiles Sources/DewApp,
  DewCLI or Helper into a test.
- READERS: tests that read files outside the unit targets at run time. The source scans read every .swift under
  Sources/; every class in Tests/DewCoreTests/Help (Private/'s too) reads Sources/DewApp/Resources/Help; the
  sealed-fields test reads the mock backend's table. Private/scripts/unit_test_paths.py adds the private
  repository's own (docs/public-repo.md), when the checkout has it. Fixtures the tests read inside Tests/ are test
  support (ALL). A test file that reads a repository path (TestCheckout.file, .root or .privateRoot, #filePath as a
  path, a path built from `file:`, repositoryRoot) and holds no READERS or FIXTURE_READERS class makes every change
  outside the test files ALL (scripts/tests checks the repository has none).

How it decides, file by file (the run is the union; one ALL makes it ALL):
- a DewCore source file, changed or new: the test files named after it (Foo.swift -> FooTests*.swift), the test
  files that name a top-level type, function or constant it declares (in BASE or HEAD) or a DewCore type it extends,
  one step out the same two for each DewCore file that uses what it declares (Bar.swift uses Foo: BarTests*, and the
  tests that name what Bar declares), for each test helper among those (no test class of its own, or a base class)
  the tests that name what it declares, the tests in its folder (Sources/DewCore/Search -> Tests/DewCoreTests/Search),
  and the source scans;
- a test file, changed or new: the classes it declares (not its file name), plus the test files that name what it
  declares;
- Sources/DewEngine: all of DewEngineTests (and the source scans for .swift);
- a file a test reads: its readers; the app, docs, E2E, the iOS app and scripts: nothing more;
- a changed Swift file under Sources/ or in a unit target whose code is the same in every version of the change (the
  base, each commit's in between, the head) once its comments (//, ///, /* */, nested) and whitespace are out: only
  its readers ("comments only: …"), whatever the rules above say, shared or not, since what compiles it is the same.
  String literals, #/regex/# literals and names in backticks count as code, multi-line and raw ones too, so a `//`
  inside one is no comment; a comment or whitespace that spans lines counts as a line break. Never a new, deleted or
  renamed file, and not one the lexer can't follow: a comment, literal or backtick name that doesn't close, or a `/`
  that may start a bare /regex/ (any `/` not followed by whitespace, `/=` included).

It runs everything (ALL) when it can't tell:
- the base (or head) can't be resolved, the diff or the class discovery fails, or --xcodebuild is asked for a HEAD
  the checkout doesn't have out;
- a file inside a unit target's sources (DewCore, DewShared, Tests/DewCoreTests, Tests/DewEngineTests) is deleted
  or renamed (what it declared is gone from HEAD, so nothing says who used it), or no test maps to it;
- test support: Fixtures*, *TestSupport*, Fake*, *Fixture* (other than a FooTests.swift), a test file with no test
  class, a base test class others subclass (ShellTestCase), a file that extends a type for other tests, any file in a
  test target that isn't code (Tests/DewCoreTests/*/Fixtures/…), and the Tests/Fixtures folders unit tests read;
- a test that reads repository files and isn't in READERS (for every change but a test file's);
- the build: lint, Makefile, project.yml, Config/, xcconfigs, test plans, the build scripts;
- a change to this script's code (or Private/scripts/unit_test_paths.py's) with any other file in the same change: the
  changed selector is what judges that file. A change to its rule tables alone (RULE_TABLES' rows, comments and
  docstrings: the code is otherwise the same, statement for statement) judges the other files by the new rows and the
  base's (below), so it never picks less than the base's rows would, and so does a change to its tests. Alone the
  selector runs no unit test ("the selector itself"): its Python tests in scripts/tests cover it;
- shared code: any DewCore file whose top-level names HUB_USERS or more other DewCore files use (judged file by file,
  whatever its folder), or that extends a type declared in one; SHARED_DEWCORE (Extras/, and the asset catalog,
  reached by names built at run time); Sources/DewShared, DewCore.swift, DewCore's top level; a DewCore resource no
  source names; a DewCore file Extras/ uses (the bridge DewExtras finds by name: one step out can't reach its
  callers' tests);
- a selected class no test declares (a reader renamed);
- any path no rule knows. When the base's rule tables differ from the head's, every file goes by both: by the side
  that knows it where only one does (a moved folder's old files are known to the base's alone), else the stricter
  (ALL if either says so, else both sides' classes);
- Private/ as a checkout of its own with no main to compare with, or no commit in common with it.
A Swift file with comments only (above) goes by its readers once the build files, the fixtures, a deletion and an
unlisted reader are ruled out: test support, shared code and no test mapping to it don't make it ALL.
Files outside the unit targets (Sources/DewApp, DewCLI, Helper, docs, E2E, scripts, the iOS app) select
only their readers, or nothing, whether changed, new or deleted: no unit test compiles them.

With no BASE, the change starts at the last head whose pick passed (unit-tests-passed.json in the checkout's git
folder; "The last head that passed", below), when HEAD descends from it and the PR's base is the one it passed on
(Private/'s side the same), else at the PR's base. Every recorded pass covers the whole change since its base, so the
pick from there covers what changed since. A flaky failure counts once a rerun on the same head passes: the pick for a
head an earlier run failed in part is what it still owes.

Selective is the default for `make test` wherever a base is known (--default-base); it never counts as unit-green.
The full run is `make test UNIT_ALL=1`: the run of every new main, and by hand before a merge when the change is
shared or risky.
"""

import ast
import glob
import importlib.util
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time

# DewCore folders a change anywhere in runs everything, for a reason the per-file rules in decide() can't see. Every
# other DewCore file goes by its own use: HUB_USERS other DewCore files naming what it declares makes it shared, and
# what it extends of a DewCore type counts as that type's own file (a member it adds to a system type, such as NSColor,
# counts for no hub). Folders that were here because most of DewCore builds on them now go file by file: a whole-folder
# ALL isn't the only net for a caller the per-file pick misses, since whoever runs the change adds the test classes of a
# caller they can see it missed (code reached by name, a new overload, something two steps out) and says why, and main
# runs the full suite after every merge. ALL stays for what the selector can't tell: code reached by a string (Extras/),
# test support, and real hubs. Measured 2026-12-12, per folder: files, how many other DewCore files use one (median /
# most), files at HUB_USERS or more, files that still run everything (hubs, extending a hub, no test maps to them, used
# by the bridge): Model 55, 4/99, 11 hubs, 31 ALL; Persistence 9, 7/16, 0, 4; Runtime 18, 3/52, 1, 9; Engine 33, 1/113,
# 1, 7; UseCases 4, 2.5/11, 0, 0; Services 41, 1/54, 3, 19; Shell 19, 3/11, 0, 0; DesignSystem 39, 3/22, 2, 14;
# Commands/Registry 14, 0.5/45, 3, 11 (the Commands+ files extend CommandEnvironment or Commands, both hubs);
# Commands/Settings 2, 7.5/11, 0, 0; Commands/Context 4, 9/43, 1, 1; CommandEnvironment.swift 46 users, a hub. The rest
# pick a median of 21 (Engine) to 162 (Commands/Registry) of the 538 test classes.
# Extras is the bridge to Private/'s side of DewCore: DewExtras.core finds its class by name, as a string, so no file
# that calls through DewExtras names it, and a file it uses is reached only through those callers (BRIDGE below).
BRIDGE = "Extras/"
# The asset catalog compiles into one file, and its images and colors are looked up by names built at run time
# (DewImage.logoName), so no source names the file that changed: the resource rule only matches its stems by accident
# (Contents.json, dew.pin.svg).
ASSET_CATALOG = "DesignSystem/Resources/DesignSystem.xcassets/"
SHARED_DEWCORE = (BRIDGE, ASSET_CATALOG)

# Any other DewCore file whose top-level names this many other DewCore files use is shared too (e.g. Palette,
# BrowserActions, DewAgentTurn, CommandContextTypes). One pass over DewCore's text, not a graph walk.
HUB_USERS = 20

# What changes the build or how the tests run.
BUILD_FILES = (
    "project.yml", "Makefile",
    "scripts/embed-cef.sh", "scripts/bootstrap-cef.sh", "scripts/dev-name.sh",
)
# The selector itself: no unit test runs it, its Python tests (scripts/tests) do, so alone it runs no unit test. With
# any other file in the same change, a change to the code of the files that judge (SELECTOR_CODE) runs everything: the
# changed selector is what judges that file. A change to their rule tables alone, or to the tests, doesn't (rules_only()).
SELECTOR_FILES = (
    "scripts/unit-tests-for-change.py", "scripts/tests/test_unit_tests_for_change.py",
    "Private/scripts/unit_test_paths.py",
)
SELECTOR_CODE = ("scripts/unit-tests-for-change.py", "Private/scripts/unit_test_paths.py")
# The rule tables: rows of paths and classes, here and in Private/scripts/unit_test_paths.py, that decide() matches a
# file against. A change that edits only their rows leaves the code that reads them as it was, so the selector trusts
# the new rows for the change's other files. Everything else in those files is code, this list included.
RULE_TABLES = (
    "READERS", "NOTHING_COMPILES", "NOTHING_COMPILES_FILES", "UNIT_TEST_FIXTURES", "FIXTURE_READERS",
    "BUILD_FILES", "BUILD_PREFIXES", "BUILD_SUFFIXES",
)
BUILD_PREFIXES = ("Config/", "Dew.xcodeproj/", "scripts/lint")
BUILD_SUFFIXES = (".xcconfig", ".xctestplan", ".xcscheme")

# Test support by name (Fixtures.swift, SyncTestSupport.swift, FakeDewTransport.swift, SigmaOSStoreFixture.swift, …).
# A FooTests.swift is a test file whatever its name says (a FooFixtureTests: no other test names it).
TEST_SUPPORT_NAME = re.compile(r"^(Fixtures.*|.*TestSupport.*|Fake.*|.*Fixture.*)\.swift$")

# Tests that read files outside the unit targets at run time: (path prefix, extension or None, the classes that read
# it). HELP_TESTS stands for every class in Tests/DewCoreTests/Help, read from the folder.
SOURCE_SCANS = ["UIAnchorCatalogTests", "DewPointerActionsTests", "SettingsSearchSourceTests"]
HELP_TESTS = "Tests/DewCoreTests/Help/"
READERS = [
    ("Sources/", ".swift", SOURCE_SCANS),
    ("Sources/DewApp/Resources/Help/", None, HELP_TESTS),
    # Show me's list for the server: the bundled guides' ids and titles, and the file it must match.
    ("Sources/DewApp/Resources/Help/", ".json", ["ReportShowTests"]),
    ("server/convex/lib/showTargets.json", None, ["ReportShowTests"]),
    ("scripts/mock-dew/showTargets.json", None, ["ReportShowTests"]),
    ("Sources/DewApp/Sidebar/Rows/Resources/SidebarEmojis.tsv", None, ["EmojiSearchTests"]),
    ("docs/analytics.md", None, ["AnalyticsClientTests"]),
    ("scripts/mock-dew/sync.mjs", None, ["LiveSyncEncryptedHistoryTests"]),
    # The error card's raccoon must be the game's own: the test runs the game's sprite code.
    ("Sources/DewApp/Resources/CatchTheRaccoon.html", None, ["ErrorPageContentTests"]),
]

# Fixtures unit tests read are test support: a change to one runs everything. That is every file in a test
# target that isn't test code, and these folders outside them.
UNIT_TEST_FIXTURES = ("Tests/Fixtures/autofill/", "Tests/Fixtures/agents/")
# The classes that read those fixtures (their own, next to them, or UNIT_TEST_FIXTURES), for the check below.
# Private/scripts/unit_test_paths.py adds its own.
FIXTURE_READERS = ["FieldDetectorTests", "BinaryCookiesTests", "CrashReportsTests"]

# A DewCoreTests file that reads a repository path at run time: TestCheckout.file, .root or .privateRoot (how tests
# find the checkout), or, as older code did, #filePath used as a path (not a `file:` default), a path built from a
# `file:` argument, or repositoryRoot. Each one must hold a class from READERS or FIXTURE_READERS (a
# file with no class: the test files that name what it declares); while one doesn't, every change outside the unit
# targets runs everything, since nobody knows what that test reads.
ASSERT_FILE_DEFAULT = re.compile(r"\bfile:\s*StaticString\s*=\s*#filePath")
READS_REPO = re.compile(
    r"\bTestCheckout\.(?:file|root|privateRoot)\b|#filePath|\brepositoryRoot\b|fileURLWithPath:\s*\"\\\(file\)\"")


def reads_repo(text):
    return bool(READS_REPO.search(ASSERT_FILE_DEFAULT.sub("", text)))

# No unit test compiles these; only READERS above read some of them. A change runs those readers, or nothing. A
# repository-level doc (a top-level *.md, such as the instructions for coding agents) needs no entry: any .md no reader
# reads runs nothing (decide()).
NOTHING_COMPILES = (
    "docs/", "artifacts/", "Tests/E2E/", "Tests/Fixtures/", "Tests/CatchTheRaccoon/", "scripts/",
    "Sources/DewApp/", "Sources/DewCLI/", "Sources/Helper/", ".github/",
)
NOTHING_COMPILES_FILES = ("README.md", "CONTRIBUTING.md", "LICENSE", "NOTICE", ".gitignore")


def private_paths(path=Path(__file__).resolve().parent.parent / "Private/scripts/unit_test_paths.py"):
    """The private repository's own paths (docs/public-repo.md): its READERS rows, the folders no unit test compiles and
    its FIXTURE_READERS, from Private/scripts/unit_test_paths.py. A checkout without it has none of those."""
    if not path.is_file():
        return [], (), []
    spec = importlib.util.spec_from_file_location("unit_test_paths", path)
    paths = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(paths)
    return list(paths.READERS), tuple(paths.NOTHING_COMPILES), list(getattr(paths, "FIXTURE_READERS", []))


_readers, _nothing, _fixture_readers = private_paths()
READERS += _readers
NOTHING_COMPILES += _nothing
FIXTURE_READERS += _fixture_readers


# The rule tables of one version of the selector: the head's are this script's own (above); the base's are read from
# its text (rule_tables()), to judge a file the change deletes.

class Rules:
    """RULE_TABLES' values, by name: this script's (head_rules()) or a version's read from its text."""

    def __init__(self, tables):
        self.__dict__.update(tables)


def head_rules():
    return Rules({name: globals()[name] for name in RULE_TABLES})


def _rows(node, names):
    """The value of a rule table's rows: literals in tuples and lists, and the names of constants made of them read
    before it (`names`). A ValueError for anything else (a call, a comprehension, an operator, a name that isn't
    such a constant: code)."""
    if isinstance(node, ast.Constant) and (node.value is None or isinstance(node.value, (str, int))):
        return node.value
    if isinstance(node, (ast.Tuple, ast.List)):
        items = [_rows(e, names) for e in node.elts]
        return tuple(items) if isinstance(node, ast.Tuple) else items
    if isinstance(node, ast.Name) and node.id in names:
        return names[node.id]
    raise ValueError(ast.dump(node))


def _constant(stmt):
    """The name a top-level `NAME = …` (upper case) assigns, or None."""
    if (isinstance(stmt, ast.Assign) and len(stmt.targets) == 1 and isinstance(stmt.targets[0], ast.Name)
            and stmt.targets[0].id.isupper()):
        return stmt.targets[0].id
    return None


def _row_constants(tree):
    """{name: value} of a module's top-level constants made of rows, in order (_rows()), or None when a rule table
    among them isn't rows."""
    names = {}
    for stmt in tree.body:
        name = _constant(stmt)
        if name is None:
            continue
        try:
            names[name] = _rows(stmt.value, names)
        except ValueError:
            if name in RULE_TABLES:
                return None
    return names


def rule_tables(script, private=""):
    """The Rules of one version of the selector, from its text and Private/scripts/unit_test_paths.py's (added as
    private_paths() adds them), or None when they can't be read: a file that doesn't parse, or a table that isn't rows."""
    found = []
    for text in (script, private):
        try:
            names = _row_constants(ast.parse(text))
        except SyntaxError:
            return None
        if names is None:
            return None
        found.append(names)
    tables, extra = found
    if any(name not in tables for name in RULE_TABLES):
        return None
    tables = {name: tables[name] for name in RULE_TABLES}
    tables["READERS"] = list(tables["READERS"]) + list(extra.get("READERS", []))
    tables["NOTHING_COMPILES"] = tuple(tables["NOTHING_COMPILES"]) + tuple(extra.get("NOTHING_COMPILES", ()))
    tables["FIXTURE_READERS"] = list(tables["FIXTURE_READERS"]) + list(extra.get("FIXTURE_READERS", []))
    return Rules(tables)


def rules_only(base, head):
    """Two versions of a file that judges (SELECTOR_CODE) differ only in RULE_TABLES' rows: the same statements, the
    same code, once each table's value is set aside (it must be rows, _rows()), and comments and docstrings, which
    aren't code. Anything else (a file that doesn't parse, a table built by code, a new or moved table) is a change to
    the code that judges."""
    def skeleton(text):
        try:
            tree = ast.parse(text)
        except SyntaxError:
            return None
        if _row_constants(tree) is None:
            return None
        for node in ast.walk(tree):
            body = getattr(node, "body", None)
            if (isinstance(node, (ast.Module, ast.ClassDef, ast.FunctionDef, ast.AsyncFunctionDef)) and body
                    and isinstance(body[0], ast.Expr) and isinstance(body[0].value, ast.Constant)
                    and isinstance(body[0].value.value, str)):
                body[0].value.value = ""
        for stmt in tree.body:
            if _constant(stmt) in RULE_TABLES:
                stmt.value = ast.Constant(None)
        return ast.dump(tree)
    a = skeleton(base)
    return a is not None and a == skeleton(head)

CORE_TESTS = "Tests/DewCoreTests/"
ENGINE_TESTS = "Tests/DewEngineTests/"

# Private/, when it is a checkout of its own (docs/public-repo.md): project.yml compiles its Sources/DewCore and
# Sources/DewShared into DewCore and its Tests/DewCoreTests into DewCoreTests, and its other folders mirror the public
# layout (Sources/DewApp, docs, scripts, Tests/Fixtures). Its files are named here with the Private/ prefix.
PRIVATE = "Private/"
CORE_SOURCE_ROOTS = ("Sources/DewCore/", PRIVATE + "Sources/DewCore/")
SHARED_SOURCE_ROOTS = ("Sources/DewShared/", PRIVATE + "Sources/DewShared/")
CORE_TEST_ROOTS = (CORE_TESTS, PRIVATE + CORE_TESTS)
HELP_TEST_FOLDERS = (HELP_TESTS, PRIVATE + HELP_TESTS)

# Swift top-level declarations (column 0) and test classes; ObjC test classes.
_ATTRS = r"(?:@\w+(?:\([^)\n]*\))?\s+)*"
_MODS = _ATTRS + r"(?:(?:public|internal|package|open|final|nonisolated|indirect|static)\s+)*"
DECL = re.compile(r"^" + _MODS + r"(?:class|struct|enum|protocol|actor|typealias|func|let|var)\s+([A-Za-z_]\w*)", re.M)
PRIVATE_DECL = re.compile(r"^" + _ATTRS + r"(?:private|fileprivate)\s", re.M)
EXTENSION = re.compile(r"^" + _ATTRS + r"((?:public |internal |private |fileprivate )?)extension\s+([A-Z]\w*)", re.M)
CLASS = re.compile(r"^" + _MODS + r"class\s+([A-Z]\w*)\s*:\s*([A-Z]\w*)", re.M)
OBJC_TEST_CLASS = re.compile(r"^@interface\s+(\w+)\s*:\s*XCTestCase\b", re.M)
WORD = re.compile(r"\b[A-Za-z_]\w*\b")


def git(*args, cwd=None):
    return subprocess.run(["git", *args], capture_output=True, text=True, check=True, cwd=cwd).stdout


class Tree:
    """The files of one side of the change: a commit, or the working tree (rev None). `root` is the checkout (None:
    the working directory's) and `prefix` what its paths are named with here (Private/ for the private checkout); a
    nested Tree (nest()) adds that checkout's files under its prefix."""

    def __init__(self, rev, root=None, prefix=""):
        self.rev, self.root, self.prefix = rev, root, prefix
        if rev is None:
            out = git("ls-files", "--cached", "--others", "--exclude-standard", cwd=root)
            paths = sorted(p for p in set(out.splitlines()) if os.path.isfile(os.path.join(root or "", p)))
        else:
            paths = git("ls-tree", "-r", "--name-only", rev, cwd=root).splitlines()
        self.paths = [prefix + p for p in paths]
        self.has = set(self.paths)
        self._text = {}
        self._nested = []

    def nest(self, tree):
        self._nested.append(tree)
        self.paths = sorted(self.paths + tree.paths)
        self.has |= tree.has
        return self

    def _owner(self, path):
        return next((t for t in self._nested if path.startswith(t.prefix)), self)

    def read_many(self, paths):
        for t in self._nested:
            t.read_many([p for p in paths if p.startswith(t.prefix)])
        todo = [p for p in paths if p in self.has and p not in self._text and self._owner(p) is self]
        if not todo:
            return
        if self.rev is None:
            for p in todo:
                with open(os.path.join(self.root or "", p[len(self.prefix):]), "rb") as f:
                    self._text[p] = f.read().decode("utf-8", "replace")
            return
        spec = "".join(f"{self.rev}:{p[len(self.prefix):]}\n" for p in todo).encode()
        raw = subprocess.run(["git", "cat-file", "--batch"], input=spec, capture_output=True, check=True,
                             cwd=self.root).stdout
        i = 0
        for p in todo:
            header_end = raw.index(b"\n", i)
            size = int(raw[i:header_end].split()[2])
            start = header_end + 1
            self._text[p] = raw[start:start + size].decode("utf-8", "replace")
            i = start + size + 1

    def text(self, path):
        if path not in self.has:
            return ""
        owner = self._owner(path)
        owner.read_many([path])
        return owner._text[path]


def name_status(*args, cwd=None):
    out = git("diff", "--name-status", "--no-renames", *args, cwd=cwd)
    return [(row.split("\t", 1)[0][0], row.split("\t", 1)[1]) for row in out.splitlines() if row]


def changed_files(base, head, with_worktree, cwd=None):
    """[(status, path)], status A, M or D. With the working tree: uncommitted edits and untracked files too."""
    rows = name_status(base, cwd=cwd) if with_worktree else name_status(base, head, cwd=cwd)
    if with_worktree:
        seen = {p for _, p in rows}
        rows += [("A", p) for p in git("ls-files", "--others", "--exclude-standard", cwd=cwd).splitlines()
                 if p and p not in seen]
    return rows


def committed_files(base, head, cwd=None):
    """Every path a commit in base..head touched: both names of a rename, a deleted file, a merge's own resolutions."""
    out = git("log", "--format=", "--name-only", "--no-renames", "--cc", f"{base}..{head}", "--", cwd=cwd)
    return {p for p in out.splitlines() if p}


class Repo:
    """The tests at HEAD and DewCore's sources, read once."""

    def __init__(self, base_tree, head_tree):
        self.base, self.head = base_tree, head_tree
        self.test_files = [p for p in head_tree.paths if p.startswith(CORE_TEST_ROOTS) and p.endswith(".swift")]
        self.engine_test_files = [p for p in head_tree.paths if p.startswith(ENGINE_TESTS) and p.endswith((".m", ".mm"))]
        self.core_sources = [p for p in head_tree.paths if is_dewcore_source(p) and p.endswith(".swift")]
        head_tree.read_many(self.test_files + self.engine_test_files + self.core_sources)
        self.test_words = {p: set(WORD.findall(head_tree.text(p))) for p in self.test_files}
        self._source_words = None
        self._core_declared = None
        self.comments_only = set()   # select() fills these three
        self.rules_only = set()   # the files of SELECTOR_CODE whose change is rule-table rows alone (rules_only())
        self.base_rules = None   # the base's rule tables (rule_tables()); None: the head's, or unreadable

        # Test classes: XCTestCase subclasses, directly or through another test class.
        parents, where = {}, {}
        for p in self.test_files:
            for name, parent in CLASS.findall(head_tree.text(p)):
                parents[name], where[name] = parent, p
        def is_test(name, depth=0):
            parent = parents.get(name)
            return parent == "XCTestCase" or (parent in parents and depth < 10 and is_test(parent, depth + 1))
        self.test_classes = {n for n in parents if is_test(n)}
        # Base classes others subclass (ShellTestCase): support, and not selected themselves when they hold no tests.
        self.base_classes = {parents[n] for n in self.test_classes if parents[n] in self.test_classes}
        self.classes_in = {}
        for name in self.test_classes:
            if name in self.base_classes and "func test" not in head_tree.text(where[name]):
                continue
            self.classes_in.setdefault(where[name], set()).add(name)
        self.base_class_files = {where[n] for n in self.base_classes}
        for p in self.test_files:   # `extension FooTests { func test… }` in another file
            for _, name in EXTENSION.findall(head_tree.text(p)):
                if name in self.test_classes and name not in self.base_classes:
                    self.classes_in.setdefault(p, set()).add(name)
        self.all_engine_tests = {f"DewEngineTests/{c}" for p in self.engine_test_files
                                 for c in OBJC_TEST_CLASS.findall(head_tree.text(p))}
        self.help_classes = self.classes_of_files(p for p in self.test_files if p.startswith(HELP_TEST_FOLDERS))
        # Test files that read a repository path no READERS entry accounts for.
        listed = {c for _, _, cs in READERS if cs != HELP_TESTS for c in cs} | set(FIXTURE_READERS)
        listed_files = {p for p, cs in self.classes_in.items() if cs & listed} | {
            p for p in self.test_files if p.startswith(HELP_TEST_FOLDERS)}
        readers = [p for p in self.test_files if reads_repo(head_tree.text(p))]
        # A helper with no class counts when a listed reader uses it.
        self.unlisted_readers = sorted(
            p for p in readers if p not in listed_files and not (
                p not in self.classes_in
                and self.test_files_naming(top_level_names(head_tree.text(p)), skip={p}) & listed_files))

    def source_words(self):
        if self._source_words is None:
            self._source_words = {p: set(WORD.findall(self.head.text(p))) for p in self.core_sources}
        return self._source_words

    def core_declared(self):
        if self._core_declared is None:
            self._core_declared = set()
            for p in self.core_sources:
                self._core_declared |= top_level_names(self.head.text(p))
        return self._core_declared

    def declaring_files(self, name):
        """The DewCore sources whose top-level declarations include `name`."""
        return [p for p in self.core_sources if name in top_level_names(self.head.text(p))]

    def classes_of_files(self, files):
        return {f"DewCoreTests/{c}" for p in files for c in self.classes_in.get(p, ())}

    def test_files_named_after(self, source):
        stem = os.path.splitext(os.path.basename(source))[0]
        return {p for p in self.test_files if os.path.basename(p).startswith(stem + "Tests")}

    def test_files_naming(self, names, skip=()):
        return {p for p, words in self.test_words.items() if p not in skip and names & words}

    def through_support(self, files):
        """`files` plus, for each one that is test support (no test class of its own, or a base class others
        subclass), the test files that name what it declares: one hop, so a test that reaches the change through a
        helper still runs (LiveSyncTestSupport's LiveMac builds a HistoryStore for LiveSyncReviewTests)."""
        out = set(files)
        for p in files:
            if p not in self.classes_in or p in self.base_class_files:
                out |= self.test_files_naming(top_level_names(self.head.text(p)), skip={p})
        return out


def in_unit_target(p):
    """Compiled by a unit test target (project.yml: DewCore's sources, DewCoreTests, DewEngineTests)."""
    return is_dewcore_source(p) or p.startswith((*CORE_TEST_ROOTS, ENGINE_TESTS))


def is_dewcore_source(p):
    return p.startswith((*CORE_SOURCE_ROOTS, *SHARED_SOURCE_ROOTS))


def core_path(p):
    """A DewCore source's path inside its tree's Sources/DewCore (Search/QueryRanker.swift), or None."""
    root = next((r for r in CORE_SOURCE_ROOTS if p.startswith(r)), None)
    return p[len(root):] if root else None


def own_path(p):
    """A path as its own checkout names it: Private/'s files by their path in Private/, whose layout mirrors public's
    (an app file under its Sources is a Sources/DewApp file to these rules, read by the same scans)."""
    return p[len(PRIVATE):] if p.startswith(PRIVATE) else p


def top_level_names(text):
    """Names a file declares at the top level that other files could use (private ones left out)."""
    names = set()
    for line in text.splitlines():
        m = DECL.match(line)
        if m and not PRIVATE_DECL.match(line):
            names.add(m.group(1))
    return names


# Comments only: a Swift file whose code is the same in every version of the change once its comments and whitespace
# are out compiles to the same thing, so only what reads its text can see the change (decide()).

class _Unsure(Exception):
    """swift_code() can't tell where a comment or a literal ends."""


def swift_code(text):
    """Swift source with its comments out, to compare two versions: a comment or a run of whitespace counts as one
    line break when it spans lines (\\n or \\r), as Swift reads it, else as one space; string literals, #/regex/#
    literals and names in backticks stay as they are written, so a `//` in one is text. None when it can't tell: a
    comment, literal or backtick name that doesn't close, or a `/` that may start a bare /regex/ (one not followed by
    whitespace, `/=` included, or a `\\/`): it doesn't follow those."""
    out = []
    try:
        _code(text, 0, out, interpolation=False)
    except _Unsure:
        return None
    return "".join(out).strip()


def _space(out, ws):
    if out and out[-1] in (" ", "\n"):
        out[-1] = "\n" if "\n" in (ws, out[-1]) else " "
    else:
        out.append(ws)


def _break(ws):
    """What a run of whitespace, or a comment, is to Swift: a line break (\\n, \\r) or a space."""
    return "\n" if "\n" in ws or "\r" in ws else " "


def _code(text, i, out, interpolation):
    """Code from i to the end, or to the `)` that closes a string interpolation: the index after it."""
    n, depth = len(text), 0
    while i < n:
        c = text[i]
        if c.isspace():
            j = i
            while j < n and text[j].isspace():
                j += 1
            _space(out, _break(text[i:j]))
            i = j
        elif text.startswith("//", i):
            ends = [j for j in (text.find("\n", i), text.find("\r", i)) if j >= 0]
            i = min(ends) if ends else n
            _space(out, " ")
        elif text.startswith("/*", i):
            start, nested, i = i, 1, i + 2   # block comments nest
            while nested:
                opens, closes = text.find("/*", i), text.find("*/", i)
                if closes < 0:
                    raise _Unsure
                if 0 <= opens < closes:
                    nested, i = nested + 1, opens + 2
                else:
                    nested, i = nested - 1, closes + 2
            _space(out, _break(text[start:i]))   # one that spans lines is a line break to Swift
        elif c == "/" and i + 1 < n and not text[i + 1].isspace():
            raise _Unsure   # maybe a bare /regex/, which it doesn't follow: a/b, a /= b (a//b, a/*b are comments above)
        elif c == "\\" and text.startswith("\\/", i):
            raise _Unsure
        elif c == "`":   # an identifier in backticks, which can hold // or /* (`opens http://a`)
            j = text.find("`", i + 1)
            if j < 0 or _break(text[i:j]) == "\n":
                raise _Unsure
            out.append(text[i:j + 1])
            i = j + 1
        elif c == '"' or c == "#":
            k = 0   # raw delimiters: #"…"#, ##"""…"""##, #/regex/#
            while text.startswith("#", i + k):
                k += 1
            after = text[i + k] if i + k < n else ""
            if after == '"':
                i = _string(text, i, k, out)
            elif after == "/" and k:
                end = text.find("/" + "#" * k, i + k + 1)
                if end < 0:
                    raise _Unsure
                out.append(text[i:end + 1 + k])
                i = end + 1 + k
            else:
                out.append(c)
                i += 1
        elif interpolation and c == ")" and not depth:
            return i + 1
        else:
            depth += (c == "(") - (c == ")")
            out.append(c)
            i += 1
    if interpolation:
        raise _Unsure
    return i


def _string(text, i, k, out):
    """The string literal at i (k raw delimiters, then its quotes), as written: the index after it."""
    start, i = i, i + k
    multiline = text.startswith('"""', i)
    i += 3 if multiline else 1
    close, escape = ('"""' if multiline else '"') + "#" * k, "\\" + "#" * k
    out.append(text[start:i])
    while True:
        if i >= len(text) or (text[i] in "\n\r" and not multiline):
            raise _Unsure
        if text.startswith(close, i):
            out.append(close)
            return i + len(close)
        if text.startswith(escape, i):
            j = i + len(escape)
            if text[j:j + 1] == "(":
                out.append(text[i:j + 1])
                i = _code(text, j + 1, out, interpolation=True)
                out.append(")")
            else:   # the escaped character: \", \\, \n …
                out.append(text[i:j + 1])
                i = j + 1
            continue
        out.append(text[i])
        i += 1


def comments_only(repo, path, ranges):
    """A changed Swift file the build compiles (under Sources/ or in a unit target) whose every version in the change
    has its base's code (swift_code): the head, and each commit's in between, so a code change made and then undone
    still counts. `ranges`: {path prefix: (checkout, base, head)}."""
    if not (path.endswith(".swift") and (in_unit_target(path) or own_path(path).startswith("Sources/"))):
        return False
    code = swift_code(repo.base.text(path))
    if code is None or swift_code(repo.head.text(path)) != code:
        return False
    prefix = max((p for p in ranges if path.startswith(p)), key=len)
    cwd, base, head = ranges[prefix]
    rel = path[len(prefix):]
    for sha in git("log", "--format=%H", "--full-history", f"{base}..{head}", "--", rel, cwd=cwd).split():
        blob = subprocess.run(["git", "cat-file", "blob", f"{sha}:{rel}"], capture_output=True, cwd=cwd)
        if blob.returncode or swift_code(blob.stdout.decode("utf-8", "replace")) != code:
            return False
    return True


def readers_of(repo, path, rules=None):
    out = set()
    for prefix, ext, classes in (rules or head_rules()).READERS:
        if (path == prefix or path.startswith(prefix)) and (ext is None or path.endswith(ext)):
            out |= repo.help_classes if classes == HELP_TESTS else {f"DewCoreTests/{c}" for c in classes}
    return out


def read_by(classes):
    names = {c.split("/")[-1] for c in classes}
    if names == set(SOURCE_SCANS):
        return "only the source scans read it"
    return "read at run time by " + ", ".join(sorted(names))


UNKNOWN_PATH = "no rule knows this path"


def decide(repo, status, path, seen=frozenset(), own=True, rules=None):
    """(ALL | SOME, classes, reason) for one changed file. `own`: for its own change (False: asked for another file's,
    which goes by what the file is, not by how it changed). `rules`: the rule tables it goes by (the head's: this
    script's own)."""
    rules = rules or head_rules()
    local = own_path(path)
    readers = readers_of(repo, local, rules)

    if repo.unlisted_readers and not path.startswith((*CORE_TEST_ROOTS, ENGINE_TESTS)):
        return "ALL", set(), ("a test reads repository files and isn't in READERS: "
                              + ", ".join(os.path.basename(p) for p in repo.unlisted_readers[:3]))

    if local.startswith(rules.UNIT_TEST_FIXTURES):
        return "ALL", set(), "test support (a fixture unit tests read)"

    if path in SELECTOR_FILES:
        if path in repo.rules_only:
            return "SOME", readers, ("the selector's rule tables: its Python tests cover them, and the change's other "
                                     "files go by the new rows")
        return "SOME", readers, "the selector itself: its Python tests cover it"

    if (path in rules.BUILD_FILES or local in rules.BUILD_FILES or local.startswith(rules.BUILD_PREFIXES)
            or path.endswith(rules.BUILD_SUFFIXES)):
        return "ALL", set(), "build or test setup"

    # A new file maps like a changed one (its declarations at HEAD); a deleted one can't: what it declared is gone.
    if in_unit_target(path) and status == "D":
        return "ALL", set(), "deleted or renamed inside a unit target"
    new = "new; " if status == "A" else ""

    # Comments and whitespace only: what compiles it is the same, so only what reads its text runs.
    if own and path in repo.comments_only:
        return "SOME", readers, "comments only: " + (", ".join(sorted(c.split("/")[-1] for c in readers)) or "NONE")

    if path.startswith(CORE_TEST_ROOTS):
        if not path.endswith(".swift"):
            return "ALL", set(), "test support (a fixture inside a unit target)"
        if TEST_SUPPORT_NAME.match(os.path.basename(path)) and not path.endswith("Tests.swift"):
            return "ALL", set(), "test support (by name)"
        if path in repo.base_class_files:
            return "ALL", set(), "test support (a base class other tests subclass)"
        own = repo.classes_of_files([path])
        if not own:
            return "ALL", set(), "test support (no test class of its own)"
        text = repo.head.text(path)
        shared_ext = [n for vis, n in EXTENSION.findall(text) if "private" not in vis and n not in repo.test_classes]
        if shared_ext:
            return "ALL", set(), f"test support (extends {', '.join(sorted(shared_ext))} for other tests)"
        names = top_level_names(text) | top_level_names(repo.base.text(path))
        users = repo.test_files_naming(names, skip={path})
        return "SOME", own | repo.classes_of_files(users) | readers, new + "its own classes" + (
            f" and {len(users)} test file(s) that name what it declares" if users else "")

    if path.startswith(ENGINE_TESTS):
        classes = {f"DewEngineTests/{c}" for c in OBJC_TEST_CLASS.findall(repo.head.text(path))}
        return ("SOME", classes, new + "its own classes") if classes else ("ALL", set(), "DewEngineTests support")

    if path.startswith("Sources/DewEngine/"):
        return "SOME", repo.all_engine_tests | readers, "DewEngineTests" + (" and the source scans" if readers else "")
    if path.startswith("Sources/DewSync/"):
        return "SOME", {"DewCoreTests/ConvexDoorbellTests", "DewCoreTests/LiveSyncConvexTests"} | readers, "DewSync tests and source scans"
    if path.startswith("Sources/DewUpdates/"):
        return "SOME", {"DewCoreTests/UpdatesTests"} | readers, "DewUpdates tests and source scans"

    if is_dewcore_source(path):
        if path.startswith(SHARED_SOURCE_ROOTS):
            return "ALL", set(), "shared: DewShared (compiled into DewCore and the dew tool)"
        rel = core_path(path)
        if "/" not in rel:
            return "ALL", set(), "shared: DewCore's top level"
        if rel.startswith(SHARED_DEWCORE):
            return "ALL", set(), f"shared: DewCore/{next(s for s in SHARED_DEWCORE if rel.startswith(s))}"
        folder = rel.split("/")[0]
        if not path.endswith(".swift"):
            # A resource: what the DewCore sources that name it run.
            stem = os.path.splitext(os.path.basename(path))[0]
            users = sorted(p for p in repo.core_sources if stem in repo.head.text(p))
            if not users:
                return "ALL", set(), "a DewCore resource no source names"
            out = set()
            for u in users:
                verdict, classes, why = decide(repo, "M", u, own=False)
                if verdict == "ALL":
                    return "ALL", set(), f"a resource of {u} ({why})"
                out |= classes
            return "SOME", out, f"a resource of {', '.join(users)}"
        names = top_level_names(repo.head.text(path)) | top_level_names(repo.base.text(path))
        users = {p for p, w in repo.source_words().items() if p != path and names & w}
        if len(users) >= HUB_USERS:
            return "ALL", set(), f"shared: what it declares is used by {len(users)} other DewCore files"
        # One step out can't reach past the bridge: its users call it through DewExtras without naming it.
        bridge = sorted(u for u in users if (core_path(u) or "").startswith(BRIDGE))
        if bridge:
            return "ALL", set(), f"used by {bridge[0]}, which DewCore reaches by name (DewExtras), not through tests"
        # What it extends counts for the tests (they reach the new members through the type), not for the hub count.
        extended = {n for _, n in EXTENSION.findall(repo.head.text(path)) if n in repo.core_declared()}
        named = repo.test_files_named_after(path)
        naming = repo.test_files_naming(names | extended)
        # A file that extends a type changes what the type's own file offers: it runs what that file runs
        # (FieldDetectorPatterns extends FieldDetector, whose source the passwords page script carries).
        through_type = set()
        for t in sorted(extended - names):
            for decl in repo.declaring_files(t):
                if decl == path or decl in seen:
                    continue
                verdict, cls, why = decide(repo, "M", decl, seen | {path}, own=False)
                if verdict == "ALL":
                    return "ALL", set(), f"extends {t}, declared in {decl} ({why})"
                through_type |= cls
        if not (named | naming | through_type):
            return "ALL", set(), "no test maps to it (none is named after it or names what it declares)"
        # One step out: the tests of the DewCore files that use it (LeftoverPages uses SiteMatching: LeftoverPagesTests;
        # PasswordsPageScript.source is FieldDetector.source + …, and PasswordsPageScriptDOMTests names
        # PasswordsPageScript).
        # Not further: a file used through two others reaches tests only through the hub rule above or the folder.
        via = set()
        for u in users:
            via |= repo.test_files_named_after(u) | repo.test_files_naming(top_level_names(repo.head.text(u)))
        in_folder = {p for p in repo.test_files if p.startswith(tuple(f"{t}{folder}/" for t in CORE_TEST_ROOTS))}
        # A test helper among them (no class of its own, or a base class) passes the change on to the tests using it.
        reached = repo.through_support(named | naming | via)
        classes = repo.classes_of_files(reached | in_folder) | readers | through_type
        return "SOME", classes, (f"{new}{len(named | naming)} test file(s) that map to it, {len(via - named - naming)} "
                                 f"more through the {len(users)} DewCore file(s) that use it, the {folder}/ tests, "
                                 "the source scans")

    if (local.startswith(rules.NOTHING_COMPILES) or local in rules.NOTHING_COMPILES_FILES
            or (local.endswith(".md") and not readers)):
        return "SOME", readers, read_by(readers) if readers else "no unit test compiles or reads it"

    return "ALL", set(), UNKNOWN_PATH


def decide_change(repo, status, path):
    """decide() for one changed file, by the head's rule tables and, where they differ, the base's: by the side that
    knows it where only one does (a folder the change moves is known by its old name to the base's alone, by its new
    one to the head's), else the stricter (ALL if either says so, else both sides' classes). So a change to the rows
    never picks less for its own files than the base's rows would, and a test that read a deleted file is the base's
    reader. Only the head's when the base's can't be read."""
    verdict, got, why = decide(repo, status, path)
    if repo.base_rules is None:
        return verdict, got, why
    b_verdict, b_got, b_why = decide(repo, status, path, rules=repo.base_rules)
    if b_why == UNKNOWN_PATH or (verdict == "ALL" and why != UNKNOWN_PATH):
        return verdict, got, why
    if why == UNKNOWN_PATH or b_verdict == "ALL" or not b_got <= got:
        return b_verdict, set() if b_verdict == "ALL" else got | b_got, b_why + " (by the base's rules)"
    return verdict, got, why


def with_reverts(changes, committed, base_tree, head_tree, prefix=""):
    """Changed and changed back in base..head: no net diff, but a commit touched it (a revert on a stale base). Paths
    come out with the trees' prefix."""
    listed = {p for _, p in changes}
    for p in sorted(committed - listed):
        changes.append(("M" if prefix + p in base_tree.has and prefix + p in head_tree.has
                        else "A" if prefix + p in head_tree.has else "D", p))
    return [(status, prefix + p) for status, p in changes]


def select(base, head=None, private_from=None):
    """(verdict, classes, per-file reasons, ALL reasons). SOME with no classes means nothing to run. private_from: where
    Private/'s side starts instead of its merge-base with its main (the Private/ head of the last pass)."""
    checkout = git("rev-parse", "HEAD").strip()
    with_worktree = head is None or head == checkout
    base_tree, head_tree = Tree(base), Tree(None) if with_worktree else Tree(head)
    changes = with_reverts(changed_files(base, head, with_worktree), committed_files(base, head or checkout),
                           base_tree, head_tree)
    ranges = {"": (None, base, head or checkout)}
    private = private_checkout()
    if isinstance(private, str):
        return "ALL", set(), [], [f"Private/ (its own checkout): {private}"]
    if private:
        # The build compiles Private/'s working tree, whatever public range is asked about: its changes are what it
        # has that its own main doesn't, committed or not, under the Private/ prefix.
        root, pbase = private
        pbase = private_from or pbase
        pbase_tree, phead_tree = Tree(pbase, root, PRIVATE), Tree(None, root, PRIVATE)
        base_tree.nest(pbase_tree)
        head_tree.nest(phead_tree)
        changes += with_reverts(changed_files(pbase, None, True, cwd=root), committed_files(pbase, "HEAD", cwd=root),
                                pbase_tree, phead_tree, PRIVATE)
        ranges[PRIVATE] = (root, pbase, "HEAD")
    repo = Repo(base_tree, head_tree)
    repo.comments_only = {p for status, p in changes if status == "M" and comments_only(repo, p, ranges)}
    known = {f"DewCoreTests/{c}" for c in repo.test_classes} | repo.all_engine_tests
    if not repo.test_classes or not repo.all_engine_tests:
        return "ALL", set(), [], ["class discovery found no test classes"]
    base_rules = rule_tables(repo.base.text(SELECTOR_CODE[0]), repo.base.text(SELECTOR_CODE[1]))
    repo.base_rules = base_rules if base_rules and vars(base_rules) != vars(head_rules()) else None
    repo.rules_only = {p for status, p in changes if status == "M" and p in SELECTOR_CODE
                       and rules_only(repo.base.text(p), repo.head.text(p))}
    reasons, classes, all_reasons = [], set(), []
    for status, path in changes:
        verdict, got, why = decide_change(repo, status, path)
        reasons.append((status, path, verdict, len(got), why))
        if verdict == "ALL":
            all_reasons.append(f"{path}: {why}")
        classes |= got
    judges = sorted(p for _, p in changes if p in SELECTOR_CODE and p not in repo.rules_only)
    others = [p for _, p in changes if p not in SELECTOR_FILES]
    if judges and others:
        all_reasons.append(f"{judges[0]}: the selector's code changed, and it judges this change's other files "
                           f"({others[0]})")
    unknown = sorted(classes - known)
    if unknown:
        all_reasons.append(f"no test declares {', '.join(unknown[:5])}")
    if all_reasons:
        return "ALL", set(), reasons, all_reasons
    return "SOME", classes, reasons, []


# After the run.

# Results that mean the test ran: XCTSkip (an opt-in test switched off) is "Skipped", and ran. "Not Run", "unknown" or
# no result means it never did, and a selected class with such a case did not fully run.
EXECUTED = {"passed", "failed", "skipped", "expected failure"}


def ran_classes(results):
    """{suite: [cases that ran, cases that didn't]} from `xcresulttool get test-results tests` JSON, per 'Bundle/Suite'
    and 'Suite'."""
    ran = {}
    def walk(node, bundle, suite):
        kind, name = node.get("nodeType", ""), node.get("name", "")
        if kind == "Unit test bundle":
            bundle = name.removesuffix(".xctest")
        elif kind == "Test Suite":
            suite = name.split(".")[-1]
        elif kind == "Test Case" and suite:
            executed = node.get("result", "").lower() in EXECUTED
            for key in (f"{bundle}/{suite}" if bundle else None, suite):
                if key:
                    ran.setdefault(key, [0, 0])[0 if executed else 1] += 1
            return
        for child in node.get("children", []):
            walk(child, bundle, suite)
    for node in results.get("testNodes", []):
        walk(node, None, None)
    return ran


def failed_tests(results):
    """'Suite/test' for every failed test case, for the green check (the FAIL lines, not the exit code)."""
    failed = []
    def walk(node, suite):
        kind, name = node.get("nodeType", ""), node.get("name", "")
        if kind == "Test Suite":
            suite = name.split(".")[-1]
        elif kind == "Test Case" and node.get("result", "").lower().startswith("fail"):
            failed.append(f"{suite}/{name}")
        for child in node.get("children", []):
            walk(child, suite)
    for node in results.get("testNodes", []):
        walk(node, None)
    return failed


def run_problems(results, flags):
    """What's wrong with a selective run: no tests at all, or selected classes it never ran. A class the run's own
    `-skip-testing:Bundle/Class` leaves out (CI's XCODEBUILD_FLAGS) isn't expected; a skipped test case
    (`Bundle/Class/test`) is simply absent from the results, so its class still counts as run."""
    ran = ran_classes(results)
    skipped = {f.split(":", 1)[1] for f in flags if f.startswith("-skip-testing:") and f.count("/") == 1}
    selected = [c for c in (f.split(":", 1)[1] for f in flags if f.startswith("-only-testing:")) if c not in skipped]
    problems = []
    if selected and not any(done for done, _ in ran.values()):
        problems.append("the run ran no test")
    def counts(c):
        return ran.get(c) or ran.get(c.split("/")[-1]) or [0, 0]
    for what, bad in (("missing from the run (no test of theirs ran)", [c for c in selected if not counts(c)[0]]),
                      ("only partly run (a test 'Not Run' or with no result)",
                       [c for c in selected if counts(c)[0] and counts(c)[1]])):
        if bad:
            problems.append(f"{len(bad)} selected class(es) {what}: {', '.join(bad[:10])}"
                            + (" …" if len(bad) > 10 else ""))
    return problems


def newest_bundle(derived):
    """The result bundle of the run that started at DERIVED/.unit-changed-start, or None."""
    mark = os.path.join(derived, ".unit-changed-start")
    bundles = [p for p in glob.glob(os.path.join(derived, "Logs", "Test", "*.xcresult"))
               if os.path.exists(mark) and os.path.getmtime(p) >= os.path.getmtime(mark)]
    return max(bundles, key=os.path.getmtime) if bundles else None


def bundle_results(bundle):
    """(results, None) from a result bundle's test list, or (None, why)."""
    out = subprocess.run(["xcrun", "xcresulttool", "get", "test-results", "tests", "--path", bundle, "--compact"],
                         capture_output=True, text=True)
    if out.returncode != 0:
        return None, f"could not read {bundle}: {out.stderr.strip()[:300]}"
    try:
        return json.loads(out.stdout), None
    except ValueError as error:
        return None, f"could not read {bundle}: {error}"


def check_run(derived, flags):
    newest = newest_bundle(derived)
    if not newest:
        print("unit-tests-for-change: the run left no result bundle: no test ran", file=sys.stderr)
        return 1
    results, why = bundle_results(newest)
    if results is None:
        print(f"unit-tests-for-change: {why}", file=sys.stderr)
        return 1
    for name in failed_tests(results):
        print(f"FAIL {name}")
    problems = run_problems(results, flags)
    for p in problems:
        print(f"unit-tests-for-change: {p}", file=sys.stderr)
    if not problems:
        print(f"unit-tests-for-change: every selected class ran ({sum(1 for f in flags if f.startswith('-only'))})")
    return 1 if problems else 0


# The default base for a plain `make test`.

# A remote's address on another machine (https://host/…, ssh://…, git@host:path), not a folder on this one.
NETWORK_REMOTE = re.compile(r"^(?!file:)(?:[A-Za-z][A-Za-z0-9+.-]*://|[^/:]+:)")


def default_base():
    """("BASE", sha, why) or ("ALL", None, why): what a plain `make test` runs against.

    The base is the merge-base of HEAD with origin/main, or with main when the checkout has no origin. A checkout whose
    origin is a folder (a clone of a local checkout, or a copy of a bare base.git) can't tell how old its main is, so it
    runs everything unless UNIT_BASE is given. HEAD on main (the merge-base is HEAD itself) runs everything: an empty
    change must never run nothing, and main gets the full suite. So does a checkout with the main (or master) branch out,
    even one ahead of origin/main: its commits are main's. HEAD on main with Private/, as a checkout of its own, having a
    change of its own is the exception (private_only): then the base is HEAD, and the change is Private/'s."""
    try:
        head = git("rev-parse", "--verify", "HEAD^{commit}").strip()
    except (subprocess.CalledProcessError, OSError):
        return "ALL", None, "no commit checked out"
    try:
        origin = git("config", "--get", "remote.origin.url").strip()
    except subprocess.CalledProcessError:
        origin = None
    if origin is not None and not NETWORK_REMOTE.match(origin):
        return "ALL", None, (f"origin is {origin}, a copy whose main can be old; "
                             "pass UNIT_BASE=<merge-base with main> for a selective run")
    refs = ["origin/main", "main"] if origin is not None else ["main"]
    for ref in refs:
        try:
            tip = git("rev-parse", "--verify", "--quiet", ref + "^{commit}").strip()
        except subprocess.CalledProcessError:
            continue
        try:
            base = git("merge-base", head, tip).strip()
        except subprocess.CalledProcessError:
            return "ALL", None, f"HEAD and {ref} share no commit"
        if base == head:
            return private_only(head, ref)
        try:
            branch = git("symbolic-ref", "--quiet", "--short", "HEAD").strip()
        except subprocess.CalledProcessError:
            branch = None   # detached
        if branch in ("main", "master"):
            return "ALL", None, f"the checkout has {branch} out, {head[:9]}, ahead of {ref}: its commits are main's"
        return "BASE", base, f"the merge-base of HEAD and {ref}"
    return "ALL", None, f"no {' or '.join(refs)} in this checkout"


def private_only(head, ref):
    """default_base's answer for a public HEAD on main: ("BASE", HEAD, why) when Private/ is a checkout of its own with
    a change of its own (commits since its merge-base with its main, or uncommitted or untracked files), so public is
    diffed at HEAD and Private/ from its own base (select); else ("ALL", None, why), as for any HEAD on main. Private/'s
    main (or master) branch out with commits of its own runs everything too: they are its main's, as public's would be."""
    on = f"HEAD {head[:9]} is on {ref}"
    private = private_checkout()
    if not isinstance(private, tuple):
        return "ALL", None, f"{on}, no change to select for"
    root, pbase = private
    phead = git("rev-parse", "HEAD", cwd=root).strip()
    if phead == pbase and clean(root):
        return "ALL", None, f"{on}, no change to select for"
    try:
        branch = git("symbolic-ref", "--quiet", "--short", "HEAD", cwd=root).strip()
    except subprocess.CalledProcessError:
        branch = None   # detached
    if phead != pbase and branch in ("main", "master"):
        return "ALL", None, (f"{on}, and Private/ has {branch} out, {phead[:9]}, ahead of its main: its commits are "
                             "main's")
    return "BASE", head, f"{on}; Private/ has a change of its own since {pbase[:9]}, its merge-base with its main"

def private_checkout():
    """Private/ when it is a checkout of its own (Private/.git): (its root, its base), the base being the merge-base of
    its HEAD with its origin/main (main without one). None when Private/ isn't there or is this repository's own folder
    (its changes are in this diff). A str when it has no base: why. It reads the checkout being tested (the working
    directory's), not this script's."""
    root = Path(git("rev-parse", "--show-toplevel").strip()) / "Private"
    if not (root / ".git").exists():
        return None

    def pgit(*args):
        return subprocess.run(["git", "-C", str(root), *args], capture_output=True, text=True).stdout.strip()

    tip = pgit("rev-parse", "--verify", "--quiet", "origin/main") or pgit("rev-parse", "--verify", "--quiet", "main")
    if not tip:
        return "no main to compare with"
    base = pgit("merge-base", "HEAD", tip)
    return (str(root), base) if base else "no commit in common with its main"


# The last head that passed: a pick with no base starts there instead of at the PR's base.
#
# Two files in the checkout's own git folder (a worktree's is its own, so the record goes with it):
# - unit-tests-picks.json: what each pick with no base chose, per head (public HEAD and Private/'s), when both halves
#   were clean: where it started, the PR's base, the classes (or ALL), and the classes still owed (below).
# - unit-tests-passed.json: the last head whose pick passed, with its base.
# A pick starts from the last pass when that head is in HEAD's history (Private/'s in its HEAD's) and the PR's base is
# the same; otherwise from the base, as with no record, and its first line says why. Every recorded pass covers the
# whole change since its base: only a pick from the base, or from an earlier pass on the same base, or a full run of
# the clean head is recorded. An explicit BASE (or UNIT_BASE) reads and writes none of it; UNIT_ALL picks without it,
# and its run of a clean head is credited like any other.
#
# --record-run, after a run of a pick: the classes it ran in full and passed (every test of theirs run, none failed)
# come off what that head still owes, and the head is recorded as passed when nothing is left. A run that didn't run
# every class it selected credits nothing. So a flaky failure counts once a rerun on the same head passes its
# classes: the next pick for that head is the classes it still owes.

RECORD_VERSION = 1
PICKS_FILE = "unit-tests-picks.json"
PASSED_FILE = "unit-tests-passed.json"
PICKS_KEPT = 20


def state_path(name):
    return Path(git("rev-parse", "--absolute-git-dir").strip()) / name


def read_record(name):
    try:
        with open(state_path(name)) as f:
            data = json.load(f)
    except (OSError, ValueError, subprocess.CalledProcessError):
        return None
    return data if isinstance(data, dict) and data.get("version") == RECORD_VERSION else None


def write_record(name, data):
    path = state_path(name)
    tmp = path.with_name(f".{name}.{os.getpid()}")
    tmp.write_text(json.dumps({**data, "version": RECORD_VERSION}, indent=1, sort_keys=True) + "\n")
    os.replace(tmp, path)


def is_ancestor(a, b, cwd=None):
    return subprocess.run(["git", "merge-base", "--is-ancestor", a, b], capture_output=True, cwd=cwd).returncode == 0


def clean(cwd=None):
    """Nothing the pick would count beyond the commit: no staged, unstaged or untracked (not ignored) file."""
    return not git("status", "--porcelain", "--untracked-files=normal", cwd=cwd).strip()


def tested_heads():
    """((public HEAD, Private/'s HEAD or None), None) when both halves are clean, else (None, why)."""
    try:
        if not clean():
            return None, "uncommitted edits"
        private = private_checkout()
        if isinstance(private, str):
            return None, f"Private/ (its own checkout): {private}"
        phead = None
        if private:
            if not clean(private[0]):
                return None, "uncommitted edits in Private/"
            phead = git("rev-parse", "HEAD", cwd=private[0]).strip()
        return (git("rev-parse", "HEAD").strip(), phead), None
    except (subprocess.CalledProcessError, OSError) as error:
        return None, f"git failed ({error})"


def heads_key(heads):
    return f"{heads[0]} {heads[1] or '-'}"


def short_classes(classes, most=4):
    names = [c.split("/")[-1] for c in sorted(classes)]
    return ", ".join(names[:most]) + (f" +{len(names) - most} more" if len(names) > most else "")


def describe_pass(record):
    what = f"{record.get('run') or 'a run'}, {record.get('time') or '?'}"
    if record.get("reruns"):
        what += f", after a rerun of {short_classes(record['reruns'])}"
    return what


def pass_unusable(record, base, pbase, private):
    """Why the last pass can't be where this pick starts, or None."""
    head = record.get("head") or ""
    if record.get("base") != base:
        return (f"{head[:9]} passed on base {(record.get('base') or '?')[:9]}, not this one "
                "(a rebase, or main merged in)")
    if not is_ancestor(head, "HEAD"):
        return f"{head[:9]} passed, but HEAD doesn't descend from it (a rebase, amend or reset)"
    phead = record.get("private_head")
    if phead and not private:
        return f"{head[:9]} passed with Private/ as a checkout of its own, and there is none now"
    if private and not phead:
        return f"{head[:9]} passed without Private/ as a checkout of its own"
    if private:
        if record.get("private_base") != pbase:
            return f"Private/ {phead[:9]} passed on its base {(record.get('private_base') or '?')[:9]}, not this one"
        if not is_ancestor(phead, "HEAD", cwd=private[0]):
            return f"Private/ doesn't descend from {phead[:9]}, which passed (a rebase, amend or reset)"
    return None


def auto_start():
    """Where a pick with no base starts: ("ALL", None, why) when it runs everything, else ("BASE", start, line). start:
    from / private_from (the range's start), base / private_base (the PR's), passed (the record it starts from)."""
    verdict, base, why = default_base()
    if verdict == "ALL":
        return "ALL", None, f"full run ({why})"
    private = private_checkout()
    pbase = private[1] if isinstance(private, tuple) else None
    start = {"from": base, "private_from": pbase, "base": base, "private_base": pbase, "passed": None}
    line = f"from the PR's base {base[:9]} ({why})"
    record = read_record(PASSED_FILE)
    if record:
        unusable = pass_unusable(record, base, pbase, private if isinstance(private, tuple) else None)
        if unusable:
            line += f"; not from the last pass: {unusable}"
        else:
            start.update({"from": record["head"], "private_from": record.get("private_head"), "passed": record})
            line = f"from the last head that passed, {record['head'][:9]} ({describe_pass(record)}), on base {base[:9]}"
    return "BASE", start, line


def remember_pick(heads, start, classes):
    """Writes the pick for these heads; returns the classes it still owes (what to run). The same pick for the same
    heads keeps what earlier runs of it credited."""
    picks = read_record(PICKS_FILE) or {}
    entries = picks.get("picks") if isinstance(picks.get("picks"), dict) else {}
    key = heads_key(heads)
    chosen = "ALL" if classes == "ALL" else sorted(classes)
    entry = entries.get(key)
    same = (entry and entry.get("classes") == chosen and entry.get("from") == start["from"]
            and entry.get("private_from") == start["private_from"] and entry.get("base") == start["base"]
            and entry.get("private_base") == start["private_base"])
    if not same:
        entry = {k: start[k] for k in ("from", "private_from", "base", "private_base")}
        entry.update({"classes": chosen, "owed": chosen, "runs": [], "reruns": []})
    entries.pop(key, None)
    entries[key] = entry   # the newest last
    for old in list(entries)[:-PICKS_KEPT]:
        del entries[old]
    write_record(PICKS_FILE, {"picks": entries})
    return entry["owed"]


def class_results(results):
    """{'Bundle/Class': [cases run, cases not run, cases failed]} from `xcresulttool get test-results tests` JSON."""
    out = {}
    def walk(node, bundle, suite):
        kind, name = node.get("nodeType", ""), node.get("name", "")
        if kind == "Unit test bundle":
            bundle = name.removesuffix(".xctest")
        elif kind == "Test Suite":
            suite = name.split(".")[-1]
        elif kind == "Test Case" and suite and bundle:
            result = node.get("result", "").lower()
            row = out.setdefault(f"{bundle}/{suite}", [0, 0, 0])
            row[0 if result in EXECUTED else 1] += 1
            if result.startswith("fail"):
                row[2] += 1
            return
        for child in node.get("children", []):
            walk(child, bundle, suite)
    for node in results.get("testNodes", []):
        walk(node, None, None)
    return out


def suite_classes(heads):
    """Every class a full run of these heads should report ('Bundle/Class'), or None when they can't be listed."""
    try:
        tree = Tree(heads[0])
        if heads[1]:
            private = private_checkout()
            if not isinstance(private, tuple):
                return None
            tree.nest(Tree(heads[1], private[0], PRIVATE))
        repo = Repo(tree, tree)
    except (subprocess.CalledProcessError, OSError, ValueError):
        return None
    core = {f"DewCoreTests/{c}" for names in repo.classes_in.values() for c in names}
    return core | repo.all_engine_tests if core and repo.all_engine_tests else None


# xcodebuild options that narrow what a run tests. Only `-only-testing:ID` and `-skip-testing:ID` are read; any other
# form (`-only-testing ID` as two words, `@file`, a test plan or configuration, an xctestrun file) credits nothing.
NARROWING = ("-only-testing", "-skip-testing", "-only-test-configuration", "-skip-test-configuration", "-testPlan",
             "-xctestrun")


def unreadable_filter(flags):
    """The first flag that narrows the run in a form credit() can't read, or None."""
    for f in flags:
        if f.startswith(NARROWING):
            option, colon, value = f.partition(":")
            if option not in ("-only-testing", "-skip-testing") or not colon or not value or value.startswith("@"):
                return f
    return None


def credit(results, rc, flags):
    """(classes the run ran in full and passed, classes with a failure, full run, None) or (…, why nothing counts)."""
    unreadable = unreadable_filter(flags)
    if unreadable:
        return set(), set(), False, f"its test filter {unreadable} isn't one this reads (use -only-testing:ID)"
    full = not any(f.startswith("-only-testing:") for f in flags)
    skipped = [f.split(":", 1)[1] for f in flags if f.startswith("-skip-testing:")]
    if results is None:
        return set(), set(), full, "no test results"
    rows = class_results(results)
    problems = run_problems(results, flags)
    if full and not any(r[0] for r in rows.values()):
        problems.append("the run ran no test")
    if full and any(r[1] for r in rows.values()):
        problems.append("tests 'Not Run' in " + short_classes([c for c, r in rows.items() if r[1]]))
    if problems:
        return set(), set(), full, problems[0]
    failed = {c for c, r in rows.items() if r[2]}
    if rc and not failed:
        return set(), set(), full, f"the run failed (exit {rc}) with no failed test"
    passed = {c for c, r in rows.items() if r[0] and not r[1] and not r[2]
              and not any(s == c or s.startswith(c + "/") for s in skipped)}
    return passed, failed, full and not skipped, None


def record_run(heads, rc, results, flags, label, local=False):
    """After a run of the pick for these heads: credit it, and record the head as passed when nothing is owed. local: the
    run tested this checkout's files (make test), so they must still be these heads, unedited, when it ends."""
    head, phead = heads

    def say(text):
        print(f"unit tests: {text}")
        return 0

    picks = read_record(PICKS_FILE) or {}
    entries = picks.get("picks") if isinstance(picks.get("picks"), dict) else {}
    key = heads_key(heads)
    entry = entries.get(key)
    passed, failed, full, why = credit(results, rc, flags)
    if local and entry is not None and tested_heads()[0] != heads:
        return say(f"{head[:9]} not credited ({label}): the checkout changed during the run (an edit, a commit or a "
                   "checkout), so it may not have tested this commit")
    if entry is None:
        if not full:
            return say(f"{head[:9]} not remembered: "
                       + (why or "no pick with no base was made for it (an explicit base, or edits)"))
        now, _ = tested_heads()
        if now != heads:
            return say(f"{head[:9]} not remembered: the checkout moved on since the run (a full run with no pick)")
        verdict, base, bwhy = default_base()
        if verdict == "ALL":
            return say(f"{head[:9]} not remembered: {bwhy}")
        private = private_checkout()
        pbase = private[1] if isinstance(private, tuple) else None
        entry = {"from": base, "private_from": pbase, "base": base, "private_base": pbase,
                 "classes": "ALL", "owed": "ALL", "runs": [], "reruns": []}
    if entry["owed"] == []:
        return say(f"{head[:9]} passed already")
    if why:
        return say(f"{head[:9]} not credited ({label}): {why}; it still owes "
                   + ("every test" if entry["owed"] == "ALL" else short_classes(entry["owed"])))
    before = entry["owed"]
    if before == "ALL" and full and failed:
        # The whole suite owed and a full run failed: it still owes every class but the ones it passed, as a bundle
        # that crashed or never loaded reports no class at all. Everything, when the classes can't be listed.
        every = suite_classes(heads)
        entry["owed"], done = (sorted((every - passed) | failed) if every else "ALL"), set()
    elif before == "ALL":
        # A full run that passed settles it; a selective one can't.
        entry["owed"], done = ([] if full else "ALL"), set()
    elif full and not failed:
        # A full run that passed with nothing wrong settles any owed list, classes it doesn't report included.
        entry["owed"], done = [], set(before)
    else:
        entry["owed"] = sorted(set(before) - passed)
        done = set(before) - set(entry["owed"])
    if entry["runs"] and done:
        entry["reruns"] = sorted(set(entry["reruns"]) | done)
    entry["runs"] = entry["runs"] + [label]
    entries.pop(key, None)
    entries[key] = entry
    write_record(PICKS_FILE, {"picks": entries})
    if entry["owed"]:
        owed = "every test (a full run of it counts)" if entry["owed"] == "ALL" else short_classes(entry["owed"])
        return say(f"{head[:9]} not passed yet ({label}): it still owes {owed}; the next pick on this head is what it "
                   "owes, and a run of it that passes completes it")
    record = {"head": head, "private_head": phead, "base": entry["base"], "private_base": entry["private_base"],
              "from": entry["from"], "private_from": entry["private_from"], "classes": entry["classes"],
              "reruns": entry["reruns"], "run": label, "time": time.strftime("%m-%d %H:%M")}
    last = read_record(PASSED_FILE)
    if (last and last.get("head") != head and last.get("base") == record["base"]
            and last.get("private_base") == record["private_base"] and is_ancestor(head, last["head"])):
        return say(f"{head[:9]} passed; the record stays at {last['head'][:9]}, a newer head that passed")
    write_record(PASSED_FILE, record)
    return say(f"remembered {head[:9]} as passed ({describe_pass(record)}): the next pick starts there")


def record_run_main(argv):
    """--record-run --tested HEAD[,PRIVATE_HEAD] --exit RC (--results FILE | --derived DIR) [--label TEXT] FLAGS…"""
    opts, flags, i = {}, [], 0
    while i < len(argv):
        if argv[i] in ("--tested", "--exit", "--results", "--derived", "--label") and i + 1 < len(argv):
            opts[argv[i]] = argv[i + 1]
            i += 2
        else:
            flags.append(argv[i])
            i += 1
    if "--tested" not in opts or "--exit" not in opts or ("--results" in opts) == ("--derived" in opts):
        print("usage: unit-tests-for-change.py --record-run --tested HEAD[,PRIVATE_HEAD] --exit RC "
              "(--results FILE | --derived DIR) [--label TEXT] FLAGS…", file=sys.stderr)
        return 2
    head, _, phead = opts["--tested"].partition(",")
    results = None
    if "--results" in opts:
        try:
            with open(opts["--results"]) as f:
                results = json.load(f)
        except (OSError, ValueError):
            results = None
    else:
        bundle = newest_bundle(opts["--derived"])
        results = bundle_results(bundle)[0] if bundle else None
    try:
        return record_run((head, phead or None), int(opts["--exit"]), results, flags, opts.get("--label", "a run"),
                          local="--derived" in opts)
    except (subprocess.CalledProcessError, OSError, ValueError) as error:
        print(f"unit tests: {head[:9]} not remembered: {error}")
        return 0


USAGE = ("usage: unit-tests-for-change.py [--xcodebuild] [BASE [HEAD]]\n"
         "       unit-tests-for-change.py --default-base | --tested-heads\n"
         "       unit-tests-for-change.py --check-run DERIVED_DATA FLAGS…\n"
         "       unit-tests-for-change.py --record-run --tested HEAD[,PRIVATE_HEAD] --exit RC "
         "(--results FILE | --derived DIR) [--label TEXT] FLAGS…")


def main(argv):
    if argv[:1] == ["--check-run"] and len(argv) >= 2:
        return check_run(argv[1], argv[2:])
    if argv[:1] == ["--record-run"]:
        return record_run_main(argv[1:])
    if argv == ["--tested-heads"]:
        heads, why = tested_heads()
        if heads is None:
            print(f"unit tests: {why}: a pass of this checkout won't be remembered", file=sys.stderr)
            return 3
        print(heads[0] + (f",{heads[1]}" if heads[1] else ""))
        return 0
    if argv == ["--default-base"]:
        verdict, base, why = default_base()
        if verdict == "BASE":
            print(f"unit tests: selective, base {base[:9]} ({why}); UNIT_ALL=1 runs everything", file=sys.stderr)
            print(base)
        else:
            print(f"unit tests: full run ({why})", file=sys.stderr)
            print("ALL")
        return 0
    flags = [a for a in argv if a.startswith("--")]
    args = [a for a in argv if not a.startswith("--")]
    if len(args) > 2 or set(flags) - {"--xcodebuild"}:
        print(USAGE, file=sys.stderr)
        return 2
    machine = "--xcodebuild" in flags
    out = sys.stderr if machine else sys.stdout

    def everything(why):
        print(f"ALL: {why}", file=out)
        if machine:
            print("ALL")
        return 0

    start = heads = None
    if not args:
        # No base: from the last head that passed, or the PR's base (the record, above).
        try:
            verdict, start, line = auto_start()
            heads, unheld = tested_heads() if verdict == "BASE" else (None, None)
        except (subprocess.CalledProcessError, OSError) as error:
            return everything(f"the base choice failed ({error})")
        if verdict == "ALL":
            print(f"unit tests: {line}", file=out)
            return everything(line.removeprefix("full run (").removesuffix(")"))
        if not heads:
            line += f"; {unheld}: a pass of this pick won't be remembered"
        print(f"unit tests: selective, {line}; UNIT_ALL=1 runs everything", file=out)
        base, head = start["from"], None
    else:
        try:
            base = git("rev-parse", "--verify", "--quiet", args[0] + "^{commit}").strip()
            head = git("rev-parse", "--verify", "--quiet", args[1] + "^{commit}").strip() if len(args) == 2 else None
        except subprocess.CalledProcessError:
            return everything(f"can't resolve {' '.join(args)} in this checkout")
        if machine and head and head != git("rev-parse", "HEAD").strip():
            return everything(f"the checkout has {git('rev-parse', '--short=9', 'HEAD').strip()} out, not {head[:9]}: "
                              "the build would not be the change")
    try:
        verdict, classes, reasons, all_reasons = select(base, head, start and start["private_from"])
    except (subprocess.CalledProcessError, OSError, ValueError) as error:
        return everything(f"the diff or the class discovery failed ({error})")
    private = private_checkout()
    pfrom = (start and start["private_from"]) or (private[1] if isinstance(private, tuple) else None)
    also = f" and Private/ {pfrom[:9]}..its working tree" if isinstance(private, tuple) else ""
    span = f"{base[:9]}..{head[:9] if head else 'the working tree'}{also}"
    print(f"unit tests for {span}: {len(reasons)} changed file(s)", file=out)
    for status, path, v, n, why in reasons:
        print(f"  {status} {path}: {'ALL' if v == 'ALL' else n}: {why}", file=out)
    if heads:
        try:
            owed = remember_pick(heads, start, "ALL" if verdict == "ALL" else classes)
        except (subprocess.CalledProcessError, OSError) as error:
            print(f"unit tests: couldn't write the pick ({error}): a pass of it won't be remembered", file=out)
            owed = "ALL" if verdict == "ALL" else sorted(classes)
        whole = "ALL" if verdict == "ALL" else sorted(classes)
        if owed != whole and whole:
            print(f"unit tests: an earlier run on {heads[0][:9]} passed the rest of this pick; it still owes "
                  f"{len(owed)} class(es), and runs only those", file=out)
            if not owed:
                print("NONE: this head passed already", file=out)
                if machine:
                    print("NONE")
                return 0
            verdict, classes, all_reasons = "SOME", set(owed), []
    if verdict == "ALL":
        return everything("; ".join(all_reasons[:5]) + (f"; +{len(all_reasons) - 5} more" if len(all_reasons) > 5 else ""))
    if not classes:
        if not reasons and start and start["passed"]:
            print(f"NONE: nothing changed since {start['from'][:9]} passed", file=out)
        else:
            print("NONE: no unit tests apply (no unit test compiles or reads these files)", file=out)
        if machine:
            print("NONE")
        return 0
    print(f"{len(classes)} test class(es):", file=out)
    for c in sorted(classes):
        print(f"  -only-testing:{c}", file=out)
    if machine:
        print(" ".join(f"-only-testing:{c}" for c in sorted(classes)))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
