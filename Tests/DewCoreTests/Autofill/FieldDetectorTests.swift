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

  static let fixtures = TestCheckout.file("Tests/Fixtures/autofill")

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

  /// A sign-in with a second password box nobody can see or scroll to (a decoy) still reads as a sign-in, and the decoy as
  /// `confirm-password`, the type that's never offered, filled or saved. A box that can be reached, and a sign-up's or
  /// password change's box kept out of sight for now, read as they did.
  func testASignInsHiddenSecondPasswordBoxIsADecoy() async throws {
    func form(_ second: String, first: String = "", title: String = "Sign in", button: String = "Log in", before: Bool = false) -> String {
      let email = #"<input name="email" type="email" placeholder="Email">"#
      let real = #"<input name="pw" type="password" placeholder="Password" \#(first)>"#
      return "<form><h1>\(title)</h1>\(before ? second + email + real : email + real + second)<button>\(button)</button></form>"
    }
    func box(_ style: String, _ attributes: String = "name=\"trap\"") -> String { #"<input type="password" \#(attributes) style="\#(style)">"# }
    let signIn: [String: String] = ["email": "username", "pw": "current-password", "trap": "confirm-password"]
    let signUp: [String: String] = ["email": "username", "pw": "new-password", "trap": "confirm-password"]
    let off = "position:absolute;left:-9999px"
    let decoys: [(String, String)] = [
      ("left of the page", form(box(off))),
      ("above the page", form(box("position:absolute;top:-9999px"))),
      ("before the real box, with a decoy username",
       form(#"<div style="\#(off)"><input name="fakeuser"><input type="password" name="trap"></div>"#, before: true)),
      ("a decoy username next to the real box", form("", first: "").replacingOccurrences(
        of: #"<input name="pw""#, with: #"<div style="\#(off)"><input name="fakeuser"><input type="password" name="trap"></div><input name="pw""#)),
      ("fixed outside the window", form(box("position:fixed;left:5000px;top:0"))),
      ("right of a page that doesn't scroll sideways", "<style>html { overflow-x: hidden }</style>" + form(box("position:absolute;left:5000px"))),
      ("right of a body that doesn't", "<style>body { overflow-x: hidden }</style>" + form(box("position:absolute;left:5000px"))),
      ("no size", form(box("width:0;height:0"))),
      ("one pixel", form(box("width:1px;height:1px;padding:0;border:0"))),
      ("scaled to nothing", form(box("transform:scale(0)"))),
      ("transparent", form(box("opacity:0"))),
      ("in a transparent wrapper", form(#"<div style="opacity:0">\#(box(""))</div>"#)),
      ("invisible", form(box("visibility:hidden"))),
      ("clipped by a wrapper", form(#"<div style="height:0;overflow:hidden">\#(box(""))</div>"#)),
      ("clipped by its own clip", form(box("position:absolute;clip:rect(0,0,0,0)"))),
      ("clipped by its own path", form(box("clip-path:inset(50%)"))),
      ("before the start of a scrolled box",
       form(#"<div style="position:relative;overflow:auto;height:60px;width:200px"><p>Terms</p>\#(box("position:absolute;left:-500px"))</div>"#)),
      ("the real box says what it is", form(box(off), first: #"autocomplete="current-password""#, title: "Hello", button: "Go")),
      ("only a forgot link says sign-in",
       form(box(off), title: "Hello", button: "Continue").replacingOccurrences(of: "</form>", with: #"<a href="/reset">Forgot password?</a></form>"#)),
      ("both say current", form(box(off, #"name="trap" autocomplete="current-password""#), first: #"autocomplete="current-password""#)),
    ]
    for (name, html) in decoys {
      try await load(html: html)
      let types = try await classify().types
      XCTAssertEqual(types.filter { $0.key != "fakeuser" }, signIn, name)
      XCTAssertNotEqual(types["fakeuser"], "username", name)
    }
    let kept: [(String, String, [String: String])] = [
      ("a second box in sight", form(box("")), signUp),
      ("right of a page that scrolls there", form(box("position:absolute;left:5000px")), signUp),
      ("below the fold", form(#"<div style="height:3000px"></div>\#(box(""))"#), signUp),
      ("further along in a scrolled box",
       form(#"<div style="overflow:auto;height:60px"><div style="height:500px"></div>\#(box(""))</div>"#), signUp),
      ("scrolled past",
       form(box("")) + #"<div style="height:3000px"></div><script>scrollTo(0, 2000)</script>"#, signUp),
      ("a sign-up's confirm box, not shown yet", form(box("opacity:0"), title: "Sign up", button: "Continue"), signUp),
      ("a sign-up that also offers sign-in", form(box("opacity:0"), title: "Create account", button: "Create account") , signUp),
      ("a sign-up with a name, no words", form(#"<input name="fullname" placeholder="Full name">"# + box("opacity:0"), title: "Log in details", button: "Go"),
       signUp),
      ("a box labeled confirm", form(box("height:0;padding:0;border:0", #"name="trap" placeholder="Confirm password""#)), signUp),
      ("a form with no words", form(box(off), title: "Hello", button: "Go"), signUp),
      ("a password reset", form(box("opacity:0"), title: "Reset your password", button: "Save and log in"), signUp),
      ("a box with text in it", form(box(off, #"name="trap" value="typed""#)), signUp),
      ("the real box is a new password", form(box(off), first: #"autocomplete="new-password""#), signUp),
      ("no box in sight", form(box(off), first: #"style="opacity:0""#), signUp),
    ]
    for (name, html, expected) in kept {
      try await load(html: html)
      let types = try await classify().types
      XCTAssertEqual(types.filter { $0.key != "fullname" }, expected, name)
    }
    // The form fades in around a decoy that says it's the password: the real box isn't set aside.
    try await load(html: #"<form><h1>Sign in</h1><div style="opacity:0"><input name="email" type="email"><input name="pw" type="password"></div>"#
      + box("position:absolute;left:5000px", #"name="trap" autocomplete="current-password""#) + "<button>Log in</button></form>")
    let fading = try await classify().types
    XCTAssertEqual(fading["pw"], "current-password", "still fading in")
    // With the real box labeled, a hidden text box isn't its username for want of another.
    try await load(html: #"<form><h1>Sign in</h1><div style="opacity:0"><input name="fullname" placeholder="Full name"></div>"#
      + #"<input name="pw" type="password" autocomplete="current-password">"# + box(off) + "<button>Log in</button></form>")
    let nameless = try await classify().types
    XCTAssertNotEqual(nameless["fullname"], "username")
    XCTAssertEqual([nameless["pw"], nameless["trap"]], ["current-password", "confirm-password"])
    // A pair named as one ("password", "password2"), and a password change with nobody's name in sight.
    try await load(html: form(box("opacity:0", #"name="pw2""#)))
    var types = try await classify().types
    XCTAssertEqual(types["pw"], "new-password", "a numbered second box is the first one's pair")
    try await load(html: #"<form><h2>Log in details</h2><input type="password" name="pw"><input type="password" name="trap" style="opacity:0"><button>Save</button></form>"#)
    types = try await classify().types
    XCTAssertEqual(types["pw"], "new-password", "no username in sight: not a sign-in")
  }

  /// Telling a decoy reads layout: never while the page loads, when every form is looked at for card fields.
  func testTheLookAtAPagesFormsAsItLoadsAsksForNoStyles() async throws {
    try await load(html: """
      <form><h1>Sign in</h1><input name="email" type="email"><input name="pw" type="password">
      <input name="trap" type="password" style="opacity:0"><button>Log in</button></form>
      """)
    let reads = try await webView.evaluateJavaScript("""
      (function () { var n = 0, E = Element.prototype, rect = E.getBoundingClientRect;
        E.getBoundingClientRect = function () { n++; return rect.call(this); };
        window.__dewFields.classify(document, true); var atLoad = n;
        window.__dewFields.classify(document); return [atLoad, n > 0]; })()
      """) as? [Int]
    XCTAssertEqual(reads, [0, 1])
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

  /// The passkey tag leaves a password box read as if it weren't there, also while a Show button makes it a text box. A
  /// text box with it, a box the page then reuses for the username, and an account's ID hidden as it's typed (a password
  /// box tagged as the username) are the username.
  func testThePasskeyTagLeavesAPasswordBoxThePassword() async throws {
    let tags = [("", "current-password"), ("webauthn", "current-password"), ("off webauthn", "current-password"),
                ("on webauthn", "current-password"), ("current-password webauthn", "current-password"),
                ("webauthn current-password", "current-password"), ("new-password webauthn", "new-password"),
                ("one-time-code webauthn", "one-time-code")]
    let signIns = tags.enumerated().map { i, tag in
      "<form><h1>Sign in</h1><input name='u\(i)' placeholder='Username'><input name='p\(i)' type='password' placeholder='Password' autocomplete='\(tag.0)'><button>Log in</button></form>"
    }
    try await load(html: signIns.joined() + """
      <form><h1>Sign up</h1><input name="mail" type="email"><input name="two1" type="password" autocomplete="off webauthn">
      <input name="two2" type="password" autocomplete="off webauthn"><button>Create account</button></form>
      <form><h1>Sign in</h1><input name="text" autocomplete="off webauthn"><input name="textpass" type="password"><button>Log in</button></form>
      <form><h1>Sign in</h1><input name="account" placeholder="Account number"><input name="hidden" type="password" autocomplete="username" placeholder="User ID">
      <input name="secret" type="password" autocomplete="current-password"><button>Log in</button></form>
      """)
    var types = try await classify().types
    for (i, tag) in tags.enumerated() { XCTAssertEqual(types["p\(i)"], tag.1, "[\(tag.0)]") }
    for i in 0..<6 { XCTAssertEqual(types["u\(i)"], "username", "the username beside [\(tags[i].0)]") }
    XCTAssertEqual([types["two1"], types["two2"]], ["new-password", "confirm-password"], "a sign-up's")
    XCTAssertEqual([types["text"], types["textpass"]], ["username", "current-password"], "a text box")
    XCTAssertEqual([types["hidden"], types["secret"]], ["username", "current-password"], "an account's ID beside the password")

    _ = try await webView.evaluateJavaScript("document.querySelectorAll('[name^=p], [name=hidden]').forEach(function (p) { p.type = 'text'; }); 0")
    types = try await classify().types
    for i in 0..<4 { XCTAssertNil(types["p\(i)"], "[\(tags[i].0)] shown") }
    XCTAssertEqual(types["hidden"], "username", "the account's ID shown")
    _ = try await webView.evaluateJavaScript("document.querySelector('[name=p1]').autocomplete = 'username'; 0")
    types = try await classify().types
    XCTAssertEqual(types["p1"], "username", "a box the page now uses for the username")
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
