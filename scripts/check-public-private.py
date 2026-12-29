#!/usr/bin/env python3
"""Files outside Private/ name nothing that only Private/ declares, and point into Private/ only at its hooks
(docs/public-repo.md), for `make lint` (its rules 18 and 20).

Rule 18: a Swift file outside Private/ (Sources/, Tests/) may not name a type (class, struct, enum, protocol, actor,
typealias) or a top-level function declared only in Private/Sources or Private/Tests: a checkout without the
optional Private/ folder wouldn't build. The private repository's other Swift (its own apps and experiments) isn't read. Comments
and string literals don't count. A name public code declares too (a member, an enum case, a local) is left alone, so
members of private extensions aren't caught here: `make build PUBLIC=1` finds those. A tree without Private/ passes.

Rule 20: a file outside Private/ names a Private/ path only at a hook point (PRIVATE_POINTS), and no internal doc listed
in the optional private file (INTERNAL_DOCS_LIST).

usage: check-public-private.py [ROOT]
"""
import collections
import os
import re
import subprocess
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
    for rel in [r for top in ('Private/Sources', 'Private/Tests') for r in swift_files(root, top)]:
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


# Rule 20: files outside Private/ point into it only at the hooks they build on (the folders project.yml adds, the
# server settings, the optional scripts, helpers and fixtures, and Private/.git, which says Private/ is a checkout of
# its own), and never at the internal docs listed in the optional private file.
# Everything else there is the private repository's own business: naming a file of it (a chat controller, a prompt) says
# what is in it.
# A hook point ends the path: the end of the line, a space, a quote or bracket, or a sentence's last dot or comma.
# Anything more (another folder, a file name, a dot and a suffix: `Private/server.secret`, `Private/.env.production`)
# goes past it.
PATH_END = r'(?=$|[\s`\'")\]*]|\$\{|[.,;:](?:$|[\s`\'")\]]))'
PRIVATE_POINTS = re.compile(r'Private/(?:' + PATH_END[3:-1] + r'|(?:'
    r'Sources(?:/(?:DewCore|DewApp(?:/Testing|/App/DewAppPrivateExtras\+(?:<Area>\.swift)?)?|DewCLI|DewShared)'
    r'|/DewCore/DesignSystem/Resources/Fonts/BrandDisplay\.ttf)?'
    r'|Tests(?:/DewCoreTests|/Fixtures)?|Config(?:/Server\.xcconfig)?'
    r'|Helpers(?:/PasswordsExport/prebuilt/PasswordsExport\.app)?'
    r'|scripts(?:/(?:lint-known\.txt|unit_test_paths\.py|check-passwords-helper\.sh|embed-parts\.sh|dev-app-production-hosts'
    r'|dev-app-server\.zsh|mock-dew(?:/(?:billing|areas)\.mjs)?))?'
    r'|gate/internal-docs\.txt|server(?:/\.env\.local|/convex/live\.ts)?|private\.mk|\.git|ios)/?' + PATH_END + ')')
# A path into Private/: from the root (`Private/…`) or relative (`../Private/…`), not a folder of that name elsewhere.
PRIVATE_PATH = re.compile(r'(?:(?<![\w/.-])|(?<=\.\./))Private/[\w./+<>-]*')
# Internal docs, listed in the optional private file: one regular expression a line ('#' starts a comment). A checkout
# without the optional Private/ folder has none to name.
INTERNAL_DOCS_LIST = 'Private/gate/internal-docs.txt'


def internal_docs(root):
    try:
        with open(os.path.join(root, INTERNAL_DOCS_LIST), errors='ignore') as f:
            rows = [line.strip() for line in f if line.strip() and not line.lstrip().startswith('#')]
    except OSError:
        return None
    return re.compile('|'.join(rows)) if rows else None


TEXT = ('.swift', '.m', '.mm', '.h', '.c', '.cc', '.py', '.sh', '.zsh', '.mjs', '.js', '.ts', '.md', '.yml', '.yaml',
        '.json', '.xcconfig', '.plist', '.txt', '.html', '.patch', 'Makefile')


def pointer_findings(root):
    """Rule 20: [(public file, line, what)], a Private/ path past the hook points or an internal doc named, in every
    text file git lists (tracked or new, not ignored). Only a public checkout is read: one whose Private/ is its own
    checkout, or that has none. A checkout that tracks Private/ itself holds the internal docs too, so it isn't read and
    passes."""
    def ls(*args):
        out = subprocess.run(['git', '-C', root, 'ls-files', '-z', *args], capture_output=True, check=True).stdout
        return [n.decode('utf-8', 'replace') for n in out.split(b'\0') if n]
    try:
        if ls('--', 'Private'):
            return []
        names = ls('-co', '--exclude-standard')
    except (subprocess.CalledProcessError, OSError):
        return []
    docs = internal_docs(root)
    out = []
    for rel in sorted(names):
        if not rel.endswith(TEXT) or rel.startswith(('Private/', 'scripts/tests/', 'scripts/check-public-private.py')):
            continue
        try:
            with open(os.path.join(root, rel), errors='ignore') as f:
                text = f.read()
        except OSError:
            continue
        for number, line in enumerate(text.splitlines(), 1):
            for m in PRIVATE_PATH.finditer(line):
                if not PRIVATE_POINTS.match(line, m.start()):
                    out.append((rel, number, m.group(0)))
            for m in (docs.finditer(line) if docs else ()):
                out.append((rel, number, m.group(0)))
    return out


def main(argv):
    root = argv[1] if len(argv) > 1 else os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    pointers = pointer_findings(root)
    for rel, number, what in pointers:
        print(f'{rel}:{number}: points into the private side ({what}) (docs/public-repo.md, rule 20)')
    found = findings(root)
    for rel, number, name, where in found:
        print(f'{rel}:{number}: names {name}, which only {where} declares (docs/public-repo.md)')
    return 1 if found or pointers else 0


if __name__ == '__main__':
    sys.exit(main(sys.argv))
