# Security

## Reporting a vulnerability

Report it privately through GitHub: the repository's Security tab, then
[Report a vulnerability](https://github.com/computer-agent-labs/dew/security/advisories/new). Don't open an issue,
a discussion or a pull request for it.

A useful report has:
- the Dew version (Dew › About Dew), whether Settings › General › "Nightly updates" is on, your macOS version and
  Mac model;
- the steps, and a page, extension or command that shows the problem;
- what an attacker gains, and what they need first (a page you visit, an extension you install, a program already
  running on your Mac).

What happens next:
- We aim to reply within 5 working days, and to tell you within 10 working days of that reply whether we can
  reproduce it and how serious we think it is.
- We aim to ship a fix within 30 days of confirming it, sooner when it is being exploited. If it needs longer, we tell
  you why and agree a date with you.
- We prepare the fix privately and publish an advisory once the update is out.
- We credit you in the advisory, unless you'd rather not be named.

There is no bug bounty.

## Scope

In scope: reports that cross one of these lines.
- **Address bar and UI spoofing.** A page that makes Dew show a wrong address, or that passes itself off as Dew's own
  UI: the top bar, permission prompts, sign-in and passkey cards.
- **Sandbox and IPC (messages between processes).** A page, or the sandboxed process that runs it (the renderer),
  getting out to the main browser process; abusing `window.dew`, the bridge Dew's own scripts in every page use to
  message the app, or the messages Dew's processes send each other; or crossing from one profile (a separate set of
  browsing data) or private page into another.
- **Extension privileges.** An extension getting more than its permissions grant, more than Chrome would allow it, or
  private pages it isn't allowed in.
- **The `dew` command's socket**, the local connection it reaches Dew through. Anyone other than you, or anything while
  "Let agents control Dew" is off, driving Dew through it. It's in Settings › AI (Settings › Advanced in a build
  from this source).
- **Your data at rest and in transit** (where it's stored, and as it's sent over the network). Saved passwords, synced
  data, Hindsight (Dew's searchable record of pages you've read), and Dew's updates (the update feed, and the signatures
  that show an update came from us).

Dew's AI features and its server aren't in this repository. Report problems in them the same way, through a private
advisory; their fixes are made privately, not in a public pull request.

Not in scope:
- Bugs in Chromium itself (Blink, its page engine; V8, its JavaScript engine; the network stack) that also happen in
  Chrome: report them to the Chromium project. If one only happens because of Dew's patches or Dew's code, it is ours.
- Anything that needs administrator (root) access, physical access, an already compromised Mac, or a build you changed.
- Missing hardening (an extra protection) with no attack that uses it, self-XSS (getting you to paste script into a page
  yourself), social engineering, and a heavy page slowing Dew down.

## By design

These look like findings to an automated scan but are intended:
- **"Let agents control Dew"** (Settings › AI; Settings › Advanced in a build from this source) lets programs you run
  drive Dew through the `dew` command: open and read pages, click, type, run JavaScript, read the console and network,
  take screenshots. It is off until you turn it on, and each site asks once before a program acts on it. While it's off,
  the socket still listens in a released Dew, but a program can only read the `dew` command's help, its list of commands
  and Dew's version, or ask you to turn the switch on; after you answer Not now, requests are refused for 5 minutes. The
  socket takes connections only from your own user account.
- **The mock backend**, a stand-in Dew server (`scripts/mock-dew`, used by `scripts/dev-app.sh` and `make try`), accepts
  any sign-in and keeps nothing safe. It is for development and never ships.
- **Developer switches**: launch arguments and environment variables such as `--mock-engine`, `--use-mock-keychain`,
  `--user-data-dir` and the `DEW_E2E_*` variables the tests use. Using them takes someone who can already start programs
  as you. Debug builds also carry the end-to-end (E2E) test runner, which Release builds leave out.
