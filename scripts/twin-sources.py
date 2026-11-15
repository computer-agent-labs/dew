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
  --publishable  fails unless a twin-against-today's-app number may be published (no "pending", no "twin-ahead").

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
import re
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
            names = re.compile(r"\b(" + "|".join(sorted(map(re.escape, candidates), key=len, reverse=True)) + r")\b")
            for p in self.compiled:
                code = code_of(p)
                own = set(ANY_DECL.findall(code))
                for t in set(names.findall(code)) - own:
                    self.open.setdefault(t, []).append(p)
        self.open_declared_in = {t: candidates[t] for t in self.open}

    def yaml(self) -> str:
        def excludes(base: str, files: list[Path], indent: str) -> str:
            out = [f'{indent}  - "{Path(rel(f)).relative_to(base).as_posix()}"' for f in files if rel(f).startswith(base + "/")]
            return "\n".join(out) if out else f"{indent}  []"

        return f"""# Generated by scripts/twin-sources.py from project.yml and the source tree; do not edit.
# The AppKit twin: today's targets and settings (project.yml, included), with only the sources of DewCore and Dew
# replaced: today's files minus every file that imports SwiftUI or Charts ({len(self.core_excluded)} in DewCore,
# {len(self.app_excluded)} in Dew, Config/twin-waiting.txt included), plus Sources/DewTwinCore and Sources/DewTwin.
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
    sources:REPLACE:
      - path: Sources/DewApp
        excludes:
{excludes("Sources/DewApp", self.app_excluded, "          ")}
      - path: {TWIN_APP_DIR}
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
HEADER_LINE = re.compile(r"^(?P<key>fork|main):\s+(?P<sha>[0-9a-f]{7,40})\s*(?:#.*)?$")


def git(*args: str, check: bool = True, stdin: str | None = None) -> str:
    out = subprocess.run(["git", "-C", str(ROOT), *args], capture_output=True, text=True, input=stdin)
    if check and out.returncode != 0:
        raise RuntimeError(f"git {' '.join(args)}: {out.stderr.strip()}")
    return out.stdout


def is_ancestor(a: str, b: str) -> bool:
    return subprocess.run(["git", "-C", str(ROOT), "merge-base", "--is-ancestor", a, b], capture_output=True).returncode == 0


class Ledger:
    """The ledger file read against the tree's history. `problems` fail --check; `pending` and `ahead` are counted."""

    def __init__(self, plan: Plan, main_ref: str | None) -> None:
        self.problems: list[str] = []
        self.notes: list[str] = []
        self.skipped: str | None = None
        self.header: dict[str, str] = {}
        self.lines: dict[str, tuple[str, str]] = {}  # main sha (full) -> (status, detail)
        self.ahead: dict[str, str] = {}  # path -> twin sha
        self.required: dict[str, tuple[str, list[str]]] = {}  # main sha -> (subject, left-out files)
        self.required_ahead: list[str] = []
        self.excluded: dict[str, str] = {}  # path -> why (a file the twin leaves out on purpose since a merge)
        self.plan = plan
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
        self._check_merged_main(main, main_ref)
        self._check_dropped(main)
        self._required(plan, fork, main)
        self._required_twin_ahead(main)
        self._compare(main)

    def _read(self) -> None:
        for n, raw in enumerate(LEDGER.read_text().splitlines(), 1):
            line = raw.strip()
            if not line or line.startswith("#"):
                continue
            if m := HEADER_LINE.match(line):
                self.header[m["key"]] = self._full(m["sha"], n)
            elif m := EXCLUDED_LINE.match(line):
                self.excluded[m["path"]] = m["why"]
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
                self.problems.append(f"ledger line {n} is not 'sha ported in sha', 'sha n/a: why', 'sha pending' or "
                                     f"'twin-ahead: sha path': {raw!r}")

    def _full(self, sha: str, n: int) -> str:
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
        merge = None
        for line in git("rev-list", "--first-parent", "--merges", "--parents", "HEAD").splitlines():
            parts = line.split()
            if main in parts[2:]:
                merge = parts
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

    def _required(self, plan: Plan, fork: str, main: str) -> None:
        # A main commit (not a merge: its content is its commits') that touches a DewCore, DewShared or DewApp Swift
        # file that imports SwiftUI or Charts in main's own version (its parent's, for a delete), or that the twin
        # leaves out now (twin-waiting included): the twin may need a hand port.
        left_out_now = {rel(p) for p in plan.core_excluded + plan.app_excluded}
        roots = tuple(d + "/" for d in CORE_DIRS + APP_DIRS)
        log = git("log", "--no-merges", "--reverse", "--format=%x00%H%x01%s", "--name-only", f"{fork}..{main}")
        commits: list[tuple[str, str, list[str]]] = []
        for chunk in log.split("\0")[1:]:
            head, _, names = chunk.partition("\n")
            sha, _, subject = head.partition("\x01")
            files = [f for f in names.splitlines() if f.endswith(".swift") and f.startswith(roots)]
            if files:
                commits.append((sha, subject, files))
        queries = [f"{sha}:{f}\n{sha}^:{f}" for sha, _, files in commits for f in files]
        blobs = self._blobs([q for pair in queries for q in pair.split("\n")])
        for sha, subject, files in commits:
            hits = []
            for f in files:
                text = blobs.get(f"{sha}:{f}")
                if text is None:
                    text = blobs.get(f"{sha}^:{f}", "")
                if f in left_out_now or SWIFTUI_IMPORT.search(text):
                    hits.append(f)
            if hits:
                self.required[sha] = (subject, hits)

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

    def _compare(self, main: str) -> None:
        for sha in self.required:
            if sha not in self.lines:
                self.problems.append(f"ledger has no line for main {sha[:9]} ({self.required[sha][0][:70]})")
        for sha, (status, detail) in self.lines.items():
            if sha not in self.required:
                self.notes.append(f"ledger line for {sha[:9]}, which touches no file the twin leaves out (kept)")
            if status == "ported" and (not is_ancestor(detail, "HEAD") or is_ancestor(detail, main)):
                self.problems.append(f"ledger: {sha[:9]} 'ported in {detail[:9]}': that is not a twin commit in this tree")
        for path in self.required_ahead:
            if path not in self.ahead:
                self.problems.append(f"ledger has no 'twin-ahead:' line for {path} (the twin changed it; main hasn't)")
        for path, sha in self.ahead.items():
            if path not in self.required_ahead:
                self.problems.append(f"ledger: 'twin-ahead: {sha[:9]} {path}': the file no longer differs from main "
                                     f"(drop the line)")
            elif not is_ancestor(sha, "HEAD") or is_ancestor(sha, main):
                self.problems.append(f"ledger: 'twin-ahead: {sha[:9]} {path}': that is not a twin commit in this tree")

    @property
    def pending(self) -> list[str]:
        return [sha for sha, (status, _) in self.lines.items() if status == "pending"]

    def summary(self) -> str:
        if self.skipped:
            return f"ledger: not checked ({self.skipped})"
        counts = {k: sum(1 for s, _ in self.lines.values() if s == k) for k in ("ported", "n/a", "pending")}
        return (f"ledger: main {self.header.get('main', '?')[:9]}; {len(self.required)} main commits need a line: "
                f"{counts['ported']} ported, {counts['n/a']} n/a, {counts['pending']} pending; "
                f"{len(self.ahead)} twin-ahead files")

    def todo(self) -> list[str]:
        out = [f"{sha[:9]} pending  # {subject[:80]} ({', '.join(Path(f).name for f in files)[:120]})"
               for sha, (subject, files) in self.required.items() if sha not in self.lines]
        main = self.header.get("main", "HEAD")
        for path in self.required_ahead:
            if path not in self.ahead:
                last = git("log", "-1", "--format=%h", f"{main}..HEAD", "--", path, check=False).strip() or "?"
                out.append(f"twin-ahead: {last} {path}")
        return out


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--check", action="store_true")
    ap.add_argument("--strict", action="store_true")
    ap.add_argument("--report", action="store_true")
    ap.add_argument("--ledger", action="store_true")
    ap.add_argument("--publishable", action="store_true")
    ap.add_argument("--main", help="main's ref in this clone, for the ledger (default: origin/main, else main)")
    args = ap.parse_args()
    plan = Plan()
    text = plan.yaml()

    if args.ledger or args.publishable:
        ledger = Ledger(plan, args.main)
        print(ledger.summary())
        for p in ledger.problems:
            print(f"  problem: {p}")
        for n in ledger.notes:
            print(f"  note: {n}")
        if args.ledger:
            for line in ledger.todo():
                print(line)
        if args.publishable:
            ok = not ledger.skipped and not ledger.problems and not ledger.pending and not ledger.ahead
            if not ok:
                print("error: no twin-against-today number may be published: the ledger must have no problem, no "
                      "'pending' and no 'twin-ahead' line", file=sys.stderr)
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
        ledger = Ledger(plan, args.main)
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
        if args.strict and ledger.pending:
            print(f"error: {len(ledger.pending)} main commits are 'pending' in the ledger (the parity gate)",
                  file=sys.stderr)
            ok = False
        return 0 if ok else 1
    if not args.report:
        GENERATED.write_text(text)
        print(f"wrote {rel(GENERATED)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
