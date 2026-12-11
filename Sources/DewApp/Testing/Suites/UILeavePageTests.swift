#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

/// A page with unsaved changes asks before it's left, as in Chrome ("Leave site?", its beforeunload): over the page for
/// its own reload or navigation, and for Dew's own actions (Done, a move to other cookies) one question for the pages
/// that ask (Chromium patch 0087). Stay leaves everything as it was. The fixture's page arms its handler on a click.
extension UISuites {
  func addLeavePageTests(_ s: E2ESuite) {
    s.test("leave page: a reload of a page with unsaved changes asks over the page; Stay keeps it, Reload reloads",
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      Self.lightForCaptures(ctx)
      let t = try await ctx.workspace(d, "Leave page reload", tree: [("docs", [])], urls: [try ctx.fixture("/dialogs/", ["n": "docs"])])
      try await ctx.clickRow(d, w, t["docs"])
      let page = try await ctx.readyBrowser(d, w, t["docs"])
      let tab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: t["docs"]), "its id")), "the page")
      ctx.onCleanup { app.cards.dismissAllInWindow() }
      try await Self.arm(ctx, page)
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
        ctx.capture(w, "leave-page-reload-card")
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

    s.test("leave page: in a mini-window, a reload of a page with unsaved changes asks over its page there",
           requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, _) = try await ctx.shell()
      Self.lightForCaptures(ctx)
      let (app, tab, mini) = try await ctx.externalMiniWindow(d, "/dialogs/index.html")
      ctx.guardWindow = mini
      let page = try ctx.unwrap(d.e2eBrowser(tabID: tab.id.uuidString), "page browser")
      try await ctx.waitForJS(page, "window.__ready === true", timeout: 15)
      try await Self.arm(ctx, page)
      let questions = PageCards.presenter(for: tab.id)
      app.runtime.reload(tab)
      try await ctx.waitUntil("its question shows in the mini-window", timeout: 6) {
        if case .jsDialog(let request, _)? = questions.current { return request.kind == .beforeUnload }
        return false
      }
      ctx.expect(app.modals.all.isEmpty, "nothing is asked in the main window")
      await ctx.sleep(0.4)
      ctx.capture(mini, "leave-page-mini-window-card")
      try await Self.press("Stay", in: mini, ctx)
      try await ctx.waitUntil("answered", timeout: 3) { questions.current == nil }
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
        try await Self.arm(ctx, try await ctx.readyBrowser(d, w, t[name]))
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

    s.test("leave page: moving a page with unsaved changes to a workspace on another profile asks over the page; Stay keeps it",
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      Self.lightForCaptures(ctx)
      let target = try await ctx.workspace(d, "Leave page client", tree: [("there", [])])
      let targetWS = try ctx.unwrap(app.library.workspace(withID: try ctx.unwrap(UUID(uuidString: target.ws), "its id")), "target")
      let profile = app.actions.createProfile(name: "Client E2E")
      ctx.onLateCleanup { app.actions.deleteProfile(profile.id) }
      app.actions.setProfile(profile.id, for: targetWS)
      let t = try await ctx.workspace(d, "Leave page move", tree: [("docs", [])], urls: [try ctx.fixture("/dialogs/", ["n": "docs"])])
      try await ctx.clickRow(d, w, t["docs"])
      let page = try await ctx.readyBrowser(d, w, t["docs"])
      let tab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: t["docs"]), "its id")), "the page")
      let source = try ctx.unwrap(tab.workspace, "its workspace")
      try await Self.arm(ctx, page)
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
        ctx.capture(w, "leave-page-move-card")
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

  /// The fixture page gets its beforeunload handler on the person's click (Chromium asks only after one).
  private static func arm(_ ctx: E2EContext, _ page: any BrowserHandle) async throws {
    _ = try await ctx.js(page, "(document.getElementById('beforeunload').click(), true)", userGesture: true)
    try await ctx.waitForJS(page, "window.__result.beforeunloadArmed === true", timeout: 5)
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
