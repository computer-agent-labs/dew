#!/bin/zsh
# Inner launcher for run-quit-test.sh (runs under the GUI lock): RUNS consecutive launch → busy session → quit.
set -u
ROOT="${0:A:h:h:h:h}"
OUT="$1"; RUNS="$2"; URLS="$3"
APP="${QUIT_APP:-$ROOT/build/DerivedData/Build/Products/Debug/Dew.app}"   # QUIT_APP: another build (the AppKit twin)
ENVARGS=(); for kv in ${=QUIT_ENV:-}; do ENVARGS+=(--env "$kv"); done   # QUIT_ENV="K=V K2=V2": the app's environment
source "$ROOT/scripts/e2e-background.sh"
for i in $(seq 1 $RUNS); do
  D="$OUT/run$i"; rm -rf "$D"; mkdir -p "$D"
  DATA="/tmp/dew-engine-data-quit-$$-$i"
  open -n -W "${BG_OPEN[@]}" "${ENVARGS[@]}" "$APP" --args "${BG_ARGS[@]}" -ApplePersistenceIgnoreState YES --use-mock-keychain ${=QUIT_GPU_FLAG---in-process-gpu} --user-data-dir="$DATA" \
    --reset-state --e2e-output="$D" --skip-onboarding --engine-quit-test="$URLS" &
  pid=$!
  t=0
  while kill -0 $pid 2>/dev/null; do
    sleep 1; t=$((t+1))
    if (( t > 90 )); then echo "run $i TIMEOUT after ${t}s" >&2; "$ROOT/scripts/kill-dev-app.sh"; sleep 2; break; fi
  done
  cp "$DATA/Chromium/dew-engine.log" "$D/dew-engine.log" 2>/dev/null
  sleep 5  # ReportCrash
done
