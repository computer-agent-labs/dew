#!/usr/bin/env python3
"""Privacy gate for real-profile perf runs (scripts/run-perf.sh --realworld --profile).

Checks that no workspace title, page title or URL (or URL host) of the profile copy appears in any file of a run's
output directory. Prints COUNTS ONLY — never the strings. Exit 0 = clean, 1 = something matched (the caller discards
the output), 2 = usage / database error.

  profile-leak-check.py <copy>/Dew.sqlite <run output dir> [<more dirs or files>…]

Strings shorter than 8 characters (hosts: 6) are ignored to avoid matching the harness's own words. The per-site
file of the web launch (realworld-sites.json: the public URLs the test chose) is skipped.
"""
import os
import sqlite3
import sys
from urllib.parse import quote, urlsplit

SKIP_FILES = {"realworld-sites.json"}


def secrets(db_path):
    con = sqlite3.connect(f"file:{quote(db_path)}?mode=ro", uri=True)
    try:
        rows = con.execute("SELECT title FROM workspace").fetchall()
        rows += con.execute("SELECT url, title, overriddenTitle, faviconURL, lockedURL FROM tab").fetchall()
    finally:
        con.close()
    out = set()
    for row in rows:
        for value in row:
            if not value:
                continue
            value = str(value).strip()
            if len(value) >= 8:
                out.add(value)
            if "://" in value:
                host = urlsplit(value).hostname or ""
                for h in {host, host[4:] if host.startswith("www.") else host}:
                    if len(h) >= 6:
                        out.add(h)
    return sorted(out, key=len, reverse=True)


def files(paths):
    for p in paths:
        if os.path.isfile(p):
            yield p
        for root, _, names in os.walk(p):
            for n in names:
                if n not in SKIP_FILES and not n.endswith(".png"):
                    yield os.path.join(root, n)


def main():
    if len(sys.argv) < 3:
        print(__doc__, file=sys.stderr)
        return 2
    try:
        needles = secrets(sys.argv[1])
    except sqlite3.Error as e:
        print(f"leak check: cannot read the profile copy ({e.__class__.__name__})", file=sys.stderr)
        return 2
    scanned, hit_files, hits = 0, 0, 0
    for f in files(sys.argv[2:]):
        try:
            text = open(f, encoding="utf-8", errors="ignore").read()
        except OSError:
            continue
        scanned += 1
        n = sum(1 for s in needles if s in text)
        if n:
            hit_files += 1
            hits += n
    print(f"leak check: {len(needles)} profile strings, {scanned} files scanned, {hits} matches in {hit_files} files")
    return 1 if hits else 0


if __name__ == "__main__":
    sys.exit(main())
