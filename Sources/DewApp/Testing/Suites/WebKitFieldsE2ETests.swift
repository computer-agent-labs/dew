#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Dew's passwords and address / card autofill on WebKit pages (`WebKitFieldScripts`): the Chromium specs of the `cmd`
/// and `autofill` suites run again with the fixture site on WebKit's list (`WebKitRoutingE2ESuites.setUp`), so their pages
/// open in WebKit, and each fails unless some did; then what only WebKit pages have (page zoom, Dew Agent's sign-in,
/// before and after captures). Explicit only, as the WebKit routing suite: `scripts/run-e2e.sh "webkit-fields"`.
final class WebKitFieldsE2ESuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("webkit-fields", explicitOnly: true) { s in
      s.summary = "Passwords and address / card autofill on WebKit pages: the cmd and autofill specs on WebKit pages, zoom, Dew Agent, captures."
      let web: Set<E2ERequirement> = [.shellDriver, .commandDriver, .fixtures, .realEngine]

      s.mirror([
        "passwords: submit → Save modal → saved → focus → suggestion → fill",
        "passwords: a sign-in drawn late on a busy page lights the key button, also in a background page once shown",
        "passwords: a login in a mini-window asks \"Save password?\" there, not in the main window",
        "passwords: a login field in a mini-window lists the saved logins under it",
        "passwords: the list hangs under a login field the page moves after it's focused",
        "passwords: a site's sign-in pop-up lists the saved logins under its field, a pick fills it, and its sign-in asks to save over the page",
        "passwords: Cancel and Show on a sign-in ask nothing; the key button offers the login and a real sign-in asks",
        "passwords: \"Save password?\" waits until the login worked: not for a wrong password, and after a code step",
        "passwords: a two-step login's first step lists saved logins; sign-up offers none and saves the new password",
        "passwords: a pick on the email of a form that redraws its password box as the email changes fills both",
        "passwords: a strong password is suggested on a sign-up form and saved once it's sent and can be had back on the login form",
        "passwords: a login field on a site with no saved logins opens no list; the key button opens Settings › Passwords",
      ], from: CommandTrackSuites().suites(), wrap: Self.onWebKitPages)
      // The address and card lists open on the person's click in the page: WebKit takes a click into a window that
      // isn't in front only to bring it forward (as Safari), so these need the app in front.
      s.mirror([
        "addresses: submit → Save address → saved → focus → suggestion → form filled → update → Settings",
        "cards: submit → Save card → suggestion → authenticated fill, no security code → cards modal → Settings",
        "cards: a payment provider's frame gets the number, the page the name and expiry, a third origin nothing",
        "list touch: the highlighted login or card shows Touch ID in ⏎'s place and a touch fills it with no sheet; ↓ moves it, no touch fills nothing, Esc ends the wait, ⏎ asks in Dew's card, More Passwords keeps ⏎, Touch ID giving up brings ⏎ back",
      ], from: AutofillSuites().suites(), requires: [.foreground], wrap: Self.onWebKitPages)

      s.test("webkit: Dew Agent signs in on a WebKit page's login form, and its answer says it pressed Sign in", timeout: 60, requires: web) { ctx in
        let (_, d, w) = try await Self.setUp(ctx)
        let passwords = try await Self.builtInPasswords(ctx)
        let (tab, browser) = try await Self.openLogin(ctx, d, w, "/passwords/login.html")
        ctx.expectEqual(browser.pageEngine, .webkit, "a WebKit page")
        let host = try ctx.unwrap(browser.state.url?.host(), "host")
        try Self.saveLogin(ctx, passwords, host: host, username: "e2e-agent", password: "e2e-agent-pass")
        let credential = try ctx.unwrap(passwords.controller.credentials(forPageHost: host).first { $0.username == "e2e-agent" }, "the saved login")
        let result = await passwords.controller.agentFill(tabID: tab, credential: credential)
        ctx.log("agent fill: \(result.outcome), button \(String(describing: result.button)), reached \(result.passwordReachedPage)")
        ctx.expectEqual(result.outcome, .filled(password: true, submitted: true), "Dew Agent filled and pressed Sign in")
        try await ctx.waitForJS(browser, "document.getElementById('u').value === 'e2e-agent' && document.getElementById('p').value === 'e2e-agent-pass'", timeout: 5)
        try await ctx.waitForJS(browser, "!!(window.__result.submitted && window.__result.submitted.n === 1)", timeout: 5)
      }

      s.test("webkit: on a zoomed WebKit page the login list hangs under its field", timeout: 60, requires: web) { ctx in
        let (_, d, w) = try await Self.setUp(ctx)
        let passwords = try await Self.builtInPasswords(ctx)
        let (tab, browser) = try await Self.openLogin(ctx, d, w, "/passwords/login.html")
        ctx.expectEqual(browser.pageEngine, .webkit, "a WebKit page")
        let host = try ctx.unwrap(browser.state.url?.host(), "host")
        try Self.saveLogin(ctx, passwords, host: host, username: "e2e-zoom", password: "e2e-zoom-pass")
        browser.setZoomLevel(2)
        ctx.onCleanup { browser.setZoomLevel(0) }
        try await ctx.waitForJS(browser, "window.innerWidth > 0", timeout: 5)
        await ctx.sleep(0.3)
        _ = try await ctx.js(browser, "(function(){ var u = document.getElementById('u'); u.focus(); u.dispatchEvent(new PointerEvent('pointerdown', {bubbles: true})); return true; })()")
        try await ctx.waitUntil("the list up under the field", timeout: 5) { passwords.controller.suggestions[tab]?.visible == true }
        try await ctx.waitUntil("the list drawn", timeout: 3) { E2EViewFrames.frame(SuggestionsOverlay.passwordsProbeID, in: w) != nil }
        let field = try await Self.fieldInWindow(ctx, browser, "u")
        let hangs = await ctx.poll(timeout: 3) {
          guard let list = E2EViewFrames.frame(SuggestionsOverlay.passwordsProbeID, in: w) else { return false }
          return abs(list.minX - field.minX) < 1.5 && abs(list.maxY - (field.minY - 2)) < 1.5
        }
        let list = E2EViewFrames.frame(SuggestionsOverlay.passwordsProbeID, in: w)
        ctx.log("zoom \(browser.state.zoomLevel): field \(field), list \(String(describing: list)), dpr \(passwords.controller.suggestions[tab]?.devicePixelRatio ?? 0)")
        await ctx.sleep(0.4)
        ctx.capture(w, "webkit-zoomed-login-list")
        ctx.expect(hangs, "the list hangs 2 pt under the zoomed field, at its left", "field \(field), list \(String(describing: list))")
      }

      s.test("webkit: captures before (no Dew scripts on WebKit pages, as before this change) and after, on a WebKit login page",
             timeout: 90, requires: web) { ctx in
        let (app, d, w) = try await Self.setUp(ctx)
        let passwords = try await Self.builtInPasswords(ctx)
        let (tab, browser) = try await Self.openLogin(ctx, d, w, "/passwords/login.html")
        ctx.expectEqual(browser.pageEngine, .webkit, "a WebKit page")
        let host = try ctx.unwrap(browser.state.url?.host(), "host")
        try Self.saveLogin(ctx, passwords, host: host, username: "e2e-capture", password: "e2e-capture-pass")
        let engine = try ctx.unwrap(app.runtime.engine.routing?.webKit as? WebKitBrowserEngine, "the WebKit engine")
        // Before: WebKit pages run none of Dew's page scripts, as they didn't before this change.
        engine.setUserScripts([])
        ctx.onCleanup { passwords.onUserScriptsChanged() }
        browser.reload(ignoringCache: false)
        try await ctx.waitForJS(browser, "window.__ready === true && !!document.getElementById('p')", timeout: 15)
        _ = try await ctx.js(browser, "(function(){ var u = document.getElementById('u'); u.focus(); u.dispatchEvent(new PointerEvent('pointerdown', {bubbles: true})); return true; })()")
        await ctx.sleep(1)
        ctx.expect(passwords.controller.suggestions[tab]?.visible != true, "before: no list")
        ctx.expect(!passwords.showsKeyButton(tabID: tab), "before: no key button")
        ctx.capture(w, "webkit-login-before")
        // After: the scripts as the app gives them.
        passwords.onUserScriptsChanged()
        _ = try await ctx.js(browser, "(window.__beforeReload = true)")
        browser.reload(ignoringCache: false)
        try await ctx.waitForJS(browser, "!window.__beforeReload && window.__ready === true && !!document.getElementById('p')", timeout: 15)
        try await ctx.waitUntil("the key button", timeout: 10) { passwords.showsKeyButton(tabID: tab) }
        _ = try await ctx.js(browser, "(function(){ var u = document.getElementById('u'); u.focus(); u.dispatchEvent(new PointerEvent('pointerdown', {bubbles: true})); return true; })()")
        try await ctx.waitUntil("after: the list", timeout: 5) { passwords.controller.suggestions[tab]?.visible == true }
        await ctx.sleep(0.5)
        ctx.capture(w, "webkit-login-after-list")
        passwords.controller.selectRow(tabID: tab, index: 0)
        try await ctx.waitForJS(browser, "document.getElementById('u').value === 'e2e-capture' && document.getElementById('p').value === 'e2e-capture-pass'", timeout: 10)
        await ctx.sleep(0.3)
        ctx.capture(w, "webkit-login-after-filled")
      }
    },
    E2ESuite("webkit-passkeys", explicitOnly: true) { s in
      s.summary = "Dew's own passkeys on WebKit pages: the passkey store specs on a WebKit page, and before / after captures."
      s.mirror([
        "prompts: Dew's own passkey store: a site creates a passkey, signs in from the card and the field's list, and checks each (patch 0067)",
        "prompts: Dew's passkey card asks for Touch ID in itself with Chromium's request; a touch saves, Use password signs in, and a pick in the field's list asks in Dew's card, all verified (patch 0067)",
      ], from: UISuites().suites(), requires: [.foreground], wrap: Self.passkeysOnWebKitPages)  // the list under the field: a click in the page, as above

      s.test("webkit: a passkey create on a WebKit page, before (WebKit's own: refused in this build) and after (Dew's save card)",
             timeout: 60, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
        let (app, d, w) = try await Self.setUp(ctx)
        let base = try ctx.fixture("/")
        DRMRouteMatcher.e2eHosts.insert("localhost:\(try ctx.unwrap(base.port, "fixture port"))")
        let routing = try ctx.unwrap(app.runtime.engine.routing, "WebKit routing")
        let passwords = try ctx.unwrap(app.passwords, "the password manager")
        for passkey in passwords.allPasskeys() { passwords.deletePasskey(passkey) }
        ctx.onCleanup {
          while app.cards.top != nil { app.cards.topList.dismiss() }
          routing.setWebKitPasskeyStore(passwords.passkeyService)
          for passkey in passwords.allPasskeys() { passwords.deletePasskey(passkey) }
        }
        var page = URLComponents(url: try ctx.fixture("/dialogs/passkey-rp.html"), resolvingAgainstBaseURL: false)!
        page.host = "localhost"
        let url = try ctx.unwrap(page.url, "localhost URL")
        @MainActor func shown() -> (any PasskeyRequest)? {
          if case .passkey(let r)? = app.cards.top { return r } else { return nil }
        }
        // Before: no store for WebKit pages, as before this change.
        routing.setWebKitPasskeyStore(nil)
        let tabID = await d.e2eCreateTab(url: url, workspaceID: d.e2eCurrentWorkspaceID(), parentID: nil, select: true)
        ctx.onCleanup { await d.e2eCloseTab(id: tabID) }
        try await ctx.waitUntil("the page displayed", timeout: 15) { ctx.isDisplayed(d, w, tabID) }
        let b = try ctx.unwrap(d.e2eBrowser(tabID: tabID), "page browser")
        ctx.expectEqual(b.pageEngine, .webkit, "a WebKit page")
        try await ctx.waitForJS(b, "!!document.getElementById('create')", timeout: 15)
        _ = try await ctx.js(b, "(document.getElementById('create').click(), true)", userGesture: true)
        let before = try await ctx.waitForJS(b, "window.__result.create", timeout: 15)
        ctx.log("before: \(before.brief())")
        await ctx.sleep(0.5)
        ctx.expect(shown() == nil, "before: no card of Dew's")
        ctx.capture(w, "webkit-passkey-before")
        // After: the store as the app gives it, from the next document.
        routing.setWebKitPasskeyStore(passwords.passkeyService)
        b.reload(ignoringCache: false)
        try await ctx.waitForJS(b, "!!document.getElementById('create') && !window.__result.create", timeout: 15)
        _ = try await ctx.js(b, "(document.getElementById('create').click(), true)", userGesture: true)
        try await ctx.waitUntil("Dew's save card", timeout: 10) { shown()?.state.step == .chromeProfileCreatePasskey }
        await ctx.sleep(0.6)
        ctx.capture(w, "webkit-passkey-after-save-card")
        shown()?.perform(.createPasskeyAccept)
        let after = try await ctx.waitForJS(b, "window.__result.create", timeout: 15)
        ctx.expect(after["ok"].bool == true, "saved in Dew", after.brief())
        ctx.expect(passwords.allPasskeys().contains { $0.rpID == "localhost" }, "Dew keeps it")
      }

      s.test("webkit: a WebKit page shown past a certificate error gets no WebAuthn, Dew's card or WebKit's, as a Chromium page",
             timeout: 90, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
        let (app, d, w) = try await Self.setUp(ctx)
        guard let origin = ctx.fixtures?.badCertOrigin, let port = origin.port else {
          try ctx.envBlocked("no self-signed fixture origin (the fixture server couldn't make a certificate)")
          return
        }
        DRMRouteMatcher.e2eHosts.insert("localhost:\(port)")
        let passwords = try ctx.unwrap(app.passwords, "the password manager")
        for passkey in passwords.allPasskeys() where passkey.rpID == "localhost" { passwords.deletePasskey(passkey) }
        ctx.onCleanup {
          while app.cards.top != nil { app.cards.topList.dismiss() }
          for passkey in passwords.allPasskeys() where passkey.rpID == "localhost" { passwords.deletePasskey(passkey) }
        }
        let url = origin.appendingPathComponent("dialogs/passkey-rp.html")
        let tree = try await ctx.workspace(d, "Passkeys past a certificate error", tree: [("page", [])], urls: [url])
        try await ctx.clickRow(d, w, tree["page"])
        let tab = try ctx.unwrap(UUID(uuidString: tree["page"]).flatMap { app.library.tab(withID: $0) }, "the page")
        try await ctx.waitUntil("the certificate warning", timeout: 30) { tab.liveState.loadState.error != nil }
        let error = try ctx.unwrap(tab.liveState.loadState.error, "the error")
        try ctx.require(ErrorPageContent.NetError.certErrors.contains(error.code), "a certificate error", "\(error.code) \(error.description)")
        app.runtime.continuePastCertificate(tab, url: error.failedURL ?? url)  // the warning's Continue anyway
        try await ctx.waitUntil("the page past the warning", timeout: 30) {
          guard let b = app.runtime.browser(for: tab) else { return false }
          return tab.liveState.loadState.error == nil && !b.state.isLoading && b.state.documentURL?.path == url.path
        }
        let b = try ctx.unwrap(app.runtime.browser(for: tab), "the page")
        ctx.expectEqual(b.pageEngine, .webkit, "a WebKit page")
        ctx.expect(b.state.passedCertificateError, "shown past its certificate error")
        try await ctx.waitForJS(b, "!!document.getElementById('create')", timeout: 15)
        for button in ["create", "get"] {
          _ = try await ctx.js(b, "(document.getElementById('\(button)').click(), true)", userGesture: true)
          let result = try await ctx.waitForJS(b, "window.__result.\(button)", timeout: 15)
          ctx.log("\(button): \(result.brief())")
          ctx.expect(result["ok"].bool != true && result["error"].string == "NotAllowedError"
                       && result["message"].string == "WebAuthn is not supported on sites with TLS certificate errors.",
                     "\(button): Chromium's refusal", result.brief())
          ctx.expect(app.cards.top == nil, "\(button): no card of Dew's")
        }
        await ctx.sleep(0.4)
        ctx.capture(w, "webkit-passkey-certificate-error-refused")
        ctx.expect(!passwords.allPasskeys().contains { $0.rpID == "localhost" }, "nothing saved")
      }
    }]
  }

  /// A passkey spec on a WebKit page: its relying party (the fixture on localhost) on WebKit's list too.
  @MainActor static func passkeysOnWebKitPages(_ ctx: E2EContext, _ body: E2EBody) async throws {
    try await onWebKitPages(ctx) { ctx in
      let base = try ctx.fixture("/")
      DRMRouteMatcher.e2eHosts.insert("localhost:\(try ctx.unwrap(base.port, "fixture port"))")
      try await body(ctx)
    }
  }

  /// WebKit routing on for the fixture site, and its sign-in and payment fixtures opened in WebKit as the list says
  /// (in use, a login page is a WebKit page when the person reaches it from one: the routing lock keeps its engine).
  @MainActor static func setUp(_ ctx: E2EContext) async throws -> (AppState, any E2EShellDriving, NSWindow) {
    let shell = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
    EngineSwitchLock.e2eNoSignInPages = true
    ctx.onCleanup { EngineSwitchLock.e2eNoSignInPages = false }
    return shell
  }

  /// A Chromium spec on WebKit pages: the fixture site is on WebKit's list for the test; it fails unless WebKit pages
  /// were made.
  @MainActor static func onWebKitPages(_ ctx: E2EContext, _ body: E2EBody) async throws {
    let (app, _, _) = try await Self.setUp(ctx)
    func made() -> Int { (app.runtime.engine.routing?.webKit as? WebKitBrowserEngine)?.nextID ?? 0 }
    let before = made()
    // Each spec starts with the lists' shared unlock closed, as in its own suite: here it follows other suites' tests,
    // and one that opened the unlock (it lasts the app's run) would answer the next fill's ask.
    E2ECommandDriver.system?.passwords?.managerUnlock.lock()
    try await body(ctx)
    ctx.expect(made() > before, "its pages were WebKit pages", "\(made() - before) made")
  }

  /// Dew Keychain as the default password manager for the test (the state restore puts the profile's back).
  @MainActor static func builtInPasswords(_ ctx: E2EContext) async throws -> PasswordsSystem {
    let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
    let passwords = try ctx.unwrap(system.passwords, "PasswordsSystem wired")
    try ctx.require(PasswordsSystem.usesTestStore, "E2E uses the in-memory password store (never the Keychain)")
    if let extensions = system.extensions, extensions.currentPasswordManager != ExtensionDefaults.builtIn {
      extensions.model.setDefaultPasswordManager(ExtensionDefaults.builtIn)
    }
    try await ctx.waitUntil("Dew is the default password manager", timeout: 3) { passwords.controller.isActive }
    let modals = system.env.modals
    ctx.onCleanup { if case .savePassword? = modals.modal { modals.dismiss() } }
    return passwords
  }

  /// A new page at fixture `path` (`alt`: the other origin, not on WebKit's list), shown and ready.
  @MainActor static func openLogin(_ ctx: E2EContext, _ d: any E2EShellDriving, _ w: NSWindow, _ path: String,
                                   alt: Bool = false) async throws -> (UUID, any BrowserHandle) {
    _ = try await ctx.commandTrackShell()
    let f = try ctx.unwrap(ctx.fixtures, "fixtures")
    let tabID = await d.e2eCreateTab(url: f.url(path, alt: alt), workspaceID: d.e2eCurrentWorkspaceID(), parentID: nil, select: true)
    ctx.onCleanup { await d.e2eCloseTab(id: tabID) }
    let tab = try ctx.unwrap(UUID(uuidString: tabID), "tab id")
    try await ctx.waitUntil("the page displayed", timeout: 15) { ctx.isDisplayed(d, w, tabID) }
    let browser = try ctx.unwrap(d.e2eBrowser(tabID: tabID), "page browser")
    try await ctx.waitForJS(browser, "window.__ready === true && !!document.getElementById('p')", timeout: 15)
    return (tab, browser)
  }

  @MainActor static func saveLogin(_ ctx: E2EContext, _ passwords: PasswordsSystem, host: String, username: String, password: String) throws {
    try passwords.controller.store.save(host: host, username: username, password: password, label: "")
    passwords.controller.storeDidChange()
    ctx.onCleanup {
      try? passwords.controller.store.delete(host: host, username: username)
      passwords.controller.storeDidChange()
    }
  }

  /// Field `id` in the window (bottom-left origin, as the list's frame), with the page's zoom.
  @MainActor static func fieldInWindow(_ ctx: E2EContext, _ browser: any BrowserHandle, _ id: String) async throws -> NSRect {
    let r = try await ctx.js(browser, "(function(){ var b = document.getElementById('\(id)').getBoundingClientRect(); return {x: b.left, y: b.top, w: b.width, h: b.height}; })()")
    let zoom = pow(1.2, browser.state.zoomLevel), v = browser.view
    let (fx, fy, fw, fh) = (try ctx.unwrap(r["x"].double, "x") * zoom, try ctx.unwrap(r["y"].double, "y") * zoom,
                            try ctx.unwrap(r["w"].double, "w") * zoom, try ctx.unwrap(r["h"].double, "h") * zoom)
    return v.convert(NSRect(x: fx, y: v.isFlipped ? fy : v.bounds.height - fy - fh, width: fw, height: fh), to: nil)
  }
}
