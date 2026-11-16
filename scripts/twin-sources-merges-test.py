#!/usr/bin/env python3
"""Self-test of twin-sources.py's merge guard (--check --merges), the PR lines and the guard's check
that no merge drops a main-ahead line without a word.

Builds throwaway repos in a temp dir, each with a copy of twin-sources.py and a ledger, and runs --check in them.
Plain Python 3 and git (2.38+ for `git merge-tree --write-tree`). Run: python3 scripts/twin-sources-merges-test.py
"""
from __future__ import annotations

import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

SCRIPT = Path(__file__).resolve().parent / "twin-sources.py"


class Repo:
    def __init__(self, root: Path) -> None:
        self.root = root
        root.mkdir(parents=True)
        self.git("init", "-q", "-b", "main")
        (root / "scripts").mkdir()
        shutil.copy(SCRIPT, root / "scripts" / "twin-sources.py")
        (root / "Config").mkdir()
        self.write("lib/a.txt", "".join(f"a{i}\n" for i in range(20)))
        self.write("lib/b.txt", "b\n")
        self.write("lib/c.txt", "c\n")
        self.run_script()  # writes twin.yml
        self.commit_all("main: start")
        self.fork = self.sha("HEAD")
        self.ledger_extra: list[str] = []
        self.write_ledger()
        self.git("checkout", "-q", "-b", "twin")
        self.commit_all("twin: ledger")

    def git(self, *args: str, check: bool = True) -> str:
        p = subprocess.run(["git", "-C", str(self.root), "-c", "user.name=t", "-c", "user.email=t@t", *args],
                           capture_output=True, text=True)
        if check and p.returncode != 0:
            raise RuntimeError(f"git {' '.join(args)}: {p.stderr}")
        return p.stdout

    def sha(self, rev: str) -> str:
        return self.git("rev-parse", rev).strip()

    def write(self, path: str, text: str) -> None:
        f = self.root / path
        f.parent.mkdir(parents=True, exist_ok=True)
        f.write_text(text)

    def edit_line(self, path: str, old: str, new: str) -> None:
        f = self.root / path
        f.write_text(f.read_text().replace(old, new, 1))

    def commit_all(self, msg: str) -> str:
        self.git("add", "-A")
        self.git("commit", "-q", "-m", msg)
        return self.sha("HEAD")

    def write_ledger(self) -> None:
        lines = [f"fork: {self.fork}", f"main: {getattr(self, 'ledger_main', self.fork)}", *self.ledger_extra]
        self.write("Config/twin-main-ledger.txt", "\n".join(lines) + "\n")

    def add_ledger(self, *lines: str) -> None:
        self.ledger_extra.extend(lines)
        self.write_ledger()
        self.commit_all("ledger")

    def merge(self, branch: str, *opts: str) -> str:
        self.git("merge", "-q", "--no-ff", "--no-edit", *opts, branch)
        return self.sha("HEAD")

    def run_script(self, *args: str) -> tuple[int, str]:
        p = subprocess.run([sys.executable, str(self.root / "scripts" / "twin-sources.py"), *args],
                           capture_output=True, text=True)
        return p.returncode, p.stdout + p.stderr

    def check(self) -> tuple[int, str]:
        return self.run_script("--check", "--no-merge-cache")


FAILED: list[str] = []


def expect(name: str, repo: Repo, ok: bool, contains: str = "", args: tuple[str, ...] = ()) -> None:
    rc, out = repo.run_script(*args) if args else repo.check()
    good = (rc == 0) == ok and contains in out
    summary = next((line for line in out.splitlines() if line.startswith("merges: ")), "")
    print(f"{'ok  ' if good else 'FAIL'} {name} (exit {rc}; {summary.split(';')[0] or 'no guard summary'})")
    if not good:
        FAILED.append(name)
        print("     " + out.replace("\n", "\n     "))


def branch_from(repo: Repo, name: str, start: str) -> None:
    repo.git("checkout", "-q", "-b", name, start)


def test_clean(tmp: Path) -> None:
    r = Repo(tmp / "clean")
    branch_from(r, "x", "twin")
    r.edit_line("lib/a.txt", "a1\n", "a1 x\n")
    r.commit_all("x")
    r.git("checkout", "-q", "twin")
    r.edit_line("lib/a.txt", "a15\n", "a15 twin\n")
    r.commit_all("twin edit")
    r.merge("x")
    expect("clean merge passes", r, True, "0 unread")


def test_overwrite(tmp: Path) -> None:
    r = Repo(tmp / "overwrite")
    branch_from(r, "x", "twin")
    r.edit_line("lib/b.txt", "b\n", "b x\n")
    r.commit_all("x")
    r.git("checkout", "-q", "twin")
    r.edit_line("lib/a.txt", "a3\n", "a3 twin\n")
    r.commit_all("twin edit")
    r.merge("x", "-s", "ours")  # the twin's copy of lib/b.txt over x's change
    expect("overwrite fails", r, False, "lib/b.txt (the merge kept parent 1's copy; parent 2's change is not in it)")


def test_conflict_and_note(tmp: Path) -> None:
    r = Repo(tmp / "conflict")
    branch_from(r, "x", "twin")
    r.edit_line("lib/a.txt", "a5\n", "a5 x\n")
    r.commit_all("x")
    r.git("checkout", "-q", "twin")
    r.edit_line("lib/a.txt", "a5\n", "a5 twin\n")
    r.commit_all("twin edit")
    r.git("merge", "-q", "--no-ff", "x", check=False)
    r.edit_line("lib/a.txt", "<<<<<<< HEAD\na5 twin\n=======\na5 x\n>>>>>>> x\n", "a5 twin x\n")
    m = r.commit_all("merge x (conflict resolved)")
    expect("resolved conflict fails without a note", r, False, "git's merge conflicts here")
    r.add_ledger(f"merge-note: {m[:9]} lib/a.txt  # both sides' a5 kept")
    expect("resolved conflict passes with a note", r, True, "0 unread")


def test_merge_only_edit(tmp: Path) -> None:
    r = Repo(tmp / "merge-only")
    branch_from(r, "x", "twin")
    r.edit_line("lib/a.txt", "a1\n", "a1 x\n")
    r.commit_all("x")
    r.git("checkout", "-q", "twin")
    r.merge("x")
    r.edit_line("lib/c.txt", "c\n", "c edited inside the merge\n")
    r.git("add", "-A")
    r.git("commit", "-q", "--amend", "--no-edit")
    m = r.sha("HEAD")
    expect("merge-only edit fails without a note", r, False, "lib/c.txt (neither parent changed it; the merge did)")
    r.add_ledger(f"merge-note: {m[:9]} lib/c.txt  # c's new wording, named in the merge message")
    expect("merge-only edit passes with a note", r, True, "0 unread")
    r.add_ledger(f"merge-note: {m[:9]} lib/b.txt  # nothing here")
    expect("a note on a path with no item fails", r, False, "the merge has no item at that path")


def test_criss_cross(tmp: Path) -> None:
    r = Repo(tmp / "criss-cross")
    branch_from(r, "x", "twin")
    r.edit_line("lib/a.txt", "a1\n", "a1 x\n")
    x1 = r.commit_all("x1")
    r.git("checkout", "-q", "twin")
    r.edit_line("lib/a.txt", "a18\n", "a18 twin\n")
    t1 = r.commit_all("twin1")
    r.merge(x1)  # twin <- x1
    r.edit_line("lib/b.txt", "b\n", "b twin\n")
    r.commit_all("twin2")
    r.git("checkout", "-q", "x")
    r.merge(t1)  # x <- twin1: two merge bases (x1, twin1) from here on
    r.edit_line("lib/c.txt", "c\n", "c x\n")
    r.commit_all("x2")
    r.git("checkout", "-q", "twin")
    bases = r.git("merge-base", "--all", "twin", "x").split()
    assert len(bases) == 2, bases
    r.merge("x")
    expect("criss-cross clean merge passes", r, True, "0 unread")


def test_t1_rebase(tmp: Path) -> None:
    r = Repo(tmp / "t1")
    branch_from(r, "pr", r.fork)
    r.write("pr/a.txt", "a\n")
    r.commit_all("PR commit a")
    r.write("pr/b.txt", "b\n")
    b = r.commit_all("PR commit b")
    r.git("checkout", "-q", "twin")
    m1 = r.merge("pr")
    r.add_ledger(f"main-ahead: 7 {b[:9]} merged in {m1[:9]}")
    expect("PR head merged passes --check", r, True, "1 main-ahead PR heads")
    rc, out = r.run_script("--publishable")
    good = rc == 1 and "main-ahead" in out
    print(f"{'ok  ' if good else 'FAIL'} main-ahead blocks --publishable (exit {rc})")
    if not good:
        FAILED.append("publishable")
        print(out)
    # The PR amends b: the new head b2 still holds a.
    r.git("checkout", "-q", "pr")
    r.git("rm", "-q", "pr/b.txt")
    r.write("pr/b2.txt", "b amended\n")
    r.git("add", "-A")
    r.git("commit", "-q", "--amend", "-m", "PR commit b, amended")
    b2 = r.sha("HEAD")
    r.git("checkout", "-q", "twin")
    r.git("revert", "--no-edit", "-m", "1", m1)
    revert = r.sha("HEAD")
    m2 = r.merge("pr")
    r.ledger_extra = [f"main-ahead: 7 {b2[:9]} merged in {m2[:9]}",
                      f"main-ahead-reverted: 7 {b[:9]} reverted in {revert[:9]}"]
    r.write_ledger()
    r.commit_all("ledger: PR 7 rebased")
    assert not (r.root / "pr/a.txt").exists()  # what the rule is for: a is lost
    expect("revert + merge of the new head fails (commit a stays reverted)", r, False, "is also in the later merged head")
    r.git("revert", "--no-edit", revert)  # revert the revert: a (and old b) back
    r.git("rm", "-q", "pr/b.txt")  # reconcile: the old b is replaced by b2
    r.commit_all("reconcile PR 7: the old b gives way to b2")
    expect("revert of the revert passes", r, True, "0 unread")


def test_main_ahead_picked(tmp: Path) -> None:
    # PR 7's head holds a draft under its own commit: only its own commit is picked (`git cherry-pick -x`), no merge.
    r = Repo(tmp / "picked")
    branch_from(r, "pr", r.fork)
    r.write("pr/draft.txt", "draft\n")
    r.commit_all("draft PR under 7")
    r.write("pr/own.txt", "own\n")
    head = r.commit_all("PR 7's own commit")
    r.git("checkout", "-q", "twin")
    r.git("cherry-pick", "-x", head)
    pick = r.sha("HEAD")
    r.add_ledger(f"main-ahead: 7 {head[:9]} picked in {pick[:9]}  # PR 7's own commit, not the draft")
    expect("picked: a PR's own commits picked without a merge pass --check", r, True, "1 main-ahead PR heads")
    rc, out = r.run_script("--publishable")
    good = rc == 1 and "main-ahead" in out
    print(f"{'ok  ' if good else 'FAIL'} picked: main-ahead (picked) blocks --publishable (exit {rc})")
    if not good:
        FAILED.append("picked publishable")
        print(out)
    # A pick that doesn't say where it came from fails.
    r.write("lib/c.txt", "c twin\n")
    plain = r.commit_all("twin edit, not a pick")
    r.ledger_extra = [f"main-ahead: 7 {head[:9]} picked in {pick[:9]},{plain[:9]}"]
    r.write_ledger()
    r.commit_all("ledger: a wrong pick")
    expect("picked: a commit that is no pick of the head fails", r, False, "doesn't say it was picked from a commit of")
    r.ledger_extra = [f"main-ahead: 7 {head[:9]} picked in {pick[:9]}"]
    r.write_ledger()
    r.commit_all("ledger: the pick alone")
    # A merge that drops the picked line fails like one that drops a merged head's line.
    branch_from(r, "drop", "twin")
    r.ledger_extra = []
    r.write_ledger()
    r.commit_all("ledger without PR 7")
    r.git("checkout", "-q", "twin")
    r.write("lib/b.txt", "b twin\n")
    r.commit_all("twin edit")
    r.merge("drop")
    expect("picked: a merge that drops the picked line fails", r, False, f"lacks 'main-ahead: 7 {head[:9]}")
    # PR 7 lands without the draft under it (rebased off it): its own commit is in main by patch, its head is not.
    # The dropped picked line is accounted for by its picks' sources, not by the head (which holds the draft).
    r.git("checkout", "-q", "main")
    r.git("cherry-pick", head)
    landed = r.sha("HEAD")
    r.git("checkout", "-q", "twin")
    r.merge("main")
    r.ledger_main = landed
    r.write_ledger()
    r.commit_all("ledger: main with PR 7's own commit, not its draft")
    expect("picked: a dropped picked line whose picks all landed (its head's draft didn't) is accounted for", r, True,
           "1 accounted for, 0 not")


def picked_setup(tmp: Path, name: str) -> tuple[Repo, list[str], list[str]]:
    # PR 7 holds a draft under its own commits a, b, c; each is picked onto the twin (`git cherry-pick -x`), no merge.
    r = Repo(tmp / name)
    branch_from(r, "pr", r.fork)
    r.write("pr/draft.txt", "draft\n")
    r.commit_all("draft PR under 7")
    own = []
    for x in "abc":
        r.write(f"pr/{x}.txt", f"{x}\n")
        own.append(r.commit_all(f"PR 7 commit {x}"))
    r.git("checkout", "-q", "twin")
    picks = []
    for c in own:
        r.git("cherry-pick", "-x", c)
        picks.append(r.sha("HEAD"))
    return r, own, picks


def set_picked(r: Repo, head: str, picks: list[str], *extra: str) -> None:
    r.ledger_extra = [f"main-ahead: 7 {head[:9]} picked in {','.join(p[:9] for p in picks)}", *extra]
    r.write_ledger()
    r.commit_all("ledger: PR 7's picks")


def test_main_ahead_picked_complete(tmp: Path) -> None:
    r, own, (pa, pb, pc) = picked_setup(tmp, "picked-complete")
    head = own[-1]
    set_picked(r, head, [pa, pb, pc])
    expect("picked: all of the PR's own commits, in order, pass", r, True, "1 main-ahead PR heads")
    set_picked(r, head, [pa, pc])
    expect("picked: a commit left out between two picks fails", r, False,
           f"{own[1][:9]} comes where {own[0][:9]} is")
    set_picked(r, head, [pa, pb])
    expect("picked: the head's newest commit left out fails", r, False,
           f"the last pick is of {own[1][:9]}, but {head[:9]}'s newest commit")
    set_picked(r, head, [pb, pa, pc])
    expect("picked: picks out of order fail", r, False, "aren't")
    set_picked(r, head, [pa, pa, pc])
    expect("picked: the same commit picked twice fails", r, False, f"two picks are of the same commit {own[0][:9]}")
    # A merge between the PR's own commits (main merged into the PR) is skipped on its first-parent line.
    r.git("checkout", "-q", "main")
    r.write("main/m.txt", "m\n")
    r.commit_all("main: m")
    r.git("checkout", "-q", "pr")
    r.merge("main")
    r.write("pr/d.txt", "d\n")
    d = r.commit_all("PR 7 commit d")
    r.git("checkout", "-q", "twin")
    r.git("cherry-pick", "-x", d)
    pd = r.sha("HEAD")
    set_picked(r, d, [pa, pb, pc, pd])
    expect("picked: a merge inside the PR is skipped on its first-parent line", r, True, "1 main-ahead PR heads")


def test_main_ahead_picked_landed(tmp: Path) -> None:
    # PR 7 lands on main by its own shas (main merges its head): the picked line gets the "drop the line" note.
    r, own, picks = picked_setup(tmp, "picked-landed")
    set_picked(r, own[-1], picks)
    r.git("checkout", "-q", "main")
    landed = r.merge("pr")
    r.git("checkout", "-q", "twin")
    r.merge("main")
    r.ledger_main = landed
    set_picked(r, own[-1], picks)
    expect("picked landed: main merged the head: a note to drop the line, no problem", r, True,
           "its picked commits are in main by patch: drop the line")


def test_picked_missing_head(tmp: Path) -> None:
    # A picked line whose head this clone lacks (made up, mistyped, or its branch not fetched): a problem with merges
    # on (the full check), a note on a local --no-merges build; each pick is still checked either way.
    r, own, picks = picked_setup(tmp, "picked-missing-head")
    set_picked(r, "deadbeef0", picks)
    expect("missing head: a made-up head with merges on fails", r, False,
           "deadbeef0 isn't in this clone: fetch its PR's branch")
    expect("missing head: the same with --no-merges is a note", r, True,
           "deadbeef0 isn't in this clone; its picks weren't traced", args=("--check", "--no-merges"))
    r.write("lib/c.txt", "c twin\n")
    plain = r.commit_all("twin edit, not a pick")
    set_picked(r, "deadbeef0", [*picks, plain])
    expect("missing head: with --no-merges a pick that doesn't say where it came from still fails", r, False,
           f"{plain[:9]} doesn't say it was picked from", args=("--check", "--no-merges"))
    set_picked(r, "deadbeef0", [*picks[:2], r.fork])
    expect("missing head: with --no-merges a pick in main fails, and its unnamed real pick is swept", r, False,
           f"{picks[2][:9]} (PR 7 commit c) is a pick of", args=("--check", "--no-merges"))


def test_picked_exempt_landed(tmp: Path) -> None:
    # The side branch lands on main: the twin's exempted pick of it needs no line any more.
    r = Repo(tmp / "exempt-landed")
    branch_from(r, "t2", r.fork)
    r.write("t2/x.txt", "x\n")
    x = r.commit_all("a side branch's test fix, for main")
    r.git("checkout", "-q", "twin")
    r.git("cherry-pick", "-x", x)
    px = r.sha("HEAD")
    r.add_ledger(f"picked-exempt: {px[:9]}  # a side branch's test pick, not a PR yet")
    expect("exempt landed: the exemption passes while main lacks the source", r, True, "")
    rc, out = r.check()
    if "drop the exemption" in out:
        FAILED.append("exempt landed: early note")
        print("FAIL exempt landed: a note before the source landed\n     " + out.replace("\n", "\n     "))
    r.git("checkout", "-q", "main")
    landed = r.merge("t2")
    r.git("checkout", "-q", "twin")
    r.merge("main")
    r.ledger_main = landed
    r.write_ledger()
    r.commit_all("ledger: main with the side branch's fix")
    expect("exempt landed: once the source is in main, a note to drop the exemption", r, True,
           f"'picked-exempt: {px[:9]}': the pick needs no line now")


def test_picked_sweep_head_on_twin(tmp: Path) -> None:
    # A merged main-ahead head based on twin history holds the twin's own earlier picks: they didn't come in through
    # that merge (its first parent has them), so the sweep still counts them.
    r = Repo(tmp / "sweep-head-on-twin")
    branch_from(r, "t2", r.fork)
    r.write("t2/x.txt", "x\n")
    x = r.commit_all("a side branch's test fix, for main")
    r.git("checkout", "-q", "twin")
    r.git("cherry-pick", "-x", x)
    px = r.sha("HEAD")
    branch_from(r, "pr10", "twin")
    r.write("pr10/a.txt", "a\n")
    h10 = r.commit_all("PR 10, based on the twin")
    r.git("checkout", "-q", "twin")
    r.write("lib/b.txt", "b twin\n")
    r.commit_all("twin edit")
    m10 = r.merge("pr10")
    r.add_ledger(f"main-ahead: 10 {h10[:9]} merged in {m10[:9]}")
    expect("sweep: a twin pick under a main-ahead head based on the twin is still swept", r, False,
           f"{px[:9]} (a side branch's test fix, for main) is a pick of {x[:9]}")


def test_picked_sweep(tmp: Path) -> None:
    r, own, (pa, pb, pc) = picked_setup(tmp, "picked-sweep")
    set_picked(r, own[-1], [pa, pb, pc])
    # A pick of another branch's commit (main lacks it) that no picked line names fails.
    branch_from(r, "t2", r.fork)
    r.write("t2/x.txt", "x\n")
    x = r.commit_all("a side branch's test fix, for main")
    r.git("checkout", "-q", "twin")
    r.git("cherry-pick", "-x", x)
    px = r.sha("HEAD")
    expect("sweep: an unnamed pick of a commit main lacks fails", r, False,
           f"{px[:9]} (a side branch's test fix, for main) is a pick of {x[:9]}")
    set_picked(r, own[-1], [pa, pb, pc], f"picked-exempt: {px[:9]}  # a side branch's test pick, not a PR yet")
    expect("sweep: the same pick passes with a picked-exempt line", r, True, "1 main-ahead PR heads")
    set_picked(r, own[-1], [pa, pc], f"picked-exempt: {px[:9]}  # a side branch's test pick, not a PR yet")
    expect("sweep: a PR pick left off its line fails", r, False,
           f"{pb[:9]} (PR 7 commit b) is a pick of {own[1][:9]}")
    set_picked(r, own[-1], [pa, pb, pc], f"picked-exempt: {px[:9]}  # why", f"picked-exempt: {pa[:9]}  # stale")
    expect("sweep: a picked-exempt line on a pick a picked line names fails", r, False,
           f"'picked-exempt: {pa[:9]}': a 'picked in' line names it")
    set_picked(r, own[-1], [pa, pb, pc], f"picked-exempt: {px[:9]}  # why", f"picked-exempt: {r.fork[:9]}  # no pick")
    expect("sweep: a picked-exempt line on a commit that is no pick fails", r, False,
           f"'picked-exempt: {r.fork[:9]}' is not a `git cherry-pick -x` commit")
    set_picked(r, own[-1], [pa, pb, pc], f"picked-exempt: {px[:9]}  # why")
    # A pick between twin branches (its source is in the twin) and a pick that came in with a merged main-ahead head
    # need no line.
    branch_from(r, "w", "twin")
    r.write("w/y.txt", "y\n")
    y = r.commit_all("twin worker commit")
    r.git("checkout", "-q", "twin")
    r.git("cherry-pick", "-x", y)
    r.merge("w")
    branch_from(r, "pr9", r.fork)
    r.git("cherry-pick", "-x", x)  # PR 9 carries its own pick of that commit
    r.write("pr9/z.txt", "z\n")
    h9 = r.commit_all("PR 9 commit")
    r.git("checkout", "-q", "twin")
    m9 = r.merge("pr9")
    set_picked(r, own[-1], [pa, pb, pc], f"picked-exempt: {px[:9]}  # why", f"main-ahead: 9 {h9[:9]} merged in {m9[:9]}")
    expect("sweep: picks between twin branches and inside a merged main-ahead head need no line", r, True,
           "2 main-ahead PR heads")
    # A clone without PR branches (a bundle of this tree): the picked line's head isn't there; its picks are named, so
    # the sweep passes, and the line is a note, not a problem.
    clone = tmp / "picked-sweep-clone"
    subprocess.run(["git", "clone", "-q", "--no-local", "--single-branch", "--branch", "twin", str(r.root), str(clone)],
                   check=True, capture_output=True)
    p = subprocess.run([sys.executable, "-I", str(clone / "scripts" / "twin-sources.py"), "--check", "--no-merges"],
                       capture_output=True, text=True)
    out = p.stdout + p.stderr
    good = p.returncode == 0 and f"{own[-1][:9]} isn't in this clone; its picks weren't traced" in out
    print(f"{'ok  ' if good else 'FAIL'} sweep: a clone without the PR's branch passes, the picked line noted (exit "
          f"{p.returncode})")
    if not good:
        FAILED.append("sweep clone")
        print("     " + out.replace("\n", "\n     "))
    p = subprocess.run([sys.executable, "-I", str(clone / "scripts" / "twin-sources.py"), "--check", "--no-merge-cache"],
                       capture_output=True, text=True)
    out = p.stdout + p.stderr
    good = p.returncode == 1 and f"{own[-1][:9]} isn't in this clone: fetch its PR's branch" in out
    print(f"{'ok  ' if good else 'FAIL'} sweep: the same clone with merges on fails on the picked line (exit "
          f"{p.returncode})")
    if not good:
        FAILED.append("sweep clone merges")
        print("     " + out.replace("\n", "\n     "))


def test_shallow(tmp: Path) -> None:
    r = Repo(tmp / "full")
    branch_from(r, "x", "twin")
    r.edit_line("lib/a.txt", "a1\n", "a1 x\n")
    r.commit_all("x")
    r.git("checkout", "-q", "twin")
    r.merge("x")
    shallow = tmp / "shallow"
    subprocess.run(["git", "clone", "-q", "--depth", "1", "--branch", "twin", f"file://{r.root}", str(shallow)],
                   check=True, capture_output=True)
    s = Repo.__new__(Repo)
    s.root = shallow
    expect("a shallow clone fails (no silent skip)", s, False, "the merge guard needs the full history")


def test_dropped_second_parent(tmp: Path) -> None:
    # Main makes a file the twin compiled import SwiftUI; main comes in through a thread's branch merged as the
    # second parent. The dropped-files check must still run (against the twin's side of that merge) and catch it.
    r = Repo(tmp / "dropped")
    r.git("checkout", "-q", "main")
    r.write("Sources/DewApp/A.swift", "import Foundation\nstruct A {}\n")
    m1 = r.commit_all("main: A")
    r.git("checkout", "-q", "twin")
    r.merge("main")
    r.run_script()
    r.ledger_main, r.ledger_extra = m1, [f"{m1[:9]} n/a: test"]
    r.write_ledger()
    r.commit_all("twin: twin.yml and ledger after main A")
    expect("direct merge of main passes", r, True, "0 unread")
    r.git("checkout", "-q", "main")
    r.edit_line("Sources/DewApp/A.swift", "import Foundation\n", "import SwiftUI\n")
    m2 = r.commit_all("main: A imports SwiftUI")
    branch_from(r, "thread", "twin")
    r.merge("main")
    r.run_script()
    r.ledger_main, r.ledger_extra = m2, [f"{m1[:9]} n/a: test", f"{m2[:9]} n/a: test"]
    r.write_ledger()
    r.commit_all("thread: twin.yml and ledger after main's SwiftUI A")
    r.git("checkout", "-q", "twin")
    r.merge("thread")
    expect("main through a second parent: a dropped file fails", r, False,
           "Sources/DewApp/A.swift was compiled by the twin before the merge of main")
    r.add_ledger("excluded: Sources/DewApp/A.swift  # test: SwiftUI now, the twin has its own")
    expect("main through a second parent: an excluded: line passes", r, True, "came in through")


def dropped_setup(tmp: Path, name: str) -> tuple[Repo, str, str, str]:
    # PR 7's head merged into the twin with its main-ahead line; then a merge of another branch whose ledger
    # resolution loses that line (and carries a merge-note on the ledger, as the real share-21 and glass merges did).
    r = Repo(tmp / name)
    branch_from(r, "pr", r.fork)
    r.write("pr/a.txt", "a\n")
    head = r.commit_all("PR 7 commit a")
    branch_from(r, "share", "twin")
    r.edit_line("lib/c.txt", "c\n", "c share\n")
    r.commit_all("share: c")
    r.git("checkout", "-q", "twin")
    m1 = r.merge("pr")
    r.add_ledger(f"main-ahead: 7 {head[:9]} merged in {m1[:9]}  # PR 7, not landed")
    expect(f"{name}: PR head and its line pass", r, True, "0 main-ahead lines dropped")
    r.git("merge", "-q", "--no-ff", "--no-commit", "share")
    line = r.ledger_extra.pop()
    r.write_ledger()
    m2 = r.commit_all("merge share (its ledger side taken)")
    r.add_ledger(f"merge-note: {m2[:9]} Config/twin-main-ledger.txt  # union of both sides")
    return r, head, m2, line  # the line a restore puts back


def test_main_ahead_dropped(tmp: Path) -> None:
    r, head, m2, line = dropped_setup(tmp, "ahead-dropped")
    restore = [line, *r.ledger_extra]
    expect("a merge that drops a main-ahead line fails (a merge-note on the ledger doesn't cover it)", r, False,
           f"lacks 'main-ahead: 7 {head[:9]}")
    rc, out = r.run_script("--ledger", "--no-merge-cache")
    good = f"main-ahead-dropped: 7 {head[:9]} in {m2[:9]}  #" in out
    print(f"{'ok  ' if good else 'FAIL'} --ledger lists the main-ahead-dropped line to fill in")
    if not good:
        FAILED.append("ledger todo")
        print(out)
    r.add_ledger(f"main-ahead-dropped: 7 {head[:9]} in {m2[:9]}  # PR 7 closed; its change is kept as the twin's own")
    expect("a main-ahead-dropped line passes", r, True, "1 accounted for, 0 not")
    r.ledger_extra = restore
    r.write_ledger()
    r.commit_all("ledger: PR 7's line back")
    expect("the line back in today's ledger passes", r, True, "1 accounted for, 0 not")
    r.add_ledger(f"main-ahead-dropped: 7 {head[:9]} in {r.fork[:9]}  # wrong merge")
    expect("a main-ahead-dropped line naming no such drop fails", r, False, "is not a merge the guard reads")


def test_main_ahead_dropped_stale_branch(tmp: Path) -> None:
    # PR 7's line dropped on purpose in m2; a branch that forked before m2 (it still has the line) merges later and
    # keeps the drop: m2's main-ahead-dropped line covers it. A branch that put the line back after m2 is a new drop.
    r, head, m2, line = dropped_setup(tmp, "ahead-stale")
    r.add_ledger(f"main-ahead-dropped: 7 {head[:9]} in {m2[:9]}  # PR 7 closed; its change is kept as the twin's own")
    branch_from(r, "stale", f"{m2}^1")
    r.edit_line("lib/b.txt", "b\n", "b stale\n")
    r.commit_all("stale: b")
    r.git("checkout", "-q", "twin")
    r.merge("stale")  # git's clean merge takes the twin's ledger: the drop is kept
    expect("stale branch: m2's main-ahead-dropped line covers a later merge of a branch forked before m2", r, True,
           "2 accounted for, 0 not")
    branch_from(r, "readd", "twin")
    r.ledger_extra.append(line)
    r.write_ledger()
    r.commit_all("readd: PR 7's line back")
    r.git("checkout", "-q", "twin")
    r.git("merge", "-q", "--no-ff", "--no-commit", "readd")
    r.git("checkout", "HEAD", "--", "Config/twin-main-ledger.txt")
    r.ledger_extra.pop()
    m4 = r.commit_all("merge readd (the twin's ledger side taken)")
    r.add_ledger(f"merge-note: {m4[:9]} Config/twin-main-ledger.txt  # the twin's side")
    expect("stale branch: a branch that put the line back after m2 and loses it again fails", r, False,
           f"merge {m4[:9]} (merge readd (the twin's ledger side taken)): its Config/twin-main-ledger.txt lacks")


def test_main_ahead_dropped_landed(tmp: Path) -> None:
    r, head, _, _ = dropped_setup(tmp, "ahead-landed")
    expect("landed: fails while PR 7 is not in main:", r, False, f"lacks 'main-ahead: 7 {head[:9]}")
    r.git("checkout", "-q", "main")
    r.merge("pr")  # PR 7 lands
    landed = r.sha("HEAD")
    r.git("checkout", "-q", "twin")
    r.merge("main")
    r.ledger_main = landed
    r.write_ledger()
    r.commit_all("ledger: main with PR 7")
    expect("landed: passes once PR 7's head is in main:", r, True, "1 accounted for, 0 not")


def land_rebased(r: Repo, head: str) -> str:
    # PR 7 lands the worker way: rebased onto a main that moved on (other shas, same patches), fast-forwarded.
    r.git("checkout", "-q", "main")
    r.write("main/x.txt", "x\n")
    r.commit_all("main: x")
    base = r.git("merge-base", head, "main").strip()
    for c in r.git("rev-list", "--reverse", f"{base}..{head}").split():
        r.git("cherry-pick", c)
    landed = r.sha("HEAD")
    assert subprocess.run(["git", "-C", str(r.root), "merge-base", "--is-ancestor", head, landed]).returncode == 1
    r.git("checkout", "-q", "twin")
    return landed


def test_main_ahead_dropped_rebased(tmp: Path) -> None:
    # A drop of PR 7's line, then PR 7 lands rebased: today's main: holds its patches, not its head.
    r, head, m2, _ = dropped_setup(tmp, "ahead-rebased")
    expect("rebased: the drop fails while PR 7 is not landed, and the error names the 'landed as' line", r, False,
           f"main-ahead-dropped: 7 {head[:9]} in {m2[:9]}  # landed as <main sha>")
    landed = land_rebased(r, head)
    r.merge("main")
    r.ledger_main = landed
    r.write_ledger()
    r.commit_all("ledger: main with PR 7 rebased")
    expect("rebased: passes once PR 7's patches are all in main:", r, True, "1 accounted for, 0 not")
    # Only part of it landed: a PR 7 commit main lacks keeps the drop failing.
    r.git("checkout", "-q", "pr")
    r.write("pr/b.txt", "b\n")
    head2 = r.commit_all("PR 7 commit b, not landed")
    r.git("checkout", "-q", "twin")
    r.merge("pr")
    r.add_ledger(f"main-ahead: 7 {head2[:9]} merged in {r.sha('HEAD~1')[:9]}")
    branch_from(r, "share2", "twin~1")
    r.edit_line("lib/b.txt", "b\n", "b share2\n")
    r.commit_all("share2: b")
    r.git("checkout", "-q", "twin")
    r.git("merge", "-q", "--no-ff", "--no-commit", "share2")
    r.ledger_extra.pop()
    r.write_ledger()
    m3 = r.commit_all("merge share2 (its ledger side taken)")
    r.add_ledger(f"merge-note: {m3[:9]} Config/twin-main-ledger.txt  # share2's side")
    expect("rebased: a head with a commit main lacks still fails", r, False, f"lacks 'main-ahead: 7 {head2[:9]}")


def test_main_ahead_landed_rebased_share(tmp: Path) -> None:
    # A side branch moves main: past PR 7's rebased landing and drops PR 7's line; the twin still carries it.
    # The share merge's own ledger has PR 7 landed (by patch): no drop at all.
    r = Repo(tmp / "ahead-rebased-share")
    branch_from(r, "pr", r.fork)
    r.write("pr/a.txt", "a\n")
    head = r.commit_all("PR 7 commit a")
    r.git("checkout", "-q", "twin")
    m1 = r.merge("pr")
    r.add_ledger(f"main-ahead: 7 {head[:9]} merged in {m1[:9]}")
    landed = land_rebased(r, head)
    branch_from(r, "share", "twin")
    r.merge("main")
    r.ledger_main, r.ledger_extra = landed, []
    r.write_ledger()
    r.commit_all("share: main with PR 7 landed; PR 7's line goes")
    r.git("checkout", "-q", "twin")
    r.merge("share")
    expect("rebased share: the share merge drops no line (PR 7 landed by patch in its main:)", r, True,
           "0 main-ahead lines dropped by merges")


def test_main_ahead_dropped_cache(tmp: Path) -> None:
    import json
    r, head, _, _ = dropped_setup(tmp, "ahead-cache")
    # A cache written before this rule: the old guard's key, and the old shape (a bare item list) under any key.
    gitver = subprocess.run(["git", "version"], capture_output=True, text=True).stdout.strip()
    merges = r.git("log", "--merges", "--format=%H", f"{r.fork}..HEAD").split()
    cache = {}
    import re
    version = int(re.search(r"^MERGE_GUARD_VERSION = (\d+)$", SCRIPT.read_text(), re.M).group(1))
    for m in merges:
        for v in range(2, version + 1):  # older keys, and the bare list even under today's key
            cache[f"{v}/{gitver}:{m}"] = []
    (r.root / ".git" / "twin-merge-guard.json").write_text(json.dumps(cache))
    expect("cache: a merge cached before the rule is read again and fails", r, False, "(0 from the cache)",
           args=("--check",))
    expect("cache: the same merge from the new cache still fails", r, False, f"({len(merges)} from the cache)",
           args=("--check",))
    rc, out = r.run_script("--check")
    good = f"lacks 'main-ahead: 7 {head[:9]}" in out
    print(f"{'ok  ' if good else 'FAIL'} cache: the drop is named from the cache too")
    if not good:
        FAILED.append("cache names the drop")
        print(out)


def main() -> int:
    with tempfile.TemporaryDirectory(prefix="twin-merges-test-") as d:
        tmp = Path(d)
        for t in (test_clean, test_overwrite, test_conflict_and_note, test_merge_only_edit, test_criss_cross,
                  test_t1_rebase, test_main_ahead_picked, test_main_ahead_picked_complete, test_main_ahead_picked_landed,
                  test_picked_sweep, test_picked_missing_head, test_picked_exempt_landed,
                  test_picked_sweep_head_on_twin, test_shallow, test_dropped_second_parent, test_main_ahead_dropped,
                  test_main_ahead_dropped_stale_branch, test_main_ahead_dropped_landed, test_main_ahead_dropped_rebased,
                  test_main_ahead_landed_rebased_share, test_main_ahead_dropped_cache):
            t(tmp)
    print(f"{'FAILED: ' + ', '.join(FAILED) if FAILED else 'all passed'}")
    return 1 if FAILED else 0


if __name__ == "__main__":
    sys.exit(main())
