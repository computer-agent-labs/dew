# Contributing to Dew

Thanks for helping. This page is what you need to build Dew, test a change and send it.

## Setup

You need:
- a Mac with Apple silicon. Dew runs on macOS 15 or later, but building it needs Xcode 27 (Xcode 26.6's Swift
  compiler crashes on DewCore), which is known to work on macOS 26.6 and later. Check with `xcodebuild -version`;
- Homebrew (`make` installs `xcodegen`, `cmake` and `ninja` with it when they're missing);
- Node.js (`brew install node`): `scripts/dev-app.sh` and `make try` run the mock backend with it, and the E2E tests
  their fixture server;
- Python 3, for `make lint`, the test selector and the build's acknowledgements step.

On a clean checkout:

```
make          # fetches CEF, builds libcef_dll_wrapper.a, generates the project, builds the Debug app
make try      # opens it as this checkout's own instance (below)
```

`make` runs three steps you can also run on their own:
- `make bootstrap` (`scripts/bootstrap-cef.sh`): picks a CEF build into `ThirdParty/cef` (git-ignored) and builds
  `libcef_dll_wrapper.a`. It downloads the pinned stock CEF from CEF's CDN unless you have a source-built one there.
- `make gen`: `xcodegen generate`. `Dew.xcodeproj` is generated from `project.yml` and not committed: change
  `project.yml`, never the project.
- `make build`: `xcodebuild` into `build/DerivedData`, then a check that nothing in the app links SwiftUI.

`make CONFIG=Release build` builds Release, what ships, which leaves the test harness out.

### Dew's Chromium patches

Dew carries a set of Chromium patches (one-tab browser windows, popups in the page, extension UI without Chrome's
toolbar, downloads, passkeys and more). The stock CEF that `make` downloads doesn't have them. The app still runs, and
the engine turns off or falls back from what a missing patch provides, but some features won't work or behave
differently, and one is a crash: without patch 0001, a second tab that Chrome itself creates in a window (an
extension's `chrome.tabs.create`, say) can crash the app. The app's log names the patches its CEF has at startup.

`scripts/build-codec-cef.sh` builds CEF from source with the patches and with proprietary codecs (H.264, AAC). It
needs about 100 GB of disk and several hours the first time; its header lists the options.

### Signing and the bundle id

Local builds are signed ad hoc. To keep macOS permissions (camera, microphone, screen recording, local network) across
rebuilds, name a code-signing identity from `security find-identity -v -p codesigning` in `Config/signing.local`
(git-ignored).

To keep a development copy apart from an installed Dew (its own data folder, settings, permissions and saved
windows; no Keychain, no updates), give it another bundle id in the git-ignored `Config/identity.local.xcconfig`:

```
DEW_BUNDLE_ID = com.dewbrowser.macos.dev
```

`Config/App.xcconfig` lists what changes for such a copy.

## Running the app

`scripts/dev-app.sh` (`make try` builds first, then runs it) opens this checkout's build as an instance of its own:
a profile in `build/dev-app/<name>`, a mock Dew backend on a free port (`scripts/mock-dew`), and a session signed in to
a demo account. Nothing reaches a real account or server, and the mock keeps its data in memory, so each start is a
fresh demo account.

```
scripts/dev-app.sh                  # start (or bring back) the default instance
scripts/dev-app.sh --name second    # another instance of the same checkout
scripts/dev-app.sh --signed-out     # start signed out, for sign-in flows
scripts/dev-app.sh --reset          # start from an empty profile
scripts/dev-app.sh stop             # quit it; status and list show what's running
```

The script's header lists every option. Removing the checkout, or `make clean`, removes its instances.

To launch a build by hand, go through LaunchServices (`open -n`); a directly executed app makes Chromium treat its
window as occluded:

```
open -n build/DerivedData/Build/Products/Debug/Dew.app --args --use-mock-keychain --user-data-dir=/tmp/dew-try
```

Without `--user-data-dir` the build uses the installed app's data in `~/Library/Application Support/Dew`. Other launch
switches are in `Sources/DewApp/Boot/LaunchOptions.swift` (`--mock-engine` runs the UI without Chromium, for example);
unknown switches pass through to Chromium.

## Layout

| Path | Contents |
|---|---|
| `Sources/DewCore` | Models, GRDB persistence, use cases, commands, search, sidebar rules, the design system, the engine contract (`Engine/EngineContract.swift`) and `MockBrowserEngine`. No CEF. |
| `Sources/DewEngine` | The CEF embedding (Objective-C++): windows, popups, permissions, downloads, Picture in Picture, extensions. |
| `Sources/Helper` | CEF's helper processes, including the renderer bridge (`window.dew`). |
| `Sources/DewApp` | The app: windows, sidebar, top bar, command bar, mini-windows, settings, passwords, import, the `dew` socket and commands (`Control/`), and the E2E runner (`Testing/`). |
| `Sources/DewCLI`, `Sources/DewShared` | The `dew` command line tool and the wire format it shares with the app. |
| `Sources/DewSync` | Live sync's Convex client, a framework the app loads only when sync starts. |
| `Sources/DewUpdates` | Updates, through Sparkle. |
| `Tests/` | Unit tests (`DewCoreTests`, `DewEngineTests`), E2E tests and fixtures (pages, a probe MV3 extension), engine fixtures. |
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
| The scripts' own tests | `python3 -m unittest discover -s scripts/tests` |

### Unit tests

`make test` runs only the unit test classes your change can break, and everything when it can't tell. The change is
everything since the merge-base of `HEAD` with `origin/main`: commits, staged, unstaged and untracked files. Its first
line says which mode ran and why. `make test UNIT_BASE=<commit>` picks another base; `UNIT_ALL=1` runs everything and
wins over it. `scripts/unit-tests-for-change.py <base> [<head>]` shows what would run, file by file, and why; the
rules are at its top.

Run the full suite before you send a change that touches shared code (models, persistence, startup, sync) or that
you think is risky. A selective run never counts as the full one.

When you write tests:
- Test behaviour that can break: state, routing, saves, migrations, sync, sign-ins, privacy, formats and races, and
  what a bug fix changed.
- Extend before you add: put a row or an assertion in the test or table that already covers the area.
- Test at the lowest layer that fails without your change.
- Skip what the compiler guarantees, and pins on incidental copy, constants or call order.
- Keep data, sign-in, privacy, engine and regression guards. If you remove one, say what still covers it.
- A logic fix starts with the fewest tests that fail on `main`. A purely visual fix comes with before and after
  screenshots instead.
- No real waits against fakes: use a controlled clock or completion.
- Rules about the source text (a forbidden API, a required comment) go in `scripts/lint.py`, not in unit tests.

### E2E tests

E2E tests drive the real app on screen, with the real engine, against local fixture pages. A spec is a suite and a
glob of test names: `engine`, `ui`, `cmd` and others (the header of `scripts/run-e2e.sh` lists them).

```
scripts/run-e2e.sh "ui/sidebar*"            # build, then the matching ui tests
scripts/run-e2e.sh "ui/sidebar*" --no-build # use the existing build
```

- A comma separates specs, so a glob stops at the first comma in a test's name: end it with `*` before that comma.
- `DEW_E2E_BACKGROUND=1` runs the app without ever bringing it to the front, on another desktop, so you can keep
  working. Tests tagged `.foreground` (real key presses, focus checks) don't run in that mode; they show as `ENV`, which
  isn't a pass.
- Results, screenshots and logs go to `artifacts/e2e/`.
- Add or update a spec when your change has an on-screen behaviour worth pinning. Prefer driving the command or action
  a key or click reaches over the key itself, so the test doesn't need the foreground.

## Design

When you change anything people see (components, screens, copy, motion), match what's already there. Reuse the
existing components rather than adding new ones: the shared values and styles are in `Sources/DewCore/DesignSystem`,
the shared views in `Sources/DewApp/UI`. Keep the words short and plain.
Show UI changes in light and dark, with before and after screenshots.

## Code style

- Swift 6 with two-space indentation. Follow the style of the file you're in, and don't reformat code you didn't
  change.
- The UI is AppKit and Core Animation. No SwiftUI: `make lint` rejects the import and `make build` rejects a binary
  that links it.
- `make lint` holds the other source rules (tooltips, pointer-action marks and more); the top of `scripts/lint.py`
  explains each.
- Edit `project.yml`, not the generated Xcode project. Avoid regenerating or reformatting files beyond your change.
- User-facing words are short and plain: few words, no em dash, no ellipsis on a label or button.

## Sending a change

1. Branch from `main` and keep the branch to one change.
2. Build, run `make test`, and run the E2E specs that cover what you changed. Try UI changes in `scripts/dev-app.sh`.
3. Open a pull request against `main`:
   - The title says what changed, in the user's terms.
   - The body says what changed and why, and what you weighed. Add screenshots (light and dark) for visible changes.
4. Keep the history readable: squash fixups before review ends.

By sending a change you agree that it is licensed under the Mozilla Public License 2.0, as the rest of Dew is
([`LICENSE`](LICENSE)), and changes to Dew's files stay under it. Code you bring from elsewhere keeps its own licence:
name it in the pull request, and add its notice under `Licenses/`.
