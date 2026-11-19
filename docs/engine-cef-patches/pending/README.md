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

Waiting too: `0032-extension-prompts-in-embedder.patch`: Chrome confirms extension installs (the Web
Store's, a dropped .crx), re-enables with new permissions, an extension's `permissions.request` and removals by asking
Dew instead of making its dialogs. Two hook points, `ExtensionInstallPrompt::ShowConfirmation()` (after Chrome's test
auto-confirm) and `ExtensionUninstallDialogImpl::Show()` / `Close()`, plus a new CEF file
`cef/libcef/browser/chrome/extensions/dew_extension_prompts.{h,cc}` (in `cef/BUILD.gn` after the views files, clear
of 0014's and 0016's lines, so each patch reverse-checks on its own) with the exports
`dew_extension_prompts_set_handler`, `dew_extension_prompts_answer` and `dew_extension_prompts_v1`. A prompt
the app can't ask is aborted, never accepted; an answer reaches Chrome only while it still waits, and a profile's
prompts end with it (installs aborted, removals left to the dialog's own report); without a handler Chrome's dialogs
show as in Chrome. The app keeps the acceptor for an engine without it. Built as a dev engine (with
0028); not in a release engine yet.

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

`0029-webauthn-dialog-in-embedder.patch` (passkeys from a phone or a security key in Dew's own card):
Chromium's passkey dialog becomes the app's. Written against the 156 sources and carried to
158 (CEF `8c29be2`, Chromium 158.0.8127.18) unchanged: it applies on top of every top-level patch there. It doesn't need
0006, and the two work together: both edit `chrome_authenticator_request_delegate.cc`, in different places, and on the
158 tree with every top-level patch they apply in name order (0006, then 0029), in the other order, and 0029 comes off
again with 0006 still on (checked 2026-11-18). The 158 dev engine its tests ran on,
`e20261118-120220-passkey-158-10832`, had 0029 (under its earlier name, 0028) without 0006, so the two haven't been
compiled together yet; two duplicate `using Step` lines that build warned about (`-Wshadow`) were dropped after it.
Without its exports the gate keeps every WebAuthn flow in the page, as on today's release engine.

Before 0029 moves to the release engine:

- 0006 and 0029 compiled together on 158 (a dev engine with both), and its checks run.
- No quit hang while macOS's "Dew would like to use Bluetooth" alert is up: covered by 0031 (below), which moves with
  0029. Checked 2026-11-18 on a test Mac with a 158 dev engine with 0029 and 0031
  (`e20261118-224712-bt-quit-hang-25585`): a phone-only sign-in, Dew quit while macOS's alert was unanswered and
  Chromium's `pairedDevices` task was blocked on it (spindump just before the quit; tccd answered neither request
  before Dew exited): `shutdown complete`, 692 ms in `CefShutdown`, Dew gone 1.1 s after the quit, no forced exit.
  Without 0031 the same quit waited in `CefShutdown` until the 10 s quit watchdog.
- Checks with a real phone and a real security key on a 158 engine with 0029 (Tests).

`0031-bluetooth-permission-prompt-continue-on-shutdown.patch` (moves to the release engine with 0029): one task
trait in `device/bluetooth/bluetooth_adapter_mac.mm`. When a phone sign-in needs Bluetooth and macOS hasn't asked yet,
`BluetoothAdapterMac::TriggerSystemPermissionPrompt` posts `[IOBluetoothDevice pairedDevices]` to the thread pool, and
that call blocks until the person answers macOS's "would like to use Bluetooth" alert. Posted SKIP_ON_SHUTDOWN (the
default), the task, once started, holds `ThreadPoolInstance::Shutdown()`, so `CefShutdown` waited in
`TaskTracker::CompleteShutdown` until Dew's 10 s quit watchdog ended the process. 0031 posts it CONTINUE_ON_SHUTDOWN:
it touches no Chromium object and drops the result, so it is left running at exit. Upstream has the same code, and
Google Chrome 157 waits the same way, until its own 10 s teardown watchdog kills it ("Teardown watchdog expired"). It
doesn't need 0029 and touches no file another patch here or at the top level does. Without 0029 nothing in Dew posts
that task: in 158's source `TriggerSystemPermissionPrompt` runs only from the adapter's `RequestSystemPermission`, whose
callers on the Mac are WebAuthn's `BleAdapterManager::RequestBluetoothPermission` and Digital Credentials' cross-device
transaction, both kept in the page by the gate (checked 2026-11-19). Web Bluetooth's chooser never calls it: its
adapter's `LazyInitialize` starts `PollAdapter`, which calls `[IOBluetoothDevice pairedDevices]` on the UI thread. So a
chooser can raise macOS's Bluetooth alert today, but leaves no thread-pool task for shutdown to wait on (whether that
UI-thread call waits for the alert wasn't measured). Diagnosis (symbolized samples, Chrome's runs): 2026-11-18.

Before that: 0011, 0012, 0013, 0014, 0016, 0017, 0018, 0019, 0020 and 0021 waited here (from 2026-11-04 on) and moved
to the top level together on 2026-11-11, with the official 156 engine that holds them (see `../8078/README.md`). 0015
(top-strip copy) never landed here. `0009-page-discard-in-place.patch` waited here from 2026-10-30
until the release engine switched to the official build.

To ship a patch from here: fit it to the tree with every top-level patch applied (they apply in name order), move it to
`docs/engine-cef-patches/`, rebuild the release engine with `scripts/build-codec-cef.sh --official` on the publisher's
Mac, swap the dist in, then land. A top-level patch on main that the release engine lacks stops publishing.
