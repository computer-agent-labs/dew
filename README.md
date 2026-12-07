<p align="center">
  <img src="docs/media/icon.png" width="112" alt="Dew's icon">
</p>
<h1 align="center">Dew</h1>
<p align="center">
  A web browser for macOS, built for agents to work in.<br>
  Workspaces, two pages side by side, and agents that use your real tabs.
</p>
<p align="center">
  <a href="https://dewbrowser.com/download/"><b>Download for Mac</b></a> ·
  <a href="#install">Homebrew</a> ·
  <a href="https://dewbrowser.com">Website</a> ·
  <a href="https://github.com/computer-agent-labs/dew/discussions">Discussions</a> ·
  <a href="CONTRIBUTING.md">Contributing</a> ·
  <a href="#build">Build</a>
</p>
<p align="center">macOS 15 or later · Apple silicon · MPL-2.0</p>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/media/dew-dark.webp">
  <img src="docs/media/dew-light.webp" width="100%" alt="A Dew window over clouds, showing dewbrowser.com. The
    sidebar has three Favorites, the Home workspace's pages (Wikipedia's Aurora, the Swift book, swiftlang/swift on
    GitHub, the Python tutorial, OpenStreetMap) and an open Reading folder.">
</picture>

## Features

- **Built for agents:** turn on **Let agents control Dew**, and Claude Code, Codex, Cursor or your own scripts drive
  Dew through the `dew` command. They work in your real pages, tabs and sign-ins: open and read pages, click, type, run
  JavaScript, check the console and network, and take screenshots.
- **You stay in control:** Dew asks you once for each site before an agent acts on it. A marker and the agent's pointer
  show where it's working, and Stop in the menu bar's Agents panel halts it. When you start using a page, the agent
  waits until you hand it back, and it can stop to ask you a question.

For everyday browsing:

- **Workspaces:** one per project or part of your life, each with its own pages, Favorites and, if you like, its own
  profile (cookies and sign-ins).
- **Side Page:** open a second page next to the one you're on, and drag the divider between them.
- **Lazy Search:** one field for open pages, history, commands and settings, and a site's own search (type its
  keyword, then <kbd>Tab</kbd>).
- **Mini-window:** a link from another app opens in a small window over what you're doing. Waypoints send a site's
  links straight to the workspace you choose.
- **Two engines:** Chromium, through the Chromium Embedded Framework (CEF), shows the web. Protected video that won't
  play in Dew's Chromium build plays in a WebKit page instead, with Apple's FairPlay.
- **Extensions and import:** Chrome extensions from the Chrome Web Store, and your pages, passwords and history from
  Safari, Chrome, Arc, Firefox and a dozen others.

## Coming soon

Dew for Windows and Linux is on its way.

## Install

### [Download Dew for Mac](https://dewbrowser.com/download/)

macOS 15 or later on Apple silicon. Dew keeps itself up to date.

Or install with Homebrew:

```sh
brew install computer-agent-labs/tap/dew
```

Nightly builds: `brew install computer-agent-labs/tap/dew@nightly`

## The `dew` command

In Settings › AI (Settings › Advanced in a build from this source), turn on **Let agents control Dew**, press
**Manage**, then **Install**. Or, from a terminal:

```sh
/Applications/Dew.app/Contents/Helpers/dew install
```

Then:

```sh
dew open rust-lang.org --wait
dew elements
dew click @1
dew screenshot rust.png
```

`dew elements` lists the links, buttons and fields on the page, each with a ref such as `@1` for `click` and `type`.
`dew connect` adds the skill that teaches Claude Code, Codex and other agents to use `dew`, and `dew help` shows the
rest.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/media/dew-cli-dark.webp">
  <img src="docs/media/dew-cli-light.webp" width="100%" alt="A terminal running dew commands beside a Dew window,
    where the agent's marker and click show on rust-lang.org.">
</picture>

## What's in this repository

This repository is the whole browser, apart from Dew's AI features: those are only in the app from dewbrowser.com,
so a build from this source has none of them.

A build from this source also names no Dew server, so it has no account or sync, checks for no updates and sends no
usage statistics. The [privacy policy](https://dewbrowser.com/privacy) covers the app from dewbrowser.com.

## Build

You need a Mac with Apple silicon, Xcode 27, Homebrew, Node.js and a few GB of disk.

```sh
make       # fetches CEF, builds the Debug app
make try   # opens it with its own profile and a stand-in server
```

`make` downloads the engine a Dew release shipped, with Dew's Chromium patches, once one is published here. None is
yet, so today it downloads CEF's own build, without Dew's patches: the app runs, but some features don't work or behave
differently. [`HACKING.md`](HACKING.md) says which engine you get and how to build your own, and has the rest: the
code's layout, running the app and the tests.

## Community

Talk with us and other people using Dew on [Discord](https://discord.gg/NmcHw92J62).

## Contributing

We take bug fixes, including fixes for something visibly broken. How Dew is meant to look and behave is ours to decide,
so ideas about its design and features start in [Discussions](https://github.com/computer-agent-labs/dew/discussions).
Report bugs in [Issues](https://github.com/computer-agent-labs/dew/issues), and security problems privately as
[`SECURITY.md`](SECURITY.md) describes. [`CONTRIBUTING.md`](CONTRIBUTING.md) has the details, including how we handle
code written with AI.

## Status

Dew is under active development. `main` moves quickly, and data formats, settings and features change with it.

## Licence

Dew is under the [Mozilla Public License 2.0](LICENSE). The Dew name and icon are trademarks of Computer Agent Labs,
Inc.; see [`TRADEMARKS.md`](TRADEMARKS.md) before you ship a fork.
