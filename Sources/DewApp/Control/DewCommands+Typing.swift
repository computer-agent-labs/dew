import AppKit
import DewCore

/// `dew type`: text into the field the agent means, the way a person types it, and what the field took.
///
/// The field is bound first: `--into` presses its target as `dew click` does (actionable, the pointer moved, checked again
/// just before the press) and the field that has focus after must be that target, or one it owns (a label's control, what
/// it holds or controls); without `--into` it's the focused field. Before each insertion the bound field must still have
/// focus: a page that moves it elsewhere stops the typing, and what was typed is said, so text never follows focus into an
/// unrelated field. A row of one-character boxes with no labels of their own (a one-time code) is one field: the page
/// moving on to the next box as one fills is followed. How the text goes is `DewTyping.plan`'s: short text in a one-line
/// field key by key,
/// the rest in one insertion with its last character as a key. A date or time field (`<input type=date>`…) is set to its
/// value instead, never clicked: a click opens Chromium's own date chooser window. After, the field is read again in Dew's
/// world (`DewTyping.ReadBack`), and Return (`--submit`) goes only to a field that took the text and still has focus.
/// What a secret field holds never leaves the page.
extension DewCommands {
  func type(_ args: DewArguments) async throws -> Output {
    guard let text = args.rest(from: 0) else { throw Failure("usage: dew type <text> [--into <@n | css>] [--keys | --paste]", code: 2) }
    if args.has("keys"), args.has("paste") { throw Failure("--keys and --paste don't go together: one types key by key, the other at once", code: 2) }
    let mode: DewTyping.Mode = args.has("keys") ? .keys : args.has("paste") ? .paste : .auto
    let submit = args.has("submit")
    return try await pageInput(args) { [self] browser, page, progress in
      let typing = Typing(key: "t" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12).lowercased(),
                          context: try await dewWorld(browser))
      defer { Task { @MainActor [self] in _ = try? await evaluate(browser, Self.typingRelease(typing.key), inContext: typing.context) } }
      var held: String?
      if let into = args[option: "into"] {
        held = try await pressInto(into, browser: browser, page: page, progress: progress, typing: typing)
      } else {
        await showTarget(.type, focus: true, in: browser, page: page)
      }
      let bound = try await bindEditor(typing, held: held, browser: browser)
      if bound.kind == "temporal" {
        return try await setTemporal(text, typing: typing, bound: bound, submit: submit, browser: browser, progress: progress)
      }
      return try await typeText(text, mode: mode, typing: typing, bound: bound, submit: submit, browser: browser, progress: progress)
    }
  }

  /// What a `dew type` holds while it runs: its key in Dew's world (`self.__dewType[key]`) and that world's context in the
  /// page, looked up once (each check before a key runs there: two DevTools calls fewer per character).
  struct Typing {
    var key: String
    var context: Int
  }

  /// The field bound for typing, as the page script found it.
  struct BoundEditor {
    /// `input`, `textarea`, `editable`, `widget`, `frame` (`DewTyping.Editor`), or `temporal`.
    var kind: String
    /// Its label (never what it holds).
    var name: String
  }

  // MARK: --into

  /// Finds and presses `--into`'s target as `dew click` does, and returns the key its node is held under in Dew's world
  /// (`self.__dewClick[key]`). A date or time field isn't pressed (`setTemporal` focuses it).
  private func pressInto(_ into: String, browser: any BrowserHandle, page: TabSummary, progress: InputProgress, typing: Typing) async throws -> String {
    let ready: ReadyTarget?
    let point: (x: Double, y: Double, label: String)
    let key: String
    if DewArguments.coordinates(into) == .none {
      let found = try await actionablePoint(of: into, in: browser, page: page, progress: progress)
      ready = found
      point = (found.x, found.y, found.label)
      key = found.key
    } else {
      point = try await self.point(of: into, in: browser, page: page)
      ready = nil
      key = "c" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12).lowercased()
      progress.clickKey = key
      _ = try await evaluate(browser, Self.holdAtPointScript(key: key, x: point.x, y: point.y), inContext: typing.context)
    }
    await showTarget(.type, at: point, in: browser, page: page)
    let base: [String: any Sendable] = ["x": point.x, "y": point.y, "button": "left", "pointerType": "mouse", "clickCount": 1]
    progress.pressing = true
    // The pointer first, as a click: moving onto a field can open a menu or draw a cover, and what the press reaches is
    // looked at after it (`pressCheck`, where a check of what the ref read as goes too).
    try Task.checkCancellation()
    try refuseMovedPage(browser)
    progress.started = true
    _ = try await browser.devToolsMethod("Input.dispatchMouseEvent", params: base.merging(["type": "mouseMoved", "button": "none"]) { $1 })
    try await startSettleWatch(progress)
    // A point target: a press there still lands on what was held, before anything is taken from what's there now.
    if ready == nil, try await evaluate(browser, Self.pointStillScript(key: key, x: point.x, y: point.y), inContext: typing.context) as? Bool != true {
      throw Failure("something else came under \(point.label) as the pointer reached it. Nothing was pressed or typed.")
    }
    let ref = into.hasPrefix("@") ? Int(into.dropFirst()) : nil
    try await refuseExtensionFrame(atX: point.x, y: point.y, in: browser)
    // A press that would reach a date or time field (the target, its label, or one under a wrapper) isn't made: it would
    // open Chromium's chooser window. That field is set instead (`setTemporal`), after the same checks on the target.
    if try await evaluate(browser, Self.heldTemporalScript(key: key, x: point.x, y: point.y), inContext: typing.context) as? Bool == true {
      if let ready, let why = try await heldCheck(ready, in: browser) {
        throw Failure("\(point.label) changed while waiting (\(why)). Nothing was typed.")
      }
      if let ref { try await checkRefReading(ref, at: point, page: page, browser: browser) }
      progress.pressing = false
      return key
    }
    if let ready, let why = try await pressCheck(ready, ref: ref, page: page, nothing: "nothing was typed", in: browser) {
      throw Failure("\(point.label) changed as the pointer reached it (\(why)). Nothing was pressed or typed.")
    }
    try Task.checkCancellation()
    progress.presses += 1
    try refuseMovedPage(browser)
    _ = try await browser.devToolsMethod("Input.dispatchMouseEvent", params: base.merging(["type": "mousePressed"]) { $1 })
    try await send(browser, "Input.dispatchMouseEvent", base.merging(["type": "mouseReleased"]) { $1 }, progress: progress)
    progress.pressing = false
    return key
  }

  /// The checks on a held target that isn't pressed (a date field): still there, not disabled. Nil: go on. The one place
  /// a check of what a ref read as (as `pressCheck` makes before a press) goes for a target that isn't pressed.
  func heldCheck(_ ready: ReadyTarget, in browser: any BrowserHandle) async throws -> String? {
    try await evaluateInDewWorld(browser, Self.heldCheckScript(key: ready.key)) as? String
  }

  // MARK: Binding

  private func bindEditor(_ typing: Typing, held: String?, browser: any BrowserHandle) async throws -> BoundEditor {
    let answer = try await evaluate(browser, Self.typingBindScript(key: typing.key, held: held), inContext: typing.context) as? [String: Any] ?? [:]
    switch answer["error"] as? String {
    case nil:
      return BoundEditor(kind: answer["kind"] as? String ?? "input", name: answer["name"] as? String ?? "")
    case "gone":
      throw Failure("the field went from the page before anything was typed, so nothing was typed")
    case "focus":
      let to = (answer["to"] as? String).map { "went to \($0)" } ?? "went nowhere"
      throw Failure("the click on \(Self.jsString(answer["name"] as? String ?? "the field")) took it, but the focus \(to), so nothing was typed "
                    + "(dew snapshot shows what has it)")
    case "frame":
      throw Failure("the field is inside another site's frame, where Dew can't tell what has focus, so nothing was typed: "
                    + "dew type without --into types into what has focus there, unverified")
    case "nothing":
      throw Failure("nothing on the page that takes text has focus, so nothing was typed: dew type --into <@n | css> picks the field")
    case "not a field":
      throw Failure("what has focus (\(answer["to"] as? String ?? "something")) doesn't take text, so nothing was typed: "
                    + "dew type --into <@n | css> picks a field; dew key sends keys to it")
    case "readonly":
      throw Failure("\(Self.jsString(answer["name"] as? String ?? "the field")) can't be typed into: it's read-only or disabled")
    default:
      throw Failure("the field couldn't be found, so nothing was typed")
    }
  }

  // MARK: Text

  private func typeText(_ text: String, mode: DewTyping.Mode, typing: Typing, bound: BoundEditor, submit: Bool,
                        browser: any BrowserHandle, progress: InputProgress) async throws -> Output {
    let editor = DewTyping.Editor(rawValue: bound.kind) ?? .input
    let steps = DewTyping.plan(text, editor: editor, mode: mode)
    let total = text.count
    var sent = 0
    var advanced = 0
    let field = bound.name.isEmpty ? nil : bound.name
    // Inside another site's frame Dew can't follow the focus from one key to the next: the text goes in one insertion.
    if editor == .frame, mode == .keys {
      throw Failure("--keys can't type into another site's frame (Dew can't see where each key would land), so nothing was typed: "
                    + "dew type without --keys inserts it at once", code: 2)
    }
    // `--settled`'s watch starts before the focus is checked for the first insertion, never between the two.
    try await startSettleWatch(progress)
    // Said if a dialog opens on the last event: everything has gone, but the field wasn't read.
    let sentLine = DewTyping.summary(typed: total, field: field, readBack: .unverified, why: "a dialog opened before the field was read")
    for (index, step) in steps.enumerated() {
      if let stop = try await typingCheck(typing, browser: browser, advanced: &advanced) {
        throw Failure(sent == 0 ? "nothing was typed: \(stop)" : DewTyping.stopped(typed: sent, of: total, field: field, why: stop),
                      data: ["typed": sent, "of": total, "stopped": stop])
      }
      if index == steps.count - 1, !submit { progress.output = Output(sentLine, data: ["typed": total, "status": "unverified"]) }
      switch step {
      case .key(let character):
        try await sendStroke(character, to: browser, progress: progress)
        sent += 1
      case .insert(let chunk):
        try await send(browser, "Input.insertText", ["text": chunk], progress: progress)
        sent += chunk.count
      }
    }
    _ = try await typingCheck(typing, browser: browser, advanced: &advanced)
    return try await finishTyping(text, typing: typing, field: field, advanced: advanced, submit: submit, browser: browser, progress: progress)
  }

  /// Nil while the bound field (or the next box of its row) has focus; else why typing stops.
  private func typingCheck(_ typing: Typing, browser: any BrowserHandle, advanced: inout Int) async throws -> String? {
    let answer: [String: Any]
    do {
      answer = try await evaluate(browser, Self.typingCheckScript(typing.key), inContext: typing.context) as? [String: Any] ?? [:]
    } catch let failure as Failure {
      throw failure
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      // Dew's world went with its document (the page navigated): the context is gone.
      return "the page navigated"
    }
    if answer["advanced"] as? Bool == true { advanced += 1 }
    switch answer["stop"] as? String {
    case nil: return answer["ok"] as? Bool == true ? nil : "the page navigated"
    case "focus": return "the focus moved to \(answer["to"] as? String ?? "something else")"
    case "gone": return "the field went from the page"
    default: return "the page navigated"
    }
  }

  /// One character as its US key, down and up (`DewTyping.stroke`), with the text it types.
  private func sendStroke(_ character: Character, to browser: any BrowserHandle, progress: InputProgress) async throws {
    guard let stroke = DewTyping.stroke(for: character) else {
      try await send(browser, "Input.insertText", ["text": String(character)], progress: progress)
      return
    }
    let modifiers = stroke.shift ? 8 : 0
    let event: [String: any Sendable] = ["modifiers": modifiers, "key": stroke.key, "code": stroke.code,
                                         "windowsVirtualKeyCode": stroke.windowsVirtualKeyCode, "nativeVirtualKeyCode": stroke.nativeVirtualKeyCode]
    try await send(browser, "Input.dispatchKeyEvent", event.merging(["type": "keyDown", "text": stroke.text, "unmodifiedText": stroke.text]) { $1 }, progress: progress)
    try await send(browser, "Input.dispatchKeyEvent", event.merging(["type": "keyUp"]) { $1 }, progress: progress)
  }

  /// The field read again (after the page's handlers), the line that says how it took the text, and Return for `--submit`.
  private func finishTyping(_ text: String, typing: Typing, field: String?, advanced: Int, submit: Bool,
                            browser: any BrowserHandle, progress: InputProgress) async throws -> Output {
    let read: [String: Any]
    do {
      read = try await evaluate(browser, Self.typingReadScript(typing.key, typed: text), inContext: typing.context) as? [String: Any] ?? [:]
    } catch let failure as Failure {
      throw failure
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      // The text went, then the page navigated (the last key sent a form): its document, and Dew's world in it, are gone.
      read = ["status": "unverified", "why": "the page navigated after it went in"]
    }
    let readBack = DewTyping.ReadBack(rawValue: read["status"] as? String ?? "") ?? .unverified
    let value = read["value"] as? String
    var data: [String: Any] = ["typed": text.count, "status": readBack.rawValue]
    if let field { data["field"] = field }
    if let value { data["value"] = value }
    if advanced > 0 { data["advanced"] = advanced }
    let shown = readBack == .modified ? value : nil
    let why = read["why"] as? String
    guard submit else {
      return Output(DewTyping.summary(typed: text.count, field: field, readBack: readBack, why: why, value: shown, advanced: advanced), data: data)
    }
    // Return only to a field Dew saw take the text and that still has focus: never into whatever has it now, and never to
    // a field it couldn't read (another site's frame, a widget the page draws: Return could press it with nothing typed).
    let line = DewTyping.summary(typed: text.count, field: field, readBack: readBack, why: why, value: shown, advanced: advanced)
    switch readBack {
    case .accepted, .modified: break
    case .unchanged: throw Failure("\(line). So Return wasn't pressed.", data: data)
    case .unverified:
      throw Failure("\(line). Return wasn't pressed, as Dew couldn't see the field take the text: check (dew snapshot or dew screenshot), then dew key enter",
                    data: data)
    }
    var advancedAgain = 0
    if let stop = try await typingCheck(typing, browser: browser, advanced: &advancedAgain) {
      throw Failure("\(line); Return wasn't pressed: \(stop)", data: data)
    }
    data["submitted"] = true
    let output = Output(DewTyping.summary(typed: text.count, field: field, readBack: readBack, why: why, value: shown, advanced: advanced, submitted: true),
                        data: data)
    progress.output = output
    try await sendKey(DewKeys.parse("return")!, to: browser, progress: progress)
    return output
  }

  // MARK: Date and time fields

  /// `<input type=date|time|datetime-local|month|week>`: set to the value as the page's form sends it, checked first on a
  /// detached field of the same type (a value it can't take never empties the field), with the field focused from Dew's
  /// world and checked again after the page's focus handlers. `--keys` and `--paste` don't apply: the value goes whole.
  private func setTemporal(_ text: String, typing: Typing, bound: BoundEditor, submit: Bool, browser: any BrowserHandle,
                           progress: InputProgress) async throws -> Output {
    let field = bound.name.isEmpty ? nil : bound.name
    try await startSettleWatch(progress)
    try Task.checkCancellation()
    try refuseMovedPage(browser)
    // It changes the page: counted as sent from here (a dialog its handlers open is the page's answer to it).
    progress.started = true
    if !submit { progress.output = Output(DewTyping.summary(typed: text.count, field: field, readBack: .unverified, why: "a dialog opened before the field was read"),
                                          data: ["typed": text.count, "status": "unverified"]) }
    let answer = try await evaluate(browser, Self.typingTemporalScript(typing.key, value: text), inContext: typing.context) as? [String: Any] ?? [:]
    switch answer["error"] as? String {
    case nil: break
    case "invalid":
      let type = answer["type"] as? String ?? "date"
      throw Failure("\(Self.jsString(text)) isn't a value a \(type) field takes, so the field was left as it was: it takes \(Self.temporalFormat(type))", code: 2)
    case "readonly": throw Failure("\(Self.jsString(bound.name)) can't be set: it's read-only or disabled")
    case "moved": throw Failure("the focus moved to \(answer["to"] as? String ?? "something else") as \(Self.jsString(bound.name)) was focused, so it wasn't set")
    default: throw Failure("\(Self.jsString(bound.name)) went from the page, so it wasn't set")
    }
    return try await finishTyping(answer["value"] as? String ?? text, typing: typing, field: field, advanced: 0, submit: submit, browser: browser, progress: progress)
  }

  static func temporalFormat(_ type: String) -> String {
    switch type {
    case "time": "HH:MM, as 14:30 (or 14:30:15)"
    case "datetime-local": "YYYY-MM-DDTHH:MM, as 2026-11-29T14:30"
    case "month": "YYYY-MM, as 2026-11"
    case "week": "YYYY-Www, as 2026-W48"
    default: "YYYY-MM-DD, as 2026-11-29"
    }
  }

  // MARK: Page scripts

  /// The field types that take text on one line.
  private static let typingKinds = #"""
    const TEXTY = /^(text|search|email|tel|url|number|password)$/, TEMPORAL = /^(date|time|datetime-local|month|week)$/;
    const typeOf = el => (el.type || 'text').toLowerCase();
    const temporal = el => !!el && el.tagName === 'INPUT' && TEMPORAL.test(typeOf(el));
    """#

  /// Names for what typing says: a field by its label, never by what it holds (an editable box's text may be a secret).
  private static let typingNames = #"""
    const editorLike = e => !!e && (e.tagName === 'INPUT' || e.tagName === 'TEXTAREA' || e.isContentEditable
      || /^(textbox|searchbox|combobox|spinbutton)$/.test(roleOf(e)));
    // An editor's name from what labels it from outside (never itself, nor anything in it, which is what it holds).
    const fieldName = e => {
      if (!editorLike(e)) return nameOf(e, roleOf(e));
      const doc = e.ownerDocument;
      const by = (e.getAttribute('aria-labelledby') || '').split(/\s+/).map(id => id && doc.getElementById(id))
        .filter(t => t && t !== e && !composedContains(e, t) && !composedContains(t, e) && !editorLike(t)
          && ![...t.querySelectorAll('input, textarea, [contenteditable]')].some(secretField)).map(t => labelText(t, e)).join(' ');
      const labels = e.labels ? [...e.labels].map(l => labelText(l, e)).join(' ') : '';
      return clip(by.trim() || e.getAttribute('aria-label') || labels.trim() || e.getAttribute('title') || e.getAttribute('placeholder') || '', 80);
    };
    const where = e => {
      if (!e) return 'nothing';
      let d = e.tagName.toLowerCase();
      if (e.id) d += '#' + e.id;
      else if (typeof e.className === 'string' && e.className.trim()) d += '.' + e.className.trim().split(/\s+/).slice(0, 2).join('.');
      const n = clip(editorLike(e) ? fieldName(e) : e.getAttribute('aria-label') || textOf(e), 40);
      return n ? d + ' ' + JSON.stringify(n) : d;
    };
    """#

  /// Holds what's at a point (`--into x,y`) as a ref or selector target is held (`self.__dewClick[key]`).
  static func holdAtPointScript(key: String, x: Double, y: Double) -> String {
    #"""
    ((key, x, y) => {
      \#(pageHelpers)
      const el = deepHit(x, y);
      if (!el) return false;
      (self.__dewClick || (self.__dewClick = {}))[key] = { el, since: performance.now() };
      return true;
    })(\#(jsString(key)), \#(x), \#(y))
    """#
  }

  /// Whether a press on the held target would reach a date or time field: the target, its label's control, or what's
  /// at the point (a wrapper round one). Kept as `P.temporal` for the binding: that field is set, never pressed.
  static func heldTemporalScript(key: String, x: Double, y: Double) -> String {
    #"""
    ((key, x, y) => {
      \#(pageHelpers)
      \#(typingKinds)
      const P = self.__dewClick && self.__dewClick[key];
      if (!P || !P.el) return false;
      const own = P.el.tagName === 'LABEL' && P.el.control ? P.el.control : P.el;
      const hit = deepHit(x, y);
      // What's at the point counts only as part of the target (a wrapper round a date field): something else drawn there
      // is for pressCheck to refuse as a cover.
      const label = hit && hit.closest ? hit.closest('label') : null;
      const belongs = !!hit && (composedContains(P.el, hit) || landsOn(hit, own));
      // A label's date field: when a press at the hit reaches it (not a link in the label), and the label is part of the
      // target or holds it.
      const viaLabel = belongs && label && temporal(label.control) && landsOn(hit, label.control)
        && (composedContains(P.el, label) || composedContains(label, P.el)) ? label.control : null;
      const field = temporal(own) ? own : viaLabel ? viaLabel : belongs && temporal(hit) ? hit : null;
      if (field) P.temporal = field;
      return !!field;
    })(\#(jsString(key)), \#(x), \#(y))
    """#
  }

  /// A point target (`--into x,y`) after the pointer moved: a press there still lands on what was held.
  static func pointStillScript(key: String, x: Double, y: Double) -> String {
    #"""
    ((key, x, y) => {
      \#(pageHelpers)
      const P = self.__dewClick && self.__dewClick[key];
      return !!P && P.el.isConnected && landsOn(deepHit(x, y), P.el);
    })(\#(jsString(key)), \#(x), \#(y))
    """#
  }

  /// A held target that isn't pressed: nil, or why not.
  static func heldCheckScript(key: String) -> String {
    #"""
    ((key) => {
      \#(pageHelpers)
      \#(readyHelpers)
      const P = self.__dewClick && self.__dewClick[key];
      if (!P || !P.el.isConnected || !frameOffset(P.el)) return 'it went from the page';
      if (switchedOff(P.el)) return 'it was disabled';
      return null;
    })(\#(jsString(key)))
    """#
  }

  /// Binds the field typing goes to and keeps, in Dew's world (`self.__dewType[key]`), what the checks and the read need:
  /// the field, its row of boxes, what it held and where its caret was, and whether it's a secret. With `held` (`--into`'s
  /// target), focus must be on it or a field it owns; a date or time field is the held one, unpressed.
  static func typingBindScript(key: String, held: String?) -> String {
    #"""
    ((key, held) => {
      \#(pageHelpers)
      \#(readyHelpers)
      \#(typingKinds)
      \#(typingNames)
      const S = self.__dewType || (self.__dewType = {});
      const kindOf = el => {
        if (!el) return 'nothing';
        // Where deepActive stops at a frame, it's one Dew can't see into.
        if (el.tagName === 'IFRAME' || el.tagName === 'FRAME') return 'frame';
        if (el.tagName === 'INPUT') return TEMPORAL.test(typeOf(el)) ? 'temporal' : TEXTY.test(typeOf(el)) ? 'input' : 'other';
        if (el.tagName === 'TEXTAREA') return 'textarea';
        // An editable box, an editor frame's editable body too (TinyMCE, CKEditor 4, designMode).
        if (el.isContentEditable) return 'editable';
        if (el === el.ownerDocument.body || el === el.ownerDocument.documentElement) return 'nothing';
        if (/^(textbox|searchbox|combobox|spinbutton)$/.test(roleOf(el))) return 'widget';
        return 'other';
      };
      // Focus in a frame of the target (an editor's frame Dew can see into).
      const inFrameOf = (e, h) => {
        for (let w = e.ownerDocument.defaultView, i = 0; w && w !== window && i < 20; i++) {
          const fe = w.frameElement;
          if (!fe) return false;
          if (fe === h || composedContains(h, fe)) return true;
          w = fe.ownerDocument.defaultView;
        }
        return false;
      };
      // A box of a row the page moves through as each fills (a one-time code; boxes with labels of their own are separate fields).
      const small = i => !!i && i.tagName === 'INPUT' && TEXTY.test(typeOf(i)) && i.maxLength >= 1 && i.maxLength <= 4 && !switchedOff(i) && !i.readOnly;
      // The next thing a Tab reaches after `e` in its document (document order; a page that orders by tabindex isn't followed).
      const nextTab = e => {
        const all = [...e.ownerDocument.querySelectorAll('input:not([type=hidden]), select, textarea, button, a[href], [tabindex], [contenteditable=""], [contenteditable="true"]')]
          .filter(x => x === e || (x.tabIndex === 0 && !x.matches(':disabled') && x.getClientRects().length > 0));
        const i = all.indexOf(e);
        return i >= 0 ? all[i + 1] || null : null;
      };
      // Two boxes of one row: siblings, or each alone in a wrapper of its own (not a label) and those wrappers siblings,
      // in a box holding no field but such boxes.
      const fields = c => [...c.querySelectorAll('input:not([type=hidden]), select, textarea')];
      const unit = e => { const p = e.parentElement; return p && p.tagName !== 'LABEL' && fields(p).length === 1 ? p : e; };
      const ownLabel = e => !!e.labels && e.labels.length > 0;
      const oneRow = (a, b) => { const c = unit(a).parentElement; return !!c && c === unit(b).parentElement && fields(c).every(small) && !ownLabel(a) && !ownLabel(b); };
      const ids = (el, attr) => (el.getAttribute(attr) || '').split(/\s+/).filter(Boolean).map(id => el.ownerDocument.getElementById(id)).filter(Boolean);
      let el = deepActive();
      let P = null;
      if (held) {
        P = self.__dewClick && self.__dewClick[held];
        if (!P || !P.el.isConnected) return { error: 'gone' };
        const h = P.el, own = h.tagName === 'LABEL' && h.control ? h.control : h;
        if (P.temporal) el = P.temporal;
        else {
          const owned = !!el && (el === h || el === own || composedContains(h, el) || inFrameOf(el, h)
            || ids(h, 'aria-controls').includes(el) || ids(h, 'aria-owns').includes(el));
          if (!owned) return { error: 'focus', name: fieldName(own), to: el && kindOf(el) !== 'nothing' ? where(el) : null };
        }
      }
      const kind = kindOf(el);
      if (kind === 'nothing') return { error: 'nothing' };
      if (kind === 'other') return { error: 'not a field', to: where(el) };
      if (kind === 'frame' && held) return { error: 'frame' };
      const name = kind === 'frame' ? '' : fieldName(el);
      if ((kind === 'input' || kind === 'textarea' || kind === 'temporal') && (switchedOff(el) || el.readOnly)) return { error: 'readonly', name };
      const valueNow = e => e.tagName === 'INPUT' || e.tagName === 'TEXTAREA' ? e.value : e.isContentEditable ? e.innerText : null;
      let sel = null;
      try { if (el.selectionStart != null) sel = [el.selectionStart, el.selectionEnd]; } catch (e) {}
      const T = S[key] = { el, first: el, kind, type: kind === 'temporal' ? typeOf(el) : null, visited: [el], befores: [valueNow(el)], sel,
                           doc: el.ownerDocument, secret: kind !== 'frame' && secretField(el), lastLength: null };
      T.check = () => {
        if (!T.el.isConnected || !frameOffset(T.el) || T.el.ownerDocument !== T.doc) return { stop: 'gone' };
        const a = deepActive();
        if (a === T.el) {
          T.lastLength = small(T.el) ? T.el.value.length : null;
          return { ok: true };
        }
        // The next box of a row, right after the last character filled this one: the page moving on as a person types.
        if (small(T.el) && small(a) && T.lastLength !== null && T.lastLength < T.el.maxLength && T.el.value.length >= T.el.maxLength
            && nextTab(T.el) === a && oneRow(T.el, a)) {
          T.el = a;
          T.lastLength = a.value.length;
          T.visited.push(a);
          T.befores.push(a.value);
          if (secretField(a)) T.secret = true;
          return { ok: true, advanced: true };
        }
        return { stop: 'focus', to: a && kindOf(a) !== 'nothing' ? where(a) : 'nothing (the page took it away)' };
      };
      return { kind, name };
    })(\#(jsString(key)), \#(held.map(jsString) ?? "null"))
    """#
  }

  /// `{ok}` while the bound field has focus (`advanced` too when the page moved on to the row's next box); else `{stop,
  /// to}`. Small: it runs before each key.
  static func typingCheckScript(_ key: String) -> String {
    "(() => { const T = self.__dewType && self.__dewType[\(jsString(key))]; return T ? T.check() : { stop: 'navigated' }; })()"
  }

  /// The field read after the page's handlers have run: how it took `typed` (`DewTyping.ReadBack`), and what it reads as
  /// when the typing was its whole value and it was never a secret (as read before or now). Never blurs it.
  static func typingReadScript(_ key: String, typed: String) -> String {
    #"""
    (async (key, typed) => {
      const T = self.__dewType && self.__dewType[key];
      if (!T) return { status: 'unverified', why: 'the page navigated' };
      await new Promise(done => setTimeout(done, 0));
      \#(pageHelpers)
      if (T.kind === 'frame') return { status: 'unverified', why: "the field is in another site's frame", frame: true };
      if (T.kind === 'widget') return { status: 'unverified', why: "the page draws the field itself, so Dew can't read it" };
      if (!T.el.isConnected) return { status: 'unverified', why: 'the field went from the page' };
      const secret = T.secret || T.visited.some(e => secretField(e));
      const valueNow = e => e.tagName === 'INPUT' || e.tagName === 'TEXTAREA' ? e.value : e.isContentEditable ? e.innerText : '';
      const lines = s => String(s).replace(/\r\n?/g, '\n');
      const norm = s => String(s).replace(/ /g, ' ').replace(/\s+/g, ' ').trim();
      let after, before, expected = null, whole;
      if (T.visited.length > 1) {
        // Across a row of boxes: what they read, in order.
        after = T.visited.map(valueNow).join('');
        before = T.befores.join('');
        whole = T.befores.every(b => b === '');
        if (whole) expected = typed;
      } else {
        after = valueNow(T.first);
        before = T.befores[0] || '';
        if (T.kind === 'editable') whole = !before.trim();
        else {
          whole = before === '' || (!!T.sel && T.sel[0] === 0 && T.sel[1] === before.length);
          // Where the caret was, the text replacing what was selected; a one-line field drops line breaks.
          let t = lines(typed);
          if (T.first.tagName === 'INPUT') t = t.replace(/\n/g, '');
          expected = T.sel ? before.slice(0, T.sel[0]) + t + before.slice(T.sel[1]) : before === '' ? t : null;
          if (T.kind === 'temporal') { expected = typed; whole = true; }
        }
      }
      let status;
      if (expected !== null) status = lines(after) === lines(expected) ? 'accepted' : after === before ? 'unchanged' : 'modified';
      else {
        // Where the caret was isn't known (an editable box, an email or number field): the text is there one more time
        // than before. Text it already held doesn't count as typed.
        const times = (s, t) => t ? norm(s).split(norm(t)).length - 1 : 0;
        // `after` is `before` with `t` put in at one place (a non-breaking space counting as a space).
        const inserted = (b, a, t) => {
          const plain = s => lines(s).replace(/\u00a0/g, ' ');
          b = plain(b); a = plain(a); t = plain(t);
          if (a.length !== b.length + t.length) return false;
          // Any place between the longest shared start and the longest shared end (a space beside a space).
          let start = 0, end = 0;
          while (start < b.length && a[start] === b[start]) start++;
          while (end < b.length && a[a.length - 1 - end] === b[b.length - 1 - end]) end++;
          for (let i = Math.max(0, b.length - end); i <= start; i++) if (a.slice(i, i + t.length) === t) return true;
          return false;
        };
        status = after === before ? 'unchanged'
          : !norm(typed) ? (inserted(before, after, lines(typed)) ? 'accepted' : 'modified')
          : times(after, typed) > times(before, typed) ? 'accepted' : 'modified';
      }
      const out = { status };
      if (whole && !secret) out.value = Array.from(after).length > 120 ? Array.from(after).slice(0, 119).join('') + '…' : after;
      return out;
    })(\#(jsString(key)), \#(jsString(typed)))
    """#
  }

  /// Sets the bound date or time field to `value`: checked on a detached field of its type first, then the field focused
  /// in Dew's world and checked again (still there, focused, editable, the same document and type), then the browser's own
  /// value setter and `input` and `change` as a person's pick fires them, only when it changes.
  static func typingTemporalScript(_ key: String, value: String) -> String {
    #"""
    ((key, want) => {
      \#(pageHelpers)
      \#(readyHelpers)
      \#(typingKinds)
      \#(typingNames)
      const T = self.__dewType && self.__dewType[key];
      if (!T || !T.el.isConnected) return { error: 'gone' };
      const el = T.el, type = T.type;
      if (typeOf(el) !== type) return { error: 'moved', to: where(el) + ' (it isn\'t a ' + type + ' field any more)' };
      if (switchedOff(el) || el.readOnly) return { error: 'readonly' };
      const probe = document.createElement('input');
      probe.type = type;
      probe.value = want;
      if (probe.value === '' && want !== '') return { error: 'invalid', type };
      const value = probe.value;
      T.befores = [el.value];
      T.sel = [0, el.value.length];
      if (deepActive() !== el) el.focus({ preventScroll: true });
      // The page's focus handlers ran: still the field that was bound, and it has the focus.
      if (!el.isConnected || !frameOffset(el) || el.ownerDocument !== T.doc || deepActive() !== el || typeOf(el) !== type) {
        const a = deepActive();
        return { error: el.isConnected ? 'moved' : 'gone', to: a && a !== a.ownerDocument.body ? where(a) : 'nothing' };
      }
      if (switchedOff(el) || el.readOnly) return { error: 'readonly' };
      const changed = el.value !== value;
      if (changed) {
        Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set.call(el, value);
        el.dispatchEvent(new Event('input', { bubbles: true, composed: true }));
        el.dispatchEvent(new Event('change', { bubbles: true }));
      }
      return { value, changed };
    })(\#(jsString(key)), \#(jsString(value)))
    """#
  }

  static func typingRelease(_ key: String) -> String {
    "(() => { const S = self.__dewType; if (S) delete S[\(jsString(key))]; return 1; })()"
  }
}
