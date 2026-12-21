# Cookies: WebKit ↔ Chromium conversion and the SigmaOS import

SigmaOS (WebKit) keeps its cookies in WebKit cookie stores; Dew (Chromium via CEF) keeps its own
in Chromium profiles. This document covers the engine-neutral conversion layer, the "Import from SigmaOS" cookie
import built on it, the formats and locations it relies on (verified on macOS 27.0 26A5416b), and notes for a future
engine switch. Privacy rule for all of it: cookies are secrets. Code, logs, reports and tests carry counts only;
fixtures are synthetic.

## Layers

| Direction | Code | Notes |
|---|---|---|
| model | `Sources/DewCore/Cookies/CookieRecord.swift` | `CookieRecord` |
| WebKit on disk → model | `BinaryCookiesReader` (`Cookies/BinaryCookies.swift`) | every WKWebsiteDataStore flavor, Safari |
| model → WebKit on disk | `BinaryCookiesWriter` (same file) | viable while no WebKit process uses the store; only the import's self-test writes one |
| model → WebKit live | `CookieRecord.httpCookie` → `WKHTTPCookieStore.setCookie` | viable any time; see limits below |
| WebKit live → model | `CookieRecord(httpCookie:)` ← `WKHTTPCookieStore.getAllCookies` | |
| model → Chromium | `ChromiumCookieRules.prepare` then `BrowserEngine.importCookies(_:profile:)` | `DewEngineCore importCookies…` (CefCookieManager::SetCookie) |
| Chromium → model | `BrowserEngine.allCookies(profile:)` | `DewEngineCore allCookiesForProfile…` (CefCookieManager::VisitAllCookies) |
| flush | `BrowserEngine.flushCookies(profile:)` | CefCookieManager::FlushStore |
| where stores are | `WebKitCookieStores`, `SigmaOSStoreLocator`, `SigmaOSCookieImportPlan` | |
| SigmaOS import | `SigmaOSCookieImportPlan` + `SigmaOSCookieImporter` (`Import/SigmaOSCookieImport.swift`), `ImportSystem+SigmaOS.swift` | counts only |
| between the engines on a Mac | `WebKitCookieFollow` (marks and writes: `WebKitCookieJars`; Chromium's second read: `WebKitCookiePort.verified`) | see "A site's cookies between the engines" |
| live sync | `LiveCookies`: `CookieRecord` ↔ one record per profile and site (`LiveCookieValue`), then `ChromiumCookieRules.prepare` and `importCookies` (`LiveCookies.apply`); WebKit pages' store beside Chromium's (`BrowserEngine.allCookies(profile:in:)`), written with `WebKitCookieRules` | persistent cookies only; never a partitioned one (Limitations); see "Live sync with WebKit pages" |

Readers describe the source faithfully; target-specific changes happen only in `ChromiumCookieRules`,
which returns a `CookieConversionReport` (counts) explaining every cookie that doesn't arrive.
`MockBrowserEngine` implements the three engine methods with an in-memory store (unit tests); engines without a native
path fall back to `setCookies([HTTPCookie])` (`EngineContractDefaults.swift`).

## Formats

### WebKit: `binarycookies` (CFNetwork)

Every WebKit data store on macOS 27 persists cookies in Apple's `binarycookies` file — the default store, identifier
stores and stores kept in a cookie file of their own alike. No SQLite cookie store was found. Layout (verified byte by
byte against files WebKit wrote, see "How it was verified"):

- File: `"cook"`, page count (UInt32 BE), page sizes (UInt32 BE each), pages, checksum (UInt32 BE, sum of every 4th
  byte of every page), footer `07 17 20 05`, length of the trailing plist (UInt32 BE), binary plist
  `{NSHTTPCookieAcceptPolicy: 2}`.
- Page: one per exact domain string. `00 00 01 00`, cookie count (UInt32 LE), record offsets (UInt32 LE), `00 00 00 00`,
  records.
- Record (LE): size, an unknown word (1 for cookies set through the API, 0 for Set-Cookie / JS), flags, "has port",
  offsets of domain / name / path / value / comment / comment URL (0 = absent), expiry and creation (Float64, seconds
  since 2001-01-01), NUL-terminated strings, then a binary plist `{AccessTime: <seconds since 2001>}` (last access);
  partitioned cookies have `{StoragePartition: "<scheme>://<site>", AccessTime: …}` (key order as CFNetwork writes it).
- Flags: bit 0 Secure, bit 2 HttpOnly, bits 3–4 SameSite (0 none, 1 lax, 2 unspecified, 3 strict), bit 5 host-only,
  bit 6 set by JavaScript, bits 9 and 14 always set; partitioned records clear bit 9 and set bits 10, 11, 13.
- Session cookies are never written. CFNetwork caps expiry at 400 days after the cookie was stored (Max-Age of 10 years
  → 400 days, for API, Set-Cookie and `document.cookie` alike).
- SameSite: a Set-Cookie without SameSite is stored as *unspecified*; a cookie set through `WKHTTPCookieStore` without a
  SameSite policy is stored as *none* (the API can't express "unspecified"). Files from old systems have no SameSite
  bits, which also reads as *none*.
- Domains are stored lowercased. `Domain=localhost` stays a domain cookie `.localhost` (Chromium would make it
  host-only).
- A version-1 cookie with a port list and a comment (`NSHTTPCookiePort`, `NSHTTPCookieComment`) was not stored by
  `WKHTTPCookieStore`.

### Chromium

CEF profiles store cookies in `<user data>/Chromium/Default/Cookies` (shared) and
`<user data>/Chromium/Isolated-<first 12 bytes of SHA-256(profile id), hex>/Cookies` (isolated profiles; SQLite,
values encrypted with the OSCrypt key — mock key with `--use-mock-keychain`, Keychain otherwise). The layer never touches
these files: it goes through `CefCookieManager` of the profile's request context.

## Store locations

| Store | Sandboxed app (`home` = `~/Library/Containers/<bundle id>/Data`) | Unsandboxed app |
|---|---|---|
| `WKWebsiteDataStore.default()` | `Library/Cookies/Cookies.binarycookies` (older systems: `Library/HTTPStorages/<bundle id>.binarycookies`) | not verified (CFNetwork's per-app store); avoid |
| `WKWebsiteDataStore(forIdentifier: uuid)` | `Library/WebKit/WebsiteDataStore/<UUID>/Cookies/Cookies.binarycookies` | `~/Library/WebKit/<bundle id>/WebsiteDataStore/<UUID>/Cookies/Cookies.binarycookies` |
| A store with a cookie file of its own, `f` (SigmaOS's stores) | `f` | `f` |

SigmaOS (`com.sigmaos.sigmaos.macos`, sandboxed, system WebKit) kept each account's cookies, and each separate-cookies
workspace's, in a cookie file of its own:

- account store: `Data/Documents/DataStores/<userId>/WebsiteData/cookies.cookies`;
- "separate cookies" workspace: `Data/Documents/DataStores/<userId>/<workspaceId>/WebsiteData/cookies.cookies`;
- private workspaces: non-persistent stores (nothing on disk), a new one per web view — every private page had its
  own cookies (Dew matches this: `ProfileKind.incognito(id: <tab id>)`);
- signed out (`userId == nil`): `WKWebsiteDataStore.default()` (see the table);
- a first launch moved the pre-account `~/Library/Cookies/Cookies.binarycookies` into the account store.

The SigmaOS stores hold no partitioned cookies (verified).

## SigmaOS → profiles

`SigmaOSCookieImportPlan.make(containerDataDirectory:userID:sigmaOSWorkspaces:libraryProfiles:)`:

- account: `SigmaOSSnapshot.userID` (the `UserData` row the SigmaOS import chose); without SigmaOS's store, the account
  directory under `Documents/DataStores` with a cookie file, the most recently written one if several
  (`guessedAccount`);
- account store → `.shared`;
- workspace store → `.isolated(id: <workspace UUID string>)`, which is `Workspace.persistentProfile` for a
  separate-cookies workspace (private workspaces have none): the SigmaOS import keeps workspace UUIDs, so SigmaOS's store and Dew's profile share the key. A store is
  used only if the SigmaOS workspace had `separateCookies` and was not private (SigmaOS used no other directories) and
  Dew's library (active or archived workspaces) still maps that UUID to that isolated profile; others are counted
  in `skippedWorkspaceStores`. Separate-cookies workspaces without a file are `missingWorkspaceStores`.

`SigmaOSCookieImporter.run` reads each store (off the main actor), skips cookies already in the target profile (the
profile's own, newer cookie wins; a re-run imports nothing twice), applies `ChromiumCookieRules`, imports in batches of
500, flushes the profile, and returns per-store counts (`found`, conversion report, `imported`, `rejectedByEngine`,
`unreadable`), labeled "shared" / "workspace" only.

## Mapping

| Attribute | WebKit (binarycookies) | Model (`CookieRecord`) | Chromium (CEF 154) |
|---|---|---|---|
| name, value | UTF-8 strings | same | kept; Chromium rejects `;`/control chars in value, `;`/`=`/control chars in name, leading/trailing blanks, empty name + value, name+value > 4096 bytes, hidden `__Host-`/`__Secure-` in a nameless value → `skippedInvalid` |
| domain / host-only | leading dot = domain cookie, bit 5 = host-only | `domain` with WebKit's dot convention, `isHostOnly` | domain cookies set with `domain=".x"`; host-only with an empty domain against the exact host (else Chromium widens them and rejects `__Host-`). Domain cookies on public suffixes are refused (`rejectedByEngine`); `.localhost` should become host-only (Chromium's rule for non-registrable hosts; not exercised) |
| path | string | `/` if empty | kept (must start with `/`) |
| Secure, HttpOnly | bits 0, 2 | booleans | kept |
| SameSite | 0 none / 1 lax / 2 unspecified / 3 strict | same four values | none/lax/strict/unspecified; **None without Secure → unspecified** (Chromium rejects it; `adjustedSameSite`). Unspecified stays unspecified (Chromium: Lax-by-default, WebKit: sent like None) |
| expiry | Float64 since 2001 (Mac absolute time) | `Date?` (nil = session) | `CefBaseTime` (µs since 1601); session cookies persist (`persist_session_cookies`); expired → `skippedExpired` |
| 400-day cap | at store time | — | at creation; `adjustLifetime` caps expiry at now + 400 days (CEF sets creation = now) |
| creation | Float64 since 2001 | `Date?` | **CEF 154 ignores it on SetCookie**: becomes the import time (readback verified) |
| last access | `AccessTime` in the trailing plist | `Date?` | ignored by CEF on SetCookie; reported on read |
| partition (CHIPS) | `StoragePartition` in the plist | `partitionKey` | CefCookie has no partition field: partitioned cookies are **dropped on import** (`skippedPartitioned`, never widened) and **reported without their key on read** |
| priority | — | `.medium` default | kept: high and low read back from the engine (`sync` E2E, download). A cookie from a WebKit store has none, so it arrives at medium |
| source scheme | — | — | the import URL's scheme: `https` except `localhost`/`*.localhost`/`127.0.0.1` non-Secure cookies (`ChromiumCookieRules.setURL`). Scheme-bound cookies are off in CEF 154 (verified), so this only future-proofs |
| name prefixes | — | `namePrefix`, `prefixViolation` | `__Secure-` needs Secure; `__Host-` needs Secure, host-only, path `/` (case-insensitive) → `skippedPrefix` |
| ports, comment, set-by-JS | not persisted / bit 6 | not modeled | — |

Model → WebKit: Dew has no rules for it (WebKit routing hands cookies over as `HTTPCookie`s through `importCookies`).
`BinaryCookiesWriter` writes creation (or `now`), last access (or
creation) and the flags exactly as CFNetwork does (unit test compares with WebKit's own files).

## Running the import

- UI: setup's import step and the import window's SigmaOS row ("Import from Browser", the last row when SigmaOS is
  installed) import workspaces, pages and history, then the cookies of the account store and every separate-cookies
  workspace (the page counts the signed-in sites).
- **SigmaOS's folder, kept by macOS.** macOS keeps a sandboxed app's container from apps of another team, and SigmaOS
  is another team's app, so on macOS 27.2 every read of the store, its sidecars and the cookie stores fails with
  "Operation not permitted", with no prompt (`fileExists` still answers). The import used to fall back to an open panel
  on `Model.sqlite` that listed all three files: a picked file opens only itself, so `Model.sqlite` failed on its
  sidecars ("Dew couldn't open that file."), `-wal` wasn't a database, and once all three had been picked it worked,
  without the logins, which no pick reached. Now, when Dew can't list the container's `Data`
  (`BrowserImportLocator.dataDirectory`, `SigmaOSStoreLocator.dataDirectoryToRead`), the import shows the Authorize
  panel (`ImportFolderPanel`, "Click **Authorize** to import from SigmaOS") on `Data`; one pick lets Dew read everything
  in it from then on (a relaunch, files SigmaOS writes later). Closed, or authorized but still kept: the page says Dew
  needs the folder, with Try again. Already readable (granted before): no panel (`SigmaOSFolderAccess`).
  Probed in a SIP-on macOS 27.2 VM with real clicks: Authorize on the container itself returns OK and grants nothing; on
  `…/Application Support/SigmaOS` it opens the store but not the cookie stores; on `Data`, all of it. E2E `account/setup:
  SigmaOS here comes right after the default browser*`; unit `SigmaOSStoreLocatorTests.testDataDirectoryToRead`.
  An import run again adds nothing twice (`SigmaOSImportService` skips what's here), and logins Dew has win. The
  import window's SigmaOS row ("Import from Browser") brings the logins again on request.
  Checked on macOS 27.2 only; on 15 and 26 the first listing may raise macOS's "access data from other apps" prompt
  first (the old file panel relied on a pick there too).
- Reading SigmaOS's container needs the macOS "access data from other apps" consent for the (stably signed) app build.
- The profile must not be open in another instance (Chromium's profile lock and the app's database), and the import
  must run with the same `--use-mock-keychain` setting as that profile's normal launches: Chromium encrypts cookie
  values with the keychain-derived key, so cookies written under the other mode are unreadable later.

## SigmaOS saved passwords (the signed helper)

SigmaOS kept each saved login in its own keychain access group (`com.sigmaos.shared`), which only code signed by SigmaOS
may read, so passwords can't ride the cookie/profile import above. SigmaOS lets Dew ship a helper for this, signed by
SigmaOS: `PasswordsExport.app`, kept prebuilt in `Private/` (only Dew's own builds have it) and shipped inside Dew at
`Contents/Library/PasswordsExport.app`, reads the group and hands the logins to Dew over a private, user-only unix
socket (`SigmaOSPasswordImporter`, parsed in `DewCore`'s `SigmaOSPasswordImport`). Both ends check the
other's signature on the live socket before a credential moves: the helper admits only its verified caller, and Dew
admits only the helper it launched.

The helper has two read commands over that same verified socket: `serve` sends the logins, and `count` sends only how
many SigmaOS logins exist — metadata (`kSecReturnAttributes`, never `kSecReturnData`), no secret read. Dew uses `count`
with no Touch ID to decide whether to show the SigmaOS source in the password import sheet and whether the "Bring over
your SigmaOS data?" offer names saved passwords: both only when the count is above 0. A count that can't be taken is
treated as unknown — the source stays hidden and passwords go unmentioned, with no error for a background check. The
count is taken off the main thread just before the sheet or the offer shows, never at startup.

- **What's pinned.** The helper answers exactly one caller — identifier `com.dewbrowser.macos`, a Developer ID
  signature, Dew's release team (both the Developer ID intermediate and leaf markers, not just the team OU). There is no
  dev/debug clause. The helper is signed by SigmaOS, and Dew embeds that signed build as it is, never re-signed; a timestamped
  signature keeps validating after the certificate expires. A
  tree without the signed helper (the published one) builds without it and never offers SigmaOS passwords: the count
  comes back unknown and is treated as none, so setup counts no SigmaOS passwords, and the import sheet and the SigmaOS
  offer don't mention them. The flip side is a hard constraint: any change to Dew's bundle id or signing team breaks
  SigmaOS password import, since the helper's trust in its caller is fixed when SigmaOS signs it, and a build signed by anyone else never
  gets it.
- **Verified.** Dew's import code — the helper launch, the signature checks, the keychain-group read and the metadata
  count, plus the wrong-caller deny on both — ran against the signed helper in a stand-in with Dew's release identity
  on macOS 15, 26 and 27: the count returned the right number, no secret, and refused a non-Dew caller. The import
  sheet, its Touch ID gate and the count parser are covered by unit tests. And a Dew release that nests the helper was
  notarized (stapled, `spctl` accepted), confirming the nested Developer ID code passes notarization; a helper with the count command,
  signed by SigmaOS the same way, keeps that shape, so no new submission.

## How it was verified

- A probe app, not in this repository: a windowless, sandboxed, ad-hoc signed helper (never `open`ed, no UI). `probe
  write <store> <server>` sets a synthetic set (API, Set-Cookie from `server.py` on 127.0.0.1/localhost,
  `document.cookie`) in a default, identifier (`forIdentifier:`) or own-file store (laid out as SigmaOS's) and
  flushes; `probe collect` copies the container's stores to `/private/tmp/dew-cookieprobe`; `probe install <store>
  <file>` loads a file into a store and dumps `getAllCookies`. `run-writer-check.sh` writes a store with
  `BinaryCookiesWriter` and checks that WebKit returns all 163 synthetic cookies with the same path, value, flags,
  expiry, creation and SameSite, in all three store kinds.
- WebKit write → our reader: `Tests/DewCoreTests/Cookies/Fixtures/webkit-macos27-*.binarycookies` are files WebKit
  wrote (synthetic); `BinaryCookiesTests` checks every attribute, that the writer's flags equal WebKit's, that the
  trailing plists are byte-identical, and a lossless re-encode.
- Unit tests: `BinaryCookiesTests`, `CookieConversionTests`, `SigmaOSCookieImportTests` (plan mapping, shared/isolated,
  re-run, unreadable store, summary never contains cookie data), `SigmaOSCookieParserTests`.
- Engine self-test `cookieimport` (`Tests/Fixtures/engine/run-selftest.sh cookieimport`): a synthetic SigmaOS
  container (account store + one separate-cookies workspace) imported with the app's `SigmaOSCookieImporter` into the
  real engine; `/echo` on `127.0.0.1` and `localhost` in a shared and an isolated tab must receive exactly the right
  cookie names (host-only per host, path scoping, HttpOnly hidden from `document.cookie`, no cross-profile leak),
  `allCookies` must return every attribute, domain vs host-only via the engine's URL cookie lookup, a re-run imports
  nothing. Observed: Secure cookies are sent to `http://127.0.0.1` (loopback counts as secure); a non-Secure cookie
  imported through an https URL is still sent to http (no scheme binding); a CDP-set partitioned cookie is visible to
  CEF's visitor without its key; creation time is not kept by CEF.

## Limitations

- Chromium side via CEF: creation / last-access time become the import time, partition keys
  can be neither written nor read. Partitioned cookies are skipped on import and would read back as unpartitioned, so
  live sync never sends one: without its key it would load as an ordinary cookie on the other Mac.
- WebKit → Chromium SameSite: WebKit sent unspecified-SameSite cookies cross-site; Chromium treats them as Lax. Embedded
  cross-site logins that relied on such cookies (or on non-Secure `SameSite=None` ones) need a new sign-in there.
- Cookies Chromium refuses (values with `;`, public-suffix domains, broken prefixes) are counted, not converted.
- Session cookies: WebKit never persisted them, so SigmaOS sessions that lived only in memory are gone.
- WebKit writer: partition keys were honored on load only for an IP-literal site (`http://127.0.0.1`); domain sites
  loaded unpartitioned, so a writer must drop partitioned cookies. The file must be written
  while no WebKit process uses the store; `WKHTTPCookieStore` can't express unspecified SameSite (stored as none),
  drops port lists, and caps lifetime at 400 days from the time it is set.
- Only the account the SigmaOS import chose is imported; other accounts' stores are ignored.

## Live sync with WebKit pages

Each Mac has up to two stores per profile: Chromium's, and WebKit's once a WebKit page was made (`RoutingEngine`).
The account has one set per profile and site, whichever engine it came from. Nothing is copied between the two stores
on a Mac by sync.

- **Up.** Each cookie check reads Chromium's store, and WebKit's while the WebKit engine runs (below). A site WebKit's
  store has had keeps a mark (`LiveCookieJars`, local only): a hash of each cookie of
  each engine's set as last read or written, and the engine whose set is this Mac's (the lead). Each hash is an HMAC
  of the whole cookie (name, domain, path, value, expiry and attributes) with a random key of this Mac's
  (kept with the marks), cut to 6 bytes: nothing of a cookie or its site can be told from it, not
  even by trying common names. The key is saved with the marks; with none, a new one starts with no marks, as a first
  read. A site with no cookies left in
  either engine keeps no mark, so marks stay at about 15 bytes a cookie: a profile with 300 such sites of 10
  cookies in each engine keeps about 100 KB. The engine whose set
  changed since its mark goes up; both changed, the engine its two stores are made level from
  (`WebKitCookieFollow.lead`, below: a page open in one engine only, else the site's latest load), else the engine the
  site opens in on this Mac (`WebKitRouting.engine(forSite:profile:)`); neither, the lead's. In the lead any change counts; in the other engine
  only a cookie it gained or changed, never one it lost: its cookies of the site aren't the account's set, and one of
  them expiring while the site is used in the other engine would otherwise send its older set, or an empty one, over
  the account's, and sign the other Macs out. A sign-out there that only deletes cookies doesn't go up either; the next
  sign-in does. Hashes, not a comparison with the account's set: WebKit never reads back exactly what was written (no
  "unspecified" SameSite, no priority), so two stores of one site would otherwise each look changed against the other's
  set, and go up in turn forever.
- **Where marks are kept** (`LiveCookieMarks`, the one type that reads and writes them): the account's settings
  (`AccountCookieMarks`), the marks, whether a read kept them and the key in one setting, written whole, beside the
  marks that keep a site's two stores level (below). They describe this Mac's stores, not the account's rows, so they
  stay while Cookies sync is off and across a reset or a join of the sync account. They never leave the Mac: settings
  sync sends only the settings it names. A check keeps its marks before it notes the change. If it stops between the two, the
  next check finds the change still: the mark keeps which engine's set is this Mac's, and the change is against the
  account's set.
- **The first check of a build with this** (no marks kept yet): a WebKit set goes up only for a site the account
  has no set for; otherwise the account's stays and WebKit's becomes the mark. After it, a WebKit set with no mark is
  new, and goes up.
- **WebKit's store before its first page.** A check never makes the WebKit engine to read its stores (making it opens
  a data store for every profile): until a WebKit page makes it, WebKit's store isn't read
  (`LiveCookieStore.cookiesIfOpen`, nil). What it holds may have changed since live sync last read it (pages in a run
  with Cookies sync off, or after the last check before a quit or a crash), so while it isn't read a site with no mark
  that Chromium hasn't got isn't taken as gone (`unread`), a site with a mark is Chromium's when Chromium's change
  counts and otherwise waits (`held`), and a Chromium change of a site that opens in WebKit waits too: WebKit's own
  change would be its set. No empty set goes up for any of them. A check that would leave out a sign-out that way (the
  account has cookies for the site) opens WebKit's store and reads it first, so the sign-out goes up at once: at most
  once a run, since the store stays open after it, and only for a whole Chromium sign-out of a site WebKit never held;
  other launches never make the WebKit engine. The first check that reads WebKit's stores is the one that seeds the
  marks.
- **A store before it has read its cookies.** On macOS 15 and 26, a WebKit store opened in a new process answers no
  cookies, its cookies still on disk, until a page on it loads. The WebKit engine lists a store's cookie records once
  before its first cookie read or write (`WebKitBrowserEngine.readyCookies`), which makes them right, so every read
  through it is a true one.
- **Down.** Another Mac's set is written into the engine the site opens in here, and into the other engine too when its
  store holds the site's cookies (neither keeps an older sign-in). What's read back from the engine the site opens in
  is this Mac's set. WebKit's store, when its engine isn't running, is opened (the engine made, as a page would) only
  for a site that opens in WebKit or whose mark says WebKit has its cookies; one never made isn't made at all.
- **WebKit's rules** (`WebKitCookieRules`): Chromium's (validity, prefixes, 400 days, no partitioned cookie), and a
  cookie with no SameSite is written as Lax, never as WebKit's None. An expired one deletes (`deleteCookie`).
- Before each check reads the stores, the sites whose cookies follow them between the engines are brought level
  (`LiveSyncService.beforeCookieCheck`, below), so the two stores of a joined site hold the same set.
- Partitioned cookies can't be told on Chromium's side (Limitations); WebKit's say their partition (below), and never
  sync.

## A site's cookies between the engines

On a Mac, a site's cookies follow it between Chromium and WebKit (`WebKitCookieFollow`), with or without sync.

- **Which sites.** A site joins in a profile the first time a page of it opens in WebKit there (its Engine row, "WebKit
  for everything", Open in WebKit, the DRM list). A DRM-list service's sign-in hosts join with it
  (`DRMRouteList.cookieHosts`). A site that never opened in WebKit is Chromium's alone, and nothing reads it. Private
  profiles never join.
- **The join.** Chromium's cookies of the site that WebKit's store lacks go in; what WebKit's store already has stays
  and goes to Chromium. Nothing is deleted.
- **Before the first request.** A WebKit page's main-frame navigation (a new page, an engine switch, a link, a typed
  address, Back, a form post, a redirect, a pop-up's first load) holds WebKit's policy answer until the site's writes
  are done (`BrowserHandleDelegate.browser(_:workBeforeRequestOf:)`). A new WebKit page's load starts at once, so
  WebKit's process and page start while the check runs; only that answer waits. Same-site subresources come after it, so they
  have the cookies too; third-party ones don't need them (WebKit as Dew runs it blocks third-party cookies). It waits
  only while something goes into WebKit's store for it: with nothing new in Chromium for the site (none of its
  cookies, no change since its mark, no session cookies to bring back), the request goes once Chromium's store is
  read, and the rest of the check comes after it. A Chromium page of a joined site (an engine switch, a new page)
  waits the same way, for what goes into Chromium's store: when WebKit's cookies of the site may have changed since
  the last check (below), or while a WebKit page of the site is open (it can change them with no load, and macOS 26
  reports none of it). With no change in WebKit's set since the site's mark, its request goes once WebKit's store is
  read. Never in a run with no WebKit engine (WebKit's store isn't read until one runs). A Chromium page's own link
  into a joined site can't be held: the next check carries what it changed.
- **Reads.** Each store's read converts only the cookies whose domain can be one of the sites' (a suffix test before
  the exact one). Every check reads both stores, WebKit's while Chromium's is read; nothing is kept from an earlier
  check's read. WebKit's change reports (`WKHTTPCookieStoreObserver`) only mark sites for a check (below): WebKit
  doesn't report every change (macOS 26 reports no cookie a page sets, by script or response).
- **Which way.** Each joined site keeps a mark (`WebKitCookieJars.Mark`): a hash of each store's set as last made
  level (never a cookie), and the engine of its latest load. The hash is of each store's set as the check first read
  it, with what the store has after the check's writes for the cookies it wrote alone: a cookie another page sets
  after that read isn't taken as level, so the next check carries it (one the check would have written isn't
  written, and the site keeps its old mark). The account's settings keep every joined site's mark, a
  site's with no cookies in either store too. The store that changed since the
  mark is copied into the other (`mirror`: what it lacks or keeps otherwise is written, what only it has is deleted).
  Both changed: the engine that alone has a page of the site open leads, else the site's latest load's (this run's
  latest document, else the mark's); with pages in both,
  nothing is written until one closes. Each store is read again just before its writes (WebKit's not when the check's
  own read of it was its last wait and nothing waited since, so a new read would be taken at the same point): a cookie a
  page set since the first read stays, and the site keeps its old mark for the next check. This holds on macOS 26 too,
  where WebKit reports no change: it rests on when the read was taken, not on change reports.
- **A cold WebKit store.** On macOS 15 and 26, a saved WebKit store opened in a new process reads as having no cookies
  until a page on it loaded, whatever it holds. The engine readies a store before its first cookie read or write (it
  lists its cookie records once), and starts that for each profile with joined sites (and the default one) as soon as
  the WebKit engine is made. Every read is of a
  readied store, so an empty one is true (a sign-out or a data clear) and goes like any other change. A store that
  still lost a join's writes (it said it stored them, and the read after has none of them) leaves the site without a
  mark, so its next WebKit load copies again.
- **A load waits at most 3 seconds** (`loadWait`): past it, the page loads as things are and the copy goes on.
- **When.** Before a page's request, as above; every 5 minutes for the sites loaded this run; before live sync reads
  the stores; and at quit (or an account switch), bounded at 1.5 s, followed by a write of WebKit's stores to disk
  (WebKit's private `_flushCookiesToDiskWithCompletionHandler:`, bounded at 1 s, skipped where WebKit lacks it).
  A joined site's load in one engine checks it when the other may have changed it since: a page of the site committed
  there (a tab, or Dew's own Google sign-in window), or Dew wrote its cookies there from outside a page (another Mac's
  set from live sync, an import: `RoutingEngine.onCookiesWritten`); for WebKit also a change its store reported while a
  WebKit page of the site was open, and for a Chromium load any open WebKit page of the site. Chromium reports no
  cookie changes, so one an extension makes (`chrome.cookies.set`) reaches WebKit at the 5-minute check or the site's
  next Chromium load. A WebKit page that changes a cookie with no load and closes before the site's next Chromium page
  carries it at the next check on macOS 26 (it reports no such change).
- **Session cookies.** Chromium keeps them across launches (`persist_session_cookies`); WebKit loses them at quit. At a
  joined site's first WebKit load of a run, Chromium's come back first. Once the run's WebKit engine is made (never
  at launch, and never to do this), a warm-up a second later reads Chromium's store once per profile and brings back
  the session cookies of every joined site with some there; from then on a joined site's first WebKit
  load waits for none (one with none in Chromium was never due one). A load before the warm-up waits for its own
  site's alone. After a switch of account, the next account's warm-up starts as its profiles open, once the run has a
  WebKit engine, before any WebKit page of it. Session hashes are compared within a run only, so WebKit's losing them is never a sign-out copied
  into Chromium.
- **Partitions.** Every copy of a Secure cookie into WebKit is checked against DevTools' `Network.getAllCookies` (the
  second read `WebKitCookiePort.verified` takes; partitioned and opaque cookies are Secure, so a site's copy with none
  needs no check, and neither does a join that copies nothing): no partitioned or opaque cookie goes, and a read the two
  disagree on copies nothing that time. With no Chromium page of the profile open, a hidden one is made for the read and
  kept a minute; when the WebKit engine is made, a profile whose joined sites had Secure cookies gets it at once.
  WebKit's own read says a cookie's partition (`StoragePartition` in `HTTPCookie.properties`, verified on macOS 26.6
  and 27.2; macOS 15.7 stores a first-party partitioned cookie as a plain one and drops third-party ones), so a
  partitioned WebKit cookie never goes to Chromium or sync.
- **Limits.** Local storage, IndexedDB and service workers don't move. A storage access grant isn't copied. A service
  worker that starts before the site's first page of the run sends what the store had. A change a Chromium page made
  by its own link reaches WebKit at the next check or WebKit load, whichever is first.

## Engine-switch design notes

Switching between Chromium and a future WebKit engine without logging out:

1. Key every profile identically on both sides: Chromium `.shared` / `.isolated(id: workspace UUID)`; WebKit
   `WKWebsiteDataStore(forIdentifier:)` with a fixed UUID for shared and the workspace UUID for isolated stores
   (explicit paths, see the table; avoid the unsandboxed default store).
2. Export from the running engine (`allCookies(profile:)`), convert with the target's rules, and write while the target
   engine is stopped: `BinaryCookiesWriter` into the identifier store's `Cookies/Cookies.binarycookies`, or at the next
   start through `WKHTTPCookieStore.setCookie` (also carries session cookies; needs the store live). For WebKit →
   Chromium, `BinaryCookiesReader` on the store file (or `getAllCookies`) then `importCookies`.
3. Merge policy: `ChromiumCookieRules.prepare(existing:)` keeps the target's own cookies; for a switch that should
   mirror the source, clear the target profile first instead.
4. Partitioned cookies: CEF can't report partition keys. Before exporting Chromium → WebKit, identify them through
   DevTools (`Storage.getCookies` / `Network.getAllCookies` on a page of that profile) and drop them, or accept that
   they are dropped only when the key is known.
5. Keep counts-only reporting (`CookieConversionReport`) and run the switch with the profile closed in every other
   process.
