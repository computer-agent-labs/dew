# Patches waiting for the release engine

A patch here is on main but not yet in the release engine: every update is built with the official engine made for
exactly the commit's top-level `docs/engine-cef-patches/*.patch`, so releases go out without it until the next official
engine is built with it and that engine's change moves it up. The app must fall back when the patch's exports are
missing.

A patch here is either new or an **update** of a top-level patch. To change a shipped patch, put its new version here
under exactly the top-level file's name (number and slug: `pending/0057-devtools-dock-in-page.patch`), rather than a new
patch on top of it. The top-level file can't be edited on main: every update is built with the official engine recorded
for exactly the top-level patches. The update is a whole patch, not a diff on the old version: it applies on its own
where the old one did, after the top-level patches before it in name order (and the patches after it must still apply on
it). The next official engine is built with it in place of the old version, never both, and that engine's change writes
it over the top-level file. Until that change lands, releases ship the old version, so the app must still work on it, as
with any pending patch: a new or changed behaviour needs its own export (or a new version of one, `_v2`), and the app
falls back when it is missing. A pending patch with a top-level patch's number under another name stops the official
engine build: give an update the exact name, and a new patch a new number. Dev engines take an update the same way:
`scripts/build-codec-cef.sh --pending NAME` builds it instead of the top-level version.

Older release tooling refuses any pending patch named like a top-level one: it says to rename or remove the pending
copy, and builds no official engine for the whole pending set, new patches included, until that patch goes.

Waiting now: 0073, 0075 and 0076 (below). `0026-COVERAGE.md` stays here too, which code links to.

- `0073-autoplay-site-policy.patch` (a site's Auto-Play setting works). Chromium reads no
  AUTOPLAY content setting on its own, so Dew's per-site Never and Silent only did nothing.
  `sound_content_setting_observer.cc` `ReadyToCommitNavigation`: the top-level http(s) site's AUTOPLAY (exception or
  default) goes to every frame as a page autoplay flag (`AddAutoplayFlags`; `render_frame_impl.cc` lets an opaque
  origin, a sandboxed frame's, take flags sent for its precursor): BLOCK → `kAutoplayFlagDewBlock`, ASK →
  `kAutoplayFlagDewMutedOnly` (`autoplay.mojom`). `autoplay_policy.cc`: either flag gives the page Chrome's own
  document-user-activation-required policy (muted video autoplays, sound waits for a click or key in the page), without
  Chrome's user-exception and media-engagement bypasses; DewBlock also turns muted autoplay off.
  `content_settings_registry.cc`: AUTOPLAY keeps ASK, Dew's value for "Silent only". Marker
  `dew_autoplay_site_policy_v1`. Without it the app writes BLOCK for Silent only (nothing autoplay-related changes).
  **Users get it once the release engine carries 0073.** The engine train's PR that moves 0073 up lands after the app change
  that re-sends saved site rows to the engine, so Silent only rows saved as BLOCK before reach it as ASK. Built as an
  incremental 158 dev engine. The app side landed with `What's new: none`; the PR that moves 0073 up with its engine carries its notes:
  `What's new: Auto-Play's Silent only and Never settings now work: Silent only lets videos play muted and waits for your click to play sound`
  and `Help: In a site's settings, Auto-Play Silent only lets videos autoplay muted and holds sound until you click or type in the page; Never holds all autoplay until then`.

On 2026-12-04: 0067 (Dew's own passkey store, export `dew_passkeys_v1`) moved to the top level, with the official 158
engine that holds it (`4C4C4469-5555-3144-A127-9ED743D7FD24`); its story is in `../README.md`.

- `0075-extension-debugger-in-embedder.patch` (extensions controlling pages).
  `cef/libcef/browser/chrome/extensions/dew_extension_debugger.{h,cc}` (new, in `cef/BUILD.gn`): every extension's
  `chrome.debugger` session is told to the app as it attaches (id, extension id and name, the page's CefBrowser id, the
  target's type; `dew_extension_debugger_set_handler`) and as it goes, whatever the silent switch or the extension's
  install location; the app may refuse one as it attaches (an extension the person stopped: the attach fails as for a
  target it can't attach to). `dew_extension_debugger_detach` ends a session as Chrome's infobar Cancel does
  (`WarningUiDestroyed`: the extension hears `onDetach` "canceled_by_user"). `debugger_api.cc`: the reports from
  `ExtensionDevToolsClientHost::Attach()` and its destructor, and its static detacher. Marker
  `dew_extension_debugger_v1`. Without the exports nothing is reported and no marker shows. **Users get it once the
  release engine carries 0075.** Built as an incremental 158 dev engine. The app side landed with `What's new: none`;
  the PR that moves 0075 up with its engine carries its notes:
  `What's new: Dew now shows when an extension takes control of a page, with Stop to end it` and
  `Help: When an extension controls a page, its name shows at the top of the page with Stop; Resume it there or in Extensions`.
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
    prerender cancel branch has no end-to-end row yet; add one before 0076 moves up (needs an https same-site fixture
    Dew trusts in E2E). Dew doesn't run speculation-rules prerenders yet: only their prefetch is made (with the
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
    DevTools path, for comparisons. Without the exports nothing changes.

  **Users get it once the release engine carries 0076.** Built as an incremental 158 dev engine. The app side landed
  with `What's new: none`; the PR that moves 0076 up with its engine carries its notes:
  `What's new: Sites set to another browser in User agent now see it in their background workers and in frames from other sites too`
  and `Help: User agent in a site's settings applies to the whole site: its pages, frames from other sites inside them, and its background workers`.

Before that, on 2026-12-04: 0069 (Chromium doesn't ask macOS whether it's set up for passkeys while the system passkey sheet is off,
export `dew_system_passkey_check_gate_v1`) moved to the top level, with the official 158
engine that holds it (`4C4C44D1-5555-3144-A1F6-8EB919739F48`); its story is in `../README.md`.

Before that, on 2026-12-03: 0032's update (Chrome makes no window for an install while Dew answers install prompts, export
`dew_extension_prompts_v2`) and 0064 (extensions are told Dew's pages are normal windows) moved to the top level, with the official 158 engine that holds them (`4C4C447A-5555-3144-A19C-FC702B7DE0BD`); their
stories are in `../README.md`.

Before that, on 2026-12-03: 0060 (which extension opened a tab, and whether the person's click asked for it) moved to the top level, with the official 158 engine that holds it (`4C4C44F7-5555-3144-A1BC-7326849343CB`); its
story is in `../README.md`.

Before that, on 2026-12-03: 0057's update (docked DevTools' keys, right-click menu, and per-page own-window mark) and 0058 (form
dirty cap and synthetic click fast-path) moved to the top level, with the official 158
engine that holds them (`4C4C44DA-5555-3144-A1ED-C6B7296C941B`); their stories are in `../README.md`.

Before that, on 2026-12-02: 0063 (a tab Chrome makes itself after an in-place account switch) moved to the top level, with the official 158 engine that holds it (`4C4C44EA-5555-3144-A132-F7FB87833F9A`); its story is in
`../README.md`.

Before that, on 2026-12-01: 0059 (FedCM's account chooser in pages narrower than it) moved to the top level, with the official 158 engine that holds it (`4C4C4427-5555-3144-A100-688C28D1F99A`); its story is in
`../README.md`.

Before that, on 2026-12-01: 0057 (DevTools docked in the page's own window) moved to the top level, with
the official 158 engine that holds it (`4C4C44CD-5555-3144-A188-F1E2AAD00904`); its story is in `../README.md`.

Before that, on 2026-11-30: 0051 (form signal v4), 0053 (screen sharing picks a page, a window or a screen), 0055 (FedCM in
Dew's windows) and 0056 (zero-JS subframe bootstrap) moved to the top level together, with
the official 158 engine that holds them (`4C4C44AC-5555-3144-A1FB-C1341F52E081`); their stories are in `../README.md`.

Before that, on 2026-11-29: 0054 (third-party cookies per site) moved to the top level,
with the official 158 engine that holds it (`4C4C443E-5555-3144-A1DF-D9B39CE28261`); its story is in `../README.md`.

Before 2026-11-28: 0052 (extensions allowed in incognito see private pages) moved to the top level, with the official 158 engine that holds it (`4C4C44AF-5555-3144-A10B-786ABCDCF10B`); its story is in
`../README.md`.

Before 2026-11-26: 0024 (no way past an HSTS host's certificate error), 0025 (folder pickers ask for a folder), 0036
(website data inventory and clearing), 0038 (site notifications through UserNotifications) and 0050 (temporary page-fit
zoom) moved to the top level together, with the official 158 engine that holds them
(`4C4C44CA-5555-3144-A102-5A647A7D6BB3`); their stories are in `../README.md`.

Before that: 0033 (Chrome's "Allow this time"), 0034 (Web Bluetooth asks macOS first) and 0035
(extension installs into a profile with no page) moved to the top level together on 2026-11-20, with the official 158 engine that holds them (`4C4C4474-5555-3144-A165-6B8BA6BE6306`); their stories are in
`../README.md`.

Before that, 0006 (system passkeys), 0029 (passkeys from a phone or a security key), 0030 (find
scrolls to its match), 0031 (no quit hang behind macOS's Bluetooth alert) and 0032 (extension prompts asked in
Dew) moved to the top level together on 2026-11-19, with the official 158 engine that
holds them (`4C4C4482-5555-3144-A199-B203A2B6FFE2`); their stories are in `../README.md`.

0022 (external message pump), 0026 (native form signal) and 0027
(main frames at 60 Hz switched live, for High refresh rate; written for 158) went straight to the top level with the
move to CEF 158 (see `../REFIT.md`).

The 156 draft of `0026-native-form-signal.patch` that waited here is gone: the refitted patch is at the top level since the move to CEF 158, and the engine train would have taken a pending patch of the same name as an update of it. The 156 copy, built only into the measurement engine E26, is kept in `../8078/pending/`; `0026-COVERAGE.md` stays here (the code links to it).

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

To ship a patch from here by hand: fit it to the tree with every top-level patch applied (they apply in name order; an
update in place of its old version), move it to `docs/engine-cef-patches/` (an update over the old file), rebuild the
release engine with `scripts/build-codec-cef.sh --official`, swap the dist in, then land. A
top-level patch on main that the release engine lacks stops publishing.
