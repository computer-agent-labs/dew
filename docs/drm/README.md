# Dew's DRM list

`drm-sites.json` (schema: `drm-sites.schema.json`) is the research inventory of streaming services that use EME.
With Settings › Advanced › Experimental "Play protected video with WebKit" on, pages its typed rules match open in a
WebKit page (system WKWebView, FairPlay) with a Safari-shaped user agent (`WebKitRouting`, `DRMRouteMatcher`).

- `scripts/generate-drm-routes.py` compiles the list into `Sources/DewCore/Engine/WebKitRouting/DRMRouteList.swift`
  and prints the kept and dropped rows and rules, each drop with its reason. `make lint` fails when the committed table
  isn't what the list makes. Its rules are in the script's header; its tests are
  `scripts/tests/test_generate_drm_routes.py`.
- Rows that compile: `route` candidate or review, `routable` true, `safari_supported` not false. Never: `never` (the
  Safari-unsupported), `detect-only`, `routable: false`.
- Nothing is fetched at runtime: a list change ships with an app update.
