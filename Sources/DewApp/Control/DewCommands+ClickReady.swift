import AppKit
import DewCore

/// What `dew click` checks before it presses.
/// A page shows a control before it takes clicks: openai.com's shop draws Add to cart grayed out until its cart has
/// loaded, and a press then does nothing while the click said it clicked. So a named target (`@n`, a selector, `text=`)
/// is found once and held, and pressed only once it's actionable: still in the page, shown, not disabled, on top where
/// the press lands, and still. The page is watched for that in short slices (`readySliceMs`), each one call that comes
/// back with what it saw: one call can't wait long (the engine ends a DevTools call after 20 s), and each answer shows
/// the page is still answering (`InputProgress.answerBy`). A point (`x,y`) is pressed where it is, unless a gate judged
/// what's there: then that's held and looked at again as a named target is (`heldPoint`).
extension DewCommands {
  /// `gateFacts(el)`: what a gate judges a target by (Dew Agent's, in Dew's own build), the same for the gate's look and
  /// the click's checks before it presses (`ClickExpectation`), so a page that swaps what's there meanwhile is caught by
  /// the same rule that judged it. Needs `pageHelpers`.
  static let gateFacts = #"""
    const gateFacts = (el) => {
      // A card field by whole words of its name, id, placeholder or label (cardNumber, cc_num, CVC2, Expires), joined to
      // others or not (creditcard_number, card_numberfield), so "account number" and "accession number" aren't one.
      const paymentAutocomplete = /^cc-/i;
      const paymentWords = /(?:^| )(?:[a-z0-9]*(?:(?<!score)card num|(?<!a)cc num|security code)|(?:card (?:no|code|verification)|cc (?:no|exp|csc|cvv|cvc)|csc|cvn|exp (?:date|month|year|mm|yy))\d*(?= |$))|^mm yy$/;
      // The same in a name with its words joined (txtcardnumber, inputccnum, cardexpiry), where "accnumber",
      // "scorecardnumber" and "idcardno" aren't one either.
      const paymentToken = /^(?:credit|debit|payment|bank|new|my)?card(?:number|num|no)|(?<!score)cardnum|(?<!score|^id)cardno(?![a-z])|(?<!a)ccnum|^cc(?:no|exp)|cvv|cvc|csc\d*$|(?<!i)csc(?:code|field)|securitycode|expir|(?:^|card|cc)exp(?:date|month|year|mm|yy)/;
      const normalizePaymentText = value => String(value || '').replace(/([a-z0-9])([A-Z])/g, '$1 $2')
        .replace(/[^a-z0-9]+/gi, ' ').toLowerCase().trim().replace(/\s+/g, ' ');
      const paymentInput = e => {
        const type = (e.getAttribute('type') || 'text').trim().toLowerCase();
        // Hidden and collapsed card inputs count too: a saved-card checkout folds its new-card fields away.
        if (/^(?:checkbox|radio|submit|button|reset|image|file)$/.test(type)) return false;
        const autocomplete = (e.getAttribute('autocomplete') || '').split(/\s+/).some(token => paymentAutocomplete.test(token));
        return autocomplete || [e.name, e.id, e.placeholder, e.getAttribute('aria-label')].some(field => {
          const text = normalizePaymentText(field);
          return paymentWords.test(text) || text.split(' ').some(token => paymentToken.test(token));
        });
      };
      const payment = [...document.querySelectorAll('input, iframe')].some(e => e.tagName === 'IFRAME'
        ? /stripe|braintree|adyen|checkout\.com|paypal|squareup|klarna|recurly|chargebee|paddle/i.test(e.src || '')
        : paymentInput(e));
      if (!el) return { payment };
      // A label stands for its control (a click on it, or on its words, activates that: a file input behind "Upload a
      // photo").
      // Inside a label, its control, unless a control of its own inside the label was hit (the browser doesn't pass a
      // click on that to the label's; a role alone doesn't make one). Anywhere else, the nearest control.
      const label = el.closest ? el.closest('label') : null;
      const own = el.closest ? el.closest('button, a[href], input, select, textarea') : null;
      const forwarded = el.tagName === 'LABEL' ? el.control : label && label.control && !(own && label.contains(own)) ? label.control : null;
      const control = forwarded
        || (el.closest && el.closest('button, a[href], input, select, textarea, [role="button"], [role="link"], [role="menuitem"]')) || el;
      // The `type` property: a button with no type, or one the browser doesn't know, is a submit button.
      const isSubmit = (e) => (e.tagName === 'BUTTON' && e.type === 'submit') || (e.tagName === 'INPUT' && /^(submit|image)$/i.test(e.type));
      const sendsTo = (form, button) => (button && button.getAttribute('formaction') ? button.formAction : form.action) || null;
      const role = roleOf(control) || control.tagName.toLowerCase();
      const link = el.closest ? el.closest('a[href]') : null;
      return {
        download: !!(link && link.hasAttribute('download')), file: control.tagName === 'INPUT' && control.type === 'file',
        role, name: clip(nameOf(control, role) || '', 200),
        type: control.tagName === 'INPUT' || control.tagName === 'BUTTON' ? (control.type || (control.tagName === 'INPUT' ? 'text' : 'submit')) : null,
        autocomplete: control.getAttribute ? control.getAttribute('autocomplete') : null, payment,
        form: control.form ? [[...document.forms].indexOf(control.form), control.form.id || '', control.form.getAttribute('action') || ''].join('|') : null,
        search: !!(control.closest && control.closest('search, [role="search" i]'))
          || !!(control.form && control.form.matches('[role="search" i]')),
        // A submit button sends to its own formaction only when it has one (`formAction` reads as the page's address
        // otherwise); Enter or a typed submit sends with the form's default button (the first submit button, one tied
        // to the form by `form=` included), by the same rule.
        leads: link ? link.href : (control.form && isSubmit(control)) ? sendsTo(control.form, control) : null,
        submits: control.form ? sendsTo(control.form, [...control.form.elements].find(isSubmit) || null) : null,
        frame: (() => {
          if (!(control.tagName === 'IFRAME' || control.tagName === 'FRAME')) return null;
          try { if (control.contentDocument) return null; } catch (e) {}
          try { return new URL(control.src, location.href).href; } catch (e) { return null; }
        })(),
      };
    };
    """#

  /// What Dew Agent's gate judged for this click: the click presses only what's still that.
  struct ClickExpectation: Sendable {
    var print: String
    var pin: String
    var sameNode: Bool
    /// The gate also pinned the contents of this form. Run its check in the same world, after hover.
    var checksForm = false
    /// Approval may expire while waiting for the button to become actionable.
    var mayPress: (@MainActor @Sendable () -> Bool)?
  }

  /// Set around a click Dew Agent's gate judged.
  @TaskLocal static var clickExpectation: ClickExpectation?

  /// A drag's: what the gate judged where it's let go.
  @TaskLocal static var dropExpectation: ClickExpectation?

  /// Set around a fill or typing a gate judged: whether the text may go in the field that has it now, by the gate's own
  /// rule (nil: it may; else why not). `find` is the field in Dew's world, nil for what has the focus. What was named can
  /// put the focus elsewhere (a box round a field, a label, one that names its field, a frame, a page's own handler).
  typealias TypingJudge = @MainActor @Sendable (_ browser: any BrowserHandle, _ find: String?) async -> String?
  @TaskLocal static var typingJudge: TypingJudge?

  /// Set around a drag a gate judged: whether it may be let go on something that wasn't at its end when it began, by the
  /// gate's own rule (nil: it may; else why not).
  @TaskLocal static var dropJudge: TypingJudge?

  /// What a click did, for Dew Agent's step: filled by `click` while it runs.
  final class ClickReport: @unchecked Sendable {
    var pressed = 0
    var picked = false
  }

  @TaskLocal static var clickReport: ClickReport?

  /// How long one look at the page may wait in the page for a change before it answers.
  static let readySliceMs = 1000
  /// How late the look that finds a target ready may answer: its last frame's wait, on a page that's slow to draw.
  static let lateAnswerGrace: TimeInterval = 1

  /// A named target, found, held and actionable: where to press, its name, and what was waited for.
  struct ReadyTarget {
    var x: Double
    var y: Double
    var label: String
    var ariaDisabled: Bool
    var waited: TimeInterval
    var waitedFor: String?
    /// Where the held node is kept in Dew's world for this click (`self.__dewClick[key]`).
    var key: String
  }

  /// `target` (a ref, a selector, `text=`) once it's actionable, by `progress.readyBy`; refused with what stopped it.
  func actionablePoint(of target: String, in browser: any BrowserHandle, page: TabSummary, progress: InputProgress) async throws -> ReadyTarget {
    let key = "c" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12).lowercased()
    progress.clickKey = key
    let deadline = progress.readyBy ?? Date().addingTimeInterval(Self.pageAnswersWithin)
    let ref = target.hasPrefix("@") ? Int(target.dropFirst()) : nil
    if target.hasPrefix("@"), ref == nil || ref! <= 0 { throw Failure("\(target) isn't a ref: refs are @1, @2… from dew snapshot", code: 2) }
    let expect = Self.clickExpectation
    var first = true
    while true {
      try Task.checkCancellation()
      let budget = first ? 0 : max(0, min(Self.readySliceMs, Int(deadline.timeIntervalSinceNow * 1000)))
      // The first look finds the target as well (a page-wide search for text=): it gets the usual time to answer.
      progress.answerBy = first ? Date().addingTimeInterval(Self.pageAnswersWithin) : Date().addingTimeInterval(Double(budget) / 1000 + 1)
      let answer: [String: Any]
      do {
        answer = try await evaluateInDewWorld(browser, Self.readyScript(key: key, first: first, budgetMs: budget, ref: ref, target: target, expect: expect))
          as? [String: Any] ?? [:]
      } catch where !first && !(error is CancellationError) {
        // The document went while the page looked (a navigation): what was held went with it. Anything else is the
        // error it is.
        let held = "(() => !!(self.__dewClick && self.__dewClick[\(Self.jsString(key))]))()"
        guard (try? await evaluateInDewWorld(browser, held)) as? Bool != true else { throw error }
        if let ref { _ = try await refPoint(ref, page: page, browser: browser) }
        throw Failure("\(target) wasn't clicked: the page navigated while waiting, so nothing was pressed")
      }
      progress.answerBy = Date().addingTimeInterval(Self.pageAnswersWithin)
      // Discarded once the command has given up (a late answer acts on nothing).
      try Task.checkCancellation()
      if let next = (answer["next"] as? NSNumber)?.intValue { Self.refs.saw(next: next) }
      first = false
      let name = answer["name"] as? String ?? target
      if answer["ok"] as? Bool == true, let x = (answer["x"] as? NSNumber)?.doubleValue, let y = (answer["y"] as? NSNumber)?.doubleValue,
         x.isFinite, y.isFinite, abs(x) <= 1e9, abs(y) <= 1e9 {
        // An answer that came after the time was up (a page slow to answer its last look) is too late to act on.
        guard Date() <= deadline.addingTimeInterval(Self.lateAnswerGrace) else {
          throw Failure("\(name) was ready only after the time ran out, so nothing was pressed", code: progress.timeoutGiven ? 6 : 1)
        }
        return ReadyTarget(x: x, y: y, label: name, ariaDisabled: answer["ariaDisabled"] as? Bool ?? false,
                           waited: ((answer["waitedMs"] as? NSNumber)?.doubleValue ?? 0) / 1000,
                           waitedFor: answer["waitedFor"] as? String, key: key)
      }
      if let final = answer["final"] as? String {
        if let ref, final == "ref" || final == "navigated" {
          // `DewRefCheck` says why (another document, gone); a ref that checks out now was replaced meanwhile.
          _ = try await refPoint(ref, page: page, browser: browser)
          throw Failure("stale ref: \(target) changed while waiting, so nothing was pressed (\(DewRefCheck.again(tab: Self.tabArgument(page))))")
        }
        switch final {
        case "missing": throw Failure("nothing on the page matches \(target)")
        case "navigated": throw Failure("\(target) wasn't clicked: the page navigated while waiting, so nothing was pressed")
        case "changed": throw Failure("\(target) changed while waiting, so nothing was pressed")
        default: throw Failure("\(target) can't be clicked (\(final)), so nothing was pressed")
        }
      }
      guard Date() < deadline else {
        throw Self.notReady(name, why: answer["why"] as? String, cover: answer["cover"] as? String,
                            waited: ((answer["waitedMs"] as? NSNumber)?.doubleValue ?? 0) / 1000,
                            stillLoading: progress.timeoutGiven && browser.state.isLoading)
      }
    }
  }

  /// What's at a point (`x,y`) now, held as a named target is, for the same last look before a press (`pressCheck`).
  /// `named`: the point was found by a name, and what a gate judged by that name is held.
  func heldPoint(_ point: (x: Double, y: Double, label: String), named: ClickExpectation? = nil, in browser: any BrowserHandle,
                 progress: InputProgress) async throws -> ReadyTarget {
    let key = "c" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12).lowercased()
    progress.clickKey = key
    _ = try await evaluateInDewWorld(browser, named.map { Self.holdJudgedScript(key: key, pin: $0.pin, x: point.x, y: point.y) }
                                                ?? Self.holdAtPointScript(key: key, x: point.x, y: point.y))
    return ReadyTarget(x: point.x, y: point.y, label: point.label, ariaDisabled: false, waited: 0, waitedFor: nil, key: key)
  }

  /// What stopped a target that never became actionable. Exit 6 when the command's own `--timeout` ran out while the page
  /// was still loading (as `--settled` does), else 1.
  static func notReady(_ name: String, why: String?, cover: String?, waited: TimeInterval, stillLoading: Bool) -> Failure {
    let after = "waited \(String(format: "%.1f", waited)) s"
    let text: String
    switch why {
    case "disabled":
      text = "\(name) is disabled, so nothing was pressed (\(after)). The page may want something picked or filled in first: dew snapshot shows it."
    case "covered": text = "\(name) is covered by \(cover ?? "something"), so nothing was pressed (\(after)): dew snapshot shows what's on top"
    case "moving": text = "\(name) kept moving, so nothing was pressed (\(after))"
    case "gone": text = "\(name) is gone from the page, so nothing was pressed (\(after))"
    default: text = "\(name) is hidden now, so nothing was pressed (\(after))"
    }
    return Failure(text, code: stillLoading ? 6 : 1)
  }

  /// `pressCheck`'s answer when the page gave no reading of a ref's node: nothing is pressed.
  static let unreadRef = "unread ref"

  /// The last look before a press (after the pointer has moved, which can open a menu or draw a cover): the held node is
  /// still there, not disabled, still what Dew Agent's gate judged, and a press at the point lands on it, not on a control
  /// of its own that came inside it. Nil: press.
  /// `ref`: the target was `@ref`, which must still read as it did when it was given (`DewRefReadings`), else this throws
  /// saying `nothing` (what wasn't pressed).
  func pressCheck(_ ready: ReadyTarget, ref: Int?, page: TabSummary, nothing: String, in browser: any BrowserHandle) async throws -> String? {
    let answer = try await evaluateInDewWorld(browser, Self.pressCheckScript(key: ready.key, x: ready.x, y: ready.y, expect: Self.clickExpectation))
      as? [String: Any]
    if let why = answer?["why"] as? String { return why }
    if let ref {
      guard let document = answer?["doc"] as? String, let reading = answer?["reading"] as? [String: Any] else { return Self.unreadRef }
      let now = DewRefReading(role: reading["role"] as? String ?? "", name: reading["name"] as? String ?? "")
      if let refusal = refReadings.check(ref, key: Self.readingsKey(page.id, document: document), now: now, tab: Self.tabArgument(page),
                                         nothing: nothing) {
        throw Failure(refusal)
      }
    }
    return nil
  }

  /// Notes what a click might change, just before it presses (in Dew's world: a field's value never leaves it).
  func noteBeforePress(_ ready: ReadyTarget, in browser: any BrowserHandle) async {
    _ = try? await evaluateInDewWorld(browser, Self.stateScript(key: ready.key, note: true))
  }

  /// Whether nothing a click could change has changed since `noteBeforePress`: the address, the scroll, the focus, and the
  /// held control's checked state, value and pick. Nil when the page can't say.
  func unchangedSincePress(_ key: String, in browser: any BrowserHandle) async -> Bool? {
    (try? await evaluateInDewWorld(browser, Self.stateScript(key: key, note: false))) as? Bool
  }

  /// Lets go of what a click held in the page.
  func releaseClick(_ key: String, in browser: any BrowserHandle) async {
    _ = try? await evaluateInDewWorld(browser, "(() => { const S = self.__dewClick; if (S) delete S[\(Self.jsString(key))]; return 1; })()")
  }

  // MARK: Page scripts

  /// The control a node stands for, and whether the browser disables it: the control itself (a label's own), never a
  /// disabled box round a link; or anything `inert`.
  static let readyHelpers = #"""
    const controlOf = e => (e.tagName === 'LABEL' && e.control) || (e.closest ? e.closest('button, input, select, textarea, option, optgroup') : null);
    const switchedOff = e => { const c = controlOf(e); return !!(c && c.matches(':disabled')) || !!(e.closest && e.closest('[inert]')); };
    const markedOff = e => { const c = controlOf(e) || e; return (c.getAttribute && c.getAttribute('aria-disabled') === 'true') || !!(e.closest && e.closest('[aria-disabled="true"]')); };
    // The name a click says it clicked: never what a field holds (it may be a secret); a field goes by its label.
    const clickName = el => {
      const field = el.tagName === 'TEXTAREA' || (el.tagName === 'INPUT' && !['button', 'submit', 'reset'].includes((el.type || '').toLowerCase()));
      const labels = el.labels ? [...el.labels].map(l => labelText(l, el)).join(' ') : '';
      return Array.from(String(el.getAttribute('aria-label') || (field ? labels : textOf(el) || el.value) || el.tagName)
        .replace(/\s+/g, ' ').trim()).slice(0, 60).join('');
    };
    // A control of its own inside `el` that a press at `hit` acts on (a Delete button in a row); not a text field, which a
    // press only focuses.
    const PRESSED = 'a[href], button, summary, option, input[type=submit], input[type=image], input[type=button], input[type=reset], '
      + 'input[type=file], input[type=checkbox], input[type=radio], [role=button], [role=link], [role=checkbox], [role=radio], '
      + '[role=switch], [role=tab], [role=menuitem], [role=option]';
    const innerControl = (hit, el) => {
      const c = hit && hit.closest ? hit.closest(PRESSED) : null;
      return c && c !== el && composedContains(el, c) ? c : null;
    };
    // What a click on `found` reaches and where it may land: a label stands for its control when that's a checkbox, a
    // radio or drawn; a checkbox or radio the page draws itself is clicked where it shows (`standIns`).
    const reach = found => {
      const drawnBox = e => { const b = e.getBoundingClientRect(); return sized(b) && (!e.checkVisibility || e.checkVisibility({ opacityProperty: true, visibilityProperty: true })); };
      const ctl = found.tagName === 'LABEL' ? found.control : null;
      const el = ctl && (checkable(ctl) || drawnBox(ctl)) ? ctl : found;
      if (!checkable(el)) return { el, targets: [el] };
      return { el, targets: unseen(el, styleOf(el), el.getBoundingClientRect()) ? standIns(el) : [el, ...standIns(el).filter(t => t !== el)] };
    };
    // Whether `el` is actionable now: `{x, y, box}` where a press lands on it, else `{why, cover}`.
    const actionable = found => {
      let el = found;
      if (switchedOff(el)) return { why: 'disabled' };
      const reached = reach(el), targets = reached.targets;
      el = reached.el;
      let off = frameOffset(el);
      if (!off) return { why: 'gone' };
      let cover = null, shown = false;
      for (const target of targets) {
        let r = target.getBoundingClientRect();
        // Into view first, as a person would scroll to it (a box with no size too: its middle is where it's clicked).
        const x = r.left + off.x, y = r.top + off.y;
        if (x < 0 || y < 0 || x + r.width > innerWidth || y + r.height > innerHeight) {
          target.scrollIntoView({ block: 'center', inline: 'center', behavior: 'instant' });
          off = frameOffset(el) || off;
          r = target.getBoundingClientRect();
        }
        if (!sized(r)) {
          // A link with no box of its own whose picture is positioned out of it still takes the click at its middle.
          const cx = off.x + r.left + r.width / 2, cy = off.y + r.top + r.height / 2;
          if (landsOn(deepHit(cx, cy), target)) return { x: cx, y: cy, box: [cx, cy, 0, 0].join() };
          continue;
        }
        // A checkbox or radio's stand-ins are what shows of it (`standIns` decided); anything else must show itself.
        if (!checkable(el) && !shownBox(target)) continue;
        shown = true;
        const at = hitPoint(el, target, off.x, off.y, viewportClip());
        if (at.x !== undefined) return { x: at.x, y: at.y, box: [r.left + off.x, r.top + off.y, r.width, r.height].join() };
        if (!cover && at.cover) cover = at.cover.hit;
      }
      return shown ? { why: 'covered', cover: describe(cover) } : { why: 'hidden' };
    };
    """#

  /// One look at the target (`actionablePoint`): it finds and holds the node on the first look, then waits in the page
  /// up to `budgetMs` for it to be actionable, looking again on each DOM change, frame (while it moves or is covered) or
  /// 100 ms; then, once more a frame later, that its box hasn't moved. Always answers (a script that throws reads as the
  /// page failing): `{ok, x, y, name, ariaDisabled, waitedMs, waitedFor}`, `{final}` (can't go on: missing, ref,
  /// changed, navigated) or `{why, cover, waitedMs}`.
  static func readyScript(key: String, first: Bool, budgetMs: Int, ref: Int?, target: String, expect: ClickExpectation?) -> String {
    let find = ref.map { n in
      "(() => { const R = self.__dew; if (!R || !R.spans.some(s => \(n) >= s[0] && \(n) < s[1])) return null; const w = R.refs.get(\(n)); return w ? w.deref() : null; })()"
    } ?? finder(for: target)
    let expectJS = expect.map { "{ print: \(jsString($0.print)), pin: \(jsString($0.pin)), sameNode: \($0.sameNode) }" } ?? "null"
    return #"""
    (async (key, first, budget, expect, isRef) => {
      \#(pageHelpers)
      \#(gateFacts)
      \#(readyHelpers)
      const S = self.__dewClick || (self.__dewClick = {});
      const now = () => performance.now(), t0 = now();
      const next = self.__dew ? self.__dew.next : null;
      const find = () => { try { return (\#(find)); } catch (e) { return null; } };
      const judged = el => !expect || JSON.stringify(gateFacts(el)) === expect.print;
      let P = S[key];
      if (first) {
        // What Dew Agent's gate judged starts as the node it looked at: gone (another document, or let go) is a change.
        let el = null;
        if (expect) {
          const w = self.__dewGate && self.__dewGate.get(expect.pin);
          el = w ? w.deref() : null;
          if (!el || !el.isConnected) return { final: 'changed', next };
        } else el = find();
        if (!el) return { final: isRef ? 'ref' : 'missing', next };
        if (!judged(el)) return { final: 'changed', next };
        P = S[key] = { el, since: t0, why: null, cover: null };
      } else if (!P) return { final: 'navigated', next };
      // The held node, or (a selector or text= whose node the page replaced) the one there now, if it's still what was
      // judged. A ref, or the node the person was asked about, is that node or nothing.
      const look = () => {
        if (!P.el.isConnected || !frameOffset(P.el)) {
          if (isRef) return { final: 'ref' };
          if (expect && expect.sameNode) return { final: 'changed' };
          const again = find();
          if (!again || again === P.el) return { why: 'gone' };
          if (!judged(again)) return { final: 'changed' };
          P.el = again;
        }
        return actionable(P.el);
      };
      const wait = (until, mutations, frames) => new Promise(done => {
        let over = false;
        const watchers = [], timers = [];
        let frame = 0;
        const end = () => { if (over) return; over = true; watchers.forEach(o => o.disconnect()); timers.forEach(clearTimeout); if (frame) cancelAnimationFrame(frame); done(); };
        if (mutations) {
          const roots = new Set([document, P.el.ownerDocument]);
          const root = P.el.getRootNode && P.el.getRootNode();
          if (root && root.nodeType === 11) roots.add(root);
          for (const r of roots) { const o = new MutationObserver(end); o.observe(r, { attributes: true, childList: true, subtree: true }); watchers.push(o); }
        }
        if (frames) frame = requestAnimationFrame(end);
        timers.push(setTimeout(end, 100), setTimeout(end, Math.max(0, until - now())));
      });
      const name = () => clickName(P.el);
      const end = t0 + budget;
      for (;;) {
        const a = look();
        if (a.final) return { final: a.final, next, name: name() };
        if (a.x !== undefined) {
          // Still, and the same node, a frame (or a tick, when frames are held) later: a box sliding in, or one drawn
          // again in its place, would take the press somewhere else.
          const held = P.el;
          await wait(now() + 100, false, true);
          const b = look();
          if (b.final) return { final: b.final, next, name: name() };
          if (b.x !== undefined && b.box === a.box && P.el === held) {
            P.x = b.x; P.y = b.y;
            P.inner = innerControl(deepHit(b.x, b.y), P.el);
            return { ok: true, x: b.x, y: b.y, name: name(), ariaDisabled: markedOff(P.el), waitedMs: Math.round(now() - P.since), waitedFor: P.why, next };
          }
          P.why = 'moving'; P.cover = null;
        } else { P.why = a.why; P.cover = a.cover || null; }
        if (now() >= end) return { why: P.why, cover: P.cover, waitedMs: Math.round(now() - P.since), next, name: name() };
        await wait(end, true, P.why === 'moving' || P.why === 'covered');
      }
    })(\#(jsString(key)), \#(first), \#(budgetMs), \#(expectJS), \#(ref != nil))
    """#
  }

  /// The last look before a press: `{why}` (why not), or `{doc, reading}`: what the held node reads as now, the way the
  /// snapshot lists it (`readingOf`), in the document that has it.
  static func pressCheckScript(key: String, x: Double, y: Double, expect: ClickExpectation?) -> String {
    let expectJS = expect.map { "{ print: \(jsString($0.print)), pin: \(jsString($0.pin)), sameNode: \($0.sameNode), checksForm: \($0.checksForm) }" } ?? "null"
    return #"""
    ((key, x, y, expect) => {
      \#(pageHelpers)
      \#(gateFacts)
      \#(readyHelpers)
      const P = self.__dewClick && self.__dewClick[key];
      if (!P || !P.el.isConnected || !frameOffset(P.el)) return { why: 'it went from the page' };
      if (switchedOff(P.el)) return { why: 'it was disabled' };
      if (expect && JSON.stringify(gateFacts(P.el)) !== expect.print) return { why: 'it changed into something else' };
      const hit = deepHit(x, y);
      const { el } = reach(P.el);
      if (!landsOn(hit, el) && !(P.over && P.over === hit)) return { why: 'covered by ' + describe(hit) };
      if (expect) {
        if (expect.checksForm && self.__dewGate?.get(expect.pin)?.matchesForm?.(P.el, hit) !== true) {
          return { why: 'the form changed' };
        }
        // At a point, what was judged is what's there, not the box round it; and the very node, when the person was asked.
        const pinned = P.point && self.__dewGate && self.__dewGate.get(expect.pin);
        if (P.point && (!pinned || (expect.sameNode && pinned.deref() !== P.el) || JSON.stringify(gateFacts(hit)) !== expect.print)) {
          return { why: 'it changed into something else' };
        }
        const inner = innerControl(hit, P.el);
        if (inner && inner !== P.inner) return { why: describe(inner) + ' came under the pointer' };
      }
      const held = P.el;
      return { doc: self.__dew ? self.__dew.doc : null, reading: ((el) => \#(readingOf))(held) };
    })(\#(jsString(key)), \#(x), \#(y), \#(expectJS))
    """#
  }

  /// Holds what's at a point (`x,y`) as a ref or selector target is held (`self.__dewClick[key]`).
  static func holdAtPointScript(key: String, x: Double, y: Double) -> String {
    #"""
    ((key, x, y) => {
      \#(pageHelpers)
      const el = deepHit(x, y);
      if (!el) return false;
      (self.__dewClick || (self.__dewClick = {}))[key] = { el, x, y, point: true, since: performance.now() };
      return true;
    })(\#(jsString(key)), \#(x), \#(y))
    """#
  }

  /// Holds the node a gate judged for a press at a point found by its name. What lay over it there already (a hint a page
  /// draws on its field) may stay, unless it's a control: the press may land on that, never on what comes after.
  static func holdJudgedScript(key: String, pin: String, x: Double, y: Double) -> String {
    #"""
    ((key, pin, x, y) => {
      \#(pageHelpers)
      \#(readyHelpers)
      const w = self.__dewGate && self.__dewGate.get(pin), el = w && w.deref(), hit = deepHit(x, y);
      if (!el || !el.isConnected) return false;
      const over = hit && !landsOn(hit, reach(el).el) && !(hit.closest && hit.closest(PRESSED)) ? hit : null;
      (self.__dewClick || (self.__dewClick = {}))[key] = { el, inner: innerControl(hit, el), over, since: performance.now() };
      return true;
    })(\#(jsString(key)), \#(jsString(pin)), \#(x), \#(y))
    """#
  }

  /// Why keys may not go to what has the focus: it isn't what a gate judged there any more. Null: they may. With nothing
  /// focused (the page's body) only that is looked at: the body's name is the page's text, which changes as it lives.
  static func focusCheckScript(_ expect: ClickExpectation) -> String {
    #"""
    ((pin, print) => {
      \#(pageHelpers)
      \#(gateFacts)
      const w = self.__dewGate && self.__dewGate.get(pin);
      if (!w) return 'the page is another page now';
      // As the gate found it: into open shadow roots and frames Dew can read.
      let now = document.activeElement;
      for (let i = 0; now && i < 30; i++) {
        let inner = now.shadowRoot && now.shadowRoot.activeElement;
        if (!inner && (now.tagName === 'IFRAME' || now.tagName === 'FRAME')) { try { inner = now.contentDocument && now.contentDocument.activeElement; } catch (e) {} }
        if (!inner) break;
        now = inner;
      }
      if (!now || now !== w.deref()) return 'the focus moved to ' + describe(now);
      const doc = now.ownerDocument;
      if (now !== doc.body && now !== doc.documentElement && JSON.stringify(gateFacts(now)) !== print) return 'what has the focus changed into something else';
      return null;
    })(\#(jsString(expect.pin)), \#(jsString(expect.print)))
    """#
  }

  /// `note`: keeps what a click might change; else whether it's all as kept. Values are compared here, never returned.
  static func stateScript(key: String, note: Bool) -> String {
    #"""
    ((key, note) => {
      \#(pageHelpers)
      \#(readyHelpers)
      const P = self.__dewClick && self.__dewClick[key];
      if (!P) return null;
      const c = P.el.isConnected ? (controlOf(P.el) || P.el) : null;
      const a = n => c && c.getAttribute ? c.getAttribute(n) : null;
      const state = JSON.stringify([location.href, Math.round(scrollX), Math.round(scrollY),
        c ? [c.checked, c.value, c.selectedIndex, a('aria-checked'), a('aria-pressed'), a('aria-expanded'), a('aria-selected')] : null]);
      const active = deepActive();
      if (note) { P.before = state; P.activeBefore = active; return true; }
      // A button or link a press focuses: that's the press, not something it did. A field it focuses is.
      const focusedItself = !!active && (active === P.el || active === c) && !/^(INPUT|TEXTAREA|SELECT)$/.test(active.tagName) && !active.isContentEditable;
      return P.before === state && (P.activeBefore === active || focusedItself);
    })(\#(jsString(key)), \#(note))
    """#
  }
}
