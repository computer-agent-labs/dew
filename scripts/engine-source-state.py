#!/usr/bin/env python3
"""Records the exact source state of the CEF/Chromium tree an engine dist is built from, and accounts for its changes.
Read-only on the tree.

Usage: scripts/engine-source-state.py <chromium src> [--official] [--record OUT] <patch>...
       scripts/engine-source-state.py <chromium src> --patches-only <patch>...

Record (--record OUT, written as SOURCE-STATE.diff into every dist): the HEAD of chromium/src and of every git
repository nested under it (gclient's own list, .gclient_entries, plus cef; a directory walk when that file is
missing), then, in path order, each repository's full `git diff HEAD` and its untracked files as new-file diffs, with
fixed options (a/ b/ prefixes, no colour, no external diff or textconv, no renames, binary diffs) whatever the user's
git config says. One `git status` per repository finds its HEAD and changes; repositories are read 8 at a time. Its
SHA-256 goes in the dist's manifest, so the manifest describes what was compiled, listed patches or not. (Git-ignored
files aren't in it; official builds also record every file the build compiled, scripts/engine-source-inputs.py.)

Check: every listed patch must be present, or it fails. Patches may stack (a later one edits lines an earlier one
added), so they can't each be reversed alone: the whole list is reversed together, newest first, on a temp copy of the
files the patches touch (`not_applied`). --patches-only runs just that check (build-codec-cef.sh's "already applied"
test for stacked patches) and records nothing. A changed or untracked file
that no listed patch and no CEF patch (cef/patch/patch.cfg) touches is a WARNING, or an ERROR with --official: a
release engine must be fully accounted for. The check is file-level on purpose; the record has every line.
Exit 1 on an error."""
import ast
import concurrent.futures
import hashlib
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


def not_applied(src, patches):
    """The first patch, newest first, that doesn't come off when the listed patches are reversed together in reverse
    list order, or None: every patch is in the tree, as the list stacks them. Works on a temp copy of only the files the
    patches touch, in its own git repository (git apply in a subfolder of another one skips paths), so the tree is never
    written."""
    with tempfile.TemporaryDirectory(prefix="engine-patch-stack.") as tmp:
        tmp = Path(tmp)
        git(tmp, "init", "-q")
        for name in set().union(*(files_in_patch(p.read_text(errors="surrogateescape")) for p in patches)):
            if (src / name).is_file() or (src / name).is_symlink():
                (tmp / name).parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(src / name, tmp / name, follow_symlinks=False)
        for patch in reversed(patches):
            if git(tmp, "apply", "--reverse", "-p1", str(patch.resolve()), check=False).returncode != 0:
                return patch
    return None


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

    if patches_only:
        missing = not_applied(src, patches)
        if missing:
            sys.exit(f"ERROR: {missing.name} is not (fully) applied in the tree (reversing the listed patches together, "
                     "newest first, stopped there)")
        print(f"all {len(patches)} listed patches are applied (reversed together, newest first, on a copy)")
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

    errors = []
    missing = not_applied(src, patches)
    if missing:
        errors.append(f"{missing.name} is not (fully) applied in the tree (reversing the listed patches together, newest "
                      "first, stopped there)")
    covered = set()
    for patch in patches:
        covered |= files_in_patch(patch.read_text(errors="surrogateescape"))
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
