# Patches waiting for the release engine

A patch here is on main but not yet in the release engine: every update is built with the official engine made for
exactly the commit's top-level `docs/engine-cef-patches/*.patch`, so releases go out without it until the engine train
builds one with it and its PR moves it up. The app must fall back when the patch's exports are missing.

Waiting now:

- `0059-fedcm-bubble-in-narrow-pages.patch` (FedCM's account chooser in pages narrower than it; applies after 0055,
  sharing one file with it, `fedcm_account_selection_view_desktop.cc`). Chromium hides FedCM's bubble (375 pt) in a
  page narrower than it plus a 40 pt margin (`FedCmAccountSelectionView::CanFitInWebContents`), with nothing to say
  so: a side page at the side pane's usual 400 pt width, or a mini-window near its smallest, never showed the chooser,
  and a sign-in button's request waited with nothing on screen until the page was made wider. In an embedder's window
  (no views top-level widget, as in 0055) the fit check keeps only its height; a page at least as wide as the bubble
  shows it whole (`AccountSelectionBubbleView::GetBubbleBounds` gives up the right margin first, from the page's left
  edge). In a page narrower than the bubble the embedder is asked for room first (`dew_fedcm_set_room_handler_v1(int
  (*)(int browser_id, int width))`, through `cef/libcef/browser/chrome/dew_fedcm_room.{h,cc}` for the page's CEF
  browser id, UI thread): `width` is Chromium's own fit, the bubble and its right margin. Given (1), the bubble waits
  hidden until the page fits (Chromium's resize hook shows it). Refused (0), it shows at once, keeping its right edge
  at the page's and overhanging the page's left edge (a window of its own; RTL mirrors it), and the embedder is asked
  again when the chooser is next laid out. `dew_fedcm_room_withdrawn_v1(browser_id, for_good)` takes room given back:
  the bubble shows at once, and is asked about again unless `for_good`. The handler hears width 0 when a chooser given
  room goes (signed in, dismissed, the page navigated or closed). Dew grows the side pane for its displayed side page
  while the chooser waits (`fitSideCard`, as for a pop-up card) and gives the person's width back after; the page
  leaving the side pane or the window narrowing too far withdraws it (asked again when the page is back), a divider
  drag meanwhile for good. Export `dew_fedcm_narrow_pages_v1` (1), read as `DewEngineCore.fedcmShowsInNarrowPages` by the
  tests; without the exports the app registers nothing. Six files: the bubble view, the selection view's .cc and .h,
  the helper's .h and .cc, `cef/BUILD.gn`.

On 2026-12-01: 0057 (DevTools docked in the page's own window) moved to the top level (the engine train's move), with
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
