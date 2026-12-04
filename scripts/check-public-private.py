#!/usr/bin/env python3
"""Files outside Private/ name nothing that only Private/ declares (docs/public-repo.md), for `make lint`.

A Swift file outside Private/ (Sources/, Tests/) may not name a type (class, struct, enum, protocol, actor, typealias)
or a top-level function declared only in Private/: a checkout without the optional Private/ folder wouldn't build. Comments
and string literals don't count. A name public code declares too (a member, an enum case, a local) is left alone, so
members of private extensions aren't caught here: `make build PUBLIC=1` finds those. A tree without Private/ passes.

usage: check-public-private.py [ROOT]
"""
import collections
import os
import re
import sys

PUBLIC_DIRS = ("Sources", "Tests")
TYPE = re.compile(r'^(?:@\w+(?:\([^)]*\))?\s+)*(?:(?:public|internal|private|fileprivate|final|open|nonisolated|indirect)\s+)*'
                  r'(?:class|struct|enum|protocol|actor|typealias)\s+([A-Z][A-Za-z0-9_]*)', re.M)
TOP_FUNC = re.compile(r'^(?:(?:public|internal|@MainActor)\s+)*func\s+([a-z][A-Za-z0-9_]*)', re.M)
ANY_DECL = re.compile(r'^\s*(?:@\w+(?:\([^)]*\))?\s+)*(?:(?:public|internal|private|fileprivate|final|open|nonisolated|indirect|static)\s+)*'
                      r'(?:class|struct|enum|protocol|actor|typealias|func|case|var|let)\s+([A-Za-z][A-Za-z0-9_]*)', re.M)


def stripped(src):
    src = re.sub(r'/\*.*?\*/', ' ', src, flags=re.S)
    src = re.sub(r'"""(.*?)"""', '""', src, flags=re.S)
    out = []
    for line in src.splitlines():
        line = re.sub(r'"(?:\\.|[^"\\])*"', '""', line)
        i = line.find('//')
        out.append(line[:i] if i >= 0 else line)
    return '\n'.join(out)


def swift_files(root, top):
    for dirpath, _, names in os.walk(os.path.join(root, top)):
        for name in names:
            if name.endswith('.swift'):
                yield os.path.relpath(os.path.join(dirpath, name), root)


def findings(root):
    """[(public file, line, private name, its private file)]."""
    if not os.path.isdir(os.path.join(root, 'Private')):
        return []
    private_names, public_names, texts = collections.defaultdict(set), set(), {}
    for rel in swift_files(root, 'Private'):
        text = stripped(open(os.path.join(root, rel), errors='ignore').read())
        for name in set(TYPE.findall(text)) | set(TOP_FUNC.findall(text)):
            private_names[name].add(rel)
    for top in PUBLIC_DIRS:
        for rel in swift_files(root, top):
            texts[rel] = stripped(open(os.path.join(root, rel), errors='ignore').read())
            public_names |= set(ANY_DECL.findall(texts[rel]))
    only = sorted((n for n in private_names if n not in public_names), key=len, reverse=True)
    if not only:
        return []
    pattern = re.compile(r'\b(' + '|'.join(map(re.escape, only)) + r')\b')
    out = []
    for rel, text in sorted(texts.items()):
        for number, line in enumerate(text.splitlines(), 1):
            for name in sorted(set(pattern.findall(line))):
                out.append((rel, number, name, sorted(private_names[name])[0]))
    return out


def main(argv):
    root = argv[1] if len(argv) > 1 else os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    found = findings(root)
    for rel, number, name, where in found:
        print(f'{rel}:{number}: names {name}, which only {where} declares (docs/public-repo.md)')
    return 1 if found else 0


if __name__ == '__main__':
    sys.exit(main(sys.argv))
