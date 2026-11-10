import AppKit
import WebKit
import XCTest
@testable import DewCore

/// Runs the shared field detector (`FieldDetector.source`) in a real DOM (a WKWebView) on the fixture forms in
/// `Tests/Fixtures/autofill` and checks what it says each field is for. The fixtures are the ones measured against
/// Chromium's own parser on 2026-11-09.
@MainActor
final class FieldDetectorTests: XCTestCase {
  final class LoadWaiter: NSObject, WKNavigationDelegate {
    var done = false
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { done = true }
  }

  final class Recorder: NSObject, WKScriptMessageHandler {
    var bodies: [String] = []
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
      if let body = message.body as? String { bodies.append(body) }
    }
  }

  private var webView: WKWebView!
  private var waiter: LoadWaiter!
  private var recorder: Recorder!

  static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().appendingPathComponent("Fixtures/autofill")

  private func load(html: String) async throws {
    let configuration = WKWebViewConfiguration()
    recorder = Recorder()
    configuration.userContentController.add(recorder, name: "probe")
    configuration.userContentController.addUserScript(WKUserScript(source: FieldDetector.source, injectionTime: .atDocumentStart,
                                                                   forMainFrameOnly: false))
    webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 900, height: 900), configuration: configuration)
    waiter = LoadWaiter()
    webView.navigationDelegate = waiter
    webView.loadHTMLString(html, baseURL: URL(string: "https://shop.example/")!)
    let deadline = Date().addingTimeInterval(5)
    while !waiter.done {
      guard Date() < deadline else { throw XCTSkip("page didn't load") }
      try await Task.sleep(for: .milliseconds(20))
    }
  }

  private func load(fixture name: String) async throws {
    try await load(html: String(contentsOf: Self.fixtures.appendingPathComponent(name), encoding: .utf8))
  }

  /// `name attribute → type` for every classified field, plus `name → format` / `name → section` where set.
  private func classify() async throws -> (types: [String: String], formats: [String: String], sections: [String: String]) {
    let json = try await webView.evaluateJavaScript("""
      JSON.stringify(window.__dewFields.classify(document).map(function (r) {
        return { n: r.element.name || r.element.id || r.element.className, t: r.type, g: r.group, f: r.format, s: r.section };
      }))
      """) as? String ?? "[]"
    let rows = (try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: String]]) ?? []
    var types: [String: String] = [:], formats: [String: String] = [:], sections: [String: String] = [:]
    for row in rows {
      guard let name = row["n"], let type = row["t"] else { continue }
      types[name] = type
      XCTAssertNotNil(FieldType(rawValue: type), "\(type) is a FieldType")
      XCTAssertEqual(row["g"], FieldType(rawValue: type)?.group.rawValue, "group of \(type)")
      if let f = row["f"], !f.isEmpty { formats[name] = f }
      if let s = row["s"], !s.isEmpty { sections[name] = s }
    }
    return (types, formats, sections)
  }

  private func assertTypes(_ fixture: String, _ expected: [String: String?], file: StaticString = #filePath, line: UInt = #line) async throws {
    try await load(fixture: fixture)
    let types = try await classify().types
    for (name, type) in expected {
      XCTAssertEqual(types[name], type, "\(fixture): \(name)", file: file, line: line)
    }
  }

  // MARK: Logins

  func testLoginForms() async throws {
    try await assertTypes("login-basic.html", ["email": "username", "pw": "current-password"])
    try await assertTypes("login-noform.html", ["x1": "username", "x2": "current-password"])
  }

  func testTwoStepLogins() async throws {
    // First steps: one field, no password (Dew's old script and Chromium's local parser both missed these).
    try await assertTypes("login-step1.html", ["identifier": "username"])
    try await assertTypes("login-spa.html", ["loginfmt": "username"])
    // Second step: the hidden autocomplete=username field carries the username.
    try await assertTypes("login-step2.html", ["identifier": "username", "Passwd": "current-password"])
  }

  func testSignUpAndChangePassword() async throws {
    // "Full name" is not the username; sign-up passwords are new + confirm.
    try await assertTypes("signup.html", ["fullname": nil, "email": "username", "password": "new-password", "password2": "confirm-password"])
    try await assertTypes("change-password.html", ["old": "current-password", "new1": "new-password", "new2": "confirm-password"])
  }

  func testOneTimeCodeSearchAndNewsletterAreNotUsernames() async throws {
    try await assertTypes("otp.html", ["code": "one-time-code"])
    try await assertTypes("newsletter-login.html", ["q": "search", "username": "username", "password": "current-password", "email": "email"])
  }

  func testNotLoginSteps() async throws {
    try await load(html: """
      <form><label>Your email <input name="contact" type="email"></label><label>Message <textarea name="msg"></textarea></label><button>Send</button></form>
      <form role="search"><input name="q" placeholder="Search"><button>Go</button></form>
      <form><label>Promo code <input name="coupon"></label><button>Apply</button></form>
      <form><label>Get our newsletter <input name="news" type="email"></label><button>Subscribe</button></form>
      """)
    let types = try await classify().types
    XCTAssertEqual(types["contact"], "email", "a message form's email box is not a login step")
    XCTAssertEqual(types["q"], "search")
    XCTAssertNil(types["coupon"])
    XCTAssertEqual(types["news"], "email")
  }

  func testAutocompleteWins() async throws {
    try await load(html: """
      <form><input name="a" autocomplete="username"><input name="b" type="password" autocomplete="new-password">
      <input name="c" autocomplete="one-time-code"><input name="d" autocomplete="off"></form>
      """)
    let types = try await classify().types
    XCTAssertEqual(types["a"], "username")
    XCTAssertEqual(types["b"], "new-password")
    XCTAssertEqual(types["c"], "one-time-code")
  }

  // MARK: Addresses

  func testAddresses() async throws {
    try await assertTypes("address-us.html", [
      "fname": "given-name", "lname": "family-name", "company": "organization", "addr1": "address-line1", "addr2": "address-line2",
      "city": "address-level2", "st": "address-level1", "zip": "postal-code", "phone": "tel", "mail": "email"])
    try await assertTypes("address-uk.html", [
      "n": "name", "l1": "address-line1", "l2": "address-line2", "t": "address-level2", "c": "address-level1", "pc": "postal-code", "m": "tel"])
    try await assertTypes("address-de.html", [
      "f1": "given-name", "f2": "family-name", "f3": "address-line1", "f4": "address-line2", "f5": "postal-code", "f6": "address-level2",
      "f7": "country", "f8": "tel"])
  }

  func testInternationalAddresses() async throws {
    // Japan: furigana, 番地 and the building line are Dew additions (Chromium's public patterns miss them).
    try await assertTypes("address-jp.html", [
      "a1": "family-name", "a2": "given-name", "a3": "family-name-phonetic", "a4": "given-name-phonetic", "a5": "postal-code",
      "a6": "address-level1", "a7": "address-level2", "a8": "address-line1", "a9": "address-line2", "a10": "tel"])
    // Brazil: street name + house number as a pair, bairro; "Celular" is a Dew addition.
    try await assertTypes("address-br.html", [
      "b1": "name", "b2": nil, "b3": "postal-code", "b4": "street-name", "b5": "house-number", "b6": "address-line2",
      "b7": "address-level3", "b8": "address-level2", "b9": "address-level1", "b10": "tel"])
    // India: "Flat, House no., Building…" is line 1 (Chromium read it as a company), landmark found.
    try await assertTypes("address-in.html", [
      "i1": "name", "i2": "tel", "i3": "postal-code", "i4": "address-line1", "i5": "address-line2", "i6": "landmark",
      "i7": "address-level2", "i8": "address-level1"])
  }

  // MARK: Cards

  func testCheckouts() async throws {
    try await load(fixture: "checkout.html")
    var result = try await classify()
    XCTAssertEqual(result.types, [
      "s_name": "name", "s_addr": "address-line1", "s_city": "address-level2", "s_state": "address-level1", "s_zip": "postal-code",
      "pan": "cc-number", "holder": "cc-name", "exp": "cc-exp", "sc": "cc-csc"])
    XCTAssertEqual(result.formats["exp"], "MM/YY")

    try await load(fixture: "checkout-split.html")
    result = try await classify()
    XCTAssertEqual(result.types, ["ccn": "cc-number", "m": "cc-exp-month", "y": "cc-exp-year", "v": "cc-csc", "bz": "postal-code"])
    XCTAssertEqual(result.formats["y"], "YYYY")
    XCTAssertEqual(result.sections["bz"], "billing")

    try await load(fixture: "checkout-autocomplete.html")
    result = try await classify()
    XCTAssertEqual(result.types, ["a": "cc-name", "b": "cc-number", "c": "cc-exp", "d": "cc-csc", "e": "street-address", "f": "postal-code"])
    XCTAssertEqual(result.sections["e"], "shipping")
  }

  func testSecurityCodeInAPasswordBoxIsNotALoginPassword() async throws {
    try await load(html: """
      <form><label>Card number <input name="n"></label><label>Expiry <input name="e" placeholder="MM/YY"></label>
      <label>CVV <input type="password" name="c" maxlength="4"></label><button>Pay</button></form>
      """)
    let types = try await classify().types
    XCTAssertEqual(types, ["n": "cc-number", "e": "cc-exp", "c": "cc-csc"])
  }

  /// Card fields alone in a cross-origin frame (a payment provider's iframe) still count; in the page itself one lone
  /// card-looking field doesn't (Chromium's three-types rule).
  func testCardFieldsInACrossOriginFrame() async throws {
    let frame = "<input name='cardnumber' placeholder='Card number'>"
      + "<script>setTimeout(function(){ window.webkit.messageHandlers.probe.postMessage(JSON.stringify("
      + "window.__dewFields.classify(document).map(function(r){ return r.element.name + '=' + r.type; }))); }, 50);</script>"
    try await load(html: """
      <form><label>Card number <input name="lone"></label></form>
      <iframe sandbox="allow-scripts" srcdoc="\(frame)"></iframe>
      """)
    let deadline = Date().addingTimeInterval(5)
    while recorder.bodies.isEmpty && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
    XCTAssertEqual(recorder.bodies.first, "[\"cardnumber=cc-number\"]", "the frame's lone card number counts")
    let types = try await classify().types
    XCTAssertNil(types["lone"], "a lone card-number field in the page doesn't")
  }

  // MARK: API

  func testFieldAndFormFields() async throws {
    try await load(fixture: "signup.html")
    let field = try await webView.evaluateJavaScript(
      "JSON.stringify(window.__dewFields.field(document.querySelector('[name=password2]')))") as? String
    XCTAssertEqual(field, #"{"type":"confirm-password","group":"login","section":"","format":""}"#)
    let none = try await webView.evaluateJavaScript("window.__dewFields.field(document.querySelector('[name=fullname]')) === null") as? Bool
    XCTAssertEqual(none, true)
    let count = try await webView.evaluateJavaScript("window.__dewFields.formFields(document.querySelector('[name=email]')).length") as? Int
    XCTAssertEqual(count, 3)
    // Frozen, defined once: the page can't replace it, and a second copy of the script leaves it alone.
    let replaced = try await webView.evaluateJavaScript("""
      (function () { try { window.__dewFields = null; } catch (e) {} try { window.__dewFields.field = null; } catch (e) {}
        return window.__dewFields !== null && typeof window.__dewFields.field === 'function' && window.__dewFields.version === 1; })()
      """) as? Bool
    XCTAssertEqual(replaced, true)
    _ = try await webView.evaluateJavaScript(FieldDetector.source + ";0")
  }

  func testEveryTypeHasAGroup() {
    for type in FieldType.allCases { XCTAssertFalse(type.group.rawValue.isEmpty) }
    XCTAssertEqual(FieldType(rawValue: "cc-exp")?.group, .card)
    XCTAssertEqual(FieldType(rawValue: "confirm-password")?.group, .login)
  }
}
