#!/bin/zsh
# UI visual check: launches the dev build (mock engine + demo data) via LaunchServices, runs UI scenarios
# that capture the main window into PNGs, waits for the app to quit. Holds the shared GUI lock throughout and
# only ever kills ITS OWN app instance (never other worktrees' apps). Launched with -ApplePersistenceIgnoreState YES,
# as the other launchers do: after a run that didn't quit cleanly macOS asks whether to reopen the windows, and that
# alert held the next run up until its 3 minutes were over.
# Usage: scripts/ui-snapshots.sh <scenarios|all> [snapshot-dir] [extra app args...]
# A relative snapshot-dir is taken from the caller's folder: the app, opened through LaunchServices, has a folder of its
# own and would write a relative path somewhere else. Exits 1 when the run captured no PNG, 3 when a
# typed scenario's text never reached its field, and 2 for a snapshot-dir
# that is /, the home folder, or the caller's folder or one above it (the folder is emptied first).
set -u
ROOT=${0:A:h:h}
SCEN=${1:-all}
OUT=${2:-/tmp/dew-ui-snapshots}; OUT=${OUT:A}
if [[ "$OUT" == / || "$OUT" == "${HOME:A}" || "${PWD:A}/" == "$OUT"/* ]]; then
  print -u2 -- "ui-snapshots: refusing snapshot-dir $OUT: it is /, the home folder, or this folder or one above it, and it gets emptied"
  exit 2
fi
(( $# >= 2 )) && shift 2 || shift $#
# A run on another Mac names its app in DEW_APP.
APP=${APP:-${DEW_APP:-$ROOT/build/DerivedData/Build/Products/Debug/Dew.app}}
source "$ROOT/scripts/e2e-background.sh"
PROFILE=/tmp/dew-ui-profile-$$
rm -rf "$OUT"; mkdir -p "$OUT"
cat > /tmp/dew-ui-run-$$.sh <<INNER
#!/bin/zsh
open -n $BG_OPEN_STR '$APP' --args $BG_ARGS_STR -ApplePersistenceIgnoreState YES --mock-engine --user-data-dir=$PROFILE --reset-state --ui-demo --ui-scenario=$SCEN --ui-snapshot-dir=$OUT $*
for i in {1..360}; do
  sleep 0.5
  pgrep -f 'Contents/MacOS/Dew .*--mock-engine --user-data-dir=$PROFILE' >/dev/null || break
done
pid=\$(pgrep -f 'Contents/MacOS/Dew .*--mock-engine --user-data-dir=$PROFILE')
[[ -n "\$pid" ]] && { echo "timeout: killing own app \$pid"; kill \$pid; }
ls '$OUT'
INNER
chmod +x /tmp/dew-ui-run-$$.sh
"$ROOT/scripts/with-gui-lock.sh" /tmp/dew-ui-run-$$.sh 2>/dev/null
rc=$?
rm -f /tmp/dew-ui-run-$$.sh
(( rc )) && exit $rc
shots=("$OUT"/**/*.png(N))
(( ${#shots} )) || { print -u2 -- "ui-snapshots: no PNG captured in $OUT (scenarios: $SCEN, app: $APP)"; exit 1 }
# A typed scenario whose text never reached its field (the app lists it): its capture shows the field empty.
if [[ -s "$OUT/typed-fields-empty.txt" ]]; then
  print -u2 -- "ui-snapshots: typed text missing from a field:"
  cat "$OUT/typed-fields-empty.txt" >&2
  exit 3
fi
exit 0
