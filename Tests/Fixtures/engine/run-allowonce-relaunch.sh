#!/bin/zsh
# "Allow this time" (Chromium patch 0033) across a crash: phase 1 (self-test allowonce-write) allows the camera and
# location once on one site and keeps the camera on another, checks Chrome's preferences on disk hold only the kept one,
# and is killed (SIGKILL); phase 2 (allowonce-verify) relaunches on the same profile: the one-time answers are gone.
# Usage: Tests/Fixtures/engine/run-allowonce-relaunch.sh [out-dir]   (GUI lock, about 1 min; SELFTEST_APP as run-selftest.sh)
set -u
ROOT="${0:A:h:h:h:h}"
if [[ "${1:-}" != "--locked" ]]; then
  source "$ROOT/scripts/e2e-background.sh"
  exec "$ROOT/scripts/with-gui-lock.sh" ${${DEW_BG:#0}:+--background} "$0" --locked "$@"
fi
shift
OUT="${1:-/tmp/dew-engine-allowonce-$$}"
OUT="${OUT:A}"
APP="${SELFTEST_APP:-$ROOT/build/DerivedData/Build/Products/Debug/Dew.app}"
source "$ROOT/scripts/e2e-background.sh"
DATA="/tmp/dew-engine-data-allowonce-$$"
rm -rf "$DATA" "$OUT/write" "$OUT/verify"
mkdir -p "$OUT/write" "$OUT/verify"
ARGS=(-ApplePersistenceIgnoreState YES --use-mock-keychain --in-process-gpu --user-data-dir="$DATA" --engine-harness
      --fixtures-dir="$ROOT/Tests/Fixtures/engine")
open -n "${BG_OPEN[@]}" "$APP" --args "${BG_ARGS[@]}" $ARGS --engine-selftest=allowonce-write --e2e-output="$OUT/write"
for i in {1..900}; do [[ -f "$OUT/write/allowonce-write-ready" ]] && break; sleep 0.1; done
pid=$(cat "$OUT/write/app.pid" 2>/dev/null)
echo "phase 1: ready=$([[ -f $OUT/write/allowonce-write-ready ]] && echo yes || echo no) pid=$pid"
[[ "$pid" == <-> ]] && ps -p "$pid" -o command= | grep -F -- "--user-data-dir=$DATA" >/dev/null && kill -KILL "$pid"
for i in {1..100}; do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
sleep 2   # its helpers go with it
cp "$DATA/Chromium/dew-engine.log" "$OUT/write/dew-engine.log" 2>/dev/null
open -n -W "${BG_OPEN[@]}" "$APP" --args "${BG_ARGS[@]}" $ARGS --engine-selftest=allowonce-verify --e2e-output="$OUT/verify" &
wpid=$!
t=0; while kill -0 $wpid 2>/dev/null; do sleep 1; t=$((t+1)); (( t > 120 )) && { echo "phase 2 timeout"; kill $wpid; break; }; done
cp "$DATA/Chromium/dew-engine.log" "$OUT/verify/dew-engine.log" 2>/dev/null
rm -rf "$DATA"
python3 - "$OUT" <<'PY'
import json, pathlib, sys
out = pathlib.Path(sys.argv[1])
rc = 0
for name in ["write/engine-selftest-allowonce-write-partial.json", "verify/engine-selftest-allowonce-verify.json"]:
    f = out / name
    if not f.exists():
        print(f"{name}: missing"); rc = 1; continue
    for c in json.loads(f.read_text())["checks"]:
        print(f"  {c['status'].upper()} {c['name']}: {c['detail'][:400]}")
        if c["status"] == "fail": rc = 1
        elif c["status"] != "pass" and rc == 0: rc = 3
sys.exit(rc)
PY
