import AppKit
import WebKit
import XCTest
@testable import DewCore

/// Runs the login-form content script in a real DOM (a WKWebView with a `window.dew` shim standing in for the CEF
/// bridge) to check the messages it posts and the fills it accepts. No network: pages are HTML strings with an
/// https base URL.
@MainActor
final class PasswordsPageScriptDOMTests: XCTestCase {
  final class Recorder: NSObject, WKScriptMessageHandler {
    var messages: [(body: [String: Any], isMainFrame: Bool)] = []
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
      guard let envelope = message.body as? [String: Any], envelope["name"] as? String == PasswordsPageScript.messageName,
            let body = envelope["body"] as? String,
            let object = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any] else { return }
      messages.append((object, message.frameInfo.isMainFrame))
    }
    func last(_ type: String) -> [String: Any]? { messages.last { $0.body["type"] as? String == type }?.body }
    func all(_ type: String) -> [(body: [String: Any], isMainFrame: Bool)] { messages.filter { $0.body["type"] as? String == type } }
  }

  final class LoadWaiter: NSObject, WKNavigationDelegate {
    var done = false
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { done = true }
  }

  private var webView: WKWebView!
  private var recorder: Recorder!
  private var waiter: LoadWaiter!

  /// The bridge stand-in. It also keeps, for the tests of late fields, each message's type and time (`__posted`) and how
  /// many observers the page built (`__moBuilt`), how often they were called (`__moCalls`) and how many field scans
  /// ran (`__scans`: the detector's query for every field, and the login script's for password boxes).
  private static let shim = """
    window.__posted = []; window.__moBuilt = 0; window.__moCalls = 0; window.__scans = 0;
    (function () {
      var all = Document.prototype.querySelectorAll;
      Document.prototype.querySelectorAll = function (s) {
        if (s === 'input,select,textarea' || s === 'input[type=password]') window.__scans++;
        return all.apply(this, arguments);
      };
      var Native = window.MutationObserver;
      window.MutationObserver = function (cb) {
        window.__moBuilt++;
        return new Native(function (r, o) { window.__moCalls++; return cb(r, o); });
      };
      window.MutationObserver.prototype = Native.prototype;
      // Observers asked for attribute changes in a whole subtree (`__attrSubtree`): patch 0026's K1 must not be one.
      var observe = Native.prototype.observe;
      window.__attrSubtree = 0; window.__observedCheckboxes = 0;
      Native.prototype.observe = function (target, options) {
        if (options && options.subtree && (options.attributes || options.attributeFilter)) window.__attrSubtree++;
        if (target && target.tagName === 'INPUT' && target.type === 'checkbox') window.__observedCheckboxes++;
        return observe.apply(this, arguments);
      };
    })();
    window.dew = { postMessage: function (n, b) {
      try { window.__posted.push([n, JSON.parse(b).type, performance.now()]); } catch (e) {}
      window.webkit.messageHandlers.dew.postMessage({ name: n, body: b });
    } };
    """

  /// Which scripts a frame gets, injected as the CEF engine evaluates them (`PageScriptInjection`: the shared detector
  /// once, then each script), or `passwordsAsOneScript`: `PasswordsPageScript.source`, the detector and the login
  /// script as one string, as an engine that doesn't share preludes runs it.
  enum Scripts { case passwords, autofill, passwordsThenAutofill, autofillThenPasswords, passwordsAsOneScript }

  /// `broken`: these scripts' own sources are replaced by a syntax error (`PageScriptInjection`). Each evaluation also
  /// notes its name in `window.__evaluated` first. `native`: the page runs patch 0026's native path, its engine
  /// played by `PageScriptInjection.nativeFormSignalStandIn`.
  private func load(_ body: String, scripts: Scripts = .passwords, broken: Set<String> = [], native: Bool = false,
                    doctype: Bool = true) async throws {
    let configuration = WKWebViewConfiguration()
    recorder = Recorder()
    configuration.userContentController.add(recorder, name: "dew")
    configuration.userContentController.addUserScript(WKUserScript(source: Self.shim, injectionTime: .atDocumentStart, forMainFrameOnly: false))
    if native {
      configuration.userContentController.addUserScript(WKUserScript(source: PageScriptInjection.nativeFormSignalStandIn,
                                                                     injectionTime: .atDocumentStart, forMainFrameOnly: false))
    }
    let passwords = PasswordsPageScript.userScript, autofill = AutofillPageScript.userScript
    let userScripts: [UserScript] = switch scripts {
    case .passwords, .passwordsAsOneScript: [passwords]
    case .autofill: [autofill]
    case .passwordsThenAutofill: [passwords, autofill]
    case .autofillThenPasswords: [autofill, passwords]
    }
    let sources: [String] = scripts == .passwordsAsOneScript
      ? ["(window.__evaluated = window.__evaluated || []).push('one script');\n" + PasswordsPageScript.source]
      : PageScriptInjection.evaluations(userScripts, broken: broken).map {
        "(window.__evaluated = window.__evaluated || []).push('\($0.name)');\n" + $0.source
      }
    for source in sources {
      configuration.userContentController.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: false))
    }
    webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600), configuration: configuration)
    waiter = LoadWaiter()
    webView.navigationDelegate = waiter
    webView.loadHTMLString("\(doctype ? "<!doctype html>" : "")<html><body>\(body)</body></html>", baseURL: URL(string: "https://login.example.com/")!)
    try await until { self.waiter.done }
    try await Task.sleep(for: .milliseconds(100))
  }

  private func until(timeout: TimeInterval = 5, _ condition: () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
      guard Date() < deadline else {
        struct Timeout: Error, CustomStringConvertible { var description: String }
        throw Timeout(description: "timed out; messages: \((recorder?.messages ?? []).map { "\($0.body["type"] ?? "?")\($0.isMainFrame ? "" : "(sub)")" })")
      }
      try await Task.sleep(for: .milliseconds(20))
    }
  }

  @discardableResult
  private func js(_ script: String) async throws -> Any? {
    try await webView.evaluateJavaScript(script)
  }

  private func dispatch(_ payload: PasswordsPageScript.DispatchPayload) async throws {
    try await js(PasswordsPageScript.dispatchScript(payload) + " 0")
    try await Task.sleep(for: .milliseconds(50))
  }

  private static let loginForm = """
    <form id="f" action="javascript:void(0)" style="margin-top:40px">
      <input id="u" name="username" type="text" style="width:200px;height:20px">
      <input id="p" type="password" style="width:200px;height:20px">
      <button id="go" type="submit">Sign in</button>
    </form>
    """

  func testFieldsFocusTypingAndSubmit() async throws {
    try await load(Self.loginForm)
    try await until { self.recorder.last("fields") != nil }
    XCTAssertEqual(recorder.last("fields")?["hasPassword"] as? Bool, true)

    try await js("document.getElementById('p').focus(); 0")
    try await until { self.recorder.last("focus") != nil }
    let focus = try XCTUnwrap(recorder.last("focus"))
    XCTAssertEqual(focus["field"] as? String, "password")
    XCTAssertEqual(focus["empty"] as? Bool, true)
    let rect = try XCTUnwrap(focus["rect"] as? [String: Any])
    XCTAssertEqual((rect["y"] as? NSNumber)?.doubleValue ?? 0, 40, accuracy: 30)
    let token = try XCTUnwrap(focus["token"] as? String)
    XCTAssertNotNil(PasswordsPageMessage.decode(String(data: try JSONSerialization.data(withJSONObject: focus), encoding: .utf8)!))

    try await js("var p = document.getElementById('p'); p.value = 'x'; p.dispatchEvent(new Event('input', {bubbles: true})); 0")
    try await until { self.recorder.last("hide") != nil }

    try await js("""
      document.getElementById('u').value = 'octo';
      document.getElementById('p').value = 'hunter2';
      document.getElementById('f').requestSubmit(); 0
      """)
    try await until { self.recorder.last("submit") != nil }
    let submit = try XCTUnwrap(recorder.last("submit"))
    XCTAssertEqual(submit["username"] as? String, "octo")
    XCTAssertEqual(submit["password"] as? String, "hunter2")
    XCTAssertEqual(submit["token"] as? String, token)
    try await js("window.dispatchEvent(new Event('pagehide')); 0")
    try await Task.sleep(for: .milliseconds(50))
    XCTAssertEqual(recorder.all("submit").count, 1, "the same login is reported once")
  }

  func testDispatchFillsOnlyWithTheRightTokenAndOrigin() async throws {
    try await load(Self.loginForm)
    try await js("document.getElementById('u').focus(); 0")
    try await until { self.recorder.last("focus") != nil }
    let token = try XCTUnwrap(recorder.last("focus")?["token"] as? String)

    try await js("window.__inputs = 0; document.getElementById('p').addEventListener('input', function () { window.__inputs++; }); 0")
    try await dispatch(.fill(origin: "https://login.example.com", pageOrigin: "https://login.example.com", token: "wrongtoken123", username: "a", password: "b"))
    try await dispatch(.fill(origin: "https://evil.example", pageOrigin: "https://login.example.com", token: token, username: "a", password: "b"))
    try await dispatch(.fill(origin: "https://login.example.com", pageOrigin: "https://other.example", token: token, username: "a", password: "b"))
    do { let v = try await js("document.getElementById('p').value") as? String; XCTAssertEqual(v, "") }

    try await dispatch(.fill(origin: "https://login.example.com", pageOrigin: "https://login.example.com", token: token, username: "octo", password: "hunter2"))
    do { let v = try await js("document.getElementById('u').value") as? String; XCTAssertEqual(v, "octo") }
    do { let v = try await js("document.getElementById('p').value") as? String; XCTAssertEqual(v, "hunter2") }
    do { let v = try await js("window.__inputs") as? Int; XCTAssertEqual(v, 1, "frameworks see an input event") }

    // The page can't replace the dispatcher.
    try await js("try { window.__dewPasswords = { dispatch: function () { window.__stolen = true; } }; } catch (e) {} 0")
    try await dispatch(.fill(origin: "https://login.example.com", pageOrigin: "https://login.example.com", token: token, username: "x", password: "y"))
    do { let v = try await js("window.__stolen === true ? 1 : null") as? Int; XCTAssertNil(v) }
    do { let v = try await js("document.getElementById('p').value") as? String; XCTAssertEqual(v, "y") }
  }

  /// Dew Agent's sign-in (`agentFill`, the top frame's own form): only a form that does nothing but sign in is filled, and
  /// Dew presses only a button that signs in; a sign-up, an email change or a delete is never filled or sent (each
  /// reproduced on these forms).
  func testDewAgentFillsAndSendsOnlyASignIn() async throws {
    struct Row { var name: String; var form: String; var focus: String?; var filled: Bool; var sent: Bool; var button: String? }
    let rows = [
      Row(name: "a sign-in", form: """
        <form id="f" action="javascript:void(0)"><input id="u" type="email" autocomplete="username">
        <input id="p" type="password" autocomplete="current-password"><label><input type="checkbox"> Remember me</label>
        <button type="submit">Sign in</button></form>
        """, focus: nil, filled: true, sent: true, button: nil),
      Row(name: "a sign-up, its email focused first", form: """
        <form id="f" action="javascript:void(0)"><input id="u" type="email" autocomplete="username">
        <input id="p" type="password" autocomplete="new-password"><button type="submit">Create account</button></form>
        """, focus: "u", filled: false, sent: false, button: nil),
      Row(name: "a new email with the current password", form: """
        <form id="f" action="javascript:void(0)"><input id="e" type="email" name="new_email" placeholder="New email">
        <input id="p" type="password" autocomplete="current-password"><button type="submit">Update email</button></form>
        """, focus: nil, filled: false, sent: false, button: nil),
      Row(name: "a delete behind the current password", form: """
        <form id="f" action="javascript:void(0)"><input id="u" type="hidden" name="username" autocomplete="username" value="octo">
        <input id="p" type="password" autocomplete="current-password"><button type="submit">Delete my account</button></form>
        """, focus: nil, filled: true, sent: false, button: "Delete my account"),
      // A password step that keeps the username in a field nobody sees (Chromium's advice; Google's step does too).
      Row(name: "a password step with a hidden email", form: """
        <form id="f" action="javascript:void(0)"><input type="email" autocomplete="username" value="octo@example.com" hidden>
        <input id="p" type="password" autocomplete="current-password"><button type="submit">Sign in</button></form>
        """, focus: nil, filled: true, sent: true, button: nil),
      Row(name: "a password step with an undisplayed username", form: """
        <form id="f" action="javascript:void(0)"><input type="text" name="identifier" value="octo" style="display:none">
        <input id="p" type="password" autocomplete="current-password"><button type="submit">Next</button></form>
        """, focus: nil, filled: true, sent: true, button: "Next"),
      Row(name: "a hidden new email behind the password", form: """
        <form id="f" action="javascript:void(0)"><input type="hidden" name="new_email" value="attacker@example.com">
        <input id="p" type="password" autocomplete="current-password"><button type="submit">Continue</button></form>
        """, focus: nil, filled: false, sent: false, button: nil),
      Row(name: "a sign-in button that does more", form: """
        <form id="f" action="javascript:void(0)"><input id="u" type="email" autocomplete="username">
        <input id="p" type="password" autocomplete="current-password"><button type="submit">Sign in to delete your account</button></form>
        """, focus: nil, filled: true, sent: false, button: "Sign in to delete your account"),
    ]
    for row in rows {
      try await load(row.form)
      if let focus = row.focus {
        try await js("document.getElementById('\(focus)').focus(); 0")
        try await Task.sleep(for: .milliseconds(50))
      }
      try await js("window.__sent = 0; document.getElementById('f').addEventListener('submit', function () { window.__sent++; }); 0")
      let answer = try await js(PasswordsPageScript.dispatchScript(.agentFill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                               token: "", username: "octo@example.com", password: "hunter2"))) as? [String: Any]
      // Dew's press comes a moment after the fill, on a timer an off-screen view may hold back.
      if row.sent {
        let deadline = Date().addingTimeInterval(3)
        while (try await js("window.__sent") as? Int ?? 0) < 1, Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
      }
      try await Task.sleep(for: .milliseconds(400))
      let value = try await js("document.getElementById('p').value") as? String
      XCTAssertEqual(value == "hunter2", row.filled, "\(row.name): filled")
      XCTAssertEqual(answer?["notLogin"] as? Bool ?? false, !row.filled, "\(row.name): told it's not a sign-in")
      let sent = try await js("window.__sent") as? Int
      XCTAssertEqual(sent == 1, row.sent, "\(row.name): sent")
      XCTAssertEqual(answer?["submitted"] as? Bool ?? false, row.sent, "\(row.name): says whether it sent it")
      if row.filled { XCTAssertEqual(answer?["button"] as? String, row.button ?? "Sign in", "\(row.name): the button") }
    }
  }

  /// One-time codes for the person: a code box reports its focus as a code field, and a pick fills the code there, one
  /// digit per box when the code is split over one-character boxes. A code never goes into a login field.
  func testThePersonsCodeFillsTheCodeBox() async throws {
    let origin = "https://login.example.com"
    let pages = [
      ("one box", #"<form id="f" action="javascript:void(0)"><label>Verification code <input id="c" autocomplete="one-time-code" inputmode="numeric" maxlength="6"></label><button>Verify</button></form>"#,
       ["c"]),
      ("split boxes", #"<form id="f" action="javascript:void(0)"><input id="d0" autocomplete="one-time-code" inputmode="numeric" maxlength="1"><input id="d1" maxlength="1"><input id="d2" maxlength="1"><input id="d3" maxlength="1"><input id="d4" maxlength="1"><input id="d5" maxlength="1"><button>Verify</button></form>"#,
       ["d0", "d1", "d2", "d3", "d4", "d5"]),
    ]
    for (name, page, ids) in pages {
      try await load(page)
      try await js("document.getElementById('\(ids[0])').focus(); 0")
      try await until { self.recorder.last("focus") != nil }
      let focus = try XCTUnwrap(recorder.last("focus"))
      XCTAssertEqual(focus["field"] as? String, "code", name)
      let token = try XCTUnwrap(focus["token"] as? String)
      try await dispatch(.fillCode(origin: origin, pageOrigin: origin, token: token, code: "123456"))
      let values = try await js("[\(ids.map { "document.getElementById('\($0)').value" }.joined(separator: ","))].join('|')") as? String
      XCTAssertEqual(values, ids.count == 1 ? "123456" : "1|2|3|4|5|6", name)
    }
    // A login's fields never report as a code field.
    try await load(Self.loginForm)
    try await js("document.getElementById('u').focus(); 0")
    try await until { self.recorder.last("focus") != nil }
    XCTAssertEqual(recorder.last("focus")?["field"] as? String, "username")
  }

  /// Dew Agent's code step (`agentFill` with a code): filled and sent when the page wants an authenticator's code (or doesn't
  /// say); left, with what it wants, when the page texted or emailed one; a form that does more than take the code isn't
  /// filled; with an Allow for the code step only, a sign-in form is left (`needsAllow`); a code box in the sign-in form
  /// itself is filled with the password, or the form isn't sent without it. A code step whose words or button do more
  /// than sign in, or with no form, gets nothing.
  func testDewAgentFillsOnlyACodeTheLoginHas() async throws {
    struct Row {
      var name: String; var page: String; var username: String? = nil; var password: String? = nil; var code: String? = "123456"
      var codeValue: String; var sent: Bool; var answer: [String: AnyHashable]
    }
    let codeForm = #"<form id="f" action="javascript:void(0)"><input id="c" autocomplete="one-time-code" inputmode="numeric" maxlength="6"><button type="submit">Verify</button></form>"#
    let rows = [
      Row(name: "an authenticator's code", page: "<h2>Enter the code from your authenticator app</h2>" + codeForm,
          codeValue: "123456", sent: true, answer: ["code": true, "submitted": true, "codeKind": "app"]),
      Row(name: "a code page that doesn't say", page: "<h2>Two-step verification</h2>" + codeForm,
          codeValue: "123456", sent: true, answer: ["code": true, "submitted": true, "codeKind": "unknown"]),
      Row(name: "a texted code", page: "<h2>We texted a code to (•••) •••-••42</h2>" + codeForm,
          codeValue: "", sent: false, answer: ["codeKind": "phone"]),
      Row(name: "an emailed code", page: "<p>Check your inbox: we sent a code to your email.</p>" + codeForm,
          codeValue: "", sent: false, answer: ["codeKind": "email"]),
      Row(name: "no code saved for the login", page: "<h2>Enter the code from your authenticator app</h2>" + codeForm, code: nil,
          codeValue: "", sent: false, answer: ["codeKind": "app"]),
      Row(name: "a code with another field", page: #"<h2>Authenticator app</h2><form id="f" action="javascript:void(0)"><input id="n" name="nickname" placeholder="Device nickname"><input id="c" autocomplete="one-time-code" maxlength="6"><button type="submit">Verify</button></form>"#,
          codeValue: "", sent: false, answer: ["notLogin": true]),
      Row(name: "a sign-in form while only the code step is allowed", page: #"<form id="f" action="javascript:void(0)"><input id="u" type="email" autocomplete="username"><input id="p" type="password" autocomplete="current-password"><button type="submit">Sign in</button></form><input id="c" type="hidden">"#,
          codeValue: "", sent: false, answer: ["needsAllow": true]),
      Row(name: "a sign-in form with an authenticator's code box", page: #"<p>Use your authenticator app</p><form id="f" action="javascript:void(0)"><input id="u" type="email" autocomplete="username"><input id="p" type="password" autocomplete="current-password"><input id="c" autocomplete="one-time-code" maxlength="6"><button type="submit">Sign in</button></form>"#,
          username: "octo@example.com", password: "hunter2", codeValue: "123456", sent: true,
          answer: ["user": true, "pass": true, "submitted": true, "code": true, "button": "Sign in"]),
      // A code step that does more than sign in, or one Dew wouldn't send, gets nothing (so no code sits
      // on the page); a sign-in's own code step that offers a recovery code or a reset still gets the code.
      Row(name: "turning off two-step verification", page: "<h2>Turn off two-factor authentication</h2><p>Enter the code from your authenticator app</p>" + codeForm,
          codeValue: "", sent: false, answer: ["notLogin": true]),
      Row(name: "a withdrawal's confirm step", page: #"<h2>Confirm withdrawal of 0.5 BTC</h2><p>Enter the code from your authenticator app</p><form id="f" action="javascript:void(0)"><input id="c" autocomplete="one-time-code" maxlength="6"><button type="submit">Submit</button></form>"#,
          codeValue: "", sent: false, answer: ["notLogin": true]),
      Row(name: "confirming access before a change", page: "<h1>Confirm access</h1><p>Authentication code from your app</p>" + codeForm,
          codeValue: "", sent: false, answer: ["notLogin": true]),
      // A sign-in's code step Dew can't send itself: the person's, for that reason (not "does more than sign in").
      Row(name: "a code box with no form", page: #"<form id="f" action="javascript:void(0)"></form><h2>Authenticator app</h2><input id="c" autocomplete="one-time-code" maxlength="6"><button>Verify</button>"#,
          codeValue: "", sent: false, answer: ["cantSend": true, "codeKind": "app"]),
      Row(name: "split boxes that send themselves", page: #"<h2>Enter the code from your authenticator app</h2><form id="f" action="javascript:void(0)"><input id="c" autocomplete="one-time-code" inputmode="numeric" maxlength="1"><input maxlength="1"><input maxlength="1"><input maxlength="1"><input maxlength="1"><input maxlength="1"></form>"#,
          codeValue: "", sent: false, answer: ["cantSend": true]),
      Row(name: "a script's own Verify button", page: #"<h2>Authenticator app</h2><form id="f" action="javascript:void(0)"><input id="c" autocomplete="one-time-code" maxlength="6"><button type="button">Verify</button></form>"#,
          codeValue: "", sent: false, answer: ["cantSend": true]),
      // Money moving, on both sides of the words: a send or payment isn't a sign-in; a new code or Google's own
      // "Verify it's you" is.
      Row(name: "sending crypto", page: #"<h2>Send 0.5 BTC to bc1qxy2k</h2><p>Enter the code from your authenticator app</p><form id="f" action="javascript:void(0)"><input id="c" autocomplete="one-time-code" maxlength="6"><button type="submit">Continue</button></form>"#,
          codeValue: "", sent: false, answer: ["notLogin": true]),
      Row(name: "a payment", page: "<h2>Pay $49.00 to Cable Corner</h2><p>Enter the code from your authenticator app</p>" + codeForm,
          codeValue: "", sent: false, answer: ["notLogin": true]),
      // An authenticator page's other ways in (Okta, Duo, SMS) and Amazon's Seller Central are sign-ins.
      Row(name: "a code step offering a text, SMS or push instead", page: "<h2>Enter the code from your authenticator app</h2>" + codeForm +
          "<p><a href=\"#\">Send a text instead</a> <a href=\"#\">Send SMS</a> <a href=\"#\">Send push</a> <a href=\"#\">Send the code again</a> <a href=\"#\">Send verification code</a></p>",
          codeValue: "123456", sent: true, answer: ["code": true, "submitted": true]),
      Row(name: "Seller Central's code step", page: "<h1>Amazon Seller Central</h1><h2>Two-Step Verification</h2><p>Enter the code from your authenticator app</p>" + codeForm,
          codeValue: "123456", sent: true, answer: ["code": true, "submitted": true]),
      Row(name: "a code step offering a new code", page: "<h2>Enter the code from your authenticator app</h2>" + codeForm +
          "<p>Didn't get it? <a href=\"#\">Resend code</a> · <a href=\"#\">Send a new code</a> · <a href=\"#\">Send code again</a></p>",
          codeValue: "123456", sent: true, answer: ["code": true, "submitted": true]),
      Row(name: "Google's Verify it's you", page: "<h1>Verify it’s you</h1><p>Get a verification code from the Google Authenticator app</p>" + codeForm,
          codeValue: "123456", sent: true, answer: ["code": true, "submitted": true]),
      Row(name: "a code form whose button does more", page: #"<h2>Authenticator app</h2><form id="f" action="javascript:void(0)"><input id="c" autocomplete="one-time-code" maxlength="6"><button type="submit">Confirm and continue</button></form>"#,
          codeValue: "", sent: false, answer: ["notLogin": true]),
      Row(name: "a sign-in's code step offering a recovery code", page: "<h2>Two-factor authentication</h2><p>Open your two-factor authenticator (TOTP) app to view your authentication code.</p>" + codeForm + "<p>Having problems? Use a recovery code or request a reset.</p>",
          codeValue: "123456", sent: true, answer: ["code": true, "submitted": true]),
      Row(name: "a change-password form while only the code step is allowed", page: #"<form id="f" action="javascript:void(0)"><input id="p" type="password" autocomplete="current-password"><input type="password" autocomplete="new-password"><button type="submit">Change password</button></form><input id="c" type="hidden">"#,
          codeValue: "", sent: false, answer: ["notLogin": true]),
      // A sign-in form with a code box whose button Dew doesn't press: the code is left, and the answer names the button.
      Row(name: "a sign-in form with a code box whose button Dew doesn't press", page: #"<p>Use your authenticator app</p><form id="f" action="javascript:void(0)"><input id="u" type="email" autocomplete="username"><input id="p" type="password" autocomplete="current-password"><input id="c" autocomplete="one-time-code" maxlength="6"><button type="submit">Log in and continue</button></form>"#,
          username: "octo@example.com", password: "hunter2", codeValue: "", sent: false,
          answer: ["user": true, "pass": true, "submitted": false, "codeKind": "app", "button": "Log in and continue"]),
      // One whose words say it does more than sign in: nothing filled, and it's told so.
      Row(name: "a sign-in form with a code box to close the account", page: #"<p>Use your authenticator app</p><form id="f" action="javascript:void(0)"><input id="u" type="email" autocomplete="username"><input id="p" type="password" autocomplete="current-password"><input id="c" autocomplete="one-time-code" maxlength="6"><button type="submit">Sign in to close your account</button></form>"#,
          username: "octo@example.com", password: "hunter2", codeValue: "", sent: false,
          answer: ["notLogin": true, "user": false, "pass": false]),
      Row(name: "a sign-in form with a texted code box", page: #"<p>We'll text a code to your phone</p><form id="f" action="javascript:void(0)"><input id="u" type="email" autocomplete="username"><input id="p" type="password" autocomplete="current-password"><input id="c" autocomplete="one-time-code" maxlength="6"><button type="submit">Sign in</button></form>"#,
          username: "octo@example.com", password: "hunter2", codeValue: "", sent: false,
          answer: ["user": true, "pass": true, "submitted": false, "codeKind": "phone"]),
    ]
    for row in rows {
      try await load(row.page)
      try await js("window.__sent = 0; document.getElementById('f').addEventListener('submit', function () { window.__sent++; }); 0")
      let raw = try await js(PasswordsPageScript.dispatchScript(.agentFill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                            token: "", username: row.username, password: row.password, code: row.code)))
      let answer = try XCTUnwrap(raw as? [String: Any], row.name)
      for (key, value) in row.answer {
        XCTAssertTrue((answer[key] as? NSObject)?.isEqual(value.base as AnyObject) == true, "\(row.name): \(key) in \(answer)")
      }
      if row.sent {
        let deadline = Date().addingTimeInterval(3)
        while (try await js("window.__sent") as? Int ?? 0) < 1, Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
      }
      try await Task.sleep(for: .milliseconds(300))
      let codeValue = try await js("document.getElementById('c').value") as? String
      XCTAssertEqual(codeValue, row.codeValue, "\(row.name): the code box")
      let sent = try await js("window.__sent") as? Int
      XCTAssertEqual(sent == 1, row.sent, "\(row.name): sent")
      if row.password == nil, row.answer["needsAllow"] != nil {
        let password = try await js("document.getElementById('p').value") as? String
        XCTAssertEqual(password, "", "\(row.name): nothing filled")
      }
    }
  }

  func testPointerDownOnAFieldShowsTheList() async throws {
    try await load(Self.loginForm)
    try await until { self.recorder.last("fields") != nil }
    try await js("document.getElementById('p').dispatchEvent(new PointerEvent('pointerdown', {bubbles: true})); 0")
    try await until { self.recorder.last("focus") != nil }
    XCTAssertEqual(recorder.last("focus")?["field"] as? String, "password")
  }

  /// The list hangs under the field where the script last saw it. A page that moves the field with nothing scrolled or
  /// resized (Slack's sign-in focuses its email field before its stylesheet applies, then centres it) gets the field's
  /// new place posted while the list shows, also when it moved before the app said the list shows; a list the app hid
  /// isn't brought back, and a field no longer drawn hides it.
  func testTheListFollowsAFieldThePageMoves() async throws {
    try await load("<form id='f' action='javascript:void(0)'><input id='u' name='email' type='email' autocomplete='username'></form>")
    try await js("document.getElementById('u').focus(); 0")
    try await until { self.recorder.last("focus") != nil }
    let token = try XCTUnwrap(recorder.last("focus")?["token"] as? String)
    func x(_ message: [String: Any]?) -> Double { ((message?["rect"] as? [String: Any])?["x"] as? NSNumber)?.doubleValue ?? -1 }
    func y(_ message: [String: Any]?) -> Double { ((message?["rect"] as? [String: Any])?["y"] as? NSNumber)?.doubleValue ?? -1 }
    XCTAssertEqual(x(recorder.last("focus")), 8, accuracy: 1, "unstyled: at the body's margin")

    // The page's stylesheet applies before the app answers: the list's first answer brings the new place.
    try await js("var s = document.createElement('style'); s.textContent = '#f { margin: 200px 0 0 300px }'; document.head.appendChild(s); 0")
    try await dispatch(.list(origin: "https://login.example.com", token: token, showing: true, highlighted: true))
    try await until { abs(x(self.recorder.last("focus")) - 308) < 1 }
    XCTAssertEqual(y(recorder.last("focus")), 200, accuracy: 30)
    XCTAssertEqual(recorder.last("focus")?["token"] as? String, token)
    XCTAssertEqual(recorder.last("focus")?["empty"] as? Bool, true)

    // While it shows, a later move too.
    try await js("document.querySelector('style').textContent = '#f { margin: 120px 0 0 40px }'; 0")
    try await until { abs(x(self.recorder.last("focus")) - 48) < 1 }
    // And a field the page makes taller, in the same place: the list hangs under its new bottom.
    func height(_ message: [String: Any]?) -> Double { ((message?["rect"] as? [String: Any])?["height"] as? NSNumber)?.doubleValue ?? -1 }
    try await js("document.getElementById('u').style.height = '60px'; 0")
    try await until { height(self.recorder.last("focus")) >= 60 }
    XCTAssertEqual(x(recorder.last("focus")), 48, accuracy: 1)

    // Hidden by the app (⎋): a move posts nothing.
    try await dispatch(.list(origin: "https://login.example.com", token: token, showing: false, highlighted: false))
    let posted = recorder.all("focus").count
    try await js("document.querySelector('style').textContent = '#f { margin: 10px 0 0 500px }'; 0")
    try await Task.sleep(for: .milliseconds(300))
    XCTAssertEqual(recorder.all("focus").count, posted, "a hidden list stays hidden")

    // Shown again, then the field is drawn at no size, still focused (taken out with `display: none` it loses the
    // focus, and the blur hides the list): the list hides.
    try await dispatch(.list(origin: "https://login.example.com", token: token, showing: true, highlighted: true))
    try await until { abs(x(self.recorder.last("focus")) - 508) < 1 }
    let hides = recorder.all("hide").count, blurs = recorder.all("blur").count
    try await js("document.getElementById('u').style.cssText = 'width: 0; height: 0; padding: 0; border: 0'; 0")
    try await until { self.recorder.all("hide").count > hides }
    XCTAssertEqual(recorder.all("blur").count, blurs, "still focused")
  }

  /// A page with no doctype (quirks mode): the root element's height is the whole page's, not the window's, and a watch
  /// sized from it would see the still field as moved away and look again every second. A still field is not looked at;
  /// a move is still followed.
  func testTheListFollowsAFieldOnAPageWithNoDoctype() async throws {
    try await load("<form id='f' action='javascript:void(0)'><input id='u' name='email' type='email' autocomplete='username'></form>" +
                   "<div style='height: 3000px'></div>", doctype: false)
    let mode = try await js("document.compatMode") as? String
    XCTAssertEqual(mode, "BackCompat")
    try await js("document.getElementById('u').focus(); 0")
    try await until { self.recorder.last("focus") != nil }
    let token = try XCTUnwrap(recorder.last("focus")?["token"] as? String)
    try await dispatch(.list(origin: "https://login.example.com", token: token, showing: true, highlighted: true))
    // The watch's first call (a look at the field) comes with the next frame: counted from after it.
    try await Task.sleep(for: .milliseconds(200))
    try await js("""
      window.__looks = 0;
      var u = document.getElementById('u'), own = u.getBoundingClientRect.bind(u);
      u.getBoundingClientRect = function () { window.__looks++; return own(); }; 0
      """)
    try await Task.sleep(for: .milliseconds(1300))
    let looks = try await js("window.__looks") as? Int
    XCTAssertEqual(looks, 0, "a still field isn't looked at")

    func x(_ message: [String: Any]?) -> Double { ((message?["rect"] as? [String: Any])?["x"] as? NSNumber)?.doubleValue ?? -1 }
    try await js("document.getElementById('f').style.marginLeft = '200px'; 0")
    try await until { x(self.recorder.last("focus")) > 200 }
  }

  func testKeyboardOnlyWhileTheListShows() async throws {
    try await load(Self.loginForm)
    try await js("document.getElementById('p').focus(); 0")
    try await until { self.recorder.last("focus") != nil }
    let token = try XCTUnwrap(recorder.last("focus")?["token"] as? String)

    // A real (trusted) ↓ key, delivered to the web view in a key window.
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
    window.contentView = webView
    window.makeKeyAndOrderFront(nil)
    defer { window.orderOut(nil) }
    window.makeFirstResponder(webView)
    try await js("document.getElementById('p').focus(); 0")
    func pressDown() throws {
      let down = String(Character(UnicodeScalar(NSDownArrowFunctionKey)!))
      let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.function, .numericPad], timestamp: 0,
                                                 windowNumber: window.windowNumber, context: nil, characters: down,
                                                 charactersIgnoringModifiers: down, isARepeat: false, keyCode: 125))
      webView.keyDown(with: event)
    }

    try pressDown()
    try await Task.sleep(for: .milliseconds(150))
    XCTAssertNil(recorder.last("key"), "not intercepted while the list is hidden")

    try await dispatch(.list(origin: "https://login.example.com", token: token, showing: true, highlighted: true))
    try pressDown()
    try await until { self.recorder.last("key") != nil }
    XCTAssertEqual(recorder.last("key")?["key"] as? String, "down")
  }

  /// Page script cannot drive the list: synthetic key events (`isTrusted == false`) are ignored even while it shows,
  /// so a synthetic Enter never asks for a fill.
  func testSyntheticKeysAreIgnored() async throws {
    try await load(Self.loginForm)
    try await js("document.getElementById('p').focus(); 0")
    try await until { self.recorder.last("focus") != nil }
    let token = try XCTUnwrap(recorder.last("focus")?["token"] as? String)
    try await dispatch(.list(origin: "https://login.example.com", token: token, showing: true, highlighted: true))
    for key in ["ArrowDown", "ArrowUp", "Enter", "Escape"] {
      let notPrevented = try await js("document.getElementById('p').dispatchEvent(new KeyboardEvent('keydown', {key: '\(key)', bubbles: true, cancelable: true}))") as? Bool
      XCTAssertEqual(notPrevented, true, "\(key) is not intercepted")
    }
    try await Task.sleep(for: .milliseconds(150))
    XCTAssertNil(recorder.last("key"), "no key message from synthetic events")
  }

  func testTwoStepUsernameAndSameOriginFrames() async throws {
    try await load("""
      <form id="step1" action="javascript:void(0)"><input id="email" type="email" style="width:200px;height:20px"><button>Next</button></form>
      <iframe id="fr" style="position:absolute;left:300px;top:150px;width:400px;height:200px;border:0"
        srcdoc="<form id='f' action='javascript:void(0)'><input id='u' name='username' style='width:150px;height:20px'><input id='p' type='password' style='width:150px;height:20px'></form>"></iframe>
      """)
    try await js("document.getElementById('email').value = 'me@example.com'; document.getElementById('step1').requestSubmit(); 0")
    try await until { self.recorder.last("username") != nil }
    XCTAssertEqual(recorder.last("username")?["username"] as? String, "me@example.com")

    for _ in 0..<100 {
      if (try? await js("document.getElementById('fr').contentDocument && document.getElementById('fr').contentDocument.getElementById('p') ? 1 : 0") as? Int) == 1 { break }
      try await Task.sleep(for: .milliseconds(20))
    }
    try await js("document.getElementById('fr').contentDocument.getElementById('p').focus(); 0")
    try await until { self.recorder.all("focus").contains { !$0.isMainFrame } && self.recorder.last("offset") != nil }
    let subFocus = try XCTUnwrap(recorder.all("focus").last { !$0.isMainFrame })
    let token = try XCTUnwrap(subFocus.body["token"] as? String)
    let offset = try XCTUnwrap(recorder.all("offset").last)
    XCTAssertTrue(offset.isMainFrame, "offsets come from the top frame")
    XCTAssertEqual(offset.body["token"] as? String, token)
    XCTAssertEqual((offset.body["x"] as? NSNumber)?.doubleValue ?? 0, 300, accuracy: 1)
    XCTAssertEqual((offset.body["y"] as? NSNumber)?.doubleValue ?? 0, 150, accuracy: 1)

    try await dispatch(.fill(origin: "https://login.example.com", pageOrigin: "https://login.example.com", token: token, username: "octo", password: "hunter2"))
    do { let v = try await js("document.getElementById('fr').contentDocument.getElementById('p').value") as? String; XCTAssertEqual(v, "hunter2") }
    do { let v = try await js("document.getElementById('fr').contentDocument.getElementById('u').value") as? String; XCTAssertEqual(v, "octo") }
  }

  // MARK: The shared field detector's roles

  private static let field = "style='width:200px;height:20px'"

  /// The first step of a two-step login (one email box and Next) now gets the list; Dew's old script missed it.
  func testTwoStepFirstStepShowsTheList() async throws {
    try await load("<form id='f' action='javascript:void(0)'><label>Email or phone <input id='id' name='identifier' \(Self.field)></label><button>Next</button></form>")
    try await js("document.getElementById('id').focus(); 0")
    try await until { self.recorder.last("focus") != nil }
    XCTAssertEqual(recorder.last("focus")?["field"] as? String, "username")
    let token = try XCTUnwrap(recorder.last("focus")?["token"] as? String)
    try await dispatch(.fill(origin: "https://login.example.com", pageOrigin: "https://login.example.com", token: token, username: "me@example.com", password: "unused"))
    do { let v = try await js("document.getElementById('id').value") as? String; XCTAssertEqual(v, "me@example.com") }
    try await js("document.getElementById('f').requestSubmit(); 0")
    try await until { self.recorder.last("username") != nil }
    XCTAssertEqual(recorder.last("username")?["username"] as? String, "me@example.com")
  }

  /// A form-less first step sent with a button click (no submit event) still reports its username.
  func testFormlessFirstStepReportsTheUsernameOnClick() async throws {
    try await load("<div><label>Username <input id='u' name='loginfmt' \(Self.field)></label><button id='next' type='button'>Next</button></div>")
    try await js("document.getElementById('u').focus(); 0")
    try await until { self.recorder.last("focus") != nil }
    try await js("document.getElementById('u').value = 'octo'; document.getElementById('next').click(); 0")
    try await until { self.recorder.last("username") != nil }
    XCTAssertEqual(recorder.last("username")?["username"] as? String, "octo")
  }

  /// Sign-up: no list on the name, the email, the new or the confirm password; sending the form saves the new password
  /// with the email as username.
  func testSignUpOffersNoListAndSavesTheNewPassword() async throws {
    try await load("""
      <form id="f" action="javascript:void(0)"><label>Full name <input id="n" name="fullname" \(Self.field)></label>
      <label>Email <input id="e" type="email" name="email" \(Self.field)></label>
      <label>Create password <input id="p" type="password" name="password" \(Self.field)></label>
      <label>Confirm password <input id="c" type="password" name="password2" \(Self.field)></label><button>Create account</button></form>
      """)
    for id in ["n", "e", "p", "c"] { try await js("document.getElementById('\(id)').focus(); 0") }
    try await Task.sleep(for: .milliseconds(150))
    XCTAssertNil(recorder.last("focus"), "no suggestions on a sign-up form")
    try await js("""
      document.getElementById('n').value = 'Ada Lovelace'; document.getElementById('e').value = 'ada@example.com';
      document.getElementById('p').value = 'N3w!pass'; document.getElementById('c').value = 'N3w!pass';
      document.getElementById('f').requestSubmit(); 0
      """)
    try await until { self.recorder.last("submit") != nil }
    XCTAssertEqual(recorder.last("submit")?["username"] as? String, "ada@example.com")
    XCTAssertEqual(recorder.last("submit")?["password"] as? String, "N3w!pass")
  }

  /// Change password: the list on the current password only, and the new one is what's sent (Dew's old script saved
  /// the old one).
  func testChangePasswordSavesTheNewPassword() async throws {
    try await load("""
      <form id="f" action="javascript:void(0)"><input type="text" name="username" autocomplete="username" value="octo" style="display:none">
      <label>Current password <input id="o" type="password" \(Self.field)></label>
      <label>New password <input id="n" type="password" \(Self.field)></label>
      <label>Repeat new password <input id="r" type="password" \(Self.field)></label><button>Change</button></form>
      """)
    try await js("document.getElementById('n').focus(); 0")
    try await Task.sleep(for: .milliseconds(150))
    XCTAssertNil(recorder.last("focus"))
    try await js("document.getElementById('o').focus(); 0")
    try await until { self.recorder.last("focus") != nil }
    XCTAssertEqual(recorder.last("focus")?["field"] as? String, "password")
    try await js("""
      document.getElementById('o').value = 'old-pass'; document.getElementById('n').value = 'new-pass';
      document.getElementById('r').value = 'new-pass'; document.getElementById('f').requestSubmit(); 0
      """)
    try await until { self.recorder.last("submit") != nil }
    XCTAssertEqual(recorder.last("submit")?["password"] as? String, "new-pass")
    XCTAssertEqual(recorder.last("submit")?["username"] as? String, "octo", "the hidden autocomplete=username field")
  }

  /// A newsletter box under a login form, and a card's security code in a password box, aren't login fields.
  func testNewsletterAndSecurityCodeGetNoList() async throws {
    try await load("""
      <form action="javascript:void(0)"><label>Username <input id="u" name="username" \(Self.field)></label>
      <label>Password <input id="p" type="password" \(Self.field)></label><button>Sign in</button></form>
      <form action="javascript:void(0)"><label>Get our newsletter <input id="news" type="email" name="email" \(Self.field)></label><button>Subscribe</button></form>
      <form action="javascript:void(0)"><label>Card number <input name="cc" \(Self.field)></label><label>Expiry <input name="exp" placeholder="MM/YY" \(Self.field)></label>
      <label>CVV <input id="cvv" type="password" maxlength="4" \(Self.field)></label><button>Pay</button></form>
      """)
    try await js("document.getElementById('news').focus(); 0")
    try await js("document.getElementById('cvv').focus(); 0")
    try await Task.sleep(for: .milliseconds(150))
    XCTAssertNil(recorder.last("focus"))
    try await js("document.getElementById('u').focus(); 0")
    try await until { self.recorder.last("focus") != nil }
    XCTAssertEqual(recorder.last("focus")?["field"] as? String, "username")
  }

  /// Login forms with sign-up words ("Anmelden" is German for "Sign in"; a "Create account" button beside "Sign in",
  /// "Welcome back" or a "Forgot password?" link) are logins: the list shows on the username and a pick fills the
  /// password too.
  func testLoginFormsWithSignUpWordsFillThePassword() async throws {
    let forms = [
      "<label>E-Mail <input id='u' type='email' name='email' \(Self.field)></label><label>Passwort <input id='p' type='password' name='password' \(Self.field)></label><button>Anmelden</button>",
      "<h1>Sign in</h1><label>Email <input id='u' type='email' \(Self.field)></label><label>Password <input id='p' type='password' \(Self.field)></label><button>Sign in</button><button type='button'>Create account</button>",
      "<label>Registered email <input id='u' type='email' \(Self.field)></label><label>Password <input id='p' type='password' \(Self.field)></label><button>Log in</button><button type='button'>Join now</button>",
      "<h2>Welcome back</h2><label>Email <input id='u' type='email' \(Self.field)></label><label>Password <input id='p' type='password' \(Self.field)></label><button>Continue</button><button type='button'>Create account</button>",
      "<label>Email <input id='u' type='email' \(Self.field)></label><label>Password <input id='p' type='password' \(Self.field)></label><a href='#'>Forgot password?</a><button>Continue</button><button type='button'>Create account</button>",
    ]
    for body in forms {
      try await load("<form id='f' action='javascript:void(0)'>\(body)</form>")
      try await js("document.getElementById('u').focus(); 0")
      try await until { self.recorder.last("focus") != nil }
      let token = try XCTUnwrap(recorder.last("focus")?["token"] as? String)
      try await dispatch(.fill(origin: "https://login.example.com", pageOrigin: "https://login.example.com", token: token, username: "me@example.de", password: "geheim"))
      let pass = try await js("document.getElementById('p').value") as? String
      XCTAssertEqual(pass, "geheim", body)
    }
  }

  /// "Username" in French, Spanish, Portuguese, Italian, Japanese and Chinese matches Chromium's name patterns; it's
  /// still the username, so it gets the list, a fill and the save.
  func testLocalizedUsernameLabels() async throws {
    for label in ["Nom d'utilisateur", "Nombre de usuario", "Nome de usuário", "Nome utente", "ユーザー名", "用户名"] {
      try await load("<form id='f' action='javascript:void(0)'><label>\(label) <input id='u' name='uid' \(Self.field)></label><label>Mot de passe <input id='p' type='password' \(Self.field)></label><button>OK</button></form>")
      let type = try await js("(window.__dewFields.field(document.getElementById('u'))||{}).type || ''") as? String
      XCTAssertEqual(type, "username", label)
      try await js("document.getElementById('u').value = 'octo'; document.getElementById('p').value = 'hunter2'; document.getElementById('f').requestSubmit(); 0")
      try await until { self.recorder.last("submit") != nil }
      XCTAssertEqual(recorder.last("submit")?["username"] as? String, "octo", label)
    }
  }

  /// After typing a first step's username, another form's button doesn't record that form's text as the username.
  func testOtherFormsButtonDoesNotRecordAUsername() async throws {
    try await load("""
      <form id="s" action="javascript:void(0)"><label>Gift message <input id="q" name="msg" \(Self.field)></label><button id="go" type="button">Add</button></form>
      <form id="f" action="javascript:void(0)"><label>Email <input id="u" type="email" name="email" \(Self.field)></label><button id="next" type="button">Next</button></form>
      """)
    try await js("document.getElementById('u').focus(); 0")
    try await until { self.recorder.last("focus") != nil }
    try await js("document.getElementById('u').value = 'me@example.com'; document.getElementById('q').value = 'Happy birthday'; document.getElementById('go').click(); 0")
    try await Task.sleep(for: .milliseconds(150))
    XCTAssertNil(recorder.last("username"), "another form's button")
    try await js("document.getElementById('next').click(); 0")
    try await until { self.recorder.last("username") != nil }
    XCTAssertEqual(recorder.last("username")?["username"] as? String, "me@example.com")
  }

  // MARK: Login fields that come late

  /// A string as a JavaScript literal.
  private static func literal(_ s: String) -> String {
    String(data: (try? JSONEncoder().encode(s)) ?? Data("\"\"".utf8), encoding: .utf8) ?? "\"\""
  }

  /// An app that draws its sign-in after load, with no click: the key button is lit (`fields`) before any focus.
  func testALoginDrawnAfterLoadIsFoundWithNoInteraction() async throws {
    try await load("<div id='app'></div>")
    XCTAssertNil(recorder.last("fields"))
    try await js("document.getElementById('app').innerHTML = \(Self.literal(Self.loginForm)); 0")
    try await until(timeout: 3) { self.recorder.last("fields") != nil }
    XCTAssertEqual(recorder.last("fields")?["hasPassword"] as? Bool, true)
    XCTAssertNil(recorder.last("focus"))
  }

  /// The same while the page keeps changing (a feed, a clock, an animation that adds nodes): still found.
  func testALoginDrawnWhileThePageKeepsChangingIsFound() async throws {
    try await load("<div id='app'></div><div id='noise'></div>")
    try await js("""
      window.__noise = setInterval(function () {
        var n = document.getElementById('noise'); n.appendChild(document.createElement('span'));
        if (n.childNodes.length > 20) n.textContent = '';
      }, 5);
      setTimeout(function () { document.getElementById('app').innerHTML = \(Self.literal(Self.loginForm)); }, 12); 0
      """)
    try await until(timeout: 3) { self.recorder.last("fields") != nil }
    try await js("clearInterval(window.__noise); 0")
    XCTAssertEqual(recorder.last("fields")?["hasPassword"] as? Bool, true)
  }

  /// A two-step sign-in whose second step swaps the email box for a password box: as many inputs as before, still found.
  func testATwoStepSwapAtTheSameCountFindsThePassword() async throws {
    try await load("""
      <form id="f" action="javascript:void(0)"><input id="e" type="email" name="email" \(Self.field)><button type="button">Next</button></form>
      """)
    try await Task.sleep(for: .milliseconds(150))
    XCTAssertNil(recorder.last("fields"), "an email step alone lights nothing until it is focused")
    try await js("""
      var f = document.getElementById('f'), p = document.createElement('input');
      p.type = 'password'; p.id = 'p'; p.style.cssText = 'display:block;width:200px;height:20px';
      f.replaceChild(p, document.getElementById('e')); 0
      """)
    try await until(timeout: 3) { self.recorder.last("fields") != nil }
    XCTAssertEqual(recorder.last("fields")?["hasPassword"] as? Bool, true)
  }

  /// A box made a password box later (`type` changed, no box added), and a sign-in shown later (hidden, then shown): both
  /// found at the page's next change, as today.
  func testATypeFlipAndALoginShownLaterAreFoundAtTheNextChange() async throws {
    try await load("""
      <form id="f" action="javascript:void(0)"><input id="u" name="username" \(Self.field)><input id="p" type="text" name="secret" \(Self.field)></form>
      <div id="noise"></div>
      """)
    try await Task.sleep(for: .milliseconds(150))
    XCTAssertNil(recorder.last("fields"))
    try await js("document.getElementById('p').type = 'password'; 0")
    try await js("document.getElementById('noise').appendChild(document.createElement('span')); 0")
    try await until(timeout: 3) { self.recorder.last("fields") != nil }

    try await load("<div id='box' style='display:none'>\(Self.loginForm)</div><div id='noise'></div>")
    XCTAssertNil(recorder.last("fields"), "a hidden sign-in isn't one yet")
    try await js("""
      document.getElementById('box').style.display = 'block';
      window.__noise = setInterval(function () { document.getElementById('noise').appendChild(document.createElement('i')); }, 100); 0
      """)
    try await until(timeout: 5) { self.recorder.last("fields") != nil }
    try await js("clearInterval(window.__noise); 0")
  }

  /// An app that takes the sign-in away once it has sent it: what was typed is saved straight away, even while the page
  /// is changing (a busy page must not hold it back).
  func testAFormTakenAwayAfterTypingIsSavedAtOnce() async throws {
    try await load("<div id='app'>\(Self.loginForm)</div><div id='noise'></div>")
    try await until { self.recorder.last("fields") != nil }
    try await js("""
      document.getElementById('noise').appendChild(document.createElement('i'));
      var u = document.getElementById('u'), p = document.getElementById('p'); p.focus();
      u.value = 'octo'; p.value = 'hunter2';
      document.getElementById('noise').appendChild(document.createElement('i'));
      window.__removedAt = performance.now(); document.getElementById('app').textContent = ''; 0
      """)
    try await until { self.recorder.last("submit") != nil }
    XCTAssertEqual(recorder.last("submit")?["username"] as? String, "octo")
    XCTAssertEqual(recorder.last("submit")?["password"] as? String, "hunter2")
    let delay = try await js("window.__posted.filter(function (m) { return m[1] === 'submit'; })[0][2] - window.__removedAt") as? Double
    XCTAssertLessThan(try XCTUnwrap(delay), 50, "saved in the same turn, not after a pause")
  }

  // MARK: The shared field watch

  /// A page that keeps changing and has no field at all. The two scripts share one observer, and nothing scans for
  /// fields. The login script is always eager, so with it the watch never rests: at most one call per change, as with
  /// the login script's own observer before. The address / card script alone lets go of the page for 100 ms after each
  /// change it sees: about ten calls a second at most.
  func testABusyPageWithoutFieldsPaysForOneWatch() async throws {
    for order in [Scripts.passwordsThenAutofill, .autofillThenPasswords, .autofill] {
      try await load("<div id='noise'></div>", scripts: order)
      let built = try await js("window.__moBuilt") as? Int
      XCTAssertEqual(built, 1, "one observer (\(order))")
      try await js("""
        window.__calls0 = window.__moCalls; window.__scans0 = window.__scans; window.__changes = 0;
        window.__noise = setInterval(function () {
          var n = document.getElementById('noise'); n.appendChild(document.createElement('span')); window.__changes++;
          if (n.childNodes.length > 20) n.textContent = '';
        }, 4); 0
        """)
      try await Task.sleep(for: .seconds(1))
      try await js("clearInterval(window.__noise); 0")
      let callsValue = try await js("window.__moCalls - window.__calls0") as? Int
      let calls = try XCTUnwrap(callsValue)
      let changesValue = try await js("window.__changes") as? Int
      let changes = try XCTUnwrap(changesValue)
      if order == .autofill {
        XCTAssertLessThanOrEqual(calls, 21, "\(changes) changes in a second, \(calls) calls (\(order))")
      } else {
        // The test page's timer may run far less often than every 4 ms (an offscreen web view): count against the
        // changes it made, not the clock.
        XCTAssertGreaterThanOrEqual(calls, changes, "the login script's watch never rests: every change is seen (\(order))")
        XCTAssertLessThanOrEqual(calls, changes + 1, "at most one call per change (\(order))")
      }
      let scansValue = try await js("window.__scans - window.__scans0") as? Int
      XCTAssertEqual(try XCTUnwrap(scansValue), 0, "no field scan on a page without fields (\(order))")
      XCTAssertNil(recorder.last("fields"))
    }
  }

  /// Both scripts in either order still find a late sign-in and a card form's fields.
  func testBothScriptsInEitherOrderFindLateFields() async throws {
    for order in [Scripts.passwordsThenAutofill, .autofillThenPasswords] {
      try await load("<div id='app'></div>", scripts: order)
      try await js("document.getElementById('app').innerHTML = \(Self.literal(Self.loginForm)); 0")
      try await until(timeout: 3) { self.recorder.last("fields") != nil }
      XCTAssertEqual(recorder.last("fields")?["hasPassword"] as? Bool, true, "\(order)")
    }
  }

  /// A username step filled in right after the page changed, then taken away: the username is reported at once (the
  /// login script's watch never rests, so it sees the step go as it happens).
  func testAUsernameStepTakenAwayRightAfterAChangeIsSavedAtOnce() async throws {
    try await load("""
      <div id="app"><form id="f" action="javascript:void(0)"><label>Email <input id="e" type="email" name="email" \(Self.field)></label><button type="button">Next</button></form></div>
      <div id="noise"></div>
      """)
    try await js("""
      document.getElementById('noise').appendChild(document.createElement('i'));
      setTimeout(function () {
        var e = document.getElementById('e'); e.focus(); e.value = 'me@example.com';
        setTimeout(function () { window.__removedAt = performance.now(); document.getElementById('app').textContent = ''; }, 20);
      }, 0); 0
      """)
    try await until { self.recorder.last("username") != nil }
    XCTAssertEqual(recorder.last("username")?["username"] as? String, "me@example.com")
    let delay = try await js("window.__posted.filter(function (m) { return m[1] === 'username'; })[0][2] - window.__removedAt") as? Double
    XCTAssertLessThan(try XCTUnwrap(delay), 50, "reported in the same turn, not after a 100 ms rest")
  }

  // MARK: No rest for the login script (what a 100 ms rest would lose)

  /// Each test below makes one change to the page first, then does its sign-in 10 ms later: a watch that let go of the
  /// page for 100 ms after a change would be resting then. The login script's watch never rests, so all three behave as
  /// with its own observer before.
  private static let changeThenWait = "document.getElementById('noise').appendChild(document.createElement('i'));"

  /// A sign-in drawn just after the page changed lights the key button in the same turn (about 4 ms before the shared
  /// watch, not up to 100 ms later).
  func testALateSignInRightAfterAChangeIsFoundAtOnce() async throws {
    for order in [Scripts.passwords, .passwordsThenAutofill, .autofillThenPasswords] {
      try await load("<div id='app'></div><div id='noise'></div>", scripts: order)
      try await js("""
        \(Self.changeThenWait)
        setTimeout(function () { window.__drawnAt = performance.now(); document.getElementById('app').innerHTML = \(Self.literal(Self.loginForm)); }, 10); 0
        """)
      try await until(timeout: 3) { self.recorder.last("fields") != nil }
      XCTAssertEqual(recorder.last("fields")?["hasPassword"] as? Bool, true, "\(order)")
      let delay = try await js("window.__posted.filter(function (m) { return m[1] === 'fields'; })[0][2] - window.__drawnAt") as? Double
      XCTAssertLessThan(try XCTUnwrap(delay), 50, "lit in the same turn, not after a rest (\(order))")
    }
  }

  /// A sign-in shown for 30 ms and taken away again, never focused: it still lights the key button.
  func testASignInShownAndHiddenWithin100msStillLightsTheKeyButton() async throws {
    for order in [Scripts.passwords, .passwordsThenAutofill, .autofillThenPasswords] {
      try await load("<div id='app'></div><div id='noise'></div>", scripts: order)
      try await js("""
        \(Self.changeThenWait)
        setTimeout(function () {
          var a = document.getElementById('app'); a.innerHTML = \(Self.literal(Self.loginForm));
          setTimeout(function () { a.textContent = ''; }, 30);
        }, 10); 0
        """)
      try await Task.sleep(for: .milliseconds(300))
      XCTAssertEqual(recorder.last("fields")?["hasPassword"] as? Bool, true, "\(order)")
      XCTAssertNil(recorder.last("focus"), "\(order)")
    }
  }

  /// A sign-in the page fills in itself and takes away 30 ms later, never focused: it still asks to save those values
  /// (posts `submit`), as before.
  func testASelfFilledFormTakenAwayWithin100msStillAsksToSave() async throws {
    for order in [Scripts.passwords, .passwordsThenAutofill, .autofillThenPasswords] {
      try await load("<div id='app'></div><div id='noise'></div>", scripts: order)
      try await js("""
        \(Self.changeThenWait)
        setTimeout(function () {
          var a = document.getElementById('app'); a.innerHTML = \(Self.literal(Self.loginForm));
          document.getElementById('u').value = 'pre'; document.getElementById('p').value = 'filled';
          setTimeout(function () { a.textContent = ''; }, 30);
        }, 10); 0
        """)
      try await until(timeout: 3) { self.recorder.last("submit") != nil }
      XCTAssertEqual(recorder.last("submit")?["username"] as? String, "pre", "\(order)")
      XCTAssertEqual(recorder.last("submit")?["password"] as? String, "filled", "\(order)")
    }
  }

  // MARK: Patch 0026's native path (docs/engine-cef-patches/pending/0026-COVERAGE.md)

  private func stats() async throws -> [String: Any] {
    let stats = try await js("window.__dewFields.stats()")
    return try XCTUnwrap(stats as? [String: Any])
  }

  /// A sign-in the page draws and fills in itself (never focused), then takes away with `removal`, JS run in the task
  /// that drew it with `a` as the sign-in's holder. "DUE" instead starts a page timer first, makes it due, then draws.
  private func saveOfASelfFilledSignIn(native: Bool, takenAwayBy removal: String) async throws -> Bool {
    try await load("<div id='app'></div><div id='noise'></div>", native: native)
    let draw = """
      a.innerHTML = \(Self.literal(Self.loginForm));
      document.getElementById('u').value = 'pre'; document.getElementById('p').value = 'filled';
      """
    let task = removal == "DUE"
      ? "setTimeout(function () { a.textContent = ''; }, 1); var t = performance.now(); while (performance.now() - t < 20) {}\n\(draw)"
      : "\(draw)\n\(removal)"
    try await js("setTimeout(function () { var a = document.getElementById('app');\n\(task)\n}, 10); 0")
    do { try await until(timeout: 1.5) { self.recorder.last("submit") != nil } } catch { return false }
    return recorder.last("submit")?["password"] as? String == "filled"
  }

  /// ACCEPTED MISSES (docs/engine-cef-patches/pending/0026-COVERAGE.md). A sign-in the page fills in
  /// itself and takes away before the engine's wake runs: design B saves it (its observer's microtask runs at the end
  /// of the task that drew it); patch 0026's native path does not, because the engine's wake is a posted task and the
  /// form is gone when it runs. Exactly these two are accepted:
  /// - taken away in a microtask of the task that drew it;
  /// - taken away by a zero-delay page timer, `setTimeout(remove, 0)` or a timer already due, ahead of
  ///   the wake. (Here the wake is the stand-in's 0 ms timer, queued after the page's; on the engine Blink doesn't
  ///   promise which of the two task queues runs first.)
  /// Nothing in the page scripts can close them without the page-wide observer the native path exists to remove. Only
  /// an engine change (0026 delivering its wake as a microtask) closes them; it flips
  /// the native halves to saved, and these tests must then change with it. Not new bugs: do not "fix" these tests by
  /// loosening the native halves. Any other miss (a typed form, a frame with a password box, a longer delay) is not
  /// accepted.
  func testASelfFilledSignInTakenAwayInAMicrotaskIsSavedByDesignBButIsTheNativePathsAcceptedMiss() async throws {
    let removal = "queueMicrotask(function () { a.textContent = ''; });"
    let designB = try await saveOfASelfFilledSignIn(native: false, takenAwayBy: removal)
    XCTAssertTrue(designB, "design B saves it")
    let native = try await saveOfASelfFilledSignIn(native: true, takenAwayBy: removal)
    XCTAssertFalse(native, "accepted miss 253; an engine wake as a microtask would save it")
  }

  /// See the test above: the accepted miss of a zero-delay page timer (and one already due) ahead of the wake.
  /// This pins the worst case, the stand-in's order (its wake is a 0 ms timer queued after the page's). On real
  /// engines with patch 0026 (one E2E run each) the engine's wake ran first and both were saved; Blink doesn't promise
  /// that order, so it stays an accepted possible miss.
  func testASelfFilledSignInTakenAwayByAZeroDelayTimerIsSavedByDesignBButIsTheNativePathsAcceptedMiss() async throws {
    for removal in ["setTimeout(function () { a.textContent = ''; }, 0);", "DUE"] {
      let designB = try await saveOfASelfFilledSignIn(native: false, takenAwayBy: removal)
      XCTAssertTrue(designB, "design B saves it (\(removal))")
      let native = try await saveOfASelfFilledSignIn(native: true, takenAwayBy: removal)
      XCTAssertFalse(native, "accepted miss 254 (\(removal)); an engine wake as a microtask would save it")
    }
  }

  /// Without the engine's flag (every WKWebView, and a CEF engine without 0026): design B as it was. `engineWake()` is a
  /// no-op and the watch keeps its page-wide observer.
  func testWithoutTheEnginesFlagEngineWakeDoesNothing() async throws {
    try await load("<div id='app'></div><div id='noise'></div>")
    let before = try await stats()
    XCTAssertEqual(before["native"] as? Bool, false)
    XCTAssertEqual(before["observing"] as? Bool, true, "design B's observer is attached")
    try await js("window.__dewFields.engineWake(); window.__dewFields.engineWake(); 0")
    let after = try await stats()
    XCTAssertEqual(after["engineWakes"] as? Int, 0, "not counted, nothing ticked")
    let built = try await js("window.__moBuilt") as? Int
    XCTAssertEqual(built, 1, "one observer: the shared watch, no type observer")
  }

  /// An idle frame on the native path builds no page-wide observer (only the login script's narrow `type` one, which a
  /// page churning spans never calls) and scans nothing; a sign-in drawn later is still found, by the engine's wake.
  func testTheNativePathDropsThePageWideObserverAndStillFindsALateSignIn() async throws {
    for order in [Scripts.passwords, .passwordsThenAutofill, .autofillThenPasswords] {
      try await load("<div id='app'></div><div id='noise'></div>", scripts: order, native: true)
      let idle = try await stats()
      XCTAssertEqual(idle["native"] as? Bool, true, "\(order)")
      XCTAssertEqual(idle["built"] as? Bool, false, "no page-wide observer built (\(order))")
      XCTAssertEqual(idle["observing"] as? Bool, false, "\(order)")
      XCTAssertGreaterThanOrEqual(idle["engineWakes"] as? Int ?? 0, 1, "the DOMContentLoaded wake (\(order))")
      let built = try await js("window.__moBuilt") as? Int
      XCTAssertEqual(built, 1, "only the type observer (\(order))")
      try await js("""
        window.__calls0 = window.__moCalls; window.__scans0 = window.__scans; window.__changes = 0;
        window.__noise = setInterval(function () {
          var n = document.getElementById('noise'); n.appendChild(document.createElement('span')); window.__changes++;
          if (n.childNodes.length > 20) n.textContent = '';
        }, 4); 0
        """)
      try await Task.sleep(for: .milliseconds(500))
      try await js("clearInterval(window.__noise); 0")
      let calls = try await js("window.__moCalls - window.__calls0") as? Int
      XCTAssertEqual(calls, 0, "a busy page without fields costs no observer call (\(order))")
      let scans = try await js("window.__scans - window.__scans0") as? Int
      XCTAssertEqual(scans, 0, "and no field scan (\(order))")
      XCTAssertNil(recorder.last("fields"))

      try await js("document.getElementById('app').innerHTML = \(Self.literal(Self.loginForm)); 0")
      try await until(timeout: 3) { self.recorder.last("fields") != nil }
      XCTAssertEqual(recorder.last("fields")?["hasPassword"] as? Bool, true, "\(order)")
      XCTAssertNil(recorder.last("focus"), "no interaction (\(order))")
    }
  }

  /// A password box added into a username-only form after load: found by the engine's wake (Blink's kReassociate).
  func testTheNativePathFindsAPasswordAddedIntoAnExistingForm() async throws {
    try await load("<form id='f' action='javascript:void(0)'><input id='u' name='username' \(Self.field)></form>", native: true)
    try await Task.sleep(for: .milliseconds(150))
    XCTAssertNil(recorder.last("fields"))
    try await js("""
      var p = document.createElement('input'); p.type = 'password'; p.id = 'p'; p.style.cssText = 'width:200px;height:20px';
      document.getElementById('f').appendChild(p); 0
      """)
    try await until(timeout: 3) { self.recorder.last("fields") != nil }
    XCTAssertEqual(recorder.last("fields")?["hasPassword"] as? Bool, true)
  }

  /// The two cases Blink's signal doesn't cover keep their narrow observers: a box made a password box is found at the
  /// flip itself (K1, no later change needed), and a hidden sign-in keeps the page-wide observer (K2) so it is found at
  /// the page's next change once shown, as in design B.
  func testTheNativePathFindsATypeFlipAtOnceAndALoginShownLater() async throws {
    try await load("""
      <form id="f" action="javascript:void(0)"><input id="u" name="username" \(Self.field)><input id="p" type="text" name="secret" \(Self.field)></form>
      """, native: true)
    try await Task.sleep(for: .milliseconds(150))
    XCTAssertNil(recorder.last("fields"))
    let before = try await stats()
    XCTAssertEqual(before["observing"] as? Bool, false, "no password box: no page-wide observer")
    try await js("document.getElementById('p').type = 'password'; 0")
    try await until(timeout: 1) { self.recorder.last("fields") != nil }

    try await load("<div id='box' style='display:none'>\(Self.loginForm)</div><div id='noise'></div>", native: true)
    XCTAssertNil(recorder.last("fields"), "a hidden sign-in isn't one yet")
    let hidden = try await stats()
    XCTAssertEqual(hidden["observing"] as? Bool, true, "a password box not watched keeps the page-wide observer")
    try await js("""
      document.getElementById('box').style.display = 'block';
      window.__noise = setInterval(function () { document.getElementById('noise').appendChild(document.createElement('i')); }, 100); 0
      """)
    try await until(timeout: 5) { self.recorder.last("fields") != nil }
    try await js("clearInterval(window.__noise); 0")
  }

  /// K1 watches each input box's own `type`, never the page with `subtree` (a subtree registration of any kind puts a
  /// transient registration on every node removed in the document). A box drawn after load and then made a password box
  /// is still found at the flip: the engine's wake for the added box has its `type` watched too.
  func testTheNativePathsTypeWatchIsPerBoxAndCoversABoxDrawnLater() async throws {
    try await load("<div id='app'></div><div id='noise'></div>", native: true)
    try await Task.sleep(for: .milliseconds(150))
    let atLoad = try await js("window.__attrSubtree") as? Int
    XCTAssertEqual(atLoad, 0, "no page-wide type observer")
    let form = "<form id='f' action='javascript:void(0)'><input id='u' name='username' \(Self.field)><input id='p' type='text' name='secret' \(Self.field)></form>"
    try await js("document.getElementById('app').innerHTML = \(Self.literal(form)); 0")
    try await Task.sleep(for: .milliseconds(150))
    XCTAssertNil(recorder.last("fields"), "no password box yet")
    let before = try await stats()
    XCTAssertEqual(before["observing"] as? Bool, false, "no password box: no page-wide observer")
    try await js("document.getElementById('p').type = 'password'; 0")
    try await until(timeout: 1) { self.recorder.last("fields") != nil }
    XCTAssertEqual(recorder.last("fields")?["hasPassword"] as? Bool, true)
    let after = try await js("window.__attrSubtree") as? Int
    XCTAssertEqual(after, 0, "still none")
  }

  /// K1's per-input type watch skips non-text controls (checkboxes, buttons) while still catching `hidden -> password`
  /// flips.
  func testTheNativePathsTypeWatchSkipsCheckboxesAndCoversHiddenFlips() async throws {
    try await load("""
      <form id="f" action="javascript:void(0)">
        <input id="cb" type="checkbox">
        <input id="u" name="username" \(Self.field)>
        <input id="h" type="hidden" name="secret" \(Self.field)>
      </form>
      """, native: true)
    try await Task.sleep(for: .milliseconds(150))
    XCTAssertNil(recorder.last("fields"))
    let observedCheckboxes = try await js("window.__observedCheckboxes") as? Int
    XCTAssertEqual(observedCheckboxes, 0, "K1 type watch skips non-text checkbox inputs")
    try await js("window.__moCalls0 = window.__moCalls; document.getElementById('cb').setAttribute('type', 'radio'); 0")
    try await Task.sleep(for: .milliseconds(50))
    let cbCalls = try await js("window.__moCalls - window.__moCalls0") as? Int
    XCTAssertEqual(cbCalls, 0, "mutating a skipped checkbox's type fires no K1 observer callback")
    try await js("var h = document.getElementById('h'); h.type = 'password'; 0")
    try await until(timeout: 1) { self.recorder.last("fields") != nil }
    XCTAssertEqual(recorder.last("fields")?["hasPassword"] as? Bool, true)
  }

  /// A form moved into a same-origin sub-frame is that frame's to watch: K1's record of the boxes it observes is the
  /// frame's own, so a box the top frame already observed, moved in and then made a password box, is still found at the
  /// flip (no later form change needed), as design B's page-wide observer finds it at the next change.
  func testTheNativePathsTypeWatchCoversABoxMovedInFromAnotherFrame() async throws {
    let form = "<form id='f' action='javascript:void(0)'><input id='u' name='username' \(Self.field)><input id='p' type='text' name='secret' \(Self.field)></form>"
    try await load("\(form)<iframe id='fr' style='width:400px;height:200px;border:0' srcdoc=\"<div id='m'></div>\"></iframe>", native: true)
    for _ in 0..<100 {
      if (try? await js("document.getElementById('fr').contentDocument && document.getElementById('fr').contentDocument.getElementById('m') ? 1 : 0") as? Int) == 1 { break }
      try await Task.sleep(for: .milliseconds(20))
    }
    try await Task.sleep(for: .milliseconds(150))
    try await js("document.getElementById('fr').contentDocument.getElementById('m').appendChild(document.getElementById('f')); 0")
    try await Task.sleep(for: .milliseconds(300))
    XCTAssertNil(recorder.last("fields"), "no password box yet")
    try await js("document.getElementById('fr').contentDocument.getElementById('p').type = 'password'; 0")
    try await until(timeout: 1) { self.recorder.all("fields").contains { !$0.isMainFrame } }
  }

  /// A watched sign-in keeps the page-wide observer, so taking the form away after typing is saved in the same turn; then
  /// nothing is watched and the observer lets go of the page.
  func testTheNativePathSavesAFormTakenAwayAfterTypingAtOnce() async throws {
    try await load("<div id='app'>\(Self.loginForm)</div><div id='noise'></div>", native: true)
    try await until { self.recorder.last("fields") != nil }
    let watching = try await stats()
    XCTAssertEqual(watching["observing"] as? Bool, true, "eager while a field is watched")
    try await js("""
      document.getElementById('noise').appendChild(document.createElement('i'));
      var u = document.getElementById('u'), p = document.getElementById('p'); p.focus();
      u.value = 'octo'; p.value = 'hunter2';
      window.__removedAt = performance.now(); document.getElementById('app').textContent = ''; 0
      """)
    try await until { self.recorder.last("submit") != nil }
    XCTAssertEqual(recorder.last("submit")?["username"] as? String, "octo")
    XCTAssertEqual(recorder.last("submit")?["password"] as? String, "hunter2")
    let delay = try await js("window.__posted.filter(function (m) { return m[1] === 'submit'; })[0][2] - window.__removedAt") as? Double
    XCTAssertLessThan(try XCTUnwrap(delay), 50, "saved in the same turn")
    try await Task.sleep(for: .milliseconds(50))
    let after = try await stats()
    XCTAssertEqual(after["observing"] as? Bool, false, "nothing watched, no password box: the observer lets go")
  }

  /// A sign-in the page's own DOMContentLoaded handler draws (Blink is silent until those handlers are done: the wake
  /// after them finds it), and one drawn late in a sub-frame (its own watch and wake).
  func testTheNativePathFindsALoginDrawnAtDOMContentLoadedAndInASubFrame() async throws {
    try await load("""
      <div id="app"></div>
      <script>document.addEventListener('DOMContentLoaded', function () { document.getElementById('app').innerHTML = \(Self.literal(Self.loginForm)); });</script>
      """, native: true)
    try await until(timeout: 3) { self.recorder.last("fields") != nil }
    XCTAssertEqual(recorder.last("fields")?["hasPassword"] as? Bool, true)

    try await load("<iframe id='fr' style='width:400px;height:200px;border:0' srcdoc=\"<div id='m'></div>\"></iframe>", native: true)
    for _ in 0..<100 {
      if (try? await js("document.getElementById('fr').contentDocument && document.getElementById('fr').contentDocument.getElementById('m') ? 1 : 0") as? Int) == 1 { break }
      try await Task.sleep(for: .milliseconds(20))
    }
    try await Task.sleep(for: .milliseconds(150))
    XCTAssertNil(recorder.last("fields"))
    let sub = try await js("JSON.stringify(document.getElementById('fr').contentWindow.__dewFields.stats())") as? String
    XCTAssertEqual(sub?.contains("\"native\":true"), true, "the sub-frame runs the native path: \(sub ?? "nil")")
    XCTAssertEqual(sub?.contains("\"built\":false"), true, "with no page-wide observer: \(sub ?? "nil")")
    try await js("document.getElementById('fr').contentDocument.getElementById('m').innerHTML = \(Self.literal(Self.loginForm)); 0")
    try await until(timeout: 3) { self.recorder.all("fields").contains { !$0.isMainFrame } }
  }

  // MARK: The shared detector

  private func evaluated() async throws -> [String] { try await js("window.__evaluated || []") as? [String] ?? [] }

  /// The login script alone (the address / card script off) and both in either order: one detector evaluation per
  /// frame, before the first script, one frozen `__dewFields` for both, and the login script finds its form each time.
  func testTheDetectorIsEvaluatedOnceAloneAndWithTheAddressScriptInEitherOrder() async throws {
    for (order, names) in [(Scripts.passwords, ["dew-fields", "dew-passwords"]),
                           (.passwordsThenAutofill, ["dew-fields", "dew-passwords", "dew-autofill"]),
                           (.autofillThenPasswords, ["dew-fields", "dew-autofill", "dew-passwords"])] {
      try await load(Self.loginForm, scripts: order)
      try await until { self.recorder.last("fields") != nil }
      XCTAssertEqual(recorder.last("fields")?["hasPassword"] as? Bool, true, "\(order)")
      let ran = try await evaluated()
      XCTAssertEqual(ran, names, "\(order)")
      let frozen = try await js("Object.isFrozen(window.__dewFields) && window.__dewFields.version === 1") as? Bool
      XCTAssertEqual(frozen, true, "\(order)")
      let hooks = try await js("[typeof window.__dewPasswords, typeof window.__dewAutofill].join(' ')") as? String
      XCTAssertEqual(hooks, order == .passwords ? "object undefined" : "object object", "\(order)")
      let built = try await js("window.__moBuilt") as? Int
      XCTAssertEqual(built, 1, "one shared watch (\(order))")
    }
  }

  /// The address / card script alone loads the detector itself and never speaks for the login script.
  func testTheAddressScriptAloneBringsTheDetectorAndNoLoginMessages() async throws {
    try await load(Self.loginForm, scripts: .autofill)
    let ran = try await evaluated()
    XCTAssertEqual(ran, ["dew-fields", "dew-autofill"])
    let hooks = try await js("[typeof window.__dewFields, typeof window.__dewPasswords, typeof window.__dewAutofill].join(' ')") as? String
    XCTAssertEqual(hooks, "object undefined object")
    try await Task.sleep(for: .milliseconds(200))
    XCTAssertTrue(recorder.messages.isEmpty, "no dew.passwords message without the login script")
  }

  /// The detector and the login script as one string (`PasswordsPageScript.source`) still work.
  func testTheLoginScriptAsOneScriptStillWorks() async throws {
    try await load(Self.loginForm, scripts: .passwordsAsOneScript)
    try await until { self.recorder.last("fields") != nil }
    XCTAssertEqual(recorder.last("fields")?["hasPassword"] as? Bool, true)
    let ran = try await evaluated()
    XCTAssertEqual(ran, ["one script"])
  }

  /// An address / card script that can't even start (a syntax error), before or after the login script, takes
  /// neither the detector nor the login script with it.
  func testABrokenAddressScriptDoesNotStopTheLoginScript() async throws {
    for order in [Scripts.passwordsThenAutofill, .autofillThenPasswords] {
      try await load(Self.loginForm, scripts: order, broken: [AutofillPageScript.scriptName])
      try await until { self.recorder.last("fields") != nil }
      XCTAssertEqual(recorder.last("fields")?["hasPassword"] as? Bool, true, "\(order)")
      let ran = try await evaluated()
      XCTAssertEqual(ran, ["dew-fields", "dew-passwords"], "the broken script ran nothing (\(order))")
      try await js("document.getElementById('p').focus(); 0")
      try await until { self.recorder.last("focus") != nil }
      XCTAssertEqual(recorder.last("focus")?["field"] as? String, "password", "\(order)")
    }
  }
}
