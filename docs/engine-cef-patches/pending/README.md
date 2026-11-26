# Patches waiting for the release engine

A patch here is on main but not yet in the release engine (`ThirdParty/cef/<dist>_codecs_patched_official` in the
release build): `scripts/build-codec-cef.sh` and the publisher's check only read `docs/engine-cef-patches/*.patch`,
so releases go out without it. The app must fall back when the patch's exports are missing.

Waiting now: 0024 (no way past an HSTS host's certificate error), 0025, 0036 (website data inventory and
clearing, below), 0038 and 0050.

- `0024-certificate-error-strict.patch` (no Continue anyway on certificate errors for hosts that only
  allow secure connections, as Chrome does). One file, `cef/libcef/browser/certificate_query.cc`: CEF passes Chrome's
  `strict_enforcement` (HSTS from the preload list or the site's header) to `AllowCertificateError` and ignored it,
  handing every main-frame error to the client with a callback that can continue. Now a strict error's callback turns
  `Continue()` into a deny, and two exports: `dew_certificate_error_is_strict_v1()` (true while the client's
  `OnCertificateError` runs for a strict error, UI thread) and `dew_hsts_active_v1(profile_path, host, context,
  done)` (`NetworkContext::IsHSTSActiveForHost` for the loaded profile at that cache path; for an empty path, a private
  page's, or a profile not loaded, the preload list's answer only, from `GetHSTSState`'s static fields, so no other
  profile's sites leak in; `done` runs once on the UI thread, false if the network service goes away). Dew's side: a Chromium page's card
  has no Continue anyway for a strict error, and a WebKit page asks the second export before its card.
  Without the exports, every error offers Continue anyway as
  before. **Chromium pages get it only once the release engine is rebuilt with 0024; every test Mac's engine moves
  with it.** Built as a 158 dev engine on a build Mac.

- `0025-folder-pickers-ask-for-a-folder.patch` (a site's folder picker asks Dew for a folder).
  File System Access's `showDirectoryPicker()` opens `ui::SelectFileDialog::SELECT_FOLDER`, and CEF 158's
  `SelectFileToFileChooserParams` (`cef/libcef/browser/file_dialog_manager.cc`) had no case for it: the mode stayed
  `kOpen`, Dew was asked for a file (`FILE_DIALOG_OPEN`) and its panel couldn't choose a folder. Two `case` lines map
  SELECT_FOLDER and SELECT_EXISTING_FOLDER to `kUploadFolder`, beside SELECT_UPLOAD_FOLDER, the one folder mode
  `MaybeRunDelegate` passes on as `FILE_DIALOG_OPEN_FOLDER`. The client's one folder path reaches the picker as is (the
  upload-folder expansion into files is only on the `<input webkitdirectory>` path). No export, no other patch touches
  the file, and no Dew change: without 0025 the folder picker stays a file open, as before. It took 0025, a number
  no patch, branch or PR had used.

- `0038-site-notifications-through-usernotifications.patch` (sites' banners from Dew reach macOS).
  Chromium 158 posts a site's banners from the browser process through `NSUserNotificationCenter`, and usernoted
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
  Chrome and Brave do). Dew's side: with the export, `AgentNotifications` becomes the centre's delegate before
  `CefInitialize` and passes on responses and presentations for sites' notifications (`NotificationCenterSharing`, by
  Chromium's notification id in the user info; a click on a site's banner also brings Dew forward, which Chromium's UN
  service asks macOS not to do); without it nothing changes (banners stay on `NSUserNotificationCenter`). Built and
  checked on a 158 dev engine on a build Mac, run on a test Mac (macOS 27.2.1).

- `0050-temporary-page-fit-zoom.patch` exports `dew_page_fit_zoom_v1` for one main frame's temporary layout
  zoom. It uses Chromium's temporary zoom map without changing controller mode or any origin's zoom. The controller
  keeps reporting the site's ordinary zoom to Chrome and extensions. Navigation, manual zoom, or an extension
  taking control releases the temporary entry. Dew only offers fitting with the export, and checks actual renderer
  layout before confirming a fit. The `ui/page width fit*` spec checks the right edge, an inner scroller, Actual Size
  and another tab on the same origin, including a fresh navigation while the first page is fitted.

Before 0036 and 0038: nothing waited. 0033 (Chrome's "Allow this time"), 0034 (Web Bluetooth asks macOS first) and 0035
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

**0036** adds a website-data inventory and remover scoped to a loaded regular profile. The inventory uses Chromium's
browsing-data model to find cookies, Local Storage and quota-managed site storage, including for closed sites with no
cookies. A selected-site clear uses the same site key as the inventory and deletes that site's cookies and DOM storage
across its origins. The clear callback reports cookie completion separately so a partial clear can still sync deliberate
cookie removal. Older engines keep the cookie inventory and best-effort clearing, with limited coverage shown in Settings.
The real-engine gate is `website-data-clear` with and without the patch, plus `sync-cookie-wipe` for cookie propagation.
The exports stay at the end of `chrome_browser_context.cc`, outside 0010's patch context. (That was needed when each
patch had to reverse on its own; since 2026-11-26 patches may stack, and the check replays the whole list in order on
the files as they were before Dew's patches; see `../README.md`.)

Before that: 0011, 0012, 0013, 0014, 0016, 0017, 0018, 0019, 0020 and 0021 waited here (from 2026-11-04 on) and moved
to the top level together on 2026-11-11, with the official 156 engine that holds them (see `../8078/README.md`). 0015
(top-strip copy) never landed here. `0009-page-discard-in-place.patch` waited here from 2026-10-30
until the release engine switched to the official build.

To ship a patch from here: fit it to the tree with every top-level patch applied (they apply in name order), move it to
`docs/engine-cef-patches/`, rebuild the release engine with `scripts/build-codec-cef.sh --official` on the publisher's
Mac, swap the dist in, then land. A top-level patch on main that the release engine lacks stops publishing.
