# Dew

Dew is a macOS browser on Chromium (CEF 154, Chrome-style browsers), with Chrome extensions working out of the box. The app is native Swift 6 (AppKit and Core Animation, no SwiftUI: docs/app-ui.md) and targets macOS 15 or later on Apple silicon.

## Build and run

On a clean checkout:

```
make          # installs xcodegen/cmake/ninja via Homebrew if missing, fetches CEF 154, builds the Debug app
make try      # launches it with a throwaway profile in /tmp/dew-try
```

`make` breaks down into three steps:
- `scripts/bootstrap-cef.sh`: picks a CEF build, then builds `libcef_dll_wrapper.a`. It prefers, in order:
  1. `ThirdParty/cef/…_codecs_patched` (local source build with H.264/AAC and the Dew Chromium patches);
  2. `…_codecs`;
  3. the pinned stock CEF download.
- `xcodegen generate`.
- `xcodebuild … build`.

The app lands at `build/DerivedData/Build/Products/Debug/Dew.app`. `make CONFIG=Release` builds Release instead.

**Name and signing:**
- The app is called **Dew** in the menu bar, the Dock and macOS privacy lists. Change it in one place: `DEW_APP_NAME` in `project.yml`.
- The bundle id is `com.dewbrowser.macos` (Apple team Computer Agent Labs, `KCPV2SWSWP`) and the executable name `Dew`; CEF finds its helpers by the executable's name. A checkout can give its builds another bundle id in the git-ignored `Config/identity.local.xcconfig` (`DEW_BUNDLE_ID = com.dewbrowser.macos.dev`). Such a copy has its own data folder, settings, macOS permissions and saved windows, never uses the Keychain and never updates (`Config/App.xcconfig` lists what changes).
- Local builds are signed ad hoc unless `Config/signing.local` (not committed) names a code-signing identity (`security find-identity -v -p codesigning`). With a stable identity, macOS keeps camera, microphone, screen-recording and local-network permissions across rebuilds.

**Patched, codec-enabled CEF.** `scripts/build-codec-cef.sh` rebuilds CEF 154 from source (about 4 h the first time):
- with proprietary codecs (H.264/AAC);
- with the patches in `docs/engine-cef-patches/`.

Without the patch, a second tab that Chrome itself creates while an earlier one is open (e.g. an extension's `chrome.tabs.create`) crashes the app. The engine logs a warning at startup when the patch is missing.

**An isolated dev instance.** `scripts/dev-app.sh` (or `make try`) launches this checkout's build with its own profile
in `build/dev-app/<name>` and its own mock Dew backend on a free port, signed in to a demo account
(`demo@example.com`, Pro). Each checkout gets its own instance, so they never share data, sessions or
ports, and nothing reaches the production backend:
- it never activates itself (`--no-activate`), so a scripted run doesn't take your focus, and a Debug build's windows
  open on the last desktop that isn't the one in use (`--dev-space`: only the placement; full screen needs
  `--this-desktop`. Its menus, Picture in Picture, and anything that opens while you're on that desktop, show as in any
  copy); `--this-desktop` opens it behind the app in front on the desktop in use instead (`make try` does), and
  `--foreground` opens it in front, as when you open the app yourself;
- `--name N` starts another instance of the same checkout, with its own profile and mock;
- a signed-in copy opens past Dew's setup (its demo account's folder says setup is finished); `--setup` shows setup
  to a signed-in copy, `--signed-out` starts without a session (on setup), `--reset` starts from an empty profile;
- `--real-profile` opens it on a snapshot of this Mac's real Dew profile instead (`scripts/profile-snapshot.sh`: your
  workspaces, pages, applets and settings), signed out of Dew so it never syncs. It only opens a build with a dev bundle
  id (`Config/identity.local.xcconfig`), so the copy gets its own Dock tile and dev icon, and the Dock names it
  "Dew <Feature> (Dev)" after the checkout folder (`--title T` for other words). Tips (the tour and the hints) are off
  in such a copy, as in every automated run: `-- --hints` after the options turns them on;
- `scripts/dev-app.sh stop [--all] [--purge]`, `status` and `list` manage them.

Instances go with the checkout, their settings included (`--settings-in-profile` keeps them in the profile folder
instead of `~/Library/Preferences`): removing the worktree or `make clean` deletes them.

The mock keeps its data in memory, so each start is a fresh demo account with an empty sync.

**Launching by hand.** Always launch through LaunchServices (`open -n`), or Chromium treats the window as occluded:

```
open -n "build/DerivedData/Build/Products/Debug/Dew.app" --args --use-mock-keychain --user-data-dir=/tmp/dew-try
```

The flags:
- `--use-mock-keychain` avoids the Keychain prompt for Chromium's cookie encryption. Unsigned dev builds need it.
- Without `--user-data-dir`, data lives in `~/Library/Application Support/Dew`, the installed app's data
  (`Dew (<bundle id>)` for a build with another bundle id).
- Other flags are in `Sources/DewApp/Boot/LaunchOptions.swift`:
  - `--reset-state`;
  - `--load-extension=<dir>`;
  - `--mock-engine`: UI without Chromium;
  - `--engine-harness`: bare engine window.
- The test harness's switches (`--e2e…`, `--ui-…`, `--engine-harness`) work in Debug and ReleaseE2E builds only.
  Release, what ships, leaves the harness out (`Sources/DewApp/Testing`); `make build E2E=off` builds Debug the same
  way, the quick check that product code names none of it.
- Unknown `--switches` pass through to Chromium.

## The `dew` command line tool

`dew` drives a running Dew: pages, workspaces, commands, settings, shortcuts, page input and screenshots, with the app
in the background. To start using it, turn on Settings › AI › "Allow agents" (dev instances
have it on), then press Install under it, or run `Dew.app/Contents/Helpers/dew install`. Add the
PATH line it gives you if it gives one.

```
dew --profile build/dev-app/default status                                  # a dev instance (scripts/dev-app.sh)
dew open example.com --wait && dew elements && dew click @1 && dew screenshot
dew help
```

## Tests

| What | Command |
|---|---|
| Unit tests, all (DewCore and DewEngine, ~4,200) | `make test` |
| Unit tests a change can break (see below) | `make test-changed BASE=origin/main` |
| Source-text rules: no system tooltips, every pointer handler's `// Pointer action:` mark (Python, no build; `make test` runs it first) | `make lint` |
| Real-engine E2E: engine, ui, relaunch/quit, stress, repro | `scripts/run-e2e.sh all` |
| Command-bar suite (passwords, extensions, import) | `scripts/run-e2e.sh cmd` |
| Engine self-tests | `Tests/Fixtures/engine/run-selftest.sh <suites> <outdir>` |
| Native caret and accessibility geometry | `Tests/Fixtures/engine/run-selftest.sh textinput /tmp/dew-textinput --force-renderer-accessibility` |
| macOS SMS code bubble under the caret | `scripts/run-e2e.sh "ui/one-time code bubble*"` |
| Performance (ReleaseE2E: Release with the test harness, 3 cold launches) | `scripts/run-perf.sh` |
| ReleaseE2E differs from Release (what ships) only by the test harness's condition | `make check-configs` |
| Real-world scale (25 workspaces / 1,131 pages, 22 heavy live web apps; needs network) | `scripts/run-perf.sh --realworld` |

E2E and perf runs drive the real app on screen. They need Node.js for the fixture server (`scripts/fixture-server.mjs`). Results go to `artifacts/e2e/` and `artifacts/perf/`.

### Unit tests for a change

`make test` runs only the unit tests your change can break, and everything when it can't tell. The change is your
commits, staged, unstaged and untracked files since the base: the net diff, plus every file one of those commits
touched, so a file changed and changed back still runs its tests. Its first line says which mode ran and why.

- The base: `UNIT_BASE=<commit>` when given, else the merge-base of HEAD with `origin/main` (`main` in a checkout with
  no origin). It runs everything when HEAD is on main or the checkout has the main branch out (an empty change never
  runs nothing), when neither ref is there, and in a checkout whose origin is a folder (its main can be hundreds of commits old).
- The full suite: `make test UNIT_ALL=1`. It wins over `UNIT_BASE`: it is the explicit ask for the full run
  (`UNIT_ALL=0` is ignored). Ask for it before a merge when the change is
  shared or risky, or when asked. A selective run never counts as unit-green.
- `make test-changed BASE=<commit>` is the same as `make test UNIT_BASE=<commit>`. `UNIT_HEAD=<commit>` (`HEAD=` there)
  doesn't narrow it to a range of commits: it must be the commit you have out, or the run is all of them.
- To see what it would run for any range, and why, file by file: `scripts/unit-tests-for-change.py <base> [<head>]`;
  the base a plain `make test` would use: `scripts/unit-tests-for-change.py --default-base`.

A DewCore file runs the tests named after it (`FooTests` for `Foo.swift`), the tests that name what it declares, the
same two for each DewCore file that uses it (one step: `SiteMatching.swift` runs `LeftoverPagesTests`), and the tests in
its folder; a test file runs every class it declares; `Sources/DewEngine` runs DewEngineTests. Files no unit
test compiles (the app, `dew`, Helper, docs, E2E, scripts) run only the tests that read them, or nothing: the source
scans read every `.swift` under `Sources/`, and every class in `Tests/DewCoreTests/Help` reads `Resources/Help`. When
nothing applies, the scheme still builds and the run says "no unit tests apply".

It runs everything when it can't tell: shared code (DewShared; DewCore's Model, Persistence, Runtime, Engine, UseCases,
Services, Shell, DesignSystem, Commands/Registry, Settings and Context, CommandEnvironment; any file 20 or more DewCore
files use), a new, deleted or renamed file inside a unit target, a DewCore file no test maps to, test support
(fixtures the unit tests read included), a test that reads repository files the selector doesn't list, the project,
Makefile, Config and the selector, a base it can't resolve, and any path it doesn't know. A run that selected classes
fails if it ran none of them, or if a selected class didn't run all its tests ("Not Run" counts as not run; an `XCTSkip`
skip counts as run). Green is the FAIL lines, never the exit code. The rules are at the
top of `scripts/unit-tests-for-change.py`; its tests: `python3 -m unittest discover -s scripts/tests`.

## Layout

| Path | Contents |
|---|---|
| `Sources/DewCore` | Models, GRDB persistence, ported use cases, commands, search, sidebar rules, the engine contract (`Engine/EngineContract.swift`) and `MockBrowserEngine`. No CEF. |
| `Sources/DewEngine` | CEF embedding (ObjC++): ghost-window reparenting, popups, permissions, downloads, PiP, extensions management. |
| `Sources/Helper` | CEF sub-process helpers (renderer bridge, `window.dew`). |
| `Sources/DewApp` | App shell: main window, sidebar and drag engine, top bar, command bar, modals, mini-windows, extensions UI, passwords, import, onboarding, the `dew` socket and commands (`Control/`), E2E runner (`Testing/`). |
| `Sources/DewCLI`, `Sources/DewShared` | The `dew` command line tool and the wire format it shares with the app. |
| `Tests/` | Unit tests, E2E fixtures (pages, probe MV3 extension), engine fixtures. |
