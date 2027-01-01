# Dew's Chromium patches (CEF 158)

The release engine is CEF 158.0.7 (commit `8900448`, branch 8127), Chromium 158.0.8127.108. `scripts/build-codec-cef.sh`
applies every `*.patch` here, in name order, to the tree `../cef-chromium-build-158` next to the main checkout. Dew's
releases are built only with an official engine that holds exactly this list.

Patches may stack: a later patch may edit lines an earlier one added (0044 and 0047 sit on 0022's, 0050 on
0009's). So whether a patch is "already applied" isn't asked patch by patch. `scripts/engine-source-state.py` takes the
files the patches touch as they were before Dew's patches (their HEAD, plus CEF's own patches), replays the list on a
temp copy one patch at a time, in name order, and finds the step the tree's files equal: all of them is applied, an
earlier step means the rest still have to go on (`build-codec-cef.sh` applies them), and no step at all is a patch
applied twice or a change outside the list. Nothing is reversed, so an identical block elsewhere in a file can't
mislead it. Dew's official engine builds use the same replay, in a fresh tree and in an incremental one
when the list changes: that one is moved to the new list's replay, never by reversing a patch. A patch only
has to apply in name order after the ones before it. Not supported, and refused by name: git copy patches, and a patch
that turns a directory into a file or back. Before 2026-11-26 each patch had to reverse on its own with the rest
applied, which is why some notes below say a patch keeps out of another's hunks.

A tree that holds an older list is at no point of a new one when a patch joins with a lower number than patches the
tree already has (0024 and 0025 sort before 0028), so `build-codec-cef.sh` on it stops: `--official` at once, a dev
build after a warning, when its patch-by-patch fallback reaches a stacked hunk (0044 and 0047 rewrote 0022's).
Rebuild such a tree from the files as they were before Dew's patches (their HEAD plus CEF's own patches), or move it
to the new list by replay.

`pending/` holds patches that are on main but not in the release engine yet: new ones, and updates of patches here. A
shipped patch changes in place, one patch per concern: its new version waits in `pending/` under exactly its name until
the next official engine is built with it and that engine's change writes it over the file here
(`pending/README.md`). Earlier changes were new patches on top of the old one (0044 and 0047 on 0022) or edits here
with the release engine rebuilt by hand (0026's v2).

An engine move gets a run of the real updater from a signed-in profile (R1 in its PR) when it can change data a profile
already has. The engine train rules that run out itself when the new engine, on the same Chromium, toolchain and GN
args as the release engine, differs from it only in compiled files outside [`r1-storage-paths.txt`](r1-storage-paths.txt)
and no changed patch line switches a feature, registers or writes a pref, or is in a GN build file; a patch that
changes a file on that list needs the run.

The patches' names are `dew_…` (exports), `dew-…` (switches), `Dew…` (types, `DewExtensionLease`) and
`-dew_add/removeChromiumNotificationDelegate:` (0038's selectors on the embedder): the app looks each export up as
`dew_NAME` (`dew::EngineExport`, the helper's `PatchExport`). Every engine in use (the release engine, the test Macs' and
the dev dists) has these names.

The 156 set (CEF 156.0.15, branch 8078, the release engine until this move) is no longer kept in this tree, nor
`scripts/build-codec-cef.sh --branch 8078`, which built it.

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
| 0026 native-form-signal | new here, refitted | Was a measurement-engine patch on 156. 158 changed Blink's `DidChangeFormRelatedElementDynamically` to pass the control type and make the element only on request; the same rule is told from the type. v2 (in place under the same name): a second, narrow mode in Blink. A frame wakes only once it has shown a candidate field (a password box, a field in a form, a form-less field with an autocomplete token), found by DOM reads only; that latches the frame until its next document, and a latched frame wakes as in v1. A frame with no candidate (a to-do list's checkboxes and buttons) gets no wake, not even the one after DOMContentLoaded. Two new exports: `dew_native_form_signal_v2(mode)` (0 off, 1 broad = v1's filter, 2 narrow; answers 2) and `dew_native_form_signal_v2_stats(uint64_t out[4])` (hook calls, candidates, wakes, latches: one per document latched). `dew_native_form_signal_v1(enable)` keeps its meaning (on = broad, answers 1), so an app that only knows v1 behaves as before. The engine reads no environment variable; `DEW_ENGINE_FORM_SIGNAL=v1` is the app's switch (it then asks v2 for mode 1). |
| 0027 main-frame-60hz-live-switch | new here | Lets Dew lift `ThrottleMainFrameTo60Hz` per renderer while it runs (export `dew_main_frame_full_rate_v1`), so High refresh rate can follow the power source without a restart. One `.cc` file; unset, Chrome's behaviour is unchanged. Dew's side, High refresh rate's When plugged in, calls it. |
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

The ones that waited in `pending/` and joined the 158 release engine together (2026-11-20):
engine `4C4C4474-5555-3144-A165-6B8BA6BE6306` (`cef_binary_158.0.3+g8c29be2+chromium-158.0.8127.18_macosarm64_codecs_patched_official`),
the same CEF and Chromium as above, built `--official` with every patch here applied in name order. None changes a
feature default or touches os_crypt, the cookie store or profile storage. The app looks up 0033's and
0035's exports; without 0033's it keeps its old prompts, without 0035's it can't copy extensions into other profiles.
0034 has none.

- `0033-permission-allow-once.patch` (Chrome's "Allow this time" for site prompts and camera / microphone).
Three exports, no CEF API change: `dew_permission_prompt_allow_once_v1(prompt_id)` makes a
prompt's next `CEF_PERMISSION_RESULT_ACCEPT` call `PermissionRequestManager::AcceptThisTime` (only when every request
supports Chrome's temporary grants); `dew_media_allow_once_v1(browser_id, site_url, kinds)` writes Chrome's one-time
camera / microphone grant (`SessionModel::ONE_TIME`, kept by `OneTimePermissionProvider` in memory only);
`dew_media_allowed_once_v1(browser_id, site_url)` says which kinds a site has as one. Two CEF files:
`cef/libcef/browser/permission_prompt.cc` (which 0018 also touches: this applies after it, and keeps out of its hunks'
context, which the source-state check needed before patches could stack) and `cef/libcef/browser/media_access_query.cc`. Without
it the app keeps its old prompts ("Always allow" / "Not now"). Built and self-tested on an 8127 tree (2026-11-19).

- `0034-web-bluetooth-chooser-asks-os-permission-first.patch` (no freeze behind macOS's first Bluetooth alert).
A site's `navigator.bluetooth.requestDevice()` while Dew's Bluetooth answer is still
undetermined stopped the whole browser until the alert was answered: the chooser's first look at the adapter
(`GetDevices()`, `IsPowered()`) runs `BluetoothAdapterMac::LazyInitialize()` on the UI thread, whose IOBluetooth calls
wait for the answer. Google Chrome 157 freezes the same way (upstream). In
`content/browser/bluetooth/bluetooth_device_chooser_controller.cc`: with the status undetermined the chooser asks
through `BluetoothAdapter::RequestSystemPermission()` (the call WebAuthn's `BleAdapterManager` uses: a CBCentralManager
on the main queue raises the alert, and 0031's CONTINUE_ON_SHUTDOWN task touches IOBluetooth off the UI thread), stays
up (showing its scanning spinner, with no discovery running) and touches nothing until the answer, then checks again:
denied shows the chooser's not-allowed state, allowed (or still undetermined after a dismissed alert, as
`BleAdapterManager` treats it) goes on to scanning as before. Once per chooser; a rescan while waiting (Dew's, or one
from an adapter power change) does nothing. In `device/bluetooth/bluetooth_low_energy_adapter_apple.mm`,
`RequestSystemPermission()` triggers the prompt only for the first request of a wait (the later ones' callbacks run with
the same answer): on Mac each trigger posts 0031's `pairedDevices` call, which holds one of the thread pool's two
BEST_EFFORT slots until the alert is answered, and every chooser (a page may call `requestDevice()` again under the same
click; Chromium doesn't consume the activation) and WebAuthn asks, so two would stop every other BEST_EFFORT task in the
browser. It keeps out of 0031's hunk (the source-state check needed that before patches could stack). An alert that ends with
no state change would leave later choosers and phone sign-ins waiting (Cancel works) instead of asking again; not seen
on macOS 27, where a dismissal is a denial. No export, no CEF file, no app change. Not covered: Web Serial's Bluetooth
serial ports (its chooser reaches the same adapter by another path). Upstreamable with a test (a fake adapter whose
permission stays undetermined).

- `0035-extension-installs-in-embedder.patch` (extension installs into a profile with no page). Dew copies its
extensions into separate-cookies workspaces' profiles, into the shared one from such a workspace, and from a private
page or an import. It made each copy through a hidden Web Store page in that profile, and in Europe Google's consent
page (consent.google.com) stood in the way. `dew_webstore_install_v1` installs a store extension the way the store's
own install does once the person said yes: WebstoreInstaller with the no-prompt approval, the store's signed CRX, marked
as from the store. `dew_unpacked_load_v1` loads an unpacked one as "Load unpacked" does. Both are two new files plus
two `cef/BUILD.gn` lines, and one exception in CEF's download delegate: CEF rejects a download with no CEF browser of
its own (`OnDownloadCreated`), so it lets the Web Store installer's (`DownloadSource::EXTENSION_INSTALLER`) through to
Chrome's installer. No Chromium file is edited. 0035 is independent of 0033 (allow once) and 0034 (Web Bluetooth
asks macOS first): it took the next free number, and none needs another. Dew's side doesn't fall back: there's no
hidden store page any more, so it lands only once this engine is the release one, and release packaging then refuses
a 158 engine without 0035.

| Patch | On 158 | Why |
|---|---|---|
| 0006 webauthn-embedder-window | as written for 156 | System passkeys (releases claim Apple's browser passkey capability since it was granted): Chrome's WebAuthn delegate finds no Views widget for a page in Dew's own NSWindow, and without a window it skips the iCloud Keychain discovery. The patch gives it the window that holds the page now (none for a hidden page's modal request, so a sheet never opens over another page). Three files, `chrome/browser/webauthn/chrome_authenticator_request_delegate{.cc,_mac.h,_mac.mm}`; no export. Applies to 158 unchanged; the 156 copy is no longer kept in this tree. |
| 0029 webauthn-dialog-in-embedder | written for 156, carried unchanged | Passkeys from a phone or a security key in Dew's own card: Chromium's WebAuthn dialog's steps go to the app (exports `dew_webauthn_set_handler`, `_state`, `_action`, `_pin`) instead of Chrome's tab-modal widget, and the app sets `DEW_ENGINE_PASSKEY_DIALOG` so Dew's passkey gate lets modal sign-ins and creates through; without the exports the gate keeps every WebAuthn flow in the page. Edits `chrome_authenticator_request_delegate.cc` in a different place from 0006 (they apply in name order, in the other order, and 0029 comes off with 0006 on; checked 2026-11-18); this engine is the first build with both (its dev engine, `e20261118-120220-passkey-158-10832`, had it without 0006; two duplicate `using Step` lines that build warned about were dropped after it). Moved with 0031, which a phone sign-in needs. |
| 0030 find-scroll-to-match | new here | Find in page scrolls to its match again. Chromium 158 added `scroll_to_match` to `FindTabHelper::StartFinding` ahead of `run_synchronously_for_testing`; CEF 158.0.3's `CefBrowserHostBase::Find` still passes five arguments, so its `false` for the test flag turned scrolling off. One line in `cef/libcef/browser/browser_host_base.cc` (after 0009's hunk there); no export: without it find steps and counts but doesn't scroll. On a refit, drop it once CEF passes the parameter itself. |
| 0031 bluetooth-permission-prompt-continue-on-shutdown | new here | Quitting while macOS's first "Dew would like to use Bluetooth" alert is up no longer waits for it. A phone sign-in (0029) runs `BluetoothAdapterMac::TriggerSystemPermissionPrompt`, which posts `[IOBluetoothDevice pairedDevices]` to the thread pool, blocking until the alert is answered; posted SKIP_ON_SHUTDOWN, it held `CefShutdown` until Dew's 10 s quit watchdog. The patch posts it CONTINUE_ON_SHUTDOWN (it touches no Chromium object). One task trait in `device/bluetooth/bluetooth_adapter_mac.mm`, no file another patch touches. Checked on a 158 dev engine with 0029 and 0031 (`e20261118-224712-bt-quit-hang-25585`): quit with the alert unanswered, 692 ms in `CefShutdown`, no forced exit. Upstream and Chrome 157 wait the same way. |
| 0032 extension-prompts-in-embedder | new here | Chrome asks Dew instead of making its extension confirmation dialogs: installs (the Web Store's, a dropped .crx), re-enables with new permissions, an extension's `permissions.request` (`ExtensionInstallPrompt::ShowConfirmation()`, after Chrome's test auto-confirm) and removals (`ExtensionUninstallDialogImpl::Show()` / `Close()`), plus `cef/libcef/browser/chrome/extensions/dew_extension_prompts.{h,cc}` (in `cef/BUILD.gn` after the views files, clear of 0014's and 0016's lines) with `dew_extension_prompts_set_handler`, `_answer` and the marker `dew_extension_prompts_v1`. A prompt the app can't ask is aborted, never accepted; without a handler Chrome's dialogs show as in Chrome. With every release engine carrying it, the app's acceptor (which held Chrome's dialogs at alpha 0.02 and pressed their buttons) is gone: on an engine without the marker Chrome's own dialogs ask the person, and release packaging refuses a 158+ engine without this patch in its list. Its dev engine had 0028 too. |

0026 v2 joined the 158 release engine (2026-11-21): engine `4C4C44E5-5555-3144-A199-8A63CF1B6616` (`cef_binary_158.0.3+g8c29be2+chromium-158.0.8127.18_macosarm64_codecs_patched_official`), the same CEF and Chromium as above and the same 29 patches as `4C4C4474`, with 0026's text replaced by v2 (README row 0026), built `--official` with every patch here applied in name order (59,444 steps in a clone of the warm 158 tree; source state `c2264ebc…`, source inputs `967edd89…`, 205,125 files). Checked: the Info.plist list is the 29 names (0026 keeps its name); `nm -gU` is 4474's 2,819 exports plus `dew_native_form_signal_v2` and `dew_native_form_signal_v2_stats`, none missing, v1's export kept; the framework holds no `DEW_ENGINE_FORM_SIGNAL` string (the engine reads no environment); the dSYM UUID matches; only the framework, three dylibs, the Info.plist and the two records differ from 4474's dist.

The ones that waited in `pending/` and joined the 158 release engine together (2026-11-26):
engine `4C4C44CA-5555-3144-A102-5A647A7D6BB3` (`cef_binary_158.0.3+g8c29be2+chromium-158.0.8127.18_macosarm64_codecs_patched_official`),
the same CEF and Chromium as above, built `--official` with every patch here applied in name order (the first official
engine with stacked patches: 0050 edits after 0009's exports, and the check replays the list in order). None changes
a feature default or touches os_crypt, the cookie store's code or profile storage. The app looks up
their exports and falls back without them, as each story says; 0025 has none.

- `0024-certificate-error-strict.patch` (no Continue anyway on certificate errors for hosts that only allow secure
  connections, as Chrome does). One file, `cef/libcef/browser/certificate_query.cc`: CEF passes Chrome's
  `strict_enforcement` (HSTS from the preload list or the site's header) to `AllowCertificateError` and ignored it,
  handing every main-frame error to the client with a callback that can continue. Now a strict error's callback turns
  `Continue()` into a deny, and two exports: `dew_certificate_error_is_strict_v1()` (true while the client's
  `OnCertificateError` runs for a strict error, UI thread) and `dew_hsts_active_v1(profile_path, host, context,
  done)` (`NetworkContext::IsHSTSActiveForHost` for the loaded profile at that cache path; for an empty path, a private
  page's, or a profile not loaded, the preload list's answer only, from `GetHSTSState`'s static fields, so no other
  profile's sites leak in; `done` runs once on the UI thread, false if the network service goes away). Dew's side: a Chromium page's card
  has no Continue anyway for a strict error, and a WebKit page asks the second export before its card.
  Without the exports, every error offers Continue anyway as
  before. Chromium pages get it from engine `4C4C44CA` on. Built first as a 158 dev engine.

- `0025-folder-pickers-ask-for-a-folder.patch` (a site's folder picker asks Dew for a folder).
  File System Access's `showDirectoryPicker()` opens `ui::SelectFileDialog::SELECT_FOLDER`, and CEF 158's
  `SelectFileToFileChooserParams` (`cef/libcef/browser/file_dialog_manager.cc`) had no case for it: the mode stayed
  `kOpen`, Dew was asked for a file (`FILE_DIALOG_OPEN`) and its panel couldn't choose a folder. Two `case` lines map
  SELECT_FOLDER and SELECT_EXISTING_FOLDER to `kUploadFolder`, beside SELECT_UPLOAD_FOLDER, the one folder mode
  `MaybeRunDelegate` passes on as `FILE_DIALOG_OPEN_FOLDER`. The client's one folder path reaches the picker as is (the
  upload-folder expansion into files is only on the `<input webkitdirectory>` path). No export, no other patch touches
  the file, and no Dew change: without 0025 the folder picker stays a file open, as before. It took 0025, a number
  no patch had used.

- `0036-clear-website-data.patch` adds a website-data inventory and remover scoped to a loaded regular profile. The
  inventory uses Chromium's browsing-data model to find cookies, Local Storage and quota-managed site storage,
  including for closed sites with no cookies. A selected-site clear uses the same site key as the inventory and deletes
  that site's cookies and DOM storage across its origins. The clear callback reports cookie completion separately so a
  partial clear can still sync deliberate cookie removal. Older engines keep the cookie inventory and best-effort
  clearing, with limited coverage shown in Settings. The real-engine gate is `website-data-clear` with and without the
  patch, plus `sync-cookie-wipe` for cookie propagation. The exports stay at the end of `chrome_browser_context.cc`,
  outside 0010's patch context. (That was needed when each patch had to reverse on its own; since 2026-11-26 patches
  may stack, and the check replays the whole list in order on the files as they were before Dew's patches; see the
  top of this README.)

- `0038-site-notifications-through-usernotifications.patch` (sites' banners from Dew reach macOS). Chromium 158 posts a site's banners from the browser process through `NSUserNotificationCenter`, and usernoted
  refuses that API from an app that has used `UNUserNotificationCenter`, as Dew's own notifications do ("Legacy client …
  connecting to modern client. You can't mix modern clients with legacy clients", then "Denying message" for every
  post): a published Dew lost every site banner from its second launch on. Two files under
  `chrome/services/mac_notifications/`. `mac_notification_provider_impl.mm`: in the browser process (no `--type`) the
  provider binds Chromium's own `MacNotificationServiceUN` (upstream's, used for installed web apps' shims) on
  `[UNUserNotificationCenter currentNotificationCenter]` instead of `MacNotificationServiceNS`; the "Alerts" helper, its
  own bundle, keeps `NSUserNotificationCenter`. It also exports `dew_mac_notifications_un_v1` (returns 1).
  `mac_notification_service_un.mm`, for the centre it now shares with Dew: the centre has one delegate per process, so
  when the centre's delegate answers `-dew_addChromiumNotificationDelegate:` the service hands it its own delegate
  instead of taking the centre's (and `-dew_removeChromiumNotificationDelegate:` at its end; otherwise as upstream);
  delivered notifications without Chromium's id in their user info (Dew's own) are left out of
  `GetDisplayedNotifications` and the start-up list; and `CloseAllNotifications` removes only Chromium's (by
  identifier), not every delivered notification. The service still never asks macOS for permission by itself (upstream's
  `RequestPermission` is only for shims): Dew asks at launch while macOS hasn't been asked for it (as
  Chrome does). Dew's side: with the export, `AgentNotifications` becomes the centre's delegate before
  `CefInitialize` and passes on responses and presentations for sites' notifications (`NotificationCenterSharing`, by
  Chromium's notification id in the user info; a click on a site's banner also brings Dew forward, which Chromium's UN
  service asks macOS not to do); without it nothing changes (banners stay on `NSUserNotificationCenter`). Built and
  checked on a 158 dev engine, run on macOS 27.2.1.

- `0050-temporary-page-fit-zoom.patch` exports `dew_page_fit_zoom_v1` for one main frame's temporary layout
  zoom. It uses Chromium's temporary zoom map without changing controller mode or any origin's zoom. The controller
  keeps reporting the site's ordinary zoom to Chrome and extensions. Navigation, manual zoom, or an extension
  taking control releases the temporary entry. Dew only offers fitting with the export, and checks actual renderer
  layout before confirming a fit. The `ui/page width fit*` spec checks the right edge, an inner scroller, Actual Size
  and another tab on the same origin, including a fresh navigation while the first page is fitted.

0052 joined the 158 release engine (2026-11-28): engine
`4C4C44AF-5555-3144-A10B-786ABCDCF10B` (`cef_binary_158.0.3+g8c29be2+chromium-158.0.8127.18_macosarm64_codecs_patched_official`),
the same CEF and Chromium as above, built `--official` with every patch here applied in name order. It changes no
feature default and touches neither os_crypt, the cookie store's code nor profile storage.

- `0052-extensions-see-private-pages.patch`. Each private
  page has an off-the-record profile of its own (CEF's unique OTR profile of the shared or a separate profile, 0010),
  and Chrome's tabs and windows APIs only showed an extension its profile's primary OTR profile, so no extension saw a
  private page: tabs.sendMessage and scripting to one failed, and a tab it opened from one had an id it couldn't
  follow. With the patch, an extension allowed in incognito sees them as Chrome's sees every Incognito tab:
  `ExtensionTabUtil::IsPrivatePageProfileOf` (a CEF-unique OTR profile whose original profile is the extension's)
  counts in `GetTabById`, `GetControllerInProfileWithId`, `GetGroupById`, `GetSplitById`,
  `GetAllActiveWebContentsForContext` and `windows_util::CanOperateOnWindow`, beside the primary OTR profile, and only
  when the caller includes incognito. tabs.query and the "current window" already took any OTR child
  (`IsSameOrParent`, `GetOriginalProfile`). DevTools', captive portal and guest OTR profiles stay out. Three files
  (`extension_tab_util.{h,cc}`, `api/tabs/windows_util.cc`); no other patch touches them. One export,
  `dew_extension_private_pages_v1()` (returns 1): with it the engine gives a private page's extension popup the
  real page instead of the shim's stand-in, and the shim sends the popup's `tabs.create` without a window to the
  page's window (Chrome's popup in an Incognito window opens its tabs there). Without the export the app keeps the
  stand-in, as before. Chromium private pages get it from engine `4C4C44AF` on.

0054 joined the 158 release engine (2026-11-29): engine
`4C4C443E-5555-3144-A1DF-D9B39CE28261` (`cef_binary_158.0.3+g8c29be2+chromium-158.0.8127.18_macosarm64_codecs_patched_official`),
the same CEF and Chromium as above, built `--official` with every patch here applied in name order.

- `0054-third-party-cookies-per-site.patch` (the per-site switch and the login
  pop-up rule; third-party cookies stay off by default). A new file, `cef/libcef/browser/chrome/dew_third_party_cookies.cc`
  (one line in `cef/BUILD.gn`), and a hook in `chrome/browser/storage_access_api/storage_access_grant_permission_context.cc`
  at its three no-prompt refusals; no other patch touches those lines. Exports, all `dew_*_v1`:
  `dew_third_party_cookies_on_site_v1` / `_on_site_allowed_v1` / `dew_third_party_cookies_sites_v1` (Chrome's user
  bypass for one site), `dew_storage_access_grant_v1` / `_revoke_v1` / `dew_storage_access_grants_v1` (a STORAGE_ACCESS
  grant for a site pair with a lifetime), `dew_watch_login_popup_v1` (the pop-up rule, on the pop-up's main-frame user
  activation) and `dew_storage_access_refused_v1` (the refusals, to the app). No feature default changes. Without the
  exports the app changes nothing and shows none of its UI. Release engines have it from `4C4C443E` on.

0051, 0053, 0055 and 0056 joined the 158 release engine together (2026-11-30): engine
`4C4C44AC-5555-3144-A1FB-C1341F52E081` (`cef_binary_158.0.3+g8c29be2+chromium-158.0.8127.18_macosarm64_codecs_patched_official`),
the same CEF and Chromium as above, built `--official` with every patch here applied in name order. None of them
changes a feature default or touches os_crypt, the cookie store's code or profile storage.

- `0051-form-signal-v4-o1-narrow.patch` (engine speed). Replaces `AutofillAgent`'s `QuerySelectorAll("input,select,textarea")` and single-field `<form>` false-latching with a fast per-turn coalesced Blink classifier (`chrome_client_impl.cc` + `autofill_agent.cc`, inspecting only the deduplicated dirty forms / form-less controls touched during the turn after post-insertion attributes settle, with bounded stack-buffer `<label>` scanning) and adds a C++ wake callback (`dew_set_form_wake_callback_v1`) so zero-JS subframes arm lazily without `ExecuteScript`. Exports `dew_native_form_signal_v4`, `dew_set_form_wake_callback_v1`, and `dew_blink_focused_control_is_candidate_v1`. Falls back cleanly to 0040 v3 / 0026 v2 when absent.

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

- `0055-fedcm-in-embedder.patch`. FedCM in Dew's windows,
  with Chromium's bubble. Three files of `chrome/browser/ui/views/webid/`, no other patch touches them:
  `fedcm_account_selection_view_desktop.{h,cc}` (no modal without a views top-level widget, so every FedCM dialog is the
  bubble: button mode's modal dereferenced a null widget and crashed the browser; the bubble paints as active there, as
  its buttons drew disabled under a parent that's never active; the ambient bubble's modal-only step ends the request;
  the privacy and terms links open through the page's own `OpenURL`) and `fedcm_modal_dialog_view.cc`
  (a counter around the IdP pop-up's `OpenURLFromTab`). Exports, `dew_*_v1`: `dew_fedcm_in_embedder_v1` (1) and
  `dew_fedcm_popup_opening_v1` (non-zero inside that call, where CEF asks the embedder's `OnOpenURLFromTab`). No feature
  default changes in the patch. Without the exports the app keeps FedCM off, both sides, as before. Release engines
  have it from `4C4C44AC` on.

- `0056-zero-js-subframe-bootstrap.patch` (engine speed; depends on `0051` for `blink::DewFormElementIsCandidate`). Moves capture-time broken-link repair (`html_anchor_element.cc`, `hit_test_result.cc`, `event_dispatcher.cc`), trusted-input edit detection + recent input + form-submit / autofocused-input safety net (`event_dispatcher.cc`), print hold (`local_dom_window.cc`, `document.cc`), per-frame native hooks opt-in (`local_dom_window.cc`), and media/EME wake (`html_media_element.cc`, `audio_node.cc`, `media_keys.cc`, `navigator_request_media_key_system_access.cc`, `media_session.cc`) into Blink C++ hooks so clean HTTP subframes run with 0 bytes of Dew JS bootstrap (`window.dew`, `kFrameBootstrap`, Proxies, and capture listeners skipped until lazily armed). Exports `dew_native_broken_link_repair_v1`, `dew_set_trusted_input_callback_v1`, `dew_set_form_submit_callback_v1`, `dew_frame_had_recent_trusted_input_v1`, `dew_native_print_hold_v1`, `dew_set_frame_shown_v1`, `dew_set_frame_native_hooks_v1`, `dew_register_media_wake_v1`, and `dew_capture_media_hooks_v2`. Falls back to the JS bootstrap when absent or disabled via `DEW_ENGINE_NO_NATIVE_BOOTSTRAP=1`.

0057 joined the 158 release engine (2026-12-01): engine
`4C4C44CD-5555-3144-A188-F1E2AAD00904` (`cef_binary_158.0.3+g8c29be2+chromium-158.0.8127.18_macosarm64_codecs_patched_official`),
the same CEF and Chromium as above, built `--official` with every patch here applied in name order. It changes no
feature default and touches neither os_crypt, the cookie store's code nor profile storage.

- `0057-devtools-dock-in-page.patch` (DevTools docked in the page's own window, as in Chrome;
  2026-11-30). CEF's own patch never lets DevTools dock in a CEF browser's window, and CEF makes
  every Views-hosted page window a popup-type Browser, where Chromium's `DevtoolsUIController` docks nothing. With the
  export `dew_devtools_dock_v1(1)` (the app calls it after CefInitialize) a Views-hosted CEF window (Dew's own pages and
  the pop-ups it adopts; not a window Chrome made itself) of normal or popup type that has the DevTools UI controller
  docks DevTools as Chrome's own windows do: the front end gets `can_dock=true` (its ⋮ Dock side row), docked DevTools
  goes into the page's window's contents container, and the side and size are Chrome's `devtools.preferences`.
  `HasDevTools` and `CloseDevTools` see a docked DevTools too (it has no CEF browser host of its own), and while docking
  is on a DevTools front end's frame with no CEF browser is answered at once as excluded (as Chrome UI's is), not after
  CEF's 2 s new-browser-info timeout. Four files: `chrome/browser/devtools/devtools_window.cc` (the switch and the
  export) and CEF's `browser_host_base.cc` (also patched by 0009, 0030 and 0050, in other functions),
  `browser_info_manager.cc` and `devtools/devtools_window_runner.cc`. No CEF API change. Without the export the app
  turns nothing on and DevTools keeps its own window. Release engines have it from `4C4C44CD` on.

0059 joined the 158 release engine (2026-12-01): engine
`4C4C4427-5555-3144-A100-688C28D1F99A` (`cef_binary_158.0.3+g8c29be2+chromium-158.0.8127.18_macosarm64_codecs_patched_official`),
the same CEF and Chromium as above, built `--official` with every patch here applied in name order. It changes no
feature default and touches neither os_crypt, the cookie store's code nor profile storage.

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
  tests; without the exports the app registers nothing and the chooser hides as before. Six files: the bubble view,
  the selection view's .cc and .h, the helper's .h and .cc, `cef/BUILD.gn`. No CEF API change. Release engines have it
  from `4C4C4427` on.

0063 joined the 158 release engine (2026-12-02): engine
`4C4C44EA-5555-3144-A132-F7FB87833F9A` (`cef_binary_158.0.3+g8c29be2+chromium-158.0.8127.18_macosarm64_codecs_patched_official`),
the same CEF and Chromium as above, built `--official` with every patch here applied in name order. It changes no
feature default and touches neither os_crypt, the cookie store's code nor profile storage.

- `0063-chrome-made-tabs-after-global-release.patch` (a tab Chrome makes itself after an in-place account switch; after
  0048 and 0019, which touch the same file elsewhere). For a Browser Chrome makes itself (an extension's
  `chrome.tabs.create`, an extension window), CEF's `ChromeBrowserDelegate::SetAsDelegate` has no request context of
  its own and falls back to the global one, which 0048 sets to null on every in-place account switch
  (`DewEngineCore.letGoOfAccountProfile`). `CreateBrowserHost` then read that null context's browser context and crashed the
  app (`chrome_browser_delegate.cc`, at 0x8): an extension opening its welcome page after a sign-in to another
  account or a Log out, say. A null context now counts as one that doesn't match, so the Browser's own profile's
  context is taken, as it already was for a context of another profile. Export
  `dew_chrome_made_browsers_after_global_release_v1` (1), read as `DewEngineCore.chromeMadeTabsSurviveAccountSwitch` by the
  account-switch E2E (`account-data`), which skips its extension-tab step without it. One file, no CEF API change. Release engines have it
  from `4C4C44EA` on.

0057's update and 0058 joined the 158 release engine (2026-12-03): engine
`4C4C44DA-5555-3144-A1ED-C6B7296C941B` (`cef_binary_158.0.3+g8c29be2+chromium-158.0.8127.18_macosarm64_codecs_patched_official`),
the same CEF and Chromium as above, built `--official` with every patch here applied in name order. Neither changes a
feature default, nor touches os_crypt, the cookie store's code, or profile storage.

- `0057-devtools-dock-in-page.patch` (updated from `4C4C44CD`: docked DevTools' keys, right-click menu, and per-page
  "never dock" mark). Adds two capabilities on top of the original `4C4C44CD` patch: (1) Docked DevTools sits in Dew's
  own window, which has no views host, so Chrome's Mac paths dropped its keys and context menu. Unhandled keys from
  docked DevTools (⌘C, ⌘V, ⌘X, ⌘A, ⌘Z and Dew's own ⌘ shortcuts) now go to the inspected page's CEF delegate, which
  offers them to Dew's keyboard handler and then runs Chrome's without forwarding DevTools' own key back to it
  (`dew_offering_own_key_` guard); its right-click menu borrows the inspected page's browser window widget for colors
  and element tracking, opens at the click in DevTools' view, and strips the items Dew removes from every page's menu.
  Export `dew_devtools_docked_keys_v1` (1), read as `DewEngineCore.devToolsDockedKeysAndMenu`. (2) Per-page "never dock"
  mark: export `dew_devtools_own_window_v1(browser_id, own_window)` in `browser_host_base.cc` marks or clears a page's
  `WebContents` so `DevToolsWindow::Create` leaves marked pages (Dew's sign-in pop-ups) out of docking and opens a
  window of their own without a Dock side row or changing the profile's dock side; read as
  `DewEngineCore.devToolsInOwnWindowSupported`. Seven files total (adding `chrome/browser/devtools/devtools_window.h`,
  `chrome/browser/devtools/devtools_window_views.cc`, and
  `chrome/browser/ui/cocoa/renderer_context_menu/render_view_context_menu_mac_cocoa.mm` to the original four). No CEF
  API change. Release engines have the update from `4C4C44DA` on.

- `0058-form-dirty-cap-and-click-fastpath.patch` (Speedometer 3.1 TodoMVC-jQuery and synthetic click fast-path;
  depends on `0051` and `0056`). Adds an adaptive cap on `0051`'s Blink `DewDirtyFormElements` / `DewDirtyForms` dirty
  set at 64 entries (scaling to `max(64, visited / 4)` over traversed DOM nodes after a non-candidate overflow scan so
  growing grids, feeds, and text-node logs stay amortized O(1)), and caches `kDewDirtyOverflow` in `AutofillAgent`'s
  per-frame bits + MRU so large synchronous DOM bursts return in one branch (`dew_blink_queue_current_form_change_v2`,
  keeping `v1` as a wrapper). Overflow and DCL drains short-circuit on direct field/form hints and resolve light-DOM
  `<label for>` hints (checking `IsLabelable()` and `referenceTarget` hosts) via a single-pass first-by-ID map without
  calling `getElementById`. Incremental drains, focus checks, and synthetic submit share a unified same-TreeScope +
  `referenceTarget` classifier (walking enclosing implicit `<label>` ancestors without a depth cutoff, memoizing
  non-label ancestors per drain, and verifying `HTMLLabelElement::Control()`), using the narrow-mode-gated
  `<label for>` index before latch and a per-document weak-keyed mutation-invalidated read-only scope label cache when
  latched or narrow mode is off, plus depth-independent duplicate-ID LCA order witnesses and removal-invalidated
  sibling anchors. Forms reuse clean `ListedElements()` caches, per-document weak-keyed live-verified positive
  witnesses, and a per-document negative form classification cache before running a short-circuiting scope pass on
  dirty external forms. Preserves dynamically mutated shadow-tree targets throughout the unlatched turn regardless of
  mutation order against light-DOM overflow, scheduling one coalesced candidate drain via
  `dew_blink_set_shadow_dirty_callback_v1` after parsing finishes without scanning untouched shadow roots. Uses keyed
  hash maps (`std::unordered_map`) for `AutofillAgent` frame state and token registration so frame teardown is O(1).
  Clears Blink dirty/index caches on latch (`dew_blink_mark_document_latched_v1`), `document.open()`, frame reset
  (`dew_blink_reset_document_form_dirty_v1`), and narrow-mode disable, advancing monotonic stream generations. Hoists
  `0056`'s `(event_->isTrusted() || IsA<HTMLAnchorElementBase>(node_))` check inline in `EventDispatcher::Dispatch`
  ahead of the cross-TU broken-link lookup on synthetic non-anchor clicks. Optional helper callback
  `dew_set_form_reset_callback_v1` clears deferred hidden-subframe wakes and synchronously rebinds installed field
  scripts at the end of `Document::open()`. Ten files (`event_dispatcher.cc`, `document.cc`, `element.cc`,
  `container_node.cc`, `shadow_root.cc`, `html_form_element.h`, `html_label_element.h`, `html_label_element.cc`,
  `chrome_client_impl.cc`, `autofill_agent.cc`). No CEF API change. Release engines have it from `4C4C44DA` on.

0060 joined the 158 release engine (2026-12-03): engine
`4C4C44F7-5555-3144-A1BC-7326849343CB` (`cef_binary_158.0.3+g8c29be2+chromium-158.0.8127.18_macosarm64_codecs_patched_official`),
the same CEF and Chromium as above, built `--official` with every patch here applied in name order. It changes no
feature default and touches neither os_crypt, the cookie store's code nor profile storage.

- `0060-extension-opened-tab-tag.patch` (which extension opened a tab, and whether the person's click asked for it).
  Chromium names neither: `OpenTabHelper::OpenTab` (`tabs.create`) sets
  `NavigateParams.user_gesture = false` for every tab, and nothing on the new WebContents says which extension asked.
  `OpenTabHelper::OpenTab` and `WindowsCreateFunction`'s navigation now tag the new WebContents with the extension's id
  and the extension function's `user_gesture()` (`extensions::DewSetExtensionOpener` / `DewGetExtensionOpener`,
  WebContents user data, in `open_tab_helper.{h,cc}`); export `dew_extension_opened_tab_v1(browser_id, out, out_size,
  &user_gesture)` in 0035's `dew_extension_installs.cc` reads it (UI thread). Dew's hold of an import's extension pages
  until the tour after Set Up is over (`ExtensionPagesAfterTour`) reads it as `BrowserHandle.extensionOpener`. Four
  files, no BUILD change, nothing stored. No CEF API change. Without the export the app tells an extension's click by
  the time (3 s after the person opens that extension in Dew) and an extension's pages by the import's install window.
  Release engines have it from `4C4C44F7` on.

0032's update and 0064 joined the 158 release engine (2026-12-03): engine
`4C4C447A-5555-3144-A19C-FC702B7DE0BD` (`cef_binary_158.0.3+g8c29be2+chromium-158.0.8127.18_macosarm64_codecs_patched_official`),
the same CEF and Chromium as above, built `--official` with every patch here applied in name order. Neither changes a
feature default, nor touches os_crypt, the cookie store's code, or profile storage.

- `0032-extension-prompts-in-embedder.patch` (updated from `4C4C4482`: Chrome makes no window for an install). With
  Dew's prompt handler registered, `ExtensionInstallUIDesktop::OnInstallSuccess` (`extension_install_ui_desktop.cc`)
  returns before it looks for a window: no window, New Tab page or "added" bubble after an install, since Dew shows its
  own result. `download_crx_util::CreateExtensionInstallPrompt` (`download_crx_util.cc`) makes the install prompt of a
  store download whose page went before it finished from the profile alone (`gfx::NativeWindow()`): before, with no
  window of the profile open, Chrome made a window with no tab and read its active tab's contents through null, and
  Dew quit (a workspace's only page, the store page, closed while its extension downloaded). New export
  `dew_extension_prompts_v2`, read as `DewEngineShowsNothingAfterInstalls()`; without it the app keeps dropping Chrome's
  post-install New Tab page (the app's post-install tab rule). Two files added to the original patch, no BUILD
  change, nothing stored. Release engines have it from `4C4C447A` on; a later update is below.
- `0064-dew-pages-are-normal-windows.patch` (extensions are told Dew's pages are normal windows). CEF
  makes every Views-hosted browser TYPE_POPUP, so Chrome's extension APIs called each Dew page a "popup" window.
  Behind `--dew-pages-are-normal-windows` (the engine passes it), `cef::BrowserDelegate::ReportsNormalWindowToExtensions()`
  is true for a Views-hosted TYPE_POPUP browser not marked `dew_window_type: popup` in its extra info, and
  `GetTabsWindowType` (`browser_extension_window_controller.cc`) reports it as `normal`; a popup's extra info now
  reaches its Browser's delegate (`ChromeBrowserHostImpl::AddNewContents`). Only what extensions are told changes: the
  Browser keeps its type. Five files, no BUILD change, nothing stored. No CEF API change (an internal delegate method).
  Without the patch the hosted popup's shim (`kPopupShim`) still stands a page's window in for a normal one inside
  hosted popups. Release engines have it from `4C4C447A` on.

0069 joined the 158 release engine (2026-12-04): engine
`4C4C44D1-5555-3144-A1F6-8EB919739F48` (`cef_binary_158.0.3+g8c29be2+chromium-158.0.8127.18_macosarm64_codecs_patched_official`),
the same CEF and Chromium as above, built `--official` with every patch here applied in name order. It changes no
feature default, and touches neither os_crypt, the cookie store's code nor profile storage.

- `0069-no-passkey-system-check-without-entitlement.patch` (Chromium doesn't ask macOS whether it's set up for
  passkeys while the system passkey sheet is off). On macOS 26.2 and later
  `IsICloudKeychainConfiguredForPasskeys()` (`chrome_authenticator_request_delegate_mac.mm`) asked
  `isDeviceConfiguredForPasskeys`, a synchronous XPC round trip to AuthenticationServices' agent on the main thread, at
  every WebAuthn request and at each profile's pref registration (most of a 0.30 s freeze in a report). Without
  Apple's browser passkey entitlement (`icloud_keychain::IsSupported()` false) there is no system passkey sheet, so it
  now answers false without asking: a create starts with this Mac's own authenticator rather than the sheet. With the
  entitlement it still asked, until its update (below) kept the answer and asked off the main thread. One file, no
  BUILD change, nothing stored (the answer only sets a registered pref's
  default, which Chromium never writes). Marker export `dew_system_passkey_check_gate_v1`; an engine without it
  simply still asks. Release engines have it from `4C4C44D1` on.

0067 joined the 158 release engine (2026-12-04): engine
`4C4C4469-5555-3144-A127-9ED743D7FD24` (`cef_binary_158.0.3+g8c29be2+chromium-158.0.8127.18_macosarm64_codecs_patched_official`),
the same CEF and Chromium as above, built `--official` with every patch here applied in name order. It changes no
feature default, and touches neither os_crypt, the cookie store's code nor profile storage: the engine stores nothing,
and the app keeps the keys.

- `0067-dew-passkey-authenticator.patch` (Dew's own passkey store, `docs/passkeys-dew-store.md`).
  `device/fido/mac/dew_passkeys.{h,mm}` (new, in `device/fido/BUILD.gn`'s Mac sources): Dew's authenticator, of
  the Mac's platform type (`kTouchID`), made by `FidoDiscoveryFactory::MaybeCreatePlatformDiscovery` in place of
  Chrome's profile one while the app's handler is registered; its `list`, `make` and `get` go to the app as JSON
  (`dew_passkeys_set_handler`, `_answer`). `chrome_web_authentication_delegate.cc`: the UVPAA override answers
  the app's. `chrome_webauthn_credentials_delegate.cc`: a conditional request's passkeys go to the app
  (`dew_passkeys_set_conditional_handler`, `_conditional_select`, `_conditional_other`), never to Chrome's dropdown.
  `dew_webauthn_dialog.{h,cc}` (0029's): those exports, the `chromeProfileCreatePasskey` step and its action 11, a
  passkey row's `source` and `userId`, a create's `user`. `chrome_authenticator_request_delegate.cc` (0029's):
  `ConfigureDiscoveries` names the asking page (browser id, main frame) for the next discovery, so each call carries
  it, and with the store on a create isn't steered to iCloud Keychain on a Mac that isn't set up for its passkeys
  (0067's update, below: set up, Chromium's choice stands). `public_key_credential.cc` and
  `authentication_credentials_container.cc` (0049's gate): `DEW_ENGINE_PASSKEY_STORE` lets passkey autofill through
  and keeps a conditional create refused (`conditionalCreate` false), as Dew makes no passkey without its card.
  Marker `dew_passkeys_v1`. Applies after 0029 and 0049. Without the exports the app keeps no passkeys and nothing
  changes. With them the app registers its store before `CefInitialize` (`DewPasskeys.mm`, unless
  `DEW_ENGINE_NO_PASSKEY_STORE` is set), so users get Dew's own passkeys with the first update on this engine. Release
  engines have it from `4C4C4469` on.

A rebuild with no code change (2026-12-04): engine
`4C4C44A3-5555-3144-A1A3-E9469B413D1B` (`cef_binary_158.0.3+g8c29be2+chromium-158.0.8127.18_macosarm64_codecs_patched_official`),
the same CEF and Chromium as above, with every patch here applied in name order. It compiles to the same code as
`4C4C4469` (its framework differs only in its UUID and signature,
and every library is the same). It changes no feature default, and touches neither os_crypt, the cookie store's code nor
profile storage.

0073, 0075 and 0076 joined the 158 release engine (2026-12-05): engine
`4C4C448B-5555-3144-A16F-1B90FAEAEA0D` (`cef_binary_158.0.3+g8c29be2+chromium-158.0.8127.18_macosarm64_codecs_patched_official`),
the same CEF and Chromium as above, built `--official` with every patch here applied in name order. None changes a
feature default or touches os_crypt or the cookie store's code. Profile storage: 0073 lets a site's stored AUTOPLAY
content setting hold ASK (Dew's "Silent only") beside ALLOW and BLOCK; an engine without it reads no AUTOPLAY
setting at all, so a stored ASK does nothing there. 0075 and 0076 store nothing.

- `0073-autoplay-site-policy.patch` (a site's Auto-Play setting works). Chromium reads no
  AUTOPLAY content setting on its own, so Dew's per-site Never and Silent only did nothing.
  `sound_content_setting_observer.cc` `ReadyToCommitNavigation`: the top-level http(s) site's AUTOPLAY (exception or
  default) goes to every frame as a page autoplay flag (`AddAutoplayFlags`; `render_frame_impl.cc` lets an opaque
  origin, a sandboxed frame's, take flags sent for its precursor): BLOCK → `kAutoplayFlagDewBlock`, ASK →
  `kAutoplayFlagDewMutedOnly` (`autoplay.mojom`). `autoplay_policy.cc`: either flag gives the page Chrome's own
  document-user-activation-required policy (muted video autoplays, sound waits for a click or key in the page), without
  Chrome's user-exception and media-engagement bypasses; DewBlock also turns muted autoplay off.
  `content_settings_registry.cc`: AUTOPLAY keeps ASK, Dew's value for "Silent only". Marker
  `dew_autoplay_site_policy_v1`. Without it the app writes BLOCK for Silent only (nothing autoplay-related changes). Release engines have it from `4C4C448B` on.
- `0075-extension-debugger-in-embedder.patch` (extensions controlling pages).
  `cef/libcef/browser/chrome/extensions/dew_extension_debugger.{h,cc}` (new, in `cef/BUILD.gn`): every extension's
  `chrome.debugger` session is told to the app as it attaches (id, extension id and name, the page's CefBrowser id, the
  target's type; `dew_extension_debugger_set_handler`) and as it goes, whatever the silent switch or the extension's
  install location; the app may refuse one as it attaches (an extension the person stopped: the attach fails as for a
  target it can't attach to). `dew_extension_debugger_detach` ends a session as Chrome's infobar Cancel does
  (`WarningUiDestroyed`: the extension hears `onDetach` "canceled_by_user"). `debugger_api.cc`: the reports from
  `ExtensionDevToolsClientHost::Attach()` and its destructor, and its static detacher. Marker
  `dew_extension_debugger_v1`. Without the exports nothing is reported and no marker shows. Release engines have it from `4C4C448B` on.
  The app must not end a session from inside its answer to the attach (`dew_extension_debugger_detach` then would free
  the session in the middle of `Attach()`): it refuses it instead, and the bridge refuses a detach asked meanwhile.
- `0076-site-user-agent-pages-and-workers.patch` (the engine applies a site's "User agent" setting to its pages and
  workers). New `content/browser/dew_worker_user_agent.{h,cc}`: a per-site table, one for profiles
  on disk and one off the record, set by `dew_worker_user_agents_v1(off_the_record, json)` (hosts without "www.", a
  default for every other site; CDP's `UserAgentMetadata` per entry, none = blank client hints as for a custom user
  agent).
  - **Workers.** Chromium starts service and shared workers with the embedder's own user agent
    (`service_worker_version.cc` `StartWorkerInternal`, `shared_worker_host.cc` `Start`), and a page's DevTools session
    doesn't reach them. A service worker (by its scope) and a shared worker (by its script) start with their site's
    user agent and metadata, and their script's request carries the user agent
    (`service_worker_loader_helpers.cc` `CreateRequestForServiceWorkerScript`, `worker_script_fetcher.cc`
    `AddAdditionalRequestHeaders`). A worker that runs keeps what it started with.
  - **Pages.** Once the app turns it on (`dew_site_user_agent_navigations_v1`), `web_contents_impl.cc`
    `DidStartNavigation` runs `DewApplySiteUserAgent` for a primary main-frame navigation: it looks the site up in the
    same table and makes it the page's per-page override (`WebContents::SetUserAgentOverride`, with
    `override_in_new_tabs`) and the navigation's `SetIsOverridingUserAgent`. Client hints follow the override's
    metadata (`client_hints.cc`), and an entry with no brands sends none. `render_frame_impl.cc`
    `ShouldUseUserAgentOverride`: a frame whose page is in another process uses its own document's flag (Chromium
    returned false there), so a cross-site frame takes its page's choice. A navigation that doesn't commit gives the
    page its site's override back (`DidFinishNavigation`); a page activation (back/forward cache, prerender) keeps its
    flag and gets its site's override string.
  - **Prerenders.** A prerender's navigation takes its site's choice the same way when it can (`DidStartNavigation`,
    `DewApplyPrerenderUserAgent`): a site with no entry loads as the embedder, one whose entry is the page's current
    override loads with it. Any other prerender (a site with another choice than the page prerendering it) is
    cancelled by `prerender_navigation_throttle.cc` (`DewPrerenderFitsSiteUserAgent`, at its start and each redirect),
    so a page shown from a prerender always carries its site's user agent; opening it loads it normally. The
    prerender cancel branch has no end-to-end row yet (it needs an https same-site fixture Dew trusts in E2E). Dew doesn't run speculation-rules prerenders yet: only their prefetch is made (with the
    site's user agent, below), the page itself never loads, and opening it loads it again. So the prerender flag branch
    (`DewApplyPrerenderUserAgent`) has no end-to-end check yet; the follow-up that makes Dew run and activate prerenders
    restores the activation assertion, checks the prerendered page's own requests and adds the cancel-branch row.
  - **Prefetches.** A request made ahead of a navigation (a plain speculation-rules prefetch, and the prefetch Chromium
    starts a prerender with) takes the request URL's site entry as well (`prefetch_resource_request_utils.cc`,
    `DewApplySiteUserAgentToPrefetch`): its User-Agent, and the UA client hints already chosen for the request take the
    entry's values, none for Safari's shape. No entry: the embedder's. Chromium carries the first request's User-Agent
    across redirects, so a hop to a site with another entry than the previous hop's drops the prefetch, as an
    ineligible redirect (`prefetch_service.cc` `OnPrefetchRedirect`, `DewPrefetchRedirectKeepsUserAgent`); the
    navigation then loads normally with its site's. Chromium's own handling (`kPreloadingRespectUserAgentOverride`,
    off by default) sends the embedder's user agent. Not covered: a prefetch made before a site settings change can
    still serve a navigation after it, with the old choice (Chromium doesn't compare a prefetch's user agent with the
    navigation that uses it).
  - **Safari.** Where a frame's or worker's user agent comes without client hints (no brands: Dew's Safari choice),
    Blink removes `navigator.userAgentData` and `NavigatorUAData` as its context is set up, before any script
    (`NavigatorUA::DewHideWithoutBrands`, from `local_window_proxy.cc` and `worker_or_worklet_script_controller.cc`): in
    the page, every frame (other sites' and blank ones included) and dedicated, shared and service workers, as real
    Safari has neither. The app then installs no Safari page script (`SafariUserAgentData.needed`'s `engineHides`).
    A DevTools user agent override without metadata hides it too.
  - **The app.** `TabRuntime.syncWorkerUserAgents` and `DewWorkerUserAgents.mm` send the tables before the first page
    and on every site settings change. With the page switch on (`CEFBrowserEngine.decidesSiteUserAgents`) the app sets
    no DevTools override and holds only redirect hops; `DEW_SITE_USER_AGENT_CDP=1` leaves the switch off and keeps the
    DevTools path, for comparisons. Without the exports nothing changes. Release engines have it from `4C4C448B` on.

0049's and 0053's updates joined the 158 release engine (2026-12-06): engine
`4C4C4418-5555-3144-A1DE-A3278867F0B0` (`cef_binary_158.0.3+g8c29be2+chromium-158.0.8127.18_macosarm64_codecs_patched_official`),
the same CEF and Chromium as above, built `--official` with every patch here applied in name order. Neither changes
code (one is a comment, the other a hunk header), a feature default, os_crypt, the cookie store's code or profile
storage.

- `0049-native-blink-passkey-gate.patch` (updated from `4C4C448B`: comment only). Its note on
  `dew_native_passkey_gate_v1` is reworded.
- `0053-screen-share-picker-in-embedder.patch` (updated from `4C4C448B`: one hunk header only). The context line
  names the function before the hunk by its name now (`dew_media_allowed_once_v1`, patch 0033's); `git apply` ignores
  that text.

The ones that waited in `pending/` and joined the 158 release engine together (2026-12-07): engine
`4C4C44BD-5555-3144-A1A1-7357F8CE2009` (`cef_binary_158.0.3+g8c29be2+chromium-158.0.8127.18_macosarm64_codecs_patched_official`),
the same CEF and Chromium as above, built `--official` with every patch here applied in name order. None changes a
feature default or touches os_crypt, the cookie store's code or profile storage, and none has an export.

- `0079-extension-update-checks-without-usage-data.patch` (extension update checks carry no usage data). With
  `--dew-strip-extension-update-data`, which `DewEngineCore.mm` passes, a Web Store extension's update check
  (`update.googleapis.com/service/update2/json`, `@updater: chromiumcrx`) keeps what the server answers from (ids,
  versions, `prodversion`, `acceptformat`, `protocol`, `@os`/`arch`/`os.platform`/`os.arch`, `updatecheck`, and `lang`,
  `cohort`, `installsource`, `ap`, `cached_items`, `dedup`, `ismachine`, `updaterversion`, `os.deviceformfactor` and the
  random `requestid` / `sessionid`) and loses the roll-call and active-day `ping`, `installdate`, `iid`, `installedby`,
  `enabled` / `disabled`, `hw`, `domainjoined` and `os.version`; extensions send no event pings (install, update,
  uninstall, download metrics); the older manifest check (`update2/crx`, extensions not installed yet) sends no `ping=`
  and no `installedby=`. Three Chromium files (`chrome_update_client_config.cc`, `extension_downloader.cc`,
  `manifest_fetch_data.cc`), no other patch touches them; the component updater (its own configurator) is unchanged. No
  export: a framework without the patch ignores the switch and sends Chrome's checks, so nothing on the app side needs a
  fallback. Still to see: a real extension update end to end on an engine with 0079 (the dev engine's checks got
  `noupdate`; the update offer was seen on a stripped body sent by hand): the first official engine with it should see
  one succeed.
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

Dew's side (on main since 2026-12-07, before this engine): a PDF renderer always runs at the display's full rate (the helper's
`DewMainFrameRate.h`), since its PDF moves only on main frames.

0016's, 0019's, 0029's, 0035's and 0059's updates joined the 158 release engine (2026-12-08): engine
`4C4C4473-5555-3144-A197-59120EEDA03C` (`cef_binary_158.0.3+g8c29be2+chromium-158.0.8127.18_macosarm64_codecs_patched_official`),
the same CEF and Chromium as above, built `--official` with every patch here applied in name order. Each update changes
comments only, so the engine compiles to the same code; none changes a feature default or touches os_crypt, the cookie
store's code or profile storage, and no export changes.

- `0016-extension-priority-lease.patch` and `0035-extension-installs-in-embedder.patch` (updated from `4C4C44BD`:
  comments only). Dew's own new files start with no copyright line, so each new-file hunk is a line shorter.
- `0019-chrome-windows-without-top-ui.patch` (updated from `4C4C44BD`: comment only). Its new file's license line
  drops the copyright and is rewrapped.
- `0029-webauthn-dialog-in-embedder.patch` and `0059-fedcm-bubble-in-narrow-pages.patch` (updated from `4C4C44BD`:
  comments only). Their new files drop the copyright and keep CEF's notice, rewrapped.

CEF 158.0.7 (Chromium 158.0.8127.108, security refit; see `REFIT.md`) with 0058's update and 0083–0086 joined the 158
release engine together (2026-12-09): engine `4C4C4421-5555-3144-A109-2F636EABD356`
(`cef_binary_158.0.7+g8900448+chromium-158.0.8127.108_macosarm64_codecs_patched_official`), built `--official` with all
73 patches applied in name order. None changes os_crypt, the cookie store's code or profile storage.

- `0039-slim-hidden-chrome-windows.patch` and `0056-zero-js-subframe-bootstrap.patch` (refitted for Chromium `.108`).
  0039 refreshes include context in `omnibox_controller.cc`; 0056 follows upstream's `MediaKeys::createSession`
  `ExecutionContext` signature.
- `0058-form-dirty-cap-and-click-fastpath.patch` (updated from `4C4C4473`). Checks `params.name == html_names::kIdAttr`
  before `IsInShadowTree()` on the shadow-id attribute hot path and outlines overflow shadow-target recording into a
  helper so large form/DOM mutations avoid redundant work.
- `0083-bound-subframe-renderer-thread-cache.patch` (bounded PartitionAlloc thread cache for subframe-only renderers,
  `docs/low-ram-engine.md`). Under Chromium's `LowerPAMemoryLimitForNonMainRenderers` feature, renderers start with the
  default thread-cache size and switch dynamically when main frames come or go (`OnMainFramePresenceChanged`). Export
  `dew_subframe_pa_cache_v1`; Dew enables the low-RAM switches automatically on Macs with up to 8 GiB of RAM when the
  export is present.
- `0084-media-query-flip-diff-invalidation.patch` (narrow media-query invalidation). When a media query flips, Blink
  diffs the changed rulesets and invalidates only elements that flipped rules can match instead of restyling the whole
  document, falling back to full invalidation when a flipped block contains non-style rules (such as nested `@layer`,
  `@scope`, `@container`, `@keyframes` or `@font-face`). Export `dew_mq_flip_diff_v1`.
- `0085-value-aware-attribute-invalidation.patch` (value-aware attribute invalidation). Tracks exact and value-scoped
  attribute invalidation sets so an attribute change restyles only selectors whose match state the old or new value can
  flip. Export `dew_value_attr_inval_v1`.
- `0086-native-extension-manager.patch` (native extension manager without a hidden `chrome://extensions` page,
  `docs/native-extension-manager.md`). Exposes profile-keyed C exports (`dew_native_extension_manager_v2`,
  `dew_extension_manager_{list,watch,unwatch,operate,cancel}_v2`) in `cef/libcef/browser/chrome/extensions/` so Dew lists,
  watches, enables/disables, grants permissions and uninstalls extensions natively without keeping a
  hidden WebUI renderer open. App falls back cleanly to the WebUI path when the exports are absent.

0087 and 0094 joined the 158 release engine (2026-12-12): engine `4C4C444A-5555-3144-A1A4-C4CA4778CE1D`
(`cef_binary_158.0.7+g8900448+chromium-158.0.8127.108_macosarm64_codecs_patched_official`), the same CEF and Chromium
as `4C4C4421`, built `--official` with all 75 patches applied in name order: `4C4C4421`'s 73, unchanged, and these two.
Neither changes a feature default or touches os_crypt, the cookie store's code or profile storage.

- `0087-ask-before-unload.patch` (a page asked before Dew leaves it). Dew closes pages without running their
  beforeunload (`CloseBrowser(force_close=true)`), and `TryCloseBrowser` closes the page once its beforeunload lets it,
  so neither can ask first and then act on every page or none. Two exports, no CEF API change:
  `dew_page_has_before_unload_v1(browser_id)` (1 when a frame has a beforeunload handler, upstream
  `WebContents::NeedToFireBeforeUnload`) and `dew_page_ask_before_unload_v1(browser_id, context, done)`, which runs the
  handlers as a close does (`DispatchBeforeUnload(false)`) but hands the answer to `done` in
  `WebContentsImpl::BeforeUnloadFiredFromRenderManager` instead of closing (no unload handlers, no close; a run the page
  drops answers leave). A page that asks the person still comes to `OnBeforeUnloadDialog`. A close that starts while the
  ask waits joins its run, and then hears the answer too; a run dropped without an answer
  (`RenderFrameHostImpl::ResetWaitingState`) ends the ask. Three `.cc` files (`web_contents_impl.cc`,
  `render_frame_host_impl.cc` and `browser_host_base.cc`, after 0057's exports), no header. Without it the app asks only
  for a page's own reload or navigation. Release engines have it from `4C4C444A` on.
- `0094-pip-close-asks-embedder.patch` (the floating video window's own minimize and close ask the app before the window
  closes). `PictureInPictureWindowManager::ExitPictureInPictureViaWindowUi` asks a hook first for `kCloseWindowOnly` and
  `kCloseWindowAndPauseVideo` (back to tab isn't asked): the video float's minimize and ✕, and a document
  Picture-in-Picture window's close button. A hook that takes the close calls proceed later. The app gives the front
  back to the app the person was in first, so no browser window comes forward as the float goes. Two exports:
  `dew_set_pip_window_ui_exit_hook_v1(hook)` and `dew_pip_window_ui_exit_proceed_v1(pause_video)`. One `.cc` file, no
  header. Without it the float closes at once, as before. Release engines have it from `4C4C444A` on.

0067's update joined the 158 release engine (2026-12-12): engine `4C4C445D-5555-3144-A188-68E9A82BB475`
(`cef_binary_158.0.7+g8900448+chromium-158.0.8127.108_macosarm64_codecs_patched_official`), the same CEF and Chromium
as `4C4C444A`, built `--official` with all 75 patches applied in name order: `4C4C444A`'s 74 unchanged, and 0067's
update in place of its old version. It changes no feature default and touches neither os_crypt, the cookie store's
code nor profile storage.

- `0067-dew-passkey-authenticator.patch` (updated: which way a new passkey starts). With the store on, the old 0067
  turned off Chromium's iCloud Keychain default for every create (`set_should_create_in_icloud_keychain(false)` in
  `ChromeAuthenticatorRequestDelegate::ConfigureICloudKeychain`), so a new passkey started on Dew's save card. The
  update turns it off only when the Mac isn't set up for iCloud Keychain passkeys (`!is_icloud_keychain_configured`:
  Apple's device check on macOS 26.2 and later; before 26.2, signed in to iCloud, as in Chrome). Set up, Chromium's
  choice stands, as in Chrome: a create opens macOS's passkey sheet first, and its Cancel brings back Dew's list of
  ways, Dew's store first. One condition and its comment in that hunk; no export changes, since the app doesn't depend
  on which way a create starts. Without Apple's browser passkey capability, 0069 answers "not set up", so such builds
  start on Dew's card either way. Release engines have the update from `4C4C445D` on.

0069's update joined the 158 release engine (2026-12-13): engine `4C4C449E-5555-3144-A1CB-B468966E0146`
(`cef_binary_158.0.7+g8900448+chromium-158.0.8127.108_macosarm64_codecs_patched_official`), the same CEF and Chromium
as `4C4C445D`, built `--official` with all 75 patches applied in name order: `4C4C445D`'s other 74 unchanged, and
0069's update in place of its old version. It changes no feature default and touches neither os_crypt, the cookie
store's code nor profile storage.

- `0069-no-passkey-system-check-without-entitlement.patch` (updated: macOS's set-up answer is kept and asked for off
  the main thread). With Apple's browser passkey capability, Chromium asked `isDeviceConfiguredForPasskeys` (macOS 26.2
  and later), a synchronous XPC round trip to AuthenticationServices' agent, on the main thread: at each profile's pref
  registration (the first during startup), at every WebAuthn request, and in
  `isUserVerifyingPlatformAuthenticatorAvailable()` while Dew's store is off. On a Mac set up for iCloud Keychain
  passkeys that costs 3–5 ms back to back and 15–140 ms after an idle gap; a signed build on a Mac without an iCloud
  account paid 76.7 ms at its first launch. The update keeps the answer in `NativeSystemInterface`
  (`device/fido/mac/icloud_keychain_sys.mm`), one ask at a time under a lock and at most one posted. A profile's pref
  registration never waits (`IsICloudKeychainConfiguredForPasskeysWithoutWaiting`, one changed call in
  `RegisterProfilePrefs`): the first one posts the ask as a BEST_EFFORT thread-pool task, which runs once Chromium
  calls startup complete. A request before the first answer waits for that ask, or asks itself if it hasn't started,
  so it never gets a wrong answer; a use of an answer older than 5 s asks again in the background. Measured with a
  signed build: launch spends 0.2–0.4 ms on the main thread (from 2–77 ms), and a request after the first answer about
  0.01 ms. Without the capability nothing changes. New marker export `dew_system_passkey_check_cache_v1`; the app
  doesn't depend on it. Five files, no BUILD change, nothing stored. Release engines have the update from `4C4C449E`
  on.

0089 joined the 158 release engine (2026-12-14): engine `4C4C4418-5555-3144-A119-9637745EF79E`
(`cef_binary_158.0.7+g8900448+chromium-158.0.8127.108_macosarm64_codecs_patched_official`), and for Intel
`4C4C44D3-5555-3144-A16D-154A316A92E7` (`…_macosx64_codecs_patched_official`), the same CEF and Chromium as `4C4C449E`
and `4C4C446A`, built `--official` with all 76 patches applied in name order: `4C4C449E`'s 75 unchanged, and 0089. The
two engines' source records differ from `4C4C449E`'s and `4C4C446A`'s only in 0089's four files. It changes no feature
default and touches neither os_crypt, the cookie store's code nor profile storage.

- `0089-dew-pages-keep-their-tab.patch` (a Dew page's tab stays in its window). Chrome checked only that a tab's
  window has a Browser, so an extension's `tabs.move` into a normal window it made took a Dew page's tab out of Dew's
  window, and `windows.create({tabId})` gave it a window of its own, leaving Dew's view without its page. The patch
  refuses a move out of, or into, an embedder's page (a Views-hosted CEF browser, `tabs_util::IsEmbedderHostedWindow`)
  with Chrome's own error, "Tabs can only be moved to and from normal windows." (what Chrome says to a move into a
  popup's window), in `tabs.move`, `windows.create`, `tabs.group` with a window and `tabGroups.move`. `tabs.group`
  checks every tab before it moves any, so a refused group moves nothing. Moves between Chrome-made windows are
  unchanged. On its own, not part of 0064 (which only changes the window type extensions are told). Four files, no
  BUILD change, nothing stored, no export: an engine without it still lets those moves through. Release engines have
  it from `4C4C4418` on.

0098, 0100, 0102 and 0103 joined the 158 release engine (2026-12-18): engine `4C4C4481-5555-3144-A112-AB6E59A90602`
(`cef_binary_158.0.7+g8900448+chromium-158.0.8127.108_macosarm64_codecs_patched_official`), and for Intel
`4C4C44D6-5555-3144-A1DE-F924E32492D9` (`…_macosx64_codecs_patched_official`), the same CEF and Chromium as `4C4C4418`
and `4C4C44D3`, built `--official` with all 80 patches applied in name order: `4C4C4418`'s 76 unchanged, and these
four. Against `4C4C4418` and `4C4C44D3` they have the same repository HEADs under chromium/src, toolchain, GN args and
PGO profile, and no changed compiled file under `r1-storage-paths.txt`. The four files they add (0098's and 0102's
`dew_…` files) are outside it, and their `BUILD.gn` lines are plain entries for those files. They change no feature
default and touch neither os_crypt, the cookie store's code nor profile storage. 0103 reads `kHttpsFirstDialogUi` as
before, behind its hook.

- `0098-pip-window-is-a-panel.patch` (the floating video window is a panel). The floating video window is a
  non-activating panel (`DewNativeWidgetMacNSPanel`, a second compile of `NativeWidgetMacNSWindow`'s implementation on
  `NSPanel`; `DewNativeWidgetMacFramelessNSPanel`; window class `kDewFramelessPanel`), as the system's own floating
  video is: a click, a drag or a key on it leaves the app in front where it is. Casts to `NativeWidgetMacNSWindow` go
  through `remote_cocoa::DewAsNativeWidgetMacNSWindow()`, which takes either. Its two new files are `dew_…`
  (`dew_native_widget_mac_nspanel.mm` and `dew_native_widget_mac_nswindow_interface.inc`, which both classes'
  `@interface` include), and so are its macros (`DEW_NWM_CLASS`). No export: the app finds the panel class by name and
  falls back to the window it has always had; Chromium's windows by name are `NativeWidgetMac…` or
  `DewNativeWidgetMac…`. Nothing stored. Release engines have it from `4C4C4481` on.
- `0100-pip-controls-stay-under-pointer.patch` (the floating video window's controls stay up under the pointer when
  the title's first 5 seconds end). Upstream hides them then (`OnInitialTitleTimerFired`) until a press on that window
  has counted as interaction, so on a page's first float a pointer resting on back to tab, close or minimize across
  that moment pressed the window's caption and dragged the float instead. One line in `video_overlay_window_views.cc`,
  no export: an engine without it keeps the old behaviour. Release engines have it from `4C4C4481` on.
- `0102-extension-processes-for-embedder.patch` (Task Manager names every extension process, and loads a stopped copy
  again, from the engine itself, with no chrome://extensions page in any profile). `dew_extension_processes_v1(context,
  done)` walks the live renderers (`RenderProcessHost::AllHostsIterator()`) and asks the extension `ProcessMap` of each
  one's own BrowserContext which extension it runs (`GetExtensionIdForProcess`), as Chrome's own task manager does: one
  JSON item a process with its id (`--renderer-client-id`), pid, profile folder (the original profile's for an
  off-the-record process), off-the-record flag, extension id, name and whether it's a component extension (built into
  the engine, which `developerPrivate.getExtensionsInfo` never lists). Hosted apps are left out.
  `dew_extension_reload_stopped_v1(profile_path, id)` reloads an extension the profile's `ExtensionRegistry` has
  terminated, with `ExtensionRegistrar::ReloadExtensionWithQuietFailure` (developerPrivate's `reload` with
  `failQuietly`). Two new files under `cef/libcef/browser/chrome/extensions/` and their `cef/BUILD.gn` lines, after
  0086's; no Chromium file is edited. On an engine without it, Task Manager lists extension processes unnamed and
  can't load a stopped one again. Release engines have it from `4C4C4481` on.
- `0103-https-first-asks-embedder.patch` (HTTPS-First asks the embedder instead of showing Chrome's own "Continue to
  site / Go back" dialog, which is a window of Chrome's for the page, never the embedder's). Where the navigation
  throttle turns an http address away (the https try failed, or Back to an address that did), it calls the hook set
  with `dew_set_https_first_hook_v1` (browser id, http URL, fallback reason) before its `ERR_BLOCKED_BY_CLIENT`, and
  the tab helper shows no dialog while a hook is set. `dew_https_first_proceed_v1` is the dialog's Continue (the host
  on the page's allowlist, its flags cleared, a reload); `dew_https_first_allow_v1` and `dew_https_first_allowed_v1`
  read and write the same per-profile list by profile path, for the embedder's other pages. That list is Chrome's own
  (`StatefulSSLHostStateDelegate::AllowHttpForHost`, unchanged), which Chrome's Continue writes too: 15 days, an
  off-the-record profile's until it goes. Without the exports the app turns `HttpsFirstDialogUi` off, so the block is
  its plain error card. Release engines have it from `4C4C4481` on.

Each patch is a unified diff relative to `chromium/src` (CEF's own files under `cef/`), applied with `git apply -p1`.

0077, 0101 and 0104 joined the 158 release engine (2026-12-20): engine `4C4C4496-5555-3144-A11B-15F60F42E836`
(`cef_binary_158.0.7+g8900448+chromium-158.0.8127.108_macosarm64_codecs_patched_official`), and for Intel
`4C4C446F-5555-3144-A136-9FC4877012F4` (`…_macosx64_codecs_patched_official`), the same CEF and Chromium as `4C4C4481`
and `4C4C44D6`, built `--official` with all 83 patches applied in name order: `4C4C4481`'s 80 unchanged, and these
three. No file they touch is under `r1-storage-paths.txt`. They change no feature default and touch neither os_crypt,
the cookie store's code nor profile storage: 0077's chrome.storage export goes through `StorageFrontend`'s existing
calls, and for data 0101 only takes access away.

- `0077-extension-bridge-for-other-engines.patch` (one extension, Chromium's, for pages in another engine). Ports
  opened as a stand-in tab's content script or frame, stand-ins free of content scripts, and their scripting calls,
  captures and tab calls (`tabs.update`, `reload`, `goBack`, `goForward`, `duplicate`) go to the embedder, and so
  does chrome.storage. A stand-in's document is a placeholder the engine serves at the page's address, and a stand-in
  is never discarded and adds nothing to history. `dew_extension_bridge_frame_v1` names the page's subframes, as an
  extension's content scripts there see them: that extension's webNavigation lists them (`getAllFrames`, `getFrame`)
  and gets their documents' events. `dew_extension_bridge_tab_id_v1` is a stand-in's tab id as extensions see it.
  `dew_extension_storage_v1` reads and writes an extension's chrome.storage through `StorageFrontend`, after the checks
  Chrome's storage API makes (`managed` read-only). `dew_extension_state_v1` is what an
  extension set up at run time (its enabled rulesets, static rules turned off, dynamic and session rules, registered
  content scripts), and an `extensionStateChanged` event says when that changes. A stand-in is closed still marked:
  its going ends its channels, scripts, captures and tab calls. Exports `dew_extension_bridge_*_v1`,
  `dew_extension_storage_v1` and `dew_extension_state_v1`; engine self-test `extbridge`. Without its exports
  (`DewExtensionBridge.available`) WebKit pages run no extensions. Release engines have it from `4C4C4496` on.
- `0101-stand-ins-share-a-process.patch` (0077's stand-ins of every site go in one renderer process kept for stand-ins,
  `EmbedderIsolationInfo::CreateForDewStandIn`, a mark on the process lock and site info, instead of a process per
  site). Sharing it, a stand-in commits nothing but Dew's placeholder and follows no redirect, and its frames bind only
  an allowlist of interfaces; what would reach outside it (downloads, dialogs, fullscreen, new windows and URLs opened
  elsewhere, protocol handlers, menus and drags, history, focus and its window) is refused, by name in the log (once
  per process and name). Data: the process hosts its placeholders' origins but reads data for none
  (`CanAccessDataForCommittedOrigin` fails with `dew_stand_in_restrictions`, as a PDF process's does), and its frames
  get no cookie manager, IndexedDB, Cache Storage, storage buckets, file system manager, service worker container or
  workers. Network: every network loader factory its frames get (their own, their isolated worlds', keepalive and
  prefetch) refuses each request with `ERR_ACCESS_DENIED`, by scheme in the log (once per process). The `filesystem:`
  and `chrome-extension:` factories stay: the data refusal above covers `filesystem:`, and `chrome-extension:` serves
  only web-accessible resources. Only the C++ process policy is patched: Chromium's Rust one (off by default, and Dew
  turns it on nowhere) has none of it, and its lock transition already refuses the re-lock below. A stand-in's first
  site re-locks an unused any-site process with the stand-in's isolation info; upstream plans to remove the C++ path's
  leave to lock an any-site process twice (crbug.com/568893320), and 0101 then needs another way to mark that process.
  It needs 0077. One export, in 0077's bridge file: `dew_stand_in_process_v1(browser_id)` gives the stand-in page's
  renderer pid (0 while it starts, -1 for a page that isn't a stand-in). On an engine without it each stand-in takes
  the process its site would. Release engines have it from `4C4C4496` on.
- `0104-security-warnings-ask-embedder.patch` (Chrome's full-page security warnings for a form sent from a secure page
  to an insecure address and for a lookalike site ask the embedder, and Chrome's safety tip bubble never shows). Where
  the insecure-form and lookalike throttles turn a page away with their warning, they call the hook set with
  `dew_set_security_warning_hook_v1` (browser id, the warning: 1 insecure form, 2 lookalike, the URL, the warned URL,
  and for a lookalike the site it looks like when there is one) and commit an empty page instead of Chrome's, so no
  Chrome title reaches the tab. The warning page itself is still made and kept by the tab helper, so
  `dew_security_warning_command_v1(browser id, url, command)` answers it with Chrome's own commands (1 proceed, 0 don't
  proceed) while it is the page's: Send anyway resubmits the form this once; Continue to site lets the lookalike
  through until the browser quits (the profile's own in-memory allowlist, its own for an off-the-record profile);
  don't proceed opens the suggested site in its place. While the hook is set the safety tip observer finishes its
  check without the bubble. Without the exports each warning is the app's plain error card over Chrome's page.
  Release engines have it from `4C4C4496` on.

0032's update, 0105, 0106 and 0110 joined the 158 release engine (2026-12-22): engine
`4C4C44F2-5555-3144-A19E-0AF9FB583804`
(`cef_binary_158.0.7+g8900448+chromium-158.0.8127.108_macosarm64_codecs_patched_official`), and for Intel
`4C4C44E8-5555-3144-A1E2-9F3F851551C7` (`…_macosx64_codecs_patched_official`), the same CEF and Chromium as `4C4C4496`
and `4C4C446F`, built `--official` with all 86 patches applied in name order: 82 of `4C4C4496`'s 83 unchanged, 0032's
update in place of its old version, and the three new ones. They change no feature default on a Mac and touch neither
os_crypt, the cookie store's code nor saved passwords. One file is under `r1-storage-paths.txt`:
`storage/browser/blob/mojo_blob_reader.cc` (0110), which only reads blobs out to a page.

- `0032-extension-prompts-in-embedder.patch` (updated from `4C4C447A`: the ask to reload a page). After a click on an
  extension whose site access is withheld (On click, or only some sites), when what the extension waits to run there
  needs a reload (a webRequest listener, a content script at `document_start`), Chrome's ask goes to the app as a prompt
  of kind "reload" with the page's browser id and the extensions' names. `ReloadPageDialogController::TriggerShow` asks
  instead of showing its dialog; a yes reloads the page as the dialog's Reload; the controller withdraws its prompt when
  it goes (each click makes a new one, and its page closing ends it). One file and its header added to the patch. New
  export `dew_extension_prompts_v3`; without it the dialog has no toolbar to show from and never shows, so the app shows
  nothing for such a click. Release engines have the update from `4C4C44F2` on.
- `0105-safety-tip-asks-embedder.patch` (on top of 0104: Chrome's safety tip, the bubble it shows for a site that looks a
  little like another, asks the embedder). Where `SafetyTipWebContentsObserver` would show the bubble, it calls the hook
  set with `dew_set_safety_tip_hook_v1` (browser id, the page's committed URL, the site Chrome suggests) and shows none;
  like the bubble, it comes again each time the page becomes visible until the tip is dismissed. A check that answers
  after the page moved on to another site calls nothing. `dew_safety_tip_command_v1(browser id, url, command)` runs the
  bubble's own actions while the page still has that tip: 0 opens the suggested site in the page's place, 1 dismisses it
  (the site is let through until the browser quits, the same per-profile list as the lookalike warning's Continue to
  site). One file in Chromium and its header, plus CEF's exports. Without the exports the app shows nothing for such a
  site, and 0104 keeps the bubble off. Release engines have it from `4C4C44F2` on.
- `0106-pasteboard-observation-after-shutdown.patch` (a backport of Chromium r1729925, crbug.com/578117959: no crash at
  quit when the pasteboard changes after `CefShutdown`). One file, `base/mac/pasteboard_changed_observation.mm`.
  Chromium's clipboard monitor replaces `-[_CFPasteboardCache setChangeCount:]` for good, and the replacement looked up
  the main thread's task runner each time, which `CefShutdown` destroys while Dew keeps AppKit's run loop turning. The
  patch keeps the runner from registration, so a later change posts to a runner that drops it. No export. Test:
  `QUIT_URLS=file://…/Tests/Fixtures/engine/clipboard-change.html QUIT_ENV=DEW_ENGINE_TEST_PASTEBOARD_AFTER_SHUTDOWN=1
  Tests/Fixtures/engine/run-quit-test.sh` logs "pasteboard quit test: PASS". Drop it when the engine's Chromium has the
  change. Release engines have it from `4C4C44F2` on.
- `0110-chrome-159-critical-fixes.patch` (the critical security fixes Chrome 159 lists that Chromium 158.0.8127.108
  lacks: 28 of 29; the 29th, CVE-2026-147937, undoes a WebAudio change 158 never had). CEF has no 159, so they are
  backported until the engine moves to 160. They are one patch because they leave together: **drop it when the engine's
  Chromium has them all**, which 160.0.8195.45 does (160.0.8195.19 lacks nine). No exports. Each is the upstream change
  without its tests and its Android-only files. Where one isn't upstream's change as it is:
  - Network (CVE-2026-153268) is two changes: the fix, and the one it builds on (392365495, HTTP/2 sessions drain
    later). The fix alone would drop 158's guard on a socket group with nothing in its place. With both,
    `transport_client_socket_pool.{cc,h}` are 159.0.8154.113's exactly.
  - SVG leaves out a paint update beside the changed line, which 158 doesn't have. WebAppInstalls adds only the shipped
    target's dependency. ShapeDetection adds its build dependency on a line of its own, so no build file loses a line.
  - The matrix layout fix (CVE-2026-153324) and the ANGLE varying limit (CVE-2026-147933) leave 158's own list entries as
    they are; the limit renames a compile option, so `gles2_cmd_decoder.cc` takes the new name, as 159 does. The texture
    fix (CVE-2026-147913) brings `ScopedTextureGL`, which 158 lacks.
  - Three of its files aren't compiled in a Mac engine: `barcode_detection_impl_chrome.cc`, and Dawn's OpenGL
    `PhysicalDeviceGL.cpp` and `ShaderModuleGL.cpp`. ShapeDetection's `BarcodeDetectorDownscaleOversizedImages` is off
    on a Mac, as upstream has it.

  Release engines have it from `4C4C44F2` on.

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

0113 joined the 158 release engine (2026-12-26): engine `4C4C440A-5555-3144-A1D6-72273C08834A`
(`cef_binary_158.0.7+g8900448+chromium-158.0.8127.108_macosarm64_codecs_patched_official`), and for Intel
`4C4C44CA-5555-3144-A1FC-9AA7870DC6A9` (`…_macosx64_codecs_patched_official`), the same CEF and Chromium as `4C4C44F2`
and `4C4C44E8`, built `--official` with all 87 patches applied in name order: `4C4C44F2`'s 86 unchanged, and 0113. It
changes no feature default and touches neither os_crypt, the cookie store's code nor profile storage.

- `0113-offscreen-documents-open-windows.patch` (one CEF file, which 0057 touches elsewhere: an extension's offscreen
  document, and a site framed in one, can open a window, as in Chrome). An offscreen document has no CEF browser, and
  CEF's `CefBrowserInfoManager::CanCreateWindow` cancelled every window whose opener has none, so `window.open` gave
  null and a sign-in that opens its provider from there showed nothing. Now an opener whose page is an offscreen
  document (`extensions::mojom::ViewType::kOffscreenDocument`, which its frames share) is left to Chromium: its
  `ExtensionHost` puts the new page in a Browser of its own, whose CEF browser reaches the app as one made with
  `chrome.windows.create` does, and the opener keeps its window. Every other opener without a CEF browser is still
  refused. No export: the app does nothing differently, and the E2E that covers it (`ui/offscreen windows*`) reads the
  patch's name from the engine. Release engines have it from `4C4C440A` on.

0114 and 0115 joined the 158 release engine (2026-12-29): engine `4C4C44D2-5555-3144-A141-3EC722ABD8C2`
(`cef_binary_158.0.7+g8900448+chromium-158.0.8127.108_macosarm64_codecs_patched_official`), and for Intel
`4C4C443F-5555-3144-A13C-B671E160D011` (`…_macosx64_codecs_patched_official`), the same CEF and Chromium as `4C4C440A`
and `4C4C44CA`, built `--official` with all 89 patches applied in name order: `4C4C440A`'s 87 unchanged, and these two.
They change no feature default and touch neither os_crypt, the cookie store's code nor profile storage. 0115 adds one
line to a GN build file, a dependency on CEF's build flag header (`//cef/libcef/features:buildflags`), which sets no
define or flag for any other file.

- `0114-no-lens-preconnect-on-cef.patch` (one Chromium file and its unit tests): a right click on a picture or a video
  no longer connects to `lens.google.com`. While Chromium prepares its context menu it opens a connection to Google Lens
  ahead of time, before the embedder is asked for its own menu, and no feature switch stops it: with `LensStandalone`
  off, the setting falls back to its default, which is on. With CEF the call is left out. A Lens search someone asks for
  still works. No export: the app does nothing differently. Release engines have it from `4C4C44D2` on.
- `0115-private-media-metadata.patch` (Chromium's media session, and the Mac's system media controls): what plays in a
  private window no longer shows its title, artist, album, chapters or artwork in Control Center or the menu bar's Now
  Playing; it reads "Dew". Chromium hides these only for its own incognito profile, which CEF's private profiles aren't.
  They are hidden where the media session builds them, so the artwork isn't downloaded for this either, and a title or
  picture still waiting to be sent goes when another session takes over. Play and pause work as before, and so do
  ordinary windows. No export: the app does nothing differently. Release engines have it from `4C4C44D2` on.

0118 joined the 158 release engine (2026-12-29): engine `4C4C4449-5555-3144-A187-F894169B55A4`
(`cef_binary_158.0.7+g8900448+chromium-158.0.8127.108_macosarm64_codecs_patched_official`), and for Intel
`4C4C4473-5555-3144-A151-D91802F82F91` (`…_macosx64_codecs_patched_official`), the same CEF and Chromium as `4C4C44D2`
and `4C4C443F`, built `--official` with all 90 patches applied in name order: `4C4C44D2`'s 89 unchanged, and 0118. It
changes no feature default and touches neither os_crypt, the cookie store's code nor profile storage.

- `0118-dew-floats-blocked-video.patch` (Blink, two classes, and one file of the browser process): Dew's own Picture in
  Picture, asked for by the person or on leaving the page, takes a video the page blocks, with `disablePictureInPicture`
  or with its permissions policy (`picture-in-picture=()`). Chromium refuses both in `requestPictureInPicture()` and
  again once the window is open. The export `dew_float_video_v1` floats the video the renderer helper left in the
  current V8 context, past those two refusals only: a video with nothing loaded or no picture, Picture in Picture off
  and a document Picture in Picture window still refuse. The browser process ends a page that asks for the window
  against its policy, so `dew_allow_video_float_v1` lets that one document ask once, right before. A player that marks
  its floating video again doesn't close it. The page's own request is refused as in Chrome. Release engines have it
  from `4C4C4449` on. E2E: `ui/auto picture in picture: a page that blocks it*`.

0053's and 0060's updates and 0119 joined the 158 release engine (2027-01-01): engine
`4C4C4415-5555-3144-A121-ADAF510552B8`
(`cef_binary_158.0.7+g8900448+chromium-158.0.8127.108_macosarm64_codecs_patched_official`), and for Intel
`4C4C4441-5555-3144-A13A-B8B0AD4C4541` (`…_macosx64_codecs_patched_official`), the same CEF and Chromium as `4C4C4449`
and `4C4C4473`, built `--official` with all 91 patches applied in name order: `4C4C4449`'s 88 unchanged, 0053 and 0060
updated, and 0119. None changes a feature default or touches os_crypt or profile storage; 0119 reads the cookie store
through the network service's cookie manager and writes nothing to it.

- `0053-screen-share-picker-in-embedder.patch` (updated from `4C4C4449`: an extension's capture of a page is reported,
  and can be stopped). A capture through `chrome.tabCapture`, or `getUserMedia` with its stream id, reports through
  0053's handler as a page share does, and `dew_display_capture_stop_v1` ends it. The capturer is 0, since no page runs
  it, and the page is the one captured; it can't be switched to another page. Chrome's own `TabCaptureAccessHandler`
  still decides whether the capture is allowed, and its stream UI stays, so a capture still ends when the page goes
  somewhere the extension may not capture. Any other request that names no permission (`DISPLAY_VIDEO_CAPTURE_SET`,
  every screen at once) is refused, since the app could neither show nor stop it. Same file as before, no CEF API
  change. Export `dew_display_capture_reports_tabs_v1`; without it the app refuses these captures, as it did before.
  Release engines have the update from `4C4C4415` on.
- `0060-extension-opened-tab-tag.patch` (updated from `4C4C4449`: a tab an extension opens in the background stays
  there, and extensions are told so). Every tab Chromium makes for Dew is alone in a window of its own (0001), where
  Chromium counts it as the active one, so `tabs.create({active: false})` came in front and answered `active: true`.
  `OpenTabHelper::OpenTab` now marks such a tab (WebContents user data, set as the tabs event router first sees it, so
  its first events agree) and asks `Navigate()` to show its window without activating it. Until the app shows the
  page, `tab.active` and `highlighted` are false, `tabs.query` matches that, and `onActivated` and `onHighlighted`
  wait. Exports `dew_extension_tab_behind_v1(browser_id)`, read as the page is handed to the app, and
  `dew_extension_tab_shown_v1(browser_id)`, called when it's first shown. `tabs.update({active: true})` now activates
  the page's window, which asks the app to show the page (`windows.update({focused: true})` always did); an extension's
  popup window stays where it is. Adds `tabs_api.cc`, `tabs_event_router.{h,cc}` and `extension_tab_util.cc` to the
  patch's files; no BUILD change, nothing stored, no CEF API change. Limit: once shown, a page reads as active from
  then on, as every Dew page does. Without the exports every tab an extension opens comes in front, as before. Release
  engines have the update from `4C4C4415` on.
- `0119-dew-cookies-with-partitions.patch` (one new file of the browser process): a profile's cookies with each one's
  partition, and which sites' cookies changed. CEF's cookie visitor drops the partition key, so a partitioned (CHIPS)
  cookie reads as a plain one. `dew_cookies_v1` reads every cookie of a profile on disk from its network service, with
  its partition's top-level site and cross-site ancestor bit, or `opaque` when the key doesn't serialize (an opaque top
  site or a nonce, such as a `credentialless` frame's). `dew_cookies_watch_v1` names the sites whose cookies changed,
  coalesced over 250 ms: the listed sites a changed cookie's domain is or is under, or with no list each change's
  registrable domain. It never passes a cookie's name or value, and leaves out partitioned cookies and overwrites that
  change nothing. When the network service restarts it listens again and says once that changes were missed.
  `dew_cookies_unwatch_v1` stops it. Regular profiles only. Without the exports Dew reads cookies with CEF's visitor and
  watches nothing. Release engines have it from `4C4C4415` on. Engine self-test: `cookiepartitions`.
