#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

/// FedCM in the real app, on an engine with Chromium
/// patch 0055. The fixture site (engine/fedcm-rp.html on 127.0.0.1) signs in with the fixture IdP (fixture-server.mjs's
/// /fedcm/…, on localhost; one made-up account). Chromium's account chooser is its bubble, over the page at the page's
/// top right; a button-mode sign-in while signed out opens the IdP's login page as Dew's pop-up card over the page,
/// which closes itself once it signs in (IdentityProvider.close()), and the bubble follows. Settings › Websites
/// "Sign-in prompts" off stops the site's own prompt at once, not the button. Captured in light and dark. In front:
/// Chromium shows its bubble only once the page's tab can show modal UI, as a page in front of a person can.
extension UISuites {
  func addFedCMTests(_ s: E2ESuite) {
    let shell: Set<E2ERequirement> = [.shellDriver, .fixtures]

    s.test("fedcm: the account chooser is Chromium's bubble at the page's top right; signed out, a sign-in button opens the IdP's page as a pop-up card that closes itself, then the bubble; Sign-in prompts off stops the site's own prompt, not the button",
           timeout: 150, requires: shell.union([.foreground, .realEngine])) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      guard app.engine.supportsSignInPrompts else { try ctx.skip("the engine has no patch 0055 (FedCM off)") }
      let fixtures = try ctx.unwrap(ctx.fixtures, "fixture server")
      let alt = try ctx.unwrap(fixtures.altOrigin, "the fixtures' other origin")
      var idpComponents = URLComponents(url: alt, resolvingAgainstBaseURL: false)!
      idpComponents.host = "localhost"
      idpComponents.path = ""
      let idp = try ctx.unwrap(idpComponents.url, "the IdP's origin").absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
      @MainActor func idpURL(_ path: String) -> URL { URL(string: idp + path)! }
      let savedPrompts = app.preferences.allowSignInPrompts
      let savedScheme = app.preferences.colorScheme
      app.setBoolPreference(.allowSignInPrompts, true)
      ctx.onCleanup {
        env.modals.dismiss()
        app.preferences.colorScheme = savedScheme
        app.updatePalette()
        app.setBoolPreference(.allowSignInPrompts, savedPrompts)
      }
      let site = try ctx.fixture("/engine/fedcm-rp.html", ["idp": idp])
      let other = try ctx.fixture("/tab", ["n": "fedcm-other"])
      let t = try await ctx.workspace(d, "FedCM", tree: [("site", []), ("idp", []), ("other", [])],
                                      urls: [site, idpURL("/fedcm/logout"), other])
      let tab = try ctx.unwrap(UUID(uuidString: t["site"]).flatMap(app.library.tab(withID:)), "the site's tab")
      @MainActor func shown(_ name: String) async throws -> any BrowserHandle {
        await d.e2eSelectTab(id: t[name])
        try await ctx.waitUntil("page \(name) has its browser", timeout: 10) { d.e2eBrowser(tabID: t[name]) != nil }
        return try ctx.unwrap(d.e2eBrowser(tabID: t[name]), "page \(name)")
      }
      /// The IdP's own page, top level: its Set-Login header is what sets the browser's sign-in status for the IdP.
      @MainActor func idpPage(_ path: String) async throws {
        let page = try await shown("idp")
        page.load(idpURL(path))
        _ = try await ctx.waitForJS(page, "document.readyState === 'complete' && location.pathname === '\(path.split(separator: "?").first ?? "")'", timeout: 10)
      }
      @MainActor func ask(_ mode: String) async throws -> any BrowserHandle {
        let page = try await shown("site")
        _ = try await ctx.waitForJS(page, "typeof runFedCm === 'function' && document.readyState === 'complete'", timeout: 15)
        // Chromium delays a refused request's rejection on purpose (a site can't time the answer); the test turns it off.
        _ = try? await page.devToolsMethod("FedCm.enable", params: ["disableRejectionDelay": true])
        _ = try await page.evaluateJavaScript("runFedCm('\(mode)', 'required'); true", userGesture: mode == "active")
        return page
      }
      /// The pop-up card over the site's page: Chromium's pop-up comes as an unparented browser, presented as the page's
      /// card (`TabRuntime.unparented` → `presentPopup`), which `popupHandle(for:)` (a page's own `window.open`) doesn't list.
      @MainActor func card() -> (any BrowserHandle)? {
        if case .popup(let handle, let source)? = PageCards.existingPresenter(for: tab.id)?.current, source == tab.id { return handle }
        return nil
      }
      @MainActor func result(_ page: any BrowserHandle) async -> String {
        ((try? await page.evaluateJavaScript("window.fedcmResult", userGesture: false)) ?? nil) ?? "nil"
      }
      /// Chromium's FedCM bubble over the main window: a views widget about 375 points wide.
      @MainActor func bubble() -> NSWindow? {
        NSApp.windows.first { $0.isVisible && $0.alphaValue > 0.01 && $0.className.contains("NativeWidget")
          && $0.frame.width >= 300 && $0.frame.width <= 460 && $0.frame.height >= 120 && $0.frame.intersects(w.frame) }
      }
      /// The main window with Chromium's bubble over it (our own windows only: no screen capture), light and dark.
      @MainActor func shots(_ name: String) async {
        for dark in [false, true] {
          app.preferences.colorScheme = dark ? .dark : .light
          app.updatePalette()
          await ctx.sleep(0.5)
          let shot = "\(name)-\(dark ? "dark" : "light")"
          var ids = [CGWindowID(w.windowNumber)]
          if let b = bubble() { ids.insert(CGWindowID(b.windowNumber), at: 0) }
          if let image = E2ECapture.windowsImage(ids), let png = E2ECapture.pngData(image) {
            ctx.attach(png, name: shot + ".png", allowedWhenPrivate: E2EPrivacy.keepsCaptures)
          } else {
            ctx.capture(w, shot)
          }
        }
        app.preferences.colorScheme = .light
        app.updatePalette()
      }

      // Signed in, the site's own prompt: the bubble, inside the page at its top right.
      try await idpPage("/fedcm/signin")
      _ = await fixtures.get("/fedcm/__mode", ["reset": "1", "error": "0", "loginDelay": "300"])
      var page = try await ask("passive")
      try await ctx.waitUntil("Chromium's bubble shows", timeout: 10) { bubble() != nil }
      let view = page.view
      let pageOnScreen = try ctx.unwrap(view.window, "the page's window").convertToScreen(view.convert(view.bounds, to: nil))
      let b = try ctx.unwrap(bubble(), "the bubble")
      ctx.expect(pageOnScreen.insetBy(dx: -2, dy: -2).contains(b.frame), "the bubble is inside the page", "bubble \(b.frame) page \(pageOnScreen)")
      ctx.expect(b.frame.maxX > pageOnScreen.midX && b.frame.maxY > pageOnScreen.midY, "at the page's top right", "bubble \(b.frame) page \(pageOnScreen)")
      ctx.log("the main window's bubble \(b.frame) over the page \(pageOnScreen)")
      // "Continue as …" drawn as Chrome draws it, white on the IdP's blue (the fixture's branding): before patch 0055 held
      // the bubble painting as active, macOS's inactive-widget rule drew its disabled gray label. Needs a capture of the
      // bubble's window (a run with screen capture); otherwise not checked.
      await ctx.sleep(0.5)
      if let image = E2ECapture.windowsImage([CGWindowID(b.windowNumber)]) {
        let white = Self.whitePixelsOnBlue(image)
        ctx.expect(white >= 20, "the Continue label is drawn enabled (white on the button)", "\(white) white pixels on the button")
      } else {
        ctx.log("no capture of the bubble's window in this run: the Continue label's color isn't checked")
      }
      await shots("fedcm-bubble")
      page.load(site)  // the request ends with the page

      // Signed out, a sign-in button: FedCM's login pop-up is Dew's pop-up card over the page, made by Chromium (FedCM
      // keeps it); it signs in and closes itself, then the bubble. Slow enough to capture the card.
      try await idpPage("/fedcm/logout")
      _ = await fixtures.get("/fedcm/__mode", ["reset": "1", "loginDelay": "4000"])
      page = try await ask("active")
      try await ctx.waitUntil("the IdP's page as a pop-up card", timeout: 10) { card() != nil }
      let popup = try ctx.unwrap(card(), "the pop-up")
      _ = try await ctx.waitForJS(popup, "location.pathname === '/fedcm/login' && document.readyState === 'complete'", timeout: 10)
      // FedCM's own size for it (500 pt wide), not the ~1200 pt Chromium first lays a new pop-up window out at.
      try await ctx.waitUntil("the card takes FedCM's 500 pt", timeout: 3) { abs(popup.view.bounds.width - 500) <= 2 }
      await ctx.sleep(1)
      await shots("fedcm-login-card")
      try await ctx.waitUntil("…closes itself after signing in", timeout: 15) { card() == nil }
      ctx.expectEqual(await fixtures.report("fedcm.login"), .string("function"), "the pop-up was FedCM's (IdentityProvider there)")
      try await ctx.waitUntil("then the bubble", timeout: 10) { bubble() != nil }
      ctx.expectEqual(await result(page), "\"pending\"", "the sign-in waits on the bubble")
      page.load(site)

      // Split screen: the site in the side pane, another page in the main pane, in focus. A sign-in button in the side
      // page opens its card over the side page, the page that asked, not over the page in focus.
      try await idpPage("/fedcm/logout")
      _ = await fixtures.get("/fedcm/__mode", ["reset": "1", "loginDelay": "4000"])
      page = try await shown("site")
      _ = try await ctx.waitForJS(page, "typeof runFedCm === 'function' && document.readyState === 'complete'", timeout: 15)
      env.run(.sendToSideView)
      try await ctx.waitUntil("the site in the side pane", timeout: 5) { ctx.tab(d, t["site"])?.area == .side }
      let otherTab = try ctx.unwrap(UUID(uuidString: t["other"]).flatMap(app.library.tab(withID:)), "the other page")
      app.actions.goToTab(otherTab)
      try await ctx.waitUntil("the other page in the main pane", timeout: 5) { app.currentWorkspace?.primaryTab === otherTab }
      ctx.onCleanup { if app.effects.isSplitScreenOpen { app.effects.setSplitScreen(open: false) } }
      _ = try? await page.devToolsMethod("FedCm.enable", params: ["disableRejectionDelay": true])
      _ = try await page.evaluateJavaScript("runFedCm('active', 'required'); true", userGesture: true)
      try await ctx.waitUntil("the IdP's page as a pop-up card", timeout: 10) {
        if case .popup? = PageCards.existingPresenter(for: tab.id)?.current { return true }
        return false
      }
      if case .popup(let splitPopup, let source)? = PageCards.existingPresenter(for: tab.id)?.current {
        ctx.expectEqual(source, tab.id, "over the side page that asked, not the main page in focus")
        let fits = await ctx.poll(timeout: 3, interval: 0.1) { abs(splitPopup.view.bounds.width - 500) <= 2 }
        ctx.expect(fits, "the split view's card takes FedCM's 500 pt too", "\(splitPopup.view.bounds.width)")
      }
      await shots("fedcm-split-card")
      try await ctx.waitUntil("…closes itself after signing in", timeout: 15) { card() == nil }
      // Then the bubble, over the side page: with patch 0059 it shows in a page narrower than it (the side pane back at
      // its usual width once the card is gone); without it Chromium hides it there.
      if DewEngineCore.fedcmShowsInNarrowPages {
        try await ctx.waitUntil("then the bubble over the side page", timeout: 10) { bubble() != nil }
      }
      // DevTools' FedCm domain off before the load (ask() turns it on again). After a pop-up sign-in Chromium shows the
      // chooser for the request even while a load is replacing its page, and with the domain on (only this test's
      // FedCm.enable; never on for a person) its DevTools handler looks the request up on the new page, finds none and
      // crashes the browser.
      _ = try? await page.devToolsMethod("FedCm.disable", params: [:])
      page.load(site)
      // The site back in the main pane (a page in a closed split's side pane isn't shown, and Chromium shows its bubble
      // only over a page that is).
      _ = try await shown("site")
      env.run(.sendToMainView)
      try await ctx.waitUntil("the site back in the main pane", timeout: 5) { ctx.tab(d, t["site"])?.area == .main }
      if app.effects.isSplitScreenOpen { app.effects.setSplitScreen(open: false) }
      _ = await fixtures.get("/fedcm/__mode", ["loginDelay": "300"])

      // Settings › Websites "Sign-in prompts" off: the site's own prompt is refused with no bubble, at once; a button
      // still asks.
      app.setBoolPreference(.allowSignInPrompts, false)
      page = try await ask("passive")
      let refused = await ctx.poll(timeout: 10, interval: 0.2) { (await result(page)).contains("rejected") }
      let refusedResult = await result(page)
      ctx.expect(refused && bubble() == nil, "the site's own prompt is refused", refusedResult)
      page = try await ask("active")
      try await ctx.waitUntil("a button still shows the bubble", timeout: 10) { bubble() != nil }
      page.load(site)
      app.setBoolPreference(.allowSignInPrompts, true)
    }

    s.test("fedcm: in a side page at its usual width, in a narrower side pane (it grows while the chooser waits, back after) and in a mini-window at its smallest, Chromium's chooser shows whole and signs in",
           timeout: 150, requires: shell.union([.foreground, .realEngine])) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      guard app.engine.supportsSignInPrompts else { try ctx.skip("the engine has no patch 0055 (FedCM off)") }
      let narrowPages = DewEngineCore.fedcmShowsInNarrowPages
      let fixtures = try ctx.unwrap(ctx.fixtures, "fixture server")
      let alt = try ctx.unwrap(fixtures.altOrigin, "the fixtures' other origin")
      var idpComponents = URLComponents(url: alt, resolvingAgainstBaseURL: false)!
      idpComponents.host = "localhost"
      idpComponents.path = ""
      let idp = try ctx.unwrap(idpComponents.url, "the IdP's origin").absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
      let site = try ctx.fixture("/engine/fedcm-rp.html", ["idp": idp])
      let other = try ctx.fixture("/tab", ["n": "fedcm-narrow-other"])
      let t = try await ctx.workspace(d, "FedCM narrow", tree: [("site", []), ("idp", []), ("other", [])],
                                      urls: [site, URL(string: idp + "/fedcm/signin")!, other])
      let tab = try ctx.unwrap(UUID(uuidString: t["site"]).flatMap(app.library.tab(withID:)), "the site's tab")
      let savedPrompts = app.preferences.allowSignInPrompts
      let savedScheme = app.preferences.colorScheme
      let savedPanel = app.rightPanel.savedWidth
      app.setBoolPreference(.allowSignInPrompts, true)
      ctx.onCleanup {
        app.services.miniWindows.close(tabID: tab.id)
        if app.effects.isSplitScreenOpen { app.effects.setSplitScreen(open: false) }
        app.rightPanel.dragDivider(to: savedPanel)
        app.rightPanel.endDividerDrag()
        app.preferences.colorScheme = savedScheme
        app.updatePalette()
        app.setBoolPreference(.allowSignInPrompts, savedPrompts)
      }
      @MainActor func shown(_ name: String) async throws -> any BrowserHandle {
        await d.e2eSelectTab(id: t[name])
        try await ctx.waitUntil("page \(name) has its browser", timeout: 10) { d.e2eBrowser(tabID: t[name]) != nil }
        return try ctx.unwrap(d.e2eBrowser(tabID: t[name]), "page \(name)")
      }
      /// Chromium's FedCM bubble over `window`: a views widget about 375 points wide.
      @MainActor func bubble(over window: NSWindow) -> NSWindow? {
        NSApp.windows.first { $0.isVisible && $0.alphaValue > 0.01 && $0.className.contains("NativeWidget")
          && $0.frame.width >= 300 && $0.frame.width <= 460 && $0.frame.height >= 120 && $0.frame.intersects(window.frame) }
      }
      @MainActor func onScreen(_ page: any BrowserHandle) throws -> CGRect {
        let view = page.view
        return try ctx.unwrap(view.window, "the page's window").convertToScreen(view.convert(view.bounds, to: nil))
      }
      @MainActor func result(_ page: any BrowserHandle) async -> String {
        ((try? await page.evaluateJavaScript("window.fedcmResult", userGesture: false)) ?? nil) ?? "nil"
      }
      /// `window` with Chromium's bubble over it, light and dark.
      @MainActor func shots(_ name: String, _ window: NSWindow) async {
        for dark in [false, true] {
          app.preferences.colorScheme = dark ? .dark : .light
          app.updatePalette()
          await ctx.sleep(0.5)
          let shot = "\(name)-\(dark ? "dark" : "light")"
          var ids = [CGWindowID(window.windowNumber)]
          if let b = bubble(over: window) { ids.insert(CGWindowID(b.windowNumber), at: 0) }
          if let image = E2ECapture.windowsImage(ids), let png = E2ECapture.pngData(image) {
            ctx.attach(png, name: shot + ".png", allowedWhenPrivate: E2EPrivacy.keepsCaptures)
          } else {
            ctx.capture(window, shot)
          }
        }
        app.preferences.colorScheme = .light
        app.updatePalette()
      }
      /// A button-mode sign-in on `page`.
      @MainActor func ask(_ page: any BrowserHandle) async throws {
        _ = try await ctx.waitForJS(page, "typeof runFedCm === 'function' && document.readyState === 'complete'", timeout: 15)
        _ = try await page.evaluateJavaScript("runFedCm('active', 'required'); true", userGesture: true)
      }
      /// "Continue as …" in the bubble, clicked as a person does, then the site has its token. The button is found
      /// in the bubble's views accessibility elements (`E2EAXDump`'s walk doesn't reach into Chromium's widget).
      @MainActor func signIn(_ b: NSWindow, _ page: any BrowserHandle) async throws {
        func find(_ element: Any, depth: Int) -> (NSRect, String)? {
          guard depth < 30 else { return nil }
          let role: NSAccessibility.Role?, title: String?, frame: NSRect, children: [Any]
          if let v = element as? NSView {
            (role, title, frame, children) = (v.accessibilityRole(), v.accessibilityLabel() ?? v.accessibilityTitle(),
                                              v.accessibilityFrame(), v.accessibilityChildren() ?? [])
          } else if let e = element as? NSAccessibilityElement {
            (role, title, frame, children) = (e.accessibilityRole(), e.accessibilityLabel() ?? e.accessibilityTitle(),
                                              e.accessibilityFrame(), e.accessibilityChildren() ?? [])
          } else {
            return nil
          }
          if role == .button, let title, title.hasPrefix("Continue as") { return (frame, title) }
          for child in children {
            if let found = find(child, depth: depth + 1) { return found }
          }
          return nil
        }
        // Chromium ignores clicks on a dialog for a double-click interval after it shows (`InputEventActivationProtector`,
        // against a double-click meant for the page): a person's click comes later than that.
        await ctx.sleep(NSEvent.doubleClickInterval + 0.15)
        // The button's accessibility frame can still be where the bubble was before it moved (the window narrowed under
        // it): a person clicks the button where it's drawn, inside the bubble, so the frame is read until it's there.
        var found: (NSRect, String)?, reads = 0
        _ = await ctx.poll(timeout: 2, interval: 0.05) {
          found = b.contentView.flatMap { find($0, depth: 0) }
          reads += 1
          return found.map { b.frame.contains(NSPoint(x: $0.0.midX, y: $0.0.midY)) } ?? false
        }
        ctx.expect(found != nil, "the bubble has its Continue as button", "\(b.frame)")
        if let (button, _) = found {
          if reads > 1 { ctx.log("the button's frame inside the bubble after \(reads) reads") }
          ctx.expect(b.frame.contains(NSPoint(x: button.midX, y: button.midY)), "the button inside the bubble", "button \(button) bubble \(b.frame)")
        }
        guard let (button, title) = found else { return }
        ctx.log("clicking \"\(title)\" at \(button)")
        await E2EInput.click(at: b.convertPoint(fromScreen: NSPoint(x: button.midX, y: button.midY)), in: b)
        let signedIn = await ctx.poll(timeout: 10, interval: 0.2) { (await result(page)).hasPrefix("\"token:") }
        let answer = await result(page)
        ctx.expect(signedIn, "the site signed in", answer)
      }

      // The side page at the side pane's usual width (a 400 pt pane, a page about 390 pt: narrower than the bubble and its
      // 40 pt margin, where Chromium hides it).
      _ = await fixtures.get("/fedcm/__mode", ["reset": "1", "error": "0", "loginDelay": "300"])
      // Signed in at the IdP first, on its own page, top level (its Set-Login header sets the browser's sign-in status):
      // the chooser then comes at once, with no pop-up card to grow the side pane for.
      let idpPage = try await shown("idp")
      idpPage.load(URL(string: idp + "/fedcm/signin")!)
      _ = try await ctx.waitForJS(idpPage, "document.readyState === 'complete' && location.pathname === '/fedcm/signin'", timeout: 10)
      var page = try await shown("site")
      _ = try await ctx.waitForJS(page, "typeof runFedCm === 'function' && document.readyState === 'complete'", timeout: 15)
      env.run(.sendToSideView)
      try await ctx.waitUntil("the site in the side pane", timeout: 5) { ctx.tab(d, t["site"])?.area == .side }
      let otherTab = try ctx.unwrap(UUID(uuidString: t["other"]).flatMap(app.library.tab(withID:)), "the other page")
      app.actions.goToTab(otherTab)
      try await ctx.waitUntil("the other page in the main pane", timeout: 5) { app.currentWorkspace?.primaryTab === otherTab }
      app.rightPanel.dragDivider(to: RightPanelState.initialWidth)
      app.rightPanel.endDividerDrag()
      try await ctx.waitUntil("the side page at the pane's usual width", timeout: 5) { page.view.bounds.width < 375 + 40 }
      try await ask(page)
      guard narrowPages else {
        let showed = await ctx.poll(timeout: 5, interval: 0.1) { bubble(over: w) != nil }
        ctx.log("engine without patch 0059: chooser on screen in the \(Int(page.view.bounds.width)) pt side page: \(showed)")
        await shots("fedcm-narrow-side-page", w)
        // And in a 300 pt pane: the same, nothing on screen (what this engine shows, beside the shots of one with 0059).
        page.load(site)
        app.rightPanel.dragDivider(to: 300)
        app.rightPanel.endDividerDrag()
        try await ctx.waitUntil("the side page at 300", timeout: 5) { page.view.bounds.width < 370 }
        try await ask(page)
        let showedNarrower = await ctx.poll(timeout: 5, interval: 0.1) { bubble(over: w) != nil }
        ctx.log("engine without patch 0059: chooser on screen in the \(Int(page.view.bounds.width)) pt side page: \(showedNarrower)")
        await shots("fedcm-narrow-side-page-300", w)
        page.load(site)
        try ctx.skip("the engine has no patch 0059 (the chooser hides in a page narrower than it)")
      }
      try await ctx.waitUntil("the bubble over the side page", timeout: 10) { bubble(over: w) != nil }
      var b = try ctx.unwrap(bubble(over: w), "the bubble")
      var pageFrame = try onScreen(page)
      ctx.expect(b.frame.width >= 370, "the bubble keeps its whole width", "\(b.frame)")
      ctx.expect(b.frame.minX >= pageFrame.minX - 2 && b.frame.maxX <= pageFrame.maxX + 2 && b.frame.maxY <= pageFrame.maxY,
                 "whole, inside the side page, at its top", "bubble \(b.frame) page \(pageFrame)")
      ctx.expect(app.rightPanel.temporaryWidth == nil && abs(app.rightPanel.width - RightPanelState.initialWidth) <= 1,
                 "the side pane keeps its usual width (the chooser fits whole)", "\(app.rightPanel.width)")
      await shots("fedcm-narrow-side-page", w)
      try await signIn(b, page)

      // A side pane narrower than the bubble: it grows while the chooser waits, to the page width Chromium asks for (the
      // bubble and its 40 pt margin), the chooser whole inside, and goes back to the person's 300 pt once it's gone.
      page.load(site)
      app.rightPanel.dragDivider(to: 300)
      app.rightPanel.endDividerDrag()
      try await ctx.waitUntil("the side page narrower than the bubble", timeout: 5) { page.view.bounds.width < 370 }
      try await ask(page)
      try await ctx.waitUntil("the side pane grows for the chooser", timeout: 5) { app.rightPanel.temporaryWidth != nil }
      try await ctx.waitUntil("the bubble over the grown side page", timeout: 10) {
        bubble(over: w) != nil && page.view.bounds.width >= 375 + 40
      }
      try await ctx.waitUntil("the pane done growing", timeout: 3) { abs(app.rightPanel.width - (app.rightPanel.temporaryWidth ?? 0)) <= 1 }
      b = try ctx.unwrap(bubble(over: w), "the bubble")
      pageFrame = try onScreen(page)
      ctx.log("the grown pane \(app.rightPanel.width) pt, the page \(page.view.bounds.width) pt")
      ctx.expect(b.frame.width >= 370 && b.frame.minX >= pageFrame.minX - 2 && b.frame.maxX <= pageFrame.maxX - 30,
                 "whole, inside the grown page, with Chromium's right margin", "bubble \(b.frame) page \(pageFrame)")
      await shots("fedcm-narrow-side-page-300", w)
      try await signIn(b, page)
      try await ctx.waitUntil("the pane back to the person's 300 pt once the chooser is gone", timeout: 5) {
        app.rightPanel.temporaryWidth == nil && abs(app.rightPanel.width - 300) <= 1
      }

      // The window narrowed while the chooser shows in the grown pane, below what its side share can give: the room is
      // withdrawn and the chooser stays on screen, in the page as it is (over its left edge), and signs in.
      page.load(site)
      try await ask(page)
      try await ctx.waitUntil("the bubble over the grown side page", timeout: 10) {
        bubble(over: w) != nil && page.view.bounds.width >= 375 + 40
      }
      let wideFrame = w.frame
      ctx.onCleanup { w.setFrame(wideFrame, display: true) }
      var narrow = wideFrame
      narrow.size.width = 760
      w.setFrame(narrow, display: true)
      try await ctx.waitUntil("the chooser on screen in the narrowed window", timeout: 10) {
        bubble(over: w) != nil && app.fedcmChooserRoom == nil && page.view.bounds.width < 375
      }
      b = try ctx.unwrap(bubble(over: w), "the bubble")
      pageFrame = try onScreen(page)
      ctx.log("the narrowed window: pane \(app.rightPanel.width) pt, page \(page.view.bounds.width) pt")
      ctx.expect(b.frame.width >= 370 && abs(b.frame.maxX - pageFrame.maxX) <= 2,
                 "whole, its right edge at the page's", "bubble \(b.frame) page \(pageFrame)")
      try await signIn(b, page)
      w.setFrame(wideFrame, display: true)
      try await ctx.waitUntil("the window back, the pane at the person's 300 pt", timeout: 5) {
        app.rightPanel.temporaryWidth == nil && abs(app.rightPanel.width - 300) <= 1
      }

      // The page leaving the side pane while the chooser waits, then coming back: the pane grows for it again.
      page.load(site)
      try await ask(page)
      try await ctx.waitUntil("the bubble over the grown side page", timeout: 10) {
        bubble(over: w) != nil && page.view.bounds.width >= 375 + 40
      }
      env.run(.sendToMainView)
      try await ctx.waitUntil("the site in the main pane, the chooser over it", timeout: 5) {
        ctx.tab(d, t["site"])?.area == .main && app.fedcmChooserRoom == nil && bubble(over: w) != nil
      }
      env.run(.sendToSideView)
      try await ctx.waitUntil("the site back in the side pane", timeout: 5) { ctx.tab(d, t["site"])?.area == .side }
      app.actions.goToTab(otherTab)
      try await ctx.waitUntil("the pane grown for the chooser again", timeout: 10) {
        app.fedcmChooserRoom != nil && bubble(over: w) != nil && page.view.bounds.width >= 375 + 40
      }
      b = try ctx.unwrap(bubble(over: w), "the bubble")
      pageFrame = try onScreen(page)
      ctx.expect(b.frame.minX >= pageFrame.minX - 2 && b.frame.maxX <= pageFrame.maxX - 30,
                 "whole, inside the grown page again", "bubble \(b.frame) page \(pageFrame)")
      try await signIn(b, page)
      try await ctx.waitUntil("the pane back to the person's 300 pt", timeout: 5) {
        app.rightPanel.temporaryWidth == nil && abs(app.rightPanel.width - 300) <= 1
      }

      // The divider dragged while the pane grows for the chooser: the person's width stands, and the chooser shows at once
      // in the page as it is (narrower than the bubble: over the page's left edge, its right edge at the page's).
      page.load(site)
      try await ask(page)
      try await ctx.waitUntil("the side pane grows for the chooser", timeout: 5) { app.rightPanel.temporaryWidth != nil }
      app.rightPanel.dragDivider(to: 320)
      app.rightPanel.endDividerDrag()
      try await ctx.waitUntil("the bubble at the person's width", timeout: 10) {
        guard let shown = bubble(over: w), let frame = try? onScreen(page) else { return false }
        // The page settled at the person's width (its view follows the panel's spring), the bubble placed for it.
        return app.rightPanel.temporaryWidth == nil && abs(app.rightPanel.width - 320) <= 1 && page.view.bounds.width < 370
          && abs(shown.frame.maxX - frame.maxX) <= 2
      }
      b = try ctx.unwrap(bubble(over: w), "the bubble")
      pageFrame = try onScreen(page)
      ctx.expect(b.frame.width >= 370 && abs(b.frame.maxX - pageFrame.maxX) <= 2,
                 "whole, its right edge at the page's", "bubble \(b.frame) page \(pageFrame)")
      try await signIn(b, page)
      ctx.expect(abs(app.rightPanel.width - 320) <= 1, "the person's width stands after the chooser", "\(app.rightPanel.width)")
      app.rightPanel.dragDivider(to: savedPanel)
      app.rightPanel.endDividerDrag()

      // A mini-window at its smallest (400 pt wide).
      page.load(site)
      env.run(.sendToMainView)
      try await ctx.waitUntil("the site back in the main pane", timeout: 5) { ctx.tab(d, t["site"])?.area == .main }
      if app.effects.isSplitScreenOpen { app.effects.setSplitScreen(open: false) }
      app.effects.openMiniWindows(for: [tab])
      try await ctx.waitUntil("its mini-window", timeout: 5) { app.services.miniWindows.window(for: tab.id) != nil }
      let mini = try ctx.unwrap(app.services.miniWindows.window(for: tab.id), "the mini-window")
      var frame = mini.frame
      frame.size.width = Metrics.miniWindowMin.width
      mini.setFrame(frame, display: true)
      page = try ctx.unwrap(d.e2eBrowser(tabID: t["site"]), "the site in its mini-window")
      try await ctx.waitUntil("the mini-window at its smallest", timeout: 5) { page.view.bounds.width < 375 + 40 && page.view.window === mini }
      try await ask(page)
      try await ctx.waitUntil("the bubble over the mini-window", timeout: 10) { bubble(over: mini) != nil }
      b = try ctx.unwrap(bubble(over: mini), "the bubble")
      pageFrame = try onScreen(page)
      ctx.expect(b.frame.width >= 370 && b.frame.maxX <= pageFrame.maxX + 2 && b.frame.minX >= mini.frame.minX - 2,
                 "whole, inside the mini-window", "bubble \(b.frame) page \(pageFrame) window \(mini.frame)")
      await shots("fedcm-narrow-mini-window", mini)
      try await signIn(b, page)
    }
  }

  /// Pixels that are near white inside the rows mostly the fixture IdP's blue (#1a73e8): the Continue button's label.
  static func whitePixelsOnBlue(_ image: CGImage) -> Int {
    let width = image.width, height = image.height
    var data = [UInt8](repeating: 0, count: width * height * 4)
    guard let context = CGContext(data: &data, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return 0 }
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    func isBlue(_ i: Int) -> Bool { data[i] < 90 && data[i + 1] > 80 && data[i + 1] < 160 && data[i + 2] > 190 }
    func isWhite(_ i: Int) -> Bool { data[i] > 215 && data[i + 1] > 215 && data[i + 2] > 215 }
    var white = 0
    for y in 0..<height {
      let row = y * width * 4
      let blue = (0..<width).filter { isBlue(row + $0 * 4) }
      guard blue.count > width / 3, let first = blue.first, let last = blue.last else { continue }
      white += (first...last).filter { isWhite(row + $0 * 4) }.count
    }
    return white
  }
}
