#!/bin/zsh
# UI perf run: dev build + mock engine + 500 demo tabs (100 parents); UIPerf measures row build, drag frames over
# 200 rows, scroll steps and tab switches through the real code paths and writes JSON. GUI-locked; kills only itself.
# Usage: scripts/ui-perf.sh <out.json> [extra app args...]
#   UI_PERF_TABS=N   demo tabs besides the 10 the demo always has (default 490: a 500-page workspace)
set -u
ROOT=${0:A:h:h}
OUT=${1:-$ROOT/artifacts/perf/ui-sidebar-500.json}
(( $# >= 1 )) && shift 1
APP=${APP:-$ROOT/build/DerivedData/Build/Products/Debug/Dew.app}
source "$ROOT/scripts/e2e-background.sh"
PROFILE=/tmp/dew-ui-perf-$$
mkdir -p "${OUT:h}"; rm -f "$OUT"
cat > /tmp/dew-ui-perf-run-$$.sh <<INNER
#!/bin/zsh
open -n $BG_OPEN_STR '$APP' --args $BG_ARGS_STR --mock-engine --user-data-dir=$PROFILE --reset-state --ui-demo --ui-demo-tabs=${UI_PERF_TABS:-490} --ui-perf=$OUT $*
for i in {1..600}; do
  sleep 0.5
  pgrep -f 'Contents/MacOS/Dew --mock-engine --user-data-dir=$PROFILE' >/dev/null || break
done
pid=\$(pgrep -f 'Contents/MacOS/Dew --mock-engine --user-data-dir=$PROFILE')
[[ -n "\$pid" ]] && { echo "timeout: killing own app \$pid"; kill \$pid; }
INNER
chmod +x /tmp/dew-ui-perf-run-$$.sh
"$ROOT/scripts/with-gui-lock.sh" /tmp/dew-ui-perf-run-$$.sh 2>/dev/null
rm -f /tmp/dew-ui-perf-run-$$.sh
cat "$OUT" 2>/dev/null
