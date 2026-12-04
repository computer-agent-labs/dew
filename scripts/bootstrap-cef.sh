#!/bin/zsh
# Fetch (or adopt) a CEF binary distribution and build libcef_dll_wrapper.a.
# Usage: scripts/bootstrap-cef.sh                   # the engine to use (below), linked as ThirdParty/cef/current
#        scripts/bootstrap-cef.sh --engine stock    # CEF's stock build from CEF's CDN, without Dew's Chromium patches
#                                                   # (DEW_ENGINE=stock does the same)
#        scripts/bootstrap-cef.sh --engine published  # the engine Config/public-engine pins, and fail if it pins none
#        scripts/bootstrap-cef.sh --dist DIR        # use a custom CEF distribution (e.g. one you built from source)
#        scripts/bootstrap-cef.sh --stock VER       # download a CEF version's stock build (e.g.
#          156.0.15+gcf671c0+chromium-156.0.8078.80) into ThirdParty/cef and build its wrapper; ThirdParty/cef/current is
#          left alone (scripts/build-codec-cef.sh takes its headers and wrapper)
# Which engine, with no option: a source-built dist in ThirdParty/cef (scripts/build-codec-cef.sh's _codecs_patched,
# then _codecs), else the engine Config/public-engine pins (a Dew release's engine with Dew's Chromium patches, from this
# repository's releases, its SHA-256 checked; refused on a mismatch), else CEF's stock build. HACKING.md, "Dew's
# Chromium patches", says what each one means.
# Release tooling reads the CEF_VERSION line below to pick the release engine: keep its form.
set -euo pipefail
ROOT="${0:A:h:h}"
CEF_VERSION="158.0.3+g8c29be2+chromium-158.0.8127.18"
CEF_DIST_NAME="cef_binary_${CEF_VERSION}_macosarm64"
CEF_DIR="$ROOT/ThirdParty/cef"
mkdir -p "$CEF_DIR" "$ROOT/ThirdParty/downloads"

# Downloads and unpacks the stock dist $1 (a dist name) into $CEF_DIR unless it's there.
# A version CEF hasn't marked stable yet is on the CDN only as <name>_beta.tar.bz2, which unpacks to <name>_beta/
# (158.0.3 on 2026-11-17; 156.0.15 is stable). The stable name is tried first and the beta one only when the CDN has
# no stable file (404). The folder always gets the plain name, which build-codec-cef.sh and the publisher's release
# engine (<name>_codecs_patched_official) build on.
download_stock() {
  local name="$1"
  [[ -d "$CEF_DIR/$name" ]] && return 0
  local archive="$ROOT/ThirdParty/downloads/${name}.tar.bz2"
  if [[ ! -f "$archive" ]]; then
    local channel url code
    for channel in "" _beta; do
      url="https://cef-builds.spotifycdn.com/${name//+/%2B}${channel}.tar.bz2"
      echo "Downloading $url"
      if code="$(curl -fL --retry 3 -o "$archive.part" -w '%{http_code}' "$url")"; then
        mv "$archive.part" "$archive"
        break
      fi
      rm -f "$archive.part"
      [[ "$code" == 404 && -z "$channel" ]] || { echo "couldn't download $url (HTTP ${code:-none})" >&2; exit 1; }
    done
  fi
  tar -xjf "$archive" -C "$CEF_DIR"
  [[ -d "$CEF_DIR/$name" ]] || mv "$CEF_DIR/${name}_beta" "$CEF_DIR/$name"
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

# The pinned engine (Config/public-engine), unpacked once into ThirdParty/cef/published/<uuid>/<dist>: prints that dist's
# path, or nothing when the pin names no engine for this CEF_VERSION (why on stderr). A download whose SHA-256 isn't the
# pinned one is deleted and refused.
pin() { sed -n "s/^$1=//p" "$ROOT/Config/public-engine" 2>/dev/null | head -1; }
published_engine() {
  local url="$(pin url)" sha="$(pin sha256)" dist="$(pin dist)" uuid="$(pin uuid)" version="$(pin cef_version)"
  if [[ -z "$url" ]]; then
    echo "Config/public-engine pins no engine yet" >&2; return 0
  fi
  if [[ -z "$sha" || -z "$dist" || -z "$uuid" ]]; then
    echo "Config/public-engine is incomplete (url, sha256, dist and uuid are all needed)" >&2; exit 1
  fi
  # They name paths under ThirdParty: only their own forms, so nothing in the pin can reach outside it.
  if [[ ! "$uuid" =~ '^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$' ]] ||
     [[ "$dist" != cef_binary_* || "$dist" == */* || "$dist" == *..* ]] ||
     [[ ! "$sha" =~ '^[0-9a-f]{64}$' ]] ||
     [[ ! "${url:t}" =~ '^[A-Za-z0-9][A-Za-z0-9._+-]*$' || "${url:t}" == *..* ]]; then
    echo "Config/public-engine is malformed: uuid must be a UUID, dist a cef_binary_* folder name, sha256 64 hex" \
      "digits and the url end in a plain file name" >&2
    exit 1
  fi
  if [[ "$version" != "$CEF_VERSION" ]]; then
    echo "Config/public-engine pins an engine for CEF $version; this checkout builds with CEF $CEF_VERSION" >&2; return 0
  fi
  local dest="$CEF_DIR/published/$uuid"
  if [[ "$(cat "$dest/$dist/.dew-engine-sha256" 2>/dev/null)" != "$sha" ]]; then
    local archive="$ROOT/ThirdParty/downloads/${url:t}"
    if [[ ! -f "$archive" ]]; then
      echo "Downloading $url" >&2
      curl -fL --retry 3 -o "$archive.part" "$url" >&2 || {
        rm -f "$archive.part"
        echo "couldn't download the pinned engine; DEW_ENGINE=stock make bootstrap takes CEF's stock build instead" >&2
        exit 1
      }
      mv "$archive.part" "$archive"
    fi
    local got="$(shasum -a 256 "$archive" | cut -d' ' -f1)"
    if [[ "$got" != "$sha" ]]; then
      rm -f "$archive"
      echo "refusing $url: its SHA-256 is $got, Config/public-engine pins $sha (the download is deleted)" >&2
      exit 1
    fi
    rm -rf "$dest" "$dest.part"; mkdir -p "$dest.part"
    tar -xzf "$archive" -C "$dest.part" >&2
    [[ -d "$dest.part/$dist" ]] || { echo "the pinned engine has no $dist folder" >&2; exit 1; }
    print -r -- "$sha" > "$dest.part/$dist/.dew-engine-sha256"
    mv "$dest.part" "$dest"
  fi
  print -r -- "$dest/$dist"
}

ENGINE="${DEW_ENGINE:-auto}"
DIST=""
while (( $# )); do
  case "$1" in
    --stock)
      STOCK_NAME="cef_binary_${2:?CEF version}_macosarm64"
      download_stock "$STOCK_NAME"
      build_wrapper "$CEF_DIR/$STOCK_NAME"
      exit 0 ;;
    --dist)
      # An absolute path: ThirdParty/cef/current links to it, and a relative one would resolve from ThirdParty/cef.
      DIST="${${2:?dist dir}:A}"
      [[ -d "$DIST" ]] || { echo "no CEF distribution at $DIST" >&2; exit 1; }
      shift ;;
    --engine) ENGINE="${2:?auto, published or stock}"; shift ;;
    *) echo "usage: ${0:t} [--engine auto|published|stock] [--dist DIR] | --stock VERSION" >&2; exit 2 ;;
  esac
  shift
done
[[ "$ENGINE" == (auto|published|stock) ]] || { echo "DEW_ENGINE / --engine is auto, published or stock, not $ENGINE" >&2; exit 2; }

# A source-built dist (scripts/build-codec-cef.sh): the patched proprietary-codec build, else the older unpatched codec
# build. Only with no option: --engine published and --engine stock mean that engine.
CODEC_DIST="$CEF_DIR/${CEF_DIST_NAME}_codecs"
PATCHED_DIST="${CODEC_DIST}_patched"
if [[ -z "$DIST" && "$ENGINE" == auto && -d "$PATCHED_DIST" ]]; then DIST="$PATCHED_DIST"; fi
if [[ -z "$DIST" && "$ENGINE" == auto && -d "$CODEC_DIST" ]]; then DIST="$CODEC_DIST"; fi
if [[ -z "$DIST" && "$ENGINE" != stock ]]; then
  DIST="$(published_engine)" || exit 1   # a refused or failed download stops here, never falls back to stock
  if [[ -z "$DIST" && "$ENGINE" == published ]]; then
    echo "--engine published: there is no pinned engine to use" >&2; exit 1
  fi
  [[ -n "$DIST" ]] && echo "Engine: Dew's release engine $(pin uuid), with its Chromium patches"
fi
if [[ -z "$DIST" ]]; then
  DIST="$CEF_DIR/$CEF_DIST_NAME"
  download_stock "$CEF_DIST_NAME"
  echo "Engine: CEF's stock build, without Dew's Chromium patches (HACKING.md, \"Dew's Chromium patches\")"
fi

ln -sfn "$DIST" "$CEF_DIR/current"
echo "CEF: $(readlink "$CEF_DIR/current")"

build_wrapper "$CEF_DIR/current"
