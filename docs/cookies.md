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
| between the engines on a Mac | `WebKitCookieFollow` (marks and writes: `WebKitCookieJars`; Chromium's notices: `RoutingEngine.watchChromiumCookies`) | see "A site's cookies between the engines" |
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

- Chromium side via CEF: creation / last-access time become the import time, and partition keys can't be written.
  Partitioned cookies are skipped on import. They are read with their key only through engine patch 0119
  (`dew_cookies_v1`, `BrowserEngine.knowsCookiePartitions`); live sync and the follow leave out every cookie with a key.
  With the patch, a read never falls back to CEF's read (`BrowserEngine.readCookies`): a profile still loading is
  waited for, a read the network service dropped is asked again, and past that (3 tries, 15 s) the read fails, so the
  follow's check and live sync's check or write stop rather than take a store as empty or its partitioned cookies as
  plain.
  Without the patch CEF's read gives them as plain cookies: live sync can then send a persistent partitioned cookie as
  an ordinary one, and the follow leaves every Secure cookie out (below).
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

- **Up.** Each cookie check (one as the checks start, after a launch's first sync or when Cookies sync turns on, then
  one every 5 minutes, and one at quit) reads Chromium's store, and WebKit's while the WebKit engine runs (below). A site WebKit's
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
- **A change just before a quit.** The quit reads the cookies once more (`LiveSyncService.cookiesAtQuit`), after the
  follow's last check (below), so a sign-out it copied between the engines counts, and before the engine shuts down.
  What changed goes up then, before the engine shuts down, so nothing of it runs once the engine is gone; no other
  cookie check starts or notes anything from then on. The read and the upload have 1 s in all
  (`AppDelegate.quitCookieLimit`); at the limit the one under way is canceled, and quitting never waits longer. A read
  cut off notes nothing. An upload cut off, or with no connection, leaves the changes pending, each with the time it was
  made, saved with the quit's last state: the next launch's first sync sends them. A set the server took before the
  cut-off comes back refused as based on an older set, and so does one over another Mac's newer change, which stays:
  neither goes in twice nor wins over a later change. The quit's read takes WebKit's store only if this run opened it
  (a WebKit page): it never starts WebKit for this. It doesn't run with Cookies sync off, while sync waits (a join, the
  account's key, a reset, an update), before the launch's first sync, or at an update's restart, whose next launch
  sends the change a moment later. Its sync sends and takes in, and applies nothing to the engine or the windows: the
  other Macs' cookies, pages and settings it takes in are applied at the next launch (their history visits and history
  clears go into this Mac's history, as at any sync). A crash or a force quit has no quit check: a change after the last check goes up at the
  next launch's first check, in either engine (WebKit's store is opened for it when it may hold something unsent:
  below).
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
- **WebKit's store before its first page.** A check makes the WebKit engine to read its stores (making it opens a
  data store for every profile) only when one may hold something unsent (below): otherwise, until a WebKit page makes
  it, WebKit's store isn't read
  (`LiveCookieStore.cookiesIfOpen`, nil). What it holds may have changed since live sync last read it (pages in a run
  with Cookies sync off, or after the last check before a quit or a crash), so while it isn't read a site with no mark
  that Chromium hasn't got isn't taken as gone (`unread`), a site with a mark is Chromium's when Chromium's change
  counts and otherwise waits (`held`), and a Chromium change of a site that opens in WebKit waits too: WebKit's own
  change would be its set. No empty set goes up for any of them. A check opens a profile's WebKit store and reads it
  first, as its first page would, when it may hold something unsent: its note is set (`WebKitCookieNote`, below), or
  the check would leave out a sign-out (the account has cookies for a site WebKit never held, and Chromium has none).
  At most once a run, since the store stays open after it, and only for those profiles; other launches never make the
  WebKit engine. The first check that reads WebKit's stores is the one that seeds the marks.
- **The note** (`WebKitCookieNote`, in the account's settings beside the marks): whether a profile's WebKit store may
  hold a change not yet sent. Two counts per profile, saved at once: `noted` grows at each WebKit document of the
  profile (a popup's or Peek's too), at its commit, before the page's scripts run, and at each change its store reports
  (`observeCookieChanges`): a change can come with no WebKit page open (a late response, a keepalive request or a
  service worker after the last page closed), and Dew's own writes report too, which only costs the next launch a read.
  A check that read the store, left nothing of the profile's cookies waiting to go up or for the next read (a site
  whose set another Mac changed during it) and found no WebKit page of it open, a popup or Peek included (an open page
  can change its cookies unreported or before its report comes) sets `sent` to the `noted` it read before its read. Set while `noted` is ahead: a document committed during a check keeps it,
  and a change a check found clears it only at the check after its push, so a kill in between leaves it set. Cookies
  sync off, nothing reads it (the checks don't run).
- **A store before it has read its cookies.** On macOS 15 and 26, a WebKit store opened in a new process answers no
  cookies, its cookies still on disk, until a page on it loads. The WebKit engine lists a store's cookie records once
  before its first cookie read or write (`WebKitBrowserEngine.readyCookies`), which makes them right, so every read
  through it is a true one.
- **Down.** Another Mac's set is written into the engine the site opens in here, and into the other engine too when its
  store holds the site's cookies (neither keeps an older sign-in). What's read back from the engine the site opens in
  is this Mac's set. WebKit's store, when its engine isn't running, is opened (the engine made, as a page would) only
  for a site that opens in WebKit or whose mark says WebKit has its cookies; one never made isn't made at all.
- **One job at a time** (`CookieTurns`). WebKit writes a set cookie by cookie, so a read between two cookies would find
  a site half old, half new. Each profile's stores are read or written by one job at a time: live sync's writes of
  another Mac's sets, a wave of whole sites at a time (both engines' writes of a site, then read back), its checks'
  reads, and the checks that keep a site's cookies level between Chromium and WebKit. A wave ends after
  `LiveCookies.writeWave` sites or about 200 ms, live sync asked before each, so a page's load (served before waiting
  background jobs) and an account switch wait for one wave at most, and a stop leaves no site half written. A turn
  lasts 10 s at most: a store that never answers then holds nobody up, and its job writes and marks nothing more. A
  site written and not yet applied stays out of the checks; a page's change to it after its wave was read back is this
  Mac's change and goes up.
- **On disk first.** A store keeps a change in memory for a few seconds before writing it. A change goes up, and
  another Mac's set counts as applied, only once each store holding it confirmed it's on disk (WebKit's private
  `_flushCookiesToDiskWithCompletionHandler:`, Chromium's `FlushStore`), waited for up to 10 s outside the turn. So a
  kill that loses it neither leaves the account with a change this Mac no longer has nor reads the old set back at the
  next launch as this Mac's change. A check flushes only the stores whose own change of a site it notes, sends or
  marks, and a store that doesn't confirm holds back only those sites (both stores, for a site whose mark covers both):
  they go up at a later check, and the profile's other sites go on. A set written into a store that doesn't confirm
  stays unapplied and is written again, and so does one whose write was cut short (stopped, or its turn's lease ran
  out). Chromium's flush doesn't confirm when there's no cookie manager to flush or it refuses. A check also leaves out
  a site another Mac's set was written into after it began, applied by its end or not (an apply that ends during its
  read, its flush or its off-main work): its read may be the set from before, and the next check reads the site
  again. A WebKit with no such flush (`CookieFlushResult.noFlush`: a macOS whose WebKit
  lacks it, or a later one that drops it) can never confirm, so its changes count at once, as before the flush, without
  that protection: a kill within a few seconds of a change can still lose it.
- **WebKit's rules** (`WebKitCookieRules`): Chromium's (validity, prefixes, 400 days, no partitioned cookie), and a
  cookie with no SameSite is written as Lax, never as WebKit's None. An expired one deletes (`deleteCookie`).
- Before each check reads the stores, the sites whose cookies follow them between the engines are brought level
  (`LiveSyncService.beforeCookieCheck`, below), so the two stores of a joined site hold the same set.
- Partitioned cookies never sync: Chromium's read says their partition with engine patch 0119 (Limitations), and
  WebKit's always does (below).
- **Chromium's notices.** With patch 0119 Chromium says which registrable domains' cookies changed in a profile
  (`dew_cookies_watch_v1`, gathered over 250 ms), and a notice starts a cookie check 10 s later, or 60 s after the
  last cookie check began (a notice's or the 5-minute one), whichever is later (`LiveSyncService.cookiesChanged`,
  `cookieChangeDelay`, `cookieChangeSpacing`); every notice meanwhile joins it, and it reads what they changed. A
  sign-out in a Chromium page goes up about 10 s later, and a page renewing its cookies all the time costs at most one
  check, and one upload, a minute. The 5-minute check stays.
  The engine keeps one watch per profile, so live sync and the follow share it (`RoutingEngine.watchChromiumCookies`:
  live sync asks for every site, the follow for its joined ones, and each hears its own). Watching every site,
  Chromium names a change by its registrable domain with private registries (`shop.myshopify.com`), which can be
  narrower or wider than Dew's site (`myshopify.com`): the follow hears its own site's name. After Chromium's network
  service goes, the watch listens again every 200 ms, then every 5 s, until it works. WebKit's reports (below)
  start the same check.

## A site's cookies between the engines

On a Mac, a site's cookies follow it between Chromium and WebKit (`WebKitCookieFollow`), with or without sync.

- **Which sites.** A site joins in a profile the first time a page of it opens in WebKit there (its Engine row, "WebKit
  for everything", Open in WebKit, the DRM list). A DRM-list service's sign-in hosts join with it
  (`DRMRouteList.cookieHosts`). A site that never opened in WebKit is Chromium's alone, and nothing reads it. Private
  profiles never join. It holds with WebKit routing's switch off too: the bar's Try in WebKit opens a WebKit page, and
  its site joins and follows the same way (only an engine that makes no WebKit pages runs none of this).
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
  the last check (below), or while a WebKit page of the site is open or has been since the mark (it can change them with
  no load). It goes at
  once, before either store is read, while WebKit's store is known unchanged since the site's mark: no change reported
  or written there since the mark's read began (Dew's own writes there, another Mac's set, count from before the write
  starts), and no WebKit page of the site open in the profile since the mark's read began: on screen or hidden, a
  pop-up, a mini-window's, or the page an engine switch or Back is leaving, which is no longer its tab's but stays live
  under the switch's cover until the new page draws (a page frozen for Back has no document, so it doesn't count). macOS
  27 reports every change, a page's own too (a response's or a script's), but some time after the store has it (up to
  about 120 ms measured on a busy Mac); macOS 15 and 26 report none a page makes. Either way a sign-in or sign-out a
  page just made, open or just closed, would go out with the load as the old cookies, and the answer, setting a cookie
  in Chromium, would be copied back over it. Otherwise its request goes once WebKit's store is read and shows no change
  since the mark: about 2 to 3 ms more per Chromium load while a WebKit page of the site is open, up to about 400 ms
  measured on a very busy Mac, and one such read for the first Chromium load after the site's last WebKit page closed
  (about 1.3 ms median measured, under 2.4 ms); that read takes the mark again, so the load after it goes at once. A load that joins a check under way whose WebKit read began before WebKit's
  latest change waits for that check, then for one of its own. Never in a run with no WebKit engine (WebKit's store isn't read until one runs). A Chromium page's own link
  into a joined site can't be held: the next check carries what it changed. A page an engine switch left, frozen for
  Back, comes back (Back, Forward) and loads its entry again only once the site's cookies are ready in its engine,
  either way: what the other engine's page changed meanwhile comes with that load. A freed Chromium page, shown,
  loads again at once, so it shows only once they are, with the page it replaces over it until it draws. A WebKit page waits there
  too rather than at its policy answer, since its entry comes back from its saved state. While its load waits, a page
  shows its old document and isn't counted as an open page of the site: with both stores changed, the site's latest
  document leads, not the page coming back.
- **A change the load missed.** A load goes at once only with no WebKit page of the site open since the mark, but WebKit
  can still change the site's cookies then without a page of it: a service worker, a third-party cookie set from
  another site's page (WebKit as Dew runs it blocks those by default; partitioned ones never cross), a request that
  outlives its page. Such a change is reported late on macOS 27 (above) and not at all before, so a load in that window
  goes with the old set. The check after the load carries WebKit's change to Chromium. When the
  load's answer changed the site in Chromium too, both stores changed since the mark, and the usual rules decide: the
  engine with the only page of the site open leads, here the load's, so a new sign-in is lost in both engines.
- **Reads.** Each store's read converts only the cookies whose domain can be one of the sites' (a suffix test before
  the exact one), and sorts them by site, with each site's hashes, off the main thread in one pass; the marks' hashes
  and their save are worked out off it too, and a mark is kept only if the site's mark didn't change meanwhile. Every check reads both stores, WebKit's while Chromium's is read; nothing is kept from an earlier
  check's read. WebKit's reports only start or mark checks (below), and say a store changed, never that it didn't.
- **WebKit's reports.** On macOS 27 WebKit's store reports every change of a page's (`WKHTTPCookieStoreObserver`): by a
  response, a script, a redirect or a service worker, HttpOnly or not, set or deleted. On macOS 15 and 26 a
  profile's store stops reporting for the rest of the run at the first read of its cookies, by Dew or by a page's
  script, and an observer added again hears nothing, so there Dew hears the pages themselves (`WebKitPageCookies`). A listener
  for request timings, in every frame, in Dew's own world, says once that the page asked for something, and Dew answers
  when the load is over (after 5 s at most), or after 250 ms on a loaded page; only then does the listener name the
  origins of the page's site it asked. So nothing is sent for each request, and a load isn't slowed. Dew's answer says
  which site that is, and from then on a request to another site is passed over, so an ad's frame that keeps asking its
  own servers says nothing more. A script's cookie
  (the Cookie Store API's `change` event) and a load of the page, with the addresses it was redirected through, are
  told the same way, a load with its page's own word where that came first (one look for both). Such a word doesn't say
  that a cookie changed: Dew reads what WebKit would send each of those origins, a small read each (a cookie that
  several addresses get counts once), and goes on only when it differs from the last look
  (`WebKitCookieFollow.webKitPageSaid`), and only while Cookies sync is on or the site, joined, is open in Chromium.
  A site whose pages keep asking is looked at once a second at most, after five looks at once, so a change there can take
  a second longer; no look starts while the site's last read hasn't answered. The names come from inside the page's
  process, so Dew drops each that isn't of the page's own site, and takes 8 of the rest. They stay in memory, never
  logged or saved; a private window's pages have no listener. Not heard there: a request with no whole answer (cut off,
  stopped, refused by CORS), a worker's, a script's cookie on a plain http page (no Cookie Store API), a cookie for one
  subdomain alone past those 8 (or any named while over 16 addresses already wait for a look), the hosts a request was redirected through between its first and its last, and a page
  run without Dew (developer mode), whose scripts all stay out. The checks at loads and every 5 minutes bring those.
- **Which way.** Each joined site keeps a mark (`WebKitCookieJars.Mark`): a hash of each store's set as last made
  level (never a cookie), and the engine of its latest load. The hash is of each store's set as the check first read
  it, with what the store has after the check's writes for the cookies it wrote alone: a cookie another page sets
  after that read isn't taken as level, so the next check carries it (one the check would have written isn't
  written, and the site keeps its old mark). The account's settings keep every joined site's mark, a
  site's with no cookies in either store too. The store that changed since the
  mark is copied into the other (`mirror`: what it lacks or keeps otherwise is written, what only it has is deleted).
  Both changed: the engine whose protected (HttpOnly) cookies changed leads, whatever pages are open: the one whose set
  of them changed (a cookie added or gone: a sign-in or a sign-out from the site's server), else the one whose values
  of them changed, a renewed expiry alone not counting. The mark keeps a hash of each for this. So a protected cookie
  gained or lost on one side beats a sign-in on the other that only gave a protected cookie a new value, even with only
  the sign-in's page open. When both stores' sets of protected cookies changed, or neither's did and both or neither
  changed their values, the engine that alone has a page of the site open leads, else the site's latest load's (this
  run's latest document, else the mark's); with pages in both, nothing is written until one closes. Each store is read again just before its writes (WebKit's not when the check's
  own read of it was its last wait and nothing waited since, so a new read would be taken at the same point): a cookie a
  page set since the first read stays, and the site keeps its old mark for the next check. This holds on macOS 26 too,
  where WebKit reports no change: it rests on when the read was taken, not on change reports.
- **A copy is on disk before its mark.** A store holds a change in memory for a while (Chromium writes its cookies to
  disk every 30 s, WebKit a few seconds after a change), so before a check saves its marks it flushes each store whose
  set of a site it marks differs from that site's last mark: one it wrote, and one whose page changed it (the change it
  copied, or a change a check finds both stores already have), both at once (`RoutingEngine.flushFollowedCookies`,
  bounded at 1 s). A mark saved first, and the change then lost to a kill or a crash, would take that store, back at
  its old set, for the one that changed, and copy the old set back: a sign-out undone. When the store doesn't confirm it (the flush fails, or doesn't answer in time), no
  site of the check takes a mark, and the store stays owed its flush: the profile's
  next check flushes it before any mark, even when that check writes nothing (two stores level only in memory aren't
  level on disk). Meanwhile the old mark tells the stores apart, one still at its old set (the other leads) or both
  level at the new one. A load that needed a copy waits for the flush too, within the 3 s it waits at most. A WebKit
  that lacks its private flush can never confirm, so it counts as on disk: its marks are saved as before the flush,
  without that protection.
- **A cold WebKit store.** On macOS 15 and 26, a saved WebKit store opened in a new process reads as having no cookies
  until a page on it loaded, whatever it holds. The engine readies a store before its first cookie read or write (it
  lists its cookie records once), and starts that for each profile with joined sites (and the default one) as soon as
  the WebKit engine is made. Every read is of a
  readied store, so an empty one is true (a sign-out or a data clear) and goes like any other change. A store that
  still lost a join's writes (it said it stored them, and the read after has none of them) leaves the site without a
  mark, so its next WebKit load copies again. A store made from the app group's folder (`WebKitStoreLocation`) is
  readied and watched the same way as one WebKit keeps; one moved there at launch moves before its first use, which
  may be the follow's read.
- **A load waits at most 3 seconds** (`loadWait`): past it, the page loads as things are and the copy goes on into
  the other store. Into the page's own store, its answer may be setting the site's cookies from then on: each write
  left goes only after a read of the store finds the page hasn't set that cookie since the check's read. A cookie it
  set stays, the site keeps its old mark, and the next check, with the page's document the site's latest, carries it
  into the other store with the rest. Every check holds its profile's turn (`CookieTurns`, above) while it reads,
  writes and marks, so none reads a set another check or live sync is halfway writing; a load's check goes before
  waiting background ones, and a load that went at once never waits for it.
- **When.** Before a page's request, as above; every 5 minutes for the sites loaded this run; before live sync reads
  the stores; and at quit (or an account switch), bounded at 1.5 s, followed by a write of WebKit's stores to disk
  (WebKit's private `_flushCookiesToDiskWithCompletionHandler:`, bounded at 1 s, skipped where WebKit lacks it).
  The check at quit levels the two stores on this Mac; live sync's quit check after it sends what it leveled (above).
  A joined site's load in one engine checks it when the other may have changed it since: a page of the site committed
  there (a tab, or Dew's own Google sign-in window), or Dew wrote its cookies there from outside a page (another Mac's
  set from live sync, an import: `RoutingEngine.onCookiesWritten`); for WebKit also a change its store reported while a
  WebKit page of the site was open, and for a Chromium load any open WebKit page of the site. With engine patch 0119,
  Chromium's notice for a joined site (a script, a request's answer or an extension changing its cookies, with no
  load) makes its WebKit loads, and the check of every site, check it until one has taken a mark since; with a WebKit
  page of the site open (shown or hidden, a page whose load waits for the site's cookies, the page a switch is leaving)
  it also starts a check of the site at once, so that page has the change with no load. With none open nothing reads
  the stores then. A site being joined is watched from before the join's Chromium read, so a change during the join
  shows against its new mark (and its open page gets that check right after the join). A notice that changes were missed (Chromium's network service restarted) does the same for every
  joined site. The follow's own writes into Chromium come back as a notice too: that check finds the stores level and
  writes nothing, so it ends there. A joined site whose page renews its cookies all the time while a WebKit page of it
  is open is spaced (`CookieCheckSpacing`): while fewer than 5 checks in a minute found the site changed (a store moved
  since its mark; an echo or a level check doesn't count), its notice starts a check at once, so a sign-in or a sign-out
  keeps its speed; after that at most one every 10 s, until fewer than 5 changed checks fall within the last minute
  (about 20 s after its last change). A spaced site waits on its own: notices
  meanwhile join its one trailing check, which takes the last change, and other sites' notices go at once. Checks before
  a load, at quit, before live sync and the 5-minute one aren't spaced. Measured with 3,000 cookies in each store and a
  Chromium page changing a cookie every second with a WebKit page of the site open: about 11 checks in 75 s, about 9% of
  one core against 4% without the notices, and about 87 KB/s written by WebKit's networking process (each write into
  WebKit's store rewrites it).
  WebKit's reports work the same way in the other direction, with or without the patch: gathered over 250 ms, they start
  a check of the joined sites open in both engines, so an open Chromium page has a WebKit page's sign-in or sign-out
  with no load. A report names a profile, not a site, so with no such site nothing is read, whatever other WebKit pages
  change. With one, Dew looks first: it asks WebKit for the cookies of the addresses its open WebKit pages have (one read
  an address, about 1 ms whatever the store holds) and compares them with the last look's. A site that looks changed is
  checked at once. One that looks the same is checked at once the first time, then every 10 s at most while reports keep
  coming, for a cookie those pages can't see (another path's, another subdomain's); a change that's seen goes ahead of
  that wait. The look only says when a check runs, never what it does, and one that fails or takes over 0.5 s counts as
  a change. It reads by public API from macOS 27, before it by WebKit's private `_getCookiesForURL:completionHandler:`
  (without it, every report starts a check). One check runs at a time in a profile, and a site's spacing is one, for both
  engines' changes.
  Without the patch, a change an extension makes (`chrome.cookies.set`) reaches WebKit at the 5-minute check or the
  site's next Chromium load.
- **Session cookies.** Chromium keeps them across launches (`persist_session_cookies`); WebKit loses them at quit. At a
  joined site's first WebKit load of a run, Chromium's come back first. Once the run's WebKit engine is made (never
  at launch, and never to do this), a warm-up a second later reads Chromium's store once per profile and brings back
  the session cookies of every joined site with some there; from then on a joined site's first WebKit
  load waits for none (one with none in Chromium was never due one). A load before the warm-up waits for its own
  site's alone. After a switch of account, the next account's warm-up starts as its profiles open, once the run has a
  WebKit engine, before any WebKit page of it. Session hashes are compared within a run only, so WebKit's losing them is never a sign-out copied
  into Chromium.
- **Partitions.** With engine patch 0119 Chromium's read says each cookie's partition, and no partitioned or opaque
  cookie goes into WebKit. Without it, partitioned and opaque cookies read as plain Secure ones, so the follow leaves
  every Secure cookie out, in both stores: none goes into WebKit, and WebKit's change neither copies its Secure cookies
  into Chromium nor deletes Chromium's for lacking in WebKit (Dew logs that once a run). WebKit's own read says a cookie's partition (`StoragePartition` in `HTTPCookie.properties`, verified on macOS 26.6
  and 27.2; macOS 15.7 stores a first-party partitioned cookie as a plain one and drops third-party ones), so a
  partitioned WebKit cookie never goes to Chromium or sync.
- **Limits.** Local storage, IndexedDB and service workers don't move. A storage access grant isn't copied. A service
  worker that starts before the site's first page of the run sends what the store had. A change a Chromium page made
  by its own link reaches WebKit at the next check or WebKit load, whichever is first. A change WebKit makes with no
  page of the site open since the mark (a service worker, a third-party cookie, which WebKit blocks by default, or a
  request that outlives its page), reported up to about 120 ms late on a busy Mac on macOS 27 and not at all before,
  can miss a Chromium load that goes in that window; if that load's answer sets a cookie of the site in Chromium, a new
  sign-in is lost in both engines (and a sign-out the site still accepts the old session after can be undone the same
  way). A load that needs
  a copy waits for the job holding its profile's turn (a check of every site, a wave of another Mac's sets) to finish.
  Once it has the turn it asks the at-once rule again (no WebKit page of the site open since that job's mark): when that
  job left its sites level with nothing reported in WebKit since, it goes with no read of its own. Otherwise it reads
  both stores. Its wait is the rest of that job's turn, so a load that must
  copy and starts during a check of every site waits longer than one that doesn't: on macOS 27 with 31 joined sites,
  a median of about 71 to 74 ms, against about 10 ms when loads didn't wait for the turn. It grows with more joined
  sites (a check of every site held the turn about 250 to 270 ms at 300 sites, about 500
  ms with one site to copy), up to the load's 3-second cap.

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
4. Partitioned cookies: CEF's own read can't report partition keys; engine patch 0119's read does
   (`allCookies(profile:)` uses it when the engine has it). Drop every cookie with a key before exporting Chromium →
   WebKit; without the patch, leave Secure cookies out, since partitioned ones are among them.
5. Keep counts-only reporting (`CookieConversionReport`) and run the switch with the profile closed in every other
   process.
