#!/usr/bin/env python3
"""Records what an engine build actually compiled: every source file its target used, hashed. Read-only.

Usage: scripts/engine-source-inputs.py <chromium src> <out dir, relative to src> <target> --record OUT [--official]

The build's own view of the target, not git's: its inputs (`siso query inputs`, or `ninja -t inputs` for a ninja out
dir) plus what its steps' depfiles list: compile steps' headers from the deps log, and the standalone depfiles of
action steps (templates, the policy generator's inputs, …; siso's `query deps -depfile`, or the *.d files for ninja).
So git-ignored sources (CEF's generated libcef_dll wrappers), generated files and headers are all in. Kept: files in
the source tree and generated sources in the out dir: under a gen/, pyproto/ or jsproto/ folder of the out dir or of a
toolchain folder in it (clang_arm64_for_rust_host_build_tools/gen/…); left out: objects and other intermediate outputs
(obj/…, copies into bundles, host tools), and files outside the tree (the SDK). A kept path that doesn't exist (deleted
since the build) is an error with --official, a warning otherwise. Every kept file is hashed (16 at a time) into OUT, one "<sha256>  <path relative to src>"
line each, sorted; the script prints OUT's own SHA-256 (DewSourceInputsSHA256 in an official dist's Info.plist).
A file whose identity (device, inode, size, mtime) changes while it's hashed, or before the whole pass ends (a
generator rewriting it), makes the record unreliable: an error with --official, a warning otherwise. So does a depfile
that couldn't be read for a target in the set: siso reports it on stderr and carries on, skipping that target's
dependencies. Its notes about other targets, and "no rule to build target" (said of every source file), don't count.
Exit 1 if the build tool can't list the inputs, or on such an error."""
import concurrent.futures
import hashlib
import os
import re
import subprocess
import sys
import tempfile
from pathlib import Path


GENERATED = {"gen", "pyproto", "jsproto"}


def tool(src, out):
    siso, ninja = src / "third_party/siso/cipd/siso", src / "third_party/ninja/ninja"
    if (out / ".siso_deps").exists() and siso.exists():   # -depfile: standalone depfiles too, not just the deps log
        return [str(siso), "query", "inputs", "-C", str(out)], [str(siso), "query", "deps", "-depfile", "-C", str(out)]
    return [str(ninja), "-C", str(out), "-t", "inputs"], [str(ninja), "-C", str(out), "-t", "deps"]


def parse_depfile(text):
    """[(targets, dependencies)] of a Makefile-syntax depfile, as compilers and rustc write them: backslash-newline
    continues a line, "\\ " is a space in a name, "$$" a dollar, "#" starts a comment, and a rule may have no
    dependencies ("lib.rs:"). Raises ValueError on a line that isn't a rule (no unescaped "target:")."""
    rules = []
    for line in re.sub(r"\\\r?\n", " ", text).split("\n"):
        tokens = re.findall(r"(?:\\.|[^\s\\])+", line)
        tokens = tokens[:next((i for i, t in enumerate(tokens) if t.startswith("#")), len(tokens))]   # a comment
        if not tokens:
            continue
        for i, token in enumerate(tokens):
            if token.endswith(":") and not token.endswith("\\:"):
                targets, dependencies = tokens[:i] + ([token[:-1]] if token != ":" else []), tokens[i + 1:]
                break
        else:
            raise ValueError(line.strip()[:60])
        if not targets:
            raise ValueError(line.strip()[:60])
        name = lambda t: re.sub(r"\\(.)", r"\1", t).replace("$$", "$")
        rules.append(([name(t) for t in targets], [name(d) for d in dependencies]))
    return rules


def ninja_depfiles(out, targets):
    """For a ninja out dir: what the *.d files left by action steps list for the given targets, and the depfiles that
    couldn't be read or parsed (whose targets can't be told, so they all count)."""
    found, problems = set(), []
    for depfile in out.rglob("*.d"):
        try:
            rules = parse_depfile(depfile.read_text(errors="surrogateescape"))
        except OSError as error:
            problems.append(f"{depfile.relative_to(out)}: unreadable ({error.strerror})")
            continue
        except ValueError as error:
            problems.append(f"{depfile.relative_to(out)}: can't parse {str(error)!r}")
            continue
        for rule_targets, dependencies in rules:
            if any(t in targets for t in rule_targets):
                found |= set(dependencies)
    return found, problems


def deps_of(command, targets):
    """Headers (and other discovered inputs) the deps log and depfiles record for the given targets, and the errors the
    tool reported about any of those targets."""
    found, keep, problems = set(), False, []
    with tempfile.TemporaryFile() as errors:   # a file, not a pipe: a full stderr pipe would stall the stdout reader
        with subprocess.Popen(command, stdout=subprocess.PIPE, stderr=errors, text=True,
                              errors="surrogateescape") as process:
            for line in process.stdout:
                if not line.strip():
                    keep = False
                elif not line[0].isspace():   # "<target>: #deps N, deps mtime M (VALID)"
                    keep = line.split(": #", 1)[0] in targets
                elif keep:
                    found.add(line.strip())
        errors.seek(0)
        for line in errors.read().decode(errors="surrogateescape").splitlines():
            m = re.match(r"(.*?): deps log error: (.*)$", line)
            if m and (m[2].startswith("no rule to build target") or m[1] not in targets):
                continue   # a source file (not built), or a target outside this set
            if line.strip():
                problems.append(line.strip()[:300])
    if process.returncode != 0:
        sys.exit(f"{' '.join(command)} failed")
    return found, problems


def identity(path):
    try:
        st = os.stat(path)
        return st.st_dev, st.st_ino, st.st_size, st.st_mtime_ns
    except FileNotFoundError:
        return None


def sha(path):
    """(digest, identity before, identity after) of one file."""
    before = identity(path)
    try:
        with open(path, "rb") as stream:
            digest = hashlib.file_digest(stream, "sha256").hexdigest()
    except FileNotFoundError:
        digest = None
    return digest, before, identity(path)


def main():
    args = sys.argv[1:]
    official = "--official" in args
    args = [a for a in args if a != "--official"]
    if len(args) != 5 or args[3] != "--record":
        sys.exit(__doc__)
    src, out_rel, target, record = Path(args[0]).resolve(), args[1], args[2], Path(args[4])
    out = src / out_rel
    inputs_command, deps_command = tool(src, out)
    listed = subprocess.run(inputs_command + [target], capture_output=True, text=True, errors="surrogateescape")
    if listed.returncode != 0 or not listed.stdout.strip():
        sys.exit(f"{' '.join(inputs_command)} {target} failed: {listed.stderr.strip()[:300]}")
    inputs = set(listed.stdout.split("\n")) - {""}
    deps, problems = deps_of(deps_command, inputs)
    paths = inputs | deps
    if "ninja" in Path(deps_command[0]).name:
        more, unreadable = ninja_depfiles(out, inputs)
        paths |= more
        problems += unreadable
    if problems:
        what = f"{len(problems)} depfile problem(s) for targets in this build, e.g. {problems[0]}"
        if official:
            sys.exit(f"ERROR: {what}; the record would miss their dependencies")
        print(f"WARNING: {what}", file=sys.stderr)

    kept, outside, missing = set(), 0, []
    out_prefix, src_prefix = str(out) + os.sep, str(src) + os.sep
    for name in paths:
        full = os.path.normpath(os.path.join(str(out), name))
        if full.startswith(out_prefix):
            # Generated sources: the first gen/ (pyproto/, jsproto/) folder comes before any obj/ one. Objects, archives,
            # stamps, bundle copies and host tools are what was compiled, not what it was compiled from.
            parts = os.path.relpath(full, out).split(os.sep)[:-1]
            if next((p for p in parts if p in GENERATED or p == "obj"), None) not in GENERATED:
                continue
        elif not full.startswith(src_prefix):
            outside += 1                    # the SDK and other files outside the tree
            continue
        elif full.startswith(str(src / "out") + os.sep):
            continue                        # another out dir
        if os.path.isfile(full):
            kept.add(full)
        elif not os.path.exists(full):
            missing.append(os.path.relpath(full, src))
    if missing:
        what = f"{len(missing)} input(s) of this build no longer exist, e.g. {', '.join(sorted(missing)[:3])}"
        if official:
            sys.exit(f"ERROR: {what}; the record wouldn't describe the build")
        print(f"WARNING: {what}", file=sys.stderr)
    files = sorted(kept)
    with concurrent.futures.ThreadPoolExecutor(max_workers=16) as pool:
        results = list(pool.map(sha, files))
        final = list(pool.map(identity, files))   # the whole set again, once every file has been hashed
    moved = [os.path.relpath(f, src) for f, (digest, before, after), now in zip(files, results, final)
             if digest is None or before != after or after != now]
    if moved:
        what = f"{len(moved)} file(s) changed while being recorded, e.g. {', '.join(moved[:3])}"
        if official:
            sys.exit(f"ERROR: {what}; the record wouldn't describe the build")
        print(f"WARNING: {what}", file=sys.stderr)
    hashes = [digest or "missing" for digest, _, _ in results]
    text = "".join(f"{h}  {os.path.relpath(f, src)}\n" for h, f in zip(hashes, files)).encode("utf-8", "surrogateescape")
    record.write_bytes(text)
    size = sum(os.path.getsize(f) for f in files)
    print(f"source inputs {hashlib.sha256(text).hexdigest()} ({len(files)} files, {size / 1e9:.1f} GB hashed; "
          f"{outside} outside the tree left out)")


if __name__ == "__main__":
    main()
