#!/bin/zsh
# Session persistence check: run 1 seeds demo data, reorders (drag scenario) and quits (sync flush);
# run 2 relaunches the SAME profile and dumps what was restored. GUI-locked; kills only its own instance.
set -u
ROOT=${0:A:h:h}
APP=${APP:-$ROOT/build/DerivedData/Build/Products/Debug/Dew.app}
source "$ROOT/scripts/e2e-background.sh"
PROFILE=/tmp/dew-ui-restore-$$
OUT=${1:-/tmp/dew-restore.json}
rm -f "$OUT"
cat > /tmp/dew-ui-restore-run-$$.sh <<INNER
#!/bin/zsh
wait_own() { for i in {1..240}; do sleep 0.5; pgrep -f "Contents/MacOS/Dew --mock-engine --user-data-dir=$PROFILE" >/dev/null || return; done; kill \$(pgrep -f "Contents/MacOS/Dew --mock-engine --user-data-dir=$PROFILE") 2>/dev/null; }
open -n $BG_OPEN_STR '$APP' --args $BG_ARGS_STR --mock-engine --user-data-dir=$PROFILE --reset-state --ui-demo --ui-scenario=main,toast --ui-snapshot-dir=/tmp/dew-restore-snaps-$$
wait_own
open -n $BG_OPEN_STR '$APP' --args $BG_ARGS_STR --mock-engine --user-data-dir=$PROFILE --ui-dump-session=$OUT
wait_own
INNER
chmod +x /tmp/dew-ui-restore-run-$$.sh
"$ROOT/scripts/with-gui-lock.sh" /tmp/dew-ui-restore-run-$$.sh 2>/dev/null
rm -f /tmp/dew-ui-restore-run-$$.sh
cat "$OUT"
