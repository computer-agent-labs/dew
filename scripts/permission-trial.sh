#!/bin/zsh
# Tries the permission guide (System Settings › Privacy & Security) and Safari's folder panel from scratch, as often as
# wanted: a copy of this checkout's build, "Dew Trial", with a bundle id never used before
# (com.dewbrowser.macos.dev.permission-trial.<yyyymmdd-hhmmss>), so each run begins with nothing granted. Real System
# Settings, real drag or switch, real detection and Quit & Reopen, the real folder panel; the dev build's grants
# (com.dewbrowser.macos.dev, which other worktrees' runs rely on) and the installed Dew are never touched.
#
# A new id every run, not a reset: a folder authorized in the open panel (Safari's import) is kept by macOS on the
# folder itself (its `com.apple.macl` attribute), for the bundle id and team, where no `tccutil reset` reaches and System
# Settings doesn't show it. Each run adds one such record to the real ~/Library/Safari; once its copy is gone nothing
# can use it, which is why an id is never reused.
#
# Each start: clears every earlier trial copy (`tccutil reset All` of its id, its data and preferences, Launch
# Services, the copy), copies build/DerivedData's Dew.app to build/permission-trial/Dew Trial.app, gives it the new id
# and name, re-signs the app itself the way scripts/embed-cef.sh does (its helpers and frameworks keep their
# signatures), and opens it in front through scripts/dev-app.sh (instance `permission-trial`, a fresh profile signed in
# to the demo account).
#
# Usage: scripts/permission-trial.sh [--keep-grants] [--keep-profile] [-- app args...]
#        scripts/permission-trial.sh stop          quit it (its profile stays until the next start)
# macOS's own "Quit & Reopen" (its alert as a switch goes on) reopens an app without its launch arguments: Dew Trial then
# reopens itself with the ones this script leaves next to it (build/permission-trial/launch-args; `TrialRelaunch`), so it
# comes back into its profile, signed in, with the mock backend that stays up until `stop`. `stop` and every start also
# delete what a bare launch of an older copy left (only the trial id's folders and preferences).
# Signed with a designated requirement on its identifier, not ad hoc signing's cdhash: a grant stays the trial's across
# rebuilds (System Settings would show it on while macOS no longer matched it).
#   --keep-grants    the last run's id and its grants, folder picks included (e.g. to try "already authorized", or Quit &
#                    Reopen's comeback by hand)
#   --keep-profile   keep the last run's profile (pages, site settings)
setopt no_unset pipe_fail err_exit
ROOT="${0:A:h:h}"
TRIAL_BASE=com.dewbrowser.macos.dev.permission-trial
TRIAL_NAME="Dew Trial"
SOURCE="$ROOT/build/DerivedData/Build/Products/Debug/Dew.app"
TRIAL="$ROOT/build/permission-trial/$TRIAL_NAME.app"
# Every trial id this checkout used, one per line (the last one is the current copy's).
IDS="${TRIAL:h}/ids"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
last_id() { if [[ -s "$IDS" ]]; then tail -n 1 "$IDS"; fi }

# What a launch without the trial's arguments left behind (macOS's own "Quit & Reopen"): that id's own data only, and
# only a trial id's (never the dev or the production id, whatever the ids file says).
forget_escaped() { # ID
  [[ "$1" == "$TRIAL_BASE"* ]] || return 0
  pkill -f "$TRIAL/Contents/MacOS/Dew" 2>/dev/null || true
  rm -rf "$HOME/Library/Application Support/Dew ($1)" "$HOME/Library/Caches/$1" \
    "$HOME/Library/HTTPStorages/$1" "$HOME/Library/Saved Application State/$1.savedState"
  defaults delete "$1" >/dev/null 2>&1 || true
}

# A trial id that's done with: its permissions out of System Settings' lists, its data gone. (Its folder picks stay on
# the folders, where nothing reaches them; with the id never used again, nothing can use them.)
forget_id() { # ID
  [[ "$1" == "$TRIAL_BASE"* ]] || return 0  # never the dev or the production id
  tccutil reset All "$1" >/dev/null 2>&1 || true
  forget_escaped "$1"
}

if [[ "${1:-}" == stop ]]; then
  "$ROOT/scripts/dev-app.sh" stop --name permission-trial
  rm -f "${TRIAL:h}/launch-args"  # its mock backend is gone: a bare launch now stays bare
  id="$(last_id)"
  if [[ -n "$id" ]]; then forget_escaped "$id"; fi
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

"$ROOT/scripts/dev-app.sh" stop --name permission-trial >/dev/null 2>&1 || true
mkdir -p "${TRIAL:h}"
TRIAL_ID="$(last_id)"
if (( ! keep_grants )) || [[ "$TRIAL_ID" != "$TRIAL_BASE".* ]]; then
  # Every earlier copy goes, then a new id.
  if [[ -s "$IDS" ]]; then sort -u "$IDS" | while read -r old; do forget_id "$old"; done; fi
  if [[ -d "$TRIAL" ]]; then $LSREGISTER -u "$TRIAL" 2>/dev/null || true; fi
  rm -rf "$TRIAL" "$IDS"
  TRIAL_ID="$TRIAL_BASE.$(date +%Y%m%d-%H%M%S)"
  print -r -- "$TRIAL_ID" >> "$IDS"
fi
# Never the installed app's or the dev build's identity.
[[ "$TRIAL_ID" == "$TRIAL_BASE".* ]]
forget_escaped "$TRIAL_ID"

rsync -a --delete "$SOURCE/" "$TRIAL/"
plist="$TRIAL/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $TRIAL_ID" "$plist"
for key in CFBundleName CFBundleDisplayName; do
  /usr/libexec/PlistBuddy -c "Set :$key $TRIAL_NAME" "$plist" 2>/dev/null \
    || /usr/libexec/PlistBuddy -c "Add :$key string $TRIAL_NAME" "$plist"
done
# A dev build shows as "Dew <Feature> (Dev)" through an English localization of its name (scripts/embed-cef.sh): the
# copy drops it, so it shows by its own name.
rm -f "$TRIAL/Contents/Resources/en.lproj/InfoPlist.strings"
/usr/libexec/PlistBuddy -c "Delete :LSHasLocalizedDisplayName" "$plist" 2>/dev/null || true
IDENTITY="${DEW_SIGN_IDENTITY:-}"
if [[ -z "$IDENTITY" && -f "$ROOT/Config/signing.local" ]]; then
  IDENTITY="$(sed -n '1{s/^[[:space:]]*//;s/[[:space:]]*$//;p;}' "$ROOT/Config/signing.local")"
fi
# Apple Passwords' keeper is signed as the app's identifier and `.passwords` (scripts/embed-cef.sh): the copy's, or it
# refuses the copy as another Dew. Before the app, whose signature seals it.
keeper="$TRIAL/Contents/Helpers/Dew Passwords"
if [[ -f "$keeper" ]]; then
  codesign --force --sign "${IDENTITY:--}" --timestamp=none --identifier "$TRIAL_ID.passwords" "$keeper" >/dev/null
fi
codesign --force --sign "${IDENTITY:--}" --timestamp=none --entitlements "$ROOT/Config/Dew.entitlements" \
  -r="designated => identifier \"$TRIAL_ID\"" "$TRIAL" >/dev/null
codesign --verify --deep --strict "$TRIAL"
# A new name/id at the same path: Launch Services learns it now (System Settings' lists show it as "Dew Trial").
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$TRIAL"

print "$TRIAL_NAME is $TRIAL_ID$( (( keep_grants )) && print " (the last run's)" || print " (new: nothing granted)")"

typeset -a dev_args=(start --name permission-trial --app "$TRIAL" --foreground)
(( keep_profile )) || dev_args+=(--reset)
"$ROOT/scripts/dev-app.sh" $dev_args -- $app_args
# For macOS's own "Quit & Reopen": the copy reopens itself with these (`TrialRelaunch`).
cp "$ROOT/build/dev-app/permission-trial/launch-args" "${TRIAL:h}/launch-args"
cat <<TIPS

$TRIAL_NAME is open$( (( keep_grants )) && print ", with last run's grants" || print ", with nothing granted"). To see the guide:
  Screen Recording  share your screen on a page, e.g. https://webrtc.github.io/samples/src/content/getusermedia/getdisplaymedia/
  Safari's folders  import from Safari: the app menu › Import from Browser… › Safari. The folder panel opens
                    (Authorize); Cancel, then Open System Settings, for Full Disk Access instead
  Camera / mic      macOS asks first: choose "Don't Allow", then ask again, e.g. on
                    https://webrtc.github.io/samples/src/content/getusermedia/gum/ ; Dew's prompt says it's off › Always allow
                    Dew Agent voice (⌥A) the same way for the microphone
Run this again for a fresh start; \`scripts/permission-trial.sh stop\` quits it.
TIPS
