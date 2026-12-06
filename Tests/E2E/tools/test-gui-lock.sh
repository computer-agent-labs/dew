#!/bin/zsh
# scripts/with-gui-lock.sh on a throwaway state folder: slots, fair order, the exclusive lock, the pause marker, and the
# folder it picks (scripts/gui-lock-dir.sh). No app.
# Usage: Tests/E2E/tools/test-gui-lock.sh
set -u
setopt no_nomatch
ROOT="${0:A:h:h:h:h}"
LOCK_SCRIPT="$ROOT/scripts/with-gui-lock.sh"
export DEW_GUI_LOCK_DIR="$(mktemp -d /tmp/dew-gui-lock-test-XXXX)"
export DEW_GUI_LOCK_POLL=0.05 DEW_GUI_SLOTS=2
WORK="$(mktemp -d /tmp/dew-gui-lock-work-XXXX)"
QUEUE="$DEW_GUI_LOCK_DIR/.gui-queue"
LOCK="$DEW_GUI_LOCK_DIR/.gui.lock"
failures=0
typeset -A PIDS

check() {  # check "what" <command...>
  local what="$1"; shift
  if "$@"; then print -r -- "  ok    $what"; else print -r -- "  FAIL  $what"; (( failures++ )); fi
}
tickets() { local t=("$QUEUE"/<->-*(N)); print -r -- ${#t} }
numbers_given() { print -r -- "$(cat "$QUEUE/.number" 2>/dev/null || echo 0)" }
wait_for() {  # wait_for <test args...>: up to 5 s
  for i in {1..100}; do test "$@" && return 0; sleep 0.05; done
  return 1
}
# A run that holds its turn until released, with its place in the queue taken before this returns.
start_run() {  # start_run NAME [--background]
  local name="$1"; shift; local before=$(numbers_given)
  zsh "$LOCK_SCRIPT" "$@" zsh -c "touch '$WORK/started-$name'; until [[ -e '$WORK/release-$name' ]]; do sleep 0.02; done; touch '$WORK/ended-$name'" 2> "$WORK/err-$name" &
  local pid=$!; PIDS[$name]=$pid
  for i in {1..100}; do (( $(numbers_given) > before )) && return; sleep 0.05; done
  print -r -- "  FAIL  $name never took a place in the queue"; (( failures++ ))
}
release() { touch "$WORK/release-$1"; wait "${PIDS[$1]}"; }
started() { [[ -e "$WORK/started-$1" ]] }
runs_soon() { wait_for -e "$WORK/started-$1" }
still_waiting() { sleep 0.4; [[ ! -e "$WORK/started-$1" ]] }
reset_state() { rm -f "$WORK"/*; rm -rf "$LOCK" "$DEW_GUI_LOCK_DIR/.gui-paused"; rm -f "$QUEUE"/<->-*(N); }

print "slots"
start_run a --background; start_run b --background; start_run c --background
check "two background runs go side by side" runs_soon a
check "… the second too" runs_soon b
check "a third waits for a slot" still_waiting c
check "a background run doesn't take the exclusive lock" test ! -e "$LOCK"
release a
check "it starts when a slot frees" runs_soon c
release b; release c
check "the queue is empty afterwards" test "$(tickets)" = 0

print "fair order: nobody overtakes an exclusive run, and it waits for what's ahead of it"
reset_state
start_run b1 --background; runs_soon b1
start_run x; start_run b2 --background
check "the exclusive run waits for the background run ahead" still_waiting x
check "a later background run doesn't overtake it, slot or not" still_waiting b2
release b1
check "the exclusive run goes when that one ends" runs_soon x
check "it holds the lock" test -f "$LOCK/owner"
check "the background run still waits" still_waiting b2
release x
check "then the background run goes" runs_soon b2
check "the lock is gone" test ! -e "$LOCK"
release b2

print "two exclusive runs, first come first served"
reset_state
start_run x1; runs_soon x1; start_run x2; start_run x3
check "the second waits" still_waiting x2
release x1
check "the second runs next" runs_soon x2
check "not the third" still_waiting x3
release x2; runs_soon x3; release x3

print "a lock held by a checkout from before the queue"
reset_state
sleep 60 & holder=$!
mkdir -p "$LOCK"; print -r -- "$holder $(date +%s) old checkout" > "$LOCK/owner"
start_run b --background; start_run x
check "a background run waits for it" still_waiting b
kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null
check "its owner gone, the lock is cleared and the queue moves" runs_soon b
release b; runs_soon x; release x

print "the pause marker"
reset_state
touch "$DEW_GUI_LOCK_DIR/.gui-paused"
zsh "$LOCK_SCRIPT" --background touch "$WORK/ran-paused-b" 2> "$WORK/err"; rc=$?
check "a background run is refused (75)" test "$rc" = 75
check "… without running" test ! -e "$WORK/ran-paused-b"
check "… and says so" grep -q "GUI runs are paused" "$WORK/err"
zsh "$LOCK_SCRIPT" touch "$WORK/ran-paused-x" 2> /dev/null; rc=$?
check "an exclusive run is refused (75)" test "$rc" = 75
rm "$DEW_GUI_LOCK_DIR/.gui-paused"
start_run running --background; runs_soon running; start_run other --background; runs_soon other
start_run waiting --background; start_run waiting-x
touch "$DEW_GUI_LOCK_DIR/.gui-paused"
wait "${PIDS[waiting]}"; rc=$?
check "a run still waiting is refused when the marker appears" test "$rc" = 75
wait "${PIDS[waiting-x]}"; rc=$?
check "… exclusive too" test "$rc" = 75
check "a run already going isn't stopped" test ! -e "$WORK/ended-running"
rm "$DEW_GUI_LOCK_DIR/.gui-paused"; release running; release other
check "… and finishes" test -e "$WORK/ended-running"

print "runs that died"
reset_state
print -r -- "x" > "$QUEUE/0000000001-x-$$"   # a live pid that isn't this script (a reused pid after a reboot)
print -r -- "x" > "$QUEUE/0000000002-x-99999"
print -r -- 2 > "$QUEUE/.number"
start_run a --background
check "tickets of runs that are gone don't hold anyone up" runs_soon a
check "… and are removed" test "$(tickets)" = 1
release a
start_run dying --background; runs_soon dying
dying_ticket=("$QUEUE"/<->-b-*(N)); dying_pid="${dying_ticket[1]##*-}"
kill -9 "$dying_pid"; wait "${PIDS[dying]}" 2>/dev/null
touch "$WORK/release-dying"   # the command it left behind
start_run x
check "a killed run's slot comes back" runs_soon x
release x

print "the wrapper"
reset_state
start_run a --background; runs_soon a
ticket=("$QUEUE"/<->-b-*(N)); pid="${ticket[1]##*-}"
check "it keeps the Mac awake while it runs" pgrep -qf "caffeinate -dimsu -w $pid"
start_run waiter --background
release a
check "… and stops when it ends" zsh -c "for i in {1..100}; do pgrep -qf 'caffeinate -dimsu -w $pid' || exit 0; sleep 0.05; done; exit 1"
release waiter
zsh "$LOCK_SCRIPT" --background zsh -c 'exit 7'; rc=$?
check "the command's exit code comes through" test "$rc" = 7
reset_state
start_run a --background; runs_soon a; start_run b --background; runs_soon b
DEW_GUI_LOCK_WAIT=0 zsh "$LOCK_SCRIPT" --background true 2> "$WORK/err"; rc=$?
check "a waiter gives up after DEW_GUI_LOCK_WAIT (75)" test "$rc" = 75
check "… and says so" grep -q "GUI lock timeout" "$WORK/err"
check "… and leaves the queue" test "$(tickets)" = 2
release a; release b

print "the folder (scripts/gui-lock-dir.sh)"
home="$WORK/home"; mkdir -p "$home"
gui_dir() { env -u DEW_GUI_LOCK_DIR -u XDG_STATE_HOME HOME="$home" "$@" zsh -c "source '$ROOT/scripts/gui-lock-dir.sh'; print -r -- \$GUI_LOCK_DIR" }
check "without XDG_STATE_HOME it is ~/.local/state/dew-gui" test "$(gui_dir)" = "$home/.local/state/dew-gui"
check "… with XDG_STATE_HOME it is dew-gui there" test "$(gui_dir XDG_STATE_HOME=/tmp/state)" = /tmp/state/dew-gui
check "… an empty XDG_STATE_HOME counts as unset" test "$(gui_dir XDG_STATE_HOME=)" = "$home/.local/state/dew-gui"
check "… DEW_GUI_LOCK_DIR wins" test "$(gui_dir DEW_GUI_LOCK_DIR=/tmp/elsewhere)" = /tmp/elsewhere
check "… also over XDG_STATE_HOME" test "$(gui_dir XDG_STATE_HOME=/tmp/state DEW_GUI_LOCK_DIR=/tmp/elsewhere)" = /tmp/elsewhere

rm -rf "$DEW_GUI_LOCK_DIR" "$WORK"
(( failures )) && { print -r -- "$failures failed"; exit 1 }
print "all passed"
