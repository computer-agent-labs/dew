#!/bin/zsh
# Dew performance run: Release build, production GPU mode (no --in-process-gpu), CEF source build paused,
# N measured launches (default 3) each preceded by a seed launch on a fresh profile. Aggregates median / p95 per
# metric into artifacts/perf/<ts>.json + <ts>.md (and artifacts/perf/latest.*).
#
# Usage: scripts/run-perf.sh [--runs N] [--no-build] [--debug] [--mock] [--timeout SEC] [--only "glob"]
#        scripts/run-perf.sh --realworld [--runs N] [--churn-seconds S] [--no-build] …
#   --only       restrict the perf suite to matching tests, e.g. --only "switch*"
#   --realworld  large profile + heavy-web-app suite (RealWorldSuite.swift): per run, a fresh profile seeded with 25
#                workspaces / 1,131 pages (perf-rw-seed), then two cold launches of it: perf-realworld (launch with
#                restore, sidebar at 150/301 pages, 100 workspace switches, command bar, suspension bound) and
#                perf-realworld-web (22 heavy public web apps live: load/FCP/LCP, footprint per process class at
#                5/10/20, switching, scrolling, CPU, churn). Needs the network. Default 1 run. Each launch takes the
#                GUI lock separately (other GUI runs get the screen in between).
#                → artifacts/perf/realworld-<ts>.{json,md}
#   --profile DIR  (with --realworld) real-profile mode: instead of the seed, each run measures a PRIVATE COPY of the
#                real profile DIR (Dew.sqlite): a consistent SQLite snapshot (`.backup`, read-only on DIR, which may
#                be open in another Dew) into a mkdir -m 700 temp dir, deleted after the run with the defaults
#                suite the app created for it. The Chromium dir isn't copied (cookies aren't needed). The app runs with
#                --rw-real-profile --e2e-private: measured workspaces picked by size (largest, closest to 150 pages),
#                the real history, no captures, and only counts / sizes / timings in results and the report — never
#                titles, URLs or history text. → artifacts/perf/realworld-profile-<ts>.{json,md}
#   --scale-only   (with --realworld) skip the heavy-web-app launch.
#   --steps "SUITE:PHASE,…"  (with --realworld; diagnostics) run these suites instead, one launch each (e.g.
#                  perf-profile-memory:mem); no report is generated, the run directories are kept under …-<ts>.runs.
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

RUNS=""; BUILD=1; CONFIG=Release; MOCK=0; TIMEOUT=""; ONLY=""; PHASE=""; REALWORLD=0; CHURN=""; RW_PROFILE=""; SCALE_ONLY=0; FUNCTIONAL=0
CUSTOM_STEPS=""; APP_ARGS=""; COPY_SQL=""
while (( $# )); do
  case "$1" in
    --runs) RUNS="$2"; shift ;;
    --no-build) BUILD=0 ;;
    --debug) CONFIG=Debug ;;
    --mock) MOCK=1 ;;
    --timeout) TIMEOUT="$2"; shift ;;
    --only) ONLY="$2"; shift ;;
    --inner) PHASE=inner ;;
    --inner-one) PHASE=inner-one; ONE_SPEC="$2"; ONE_OUT="$3"; ONE_PROFILE="$4"; ONE_RESET="$5"; shift 4 ;;
    --realworld) REALWORLD=1 ;;
    --churn-seconds) CHURN="$2"; shift ;;
    --profile) RW_PROFILE="${2:A}"; shift ;;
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
if [[ -n "$RW_PROFILE" ]]; then
  (( REALWORLD )) || { echo "--profile needs --realworld" >&2; exit 2; }
  [[ -f "$RW_PROFILE/Dew.sqlite" ]] || { echo "--profile: no Dew.sqlite in the given directory" >&2; exit 2; }
fi
(( REALWORLD )) && { : ${RUNS:=1}; : ${TIMEOUT:=2400}; }
: ${RUNS:=3}; : ${TIMEOUT:=1200}

DERIVED="$ROOT/build/DerivedData"
APP="$DERIVED/Build/Products/$CONFIG/Dew.app"
LOCK="$HOME/Developer/dew-gui/.gui.lock"

# ---------------------------------------------------------------------------------------------------------------
# Inner phase: runs while holding the GUI lock (all launches back to back, nothing else of ours on screen).
# Env: PERF_WORK PERF_FX_URL PERF_RUNS PERF_MOCK PERF_TIMEOUT PERF_ONLY PERF_APP
# ---------------------------------------------------------------------------------------------------------------
launch_once() {   # $1 spec, $2 out dir, $3 profile, $4 reset(0/1)
  local spec="$1" out="$2" profile="$3" reset="$4"
  mkdir -p "$out"
  local t0=$(( int(EPOCHREALTIME * 1000) ))
  local -a args
  args=(--use-mock-keychain "--user-data-dir=$profile" "--e2e=$spec" "--e2e-output=$out" "--fixtures-url=$PERF_FX_URL"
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
  local start=$SECONDS last_refresh=$SECONDS
  while kill -0 "$pid" 2>/dev/null; do
    if (( SECONDS - last_refresh >= 60 )) && [[ -f "$LOCK/owner" ]]; then   # long runs: keep the GUI lock fresh
      echo "$$ $(date +%s) run-perf $spec" > "$LOCK/owner"; last_refresh=$SECONDS
    fi
    if (( SECONDS - start > PERF_TIMEOUT )); then
      log "TIMEOUT $spec — terminating $pid"
      kill -TERM "$pid" 2>/dev/null; sleep 3; kill -KILL "$pid" 2>/dev/null
      echo timeout > "$out/killed"; break
    fi
    sleep 0.5
  done
  sleep 1
  [[ -s "$out/done" ]] && return "$(<"$out/done")"
  return 4
}

# ---- pause the CEF/Chromium source build (only processes under ~/Developer/cef-chromium-build) ----
# Done inside the GUI lock (right before measuring) so the build is not stalled while we wait for the lock.
CEF_BUILD_DIR="$HOME/Developer/cef-chromium-build"
PAUSED=()
resume_build() {
  if (( ${#PAUSED} )); then
    kill -CONT ${PAUSED} 2>/dev/null
    log "resumed ${#PAUSED} CEF build process(es)"
    PAUSED=()
  fi
}
pause_build() {
  local pid cmd cwd
  for pid in $(pgrep -f "automate-git|ninja|siso|clang|autoninja|gclient|python3" 2>/dev/null); do
    [[ "$pid" == "$$" ]] && continue
    cmd="$(ps -o command= -p "$pid" 2>/dev/null)"
    cwd="$(lsof -a -p "$pid" -d cwd -Fn 2>/dev/null | sed -n 's/^n//p' | head -1)"
    if [[ "$cmd" == *"$CEF_BUILD_DIR"* || "$cwd" == "$CEF_BUILD_DIR"* ]]; then
      kill -STOP "$pid" 2>/dev/null && PAUSED+=("$pid")
    fi
  done
  log "paused ${#PAUSED} CEF build process(es)${PAUSED:+: ${PAUSED[*]}}"
}

if [[ "$PHASE" == inner-one ]]; then   # one launch under the GUI lock (realworld mode)
  trap resume_build EXIT
  trap 'resume_build; exit 130' INT TERM HUP
  pause_build
  echo "${#PAUSED}" >> "$PERF_WORK/paused-count"
  log "launch $ONE_SPEC"
  launch_once "$ONE_SPEC" "$ONE_OUT" "$ONE_PROFILE" "$ONE_RESET"
  exit $?
fi

if [[ "$PHASE" == inner ]]; then
  trap resume_build EXIT
  trap 'resume_build; exit 130' INT TERM HUP
  pause_build
  echo "${#PAUSED}" > "$PERF_WORK/paused-count"
  rc=0
  for r in $(seq 1 "$PERF_RUNS"); do
    profile="/tmp/dew-bench-profile-$$-$r"
    log "run $r/$PERF_RUNS: seed"
    launch_once perf-seed "$PERF_WORK/run$r-seed" "$profile" 1 || { log "seed failed (rc $?)"; rc=4; }
    log "run $r/$PERF_RUNS: measure (cold launch of the seeded profile)"
    spec="perf"; [[ -n "$PERF_ONLY" ]] && spec="perf/$PERF_ONLY"
    launch_once "$spec" "$PERF_WORK/run$r" "$profile" 0; prc=$?
    (( prc > rc )) && rc=$prc
    rm -rf "$profile"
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

node "$ROOT/scripts/fixture-server.mjs" --port-file "$WORK/fixtures.json" --quiet --parent-pid $$ >/dev/null &
FX_PID=$!
cleanup() { kill $FX_PID 2>/dev/null; }
trap cleanup EXIT
trap 'cleanup; exit 130' INT TERM
for i in {1..100}; do [[ -s "$WORK/fixtures.json" ]] && break; sleep 0.1; done
FX_URL="$(node -e 'console.log(JSON.parse(require("fs").readFileSync(process.argv[1])).url)' "$WORK/fixtures.json")"

# Environment facts recorded with the results (real-profile mode: executable paths only, no arguments).
OTHER_APPS="$(ps -axo pid=,command= | grep -E 'Dew[^/]*\.app/Contents/MacOS/' | grep -v grep | grep -v "$ROOT/build" | grep -v 'Helper' | sed 's/^ *//' | cut -c1-160)"
[[ -n "$RW_PROFILE" && -n "$OTHER_APPS" ]] && OTHER_APPS="$(print -r -- "$OTHER_APPS" | sed -E 's/ --.*$//')"
[[ -n "$OTHER_APPS" ]] && log "WARNING: other Dew apps running (numbers may be noisy):"$'\n'"$OTHER_APPS"
LOAD="$(sysctl -n vm.loadavg)"

export PERF_WORK="$WORK" PERF_FX_URL="$FX_URL" PERF_RUNS="$RUNS" PERF_MOCK="$MOCK" PERF_TIMEOUT="$TIMEOUT" PERF_ONLY="$ONLY" PERF_APP="$APP"

# ---- real-profile mode: private per-run copies of the real profile ----
RW_TMP=""
rw_suite_cleanup() {   # the defaults suite the app keyed by the copy's path (AppDelegate.defaultsSuiteName)
  local p suite
  for p in "$1" "/private$1"; do
    suite="com.dewbrowser.macos.profile.$(print -rn -- "$p" | shasum -a 256 | cut -c1-24)"
    defaults delete "$suite" >/dev/null 2>&1
    rm -f "$HOME/Library/Preferences/$suite.plist"
  done
}
rw_copy() {   # $1 = destination: a consistent snapshot of the database only (SQLite backup API; the source is opened
                 # read-only — it may be open in the installed Dew, whose WAL is included)
  mkdir -m 700 "$1" || return 1
  ( umask 077; python3 -c '
import sqlite3, sys, urllib.parse
src = sqlite3.connect("file:" + urllib.parse.quote(sys.argv[1]) + "?mode=ro", uri=True)
dst = sqlite3.connect(sys.argv[2])
src.backup(dst)
ok = dst.execute("PRAGMA quick_check").fetchone()[0] == "ok"
dst.close(); src.close()
sys.exit(0 if ok else 1)' "$RW_PROFILE/Dew.sqlite" "$1/Dew.sqlite" )
}
rw_cleanup_all() {
  [[ -n "$RW_TMP" && -d "$RW_TMP" ]] || return 0
  local d
  for d in "$RW_TMP"/run*(N/); do rw_suite_cleanup "$d"; done
  rm -rf "$RW_TMP"
}

if (( REALWORLD )); then
  # Long launches: foreground loss (other apps' windows) makes a test ENV instead of aborting the measurement.
  export PERF_EXTRA="--e2e-allow-inactive${CHURN:+ --e2e-rw-churn-seconds=$CHURN}${APP_ARGS:+ $APP_ARGS}"
  STEPS=("perf-rw-seed seed 1" "perf-realworld scale 0" "perf-realworld-web web 0")
  KIND=realworld
  if [[ -n "$RW_PROFILE" ]]; then
    PERF_EXTRA+=" --rw-real-profile --e2e-private"
    STEPS=("perf-realworld scale 0")
    (( SCALE_ONLY )) || STEPS+=("perf-realworld-web web 0")
    KIND=realworld-profile
    tmpbase="${TMPDIR:-/tmp}"
    RW_TMP="$(mktemp -d "${tmpbase%/}/dew-rw-profile.XXXXXX")" || { log "cannot create a private temp dir"; exit 2; }
    chmod 700 "$RW_TMP" || exit 2
    trap 'cleanup; rw_cleanup_all' EXIT
    trap 'cleanup; rw_cleanup_all; exit 130' INT TERM HUP
  elif (( SCALE_ONLY )); then
    STEPS=("perf-rw-seed seed 1" "perf-realworld scale 0")
  fi
  if [[ -n "$CUSTOM_STEPS" ]]; then
    STEPS=(); for st in ${(s:,:)CUSTOM_STEPS}; do STEPS+=("${st%%:*} ${st#*:} 0"); done
    KIND+=-steps
  fi
  (( FUNCTIONAL )) && KIND+=-functional
  PHASES=(); for st in "${STEPS[@]}"; do PHASES+=("${${(s: :)st}[2]}"); done
  log "realworld: $RUNS run(s), $CONFIG, fixtures $FX_URL, load $LOAD${RW_PROFILE:+, real profile (private copies)}$( (( FUNCTIONAL )) && echo ', FUNCTIONAL (timings not meaningful)')"
  RC=0
  for r in $(seq 1 "$RUNS"); do
    if [[ -n "$RW_PROFILE" ]]; then
      profile="$RW_TMP/run$r"
      rw_copy "$profile" || { log "run $r: could not snapshot the profile — skipping"; RC=4; rm -rf "$profile"; continue; }
      if [[ -n "$COPY_SQL" ]]; then
        python3 -c 'import sqlite3, sys
con = sqlite3.connect(sys.argv[1]); con.executescript(sys.argv[2]); con.commit(); con.execute("VACUUM"); con.close()' \
          "$profile/Dew.sqlite" "$COPY_SQL" || { log "run $r: --copy-sql failed — skipping"; RC=4; rm -rf "$profile"; continue; }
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
      [[ "$2" == seed && ! -s "$WORK/run$r-seed/results.json" ]] && { log "seed failed (rc $lrc) — skipping run $r"; break; }
    done
    if [[ -n "$RW_PROFILE" ]]; then
      # Privacy gate: no title / URL / host of the copy may appear in this run's outputs (counts printed, never strings).
      outs=("$WORK"/run$r-*(N/))
      lcrc=0
      (( ${#outs} )) && { python3 "$ROOT/Tests/E2E/tools/profile-leak-check.py" "$profile/Dew.sqlite" "${outs[@]}"; lcrc=$?; }
      if (( lcrc )); then
        log "run $r: privacy gate failed (rc $lcrc) — discarding this run's outputs"
        rm -rf "$WORK"/run$r-*(N/); RC=4
      fi
      rw_suite_cleanup "$profile"
    fi
    rm -rf "$profile"
  done
  rw_cleanup_all
  PAUSED_COUNT="$(awk '{s+=$1} END {print s+0}' "$WORK/paused-count" 2>/dev/null || echo 0)"
  OUT="$ROOT/artifacts/perf/$KIND-$TS"
  RW_NOTE="${RW_PROFILE_DATA_NOTE:-not used}"
  [[ -n "$RW_PROFILE" ]] && RW_NOTE="a real profile: a private copy per run (deleted afterwards); counts, sizes and timings only"
  if [[ -n "$CUSTOM_STEPS" ]]; then
    mkdir -p "$OUT.runs" && rsync -a --exclude '*.png' "$WORK/" "$OUT.runs/" 2>/dev/null
    log "custom steps: no report; run directories in $OUT.runs (launch rc $RC)"
    rm -rf "$WORK"
    exit $RC
  fi
  node "$ROOT/Tests/E2E/tools/realworld-report.mjs" --work "$WORK" --out "$OUT" --config "$CONFIG" --load "$LOAD" \
    --paused "$PAUSED_COUNT" --other-apps "$OTHER_APPS" --git "$(git -C "$ROOT" rev-parse --short HEAD)" \
    --profile-data "$RW_NOTE" \
    --phases "${(j:,:)PHASES}" ${RW_PROFILE:+--profile-mode} $( (( FUNCTIONAL )) && echo --functional )
  ARC=$?
  mkdir -p "$OUT.runs" && rsync -a --exclude '*.png' "$WORK/" "$OUT.runs/" 2>/dev/null
  log "results: $OUT.json / $OUT.md (launch rc $RC, report rc $ARC)"
  rm -rf "$WORK"
  (( RC > 1 )) && exit $RC
  exit $ARC
fi
log "measuring: $RUNS run(s), $CONFIG, $( (( MOCK )) && echo mock || echo default) engine, fixtures $FX_URL, load $LOAD"
"$ROOT/scripts/with-gui-lock.sh" "$0" --inner; RC=$?
PAUSED_COUNT="$(cat "$WORK/paused-count" 2>/dev/null || echo 0)"

# ---- aggregate ----
OUT="$ROOT/artifacts/perf/$TS"
node "$ROOT/Tests/E2E/tools/perf-aggregate.mjs" --work "$WORK" --out "$OUT" --config "$CONFIG" --load "$LOAD" \
  --paused "$PAUSED_COUNT" --other-apps "$OTHER_APPS" --git "$(git -C "$ROOT" rev-parse --short HEAD)"
ARC=$?
mkdir -p "$OUT.runs" && rsync -a --exclude '*.png' "$WORK/" "$OUT.runs/" 2>/dev/null
cp "$OUT.json" "$ROOT/artifacts/perf/latest.json" 2>/dev/null; cp "$OUT.md" "$ROOT/artifacts/perf/latest.md" 2>/dev/null
log "results: $OUT.json / $OUT.md (launch rc $RC, aggregate rc $ARC)"
rm -rf "$WORK"
(( RC > 1 )) && exit $RC
exit $ARC
