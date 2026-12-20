#!/bin/zsh
# Dew parallel sharded E2E runner: builds once, launches N isolated background shards concurrently via scripts/run-e2e.sh
# (each with its own scratch dir, throwaway profile, and fixture server port, respecting scripts/with-gui-lock.sh and
# the caller's DEW_GUI_SLOTS limit), optionally runs .foreground tests serially in 1 pass, and merges all results into
# one report.
#
# Usage: scripts/run-e2e-sharded.sh [SPEC] [options]
#   SPEC                   single-launch E2E spec (e.g. ui, dew-agent, "ui/sidebar*", "ui,cmd")
#                          Multi-phase specs (relaunch, all, "A;;B", ...), exclusive/timing suites (stress, perf,
#                          uiperf, lag, intro), and suite-name globs (ui*, *) are refused (exit 2): run them serially
#                          with scripts/run-e2e.sh.
# Options:
#   --shards N             number of deterministic shards (default: 4; DEW_E2E_SHARDS)
#   --concurrency M        max shard processes started at once (default: min(N, ${DEW_GUI_SLOTS:-2});
#                          DEW_E2E_SHARD_CONCURRENCY). Active GUI launches stay capped by scripts/with-gui-lock.sh's
#                          DEW_GUI_SLOTS (default 2); raise DEW_GUI_SLOTS in the environment to admit more at once.
#   --shard-timings PATH   optional JSON timings file (flat {"suite/name": ms} or prior results.json) for LPT balancing
#   --output-dir DIR       combined artifact output directory (default: artifacts/e2e/sharded-<timestamp>)
#   --foreground-tests only|skip
#                          skip: run only background tests across N shards (DEW_E2E_BACKGROUND=1)
#                          only: run only .foreground tests serially in 1 foreground pass
#                          omitted:
#                            - if DEW_E2E_BACKGROUND=1: run N background shards (never brings Dew to front; any
#                              .foreground tests report ENV, matching run-e2e.sh)
#                            - otherwise: auto-split into N parallel background shards (--foreground-tests skip) + 1
#                              serial foreground pass (--foreground-tests only), merged into one report
#   --no-build | --app APP | --release | --mock | --no-capture | --screen-capture | --timeout SEC | --extra ARGS |
#   --keep-profile | --open | --screenshots-appear-active | --shots | --strict-foreground
#                          forwarded to each scripts/run-e2e.sh shard (building once up front when needed)
#   --runner PATH          override path to scripts/run-e2e.sh (default: scripts/run-e2e.sh; DEW_E2E_RUNNER)
#
# Exit: 0 pass · 1 test failure/crash/duplicate · 2 usage/build error · 3 only ENV-BLOCKED · 4 crash/timeout/incomplete · 75 GUI lock/paused
set -u
setopt no_nomatch
zmodload zsh/datetime zsh/mathfunc

ROOT="${0:A:h:h}"
cd "$ROOT"

log() { print -r -- "[run-e2e-sharded $(date +%H:%M:%S)] $*" }

SPEC=""
SHARDS="${DEW_E2E_SHARDS:-4}"
CONCURRENCY="${DEW_E2E_SHARD_CONCURRENCY:-}"
SHARD_TIMINGS="${DEW_E2E_SHARD_TIMINGS:-}"
BUILD=1
CONFIG=Debug
APP_OVERRIDE="${DEW_E2E_APP:-}"
FG_TESTS="${DEW_E2E_FOREGROUND_TESTS:-}"
OUT_DIR=""
OPEN=0
RUNNER="${DEW_E2E_RUNNER:-$ROOT/scripts/run-e2e.sh}"
typeset -a FORWARD_ARGS=()

while (( $# )); do
  case "$1" in
    --shards) SHARDS="${2:-}"; (( $# >= 2 )) && shift ;;
    --concurrency) CONCURRENCY="${2:-}"; (( $# >= 2 )) && shift ;;
    --shard-timings) SHARD_TIMINGS="${2:-}"; (( $# >= 2 )) && shift ;;
    --output-dir) OUT_DIR="${2:-}"; (( $# >= 2 )) && shift ;;
    --runner) RUNNER="${2:-}"; (( $# >= 2 )) && shift ;;
    --no-build) BUILD=0 ;;
    --app) APP_OVERRIDE="${2:-}"; BUILD=0; (( $# >= 2 )) && shift ;;
    --release) CONFIG=ReleaseE2E; FORWARD_ARGS+=(--release) ;;
    --mock|--no-capture|--screen-capture|--keep-profile|--screenshots-appear-active|--shots|--strict-foreground)
      FORWARD_ARGS+=("$1") ;;
    --timeout|--extra)
      [[ -n "${2:-}" ]] || { echo "$1 requires a value" >&2; exit 2; }
      FORWARD_ARGS+=("$1" "$2"); shift ;;
    --foreground-tests)
      FG_TESTS="${2:-}"; (( $# >= 2 )) && shift ;;
    --profile)
      echo "--profile cannot be used with sharded parallel runs (cloning a real profile concurrently is unsupported); use scripts/run-e2e.sh" >&2
      exit 2 ;;
    --open) OPEN=1 ;;
    -h|--help) sed -n '2,28p' "$0"; exit 0 ;;
    --*) echo "unknown option $1" >&2; exit 2 ;;
    *) SPEC="$1" ;;
  esac
  shift
done

[[ -n "$SPEC" ]] || { echo "missing SPEC (e.g. ui, dew-agent, \"ui/sidebar*\"); multi-phase 'all' is not shardable" >&2; exit 2; }
[[ -n "${DEW_E2E_PROFILE_DIR:-}" ]] && { echo "DEW_E2E_PROFILE_DIR cannot be shared across concurrent shards; use scripts/run-e2e.sh" >&2; exit 2; }
[[ -n "${DEW_E2E_HIDDEN_DISPLAY:-}" ]] && { echo "DEW_E2E_HIDDEN_DISPLAY uses an exclusive per-display GUI lock and cannot be sharded; use scripts/run-e2e.sh" >&2; exit 2; }
[[ -n "${DEW_E2E_DISPLAY_EVIDENCE_DIR:-}" ]] && { echo "DEW_E2E_DISPLAY_EVIDENCE_DIR cannot be shared across sharded launches; use scripts/run-e2e.sh" >&2; exit 2; }
[[ "$SHARDS" =~ '^[1-9][0-9]*$' ]] || { echo "--shards takes a positive integer, not '$SHARDS'" >&2; exit 2; }
GUI_SLOT_CAP="${DEW_GUI_SLOTS:-2}"
[[ "$GUI_SLOT_CAP" =~ '^[1-9][0-9]*$' ]] || GUI_SLOT_CAP=2
if [[ -z "$CONCURRENCY" ]]; then
  CONCURRENCY="$GUI_SLOT_CAP"
else
  [[ "$CONCURRENCY" =~ '^[1-9][0-9]*$' ]] || { echo "--concurrency takes a positive integer, not '$CONCURRENCY'" >&2; exit 2; }
fi
(( CONCURRENCY > SHARDS )) && CONCURRENCY="$SHARDS"

[[ "$FG_TESTS" == (|only|skip) ]] || { echo "--foreground-tests takes only or skip, not '$FG_TESTS'" >&2; exit 2; }
if [[ "${DEW_E2E_BACKGROUND:-0}" == 1 && "$FG_TESTS" == only ]]; then
  echo "--foreground-tests only cannot run with DEW_E2E_BACKGROUND=1" >&2
  exit 2
fi
if [[ "$FG_TESTS" == only ]]; then
  for arg in "${FORWARD_ARGS[@]}"; do
    if [[ "$arg" == "--screenshots-appear-active" || " $arg " == *" --e2e-screenshots-appear-active "* ]]; then
      echo "--screenshots-appear-active is for background captures, not --foreground-tests only" >&2
      exit 2
    fi
  done
fi
if [[ -n "$SHARD_TIMINGS" ]]; then
  [[ -r "$SHARD_TIMINGS" && -f "$SHARD_TIMINGS" ]] || { echo "--shard-timings: unreadable file '$SHARD_TIMINGS'" >&2; exit 2; }
  SHARD_TIMINGS="${SHARD_TIMINGS:A}"
fi
[[ -x "$RUNNER" ]] || { echo "runner not executable: $RUNNER" >&2; exit 2; }

# Refuse multi-phase specs (relaunch, all, "A;;B", etc.) before building or making scratch directories.
PHASES_OUT="$("$RUNNER" --list-phases "$SPEC" 2>&1)" || {
  print -u2 -- "$PHASES_OUT"
  exit 2
}
typeset -a PHASES_LINES=("${(@f)PHASES_OUT}")
PHASES_LINES=(${PHASES_LINES:#})
if (( ${#PHASES_LINES} != 1 )); then
  echo "--shards only partitions a spec that is one launch; '$SPEC' is ${#PHASES_LINES} launches (${(j:, :)PHASES_LINES}): run it with scripts/run-e2e.sh" >&2
  exit 2
fi

# Refuse exclusive / timing-sensitive suites and suite-name globs when running parallel background shards.
# E2ERegistry.select expands suite globs across explicit-only suites (e.g. ui* matches uiperf-*, * matches
# stress/perf/intro), so test-name globs (ui/sidebar*) are allowed while suite-name globs are refused.
if [[ "$FG_TESTS" != only ]] && (( SHARDS > 1 )); then
  for part in ${(s:,:)SPEC}; do
    part="${${part##[[:space:]]#}%%[[:space:]]#}"
    [[ -n "$part" ]] || continue
    suite_part="${part%%/*}"
    if [[ "$suite_part" == *[\*\?\[]* ]]; then
      echo "'$SPEC' uses a suite-name glob ('$suite_part'), which can pull in exclusive/timing suites; name suites explicitly (e.g. 'ui/sidebar*' or 'ui,cmd') or run serially with scripts/run-e2e.sh" >&2
      exit 2
    fi
    if [[ "$suite_part" == (all|intro) || "$suite_part" == *(stress|perf|uiperf|lag)* ]]; then
      echo "'$SPEC' includes exclusive/timing suite '$suite_part', which cannot run in parallel background shards; run it serially with scripts/run-e2e.sh" >&2
      exit 2
    fi
  done
fi

SCRATCH="${DEW_E2E_SCRATCH_ROOT:-/tmp}"
[[ "$SCRATCH" == /* && -d "$SCRATCH" && -w "$SCRATCH" && -x "$SCRATCH" ]] || {
  print -u2 -- "DEW_E2E_SCRATCH_ROOT: not an absolute path to a writable folder: $SCRATCH"
  exit 2
}
SCRATCH="${SCRATCH:a}"

TS="$(date +%Y%m%d-%H%M%S)"
mkdir -p "$ROOT/artifacts/e2e"
if [[ -n "$OUT_DIR" ]]; then
  DEST="${OUT_DIR:a}"
  mkdir -p "$DEST" || exit 2
else
  DEST="$ROOT/artifacts/e2e/sharded-$TS"
  for n in {2..100}; do
    mkdir "$DEST" 2>/dev/null && break
    DEST="$ROOT/artifacts/e2e/sharded-$TS-$n"
  done
fi
WORK="$(mktemp -d "$SCRATCH/dew-e2e-sharded-$TS-XXXX")" || exit 2

typeset -a CHILD_PIDS=()
cleanup() {
  local p
  for p in "${CHILD_PIDS[@]}"; do
    kill -TERM "$p" 2>/dev/null
  done
  rm -rf "$WORK"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

DERIVED="$ROOT/build/DerivedData"
APP="$DERIVED/Build/Products/$CONFIG/Dew.app"
[[ -n "$APP_OVERRIDE" ]] && APP="${APP_OVERRIDE:A}"

if (( BUILD )); then
  log "building $CONFIG once for all shards…"
  { xcodegen generate --quiet && xcodebuild -project Dew.xcodeproj -scheme Dew -configuration "$CONFIG" \
      -derivedDataPath "$DERIVED" build -quiet; } > "$WORK/build.log" 2>&1
  if (( $? )); then
    log "BUILD FAILED (see $DEST/build.log)"
    cp "$WORK/build.log" "$DEST/"
    grep -E "error:" "$WORK/build.log" | head -20
    exit 2
  fi
  cp "$WORK/build.log" "$DEST/"
fi
[[ -x "$APP/Contents/MacOS/Dew" ]] || { log "app not found: $APP"; exit 2; }

# Determine execution plan:
#   RUN_BG=1  -> run SHARDS concurrent background shards (with BG_FG_FLAG = skip or empty)
#   RUN_FG=1  -> run 1 serial foreground pass (--foreground-tests only)
RUN_BG=0; RUN_FG=0; BG_FG_FLAG=""
if [[ "$FG_TESTS" == only ]]; then
  RUN_FG=1
elif [[ "$FG_TESTS" == skip ]]; then
  RUN_BG=1; BG_FG_FLAG="skip"
elif [[ "${DEW_E2E_BACKGROUND:-0}" == 1 ]]; then
  RUN_BG=1; BG_FG_FLAG=""
else
  RUN_BG=1; BG_FG_FLAG="skip"; RUN_FG=1
fi

run_shard() {
  local idx="$1" scratch="$2" out="$3" child="" rc=4
  trap '[[ -n "$child" ]] && kill -TERM "$child" 2>/dev/null; exit 143' TERM INT
  DEW_E2E_BACKGROUND=1 \
  DEW_E2E_SCRATCH_ROOT="$scratch" \
  DEW_E2E_OUTPUT_DIR="$out" \
  "$RUNNER" "$SPEC" --app "$APP" "${BG_ARGS[@]}" --shard "$idx/$SHARDS" \
    > "$DEST/shard-$idx.log" 2>&1 &
  child=$!
  wait "$child"
  rc=$?
  print -r -- "$rc" > "$WORK/rc-shard-$idx.tmp" && mv -f "$WORK/rc-shard-$idx.tmp" "$WORK/rc-shard-$idx"
}

typeset -a MERGE_ENTRIES=()
START_REAL=$EPOCHREALTIME

if (( RUN_BG )); then
  typeset -a BG_ARGS=("${FORWARD_ARGS[@]}")
  [[ -n "$BG_FG_FLAG" ]] && BG_ARGS+=(--foreground-tests "$BG_FG_FLAG")
  [[ -n "$SHARD_TIMINGS" ]] && BG_ARGS+=(--shard-timings "$SHARD_TIMINGS")

  log "launching $SHARDS background shard(s) (concurrency=$CONCURRENCY, gui_slots=${DEW_GUI_SLOTS:-2 (default)}) for '$SPEC'${BG_FG_FLAG:+ (--foreground-tests $BG_FG_FLAG)}"
  typeset -a ACTIVE_SHARDS=()
  for (( i = 1; i <= SHARDS; i++ )); do
    while (( ${#ACTIVE_SHARDS} >= CONCURRENCY )); do
      typeset -a STILL=()
      for entry in "${ACTIVE_SHARDS[@]}"; do
        sidx="${entry%:*}"; spid="${entry#*:}"
        if [[ ! -f "$WORK/rc-shard-$sidx" ]] && kill -0 "$spid" 2>/dev/null; then
          STILL+=("$entry")
        fi
      done
      ACTIVE_SHARDS=("${STILL[@]}")
      (( ${#ACTIVE_SHARDS} >= CONCURRENCY )) && sleep 0.1
    done

    shard_scratch="$WORK/scratch-shard-$i"
    shard_out="$DEST/shard-$i"
    mkdir -p "$shard_scratch" "$shard_out"
    run_shard "$i" "$shard_scratch" "$shard_out" &
    spid=$!
    ACTIVE_SHARDS+=("$i:$spid")
    CHILD_PIDS+=("$spid")
  done

  wait
  CHILD_PIDS=()

  BG_ABORT=0
  for (( i = 1; i <= SHARDS; i++ )); do
    rc="$(<"$WORK/rc-shard-$i" 2>/dev/null || echo 4)"
    log "shard $i/$SHARDS finished (exit $rc; log: $DEST/shard-$i.log)"
    MERGE_ENTRIES+=("shard-$i/$SHARDS:$rc:$DEST/shard-$i")
    [[ "$rc" == (2|75) ]] && BG_ABORT=1
  done
  (( BG_ABORT )) && RUN_FG=0
fi

if (( RUN_FG )); then
  # Foreground pass drops --screenshots-appear-active / --e2e-screenshots-appear-active (refused with --foreground-tests only).
  typeset -a FG_ARGS=()
  k=1
  while (( k <= ${#FORWARD_ARGS} )); do
    case "${FORWARD_ARGS[k]}" in
      --screenshots-appear-active) ;;
      --extra)
        words=(${${(z)FORWARD_ARGS[k+1]}:#--e2e-screenshots-appear-active})
        (( ${#words} )) && FG_ARGS+=(--extra "${(j: :)words}")
        (( k++ )) ;;
      --timeout)
        FG_ARGS+=("${FORWARD_ARGS[k]}" "${FORWARD_ARGS[k+1]}")
        (( k++ )) ;;
      *) FG_ARGS+=("${FORWARD_ARGS[k]}") ;;
    esac
    (( k++ ))
  done
  fg_scratch="$WORK/scratch-foreground"
  fg_out="$DEST/foreground"
  mkdir -p "$fg_scratch" "$fg_out"
  log "running serial foreground pass (--foreground-tests only) for '$SPEC'"
  DEW_E2E_BACKGROUND=0 \
  DEW_E2E_SCRATCH_ROOT="$fg_scratch" \
  DEW_E2E_OUTPUT_DIR="$fg_out" \
  "$RUNNER" "$SPEC" --app "$APP" "${FG_ARGS[@]}" --foreground-tests only \
    > "$DEST/foreground.log" 2>&1
  fg_rc=$?
  log "foreground pass finished (exit $fg_rc; log: $DEST/foreground.log)"
  MERGE_ENTRIES+=("foreground:$fg_rc:$fg_out")
fi

WALL_MS="$(( int((EPOCHREALTIME - START_REAL) * 1000) ))"
python3 "$ROOT/scripts/merge-e2e-shards.py" \
  --requested "$SPEC" \
  --out-json "$DEST/results.json" \
  --out-md "$DEST/summary.md" \
  --wall-ms "$WALL_MS" \
  "${MERGE_ENTRIES[@]}"
RC=$?

[[ -n "$OUT_DIR" ]] || ln -sfn "${DEST:t}" "$ROOT/artifacts/e2e/latest"
log "combined artifacts: $DEST (wall $(( WALL_MS / 1000 ))s, exit $RC)"
(( OPEN )) && open "$DEST"
exit $RC
