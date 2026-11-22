# 0026 native form signal: coverage map

The call sites below are Blink 156's. On 158 Blink's `DidChangeFormRelatedElementDynamically` takes the control's
`form_control_type` and a lazy `get_element`; how the refit handles that is in `../REFIT.md` (row 0026).

Read from Chromium 156.0.8078.80 (`fb096c00`, sparse clone of the tag) and CEF `cf671c0` (branch 8078). Dew side: design B
(`FieldDetector.swift`, `PasswordsPageScript.swift`, `AutofillPageScript.swift`, and their two DOM test files). The map itself was read, not run. The patch was later built
into the measurement engine E26 (release engine + 0026), where the `cmd/passwords (0026 native signal)` E2Es pass.

## Verdict

**Not dry, with two narrow keepers.** Blink's signal covers every case where B finds a field because a form, an `<input>`
or a `<select>` was added, moved, re-associated or taken away, in the top frame and in sub-frames. Two cases are not
covered, because B finds them at the page's next `childList` change of any kind and Blink says nothing for them:

1. **Type flip**: an `<input>` that becomes `type=password` (no box added). No signal at all.
2. **Login shown later**: a hidden sign-in made visible by style, class or `hidden`, with only unrelated churn after it.
   Blink has `kHide` (a field losing its box) but no "shown".

Both keep a narrow observer (K1, K2 below). One more gap is closed inside the patch, not by Blink's signal:

3. **Fields drawn by the page's own DOMContentLoaded handlers.** Blink is silent until `HasFinishedParsing()`, which only
   turns true after every DOMContentLoaded handler has run (`document.cc:8040` sets `kInDOMContentLoaded`, `:8067`
   `kFinishedParsing`). Dew's scans run in Dew's DOMContentLoaded listener, which comes first (added at document start);
   B's observer, attached there too, sees what the page's handlers draw after it. An earlier reading, "the hook's silence before
   parsing ends loses nothing", is wrong for this window. The patch posts one wake from
   `AutofillAgent::DidDispatchDOMContentLoadedEvent`, which runs after `kFinishedParsing` (`FrameLoader::FinishedParsing`,
   `frame_loader.cc:476-481`, under `ScriptForbiddenScope`).

Everything else is covered. Chrome's own agent throttles (100 ms) and filters, but the patch hooks ahead of both.

## Blink 156: every call site of `DidChangeFormRelatedElementDynamically`

All of them go through `Document::DidChangeFormRelatedElementDynamically` (`document.cc:9181`), which returns early unless
the document has a frame, a page, `HasFinishedParsing()` and an attached frame. Then
`ChromeClientImpl::DidChangeFormRelatedElementDynamically` (`chrome_client_impl.cc:1286`) calls the frame's
`WebAutofillClient`, if there is one.

| Type | Call site | Fires when |
|---|---|---|
| `kAdd` | `ListedElement::InsertedInto` (`listed_element.cc:184-187`) | A listed element (input, select, textarea, button, fieldset, output, object, form-associated custom element) is inserted into a connected tree **and has no form owner** after `ResetFormOwner`. Shadow-including: `isConnected()` is true inside shadow roots. |
| `kAdd` | `HTMLFormElement::InsertedInto` (`html_form_element.cc:493-497`) | A `<form>` is inserted into a connected tree. |
| `kReassociate` | `ListedElement::DidChangeForm` (`listed_element.cc:291-296`), from `SetForm` | A listed element's form owner changes to a connected form and was not set by the parser: a field inserted into an existing form (via `InsertedInto` → `ResetFormOwner` → `SetForm`), moved between forms, or given a `form=` attribute. Not when the owner stays the same. |
| `kRemove` | `ListedElement::RemovedFrom` (`listed_element.cc:246-250`) | A listed element is removed from a connected tree (form owner or not; every listed element of a removed subtree). |
| `kRemove` | `HTMLFormElement::RemovedFrom` (`html_form_element.cc:556-560`) | A `<form>` is removed from a connected tree. |
| `kHide` | `Node::FocusabilityLost` (`node.cc:1703-1707`), for forms and form controls only | `AttachLayoutTree` leaves no layout object (`html_form_element.cc:1154-1158`, `html_form_control_element.cc:129-133`), `DetachLayoutTree` not for a reattach (`:1161-1165`, `:136-140`), or the style stops being focusable (`layout_object.cc:3519-3523`). Fires during style / layout, not at the DOM change. |

Notes that matter for the map:

- A whole sub-tree built detached and then inserted (`innerHTML` of a form, a framework mounting a form) gives **only the
  form's `kAdd`**: its fields joined the form while it was detached (no event, the form wasn't connected), and on
  connection `SetForm` sees the same owner and returns early. The patch therefore counts `<form>` elements.
- A field moved inside the same form gives `kRemove` (`RemovedFrom` resets the owner to none) then `kReassociate`.
  `moveBefore()` (state-preserving atomic move) still runs `InsertedInto` / `RemovedFrom` (`container_node.cc:1415`), so it
  signals too.
- Insertion runs under `ScriptForbiddenScope` (`ContainerNode::NotifyNodeInsertedInternal`, `container_node.cc:1399`;
  `NotifyNodeRemoved`, `:1427`). Nothing may call V8 there.
- No call site for a type change (`HTMLInputElement` only reports `JavaScriptSetValue`, `PasswordFieldReset` and
  `DidEndEditingOnTextField` to the chrome client), and none for "shown" (a layout object appearing). The full list of
  `WebAutofillClient` methods (`web_autofill_client.h:56-146`) has nothing else that fires on either.

## Who the client is in a CEF frame, and what Chrome's agent does with it

- CEF's Chrome runtime renderer client calls Chrome's: `ChromeContentRendererClientCef::RenderFrameCreated`
  (`libcef/renderer/chrome/chrome_content_renderer_client_cef.cc:42-65`) ends with
  `ChromeContentRendererClient::RenderFrameCreated`, which creates `PasswordAutofillAgent`, `PasswordGenerationAgent` and
  `AutofillAgent` for every frame (`chrome_content_renderer_client.cc:753-761`; fenced frames too, `kFencedFramesAPIChanges`
  is on by default in 156's `runtime_enabled_features.json5`). The `AutofillAgent` constructor calls
  `render_frame->GetWebFrame()->SetAutofillClient(this)` (`autofill_agent.cc:513`). Nothing else in `chrome/renderer`,
  `components/autofill` or CEF 8078 calls `SetAutofillClient`, and no CEF patch touches the agent. So **Chrome's
  `AutofillAgent` is the client in every Dew frame, and the patch hooks there.**
- `AutofillAgent::DidChangeFormRelatedElementDynamically` (`autofill_agent.cc:2024-2081`) filters, then throttles:
  - drops everything before its own DOMContentLoaded (`is_dom_content_loaded_`);
  - drops `kRemove` unless `kAutofillReplaceFormElementObserver` is on;
  - keeps only forms and "autofillable" controls (`form_util::IsAutofillableElement`: text-like inputs, password,
    `select-one`, `textarea`, date / month; **not** checkbox, radio, hidden, button, `select-multiple`); `kHide` also
    keeps `input type=hidden`;
  - `kAdd` / `kReassociate` → `ExtractFormsAndNotifyPasswordAutofillAgent` (`:1944-1965`): a `OneShotTimer` of
    `kFormsSeenThrottle = 100 ms` (`autofill_agent.h:89`). A throttle, not a debounce: the first change starts it, every
    change while it runs is dropped, and the extraction at its end sees them all;
  - `kRemove` / `kHide` → `form_tracker_->ElementDisappeared`, no timer.
- So hooking after Chrome's filter would lose checkboxes (one DOM test needs them), `select-multiple`, removals and
  everything before Chrome's DOMContentLoaded. The patch hooks **at the top of the method**, before all of it, and leaves
  Chrome's own handling unchanged.

## What B's watch reacts to today

`FieldDetector` (`watch`, lines 783-838): one `MutationObserver` on `document.documentElement`, `{childList: true,
subtree: true}`, attached at DOMContentLoaded. No attributes, no character data. A frame running the login script never
rests (its `eager()` is always true), so every `childList` record batch goes to both subscribers at once.
`PasswordsSystem.userScripts` registers the address / card script only beside the login one, so in the app the watch
never rests; the "address / card script alone" path exists only in the DOM tests.

| Script | On a change it… | Native signal |
|---|---|---|
| Login, `changed()` (`PasswordsPageScript.swift:327-340`) | (a) a watched field no longer connected → `capture()` (save) and forget it; (b) nothing watched and some `input[type=password]` exists → `firstLoginPassword()` (visible ones, a non-login box re-checked at most every 2 s) → `watch()` + `fields` message. Reacts to **any** `childList` change. | (a) `kRemove` of the field or its form, but the eager rule keeps the observer while a field is watched (eager), so the timing is today's. (b) covered when the change adds/moves a form, input or select; **not** when the password box became one by a type flip or became visible by style, and the next change is unrelated (K1, K2). |
| Address / card, `changed(records)` (`AutofillPageScript.swift:416-430`) | An added `INPUT` / `SELECT`, or an added element holding one (moves too) → `scheduleScan()` (400 ms, re-armed by each change) → `announceCardFields`. (Null tick after a rest: any input/select on the page → scan; only in a frame without the login script.) | Covered: any `<input>` (checkbox included), `<select>`, or a `<form>` holding them. Inputs inside a detached-built sub-tree with no form give their own `kAdd`; with a form, the form's `kAdd`. |
| Both, at DOMContentLoaded | `scanFirst` / `announceCardFields` (unchanged by 0026). | Not needed; the patch adds one wake after the page's DOMContentLoaded handlers (gap 3). |

Event listeners (focusin, pointerdown, submit, click, keydown, input, pagehide, message, scroll, resize, visibilitychange)
are not part of the watch and stay as they are.

## Every case in the two DOM test files

"Static" = fields in the loaded HTML: found by the DOMContentLoaded scan or by focus / submit / click, no watch involved.

### `PasswordsPageScriptDOMTests.swift`

| Test | What it needs | Covered by |
|---|---|---|
| `testFieldsFocusTypingAndSubmit` | static, focus, input, submit | not the watch |
| `testDispatchFillsOnlyWithTheRightTokenAndOrigin` | static, dispatch | not the watch |
| `testPointerDownOnAFieldShowsTheList` | pointerdown | not the watch |
| `testKeyboardOnlyWhileTheListShows` | keydown | not the watch |
| `testSyntheticKeysAreIgnored` | keydown | not the watch |
| `testTwoStepUsernameAndSameOriginFrames` | sub-frame (srcdoc), initial discovery in the sub-frame, focus, offset relay | each frame has its own document and agent; DOMContentLoaded scan per frame. Not the watch |
| `testTwoStepFirstStepShowsTheList` | focus, submit | not the watch |
| `testFormlessFirstStepReportsTheUsernameOnClick` | click | not the watch |
| `testSignUpOffersNoListAndSavesTheNewPassword` | static, submit | not the watch |
| `testChangePasswordSavesTheNewPassword` | static, submit | not the watch |
| `testNewsletterAndSecurityCodeGetNoList` | static, focus | not the watch |
| `testLoginFormsWithSignUpWordsFillThePassword` | static, focus, fill | not the watch |
| `testLocalizedUsernameLabels` | static | not the watch |
| `testOtherFormsButtonDoesNotRecordAUsername` | click | not the watch |
| `testALoginDrawnAfterLoadIsFoundWithNoInteraction` | late login, no interaction (`innerHTML` of a form into `#app`) | `kAdd` (form) |
| `testALoginDrawnWhileThePageKeepsChangingIsFound` | late login during churn | `kAdd` (form); the churn (`span`s) gives nothing, which is the point |
| `testATwoStepSwapAtTheSameCountFindsThePassword` | `replaceChild` of the email box with a password box in a connected form | `kReassociate` (new box) + `kRemove` (old) |
| `testATypeFlipAndALoginShownLaterAreFoundAtTheNextChange`, part 1 | `type` text → password, then an unrelated `span` | **not covered** → K1 |
| same, part 2 | `display:none` → `block`, then unrelated `i`s every 100 ms | **not covered** → K2 |
| `testAFormTakenAwayAfterTypingIsSavedAtOnce` | form taken away after typing, < 50 ms | kept eager observer (a field is watched); `kRemove` too |
| `testABusyPageWithoutFieldsPaysForOneWatch` | counts B's observer calls (`__moBuilt == 1`, calls ≈ changes) | old path only. On the 0026 engine the idle frame builds no page-wide observer and makes no call, so its E2E twin must assert that instead |
| `testBothScriptsInEitherOrderFindLateFields` | late login, both orders | `kAdd` (form) |
| `testAStepFocusedWhileTheWatchRestsIsSavedAtOnceWhenTakenAway` | focused step taken away, < 50 ms | focus → watched → eager observer; `kRemove` too |
| `testALateSignInRightAfterAChangeIsFoundAtOnce` | late login < 50 ms after drawing | `kAdd` (form); the wake is the next task |
| `testASignInShownAndHiddenWithin100msStillLightsTheKeyButton` | login present for 30 ms, never focused | `kAdd` → wake runs before the 30 ms timer (assumes no long task in between). Accepted limit: the wake is a task, not B's microtask, so a sign-in drawn and taken away before it runs (a task queued ahead of it) is missed where B saw it |
| `testASelfFilledFormTakenAwayWithin100msStillAsksToSave` | page fills and removes within 30 ms | `kAdd` → wake → `watch()` makes the script eager → observer attached before the removal; the `kRemove` wake is a second chance if it was attached after it (the watched fields keep their values) |
| `testASelfFilledSignInTakenAwayInAMicrotaskIsSavedByDesignBButIsTheNativePathsAcceptedMiss` | page fills a sign-in and takes it away in a microtask of the same task | **not covered: an accepted miss**. B saves it (its observer's microtask runs before the removal); the wake is a posted task and runs after it. Pinned as design B saves, native doesn't. Closed only by an engine change (the wake as a microtask), which flips the test |
| `testASelfFilledSignInTakenAwayByAZeroDelayTimerIsSavedByDesignBButIsTheNativePathsAcceptedMiss` | page fills a sign-in and takes it away on `setTimeout(remove, 0)`, or on a page timer already due, before the wake | **not covered: an accepted miss**. B saves it; the wake is a posted task, and Blink doesn't promise it runs before a page timer that is due. Pinned as design B saves, native doesn't (the stand-in's wake runs after the page's timer: the worst case). On real engines with 0026 (one E2E run each) the wake ran first and both variants were saved; Blink doesn't promise that order. Closed by the same engine change |

### `AutofillPageScriptDOMTests.swift`

| Test | What it needs | Covered by |
|---|---|---|
| `testDeclaredFieldsFocusAndFill` | static, focus, fill | not the watch |
| `testFillsNeedTheRightTokenAndOrigin` | dispatch | not the watch |
| `testGuessedFieldsSplitNamesAndSkipCardFields` | static | not the watch |
| `testLoginAndSmallFormsAreNotAddressForms` | static | not the watch |
| `testSubmitReportsTheAddressOnce` | submit | not the watch |
| `testTwoAddressesFillOnlyTheFocusedOne` | focus, fill | not the watch |
| `testCardFormFocusFillAndSubmit` | static | not the watch |
| `testCardExpiryInOneLongField` | static | not the watch |
| `testCardFieldAloneInASubFrame` | sub-frame, initial discovery | DOMContentLoaded scan in the sub-frame |
| `testCardFrameAnnouncesItsFieldsAndTakesAFill` | sub-frame, initial discovery, fill | DOMContentLoaded scan in the sub-frame |
| `testPageGlobalsNeverSeeAMessage` | static | not the watch |
| `testTheShopPageNeverSeesAPaymentFramesFill` | sub-frame relay | not the watch |
| `testCardFieldsDrawnLateInAFrameAreAnnounced` | inputs drawn late in a sub-frame (no form) during churn | `kAdd` per input, in the sub-frame's own agent |
| `testHiddenCardFieldsAreAnnouncedWhenAFieldIsAddedLater` | hidden card fields shown, then a **checkbox** added to the form | `kReassociate` (checkbox). Needs the patch's own filter: Chrome's drops checkboxes |
| `testCardFieldsMovedIntoViewAreAnnounced` | card fields moved from a hidden div to a shown one | `kRemove` + `kAdd` |
| `testCardFieldsAreReportedWhileThePageKeepsChanging` | `innerHTML` into an existing form, then churn | `kReassociate` per input |
| `testAPageWithAFieldAndPlainChangesScansAtMostOnceAChange` | plain changes beside a search box: ≤ 5 scans | no signal for plain changes: 0 scans (passes) |
| `testCardFieldsShownAfterADueScanAreStillReported` | checkbox added, `span`, card inputs added hidden, shown 300 ms later | `kReassociate` (checkbox), `kAdd` (inputs); the script's 400 ms scan still runs after the show |

### Cases from the plan not in the tests

| Case | Covered by |
|---|---|
| Initial discovery (fields in the HTML) | unchanged DOMContentLoaded scans |
| Fields drawn by the page's DOMContentLoaded handlers | **not by Blink** (gap 3); the patch's DOMContentLoaded wake |
| Fields drawn by defer scripts / during parsing | DOMContentLoaded scans (as B: its observer starts there too) |
| Login drawn after load, no interaction | `kAdd` (form) / `kAdd` (form-less inputs) |
| Password field added into an existing form after load | `kReassociate` |
| Field moved between forms, or `form=` set | `kReassociate` (B sees no `childList` for `form=`; the signal is a small gain) |
| Form taken away after typing | eager observer (kept); `kRemove` |
| Sub-frames, same- and cross-origin | each frame's own agent; cross-origin frames in their own renderer get the same `AutofillAgent` |
| Fenced frames | agent created (`kFencedFramesAPIChanges` on) |
| Fields inside shadow roots | Blink signals (shadow-including `isConnected`), B's observer doesn't see them; the scripts' `querySelector` doesn't either. A wasted wake, no loss |
| `document.open()` / `write()` rewrite after load | silent until the new parse ends; `FrameLoader::FinishedParsing` then posts the DOMContentLoaded wake again. Read, not tested |
| About:blank frames filled by script | the initial empty document counts as parsed; read, not tested |

## Narrow keepers for the uncovered cases

- **K1 (type flip).** While the login script watches nothing, in a frame with the native path: one `MutationObserver`
  registered on each `<input>` with `{attributes: true, attributeFilter: ['type']}`, no `subtree`. It calls the login
  script's `changed()` at the flip itself (B waits for the next `childList` change). Inputs drawn later are registered
  at the engine's wake for them (Blink signals every added input), or from the eager observer's records. Not a
  `subtree` registration on `documentElement`: a subtree registration of any type makes Blink put a transient
  registration on every child removed anywhere in the document (`MutationObserverRegistration::
  ObservedSubtreeNodeWillDetach`, `Node::NotifyMutationObserversNodeWillDetach`), so the first K1 (on E26) cost
  Speedometer what the page-wide `childList` observer did (44.37 with it, 44.43 with the switch off, 44.11 on the
  release engine). Left: once any attribute observer is registered, Blink
  walks the ancestors for every attribute change in the document (no records unless it's an input's `type`). An
  engine-only alternative is a hunk in `HTMLInputElement::UpdateType` that calls
  `Document::DidChangeFormRelatedElementDynamically(kReassociate)` when a box becomes a password box. It is left out of
  this draft because it would also make Chrome's own agent re-extract forms, so Chrome's own behaviour changes, even with
  the signal off.
- **K2 (login shown later).** Keep today's eager `childList` observer while the frame has any `input[type=password]`
  (watched or not: hidden, not a login yet, e.g. a card's security code box) or a watched field. Only an unwatched box
  needs it (B's rescan-at-the-next-change can find nothing else); a watched one keeps it under the eager rule anyway. So
  a page with a hidden sign-in dialog keeps the observer for its life, with no saving there. Pages with no password box
  (Speedometer) never attach it.
- The address / card script needs no keeper in the app. Its hidden-then-shown fields are found only when an input or
  select is added, both in B with the login script running and natively. Its "rest, then rescan at the next change" path
  exists only without the login script, which the app never registers.

## Script-side changes (the plan as drafted, with what changed)

1. **Helper** (`Sources/Helper/helper_app.mm`): in the renderer, look up `dew_native_form_signal_v1` in the CEF
   framework binary itself (not `RTLD_DEFAULT`, and not the first framework image: in a helper the framework's
   `libcef_sandbox.dylib` comes first). Call it with 1 while a page in the renderer runs or ran Dew's field scripts and
   with 0 once all such pages are gone (another password manager is the default). Expose a read-only
   `window.dew.nativeFormSignal = 1` in each main world before the user scripts, only when the call answered 1.
2. **`FieldDetector`**: take `NATIVE = window.dew && window.dew.nativeFormSignal === 1` at document start. Add
   `engineWake` to the frozen `__dewFields`. It ticks every subscriber once with an "engine" marker (not `null`: it
   means a form, input or select changed), attached or not: the observer may have been attached after the change. With `NATIVE`, `watch()` attaches the `childList` observer only while some subscriber is eager,
   and drops it when none is. Today's rest logic stays on the old path.
3. **Login script**: with `NATIVE`, `eager()` is true while a field is watched or while K2's condition holds. Call
   the handle's `wake()` after `watch(c)` so the observer attaches at once. Add K1.
4. **Address / card script**: the engine marker means the same as a record batch with an added input or select:
   `scheduleScan()`.
5. **Tests**: the two DOM test files stay on the old path (a WKWebView has no `dew.nativeFormSignal`). Add DOM tests that
   fake `dew.nativeFormSignal = 1` and call `__dewFields.engineWake()` by hand for the new script paths. Add CEF
   E2Es on the 0026 engine: assert the native path is active (`nativeFormSignal`, an engine-wake count), then a late
   login with no interaction, a password box added into an existing form, a type flip and a login shown later (built as
   "shown, then unrelated churn"), a form taken away after typing, a sub-frame, and a login drawn by a DOMContentLoaded
   handler.

## 0026 v2: the field gate in Blink (app side)

0026 v2 was chosen for speed (about +0.6 on Speedometer 3.1 on both M2 and M4, half of what turning the field scripts
off gains). v2 replaces this patch in the engine; the patch file and the release engine come
with the engine plan, not with the app. In a frame not latched, Blink wakes only for a candidate field: a password box
added or re-associated, a field re-associated or a form added holding one, or a form-less field added with an
autocomplete token; the scan after DOMContentLoaded wakes only for one too. A candidate latches the frame for its
document, and from then on it wakes as v1. A frame that never shows one (a to-do list) gets no wake at all.

- **The helper** (`Sources/Helper/helper_app.mm`) looks up `dew_native_form_signal_v2` beside v1's and, when the
  engine has it, switches with `v2(2)` (narrow) by name, or `v2(1)` (v1's broad filter) under the measurement switch
  `DEW_ENGINE_FORM_SIGNAL=v1`. It never relies on what an engine's v1 export means. v2 answers 2; any other answer turns
  it off and falls back to v1's switch. An engine without v2 gets v1's call exactly as before. `window.dew.nativeFormSignal`
  stays 1 either way, so the scripts need no change: under narrow only frames that never showed a candidate go without
  wakes (the two losses below).
- **Diagnostics**: the renderer's `dew.nfs` report adds `; signal v2 narrow: calls N, candidates N, wakes N, latched N`
  (`dew_native_form_signal_v2_stats`; the source of truth for what a renderer uses, logged only when its part before
  the counters changes); `debugInfo` has `nativeFormSignalV2` and `formSignal` (`v1` / `v2`: what the renderers are
  asked for); the engine log has `engine: form signal v2 (DEW_ENGINE_FORM_SIGNAL=…; engine exports dew_native_form_signal_v2)`.
- **The two losses, accepted**, in frames that never latched, pinned by E2Es in the `cmd`
  suite that run on every 0026 engine and expect the loss only under narrow (v1 finds both):
  1. `passwords (0026 v2 loss): a box with no form and no autocomplete hint …`: a form-less, hint-less box added after
     load, then made a password box and never clicked. No wake, so K1 never watches it: no key button, and no "Save
     password?" for it, until it's clicked or focused.
  2. `passwords (0026 v2 loss): card boxes with no form and no autocomplete hint …`: card fields drawn late with no form
     and no hint (named only by `name` / placeholder). Never announced (`cardFrame`) in that document, since only a scan
     announces and none runs; a person's click on one still offers the saved card for that field.
- `passwords (0026 v2 narrow): …` checks what narrow is for: no wake at DOMContentLoaded, for a to-do list, a search-only
  form or a form of a hidden box and a checkbox; then a sign-in wakes and latches the frame, and a stray checkbox there
  wakes it again.
