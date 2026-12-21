#!/bin/zsh
# Builds CEF from source with proprietary codecs (H.264/AAC/HEVC) and the Dew Chromium patches (applied
# idempotently), and packages it as ThirdParty/cef/<dist>_codecs_patched (stock headers + wrapper, patched codec
# framework whose Info.plist lists the applied patches under DewChromiumPatches — the engine logs them at startup).
# Needs: ~100 GB disk, Xcode + Metal toolchain (`xcodebuild -downloadComponent MetalToolchain`), several hours.
# NOTE: the app must run Chromium with --disable-field-trial-config.
#
# --branch B: which CEF branch to build (default 8127):
#   8127: CEF 158.0.7 (commit 8900448), Chromium 158.0.8127.108: the release engine since the move to 158 (158.0.3,
#         Chromium 158.0.8127.18, until the security refit of 2026-12-08).
#         Tree ../cef-chromium-build-158 next to the main checkout, patches docs/engine-cef-patches/*.patch. The tree
#         is checked out at exactly that commit, so it matches the stock dist (headers, wrapper) from the CEF CDN
#         (scripts/bootstrap-cef.sh --stock). A dev build repoints ThirdParty/cef/current at its dist.
#   (The 156 set, --branch 8078, the release engine before the move to 158, is no longer in this tree, nor this
#   script's 8078 mode. The 154 set, --branch 8037, was removed on 2026-11-11.)
#   The official release engine follows scripts/bootstrap-cef.sh's CEF_VERSION and docs/engine-cef-patches/*.patch.
#
# --arch arm64|x64: which Mac the engine runs on (default arm64). x64 (Intel) is cross-compiled from the same tree and
#   patches, in out dirs of its own (out/Release_GN_x64, out/Official_GN_x64) with their own build state, args.gn and
#   ThinLTO cache, from the stock cef_binary_<version>_macosx64 dist (its headers, and its libcef_dll_wrapper.a built for
#   x86_64), into dists named for it (…_macosx64_codecs_patched[_official]). Building one arch never touches the other's
#   out dir or dist. Only an arm64 dev build repoints ThirdParty/cef/current; an x64 one repoints
#   ThirdParty/cef/current-x86_64. scripts/universal-cef.py makes a universal dist from the two official ones.
#
# --official: the same Chromium, codecs and patches built the way Chrome releases are (is_official_build=true: PGO with
#   the branch's Chrome profile, ThinLTO, symbol_level=1), in its own out dir (out/Official_GN_<arm64|x64>) and dist
#   ThirdParty/cef/<dist>_codecs_patched_official, with the crash symbols (dSYMs) in the dist's symbols/ folder, outside
#   the framework, so never in the app. It never repoints ThirdParty/cef/current: dev builds and releases keep the dist
#   above. First downloads the PGO profiles Chrome's official build uses: the Chrome profiles named in the tracked
#   chrome/build/mac-arm.pgo.txt (arm64) and mac.pgo.txt (x64) and V8's builtins profiles, into the gitignored
#   chrome/build/pgo_profiles/ and v8/tools/builtins-pgo/profiles/. Both arches' Chrome profiles, whichever arch builds:
#   Chromium's updater deletes a profile unused for 2 days whenever it downloads another, and a profile downloaded again
#   is a new file to every compile that uses it, which would rebuild the other arch's out dir from scratch. So every
#   profile already there is marked used first (its access time, as the updater marks one; never its mtime). +~60 GB
#   disk per arch.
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
# --print-build-settings (--official only): prints, as JSON, what the build would hand GN and ninja and builds nothing:
#   {"gnArgs": the out dir's args.gn as write_args writes it, "target": what autoninja builds}. A long-lived out dir
#   whose args.gn holds other args, or that built another target, is one to build from scratch.
# Two official builds at once, one per arch in the same tree (--official only):
#   --pgo-only fetches the PGO profiles (both arches' Chrome profiles and V8's) and stops: one fetch for both builds.
#   --no-pgo-fetch skips that fetch, and stops if this arch's Chrome profile isn't there.
#   --link-lock FILE builds everything the framework's link takes first, then waits for FILE's lock (flock, held until
#     the build ends) before the rest: the links, which take the most memory, never run side by side. Building the
#     link's inputs alone is only a head start (scripts/engine-link-inputs.py): if it fails, the full build does it.
# CEF_SOURCE_BUILD_DIR=DIR builds from another tree than the branch's.
set -euo pipefail
ROOT="${0:A:h:h}"
OFFICIAL=0
BRANCH=8127
PENDING=()
ARCH=arm64
PRINT_SETTINGS=0
PGO_ONLY=0
PGO_FETCH=1
LINK_LOCK=
TARGET=cefsimple
usage() {
  echo "usage: ${0:t} [--branch 8127] [--arch arm64|x64] [--official [--print-build-settings | --pgo-only |" \
       "[--no-pgo-fetch] [--link-lock FILE]]] [--pending NAME]..." >&2
  exit 2
}
while (( $# )); do
  case "$1" in
    --official) OFFICIAL=1 ;;
    --print-build-settings) PRINT_SETTINGS=1 ;;
    --pgo-only) PGO_ONLY=1 ;;
    --no-pgo-fetch) PGO_FETCH=0 ;;
    --link-lock) (( $# >= 2 )) || usage; LINK_LOCK="$2"; shift ;;
    --branch) (( $# >= 2 )) || usage; BRANCH="$2"; shift ;;
    --arch) (( $# >= 2 )) || usage; ARCH="$2"; shift ;;
    --pending) (( $# >= 2 )) || usage; PENDING+=("${2%.patch}"); shift ;;
    *) usage ;;
  esac
  shift
done
if (( ! OFFICIAL )) && { (( PRINT_SETTINGS || PGO_ONLY || ! PGO_FETCH )) || [[ -n "$LINK_LOCK" ]]; }; then
  echo "--print-build-settings, --pgo-only, --no-pgo-fetch and --link-lock are for --official builds" >&2; exit 2
fi
# Per arch: CEF's name for the platform (in its dists' names), the GN cpu (in the out dirs' names), Chrome's PGO target
# (chrome/build/<target>.pgo.txt), the Mach-O arch every built binary must be, and the ThirdParty/cef link a dev build
# repoints.
case "$ARCH" in
  arm64) CEF_PLATFORM=macosarm64 GN_CPU=arm64 PGO_TARGET=mac-arm MACHO_ARCH=arm64 CURRENT=current CEF_ENABLE=CEF_ENABLE_ARM64 ;;
  x64) CEF_PLATFORM=macosx64 GN_CPU=x64 PGO_TARGET=mac MACHO_ARCH=x86_64 CURRENT=current-x86_64 CEF_ENABLE=CEF_ENABLE_AMD64 ;;
  *) echo "unknown --arch $ARCH: arm64 or x64" >&2; exit 2 ;;
esac
# Per branch: the CEF version of its stock dist, the CEF commit to check out, the source tree's folder next to the
# main checkout, and its patches.
case "$BRANCH" in
  8127) CEF_VERSION=158.0.7+g8900448+chromium-158.0.8127.108; CEF_COMMIT=89004482e7003e635a6178275ac8c294c1512103
        TREE=cef-chromium-build-158; PATCH_DIR="$ROOT/docs/engine-cef-patches" ;;
  *) echo "unknown CEF branch $BRANCH: only branch 8127 is supported; the 156 set is no longer in this tree" >&2; exit 2 ;;
esac
# The run's scratch files. A command whose status matters never runs inside `$(...)` here, mktemp included: suspended
# and resumed while it runs (Ctrl-Z then fg, or kill -STOP then -CONT), zsh 5.9 reports a command substitution as
# exiting with the stop or continue signal's number (on macOS, 19 when the whole build is suspended), though its output
# is right. Such a command writes to a file here instead, and `$(<file)`, which runs nothing, reads it back. The folder
# goes on exit, and on Ctrl-C, TERM or HUP: their traps remove it themselves, since zsh runs the EXIT trap for a signal
# only when its trap calls exit, and can skip it even then while the script is inside a function. A set -e failure
# inside a function can skip the EXIT trap too, so the functions below exit by name where a step can fail.
STATE="${TMPDIR:-/tmp}/build-codec-cef.$$.$RANDOM"
mkdir -m 700 "$STATE"
trap 'rm -rf "$STATE"' EXIT
trap 'rm -rf "$STATE"; exit 130' INT; trap 'rm -rf "$STATE"; exit 143' TERM; trap 'rm -rf "$STATE"; exit 129' HUP
# The source build sits next to the main checkout (worktrees resolve to it too), unless CEF_SOURCE_BUILD_DIR says otherwise.
if git -C "$ROOT" rev-parse --path-format=absolute --git-common-dir >| "$STATE/git-common-dir" 2>/dev/null; then
  MAIN_ROOT="$(<"$STATE/git-common-dir")"; MAIN_ROOT="${MAIN_ROOT:h}"
else
  MAIN_ROOT="$ROOT"
fi
WORK="${CEF_SOURCE_BUILD_DIR:-${MAIN_ROOT:h}/$TREE}"
SRC="$WORK/src/chromium/src"
STOCK="$ROOT/ThirdParty/cef/cef_binary_${CEF_VERSION}_${CEF_PLATFORM}"
DEST="${STOCK}_codecs_patched"
OUT=out/Release_GN_$GN_CPU
if (( OFFICIAL )); then DEST="${DEST}_official"; OUT=out/Official_GN_$GN_CPU; fi
# The GN defines of each build: CEF's own args for a Release build of this arch (cef/tools/gn_args.py) take them. Official:
# the dev build's codecs, built the way Chrome releases are (for official builds gn_args.py adds
# disable_fieldtrial_testing_config, a no-op for Dew, which passes --disable-field-trial-config). symbol_level=1: function
# names and line tables, inlined frames included, enough to symbolicate crashes.
DEV_DEFINES="is_official_build=false is_debug=false proprietary_codecs=true ffmpeg_branding=Chrome symbol_level=0 blink_symbol_level=0 v8_symbol_level=0 treat_warnings_as_errors=false chrome_pgo_phase=0 dcheck_always_on=false"
OFFICIAL_DEFINES="is_official_build=true is_debug=false proprietary_codecs=true ffmpeg_branding=Chrome symbol_level=1 treat_warnings_as_errors=false dcheck_always_on=false"
# CEF's own args for a Release build of this arch (cef/tools/gn_args.py) with the given GN defines. CEF makes a config
# for another arch than the Mac's only when asked (CEF_ENABLE_AMD64, CEF_ENABLE_ARM64): x64 is a cross-compile here.
cef_args() {   # $1: GN defines
  (cd "$SRC/cef/tools" && env GN_OUT_CONFIGS=Release_GN_$GN_CPU $CEF_ENABLE=1 GN_DEFINES="$1" \
    python3 -c 'import gn_args, sys; print(gn_args.GetConfigFileContents(gn_args.GetAllPlatformConfigs({}, quiet=True)[sys.argv[1]]))' \
    "Release_GN_$GN_CPU") || exit $?
}
if (( PRINT_SETTINGS )); then
  [[ -e "$SRC/cef/tools/gn_args.py" ]] || { echo "--print-build-settings needs $SRC/cef/tools/gn_args.py" >&2; exit 2; }
  export PATH="$WORK/src/depot_tools:$PATH"   # the python3 the build runs gn_args.py with
  cef_args "$OFFICIAL_DEFINES" >| "$STATE/args"
  [[ -s "$STATE/args" ]] || { echo "CEF's gn_args.py gave no args for Release_GN_$GN_CPU" >&2; exit 2; }
  /usr/bin/python3 -I -c 'import json, sys; print(json.dumps({"gnArgs": open(sys.argv[1]).read().rstrip("\n"), "target": sys.argv[2]}))' \
    "$STATE/args" "$TARGET"
  exit 0
fi
if (( OFFICIAL )); then
  for need in "$SRC/cef/tools/gn_args.py" "$WORK/src/depot_tools/autoninja" "$STOCK/include/cef_app.h" \
              "$STOCK/build/libcef_dll_wrapper/libcef_dll_wrapper.a"; do
    [[ -e "$need" ]] || { echo "--official needs $need; run ${0:t} without --official (the dev build) first" >&2; exit 2; }
  done
else
  [[ "$ARCH" == arm64 || -f "$STOCK/build/libcef_dll_wrapper/libcef_dll_wrapper.a" ]] || {
    echo "an x64 build needs the stock dist $STOCK with its libcef_dll_wrapper.a built for x86_64" >&2; exit 2; }
  mkdir -p "$WORK"
  [[ -f "$WORK/automate-git.py" ]] || curl -fsSL -o "$WORK/automate-git.py" https://raw.githubusercontent.com/chromiumembedded/cef/$BRANCH/tools/automate/automate-git.py
  export GN_DEFINES="$DEV_DEFINES"
  # The checkout (once): automate-git makes the tree and its arm64 out dirs. An x64 dev out dir gets its args below.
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
# 2 when the list itself is broken (a patch doesn't replay) or has a form the check refuses. Its count goes through a
# file (see STATE above): in `$(...)`, a build suspended during the check read as a tree at no point of the list.
python3 "$ROOT/scripts/engine-source-state.py" "$SRC" --applied-count "${PATCH_FILES[@]}" >| "$STATE/applied-count" &&
  COUNTED=0 || COUNTED=$?
K="$(<"$STATE/applied-count")"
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
write_args() {   # $1: the args; gn gen only when they changed, so an unchanged out dir keeps its build state
  [[ -n "$1" ]] || { echo "CEF's gn_args.py gave no args for Release_GN_$GN_CPU" >&2; exit 2; }
  if [[ "$(grep -v '^#' "$SRC/$OUT/args.gn" 2>/dev/null)" != "$1" ]]; then
    mkdir -p "$SRC/$OUT" && print -r -- "$1" >| "$SRC/$OUT/args.gn" && (cd "$SRC" && gn gen "$OUT") || exit $?
  fi
}
source_state() {   # $1: record file
  python3 "$ROOT/scripts/engine-source-state.py" "$SRC" "${MODE[@]}" --record "$1" "${PATCH_FILES[@]}"
}
if (( OFFICIAL && ! PGO_ONLY )); then
  source_state "$STATE/before.diff" || { echo "not building: the source tree isn't accounted for (above)" >&2; exit 3; }
fi
if (( OFFICIAL && ! PGO_FETCH )); then
  # Fetched already (--pgo-only, for both arches' builds at once): this arch's Chrome profile must be there.
  profile="$(<"$SRC/chrome/build/$PGO_TARGET.pgo.txt")"
  [[ -f "$SRC/chrome/build/pgo_profiles/$profile" ]] || {
    echo "--no-pgo-fetch: the Chrome profile $profile isn't in chrome/build/pgo_profiles (run --pgo-only first)" >&2; exit 2; }
elif (( OFFICIAL )); then
  # The profiles gclient's checkout_pgo_profiles hooks would fetch, for both Mac arches whichever builds (see the top). A
  # profile missing for the branch fails here (official builds need it). One already there is only marked used: its
  # mtime, which siso reads, stays. Each is marked used before any download: one arch's new profile would otherwise delete
  # the other arch's while it is unused for 2 days, before the loop got to marking it.
  for profile in "$SRC"/chrome/build/pgo_profiles/*.profdata(N); do touch -a "$profile"; done
  for target in mac-arm mac; do
    (cd "$SRC" && python3 tools/update_pgo_profiles.py --target=$target update --gs-url-base=chromium-optimization-profiles/pgo_profiles)
  done
  (cd "$SRC" && python3 v8/tools/builtins-pgo/download_profiles.py download --depot-tools third_party/depot_tools --check-v8-revision --quiet)
fi
if (( PGO_ONLY )); then
  echo "PGO profiles ready"
  exit 0
fi
if (( OFFICIAL )); then
  # (Through a file first, as STATE above says: set -e stops on its failure, never on one inside another command's
  # arguments.)
  cef_args "$OFFICIAL_DEFINES" >| "$STATE/args"
  write_args "$(<"$STATE/args")"
elif [[ "$ARCH" != arm64 ]]; then
  cef_args "$DEV_DEFINES" >| "$STATE/args"
  write_args "$(<"$STATE/args")"   # arm64's dev args are automate-git's, as they always were
fi
if [[ -n "$LINK_LOCK" ]]; then
  # The framework's link takes its inputs (every object and library, the bundle's resources) from a phony target made
  # from its own build line. The manifest is regenerated first, so that line is the one this build links with.
  (cd "$SRC" && nice -n 15 autoninja ${CEF_BUILD_JOBS:+-j$CEF_BUILD_JOBS} -C "$OUT" build.ninja) || exit $?
  if python3 "$ROOT/scripts/engine-link-inputs.py" "$SRC/$OUT" >| "$SRC/$OUT/dew-link-inputs.ninja"; then
    (cd "$SRC" && nice -n 15 autoninja ${CEF_BUILD_JOBS:+-j$CEF_BUILD_JOBS} -C "$OUT" -f dew-link-inputs.ninja \
      dew_framework_link_inputs) || echo "WARNING: building the link's inputs alone failed; the full build does it"
  else
    echo "WARNING: couldn't read the framework's link inputs; the full build compiles them"
  fi
  rm -f "$SRC/$OUT/dew-link-inputs.ninja"
  zmodload zsh/system
  : >> "$LINK_LOCK"
  echo "$(date -u +%T) waiting for the link lock $LINK_LOCK"
  zsystem flock -f LINK_FD "$LINK_LOCK" || { echo "couldn't take the link lock $LINK_LOCK" >&2; exit 2; }
  echo "$(date -u +%T) took the link lock"
fi
(cd "$SRC" && nice -n 15 autoninja ${CEF_BUILD_JOBS:+-j$CEF_BUILD_JOBS} -C "$OUT" $TARGET)
if [[ -n "$LINK_LOCK" ]]; then
  zsystem flock -u $LINK_FD
  echo "$(date -u +%T) released the link lock"
fi
source_state "$STATE/after.diff" || { echo "not packaging: the source tree isn't accounted for (above)" >&2; exit 3; }
if (( OFFICIAL )); then
  cmp -s "$STATE/before.diff" "$STATE/after.diff" || { echo "not packaging: the source tree changed during the build" >&2; exit 3; }
  python3 "$ROOT/scripts/engine-source-inputs.py" "$SRC" "$OUT" "Chromium Embedded Framework.framework" \
    --record "$STATE/inputs.sha256" --official || { echo "not packaging: couldn't record what the build compiled" >&2; exit 3; }
fi
(( OFFICIAL )) || [[ -f "$STOCK/build/libcef_dll_wrapper/libcef_dll_wrapper.a" ]] ||
  "$ROOT/scripts/bootstrap-cef.sh" --stock "$CEF_VERSION"   # official and x64: checked above
# Every binary the dist takes from the out dir, and the stock wrapper, is this arch's, and only this arch's.
for bin in "$SRC/$OUT/Chromium Embedded Framework.framework/Versions/A/Chromium Embedded Framework" \
           "$SRC/$OUT/Chromium Embedded Framework.framework/Versions/A/Libraries"/*.dylib(N) \
           "$STOCK/build/libcef_dll_wrapper/libcef_dll_wrapper.a"; do
  [[ "$(lipo -archs "$bin" 2>/dev/null)" == "$MACHO_ARCH" ]] || {
    echo "${bin:t} is $(lipo -archs "$bin" 2>/dev/null || echo 'not Mach-O'), not $MACHO_ARCH alone ($bin)" >&2; exit 4; }
done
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
  /usr/libexec/PlistBuddy -c "Add :DewPGOProfile string $(<"$SRC/chrome/build/$PGO_TARGET.pgo.txt")" "$PLIST"
  echo "Official codec CEF ready (patches: ${PATCHES[*]:-none}): $DEST, crash symbols in $DEST/symbols"
  echo "ThirdParty/cef/$CURRENT is unchanged; to try it, point a worktree's own ThirdParty/cef/$CURRENT at the dist."
  exit 0
fi
ln -sfn "$DEST" "$ROOT/ThirdParty/cef/$CURRENT"
echo "Codec CEF ready (patches: ${PATCHES[*]:-none}): $DEST"
