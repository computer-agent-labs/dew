# Dew

Dew is a web browser for macOS. Pages, workspaces and applets live in a sidebar, a command bar reaches everything from
the keyboard, and Chrome extensions work out of the box. The engine is Chromium, embedded through the Chromium
Embedded Framework (CEF); the app around it is native Swift 6, AppKit and Core Animation.

Dew runs on macOS 15 or later, on Apple silicon. Download it from [dewbrowser.com](https://dewbrowser.com/download/),
or install it with Homebrew:

```
brew install computer-agent-labs/tap/dew
```

For nightly builds, `brew install computer-agent-labs/tap/dew@nightly`. Either way, Dew updates itself after that.

## Status

Dew is under active development. `main` moves quickly, and data formats, settings and features change as it does.

## Build

You need Xcode 27, Homebrew, Node.js (for the mock backend and the E2E tests), and a few GB of disk for CEF.

```
make          # installs xcodegen, cmake and ninja if missing, fetches CEF, builds the Debug app
make try      # opens the build with this checkout's own profile and a mock backend
```

The app lands in `build/DerivedData/Build/Products/Debug/Dew.app`. After the first `make`, `make build` rebuilds it
and `make test` runs the unit tests your change can break.

`make` fetches the stock CEF, which lacks Dew's Chromium patches: some features are off or fall back, and an extension
that opens tabs can crash the app. `CONTRIBUTING.md` says how to build CEF with them, and has the rest: the layout of
the code, running the app and the tests, the design rules, and sending a change.

## The `dew` command line tool

`dew` drives a running Dew from a terminal or a coding agent: pages, workspaces, commands, settings, page input and
screenshots. Turn on Settings › AI › "Let agents control Dew", press Manage, then Install, or run
`Dew.app/Contents/Helpers/dew install`, then:

```
dew open example.com --wait && dew elements && dew click @1 && dew screenshot
dew help
```

## Licence

Dew is released under the Mozilla Public License 2.0 ([`LICENSE`](LICENSE)). You may use, change and share it, and
ship it inside a larger work under other terms; changes to Dew's own files stay under the MPL, and whoever ships a
build must make that source available. Dew's files carry no per-file header: this notice covers every one of them, as
the MPL's Exhibit A allows.

> Copyright (c) 2026 Computer Agent Labs, Inc.
>
> This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL was not
> distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

Dew includes and links software from others, each under its own licence: Chromium and CEF, Swift packages, and code
and data listed in `Licenses/`. The app's Acknowledgements page (`dew://acknowledgements`) shows every notice; the
build makes it with `scripts/generate-acknowledgements.py`.
