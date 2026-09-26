#!/bin/zsh
# Runs engine self-tests in the harness under the shared GUI lock.
# Usage: Tests/Fixtures/engine/run-selftest.sh <suite|all> [out-dir] [extra app args...]
# Env: SELFTEST_TIMEOUT (seconds, default 600), SELFTEST_NO_INPROC_GPU=1 (production GPU mode)
set -u
setopt nullglob
ROOT="${0:A:h:h:h:h}"
SUITE="${1:-smoke}"
OUT="${2:-/tmp/dew-engine-selftest-$SUITE}"
(( $# >= 2 )) && shift 2 || shift $#
mkdir -p "$OUT"
rm -f "$OUT"/engine-selftest-*.json
DATA="/tmp/dew-engine-data-$SUITE-$$"
# The lock owner line must stay single-line: invoke the inner script with plain arguments.
"$ROOT/scripts/with-gui-lock.sh" "$ROOT/Tests/Fixtures/engine/selftest-inner.sh" "$SUITE" "$OUT" "$DATA" "$@"
cp "$DATA/Chromium/dew-engine.log" "$OUT/dew-engine.log" 2>/dev/null
cp "$DATA/Chromium/chromium.log" "$OUT/chromium.log" 2>/dev/null
# Crash reports written for this app process (or its helpers) — quitting must not crash.
sleep 4
python3 - "$OUT" <<'PY'
import json, os, glob, sys
out = sys.argv[1]
try: pid = int(open(os.path.join(out, 'app.pid')).read().strip())
except Exception: sys.exit(0)
crashes = []
for f in glob.glob(os.path.expanduser('~/Library/Logs/DiagnosticReports/Dew*.ips')):
  try:
    raw = open(f).read(); body = json.loads(raw.split('\n', 1)[1])
  except Exception: continue
  if body.get('pid') == pid or body.get('parentPid') == pid:
    t = body['threads'][body.get('faultingThread', 0)]
    syms = [fr.get('symbol', '?') for fr in t['frames'] if not fr.get('symbol', '').startswith('<dedup')][:4]
    crashes.append('%s: %s' % (os.path.basename(f), ' < '.join(syms)))
log = open(os.path.join(out, 'dew-engine.log'), errors='replace').read() if os.path.exists(os.path.join(out, 'dew-engine.log')) else ''
shut = [l for l in log.splitlines() if 'shutdown' in l][-4:]
for c in crashes: print('CRASH REPORT', c)
print('shutdown log:', ' | '.join(shut))
for jf in glob.glob(os.path.join(out, 'engine-selftest-*.json')):
  d = json.load(open(jf))
  if not any(c['name'] == 'no-crash-report' for c in d['checks']):
    d['checks'].append({'suite': 'process', 'name': 'no-crash-report', 'status': 'fail' if crashes else 'pass',
                        'detail': '; '.join(crashes) or ('clean exit; ' + ' | '.join(shut)), 'ms': 0})
    d['pass' if not crashes else 'fail'] += 1
    json.dump(d, open(jf, 'w'), indent=2, sort_keys=True)
PY
for f in "$OUT"/engine-selftest-*.json; do
  python3 - "$f" <<'PY'
import json,sys
d=json.load(open(sys.argv[1]))
print('%s: pass=%d fail=%d envBlocked=%d (%.1fs)'%(sys.argv[1],d['pass'],d['fail'],d['envBlocked'],d['seconds']))
for c in d['checks']:
  if c['status']!='pass': print('  %s %s/%s: %s'%(c['status'].upper(),c['suite'],c['name'],c['detail'][:400]))
PY
done
