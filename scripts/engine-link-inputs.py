#!/usr/bin/env python3
"""Prints a ninja manifest whose one target builds everything the CEF framework's link takes, and not the link.

Usage: scripts/engine-link-inputs.py <out dir> [--manifest FILE] [--output PATH] [--target NAME]

    subninja build.ninja
    build dew_framework_link_inputs: phony <the link's inputs, implicit and order-only ones included>

`autoninja -C OUT -f FILE dew_framework_link_inputs` (FILE: this output, saved in the out dir) then compiles every
object and library the link takes and makes the bundle's resources, and leaves the link itself, which takes the most
memory of any step, to the full build. build-codec-cef.sh --link-lock does this, so two builds at once (one per arch)
can compile side by side and link one after the other. The out dir's manifest comes in as a subninja: siso, which
autoninja runs, reads no `include`.

The link is the build line in MANIFEST (default obj/cef/cef_framework_shared_library.ninja, relative to the out dir)
with OUTPUT among its outputs (default the framework's binary, obj/cef/cef_framework_shared_library/Chromium Embedded
Framework). Its paths are copied as written, ninja's escapes ($ , $:, $$) and all. Validations (|@) are left out: they
aren't inputs. Exit 1, saying why, when there's no such line, or it uses a variable ($name, ${name}), which would mean
something else outside the manifest's own scope.
"""
import argparse
import sys
from pathlib import Path

MANIFEST = "obj/cef/cef_framework_shared_library.ninja"
OUTPUT = "obj/cef/cef_framework_shared_library/Chromium Embedded Framework"
TARGET = "dew_framework_link_inputs"


def logical_lines(text):
    """The manifest's lines with ninja's continuations joined: a line ending in an odd run of $ goes on (after the next
    line's leading spaces)."""
    lines, pending = [], ""
    for line in text.split("\n"):
        dollars = len(line) - len(line.rstrip("$"))
        if dollars % 2:
            pending += line[:-1]
            continue
        lines.append(pending + (line.lstrip(" ") if pending else line))
        pending = ""
    if pending:
        lines.append(pending)
    return lines


def tokens(line):
    """A build line's paths and separators as written: ["out", ..., ":", "rule", "in", ..., "|", ..., "||", ...]."""
    found, current, colon, i = [], "", False, len("build ")
    while i < len(line):
        c = line[i]
        if c == "$":
            escaped = line[i + 1:i + 2]
            if escaped not in (" ", ":", "$"):
                raise ValueError(f"the build line uses a variable ({line[i:i + 12]!r})")
            current += line[i:i + 2]
            i += 2
            continue
        if c == " " or (c == ":" and not colon):
            if current:
                found.append(current)
                current = ""
            if c == ":":
                found.append(":")
                colon = True
        else:
            current += c
        i += 1
    if current:
        found.append(current)
    return found


def unescape(path):
    out, i = "", 0
    while i < len(path):
        if path[i] == "$" and i + 1 < len(path):
            out += path[i + 1]
            i += 2
        else:
            out += path[i]
            i += 1
    return out


def normal(path):
    return path[2:] if path.startswith("./") else path


def link_inputs(text, output=OUTPUT):
    """The inputs, as written, of the build line in TEXT with OUTPUT among its outputs."""
    for line in logical_lines(text):
        if not line.startswith("build "):
            continue
        found = tokens(line)
        if ":" not in found:
            continue
        colon = found.index(":")
        outputs = [unescape(t) for t in found[:colon] if t != "|"]
        if normal(output) not in map(normal, outputs):
            continue
        inputs = []
        for token in found[colon + 2:]:   # after the rule
            if token == "|@":
                break
            if token not in ("|", "||"):
                inputs.append(token)
        return inputs
    raise ValueError(f"no build line makes {output}")


def manifest(inputs, target=TARGET):
    return f"subninja build.ninja\nbuild {target}: phony {' '.join(inputs)}\n"


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("out")
    parser.add_argument("--manifest", default=MANIFEST)
    parser.add_argument("--output", default=OUTPUT)
    parser.add_argument("--target", default=TARGET)
    o = parser.parse_args(argv)
    try:
        inputs = link_inputs((Path(o.out) / o.manifest).read_text(), o.output)
    except (OSError, ValueError) as error:
        print(f"engine-link-inputs.py: {error}", file=sys.stderr)
        return 1
    sys.stdout.write(manifest(inputs, o.target))
    return 0


if __name__ == "__main__":
    sys.exit(main())
