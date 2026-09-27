#!/bin/zsh
# Fetch (or adopt) a CEF binary distribution and build libcef_dll_wrapper.a.
# Usage: scripts/bootstrap-cef.sh            # download pinned Spotify CDN build
#        scripts/bootstrap-cef.sh --dist DIR  # use a custom CEF distribution (e.g. proprietary-codec build)
set -euo pipefail
ROOT="${0:A:h:h}"
CEF_VERSION="154.0.28+g564dd6c+chromium-154.0.8037.58"
CEF_DIST_NAME="cef_binary_${CEF_VERSION}_macosarm64"
CEF_DIR="$ROOT/ThirdParty/cef"
mkdir -p "$CEF_DIR" "$ROOT/ThirdParty/downloads"

DIST=""
# Default dist: the patched proprietary-codec build if present (scripts/build-codec-cef.sh: codecs plus
# docs/engine-cef-patches), else the older unpatched codec build, else the pinned stock build.
CODEC_DIST="$CEF_DIR/${CEF_DIST_NAME}_codecs"
PATCHED_DIST="${CODEC_DIST}_patched"
if [[ "${1:-}" == "--dist" ]]; then DIST="${2:?dist dir}"; fi

if [[ -z "$DIST" && -d "$PATCHED_DIST" ]]; then DIST="$PATCHED_DIST"; fi
if [[ -z "$DIST" && -d "$CODEC_DIST" ]]; then DIST="$CODEC_DIST"; fi
if [[ -z "$DIST" ]]; then
  DIST="$CEF_DIR/$CEF_DIST_NAME"
  if [[ ! -d "$DIST" ]]; then
    ARCHIVE="$ROOT/ThirdParty/downloads/${CEF_DIST_NAME}.tar.bz2"
    if [[ ! -f "$ARCHIVE" ]]; then
      URL="https://cef-builds.spotifycdn.com/${CEF_DIST_NAME//+/%2B}.tar.bz2"
      echo "Downloading $URL"
      curl -fL --retry 3 -o "$ARCHIVE.part" "$URL" && mv "$ARCHIVE.part" "$ARCHIVE"
    fi
    tar -xjf "$ARCHIVE" -C "$CEF_DIR"
  fi
fi

ln -sfn "$DIST" "$CEF_DIR/current"
echo "CEF: $(readlink "$CEF_DIR/current")"

WRAPPER="$CEF_DIR/current/build/libcef_dll_wrapper/libcef_dll_wrapper.a"
if [[ ! -f "$WRAPPER" || "${FORCE_WRAPPER:-0}" == "1" ]]; then
  command -v cmake >/dev/null || brew install cmake ninja
  mkdir -p "$CEF_DIR/current/build"
  (cd "$CEF_DIR/current/build" && cmake -G Ninja -DPROJECT_ARCH=arm64 -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_DEPLOYMENT_TARGET=15.0 .. >/dev/null && ninja libcef_dll_wrapper)
fi
ls -la "$WRAPPER"
