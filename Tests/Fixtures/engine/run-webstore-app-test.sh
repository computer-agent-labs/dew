#!/bin/zsh
# Real Chrome Web Store install (uBlock Origin Lite, network) through the full app's UI path: store page as an app
# tab → "Add to Chrome" → Dew install prompt (ExtensionsSystem) → approve → installed. Results: <out>/webstore-test.json
set -u
ROOT="${0:A:h:h:h:h}"
OUT="${${1:-/tmp/dew-engine-webstore-app}:A}"
mkdir -p "$OUT"; rm -f "$OUT/webstore-test.json"
DATA="/tmp/dew-engine-data-webstore-$$"
APP="${SELFTEST_APP:-$ROOT/build/DerivedData/Build/Products/Debug/Dew.app}"
source "$ROOT/scripts/e2e-background.sh"
"$ROOT/scripts/with-gui-lock.sh" open -n -W "${BG_OPEN[@]}" "$APP" --args "${BG_ARGS[@]}" -ApplePersistenceIgnoreState YES --use-mock-keychain --in-process-gpu \
  --user-data-dir="$DATA" --reset-state --e2e-output="$OUT" --skip-onboarding --engine-webstore-test
cp "$DATA/Chromium/dew-engine.log" "$OUT/dew-engine.log" 2>/dev/null
cat "$OUT/webstore-test.json" 2>/dev/null
sleep 4
python3 "$ROOT/Tests/Fixtures/engine/check-crash-reports.py" "$OUT"
