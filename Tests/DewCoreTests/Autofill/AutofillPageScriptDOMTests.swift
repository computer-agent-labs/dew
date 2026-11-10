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
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
      guard let envelope = message.body as? [String: Any], envelope["name"] as? String == AutofillPageScript.messageName,
            let body = envelope["body"] as? String,
            let object = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any] else { return }
      messages.append(object)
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

  private func load(_ body: String) async throws {
    let configuration = WKWebViewConfiguration()
    recorder = Recorder()
    configuration.userContentController.add(recorder, name: "dew")
    let shim = "window.dew = { postMessage: function (n, b) { window.webkit.messageHandlers.dew.postMessage({ name: n, body: b }); } };"
    configuration.userContentController.addUserScript(WKUserScript(source: shim, injectionTime: .atDocumentStart, forMainFrameOnly: false))
    configuration.userContentController.addUserScript(WKUserScript(source: AutofillPageScript.source, injectionTime: .atDocumentStart, forMainFrameOnly: false))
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

  private func dispatch(_ payload: AutofillPageScript.DispatchPayload) async throws {
    try await js(AutofillPageScript.dispatchScript(payload) + " 0")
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

}
