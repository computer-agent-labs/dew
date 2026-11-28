#!/bin/zsh -l
# A snapshot of this Mac's real Dew profile (the installed app's data), for test copies
# to run on a real setup: the signed-in account's workspaces, pages, applets and settings, and every account's website
# data. The installed app can stay open: its database and cookie stores are copied with SQLite's online backup, the rest
# as APFS clones. The original is only read.
#
# The snapshot is a flat profile, in the layout from before accounts: automated and `--skip-onboarding` launches don't
# divide their data by account, so they open it whole. Website logins come along but stay unreadable: a copy uses
# Chromium's mock keychain, not the installed app's key, so sites show signed out.
#
# Usage: scripts/profile-snapshot.sh make [DIR] [--settings-file]   prints the snapshot's folder
#          DIR              where to put it (must not exist yet, or be empty); default a new /tmp/dew-profile-snapshot-*
#          --settings-file  its settings in DIR/settings.plist, for `--settings-in-profile` launches (scripts/dev-app.sh);
#                           default the profile's preferences suite, as `run-e2e.sh --profile` reads it
#        scripts/profile-snapshot.sh drop DIR                        deletes a snapshot and its settings
#   DEW_REAL_PROFILE=DIR   another data folder to snapshot (default ~/Library/Application Support/Dew)
setopt no_unset pipe_fail
SOURCE="${DEW_REAL_PROFILE:-$HOME/Library/Application Support/Dew}"
MARK=.profile-snapshot

suite_for() { print -r -- "com.dewbrowser.macos.profile.$(print -rn -- "$1" | shasum -a 256 | cut -c1-24)" }
# `defaults` takes a file domain as its path without ".plist"; going through it (not the file) keeps cfprefsd's copy right.
settings_domain() { print -r -- "$1/settings" }
# A folder's two spellings (/tmp/x and /private/tmp/x), whichever was given: its preferences suite goes by the path.
spellings() { print -r -- "${1#/private}"; print -r -- "/private${1#/private}" }
forget_settings() {
  local dir="$1" p
  defaults delete "$(settings_domain "$dir")" >/dev/null 2>&1
  for p in ${(f)"$(spellings "$dir")"}; do
    defaults delete "$(suite_for "$p")" >/dev/null 2>&1
    rm -f "$HOME/Library/Preferences/$(suite_for "$p").plist"
  done
}

cmd="${1:-}"; shift 2>/dev/null
case "$cmd" in
  make)
    dest="" settings_file=0
    while (( $# )); do
      case "$1" in
        --settings-file) settings_file=1 ;;
        -*) print -u2 "unknown option: $1"; exit 2 ;;
        *) dest="$1" ;;
      esac
      shift
    done
    accounts="$SOURCE/Accounts"
    [[ -f "$accounts/accounts.json" ]] || { print -u2 "no Dew data with accounts in $SOURCE (is Dew installed and opened once?)"; exit 1 }
    # The signed-in account's folder (else the first one).
    folder="$(python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
signed = (d.get("signedIn") or {}).get("accountID")
folders = [f for f in d.get("folders", []) if f.get("accountID") == signed] or d.get("folders", [])
print(folders[0]["name"] if folders else "")' "$accounts/accounts.json")" || exit 1
    src="$accounts/$folder"
    db=Dew.sqlite
    [[ -n "$folder" && -f "$src/$db" ]] || { print -u2 "no account data in $accounts"; exit 1 }

    if [[ -z "$dest" ]]; then
      dest="$(mktemp -d /tmp/dew-profile-snapshot-XXXX)" || exit 1
      dest="${dest:A}"
    else
      [[ -e "$dest" && -n "$(ls -A "$dest" 2>/dev/null)" ]] && { print -u2 "$dest is not empty"; exit 1 }
      mkdir -p "$dest" || exit 1
      dest="${dest:A}"
    fi
    chmod 700 "$dest"
    forget_settings "$dest"
    fail() { print -u2 "$1"; rm -rf "$dest"; exit 1 }

    sqlite3 "file:$src/$db?mode=ro" ".backup '$dest/Dew.sqlite'" || fail "could not copy the database"
    # Website data, back in the layout from before accounts: the account's profiles as Chromium/Default and
    # Chromium/Isolated-… (from Accounts/Chromium/<folder> and <folder>.Isolated-…), the Mac-wide files as they are, other
    # accounts' profiles left out.
    typeset -a folders=(${(f)"$(python3 -c '
import json, sys
for f in json.load(open(sys.argv[1])).get("folders", []): print(f["name"])' "$accounts/accounts.json")"})
    mkdir -p "$dest/Chromium"
    for item in "$accounts/Chromium"/*(DN); do
      n="${item:t}" to=""
      if [[ "$n" == "$folder" ]]; then to=Default
      elif [[ "$n" == "$folder".Isolated-* ]]; then to="Isolated-${n#$folder.Isolated-}"
      elif [[ "$n" == Default ]]; then continue  # Chromium's global profile, never a page's
      else
        other=0
        for f in $folders; do [[ "$n" == "$f" || "$n" == "$f".* ]] && other=1; done
        (( other )) && continue
        to="$n"
      fi
      cp -cR "$item" "$dest/Chromium/$to" || fail "could not copy the website data ($n)"
    done
    # The engine's files about the account's profiles: in its shared profile with accounts, in the root without.
    for f in dew-media-origins.plist "Deleted Profiles.plist"; do
      [[ -f "$dest/Chromium/Default/$f" ]] && mv -f "$dest/Chromium/Default/$f" "$dest/Chromium/$f"
    done
    for d in Favicons ExtensionIcons WorkspaceIcons KeyboardMappings; do [[ -d "$src/$d" ]] && cp -cR "$src/$d" "$dest/"; done
    for f in onboarding.json extensions.json commands.json; do [[ -f "$src/$f" ]] && cp -c "$src/$f" "$dest/"; done
    # Chromium's process-lock links point at the installed app: a copy that finds them waits on it forever.
    rm -f "$dest"/Chromium/Singleton*(N) "$dest"/Chromium/*/Singleton*(N)
    # Cookie stores (website logins) the open app is writing: a consistent copy.
    for f in "$dest"/Chromium/*/Cookies(N); do
      n="${f:h:t}"
      case "$n" in
        Default) n="$folder" ;;
        Isolated-*) n="$folder.$n" ;;
      esac
      s="$accounts/Chromium/$n/Cookies"
      sqlite3 "file:$s?mode=ro" ".backup '$f.tmp'" 2>/dev/null && mv -f "$f.tmp" "$f" && rm -f "$f-journal" || rm -f "$f.tmp"
    done

    # Settings: the Mac's (the installed app's own domain) with the account's over them.
    merged="$dest/.settings-merged.plist"
    domain=com.dewbrowser.macos
    defaults export "$domain" - > "$merged" 2>/dev/null || print -n '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict/></plist>' > "$merged"
    account="$dest/.settings-account.plist"
    [[ -f "$src/settings.plist" ]] && defaults export "$(settings_domain "$src")" - > "$account" 2>/dev/null
    python3 -c '
import plistlib, sys, os
m = plistlib.load(open(sys.argv[1], "rb"))
if os.path.exists(sys.argv[2]) and os.path.getsize(sys.argv[2]):
    m.update(plistlib.load(open(sys.argv[2], "rb")))
plistlib.dump(m, open(sys.argv[1], "wb"))' "$merged" "$account" || fail "could not merge the settings"
    rm -f "$account"
    if (( settings_file )); then
      defaults import "$(settings_domain "$dest")" "$merged" || fail "could not write the settings"
    else
      for p in ${(f)"$(spellings "$dest")"}; do defaults import "$(suite_for "$p")" "$merged" 2>/dev/null; done
    fi
    rm -f "$merged"
    # Last: a snapshot cut off midway has no mark, and isn't taken for a whole one.
    print -r -- "snapshot of $SOURCE" > "$dest/$MARK"
    print -r -- "$dest" ;;
  drop)
    dest="${1:?drop needs the snapshot's folder}"
    dest="${dest:A}"
    [[ -f "$dest/$MARK" ]] || { print -u2 "$dest is not a snapshot made by this script"; exit 1 }
    forget_settings "$dest"
    rm -rf "$dest" ;;
  *) print -u2 "usage: scripts/profile-snapshot.sh make [DIR] [--settings-file] | drop DIR"; exit 2 ;;
esac
