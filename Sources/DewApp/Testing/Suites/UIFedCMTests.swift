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
      // "Continue as …" drawn as Chrome draws it, white on the IdP's blue (the fixture's branding): before patch 0055 held
      // the bubble painting as active, macOS's inactive-widget rule drew its disabled grey label. Needs a capture of the
      // bubble's window (a run with screen capture); otherwise not checked.
      await ctx.sleep(0.5)
      if let image = E2ECapture.windowsImage([CGWindowID(b.windowNumber)]) {
        let white = Self.whitePixelsOnBlue(image)
        ctx.expect(white >= 20, "the Continue label is drawn enabled (white on the button)", "\(white) white pixels on the button")
      } else {
        ctx.log("no capture of the bubble's window in this run: the Continue label's colour isn't checked")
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
