import AppKit
import DewCore

/// The Dew account against the mock server (`scripts/mock-dew`): sign-in flows (emailed code and link, Apple, Google),
/// the check-in, the wire format (`Authorization: Bearer`, device headers), sign-in links from pages, log out, bringing a
/// SigmaOS profile over.
final class DewAccountSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("account") { s in
      s.summary = "Dew account: sign-in (emailed code and link, Apple, Google), check-in, Account tab, log out, SigmaOS import — mock server"

      s.test("Google callback: background reply and cancellation resolve once without a main-actor crash") { ctx in
        let url = URL(string: "https://example.test/callback?code=fixture")!
        var answers: [Result<URL, any Error>] = []
        let reply = WebAuthenticationReply { answers.append($0) }
        let callback = reply.callback
        await Task.detached { callback(url, nil); callback(nil, nil) }.value
        try await ctx.waitUntil("the background reply reached the main actor", timeout: 3) { !answers.isEmpty }
        await ctx.sleep(0.1)
        ctx.expectEqual(answers.count, 1, "duplicate framework callbacks cannot resume twice")
        ctx.expectEqual(try answers.first?.get(), url, "successful callback delivered")
        var cancellations = 0
        let cancelled = WebAuthenticationReply { _ in cancellations += 1 }
        cancelled.finish(.failure(CancellationError()))
        let late = cancelled.callback
        await Task.detached { late(url, nil) }.value
        await ctx.sleep(0.1)
        ctx.expectEqual(cancellations, 1, "late callback after cancellation is ignored")
      }

      s.test("Google browser fallback: real redirect, PKCE exchange and account sign-in", requires: [.realEngine, .fixtures]) { ctx in
        try await E2EDew.resetMock(ctx)
        let backend = try E2EDew.backend(ctx)
        backend.account.logOut()
        defer { backend.account.logOut() }
        let google = GoogleSignIn(config: backend.config)
        let state = UUID().uuidString
        let verifier = GoogleSignIn.makeVerifier()
        let window = GoogleBrowserSignInWindow(engine: ctx.engine)
        ctx.onCleanup { window.cancel() }
        var answers: [Result<URL, any Error>] = []
        window.start(url: google.authorizeURL(state: state, verifier: verifier), over: nil) { answers.append($0) }
        try await ctx.waitUntil("Chromium captures the Google redirect", timeout: 15) { !answers.isEmpty }
        let redirect = try ctx.unwrap(answers.first, "authorization reply").get()
        let code = try GoogleSignIn.code(fromRedirect: redirect, state: state)
        let idToken = try await google.idToken(code: code, verifier: verifier)
        let email = AppleSignInResponse.claims(ofJWT: idToken)?["email"] as? String
        ctx.expectEqual(email, "google-user@example.com", "Google's ID token returned after a valid PKCE exchange")
        await backend.account.signInWithGoogle(idToken: idToken)
        ctx.expect(backend.account.isSignedIn, "Google's ID token signs in to the mock server")
        ctx.expectEqual(backend.account.profile?.email, email, "the authorized Google account is used")
        window.cancel()
        ctx.expectEqual(answers.count, 1, "closing after success cannot reply again")
        let exchange = try await E2EDew.requests(ctx, path: "/__google/token")
        ctx.expectEqual(exchange.count, 1, "one code exchange")
      }

      s.test("Google browser fallback: cancel and a queued callback complete only once") { ctx in
        let engine = MockBrowserEngine()
        let window = GoogleBrowserSignInWindow(engine: engine)
        var answers: [Result<URL, any Error>] = []
        window.start(url: URL(string: "https://accounts.google.com")!, over: nil) { answers.append($0) }
        let handle = engine.createBrowser(BrowserConfig(initialURL: nil))
        defer { handle.close(force: true) }
        let request = NavigationRequest(url: URL(string: "\(DewBackendConfig.googleRedirectURI)?state=st&code=C")!,
                                        isMainFrame: true, userGesture: false, isRedirect: true, transition: "link")
        ctx.expectEqual(window.browser(handle, decidePolicyFor: request), .cancel, "the callback never opens another app")
        window.cancel()
        await ctx.sleep(0.1)
        ctx.expectEqual(answers.count, 1, "queued callback after cancellation is ignored")
        if case .failure(let error) = answers.first {
          ctx.expectEqual(error as? DewAPIError, .invalidInput("Google sign-in was cancelled."), "cancellation is preserved")
        } else { ctx.expect(false, "cancellation must win over the late callback") }
      }

      s.test("Google session: Dew as default browser completes authorization", requires: [.realEngine, .fixtures]) { ctx in
        let backend = try E2EDew.backend(ctx)
        let browserID = NSWorkspace.shared.urlForApplication(toOpen: backend.config.googleAuthorizeURL)
          .flatMap { Bundle(url: $0)?.bundleIdentifier }
        guard let appID = Bundle.main.bundleIdentifier, browserID == appID else {
          try ctx.skip("this regression requires Dew as the default browser; it does not change the default")
        }
        let session = GoogleSignInSession(config: backend.config)
        ctx.onCleanup { session.cancel() }
        let idToken = try await session.start(over: NSApp.keyWindow)
        let claims = AppleSignInResponse.claims(ofJWT: idToken)
        ctx.expectEqual(claims?["email"] as? String, "google-user@example.com", "the provider completes instead of returning the authorize URL")
        ctx.expectEqual(claims?["sub"] as? String, "mock-google-sub", "the callback is exchanged for Google's ID token")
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

      s.test("account setup: returning Google accounts skip onboarding; new accounts retain it", requires: [.fixtures, .shellDriver]) { ctx in
        try await E2EDew.resetMock(ctx)
        let app = try ctx.unwrap(E2EDew.app, "app")
        let backend = try E2EDew.backend(ctx)
        let commands = try ctx.unwrap(app.commandSystem, "commands")
        let oldOnboarding = app.onboarding
        let oldGate = app.enforcesAccountGate
        defer { app.onboarding = oldOnboarding; app.enforcesAccountGate = oldGate; backend.account.logOut() }
        app.enforcesAccountGate = true
        // A returning account (it exists before this sign-in) skips setup; one the server makes now goes through it.
        for returning in [false, true] {
          backend.account.logOut()
          let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dew-account-setup-\(UUID().uuidString)")
          defer { try? FileManager.default.removeItem(at: directory) }
          let setup = OnboardingSystem(commands: commands, importer: nil, userDataDirectory: directory, wallpaperCandidates: [])
          app.onboarding = setup
          var completions = 0
          setup.onFinished = { completions += 1 }
          let email = returning ? "returning@example.com" : "new-\(UUID().uuidString.prefix(8).lowercased())@example.com"
          if returning { try await E2EDew.mock(ctx, "POST", "/__mock/user", body: ["email": email, "name": "Returning Tester"]) }
          await backend.account.signInWithGoogle(idToken: E2EDew.mockIDToken(sub: "sub-\(email)", email: email, name: "Google Tester"))
          ctx.expect(backend.account.isSignedIn, "Google account signs in")
          ctx.expectEqual(backend.account.isNewAccount, !returning, "the server says whether the account is new")
          ctx.expect(!app.requiresSignIn, "the sign-in gate is gone")
          if returning {
            ctx.expect(app.onboarding == nil, "returning account enters the browser instead of onboarding")
            ctx.expect(setup.store.load().completed, "the local profile remembers completed setup")
            ctx.expectEqual(completions, 1, "setup dismisses once")
            app.onboarding = OnboardingSystem(commands: commands, importer: nil, userDataDirectory: directory, wallpaperCandidates: [])
            app.reconcileAccountOnboarding()
            ctx.expect(app.onboarding == nil, "a cached returning account also routes to the browser")
          } else {
            ctx.expect(app.onboarding === setup, "an account still in setup retains onboarding")
            ctx.expect(!setup.store.load().completed, "setup is not marked complete for a new account")
            ctx.expectEqual(completions, 0, "setup is not dismissed")
          }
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
        let link = try ctx.unwrap(DewMagicLink.parse(url, apiBase: backend.config.apiBase), "the app recognises its link")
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
        ctx.expect(try await E2EDew.requests(ctx, path: "/auth/link").isEmpty, "the link's page was never requested (navigation cancelled)")
        try await ctx.waitUntil("the page that only held the link was closed", timeout: 3) { tab.workspace == nil || tab.liveState.pendingDeletion }
        backend.account.logOut()
      }

      s.test("a page can't switch the account: a hidden dew:// iframe is ignored, its own navigation asks and ⏎ doesn't accept",
             requires: [.fixtures, .shellDriver, .foreground]) { ctx in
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
        await ctx.sleep(1.5)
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
        await ctx.sleep(1.5)
        await E2EInput.press(.returnKey, in: w)
        await ctx.sleep(0.5)
        ctx.expectEqual(backend.account.profile?.email, "victim@example.com", "⏎ doesn't accept: still signed in as the user")
        ctx.capture(w, "signin-confirm-link")
      }

      let ui: Set<E2ERequirement> = [.fixtures, .shellDriver, .foreground]

      s.test("Dew welcome: full-window login gate, stacked actions, email sign-up and signed-out return", requires: ui) { ctx in
        try await E2EDew.resetMock(ctx)
        let backend = try E2EDew.backend(ctx)
        let (_, w) = try await ctx.shell()
        let app = try ctx.unwrap(E2EDew.app, "app")
        let env = try ctx.unwrap(app.commandSystem?.env, "commands")
        let oldGate = app.enforcesAccountGate
        let oldOnboarding = app.onboarding
        let frame = w.frame
        backend.account.logOut()
        app.onboarding = nil
        app.enforcesAccountGate = true
        w.setContentSize(NSSize(width: 1000, height: 750))
        defer {
          app.enforcesAccountGate = oldGate
          app.onboarding = oldOnboarding
          backend.account.resetSignIn()
          backend.account.logOut()
          w.setFrame(frame, display: true)
          app.refreshDisplayedTabs(immediately: true)
        }
        try await ctx.env.ensureForeground(w)
        _ = try await ctx.visibleControl("signin.welcomeReady", in: w, "welcome animation completed", timeout: 12)
        await ctx.sleep(1.1)
        let fresh = try await ctx.visibleControl("signin.new", in: w, "I'm new!")
        let login = try await ctx.visibleControl("signin.login", in: w, "Login")
        ctx.expectEqual(fresh.width, 250, "the action width")
        ctx.expect(abs(fresh.midX - login.midX) < 1 && abs(fresh.midY - login.midY) > 20, "actions are stacked")
        let count = app.library.workspaces.flatMap(\.tabs).count
        env.run(.newPage)
        ctx.expectEqual(app.library.workspaces.flatMap(\.tabs).count, count, "browser commands cannot bypass login")
        await E2EInput.press(.escape, in: w)
        ctx.expect(app.requiresSignIn, "Escape cannot skip sign-in")
        ctx.capture(w, "welcome-home-1x")
        await E2EInput.click(at: NSPoint(x: fresh.midX, y: fresh.midY), in: w)
        _ = try await ctx.visibleControl("signin.google", in: w, "Sign up with Google")
        _ = try await ctx.visibleControl("signin.apple", in: w, "Sign up with Apple")
        let emailButton = try await ctx.visibleControl("signin.continueEmail", in: w, "Sign up with email")
        await E2EInput.click(at: NSPoint(x: emailButton.midX, y: emailButton.midY), in: w)
        let name = try await ctx.visibleControl("signin.signupName", in: w, "Name")
        await E2EInput.click(at: NSPoint(x: name.midX, y: name.midY), in: w)
        await E2EInput.type("Welcome Tester", in: w)
        let email = try await ctx.visibleControl("signin.email", in: w, "Email")
        await E2EInput.click(at: NSPoint(x: email.midX, y: email.midY), in: w)
        await E2EInput.type("welcome-port@example.com", in: w)
        ctx.capture(w, "welcome-sign-up-1x")
        let sendEmail = try await ctx.visibleControl("signin.continueEmail", in: w, "Sign up with email")
        await E2EInput.click(at: NSPoint(x: sendEmail.midX, y: sendEmail.midY), in: w)
        try await ctx.waitUntil("new account registered and link requested", timeout: 5) {
          backend.account.signInStep == .waitingForCode(email: "welcome-port@example.com")
        }
        ctx.expect(app.requiresSignIn, "requesting a link doesn't unlock the browser")
        let link = try ctx.unwrap(try await E2EDew.mock(ctx, "GET", "/__mock/magic-link?email=welcome-port@example.com")["url"].string, "mailed link")
        let linkField = try await ctx.visibleControl("signin.link", in: w, "Paste login link")
        await E2EInput.click(at: NSPoint(x: linkField.midX, y: linkField.midY), in: w)
        await E2EInput.type(link, in: w, interval: 0.004)
        let submit = try await ctx.visibleControl("signin.linkSubmit", in: w, "Sign in")
        await E2EInput.click(at: NSPoint(x: submit.midX, y: submit.midY), in: w)
        try await ctx.waitUntil("sign-in unlocks browser", timeout: 10) { !app.requiresSignIn }
        ctx.expectEqual(backend.account.profile?.name, "Welcome Tester", "sign-up name preserved")
        let popout = try ctx.unwrap(app.actions.createTab(in: app.library.currentWorkspace,
          url: try ctx.fixture("/tab"), switchToTab: true), "pop-out test page")
        defer { app.effects.miniWindows.close(tabID: popout.id); app.actions.removeTab(popout, canUndo: false) }
        app.effects.openMiniWindows(for: [popout])
        try await ctx.waitUntil("signed-in pop-out opens", timeout: 3) { app.effects.miniWindows.isOpen(popout) }
        backend.account.logOut()
        try await ctx.waitUntil("logout closes browser pop-outs", timeout: 3) { !app.effects.miniWindows.isOpen(popout) }
        app.effects.openMiniWindows(for: [popout])
        ctx.expect(!app.effects.miniWindows.isOpen(popout), "signed-out browser pop-outs cannot reopen")
        _ = try await ctx.visibleControl("signin.login", in: w, "Login after logout")
        ctx.expect(app.requiresSignIn, "logout returns to full-window sign-in")
      }

      s.test("Dew welcome: Apple signs in inside the welcome window", requires: ui) { ctx in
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
        w.setContentSize(NSSize(width: 1000, height: 950))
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
        _ = try await ctx.visibleControl("signin.welcomeReady", in: w, "welcome animation completed", timeout: 12)
        // The preceding test restores the window size. Its old frame probes can survive until the next layout.
        // Wait for this resized welcome screen to settle before taking the click coordinates.
        var lastLoginFrame: NSRect?
        var stableLoginFrames = 0
        try await ctx.waitUntil("welcome Login layout settled", timeout: 3) {
          let frame = E2EViewFrames.visibleFrame("signin.login", in: w)
          stableLoginFrames = frame != nil && frame == lastLoginFrame ? stableLoginFrames + 1 : 0
          lastLoginFrame = frame
          return stableLoginFrames >= 3
        }
        let login = try await ctx.visibleControl("signin.login", in: w, "Login")
        await E2EInput.click(at: NSPoint(x: login.midX, y: login.midY), in: w)
        let apple = try await ctx.visibleControl("signin.apple", in: w, "Continue with Apple")
        await E2EInput.click(at: NSPoint(x: apple.midX, y: apple.midY), in: w)
        _ = try await ctx.visibleControl("signin.appleEmbedded", in: w, "embedded Apple page")
        ctx.expect(!NSApp.windows.contains { $0.title == "Sign in with Apple" && $0.isVisible }, "welcome Apple flow has no separate window")
        await ctx.sleep(0.4)
        ctx.capture(w, "welcome-apple-embedded-1x")
        try await ctx.waitUntil("Apple signs in from the welcome window", timeout: 10) { backend.account.isSignedIn }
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
        try await ctx.waitUntil("the sign-in modal shows", timeout: 3) { env.modals.modal == .signIn }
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
        ctx.expect(backend.account.signInStep == .failed("That code isn't right, or it has expired. Check the email or ask for a new one."),
                   "the server's words", "\(backend.account.signInStep)")
        ctx.capture(w, "signin-wrong-code")
        // Back to the code (the email's flow keeps going): a new code, typed this time.
        await backend.account.signIn(email: "ui@example.com")
        let fresh = try await E2EDew.mailedCode(ctx, email: "ui@example.com")
        let again = try await ctx.visibleControl("signin.code", in: w, "code field again")
        await E2EInput.click(at: NSPoint(x: again.midX, y: again.midY), in: w)
        await E2EInput.type(fresh, in: w)
        try await ctx.waitUntil("signed in with the code", timeout: 10) { backend.account.isSignedIn }
        try await ctx.waitUntil("the modal closed", timeout: 3) { env.modals.modal == nil }
        ctx.expect(app.toasts.visibleToasts.contains { $0.title == "Signed in to Dew" }, "a toast says so")
        ctx.expect(!backend.account.isNewAccount, "an existing account is a returning one")

        env.modals.present(.accountPreferences(.account))
        _ = try await ctx.visibleControl("account.name", in: w, "the account's name")
        ctx.expect(E2EViewFrames.frame("account.plan", in: w) == nil && E2EViewFrames.frame("account.membership", in: w) == nil,
                   "no membership: Dew has no plans")
        await ctx.sleep(0.3)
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
          await ctx.sleep(0.8)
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

      s.test("Account tab: Log out asks first and keeps every workspace and page", requires: ui) { ctx in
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
        try await ctx.waitUntil("the confirmation shows", timeout: 3) {
          if case .sensitiveOperation = env.modals.modal { return true } else { return false }
        }
        ctx.expect(backend.account.isSignedIn, "still signed in until confirmed")
        ctx.capture(w, "account-log-out-confirmation")
        await E2EInput.press(.returnKey, in: w)
        try await ctx.waitUntil("signed out", timeout: 3) { !backend.account.isSignedIn }
        ctx.expectEqual(app.library.workspaces.count, workspaces, "workspaces kept")
        ctx.expectEqual(app.library.allTabs.count, pages, "pages kept")
        ctx.expect(env.row(.signIn) != nil, "\"Sign in to Dew\" is offered in the command bar again")
        ctx.expect(!(try await E2EDew.requests(ctx, path: "/v1/auth/logout")).isEmpty, "the session ended on the server too")
      }

      s.test("Account information", requires: ui) { ctx in
        try await E2EDew.resetMock(ctx)
        let backend = try E2EDew.backend(ctx)
        let (_, w) = try await ctx.shell()
        let app = try ctx.unwrap(E2EDew.app, "app")
        let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
        defer { env.modals.dismiss(); backend.account.logOut() }
        try await E2EDew.signIn(ctx, email: "member@example.com", name: "")
        ctx.expect(env.row(.signIn) == nil, "no sign-in command while signed in")
        env.run(.showAccountInformation)
        try await ctx.waitUntil("Account information shows", timeout: 3) { env.modals.modal == .profileView }
        await ctx.sleep(0.4)
        ctx.capture(w, "account-information")
        env.modals.dismiss()

      }
    }]
  }
}
