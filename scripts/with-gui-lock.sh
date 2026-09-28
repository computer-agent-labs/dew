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
    trap 'rm -rf "$LOCK"' EXIT INT TERM
    "$@"; rc=$?
    exit $rc
  fi
  # Break stale locks (> 15 min old).
  if [[ -f "$LOCK/owner" ]]; then
    ts=$(awk '{print $2}' "$LOCK/owner"); now=$(date +%s)
    (( now - ts > 900 )) && rm -rf "$LOCK" && continue
  fi
  sleep 1
done
echo "GUI lock timeout" >&2; exit 75
