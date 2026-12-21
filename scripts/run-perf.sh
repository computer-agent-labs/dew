#!/bin/zsh
# Dew performance run: ReleaseE2E build (Release with the test harness compiled in), production GPU mode (no --in-process-gpu), CEF source build idle.
# Seeds a template profile once per app, then APFS-clones the profile directory and defaults suite before each of N
# measured cold launches (default 3). Aggregates median / p95 per metric into artifacts/perf/<ts>.json + <ts>.md
# (and artifacts/perf/latest.*), or in A/B mode into artifacts/perf/ab-<ts>.{json,md} + summary.{json,md} + apps.txt.
#
# Usage: scripts/run-perf.sh [--runs N] [--no-build] [--debug] [--mock] [--timeout SEC] [--only "glob"]
#        scripts/run-perf.sh --ab-a main|APP [--ab-b APP | --app APP] [--ab-names "main pr"] [--ab-order ab|ba]
#                            [--ab-main-cfg release|release-perf|debug] [--ab-mixed-ok] [--runs N] [--only "glob"]
#        scripts/run-perf.sh --realworld [--runs N] [--churn-seconds S] [--no-build] …
#   --app APP    test an exact staged app (implies --no-build; in A/B mode, defaults arm B when --ab-b/AB_B is unset)
#   --only       restrict the perf suite to matching tests, e.g. --only "switch*"
#   --ab-a       alternating A/B mode inside one GUI lock: path to app A, or "main" to clone the shared baseline build
#                under $DEW_BASELINE_DIR/<cfg>/current (env: AB_A; requires DEW_BASELINE_DIR). Seeds each arm once and
#                alternates measured cold launches (A-1, B-1, A-2, B-2, …).
#   --ab-b       path to app B in A/B mode (env: AB_B; defaults to --app / DEW_APP / APP / built app)
#   --ab-names   two distinct arm names for reports and files (env: AB_NAMES; default "main pr" with main, else "a b")
#   --ab-order   round order: "ab" (A first, default) or "ba" (B first) (env: AB_ORDER)
#   --ab-main-cfg  shared baseline config when --ab-a main: release, release-perf, or debug (env: AB_MAIN_CFG; defaults
#                  to debug with --debug, release-perf when DEW_OPT_MODE=perf, else release)
#   --ab-mixed-ok  allow comparing two apps built in different compile modes instead of exiting 2 (env: AB_MIXED_OK=1)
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
#   --functional   (with --realworld) allowed in background mode (.e2e-background): checks the logic end to end; the
#                  report is marked FUNCTIONAL and its timings are not meaningful (hidden desktop).
#                  → …-functional-<ts>.{json,md}
# Measurements (see Sources/DewApp/Testing/Suites/PerfSuite.swift):
#   cold launch (open → process start → window key → first page displayed → first contentful paint [Chromium]),
#   200 warm tab switches, create/close 200 tabs, memory at 1/10/50 tabs, sidebar scroll/drag frame times at
#   500 tabs, idle CPU with hidden busy pages, command-bar keystroke latency with 10k history (needs the hook).
set -u
setopt no_nomatch
zmodload zsh/datetime zsh/mathfunc zsh/system
ROOT="${0:A:h:h}"
cd "$ROOT"
source "$ROOT/scripts/e2e-background.sh"
if (( DEW_BG )) && [[ "${1:-}" != --inner-one ]] && (( ! ${argv[(Ie)--functional]} )); then
  echo "run-perf: background mode is on (${DEW_BG_MARKER} / DEW_E2E_BACKGROUND) — timings on a hidden desktop aren't meaningful; run it when the Mac is free (or pass --realworld --functional to check the logic only)." >&2
  exit 3
fi

log() { print -r -- "[run-perf $(date +%H:%M:%S)] $*" }
die() { echo "run-perf: $*" >&2; exit 2 }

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

# APFS-clone a seeded template profile directory and import its UserDefaults suite into the destination's suite
# through `defaults export` / `defaults import` so cfprefsd sees the copied keys immediately.
clone_profile() {   # $1 = template dir, $2 = destination dir
  local src="$1" dst="$2" p destination prefs="$PERF_WORK/clone-prefs-$$.plist"
  rm -rf "$dst"
  if ! cp -cR "$src" "$dst" 2>/dev/null; then
    rm -rf "$dst"
    cp -R "$src" "$dst" || return 1
  fi
  rm -f "$dst/Chromium/SingletonLock" "$dst/Chromium/SingletonSocket" "$dst/Chromium/SingletonCookie"
  profile_suite_cleanup "$dst"
  rm -f "$prefs"
  for p in "${(@f)$(profile_paths "$src")}"; do
    if defaults read "$(profile_suite "$p")" >/dev/null 2>&1; then
      if (umask 077; defaults export "$(profile_suite "$p")" "$prefs" 2>/dev/null); then
        for destination in "${(@f)$(profile_paths "$dst")}"; do
          defaults import "$(profile_suite "$destination")" "$prefs" >/dev/null 2>&1 || { rm -f "$prefs"; return 1; }
        done
        break
      fi
    fi
  done
  rm -f "$prefs"
  return 0
}

app_executable() {   # $1 = app bundle path
  local name="Dew"
  if [[ -f "$1/Contents/Info.plist" && -x /usr/libexec/PlistBuddy ]]; then
    name="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$1/Contents/Info.plist" 2>/dev/null || echo Dew)"
    [[ -n "$name" ]] || name="Dew"
  fi
  print -r -- "$1/Contents/MacOS/$name"
}

exe_sha() {   # $1 = app bundle path
  local x="$(app_executable "$1")"
  if [[ -f "$x" ]]; then shasum -a 256 "$x" | cut -c1-12; else print -r -- "?"; fi
}

mode_of() {   # $1 = app path, $2 = who (main|run|path), $3 = override
  local m="${3:-}"
  [[ -z "$m" && "$2" == main ]] && m="$(cat "$1.mode" 2>/dev/null)"
  [[ -z "$m" && "$2" == run ]] && m="${DEW_OPT_MODE:-}"
  [[ -z "$m" && -s "${1:h}/app-identity" ]] && m="$(sed -n 's/^OPT_MODE=//p' "${1:h}/app-identity" | tail -1)"
  print -r -- "${m:-unknown}"
}

take_main() {   # $1 = destination app path, $2 = baseline config (release|release-perf|debug)
  local dest="$1" cfg="$2"
  [[ -n "${DEW_BASELINE_DIR:-}" ]] || {
    echo "run-perf: --ab-a main requires DEW_BASELINE_DIR to point to a shared baseline directory (or pass an explicit app path to --ab-a)" >&2
    return 2
  }
  local bd="$DEW_BASELINE_DIR/$cfg" fd c
  [[ -d "$bd/current/Dew.app" && -s "$bd/current/commit" ]] || {
    echo "run-perf: no shared $cfg main build at $bd/current (build/refresh the baseline or pass an explicit app path to --ab-a)" >&2
    return 2
  }
  : >> "$bd/.lock"
  zsystem flock -r -t 900 -f fd "$bd/.lock" || {
    echo "run-perf: shared $cfg main build lock didn't come in 15 min ($bd/.lock)" >&2
    return 2
  }
  rm -rf "$dest"
  if ! cp -cRp "$bd/current/Dew.app" "$dest" 2>/dev/null; then
    rm -rf "$dest"
    if ! cp -Rp "$bd/current/Dew.app" "$dest"; then
      zsystem flock -u "$fd"
      echo "run-perf: couldn't copy the shared $cfg main build from $bd/current/Dew.app" >&2
      return 2
    fi
  fi
  c="$(<"$bd/current/commit")" || {
    zsystem flock -u "$fd"
    echo "run-perf: couldn't read $bd/current/commit" >&2
    return 2
  }
  if [[ -s "$bd/current/mode" ]]; then
    cp "$bd/current/mode" "$dest.mode"
  elif [[ "$cfg" == release* ]]; then
    print -r -- wmo > "$dest.mode"
  fi
  zsystem flock -u "$fd"
  print -r -- "$c"
}

require_val() { (( $1 >= 2 )) || die "$2 requires a value"; }

RUNS=""; BUILD=1; CONFIG=ReleaseE2E; MOCK=0; TIMEOUT=""; ONLY=""; PHASE=""; REALWORLD=0; CHURN=""; REAL_PROFILE=""; SCALE_ONLY=0; FUNCTIONAL=0
CUSTOM_STEPS=""; APP_ARGS=""; COPY_SQL=""; APP_OVERRIDE=""
AB_A_CLI=""; AB_B_CLI=""; AB_NAMES_CLI=""; AB_ORDER_CLI=""; AB_MAIN_CFG_CLI=""; AB_MIXED_OK_CLI=0; AB_FLAGS_SEEN=0
while (( $# )); do
  case "$1" in
    --runs) require_val $# "$1"; RUNS="$2"; shift ;;
    --no-build) BUILD=0 ;;
    --app) require_val $# "$1"; APP_OVERRIDE="${2:A}"; BUILD=0; shift ;;
    --debug) CONFIG=Debug ;;
    --mock) MOCK=1 ;;
    --timeout) require_val $# "$1"; TIMEOUT="$2"; shift ;;
    --only) require_val $# "$1"; ONLY="$2"; shift ;;
    --ab-a) require_val $# "$1"; AB_A_CLI="$2"; AB_FLAGS_SEEN=1; shift ;;
    --ab-b) require_val $# "$1"; AB_B_CLI="$2"; AB_FLAGS_SEEN=1; shift ;;
    --ab-names) require_val $# "$1"; AB_NAMES_CLI="$2"; AB_FLAGS_SEEN=1; shift ;;
    --ab-order) require_val $# "$1"; AB_ORDER_CLI="$2"; AB_FLAGS_SEEN=1; shift ;;
    --ab-main-cfg) require_val $# "$1"; AB_MAIN_CFG_CLI="$2"; AB_FLAGS_SEEN=1; shift ;;
    --ab-mixed-ok) AB_MIXED_OK_CLI=1; AB_FLAGS_SEEN=1 ;;
    --inner) PHASE=inner ;;
    --inner-one) PHASE=inner-one; ONE_SPEC="$2"; ONE_OUT="$3"; ONE_PROFILE="$4"; ONE_RESET="$5"; shift 4 ;;
    --realworld) REALWORLD=1 ;;
    --churn-seconds) require_val $# "$1"; CHURN="$2"; shift ;;
    --profile) require_val $# "$1"; REAL_PROFILE="${2:A}"; shift ;;
    --scale-only) SCALE_ONLY=1 ;;
    --functional) FUNCTIONAL=1 ;;
    --steps) require_val $# "$1"; CUSTOM_STEPS="$2"; shift ;;
    --app-args) require_val $# "$1"; APP_ARGS="$2"; shift ;;
    --copy-sql) require_val $# "$1"; COPY_SQL="$2"; shift ;;
    -h|--help) awk 'NR>1 { if (/^#/) { sub(/^# ?/, ""); print } else exit }' "$0"; exit 0 ;;
    *) echo "unknown argument $1" >&2; exit 2 ;;
  esac
  shift
done

DERIVED="$ROOT/build/DerivedData"
LOCK="$GUI_LOCK_DIR/.gui.lock"  # held by with-gui-lock.sh (scripts/gui-lock-dir.sh)

# ---------------------------------------------------------------------------------------------------------------
# Inner phase: runs while holding the GUI lock (all launches back to back, nothing else of ours on screen).
# Env (single): PERF_WORK PERF_FX_URL PERF_RUNS PERF_MOCK PERF_TIMEOUT PERF_ONLY PERF_APP PERF_BASELINE_SWAP
# Env (A/B):    PERF_AB=1 PERF_AB_NAME_A PERF_AB_NAME_B PERF_AB_APP_A PERF_AB_APP_B PERF_AB_ORDER
# ---------------------------------------------------------------------------------------------------------------
ACTIVE_PID=""; ACTIVE_GUARD_PID=""; ACTIVE_OUTPUT=""; ACTIVE_APP=""
ACTIVE_RUN_PROFILE=""
typeset -a TEMPLATE_PROFILES
TEMPLATE_PROFILES=()

cleanup_perf_launch() {
  [[ -n "$ACTIVE_GUARD_PID" ]] && { kill "$ACTIVE_GUARD_PID" 2>/dev/null; wait "$ACTIVE_GUARD_PID" 2>/dev/null; }
  if [[ -n "$ACTIVE_PID" ]]; then
    local executable="$(ps -p "$ACTIVE_PID" -o comm= 2>/dev/null)"
    # A stale PID must not terminate an unrelated process. Only this dedicated bundle is ours.
    if [[ -n "$ACTIVE_APP" && "$executable" == "$ACTIVE_APP/Contents/MacOS/"* ]]; then
      [[ -n "$ACTIVE_OUTPUT" ]] && echo interrupted > "$ACTIVE_OUTPUT/killed"
      kill -TERM "$ACTIVE_PID" 2>/dev/null
      for i in {1..30}; do kill -0 "$ACTIVE_PID" 2>/dev/null || break; sleep 0.1; done
      executable="$(ps -p "$ACTIVE_PID" -o comm= 2>/dev/null)"
      [[ "$executable" == "$ACTIVE_APP/Contents/MacOS/"* ]] && kill -KILL "$ACTIVE_PID" 2>/dev/null
    fi
  fi
  ACTIVE_PID=""; ACTIVE_GUARD_PID=""; ACTIVE_OUTPUT=""; ACTIVE_APP=""
  if [[ -n "$ACTIVE_RUN_PROFILE" ]]; then
    profile_suite_cleanup "$ACTIVE_RUN_PROFILE"
    rm -rf "$ACTIVE_RUN_PROFILE"
    ACTIVE_RUN_PROFILE=""
  fi
  local tp
  for tp in "${TEMPLATE_PROFILES[@]}"; do
    [[ -n "$tp" ]] || continue
    profile_suite_cleanup "$tp"
    rm -rf "$tp"
  done
  TEMPLATE_PROFILES=()
}

PERF_RESOURCE_GUARD="${PERF_RESOURCE_GUARD:-$ROOT/Tests/E2E/tools/perf-resource-guard.py}"
export PERF_RESOURCE_GUARD

launch_once() {   # $1 app, $2 spec, $3 out dir, $4 profile, $5 reset(0/1)
  local app="$1" spec="$2" out="$3" profile="$4" reset="$5"
  mkdir -p "$out"
  ACTIVE_APP="$app"
  ACTIVE_OUTPUT="$out"
  python3 "$PERF_RESOURCE_GUARD" --preflight --output "$out" --baseline-swap "$PERF_BASELINE_SWAP" || { log "resource preflight blocked $spec"; ACTIVE_APP=""; ACTIVE_OUTPUT=""; return 4; }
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
  open -n "${BG_OPEN[@]}" "$app" --args "${args[@]}" "${BG_ARGS[@]}" || { ACTIVE_APP=""; ACTIVE_OUTPUT=""; return 4; }
  local pid=""
  for i in {1..600}; do [[ -s "$out/pid" ]] && { pid="$(<"$out/pid")"; break; }; sleep 0.1; done
  [[ -n "$pid" ]] || { log "no pid for $spec"; ACTIVE_APP=""; ACTIVE_OUTPUT=""; return 4; }
  ACTIVE_PID="$pid"
  python3 "$PERF_RESOURCE_GUARD" --pid "$pid" --output "$out" --deadline "$PERF_TIMEOUT" --baseline-swap "$PERF_BASELINE_SWAP" &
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
  ACTIVE_PID=""; ACTIVE_GUARD_PID=""; ACTIVE_OUTPUT=""; ACTIVE_APP=""
  sleep 1
  local unclean=0
  rg -q 'skipping CefShutdown' "$profile/Chromium/dew-engine.log" 2>/dev/null && echo skipped > "$out/shutdown-skipped"
  if [[ -f "$out/killed" || -f "$out/shutdown-forced" || -f "$out/shutdown-skipped" ]]; then
    log "unclean shutdown: $spec"
    unclean=1
  fi
  python3 "$ROOT/Tests/E2E/tools/check-process-drain.py" "$app" "$out/process-drain.json" || unclean=1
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
  launch_once "$PERF_APP" "$ONE_SPEC" "$ONE_OUT" "$ONE_PROFILE" "$ONE_RESET"
  exit $?
fi

if [[ "$PHASE" == inner ]]; then
  trap 'cleanup_perf_launch' EXIT
  trap 'exit 130' INT TERM HUP
  require_idle_build || exit 4
  echo 0 > "$PERF_WORK/paused-count"
  rc=0
  spec="perf"; [[ -n "$PERF_ONLY" ]] && spec="perf/$PERF_ONLY"
  if (( ${PERF_AB:-0} )); then
    typeset -A ARM_APP ARM_TEMPLATE
    ARM_APP[$PERF_AB_NAME_A]="$PERF_AB_APP_A"
    ARM_APP[$PERF_AB_NAME_B]="$PERF_AB_APP_B"
    typeset -a ORDER
    if [[ "$PERF_AB_ORDER" == ba ]]; then
      ORDER=("$PERF_AB_NAME_B" "$PERF_AB_NAME_A")
    else
      ORDER=("$PERF_AB_NAME_A" "$PERF_AB_NAME_B")
    fi
    for arm in "${ORDER[@]}"; do
      template="/tmp/dew-bench-template-$$-$arm"
      ARM_TEMPLATE[$arm]="$template"
      TEMPLATE_PROFILES+=("$template")
      profile_suite_cleanup "$template"
      rm -rf "$template"
      log "seed [$arm]: preparing template profile (shared across $PERF_RUNS round(s))"
      seed_t0=$EPOCHREALTIME
      if ! launch_once "${ARM_APP[$arm]}" perf-seed "$PERF_WORK/$arm-seed" "$template" 1; then
        log "seed [$arm] failed — aborting measurements"
        exit 4
      fi
      log "seed [$arm]: ready in $(printf %.1f $(( EPOCHREALTIME - seed_t0 ))) s"
    done
    for r in $(seq 1 "$PERF_RUNS"); do
      for arm in "${ORDER[@]}"; do
        profile="/tmp/dew-bench-profile-$$-$arm-$r"
        ACTIVE_RUN_PROFILE="$profile"
        if ! clone_profile "${ARM_TEMPLATE[$arm]}" "$profile"; then
          log "$arm-$r: failed to clone template profile"
          rc=4
          break 2
        fi
        log "$arm-$r (round $r/$PERF_RUNS): measure (cold launch of cloned seeded profile)"
        launch_once "${ARM_APP[$arm]}" "$spec" "$PERF_WORK/$arm-run$r" "$profile" 0; prc=$?
        (( prc > rc )) && rc=$prc
        profile_suite_cleanup "$profile"
        rm -rf "$profile"
        ACTIVE_RUN_PROFILE=""
        (( prc >= 4 )) && break 2
      done
    done
  else
    template="/tmp/dew-bench-template-$$"
    TEMPLATE_PROFILES+=("$template")
    profile_suite_cleanup "$template"
    rm -rf "$template"
    log "seed: preparing template profile (shared across $PERF_RUNS run(s))"
    seed_t0=$EPOCHREALTIME
    if ! launch_once "$PERF_APP" perf-seed "$PERF_WORK/seed" "$template" 1; then
      log "seed failed — aborting measurements"
      exit 4
    fi
    log "seed: ready in $(printf %.1f $(( EPOCHREALTIME - seed_t0 ))) s"
    for r in $(seq 1 "$PERF_RUNS"); do
      profile="/tmp/dew-bench-profile-$$-$r"
      ACTIVE_RUN_PROFILE="$profile"
      if ! clone_profile "$template" "$profile"; then
        log "run $r/$PERF_RUNS: failed to clone template profile"
        rc=4
        break
      fi
      log "run $r/$PERF_RUNS: measure (cold launch of cloned seeded profile)"
      launch_once "$PERF_APP" "$spec" "$PERF_WORK/run$r" "$profile" 0; prc=$?
      (( prc > rc )) && rc=$prc
      profile_suite_cleanup "$profile"
      rm -rf "$profile"
      ACTIVE_RUN_PROFILE=""
      (( prc >= 4 )) && break
    done
  fi
  exit $rc
fi

# ---------------------------------------------------------------------------------------------------------------
# Outer phase: validate options, prepare app(s) and fixtures, run inner phase under GUI lock, aggregate reports.
# ---------------------------------------------------------------------------------------------------------------
AB_A_VAL="${AB_A_CLI:-${AB_A:-}}"
AB_MODE=0
if [[ -n "$AB_A_VAL" ]]; then
  AB_MODE=1
elif (( AB_FLAGS_SEEN )); then
  die "--ab-b / --ab-names / --ab-order / --ab-main-cfg / --ab-mixed-ok require --ab-a or AB_A"
fi
if (( FUNCTIONAL && ! REALWORLD )); then
  die "--functional requires --realworld"
fi
if (( AB_MODE && REALWORLD )); then
  die "A/B mode does not support --realworld"
fi
if [[ -n "$REAL_PROFILE" ]]; then
  (( REALWORLD )) || die "--profile needs --realworld"
  [[ -f "$(db_in "$REAL_PROFILE")" ]] || die "--profile: no Dew.sqlite in the given directory"
fi
(( AB_MODE )) && [[ -z "$RUNS" && -n "${AB_RUNS:-}" ]] && RUNS="$AB_RUNS"
(( REALWORLD )) && { : ${RUNS:=1}; : ${TIMEOUT:=2400}; }
: ${RUNS:=3}; : ${TIMEOUT:=1200}
[[ "$RUNS" == <1-> ]] || die "--runs must be a positive integer"
[[ "$TIMEOUT" == <1-> ]] || die "--timeout must be a positive integer"

AB_NAME_A=""; AB_NAME_B=""; AB_ORDER_VAL="ab"; AB_MAIN_CFG_VAL=""; AB_MIXED_OK_VAL=0
AB_B_EXPLICIT=""; APP_A=""; APP_B=""; AB_COMMIT_A=""; AB_MODE_A="unknown"; AB_MODE_B="unknown"; AB_SHA_A=""; AB_SHA_B=""
WHO_B="path"
if (( AB_MODE )); then
  AB_NAMES_VAL="${AB_NAMES_CLI:-${AB_NAMES:-}}"
  if [[ -n "$AB_NAMES_VAL" ]]; then
    AB_NAMES_ARR=(${=AB_NAMES_VAL})
  elif [[ "$AB_A_VAL" == main ]]; then
    AB_NAMES_ARR=(main pr)
  else
    AB_NAMES_ARR=(a b)
  fi
  (( ${#AB_NAMES_ARR} == 2 )) && [[ "${AB_NAMES_ARR[1]}" != "${AB_NAMES_ARR[2]}" ]] || die "--ab-names / AB_NAMES must be two distinct names"
  for nm in "${AB_NAMES_ARR[@]}"; do
    [[ "$nm" =~ '^[A-Za-z0-9._-]+$' && "$nm" != "." && "$nm" != ".." ]] || die "invalid arm name: $nm"
  done
  AB_NAME_A="${AB_NAMES_ARR[1]}"; AB_NAME_B="${AB_NAMES_ARR[2]}"

  AB_ORDER_VAL="${AB_ORDER_CLI:-${AB_ORDER:-ab}}"
  [[ "$AB_ORDER_VAL" == ab || "$AB_ORDER_VAL" == ba ]] || die "--ab-order / AB_ORDER must be ab or ba"

  AB_MAIN_CFG_VAL="${AB_MAIN_CFG_CLI:-${AB_MAIN_CFG:-}}"
  if [[ -z "$AB_MAIN_CFG_VAL" ]]; then
    if [[ "$CONFIG" == Debug ]]; then AB_MAIN_CFG_VAL=debug
    elif [[ "${DEW_OPT_MODE:-}" == perf ]]; then AB_MAIN_CFG_VAL=release-perf
    else AB_MAIN_CFG_VAL=release; fi
  fi
  [[ "$AB_MAIN_CFG_VAL" == (release|release-perf|debug) ]] || die "--ab-main-cfg / AB_MAIN_CFG must be release, release-perf, or debug"

  (( AB_MIXED_OK_CLI )) && AB_MIXED_OK_VAL=1
  [[ -n "${AB_MIXED_OK:-}" && "${AB_MIXED_OK:-0}" != 0 ]] && AB_MIXED_OK_VAL=1

  AB_B_EXPLICIT="${AB_B_CLI:-${AB_B:-}}"
  AB_B_VAL="${AB_B_EXPLICIT:-${APP_OVERRIDE:-${DEW_APP:-${APP:-}}}}"
  if [[ -n "$AB_B_VAL" ]]; then
    BUILD=0
    APP_B="${AB_B_VAL:A}"
  else
    APP_B="$DERIVED/Build/Products/$CONFIG/Dew.app"
  fi
  if [[ "$AB_A_VAL" == main ]]; then
    [[ -n "${DEW_BASELINE_DIR:-}" ]] || die "--ab-a main requires DEW_BASELINE_DIR to point to a shared baseline directory (or pass an explicit app path to --ab-a)"
    [[ -d "$DEW_BASELINE_DIR/$AB_MAIN_CFG_VAL/current/Dew.app" && -s "$DEW_BASELINE_DIR/$AB_MAIN_CFG_VAL/current/commit" ]] || \
      die "no shared $AB_MAIN_CFG_VAL main build at $DEW_BASELINE_DIR/$AB_MAIN_CFG_VAL/current (build/refresh the baseline or pass an explicit app path to --ab-a)"
  else
    APP_A="${AB_A_VAL:A}"
    [[ -x "$(app_executable "$APP_A")" ]] || die "app A not found: $APP_A"
  fi
fi

APP="$DERIVED/Build/Products/$CONFIG/Dew.app"
[[ -n "${APP_OVERRIDE:-}" ]] && APP="$APP_OVERRIDE"

TS="$(date +%Y%m%d-%H%M%S)"
WORK="$(mktemp -d /tmp/dew-bench-$TS-XXXX)"
OUT_ROOT="${PERF_OUT_DIR:-$ROOT/artifacts/perf}"
mkdir -p "$OUT_ROOT"
FX_PID=""
KEEP_WORK=0
cleanup() {
  [[ -n "$FX_PID" ]] && kill "$FX_PID" 2>/dev/null
  if [[ -n "${WORK:-}" && -d "${WORK:-}" ]]; then
    rm -rf "$WORK/.apps"
    (( KEEP_WORK )) || rm -rf "$WORK"
  fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

if (( BUILD )); then
  log "building $CONFIG…"
  { xcodegen generate --quiet && xcodebuild -project Dew.xcodeproj -scheme Dew -configuration "$CONFIG" \
      -derivedDataPath "$DERIVED" build -quiet; } > "$WORK/build.log" 2>&1
  if (( $? )); then KEEP_WORK=1; log "BUILD FAILED ($WORK/build.log)"; grep -E "error:" "$WORK/build.log" | head -20; exit 2; fi
fi

if (( AB_MODE )); then
  [[ -x "$(app_executable "$APP_B")" ]] || die "app B not found: $APP_B"
  if [[ "$AB_A_VAL" == main ]]; then
    mkdir -p "$WORK/.apps"
    APP_A="$WORK/.apps/main.app"
    AB_COMMIT_A="$(take_main "$APP_A" "$AB_MAIN_CFG_VAL")" || exit 2
    [[ -x "$(app_executable "$APP_A")" ]] || die "cloned main app has no executable: $APP_A"
  fi
  WHO_A="$( [[ "$AB_A_VAL" == main ]] && print -r -- main || print -r -- path )"
  if [[ -z "$AB_B_EXPLICIT" && -n "${DEW_APP:-}" && "${APP_B:A}" == "${DEW_APP:A}" ]]; then
    WHO_B="run"
  fi
  AB_MODE_A="$(mode_of "$APP_A" "$WHO_A" "${AB_A_MODE:-}")"
  AB_MODE_B="$(mode_of "$APP_B" "$WHO_B" "${AB_B_MODE:-}")"
  if [[ "$AB_MODE_A" != unknown && "$AB_MODE_B" != unknown && "$AB_MODE_A" != "$AB_MODE_B" ]]; then
    if (( AB_MIXED_OK_VAL )); then
      log "WARNING: $AB_NAME_A is built $AB_MODE_A and $AB_NAME_B is built $AB_MODE_B — comparing anyway (--ab-mixed-ok / AB_MIXED_OK)"
    else
      die "$AB_NAME_A is built $AB_MODE_A and $AB_NAME_B is built $AB_MODE_B: A/B compares apps built in the same compile mode, so nothing was run (pass --ab-mixed-ok or AB_MIXED_OK=1 to override)"
    fi
  fi
  AB_SHA_A="$(exe_sha "$APP_A")"
  AB_SHA_B="$(exe_sha "$APP_B")"
  python3 "$ROOT/Tests/E2E/tools/build-manifest.py" "$APP_A" "$ROOT" "$WORK/build-identity-$AB_NAME_A.json" || exit 2
  python3 "$ROOT/Tests/E2E/tools/build-manifest.py" "$APP_B" "$ROOT" "$WORK/build-identity-$AB_NAME_B.json" || exit 2
  if [[ "$AB_ORDER_VAL" == ab ]]; then
    ORDER_DESC="$AB_NAME_A $AB_NAME_B"
  else
    ORDER_DESC="$AB_NAME_B $AB_NAME_A"
  fi
  {
    print -r -- "A $AB_NAME_A: $APP_A${AB_COMMIT_A:+ (shared $AB_MAIN_CFG_VAL main build: $AB_COMMIT_A)}"
    print -r -- "B $AB_NAME_B: $APP_B$( [[ "$WHO_B" == run ]] && print -r -- " (run's own app)" )"
    print -r -- "$AB_NAME_A executable: $AB_SHA_A"
    print -r -- "$AB_NAME_B executable: $AB_SHA_B"
    print -r -- "$AB_NAME_A compile mode: $AB_MODE_A"
    print -r -- "$AB_NAME_B compile mode: $AB_MODE_B"
    print -r -- "order: $ORDER_DESC, $RUNS round(s); spec perf${ONLY:+/$ONLY}"
  } > "$WORK/apps.txt"
  cat "$WORK/apps.txt"
else
  [[ -x "$(app_executable "$APP")" ]] || { log "app not found: $APP"; exit 2; }
  python3 "$ROOT/Tests/E2E/tools/build-manifest.py" "$APP" "$ROOT" "$WORK/build-identity.json" || exit 2
fi

python3 "$PERF_RESOURCE_GUARD" --preflight --output "$WORK" || { log "batch resource preflight blocked"; exit 4; }
export PERF_BASELINE_SWAP="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["swap_used_bytes"])' "$WORK/resource-preflight.json")"

node "$ROOT/scripts/fixture-server.mjs" --port-file "$WORK/fixtures.json" --quiet --parent-pid $$ >/dev/null &
FX_PID=$!
for i in {1..100}; do [[ -s "$WORK/fixtures.json" ]] && break; sleep 0.1; done
FX_URL="$(node -e 'console.log(JSON.parse(require("fs").readFileSync(process.argv[1])).url)' "$WORK/fixtures.json")"

# Environment facts recorded with the results (real-profile mode: executable paths only, no arguments).
OTHER_APPS="$(ps -axo pid=,comm= | grep -E 'Dew[^/]*\.app/Contents/MacOS/' | grep -v "$ROOT/build" | grep -v 'Helper' | sed 's/^ *//' | cut -c1-160)"
[[ -n "$OTHER_APPS" ]] && log "WARNING: other Dew apps running (numbers may be noisy):"$'\n'"$OTHER_APPS"
LOAD="$(sysctl -n vm.loadavg)"

export PERF_WORK="$WORK" PERF_FX_URL="$FX_URL" PERF_RUNS="$RUNS" PERF_MOCK="$MOCK" PERF_TIMEOUT="$TIMEOUT" PERF_ONLY="$ONLY" PERF_APP="$APP"
export PERF_AB="$AB_MODE" PERF_AB_NAME_A="$AB_NAME_A" PERF_AB_NAME_B="$AB_NAME_B" PERF_AB_APP_A="$APP_A" PERF_AB_APP_B="$APP_B" PERF_AB_ORDER="$AB_ORDER_VAL"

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
    trap 'real_cleanup_all; exit 130' INT
    trap 'real_cleanup_all; exit 143' TERM HUP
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
  OUT="$OUT_ROOT/$KIND-$TS"
  REAL_NOTE="${RW_REAL_DATA_NOTE:-not used}"
  [[ -n "$REAL_PROFILE" ]] && REAL_NOTE="complete closed real profile copied per run, including Chromium cookies, extensions, site data and preferences (deleted afterwards); counts, sizes and timings only"
  if [[ -n "$CUSTOM_STEPS" ]]; then
    mkdir -p "$OUT.runs" && rsync -a --exclude '*.png' --exclude '.apps' "$WORK/" "$OUT.runs/" 2>/dev/null
    log "custom steps: no report; run directories in $OUT.runs (launch rc $RC)"
    exit $RC
  fi
  node "$ROOT/Tests/E2E/tools/realworld-report.mjs" --work "$WORK" --out "$OUT" --runs "$RUNS" --config "$CONFIG" --load "$LOAD" \
    --paused "$PAUSED_COUNT" --other-apps "$OTHER_APPS" --git "$(git -C "$ROOT" rev-parse --short HEAD)" \
    --profile-data "$REAL_NOTE" \
    --phases "${(j:,:)PHASES}" ${REAL_PROFILE:+--real-profile} $( (( FUNCTIONAL )) && echo --functional )
  ARC=$?
  mkdir -p "$OUT.runs" && rsync -a --exclude '*.png' --exclude '.apps' "$WORK/" "$OUT.runs/" 2>/dev/null
  log "results: $OUT.json / $OUT.md (launch rc $RC, report rc $ARC)"
  (( RC != 0 )) && exit $RC
  exit $ARC
fi

if (( AB_MODE )); then
  log "measuring A/B: $AB_NAME_A vs $AB_NAME_B, $RUNS round(s), order $AB_ORDER_VAL, $CONFIG, $( (( MOCK )) && echo mock || echo default) engine, fixtures $FX_URL, load $LOAD"
  "$ROOT/scripts/with-gui-lock.sh" "$0" --inner; RC=$?
  rm -rf "$WORK/.apps"
  PAUSED_COUNT="$(cat "$WORK/paused-count" 2>/dev/null || echo 0)"

  OUT="$OUT_ROOT/ab-$TS"
  rm -f "$OUT_ROOT/summary.json" "$OUT_ROOT/summary.md"
  node "$ROOT/Tests/E2E/tools/perf-ab-aggregate.mjs" --work "$WORK" --out "$OUT" \
    --name-a "$AB_NAME_A" --name-b "$AB_NAME_B" --order "$AB_ORDER_VAL" --runs "$RUNS" \
    --config "$CONFIG" --load "$LOAD" --paused "$PAUSED_COUNT" --other-apps "$OTHER_APPS" \
    --git "$(git -C "$ROOT" rev-parse --short HEAD)" \
    --app-a "$APP_A" --app-b "$APP_B" --sha-a "$AB_SHA_A" --sha-b "$AB_SHA_B" \
    --mode-a "$AB_MODE_A" --mode-b "$AB_MODE_B" --commit-a "$AB_COMMIT_A" --only "$ONLY"
  ARC=$?
  mkdir -p "$OUT.runs" && rsync -a --exclude '*.png' --exclude '.apps' "$WORK/" "$OUT.runs/" 2>/dev/null
  [[ -f "$OUT.json" ]] && cp "$OUT.json" "$OUT_ROOT/summary.json"
  [[ -f "$OUT.md" ]] && cp "$OUT.md" "$OUT_ROOT/summary.md"
  [[ -f "$WORK/apps.txt" ]] && cp "$WORK/apps.txt" "$OUT_ROOT/apps.txt"
  log "results: $OUT.json / $OUT.md (summary: $OUT_ROOT/summary.md, launch rc $RC, aggregate rc $ARC)"
  (( RC != 0 )) && exit $RC
  exit $ARC
fi

log "measuring: $RUNS run(s), $CONFIG, $( (( MOCK )) && echo mock || echo default) engine, fixtures $FX_URL, load $LOAD"
"$ROOT/scripts/with-gui-lock.sh" "$0" --inner; RC=$?
PAUSED_COUNT="$(cat "$WORK/paused-count" 2>/dev/null || echo 0)"

# ---- aggregate ----
OUT="$OUT_ROOT/$TS"
node "$ROOT/Tests/E2E/tools/perf-aggregate.mjs" --work "$WORK" --out "$OUT" --runs "$RUNS" --config "$CONFIG" --load "$LOAD" \
  --paused "$PAUSED_COUNT" --other-apps "$OTHER_APPS" --git "$(git -C "$ROOT" rev-parse --short HEAD)"
ARC=$?
mkdir -p "$OUT.runs" && rsync -a --exclude '*.png' --exclude '.apps' "$WORK/" "$OUT.runs/" 2>/dev/null
cp "$OUT.json" "$OUT_ROOT/latest.json" 2>/dev/null; cp "$OUT.md" "$OUT_ROOT/latest.md" 2>/dev/null
log "results: $OUT.json / $OUT.md (launch rc $RC, aggregate rc $ARC)"
(( RC != 0 )) && exit $RC
exit $ARC
