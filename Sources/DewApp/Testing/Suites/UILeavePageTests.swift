#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

/// A page with unsaved changes asks before it's left, as in Chrome ("Leave site?", its beforeunload): over the page for
/// its own reload or navigation, and for Dew's own actions (Done, a move to other cookies) one question for the pages
/// that ask (Chromium patch 0087). Stay leaves everything as it was. The fixture's page arms its handler on a click.
/// The "(WebKit)" tests do the same on a WebKit page (the fixture's site listed for WebKit, `WebKitRoutingE2ESuites
/// .setUp`): WebKit's own question is Dew's card, and Dew's actions ask through WebKit's close attempt.
extension UISuites {
  func addLeavePageTests(_ s: E2ESuite) {
    for webKit in [false, true] {
      let engine = webKit ? " (WebKit)" : "", shots = webKit ? "leave-page-webkit" : "leave-page"
      // A WebKit page takes the person's click only in a key window (Dew's own scripts don't count): in front.
      let web: Set<E2ERequirement> = webKit ? [.shellDriver, .foreground, .fixtures, .realEngine] : [.shellDriver, .fixtures, .realEngine]
      s.test("leave page: a reload of a page with unsaved changes asks over the page; Stay keeps it, Reload reloads\(engine)",
             requires: web) { ctx in
        let (d, w) = try await ctx.shell()
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        Self.lightForCaptures(ctx)
        if webKit { _ = try await WebKitRoutingE2ESuites.setUp(ctx, on: true) }
        let t = try await ctx.workspace(d, "Leave page reload", tree: [("docs", [])], urls: [try ctx.fixture("/dialogs/", ["n": "docs"])])
        let page = try await Self.shown(ctx, app, d, w, t["docs"], webKit: webKit)
        let tab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: t["docs"]), "its id")), "the page")
        ctx.onCleanup { app.cards.dismissAllInWindow() }
        try await Self.arm(ctx, page, in: w)
        let questions = PageCards.presenter(for: tab.id)
        @MainActor func asked() -> (any JSDialogRequest)? {
          if case .jsDialog(let request, _)? = questions.current, request.kind == .beforeUnload { return request }
          return nil
        }

        try await ctx.step("asked over the page; Stay keeps it as it was") {
          app.runtime.reload(tab)
          try await ctx.waitUntil("its question shows over the page", timeout: 6) { asked() != nil }
          ctx.expect(asked()?.isReload == true, "asked for a reload")
          ctx.expect(app.modals.all.isEmpty, "nothing in the window's own list")
          await ctx.sleep(0.4)   // the fade-in
          ctx.capture(w, "\(shots)-reload-card")
          try await Self.press("Stay", in: w, ctx)
          try await ctx.waitUntil("answered", timeout: 3) { asked() == nil }
          await ctx.sleep(0.5)
          try await ctx.waitForJS(page, "window.__result.beforeunloadArmed === true", timeout: 3)
        }

        try await ctx.step("Reload reloads it") {
          app.runtime.reload(tab)
          try await ctx.waitUntil("asked again", timeout: 6) { asked() != nil }
          try await Self.press("Reload", in: w, ctx)
          try await ctx.waitForJS(page, "window.__ready === true && !(window.__result && window.__result.beforeunloadArmed)", timeout: 10)
        }
      }

      s.test("leave page: in a mini-window, a reload of a page with unsaved changes asks over its page there\(engine)",
             requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
        let (d, _) = try await ctx.shell()
        Self.lightForCaptures(ctx)
        if webKit { _ = try await WebKitRoutingE2ESuites.setUp(ctx, on: true) }
        let (app, tab, mini) = try await ctx.externalMiniWindow(d, "/dialogs/index.html")
        ctx.guardWindow = mini
        let page = try ctx.unwrap(d.e2eBrowser(tabID: tab.id.uuidString), "page browser")
        ctx.expectEqual(page.pageEngine, webKit ? .webkit : .chromium, "the page's engine")
        try await ctx.waitForJS(page, "window.__ready === true", timeout: 15)
        if webKit { try await ctx.waitUntil("the WebKit page shows", timeout: 15) { !page.state.awaitsFirstDraw } }
        try await Self.arm(ctx, page, in: mini)
        let questions = PageCards.presenter(for: tab.id)
        app.runtime.reload(tab)
        try await ctx.waitUntil("its question shows in the mini-window", timeout: 6) {
          if case .jsDialog(let request, _)? = questions.current { return request.kind == .beforeUnload }
          return false
        }
        ctx.expect(app.modals.all.isEmpty, "nothing is asked in the main window")
        await ctx.sleep(0.4)
        ctx.capture(mini, "\(shots)-mini-window-card")
        try await Self.press("Stay", in: mini, ctx)
        try await ctx.waitUntil("answered", timeout: 3) { questions.current == nil }
      }
    }

    s.test("leave page: Back on a page opened from another, whose first page moved on by itself, asks before it closes the page for its opener; Stay keeps it, Close goes back to the opener, and Undo brings the page back",
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Leave page back", tree: [("links", [])], urls: [try ctx.fixture("/nav/a.html")])
      let opener = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: t["links"]), "its id")), "the page")
      _ = try await Self.shown(ctx, app, d, w, t["links"], webKit: false)
      ctx.onCleanup { app.cards.dismissAllInWindow() }
      // Its first page moves on by a script, with no click: Chromium skips that entry on Back, so the page has nothing of
      // its own to go back to, and Back closes it for its opener, as for a page with no history.
      let moves = try ctx.fixture("/back/moves", ["to": "/dialogs/index.html"])
      let tab = try ctx.unwrap(app.actions.createTab(in: opener.workspace, url: moves, switchToTab: true, parent: opener), "a page opened from it")
      tab.liveState.opener = opener  // as a link opened in a new page sets it (`TabRuntime`)
      try await ctx.waitUntil("it moved on by itself", timeout: 15) {
        app.runtime.browser(for: tab)?.state.url?.path == "/dialogs/index.html" && app.runtime.browser(for: tab)?.state.isLoading == false
      }
      let page = try ctx.unwrap(app.runtime.browser(for: tab), "its page")
      try await ctx.waitForJS(page, "window.__ready === true", timeout: 10)
      try await Self.arm(ctx, page, in: w)
      let questions = PageCards.presenter(for: tab.id)
      @MainActor func asked() -> Bool {
        if case .confirmation(let request)? = questions.current, request.title == "Close this page?" { return true }
        return false
      }

      try await ctx.step("asked over the page; Stay keeps it") {
        app.runtime.goBack(tab)
        try await ctx.waitUntil("its question shows over the page", timeout: 8) { asked() }
        try await Self.press("Stay", in: w, ctx)
        try await ctx.waitUntil("answered", timeout: 3) { !asked() }
        await ctx.sleep(0.5)
        ctx.expect(!tab.liveState.pendingDeletion && tab.workspace != nil, "it stays")
        ctx.expectEqual(app.mainPaneTab?.id, tab.id, "it's still the page in front")
        try await ctx.waitForJS(page, "window.__result.beforeunloadArmed === true", timeout: 3)
      }

      try await ctx.step("Close goes back to the opener; Undo brings the page back") {
        app.runtime.goBack(tab)
        try await ctx.waitUntil("asked again", timeout: 8) { asked() }
        try await Self.press("Close", in: w, ctx)
        try await ctx.waitUntil("it closed for its opener", timeout: 5) { tab.workspace == nil || tab.liveState.pendingDeletion }
        ctx.expectEqual(app.mainPaneTab?.id, opener.id, "its opener is the page in front")
        app.undo()
        try await ctx.waitUntil("Undo brought it back", timeout: 5) {
          opener.workspace?.tabs.contains { $0.url?.path == "/dialogs/index.html" && !$0.liveState.pendingDeletion } == true
        }
      }
    }

    s.test("leave page: on a WebKit page, another address asks Leave this page? over it; Stay keeps it, Leave goes; untouched, nothing asks",
           requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
      Self.lightForCaptures(ctx)
      let t = try await ctx.workspace(d, "Leave page WebKit", tree: [("docs", [])], urls: [try ctx.fixture("/dialogs/", ["n": "docs"])])
      let page = try await Self.shown(ctx, app, d, w, t["docs"], webKit: true)
      let tab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: t["docs"]), "its id")), "the page")
      ctx.onCleanup { app.cards.dismissAllInWindow() }
      let questions = PageCards.presenter(for: tab.id)
      @MainActor func asked() -> (any JSDialogRequest)? {
        if case .jsDialog(let request, _)? = questions.current, request.kind == .beforeUnload { return request }
        return nil
      }
      let other = try ctx.fixture("/nav/a.html")

      try await ctx.step("armed by a script of Dew's, before the person's click: its reload asks nothing, as in Chrome") {
        _ = try await ctx.js(page, "(document.getElementById('beforeunload').click(), true)", userGesture: true)
        try await ctx.waitForJS(page, "window.__result.beforeunloadArmed === true", timeout: 5)
        app.runtime.reload(tab)
        var seen = false
        let reloaded = "window.__ready === true && !(window.__result && window.__result.beforeunloadArmed)"
        for _ in 0..<100 {
          if asked() != nil { seen = true; break }
          if (try? await ctx.js(page, reloaded))?.bool == true { break }
          await ctx.sleep(0.1)
        }
        ctx.expect(!seen, "nothing asked")
        try await ctx.waitForJS(page, reloaded, timeout: 10)
        try await ctx.waitUntil("the WebKit page shows", timeout: 15) { !page.state.awaitsFirstDraw }
      }

      try await ctx.step("asked over the page; Stay keeps it where it is") {
        try await Self.arm(ctx, page, in: w)
        app.runtime.navigate(tab, to: other)
        try await ctx.waitUntil("its question shows over the page", timeout: 6) { asked() != nil }
        ctx.expect(asked()?.isReload == false, "asked for leaving, not a reload")
        ctx.expect(app.modals.all.isEmpty, "nothing in the window's own list")
        await ctx.sleep(0.4)   // the fade-in
        ctx.capture(w, "leave-page-webkit-leave-card")
        try await Self.press("Stay", in: w, ctx)
        try await ctx.waitUntil("answered", timeout: 3) { asked() == nil }
        await ctx.sleep(0.5)
        try await ctx.waitForJS(page, "window.__result.beforeunloadArmed === true", timeout: 3)
      }

      try await ctx.step("Leave goes") {
        app.runtime.navigate(tab, to: other)
        try await ctx.waitUntil("asked again", timeout: 6) { asked() != nil }
        try await Self.press("Leave", in: w, ctx)
        try await ctx.waitUntil("it went", timeout: 10) { page.state.url?.path == other.path && !page.state.isLoading }
      }
    }

    s.test("leave page: Done on a WebKit page with unsaved changes asks over the page; Stay keeps it; others close at once; Close closes it",
           requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
      Self.lightForCaptures(ctx)
      let t = try await ctx.workspace(d, "Leave page WebKit done", tree: [("docs", []), ("clicked", []), ("untouched", [])],
                                      urls: [try ctx.fixture("/dialogs/", ["n": "docs"]), try ctx.fixture("/dialogs/", ["n": "clicked"]),
                                             try ctx.fixture("/dialogs/", ["n": "untouched"])])
      @MainActor func tab(_ name: String) throws -> BrowserTab {
        try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: t[name]), "its id")), name)
      }
      // A handler armed by a script of Dew's on a page the person never clicked; a click (while it shows) on a page with
      // none; the person's click arming the last.
      let untouched = try await Self.shown(ctx, app, d, w, t["untouched"], webKit: true)
      _ = try await ctx.js(untouched, "(document.getElementById('beforeunload').click(), true)", userGesture: true)
      try await ctx.waitForJS(untouched, "window.__result.beforeunloadArmed === true", timeout: 5)
      let clicked = try await Self.shown(ctx, app, d, w, t["clicked"], webKit: true)
      try await clickInPage(ctx, clicked, w, point: "({x: 5, y: 5})")
      try await ctx.waitUntil("a clicked WebKit page may ask", timeout: 3) { clicked.mayAskBeforeLeaving }
      let page = try await Self.shown(ctx, app, d, w, t["docs"], webKit: true)
      let docs = try tab("docs")
      try await Self.arm(ctx, page, in: w)
      ctx.onCleanup { app.cards.dismissAllInWindow() }
      let questions = PageCards.presenter(for: docs.id)
      @MainActor func asked() -> ConfirmationRequest? {
        if case .confirmation(let request)? = questions.current, request.title == "Close this page?" { return request }
        return nil
      }
      @MainActor func ownQuestion() -> Bool {
        if case .jsDialog(let request, _)? = questions.current, request.kind == .beforeUnload { return true }
        return false
      }
      @MainActor func anyQuestion() -> Bool { asked() != nil || app.modals.current != nil }

      try await ctx.step("asked over the page; Stay keeps it, and right after Stay it asks again") {
        app.markDoneByPointer([docs])
        try await ctx.waitUntil("its question shows over the page", timeout: 8) { asked() != nil }
        await ctx.sleep(0.4)
        ctx.capture(w, "leave-page-webkit-done-card")
        try await Self.press("Stay", in: w, ctx)
        try await ctx.waitUntil("answered", timeout: 3) { asked() == nil }
        ctx.expect(!docs.liveState.pendingDeletion && docs.workspace != nil, "it stays")
        // At once: WebKit's answer to the last attempt may still be on its way.
        app.markDoneByPointer([docs])
        try await ctx.waitUntil("asked again", timeout: 8) { asked() != nil }
        try await Self.press("Stay", in: w, ctx)
        try await ctx.waitUntil("answered", timeout: 3) { asked() == nil }
        ctx.expect(!docs.liveState.pendingDeletion && docs.workspace != nil, "it stays")
        try await ctx.waitForJS(page, "window.__result.beforeunloadArmed === true", timeout: 3)
      }

      try await ctx.step("Done while the page's own question shows: it stays, and asks once that one is answered") {
        app.runtime.navigate(docs, to: try ctx.fixture("/nav/a.html"))
        try await ctx.waitUntil("its own question shows", timeout: 6) { ownQuestion() }
        app.markDoneByPointer([docs])
        await ctx.sleep(0.5)   // well past WebKit's close attempt's limit
        ctx.expect(!docs.liveState.pendingDeletion && docs.workspace != nil, "it stays under its own question")
        try await Self.press("Stay", in: w, ctx)
        try await ctx.waitUntil("Done's question shows", timeout: 2) { asked() != nil }
        try await Self.press("Stay", in: w, ctx)
        try await ctx.waitUntil("answered", timeout: 3) { asked() == nil }
        ctx.expect(!docs.liveState.pendingDeletion && docs.workspace != nil, "it stays")
        try await ctx.waitForJS(page, "window.__result.beforeunloadArmed === true", timeout: 3)
      }

      try await ctx.step("pages with nothing to ask close at once: one never clicked, one clicked without a handler") {
        let others = [try tab("untouched"), try tab("clicked")]
        app.markDoneByPointer(others)
        try await ctx.waitUntil("closed", timeout: 5) { others.allSatisfy(\.liveState.pendingDeletion) }
        ctx.expect(!anyQuestion(), "nothing asked")
      }

      try await ctx.step("Close closes it") {
        app.markDoneByPointer([docs])
        try await ctx.waitUntil("asked again", timeout: 8) { asked() != nil }
        try await Self.press("Close", in: w, ctx)
        try await ctx.waitUntil("closed", timeout: 5) { docs.liveState.pendingDeletion }
      }
    }

    s.test("leave page: Done on several pages with unsaved changes asks once, in the window; Stay keeps them, Close closes them",
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      Self.lightForCaptures(ctx)
      let t = try await ctx.workspace(d, "Leave page done", tree: [("docs", []), ("mail", []), ("plain", [])],
                                      urls: [try ctx.fixture("/dialogs/", ["n": "docs"]), try ctx.fixture("/dialogs/", ["n": "mail"]),
                                             try ctx.fixture("/tab", ["n": "plain"])])
      var tabs: [BrowserTab] = []
      for name in ["docs", "mail"] {
        try await ctx.clickRow(d, w, t[name])
        try await Self.arm(ctx, try await ctx.readyBrowser(d, w, t[name]), in: w)
        tabs.append(try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: t[name]), "its id")), name))
      }
      let plain = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: t["plain"]), "its id")), "plain")
      try await Self.needsPatch(ctx, app, tabs[0])
      ctx.onCleanup { app.cards.dismissAllInWindow() }
      @MainActor func asked() -> ConfirmationRequest? {
        if case .confirmation(let request)? = app.modals.current, request.title == "Close these pages?" { return request }
        return nil
      }

      try await ctx.step("one question names them; Stay closes none") {
        app.markDoneByPointer(tabs + [plain])
        try await ctx.waitUntil("one question in the window", timeout: 8) { asked() != nil }
        ctx.expectEqual(asked()?.items.count, 2, "it lists the pages that asked")
        await ctx.sleep(0.4)
        ctx.capture(w, "leave-page-several-pages")
        try await Self.press("Stay", in: w, ctx)
        try await ctx.waitUntil("answered", timeout: 3) { asked() == nil }
        for tab in tabs + [plain] { ctx.expect(!tab.liveState.pendingDeletion && tab.workspace != nil, "\(tab.title ?? "page") stays") }
      }

      try await ctx.step("Close closes them all") {
        app.markDoneByPointer(tabs + [plain])
        do {
          try await ctx.waitUntil("asked again", timeout: 8) { asked() != nil }
        } catch {
          // What was asked instead, if anything: the window's question, each page's own, whether the pages went.
          @MainActor func shown(_ modal: ModalPresenter.Modal?) -> String {
            switch modal {
            case .confirmation(let request)?: return "confirmation \(request.title)"
            case .jsDialog(let request, _)?: return "jsDialog \(request.kind)"
            case let other?: return "\(other)".prefix(40).description
            case nil: return "nothing"
            }
          }
          let pages = (tabs + [plain]).map { tab in
            "closed=\(tab.liveState.pendingDeletion) handler=\(app.runtime.browser(for: tab)?.mayAskBeforeLeaving ?? false) " +
              "card=\(shown(PageCards.presenter(for: tab.id).current))"
          }
          ctx.expect(false, "asked again", "window: \(shown(app.modals.current)); pages: \(pages.joined(separator: " | "))")
          throw error
        }
        try await Self.press("Close", in: w, ctx)
        try await ctx.waitUntil("they're closed", timeout: 5) { (tabs + [plain]).allSatisfy(\.liveState.pendingDeletion) }
      }
    }

    for webKit in [false, true] {
      let engine = webKit ? " (WebKit)" : "", shots = webKit ? "leave-page-webkit" : "leave-page"
      let web: Set<E2ERequirement> = webKit ? [.shellDriver, .foreground, .fixtures, .realEngine] : [.shellDriver, .fixtures, .realEngine]
      s.test("leave page: moving a page with unsaved changes to a workspace on another profile asks over the page; Stay keeps it\(engine)",
             requires: web) { ctx in
        let (d, w) = try await ctx.shell()
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        Self.lightForCaptures(ctx)
        let target = try await ctx.workspace(d, "Leave page client", tree: [("there", [])])
        let targetWS = try ctx.unwrap(app.library.workspace(withID: try ctx.unwrap(UUID(uuidString: target.ws), "its id")), "target")
        let profile = app.actions.createProfile(name: "Client E2E")
        ctx.onLateCleanup { app.actions.deleteProfile(profile.id) }
        app.actions.setProfile(profile.id, for: targetWS)
        if webKit { _ = try await WebKitRoutingE2ESuites.setUp(ctx, on: true) }
        let t = try await ctx.workspace(d, "Leave page move", tree: [("docs", [])], urls: [try ctx.fixture("/dialogs/", ["n": "docs"])])
        let page = try await Self.shown(ctx, app, d, w, t["docs"], webKit: webKit)
        let tab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: t["docs"]), "its id")), "the page")
        let source = try ctx.unwrap(tab.workspace, "its workspace")
        try await Self.arm(ctx, page, in: w)
        try await Self.needsPatch(ctx, app, tab)
        ctx.onCleanup { app.cards.dismissAllInWindow() }
        let questions = PageCards.presenter(for: tab.id)
        @MainActor func asked() -> ConfirmationRequest? {
          if case .confirmation(let request)? = questions.current, request.title == "Move this page?" { return request }
          return nil
        }
        // As the page menu's Move to does.
        let move = { app.actions.askBeforeMoving([tab], to: targetWS) { app.actions.moveTab(tab, to: targetWS) } }

        try await ctx.step("asked over the page; Stay keeps it where it is") {
          move()
          try await ctx.waitUntil("its question shows over the page", timeout: 8) { asked() != nil }
          ctx.expect(asked()?.message.contains("Client E2E") == true, "it says where it opens again", asked()?.message ?? "")
          await ctx.sleep(0.4)
          ctx.capture(w, "\(shots)-move-card")
          try await Self.press("Stay", in: w, ctx)
          try await ctx.waitUntil("answered", timeout: 3) { asked() == nil }
          ctx.expect(tab.workspace === source, "it stays in its workspace")
          try await ctx.waitForJS(page, "window.__result.beforeunloadArmed === true", timeout: 3)
        }

        try await ctx.step("Move moves it") {
          move()
          try await ctx.waitUntil("asked again", timeout: 8) { asked() != nil }
          try await Self.press("Move", in: w, ctx)
          try await ctx.waitUntil("moved", timeout: 5) { tab.workspace === targetWS }
        }
      }
    }
  }

  func addLeavePagePeekTests(_ s: E2ESuite) {
    s.test("leave page: closing a Peek whose page has unsaved changes closes it, asking nothing",
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Leave page peek", tree: [("page", [])], urls: [try ctx.fixture("/popup/links.html")])
      let tab = try ctx.unwrap(UUID(uuidString: t["page"]).flatMap { app.library.tab(withID: $0) }, "page")
      try await ctx.clickRow(d, w, t["page"])
      let b = try await ctx.readyBrowser(d, w, t["page"], fixtureReady: false)
      // A pinned page's links Peek.
      let peekLinks = app.preferences.peekPinnedPageLinks
      tab.pinned = true
      tab.pinnedURL = tab.url
      app.preferences.peekPinnedPageLinks = true
      @MainActor func peek() -> (any BrowserHandle)? {
        guard case .popup(let handle, _)? = app.cards.top, app.runtime.isPeek(handle) else { return nil }
        return handle
      }
      @MainActor func askedToLeave() -> Bool {
        let cards = app.modals.all + (PageCards.existingPresenter(for: tab.id)?.all ?? [])
        return cards.contains { if case .jsDialog(let request, _) = $0 { return request.kind == .beforeUnload } else { return false } }
      }
      ctx.onCleanup {
        if let h = peek() { app.runtime.closePopup(h); app.cards.topList.dismissPopup(browserID: h.id) }
        tab.pinned = false
        app.preferences.peekPinnedPageLinks = peekLinks
        app.cards.dismissAllInWindow()
      }
      _ = try await ctx.js(b, "document.getElementById('blank').click(), 1", userGesture: true)
      try await ctx.waitUntil("a Peek shows", timeout: 8) { peek() != nil }
      let p = try ctx.unwrap(peek(), "the Peek")
      try await ctx.waitUntil("its page loads", timeout: 10) { p.state.url?.path == "/popup/child.html" && !p.state.isLoading }
      // Unsaved changes, after the person's click (Chromium asks only then).
      _ = try await ctx.js(p, "(window.addEventListener('beforeunload', function (e) { e.preventDefault(); e.returnValue = ''; }), true)",
                           userGesture: true)
      await ctx.sleep(0.3)

      // Closed as Esc and ✕ close it.
      app.modals.dismissPopup(browserID: p.id)
      app.runtime.closePeek(p)
      try await ctx.waitUntil("the Peek's page closed", timeout: 8) { DewEngineBootstrap.isClosed(p) }
      for _ in 0..<10 {
        ctx.expect(!askedToLeave(), "nothing asked about leaving it")
        await ctx.sleep(0.1)
      }
    }
  }

  /// Captures in light mode, as the briefs show them.
  @MainActor private static func lightForCaptures(_ ctx: E2EContext) {
    let before = NSApp.appearance
    NSApp.appearance = NSAppearance(named: .aqua)
    ctx.onCleanup { NSApp.appearance = before }
  }

  /// The fixture page gets its beforeunload handler on the person's click (Chromium asks only after one). A WebKit
  /// page's is a real click in `window`, which must be key (WebKit passes a click on a window that isn't to nothing):
  /// Dew counts only the person's there (WebKit counts its scripts too).
  private static func arm(_ ctx: E2EContext, _ page: any BrowserHandle, in window: NSWindow) async throws {
    if page.pageEngine == .webkit {
      try await clickInPage(ctx, page, window, "document.getElementById('beforeunload')")
    } else {
      _ = try await ctx.js(page, "(document.getElementById('beforeunload').click(), true)", userGesture: true)
    }
    try await ctx.waitForJS(page, "window.__result.beforeunloadArmed === true", timeout: 5)
  }

  /// The page `id` shown and its fixture ready; on WebKit (`webKit`: the site listed), drawn, so it takes clicks.
  private static func shown(_ ctx: E2EContext, _ app: AppState, _ d: any E2EShellDriving, _ w: NSWindow, _ id: String,
                            webKit: Bool) async throws -> any BrowserHandle {
    if webKit { return try await WebKitRoutingE2ESuites.shown(ctx, app, d, w, id) }
    try await ctx.clickRow(d, w, id)
    return try await ctx.readyBrowser(d, w, id)
  }

  /// Dew's own actions ask only on an engine with patch 0087.
  @MainActor private static func needsPatch(_ ctx: E2EContext, _ app: AppState, _ tab: BrowserTab) async throws {
    let handle = try ctx.unwrap(app.runtime.browser(for: tab), "the page's browser")
    if !handle.mayAskBeforeLeaving { try ctx.envBlocked("an engine without patch 0087 (dew_page_has_before_unload_v1)") }
  }

  /// Presses a card's button as VoiceOver does, once its answers may be given (a site question's guard).
  private static func press(_ title: String, in window: NSWindow, _ ctx: E2EContext) async throws {
    await ctx.sleep(NSEvent.doubleClickInterval)
    @MainActor func find(_ view: NSView) -> NSView? {
      if view.accessibilityIdentifier() == "promptModal.button.\(title)", !view.isHiddenOrHasHiddenAncestor { return view }
      return view.subviews.lazy.compactMap(find).first
    }
    let button = try ctx.unwrap((window.contentView?.superview).flatMap(find), "the card's \(title)")
    ctx.expect(button.accessibilityPerformPress(), "\(title) pressed")
  }
}
