#!/bin/zsh
# A dev copy started in the background (scripts/dev-app.sh: `open -g`, --no-activate) must come up behind the app the
# person is working in: its windows below that app's, and Dew not the front app. Judged from outside, with the window
# server's list (CoreGraphics) and lsappinfo (no Apple Events, no Accessibility), over a few launches: a window that
# comes up in front does so only some of the time. Run on a test Mac, after a build:
# `Tests/E2E/tools/background-launch-behind.sh [rounds]`. Exit 0 pass, 1 a launch came up in front.
set -u
ROOT="${0:A:h:h:h:h}"
ROUNDS="${1:-5}"
OUT="$ROOT/artifacts/background-launch-behind"; mkdir -p "$OUT"
APP="${DEW_APP:-$ROOT/build/DerivedData/Build/Products/Debug/Dew.app}"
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
swiftc -O "$OUT/windows.swift" -o "$OUT/windows" 2>"$OUT/swiftc.log" || { cat "$OUT/swiftc.log"; exit 2; }
fails=0
for round in {1..$ROUNDS}; do
  NAME=bl$$r$round
  D="$APP/Contents/Helpers/dew --profile $ROOT/build/dev-app/$NAME/profile --no-launch"
  # Its own TextEdit (another run on the same Mac may have one too): found by what's new in the process list, brought front by pid.
  before=$(pgrep -x TextEdit | sort)
  open -n -a TextEdit; sleep 3
  text_pid=$(comm -13 <(print -r -- "$before") <(pgrep -x TextEdit | sort) | head -1)
  osascript -e "tell application \"System Events\" to set frontmost of (first process whose unix id is $text_pid) to true" >/dev/null 2>&1; sleep 1
  "$ROOT/scripts/dev-app.sh" --app "$APP" --name $NAME -- --skip-onboarding >/dev/null 2>&1
  for i in {1..60}; do eval "$D ui state" >/dev/null 2>&1 && break; sleep 1; done
  sleep 2
  dew_pid=$(pgrep -f "Contents/MacOS/Dew .*build/dev-app/$NAME/profile" | head -1)
  front=$(lsappinfo front)
  order=$("$OUT/windows"); text_at=$(print -r -- "$order" | awk -v p=$text_pid '$1==p{print NR; exit}')
  dew_at=$(print -r -- "$order" | awk -v p=$dew_pid '$1==p{print NR; exit}')
  print "round $round: TextEdit top window at ${text_at:-none}, Dew's at ${dew_at:-none}"
  if [[ -z "$dew_at" || -z "$text_at" ]]; then print "  ENV: no window found (window list unavailable?)"; fails=2
  elif (( dew_at < text_at )); then print "  FAIL: Dew's window is above TextEdit's"; (( fails == 0 )) && fails=1; fi
  "$ROOT/scripts/dev-app.sh" stop --name $NAME >/dev/null 2>&1
  kill $text_pid 2>/dev/null; sleep 2
done
exit $fails
