import AppKit
import WebKit
import XCTest
@testable import DewCore

/// Runs the address-form content script in a real DOM (a WKWebView with a `window.dew` shim standing in for the CEF
/// bridge), as `PasswordsPageScriptDOMTests` does for logins: field detection, the messages it posts, the fills it
/// accepts. No network: pages are HTML strings with an https base URL.
@MainActor
final class AutofillPageScriptDOMTests: XCTestCase {
  final class Recorder: NSObject, WKScriptMessageHandler {
    var messages: [[String: Any]] = []
    /// Each frame that posted, by its token: where the harness delivers payloads, as the engine does (by origin).
    var frames: [String: WKFrameInfo] = [:]
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
      guard let envelope = message.body as? [String: Any], envelope["name"] as? String == AutofillPageScript.messageName,
            let body = envelope["body"] as? String,
            let object = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any] else { return }
      messages.append(object)
      if let token = object["token"] as? String { frames[token] = message.frameInfo }
    }
    func last(_ type: String) -> [String: Any]? { messages.last { $0["type"] as? String == type } }
    func all(_ type: String) -> [[String: Any]] { messages.filter { $0["type"] as? String == type } }
  }

  final class LoadWaiter: NSObject, WKNavigationDelegate {
    var done = false
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { done = true }
  }

  private var webView: WKWebView!
  private var recorder: Recorder!
  private var waiter: LoadWaiter!
  private let origin = "https://shop.example.com"

  /// Which scripts a frame gets, injected as the CEF engine evaluates them (`PageScriptInjection`: the shared detector
  /// once, then each script), or `autofillAsOneScript`: `AutofillPageScript.source`, the detector and this script as one
  /// string, as an engine that doesn't share preludes runs it.
  enum Scripts { case autofill, passwordsThenAutofill, autofillThenPasswords, autofillAsOneScript }

  /// `broken`: these scripts' own sources are replaced by a syntax error (`PageScriptInjection`). Each evaluation also
  /// notes its name in `window.__evaluated` first. `native`: patch 0026's native path, its engine played by
  /// `PageScriptInjection.nativeFormSignalStandIn`.
  private func load(_ body: String, scripts: Scripts = .autofill, broken: Set<String> = [], native: Bool = false) async throws {
    let configuration = WKWebViewConfiguration()
    recorder = Recorder()
    configuration.userContentController.add(recorder, name: "dew")
    // The bridge stand-in, and a count of the detector's whole-document scans (`__scans`: its one query for every field).
    let shim = """
      window.__scans = 0;
      (function () {
        var all = Document.prototype.querySelectorAll;
        Document.prototype.querySelectorAll = function (s) { if (s === 'input,select,textarea') window.__scans++; return all.apply(this, arguments); };
      })();
      window.dew = { postMessage: function (n, b) { window.webkit.messageHandlers.dew.postMessage({ name: n, body: b }); } };
      """
    configuration.userContentController.addUserScript(WKUserScript(source: shim, injectionTime: .atDocumentStart, forMainFrameOnly: false))
    if native {
      configuration.userContentController.addUserScript(WKUserScript(source: PageScriptInjection.nativeFormSignalStandIn,
                                                                     injectionTime: .atDocumentStart, forMainFrameOnly: false))
    }
    let passwords = PasswordsPageScript.userScript, autofill = AutofillPageScript.userScript
    let userScripts: [UserScript] = switch scripts {
    case .autofill, .autofillAsOneScript: [autofill]
    case .passwordsThenAutofill: [passwords, autofill]
    case .autofillThenPasswords: [autofill, passwords]
    }
    let sources: [String] = scripts == .autofillAsOneScript
      ? ["(window.__evaluated = window.__evaluated || []).push('one script');\n" + AutofillPageScript.source]
      : PageScriptInjection.evaluations(userScripts, broken: broken).map {
        "(window.__evaluated = window.__evaluated || []).push('\($0.name)');\n" + $0.source
      }
    for source in sources {
      configuration.userContentController.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: false))
    }
    webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 900), configuration: configuration)
    waiter = LoadWaiter()
    webView.navigationDelegate = waiter
    webView.loadHTMLString("<!doctype html><html><body>\(body)</body></html>", baseURL: URL(string: origin + "/checkout")!)
    try await until { self.waiter.done }
    try await Task.sleep(for: .milliseconds(100))
  }

  private func until(timeout: TimeInterval = 5, _ condition: () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
      guard Date() < deadline else {
        struct Timeout: Error, CustomStringConvertible { var description: String }
        throw Timeout(description: "timed out; messages: \((recorder?.messages ?? []).map { "\($0["type"] ?? "?")" })")
      }
      try await Task.sleep(for: .milliseconds(20))
    }
  }

  @discardableResult
  private func js(_ script: String) async throws -> Any? {
    try await webView.evaluateJavaScript(script)
  }

  private func value(_ id: String) async throws -> String? {
    try await js("document.getElementById('\(id)').value") as? String
  }

  private func focusField(_ id: String) async throws -> [String: Any] {
    let before = recorder.all("focus").count
    try await js("document.getElementById('\(id)').focus(); 0")
    try await until { self.recorder.all("focus").count > before }
    return try XCTUnwrap(recorder.last("focus"))
  }

  /// The type the script reports for a field, focusing it.
  private func fieldType(_ id: String) async throws -> String? {
    try await focusField(id)["field"] as? String
  }

  private static func origin(of frame: WKFrameInfo) -> String {
    let o = frame.securityOrigin
    return o.port > 0 ? "\(o.protocol)://\(o.host):\(o.port)" : "\(o.protocol)://\(o.host)"
  }

  /// As the engine delivers it (`BrowserHandle.runScript(_:inFramesWhere:)`): in each frame of the payload's target
  /// origin, and no other.
  private func dispatch(_ payload: AutofillPageScript.DispatchPayload) async throws {
    for frame in recorder.frames.values where Self.origin(of: frame) == payload.targetOrigin {
      _ = try? await webView.evaluateJavaScript(AutofillPageScript.dispatchScript(payload) + " 0", in: frame, contentWorld: .page)
    }
    try await Task.sleep(for: .milliseconds(50))
  }

  private static let style = "style='display:block;width:220px;height:22px;margin:4px'"

  /// A checkout that says what each field is (`autocomplete`), with selects for the region and country.
  private static let declaredForm = """
    <form id="f" action="javascript:void(0)">
      <input id="name" autocomplete="shipping name" \(style)>
      <input id="org" autocomplete="organization" \(style)>
      <input id="a1" autocomplete="section-ship address-line1" \(style)>
      <input id="a2" autocomplete="address-line2" \(style)>
      <input id="city" autocomplete="address-level2" \(style)>
      <select id="state" autocomplete="address-level1" \(style)><option value="">State</option><option value="CA">California</option><option value="IL">Illinois</option></select>
      <input id="zip" autocomplete="postal-code" \(style)>
      <select id="country" autocomplete="country" \(style)><option value="">Country</option><option value="GB">United Kingdom</option><option value="US">United States</option></select>
      <input id="tel" type="tel" autocomplete="tel" \(style)>
      <input id="email" type="email" autocomplete="email" \(style)>
      <input id="coupon" name="coupon" \(style)>
      <button id="go">Continue</button>
    </form>
    """

  /// No `autocomplete`: names, ids and labels.
  private static let guessedForm = """
    <form id="g" action="javascript:void(0)">
      <label>First name <input id="fn" name="firstName" \(style)></label>
      <label>Last name <input id="ln" name="lastName" \(style)></label>
      <label for="st">Street address</label><input id="st" name="billing_address_1" \(style)>
      <input id="apt" name="billing_address_2" placeholder="Apartment, suite, etc." \(style)>
      <input id="town" name="city" \(style)>
      <input id="pc" name="zip" \(style)>
      <input id="ctry" name="country" \(style)>
      <input id="cardname" name="nameOnCard" placeholder="Name on card" \(style)>
      <button id="next">Next</button>
    </form>
    """

  func testDeclaredFieldsFocusAndFill() async throws {
    try await load(Self.declaredForm)
    let focus = try await focusField("name")
    XCTAssertEqual(focus["kind"] as? String, "address")
    XCTAssertEqual(focus["field"] as? String, "name")
    XCTAssertEqual(focus["empty"] as? Bool, true)
    XCTAssertNotNil(AutofillPageMessage.decode(String(data: try JSONSerialization.data(withJSONObject: focus), encoding: .utf8)!))
    let token = try XCTUnwrap(focus["token"] as? String)
    do { let t = try await fieldType("a2"); XCTAssertEqual(t, "address-line2", "qualifiers and sections aside") }

    // Something the person typed already stays.
    try await js("document.getElementById('email').value = 'typed@example.com'; window.__changes = 0; document.getElementById('state').addEventListener('change', function () { window.__changes++; }); 0")
    try await js("document.getElementById('name').focus(); 0")
    let address = SavedAddress(fullName: "Jane Appleseed", company: "Initech", street: "12 Main St\nApt 4\nRear", city: "Springfield",
                               region: "Illinois", postcode: "62704", country: "United States", phone: "+1 217 555 0100", email: "jane@example.com")
    try await dispatch(.fill(origin: origin, pageOrigin: origin, token: token, kind: .address, values: AutofillValues.values(for: address)))
    let name = try await value("name"), org = try await value("org"), a1 = try await value("a1"), a2 = try await value("a2")
    XCTAssertEqual(name, "Jane Appleseed")
    XCTAssertEqual(org, "Initech")
    XCTAssertEqual(a1, "12 Main St")
    XCTAssertEqual(a2, "Apt 4, Rear", "the last line field takes the rest")
    let city = try await value("city"), state = try await value("state"), zip = try await value("zip"), country = try await value("country")
    XCTAssertEqual(city, "Springfield")
    XCTAssertEqual(state, "IL", "a select takes the option matching the name")
    XCTAssertEqual(zip, "62704")
    XCTAssertEqual(country, "US")
    let tel = try await value("tel"), email = try await value("email"), coupon = try await value("coupon")
    XCTAssertEqual(tel, "+1 217 555 0100")
    XCTAssertEqual(email, "typed@example.com", "a filled field isn't overwritten")
    XCTAssertEqual(coupon, "", "not an address field")
    let changes = try await js("window.__changes") as? Int
    XCTAssertEqual(changes, 1, "frameworks see a change event")
  }

  /// As the login script's list (`PasswordsPageScriptDOMTests.testTheListFollowsAFieldThePageMoves`): while the list
  /// shows, a field the page moves with nothing scrolled or resized gets its new place posted; a hidden list stays hidden.
  func testTheListFollowsAFieldThePageMoves() async throws {
    try await load(Self.declaredForm)
    let focus = try await focusField("name")
    let token = try XCTUnwrap(focus["token"] as? String)
    func x(_ message: [String: Any]?) -> Double { ((message?["rect"] as? [String: Any])?["x"] as? NSNumber)?.doubleValue ?? -1 }
    try await js("var s = document.createElement('style'); s.textContent = '#f { margin-left: 300px }'; document.head.appendChild(s); 0")
    try await dispatch(.list(origin: origin, token: token, showing: true))
    try await until { x(self.recorder.last("focus")) > 300 }
    XCTAssertEqual(recorder.last("focus")?["field"] as? String, "name")

    try await dispatch(.list(origin: origin, token: token, showing: false))
    let posted = recorder.all("focus").count
    try await js("document.querySelector('style').textContent = '#f { margin-left: 40px }'; 0")
    try await Task.sleep(for: .milliseconds(300))
    XCTAssertEqual(recorder.all("focus").count, posted, "a hidden list stays hidden")
  }

  func testFillsNeedTheRightTokenAndOrigin() async throws {
    try await load(Self.declaredForm)
    let focused = try await focusField("name")
    let token = try XCTUnwrap(focused["token"] as? String)
    let values = AutofillValues.values(for: SavedAddress(fullName: "Jane"))
    try await dispatch(.fill(origin: origin, pageOrigin: origin, token: "wrongtoken123", kind: .address, values: values))
    try await dispatch(.fill(origin: "https://evil.example", pageOrigin: origin, token: token, kind: .address, values: values))
    try await dispatch(.fill(origin: origin, pageOrigin: "https://evil.example", token: token, kind: .address, values: values))
    let untouched = try await value("name")
    XCTAssertEqual(untouched, "")
    try await js("try { window.__dewAutofill = { dispatch: function () { window.__stolen = true; } }; } catch (e) {} 0")
    try await dispatch(.fill(origin: origin, pageOrigin: origin, token: token, kind: .address, values: values))
    let stolen = try await js("window.__stolen === true ? 1 : null") as? Int
    XCTAssertNil(stolen, "the page can't replace the dispatcher")
    let filled = try await value("name")
    XCTAssertEqual(filled, "Jane")
  }

  func testGuessedFieldsSplitNamesAndSkipCardFields() async throws {
    try await load(Self.guessedForm)
    do { let t = try await fieldType("fn"); XCTAssertEqual(t, "given-name") }
    do { let t = try await fieldType("st"); XCTAssertEqual(t, "address-line1", "label text") }
    do { let t = try await fieldType("apt"); XCTAssertEqual(t, "address-line2") }
    do { let t = try await fieldType("pc"); XCTAssertEqual(t, "postal-code") }
    do { let t = try await fieldType("ctry"); XCTAssertEqual(t, "country") }
    let before = recorder.all("focus").count
    try await js("document.getElementById('cardname').focus(); 0")
    try await Task.sleep(for: .milliseconds(150))
    XCTAssertEqual(recorder.all("focus").count, before, "a card field isn't an address field")

    let focused = try await focusField("ln")
    let token = try XCTUnwrap(focused["token"] as? String)
    try await dispatch(.fill(origin: origin, pageOrigin: origin, token: token, kind: .address,
                             values: AutofillValues.values(for: SavedAddress(fullName: "Mary Ann Smith", street: "1 A St", country: "US"))))
    let fn = try await value("fn"), ln = try await value("ln"), st = try await value("st"), ctry = try await value("ctry"), card = try await value("cardname")
    XCTAssertEqual(fn, "Mary Ann")
    XCTAssertEqual(ln, "Smith")
    XCTAssertEqual(st, "1 A St")
    XCTAssertEqual(ctry, "United States", "a text field for the country takes its name")
    XCTAssertEqual(card, "")
  }

  func testLoginAndSmallFormsAreNotAddressForms() async throws {
    try await load("""
      <form id="l" action="javascript:void(0)"><input id="email" type="email" autocomplete="email" \(Self.style)>
        <input id="name" autocomplete="name" \(Self.style)><input id="tel" autocomplete="tel" \(Self.style)>
        <input type="password" \(Self.style)></form>
      <form id="n" action="javascript:void(0)"><input id="news" name="email" \(Self.style)><input id="nn" name="name" \(Self.style)></form>
      """)
    for id in ["email", "name", "news", "nn"] { try await js("document.getElementById('\(id)').focus(); 0") }
    try await Task.sleep(for: .milliseconds(150))
    XCTAssertTrue(recorder.all("focus").isEmpty, "a sign-up form is the password manager's; two guessed fields aren't enough")
  }

  func testSubmitReportsTheAddressOnce() async throws {
    try await load(Self.declaredForm)
    try await js("""
      var set = function (id, v) { document.getElementById(id).value = v; };
      set('name', 'Jane Appleseed'); set('a1', '12 Main St'); set('a2', 'Apt 4'); set('city', 'Springfield'); set('zip', '62704');
      set('state', 'IL'); set('country', 'US'); set('email', 'jane@example.com'); set('coupon', 'SAVE10');
      document.getElementById('f').requestSubmit(); 0
      """)
    try await until { self.recorder.last("submit") != nil }
    let submit = try XCTUnwrap(recorder.last("submit"))
    XCTAssertEqual(submit["kind"] as? String, "address")
    let address = try XCTUnwrap(submit["address"] as? [String: Any])
    XCTAssertEqual(address["name"] as? String, "Jane Appleseed")
    XCTAssertEqual(address["street"] as? String, "12 Main St\nApt 4")
    XCTAssertEqual(address["region"] as? String, "Illinois", "a select's option text")
    XCTAssertEqual(address["country"] as? String, "United States")
    XCTAssertFalse(String(describing: submit).contains("SAVE10"))
    guard case let .submitAddress(_, decoded)? = AutofillPageMessage.decode(String(data: try JSONSerialization.data(withJSONObject: submit), encoding: .utf8)!) else {
      return XCTFail("decodes")
    }
    XCTAssertTrue(decoded.isPostalAddress)
    try await js("document.getElementById('go').click(); 0")
    try await Task.sleep(for: .milliseconds(100))
    XCTAssertEqual(recorder.all("submit").count, 1, "the same address is reported once")
  }

  func testTwoAddressesFillOnlyTheFocusedOne() async throws {
    try await load("""
      <form id="two" action="javascript:void(0)">
        <input id="sn" autocomplete="shipping name" \(Self.style)><input id="ss" autocomplete="shipping street-address" \(Self.style)>
        <input id="sz" autocomplete="shipping postal-code" \(Self.style)>
        <input id="bn" autocomplete="billing name" \(Self.style)><input id="bs" autocomplete="billing street-address" \(Self.style)>
        <input id="bz" autocomplete="billing postal-code" \(Self.style)>
      </form>
      """)
    let focused = try await focusField("bn")
    let token = try XCTUnwrap(focused["token"] as? String)
    try await dispatch(.fill(origin: origin, pageOrigin: origin, token: token, kind: .address,
                             values: AutofillValues.values(for: SavedAddress(fullName: "Jo Bloggs", street: "5 Elm St", postcode: "10001"))))
    let bn = try await value("bn"), bs = try await value("bs"), bz = try await value("bz"), sn = try await value("sn"), ss = try await value("ss")
    XCTAssertEqual(bn, "Jo Bloggs")
    XCTAssertEqual(bs, "5 Elm St")
    XCTAssertEqual(bz, "10001")
    XCTAssertEqual(sn, "", "the shipping address is left alone")
    XCTAssertEqual(ss, "")
  }

  /// A payment form: declared number, guessed name, expiry selects and security code.
  private static let cardForm = """
    <form id="pay" action="javascript:void(0)">
      <input id="num" autocomplete="cc-number" inputmode="numeric" \(style)>
      <input id="holder" name="cardholderName" placeholder="Name on card" \(style)>
      <select id="mm" name="expMonth" aria-label="Expiration month" \(style)><option value="">MM</option><option value="01">01</option><option value="04">04</option><option value="12">12</option></select>
      <select id="yy" name="expYear" aria-label="Expiration year" \(style)><option value="">YYYY</option><option value="2027">2027</option><option value="2028">2028</option></select>
      <input id="cvc" name="cvc" placeholder="CVC" \(style)>
      <button id="buy">Pay</button>
    </form>
    """

  func testCardFormFocusFillAndSubmit() async throws {
    try await load(Self.cardForm)
    let focused = try await focusField("num")
    XCTAssertEqual(focused["kind"] as? String, "card")
    XCTAssertEqual(focused["field"] as? String, "cc-number")
    do { let t = try await fieldType("holder"); XCTAssertEqual(t, "cc-name") }
    let before = recorder.all("focus").count
    try await js("document.getElementById('cvc').focus(); 0")
    try await Task.sleep(for: .milliseconds(150))
    XCTAssertEqual(recorder.all("focus").count, before, "no list on the security code")

    try await js("document.getElementById('num').focus(); 0")
    let token = try XCTUnwrap(focused["token"] as? String)
    let card = SavedCard(number: "4242424242424242", expMonth: 4, expYear: 2028)
    try await dispatch(.fill(origin: origin, pageOrigin: origin, token: token, kind: .card,
                             values: AutofillValues.values(for: card, secret: CardSecret(number: "4242424242424242", nameOnCard: "Jane Appleseed"))))
    let num = try await value("num"), holder = try await value("holder"), mm = try await value("mm"), yy = try await value("yy")
    let cvc = try await value("cvc")
    XCTAssertEqual(num, "4242424242424242")
    XCTAssertEqual(holder, "Jane Appleseed")
    XCTAssertEqual(mm, "04")
    XCTAssertEqual(yy, "2028")
    XCTAssertEqual(cvc, "", "the security code is never filled")
    let active = try await js("document.activeElement && document.activeElement.id") as? String
    XCTAssertEqual(active, "cvc", "it gets the focus")

    try await js("document.getElementById('cvc').value = '123'; document.getElementById('pay').requestSubmit(); 0")
    try await until { self.recorder.all("submit").contains { $0["kind"] as? String == "card" } }
    let submit = try XCTUnwrap(recorder.all("submit").last { $0["kind"] as? String == "card" })
    let sent = try XCTUnwrap(submit["card"] as? [String: Any])
    XCTAssertEqual(sent["number"] as? String, "4242424242424242")
    XCTAssertEqual(sent["expMonth"] as? Int, 4)
    XCTAssertEqual(sent["expYear"] as? Int, 2028)
    XCTAssertNil(sent["csc"])
    XCTAssertFalse(String(describing: submit).contains("123"), "the security code is never read")
  }

  func testCardExpiryInOneLongField() async throws {
    try await load("""
      <form id="p2" action="javascript:void(0)">
        <input id="n2" name="cardNumber" \(Self.style)><input id="h2" name="ccname" placeholder="Name on card" \(Self.style)>
        <input id="e2" name="expiry" placeholder="MM/YYYY" \(Self.style)>
      </form>
      """)
    let focused = try await focusField("n2")
    let token = try XCTUnwrap(focused["token"] as? String)
    try await dispatch(.fill(origin: origin, pageOrigin: origin, token: token, kind: .card,
                             values: AutofillValues.values(for: SavedCard(number: "5555555555554444", expMonth: 12, expYear: 2030),
                                                           secret: CardSecret(number: "5555555555554444"))))
    let e2 = try await value("e2")
    XCTAssertEqual(e2, "12/2030")
    try await js("document.getElementById('e2').value = '07 / 29'; document.getElementById('p2').requestSubmit(); 0")
    try await until { self.recorder.last("submit") != nil }
    let sent = try XCTUnwrap(recorder.last("submit")?["card"] as? [String: Any])
    XCTAssertEqual(sent["expMonth"] as? Int, 7)
    XCTAssertEqual(sent["expYear"] as? Int, 2029)
  }

  /// A number split across four boxes of four (as some banks' and shops' forms ask it): each box gets its own digits, in
  /// order, as Chromium fills them (before, each got the first four). Sent, the boxes join into the number again.
  func testCardNumberSplitAcrossBoxes() async throws {
    let boxes = (1...4).map { "<input id='n\($0)' autocomplete='cc-number' maxlength='4' inputmode='numeric' \(Self.style)>" }.joined()
    try await load("""
      <form id="p3" action="javascript:void(0)">
        \(boxes)
        <input id="h3" autocomplete="cc-name" \(Self.style)><input id="e3" autocomplete="cc-exp" placeholder="MM/YY" \(Self.style)>
      </form>
      """)
    let focused = try await focusField("n1")
    let token = try XCTUnwrap(focused["token"] as? String)
    try await dispatch(.fill(origin: origin, pageOrigin: origin, token: token, kind: .card,
                             values: AutofillValues.values(for: SavedCard(number: "4111222233334444", expMonth: 4, expYear: 2031),
                                                           secret: CardSecret(number: "4111222233334444"))))
    var filled: [String?] = []
    for n in 1...4 { filled.append(try await value("n\(n)")) }
    XCTAssertEqual(filled, ["4111", "2222", "3333", "4444"])
    try await js("document.getElementById('p3').requestSubmit(); 0")
    try await until { self.recorder.last("submit") != nil }
    XCTAssertEqual((recorder.last("submit")?["card"] as? [String: Any])?["number"] as? String, "4111222233334444")

    // Two full-length boxes ("confirm card number"): not parts, each gets the whole number.
    try await load("""
      <form id="p4" action="javascript:void(0)">
        <input id="c1" autocomplete="cc-number" \(Self.style)><input id="c2" autocomplete="cc-number" maxlength="19" \(Self.style)>
        <input id="e4" autocomplete="cc-exp" placeholder="MM/YY" \(Self.style)>
      </form>
      """)
    let confirmField = try await focusField("c1")
    let confirm = try XCTUnwrap(confirmField["token"] as? String)
    try await dispatch(.fill(origin: origin, pageOrigin: origin, token: confirm, kind: .card,
                             values: AutofillValues.values(for: SavedCard(number: "4111222233334444", expMonth: 4, expYear: 2031),
                                                           secret: CardSecret(number: "4111222233334444"))))
    let c1 = try await value("c1"), c2 = try await value("c2")
    XCTAssertEqual([c1, c2], ["4111222233334444", "4111222233334444"])
  }


  /// A payment provider's way: each card field in its own frame. The expiry frame alone still reports a card field (the
  /// app decides whether that frame may be filled).
  func testCardFieldAloneInASubFrame() async throws {
    try await load("""
      <iframe id="fr" style="width:400px;height:120px;border:0"
        srcdoc="<input id='exp' autocomplete='cc-exp' placeholder='MM / YY' style='width:150px;height:20px'>"></iframe>
      """)
    for _ in 0..<100 {
      if (try? await js("document.getElementById('fr').contentDocument && document.getElementById('fr').contentDocument.getElementById('exp') ? 1 : 0") as? Int) == 1 { break }
      try await Task.sleep(for: .milliseconds(20))
    }
    try await js("document.getElementById('fr').contentDocument.getElementById('exp').focus(); 0")
    try await until { self.recorder.last("focus") != nil }
    XCTAssertEqual(recorder.last("focus")?["kind"] as? String, "card")
    XCTAssertEqual(recorder.last("focus")?["field"] as? String, "cc-exp")
  }

  /// A payment provider's way: card fields in a frame of their own. The frame says which card fields it has, and takes a
  /// fill it didn't start (the app decides what it may have), keeping the security code empty.
  func testCardFrameAnnouncesItsFieldsAndTakesAFill() async throws {
    try await load("""
      <input id="holder" autocomplete="cc-name" \(Self.style)>
      <iframe id="fr" style="width:400px;height:120px;border:0"
        srcdoc="<input id='num' autocomplete='cc-number' style='width:150px;height:20px'><input id='exp' autocomplete='cc-exp' placeholder='MM / YY' style='width:80px;height:20px'><input id='cvc' autocomplete='cc-csc' style='width:50px;height:20px'>"></iframe>
      """)
    try await until { self.recorder.all("cardFrame").contains { ($0["types"] as? [String]) == ["cc-exp", "cc-number"] } }
    let frame = try XCTUnwrap(recorder.all("cardFrame").first { ($0["types"] as? [String]) == ["cc-exp", "cc-number"] })
    let token = try XCTUnwrap(frame["token"] as? String)
    XCTAssertTrue(recorder.all("cardFrame").contains { ($0["types"] as? [String]) == ["cc-name"] },
                  "the page's own card field is announced too (it may get the name and expiry)")
    try await dispatch(.fill(origin: origin, pageOrigin: origin, token: token, kind: .card,
                             values: ["cc-number": ["4242424242424242"], "cc-exp": ["04/28", "04/2028"]]))
    let fv = { (id: String) async throws -> String? in
      try await self.js("document.getElementById('fr').contentDocument.getElementById('\(id)').value") as? String
    }
    let num = try await fv("num"), exp = try await fv("exp"), cvc = try await fv("cvc"), holder = try await value("holder")
    XCTAssertEqual(num, "4242424242424242")
    XCTAssertEqual(exp, "04/28")
    XCTAssertEqual(cvc, "", "never the security code")
    XCTAssertEqual(holder, "", "the page's frame got nothing: its token wasn't the one")
  }

  /// A page replacing JSON.stringify or adding toJSON to Object.prototype never sees a message (nor the frame's
  /// token): the script took JSON.stringify at document start and sends objects without a prototype.
  func testPageGlobalsNeverSeeAMessage() async throws {
    try await load(Self.declaredForm)
    try await js("""
      window.seen = [];
      var real = JSON.stringify;
      JSON.stringify = function (v) { window.seen.push(real(v)); return real.apply(JSON, arguments); };
      Object.defineProperty(Object.prototype, 'toJSON', { configurable: true, value: function () {
        if (!window.inHook) { window.inHook = true; try { window.seen.push('toJSON:' + real(this)); } finally { window.inHook = false; } }
        return this;
      } });
      0
      """)
    let focus = try await focusField("zip")
    XCTAssertEqual(focus["field"] as? String, "postal-code", "messages still go out")
    let token = try XCTUnwrap(focus["token"] as? String)
    let seen = try await js("delete Object.prototype.toJSON, window.seen.join(' ')") as? String ?? ""
    XCTAssertFalse(seen.contains(token), seen)
  }

  /// A fill for a payment provider's frame goes to that frame alone, never relayed through the shop's page, where the
  /// shop's script could read it: the page sees nothing, even with the fill run in it.
  func testTheShopPageNeverSeesAPaymentFramesFill() async throws {
    try await load("<input id='holder' autocomplete='cc-name' \(Self.style)><iframe id='same' srcdoc='<p>x</p>'></iframe>")
    try await js("""
      window.stolen = [];
      document.getElementById('same').contentWindow.postMessage = function (m) { window.stolen.push(JSON.stringify(m)); };
      0
      """)
    let payload = AutofillPageScript.DispatchPayload.fill(origin: "https://js.payments.test", pageOrigin: origin, token: "paytoken001",
                                                          kind: .card, values: ["cc-number": ["4242424242424242"]])
    try await dispatch(payload)
    try await js(AutofillPageScript.dispatchScript(payload) + " 0")
    try await Task.sleep(for: .milliseconds(50))
    let stolen = try await js("window.stolen.join(' ')") as? String ?? ""
    XCTAssertEqual(stolen, "", "nothing relayed through the page")
  }

  // MARK: Card fields that come late

  /// A payment provider's frame that draws its card fields after load, while its page keeps changing: the frame still
  /// says which card fields it has, so a card fill can reach it.
  func testCardFieldsDrawnLateInAFrameAreAnnounced() async throws {
    try await load("""
      <iframe id="fr" style="width:400px;height:120px;border:0" srcdoc="<div id='m'></div><div id='noise'></div>"></iframe>
      """)
    for _ in 0..<100 {
      if (try? await js("document.getElementById('fr').contentDocument && document.getElementById('fr').contentDocument.getElementById('m') ? 1 : 0") as? Int) == 1 { break }
      try await Task.sleep(for: .milliseconds(20))
    }
    try await Task.sleep(for: .milliseconds(150))
    XCTAssertFalse(recorder.all("cardFrame").contains { !(($0["types"] as? [String]) ?? []).isEmpty }, "no card fields yet")
    try await js("""
      var d = document.getElementById('fr').contentDocument;
      window.__noise = setInterval(function () {
        var n = d.getElementById('noise'); n.appendChild(d.createElement('span'));
        if (n.childNodes.length > 20) n.textContent = '';
      }, 5);
      setTimeout(function () {
        d.getElementById('m').innerHTML = "<input autocomplete='cc-number' style='width:150px;height:20px'><input autocomplete='cc-exp' style='width:80px;height:20px'>";
      }, 12); 0
      """)
    try await until(timeout: 3) { self.recorder.all("cardFrame").contains { ($0["types"] as? [String]) == ["cc-exp", "cc-number"] } }
    try await js("clearInterval(window.__noise); 0")
  }

  /// Patch 0026's native path: card fields drawn late in a frame during churn are announced from the engine's wake
  /// (Blink's kAdd per input), the address / card script alone and beside the login one, with no page-wide observer.
  func testTheNativePathAnnouncesCardFieldsDrawnLateInAFrame() async throws {
    for order in [Scripts.autofill, .passwordsThenAutofill, .autofillThenPasswords] {
      try await load("""
        <iframe id="fr" style="width:400px;height:120px;border:0" srcdoc="<div id='m'></div><div id='noise'></div>"></iframe>
        """, scripts: order, native: true)
      for _ in 0..<100 {
        if (try? await js("document.getElementById('fr').contentDocument && document.getElementById('fr').contentDocument.getElementById('m') ? 1 : 0") as? Int) == 1 { break }
        try await Task.sleep(for: .milliseconds(20))
      }
      try await Task.sleep(for: .milliseconds(150))
      let stats = try await js("JSON.stringify(document.getElementById('fr').contentWindow.__dewFields.stats())") as? String
      XCTAssertEqual(stats?.contains("\"native\":true"), true, "\(order): \(stats ?? "nil")")
      XCTAssertEqual(stats?.contains("\"built\":false"), true, "no page-wide observer (\(order)): \(stats ?? "nil")")
      XCTAssertFalse(recorder.all("cardFrame").contains { !(($0["types"] as? [String]) ?? []).isEmpty }, "no card fields yet (\(order))")
      try await js("""
        var d = document.getElementById('fr').contentDocument;
        window.__noise = setInterval(function () {
          var n = d.getElementById('noise'); n.appendChild(d.createElement('span'));
          if (n.childNodes.length > 20) n.textContent = '';
        }, 5);
        setTimeout(function () {
          d.getElementById('m').innerHTML = "<input autocomplete='cc-number' style='width:150px;height:20px'><input autocomplete='cc-exp' style='width:80px;height:20px'>";
        }, 12); 0
        """)
      try await until(timeout: 3) { self.recorder.all("cardFrame").contains { ($0["types"] as? [String]) == ["cc-exp", "cc-number"] } }
      try await js("clearInterval(window.__noise); 0")
    }
  }

  /// Patch 0026's native path: the page takes a field away every 100 ms (an engine wake each time, nothing added) after
  /// card fields were drawn once. They are still announced: a wake never puts off a scan already due. The test takes
  /// the fields away itself, every 100 ms, as a hidden web view's own timers don't keep that pace.
  func testTheNativePathAnnouncesCardFieldsWhileThePageKeepsTakingFieldsAway() async throws {
    for order in [Scripts.autofill, .passwordsThenAutofill, .autofillThenPasswords] {
      let pool = String(repeating: "<input type='hidden' name='h' value='x'>", count: 80)
      try await load("<div id='m'></div><div id='pool'>\(pool)</div>", scripts: order, native: true)
      try await Task.sleep(for: .milliseconds(150))
      let card: ([String: Any]) -> Bool = { ($0["types"] as? [String]) == ["cc-exp", "cc-number"] }
      XCTAssertFalse(recorder.all("cardFrame").contains { !(($0["types"] as? [String]) ?? []).isEmpty }, "no card fields yet (\(order))")
      try await js("document.getElementById('m').innerHTML = \"<input autocomplete='cc-number' \(Self.style)><input autocomplete='cc-exp' \(Self.style)>\"; 0")
      let start = Date()
      while !recorder.all("cardFrame").contains(where: card), Date().timeIntervalSince(start) < 4 {
        try await js("var p = document.getElementById('pool'); if (p.firstChild) p.removeChild(p.firstChild); 0")
        try await Task.sleep(for: .milliseconds(100))
      }
      let left = try await js("document.getElementById('pool').childNodes.length") as? Int ?? 0
      XCTAssertTrue(recorder.all("cardFrame").contains(where: card), "announced while fields were still being taken away (\(order))")
      XCTAssertGreaterThan(left, 0, "the take-aways hadn't stopped (\(order))")
    }
  }

  /// Patch 0026's native path: card fields added in the same task as a change that makes the login script eager (here a
  /// box turned into a password box, K1) are still announced. The page-wide observer attached after they were added has
  /// no record of them, so the engine's wake for them still ticks the watch.
  func testTheNativePathAnnouncesCardFieldsAddedAsTheWatchAttaches() async throws {
    for order in [Scripts.passwordsThenAutofill, .autofillThenPasswords] {
      try await load("""
        <form id="login" action="javascript:void(0)">
          <input id="u" name="username" autocomplete="username" \(Self.style)><input id="p" name="password" \(Self.style)>
        </form>
        <div id="m"></div>
        """, scripts: order, native: true)
      try await Task.sleep(for: .milliseconds(150))
      let idle = try await js("JSON.stringify(window.__dewFields.stats())") as? String
      XCTAssertEqual(idle?.contains("\"observing\":false"), true, "idle before (\(order)): \(idle ?? "nil")")
      try await js("""
        document.getElementById('m').innerHTML = "<input autocomplete='cc-number' \(Self.style)><input autocomplete='cc-exp' \(Self.style)>";
        document.getElementById('p').type = 'password'; 0
        """)
      try await until(timeout: 3) { self.recorder.all("cardFrame").contains { ($0["types"] as? [String]) == ["cc-exp", "cc-number"] } }
      let after = try await js("JSON.stringify(window.__dewFields.stats())") as? String
      XCTAssertEqual(after?.contains("\"observing\":true"), true, "the login script watches the box (\(order)): \(after ?? "nil")")
    }
  }

  /// Card fields that were there but hidden are announced once shown, when the page next adds a field of any kind (here a
  /// checkbox), as today.
  func testHiddenCardFieldsAreAnnouncedWhenAFieldIsAddedLater() async throws {
    try await load("""
      <form id="f" action="javascript:void(0)"><div id="card" style="display:none">
        <input id="num" autocomplete="cc-number" \(Self.style)><input id="exp" autocomplete="cc-exp" \(Self.style)>
      </div></form>
      """)
    try await Task.sleep(for: .milliseconds(600))
    XCTAssertFalse(recorder.all("cardFrame").contains { !(($0["types"] as? [String]) ?? []).isEmpty }, "hidden fields aren't announced")
    try await js("""
      document.getElementById('card').style.display = 'block';
      var c = document.createElement('input'); c.type = 'checkbox'; document.getElementById('f').appendChild(c); 0
      """)
    try await until(timeout: 3) { self.recorder.all("cardFrame").contains { ($0["types"] as? [String]) == ["cc-exp", "cc-number"] } }
  }

  /// Card fields moved (not made anew) from a hidden part of the page into a shown one: announced, as when they are added.
  func testCardFieldsMovedIntoViewAreAnnounced() async throws {
    try await load("""
      <div id="hidden" style="display:none"><div id="card">
        <input autocomplete="cc-number" \(Self.style)><input autocomplete="cc-exp" \(Self.style)>
      </div></div>
      <div id="shown"></div>
      """)
    try await Task.sleep(for: .milliseconds(600))
    XCTAssertFalse(recorder.all("cardFrame").contains { !(($0["types"] as? [String]) ?? []).isEmpty }, "hidden fields aren't announced")
    try await js("document.getElementById('shown').appendChild(document.getElementById('card')); 0")
    try await until(timeout: 3) { self.recorder.all("cardFrame").contains { ($0["types"] as? [String]) == ["cc-exp", "cc-number"] } }
  }

  /// Card fields added, then a page that never stops changing (only plain elements): the frame still reports its card
  /// fields while the changes go on; looking again after a rest never puts off a scan that is due.
  func testCardFieldsAreReportedWhileThePageKeepsChanging() async throws {
    try await load("<form id='f' action='javascript:void(0)'></form><div id='noise'></div>")
    try await js("""
      document.getElementById('f').innerHTML = "<input autocomplete='cc-number' style='width:150px;height:20px'><input autocomplete='cc-exp' style='width:80px;height:20px'>";
      window.__noise = setInterval(function () {
        var n = document.getElementById('noise'); n.appendChild(document.createElement('span'));
        if (n.childNodes.length > 20) n.textContent = '';
      }, 20); 0
      """)
    try await until(timeout: 2) { self.recorder.all("cardFrame").contains { ($0["types"] as? [String]) == ["cc-exp", "cc-number"] } }
    let stillChanging = try await js("window.__noise ? 1 : 0") as? Int
    try await js("clearInterval(window.__noise); 0")
    XCTAssertEqual(stillChanging, 1)
  }

  /// What the shared watch's rule costs a page with one text box whose other parts change once a second: it can't see
  /// what changed while it rests, so each change may ask for one whole-document scan (before: none). Counted, at most
  /// one a change.
  func testAPageWithAFieldAndPlainChangesScansAtMostOnceAChange() async throws {
    try await load("<input id='q' type='search' \(Self.style)><div id='noise'></div>")
    try await Task.sleep(for: .milliseconds(600))
    try await js("window.__scans0 = window.__scans; 0")
    for _ in 0..<5 {
      try await js("document.getElementById('noise').appendChild(document.createElement('span')); 0")
      try await Task.sleep(for: .seconds(1))
    }
    let scansValue = try await js("window.__scans - window.__scans0") as? Int
    let scans = try XCTUnwrap(scansValue)
    print("shared watch: \(scans) whole-document scans for 5 plain changes, one a second, beside one text box")
    XCTAssertLessThanOrEqual(scans, 5)
  }

  /// Card fields added hidden while the watch rests and a scan is already due, then shown by style before the next
  /// look: still reported (one more scan follows the one that was due), as today.
  func testCardFieldsShownAfterADueScanAreStillReported() async throws {
    try await load("<form id='f' action='javascript:void(0)'><input id='q' \(Self.style)></form><div id='noise'></div><div id='card' style='display:none'></div>")
    try await Task.sleep(for: .milliseconds(600))
    try await js("""
      var f = document.getElementById('f'), c = document.createElement('input'); c.type = 'checkbox'; f.appendChild(c);
      setTimeout(function () {
        document.getElementById('noise').appendChild(document.createElement('span'));
        setTimeout(function () {
          document.getElementById('card').innerHTML = "<input autocomplete='cc-number' style='width:150px;height:20px'><input autocomplete='cc-exp' style='width:80px;height:20px'>";
          setTimeout(function () { document.getElementById('card').style.display = 'block'; }, 300);
        }, 10);
      }, 150); 0
      """)
    try await until(timeout: 3) { self.recorder.all("cardFrame").contains { ($0["types"] as? [String]) == ["cc-exp", "cc-number"] } }
  }

  // MARK: The shared detector

  private func evaluated() async throws -> [String] { try await js("window.__evaluated || []") as? [String] ?? [] }

  /// This script alone and with the login script in either order: one detector evaluation per frame, before the first
  /// script, and the address form and the card form work each time.
  func testTheDetectorIsEvaluatedOnceAloneAndWithTheLoginScriptInEitherOrder() async throws {
    for (order, names) in [(Scripts.autofill, ["dew-fields", "dew-autofill"]),
                           (.passwordsThenAutofill, ["dew-fields", "dew-passwords", "dew-autofill"]),
                           (.autofillThenPasswords, ["dew-fields", "dew-autofill", "dew-passwords"])] {
      try await load(Self.declaredForm + Self.cardForm, scripts: order)
      let ran = try await evaluated()
      XCTAssertEqual(ran, names, "\(order)")
      let focus = try await focusField("name")
      XCTAssertEqual(focus["kind"] as? String, "address", "\(order)")
      let card = try await focusField("num")
      XCTAssertEqual(card["kind"] as? String, "card", "\(order)")
      let hooks = try await js("[typeof window.__dewPasswords, typeof window.__dewAutofill].join(' ')") as? String
      XCTAssertEqual(hooks, order == .autofill ? "undefined object" : "object object", "\(order)")
    }
  }

  /// The detector and this script as one string (`AutofillPageScript.source`) still work.
  func testTheAddressScriptAsOneScriptStillWorks() async throws {
    try await load(Self.declaredForm, scripts: .autofillAsOneScript)
    let focus = try await focusField("name")
    XCTAssertEqual(focus["kind"] as? String, "address")
    let ran = try await evaluated()
    XCTAssertEqual(ran, ["one script"])
  }

  /// A login script that can't even start (a syntax error), before or after this one, takes neither the detector nor
  /// this script with it.
  func testABrokenLoginScriptDoesNotStopTheAddressScript() async throws {
    for order in [Scripts.passwordsThenAutofill, .autofillThenPasswords] {
      try await load(Self.declaredForm, scripts: order, broken: [PasswordsPageScript.scriptName])
      let ran = try await evaluated()
      XCTAssertEqual(ran, ["dew-fields", "dew-autofill"], "the broken script ran nothing (\(order))")
      let focus = try await focusField("name")
      XCTAssertEqual(focus["kind"] as? String, "address", "\(order)")
      let token = try XCTUnwrap(focus["token"] as? String)
      try await dispatch(.fill(origin: origin, pageOrigin: origin, token: token, kind: .address,
                               values: AutofillValues.values(for: SavedAddress(fullName: "Jane Appleseed", street: "5 Elm St", postcode: "10001"))))
      let name = try await value("name")
      XCTAssertEqual(name, "Jane Appleseed", "\(order)")
    }
  }

  /// Focusing or clicking a non-text input (checkbox, button) skips layout queries and whole-document scans; focusing a
  /// field inside a `<form>` reads `form.elements` directly without a whole-document `querySelectorAll`.
  func testFocusSkipsNonTextInputsAndReadsFormElementsDirectly() async throws {
    try await load("""
      \(Self.declaredForm)
      <input id="cb" type="checkbox" tabindex="0" style="width:20px;height:20px">
      """, scripts: .passwordsThenAutofill)
    try await js("""
      window.__scans0 = window.__scans;
      window.__docQSA = 0;
      var origQSA = Document.prototype.querySelectorAll;
      Document.prototype.querySelectorAll = function () { window.__docQSA++; return origQSA.apply(this, arguments); };
      window.__cbLayouts = 0;
      var cb = document.getElementById('cb');
      Object.defineProperty(cb, 'offsetWidth', { get: function () { window.__cbLayouts++; return 20; } });
      Object.defineProperty(cb, 'offsetHeight', { get: function () { window.__cbLayouts++; return 20; } });
      cb.getClientRects = function () { window.__cbLayouts++; return [{ width: 20, height: 20 }]; };
      cb.dispatchEvent(new Event('pointerdown', { bubbles: true }));
      cb.dispatchEvent(new FocusEvent('focusin', { bubbles: true }));
      cb.focus(); 0
      """)
    let cbLayouts = try await js("window.__cbLayouts") as? Int
    let cbScans = try await js("window.__docQSA") as? Int
    XCTAssertEqual(cbLayouts, 0, "checkbox focus / pointerdown must not force layout")
    XCTAssertEqual(cbScans, 0, "checkbox focus / pointerdown must not scan the document")

    let focus = try await focusField("name")
    XCTAssertEqual(focus["kind"] as? String, "address")
    let formScans = try await js("window.__docQSA") as? Int
    XCTAssertEqual(formScans, 0, "form-associated field focus reads form.elements without any whole-document querySelectorAll")
  }
}
