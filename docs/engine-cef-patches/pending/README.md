# Patches waiting for the release engine

A patch here is on main but not yet in the release engine (`ThirdParty/cef/<dist>_codecs_patched_official` in the
release build): `scripts/build-codec-cef.sh` and the publisher's check only read `docs/engine-cef-patches/*.patch`,
so releases go out without it. The app must fall back when the patch's exports are missing.

The patches here are for CEF 156, the release engine; `../8037/pending/` keeps the 154 copies of
0011 and 0012. `0013-extension-action-state.patch` came to main during the switch: the same file applies to both trees
(checked with `git apply` on 156; not yet compiled there).

Waiting now: `0006-webauthn-embedder-window.patch` (system passkeys): the passkey sheet gets the window that holds
the page. It is here for the 156 copy; it was ported and compiled with the switch.

Also waiting: `0011-popups-in-page.patch`: a page draws `<select>` and other popups itself while `dew`
drives it. Without it `dew click` on a drop-down list focuses it and points to `dew select` instead of opening a native
menu.

Also waiting: `0012-page-content.patch`: one export,
`dew_page_content`, giving the page's Annotated Page Content (Chromium's own page model, every frame's, out-of-process
ones too, secret values left out by Blink). `dew snapshot` reads another site's frames from it. Without it those frames
stay `frame "<origin>", not seen into: cross-origin`.

Also waiting: `0013-extension-action-state.patch`: extensions' live action state for Dew's own buttons — `setIcon`, badges (`setBadgeText` / `setBadgeBackgroundColor` / `setBadgeTextColor`), `setTitle`, per page and by default, and a callback on each change. Without it the pinned buttons show the manifest's icon and no badge, as before (Bitwarden's count and locked icon, Video Speed Controller's off icon don't show).

Also waiting: `0014-extension-side-panels-in-embedder.patch`: extension side panels shown in Dew's right panel, Chrome's own never. Without it the app has no extension side panels, as before.

Also waiting: `0017-extension-action-without-toolbar.patch`: `chrome.action.openPopup()` and popup-less
actions through Dew's own popup handling. Without it the app shows manifest popups only, as before.

Also waiting: `0018-device-choosers-and-file-access-prompts.patch`: device choosers (WebUSB, WebHID,
Web Serial, Web Bluetooth) and File System Access questions in Dew's own prompts. Without it Chromium shows its own, in
a hidden window.

Also waiting: `0019-chrome-windows-without-top-ui.patch`: the windows Chrome makes itself (extension
`tabs.create` / `windows.create`, the Web Store's post-install tab, popups of those) have no tab strip, toolbar,
location bar, bookmark bar or infobars, no status bubble, and Chrome shows no zoom or global error bubble for them, so
an adopted page fills its window. Without it Dew's insets keep Chrome's UI out of the page (measured and followed) and
its toolbar bubbles are hidden by where they are placed.

Also waiting: `0016-extension-priority-lease.patch`: an extension's worker
runs at user-blocking priority for a short lease after someone uses the extension, instead of for as long as it runs
(`ExtensionServiceWorkerVoter`). Without it the app keeps that voter.

Also waiting: `0021-cef-framework-lto-optimize.patch`: CEF's framework is
linked with ThinLTO's link-step optimization, as Chrome's own framework is; CEF's default left it at `--lto-O0`. A build
setting only. On a test Mac, Speedometer 3.1, 5 interleaved rounds: Dew 156 38.7 → 43.0, cefsimple 42.4 → 47.0.

Also waiting: `0021-cef-framework-lto-optimize.patch`: in official, non-debug,
ThinLTO-enabled builds, the native code linked into CEF's framework gets the optimized ThinLTO backend (including
cross-module optimization), as Chrome's own framework does; CEF's default left it at `--lto-O0`. ANGLE, SwiftShader and
the sandbox library are separate links and stay at `--lto-O0`, as in Chrome on the Mac. A build setting only. On a test Mac, Speedometer 3.1, 5 interleaved rounds: Dew 156 38.7 → 43.0, cefsimple 42.4 → 47.0.

Also waiting: `0020-no-gaia-list-accounts.patch`: with `--no-gaia-list-accounts` the engine never asks
`accounts.google.com/ListAccounts` which Google accounts the cookie jar holds (it did at every launch and on each Google
sign-in cookie change, with the person's Google cookies), and deletes the answer an earlier launch saved. Without it the switch does nothing and the request goes out as
before.

Also waiting: `0020-no-gaia-list-accounts.patch`: with `--no-gaia-list-accounts` the engine never
asks `accounts.google.com/ListAccounts` which Google accounts the cookie jar holds (it did at every launch and on each
Google sign-in cookie change, with the person's Google cookies), and deletes the answer an earlier launch saved. Without
it the switch does nothing and the request goes out as before.

Before that, none waited: `0009-page-discard-in-place.patch` waited here from 2026-10-30 (so the new first run could
publish on the dev engine) until the release engine switched to the official build, which holds it. Until the shared
dev dist is rebuilt with 0009 (on hold), dev E2E runs that include the discard suites report them ENV-BLOCKED (exit 3).

To ship a patch from here: move it back to `docs/engine-cef-patches/`, rebuild the release engine with
`scripts/build-codec-cef.sh --official` for the release build, then publish.
