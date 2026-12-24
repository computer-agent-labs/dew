#!/usr/bin/env python3
"""Fail if a tested app bundle still owns processes after exit.

Only compares executable command prefixes and the profile argument; never prints other processes' args.
With --profile, only that launch's processes count (the app and all its helpers name it in --user-data-dir), so background
runs side by side from one build don't see each other. Without it the caller must use a dedicated app artifact and hold
the exclusive GUI lock.
"""
import argparse
import json
from pathlib import Path
import re
import subprocess
import sys


def profile_paths(profile):
    """The profile as a process may name it: /tmp is /private/tmp."""
    return {str(profile.absolute()), str(profile.resolve())}


def in_profile(command, paths):
    # The app passes the profile, its helpers the profile's Chromium folder. A whole path: another run's can start with this one's.
    return any(re.search(r'(?:^| )--user-data-dir=' + re.escape(path) + r'(?:/[^ ]*)?(?: |$)', command) for path in paths)


parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('app', type=Path)
parser.add_argument('output', type=Path)
parser.add_argument('--profile', type=Path, help="this launch's --user-data-dir")
args = parser.parse_args()
prefixes = {str(args.app.absolute()) + '/Contents/', str(args.app.resolve()) + '/Contents/'}
paths = profile_paths(args.profile) if args.profile else None
remaining = []
# Other processes' command lines are their own bytes, not always UTF-8 (a test name cut inside a character, say).
for line in subprocess.check_output(['ps', '-axo', 'pid=,command='], encoding='utf-8', errors='replace').splitlines():
    parts = line.strip().split(None, 1)
    if len(parts) == 2 and any(parts[1].startswith(p) for p in prefixes):
        if paths is None or in_profile(parts[1], paths):
            remaining.append(int(parts[0]))
args.output.write_text(json.dumps({'remainingCount': len(remaining), 'remainingPIDs': remaining}, indent=2) + '\n')
print(f'Process drainage: {len(remaining)} remaining for the tested app')
sys.exit(1 if remaining else 0)
