# Patches waiting for the release engine

A patch here is on main but not yet in the release engine (`ThirdParty/cef/<dist>_codecs_patched_official` in the
release build): `scripts/build-codec-cef.sh` and the publisher's check only read `docs/engine-cef-patches/*.patch`,
so releases go out without it. The app must fall back when the patch's exports are missing.

Waiting now: 0051, 0054, 0055, and 0056 (below).

Before 2026-11-28: 0052 (extensions allowed in incognito see private pages) moved to the top level, with the official 158 engine that holds it (`4C4C44AF-5555-3144-A10B-786ABCDCF10B`); its story is in
`../README.md`.

- `0051-form-signal-v4-o1-narrow.patch`. Replaces `AutofillAgent`'s `QuerySelectorAll("input,select,textarea")` and single-field `<form>` false-latching with a fast per-turn coalesced Blink classifier (`chrome_client_impl.cc` + `autofill_agent.cc`, inspecting only the deduplicated dirty forms / form-less controls touched during the turn after post-insertion attributes settle, with bounded stack-buffer `<label>` scanning) and adds a C++ wake callback (`dew_set_form_wake_callback_v1`) so zero-JS subframes arm lazily without `ExecuteScript`. Exports `dew_native_form_signal_v4`, `dew_set_form_wake_callback_v1`, and `dew_blink_focused_control_is_candidate_v1`. Falls back cleanly to 0040 v3 / 0026 v2 when absent.

- `0054-third-party-cookies-per-site.patch` (the per-site switch and the login
  pop-up rule; third-party cookies stay off by default). A new file, `cef/libcef/browser/chrome/dew_third_party_cookies.cc`
  (one line in `cef/BUILD.gn`), and a hook in `chrome/browser/storage_access_api/storage_access_grant_permission_context.cc`
  at its three no-prompt refusals; no other patch touches those lines. Exports, all `dew_*_v1`:
  `dew_third_party_cookies_on_site_v1` / `_on_site_allowed_v1` / `dew_third_party_cookies_sites_v1` (Chrome's user
  bypass for one site), `dew_storage_access_grant_v1` / `_revoke_v1` / `dew_storage_access_grants_v1` (a STORAGE_ACCESS
  grant for a site pair with a lifetime), `dew_watch_login_popup_v1` (the pop-up rule, on the pop-up's main-frame user
  activation) and `dew_storage_access_refused_v1` (the refusals, to the app). No feature default changes. Without the
  exports the app changes nothing and shows none of its UI.

- `0055-fedcm-in-embedder.patch`. FedCM in Dew's windows,
  with Chromium's bubble. Three files of `chrome/browser/ui/views/webid/`, no other patch touches them:
  `fedcm_account_selection_view_desktop.{h,cc}` (no modal without a views top-level widget, so every FedCM dialog is the
  bubble: button mode's modal dereferenced a null widget and crashed the browser; the bubble paints as active there, as
  its buttons drew disabled under a parent that's never active; the ambient bubble's modal-only step ends the request;
  the privacy and terms links open through the page's own `OpenURL`) and `fedcm_modal_dialog_view.cc`
  (a counter around the IdP pop-up's `OpenURLFromTab`). Exports, `dew_*_v1`: `dew_fedcm_in_embedder_v1` (1) and
  `dew_fedcm_popup_opening_v1` (non-zero inside that call, where CEF asks the embedder's `OnOpenURLFromTab`). No feature
  default changes in the patch. Without the exports the app keeps FedCM off, both sides, as before.
- `0053-screen-share-picker-in-embedder.patch` (screen sharing picks a page, a window or a screen).
  One CEF file, `cef/libcef/browser/media_access_query.cc`, after
  0033's exports there. Six exports, no CEF API change: `dew_display_capture_set_handler_v1`, `_current_v1`,
  `_hints_v1`, `_choose_v1`, `_stop_v1`, `_switch_v1`. With the handler set, a getDisplayMedia request (preferCurrentTab
  too) is answered with the source the app picked: a page (tab capture) or a window or a screen picked in macOS's picker
  (Chromium's native picker; the app turns on `UseSCContentSharingPicker` with the exports). Devices from Chrome's
  `GetDevicesForDesktopCapture` without its notification UI; a window's sound is always its app's (never the Mac's
  loopback a `windowAudio: "system"` page gets in Chrome), or none; the stream UI wraps CEF's own (the client's capture state)
  and Chrome's capture indicator, and reports each share. Without the handler nothing changes. No feature default
  changes in the engine itself.

- `0056-zero-js-subframe-bootstrap.patch` (depends on `0051` for `blink::DewFormElementIsCandidate`). Moves capture-time broken-link repair (`html_anchor_element.cc`, `hit_test_result.cc`, `event_dispatcher.cc`), trusted-input edit detection + recent input + form-submit / autofocused-input safety net (`event_dispatcher.cc`), print hold (`local_dom_window.cc`, `document.cc`), per-frame native hooks opt-in (`local_dom_window.cc`), and media/EME wake (`html_media_element.cc`, `audio_node.cc`, `media_keys.cc`, `navigator_request_media_key_system_access.cc`, `media_session.cc`) into Blink C++ hooks so clean HTTP subframes run with 0 bytes of Dew JS bootstrap (`window.dew`, `kFrameBootstrap`, Proxies, and capture listeners skipped until lazily armed). Exports `dew_native_broken_link_repair_v1`, `dew_set_trusted_input_callback_v1`, `dew_set_form_submit_callback_v1`, `dew_frame_had_recent_trusted_input_v1`, `dew_native_print_hold_v1`, `dew_set_frame_shown_v1`, `dew_set_frame_native_hooks_v1`, `dew_register_media_wake_v1`, and `dew_capture_media_hooks_v2`. Falls back to the JS bootstrap when absent or disabled via `DEW_ENGINE_NO_NATIVE_BOOTSTRAP=1`.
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
