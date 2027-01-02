# Lazy Search: what it shows and why

The rules of the command bar after the 2026-11-10 hill climb. Code: `Sources/DewCore/Search/LazySearchOptionsBuilder.swift`
(what's listed), `LazySearchScoring.swift` (how it's ranked), `LazySearchModel.swift` (keys and modes),
`Sources/DewApp/Modals/LazySearch.swift` (layout).

## One calm list

The climb tried three layouts (a calm list, scope tabs, a Search/Ask switch). The calm one was picked (2026-11-11):
the field, the list, nothing else. ⌥ Replace and ⇧ Side Page stay in the field, as they always were, with what Tab does
beside them; Duplicate is on an open page's row (⌘⏎). There is no footer of key hints. Everything else is reached by typing: commands by name (or Tab / ⌘K / "/ " for all of them), Dew Agent
on the row under Search, agents by name, a site's own search by its keyword and Tab.

## Modes

A mode narrows the bar to one thing, and shows as a chip in the field: the selected page row's glass, embossed, tinted
with what was picked (the site's color from its icon, the agent's color, the accent for Dew's own lists, Dew Agent's
purple for Ask Dew), with its icon. ⌫ on an empty field or a click on the chip leaves it.

| Mode | Keyword + ⇥ | Other ways in | What it lists |
|---|---|---|---|
| Site Search | `yt`, `wiki`, `gh`… and your own | its row, or ⇥ on any website's page | what you type, searched on that site |
| Commands | `/` (or "/ " typed) | Tab on an empty bar, ⌘K | every command, by category |
| History | — | ⌘Y | visits by day |
| Agents | `agents` | its row | every agent seen lately: asking, working, idle, stopped; ⌘⏎ Stop / Resume |
| Ask Dew | `ask`, `dewAgent` | its row | Enter asks about the page in front |
| One agent | ⇥ on its row | — | asking: what's typed is the reply (Enter: Done), or Can't; its page; Stop / Resume |
| One web app | its name + ⇥ ("slack"), or ⇥ on a page of it | its row ("Slack ⇥") | the places you've been in it, its search, its actions |
| Bookmarks | `*` (or `#`, where tags were), `bookmarks`, `shelves` | its row, a shelf's or folder's name ("reci" → Recipes ⇥), Search bookmarks in ⌘K | the shelves or folders in it (⏎ or ⇥ steps in, ⌫ back out), then their pages under their place |

Nobody has to know a keyword: typing a mode's name ("youtube", "agen", "ask dew") lists its row under Search. A site's
or an app's name counts from 3 letters, Dew's own modes from 4: "air" finds Airtable, and "agen" finds Agents. A keyword
typed in full (3 letters or more: "wiki", "agents", "ask") opens it with Tab; `/`, `*` and `#` put their row first, so
Enter opens it too. A shelf or folder named comes after the apps and sites, one at most, so a "YouTube" folder never
takes Search YouTube's place. Not in private browsing, except Commands, Bookmarks and Site Search: the first two stay on
this Mac (bookmarks are never sent anywhere), and nothing typed in a site's search leaves it until Enter opens the
site's results in the private page, as a search would (on since 2026-12-06; Site Search was off there). Agents, Ask Dew
and a web app's scope stay off: Dew Agent would get what's typed, and an app's scope lists your places in it.

**One tab key.** Tab acts on one row: the highlighted row when Tab goes somewhere from it (a mode row, a page of a web app,
any website's page, an agent), else the first row that does. On the empty bar it's Commands. What it does shows once, at
the end of the field, in the style of the chips beside it, key first: "⇥ Search Discogs"
(2026-11-13); a click on it does the same. Moving the
highlight changes it.

Tab into a mode (or a click on its row) is a small delight: the whole bar presses in (98.5 %) and springs
back on the buttons' bouncy spring. Into a site's search, a halo of the site's color also ripples out round the bar, like its shadow taking the color
(about a second). Only outside the bar: nothing in it shimmers. It glows round the field and the row under it: a
long list fades down its sides instead of glowing round all its rows. Both start once the list has its new length (Tab
can turn many rows into one). Not with Reduce Motion.

## The empty bar

0. **Paste and go** (only for 5 minutes after you copy something, once): opens the copied link or searches the copied
   text. The bar only checks that something new was copied; it reads it when you pick the row (macOS asks before an
   app reads the clipboard). Not in private browsing.
1. **Agents** (only while one asks you something or is at work, 3 at most), each with its own logo (Claude, Codex, Grok
   Bot, OpenClaw, Hermes, Muse; others a plain mark): the one asking first, with its question ("Answer" shows its page);
   the others say what page they're working on ("Show").
2. **Recent pages** (3): the page you were last on first, so Enter takes you back. The page in front is left out.
3. **Playing** (pages with sound not already listed).
4. **Workspaces** (3): the other workspaces, most recently used first.
5. **Commands** (Tab opens every command; the field says "⇥ Every command") and **Customer support** (the Dew team), always.

Each thing shows once. No group names above the rows: each row says its kind on its right ("Recent", "Workspace",
"Page", "Command", "Agent"), except the highlighted one, which says what Enter does. ⌘K and History keep their group
names (categories, days): every row there is one kind.

## Typing

Every candidate gets a score on one 0–1000 scale (`LazySearchScoring`):

| Kind | Score |
|---|---|
| A typed address (`example.com`, `127.0.0.1:8080`) | 990 |
| A site the gray completion offers, one you visit (top 40 domains) | 920 (others 870) |
| A workspace or an agent whose name starts with what's typed (3+ letters) | 905 (2 letters 760) |
| A folder named | under 860: its group, never above Search |
| A command whose name starts with what's typed (3+ letters) | 900; a whole word of it 880; a word start 700; keywords 470 |
| A page | match (site name 700, title start 660, all words 620, inside a word 380) + use (up to 150) + open 60 + here 15 + saved 15 (on Shelves) + renamed 15 |
| A page whose address starts with a site's path typed (`notes.example.net/Guide/`, also as Tab fills it in) and that matches nothing else | 200 + the same lifts, at most 379: under every title or site match |
| A saved page (on Shelves, not open) | as a page, saved (+15); at most 40 matches a keystroke, inside words only in the first 3,000; one row per page (an open one is its tab), with its place as a bubble |
| A page named exactly (every typed word a whole title word, 2 words or 5+ letters) | +120 if it's the only one (+40 if several); an open one +90 more |

- **The top rows are always the same, in the same order**: first the web, Go to the address typed or the site the
  gray completion offers, else Search (always your exact typed query — engine suggestions never overwrite it); after Go
  to, that site's page already open elsewhere, to jump to; after Search, **Ask Dew** (not in private browsing, with
  Ask Dew off, or in ⌥⌘N's bar). No Ask Dew (nor the Help row) for a web page: an address, a path or a site
  completing in gray. So ⏎ always goes or searches what you typed; ↓ then ⏎ jumps or asks.
  Only `/`, `*` and `#` put their mode first.
- **What's an address** (`URL.isWebsite`), as in Chrome's omnibox: a scheme with "://" or one something opens; a
  host with a known top-level domain; a local name (`mars.local`, `app.test`, `grafana.internal`, `api.localhost`;
  2026-12-06, `.local` names were searched); localhost, a full IPv4 or a bracketed IPv6 address; `host:port`. A bare
  address opens over `http://`. An unknown suffix (`printer.lan`), `.example` (made-up names in tests; Chrome opens
  it) and a single word (`mars`, `mars:8080`, `mars/`, which Chrome opens) are searched: type `http://` to open one.
  A local name (`String.isLocalName`) is never preloaded, nor is its row's icon asked of Google.
- Nothing scored goes above them: an open page, a workspace, an agent or a command named by what's typed heads the
  groups under them (the scores below order the groups and their rows). An answer worked out on the Mac shows over
  the bar, out of its rows (⌘C or a click copies it). Right after the top rows come Search (when Go to led), up to **2
  live search-engine suggestions** (using the active search engine's icon, labeled `Suggestion`; highlighting a prefix
  suggestion shows its gray suffix and gives `⇥` to filling it into the field, while Search keeps keyword `⇥`), an
  extension's search, and the modes named by what's typed.
- Then groups, ordered by their best row: **Pages** (4), **Agents** (3), **Commands** (4), **Workspaces** (2), **Folders** (3). (Tags went when they became shelves.)
  Your own AI commands are commands: their emoji and "– Ask Dew"; they run on the page in front.
- Past searches (Google, Bing, DuckDuckGo, Ecosia, Perplexity, YouTube results) don't count as the site: "goo" means
  Google, not every Google search.
- One row per page: an open page and its history are one row; a closed page with an open page's title is dropped, and
  so is a second open page of the same workspace with the same title.
- An open page is one in an open workspace, hidden ones included ("– already open in …"). A page only in an archived
  workspace is closed here: its history row says Go and opens a new page, with no Jump or Duplicate.
- Commands that can't run here aren't offered while typing (⌘K lists them).
- **A typo or two** (`LazySearchFuzzy`, 2026-12-21). When no command or setting matches what's typed, the commands it
  names with a typo still show ("spilt screen", "claer history", 440 or 460: under every exact match); so do settings
  ("dakr mode" is Theme, ⏎ switching to Dark as "dark mode" would), and when nothing completes in gray, one word a typo
  off a site the bar knows ("gihub" with github.com in your history, "yuotube") is a Go to row under Search. A word of 5
  or 6 letters may be one letter off a title's word, 7 or more two; a word of 4 letters only through two neighbors
  swapped ("dakr", "mtue"), as one letter changed there is too often another everyday word ("shop" for show, "meat" for
  Meet). A command's keywords and a setting's other words are reached only through a swap, and never by an action word
  ("made" isn't "mode"). Never its first letter ("redit" isn't "edit"); shorter words never match loosely, nor text of
  more than 4 words (a pasted paragraph). Only when none of Dew's own rows matches as typed: "notion" lists the Notion
  command, not Allow animations for "motion". British spellings read as typos too ("summarise page"). The text isn't
  changed: Search still searches it as typed, and ⏎ still goes to the top row.
- Words split on anything that isn't a letter or digit: "(543) David" matches "543" and "david".
- A page's words are its title's and its site's, not its path's. So once what's typed reaches into a site's path
  (typed, or filled in by Tab a folder at a time), that site's pages whose address starts with it, ignoring case and
  "https://" / "www.", are listed too: the page Tab is completing keeps its row. They come after every page matched by
  its title or site, under Go to and Search; an open one can be the page to jump to, right under Go to.
- Tab accepting a page row's gray completion keeps that row highlighted (only the highlight: the order is the same),
  so its next gray piece shows at once and Tab, Tab goes folder by folder ("docs.example.net/" ⇥ "…/Guide/" ⇥
  "…/Guide/Intro.html"). Typing or deleting puts the highlight back on the first row; a page no longer listed after the
  Tab leaves it there too.
- History is scanned by use, at most 40 matches a key; inside-word matching only in the 3,000 most used pages.

## Web apps (app scopes)

Every app of the applet catalog (106) has a scope (`AppScopes`, 2026-11-11): navigate inside a web app and act
in it. Its rows are the **places you've been in it**, read from your history and open pages on this Mac, never asked
of the app: Slack's workspaces, channels and DMs; Notion's pages; GitHub's repositories, pull requests and issues;
Linear's issues and projects; the rest per app (`AppScopes+Work.swift`, `AppScopes+More.swift`), or every page of it by
title when there's nothing better. Typing filters them; the app's own search and its actions ("New issue") follow.

A row of an app's scope (a place, its search, an action) opens **in the app's applet in this workspace, or else as a new
page here** (Slack's DM opens in the Slack applet). A place the applet already shows is shown as it is; with no applet
here, a place already open in a page here jumps to that page ("Jump"). An ordinary page of the app is never loaded over,
and nothing switches workspace: to go to a page in another workspace, pick the page itself from the main bar. ⌥ and ⇧,
private browsing and ⌥⌘N's bar open it as any address would; ⌘L's bar has Replace on, so there it loads in the page
you're on; with Replace off, ⌘L's bar in a mini-window uses the main window's applet. Tab on a page of a
web app enters its scope. (Found 2026-11-20: "twitter" ⇥ "Ada Example" loaded
the search over the X page being read.)

## Keys

| Key | Does |
|---|---|
| ⏎ | The highlighted row |
| ⌥⏎ / ⇧⏎ / ⌘⏎ | Replace / Side Page / Duplicate an open page (the chips in the field, and "Duplicate ⌘⏎" on the row, do it too) |
| ⇥ | The row Tab acts on (the field says what it does) → its mode, app, site search or agent; else a mode's keyword ("yt", "agents", "ask", "/"); empty bar → every command; gray completion → accept it (a page row stays highlighted); else next row |
| ⌫ on an empty field | Step back out of a mode |
| "/ " | Lists only commands, what follows filters them |
| ⌥⌘⌫ / the row's ✕ | In Bookmarks: takes the page off Shelves (Undo in the toast), not out of history. In History: the picked pages, else the highlighted one. Elsewhere: removes the highlighted page from history (Undo in the toast), in the results too. Whatever is typed, which stays; on a row with nothing to remove (an open page, a search, a command) it does nothing |
| ⌘⌫ | The field's, as in any Mac text field, while there's text before the caret or a selection (2026-11-28). With the field empty, or the caret at its very start and nothing selected, ⌥⌘⌫'s row action. A row with none: the field's (nothing to delete), and an empty field steps back out of ★ Bookmarks or History, as ⌫ does. ⇧⌘⌫ is no row key: the field's only. `LazySearchDeleteKey` |
| ⇧⇥ | The previous row (also while a gray completion shows) |
| Double-tap or hold ⌘ / ⌥ / ⇧ | Locks its chip; a modifier pressed with a key (⌥⌫ twice quickly, a word each) is a shortcut, not a tap |
| The ✕ on an open page's row | Closes that page (⌘Z brings it back) |
| ⌘L, then ⏎ unchanged | Reloads the page |
| ⌘⌥V | Opens the copied address as a new page (also "Paste link as new page") |

## Site Search

"yt" then Tab searches YouTube directly. Built in: `yt` YouTube, `wiki` Wikipedia, `maps`, `img`, `amz`, `gh` GitHub,
`rd` Reddit, `gpt`, `pp` Perplexity, `ddg`, `mail`. Two letters or more, so a one-letter Tab still accepts the gray
completion. A keyword of the shipped list ("ft", "ebay") and a visited web app's name ("slack") give way to an address
being completed, shown gray after what's typed or written into the field while Go to is highlighted ("ft" completing to
ftp.example.org, "slack" to slackware.org): Tab completes it. Inline autocomplete is for visited sites only — search
engine suggestions appear as up to two separate rows below the top rows, so the engine's "ftx" for "ft" never
overwrites the Search row or takes Tab or ⏎ from the keyword. Your own: Settings › General › Site Search (also the "Site Search settings" command) lists the built-in
keywords and adds, edits and removes yours; they're saved as `siteSearchShortcuts` in `commands.json` (keyword → address
with `[searchTerms]` or `%s`). A keyword is 2 or more letters or digits, its address an http(s) one with the
placeholder; one named as a built-in keyword replaces it. Yours sync with the account to your other Macs (live sync's
`sitesearch` records); the built-in ones never go. Only Tab (or its row)
enters it: "yt music" stays a search. In private browsing too: keywords, sites by name, a page row's ⇥ (a web app's
page gets its Site Search there, not its scope), with a plain magnifying glass for the icon.

**Turning a built-in one off** (2026-12-01). Each Built in row in Settings › General › Site Search has a switch; off,
the keyword is saved in `siteSearchOff` in `commands.json` and Dew's Site Search for that site is gone: the keyword
does nothing on Tab (a gray completion gets Tab instead), "Search <site>" leaves the top rows by keyword and by name,
the site's page rows offer no Site Search (Tab completes their address), and the site's search learned from history
doesn't stand in for it. Its keyword stays out of learned ones. A web app's own scope (YouTube, GitHub) isn't Site
Search and stays. One of yours with the same name works whether Dew's is on or off, and removing yours leaves Dew's as
it was. "Turn all on", after the Built in find field while any is off, turns every one on again (yours stay). Search
results pages of a turned-off site still count as search pages for preloading (`builtInSearchTemplates`). The ones
turned off sync with the account to your other Macs (live sync's `sitesearchoff` records): turning one off or on
again on one Mac does it on all.

**Every website.** Tab on any website's page row searches that site (`SiteSearch+Sites.swift`), with, best first: a
built-in or your keyword for it; the site's own search, learned from your history (a page address with a search
parameter, as `www.discogs.com/search?q=…`, so a site is added once you've searched there; its
name, as the pages call themselves, then also works as a keyword: "discogs" ⇥); else your search engine on that site
(`site:blog.example.org …`). A web app of the catalog has its own scope instead.

## Look

- One neutral highlight pill (black 7 % light, white 9 % dark, radius 8), whatever modifier is held.
- Group names 12 pt medium at 70 %; the highlighted row says what Enter does on its right, in gray.
- Keycaps outlined, never filled; ⇧ as a symbol.
- The field's chips are a glass keycap and a word: ⌥ Replace, ⇧ Side Page (never "Split Screen"); before them, what Tab
  does, key first ("⇥ Search Discogs"). Click one, or double-tap its key, to keep it on.
  Held or kept on, its key is pressed in and tinted with the modifier's color; the chip gets no glass and the row keeps
  its neutral pill. Nothing scales, so nothing moves. No footer.
- A New Page's own field has no icon and no ⌥ or ⇧ chip, and a double-tap or hold of ⇧ locks nothing there: ⇧⏎ still
  opens a Side Page, and the highlighted row says so.
- The highlighted row: on an open page, "Duplicate ⌘⏎" (⌘ held presses its key in, tinted; a click duplicates), Enter's
  verb with a chevron ("Jump ›"; with ⌘ held on another row, its secondary action), and the ✕ on the far right under the
  pointer.
- Keycaps everywhere in the bar are little glass mechanical keys (an embossed glass top on a darker side); a press
  sends the key down onto its side and back. The ✕ is a squircle.
- Dew Agent's icon, the Dew mark, only on what Dew Agent does: Ask Dew, Summarize, Reword.
- ⌥ Replace's tint is raspberry, the palette's own pink (Magic's or a Custom theme's own accent when it has one).
- A long list ends on a whole row, 8 pt above the card's edge; light mode has a near-opaque fill under the glass.

## How it was measured

The `lsclimb` E2E (run by name on a copy of a large profile) captures every state of the bar, light and dark
(commands, Ask, agents, Site Search, tags, history, a locked Replace), and types queries built from the profile (top sites, distinctive page titles, open pages in other
workspaces, workspace names, commands, plain searches), recording where the wanted row lands, keys to reach it and the
time to build the rows. Each round, the captures were scored against other well-made command bars.

## Not done, on purpose

- **Clicking the sidebar with the bar open** closes the bar; the bar's
  rows still follow the workspace you switch to. Letting clicks through would need the dimmed backdrop gone from the
  sidebar and focus handed back and forth.

## Recent pages switcher (Ctrl-Tab)

Control-Tab works in both shortcut mappings. Hold Control to browse up to 12 recently used pages across visible workspaces; the current page stays first and the first press selects the second row. Private pages appear only from a private workspace. The order stays fixed until the switcher closes.

Tab and Down move forward; Shift-Tab and Up move back. Releasing Control or clicking a row switches pages; Escape cancels. A quick tap switches immediately without flashing the card (150 ms delay). Rows show the favicon, title, another workspace's icon/name, and camera or microphone use. There is no key-hint footer. The two commands can be remapped in Settings; Option-[ and Option-] keep their existing behavior.
