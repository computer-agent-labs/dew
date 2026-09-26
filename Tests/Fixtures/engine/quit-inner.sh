#!/bin/zsh
# Inner launcher for run-quit-test.sh (runs under the GUI lock).
set -u
ROOT="${0:A:h:h:h:h}"
OUT="$1"; DATA="$2"; URLS="$3"
APP="$ROOT/build/DerivedData/Build/Products/Debug/Dew.app"
open -n -W "$APP" --args -ApplePersistenceIgnoreState YES --use-mock-keychain --in-process-gpu --user-data-dir="$DATA" --reset-state \
  --e2e-output="$OUT" --skip-onboarding --engine-quit-test="$URLS" &
pid=$!
t=0
while kill -0 $pid 2>/dev/null; do
  sleep 1; t=$((t+1))
  if (( t > 90 )); then
    echo "TIMEOUT after ${t}s" >&2
    "$ROOT/scripts/kill-dev-app.sh"
    sleep 2
    break
  fi
done
