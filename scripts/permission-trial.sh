#!/bin/zsh
# Tries the permission guide (System Settings › Privacy & Security) from scratch, as often as wanted: a copy of this
# checkout's build with a bundle id of its own, "Dew Trial" (com.dewbrowser.macos.dev.permission-trial), whose macOS
# permissions are reset before every start, so each run begins with nothing granted. Real System Settings, real drag
# or switch, real detection and Quit & Reopen; the dev build's grants (com.dewbrowser.macos.dev, which other worktrees'
# runs rely on) and the installed Dew are never touched.
#
# Each start: copies build/DerivedData's Dew.app to build/permission-trial/Dew Trial.app, gives it the trial id and
# name, re-signs the app itself the way scripts/embed-cef.sh does (its helpers and frameworks keep their signatures),
# resets every macOS permission of the trial id (`tccutil reset All`, no admin password), and opens it in front through
# scripts/dev-app.sh (instance `permission-trial`, a fresh profile signed in to the demo account).
#
# Usage: scripts/permission-trial.sh [--keep-grants] [--keep-profile] [-- app args...]
#        scripts/permission-trial.sh stop          quit it (its profile stays until the next start)
# macOS's own "Quit & Reopen" (its alert as a switch goes on) reopens an app without its launch arguments: Dew Trial then
# reopens itself with the ones this script leaves next to it (build/permission-trial/launch-args; `TrialRelaunch`), so it
# comes back into its profile, signed in, with the mock backend that stays up until `stop`. `stop` and every start also
# delete what a bare launch of an older copy left (only the trial id's folders and preferences).
# Signed with a designated requirement on its identifier, not ad hoc signing's cdhash: a grant stays the trial's across
# rebuilds (System Settings would show it on while macOS no longer matched it), and `tccutil reset` still clears it.
#   --keep-grants    don't reset the permissions (e.g. to try Quit & Reopen's comeback by hand)
#   --keep-profile   keep the last run's profile (pages, site settings)
setopt no_unset pipe_fail err_exit
ROOT="${0:A:h:h}"
TRIAL_ID=com.dewbrowser.macos.dev.permission-trial
TRIAL_NAME="Dew Trial"
SOURCE="$ROOT/build/DerivedData/Build/Products/Debug/Dew.app"
TRIAL="$ROOT/build/permission-trial/$TRIAL_NAME.app"

# What a launch without the trial's arguments left behind (macOS's own "Quit & Reopen"): the trial id's own data only.
forget_escaped() {
  pkill -f "$TRIAL/Contents/MacOS/Dew" 2>/dev/null || true
  rm -rf "$HOME/Library/Application Support/Dew ($TRIAL_ID)" "$HOME/Library/Caches/$TRIAL_ID" \
    "$HOME/Library/HTTPStorages/$TRIAL_ID" "$HOME/Library/Saved Application State/$TRIAL_ID.savedState"
  defaults delete "$TRIAL_ID" >/dev/null 2>&1 || true
}

if [[ "${1:-}" == stop ]]; then
  "$ROOT/scripts/dev-app.sh" stop --name permission-trial
  rm -f "${TRIAL:h}/launch-args"  # its mock backend is gone: a bare launch now stays bare
  forget_escaped
  exit 0
fi
keep_grants=0 keep_profile=0
typeset -a app_args
while (( $# )); do
  case "$1" in
    --keep-grants) keep_grants=1 ;;
    --keep-profile) keep_profile=1 ;;
    --) shift; app_args=("$@"); break ;;
    *) print -u2 "unknown option: $1"; exit 2 ;;
  esac
  shift
done

[[ -x "$SOURCE/Contents/MacOS/Dew" ]] || { print -u2 "no build at $SOURCE: run \`make build\` first"; exit 2 }
# Never the installed app's or the dev build's identity.
[[ "$TRIAL_ID" != com.dewbrowser.macos && "$TRIAL_ID" != com.dewbrowser.macos.dev ]]

"$ROOT/scripts/dev-app.sh" stop --name permission-trial >/dev/null 2>&1 || true
forget_escaped

mkdir -p "${TRIAL:h}"
rsync -a --delete "$SOURCE/" "$TRIAL/"
plist="$TRIAL/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $TRIAL_ID" "$plist"
for key in CFBundleName CFBundleDisplayName; do
  /usr/libexec/PlistBuddy -c "Set :$key $TRIAL_NAME" "$plist" 2>/dev/null \
    || /usr/libexec/PlistBuddy -c "Add :$key string $TRIAL_NAME" "$plist"
done
IDENTITY="${DEW_SIGN_IDENTITY:-}"
if [[ -z "$IDENTITY" && -f "$ROOT/Config/signing.local" ]]; then
  IDENTITY="$(sed -n '1{s/^[[:space:]]*//;s/[[:space:]]*$//;p;}' "$ROOT/Config/signing.local")"
fi
codesign --force --sign "${IDENTITY:--}" --timestamp=none --entitlements "$ROOT/Config/Dew.entitlements" \
  -r="designated => identifier \"$TRIAL_ID\"" "$TRIAL" >/dev/null
codesign --verify --deep --strict "$TRIAL"
# A new name/id at the same path: Launch Services learns it now (System Settings' lists show it as "Dew Trial").
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$TRIAL"

if (( ! keep_grants )); then
  tccutil reset All "$TRIAL_ID" >/dev/null
  print "macOS permissions of $TRIAL_NAME ($TRIAL_ID): reset"
fi

typeset -a dev_args=(start --name permission-trial --app "$TRIAL" --foreground)
(( keep_profile )) || dev_args+=(--reset)
"$ROOT/scripts/dev-app.sh" $dev_args -- $app_args
# For macOS's own "Quit & Reopen": the copy reopens itself with these (`TrialRelaunch`).
cp "$ROOT/build/dev-app/permission-trial/launch-args" "${TRIAL:h}/launch-args"
cat <<TIPS

$TRIAL_NAME is open$( (( keep_grants )) && print ", with last run's grants" || print ", with nothing granted"). To see the guide:
  Screen Recording  share your screen on a page, e.g. https://webrtc.github.io/samples/src/content/getusermedia/getdisplaymedia/
  Full Disk Access  import from Safari: the app menu › Import from Browser… › Safari
  Camera / mic      macOS asks first: choose "Don't Allow", then ask again, e.g. on
                    https://webrtc.github.io/samples/src/content/getusermedia/gum/ ; Dew's prompt says it's off › Always allow
                    Dew Agent voice (⌥A) the same way for the microphone
Run this again for a fresh start; \`scripts/permission-trial.sh stop\` quits it.
TIPS
