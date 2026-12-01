#!/bin/zsh
# The queue for GUI-driving runs across checkouts, first come first served.
# Usage: scripts/with-gui-lock.sh [--background] <command...>
#   (default)     exclusive: runs alone, once everything ahead of it has finished. Foreground, perf and stress runs, the
#                 update gate, snapshots, anything not checked against what runs share.
#   --background  one of DEW_GUI_SLOTS (default 2) side by side, after any exclusive run ahead of it. Only for a launch
#                 in background mode with its own profile and output folder (run-e2e.sh, run-selftest.sh).
# Waits up to DEW_GUI_LOCK_WAIT seconds (default 3600), then exits 75. The .gui-paused marker refuses a run, also
# one still waiting. Each run keeps the Mac awake while it runs.
zmodload zsh/system
source "${0:A:h}/gui-lock-dir.sh"
DIR="$GUI_LOCK_DIR"
LOCK="$DIR/.gui.lock"     # held by the exclusive run (run-perf.sh reads it; checkouts from before the queue only know this)
QUEUE="$DIR/.gui-queue"   # every run waiting or running: <number>-<x|b>-<pid>, oldest first
SLOTS="${DEW_GUI_SLOTS:-2}"
WAIT="${DEW_GUI_LOCK_WAIT:-3600}"
POLL="${DEW_GUI_LOCK_POLL:-1}"
MODE=x
if [[ "${1:-}" == --hidden-display ]]; then
  # This queue takes its own display. Pause still means both queues stop.
  uuid='^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$'
  if [[ ! ${DEW_E2E_HIDDEN_DISPLAY:-} =~ $uuid || ${DEW_E2E_BACKGROUND:-} != 1 ]]; then
    print -u2 -- "background test waits: no display reserved"
    exit 75
  fi
  shift
  LOCK="$DIR/.gui-hidden-display-lock-${DEW_E2E_HIDDEN_DISPLAY:l}"
  QUEUE="$DIR/.gui-hidden-display-queue-${DEW_E2E_HIDDEN_DISPLAY:l}"
fi
[[ "${1:-}" == --background ]] && { MODE=b; shift }

# Someone is using the Mac: no GUI runs at all (remove the marker to allow them again).
refuse_if_paused() {
  [[ -e "$DIR/.gui-paused" ]] || return 0
  echo "GUI runs are paused (${DIR/#$HOME/\~}/.gui-paused): someone is using the Mac" >&2
  exit 75
}
refuse_if_paused

mkdir -p "$QUEUE"
TICKET=""; HOLDS_LOCK=0; awake_pid=""
trap '[[ -n "$awake_pid" ]] && { kill "$awake_pid" 2>/dev/null; wait "$awake_pid" 2>/dev/null }; (( HOLDS_LOCK )) && rm -rf "$LOCK"; [[ -n "$TICKET" ]] && rm -f "$TICKET"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# A number above every ticket in the queue: that order alone decides who may run, so no two runs can both think it's their turn.
: >> "$QUEUE/.number"
zsystem flock -t 30 -f number_fd "$QUEUE/.number" || { echo "GUI lock: couldn't take a place in the queue" >&2; exit 75 }
number=$(( $(<"$QUEUE/.number") + 1 ))
print -r -- "$number" > "$QUEUE/.number"
TICKET="$QUEUE/$(printf %010d "$number")-$MODE-$$"
print -r -- "$$ $(date +%s) $*" > "$TICKET"
zsystem flock -u "$number_fd"

# Counts the live runs ahead of this one. A ticket whose run is gone is removed: it died without its EXIT trap, and after
# a reboot its pid may be some other process, so the pid must still be this script.
ahead_exclusive=0; ahead_background=0
count_ahead() {
  local t name pid
  ahead_exclusive=0; ahead_background=0
  for t in "$QUEUE"/<->-*(N); do
    [[ "$t" == "$TICKET" ]] && break
    name="${t:t}"; pid="${name##*-}"
    if [[ "$(ps -o command= -p "$pid" 2>/dev/null)" != *with-gui-lock* ]]; then rm -f "$t"; continue; fi
    if [[ "$name" == *-x-* ]]; then (( ahead_exclusive++ )); else (( ahead_background++ )); fi
  done
}

# A long test still holds the lock: age alone must never steal it, only its owner being gone.
lock_is_free() {
  [[ -e "$LOCK" ]] || return 0
  local owner_pid
  [[ -f "$LOCK/owner" ]] && owner_pid=$(awk '{print $1}' "$LOCK/owner")
  if [[ "$owner_pid" == <-> ]] && ! kill -0 "$owner_pid" 2>/dev/null; then rm -rf "$LOCK"; return 0; fi
  return 1
}

take_turn() {
  count_ahead
  lock_is_free || return 1
  if [[ "$MODE" == x ]]; then
    (( ahead_exclusive + ahead_background == 0 )) && mkdir "$LOCK" 2>/dev/null || return 1
    HOLDS_LOCK=1
    print -r -- "$$ $(date +%s) $*" > "$LOCK/owner"
  else
    (( ahead_exclusive == 0 && ahead_background < SLOTS )) || return 1
  fi
}

start=$SECONDS; said=0
until take_turn "$@"; do
  refuse_if_paused
  if (( SECONDS - start >= WAIT )); then
    [[ "$LOCK" == "$DIR"/.gui-hidden-display-lock-* ]] && print -u2 -- "background test waits: the display queue did not admit the job"
    echo "GUI lock timeout after ${WAIT}s: $(( ahead_exclusive + ahead_background )) run(s) ahead; $(cat "$LOCK/owner" 2>/dev/null || echo "no exclusive run holds the lock")" >&2
    exit 75
  fi
  if (( ! said )); then
    if (( ahead_exclusive + ahead_background )); then
      echo "GUI lock: waiting for $(( ahead_exclusive + ahead_background )) run(s) ahead" >&2
    else
      echo "GUI lock: waiting for a run from a checkout without the queue" >&2
    fi
    said=1
  fi
  sleep "$POLL"
done

refuse_if_paused
if [[ ${DEW_E2E_DISPLAY_EVIDENCE_DIR:-} == /* ]]; then
  printf 'wait_s=%s blocked=%s\n' "$(( said ? SECONDS - start : 0 ))" "$said" > "$DEW_E2E_DISPLAY_EVIDENCE_DIR/gui-admission"
fi
caffeinate -dimsu -w $$ &
awake_pid=$!
kill -0 "$awake_pid" 2>/dev/null || { echo "Could not keep the Mac awake for this test" >&2; exit 75; }
"$@"; rc=$?
exit $rc
