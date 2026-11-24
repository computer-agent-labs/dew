#!/bin/zsh
# A dev copy started in the background (scripts/dev-app.sh: `open -g`, --no-activate) must come up behind the app the
# person is working in: its windows below that app's, and Dew not the front app. Judged from outside, with the window
# server's list (CoreGraphics) and lsappinfo (no Apple Events, no Accessibility), over a few launches: a window that
# comes up in front does so only some of the time. With `--windows`, each launch restores 3 windows (seeded with ⌥⌘N).
# After the launch checks, the copy is brought forward: Dew must be the front app and a window of it key.
# Run on a test Mac, after a build: `Tests/E2E/tools/background-launch-behind.sh [rounds] [--windows]`.
# Exit 0 pass, 1 a launch came up in front or no key window after coming forward, 2 only ENV (nothing to judge).
set -u
ROOT="${0:A:h:h:h:h}"
ROUNDS=5; WINDOWS=0
for a in "$@"; do case "$a" in --windows) WINDOWS=1 ;; *) ROUNDS="$a" ;; esac; done
OUT="$ROOT/build/background-launch-behind"; mkdir -p "$OUT"
APP="${DEW_APP:-$ROOT/build/DerivedData/Build/Products/Debug/Dew.app}"
typeset -a desktop=()
grep -q -- '--this-desktop' "$ROOT/scripts/dev-app.sh" && desktop=(--this-desktop)   # the window stays on this desktop to be judged
cat > "$OUT/windows.swift" <<'SWIFT'
import CoreGraphics
import Foundation
// "<owner pid> <window number>" per ordinary on-screen window of 100 pt or wider, front to back.
for w in (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? [] {
  guard (w[kCGWindowLayer as String] as? Int) == 0, let b = w[kCGWindowBounds as String] as? [String: Any],
        ((b["Width"] as? Double) ?? 0) > 100 else { continue }
  print(w[kCGWindowOwnerPID as String] as? Int ?? 0, w[kCGWindowNumber as String] as? Int ?? 0)
}
SWIFT
cat > "$OUT/activate.swift" <<'SWIFT'
import AppKit
// The app of the given pid, brought forward as clicking its Dock tile does (no Apple Events).
_ = NSRunningApplication(processIdentifier: pid_t(CommandLine.arguments[1])!)?.activate(options: [.activateAllWindows])
SWIFT
swiftc -O "$OUT/activate.swift" -o "$OUT/activate" 2>>"$OUT/swiftc.log"
swiftc -O "$OUT/windows.swift" -o "$OUT/windows" 2>"$OUT/swiftc.log" || { cat "$OUT/swiftc.log"; exit 2; }
worst_status=0   # the worst of the rounds: 1 over 2 over 0
worse() { (( $1 == 1 || (worst_status != 1 && $1 == 2) )) && worst_status=$1 }
for round in {1..$ROUNDS}; do
  NAME=bl$$r$round
  start() { "$ROOT/scripts/dev-app.sh" --app "$APP" --name $NAME $desktop -- --skip-onboarding >/dev/null 2>&1 }
  D="$APP/Contents/Helpers/dew --profile $ROOT/build/dev-app/$NAME/profile --no-launch"
  ready() { for i in {1..60}; do eval "$D ui state" >/dev/null 2>&1 && return 0; sleep 1; done; return 1 }
  if (( WINDOWS )); then   # a profile with 3 windows saved: seeded, then the copy is stopped
    start; ready || { print "round $round: ENV: the copy didn't start"; worse 2; continue }
    for i in 1 2; do eval "$D press alt+cmd+n" >/dev/null 2>&1; sleep 2; done
    count=$(eval "$D status --json" 2>/dev/null | python3 -c 'import json,sys; print(json.load(sys.stdin).get("windows", 0))' 2>/dev/null)
    "$ROOT/scripts/dev-app.sh" stop --name $NAME >/dev/null 2>&1; sleep 2
    if [[ "${count:-0}" -lt 3 ]]; then print "round $round: ENV: only ${count:-0} windows to restore"; worse 2; "$ROOT/scripts/dev-app.sh" stop --name $NAME --purge >/dev/null 2>&1; continue; fi
  fi
  # Its own TextEdit (another run on the same Mac may have one too): found by what's new in the process list, brought front by pid.
  before=$(pgrep -x TextEdit | sort)
  open -n -a TextEdit; sleep 3
  text_pid=$(comm -13 <(print -r -- "$before") <(pgrep -x TextEdit | sort) | head -1)
  osascript -e "tell application \"System Events\" to set frontmost of (first process whose unix id is $text_pid) to true" >/dev/null 2>&1; sleep 1
  start; ready; sleep 2
  dew_pid=$(pgrep -f "Contents/MacOS/Dew .*build/dev-app/$NAME/profile" | head -1)
  order=$("$OUT/windows"); text_at=$(print -r -- "$order" | awk -v p=$text_pid '$1==p{print NR; exit}')
  dew_top=$(print -r -- "$order" | awk -v p=$dew_pid '$1==p{print NR; exit}')
  print "round $round: TextEdit's top window at ${text_at:-none}, Dew's top at ${dew_top:-none}"
  if [[ -z "$dew_top" || -z "$text_at" ]]; then print "  ENV: no window found (window list unavailable?)"; worse 2
  elif (( dew_top < text_at )); then print "  FAIL: a Dew window is above TextEdit's"; worse 1; fi
  # Coming forward afterwards: Dew is the front app and one of its windows is key.
  "$OUT/activate" $dew_pid; sleep 2
  front_pid=$(lsappinfo front | xargs -I{} lsappinfo info -only pid {} 2>/dev/null | grep -oE '[0-9]+' | head -1)
  print "  front app after activating Dew: pid ${front_pid:-?} (Dew's $dew_pid)"
  keys=$(eval "$D ui state" 2>/dev/null | grep -cE '(^|[ ])main .*\(.*key')
  if [[ "${front_pid:-}" != "$dew_pid" ]]; then print "  ENV: another app took the front (a run beside this one): the key window can't be judged"; worse 2
  elif [[ "${keys:-0}" -ge 1 ]]; then print "  brought forward: a main window is key"; else print "  FAIL: brought forward, no main window is key"; worse 1; fi
  "$ROOT/scripts/dev-app.sh" stop --name $NAME --purge >/dev/null 2>&1
  kill $text_pid 2>/dev/null; sleep 2
done
exit $worst_status
