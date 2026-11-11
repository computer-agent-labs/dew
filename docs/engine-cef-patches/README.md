# Dew's Chromium patches (CEF 156)

The release engine is CEF 156.0.15 (commit `cf671c0`, branch 8078), Chromium 156.0.8078.80.
`scripts/build-codec-cef.sh` applies every `*.patch` here, in name order, to the tree `../cef-chromium-build-156` next to
the main checkout, and the publisher checks that the release engine holds exactly this list. `pending/` holds patches
that are on main but not in the release engine yet. The 154 set is gone: its last state is in git history (before the
commit that removed `8037/`).

What the move from 154 changed, patch by patch:

| Patch | On 156 | Why |
|---|---|---|
| 0001 single-tab-browser-windows | changed | `GetOrCreateBrowser` (`browser_navigator.cc`) has a third parameter, `should_trigger_session_restore`. Same change; only the hunk's context moved. |
| 0002 no-session-restore | as on 154 | |
| 0003 permission-subscription-reentrancy | dropped | Fixed in Chromium 156 itself: `PermissionManager::OnPermissionChanged` skips a subscription without a `permission_result` (the same check), and runs the callbacks only after both loops. The `gumloop` self-test's `gum-startup-race` passes without it. |
| 0004 no-rlz | as on 154 | |
| 0005 component-path-provider | dropped | Its source, CEF `c6f60d143f` (#4291), is on branch 8078 as `afe9f1b890`: CEF's own `chrome_runtime.patch` registers the component path provider. The `drm` self-test installs Widevine without it. |
| 0007 download-danger-verdicts | as on 154 | |
| 0008 no-download-ui-without-toolbar | as on 154 | |
| 0009 page-discard-in-place | as on 154 | |
| 0010 off-the-record-of-a-profile | as on 154 | Still needed: CEF 8078's `chrome_browser_context.cc` has no equivalent. |

The ones that waited in `pending/` and joined the release engine together (2026-11-11), each fitted to 156 and applied in
name order on top of the ones before it:

| Patch | On 156 | Why |
|---|---|---|
| 0011 popups-in-page | changed | 156 includes `multi_contents_view.h` in `chrome_browser_host_impl.cc` right where the hunk adds its includes. Same added lines. |
| 0012 page-content | as on 154 | |
| 0013 extension-action-state | as on 154 | |
| 0014 extension-side-panels-in-embedder | changed | Chromium 156 folded `extension_side_panel_utils_views.cc` into `extension_side_panel_utils.cc` (namespace `extensions::side_panel_util`, organizer panel behind `ENABLE_EXTENSIONS`). The same five hooks, each first in its function as before (so before 156's new `browser_window` null checks); the active page comes from the file's own `GetActiveTab`. |
| 0016 extension-priority-lease | changed | Written for 156, but against the tree without 0013, and its two exports (`dew_extension_lease_v1`, `dew_extension_lease_state_v1`) sat in `chrome_extension_util.cc` right after 0013's. Each patch must stay reversible on its own in the full tree (`scripts/engine-source-state.py` checks them one by one), so the exports moved to a file of their own, `cef/libcef/browser/chrome/extensions/dew_extension_lease_exports.cc`, listed in `cef/BUILD.gn` just before the extensions sources. Same code. |
| 0017 extension-action-without-toolbar | as on 154 | |
| 0018 device-choosers-and-file-access-prompts | changed | 156's `chooser_bubble_ui.cc` gained `ui/views/window/dialog_delegate.h` and a `WeakDocumentPtr` line at the top of `ShowDeviceChooserDialog`: the include block and the handler check moved with them. Same added lines; the check still comes first, so extension pages (156's `ShowDeviceChooserDialogForExtension`, called from there) go to Dew too. |
| 0019 chrome-windows-without-top-ui | changed | 156's `GlobalErrorBubbleViewBase::ShowStandardBubbleView` finds the app menu button through `BrowserElementsViews` instead of the toolbar button provider. Same rule: no app menu, no bubble (it returns null, which `GlobalErrorWithStandardBubble` keeps as "no bubble"). |
| 0020 no-gaia-list-accounts | changed | 156's `TriggerListAccounts` starts with its own `kSigninAllowed` check; Dew's switch check goes before it. Same added lines. |
| 0021 cef-framework-lto-optimize | as written | Written for 156. |

`pending/` keeps only 0006 (system passkeys), ported to 156 with the switch.

Each patch is a unified diff relative to `chromium/src` (CEF's own files under `cef/`), applied with `git apply -p1`.
