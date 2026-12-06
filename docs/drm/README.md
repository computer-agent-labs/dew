# Dew's DRM list

`drm-sites.json` (schema: `drm-sites.schema.json`) is the research inventory of streaming services that use EME.
With Settings › Websites › Default settings › Engine on "Chromium, WebKit for protected video" (the default) or
"WebKit", pages its typed rules match open in a WebKit page (system WKWebView, FairPlay) with a Safari-shaped user agent (`WebKitRouting`, `DRMRouteMatcher`).

- `scripts/generate-drm-routes.py` compiles the list into `Sources/DewCore/Engine/WebKitRouting/DRMRouteList.swift`
  and prints the kept and dropped rows and rules, each drop with its reason. `make lint` fails when the committed table
  isn't what the list makes. Its rules are in the script's header; its tests are
  `scripts/tests/test_generate_drm_routes.py`.
- Rows that compile: `route` candidate or review, `routable` true, `safari_supported` not false. Never: `never` (the
  Safari-unsupported), `detect-only`, `routable: false`.
- Nothing is fetched at runtime: a list change ships with an app update.

## WebKit pages: fullscreen, Picture in Picture, the player card

- **Fullscreen is WebKit's own**. On macOS, WebKit's element fullscreen always moves the web view into
  a window of its own, in its own Space, and gives it back after; nothing keeps it in place. So the shell opens no
  `HTMLFullscreenWindow` for a WebKit page: the page reports `BrowserState.isInOwnFullscreenWindow`, the runtime marks
  it as in a fullscreen window (`inFullscreenWindow`, `inEngineFullscreenWindow`), and the pane keeps the page's view
  (WebKit's placeholder) under the "Playing in full screen" card. Esc, the green button and the page's own button are
  WebKit's; ⌘W, ⌃⌘F and the Picture in Picture shortcut in WebKit's window act as in the shell's (`BrowserHandle
  .ownFullscreenWindow`). Two differences from a Chromium page: WebKit's animation (from the element), and a page in a
  mini-window goes to WebKit's window while the mini-window stays as it is.
- **Picture in Picture:** Dew's toggle picks the video as a Chromium page's does; WebKit's private
  `_allowsPictureInPictureMediaPlayback` is on, and the state, whoever opened it (the page's own button too), comes from
  WebKit's private `_webView:hasVideoInPictureInPictureDidChange:`. The card's ✕ uses `closeAllMediaPresentations`.
- **The player card:** each document's media session comes from the WebKit watcher, by the rules of Chromium's observer
  (`kMediaObserver`), chosen across frames by `WebKitMediaSessions`; play and pause go to the session's own element.
  No next or previous, and no Web Audio session: the page's action handlers and AudioContext aren't seen from Dew's
  content world.
