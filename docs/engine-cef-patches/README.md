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

0003 and 0005 stay dropped (Chromium and CEF have their fixes since 156). `pending/` keeps 0006 (system passkeys),
which applies to 158 unchanged.

Each patch is a unified diff relative to `chromium/src` (CEF's own files under `cef/`), applied with `git apply -p1`.
