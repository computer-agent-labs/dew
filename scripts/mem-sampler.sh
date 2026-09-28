#!/bin/zsh
# Samples a test app's memory at the checkpoints of the perf-profile-memory suite (ProfileMemoryProbe.swift, launched with
# --mem-wait-sampler, e.g. through `scripts/run-perf.sh --realworld --profile DIR --steps perf-profile-memory:mem
# --app-args --mem-wait-sampler --functional`). For each `checkpoint-<n>-<name>` file (content: the pid) in a new
# /tmp/dew-bench-*/run*-* directory it runs footprint, vmmap --summary and heap, then answers with `<file>.done`.
# Raw outputs go to a private directory (0700); the printed summary has sizes, region types and class names only —
# never page content (none of these tools print string contents in these modes).
# Usage: scripts/mem-sampler.sh [--out DIR] [--timeout SEC]
set -u
zmodload zsh/datetime
OUT=""; TIMEOUT=1800
while (( $# )); do
  case "$1" in
    --out) OUT="$2"; shift ;;
    --timeout) TIMEOUT="$2"; shift ;;
    *) echo "unknown argument $1" >&2; exit 2 ;;
  esac
  shift
done
[[ -n "$OUT" ]] || OUT="$(mktemp -d "${TMPDIR%/}/dew-memsample.XXXXXX")"
mkdir -p -m 700 "$OUT"
start=$EPOCHSECONDS
echo "mem-sampler: raw outputs in $OUT"
typeset -A seen
while (( EPOCHSECONDS - start < TIMEOUT )); do
  for f in /tmp/dew-bench-*/run*-*/checkpoint-*(N.); do
    [[ "$f" == *.done ]] && continue
    [[ -n "${seen[$f]:-}" ]] && continue
    (( $(stat -f %m "$f") >= start )) || { seen[$f]=old; continue; }
    seen[$f]=1
    pid="$(tr -dc 0-9 < "$f")"
    name="${f:t}"
    log="$OUT/$name"
    footprint -p "$pid" > "$log.footprint.txt" 2>&1
    vmmap --summary "$pid" > "$log.vmmap.txt" 2>&1
    heap -sortBySize "$pid" > "$log.heap.txt" 2>&1
    vmmap "$pid" 2>/dev/null | grep -E "^Image IO " | awk '{print $3}' | tr -d '[' > "$log.imageio-sizes.txt"
    touch "$f.done"
    print -r -- "== $name (pid $pid)"
    grep -E "^(Physical footprint|Physical footprint \(peak\)):" "$log.vmmap.txt"
    print -r -- "-- footprint (top categories)"
    awk '/^ *[0-9.]+ [KMG]B/ && !/TOTAL/ {print}' "$log.footprint.txt" | head -14
    print -r -- "-- vmmap regions by dirty (top)"
    awk '/^REGION TYPE/ {t=1; next} t && /^=+/ {next} t && /^TOTAL/ {print; exit} t && NF > 5 {print}' "$log.vmmap.txt" \
      | sort -t' ' -k1,1 | awk '{print}' | head -40 > "$log.vmmap-regions.txt"
    grep -E "MALLOC|IOKit|IOSurface|CoreAnimation|CG |SQLite|Image IO|VM_ALLOCATE|Metal|WebKit|Foundation|CoreUI|Dispatch|Stack|__DATA|mapped file|TOTAL" "$log.vmmap.txt" | grep -v "^REGION" | head -30
    print -r -- "-- Image IO regions: $(wc -l < "$log.imageio-sizes.txt" | tr -d ' ') ($(sort "$log.imageio-sizes.txt" | uniq -c | sort -rn | head -6 | awk '{printf "%s×%s ", $1, $2}'))"
    print -r -- "-- heap: largest classes (count, bytes, class)"
    awk '/^ *COUNT +BYTES/ {t=1; next} t && NF >= 4 {print} t && NF == 0 && n++ > 0 {exit}' "$log.heap.txt" | head -30
  done
  sleep 0.5
  # Stop once every run directory we answered has finished.
  answered=0; all=1
  for f in ${(k)seen}; do
    [[ "${seen[$f]}" == 1 ]] || continue
    answered=1
    [[ -e "${f:h}/done" ]] || all=0
  done
  (( answered && all )) && break
done
echo "mem-sampler: done (raw outputs: $OUT)"
