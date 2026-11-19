#!/bin/zsh
# An engine move keeps the data the outgoing engine wrote (engine self-test `engineupgrade`). Two Dew apps built from
# this checkout's suite, the outgoing engine's and the incoming one's, open copies of one data folder:
#   seed     the older app puts a cookie and the probe extension in Personal's and a separate-cookies profile
#   prevent  the newer app with the newer-engine guard on (as someone's own Dew): both kept; Engine.json's cookieKey (main's
#            CookieKeyChoice) is what the rest expects
# When the newer app recorded "v10" (it turned Chromium's cookie key protection off to keep the older data):
#   loss     the newer app with the protection on, no choice (as 0.0.102 to 0.0.105 ran), observed: an engine without
#            patch 0028 loses the older data (stock 158 does), one with it keeps it; then a cookie of its own per profile
#   guard    the guard on that data: as the loss launch left it (nothing comes back) and that launch's own cookies kept,
#            cookieKey "v11", protection on
#   restore  the older data copied back over that folder (a Time Machine restore): kept, cookieKey "v10"
# Otherwise (no key: an engine without the protection; "v11": the older data already used it) only restore runs, which
# expects the prevent case's key. Each launch's protection is off exactly when its recorded key is "v10".
# Usage: Tests/Fixtures/engine/run-upgrade-selftest.sh <older Dew.app> <newer Dew.app> [out-dir]
# Under the GUI lock, in background mode when it's on. Builds nothing. Apps with the dev bundle id only.
set -u
setopt nullglob
ROOT="${0:A:h:h:h:h}"
if [[ "${1:-}" != "--locked" ]]; then
  source "$ROOT/scripts/e2e-background.sh"
  exec "$ROOT/scripts/with-gui-lock.sh" ${${DEW_BG:#0}:+--background} "$0" --locked "$@"
fi
shift
OLD="${1:?older app}"; NEW="${2:?newer app}"; OUT="${3:-/tmp/dew-engine-upgrade-$$}"
OLD="${OLD:A}"; NEW="${NEW:A}"; mkdir -p "$OUT"; OUT="${OUT:A}"
source "$ROOT/scripts/e2e-background.sh"
T="/tmp/dew-engine-upgrade-data-$$"; SEED="$T/seed"; mkdir -p "$T"
FEATURE=KeychainKeyProviderUserDataDirProtection
fails=0
fw() { strings -a "$1/Contents/Frameworks/Chromium Embedded Framework.framework/Chromium Embedded Framework" 2>/dev/null |
         grep -m1 -E '^[0-9]{3}\.0\.[0-9]{4}\.[0-9]+$'; }
echo "older: $(fw "$OLD")  newer: $(fw "$NEW")"

# Someone's own Dew (the real bundle id) chooses a cookie key on every launch, the guard's or not, so the loss launch
# below couldn't run as 0.0.102 to 0.0.105 did; and these launches must never be the person's app.
for app in "$OLD" "$NEW"; do
  id=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist" 2>/dev/null)
  [[ "$id" == com.dewbrowser.macos ]] && { echo "refusing $app: the real app's identity ($id); use a build with the dev bundle id" >&2; exit 2; }
done

# launch <app> <phase> <expect> <data> <out> [app args...]: one launch into an output folder of its own (emptied first,
# so a rerun never reads the last run's reports or engine log). On a timeout the app itself is stopped, as
# selftest-inner.sh does, before anything touches its data.
launch() {
  local app=$1 phase=$2 expect=$3 data=$4 out=$5; shift 5
  rm -rf "$out" && mkdir -p "$out"
  local reset=(); [[ "$phase" == seed ]] && reset=(--reset-state)
  open -n -W "${BG_OPEN[@]}" --env DEW_ENGINEUPGRADE_PHASE="$phase" --env DEW_ENGINEUPGRADE_EXPECT="$expect" \
    --env DEW_ENGINEUPGRADE_AFTER="${AFTER:-0}" "$app" --args \
    "${BG_ARGS[@]}" -ApplePersistenceIgnoreState YES --use-mock-keychain --in-process-gpu --user-data-dir="$data" $reset \
    --engine-harness --engine-selftest=engineupgrade --e2e-output="$out" --fixtures-dir="$ROOT/Tests/Fixtures/engine" "$@" &
  local pid=$! t=0
  while kill -0 $pid 2>/dev/null; do
    sleep 1; t=$((t + 1))
    if (( t > ${SELFTEST_TIMEOUT:-300} )); then
      echo "TIMEOUT after ${t}s: $out"
      echo timeout > "$out/killed"
      local app_pid=""
      [[ -s "$out/app.pid" ]] && app_pid=$(<"$out/app.pid")
      if [[ "$app_pid" == <-> ]] && ps -p "$app_pid" -o command= | grep -F -- "--user-data-dir=$data" >/dev/null; then
        kill -TERM "$app_pid" 2>/dev/null
        sleep 2
        kill -KILL "$app_pid" 2>/dev/null
      fi
      kill "$pid" 2>/dev/null
      echo "engine upgrade: stopped at a timeout"
      rm -rf "$T"
      exit 1
    fi
  done
  cp "$data/Chromium/dew-engine.log" "$out/dew-engine.log" 2>/dev/null
  python3 - "$out" <<'PY' || fails=$((fails + 1))
import json, pathlib, sys
out = pathlib.Path(sys.argv[1])
reports = list(out.glob('engine-selftest-*.json'))
if not reports:
    print(f'{out.name}: no report'); sys.exit(1)
d = json.loads(reports[0].read_text())
print(f"{out.name}: pass={d['pass']} fail={d['fail']}")
for c in d['checks']: print(f"  {c['status'].upper()} {c['name']}: {c['detail'][:300]}")
sys.exit(1 if d['fail'] or not d['pass'] else 0)
PY
}

# The cookie key Engine.json records ("none" without one), and its Chromium major.
key() { python3 -c 'import json,sys; m=json.load(open(sys.argv[1])); print(m.get("cookieKey") or "none")' "$1/Engine.json" 2>/dev/null || echo missing; }
major() { python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["chromiumMajor"])' "$1/Engine.json"; }

# expect_key <data> <out> <key> <label>: Engine.json records <key>, and the launch turned the protection off exactly when
# that's "v10". The data's engine log holds every earlier launch of that data too: its last "disable-features" line is
# this launch's.
expect_key() {
  local got off
  got=$(key "$1")
  off=$(grep 'engine: disable-features' "$2/dew-engine.log" 2>/dev/null | tail -1 | grep -c "$FEATURE")
  echo "$4: cookieKey $got, $FEATURE off: $off"
  [[ "$got" == "$3" ]] || { echo "  FAIL $4: expected cookieKey $3"; fails=$((fails + 1)); }
  local want=0; [[ "$3" == v10 ]] && want=1
  [[ "$off" == "$want" ]] || { echo "  FAIL $4: $FEATURE off should be $want"; fails=$((fails + 1)); }
}

launch "$OLD" seed kept "$SEED" "$OUT/1-seed" --engine-data-guard
echo "seed: cookieKey $(key "$SEED"), Chromium $(major "$SEED")"

cp -Rp "$SEED" "$T/prevent"
launch "$NEW" check kept "$T/prevent" "$OUT/2-prevent" --engine-data-guard
KEY=$(key "$T/prevent")
expect_key "$T/prevent" "$OUT/2-prevent" "$KEY" prevent

if [[ "$KEY" == v10 ]]; then
  # The newer engine with the protection on and no choice, leaving a marker of its major and no key.
  cp -Rp "$SEED" "$T/loss"
  launch "$NEW" check observe "$T/loss" "$OUT/3-loss"
  # Both profiles the same way, kept or lost; the guard's launch then expects that.
  SEEN=$(python3 - "$OUT/3-loss" <<'PY'
import json, pathlib, sys
names = [c['name'] for r in pathlib.Path(sys.argv[1]).glob('engine-selftest-*.json') for c in json.loads(r.read_text())['checks']]
seen = {n.rsplit('-', 1)[1] for n in names if n.startswith('engineupgrade-observed-')}
print(seen.pop() if len(seen) == 1 and len(names) == 2 and seen <= {'kept', 'lost'} else 'mixed')
PY
)
  echo "loss: the protection on, no choice: the older data was $SEEN"
  [[ "$SEEN" == mixed ]] && { echo "  FAIL loss: the profiles differ, or one was kept only in part"; fails=$((fails + 1)); SEEN=lost; }
  print -r -- "{\"chromiumMajor\": $(major "$T/prevent")}" > "$T/loss/Engine.json"
  # The guard's launch also requires the cookies the loss launch set (v11 ones on an engine with the protection on).
  AFTER=1 launch "$NEW" check "$SEEN" "$T/loss" "$OUT/4-guard-after-loss" --engine-data-guard
  expect_key "$T/loss" "$OUT/4-guard-after-loss" v11 guard-after-loss
  RESTORED="$T/loss"
else
  echo "no loss emulation: the newer app recorded cookieKey $KEY, so none of the older data is under a key it drops"
  RESTORED="$T/prevent"
fi

# The older data put back, whole, over a folder the newer engine has used (a Time Machine restore of the data folder).
rm -rf "$RESTORED" && cp -Rp "$SEED" "$RESTORED"
launch "$NEW" check kept "$RESTORED" "$OUT/5-restore" --engine-data-guard
expect_key "$RESTORED" "$OUT/5-restore" "$KEY" restore

rm -rf "$T"
echo "engine upgrade: $fails failure(s)"
exit $(( fails > 0 ))
