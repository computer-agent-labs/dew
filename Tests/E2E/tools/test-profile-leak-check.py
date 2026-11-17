"""The privacy check (profile-leak-check.py) reads a snapshot database the way it is found on a Mac, and fails closed.

A snapshot is a read-only folder whose Dew.sqlite is in write-ahead-log mode, often with a -wal and no -shm. The
check reads a private copy, so it must: read such a folder, catch a string that is only in the -wal, withhold when the
database is missing, read a WAL database with neither -wal nor -shm, and remove its copy every time (also on an error
or SIGTERM). Uses only what Python 3.9 has: run it with /usr/bin/python3 on a Mac too.

  python3 Tests/E2E/tools/test-profile-leak-check.py"""
import importlib.util
import os
from pathlib import Path
import signal
import sqlite3
import stat
import subprocess
import sys
import tempfile
import unittest

TOOL = Path(__file__).resolve().parent / 'profile-leak-check.py'
IN_DB = 'https://db-only.fixture.example/page'
IN_WAL = 'https://wal-only.fixture.example/page'


def load_tool():
    spec = importlib.util.spec_from_file_location('profile_leak_check', str(TOOL))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def make_profile(folder, wal_row):
    """A WAL-mode Dew.sqlite in `folder`. With wal_row, one tab is only in the -wal, which is kept: the files are
    copied while the writer is still open, as a snapshot of a running app would be. Without it, the -wal is gone."""
    work = Path(tempfile.mkdtemp(prefix='dew-leak-fixture-'))
    db = work / 'Dew.sqlite'
    con = sqlite3.connect(str(db))
    con.execute('PRAGMA journal_mode=WAL')
    con.execute('PRAGMA wal_autocheckpoint=0')
    con.executescript('''
        CREATE TABLE workspace (title TEXT);
        CREATE TABLE tab (url TEXT, title TEXT, overriddenTitle TEXT, faviconURL TEXT, lockedURL TEXT);
        CREATE TABLE historyItem (url TEXT, title TEXT, overriddenTitle TEXT, faviconURL TEXT);
        CREATE TABLE historyVisit (title TEXT);
        CREATE TABLE appState (key TEXT, value TEXT);
    ''')
    con.execute('INSERT INTO tab (url) VALUES (?)', (IN_DB,))
    con.commit()
    con.execute('PRAGMA wal_checkpoint(TRUNCATE)')
    if wal_row:
        con.execute('INSERT INTO tab (url) VALUES (?)', (IN_WAL,))
        con.commit()
        for name in ('Dew.sqlite', 'Dew.sqlite-wal'):
            (folder / name).write_bytes((work / name).read_bytes())
        con.close()
    else:
        con.close()   # the last close checkpoints and deletes the -wal
        (folder / 'Dew.sqlite').write_bytes(db.read_bytes())
    for name in os.listdir(str(work)):
        os.remove(str(work / name))
    os.rmdir(str(work))


class LeakCheck(unittest.TestCase):
    def setUp(self):
        self.root = Path(tempfile.mkdtemp(prefix='dew-leak-test-'))
        self.snapshot = self.root / 'snapshot'
        self.out = self.root / 'out'
        self.tmp = self.root / 'tmp'   # the tool's TMPDIR: its copy must be gone from here after every run
        for folder in (self.snapshot, self.out, self.tmp):
            folder.mkdir()
        self.db = self.snapshot / 'Dew.sqlite'

    def tearDown(self):
        self.snapshot.chmod(0o755)
        for root, dirs, names in os.walk(str(self.root), topdown=False):
            for name in names:
                os.remove(os.path.join(root, name))
            for name in dirs:
                os.rmdir(os.path.join(root, name))
        os.rmdir(str(self.root))

    def read_only(self):
        self.snapshot.chmod(0o555)

    def run_tool(self, *extra):
        result = subprocess.run([sys.executable, str(TOOL), str(self.db), str(self.out)] + list(extra),
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE, universal_newlines=True,
                                env=dict(os.environ, TMPDIR=str(self.tmp)))
        for text in (result.stdout, result.stderr):
            self.assertNotIn('fixture.example', text, 'the check printed a profile string')
        self.assertEqual(os.listdir(str(self.tmp)), [], 'the private copy was left behind')
        self.assertEqual(sorted(os.listdir(str(self.snapshot))), sorted(self.snapshot_files), 'the snapshot was written to')
        return result

    def leak(self, value):
        (self.out / 'results.json').write_text('{"assertion": "saw %s"}\n' % value)

    def test_read_only_folder_with_wal_and_no_shm_reads(self):
        make_profile(self.snapshot, wal_row=True)
        self.snapshot_files = ['Dew.sqlite', 'Dew.sqlite-wal']
        self.read_only()
        (self.out / 'results.json').write_text('{"assertion": "nothing private"}\n')
        result = self.run_tool()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(' 0 matches', result.stdout)
        self.leak(IN_DB)
        self.assertEqual(self.run_tool().returncode, 1)

    def test_a_string_only_in_the_wal_is_caught(self):
        make_profile(self.snapshot, wal_row=True)
        self.snapshot_files = ['Dew.sqlite', 'Dew.sqlite-wal']
        self.assertNotIn(IN_WAL.encode(), self.db.read_bytes())
        self.assertIn(IN_WAL.encode(), (self.snapshot / 'Dew.sqlite-wal').read_bytes())
        self.read_only()
        self.leak(IN_WAL)
        result = self.run_tool()
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertNotIn(' 0 matches', result.stdout)

    def test_a_missing_database_is_withheld(self):
        self.snapshot_files = []
        self.read_only()
        self.leak(IN_DB)
        result = self.run_tool()
        self.assertEqual(result.returncode, 2)
        self.assertIn('cannot read the profile copy (FileNotFoundError)', result.stderr)

    def test_a_wal_database_with_no_wal_and_no_shm_reads(self):
        make_profile(self.snapshot, wal_row=False)
        self.snapshot_files = ['Dew.sqlite']
        self.assertEqual(self.db.read_bytes()[18:20], b'\x02\x02', 'the fixture is not in WAL mode')
        self.read_only()
        self.leak(IN_DB)
        result = self.run_tool()
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)

    def test_an_unreadable_database_is_withheld_and_its_copy_removed(self):
        self.db.write_bytes(b'not a database' * 100)
        self.snapshot_files = ['Dew.sqlite']
        self.read_only()
        result = self.run_tool()
        self.assertEqual(result.returncode, 2)
        self.assertIn('cannot read the profile copy (DatabaseError)', result.stderr)

    def test_the_copy_is_private_and_removed_on_an_error(self):
        make_profile(self.snapshot, wal_row=True)
        tool = load_tool()
        seen = {}

        def inspect(copy):
            folder = os.path.dirname(copy)
            seen['folder'] = folder
            seen['modes'] = {name: stat.S_IMODE(os.stat(os.path.join(folder, name)).st_mode) for name in os.listdir(folder)}
            seen['folder mode'] = stat.S_IMODE(os.stat(folder).st_mode)
            raise sqlite3.OperationalError('stop here')

        tool.read_secrets = inspect
        old = os.environ.get('TMPDIR')
        os.environ['TMPDIR'] = str(self.tmp)
        tempfile.tempdir = None
        try:
            with self.assertRaises(sqlite3.OperationalError):
                tool.secrets(str(self.db))
        finally:
            if old is None:
                del os.environ['TMPDIR']
            else:
                os.environ['TMPDIR'] = old
            tempfile.tempdir = None
        self.assertEqual(os.path.realpath(os.path.dirname(seen['folder'])), os.path.realpath(str(self.tmp)))   # /var is a link on a Mac
        self.assertEqual(seen['folder mode'], 0o700)
        self.assertEqual(seen['modes'], {'Dew.sqlite': 0o600, 'Dew.sqlite-wal': 0o600})
        self.assertEqual(os.listdir(str(self.tmp)), [])

    def test_the_copy_is_removed_on_sigterm(self):
        make_profile(self.snapshot, wal_row=True)
        child = ('import importlib.util, os, sys, time\n'
                 'spec = importlib.util.spec_from_file_location("t", sys.argv[1]); t = importlib.util.module_from_spec(spec)\n'
                 'spec.loader.exec_module(t)\n'
                 'def wait(copy):\n'
                 '    print(os.path.dirname(copy), flush=True); time.sleep(60)\n'
                 't.read_secrets = wait\n'
                 'sys.argv = ["profile-leak-check.py", sys.argv[2], sys.argv[3]]\n'
                 'sys.exit(t.main())\n')
        process = subprocess.Popen([sys.executable, '-c', child, str(TOOL), str(self.db), str(self.out)],
                                   stdout=subprocess.PIPE, universal_newlines=True, env=dict(os.environ, TMPDIR=str(self.tmp)))
        try:
            folder = process.stdout.readline().strip()
            self.assertTrue(os.path.isdir(folder))
            process.send_signal(signal.SIGTERM)
            self.assertEqual(process.wait(timeout=20), 2)
        finally:
            if process.poll() is None:
                process.kill()
            process.stdout.close()
        self.assertFalse(os.path.exists(folder))
        self.assertEqual(os.listdir(str(self.tmp)), [])


if __name__ == '__main__':
    unittest.main()
