import AppKit
import DewCore

/// `dew fill <field> <value> [<field> <value>…]`: several fields of a page in one step, in the order given, each read back.
///
/// Each field goes through what one press and typing go through: `pageInput` once for the page (its access, its dialogs, a
/// copy of the person's page unless `--in-place`), then for every field its target found and actionable, the pointer moved,
/// the target checked again just before the press, and the field that has focus after must be that target or one it owns.
/// Before each insertion that field must still have focus: a page that moves it elsewhere stops the fill, so text never
/// follows the focus into another field, and one a gate judged (`typingJudge`) is judged again where the focus really is.
/// The whole fill is held to the document it began on (`documentPin`): another page is never looked in for the next field,
/// whatever it has by that name. The value replaces what the field held (`DewFill.plan` says how it goes in). A
/// drop-down list gets the option of that name, as `dew select` picks it, and a date or time field is set to its value: a
/// press would open a chooser window. After, the field is read again in Dew's world (`DewFill.ReadBack`). The first field
/// that doesn't take its value stops the rest, and what was filled is said. It never presses Return or a button. What a
/// secret field holds never leaves the page.
extension DewCommands {
  func fill(_ args: DewArguments) async throws -> Output {
    let fields: [DewFill.Field]
    do { fields = try DewFill.fields(args.positionals) } catch { throw Failure("\(error)", code: 2) }
    let readyWithin = args[option: "timeout"] != nil ? try timeout(args) : Self.pageAnswersWithin
    return try await pageInput(args, command: "fill") { [self] browser, page, progress in
      let pin = try await pinDocument(browser)
      return try await Self.$documentPin.withValue(pin) { try await fill(fields, readyWithin: readyWithin, browser: browser, page: page, progress: progress) }
    }
  }

  private func fill(_ fields: [DewFill.Field], readyWithin: Double, browser: any BrowserHandle, page: TabSummary, progress: InputProgress) async throws -> Output {
    var lines: [String] = []
    var done: [[String: Any]] = []
    func data(failed: String? = nil) -> [String: Any] {
      var data: [String: Any] = ["filled": done.count, "of": fields.count, "fields": done]
      if let failed { data["failedField"] = failed }
      return data
    }
    func partly(_ why: String) -> String {
      done.isEmpty ? "nothing was filled: \(why)"
        : "filled \(done.count) of \(fields.count) fields, then stopped: \(why). The filled ones keep their values: don't fill them again.\n" + lines.joined(separator: "\n")
    }
    // The page went elsewhere: what was filled went with it.
    func moved(at field: DewFill.Field, _ why: String? = nil) -> Failure {
      let said = "the page is another page now" + (why.map { " (\($0))" } ?? "") + ", so nothing more was filled. Look at it before going on."
      var failure = Failure(done.isEmpty ? "nothing was filled: \(said)" : "filled \(done.count) of \(fields.count) fields, then stopped: \(said)\n" + lines.joined(separator: "\n"),
                            data: data(failed: field.target).merging(["error": "the page is another page now", "pageMoved": true]) { $1 })
      failure.pageMoved = true
      return failure
    }
    for field in fields {
      if !done.isEmpty, try await leftDocument(browser) { throw moved(at: field) }
      // Each field gets the whole time to become ready, not what the ones before it left, and lets go of the last one.
      progress.readyBy = Date().addingTimeInterval(readyWithin)
      if let key = progress.clickKey {
        progress.clickKey = nil
        await releaseClick(key, in: browser)
      }
      // What's said if a dialog opens meanwhile.
      var interrupted = Output(partly("a dialog opened at \(field.target)"), data: data(failed: field.target))
      interrupted.code = 1
      progress.output = interrupted
      do {
        let filled = try await fillField(field, browser: browser, page: page, progress: progress)
        lines.append(filled.line)
        done.append(filled.data)
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        let failure = error as? Failure
        if (try? await leftDocument(browser)) == true { throw moved(at: field, failure.flatMap { $0.pageMoved ? nil : $0.message }) }
        guard let failure else { throw error }
        throw Failure(partly(failure.message), code: failure.code, data: data(failed: field.target).merging(["error": failure.message]) { $1 })
      }
    }
    let output = Output("filled \(done.count) field\(done.count == 1 ? "" : "s")\n" + lines.joined(separator: "\n"), data: data())
    progress.output = output
    return output
  }

  private func fillField(_ field: DewFill.Field, browser: any BrowserHandle, page: TabSummary, progress: InputProgress) async throws -> (line: String, data: [String: Any]) {
    let typing = Typing(key: "t" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12).lowercased(),
                        context: try await dewWorld(browser))
    defer { Task { @MainActor [self] in _ = try? await evaluate(browser, Self.typingRelease(typing.key), inContext: typing.context) } }
    guard let held = try await pressInto(field.target, browser: browser, page: page, progress: progress, typing: typing) else {
      // A drop-down list: its option, found, checked and picked as `dew select` does.
      guard let picked = try await pickOption(of: field.target, option: field.value, in: browser, page: page, progress: progress) else {
        throw Failure("\(field.target) changed while waiting")
      }
      return (picked.text, (picked.data as? [String: Any] ?? [:]).merging(["target": field.target, "status": DewFill.ReadBack.accepted.rawValue]) { $1 })
    }
    let bound = try await bindEditor(typing, held: held, browser: browser)
    try await judgeEditor(typing, browser: browser)
    var value = field.value
    if bound.kind == "temporal" {
      value = try await setTemporal(value, typing: typing, bound: bound, browser: browser, progress: progress)
    } else {
      try await typeText(value, typing: typing, bound: bound, browser: browser, progress: progress)
    }
    return try await readField(value, target: field.target, typing: typing, name: bound.name, browser: browser)
  }

  /// What a field holds while it's filled: its key in Dew's world (`self.__dewType[key]`) and that world's context in the
  /// page, looked up once (each check before a key runs there: two DevTools calls fewer per character).
  struct Typing {
    var key: String
    var context: Int
  }

  /// The field its value goes to, as the page script found it.
  struct BoundEditor {
    /// `input`, `textarea`, `editable`, `widget` (`DewFill.Editor`), or `temporal`.
    var kind: String
    /// Its label (never what it holds).
    var name: String
    /// It holds nothing already: an empty value has nothing to delete.
    var empty: Bool = false
  }

  // MARK: The target

  /// Finds and presses a target as `dew click` does, and returns the key its node is held under in Dew's world
  /// (`self.__dewClick[key]`). A date or time field isn't pressed (`setTemporal` focuses it), nor a drop-down list (nil).
  private func pressInto(_ into: String, browser: any BrowserHandle, page: TabSummary, progress: InputProgress, typing: Typing) async throws -> String? {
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
    switch try await evaluate(browser, Self.heldKindScript(key: key, x: point.x, y: point.y), inContext: typing.context) as? String {
    case "list": return nil
    case "button": throw Failure("\(point.label) isn't a field that takes text, so it wasn't pressed (dew click presses it)")
    default: break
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
      throw Failure("something else came under \(point.label) as the pointer reached it. Nothing was typed in it.")
    }
    let ref = into.hasPrefix("@") ? Int(into.dropFirst()) : nil
    try await refuseExtensionFrame(atX: point.x, y: point.y, in: browser)
    // A press that would reach a date or time field (the target, its label, or one under a wrapper) isn't made: it would
    // open Chromium's chooser window. That field is set instead (`setTemporal`), after the same checks on the target.
    if try await evaluate(browser, Self.heldTemporalScript(key: key, x: point.x, y: point.y), inContext: typing.context) as? Bool == true {
      if let ready, let why = try await heldCheck(ready, in: browser, expect: Self.clickExpectation) {
        throw Failure("\(point.label) changed while waiting (\(why)). Nothing was typed in it.")
      }
      if let ref { try await checkRefReading(ref, at: point, page: page, browser: browser) }
      progress.pressing = false
      return key
    }
    if let ready, let why = try await pressCheck(ready, ref: ref, page: page, nothing: "nothing was typed", in: browser) {
      if why == Self.unreadRef { throw Failure("Dew couldn't read \(into) to check it (\(DewRefCheck.again(tab: Self.tabArgument(page))))") }
      throw Failure("\(point.label) changed as the pointer reached it (\(why)). Nothing was typed in it.")
    }
    try Task.checkCancellation()
    progress.presses += 1
    try refuseMovedPage(browser)
    _ = try await browser.devToolsMethod("Input.dispatchMouseEvent", params: base.merging(["type": "mousePressed"]) { $1 })
    try await send(browser, "Input.dispatchMouseEvent", base.merging(["type": "mouseReleased"]) { $1 }, progress: progress)
    progress.pressing = false
    return key
  }

  /// The checks on a held target that isn't pressed (a date field): still there, not disabled, still what a gate judged
  /// (`expect`), as `pressCheck` makes before a press. Nil: go on.
  func heldCheck(_ ready: ReadyTarget, in browser: any BrowserHandle, expect: ClickExpectation?) async throws -> String? {
    try await evaluateInDewWorld(browser, Self.heldCheckScript(key: ready.key, expect: expect)) as? String
  }

  // MARK: Binding

  private func bindEditor(_ typing: Typing, held: String, browser: any BrowserHandle) async throws -> BoundEditor {
    let answer = try await evaluate(browser, Self.typingBindScript(key: typing.key, held: held), inContext: typing.context) as? [String: Any] ?? [:]
    switch answer["error"] as? String {
    case nil:
      return BoundEditor(kind: answer["kind"] as? String ?? "input", name: answer["name"] as? String ?? "",
                         empty: answer["empty"] as? Bool ?? false)
    case "gone":
      throw Failure("the field went from the page before anything was typed")
    case "focus":
      let to = (answer["to"] as? String).map { "went to \($0)" } ?? "went nowhere"
      throw Failure("the click on \(Self.jsString(answer["name"] as? String ?? "the field")) took it, but the focus \(to)")
    case "frame": throw Failure("the field is inside another site's frame, where Dew can't tell what has the focus")
    case "not a field": throw Failure("\(answer["to"] as? String ?? "what was clicked") doesn't take text")
    case "readonly": throw Failure("\(Self.jsString(answer["name"] as? String ?? "the field")) is read-only or disabled")
    default: throw Failure("the field couldn't be found")
    }
  }

  /// The bound field, judged where a gate judged what was named (`typingJudge`): refused with nothing typed in it. Its
  /// signs of what it is are kept, so a change of them is judged again before more goes in (`T.check`).
  private func judgeEditor(_ typing: Typing, browser: any BrowserHandle) async throws {
    guard let judge = Self.typingJudge else { return }
    let bound = "(self.__dewType && self.__dewType[\(Self.jsString(typing.key))])"
    _ = try await evaluate(browser, "(T => { if (T) T.sign = T.signs(); return 1; })\(bound)", inContext: typing.context)
    if let why = await judge(browser, "(T => T ? T.el : null)\(bound)") { throw Failure(why) }
  }

  // MARK: Text

  private func typeText(_ text: String, typing: Typing, bound: BoundEditor, browser: any BrowserHandle, progress: InputProgress) async throws {
    let steps = DewFill.plan(text, editor: DewFill.Editor(rawValue: bound.kind) ?? .input)
    var sent = 0
    func check() async throws {
      let stop: String?
      do { stop = try await typingCheck(typing, browser: browser) } catch let failure as Failure where sent > 0 && !failure.pageMoved {
        // Judged again partway, and refused: what's in it already is said.
        throw Failure("\(Self.jsString(bound.name.isEmpty ? "the field" : bound.name)) changed after \(sent) of \(text.count) characters. \(failure.message)")
      }
      guard let stop else { return }
      throw Failure(sent == 0 ? stop : "\(stop) after \(sent) of \(text.count) characters of \(Self.jsString(bound.name.isEmpty ? "the field" : bound.name))")
    }
    // `--settled`'s watch starts before the focus is checked for the first insertion, never between the two.
    try await startSettleWatch(progress)
    // What the field held is selected (`typingBindScript`): the value replaces it, and an empty one deletes it.
    if text.isEmpty, !bound.empty, bound.kind != DewFill.Editor.widget.rawValue {
      try await check()
      try await sendKey(DewKeys.parse("backspace")!, to: browser, progress: progress)
    }
    for step in steps {
      try await check()
      switch step {
      case .key(let character):
        try await sendStroke(character, to: browser, progress: progress)
        sent += 1
      case .insert(let chunk):
        try await send(browser, "Input.insertText", ["text": chunk], progress: progress)
        sent += chunk.count
      }
    }
  }

  /// Nil while the bound field has the focus; else why typing stops.
  private func typingCheck(_ typing: Typing, browser: any BrowserHandle) async throws -> String? {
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
    switch answer["stop"] as? String {
    case nil:
      guard answer["ok"] as? Bool == true else { return "the page navigated" }
      // It says it's something else than when it was judged (a text field turned into a password).
      if answer["changed"] as? Bool == true { try await judgeEditor(typing, browser: browser) }
      return nil
    case "focus": return "the focus moved to \(answer["to"] as? String ?? "something else")"
    case "gone": return "the field went from the page"
    default: return "the page navigated"
    }
  }

  /// One character as its US key, down and up (`DewFill.stroke`), with the text it types.
  private func sendStroke(_ character: Character, to browser: any BrowserHandle, progress: InputProgress) async throws {
    guard let stroke = DewFill.stroke(for: character) else {
      try await send(browser, "Input.insertText", ["text": String(character)], progress: progress)
      return
    }
    let modifiers = stroke.shift ? 8 : 0
    let event: [String: any Sendable] = ["modifiers": modifiers, "key": stroke.key, "code": stroke.code,
                                         "windowsVirtualKeyCode": stroke.windowsVirtualKeyCode, "nativeVirtualKeyCode": stroke.nativeVirtualKeyCode]
    try await send(browser, "Input.dispatchKeyEvent", event.merging(["type": "keyDown", "text": stroke.text, "unmodifiedText": stroke.text]) { $1 }, progress: progress)
    try await send(browser, "Input.dispatchKeyEvent", event.merging(["type": "keyUp"]) { $1 }, progress: progress)
  }

  /// The field read again, after the page's handlers: one that didn't change stops the fill.
  private func readField(_ text: String, target: String, typing: Typing, name: String, browser: any BrowserHandle) async throws -> (line: String, data: [String: Any]) {
    let read: [String: Any]
    do {
      read = try await evaluate(browser, Self.typingReadScript(typing.key, typed: text), inContext: typing.context) as? [String: Any] ?? [:]
    } catch let failure as Failure {
      throw failure
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      // The value went, then the page navigated: its document, and Dew's world in it, are gone.
      read = ["status": "unverified", "why": "the page navigated after it went in"]
    }
    let status = DewFill.ReadBack(rawValue: read["status"] as? String ?? "") ?? .unverified
    let value = read["value"] as? String
    let line = DewFill.line(field: name.isEmpty ? target : name, status, why: read["why"] as? String, value: status == .accepted ? nil : value)
    if status == .unchanged { throw Failure(line) }
    var data: [String: Any] = ["target": target, "status": status.rawValue]
    if !name.isEmpty { data["field"] = name }
    if let value { data["value"] = value }
    return (line, data)
  }

  // MARK: Date and time fields

  /// `<input type=date|time|datetime-local|month|week>`: set to the value as the page's form sends it, checked first on a
  /// detached field of the same type (a value it can't take never empties the field), with the field focused from Dew's
  /// world and checked again after the page's focus handlers. Answers the value as the field writes it.
  private func setTemporal(_ text: String, typing: Typing, bound: BoundEditor, browser: any BrowserHandle, progress: InputProgress) async throws -> String {
    try await startSettleWatch(progress)
    try Task.checkCancellation()
    try refuseMovedPage(browser)
    // It changes the page: counted as sent from here (a dialog its handlers open is the page's answer to it).
    progress.started = true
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
    return answer["value"] as? String ?? text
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

  /// Names for what a fill says: a field by its label, never by what it holds (an editable box's text may be a secret).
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

  /// Holds what's at a point (`x,y`) as a ref or selector target is held (`self.__dewClick[key]`).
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

  /// What a press on the held target would reach: `list`, a drop-down list (or its label); `button`, something a press
  /// acts on (a button, a link, a box to tick), which filling must never do; else null.
  static func heldKindScript(key: String, x: Double, y: Double) -> String {
    #"""
    ((key, x, y) => {
      \#(pageHelpers)
      \#(typingKinds)
      const P = self.__dewClick && self.__dewClick[key];
      if (!P || !P.el) return null;
      const own = P.el.tagName === 'LABEL' && P.el.control ? P.el.control : P.el;
      if (own.tagName === 'SELECT') return 'list';
      const acts = 'a[href], button, summary, option, [role=button], [role=link], [role=checkbox], [role=radio], [role=switch], '
        + '[role=tab], [role=menuitem], [role=option]';
      const hit = deepHit(x, y);
      for (const el of [own, hit && composedContains(P.el, hit) ? hit : null]) {
        if (!el || el.isContentEditable || el.tagName === 'TEXTAREA') continue;
        if (el.tagName === 'INPUT') { if (!TEXTY.test(typeOf(el)) && !TEMPORAL.test(typeOf(el))) return 'button'; continue; }
        if (el.closest(acts)) return 'button';
      }
      return null;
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

  /// A point target (`x,y`) after the pointer moved: a press there still lands on what was held.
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
  static func heldCheckScript(key: String, expect: ClickExpectation?) -> String {
    #"""
    ((key, print) => {
      \#(pageHelpers)
      \#(gateFacts)
      \#(readyHelpers)
      const P = self.__dewClick && self.__dewClick[key];
      if (!P || !P.el.isConnected || !frameOffset(P.el)) return 'it went from the page';
      if (switchedOff(P.el)) return 'it was disabled';
      if (print !== null && JSON.stringify(gateFacts(P.el)) !== print) return 'it changed into something else';
      return null;
    })(\#(jsString(key)), \#(expect.map { jsString($0.print) } ?? "null"))
    """#
  }

  /// Binds the field the value goes to and keeps, in Dew's world (`self.__dewType[key]`), what the checks and the read need:
  /// the field, what it held, and whether it's a secret. Focus must be on the held target or a field it owns; a date or
  /// time field is the held one, unpressed. What a text field holds is selected, so the value replaces it.
  static func typingBindScript(key: String, held: String) -> String {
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
      const ids = (el, attr) => (el.getAttribute(attr) || '').split(/\s+/).filter(Boolean).map(id => el.ownerDocument.getElementById(id)).filter(Boolean);
      let el = deepActive();
      const P = self.__dewClick && self.__dewClick[held];
      if (!P || !P.el.isConnected) return { error: 'gone' };
      const h = P.el, own = h.tagName === 'LABEL' && h.control ? h.control : h;
      if (P.temporal) el = P.temporal;
      else {
        const owned = !!el && (el === h || el === own || composedContains(h, el) || inFrameOf(el, h)
          || ids(h, 'aria-controls').includes(el) || ids(h, 'aria-owns').includes(el));
        if (!owned) return { error: 'focus', name: fieldName(own), to: el && kindOf(el) !== 'nothing' ? where(el) : null };
      }
      const kind = kindOf(el);
      if (kind === 'nothing' || kind === 'other') return { error: 'not a field', to: where(el) };
      if (kind === 'frame') return { error: 'frame' };
      const name = fieldName(el);
      if ((kind === 'input' || kind === 'textarea' || kind === 'temporal') && (switchedOff(el) || el.readOnly)) return { error: 'readonly', name };
      const before = el.tagName === 'INPUT' || el.tagName === 'TEXTAREA' ? el.value : el.isContentEditable ? el.innerText : null;
      if (kind === 'input' || kind === 'textarea') el.select();
      else if (kind === 'editable') {
        const range = el.ownerDocument.createRange(), selection = el.ownerDocument.getSelection();
        range.selectNodeContents(el);
        selection.removeAllRanges();
        selection.addRange(range);
      }
      const T = S[key] = { el, kind, type: kind === 'temporal' ? typeOf(el) : null, before, doc: el.ownerDocument, secret: secretField(el) };
      T.signs = () => JSON.stringify([typeOf(el), ...['autocomplete', 'name', 'id', 'placeholder', 'aria-label'].map(a => el.getAttribute(a)),
        el.labels ? [...el.labels].map(l => l.textContent) : null]);
      T.check = () => {
        if (!T.el.isConnected || !frameOffset(T.el) || T.el.ownerDocument !== T.doc) return { stop: 'gone' };
        const a = deepActive();
        return a === T.el ? { ok: true, changed: !!T.sign && T.signs() !== T.sign } : { stop: 'focus', to: a && kindOf(a) !== 'nothing' ? where(a) : 'nothing (the page took it away)' };
      };
      // A number field holding what isn't a number reads as empty, and isn't.
      const empty = kind === 'editable' ? !el.hasChildNodes() : !before && !(el.validity && el.validity.badInput);
      return { kind, name, empty };
    })(\#(jsString(key)), \#(jsString(held)))
    """#
  }

  /// `{ok}` while the bound field has the focus, else `{stop, to}`. Small: it runs before each key.
  static func typingCheckScript(_ key: String) -> String {
    "(() => { const T = self.__dewType && self.__dewType[\(jsString(key))]; return T ? T.check() : { stop: 'navigated' }; })()"
  }

  /// The field read after the page's handlers have run: how it took `typed` (`DewFill.ReadBack`), and what it reads as
  /// unless it's a secret (when it was bound, or now). Never blurs it.
  static func typingReadScript(_ key: String, typed: String) -> String {
    #"""
    (async (key, typed) => {
      const T = self.__dewType && self.__dewType[key];
      if (!T) return { status: 'unverified', why: 'the page navigated' };
      await new Promise(done => setTimeout(done, 0));
      \#(pageHelpers)
      if (T.kind === 'widget' && !T.el.isContentEditable) return { status: 'unverified', why: "the page draws the field itself, so Dew can't read it" };
      if (!T.el.isConnected) return { status: 'unverified', why: 'the field went from the page' };
      const el = T.el, own = el.tagName === 'INPUT' || el.tagName === 'TEXTAREA', now = own ? el.value : el.innerText;
      // An editable box's own white space is the page's layout, not the text; a one-line field drops line breaks.
      const plain = s => own ? String(s).replace(/\r\n?/g, '\n') : String(s).replace(/\s+/g, ' ').trim();
      const want = plain(el.tagName === 'INPUT' ? typed.replace(/[\r\n]+/g, '') : typed), after = plain(now);
      const out = { status: after === want ? 'accepted' : after === plain(T.before) ? 'unchanged' : 'modified' };
      if (!T.secret && !secretField(el)) { const all = Array.from(now); out.value = all.length > 120 ? all.slice(0, 119).join('') + '…' : now; }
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
      T.before = el.value;
      if (deepActive() !== el) el.focus({ preventScroll: true });
      // The page's focus handlers ran: still the field that was bound, and it has the focus.
      if (!el.isConnected || !frameOffset(el) || el.ownerDocument !== T.doc || deepActive() !== el || typeOf(el) !== type) {
        const a = deepActive();
        return { error: el.isConnected ? 'moved' : 'gone', to: a && a !== a.ownerDocument.body ? where(a) : 'nothing' };
      }
      if (switchedOff(el) || el.readOnly) return { error: 'readonly' };
      // Judged, and it says it's something else since.
      if (T.sign && T.signs() !== T.sign) return { error: 'moved', to: where(el) + ' (it changed into something else)' };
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
