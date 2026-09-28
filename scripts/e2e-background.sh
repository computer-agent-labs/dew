# Sourced by the E2E / self-test / perf scripts (zsh). Background mode — while someone uses the Mac — is on when
# DEW_E2E_BACKGROUND=1 or the marker file ~/Developer/dew-gui/.e2e-background exists:
#   BG_OPEN=(-g)                                   `open -g`: launch without activating
#   BG_ARGS=(--e2e-background --e2e-space=<id>)    the app never activates itself and moves every one of its windows to
#                                                  that desktop before it appears; PiP / fullscreen tests report ENV
# The desktop is DEW_E2E_DESKTOP, else the number written in the marker file, else 6 (main display, 1-based).
# If that desktop can't be resolved the run is refused rather than shown on the user's desktop.
DEW_BG_MARKER="$HOME/Developer/dew-gui/.e2e-background"
if [[ "${DEW_E2E_BACKGROUND:-}" == 1 || -e "$DEW_BG_MARKER" ]]; then
  DEW_BG=1
  DEW_BG_DESKTOP="${DEW_E2E_DESKTOP:-$(tr -dc '0-9' < "$DEW_BG_MARKER" 2>/dev/null)}"
  DEW_BG_DESKTOP="${DEW_BG_DESKTOP:-6}"
  DEW_BG_SPACE="$(defaults export com.apple.spaces - 2>/dev/null | python3 -c '
import plistlib, sys
n = int(sys.argv[1])
d = plistlib.loads(sys.stdin.buffer.read())
for m in d["SpacesDisplayConfiguration"]["Management Data"]["Monitors"]:
    spaces = [s for s in m.get("Spaces", []) if s.get("type", 0) == 0]
    if spaces:
        if 1 <= n <= len(spaces): print(spaces[n - 1]["ManagedSpaceID"])
        break' "$DEW_BG_DESKTOP" 2>/dev/null)"
  if [[ -z "$DEW_BG_SPACE" ]]; then
    echo "background mode: desktop $DEW_BG_DESKTOP not found on the main display — refusing to run on the user's desktop" >&2
    exit 75
  fi
  BG_OPEN=(-g); BG_ARGS=(--e2e-background "--e2e-space=$DEW_BG_SPACE")
else
  DEW_BG=0; BG_OPEN=(); BG_ARGS=()
fi
BG_OPEN_STR="${BG_OPEN[*]}"; BG_ARGS_STR="${BG_ARGS[*]}"   # for commands built as strings (with-gui-lock zsh -c "…")
