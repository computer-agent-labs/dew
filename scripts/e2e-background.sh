# Sourced by the E2E / self-test / perf scripts (zsh). Background mode — while someone uses the Mac — is on when
# DEW_E2E_BACKGROUND=1 or the marker file ~/Developer/dew-gui/.e2e-background exists:
#   BG_OPEN=(-g)                  `open -g`: launch without activating
#   BG_ARGS=(--e2e-background)    the app never activates itself; PiP / fullscreen tests are reported ENV
# The dev app is bound to its own desktop by scripts/e2e-space.sh, so its windows never appear on the user's.
DEW_BG_MARKER="$HOME/Developer/dew-gui/.e2e-background"
if [[ "${DEW_E2E_BACKGROUND:-}" == 1 || -e "$DEW_BG_MARKER" ]]; then
  DEW_BG=1; BG_OPEN=(-g); BG_ARGS=(--e2e-background)
else
  DEW_BG=0; BG_OPEN=(); BG_ARGS=()
fi
BG_OPEN_STR="${BG_OPEN[*]}"; BG_ARGS_STR="${BG_ARGS[*]}"   # for commands built as strings (with-gui-lock zsh -c "…")
