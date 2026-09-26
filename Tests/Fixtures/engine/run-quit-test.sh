#!/bin/zsh
# Quit through the app's real path (full Dew app, not the harness): opens fixture pages as app tabs, then
# NSApp.terminate → app delegate → engine shutdown. Fails if a crash report is written for the app's pid.
# Usage: Tests/Fixtures/engine/run-quit-test.sh [out-dir]
set -u
ROOT="${0:A:h:h:h:h}"
OUT="${1:-/tmp/dew-engine-quit-test}"
mkdir -p "$OUT"; rm -f "$OUT/app.pid" "$OUT/quit-test.txt"
DATA="/tmp/dew-engine-data-quit-$$"
F="file://$ROOT/Tests/Fixtures/engine"
URLS="$F/basic.html|$F/basic2.html|$F/colors.html|$F/find.html|$F/media.html|$F/popups.html"
"$ROOT/scripts/with-gui-lock.sh" "$ROOT/Tests/Fixtures/engine/quit-inner.sh" "$OUT" "$DATA" "$URLS"
cp "$DATA/Chromium/dew-engine.log" "$OUT/dew-engine.log" 2>/dev/null
cat "$OUT/quit-test.txt" 2>/dev/null; echo
sleep 4
python3 "$ROOT/Tests/Fixtures/engine/check-crash-reports.py" "$OUT"
