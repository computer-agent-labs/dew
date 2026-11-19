# Patches waiting for the release engine

A patch here is on main but not yet in the release engine (`ThirdParty/cef/<dist>_codecs_patched_official` in the
release build): `scripts/build-codec-cef.sh` and the publisher's check only read `docs/engine-cef-patches/*.patch`,
so releases go out without it. The app must fall back when the patch's exports are missing.

Waiting now: `0006-webauthn-embedder-window.patch` (system passkeys): the passkey sheet gets the window that holds
the page. It is here for the 158 copy: the 156 copy applies to CEF 158 unchanged (`git apply` on the refit's
mirror tree; not compiled on 158). The 156 copy, ported and compiled with the switch to 156, is in `../8078/pending/`.

Waiting now: `0030-find-scroll-to-match.patch` (find in page scrolls to its match on 158). Chromium 158 added a
`scroll_to_match` parameter to `FindTabHelper::StartFinding`, ahead of `run_synchronously_for_testing`; CEF 158.0.3's
`CefBrowserHostBase::Find` still passes five arguments, so its `/*run_synchronously_for_testing=*/false` lands in
`scroll_to_match`, and Blink makes the match current without scrolling to it (`TextFinder::FindInternal` scrolls only
when it's set). The patch passes `scroll_to_match` true, as Chrome's find bar does. One line in
`cef/libcef/browser/browser_host_base.cc`, which 0009 also touches (at its top; this applies after it). No export:
without it, find still steps and counts, it just doesn't scroll.

0022 (external message pump), 0026 (native form signal) and 0027
(main frames at 60 Hz switched live, for High refresh rate; written for 158) went straight to the top level with the
move to CEF 158 (see `../REFIT.md`).

Drafted, not on main, built only into the measurement engine E26 (release engine + 0026): `0026-native-form-signal.patch`,
for a measurement engine only. When Dew's renderer-side app turns it on, Chrome's
`AutofillAgent` (the frame's `WebAutofillClient` in CEF's Chrome runtime) handles Blink's
`DidChangeFormRelatedElementDynamically` for a form, an `<input>` or a `<select>` (`kAdd`, `kRemove`, `kReassociate`;
`kHide` is ignored) ahead of Chrome's own filters. It sets a per-frame bit and, if none is pending, posts one
`kInternalDefault` task. That task runs `__dewFields.engineWake()` in the frame's main world, so nothing calls V8 inside
Blink's callback. It also posts one wake after DOMContentLoaded, because Blink says nothing until the page's own
DOMContentLoaded handlers have run. The export `dew_native_form_signal_v1(int enable)` turns it on (1) or off (0) for
the renderer process and answers 1. A missing symbol means the scripts keep their observers. It touches one file,
`components/autofill/content/renderer/autofill_agent.cc`, and no header, so the relink recipe recompiles that one object
and no includers. `0026-COVERAGE.md` has the map of what Blink's signal covers, the two cases that keep a narrow observer
(type flip, login shown later), and the script-side changes it needs. Checked with `git apply --check` (and `-R`)
against the 156.0.8078.80 file. No top-level or pending patch touches that file.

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
