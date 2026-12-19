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

- `0077-extension-bridge-for-other-engines.patch`: one extension, Chromium's, for pages in another engine: ports opened
  as a stand-in tab's content script or frame, stand-ins free of content scripts, their scripting calls, captures and
  tab calls (`tabs.update`, `reload`, `goBack`, `goForward`, `duplicate`) to the embedder, and chrome.storage for the
  embedder. A stand-in's document is a placeholder the engine serves at the page's address, and a stand-in is never
  discarded. `dew_extension_bridge_frame_v1` names the page's subframes, as an extension's content scripts there see
  them: that extension's webNavigation lists them (`getAllFrames`, `getFrame`) and gets their documents' events.
  `dew_extension_bridge_tab_id_v1` is a stand-in's tab id as extensions see it. `dew_extension_state_v1` is what an
  extension set up at run time (its enabled rulesets, static rules turned off, dynamic and session rules, registered
  content scripts), and an `extensionStateChanged` event says when that changes. A stand-in is closed still marked:
  its going ends its channels, scripts, captures and tab calls. Exports `dew_extension_bridge_*_v1`,
  `dew_extension_storage_v1` and `dew_extension_state_v1`; engine self-test `extbridge`. Without its exports
  (`DewExtensionBridge.available`) WebKit pages run no extensions.
- `0101-stand-ins-share-a-process.patch`: 0077's stand-ins of every site go in one renderer process kept for stand-ins
  (`EmbedderIsolationInfo::CreateForDewStandIn`, a mark on the process lock and site info), instead of a process per
  site. Sharing it, a stand-in commits nothing but Dew's placeholder and follows no redirect, and its frames bind only
  an allowlist of interfaces; what would reach outside it (downloads, dialogs, fullscreen, new windows and URLs opened
  elsewhere, protocol handlers, menus and drags, history, focus and its window) is refused, by name in the log (once per
  process and name). Data: the process hosts its placeholders' origins but reads data for none
  (`CanAccessDataForCommittedOrigin` fails with `dew_stand_in_restrictions`, as a PDF process's does), and its frames
  get no cookie manager, IndexedDB, Cache Storage, storage buckets, file system manager, service worker container or
  workers. Network: every network loader factory its frames get (their own, their isolated worlds', keepalive and
  prefetch) refuses each request with `ERR_ACCESS_DENIED`, by scheme in the log (once per process). The `filesystem:`
  and `chrome-extension:` factories stay: the data refusal above covers `filesystem:`, and `chrome-extension:` serves
  only web-accessible resources. Only the C++ process policy is patched: Chromium's Rust one
  (`ChildProcessSecurityPolicyRust` and `ChildProcessSecurityPolicyRustProcessState`, off by default, and Dew turns
  neither on) has none of it, and its lock transition already refuses the re-lock below. A stand-in's first site
  re-locks an unused any-site process with the stand-in's isolation info; upstream plans to remove the C++ path's leave
  to lock an any-site process twice (crbug.com/568893320), and 0101 then needs another way to mark that process. It
  needs 0077, and on an engine without it each stand-in takes the process its site would. One export, in 0077's bridge
  file: `dew_stand_in_process_v1(browser_id)` gives the stand-in page's renderer pid from the browser process (0 while
  it starts, -1 for a page that isn't a stand-in), since a stand-in's frames are refused CEF's frame interface and can't
  answer for themselves. The extbridge self-test's process rows read it, and go ENV on an engine without it.
- `0104-security-warnings-ask-embedder.patch`: Chrome's full-page security warnings for a form sent from a secure page
  to an insecure address and for a lookalike site ask the embedder, and Chrome's safety tip bubble never shows. Where
  the insecure-form and lookalike throttles turn a page away with their warning, they call the hook set with
  `dew_set_security_warning_hook_v1` (browser id, the warning: 1 insecure form, 2 lookalike, the URL, the warned URL,
  and for a lookalike the site it looks like when there is one) and commit an empty page instead of Chrome's, so no
  Chrome title reaches the tab. The warning page itself is still made and kept by the tab helper, so
  `dew_security_warning_command_v1(browser id, url, command)` answers it with Chrome's own commands (1 proceed, 0 don't
  proceed) while it is the page's: Send anyway resubmits the form this once; Continue to site lets the lookalike
  through until the browser quits (the profile's own allowlist, its own for an off-the-record profile); don't proceed
  opens the suggested site in its place. While the hook is set the safety tip observer finishes its check without the
  bubble. One concern, three Chromium files and the tab helper plus CEF's exports: an embedder showing security
  warnings its own way. Without the exports each warning is the app's plain error card over Chrome's page.

`0026-COVERAGE.md` stays here, which code links to.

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
