# Dew's Chromium patches (CEF 158)

The release engine is CEF 158.0.3 (commit `8c29be2`, branch 8127), Chromium 158.0.8127.18. `scripts/build-codec-cef.sh`
applies every `*.patch` here, in name order, to the tree `../cef-chromium-build-158` next to the main checkout, and the
publisher checks that the release engine holds exactly this list. `pending/` holds patches that are on main but not in
the release engine yet.

The 156 set (CEF 156.0.15, branch 8078, the release engine until this move) is in `8078/`, as it was on main
before the move: `scripts/build-codec-cef.sh --branch 8078` still builds it, so going back is a revert, not a refit
(see `8078/README.md`).

What the move from 156 changed, patch by patch: `REFIT.md` has the full story. In short:

| Patch | On 158 | Why |
|---|---|---|
| 0001, 0002, 0004, 0007, 0009, 0010, 0011, 0013, 0014, 0017, 0020, 0021 | as on 156 | Apply unchanged; each one's 158 context is checked in `REFIT.md`. |
| 0008 no-download-ui-without-toolbar | refitted | 158's downloads button is a `DownloadButton` interface, not a view: the check asks for its anchor view. |
| 0012 page-content | refitted | 158's `AIPageContentError` is a struct: the log line reads its `message`. |
| 0016 extension-priority-lease | refitted | 158 renamed `execution_context_priority` to `priority` (folders, namespace); the voter moved with it. |
| 0018 device-choosers-and-file-access-prompts | refitted | The file-access dialog takes an `AccessTrigger`; its request manager is tab user data and clears on discard, so the app's answer is applied only while the same request is current. |
| 0019 chrome-windows-without-top-ui | refitted | The app-menu anchor comes from the toolbar button provider; `TYPE_PICTURE_IN_PICTURE` became `TYPE_FLOATING`. |
| 0022 external-message-pump-returns-when-idle | new here, refitted | Was pending on 156. On 158 it runs the idle work on every turn left with only delayed work, as CEF 8127's own pump does. |
| 0026 native-form-signal | new here, refitted | Was a measurement-engine patch on 156. 158 changed Blink's `DidChangeFormRelatedElementDynamically` to pass the control type and make the element only on request; the same rule is told from the type. |
| 0027 main-frame-60hz-live-switch | new here | Lets Dew lift `ThrottleMainFrameTo60Hz` per renderer while it runs (export `dew_main_frame_full_rate_v1`), so High refresh rate can follow the power source without a restart. One `.cc` file; unset, Chrome's behaviour is unchanged. Dew's side is a separate PR. |
| 0028 cookie-key-both | new here | Chromium 158's `KeychainKeyProviderUserDataDirProtection` (on by default) blocks the "v10" key outside Chrome's default data folder (Dew's always), and the cookie store then deletes every site group holding a v10 cookie at load: everyone updating from a 156 engine was signed out. With this patch both keys always read (v10, salt `saltysalt`; v11, salt `pepper`), from one Keychain lookup shared by both, so the two keys are there or missing together. The writer stays upstream's: v11 outside the default folder with the feature on, v10 otherwise. Three files (`browser_process_impl.cc` and the Keychain key provider). Must stay in every engine from now on (an engine without it deletes again): release packaging refuses a 158+ engine without it. Upstream's tests that expect v10 to be unavailable outside the default folder fail with it by design; on a refit, fix the patch, never drop it for them. |

0003 and 0005 stay dropped (Chromium and CEF have their fixes since 156).

The ones that waited in `pending/` and joined the 158 release engine together (2026-11-19):
engine `4C4C4482-5555-3144-A199-B203A2B6FFE2` (`cef_binary_158.0.3+g8c29be2+chromium-158.0.8127.18_macosarm64_codecs_patched_official`),
the same CEF and Chromium as above, built `--official` with every patch here applied in name order. None changes a
feature default or touches os_crypt, the cookie store or profile storage. The app looks up 0029's and 0032's exports; without
0029's it keeps every WebAuthn flow in the page, without 0032's Chrome's own extension dialogs show (Dew no longer
presses their buttons for the person). 0006, 0030 and 0031 have none.

Checked on this engine itself (2026-11-19, on a test Mac: main's app with its framework swapped in, all 7 new exports
there): self-tests `prompts,profiles,chrometabs,webstore,extensions,extpermissions` 171 passed, 1 ENV (a phone sign-in
isn't started while macOS hasn't asked about Bluetooth); the app showed Chromium's passkey steps (security key, way
selection, Bluetooth) and Chrome made no extension dialog. Again with `SELFTEST_PASSKEY_HYBRID=1`, `prompts` 61 passed, 3
ENV (window not key): the phone sign-in reached the app's Bluetooth step, and the quit after took 114 ms in
`CefShutdown`, no forced exit. E2E: the passkey card specs, `ui/find bar*` and `engine/find: counts…` 10/10.

| Patch | On 158 | Why |
|---|---|---|
| 0006 webauthn-embedder-window | as written for 156 | System passkeys (waiting for Apple's browser passkey capability): Chrome's WebAuthn delegate finds no Views widget for a page in Dew's own NSWindow, and without a window it skips the iCloud Keychain discovery. The patch gives it the window that holds the page now (none for a hidden page's modal request, so a sheet never opens over another page). Three files, `chrome/browser/webauthn/chrome_authenticator_request_delegate{.cc,_mac.h,_mac.mm}`; no export. Applies to 158 unchanged; the 156 copy is in `8078/pending/`. |
| 0029 webauthn-dialog-in-embedder | written for 156, carried unchanged | Passkeys from a phone or a security key in Dew's own card: Chromium's WebAuthn dialog's steps go to the app (exports `dew_webauthn_set_handler`, `_state`, `_action`, `_pin`) instead of Chrome's tab-modal widget, and the app sets `DEW_ENGINE_PASSKEY_DIALOG` so Dew's passkey gate lets modal sign-ins and creates through; without the exports the gate keeps every WebAuthn flow in the page. Edits `chrome_authenticator_request_delegate.cc` in a different place from 0006 (they apply in name order, in the other order, and 0029 comes off with 0006 on; checked 2026-11-18); this engine is the first build with both (its dev engine, `e20261118-120220-passkey-158-10832`, had it without 0006; two duplicate `using Step` lines that build warned about were dropped after it). Moved with 0031, which a phone sign-in needs. |
| 0030 find-scroll-to-match | new here | Find in page scrolls to its match again. Chromium 158 added `scroll_to_match` to `FindTabHelper::StartFinding` ahead of `run_synchronously_for_testing`; CEF 158.0.3's `CefBrowserHostBase::Find` still passes five arguments, so its `false` for the test flag turned scrolling off. One line in `cef/libcef/browser/browser_host_base.cc` (after 0009's hunk there); no export: without it find steps and counts but doesn't scroll. On a refit, drop it once CEF passes the parameter itself. |
| 0031 bluetooth-permission-prompt-continue-on-shutdown | new here | Quitting while macOS's first "Dew would like to use Bluetooth" alert is up no longer waits for it. A phone sign-in (0029) runs `BluetoothAdapterMac::TriggerSystemPermissionPrompt`, which posts `[IOBluetoothDevice pairedDevices]` to the thread pool, blocking until the alert is answered; posted SKIP_ON_SHUTDOWN, it held `CefShutdown` until Dew's 10 s quit watchdog. The patch posts it CONTINUE_ON_SHUTDOWN (it touches no Chromium object). One task trait in `device/bluetooth/bluetooth_adapter_mac.mm`, no file another patch touches. Checked on a 158 dev engine with 0029 and 0031 (`e20261118-224712-bt-quit-hang-25585`): quit with the alert unanswered, 692 ms in `CefShutdown`, no forced exit. Upstream and Chrome 157 wait the same way. |
| 0032 extension-prompts-in-embedder | new here | Chrome asks Dew instead of making its extension confirmation dialogs: installs (the Web Store's, a dropped .crx), re-enables with new permissions, an extension's `permissions.request` (`ExtensionInstallPrompt::ShowConfirmation()`, after Chrome's test auto-confirm) and removals (`ExtensionUninstallDialogImpl::Show()` / `Close()`), plus `cef/libcef/browser/chrome/extensions/dew_extension_prompts.{h,cc}` (in `cef/BUILD.gn` after the views files, clear of 0014's and 0016's lines) with `dew_extension_prompts_set_handler`, `_answer` and the marker `dew_extension_prompts_v1`. A prompt the app can't ask is aborted, never accepted; without a handler Chrome's dialogs show as in Chrome. With every release engine carrying it, the app's acceptor (which held Chrome's dialogs at alpha 0.02 and pressed their buttons) is gone: on an engine without the marker Chrome's own dialogs ask the person, and release packaging refuses a 158+ engine without this patch in its list. Its dev engine had 0028 too. |

Each patch is a unified diff relative to `chromium/src` (CEF's own files under `cef/`), applied with `git apply -p1`.
