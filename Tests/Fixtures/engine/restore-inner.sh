#!/bin/zsh
# Inner part of run-restore-test.sh (runs under the GUI lock).
set -u
ROOT="${0:A:h:h:h:h}"
OUT="$1"; shift
APP=$(ls -d "$ROOT"/build/DerivedData/Build/Products/Debug/*.app | grep -v Helper | head -1)
source "$ROOT/scripts/e2e-background.sh"
for sig in "$@"; do
  DATA="/tmp/dew-engine-data-restore-$sig-$$"
  rm -rf "$DATA" "$OUT/write-$sig" "$OUT/verify-$sig"
  mkdir -p "$OUT/write-$sig" "$OUT/verify-$sig"
  open -n "${BG_OPEN[@]}" "$APP" --args "${BG_ARGS[@]}" -ApplePersistenceIgnoreState YES --use-mock-keychain --in-process-gpu --user-data-dir="$DATA" \
    --engine-harness --engine-selftest=restore-write --fixtures-dir="$ROOT/Tests/Fixtures/engine" --e2e-output="$OUT/write-$sig"
  for i in {1..600}; do [[ -f "$OUT/write-$sig/restore-write-ready" ]] && break; sleep 0.1; done
  pid=$(cat "$OUT/write-$sig/app.pid" 2>/dev/null)
  echo "phase 1 ($sig): ready=$([[ -f $OUT/write-$sig/restore-write-ready ]] && echo yes || echo no) pid=$pid"
  [[ -n "$pid" ]] && kill -$sig "$pid"
  for i in {1..100}; do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
  kill -0 "$pid" 2>/dev/null && echo "still alive after SIG$sig; killing"
  "$ROOT/scripts/kill-dev-app.sh" >/dev/null; sleep 1   # also any orphaned helpers of the killed app
  cp "$DATA/Chromium/dew-engine.log" "$OUT/write-$sig/dew-engine.log" 2>/dev/null
  ls "$DATA/Chromium/Default/Sessions" > "$OUT/write-$sig/sessions-dir.txt" 2>&1
  cp "$DATA/Chromium/Default/Preferences" "$OUT/write-$sig/Preferences.json" 2>/dev/null
  cp "$DATA/Chromium/Local State" "$OUT/write-$sig/LocalState.json" 2>/dev/null
  sleep 1
  open -n -W "${BG_OPEN[@]}" "$APP" --args "${BG_ARGS[@]}" -ApplePersistenceIgnoreState YES --use-mock-keychain --in-process-gpu --user-data-dir="$DATA" \
    --engine-harness --engine-selftest=restore-verify --fixtures-dir="$ROOT/Tests/Fixtures/engine" --e2e-output="$OUT/verify-$sig" &
  wpid=$!
  t=0; while kill -0 $wpid 2>/dev/null; do sleep 1; t=$((t+1)); (( t > 120 )) && { "$ROOT/scripts/kill-dev-app.sh"; break; }; done
  cp "$DATA/Chromium/dew-engine.log" "$OUT/verify-$sig/dew-engine.log" 2>/dev/null
  rm -rf "$DATA"
done
