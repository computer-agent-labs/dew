#!/bin/zsh
# Sourced by the scripts that sign Dew.app (embed-cef.sh, dev-app.sh). A build signed with a stable identity of a team
# (an Apple Development certificate) claims the app group `<team>.<bundle id>`: its WebKit stores go in that group's
# container, which macOS keeps other apps out of (WebKitStoreLocation). An ad hoc build has no team and claims nothing:
# its stores stay where WebKit keeps them. The released app's claim is in Config/Dew-Distribution.entitlements.
#
# A copy with an embedded provisioning profile claims the group only when that profile allows it: a claim its profile
# doesn't list may leave the app's entitlements unvalidated, and the data-protection Keychain then refuses them.
#
# dew_group_entitlements APP OUT: after APP was signed with Config/Dew.entitlements, writes to OUT those entitlements plus
# the group claim for APP's team and bundle id, and succeeds; fails (writing nothing) for an ad hoc signature or a
# profile that doesn't allow the group.
DEW_GROUP_ROOT=${${(%):-%x}:A:h:h}
dew_group_entitlements() {
  local app=$1 out=$2 team bundle_id profile=$1/Contents/embedded.provisionprofile
  team=$(codesign -dvv "$app" 2>&1 | sed -n 's/^TeamIdentifier=//p')
  [[ -n "$team" && "$team" != "not set" ]] || return 1
  bundle_id=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist") || return 1
  if [[ -f "$profile" ]]; then
    security cms -D -i "$profile" 2>/dev/null | /usr/bin/python3 -I -c '
import fnmatch, plistlib, sys
allowed = plistlib.loads(sys.stdin.buffer.read()).get("Entitlements", {}).get("com.apple.security.application-groups", [])
sys.exit(0 if any(fnmatch.fnmatchcase(sys.argv[1], p) for p in allowed) else 1)' "$team.$bundle_id" || return 1
  fi
  cp "$DEW_GROUP_ROOT/Config/Dew.entitlements" "$out" || return 1
  /usr/libexec/PlistBuddy -c "Add :com.apple.security.application-groups array" \
    -c "Add :com.apple.security.application-groups:0 string $team.$bundle_id" "$out" >/dev/null || return 1
}
