#!/bin/zsh
# Runs engine self-tests in the harness under the shared GUI lock.
# Usage: Tests/Fixtures/engine/run-selftest.sh <suite|all> [out-dir] [extra app args...]
# Env: SELFTEST_TIMEOUT (seconds, default 600), SELFTEST_NO_INPROC_GPU=1 (production GPU mode),
#      SELFTEST_ENV="VAR=value ..." (app environment, e.g. DEW_ENGINE_TOOLBAR=1)
set -u
setopt nullglob
ROOT="${0:A:h:h:h:h}"
# Keep the place in the GUI queue through crash/process checks and profile cleanup. In background mode, other background
# runs go side by side.
if [[ "${1:-}" != "--locked" ]]; then
  source "$ROOT/scripts/e2e-background.sh"
  exec "$ROOT/scripts/with-gui-lock.sh" ${${DEW_BG:#0}:+--background} "$0" --locked "$@"
fi
shift
SUITE="${1:-smoke}"
OUT="${2:-/tmp/dew-engine-selftest-$SUITE-$$}"
# Launch Services does not preserve this shell's working directory for app arguments.
OUT="${OUT:A}"
(( $# >= 2 )) && shift 2 || shift $#
mkdir -p "$OUT"
python3 "$ROOT/Tests/E2E/tools/build-manifest.py" "${SELFTEST_APP:-$ROOT/build/DerivedData/Build/Products/Debug/Dew.app}" "$ROOT" "$OUT/build-identity.json" || exit 2
rm -f "$OUT"/engine-selftest-*.json "$OUT"/intentional-renderer-crashes.txt "$OUT/killed" "$OUT/shutdown-forced"
DATA="/tmp/dew-engine-data-$SUITE-$$"
"$ROOT/Tests/Fixtures/engine/selftest-inner.sh" "$SUITE" "$OUT" "$DATA" "$@"
rc=$?
cp "$DATA/Chromium/dew-engine.log" "$OUT/dew-engine.log" 2>/dev/null
cp "$DATA/Chromium/chromium.log" "$OUT/chromium.log" 2>/dev/null
# Crash reports written for this app process (or its helpers) — quitting must not crash.
sleep 4
python3 "$ROOT/Tests/E2E/tools/check-process-drain.py" "${SELFTEST_APP:-$ROOT/build/DerivedData/Build/Products/Debug/Dew.app}" "$OUT/process-drain.json" --profile "$DATA" || rc=1
python3 "$ROOT/Tests/Fixtures/engine/check-crash-reports.py" "$OUT" || rc=1
for f in "$OUT"/engine-selftest-*.json; do
  python3 - "$f" <<'PY'
import json,sys
d=json.load(open(sys.argv[1]))
print('%s: pass=%d fail=%d envBlocked=%d (%.1fs)'%(sys.argv[1],d['pass'],d['fail'],d['envBlocked'],d['seconds']))
for c in d['checks']:
  if c['status']!='pass': print('  %s %s/%s: %s'%(c['status'].upper(),c['suite'],c['name'],c['detail'][:400]))
PY
done

python3 - "$OUT" <<'PY_CHECK'
import json, pathlib, sys
out = pathlib.Path(sys.argv[1])
reports = list(out.glob('engine-selftest-*.json'))
failed = not reports or (out / 'killed').exists() or (out / 'shutdown-forced').exists()
blocked = False
for report in reports:
    d = json.loads(report.read_text())
    failed |= bool(d['fail'])
    blocked |= bool(d['envBlocked'])
log = out / 'dew-engine.log'
log_text = log.read_text(errors='replace') if log.exists() else ''
failed |= 'shutdown complete:' not in log_text or 'skipping CefShutdown' in log_text
sys.exit(1 if failed else 3 if blocked else 0)
PY_CHECK
report_rc=$?
if (( report_rc == 1 )); then rc=1
elif (( report_rc == 3 && rc == 0 )); then rc=3; fi
rm -rf "$DATA"
exit $rc
