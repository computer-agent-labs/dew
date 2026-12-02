import AppKit
import WebKit
import XCTest
@testable import DewCore

/// The `DEW_FIELDS_CLICK` measurement switch (`FieldsClick`): what each mode saves and misses, pinned. Both scripts
/// run, as Dew ships them, with the shared detector, in
/// a WKWebView, mostly on patch 0026's native path (`PageScriptInjection.nativeFormSignalStandIn`, as on E26); a few
/// cases also on design B (no native signal, the release engine). Each case asserts the outcome per mode, and a miss
/// is asserted as a miss on purpose: it is a save `flag` / `gated` would lose against `always` (today), which
/// `PasswordsPageScriptDOMTests` / `AutofillPageScriptDOMTests` keep checking unchanged.
///
/// What the modes miss, in short: `flag` and `gated` miss a click page script sends in the same task that drew its
/// form (or turned a box into a password box), before any wake looks again; on design B also a type flip with no other
/// change (B has no type watch). A click with its `pointerdown` first (a person's) is seen. `absent` misses every
/// click-only save; a form taken away is still saved by every mode.
///
/// `narrow` is `gated` with the address / card script armed only by a form control the detector can read as a
/// field: every save above is the same as `gated`'s, and a form holding only search boxes (Speedometer's Complex-DOM
/// sidebar), hidden inputs or checkboxes doesn't arm it; nothing such a form holds can be saved by a click.
@MainActor
final class FieldsClickDOMTests: XCTestCase {
  final class Recorder: NSObject, WKScriptMessageHandler {
    var messages: [(name: String, type: String)] = []
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
      guard let envelope = message.body as? [String: Any], let name = envelope["name"] as? String,
            let body = envelope["body"] as? String,
            let object = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any],
            let type = object["type"] as? String else { return }
      messages.append((name, type))
    }
    func has(_ name: String, _ type: String) -> Bool { messages.contains { $0.name == name && $0.type == type } }
  }

  private var webView: WKWebView!
  private var recorder: Recorder!
  private var waiter: PasswordsPageScriptDOMTests.LoadWaiter!

  /// The bridge stand-in, and a count of the `click` listeners on `window` and `document` (`__clicks`): the scripts
  /// take `addEventListener` / `removeEventListener` after this runs, so theirs are counted too. Guarded so WebKit's
  /// document-start re-injection during `document.open()`/`document.write()` never wipes `__clicks` or double-wraps.
  private static let shim = """
    if (!window.__clicksShim) {
      window.__clicksShim = true;
      window.__clicks = { window: 0, document: 0 };
      (function () {
        var add = EventTarget.prototype.addEventListener, remove = EventTarget.prototype.removeEventListener;
        function where(t) { return t === window ? 'window' : t === document ? 'document' : null; }
        EventTarget.prototype.addEventListener = function (type) {
          var w = where(this); if (type === 'click' && w) window.__clicks[w]++;
          return add.apply(this, arguments);
        };
        EventTarget.prototype.removeEventListener = function (type) {
          var w = where(this); if (type === 'click' && w) window.__clicks[w]--;
          return remove.apply(this, arguments);
        };
      })();
      window.dew = { postMessage: function (n, b) { window.webkit.messageHandlers.dew.postMessage({ name: n, body: b }); } };
    }
    """

  override func tearDown() async throws {
    webView?.configuration.userContentController.removeAllScriptMessageHandlers()
    webView?.navigationDelegate = nil
    webView = nil
  }

  enum Order: String { case passwordsFirst, autofillFirst }

  private func load(_ body: String, mode: FieldsClick, native: Bool = true, order: Order = .passwordsFirst) async throws {
    webView?.configuration.userContentController.removeAllScriptMessageHandlers()
    let configuration = WKWebViewConfiguration()
    recorder = Recorder()
    configuration.userContentController.add(recorder, name: "dew")
    var sources = [Self.shim]
    if native { sources.append(PageScriptInjection.nativeFormSignalStandIn) }
    let passwords = PasswordsPageScript.userScript(fieldsClick: mode), autofill = AutofillPageScript.userScript(fieldsClick: mode)
    sources += PageScriptInjection.evaluations(order == .passwordsFirst ? [passwords, autofill] : [autofill, passwords]).map { eval in
      let trimmed = eval.source.trimmingCharacters(in: .whitespacesAndNewlines)
      let expr = trimmed.hasSuffix(";") ? String(trimmed.dropLast()) : trimmed
      return "window.__dewTestHooks = window.__dewTestHooks || {}; (function (h) { if (h) window.__dewTestHooks[\(Self.literal(eval.name))] = h; })(\(expr));"
    }
    for source in sources {
      configuration.userContentController.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: false))
    }
    webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600), configuration: configuration)
    waiter = PasswordsPageScriptDOMTests.LoadWaiter()
    webView.navigationDelegate = waiter
    webView.loadHTMLString("<!doctype html><html><body>\(body)</body></html>", baseURL: URL(string: "https://login.example.com/")!)
    try await until(what: "the page to load") { self.waiter.done }
    try await Task.sleep(for: .milliseconds(150))
  }

  private struct Timeout: Error, CustomStringConvertible { var description: String }

  /// Waits for `condition`, polling every 20 ms; past `timeout` it throws, so a stuck wait fails its test with a message
  /// instead of holding up the whole run.
  private func until(timeout: TimeInterval = 5, what: String, _ condition: () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
      guard Date() < deadline else {
        throw Timeout(description: "timed out after \(timeout) s waiting for \(what); messages: \((recorder?.messages ?? []).map { "\($0.name):\($0.type)" })")
      }
      try await Task.sleep(for: .milliseconds(20))
    }
  }

  @MainActor private final class Reply { var result: Result<Any?, any Error>? }

  /// Evaluates `script`, bounded: WebKit's completion handler, polled with a deadline, so a reply that never comes
  /// fails here instead of awaiting forever.
  @discardableResult
  private func js(_ script: String, timeout: TimeInterval = 5) async throws -> Any? {
    let reply = Reply()
    webView.evaluateJavaScript(script) { value, error in
      MainActor.assumeIsolated { reply.result = error.map { .failure($0) } ?? .success(value) }
    }
    try await until(timeout: timeout, what: "evaluateJavaScript(\(script.prefix(80)))") { reply.result != nil }
    return try reply.result!.get()
  }

  /// Whether `name`'s `type` message came within `within` seconds of now. A miss is waited out in full (the scripts
  /// capture a clicked form one task later; 600 ms is past any wake and the 400 ms card scan).
  private func came(_ name: String, _ type: String, within: TimeInterval = 0.6) async throws -> Bool {
    let deadline = Date().addingTimeInterval(within)
    while Date() < deadline {
      if recorder.has(name, type) { return true }
      try await Task.sleep(for: .milliseconds(20))
    }
    return recorder.has(name, type)
  }

  private func clicks() async throws -> [Int] {
    let value = try await js("[window.__clicks.window, window.__clicks.document]")
    return try XCTUnwrap(value as? [Int])
  }

  /// One case: loads `body` in each mode, runs `act`, and checks that `name`'s `type` came exactly where `saves` says.
  private func check(_ what: String, body: String, act: String, expect name: String, _ type: String, saves: [FieldsClick: Bool],
                     native: Bool = true, orders: [Order] = [.passwordsFirst], line: UInt = #line) async throws {
    for order in orders {
      for mode in FieldsClick.allCases {
        try await load(body, mode: mode, native: native, order: order)
        try await js(act + "; 0")
        let got = try await came(name, type)
        print("fields click: \(what) [\(native ? "native" : "design B"), \(order.rawValue)] \(mode.rawValue): \(got ? "saved" : "missed")")
        XCTAssertEqual(got, saves[mode], "\(what), \(mode.rawValue), \(native ? "native" : "design B"), \(order.rawValue)", line: line)
      }
    }
  }

  private static let field = "style='width:200px;height:20px'"
  private static let loginForm = """
    <form id='f' action='javascript:void(0)'><input id='u' name='username' type='text' \(field)><input id='p' type='password' \(field)>\
    <button id='go' type='button'>Sign in</button></form>
    """
  private static let addressForm = """
    <form id='a' action='javascript:void(0)'><input id='name' name='name' autocomplete='name' \(field)>\
    <input id='street' name='address' autocomplete='street-address' \(field)><input id='city' name='city' autocomplete='address-level2' \(field)>\
    <input id='zip' name='postcode' autocomplete='postal-code' \(field)><button id='buy' type='button'>Continue</button></form>
    """
  private static func literal(_ s: String) -> String {
    String(data: (try? JSONEncoder().encode(s)) ?? Data("\"\"".utf8), encoding: .utf8) ?? "\"\""
  }
  private static let drawLogin = "document.getElementById('host').innerHTML = \(literal(loginForm)); " +
    "document.getElementById('u').value = 'octo'; document.getElementById('p').value = 'hunter2'"
  private static let drawAddress = "document.getElementById('host').innerHTML = \(literal(addressForm)); " +
    "[['name', 'Ada Lovelace'], ['street', '12 Main St'], ['city', 'Springfield'], ['zip', '12345']]" +
    ".forEach(function (f) { document.getElementById(f[0]).value = f[1]; })"

  private static let notAbsent: [FieldsClick: Bool] = [.always: true, .flag: true, .gated: true, .absent: false, .narrow: true]
  private static let alwaysOnly: [FieldsClick: Bool] = [.always: true, .flag: false, .gated: false, .absent: false, .narrow: false]
  private static let noMode: [FieldsClick: Bool] = [.always: false, .flag: false, .gated: false, .absent: false, .narrow: false]

  // MARK: The sources

  /// Unset is `narrow`; `always` is the unmodified scripts byte for byte; each other mode builds (every anchor found once) and differs.
  func testTheDefaultIsNarrowAndEveryModeBuilds() {
    XCTAssertEqual(FieldsClick.parse(nil), .narrow)
    XCTAssertEqual(FieldsClick.parse(""), .narrow)
    XCTAssertEqual(FieldsClick.parse("GATED"), .narrow, "unknown values are the default")
    XCTAssertEqual(FieldsClick.parse("always"), .always)
    XCTAssertEqual(FieldsClick.parse("gated"), .gated)
    XCTAssertEqual(FieldsClick.parse("narrow"), .narrow)
    XCTAssertEqual(PasswordsPageScript.userScript(fieldsClick: .always).source, PasswordsPageScript.loginSource)
    XCTAssertEqual(AutofillPageScript.userScript(fieldsClick: .always).source, AutofillPageScript.script)
    if ProcessInfo.processInfo.environment[FieldsClick.environmentKey] == nil {
      XCTAssertEqual(PasswordsPageScript.userScript, PasswordsPageScript.userScript(fieldsClick: .narrow))
      XCTAssertEqual(AutofillPageScript.userScript, AutofillPageScript.userScript(fieldsClick: .narrow))
    }
    for mode in FieldsClick.allCases where mode != .always {
      let login = PasswordsPageScript.userScript(fieldsClick: mode).source, autofill = AutofillPageScript.userScript(fieldsClick: mode).source
      XCTAssertNotEqual(login, PasswordsPageScript.loginSource, mode.rawValue)
      XCTAssertNotEqual(autofill, AutofillPageScript.script, mode.rawValue)
      XCTAssertTrue(login.contains("DEW_FIELDS_CLICK=\(mode.rawValue)") && autofill.contains("DEW_FIELDS_CLICK=\(mode.rawValue)"), mode.rawValue)
    }
  }

  // MARK: Listeners

  /// A frame with no password box and no form with a control (a TodoMVC frame): `always` and `flag` keep both scripts'
  /// document click listeners, `gated`, `absent` and `narrow` have none once loaded (and after a `document.open()`
  /// stream replacement + `rebind()`), while a rewritten login form still captures a button click in every click-saving mode.
  func testAnIdleFrameHasNoClickListenerWhenGatedOrAbsent() async throws {
    let want: [FieldsClick: [Int]] = [.always: [0, 2], .flag: [0, 2], .gated: [0, 0], .absent: [0, 0], .narrow: [0, 0]]
    for mode in FieldsClick.allCases {
      try await load("<input class='new-todo' \(Self.field)><ul><li><button class='destroy'>x</button></li></ul>", mode: mode)
      let counts = try await clicks()
      XCTAssertEqual(counts, want[mode], "\(mode.rawValue): [window, document] click listeners")
      let privateRebind = try await js("typeof window.__dewFields.rebind === 'undefined' && typeof window.__dewPasswords.rebind === 'undefined' && typeof window.__dewAutofill.rebind === 'undefined'") as? Bool
      XCTAssertEqual(privateRebind, true, "\(mode.rawValue): rebind stays private off page-visible APIs")
      // Simulate Document::open() removing all Window and Document listeners, then synchronously calling helper-owned rebind().
      try await js(
        "document.open(); " +
        "window.__clicks = { window: 0, document: 0 }; " +
        "window.__dewTestHooks['dew-fields'] && window.__dewTestHooks['dew-fields'][1](); " +
        "window.__dewTestHooks['dew-passwords'] && window.__dewTestHooks['dew-passwords'][1](); " +
        "window.__dewTestHooks['dew-autofill'] && window.__dewTestHooks['dew-autofill'][1](); " +
        "document.write('<!doctype html><html><body><input class=\"new-todo\"></body></html>'); " +
        "document.close(); 0"
      )
      try await Task.sleep(for: .milliseconds(160))
      let afterRebind = try await clicks()
      XCTAssertEqual(afterRebind, want[mode], "\(mode.rawValue): [window, document] click listeners after document.open() + rebind")
      // Rewriting to a login form + rebinding must arm and capture a button click in every click-saving mode.
      try await js(
        "document.open(); " +
        "window.__clicks = { window: 0, document: 0 }; " +
        "window.__dewTestHooks['dew-fields'] && window.__dewTestHooks['dew-fields'][1](); " +
        "window.__dewTestHooks['dew-passwords'] && window.__dewTestHooks['dew-passwords'][1](); " +
        "window.__dewTestHooks['dew-autofill'] && window.__dewTestHooks['dew-autofill'][1](); " +
        "document.write('<!doctype html><html><body>' + \(Self.literal(Self.loginForm)) + '</body></html>'); " +
        "document.close(); 0"
      )
      try await Task.sleep(for: .milliseconds(160))
      try await js("document.getElementById('u').value = 'octo'; document.getElementById('p').value = 'hunter2'; document.getElementById('go').click(); 0")
      let saved = try await came(PasswordsPageScript.messageName, "submit")
      XCTAssertEqual(saved, Self.notAbsent[mode], "\(mode.rawValue): click save after document.open() + rebind")
    }
  }

  /// A login form taken away after typing is saved in every mode (removal capture, not a click); once its references
  /// are let go of and no password box is left, `gated` takes its listeners off `window`.
  func testAFormTakenAwayIsSavedAndGatedLetsGo() async throws {
    for mode in FieldsClick.allCases {
      try await load(Self.loginForm, mode: mode)
      let before = try await clicks()
      try await js("var p = document.getElementById('p'); p.focus(); document.getElementById('u').value = 'octo'; p.value = 'hunter2'; " +
                   "setTimeout(function () { document.getElementById('f').remove(); }, 50); 0")
      let got = try await came(PasswordsPageScript.messageName, "submit")
      XCTAssertTrue(got, "\(mode.rawValue): a form taken away is saved")
      let after = try await clicks()
      print("fields click: removal \(mode.rawValue): saved \(got), [window, document] listeners \(before) → \(after)")
      switch mode {
      case .always, .flag: XCTAssertEqual([before, after], [[0, 2], [0, 2]], mode.rawValue)
      case .gated, .narrow: XCTAssertEqual([before, after], [[2, 0], [0, 0]], "login (a password box) and address (a form with a control), then none")
      case .absent: XCTAssertEqual([before, after], [[0, 0], [0, 0]], mode.rawValue)
      }
    }
  }

  // MARK: Login

  /// The first miss: page script draws a sign-in and clicks its (non-submit) button in one task. The current listener
  /// (`current`) reads the form at once; `flag` / `gated` aren't armed until the wake that follows (both injection
  /// orders).
  func testALoginDrawnAndClickedInOneTaskIsMissedByFlagAndGated() async throws {
    try await check("login drawn + clicked in one task", body: "<div id='host'></div>",
                    act: Self.drawLogin + "; document.getElementById('go').click()",
                    expect: PasswordsPageScript.messageName, "submit", saves: Self.alwaysOnly, orders: [.passwordsFirst, .autofillFirst])
    try await check("login drawn + clicked in one task", body: "<div id='host'></div>",
                    act: Self.drawLogin + "; document.getElementById('go').click()",
                    expect: PasswordsPageScript.messageName, "submit", saves: Self.alwaysOnly, native: false)
  }

  /// The same sign-in clicked a task later: the wake (or B's observer) armed both modes.
  func testALoginClickedAfterItsWakeIsSaved() async throws {
    try await check("login drawn, clicked next task", body: "<div id='host'></div>",
                    act: Self.drawLogin + "; setTimeout(function () { document.getElementById('go').click(); }, 50)",
                    expect: PasswordsPageScript.messageName, "submit", saves: Self.notAbsent, orders: [.passwordsFirst, .autofillFirst])
  }

  /// A click that comes after its `pointerdown`, as a person's does, looks again first: seen even in the drawing task.
  func testAClickWithItsPointerDownIsSeenInTheSameTask() async throws {
    try await check("login drawn + pointerdown + click in one task", body: "<div id='host'></div>",
                    act: Self.drawLogin + "; var g = document.getElementById('go'); " +
                      "g.dispatchEvent(new PointerEvent('pointerdown', { bubbles: true })); g.click()",
                    expect: PasswordsPageScript.messageName, "submit", saves: Self.notAbsent)
  }

  /// A box turned into a password box and clicked in the same task: missed by `flag` / `gated` (K1's look comes after).
  /// A task later, the native path's K1 armed them; design B has no type watch, so they still miss it there.
  func testATypeFlip() async throws {
    let body = Self.loginForm.replacingOccurrences(of: "type='password'", with: "type='text'")
    let flip = "document.getElementById('u').value = 'octo'; var p = document.getElementById('p'); p.value = 'hunter2'; p.type = 'password'"
    for native in [true, false] {
      try await check("type flip + click in one task", body: body, act: flip + "; document.getElementById('go').click()",
                      expect: PasswordsPageScript.messageName, "submit", saves: Self.alwaysOnly, native: native)
      try await check("type flip, click next task", body: body,
                      act: flip + "; setTimeout(function () { document.getElementById('go').click(); }, 50)",
                      expect: PasswordsPageScript.messageName, "submit", saves: native ? Self.notAbsent : Self.alwaysOnly, native: native)
    }
  }

  /// A form-less username (a two-step login's first step), focused and typed: watched, so armed.
  func testAFormlessUsernameStep() async throws {
    try await check("form-less username, Next clicked", body: "<input id='u' name='username' type='text' \(Self.field)><button id='next' type='button'>Next</button>",
                    act: "var u = document.getElementById('u'); u.focus(); u.value = 'octo'; u.blur(); " +
                      "setTimeout(function () { document.getElementById('next').click(); }, 50)",
                    expect: PasswordsPageScript.messageName, "username", saves: Self.notAbsent)
  }

  /// A button outside its form (`form=`), never focused: a password box on the page arms both modes.
  func testAFormAssociatedButton() async throws {
    let body = Self.loginForm.replacingOccurrences(of: "<button id='go' type='button'>Sign in</button></form>",
                                                   with: "</form><button id='go' form='f' type='button'>Sign in</button>")
    try await check("form-associated button", body: body,
                    act: "document.getElementById('u').value = 'octo'; document.getElementById('p').value = 'hunter2'; " +
                      "setTimeout(function () { document.getElementById('go').click(); }, 50)",
                    expect: PasswordsPageScript.messageName, "submit", saves: Self.notAbsent)
  }

  /// A sign-in in a sub-frame, filled by the page and clicked: each frame arms on its own.
  func testALoginInASubFrame() async throws {
    let frame = "<iframe id='fr' style='width:400px;height:200px;border:0' srcdoc=\"" +
      Self.loginForm.replacingOccurrences(of: "'", with: "&#39;") + "\"></iframe>"
    try await check("sub-frame login, clicked", body: frame,
                    act: "var d = document.getElementById('fr').contentDocument; d.getElementById('u').value = 'octo'; " +
                      "d.getElementById('p').value = 'hunter2'; setTimeout(function () { d.getElementById('go').click(); }, 50)",
                    expect: PasswordsPageScript.messageName, "submit", saves: Self.notAbsent)
  }

  // MARK: Address

  /// The second case: an address form the page draws and fills (nobody focuses it) and clicks within the 400 ms scan
  /// window. Armed by the form's controls at the wake, not by the scan: saved a task later; missed in the same task.
  func testAPageFilledAddressFormClickedWithinTheScanWindow() async throws {
    for native in [true, false] {
      try await check("address drawn + clicked in one task", body: "<div id='host'></div>",
                      act: Self.drawAddress + "; document.getElementById('buy').click()",
                      expect: AutofillPageScript.messageName, "submit", saves: Self.alwaysOnly, native: native)
      try await check("address drawn, clicked 50 ms later", body: "<div id='host'></div>",
                      act: Self.drawAddress + "; setTimeout(function () { document.getElementById('buy').click(); }, 50)",
                      expect: AutofillPageScript.messageName, "submit", saves: Self.notAbsent, native: native,
                      orders: native ? [.passwordsFirst, .autofillFirst] : [.passwordsFirst])
    }
  }

  /// An address form in the page's HTML, filled and clicked by script: armed since DOMContentLoaded.
  func testAnAddressFormInThePagesHTML() async throws {
    try await check("address in the HTML, clicked", body: Self.addressForm,
                    act: "[['name', 'Ada Lovelace'], ['street', '12 Main St'], ['city', 'Springfield'], ['zip', '12345']]" +
                      ".forEach(function (f) { document.getElementById(f[0]).value = f[1]; }); document.getElementById('buy').click()",
                    expect: AutofillPageScript.messageName, "submit", saves: Self.notAbsent)
  }

  // MARK: narrow

  private static let searchForm = """
    <form id='s' class='spectrum-Search' action='javascript:void(0)'><input id='q' type='search' name='search' placeholder='Search' \(field)>\
    <button id='find' type='button'>Search</button></form>
    """

  /// What arms the address / card script: `gated` arms on any form with an input, select or textarea; `narrow` only on
  /// a control the detector can read as a field. Speedometer's Complex-DOM TodoMVC frames have a sidebar search form
  /// (Spectrum's `type=search` box): `gated` keeps its click listener on `window` through every timed step there,
  /// `narrow` has none. A search box with an `autocomplete` token (which the detector honours first) still arms it.
  func testWhatArmsTheAddressScript() async throws {
    let cases: [(what: String, body: String, gated: [Int], narrow: [Int])] = [
      ("a search-only form (Speedometer's Complex-DOM sidebar)",
       Self.searchForm + "<input class='new-todo' \(Self.field)><ul><li><button class='destroy'>x</button></li></ul>", [1, 0], [0, 0]),
      ("a search box with an address autocomplete token",
       "<form action='javascript:void(0)'><input type='search' name='q' autocomplete='street-address' \(Self.field)></form>", [1, 0], [1, 0]),
      ("a form with only a hidden input and a checkbox",
       "<form action='javascript:void(0)'><input type='hidden' name='t' value='x'><input type='checkbox' name='c'></form>", [1, 0], [0, 0]),
    ]
    for c in cases {
      for mode in FieldsClick.allCases {
        try await load(c.body, mode: mode)
        let counts = try await clicks()
        let want: [Int] = switch mode {
        case .always, .flag: [0, 2]
        case .gated: c.gated
        case .absent: [0, 0]
        case .narrow: c.narrow
        }
        XCTAssertEqual(counts, want, "\(c.what), \(mode.rawValue): [window, document] click listeners")
      }
    }
  }

  /// A search form's button saves nothing in any mode (the detector reads the box as a search), so `narrow` not arming
  /// for it loses nothing.
  func testASearchFormsButtonSavesNothingInAnyMode() async throws {
    try await check("search form filled, its button clicked", body: Self.searchForm,
                    act: "document.getElementById('q').value = 'pizza'; setTimeout(function () { document.getElementById('find').click(); }, 50)",
                    expect: AutofillPageScript.messageName, "submit", saves: Self.noMode)
  }

  /// Card fields with no `<form>`: a focused field (`current`) arms every mode but `absent`; page-filled and never
  /// focused, a click has no form to read in any mode, `current` included.
  func testAFormlessCardForm() async throws {
    let card = "<input id='num' autocomplete='cc-number' inputmode='numeric' \(Self.field)>" +
      "<input id='holder' name='cardholderName' placeholder='Name on card' \(Self.field)>" +
      "<select id='mm' name='expMonth' aria-label='Expiration month' \(Self.field)>" +
      "<option value=''>MM</option><option value='04'>04</option></select>" +
      "<select id='yy' name='expYear' aria-label='Expiration year' \(Self.field)>" +
      "<option value=''>YYYY</option><option value='2028'>2028</option></select>" +
      "<button id='pay' type='button' tabindex='0'>Pay</button>"
    let fill = "document.getElementById('num').value = '4242424242424242'; document.getElementById('holder').value = 'Jane Appleseed'; " +
      "document.getElementById('mm').value = '04'; document.getElementById('yy').value = '2028'"
    let click = "; setTimeout(function () { var p = document.getElementById('pay'); p.focus(); p.click(); }, 50)"
    try await check("form-less card, page-filled, never focused, clicked", body: card, act: fill + click,
                    expect: AutofillPageScript.messageName, "submit", saves: Self.noMode)
    try await check("form-less card, focused, filled, Pay focused and clicked", body: card, act: "document.getElementById('num').focus(); " + fill + click,
                    expect: AutofillPageScript.messageName, "submit", saves: Self.notAbsent)
  }

  /// A two-step login's first step in a form with one email box, focused and typed: watched, so armed.
  func testASingleInputUsernameStepInAForm() async throws {
    try await check("single-input username step in a form, Next clicked",
                    body: "<form id='s1' action='javascript:void(0)'><input id='e' type='email' name='email' \(Self.field)>" +
                      "<button id='next' type='button'>Next</button></form>",
                    act: "var e = document.getElementById('e'); e.focus(); e.value = 'octo@example.com'; e.blur(); " +
                      "setTimeout(function () { document.getElementById('next').click(); }, 50)",
                    expect: PasswordsPageScript.messageName, "username", saves: Self.notAbsent)
  }
}
