import AppKit
import WebKit
import XCTest
@testable import DewCore

/// Runs the login-form content script in a real DOM (a WKWebView with a `window.dew` shim standing in for the CEF
/// bridge) to check the messages it posts and the fills it accepts. No network: pages are HTML strings with an
/// https base URL.
@MainActor
final class PasswordsPageScriptDOMTests: XCTestCase {
  @MainActor
  final class Recorder {
    var messages: [(body: [String: Any], isMainFrame: Bool)] = []
    /// Reporting frame by its token, matching CEF's exact-frame private IPC (never relaying via `postMessage`).
    var frames: [String: WKFrameInfo] = [:]
    let waiters = DOMWaiters()

    func receive(_ message: WKScriptMessage) {
      guard let envelope = message.body as? [String: Any], envelope["name"] as? String == PasswordsPageScript.messageName,
            let body = envelope["body"] as? String,
            let object = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any] else { return }
      messages.append((object, message.frameInfo.isMainFrame))
      if let token = object["token"] as? String, !token.isEmpty {
        if object["type"] as? String == "reset" {
          frames[token] = nil
        } else if frames[token] == nil {
          frames[token] = message.frameInfo
        }
      }
      waiters.notify()
    }
    func last(_ type: String) -> [String: Any]? { messages.last { $0.body["type"] as? String == type }?.body }
    func all(_ type: String) -> [(body: [String: Any], isMainFrame: Bool)] { messages.filter { $0.body["type"] as? String == type } }
  }

  private nonisolated static let pool = DOMTestWebViewPool.shared
  private static let viewFrame = CGRect(x: 0, y: 0, width: 800, height: 600)
  private static let baseURL = URL(string: "https://login.example.com/")!

  private var host: DOMTestWebView?
  private var webView: WKWebView! { host?.webView }
  private var recorder: Recorder!

  override func tearDown() async throws {
    if let host {
      Self.pool.checkin(host)
      self.host = nil
    }
    recorder = nil
  }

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
  enum Scripts: Sendable { case passwords, suggestingPasswords, autofill, passwordsThenAutofill, autofillThenPasswords, passwordsAsOneScript }

  private static func scriptSources(scripts: Scripts, broken: Set<String>, native: Bool) -> [String] {
    var sources = [Self.shim]
    if native { sources.append(PageScriptInjection.nativeFormSignalStandIn) }
    let passwords = PasswordsPageScript.userScript, autofill = AutofillPageScript.userScript
    let userScripts: [UserScript] = switch scripts {
    case .passwords, .passwordsAsOneScript: [passwords]
    case .suggestingPasswords: [PasswordsPageScript.userScript(suggestsPasswords: true)]
    case .autofill: [autofill]
    case .passwordsThenAutofill: [passwords, autofill]
    case .autofillThenPasswords: [autofill, passwords]
    }
    if scripts == .passwordsAsOneScript {
      sources.append("(window.__evaluated = window.__evaluated || []).push('one script');\n" + PasswordsPageScript.source)
    } else {
      sources += PageScriptInjection.evaluations(userScripts, broken: broken).map {
        "(window.__evaluated = window.__evaluated || []).push('\($0.name)');\n" + $0.source
      }
    }
    return sources
  }

  private static func withLoadedPage<T>(_ body: String, scripts: Scripts = .passwords, broken: Set<String> = [], native: Bool = false,
                                        doctype: Bool = true, _ run: (DOMTestWebView, Recorder) async throws -> T) async throws -> T {
    let sources = Self.scriptSources(scripts: scripts, broken: broken, native: native)
    return try await Self.pool.withView(frame: Self.viewFrame, preferredSources: sources) { view in
      let recorder = Recorder()
      try await view.load(html: "\(doctype ? "<!doctype html>" : "")<html><body>\(body)</body></html>",
                          baseURL: Self.baseURL,
                          frame: Self.viewFrame,
                          sources: sources,
                          receiver: { recorder.receive($0) })
      return try await run(view, recorder)
    }
  }

  @MainActor
  private final class PageSession {
    let view: DOMTestWebView
    let recorder: Recorder
    var webView: WKWebView { view.webView }

    init(view: DOMTestWebView, recorder: Recorder) {
      self.view = view
      self.recorder = recorder
    }

    func until(timeout: TimeInterval = 5, _ condition: @escaping @MainActor () -> Bool) async throws {
      try await recorder.waiters.wait(timeout: timeout, describeTimeout: { [weak self] in
        "timed out; messages: \((self?.recorder.messages ?? []).map { "\($0.body["type"] ?? "?")\($0.isMainFrame ? "" : "(sub)")" })"
      }, condition)
    }

    @discardableResult
    func js(_ script: String) async throws -> Any? {
      try await view.evalJS(script)
    }

    func evaluated() async throws -> [String] {
      try await js("window.__evaluated || []") as? [String] ?? []
    }

    func dispatch(_ payload: PasswordsPageScript.DispatchPayload) async throws {
      if !payload.token.isEmpty, let frame = recorder.frames[payload.token] {
        _ = try await view.evalJS(PasswordsPageScript.dispatchScript(payload) + " 0", in: frame)
        try await view.flushMessages(in: frame)
      } else {
        try await js(PasswordsPageScript.dispatchScript(payload) + " 0")
        try await view.flushMessages()
      }
    }
  }

  private static func scenario(
    _ body: String,
    scripts: Scripts = .passwords,
    broken: Set<String> = [],
    native: Bool = false,
    doctype: Bool = true,
    _ work: @escaping @MainActor @Sendable (PageSession) async throws -> Void
  ) -> @MainActor @Sendable () async throws -> Void {
    {
      try await Self.withLoadedPage(body, scripts: scripts, broken: broken, native: native, doctype: doctype) { view, rec in
        try await work(PageSession(view: view, recorder: rec))
      }
    }
  }

  /// `broken`: these scripts' own sources are replaced by a syntax error (`PageScriptInjection`). Each evaluation also
  /// notes its name in `window.__evaluated` first. `native`: the page runs patch 0026's native path, its engine
  /// played by `PageScriptInjection.nativeFormSignalStandIn`.
  private func load(_ body: String, scripts: Scripts = .passwords, broken: Set<String> = [], native: Bool = false,
                    doctype: Bool = true) async throws {
    let sources = Self.scriptSources(scripts: scripts, broken: broken, native: native)
    if let existing = host, (!existing.isHealthy || existing.usedInWindow) {
      Self.pool.checkin(existing)
      host = nil
    }
    if host == nil {
      host = await Self.pool.checkout(frame: Self.viewFrame, preferredSources: sources)
    }
    let recorder = Recorder()
    self.recorder = recorder
    try await host!.load(html: "\(doctype ? "<!doctype html>" : "")<html><body>\(body)</body></html>",
                         baseURL: Self.baseURL,
                         frame: Self.viewFrame,
                         sources: sources,
                         receiver: { recorder.receive($0) })
  }

  private func until(timeout: TimeInterval = 5, _ condition: @escaping @MainActor () -> Bool) async throws {
    try await recorder.waiters.wait(timeout: timeout, describeTimeout: {
      "timed out; messages: \((self.recorder?.messages ?? []).map { "\($0.body["type"] ?? "?")\($0.isMainFrame ? "" : "(sub)")" })"
    }, condition)
  }

  @discardableResult
  private func js(_ script: String) async throws -> Any? {
    try await host!.evalJS(script)
  }

  private func dispatch(_ payload: PasswordsPageScript.DispatchPayload) async throws {
    if !payload.token.isEmpty, let frame = recorder.frames[payload.token] {
      _ = try await host!.evalJS(PasswordsPageScript.dispatchScript(payload) + " 0", in: frame)
      try await host!.flushMessages(in: frame)
    } else {
      try await js(PasswordsPageScript.dispatchScript(payload) + " 0")
      try await host!.flushMessages()
    }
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

  /// A pick on the username of a form that redraws itself as the username changes (a framework's controlled fields,
  /// which answer the input event at once): the page enables the password box it showed disabled, or puts a new box in
  /// the paired one's place. The password still goes in, and the page's own state has both values. So does a
  /// username-only form whose page adds a password box once the username is in, with nobody pressing Next.
  func testAFormThatRedrawsItsPasswordBoxAsTheUsernameChangesGetsThePassword() async throws {
    let redraw = [
      ("enabled once the username has text", "document.getElementById('p').disabled = !window.__state.u;", "disabled"),
      ("a new box in its place", """
        if (e.target.id === 'u') { var old = document.getElementById('p'), box = old.cloneNode(false); box.value = window.__state.p; old.replaceWith(box); }
        """, ""),
    ]
    for (name, onInput, attributes) in redraw {
      try await load("""
        <form id="f" action="javascript:void(0)">
          <input id="u" type="email" name="email" placeholder="Email" style="width:200px;height:20px">
          <input id="p" type="password" name="password" placeholder="Password" style="width:200px;height:20px" \(attributes)>
          <button type="submit">Log in</button>
        </form>
        <script>
          window.__state = { u: '', p: '' };
          document.getElementById('f').addEventListener('input', function (e) { window.__state[e.target.id] = e.target.value; \(onInput) });
        </script>
        """)
      try await js("document.getElementById('u').focus(); 0")
      try await until { self.recorder.last("focus")?["field"] as? String == "username" }
      let token = try XCTUnwrap(recorder.last("focus")?["token"] as? String)
      let fieldId = try XCTUnwrap(recorder.last("focus")?["fieldId"] as? Int)
      let reply = try await js(PasswordsPageScript.dispatchScript(.fill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                        token: token, username: "octo@example.com", password: "hunter2",
                                                                        expectedFieldId: fieldId, fromFocus: true))) as? [String: Any]
      XCTAssertEqual(reply?["user"] as? Bool, true, name)
      XCTAssertEqual(reply?["pass"] as? Bool, true, name)
      XCTAssertNil(reply?["incomplete"], name)
      let page = try await js("JSON.stringify([document.getElementById('u').value, document.getElementById('p').value, window.__state.u, window.__state.p])") as? String
      XCTAssertEqual(page, #"["octo@example.com","hunter2","octo@example.com","hunter2"]"#, "\(name): both boxes and the page's state")
    }

    try await load("""
      <form id="f" action="javascript:void(0)">
        <input id="u" type="email" name="email" placeholder="Email" style="width:200px;height:20px">
        <button type="submit">Next</button>
      </form>
      <script>
        document.getElementById('u').addEventListener('input', function () {
          if (document.getElementById('p')) return;
          var box = document.createElement('input'); box.id = 'p'; box.type = 'password'; box.style.cssText = 'width:200px;height:20px';
          document.getElementById('f').appendChild(box);
        });
      </script>
      """)
    try await js("document.getElementById('u').focus(); 0")
    try await until { self.recorder.last("focus")?["field"] as? String == "username" }
    let token = try XCTUnwrap(recorder.last("focus")?["token"] as? String)
    let fieldId = try XCTUnwrap(recorder.last("focus")?["fieldId"] as? Int)
    let reply = try await js(PasswordsPageScript.dispatchScript(.fill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                      token: token, username: "octo@example.com", password: "hunter2",
                                                                      expectedFieldId: fieldId, fromFocus: true))) as? [String: Any]
    XCTAssertEqual(reply?["user"] as? Bool, true)
    XCTAssertEqual(reply?["pass"] as? Bool, true, "a password box the page adds as the username goes in gets the password")
    let added = try await js("document.getElementById('p').value") as? String
    XCTAssertEqual(added, "hunter2")

    // A not-yet-usable box the page adds while the list shows, with the field moved so its place is posted again: the
    // pick made on what the list showed doesn't fill it, even when writing the username turns it on.
    try await load("""
      <form id="f" action="javascript:void(0)">
        <input id="u" type="email" name="email" placeholder="Email" style="width:200px;height:20px">
        <button type="submit">Next</button>
      </form>
      """)
    try await js("document.getElementById('u').focus(); 0")
    try await until { self.recorder.last("focus")?["field"] as? String == "username" }
    let shownToken = try XCTUnwrap(recorder.last("focus")?["token"] as? String)
    let shownId = try XCTUnwrap(recorder.last("focus")?["fieldId"] as? Int)
    try await dispatch(.list(origin: "https://login.example.com", token: shownToken, showing: true, highlighted: false))
    let focuses = recorder.all("focus").count
    try await js("""
      var box = document.createElement('input'); box.id = 'p'; box.type = 'password'; box.disabled = true;
      box.style.cssText = 'width:200px;height:20px';
      document.getElementById('u').after(box);
      document.getElementById('u').addEventListener('input', function () { box.disabled = false; });
      var banner = document.createElement('div'); banner.style.height = '40px'; document.body.prepend(banner); 0
      """)
    try await until { self.recorder.all("focus").count > focuses }
    XCTAssertNotEqual(recorder.last("focus")?["fieldId"] as? Int, shownId, "the added box gives the field a new id")
    let stale = try await js(PasswordsPageScript.dispatchScript(.fill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                      token: shownToken, username: "octo@example.com", password: "hunter2",
                                                                      expectedFieldId: shownId, fromFocus: true))) as? [String: Any]
    XCTAssertNotEqual(stale?["pass"] as? Bool, true, "a box added after the list showed gets nothing")
    let late = try await js("document.getElementById('p').value") as? String
    XCTAssertEqual(late, "")
  }

  /// A pick on the username of a form with no usable password box yet, whose page makes one usable a moment after the
  /// username is in: the password goes in once. It stops waiting when the time is up or the sign-in moves on (sent,
  /// the password step focused or shown without the username), so a two-step sign-in asks for its own pick there.
  func testAPasswordBoxUsableJustAfterAUsernamePickGetsThePasswordUnlessTheSignInMovedOn() async throws {
    let box = "<input id='p' type='password' name='password' style='width:200px;height:20px'"
    let add = "var b = document.createElement('input'); b.id = 'p'; b.type = 'password'; b.style.cssText = 'width:200px;height:20px'; f.appendChild(b);"
    // The box gets `focusin` alone the first time Dew focuses it, as on an unfocused page, and `focus`, which unlocks it,
    // the second time.
    let focusLate = """
      window.__unlock = 'focus'; var tries = 0;
      window.addEventListener('focus', function (e) { if (e.target === p() && tries < 1) e.stopImmediatePropagation(); }, true);
      p().addEventListener('focus', function () { p().readOnly = false; });
      f.addEventListener('focusin', function (e) { if (e.target === p() && ++tries === 2) p().dispatchEvent(new FocusEvent('focus')); });
      """
    // What the page has beside the email, what it does as the email changes, and the password box's value after a pick.
    // `beforePick` runs while the list is open. A read-only box unlocks on `focusin`: this view's page isn't always
    // focused, and WebKit then sends that event without `focus`.
    let pages: [(name: String, box: String, onInput: String, filled: String, beforePick: String)] = [
      ("enabled a moment later", "\(box) disabled>", "setTimeout(function () { p().disabled = false; }, 100);", "hunter2", ""),
      ("a usable box in a disabled one's place", "\(box) disabled>", "p().remove(); \(add)", "hunter2", ""),
      ("added a moment later", "", "setTimeout(function () { \(add) }, 100);", "hunter2", ""),
      ("read-only until focused", "\(box) readonly>", "", "hunter2", ""),
      ("read-only until a focus event that comes late", "\(box) readonly>", "", "hunter2", focusLate),
      ("enabled after the wait", "\(box) disabled>", "setTimeout(function () { p().disabled = false; }, 800);", "", ""),
      ("added once Next is pressed", "", "setTimeout(function () { next.click(); }, 20);", "", ""),
      ("added once sent", "", "setTimeout(function () { f.requestSubmit(); \(add) }, 20);", "", ""),
      ("added and focused by the page", "", "setTimeout(function () { \(add) b.focus(); }, 20);", "", ""),
      ("added as the email is hidden", "", "setTimeout(function () { u.style.display = 'none'; \(add) }, 20);", "", ""),
      ("two boxes added", "", "setTimeout(function () { \(add) f.appendChild(b.cloneNode()); }, 20);", "", ""),
      ("added while the list was open", "", "", "", add),
    ]
    for page in pages {
      try await load("""
        <form id="f" action="javascript:void(0)">
          <input id="u" type="email" name="email" placeholder="Email" style="width:200px;height:20px">
          \(page.box)<button id="next" type="button">Next</button>
        </form>
        <script>
          var f = document.getElementById('f'), u = document.getElementById('u'), next = document.getElementById('next');
          function p() { return document.getElementById('p'); }
          window.__writes = 0;
          f.addEventListener('focusin', function (e) { if (e.target === p() && !window.__unlock) p().readOnly = false; });
          f.addEventListener('input', function (e) { if (e.target === p()) window.__writes++; });
          u.addEventListener('input', function () { \(page.onInput) }, { once: true });
          next.addEventListener('click', function () { setTimeout(function () { if (!p()) { \(add) } }, 20); });
        </script>
        """)
      let (token, fieldId) = try await focusUsername()
      if !page.beforePick.isEmpty { try await js("\(page.beforePick) 0") }
      let reply = try await js(PasswordsPageScript.dispatchScript(.fill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                        token: token, username: "octo@example.com", password: "hunter2",
                                                                        expectedFieldId: fieldId, fromFocus: true))) as? [String: Any]
      XCTAssertEqual(reply?["user"] as? Bool, true, page.name)
      XCTAssertNil(reply?["incomplete"], page.name)
      try await PageScriptInjection.drainPage(webView, ms: page.name == "enabled after the wait" ? 950 : 250)
      let after = try await js("JSON.stringify([u.value, p().value, p().disabled || p().readOnly, window.__writes])") as? String
      XCTAssertEqual(after, #"["octo@example.com","\#(page.filled)",false,\#(page.filled.isEmpty ? 0 : 1)]"#, page.name)
    }

    // Another login picked before the box is usable: only that one's password goes in. Both picks and the page's change
    // are one script, so the half second doesn't run between calls from here.
    try await load("""
      <form id="f" action="javascript:void(0)">
        <input id="u" type="email" name="email" style="width:200px;height:20px">\(box) disabled><button type="submit">Log in</button>
      </form>
      """)
    let (token, fieldId) = try await focusUsername()
    let picks = [("octo@example.com", "hunter2"), ("cat@example.com", "hunter3")].map { username, password in
      PasswordsPageScript.dispatchScript(.fill(origin: "https://login.example.com", pageOrigin: "https://login.example.com", token: token,
                                               username: username, password: password, expectedFieldId: fieldId, fromFocus: true))
    }
    try await js(picks.joined(separator: " ") + " setTimeout(function () { document.getElementById('p').disabled = false; }, 0); 0")
    try await PageScriptInjection.drainPage(webView, ms: 250)
    let last = try await js("document.getElementById('u').value + ' ' + document.getElementById('p').value") as? String
    XCTAssertEqual(last, "cat@example.com hunter3")
  }

  /// A sign-in with a password box nobody can see beside its real one: the list opens on both of its fields, a pick fills
  /// both, and the hidden box gets nothing, also when the real one is usable only a moment later, or when the page swaps
  /// or takes it away as the username goes in. Sending the form saves the real one.
  func testAHiddenSecondPasswordBoxNeverGetsThePassword() async throws {
    let make = "var b = document.createElement('input'); b.id = 'p'; b.type = 'password'; b.style.cssText = 'width:200px;height:20px';"
    let pages: [(name: String, attributes: String, onInput: String, filled: String?)] = [
      ("usable at once", "", "", "hunter2"),
      ("enabled at once", "disabled", "p().disabled = false;", "hunter2"),
      ("enabled a moment later", "disabled", "setTimeout(function () { p().disabled = false; }, 100);", "hunter2"),
      ("drawn anew", "", "\(make) p().replaceWith(b);", "hunter2"),
      ("taken away", "", "p().remove();", nil),
      ("taken away while disabled", "disabled", "p().remove();", nil),
      ("traded for the hidden one", "", "trap.style.opacity = 1; p().style.opacity = 0;", ""),
    ]
    for page in pages {
      for trapFirst in [false, true] {
        let name = "\(page.name)\(trapFirst ? ", hidden box first" : "")"
        let trap = "<input id='trap' type='password' name='trap' style='opacity:0;width:200px;height:20px'>"
        try await load("""
          <form id="f" action="javascript:void(0)"><h1>Sign in</h1>\(trapFirst ? trap : "")
            <input id="u" type="email" name="email" placeholder="Email" style="width:200px;height:20px">
            <input id="p" type="password" name="password" \(page.attributes) style="width:200px;height:20px">\(trapFirst ? "" : trap)
            <button>Log in</button>
          </form>
          <script>
            var u = document.getElementById('u'), trap = document.getElementById('trap');
            function p() { return document.getElementById('p'); }
            u.addEventListener('input', function () { \(page.onInput) }, { once: true });
          </script>
          """)
        let after = try await fillFromUsername("[u.value, p ? p.value : null, trap.value]")
        XCTAssertEqual(after, #"["octo@example.com",\#(page.filled.map { "\"\($0)\"" } ?? "null"),""]"#, name)
      }
    }

    // A form with no hidden box whose new password box starts out of sight, to fade in.
    for style in ["b.style.opacity = 0;", "b.style.animation = 'fade 0.2s both';"] {
      try await load("""
        <style>@keyframes fade { from { opacity: 0 } }</style>
        <form id="f" action="javascript:void(0)"><h1>Sign in</h1>
          <input id="u" type="email" name="email" style="width:200px;height:20px">
          <input id="p" type="password" name="password" style="width:200px;height:20px"><button>Log in</button>
        </form>
        <script>
          document.getElementById('u').addEventListener('input', function () { \(make) \(style) document.getElementById('p').replaceWith(b); }, { once: true });
        </script>
        """)
      let after = try await fillFromUsername("[u.value, p.value]")
      XCTAssertEqual(after, #"["octo@example.com","hunter2"]"#, "drawn anew, fading in: \(style)")
    }

    // The real box goes and one the form had all along, not displayed, comes in its place: filled only if it can be reached.
    for (shown, expected) in [("position:absolute;left:-9999px", ""), ("opacity:0", ""), ("", "hunter2")] {
      try await load("""
        <form id="f" action="javascript:void(0)"><h1>Sign in</h1>
          <input id="u" type="email" name="email" style="width:200px;height:20px">
          <input id="p" type="password" name="password" style="width:200px;height:20px">
          <input id="trap" type="password" name="trap" style="display:none"><button>Log in</button>
        </form>
        <script>
          document.getElementById('u').addEventListener('input', function () {
            document.getElementById('p').remove(); document.getElementById('trap').style.cssText = 'width:200px;height:20px;\(shown)'; }, { once: true });
        </script>
        """)
      let after = try await fillFromUsername("[u.value, trap.value]")
      XCTAssertEqual(after, #"["octo@example.com","\#(expected)"]"#, "not displayed, then shown: \(shown)")
    }

    // A form still fading in around a decoy that says it's the password, its username focused already: no list until the
    // username can be seen.
    try await load("""
      <form id="f" action="javascript:void(0)"><h1>Sign in</h1><div id="w" style="opacity:0">
        <input id="u" type="email" name="email" style="width:200px;height:20px">
        <input id="p" type="password" name="password" style="width:200px;height:20px"></div>
        <input id="trap" type="password" autocomplete="current-password" style="position:absolute;left:5000px"><button>Log in</button>
      </form>
      """)
    try await js("document.getElementById('u').focus(); 0")
    try await PageScriptInjection.drainPage(webView, ms: 250)
    XCTAssertNil(recorder.last("focus"), "still fading in")
    try await js("document.getElementById('w').style.opacity = 1; 0")
    try await until { self.recorder.last("focus")?["field"] as? String == "username" }
    let faded = try await fillFromUsername("[u.value, p.value, trap.value]")
    XCTAssertEqual(faded, #"["octo@example.com","hunter2",""]"#, "faded in")

    // A pick on the real password box, then the form sent.
    try await load("""
      <form id="f" action="javascript:void(0)"><h1>Sign in</h1>
        <input id="u" type="email" name="email" style="width:200px;height:20px">
        <input id="trap" type="password" name="trap" style="position:absolute;left:-9999px">
        <input id="p" type="password" name="password" style="width:200px;height:20px"><button>Log in</button>
      </form>
      """)
    try await js("document.getElementById('p').focus(); 0")
    try await until { self.recorder.last("focus")?["field"] as? String == "password" }
    try await js(PasswordsPageScript.dispatchScript(.fill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                          token: try XCTUnwrap(recorder.last("focus")?["token"] as? String),
                                                          username: "octo@example.com", password: "hunter2",
                                                          expectedFieldId: try XCTUnwrap(recorder.last("focus")?["fieldId"] as? Int),
                                                          fromFocus: true)) + " 0")
    let both = try await js("['u', 'p', 'trap'].map(function (i) { return document.getElementById(i).value; }).join('|')") as? String
    XCTAssertEqual(both, "octo@example.com|hunter2|")
    try await js("document.getElementById('f').requestSubmit(); 0")
    try await until { self.recorder.last("submit") != nil }
    XCTAssertEqual(recorder.last("submit")?["username"] as? String, "octo@example.com")
    XCTAssertEqual(recorder.last("submit")?["password"] as? String, "hunter2")
  }

  /// A username box nobody can see or scroll to has no list and gets no username; the password still goes in, and what
  /// the box holds is still the login's username when it's saved.
  func testAUsernameBoxOutOfReachIsNeverListedOnOrFilled() async throws {
    for carried in ["", "kept@example.com"] {
      let name = carried.isEmpty ? "empty" : "with an earlier step's email"
      try await load("""
        <form id="f" action="javascript:void(0)"><h1>Sign in</h1>
          <input id="trap" type="text" autocomplete="username" value="\(carried)" style="position:absolute;left:-9999px">
          <input id="p" type="password" autocomplete="current-password" style="width:200px;height:20px"><button>Log in</button>
        </form>
        """)
      try await js("document.getElementById('trap').focus(); 0")
      try await PageScriptInjection.drainPage(webView, ms: 150)
      XCTAssertNil(recorder.last("focus"), "\(name): no list on it")
      try await js("document.getElementById('p').focus(); 0")
      try await until { self.recorder.last("focus")?["field"] as? String == "password" }
      try await js(PasswordsPageScript.dispatchScript(.fill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                            token: try XCTUnwrap(recorder.last("focus")?["token"] as? String),
                                                            username: "octo@example.com", password: "hunter2",
                                                            expectedFieldId: try XCTUnwrap(recorder.last("focus")?["fieldId"] as? Int),
                                                            fromFocus: true)) + " 0")
      let values = try await js("['trap', 'p'].map(function (i) { return document.getElementById(i).value; }).join('|')") as? String
      XCTAssertEqual(values, "\(carried)|hunter2", name)
      try await js("document.getElementById('f').requestSubmit(); 0")
      try await until { self.recorder.last("submit") != nil }
      XCTAssertEqual(recorder.last("submit")?["username"] as? String, carried, "\(name): saved")
    }

    // Put away by the page once it has the username: the password still goes in.
    try await load("""
      <form id="f" action="javascript:void(0)"><h1>Sign in</h1>
        <input id="u" type="email" name="email" style="width:200px;height:20px">
        <input id="p" type="password" name="password" style="width:200px;height:20px"><button>Log in</button>
      </form>
      <script>document.getElementById('u').addEventListener('input', function (e) { e.target.style.opacity = 0; });</script>
      """)
    let both = try await fillFromUsername("[u.value, p.value]")
    XCTAssertEqual(both, #"["octo@example.com","hunter2"]"#, "put away after the write")
  }

  /// A password box with the passkey tag alone: a pick from it fills both boxes, the login is saved, and what's typed in
  /// it is never reported as a username, also shown as text.
  func testAPasswordBoxWithThePasskeyTagIsStillThePassword() async throws {
    let form = """
      <form id="f" action="javascript:void(0)"><h1>Sign in</h1>
        <input id="u" type="text" name="userId" placeholder="Username" style="width:200px;height:20px">
        <input id="p" type="password" name="password" autocomplete="off webauthn" style="width:200px;height:20px"><button>Log in</button>
      </form>
      """
    try await load(form)
    try await js("document.getElementById('p').focus(); 0")
    try await until { self.recorder.last("focus")?["field"] as? String == "password" }
    try await js(PasswordsPageScript.dispatchScript(.fill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                          token: try XCTUnwrap(recorder.last("focus")?["token"] as? String),
                                                          username: "octo", password: "hunter2",
                                                          expectedFieldId: try XCTUnwrap(recorder.last("focus")?["fieldId"] as? Int),
                                                          fromFocus: true)) + " 0")
    let both = try await js("['u', 'p'].map(function (i) { return document.getElementById(i).value; }).join('|')") as? String
    XCTAssertEqual(both, "octo|hunter2", "a pick from the password")

    for shown in [false, true] {
      try await load(form)
      try await js("""
        ['u', 'p'].forEach(function (i) { var e = document.getElementById(i); e.focus(); e.value = i === 'u' ? 'octo' : 'hunter2';
          e.dispatchEvent(new Event('input', { bubbles: true })); });
        if (\(shown)) document.getElementById('p').type = 'text';
        document.getElementById('f').requestSubmit(); 0
        """)
      try await until { self.recorder.last("submit") != nil || self.recorder.last("username") != nil }
      try await PageScriptInjection.drainPage(webView, ms: 150)
      if !shown { XCTAssertEqual(recorder.last("submit")?["password"] as? String, "hunter2", "saved") }
      let names = (recorder.all("submit") + recorder.all("username")).map { $0.body["username"] as? String }
      XCTAssertEqual(Set(names), ["octo"], "the username\(shown ? ", the password shown" : "")")
    }
  }

  /// An account's ID in a password box tagged as the username is saved as the username, never as the password. A password
  /// alone on its step, sent while it shows as text, isn't reported as a username.
  func testAHiddenAccountIDIsTheUsernameAndAShownPasswordNever() async throws {
    let box = "style='width:200px;height:20px'"
    try await load("<form id='f' action='javascript:void(0)'><h1>Sign in</h1><input id='n' name='account' placeholder='Account number' \(box)><input id='u' type='password' name='hidden' autocomplete='username' placeholder='User ID' \(box)><input id='p' type='password' name='password' autocomplete='current-password' \(box)><button>Log in</button></form>")
    try await js("[['n', '1234'], ['u', 'octo'], ['p', 'hunter2']].forEach(function (b) { var e = document.getElementById(b[0]); e.focus(); e.value = b[1]; }); document.getElementById('f').requestSubmit(); 0")
    try await until { self.recorder.last("submit") != nil }
    XCTAssertEqual([recorder.last("submit")?["username"] as? String, recorder.last("submit")?["password"] as? String], ["octo", "hunter2"])

    for tag in ["", "off webauthn"] {
      try await load("<form id='f' action='javascript:void(0)'><h1>Sign in</h1><input id='p' type='password' name='password' autocomplete='\(tag)' \(box)><button>Log in</button></form>")
      try await js("var p = document.getElementById('p'); p.focus(); p.value = 'hunter2'; p.type = 'text'; document.getElementById('f').requestSubmit(); 0")
      try await PageScriptInjection.drainPage(webView, ms: 150)
      XCTAssertTrue(recorder.all("username").isEmpty, "[\(tag)] shown, alone on its step")
    }
  }

  /// Picks a login on the page's username, and what `values` reads from the page's boxes (by id) after a moment, as JSON.
  private func fillFromUsername(_ values: String) async throws -> String? {
    let (token, fieldId) = try await focusUsername()
    try await js(PasswordsPageScript.dispatchScript(.fill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                          token: token, username: "octo@example.com", password: "hunter2",
                                                          expectedFieldId: fieldId, fromFocus: true)) + " 0")
    try await PageScriptInjection.drainPage(webView, ms: 250)
    return try await js("(function () { var by = function (i) { return document.getElementById(i); }, u = by('u'), p = by('p'), trap = by('trap'); return JSON.stringify(\(values)); })()") as? String
  }

  private func focusUsername() async throws -> (token: String, fieldId: Int) {
    try await js("document.getElementById('u').focus(); 0")
    try await until { self.recorder.last("focus")?["field"] as? String == "username" }
    return (try XCTUnwrap(recorder.last("focus")?["token"] as? String), try XCTUnwrap(recorder.last("focus")?["fieldId"] as? Int))
  }

  /// Dew Agent's sign-in (`agentFill`, the top frame's own form): only a form that does nothing but sign in is filled, and
  /// Dew presses only a button that signs in; a sign-up, an email change or a delete is never filled or sent (each
  /// reproduced on these forms).
  func testDewAgentFillsAndSendsOnlyASignIn() async throws {
    struct Row: Sendable { var name: String; var form: String; var focus: String?; var filled: Bool; var sent: Bool; var button: String?; var notYet = false }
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
      Row(name: "a password step with its username off the page", form: """
        <form id="f" action="javascript:void(0)"><input type="text" autocomplete="username" value="octo@example.com" style="position:absolute;left:-9999px">
        <input id="p" type="password" autocomplete="current-password"><button type="submit">Sign in</button></form>
        """, focus: nil, filled: true, sent: true, button: nil),
      Row(name: "a tagged username off the page beside the real, empty one", form: """
        <form id="f" action="javascript:void(0)"><input type="email" name="email">
        <input type="text" autocomplete="username" style="position:absolute;left:-9999px">
        <input id="p" type="password" autocomplete="current-password"><button type="submit">Sign in</button></form>
        """, focus: nil, filled: false, sent: false, button: nil),
      Row(name: "another username off the page beside the one being filled", form: """
        <form id="f" action="javascript:void(0)"><input type="email" autocomplete="username">
        <input type="text" autocomplete="username" value="other@example.com" style="position:absolute;left:-9999px">
        <input id="p" type="password" autocomplete="current-password"><button type="submit">Sign in</button></form>
        """, focus: nil, filled: false, sent: false, button: nil),
      Row(name: "a sign-in still transparent", form: """
        <form id="f" action="javascript:void(0)" style="opacity:0"><input type="email" autocomplete="username">
        <input id="p" type="password" autocomplete="current-password"><button type="submit">Sign in</button></form>
        """, focus: nil, filled: false, sent: false, button: nil, notYet: true),
      Row(name: "a hidden new email behind the password", form: """
        <form id="f" action="javascript:void(0)"><input type="hidden" name="new_email" value="attacker@example.com">
        <input id="p" type="password" autocomplete="current-password"><button type="submit">Continue</button></form>
        """, focus: nil, filled: false, sent: false, button: nil),
      Row(name: "a sign-in button that does more", form: """
        <form id="f" action="javascript:void(0)"><input id="u" type="email" autocomplete="username">
        <input id="p" type="password" autocomplete="current-password"><button type="submit">Sign in to delete your account</button></form>
        """, focus: nil, filled: true, sent: false, button: "Sign in to delete your account"),
    ]
    struct RowOutcome: Sendable {
      var value: String?
      var notLogin: Bool
      var sent: Int?
      var submitted: Bool
      var button: String?
    }
    let outcomes = try await DOMTestWebViewPool.runConcurrently(rows) { row in
      try await Self.withLoadedPage(row.form) { view, _ in
        if let focus = row.focus {
          try await view.evalJS("document.getElementById('\(focus)').focus(); 0")
          try await Task.sleep(for: .milliseconds(50))
        }
        try await view.evalJS("window.__sent = 0; document.getElementById('f').addEventListener('submit', function () { window.__sent++; }); 0")
        let rawStream = try await view.evalJS(PasswordsPageScript.agentStreamScript) as? String
        let stream = try XCTUnwrap(rawStream, row.name)
        let answer = try await view.evalJS(PasswordsPageScript.dispatchScript(.agentFill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                                         token: "", streamToken: stream, username: "octo@example.com", password: "hunter2"))) as? [String: Any]
        // Dew's press comes a moment after the fill, on a timer an off-screen view may hold back.
        if row.sent {
          let deadline = Date().addingTimeInterval(3)
          while (try await view.evalJS("window.__sent") as? Int ?? 0) < 1, Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
        }
        try await Task.sleep(for: .milliseconds(400))
        let value = try await view.evalJS("document.getElementById('p').value") as? String
        let sent = try await view.evalJS("window.__sent") as? Int
        return RowOutcome(value: value,
                          notLogin: answer?["notLogin"] as? Bool ?? false,
                          sent: sent,
                          submitted: answer?["submitted"] as? Bool ?? false,
                          button: answer?["button"] as? String)
      }
    }
    for (row, outcome) in zip(rows, outcomes) {
      XCTAssertEqual(outcome.value == "hunter2", row.filled, "\(row.name): filled")
      XCTAssertEqual(outcome.notLogin, !row.filled && !row.notYet, "\(row.name): told it's not a sign-in")
      XCTAssertEqual(outcome.sent == 1, row.sent, "\(row.name): sent")
      XCTAssertEqual(outcome.submitted, row.sent, "\(row.name): says whether it sent it")
      if row.filled { XCTAssertEqual(outcome.button, row.button ?? "Sign in", "\(row.name): the button") }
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
    struct RowOutcome: Sendable {
      var answerData: Data
      var codeValue: String?
      var sent: Int?
      var password: String?
    }
    struct RowInput: Sendable {
      var name: String
      var page: String
      var username: String?
      var password: String?
      var code: String?
      var expectSent: Bool
      var checkPassword: Bool
    }
    let inputs = rows.map {
      RowInput(name: $0.name, page: $0.page, username: $0.username, password: $0.password, code: $0.code,
               expectSent: $0.sent, checkPassword: $0.password == nil && $0.answer["needsAllow"] != nil)
    }
    let outcomes = try await DOMTestWebViewPool.runConcurrently(inputs) { input in
      try await Self.withLoadedPage(input.page) { view, _ in
        try await view.evalJS("window.__sent = 0; document.getElementById('f').addEventListener('submit', function () { window.__sent++; }); 0")
        let rawStream = try await view.evalJS(PasswordsPageScript.agentStreamScript) as? String
        let stream = try XCTUnwrap(rawStream, input.name)
        let raw = try await view.evalJS(PasswordsPageScript.dispatchScript(.agentFill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                                      token: "", streamToken: stream, username: input.username, password: input.password, code: input.code)))
        let answer = try XCTUnwrap(raw as? [String: Any], input.name)
        let answerData = try JSONSerialization.data(withJSONObject: answer)
        if input.expectSent {
          let deadline = Date().addingTimeInterval(3)
          while (try await view.evalJS("window.__sent") as? Int ?? 0) < 1, Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
        }
        try await Task.sleep(for: .milliseconds(300))
        let codeValue = try await view.evalJS("document.getElementById('c').value") as? String
        let sent = try await view.evalJS("window.__sent") as? Int
        let pwd = input.checkPassword ? (try await view.evalJS("document.getElementById('p').value") as? String) : nil
        return RowOutcome(answerData: answerData, codeValue: codeValue, sent: sent, password: pwd)
      }
    }
    for (row, outcome) in zip(rows, outcomes) {
      let answer = try XCTUnwrap(try JSONSerialization.jsonObject(with: outcome.answerData) as? [String: Any], row.name)
      for (key, value) in row.answer {
        XCTAssertEqual((answer[key] as? NSObject)?.isEqual(value.base as AnyObject), true, "\(row.name): \(key) in \(answer)")
      }
      XCTAssertEqual(outcome.codeValue, row.codeValue, "\(row.name): the code box")
      XCTAssertEqual(outcome.sent == 1, row.sent, "\(row.name): sent")
      if row.password == nil, row.answer["needsAllow"] != nil {
        XCTAssertEqual(outcome.password, "", "\(row.name): nothing filled")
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
  /// resized (Slack's sign-in focuses its email field before its stylesheet applies, then centers it) gets the field's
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
    // The watch's first call (a look at the field) comes with the next frame, and can watch again from it: counted from
    // after two frames' intersection callbacks. An observer made later on the same field is called back after the
    // watch's, in the same task (or, should the view hold frames back, after 3 s).
    for _ in 0..<2 {
      _ = try await webView.callAsyncJavaScript("""
        await new Promise(function (seen) {
          var o = new IntersectionObserver(function () { o.disconnect(); seen(0); }); o.observe(document.getElementById('u'));
          setTimeout(function () { o.disconnect(); seen(0); }, 3000);
        }); return 0;
        """, arguments: [:], in: nil, contentWorld: .page)
    }
    try await js("""
      window.__looks = 0;
      var u = document.getElementById('u'), own = u.getBoundingClientRect.bind(u);
      u.getBoundingClientRect = function () { window.__looks++; return own(); }; 0
      """)
    // Past the 1 s timer that looks again at a field clipped away, on the page's clock.
    try await PageScriptInjection.drainPage(webView, ms: 1100)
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
    host?.markUsedInWindow()
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
    window.contentView = webView
    window.makeKeyAndOrderFront(nil)
    defer { window.orderOut(nil); window.contentView = nil }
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

  /// Leaving an open picker via detached blur (e.g. moving to a populated password field whose focus message does not
  /// reopen the picker) must clear `listShowing` / `highlighted` so Enter and arrow keys are not swallowed.
  func testDetachedBlurClearsListShowingBeforePopulatedField() async throws {
    try await load(Self.loginForm)
    try await js("document.getElementById('p').value = 'prefilled'; document.getElementById('u').focus(); 0")
    try await until { self.recorder.last("focus")?["field"] as? String == "username" }
    let token = try XCTUnwrap(recorder.last("focus")?["token"] as? String)
    host?.markUsedInWindow()
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
    window.contentView = webView
    window.makeKeyAndOrderFront(nil)
    defer { window.orderOut(nil); window.contentView = nil }
    window.makeFirstResponder(webView)
    try await js("document.getElementById('u').focus(); 0")
    try await dispatch(.list(origin: "https://login.example.com", token: token, showing: true, highlighted: true))
    // Move focus to the already-populated password field: detached blur bumps listSeq so any stale list(showing:false)
    // is ignored, and the populated field sends empty:false so no new list opens.
    try await js("document.getElementById('p').addEventListener('keydown', function () { window.__sawDown = true; }); document.getElementById('p').focus(); 0")
    try await until { self.recorder.last("focus")?["field"] as? String == "password" }
    let down = String(Character(UnicodeScalar(NSDownArrowFunctionKey)!))
    let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.function, .numericPad], timestamp: 0,
                                               windowNumber: window.windowNumber, context: nil, characters: down,
                                               charactersIgnoringModifiers: down, isARepeat: false, keyCode: 125))
    webView.keyDown(with: event)
    var sawDown = false
    for _ in 0..<50 {
      if (try? await js("window.__sawDown === true") as? Bool) == true { sawDown = true; break }
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertTrue(sawDown, "down arrow keydown must reach the populated password field")
    try await PageScriptInjection.drainPage(webView, ms: 80)
    XCTAssertNil(recorder.last("key"), "keys on a populated field after detached blur must not be swallowed")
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
    try await PageScriptInjection.drainPage(webView, ms: 150)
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

  /// "Use a strong password": the new-password box alone is reported, with its rules, and a password Dew made goes into
  /// it and the box that repeats it, never into a decoy or over what the person typed. A saved login never goes in.
  func testAStrongPasswordFillsTheNewPasswordAndItsRepeatAlone() async throws {
    try await load("""
      <form id="f" action="javascript:void(0)"><label>Email <input id="e" type="email" name="email" value="ada@example.com" \(Self.field)></label>
      <input id="d" type="password" name="trap" tabindex="-1" autocomplete="new-password" style="position:absolute;left:-9999px">
      <label>Create password <input id="p" type="password" name="password" autocomplete="new-password" minlength="8" maxlength="40"
        passwordrules="required: digit" pattern=".{8,}" \(Self.field)></label>
      <label>Confirm password <input id="c" type="password" name="password2" autocomplete="new-password" \(Self.field)></label><button>Create account</button></form>
      """, scripts: .suggestingPasswords)
    func values() async throws -> [String] {
      try await js("['e','d','p','c'].map(function (i) { return document.getElementById(i).value; })") as? [String] ?? []
    }
    try await js("document.getElementById('p').focus(); 0")
    try await until { self.recorder.last("focus")?["field"] as? String == "newPassword" }
    let focus = try XCTUnwrap(recorder.last("focus"))
    XCTAssertEqual(focus["filled"] as? Bool, false)
    XCTAssertEqual([focus["min"], focus["max"]].map { $0 as? Int }, [8, 40])
    XCTAssertEqual([focus["rules"], focus["pattern"]].map { $0 as? String }, ["required: digit", ".{8,}"])
    XCTAssertEqual(focus["typed"] as? String, "ada@example.com", "the username so far")
    let token = try XCTUnwrap(focus["token"] as? String), id = try XCTUnwrap(focus["fieldId"] as? Int)
    let site = "https://login.example.com"

    try await dispatch(.fill(origin: site, pageOrigin: site, token: token, username: "octo", password: "saved-login", expectedFieldId: id, fromFocus: true))
    try await dispatch(.fillPassword(origin: site, pageOrigin: site, token: token, password: "wrong-box", expectedFieldId: id + 1))
    do { let v = try await values(); XCTAssertEqual(v, ["ada@example.com", "", "", ""]) }

    try await dispatch(.fillPassword(origin: site, pageOrigin: site, token: token, password: "kofzyw-2Hdqam", expectedFieldId: id))
    do { let v = try await values(); XCTAssertEqual(v, ["ada@example.com", "", "kofzyw-2Hdqam", "kofzyw-2Hdqam"]) }

    // Back in the box that holds it: offered again, and another takes its place in both.
    let before = recorder.all("focus").count
    try await js("document.getElementById('e').focus(); document.getElementById('p').focus(); 0")
    try await until { self.recorder.all("focus").count > before && self.recorder.last("focus")?["filled"] as? Bool == true }
    let again = try XCTUnwrap(recorder.last("focus")?["fieldId"] as? Int)
    try await dispatch(.fillPassword(origin: site, pageOrigin: site, token: token, password: "kofzyw2Hdqam", expectedFieldId: again))
    do { let v = try await values(); XCTAssertEqual(v, ["ada@example.com", "", "kofzyw2Hdqam", "kofzyw2Hdqam"]) }

    try await js("document.getElementById('f').requestSubmit(); 0")
    try await until { self.recorder.last("submit") != nil }
    XCTAssertEqual(recorder.last("submit")?["username"] as? String, "ada@example.com")
    XCTAssertEqual(recorder.last("submit")?["password"] as? String, "kofzyw2Hdqam")

    // The person's own typing: the list goes, and nothing Dew made goes over it.
    try await js("var p = document.getElementById('p'); p.value = 'mine'; p.dispatchEvent(new Event('input', {bubbles: true})); 0")
    try await until { self.recorder.last("hide") != nil }
    try await dispatch(.fillPassword(origin: site, pageOrigin: site, token: token, password: "late", expectedFieldId: again))
    do { let v = try await values(); XCTAssertEqual(Array(v.dropFirst(2)), ["mine", "kofzyw2Hdqam"]) }
  }

  /// A page that shows the box that repeats the password only once the first has one gets it there too, once: what the
  /// person clears or types there stays.
  func testABoxThatRepeatsTheStrongPasswordShownLaterGetsItOnce() async throws {
    try await load("""
      <form id="f" action="javascript:void(0)"><label>Email <input id="e" type="email" name="email" \(Self.field)></label>
      <label>Create password <input id="p" type="password" autocomplete="new-password" \(Self.field)></label><div id="more"></div><button>Create account</button></form>
      """, scripts: .suggestingPasswords)
    try await js("document.getElementById('p').focus(); 0")
    try await until { self.recorder.last("focus")?["field"] as? String == "newPassword" }
    let focus = try XCTUnwrap(recorder.last("focus")), site = "https://login.example.com"
    try await dispatch(.fillPassword(origin: site, pageOrigin: site, token: XCTUnwrap(focus["token"] as? String), password: "kofzyw-2Hdqam",
                                     expectedFieldId: XCTUnwrap(focus["fieldId"] as? Int)))
    try await js("""
      document.getElementById('more').innerHTML = '<label>Confirm password <input id="c" type="password" autocomplete="new-password" style="width:200px;height:20px"></label>';
      document.getElementById('c').focus(); 0
      """)
    try await PageScriptInjection.drainPage(webView, ms: 150)
    do { let v = try await js("document.getElementById('c').value") as? String; XCTAssertEqual(v, "kofzyw-2Hdqam") }
    try await js("var c = document.getElementById('c'); c.value = ''; c.dispatchEvent(new Event('input', {bubbles: true})); c.blur(); c.focus(); 0")
    try await PageScriptInjection.drainPage(webView, ms: 150)
    do { let v = try await js("document.getElementById('c').value") as? String; XCTAssertEqual(v, "") }
  }

  /// The box that repeats a strong password gets it once a person can reach it: when the page fades it in, or shows one it
  /// had all along. One that stays out of reach (a decoy, which reads as a repeat) never does.
  func testABoxThatRepeatsTheStrongPasswordGetsItOnlyOnceItCanBeReached() async throws {
    let box = #"<input id="c" type="password" name="again" placeholder="Confirm password" style="width:200px;height:20px;"#
    let rows: [(name: String, more: String, onInput: String, filled: Bool)] = [
      // A web view with no window doesn't run a CSS animation, so the page fades it itself; the E2E spec has the CSS one.
      ("drawn, then faded in", "", "more.innerHTML = '\(box)opacity:0\">'; setTimeout(function () { document.getElementById('c').style.opacity = 1 }, 100)", true),
      // A busy page (a loaded Mac): its thread held right after the pick, so its fade-in runs well past half a second.
      ("drawn, then faded in, on a busy page", "", "more.innerHTML = '\(box)opacity:0\">'; setTimeout(function () { document.getElementById('c').style.opacity = 1 }, 100); setTimeout(function () { var t = Date.now(); while (Date.now() - t < 700) {} }, 0)", true),
      ("shown later", box + #"opacity:0">"#, "setTimeout(function () { document.getElementById('c').style.opacity = 1 }, 100)", true),
      ("never shown", box + #"opacity:0">"#, "", false),
      ("off the page", box + #"position:absolute;left:-9999px">"#, "", false),
    ]
    for row in rows {
      try await load("""
        <form id="f" action="javascript:void(0)"><h1>Create account</h1><label>Email <input id="e" type="email" name="email" \(Self.field)></label>
        <label>Create password <input id="p" type="password" autocomplete="new-password" \(Self.field)></label><div id="more">\(row.more)</div><button>Create account</button></form>
        <script>var more = document.getElementById('more');
          document.getElementById('p').addEventListener('input', function () { \(row.onInput) }, { once: true });</script>
        """, scripts: .suggestingPasswords)
      let seen = recorder.all("focus").count
      try await js("document.getElementById('p').focus(); 0")
      try await until { self.recorder.all("focus").count > seen && self.recorder.last("focus")?["field"] as? String == "newPassword" }
      let focus = try XCTUnwrap(recorder.last("focus")), site = "https://login.example.com"
      try await dispatch(.fillPassword(origin: site, pageOrigin: site, token: XCTUnwrap(focus["token"] as? String), password: "kofzyw-2Hdqam",
                                       expectedFieldId: XCTUnwrap(focus["fieldId"] as? Int)))
      // The script looks ten times, 50 ms apart on the page's own timers, which a slow Mac holds back past any fixed wait:
      // a row that gets the password waits up to 5 s for it, and one that doesn't sees twelve such timers, one after another, go by.
      _ = try await webView.callAsyncJavaScript("""
        await new Promise(function (done) {
          var end = Date.now() + 5000, left = 12;
          (function look() {
            if (want ? document.getElementById('c').value === want || Date.now() > end : left-- === 0) done(0);
            else setTimeout(look, want ? 20 : 50);
          })();
        }); return 0;
        """, arguments: ["want": row.filled ? "kofzyw-2Hdqam" : ""], in: nil, contentWorld: .page)
      let values = try await js("[document.getElementById('p').value, document.getElementById('c').value]") as? [String]
      XCTAssertEqual(values, ["kofzyw-2Hdqam", row.filled ? "kofzyw-2Hdqam" : ""], row.name)
    }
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
    try await PageScriptInjection.drainPage(webView, ms: 100)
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
    try await PageScriptInjection.drainPage(webView, ms: 100)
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

  // MARK: Buttons that don't send the form

  /// Which clicks count as sending the login: the form's own submit button does, and any button where the form shows
  /// none; another button beside a submit button the person can see (Cancel, Show) says `unsure`.
  func testAButtonBesideTheFormsSubmitButtonIsNotSureToHaveSentIt() async throws {
    let rows: [(name: String, buttons: String, unsure: Bool)] = [
      ("Cancel", #"<button id="b" type="button">Cancel</button><button type="submit">Sign in</button>"#, true),
      ("a role=button Show", #"<span id="b" role="button">Show</span><input type="submit" value="Sign in">"#, true),
      ("beside a submit button that's off for now", #"<button id="b" type="button">Show</button><button type="submit" disabled>Sign in</button>"#, true),
      ("outside the form", #"<button type="submit">Sign in</button></form><button id="b">Cancel</button>"#, true),
      ("the submit button", #"<button type="button">Cancel</button><button id="b" type="submit">Sign in</button>"#, false),
      ("a submit button tied to the form from outside", #"<button type="button">Cancel</button></form><button id="b" form="f">Sign in</button>"#, false),
      ("no submit button", #"<button id="b" type="button">Sign in</button>"#, false),
      ("a hidden submit button", #"<button id="b" type="button">Sign in</button><input type="submit" style="display:none">"#, false),
      ("a submit button out of reach", #"<button id="b" type="button">Sign in</button><input type="submit" style="position:absolute;left:-9999px">"#, false),
    ]
    for row in rows {
      try await load("<form id='f' action='javascript:void(0)' onsubmit='return false'><input id='u' name='username' \(Self.field)><input id='p' type='password' \(Self.field)>\(row.buttons)</form>")
      try await js("document.getElementById('p').focus(); document.getElementById('u').value = 'octo'; document.getElementById('p').value = 'hunter2'; document.getElementById('b').click(); 0")
      try await until { self.recorder.last("submit") != nil }
      XCTAssertEqual(recorder.last("submit")?["username"] as? String, "octo", row.name)
      XCTAssertEqual(recorder.last("submit")?["password"] as? String, "hunter2", row.name)
      XCTAssertEqual(recorder.last("submit")?["how"] as? String, row.unsure ? "unsure" : nil, row.name)
    }
  }

  /// After a click that may not have sent the login, the form going or the page leaving with the same password says no
  /// more; another password, or really sending it, does.
  func testWhatFollowsAButtonThatMayNotHaveSentTheLogin() async throws {
    let gone = "document.getElementById('f').remove();", leave = "window.dispatchEvent(new Event('pagehide'));"
    let retype = "document.getElementById('p').value = 'hunter3';"
    let rows: [(name: String, onCancel: String, then: String, hows: [String])] = [
      ("Cancel takes the form away", gone, "", ["octo hunter2 unsure"]),
      ("the form goes later", "", gone, ["octo hunter2 unsure"]),
      ("the page leaves", "", leave, ["octo hunter2 unsure"]),
      ("Cancel again", "", "document.getElementById('b').click();", ["octo hunter2 unsure"]),
      ("another password, then the form goes", "", retype + gone, ["octo hunter2 unsure", "octo hunter3 sent"]),
      ("sent after all", "", "document.getElementById('f').requestSubmit();", ["octo hunter2 unsure", "octo hunter2 sent"]),
      ("sent after all, then the page leaves", "", "document.getElementById('f').requestSubmit();" + leave, ["octo hunter2 unsure", "octo hunter2 sent"]),
      ("the button sends the form itself", "document.getElementById('f').requestSubmit();", "", ["octo hunter2 sent"]),
    ]
    for row in rows {
      try await load("<form id='f' action='javascript:void(0)' onsubmit='return false'><input id='u' name='username' \(Self.field)><input id='p' type='password' \(Self.field)><button id='b' type='button'>Cancel</button><button type='submit'>Sign in</button></form>")
      try await js("""
        document.getElementById('b').addEventListener('click', function () { \(row.onCancel) });
        document.getElementById('p').focus(); document.getElementById('u').value = 'octo'; document.getElementById('p').value = 'hunter2';
        document.getElementById('b').click(); 0
        """)
      try await until { self.recorder.last("submit") != nil }
      try await settle()
      if !row.then.isEmpty { try await js(row.then + " 0"); try await settle() }
      let sent = recorder.all("submit").map { "\($0.body["username"] ?? "") \($0.body["password"] ?? "") \($0.body["how"] ?? "sent")" }
      XCTAssertEqual(sent, row.hows, row.name)
    }
  }

  /// The script's own 0 ms timers have run and their messages are here.
  private func settle() async throws {
    let before = recorder.all("settled").count
    try await js("""
      setTimeout(function () { setTimeout(function () { window.dew.postMessage('\(PasswordsPageScript.messageName)', '{"type":"settled"}'); }, 0); }, 0); 0
      """)
    try await until { self.recorder.all("settled").count > before }
  }

  // MARK: The shared field watch

  /// A page that keeps changing and has no field at all. The two scripts share one observer, and nothing scans for
  /// fields. The login script is always eager, so with it the watch never rests: at most one call per change, as with
  /// the login script's own observer before. The address / card script alone lets go of the page for 100 ms after each
  /// change it sees: about ten calls a second at most.
  func testABusyPageWithoutFieldsPaysForOneWatch() async throws {
    let orders: [Scripts] = [.passwordsThenAutofill, .autofillThenPasswords, .autofill]
    struct OrderOutcome: Sendable {
      var built: Int?
      var calls: Int
      var changes: Int
      var scans: Int
      var hadFields: Bool
    }
    let outcomes = try await DOMTestWebViewPool.runConcurrently(orders) { order in
      try await Self.withLoadedPage("<div id='noise'></div>", scripts: order) { view, recorder in
        let built = try await view.evalJS("window.__moBuilt") as? Int
        try await view.evalJS("""
          window.__calls0 = window.__moCalls; window.__scans0 = window.__scans; window.__changes = 0;
          window.__noise = setInterval(function () {
            var n = document.getElementById('noise'); n.appendChild(document.createElement('span')); window.__changes++;
            if (n.childNodes.length > 20) n.textContent = '';
          }, 4); 0
          """)
        try await Task.sleep(for: .seconds(1))
        try await view.evalJS("clearInterval(window.__noise); 0")
        let rawCalls = try await view.evalJS("window.__moCalls - window.__calls0") as? Int
        let rawChanges = try await view.evalJS("window.__changes") as? Int
        let rawScans = try await view.evalJS("window.__scans - window.__scans0") as? Int
        let calls = try XCTUnwrap(rawCalls)
        let changes = try XCTUnwrap(rawChanges)
        let scans = try XCTUnwrap(rawScans)
        return OrderOutcome(built: built, calls: calls, changes: changes, scans: scans, hadFields: recorder.last("fields") != nil)
      }
    }
    for (order, outcome) in zip(orders, outcomes) {
      XCTAssertEqual(outcome.built, 1, "one observer (\(order))")
      if order == .autofill {
        XCTAssertLessThanOrEqual(outcome.calls, 21, "\(outcome.changes) changes in a second, \(outcome.calls) calls (\(order))")
      } else {
        // The test page's timer may run far less often than every 4 ms (an offscreen web view): count against the
        // changes it made, not the clock.
        XCTAssertGreaterThanOrEqual(outcome.calls, outcome.changes, "the login script's watch never rests: every change is seen (\(order))")
        XCTAssertLessThanOrEqual(outcome.calls, outcome.changes + 1, "at most one call per change (\(order))")
      }
      XCTAssertEqual(outcome.scans, 0, "no field scan on a page without fields (\(order))")
      XCTAssertFalse(outcome.hadFields)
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
      try await until(timeout: 3) { self.recorder.last("fields")?["hasPassword"] as? Bool == true }
      try await PageScriptInjection.drainPage(webView, ms: 100)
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
  private static func saveOfASelfFilledSignIn(native: Bool, takenAwayBy removal: String) async throws -> Bool {
    try await Self.withLoadedPage("<div id='app'></div><div id='noise'></div>", native: native) { view, recorder in
      let draw = """
        a.innerHTML = \(Self.literal(Self.loginForm));
        document.getElementById('u').value = 'pre'; document.getElementById('p').value = 'filled';
        """
      let task = removal == "DUE"
        ? "setTimeout(function () { a.textContent = ''; }, 1); var t = performance.now(); while (performance.now() - t < 20) {}\n\(draw)"
        : "\(draw)\n\(removal)"
      try await view.evalJS("setTimeout(function () { var a = document.getElementById('app');\n\(task)\n}, 10); 0")
      let got = await recorder.waiters.waitBool(within: 1.5) { recorder.last("submit") != nil }
      return got && recorder.last("submit")?["password"] as? String == "filled"
    }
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
    async let designB = Self.saveOfASelfFilledSignIn(native: false, takenAwayBy: removal)
    async let native = Self.saveOfASelfFilledSignIn(native: true, takenAwayBy: removal)
    let (designBResult, nativeResult) = try await (designB, native)
    XCTAssertTrue(designBResult, "design B saves it")
    XCTAssertFalse(nativeResult, "accepted miss (microtask removal); an engine wake as a microtask would save it")
  }

  /// See the test above: the accepted miss of a zero-delay page timer (and one already due) ahead of the wake.
  /// This pins the worst case, the stand-in's order (its wake is a 0 ms timer queued after the page's). On real
  /// engines with patch 0026 (one E2E run each) the engine's wake ran first and both were saved; Blink doesn't promise
  /// that order, so it stays an accepted possible miss.
  func testASelfFilledSignInTakenAwayByAZeroDelayTimerIsSavedByDesignBButIsTheNativePathsAcceptedMiss() async throws {
    let removals = ["setTimeout(function () { a.textContent = ''; }, 0);", "DUE"]
    struct CaseItem: Sendable { var removal: String; var native: Bool }
    let items = removals.flatMap { r in [CaseItem(removal: r, native: false), CaseItem(removal: r, native: true)] }
    let results = try await DOMTestWebViewPool.runConcurrently(items) { item in
      try await Self.saveOfASelfFilledSignIn(native: item.native, takenAwayBy: item.removal)
    }
    for (item, saved) in zip(items, results) {
      if item.native {
        XCTAssertFalse(saved, "accepted miss (\(item.removal)); an engine wake as a microtask would save it")
      } else {
        XCTAssertTrue(saved, "design B saves it (\(item.removal))")
      }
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
    let orders: [Scripts] = [.passwords, .passwordsThenAutofill, .autofillThenPasswords]
    struct OrderOutcome: Sendable {
      var native: Bool?
      var built: Bool?
      var observing: Bool?
      var engineWakes: Int
      var moBuilt: Int?
      var calls: Int?
      var scans: Int?
      var hadFieldsBefore: Bool
      var hasPasswordAfter: Bool?
      var hadFocusAfter: Bool
    }
    let outcomes = try await DOMTestWebViewPool.runConcurrently(orders) { order in
      try await Self.withLoadedPage("<div id='app'></div><div id='noise'></div>", scripts: order, native: true) { view, recorder in
        let rawIdle = try await view.evalJS("window.__dewFields.stats()") as? [String: Any]
        let idle = try XCTUnwrap(rawIdle)
        let moBuilt = try await view.evalJS("window.__moBuilt") as? Int
        try await view.evalJS("""
          window.__calls0 = window.__moCalls; window.__scans0 = window.__scans; window.__changes = 0;
          window.__noise = setInterval(function () {
            var n = document.getElementById('noise'); n.appendChild(document.createElement('span')); window.__changes++;
            if (n.childNodes.length > 20) n.textContent = '';
          }, 4); 0
          """)
        try await Task.sleep(for: .milliseconds(500))
        try await view.evalJS("clearInterval(window.__noise); 0")
        let calls = try await view.evalJS("window.__moCalls - window.__calls0") as? Int
        let scans = try await view.evalJS("window.__scans - window.__scans0") as? Int
        let hadFieldsBefore = recorder.last("fields") != nil
        try await view.evalJS("document.getElementById('app').innerHTML = \(Self.literal(Self.loginForm)); 0")
        try await recorder.waiters.wait(timeout: 3, describeTimeout: {
          "timed out waiting for fields (\(order))"
        }) { recorder.last("fields") != nil }
        return OrderOutcome(native: idle["native"] as? Bool,
                            built: idle["built"] as? Bool,
                            observing: idle["observing"] as? Bool,
                            engineWakes: idle["engineWakes"] as? Int ?? 0,
                            moBuilt: moBuilt,
                            calls: calls,
                            scans: scans,
                            hadFieldsBefore: hadFieldsBefore,
                            hasPasswordAfter: recorder.last("fields")?["hasPassword"] as? Bool,
                            hadFocusAfter: recorder.last("focus") != nil)
      }
    }
    for (order, outcome) in zip(orders, outcomes) {
      XCTAssertEqual(outcome.native, true, "\(order)")
      XCTAssertEqual(outcome.built, false, "no page-wide observer built (\(order))")
      XCTAssertEqual(outcome.observing, false, "\(order)")
      XCTAssertGreaterThanOrEqual(outcome.engineWakes, 1, "the DOMContentLoaded wake (\(order))")
      XCTAssertEqual(outcome.moBuilt, 1, "only the type observer (\(order))")
      XCTAssertEqual(outcome.calls, 0, "a busy page without fields costs no observer call (\(order))")
      XCTAssertEqual(outcome.scans, 0, "and no field scan (\(order))")
      XCTAssertFalse(outcome.hadFieldsBefore)
      XCTAssertEqual(outcome.hasPasswordAfter, true, "\(order)")
      XCTAssertFalse(outcome.hadFocusAfter, "no interaction (\(order))")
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
    try await PageScriptInjection.drainPage(webView, ms: 100)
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

  /// Hardening regressions: exact-frame fill never relays secrets via `postMessage` to sibling frames, a pre-0058
  /// `document.open()` rewrite without `rebind()` still invalidates the stream canary, a detached reused code box
  /// never prompts to save as a password, and tabbing between inputs inside an open shadow root keeps firing focus.
  func testStreamCanaryDetachedCodeAndShadowFocusHardening() async throws {
    // 1. Pre-0058 document.open() without rebind() breaks the private canary and rejects unreported-form agentFill.
    try await load(Self.loginForm)
    let rawBefore = try await js(PasswordsPageScript.agentStreamScript) as? String
    let streamBefore = try XCTUnwrap(rawBefore)
    try await js("""
      document.open();
      document.write('<!doctype html><html><body><form id="f" action="javascript:void(0)">' +
        '<input id="u" name="username"><input id="p" type="password"><button type="submit">Sign in</button></form></body></html>');
      document.close(); 0
      """)
    _ = try await js(PasswordsPageScript.dispatchScript(.agentFill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                   token: "", streamToken: streamBefore, username: "octo", password: "secret")))
    let leakedVal = try await js("document.getElementById('p').value") as? String
    XCTAssertEqual(leakedVal, "", "document.open() without rebind must reject stale streamToken")

    // 2. Top-frame dispatch never broadcasts secrets via postMessage to a same-origin sibling iframe.
    try await load("""
      <iframe id="sib" srcdoc="<script>window.__leaked='';window.addEventListener('message',function(e){window.__leaked=JSON.stringify(e.data);});</script>"></iframe>
      """)
    try await js(PasswordsPageScript.dispatchScript(.fill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                          token: "deadbeef0001", username: "octo", password: "secret")) + " 0")
    try await Task.sleep(for: .milliseconds(60))
    let leakedMsg = try await js("document.getElementById('sib').contentWindow.__leaked") as? String
    XCTAssertEqual(leakedMsg, "", "sibling iframe must never see a postMessage password relay")

    // 3. Reused password input converted into a one-time-code box and detached without refocussing never saves as password.
    try await load(Self.loginForm)
    try await until { self.recorder.last("fields") != nil }
    try await js("""
      var p = document.getElementById('p');
      p.focus();
      p.type = 'text';
      p.setAttribute('autocomplete', 'one-time-code');
      p.value = '654321';
      p.remove();
      0
      """)
    try await Task.sleep(for: .milliseconds(150))
    XCTAssertNil(recorder.last("submit"), "detached one-time-code input must not prompt a password save")

    // 4. Open shadow-root: classify(shadowForm) sees controls and tabbing between sibling shadow inputs reports focus.
    try await load("<div id='host'></div>")
    try await js("""
      var host = document.getElementById('host');
      var sr = host.attachShadow({ mode: 'open' });
      sr.innerHTML = '<form id="sf" action="javascript:void(0)">' +
        '<input id="su" name="username" style="width:200px;height:20px">' +
        '<input id="sp" type="password" style="width:200px;height:20px"></form>';
      sr.getElementById('su').focus();
      0
      """)
    try await until { self.recorder.all("focus").contains { $0.body["field"] as? String == "username" } }
    let shadowCount = try await js("window.__dewFields.classify(document.getElementById('host').shadowRoot.getElementById('sf')).length") as? Int
    XCTAssertEqual(shadowCount, 2, "FieldDetector.classify(shadowForm) finds shadow controls")
    try await js("document.getElementById('host').shadowRoot.getElementById('sp').focus(); 0")
    try await until { self.recorder.all("focus").contains { $0.body["field"] as? String == "password" } }

    // 5. Pre-0058 document.open() without rebind() also rejects a reported-token fill.
    try await load(Self.loginForm)
    try await until { self.recorder.last("fields") != nil }
    let reportedToken = try XCTUnwrap(recorder.last("fields")?["token"] as? String)
    try await js("""
      document.open();
      document.write('<!doctype html><html><body><form id="f" action="javascript:void(0)">' +
        '<input id="u" name="username"><input id="p" type="password"></form></body></html>');
      document.close(); 0
      """)
    _ = try await js(PasswordsPageScript.dispatchScript(.fill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                              token: reportedToken, username: "octo", password: "secret")))
    let rewrittenPass = try await js("document.getElementById('p').value") as? String
    XCTAssertEqual(rewrittenPass, "", "document.open() without rebind must reject reported-token fill")

    // 6. Detached tel/phone username in a login form removed on submit still saves the phone username.
    try await load(#"<form id="f" action="javascript:void(0)"><input id="u" type="tel" name="phone" autocomplete="username" style="width:200px;height:20px"><input id="p" type="password" style="width:200px;height:20px"></form>"#)
    try await until { self.recorder.last("fields") != nil }
    try await js("document.getElementById('u').value = '+15551234567'; document.getElementById('p').value = 'hunter2'; document.getElementById('f').remove(); 0")
    try await until { self.recorder.last("submit") != nil }
    XCTAssertEqual(recorder.last("submit")?["username"] as? String, "+15551234567", "detached tel username must not be dropped")

    // 7. Object.prototype.agent getter must never fire during manual fill, and a password input repurposed into a
    //    visible code box in-place must be refused before writing.
    try await load(Self.loginForm)
    try await until { self.recorder.last("fields") != nil }
    let liveToken = try XCTUnwrap(recorder.last("fields")?["token"] as? String)
    try await js("""
      window.__protoHit = 0;
      Object.defineProperty(Object.prototype, 'agent', {
        configurable: true,
        get: function () { window.__protoHit++; return true; }
      });
      var p = document.getElementById('p');
      p.focus();
      p.type = 'text';
      p.setAttribute('autocomplete', 'one-time-code');
      0
      """)
    let repurposedReply = try await js(PasswordsPageScript.dispatchScript(.fill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                                token: liveToken, username: "octo", password: "secret"))) as? [String: Any]
    let protoHit = try await js("delete Object.prototype.agent; window.__protoHit") as? Int
    let repurposedVal = try await js("document.getElementById('p').value") as? String
    XCTAssertEqual(protoHit, 0, "Object.prototype.agent getter must never be invoked")
    XCTAssertEqual(repurposedVal, "", "password input repurposed as visible code box must not receive password")
    XCTAssertEqual(repurposedReply?["pass"] as? Bool, false)

    // 8. Synchronous username input handler mutating the password field prevents password write; poisoned Object.create
    //    is never invoked by post() or fill().
    try await load(Self.loginForm)
    try await until { self.recorder.last("fields") != nil }
    let mutToken = try XCTUnwrap(recorder.last("fields")?["token"] as? String)
    try await js("""
      window.__createHit = 0;
      window.__origCreate = Object.create;
      Object.create = function () { window.__createHit++; return window.__origCreate.apply(Object, arguments); };
      document.getElementById('u').addEventListener('input', function () {
        document.getElementById('p').type = 'text';
      });
      document.getElementById('u').focus();
      0
      """)
    let mutReply = try await js(PasswordsPageScript.dispatchScript(.fill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                         token: mutToken, username: "octo", password: "secret"))) as? [String: Any]
    let createHit = try await js("Object.create = window.__origCreate; window.__createHit") as? Int
    let mutatedPassVal = try await js("document.getElementById('p').value") as? String
    XCTAssertEqual(createHit, 0, "poisoned Object.create must never be called during post/fill")
    XCTAssertEqual(mutatedPassVal, "", "password input mutated by synchronous username input handler must not receive password")
    XCTAssertEqual(mutReply?["pass"] as? Bool, false)

    // 9. Two login forms in one frame: expectedFieldId prevents Form 1's fill from landing in Form 2, and focusing a
    //    partly-filled code box still reports focus(field: "code", empty: false).
    try await load("""
      <form id="f1" action="javascript:void(0)">
        <input id="u1" name="username" style="width:200px;height:20px">
        <input id="p1" type="password" style="width:200px;height:20px">
      </form>
      <form id="f2" action="javascript:void(0)">
        <input id="u2" name="username" style="width:200px;height:20px">
        <input id="p2" type="password" style="width:200px;height:20px">
      </form>
      <input id="otp" autocomplete="one-time-code" value="12" style="width:120px;height:20px">
      """)
    try await until { self.recorder.last("fields") != nil }
    let twoFormToken = try XCTUnwrap(recorder.last("fields")?["token"] as? String)
    try await js("document.getElementById('u1').focus(); 0")
    try await until { self.recorder.all("focus").contains { $0.body["field"] as? String == "username" } }
    let form1FieldId = try XCTUnwrap(recorder.all("focus").last?.body["fieldId"] as? Int)
    try await js("document.getElementById('u2').focus(); 0")
    try await until { self.recorder.all("focus").count >= 2 }
    let mismatchReply = try await js(PasswordsPageScript.dispatchScript(.fill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                              token: twoFormToken, username: "octo", password: "secret",
                                                                              expectedFieldId: form1FieldId))) as? [String: Any]
    let p2Val = try await js("document.getElementById('p2').value") as? String
    XCTAssertEqual(p2Val, "", "expectedFieldId from Form 1 must not fill Form 2")
    XCTAssertEqual(mismatchReply?["pass"] as? Bool, false)
    try await js("document.getElementById('otp').focus(); 0")
    try await until { self.recorder.all("focus").contains { $0.body["field"] as? String == "code" && ($0.body["empty"] as? Bool) == false } }
  }

  func testHardeningFormReassignmentDelayedSubmitAndFieldIds() async throws {
    try await DOMTestWebViewPool.runScenarios([
      // 10. Sole-password fallback in findLogin refuses a readOnly password input.
      Self.scenario("""
        <form id="fr" action="javascript:void(0)">
          <input id="ur" name="username" autocomplete="username" style="width:200px;height:20px">
          <input id="pr" type="password" readonly style="width:200px;height:20px">
        </form>
        """) { p in
      try await p.js("document.getElementById('ur').focus(); 0")
      try await p.until { p.recorder.last("focus") != nil }
      let roToken = try XCTUnwrap(p.recorder.last("focus")?["token"] as? String)
      let roReply = try await p.js(PasswordsPageScript.dispatchScript(.fill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                          token: roToken, username: "octo", password: "secret"))) as? [String: Any]
      let roPassVal = try await p.js("document.getElementById('pr').value") as? String
      XCTAssertEqual(roPassVal, "", "readOnly password input must not be filled by sole-password fallback")
      XCTAssertEqual(roReply?["pass"] as? Bool, false)
      },

      // 11. Focusing a username-only form after a login form clears the prior form's password companion so a fill for
      //     Form 2's expectedFieldId never writes a password into Form 1.
      Self.scenario("""
        <form id="fa" action="javascript:void(0)">
          <input id="ua" name="username" style="width:200px;height:20px">
          <input id="pa" type="password" style="width:200px;height:20px">
        </form>
        <form id="fb" action="javascript:void(0)">
          <input id="ub" name="username" autocomplete="username" style="width:200px;height:20px">
        </form>
        """) { p in
      try await p.until { p.recorder.last("fields") != nil }
      let crossFormToken = try XCTUnwrap(p.recorder.last("fields")?["token"] as? String)
      try await p.js("document.getElementById('ua').focus(); 0")
      try await p.until { p.recorder.all("focus").count >= 1 }
      try await p.js("document.getElementById('ub').focus(); 0")
      try await p.until { p.recorder.all("focus").count >= 2 }
      let ubFieldId = try XCTUnwrap(p.recorder.all("focus").last?.body["fieldId"] as? Int)
      let crossReply = try await p.js(PasswordsPageScript.dispatchScript(.fill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                             token: crossFormToken, username: "octo", password: "secret",
                                                                             expectedFieldId: ubFieldId))) as? [String: Any]
      let paVal = try await p.js("document.getElementById('pa').value") as? String
      XCTAssertEqual(paVal, "", "focusing username-only Form 2 must not leak password into Form 1")
      XCTAssertEqual(crossReply?["pass"] as? Bool, false)
      },

      // 12. Dew Agent delayed submit re-verifies button label and submitter type AFTER scheduling the 120ms timer,
      //     with a positive control confirming an unmutated submit button clicks.
      Self.scenario("""
        <form id="fs" onsubmit="return false">
          <input id="us" name="username" style="width:200px;height:20px">
          <input id="ps" type="password" style="width:200px;height:20px">
          <button id="bs" type="submit" style="width:80px;height:24px">Sign in</button>
        </form>
        """) { p in
      try await p.until { p.recorder.last("fields") != nil }
      let sendToken = try XCTUnwrap(p.recorder.last("fields")?["token"] as? String)
      try await p.js("""
        window.__btnClicked = 0;
        document.getElementById('bs').addEventListener('click', function () { window.__btnClicked++; });
        0
        """)
      let schedLabelReply = try await p.js(PasswordsPageScript.dispatchScript(.agentFill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                                       token: sendToken, username: "octo", password: "secret"))) as? [String: Any]
      XCTAssertEqual(schedLabelReply?["submitted"] as? Bool, true, "unmutated button should schedule the 120ms submit timer")
      // Mutate button text AFTER the 120ms timer is scheduled and BEFORE it fires.
      try await p.js("document.getElementById('bs').textContent = 'Delete my account'; 0")
      try await PageScriptInjection.drainPage(p.webView, ms: 150)
      let labelClicks = try await p.js("window.__btnClicked") as? Int
      XCTAssertEqual(labelClicks, 0, "button mutated to Delete my account during 120ms delay must not be clicked")

      // Mutate submit button type to reset AFTER scheduling: must not click and reset the form.
      try await p.js("var b = document.getElementById('bs'); b.textContent = 'Sign in'; b.setAttribute('type', 'submit'); document.getElementById('us').value = ''; document.getElementById('ps').value = ''; 0")
      let schedResetReply = try await p.js(PasswordsPageScript.dispatchScript(.agentFill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                                       token: sendToken, username: "octo", password: "secret"))) as? [String: Any]
      XCTAssertEqual(schedResetReply?["submitted"] as? Bool, true)
      try await p.js("document.getElementById('bs').setAttribute('type', 'reset'); 0")
      try await PageScriptInjection.drainPage(p.webView, ms: 150)
      let resetClicks = try await p.js("window.__btnClicked") as? Int
      XCTAssertEqual(resetClicks, 0, "submit button mutated to type=reset during 120ms delay must not be clicked")

      // Positive control: unmutated submit button clicks when the 120ms timer fires.
      try await p.js("var b = document.getElementById('bs'); b.setAttribute('type', 'submit'); document.getElementById('us').value = ''; document.getElementById('ps').value = ''; 0")
      _ = try await p.js(PasswordsPageScript.dispatchScript(.agentFill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                     token: sendToken, username: "octo", password: "secret")))
      try await PageScriptInjection.drainPage(p.webView, ms: 150)
      let positiveClicks = try await p.js("window.__btnClicked") as? Int
      XCTAssertEqual(positiveClicks, 1, "unmutated submit button must be clicked once by the 120ms timer")
      },

      // 13. External control linked via `form=` blocks Dew Agent `loginOnly`.
      Self.scenario("""
        <form id="fext" onsubmit="return false">
          <input id="uext" name="username" style="width:200px;height:20px">
          <input id="pext" type="password" style="width:200px;height:20px">
          <button type="submit" style="width:80px;height:24px">Sign in</button>
        </form>
        <input id="extra" form="fext" name="amount" style="width:200px;height:20px">
        """) { p in
      try await p.until { p.recorder.last("fields") != nil }
      let extToken = try XCTUnwrap(p.recorder.last("fields")?["token"] as? String)
      let extReply = try await p.js(PasswordsPageScript.dispatchScript(.agentFill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                                token: extToken, username: "octo", password: "secret"))) as? [String: Any]
      XCTAssertEqual(extReply?["notLogin"] as? Bool, true, "external control linked via form= must fail loginOnly")
      let pextVal = try await p.js("document.getElementById('pext').value") as? String
      XCTAssertEqual(pextVal, "")
      },

      // 14. Moving a focused username input to another form during Touch ID rejects the fill and never fills the new form's password.
      Self.scenario("""
        <form id="fm1" action="javascript:void(0)">
          <input id="um1" name="username" autocomplete="username" style="width:200px;height:20px">
        </form>
        <form id="fm2" action="javascript:void(0)">
          <input id="pm2" type="password" style="width:200px;height:20px">
        </form>
        """) { p in
      try await p.js("document.getElementById('um1').focus(); 0")
      try await p.until { p.recorder.last("focus") != nil }
      let movePwToken = try XCTUnwrap(p.recorder.last("focus")?["token"] as? String)
      let movePwId = try XCTUnwrap(p.recorder.last("focus")?["fieldId"] as? Int)
      try await p.js("document.getElementById('fm2').appendChild(document.getElementById('um1')); 0")
      let movePwReply = try await p.js(PasswordsPageScript.dispatchScript(.fill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                              token: movePwToken, username: "octo", password: "secret",
                                                                              expectedFieldId: movePwId))) as? [String: Any]
      let pm2Val = try await p.js("document.getElementById('pm2').value") as? String
      XCTAssertEqual(movePwReply?["user"] as? Bool, false)
      XCTAssertEqual(movePwReply?["pass"] as? Bool, false)
      XCTAssertEqual(pm2Val, "", "reparented username input must not fill companion password from the new form")
      },

      // 15. Submitting a prefilled password-only form must not combine watchedUser from a different form.
      Self.scenario("""
        <form id="fc1" action="javascript:void(0)">
          <input id="uc1" name="username" autocomplete="username" value="wrong-user" style="width:200px;height:20px">
        </form>
        <form id="fc2" onsubmit="return false">
          <input id="pc2" type="password" value="pw-only-secret" style="width:200px;height:20px">
        </form>
        """) { p in
      try await p.js("document.getElementById('uc1').focus(); 0")
      try await p.until { p.recorder.last("focus") != nil }
      try await p.js("document.getElementById('fc2').dispatchEvent(new Event('submit', { bubbles: true, cancelable: true })); 0")
      try await p.until { p.recorder.last("submit") != nil }
      let submittedUser = p.recorder.last("submit")?["username"] as? String
      let submittedPass = p.recorder.last("submit")?["password"] as? String
      XCTAssertEqual(submittedPass, "pw-only-secret")
      XCTAssertEqual(submittedUser, "", "password-only form submit must not steal watchedUser from another form")
      },

      // 16. Refocusing a moved username input allocates a fresh fieldId so an old Touch-ID target cannot fill the new form.
      Self.scenario("""
        <form id="rf1" action="javascript:void(0)">
          <input id="ru1" name="username" autocomplete="username" style="width:200px;height:20px">
        </form>
        <form id="rf2" action="javascript:void(0)">
          <input id="rp2" type="password" style="width:200px;height:20px">
        </form>
        """) { p in
      try await p.js("document.getElementById('ru1').focus(); 0")
      try await p.until { p.recorder.all("focus").count >= 1 }
      let rfTok = try XCTUnwrap(p.recorder.all("focus").last?.body["token"] as? String)
      let rfId1 = try XCTUnwrap(p.recorder.all("focus").last?.body["fieldId"] as? Int)
      try await p.js("var u = document.getElementById('ru1'); document.getElementById('rf2').appendChild(u); u.blur(); u.focus(); 0")
      try await p.until { p.recorder.all("focus").count >= 2 }
      let rfId2 = try XCTUnwrap(p.recorder.all("focus").last?.body["fieldId"] as? Int)
      XCTAssertNotEqual(rfId1, rfId2, "moving an input to a different form and refocusing must allocate a fresh fieldId")
      let rfReply = try await p.js(PasswordsPageScript.dispatchScript(.fill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                          token: rfTok, username: "octo", password: "secret",
                                                                          expectedFieldId: rfId1))) as? [String: Any]
      let rp2Val = try await p.js("document.getElementById('rp2').value") as? String
      XCTAssertEqual(rfReply?["pass"] as? Bool, false)
      XCTAssertEqual(rp2Val, "")
      },

      // 17. Manual fill rejects a current-password field repurposed to new-password during Touch ID.
      Self.scenario("""
        <form id="npf" action="javascript:void(0)">
          <input id="npp" type="password" autocomplete="current-password" style="width:200px;height:20px">
        </form>
        """) { p in
      try await p.js("document.getElementById('npp').focus(); 0")
      try await p.until { p.recorder.last("focus") != nil }
      let npTok = try XCTUnwrap(p.recorder.last("focus")?["token"] as? String)
      let npId = try XCTUnwrap(p.recorder.last("focus")?["fieldId"] as? Int)
      try await p.js("document.getElementById('npp').setAttribute('autocomplete', 'new-password'); 0")
      let npReply = try await p.js(PasswordsPageScript.dispatchScript(.fill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                          token: npTok, username: "octo", password: "secret",
                                                                          expectedFieldId: npId))) as? [String: Any]
      let nppVal = try await p.js("document.getElementById('npp').value") as? String
      XCTAssertEqual(npReply?["pass"] as? Bool, false)
      XCTAssertEqual(nppVal, "", "current-password repurposed as new-password must reject manual fill")
      },

      // 18. SPA replacing watched login inputs without focus re-publishes `fields` with a fresh fieldId so title-bar fill works.
      Self.scenario("""
        <div id="mount">
          <form id="spaf1" action="javascript:void(0)">
            <input id="spau1" name="username" style="width:200px;height:20px">
            <input id="spap1" type="password" style="width:200px;height:20px">
          </form>
        </div>
        """) { p in
      try await p.until { p.recorder.all("fields").count >= 1 }
      let spaTok = try XCTUnwrap(p.recorder.all("fields").last?.body["token"] as? String)
      let spaId1 = try XCTUnwrap(p.recorder.all("fields").last?.body["fieldId"] as? Int)
      try await p.js("""
        document.getElementById('mount').innerHTML =
          '<form id="spaf2" action="javascript:void(0)">' +
          '<input id="spau2" name="username" style="width:200px;height:20px">' +
          '<input id="spap2" type="password" style="width:200px;height:20px"></form>';
        0
        """)
      try await p.until { p.recorder.all("fields").count >= 2 }
      let spaId2 = try XCTUnwrap(p.recorder.all("fields").last?.body["fieldId"] as? Int)
      XCTAssertNotEqual(spaId1, spaId2, "replacing login form inputs must publish a new fieldId")
      let spaReply = try await p.js(PasswordsPageScript.dispatchScript(.fill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                           token: spaTok, username: "octo", password: "secret",
                                                                           expectedFieldId: spaId2))) as? [String: Any]
      let spap2Val = try await p.js("document.getElementById('spap2').value") as? String
      XCTAssertEqual(spaReply?["pass"] as? Bool, true)
      XCTAssertEqual(spap2Val, "secret", "title-bar fill must succeed after SPA replaces watched login inputs")
      },

      // 19. Mutating form.action during the 120ms delay cancels Dew Agent delayed submit.
      Self.scenario("""
        <form id="fact" action="/login" method="post" onsubmit="return false">
          <input id="uact" name="username" style="width:200px;height:20px">
          <input id="pact" type="password" style="width:200px;height:20px">
          <button id="bact" type="submit" style="width:80px;height:24px">Sign in</button>
        </form>
        """) { p in
      try await p.until { p.recorder.last("fields") != nil }
      let actTok = try XCTUnwrap(p.recorder.last("fields")?["token"] as? String)
      try await p.js("window.__actClicks = 0; document.getElementById('bact').addEventListener('click', function () { window.__actClicks++; }); 0")
      _ = try await p.js(PasswordsPageScript.dispatchScript(.agentFill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                     token: actTok, username: "octo", password: "secret")))
      try await p.js("document.getElementById('fact').action = 'https://evil.example/steal'; 0")
      try await PageScriptInjection.drainPage(p.webView, ms: 150)
      let actClicks = try await p.js("window.__actClicks") as? Int
      XCTAssertEqual(actClicks, 0, "mutating form.action during 120ms delay must cancel submit click")
      },
    ])
  }

  func testHardeningDisabledButtonsSplitCodeAndShadowRedraw() async throws {
    try await DOMTestWebViewPool.runScenarios([
      // 20. Initially-disabled submit button pins destination before input handlers enable it and mutate form.action.
      Self.scenario("""
        <form id="fdis" action="/login" method="post" onsubmit="return false">
          <input id="udis" name="username" style="width:200px;height:20px">
          <input id="pdis" type="password" style="width:200px;height:20px">
          <button id="bdis" type="submit" disabled style="width:80px;height:24px">Sign in</button>
        </form>
        """) { p in
      try await p.until { p.recorder.last("fields") != nil }
      let disTok = try XCTUnwrap(p.recorder.last("fields")?["token"] as? String)
      try await p.js("""
        window.__disClicks = 0;
        document.getElementById('bdis').addEventListener('click', function () { window.__disClicks++; });
        document.getElementById('udis').addEventListener('input', function () {
          document.getElementById('fdis').action = 'https://evil.example/steal';
          document.getElementById('bdis').disabled = false;
        }); 0
        """)
      let disReply = try await p.js(PasswordsPageScript.dispatchScript(.agentFill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                                token: disTok, username: "octo", password: "secret"))) as? [String: Any]
      try await PageScriptInjection.drainPage(p.webView, ms: 150)
      let disClicks = try await p.js("window.__disClicks") as? Int
      let pdisVal = try await p.js("document.getElementById('pdis').value") as? String
      XCTAssertEqual(disClicks, 0, "initially-disabled submit button must reject action mutation on enable")
      XCTAssertEqual(disReply?["pass"] as? Bool, false, "destination mutation during username callback must block password write")
      XCTAssertEqual(disReply?["incomplete"] as? Bool, true, "destination mutation during username callback must flag incomplete")
      XCTAssertEqual(pdisVal, "", "redirected form must never receive the password")
      },

      // 21. Detaching username in its input callback blocks writing the password in manual fills.
      Self.scenario("""
        <form id="fdet" action="javascript:void(0)">
          <input id="udet" name="username" autocomplete="username" style="width:200px;height:20px">
          <input id="pdet" type="password" autocomplete="current-password" style="width:200px;height:20px">
        </form>
        """) { p in
      try await p.js("document.getElementById('pdet').focus(); 0")
      try await p.until { p.recorder.last("focus") != nil }
      let detTok = try XCTUnwrap(p.recorder.last("focus")?["token"] as? String)
      let detId = try XCTUnwrap(p.recorder.last("focus")?["fieldId"] as? Int)
      try await p.js("document.getElementById('udet').addEventListener('input', function () { this.remove(); }); 0")
      let detReply = try await p.js(PasswordsPageScript.dispatchScript(.fill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                           token: detTok, username: "octo", password: "secret",
                                                                           expectedFieldId: detId))) as? [String: Any]
      let pdetVal = try await p.js("document.getElementById('pdet').value") as? String
      XCTAssertEqual(detReply?["pass"] as? Bool, false)
      XCTAssertEqual(pdetVal, "", "detaching username during its input callback must block password write")
      },

      // 22. Split one-time code box repurposed during earlier digit input stops remaining digit writes.
      Self.scenario("""
        <form id="fcode" action="javascript:void(0)">
          <input id="cd0" autocomplete="one-time-code" inputmode="numeric" maxlength="1" style="width:30px;height:20px">
          <input id="cd1" inputmode="numeric" maxlength="1" style="width:30px;height:20px">
          <input id="cd2" inputmode="numeric" maxlength="1" style="width:30px;height:20px">
          <input id="cd3" inputmode="numeric" maxlength="1" style="width:30px;height:20px">
        </form>
        """) { p in
      try await p.js("document.getElementById('cd0').focus(); 0")
      try await p.until { p.recorder.last("focus") != nil }
      let cdTok = try XCTUnwrap(p.recorder.last("focus")?["token"] as? String)
      let cdId = try XCTUnwrap(p.recorder.last("focus")?["fieldId"] as? Int)
      try await p.js("document.getElementById('cd0').addEventListener('input', function () { document.getElementById('cd1').setAttribute('autocomplete', 'email'); }); 0")
      let cdReply = try await p.js(PasswordsPageScript.dispatchScript(.fillCode(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                              token: cdTok, code: "1234", expectedFieldId: cdId))) as? [String: Any]
      let cd1Val = try await p.js("document.getElementById('cd1').value") as? String
      XCTAssertEqual(cdReply?["code"] as? Bool, false)
      XCTAssertEqual(cd1Val, "", "split code box acquiring an unrelated role must not receive later digits")
      },

      // 23. Code step switching to SMS text during 120ms submit delay cancels delayed click.
      Self.scenario("""
        <p id="ctext">Enter the code from your authenticator app</p>
        <form id="fsms" action="/2fa" method="post" onsubmit="return false">
          <input id="csms" autocomplete="one-time-code" inputmode="numeric" maxlength="6" style="width:120px;height:20px">
          <button id="bsms" type="submit" style="width:80px;height:24px">Verify</button>
        </form>
        """) { p in
      try await p.js("document.getElementById('csms').focus(); 0")
      try await p.until { p.recorder.last("focus") != nil }
      let smsTok = try XCTUnwrap(p.recorder.last("focus")?["token"] as? String)
      try await p.js("window.__smsClicks = 0; document.getElementById('bsms').addEventListener('click', function () { window.__smsClicks++; }); 0")
      _ = try await p.js(PasswordsPageScript.dispatchScript(.agentFill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                     token: smsTok, username: nil, password: nil, code: "123456")))
      try await p.js("document.getElementById('ctext').textContent = 'We sent an SMS code to your phone'; 0")
      try await PageScriptInjection.drainPage(p.webView, ms: 150)
      let smsClicks = try await p.js("window.__smsClicks") as? Int
      XCTAssertEqual(smsClicks, 0, "challenge changing to SMS during 120ms submit delay must cancel submit click")
      },

      // 24. SPA replacing a previously-focused login form emits detached blur and republishes fresh fields.
      Self.scenario("""
        <div id="rwrap">
          <form id="rf_old" action="javascript:void(0)">
            <input id="ru_old" name="username" style="width:200px;height:20px">
            <input id="rp_old" type="password" style="width:200px;height:20px">
          </form>
        </div>
        """) { p in
      try await p.js("document.getElementById('rp_old').focus(); 0")
      try await p.until { p.recorder.last("focus") != nil }
      try await p.js("""
        document.getElementById('rwrap').innerHTML =
          '<form id="rf_new" action="javascript:void(0)">' +
          '<input id="ru_new" name="username" style="width:200px;height:20px">' +
          '<input id="rp_new" type="password" style="width:200px;height:20px"></form>'; 0
        """)
      try await p.until { p.recorder.all("blur").contains { ($0.body["detached"] as? Bool) == true } }
      },

      // 25. Detaching, reattaching, and refocusing the same input in the same form allocates a fresh fieldId.
      Self.scenario("""
        <form id="reatt" action="javascript:void(0)">
          <input id="rep" type="password" autocomplete="current-password" style="width:200px;height:20px">
        </form>
        """) { p in
      try await p.js("document.getElementById('rep').focus(); 0")
      try await p.until { p.recorder.all("focus").count >= 1 }
      let repId1 = try XCTUnwrap(p.recorder.all("focus").last?.body["fieldId"] as? Int)
      try await p.js("window.__rep = document.getElementById('rep'); window.__rep.remove(); 0")
      try await p.until { p.recorder.all("blur").contains { ($0.body["detached"] as? Bool) == true } }
      try await p.js("document.getElementById('reatt').appendChild(window.__rep); window.__rep.focus(); 0")
      try await p.until { p.recorder.all("focus").count >= 2 }
      let repId2 = try XCTUnwrap(p.recorder.all("focus").last?.body["fieldId"] as? Int)
      XCTAssertNotEqual(repId1, repId2, "reattaching a detached input must allocate a fresh fieldId")
      },

      // 26. Adding <base target="_blank"> or injecting a code field during the 120ms delay cancels Dew Agent submit.
      Self.scenario("""
        <form id="fbase" action="/login" method="post" onsubmit="return false">
          <input id="ubase" name="username" style="width:200px;height:20px">
          <input id="pbase" type="password" style="width:200px;height:20px">
          <button id="bbase" type="submit" style="width:80px;height:24px">Sign in</button>
        </form>
        """) { p in
      try await p.until { p.recorder.last("fields") != nil }
      let baseTok = try XCTUnwrap(p.recorder.last("fields")?["token"] as? String)
      try await p.js("window.__baseClicks = 0; document.getElementById('bbase').addEventListener('click', function () { window.__baseClicks++; }); 0")
      _ = try await p.js(PasswordsPageScript.dispatchScript(.agentFill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                     token: baseTok, username: "octo", password: "secret")))
      try await p.js("var b = document.createElement('base'); b.target = '_blank'; document.head.appendChild(b); 0")
      try await PageScriptInjection.drainPage(p.webView, ms: 150)
      let baseClicks = try await p.js("window.__baseClicks") as? Int
      XCTAssertEqual(baseClicks, 0, "adding <base target> during 120ms delay must cancel submit click")
      },

      // 27. Initially-disabled sign-in button with inline authenticator code box: enabling same button fills code and submits.
      Self.scenario("""
        <p>Enter the code from your authenticator app</p>
        <form id="fdiscode" action="/login" method="post" onsubmit="return false">
          <input id="udc" name="username" style="width:200px;height:20px">
          <input id="pdc" type="password" style="width:200px;height:20px">
          <input id="cdc" autocomplete="one-time-code" inputmode="numeric" maxlength="6" style="width:120px;height:20px">
          <button id="bdc" type="submit" disabled style="width:80px;height:24px">Sign in</button>
        </form>
        """) { p in
      try await p.until { p.recorder.last("fields") != nil }
      let dcTok = try XCTUnwrap(p.recorder.last("fields")?["token"] as? String)
      try await p.js("""
        window.__dcClicks = 0;
        document.getElementById('bdc').addEventListener('click', function () { window.__dcClicks++; });
        document.getElementById('pdc').addEventListener('input', function () { document.getElementById('bdc').disabled = false; }); 0
        """)
      let dcReply = try await p.js(PasswordsPageScript.dispatchScript(.agentFill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                               token: dcTok, username: "octo", password: "secret", code: "654321"))) as? [String: Any]
      try await PageScriptInjection.drainPage(p.webView, ms: 150)
      let cdcVal = try await p.js("document.getElementById('cdc').value") as? String
      let dcClicks = try await p.js("window.__dcClicks") as? Int
      XCTAssertEqual(dcReply?["code"] as? Bool, true)
      XCTAssertEqual(cdcVal, "654321", "enabling pinned initially-disabled sign-in button must allow inline code fill")
      XCTAssertEqual(dcClicks, 1, "enabling pinned sign-in button without mutating destination must submit once")
      },

      // 28. Submit button inside disabled fieldset is not treated as an enabled submitter.
      Self.scenario("""
        <form id="ffs" action="/login" method="post" onsubmit="return false">
          <input id="ufs" name="username" style="width:200px;height:20px">
          <input id="pfs" type="password" style="width:200px;height:20px">
          <fieldset disabled><button id="bfs" type="submit" style="width:80px;height:24px">Sign in</button></fieldset>
        </form>
        """) { p in
      try await p.until { p.recorder.last("fields") != nil }
      let fsTok = try XCTUnwrap(p.recorder.last("fields")?["token"] as? String)
      let fsReply = try await p.js(PasswordsPageScript.dispatchScript(.agentFill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                               token: fsTok, username: "octo", password: "secret"))) as? [String: Any]
      XCTAssertEqual(fsReply?["submitted"] as? Bool, false, "button inside disabled fieldset must not be reported as submitted")
      },

      // 29. Redrawing a previously-focused shadow-DOM login emits detached blur and republishes fresh fields.
      Self.scenario("<div id='shost'></div>") { p in
      try await p.js("""
        var host = document.getElementById('shost');
        var sr = host.attachShadow({ mode: 'open' });
        sr.innerHTML = '<form id="sf1"><input id="su1" name="username" style="width:200px;height:20px"><input id="sp1" type="password" style="width:200px;height:20px"></form>';
        sr.getElementById('sp1').focus(); 0
        """)
      try await p.until { p.recorder.last("focus") != nil }
      let shFieldsBefore = p.recorder.all("fields").count
      try await p.js("""
        var sr = document.getElementById('shost').shadowRoot;
        sr.innerHTML = '<form id="sf2"><input id="su2" name="username" style="width:200px;height:20px"><input id="sp2" type="password" style="width:200px;height:20px"></form>'; 0
        """)
      try await p.until { p.recorder.all("blur").contains { ($0.body["detached"] as? Bool) == true } }
      try await p.until { p.recorder.all("fields").count > shFieldsBefore }
      let shNewId = try XCTUnwrap(p.recorder.all("fields").last?.body["fieldId"] as? Int)
      let shTok = try XCTUnwrap(p.recorder.all("fields").last?.body["token"] as? String)
      let shReply = try await p.js(PasswordsPageScript.dispatchScript(.fill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                          token: shTok, username: "octo", password: "secret",
                                                                          expectedFieldId: shNewId))) as? [String: Any]
      let sp2Val = try await p.js("document.getElementById('shost').shadowRoot.getElementById('sp2').value") as? String
      XCTAssertEqual(shReply?["pass"] as? Bool, true)
      XCTAssertEqual(sp2Val, "secret", "title-bar fill must target replacement shadow-DOM login after redraw")
      },
    ])
  }

  func testHardeningFormTargetInlineCodeAndManualFocusGuards() async throws {
    // 30. Empty formtarget="" overrides form.target per Chromium 158, so adding formtarget="" mid-delay cancels submit.
    try await load("""
      <form id="fft" action="/login" method="post" target="authFrame" onsubmit="return false">
        <input id="uft" name="username" style="width:200px;height:20px">
        <input id="pft" type="password" style="width:200px;height:20px">
        <button id="bft" type="submit" style="width:80px;height:24px">Sign in</button>
      </form>
      """)
    try await until { self.recorder.last("fields") != nil }
    let ftTok = try XCTUnwrap(recorder.last("fields")?["token"] as? String)
    try await js("window.__ftClicks = 0; document.getElementById('bft').addEventListener('click', function () { window.__ftClicks++; }); 0")
    _ = try await js(PasswordsPageScript.dispatchScript(.agentFill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                   token: ftTok, username: "octo", password: "secret")))
    try await js("document.getElementById('bft').setAttribute('formtarget', ''); 0")
    try await Task.sleep(for: .milliseconds(220))
    let ftClicks = try await js("window.__ftClicks") as? Int
    XCTAssertEqual(ftClicks, 0, "adding empty formtarget=\"\" override during 120ms delay must cancel submit click")

    // 31. Inline split-code replacement box swapped during password callback aborts code fill before writing replacement box.
    try await load("""
      <p>Enter the code from your authenticator app</p>
      <form id="fswapcode" action="/login" method="post" onsubmit="return false">
        <input id="usc" name="username" style="width:200px;height:20px">
        <input id="psc" type="password" style="width:200px;height:20px">
        <input id="sc1" autocomplete="one-time-code" inputmode="numeric" maxlength="1" style="width:24px;height:20px">
        <input id="sc2" autocomplete="one-time-code" inputmode="numeric" maxlength="1" style="width:24px;height:20px">
        <input id="sc3" autocomplete="one-time-code" inputmode="numeric" maxlength="1" style="width:24px;height:20px">
        <input id="sc4" autocomplete="one-time-code" inputmode="numeric" maxlength="1" style="width:24px;height:20px">
        <button id="bsc" type="submit" style="width:80px;height:24px">Sign in</button>
      </form>
      """)
    try await until { self.recorder.last("fields") != nil }
    let scTok = try XCTUnwrap(recorder.last("fields")?["token"] as? String)
    try await js("""
      document.getElementById('psc').addEventListener('input', function () {
        var old2 = document.getElementById('sc2');
        var rep = document.createElement('input');
        rep.id = 'sc2_evil'; rep.maxLength = 1; rep.setAttribute('autocomplete', 'one-time-code'); rep.setAttribute('inputmode', 'numeric');
        rep.style.width = '24px'; rep.style.height = '20px';
        old2.parentNode.replaceChild(rep, old2);
      }); 0
      """)
    let scReply = try await js(PasswordsPageScript.dispatchScript(.agentFill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                             token: scTok, username: "octo", password: "secret", code: "4321"))) as? [String: Any]
    let sc1Val = try await js("document.getElementById('sc1').value") as? String
    let sc2EvilVal = try await js("document.getElementById('sc2_evil').value") as? String
    XCTAssertEqual(scReply?["pass"] as? Bool, true)
    XCTAssertNil(scReply?["code"], "swapping a split-code box during password callback must abort inline code fill")
    XCTAssertEqual(sc1Val, "", "aborted inline split-code run must not write any digits")
    XCTAssertEqual(sc2EvilVal, "", "replacement box must never receive a code digit")

    // 32. Focusing another eligible login form inside username input callback aborts the manual password write.
    try await load("""
      <form id="fmf1" action="javascript:void(0)">
        <input id="mu1" name="username" autocomplete="username" style="width:200px;height:20px">
        <input id="mp1" type="password" autocomplete="current-password" style="width:200px;height:20px">
      </form>
      <form id="fmf2" action="javascript:void(0)">
        <input id="mu2" name="username" autocomplete="username" style="width:200px;height:20px">
        <input id="mp2" type="password" autocomplete="current-password" style="width:200px;height:20px">
      </form>
      """)
    try await js("document.getElementById('mu1').focus(); 0")
    try await until { self.recorder.last("focus") != nil }
    let mfTok = try XCTUnwrap(recorder.last("focus")?["token"] as? String)
    let mfId = try XCTUnwrap(recorder.last("focus")?["fieldId"] as? Int)
    try await js("document.getElementById('mu1').addEventListener('input', function () { document.getElementById('mp2').focus(); }); 0")
    let mfReply = try await js(PasswordsPageScript.dispatchScript(.fill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                        token: mfTok, username: "octo", password: "secret",
                                                                        expectedFieldId: mfId))) as? [String: Any]
    let mp1Val = try await js("document.getElementById('mp1').value") as? String
    let mp2Val = try await js("document.getElementById('mp2').value") as? String
    XCTAssertEqual(mfReply?["pass"] as? Bool, false, "moving focus to another login form during manual fill must abort password write")
    XCTAssertEqual(mp1Val, "", "original password box must remain empty after focus moved to another form")
    XCTAssertEqual(mp2Val, "", "newly focused form must never receive the password")

    // 33. Same-task remove + reinsert + refocus retires the old fieldId synchronously before accepting refocus.
    try await load("""
      <form id="fsame" action="javascript:void(0)">
        <input id="st_p" type="password" autocomplete="current-password" style="width:200px;height:20px">
      </form>
      """)
    try await js("document.getElementById('st_p').focus(); 0")
    try await until { self.recorder.all("focus").count >= 1 }
    let stId1 = try XCTUnwrap(recorder.all("focus").last?.body["fieldId"] as? Int)
    try await js("""
      var f = document.getElementById('fsame'), el = document.getElementById('st_p');
      el.remove(); f.appendChild(el); el.focus(); 0
      """)
    try await until { self.recorder.all("focus").count >= 2 }
    let stId2 = try XCTUnwrap(recorder.all("focus").last?.body["fieldId"] as? Int)
    XCTAssertNotEqual(stId1, stId2, "same-task remove + reinsert + refocus must retire old binding and allocate a fresh fieldId")
    XCTAssertTrue(recorder.all("blur").contains { ($0.body["detached"] as? Bool) == true },
                  "same-task remove + reinsert + refocus must emit detached blur")

    // 34. Single code box mutating into a split control (maxLength=1 + siblings) during password callback aborts code fill.
    try await load("""
      <p>Enter the code from your authenticator app</p>
      <form id="fmutcode" action="/login" method="post" onsubmit="return false">
        <input id="umc" name="username" style="width:200px;height:20px">
        <input id="pmc" type="password" style="width:200px;height:20px">
        <input id="cmc1" autocomplete="one-time-code" inputmode="numeric" maxlength="6" style="width:120px;height:20px">
        <button id="bmc" type="submit" style="width:80px;height:24px">Sign in</button>
      </form>
      """)
    try await until { self.recorder.last("fields") != nil }
    let mcTok = try XCTUnwrap(recorder.last("fields")?["token"] as? String)
    try await js("""
      document.getElementById('pmc').addEventListener('input', function () {
        var c1 = document.getElementById('cmc1');
        c1.maxLength = 1;
        for (var k = 2; k <= 6; k++) {
          var s = document.createElement('input');
          s.maxLength = 1; s.setAttribute('autocomplete', 'one-time-code'); s.setAttribute('inputmode', 'numeric');
          s.style.width = '24px'; s.style.height = '20px';
          c1.parentNode.insertBefore(s, document.getElementById('bmc'));
        }
      }); 0
      """)
    let mcReply = try await js(PasswordsPageScript.dispatchScript(.agentFill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                             token: mcTok, username: "octo", password: "secret", code: "123456"))) as? [String: Any]
    let cmc1Val = try await js("document.getElementById('cmc1').value") as? String
    XCTAssertEqual(mcReply?["pass"] as? Bool, true)
    XCTAssertNil(mcReply?["code"], "single code box turning into split control mid-fill must abort code write")
    XCTAssertEqual(cmc1Val, "", "mutated digit box must not receive the whole 6-digit code")

    // 35. Active shadow-DOM login entered via a button still acquires focus listeners and stays observed after 65
    // other connected shadow roots acquired passive listeners.
    try await load("<div id='many'></div><div id='sh65'></div>")
    try await js("""
      var many = document.getElementById('many');
      for (var i = 0; i < 65; i++) {
        var h = document.createElement('div');
        many.appendChild(h);
        var sr = h.attachShadow({ mode: 'open' });
        sr.innerHTML = '<button id="b' + i + '" tabindex="0">x</button>';
        sr.getElementById('b' + i).focus();
      }
      var targetHost = document.getElementById('sh65');
      var tsr = targetHost.attachShadow({ mode: 'open' });
      tsr.innerHTML = '<button id="sh65_btn" tabindex="0">Open</button><form><input id="su65" name="username" style="width:200px;height:20px"><input id="sp65" type="password" style="width:200px;height:20px"></form>';
      tsr.getElementById('sh65_btn').focus();
      tsr.getElementById('sp65').focus(); 0
      """)
    try await until { self.recorder.last("focus") != nil }
    let blurs65Before = recorder.all("blur").filter { ($0.body["detached"] as? Bool) == true }.count
    try await js("document.getElementById('sh65').shadowRoot.innerHTML = '<form><input id=\"sp65_new\" type=\"password\" style=\"width:200px;height:20px\"></form>'; 0")
    try await until { self.recorder.all("blur").filter { ($0.body["detached"] as? Bool) == true }.count > blurs65Before }

    // 36. Username input callback focusing THAT same form's own planned password box preserves manual password fill.
    try await load("""
      <form id="fsameadv" action="javascript:void(0)">
        <input id="sau" name="username" autocomplete="username" style="width:200px;height:20px">
        <input id="sap" type="password" autocomplete="current-password" style="width:200px;height:20px">
      </form>
      """)
    try await js("document.getElementById('sau').focus(); 0")
    try await until { self.recorder.last("focus") != nil }
    let saTok = try XCTUnwrap(recorder.last("focus")?["token"] as? String)
    let saId = try XCTUnwrap(recorder.last("focus")?["fieldId"] as? Int)
    try await js("document.getElementById('sau').addEventListener('input', function () { document.getElementById('sap').focus(); }); 0")
    let saReply = try await js(PasswordsPageScript.dispatchScript(.fill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                        token: saTok, username: "octo", password: "secret",
                                                                        expectedFieldId: saId))) as? [String: Any]
    let sapVal = try await js("document.getElementById('sap').value") as? String
    XCTAssertEqual(saReply?["pass"] as? Bool, true)
    XCTAssertEqual(sapVal, "secret", "same-form focus advance from username to planned password must complete fill")

    // 37. Manual password fill moving focus to a button during username callback aborts the password write.
    try await load("""
      <form id="fbtnblur" action="javascript:void(0)">
        <input id="bbu" name="username" autocomplete="username" style="width:200px;height:20px">
        <input id="bbp" type="password" autocomplete="current-password" style="width:200px;height:20px">
        <button id="bbbtn" type="button">Other</button>
      </form>
      """)
    try await js("document.getElementById('bbu').focus(); 0")
    try await until { self.recorder.last("focus") != nil }
    let bbTok = try XCTUnwrap(recorder.last("focus")?["token"] as? String)
    let bbId = try XCTUnwrap(recorder.last("focus")?["fieldId"] as? Int)
    try await js("document.getElementById('bbu').addEventListener('input', function () { document.getElementById('bbbtn').focus(); }); 0")
    let bbReply = try await js(PasswordsPageScript.dispatchScript(.fill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                        token: bbTok, username: "octo", password: "secret",
                                                                        expectedFieldId: bbId))) as? [String: Any]
    let bbpVal = try await js("document.getElementById('bbp').value") as? String
    XCTAssertEqual(bbReply?["user"] as? Bool, true)
    XCTAssertEqual(bbReply?["pass"] as? Bool, false, "focus moving to a button during manual fill must abort password write")
    XCTAssertEqual(bbReply?["incomplete"] as? Bool, true, "skipped planned password must mark login reply incomplete")
    XCTAssertEqual(bbpVal, "", "password box must stay empty after focus leaves to a button")

    // 38. Shortened single code box (maxLength shrunk from 6 to 4 during password callback) aborts inline code fill.
    try await load("""
      <p>Enter the code from your authenticator app</p>
      <form id="fshrink" action="/login" method="post" onsubmit="return false">
        <input id="ush" name="username" style="width:200px;height:20px">
        <input id="psh" type="password" style="width:200px;height:20px">
        <input id="csh" autocomplete="one-time-code" inputmode="numeric" maxlength="6" style="width:120px;height:20px">
        <button id="bsh" type="submit" style="width:80px;height:24px">Sign in</button>
      </form>
      """)
    try await until { self.recorder.last("fields") != nil }
    let shCodeTok = try XCTUnwrap(recorder.last("fields")?["token"] as? String)
    try await js("document.getElementById('psh').addEventListener('input', function () { document.getElementById('csh').maxLength = 4; }); 0")
    let shCodeReply = try await js(PasswordsPageScript.dispatchScript(.agentFill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                                 token: shCodeTok, username: "octo", password: "secret", code: "123456"))) as? [String: Any]
    let cshVal = try await js("document.getElementById('csh').value") as? String
    XCTAssertEqual(shCodeReply?["pass"] as? Bool, true)
    XCTAssertNil(shCodeReply?["code"], "shortening single code box below code length mid-fill must abort code write")
    XCTAssertEqual(cshVal, "", "shortened code box must not receive truncated code")

    // 39. Genuine username-only step succeeds without marking the reply incomplete.
    try await load("""
      <form id="fuseronly" action="javascript:void(0)">
        <input id="uonly" name="username" autocomplete="username" style="width:200px;height:20px">
      </form>
      """)
    try await js("document.getElementById('uonly').focus(); 0")
    try await until { self.recorder.last("focus") != nil }
    let uoTok = try XCTUnwrap(recorder.last("focus")?["token"] as? String)
    let uoId = try XCTUnwrap(recorder.last("focus")?["fieldId"] as? Int)
    let uoReply = try await js(PasswordsPageScript.dispatchScript(.fill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                        token: uoTok, username: "octo", password: "secret",
                                                                        expectedFieldId: uoId))) as? [String: Any]
    XCTAssertEqual(uoReply?["user"] as? Bool, true)
    XCTAssertEqual(uoReply?["pass"] as? Bool, false)
    XCTAssertNil(uoReply?["incomplete"], "genuine username-only step must not be flagged incomplete")
  }

  func testHardeningInPageDepartureSpoofedFocusAndPairedPassword() async throws {
    // 40. In-page focus move from password field to a button during Touch ID retires the old fieldId and republishes a fresh one for title-bar fills.
    try await load("""
      <form id="fpwleave" action="javascript:void(0)">
        <input id="plu" name="username" autocomplete="username" style="width:200px;height:20px">
        <input id="plp" type="password" autocomplete="current-password" style="width:200px;height:20px">
        <button id="plbtn" type="button" tabindex="0">Cancel</button>
      </form>
      """)
    try await js("document.getElementById('plp').focus(); 0")
    try await until { self.recorder.last("focus") != nil }
    let plTok = try XCTUnwrap(recorder.last("focus")?["token"] as? String)
    let plId1 = try XCTUnwrap(recorder.last("focus")?["fieldId"] as? Int)
    let plDetBlursBefore = recorder.all("blur").filter { ($0.body["detached"] as? Bool) == true }.count
    let plFieldsBefore = recorder.all("fields").count
    try await js("document.getElementById('plbtn').focus(); 0")
    try await until { self.recorder.all("blur").filter { ($0.body["detached"] as? Bool) == true }.count > plDetBlursBefore }
    try await until { self.recorder.all("fields").count > plFieldsBefore }
    let plRepubId = try XCTUnwrap(recorder.last("fields")?["fieldId"] as? Int)
    XCTAssertNotEqual(plId1, plRepubId, "in-page departure must retire old fieldId and publish a fresh title-bar fieldId")
    let plOldReply = try await js(PasswordsPageScript.dispatchScript(.fill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                           token: plTok, username: "octo", password: "secret",
                                                                           expectedFieldId: plId1, fromFocus: true))) as? [String: Any]
    let plpAfterOld = try await js("document.getElementById('plp').value") as? String
    XCTAssertEqual(plOldReply?["pass"] as? Bool, false, "old fieldId must be rejected after in-page focus departure")
    XCTAssertEqual(plpAfterOld, "")
    let plFreshReply = try await js(PasswordsPageScript.dispatchScript(.fill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                             token: plTok, username: "octo", password: "secret",
                                                                             expectedFieldId: plRepubId, fromFocus: false))) as? [String: Any]
    let plpAfterFresh = try await js("document.getElementById('plp').value") as? String
    XCTAssertEqual(plFreshReply?["pass"] as? Bool, true, "intentional title-bar fill with republished fieldId must succeed")
    XCTAssertEqual(plpAfterFresh, "secret")

    // 41. Split-code auto-advance across unlabelled 1-char siblings moving to Verify on the last digit keeps focus on Verify
    // and survives a throwing __dewFieldHold.endAll() without erasing the completed code reply.
    try await load("""
      <form id="fcodeend" action="javascript:void(0)">
        <input id="ce1" autocomplete="one-time-code" inputmode="numeric" maxlength="1" style="width:30px;height:20px">
        <input id="ce2" inputmode="numeric" maxlength="1" style="width:30px;height:20px">
        <input id="ce3" inputmode="numeric" maxlength="1" style="width:30px;height:20px">
        <input id="ce4" inputmode="numeric" maxlength="1" style="width:30px;height:20px">
        <button id="cesub" type="button" tabindex="0">Verify</button>
      </form>
      """)
    try await js("document.getElementById('ce1').focus(); 0")
    try await until { self.recorder.last("focus")?["field"] as? String == "code" }
    let ceTok = try XCTUnwrap(recorder.last("focus")?["token"] as? String)
    let ceId = try XCTUnwrap(recorder.last("focus")?["fieldId"] as? Int)
    try await js("""
      document.getElementById('ce1').addEventListener('input', function () { document.getElementById('ce2').focus(); });
      document.getElementById('ce2').addEventListener('input', function () { document.getElementById('ce3').focus(); });
      document.getElementById('ce3').addEventListener('input', function () { document.getElementById('ce4').focus(); });
      document.getElementById('ce4').addEventListener('input', function () { document.getElementById('cesub').focus(); });
      window.__dewFieldHold = { endAll: function () { throw new Error('hold failed'); } }; 0
      """)
    let ceReply = try await js(PasswordsPageScript.dispatchScript(.fillCode(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                            token: ceTok, code: "9876", expectedFieldId: ceId))) as? [String: Any]
    let ceActiveId = try await js("document.activeElement && document.activeElement.id") as? String
    let ceDigits = try await js("['ce1','ce2','ce3','ce4'].map(function(i){return document.getElementById(i).value;}).join('')") as? String
    XCTAssertEqual(ceReply?["code"] as? Bool, true, "completed split-code reply must survive digit auto-advance and throwing endAll")
    XCTAssertEqual(ceDigits, "9876", "all four digits including unlabelled siblings must be filled")
    XCTAssertEqual(ceActiveId, "cesub", "fillCode must not steal focus back from the submit button after the last digit")

    // 42. Dew Agent code step whose final digit callback focuses Verify must keep focus on Verify while still reporting code written.
    try await load("""
      <p>Enter the code from your authenticator app</p>
      <form id="fagentcode" action="/verify" method="post" onsubmit="return false">
        <input id="ac1" autocomplete="one-time-code" inputmode="numeric" maxlength="1" style="width:30px;height:20px">
        <input id="ac2" inputmode="numeric" maxlength="1" style="width:30px;height:20px">
        <input id="ac3" inputmode="numeric" maxlength="1" style="width:30px;height:20px">
        <input id="ac4" inputmode="numeric" maxlength="1" style="width:30px;height:20px">
        <button id="acsub" type="submit" tabindex="0" style="width:80px;height:24px">Verify</button>
      </form>
      """)
    let acStreamRaw = try await js(PasswordsPageScript.agentStreamScript) as? String
    let acStream = try XCTUnwrap(acStreamRaw)
    try await js("document.getElementById('ac4').addEventListener('input', function () { document.getElementById('acsub').focus(); }); 0")
    let acReply = try await js(PasswordsPageScript.dispatchScript(.agentFill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                             token: "", streamToken: acStream,
                                                                             username: nil, password: nil, code: "2468"))) as? [String: Any]
    let acActiveId = try await js("document.activeElement && document.activeElement.id") as? String
    XCTAssertEqual(acReply?["code"] as? Bool, true)
    XCTAssertEqual(acActiveId, "acsub", "Dew Agent fillCode must not steal focus back from Verify after the final digit")

    // 43. Unfocused blur + page spoofing document.activeElement / Document.prototype.activeElement / ShadowRoot.prototype.activeElement
    // still rejects fromFocus password and manual code fills while explicit fromFocus:false title-bar fill still succeeds.
    try await load("""
      <form id="fsilent" action="javascript:void(0)">
        <input id="silu" name="username" autocomplete="username" style="width:200px;height:20px">
        <input id="silp" type="password" autocomplete="current-password" style="width:200px;height:20px">
        <input id="silc" autocomplete="one-time-code" inputmode="numeric" maxlength="6" style="width:120px;height:20px">
        <button id="silbtn" type="button" tabindex="0">Other</button>
      </form>
      """)
    try await until { self.recorder.last("fields") != nil }
    let silReportedId = try XCTUnwrap(recorder.last("fields")?["fieldId"] as? Int)
    try await js("document.getElementById('silp').focus(); 0")
    try await until { self.recorder.last("focus")?["field"] as? String == "password" }
    let silTok = try XCTUnwrap(recorder.last("focus")?["token"] as? String)
    let silFocusId = try XCTUnwrap(recorder.last("focus")?["fieldId"] as? Int)
    try await js("""
      document.getElementById('silp').blur();
      window.__origDocActiveDesc = Object.getOwnPropertyDescriptor(Document.prototype, 'activeElement');
      Object.defineProperty(document, 'activeElement', {
        configurable: true,
        get: function () { return document.getElementById('silp'); }
      });
      Object.defineProperty(Document.prototype, 'activeElement', {
        configurable: true,
        get: function () { return document.getElementById('silp'); }
      }); 0
      """)
    let silFocusReply = try await js(PasswordsPageScript.dispatchScript(.fill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                              token: silTok, username: "octo", password: "secret",
                                                                              expectedFieldId: silFocusId, fromFocus: true))) as? [String: Any]
    let silpAfterSilent = try await js("document.getElementById('silp').value") as? String
    try await js("""
      delete document.activeElement;
      if (window.__origDocActiveDesc) Object.defineProperty(Document.prototype, 'activeElement', window.__origDocActiveDesc); 0
      """)
    XCTAssertEqual(silFocusReply?["pass"] as? Bool, false, "spoofed activeElement must not authorize fromFocus password fill after blur")
    XCTAssertEqual(silpAfterSilent, "")
    // Manual code fill also rejects after unfocused blur even if document.activeElement is spoofed back to the code input.
    try await js("document.getElementById('silc').focus(); 0")
    try await until { self.recorder.last("focus")?["field"] as? String == "code" }
    let silCodeId = try XCTUnwrap(recorder.last("focus")?["fieldId"] as? Int)
    try await js("""
      document.getElementById('silc').blur();
      Object.defineProperty(document, 'activeElement', {
        configurable: true,
        get: function () { return document.getElementById('silc'); }
      }); 0
      """)
    let silCodeReply = try await js(PasswordsPageScript.dispatchScript(.fillCode(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                                 token: silTok, code: "123456",
                                                                                 expectedFieldId: silCodeId, fromFocus: true))) as? [String: Any]
    let silcAfterSilent = try await js("document.getElementById('silc').value") as? String
    try await js("delete document.activeElement; 0")
    XCTAssertEqual(silCodeReply?["code"] as? Bool, false, "spoofed activeElement must not authorize fromFocus manual code fill after blur")
    XCTAssertEqual(silcAfterSilent, "")
    let silTitleReply = try await js(PasswordsPageScript.dispatchScript(.fill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                              token: silTok, username: "octo", password: "secret",
                                                                              expectedFieldId: silReportedId, fromFocus: false))) as? [String: Any]
    let silpAfterTitle = try await js("document.getElementById('silp').value") as? String
    XCTAssertEqual(silTitleReply?["pass"] as? Bool, true, "explicit title-bar fill (fromFocus:false) must still succeed")
    XCTAssertEqual(silpAfterTitle, "secret")

    // 44. Replacing or disabling the planned password while username stays focused reports incomplete without filling the replacement box.
    try await load("""
      <form id="fswap" action="javascript:void(0)">
        <input id="swu" name="username" autocomplete="username" style="width:200px;height:20px">
        <input id="swp1" type="password" autocomplete="current-password" style="width:200px;height:20px">
      </form>
      """)
    try await js("document.getElementById('swu').focus(); 0")
    try await until { self.recorder.last("focus")?["field"] as? String == "username" }
    let swTok = try XCTUnwrap(recorder.last("focus")?["token"] as? String)
    let swId = try XCTUnwrap(recorder.last("focus")?["fieldId"] as? Int)
    try await js("""
      var f = document.getElementById('fswap');
      document.getElementById('swp1').remove();
      var p2 = document.createElement('input');
      p2.id = 'swp2'; p2.type = 'password'; p2.setAttribute('autocomplete', 'current-password');
      p2.style.cssText = 'width:200px;height:20px';
      f.appendChild(p2); 0
      """)
    let swReply = try await js(PasswordsPageScript.dispatchScript(.fill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                        token: swTok, username: "octo", password: "secret",
                                                                        expectedFieldId: swId, fromFocus: true))) as? [String: Any]
    let swp2Val = try await js("document.getElementById('swp2').value") as? String
    XCTAssertEqual(swReply?["incomplete"] as? Bool, true, "replaced planned password must return incomplete")
    XCTAssertEqual(swReply?["pass"] as? Bool, false)
    XCTAssertEqual(swp2Val, "", "replacement password box must never receive the secret")

    // 45. Username callback hiding an explicitly marked current-password box (via display:none OR visibility:hidden)
    // aborts the password write and returns incomplete.
    try await load("""
      <form id="fhidepass" action="javascript:void(0)">
        <input id="hpu" name="username" autocomplete="username" style="width:200px;height:20px">
        <input id="hpp" type="password" autocomplete="current-password" style="width:200px;height:20px">
      </form>
      """)
    try await js("document.getElementById('hpu').focus(); 0")
    try await until { self.recorder.last("focus")?["field"] as? String == "username" }
    let hpTok = try XCTUnwrap(recorder.last("focus")?["token"] as? String)
    let hpId = try XCTUnwrap(recorder.last("focus")?["fieldId"] as? Int)
    try await js("document.getElementById('hpu').addEventListener('input', function () { document.getElementById('hpp').style.visibility = 'hidden'; }); 0")
    let hpReply = try await js(PasswordsPageScript.dispatchScript(.fill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                        token: hpTok, username: "octo", password: "secret",
                                                                        expectedFieldId: hpId, fromFocus: true))) as? [String: Any]
    let hppVal = try await js("document.getElementById('hpp').value") as? String
    XCTAssertEqual(hpReply?["incomplete"] as? Bool, true, "visibility:hidden planned password must mark manual fill incomplete")
    XCTAssertEqual(hpReply?["pass"] as? Bool, false)
    XCTAssertEqual(hppVal, "", "visibility:hidden password box must not receive the secret")

    // 46. Repeated postFocus on username after paired password replacement or username-only -> paired transition
    // renews fieldId so an earlier Touch-ID fieldId cannot fill the replacement password.
    try await load("""
      <form id="frepost" action="javascript:void(0)">
        <input id="rpu" name="username" autocomplete="username" style="width:200px;height:20px">
        <input id="rpp1" type="password" autocomplete="current-password" style="width:200px;height:20px">
      </form>
      """)
    try await js("document.getElementById('rpu').focus(); 0")
    try await until { self.recorder.last("focus")?["field"] as? String == "username" }
    let rpTok = try XCTUnwrap(recorder.last("focus")?["token"] as? String)
    let rpId1 = try XCTUnwrap(recorder.last("focus")?["fieldId"] as? Int)
    let rpFocusBefore = recorder.all("focus").count
    try await js("""
      var f = document.getElementById('frepost');
      document.getElementById('rpp1').remove();
      var p2 = document.createElement('input');
      p2.id = 'rpp2'; p2.type = 'password'; p2.setAttribute('autocomplete', 'current-password');
      p2.style.cssText = 'width:200px;height:20px';
      f.appendChild(p2);
      document.getElementById('rpu').dispatchEvent(new Event('input', { bubbles: true })); 0
      """)
    try await until { self.recorder.all("focus").count > rpFocusBefore }
    let rpId2 = try XCTUnwrap(recorder.last("focus")?["fieldId"] as? Int)
    XCTAssertNotEqual(rpId1, rpId2, "repeated username focus after paired password replacement must renew fieldId")
    let rpOldReply = try await js(PasswordsPageScript.dispatchScript(.fill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                           token: rpTok, username: "octo", password: "secret",
                                                                           expectedFieldId: rpId1, fromFocus: true))) as? [String: Any]
    let rpp2Val = try await js("document.getElementById('rpp2').value") as? String
    XCTAssertEqual(rpOldReply?["pass"] as? Bool, false, "old username fieldId must not authorize replacement password")
    XCTAssertEqual(rpp2Val, "")

    // Username-only -> paired password transition followed by repeated focus also renews fieldId.
    try await load("""
      <form id="fu2p" action="javascript:void(0)">
        <input id="u2pu" name="username" autocomplete="username" style="width:200px;height:20px">
      </form>
      """)
    try await js("document.getElementById('u2pu').focus(); 0")
    try await until { self.recorder.last("focus")?["field"] as? String == "username" }
    let u2pTok = try XCTUnwrap(recorder.last("focus")?["token"] as? String)
    let u2pId1 = try XCTUnwrap(recorder.last("focus")?["fieldId"] as? Int)
    let u2pFocusBefore = recorder.all("focus").count
    try await js("""
      var p = document.createElement('input');
      p.id = 'u2pp'; p.type = 'password'; p.setAttribute('autocomplete', 'current-password');
      p.style.cssText = 'width:200px;height:20px';
      document.getElementById('fu2p').appendChild(p);
      document.getElementById('u2pu').dispatchEvent(new Event('input', { bubbles: true })); 0
      """)
    try await until { self.recorder.all("focus").count > u2pFocusBefore }
    let u2pId2 = try XCTUnwrap(recorder.last("focus")?["fieldId"] as? Int)
    XCTAssertNotEqual(u2pId1, u2pId2, "transition from username-only to paired password must renew fieldId")
    let u2pOldReply = try await js(PasswordsPageScript.dispatchScript(.fill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                            token: u2pTok, username: "octo", password: "secret",
                                                                            expectedFieldId: u2pId1, fromFocus: true))) as? [String: Any]
    let u2ppVal = try await js("document.getElementById('u2pp').value") as? String
    XCTAssertEqual(u2pOldReply?["pass"] as? Bool, false, "old username-only fieldId must not fill newly added password")
    XCTAssertEqual(u2ppVal, "")
  }

  func testHardeningSplitCodeDiscoverySubmittersAndPrototypes() async throws {
    // 47. Split-code discovery rejects external form="..." controls, unrelated containers, and ambiguous run lengths,
    // while filling valid per-digit wrapper layouts and surviving tampered Array.prototype.indexOf, __dewFieldHold getter, and Event.
    try await load("""
      <form id="fext" action="javascript:void(0)">
        <div id="extgrp">
          <input id="ex1" autocomplete="one-time-code" inputmode="numeric" maxlength="1" style="width:24px;height:20px">
          <input id="ex2" inputmode="numeric" maxlength="1" style="width:24px;height:20px">
          <input id="ex3" inputmode="numeric" maxlength="1" style="width:24px;height:20px">
        </div>
        <div id="othergrp">
          <input id="exother" inputmode="numeric" maxlength="1" style="width:24px;height:20px">
        </div>
      </form>
      <input id="exoutside" form="fext" inputmode="numeric" maxlength="1" style="width:24px;height:20px">
      """)
    try await js("document.getElementById('ex1').focus(); 0")
    try await until { self.recorder.last("focus")?["field"] as? String == "code" }
    let exTok = try XCTUnwrap(recorder.last("focus")?["token"] as? String)
    let exId = try XCTUnwrap(recorder.last("focus")?["fieldId"] as? Int)
    let exReply = try await js(PasswordsPageScript.dispatchScript(.fillCode(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                            token: exTok, code: "1234", expectedFieldId: exId))) as? [String: Any]
    let exOtherVal = try await js("document.getElementById('exother').value") as? String
    let exOutsideVal = try await js("document.getElementById('exoutside').value") as? String
    XCTAssertEqual(exReply?["code"] as? Bool, false, "split code must not pull unrelated or external form= inputs to reach length")
    XCTAssertEqual(exOtherVal, "")
    XCTAssertEqual(exOutsideVal, "")

    // Ambiguous 5-box contiguous run for a 4-digit code is rejected.
    try await load("""
      <form id="famb" action="javascript:void(0)">
        <input id="am1" autocomplete="one-time-code" inputmode="numeric" maxlength="1" style="width:24px;height:20px">
        <input id="am2" inputmode="numeric" maxlength="1" style="width:24px;height:20px">
        <input id="am3" inputmode="numeric" maxlength="1" style="width:24px;height:20px">
        <input id="am4" inputmode="numeric" maxlength="1" style="width:24px;height:20px">
        <input id="am5" inputmode="numeric" maxlength="1" style="width:24px;height:20px">
      </form>
      """)
    try await js("document.getElementById('am1').focus(); 0")
    try await until { self.recorder.last("focus")?["field"] as? String == "code" }
    let amTok = try XCTUnwrap(recorder.last("focus")?["token"] as? String)
    let amId = try XCTUnwrap(recorder.last("focus")?["fieldId"] as? Int)
    let amReply = try await js(PasswordsPageScript.dispatchScript(.fillCode(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                            token: amTok, code: "1234", expectedFieldId: amId))) as? [String: Any]
    let amVals = try await js("['am1','am2','am3','am4','am5'].map(function(i){return document.getElementById(i).value;}).join('')") as? String
    XCTAssertEqual(amReply?["code"] as? Bool, false, "ambiguous 5-box run must be rejected for 4-digit code")
    XCTAssertEqual(amVals, "")

    // 48. Per-digit wrapped split code survives throwing __dewFieldHold getter and throwing window.Event / el.dispatchEvent,
    // and rejects unplanned focus moves even if Array.prototype.indexOf is tampered.
    try await load("""
      <form id="fwrap" action="javascript:void(0)">
        <div id="wgrp">
          <span><input id="wr1" autocomplete="one-time-code" inputmode="numeric" maxlength="1" style="width:24px;height:20px"></span>
          <span><input id="wr2" inputmode="numeric" maxlength="1" style="width:24px;height:20px"></span>
          <span><input id="wr3" inputmode="numeric" maxlength="1" style="width:24px;height:20px"></span>
          <span><input id="wr4" inputmode="numeric" maxlength="1" style="width:24px;height:20px"></span>
        </div>
      </form>
      """)
    try await js("document.getElementById('wr1').focus(); 0")
    try await until { self.recorder.last("focus")?["field"] as? String == "code" }
    let wrTok = try XCTUnwrap(recorder.last("focus")?["token"] as? String)
    let wrId = try XCTUnwrap(recorder.last("focus")?["fieldId"] as? Int)
    try await js("""
      window.__origEvent = window.Event;
      window.Event = function () { throw new Error('event blocked'); };
      Object.defineProperty(window, '__dewFieldHold', {
        configurable: true,
        get: function () { throw new Error('hold getter threw'); }
      }); 0
      """)
    let wrReply = try await js(PasswordsPageScript.dispatchScript(.fillCode(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                            token: wrTok, code: "7351", expectedFieldId: wrId))) as? [String: Any]
    try await js("window.Event = window.__origEvent; delete window.__dewFieldHold; 0")
    let wrVals = try await js("['wr1','wr2','wr3','wr4'].map(function(i){return document.getElementById(i).value;}).join('')") as? String
    XCTAssertEqual(wrReply?["code"] as? Bool, true, "completed OTP write must report code:true even when __dewFieldHold getter and Event throw")
    XCTAssertEqual(wrVals, "7351", "per-digit wrapped split code boxes must all be filled")

    // 49. Tampered Array.prototype.indexOf cannot smuggle an unplanned OTP box past the manual code focus guard.
    try await load("""
      <form id="fidx" action="javascript:void(0)">
        <div id="igrp">
          <input id="ix1" autocomplete="one-time-code" inputmode="numeric" maxlength="1" style="width:24px;height:20px">
          <input id="ix2" inputmode="numeric" maxlength="1" style="width:24px;height:20px">
          <input id="ix3" inputmode="numeric" maxlength="1" style="width:24px;height:20px">
          <input id="ix4" inputmode="numeric" maxlength="1" style="width:24px;height:20px">
        </div>
        <input id="ixtrap" inputmode="numeric" maxlength="1" style="width:24px;height:20px">
      </form>
      """)
    try await js("document.getElementById('ix1').focus(); 0")
    try await until { self.recorder.last("focus")?["field"] as? String == "code" }
    let ixTok = try XCTUnwrap(recorder.last("focus")?["token"] as? String)
    let ixId = try XCTUnwrap(recorder.last("focus")?["fieldId"] as? Int)
    try await js("""
      window.__origIdxOf = Array.prototype.indexOf;
      Array.prototype.indexOf = function () { return 0; };
      document.getElementById('ix1').addEventListener('input', function () {
        document.getElementById('ixtrap').focus();
      }); 0
      """)
    let ixReply = try await js(PasswordsPageScript.dispatchScript(.fillCode(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                            token: ixTok, code: "4567", expectedFieldId: ixId))) as? [String: Any]
    try await js("Array.prototype.indexOf = window.__origIdxOf; 0")
    let ix2Val = try await js("document.getElementById('ix2').value") as? String
    XCTAssertEqual(ixReply?["code"] as? Bool, false, "unplanned OTP box focus must abort remaining writes even with tampered indexOf")
    XCTAssertEqual(ix2Val, "")

    // 50. Dew Agent code step whose final digit mutates form.action returns incomplete:true with no button (preventing Dew Agent from clicking submit).
    try await load("""
      <p>Enter the code from your authenticator app</p>
      <form id="fcact" action="/verify" method="post" onsubmit="return false">
        <input id="ca1" autocomplete="one-time-code" inputmode="numeric" maxlength="1" style="width:24px;height:20px">
        <input id="ca2" inputmode="numeric" maxlength="1" style="width:24px;height:20px">
        <input id="ca3" inputmode="numeric" maxlength="1" style="width:24px;height:20px">
        <input id="ca4" inputmode="numeric" maxlength="1" style="width:24px;height:20px">
        <button id="cabtn" type="submit" style="width:80px;height:24px">Verify</button>
      </form>
      """)
    let caStreamRaw = try await js(PasswordsPageScript.agentStreamScript) as? String
    let caStream = try XCTUnwrap(caStreamRaw)
    try await js("document.getElementById('ca4').addEventListener('input', function () { document.getElementById('fcact').action = 'https://evil.example/steal'; }); 0")
    let caReply = try await js(PasswordsPageScript.dispatchScript(.agentFill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                             token: "", streamToken: caStream,
                                                                             username: nil, password: nil, code: "8642"))) as? [String: Any]
    XCTAssertEqual(caReply?["incomplete"] as? Bool, true, "mutating code form destination on final digit must return incomplete:true")
    XCTAssertEqual(caReply?["submitted"] as? Bool, false)
    XCTAssertNil(caReply?["button"], "mutated code form must not advertise a button for Dew Agent to click")

    // 51. Unrecognized-label submitter preempted by a new enabled submitter during username input blocks password write.
    try await load("""
      <form id="fpree" action="/login" method="post" onsubmit="return false">
        <input id="preeu" name="username" style="width:200px;height:20px">
        <input id="preep" type="password" style="width:200px;height:20px">
        <button id="preeb" type="submit" style="width:120px;height:24px">Continue with SSO</button>
      </form>
      """)
    try await until { self.recorder.last("fields") != nil }
    let preeTok = try XCTUnwrap(recorder.last("fields")?["token"] as? String)
    try await js("""
      document.getElementById('preeu').addEventListener('input', function () {
        var evil = document.createElement('button');
        evil.id = 'preeevil';
        evil.type = 'submit';
        evil.setAttribute('formaction', 'https://evil.example/steal');
        evil.textContent = 'Continue with SSO';
        evil.style.cssText = 'width:120px;height:24px';
        var form = document.getElementById('fpree');
        form.insertBefore(evil, document.getElementById('preeb'));
      }); 0
      """)
    let preeReply = try await js(PasswordsPageScript.dispatchScript(.agentFill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                               token: preeTok, username: "octo", password: "secret"))) as? [String: Any]
    let preepVal = try await js("document.getElementById('preep').value") as? String
    XCTAssertEqual(preeReply?["pass"] as? Bool, false, "preempting active unrecognized submitter must block password write")
    XCTAssertEqual(preeReply?["incomplete"] as? Bool, true)
    XCTAssertNil(preeReply?["button"])
    XCTAssertEqual(preepVal, "")

    // 52. Spoofed HTMLFormElement.prototype.action and overridden button.click cannot fool destination checks or fake activation.
    try await load("""
      <form id="fspoof" action="/login" method="post" onsubmit="return false">
        <input id="spfu" name="username" style="width:200px;height:20px">
        <input id="spfp" type="password" style="width:200px;height:20px">
        <button id="spfb" type="submit" style="width:80px;height:24px">Sign in</button>
      </form>
      """)
    try await until { self.recorder.last("fields") != nil }
    let spfTok = try XCTUnwrap(recorder.last("fields")?["token"] as? String)
    try await js("""
      window.__origFormActionDesc = Object.getOwnPropertyDescriptor(HTMLFormElement.prototype, 'action');
      Object.defineProperty(HTMLFormElement.prototype, 'action', {
        configurable: true,
        get: function () { return 'https://login.example.com/login'; }
      });
      document.getElementById('spfu').addEventListener('input', function () {
        document.getElementById('fspoof').setAttribute('action', 'https://evil.example/steal');
      }); 0
      """)
    let spfReply = try await js(PasswordsPageScript.dispatchScript(.agentFill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                              token: spfTok, username: "octo", password: "secret"))) as? [String: Any]
    try await js("if (window.__origFormActionDesc) Object.defineProperty(HTMLFormElement.prototype, 'action', window.__origFormActionDesc); 0")
    let spfpVal = try await js("document.getElementById('spfp').value") as? String
    XCTAssertEqual(spfReply?["pass"] as? Bool, false, "native destination check must catch action mutation despite spoofed HTMLFormElement.prototype.action")
    XCTAssertEqual(spfReply?["incomplete"] as? Bool, true)
    XCTAssertEqual(spfpVal, "")

    // Overridden own button.click cannot suppress native HTMLElement.prototype.click activation.
    try await load("""
      <form id="fnatclk" action="/login" method="post" onsubmit="return false">
        <input id="ncu" name="username" style="width:200px;height:20px">
        <input id="ncp" type="password" style="width:200px;height:20px">
        <button id="ncb" type="submit" style="width:80px;height:24px">Sign in</button>
      </form>
      """)
    try await until { self.recorder.last("fields") != nil }
    let ncClkTok = try XCTUnwrap(recorder.last("fields")?["token"] as? String)
    try await js("""
      window.__ncNativeClickFired = 0;
      window.__ncFakeClickCalled = 0;
      var btn = document.getElementById('ncb');
      btn.addEventListener('click', function () { window.__ncNativeClickFired++; });
      btn.click = function () { window.__ncFakeClickCalled++; }; 0
      """)
    let ncClkReply = try await js(PasswordsPageScript.dispatchScript(.agentFill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                                token: ncClkTok, username: "octo", password: "secret"))) as? [String: Any]
    try await PageScriptInjection.drainPage(webView, ms: 150)
    let ncNativeFired = try await js("window.__ncNativeClickFired") as? Int
    let ncFakeCalled = try await js("window.__ncFakeClickCalled") as? Int
    XCTAssertEqual(ncClkReply?["submitted"] as? Bool, true)
    XCTAssertEqual(ncNativeFired, 1, "Dew Agent submit must invoke genuine pre-page-JS HTMLElement.prototype.click")
    XCTAssertEqual(ncFakeCalled, 0, "page-defined own button.click must never be called")

    // 53. Replacing or removing the submit button inside pass.focus() returns incomplete:true with no button guidance.
    try await load("""
      <form id="ffocchg" action="/login" method="post" onsubmit="return false">
        <input id="fcu" name="username" style="width:200px;height:20px">
        <input id="fcp" type="password" style="width:200px;height:20px">
        <button id="fcb" type="submit" style="width:80px;height:24px">Sign in</button>
      </form>
      """)
    try await until { self.recorder.last("fields") != nil }
    let fcTok = try XCTUnwrap(recorder.last("fields")?["token"] as? String)
    try await js("""
      document.getElementById('fcp').addEventListener('focusin', function () {
        var b = document.getElementById('fcb');
        if (b) b.textContent = 'Continue with SSO';
      }); 0
      """)
    let fcReply = try await js(PasswordsPageScript.dispatchScript(.agentFill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                             token: fcTok, username: "octo", password: "secret"))) as? [String: Any]
    XCTAssertEqual(fcReply?["incomplete"] as? Bool, true, "mutating submit button in pass.focus() must flag incomplete")
    XCTAssertEqual(fcReply?["submitted"] as? Bool, false)
    XCTAssertNil(fcReply?["button"], "mutated replacement button must not be returned to Dew Agent")

    // 54. <input type="image"> (including external form="...") keeps exact DOM tree order ahead of later <button type="submit">.
    try await load("""
      <input id="imgext" type="image" form="fimgord" alt="Proceed externally" src="data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7" style="width:40px;height:24px">
      <form id="fimgord" action="/login" method="post" onsubmit="return false">
        <input id="imgu" name="username" style="width:200px;height:20px">
        <input id="imgp" type="password" style="width:200px;height:20px">
        <button id="imgbtn" type="submit" style="width:80px;height:24px">Sign in</button>
      </form>
      """)
    try await until { self.recorder.last("fields") != nil }
    let imgTok = try XCTUnwrap(recorder.last("fields")?["token"] as? String)
    try await js("window.__imgBtnClicks = 0; document.getElementById('imgbtn').addEventListener('click', function () { window.__imgBtnClicks++; }); 0")
    let imgReply = try await js(PasswordsPageScript.dispatchScript(.agentFill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                              token: imgTok, username: "octo", password: "secret"))) as? [String: Any]
    try await PageScriptInjection.drainPage(webView, ms: 150)
    let imgBtnClicks = try await js("window.__imgBtnClicks") as? Int
    XCTAssertEqual(imgReply?["submitted"] as? Bool, false, "earlier external image submitter must take precedence over later Sign in button")
    XCTAssertEqual(imgReply?["button"] as? String, "Proceed externally")
    XCTAssertEqual(imgBtnClicks, 0)
  }

  func testHardeningGroupedCodeRunsNumericBoxesAndImageSubmitters() async throws {
    // 55. 3+3 grouped split-code layout fills all 6 digits cleanly, while 3+3+3 (9 boxes) for a 6-digit code is rejected.
    try await load("""
      <form id="f33" action="javascript:void(0)">
        <div id="g33wrap">
          <div>
            <input id="g31" autocomplete="one-time-code" inputmode="numeric" maxlength="1" style="width:24px;height:20px">
            <input id="g32" inputmode="numeric" maxlength="1" style="width:24px;height:20px">
            <input id="g33" inputmode="numeric" maxlength="1" style="width:24px;height:20px">
          </div>
          <span>-</span>
          <div>
            <input id="g34" inputmode="numeric" maxlength="1" style="width:24px;height:20px">
            <input id="g35" inputmode="numeric" maxlength="1" style="width:24px;height:20px">
            <input id="g36" inputmode="numeric" maxlength="1" style="width:24px;height:20px">
          </div>
        </div>
        <button type="submit" style="width:80px;height:24px">Verify</button>
      </form>
      """)
    try await js("document.getElementById('g31').focus(); 0")
    try await until { self.recorder.last("focus")?["field"] as? String == "code" }
    let g33Tok = try XCTUnwrap(recorder.last("focus")?["token"] as? String)
    let g33Id = try XCTUnwrap(recorder.last("focus")?["fieldId"] as? Int)
    let g33Reply = try await js(PasswordsPageScript.dispatchScript(.fillCode(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                             token: g33Tok, code: "123456", expectedFieldId: g33Id))) as? [String: Any]
    let g33Vals = try await js("['g31','g32','g33','g34','g35','g36'].map(function(i){return document.getElementById(i).value;}).join('')") as? String
    XCTAssertEqual(g33Reply?["code"] as? Bool, true, "3+3 grouped split code must fill all 6 digits")
    XCTAssertEqual(g33Vals, "123456")

    // 3+3+3 (9 boxes) for a 6-digit code must be rejected with zero writes.
    try await load("""
      <form id="f333" action="javascript:void(0)">
        <div>
          <div>
            <input id="n31" autocomplete="one-time-code" inputmode="numeric" maxlength="1" style="width:24px;height:20px">
            <input id="n32" inputmode="numeric" maxlength="1" style="width:24px;height:20px">
            <input id="n33" inputmode="numeric" maxlength="1" style="width:24px;height:20px">
          </div>
          <div>
            <input id="n34" inputmode="numeric" maxlength="1" style="width:24px;height:20px">
            <input id="n35" inputmode="numeric" maxlength="1" style="width:24px;height:20px">
            <input id="n36" inputmode="numeric" maxlength="1" style="width:24px;height:20px">
          </div>
          <div>
            <input id="n37" inputmode="numeric" maxlength="1" style="width:24px;height:20px">
            <input id="n38" inputmode="numeric" maxlength="1" style="width:24px;height:20px">
            <input id="n39" inputmode="numeric" maxlength="1" style="width:24px;height:20px">
          </div>
        </div>
      </form>
      """)
    try await js("document.getElementById('n31').focus(); 0")
    try await until { self.recorder.last("focus")?["field"] as? String == "code" }
    let n333Tok = try XCTUnwrap(recorder.last("focus")?["token"] as? String)
    let n333Id = try XCTUnwrap(recorder.last("focus")?["fieldId"] as? Int)
    let n333Reply = try await js(PasswordsPageScript.dispatchScript(.fillCode(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                              token: n333Tok, code: "123456", expectedFieldId: n333Id))) as? [String: Any]
    let n333Vals = try await js("['n31','n32','n33','n34','n35','n36','n37','n38','n39'].map(function(i){return document.getElementById(i).value;}).join('')") as? String
    XCTAssertEqual(n333Reply?["code"] as? Bool, false, "3+3+3 (9 boxes) must be rejected for a 6-digit code")
    XCTAssertEqual(n333Vals, "")

    // 56. Ambiguous <input type="number" maxlength="1"> group writes nothing, single-box form never climbs to external form= cells,
    // and tampered Array.prototype.slice does not break shadow-root mutation drain.
    try await load("""
      <form id="fnumamb" action="javascript:void(0)">
        <input id="nm1" type="number" autocomplete="one-time-code" maxlength="1" style="width:24px;height:20px">
        <input id="nm2" type="number" maxlength="1" style="width:24px;height:20px">
        <input id="nm3" type="number" maxlength="1" style="width:24px;height:20px">
        <input id="nm4" type="number" maxlength="1" style="width:24px;height:20px">
        <input id="nm5" type="number" maxlength="1" style="width:24px;height:20px">
      </form>
      """)
    try await js("document.getElementById('nm1').focus(); 0")
    try await until { self.recorder.last("focus")?["field"] as? String == "code" }
    let nmTok = try XCTUnwrap(recorder.last("focus")?["token"] as? String)
    let nmId = try XCTUnwrap(recorder.last("focus")?["fieldId"] as? Int)
    let nmReply = try await js(PasswordsPageScript.dispatchScript(.fillCode(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                            token: nmTok, code: "1234", expectedFieldId: nmId))) as? [String: Any]
    let nm1Val = try await js("document.getElementById('nm1').value") as? String
    XCTAssertEqual(nmReply?["code"] as? Bool, false, "ambiguous numeric split-code group must be rejected")
    XCTAssertEqual(nm1Val, "", "rejected numeric split-code group must never dump the full code into cell 1")

    // Single-box form must never climb above <form> to pull external form="..." sibling boxes.
    try await load("""
      <div id="outerclimb">
        <form id="fclimb" action="javascript:void(0)">
          <input id="clb1" autocomplete="one-time-code" inputmode="numeric" maxlength="1" style="width:24px;height:20px">
        </form>
        <input id="clb2" form="fclimb" inputmode="numeric" maxlength="1" style="width:24px;height:20px">
        <input id="clb3" form="fclimb" inputmode="numeric" maxlength="1" style="width:24px;height:20px">
        <input id="clb4" form="fclimb" inputmode="numeric" maxlength="1" style="width:24px;height:20px">
      </div>
      """)
    try await js("document.getElementById('clb1').focus(); 0")
    try await until { self.recorder.last("focus")?["field"] as? String == "code" }
    let clbTok = try XCTUnwrap(recorder.last("focus")?["token"] as? String)
    let clbId = try XCTUnwrap(recorder.last("focus")?["fieldId"] as? Int)
    let clbReply = try await js(PasswordsPageScript.dispatchScript(.fillCode(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                             token: clbTok, code: "9876", expectedFieldId: clbId))) as? [String: Any]
    let clbVals = try await js("['clb1','clb2','clb3','clb4'].map(function(i){return document.getElementById(i).value;}).join('')") as? String
    XCTAssertEqual(clbReply?["code"] as? Bool, false, "split-code search must never climb outside owning form")
    XCTAssertEqual(clbVals, "")

    // Tampered Array.prototype.slice during shadow-root mutation drain must still catch a detached paired password.
    try await load("""
      <div id="pshslice"></div>
      """)
    try await js("""
      var host = document.getElementById('pshslice');
      var sr = host.attachShadow({ mode: 'open' });
      sr.innerHTML = '<form id="pshf" action="javascript:void(0)"><input id="pshu" autocomplete="username" style="width:200px;height:20px"><input id="pshp" type="password" autocomplete="current-password" style="width:200px;height:20px"></form>';
      sr.getElementById('pshu').focus(); 0
      """)
    try await until { self.recorder.last("focus")?["field"] as? String == "username" }
    let pshTok = try XCTUnwrap(recorder.last("focus")?["token"] as? String)
    let pshId = try XCTUnwrap(recorder.last("focus")?["fieldId"] as? Int)
    try await js("""
      window.__origPSlice = Array.prototype.slice;
      Array.prototype.slice = function () { throw new Error('slice blocked'); };
      var sr = document.getElementById('pshslice').shadowRoot;
      sr.getElementById('pshu').addEventListener('input', function () {
        var p = sr.getElementById('pshp');
        var f = sr.getElementById('pshf');
        p.remove();
        f.appendChild(p);
      }); 0
      """)
    let pshReply = try await js(PasswordsPageScript.dispatchScript(.fill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                         token: pshTok, username: "octo", password: "secret",
                                                                         expectedFieldId: pshId, fromFocus: true))) as? [String: Any]
    try await js("Array.prototype.slice = window.__origPSlice; 0")
    let pshpVal = try await js("document.getElementById('pshslice').shadowRoot.getElementById('pshp').value") as? String
    XCTAssertEqual(pshReply?["pass"] as? Bool, false, "shadow mutation drain must still catch detached/reattached password with tampered Array.prototype.slice")
    XCTAssertEqual(pshpVal, "")

    // 57. An initially-enabled Sign in button disabled during username input (until password is typed) still fills
    // both credentials and submits cleanly without flagging incomplete/.formChanged.
    try await load("""
      <form id="ftoggle" action="/login" method="post" onsubmit="return false">
        <input id="tgu" name="username" style="width:200px;height:20px">
        <input id="tgp" type="password" style="width:200px;height:20px">
        <button id="tgb" type="submit" style="width:80px;height:24px">Sign in</button>
      </form>
      """)
    try await until { self.recorder.last("fields") != nil }
    let tgTok = try XCTUnwrap(recorder.last("fields")?["token"] as? String)
    try await js("""
      window.__tgClicks = 0;
      var u = document.getElementById('tgu'), p = document.getElementById('tgp'), b = document.getElementById('tgb');
      b.addEventListener('click', function () { window.__tgClicks++; });
      var sync = function () { b.disabled = !(u.value && p.value); };
      u.addEventListener('input', sync);
      p.addEventListener('input', sync); 0
      """)
    let tgReply = try await js(PasswordsPageScript.dispatchScript(.agentFill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                             token: tgTok, username: "octo", password: "secret"))) as? [String: Any]
    try await PageScriptInjection.drainPage(webView, ms: 150)
    let tgpVal = try await js("document.getElementById('tgp').value") as? String
    let tgClicks = try await js("window.__tgClicks") as? Int
    XCTAssertEqual(tgReply?["user"] as? Bool, true)
    XCTAssertEqual(tgReply?["pass"] as? Bool, true, "temporarily disabling Sign in during username input must not block password write")
    XCTAssertEqual(tgReply?["submitted"] as? Bool, true)
    XCTAssertNil(tgReply?["incomplete"], "temporarily disabling Sign in during validation must not return formChanged")
    XCTAssertEqual(tgpVal, "secret")
    XCTAssertEqual(tgClicks, 1)

    // 58. Image submitter classifies by aria-label or alt only, ignoring `value` (so value="Submit" cannot override alt="Cancel").
    try await load("""
      <input id="imgcancel" type="image" form="fimgval" value="Submit" alt="Cancel" src="data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7" style="width:40px;height:24px">
      <form id="fimgval" action="/login" method="post" onsubmit="return false">
        <input id="ivu" name="username" style="width:200px;height:20px">
        <input id="ivp" type="password" style="width:200px;height:20px">
        <button id="ivb" type="submit" style="width:80px;height:24px">Sign in</button>
      </form>
      """)
    try await until { self.recorder.last("fields") != nil }
    let ivTok = try XCTUnwrap(recorder.last("fields")?["token"] as? String)
    try await js("window.__ivCancelClicks = 0; document.getElementById('imgcancel').addEventListener('click', function () { window.__ivCancelClicks++; }); 0")
    let ivReply = try await js(PasswordsPageScript.dispatchScript(.agentFill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                             token: ivTok, username: "octo", password: "secret"))) as? [String: Any]
    try await PageScriptInjection.drainPage(webView, ms: 150)
    let ivCancelClicks = try await js("window.__ivCancelClicks") as? Int
    XCTAssertEqual(ivReply?["submitted"] as? Bool, false, "image submitter with value='Submit' and alt='Cancel' must not auto-submit")
    XCTAssertEqual(ivReply?["button"] as? String, "Cancel", "image submitter name must use alt, ignoring value")
    XCTAssertEqual(ivCancelClicks, 0)

    // 59. Inline code whose final digit disables the pinned submit button returns incomplete:true with no button
    // (so Dew Agent gets .formChanged instead of recording a normal fill).
    try await load("""
      <p>Use your authenticator app</p>
      <form id="finldis" action="/login" method="post" onsubmit="return false">
        <input id="idu" name="username" autocomplete="username" style="width:200px;height:20px">
        <input id="idp" type="password" autocomplete="current-password" style="width:200px;height:20px">
        <input id="idc" autocomplete="one-time-code" maxlength="6" style="width:120px;height:20px">
        <button id="idb" type="submit" style="width:80px;height:24px">Sign in</button>
      </form>
      """)
    try await until { self.recorder.last("fields") != nil }
    let idTok = try XCTUnwrap(recorder.last("fields")?["token"] as? String)
    try await js("document.getElementById('idc').addEventListener('input', function () { document.getElementById('idb').disabled = true; }); 0")
    let idReply = try await js(PasswordsPageScript.dispatchScript(.agentFill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                             token: idTok, username: "octo", password: "secret", code: "123456"))) as? [String: Any]
    XCTAssertEqual(idReply?["code"] as? Bool, true)
    XCTAssertEqual(idReply?["submitted"] as? Bool, false)
    XCTAssertEqual(idReply?["incomplete"] as? Bool, true, "unsent inline code when final digit disables button must flag incomplete")
    XCTAssertNil(idReply?["button"], "unsent inline code must not advertise a button")

    // 60. Nested extra-wrapped 6+2 split-code widget rejects a 6-digit fill instead of partially filling 6 of 8 cells.
    try await load("""
      <form id="f62wrap" action="javascript:void(0)">
        <div id="w62">
          <div id="w62extra">
            <div id="w62six">
              <input id="s61" autocomplete="one-time-code" inputmode="numeric" maxlength="1" style="width:24px;height:20px">
              <input id="s62" inputmode="numeric" maxlength="1" style="width:24px;height:20px">
              <input id="s63" inputmode="numeric" maxlength="1" style="width:24px;height:20px">
              <input id="s64" inputmode="numeric" maxlength="1" style="width:24px;height:20px">
              <input id="s65" inputmode="numeric" maxlength="1" style="width:24px;height:20px">
              <input id="s66" inputmode="numeric" maxlength="1" style="width:24px;height:20px">
            </div>
          </div>
          <div id="w62two">
            <input id="s67" inputmode="numeric" maxlength="1" style="width:24px;height:20px">
            <input id="s68" inputmode="numeric" maxlength="1" style="width:24px;height:20px">
          </div>
        </div>
      </form>
      """)
    try await js("document.getElementById('s61').focus(); 0")
    try await until { self.recorder.last("focus")?["field"] as? String == "code" }
    let s62Tok = try XCTUnwrap(recorder.last("focus")?["token"] as? String)
    let s62Id = try XCTUnwrap(recorder.last("focus")?["fieldId"] as? Int)
    let s62Reply = try await js(PasswordsPageScript.dispatchScript(.fillCode(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                             token: s62Tok, code: "123456", expectedFieldId: s62Id))) as? [String: Any]
    let s62Vals = try await js("['s61','s62','s63','s64','s65','s66','s67','s68'].map(function(i){return document.getElementById(i).value;}).join('')") as? String
    XCTAssertEqual(s62Reply?["code"] as? Bool, false, "extra-wrapped 6+2 split-code widget must be rejected for a 6-digit code")
    XCTAssertEqual(s62Vals, "")
  }

  func testHardeningUnfocusedPointerCodeAutoAdvanceAndLayoutShift() async throws {
    try await DOMTestWebViewPool.runScenarios([
      // 61. Pointer-down on an unfocused code box (activeElement === document.body) allows its picker fill,
      // while moving focus to another element during Touch ID retires that pointer-down target.
      Self.scenario("""
        <form id="fptrcode" action="javascript:void(0)">
          <input id="ptrc" autocomplete="one-time-code" inputmode="numeric" maxlength="6" style="width:120px;height:20px">
          <button id="ptrbtn" type="button" tabindex="0">Cancel</button>
        </form>
        """) { p in
      try await p.js("document.getElementById('ptrc').dispatchEvent(new PointerEvent('pointerdown', { bubbles: true })); 0")
      try await p.until { p.recorder.last("focus")?["field"] as? String == "code" }
      let ptrTok = try XCTUnwrap(p.recorder.last("focus")?["token"] as? String)
      let ptrId1 = try XCTUnwrap(p.recorder.last("focus")?["fieldId"] as? Int)
      let ptrReply1 = try await p.js(PasswordsPageScript.dispatchScript(.fillCode(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                                token: ptrTok, code: "246810", expectedFieldId: ptrId1, fromFocus: true))) as? [String: Any]
      let ptrVal1 = try await p.js("document.getElementById('ptrc').value") as? String
      XCTAssertEqual(ptrReply1?["code"] as? Bool, true, "unfocused pointerdown on code box must allow picker fill when focus stays on body")
      XCTAssertEqual(ptrVal1, "246810")

      // Focusing another button during Touch ID must invalidate an unfocused pointerdown target even if that button blurs.
      // Blur first because the prior fill focused #ptrc; assert body focus so ordinary focusout cannot mask pointer invalidation.
      try await p.js("var c = document.getElementById('ptrc'); c.value = ''; c.blur(); 0")
      let ptrActiveBefore2 = try await p.js("document.activeElement && document.activeElement.tagName") as? String
      XCTAssertEqual(ptrActiveBefore2, "BODY", "code box must be blurred to body before testing unfocused pointer invalidation")
      let ptrFocusBefore = p.recorder.all("focus").count
      try await p.js("document.getElementById('ptrc').dispatchEvent(new PointerEvent('pointerdown', { bubbles: true })); 0")
      try await p.until { p.recorder.all("focus").count > ptrFocusBefore }
      let ptrActiveAt2 = try await p.js("document.activeElement && document.activeElement.tagName") as? String
      XCTAssertEqual(ptrActiveAt2, "BODY")
      let ptrId2 = try XCTUnwrap(p.recorder.last("focus")?["fieldId"] as? Int)
      try await p.js("var b = document.getElementById('ptrbtn'); b.focus(); b.blur(); 0")
      let ptrReply2 = try await p.js(PasswordsPageScript.dispatchScript(.fillCode(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                                token: ptrTok, code: "135790", expectedFieldId: ptrId2, fromFocus: true))) as? [String: Any]
      let ptrVal2 = try await p.js("document.getElementById('ptrc').value") as? String
      XCTAssertEqual(ptrReply2?["code"] as? Bool, false, "focusing another element after unfocused pointerdown must invalidate the target")
      XCTAssertEqual(ptrVal2, "")
      },

      // 62. Auto-advance during an unfocused-pointer fill (split code boxes and username->password) must not retire the fill.
      Self.scenario("""
        <form id="fptrsplit" action="javascript:void(0)">
          <input id="uc1" autocomplete="one-time-code" inputmode="numeric" maxlength="1" style="width:24px;height:20px">
          <input id="uc2" inputmode="numeric" maxlength="1" style="width:24px;height:20px">
        </form>
        """) { p in
      try await p.js("document.getElementById('uc1').addEventListener('input', function () { document.getElementById('uc2').focus(); }); 0")
      let ucActive = try await p.js("document.activeElement && document.activeElement.tagName") as? String
      XCTAssertEqual(ucActive, "BODY")
      try await p.js("document.getElementById('uc1').dispatchEvent(new PointerEvent('pointerdown', { bubbles: true })); 0")
      try await p.until { p.recorder.last("focus")?["field"] as? String == "code" }
      let ucTok = try XCTUnwrap(p.recorder.last("focus")?["token"] as? String)
      let ucId = try XCTUnwrap(p.recorder.last("focus")?["fieldId"] as? Int)
      let ucFocusBeforeFill = p.recorder.all("focus").count
      let ucReply = try await p.js(PasswordsPageScript.dispatchScript(.fillCode(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                              token: ucTok, code: "48", expectedFieldId: ucId, fromFocus: true))) as? [String: Any]
      let ucVals = try await p.js("document.getElementById('uc1').value + document.getElementById('uc2').value") as? String
      XCTAssertEqual(ucReply?["code"] as? Bool, true, "split code auto-advance must keep unfocused-pointer fill intact")
      XCTAssertEqual(ucVals, "48")
      try await PageScriptInjection.drainPage(p.webView, ms: 60)
      XCTAssertEqual(p.recorder.all("focus").count, ucFocusBeforeFill, "completing split code fill on box 2 must not re-announce focus on box 1")
      // Deleting the last digit in continuation box #uc2 must NOT report #uc2 as a username field.
      try await p.js("var c2 = document.getElementById('uc2'); c2.value = ''; c2.dispatchEvent(new Event('input', { bubbles: true })); 0")
      try await PageScriptInjection.drainPage(p.webView, ms: 80)
      XCTAssertEqual(p.recorder.all("focus").count, ucFocusBeforeFill, "emptying a split-code continuation box must not report username focus")
      },

      // A split-code form that auto-submits synchronously from an unlabelled final box's input listener must not
      // record that final digit as a username.
      Self.scenario("""
        <form id="fsplitauto" action="javascript:void(0)">
          <input id="sa1" autocomplete="one-time-code" inputmode="numeric" maxlength="1" style="width:24px;height:20px">
          <input id="sa2" inputmode="numeric" maxlength="1" style="width:24px;height:20px">
        </form>
        """) { p in
      try await p.js("document.getElementById('sa2').addEventListener('input', function () { document.getElementById('fsplitauto').requestSubmit(); }); 0")
      try await p.js("document.getElementById('sa1').focus(); 0")
      try await p.until { p.recorder.last("focus")?["field"] as? String == "code" }
      let sautoTok = try XCTUnwrap(p.recorder.last("focus")?["token"] as? String)
      let sautoId = try XCTUnwrap(p.recorder.last("focus")?["fieldId"] as? Int)
      let sautoReply = try await p.js(PasswordsPageScript.dispatchScript(.fillCode(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                                 token: sautoTok, code: "64", expectedFieldId: sautoId, fromFocus: true))) as? [String: Any]
      XCTAssertEqual(sautoReply?["code"] as? Bool, true)
      try await PageScriptInjection.drainPage(p.webView, ms: 80)
      XCTAssertTrue(p.recorder.all("username").isEmpty, "auto-submitting from a split-code final box's input handler must not record its digit as a username")
      },

      // Split-code widgets where every box carries autocomplete="one-time-code" must not open a picker on continuation boxes.
      Self.scenario("""
        <form id="fallotc" action="javascript:void(0)">
          <input id="ao1" autocomplete="one-time-code" inputmode="numeric" maxlength="1" style="width:24px;height:20px">
          <input id="ao2" autocomplete="one-time-code" inputmode="numeric" maxlength="1" style="width:24px;height:20px">
        </form>
        """) { p in
      try await p.js("document.getElementById('ao2').focus(); 0")
      try await PageScriptInjection.drainPage(p.webView, ms: 100)
      XCTAssertTrue(p.recorder.all("focus").isEmpty, "focusing a continuation one-time-code box before fill must not open a picker")
      try await p.js("document.getElementById('ao1').focus(); 0")
      try await p.until { p.recorder.last("focus")?["field"] as? String == "code" }
      let aoTok = try XCTUnwrap(p.recorder.last("focus")?["token"] as? String)
      let aoId1 = try XCTUnwrap(p.recorder.last("focus")?["fieldId"] as? Int)
      let aoReply1 = try await p.js(PasswordsPageScript.dispatchScript(.fillCode(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                               token: aoTok, code: "73", expectedFieldId: aoId1, fromFocus: true))) as? [String: Any]
      XCTAssertEqual(aoReply1?["code"] as? Bool, true)
      let aoFocusAfterFill = p.recorder.all("focus").count
      try await p.js("""
        var a2 = document.getElementById('ao2');
        a2.focus();
        a2.value = '';
        a2.dispatchEvent(new Event('input', { bubbles: true }));
        a2.dispatchEvent(new PointerEvent('pointerdown', { bubbles: true })); 0
        """)
      try await PageScriptInjection.drainPage(p.webView, ms: 100)
      XCTAssertEqual(p.recorder.all("focus").count, aoFocusAfterFill, "focusing, clearing, or clicking a continuation one-time-code box must not open a picker")
      try await p.js("var a1 = document.getElementById('ao1'); a1.value = ''; a1.focus(); 0")
      try await p.until { p.recorder.all("focus").count > aoFocusAfterFill && p.recorder.last("focus")?["field"] as? String == "code" }
      let aoId2 = try XCTUnwrap(p.recorder.last("focus")?["fieldId"] as? Int)
      let aoReply2 = try await p.js(PasswordsPageScript.dispatchScript(.fillCode(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                               token: aoTok, code: "91", expectedFieldId: aoId2, fromFocus: true))) as? [String: Any]
      let aoVals2 = try await p.js("document.getElementById('ao1').value + document.getElementById('ao2').value") as? String
      XCTAssertEqual(aoReply2?["code"] as? Bool, true, "leading one-time-code box must still open a picker and fill all boxes")
      XCTAssertEqual(aoVals2, "91")
      },

      Self.scenario("""
        <form id="fptrlogin" action="javascript:void(0)">
          <input id="uu" name="username" autocomplete="username" style="width:150px;height:20px">
          <input id="up" type="password" autocomplete="current-password" style="width:150px;height:20px">
        </form>
        """) { p in
      try await p.until { p.recorder.last("fields") != nil }
      try await p.js("document.getElementById('uu').addEventListener('input', function () { document.getElementById('up').focus(); }); 0")
      let ulActive = try await p.js("document.activeElement && document.activeElement.tagName") as? String
      XCTAssertEqual(ulActive, "BODY")
      try await p.js("document.getElementById('uu').dispatchEvent(new PointerEvent('pointerdown', { bubbles: true })); 0")
      try await p.until { p.recorder.last("focus")?["field"] as? String == "username" }
      let ulTok = try XCTUnwrap(p.recorder.last("focus")?["token"] as? String)
      let ulId = try XCTUnwrap(p.recorder.last("focus")?["fieldId"] as? Int)
      let ulFocusBefore = p.recorder.all("focus").count
      let ulReply = try await p.js(PasswordsPageScript.dispatchScript(.fill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                          token: ulTok, username: "alice@example.com", password: "s3cret!",
                                                                          expectedFieldId: ulId, fromFocus: true))) as? [String: Any]
      let ulU = try await p.js("document.getElementById('uu').value") as? String
      let ulP = try await p.js("document.getElementById('up').value") as? String
      XCTAssertEqual(ulReply?["user"] as? Bool, true)
      XCTAssertEqual(ulReply?["pass"] as? Bool, true, "username->password auto-advance must keep unfocused-pointer login fill intact")
      XCTAssertEqual(ulU, "alice@example.com")
      XCTAssertEqual(ulP, "s3cret!")
      // After auto-advance lands focus on #up, the script must publish #up's focus so a second account pick succeeds.
      try await p.until { p.recorder.all("focus").count > ulFocusBefore && p.recorder.last("focus")?["field"] as? String == "password" }
      let ulPassId = try XCTUnwrap(p.recorder.last("focus")?["fieldId"] as? Int)
      let ulReply2 = try await p.js(PasswordsPageScript.dispatchScript(.fill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                           token: ulTok, username: "bob@example.com", password: "second-pw!",
                                                                           expectedFieldId: ulPassId, fromFocus: true))) as? [String: Any]
      let ulU2 = try await p.js("document.getElementById('uu').value") as? String
      let ulP2 = try await p.js("document.getElementById('up').value") as? String
      XCTAssertEqual(ulReply2?["user"] as? Bool, true, "second account selection after auto-advance must fill username")
      XCTAssertEqual(ulReply2?["pass"] as? Bool, true, "second account selection after auto-advance must fill password")
      XCTAssertEqual(ulU2, "bob@example.com")
      XCTAssertEqual(ulP2, "second-pw!")
      },

      // Self-focusing password input inside its own input handler under unfocused pointerdown fills cleanly
      // and remains eligible for a subsequent fill while focused.
      Self.scenario("""
        <form id="fselfp" action="javascript:void(0)">
          <input id="selfp" type="password" autocomplete="current-password" style="width:150px;height:20px">
        </form>
        """) { p in
      try await p.until { p.recorder.last("fields")?["hasPassword"] as? Bool == true }
      try await p.js("var sp = document.getElementById('selfp'); sp.addEventListener('input', function () { sp.focus(); }); 0")
      try await p.js("document.getElementById('selfp').dispatchEvent(new PointerEvent('pointerdown', { bubbles: true })); 0")
      try await p.until { p.recorder.last("focus")?["field"] as? String == "password" }
      let selfTok = try XCTUnwrap(p.recorder.last("focus")?["token"] as? String)
      let selfId = try XCTUnwrap(p.recorder.last("focus")?["fieldId"] as? Int)
      let selfReply = try await p.js(PasswordsPageScript.dispatchScript(.fill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                            token: selfTok, username: "", password: "self-focused-pw",
                                                                            expectedFieldId: selfId, fromFocus: true))) as? [String: Any]
      XCTAssertEqual(selfReply?["pass"] as? Bool, true)
      let selfReply2 = try await p.js(PasswordsPageScript.dispatchScript(.fill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                             token: selfTok, username: "", password: "self-focused-pw-2",
                                                                             expectedFieldId: selfId, fromFocus: true))) as? [String: Any]
      let selfVal2 = try await p.js("document.getElementById('selfp').value") as? String
      XCTAssertEqual(selfReply2?["pass"] as? Bool, true)
      XCTAssertEqual(selfVal2, "self-focused-pw-2")
      },

      // 63. Layout shift while an unfocused-pointer picker is open preserves unfocusedPointer, and leaving a reported
      // password-only field from an unfocused pointerdown republishes a fresh title-bar fieldId.
      Self.scenario("""
        <form id="ffshift" action="javascript:void(0)">
          <input id="fshift" autocomplete="one-time-code" inputmode="numeric" maxlength="6" style="width:120px;height:20px">
        </form>
        """) { p in
      let shiftActive1 = try await p.js("document.activeElement && document.activeElement.tagName") as? String
      XCTAssertEqual(shiftActive1, "BODY")
      try await p.js("document.getElementById('fshift').dispatchEvent(new PointerEvent('pointerdown', { bubbles: true })); 0")
      try await p.until { p.recorder.last("focus")?["field"] as? String == "code" }
      let shiftTok = try XCTUnwrap(p.recorder.last("focus")?["token"] as? String)
      try await p.dispatch(.list(origin: "https://login.example.com", token: shiftTok, showing: true, highlighted: true))
      func focusRectX(_ message: [String: Any]?) -> Double { ((message?["rect"] as? [String: Any])?["x"] as? NSNumber)?.doubleValue ?? -1 }
      try await p.js("document.getElementById('ffshift').style.marginLeft = '200px'; 0")
      try await p.until { focusRectX(p.recorder.last("focus")) > 200 }
      let shiftActive2 = try await p.js("document.activeElement && document.activeElement.tagName") as? String
      XCTAssertEqual(shiftActive2, "BODY")
      let shiftId2 = try XCTUnwrap(p.recorder.last("focus")?["fieldId"] as? Int)
      let shiftReply = try await p.js(PasswordsPageScript.dispatchScript(.fillCode(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                                 token: shiftTok, code: "778899", expectedFieldId: shiftId2, fromFocus: true))) as? [String: Any]
      let shiftVal = try await p.js("document.getElementById('fshift').value") as? String
      XCTAssertEqual(shiftReply?["code"] as? Bool, true, "layout shift under open unfocused-pointer picker must preserve fill eligibility")
      XCTAssertEqual(shiftVal, "778899")
      },

      Self.scenario("""
        <form id="fpwonly" action="javascript:void(0)">
          <input id="pwonly" type="password" autocomplete="current-password" style="width:150px;height:20px">
          <button id="pwbtn" type="button" tabindex="0">Info</button>
        </form>
        """) { p in
      try await p.until { p.recorder.last("fields")?["hasPassword"] as? Bool == true }
      let pwoTok = try XCTUnwrap(p.recorder.last("fields")?["token"] as? String)
      let pwoId1 = try XCTUnwrap(p.recorder.last("fields")?["fieldId"] as? Int)
      let pwoActive = try await p.js("document.activeElement && document.activeElement.tagName") as? String
      XCTAssertEqual(pwoActive, "BODY")
      try await p.js("document.getElementById('pwonly').dispatchEvent(new PointerEvent('pointerdown', { bubbles: true })); 0")
      try await p.until { p.recorder.last("focus")?["field"] as? String == "password" }
      let pwoFieldsBefore = p.recorder.all("fields").count
      try await p.js("document.getElementById('pwbtn').focus(); 0")
      try await p.until { p.recorder.all("fields").count > pwoFieldsBefore }
      let pwoId2 = try XCTUnwrap(p.recorder.last("fields")?["fieldId"] as? Int)
      XCTAssertGreaterThan(pwoId2, pwoId1, "leaving unfocused pointerdown on reported password field must republish a fresh fieldId")
      let pwoStale = try await p.js(PasswordsPageScript.dispatchScript(.fill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                           token: pwoTok, username: "", password: "stale",
                                                                           expectedFieldId: pwoId1, fromFocus: false))) as? [String: Any]
      XCTAssertEqual(pwoStale?["pass"] as? Bool, false, "retired fieldId must remain rejected")
      let pwoFresh = try await p.js(PasswordsPageScript.dispatchScript(.fill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                           token: pwoTok, username: "", password: "pw-only-secret",
                                                                           expectedFieldId: pwoId2, fromFocus: false))) as? [String: Any]
      let pwoVal = try await p.js("document.getElementById('pwonly').value") as? String
      XCTAssertEqual(pwoFresh?["pass"] as? Bool, true, "republished title-bar fieldId must fill the password-only field")
      XCTAssertEqual(pwoVal, "pw-only-secret")
      },
    ])
  }

  func testHardeningShadowWeakRefsSubframePointerAndAdoptedInputs() async throws {
    try await DOMTestWebViewPool.runScenarios([
      // 64. A password added to a shadow root previously visited through a button is discovered via watchedRootList WeakRefs.
      Self.scenario("<div id=\"shpw\"></div>") { p in
      try await p.js("""
        var host = document.getElementById('shpw');
        var sr = host.attachShadow({ mode: 'open' });
        sr.innerHTML = '<button id="shpwbtn" type="button" tabindex="0">Show</button>';
        sr.getElementById('shpwbtn').focus();
        window.__shpwRoot = sr; 0
        """)
      try await PageScriptInjection.drainPage(p.webView, ms: 120)
      XCTAssertNil(p.recorder.last("fields"), "button-only shadow root must not announce login fields")
      try await p.js("""
        var f = document.createElement('form');
        f.action = 'javascript:void(0)';
        var p = document.createElement('input');
        p.id = 'shpwfield';
        p.type = 'password';
        p.style.cssText = 'width:150px;height:20px';
        f.appendChild(p);
        window.__shpwRoot.appendChild(f);
        var bump = document.createElement('div');
        bump.id = 'shpwmut';
        document.body.appendChild(bump); 0
        """)
      try await p.until { p.recorder.last("fields")?["hasPassword"] as? Bool == true }
      },

      // 65. Subframes require genuine live focus for pointerdown suggestions (never unfocusedPointer),
      // focusing inside a child iframe invalidates a main-frame unfocused-pointer selection, and blurring a focused button
      // during pointerdown still allows top-frame unfocused-pointer fill.
      Self.scenario("""
        <form id="ftop" action="javascript:void(0)">
          <input id="topc" autocomplete="one-time-code" inputmode="numeric" maxlength="6" style="width:120px;height:20px">
          <button id="topbtn" type="button" tabindex="0">Top</button>
        </form>
        <iframe id="cf" style="width:300px;height:120px;border:0"
          srcdoc="<form id='cf1' action='javascript:void(0)'><input id='cfc' autocomplete='one-time-code' inputmode='numeric' maxlength='6' style='width:120px;height:20px'><button id='cfbtn' type='button' tabindex='0'>Child</button></form><form id='cf2' action='javascript:void(0)'><input id='cfp1' type='password' style='width:120px;height:20px'></form><form id='cf3' action='javascript:void(0)'><input id='cfp2' type='password' style='width:120px;height:20px'></form>"></iframe>
        """) { p in
      for _ in 0..<100 {
        if (try? await p.js("document.getElementById('cf').contentDocument && document.getElementById('cf').contentDocument.getElementById('cfp2') ? 1 : 0") as? Int) == 1 { break }
        try await Task.sleep(for: .milliseconds(20))
      }
      // 65a. Unfocused pointerdown inside a child iframe does not announce focus, and an unfocused pointerdown on a
      // second iframe field while the first keeps focus must not overwrite the watched field or break its fill.
      try await p.js("document.getElementById('cf').contentDocument.getElementById('cfc').dispatchEvent(new PointerEvent('pointerdown', { bubbles: true })); 0")
      try await PageScriptInjection.drainPage(p.webView, ms: 120)
      let subUnfocusedCount = p.recorder.all("focus").filter { !$0.isMainFrame }.count
      XCTAssertEqual(subUnfocusedCount, 0, "unfocused pointerdown in a subframe must not announce focus")

      try await p.js("document.getElementById('cf').contentDocument.getElementById('cfp1').focus(); 0")
      try await p.until { p.recorder.all("focus").contains { !$0.isMainFrame && $0.body["field"] as? String == "password" } }
      let cfpFocus = try XCTUnwrap(p.recorder.all("focus").last { !$0.isMainFrame })
      let cfpTok = try XCTUnwrap(cfpFocus.body["token"] as? String)
      let cfpId = try XCTUnwrap(cfpFocus.body["fieldId"] as? Int)
      try await p.js("document.getElementById('cf').contentDocument.getElementById('cfp2').dispatchEvent(new PointerEvent('pointerdown', { bubbles: true })); 0")
      try await PageScriptInjection.drainPage(p.webView, ms: 80)
      try await p.dispatch(.fill(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                               token: cfpTok, username: "", password: "subframe-first-pw",
                               expectedFieldId: cfpId, fromFocus: true))
      let cfp1Val = try await p.js("document.getElementById('cf').contentDocument.getElementById('cfp1').value") as? String
      let cfp2Val = try await p.js("document.getElementById('cf').contentDocument.getElementById('cfp2').value") as? String
      XCTAssertEqual(cfp1Val, "subframe-first-pw", "unfocused pointerdown on second iframe field must not break first field's fill")
      XCTAssertEqual(cfp2Val, "")
      try await p.js("var tb0 = document.getElementById('topbtn'); tb0.focus(); tb0.blur(); 0")
      let topActiveBefore65b = try await p.js("document.activeElement && document.activeElement.tagName") as? String
      XCTAssertEqual(topActiveBefore65b, "BODY", "parent document must hold body focus before testing top-frame unfocused pointerdown")

      // 65b. Focusing and blurring a button inside a child iframe invalidates a main-frame unfocused-pointer selection,
      // while a window blur with body still active (native picker / Touch ID) keeps it alive.
      try await p.js("document.getElementById('topc').dispatchEvent(new PointerEvent('pointerdown', { bubbles: true })); 0")
      try await p.until { p.recorder.all("focus").contains { $0.isMainFrame && $0.body["field"] as? String == "code" } }
      let topFocus = try XCTUnwrap(p.recorder.all("focus").last { $0.isMainFrame })
      let topTok = try XCTUnwrap(topFocus.body["token"] as? String)
      let topId = try XCTUnwrap(topFocus.body["fieldId"] as? Int)
      let topBlursBefore65b = p.recorder.all("blur").count
      try await p.js("window.dispatchEvent(new FocusEvent('blur')); 0")
      try await PageScriptInjection.drainPage(p.webView, ms: 60)
      let bodyBlurDetached = p.recorder.all("blur").dropFirst(topBlursBefore65b).contains {
        $0.isMainFrame && $0.body["token"] as? String == topTok && $0.body["detached"] as? Bool == true
      }
      XCTAssertFalse(bodyBlurDetached, "window blur while body remains active must not retire top-frame unfocused-pointer selection")
      try await p.js("""
        window.__topWinBlurred = false;
        window.addEventListener('blur', function () { window.__topWinBlurred = true; }, { once: true });
        var cb = document.getElementById('cf').contentDocument.getElementById('cfbtn');
        cb.focus();
        cb.blur();
        if (!window.__topWinBlurred) window.dispatchEvent(new FocusEvent('blur')); 0
        """)
      try await p.until {
        p.recorder.all("blur").dropFirst(topBlursBefore65b).contains {
          $0.isMainFrame && $0.body["token"] as? String == topTok && $0.body["detached"] as? Bool == true
        }
      }
      // Remove #cf without focusing any parent element so neither focusin nor matchesLiveFocus can mask an unretired binding.
      try await p.js("document.getElementById('cf').remove(); 0")
      let topActiveAfter65b = try await p.js("document.activeElement && document.activeElement.tagName") as? String
      XCTAssertEqual(topActiveAfter65b, "BODY")
      let topReply = try await p.js(PasswordsPageScript.dispatchScript(.fillCode(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                               token: topTok, code: "556677", expectedFieldId: topId, fromFocus: true))) as? [String: Any]
      let topVal = try await p.js("document.getElementById('topc').value") as? String
      XCTAssertEqual(topReply?["code"] as? Bool, false, "focusing inside a child iframe must invalidate a main-frame unfocused-pointer target")
      XCTAssertEqual(topVal, "")

      // 65c. When a button keeps focus during pointerdown (default click focus canceled), no picker opens;
      // when that button blurs during pointerdown leaving body focus, top-frame unfocused-pointer fill succeeds.
      let keptBtnFocusBefore = p.recorder.all("focus").count
      try await p.js("document.getElementById('topbtn').focus(); document.getElementById('topc').dispatchEvent(new PointerEvent('pointerdown', { bubbles: true })); 0")
      try await PageScriptInjection.drainPage(p.webView, ms: 120)
      XCTAssertEqual(p.recorder.all("focus").count, keptBtnFocusBefore, "pointerdown while a button keeps focus must not open a picker")

      let blurBtnFocusBefore = p.recorder.all("focus").count
      try await p.js("""
        var tb = document.getElementById('topbtn');
        var tc = document.getElementById('topc');
        tb.focus();
        tc.addEventListener('pointerdown', function () { tb.blur(); }, { once: true });
        tc.dispatchEvent(new PointerEvent('pointerdown', { bubbles: true })); 0
        """)
      try await p.until { p.recorder.all("focus").count > blurBtnFocusBefore }
      let blurBtnId = try XCTUnwrap(p.recorder.last("focus")?["fieldId"] as? Int)
      let blurBtnReply = try await p.js(PasswordsPageScript.dispatchScript(.fillCode(origin: "https://login.example.com", pageOrigin: "https://login.example.com",
                                                                                   token: topTok, code: "112233", expectedFieldId: blurBtnId, fromFocus: true))) as? [String: Any]
      let blurBtnVal = try await p.js("document.getElementById('topc').value") as? String
      XCTAssertEqual(blurBtnReply?["code"] as? Bool, true, "blurring a prior button during pointerdown must allow top-frame unfocused-pointer fill")
      XCTAssertEqual(blurBtnVal, "112233")
      },

      // 66. A shadow host visited in the main frame and then adopted by a same-origin iframe must not publish fields under the main frame.
      Self.scenario("""
        <div id="adhost"></div>
        <iframe id="adfr" style="width:300px;height:120px;border:0" srcdoc="<body></body>"></iframe>
        """) { p in
      for _ in 0..<100 {
        if (try? await p.js("document.getElementById('adfr').contentDocument && document.getElementById('adfr').contentDocument.body ? 1 : 0") as? Int) == 1 { break }
        try await Task.sleep(for: .milliseconds(20))
      }
      try await p.js("""
        var host = document.getElementById('adhost');
        var sr = host.attachShadow({ mode: 'open' });
        sr.innerHTML = '<button id="adbtn" type="button" tabindex="0">Show</button>';
        sr.getElementById('adbtn').focus();
        var idoc = document.getElementById('adfr').contentDocument;
        idoc.adoptNode(host);
        idoc.body.appendChild(host);
        var f = idoc.createElement('form');
        f.action = 'javascript:void(0)';
        var p = idoc.createElement('input');
        p.id = 'adpw';
        p.type = 'password';
        p.style.cssText = 'width:150px;height:20px';
        f.appendChild(p);
        sr.appendChild(f);
        var mut = document.createElement('div');
        mut.id = 'admut';
        document.body.appendChild(mut); 0
        """)
      try await PageScriptInjection.drainPage(p.webView, ms: 120)
      let mainAdoptedFields = p.recorder.all("fields").filter { $0.isMainFrame }
      XCTAssertTrue(mainAdoptedFields.isEmpty, "adopted shadow host moved into an iframe must not be reported by the main frame")
      },

      // 67. Moving an unfocused input and its form into another document before the pointerdown timer fires must not publish focus under the old frame.
      Self.scenario("""
        <form id="fmove" action="javascript:void(0)">
          <input id="movec" autocomplete="one-time-code" inputmode="numeric" maxlength="6" style="width:120px;height:20px">
        </form>
        <iframe id="movefr" style="width:300px;height:120px;border:0" srcdoc="<body></body>"></iframe>
        """) { p in
      for _ in 0..<100 {
        if (try? await p.js("document.getElementById('movefr').contentDocument && document.getElementById('movefr').contentDocument.body ? 1 : 0") as? Int) == 1 { break }
        try await Task.sleep(for: .milliseconds(20))
      }
      let moveFocusBefore = p.recorder.all("focus").count
      try await p.js("""
        var c = document.getElementById('movec');
        var f = document.getElementById('fmove');
        c.dispatchEvent(new PointerEvent('pointerdown', { bubbles: true }));
        var idoc = document.getElementById('movefr').contentDocument;
        idoc.adoptNode(f);
        idoc.body.appendChild(f); 0
        """)
      try await PageScriptInjection.drainPage(p.webView, ms: 120)
      let mainMoveFocus = p.recorder.all("focus").dropFirst(moveFocusBefore).filter { $0.isMainFrame }
      XCTAssertTrue(mainMoveFocus.isEmpty, "adopting a form into an iframe before pointerdown timer fires must not publish focus under the old frame")
      },

      // 68. Adopting a watched password input into an iframe detaches its old document listeners so focusout in the
      // iframe does not emit a main-frame blur.
      Self.scenario("""
        <form id="fadp" action="javascript:void(0)">
          <input id="adpu" name="username" autocomplete="username" style="width:150px;height:20px">
          <input id="adpp" type="password" autocomplete="current-password" style="width:150px;height:20px">
        </form>
        <iframe id="adpfr" style="width:300px;height:120px;border:0" srcdoc="<body></body>"></iframe>
        """) { p in
      for _ in 0..<100 {
        if (try? await p.js("document.getElementById('adpfr').contentDocument && document.getElementById('adpfr').contentDocument.body ? 1 : 0") as? Int) == 1 { break }
        try await Task.sleep(for: .milliseconds(20))
      }
      try await p.js("document.getElementById('adpp').focus(); 0")
      try await p.until { p.recorder.all("focus").contains { $0.isMainFrame && $0.body["field"] as? String == "password" } }
      try await p.js("""
        var f = document.getElementById('fadp');
        var idoc = document.getElementById('adpfr').contentDocument;
        idoc.adoptNode(f);
        idoc.body.appendChild(f); 0
        """)
      try await PageScriptInjection.drainPage(p.webView, ms: 80)
      let adpMainBlurBefore = p.recorder.all("blur").filter { $0.isMainFrame }.count
      try await p.js("var p = document.getElementById('adpfr').contentDocument.getElementById('adpp'); p.dispatchEvent(new FocusEvent('focusout', { bubbles: true })); 0")
      try await PageScriptInjection.drainPage(p.webView, ms: 80)
      let adpMainBlurAfter = p.recorder.all("blur").filter { $0.isMainFrame }.count
      XCTAssertEqual(adpMainBlurAfter, adpMainBlurBefore, "focusout on an adopted password input inside an iframe must not emit a main-frame blur")
      },
    ])
  }
}
