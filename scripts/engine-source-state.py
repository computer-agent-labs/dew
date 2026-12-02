#!/usr/bin/env python3
"""Records the exact source state of the CEF/Chromium tree an engine dist is built from, and accounts for its changes.
Read-only on the tree.

Usage: scripts/engine-source-state.py <chromium src> [--official] [--record OUT] <patch>...
       scripts/engine-source-state.py <chromium src> --patches-only [--official] <patch>...
       scripts/engine-source-state.py <chromium src> --applied-count <patch>...

Record (--record OUT, written as SOURCE-STATE.diff into every dist): the HEAD of chromium/src and of every git
repository nested under it (gclient's own list, .gclient_entries, plus cef; a directory walk when that file is
missing), then, in path order, each repository's full `git diff HEAD` and its untracked files as new-file diffs, with
fixed options (a/ b/ prefixes, no colour, no external diff or textconv, no renames, binary diffs) whatever the user's
git config says. One `git status` per repository finds its HEAD and changes; repositories are read 8 at a time. Its
SHA-256 goes in the dist's manifest, so the manifest describes what was compiled, listed patches or not. (Git-ignored
files aren't in it; official builds also record every file the build compiled, scripts/engine-source-inputs.py.)

Check (`applied_prefix`): the files the listed patches touch must hold exactly the list, in list order. Patches may stack
(a later one edits lines an earlier one added), so nothing is reversed: on a temp copy of those files as they were before
Dew's patches (their repository's HEAD, plus CEF's own patches where they touch them, applied as CEF does), the list is
replayed one patch at a time, and the tree's files must equal the result after the last one. Equal to the result after
an earlier one: only that many are in the tree, an ERROR. Equal to none: a patch applied twice or a change outside the
listed patches, a WARNING, or an ERROR with --official. A patch that doesn't replay is a broken patch set, an ERROR.
--patches-only runs just this check and records nothing; --applied-count prints how many of the listed patches the tree
holds (build-codec-cef.sh applies the rest; exit 1 when they match no point, 2 for a broken or unsupported set). Not
supported, so refused by name: git copy patches, a patch that turns a directory into a file or back, a Dew patch
touching a CEF-renamed path, and two listed patches with the same file name (a pending update of a top-level patch
listed beside the patch it replaces: the caller lists one of them, build-codec-cef.sh --pending the update). A changed
or untracked file that no listed patch and no CEF patch CEF applies (cef/patch/patch.cfg, its paths by git's parser)
touches is a WARNING, or an ERROR with --official: a release engine must be fully accounted for. That part is
file-level on purpose; the record has every line.
Exit 1 on an error."""
import ast
import concurrent.futures
import hashlib
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

DIFF = ["-c", "diff.mnemonicPrefix=false", "-c", "diff.noprefix=false", "-c", "core.quotePath=false"]
DIFF_OPTIONS = ["--src-prefix=a/", "--dst-prefix=b/", "--no-color", "--no-ext-diff", "--no-textconv", "--no-renames",
                "--binary"]


def git(repo, *args, check=True):
    result = subprocess.run(["git", "-C", str(repo), *args], capture_output=True)
    if check and result.returncode != 0:
        raise SystemExit(f"git {' '.join(args)} failed in {repo}: {result.stderr.decode(errors='replace').strip()}")
    return result


def repositories(src):
    """Paths (relative to src, '.' first) of chromium/src and every git repository nested under it, sorted."""
    entries = src.parent / ".gclient_entries"
    repos = {"."}
    if entries.is_file():
        scope = {}
        exec(compile(entries.read_text(), str(entries), "exec"), {}, scope)
        names = [name[len("src/"):] for name in scope.get("entries", {}) if name.startswith("src/")]
        repos |= {name for name in names + ["cef"] if (src / name / ".git").exists()}
    else:
        found = subprocess.run(["find", ".", "-path", "./out", "-prune", "-o", "-name", ".git", "-print", "-prune"],
                               cwd=src, capture_output=True, text=True, check=True).stdout.split("\n")
        repos |= {str(Path(line).parent) for line in found if line.strip()}
    return sorted(repos, key=lambda r: (r != ".", r))


def read_repo(src, repo, nested):
    """(HEAD, changes as diff text, changed paths relative to src) for one repository."""
    prefix = "" if repo == "." else repo + "/"
    status = git(src / repo, "status", "--porcelain=v2", "--branch", "--untracked-files=all", "-z").stdout.decode(
        errors="surrogateescape").split("\0")
    head, tracked, untracked = "", [], []
    fields = iter(status)
    for entry in fields:
        if entry.startswith("# branch.oid "):
            head = entry.split()[-1]
        elif entry.startswith(("1 ", "u ")):
            tracked.append(entry.split(" ", 8 if entry[0] == "1" else 10)[-1])
        elif entry.startswith("2 "):   # renamed: "2 … path" then the original path
            tracked.append(entry.split(" ", 9)[-1]); tracked.append(next(fields))
        elif entry.startswith("? ") and (prefix + entry[2:]).rstrip("/") not in nested:
            untracked.append(entry[2:])
    text = b""
    if tracked:
        text += git(src / repo, *DIFF, "diff", "HEAD", *DIFF_OPTIONS).stdout
    for name in sorted(untracked):
        text += git(src / repo, *DIFF, "diff", "--no-index", *DIFF_OPTIONS, "/dev/null", name, check=False).stdout
    return head, text.decode("utf-8", errors="surrogateescape"), {prefix + n for n in tracked + untracked}


def numstat(src, patch, strip):
    """(every path a patch touches, git's --summary lines, the paths only one direction names), by git's own parser:
    `git apply --numstat -z` names a rename's new side forward and its old side in reverse, so both sides count, and so
    do binary, mode-only, empty-file and quoted-path changes. Only the diffs count: a commit message line such as "copy
    from x" isn't read. The last set holds both sides of every rename or copy."""
    names, summary, sides = set(), "", []
    for direction in ([], ["--reverse"]):
        result = git(src, "apply", *direction, "--numstat", "-z", "--summary", strip, str(Path(patch).resolve()),
                     check=False)
        if result.returncode != 0:
            raise ValueError(f"{Path(patch).name}: git can't read it: {result.stderr.decode(errors='replace').strip()}")
        *records, tail = result.stdout.decode(errors="surrogateescape").split("\0")   # the summary follows the records
        sides.append({record.split("\t", 2)[2] for record in records})
        names |= sides[-1]
        summary = summary if direction else tail
    return names, summary, sides[0] ^ sides[1]


def moves(summary):
    """Whether git's --summary lines hold a rename or a copy."""
    return any(line.startswith((" rename ", " copy ")) for line in summary.splitlines())


def patch_paths(src, patch, strip="-p1"):
    """Every path a listed patch touches (`numstat`). Raises ValueError for a copy (git's summary says " copy a => b")
    and for a path that is absolute or holds a `..` part: nothing outside the tree is read."""
    names, summary, _ = numstat(src, patch, strip)
    if any(line.startswith(" copy ") for line in summary.splitlines()):
        raise ValueError(f"{Path(patch).name}: git copy patches aren't supported (write the copy as a new file)")
    outside = sorted(name for name in names if name.startswith("/") or ".." in Path(name).parts)
    if outside:
        raise ValueError(f"{Path(patch).name} names a path outside the tree: {outside[0]}")
    return names


def repository_of(src, name):
    """(the git repository holding src/name, name relative to it): chromium/src or a nested one, such as cef."""
    folder = (src / name).parent
    while folder != src and not (folder / ".git").exists():
        folder = folder.parent
    return folder, str((src / name).relative_to(folder))


def read_file(path):
    """(mode, bytes) of a file on disk as git would store it, or None when there's none."""
    if os.path.islink(path):
        return "120000", os.fsencode(os.readlink(path))
    if not path.is_file():
        return None
    return ("100755" if os.access(path, os.X_OK) else "100644"), path.read_bytes()


def write_file(path, state):
    """Writes STATE ((mode, bytes) or None: gone) at path, its permissions as git's checkout gives them (umask)."""
    if os.path.lexists(path):
        path.unlink()
    if state is None:
        return
    path.parent.mkdir(parents=True, exist_ok=True)
    mode, data = state
    if mode == "120000":
        os.symlink(os.fsdecode(data), path)
    else:
        path.write_bytes(data)
        umask = os.umask(0o022)
        os.umask(umask)
        path.chmod((0o777 if mode == "100755" else 0o666) & ~umask)


def cef_entries(src):
    """CEF's patch.cfg entries that its patcher applies, in order: an entry with a `condition` only when that variable
    is in the environment (set but empty counts as set), as cef/tools/patcher.py does. [(entry, path prefix, patch)]"""
    config = (src / "cef/patch/patch.cfg").read_text() if (src / "cef/patch/patch.cfg").is_file() else "[]"
    return [(entry, entry["path"].rstrip("/") + "/" if entry.get("path") else "",
             src / "cef/patch/patches" / f"{entry['name']}.patch")
            for entry in ast.literal_eval(config[config.index("["):config.rindex("]") + 1])
            if "condition" not in entry or entry["condition"] in os.environ]


def pristine(src, names, work):
    """What each file was before Dew's patches: its repository's HEAD, then CEF's own patches that touch it (patch.cfg
    order, skipping an entry whose `condition` variable isn't in the environment, set but empty counting as set, as
    cef/tools/patcher.py does; applied the way CEF's patcher does: `git apply -p0 --ignore-whitespace` in the entry's
    folder), on copies in `work`. Which files a CEF patch touches comes from git's parser (`numstat`), never its text, so
    a quoted path ("caf\\303\\251.cc") and a mode-only change count. {name: (mode, bytes) or None}. Raises ValueError
    when a CEF patch won't go onto HEAD's copy, for a directory where a patch has a file, and for a Dew patch touching
    either side of a CEF rename or copy (not supported: none today)."""
    state = {}
    for name in names:
        repo, relative = repository_of(src, name)
        entry = git(repo, "ls-tree", "-z", "HEAD", "--", relative).stdout.decode(errors="surrogateescape")
        if entry:
            mode, kind, sha = entry.split("\t", 1)[0].split()
            if kind != "blob":
                raise ValueError(f"{name} is a directory at HEAD and a file in a listed patch: a patch that turns a "
                                 "directory into a file (or back) isn't supported")
            state[name] = (mode, git(repo, "cat-file", "blob", sha).stdout)
        else:
            state[name] = None
    for i, (entry, prefix, cef_patch) in enumerate(cef_entries(src)):
        maybe = [n for n in names if n.startswith(prefix)]
        touched, summary, moved = numstat(src, cef_patch, "-p0") if maybe else (set(), "", set())
        mine = sorted(n for n in maybe if n[len(prefix):] in touched)
        renamed = [n for n in mine if n[len(prefix):] in moved]
        if renamed:
            raise ValueError(f"{renamed[0]} is a side of a rename or copy in CEF's {entry['name']}.patch: a Dew patch "
                             "touching a CEF-renamed path isn't supported")
        if mine and moves(summary):   # a side named both ways (renamed away, then made again) isn't in `moved`
            raise ValueError(f"CEF's {entry['name']}.patch renames or copies a file and touches {mine[0]}, which a "
                             "Dew patch touches too: not supported")
        if not mine:
            continue
        folder = work / f"cef-{i}"
        folder.mkdir()
        git(folder, "init", "-q")
        for name in mine:
            write_file(folder / name[len(prefix):], state[name])
        include = ["--include=" + re.sub(r"([][*?\\])", r"\\\1", n[len(prefix):]) for n in mine]   # literal, not a glob
        result = git(folder, "apply", "-p0", "--ignore-whitespace", *include, str(cef_patch), check=False)
        if result.returncode != 0:
            raise ValueError(f"CEF's {entry['name']}.patch doesn't go onto HEAD's {', '.join(mine)}, so their state "
                             f"before Dew's patches is unknown: {result.stderr.decode(errors='replace').strip()}")
        for name in mine:
            state[name] = read_file(folder / name[len(prefix):])
    return state


def digest(state):
    return None if state is None else hashlib.sha256(state[0].encode() + b"\0" + state[1]).hexdigest()


def replay(src, patches, also=()):
    """(names, steps, end): the listed patches replayed one at a time on a temp copy of the files they (and ALSO) touch
    as those were before Dew's patches (`pristine`). steps[k] is {name: digest} after the first k; end is {name: (mode,
    bytes) or None} after all of them. Raises ValueError for a broken patch set (a patch that doesn't replay) or an
    unsupported form. The copy is a git repository of its own (git apply in a subfolder of another one skips paths), so
    the tree is never written; it has none of the tree's .gitattributes, which matters only for eol/text attributes on
    a touched file (none today)."""
    seen = {}
    for patch in patches:
        name = Path(patch).name
        if name in seen:
            raise ValueError(f"{name} is listed twice ({seen[name]} and {patch}): a pending update replaces the "
                             "top-level patch of its name, so only one of them is listed")
        seen[name] = patch
    names = sorted(set(also).union(*(patch_paths(src, p) for p in patches)))
    folders = sorted(name for name in names if any(other.startswith(name + "/") for other in names) or
                     (src / name).is_dir() and not (src / name).is_symlink())
    if folders:
        raise ValueError(f"{folders[0]} is a directory and a file in the listed patches: a patch that turns a directory "
                         "into a file (or back) isn't supported")
    with tempfile.TemporaryDirectory(prefix="engine-patch-stack.") as work:
        work = Path(work)
        copy = work / "tree"
        copy.mkdir()
        git(copy, "init", "-q")
        for name, state in pristine(src, names, work).items():
            write_file(copy / name, state)
        steps = [{name: digest(read_file(copy / name)) for name in names}]
        for k, patch in enumerate(patches):
            result = git(copy, "apply", "-p1", str(Path(patch).resolve()), check=False)
            if result.returncode != 0:
                raise ValueError(f"{Path(patch).name} doesn't apply to the files as they were before Dew's patches plus "
                                 f"the {k} listed before it: a broken patch set "
                                 f"({result.stderr.decode(errors='replace').strip()})")
            steps.append({name: digest(read_file(copy / name)) for name in names})
        end = {name: read_file(copy / name) for name in names}
    return names, steps, end


def applied_prefix(src, patches):
    """(k, None) when the files the listed patches touch hold exactly the first k of them, in list order (k ==
    len(patches): all of them), or (None, why) when they match no such point: a patch applied twice or a change outside
    the listed patches. Found by replaying the list (`replay`) and comparing the tree's files with each step; nothing is
    reversed, so stacked patches and identical blocks elsewhere in a file can't mislead it. Raises ValueError for a
    broken patch set (a patch that doesn't replay) or an unsupported form."""
    names, steps, _ = replay(src, patches)
    live = {name: digest(read_file(src / name)) for name in names}
    for k in range(len(patches), -1, -1):
        if steps[k] == live:
            return k, None
    for name in names:
        if all(step[name] != live[name] for step in steps):
            return None, (f"{name} matches no point of the listed patches (before them, or after any of them in order): "
                          "a patch applied twice or a change outside the listed patches")
    mixed = sorted(name for name in names if live[name] != steps[-1][name])
    return None, (f"the patched files are at different points of the list ({', '.join(mixed[:4])} not at its end): a "
                  "patch missing in the middle, or a change outside the listed patches")


def main():
    args = sys.argv[1:]
    if not args:
        sys.exit(__doc__)
    src, official, record, patches_only, count, patches = Path(args.pop(0)), False, None, False, False, []
    while args:
        arg = args.pop(0)
        if arg == "--official":
            official = True
        elif arg == "--patches-only":
            patches_only = True
        elif arg == "--applied-count":
            count = True
        elif arg == "--record":
            record = Path(args.pop(0))
        else:
            patches.append(Path(arg))

    def check_patches():
        try:
            k, why = applied_prefix(src, patches)
        except ValueError as error:
            return [str(error)]
        if k is None:
            if official:
                return [why]
            print(f"WARNING: {why}", file=sys.stderr)
        elif k < len(patches):
            return [f"only the first {k} listed patches are in the tree: {patches[k].name} and the ones after it aren't"]
        return []

    if count:
        try:
            k, why = applied_prefix(src, patches)
        except ValueError as error:   # a broken or unsupported set: 2, so build-codec-cef.sh says which
            print(f"ERROR: {error}", file=sys.stderr)
            sys.exit(2)
        if k is None:
            sys.exit(f"ERROR: {why}")
        print(k)
        return

    if patches_only:
        problems = check_patches()
        for problem in problems:
            print(f"ERROR: {problem}", file=sys.stderr)
        if problems:
            sys.exit(1)
        print(f"the tree's patched files hold exactly the {len(patches)} listed patches "
              "(replayed in order on the files as they were before them)")
        return

    repos = repositories(src)
    nested = {r for r in repos if r != "."}
    with concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool:
        read = dict(zip(repos, pool.map(lambda r: read_repo(src, r, nested), repos)))
    changed, out = set(), []
    out.append("# Dew engine source state: HEAD of every git repository under chromium/src, then the changes of each\n")
    for repo in repos:
        out.append(f"# repo {repo} HEAD {read[repo][0]}\n")
    for repo in repos:
        head, diff, names = read[repo]
        if not names:
            continue
        out.append(f"# changes in {repo}\n")
        out.append(diff)
        changed |= names
    text = "".join(out).encode("utf-8", errors="surrogateescape")
    if record:
        record.write_bytes(text)
    print(f"source state {hashlib.sha256(text).hexdigest()} ({len(repos)} repositories, {len(changed)} changed files)")

    errors = check_patches()
    covered = set()
    for patch in patches:
        try:
            covered |= patch_paths(src, patch)
        except ValueError:
            pass   # check_patches reported it
    for entry, prefix, cef_patch in cef_entries(src):   # only the entries CEF applies; paths by git's parser
        try:
            names, summary, _ = numstat(src, cef_patch, "-p0")
            if moves(summary):   # a copy's untouched source would count as changed
                raise ValueError(f"CEF's {entry['name']}.patch renames or copies a file: the full gate can't account "
                                 "for it")
            covered |= {prefix + n for n in names}
        except ValueError as error:
            if official:
                errors.append(str(error))
            else:
                print(f"WARNING: {error}", file=sys.stderr)
    for name in sorted(changed - covered):
        message = f"{name} is changed, but no listed patch or CEF patch touches it"
        if official:
            errors.append(message)
        else:
            print(f"WARNING: {message}", file=sys.stderr)
    for error in errors:
        print(f"ERROR: {error}", file=sys.stderr)
    sys.exit(1 if errors else 0)


if __name__ == "__main__":
    main()
