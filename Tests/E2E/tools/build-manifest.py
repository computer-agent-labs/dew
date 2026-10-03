#!/usr/bin/env python3
"""Record build identity without browsing/profile data."""
import hashlib
import json
from pathlib import Path
import plistlib
import subprocess
import sys

app, root, output = map(Path, sys.argv[1:])

def sha(path):
    with path.open('rb') as f:
        return hashlib.file_digest(f, 'sha256').hexdigest()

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
data = {'app': str(app.resolve()), 'sourceRevision': command('git', '-C', str(root), 'rev-parse', 'HEAD'),
        'sourceTreeSHA256': source_hash.hexdigest(),
        'trackedDiffSHA256': hashlib.sha256(subprocess.check_output(['git', '-C', str(root), 'diff', 'HEAD', '--', 'Sources', 'Tests', 'Config', 'project.yml'])).hexdigest(),
        'executableSHA256': sha(app / 'Contents/MacOS' / info['CFBundleExecutable']),
        'engineSHA256': sha(fw / 'Chromium Embedded Framework'),
        'patches': plistlib.loads((fw / 'Resources/Info.plist').read_bytes()).get('DewChromiumPatches', []),
        'version': info['CFBundleShortVersionString'], 'build': info['CFBundleVersion'],
        'os': command('sw_vers', '-productVersion'), 'osBuild': command('sw_vers', '-buildVersion'),
        'architecture': command('uname', '-m')}
output.write_text(json.dumps(data, indent=2) + '\n')
