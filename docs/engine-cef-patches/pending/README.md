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

Waiting now:

- `0057-devtools-dock-in-page.patch`, an **update** of the top-level 0057 (DevTools docked in the page's own window):
  the whole of 0057, plus its keys and right-click menu. Docked DevTools sits in Dew's own window, which has no views
  host, so Chrome's two Mac paths that need one gave up. Keys DevTools passes on (⌘C, ⌘V, ⌘X, ⌘A, ⌘Z: on the Mac Blink
  leaves them to the Edit menu) now go to the inspected page's own delegate, CEF's, which offers them to Dew's keyboard
  handler for that page, then runs Chrome's, minus its forward of a page's key to DevTools (this key is DevTools' own);
  Dew sends a ⌘ key from DevTools to its menus, then to its shortcuts after a page (⌘L, ⌘T, ⌘W, as Chrome runs its
  own), and no other key (`KeyboardMonitor.handleEngineKeyEvent`). Its right-click menu borrows the inspected page's
  browser window widget for the menu's colors and element tracking, opens at the click in DevTools' view, and leaves
  out the items Dew removes from every page's menu (Search for…, Go to…: they open Chrome's own tabs), which that menu
  never passes through Dew's handler to lose. Both only while 0057's switch is on and DevTools is docked. New export
  `dew_devtools_docked_keys_v1` answers 1 (`DewEngineCore.devToolsDockedKeysAndMenu`; the DevTools dock test checks the
  docked part only with it). On the shipped 0057, docked DevTools' ⌘C / ⌘V / ⌘X, Dew's ⌘ shortcuts from it and its
  right-click do nothing, as before.
  It also adds a per-page "never dock" mark. The export `dew_devtools_own_window_v1(browser id, own)` (CEF's
  `browser_host_base.cc`, through 0009's `DewPageContents`) marks a page's WebContents or clears the mark, and
  `DevToolsWindow::Create` leaves a marked page out of 0057's docking, next to its switch: every way of opening that
  page's DevTools (Chrome's commands, right-click › Inspect) gives a window of its own, with no Dock side row, as
  Chrome's pop-up windows do, and the profile's Dock side isn't touched. Dew marks its sign-in pop-ups' pages
  (`AppEffects.presentPopup`) and clears the mark when one becomes a page; without the export
  (`DewEngineCore.devToolsInOwnWindowSupported`), ⌥⌘I and ⌥⌘J find no page over a sign-in pop-up, as on the shipped 0057.
  The E2E `ui/devtools dock: ⌥⌘I, ⌥⌘J and Inspect open a sign-in pop-up's DevTools…` skips without it.
- `0058-form-dirty-cap-and-click-fastpath.patch` (Speedometer 3.1 TodoMVC-jQuery and synthetic click fast-path;
  depends on `0051` and `0056`). Adds an adaptive cap on `0051`'s Blink `DewDirtyFormElements` / `DewDirtyForms` dirty
  set at 64 entries (scaling to `max(64, visited / 4)` over all traversed DOM nodes after a non-candidate overflow
  scan so growing grids, feeds, and text-node logs stay amortized O(1)), and caches `kDewDirtyOverflow` in
  `AutofillAgent`'s per-frame bits + MRU so large synchronous DOM bursts return in one branch
  (`dew_blink_queue_current_form_change_v2`, keeping `v1` as a wrapper). Overflow and DCL drains short-circuit on direct
  field/form hints and resolve light-DOM `<label for>` hints (checking `IsLabelable()` and `referenceTarget` hosts) via
  a single-pass first-by-ID map without calling `getElementById`. Incremental drains, focus checks, and synthetic submit
  share a unified same-TreeScope + `referenceTarget` classifier (walking enclosing implicit `<label>` ancestors without
  a depth cutoff, memoizing non-label ancestors per drain so deep wrapper trees stay linear, and verifying
  `HTMLLabelElement::Control()`), using the narrow-mode-gated `<label for>` index directly before latch (skipping
  frameless documents, lazily re-indexing scopes on re-enable/unlatch, and enabling heavy-bucket descendant tracking
  via `ContainerNode::ChildrenChanged` — which Blink also invokes for character-data edits — behind an unlikely flag
  with hysteresis drop at <= 32 neutral labels), a per-document weak-keyed mutation-invalidated read-only scope label
  cache (O(1) per-document reset with no cross-document scan or eviction cliff, invalidated per scope root only on
  `<label>` insert/remove, `for` attribute edits, or descendant child/text mutations inside a `<label>` — never on
  unrelated container edits — without `DomTreeVersion` churn or cross-frame thrashing) when latched or narrow mode
  is off, plus depth-independent duplicate-ID LCA order witnesses and removal-invalidated sibling anchors. Forms reuse
  clean `ListedElements()` caches (including `referenceTarget` forms), per-document weak-keyed live-verified positive
  witnesses (O(1) per-document reset with no 64-form eviction cliff, recorded on both clean-list and scope-batched
  exits), and a per-document negative form classification cache (bounded by live `<form>`s via `WeakMember`,
  invalidated only on classification-relevant `Element::AttributeChanged`, `ShadowRoot::ReferenceTargetChanged`, label,
  and connected child/text mutations — never on unrelated `class`/`style` writes) before running a short-circuiting
  scope pass on dirty external forms. Preserves dynamically mutated shadow-tree targets throughout the unlatched turn
  regardless of mutation order against light-DOM overflow (narrow-mode pre-load script, `DOMContentLoaded`, shadow
  control/form/label attribute writes, script-inserted shadow `<label>` elements, nested descendant child/text edits
  inside shadow `<label>` elements filtered by a per-scope connected shadow-label count behind an unlikely flag, shadow
  element ID renames and removals waking affected indexed `<label for>` buckets (demoting stale former-match labels on
  first inspection and promoting oversized buckets into heavy tracking), `ShadowRoot::ReferenceTargetChanged`
  waking newly exposed shadow controls/forms, and pre-overflow mutable `<input>` insertions), scheduling one coalesced
  candidate drain via `dew_blink_set_shadow_dirty_callback_v1` after parsing finishes without scanning untouched shadow
  roots; resolves explicit shadow `<label for>` targets via `TreeScope::HasElementWithId` in O(1) for missing IDs,
  memoized bounded (<= 8 distinct IDs per scope) unique-ID `getElementById` lookups, and one shared first-by-ID map per
  touched scope for duplicate or high-volume IDs (preserving `IsLabelable()` and `referenceTarget` checks) and accepts verified
  hint-matching labels directly on connected owned fillable controls; checks direct hints and counts light-DOM controls
  owned by untouched shadow forms; keeps `kInputSearch` controls linear. Uses keyed hash maps (`std::unordered_map`)
  for `AutofillAgent` frame state and forward/reverse token registration so frame teardown is O(1) even across large
  bursts of form-free sibling frames. On immediate and deferred latch (`dew_blink_mark_document_latched_v1`), clears
  Blink dirty/overflow/cap/label-index/known-first/reindexed/order-anchor/heavy-bucket state while keeping live-
  revalidated positive witnesses and mutation-invalidated negative/readonly caches for post-latch focus and submit
  checks. On `document.open()` (at the very end of `Document::open()`, after `DidExplicitOpen()`), frame reset
  (`dew_blink_reset_document_form_dirty_v1`), and narrow-mode disable (also invalidating pending wake bits and
  generations when switching mode to 0), clears all per-document caches in O(1), retires zero-bit frame entries, and
  advances monotonic stream generations. Also hoists `0056`'s `(event_->isTrusted() || IsA<HTMLAnchorElementBase>(node_))`
  check inline in `EventDispatcher::Dispatch` ahead of the cross-TU broken-link lookup on synthetic non-anchor clicks.
  Optional helper callback `dew_set_form_reset_callback_v1` clears deferred hidden-subframe wakes and synchronously
  rebinds installed field scripts (Document + Window listeners, rotated per-stream token + controller withdrawal,
  reused-input watchers, observer detach, card-frame withdrawal) and pending field bootstraps at the end of
  `Document::open()` without frame enumeration; no feature default changes; ten files (`event_dispatcher.cc`,
  `document.cc`, `element.cc`, `container_node.cc`, `shadow_root.cc`, `html_form_element.h`, `html_label_element.h`,
  `html_label_element.cc`, `chrome_client_impl.cc`, `autofill_agent.cc`).

On 2026-12-02: 0063 (a tab Chrome makes itself after an in-place account switch) moved to the top level, with the
official 158 engine that holds it (`4C4C44EA-5555-3144-A132-F7FB87833F9A`); its story is in
`../README.md`.

Before that, on 2026-12-01: 0059 (FedCM's account chooser in pages narrower than it) moved to the top level (the engine train's
move), with the official 158 engine that holds it (`4C4C4427-5555-3144-A100-688C28D1F99A`); its story is in
`../README.md`.

Before that, on 2026-12-01: 0057 (DevTools docked in the page's own window) moved to the top level (the engine train's move), with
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
