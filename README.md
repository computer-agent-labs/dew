# Dew

Dew is a macOS browser on Chromium (CEF 154, Chrome-style browsers), with Chrome extensions working out of the box. The app is native Swift 6 (AppKit lifecycle and SwiftUI views) and targets macOS 15 or later on Apple silicon.

## Build and run

On a clean checkout:

```
make          # installs xcodegen/cmake/ninja via Homebrew if missing, fetches CEF 154, builds the Debug app
make try      # launches it with a throwaway profile in /tmp/dew-try
```

`make` breaks down into three steps:
- `scripts/bootstrap-cef.sh`: adopts `ThirdParty/cef/…_codecs` if present, otherwise downloads the pinned stock CEF build, then builds `libcef_dll_wrapper.a`.
- `xcodegen generate`.
- `xcodebuild … build`.

The app lands at `build/DerivedData/Build/Products/Debug/Dew.app`. `make CONFIG=Release` builds Release instead.

**Codecs.** The stock CEF has no H.264/AAC. `scripts/build-codec-cef.sh` rebuilds CEF from source with proprietary codecs (about 4 h). The bootstrap prefers that build when it's present.

**Launching by hand.** Always launch through LaunchServices (`open -n`), or Chromium treats the window as occluded:

```
open -n build/DerivedData/Build/Products/Debug/Dew.app --args --use-mock-keychain --user-data-dir=/tmp/dew-try
```

The flags:
- `--use-mock-keychain` avoids the Keychain prompt for Chromium's cookie encryption. Unsigned dev builds need it.
- Without `--user-data-dir`, data lives in `~/Library/Application Support/Dew`.
- Other flags are in `Sources/DewApp/Boot/LaunchOptions.swift`:
  - `--reset-state`;
  - `--load-extension=<dir>`;
  - `--mock-engine`: UI without Chromium;
  - `--engine-harness`: bare engine window.
- Unknown `--switches` pass through to Chromium.

## Tests

| What | Command |
|---|---|
| Unit tests (DewCore, ~690) | `make test` |
| Real-engine E2E: engine, ui, relaunch/quit, stress, repro | `scripts/run-e2e.sh all` |
| Command-bar suite (passwords, extensions, import) | `scripts/run-e2e.sh cmd` |
| Engine self-tests | `Tests/Fixtures/engine/run-selftest.sh <suites> <outdir>` |
| Performance (Release, 3 cold launches) | `scripts/run-perf.sh` |
| Real-world scale (25 workspaces / 1,131 pages, 22 heavy live web apps; needs network) | `scripts/run-perf.sh --realworld` |

E2E and perf runs drive the real app on screen. They need Node.js for the fixture server (`scripts/fixture-server.mjs`). Results go to `artifacts/e2e/` and `artifacts/perf/`.

## Layout

| Path | Contents |
|---|---|
| `Sources/DewCore` | Models, GRDB persistence, ported use cases, commands, search, sidebar rules, the engine contract (`Engine/EngineContract.swift`) and `MockBrowserEngine`. No CEF. |
| `Sources/DewEngine` | CEF embedding (ObjC++): ghost-window reparenting, popups, permissions, downloads, PiP, extensions management. |
| `Sources/Helper` | CEF sub-process helpers (renderer bridge, `window.dew`). |
| `Sources/DewApp` | App shell: main window, sidebar and drag engine, top bar, command bar, modals, mini-windows, extensions UI, passwords, import, onboarding, E2E runner (`Testing/`). |
| `Tests/` | Unit tests, E2E fixtures (pages, probe MV3 extension), engine fixtures. |
