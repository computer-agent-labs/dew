# Agent notes

Notes for coding agents working on Dew. What we take from contributors is in [`CONTRIBUTING.md`](CONTRIBUTING.md); how
to build, run and test is in [`HACKING.md`](HACKING.md). Read both before you change anything.

## Scope

We take bug fixes: crashes, things that stopped working, measurable slowdowns, and something on screen that's visibly
broken. A fix brings back what Dew is meant to do. Don't change how Dew looks or behaves (layout, styling, motion,
copy, interaction design, new settings or shortcuts): we decline those. Don't add features, integrations, engine
patches, architecture changes or new platforms unless a maintainer asked for them. Ideas for either go to Discussions,
not to a pull request.

Anything bigger than a plain few-line fix starts as a bug report, so we agree on the cause first; link it under Scope.
Keep a branch to one change, branched from `main`.

## Build and test

- `make` builds the Debug app on a clean checkout; `make build` rebuilds it. CI builds against CEF's own build, the
  version `scripts/bootstrap-cef.sh` pins: `DEW_ENGINE=stock make bootstrap` gets the same engine here.
- `make lint` checks the source-text rules, with no build. `make test` runs it first, then the unit tests your change
  can break. Run `make test UNIT_ALL=1` when the change touches shared code (models, persistence, startup, sync) or is
  risky.
- E2E specs drive the running app: `scripts/run-e2e.sh "<suite>/<name glob>*"`. Run the ones that cover what you
  changed. `DEW_E2E_BACKGROUND=1` keeps the app off the user's screen; tests tagged
  `.foreground` then come back `ENV`, which isn't a pass.
- Try a change in a copy started with `scripts/dev-app.sh`. It uses its own profile and a stand-in server, never the
  user's installed Dew or a real account.
- Edit `project.yml`, never the generated Xcode project. The UI is AppKit: no SwiftUI. Follow the style of the file
  you're in, and don't reformat code you didn't change.

## Design

When you fix anything people see (a component, a screen, copy, motion), match what's already there. Reuse the
existing components rather than adding new ones: the shared values and styles are in `Sources/DewCore/DesignSystem`,
the shared views in `Sources/DewApp/UI`. Keep the words short and plain: few words, no em dash, no ellipsis on a label
or button.

## Unit tests

- Test behaviour that can break: state, routing, saves, migrations, sync, sign-ins, privacy, formats and races, and
  what a bug fix changed.
- Extend before you add: put a row or an assertion in the test or table that already covers the area.
- Test at the lowest layer that fails without your change.
- Skip what the compiler guarantees, and pins on incidental copy, constants or call order.
- Keep data, sign-in, privacy, engine and regression guards. If you remove one, say what still covers it.
- A logic fix starts with the fewest tests that fail on `main`. A purely visual fix comes with before and after
  screenshots instead.
- Don't sleep in tests that use fakes: advance a clock the test controls, or wait for the work's own completion.
- Rules about the source text go in `scripts/lint.py`, not in unit tests.

## Pull requests

- A human answers for every line and every reply. Don't open pull requests, file issues or post comments on your own.
- Fill in the template: Problem, Change, Scope, Verification. The title says what changed, in the user's terms. For
  anything on screen, Verification has before and after screenshots in light and dark mode, and a short video when
  the bug moves.
- Name the model and the agent tool in the `Model and harness:` line of the pull request body. Don't add a
  `Co-authored-by:` trailer to commits.
- Squash fix-up commits into the commits they fix before review ends.

Security problems don't go in issues or pull requests: see [`SECURITY.md`](SECURITY.md).
