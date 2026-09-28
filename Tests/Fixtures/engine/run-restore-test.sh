#!/bin/zsh
# Unclean exit → relaunch on the same profile: Chromium must not restore or open any tab by itself (Dew owns tab
# persistence). Per signal (TERM, KILL): phase 1 opens tabs (+ the extension management page) and is killed, phase 2
# relaunches on the same profile and checks that no Chrome-created browser appeared.
# Usage: Tests/Fixtures/engine/run-restore-test.sh [out-dir] [signals...]   (GUI lock, ~1 min per signal)
set -u
ROOT="${0:A:h:h:h:h}"
OUT="${1:-/tmp/dew-engine-restore}"; (( $# )) && shift
SIGNALS=(${@:-TERM KILL})
mkdir -p "$OUT"
"$ROOT/scripts/with-gui-lock.sh" "$ROOT/Tests/Fixtures/engine/restore-inner.sh" "$OUT" ${SIGNALS[@]}
for f in "$OUT"/*/engine-selftest-restore-verify.json; do
  python3 - "$f" <<'PY'
import json,sys
d=json.load(open(sys.argv[1]))
print('%s: pass=%d fail=%d'%(sys.argv[1],d['pass'],d['fail']))
for c in d['checks']:
  print('  %s %s: %s'%(c['status'].upper(),c['name'],c['detail'][:300]))
PY
done
