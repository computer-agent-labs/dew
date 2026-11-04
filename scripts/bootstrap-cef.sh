#!/bin/zsh
# Fetch (or adopt) a CEF binary distribution and build libcef_dll_wrapper.a.
# Usage: scripts/bootstrap-cef.sh                # download pinned Spotify CDN build
#        scripts/bootstrap-cef.sh --dist DIR     # use a custom CEF distribution (e.g. proprietary-codec build)
#        scripts/bootstrap-cef.sh --stock VER    # download another CEF version's stock build (e.g.
#          156.0.15+gcf671c0+chromium-156.0.8078.80) into ThirdParty/cef and build its wrapper; ThirdParty/cef/current is
#          left alone (scripts/build-codec-cef.sh --branch takes its headers and wrapper)
# Release tooling reads the CEF_VERSION line below to pick the release engine: keep its form.
set -euo pipefail
ROOT="${0:A:h:h}"
CEF_VERSION="154.0.28+g564dd6c+chromium-154.0.8037.58"
CEF_DIST_NAME="cef_binary_${CEF_VERSION}_macosarm64"
CEF_DIR="$ROOT/ThirdParty/cef"
mkdir -p "$CEF_DIR" "$ROOT/ThirdParty/downloads"

# Downloads and unpacks the stock dist $1 (a dist name) into $CEF_DIR unless it's there.
download_stock() {
  local name="$1"
  [[ -d "$CEF_DIR/$name" ]] && return 0
  local archive="$ROOT/ThirdParty/downloads/${name}.tar.bz2"
  if [[ ! -f "$archive" ]]; then
    local url="https://cef-builds.spotifycdn.com/${name//+/%2B}.tar.bz2"
    echo "Downloading $url"
    curl -fL --retry 3 -o "$archive.part" "$url" && mv "$archive.part" "$archive"
  fi
  tar -xjf "$archive" -C "$CEF_DIR"
}

# Builds the dist $1's libcef_dll_wrapper.a unless it's there (FORCE_WRAPPER=1 rebuilds it).
build_wrapper() {
  local dist="$1"
  local wrapper="$dist/build/libcef_dll_wrapper/libcef_dll_wrapper.a"
  if [[ ! -f "$wrapper" || "${FORCE_WRAPPER:-0}" == "1" ]]; then
    command -v cmake >/dev/null || brew install cmake ninja
    mkdir -p "$dist/build"
    (cd "$dist/build" && cmake -G Ninja -DPROJECT_ARCH=arm64 -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_DEPLOYMENT_TARGET=15.0 .. >/dev/null && ninja libcef_dll_wrapper)
  fi
  ls -la "$wrapper"
}

if [[ "${1:-}" == "--stock" ]]; then
  STOCK_NAME="cef_binary_${2:?CEF version}_macosarm64"
  download_stock "$STOCK_NAME"
  build_wrapper "$CEF_DIR/$STOCK_NAME"
  exit 0
fi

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
  download_stock "$CEF_DIST_NAME"
fi

ln -sfn "$DIST" "$CEF_DIR/current"
echo "CEF: $(readlink "$CEF_DIR/current")"

build_wrapper "$CEF_DIR/current"
