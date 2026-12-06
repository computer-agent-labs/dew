# Cookies: WebKit ↔ Chromium conversion and the SigmaOS import

SigmaOS (WebKit) keeps its cookies in WebKit cookie stores; Dew (Chromium via CEF) keeps its own
in Chromium profiles. This document covers the engine-neutral conversion layer, the "Import from SigmaOS" cookie
import built on it, the formats and locations it relies on (verified on macOS 27.0 26A5416b), and notes for a future
engine switch. Privacy rule for all of it: cookies are secrets. Code, logs, reports and tests carry counts only;
fixtures are synthetic.

## Layers

| Direction | Code | Notes |
|---|---|---|
| model | `Sources/DewCore/Cookies/CookieRecord.swift` | `CookieRecord` (alias `LegacyCookie` for the browser importers) |
| WebKit on disk → model | `BinaryCookiesReader` (`Cookies/BinaryCookies.swift`) | every WKWebsiteDataStore flavour, Safari |
| model → WebKit on disk | `BinaryCookiesWriter` (same file) | viable while no WebKit process uses the store; only the import's self-test writes one |
| model → WebKit live | `CookieRecord.httpCookie` → `WKHTTPCookieStore.setCookie` | viable any time; see limits below |
| WebKit live → model | `CookieRecord(httpCookie:)` ← `WKHTTPCookieStore.getAllCookies` | |
| model → Chromium | `ChromiumCookieRules.prepare` then `BrowserEngine.importCookies(_:profile:)` | `DewEngineCore importCookies…` (CefCookieManager::SetCookie) |
| Chromium → model | `BrowserEngine.allCookies(profile:)` | `DewEngineCore allCookiesForProfile…` (CefCookieManager::VisitAllCookies) |
| flush | `BrowserEngine.flushCookies(profile:)` | CefCookieManager::FlushStore |
| where stores are | `WebKitCookieStores`, `LegacyStoreLocator`, `LegacyCookieImportPlan` | |
| SigmaOS import | `LegacyCookieImportPlan` + `LegacyCookieImporter` (`Import/LegacyCookieImport.swift`), `LegacyImportFlow` | counts only |
| cloud session | `SyncDump.Cookie` ↔ `CookieRecord` (`SyncDumpBuilder.cookieDumps`, `SyncDumpReader`), then `ChromiumCookieRules.prepare` and `importCookies` (`SyncSessionReplacer.mergeCookies`) | partitioned cookies arrive unpartitioned (Limitations) |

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

`LegacyCookieImportPlan.make(containerDataDirectory:userID:legacyWorkspaces:libraryProfiles:)`:

- account: `LegacySnapshot.userID` (the `UserData` row the SigmaOS import chose); without SigmaOS's store, the account
  directory under `Documents/DataStores` with a cookie file, the most recently written one if several
  (`guessedAccount`);
- account store → `.shared`;
- workspace store → `.isolated(id: <workspace UUID string>)`, which is `Workspace.persistentProfile` for a
  separate-cookies workspace (private workspaces have none): the SigmaOS import keeps workspace UUIDs, so SigmaOS's store and Dew's profile share the key. A store is
  used only if the SigmaOS workspace had `separateCookies` and was not private (SigmaOS used no other directories) and
  Dew's library (active or archived workspaces) still maps that UUID to that isolated profile; others are counted
  in `skippedWorkspaceStores`. Separate-cookies workspaces without a file are `missingWorkspaceStores`.

`LegacyCookieImporter.run` reads each store (off the main actor), skips cookies already in the target profile (the
profile's own, newer cookie wins; a re-run imports nothing twice), applies `ChromiumCookieRules`, imports in batches of
500, flushes the profile, and returns per-store counts (`found`, conversion report, `imported`, `rejectedByEngine`,
`unreadable`), labelled "shared" / "workspace" only.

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
| ports, comment, set-by-JS | not persisted / bit 6 | not modelled | — |

Model → WebKit: Dew has no rules for it (WebKit routing hands cookies over as `HTTPCookie`s through `importCookies`).
`BinaryCookiesWriter` writes creation (or `now`), last access (or
creation) and the flags exactly as CFNetwork does (unit test compares with WebKit's own files).

## Running the import

- UI: the import window's SigmaOS row ("Import from Browser", the last row when SigmaOS is installed) imports workspaces, pages and history, then the cookies
  of the account store and every separate-cookies workspace (toast: "… · N cookies").
- **SigmaOS's folder, kept by macOS.** macOS keeps a sandboxed app's container from apps of another team, and SigmaOS
  is another team's app, so on macOS 27.2 every read of the store, its sidecars, the cookie stores and the sign-in
  fails with "Operation not permitted", with no prompt (`fileExists` still answers). The import used to fall back to an
  open panel on `Model.sqlite` that listed all three files: a picked file opens only itself, so `Model.sqlite` failed on
  its sidecars ("Dew couldn't open that file."), `-wal` wasn't a database, and once all three had been picked it worked,
  without the logins, which no pick reached. "Bring it over" also read SigmaOS's sign-in at once, before any of that:
  "SigmaOS isn't signed in". Now (`LegacyImportFlow.allowReading`): when Dew can't list the container's `Data`, the
  Authorize panel (`ImportFolderPanel`, "Click **Authorize** to import from SigmaOS") on `Data`; one pick lets Dew read
  everything in it from then on (a relaunch, files SigmaOS writes later). Closed: the import ends quietly; authorized
  but still kept: "Couldn't read your SigmaOS data". "Bring it over" asks first (`DewBackend.allowReadingSigmaOS`),
  waits for the data import, then reads the sign-in. Already readable (granted before): no panel.
  Probed in a SIP-on macOS 27.2 VM with real clicks: Authorize on the container itself returns OK and grants nothing; on
  `…/Application Support/SigmaOS` it opens the store but not the cookie stores; on `Data`, all of it. E2E `account/…
  SigmaOS's folder kept by macOS*`; unit `SigmaOSOfferTests`, `LegacyStoreLocatorTests.testDataDirectoryToRead`.
  Someone hit before the fix has the data marked imported, no logins and no profile (Settings › Account still shows
  Bring over, for the profile): "Bring it over" runs the data half again, after the one Authorize, while the profile
  is still to come and no login import has read its stores yet (`AppStateKey.legacyLoginsMarker`, set once
  `importCookies` read every store it found). The store isn't merged twice (`LegacyImportService`'s marker: "Already
  imported"), the cookie half runs anyway and logins Dew has win, then the profile comes. Once the logins were read, a
  later try (the profile half failing) runs only the profile half: a login removed in Dew since isn't
  brought back on every press. With the profile already in, the import window's SigmaOS row ("Import from Browser") brings the logins.
  Checked on macOS 27.2 only; on 15 and 26 the first listing may raise macOS's "access data from other apps" prompt
  first (the old file panel relied on a pick there too).
- `--ui-import-legacy=<Model.sqlite>`: the same, from a given store. This and the `--ui-import-legacy-cookies…` switches
  below are test harness switches: they work in Debug and ReleaseE2E builds only, never in Release (what ships).
- `--ui-import-legacy-cookies=<container Data dir>` (e.g. `~/Library/Containers/com.sigmaos.sigmaos.macos/Data`):
  cookies only, into the profile given by `--user-data-dir` (whose workspaces were imported before). Reads a private
  copy of `Data/Library/Application Support/SigmaOS/Model.sqlite` for the account and the separate-cookies workspaces,
  imports, writes counts to `<user data dir>/legacy-cookie-import.json`, logs one `Dew SigmaOS cookie import: …`
  line (NSLog) and prints `LEGACY-COOKIES …`, and toasts the summary. Add `--ui-import-legacy-cookies-quit` to quit when
  done (the quit flow flushes Chromium's store) so the next launch loads pages with the cookies.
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
- Unit tests: `BinaryCookiesTests`, `CookieConversionTests`, `LegacyCookieImportTests` (plan mapping, shared/isolated,
  re-run, unreadable store, summary never contains cookie data), `LegacyCookieParserTests`.
- Engine self-test `cookieimport` (`Tests/Fixtures/engine/run-selftest.sh cookieimport`): a synthetic SigmaOS
  container (account store + one separate-cookies workspace) imported with the app's `LegacyCookieImporter` into the
  real engine; `/echo` on `127.0.0.1` and `localhost` in a shared and an isolated tab must receive exactly the right
  cookie names (host-only per host, path scoping, HttpOnly hidden from `document.cookie`, no cross-profile leak),
  `allCookies` must return every attribute, domain vs host-only via the engine's URL cookie lookup, a re-run imports
  nothing. Observed: Secure cookies are sent to `http://127.0.0.1` (loopback counts as secure); a non-Secure cookie
  imported through an https URL is still sent to http (no scheme binding); a CDP-set partitioned cookie is visible to
  CEF's visitor without its key; creation time is not kept by CEF.

## Limitations

- Chromium side via CEF: creation / last-access time become the import time, partition keys
  can be neither written nor read. Partitioned cookies are skipped on import and would read back as unpartitioned, which
  is how one reaches a cloud session: without its key, so it loads as an ordinary cookie on the other Mac. That is the
  one place a cookie is widened.
- WebKit → Chromium SameSite: WebKit sent unspecified-SameSite cookies cross-site; Chromium treats them as Lax. Embedded
  cross-site logins that relied on such cookies (or on non-Secure `SameSite=None` ones) need a new sign-in there.
- Cookies Chromium refuses (values with `;`, public-suffix domains, broken prefixes) are counted, not converted.
- Session cookies: WebKit never persisted them, so SigmaOS sessions that lived only in memory are gone.
- WebKit writer: partition keys were honoured on load only for an IP-literal site (`http://127.0.0.1`); domain sites
  loaded unpartitioned, so a writer must drop partitioned cookies. The file must be written
  while no WebKit process uses the store; `WKHTTPCookieStore` can't express unspecified SameSite (stored as none),
  drops port lists, and caps lifetime at 400 days from the time it is set.
- Only the account the SigmaOS import chose is imported; other accounts' stores are ignored.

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
