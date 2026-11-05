import AppKit
import DewCore

/// Page content and input for `dew`: JavaScript in the page, and clicks, typing and keys sent through the page's
/// DevTools protocol (`BrowserHandle.devToolsMethod`), which reach the page whether or not Dew is in front (`wake`).
extension DewCommands {
  /// Runs `script` in the page; the result, decoded from JSON (nil for undefined).
  func evaluate(_ browser: any BrowserHandle, _ script: String) async throws -> Any? {
    guard let json = try await browser.evaluateJavaScript(script), let data = json.data(using: .utf8) else { return nil }
    return try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
  }

  static func jsString(_ text: String) -> String {
    (try? JSONSerialization.data(withJSONObject: text, options: [.fragmentsAllowed])).map { String(decoding: $0, as: UTF8.self) } ?? "\"\""
  }

  // MARK: Reading

  func javaScript(_ args: DewArguments) async throws -> Output {
    guard let script = args.rest(from: 0), !script.isEmpty else { throw Failure("usage: dew js <script>  (or: echo 'script' | dew js -)", code: 2) }
    let page = try tab(args[option: "tab"])
    let browser = try await browser(page)
    return try await answering(page, midway: "a dialog opened while the script was running, so it may have done part of its work") { [self] in
      let result: Any?
      do {
        result = try await evaluate(browser, script)
      } catch {
        throw Failure("\(error)")
      }
      switch result {
      case nil, is NSNull: return Output("undefined", data: NSNull())
      case let text as String: return Output(text, data: text)
      default: return Output(Self.json(result!), data: result!)
      }
    }
  }

  func text(_ args: DewArguments, html: Bool) async throws -> Output {
    let page = try tab(args[option: "tab"])
    let browser = try await browser(page)
    let selector = args[option: "selector"] ?? args.positionals.first
    let target = selector.map { "document.querySelector(\(Self.jsString($0)))" } ?? (html ? "document.documentElement" : "document.body")
    let property = html ? "outerHTML" : "innerText"
    return try await answering(page) { [self] in
      let value = try await evaluate(browser, "(() => { const el = \(target); return el ? el.\(property) : null })()")
      guard let text = value as? String else { throw Failure(selector.map { "nothing matches \($0)" } ?? "the page has no document yet") }
      return Output(text, data: text)
    }
  }

  /// What can be clicked or typed into (on screen, or everywhere with `all`), with the refs `dew snapshot` gives them:
  /// the same registry in Dew's world (`refRegistry`), so `@3` is one thing whichever listed it. A few cheap queries, not
  /// the snapshot's walk.
  static func elementsScript(start: Int, all: Bool) -> String {
    #"""
    ((all) => {
      const t0 = performance.now();
      \#(refRegistry(start: start))
      \#(pageHelpers)
      const selector = 'a[href], button, input, textarea, select, summary, [contenteditable=""], [contenteditable="true"], '
        + '[role=button], [role=link], [role=checkbox], [role=radio], [role=tab], [role=menuitem], [role=option], '
        + '[role=switch], [role=combobox], [role=textbox], [role=searchbox], [onclick], [tabindex]:not([tabindex="-1"])';
      const out = [], chosen = new Set(), active = deepActive();
      for (const el of document.querySelectorAll(selector)) {
        if (el.tagName === 'INPUT' && el.type === 'hidden') continue;
        const r = el.getBoundingClientRect();
        if (r.width < 2 || r.height < 2) continue;
        const style = getComputedStyle(el);
        if (style.visibility === 'hidden' || style.display === 'none' || parseFloat(style.opacity) === 0) continue;
        const onScreen = r.bottom > 0 && r.right > 0 && r.top < innerHeight && r.left < innerWidth;
        if (!all && !onScreen) continue;
        if (!['INPUT', 'TEXTAREA', 'SELECT', 'BUTTON'].includes(el.tagName)) {
          let nested = false;
          for (let p = el.parentElement; p && !nested; p = p.parentElement) nested = chosen.has(p);
          if (nested) continue;
        }
        chosen.add(el);
        const role = roleOf(el) || 'clickable';
        const item = { ref: refOf(el), role, name: nameOf(el, role), x: Math.round(r.left + r.width / 2), y: Math.round(r.top + r.height / 2),
                       width: Math.round(r.width), height: Math.round(r.height), onScreen };
        if (el.tagName === 'A' && el.href) item.href = el.href;
        const value = valueOf(el, role);
        if (value !== undefined) item.value = value;
        const states = statesOf(el, active);
        if (states.length) item.states = states;
        if (states.includes('disabled')) item.disabled = true;
        if (states.includes('checked')) item.checked = true;
        if (states.includes('focused')) item.focused = true;
        out.push(item);
      }
      return { doc: R.doc, next: R.next, url: location.href, title: document.title, scrollY: Math.round(scrollY),
               scrollHeight: document.documentElement.scrollHeight, viewport: [innerWidth, innerHeight], elements: out,
               ms: Math.round((performance.now() - t0) * 10) / 10 };
    })(\#(all))
    """#
  }

  func elements(_ args: DewArguments) async throws -> Output {
    let page = try tab(args[option: "tab"])
    let browser = try await browser(page)
    return try await answering(page) { [self] in
      let answer = try await givingRefs { [self] start in try await evaluateInDewWorld(browser, Self.elementsScript(start: start, all: args.has("all"))) }
      return try listElements(answer)
    }
  }

  private func listElements(_ answer: Any?) throws -> Output {
    guard let result = answer as? [String: Any],
          let elements = result["elements"] as? [[String: Any]] else { throw Failure("the page has no document yet") }
    var rows: [[String]] = []
    for e in elements {
      var detail = (e["href"] as? String).map { Self.clip($0, 50) } ?? ""
      if let value = e["value"] as? String { detail = "= \(Self.jsString(value))" }
      var flags: [String] = []
      if e["focused"] as? Bool == true { flags.append("focused") }
      if e["disabled"] as? Bool == true { flags.append("disabled") }
      if e["checked"] as? Bool == true { flags.append("checked") }
      for state in e["states"] as? [String] ?? [] where !["focused", "disabled", "checked"].contains(state) { flags.append(state) }
      if e["onScreen"] as? Bool == false { flags.append("off screen") }
      rows.append(["@\(e["ref"] ?? "")", "\(e["role"] ?? "")", Self.clip("\(e["name"] ?? "")", 50), detail, flags.joined(separator: ",")])
    }
    let header = "\(result["title"] as? String ?? "") — \(result["url"] as? String ?? "")\n"
      + "scrolled \(result["scrollY"] ?? 0) of \(result["scrollHeight"] ?? 0)px; viewport \((result["viewport"] as? [Int])?.map(String.init).joined(separator: "×") ?? "")\n"
    var data = result
    data["untrusted"] = "names and values are the page's own words"
    return Output(header + (rows.isEmpty ? "nothing to click on screen (dew elements --all, dew scroll)" : Self.table(rows)), data: data)
  }

  // MARK: Input

  /// How long a page stays awake after the last input: an agent's click, look and next click shouldn't flip it hidden and
  /// back each time (the page sees `visibilitychange`, and what closes on losing focus would close).
  static let awakeFor: Duration = .seconds(30)

  /// Chromium holds a hidden page's input: the DevTools calls answer after some seconds and the page sees nothing. Hidden
  /// is a page behind another, but also every page of a window that's covered or of a hidden app (without
  /// `--disable-backgrounding-occluded-windows`, which only test runs pass). Focus emulation counts as a capture, and a
  /// page being captured is treated as visible, with or without a window, so it stays on while the page is being
  /// driven (`awakeFor`). `setVisible` doesn't do it (tried, 2026-10-31): a page with no window stays hidden.
  func wake(_ summary: TabSummary, _ browser: any BrowserHandle) async throws {
    if awakePages[summary.id] != nil { stayAwake(summary) }
    guard try await evaluate(browser, "document.hidden") as? Bool == true else { return }
    _ = try await browser.devToolsMethod("Emulation.setFocusEmulationEnabled", params: ["enabled": true])
    stayAwake(summary)
    let started = Date()
    while try await evaluate(browser, "document.hidden") as? Bool == true {
      guard Date().timeIntervalSince(started) < 2 else {
        throw Failure("that page won't wake up, so it can't take clicks or keys: \(try showingAdvice(summary))")
      }
      try await Task.sleep(for: .milliseconds(30))
    }
  }

  /// (Re)starts the time until `wake` is undone. By the page's id: nothing here should keep a closed page's browser.
  private func stayAwake(_ summary: TabSummary) {
    awakePages[summary.id]?.cancel()
    awakePages[summary.id] = Task { @MainActor [weak self] in
      try? await Task.sleep(for: Self.awakeFor)
      guard !Task.isCancelled, let self else { return }
      awakePages[summary.id] = nil
      guard let tab = try? browserTab(summary), let browser = try? app.runtime.browser(for: tab) else { return }
      _ = try? await browser.devToolsMethod("Emulation.setFocusEmulationEnabled", params: ["enabled": false])
    }
  }

  /// What shows a hidden page: `dew go` for one behind another page, not for a window that's covered or a hidden app.
  func showingAdvice(_ summary: TabSummary) throws -> String {
    let window = try app.runtime.browser(for: browserTab(summary))?.view.window
    if NSApp.isHidden || window?.occlusionState.contains(.visible) == false {
      return "Dew's window is hidden or covered, so show it (dew go won't help)"
    }
    return "dew go \(Self.shortID(summary.id)) first"
  }

  /// How long a page gets to answer before any input is sent.
  static let pageAnswersWithin: Double = 10

  /// How far an input command got. `started`: something has gone to the page. `output`: all of it has, so what happens
  /// next is the page's doing.
  @MainActor final class InputProgress {
    var started = false
    var output: Output?
    /// `--settled`: starts the watch just before the first event goes, so a target that's refused costs nothing.
    var settling: (@MainActor () async throws -> any PageSettling)?
    var watch: (any PageSettling)?
  }

  /// Runs a command that needs the page's answer, without waiting on a page that can't give one: one with an alert open
  /// runs nothing until it's answered, and what's asked of it runs then. So with one open, `body` never starts. One that
  /// opens later stops the command at once, as does the tool leaving (cancelled), and with `input` a page that doesn't
  /// answer in time. `send` sends nothing more after that, and what's said is what happened: what has gone can't be undone,
  /// so a retry would repeat it.
  func answering(_ summary: TabSummary, input: InputProgress? = nil, midway: String = "a dialog opened before the page answered",
                 _ body: @escaping @MainActor () async throws -> Output) async throws -> Output {
    if let question = pageDialog(of: summary) {
      throw Failure("the page is waiting on its dialog, so nothing was done: \(question) (dew dialog accept or dismiss answers it)")
    }
    let race = Race<Output>()
    var work: Task<Void, Never>?, watch: Task<Void, Never>?
    defer {
      work?.cancel()
      watch?.cancel()
    }
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        race.continuation = continuation
        work = Task { @MainActor in
          do { race.finish(.success(try await body())) } catch { race.finish(.failure(error)) }
        }
        watch = Task { @MainActor [self] in
          let started = Date()
          while !Task.isCancelled {
            if let question = pageDialog(of: summary) {
              if var sent = input?.output {
                sent.text += "\nthe page is asking: \(question) (dew dialog answers it)"
                if var data = sent.data as? [String: Any] {
                  data["dialog"] = question
                  sent.data = data
                }
                race.finish(.success(sent))
              } else {
                let what = input.map { $0.started ? "a dialog opened partway through, so part of this reached the page (trying again repeats that) and the rest wasn't sent"
                                                  : "a dialog opened before anything was sent" } ?? midway
                race.finish(.failure(Failure("\(what): \(question) (dew dialog accept or dismiss answers it)")))
              }
              return
            }
            if let input, !input.started, Date().timeIntervalSince(started) > Self.pageAnswersWithin {
              race.finish(.failure(Failure("the page isn't answering (a script still running?), so nothing was sent")))
              return
            }
            try? await Task.sleep(for: .milliseconds(50))
          }
        }
      }
    } onCancel: {
      Task { @MainActor in race.finish(.failure(CancellationError())) }
    }
  }

  /// The alert, confirm or prompt `summary`'s page is waiting on, wherever it's shown.
  func pageDialog(of summary: TabSummary) -> String? {
    guard let app = try? app else { return nil }
    let presenters = [app.modals] + app.effects.miniWindowTabs.compactMap { app.effects.miniWindows.modals(for: $0.id) }
    for presenter in presenters {
      if let dialog = presenter.jsDialog(of: summary.id) { return Self.questionName(dialog) }
    }
    return nil
  }

  /// One DevTools input event, unless the command has given up by now.
  func send(_ browser: any BrowserHandle, _ method: String, _ params: [String: any Sendable], progress: InputProgress) async throws {
    try Task.checkCancellation()
    if !progress.started, let settling = progress.settling {
      progress.settling = nil
      let watch = try await settling()
      progress.watch = watch
      // Given up on meanwhile: the command's own cleanup may already have run.
      if Task.isCancelled { watch.cancel(); throw CancellationError() }
    }
    progress.started = true
    _ = try await browser.devToolsMethod(method, params: params)
  }

  // MARK: Pointing

  /// The viewport point (CSS pixels) of `target`: `@3`, `x,y`, `text=Sign in`, or a CSS selector; scrolled into view. A
  /// ref is checked first (`refPoint`): one that's stale or covered is refused rather than clicking what's there now.
  func point(of target: String, in browser: any BrowserHandle, page: TabSummary) async throws -> (x: Double, y: Double, label: String) {
    switch DewArguments.coordinates(target) {
    case .point(let x, let y): return (x, y, "\(Int(x)),\(Int(y))")
    case .unusable: throw Failure("\(target) isn't a usable point", code: 2)
    case .none: break
    }
    if target.hasPrefix("@") {
      guard let n = Int(target.dropFirst()), n > 0 else { throw Failure("\(target) isn't a ref: refs are @1, @2… from dew snapshot", code: 2) }
      return try await refPoint(n, page: page, browser: browser)
    }
    let find: String
    if target.lowercased().hasPrefix("text=") {
      find = Self.textFinder(Self.jsString(String(target.dropFirst(5)).lowercased()))
    } else {
      find = "document.querySelector(\(Self.jsString(target)))"
    }
    let script = """
      (() => {
        const el = \(find);
        if (!el) return null;
        el.scrollIntoView({ block: 'center', inline: 'center', behavior: 'instant' });
        const r = el.getBoundingClientRect();
        const name = String(el.getAttribute('aria-label') || el.innerText || el.value || el.tagName).replace(/\\s+/g, ' ').trim().slice(0, 60);
        return { x: r.left + r.width / 2, y: r.top + r.height / 2, name };
      })()
      """
    guard let found = try await evaluate(browser, script) as? [String: Any], let x = found["x"] as? Double, let y = found["y"] as? Double else {
      throw Failure("nothing on the page matches \(target)")
    }
    return (x, y, found["name"] as? String ?? target)
  }

  /// The element `text=<want>` names (`want` a JS expression, lower case): what can be clicked before anything else, and
  /// the smallest match: a wrapper holds its children's text too, and clicking the middle of one would click whatever is
  /// there. A pick's `text=` target is checked with the same rule (`AgentPickScripts`).
  static func textFinder(_ want: String) -> String {
    """
    (() => {
      const want = \(want);
      const clickable = [...document.querySelectorAll('a, button, [role=button], [role=link], [role=tab], [role=menuitem], input[type=submit], input[type=button], label, summary, [onclick]')];
      const everything = [...document.querySelectorAll('body *')];
      const label = el => String(el.getAttribute('aria-label') || el.innerText || el.value || '').replace(/\\s+/g, ' ').trim().toLowerCase();
      const area = el => { const r = el.getBoundingClientRect(); return r.width * r.height; };
      const shown = el => { const r = el.getBoundingClientRect(); return r.width > 1 && r.height > 1 && getComputedStyle(el).visibility !== 'hidden'; };
      const smallest = (list, test) => list.filter(el => test(label(el)) && shown(el)).sort((a, b) => area(a) - area(b))[0];
      const exact = text => text === want, contains = text => text.includes(want);
      return smallest(clickable, exact) || smallest(clickable, contains) || smallest(everything, exact) || smallest(everything, contains);
    })()
    """
  }

  /// What click, type and key share: the page awake, what stops them (`answering`), `--wait` and `--settled` after. The
  /// settle watch starts just before the first event (`send`), so it sees the requests the input starts, and a target that's
  /// refused never starts one; whatever fails after that ends it.
  func pageInput(_ args: DewArguments, _ send: @escaping @MainActor (any BrowserHandle, TabSummary, InputProgress) async throws -> Output) async throws -> Output {
    let page = try tab(args[option: "tab"])
    let browser = try await browser(page)
    let wait = try inputWait(args, page)
    let began = Date()
    let settles = args.has("settled")
    // A bad --timeout is refused before anything is sent.
    _ = try timeout(args)
    let progress = InputProgress()
    if settles { progress.settling = { [self] in try await beginSettling(page, browser) } }
    defer { progress.watch?.cancel() }
    return try await answering(page, input: progress) { [self] in
      try await wake(page, browser)
      let output = try await send(browser, page, progress)
      try await wait()
      if let watch = progress.watch { return try await settled(output, watch, args, began: began) }
      return output
    }
  }

  func click(_ args: DewArguments) async throws -> Output {
    guard let target = args.rest(from: 0) else { throw Failure("usage: dew click <@n | css | text=… | x,y>", code: 2) }
    return try await pageInput(args) { [self] browser, page, progress in
      let point = try await point(of: target, in: browser, page: page)
      let output = Output("clicked \(point.label) at \(Int(point.x)),\(Int(point.y))", data: ["x": point.x, "y": point.y, "target": point.label])
      let button = args.has("right") ? "right" : "left"
      let count = args.has("double") ? 2 : 1
      let base: [String: any Sendable] = ["x": point.x, "y": point.y, "button": button, "pointerType": "mouse"]
      try await send(browser, "Input.dispatchMouseEvent", base.merging(["type": "mouseMoved", "button": "none"]) { $1 }, progress: progress)
      for click in 1...count {
        try await send(browser, "Input.dispatchMouseEvent", base.merging(["type": "mousePressed", "clickCount": click]) { $1 }, progress: progress)
        if click == count { progress.output = output }
        try await send(browser, "Input.dispatchMouseEvent", base.merging(["type": "mouseReleased", "clickCount": click]) { $1 }, progress: progress)
      }
      return output
    }
  }

  func type(_ args: DewArguments) async throws -> Output {
    guard let text = args.rest(from: 0) else { throw Failure("usage: dew type <text> [--into <@n | css>]", code: 2) }
    let output = Output("typed \(text.count) characters" + (args.has("submit") ? " and pressed Return" : ""), data: ["typed": text.count])
    return try await pageInput(args) { [self] browser, page, progress in
      if let into = args[option: "into"] {
        let point = try await point(of: into, in: browser, page: page)
        let base: [String: any Sendable] = ["x": point.x, "y": point.y, "button": "left", "clickCount": 1]
        try await send(browser, "Input.dispatchMouseEvent", base.merging(["type": "mousePressed"]) { $1 }, progress: progress)
        try await send(browser, "Input.dispatchMouseEvent", base.merging(["type": "mouseReleased"]) { $1 }, progress: progress)
      }
      if !args.has("submit") { progress.output = output }
      try await send(browser, "Input.insertText", ["text": text], progress: progress)
      if args.has("submit") {
        progress.output = output
        try await sendKey(DewKeys.parse("return")!, to: browser, progress: progress)
      }
      return output
    }
  }

  func key(_ args: DewArguments) async throws -> Output {
    guard let text = args.rest(from: 0) else { throw Failure("usage: dew key <keys> (enter, escape, tab, cmd+a, down)", code: 2) }
    // Several keys in one go: "down down enter".
    let combos = text.split(separator: " ").map(String.init)
    let shortcuts = combos.compactMap(DewKeys.parse)
    guard shortcuts.count == combos.count, !shortcuts.isEmpty else { throw Failure("\"\(text)\" isn't a key combination", code: 2) }
    let names = shortcuts.map(\.dewDescription)
    let output = Output("pressed \(names.joined(separator: " ")) in the page", data: ["keys": names])
    return try await pageInput(args) { [self] browser, _, progress in
      for (index, shortcut) in shortcuts.enumerated() {
        if index == shortcuts.count - 1 { progress.output = output }
        try await sendKey(shortcut, to: browser, progress: progress)
      }
      return output
    }
  }

  /// `Input.dispatchKeyEvent` down / up for a key combination, with the DOM key, code and key code a Mac keyboard
  /// gives; the editing shortcuts (⌘A, ⌘C…) carry their editor command, as Chrome's own key handling does.
  func sendKey(_ shortcut: Shortcut, to browser: any BrowserHandle, progress: InputProgress) async throws {
    let named: [ShortcutKey: (key: String, code: String, keyCode: Int, text: String?)] = [
      .return: ("Enter", "Enter", 13, "\r"), .tab: ("Tab", "Tab", 9, nil), .escape: ("Escape", "Escape", 27, nil),
      .delete: ("Backspace", "Backspace", 8, nil), .deleteForward: ("Delete", "Delete", 46, nil), .space: (" ", "Space", 32, " "),
      .leftArrow: ("ArrowLeft", "ArrowLeft", 37, nil), .upArrow: ("ArrowUp", "ArrowUp", 38, nil),
      .rightArrow: ("ArrowRight", "ArrowRight", 39, nil), .downArrow: ("ArrowDown", "ArrowDown", 40, nil),
      .home: ("Home", "Home", 36, nil), .end: ("End", "End", 35, nil), .pageUp: ("PageUp", "PageUp", 33, nil),
      .pageDown: ("PageDown", "PageDown", 34, nil),
    ]
    let m = shortcut.modifiers
    var modifiers = 0
    if m.contains(.option) { modifiers |= 1 }
    if m.contains(.control) { modifiers |= 2 }
    if m.contains(.command) { modifiers |= 4 }
    if m.contains(.shift) { modifiers |= 8 }
    var key: String, code: String, keyCode: Int, text: String?
    if let entry = named[shortcut.key] {
      (key, code, keyCode, text) = entry
    } else {
      let character = String(shortcut.key.character)
      key = m.contains(.shift) ? character.uppercased() : character
      let upper = character.uppercased()
      if let scalar = upper.unicodeScalars.first, upper.count == 1, ("A"..."Z").contains(upper) {
        code = "Key\(upper)"; keyCode = Int(scalar.value)
      } else if let digit = Int(character) {
        code = "Digit\(digit)"; keyCode = 48 + digit
      } else {
        code = ""; keyCode = Int(character.unicodeScalars.first?.value ?? 0)
      }
      text = key
    }
    // ⌘ / ⌃ combinations type nothing.
    if m.contains(.command) || m.contains(.control) { text = nil }
    var down: [String: any Sendable] = ["type": text == nil ? "rawKeyDown" : "keyDown", "modifiers": modifiers, "key": key, "code": code,
                                        "windowsVirtualKeyCode": keyCode, "nativeVirtualKeyCode": keyCode]
    if let text { down["text"] = text; down["unmodifiedText"] = text }
    if m == .command, let command = ["a": "selectAll", "c": "copy", "x": "cut", "v": "paste", "z": "undo"][String(shortcut.key.character)] {
      down["commands"] = [command]
    } else if m == [.command, .shift], shortcut.key.character == "z" {
      down["commands"] = ["redo"]
    }
    try await send(browser, "Input.dispatchKeyEvent", down, progress: progress)
    try await send(browser, "Input.dispatchKeyEvent", ["type": "keyUp", "modifiers": modifiers, "key": key, "code": code,
                                                       "windowsVirtualKeyCode": keyCode, "nativeVirtualKeyCode": keyCode], progress: progress)
  }

  func scroll(_ args: DewArguments) async throws -> Output {
    let page = try tab(args[option: "tab"])
    let browser = try await browser(page)
    let amount = args.positionals.first?.lowercased() ?? "600"
    let dy: Double?
    if amount == "top" || amount == "bottom" {
      dy = nil
    } else {
      guard let number = DewArguments.number(amount) else { throw Failure("usage: dew scroll [<dy> | top | bottom]", code: 2) }
      dy = number
    }
    let progress = InputProgress()
    let selector = args[option: "selector"]
    return try await answering(page, input: progress) { [self] in
      var scroller = "page"
      var position: [Int]
      if let dy {
        try await wake(page, browser)
        var x = 0.0, y = 0.0
        if let selector {
          (x, y, _) = try await point(of: selector, in: browser, page: page)
        } else if let size = try await evaluate(browser, "[innerWidth / 2, innerHeight / 2]") as? [Double], size.count == 2 {
          (x, y) = (size[0], size[1])
        }
        scroller = try await evaluate(browser, Self.scrollerScript(x: x, y: y, dy: dy)) as? String ?? "page"
        let reading = Self.scrollReading(of: scroller)
        let before = try await evaluate(browser, reading) as? [Int] ?? []
        try await send(browser, "Input.dispatchMouseEvent", ["type": "mouseWheel", "x": x, "y": y, "deltaX": 0, "deltaY": dy], progress: progress)
        // It moves a moment later: report where it stops, not where it was. A page with no window draws about once a second
        // and a wheel takes it a few of those, more on a busy Mac. The page may refuse to move, so it has a limit; what's
        // already at its end won't move at all.
        position = before
        let canMove = before.count == 3 && min(max(Double(before[0]) + dy, 0), Double(before[1] - before[2])) != Double(before[0])
        let limit: TimeInterval = !canMove ? 0 : browser.view.window == nil ? 10 : 1
        let started = Date()
        while Date().timeIntervalSince(started) < limit {
          try await Task.sleep(for: .milliseconds(50))
          let next = try await evaluate(browser, reading) as? [Int] ?? []
          if next == position, next.first != before.first { break }
          position = next
        }
      } else {
        if let selector {
          let (x, y, _) = try await point(of: selector, in: browser, page: page)
          scroller = try await evaluate(browser, Self.scrollerScript(x: x, y: y, dy: 0)) as? String ?? "page"
          if scroller == "frame" { throw Failure("\(selector) is a frame: dew scroll top and bottom can't reach inside one") }
        }
        progress.started = true
        let target = scroller == "page" ? "window" : Self.scrollerInPage
        let end = scroller == "page" ? "document.documentElement.scrollHeight" : "\(Self.scrollerInPage).scrollHeight"
        _ = try await evaluate(browser, "\(target).scrollTo({ top: \(amount == "top" ? "0" : end), behavior: 'instant' })")
        position = try await evaluate(browser, Self.scrollReading(of: scroller)) as? [Int] ?? []
      }
      guard position.count == 3 else {
        return Output(scroller == "frame" ? "scrolled inside a frame (dew can't see how far)" : "scrolled", data: scroller == "frame" ? ["scroller": "frame"] : [:])
      }
      var data: [String: Any] = ["scrollY": position[0], "scrollHeight": position[1], "viewportHeight": position[2]]
      if scroller != "page" { data["scroller"] = scroller }
      let text = scroller == "page" ? "scrolled to \(position[0]) of \(position[1])px (viewport \(position[2])px)"
        : "scrolled \(scroller) to \(position[0]) of \(position[1])px (\(position[2])px showing)"
      return Output(text, data: data)
    }
  }

  /// Where `scrollerScript` leaves what it found: a symbol, so nothing on the page changes or trips over it.
  static let scrollerInPage = "window[Symbol.for('dew.scroller')]"

  /// What a wheel at a point moves: the nearest thing under it that scrolls and has room that way (with `dy` 0, room either
  /// way), else the page. A long page's `scrollY` says nothing about a box inside it, and on a page whose content scrolls
  /// in a box it never changes. Answers `page`, `frame` (its own document, which this can't see into) or the box's name.
  static func scrollerScript(x: Double, y: Double, dy: Double) -> String {
    """
    (() => {
      const html = document.documentElement;
      let el = document.elementFromPoint(\(x), \(y));
      while (el && el.shadowRoot) {
        const inner = el.shadowRoot.elementFromPoint(\(x), \(y));
        if (!inner || inner === el) break;
        el = inner;
      }
      if (el && ['IFRAME', 'FRAME', 'EMBED', 'OBJECT'].includes(el.tagName)) return 'frame';
      for (; el && el !== html && el !== document.scrollingElement; el = el.parentElement || el.getRootNode().host) {
        // A body's overflow is the page's unless the root has its own.
        if (el === document.body && getComputedStyle(html).overflowY === 'visible') continue;
        const overflow = getComputedStyle(el).overflowY;
        if (overflow !== 'auto' && overflow !== 'scroll') continue;
        const most = el.scrollHeight - el.clientHeight;
        const room = \(dy) > 0 ? most - el.scrollTop : \(dy) < 0 ? el.scrollTop : most;
        if (room < 1) continue;
        \(scrollerInPage) = el;
        return el.tagName.toLowerCase() + (el.id ? '#' + el.id : '');
      }
      return 'page';
    })()
    """
  }

  /// Where `scroller` (from `scrollerScript`) is: [position, full height, height showing]. Nothing for a frame.
  static func scrollReading(of scroller: String) -> String {
    switch scroller {
    case "page": "[Math.round(scrollY), document.documentElement.scrollHeight, innerHeight]"
    case "frame": "[]"
    default: "(el => [Math.round(el.scrollTop), el.scrollHeight, el.clientHeight])(\(scrollerInPage))"
    }
  }
}
