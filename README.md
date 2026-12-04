# Dew

Dew is a web browser for macOS. Pages, workspaces (separate sets of pages) and Favorites (up to six pinned pages, shown
as tiles) live in a sidebar, a command bar reaches everything from the keyboard, and Chrome extensions work out of the
box. The engine is Chromium, embedded through the Chromium Embedded Framework (CEF); the app around it is native
Swift 6, AppKit and Core Animation.

Dew runs on macOS 15 or later, on Apple silicon. Download it from [dewbrowser.com](https://dewbrowser.com/download/),
or install it with Homebrew:

```
brew install computer-agent-labs/tap/dew
```

For nightly builds, `brew install computer-agent-labs/tap/dew@nightly`. Either way, Dew updates itself after that.

## Status

Dew is under active development. `main` moves quickly, and data formats, settings and features change as it does.

## Build

You need Xcode 27, Homebrew, Node.js (for the stand-in Dew server that development builds sign in to, and for the
end-to-end, or E2E, tests that drive the running app), and a few GB of disk for CEF.

```
make          # installs xcodegen, cmake and ninja if missing, fetches CEF, builds the Debug app
make try      # opens the build with its own data folder (profile) and the stand-in server
```

The app lands in `build/DerivedData/Build/Products/Debug/Dew.app`. After the first `make`, `make build` rebuilds it
and `make test` runs the unit tests your change can break.

`make` fetches the engine a Dew release shipped, with Dew's Chromium patches, once one is published here. None is yet
(`Config/public-engine` is empty), so today `make` fetches CEF's own build, without Dew's patches: the app runs, but
some features don't work or behave differently.
[`HACKING.md`](HACKING.md) says which engine you get and how to build your own, and has the rest: the layout of the
code, running the app and the tests.

## The `dew` command line tool

`dew` drives a running Dew from a terminal or a coding agent: pages, workspaces, commands, settings, typing and clicking
in pages, and screenshots. Turn on Settings › AI › "Let agents control Dew", press Manage, then Install, or run
`Dew.app/Contents/Helpers/dew install`, then:

```
dew open example.com --wait && dew elements && dew click @1 && dew screenshot
dew help
```

`dew elements` lists the links, buttons and fields on the page, each with a ref such as `@1` that `click` and `type`
take.

## Contributing

We take bug fixes: crashes, things that stopped working, slowdowns you can measure, and fixes for something visibly
broken, with before and after screenshots. How Dew is meant to look and behave is ours to decide, so we decline pull
requests that change its design. New features, integrations, new engine patches (changes to Chromium), architecture
changes and new platforms are declined too unless a maintainer asked for them. Ideas go to
[Discussions](https://github.com/computer-agent-labs/dew/discussions).
[`CONTRIBUTING.md`](CONTRIBUTING.md) has the details, including how we handle code written with AI. Report security
problems privately: [`SECURITY.md`](SECURITY.md).

## Licence

Dew is released under the Mozilla Public License 2.0 ([`LICENSE`](LICENSE)). You may use, change and share it, and ship
it inside a larger work under other terms; changes to Dew's own files stay under the MPL, and whoever ships a build must
make that source available. Dew's files carry no per-file header: this notice covers every one of them, as the MPL's
Exhibit A, its standard notice, allows.

> Copyright (c) 2026 Computer Agent Labs, Inc.
>
> This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL was not
> distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.

Dew includes and links software from others, each under its own licence: Chromium and CEF, Swift packages, and code
and data listed in `Licenses/`. The app's Acknowledgements page (`dew://acknowledgements`) shows every notice; the
build makes it with `scripts/generate-acknowledgements.py`.

## Trademarks

The name Dew and its icon are trademarks of Computer Agent Labs, Inc., and the Mozilla Public License grants no
trademark rights. If you ship a fork, give it its own name and icon, and say it is unofficial.
[`TRADEMARKS.md`](TRADEMARKS.md) has the details.
