# Dew's patches on CEF 158 (branch 8127): the refit

The patches in this folder are Dew's Chromium/CEF patches fitted to CEF branch 8127, Chromium 158.0.8127.18, the release
engine since the move from CEF 156.0.15 (branch 8078, Chromium 156.0.8078.80). Chrome stable was 157 then, and CEF
never made a 157 branch. The 156 set is no longer kept in this tree.

Same file names as the 156 set, applied the same way (name order, `git apply -p1` from `chromium/src`, CEF's files under
`cef/`). The set is the 17 patches of the 156 release engine, plus 0022 (pending on 156), 0026 (native form signal) and
0027 (main frames at 60 Hz switched live, for High refresh rate's "When plugged in"; written for 158). `pending/0006`
(system passkeys) is the 156 copy unchanged, because it applies cleanly on top. It was not reviewed or compiled beyond
that. (It joined the release engine with 0029, 0030, 0031 and 0032 on 2026-11-19, unchanged: engine `4C4C4482`, see
`README.md`.)

The refit of the first 18 was done as a dry run and compiled in the 158 official dry-run engines (0012 needed one fix
there, below); 0026's refit came after, on the engine `CEF158-0026` (one hunk, below), and 0027 on `CEF158-0027` (UUID
`4C4C4482-…`: the 18, 0026 and 0027, the last two applied there as one combined file, so its Info.plist names them as
one entry; a release build names them apart).

## On each refit

- 0079 (extension update checks without usage data) strips fields from update_client's JSON request by name. Re-check
  an extension update-check body on the refitted engine (net-log, QUIC off) against 0079's list in
  `README.md`: a field Chromium renamed or added would go out unnoticed, since the self-test only checks
  the switch.

## 158.0.3 to 158.0.7 (Chromium 158.0.8127.18 to .108), 2026-12-08

A security-only bump: CEF `89004482` (158.0.7, `origin/8127`), whose `CHROMIUM_BUILD_COMPATIBILITY.txt` pins
`refs/tags/158.0.8127.108`, with the same 69 patches and none added. CEF `8c29be2..8900448` is four commits: the Chromium
roll to .89 and .108, two test fixes, and patch refreshes (line numbers, and a Windows-only occlusion fix in
`views_widget`). Nothing in `libcef/` or `include/` changed, so Dew's engine code and the stock dist's headers are the
same.

Checked the way the first refit was (below): a mirror tree of the 121 Chromium files the patches touch, at each tag, plus
all of CEF at each commit, CEF's own patches applied first. All 69 apply on the .18 tree as they are. On the .108 tree, 66
applied as they were; 0058 failed only because 0056 had (it applies unchanged once 0056 is refitted). The refitted set
applies in order on .108, and `scripts/engine-source-state.py --official` passes on the full mirror tree (the replay and
the file-level account, no warning). 17 of the 121 files changed upstream; each change was read against the patches on
it. 75 headers the patched files include changed; none removed or changed anything the patches' added lines use, apart
from `MediaKeys::createSession` and `MediaKeySession` (0056, below).

| Patch | On .108 | Why |
|---|---|---|
| 0039 slim-hidden-chrome-windows | **refitted** (context) | `omnibox_controller.cc` gained `base/functional/callback_helpers.h` right after the include 0039 adds its own before. Only the include hunk's context changed. Upstream's new popup-state subscription in the constructor works with no providers (`provider_types = 0`). |
| 0056 zero-js-subframe-bootstrap | **refitted** | A use-after-free fix (`MediaKeySession::OnSessionKeysChange`) dropped `ScriptState*` from `MediaKeys::createSession` and builds the session from MediaKeys' `ExecutionContext`, failing when that context is destroyed. The hook keeps upstream's construction (`execution_context`) and wraps it as before; Dew's own code reaches its main-world `ScriptState` itself, so it never used the removed argument. |
| the other 67 | applied clean | 0058 needed 0056 first. Line offsets only elsewhere. |

Upstream changes read against patches that still apply clean: 0018 (`chrome_file_system_access_permission_context.cc`:
`.git` write block-list widened, case-insensitive block paths; the dialog hook is unchanged), 0019 (`browser_view.cc`:
omnibox popup reshown after fullscreen, Mac), 0034 (the chooser's event handler is a weak pointer and a request finished
during `RunBluetoothChooser` returns early; 0034's wait is unchanged), 0039 (`location_bar_view.cc`: an AI Mode chip
font set only when the page action view exists, which 0039's empty list leaves out), 0055/0059 (FedCM's close button now
closes in a posted task, and popup close/resize guard against `this` being deleted; 0059's room is still released in
`CloseWidget`), 0076 (service workers wait for network restrictions before starting; shared workers drop the
CacheStorage side-data writer for opaque origins; the UA hooks are unchanged), 0016 (`extensions/browser/BUILD.gn` list
grew elsewhere), 0051/0058 (Blink pickers return null when not shown, an attribute-storage UAF fix, pointer-event
retargeting).

- 0079: `components/update_client/`, `chrome/browser/extensions/updater/` and `extensions/browser/updater/` are
  byte-identical between the tags, so no update-check field was added or renamed.
- Storage and sign-ins (R2): nothing in `components/os_crypt`, `net/cookies`, `net/extras/sqlite`,
  `components/cookie_config`, `chrome/browser/profiles`, `components/signin`, `components/prefs`, `sql/` or
  `components/webdata` changed, and the major stays 158, so `Engine.json`'s guard is unaffected. Changed and worth a
  look on the first engine: IndexedDB blob key ordering within a transaction, DOM storage accepting upper-case namespace
  ids, one directory database per first-party default file-system bucket, extension installs moved with `rename()` only
  (no copy fallback), and macOS's network-service sandbox now refusing to create symlinks (feature
  `MacSandboxAllowNetworkSymlinkCreation` turns it back). `kExtensionDebuggerStrictPolicyRestrictions` is now off by
  default: it only decides how enterprise-policy blocked hosts stop `chrome.debugger`, and Dew sets no such policy.
- 0030 is still needed: CEF's `CefBrowserHostBase::Find` is unchanged and still passes five arguments.
- The stock `cef_binary_158.0.7+g8900448+chromium-158.0.8127.108_macosarm64` is marked stable on CEF's CDN (no `_beta`
  file), and its top level holds only `public_engine.KEPT` names plus `Debug`, which `build-codec-cef.sh` leaves out.
- Built as the 73-patch official engine together with 0058's update and 0083–0086 (see `README.md`).

## How it was checked

- Sources: CEF `origin/8127` at `8c29be240` (2026-11-12). Its `CHROMIUM_BUILD_COMPATIBILITY.txt` pins
  `refs/tags/158.0.8127.18`. The Chromium files came from that tag, one by one, and the 156 baseline from
  `156.0.8078.80` with CEF `cf671c0`.
- For each version, a small tree held only the 30 Chromium files the patches touch, plus all of CEF. CEF's own patches
  (`cef/patch/patch.cfg`, in order) were applied to those files first, as `automate-git.py` does. Four CEF patches touch
  them: `chrome_runtime`, `chrome_runtime_views`, `chrome_browser_browser` and `signin_allowed_4276`.
- Sanity check: all 18 current patches (and 0006) apply cleanly on the 156 tree, so the mirror tree is faithful.
- On the 158 tree, the patches were applied in name order. Each failure was refitted by hand against the 156→158 change
  of that code.
- The final set applies cleanly in order on a fresh 158 tree. In the full tree, each patch reverses on its own (the
  check `scripts/engine-source-state.py` makes).
- API check: every identifier in the added lines was looked up in the 158 versions of the headers the patches include,
  and of the patched files and their headers (141 files). None that the 156 versions had is gone. Then every removed
  156 line of those headers that names an identifier used by the patches was read by hand.
- Not done: no compile. A refit can still fail to build where a signature changed in a header the patches don't include
  directly.

## Per patch

Counts (the first 18): 13 apply cleanly, 5 refitted, 0 no longer needed, 0 blocked. 0026 refitted; 0027 written for 158.

| Patch | On 158 | What changed and why |
|---|---|---|
| 0001 single-tab-browser-windows | applied clean | Still needed. 158's navigator renames `WindowOpenDisposition` values (`kCurrentTab`, ...) and adds window.open split tabs (`kWindowOpenSplitTab`) and always-on-top popups (`TYPE_FLOATING`). The patch uses none of the renamed names. With single-tab windows a window.open split lands in a new one-tab Browser, so `AddToNewSplit` is skipped (active tab == new tab), the same as a split request on 156. |
| 0002 no-session-restore | applied clean | 158 keeps a closing tab's sessionStorage for windows it may restore (`ShouldDeleteSessionStorageOnTabClosing`). That doesn't touch `ShouldTrackBrowser`, where the switch returns first. |
| 0004 no-rlz | applied clean | The RLZ block is unchanged. |
| 0007 download-danger-verdicts | applied clean | `download_manager_delegate_impl.cc` is unchanged in CEF 8127. `DownloadItem`'s calls (`IsDangerous`, `ValidateDangerousDownload`, `GetGuid`, ...) are unchanged. |
| 0008 no-download-ui-without-toolbar | **refitted** | 158 hides the downloads button behind a new interface, `DownloadButton` (`chrome/browser/ui/views/toolbar/download_button.h`), which is not a `views::View`: no `IsDrawn()`, no `GetColorProvider()`, and `IsShowing()` is only `GetVisible()`. The started-animation check now asks for the button's view through `PinnedToolbarActions::GetBubbleAnchor(kActionShowDownloads).GetIfView()` (the button itself, or the overflow button) and returns when that view isn't drawn or the button's screen bounds are empty. The bubble-anchor hunk applied unchanged (`views::BubbleAnchor` is the same in 158). |
| 0009 page-discard-in-place | applied clean | `tab_lifecycle_unit.cc` is unchanged. `browser_host_base.cc` changed only elsewhere (new `Send*Event` input functions, `HandleFindReply()` lost its arguments). |
| 0010 off-the-record-of-a-profile | applied clean | `chrome_browser_context.{cc,h}` are unchanged. `context.cc` changed only in `CefDoMessageLoopWork` (see 0022), not in `ValidateCachePath`. Still needed: 8127 has no off-the-record-of-a-profile of its own. |
| 0011 popups-in-page | applied clean | `chrome_browser_host_impl.cc` changed only in the moved `SendTouchEvent` and `kCurrentTab`. |
| 0012 page-content | refitted (at build) | Applies clean, but 158 made `optimization_guide::AIPageContentError` a struct with a `message` field: the log line reads `result.error().message.c_str()` (found by the 158 official build, 15 Nov). |
| 0013 extension-action-state | applied clean | `chrome_extension_util.cc` is unchanged in 8127. |
| 0014 extension-side-panels-in-embedder | applied clean | `extension_side_panel_utils.cc` only moved an include (`organizer_panel_utils.h` to `ui/tabs/organizer`). `cef/BUILD.gn` changed elsewhere. |
| 0016 extension-priority-lease | **refitted** | Chromium 158 renamed the priority voting system: `chrome/browser/performance_manager/execution_context_priority/` became `.../priority/`, `components/performance_manager/public/execution_context_priority/` became `.../public/priority/`, and the namespace `performance_manager::execution_context_priority` became `performance_manager::priority`. So the voter moved to `chrome/browser/performance_manager/priority/dew_extension_lease_voter.{cc,h}`, with the new namespace, header guard and `priority_voting_system.h` path. The unused `execution_context.h` include was dropped, as upstream did in its own voter. `BUILD.gn` and `chrome_browser_main_extra_parts_performance_manager.cc` were fitted to 158's one-line lists and its `voting_system->AddPriorityVoter<performance_manager::priority::...>()` form. The voter API is the same (`PriorityVoter::InitializeOnGraph/TearDownOnGraph`, `VotingChannel::SetVote(worker_node, Vote(priority, reason))`, `WorkerNodeObserver`). A vote's context is now a node variant (`FrameNode`, `WorkerNode`, `PageNode`, `ProcessNode`), and a `const WorkerNode*` converts to it. One semantic change to know: 158 adds a `ProcessPriorityAggregator` that casts the highest vote of a process's frames and workers onto the process. A leased worker still lifts its renderer to user-blocking, and the lowest-priority votes for the other workers still lift nothing. The extension-side files (`dew_extension_lease.{cc,h}`, `message_service.cc`, `event_router.cc`, the CEF exports) are unchanged. |
| 0017 extension-action-without-toolbar | applied clean | 158 reworks `action.openPopup`'s window lookup (early returns, and a `WindowController` may have no `BrowserWindowInterface`). Dew's hook runs before that code, and `DewPopupPage` already turns a null `GetBrowserWindowInterface()` into `kNoActiveWindowFound`. `GetLastActiveBrowserWithProfile`, `TabListInterface` and `HasPopupOnActiveTab` are unchanged. |
| 0018 device-choosers-and-file-access-prompts | **refitted** | (1) `ShowFileSystemAccessRestrictedDirectoryDialogOnUIThread` takes a new `AccessTrigger access_trigger` and passes it to `ShowFileSystemAccessRestrictedDirectoryDialog`. Same added block before it; the question to the app is unchanged (the trigger isn't sent). (2) `FileSystemAccessPermissionRequestManager` is no longer `WebContentsUserData`. It is tab user data (`DECLARE_USER_DATA`, `From(TabInterface*)`, `FromWebContents()`), and on a discard (`OnDiscardContents`) it clears its requests and observes the new contents. Its include block grew, so the refit places the includes and the `DewFileAccessQuestion`/`DewFileAccessAnswer` block after 158's new includes. Because a discard can now drop the request the app is answering, and `OnPermissionDialogResult()` dereferences `current_request_` after a non-fatal `CHECK`, the app's answer is applied only while that same request is current on the same contents (`current_request_.get() == request && web_contents() == contents`). Page discard in place (0009) makes this reachable. Unchanged: `permission_prompt.{cc,h}` and the chooser hook in `chooser_bubble_ui.cc`, which still comes first in `ShowDeviceChooserDialog`, before 158's new fullscreen handling. |
| 0019 chrome-windows-without-top-ui | **refitted** | (1) `GlobalErrorBubbleViewBase::ShowStandardBubbleView` no longer goes through `BrowserElementsViews`. It asks `BrowserView::toolbar_button_provider()->GetAppMenuControl()->GetAnchor()`, and highlights the app menu when there is an anchor. Same rule: no anchor, no bubble (`return nullptr` before the bubble is made). (2) 158 replaced `TYPE_PICTURE_IN_PICTURE` with `TYPE_FLOATING`, which also covers always-on-top popups (window.open `alwaysOnTop` with window-management permission, new in 158's navigator). `IsDocumentPictureInPicture()` tells them apart. `cef::HidesTopUI` now hides top UI for floating popups like any popup, and still not for document picture-in-picture windows. On 156 those were outside the switch's list, and they still are. `chrome_browser_delegate.cc` already includes `desktop_browser_window_capabilities.h` in 8127. The other hunks (status bubble, `SupportsWindowFeature`, `browser_view.cc`, layout, `browser_frame_view_mac.mm`, `window_feature_controller.cc`) applied unchanged. |
| 0020 no-gaia-list-accounts | applied clean | Still needed. 158 adds `kSkipListAccountsWithoutGaiaCookies`, which skips /ListAccounts only when there are no Gaia cookies. With Google signed in on the web, the request still goes out without the patch. |
| 0021 cef-framework-lto-optimize | applied clean | `//build/config/compiler:thinlto_optimize_default` and `:thinlto_optimize_max` still exist, and `//chrome` uses the same swap. |
| 0022 external-message-pump-returns-when-idle | **refitted** | CEF 8127 fixed idle-work starvation in its own pump (`7dd6b9061`, #4332): "Run idle work whenever no immediate work remains, even if a future delayed task is pending. This allows next-idle callbacks to run and unblocks autofill suggestion acceptance." 0022 replaces `DirectRunWork` and had the same starvation: with only delayed work left it scheduled the next call without running the idle work. The refit runs `DoIdleWork()` once whenever no immediate work is left, then (with delayed work) asks the client for a call when the first delayed task is due, then returns. The rest is as before: immediate work back to back for up to the time slice, `Quit()` ends a run, and nothing is scheduled when the slice ends with immediate work left. Also in 8127: `CefDoMessageLoopWork()` now goes through `CefMainRunner::DoMessageLoopWork()`, still one `RunLoop::RunUntilIdle()`, but its first call takes an app keep-alive (#4353). So the "RunUntilIdle quits from the idle work" reasoning still holds. |
| 0026 native-form-signal | **refitted** (built) | Hunks 1–4 (two includes, the signal code and its export `dew_native_form_signal_v1`, the DOMContentLoaded wake) apply unchanged. Chromium 158 changed Blink's call into autofill to `DidChangeFormRelatedElementDynamically(WebFormRelatedChangeType, std::optional<FormControlType> form_control_type, base::FunctionRef<WebElement()> get_element)`, instead of `(const WebElement&, WebFormRelatedChangeType)`: Blink passes `FormControlTypeForAutofill()` for a form control and nullopt otherwise, and makes the element only on request. The refit keeps the same rule (a form, any `<input>`, a `<select>`; not `kHide`; only while the signal is on), told from the cheap argument: `IsDewFormSignalControlType(type)` (`kInputButton`…`kInputWeek`, `kSelectOne`, `kSelectMultiple`) replaces `IsDewFormSignalElement`, and only a non-control calls `get_element()` to check for a `WebFormElement`. Still ahead of Chrome's own filters. No header changes. Built into `CEF158-0026` (UUID `4C4C44C8-…`): one object recompiled, 0 warnings; `nm` shows the one new export. v2 (2026-11-21, replaced in place, same name): written for 158 on the same hook, no refit; adds the narrow mode (frames wake only once latched by a candidate field), `AutofillAgent::Reset()` clears the latch and `OnDestruct()` the frame's entry, and two exports (`dew_native_form_signal_v2`, `_v2_stats`); v1's export keeps its meaning (broad). Applies to the stock 158 file; over v1 it neither applies nor reverse-applies, so a tree holding v1 reverses v1 first. |
| 0027 main-frame-60hz-live-switch | **new** (built) | One file, `cc/scheduler/scheduler_state_machine.cc`, no header: a process-wide `std::atomic<bool>` and the export `dew_main_frame_full_rate_v1(int)`. While set, `SchedulerStateMachine::MainFrameThrottledInterval()` returns zero (as it does for a page asking for a high frame rate), so `ThrottleMainFrameTo60Hz` stops holding that renderer's main frames to 60 Hz; the feature stays on, because its interval is only worked out when vsync changes. Unset: Chrome's behaviour. 158 also reads the feature in `cc/trees/proxy_main.cc` (urgent commits), left as is. Built into `CEF158-0027`: `nm` shows the export. |

## Riskiest refit

0022, because it changes every pump turn on the main thread. The idle work now runs on every turn that ends with only
delayed work, as CEF 8127's own pump does, where the 156 version of 0022 skipped it. That is a correctness fix (#4332),
but 0022's measured savings were taken without it: re-measure the pump (PumpStats, idle CPU) on the 158 engine.

Next riskiest: 0018's answer guard, the only refit that adds logic of its own. Hand-test a file-access question while
the page is discarded in place (0009).

## Dew code that touches CEF APIs changed between 8078 and 8127

`include/` changes from `cf671c0` to `8127` are additive (API version 15800), apart from comments. Dew's
`Sources/DewEngine` and `Sources/Helper` compile unchanged. Changes they take:

0. `Sources/DewEngine/Internal/DewEngineCore.mm` `OnBeforeCommandLineProcessing` — CEF 8127 turns Chromium 157's
   `AperitifHelpers` off by writing `--disable-features` before it calls the app, and Dew's own list replaced CEF's, so
   children launched from helper apps Dew doesn't build and no page loaded. Dew's switches now add to CEF's own (a
   change that landed before the move).
1. `Sources/DewEngine/Internal/DewBrowser.mm` `onRenderProcessTerminated:` — new `TS_EVICTED_FOR_MEMORY` (value 6,
   after `TS_INTEGRITY_FAILURE`). CEF sends it for `base::TERMINATION_STATUS_EVICTED_FOR_MEMORY` whatever API version
   the client asks for (`browser_contents_delegate.cc`). Dew's `names[]` has six entries, so the log shows `status-6`,
   and the page is marked crashed (`_isCrashed`). Done with the move: `"evicted-for-memory"` is name 6, and a hidden
   page whose renderer is evicted is treated like a page freed in place (it reloads when shown) instead of a crash.
2. `Sources/DewEngine/Internal/DewClient.{h,mm}` `OnPreKeyEvent` / `OnKeyEvent` — `CefKeyboardHandler` is deprecated in
   favour of `CefInputHandler` (`GetInputHandler()` on `CefClient`, `OnPreKeyboardEvent` / `OnKeyboardEvent` with a
   platform-independent `CefKeyboardInputEvent` and `CefInputEventContext{focus_on_editable_field, os_event}`). 8127
   still calls the old handler after the new one, so nothing breaks. Change later: move the shortcuts to
   `CefInputHandler` before CEF drops the old one. The new `OnPreMouseEvent` / `OnPreGestureEvent` are there if Dew
   wants mouse back/forward or swipe gestures before the page sees them.
3. `Sources/DewEngine/Internal/DewMessagePump.mm` and `DewEngineCore.mm` (`OnScheduleMessagePumpWork`,
   `CefDoMessageLoopWork`) — the documented contract is stricter now. `CefDoMessageLoopWork()` must be called at least
   about every 33 ms even without a callback, a scheduled delay means "after the delay or after the app's maximum
   interval, whichever is shorter", and the call must not recurse. Dew already does all three: the `kWatchdogMs = 1000 / 30`
   bound, delays past it clamped in `PumpScheduleWork`, and nested turns deferred. No change needed.
4. Shutdown (`DewEngineCore.mm` quit path) — since #4353 the first `CefDoMessageLoopWork()` takes an app keep-alive
   (`KeepAliveOrigin::APP_CONTROLLER`), released in `CefShutdown`. Closing the last Chrome `Browser` no longer starts
   Chromium's own shutdown of renderers. Dew closes every browser and then calls `CefShutdown` itself, so no change is
   needed, but the quit timings logged next to `CefShutdown` may move.
5. Key and mouse enums (`KEYEVENT_*`, `EVENTFLAG_*`, `MBT_*`) moved from `cef_types.h` to the new
   `cef_types_input.h`, which `cef_types.h` includes, with the same names. Dew's uses (`KEYEVENT_RAWKEYDOWN`,
   `KEYEVENT_KEYUP`, `KEYEVENT_CHAR`, `EVENTFLAG_NONE`) are unaffected.
6. The patches' exports that Dew looks up with dlsym keep their names and signatures. The JSON questions of 0018 keep
   their schema. No change in `DewBrowser`/`DewEngineCore` lookups.

Tooling, changed with the move: `scripts/build-codec-cef.sh` builds branch 8127 (CEF version, commit `8c29be2`, tree
`cef-chromium-build-158`, this folder's patches); the 156 set and its `--branch 8078` build are no longer kept in this
tree.
`scripts/bootstrap-cef.sh` names CEF 158 and takes the CDN's `_beta` file while CEF hasn't marked 158.0.3 stable.
