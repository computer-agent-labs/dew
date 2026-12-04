# Contributing to Dew

Dew is made by a small team. This page says what we take from outside contributors and how to send it. How to build
and test Dew is in [`HACKING.md`](HACKING.md).

## What we take

We take bug fixes:
- **Crashes, things that stopped working, and slowdowns you can measure.**
- **Something on screen that's visibly broken.** The fix puts it back to how Dew is meant to look or work. Send before
  and after screenshots in light and dark mode, and a short video when the bug moves (an animation, a flicker,
  something timing-related).

A fix brings back what Dew is meant to do. If your change makes Dew do something new instead, we count it as a
feature, whatever its title says.

Dew's look and behaviour are ours to change: layout, styling, motion, copy, interaction design, and new settings or
shortcuts. We decline pull requests that change them, small polish included. If you think something should look or
work differently, start a thread in [Discussions](https://github.com/computer-agent-labs/dew/discussions).

We also decline these unless a maintainer asked for them:
- new features;
- new integrations;
- AI features: they aren't part of this repository ([`docs/public-repo.md`](docs/public-repo.md));
- new engine patches (changes to Dew's Chromium patches in `docs/engine-cef-patches/`);
- architecture changes;
- new platforms.

Ideas for any of these go to Discussions too, not to a pull request.

When the bug is plain to see and the fix is a few lines, go straight to a pull request. Anything bigger starts as a
bug report, so we agree on the cause before you write the fix; link the report from your pull request.

We're a small team and can't review everything, so a pull request may be closed unreviewed, even one that follows this
page, and a reviewed one may still not be merged. Once you have 3 pull requests open, wait for one to finish before
you open another: we close a fourth.

## AI policy

Dew is built with coding agents, and you may use them too. The rules are about people, not tools:
- A human answers for every line and every reply. Understand your change, and be ready to explain any part of it.
- Name the model and the agent tool (the harness) you used in the pull request body (the template has a line for it),
  not as a commit trailer (a line such as `Co-authored-by:` at the end of a commit message).
- No autonomous agents opening pull requests, filing issues or replying for you. Accounts that send automated spam are
  blocked.
- We judge a pull request on its evidence: the bug it fixes, the tests, the screenshots and videos. Not on whether its
  text sounds like a model wrote it.

The maintainers use agents for most of their own work and don't add the model line to their own pull requests.

Run your agent from the repository's root, so it reads [`AGENTS.md`](AGENTS.md).

## What CI checks

Every pull request runs `make lint`, a Debug build against the pinned stock CEF, and the unit tests the change can
break, all on GitHub's own runners with no secrets (`.github/workflows/ci.yml`). A change only to docs skips the
build. `Required checks` sums up the rest: it passes when every other check passed or wasn't needed.

## Sending a change

1. Branch from `main`, and keep the branch to one change.
2. Build it, run `make test`, and run the E2E specs (tests that drive the running app) that cover what you changed
   ([`HACKING.md`](HACKING.md)). Try a fix on screen in a copy started with `scripts/dev-app.sh`.
3. Open a pull request against `main` and fill in the template: Problem, Change, Scope, Verification.
   - The title says what changed, in the user's terms.
4. Keep the history readable: squash fix-up commits into the commits they fix before review ends.

Security problems don't go in issues or pull requests: see [`SECURITY.md`](SECURITY.md).

## Design

When you change anything people see (components, screens, copy, motion), match what's already there. Reuse the
existing components rather than adding new ones: the shared values and styles are in `Sources/DewCore/DesignSystem`,
the shared views in `Sources/DewApp/UI`. Keep the words short and plain.

Public builds draw Dew's display type (setup, sign-in, tip and report titles) in the system font. Official builds add
Dew's licensed brand font, which isn't in this repository.

## Licence

Dew is released under the Mozilla Public License 2.0 ([`LICENSE`](LICENSE)). By sending a change you agree that it is
licensed under the MPL 2.0, as the rest of Dew is, and changes to Dew's files stay under it. Code you bring from
elsewhere keeps its own licence: name it in the pull request, and add its notice under `Licenses/`. The MPL grants no
trademark rights in the name Dew or its icon: see [`TRADEMARKS.md`](TRADEMARKS.md).
