#!/bin/zsh
# Serialises GUI-driving runs across checkouts (one app on screen at a time).
# Usage: scripts/with-gui-lock.sh <command...>   (waits up to 20 min for the lock)
LOCK="$HOME/Developer/dew-gui/.gui.lock"
# Someone is using the Mac: no GUI runs at all (remove the marker to allow them again).
if [[ -e "$HOME/Developer/dew-gui/.gui-paused" ]]; then
  echo "GUI runs are paused (~/Developer/dew-gui/.gui-paused): someone is using the Mac" >&2
  exit 75
fi
mkdir -p "${LOCK:h}"
for i in {1..1200}; do
  if mkdir "$LOCK" 2>/dev/null; then
    echo "$$ $(date +%s) $*" > "$LOCK/owner"
    caffeinate -dimsu -w $$ &
    awake_pid=$!
    trap 'kill "$awake_pid" 2>/dev/null; wait "$awake_pid" 2>/dev/null; rm -rf "$LOCK"' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    kill -0 "$awake_pid" 2>/dev/null || { echo "Could not keep the Mac awake for this test" >&2; exit 75; }
    "$@"; rc=$?
    exit $rc
  fi
  # A long test is still the desktop owner. Age alone must never steal its lock.
  if [[ -f "$LOCK/owner" ]]; then
    owner_pid=$(awk '{print $1}' "$LOCK/owner")
    if [[ "$owner_pid" == <-> ]] && ! kill -0 "$owner_pid" 2>/dev/null; then
      rm -rf "$LOCK"
      continue
    fi
  fi
  sleep 1
done
echo "GUI lock timeout: held by $(cat "$LOCK/owner" 2>/dev/null || echo "an unknown run")" >&2; exit 75
