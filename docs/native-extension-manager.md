# Replace Dew's hidden extension manager

A profile with installed extensions can hold a **hidden Chrome window,
WebUI renderer, Viz display and DevTools session** for its lifetime. The
current source estimates a combined 55–80 MB cost. Empty profiles
already skip the manager. Compare the new path on a profile that pays
this cost before quoting a one-tab saving.
[Shared manager startup check](../Sources/DewEngine/Internal/DewExtensions.mm#L355)

## Where Dew opens it today

| Path | What the hidden page does |
| --- | --- |
| Shared profile | `warmUpExtensions` → `extensionsStarted` → `refreshExtensionsWithCompletion` → `withManagementPage` → `startManagementPage`. An install can call `ensureExtensionsManagementObserver` after startup. The page waits for the shared request context and loads `chrome://extensions/`. |
| Shared observer | The page enables DevTools Runtime, installs the `__dewExtChanged` binding and listens for `developerPrivate.onItemStateChanged`. Dew coalesces the resulting notifications and refreshes inventory before notifying Swift. |
| Separate-cookies workspaces | `withIsolatedManager` opens a hidden page in that workspace's request context for inventory, enable/disable and remove. The sync path serializes mirroring and closes the temporary manager when it finishes. |
| Operations and diagnostics | Shared inventory mixes `developerPrivate.getExtensionsInfo` with `management.getAll` and permission warnings. Enable, disable, uninstall and incognito settings also go through this page. Packed CRX test install uses a file drop there. The developer report and update tests run additional WebUI calls. |

[Shared implementation](../Sources/DewEngine/Internal/DewExtensions.mm) ·
[Workspace implementation](../Sources/DewEngine/Internal/DewProfileExtensions.mm) ·
[Developer report](../Sources/DewCore/Developer/DeveloperExtensionReport.swift)

## The CEF gap

CEF 8127 exposes a request context and its cache path. It has no public
Chrome-runtime API to enumerate an extension registry, subscribe to
profile extension state, read granted permissions and disable reasons,
or run the Chrome management operations from that context. The matching
Chromium implementations are browser-side, keyed to a `Profile`. Their
JS bindings require a trusted WebUI or a permitted extension context.
The Alloy probe on the release engine could load the manager URL but
lacked the management APIs and fell back to Chrome style.

Dew's existing 0035 CEF exports install from the Web Store or load
unpacked into a loaded profile without a manager page. Patch 0032 already
routes Chromium confirmation requests into Dew. Neither export provides
the registry snapshot or management operations described here.
[CEF request context](https://github.com/chromiumembedded/cef/blob/8c29be2/include/cef_request_context.h) ·
[Chromium API exposure](https://github.com/chromium/chromium/blob/158.0.8127.18/chrome/common/extensions/api/_api_features.json#L330) ·
[Dew installs](engine-cef-patches/0035-extension-installs-in-embedder.patch) ·
[Dew prompts](engine-cef-patches/0032-extension-prompts-in-embedder.patch)

## Build it in four steps

1. **Add a profile-scoped inventory and observer export.** Add a versioned
   C ABI in CEF's Chrome extension code. Resolve the exact live regular
   `Profile` by cache path on Chromium's UI thread, using the same profile
   lookup as 0035. After the extension system is ready, subscribe before
   sending the initial snapshot. Use `ExtensionRegistryObserver` for
   install, update, load, unload and uninstall. Observe `ExtensionPrefs`
   and `PermissionsManager` for disable reasons and permission changes.
   Add policy or incognito preference observations for the fields Dew reads.
   Use Chromium's `ExtensionInfoGenerator` where it supplies the existing
   row fields, and read registry, prefs and permission state for the rest.
   Export stable copied records containing ID, version, display fields,
   install source/path, state, options/home URLs, disable reasons,
   granted APIs/hosts, actual incognito eligibility and grant state, and
   warnings for any permission increase. Send coalesced invalidations
   with a subscription ID and generation. Tear down on profile shutdown,
   account switch and engine quit. Discard stale snapshots and events.
   Reject missing or off-the-record paths. Resolve the intended regular
   parent for an explicit private-page action at Dew's call site.
   [Chromium observer](https://github.com/chromium/chromium/blob/158.0.8127.18/chrome/browser/extensions/api/developer_private/developer_private_event_router.cc) ·
   [Inventory generator](https://github.com/chromium/chromium/blob/158.0.8127.18/chrome/browser/extensions/api/developer_private/extension_info_generator.cc)
2. **Expose typed operations from the same profile.** Extract or reuse
   Chrome's browser-side management checks for enable, disable, uninstall
   and incognito setting changes. Check policy, required extensions,
   supported requirements, manifest version restrictions and permission
   escalation before calling the registrar. Routine enable and mirroring
   must refuse unresolved escalation. Accept an explicit Dew approval
   bound to the profile, extension ID, version and displayed permission
   change. Revalidate on the UI thread before Chromium grants and enables.
   Uninstall follows Dew's confirmation and Chrome's policy checks.
   Incognito changes use Chromium's utility so its reload and access
   rules still run. Use 0035 for install and preserve 0032 for Chrome's
   install, runtime permission and extension-initiated uninstall prompts.
   Give every asynchronous operation one success, failure or shutdown
   completion. [Chrome management checks](https://github.com/chromium/chromium/blob/158.0.8127.18/extensions/browser/api/management/management_api.cc) ·
   [Chrome management delegate](https://github.com/chromium/chromium/blob/158.0.8127.18/chrome/browser/extensions/api/management/chrome_management_api_delegate.cc)
3. **Switch both Dew call paths behind one capability.** Use the native
   snapshot and change stream in `DewExtensions.mm`, preserving
   `DewExtensionInfo`, action/side-panel updates and Swift callbacks.
   Use the typed calls in `DewProfileExtensions.mm`, preserving its serial
   queue, scoped install and account generation. Remove the background
   browser, polling and DevTools subscription once both paths are native.
   Keep the present backend for older engines or an A/B launch opt-out.
   User-opened `dew://extensions` continues to open on demand. Move the
   developer report and test update/CRX hooks to typed on-demand calls or
   keep their WebUI temporary and close it after use. Preserve Chromium's
   validation and confirmation for CRX fixtures.
4. **Verify parity and measure.** Compare native and old snapshots after
   Store and unpacked install, restart, update, reject/accept new
   permissions, disable/enable, remove, policy denial and incognito reload.
   Exercise user-opened settings, isolated mirroring, profile teardown
   during operations and account switching. The existing `extensions`,
   `extpermissions`, `webstore` and `profiles` self-tests are starting
   points. Assert no hidden manager or persistent DevTools session appears
   during ordinary use. On the 8 GiB M3, compare the same one-tab workload
   after extension startup settles with native on/off. Record whole-tree
   physical footprint, manager PID and GPU/browser deltas. Repeat with an
   empty profile. Reported one-tab figures for Edge (253 MB) and Brave
   (281 MB) provide comparison points. Measure all three browsers with
   the same footprint method, page, idle interval and extension workload.
   [Permission-update tests](../Sources/DewApp/Testing/Engine/SelfTestExtensionPermissions.swift) ·
   [Profile and extension tests](../Sources/DewApp/Testing/Engine/SelfTestSuites.swift)
