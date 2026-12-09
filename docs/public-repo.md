# Building without Private/

Dew is built from one checkout in two forms. This repository is a full browser with no AI features, no billing and no
server of its own. Dew's own build adds a `Private/` folder at the root, whose code plugs into the hooks below; a
checkout without it builds and runs as if those features weren't there.

A file is public or private as a whole, never both. Code in this repository may not name a type that only `Private/`
declares, and basenames are unique per target across both trees, since Xcode builds them into one module.

## How the hooks work

There is no `#if`. Each layer finds its private half by name at run time:

- DewCore: `DewExtras.core` (`DewCoreExtras`, Sources/DewCore/Extras/DewExtras.swift), the object
  `@objc(DewCorePrivateExtras)`. Its hooks answer as a build without AI would (no billing words, no extra usage
  events, no redirect guard).
- The app: `AppExtras.object` (Sources/DewApp/App/AppExtras.swift), `@objc(DewAppPrivateExtras)`. Each area has its own
  protocol in Sources/DewApp/App/Extras/ (`AppExtras.core`, `AppExtras.commandLine`, …). A nil hook means the feature
  isn't there: its entry points hide, or show nothing behind them.
- The `dew` CLI: `cliExtras` (Sources/DewCLI/CLIExtras.swift), `@objc(DewCLIPrivateExtras)`: where the switch is, and
  what it lets in, in the app with AI. The tool's own subcommands (`launch`, `install`, `where`, `connect`, `mcp`) are
  all public; some of the commands it passes to the app (`session`, `say`, `replies`, `cdp`, `picked`, `reply`) are
  the app's private side (`AppExtras.commandLine`).
- Objects the private side keeps on public ones go in an `ExtrasBag` (`DewBackend.extras`, `AppServices.extras`,
  `AppState.extras`, `DewAgentSettings.extras`).
- The E2E runner finds suites by class (`E2ESuiteProvider`), so suites register by themselves.

Data stays public even where its behaviour is private: agent threads, the AI settings' keys and their sync fields (the
chat's model is kept and synced as the raw id it was given, `DewAgentSettings.modelID`), so a build without `Private/`
that opens or syncs the same profile keeps that data as it is.

## Building

- A checkout without `Private/` builds with plain `make build`, and `make test` runs its unit tests.
- In a checkout with `Private/`, `make build PUBLIC=1` builds the form without it: project.yml's `# private-begin` …
  `# private-end` stanzas are left out, the server and usage stats settings are emptied, and it goes to
  build/DerivedData-public. `make test PUBLIC=1` runs the unit tests in that build.
- `make lint` checks that no public file names a type declared only in `Private/`.
- `make lint` checks that public files name a `Private/` path only at a hook point (the folders the build adds, the
  server settings, the optional scripts, helpers and fixtures, and `Private/.git`, which says whether `Private/` is a
  checkout of its own), and no internal doc (rule 20).

## What a build without a server lacks

Which server a build talks to is configuration: `DEW_SERVER_URL` and the Apple sign-in values in
Config/Backend.xcconfig, which the Info.plist carries (`DewBackendConfig.Server.bundled`). They are empty here;
`backend.local.xcconfig` (git-ignored) can name a server, and `--dew-api=<url>` overrides it at launch for dev and E2E
runs.

A build without a server has no account: no sign-in card, account menu or log out, no sync, encrypted sync, version
history or cloud sessions, no Report a problem (it needs the server's tickets), no
currency rates and no developer-mode or Classic sidebar flags from the account. Updates need a feed of their own
(`DEW_UPDATE_FEED_URL`), and usage stats are sent only by a build that names a PostHog project (`DEW_POSTHOG_KEY`,
docs/analytics.md).

A build without `Private/`, with a server or without, brings SigmaOS over from this Mac's own files only: setup's
"SigmaOS account" source and the account's half of "Bring it over" are Dew's own build's.

## The `dew` command

This build keeps the `dew` command for scripts and for agents the person runs (pages, `js`, `snapshot`, `screenshot`,
`network`, `console`), AppleScript, `dew mcp`, which offers the same commands as tools to any MCP client, and
`dew connect`, `dew disconnect` and `dew skill`, which install the skill that teaches outside agents (Claude Code,
Codex, Cursor and others) to use it. All of it sits behind one switch, "Let agents control Dew", off by default, with
per-site cards. It's in Settings › Advanced, under Outside agents, where its Manage opens Connected agents: the dew
command's Install, a switch per agent's skill folder, one for Claude Desktop's MCP entry, and "MCP server for all
agents". What shows an agent at work is the app's own too: the marker on the pages it acts on and its glow at the
card's edge, Stop, the menu bar's Agents panel, the agent's pointer, the person taking a page over, and questions to
the person (`dew ask-human`'s banner and needs-you card, `dew dialog ask`), with `dew point`.
