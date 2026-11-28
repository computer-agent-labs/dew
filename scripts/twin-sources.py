#!/usr/bin/env python3
"""The AppKit twin's source lists.

The twin (twin.yml → DewTwin.xcodeproj) builds today's DewCore and Dew targets from today's files, minus every file that
imports SwiftUI (or Swift Charts, which is SwiftUI), plus its own Sources/DewTwinCore and Sources/DewTwin. This script:

  (default)   writes twin.yml: today's project.yml included, with only the sources of DewCore and Dew replaced and
              the twin's identity (Config/Twin.xcconfig) and project name set.
  --check     fails (exit 1) when twin.yml is stale or a twin file imports SwiftUI; prints the open types' count.
  --strict    --check, and also fails while a type that only an excluded file declares is still named by a file the
              twin compiles and the twin declares no type of that name ("open" types: the twin can't link with any).
  --report    prints the open types and the files that name them.
  --ledger    prints the ledger's state (Config/twin-main-ledger.txt) and every line it lacks, ready to fill in.
  --publishable  fails unless a twin-against-today's-app number may be published (no "pending", no "twin-ahead";
              no "main-ahead").
  --merges    (on by default with --check; --no-merges skips it) the merge guard: every merge in <ledger main:>..HEAD
              against git's own recomputed merge; each difference needs a "merge-note:" line (MergeGuard below).
              It also fails when a merge's ledger lacks a "main-ahead: <PR> ..." line one of its parents' ledgers had,
              unless that PR's line is back in today's ledger (the same head or a newer one holding it), it landed
              in the ledger's "main:" (its head is in it, or every commit of it is there by patch: a rebased landing),
              a "main-ahead-reverted:" line names it, or the ledger says it went on purpose: "main-ahead-dropped:
              <PR> <head sha> in <merge sha>  # why". A PR's own commits taken without a merge (`git cherry-pick -x`,
              when its head holds drafts that must not come in) have "main-ahead: <PR> <head sha> picked in
              <sha>,<sha>,..." instead: each pick is a twin commit that says which commit of that head it was picked from,
              and the picks' sources are the head's own newest commits, in order, none left out (its first-parent line,
              merges skipped). A head this clone lacks is a problem, except on a local --no-merges build (a note;
              the picks are still checked). Every other `git cherry-pick -x` in <ledger main:>..HEAD of a commit main
              lacks (not brought in by a merged main-ahead head, not picked from the twin itself) must be named by
              such a line or carry "picked-exempt: <twin sha>  # why" (a note says when it needs none any more).
  --lint      `make lint`'s check (scripts/lint.py rule 8): nothing unless the twin lives on main; there, the
              main-resident check below, an open type failing too, "pending" not.
  --pending-older-than DAYS   lists the "pending" and "today-pending" lines that went in more than DAYS ago (git
              blame of the ledger); exit 1 when there is one (for a daily check).

Main-resident mode, once the twin's commits are in main: the ledger's "resident: <sha>" line
says so, or main's ref (--main, else origin/main, else main: the first this clone has) has Sources/DewTwin in its tree.
The branch-only checks retire there ("main:" falling behind main, twin-ahead and main-ahead lines, the merge guard);
every commit since the twin's own history (the ancestors of the commits that moved "main:", the twin's merges of
main) that touches a file the twin leaves out needs its line, none may bring SwiftUI into a file the twin compiled
without an "excluded:" line, and twin.yml, the no-SwiftUI rule and the open types are checked as before. The other
way round, every commit since then that changes the AppKit app (Sources/DewTwin, Sources/DewTwinCore) is named by a
"<main sha> ported in <it>" line or has "twin-only <sha>: <why>" / "today-pending <sha>: <why>" (today's app lacks it;
--strict fails) / "today-ported <sha> in <sha>".

Config/twin-main-ledger.txt keeps the twin in step with main. Every main
commit since the fork that touches a file the twin leaves out has a line: "ported in <twin sha>", "n/a: <why>" or
"pending". Every file today's app compiles that the twin tree changed has a "twin-ahead: <twin sha> <path>" line until
the change is on main. --check fails on a missing or malformed line, when main was merged past the ledger's "main:",
and when the last merge of main dropped a file the twin compiled (it imports SwiftUI again) with no "excluded:" line;
--strict also fails on any "pending" line (the parity gate).

Config/twin-waiting.txt lists more of today's files the twin leaves out for now: E2E suites (and the like) for surfaces
the twin hasn't built yet. They count as not done.

Runs on Linux and macOS: Python 3 only, no Xcode.
"""
from __future__ import annotations

import argparse
import json
import re
import time
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
GENERATED = ROOT / "twin.yml"
WAITING = ROOT / "Config" / "twin-waiting.txt"
LEDGER = ROOT / "Config" / "twin-main-ledger.txt"

# Today's target source folders (project.yml), and the twin's own folders compiled into each.
CORE_DIRS = ["Sources/DewCore", "Sources/DewShared"]
APP_DIRS = ["Sources/DewApp"]
TWIN_CORE_DIR = "Sources/DewTwinCore"
TWIN_APP_DIR = "Sources/DewTwin"
HARNESS_DIR = "Sources/DewApp/Testing"
TWIN_HARNESS_DIR = "Sources/DewTwin/Testing"

SWIFTUI_IMPORT = re.compile(r"^\s*(?:@\w+\s+)*import\s+(?:SwiftUI|SwiftUICore|Charts)\b", re.M)
DECL = re.compile(
    r"^(?:(?:public|private|fileprivate|internal|open|final|indirect|nonisolated|@MainActor|@Observable|@objc(?:\(\w+\))?"
    r"|@preconcurrency|@usableFromInline|@frozen)\s+)*(?:struct|class|enum|protocol|actor|typealias)\s+([A-Z]\w*)",
    re.M,
)
# Strings and comments in one left-to-right pass, so a `//` inside a string ("https://…") is not read as a comment.
STRING_OR_COMMENT = re.compile(r'(?P<s>"""[\s\S]*?"""|"(?:\\.|[^"\\\n])*")|//[^\n]*|/\*.*?\*/', re.S)
# Any declaration, nested ones too (indented): a file that declares its own nested `FlippedView` does not name the
# excluded top-level one.
ANY_DECL = re.compile(DECL.pattern.replace("^(?:", "^[ \t]*(?:", 1), re.M)
WORD = re.compile(r"\w+")


def swift_files(dirs: list[str]) -> list[Path]:
    out: list[Path] = []
    for d in dirs:
        p = ROOT / d
        if p.exists():
            out.extend(sorted(p.rglob("*.swift")))
    return out


def code_of(path: Path) -> str:
    text = path.read_text(encoding="utf-8", errors="replace")
    return STRING_OR_COMMENT.sub(lambda m: '""' if m.group("s") is not None else "", text)


def top_level_types(path: Path) -> set[str]:
    # Top level only (column 0): nested types are reached through their outer type.
    return set(DECL.findall(code_of(path)))


def imports_swiftui(path: Path) -> bool:
    return bool(SWIFTUI_IMPORT.search(path.read_text(encoding="utf-8", errors="replace")))


def rel(p: Path) -> str:
    return p.relative_to(ROOT).as_posix()


class Plan:
    def __init__(self) -> None:
        core = swift_files(CORE_DIRS)
        app = swift_files(APP_DIRS)
        waiting = set()
        if WAITING.exists():
            for line in WAITING.read_text().splitlines():
                line = line.split("#", 1)[0].strip()
                if line:
                    waiting.add(ROOT / line)
        self.missing_waiting = sorted(rel(p) for p in waiting if not p.exists())
        self.core_excluded = [p for p in core if imports_swiftui(p) or p in waiting]
        self.app_excluded = [p for p in app if imports_swiftui(p) or p in waiting]
        self.twin_files = swift_files([TWIN_CORE_DIR, TWIN_APP_DIR])
        excluded = set(self.core_excluded) | set(self.app_excluded)
        self.compiled = [p for p in core + app if p not in excluded] + self.twin_files
        self.twin_imports_swiftui = [p for p in self.twin_files if imports_swiftui(p)]

        declared_kept: set[str] = set()
        for p in self.compiled:
            declared_kept |= top_level_types(p)
        declared_gone: dict[str, Path] = {}
        for p in sorted(excluded):
            for t in top_level_types(p):
                declared_gone.setdefault(t, p)
        candidates = {t: p for t, p in declared_gone.items() if t not in declared_kept}
        self.open: dict[str, list[Path]] = {}
        if candidates:
            # A candidate's whole-word use (`\bName\b`) is a maximal run of word characters equal to it: one pass of
            # `\w+` and a set lookup, not a regex of every candidate's name (seconds on today's tree).
            for p in self.compiled:
                code = code_of(p)
                own = set(ANY_DECL.findall(code))
                for t in sorted(set(WORD.findall(code)) & candidates.keys() - own):
                    self.open.setdefault(t, []).append(p)
        self.open_declared_in = {t: candidates[t] for t in self.open}

    def yaml(self) -> str:
        def excludes(base: str, files: list[Path], indent: str) -> str:
            out = [f'{indent}  - "{Path(rel(f)).relative_to(base).as_posix()}"' for f in files if rel(f).startswith(base + "/")]
            return "\n".join(out) if out else f"{indent}  []"

        return f"""# Generated by scripts/twin-sources.py from project.yml and the source tree; do not edit.
# The AppKit twin: today's targets and settings (project.yml, included), with only the sources of DewCore, Dew and
# DewHarness replaced: today's files minus every file that imports SwiftUI or Charts ({len(self.core_excluded)} in DewCore,
# {len(self.app_excluded)} in Dew and its harness, Config/twin-waiting.txt included), plus Sources/DewTwinCore and
# Sources/DewTwin.
# `make twin` builds it into build/TwinDerivedData.
include:
  - project.yml
name: DewTwin
targets:
  DewCore:
    sources:REPLACE:
      - path: Sources/DewCore
        excludes:
{excludes("Sources/DewCore", self.core_excluded, "          ")}
      - path: Sources/DewShared
        excludes:
{excludes("Sources/DewShared", self.core_excluded, "          ")}
      - path: Sources/DewCore/Passwords/PublicSuffixList.swift
      - path: Sources/DewCore/Passwords/Resources/public_suffix_list.dat
        buildPhase: resources
      - path: {TWIN_CORE_DIR}
  Dew:
    configFiles:
      Debug: Config/Twin.xcconfig
      Release: Config/Twin.xcconfig
      ReleaseE2E: Config/Twin.xcconfig
    sources:REPLACE:
      - path: Sources/DewApp
        excludes:
{excludes("Sources/DewApp", self.app_excluded, "          ")}
      - path: {TWIN_APP_DIR}
    # The release build tells the two apps apart by this key: the AppKit app's Info.plist says DewAppVariant = appkit;
    # today's (Config/App-Info.plist, project.yml) has no such key and stays byte for byte as it was. Run in the app
    # target after its Info.plist is written (the input file) and before it is signed (the target's own signing, then
    # embed-cef.sh's in the Dew Package step), so the signature covers it.
    postBuildScripts:
      - name: AppKit variant mark
        basedOnDependencyAnalysis: false
        inputFiles:
          - "$(TARGET_BUILD_DIR)/$(INFOPLIST_PATH)"
        script: |
          plist="$TARGET_BUILD_DIR/$INFOPLIST_PATH"
          /usr/libexec/PlistBuddy -c "Delete :DewAppVariant" "$plist" 2>/dev/null || true
          /usr/libexec/PlistBuddy -c "Add :DewAppVariant string appkit" "$plist"
  # The test harness's bundle in Debug (project.yml's DewHarness): today's Sources/DewApp/Testing without its SwiftUI
  # files, and the twin's own Sources/DewTwin/Testing.
  DewHarness:
    sources:REPLACE:
      - path: {HARNESS_DIR}
        excludes:
{excludes(HARNESS_DIR, self.app_excluded, "          ")}
      - path: {TWIN_HARNESS_DIR}
"""


# The ledger (Config/twin-main-ledger.txt): main's changes the twin must port by hand, and the twin's changes to
# today's files that main doesn't have yet.

# Files only the twin builds: a difference from main in these is the twin itself, not a change to today's app.
TWIN_ONLY = re.compile(
    r"^(?:Sources/DewTwin/|Sources/DewTwinCore/|twin\.yml$|DewTwin\.xcodeproj/|Config/Twin\.xcconfig$|Config/twin-[^/]*$"
    r"|scripts/twin-[^/]*$|docs/)"
)
# What today's app compiles or builds with: a twin change here goes to main, or waits as "twin-ahead".
TODAY_BUILDS = re.compile(r"^(?:Sources/|Tests/|Config/|scripts/|project\.yml$|Makefile$|Private/ios/|\.gitignore$)")
LEDGER_LINE = re.compile(
    r"^(?P<sha>[0-9a-f]{7,40})\s+(?:(?P<ported>ported in)\s+(?P<in>[0-9a-f]{7,40})|(?P<na>n/a):\s*(?P<why>\S.*?)"
    r"|(?P<pending>pending))\s*(?:#.*)?$"
)
AHEAD_LINE = re.compile(r"^twin-ahead:\s+(?P<sha>[0-9a-f]{7,40})\s+(?P<path>\S+)\s*(?:#.*)?$")
EXCLUDED_LINE = re.compile(r"^excluded:\s+(?P<path>\S+)\s+#\s*(?P<why>\S.*)$")
# The twin's own changes once it lives on main (main-resident mode): a commit since the twin landed that changes the
# AppKit app (Sources/DewTwin, Sources/DewTwinCore) and is not a port of a main change ("<main sha> ported in <it>") says
# what it is:
#   twin-only <sha>: <why>        the change is the AppKit app's alone (a twin bug, AppKit plumbing): today's app needs
#                                 nothing
#   today-pending <sha>: <why>    it changes behaviour both apps share and today's app doesn't have it yet. Blocks the
#                                 parity gate (--strict); --pending-older-than lists it beside "pending"
#   today-ported <sha> in <sha>   today's app got the same change in that commit (was today-pending)
TWIN_SIDE_LINE = re.compile(
    r"^(?P<kind>twin-only|today-pending)\s+(?P<sha>[0-9a-f]{7,40}):\s*(?P<why>(?!<why>)\S.*?)\s*$"
    r"|^(?P<kind2>today-ported)\s+(?P<sha2>[0-9a-f]{7,40})\s+in\s+(?P<in>[0-9a-f]{7,40})\s*(?:#.*)?$")
TWIN_DIRS = ("Sources/DewTwin/", "Sources/DewTwinCore/")
HEADER_LINE = re.compile(r"^(?P<key>fork|main|resident):\s+(?P<sha>[0-9a-f]{7,40})\s*(?:#.*)?$")
# The merge guard's notes and the PR heads merged ahead of main (the ledger's header).
NOTE_LINE = re.compile(r"^merge-note:\s+(?P<sha>[0-9a-f]{7,40})\s+(?P<path>\S+)\s+#\s*(?P<why>\S.*)$")
MAIN_AHEAD_LINE = re.compile(
    r"^main-ahead:\s+(?P<pr>#?\d+)\s+(?P<head>[0-9a-f]{7,40})\s+merged in\s+(?P<in>[0-9a-f]{7,40})\s*(?:#.*)?$")
# A PR's own commits picked onto the twin without a merge (`git cherry-pick -x`; its head holds commits that must not come
# in): the picks, in order, each saying "(cherry picked from commit <sha>)" with <sha> in the head.
MAIN_AHEAD_PICKED_LINE = re.compile(
    r"^main-ahead:\s+(?P<pr>#?\d+)\s+(?P<head>[0-9a-f]{7,40})\s+picked in\s+"
    r"(?P<picks>[0-9a-f]{7,40}(?:,[0-9a-f]{7,40})*)\s*(?:#.*)?$")
# A `git cherry-pick -x` of a commit main lacks that no "picked in" line names, on purpose (a thread's own test pick of
# a branch that isn't a PR): the twin commit, and why.
PICKED_EXEMPT_LINE = re.compile(r"^picked-exempt:\s+(?P<sha>[0-9a-f]{7,40})\s+#\s*(?P<why>\S.*)$")
PICKED_FROM = re.compile(r"\(cherry picked from commit ([0-9a-f]{40})\)")
MAIN_AHEAD_REVERTED_LINE = re.compile(
    r"^main-ahead-reverted:\s+(?P<pr>#?\d+)\s+(?P<old>[0-9a-f]{7,40})\s+reverted in\s+(?P<in>[0-9a-f]{7,40})"
    r"\s*(?:#.*)?$")
MAIN_AHEAD_RESTORED_LINE = re.compile(
    r"^main-ahead-restored:\s+(?P<pr>#?\d+)\s+(?P<old>[0-9a-f]{7,40})\s+in\s+(?P<in>[0-9a-f]{7,40})\s*(?:#.*)?$")
# A main-ahead line a merge dropped on purpose (the merge guard fails on a silent drop; MergeGuard below).
MAIN_AHEAD_DROPPED_LINE = re.compile(
    r"^main-ahead-dropped:\s+(?P<pr>#?\d+)\s+(?P<head>[0-9a-f]{7,40})\s+in\s+(?P<in>[0-9a-f]{7,40})\s+#\s*(?P<why>\S.*)$")


def git(*args: str, check: bool = True, stdin: str | None = None) -> str:
    out = subprocess.run(["git", "-C", str(ROOT), *args], capture_output=True, text=True, input=stdin)
    if check and out.returncode != 0:
        raise RuntimeError(f"git {' '.join(args)}: {out.stderr.strip()}")
    return out.stdout


def is_ancestor(a: str, b: str) -> bool:
    return subprocess.run(["git", "-C", str(ROOT), "merge-base", "--is-ancestor", a, b], capture_output=True).returncode == 0


_LANDED: dict[tuple[str, str], bool] = {}


def landed_in(head: str, main: str) -> bool:
    # A PR head landed in main: the head is in main, or (a rebased or cherry-picked landing)
    # every commit of it since its merge base with main is in main by patch (`git cherry` shows no "+"; merges
    # are not listed). A head with only merges past the base is not counted landed. Fixed for a (head, main) pair.
    key = (head, main)
    if key not in _LANDED:
        landed = is_ancestor(head, main)
        if not landed:
            base = git("merge-base", head, main, check=False).strip()
            marks = git("cherry", main, head, base, check=False).splitlines() if base else []
            landed = bool(marks) and all(m.startswith("-") for m in marks)
        _LANDED[key] = landed
    return _LANDED[key]


class Ledger:
    """The ledger file read against the tree's history. `problems` fail --check; `pending` and `ahead` are counted."""

    def __init__(self, plan: Plan, main_ref: str | None, merges: bool = True) -> None:
        # merges: the full check (before every push). Off (--no-merges) only for a local build that is not
        # shared, where a picked line's head this clone lacks is a note, not a problem.
        self.merges = merges
        self.problems: list[str] = []
        self.notes: list[str] = []
        self.skipped: str | None = None
        self.header: dict[str, str] = {}
        self.lines: dict[str, tuple[str, str]] = {}  # main sha (full) -> (status, detail)
        self.ahead: dict[str, str] = {}  # path -> twin sha
        self.required: dict[str, tuple[str, list[str]]] = {}  # main sha -> (subject, left-out files)
        self.required_ahead: list[str] = []
        self.twin_side: dict[str, tuple[str, str]] = {}  # twin commit (full) -> (twin-only | today-pending | today-ported, why / sha)
        self.required_twin: dict[str, tuple[str, list[str]]] = {}  # twin commit on main -> (subject, twin files)
        self.excluded: dict[str, str] = {}  # path -> why (a file the twin leaves out on purpose since a merge)
        self.merge_notes: dict[tuple[str, str], tuple[int, str]] = {}  # (merge sha, path) -> (line, why)
        self.main_ahead: list[tuple[int, str, str, str]] = []  # (line, PR, head sha, merge sha)
        self.main_ahead_picked: list[tuple[int, str, str, list[str]]] = []  # (line, PR, head sha, picks)
        self.picked_exempt: dict[str, tuple[int, str]] = {}  # twin pick sha (full) -> (line, why)
        self.picked_ok: set[str] = set()  # picks of picked lines that are twin commits saying where they came from
        self.main_ahead_reverted: list[tuple[int, str, str, str]] = []  # (line, PR, old head sha, revert sha)
        self.main_ahead_restored: list[tuple[int, str, str, str]] = []  # (line, PR, old head sha, restoring sha)
        self.main_ahead_dropped: list[tuple[int, str, str, str]] = []  # (line, PR, head sha, merge sha that dropped it)
        self.plan = plan
        self.resident: dict | None = None
        self.plan_waiting_paths = set()
        if WAITING.exists():
            for wline in WAITING.read_text().splitlines():
                wline = wline.split("#", 1)[0].strip()
                if wline:
                    self.plan_waiting_paths.add(ROOT / wline)
        try:
            git("rev-parse", "--git-dir")
            if git("rev-parse", "--is-shallow-repository").strip() == "true":
                self.skipped = "shallow clone"
                return
        except (RuntimeError, OSError) as e:
            self.skipped = f"no git history ({e})"
            return
        if not LEDGER.exists():
            self.skipped = "no ledger in this checkout"
            return
        self._read()
        if "fork" not in self.header or "main" not in self.header:
            self.problems.append(f"{rel(LEDGER)} needs its 'fork: <sha>' and 'main: <sha>' lines")
            return
        fork, main = self.header["fork"], self.header["main"]
        if any(not self._exists(sha) for sha in (fork, main)):
            self.skipped = "this clone's history lacks the ledger's fork or main commit"
            self.problems = [p for p in self.problems if "no commit" not in p]
            return
        if not is_ancestor(main, "HEAD"):
            self.problems.append(f"ledger 'main: {main[:9]}' is not merged into this tree")
            return
        if not is_ancestor(fork, main):
            self.problems.append(f"ledger 'fork: {fork[:9]}' is not an ancestor of 'main: {main[:9]}'")
            return
        self.resident = self._resident(main_ref, main)
        if self.resident is not None:
            self._check_resident(plan, fork, main)
            return
        if self.twin_side:
            self.notes.append(f"{len(self.twin_side)} twin-only / today-pending / today-ported lines are read once the "
                              f"twin is on main")
        self._check_merged_main(main, main_ref)
        self._check_dropped(main)
        self._required(plan, [f"{fork}..{main}"])
        self._required_twin_ahead(main)
        self._compare(main)
        self._check_main_ahead(main)

    # Main-resident mode: once the twin's commits are in main, main is no longer merged into a
    # branch, so the branch-only checks retire (main: falling behind main, twin-ahead and main-ahead lines, the merge
    # guard); what stays is that every commit since the twin landed that touches a file the twin leaves out has its
    # line, and that none drops a file the twin compiled (it imports SwiftUI again) without an "excluded:" line.

    def _resident(self, main_ref: str | None, main: str) -> dict | None:
        """None on the twin's branch. On main: {"bases": the twin's trees as they went into main (the newest of the
        commits below: their ancestors are the twin's own history, which needs no line; usually one), "base": the
        first, "tips": all of them, "how": how it was found}.

        How it is told: the ledger's "resident: <sha>" line (the commit main took the twin at, or the twin's last merge
        of main before that), or else main's ref (--main, else origin/main, else main: the first this clone has) has
        Sources/DewTwin in its tree. Then the twin's own history is every ancestor of a commit that moved the ledger's
        "main:" line (the twin's merges of main; on main, "main:" never moves again), and the base is the newest one.
        Main's commits that main took with the twin but the twin never merged (a landing by a merge commit while main
        was past "main:") are not the twin's: they need their lines like any later one."""
        if "resident" in self.header:
            base = self.header["resident"]
            if not is_ancestor(base, "HEAD"):
                self.problems.append(f"ledger 'resident: {base[:9]}' is not in this tree")
            elif not is_ancestor(main, base):
                self.problems.append(f"ledger 'resident: {base[:9]}' doesn't hold 'main: {main[:9]}' (the twin's last "
                                     f"merge of main is in what main took)")
            return {"base": base, "bases": [base], "tips": [base], "how": f"the ledger's 'resident: {base[:9]}'"}
        refs = [main_ref] if main_ref else ["origin/main", "main"]
        for ref in refs:
            if subprocess.run(["git", "-C", str(ROOT), "rev-parse", "--verify", "--quiet", ref + "^{commit}"],
                              capture_output=True).returncode != 0:
                continue
            if subprocess.run(["git", "-C", str(ROOT), "cat-file", "-e", f"{ref}:{TWIN_APP_DIR}"],
                              capture_output=True).returncode != 0:
                return None
            tips = self._main_moves()
            if not tips:
                self.problems.append(f"{ref} holds the twin, but no commit in this tree moved the ledger's 'main:': add "
                                     f"'resident: <the twin's last merge of main>'")
                tips = [main]
            bases = git("merge-base", "--independent", *tips).split() if len(tips) > 1 else tips
            return {"base": bases[0], "bases": bases, "tips": tips, "how": f"{ref} holds {TWIN_APP_DIR}"}
        return None

    def _main_moves(self) -> list[str]:
        # Every commit in this tree whose ledger's "main:" differs from its first parent's: the twin's merges of main
        # (a merge whose first parent is the twin's line), and the commits that moved the line by hand. Not the
        # ledger's arrival: main taking the twin by a merge whose first parent is main's own line brings the whole
        # ledger in, and that merge is main's (main's commits in it need their lines). Blob ids first, then only the
        # ledger versions that changed are read.
        path = rel(LEDGER)
        rows = [line.split() for line in git("rev-list", "--parents", "HEAD").splitlines()]
        proc = subprocess.run(["git", "-C", str(ROOT), "cat-file", "--batch-check=%(objectname) %(objecttype)"],
                              input="".join(f"{r[0]}:{path}\n" for r in rows), capture_output=True, text=True)
        blob = {}
        for r, line in zip(rows, proc.stdout.splitlines()):
            parts = line.split()
            if len(parts) == 2 and parts[1] == "blob":
                blob[r[0]] = parts[0]
        changed = [r for r in rows if len(r) > 1 and r[0] in blob and r[1] in blob and blob[r[0]] != blob[r[1]]]
        texts = self._blobs(sorted({blob[r[0]] for r in changed} | {blob[r[1]] for r in changed}))

        def main_of(oid: str) -> str | None:
            m = re.search(r"^main:\s+([0-9a-f]{7,40})", texts.get(oid, ""), re.M)
            return m.group(1) if m else None
        return [r[0] for r in changed if main_of(blob[r[0]]) != main_of(blob[r[1]])]

    def _check_resident(self, plan: Plan, fork: str, main: str) -> None:
        # "main:" stays at the last main merged into the twin before it landed: a main commit after the landing holds
        # the twin itself, and moving "main:" there would count every commit before it as the twin's own.
        if subprocess.run(["git", "-C", str(ROOT), "cat-file", "-e", f"{main}:{TWIN_APP_DIR}"],
                          capture_output=True).returncode == 0:
            self.problems.append(f"ledger 'main: {main[:9]}' holds the twin: on main 'main:' stays the last main merged "
                                 f"into the twin before it landed (put it back)")
        for base in self.resident["bases"]:
            self._check_dropped_since(base)
        # The lines the branch kept (fork..main:), and every commit since the twin's own history (main's, after it).
        self._required(plan, [f"{fork}..{main}"])
        self._required(plan, ["HEAD", f"^{fork}", *(f"^{b}" for b in self.resident["bases"])])
        self._compare(main, twin_ahead=False)
        self._required_twin(["HEAD", f"^{fork}", *(f"^{b}" for b in self.resident["bases"])])
        self._compare_twin()
        retired = [(len(self.ahead), "twin-ahead"),
                   (len(self.main_ahead) + len(self.main_ahead_picked), "main-ahead"),
                   (len(self.merge_notes), "merge-note"),
                   (len(self.main_ahead_reverted) + len(self.main_ahead_restored) + len(self.main_ahead_dropped)
                    + len(self.picked_exempt), "other main-ahead")]
        left = [f"{n} {what}" for n, what in retired if n]
        if left:
            self.notes.append(f"the twin is on main: {', '.join(left)} lines are the branch's and no longer read "
                              f"(drop them)")

    def _required_twin(self, revs: list[str]) -> None:
        # The reverse direction: every commit since the twin landed that changes the AppKit app's own files.
        log = git("log", "--no-merges", "--reverse", "--format=%x00%H%x01%B%x02", "--name-only", *revs, "--",
                  *(d.rstrip("/") for d in TWIN_DIRS))
        self.twin_refs: dict[str, set[str]] = {}
        for chunk in log.split("\0")[1:]:
            head, _, names = chunk.partition("\x02")
            sha, _, message = head.partition("\x01")
            files = [f for f in names.splitlines() if f.startswith(TWIN_DIRS)]
            if files:
                self.required_twin[sha] = (message.strip().split("\n", 1)[0], files)
                self.twin_refs[sha] = set(re.findall(r"\b[0-9a-f]{7,40}\b", message))

    def _compare_twin(self) -> None:
        # A twin change is a port of a main change (a "ported in" line names it), or says what it is. A commit that
        # changes both apps carries its own "<sha> ported in <sha>" line (the forward rule asks for it).
        for sha, (subject, files) in self.required_twin.items():
            if not self._is_port(sha) and sha not in self.twin_side:
                self.problems.append(f"ledger has no line for the AppKit app's change {sha[:9]} ({subject[:70]}): "
                                     f"'twin-only {sha[:9]}: <why>' or 'today-pending {sha[:9]}: <why>'")
        for sha, (kind, detail) in self.twin_side.items():
            if sha not in self.required_twin:
                self.problems.append(f"ledger: '{kind} {sha[:9]}': not a commit since the twin landed that changes "
                                     f"{' or '.join(d.rstrip('/') for d in TWIN_DIRS)}")
            if kind == "today-ported" and not is_ancestor(detail, "HEAD"):
                self.problems.append(f"ledger: 'today-ported {sha[:9]} in {detail[:9]}': {detail[:9]} is not in this tree")

    def _is_port(self, sha: str) -> bool:
        # Named by a "ported in" line, or one commit of a port in several: its message names the main commit a
        # "ported in" line has ("... (main f3264594a)").
        if not hasattr(self, "_ports"):
            self._ports = {detail for status, detail in self.lines.values() if status == "ported"}
            self._ported_main = [m for m, (status, _) in self.lines.items() if status == "ported"]
        return sha in self._ports or any(m.startswith(ref) for ref in self.twin_refs.get(sha, ())
                                         for m in self._ported_main)

    @property
    def today_pending(self) -> list[str]:
        return [sha for sha, (kind, _) in self.twin_side.items() if kind == "today-pending"]

    def _check_dropped_since(self, base: str) -> None:
        # A commit since the twin landed that brings `import SwiftUI` (or Charts) into a file the twin compiled at its
        # base drops that file from twin.yml without a word: it needs "excluded: <path>  # why" (or the import goes).
        listed = git("ls-tree", "-r", "--name-only", base, "--", *CORE_DIRS, *APP_DIRS).splitlines()
        swift = [f for f in listed if f.endswith(".swift")]
        blobs = self._blobs([f"{base}:{f}" for f in swift] + [f"{base}:{rel(WAITING)}"])
        waiting_before = {w.split("#", 1)[0].strip() for w in blobs.get(f"{base}:{rel(WAITING)}", "").splitlines()}
        excluded_now = {rel(p) for p in self.plan.core_excluded + self.plan.app_excluded}
        for f in swift:
            if f in waiting_before or SWIFTUI_IMPORT.search(blobs.get(f"{base}:{f}", "")):
                continue
            if f in excluded_now and (ROOT / f).exists() and f not in self.excluded and f not in self.plan_waiting():
                self.problems.append(f"{f} was compiled by the twin at {base[:9]} and now imports SwiftUI, so twin.yml "
                                     f"drops it: keep SwiftUI out of it (a +SwiftUI.swift file beside it), or add "
                                     f"'excluded: {f}  # why'")

    def _read(self) -> None:
        text = LEDGER.read_text()
        self._resolve_all(set(re.findall(r"\b[0-9a-f]{7,40}\b", text)))
        for n, raw in enumerate(text.splitlines(), 1):
            line = raw.strip()
            if not line or line.startswith("#"):
                continue
            if m := HEADER_LINE.match(line):
                self.header[m["key"]] = self._full(m["sha"], n)
            elif m := EXCLUDED_LINE.match(line):
                self.excluded[m["path"]] = m["why"]
            elif m := NOTE_LINE.match(line):
                key = (self._full(m["sha"], n), m["path"])
                if key in self.merge_notes:
                    self.problems.append(f"ledger line {n}: second merge-note line for {m['sha']} {m['path']}")
                self.merge_notes[key] = (n, m["why"])
            elif m := MAIN_AHEAD_LINE.match(line):
                self.main_ahead.append((n, m["pr"], self._full(m["head"], n), self._full(m["in"], n)))
            elif m := MAIN_AHEAD_PICKED_LINE.match(line):
                self.main_ahead_picked.append((n, m["pr"], self._full(m["head"], n),
                                               [self._full(p, n) for p in m["picks"].split(",")]))
            elif m := PICKED_EXEMPT_LINE.match(line):
                sha = self._full(m["sha"], n)
                if sha in self.picked_exempt:
                    self.problems.append(f"ledger line {n}: second picked-exempt line for {m['sha']}")
                self.picked_exempt[sha] = (n, m["why"])
            elif m := MAIN_AHEAD_REVERTED_LINE.match(line):
                self.main_ahead_reverted.append((n, m["pr"], self._full(m["old"], n), self._full(m["in"], n)))
            elif m := MAIN_AHEAD_RESTORED_LINE.match(line):
                self.main_ahead_restored.append((n, m["pr"], self._full(m["old"], n), self._full(m["in"], n)))
            elif m := MAIN_AHEAD_DROPPED_LINE.match(line):
                self.main_ahead_dropped.append((n, m["pr"], self._full(m["head"], n), self._full(m["in"], n)))
            elif m := TWIN_SIDE_LINE.match(line):
                kind = m["kind"] or m["kind2"]
                sha = self._full(m["sha"] or m["sha2"], n)
                if sha in self.twin_side:
                    self.problems.append(f"ledger line {n}: second twin-only / today-pending / today-ported line for "
                                         f"{(m['sha'] or m['sha2'])}")
                self.twin_side[sha] = (kind, m["why"] if m["kind"] else self._full(m["in"], n))
            elif m := AHEAD_LINE.match(line):
                if m["path"] in self.ahead:
                    self.problems.append(f"ledger line {n}: second twin-ahead line for {m['path']}")
                self.ahead[m["path"]] = self._full(m["sha"], n)
            elif m := LEDGER_LINE.match(line):
                sha = self._full(m["sha"], n)
                if sha in self.lines:
                    self.problems.append(f"ledger line {n}: second line for {m['sha']}")
                if m["ported"]:
                    self.lines[sha] = ("ported", self._full(m["in"], n))
                elif m["na"]:
                    self.lines[sha] = ("n/a", m["why"])
                else:
                    self.lines[sha] = ("pending", "")
            else:
                self.problems.append(f"ledger line {n} is not 'sha ported in sha', 'sha n/a: why', 'sha pending', "
                                     f"'twin-only sha: why', 'today-pending sha: why', 'today-ported sha in sha' or "
                                     f"'twin-ahead: sha path', 'merge-note: merge path  # why', 'main-ahead: PR sha merged in sha', "
                                     f"'main-ahead: PR sha picked in sha,sha', 'picked-exempt: sha  # why', "
                                     f"'main-ahead-reverted: PR sha reverted in sha', 'main-ahead-restored: PR sha in sha' or "
                                     f"'main-ahead-dropped: PR sha in merge  # why': {raw!r}")

    def _resolve_all(self, shas: set[str]) -> None:
        # Every sha the ledger names, resolved in one `git cat-file --batch-check` (one `rev-parse` per line took seconds);
        # one it can't resolve (missing, ambiguous) is left to _full's own `rev-parse`, which says so.
        self._commits: dict[str, str] = {}
        order = sorted(shas)
        proc = subprocess.run(["git", "-C", str(ROOT), "cat-file", "--batch-check=%(objectname) %(objecttype)"],
                              input="".join(f"{x}^{{commit}}\n" for x in order), capture_output=True, text=True)
        if proc.returncode != 0:
            return
        for x, line in zip(order, proc.stdout.splitlines()):
            parts = line.split()
            if len(parts) == 2 and parts[1] == "commit":
                self._commits[x] = parts[0]

    def _full(self, sha: str, n: int) -> str:
        if sha in getattr(self, "_commits", {}):
            return self._commits[sha]
        out = subprocess.run(["git", "-C", str(ROOT), "rev-parse", "--verify", "--quiet", sha + "^{commit}"],
                             capture_output=True, text=True)
        if out.returncode != 0:
            self.problems.append(f"ledger line {n}: no commit {sha}")
            return sha
        return out.stdout.strip()

    @staticmethod
    def _exists(sha: str) -> bool:
        return subprocess.run(["git", "-C", str(ROOT), "cat-file", "-e", sha + "^{commit}"], capture_output=True).returncode == 0

    def _check_dropped(self, main: str) -> None:
        # A merge of main that brings `import SwiftUI` back into a file the twin had made SwiftUI-free drops that file
        # from twin.yml without a word (the twin then loses its code, or fails to link). Compare the twin's side of
        # the last merge of main (its first parent) with this tree: every DewCore, DewShared or DewApp Swift file the
        # twin compiled there and still has must still be compiled, or carry an "excluded: <path>  # why" line.
        # When main came in through another branch (a thread merged main into its own branch, and that branch was
        # merged here as a second parent), the merge that counts is the one on this branch's first-parent line that
        # brought main in: the newest whose first parent lacks main and another parent has it.
        merges = [line.split() for line in git("rev-list", "--first-parent", "--merges", "--parents", "HEAD").splitlines()]
        merge = next((parts for parts in merges if main in parts[2:]), None)
        if merge is None:
            for parts in merges:
                if is_ancestor(main, parts[1]):
                    continue
                if any(is_ancestor(main, p) for p in parts[2:]):
                    merge = parts
                    self.notes.append(f"main {main[:9]} came in through {merge[0][:9]}'s second parent: dropped "
                                      f"files checked against its first parent {merge[1][:9]}")
                break
        if merge is None:
            self.notes.append(f"no merge of main {main[:9]} on this branch's first-parent line: dropped files not checked")
            return
        before = merge[1]
        roots = [d for d in CORE_DIRS + APP_DIRS]
        listed = git("ls-tree", "-r", "--name-only", before, "--", *roots).splitlines()
        swift = [f for f in listed if f.endswith(".swift")]
        blobs = self._blobs([f"{before}:{f}" for f in swift])
        waiting_before = set()
        wtext = self._blobs([f"{before}:{rel(WAITING)}"]).get(f"{before}:{rel(WAITING)}", "")
        for wline in wtext.splitlines():
            wline = wline.split("#", 1)[0].strip()
            if wline:
                waiting_before.add(wline)
        excluded_now = {rel(p) for p in self.plan.core_excluded + self.plan.app_excluded}
        for f in swift:
            if f in waiting_before or SWIFTUI_IMPORT.search(blobs.get(f"{before}:{f}", "")):
                continue
            if f in excluded_now and (ROOT / f).exists() and f not in self.excluded and f not in self.plan_waiting():
                self.problems.append(f"{f} was compiled by the twin before the merge of main {main[:9]} and now imports "
                                     f"SwiftUI, so twin.yml drops it: take the twin's side of its imports, or add "
                                     f"'excluded: {f}  # why'")

    def plan_waiting(self) -> set[str]:
        return {rel(p) for p in self.plan_waiting_paths}

    def _check_merged_main(self, main: str, main_ref: str | None) -> None:
        # Main merged past the ledger's "main:": its new commits have no lines yet. Needs a main ref in this clone;
        # one behind the ledger (a stale fetch) says nothing.
        refs = [main_ref] if main_ref else ["origin/main", "main"]
        for ref in refs:
            if subprocess.run(["git", "-C", str(ROOT), "rev-parse", "--verify", "--quiet", ref + "^{commit}"],
                              capture_output=True).returncode != 0:
                continue
            if not is_ancestor(main, ref):
                return
            merged = git("merge-base", "HEAD", ref).strip()
            if merged != main and is_ancestor(main, merged):
                self.problems.append(f"main {merged[:9]} is merged into this tree but the ledger stops at 'main: "
                                     f"{main[:9]}': add the lines for the commits between and move 'main:'")
            return
        self.notes.append("no main ref in this clone: whether main was merged past 'main:' is not checked")

    def _required(self, plan: Plan, revs: list[str]) -> None:
        # A main commit (not a merge: its content is its commits') that touches a DewCore, DewShared or DewApp Swift
        # file that imports SwiftUI or Charts in main's own version (its parent's, for a delete), or that the twin
        # leaves out now (twin-waiting included): the twin may need a hand port.
        left_out_now = {rel(p) for p in plan.core_excluded + plan.app_excluded}
        roots = tuple(d + "/" for d in CORE_DIRS + APP_DIRS)
        log = git("log", "--no-merges", "--reverse", "--format=%x00%H%x01%s", "--name-only", *revs, "--")
        commits: list[tuple[str, str, list[str]]] = []
        for chunk in log.split("\0")[1:]:
            head, _, names = chunk.partition("\n")
            sha, _, subject = head.partition("\x01")
            files = [f for f in names.splitlines() if f.endswith(".swift") and f.startswith(roots)]
            if files:
                commits.append((sha, subject, files))
        queries = [f"{sha}:{f}\n{sha}^:{f}" for sha, _, files in commits for f in files]
        swiftui = self._imports_swiftui([q for pair in queries for q in pair.split("\n")])
        for sha, subject, files in commits:
            hits = []
            for f in files:
                found = swiftui.get(f"{sha}:{f}")
                if found is None:
                    found = swiftui.get(f"{sha}^:{f}", False)
                if f in left_out_now or found:
                    hits.append(f)
            if hits:
                self.required[sha] = (subject, hits)

    def _imports_swiftui(self, specs: list[str], batch: int = 300) -> dict[str, bool]:
        """Whether each blob imports SwiftUI, read in bounded batches so the history scan never holds every blob's text
        at once (a full main history is thousands of files)."""
        out: dict[str, bool] = {}
        for i in range(0, len(specs), batch):
            out.update((spec, bool(SWIFTUI_IMPORT.search(text))) for spec, text in self._blobs(specs[i:i + batch]).items())
        return out

    def _blobs(self, specs: list[str]) -> dict[str, str]:
        proc = subprocess.run(["git", "-C", str(ROOT), "cat-file", "--batch"], input="\n".join(specs).encode() + b"\n",
                              capture_output=True)
        out, data, i = {}, proc.stdout, 0
        for spec in specs:
            nl = data.index(b"\n", i)
            header = data[i:nl].decode(errors="replace")
            i = nl + 1
            if header.endswith(" missing") or header.endswith(" ambiguous"):
                continue
            size = int(header.split()[2])
            out[spec] = data[i:i + size].decode("utf-8", errors="replace")
            i += size + 1
        return out

    def _required_twin_ahead(self, main: str) -> None:
        changed = git("diff", "--name-only", "--no-renames", main, "HEAD").splitlines()
        self.required_ahead = sorted(f for f in changed if TODAY_BUILDS.match(f) and not TWIN_ONLY.match(f))

    def _since_main(self, main: str) -> set[str]:
        # The commits in main:..HEAD: "is an ancestor of HEAD and not of main:" for every ported or twin-ahead line in one
        # rev-list, not two merge-base calls each.
        if getattr(self, "_since", None) is None:
            self._since = set(git("rev-list", "HEAD", f"^{main}").split())
        return self._since

    def _compare(self, main: str, twin_ahead: bool = True) -> None:
        since = self._since_main(main)
        for sha in self.required:
            if sha not in self.lines:
                self.problems.append(f"ledger has no line for main {sha[:9]} ({self.required[sha][0][:70]})")
        for sha, (status, detail) in self.lines.items():
            if sha not in self.required:
                self.notes.append(f"ledger line for {sha[:9]}, which touches no file the twin leaves out (kept)")
            if status == "ported" and detail not in since:
                self.problems.append(f"ledger: {sha[:9]} 'ported in {detail[:9]}': that is not a twin commit in this tree")
        if not twin_ahead:
            return
        for path in self.required_ahead:
            if path not in self.ahead:
                self.problems.append(f"ledger has no 'twin-ahead:' line for {path} (the twin changed it; main hasn't)")
        for path, sha in self.ahead.items():
            if path not in self.required_ahead:
                self.problems.append(f"ledger: 'twin-ahead: {sha[:9]} {path}': the file no longer differs from main "
                                     f"(drop the line)")
            elif sha not in since:
                self.problems.append(f"ledger: 'twin-ahead: {sha[:9]} {path}': that is not a twin commit in this tree")

    def _check_main_ahead(self, main: str) -> None:
        # A PR head merged ahead of main is a merge commit of that head; a reverted one stays reverted only while
        # nothing it brought in comes back through a later merged head (or main), unless the revert itself was undone.
        for n, pr, head, merge in self.main_ahead:
            parents = git("rev-list", "--parents", "-n", "1", merge, check=False).split()[1:]
            if head not in parents[1:] or not is_ancestor(merge, "HEAD"):
                self.problems.append(f"ledger line {n}: 'main-ahead: {pr} {head[:9]} merged in {merge[:9]}': "
                                     f"{merge[:9]} is not a merge of {head[:9]} in this tree")
            elif landed_in(head, main):
                how = "is in main" if is_ancestor(head, main) else "is in main by patch (landed rebased)"
                self.notes.append(f"main-ahead {pr} {head[:9]} {how}: drop the line once its landing is verified "
                                  f"(patch equivalence or the PR's landed commit)")
        for n, pr, head, picks in self.main_ahead_picked:
            where = f"ledger line {n}: 'main-ahead: {pr} {head[:9]} picked in ...'"
            here = self._exists(head)
            if not here:
                # A clone that has the picks but not the PR's branch (a bundle of this tree, checked with
                # --no-merges): the picks can't be traced to the head here, so the line is a note. With merges on (the
                # full check, before every push) a head this clone lacks is a problem: mistyped, made up, or
                # its branch not fetched. Either way each pick is still checked below.
                self.problems = [p for p in self.problems if p != f"ledger line {n}: no commit {head}"]
                if self.merges:
                    self.problems.append(f"{where}: {head[:9]} isn't in this clone: fetch its PR's branch or name the "
                                         f"right head (only a local --no-merges build may skip it)")
                else:
                    self.notes.append(f"{where}: {head[:9]} isn't in this clone; its picks weren't traced")
            sources = []
            for pick in picks:
                parents = git("rev-list", "--parents", "-n", "1", pick, check=False).split()[1:]
                if len(parents) != 1 or not is_ancestor(pick, "HEAD") or is_ancestor(pick, main):
                    self.problems.append(f"{where}: {pick[:9]} is not a twin commit (not a merge) in this tree")
                    continue
                # A source already in main (the PR landed by its own shas) is fine: the landed note below says so.
                m = PICKED_FROM.search(git("log", "-1", "--format=%B", pick))
                if not m or (here and not is_ancestor(m.group(1), head)):
                    self.problems.append(f"{where}: {pick[:9]} doesn't say it was picked from a commit of {head[:9]} "
                                         f"(`git cherry-pick -x`)")
                    continue
                self.picked_ok.add(pick)
                sources.append(m.group(1))
            if not here:
                continue
            if len(sources) != len(picks):
                continue
            if len(set(sources)) != len(sources):
                twice = next(c for c in sources if sources.count(c) > 1)
                self.problems.append(f"{where}: two picks are of the same commit {twice[:9]}")
                continue
            # The PR's own commits are the head's newest on its first-parent line (merges skipped): the picks' sources
            # must be exactly those, oldest first, so none is left out and none is out of order.
            own = git("rev-list", "--first-parent", "--no-merges", "-n", str(len(sources)), head).split()[::-1]
            own = [""] * (len(sources) - len(own)) + own  # a head with fewer commits of its own than picks
            if sources[-1] != own[-1]:
                self.problems.append(f"{where}: the last pick is of {sources[-1][:9]}, but {head[:9]}'s newest commit "
                                     f"(not a merge, on its first-parent line) is {own[-1][:9] or 'none'}: pick it too, or "
                                     f"name the right head")
            elif sources != own:
                gap = next(i for i in range(len(sources)) if sources[i] != own[i])
                self.problems.append(f"{where}: the picks' sources aren't {head[:9]}'s own commits in order: "
                                     f"{own[gap][:9] or 'nothing'} comes where {sources[gap][:9]} is (a pick left out, twice or "
                                     f"out of order; first-parent line, merges skipped)")
            elif all(self._picked_landed(c, main) for c in sources):
                self.notes.append(f"main-ahead {pr} {head[:9]}: its picked commits are in main by patch: drop the line "
                                  f"once its landing is verified")
        self._sweep_picks(main)
        later_heads = [head for _, _, head, _ in self.main_ahead] + [main]
        for n, pr, old, revert in self.main_ahead_reverted:
            where = f"ledger line {n}: 'main-ahead-reverted: {pr} {old[:9]} reverted in {revert[:9]}'"
            if not is_ancestor(revert, "HEAD"):
                self.problems.append(f"{where}: {revert[:9]} is not in this tree")
                continue
            m = re.search(r"This reverts commit ([0-9a-f]{40})", git("log", "-1", "--format=%B", revert))
            merge = m.group(1) if m else ""
            parents = git("rev-list", "--parents", "-n", "1", merge, check=False).split()[1:] if merge else []
            if len(parents) < 2 or not is_ancestor(old, merge) or is_ancestor(old, parents[0]):
                self.problems.append(f"{where}: {revert[:9]} is not git's revert of the merge that brought "
                                     f"{old[:9]} in (its message needs \"This reverts commit <that merge>\")")
                continue
            if self._revert_undone(revert, pr, old):
                continue
            brought = git("rev-list", old, f"^{parents[0]}").split()
            for later in later_heads:
                kept = git("rev-list", old, f"^{parents[0]}", f"^{later}").split()
                if len(kept) < len(brought):
                    back = next(c for c in brought if c not in set(kept))
                    what = "main:" if later == main else f"the later merged head {later[:9]}"
                    self.problems.append(
                        f"{where}: {back[:9]}, which merge {merge[:9]} brought in, is also in {what}, so its change "
                        f"stays reverted: revert the revert {revert[:9]} (or restore it by hand and add 'main-ahead-"
                        f"restored: {pr} {old[:9]} in <sha>'), reconcile, audit, then merge the new head")
                    break

    def _sweep_picks(self, main: str) -> None:
        # Every `git cherry-pick -x` in main..HEAD (not a merge) of a commit main lacks is named by a "picked in" line,
        # or by "picked-exempt: <sha>  # why". Not counted: a pick of a commit the twin itself has (picked between
        # twin branches), a pick that came in with a merged main-ahead head (that PR's line tracks it), a pick whose
        # patch is in main. A pick's source this clone lacks (a bundle of this tree has no PR branches) counts as lacked.
        named = self.picked_ok
        # A merged (or reverted) main-ahead head and its merge: a pick inside the head that the merge's first parent
        # lacks came in through that merge, not from the twin.
        heads = [(h, m) for _, _, h, m in self.main_ahead]
        for _, _, old, revert in self.main_ahead_reverted:
            r = re.search(r"This reverts commit ([0-9a-f]{40})", git("log", "-1", "--format=%B", revert, check=False))
            if r:
                heads.append((old, r.group(1)))
        out = git("log", "--no-merges", "--format=%H%x00%B%x01", f"{main}..HEAD", "--grep=cherry picked from commit",
                  check=False)
        found: set[str] = set()
        needs: set[str] = set()  # picks that still need a line: their source isn't in main or the twin
        for entry in out.split("\x01"):
            sha, _, body = entry.strip("\n").partition("\x00")
            if not sha:
                continue
            found.add(sha)
            sources = PICKED_FROM.findall(body)
            if not sources or all(self._exists(x) and (is_ancestor(x, main) or is_ancestor(x, "HEAD")) for x in sources):
                continue
            if any(self._exists(h) and is_ancestor(sha, h) and not is_ancestor(sha, f"{m}^1") for h, m in heads):
                continue
            marks = git("cherry", main, sha, f"{sha}^", check=False).splitlines()
            if marks and all(m.startswith("-") for m in marks):
                continue
            needs.add(sha)
            if sha in named or sha in self.picked_exempt:
                continue
            self.problems.append(f"{sha[:9]} ({git('log', '-1', '--format=%s', sha).strip()[:60]}) is a pick of "
                                 f"{sources[0][:9]}, which main lacks, and no 'main-ahead: <PR> <head> picked in ...' "
                                 f"line names it: add it to its PR's line, or 'picked-exempt: {sha[:9]}  # why'")
        for sha, (n, _) in self.picked_exempt.items():
            if sha in named:
                self.problems.append(f"ledger line {n}: 'picked-exempt: {sha[:9]}': a 'picked in' line names it "
                                     f"(drop the exemption)")
            elif sha not in found:
                self.problems.append(f"ledger line {n}: 'picked-exempt: {sha[:9]}' is not a `git cherry-pick -x` "
                                     f"commit (not a merge) in main..HEAD (drop the line)")
            elif sha not in needs:
                self.notes.append(f"ledger line {n}: 'picked-exempt: {sha[:9]}': the pick needs no line now (its source is in "
                                  f"main by sha or patch, or in the twin): drop the exemption")

    @staticmethod
    def _picked_landed(commit: str, main: str) -> bool:
        # One picked commit is in main: itself, or a commit with its patch (`git cherry` marks it "-").
        if is_ancestor(commit, main):
            return True
        marks = git("cherry", main, commit, f"{commit}^", check=False).splitlines()
        return bool(marks) and all(m.startswith("-") for m in marks)

    @staticmethod
    def _picks_landed(picks: list[str], main: str) -> bool:
        # A picked line's PR landed: every pick's source is in main (by sha or patch). The head itself may hold drafts
        # that never land, so it isn't asked. A pick this clone lacks, or one that doesn't say its source, isn't landed.
        for pick in picks:
            m = PICKED_FROM.search(git("log", "-1", "--format=%B", pick, check=False))
            if not m or not Ledger._picked_landed(m.group(1), main):
                return False
        return True

    def _revert_undone(self, revert: str, pr: str, old: str) -> bool:
        for _, rpr, rold, sha in self.main_ahead_restored:
            if rpr == pr and rold == old and is_ancestor(sha, "HEAD"):
                return True
        log = git("log", "--format=%B%x00", f"{revert}..HEAD")
        return f"This reverts commit {revert}" in log

    @property
    def pending(self) -> list[str]:
        return [sha for sha, (status, _) in self.lines.items() if status == "pending"]

    def summary(self) -> str:
        if self.skipped:
            return f"ledger: not checked ({self.skipped})"
        counts = {k: sum(1 for s, _ in self.lines.values() if s == k) for k in ("ported", "n/a", "pending")}
        if self.resident is not None:
            return (f"ledger (main-resident: {self.resident['how']}; the twin's base {self.resident['base'][:9]}): "
                    f"{len(self.required)} main commits need a line: {counts['ported']} ported, {counts['n/a']} n/a, "
                    f"{counts['pending']} pending; {len(self.required_twin)} AppKit-app commits: "
                    f"{sum(1 for k, _ in self.twin_side.values() if k == 'twin-only')} twin-only, "
                    f"{len(self.today_pending)} today-pending, "
                    f"{sum(1 for k, _ in self.twin_side.values() if k == 'today-ported')} today-ported")
        return (f"ledger: main {self.header.get('main', '?')[:9]}; {len(self.required)} main commits need a line: "
                f"{counts['ported']} ported, {counts['n/a']} n/a, {counts['pending']} pending; "
                f"{len(self.ahead)} twin-ahead files; {len(self.main_ahead) + len(self.main_ahead_picked)} main-ahead PR heads")

    def todo(self) -> list[str]:
        out = [f"{sha[:9]} pending  # {subject[:80]} ({', '.join(Path(f).name for f in files)[:120]})"
               for sha, (subject, files) in self.required.items() if sha not in self.lines]
        out += [f"twin-only {sha[:9]}: <why, or today-pending {sha[:9]}: <why>>  # {subject[:80]} "
                f"({', '.join(Path(f).name for f in files)[:120]})"
                for sha, (subject, files) in self.required_twin.items()
                if not self._is_port(sha) and sha not in self.twin_side]
        main = self.header.get("main", "HEAD")
        for path in self.required_ahead:
            if path not in self.ahead:
                last = git("log", "-1", "--format=%h", f"{main}..HEAD", "--", path, check=False).strip() or "?"
                out.append(f"twin-ahead: {last} {path}")
        return out


# The merge guard: every merge commit in `<ledger main:>..HEAD`, except the PRs' own history (an ancestor of a
# `main-ahead:` head), is compared with git's own recomputed clean merge of its two parents (`git merge-tree
# --write-tree`; criss-cross bases merged as git merges them), over every path the base(s), the parents, the merge and
# the recomputed merge disagree on. A path whose merged copy is git's clean merge passes. Every other path is an item:
# a conflict (its resolution read), a side's change dropped for the other side's copy, a hand edit inside the merge, a
# merge-only addition or deletion, a deleted file back. Each item fails until the ledger has `merge-note: <merge> <path>
#  # why`. A split file and its `+SwiftUI` / `+Twin` siblings are one item: a note on any of them covers it, and so does
# a `twin-ahead: <same merge> <path>` line. twin.yml is left to the source checks.
#
# The ledger's own lines, read two-sided: a merge whose ledger lacks a `main-ahead: <PR> …` line one of its parents'
# ledgers had (no line for that PR whose head is that head or holds it, no `main-ahead-reverted:` for it, its head not
# in that ledger's `main:`, as its head or by patch: `landed_in`) has dropped it. A merge-note on the ledger file does
# not cover that: it fails until today's ledger has the PR's line back (that head or a newer one holding it), it landed
# in today's `main:` (its head, or every commit of it by patch: a rebased landing), a `main-ahead-reverted: <PR> <that
# head> …` line names it, or `main-ahead-dropped: <PR> <head> in <merge>  # why` says it went on purpose (a squashed
# landing: "# landed as <sha>"). That line also covers a later merge that drops the same PR head again from a branch
# that forked before <merge> (it still carries the line; its merge keeps the drop), but not one from a branch that put
# the line back after <merge>. Results (a merge's items and its dropped lines) are cached per merge sha in the clone's
# git dir (a merge's content never changes, and neither does whether a head landed in that merge's own `main:`); the
# cache key carries MERGE_GUARD_VERSION, so a merge cached by an older guard is read again (v4: a rebased landing in
# the merge's own `main:` is no drop; v5: a merge's ledger reads 'main-ahead: <PR> <head> picked in …' lines as heads; v6: a dropped picked line
# carries its picks, and counts as landed when every pick's source is in main, not its head).

MERGE_GUARD_VERSION = 6
SPLIT_SUFFIX = re.compile(r"^(?P<stem>.+)\+(?:SwiftUI|Twin)\.swift$")
KIND_TEXT = {
    "conflict": "git's merge conflicts here; the resolution needs reading",
    "conflict-took-1": "git's merge conflicts here; the merge took parent 1's copy",
    "conflict-took-2": "git's merge conflicts here; the merge took parent 2's copy",
    "dropped-2": "the merge kept parent 1's copy; parent 2's change is not in it",
    "overwrite-1": "the merge took parent 2's copy; parent 1's change is not in it",
    "deleted": "the merge deleted it; git's merge keeps it",
    "resurrected": "a side deleted it; the merge brings it back",
    "added": "only the merge adds it",
    "merge-only-edit": "neither parent changed it; the merge did",
    "edited": "the merge differs from git's clean merge (a hand edit inside the merge)",
    "octopus": "more than two parents: not compared",
}


class MergeGuard:
    def __init__(self, ledger: Ledger, use_cache: bool = True) -> None:
        self.ledger = ledger
        self.problems: list[str] = []
        self.unread: list[tuple[str, dict]] = []  # (merge, item)
        self.noted = 0
        self.merges: list[str] = []
        self.from_cache = 0
        self.subjects: dict[str, str] = {}
        self.lines_dropped = 0  # main-ahead lines merges dropped (accounted for or not)
        self.unaccounted: list[tuple[str, dict]] = []  # (merge, dropped main-ahead line) with nothing saying why
        self._resolved: dict[str, str | None] = {}
        if not self._history_ok():
            return
        main = ledger.header["main"]
        skip_tips = [head for _, _, head, _ in ledger.main_ahead] + [old for _, _, old, _ in ledger.main_ahead_reverted]
        skip = set(git("rev-list", "--merges", *skip_tips, f"^{main}").split()) if skip_tips else set()
        listing = git("log", "--merges", "--format=%H %P%x01%s", f"{main}..HEAD").splitlines()
        cache_path = Path(git("rev-parse", "--git-common-dir").strip())
        if not cache_path.is_absolute():
            cache_path = ROOT / cache_path
        cache_path = cache_path / "twin-merge-guard.json"
        cache: dict = {}
        if use_cache and cache_path.exists():
            try:
                cache = json.loads(cache_path.read_text())
            except (OSError, ValueError):
                cache = {}
        prefix = f"{MERGE_GUARD_VERSION}/{git('version').strip()}:"
        fresh = False
        audits: dict[str, list[dict]] = {}
        drops: dict[str, list[dict]] = {}
        for entry in listing:
            shas, _, subject = entry.partition("\x01")
            merge, *parents = shas.split()
            if merge in skip:
                continue
            self.merges.append(merge)
            self.subjects[merge] = subject
            key = prefix + merge
            cached = cache.get(key)
            if isinstance(cached, dict) and "items" in cached and "dropped" in cached:
                audits[merge], drops[merge] = cached["items"], cached["dropped"]
                self.from_cache += 1
                continue
            try:
                audits[merge] = self._audit(merge, parents)
                drops[merge] = self._dropped_lines(merge, parents)
            except RuntimeError as e:
                self.problems.append(f"merge {merge[:9]}: {e}")
                continue
            cache[key] = {"items": audits[merge], "dropped": drops[merge]}
            fresh = True
        if use_cache and fresh:
            try:
                cache = {k: v for k, v in cache.items() if k.startswith(prefix)}  # older guard or git versions go
                cache_path.write_text(json.dumps(cache, sort_keys=True))
            except OSError:
                pass
        self._match(audits)
        self._match_dropped(drops)

    def _history_ok(self) -> bool:
        led = self.ledger
        why = None
        try:
            if git("rev-parse", "--is-shallow-repository").strip() == "true":
                why = "this clone is shallow (`git fetch --unshallow`)"
        except (RuntimeError, OSError) as e:
            why = f"no git history ({e})"
        if why is None and led.skipped == "no ledger in this checkout":
            return False   # public history has no ledger: nothing to guard
        if why is None and "main" not in led.header:
            why = "the ledger has no 'main:' line"
        if why is None and not Ledger._exists(led.header["main"]):
            why = f"this clone's history lacks the ledger's main {led.header['main'][:9]}"
        if why:
            self.problems.append(f"the merge guard needs the full history and cannot run: {why}. It never skips "
                                 f"silently; only for a local build that is not shared, pass --no-merges")
            return False
        return True

    @staticmethod
    def _tree(rev: str) -> dict[str, str]:
        out: dict[str, str] = {}
        for rec in git("ls-tree", "-r", "-z", "--full-tree", rev).split("\0"):
            if rec:
                meta, _, path = rec.partition("\t")
                mode, _, oid = meta.split(" ")
                out[path] = f"{mode} {oid}"
        return out

    def _audit(self, merge: str, parents: list[str]) -> list[dict]:
        if len(parents) != 2:
            return [{"key": "*", "paths": ["*"], "kinds": ["octopus"], "split": False}]
        p1, p2 = parents
        proc = subprocess.run(["git", "-C", str(ROOT), "merge-tree", "--write-tree", "-z", "--name-only",
                               "--no-messages", p1, p2], capture_output=True, text=True)
        if proc.returncode not in (0, 1):
            raise RuntimeError(f"git merge-tree {p1[:9]} {p2[:9]}: {proc.stderr.strip()}")
        fields = proc.stdout.split("\0")
        recomputed, conflicted = fields[0], {f for f in fields[1:] if f}
        bases = git("merge-base", "--all", p1, p2, check=False).split()
        trees = [self._tree(b) for b in bases] or [{}]
        t1, t2, tm, tr = (self._tree(x) for x in (p1, p2, merge, recomputed))
        paths = set(conflicted)
        for tb in trees:
            for other in (t1, t2, tm):
                paths |= {k for k in tb.keys() | other.keys() if tb.get(k) != other.get(k)}
        paths |= {k for k in tr.keys() | tm.keys() if tr.get(k) != tm.get(k)}
        paths.discard("twin.yml")
        items: dict[str, str] = {}
        for f in paths:
            b = [tb.get(f) for tb in trees]
            o1, o2, r, c = t1.get(f), t2.get(f), tm.get(f), tr.get(f)
            ch1, ch2 = any(o1 != x for x in b), any(o2 != x for x in b)
            if f in conflicted:
                items[f] = "conflict-took-1" if r == o1 else "conflict-took-2" if r == o2 else "conflict"
            elif r == c:
                continue
            elif r == o1 and ch2 and o1 != o2:
                items[f] = "dropped-2"
            elif r == o2 and ch1 and o1 != o2:
                items[f] = "overwrite-1"
            elif r is None:
                items[f] = "deleted"
            elif c is None:
                items[f] = "resurrected" if any(x is not None for x in b) and None in (o1, o2) else "added"
            elif not ch1 and not ch2:
                items[f] = "merge-only-edit"
            else:
                items[f] = "edited"
        # A split's halves are one item: X.swift with X+SwiftUI.swift beside it, and X+Twin.swift wherever it lives
        # (joined to today's X.swift or X+SwiftUI.swift when exactly one has its name).
        def today_key(f: str) -> str:
            d, _, name = f.rpartition("/")
            m = SPLIT_SUFFIX.match(name)
            if m and name.endswith("+SwiftUI.swift"):
                return f"{d}/{m['stem']}.swift" if d else f"{m['stem']}.swift"
            return f

        def group_key(f: str) -> str:
            m = SPLIT_SUFFIX.match(f.rpartition("/")[2])
            if not m or not f.endswith("+Twin.swift"):
                return today_key(f)
            names = (f"{m['stem']}.swift", f"{m['stem']}+SwiftUI.swift")
            keys = {today_key(p) for p in set(items) | set(tm) if p.rpartition("/")[2] in names
                    and p.startswith(("Sources/DewApp/", "Sources/DewCore/", "Sources/DewShared/"))}
            return keys.pop() if len(keys) == 1 else f
        groups: dict[str, dict] = {}
        for f in sorted(items):
            g = groups.setdefault(group_key(f), {"paths": [], "kinds": []})
            g["paths"].append(f)
            g["kinds"].append(items[f])
        out = []
        for key, g in sorted(groups.items()):
            sibling = key[:-len(".swift")] + "+SwiftUI.swift" if key.endswith(".swift") else ""
            split = len(g["paths"]) > 1 or any(SPLIT_SUFFIX.match(p.rpartition("/")[2]) for p in g["paths"]) \
                or sibling in tm
            out.append({"key": key, "paths": g["paths"], "kinds": g["kinds"], "split": split})
        return out

    def _resolve(self, sha: str) -> str | None:
        if sha not in self._resolved:
            out = subprocess.run(["git", "-C", str(ROOT), "rev-parse", "--verify", "--quiet", sha + "^{commit}"],
                                 capture_output=True, text=True)
            self._resolved[sha] = out.stdout.strip() if out.returncode == 0 else None
        return self._resolved[sha]

    def _ledger_at(self, text: str) -> tuple[str | None, list[tuple[str, str]], set[tuple[str, str]],
                                             dict[tuple[str, str], list[str]]]:
        # A ledger as one commit had it: its "main:", its main-ahead (PR, head) lines, its main-ahead-reverted
        # (PR, old head) lines and the picks of its "picked in" lines by (PR, head), shas made full (a sha this clone
        # lacks stays as written: it then matches nothing).
        main, ahead, reverted, picked = None, [], set(), {}
        for raw in text.splitlines():
            line = raw.strip()
            if m := HEADER_LINE.match(line):
                if m["key"] == "main":
                    main = self._resolve(m["sha"])
            elif m := MAIN_AHEAD_LINE.match(line) or MAIN_AHEAD_PICKED_LINE.match(line):
                key = (m["pr"].lstrip("#"), self._resolve(m["head"]) or m["head"])
                ahead.append(key)
                if "picks" in m.groupdict():
                    picked[key] = [self._resolve(p) or p for p in m["picks"].split(",")]
            elif m := MAIN_AHEAD_REVERTED_LINE.match(line):
                reverted.add((m["pr"].lstrip("#"), self._resolve(m["old"]) or m["old"]))
        return main, ahead, reverted, picked

    @staticmethod
    def _line_landed(d: dict, main: str) -> bool:
        # A dropped line's PR is in main: a picked line's picks all landed (its head may hold drafts that never
        # land), any other line's head landed (as its head or by patch).
        return Ledger._picks_landed(d["picks"], main) if d.get("picks") else landed_in(d["head"], main)

    @staticmethod
    def _holds(new: str, old: str) -> bool:
        return new == old or is_ancestor(old, new)

    def _dropped_lines(self, merge: str, parents: list[str]) -> list[dict]:
        # Every main-ahead line a parent's ledger had that the merge's ledger lost (no line for that PR whose head is
        # that head or holds it, not reverted there, not landed in that ledger's main:, as its head or by patch).
        path = rel(LEDGER)
        texts = self.ledger._blobs([f"{c}:{path}" for c in (merge, *parents)])
        main, ahead, reverted, _ = self._ledger_at(texts.get(f"{merge}:{path}", ""))
        out: list[dict] = []
        seen: set[tuple[str, str]] = set()
        for parent in parents:
            _, had, _, picked = self._ledger_at(texts.get(f"{parent}:{path}", ""))
            for pr, head in had:
                if (pr, head) in seen:
                    continue
                seen.add((pr, head))
                if any(p == pr and self._holds(h, head) for p, h in ahead) or (pr, head) in reverted:
                    continue
                d = {"pr": pr, "head": head, "parent": parent}
                if (pr, head) in picked:
                    d["picks"] = picked[(pr, head)]
                if main and self._line_landed(d, main):
                    continue
                out.append(d)
        return out

    def _match_dropped(self, drops: dict[str, list[dict]]) -> None:
        led = self.ledger
        main = led.header["main"]
        on_purpose = {(pr.lstrip("#"), head, merge): n for n, pr, head, merge in led.main_ahead_dropped}
        dropped_in: dict[tuple[str, str], list[str]] = {}
        for pr, head, merge in on_purpose:
            dropped_in.setdefault((pr, head), []).append(merge)
        used: set[tuple[str, str, str]] = set()
        back = [(pr.lstrip("#"), head) for _, pr, head, _ in [*led.main_ahead, *led.main_ahead_picked]]
        reverted = {(pr.lstrip("#"), old) for _, pr, old, _ in led.main_ahead_reverted}
        for merge in self.merges:
            for d in drops.get(merge, []):
                self.lines_dropped += 1
                key = (d["pr"], d["head"], merge)
                if key in on_purpose:
                    used.add(key)
                    continue
                # Dropped on purpose in an earlier merge this one holds; the side that still had the line forked
                # before that merge (a stale branch, not one that put the line back).
                if any(m != merge and is_ancestor(m, merge) and not is_ancestor(m, d["parent"])
                       for m in dropped_in.get((d["pr"], d["head"]), [])):
                    continue
                if any(p == d["pr"] and self._holds(h, d["head"]) for p, h in back):
                    continue
                if (d["pr"], d["head"]) in reverted or self._line_landed(d, main):
                    continue
                self.unaccounted.append((merge, d))
        in_scope = set(self.merges)
        for key, n in sorted(on_purpose.items(), key=lambda kv: kv[1]):
            if key in used:
                continue
            pr, head, merge = key
            where = f"ledger line {n}: 'main-ahead-dropped: {pr} {head[:9]} in {merge[:9]}'"
            if merge not in in_scope:
                self.problems.append(f"{where}: {merge[:9]} is not a merge the guard reads (not in main:..HEAD, or "
                                     f"inside a main-ahead PR)")
            else:
                self.problems.append(f"{where}: that merge dropped no main-ahead line for {pr} {head[:9]} (drop the "
                                     f"line)")

    def describe_dropped(self, merge: str, d: dict) -> str:
        return (f"merge {merge[:9]} ({self.subjects.get(merge, '')[:60]}): its {rel(LEDGER)} lacks 'main-ahead: "
                f"{d['pr']} {d['head'][:9]} …', which its parent {d['parent'][:9]} had (a merge-note on the ledger "
                f"does not cover it)")

    def _match(self, audits: dict[str, list[dict]]) -> None:
        led = self.ledger
        used: set[tuple[str, str]] = set()
        for merge in self.merges:
            for item in audits.get(merge, []):
                covered = False
                for p in item["paths"]:
                    if (merge, p) in led.merge_notes:
                        used.add((merge, p))
                        covered = True
                    if item["split"] and led.ahead.get(p) == merge:
                        covered = True
                if covered:
                    self.noted += 1
                else:
                    self.unread.append((merge, item))
        in_scope = set(self.merges)
        for (merge, path), (n, _) in sorted(led.merge_notes.items(), key=lambda kv: kv[1][0]):
            if (merge, path) in used:
                continue
            if merge not in in_scope:
                self.problems.append(f"ledger line {n}: 'merge-note: {merge[:9]} {path}': {merge[:9]} is not a merge "
                                     f"the guard reads (not in main:..HEAD, or inside a main-ahead PR)")
            else:
                self.problems.append(f"ledger line {n}: 'merge-note: {merge[:9]} {path}': the merge has no item at "
                                     f"that path (drop the line)")

    def summary(self) -> str:
        items = self.noted + len(self.unread)
        return (f"merges: {len(self.merges)} read ({self.from_cache} from the cache), {items} items: {self.noted} "
                f"noted, {len(self.unread)} unread; {self.lines_dropped} main-ahead lines dropped by merges: "
                f"{self.lines_dropped - len(self.unaccounted)} accounted for, {len(self.unaccounted)} not")

    def describe(self, merge: str, item: dict) -> str:
        parts = ", ".join(f"{p} ({KIND_TEXT.get(k, k)})" for p, k in zip(item["paths"], item["kinds"]))
        split = " [split: one item]" if item["split"] and len(item["paths"]) > 1 else ""
        return f"merge {merge[:9]} ({self.subjects.get(merge, '')[:60]}): {parts}{split}"

    def todo(self) -> list[str]:
        out = []
        for merge, item in self.unread:
            out.append(f"# {self.describe(merge, item)}")
            out.append(f"merge-note: {merge[:9]} {item['paths'][0]}  #")
        for merge, d in self.unaccounted:
            out.append(f"# {self.describe_dropped(merge, d)}: put the line back, or say why it went (landed under "
                       f"another sha, e.g. squashed: '# landed as <main sha>')")
            out.append(f"main-ahead-dropped: {d['pr']} {d['head'][:9]} in {merge[:9]}  #")
        return out


def pending_older_than(days: float, now: float | None = None) -> list[tuple[str, int, float, str]]:
    """The ledger's "pending" and "today-pending" lines committed more than `days` ago, oldest first: (sha, ledger line,
    the time the line went in: its commit's time, from `git blame` of the ledger as it is, and the kind: "pending", a
    main change the AppKit app lacks, or "today-pending", an AppKit-app change today's app lacks). A line not committed
    yet is new."""
    now = time.time() if now is None else now
    born: dict[int, float] = {}
    out = subprocess.run(["git", "-C", str(ROOT), "blame", "--line-porcelain", "--", rel(LEDGER)],
                         capture_output=True, text=True)
    times: dict[str, float] = {}
    commit, final = "", 0
    for line in out.stdout.splitlines():
        if m := re.match(r"^([0-9a-f]{40}) \d+ (\d+)", line):
            commit, final = m.group(1), int(m.group(2))
        elif line.startswith("committer-time "):
            times[commit] = float(line.split()[1])
        elif line.startswith("\t"):
            born[final] = times.get(commit, now)
    found = []
    for n, raw in enumerate(LEDGER.read_text().splitlines(), 1):
        m = LEDGER_LINE.match(raw.strip())
        t = TWIN_SIDE_LINE.match(raw.strip())
        if m and m["pending"]:
            sha, kind = m["sha"], "pending"
        elif t and t["kind"] == "today-pending":
            sha, kind = t["sha"], "today-pending"
        else:
            continue
        at = born.get(n, now) if out.returncode == 0 else now
        if now - at > days * 86400:
            found.append((sha, n, at, kind))
    return sorted(found, key=lambda x: x[2])


def resident_header() -> bool:
    """Whether the ledger says the twin is on main by its own "resident:" line (read without git)."""
    return LEDGER.exists() and any(HEADER_LINE.match(x.strip()) and x.strip().startswith("resident:")
                                   for x in LEDGER.read_text().splitlines())


def twin_on_main(main_ref: str | None) -> bool:
    """The cheap test `--lint` starts with: the ledger's "resident:" line, or main's ref holds the twin."""
    if not LEDGER.exists() or not (ROOT / TWIN_APP_DIR).is_dir():
        return False
    if resident_header():
        return True
    for ref in [main_ref] if main_ref else ["origin/main", "main"]:
        if subprocess.run(["git", "-C", str(ROOT), "rev-parse", "--verify", "--quiet", ref + "^{commit}"],
                          capture_output=True).returncode == 0:
            return subprocess.run(["git", "-C", str(ROOT), "cat-file", "-e", f"{ref}:{TWIN_APP_DIR}"],
                                  capture_output=True).returncode == 0
    return False


def lint_resident(main_ref: str | None) -> int:
    """`make lint`'s twin check. Today's main (no twin) and the twin's branch: nothing, exit 0. Once the twin is
    on main: twin.yml current, no twin file importing SwiftUI or Charts, no open type (the twin wouldn't link), and the
    ledger current in main-resident mode. 'pending' lines are allowed (the parity gate is --strict's)."""
    if not twin_on_main(main_ref):
        print("twin: not on main here: nothing to check")
        return 0
    plan = Plan()
    errors = []
    if not GENERATED.exists() or GENERATED.read_text() != plan.yaml():
        errors.append("twin.yml is stale (a Swift file added, renamed or removed, or its `import SwiftUI` changed): "
                      "run scripts/twin-sources.py and commit twin.yml")
    errors += [f"twin file imports SwiftUI: {rel(p)}" for p in plan.twin_imports_swiftui]
    errors += [f"Config/twin-waiting.txt names a file that doesn't exist: {p}" for p in plan.missing_waiting]
    if plan.open:
        errors.append(f"{len(plan.open)} open types (declared only by a file the twin leaves out, named by one it "
                      f"compiles; the twin wouldn't link): {', '.join(sorted(plan.open)[:8])}; see --report")
    ledger = Ledger(plan, main_ref, merges=False)
    print(ledger.summary())
    if ledger.skipped == "shallow clone":
        print("note: shallow clone: the ledger's history isn't checked here (a full clone checks it)")
    elif ledger.skipped:
        errors.append(f"the ledger can't be read here ({ledger.skipped}): the twin is on main, so its ledger is checked")
    elif ledger.resident is None:
        errors.append("the twin is on main, but the ledger didn't read so (add 'resident: <sha>')")
    errors += ledger.problems
    missing = ledger.todo()
    for e in errors:
        print(f"error: {e}", file=sys.stderr)
    if missing:
        print("error: a commit that changes a file the AppKit twin leaves out needs its line in "
              f"{rel(LEDGER)} ('<sha> ported in <twin sha>', '<sha> n/a: <why>' or '<sha> pending'), and one that "
              "changes the AppKit app ('twin-only <sha>: <why>' or 'today-pending <sha>: <why>', unless a 'ported in' "
              "line names it):", file=sys.stderr)
        for line in missing:
            print(f"  {line}", file=sys.stderr)
    return 1 if errors else 0


def list_old_pending(spec: str) -> int:
    m = re.fullmatch(r"\s*(\d+(?:\.\d+)?)\s*d?\s*", spec)
    if not m:
        print(f"error: --pending-older-than takes days ('7' or '7d'), not {spec!r}", file=sys.stderr)
        return 2
    days = float(m.group(1))
    if not LEDGER.exists():
        print("no ledger: nothing pending")
        return 0
    found = pending_older_than(days)
    for sha, n, at, kind in found:
        subject = git("log", "-1", "--format=%s", sha, check=False).strip()[:80]
        who = "the AppKit app lacks it" if kind == "pending" else "today's app lacks it"
        print(f"{sha} {kind} since {time.strftime('%Y-%m-%d %H:%M UTC', time.gmtime(at))} "
              f"({(time.time() - at) / 86400:.0f} d; ledger line {n}; {who})  # {subject}")
    print(f"{len(found)} 'pending' / 'today-pending' lines older than {m.group(1)} d "
          f"({sum(1 for f in found if f[3] == 'pending')} pending, "
          f"{sum(1 for f in found if f[3] == 'today-pending')} today-pending)")
    return 1 if found else 0


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--check", action="store_true")
    ap.add_argument("--strict", action="store_true")
    ap.add_argument("--report", action="store_true")
    ap.add_argument("--ledger", action="store_true")
    ap.add_argument("--publishable", action="store_true")
    ap.add_argument("--main", help="main's ref in this clone, for the ledger (default: origin/main, else main)")
    ap.add_argument("--merges", action=argparse.BooleanOptionalAction, default=True,
                    help="--check also runs the merge guard over every merge in <ledger main:>..HEAD (default on; "
                         "--no-merges only for a local build that is not shared)")
    ap.add_argument("--no-merge-cache", action="store_true", help="recompute every merge (ignore the cache)")
    ap.add_argument("--lint", action="store_true",
                    help="`make lint`'s check (scripts/lint.py): nothing unless the twin lives on main; there, --check "
                         "in main-resident mode, open types failing too, 'pending' not")
    ap.add_argument("--pending-older-than", metavar="DAYS",
                    help="list the ledger's 'pending' lines that went in more than DAYS ago ('7' or '7d'); exit 1 when "
                         "there is one (for a daily check)")
    args = ap.parse_args()
    if args.lint:
        return lint_resident(args.main)
    if args.pending_older_than is not None:
        return list_old_pending(args.pending_older_than)
    plan = Plan()
    text = plan.yaml()

    if args.ledger or args.publishable:
        ledger = Ledger(plan, args.main, args.merges)
        print(ledger.summary())
        for p in ledger.problems:
            print(f"  problem: {p}")
        for n in ledger.notes:
            print(f"  note: {n}")
        if args.ledger:
            for line in ledger.todo():
                print(line)
            if args.merges and not ledger.skipped and ledger.resident is None:
                guard = MergeGuard(ledger, use_cache=not args.no_merge_cache)
                print(guard.summary())
                for p in guard.problems:
                    print(f"  problem: {p}")
                for line in guard.todo():
                    print(line)
        if args.publishable:
            ok = (not ledger.skipped and not ledger.problems and not ledger.pending and not ledger.ahead
                  and not (ledger.resident is not None and ledger.today_pending)
                  and not ledger.main_ahead and not ledger.main_ahead_picked)
            if not ok:
                print("error: no twin-against-today number may be published: the ledger must have no problem, no "
                      "'pending', no 'twin-ahead' and no 'main-ahead' line ", file=sys.stderr)
            return 0 if ok else 1
        return 0

    args.check = args.check or args.strict
    if args.report or args.check:
        lines_gone = sum(len(p.read_text(errors="replace").splitlines()) for p in plan.core_excluded + plan.app_excluded)
        print(f"excluded: {len(plan.core_excluded)} DewCore/DewShared + {len(plan.app_excluded)} DewApp files, "
              f"{lines_gone} lines; twin files: {len(plan.twin_files)}")
        print(f"open types (declared only by excluded files, named by compiled files): {len(plan.open)} in "
              f"{len({f for fs in plan.open.values() for f in fs})} files")
        if args.report:
            for t in sorted(plan.open, key=lambda t: (-len(plan.open[t]), t)):
                users = plan.open[t]
                print(f"  {t}  (in {rel(plan.open_declared_in[t])}) ← {len(users)}: "
                      + ", ".join(rel(u) for u in users[:6]) + (" …" if len(users) > 6 else ""))
    if args.check:
        ok = True
        if not GENERATED.exists() or GENERATED.read_text() != text:
            print("error: twin.yml is stale: run scripts/twin-sources.py", file=sys.stderr)
            ok = False
        for p in plan.twin_imports_swiftui:
            print(f"error: twin file imports SwiftUI: {rel(p)}", file=sys.stderr)
            ok = False
        for p in plan.missing_waiting:
            print(f"error: Config/twin-waiting.txt names a file that doesn't exist: {p}", file=sys.stderr)
            ok = False
        if plan.open and args.strict:
            print(f"error: {len(plan.open)} open types; see --report", file=sys.stderr)
            ok = False
        ledger = Ledger(plan, args.main, args.merges)
        print(ledger.summary())
        for n in ledger.notes:
            if not n.startswith("ledger line for"):
                print(f"note: {n}")
        for p in ledger.problems:
            print(f"error: {p}", file=sys.stderr)
            ok = False
        if ledger.problems:
            print("error: the ledger is not current; `scripts/twin-sources.py --ledger` lists what it lacks",
                  file=sys.stderr)
        if ledger.resident is not None and args.merges:
            print("merges: the merge guard is the branch's: not run on main (main-resident)")
        elif args.merges:
            started = time.monotonic()
            guard = MergeGuard(ledger, use_cache=not args.no_merge_cache)
            print(f"{guard.summary()}; {time.monotonic() - started:.1f} s")
            for p in guard.problems:
                print(f"error: {p}", file=sys.stderr)
                ok = False
            for merge, item in guard.unread:
                print(f"error: {guard.describe(merge, item)}: read it, then add 'merge-note: {merge[:9]} "
                      f"{item['paths'][0]}  # why' (what was kept, or where it went)", file=sys.stderr)
                ok = False
            for merge, d in guard.unaccounted:
                print(f"error: {guard.describe_dropped(merge, d)}, and it is not in main: by its head or by patch: "
                      f"put the line back in the ledger; if it landed under another sha (squashed, or edited on "
                      f"landing), add 'main-ahead-dropped: {d['pr']} {d['head'][:9]} in {merge[:9]}  # landed as "
                      f"<main sha>'; if it was reverted or dropped on purpose, the same line with '# why'",
                      file=sys.stderr)
                ok = False
        if args.strict and ledger.pending:
            print(f"error: {len(ledger.pending)} main commits are 'pending' in the ledger (the parity gate)",
                  file=sys.stderr)
            ok = False
        if args.strict and ledger.resident is not None and ledger.today_pending:
            print(f"error: {len(ledger.today_pending)} AppKit-app commits are 'today-pending' in the ledger (the parity "
                  f"gate)", file=sys.stderr)
            ok = False
        return 0 if ok else 1
    if not args.report:
        GENERATED.write_text(text)
        print(f"wrote {rel(GENERATED)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
