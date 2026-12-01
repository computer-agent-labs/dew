#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// A Peek's page asked to go full screen becomes a proper subpage, as with a ⌘-click: a subpage of the page it was
/// opened from, the
/// same browser (its video plays on), and goes full screen as any page does; Esc leaves full screen, the subpage stays.
/// A real click: Chromium grants full screen only to a page with focus, which a script's click never gives the Peek.
extension UISuites {
  func addPeekFullScreenTests(_ s: E2ESuite) {
    let web: Set<E2ERequirement> = [.shellDriver, .fixtures, .realEngine, .foreground]

    s.test("peek: a video's full screen in a Peek makes it a subpage of its page, full screen; Esc leaves it there", requires: web) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let ids = try await ctx.workspace(d, "Peek full screen", tree: [("t", [])], urls: [try ctx.fixture("/popup/links.html")])
      let tabID = try ctx.unwrap(ids["t"], "tab")
      try await ctx.clickRow(d, w, tabID)
      let b = try await ctx.readyBrowser(d, w, tabID, fixtureReady: false)
      let tab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: tabID), "tab id")), "tab")
      let peekLinks = app.preferences.peekLockedPageLinks
      tab.locked = true
      tab.lockedURL = tab.url
      app.preferences.peekLockedPageLinks = true
      @MainActor func peek() -> (any BrowserHandle)? {
        guard case .popup(let handle, _)? = app.cards.top, app.runtime.isPeek(handle) else { return nil }
        return handle
      }
      ctx.onCleanup {
        if let handle = peek() { app.runtime.closePopup(handle); app.cards.topList.dismissPopup(browserID: handle.id) }
        for page in app.library.allTabs where page.liveState.isFullscreen { app.runtime.browser(for: page)?.exitFullscreen() }
        tab.locked = false
        app.preferences.peekLockedPageLinks = peekLinks
      }

      // A link on a locked page shows in Peek.
      let video = try ctx.fixture("/media/fullscreen.html")
      _ = try await ctx.js(b, "(a => { a.href = '\(video.absoluteString)'; return 1 })(document.getElementById('blank'))")
      _ = try await ctx.js(b, "document.getElementById('blank').click(), 1", userGesture: true)
      try await ctx.waitUntil("a Peek shows", timeout: 8) { peek() != nil }
      let shown = try ctx.unwrap(peek(), "the Peek")
      _ = try await ctx.waitForJS(shown, "document.readyState === 'complete' && document.getElementById('v').readyState >= 2", timeout: 10)
      // Marks this document: the subpage must be the same one, not the address loaded again.
      _ = try await ctx.js(shown, "window.__peekDocument = 1, 1")
      await ctx.sleep(1)
      ctx.capture(w, "before: the video in a Peek")
      let playedBefore = try await ctx.js(shown, "document.getElementById('v').currentTime").double ?? 0
      let pagesBefore = Set(app.library.allTabs.map(\.id))

      // The video's own full-screen button, clicked.
      await E2EInput.click(at: try await ctx.windowPoint(for: "#video-fs", handle: shown), in: w)
      try await ctx.waitUntil("the Peek closes", timeout: 8) { peek() == nil }
      let page = try ctx.unwrap(app.library.allTabs.first { !pagesBefore.contains($0.id) }, "a new page")
      ctx.expect(app.runtime.browser(for: page)?.id == shown.id, "the Peek's own browser",
                 "\(String(describing: app.runtime.browser(for: page)?.id)) vs \(shown.id)")
      ctx.expect(page.parent === tab, "a subpage of the page it was opened from", "parent \(page.parent?.title ?? "none")")
      ctx.expect(app.displayedPrimaryTab === page, "shown", "\(app.displayedPrimaryTab?.title ?? "none")")
      try await ctx.waitUntil("the video full screen in a window of its own", timeout: 10) {
        page.liveState.isFullscreen && page.liveState.inFullscreenWindow && AppState.pageIsInFullScreenWindow(page)
      }
      let fw = try ctx.unwrap(d.e2eHTMLFullscreenWindow(tabID: page.id.uuidString), "the full-screen window")
      try await ctx.waitUntil("the page fills it", timeout: 6) {
        guard let content = fw.contentView?.bounds, shown.view.window === fw else { return false }
        let f = shown.view.convert(shown.view.bounds, to: nil)
        return abs(f.width - content.width) < 1 && abs(f.height - content.height) < 1
      }
      let doc = try await ctx.js(shown, "JSON.stringify({same: window.__peekDocument === 1, fs: document.fullscreenElement && document.fullscreenElement.id, t: document.getElementById('v').currentTime, paused: document.getElementById('v').paused})")
      ctx.log("in full screen: \(doc)")
      ctx.expect(try await ctx.js(shown, "window.__peekDocument === 1").bool == true, "the same document, not loaded again")
      ctx.expect(try await ctx.js(shown, "document.fullscreenElement && document.fullscreenElement.id").string == "v", "the video is what's full screen")
      let playedNow = try await ctx.js(shown, "document.getElementById('v').currentTime").double ?? 0
      ctx.expect(playedNow >= playedBefore, "the video went on from where it was", "\(playedBefore) → \(playedNow)")
      await ctx.sleep(1)
      ctx.capture(fw, "after: the video full screen")

      // Esc: out of full screen, the page stays the subpage it became.
      await E2EInput.press(.escape, in: fw)
      try await ctx.waitUntil("Esc leaves full screen", timeout: 6) { !page.liveState.isFullscreen }
      try await ctx.waitUntil("its window closes", timeout: 6) { d.e2eHTMLFullscreenWindow(tabID: page.id.uuidString) == nil && !AppState.pageIsInFullScreenWindow(page) }
      try await ctx.waitUntil("back in the browser window", timeout: 5) { shown.view.window === w }
      ctx.expect(app.library.allTabs.contains { $0 === page } && !page.liveState.pendingDeletion, "the subpage is still there")
      ctx.expect(page.parent === tab, "still under its page")
      ctx.expect(peek() == nil, "no Peek came back")
      await ctx.sleep(0.8)
      ctx.capture(w, "after Esc: the subpage")
    }

    // In a mini-window, as ⌘-click's "Open subpage?" Yes there, without asking: the mini-window folds back into the
    // main window, the Peek's page is a subpage there, and goes full screen from there.
    s.test("peek: a video's full screen in a mini-window's Peek folds the mini-window back; the subpage goes full screen from the main window", requires: web) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let ids = try await ctx.workspace(d, "Mini Peek full screen", tree: [("t", []), ("other", [])],
                                        urls: [try ctx.fixture("/popup/links.html"), try ctx.fixture("/")])
      let tabID = try ctx.unwrap(ids["t"], "tab")
      try await ctx.clickRow(d, w, tabID)
      let b = try await ctx.readyBrowser(d, w, tabID, fixtureReady: false)
      let tab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: tabID), "tab id")), "tab")
      let peekLinks = app.preferences.peekLockedPageLinks
      tab.locked = true
      tab.lockedURL = tab.url
      app.preferences.peekLockedPageLinks = true
      let pagesBefore = Set(app.library.allTabs.map(\.id))
      ctx.onCleanup {
        for page in app.library.allTabs where page.liveState.isFullscreen { app.runtime.browser(for: page)?.exitFullscreen() }
        app.effects.miniWindows.close(tabID: tab.id)
        tab.locked = false
        app.preferences.peekLockedPageLinks = peekLinks
      }
      // The main window shows another page meanwhile.
      try await ctx.clickRow(d, w, try ctx.unwrap(ids["other"], "other"))
      await d.e2eOpenMiniWindow(tabID: tabID)
      try await ctx.waitUntil("in a mini-window", timeout: 5) { d.e2eMiniWindow(tabID: tabID) != nil }
      let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: tabID), "the mini-window")
      try await ctx.env.ensureForeground(mini)
      try await ctx.waitUntil("its page is in it", timeout: 3) { b.view.window === mini }
      @MainActor func peek() -> (any BrowserHandle)? {
        guard case .popup(let handle, _)? = app.effects.miniWindows.modals(for: tab.id)?.current, app.runtime.isPeek(handle) else { return nil }
        return handle
      }
      let video = try ctx.fixture("/media/fullscreen.html")
      _ = try await ctx.js(b, "(a => { a.href = '\(video.absoluteString)'; return 1 })(document.getElementById('blank'))")
      await E2EInput.click(at: try await ctx.windowPoint(for: "#blank", handle: b), in: mini)
      try await ctx.waitUntil("a Peek shows in the mini-window", timeout: 8) { peek() != nil }
      let shown = try ctx.unwrap(peek(), "the Peek")
      _ = try await ctx.waitForJS(shown, "document.readyState === 'complete' && document.getElementById('v').readyState >= 2", timeout: 10)
      _ = try await ctx.js(shown, "window.__peekDocument = 1, 1")
      await ctx.sleep(1)
      ctx.capture(mini, "mini before: the video in a Peek")

      await E2EInput.click(at: try await ctx.windowPoint(for: "#video-fs", handle: shown), in: mini)
      try await ctx.waitUntil("the Peek closes", timeout: 8) { peek() == nil && app.cards.top == nil }
      try await ctx.waitUntil("the mini-window folds back", timeout: 6) { d.e2eMiniWindow(tabID: tabID) == nil && tab.liveState.miniWindowID == nil }
      let page = try ctx.unwrap(app.library.allTabs.first { !pagesBefore.contains($0.id) }, "a new page")
      ctx.expect(app.runtime.browser(for: page)?.id == shown.id, "the Peek's own browser")
      ctx.expect(page.parent === tab, "a subpage of the mini-window's page", "parent \(page.parent?.title ?? "none")")
      ctx.expect(d.e2eMiniWindow(tabID: page.id.uuidString) == nil, "not in a mini-window")
      try await ctx.waitUntil("shown in the main window", timeout: 5) { app.displayedPrimaryTab === page }
      try await ctx.waitUntil("the video full screen in a window of its own", timeout: 10) {
        page.liveState.isFullscreen && page.liveState.inFullscreenWindow && AppState.pageIsInFullScreenWindow(page)
      }
      let fw = try ctx.unwrap(d.e2eHTMLFullscreenWindow(tabID: page.id.uuidString), "the full-screen window")
      try await ctx.waitUntil("the page fills it", timeout: 6) {
        guard let content = fw.contentView?.bounds, shown.view.window === fw else { return false }
        let f = shown.view.convert(shown.view.bounds, to: nil)
        return abs(f.width - content.width) < 1 && abs(f.height - content.height) < 1
      }
      ctx.expect(try await ctx.js(shown, "window.__peekDocument === 1 && document.fullscreenElement && document.fullscreenElement.id").string == "v",
                 "the same document, its video full screen")
      await ctx.sleep(1)
      ctx.capture(fw, "mini after: the video full screen")

      await E2EInput.press(.escape, in: fw)
      try await ctx.waitUntil("Esc leaves full screen", timeout: 6) { !page.liveState.isFullscreen }
      try await ctx.waitUntil("its window closes", timeout: 6) { d.e2eHTMLFullscreenWindow(tabID: page.id.uuidString) == nil && !AppState.pageIsInFullScreenWindow(page) }
      try await ctx.waitUntil("back in the main window", timeout: 5) { shown.view.window === w }
      ctx.expect(app.library.allTabs.contains { $0 === page } && page.parent === tab, "still the subpage")
      ctx.expect(d.e2eMiniWindow(tabID: tabID) == nil, "the mini-window didn't come back")
      await ctx.sleep(0.8)
      ctx.capture(w, "mini after Esc: the subpage in the main window")
    }

    // A pop-up the mini-window Peek's page opened goes with the Peek kept by its full screen: over the kept page, in the
    // main window, not closed with the mini-window's cards. The app's own step for a Peek's full screen
    // (`AppEffects.peekWentFullScreen`, which the engine's report reaches): a real one needs a click on the Peek's page,
    // which its pop-up covers. Its name says no "full screen": background runs skip those (`E2EBackground.skipReason`).
    s.test("peek: a pop-up a mini-window Peek's page opened goes over the page the Peek becomes when the mini-window folds back for it",
           requires: [.shellDriver, .fixtures, .realEngine, .captures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let ids = try await ctx.workspace(d, "Mini Peek pop-up", tree: [("t", []), ("other", [])],
                                        urls: [try ctx.fixture("/popup/links.html"), try ctx.fixture("/")])
      let tabID = try ctx.unwrap(ids["t"], "tab")
      try await ctx.clickRow(d, w, tabID)
      let b = try await ctx.readyBrowser(d, w, tabID, fixtureReady: false)
      let tab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: tabID), "tab id")), "tab")
      let peekLinks = app.preferences.peekLockedPageLinks
      tab.locked = true
      tab.lockedURL = tab.url
      app.preferences.peekLockedPageLinks = true
      let pagesBefore = Set(app.library.allTabs.map(\.id))
      ctx.onCleanup {
        app.effects.miniWindows.close(tabID: tab.id)
        for page in app.library.allTabs where !pagesBefore.contains(page.id) {
          if let list = PageCards.existingPresenter(for: page.id) {
            for case .popup(let h, _) in list.stack.reversed() { app.runtime.closePopup(h); list.dismissPopup(browserID: h.id) }
          }
        }
        tab.locked = false
        app.preferences.peekLockedPageLinks = peekLinks
        await d.e2eDeleteWorkspace(id: ids.ws)
      }
      try await ctx.clickRow(d, w, try ctx.unwrap(ids["other"], "other"))
      await d.e2eOpenMiniWindow(tabID: tabID)
      try await ctx.waitUntil("in a mini-window", timeout: 5) { d.e2eMiniWindow(tabID: tabID) != nil }
      let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: tabID), "the mini-window")
      try await ctx.waitUntil("its page is in it", timeout: 3) { b.view.window === mini }
      @MainActor func list() -> ModalPresenter? { app.effects.miniWindows.modals(for: tab.id) }
      @MainActor func peek() -> (any BrowserHandle)? {
        for case .popup(let h, _) in list()?.stack ?? [] where app.runtime.isPeek(h) { return h }
        return nil
      }
      // A first click into a window just shown can be lost (as `E2EContext.click` retries): once more, said in the log.
      await E2EInput.click(at: try await ctx.windowPoint(for: "#blank", handle: b), in: mini)
      if !(await ctx.poll(timeout: 1.5) { peek() != nil }) {
        ctx.log("the click on the link was lost; clicked again")
        await E2EInput.click(at: try await ctx.windowPoint(for: "#blank", handle: b), in: mini)
      }
      try await ctx.waitUntil("a Peek shows in the mini-window", timeout: 8) { peek() != nil }
      let shown = try ctx.unwrap(peek(), "the Peek")
      try await ctx.waitUntil("its page loads", timeout: 10) { shown.state.url?.path == "/popup/child.html" && !shown.state.isLoading }
      _ = try await ctx.js(shown, """
        (window.open(new URL('/popup/child.html?via=peek-popup', location.href).href, 'apple-pay-code', 'width=640,height=617'), true)
        """, userGesture: true)
      @MainActor func popup() -> (any BrowserHandle)? {
        for case .popup(let h, _) in list()?.stack ?? [] where !app.runtime.isPeek(h) { return h }
        return nil
      }
      try await ctx.waitUntil("its pop-up shows over the Peek, in the mini-window", timeout: 8) { popup().map(app.runtime.isOverPeek) == true }
      let pay = try ctx.unwrap(popup(), "the pop-up")
      try await ctx.waitUntil("the pop-up's page loads", timeout: 10) { pay.state.url?.query()?.contains("peek-popup") == true && !pay.state.isLoading }

      app.effects.peekWentFullScreen(shown, from: tab)
      try await ctx.waitUntil("the mini-window folds back", timeout: 6) { d.e2eMiniWindow(tabID: tabID) == nil && tab.liveState.miniWindowID == nil }
      let kept = try ctx.unwrap(app.library.allTabs.first { !pagesBefore.contains($0.id) }, "the kept page")
      ctx.expect(app.runtime.browser(for: kept)?.id == shown.id, "the Peek's own browser")
      ctx.expect(app.runtime.popupSource(of: pay) === kept, "the pop-up is the kept page's")
      ctx.expect(app.runtime.popupHandle(for: kept) === pay, "the kept page links to it")
      try await ctx.waitUntil("it shows over the kept page in the main window", timeout: 5) {
        guard case .popup(let top, _)? = PageCards.existingPresenter(for: kept.id)?.current else { return false }
        return top === pay && pay.view.window === w
      }
      try await ctx.waitForJS(pay, "document.visibilityState === 'visible'", timeout: 3)
      await ctx.sleep(1.0)
      ctx.capture(w, "mini peek kept: its pop-up over the kept page")
    }
  }
}
