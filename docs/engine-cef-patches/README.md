# Dew's Chromium patches (CEF 156)

The release engine is CEF 156.0.15 (commit `cf671c0`, branch 8078), Chromium 156.0.8078.80.
`scripts/build-codec-cef.sh` applies every `*.patch` here to the tree `../cef-chromium-build-156` next to the main
checkout, and the publisher checks that the release engine holds exactly this list. `pending/` holds patches that are on
main but not in the release engine yet. `8037/` is the 154 set as it was at the switch, for `--branch 8037` builds while
work moves over and for a rollback.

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

The pending ones, ported to 156 as well (compiled, not in any dist):

| Patch | On 156 | Why |
|---|---|---|
| 0006 webauthn-embedder-window (open) | changed | `chrome_authenticator_request_delegate_mac.{h,mm}` renamed their iCloud helpers upstream (`IsICloudKeychainConfiguredForPasskeys`), so the hunks' context moved. Same added lines. The 154 copy should take this one. |
| 0011 popups-in-page | changed | 156 includes `multi_contents_view.h` in `chrome_browser_host_impl.cc` right where the hunk adds its includes. Same added lines. Its 154 copy is in `8037/pending/`. |
| 0012 page-content | as on 154 | |

Each patch is a unified diff relative to `chromium/src` (CEF's own files under `cef/`), applied with `git apply -p1`.
