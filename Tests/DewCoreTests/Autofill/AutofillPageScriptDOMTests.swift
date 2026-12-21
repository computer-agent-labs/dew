import AppKit
import WebKit
import XCTest
@testable import DewCore

/// Runs the address-form content script in a real DOM (a WKWebView with a `window.dew` shim standing in for the CEF
/// bridge), as `PasswordsPageScriptDOMTests` does for logins: field detection, the messages it posts, the fills it
/// accepts. No network: pages are HTML strings with an https base URL.
@MainActor
final class AutofillPageScriptDOMTests: XCTestCase {
  @MainActor
  final class Recorder {
    var messages: [[String: Any]] = []
    /// Each frame that posted, by its token: where the harness delivers payloads, as the engine does (by origin).
    var frames: [String: WKFrameInfo] = [:]
    private let waiters = DOMWaiters()

    func receive(_ message: WKScriptMessage) {
      guard let envelope = message.body as? [String: Any], envelope["name"] as? String == AutofillPageScript.messageName,
            let body = envelope["body"] as? String,
            let object = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any] else { return }
      messages.append(object)
      if let token = object["token"] as? String { frames[token] = message.frameInfo }
      waiters.notify()
    }
    func last(_ type: String) -> [String: Any]? { messages.last { $0["type"] as? String == type } }
    func all(_ type: String) -> [[String: Any]] { messages.filter { $0["type"] as? String == type } }

    func until(timeout: TimeInterval = 5, _ condition: @escaping @MainActor () -> Bool) async throws {
      try await waiters.wait(
        timeout: timeout,
        describeTimeout: { [weak self] in
          "timed out; messages: \((self?.messages ?? []).map { "\($0["type"] ?? "?")" })"
        },
        condition
      )
    }
  }

  private nonisolated static let pool = DOMTestWebViewPool.shared
  private static let defaultFrame = CGRect(x: 0, y: 0, width: 800, height: 900)
  private var host: DOMTestWebView?
  private var webView: WKWebView! { host?.webView }
  private var recorder: Recorder!
  private static let origin = "https://shop.example.com"
  private var origin: String { Self.origin }

  override func tearDown() async throws {
    if let host {
      Self.pool.checkin(host)
      self.host = nil
    }
    recorder = nil
  }

  /// Which scripts a frame gets, injected as the CEF engine evaluates them (`PageScriptInjection`: the shared detector
  /// once, then each script), or `autofillAsOneScript`: `AutofillPageScript.source`, the detector and this script as one
  /// string, as an engine that doesn't share preludes runs it.
  enum Scripts: Sendable { case autofill, passwordsThenAutofill, autofillThenPasswords, autofillAsOneScript }

  private static let shimSource = """
    window.__scans = 0;
    (function () {
      var all = Document.prototype.querySelectorAll;
      Document.prototype.querySelectorAll = function (s) { if (s === 'input,select,textarea') window.__scans++; return all.apply(this, arguments); };
    })();
    window.dew = { postMessage: function (n, b) { window.webkit.messageHandlers.dew.postMessage({ name: n, body: b }); } };
    """

  private static func scriptSources(scripts: Scripts, broken: Set<String>, native: Bool) -> [String] {
    var sources = [shimSource]
    if native {
      sources.append(PageScriptInjection.nativeFormSignalStandIn)
    }
    let passwords = PasswordsPageScript.userScript, autofill = AutofillPageScript.userScript
    let userScripts: [UserScript] = switch scripts {
    case .autofill, .autofillAsOneScript: [autofill]
    case .passwordsThenAutofill: [passwords, autofill]
    case .autofillThenPasswords: [autofill, passwords]
    }
    let scriptBodies: [String] = scripts == .autofillAsOneScript
      ? ["(window.__evaluated = window.__evaluated || []).push('one script');\n" + AutofillPageScript.source]
      : PageScriptInjection.evaluations(userScripts, broken: broken).map {
        "(window.__evaluated = window.__evaluated || []).push('\($0.name)');\n" + $0.source
      }
    sources.append(contentsOf: scriptBodies)
    return sources
  }

  /// `broken`: these scripts' own sources are replaced by a syntax error (`PageScriptInjection`). Each evaluation also
  /// notes its name in `window.__evaluated` first. `native`: patch 0026's native path, its engine played by
  /// `PageScriptInjection.nativeFormSignalStandIn`.
  private func load(_ body: String, scripts: Scripts = .autofill, broken: Set<String> = [], native: Bool = false) async throws {
    let sources = Self.scriptSources(scripts: scripts, broken: broken, native: native)
    let activeHost: DOMTestWebView
    if let existing = host {
      activeHost = existing
    } else {
      activeHost = await Self.pool.checkout(frame: Self.defaultFrame, preferredSources: sources)
      host = activeHost
    }
    let rec = Recorder()
    recorder = rec
    try await activeHost.load(
      html: "<!doctype html><html><body>\(body)</body></html>",
      baseURL: URL(string: origin + "/checkout")!,
      frame: Self.defaultFrame,
      sources: sources
    ) { message in
      rec.receive(message)
    }
  }

  private static func withLoadedPage<T>(
    _ body: String,
    scripts: Scripts = .autofill,
    broken: Set<String> = [],
    native: Bool = false,
    _ work: @MainActor (DOMTestWebView, Recorder) async throws -> T
  ) async throws -> T {
    let sources = Self.scriptSources(scripts: scripts, broken: broken, native: native)
    return try await Self.pool.withView(frame: Self.defaultFrame, preferredSources: sources) { view in
      let rec = Recorder()
      try await view.load(
        html: "<!doctype html><html><body>\(body)</body></html>",
        baseURL: URL(string: Self.origin + "/checkout")!,
        frame: Self.defaultFrame,
        sources: sources
      ) { message in
        rec.receive(message)
      }
      return try await work(view, rec)
    }
  }

  private func until(timeout: TimeInterval = 5, _ condition: @escaping @MainActor () -> Bool) async throws {
    try await recorder.until(timeout: timeout, condition)
  }

  @discardableResult
  private func js(_ script: String) async throws -> Any? {
    guard let host else { throw DOMTestWebView.Timeout(description: "no web view loaded") }
    return try await host.evalJS(script)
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
    guard let host else { throw DOMTestWebView.Timeout(description: "no web view loaded") }
    var lastFrame: WKFrameInfo?
    for frame in recorder.frames.values where Self.origin(of: frame) == payload.targetOrigin {
      _ = try? await host.evalJS(AutofillPageScript.dispatchScript(payload) + " 0", in: frame)
      lastFrame = frame
    }
    try await host.flushMessages(in: lastFrame)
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
    try await PageScriptInjection.drainPage(webView, ms: 100)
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
    // The frame's token is random hex, which can hold "123" too: it's left out of the search.
    var read = submit
    read["token"] = nil
    XCTAssertFalse(String(describing: read).contains("123"), "the security code is never read")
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
                             values: ["cc-number": ["4242424242424242"], "cc-exp": ["04/28", "04/2028"]],
                             companion: true))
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
    struct Outcome: Sendable {
      let order: Scripts
      let stats: String?
      let hadCardFieldsBefore: Bool
    }
    let orders: [Scripts] = [.autofill, .passwordsThenAutofill, .autofillThenPasswords]
    let outcomes = try await DOMTestWebViewPool.runConcurrently(orders) { order in
      try await Self.withLoadedPage("""
        <iframe id="fr" style="width:400px;height:120px;border:0" srcdoc="<div id='m'></div><div id='noise'></div>"></iframe>
        """, scripts: order, native: true) { view, rec in
        for _ in 0..<100 {
          if (try? await view.evalJS("document.getElementById('fr').contentDocument && document.getElementById('fr').contentDocument.getElementById('m') ? 1 : 0") as? Int) == 1 { break }
          try await Task.sleep(for: .milliseconds(20))
        }
        try await Task.sleep(for: .milliseconds(150))
        let stats = try await view.evalJS("JSON.stringify(document.getElementById('fr').contentWindow.__dewFields.stats())") as? String
        let hadBefore = rec.all("cardFrame").contains { !(($0["types"] as? [String]) ?? []).isEmpty }
        try await view.evalJS("""
          var d = document.getElementById('fr').contentDocument;
          window.__noise = setInterval(function () {
            var n = d.getElementById('noise'); n.appendChild(d.createElement('span'));
            if (n.childNodes.length > 20) n.textContent = '';
          }, 5);
          setTimeout(function () {
            d.getElementById('m').innerHTML = "<input autocomplete='cc-number' style='width:150px;height:20px'><input autocomplete='cc-exp' style='width:80px;height:20px'>";
          }, 12); 0
          """)
        try await rec.until(timeout: 3) { rec.all("cardFrame").contains { ($0["types"] as? [String]) == ["cc-exp", "cc-number"] } }
        try await view.evalJS("clearInterval(window.__noise); 0")
        return Outcome(order: order, stats: stats, hadCardFieldsBefore: hadBefore)
      }
    }
    for o in outcomes {
      XCTAssertEqual(o.stats?.contains("\"native\":true"), true, "\(o.order): \(o.stats ?? "nil")")
      XCTAssertEqual(o.stats?.contains("\"built\":false"), true, "no page-wide observer (\(o.order)): \(o.stats ?? "nil")")
      XCTAssertFalse(o.hadCardFieldsBefore, "no card fields yet (\(o.order))")
    }
  }

  /// Patch 0026's native path: the page takes a field away every 100 ms (an engine wake each time, nothing added) after
  /// card fields were drawn once. They are still announced: a wake never puts off a scan already due. The test takes
  /// the fields away itself, every 100 ms, as a hidden web view's own timers don't keep that pace.
  func testTheNativePathAnnouncesCardFieldsWhileThePageKeepsTakingFieldsAway() async throws {
    struct Outcome: Sendable {
      let order: Scripts
      let hadCardFieldsBefore: Bool
      let announced: Bool
      let left: Int
    }
    let orders: [Scripts] = [.autofill, .passwordsThenAutofill, .autofillThenPasswords]
    let poolHtml = String(repeating: "<input type='hidden' name='h' value='x'>", count: 80)
    let outcomes = try await DOMTestWebViewPool.runConcurrently(orders) { order in
      try await Self.withLoadedPage("<div id='m'></div><div id='pool'>\(poolHtml)</div>", scripts: order, native: true) { view, rec in
        try await Task.sleep(for: .milliseconds(150))
        let card: ([String: Any]) -> Bool = { ($0["types"] as? [String]) == ["cc-exp", "cc-number"] }
        let hadBefore = rec.all("cardFrame").contains { !(($0["types"] as? [String]) ?? []).isEmpty }
        try await view.evalJS("document.getElementById('m').innerHTML = \"<input autocomplete='cc-number' \(Self.style)><input autocomplete='cc-exp' \(Self.style)>\"; 0")
        let start = Date()
        while !rec.all("cardFrame").contains(where: card), Date().timeIntervalSince(start) < 4 {
          try await view.evalJS("var p = document.getElementById('pool'); if (p.firstChild) p.removeChild(p.firstChild); 0")
          try await Task.sleep(for: .milliseconds(100))
        }
        let left = try await view.evalJS("document.getElementById('pool').childNodes.length") as? Int ?? 0
        return Outcome(order: order, hadCardFieldsBefore: hadBefore,
                       announced: rec.all("cardFrame").contains(where: card), left: left)
      }
    }
    for o in outcomes {
      XCTAssertFalse(o.hadCardFieldsBefore, "no card fields yet (\(o.order))")
      XCTAssertTrue(o.announced, "announced while fields were still being taken away (\(o.order))")
      XCTAssertGreaterThan(o.left, 0, "the take-aways hadn't stopped (\(o.order))")
    }
  }

  /// Patch 0026's native path: card fields added in the same task as a change that makes the login script eager (here a
  /// box turned into a password box, K1) are still announced. The page-wide observer attached after they were added has
  /// no record of them, so the engine's wake for them still ticks the watch.
  func testTheNativePathAnnouncesCardFieldsAddedAsTheWatchAttaches() async throws {
    struct Outcome: Sendable {
      let order: Scripts
      let idle: String?
      let after: String?
    }
    let orders: [Scripts] = [.passwordsThenAutofill, .autofillThenPasswords]
    let outcomes = try await DOMTestWebViewPool.runConcurrently(orders) { order in
      try await Self.withLoadedPage("""
        <form id="login" action="javascript:void(0)">
          <input id="u" name="username" autocomplete="username" \(Self.style)><input id="p" name="password" \(Self.style)>
        </form>
        <div id="m"></div>
        """, scripts: order, native: true) { view, rec in
        try await Task.sleep(for: .milliseconds(150))
        let idle = try await view.evalJS("JSON.stringify(window.__dewFields.stats())") as? String
        try await view.evalJS("""
          document.getElementById('m').innerHTML = "<input autocomplete='cc-number' \(Self.style)><input autocomplete='cc-exp' \(Self.style)>";
          document.getElementById('p').type = 'password'; 0
          """)
        try await rec.until(timeout: 3) { rec.all("cardFrame").contains { ($0["types"] as? [String]) == ["cc-exp", "cc-number"] } }
        let after = try await view.evalJS("JSON.stringify(window.__dewFields.stats())") as? String
        return Outcome(order: order, idle: idle, after: after)
      }
    }
    for o in outcomes {
      XCTAssertEqual(o.idle?.contains("\"observing\":false"), true, "idle before (\(o.order)): \(o.idle ?? "nil")")
      XCTAssertEqual(o.after?.contains("\"observing\":true"), true, "the login script watches the box (\(o.order)): \(o.after ?? "nil")")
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

  /// Pre-0058 `document.open()` without `rebind()` breaks the private document canary and rejects stale-token card fills.
  func testDocumentOpenWithoutRebindRejectsCardFill() async throws {
    try await load(Self.cardForm)
    let focus = try await focusField("num")
    let token = try XCTUnwrap(focus["token"] as? String)
    try await js("""
      document.open();
      document.write('<!doctype html><html><body><form id="c"><input id="num" autocomplete="cc-number" style="width:200px;height:20px"></form></body></html>');
      document.close(); 0
      """)
    try await dispatch(.fill(origin: origin, pageOrigin: origin, token: token, kind: .card,
                             values: ["cc-number": ["4111111111111111"]]))
    let numVal = try await value("num")
    XCTAssertEqual(numVal, "", "document.open() without rebind must reject stale-token card fill")
  }

  /// Focused card fills stay bound to expectedFieldId (never broadening to another form when detached or refocused),
  /// revalidate reclassified fields mid-fill, and never pass card values to poisoned Object.keys.
  func testCardFillFieldIdReclassificationAndObjectKeysIsolation() async throws {
    try await load("""
      <form id="c1">
        <input id="h1" autocomplete="cc-name" \(Self.style)>
        <input id="n1" autocomplete="cc-number" \(Self.style)>
      </form>
      <form id="c2">
        <input id="h2" autocomplete="cc-name" \(Self.style)>
        <input id="n2" autocomplete="cc-number" \(Self.style)>
      </form>
      """)
    let f1 = try await focusField("n1")
    let token = try XCTUnwrap(f1["token"] as? String)
    let id1 = try XCTUnwrap(f1["fieldId"] as? Int)
    _ = try await focusField("n2")
    try await dispatch(.fill(origin: origin, pageOrigin: origin, token: token, kind: .card,
                             values: ["cc-number": ["4111111111111111"]], expectedFieldId: id1, companion: false))
    let n2AfterMismatch = try await value("n2")
    XCTAssertEqual(n2AfterMismatch, "", "expectedFieldId from Form 1 must not fill Form 2")

    // Reclassifying cc-number during cc-name's synchronous input handler prevents card number write,
    // and poisoned Object.keys / Array.prototype.filter / Array.prototype[0] setter / String.prototype.replace /
    // String.prototype.toLowerCase never see the saved card number.
    try await js("""
      window.__secretLeaks = 0;
      window.__origKeys = Object.keys;
      window.__origFilter = Array.prototype.filter;
      window.__origReplace = String.prototype.replace;
      window.__origLower = String.prototype.toLowerCase;
      Object.defineProperty(Array.prototype, '0', {
        configurable: true,
        get: function () { return undefined; },
        set: function (v) {
          if (v === '4111111111111111') window.__secretLeaks++;
          Object.defineProperty(this, '0', { value: v, writable: true, enumerable: true, configurable: true });
        }
      });
      Object.keys = function (obj) {
        if (obj && Array.isArray(obj['cc-number']) && typeof obj['cc-number'][0] === 'string') window.__secretLeaks++;
        return window.__origKeys.apply(Object, arguments);
      };
      Array.prototype.filter = function () {
        for (var i = 0; i < this.length; i++) if (this[i] === '4111111111111111') window.__secretLeaks++;
        return window.__origFilter.apply(this, arguments);
      };
      String.prototype.replace = function () {
        if (String(this).indexOf('4111111111111111') >= 0) window.__secretLeaks++;
        return window.__origReplace.apply(this, arguments);
      };
      String.prototype.toLowerCase = function () {
        if (String(this).indexOf('4111111111111111') >= 0) window.__secretLeaks++;
        return window.__origLower.apply(this, arguments);
      };
      document.getElementById('h1').addEventListener('input', function () {
        document.getElementById('n1').setAttribute('autocomplete', 'name');
      });
      0
      """)
    let f1Again = try await focusField("h1")
    let id1Again = try XCTUnwrap(f1Again["fieldId"] as? Int)
    try await dispatch(.fill(origin: origin, pageOrigin: origin, token: token, kind: .card,
                             values: ["cc-name": ["Jane Appleseed"], "cc-number": ["4111111111111111"]],
                             expectedFieldId: id1Again, companion: false))
    let leaks = try await js("delete Array.prototype['0']; Object.keys = window.__origKeys; Array.prototype.filter = window.__origFilter; String.prototype.replace = window.__origReplace; String.prototype.toLowerCase = window.__origLower; window.__secretLeaks") as? Int
    let h1Val = try await value("h1")
    let n1Val = try await value("n1")
    XCTAssertEqual(leaks, 0, "poisoned Object.keys / Array.prototype / String.prototype must never see saved card numbers")
    XCTAssertEqual(h1Val, "Jane Appleseed")
    XCTAssertEqual(n1Val, "", "field reclassified away from cc-number mid-fill must not receive card number")

    // Moving a focused card input to a different form during Touch ID (even if refocused!) allocates a fresh fieldId,
    // rejects the old expectedFieldId, and fills neither the moved input nor the new form's companion fields.
    try await load("""
      <form id="cf1">
        <input id="cn1" autocomplete="cc-number" \(Self.style)>
        <input id="ch1" autocomplete="cc-name" \(Self.style)>
      </form>
      <form id="cf2">
        <input id="ch2" autocomplete="cc-name" \(Self.style)>
      </form>
      """)
    let moveFocus = try await focusField("cn1")
    let moveToken = try XCTUnwrap(moveFocus["token"] as? String)
    let moveId = try XCTUnwrap(moveFocus["fieldId"] as? Int)
    try await js("var el = document.getElementById('cn1'); document.getElementById('cf2').appendChild(el); el.blur(); 0")
    let refocused = try await focusField("cn1")
    let moveId2 = try XCTUnwrap(refocused["fieldId"] as? Int)
    XCTAssertNotEqual(moveId, moveId2, "refocusing a moved card input must allocate a new fieldId")
    let moveRes = try await js(AutofillPageScript.dispatchScript(.fill(origin: origin, pageOrigin: origin, token: moveToken, kind: .card,
                                                                       values: ["cc-number": ["4111111111111111"], "cc-name": ["Jane Appleseed"]],
                                                                       expectedFieldId: moveId, companion: false))) as? [String: Any]
    let cn1Moved = try await value("cn1")
    let ch2Moved = try await value("ch2")
    XCTAssertEqual(moveRes?["accepted"] as? Bool, false, "form owner change during Touch ID must reject card fill")
    XCTAssertEqual(cn1Moved, "")
    XCTAssertEqual(ch2Moved, "", "new form companion fields must not be filled after input moved forms")

    // Detaching the primary card input inside its synchronous input handler must return false so companion frames are not unlocked.
    try await load("""
      <form id="df1">
        <input id="dn1" autocomplete="cc-number" \(Self.style)>
      </form>
      """)
    let detachFocus = try await focusField("dn1")
    let detachToken = try XCTUnwrap(detachFocus["token"] as? String)
    let detachId = try XCTUnwrap(detachFocus["fieldId"] as? Int)
    try await js("document.getElementById('dn1').addEventListener('input', function () { this.remove(); }); 0")
    let detachRes = try await js(AutofillPageScript.dispatchScript(.fill(origin: origin, pageOrigin: origin, token: detachToken, kind: .card,
                                                                         values: ["cc-number": ["4111111111111111"]],
                                                                         expectedFieldId: detachId, companion: false))) as? [String: Any]
    XCTAssertEqual(detachRes?["accepted"] as? Bool, false, "detaching primary card field during input handler must reject confirmation")
    XCTAssertEqual(detachRes?["wrote"] as? Bool, true, "detaching primary card field after receiving the value must preserve wrote:true for partial-fill reporting")

    // Refocusing a reclassified primary card input mid-fill rejects remaining card writes and confirmation.
    try await load("""
      <form id="rcf">
        <input id="rch" autocomplete="cc-name" \(Self.style)>
        <input id="rcn" autocomplete="cc-number" \(Self.style)>
      </form>
      """)
    let rcfFocus = try await focusField("rch")
    let rcfToken = try XCTUnwrap(rcfFocus["token"] as? String)
    let rcfId = try XCTUnwrap(rcfFocus["fieldId"] as? Int)
    try await js("""
      document.getElementById('rch').addEventListener('input', function () {
        this.setAttribute('autocomplete', 'cc-exp');
        this.blur();
        this.focus();
      }); 0
      """)
    let rcfRes = try await js(AutofillPageScript.dispatchScript(.fill(origin: origin, pageOrigin: origin, token: rcfToken, kind: .card,
                                                                      values: ["cc-name": ["Jane Appleseed"], "cc-number": ["4111111111111111"]],
                                                                      expectedFieldId: rcfId, companion: false))) as? [String: Any]
    let rcnVal = try await value("rcn")
    XCTAssertEqual(rcfRes?["accepted"] as? Bool, false, "reclassifying and refocusing primary field mid-fill must reject confirmation")
    XCTAssertEqual(rcnVal, "", "reclassifying and refocusing primary field mid-fill must stop card-number write")

    // Moving a companion card field into another form during an earlier field's input callback rejects its write.
    try await load("""
      <form id="cmf1">
        <input id="cmh" autocomplete="cc-name" \(Self.style)>
        <input id="cmn" autocomplete="cc-number" \(Self.style)>
      </form>
      <form id="cmf2"></form>
      """)
    let cmFocus = try await focusField("cmh")
    let cmToken = try XCTUnwrap(cmFocus["token"] as? String)
    try await js("""
      document.getElementById('cmh').addEventListener('input', function () {
        document.getElementById('cmf2').appendChild(document.getElementById('cmn'));
      }); 0
      """)
    let cmRes = try await js(AutofillPageScript.dispatchScript(.fill(origin: origin, pageOrigin: origin, token: cmToken, kind: .card,
                                                                     values: ["cc-name": ["Jane Appleseed"], "cc-number": ["4111111111111111"]],
                                                                     companion: true))) as? [String: Any]
    let cmnVal = try await value("cmn")
    XCTAssertEqual(cmRes?["accepted"] as? Bool, true)
    XCTAssertEqual(cmRes?["wrote"] as? Bool, true)
    XCTAssertEqual(cmnVal, "", "companion field moved into another form before its turn must not receive card number")

    // CSS-only hiding (stylesheet toggle without DOM mutation) of focused address field stops remaining writes,
    // and CSS-only reveal of a password field turns the form into a login and stops remaining address writes.
    try await load("""
      <style id="hideCss">#afn { display: none !important; }</style>
      <form id="afh">
        <input id="afn" autocomplete="name" style="width:220px;height:22px;margin:4px">
        <input id="afe" autocomplete="email" style="width:220px;height:22px;margin:4px">
        <select id="afr" autocomplete="address-level1" style="width:220px;height:22px;margin:4px">
          <option value="">Region</option>
          <option value="PL-SL">Śląskie</option>
        </select>
      </form>
      """)
    try await js("document.getElementById('hideCss').sheet.disabled = true; 0")
    let afFocus = try await focusField("afn")
    let afToken = try XCTUnwrap(afFocus["token"] as? String)
    let afId = try XCTUnwrap(afFocus["fieldId"] as? Int)
    try await js("""
      document.getElementById('afn').addEventListener('input', function () {
        document.getElementById('hideCss').sheet.disabled = false;
      }); 0
      """)
    try await dispatch(.fill(origin: origin, pageOrigin: origin, token: afToken, kind: .address,
                             values: ["name": ["Jane Appleseed"], "email": ["jane@example.com"]],
                             expectedFieldId: afId, companion: false))
    let afnHidden = try await js("getComputedStyle(document.getElementById('afn')).display === 'none' && document.getElementById('afn').offsetWidth === 0") as? Bool
    let afeVal = try await value("afe")
    XCTAssertEqual(afnHidden, true, "fixture stylesheet must actually hide the focused input")
    XCTAssertEqual(afeVal, "", "CSS-only hiding of focused address field must stop remaining writes")

    try await load("""
      <style id="pwCss">#afp { display: none !important; }</style>
      <form id="afpw">
        <input id="afpn" autocomplete="name" style="width:220px;height:22px;margin:4px">
        <input id="afpe" autocomplete="email" style="width:220px;height:22px;margin:4px">
        <input id="afp" type="password" style="width:220px;height:22px;margin:4px">
      </form>
      """)
    let afpFocus = try await focusField("afpn")
    let afpToken = try XCTUnwrap(afpFocus["token"] as? String)
    let afpId = try XCTUnwrap(afpFocus["fieldId"] as? Int)
    try await js("""
      document.getElementById('afpn').addEventListener('input', function () {
        document.getElementById('pwCss').sheet.disabled = true;
      }); 0
      """)
    try await dispatch(.fill(origin: origin, pageOrigin: origin, token: afpToken, kind: .address,
                             values: ["name": ["Jane Appleseed"], "email": ["jane@example.com"]],
                             expectedFieldId: afpId, companion: false))
    let afpVisible = try await js("document.getElementById('afp').offsetWidth > 0") as? Bool
    let afpeVal = try await value("afpe")
    XCTAssertEqual(afpVisible, true, "fixture stylesheet toggle must reveal the password input")
    XCTAssertEqual(afpeVal, "", "CSS-only reveal of password field mid-fill must stop remaining address writes")
  }

  func testCardFillAllowedTypesSplitAutoAdvanceAndShadowListeners() async throws {
    // allowedTypes restricts destination fields so backing cc-name for cc-given-name never fills cc-name,
    // fieldset[disabled] skips non-legend controls, and poisoned Function.prototype.call never sees secrets.
    try await load("""
      <form id="atf">
        <input id="atnum" autocomplete="cc-number" \(Self.style)>
        <input id="atg" autocomplete="cc-given-name" \(Self.style)>
        <input id="atn" autocomplete="cc-name" \(Self.style)>
        <fieldset disabled><input id="atd" autocomplete="cc-exp" \(Self.style)></fieldset>
      </form>
      """)
    let atFocus = try await focusField("atg")
    let atToken = try XCTUnwrap(atFocus["token"] as? String)
    try await js("""
      window.__callLeaks = 0;
      window.__origFnCall = Function.prototype.call;
      Function.prototype.call = function () {
        for (var i = 0; i < arguments.length; i++) if (arguments[i] === 'Jane Appleseed') window.__callLeaks++;
        return window.__origFnCall.apply(this, arguments);
      }; 0
      """)
    try await dispatch(.fill(origin: origin, pageOrigin: origin, token: atToken, kind: .card,
                             values: ["cc-name": ["Jane Appleseed"], "cc-exp-month": ["04"], "cc-exp-year": ["2028"]],
                             companion: true, allowedTypes: ["cc-given-name", "cc-exp"]))
    let callLeaks = try await js("Function.prototype.call = window.__origFnCall; window.__callLeaks") as? Int
    let atgVal = try await value("atg")
    let atnVal = try await value("atn")
    let atdVal = try await value("atd")
    XCTAssertEqual(callLeaks, 0, "native setters must not resolve Function.prototype.call through the page")
    XCTAssertEqual(atgVal, "Jane", "approved cc-given-name receives derived first name")
    XCTAssertEqual(atnVal, "", "unapproved cc-name must not be filled from backing value")
    XCTAssertEqual(atdVal, "", "control inside disabled fieldset must not be filled")

    try await load("""
      <form id="afi">
        <input id="afin" autocomplete="name" \(Self.style)>
        <select id="afir" autocomplete="address-level1" \(Self.style)>
          <option value="">Region</option>
          <option value="PL-SL">Śląskie</option>
        </select>
      </form>
      """)
    let afiFocus = try await focusField("afin")
    let afiToken = try XCTUnwrap(afiFocus["token"] as? String)
    let afiId = try XCTUnwrap(afiFocus["fieldId"] as? Int)
    try await js("""
      window.__origToLower = String.prototype.toLowerCase;
      window.__origNorm = String.prototype.normalize;
      String.prototype.toLowerCase = function () { return 'poison'; };
      String.prototype.normalize = function () { return 'poison'; }; 0
      """)
    try await dispatch(.fill(origin: origin, pageOrigin: origin, token: afiToken, kind: .address,
                             values: ["name": ["Jan Kowalski"], "address-level1": ["Slaskie"]],
                             expectedFieldId: afiId, companion: false))
    let afirVal = try await js("String.prototype.toLowerCase = window.__origToLower; String.prototype.normalize = window.__origNorm; document.getElementById('afir').value") as? String
    XCTAssertEqual(afirVal, "PL-SL", "Slaskie must match Śląskie via trusted Unicode normalization")

    // Moving focus to another eligible card form during a manual card fill aborts remaining writes and confirmation.
    try await load("""
      <form id="cfocus1">
        <input id="cfn1" autocomplete="cc-name" \(Self.style)>
        <input id="cfnum1" autocomplete="cc-number" \(Self.style)>
      </form>
      <form id="cfocus2">
        <input id="cfnum2" autocomplete="cc-number" \(Self.style)>
      </form>
      """)
    let cfFocus = try await focusField("cfn1")
    let cfTok = try XCTUnwrap(cfFocus["token"] as? String)
    let cfId = try XCTUnwrap(cfFocus["fieldId"] as? Int)
    try await js("document.getElementById('cfn1').addEventListener('input', function () { document.getElementById('cfnum2').focus(); }); 0")
    let cfRes = try await js(AutofillPageScript.dispatchScript(.fill(origin: origin, pageOrigin: origin, token: cfTok, kind: .card,
                                                                     values: ["cc-name": ["Jane Appleseed"], "cc-number": ["4111111111111111"]],
                                                                     expectedFieldId: cfId, companion: false))) as? [String: Any]
    let cfNum1Val = try await value("cfnum1")
    let cfNum2Val = try await value("cfnum2")
    XCTAssertEqual(cfRes?["accepted"] as? Bool, false, "focus moving to another card form mid-fill must reject primary confirmation")
    XCTAssertEqual(cfNum1Val, "", "original card number must remain empty after focus moved to another form")
    XCTAssertEqual(cfNum2Val, "", "newly focused card form must not receive card number")

    // Same-task remove + reinsert retires the card fieldId and emits detached blur even though el.isConnected is true again.
    try await load("""
      <form id="cdup">
        <input id="cdupn" autocomplete="cc-number" \(Self.style)>
      </form>
      """)
    let cdup1 = try await focusField("cdupn")
    let cdupId1 = try XCTUnwrap(cdup1["fieldId"] as? Int)
    let focusBefore = recorder.all("focus").count
    try await js("var f = document.getElementById('cdup'), el = document.getElementById('cdupn'); el.remove(); f.appendChild(el); 0")
    try await until { self.recorder.all("blur").contains { ($0["detached"] as? Bool) == true } }
    try await js("var el = document.getElementById('cdupn'); el.blur(); el.focus(); 0")
    try await until { self.recorder.all("focus").count > focusBefore }
    let cdupId2 = try XCTUnwrap(recorder.all("focus").last?["fieldId"] as? Int)
    XCTAssertNotEqual(cdupId1, cdupId2, "same-task remove + reinsert + refocus must retire card fieldId")

    // Split card-number auto-advance focusing next box mid-fill must succeed without posting a spurious focus/blur.
    try await load("""
      <form id="csplit">
        <input id="sp1" autocomplete="cc-number" maxlength="4" \(Self.style)>
        <input id="sp2" autocomplete="cc-number" maxlength="4" \(Self.style)>
        <input id="sp3" autocomplete="cc-number" maxlength="4" \(Self.style)>
        <input id="sp4" autocomplete="cc-number" maxlength="4" \(Self.style)>
      </form>
      """)
    let spFocus = try await focusField("sp1")
    let spTok = try XCTUnwrap(spFocus["token"] as? String)
    let spId = try XCTUnwrap(spFocus["fieldId"] as? Int)
    let spFocusCount = recorder.all("focus").count
    let spBlurCount = recorder.all("blur").count
    try await js("""
      ['sp1','sp2','sp3'].forEach(function (id, idx) {
        document.getElementById(id).addEventListener('input', function () {
          document.getElementById('sp' + (idx + 2)).focus();
        });
      }); 0
      """)
    let spRes = try await js(AutofillPageScript.dispatchScript(.fill(origin: origin, pageOrigin: origin, token: spTok, kind: .card,
                                                                     values: ["cc-number": ["4242424242424242"]],
                                                                     expectedFieldId: spId, companion: false))) as? [String: Any]
    let spVals = try await js("[document.getElementById('sp1').value,document.getElementById('sp2').value,document.getElementById('sp3').value,document.getElementById('sp4').value].join('-')") as? String
    XCTAssertEqual(spRes?["accepted"] as? Bool, true, "split card-number auto-advance must confirm primary fill")
    XCTAssertEqual(spRes?["wrote"] as? Bool, true)
    XCTAssertEqual(spVals, "4242-4242-4242-4242")
    XCTAssertEqual(recorder.all("focus").count, spFocusCount, "split auto-advance must not emit spurious focus before confirmation")
    XCTAssertEqual(recorder.all("blur").count, spBlurCount, "split auto-advance must not emit spurious blur before confirmation")

    // Unicode nonbreaking and ideographic spaces split full names cleanly into given/family fields.
    try await load("""
      <form id="uspace">
        <input id="usg" autocomplete="given-name" \(Self.style)>
        <input id="usf" autocomplete="family-name" \(Self.style)>
        <input id="use" autocomplete="email" \(Self.style)>
      </form>
      """)
    let usFocus = try await focusField("usg")
    let usTok = try XCTUnwrap(usFocus["token"] as? String)
    let usId = try XCTUnwrap(usFocus["fieldId"] as? Int)
    try await dispatch(.fill(origin: origin, pageOrigin: origin, token: usTok, kind: .address,
                             values: ["name": ["Jane\u{00A0}\u{3000}Appleseed"], "email": ["jane@example.com"]],
                             expectedFieldId: usId, companion: false))
    let usgVal = try await value("usg")
    let usfVal = try await value("usf")
    XCTAssertEqual(usgVal, "Jane")
    XCTAssertEqual(usfVal, "Appleseed")

    // Single-box cc-number auto-advancing to cc-exp and cc-exp auto-advancing to cc-csc must confirm without spurious focus/blur.
    try await load("""
      <form id="cadv">
        <input id="canum" autocomplete="cc-number" \(Self.style)>
        <input id="caexp" autocomplete="cc-exp" \(Self.style)>
        <input id="cacsc" autocomplete="cc-csc" \(Self.style)>
      </form>
      """)
    let caFocus = try await focusField("canum")
    let caTok = try XCTUnwrap(caFocus["token"] as? String)
    let caId = try XCTUnwrap(caFocus["fieldId"] as? Int)
    let caFocusCount = recorder.all("focus").count
    let caBlurCount = recorder.all("blur").count
    try await js("""
      document.getElementById('canum').addEventListener('input', function () { document.getElementById('caexp').focus(); });
      document.getElementById('caexp').addEventListener('input', function () { document.getElementById('cacsc').focus(); }); 0
      """)
    let caRes = try await js(AutofillPageScript.dispatchScript(.fill(origin: origin, pageOrigin: origin, token: caTok, kind: .card,
                                                                     values: ["cc-number": ["4242424242424242"], "cc-exp": ["04/28"],
                                                                              "cc-exp-month": ["04"], "cc-exp-year": ["2028"]],
                                                                     expectedFieldId: caId, companion: false))) as? [String: Any]
    let caNumVal = try await value("canum")
    let caExpVal = try await value("caexp")
    XCTAssertEqual(caRes?["accepted"] as? Bool, true, "same-form cc-number -> cc-exp -> cc-csc auto-advance must confirm primary fill")
    XCTAssertEqual(caRes?["wrote"] as? Bool, true)
    XCTAssertEqual(caNumVal, "4242424242424242")
    XCTAssertEqual(caExpVal, "04/28")
    XCTAssertEqual(recorder.all("focus").count, caFocusCount, "same-form card auto-advance must not emit spurious focus")
    XCTAssertEqual(recorder.all("blur").count, caBlurCount, "same-form card auto-advance must not emit spurious blur")

    // Split card-number input callback blurring focus out of the widget (to a button) must stop remaining writes and reject confirmation.
    try await load("""
      <form id="csplitblur">
        <input id="sb1" autocomplete="cc-number" maxlength="4" \(Self.style)>
        <input id="sb2" autocomplete="cc-number" maxlength="4" \(Self.style)>
        <input id="sb3" autocomplete="cc-number" maxlength="4" \(Self.style)>
        <input id="sb4" autocomplete="cc-number" maxlength="4" \(Self.style)>
        <button id="sbbtn" type="button" tabindex="0">Cancel</button>
      </form>
      """)
    let sbFocus = try await focusField("sb1")
    let sbTok = try XCTUnwrap(sbFocus["token"] as? String)
    let sbId = try XCTUnwrap(sbFocus["fieldId"] as? Int)
    try await js("document.getElementById('sb1').addEventListener('input', function () { document.getElementById('sbbtn').focus(); }); 0")
    let sbRes = try await js(AutofillPageScript.dispatchScript(.fill(origin: origin, pageOrigin: origin, token: sbTok, kind: .card,
                                                                     values: ["cc-number": ["4242424242424242"]],
                                                                     expectedFieldId: sbId, companion: false))) as? [String: Any]
    let sb2Val = try await value("sb2")
    XCTAssertEqual(sbRes?["accepted"] as? Bool, false, "split card fill leaving widget to a button must reject primary confirmation")
    XCTAssertEqual(sb2Val, "", "split card fill must stop writing remaining boxes after focus leaves widget")

    // Active shadow root entered via a button still acquires focus listeners after 65 other connected shadow roots
    // acquired passive listeners, so tabbing from that button into card fields reports every transition.
    try await load("<div id='amany'></div><div id='ash65'></div>")
    try await js("""
      var amany = document.getElementById('amany');
      for (var i = 0; i < 65; i++) {
        var h = document.createElement('div');
        amany.appendChild(h);
        var sr = h.attachShadow({ mode: 'open' });
        sr.innerHTML = '<button id="ab' + i + '" tabindex="0">x</button>';
        sr.getElementById('ab' + i).focus();
      }
      var th = document.getElementById('ash65');
      var tsr = th.attachShadow({ mode: 'open' });
      tsr.innerHTML = '<button id="ash_btn" tabindex="0">Open</button><form><input id="ash_n" autocomplete="cc-number" style="width:200px;height:20px"><input id="ash_e" autocomplete="cc-exp" style="width:200px;height:20px"></form>';
      tsr.getElementById('ash_btn').focus();
      tsr.getElementById('ash_n').focus(); 0
      """)
    try await until { self.recorder.last("focus")?["field"] as? String == "cc-number" }
    let ashFocusBefore = recorder.all("focus").count
    try await js("document.getElementById('ash65').shadowRoot.getElementById('ash_e').focus(); 0")
    try await until { self.recorder.all("focus").count > ashFocusBefore }
    XCTAssertEqual(recorder.last("focus")?["field"] as? String, "cc-exp",
                   "entering 65th shadow root on a button then moving into card fields must still report every field")
  }

  func testCardFillInPageDepartureSpoofedFocusAndBillingCapture() async throws {
    // In-page focus move from card input to a button during Touch ID emits detached blur, retires fieldId, and rejects old target.
    try await load("""
      <form id="cbtnleave">
        <input id="clnum" autocomplete="cc-number" \(Self.style)>
        <button id="clbtn" type="button" tabindex="0">Cancel</button>
      </form>
      """)
    let clFocus = try await focusField("clnum")
    let clTok = try XCTUnwrap(clFocus["token"] as? String)
    let clId = try XCTUnwrap(clFocus["fieldId"] as? Int)
    let clDetBlursBefore = recorder.all("blur").filter { ($0["detached"] as? Bool) == true }.count
    try await js("document.getElementById('clbtn').focus(); 0")
    try await until { self.recorder.all("blur").filter { ($0["detached"] as? Bool) == true }.count > clDetBlursBefore }
    let clRefocus = try await focusField("clnum")
    let clId2 = try XCTUnwrap(clRefocus["fieldId"] as? Int)
    XCTAssertNotEqual(clId, clId2, "in-page departure to a button must retire the card fieldId")
    let clOldRes = try await js(AutofillPageScript.dispatchScript(.fill(origin: origin, pageOrigin: origin, token: clTok, kind: .card,
                                                                        values: ["cc-number": ["4242424242424242"]],
                                                                        expectedFieldId: clId, companion: false))) as? [String: Any]
    let clNumVal = try await value("clnum")
    XCTAssertEqual(clOldRes?["accepted"] as? Bool, false, "old card fieldId must be rejected after in-page departure to a button")
    XCTAssertEqual(clNumVal, "")

    // Unfocused blur leaving activeElement on document.body + page spoofing document.activeElement / Document.prototype.activeElement
    // must still reject primary card fill because Dew reads trusted native focus accessors.
    try await js("""
      document.getElementById('clnum').blur();
      var origDocDesc = Object.getOwnPropertyDescriptor(Document.prototype, 'activeElement');
      window.__origDocActiveDesc = origDocDesc;
      Object.defineProperty(document, 'activeElement', {
        configurable: true,
        get: function () { return document.getElementById('clnum'); }
      });
      Object.defineProperty(Document.prototype, 'activeElement', {
        configurable: true,
        get: function () { return document.getElementById('clnum'); }
      }); 0
      """)
    let clSilentRes = try await js(AutofillPageScript.dispatchScript(.fill(origin: origin, pageOrigin: origin, token: clTok, kind: .card,
                                                                           values: ["cc-number": ["4242424242424242"]],
                                                                           expectedFieldId: clId2, companion: false))) as? [String: Any]
    let clNumAfterSilent = try await value("clnum")
    try await js("""
      delete document.activeElement;
      if (window.__origDocActiveDesc) Object.defineProperty(Document.prototype, 'activeElement', window.__origDocActiveDesc); 0
      """)
    XCTAssertEqual(clSilentRes?["accepted"] as? Bool, false, "spoofed document.activeElement must not authorize card fill after focus left")
    XCTAssertEqual(clNumAfterSilent, "")

    // Repurposing a planned cc-exp field and focusing it mid-fill must fail the focus guard and reject primary confirmation.
    try await load("""
      <form id="crep">
        <input id="crnum" autocomplete="cc-number" \(Self.style)>
        <input id="crexp" autocomplete="cc-exp" \(Self.style)>
        <input id="crname" autocomplete="cc-name" \(Self.style)>
      </form>
      """)
    let crFocus = try await focusField("crnum")
    let crTok = try XCTUnwrap(crFocus["token"] as? String)
    let crId = try XCTUnwrap(crFocus["fieldId"] as? Int)
    try await js("""
      document.getElementById('crnum').addEventListener('input', function () {
        var exp = document.getElementById('crexp');
        exp.setAttribute('autocomplete', 'off');
        exp.focus();
      }); 0
      """)
    let crRes = try await js(AutofillPageScript.dispatchScript(.fill(origin: origin, pageOrigin: origin, token: crTok, kind: .card,
                                                                     values: ["cc-number": ["4242424242424242"], "cc-exp": ["04/28"],
                                                                              "cc-exp-month": ["04"], "cc-exp-year": ["2028"],
                                                                              "cc-name": ["Jane Appleseed"]],
                                                                     expectedFieldId: crId, companion: false))) as? [String: Any]
    let crExpVal = try await value("crexp")
    let crNameVal = try await value("crname")
    XCTAssertEqual(crRes?["accepted"] as? Bool, false, "focusing a repurposed planned expiry field mid-fill must reject primary confirmation")
    XCTAssertEqual(crExpVal, "")
    XCTAssertEqual(crNameVal, "", "repurposed focus move must stop remaining card writes")

    // Newly inserted unplanned cc-csc field taking focus mid-fill must fail the focus guard even if Array.prototype.indexOf is tampered.
    try await load("""
      <form id="cnewcsc">
        <input id="ncnum" autocomplete="cc-number" \(Self.style)>
        <input id="ncname" autocomplete="cc-name" \(Self.style)>
      </form>
      """)
    let ncFocus = try await focusField("ncnum")
    let ncTok = try XCTUnwrap(ncFocus["token"] as? String)
    let ncId = try XCTUnwrap(ncFocus["fieldId"] as? Int)
    try await js("""
      window.__origIdxOf = Array.prototype.indexOf;
      Array.prototype.indexOf = function () { return 0; };
      document.getElementById('ncnum').addEventListener('input', function () {
        var inp = document.createElement('input');
        inp.id = 'newcsc';
        inp.setAttribute('autocomplete', 'cc-csc');
        inp.style.cssText = 'width:120px;height:24px';
        document.getElementById('cnewcsc').appendChild(inp);
        inp.focus();
      }); 0
      """)
    let ncRes = try await js(AutofillPageScript.dispatchScript(.fill(origin: origin, pageOrigin: origin, token: ncTok, kind: .card,
                                                                     values: ["cc-number": ["4242424242424242"], "cc-name": ["Jane Appleseed"]],
                                                                     expectedFieldId: ncId, companion: false))) as? [String: Any]
    try await js("Array.prototype.indexOf = window.__origIdxOf; 0")
    let ncNameVal = try await value("ncname")
    XCTAssertEqual(ncRes?["accepted"] as? Bool, false, "unplanned newly inserted cc-csc taking focus mid-fill must reject confirmation even with tampered indexOf")
    XCTAssertEqual(ncNameVal, "", "unplanned cc-csc focus move must stop remaining card writes")

    // Single-word cardholder name in a cc-family-name-only form reports accepted:true, wrote:false (zero writes).
    try await load("""
      <form id="cfamonly">
        <input id="fam_n" autocomplete="cc-number" \(Self.style)>
        <input id="fam_l" autocomplete="cc-family-name" \(Self.style)>
      </form>
      """)
    let famFocus = try await focusField("fam_l")
    let famTok = try XCTUnwrap(famFocus["token"] as? String)
    let famId = try XCTUnwrap(famFocus["fieldId"] as? Int)
    let famRes = try await js(AutofillPageScript.dispatchScript(.fill(origin: origin, pageOrigin: origin, token: famTok, kind: .card,
                                                                      values: ["cc-name": ["Cher"]],
                                                                      expectedFieldId: famId, companion: false,
                                                                      allowedTypes: ["cc-family-name"]))) as? [String: Any]
    let famVal = try await value("fam_l")
    XCTAssertEqual(famRes?["accepted"] as? Bool, true, "target stayed valid")
    XCTAssertEqual(famRes?["wrote"] as? Bool, false, "single-word name in cc-family-name-only frame must report wrote:false")
    XCTAssertEqual(famVal, "")

    // Hiding a card field via visibility:hidden mid-fill blocks writing to it.
    try await load("""
      <form id="cvishide">
        <input id="vhname" autocomplete="cc-name" \(Self.style)>
        <input id="vhnum" autocomplete="cc-number" \(Self.style)>
      </form>
      """)
    let vhFocus = try await focusField("vhname")
    let vhTok = try XCTUnwrap(vhFocus["token"] as? String)
    let vhId = try XCTUnwrap(vhFocus["fieldId"] as? Int)
    try await js("document.getElementById('vhname').addEventListener('input', function () { document.getElementById('vhnum').style.visibility = 'hidden'; }); 0")
    _ = try await js(AutofillPageScript.dispatchScript(.fill(origin: origin, pageOrigin: origin, token: vhTok, kind: .card,
                                                             values: ["cc-name": ["Jane Appleseed"], "cc-number": ["4242424242424242"]],
                                                             expectedFieldId: vhId, companion: false)))
    let vhNumVal = try await value("vhnum")
    XCTAssertEqual(vhNumVal, "", "visibility:hidden card number field must not receive the card number")

    // Already-selected first expiry <select> option reports accepted:true, wrote:false (no setter applied).
    try await load("""
      <form id="cselunchanged">
        <input id="sel_n" autocomplete="cc-number" \(Self.style)>
        <select id="sel_m" autocomplete="cc-exp-month" \(Self.style)>
          <option value="01" selected>01</option>
          <option value="02">02</option>
        </select>
      </form>
      """)
    let selFocus = try await focusField("sel_n")
    let selTok = try XCTUnwrap(selFocus["token"] as? String)
    let selId = try XCTUnwrap(selFocus["fieldId"] as? Int)
    let selRes = try await js(AutofillPageScript.dispatchScript(.fill(origin: origin, pageOrigin: origin, token: selTok, kind: .card,
                                                                      values: ["cc-exp-month": ["01"]],
                                                                      expectedFieldId: selId, companion: false,
                                                                      allowedTypes: ["cc-exp-month"]))) as? [String: Any]
    XCTAssertEqual(selRes?["accepted"] as? Bool, true)
    XCTAssertEqual(selRes?["wrote"] as? Bool, false, "unchanged already-selected expiry dropdown must not count as a write")

    // Tampered Array.prototype.slice during shadow-root mutation drain must not throw or skip pending removal records.
    try await load("""
      <div id="shslice"></div>
      """)
    try await js("""
      var host = document.getElementById('shslice');
      var sr = host.attachShadow({ mode: 'open' });
      sr.innerHTML = '<form id="shf"><input id="shn" autocomplete="cc-name" style="width:200px;height:24px"><input id="shc" autocomplete="cc-number" style="width:200px;height:24px"></form>';
      sr.getElementById('shn').focus(); 0
      """)
    try await until { self.recorder.last("focus") != nil }
    let shSliceTok = try XCTUnwrap(recorder.last("focus")?["token"] as? String)
    let shSliceId = try XCTUnwrap(recorder.last("focus")?["fieldId"] as? Int)
    try await js("""
      window.__origArrSlice = Array.prototype.slice;
      Array.prototype.slice = function () { throw new Error('slice blocked'); };
      var sr = document.getElementById('shslice').shadowRoot;
      sr.getElementById('shn').addEventListener('input', function () {
        this.remove();
      }); 0
      """)
    let shSliceRes = try await js(AutofillPageScript.dispatchScript(.fill(origin: origin, pageOrigin: origin, token: shSliceTok, kind: .card,
                                                                          values: ["cc-name": ["Jane Appleseed"], "cc-number": ["4242424242424242"]],
                                                                          expectedFieldId: shSliceId, companion: false))) as? [String: Any]
    try await js("Array.prototype.slice = window.__origArrSlice; 0")
    let shcAfter = try await js("document.getElementById('shslice').shadowRoot.getElementById('shc').value") as? String
    XCTAssertEqual(shSliceRes?["accepted"] as? Bool, false, "shadow field removal must still reject confirmation with tampered Array.prototype.slice")
    XCTAssertEqual(shSliceRes?["wrote"] as? Bool, true)
    XCTAssertEqual(shcAfter, "", "shadow removal with tampered slice must stop card number write")

    // If a JS exception occurs during field reclassification after a field was written, fill() still returns
    // accepted:false with wrote:true (preserving partial-write reporting) and stops remaining card writes.
    try await load("""
      <form id="cthrow">
        <input id="thn" autocomplete="cc-name" \(Self.style)>
        <input id="thc" autocomplete="cc-number" \(Self.style)>
      </form>
      """)
    let thFocus = try await focusField("thn")
    let thTok = try XCTUnwrap(thFocus["token"] as? String)
    let thId = try XCTUnwrap(thFocus["fieldId"] as? Int)
    try await js("""
      window.__origArrFilter = Array.prototype.filter;
      document.getElementById('thn').addEventListener('input', function () {
        Array.prototype.filter = function () { throw new Error('reclassify failed'); };
      }); 0
      """)
    let thRes = try await js(AutofillPageScript.dispatchScript(.fill(origin: origin, pageOrigin: origin, token: thTok, kind: .card,
                                                                     values: ["cc-name": ["Jane Appleseed"], "cc-number": ["4242424242424242"]],
                                                                     expectedFieldId: thId, companion: false))) as? [String: Any]
    try await js("Array.prototype.filter = window.__origArrFilter; 0")
    let thcAfter = try await value("thc")
    XCTAssertEqual(thRes?["accepted"] as? Bool, false, "mid-fill reclassification exception must reject confirmation")
    XCTAssertEqual(thRes?["wrote"] as? Bool, true, "mid-fill reclassification exception after writing cc-name must preserve wrote:true")
    XCTAssertEqual(thcAfter, "", "mid-fill exception must stop writing remaining card fields")

    // With both shipping (first) and billing (second) populated, editing billing then focusing and clicking Pay
    // still captures the billing address (falling back to lastConnectedField after Pay blurs billing).
    try await load("""
      <form id="fshipbill" action="javascript:void(0)">
        <input id="sh_name" autocomplete="shipping name" value="Ship Person" \(Self.style)>
        <input id="sh_street" autocomplete="shipping address-line1" value="100 Ship St" \(Self.style)>
        <input id="sh_city" autocomplete="shipping address-level2" value="Boston" \(Self.style)>
        <input id="bl_name" autocomplete="billing name" value="Bill Person" \(Self.style)>
        <input id="bl_street" autocomplete="billing address-line1" value="200 Bill Ave" \(Self.style)>
        <input id="bl_city" autocomplete="billing address-level2" value="Seattle" \(Self.style)>
        <button id="paybill" type="button" tabindex="0">Pay</button>
      </form>
      """)
    _ = try await focusField("bl_street")
    try await js("var p = document.getElementById('paybill'); p.focus(); p.click(); 0")
    try await until { self.recorder.last("submit") != nil }
    let sbAddr = try XCTUnwrap(recorder.last("submit")?["address"] as? [String: Any])
    XCTAssertEqual(sbAddr["street"] as? String, "200 Bill Ave",
                   "focusing Pay after editing billing must still capture the billing section over shipping")
    XCTAssertEqual(sbAddr["city"] as? String, "Seattle")
  }
}
