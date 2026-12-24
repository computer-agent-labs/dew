"""The Python that scripts/run-e2e.sh runs must work on Python 3.9: the test Macs have 3.9 and get no other.

Run it with Python 3.9 itself, which is /usr/bin/python3 on a Mac: a newer Python cannot refuse everything that 3.9
lacks (it still accepts its own f-string forms).   /usr/bin/python3 Tests/E2E/tools/test-e2e-tools-python39.py

Covered: the Python files and the inline script that the shell scripts start. Not covered: the small native-messaging
host the `engine` spec writes to disk itself and the engine starts (E2EContext.echoNativeHost in EngineSuite.swift)."""
import ast
import hashlib
import importlib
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
ON_THE_E2E_PATH = ['build-manifest.py', 'check-process-drain.py', 'engine-guard-kill.py', 'engine-guard-refusal.py',
                   'profile-leak-check.py']
# How often each script on the path names python3: the five tools, and the one inline script. A new use shows up here.
PYTHON_USES = {'scripts/run-e2e.sh': 6, 'scripts/e2e-background.sh': 1, 'scripts/with-gui-lock.sh': 0}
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

    def test_no_union_written_with_a_bar(self):
        # `X | None` in an annotation or in isinstance() parses as Python 3.9 and then fails when 3.9 runs it.
        for name, text in self.sources().items():
            tree = ast.parse(text)
            later = any(isinstance(n, ast.ImportFrom) and n.module == '__future__' and any(a.name == 'annotations' for a in n.names)
                        for n in tree.body)   # then annotations are never run
            places = []
            for node in ast.walk(tree):
                if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)) and not later:
                    a = node.args
                    places += [x.annotation for x in a.posonlyargs + a.args + a.kwonlyargs + [a.vararg, a.kwarg] if x] + [node.returns]
                elif isinstance(node, ast.AnnAssign) and not later:
                    places.append(node.annotation)
                elif isinstance(node, ast.Call) and isinstance(node.func, ast.Name) and node.func.id == 'isinstance' and len(node.args) > 1:
                    places.append(node.args[1])
            bars = [n.lineno for place in places if place is not None for n in ast.walk(place)
                    if isinstance(n, ast.BinOp) and isinstance(n.op, ast.BitOr)]
            with self.subTest(name):
                self.assertEqual(bars, [], 'a union written with | needs Python 3.10: use Optional or Union')

    @unittest.skipUnless(sys.version_info[:2] == (3, 9), 'asks Python 3.9 itself whether each library name exists: run it with 3.9')
    def test_every_library_name_exists_on_python39(self):
        for name, text in self.sources().items():
            tree = ast.parse(text)
            bound = {}   # a name an import binds -> the module or class it is on this Python
            for node in ast.walk(tree):
                if isinstance(node, ast.Import):
                    for a in node.names:
                        with self.subTest(name, module=a.name):
                            module = importlib.import_module(a.name)
                            bound[a.asname or a.name.split('.')[0]] = module if a.asname else importlib.import_module(a.name.split('.')[0])
                elif isinstance(node, ast.ImportFrom) and node.module != '__future__':
                    with self.subTest(name, module=node.module):
                        module = importlib.import_module(node.module)
                        for a in node.names:
                            self.assertTrue(hasattr(module, a.name), '%s.%s does not exist on Python 3.9' % (node.module, a.name))
                            bound[a.asname or a.name] = getattr(module, a.name, None)
            for node in ast.walk(tree):
                if isinstance(node, ast.Attribute) and isinstance(node.value, ast.Name):
                    owner = bound.get(node.value.id)
                    if isinstance(owner, type) or type(owner).__name__ == 'module':
                        with self.subTest(name, line=node.lineno):
                            self.assertTrue(hasattr(owner, node.attr), '%s.%s does not exist on Python 3.9' % (node.value.id, node.attr))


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
            (root / 'scripts/one.sh').write_text('echo one\n')
            git = ['git', '-C', str(root), '-c', 'user.name=test', '-c', 'user.email=test@example.invalid']
            subprocess.run(git + ['init', '-q'], check=True)
            subprocess.run(git + ['add', '.'], check=True)
            subprocess.run(git + ['-c', 'commit.gpgsign=false', 'commit', '-q', '-m', 'one'], check=True)
            if sys.platform != 'darwin':   # sw_vers exists on a Mac only
                (tools / 'sw_vers').write_text('#!/bin/sh\necho 0\n')
                (tools / 'sw_vers').chmod(0o755)
            output = tmp / 'build-identity.json'
            # The engine's labels: Dew<Name>.
            for label, labels, build, patches in (
                    ('labels', dict(DewEngineBuild='test', DewChromiumPatches=['0001-a']), 'test', ['0001-a']),
                    ('none (stock)', {}, 'dev', [])):
                with self.subTest(label):
                    (framework / 'Resources/Info.plist').write_bytes(plistlib.dumps(labels))
                    subprocess.run([sys.executable, str(TOOLS / 'build-manifest.py'), str(app), str(root), str(output)],
                                   check=True, env=dict(os.environ, PATH=str(tools) + os.pathsep + os.environ['PATH']))
                    data = json.loads(output.read_text())
                    self.assertEqual((data['engineBuild'], data['patches']), (build, patches))
            self.assertEqual(data['executableSHA256'], hashlib.sha256(executable).hexdigest())
            self.assertEqual(data['engineSHA256'], hashlib.sha256(engine).hexdigest())
            self.assertEqual((data['version'], data['build']), ('1.2', '34'))
            self.assertEqual(len(data['sourceRevision']), 40)



class ProcessDrain(unittest.TestCase):
    def test_reads_command_lines_that_are_not_utf8(self):
        # Another process's command line is its own bytes: a test name with ⌘ in it, cut in the middle of the character,
        # read with the test Macs' C locale. The tested app's own process still counts.
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            app, profile, tools, output = tmp / 'Dew.app', tmp / 'profile', tmp / 'bin', tmp / 'process-drain.json'
            tools.mkdir()
            (tools / 'ps').write_bytes(b'#!/bin/sh\n'
                                       b'printf \'  7 /bin/zsh run-e2e.sh --launch-phase autofill/list: zoom \\342\\214\\n\'\n'
                                       b'printf \'  8 %s/Contents/MacOS/Dew --e2e=autofill/list: \\342\\214\\230+ --user-data-dir=%s\\n\' "$APP" "$PROFILE"\n')
            (tools / 'ps').chmod(0o755)
            env = dict(os.environ, PATH=str(tools) + os.pathsep + os.environ['PATH'], APP=str(app), PROFILE=str(profile),
                       LC_ALL='C', LANG='C')
            run = subprocess.run([sys.executable, str(TOOLS / 'check-process-drain.py'), str(app), str(output), '--profile', str(profile)],
                                 env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            self.assertNotIn(b'Traceback', run.stderr, run.stderr.decode('utf-8', 'replace'))
            self.assertEqual(run.returncode, 1)
            self.assertEqual(json.loads(output.read_text()), {'remainingCount': 1, 'remainingPIDs': [8]})

if __name__ == '__main__':
    unittest.main()
