"""The Python that scripts/run-e2e.sh runs must work on Python 3.9: the test Macs have 3.9 and get no other.

Run it with Python 3.9 itself, which is /usr/bin/python3 on a Mac: a newer Python cannot refuse everything that 3.9
lacks (it still accepts its own f-string forms).   /usr/bin/python3 Tests/E2E/tools/test-e2e-tools-python39.py"""
import ast
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile
import unittest

TOOLS = Path(__file__).resolve().parent
ROOT = TOOLS.parents[2]
# Every Python file scripts/run-e2e.sh starts. A new one belongs in this list.
ON_THE_E2E_PATH = ['build-manifest.py', 'check-process-drain.py', 'profile-leak-check.py']
# How often each script on the path names python3: the three tools, and the one inline script. A new use shows up here.
PYTHON_USES = {'scripts/run-e2e.sh': 3, 'scripts/e2e-background.sh': 1, 'scripts/with-gui-lock.sh': 0}
# Names that do not exist in Python 3.9's standard library.
NEWER_THAN_39 = re.compile(r'\b(file_digest|tomllib|pairwise|bit_count|datetime\.UTC|ExceptionGroup|TaskGroup|strict=)')


class RunsOnPython39(unittest.TestCase):
    def sources(self):
        found = {name: (TOOLS / name).read_text() for name in ON_THE_E2E_PATH}
        # The one inline script: the desktop pick in scripts/e2e-background.sh.
        inline = re.search(r"python3 -c '\n(.*?)' \"\$DEW_BG_DESKTOP\"", (ROOT / 'scripts/e2e-background.sh').read_text(), re.S)
        self.assertIsNotNone(inline, 'the inline script in scripts/e2e-background.sh was not found')
        found['e2e-background.sh (inline)'] = inline.group(1)
        return found

    def test_the_list_matches_run_e2e(self):
        started = set(re.findall(r'python3 "\$ROOT/Tests/E2E/tools/([\w-]+\.py)"', (ROOT / 'scripts/run-e2e.sh').read_text()))
        self.assertEqual(started, set(ON_THE_E2E_PATH))
        for script, uses in PYTHON_USES.items():
            with self.subTest(script):
                self.assertEqual((ROOT / script).read_text().count('python3'), uses,
                                 'a new use of python3: check it runs on Python 3.9, then add it to this test')

    def test_syntax_is_python39(self):
        for name, text in self.sources().items():
            with self.subTest(name):
                ast.parse(text, feature_version=(3, 9))

    def test_no_newer_library_names(self):
        for name, text in self.sources().items():
            with self.subTest(name):
                self.assertIsNone(NEWER_THAN_39.search(text))


class BuildManifest(unittest.TestCase):
    def test_hashes_are_the_files_own(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            root, app, tools = tmp / 'root', tmp / 'Dew.app', tmp / 'bin'
            framework = app / 'Contents/Frameworks/Chromium Embedded Framework.framework'
            for folder in (root / 'scripts', app / 'Contents/MacOS', framework / 'Resources', tools):
                folder.mkdir(parents=True)
            executable = os.urandom(3 * (1 << 20) + 17)   # more than one piece, and not a whole number of pieces
            engine = os.urandom(1 << 20)
            (app / 'Contents/MacOS/Dew').write_bytes(executable)
            (framework / 'Chromium Embedded Framework').write_bytes(engine)
            (app / 'Contents/Info.plist').write_bytes(plistlib.dumps(
                dict(CFBundleExecutable='Dew', CFBundleShortVersionString='1.2', CFBundleVersion='34')))
            (framework / 'Resources/Info.plist').write_bytes(plistlib.dumps(dict(DewEngineBuild='test')))
            (root / 'scripts/one.sh').write_text('echo one\n')
            git = ['git', '-C', str(root), '-c', 'user.name=test', '-c', 'user.email=test@example.invalid']
            subprocess.run(git + ['init', '-q'], check=True)
            subprocess.run(git + ['add', '.'], check=True)
            subprocess.run(git + ['-c', 'commit.gpgsign=false', 'commit', '-q', '-m', 'one'], check=True)
            if sys.platform != 'darwin':   # sw_vers exists on a Mac only
                (tools / 'sw_vers').write_text('#!/bin/sh\necho 0\n')
                (tools / 'sw_vers').chmod(0o755)
            output = tmp / 'build-identity.json'
            subprocess.run([sys.executable, str(TOOLS / 'build-manifest.py'), str(app), str(root), str(output)], check=True,
                           env=dict(os.environ, PATH=str(tools) + os.pathsep + os.environ['PATH']))
            data = json.loads(output.read_text())
            self.assertEqual(data['executableSHA256'], hashlib.sha256(executable).hexdigest())
            self.assertEqual(data['engineSHA256'], hashlib.sha256(engine).hexdigest())
            self.assertEqual(data['engineBuild'], 'test')
            self.assertEqual((data['version'], data['build']), ('1.2', '34'))
            self.assertEqual(len(data['sourceRevision']), 40)


if __name__ == '__main__':
    unittest.main()
