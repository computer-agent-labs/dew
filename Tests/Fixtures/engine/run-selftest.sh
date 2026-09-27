#!/bin/zsh
# Runs engine self-tests in the harness under the shared GUI lock.
# Usage: Tests/Fixtures/engine/run-selftest.sh <suite|all> [out-dir] [extra app args...]
# Env: SELFTEST_TIMEOUT (seconds, default 600), SELFTEST_NO_INPROC_GPU=1 (production GPU mode),
#      SELFTEST_ENV="VAR=value ..." (app environment, e.g. DEW_ENGINE_TOOLBAR=1)
set -u
setopt nullglob
ROOT="${0:A:h:h:h:h}"
SUITE="${1:-smoke}"
OUT="${2:-/tmp/dew-engine-selftest-$SUITE}"
(( $# >= 2 )) && shift 2 || shift $#
mkdir -p "$OUT"
rm -f "$OUT"/engine-selftest-*.json "$OUT"/intentional-renderer-crashes.txt
DATA="/tmp/dew-engine-data-$SUITE-$$"
# The lock owner line must stay single-line: invoke the inner script with plain arguments.
"$ROOT/scripts/with-gui-lock.sh" "$ROOT/Tests/Fixtures/engine/selftest-inner.sh" "$SUITE" "$OUT" "$DATA" "$@"
cp "$DATA/Chromium/dew-engine.log" "$OUT/dew-engine.log" 2>/dev/null
cp "$DATA/Chromium/chromium.log" "$OUT/chromium.log" 2>/dev/null
# Crash reports written for this app process (or its helpers) — quitting must not crash.
sleep 4
python3 "$ROOT/Tests/Fixtures/engine/check-crash-reports.py" "$OUT"
for f in "$OUT"/engine-selftest-*.json; do
  python3 - "$f" <<'PY'
import json,sys
d=json.load(open(sys.argv[1]))
print('%s: pass=%d fail=%d envBlocked=%d (%.1fs)'%(sys.argv[1],d['pass'],d['fail'],d['envBlocked'],d['seconds']))
for c in d['checks']:
  if c['status']!='pass': print('  %s %s/%s: %s'%(c['status'].upper(),c['suite'],c['name'],c['detail'][:400]))
PY
done
