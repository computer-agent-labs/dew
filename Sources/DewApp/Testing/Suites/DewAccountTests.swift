#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import WebKit

private enum Expect { case full, short, skipped }

@MainActor private final class AccountMenuSeen {
  var titles: [String]?
}

/// The Dew account against the mock server (`scripts/mock-dew`): sign-in flows (emailed code and link, Apple, Google),
/// the check-in, the wire format (`Authorization: Bearer`, device headers), sign-in links from pages, log out, and
/// bringing SigmaOS over from this Mac.
final class DewAccountSuites: E2ESuiteProvider {
  /// The window became the sign-in card and the card is laid out at its size (the card shows at the window's old size
  /// for a moment, until the window has shrunk).
  @MainActor
  static func waitForCard(_ w: NSWindow, _ controller: MainWindowController, _ ctx: E2EContext) async throws {
    try await ctx.waitUntil("the window is the 940 × 560 card, laid out", timeout: 3) {
      controller.showsSignInCard && w.contentView?.bounds.size == Metrics.signInWindowSize
        && E2EViewFrames.frame("signin.welcomeWindow", in: w)?.size == Metrics.signInWindowSize
    }
  }

  /// Until the window's frame stops changing (its grow back after a sign-in).
  @MainActor
  static func waitForWindowToSettle(_ w: NSWindow, _ ctx: E2EContext) async {
    var last: NSRect?
    var stable = 0
    _ = await ctx.poll(timeout: 4, interval: 0.1) {
      stable = w.frame == last ? stable + 1 : 0
      last = w.frame
      return stable >= 4
    }
  }

  /// A right-click at `point` through the app's event queue, as a mouse gives it: the titles of the menu it opens (nil:
  /// none in 2 s), closed again after 0.4 s. `capture`: the screen with the menu open, under that name, when screen
  /// captures are on (a window's capture leaves menus out).
  @MainActor
  static func rightClickMenu(_ ctx: E2EContext, at point: NSPoint, in window: NSWindow, capture: String? = nil) async -> [String]? {
    let seen = AccountMenuSeen()
    let observer = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
      guard let menu = note.object as? NSMenu, menu.supermenu == nil else { return }
      nonisolated(unsafe) let tracked = menu
      // The menu tracks in its own loop: a timer in the common modes still fires there.
      RunLoop.main.add(Timer(timeInterval: 0.4, repeats: false) { _ in
        MainActor.assumeIsolated {
          seen.titles = tracked.items.map { $0.isSeparatorItem ? "—" : $0.title }
          if let capture, let screen = window.screen, E2ECapture.screenCaptureAllowed { _ = ctx.captureScreen(screen, capture) }
          tracked.cancelTracking()
        }
      }, forMode: .common)
    }
    defer { NotificationCenter.default.removeObserver(observer) }
    SyntheticInput.mouse(.rightMouseDown, at: point, in: window, post: true)
    SyntheticInput.mouse(.rightMouseUp, at: point, in: window, post: true)
    _ = await ctx.poll(timeout: 2) { seen.titles != nil }
    await ctx.sleep(0.3)  // the menu's own tracking loop ends before the next event
    return seen.titles
  }

  /// The menu a right-click at `point` (window coordinates) would show, from the window's frame view down: Settings and
  /// the other modals sit beside the content view there (`UISuites.contextMenu` starts at the content view, under them).
  @MainActor
  static func contextMenu(at point: NSPoint, in window: NSWindow) -> NSMenu? {
    guard let root = window.contentView?.superview ?? window.contentView,
          let event = NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                         windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else {
      return nil
    }
    var view = root.hitTest(point)
    while let current = view {
      if let menu = current.menu(for: event) { return menu }
      view = current.superview
    }
    return nil
  }

  /// The view tagged `id` in `w` (the tag is a probe view inside it).
  @MainActor
  static func tagged(_ id: String, in w: NSWindow) -> NSView? {
    E2EViewFrames.taggedView(id, in: w).map { $0.superview ?? $0 }
  }

  /// `name`-light and `name`-dark, the app's appearance set back after.
  @MainActor
  static func captureLightAndDark(_ ctx: E2EContext, _ w: NSWindow, _ name: String) async throws {
    let was = NSApp.appearance
    defer { NSApp.appearance = was }
    for (look, suffix) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
      NSApp.appearance = NSAppearance(named: look)
      try await UISuites().waitAppearance(ctx, in: w, dark: look == .darkAqua)
      ctx.capture(w, "\(name)-\(suffix)")
    }
  }

  override func suites() -> [E2ESuite] {
    [E2ESuite("account") { s in
      s.summary = "Dew account: sign-in (emailed code and link, Apple, Google), check-in, Account tab, log out, SigmaOS import — mock server"

      // The server's start page, its stand-in for Google, the way back caught before it loads, and the code exchanged
      // by the server: "Continue with Google" when the default browser is this app.
      s.test("Google in Dew's window: the server's start, Google's page and the way back sign in", requires: [.realEngine, .fixtures]) { ctx in
        try await E2EDew.resetMock(ctx)
        let backend = try E2EDew.backend(ctx)
        backend.account.logOut()
        defer { backend.account.logOut() }
        let session = GoogleSignInSession(config: backend.config, inDew: true)
        ctx.onCleanup { session.cancel() }
        let grant = try await session.start(over: nil)
        await backend.account.signInWithGoogle(grant)
        ctx.expect(backend.account.isSignedIn, "Google's code signs in to the mock server")
        ctx.expectEqual(backend.account.profile?.email, "google-user@example.com", "the authorized Google account is used")
        ctx.expectEqual(try await E2EDew.requests(ctx, path: "/v1/auth/google/code").count, 1, "one code exchange, by the server")
        ctx.expectEqual(try await E2EDew.requests(ctx, path: "/__google/token").count, 0, "the app never asks Google itself")
      }

      // A hidden WebKit view stands in for the default browser, so the test stays off the user's screen and browser.
      s.test("Google in a browser: the server sends the browser back to this Mac's listener, and the code signs in", requires: [.fixtures]) { ctx in
        try await E2EDew.resetMock(ctx)
        let backend = try E2EDew.backend(ctx)
        backend.account.logOut()
        defer { backend.account.logOut() }
        let browser = WKWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 400))
        var answers: [Result<GoogleSignIn.Grant, any Error>] = []
        let flow = GoogleBrowserSignIn(config: backend.config)
        ctx.onCleanup { flow.cancel() }
        flow.start(open: { browser.load(URLRequest(url: $0)) }) { answers.append($0) }
        try await ctx.waitUntil("the answer reaches the listener", timeout: 15) { !answers.isEmpty }
        await backend.account.signInWithGoogle(try ctx.unwrap(answers.first, "Google's answer").get())
        ctx.expectEqual(backend.account.profile?.email, "google-user@example.com", "the code signs in to the mock server")
        try await ctx.waitUntil("the tab no longer shows the code in its address", timeout: 5) {
          browser.url?.path == "/" && browser.url?.query == nil
        }
        flow.cancel()
        ctx.expectEqual(answers.count, 1, "answers once")
      }

      // A hidden WebKit view stands in for Safari, so the test stays off the user's screen and out of their browser.
      s.test("Apple in a browser: Apple's post, the server's redirect and this Mac's listener sign in", requires: [.fixtures]) { ctx in
        try await E2EDew.resetMock(ctx)
        let backend = try E2EDew.backend(ctx)
        backend.account.logOut()
        defer { backend.account.logOut() }
        try await E2EDew.mock(ctx, "POST", "/__mock/apple", body: [
          "email": "browser-apple@example.com", "sub": "browser-apple", "name": "Apple Browser", "autoSubmitMs": 50,
        ])
        var config = backend.config
        config.appleBrowserReturnURL = config.api("/auth/apple/return")
        let browser = WKWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 400))
        var answers: [Result<AppleSignInResponse.Identity, any Error>] = []
        let flow = AppleBrowserSignIn(config: config)
        ctx.onCleanup { flow.cancel() }
        flow.start(open: { browser.load(URLRequest(url: $0)) }) { answers.append($0) }
        try await ctx.waitUntil("the answer reaches the listener", timeout: 15) { !answers.isEmpty }
        let identity = try ctx.unwrap(answers.first, "Apple's answer").get()
        ctx.expectEqual(identity.name, "Apple Browser", "the name comes through, spaces and all")
        await backend.account.signInWithApple(idToken: identity.idToken, nonce: try ctx.unwrap(identity.nonce, "nonce"), name: identity.name)
        ctx.expect(backend.account.isSignedIn, "the token signs in to the mock server")
        ctx.expectEqual(backend.account.profile?.email, "browser-apple@example.com", "Apple account")
        try await ctx.waitUntil("the tab no longer shows the token in its address", timeout: 5) {
          browser.url?.path == "/" && browser.url?.query == nil
        }
        flow.cancel()
        ctx.expectEqual(answers.count, 1, "answers once")
      }

      s.test("Google window: cancel and a queued answer complete only once") { ctx in
        let engine = MockBrowserEngine()
        let window = GoogleBrowserSignInWindow(engine: engine)
        var answers: [Result<URL, any Error>] = []
        let way = URL(string: "http://127.0.0.1:5555/google-return?state=st&code=C")!
        window.start(url: URL(string: "https://accounts.google.com")!, over: nil, isReturn: { $0 == way }) { answers.append($0) }
        let handle = engine.createBrowser(BrowserConfig(initialURL: nil))
        defer { handle.close(force: true) }
        let other = NavigationRequest(url: URL(string: "https://accounts.google.com/signin")!, isMainFrame: true, userGesture: false, isRedirect: true, transition: "link")
        ctx.expectEqual(window.browser(handle, decidePolicyFor: other), .allow, "Google's own pages load")
        let request = NavigationRequest(url: way, isMainFrame: true, userGesture: false, isRedirect: true, transition: "link")
        ctx.expectEqual(window.browser(handle, decidePolicyFor: request), .cancel, "the way back is caught, not loaded")
        window.cancel()
        _ = await ctx.poll(timeout: 0.1) { answers.count != 1 }
        ctx.expectEqual(answers.count, 1, "queued callback after cancellation is ignored")
        if case .failure(let error) = answers.first {
          ctx.expectEqual(error as? DewAPIError, .invalidInput("Google sign-in was canceled."), "cancellation is preserved")
        } else { ctx.expect(false, "cancellation must win over the late callback") }
      }

      s.test("Google window: Command shortcuts copy, paste into a password, select all and undo", requires: [.realEngine, .fixtures, .foreground]) { ctx in
        let app = try ctx.unwrap(E2EDew.app, "app")
        let oldGate = app.enforcesAccountGate
        let backend = try E2EDew.backend(ctx)
        backend.account.logOut()
        app.enforcesAccountGate = true
        let signIn = GoogleBrowserSignInWindow(engine: ctx.engine)
        signIn.start(url: try ctx.fixture("/keyboard/typing.html"), over: nil) { _ in }
        let window = try ctx.unwrap(signIn.window, "Google window")
        let browser = try ctx.unwrap(signIn.browser, "Google browser")
        // Preserve all pasteboard formats without printing their contents.
        let savedClipboard = NSPasteboard.general.pasteboardItems?.map { item in
          item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
        } ?? []
        defer {
          signIn.cancel()
          app.enforcesAccountGate = oldGate
          NSPasteboard.general.clearContents()
          let restored = savedClipboard.map { formats in
            let item = NSPasteboardItem()
            for (type, data) in formats { item.setData(data, forType: type) }
            return item
          }
          NSPasteboard.general.writeObjects(restored)
        }
        try await ctx.env.ensureForeground(window)
        try await ctx.waitForJS(browser, "window.__ready === true", timeout: 15)
        _ = try await browser.evaluateJavaScript("document.getElementById('plain').value = 'fixture-password'")
        try await ctx.focusField("plain", in: browser, window: window)
        await E2EInput.press("a", modifiers: .command, in: window)
        await E2EInput.press("c", modifiers: .command, in: window)
        try await ctx.waitUntil("Command-C copies fixture text", timeout: 5) {
          NSPasteboard.general.string(forType: .string) == "fixture-password"
        }
        try await ctx.focusField("pw", in: browser, window: window)
        await E2EInput.press("v", modifiers: .command, in: window)
        let pasted = try await ctx.waitForJS(browser, "document.getElementById('pw').value || null", timeout: 5)
        ctx.expectEqual(pasted.string, "fixture-password", "Command-V pastes into a secure input while signed out")
        await E2EInput.press("a", modifiers: .command, in: window)
        await ctx.typeKeys("x", in: window)
        let selected = try await ctx.waitForJS(browser, "document.getElementById('pw').value === 'x' ? 'selected' : null", timeout: 5)
        ctx.expectEqual(selected.string, "selected", "Command-A selects the whole password")
        await E2EInput.press("z", modifiers: .command, in: window)
        let undone = try await ctx.waitForJS(browser, "document.getElementById('pw').value === 'fixture-password' ? 'restored' : null", timeout: 5)
        ctx.expectEqual(undone.string, "restored", "Command-Z undoes editing in the Google window")
      }

      s.test("account setup: never finished → the whole setup; finished with a synced library → the short one; a server without the flag → as before",
             requires: [.fixtures, .shellDriver]) { ctx in
        try await E2EDew.resetMock(ctx)
        let app = try ctx.unwrap(E2EDew.app, "app")
        let backend = try E2EDew.backend(ctx)
        let commands = try ctx.unwrap(app.commandSystem, "commands")
        let sync = try ctx.unwrap(backend.sync, "sync")
        let oldOnboarding = app.onboarding
        let oldGate = app.enforcesAccountGate
        let oldAutoSync = sync.autoSync
        defer {
          app.onboarding = oldOnboarding
          app.enforcesAccountGate = oldGate
          backend.account.logOut()
          sync.setAutoSync(oldAutoSync, showNotification: false)
        }
        // Signed out and setting up, the window is the card; the next test starts once it's back to its frame.
        if let w = app.services.windows.controller(of: app)?.window { ctx.onCleanup { await Self.waitForWindowToSettle(w, ctx) } }
        app.enforcesAccountGate = true
        // (the account before this sign-in, or nil for one the server makes now; synced workspaces; what setup does)
        let cases: [(String, [String: Any]?, Bool, Expect)] = [
          ("a new account", nil, false, .full),
          ("an account that never finished setup", ["setupFinished": false], false, .full),
          ("finished on another Mac, nothing synced", ["setupFinished": true], false, .full),
          ("finished on another Mac, its library synced", ["setupFinished": true], true, .short),
          ("never finished, its library synced", ["setupFinished": false], true, .full),
          ("an existing account, a server without the flag", ["serverWithoutSetupFlag": true], false, .skipped),
        ]
        for (index, (what, existing, synced, expect)) in cases.enumerated() {
          backend.account.logOut()
          sync.setAutoSync([], showNotification: false)
          let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dew-account-setup-\(UUID().uuidString)")
          defer { try? FileManager.default.removeItem(at: directory) }
          let setup = OnboardingSystem(commands: commands, importer: nil, userDataDirectory: directory)
          setup.allowsDefaultBrowserChange = false
          setup.allowsDockChange = false
          setup.startsWalkthroughOnCompletion = false
          app.onboarding = setup
          var completions = 0
          setup.onFinished = { completions += 1 }
          let email = "setup-route-\(index)-\(UUID().uuidString.prefix(6).lowercased())@example.com"
          if var fields = existing {
            fields["email"] = email
            fields["name"] = "Route Tester"
            try await E2EDew.mock(ctx, "POST", "/__mock/user", body: fields)
          }
          if synced { try await E2EDew.mock(ctx, "POST", "/__mock/records", body: ["email": email, "preset": "baseline"]) }
          await backend.account.signInWithApple(idToken: E2EDew.mockIDToken(sub: "sub-\(email)", email: email), nonce: E2EDew.mockNonce, name: "Apple Tester")
          ctx.expect(backend.account.isSignedIn, "\(what): signs in")
          try await ctx.waitUntil("\(what): checked in", timeout: 5) { backend.account.setupRoute != nil }
          app.reconcileAccountOnboarding()
          // A synced library turns Workspaces & Pages sync on by itself; nothing synced, it stays off.
          ctx.expectEqual(sync.autoSync.contains(.session), synced, "\(what): auto-sync \(synced ? "on by itself" : "stays off")")
          switch expect {
          case .full:
            ctx.expect(app.onboarding === setup && !setup.model.isShort, "\(what): the whole setup")
            setup.startsWalkthroughOnCompletion = true
            ctx.expect(setup.walksOnCompletion, "\(what): the tour after it")
            setup.startsWalkthroughOnCompletion = false
            ctx.expectEqual(setup.model.page, .importData, "\(what): from the browsers")
            ctx.expectEqual(completions, 0, "\(what): not dismissed")
          case .short:
            ctx.expect(app.onboarding === setup && setup.model.isShort, "\(what): the short setup")
            ctx.expectEqual(setup.model.path, [.defaultBrowser, .welcome], "\(what): the default browser and the welcome")
            setup.startsWalkthroughOnCompletion = true
            ctx.expect(!setup.walksOnCompletion, "\(what): no tour after it (the other Mac had it)")
            setup.startsWalkthroughOnCompletion = false
            // Turned off by the user, a later check-in doesn't turn it back on.
            sync.setAutoSync([], showNotification: false)
            app.reconcileAccountOnboarding()
            ctx.expect(!sync.autoSync.contains(.session), "\(what): turned off, it stays off")
            // A later check-in doesn't move it, and finishing it tells the server.
            app.reconcileAccountOnboarding()
            ctx.expectEqual(setup.model.page, .defaultBrowser, "\(what): a second check-in leaves it")
            setup.model.complete()
            try await ctx.waitUntil("\(what): the server knows setup finished", timeout: 5) {
              backend.account.profile?.setupFinished == true
            }
          case .skipped:
            ctx.expect(app.onboarding == nil, "\(what): straight to the browser, as before the flag")
            ctx.expect(setup.store.load().completed, "\(what): the local profile remembers completed setup")
            ctx.expectEqual(completions, 1, "\(what): setup dismisses once")
          }
          // A launch before the check-in (the profile cached) routes the same way.
          if expect != .skipped {
            let cached = OnboardingSystem(commands: commands, importer: nil, userDataDirectory: FileManager.default.temporaryDirectory
              .appendingPathComponent("dew-account-setup-\(UUID().uuidString)"))
            app.onboarding = cached
            app.reconcileAccountOnboarding()
            ctx.expectEqual(cached.model.isShort, expect == .short && backend.account.profile?.setupFinished == true,
                            "\(what): the cached profile routes the same")
          }
        }
        // At launch the routing runs before sync is installed: the short setup is taken, and sync turns on
        // once it's installed (`installCloudSync` comes back to `syncLibraryOnNewMac`), not at a later check-in.
        do {
          backend.account.logOut()
          sync.setAutoSync([], showNotification: false)
          let email = "setup-before-sync-\(UUID().uuidString.prefix(6).lowercased())@example.com"
          try await E2EDew.mock(ctx, "POST", "/__mock/user", body: ["email": email, "name": "Launch Tester", "setupFinished": true])
          try await E2EDew.mock(ctx, "POST", "/__mock/records", body: ["email": email, "preset": "baseline"])
          let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dew-account-setup-\(UUID().uuidString)")
          defer { try? FileManager.default.removeItem(at: directory) }
          let setup = OnboardingSystem(commands: commands, importer: nil, userDataDirectory: directory)
          setup.startsWalkthroughOnCompletion = false
          app.onboarding = setup
          // Sync not installed yet, as at launch: the routing runs (at the check-in) without it.
          backend.sync = nil
          await backend.account.signInWithApple(idToken: E2EDew.mockIDToken(sub: "sub-\(email)", email: email), nonce: E2EDew.mockNonce, name: "Apple Tester")
          try await ctx.waitUntil("checked in, the short setup taken", timeout: 5) { backend.account.setupRoute == .short && setup.model.isShort }
          backend.sync = sync
          ctx.expect(!sync.autoSync.contains(.session), "before sync: nothing turned on (nor marked done)")
          app.syncLibraryOnNewMac(backend.account)
          ctx.expect(sync.autoSync.contains(.session), "sync installed: Workspaces & Pages on, so the library comes")
          app.onboarding = nil
        }
        // Set up on this Mac before the server kept the flag: its check-in tells the server, for the next Mac.
        backend.account.logOut()
        app.onboarding = nil
        let store = OnboardingStateStore(userDataDirectory: app.services.dataDirectory)
        let saved = try? Data(contentsOf: store.url)
        defer { if let saved { try? saved.write(to: store.url) } else { try? FileManager.default.removeItem(at: store.url) } }
        store.markCompleted()
        let email = "setup-before-flag-\(UUID().uuidString.prefix(6).lowercased())@example.com"
        try await E2EDew.mock(ctx, "POST", "/__mock/user", body: ["email": email, "name": "Before Flag", "setupFinished": false])
        await backend.account.signInWithApple(idToken: E2EDew.mockIDToken(sub: "sub-\(email)", email: email), nonce: E2EDew.mockNonce, name: "Apple Tester")
        try await ctx.waitUntil("set up here before the flag: the server is told", timeout: 5) {
          backend.account.profile?.setupFinished == true
        }
      }

      s.test("check-in after sign-in fills the profile; requests carry the Bearer token and say which device", requires: [.fixtures]) { ctx in
        try await E2EDew.resetMock(ctx)
        let backend = try E2EDew.backend(ctx)
        let token = try await E2EDew.signIn(ctx, email: "checkin@example.com", name: "Check In")
        let account = backend.account
        ctx.expect(token.hasPrefix(DewAccount.tokenPrefix), "a Dew session token")
        ctx.expectEqual(account.profile?.email, "checkin@example.com", "profile email")
        ctx.expectEqual(account.profile?.name, "Check In", "profile name")
        ctx.expectEqual(account.profile?.signInMethod, .email, "signed in with email")
        ctx.expect(account.profile?.userID != nil, "user id from GET /v1/me")
        ctx.expect(account.dewAgentUsage != nil, "today's Dew Agent use from the check-in")
        await account.checkIn()
        let checkIns = try await E2EDew.requests(ctx, path: "/v1/me")
        let last = try ctx.unwrap(checkIns.last, "a GET /v1/me request")
        ctx.expectEqual(last["headers"]["authorization"].string, "Bearer \(token)", "Authorization: Bearer <token>")
        backend.account.logOut()
        try await ctx.waitUntil("log out ends the session on the server", timeout: 5) {
          (try? await E2EDew.requests(ctx, path: "/v1/auth/logout"))?.contains { $0["headers"]["authorization"].string == "Bearer \(token)" } == true
        }
      }

      s.test("email link: the link opened in a page asks, then signs in; the page never loads and is closed", requires: [.fixtures, .shellDriver]) { ctx in
        try await E2EDew.resetMock(ctx)
        let backend = try E2EDew.backend(ctx)
        backend.account.logOut()
        let app = try ctx.unwrap(E2EDew.app, "app")
        try await E2EDew.mock(ctx, "POST", "/__mock/user", body: ["email": "link@example.com", "name": "Link User"])
        await backend.account.signIn(email: "link@example.com")
        ctx.expectEqual(backend.account.signInStep, .waitingForCode(email: "link@example.com"), "waiting for the emailed code")
        let url = try await E2EDew.mailedLink(ctx, email: "link@example.com")
        ctx.expect(url.path.hasSuffix("/auth/link") && (url.fragment?.count ?? 0) > 20, "the link carries its token in the fragment", url.path)
        let link = try ctx.unwrap(DewMagicLink.parse(url, apiBase: backend.config.apiBase), "the app recognizes its link")
        let tab = try ctx.unwrap(app.actions.createTab(in: nil, url: url, switchToTab: true), "tab with the link")
        try await ctx.waitUntil("the modal asks before signing in", timeout: 10) {
          backend.account.signInStep == .confirmLink(email: "link@example.com", link: link)
        }
        ctx.expect(!backend.account.isSignedIn, "a page never signs in by itself")
        let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
        ctx.expect(env.modals.modal == .signIn, "the sign-in modal shows the question")
        let info = try await E2EDew.requests(ctx, path: "/v1/auth/email/link-info")
        ctx.expectEqual(info.count, 1, "the server said whose link it is (without using it up)")
        ctx.expect(try await E2EDew.requests(ctx, path: "/v1/auth/email/verify").isEmpty, "not used before the user confirms")
        try await ctx.waitUntil("confirmed", timeout: 5) { await backend.account.confirmPendingLink() }
        try await ctx.waitUntil("signed in from the link", timeout: 10) { backend.account.isSignedIn }
        env.modals.dismiss()
        ctx.expectEqual(backend.account.profile?.email, "link@example.com", "signed in as the link's account")
        let verify = try await E2EDew.requests(ctx, path: "/v1/auth/email/verify")
        ctx.expect(verify.contains { ($0["bodyExcerpt"].string ?? "").contains(link.token) }, "POST /v1/auth/email/verify with the link's token")
        ctx.expect(try await E2EDew.requests(ctx, path: "/auth/link").isEmpty, "the link's page was never requested (navigation canceled)")
        try await ctx.waitUntil("the page that only held the link was closed", timeout: 3) { tab.workspace == nil || tab.liveState.pendingDeletion }
        backend.account.logOut()
      }

      s.test("a page can't switch the account: a link in a hidden iframe is ignored, its own navigation asks and ⏎ doesn't accept",
             requires: [.fixtures, .shellDriver]) { ctx in
        try await E2EDew.resetMock(ctx)
        let backend = try E2EDew.backend(ctx)
        let (_, w) = try await ctx.shell()
        let app = try ctx.unwrap(E2EDew.app, "app")
        let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
        try await E2EDew.signIn(ctx, email: "victim@example.com", name: "Victim")
        try await E2EDew.mock(ctx, "POST", "/__mock/user", body: ["email": "attacker@example.com", "name": "Attacker"])
        await backend.account.signIn(email: "attacker@example.com")   // the attacker mails themself links
        let first = try await E2EDew.mailedLink(ctx, email: "attacker@example.com")
        backend.account.resetSignIn()
        let page = try ctx.fixture("/status/200")
        let tab = try ctx.unwrap(app.actions.createTab(in: nil, url: page, switchToTab: true), "a page")
        defer { app.actions.removeTab(tab, canUndo: false); env.modals.dismiss(); backend.account.resetSignIn(); backend.account.logOut() }
        try await ctx.waitUntil("the page loaded", timeout: 10) { tab.liveState.loadState == .loaded(nil) }
        let browser = try ctx.unwrap(app.runtime.browser(for: tab), "browser")

        _ = try await browser.evaluateJavaScript(
          "(() => { const f = document.createElement('iframe'); f.style.display = 'none'; f.src = '\(first.absoluteString)'; document.body.appendChild(f); return true; })()")
        _ = await ctx.poll(timeout: 1.5) { backend.account.signInStep != .idle }
        ctx.expectEqual(backend.account.signInStep, .idle, "a hidden iframe's link is ignored (no question, no server call)")
        ctx.expect(try await E2EDew.requests(ctx, path: "/v1/auth/email/link-info").isEmpty, "the link wasn't even checked")

        await backend.account.signIn(email: "attacker@example.com")
        let second = try await E2EDew.mailedLink(ctx, email: "attacker@example.com")
        backend.account.resetSignIn()
        _ = try await browser.evaluateJavaScript("(() => { location.href = '\(second.absoluteString)'; return true; })()")
        try await ctx.waitUntil("the page's own navigation asks first", timeout: 10) {
          if case .confirmLink(let email, _) = backend.account.signInStep { return email == "attacker@example.com" } else { return false }
        }
        try await ctx.env.ensureForeground(w)
        await E2EInput.press(.returnKey, in: w)
        await ctx.sleep(1.5)  // past the confirm button's one-second wait before it takes input
        await E2EInput.press(.returnKey, in: w)
        _ = await ctx.poll(timeout: 0.5) { backend.account.profile?.email != "victim@example.com" }
        ctx.expectEqual(backend.account.profile?.email, "victim@example.com", "⏎ doesn't accept: still signed in as the user")
        ctx.capture(w, "signin-confirm-link")
      }

      let ui: Set<E2ERequirement> = [.fixtures, .shellDriver]

      s.test("welcome: signed out, the window is the sign-in card; email sign-up, signed in back to its frame, signed-out return",
             requires: ui) { ctx in
        try await E2EDew.resetMock(ctx)
        let backend = try E2EDew.backend(ctx)
        let (_, w) = try await ctx.shell()
        let app = try ctx.unwrap(E2EDew.app, "app")
        let env = try ctx.unwrap(app.commandSystem?.env, "commands")
        let controller = try ctx.unwrap(app.services.windows.controller(of: app), "window controller")
        let oldGate = app.enforcesAccountGate
        let oldOnboarding = app.onboarding
        let oldScheme = app.preferences.colorScheme
        // A window still moving (an earlier test's card going away) isn't the frame to come back to.
        await Self.waitForWindowToSettle(w, ctx)
        let frame = w.frame
        // The sidebar as it was: the card isn't a small window, so it comes back as it was, not hidden.
        let sidebar = (shown: app.layout.showLeftPanel, floating: app.layout.leftPanelFloatingEnabled, small: app.layout.isSmallWindow)
        backend.account.logOut()
        app.onboarding = nil
        app.enforcesAccountGate = true
        defer {
          app.colorScheme = oldScheme
          app.enforcesAccountGate = oldGate
          app.onboarding = oldOnboarding
          backend.account.resetSignIn()
          backend.account.logOut()
          w.setFrame(frame, display: true)
          app.refreshDisplayedTabs(immediately: true)
        }
        // Signed in at the end, the window grows back (0.5 s): the next test starts once it's done.
        ctx.onCleanup { await Self.waitForWindowToSettle(w, ctx) }
        try await ctx.env.ensureForeground(w)
        _ = try await ctx.visibleControl("signin.welcomeReady", in: w, "sign-in card", timeout: 12)
        try await Self.waitForCard(w, controller, ctx)
        ctx.expectEqual(app.layout.isSmallWindow, sidebar.small, "the card's frame isn't taken for a small window")
        ctx.expect(!w.styleMask.contains(.resizable), "the card isn't resizable")
        let close = w.standardWindowButton(.closeButton), zoom = w.titleBarZoomButton
        ctx.expect(close?.isHidden == false && zoom?.isHidden == false, "the card has the system's stoplights",
                   "close hidden: \(String(describing: close?.isHidden)), zoom hidden: \(String(describing: zoom?.isHidden))")
        ctx.expect(zoom?.isEnabled == false, "the card's zoom light is grayed out")
        ctx.expect(!w.collectionBehavior.contains(.fullScreenPrimary), "the card can't go full screen")
        let card = try await ctx.visibleControl("signin.welcomeWindow", in: w, "card")
        ctx.expectEqual(card.size, Metrics.signInWindowSize, "the card fills the window")
        let google = try await ctx.visibleControl("signin.google", in: w, "Continue with Google")
        let apple = try await ctx.visibleControl("signin.apple", in: w, "Continue with Apple")
        let field = try await ctx.visibleControl("signin.email", in: w, "Email")
        let arrow = try await ctx.visibleControl("signin.continueEmail", in: w, "email arrow")
        ctx.expectEqual(google.width, 310, "the column's buttons are its width")
        ctx.expect(abs(google.minX - 34) < 1 && abs(google.midX - apple.midX) < 1 && google.minY > apple.maxY, "Google above Apple, in the column")
        ctx.expect(apple.minY > field.maxY && abs(field.midY - arrow.midY) < 2 && arrow.minX > field.maxX, "the email and its arrow below")
        ctx.expect(E2EViewFrames.frame("signin.new", in: w) == nil && E2EViewFrames.frame("signin.login", in: w) == nil,
                   "no I'm new / Login step")
        let count = app.library.workspaces.flatMap(\.tabs).count
        env.run(.newPage)
        ctx.expectEqual(app.library.workspaces.flatMap(\.tabs).count, count, "browser commands cannot bypass login")
        await E2EInput.press(.escape, in: w)
        ctx.expect(app.requiresSignIn, "Escape cannot skip sign-in")
        for scheme in [ColorSchemeSetting.light, .dark] {
          app.colorScheme = scheme
          try await UISuites().waitAppearance(ctx, in: w, dark: scheme == .dark)
          ctx.capture(w, "signin-card-\(scheme.rawValue)")
        }
        app.colorScheme = oldScheme

        // Half an address says so in plain words (frames are in window coordinates: y goes up).
        await E2EInput.click(at: NSPoint(x: field.midX, y: field.midY), in: w)
        await E2EInput.type("welcome-port@", in: w)
        await E2EInput.click(at: NSPoint(x: arrow.midX, y: arrow.midY), in: w)
        let error = try await ctx.visibleControl("signin.error", in: w, "invalid email error")
        ctx.expect(error.maxY < arrow.minY, "the error shows under the email")
        ctx.expect(backend.account.signInStep == .failed("Enter a valid email address."), "a plain message", "\(backend.account.signInStep)")
        // Past the typed text, inside the focused field: the caret goes to its end.
        await E2EInput.click(at: NSPoint(x: field.maxX - 24, y: field.midY), in: w)
        await E2EInput.type("example.com", in: w)
        await E2EInput.press(.returnKey, in: w)
        // A new address: the code, then (signed in, a new account) its name.
        try await ctx.waitUntil("the code was mailed", timeout: 5) {
          backend.account.signInStep == .waitingForCode(email: "welcome-port@example.com")
        }
        ctx.expect(app.requiresSignIn, "mailing a code doesn't unlock the browser")
        _ = try await ctx.visibleControl("signin.openMail", in: w, "Open Mail")
        let codeField = try await ctx.visibleControl("signin.code", in: w, "6-digit code")
        ctx.capture(w, "signin-card-check-email")
        let code = try await E2EDew.mailedCode(ctx, email: "welcome-port@example.com")
        await E2EInput.click(at: NSPoint(x: codeField.midX, y: codeField.midY), in: w)
        await E2EInput.type(code, in: w)   // the sixth digit signs in by itself
        let name = try await ctx.visibleControl("signin.name", in: w, "Name", timeout: 5)
        // Typing goes to the name at once, with no click first.
        try await ctx.waitUntil("the name field has the keyboard", timeout: 2) { w.firstResponder is NSTextView }
        ctx.expect(backend.account.isSignedIn && backend.account.isNewAccount, "the code made the account and signed in")
        ctx.expect(app.requiresSignIn, "the name comes before the browser")
        await E2EInput.click(at: NSPoint(x: name.midX, y: name.midY), in: w)
        await E2EInput.type("Welcome Tester", in: w)
        ctx.capture(w, "signin-card-name")
        let nameSubmit = try await ctx.visibleControl("signin.nameSubmit", in: w, "name arrow")
        await E2EInput.click(at: NSPoint(x: nameSubmit.midX, y: nameSubmit.midY), in: w)
        try await ctx.waitUntil("sign-in unlocks browser", timeout: 10) { !app.requiresSignIn }
        ctx.expectEqual(backend.account.profile?.name, "Welcome Tester", "sign-up name preserved")
        try await ctx.waitUntil("signed in, the window goes back to its frame", timeout: 5) {
          !controller.showsSignInCard && w.frame == frame && w.styleMask.contains(.resizable)
        }
        ctx.expect(w.standardWindowButton(.closeButton)?.isHidden == true && w.titleBarZoomButton?.isHidden == true,
                   "the app's own stoplights again")
        ctx.expect(app.layout.showLeftPanel == sidebar.shown && app.layout.leftPanelFloatingEnabled == sidebar.floating,
                   "the sidebar is as it was before the card",
                   "shown \(app.layout.showLeftPanel) floating \(app.layout.leftPanelFloatingEnabled), was \(sidebar)")
        let popout = try ctx.unwrap(app.actions.createTab(in: app.library.currentWorkspace,
          url: try ctx.fixture("/tab"), switchToTab: true), "pop-out test page")
        defer { app.effects.miniWindows.close(tabID: popout.id); app.actions.removeTab(popout, canUndo: false) }
        app.effects.openMiniWindows(for: [popout])
        try await ctx.waitUntil("signed-in pop-out opens", timeout: 3) { app.effects.miniWindows.isOpen(popout) }
        backend.account.logOut()
        try await ctx.waitUntil("logout closes browser pop-outs", timeout: 3) { !app.effects.miniWindows.isOpen(popout) }
        app.effects.openMiniWindows(for: [popout])
        ctx.expect(!app.effects.miniWindows.isOpen(popout), "signed-out browser pop-outs cannot reopen")
        try await Self.waitForCard(w, controller, ctx)
        _ = try await ctx.visibleControl("signin.google", in: w, "Continue with Google after logout")
        ctx.expect(app.requiresSignIn, "logout returns to the sign-in card")
      }

      // Skip for now (the account is only for AI and Sync): the link under the email goes straight into
      // setup, signed out. AI says it needs an account; Sync (after the agents page) starts off and says so too. Leaving
      // Sync with either on brings the sign-in card back, with Not now (AI and Sync off, on past Sync); both off goes on
      // without it; Later (which passes Sync) asks the same first; signing in there goes on past Sync with AI kept on.
      // Light, dark and Classic sidebar on of each page: about 70 s.
      s.test("welcome: Skip for now opens setup signed out; leaving Sync with AI or Sync on asks for an account, Not now turns them off",
             timeout: 150, requires: ui) { ctx in
        try await E2EDew.resetMock(ctx)
        let backend = try E2EDew.backend(ctx)
        let (_, w) = try await ctx.shell()
        await ctx.classicSidebarSwitchShown()
        let app = try ctx.unwrap(E2EDew.app, "app")
        let controller = try ctx.unwrap(app.services.windows.controller(of: app), "window controller")
        let sync = try ctx.unwrap(backend.sync, "sync")
        let oldGate = app.enforcesAccountGate
        let oldOnboarding = app.onboarding
        let oldSkipped = app.services.signInSkipped
        let oldAutoSync = sync.autoSync
        let restore = SetupRestore(app: app)
        // As a new account sees it: Classic sidebar off (automated runs start that way too), so the pictures show the
        // workspace row and the Locked section; each picture is taken again with it on, "-classic".
        let oldClassic = app.preferences.classicSidebar
        app.setBoolPreference(.classicSidebar, false)
        @MainActor func capture(_ name: String, scheme: (ColorSchemeSetting) -> Void) async throws {
          for classic in [false, true] {
            app.setBoolPreference(.classicSidebar, classic)
            for mode in [ColorSchemeSetting.light, .dark] {
              scheme(mode)
              try await UISuites().waitAppearance(ctx, in: w, dark: mode == .dark)
              ctx.capture(w, "\(name)-\(mode.rawValue)\(classic ? "-classic" : "")")
            }
          }
          app.setBoolPreference(.classicSidebar, false)
          scheme(.light)
          try await UISuites().waitAppearance(ctx, in: w, dark: false)
        }
        await Self.waitForWindowToSettle(w, ctx)
        let frame = w.frame
        backend.account.logOut()
        backend.ai.enabled = true
        sync.setAutoSync([], showNotification: false)
        app.services.signInSkipped = false
        app.onboarding = nil
        app.enforcesAccountGate = true
        ctx.onCleanup {
          await restore.restore()
          app.setBoolPreference(.classicSidebar, oldClassic)
          sync.setAutoSync(oldAutoSync, showNotification: false)
          app.services.setupAsksSignIn = false
          app.services.signInSkipped = oldSkipped
          app.enforcesAccountGate = oldGate
          app.onboarding = oldOnboarding
          backend.account.logOut()
          backend.account.resetSignIn()
          w.setFrame(frame, display: true)
          app.refreshDisplayedTabs(immediately: true)
          await Self.waitForWindowToSettle(w, ctx)
        }
        try await ctx.env.ensureForeground(w)
        _ = try await ctx.visibleControl("signin.welcomeReady", in: w, "sign-in card", timeout: 12)
        try await Self.waitForCard(w, controller, ctx)
        let field = try await ctx.visibleControl("signin.email", in: w, "Email")
        let skip = try await ctx.visibleControl("signin.skip", in: w, "Skip for now")
        ctx.expect(skip.maxY < field.minY && field.minY - skip.maxY < 30, "Skip for now sits just under the email",
                   "email \(field), skip \(skip)")
        let footer = try await ctx.visibleControl("signin.privacyPolicy", in: w, "footer")
        ctx.expect(skip.minY > footer.maxY, "Skip for now stays clear of the footer", "skip \(skip), footer \(footer)")
        try await capture("signin-skip") { app.colorScheme = $0 }

        // Skip for now: setup, signed out (a setup waiting behind the card, as at a first launch).
        var setup = try Self.makeSetup(app, dock: RecordingDock(), keychain: E2EScriptedKeychain(answers: []), ctx)
        setup.allowsDockChange = false
        app.onboarding = setup
        await E2EInput.click(at: NSPoint(x: skip.midX, y: skip.midY), in: w)
        _ = try await ctx.visibleControl("setup.page.import.pick", in: w, "setup opens", timeout: 5)
        try await Self.waitForSetupCard(w, app, ctx)
        ctx.expect(!app.requiresSignIn && !backend.account.isSignedIn, "setup without an account")
        // In the open folder's settings, the data the skip covers (the Mac's own where its data isn't divided).
        ctx.expect(app.services.defaults.bool(forKey: AppServices.signInSkippedKey), "the choice is kept for the next launch, in the folder's settings")
        if app.services.defaults !== app.services.machineDefaults {
          ctx.expect(app.services.machineDefaults.object(forKey: AppServices.signInSkippedKey) == nil, "not in the Mac's settings")
        }
        @MainActor func shots(_ name: String) async throws { try await capture(name) { setup.colorScheme = $0 } }
        try await shots("setup-skipped-import")

        // The agents page without an account, in a build that has it (`OnboardingModel.leftOut`).
        if !setup.model.leftOut().contains(.agents) { try await SetupFlowAgents.signedOut?(setup, w, ctx) }

        // Sync: off to start with no account.
        setup.model.go(to: .sync)
        _ = try await ctx.visibleControl("setup.page.sync", in: w, "Sync")
        ctx.expectEqual(setup.model.step, setup.model.path.firstIndex(of: .sync).map { $0 + 1 }, "Sync's dot")
        try await ctx.waitUntil("Sync starts off with no account", timeout: 2) { !setup.syncOn }
        try await shots("setup-sync-off")
        try await Self.click("setup.sync.toggle", "Sync's switch", in: w, ctx)
        try await ctx.waitUntil("Sync on", timeout: 2) { setup.syncOn }
        ctx.expect(sync.autoSync.isEmpty, "only a choice until Continue")
        try await shots("setup-sync-on")

        // Continue: the sign-in card, saying what needs the account, with Not now.
        try await Self.click("setup.primary", "Continue", in: w, ctx)
        let notNow = try await ctx.visibleControl("signin.notNow", in: w, "Not now", timeout: 5)
        ctx.expect(app.requiresSignIn && app.services.setupAsksSignIn, "the card asks for an account")
        ctx.expect(E2EViewFrames.frame("signin.skip", in: w) == nil, "Not now, not Skip for now")
        ctx.expectEqual(setup.model.page, .sync, "setup waits on Sync")
        try await capture("setup-signin-ask") { app.colorScheme = $0 }

        // A failed sign-in keeps Not now, at the error's end.
        let askEmail = try await ctx.visibleControl("signin.email", in: w, "the card's email")
        await E2EInput.click(at: NSPoint(x: askEmail.midX, y: askEmail.midY), in: w)
        await E2EInput.type("not-an-email", in: w)
        await E2EInput.press(.returnKey, in: w)
        _ = try await ctx.visibleControl("signin.error", in: w, "the error", timeout: 5)
        let notNowBesideError = try await ctx.visibleControl("signin.notNow", in: w, "Not now beside the error")
        ctx.expect(notNowBesideError.minY != notNow.minY || notNowBesideError.minX != notNow.minX, "Not now moved to the error's line")
        try await UISuites().windowAtRest(ctx, "the error shown", in: w)
        ctx.capture(w, "setup-signin-ask-error")

        // Not now: AI and Sync off, on past Sync.
        await E2EInput.click(at: NSPoint(x: notNowBesideError.midX, y: notNowBesideError.midY), in: w)
        _ = try await ctx.visibleControl("setup.page.defaultBrowser", in: w, "on past Sync", timeout: 5)
        ctx.expect(!app.requiresSignIn && !app.services.setupAsksSignIn, "the card went")
        ctx.expect(!setup.aiOn && !setup.syncOn && sync.autoSync.isEmpty && !backend.account.isSignedIn, "AI and Sync off, still no account")
        try await shots("setup-after-not-now")

        // Both off: Sync's Continue goes on without asking.
        setup.model.go(to: .sync)
        _ = try await ctx.visibleControl("setup.page.sync", in: w, "Sync again")
        try await Self.click("setup.primary", "Continue", in: w, ctx)
        _ = try await ctx.visibleControl("setup.page.defaultBrowser", in: w, "both off: on without an account", timeout: 5)
        ctx.expect(!app.requiresSignIn, "no sign-in card")

        // Later passes Sync, so with Sync on it asks first too; Not now goes on to the default browser with Sync off.
        setup.model.go(to: .sync)
        _ = try await ctx.visibleControl("setup.page.sync", in: w, "Sync, to turn it on")
        try await Self.click("setup.sync.toggle", "Sync's switch", in: w, ctx)
        try await ctx.waitUntil("Sync on", timeout: 2) { setup.syncOn }
        // Later on Look sets Dew's icon: the run's own comes back after.
        let originalIcon = setup.appIcon
        ctx.onCleanup { AppIconController.shared.select(originalIcon) }
        setup.model.go(to: .look)
        _ = try await ctx.visibleControl("setup.page.look", in: w, "Look")
        try await Self.click("setup.later", "Later", in: w, ctx)
        let laterNotNow = try await ctx.visibleControl("signin.notNow", in: w, "Later asks for the account first", timeout: 5)
        ctx.expectEqual(setup.model.page, .look, "setup waits where Later was pressed")
        await E2EInput.click(at: NSPoint(x: laterNotNow.midX, y: laterNotNow.midY), in: w)
        _ = try await ctx.visibleControl("setup.page.defaultBrowser", in: w, "Not now: on to the default browser", timeout: 5)
        ctx.expect(!app.services.setupAsksSignIn && !setup.syncOn && sync.autoSync.isEmpty, "Sync off, nothing turned on")

        // A build without AI (the public repository's) has no AI switch to ask an account for.
        if DewExtras.hasPrivateFeatures {
          // AI on, Sync left as it starts (off, no account), then signing in on the card: on past Sync, AI kept on, Sync
          // still off (signing in changes the switch's default, never what was shown). A setup of its own, so no choice
          // from above carries over.
          backend.account.resetSignIn()
          setup = try Self.makeSetup(app, dock: RecordingDock(), keychain: E2EScriptedKeychain(answers: []), ctx)
          setup.allowsDockChange = false
          app.onboarding = setup
          setup.setAI(true)
          setup.model.go(to: .sync)
          _ = try await ctx.visibleControl("setup.page.sync", in: w, "Sync, AI on")
          try await Self.click("setup.primary", "Continue", in: w, ctx)
          let email = try await ctx.visibleControl("signin.email", in: w, "the card's email", timeout: 5)
          try await capture("setup-signin-ask-ai-only") { app.colorScheme = $0 }
          await E2EInput.click(at: NSPoint(x: email.midX, y: email.midY), in: w)
          await E2EInput.press("a", modifiers: .command, in: w)  // what the failed try left, replaced
          await E2EInput.type("setup-ask@example.com", in: w)
          await E2EInput.press(.returnKey, in: w)
          try await ctx.waitUntil("the code was mailed", timeout: 5) {
            backend.account.signInStep == .waitingForCode(email: "setup-ask@example.com")
          }
          let codeField = try await ctx.visibleControl("signin.code", in: w, "6-digit code")
          let code = try await E2EDew.mailedCode(ctx, email: "setup-ask@example.com")
          await E2EInput.click(at: NSPoint(x: codeField.midX, y: codeField.midY), in: w)
          await E2EInput.type(code, in: w)
          // A new address: a new account, so its name first, still on the card.
          let name = try await ctx.visibleControl("signin.name", in: w, "Name", timeout: 5)
          ctx.expect(backend.account.isSignedIn && app.requiresSignIn, "signed in, the name before setup goes on")
          _ = await ctx.poll(timeout: 0.5) { setup.model.page != .sync }
          ctx.expectEqual(setup.model.page, .sync, "setup waits on Sync until the name is given")
          ctx.expect(sync.autoSync.isEmpty, "nothing applied before the name")
          await E2EInput.click(at: NSPoint(x: name.midX, y: name.midY), in: w)
          await E2EInput.type("Setup Ask", in: w)
          let submit = try await ctx.visibleControl("signin.nameSubmit", in: w, "name arrow")
          await E2EInput.click(at: NSPoint(x: submit.midX, y: submit.midY), in: w)
          _ = try await ctx.visibleControl("setup.page.defaultBrowser", in: w, "signed in: on past Sync", timeout: 10)
          ctx.expect(!app.requiresSignIn && !app.services.setupAsksSignIn && setup.aiOn, "signed in, AI kept on")
          ctx.expect(!sync.autoSync.contains(.session), "Sync was off: still off after signing in")
          try await shots("setup-after-sign-in")
          setup.model.complete()
          try await ctx.waitUntil("set up", timeout: 5) { app.onboarding == nil }
        }
      }

      // What a sign-out during the card's 0.5 s move back can leave: a frame on the way (under 1000 pt) turned small-window
      // mode on, the card came back, the move ran on to the full frame, and the card went again from there, so its move
      // back changes no frame and no resize turns the mode off: the sidebar stayed hidden in a full-size window.
      s.test("welcome: the card going away from the full frame leaves no small-window mode from a frame on the way",
             requires: ui) { ctx in
        try await E2EDew.resetMock(ctx)
        let backend = try E2EDew.backend(ctx)
        let (_, w) = try await ctx.shell()
        let app = try ctx.unwrap(E2EDew.app, "app")
        let controller = try ctx.unwrap(app.services.windows.controller(of: app), "window controller")
        let oldGate = app.enforcesAccountGate
        let oldOnboarding = app.onboarding
        await Self.waitForWindowToSettle(w, ctx)
        let frame = w.frame
        // Small-window mode gives back only a docked sidebar.
        guard frame.width >= LayoutState.smallWindowWidthThreshold, !app.layout.isSmallWindow,
              app.layout.showLeftPanel, !app.layout.leftPanelFloatingEnabled else {
          try ctx.skip("the window is a small one already, or the sidebar isn't shown docked")
        }
        backend.account.logOut()
        app.onboarding = nil
        app.enforcesAccountGate = true
        defer {
          app.enforcesAccountGate = oldGate
          app.onboarding = oldOnboarding
          backend.account.logOut()
          w.setFrame(frame, display: true)
          app.layout.updateWindowWidth(frame.width)
        }
        ctx.onCleanup { await Self.waitForWindowToSettle(w, ctx) }
        try await Self.waitForCard(w, controller, ctx)
        // The frame on the way, then the move's end, both while the card shows.
        app.layout.updateWindowWidth(Metrics.signInWindowSize.width + 20)
        ctx.expect(app.layout.isSmallWindow, "a frame under 1000 pt turned small-window mode on")
        w.setFrame(frame, display: true)
        app.enforcesAccountGate = false
        try await ctx.waitUntil("the card goes", timeout: 5) { !controller.showsSignInCard }
        await Self.waitForWindowToSettle(w, ctx)
        ctx.expectEqual(w.frame, frame, "the window is at its full frame")
        ctx.expect(!app.layout.isSmallWindow, "not a small window at the full frame")
        ctx.expect(app.layout.showLeftPanel && !app.layout.leftPanelFloatingEnabled, "the sidebar is docked again, as before the card")
      }

      // A window narrower than the card (and taller): the card gives way with the window shrinking on one side and growing
      // on the other, and the page shown is resized at most once a side, never on each step of the move.
      s.test("welcome: the card giving way to a window narrower than it resizes its page at most once a side",
             requires: ui) { ctx in
        try await E2EDew.resetMock(ctx)
        let backend = try E2EDew.backend(ctx)
        let (_, w) = try await ctx.shell()
        let app = try ctx.unwrap(E2EDew.app, "app")
        let controller = try ctx.unwrap(app.services.windows.controller(of: app), "window controller")
        let ws = try ctx.unwrap(app.currentWorkspace, "the workspace")
        let page = try ctx.unwrap(app.actions.createTab(in: ws, url: try ctx.fixture("/nav/a.html"), switchToTab: true,
                                                        displayInSideView: false), "a page")
        let oldGate = app.enforcesAccountGate
        let oldOnboarding = app.onboarding
        let frame = w.frame
        let perf = ShellPerfCounters.enabled
        defer {
          ShellPerfCounters.enabled = perf
          app.enforcesAccountGate = oldGate
          app.onboarding = oldOnboarding
          backend.account.logOut()
          w.setFrame(frame, display: true)
          app.layout.updateWindowWidth(frame.width)
        }
        ctx.onCleanup {
          app.closeTab(page.id, source: .app, stackUndo: false, userInitiated: false, canUndo: false)
          await Self.waitForWindowToSettle(w, ctx)
        }
        let narrow = NSRect(x: frame.minX, y: frame.minY, width: 800, height: 700)
        w.setFrame(narrow, display: true)
        await Self.waitForWindowToSettle(w, ctx)
        await ctx.sleep(1)  // past the window's settle pass (0.4 s after its last step)
        ShellPerfCounters.enabled = true
        backend.account.logOut()
        app.onboarding = nil
        app.enforcesAccountGate = true
        try await Self.waitForCard(w, controller, ctx)
        await ctx.sleep(0.5)  // past the card's settle pass (0.4 s after its last step)
        let before = ShellPerfCounters.pageResizes
        app.enforcesAccountGate = false
        try await ctx.waitUntil("the card goes", timeout: 5) { !controller.showsSignInCard }
        await Self.waitForWindowToSettle(w, ctx)
        // The settle pass (0.4 s after the last step) fits what the move left a fraction off.
        await ctx.sleep(0.8)
        ctx.expectEqual(w.frame.size, narrow.size, "back at the narrow frame")
        let resizes = ShellPerfCounters.pageResizes - before
        ctx.log("page resizes through the move: \(resizes)")
        ctx.expect(resizes <= 2, "the page resized at most once a side, not on each step", "\(resizes) resizes")
      }

      // The order a sign-out can take: the card's task before the browser is taken out, its fig light still there.
      s.test("welcome: the stoplights change on the title bar while a fig light is in the window", requires: ui) { ctx in
        let (_, w) = try await ctx.shell()
        let window = try ctx.unwrap(w as? MainWindow, "main window")
        try await ctx.waitUntil("a fig light's button is in the window", timeout: 5) {
          w.standardWindowButton(.zoomButton) !== w.titleBarZoomButton
        }
        let zoom = try ctx.unwrap(w.titleBarZoomButton, "the title bar's zoom button")
        let fig = try ctx.unwrap(w.standardWindowButton(.zoomButton), "the fig light's button")
        defer { window.setStandardButtonsHidden(true) }
        window.setStandardButtonsHidden(false)
        ctx.expect(!zoom.isHidden, "shown: the title bar's zoom button shows")
        window.setStandardButtonsHidden(true)
        ctx.expect(zoom.isHidden, "hidden: the title bar's zoom button hides")
        ctx.expect(!fig.isHidden, "the fig light's button stays, so the light keeps opening the window menu")
      }

      // Out of full screen for the card, whose green light is grayed out; signed in, back into full screen, where the title
      // bar has it again.
      s.test("welcome: signed out in full screen, the card's green light is grayed out; signed in, the window goes back in",
             timeout: 60, requires: ui.union([.foreground])) { ctx in
        try await E2EDew.resetMock(ctx)
        let backend = try E2EDew.backend(ctx)
        let (_, w) = try await ctx.shell()
        let app = try ctx.unwrap(E2EDew.app, "app")
        let controller = try ctx.unwrap(app.services.windows.controller(of: app), "window controller")
        let oldGate = app.enforcesAccountGate
        let oldOnboarding = app.onboarding
        await Self.waitForWindowToSettle(w, ctx)
        let frame = w.frame
        ctx.onCleanup {
          app.enforcesAccountGate = oldGate
          app.onboarding = oldOnboarding
          backend.account.resetSignIn()
          backend.account.logOut()
          if w.styleMask.contains(.fullScreen) {
            w.toggleFullScreen(nil)
            _ = await ctx.poll(timeout: 6) { !w.styleMask.contains(.fullScreen) }
            await ctx.sleep(1)  // the Space's own transition ends
          }
          w.setFrame(frame, display: true)
          await Self.waitForWindowToSettle(w, ctx)
        }
        try await ctx.env.ensureForeground(w)
        w.toggleFullScreen(nil)
        try await ctx.waitUntil("in full screen", timeout: 8) { w.styleMask.contains(.fullScreen) && app.isFullScreen }
        await ctx.sleep(1.5)  // the Space's own transition ends

        backend.account.logOut()
        app.onboarding = nil
        app.enforcesAccountGate = true
        try await ctx.waitUntil("out of full screen for the card", timeout: 10) { !w.styleMask.contains(.fullScreen) && controller.showsSignInCard }
        _ = try await ctx.visibleControl("signin.welcomeReady", in: w, "sign-in card", timeout: 12)
        try await Self.waitForCard(w, controller, ctx)
        let close = w.standardWindowButton(.closeButton), zoom = w.titleBarZoomButton
        ctx.expect(close?.isHidden == false && zoom?.isHidden == false, "the card has the system's stoplights",
                   "close hidden: \(String(describing: close?.isHidden)), zoom hidden: \(String(describing: zoom?.isHidden))")
        ctx.expect(zoom?.isEnabled == false, "the card's zoom light is grayed out")
        ctx.capture(w, "signin-card-from-full-screen")

        app.enforcesAccountGate = false
        try await ctx.waitUntil("back in full screen", timeout: 10) { w.styleMask.contains(.fullScreen) && !controller.showsSignInCard }
        await ctx.sleep(1.5)  // the Space's own transition ends
        let green = try ctx.unwrap(w.titleBarZoomButton, "the title bar's zoom button")
        ctx.expect(!green.isHiddenOrHasHiddenAncestor && green.isEnabled, "back in full screen, the title bar has the green button",
                   "hidden \(green.isHidden), enabled \(green.isEnabled)")
        let screen = try ctx.unwrap(w.screen, "the window's screen")
        await E2EInput.hover(to: w.convertPoint(fromScreen: NSPoint(x: screen.frame.midX, y: screen.frame.maxY - 1)), in: w)
        await ctx.sleep(1.5)  // macOS's own delay before the title bar slides down
        ctx.captureScreen(screen, "full-screen-title-bar-after-sign-in")
      }

      // The welcome card hides the shell's views while it shows, and nothing of the shell shows beside it; once it goes
      // (signed in, or setup finished) every view of the shell is back as it set itself (`shellComesBack`).
      s.test("welcome: signing in brings back the needs-you corner, Customize Buttons' layer and Mission Control's blur",
             requires: ui) { ctx in try await Self.shellComesBack(ctx, afterSetup: false) }
      s.test("welcome: finishing setup brings back every view of the shell as it set itself, and nothing shows beside the setup card",
             requires: ui) { ctx in try await Self.shellComesBack(ctx, afterSetup: true) }
      s.test("welcome: Mission Control coming and going while the card is up leaves the shell out of sight; signed in, it's back and Mission Control's blur draws",
             requires: ui) { ctx in try await Self.shellHoldsUnderCard(ctx) }
      s.test("welcome: with Reduce Motion, the sidebar fading out or in as the sign-in card comes: none of the shell shows under it, and signed in the sidebar and the top bar are as the change leaves them",
             requires: ui) { ctx in try await Self.fadeUnderCard(ctx, setup: false) }
      s.test("welcome: with Reduce Motion, the sidebar fading out or in as the setup card comes: none of the shell shows under it, and set up the sidebar and the top bar are as the change leaves them",
             requires: ui) { ctx in try await Self.fadeUnderCard(ctx, setup: true) }
      s.test("welcome: with Reduce Motion, the sign-in card coming or going while the sidebar's fade holds the old layout hides or shows the shell at once",
             requires: ui) { ctx in try await Self.cardDuringHeldHide(ctx, setup: false) }
      s.test("welcome: with Reduce Motion, the setup card coming or going while the sidebar's fade holds the old layout hides or shows the shell at once",
             requires: ui) { ctx in try await Self.cardDuringHeldHide(ctx, setup: true) }

      s.test("welcome: Apple signs in inside the sign-in card", requires: ui) { ctx in
        try await E2EDew.resetMock(ctx)
        let backend = try E2EDew.backend(ctx)
        let (_, w) = try await ctx.shell()
        let app = try ctx.unwrap(E2EDew.app, "app")
        let oldGate = app.enforcesAccountGate
        let oldOnboarding = app.onboarding
        let frame = w.frame
        backend.account.logOut()
        app.onboarding = nil
        app.enforcesAccountGate = true
        defer {
          app.enforcesAccountGate = oldGate
          app.onboarding = oldOnboarding
          backend.account.logOut()
          w.setFrame(frame, display: true)
          app.refreshDisplayedTabs(immediately: true)
        }
        try await E2EDew.mock(ctx, "POST", "/__mock/apple", body: [
          "email": "welcome-apple@example.com", "sub": "welcome-apple", "name": "Apple Welcome", "autoSubmitMs": 2000,
        ])
        ctx.onCleanup { await Self.waitForWindowToSettle(w, ctx) }
        try await ctx.env.ensureForeground(w)
        _ = try await ctx.visibleControl("signin.welcomeReady", in: w, "sign-in card", timeout: 12)
        try await Self.waitForCard(w, try ctx.unwrap(app.services.windows.controller(of: app), "window controller"), ctx)
        let apple = try await ctx.visibleControl("signin.apple", in: w, "Continue with Apple")
        await E2EInput.click(at: NSPoint(x: apple.midX, y: apple.midY), in: w)
        let page = try await ctx.visibleControl("signin.appleEmbedded", in: w, "Apple's page in the card")
        ctx.expect(page.minX > apple.maxX, "Apple's page takes the preview's place on the right")
        ctx.expect(!NSApp.windows.contains { $0.title == "Sign in with Apple" && $0.isVisible }, "welcome Apple flow has no separate window")
        try await UISuites().windowAtRest(ctx, "Apple's page in the card", in: w)
        ctx.capture(w, "signin-card-apple")
        try await ctx.waitUntil("Apple signs in from the sign-in card", timeout: 10) { backend.account.isSignedIn }
        ctx.expectEqual(backend.account.profile?.email, "welcome-apple@example.com", "Apple account")
        ctx.expect(!app.requiresSignIn, "Apple unlocks browser")
      }

      s.test("sign-in modal: Account tab → email → the emailed code → signed in; a wrong code says so", requires: ui) { ctx in
        try await E2EDew.resetMock(ctx)
        let backend = try E2EDew.backend(ctx)
        backend.account.logOut()
        let (_, w) = try await ctx.shell()
        let app = try ctx.unwrap(E2EDew.app, "app")
        let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
        defer { env.modals.dismiss(); backend.account.logOut() }
        try await E2EDew.mock(ctx, "POST", "/__mock/user", body: ["email": "ui@example.com", "name": "UI Person"])

        env.modals.present(.accountPreferences(.account))
        let signIn = try await ctx.visibleControl("account.signIn", in: w, "Account tab's Sign in button")
        ctx.capture(w, "account-signed-out")
        await E2EInput.click(at: NSPoint(x: signIn.midX, y: signIn.midY), in: w)
        // Over Settings, which stays on Account.
        try await ctx.waitUntil("the sign-in card shows over Settings", timeout: 3) {
          E2EViewFrames.frame("preferences.sheet.signIn", in: w) != nil && env.modals.modal == .accountPreferences(.account)
        }
        let field = try await ctx.visibleControl("signin.email", in: w, "email field")
        await E2EInput.click(at: NSPoint(x: field.midX, y: field.midY), in: w)
        await E2EInput.type("ui@example.com", in: w)
        ctx.capture(w, "signin-welcome")
        let continueButton = try await ctx.visibleControl("signin.continueEmail", in: w, "Continue with email")
        await E2EInput.click(at: NSPoint(x: continueButton.midX, y: continueButton.midY), in: w)
        try await ctx.waitUntil("waiting for the emailed code", timeout: 5) { backend.account.signInStep == .waitingForCode(email: "ui@example.com") }
        let codeField = try await ctx.visibleControl("signin.code", in: w, "code field")
        ctx.capture(w, "signin-waiting-for-code")

        let code = try await E2EDew.mailedCode(ctx, email: "ui@example.com")
        let wrong = code == "000000" ? "111111" : "000000"
        await E2EInput.click(at: NSPoint(x: codeField.midX, y: codeField.midY), in: w)
        await E2EInput.type(wrong, in: w)
        _ = try await ctx.visibleControl("signin.error", in: w, "wrong-code error", timeout: 5)
        ctx.expect(!backend.account.isSignedIn, "a wrong code doesn't sign in")
        ctx.expectEqual(backend.account.codeError, "That code isn't right, or it has expired. Check the email or ask for a new one.", "it says why")
        ctx.expectEqual(backend.account.signInStep, .waitingForCode(email: "ui@example.com"), "a typo keeps the code screen")
        ctx.capture(w, "signin-wrong-code")
        // The same code still works, typed right this time, in the same field (now empty).
        let again = try await ctx.visibleControl("signin.code", in: w, "code field again")
        await E2EInput.click(at: NSPoint(x: again.midX, y: again.midY), in: w)
        await E2EInput.type(code, in: w)
        try await ctx.waitUntil("signed in with the code", timeout: 10) { backend.account.isSignedIn }
        try await ctx.waitUntil("the card closed; Settings stays on Account", timeout: 3) {
          E2EViewFrames.frame("preferences.sheet.signIn", in: w) == nil && env.modals.modal == .accountPreferences(.account)
        }
        ctx.expect(app.toasts.visibleToasts.contains { $0.title == "Signed in to Dew" }, "a toast says so")
        ctx.expect(!backend.account.isNewAccount, "an existing account is a returning one")

        env.modals.present(.accountPreferences(.account))
        _ = try await ctx.visibleControl("account.name", in: w, "the account's name")
        ctx.expect(E2EViewFrames.frame("account.plan", in: w) == nil && E2EViewFrames.frame("account.membership", in: w) == nil,
                   "no membership: Dew has no plans")
        try await UISuites().windowAtRest(ctx, "Account shown", in: w)
        ctx.capture(w, "account-signed-in")
      }

      s.test("sign-in modal: a new email address signs in with its code, then is asked for a name", requires: ui) { ctx in
        try await E2EDew.resetMock(ctx)
        let backend = try E2EDew.backend(ctx)
        backend.account.logOut()
        let (_, w) = try await ctx.shell()
        let app = try ctx.unwrap(E2EDew.app, "app")
        let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
        defer { env.modals.dismiss(); backend.account.resetSignIn(); backend.account.logOut() }
        env.modals.present(.signIn)
        let field = try await ctx.visibleControl("signin.email", in: w, "email field")
        await E2EInput.click(at: NSPoint(x: field.midX, y: field.midY), in: w)
        await E2EInput.type("brand-new@example.com\n", in: w)
        try await ctx.waitUntil("the code was mailed", timeout: 5) { backend.account.signInStep == .waitingForCode(email: "brand-new@example.com") }
        let codeField = try await ctx.visibleControl("signin.code", in: w, "code field")
        await E2EInput.click(at: NSPoint(x: codeField.midX, y: codeField.midY), in: w)
        await E2EInput.type(try await E2EDew.mailedCode(ctx, email: "brand-new@example.com"), in: w)
        try await ctx.waitUntil("signed in, then asked for a name", timeout: 5) { backend.account.signInStep == .askForName }
        ctx.expect(backend.account.isSignedIn && backend.account.isNewAccount, "the server made the account")
        let name = try await ctx.visibleControl("signin.name", in: w, "name field")
        ctx.capture(w, "signin-ask-for-name")
        await E2EInput.click(at: NSPoint(x: name.midX, y: name.midY), in: w)
        await E2EInput.type("Brand New\n", in: w)
        try await ctx.waitUntil("the name is saved and the modal closes", timeout: 5) {
          backend.account.profile?.name == "Brand New" && env.modals.modal == nil
        }
        let patches = try await E2EDew.requests(ctx, path: "/v1/me")
        ctx.expect(patches.contains { $0["method"].string == "PATCH" && ($0["bodyExcerpt"].string ?? "").contains("\"name\":\"Brand New\"") },
                   "PATCH /v1/me with the name")
      }

      s.test("Continue with Apple: Apple's page posts to the redirect, the app keeps the post and signs in", requires: ui) { ctx in
        try await E2EDew.resetMock(ctx)
        let backend = try E2EDew.backend(ctx)
        backend.account.logOut()
        let (_, w) = try await ctx.shell()
        let app = try ctx.unwrap(E2EDew.app, "app")
        let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
        defer { env.modals.dismiss(); backend.account.logOut() }
        try await E2EDew.mock(ctx, "POST", "/__mock/user", body: ["email": "apple@example.com", "name": "Apple Person"])
        try await E2EDew.mock(ctx, "POST", "/__mock/apple", body: ["email": "apple@example.com", "sub": "001.apple.e2e", "name": "", "autoSubmitMs": 1500])
        env.modals.present(.signIn)
        let apple = try await ctx.visibleControl("signin.apple", in: w, "Continue with Apple")
        await E2EInput.click(at: NSPoint(x: apple.midX, y: apple.midY), in: w)
        try await ctx.waitUntil("the Apple window opened", timeout: 5) { NSApp.windows.contains { $0.title == "Sign in with Apple" && $0.isVisible } }
        if let appleWindow = NSApp.windows.first(where: { $0.title == "Sign in with Apple" }) {
          try await UISuites().windowAtRest(ctx, "the Apple window shown", in: appleWindow)
          ctx.capture(appleWindow, "signin-apple-window")
        }
        try await ctx.waitUntil("signed in through Apple", timeout: 10) { backend.account.isSignedIn }
        ctx.expectEqual(backend.account.profile?.signInMethod, .apple, "last signed in with Apple")
        try await ctx.waitUntil("the Apple window closed", timeout: 3) { !NSApp.windows.contains { $0.title == "Sign in with Apple" && $0.isVisible } }
        let state = try await E2EDew.mock(ctx, "GET", "/__mock/state")
        ctx.expect(state["counters"]["appleSignInLeaked"].isNull, "the form post never reached the server")
        let login = try await E2EDew.requests(ctx, path: "/v1/auth/apple")
        let body = JSONValue.parse(Data((login.last?["bodyExcerpt"].string ?? "{}").utf8))
        ctx.expect(body["idToken"].string?.split(separator: ".").count == 3, "POST /v1/auth/apple with Apple's ID token")
        ctx.expect(!(body["nonce"].string ?? "").isEmpty, "and the nonce whose hash Apple put in it (the mock checks it)")
        ctx.expectEqual(backend.account.profile?.email, "apple@example.com", "the existing account, linked by its email")
      }

      // Signed out (Skip for now), Sync turned on in Settings opens the sign-in with one line saying it needs the
      // account. (Ask Dew and AI turned on say AI needs it: Dew Agent's tests, the "signedOutAsks" place.)
      s.test("signed out: Sync turned on in Settings opens the sign-in saying what needs the account", requires: ui) { ctx in
        try await E2EDew.resetMock(ctx)
        let backend = try E2EDew.backend(ctx)
        let (_, w) = try await ctx.shell()
        let app = try ctx.unwrap(E2EDew.app, "app")
        let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
        let sync = try ctx.unwrap(backend.sync, "sync")
        let oldGate = app.enforcesAccountGate, oldSkipped = app.services.signInSkipped, oldAutoSync = sync.autoSync
        let oldClassic = app.preferences.classicSidebar
        backend.account.logOut()
        app.setBoolPreference(.classicSidebar, false)
        app.services.signInSkipped = true
        app.enforcesAccountGate = true
        sync.setAutoSync([], showNotification: false)
        defer {
          env.modals.dismiss()
          app.enforcesAccountGate = oldGate
          app.services.signInSkipped = oldSkipped
          sync.setAutoSync(oldAutoSync, showNotification: false)
          backend.signInAsk = nil
          app.setBoolPreference(.classicSidebar, oldClassic)
        }
        ctx.expect(!app.requiresSignIn, "skipped: the browser, no card")
        /// The card's line, as shown: which ask it says (`signin.askLine.ai` / `.sync`).
        @MainActor func askLine(_ what: String) async throws -> String {
          try await ctx.waitUntil("the sign-in's line (\(what))", timeout: 5) {
            E2EViewFrames.frame("signin.askLine.ai", in: w) != nil || E2EViewFrames.frame("signin.askLine.sync", in: w) != nil
          }
          return E2EViewFrames.frame("signin.askLine.ai", in: w) != nil ? SignInAsk.ai.line : SignInAsk.sync.line
        }

        // Settings › Account: a Sync tile, the sign-in saying Sync needs it; the choice stays.
        env.modals.present(.accountPreferences(.account))
        let tile = try await ctx.visibleControl("preferences.sync.tile.Workspaces & Pages", in: w, "Workspaces & Pages", scrollingIn: "preferences.account.list")
        await E2EInput.click(at: NSPoint(x: tile.midX, y: tile.midY), in: w)
        let line3 = try await askLine("Settings › Sync")
        ctx.expectEqual(line3, "Sync needs a Dew account.", "Sync on in Settings says Sync needs it")
        ctx.expect(sync.autoSync.contains(.session) && E2EViewFrames.frame("preferences.sheet.signIn", in: w) != nil, "the choice kept; the card over Settings")
        try await UISuites().windowAtRest(ctx, "the card over Settings", in: w)
        ctx.capture(w, "signin-ask-settings-sync")
      }

      s.addTests(at: "signedOutAsks")

      // Sign in opens over Settings, which stays on Account; Esc and a click outside close only the card.
      s.test("Account tab: Sign in opens over Settings; Esc and a click outside close only the card; a link opened meanwhile asks in it", requires: ui) { ctx in
        try await E2EDew.resetMock(ctx)
        let backend = try E2EDew.backend(ctx)
        let (_, w) = try await ctx.shell()
        let app = try ctx.unwrap(E2EDew.app, "app")
        let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
        defer { env.modals.dismiss() }
        if backend.account.isSignedIn { backend.account.logOut() }
        env.modals.present(.accountPreferences(.account))
        let onAccount = { env.modals.modal == .accountPreferences(.account) }
        let card = { E2EViewFrames.frame("preferences.sheet.signIn", in: w) != nil }
        for (how, close) in [("Esc", { env.modals.clickOut(keyboardShortcut: true) }), ("a click outside", { env.modals.clickOut(keyboardShortcut: false) })] {
          let button = try await ctx.visibleControl("account.signIn", in: w, "Sign in")
          await E2EInput.click(at: NSPoint(x: button.midX, y: button.midY), in: w)
          try await ctx.waitUntil("the sign-in card is over Settings", timeout: 3) { card() && onAccount() }
          ctx.capture(w, "account-sign-in-over-settings")
          close()
          try await ctx.waitUntil("\(how) closed the card, not Settings", timeout: 2) { !card() && onAccount() }
        }

        // The emailed link opened while the card is over Settings: the card asks "Sign in as…?", Settings stays;
        // confirmed, the card closes and Account shows the account.
        let email = "sheet-link@example.com"
        try await E2EDew.mock(ctx, "POST", "/__mock/user", body: ["email": email, "name": "Sheet Link"])
        let button = try await ctx.visibleControl("account.signIn", in: w, "Sign in")
        await E2EInput.click(at: NSPoint(x: button.midX, y: button.midY), in: w)
        try await ctx.waitUntil("the sign-in card is over Settings again", timeout: 3) { card() && onAccount() }
        await backend.account.signIn(email: email)
        let url = try await E2EDew.mailedLink(ctx, email: email)
        _ = (NSApp.delegate as? AppDelegate)?.handleDewURL(url)
        try await ctx.waitUntil("the card asks to confirm, over Settings", timeout: 10) {
          E2EViewFrames.frame("signin.confirmLink", in: w) != nil && card() && onAccount()
        }
        ctx.capture(w, "account-sign-in-link-over-settings")
        let confirm = try await ctx.visibleControl("signin.confirmLink", in: w, "Sign in as…")
        await ctx.sleep(1.2)  // the confirm button waits a second before it takes a click
        await E2EInput.click(at: NSPoint(x: confirm.midX, y: confirm.midY), in: w)
        try await ctx.waitUntil("signed in; the card closed and Settings stays on Account", timeout: 10) {
          backend.account.isSignedIn && !card() && onAccount()
        }
        backend.account.logOut()
      }

      s.test("Account tab: Log out asks first and keeps every workspace and page", requires: ui.union([.foreground])) { ctx in
        try await E2EDew.resetMock(ctx)
        let backend = try E2EDew.backend(ctx)
        let (_, w) = try await ctx.shell()
        let app = try ctx.unwrap(E2EDew.app, "app")
        let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
        defer { env.modals.dismiss() }
        try await E2EDew.signIn(ctx, email: "logout@example.com", name: "Log Out")
        let workspaces = app.library.workspaces.count, pages = app.library.allTabs.count
        env.modals.present(.accountPreferences(.account))
        let logOut = try await ctx.visibleControl("account.logOut", in: w, "Log out")
        await E2EInput.click(at: NSPoint(x: logOut.midX, y: logOut.midY), in: w)
        // The question shows over Settings, which stays on Account (sub-views are sheets).
        try await ctx.waitUntil("the confirmation shows over Settings", timeout: 3) {
          E2EViewFrames.frame("modal.button.Log out", in: w) != nil && env.modals.modal == .accountPreferences(.account)
        }
        ctx.expect(backend.account.isSignedIn, "still signed in until confirmed")
        ctx.capture(w, "account-log-out-confirmation")
        await E2EInput.press(.returnKey, in: w)
        try await ctx.waitUntil("signed out", timeout: 3) { !backend.account.isSignedIn }
        ctx.expect(env.modals.modal == .accountPreferences(.account), "Settings stays, on Account")
        ctx.expectEqual(app.library.workspaces.count, workspaces, "workspaces kept")
        ctx.expectEqual(app.library.allTabs.count, pages, "pages kept")
        ctx.expect(env.row(.signIn) != nil, "\"Sign in to Dew\" is offered in the command bar again")
        ctx.expect(!(try await E2EDew.requests(ctx, path: "/v1/auth/logout")).isEmpty, "the session ended on the server too")
      }

      s.test("Account tab: Delete account asks first, ⏎ doesn't delete, then deletes on the server and keeps every workspace and page",
             requires: ui.union([.foreground])) { ctx in
        try await E2EDew.resetMock(ctx)
        let backend = try E2EDew.backend(ctx)
        let (_, w) = try await ctx.shell()
        let app = try ctx.unwrap(E2EDew.app, "app")
        let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
        defer { env.modals.dismiss() }
        try await E2EDew.signIn(ctx, email: "delete@example.com", name: "Delete Me")
        let workspaces = app.library.workspaces.count, pages = app.library.allTabs.count
        env.modals.present(.accountPreferences(.account))
        // Beside the member card the groups are narrower: it can be below the fold.
        let delete = try await ctx.visibleControl("account.delete", in: w, "Delete account", scrollingIn: "preferences.account.list")
        await E2EInput.click(at: NSPoint(x: delete.midX, y: delete.midY), in: w)
        try await ctx.waitUntil("the confirmation shows over Settings", timeout: 3) {
          E2EViewFrames.frame("modal.button.Delete account", in: w) != nil && env.modals.modal == .accountPreferences(.account)
        }
        ctx.capture(w, "account-delete-confirmation")
        // ⏎ is not the delete key: only a click deletes.
        await E2EInput.press(.returnKey, in: w)
        _ = await ctx.poll(timeout: 0.4) { !backend.account.isSignedIn }
        ctx.expect(backend.account.isSignedIn, "⏎ doesn't delete the account")
        let confirm = try ctx.unwrap(E2EViewFrames.frame("modal.button.Delete account", in: w), "the Delete account button")
        await E2EInput.click(at: NSPoint(x: confirm.midX, y: confirm.midY), in: w)
        try await ctx.waitUntil("signed out", timeout: 5) { !backend.account.isSignedIn }
        ctx.expect(env.modals.modal == .accountPreferences(.account), "Settings stays, on Account")
        let deletes = try await E2EDew.requests(ctx, path: "/v1/me").filter { $0["method"].string == "DELETE" }
        ctx.expectEqual(deletes.count, 1, "DELETE /v1/me sent once")
        ctx.expect(try await E2EDew.requests(ctx, path: "/v1/auth/logout").isEmpty, "no log-out call: the server ended the session")
        ctx.expectEqual(app.library.workspaces.count, workspaces, "workspaces kept")
        ctx.expectEqual(app.library.allTabs.count, pages, "pages kept")
        ctx.expect(env.row(.signIn) != nil, "\"Sign in to Dew\" is offered in the command bar again")
      }

      s.test("Account tab: the profile row's right-click menu changes the name over Settings; Cancel and Esc keep it, Save renames on the server",
             requires: ui) { ctx in
        try await E2EDew.resetMock(ctx)
        let backend = try E2EDew.backend(ctx)
        let (_, w) = try await ctx.shell()
        let app = try ctx.unwrap(E2EDew.app, "app")
        let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
        defer { env.modals.dismiss() }
        try await E2EDew.signIn(ctx, email: "rename@example.com", name: "Old Name")
        env.modals.present(.accountPreferences(.account))
        let onAccount = { env.modals.modal == .accountPreferences(.account) }
        let dialog = { Self.tagged("account.nameField", in: w) as? ModalField }
        let patches = { try await E2EDew.requests(ctx, path: "/v1/me").filter { $0["method"].string == "PATCH" }.count }
        let name = try await ctx.visibleControl("account.name", in: w, "the account's name")
        // A real right-click on the name (the screen with its menu open when screen captures are on), then on Log out.
        let point = NSPoint(x: name.midX, y: name.midY)
        let titles = await Self.rightClickMenu(ctx, at: point, in: w, capture: "account-profile-menu")
        ctx.expectEqual(titles ?? [], ["Change Name"], "the row's menu is Change Name")
        let logOut = try ctx.unwrap(E2EViewFrames.frame("account.logOut", in: w), "Log out")
        let logOutMenu = Self.contextMenu(at: NSPoint(x: logOut.midX, y: logOut.midY), in: w)
        ctx.expect(logOutMenu?.items.contains { $0.title == "Change Name" } != true, "Log out has no Change Name")

        @MainActor func openDialog() async throws -> ModalField {
          let menu = try ctx.unwrap(Self.contextMenu(at: point, in: w), "the row's menu")
          try ctx.require(menu.items.map(\.title) == ["Change Name"], "the row's own menu", menu.items.map(\.title).joined(separator: " | "))
          menu.performActionForItem(at: 0)
          try await ctx.waitUntil("\"How should we call you?\" shows over Settings, which stays on Account", timeout: 3) {
            dialog() != nil && E2EViewFrames.frame("modal.button.Save", in: w) != nil && onAccount()
          }
          return try ctx.unwrap(dialog(), "the name field")
        }
        var field = try await openDialog()
        ctx.expectEqual(field.value, "Old Name", "the field holds the account's name")
        try await Self.captureLightAndDark(ctx, w, "account-change-name-dialog")
        // Cancel, then Esc: the name stays, and nothing goes to the server.
        let cancel = try ctx.unwrap(E2EViewFrames.frame("modal.button.Cancel", in: w), "Cancel")
        field.value = "Not Saved"
        await E2EInput.click(at: NSPoint(x: cancel.midX, y: cancel.midY), in: w)
        try await ctx.waitUntil("Cancel closed the dialog, not Settings", timeout: 2) { dialog() == nil && onAccount() }
        field = try await openDialog()
        ctx.expectEqual(field.value, "Old Name", "Cancel kept the old name")
        env.modals.clickOut(keyboardShortcut: true)
        try await ctx.waitUntil("Esc closed the dialog, not Settings", timeout: 2) { dialog() == nil && onAccount() }
        ctx.expectEqual(try await patches(), 0, "nothing sent to the server")
        // Save with the same name closes without a request; an empty one stays open.
        field = try await openDialog()
        let save = { try ctx.unwrap(E2EViewFrames.frame("modal.button.Save", in: w), "Save") }
        field.value = "   "
        var button = try save()
        await E2EInput.click(at: NSPoint(x: button.midX, y: button.midY), in: w)
        _ = await ctx.poll(timeout: 0.4) { dialog() == nil }
        ctx.expect(dialog() != nil, "an empty name isn't saved: the dialog stays")
        field.value = "Old Name"
        button = try save()
        await E2EInput.click(at: NSPoint(x: button.midX, y: button.midY), in: w)
        try await ctx.waitUntil("the same name closes the dialog", timeout: 2) { dialog() == nil && onAccount() }
        ctx.expectEqual(try await patches(), 0, "the same name isn't sent")
        // A new name: saved on the server, and the row shows it. The server is slow: while the save is on its way,
        // Esc, a click outside and Cancel all wait (it can't be called back), then the save closes the dialog.
        try await E2EDew.mock(ctx, "POST", "/__mock/hold-me", body: ["ms": 4000])
        field = try await openDialog()
        field.value = "  New Name "
        button = try save()
        let cancelButton = try ctx.unwrap(E2EViewFrames.frame("modal.button.Cancel", in: w), "Cancel")
        await E2EInput.click(at: NSPoint(x: button.midX, y: button.midY), in: w)
        await ctx.sleep(0.2)  // the save under way
        env.modals.clickOut(keyboardShortcut: true)
        env.modals.clickOut(keyboardShortcut: false)
        await E2EInput.click(at: NSPoint(x: cancelButton.midX, y: cancelButton.midY), in: w)
        _ = await ctx.poll(timeout: 0.3) { dialog() == nil }
        ctx.expect(dialog() != nil, "Esc, a click outside and Cancel wait while the name is being saved")
        let buttonsOn = ["Save", "Cancel"].map { (Self.tagged("modal.button.\($0)", in: w) as? PromptCard.ActionButton)?.isEnabled }
        ctx.expectEqual(buttonsOn, [false, false], "Save and Cancel are dimmed while the name is being saved")
        try await Self.captureLightAndDark(ctx, w, "account-change-name-saving")
        try await ctx.waitUntil("saved: the dialog closed, Settings stays on Account", timeout: 8) { dialog() == nil && onAccount() }
        try await E2EDew.mock(ctx, "POST", "/__mock/hold-me", body: ["ms": 0])
        ctx.expectEqual(backend.account.profile?.name, "New Name", "the account's name, trimmed")
        ctx.expectEqual(try await patches(), 1, "PATCH /v1/me sent once")
        try await ctx.waitUntil("the row shows the new name", timeout: 3) {
          (Self.tagged("account.name", in: w) as? NSTextField)?.stringValue == "New Name"
        }
        await backend.account.checkIn()
        ctx.expectEqual(backend.account.profile?.name, "New Name", "the server keeps it")
        try await Self.captureLightAndDark(ctx, w, "account-renamed")
        // The new account's own "How should we call you?" (outside Settings), for review: its text whole.
        env.modals.present(.askForName)
        try await ctx.waitUntil("\"How should we call you?\" shows", timeout: 3) { dialog() != nil }
        try await UISuites().windowAtRest(ctx, "\"How should we call you?\" shown", in: w)
        ctx.capture(w, "account-ask-for-name")
      }

      s.test("Account tab: hovering the email shows its clipboard and nothing else in the profile row moves", requires: ui) { ctx in
        try await E2EDew.resetMock(ctx)
        let (_, w) = try await ctx.shell()
        let app = try ctx.unwrap(E2EDew.app, "app")
        let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
        defer { env.modals.dismiss() }
        try await E2EDew.signIn(ctx, email: "hover@example.com", name: "Hover Name")
        env.modals.present(.accountPreferences(.account))
        _ = try await ctx.visibleControl("account.name", in: w, "the account's name")
        let email = try ctx.unwrap(Self.tagged("account.email", in: w), "the email")
        let event = try ctx.unwrap(NSEvent.mouseEvent(with: .mouseMoved, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: w.windowNumber,
                                                      context: nil, eventNumber: 0, clickCount: 0, pressure: 0), "a mouse event")
        @MainActor func frames() -> (name: NSRect?, email: NSRect) {
          w.contentView?.layoutSubtreeIfNeeded()
          return (E2EViewFrames.frame("account.name", in: w), email.convert(email.bounds, to: nil))
        }
        // The clipboard: a drawn layer of the field's own (not its words' view) at its trailing edge. A long email beside
        // the member card keeps to its room, so it shortens for the clipboard rather than growing.
        @MainActor func clipboardShows() -> Bool {
          let views = Set(email.subviews.compactMap { $0.layer.map(ObjectIdentifier.init) })
          return email.layer?.sublayers?.contains { layer in
            !views.contains(ObjectIdentifier(layer)) && !layer.isHidden && layer.contents != nil && layer.frame.maxX >= email.bounds.maxX - 0.5
          } == true
        }
        ctx.expect(!clipboardShows(), "no clipboard at rest")
        let rest = frames()
        ctx.capture(w, "account-email-rest")
        email.mouseEntered(with: event)
        _ = await ctx.poll(timeout: 0.4) { clipboardShows() }
        try await UISuites().windowAtRest(ctx, "the email hovered", in: w)
        let hovered = frames()
        ctx.capture(w, "account-email-hovered")
        ctx.log("name at rest \(String(describing: rest.name)), hovered \(String(describing: hovered.name)); email at rest \(rest.email), hovered \(hovered.email)")
        ctx.expect(clipboardShows(), "the clipboard shows after the email")
        ctx.expectEqual(hovered.name, rest.name, "the name stays where it was")
        ctx.expectEqual(hovered.email.minY, rest.email.minY, "the email's line stays")
        ctx.expectEqual(hovered.email.height, rest.email.height, "the email's field keeps its height")
        email.mouseExited(with: event)
      }

      s.test("Account information", requires: ui) { ctx in
        try await E2EDew.resetMock(ctx)
        let backend = try E2EDew.backend(ctx)
        let (_, w) = try await ctx.shell()
        let app = try ctx.unwrap(E2EDew.app, "app")
        let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
        defer { env.modals.dismiss(); backend.account.logOut() }
        try await E2EDew.signIn(ctx, email: "member@example.com", name: "")
        // Skip names the account after its mascot, on the server too.
        let mascot = backend.account.mascotName
        try await ctx.waitUntil("Skip names the account after its mascot", timeout: 5) { backend.account.profile?.name == mascot }
        await backend.account.checkIn()
        ctx.expectEqual(backend.account.profile?.name, mascot, "the server keeps the mascot's name")
        ctx.expect(env.row(.signIn) == nil, "no sign-in command while signed in")
        env.run(.showAccountInformation)
        try await ctx.waitUntil("Account information shows", timeout: 3) { env.modals.modal == .profileView }
        try await UISuites().windowAtRest(ctx, "Account information shown", in: w)
        ctx.capture(w, "account-information")
        env.modals.dismiss()
      }

      addSetupTests(s)
      addSigmaOSMoveTests(s)
    }]
  }
}

extension DewAccountSuites {
  /// The welcome card (the sign-in card, or the setup card once signed in) hides the root's shell views as one: none shows
  /// under it, nothing of the shell shows beside it, and a view made while it's up (the needs-you corner, made on demand,
  /// a view of the shell's own) is out of sight with them. Once it goes every view of the shell is back as it set itself:
  /// Customize Buttons' layer, Mission Control's blur and those made under the card show; the side card's host with no
  /// split and the idle drop targets stay hidden; and the root settles.
  @MainActor
  static func shellComesBack(_ ctx: E2EContext, afterSetup: Bool) async throws {
    try await E2EDew.resetMock(ctx)
    let backend = try E2EDew.backend(ctx)
    let (_, w) = try await ctx.shell()
    let app = try ctx.unwrap(E2EDew.app, "app")
    let controller = try ctx.unwrap(app.services.windows.controller(of: app), "window controller")
    let content = try ctx.unwrap(w.contentView, "content view")
    let oldGate = app.enforcesAccountGate
    let oldOnboarding = app.onboarding
    await Self.waitForWindowToSettle(w, ctx)
    let frame = w.frame
    defer {
      app.enforcesAccountGate = oldGate
      app.onboarding = oldOnboarding
      w.setFrame(frame, display: true)
    }
    ctx.onCleanup { await Self.waitForWindowToSettle(w, ctx) }
    @MainActor func all<View: NSView>(_ type: View.Type, in view: NSView) -> [View] {
      ((view as? View).map { [$0] } ?? []) + view.subviews.flatMap { all(type, in: $0) }
    }
    @MainActor func first<View: NSView>(_ type: View.Type, in view: NSView) -> View? { all(type, in: view).first }
    // The shell's views: the main card's parent (`RootView.ShellViews`).
    let shell = try ctx.unwrap(first(PageCard.self, in: content)?.superview, "the shell's views")
    // Made before the card here, unless no test made it yet in this window: then while the card is up (below).
    let cornerBefore = NeedsYouLayer.find(in: content)
    let editor = try ctx.unwrap(first(ButtonEditorLayer.self, in: content), "Customize Buttons' layer")
    let blur = try ctx.unwrap(first(MissionControlBlur.self, in: content), "Mission Control's blur")
    for (name, view) in [("Customize Buttons' layer", editor), ("Mission Control's blur", blur)] as [(String, NSView)] {
      ctx.expect(!view.isHiddenOrHasHiddenAncestor, "\(name) shows before the card")
    }
    // Each shell view's own hidden state before the card; the split closed, so the side card's host is hidden.
    let split = app.rightPanel.showing
    let own = shell.subviews.map { (view: $0, hidden: $0.isHidden) }
    // The pointer on the sidebar's divider as the setup card comes: its resize pill goes with the shell, and doesn't come
    // back with it once the pointer has moved on.
    @MainActor func pill() -> NSRect? { E2EViewFrames.frame("sidebar.dividerPill", in: w) }
    var pillShown = false
    if afterSetup, let divider = E2EViewFrames.frame("sidebar.divider", in: w), divider.height > 200 {
      await E2EInput.hover(to: NSPoint(x: divider.midX, y: divider.midY), in: w)
      pillShown = await ctx.poll(timeout: 2) { pill() != nil }
      ctx.expect(pillShown, "the pointer on the divider shows its pill before the card")
    }
    if afterSetup {
      // Signed in, setting up: the setup card in the shell's place (Set Up's welcome page, a first launch's import done).
      let commands = try ctx.unwrap(app.commandSystem, "command system")
      let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dew-welcome-shell-\(UUID())")
      OnboardingStateStore(userDataDirectory: directory)
        .saveProgress(page: .welcome, startedFresh: false, importLanded: true, importEligibleForDewAgent: true)
      ctx.onCleanup { try? FileManager.default.removeItem(at: directory) }
      let setup = OnboardingSystem(commands: commands, importer: nil, userDataDirectory: directory, preloadDefaultBrowser: false)
      setup.attach(to: app)
      app.onboarding = setup
      try await Self.waitForSetupCard(w, app, ctx)
    } else {
      backend.account.logOut()
      app.onboarding = nil
      app.enforcesAccountGate = true
      try await Self.waitForCard(w, controller, ctx)
    }

    // Under the card: the shell out of sight, and beside it only what lies under or over the card.
    ctx.expect(shell !== content && shell.isHidden, "the shell is hidden under the card, as one view")
    ctx.expect(shell.subviews.allSatisfy { $0.isHiddenOrHasHiddenAncestor }, "none of the shell's views shows under the card")
    let beside = content.subviews.filter { view in
      view !== shell && !view.isHidden
        && !(view is SignInCard || view is SetupView || view is RootView.KeyDim || view is ToastHostingView || view is Toasts
             || view is StandInDesktop || view is SetupStandInDesktop || view is ModalLayer || view is MaxGlassWallpaperView)
    }
    ctx.expect(beside.isEmpty, "only the card, the desktops, the command modals, the dim and the toasts show beside the shell",
               beside.map { String(describing: type(of: $0)) }.joined(separator: ", "))
    // Made while the card is up: the needs-you corner (if no test made it yet) and a view of the shell's own.
    if cornerBefore == nil { app.ensureOverlayLayer?(.corner) }
    ctx.log(cornerBefore == nil ? "the needs-you corner is made under the card" : "the needs-you corner was made before the card")
    let corner = try ctx.unwrap(NeedsYouLayer.find(in: content), "the needs-you corner")
    let probe = NSView(frame: NSRect(x: 0, y: 0, width: 8, height: 8))
    shell.addSubview(probe)
    ctx.onCleanup { probe.removeFromSuperview() }
    _ = await ctx.poll(timeout: 0.3) { corner.isHiddenOrHasHiddenAncestor && probe.isHiddenOrHasHiddenAncestor }
    ctx.expect(corner.isHiddenOrHasHiddenAncestor && probe.isHiddenOrHasHiddenAncestor,
               "made under the card, the corner and a view of the shell are out of sight")
    if pillShown { await E2EInput.hover(to: NSPoint(x: content.bounds.midX, y: content.bounds.midY), in: w) }
    ctx.capture(w, afterSetup ? "setup-card-over-shell" : "welcome-card-over-shell")

    if afterSetup {
      app.onboarding = nil
    } else {
      _ = try await E2EDew.signIn(ctx)
    }
    try await ctx.waitUntil(afterSetup ? "set up, the browser back" : "signed in, the browser back", timeout: 10) { !app.showsWelcomeCard }
    await Self.waitForWindowToSettle(w, ctx)
    let views: [(String, NSView)] = [("the needs-you corner", corner), ("Customize Buttons' layer", editor),
                                     ("Mission Control's blur", blur), ("a view added under the card", probe)]
    _ = await ctx.poll(timeout: 2) { views.allSatisfy { !$0.1.isHiddenOrHasHiddenAncestor } }
    for (name, view) in views { ctx.expect(!view.isHiddenOrHasHiddenAncestor, "\(name) shows again after the card") }
    if pillShown { ctx.expect(pill() == nil, "the divider's pill stays gone: the pointer left it under the card") }
    // Every shell view as it set itself before the card.
    let changed = own.filter { $0.view.superview === shell && $0.view.isHidden != $0.hidden }
    ctx.expect(changed.isEmpty, "every shell view is hidden or shown as before the card",
               changed.map { "\(type(of: $0.view)) hidden \($0.view.isHidden), was \($0.hidden)" }.joined(separator: "; "))
    if !split, let host = first(SideCardHostView.self, in: shell) {
      ctx.expect(host.isHiddenOrHasHiddenAncestor, "no split: the side card's host stays hidden")
    }
    let targets = all(SplitDropTarget.self, in: shell)
    ctx.expect(!targets.isEmpty && targets.allSatisfy { $0.isHiddenOrHasHiddenAncestor }, "no drag: the drop targets stay hidden")
    // Settled, the root lays out no more (the shell's views ask it for a layout through their parent).
    let layouts = SidebarCellCounters.rootLayouts
    await ctx.sleep(1)  // the second the layouts are counted over
    ctx.expect(SidebarCellCounters.rootLayouts - layouts <= 2, "settled, the root lays out at most twice in a second",
               "\(SidebarCellCounters.rootLayouts - layouts) root layouts")
    ctx.capture(w, afterSetup ? "setup-card-gone-shell-back" : "welcome-card-gone-shell-back")
  }
}

extension DewAccountSuites {
  /// With Reduce Motion, the sidebar's hide and then its show, each fading (on its own backdrop, the top bar's segments that
  /// go with it too) as the sign-in card or the setup card comes: under the card none of the shell shows, and once the card
  /// goes the sidebar and the top bar's segments are drawn as the same change leaves them with no card (none left faded,
  /// half shown or hidden).
  @MainActor
  static func fadeUnderCard(_ ctx: E2EContext, setup: Bool) async throws {
    try await E2EDew.resetMock(ctx)
    let backend = try E2EDew.backend(ctx)
    let (_, w) = try await ctx.shell()
    let app = try ctx.unwrap(E2EDew.app, "app")
    try ctx.require(app.preferences.enableAnimations, "animations enabled")
    let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
    let commands = try ctx.unwrap(app.commandSystem, "command system")
    let controller = try ctx.unwrap(app.services.windows.controller(of: app), "window controller")
    let content = try ctx.unwrap(w.contentView, "content view")
    let oldGate = app.enforcesAccountGate
    let oldOnboarding = app.onboarding
    let savedLayout = E2ESidebarLayout(app.layout)
    let savedShown = app.layout.showLeftPanel
    await Self.waitForWindowToSettle(w, ctx)
    let frame = w.frame
    ctx.onCleanup {
      Motion.reduceMotionOverride = nil
      app.enforcesAccountGate = oldGate
      app.onboarding = oldOnboarding
      w.setFrame(frame, display: true)
      savedLayout.restore(app.layout)
      app.setLeftPanel(showing: savedShown, floating: savedLayout.floating)
    }
    @MainActor func all<View: NSView>(_ type: View.Type, in view: NSView) -> [View] {
      ((view as? View).map { [$0] } ?? []) + view.subviews.flatMap { all(type, in: $0) }
    }
    let sidebar = try ctx.unwrap(all(Sidebar.self, in: content).first, "the sidebar")
    let topBar = try ctx.unwrap(all(TopBar.self, in: content).first, "the top bar")
    let shell = try ctx.unwrap(all(PageCard.self, in: content).first?.superview, "the shell's views")
    /// The sidebar and each of the top bar's segments as drawn: its opacity to a tenth, 0 while it or a parent is hidden.
    @MainActor func drawn() -> [String] {
      let views: [NSView] = [sidebar] + all(TopBarSegment.self, in: topBar) + all(FlippedSegment.self, in: topBar)
      return views.map { view in
        let opacity = view.isHiddenOrHasHiddenAncestor ? 0 : (view.layer.map { ($0.presentation() ?? $0).opacity } ?? 1)
        return "\(type(of: view)) \(String(format: "%.1f", opacity))"
      }
    }
    @MainActor func settle() async throws {
      try await ctx.waitUntil("the held hide over", timeout: 3) { (w.contentView as? RootView)?.holdsHideForTesting != true }
      try await UISuites().windowAtRest(ctx, "the shell settled", in: w)
    }
    app.setLeftPanel(showing: true, floating: false)
    try await ctx.waitUntil("the sidebar is docked and shown", timeout: 3) { sidebar.isShownOnScreen }
    Motion.reduceMotionOverride = true
    try await settle()
    for (change, shows) in [("hide", false), ("show", true)] {
      // The change with no card, and back: how it leaves the sidebar and the top bar.
      let before = drawn()
      env.run(.toggleLeftPanel)
      try await settle()
      let expected = drawn()
      try ctx.require(sidebar.isShownOnScreen == shows, "\(change): ⌘S \(change)s the sidebar with no card")
      env.run(.toggleLeftPanel)
      try await settle()
      ctx.expect(drawn() == before, "\(change): ⌘S again puts it back", "\(drawn()) vs \(before)")

      // The change again, the card coming while it fades.
      env.run(.toggleLeftPanel)
      if setup {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dew-welcome-fade-\(UUID())")
        OnboardingStateStore(userDataDirectory: directory)
          .saveProgress(page: .welcome, startedFresh: false, importLanded: true, importEligibleForDewAgent: true)
        ctx.onCleanup { try? FileManager.default.removeItem(at: directory) }
        let system = OnboardingSystem(commands: commands, importer: nil, userDataDirectory: directory, preloadDefaultBrowser: false)
        system.attach(to: app)
        app.onboarding = system
        try await Self.waitForSetupCard(w, app, ctx)
      } else {
        backend.account.logOut()
        app.onboarding = nil
        app.enforcesAccountGate = true
        try await Self.waitForCard(w, controller, ctx)
      }
      ctx.expect(shell.isHidden && shell.subviews.allSatisfy { $0.isHiddenOrHasHiddenAncestor },
                 "\(change): none of the shell shows under the card")
      ctx.capture(w, "\(setup ? "setup" : "signin")-card-over-\(change)-fade")
      if setup { app.onboarding = nil } else { _ = try await E2EDew.signIn(ctx) }
      try await ctx.waitUntil("\(change): the card gone", timeout: 10) { !app.showsWelcomeCard }
      await Self.waitForWindowToSettle(w, ctx)
      try await settle()
      ctx.log("\(change): window \(w.frame), was \(frame)")
      ctx.expect(sidebar.isShownOnScreen == shows && drawn() == expected,
                 "\(change): after the card, the sidebar and the top bar are as the change leaves them", "\(drawn()) vs \(expected)")
      ctx.capture(w, "\(setup ? "setup" : "signin")-card-gone-after-\(change)-fade")
    }
  }

  /// The card coming or going while Reduce Motion's hide holds the old layout (the sidebar fading out, `RootView`'s
  /// held hide): the shell goes out of sight with the card, and back with it, in the same turn, not once the hold ends.
  /// Each step runs the turn's updates and the root's layout with no wait between them, so the window keeps its size (the
  /// card's frame comes in a later turn) and the hold is still on when the shell is read.
  @MainActor
  static func cardDuringHeldHide(_ ctx: E2EContext, setup: Bool) async throws {
    try await E2EDew.resetMock(ctx)
    let backend = try E2EDew.backend(ctx)
    let (_, w) = try await ctx.shell()
    let app = try ctx.unwrap(E2EDew.app, "app")
    try ctx.require(app.preferences.enableAnimations, "animations enabled")
    let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
    let commands = try ctx.unwrap(app.commandSystem, "command system")
    let root = try ctx.unwrap(w.contentView as? RootView, "the root view")
    let oldGate = app.enforcesAccountGate
    let oldOnboarding = app.onboarding
    let savedLayout = E2ESidebarLayout(app.layout)
    let savedShown = app.layout.showLeftPanel
    await Self.waitForWindowToSettle(w, ctx)
    let frame = w.frame
    ctx.onCleanup {
      Motion.reduceMotionOverride = nil
      app.enforcesAccountGate = oldGate
      app.onboarding = oldOnboarding
      w.setFrame(frame, display: true)
      savedLayout.restore(app.layout)
      app.setLeftPanel(showing: savedShown, floating: savedLayout.floating)
    }
    @MainActor func all<View: NSView>(_ type: View.Type, in view: NSView) -> [View] {
      ((view as? View).map { [$0] } ?? []) + view.subviews.flatMap { all(type, in: $0) }
    }
    let sidebar = try ctx.unwrap(all(Sidebar.self, in: root).first, "the sidebar")
    let shell = try ctx.unwrap(all(PageCard.self, in: root).first?.superview, "the shell's views")
    if !setup {
      // Signed out with the gate off: turning it on brings the card in the same turn.
      app.enforcesAccountGate = false
      backend.account.logOut()
      try await ctx.waitUntil("signed out, no card", timeout: 5) { app.backend?.account.isSignedIn == false && !app.showsWelcomeCard }
    }
    /// The card up (a new setup each time, or the sign-in gate on) or gone.
    @MainActor func card(_ up: Bool) {
      guard setup else { app.enforcesAccountGate = up; return }
      guard up else { app.onboarding = nil; return }
      let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dew-welcome-held-\(UUID())")
      OnboardingStateStore(userDataDirectory: directory)
        .saveProgress(page: .welcome, startedFresh: false, importLanded: true, importEligibleForDewAgent: true)
      ctx.onCleanup { try? FileManager.default.removeItem(at: directory) }
      let system = OnboardingSystem(commands: commands, importer: nil, userDataDirectory: directory, preloadDefaultBrowser: false)
      system.attach(to: app)
      app.onboarding = system
    }
    /// The turn's pending updates (the card's presence, ⌘S's change), then the root's layout, now.
    @MainActor func layOutNow() {
      UpdateCycle.shared.flush()
      root.layoutSubtreeIfNeeded()
    }
    @MainActor func shellShown() -> Bool { !shell.isHidden }
    @MainActor func reset() async throws {
      card(false)
      try await ctx.waitUntil("no card", timeout: 10) { !app.showsWelcomeCard }
      await Self.waitForWindowToSettle(w, ctx)
      if w.frame != frame { w.setFrame(frame, display: true) }
      Motion.reduceMotionOverride = true
      app.setLeftPanel(showing: true, floating: false)
      try await ctx.waitUntil("the sidebar is docked and shown, the hold over", timeout: 5) {
        sidebar.isShownOnScreen && !root.holdsHideForTesting && shellShown()
      }
      try await UISuites().windowAtRest(ctx, "the shell settled", in: w)
    }
    let kind = setup ? "setup" : "sign-in"
    try await reset()

    // The hide held, then the card comes: the shell goes with it.
    env.run(.toggleLeftPanel)
    layOutNow()
    try ctx.require(root.holdsHideForTesting, "⌘S's hide holds the old layout while the sidebar fades")
    card(true)
    layOutNow()
    try ctx.require(root.holdsHideForTesting, "the card up, the hide still holds (what this row reads the shell under)",
                    "window \(w.frame.size)")
    ctx.expect(app.showsWelcomeCard && !shellShown(), "the \(kind) card coming while the hide holds: the shell goes out of sight at once")

    // The card up, the hide held, then the card goes: the shell comes back with it.
    try await reset()
    card(true)
    layOutNow()
    try ctx.require(app.showsWelcomeCard && !shellShown(), "the \(kind) card up: the shell out of sight")
    // The layout changed under the card (the sidebar hidden as a setting or an extension would): no ⌘S, no keys reach
    // the shell under it.
    app.setLeftPanel(showing: false, floating: false)
    layOutNow()
    ctx.log("under the card: the sidebar shown \(app.layout.showLeftPanel), the hold on \(root.holdsHideForTesting)")
    try ctx.require(root.holdsHideForTesting, "the sidebar's hide under the card holds the old layout")
    card(false)
    layOutNow()
    try ctx.require(root.holdsHideForTesting, "the card gone, the hide still holds (what this row reads the shell under)",
                    "window \(w.frame.size)")
    ctx.expect(!app.showsWelcomeCard && shellShown(), "the \(kind) card going while the hide holds: the shell is back at once")

    try await reset()
    if !setup {
      app.enforcesAccountGate = true
      _ = try await E2EDew.signIn(ctx)
      try await ctx.waitUntil("signed in, no card", timeout: 10) { !app.showsWelcomeCard }
    }
  }
}

extension DewAccountSuites {
  /// While the sign-in card is up, Mission Control's blur coming and going leaves the shell out of sight. Signed in, the
  /// shell is back with the blur in it, and Mission Control's blur draws its glass over the pages again.
  @MainActor
  static func shellHoldsUnderCard(_ ctx: E2EContext) async throws {
    try await E2EDew.resetMock(ctx)
    let backend = try E2EDew.backend(ctx)
    let (_, w) = try await ctx.shell()
    let app = try ctx.unwrap(E2EDew.app, "app")
    let controller = try ctx.unwrap(app.services.windows.controller(of: app), "window controller")
    let content = try ctx.unwrap(w.contentView, "content view")
    let oldGate = app.enforcesAccountGate
    let oldOnboarding = app.onboarding
    await Self.waitForWindowToSettle(w, ctx)
    let frame = w.frame
    defer {
      app.missionControlBlur = false
      app.enforcesAccountGate = oldGate
      app.onboarding = oldOnboarding
      w.setFrame(frame, display: true)
    }
    ctx.onCleanup { await Self.waitForWindowToSettle(w, ctx) }
    @MainActor func first<View: NSView>(_ type: View.Type, in view: NSView) -> View? {
      if let match = view as? View { return match }
      for subview in view.subviews { if let match = first(type, in: subview) { return match } }
      return nil
    }
    let shell = try ctx.unwrap(first(PageCard.self, in: content)?.superview, "the shell's views")
    let blur = try ctx.unwrap(first(MissionControlBlur.self, in: content), "Mission Control's blur")
    backend.account.logOut()
    app.onboarding = nil
    app.enforcesAccountGate = true
    try await Self.waitForCard(w, controller, ctx)
    @MainActor func outOfSight(_ step: String) {
      ctx.expect(shell !== content && shell.isHidden && shell.subviews.allSatisfy { $0.isHiddenOrHasHiddenAncestor },
                 "\(step): the shell stays out of sight under the card")
      ctx.expect(E2EViewFrames.frame("signin.welcomeWindow", in: w) != nil, "\(step): the sign-in card is up")
    }

    // Mission Control opening and closing over the card.
    @MainActor func inSight() -> Bool { !shell.isHidden || E2EViewFrames.frame("signin.welcomeWindow", in: w) == nil }
    app.missionControlBlur = true
    _ = await ctx.poll(timeout: 0.4) { inSight() }
    outOfSight("Mission Control open")
    app.missionControlBlur = false
    _ = await ctx.poll(timeout: 0.4) { inSight() }
    outOfSight("Mission Control closed")
    ctx.capture(w, "welcome-card-after-mission-control")

    _ = try await E2EDew.signIn(ctx)
    try await ctx.waitUntil("signed in, the browser back", timeout: 10) { !app.showsWelcomeCard }
    await Self.waitForWindowToSettle(w, ctx)
    ctx.expect(!shell.isHiddenOrHasHiddenAncestor, "signed in, the shell shows")
    ctx.expect(!blur.isHiddenOrHasHiddenAncestor, "signed in, Mission Control's blur is in the shell again")
    // Mission Control opening now draws the blur's glass over the pages (macOS 26 on: its glass), and takes it away.
    if LiquidGlass.isAvailable {
      app.missionControlBlur = true
      let drawn = await ctx.poll(timeout: 2) { blur.subviews.contains { !$0.isHiddenOrHasHiddenAncestor } }
      ctx.expect(drawn, "Mission Control open: its blur's glass is drawn over the pages")
      ctx.capture(w, "mission-control-blur-after-sign-in")
      app.missionControlBlur = false
      let gone = await ctx.poll(timeout: 2) { blur.subviews.isEmpty }
      ctx.expect(gone, "Mission Control closed: the glass goes")
    }
  }
}
