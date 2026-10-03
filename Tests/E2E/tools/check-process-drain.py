#!/usr/bin/env python3
"""Fail if an exclusively tested app bundle still owns processes after exit.

Only compares executable command prefixes; never prints other processes' args.
The caller must use a dedicated app artifact and hold the GUI test lock.
"""
import argparse
import json
from pathlib import Path
import subprocess
import sys

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('app', type=Path)
parser.add_argument('output', type=Path)
args = parser.parse_args()
prefixes = {str(args.app.absolute()) + '/Contents/', str(args.app.resolve()) + '/Contents/'}
remaining = []
for line in subprocess.check_output(['ps', '-axo', 'pid=,command='], text=True).splitlines():
    parts = line.strip().split(None, 1)
    if len(parts) == 2 and any(parts[1].startswith(p) for p in prefixes):
        remaining.append(int(parts[0]))
args.output.write_text(json.dumps({'remainingCount': len(remaining), 'remainingPIDs': remaining}, indent=2) + '\n')
print(f'Process drainage: {len(remaining)} remaining for the dedicated test app')
sys.exit(1 if remaining else 0)
