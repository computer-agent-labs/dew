#!/bin/zsh
# Inner self-test launcher (called under the GUI lock by run-selftest.sh).
set -u
ROOT="${0:A:h:h:h:h}"
SUITE="$1"; OUT="$2"; DATA="$3"; shift 3
APP="$ROOT/build/DerivedData/Build/Products/Debug/Dew.app"
GPU=(--in-process-gpu)
[[ "${SELFTEST_NO_INPROC_GPU:-0}" == "1" ]] && GPU=()
open -n -W "$APP" --args -ApplePersistenceIgnoreState YES --use-mock-keychain $GPU --user-data-dir="$DATA" --reset-state \
  --engine-harness --engine-selftest="$SUITE" --e2e-output="$OUT" "$@" &
pid=$!
t=0
while kill -0 $pid 2>/dev/null; do
  sleep 1; t=$((t+1))
  if (( t > ${SELFTEST_TIMEOUT:-600} )); then
    echo "TIMEOUT after ${t}s" >&2
    pkill -f "$APP/Contents/MacOS/Dew --use-mock-keychain.*--user-data-dir=$DATA" 2>/dev/null
    sleep 2
    break
  fi
done
