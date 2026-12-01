# Sourced by the E2E / self-test / perf scripts (zsh). Background mode — while someone uses the Mac — is on when
# DEW_E2E_BACKGROUND=1 or the marker file .e2e-background exists in the Mac's GUI folder (`DEW_GUI_HOME`,
# scripts/gui-lock-dir.sh: ~/Developer/dew-gui, or an older folder while the Mac has it):
#   BG_OPEN=(-g)                                   `open -g`: launch without activating
#   BG_ARGS=(--e2e-background --e2e-space=<id>)    the app never activates itself and moves every one of its windows to
#                                                  that desktop before it appears; PiP / fullscreen tests report ENV
# The desktop is DEW_E2E_DESKTOP, else the number written in the marker file (main display, 1-based; a number that
# isn't a desktop there refuses the run), else the last desktop of the main display that isn't the one in use, or the
# only one if there is just one (the app still opens behind the app in front).
source "${${(%):-%x}:A:h}/gui-lock-dir.sh"
DEW_BG_MARKER="$DEW_GUI_HOME/.e2e-background"
if [[ -n ${DEW_E2E_HIDDEN_DISPLAY:-}${DEW_E2E_PRIMARY_DISPLAY:-} ]]; then
  # Do not fall back to a Space on the primary display.
  _hidden_display_uuid='^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$'
  if [[ ${DEW_E2E_BACKGROUND:-} != 1 || ! ${DEW_E2E_HIDDEN_DISPLAY:-} =~ $_hidden_display_uuid ||
        ! ${DEW_E2E_PRIMARY_DISPLAY:-} =~ $_hidden_display_uuid || ${DEW_E2E_DISPLAY_PROOF_MS:-0} != <1-> ]]; then
    print -u2 -- "background test waits: invalid display reservation"
    exit 75
  fi
  export DEW_E2E_BACKGROUND
  DEW_BG=1
  BG_OPEN=(-g)
  BG_ARGS=(--e2e-background "--e2e-hidden-display=$DEW_E2E_HIDDEN_DISPLAY" "--e2e-primary-display=$DEW_E2E_PRIMARY_DISPLAY"
           "--e2e-display-proof-ms=$DEW_E2E_DISPLAY_PROOF_MS")
elif [[ "${DEW_E2E_BACKGROUND:-}" == 1 || -e "$DEW_BG_MARKER" ]]; then
  DEW_BG=1
  DEW_BG_DESKTOP="${DEW_E2E_DESKTOP:-$([[ -s "$DEW_BG_MARKER" ]] && tr -dc '0-9' < "$DEW_BG_MARKER")}"
  # Prints "<desktop number> <ManagedSpaceID>". The desktop in use comes from the window server (SkyLight), else from
  # the Dock's saved Spaces state.
  DEW_BG_PICK="$(defaults export com.apple.spaces - 2>/dev/null | python3 -c '
import ctypes, plistlib, sys
n = int(sys.argv[1]) if sys.argv[1] else None
d = plistlib.loads(sys.stdin.buffer.read())
for m in d["SpacesDisplayConfiguration"]["Management Data"]["Monitors"]:
    spaces = [s["ManagedSpaceID"] for s in m.get("Spaces", []) if s.get("type", 0) == 0]
    if spaces:
        break
else:
    sys.exit()
if n is not None:
    if 1 <= n <= len(spaces): print(n, spaces[n - 1])
    sys.exit()
try:
    sky = ctypes.cdll.LoadLibrary("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight")
    sky.SLSMainConnectionID.restype = ctypes.c_int
    sky.SLSGetActiveSpace.restype = ctypes.c_uint64
    sky.SLSGetActiveSpace.argtypes = [ctypes.c_int]
    current = sky.SLSGetActiveSpace(sky.SLSMainConnectionID())
except OSError:
    current = m.get("Current Space", {}).get("ManagedSpaceID")
others = [i for i, space in enumerate(spaces) if space != current] or [len(spaces) - 1]
print(others[-1] + 1, spaces[others[-1]])' "$DEW_BG_DESKTOP" 2>/dev/null)"
  DEW_BG_SPACE="${DEW_BG_PICK#* }"
  if [[ -z "$DEW_BG_PICK" ]]; then
    echo "background mode: desktop ${DEW_BG_DESKTOP:-?} not found on the main display — refusing to run on the current desktop" >&2
    exit 75
  fi
  DEW_BG_DESKTOP="${DEW_BG_PICK%% *}"
  BG_OPEN=(-g); BG_ARGS=(--e2e-background "--e2e-space=$DEW_BG_SPACE")
else
  DEW_BG=0; BG_OPEN=(); BG_ARGS=()
fi
BG_OPEN_STR="${BG_OPEN[*]}"; BG_ARGS_STR="${BG_ARGS[*]}"   # for commands built as strings (with-gui-lock zsh -c "…")
