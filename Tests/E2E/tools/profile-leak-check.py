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
import shutil
import signal
import sqlite3
import sys
import tempfile
from urllib.parse import urlsplit


def secrets(db_path):
    # Read a private copy of the database and its write-ahead log: a snapshot folder that is read-only and holds a -wal
    # without its -shm can't be opened in place (SQLite must create the -shm beside it), and opening in place could write
    # into the snapshot. The copy keeps the log's rows, so nothing only in it is missed. The copy sits in a folder only
    # this user can open (mkdtemp makes it 0700) in this Mac's own temp folder, and is removed when the read ends, also on
    # an error or a stop signal (main turns SIGTERM and SIGHUP into an exit). The source must be closed (both callers pass
    # a closed profile copy): the database and its log are copied one after the other, without a lock.
    with tempfile.TemporaryDirectory(prefix="dew-leak-check-") as tmp:
        copy = os.path.join(tmp, "Dew.sqlite")
        shutil.copyfile(db_path, copy)   # a missing database raises here: never let SQLite make an empty one
        for side in ("-wal", "-journal"):
            try:
                shutil.copyfile(db_path + side, copy + side)
            except FileNotFoundError:
                continue
        for name in os.listdir(tmp):
            os.chmod(os.path.join(tmp, name), 0o600)
        return read_secrets(copy)


def read_secrets(db_path):
    con = sqlite3.connect(db_path)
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


def stop(signum, frame):
    raise SystemExit(2)   # unwinds through secrets(), so its private copy is removed; 2 = the check could not run


def main():
    for signum in (signal.SIGTERM, signal.SIGHUP):
        signal.signal(signum, stop)
    redact = "--redact" in sys.argv
    if redact:
        sys.argv.remove("--redact")
    if len(sys.argv) < 3:
        print(__doc__, file=sys.stderr)
        return 2
    try:
        needles = secrets(sys.argv[1])
    except (sqlite3.Error, OSError) as e:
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
