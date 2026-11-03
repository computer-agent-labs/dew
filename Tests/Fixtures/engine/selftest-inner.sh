#!/bin/zsh
# Inner self-test launcher (called under the GUI lock by run-selftest.sh).
set -u
ROOT="${0:A:h:h:h:h}"
SUITE="$1"; OUT="$2"; DATA="$3"; shift 3
APP="${SELFTEST_APP:-$ROOT/build/DerivedData/Build/Products/Debug/Dew.app}"
source "$ROOT/scripts/e2e-background.sh"
GPU=(--in-process-gpu)
[[ "${SELFTEST_NO_INPROC_GPU:-0}" == "1" ]] && GPU=()
# SELFTEST_ENV="A=1 B=2": environment for the app (e.g. DEW_ENGINE_TOOLBAR=1 to compare).
ENVARGS=()
for kv in ${=SELFTEST_ENV:-}; do ENVARGS+=(--env "$kv"); done
# This checkout's fixtures, not the ones where the app was built (its default): an app built elsewhere (SELFTEST_APP,
# a run on a test Mac) otherwise serves none. A --fixtures-dir given to run-selftest.sh wins.
FIXTURES=(--fixtures-dir="$ROOT/Tests/Fixtures/engine")
[[ " $* " == *" --fixtures-dir="* ]] && FIXTURES=()
open -n -W "${BG_OPEN[@]}" $ENVARGS "$APP" --args "${BG_ARGS[@]}" -ApplePersistenceIgnoreState YES --use-mock-keychain $GPU --user-data-dir="$DATA" --reset-state \
  --engine-harness --engine-selftest="$SUITE" --e2e-output="$OUT" $FIXTURES "$@" &
pid=$!
t=0
while kill -0 $pid 2>/dev/null; do
  sleep 1; t=$((t+1))
  if (( t > ${SELFTEST_TIMEOUT:-600} )); then
    echo "TIMEOUT after ${t}s" >&2
    echo timeout > "$OUT/killed"
    if [[ -s "$OUT/app.pid" ]]; then
      app_pid=$(<"$OUT/app.pid")
      if [[ "$app_pid" == <-> ]] && ps -p "$app_pid" -o command= | grep -F -- "--user-data-dir=$DATA" >/dev/null; then
        kill -TERM "$app_pid" 2>/dev/null
        sleep 2
        kill -KILL "$app_pid" 2>/dev/null
      fi
    fi
    kill "$pid" 2>/dev/null
    exit 4
  fi
done

wait "$pid"
