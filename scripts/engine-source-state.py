#!/usr/bin/env python3
"""Records the exact source state of the CEF/Chromium tree an engine dist is built from, and accounts for its changes.
Read-only on the tree.

Usage: scripts/engine-source-state.py <chromium src> [--official] [--record OUT] <patch>...
       scripts/engine-source-state.py <chromium src> --patches-only [--official] <patch>...

Record (--record OUT, written as SOURCE-STATE.diff into every dist): the HEAD of chromium/src and of every git
repository nested under it (gclient's own list, .gclient_entries, plus cef; a directory walk when that file is
missing), then, in path order, each repository's full `git diff HEAD` and its untracked files as new-file diffs, with
fixed options (a/ b/ prefixes, no colour, no external diff or textconv, no renames, binary diffs) whatever the user's
git config says. One `git status` per repository finds its HEAD and changes; repositories are read 8 at a time. Its
SHA-256 goes in the dist's manifest, so the manifest describes what was compiled, listed patches or not. (Git-ignored
files aren't in it; official builds also record every file the build compiled, scripts/engine-source-inputs.py.)

Check (`check_stack`): every listed patch must be present, or it fails. Patches may stack (a later one edits lines an
earlier one added), so they can't each be reversed alone: the whole list is reversed together, newest first, on a temp
copy of the files the patches touch. Each of those files must then be exactly as it was before Dew's patches: its
repository's HEAD, plus CEF's own patches where they touch it (applied as CEF does). A difference means a patch applied
twice or a change outside the listed patches: a WARNING, or an ERROR with --official. --patches-only runs just this
check (build-codec-cef.sh's "already applied" test for stacked patches) and records nothing. A changed or untracked
file that no listed patch and no CEF patch (cef/patch/patch.cfg) touches is a WARNING, or an ERROR with --official: a
release engine must be fully accounted for. That part is file-level on purpose; the record has every line.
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


def files_in_patch(text):
    names = set()
    lines = text.splitlines()
    for i, line in enumerate(lines):
        if line.startswith("--- ") and i + 1 < len(lines) and lines[i + 1].startswith("+++ "):
            new, old = lines[i + 1][4:].split("\t")[0], line[4:].split("\t")[0]
            names.add(re.sub(r"^[ab]/", "", new if new != "/dev/null" else old))
    return names


def patch_paths(src, patch, strip="-p1"):
    """Every path a patch touches, both sides of a rename or copy, by git's own parser (`git apply --numstat -z` names a
    rename's new side forward and its old side in reverse), so binary, mode-only, empty-file and quoted-path changes
    count too. Raises ValueError for a path that is absolute or holds a `..` part: nothing outside the tree is read."""
    names = set()
    for direction in ([], ["--reverse"]):
        result = git(src, "apply", *direction, "--numstat", "-z", strip, str(Path(patch).resolve()), check=False)
        if result.returncode != 0:
            raise ValueError(f"{Path(patch).name}: git can't read it: {result.stderr.decode(errors='replace').strip()}")
        names |= {record.split("\t", 2)[2] for record in result.stdout.decode(errors="surrogateescape").split("\0")
                  if record}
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
        path.chmod(0o755 if mode == "100755" else 0o644)


def pristine(src, names, work):
    """What each file was before Dew's patches: its repository's HEAD, then CEF's own patches that touch it (patch.cfg
    order, applied the way CEF's patcher does: `git apply -p0 --ignore-whitespace` in the entry's folder), on copies in
    `work`. {name: (mode, bytes) or None}. Raises ValueError when a CEF patch won't go onto HEAD's copy."""
    state = {}
    for name in names:
        repo, relative = repository_of(src, name)
        entry = git(repo, "ls-tree", "-z", "HEAD", "--", relative).stdout.decode(errors="surrogateescape")
        if entry:
            mode, _, sha = entry.split("\t", 1)[0].split()
            state[name] = (mode, git(repo, "cat-file", "blob", sha).stdout)
        else:
            state[name] = None
    config = (src / "cef/patch/patch.cfg").read_text() if (src / "cef/patch/patch.cfg").is_file() else "[]"
    entries = ast.literal_eval(config[config.index("["):config.rindex("]") + 1])
    for i, entry in enumerate(entries):
        prefix = entry["path"].rstrip("/") + "/" if entry.get("path") else ""
        cef_patch = src / "cef/patch/patches" / f"{entry['name']}.patch"
        mine = sorted(n for n in names if n.startswith(prefix) and
                      n[len(prefix):] in files_in_patch(cef_patch.read_text(errors="surrogateescape")))
        if not mine:
            continue
        folder = work / f"cef-{i}"
        folder.mkdir()
        git(folder, "init", "-q")
        for name in mine:
            write_file(folder / name[len(prefix):], state[name])
        result = git(folder, "apply", "-p0", "--ignore-whitespace", *(f"--include={n[len(prefix):]}" for n in mine),
                     str(cef_patch), check=False)
        if result.returncode != 0:
            raise ValueError(f"CEF's {entry['name']}.patch doesn't go onto HEAD's {', '.join(mine)}, so their state "
                             f"before Dew's patches is unknown: {result.stderr.decode(errors='replace').strip()}")
        for name in mine:
            state[name] = read_file(folder / name[len(prefix):])
    return state


def check_stack(src, patches):
    """(missing, differing) for the listed patches in the tree. missing: why the list doesn't come off when every
    patch is reversed together in reverse list order (a patch missing, half applied or out of order), or None.
    differing: the files that, once it does, aren't as they were before Dew's patches (`pristine`), or that the list put
    back on those doesn't give: a patch applied twice or a change outside the listed patches. Works on a temp copy of only the files the patches touch, in its own git
    repository (git apply in a subfolder of another one skips paths), so the tree is never written. The copy has none of
    the tree's .gitattributes, which matters only for eol/text attributes on a touched file (none today)."""
    try:
        names = set().union(*(patch_paths(src, p) for p in patches))
    except ValueError as error:
        return str(error), []
    with tempfile.TemporaryDirectory(prefix="engine-patch-stack.") as work:
        work = Path(work)
        copy = work / "tree"
        copy.mkdir()
        git(copy, "init", "-q")
        for name in names:
            write_file(copy / name, read_file(src / name))
        for patch in reversed(patches):
            if git(copy, "apply", "--reverse", "-p1", str(Path(patch).resolve()), check=False).returncode != 0:
                return (f"{Path(patch).name} is not (fully) applied in the tree (reversing the listed patches together, "
                        "newest first, stopped there)"), []
        try:
            before = pristine(src, names, work)
        except ValueError as error:
            return str(error), []
        differing = {name for name in names if read_file(copy / name) != before[name]}
        # git apply doesn't check a file's old mode, so a mode change missing from the tree comes off "cleanly": the
        # list put back on the files as they were before must also give the tree's files.
        for name in names:
            write_file(copy / name, before[name])
        if all(git(copy, "apply", "-p1", str(Path(p).resolve()), check=False).returncode == 0 for p in patches):
            differing |= {name for name in names if read_file(copy / name) != read_file(src / name)}
        return None, sorted(differing)


def main():
    args = sys.argv[1:]
    if not args:
        sys.exit(__doc__)
    src, official, record, patches_only, patches = Path(args.pop(0)), False, None, False, []
    while args:
        arg = args.pop(0)
        if arg == "--official":
            official = True
        elif arg == "--patches-only":
            patches_only = True
        elif arg == "--record":
            record = Path(args.pop(0))
        else:
            patches.append(Path(arg))

    def check_patches():
        missing, differing = check_stack(src, patches)
        problems = [missing] if missing else []
        warnings = [f"{name} isn't as it was before Dew's patches (its HEAD plus CEF's patches) once the listed patches "
                    "come off: a patch applied twice or a change outside the listed patches" for name in differing]
        if official:
            problems += warnings
        else:
            for warning in warnings:
                print(f"WARNING: {warning}", file=sys.stderr)
        return problems

    if patches_only:
        problems = check_patches()
        for problem in problems:
            print(f"ERROR: {problem}", file=sys.stderr)
        if problems:
            sys.exit(1)
        print(f"all {len(patches)} listed patches are applied, and nothing else in their files "
              "(reversed together, newest first, on a copy)")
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
    config = (src / "cef/patch/patch.cfg").read_text()
    for entry in ast.literal_eval(config[config.index("["):config.rindex("]") + 1]):
        prefix = entry["path"].rstrip("/") + "/" if entry.get("path") else ""
        cef_patch = src / "cef/patch/patches" / f"{entry['name']}.patch"
        covered |= {prefix + n for n in files_in_patch(cef_patch.read_text(errors="surrogateescape"))}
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
