#!/bin/zsh
# Binds the dev app (bundle id com.dewbrowser.macos, "Dew") to one desktop (Space) of the main display —
# the same setting as Dock ▸ right-click ▸ Options ▸ Assign To ▸ This Desktop — so background test runs
# (scripts/e2e-background.sh) never put windows on the desktop in use. Restarts the Dock to apply.
# Usage: scripts/e2e-space.sh bind <desktop number, 1-based> | unbind | show
set -euo pipefail
BUNDLE=com.dewbrowser.macos
spaces_uuids() {
  defaults export com.apple.spaces - | python3 -c '
import plistlib, sys
d = plistlib.loads(sys.stdin.buffer.read())
for m in d["SpacesDisplayConfiguration"]["Management Data"]["Monitors"]:
    if m.get("Spaces"):
        for s in m["Spaces"]:
            if s.get("type", 0) == 0: print(s.get("uuid", ""))
        break'
}
case "${1:-show}" in
  bind)
    n="${2:?desktop number}"
    uuid="$(spaces_uuids | sed -n "${n}p")"
    [[ -n "$uuid" ]] || { echo "no desktop $n on the main display ($(spaces_uuids | wc -l | tr -d ' ') desktops)"; exit 2; }
    defaults write com.apple.spaces app-bindings -dict-add "$BUNDLE" "$uuid"
    killall Dock
    echo "bound $BUNDLE to desktop $n ($uuid)" ;;
  unbind)
    defaults delete com.apple.spaces app-bindings "$BUNDLE" 2>/dev/null || true
    python3 - <<'PY'
import plistlib, subprocess
d = plistlib.loads(subprocess.run(["defaults", "export", "com.apple.spaces", "-"], capture_output=True).stdout)
b = d.get("app-bindings", {}); b.pop("com.dewbrowser.macos", None)
d["app-bindings"] = b
subprocess.run(["defaults", "import", "com.apple.spaces", "-"], input=plistlib.dumps(d), check=True)
PY
    killall Dock
    echo "unbound $BUNDLE" ;;
  show)
    defaults read com.apple.spaces app-bindings 2>/dev/null || echo "(no app bindings)"
    spaces_uuids | nl ;;
esac
