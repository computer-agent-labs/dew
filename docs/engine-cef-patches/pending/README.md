# Patches waiting for the release engine

A patch here is on main but not yet in the release engine: every update is built with the official engine made for
exactly the commit's top-level `docs/engine-cef-patches/*.patch`, so releases go out without it until the engine train
builds one with it and its PR moves it up. The app must fall back when the patch's exports are missing.

Waiting now:

- `0057-devtools-dock-in-page.patch` (DevTools docked in the page's own window, as in Chrome). CEF's
  own patch never lets DevTools dock in a CEF browser's window, and CEF makes every Views-hosted page window a popup-type
  Browser, where Chromium's `DevtoolsUIController` docks nothing. With the export `dew_devtools_dock_v1(1)` (the app calls
  it after CefInitialize) a Views-hosted CEF window (Dew's own pages and the pop-ups it adopts; not a window Chrome made
  itself) of normal or popup type that has the DevTools UI controller docks DevTools as
  Chrome's own windows do: the front end gets `can_dock=true` (its ⋮ Dock side row), docked DevTools goes into the
  page's window's contents container, and the side and size are Chrome's `devtools.preferences`. `HasDevTools` and
  `CloseDevTools` see a docked DevTools too (it has no CEF browser host of its own). Without the export the app turns
  nothing on and DevTools keeps its own window. No CEF API change; three files.

On 2026-11-30: 0051 (form signal v4), 0053 (screen sharing picks a page, a window or a screen), 0055 (FedCM in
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

The 156 draft of `0026-native-form-signal.patch` that waited here is gone: the refitted patch is at the top level since the move to CEF 158, and a pending patch named like a top-level one stops the engine train. The 156 copy, built only into the measurement engine E26, is kept in `../8078/pending/`; `0026-COVERAGE.md` stays here (the code links to it).

Dew's side: the helper looks the export up in
the renderer and turns the signal on while a page there runs the field scripts, sets `window.dew.nativeFormSignal = 1`
in those pages' main worlds, and `debugInfo` reports `nativeFormSignal` (the export is there) and `nativeFormSignalOff`
(`DEW_ENGINE_NO_NATIVE_FORM_SIGNAL=1`). The detector's watch then drops the page-wide observer while no subscriber is
eager, and the login script keeps K1 and K2. The signal stays on in a renderer while a page there runs or ran the field
scripts (its loaded documents keep their native watch after Dew Keychain is switched off); frames there without the
scripts get a no-op script run per batch of form changes. The `passwords (0026 native signal)` E2Es in the `cmd` suite
are its gate; they are ENV-blocked on an engine without 0026.

Before that: 0011, 0012, 0013, 0014, 0016, 0017, 0018, 0019, 0020 and 0021 waited here (from 2026-11-04 on) and moved
to the top level together on 2026-11-11, with the official 156 engine that holds them (see `../8078/README.md`). 0015
(top-strip copy) never landed here. `0009-page-discard-in-place.patch` waited here from 2026-10-30
until the release engine switched to the official build.

To ship a patch from here: fit it to the tree with every top-level patch applied (they apply in name order), move it to
`docs/engine-cef-patches/`, rebuild the release engine with `scripts/build-codec-cef.sh --official` on the publisher's
Mac, swap the dist in, then land. A top-level patch on main that the release engine lacks stops publishing.
