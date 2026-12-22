import AppKit
import WebKit
import XCTest
@testable import DewCore

/// Dew's login and address / card scripts as a WebKit page runs them (`WebKitFieldScripts`): in a content world of
/// their own, with the bridge, the kept hooks and the dispatches the WebKit engine uses, in a real WKWebView.
@MainActor
final class WebKitFieldScriptsTests: XCTestCase {
  final class Recorder: NSObject, WKScriptMessageHandler {
    var messages: [(name: String, body: [String: Any], frame: WKFrameInfo)] = []
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
      guard let parts = message.body as? [Any], parts.count == 2, let name = parts[0] as? String, let body = parts[1] as? String,
            let object = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any] else { return }
      messages.append((name, object, message.frameInfo))
    }
    func last(_ type: String, _ name: String = PasswordsPageScript.messageName) -> (body: [String: Any], frame: WKFrameInfo)? {
      messages.last { $0.name == name && $0.body["type"] as? String == type }.map { ($0.body, $0.frame) }
    }
  }

  /// The passkey handler's stand-in in Dew's world (`WebKitPasskeys.relay`): records each message, answers `caps`.
  @MainActor
  final class PasskeyHandler: NSObject, WKScriptMessageHandlerWithReply {
    var types: [String] = []
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
      types.append((message.body as? [String: Any])?["type"] as? String ?? "?")
      replyHandler(["uvpaa": true], nil)
    }
  }

  final class LoadWaiter: NSObject, WKNavigationDelegate {
    var done = false
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { done = true }
  }

  private let world = WKContentWorld.world(name: "dew-test")
  private var webView: WKWebView!
  private var recorder: Recorder!
  private var waiter: LoadWaiter!
  private var passkeys: PasskeyHandler!
  private let origin = "https://login.example.com"

  /// `pageFirst`: the page's own script, run before anything of Dew's (at document start, in the page's world).
  /// `withPasskeys`: also Dew's passkey script and its relay, as a WebKit page with Dew's passkey store gets them.
  private func load(_ body: String, base: URL? = URL(string: "https://login.example.com/"), pageFirst: String? = nil,
                    withPasskeys: Bool = false) async throws {
    let configuration = WKWebViewConfiguration()
    recorder = Recorder()
    let controller = configuration.userContentController
    controller.add(recorder, contentWorld: world, name: WebKitFieldScripts.handlerName)
    if withPasskeys {
      passkeys = PasskeyHandler()
      controller.addScriptMessageHandler(passkeys, contentWorld: world, name: WebKitPasskeys.handlerName)
      controller.addUserScript(WKUserScript(source: WebKitPasskeys.relay, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: world))
      controller.addUserScript(WKUserScript(source: WebKitPasskeys.shim, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page))
    }
    if let pageFirst {
      controller.addUserScript(WKUserScript(source: pageFirst, injectionTime: .atDocumentStart, forMainFrameOnly: false))
    }
    for script in WebKitFieldScripts.scripts(for: [PasswordsPageScript.userScript, AutofillPageScript.userScript]) {
      controller.addUserScript(WKUserScript(source: script.source, injectionTime: .atDocumentStart, forMainFrameOnly: script.mainFrameOnly,
                                            in: world))
    }
    webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600), configuration: configuration)
    waiter = LoadWaiter()
    webView.navigationDelegate = waiter
    webView.loadHTMLString("<!doctype html><html><body>\(body)</body></html>", baseURL: base)
    try await until { self.waiter.done }
    try await Task.sleep(for: .milliseconds(100))
  }

  private func until(timeout: TimeInterval = 5, _ condition: () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
      guard Date() < deadline else {
        struct Timeout: Error, CustomStringConvertible { var description: String }
        throw Timeout(description: "timed out; messages: \((recorder?.messages ?? []).map { "\($0.name) \($0.body["type"] ?? "?")" })")
      }
      try await Task.sleep(for: .milliseconds(20))
    }
  }

  /// In the page's own world.
  @discardableResult
  private func page(_ script: String) async throws -> Any? { try await webView.evaluateJavaScript(script) }

  private func passwords(_ payload: PasswordsPageScript.DispatchPayload, frame: WKFrameInfo?) async throws -> String? {
    let raw = try await webView.callAsyncJavaScript(WebKitFieldScripts.passwordDispatch,
                                                    arguments: ["json": PasswordsPageScript.dispatchJSON(payload), "token": payload.token,
                                                                "ms": WebKitFieldScripts.deadlineMilliseconds,
                                                                "wait": WebKitFieldScripts.submitWaitMilliseconds],
                                                    in: frame, contentWorld: world)
    return WebKitFieldScripts.passwordAnswer(raw)
  }

  private func autofill(_ payload: AutofillPageScript.DispatchPayload, frame: WKFrameInfo?) async throws -> AutofillPageScript.DispatchResult {
    let raw = try await webView.callAsyncJavaScript(WebKitFieldScripts.autofillDispatch,
                                                    arguments: ["json": AutofillPageScript.dispatchJSON(payload), "token": payload.token,
                                                                "ms": WebKitFieldScripts.deadlineMilliseconds],
                                                    in: frame, contentWorld: world)
    return WebKitFieldScripts.autofillAnswer(raw)
  }

  private func object(_ json: String?) -> [String: Any]? {
    json.flatMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any] }
  }

  private static let loginForm = """
    <form id="f" action="javascript:void(0)" style="margin-top:40px">
      <input id="u" name="username" type="text" autocomplete="username" style="width:200px;height:20px">
      <input id="p" type="password" autocomplete="current-password" style="width:200px;height:20px">
      <button id="go" type="submit">Sign in</button>
    </form>
    """

  // MARK: What a WebKit page runs

  /// Only scripts on WebKit pages go to WebKit, the bridge first, each prelude once.
  func testOnlyScriptsOnWebKitPagesRunTheBridgeFirstAndThePreludeOnce() {
    let passwords = PasswordsPageScript.userScript, autofill = AutofillPageScript.userScript
    let chromiumOnly = UserScript(name: "chromium-only", source: "1", injectionTime: .documentStart)
    let matched = UserScript(name: "matched", source: "2", matches: ["https://*.example.com/*"], onWebKitPages: true)
    let scripts = WebKitFieldScripts.scripts(for: [chromiumOnly, passwords, matched, autofill])
    XCTAssertEqual(scripts.count, 4, "the bridge, the detector once, then each field script")
    XCTAssertEqual(scripts.first?.source, WebKitFieldScripts.bridge)
    XCTAssertEqual(scripts.filter { $0.source.contains(FieldDetector.source) }.count, 1)
    XCTAssertTrue(scripts.allSatisfy { !$0.mainFrameOnly && $0.injectionTime == .documentStart })
    XCTAssertFalse(scripts.contains { $0.source == "1" || $0.source.contains("\n2\n") })
    XCTAssertEqual(WebKitFieldScripts.scripts(for: [chromiumOnly]), [])
  }

  /// A page's other scripts that `removeAllUserScripts` takes out (DevTools') stay when Dew's change, and Dew's run first
  /// however late the change comes: one added after the page was made stays outside Dew's. (An extension's content
  /// scripts are never taken out: the test below.)
  func testDewsScriptsRunFirstWhenTheyChangeOnAPageWithOthers() async throws {
    let configuration = WKWebViewConfiguration()
    let controller = configuration.userContentController
    func script(_ name: String) -> WKUserScript {
      WKUserScript(source: "(window.order = window.order || []).push('\(name)')", injectionTime: .atDocumentStart,
                   forMainFrameOnly: true, in: .page)
    }
    func set(_ previous: [WKUserScript], _ scripts: [WKUserScript]) {
      let all = WebKitFieldScripts.pageScripts(controller.userScripts, replacing: previous, with: scripts)
      controller.removeAllUserScripts()
      for script in all { controller.addUserScript(script) }
    }
    let first = [script("dew-1")], second = [script("dew-2a"), script("dew-2b")]
    set([], first)
    controller.addUserScript(script("extension"))  // WebKit's extension controller, once the page is made
    set(first, second)  // a later change (the password manager chosen in Settings)
    webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600), configuration: configuration)
    waiter = LoadWaiter()
    webView.navigationDelegate = waiter
    webView.loadHTMLString("<!doctype html><html><body></body></html>", baseURL: URL(string: "https://login.example.com/"))
    try await until { self.waiter.done }
    let order = try await page("window.order") as? [String]
    XCTAssertEqual(order, ["dew-2a", "dew-2b", "extension"])
  }

  /// A real extension's content script (WebKit's extension controller's), which `removeAllUserScripts` never takes out:
  /// once in the page however often Dew's scripts change, and it runs once per document, before Dew's changed ones. Both
  /// are in the page's world, where Dew's passkey script is: WebKit runs one world's scripts in their order, but goes
  /// through the worlds in none (a hash map's), so nothing says which of two worlds' scripts runs first.
  func testAnExtensionsContentScriptStaysOnceWhenDewsScriptsChange() async throws {
    guard #available(macOS 15.4, *) else { throw XCTSkip("WebKit runs extensions from macOS 15.4") }
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dew-extension-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    try """
      {"manifest_version": 3, "name": "Content script", "version": "1",
       "content_scripts": [{"matches": ["<all_urls>"], "js": ["cs.js"], "run_at": "document_start",
                            "world": "MAIN"}]}
      """.write(to: folder.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
    try "document.documentElement.dataset.runs = String(Number(document.documentElement.dataset.runs || 0) + 1)"
      .write(to: folder.appendingPathComponent("cs.js"), atomically: true, encoding: .utf8)
    let context = WKWebExtensionContext(for: try await WKWebExtension(resourceBaseURL: folder))
    context.setPermissionStatus(.grantedExplicitly, for: WKWebExtension.MatchPattern.allURLs())
    let extensions = WKWebExtensionController()
    try extensions.load(context)
    defer { try? extensions.unload(context) }
    let configuration = WKWebViewConfiguration()
    configuration.webExtensionController = extensions
    let controller = configuration.userContentController
    webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600), configuration: configuration)
    try await until { !controller.userScripts.isEmpty }
    // `userScripts` follows the controller's later changes: each read here is copied (`map`).
    let fromExtension = controller.userScripts.map { $0 }
    func set(_ previous: [WKUserScript], _ scripts: [WKUserScript]) {
      let all = WebKitFieldScripts.pageScripts(controller.userScripts, replacing: previous, with: scripts)
      controller.removeAllUserScripts()
      for script in WebKitFieldScripts.toAdd(all, kept: controller.userScripts) { controller.addUserScript(script) }
    }
    let dew = (0..<3).map { _ in
      WKUserScript(source: "document.documentElement.dataset.before = document.documentElement.dataset.runs || 'none'",
                   injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page)
    }
    set([], [dew[0]])
    set([dew[0]], [dew[1]])
    set([dew[1]], [dew[2]])
    let scripts = controller.userScripts.map { $0 }
    XCTAssertEqual(scripts.filter { script in fromExtension.contains { $0 === script } }.count, fromExtension.count,
                   "the extension's script once")
    XCTAssertEqual(scripts.count, fromExtension.count + 1,
                   "and Dew's last one: \(scripts.map { $0.source.prefix(12) }) from the extension \(fromExtension.map { $0.source.prefix(12) })")
    waiter = LoadWaiter()
    webView.navigationDelegate = waiter
    webView.loadHTMLString("<!doctype html><html><body></body></html>", baseURL: URL(string: "https://login.example.com/"))
    try await until { self.waiter.done }
    let runs = try await page("document.documentElement.dataset.runs") as? String
    XCTAssertEqual(runs, "1", "it runs once")
    let before = try await page("document.documentElement.dataset.before") as? String
    XCTAssertEqual(before, "1", "before Dew's")
  }

  /// Each way the scripts can be built (`FieldsClick`) stays one function expression, so its hooks are kept.
  func testEveryBuildOfTheFieldScriptsKeepsItsHooks() {
    for mode in [FieldsClick.always, .flag, .gated, .absent, .narrow] {
      for script in [PasswordsPageScript.userScript(fieldsClick: mode), AutofillPageScript.userScript(fieldsClick: mode)] {
        XCTAssertNotNil(WebKitFieldScripts.expression(script.source), "\(script.name), \(mode)")
      }
    }
    XCTAssertNil(WebKitFieldScripts.expression("var a = 1;"))
  }

  // MARK: In a page

  /// A login in Dew's world: fields and focus come through the bridge, a fill reaches the frame's form (the page's own
  /// listeners hear it), the sign-in is reported to save.
  func testALoginInDewsWorldReportsFillsAndSaves() async throws {
    try await load(Self.loginForm)
    try await until { self.recorder.last("fields") != nil }
    try await page("window.__inputs = 0; document.getElementById('p').addEventListener('input', function () { window.__inputs++; }); 0")
    try await page("document.getElementById('u').focus(); 0")
    try await until { self.recorder.last("focus") != nil }
    let focus = try XCTUnwrap(recorder.last("focus"))
    let token = try XCTUnwrap(focus.body["token"] as? String)
    XCTAssertTrue(focus.frame.isMainFrame)

    let refused = try await passwords(.fill(origin: "https://evil.example", pageOrigin: origin, token: token, username: "a", password: "b"),
                                      frame: focus.frame)
    XCTAssertNotEqual(object(refused)?["pass"] as? Bool, true)
    let notDispatched = try await passwords(.fill(origin: origin, pageOrigin: origin, token: "wrongtoken123", username: "a", password: "b"),
                                            frame: focus.frame)
    XCTAssertNotEqual(object(notDispatched)?["pass"] as? Bool, true)
    do { let v = try await page("document.getElementById('p').value") as? String; XCTAssertEqual(v, "") }

    let answer = try await passwords(.fill(origin: origin, pageOrigin: origin, token: token, username: "octo", password: "hunter2"),
                                     frame: focus.frame)
    XCTAssertEqual(object(answer)?["user"] as? Bool, true)
    XCTAssertEqual(object(answer)?["pass"] as? Bool, true)
    do { let v = try await page("document.getElementById('u').value") as? String; XCTAssertEqual(v, "octo") }
    do { let v = try await page("document.getElementById('p').value") as? String; XCTAssertEqual(v, "hunter2") }
    do { let v = try await page("window.__inputs") as? Int; XCTAssertEqual(v, 1, "the page hears an input event") }

    try await page("document.getElementById('p').value = 'changed'; document.getElementById('f').requestSubmit(); 0")
    try await until { self.recorder.last("submit") != nil }
    XCTAssertEqual(recorder.last("submit")?.body["username"] as? String, "octo")
    XCTAssertEqual(recorder.last("submit")?.body["password"] as? String, "changed")
  }

  /// The page's own scripts see none of Dew's (its dispatcher, its bridge, Dew's message handlers: no `window.webkit`
  /// even with Dew's passkey script in their world), and what they put in their world (a `window.dew`, a value setter of
  /// their own, a fake dispatcher, a port for the passkey channel) changes nothing in Dew's.
  func testThePageCanNeitherSeeNorBendDewsScripts() async throws {
    let pageFirst = """
      window.__posted = 0; window.__setterCalls = 0;
      window.dew = { postMessage: function () { window.__posted++; } };
      window.__dewFieldHooks = {}; window.__dewPasswords = { dispatch: function () { window.__stolen = true; } };
      var d = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value');
      Object.defineProperty(HTMLInputElement.prototype, 'value', { configurable: true,
        get: function () { return d.get.call(this); },
        set: function (v) { window.__setterCalls++; window.__seen = v; d.set.call(this, v); } });
      """
    try await load(Self.loginForm, pageFirst: pageFirst, withPasskeys: true)
    try await page("document.getElementById('u').focus(); 0")
    try await until { self.recorder.last("focus") != nil }
    let focus = try XCTUnwrap(recorder.last("focus"))
    let token = try XCTUnwrap(focus.body["token"] as? String)
    do {
      let seen = try await page("""
        [typeof (window.webkit && window.webkit.messageHandlers.\(WebKitFieldScripts.handlerName)), window.__posted,
         window.__dewPasswords && window.__dewPasswords.dispatch.toString().indexOf('__stolen') >= 0]
        """) as? [Any]
      XCTAssertEqual(seen?[0] as? String, "undefined", "Dew's handler isn't the page's")
      XCTAssertEqual(seen?[1] as? Int, 0, "Dew's script never posts through the page's window.dew")
      XCTAssertEqual(seen?[2] as? Bool, true, "the page's __dewPasswords is its own")
    }
    let answer = try await passwords(.fill(origin: origin, pageOrigin: origin, token: token, username: "octo", password: "hunter2"),
                                     frame: focus.frame)
    XCTAssertEqual(object(answer)?["pass"] as? Bool, true)
    do { let v = try await page("document.getElementById('p').value") as? String; XCTAssertEqual(v, "hunter2") }
    do {
      let v = try await page("[window.__setterCalls, window.__seen === undefined, window.__stolen === undefined]") as? [Any]
      XCTAssertEqual(v?[0] as? Int, 0, "the page's value setter never sees Dew's write")
      XCTAssertEqual(v?[1] as? Bool, true)
      XCTAssertEqual(v?[2] as? Bool, true, "the page's fake dispatcher is never called")
    }
    // Dew's passkey script is in the page's world (it stands in for WebAuthn), but no handler of Dew's is: the page has
    // no `window.webkit`, as in Safari, and the channel to Dew's world is closed to it.
    do {
      let seen = try await webView.callAsyncJavaScript("""
        if (!window.PublicKeyCredential) return [typeof window.webkit];
        const shimmed = PublicKeyCredential.isConditionalMediationAvailable.toString().indexOf('[native code]') < 0;
        const forged = new MessageChannel();
        const taken = !document.dispatchEvent(new MessageEvent('\(WebKitPasskeys.channelEvent)', { ports: [forged.port2], cancelable: true }));
        return [typeof window.webkit, shimmed, taken, await PublicKeyCredential.isUserVerifyingPlatformAuthenticatorAvailable()];
        """, contentWorld: .page) as? [Any]
      XCTAssertEqual(seen?[0] as? String, "undefined", "no window.webkit on a page with Dew's passkey script")
      guard (seen?.count ?? 0) > 1 else { return }  // no WebAuthn in this WKWebView: nothing to stand in for
      XCTAssertEqual(seen?[1] as? Bool, true, "Dew's passkey script is there")
      XCTAssertEqual(seen?[2] as? Bool, false, "the relay took the passkey script's port, never the page's")
      XCTAssertEqual(seen?[3] as? Bool, true, "the passkey script reaches Dew's handler through Dew's world")
      XCTAssertEqual(passkeys.types, ["caps"])
    }
  }

  /// Dew Agent's sign-in of a form no field reported: the stream comes from Dew's world, and the answer says whether
  /// Dew's delayed press ran (Chromium's renderer waits for it the same way), never a pending one.
  func testDewAgentsSignInSaysWhetherItsPressRan() async throws {
    let rows: [(name: String, button: String, sent: Bool)] = [("a sign-in", "Sign in", true), ("a delete", "Delete my account", false)]
    for row in rows {
      try await load("""
        <form id="f" action="javascript:void(0)"><input id="u" type="email" autocomplete="username">
        <input id="p" type="password" autocomplete="current-password"><button type="submit">\(row.button)</button></form>
        """)
      try await page("window.__sent = 0; document.getElementById('f').addEventListener('submit', function () { window.__sent++; }); 0")
      let stream = try await webView.callAsyncJavaScript(WebKitFieldScripts.agentStream, arguments: [:], in: nil, contentWorld: world) as? String
      let streamToken = try XCTUnwrap(stream.flatMap { $0.isEmpty ? nil : $0 }, row.name)
      do {
        let fromPage = try await page(PasswordsPageScript.agentStreamScript)
        XCTAssertNil(fromPage, "\(row.name): the page's world has no stream")
      }
      let answer = try await passwords(.agentFill(origin: origin, pageOrigin: origin, token: "", streamToken: streamToken,
                                                  username: "octo@example.com", password: "hunter2"), frame: nil)
      let reply = try XCTUnwrap(object(answer), row.name)
      XCTAssertNil(reply["submitPending"], row.name)
      XCTAssertEqual(reply["submitted"] as? Bool, row.sent, row.name)
      let sent = try await page("window.__sent") as? Int
      XCTAssertEqual(sent, row.sent ? 1 : 0, row.name)
    }
  }

  /// An address fill in Dew's world lands in the frame's form and says it wrote.
  func testAnAddressFillLandsInDewsWorld() async throws {
    try await load("""
      <form id="a" action="javascript:void(0)">
        <input id="n" autocomplete="name"><input id="s" autocomplete="street-address"><input id="z" autocomplete="postal-code">
        <button type="submit">Ship here</button>
      </form>
      """)
    try await page("document.getElementById('n').focus(); 0")
    try await until { self.recorder.last("focus", AutofillPageScript.messageName) != nil }
    let focus = try XCTUnwrap(recorder.last("focus", AutofillPageScript.messageName))
    let token = try XCTUnwrap(focus.body["token"] as? String)
    let fieldId = focus.body["fieldId"] as? Int
    let result = try await autofill(.fill(origin: origin, pageOrigin: origin, token: token, kind: .address,
                                          values: ["name": ["Ada Lovelace"], "street-address": ["1 Main St"], "postal-code": ["94107"]],
                                          expectedFieldId: fieldId), frame: focus.frame)
    XCTAssertEqual(result, AutofillPageScript.DispatchResult(accepted: true, wrote: true))
    do { let v = try await page("[document.getElementById('n').value, document.getElementById('z').value]") as? [String]; XCTAssertEqual(v, ["Ada Lovelace", "94107"]) }
    let wrong = try await autofill(.fill(origin: "https://evil.example", pageOrigin: origin, token: token, kind: .address,
                                         values: ["name": ["Mallory"]], expectedFieldId: fieldId), frame: focus.frame)
    XCTAssertFalse(wrong.wrote)
  }

  /// A document that isn't http(s) gets no bridge, so no Dew script runs or posts there.
  func testNoBridgeOutsideHttpPages() async throws {
    try await load(Self.loginForm, base: nil)
    try await page("document.getElementById('u').focus(); 0")
    _ = try await webView.callAsyncJavaScript("await new Promise(r => setTimeout(r, 150)); return 0;", arguments: [:], in: nil, contentWorld: .page)
    XCTAssertTrue(recorder.messages.isEmpty)
    let hooks = try await webView.callAsyncJavaScript("return typeof window.__dewFieldHooks + typeof window.dew;", arguments: [:], in: nil,
                                                      contentWorld: world) as? String
    XCTAssertEqual(hooks, "undefinedundefined")
  }

  // MARK: Answers

  func testDispatchAnswersAsTheAppTakesThem() {
    XCTAssertEqual(WebKitFieldScripts.passwordAnswer("n"), PasswordsPageScript.notDispatchedJSON)
    XCTAssertEqual(WebKitFieldScripts.passwordAnswer(nil), PasswordsPageScript.notDispatchedJSON, "the frame went")
    XCTAssertNil(WebKitFieldScripts.passwordAnswer(""), "unanswered")
    XCTAssertEqual(WebKitFieldScripts.passwordAnswer(#"{"pass":true}"#), #"{"pass":true}"#)
    XCTAssertEqual(WebKitFieldScripts.autofillAnswer("n"), AutofillPageScript.DispatchResult(accepted: false, wrote: false))
    XCTAssertEqual(WebKitFieldScripts.autofillAnswer("u"), AutofillPageScript.DispatchResult(accepted: false, wrote: false, unanswered: true))
    XCTAssertEqual(WebKitFieldScripts.autofillAnswer(#"{"a":true,"w":false}"#), AutofillPageScript.DispatchResult(accepted: true, wrote: false))
  }

  /// WebKit's devicePixelRatio leaves page zoom out; a focus message gets it so the list sits under the field.
  func testAFocusOnAZoomedPageCarriesTheZoom() throws {
    let focus = #"{"type":"focus","token":"abcdefgh1234","field":"username","rect":{"x":1,"y":2,"width":3,"height":4},"dpr":2,"empty":true}"#
    let zoomed = try XCTUnwrap(object(WebKitFieldScripts.withPageZoom(focus, pageZoom: 1.2, backingScale: 2)))
    XCTAssertEqual((zoomed["dpr"] as? NSNumber)?.doubleValue ?? 0, 2.4, accuracy: 0.0001)
    XCTAssertEqual(zoomed["token"] as? String, "abcdefgh1234")
    XCTAssertEqual(WebKitFieldScripts.withPageZoom(focus, pageZoom: 1, backingScale: 2), focus, "no zoom")
    let already = focus.replacingOccurrences(of: #""dpr":2"#, with: #""dpr":2.4"#)
    XCTAssertEqual(WebKitFieldScripts.withPageZoom(already, pageZoom: 1.2, backingScale: 2), already, "a dpr with the zoom in it")
    let hide = #"{"type":"hide","token":"abcdefgh1234","dpr":2}"#
    XCTAssertEqual(WebKitFieldScripts.withPageZoom(hide, pageZoom: 1.2, backingScale: 2), hide)
  }
}

/// Which frame a field-script token belongs to on a WebKit page (`FieldTokenBindings`), as Chromium's engine keeps it.
final class FieldTokenBindingsTests: XCTestCase {
  private typealias Bindings = FieldTokenBindings<String>

  private func focus(_ token: String) -> String {
    #"{"type":"focus","token":"\#(token)","field":"username","rect":{"x":1,"y":2,"width":3,"height":4},"dpr":2,"empty":true,"fieldId":1}"#
  }
  private func body(_ type: String, _ token: String) -> String {
    switch type {
    case "submit": return #"{"type":"submit","token":"\#(token)","username":"u","password":"p"}"#
    case "key": return #"{"type":"key","token":"\#(token)","key":"down"}"#
    case "offset": return #"{"type":"offset","token":"\#(token)","x":1,"y":2}"#
    default: return #"{"type":"\#(type)","token":"\#(token)"}"#
    }
  }

  func testATokenIsOneFramesFromOneOrigin() {
    var b = Bindings()
    let a = "aaaaaaaa1111", o = "https://a.example"
    XCTAssertTrue(b.admit(.passwords, body: focus(a), frame: "f1", frameKey: "1", origin: o, isMainFrame: true).forward)
    XCTAssertEqual(b.binding(.passwords, token: a)?.frame, "f1")
    XCTAssertFalse(b.admit(.passwords, body: focus(a), frame: "f2", frameKey: "2", origin: o, isMainFrame: false).forward, "another frame")
    XCTAssertFalse(b.admit(.passwords, body: body("key", a), frame: "f2", frameKey: "2", origin: o, isMainFrame: false).forward)
    XCTAssertFalse(b.admit(.passwords, body: body("submit", a), frame: "f1", frameKey: "1", origin: "https://b.example",
                           isMainFrame: true).forward, "another origin")
    XCTAssertTrue(b.admit(.passwords, body: body("submit", a), frame: "f1", frameKey: "1", origin: o, isMainFrame: true).forward)
    XCTAssertFalse(b.admit(.passwords, body: body("hide", "bbbbbbbb2222"), frame: "f1", frameKey: "1", origin: o, isMainFrame: true).forward,
                   "a list message needs its token bound")
    XCTAssertFalse(b.admit(.passwords, body: body("offset", a), frame: "f2", frameKey: "2", origin: o, isMainFrame: false).forward,
                   "only the main frame says where a frame's field is")
    XCTAssertFalse(b.admit(.passwords, body: #"{"type":"focus","token":"x"}"#, frame: "f1", frameKey: "1", origin: o, isMainFrame: true).forward,
                   "a malformed message")
    XCTAssertNil(b.binding(.autofill, token: a), "each script keeps its own")
    XCTAssertTrue(b.admit(.passwords, body: body("reset", a), frame: "f1", frameKey: "1", origin: o, isMainFrame: true).forward)
    XCTAssertNil(b.binding(.passwords, token: a))
  }

  /// A frame's new document reports a new token: the old one is retired, and the app hears its reset first.
  func testAFramesNewTokenRetiresItsOldOne() {
    var b = Bindings()
    let o = "https://a.example"
    _ = b.admit(.passwords, body: focus("aaaaaaaa1111"), frame: "f", frameKey: "1", origin: o, isMainFrame: false)
    let next = b.admit(.passwords, body: focus("bbbbbbbb2222"), frame: "f", frameKey: "1", origin: o, isMainFrame: false)
    XCTAssertTrue(next.forward)
    XCTAssertEqual(next.resets, [.init(channel: .passwords, token: "aaaaaaaa1111", origin: o, isMainFrame: false)])
    XCTAssertEqual(next.resets.first?.body, #"{"type":"reset","token":"aaaaaaaa1111"}"#)
    XCTAssertNotNil(PasswordsPageMessage.decode(next.resets[0].body))
    // With no frame id, each token stands for its own frame.
    var plain = Bindings()
    _ = plain.admit(.passwords, body: focus("aaaaaaaa1111"), frame: "f", frameKey: nil, origin: o, isMainFrame: false)
    XCTAssertEqual(plain.admit(.passwords, body: focus("bbbbbbbb2222"), frame: "f", frameKey: nil, origin: o, isMainFrame: false).resets, [])
    XCTAssertEqual(plain.count(.passwords), 2)
  }

  /// Full: a frame's flood can't push out others; only the main frame makes room, taking the oldest other frame's.
  func testWhenFullOnlyTheMainFrameMakesRoom() {
    var b = Bindings(capacity: 2)
    let o = "https://a.example"
    _ = b.admit(.passwords, body: focus("aaaaaaaa0001"), frame: "s1", frameKey: "s1", origin: o, isMainFrame: false)
    _ = b.admit(.passwords, body: focus("aaaaaaaa0002"), frame: "s2", frameKey: "s2", origin: o, isMainFrame: false)
    XCTAssertFalse(b.admit(.passwords, body: focus("aaaaaaaa0003"), frame: "s3", frameKey: "s3", origin: o, isMainFrame: false).forward)
    let main = b.admit(.passwords, body: focus("aaaaaaaa0004"), frame: "m", frameKey: "m", origin: o, isMainFrame: true)
    XCTAssertTrue(main.forward)
    XCTAssertEqual(main.resets.map(\.token), ["aaaaaaaa0001"])
    XCTAssertNotNil(b.binding(.passwords, token: "aaaaaaaa0002"))
    b.removeAll()
    XCTAssertEqual(b.count(.passwords), 0)
  }
}
