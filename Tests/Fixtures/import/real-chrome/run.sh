#!/bin/zsh
# The live check for imported extensions' own data, on a test Mac only:
# prepare.py makes a real Chrome profile (Chrome stable and the extensions downloaded, settings changed), then E2E
# `import-live` imports it into the run's Dew and compares each extension's storage there with Chrome's.
#   Tests/Fixtures/import/real-chrome/run.sh [IDS...]   (after a build)
# Default extensions: uBlock Origin Lite and Dark Reader. Output under artifacts/real-chrome/.
set -eu
setopt pipefail
ROOT="${0:A:h:h:h:h:h}"
WORK="$ROOT/artifacts/real-chrome"
IDS=("$@")
(( $#IDS )) || IDS=(ddkjiahejlhfcafbddmgiahcphecmpfh eimadpbcbfnmbkopoojfekhnkhdbieeh)
rm -rf "$WORK"
mkdir -p "$WORK"
# Chrome's app and disk image don't go back with the artifacts, even when a step fails.
trap 'rm -rf "$WORK/chrome/download" "$WORK/chrome/Google Chrome.app" "$WORK/chrome/mnt"' EXIT
HOME_DIR=$(cd "$WORK" && python3 -I "$ROOT/Tests/Fixtures/import/real-chrome/prepare.py" "$WORK/chrome" $IDS | tail -1)
export DEW_E2E_APP_ENV="DEW_E2E_CHROME_HOME=$HOME_DIR DEW_E2E_CHROME_EXPECT=$WORK/chrome/expect.json"
APP_ARGS=()
[[ -n "${DEW_APP:-}" ]] && APP_ARGS=(--app "$DEW_APP")
"$ROOT/scripts/run-e2e.sh" "import-live/*" $APP_ARGS
