#!/bin/zsh
# Builds CEF from source with proprietary codecs (H.264/AAC/HEVC) and the Dew Chromium patches (applied
# idempotently), and packages it as ThirdParty/cef/<dist>_codecs_patched (stock headers + wrapper, patched codec
# framework whose Info.plist lists the applied patches under DewChromiumPatches — the engine logs them at startup).
# Needs: ~100 GB disk, Xcode + Metal toolchain (`xcodebuild -downloadComponent MetalToolchain`), several hours.
# NOTE: the app must run Chromium with --disable-field-trial-config.
#
# --branch B: which CEF branch to build (default 8127):
#   8127: CEF 158.0.3 (commit 8c29be2), Chromium 158.0.8127.18: the release engine since the move to 158.
#         Tree ../cef-chromium-build-158 next to the main checkout, patches docs/engine-cef-patches/*.patch. The tree
#         is checked out at exactly that commit, so it matches the stock dist (headers, wrapper) from the CEF CDN
#         (scripts/bootstrap-cef.sh --stock). A dev build repoints ThirdParty/cef/current at its dist.
#   8078: CEF 156.0.15 (commit cf671c0), Chromium 156.0.8078.80, the release engine before. Tree
#         ../cef-chromium-build-156, patches docs/engine-cef-patches/8078/*.patch (the 156 set as of the move; see its
#         README). Its dists keep their 156 names, and no build of it repoints ThirdParty/cef/current: to try one,
#         point a worktree's own ThirdParty/cef/current at it.
#   (The 154 set, --branch 8037, was removed when every pending patch joined the 156 release engine, 2026-11-11.)
#   The official release engine follows scripts/bootstrap-cef.sh's CEF_VERSION and docs/engine-cef-patches/*.patch.
#
# --official: the same Chromium, codecs and patches built the way Chrome releases are (is_official_build=true: PGO with
#   the branch's Chrome profile, ThinLTO, symbol_level=1), in its own out dir (out/Official_GN_arm64) and dist
#   ThirdParty/cef/<dist>_codecs_patched_official, with the crash symbols (dSYMs) in the dist's symbols/ folder, outside
#   the framework, so never in the app. It never repoints ThirdParty/cef/current: dev builds and releases keep the dist
#   above. First downloads the PGO profiles Chrome's official build uses: the Chrome profile named in the tracked
#   chrome/build/mac-arm.pgo.txt and V8's builtins profiles, into the gitignored chrome/build/pgo_profiles/ and
#   v8/tools/builtins-pgo/profiles/. +~60 GB disk.
#   It builds from what the dev build set up (the CEF checkout, the stock dist) and stops if either is missing: it never
#   runs the checkout bootstrap (automate-git also regenerates the dev out dirs) or bootstrap-cef.sh (which repoints
#   ThirdParty/cef/current).
# Every dist records the exact source state it was built from (scripts/engine-source-state.py, 8–10 s):
# SOURCE-STATE.diff in the dist (HEAD of chromium/src and every nested repository, and their full diffs), its SHA-256 as
# DewSourceStateSHA256 in the framework's Info.plist. A listed patch that isn't in the tree stops the build; a
# changed file that no listed patch or CEF patch touches is a warning, and stops --official builds (a release engine
# must be fully accounted for). Dev builds take it once, after the build. --official also takes it before the build and
# stops if the tree changed meanwhile, and records every file the build compiled, git-ignored and generated ones
# included (scripts/engine-source-inputs.py, 31–34 s): SOURCE-INPUTS.sha256 in the dist, DewSourceInputsSHA256.
# Packaging an already-built official tree takes about 75 s in all (M4 Pro, 2026-10-30).
# --pending NAME (repeatable, 8127 only): also builds docs/engine-cef-patches/pending/NAME.patch, in name order with the
#   rest, as moving it to the top level would leave the list. A pending patch with exactly a top-level patch's name is an
#   update of it: it takes that patch's place, and the old version isn't applied. One with a top-level patch's number
#   under another name is refused, as the official engine build refuses it.
# CEF_BUILD_JOBS=N limits the build to N parallel jobs (autoninja -j N), e.g. 10 to keep a Mac in use responsive.
# CEF_SOURCE_BUILD_DIR=DIR builds from another tree than the branch's.
set -euo pipefail
ROOT="${0:A:h:h}"
OFFICIAL=0
BRANCH=8127
PENDING=()
usage() { echo "usage: ${0:t} [--branch 8127|8078] [--official] [--pending NAME]..." >&2; exit 2; }
while (( $# )); do
  case "$1" in
    --official) OFFICIAL=1 ;;
    --branch) (( $# >= 2 )) || usage; BRANCH="$2"; shift ;;
    --pending) (( $# >= 2 )) || usage; PENDING+=("${2%.patch}"); shift ;;
    *) usage ;;
  esac
  shift
done
# Per branch: the CEF version of its stock dist, the CEF commit to check out, the source tree's folder next to the
# main checkout, and its patches.
case "$BRANCH" in
  8127) CEF_VERSION=158.0.3+g8c29be2+chromium-158.0.8127.18; CEF_COMMIT=8c29be240971eebee960ac92114d3efccb5780ff
        TREE=cef-chromium-build-158; PATCH_DIR="$ROOT/docs/engine-cef-patches" ;;
  8078) CEF_VERSION=156.0.15+gcf671c0+chromium-156.0.8078.80; CEF_COMMIT=cf671c072925b27823a61181152f4f288e8e4306
        TREE=cef-chromium-build-156; PATCH_DIR="$ROOT/docs/engine-cef-patches/8078" ;;
  *) echo "unknown CEF branch $BRANCH (8127: Chromium 158, 8078: Chromium 156)" >&2; exit 2 ;;
esac
# The source build sits next to the main checkout (worktrees resolve to it too), unless CEF_SOURCE_BUILD_DIR says otherwise.
MAIN_ROOT="$(git -C "$ROOT" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" && MAIN_ROOT="${MAIN_ROOT:h}" || MAIN_ROOT="$ROOT"
WORK="${CEF_SOURCE_BUILD_DIR:-${MAIN_ROOT:h}/$TREE}"
SRC="$WORK/src/chromium/src"
STOCK="$ROOT/ThirdParty/cef/cef_binary_${CEF_VERSION}_macosarm64"
DEST="${STOCK}_codecs_patched"
OUT=out/Release_GN_arm64
if (( OFFICIAL )); then DEST="${DEST}_official"; OUT=out/Official_GN_arm64; fi
if (( OFFICIAL )); then
  for need in "$SRC/cef/tools/gn_args.py" "$WORK/src/depot_tools/autoninja" "$STOCK/include/cef_app.h" \
              "$STOCK/build/libcef_dll_wrapper/libcef_dll_wrapper.a"; do
    [[ -e "$need" ]] || { echo "--official needs $need; run ${0:t} without --official (the dev build) first" >&2; exit 2; }
  done
else
  mkdir -p "$WORK"
  [[ -f "$WORK/automate-git.py" ]] || curl -fsSL -o "$WORK/automate-git.py" https://raw.githubusercontent.com/chromiumembedded/cef/$BRANCH/tools/automate/automate-git.py
  export GN_DEFINES="is_official_build=false is_debug=false proprietary_codecs=true ffmpeg_branding=Chrome symbol_level=0 blink_symbol_level=0 v8_symbol_level=0 treat_warnings_as_errors=false chrome_pgo_phase=0 dcheck_always_on=false"
  if [[ ! -d "$SRC/out/Release_GN_arm64" ]]; then
    (cd "$WORK" && nice -n 15 python3 automate-git.py --download-dir="$WORK/src" --branch=$BRANCH ${CEF_COMMIT:+--checkout=$CEF_COMMIT} \
       --arm64-build --no-debug-build --build-target=cefsimple --no-chromium-history --no-distrib-docs --no-distrib-symbols --no-distrib-archive --build-log-file) || true
  fi
fi
export PATH="$WORK/src/depot_tools:$PATH"
# The patch list: every top-level patch, and each --pending one in its name's place (an update instead of the top-level
# patch of its name), in name order.
typeset -A LISTED
for p in "$PATCH_DIR"/*.patch(N); do LISTED[${p:t}]=$p; done
for name in "${PENDING[@]}"; do
  [[ "$BRANCH" == 8127 ]] || { echo "--pending is for the 8127 patches" >&2; exit 2; }
  p="$PATCH_DIR/pending/$name.patch"
  [[ -f "$p" ]] || { echo "no $p" >&2; exit 2; }
  if [[ -n "${LISTED[${p:t}]:-}" ]]; then
    echo "pending/${p:t} updates the top-level ${p:t}: building the update, not the old version"
  else
    same=("$PATCH_DIR"/${name%%-*}-*.patch(N))
    (( $#same )) && { echo "pending/${p:t} has the number of top-level ${same[1]:t} under another name" >&2; exit 2; }
  fi
  LISTED[${p:t}]=$p
done
PATCH_FILES=(); for name in ${(o)${(k)LISTED}}; do PATCH_FILES+=("${LISTED[$name]}"); done
PATCHES=("${(@)${(@)PATCH_FILES:t}%.patch}")
MODE=(); (( OFFICIAL )) && MODE=(--official)
# Patches may stack (a later one edits lines an earlier one added), so whether one is "already applied" can't be told
# patch by patch. engine-source-state.py replays the list in order on a temp copy of the files as they were before
# Dew's patches and says how many of them the tree's files hold exactly (--applied-count); the rest go on in order,
# and the tree must then hold the whole list (--patches-only). It exits 1 when the files match no point of the list,
# 2 when the list itself is broken (a patch doesn't replay) or has a form the check refuses.
K=$(python3 "$ROOT/scripts/engine-source-state.py" "$SRC" --applied-count "${PATCH_FILES[@]}") && COUNTED=0 || COUNTED=$?
WHY="the tree's patched files aren't at any point of the patch list"
(( COUNTED == 2 )) && WHY="the patch list doesn't replay, or has a form the check refuses"
if (( COUNTED == 0 )); then
  (( K )) && echo "already applied: the first $K of ${#PATCH_FILES} patches"
  for p in "${(@)PATCH_FILES[K+1,-1]}"; do
    (cd "$SRC" && git apply -p1 "$p") && echo "applied ${p:t}"
  done
  python3 "$ROOT/scripts/engine-source-state.py" "$SRC" --patches-only "${MODE[@]}" "${PATCH_FILES[@]}" ||
    { echo "patch does not apply: the tree doesn't hold the patch list once the rest went on (see above)" >&2; exit 3; }
elif (( OFFICIAL )); then
  echo "patch does not apply: $WHY (see above)" >&2; exit 3
else
  # A dev tree with other changes in the patched files: each patch as before stacking was allowed, with a warning.
  echo "WARNING: $WHY (see above); applying each patch that applies" >&2
  for p in "${PATCH_FILES[@]}"; do
    if (cd "$SRC" && git apply --check -p1 "$p" 2>/dev/null); then
      (cd "$SRC" && git apply -p1 "$p") && echo "applied ${p:t}"
    elif (cd "$SRC" && git apply --check --reverse -p1 "$p" 2>/dev/null); then
      echo "already applied ${p:t}"
    else
      echo "patch does not apply: $p" >&2; exit 3
    fi
  done
fi
STATE="$(mktemp -d "${TMPDIR:-/tmp}/engine-source-state.XXXXXX")"
trap 'rm -rf "$STATE"' EXIT
source_state() {   # $1: record file
  python3 "$ROOT/scripts/engine-source-state.py" "$SRC" "${MODE[@]}" --record "$1" "${PATCH_FILES[@]}"
}
if (( OFFICIAL )); then
  source_state "$STATE/before.diff" || { echo "not building: the source tree isn't accounted for (above)" >&2; exit 3; }
fi
if (( OFFICIAL )); then
  # The profiles gclient's checkout_pgo_profiles hooks would fetch, for this platform only. A profile missing for the
  # branch fails here (official builds need it).
  (cd "$SRC" && python3 tools/update_pgo_profiles.py --target=mac-arm update --gs-url-base=chromium-optimization-profiles/pgo_profiles)
  (cd "$SRC" && python3 v8/tools/builtins-pgo/download_profiles.py download --depot-tools third_party/depot_tools --check-v8-revision --quiet)
  # CEF's own args for a Release build (cef/tools/gn_args.py; for official builds it adds
  # disable_fieldtrial_testing_config, a no-op for Dew, which passes --disable-field-trial-config) with the dev
  # build's codecs. symbol_level=1: function names and line tables, inlined frames included, enough to symbolicate crashes.
  ARGS="$(cd "$SRC/cef/tools" && GN_OUT_CONFIGS=Release_GN_arm64 CEF_ENABLE_ARM64=1 \
    GN_DEFINES="is_official_build=true is_debug=false proprietary_codecs=true ffmpeg_branding=Chrome symbol_level=1 treat_warnings_as_errors=false dcheck_always_on=false" \
    python3 -c 'import gn_args; print(gn_args.GetConfigFileContents(gn_args.GetAllPlatformConfigs({}, quiet=True)["Release_GN_arm64"]))')"
  if [[ "$(grep -v '^#' "$SRC/$OUT/args.gn" 2>/dev/null)" != "$ARGS" ]]; then
    mkdir -p "$SRC/$OUT" && print -r -- "$ARGS" > "$SRC/$OUT/args.gn"
    (cd "$SRC" && gn gen "$OUT")
  fi
fi
(cd "$SRC" && nice -n 15 autoninja ${CEF_BUILD_JOBS:+-j$CEF_BUILD_JOBS} -C "$OUT" cefsimple)
source_state "$STATE/after.diff" || { echo "not packaging: the source tree isn't accounted for (above)" >&2; exit 3; }
if (( OFFICIAL )); then
  cmp -s "$STATE/before.diff" "$STATE/after.diff" || { echo "not packaging: the source tree changed during the build" >&2; exit 3; }
  python3 "$ROOT/scripts/engine-source-inputs.py" "$SRC" "$OUT" "Chromium Embedded Framework.framework" \
    --record "$STATE/inputs.sha256" --official || { echo "not packaging: couldn't record what the build compiled" >&2; exit 3; }
fi
(( OFFICIAL )) || [[ -f "$STOCK/build/libcef_dll_wrapper/libcef_dll_wrapper.a" ]] ||
  "$ROOT/scripts/bootstrap-cef.sh" --stock "$CEF_VERSION"   # official: checked above
rm -rf "$DEST"; mkdir -p "$DEST/Release/Chromium Embedded Framework.framework" "$DEST/build/libcef_dll_wrapper"
rsync -a --exclude build --exclude Release --exclude Debug --exclude tests/rpspike "$STOCK/" "$DEST/"
rsync -a "$SRC/$OUT/Chromium Embedded Framework.framework/Versions/A/" "$DEST/Release/Chromium Embedded Framework.framework/"
FRAMEWORK="$DEST/Release/Chromium Embedded Framework.framework"
strip -x "$FRAMEWORK/Chromium Embedded Framework"
if (( OFFICIAL )); then
  # The official link writes each binary's dSYM (dsymutil on the unstripped link) before it strips the binary
  # (enable_dsyms / enable_stripping). Keep the ones for what the app embeds, checked against the shipped binaries.
  mkdir -p "$DEST/symbols"
  for bin in "$FRAMEWORK/Chromium Embedded Framework" "$FRAMEWORK"/Libraries/*.dylib(N); do
    dsym="$SRC/$OUT/${bin:t}.dSYM"
    [[ -d "$dsym" ]] || { echo "no dSYM for ${bin:t} in $OUT" >&2; exit 4; }
    [[ "$(dwarfdump --uuid "$bin" | awk '{print $2}')" == "$(dwarfdump --uuid "$dsym" | awk '{print $2}')" ]] || {
      echo "the dSYM in $OUT isn't ${bin:t}'s (UUIDs differ)" >&2; exit 4; }
    rsync -a "$dsym" "$DEST/symbols/"
  done
fi
cp "$STOCK/build/libcef_dll_wrapper/libcef_dll_wrapper.a" "$DEST/build/libcef_dll_wrapper/"
PLIST="$FRAMEWORK/Resources/Info.plist"
# The engine's labels are Dew<Name> (DewEngineInfo.h, the release scripts). They go first, so a framework packaged
# again never keeps an old value.
for name in ChromiumPatches SourceStateSHA256 SourceInputsSHA256 EngineBuild PGOProfile; do
  /usr/libexec/PlistBuddy -c "Delete :Dew$name" "$PLIST" 2>/dev/null || true
done
/usr/libexec/PlistBuddy -c "Add :DewChromiumPatches array" "$PLIST"
for i in {1..${#PATCHES}}; do /usr/libexec/PlistBuddy -c "Add :DewChromiumPatches:$((i - 1)) string ${PATCHES[$i]}" "$PLIST"; done
cp "$STATE/after.diff" "$DEST/SOURCE-STATE.diff"
/usr/libexec/PlistBuddy -c "Add :DewSourceStateSHA256 string $(shasum -a 256 "$DEST/SOURCE-STATE.diff" | cut -d' ' -f1)" "$PLIST"
if (( OFFICIAL )); then
  cp "$STATE/inputs.sha256" "$DEST/SOURCE-INPUTS.sha256"
  /usr/libexec/PlistBuddy -c "Add :DewSourceInputsSHA256 string $(shasum -a 256 "$DEST/SOURCE-INPUTS.sha256" | cut -d' ' -f1)" "$PLIST"
fi
if (( OFFICIAL )); then
  /usr/libexec/PlistBuddy -c "Add :DewEngineBuild string official" "$PLIST"
  /usr/libexec/PlistBuddy -c "Add :DewPGOProfile string $(<"$SRC/chrome/build/mac-arm.pgo.txt")" "$PLIST"
  echo "Official codec CEF ready (patches: ${PATCHES[*]:-none}): $DEST, crash symbols in $DEST/symbols"
  echo "ThirdParty/cef/current is unchanged; to try it, point a worktree's own ThirdParty/cef/current at the dist."
  exit 0
fi
if [[ "$BRANCH" != 8127 ]]; then
  echo "Codec CEF ready (patches: ${PATCHES[*]:-none}): $DEST"
  echo "ThirdParty/cef/current is unchanged; to try it, point a worktree's own ThirdParty/cef/current at the dist."
  exit 0
fi
ln -sfn "$DEST" "$ROOT/ThirdParty/cef/current"
echo "Codec CEF ready (patches: ${PATCHES[*]:-none}): $DEST"
