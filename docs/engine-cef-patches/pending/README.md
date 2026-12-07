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

Waiting now: 0079 (below), and 0080, 0081 and 0082, a Chromium PDF scrolled with a mouse wheel as smoothly as a WebKit one (2026-12-07).
None has an export or a switch, and the app needs none: without them Chromium PDFs scroll as before.
`0026-COVERAGE.md` stays here, which code links to.

- `0079-extension-update-checks-without-usage-data.patch` (extension update checks carry no usage data). With `--dew-strip-extension-update-data`, which `DewEngineCore.mm` passes, a Web Store
  extension's update check (`update.googleapis.com/service/update2/json`, `@updater: chromiumcrx`) keeps what the
  server answers from (ids, versions, `prodversion`, `acceptformat`, `protocol`, `@os`/`arch`/`os.platform`/`os.arch`,
  `updatecheck`, and `lang`, `cohort`, `installsource`, `ap`, `cached_items`, `dedup`, `ismachine`,
  `updaterversion`, `os.deviceformfactor` and the random `requestid` / `sessionid`) and loses the roll-call and
  active-day `ping`, `installdate`, `iid`, `installedby`, `enabled` / `disabled`, `hw`, `domainjoined` and
  `os.version`; extensions send no event pings (install, update, uninstall, download metrics); the
  older manifest check (`update2/crx`, extensions not installed yet) sends no `ping=` and no `installedby=`. Three
  Chromium files (`chrome_update_client_config.cc`, `extension_downloader.cc`, `manifest_fetch_data.cc`), no other
  patch touches them; the component updater (its own configurator) is unchanged. No export: a framework without the
  patch ignores the switch and sends Chrome's checks, so nothing on the app side needs a fallback. Still to see:
  a real extension update end to end on an engine with 0079 (the dev engine's checks got `noupdate`; the update offer
  was seen on a stripped body sent by hand): the first engine-train build with it should see one succeed.
- `0080-pdf-scroll-moves-drawn-picture.patch` (the PDF's picture moves on the frame the scroll lands in). The PDF
  viewer draws the PDF in a position:fixed `<embed>` that PDFium paints on the PDF renderer's main thread, and its
  `PaintManager` paints after the frame that brought the scroll, so the moved picture showed a frame late at best, and
  not at all while PDFium painted. `PdfViewWebPlugin` now keeps the scroll since its snapshot (`DidScroll`) and
  `Paint()` draws the snapshot moved by it over the background colour, so the uncovered strip shows the background until
  the next snapshot; a new snapshot starts at zero, and zoom, a pinch, a resize, a new layout (rotate, two-up,
  presentation mode, print preview's pages or a replaced preview document) or a jump of a viewport or more stop it
  until the next snapshot, so those draw as upstream; while Ink strokes are drawn over the snapshot there is no slide, so
  they stay on their page. `PaintManager::DoPaint` no longer copies the whole previous frame unmoved under the moved copy, and
  takes its clip off again (`save()` before `clipRegion()`). Files `pdf/paint_manager.cc` and
  `pdf/pdf_view_web_plugin.{h,cc}`; PDF renderers only.
- `0081-pdf-plain-wheel-does-not-block.patch` (a flick over a PDF starts without waiting for it). The viewer's
  non-passive wheel listener on the `<embed>` (for its Ctrl+wheel zoom) made the first wheel event of every flick wait for
  the PDF renderer's main thread, about 15 ms on a heavy PDF. In a process launched with `--pdf-renderer` (read once),
  `InputHandlerProxy::HandleMouseWheel` sends a wheel with neither Ctrl nor Cmd to the main thread without blocking, as
  for a passive listener: presentation mode's page turns still hear it, Ctrl and Cmd wheels, trackpad pinches and pointer
  lock block as before. Here rather than in the viewer's TypeScript: a listener is passive for every event or none, and
  the Ctrl wheel must stay cancelable. One file, `third_party/blink/renderer/platform/widget/input/input_handler_proxy.cc`.
- `0082-notch-like-continuous-wheel-animates.patch` (mice that send notches as continuous events glide). Chromium takes
  every continuous scroll event as precise pixels and never animates them; some mice and drivers (Logitech's
  high-resolution wheels with Logi Options+) send each notch so, with no phase. Such an event now animates as a plain
  wheel's notch when it moves a line or more (10 points). Phase-less events are one scroll gesture to cc until a 500 ms
  gap, and an animation's next tick overwrites a precise update mixed into it, so within a gesture the mode only goes
  from precise to animated, and a run (events under 25 ms apart) keeps its first event's mode. Wheel-smoothing utilities
  (Mos, SmoothScroll, Mac Mouse Fix) post phase-less events 8 to 17 ms apart: a glide starting under a line stays precise,
  one starting at a line or more is eased by cc too (later, same distance); trackpads and the Magic Mouse
  carry a phase and are untouched, as is a wheel with Control or Command held (zoom). Every page; one file, `components/input/web_input_event_builders_mac.mm`, browser UI thread,
  no timer.

Dew's side, already on main without these patches: a PDF renderer always runs at the display's full rate (the helper's
`DewMainFrameRate.h`), since its PDF moves only on main frames.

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
