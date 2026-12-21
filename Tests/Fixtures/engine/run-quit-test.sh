#!/bin/zsh
# Quit through the app's real path (full Dew app, not the harness), RUNS times in a row under one GUI lock:
# each run opens 34 fixture pages as app tabs (Document PiP, a script popup and DevTools are opened in them), then
# NSApp.terminate → app delegate → engine.shutdown(). Fails if any run writes a crash report for its pid.
# Usage: Tests/Fixtures/engine/run-quit-test.sh [out-dir] [runs=10]
# QUIT_URLS: other pages; QUIT_APP: another build (the app); QUIT_ENV="K=V …": the app's environment, e.g.
# DEW_ENGINE_TEST_OCCLUSION_AFTER_SHUTDOWN=1 (an occlusion update asked for after CefShutdown: crashed before the fix).
# DEW_ENGINE_TEST_PASTEBOARD_AFTER_SHUTDOWN=1 with QUIT_URLS=file://…/clipboard-change.html (a page that makes Chromium
# watch the pasteboard; a pasteboard changed after CefShutdown then crashes without engine patch 0106). With it, a run
# also fails unless its engine log has the step's PASS line, so a run where the step checked nothing isn't a pass.
set -u
ROOT="${0:A:h:h:h:h}"
OUT="${1:-/tmp/dew-engine-quit-test}"
RUNS="${2:-10}"
mkdir -p "$OUT"
F="file://$ROOT/Tests/Fixtures/engine"
URLS="$F/media.html|$F/popups.html|$F/colors.html|$F/find.html|$F/focus.html|$F/busy.html|$F/codecs.html|$F/dialogs.html"
for i in {1..26}; do URLS="$URLS|$F/basic.html?n=$i"; done
[[ -n "${QUIT_URLS:-}" ]] && URLS="$QUIT_URLS"   # e.g. a single page for memory baselines
"$ROOT/scripts/with-gui-lock.sh" "$ROOT/Tests/Fixtures/engine/quit-inner.sh" "$OUT" "$RUNS" "$URLS"
fail=0
for i in $(seq 1 $RUNS); do
  echo "run $i: $(cat "$OUT/run$i/quit-test.txt" 2>/dev/null | head -1)"
  cat "$OUT/run$i/memory.txt" 2>/dev/null | cut -c1-400; echo
  ok=1
  python3 "$ROOT/Tests/Fixtures/engine/check-crash-reports.py" "$OUT/run$i" || ok=0
  if [[ " ${QUIT_ENV:-} " == *" DEW_ENGINE_TEST_PASTEBOARD_AFTER_SHUTDOWN="* ]]; then
    step=$(grep -h 'pasteboard quit test:' "$OUT/run$i/dew-engine.log" 2>/dev/null | tail -1)
    echo "pasteboard step: ${step:-(no line in the engine log)}"
    [[ "$step" == *"pasteboard quit test: PASS"* ]] || ok=0
  fi
  (( ok )) || fail=$((fail+1))
done
echo "QUIT RUNS: $RUNS, failed: $fail"
(( fail == 0 ))
