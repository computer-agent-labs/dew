#!/usr/bin/env python3
"""Privacy gate for real-profile perf runs (scripts/run-perf.sh --realworld --profile).

Checks that no workspace title, page/history title or URL (or URL host) of the profile copy appears in any file of a run's
output directory. Prints COUNTS ONLY — never the strings. Exit 0 = clean, 1 = something matched (the caller discards
the output), 2 = usage / database error.

  profile-leak-check.py <copy>/Dew.sqlite <run output dir> [<more dirs or files>…]

Strings shorter than 8 characters (hosts: 6) are ignored to avoid matching the harness's own words. Per-site output
is checked too: a chosen public URL can redirect to a private workspace host in an authenticated profile.
"""
import os
import json
import sqlite3
import sys
from urllib.parse import quote, urlsplit


def secrets(db_path):
    con = sqlite3.connect(f"file:{quote(db_path)}?mode=ro", uri=True)
    try:
        rows = con.execute("SELECT title FROM workspace").fetchall()
        rows += con.execute("SELECT url, title, overriddenTitle, faviconURL, lockedURL FROM tab").fetchall()
        rows += con.execute("SELECT url, title, overriddenTitle, faviconURL FROM historyItem").fetchall()
        rows += con.execute("SELECT title FROM historyVisit").fetchall()
        # Applets live in appState JSON rather than tab; persisted Dew Agent answers can contain private page text.
        encoded = con.execute("SELECT value FROM appState WHERE key = 'applets'").fetchall()
        if 'dewAgentReport' in {r[1] for r in con.execute('PRAGMA table_info(tab)')}:
            encoded += con.execute('SELECT dewAgentReport FROM tab WHERE dewAgentReport IS NOT NULL').fetchall()
        def values(value):
            if isinstance(value, str): yield (value,)
            elif isinstance(value, list):
                for item in value: yield from values(item)
            elif isinstance(value, dict):
                for item in value.values(): yield from values(item)
        for (value,) in encoded:
            try: rows += list(values(json.loads(value)))
            except (ValueError, TypeError): pass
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
                if not n.endswith(".png"):
                    yield os.path.join(root, n)


def main():
    redact = "--redact" in sys.argv
    if redact:
        sys.argv.remove("--redact")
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
        # JSON encoders may escape slashes or non-ASCII characters. Scan decoded strings too.
        try:
            def strings(value):
                if isinstance(value, str): yield value
                elif isinstance(value, list):
                    for item in value: yield from strings(item)
                elif isinstance(value, dict):
                    for key, item in value.items():
                        yield str(key)
                        yield from strings(item)
            text += "\n" + "\n".join(strings(json.loads(text)))
        except (ValueError, RecursionError):
            pass
        matches = [s for s in needles if s in text]
        if matches and redact:
            def scrub(value):
                if isinstance(value, str):
                    for secret in matches:
                        value = value.replace(secret, "‹redacted›")
                    return value
                if isinstance(value, list): return [scrub(item) for item in value]
                if isinstance(value, dict): return {scrub(key): scrub(item) for key, item in value.items()}
                return value
            original = open(f, encoding="utf-8").read()
            try:
                replacement = json.dumps(scrub(json.loads(original)), ensure_ascii=False, indent=2) + "\n"
            except ValueError:
                replacement = scrub(original)
            with open(f, "w", encoding="utf-8") as stream:
                stream.write(replacement)
            text = replacement
            try: text += "\n" + "\n".join(strings(json.loads(text)))
            except (ValueError, RecursionError): pass
        n = sum(1 for s in needles if s in text)
        if n:
            hit_files += 1
            hits += n
    print(f"leak check: {len(needles)} profile strings, {scanned} files scanned, {hits} matches in {hit_files} files")
    return 1 if hits else 0


if __name__ == "__main__":
    sys.exit(main())
