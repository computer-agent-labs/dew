#!/usr/bin/env python3
"""Record build identity without browsing/profile data.

The engine and executable hashes are the app's. sourceRevision / sourceTreeSHA256 / trackedDiffSHA256 describe `root`
as it is when this runs, so they describe the app only when it runs right after building from `root`. To show two
apps differ only in their engine, compare the apps (compare-app-builds.py)."""
import hashlib
import json
from pathlib import Path
import plistlib
import subprocess
import sys

app, root, output = map(Path, sys.argv[1:])

def sha(path):
    # Read in pieces: hashlib's one-call form needs Python 3.11; macOS 15's own python3 (the macOS 15
    # VM runs) and the test Macs have Python 3.9.
    digest = hashlib.sha256()
    with path.open('rb') as f:
        for chunk in iter(lambda: f.read(1 << 20), b''):
            digest.update(chunk)
    return digest.hexdigest()

def engine_label(engine, name, default=None):
    # The engine's own labels (scripts/build-codec-cef.sh): Dew<name>. Self-contained: release tooling runs this file
    # on its own.
    return engine.get('Dew' + name, default)

def command(*args):
    return subprocess.check_output(args).decode().strip()

paths = subprocess.check_output(['git', '-C', str(root), 'ls-files', '-z', '--cached', '--others', '--exclude-standard', '--', 'Sources', 'Tests', 'Config', 'scripts', 'project.yml']).split(b'\0')
source_hash = hashlib.sha256()
for name in sorted(set(filter(None, paths))):
    path = root / name.decode()
    if path.is_file():
        source_hash.update(name + b'\0' + path.read_bytes() + b'\0')

info = plistlib.loads((app / 'Contents/Info.plist').read_bytes())
fw = app / 'Contents/Frameworks/Chromium Embedded Framework.framework'
engine = plistlib.loads((fw / 'Resources/Info.plist').read_bytes())
data = {'app': str(app.resolve()), 'sourceRevision': command('git', '-C', str(root), 'rev-parse', 'HEAD'),
        'sourceTreeSHA256': source_hash.hexdigest(),
        'trackedDiffSHA256': hashlib.sha256(subprocess.check_output(['git', '-C', str(root), 'diff', 'HEAD', '--', 'Sources', 'Tests', 'Config', 'project.yml'])).hexdigest(),
        'executableSHA256': sha(app / 'Contents/MacOS' / info['CFBundleExecutable']),
        'engineSHA256': sha(fw / 'Chromium Embedded Framework'),
        'patches': engine_label(engine, 'ChromiumPatches', []), 'engineBuild': engine_label(engine, 'EngineBuild', 'dev'),
        'engineSourceStateSHA256': engine_label(engine, 'SourceStateSHA256'),
        'version': info['CFBundleShortVersionString'], 'build': info['CFBundleVersion'],
        'os': command('sw_vers', '-productVersion'), 'osBuild': command('sw_vers', '-buildVersion'),
        'architecture': command('uname', '-m')}
output.write_text(json.dumps(data, indent=2) + '\n')
