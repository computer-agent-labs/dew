# Patches waiting for the release engine

A patch here is on main but not yet in the release engine: every update is built with the official engine made for
exactly the commit's top-level `docs/engine-cef-patches/*.patch`, so releases go out without it until the next official
engine is built with it and that engine's change moves it up. The app must fall back when the patch's exports are
missing.

A patch here is either new or an **update** of a top-level patch. To change a shipped patch, put its new version here
under exactly the top-level file's name (number and slug: `pending/0057-devtools-dock-in-page.patch`), rather than a new
patch on top of it. The top-level file can't be edited on main: every update is built with the official engine recorded
for exactly the top-level patches. The update is a whole patch, not a diff on the old version: it applies on its own
where the old one did, after the top-level patches before it in name order (and the patches after it must still apply on
it). The next official engine is built with it in place of the old version, never both, and that engine's change writes
it over the top-level file. Until that change lands, releases ship the old version, so the app must still work on it, as
with any pending patch: a new or changed behaviour needs its own export (or a new version of one, `_v2`), and the app
falls back when it is missing. A pending patch with a top-level patch's number under another name stops the official
engine build: give an update the exact name, and a new patch a new number. Dev engines take an update the same way:
`scripts/build-codec-cef.sh --pending NAME` builds it instead of the top-level version.

Older release tooling refuses any pending patch named like a top-level one: it says to rename or remove the pending
copy, and builds no official engine for the whole pending set, new patches included, until that patch goes.

- `0032-extension-prompts-in-embedder.patch` (an update of the top-level 0032, version 3, `dew_extension_prompts_v3`): Chrome's ask to reload the page after a click on an extension whose site access is withheld (On click, or only some sites), when what the extension waits to run there needs a reload (a webRequest listener, a content script at `document_start`), goes to the app as a prompt of kind "reload" with the page's browser id and the extensions' names. `ReloadPageDialogController::TriggerShow` asks instead of showing its dialog; a yes reloads the page as the dialog's Reload; the controller withdraws its prompt when it goes (each click makes a new one, and its page closing ends it). One file in Chromium beside 0032's own. Without v3 the dialog has no toolbar to show from and never shows, so the app shows nothing for such a click; the app's E2E `ui/extension reload ask: …` reports ENV there.
- `0105-safety-tip-asks-embedder.patch` (on top of 0104, which is in the release engine now): Chrome's safety tip, the
  bubble it shows for a site that looks a little like another (two letters swapped, one letter off a site the person
  uses, a site's name at the end of another's), asks the embedder. Where `SafetyTipWebContentsObserver` would show the
  bubble, it calls the hook set with `dew_set_safety_tip_hook_v1` (browser id, the page's committed URL, the site Chrome
  suggests) and shows none; like the bubble, it comes again each time the page becomes visible until the tip is
  dismissed. A check that answers after the page moved on to another site calls nothing.
  `dew_safety_tip_command_v1(browser id, url, command)` runs the bubble's own actions while the page still has that tip:
  0 opens the suggested site in the page's place, 1 dismisses it (the site is let through until the browser quits, the
  same per-profile list as the lookalike warning's Continue to site). One file in Chromium plus CEF's exports. Without
  the exports the app shows nothing for such a site, and 0104 keeps the bubble off.
- `0106-pasteboard-observation-after-shutdown.patch`: a backport of Chromium r1729925 (crbug.com/578117959), one file
  (`base/mac/pasteboard_changed_observation.mm`). Chromium's clipboard monitor replaces `-[_CFPasteboardCache
  setChangeCount:]` for good, and the replacement looked up the main thread's task runner each time. At quit Dew keeps
  AppKit's run loop turning after `CefShutdown`, which destroys that runner, until the app terminates: any pasteboard
  change then (AppKit's keyboard-layout check as Dew hides, or another app copying) hit the lookup's CHECK and Dew
  crashed on its way out. The patch keeps the runner from registration, so a change after shutdown posts to a runner
  that drops it. No export and nothing for the app to fall back on: releases keep the crash at quit until an official
  engine is built with this patch. Test: `QUIT_URLS=file://…/Tests/Fixtures/engine/clipboard-change.html
  QUIT_ENV=DEW_ENGINE_TEST_PASTEBOARD_AFTER_SHUTDOWN=1 Tests/Fixtures/engine/run-quit-test.sh`: the page listens for
  `clipboardchange`, which installs Chromium's replacement, and the engine changes a private pasteboard after
  `CefShutdown`, logging "pasteboard quit test: PASS" once through (it crashes without the patch).
- `0110-chrome-159-critical-fixes.patch`: backports of the critical security fixes Chrome 159 lists that Chromium
  158.0.8127.108 lacks (28 of 29; the 29th, CVE-2026-147937, undoes a WebAudio change 158 never had). CEF has no 159, so
  they come here until the engine moves to 160. They are one patch because they leave together: **drop it when the
  engine's Chromium has them all**, which 160.0.8195.45 does (160.0.8195.19 lacks nine). No exports, nothing for the app
  to look up. Each is the upstream change without its tests and its Android-only files (Dew's engine builds neither).
  Where one isn't upstream's change as it is:
  - Network (CVE-2026-153268) is two changes. 158 guards a socket group while its connect jobs are destroyed; upstream
    dropped that guard when HTTP/2 sessions began to drain later (392365495), and the fix builds on that. Taking the fix
    alone would drop the guard with nothing in its place. With both, `transport_client_socket_pool.{cc,h}` are
    159.0.8154.113's exactly.
  - SVG leaves out a paint update beside the changed line, which 158 doesn't have. WebAppInstalls adds only the shipped
    target's dependency. ShapeDetection adds its build dependency on a line of its own, so no build file loses a line.
  - Dawn and ANGLE are repositories of their own under `third_party/`. Most of their fixes work around bugs in the
    graphics drivers of other platforms; they are here because their code can be part of a Mac build. The matrix layout
    fix (CVE-2026-153324) and the ANGLE varying limit (CVE-2026-147933) leave 158's own list entries as they are; the
    limit renames a compile option, so `gles2_cmd_decoder.cc` takes the new name, as 159 does. The texture fix
    (CVE-2026-147913) brings `ScopedTextureGL`, which 158 lacks.
  - ShapeDetection adds a feature that is on by default (`BarcodeDetectorDownscaleOversizedImages`), and FileAPI changes
    a file in `../r1-storage-paths.txt`, so the engine that takes this needs the updater run (R1).

  | Fixes | Upstream (159 branch; CVE-2026-147933 is from main) |
  |---|---|
  | CVE-2026-147970 (Buffer overflow in ShapeDetection) | 5bae65ace, 45581f6b2 |
  | CVE-2026-153117 (Use after free in WebAppInstalls) | a663dc33f |
  | CVE-2026-153315 (Use after free in Paint) | 7a296207a |
  | CVE-2026-153124 (Use after free in Layout) | 60d155d54 |
  | CVE-2026-153260 (Use after free in Core) | d52610937 |
  | CVE-2026-153119 (Use after free in Navigation) | 9309aa081 |
  | CVE-2026-153100 (Use after free in BFCache); CVE-2026-153285 (Use after free in Navigation) | f8fda1260 |
  | CVE-2026-153281 (Use after free in Navigation) | 196d0cd4e |
  | CVE-2026-153102 (Use after free in Contextual Tasks) | 1adfd4db1 |
  | CVE-2026-153268 (Use after free in Network) | 392365495, 1bccae4f3 |
  | CVE-2026-153172 (Use after free in Navigation); CVE-2026-153280 (Use after free in BFCache); CVE-2026-153284 (Use after free in SiteIsolation) | 298cd3833 |
  | CVE-2026-153270 (Use after free in SVG) | 2452f0ec7 |
  | CVE-2026-153115 (Use after free in Views) | 687f0b363 |
  | CVE-2026-155242 (Use after free in FileAPI) | b5abc3894 |
  | CVE-2026-148045 (Buffer overflow in Dawn) | Dawn 454671a27 |
  | CVE-2026-147989 (Use of uninitialized variable in Dawn) | Dawn 8630c3c62 |
  | CVE-2026-153299 (Use after free in Tint) | Dawn 3af55eba7 |
  | CVE-2026-153227 (Expired pointer dereference in Tint) | Dawn a5b538e6d |
  | CVE-2026-153207 (Use after free in Tint) | Dawn 4a7467e9a |
  | CVE-2026-153241 (Buffer overflow in Tint) | Dawn 3f639dde0 |
  | CVE-2026-153226 (Buffer overflow in Dawn) | Dawn f06e27eee |
  | CVE-2026-153324 (Type confusion in Tint) | Dawn f6868f7c2 |
  | CVE-2026-153134 (Use after free in Tint) | Dawn 0628d9c29 |
  | CVE-2026-147933 (Buffer overflow in ANGLE) | ANGLE a9dc0a6e1, cce5cf747 |
  | CVE-2026-147913 (Use after free in ANGLE) | ANGLE 0f0b90f0b |

On 2026-12-20: 0077 (one extension, Chromium's, for pages in another engine: `dew_extension_bridge_*_v1`,
`dew_extension_storage_v1`, `dew_extension_state_v1`), 0101 (0077's stand-ins share one renderer process,
`dew_stand_in_process_v1`) and 0104 (security warnings ask the embedder, `dew_set_security_warning_hook_v1`) moved to
the top level, with the official 158 engine that holds them (`4C4C4496-5555-3144-A11B-15F60F42E836`, and
`4C4C446F-5555-3144-A136-9FC4877012F4` for Intel); their stories are in `../README.md`.

On 2026-12-18: 0098 (the floating video window is a non-activating panel, `DewNativeWidgetMacNSPanel`), 0100 (the
floating video window's controls stay up under the pointer), 0102 (Task Manager names extension processes and loads a
stopped one again, `dew_extension_processes_v1`, `dew_extension_reload_stopped_v1`) and 0103 (HTTPS-First asks the
embedder, `dew_set_https_first_hook_v1`) moved to the top level, with the official 158 engine that holds them
(`4C4C4481-5555-3144-A112-AB6E59A90602`, and `4C4C44D6-5555-3144-A1DE-F924E32492D9` for Intel); their stories are in
`../README.md`.

On 2026-12-14: 0089 (an extension can't move a Dew page's tab out of its window or put a tab into it: `tabs.move`,
`windows.create({tabId})`, `tabs.group`, `tabGroups.move`) moved to the top level, with the official 158 engine that
holds it (`4C4C4418-5555-3144-A119-9637745EF79E`, and `4C4C44D3-5555-3144-A16D-154A316A92E7` for Intel); its story is
in `../README.md`.

On 2026-12-13: 0069's update (macOS's "set up for passkeys" answer is kept and asked for off the main thread, marker
`dew_system_passkey_check_cache_v1`) replaced its top-level patch, with the official 158 engine that holds it
(`4C4C449E-5555-3144-A1CB-B468966E0146`); see `../README.md`.

On 2026-12-12: 0067's update (a new passkey opens macOS's passkey sheet first on a Mac set up for iCloud Keychain
passkeys, Dew's save card elsewhere; no export changes) replaced its top-level patch, with the official 158 engine that
holds it (`4C4C445D-5555-3144-A188-68E9A82BB475`); see `../README.md`.

On 2026-12-12: 0087 (a page asked before Dew leaves it, `dew_page_ask_before_unload_v1`) and 0094 (the
floating video window's own minimize and close ask the app first, `dew_pip_window_ui_exit_proceed_v1`) moved to the top
level, with the official 158 engine that holds them (`4C4C444A-5555-3144-A1A4-C4CA4778CE1D`); their stories are in
`../README.md`.

On 2026-12-08: 0016's, 0019's, 0029's, 0035's and 0059's updates (comments only: Dew's own new files carry no copyright
line) replaced their top-level patches, with the official 158 engine that holds them
(`4C4C4473-5555-3144-A197-59120EEDA03C`); see `../README.md`.

On 2026-12-07: 0079 (extension update checks carry no usage data) and 0080, 0081 and 0082 (a Chromium PDF scrolled
with a mouse wheel as smoothly as a WebKit one) moved to the top level, with the official 158 engine that holds them
(`4C4C44BD-5555-3144-A1A1-7357F8CE2009`); their stories are in `../README.md`.

On 2026-12-06: 0049's and 0053's updates (0049 comment only, 0053 one hunk header only) replaced their top-level
patches, with the official 158 engine that holds them (`4C4C4418-5555-3144-A1DE-A3278867F0B0`); see `../README.md`.

On 2026-12-05: 0073 (a site's Auto-Play setting, marker `dew_autoplay_site_policy_v1`), 0075 (extensions controlling
pages, `dew_extension_debugger_v1`) and 0076 (a site's "User agent" setting in the engine,
`dew_site_user_agent_navigations_v1`) moved to the top level, with the official 158 engine that holds them
(`4C4C448B-5555-3144-A16F-1B90FAEAEA0D`); their story is in `../README.md`.

On 2026-12-04: 0067 (Dew's own passkey store, export `dew_passkeys_v1`) moved to the top level, with the official 158
engine that holds it (`4C4C4469-5555-3144-A127-9ED743D7FD24`); its story is in `../README.md`.

Before that, on 2026-12-04: 0069 (Chromium doesn't ask macOS whether it's set up for passkeys while the system passkey sheet is off,
export `dew_system_passkey_check_gate_v1`) moved to the top level, with the official 158
engine that holds it (`4C4C44D1-5555-3144-A1F6-8EB919739F48`); its story is in `../README.md`.

Before that, on 2026-12-03: 0032's update (Chrome makes no window for an install while Dew answers install prompts, export
`dew_extension_prompts_v2`) and 0064 (extensions are told Dew's pages are normal windows) moved to the top level, with the official 158 engine that holds them (`4C4C447A-5555-3144-A19C-FC702B7DE0BD`); their
stories are in `../README.md`.

Before that, on 2026-12-03: 0060 (which extension opened a tab, and whether the person's click asked for it) moved to the top level, with the official 158 engine that holds it (`4C4C44F7-5555-3144-A1BC-7326849343CB`); its
story is in `../README.md`.

Before that, on 2026-12-03: 0057's update (docked DevTools' keys, right-click menu, and per-page own-window mark) and 0058 (form
dirty cap and synthetic click fast-path) moved to the top level, with the official 158
engine that holds them (`4C4C44DA-5555-3144-A1ED-C6B7296C941B`); their stories are in `../README.md`.

Before that, on 2026-12-02: 0063 (a tab Chrome makes itself after an in-place account switch) moved to the top level, with the official 158 engine that holds it (`4C4C44EA-5555-3144-A132-F7FB87833F9A`); its story is in
`../README.md`.

Before that, on 2026-12-01: 0059 (FedCM's account chooser in pages narrower than it) moved to the top level, with the official 158 engine that holds it (`4C4C4427-5555-3144-A100-688C28D1F99A`); its story is in
`../README.md`.

Before that, on 2026-12-01: 0057 (DevTools docked in the page's own window) moved to the top level, with
the official 158 engine that holds it (`4C4C44CD-5555-3144-A188-F1E2AAD00904`); its story is in `../README.md`.

Before that, on 2026-11-30: 0051 (form signal v4), 0053 (screen sharing picks a page, a window or a screen), 0055 (FedCM in
Dew's windows) and 0056 (zero-JS subframe bootstrap) moved to the top level together, with
the official 158 engine that holds them (`4C4C44AC-5555-3144-A1FB-C1341F52E081`); their stories are in `../README.md`.

Before that, on 2026-11-29: 0054 (third-party cookies per site) moved to the top level,
with the official 158 engine that holds it (`4C4C443E-5555-3144-A1DF-D9B39CE28261`); its story is in `../README.md`.

Before 2026-11-28: 0052 (extensions allowed in incognito see private pages) moved to the top level, with the official 158 engine that holds it (`4C4C44AF-5555-3144-A10B-786ABCDCF10B`); its story is in
`../README.md`.

Before 2026-11-26: 0024 (no way past an HSTS host's certificate error), 0025 (folder pickers ask for a folder), 0036
(website data inventory and clearing), 0038 (site notifications through UserNotifications) and 0050 (temporary page-fit
zoom) moved to the top level together, with the official 158 engine that holds them
(`4C4C44CA-5555-3144-A102-5A647A7D6BB3`); their stories are in `../README.md`.

Before that: 0033 (Chrome's "Allow this time"), 0034 (Web Bluetooth asks macOS first) and 0035
(extension installs into a profile with no page) moved to the top level together on 2026-11-20, with the official 158 engine that holds them (`4C4C4474-5555-3144-A165-6B8BA6BE6306`); their stories are in
`../README.md`.

Before that, 0006 (system passkeys), 0029 (passkeys from a phone or a security key), 0030 (find
scrolls to its match), 0031 (no quit hang behind macOS's Bluetooth alert) and 0032 (extension prompts asked in
Dew) moved to the top level together on 2026-11-19, with the official 158 engine that
holds them (`4C4C4482-5555-3144-A199-B203A2B6FFE2`); their stories are in `../README.md`.

0022 (external message pump), 0026 (native form signal) and 0027
(main frames at 60 Hz switched live, for High refresh rate; written for 158) went straight to the top level with the
move to CEF 158 (see `../REFIT.md`).

The 156 draft of `0026-native-form-signal.patch` that waited here is gone: the refitted patch is at the top level since
the move to CEF 158, and the official engine build would have taken a pending patch of the same name as an update of it.
The 156 copy, built only into the measurement engine E26, is no longer kept in this tree; `0026-COVERAGE.md` stays here
(the code links to it).

Dew's side: the helper looks the export up in
the renderer and turns the signal on while a page there runs the field scripts, sets `window.dew.nativeFormSignal = 1`
in those pages' main worlds, and `debugInfo` reports `nativeFormSignal` (the export is there) and `nativeFormSignalOff`
(`DEW_ENGINE_NO_NATIVE_FORM_SIGNAL=1`). The detector's watch then drops the page-wide observer while no subscriber is
eager, and the login script keeps K1 and K2. The signal stays on in a renderer while a page there runs or ran the field
scripts (its loaded documents keep their native watch after Dew Keychain is switched off); frames there without the
scripts get a no-op script run per batch of form changes. The `passwords (0026 native signal)` E2Es in the `cmd` suite
are its gate; they are ENV-blocked on an engine without 0026.

Before that: 0011, 0012, 0013, 0014, 0016, 0017, 0018, 0019, 0020 and 0021 waited here (from 2026-11-04 on) and moved
to the top level together on 2026-11-11, with the official 156 engine that holds them (the 156 set, no longer kept in this tree). 0015
(top-strip copy) never landed here. `0009-page-discard-in-place.patch` waited here from 2026-10-30
until the release engine switched to the official build.

To ship a patch from here by hand: fit it to the tree with every top-level patch applied (they apply in name order; an
update in place of its old version), move it to `docs/engine-cef-patches/` (an update over the old file), rebuild the
release engine with `scripts/build-codec-cef.sh --official`, swap the dist in, then land. A
top-level patch on main that the release engine lacks stops publishing.
