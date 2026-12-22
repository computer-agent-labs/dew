# Analytics

Dew tells the Dew team which features are used, so we know what to build and what to fix. It goes to
[PostHog](https://posthog.com) (US cloud), into a project called Dew. This page is the whole list. The code is
`Sources/DewCore/Analytics/`; a test (`AnalyticsClientTests`) fails when this page and the code's list differ.

## Turning it off

Settings › General › **Share usage stats**, or its tick on Setup's default browser step, where **See what's shared**
shows the same switch over a short list of what goes and what never does (`AnalyticsDisclosure`, which a test keeps in
step with the events below). It is on by default. Off, nothing more is queued. What was already collected when you
turn it off on this Mac is sent, followed by one last event (`analytics_turned_off`), so the turn-off is linked to your
earlier events; a quit before it goes sends it at the next launch. The switch goes with your account: with sync on, it
follows you to your other Macs, where what waits is dropped instead, and so is what waits on a Mac whose switch was
turned off while Dew was closed.

`DO_NOT_TRACK=1` in Dew's environment turns it off for that whole launch, whatever the switch says: nothing is queued
or sent, and what waited stays on the Mac until a launch without it.
Any value but empty, `0` or `false` counts. A Dew opened from the Dock or Finder doesn't see a shell's variables;
`launchctl setenv DO_NOT_TRACK 1` sets it for apps opened that way too, until the Mac restarts.

## Never sent

- Addresses, sites, page titles and page text.
- What you type: searches, Lazy Search text, what you ask Dew and what it answers.
- Names you gave things: workspaces, folders, pages, your own commands (they are counted as "custom").
- Which extensions you have (only how many), and where a password or a card was saved or filled (only that one was).
- What you do in a private workspace. What still goes while one is in front: the app's own life (a launch, an update,
  a day of use), setup, signing in and out, imports, reports, Settings switches, a new workspace, an agent's day and
  turning this off. What counts is the workspace in front and, for a download, also the page it came from.

## Who sends

Only a published Dew whose build names a PostHog project, run as someone's own app. The project's key is a build setting,
`DEW_POSTHOG_KEY` (Config/Backend.xcconfig, carried in the Info.plist): empty unless it's in the build's environment,
and Dew's own builds name Dew's project. With no key there's no analytics client at all, so a build
made from this repository (yours, or a fork's) sends nothing unless you give it a key. A dev copy and a test run send
nothing either; `--analytics` with `DEW_POSTHOG_KEY=<a test project's key>` in Dew's environment turns it on in a dev
copy, to try events out.

## As whom

- Signed in: your Dew account's id, and nothing else about the account: never its email or name. Dew clears any email
  or name an earlier version left on the account's person in PostHog (`$unset`, sent with the join and each day's
  snapshot), so later events don't carry them either.
- Signed out: a random id made on this Mac. At sign-in its events join your account (PostHog's `$identify`). After a
  sign-out the Mac gets a new one, so the next person isn't taken for you.
- Either way, kept on the person with the day's snapshot: the Dew version and build, the macOS version and the Mac's
  model (like `Mac15,3`).

## On every event

The Dew version and build, the macOS version, a random id made on this Mac (`$device_id`, kept through sign-ins and
sign-outs, so one person's Macs can be told apart; never made from the hardware), whether you are signed in, and who did it (`by`: you, an agent through
the `dew` tool, or Dew Agent). Each event carries the time it happened; PostHog adds a rough location from the connection (country, city).

## The events

| Event | Sent when | Carries |
| --- | --- | --- |
| `app_launched` | Dew starts | Whether it's this Mac's first launch |
| `active_day` | The first time Dew is in front each day | The "who" snapshot: counts of workspaces, pages, pinned pages, folders, favorites, extensions, tweaks, profiles and shortcuts you changed; default browser or not; search engine; theme; shortcut style; high refresh rate; link previews; and whether sync, agents, AI, Hindsight, animations, hints, page previews, suggestions and nightly updates are on |
| `app_updated` | The first launch on another build | The build before and the build now |
| `update_no_way_up` | An update check finds newer builds but none this build can update to | This build and the oldest build the newer ones update from |
| `analytics_turned_off` | "Share usage stats" is turned off | Nothing; it is the last event |
| `signed_in` | A sign-in finishes | Email, Apple or Google |
| `signed_out` | You log out | Nothing |
| `setup_page_shown` | A page of the first-run setup comes up | Which page (import, apps, passwords, look, appIcon, basics, browsing, ai, agents, sync, defaultBrowser, joinSync, welcome) |
| `setup_finished` | Setup's last page is passed | The full setup or the short one |
| `default_browser_set` | Dew becomes the default browser from inside Dew | From setup, from Settings or from a New Page |
| `import_finished` | An import from another browser ends | Which browser, whether a part failed, and how many workspaces, pages, bookmarks, history items, passwords and extensions came over |
| `report_sent` | You send the team a report | Problem or idea, never its words |
| `command_used` | A command runs | Dew's id for the command (your own commands are "custom"), and how: shortcut, Lazy Search, menu, button or agent. Scrolling, next and previous page or workspace, back, forward and zoom are sent once a day each |
| `lazy_search_used` | A row is picked in Lazy Search | The kind of row (page, history, command, search…), never what was typed |
| `setting_changed` | A switch in Settings is flipped | Which switch, and on or off |
| `page_created` | A page opens in the sidebar | A New Page, a subpage or another page; main or side |
| `page_closed` | A page is marked as done on purpose | Nothing |
| `page_pinned` | Pages are pinned | How many, and whether it was their folder |
| `page_unpinned` | Pages are unpinned | How many, and whether it was their folder |
| `page_moved_to_workspace` | You move a page to another workspace | Nothing |
| `split_view_opened` | A page goes to the side | Nothing |
| `mini_window_opened` | A mini-window opens | Whether it was for a link from another app |
| `peek_opened` | A link opens in Peek | Nothing |
| `favorite_added` | A favorite is added | From a page you added, or new from the picker |
| `favorite_removed` | A favorite is removed | Nothing |
| `favorite_opened` | You open a favorite, once a day | Nothing |
| `folder_created` | A folder or a divider is made | Folder or divider |
| `folder_marked_done` | A folder is marked as done | How many pages it closed |
| `workspace_cleaned_up` | You clean up a workspace | How many pages it closed |
| `focus_mode_changed` | Focus mode is entered or left | On or off |
| `picture_in_picture_used` | A video goes to Picture in Picture | Nothing |
| `download_started` | A download starts | Nothing |
| `workspace_created` | A workspace is made | Private or not |
| `workspace_deleted` | A workspace is deleted | Nothing |
| `workspace_archived` | A workspace is archived | Nothing |
| `extension_installed` | An extension is installed | Nothing, never which |
| `extension_removed` | An extension is removed | Nothing, never which |
| `password_saved` | Dew saves a password | Nothing, never where |
| `password_filled` | Dew fills a password | Nothing, never where |
| `card_filled` | Dew fills a saved card | Nothing |
| `suggestion_answered` | You take or turn down one of Dew's suggestions | Dew's name for the suggestion, and taken, not now or never |
| `tweak_added` | A tweak is kept | Page, command or rule |
| `encryption_turned_on` | You turn on end-to-end encryption for your synced data | From Settings or the sidebar's card |
| `encryption_finished` | A Mac finishes encrypting your synced data after it was turned on | How many seconds it took |
| `sync_key_joined` | A Mac gets your encryption key | How: iCloud Keychain, another Mac's Allow or the recovery code |
| `agent_active_day` | An outside agent uses Dew through the `dew` tool, once a day per agent | The agent (Claude Code, Codex…), or "app" for a terminal or script |

`page_created` doesn't count what a New Page's bar opens: it loads in that New Page (since 2026-12-03).

Agents (the `dew` tool) and Dew Agent acting in Dew show as `by` on the events above (`dew_agent` for Dew Agent), and an
agent's name once a day (`agent_active_day`). Dew's own build adds events for its AI features, listed with their code;
they, and setup's ai and agents pages, come from Dew's own build only: a build without `Private/` has no AI features
(docs/public-repo.md).

## How it is sent

Events wait in a small queue on the Mac and go once an hour, in batches: an hour after the oldest one waiting, counted
by the clock, so a short session's events go at the next launch once their hour has passed. A very busy hour sends
sooner, once 500 wait. Offline, a try comes every 5 minutes and up to 2,000 are kept (the oldest go first). What waits
is written to the Mac within seconds, so a quit or a crash keeps it for the next launch. Each event keeps the time it
happened, not the time it was sent.

## What the team reads from it

- **Retention** (D1, D3, D5, D7, D14, D30) and **DAU / WAU / MAU**: `active_day`, once per calendar day of use.
- **Growth accounting** (new, retained, resurrected, churned): PostHog's Lifecycle on `active_day`.
- **Most used features**: `command_used` by command and by source, and the page and workspace events, each with `by`
  set to the person.
- **Where setup loses people**: `setup_page_shown` by page, against `setup_finished`.
- **Who**: the snapshot on `active_day`, kept on the person in PostHog.

## Adding an event

1. Add its function and its `baseCatalog` line in `Sources/DewCore/Analytics/AnalyticsEvents.swift`. Values are words from
   a fixed list, numbers or yes/no: never text a person wrote.
2. Add its line to the table above.
3. Call `Analytics.capture(...)` where it happens.
