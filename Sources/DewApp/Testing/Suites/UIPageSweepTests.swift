#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

/// Using a web page, against the real engine: ⌘+ zoom stays with its site, a site's question goes with the document
/// that asked, and Print prints a Peek.
extension UISuites {
  func addPageSweepTests(_ s: E2ESuite) {
    let web: Set<E2ERequirement> = [.shellDriver, .fixtures, .realEngine]

    // Chromium remembers ⌘+ / ⌘− per site. The fixtures' 127.0.0.1 and localhost are two sites on one server.
    s.test("page: ⌘+ zoom stays with its site when the page comes from another zoomed site", requires: web) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let home = try ctx.fixture("/nav/a.html")
      let ip = try ctx.unwrap(home.host(), "the fixtures' host"), other = "localhost"
      @MainActor func on(_ host: String, _ path: String) throws -> URL {
        var c = try ctx.unwrap(URLComponents(url: try ctx.fixture(path), resolvingAgainstBaseURL: false), "url")
        c.host = host
        return try ctx.unwrap(c.url, "url")
      }
      let ids = try await ctx.workspace(d, "Zoom per site", tree: [("t", [])], urls: [home])
      let tabID = try ctx.unwrap(ids["t"], "tab")
      try await ctx.clickRow(d, w, tabID)
      let b = try await ctx.readyBrowser(d, w, tabID)
      let tab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: tabID), "tab id")), "tab")
      let cmdPlus = Foundation.log(1.1) / Foundation.log(1.2)
      @MainActor func go(_ url: URL) async throws {
        b.load(url)
        let host = ctx.jsString("\(url.host() ?? ""):\(url.port ?? 0)")
        try await ctx.waitForJS(b, "location.host === \(host) && location.pathname === \(ctx.jsString(url.path)) && window.__ready === true")
        // The page's level is read again once it has loaded.
        try await ctx.waitUntil("loaded", timeout: 10) { !b.state.isLoading }
        await ctx.sleep(0.5)
      }
      ctx.onCleanup {
        // Both sites back to 100 % (Chromium keeps them in the test profile).
        for host in [other, ip] {
          guard let url = try? on(host, "/nav/a.html") else { continue }
          b.load(url)
          _ = await ctx.poll(timeout: 5) { b.state.url?.host() == host && !b.state.isLoading }
          app.zoom(tab.id, .reset)
          _ = await ctx.poll(timeout: 2) { abs(b.state.zoomLevel) < 0.01 }
        }
      }

      try await go(try on(other, "/nav/b.html"))
      app.zoom(tab.id, .zoomIn)
      try await ctx.waitUntil("\(other) at 110 %", timeout: 5) { abs(b.state.zoomLevel - cmdPlus) < 0.01 }
      try await go(try on(ip, "/nav/c.html"))
      ctx.expect(abs(b.state.zoomLevel) < 0.01, "\(ip), never zoomed, is at 100 %", "level \(b.state.zoomLevel)")
      app.zoom(tab.id, .zoomIn)
      try await ctx.waitUntil("\(ip) at 110 %", timeout: 5) { abs(b.state.zoomLevel - cmdPlus) < 0.01 }
      // Back on the first site from a zoomed one: its own 110 % (the last site's level set it to 100 %).
      try await go(try on(other, "/nav/a.html"))
      ctx.expect(abs(b.state.zoomLevel - cmdPlus) < 0.01, "\(other) is still at its 110 %", "level \(b.state.zoomLevel)")
    }

    // In front: the fit's renderer script measures only a page that is shown (`document.hidden` false), and a
    // background run's hidden desktop gives its first sample none, after which it doesn't observe the page.
    s.test("page width fit: temporary root zoom keeps the right edge and the other tab's actual size",
           requires: web.union([.foreground])) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let before = app.preferences.automaticPageWidthFit
      let autoHide = app.preferences.enableAutoHideTopBar
      ctx.onCleanup {
        env.modals.dismiss()
        app.setBoolPreference(.automaticPageWidthFit, before)
        app.setBoolPreference(.enableAutoHideTopbar, autoHide)
      }
      app.setBoolPreference(.automaticPageWidthFit, false)
      app.setBoolPreference(.enableAutoHideTopbar, false)

      let firstURL = try ctx.fixture("/nav/a.html")
      let otherURL = try ctx.fixture("/nav/b.html")
      let ids = try await ctx.workspace(d, "Page width fit", tree: [("first", []), ("other", [])], urls: [firstURL, otherURL])
      await d.e2eSelectTab(id: ids["other"])
      let other = try await ctx.readyBrowser(d, w, ids["other"])
      guard other.supportsPageWidthFit else { try ctx.skip("needs the page-width-fit CEF export") }
      let otherScale = try await ctx.js(other, "devicePixelRatio").double

      await d.e2eSelectTab(id: ids["first"])
      let page = try await ctx.readyBrowser(d, w, ids["first"])
      let normalScale = try ctx.unwrap(try await ctx.js(page, "devicePixelRatio").double, "actual-size scale")
      let pan = "document.scrollingElement.scrollWidth - document.scrollingElement.clientWidth"
      try await ctx.waitUntil("the page is ready for fit", timeout: 5) { page.canFitPageWidth }
      _ = try await ctx.js(page, """
        (() => {
          document.head.querySelector('link[rel=stylesheet]')?.remove();
          document.documentElement.style.cssText = 'margin:0;padding:0;overflow-x:auto';
          document.body.style.cssText = 'margin:0;padding:0;color:#14202a;background:#eaf1f5;font:18px system-ui';
          document.body.innerHTML = `
            <main style="box-sizing:border-box;padding:32px">
              <button id="edge" style="float:right">Right edge</button>
              <h1>Page width fit</h1>
              <p>This document is 28 pixels wider than the pane at Actual Size.</p>
              <div id="inner" style="width:240px;overflow:auto;background:white">
                <div style="width:560px">A wider strip inside the page can still pan sideways →</div>
              </div>
              <div style="height:110vh"></div>
            </main>`;
          document.querySelector('main').style.paddingRight = '0';
          return true;
        })()
        """)
      let startWidth = """
        (() => {
          const root = document.scrollingElement, main = document.querySelector('main');
          main.style.width = (root.clientWidth + 28) + 'px';
          return \(pan);
        })()
        """
      let baseline = try await ctx.js(page, startWidth).double
      ctx.expectEqual(baseline, 28, "the fixture creates 28 CSS px of root pan")
      ctx.log("fixture root width and scroll width: \(try await ctx.js(page, "[document.scrollingElement.clientWidth, document.scrollingElement.scrollWidth]"))")
      if w.backingScaleFactor == 2 { ctx.capture(w, "page-width-fit-actual-size") }

      // A site modal can hold a root scroll lock well after initial layout.
      _ = try await ctx.js(page, "document.documentElement.style.overflowX = 'hidden'")
      app.setBoolPreference(.automaticPageWidthFit, true)
      // Settings › Pages & Links › Pages (it was in Websites).
      env.modals.present(.accountPreferences(.pagesAndLinks))
      try await ctx.waitUntil("the fit switch is visible in Settings", timeout: 5) {
        E2EViewFrames.frame("preferences.toggle.Fit pages that are slightly too wide", in: w) != nil
      }
      if w.backingScaleFactor == 2 { ctx.capture(w, "page-width-fit-setting") }
      env.modals.dismiss()
      await ctx.sleep(4)
      ctx.expectEqual(page.state.pageWidthFitFactor, nil, "the page stays at Actual Size while its root is locked")
      _ = try await ctx.js(page, "document.documentElement.style.overflowX = 'auto'")

      try await ctx.waitUntil("unlocking the root lets the page fit automatically", timeout: 8) { page.state.pageWidthFitFactor != nil }
      ctx.expectEqual(try await ctx.js(page, """
        Object.getOwnPropertyNames(window).filter(name => name.startsWith('__dewPageWidth')).length
        """).double, 0, "fitting does not expose page-width globals in the page's JavaScript world")
      ctx.expectEqual(DewEngineBootstrap.diagnostics(page)["devToolsPersistent"] as? Bool, false,
                      "fitting does not make the page's DevTools session persistent")
      try await ctx.waitUntil("the fixture's JavaScript checks release DevTools while the page is fitted", timeout: 5) {
        DewEngineBootstrap.diagnostics(page)["devToolsAttached"] as? Bool == false
      }
      try await ctx.waitForJS(page, "\(pan) === 0 && devicePixelRatio < \(normalScale)")
      let edges = try await ctx.js(page, """
        (() => {
          const edge = document.querySelector('#edge'), r = edge.getBoundingClientRect();
          const inner = document.querySelector('#inner');
          inner.scrollLeft = 40;
          return { edgeRight: r.right, viewport: innerWidth, innerScroll: inner.scrollLeft,
                   hit: document.elementFromPoint(r.right - 4, r.top + r.height / 2) === edge };
        })()
        """)
      ctx.expect(edges["hit"].bool == true && (edges["edgeRight"].double ?? .infinity) <= (edges["viewport"].double ?? 0) + 1,
                 "the right edge is visible and hit-testable", "\(edges)")
      ctx.expect(abs((edges["innerScroll"].double ?? 0) - 40) < 1, "the inner scroller still pans", "\(edges)")
      ctx.expectEqual(page.state.zoomLevel, 0, "the fit is separate from site zoom")
      ctx.expectEqual(try await ctx.js(other, "devicePixelRatio").double, otherScale,
                      "the same-origin tab already open kept its renderer zoom")
      try await ctx.waitUntil("the fit appears in the title bar", timeout: 5) {
        E2EViewFrames.frame("topbar.button.arrow.left.and.right", in: w) != nil
      }
      if w.backingScaleFactor == 2 { ctx.capture(w, "page-width-fit-fitted") }

      // This same-origin reload would pick up a shared zoom write even if the background tab still had stale pixels.
      let freshURL = try ctx.fixture("/nav/b.html", ["fit": "same-origin"])
      other.load(freshURL)
      try await ctx.waitUntil("the other tab reloaded", timeout: 10) { !other.state.isLoading && other.state.documentURL == freshURL }
      ctx.expectEqual(try await ctx.js(other, "devicePixelRatio").double, otherScale,
                      "a newly committed same-origin document kept Actual Size")

      env.run(.zoomReset)
      try await ctx.waitUntil("Actual Size cleared the fit", timeout: 5) { page.state.pageWidthFitFactor == nil }
      try await ctx.waitForJS(page, "\(pan) === 28 && devicePixelRatio === \(normalScale)")
      ctx.expectEqual(page.state.pageWidthFitFactor, nil, "Actual Size keeps automatic fit off for that document")
      ctx.expect(page.canFitPageWidth, "Fit Page Width is still offered after Actual Size")
      env.run(.fitPageWidth)
      try await ctx.waitUntil("Fit Page Width fits that document again", timeout: 5) { page.state.pageWidthFitFactor != nil }
      env.run(.zoomReset)
      try await ctx.waitUntil("Actual Size cleared the fit again", timeout: 5) { page.state.pageWidthFitFactor == nil }

      page.load(otherURL)
      try await ctx.waitUntil("another document can fit again", timeout: 10) {
        page.state.documentURL == otherURL && page.canFitPageWidth
      }
      try await ctx.waitForJS(page, "devicePixelRatio === \(normalScale)")
      ctx.expectEqual(page.state.pageWidthFitFactor, nil, "fit from the prior document is gone")
      ctx.expectEqual(DewEngineBootstrap.diagnostics(page)["pageWidthFitObserving"] as? Bool, false,
                      "the new, clean document has no active width observer")

      let viewport = try ctx.unwrap(try await ctx.js(page, "innerWidth").double, "fixture viewport")
      let frame = w.frame
      let shrink: CGFloat = 120
      let breakpoint = (viewport + (viewport - Double(shrink)) / 0.95) / 2
      ctx.onCleanup { w.setFrame(frame, display: true) }
      app.setBoolPreference(.automaticPageWidthFit, false)
      _ = try await ctx.js(page, """
        (() => {
          document.documentElement.style.cssText = 'margin:0;overflow-x:auto';
          document.body.style.cssText = 'margin:0';
          document.body.innerHTML = '<div id="responsive-edge"></div>';
          const edge = document.querySelector('#responsive-edge');
          edge.style.cssText = 'position:absolute;left:0;top:0;height:16px;--wide:\(viewport + 70)px';
          document.head.insertAdjacentHTML('beforeend', `
            <style>
              #responsive-edge { width:var(--wide) }
              @media (max-width:\(breakpoint)px) {
                #responsive-edge { width:\(viewport - Double(shrink) + 40)px }
              }
            </style>
          `);
          return true;
        })()
        """)
      try await ctx.waitForJS(page, "\(pan) === 70 && devicePixelRatio === \(normalScale)")
      app.setBoolPreference(.automaticPageWidthFit, true)
      await ctx.sleep(4)
      ctx.expectEqual(page.state.pageWidthFitFactor, nil, "large overflow is left at Actual Size")
      _ = try await ctx.js(page, """
        (() => {
          const spinner = document.body.appendChild(document.createElement('div'));
          requestAnimationFrame(function tick(time) {
            spinner.style.transform = 'rotate(' + time + 'deg)';
            requestAnimationFrame(tick);
          });
        })()
        """)
      _ = try await ctx.js(page, "document.querySelector('#responsive-edge').style.setProperty('--wide', '\(viewport + 20)px')")
      try await ctx.waitUntil("late overflow that shrinks into the fit band during animation is fitted", timeout: 5) {
        page.state.pageWidthFitFactor != nil
      }
      let wideFit = page.state.pageWidthFitFactor
      try await ctx.waitForJS(page, "\(pan) === 0 && devicePixelRatio < \(normalScale)")
      w.setFrame(NSRect(x: frame.minX, y: frame.minY, width: frame.width - shrink, height: frame.height), display: true)
      try await ctx.waitUntil("a narrower breakpoint gets its own fit", timeout: 5) {
        guard let wideFit, let narrowFit = page.state.pageWidthFitFactor else { return false }
        return narrowFit < wideFit
      }
      try await ctx.waitForJS(page, "innerWidth < \(breakpoint) && \(pan) === 0 && devicePixelRatio < \(normalScale)")

      w.setFrame(frame, display: true)
      let fluidURL = try ctx.fixture("/nav/b.html", ["fit": "fluid-breakpoint"])
      app.setBoolPreference(.automaticPageWidthFit, false)
      page.load(fluidURL)
      try await ctx.waitUntil("the next document is ready at Actual Size", timeout: 5) {
        page.state.documentURL == fluidURL && page.canFitPageWidth
      }
      try await ctx.waitForJS(page, "devicePixelRatio === \(normalScale) && \(pan) === 0")
      let pane = try ctx.unwrap(try await ctx.js(page, "innerWidth").double, "actual pane width")
      _ = try await ctx.js(page, """
        (() => {
          document.body.style.margin = '0';
          document.body.innerHTML = '<div id="fluid-edge"></div>';
          document.head.insertAdjacentHTML('beforeend', `
            <style>
              #fluid-edge { position: absolute; left: 0; width: \(pane + 20)px; height: 16px }
              @media (width < \(pane - 10)px) { #fluid-edge { width: 100% } }
            </style>
          `);
          const idle = window.requestIdleCallback;
          window.requestIdleCallback = function(callback, options) {
            if (callback.name !== 'sample') return idle.call(window, callback, options);
            window.requestIdleCallback = idle;
            // The first stable reading arrives after the browser's one-second deadline.
            return setTimeout(() => {
              window.__fitIdleDidFire = true;
              idle.call(window, callback, options);
            }, 1300);
          };
          return true;
        })()
        """)
      app.setBoolPreference(.automaticPageWidthFit, true)
      try await ctx.waitForJS(page, "window.__fitIdleDidFire === true")
      try await ctx.waitUntil("the late first sample lets the stable fixed layout fit", timeout: 5) { page.state.pageWidthFitFactor != nil }
      w.setFrame(NSRect(x: frame.minX, y: frame.minY, width: frame.width - 40, height: frame.height), display: true)
      try await ctx.waitUntil("the fluid layout drops its fit", timeout: 5) { page.state.pageWidthFitFactor == nil }
      try await ctx.waitForJS(page, "innerWidth < \(pane - 10) && \(pan) === 0 && devicePixelRatio === \(normalScale)")
    }

    // Chromium drops a site's question when its document goes: the card goes with it.
    s.test("page: a site's question goes when its page reloads; Don't allow without Remember asks again", requires: web) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      // A site of its own each run: Chromium keeps a site's answers in the test profile across runs, and other tests answer
      // this page's questions on the fixtures' host.
      var page = try ctx.unwrap(URLComponents(url: try ctx.fixture("/agent/permissions.html"), resolvingAgainstBaseURL: false), "url")
      page.host = "q\(UUID().uuidString.prefix(8).lowercased()).localhost"
      let ids = try await ctx.workspace(d, "Page questions", tree: [("t", [])], urls: [try ctx.unwrap(page.url, "url")])
      let tabID = try ctx.unwrap(ids["t"], "tab")
      try await ctx.clickRow(d, w, tabID)
      let b = try await ctx.readyBrowser(d, w, tabID, fixtureReady: false)
      let tab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: tabID), "tab id")), "tab")
      @MainActor func questions() -> [(ModalPresenter, ModalPresenter.Modal)] {
        ModalCards.allPresenters(app).flatMap { presenter in  // every list: each window's, each page's
          presenter.all.filter { $0.isPermissionPrompt && presenter.asker(of: $0) == tab.id }.map { (presenter, $0) }
        }
      }
      @MainActor func answer(_ decision: PermissionDecision, remember: Bool) throws {
        let (presenter, modal) = try ctx.unwrap(questions().last, "the question")
        guard case .permission(let request, _) = modal else { try ctx.fail("not a permission question: \(modal.id)") }
        request.respond(decision, remember: remember)
        presenter.remove(id: modal.id)
      }
      @MainActor func ask() async throws {
        _ = try await ctx.js(b, "delete __answers.notify, document.getElementById('notify').click(), 1", userGesture: true)
      }
      @MainActor func asked(_ what: String) async throws {
        guard await ctx.poll(timeout: 5, { questions().count == 1 }) else {
          let heard = try? await ctx.js(b, "String(__answers.notify) + ', ' + Notification.permission").string
          try ctx.fail("\(what): \(questions().count) questions; the page heard \(heard ?? "?")")
        }
      }
      @MainActor func reload() async throws {
        // Marks the document going, so the wait reads the reloaded one, not the last.
        _ = try await ctx.js(b, "window.__before = 1")
        app.runtime.reload(tab)
        try await ctx.waitForJS(b, "!window.__before && typeof __answers === 'object' && document.readyState === 'complete'")
      }
      ctx.onCleanup {
        for (presenter, modal) in questions() {
          if case .permission(let r, _) = modal { r.respond(.dismiss, remember: false) }
          presenter.remove(id: modal.id)
        }
      }

      try await ask()
      try await asked("the site asks")
      try await reload()
      try await ctx.waitUntil("the reloaded page's question went", timeout: 3) { questions().isEmpty }
      try await ask()
      try await asked("asked again after the reload")

      // Don't allow, Remember off (as the card opens): nothing kept, the site may ask again.
      try answer(.deny, remember: false)
      try await ctx.waitForJS(b, "__answers.notify !== undefined", timeout: 5)
      try await reload()
      ctx.expectEqual(try await ctx.js(b, "Notification.permission").string, "default", "Don't allow without Remember isn't kept")
      try await ask()
      try await asked("asked again after a Don't allow without Remember")

      // Don't allow with Remember: kept, the site doesn't ask.
      try answer(.deny, remember: true)
      try await ctx.waitForJS(b, "__answers.notify === 'denied'", timeout: 5)
      try await reload()
      ctx.expectEqual(try await ctx.js(b, "Notification.permission").string, "denied", "Don't allow with Remember is kept")
      try await ask()
      try await ctx.waitForJS(b, "__answers.notify === 'denied'", timeout: 5)
      ctx.expect(questions().isEmpty, "not asked again")
    }

    // A Peek's own keys have no ⌘P: File › Print is what prints, and the Peek is the page in front.
    s.test("page: File › Print prints the Peek over a page, not the page under it", requires: web) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let ids = try await ctx.workspace(d, "Print a Peek", tree: [("t", [])], urls: [try ctx.fixture("/popup/links.html")])
      let tabID = try ctx.unwrap(ids["t"], "tab")
      try await ctx.clickRow(d, w, tabID)
      let b = try await ctx.readyBrowser(d, w, tabID, fixtureReady: false)
      let tab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: tabID), "tab id")), "tab")
      let peekLinks = app.preferences.peekPinnedPageLinks
      tab.pinned = true
      tab.pinnedURL = tab.url
      app.preferences.peekPinnedPageLinks = true
      @MainActor func peek() -> (any BrowserHandle)? {
        guard case .popup(let handle, _)? = app.cards.top, app.runtime.isPeek(handle) else { return nil }
        return handle
      }
      ctx.onCleanup {
        if let handle = peek() { app.runtime.closePopup(handle); app.cards.topList.dismissPopup(browserID: handle.id) }
        tab.pinned = false
        app.preferences.peekPinnedPageLinks = peekLinks
      }
      ctx.expect(app.printTarget(tab.id)?.id == b.id, "no Peek: the page")
      _ = try await ctx.js(b, "document.getElementById('blank').click(), 1", userGesture: true)
      try await ctx.waitUntil("a Peek shows", timeout: 6) { peek() != nil }
      let shown = try ctx.unwrap(peek(), "the Peek")
      ctx.expect(app.printTarget(tab.id)?.id == shown.id, "the Peek is printed", "\(String(describing: app.printTarget(tab.id)?.id))")
    }
  }
}
