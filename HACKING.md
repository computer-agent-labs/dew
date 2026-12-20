# Hacking on Dew

How to build Dew, run it and test a change. What we take from contributors, and how to send it, is in
[`CONTRIBUTING.md`](CONTRIBUTING.md). Coding agents also read [`AGENTS.md`](AGENTS.md).

## Setup

You need:
- a Mac with Apple silicon. Dew runs on macOS 15 or later, but building it needs Xcode 27 (Xcode 26.6's Swift
  compiler crashes on DewCore), which is known to work on macOS 26.6 and later. Check with `xcodebuild -version`;
- Homebrew (`make` installs `xcodegen`, `cmake` and `ninja` with it when they're missing);
- Node.js (`brew install node`): `scripts/dev-app.sh` and `make try` run the stand-in Dew server with it, and the E2E
  tests the local server for their test pages;
- Python 3, for `make lint`, the test selector and the build's acknowledgements step.

On a clean checkout:

```
make          # fetches CEF, builds its wrapper library, generates the Xcode project, builds the Debug app
make try      # opens it as this checkout's own instance (below)
```

`make` runs three steps you can also run on their own:
- `make bootstrap` (`scripts/bootstrap-cef.sh`): puts a CEF build in `ThirdParty/cef` (git-ignored) and builds
  `libcef_dll_wrapper.a`, the C++ library Dew's code calls CEF through. CEF, the Chromium Embedded Framework, is the
  engine Dew shows pages with. Unless you've built one from source there, it downloads the engine a Dew release
  shipped, with Dew's patches (below).
- `make gen`: runs XcodeGen (`xcodegen generate`), which writes `Dew.xcodeproj` from `project.yml`. The project isn't
  committed: change `project.yml`, never the project.
- `make build`: `xcodebuild` into `build/DerivedData`, then a check that nothing in the app links SwiftUI.

`make CONFIG=Release build` builds the Release configuration, the one that ships; it leaves out the E2E test runner.

`ARCH=x86_64` builds Dew for Intel Macs, and `ARCH=universal` for both kinds of Mac, as releases ship it. Bootstrap
first: `make bootstrap ARCH=x86_64` links that arch's engine as `ThirdParty/cef/current-x86_64`. For universal it takes
the arm64 and x86_64 engines and makes one engine with both (`scripts/universal-cef.py`), linked as
`current-universal`. Then `make build ARCH=x86_64` builds into `build/DerivedData-x86_64`. Each arch has its own engine
link and its own DerivedData, so building one never replaces another. Plain `make` stays arm64.

### Dew's Chromium patches

Dew carries a set of Chromium patches (one-tab browser windows, popups in the page, extension UI without Chrome's
toolbar, downloads, passkeys and more), in `docs/engine-cef-patches/`. `make bootstrap` picks one of three engines:

- **Dew's release engine, by default.** The CEF build Dew's releases ship, with those patches, published as a release
  of this repository. `Config/public-engine` pins it by its address and SHA-256 (a fingerprint of the file). Bootstrap
  downloads it into `ThirdParty/downloads`, checks the SHA-256 and refuses the file if it doesn't match, then builds
  `libcef_dll_wrapper.a` from the sources inside it. It is exactly the engine the app ships, with the video and audio
  codecs below, without debug symbols.
  An engine is published only once every patch in it is in this repository. A security fix can ship in the app before
  its patch is made public, and until it is, the pin stays on the engine before it. So for a while the pinned engine can
  differ from the one in the latest app, but it never has a patch you can't read here. While `Config/public-engine` pins
  nothing, or pins an engine for another CEF version than `scripts/bootstrap-cef.sh` builds with, bootstrap says so and
  takes CEF's own build instead. It pins an engine for each chip, so `ARCH=x86_64` and `ARCH=universal` get Dew's engine
  too.
- **CEF's own build:** `DEW_ENGINE=stock make bootstrap` (or `scripts/bootstrap-cef.sh --engine stock`) downloads CEF
  as its project publishes it, from CEF's download server, without Dew's patches. The app still runs, and Dew turns off
  or works around what a missing patch provides, but some features won't work or behave differently, and one is a
  crash: without patch 0001, a second tab that Chrome itself creates in a window (an extension's `chrome.tabs.create`,
  say) can crash the app.
- **Your own build**, from source (below). Bootstrap prefers one in `ThirdParty/cef` over the download;
  `scripts/bootstrap-cef.sh --dist DIR` takes one from anywhere else, and `--engine published` takes the pinned engine
  even when you have your own.

The app's log names the patches its CEF has at startup.

`scripts/build-codec-cef.sh` builds CEF from source with the patches and with the video and audio codecs (H.264,
AAC) that Chromium's own builds leave out. It needs about 100 GB of disk and several hours the first time. Later builds
reuse its source tree and recompile only what new patches touch, usually in a few minutes; a new Chromium version starts
a new tree. Its header lists the options.

### Signing and the bundle id

Local builds are signed ad hoc, with no certificate, so macOS takes each rebuild for a new app and asks again for its
permissions (camera, microphone, screen recording, local network). To keep them across rebuilds, name a code-signing
identity from `security find-identity -v -p codesigning` in `Config/signing.local` (git-ignored).

Debug builds are a development copy, kept apart from an installed Dew (their own data folder, settings, permissions
and saved windows; no Keychain, no updates): their bundle id, the identifier macOS knows an app by, is
`com.dewbrowser.macos.dev`, where a release's is `com.dewbrowser.macos`. To build with another id, set it in the
git-ignored `Config/identity.local.xcconfig`:

```
DEW_BUNDLE_ID = com.example.dew
```

`Config/App.xcconfig` lists what changes for such a copy.

## Running the app

`scripts/dev-app.sh` (`make try` builds first, then runs it) opens this checkout's build as an instance of its own:
a profile (Chromium's word for a data folder) in `build/dev-app/<name>/profile`, a stand-in Dew server on a free port
(`scripts/mock-dew`), and a session signed in to a demo account. Nothing reaches a real account or server, and the
stand-in keeps its data in memory, so each start is a fresh demo account.

```
scripts/dev-app.sh                  # start (or bring back) the default instance
scripts/dev-app.sh --name second    # another instance of the same checkout
scripts/dev-app.sh --signed-out     # start signed out, for sign-in flows
scripts/dev-app.sh --reset          # delete this instance's profile and start from an empty one
scripts/dev-app.sh stop             # quit it; status and list show what's running
```

The script always starts the build on that instance's own profile, so it never opens your installed Dew's data folder,
and `--reset` deletes only `build/dev-app/<name>/profile`. The script's header lists every option. Removing the
checkout, or `make clean`, removes its instances.

To start a build by hand, open the app with `open -n` (a new instance, even when Dew is already running), not the
executable inside it (`Dew.app/Contents/MacOS/Dew`). Started directly, its window counts as hidden behind other
windows, so Chromium treats its pages as in the background: they can stop updating and their timers run less often.

```
open -n build/DerivedData/Build/Products/Debug/Dew.app --args --use-mock-keychain --user-data-dir=/tmp/dew-try
```

Started this way, the build uses the profile `--user-data-dir` names. Leave it out, and a build with the release bundle
id opens your installed Dew's data in `~/Library/Application Support/Dew` and can change it; one with its own bundle id
(above) uses `~/Library/Application Support/Dew (<bundle id>)`. `--use-mock-keychain` keeps Chromium out of your login
Keychain, which would otherwise ask for access. Other launch switches are in `Sources/DewApp/Boot/LaunchOptions.swift`
(`--mock-engine` runs the UI without Chromium, for example); unknown switches pass through to Chromium.

## Layout

| Path | Contents |
|---|---|
| `Sources/DewCore` | Models, persistence (GRDB, over SQLite), use cases, commands, search, sidebar rules, the design system, the engine contract (`Engine/EngineContract.swift`) and `MockBrowserEngine`. No CEF. |
| `Sources/DewEngine` | The CEF embedding (Objective-C++): windows, popups, permissions, downloads, Picture in Picture, extensions. |
| `Sources/Helper` | CEF's helper processes, which run the pages, including `window.dew`, the bridge Dew's own scripts in every page use to message the app. |
| `Sources/DewApp` | The app: windows, sidebar, top bar, command bar, mini-windows, settings, passwords, import, the socket and commands the `dew` tool drives (`Control/`), and the E2E runner (`Testing/`). |
| `Sources/DewCLI`, `Sources/DewShared` | The `dew` command line tool and the wire format it shares with the app. |
| `Sources/DewSync` | Live sync's client for Convex, the backend service it runs on: a framework the app loads only when sync starts. |
| `Sources/DewUpdates` | Updates, through Sparkle, the common macOS update framework. |
| `Tests/` | Unit tests (`DewCoreTests`, `DewEngineTests`), E2E tests and fixtures (test pages, a test Manifest V3 extension), the engine self-tests. |
| `scripts/` | Build, run and test scripts. |

## Tests

| What | Command |
|---|---|
| Unit tests your change can break | `make test` |
| Every unit test (DewCore and DewEngine) | `make test UNIT_ALL=1` |
| Source-text rules (no build; `make test` runs it first) | `make lint` |
| E2E specs | `scripts/run-e2e.sh "<suite>/<name glob>*"` |
| Engine self-tests | `Tests/Fixtures/engine/run-selftest.sh <suites> <outdir>` |
| Launch and scrolling performance | `scripts/run-perf.sh` |
| The scripts' own tests (CI runs them when a PR changes `scripts/`) | `python3 -m unittest discover -s scripts/tests` |

### Unit tests

`make test` runs only the unit test classes your change can break, and everything when it can't tell. The change is
everything since the merge-base of `HEAD` with `origin/main`: commits, staged, unstaged and untracked files. Once a
run of a clean checkout passes, the next `make test` starts from that commit instead, as long as `HEAD` still descends
from it and the merge-base hasn't moved, so a small fix after a passing run tests only the fix. After a rebase it starts
from the merge-base again. A test that failed once counts when a rerun on the same commit passes it: the next run on
that commit is just the classes that failed. Its first line says which mode ran, where it started, and why.
`make test UNIT_BASE=<commit>` picks another base; `UNIT_ALL=1` runs everything and wins over it.
`scripts/unit-tests-for-change.py` shows what `make test` would run, file by file, and why
(`scripts/unit-tests-for-change.py <base> [<head>]` from a base you choose); the rules are at its top.

Run the full suite before you send a change that touches shared code (models, persistence, startup, sync) or that
you think is risky. A selective run never counts as the full one.

When you write tests:
- Test behavior that can break: state, routing, saves, migrations, sync, sign-ins, privacy, formats and races, and
  what a bug fix changed.
- Extend before you add: put a row or an assertion in the test or table that already covers the area.
- Test at the lowest layer that fails without your change.
- Skip what the compiler guarantees, and pins on incidental copy, constants or call order.
- Keep data, sign-in, privacy, engine and regression guards. If you remove one, say what still covers it.
- A logic fix starts with the fewest tests that fail on `main`. A purely visual fix comes with before and after
  screenshots instead.
- Don't sleep in tests that use fakes: advance a clock the test controls, or wait for the work's own completion.
- Rules about the source text (a forbidden API, a required comment) go in `scripts/lint.py`, not in unit tests.
- Read a fixture or source file through `TestCheckout.file("Tests/…")`, never from `#filePath`: the tests find the
  checkout when they run (`DEW_TEST_CHECKOUT`, which `make test` sets, else the checkout the test bundle was built
  in, else the working folder's, else the project Xcode's scheme runs them from), so a build moved to another folder
  still finds its files.

### E2E tests

E2E tests drive the real app on screen, with the real engine, against local fixture pages. A spec is a suite and a
glob of test names: `engine`, `ui`, `cmd` and others (the header of `scripts/run-e2e.sh` lists them).

```
scripts/run-e2e.sh "ui/sidebar*"            # build, then the matching ui tests
scripts/run-e2e.sh "ui/sidebar*" --no-build # use the existing build
```

- A comma separates specs, so a glob stops at the first comma in a test's name: end it with `*` before that comma.
- `DEW_E2E_BACKGROUND=1` runs the app without ever bringing it to the front, on another desktop, so you can keep
  working. Tests tagged `.foreground` (real key presses, focus checks) don't run in that mode; they're reported as `ENV`
  (not run in this environment), which isn't a pass.
- Results, screenshots and logs go to `artifacts/e2e/`.
- Add or update a spec when your change has an on-screen behavior worth keeping. Where you can, have the test call the
  command or action a key or click triggers rather than press the key, so it can run in the background.

## Code style

- Swift 6 with two-space indentation. Follow the style of the file you're in, and don't reformat code you didn't
  change.
- The UI is AppKit and Core Animation. No SwiftUI: `make lint` rejects the import and `make build` rejects a binary
  that links it.
- `make lint` holds the other source rules (Dew's own tooltips, a comment naming the action on every click or drag
  handler, and more); the top of `scripts/lint.py` explains each.
- Edit `project.yml`, not the generated Xcode project. Avoid regenerating or reformatting files beyond your change.
- User-facing words are short and plain: few words, no em dash, no ellipsis on a label or button.
