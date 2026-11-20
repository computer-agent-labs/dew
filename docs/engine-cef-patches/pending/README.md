# Patches waiting for the release engine

A patch here is on main but not yet in the release engine (`ThirdParty/cef/<dist>_codecs_patched_official` in the
release build): `scripts/build-codec-cef.sh` and the publisher's check only read `docs/engine-cef-patches/*.patch`,
so releases go out without it. The app must fall back when the patch's exports are missing.

Waiting now: 0035 (extension installs into a profile with no page, test 412). Dew copies its extensions into
separate-cookies workspaces' profiles, into the shared one from such a workspace, and from a private page or an import.
It made each copy through a hidden Web Store page in that profile, and in Europe Google's consent page
(consent.google.com) stood in the way. `dew_webstore_install_v1` installs a store extension the way the store's own
install does once the person said yes: WebstoreInstaller with the no-prompt approval, the store's signed CRX, marked as
from the store. `dew_unpacked_load_v1` loads an unpacked one as "Load unpacked" does. Both are two new files plus
two `cef/BUILD.gn` lines, and one exception in CEF's download delegate: CEF rejects a download with no CEF browser of
its own (`OnDownloadCreated`), so it lets the Web Store installer's (`DownloadSource::EXTENSION_INSTALLER`) through to
Chrome's installer. No Chromium file is edited. 0035 is independent of 0033 (allow once) and 0034 (Web Bluetooth
asks macOS first): it took the next free number, and none needs another. Unlike the patches above, Dew's side (its own
PR) doesn't fall back: there's no hidden store page any more, so that PR lands only once 0035 is in the release engine.

Before that, 0006 (system passkeys), 0029 (passkeys from a phone or a security key), 0030 (find
scrolls to its match), 0031 (no quit hang behind macOS's Bluetooth alert) and 0032 (extension prompts asked in
Dew) moved to the top level together on 2026-11-19, with the official 158 engine that
holds them (`4C4C4482-5555-3144-A199-B203A2B6FFE2`); their stories are in `../README.md`.

Waiting now: `0033-permission-allow-once.patch` (Chrome's "Allow this time" for site prompts and camera / microphone).
Three exports, no CEF API change: `dew_permission_prompt_allow_once_v1(prompt_id)` makes a
prompt's next `CEF_PERMISSION_RESULT_ACCEPT` call `PermissionRequestManager::AcceptThisTime` (only when every request
supports Chrome's temporary grants); `dew_media_allow_once_v1(browser_id, site_url, kinds)` writes Chrome's
one-time camera / microphone grant (`SessionModel::ONE_TIME`, kept by `OneTimePermissionProvider` in memory only);
`dew_media_allowed_once_v1(browser_id, site_url)` says which kinds a site has as one. Two CEF files:
`cef/libcef/browser/permission_prompt.cc` (which 0018 also touches: this applies after it, and keeps out of its hunks'
context so 0018 still reverse-checks for the source-state check) and `cef/libcef/browser/media_access_query.cc`. Without
it the app keeps its old prompts ("Always allow" / "Not now"). Built and self-tested in an 8127 tree (2026-11-19).

Waiting now: `0034-web-bluetooth-chooser-asks-os-permission-first.patch` (no freeze behind macOS's first Bluetooth
alert). A site's `navigator.bluetooth.requestDevice()` while Dew's Bluetooth answer is still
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
browser. It keeps out of 0031's hunk, so 0031 still reverse-checks for the source-state check. An alert that ends with
no state change would leave later choosers and phone sign-ins waiting (Cancel works) instead of asking again; not seen
on macOS 27, where a dismissal is a denial. No export, no CEF file, no app change. Not covered: Web Serial's Bluetooth
serial ports (its chooser reaches the same adapter by another path). Upstreamable with a test (a fake adapter whose
permission stays undetermined).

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
