#!/bin/zsh
# Makes an engine A/B pair that differs only in the engine: copies a built Dew app and replaces its embedded
# Chromium Embedded Framework with another CEF dist's. Signing follows A: the new framework is signed the way
# scripts/embed-cef.sh signs it, with A's identity (ad hoc only if A is ad hoc), and the app is re-signed keeping A's
# entitlements, flags and runtime. The identity scripts/embed-cef.sh would use (DEW_SIGN_IDENTITY, else the first line
# of Config/signing.local, else ad hoc) must be A's, or this stops rather than sign B differently.
# compare-app-builds.py then compares content and signing separately.
# Usage: Tests/E2E/tools/swap-engine.sh <built.app> <CEF dist dir> <new.app>
set -euo pipefail
ROOT="${0:A:h:h:h:h}"
SOURCE="${1:A}"; DIST="${2:A}"; TARGET="${3:A}"
FW_SRC="$DIST/Release/Chromium Embedded Framework.framework"
[[ -x "$SOURCE/Contents/MacOS/Dew" && -f "$FW_SRC/Chromium Embedded Framework" ]] || { sed -n 2,8p "$0"; exit 2; }
[[ -e "$TARGET" ]] && { echo "$TARGET exists" >&2; exit 2; }

# A's identity: ad hoc, or the leaf certificate's name.
SIGNED="$(codesign -dvv "$SOURCE" 2>&1)"
if print -r -- "$SIGNED" | grep -q '^Signature=adhoc'; then A_ID="-"
else A_ID="$(print -r -- "$SIGNED" | sed -n 's/^Authority=//p' | head -1)"; fi
[[ -n "$A_ID" ]] || { echo "can't tell how $SOURCE is signed" >&2; exit 2; }
# The identity embed-cef.sh would use here; a SHA-1 is resolved to its certificate's name.
CONFIGURED="${DEW_SIGN_IDENTITY:-}"
if [[ -z "$CONFIGURED" && -f "$ROOT/Config/signing.local" ]]; then
  CONFIGURED="$(sed -n '1{s/^[[:space:]]*//;s/[[:space:]]*$//;p;}' "$ROOT/Config/signing.local")"
fi
CONFIGURED="${CONFIGURED:--}"
if [[ "$CONFIGURED" != "-" && "$CONFIGURED" =~ '^[0-9A-Fa-f]{40}$' ]]; then
  CONFIGURED="$(security find-identity -v -p codesigning | sed -n "s/.*${CONFIGURED:u} \"\\(.*\\)\"/\\1/p" | head -1)"
  [[ -n "$CONFIGURED" ]] || { echo "the configured signing identity isn't in the keychain" >&2; exit 2; }
fi
if [[ "$CONFIGURED" != "$A_ID" ]]; then
  echo "A is signed by ${A_ID/#-/ad hoc}, but this checkout would sign with ${CONFIGURED/#-/ad hoc}" \
       "(DEW_SIGN_IDENTITY / Config/signing.local); make them match" >&2
  exit 2
fi

ditto "$SOURCE" "$TARGET"
FW="$TARGET/Contents/Frameworks/Chromium Embedded Framework.framework"
rsync -a --delete "$FW_SRC/" "$FW/Versions/A/"
codesign --force --sign "$A_ID" --timestamp=none "$FW/Versions/A/Libraries/"*.dylib >/dev/null
codesign --force --sign "$A_ID" --timestamp=none "$FW" >/dev/null
codesign --force --sign "$A_ID" --timestamp=none --preserve-metadata=entitlements,flags,runtime "$TARGET" >/dev/null
codesign --verify --deep --strict "$TARGET"
echo "$TARGET: $(/usr/libexec/PlistBuddy -c 'Print :DewEngineBuild' "$FW/Resources/Info.plist" 2>/dev/null || echo dev)" \
     "engine from ${DIST:t}, signed ${A_ID/#-/ad hoc} like A"
