#!/bin/zsh
# Dew performance run: ReleaseE2E build (Release with the test harness compiled in), production GPU mode (no --in-process-gpu), CEF source build idle,
# N measured launches (default 3) each preceded by a seed launch on a fresh profile. Aggregates median / p95 per
# metric into artifacts/perf/<ts>.json + <ts>.md (and artifacts/perf/latest.*).
#
# Usage: scripts/run-perf.sh [--runs N] [--no-build] [--debug] [--mock] [--timeout SEC] [--only "glob"]
#        scripts/run-perf.sh --realworld [--runs N] [--churn-seconds S] [--no-build] …
#   --app APP    test an exact staged app (implies --no-build)
#   --only       restrict the perf suite to matching tests, e.g. --only "switch*"
#   --realworld  large profile + heavy-web-app suite (RealWorldSuite.swift): per run, a fresh profile seeded with 25
#                workspaces / 1,131 pages (perf-rw-seed), then two cold launches of it: perf-realworld (launch with
#                restore, sidebar at 150/301 pages, 100 workspace switches, command bar, suspension bound) and
#                perf-realworld-web (22 heavy public web apps live: load/FCP/LCP, footprint per process class at
#                5/10/20, switching, scrolling, CPU, churn). Needs the network. Default 1 run. Each launch takes the
#                GUI lock separately (other GUI runs get the screen in between).
#                → artifacts/perf/realworld-<ts>.{json,md}
#   --profile DIR  (with --realworld) real-profile mode: instead of the seed, each run measures a PRIVATE COPY of the
#                complete closed profile DIR: an APFS copy of its database, Chromium cookies, extensions and site data,
#                plus its preferences suite, into a mode-700 temp dir, deleted after the run with its defaults suite.
#                The source must be closed (a consistent private snapshot is suitable). The app runs with
#                --rw-real-profile --e2e-private: measured workspaces picked by size (largest, closest to 150 pages),
#                the real history, no captures, and only counts / sizes / timings in results and the report — never
#                titles, URLs or history text. → artifacts/perf/realworld-profile-<ts>.{json,md}
#   --scale-only   (with --realworld) skip the heavy-web-app launch.
#   --steps "SUITE:PHASE,…"  (with --realworld; diagnostics) run these suites instead, one launch each (e.g.
#                  perf-real-memory:mem); no report is generated, the run directories are kept under …-<ts>.runs.
#   --app-args "…" extra app arguments for every launch (e.g. --mem-wait-sampler for scripts/mem-sampler.sh).
#   --copy-sql "…" (with --profile; diagnostics) SQL run on each private copy after the snapshot, e.g. to measure the
#                  profile without its history ("DELETE FROM historyVisit; DELETE FROM historyItem"). Never the source.
#   --functional   allowed in background mode (.e2e-background): checks the logic end to end; the report is marked
#                  FUNCTIONAL and its timings are not meaningful (hidden desktop). → …-functional-<ts>.{json,md}
# Measurements (see Sources/DewApp/Testing/Suites/PerfSuite.swift):
#   cold launch (open → process start → window key → first page displayed → first contentful paint [Chromium]),
#   200 warm tab switches, create/close 200 tabs, memory at 1/10/50 tabs, sidebar scroll/drag frame times at
#   500 tabs, idle CPU with hidden busy pages, command-bar keystroke latency with 10k history (needs the hook).
set -u
setopt no_nomatch
zmodload zsh/datetime zsh/mathfunc
ROOT="${0:A:h:h}"
cd "$ROOT"
source "$ROOT/scripts/e2e-background.sh"
if (( DEW_BG )) && [[ "${1:-}" != --inner-one ]] && (( ! ${argv[(Ie)--functional]} )); then
  echo "run-perf: background mode is on (${DEW_BG_MARKER} / DEW_E2E_BACKGROUND) — timings on a hidden desktop aren't meaningful; run it when the Mac is free (or pass --functional to check the logic only)." >&2
  exit 3
fi

log() { print -r -- "[run-perf $(date +%H:%M:%S)] $*" }

profile_paths() {
  print -r -- "$1"
  if [[ "$1" == /private/* ]]; then print -r -- "${1#/private}";
  elif [[ "$1" == /tmp/* || "$1" == /var/* ]]; then print -r -- "/private$1"; fi
}
# A profile's database.
db_in() { print -r -- "$1/Dew.sqlite" }
profile_suite() { print -r -- "com.dewbrowser.macos.profile.$(print -rn -- "$1" | shasum -a 256 | cut -c1-24)" }
profile_suite_cleanup() {   # the defaults suite the app keyed by the copy's path (AppDelegate.defaultsSuiteName)
  local p suite
  for p in "${(@f)$(profile_paths "$1")}"; do
    suite="$(profile_suite "$p")"
    defaults delete "$suite" >/dev/null 2>&1
    rm -f "$HOME/Library/Preferences/$suite.plist"
  done
}

RUNS=""; BUILD=1; CONFIG=ReleaseE2E; MOCK=0; TIMEOUT=""; ONLY=""; PHASE=""; REALWORLD=0; CHURN=""; REAL_PROFILE=""; SCALE_ONLY=0; FUNCTIONAL=0
CUSTOM_STEPS=""; APP_ARGS=""; COPY_SQL=""
while (( $# )); do
  case "$1" in
    --runs) RUNS="$2"; shift ;;
    --no-build) BUILD=0 ;;
    --app) APP_OVERRIDE="${2:A}"; BUILD=0; shift ;;
    --debug) CONFIG=Debug ;;
    --mock) MOCK=1 ;;
    --timeout) TIMEOUT="$2"; shift ;;
    --only) ONLY="$2"; shift ;;
    --inner) PHASE=inner ;;
    --inner-one) PHASE=inner-one; ONE_SPEC="$2"; ONE_OUT="$3"; ONE_PROFILE="$4"; ONE_RESET="$5"; shift 4 ;;
    --realworld) REALWORLD=1 ;;
    --churn-seconds) CHURN="$2"; shift ;;
    --profile) REAL_PROFILE="${2:A}"; shift ;;
    --scale-only) SCALE_ONLY=1 ;;
    --functional) FUNCTIONAL=1 ;;
    --steps) CUSTOM_STEPS="$2"; shift ;;
    --app-args) APP_ARGS="$2"; shift ;;
    --copy-sql) COPY_SQL="$2"; shift ;;
    -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
    *) echo "unknown argument $1" >&2; exit 2 ;;
  esac
  shift
done
if [[ -n "$REAL_PROFILE" ]]; then
  (( REALWORLD )) || { echo "--profile needs --realworld" >&2; exit 2; }
  [[ -f "$(db_in "$REAL_PROFILE")" ]] || { echo "--profile: no Dew.sqlite in the given directory" >&2; exit 2; }
fi
(( REALWORLD )) && { : ${RUNS:=1}; : ${TIMEOUT:=2400}; }
: ${RUNS:=3}; : ${TIMEOUT:=1200}

DERIVED="$ROOT/build/DerivedData"
APP="$DERIVED/Build/Products/$CONFIG/Dew.app"
[[ -n "${APP_OVERRIDE:-}" ]] && APP="$APP_OVERRIDE"
LOCK="$GUI_LOCK_DIR/.gui.lock"  # held by with-gui-lock.sh (scripts/gui-lock-dir.sh)

# ---------------------------------------------------------------------------------------------------------------
# Inner phase: runs while holding the GUI lock (all launches back to back, nothing else of ours on screen).
# Env: PERF_WORK PERF_FX_URL PERF_RUNS PERF_MOCK PERF_TIMEOUT PERF_ONLY PERF_APP
# ---------------------------------------------------------------------------------------------------------------
ACTIVE_PID=""; ACTIVE_GUARD_PID=""; ACTIVE_OUTPUT=""
cleanup_perf_launch() {
  [[ -n "$ACTIVE_GUARD_PID" ]] && { kill "$ACTIVE_GUARD_PID" 2>/dev/null; wait "$ACTIVE_GUARD_PID" 2>/dev/null; }
  if [[ -n "$ACTIVE_PID" ]]; then
    local executable="$(ps -p "$ACTIVE_PID" -o comm= 2>/dev/null)"
    # A stale PID must not terminate an unrelated process. Only this dedicated bundle is ours.
    if [[ "$executable" == "$PERF_APP/Contents/MacOS/"* ]]; then
      [[ -n "$ACTIVE_OUTPUT" ]] && echo interrupted > "$ACTIVE_OUTPUT/killed"
      kill -TERM "$ACTIVE_PID" 2>/dev/null
      for i in {1..30}; do kill -0 "$ACTIVE_PID" 2>/dev/null || break; sleep 0.1; done
      executable="$(ps -p "$ACTIVE_PID" -o comm= 2>/dev/null)"
      [[ "$executable" == "$PERF_APP/Contents/MacOS/"* ]] && kill -KILL "$ACTIVE_PID" 2>/dev/null
    fi
  fi
  ACTIVE_PID=""; ACTIVE_GUARD_PID=""; ACTIVE_OUTPUT=""
}

launch_once() {   # $1 spec, $2 out dir, $3 profile, $4 reset(0/1)
  local spec="$1" out="$2" profile="$3" reset="$4"
  mkdir -p "$out"
  ACTIVE_OUTPUT="$out"
  python3 "$ROOT/Tests/E2E/tools/perf-resource-guard.py" --preflight --output "$out" --baseline-swap "$PERF_BASELINE_SWAP" || { log "resource preflight blocked $spec"; return 4; }
  # Only this launch's shutdown is evidence. Full-profile copies include historical diagnostic logs.
  rm -f "$profile/Chromium/dew-engine.log" "$profile/Chromium/chromium.log"
  local t0=$(( int(EPOCHREALTIME * 1000) ))
  local -a args
  args=(--use-mock-keychain "--user-data-dir=$profile" "--e2e=$spec" "--e2e-output=$out" "--fixtures-url=$PERF_FX_URL"
        "--dew-api=$PERF_FX_URL/mock-api"
        --disable-backgrounding-occluded-windows "--e2e-launch-t0=$t0")
  [[ -n "${PERF_EXTRA:-}" ]] && args+=(${=PERF_EXTRA})
  (( reset )) && args+=(--reset-state)
  (( PERF_MOCK )) && args+=(--mock-engine)
  print -r -- "${args[*]}" > "$out/arguments.txt"
  [[ -f "$LOCK/owner" ]] && echo "$$ $(date +%s) run-perf $spec" > "$LOCK/owner"   # keep the lock fresh (stale after 15 min)
  open -n "${BG_OPEN[@]}" "$PERF_APP" --args "${args[@]}" "${BG_ARGS[@]}" || return 4
  local pid=""
  for i in {1..600}; do [[ -s "$out/pid" ]] && { pid="$(<"$out/pid")"; break; }; sleep 0.1; done
  [[ -n "$pid" ]] || { log "no pid for $spec"; return 4; }
  ACTIVE_PID="$pid"
  python3 "$ROOT/Tests/E2E/tools/perf-resource-guard.py" --pid "$pid" --output "$out" --deadline "$PERF_TIMEOUT" --baseline-swap "$PERF_BASELINE_SWAP" &
  local guard_pid=$!
  ACTIVE_GUARD_PID="$guard_pid"
  local start=$SECONDS last_refresh=$SECONDS
  while kill -0 "$pid" 2>/dev/null; do
    if (( SECONDS - last_refresh >= 60 )) && [[ -f "$LOCK/owner" ]]; then   # long runs: keep the GUI lock fresh
      echo "$$ $(date +%s) run-perf $spec" > "$LOCK/owner"; last_refresh=$SECONDS
    fi
    if [[ -f "$out/resource-stop" ]] || ! kill -0 "$guard_pid" 2>/dev/null; then
      log "resource guard stopped $spec — terminating owned pid $pid"
      [[ -f "$out/resource-stop" ]] || echo guard-exited > "$out/resource-stop"
      kill -TERM "$pid" 2>/dev/null; sleep 3; kill -0 "$pid" 2>/dev/null && kill -KILL "$pid" 2>/dev/null
      echo resource-stop > "$out/killed"; break
    fi
    if (( SECONDS - start > PERF_TIMEOUT )); then
      log "TIMEOUT $spec — terminating $pid"
      kill -TERM "$pid" 2>/dev/null; sleep 3; kill -KILL "$pid" 2>/dev/null
      echo timeout > "$out/killed"; break
    fi
    sleep 0.5
  done
  kill "$guard_pid" 2>/dev/null; wait "$guard_pid" 2>/dev/null
  ACTIVE_PID=""; ACTIVE_GUARD_PID=""; ACTIVE_OUTPUT=""
  sleep 1
  local unclean=0
  rg -q 'skipping CefShutdown' "$profile/Chromium/dew-engine.log" 2>/dev/null && echo skipped > "$out/shutdown-skipped"
  if [[ -f "$out/killed" || -f "$out/shutdown-forced" || -f "$out/shutdown-skipped" ]]; then
    log "unclean shutdown: $spec"
    unclean=1
  fi
  python3 "$ROOT/Tests/E2E/tools/check-process-drain.py" "$PERF_APP" "$out/process-drain.json" || unclean=1
  (( unclean )) && return 4
  [[ -s "$out/done" ]] && return "$(<"$out/done")"
  return 4
}

# Reject an active shared CEF build rather than stopping another task's processes.
# scripts/build-codec-cef.sh's source build: next to the main checkout, unless CEF_SOURCE_BUILD_DIR says otherwise.
MAIN_ROOT="$(git -C "$ROOT" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" && MAIN_ROOT="${MAIN_ROOT:h}" || MAIN_ROOT="$ROOT"
CEF_BUILD_DIR="${CEF_SOURCE_BUILD_DIR:-${MAIN_ROOT:h}/cef-chromium-build-158}"
require_idle_build() {
  local pid cmd cwd
  for pid in $(pgrep -f "automate-git|ninja|siso|clang|autoninja|gclient|python3" 2>/dev/null); do
    [[ "$pid" == "$$" ]] && continue
    cmd="$(ps -o command= -p "$pid" 2>/dev/null)"
    cwd="$(lsof -a -p "$pid" -d cwd -Fn 2>/dev/null | sed -n 's/^n//p' | head -1)"
    if [[ "$cmd" == *"$CEF_BUILD_DIR"* || "$cwd" == "$CEF_BUILD_DIR"* ]]; then
      log "measurement deferred: a shared CEF build is active"
      return 1
    fi
  done
  return 0
}

if [[ "$PHASE" == inner-one ]]; then   # one launch under the GUI lock (realworld mode)
  trap 'cleanup_perf_launch' EXIT
  trap 'exit 130' INT TERM HUP
  require_idle_build || exit 4
  echo 0 >> "$PERF_WORK/paused-count"
  log "launch $ONE_SPEC"
  launch_once "$ONE_SPEC" "$ONE_OUT" "$ONE_PROFILE" "$ONE_RESET"
  exit $?
fi

if [[ "$PHASE" == inner ]]; then
  trap 'cleanup_perf_launch' EXIT
  trap 'exit 130' INT TERM HUP
  require_idle_build || exit 4
  echo 0 > "$PERF_WORK/paused-count"
  rc=0
  for r in $(seq 1 "$PERF_RUNS"); do
    profile="/tmp/dew-bench-profile-$$-$r"
    log "run $r/$PERF_RUNS: seed"
    if ! launch_once perf-seed "$PERF_WORK/run$r-seed" "$profile" 1; then
      log "seed failed — aborting measurements"; rc=4
      profile_suite_cleanup "$profile"; rm -rf "$profile"
      break
    fi
    log "run $r/$PERF_RUNS: measure (cold launch of the seeded profile)"
    spec="perf"; [[ -n "$PERF_ONLY" ]] && spec="perf/$PERF_ONLY"
    launch_once "$spec" "$PERF_WORK/run$r" "$profile" 0; prc=$?
    (( prc > rc )) && rc=$prc
    profile_suite_cleanup "$profile"
    rm -rf "$profile"
    (( prc >= 4 )) && break
  done
  exit $rc
fi

# ---------------------------------------------------------------------------------------------------------------
# Outer phase
# ---------------------------------------------------------------------------------------------------------------
TS="$(date +%Y%m%d-%H%M%S)"
WORK="$(mktemp -d /tmp/dew-bench-$TS-XXXX)"
mkdir -p "$ROOT/artifacts/perf"

if (( BUILD )); then
  log "building $CONFIG…"
  { xcodegen generate --quiet && xcodebuild -project Dew.xcodeproj -scheme Dew -configuration "$CONFIG" \
      -derivedDataPath "$DERIVED" build -quiet; } > "$WORK/build.log" 2>&1
  if (( $? )); then log "BUILD FAILED"; grep -E "error:" "$WORK/build.log" | head -20; exit 2; fi
fi
[[ -x "$APP/Contents/MacOS/Dew" ]] || { log "app not found: $APP"; exit 2; }
python3 "$ROOT/Tests/E2E/tools/build-manifest.py" "$APP" "$ROOT" "$WORK/build-identity.json" || exit 2
python3 "$ROOT/Tests/E2E/tools/perf-resource-guard.py" --preflight --output "$WORK" || { log "batch resource preflight blocked"; exit 4; }
export PERF_BASELINE_SWAP="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["swap_used_bytes"])' "$WORK/resource-preflight.json")"

node "$ROOT/scripts/fixture-server.mjs" --port-file "$WORK/fixtures.json" --quiet --parent-pid $$ >/dev/null &
FX_PID=$!
cleanup() { kill $FX_PID 2>/dev/null; }
trap cleanup EXIT
trap 'cleanup; exit 130' INT TERM
for i in {1..100}; do [[ -s "$WORK/fixtures.json" ]] && break; sleep 0.1; done
FX_URL="$(node -e 'console.log(JSON.parse(require("fs").readFileSync(process.argv[1])).url)' "$WORK/fixtures.json")"

# Environment facts recorded with the results (real-profile mode: executable paths only, no arguments).
OTHER_APPS="$(ps -axo pid=,comm= | grep -E 'Dew[^/]*\.app/Contents/MacOS/' | grep -v "$ROOT/build" | grep -v 'Helper' | sed 's/^ *//' | cut -c1-160)"
[[ -n "$OTHER_APPS" ]] && log "WARNING: other Dew apps running (numbers may be noisy):"$'\n'"$OTHER_APPS"
LOAD="$(sysctl -n vm.loadavg)"

export PERF_WORK="$WORK" PERF_FX_URL="$FX_URL" PERF_RUNS="$RUNS" PERF_MOCK="$MOCK" PERF_TIMEOUT="$TIMEOUT" PERF_ONLY="$ONLY" PERF_APP="$APP"

# ---- real-profile mode: private per-run copies of the real profile ----
REAL_TMP=""
real_copy() {   # $1 = destination; the source is a closed, consistent full-profile snapshot.
  local p prefs="$WORK/real-preferences.plist"
  for p in "${(@f)$(profile_paths "$REAL_PROFILE")}"; do
    pgrep -f -- "--user-data-dir=$p" >/dev/null && { log "source profile is open; refusing an inconsistent copy"; return 1; }
  done
  mkdir -m 700 "$1" || return 1
  cp -cR "$REAL_PROFILE/." "$1/" || return 1
  chmod 700 "$1" || return 1
  for p in "${(@f)$(profile_paths "$REAL_PROFILE")}"; do
    if (umask 077; defaults export "$(profile_suite "$p")" "$prefs" 2>/dev/null); then
      local destination
      for destination in "${(@f)$(profile_paths "$1")}"; do
        defaults import "$(profile_suite "$destination")" "$prefs" >/dev/null 2>&1 || { rm -f "$prefs"; return 1; }
      done
      break
    fi
  done
  rm -f "$prefs"
  ( umask 077; python3 -c '
import sqlite3, sys, urllib.parse
con = sqlite3.connect("file:" + urllib.parse.quote(sys.argv[1]) + "?mode=ro", uri=True)
ok = con.execute("PRAGMA quick_check").fetchone()[0] == "ok"
con.close()
sys.exit(0 if ok else 1)' "$(db_in "$1")" )
}
real_cleanup_all() {
  [[ -n "$REAL_TMP" && -d "$REAL_TMP" ]] || return 0
  local d
  for d in "$REAL_TMP"/run*(N/); do profile_suite_cleanup "$d"; done
  rm -rf "$REAL_TMP"
}

if (( REALWORLD )); then
  # Long launches: foreground loss (other apps' windows) makes a test ENV instead of aborting the measurement.
  export PERF_EXTRA="--e2e-allow-inactive${CHURN:+ --e2e-rw-churn-seconds=$CHURN}${APP_ARGS:+ $APP_ARGS}"
  STEPS=("perf-rw-seed seed 1" "perf-realworld scale 0" "perf-realworld-web web 0")
  KIND=realworld
  if [[ -n "$REAL_PROFILE" ]]; then
    PERF_EXTRA+=" --rw-real-profile --e2e-private"
    STEPS=("perf-realworld scale 0")
    (( SCALE_ONLY )) || STEPS+=("perf-realworld-web web 0")
    KIND=realworld-profile
    tmpbase="${TMPDIR:-/tmp}"
    REAL_TMP="$(mktemp -d "${tmpbase%/}/dew-rw-profile.XXXXXX")" || { log "cannot create a private temp dir"; exit 2; }
    chmod 700 "$REAL_TMP" || exit 2
    trap 'cleanup; real_cleanup_all' EXIT
    trap 'cleanup; real_cleanup_all; exit 130' INT TERM HUP
  elif (( SCALE_ONLY )); then
    STEPS=("perf-rw-seed seed 1" "perf-realworld scale 0")
  fi
  if [[ -n "$CUSTOM_STEPS" ]]; then
    STEPS=(); for st in ${(s:,:)CUSTOM_STEPS}; do STEPS+=("${st%%:*} ${st#*:} 0"); done
    KIND+=-steps
  fi
  (( FUNCTIONAL )) && KIND+=-functional
  PHASES=(); for st in "${STEPS[@]}"; do PHASES+=("${${(s: :)st}[2]}"); done
  log "realworld: $RUNS run(s), $CONFIG, fixtures $FX_URL, load $LOAD${REAL_PROFILE:+, real profile (private copies)}$( (( FUNCTIONAL )) && echo ', FUNCTIONAL (timings not meaningful)')"
  RC=0
  for r in $(seq 1 "$RUNS"); do
    if [[ -n "$REAL_PROFILE" ]]; then
      profile="$REAL_TMP/run$r"
      real_copy "$profile" || { log "run $r: could not snapshot the profile — skipping"; RC=4; rm -rf "$profile"; continue; }
      if [[ -n "$COPY_SQL" ]]; then
        python3 -c 'import sqlite3, sys
con = sqlite3.connect(sys.argv[1]); con.executescript(sys.argv[2]); con.commit(); con.execute("VACUUM"); con.close()' \
          "$(db_in "$profile")" "$COPY_SQL" || { log "run $r: --copy-sql failed — skipping"; RC=4; rm -rf "$profile"; continue; }
        log "run $r: --copy-sql applied to the private copy"
      fi
    else
      profile="/tmp/dew-bench-rw-profile-$$-$r"
    fi
    for step in "${STEPS[@]}"; do
      set -- ${=step}
      log "run $r/$RUNS: $1"
      "$ROOT/scripts/with-gui-lock.sh" "$0" --inner-one "$1" "$WORK/run$r-$2" "$profile" "$3"; lrc=$?
      (( lrc > RC )) && RC=$lrc
      (( lrc >= 4 )) && { log "launch stopped; skipping remaining workload"; break; }
      [[ "$2" == seed && ! -s "$WORK/run$r-seed/results.json" ]] && { log "seed failed (rc $lrc) — skipping run $r"; break; }
    done
    if [[ -n "$REAL_PROFILE" ]]; then
      # Privacy gate: no title / URL / host of the copy may appear in this run's outputs (counts printed, never strings).
      outs=("$WORK"/run$r-*(N/))
      lcrc=0
      (( ${#outs} )) && { python3 "$ROOT/Tests/E2E/tools/profile-leak-check.py" --redact "$(db_in "$REAL_PROFILE")" "${outs[@]}"; lcrc=$?; }
      if (( lcrc )); then
        log "run $r: privacy gate failed (rc $lcrc) — discarding this run's outputs"
        rm -rf "$WORK"/run$r-*(N/); RC=4
      fi
      profile_suite_cleanup "$profile"
    fi
    profile_suite_cleanup "$profile"
    rm -rf "$profile"
    (( RC >= 4 )) && break
  done
  real_cleanup_all
  PAUSED_COUNT="$(awk '{s+=$1} END {print s+0}' "$WORK/paused-count" 2>/dev/null || echo 0)"
  OUT="$ROOT/artifacts/perf/$KIND-$TS"
  REAL_NOTE="${RW_REAL_DATA_NOTE:-not used}"
  [[ -n "$REAL_PROFILE" ]] && REAL_NOTE="complete closed real profile copied per run, including Chromium cookies, extensions, site data and preferences (deleted afterwards); counts, sizes and timings only"
  if [[ -n "$CUSTOM_STEPS" ]]; then
    mkdir -p "$OUT.runs" && rsync -a --exclude '*.png' "$WORK/" "$OUT.runs/" 2>/dev/null
    log "custom steps: no report; run directories in $OUT.runs (launch rc $RC)"
    rm -rf "$WORK"
    exit $RC
  fi
  node "$ROOT/Tests/E2E/tools/realworld-report.mjs" --work "$WORK" --out "$OUT" --runs "$RUNS" --config "$CONFIG" --load "$LOAD" \
    --paused "$PAUSED_COUNT" --other-apps "$OTHER_APPS" --git "$(git -C "$ROOT" rev-parse --short HEAD)" \
    --profile-data "$REAL_NOTE" \
    --phases "${(j:,:)PHASES}" ${REAL_PROFILE:+--real-profile} $( (( FUNCTIONAL )) && echo --functional )
  ARC=$?
  mkdir -p "$OUT.runs" && rsync -a --exclude '*.png' "$WORK/" "$OUT.runs/" 2>/dev/null
  log "results: $OUT.json / $OUT.md (launch rc $RC, report rc $ARC)"
  rm -rf "$WORK"
  (( RC != 0 )) && exit $RC
  exit $ARC
fi
log "measuring: $RUNS run(s), $CONFIG, $( (( MOCK )) && echo mock || echo default) engine, fixtures $FX_URL, load $LOAD"
"$ROOT/scripts/with-gui-lock.sh" "$0" --inner; RC=$?
PAUSED_COUNT="$(cat "$WORK/paused-count" 2>/dev/null || echo 0)"

# ---- aggregate ----
OUT="$ROOT/artifacts/perf/$TS"
node "$ROOT/Tests/E2E/tools/perf-aggregate.mjs" --work "$WORK" --out "$OUT" --runs "$RUNS" --config "$CONFIG" --load "$LOAD" \
  --paused "$PAUSED_COUNT" --other-apps "$OTHER_APPS" --git "$(git -C "$ROOT" rev-parse --short HEAD)"
ARC=$?
mkdir -p "$OUT.runs" && rsync -a --exclude '*.png' "$WORK/" "$OUT.runs/" 2>/dev/null
cp "$OUT.json" "$ROOT/artifacts/perf/latest.json" 2>/dev/null; cp "$OUT.md" "$ROOT/artifacts/perf/latest.md" 2>/dev/null
log "results: $OUT.json / $OUT.md (launch rc $RC, aggregate rc $ARC)"
rm -rf "$WORK"
(( RC != 0 )) && exit $RC
exit $ARC
