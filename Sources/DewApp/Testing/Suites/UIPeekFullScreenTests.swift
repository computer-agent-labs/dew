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
        for page in app.library.allTabs where page.liveState.isFullscreen { app.runtime.browser(for: page)?.exitFullscreen() }
        tab.pinned = false
        app.preferences.peekPinnedPageLinks = peekLinks
      }

      // A link on a pinned page shows in Peek.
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
      let peekLinks = app.preferences.peekPinnedPageLinks
      tab.pinned = true
      tab.pinnedURL = tab.url
      app.preferences.peekPinnedPageLinks = true
      let pagesBefore = Set(app.library.allTabs.map(\.id))
      ctx.onCleanup {
        for page in app.library.allTabs where page.liveState.isFullscreen { app.runtime.browser(for: page)?.exitFullscreen() }
        app.effects.miniWindows.close(tabID: tab.id)
        tab.pinned = false
        app.preferences.peekPinnedPageLinks = peekLinks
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

    // A pop-up the mini-window Peek's page opened shows over the Peek. A question over the Peek or the pop-up (the Peek's
    // own alert, "Close pop-up?", the pop-up's alert, a passkey, a sign-in box) shows over them, both still drawn under
    // its scrim, as in the main window; a click on the scrim answers as a click beside it; the pop-up keeps its card (its
    // page never blank after). Before, the question showed alone over the page, and the pop-up was made again after it.
    // Then the pop-up goes with the Peek kept by its full screen: over the kept page, in the main window, not closed with
    // the mini-window's cards. The app's own step for a Peek's full screen (`AppEffects.peekWentFullScreen`, which the
    // engine's report reaches): a real one needs a click on the Peek's page, which its pop-up covers. Its name says no
    // "full screen": background runs skip those (`E2EBackground.skipReason`).
    s.test("peek: a pop-up a mini-window Peek's page opened shows over it with questions over both drawn over them and goes over the page the Peek becomes when the mini-window folds back for it",
           timeout: 120, requires: [.shellDriver, .fixtures, .realEngine, .captures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let ids = try await ctx.workspace(d, "Mini Peek pop-up", tree: [("t", []), ("other", [])],
                                        urls: [try ctx.fixture("/popup/links.html"), try ctx.fixture("/")])
      let tabID = try ctx.unwrap(ids["t"], "tab")
      try await ctx.clickRow(d, w, tabID)
      let b = try await ctx.readyBrowser(d, w, tabID, fixtureReady: false)
      let tab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: tabID), "tab id")), "tab")
      let peekLinks = app.preferences.peekPinnedPageLinks
      tab.pinned = true
      tab.pinnedURL = tab.url
      app.preferences.peekPinnedPageLinks = true
      let pagesBefore = Set(app.library.allTabs.map(\.id))
      ctx.onCleanup {
        if let list = app.effects.miniWindows.modals(for: tab.id) {
          for modal in list.all.reversed() where !modal.isPopup { list.remove(id: modal.id); ModalPresenter.answerDefault(modal) }
        }
        app.effects.miniWindows.close(tabID: tab.id)
        for page in app.library.allTabs where !pagesBefore.contains(page.id) {
          if let list = PageCards.existingPresenter(for: page.id) {
            for case .popup(let h, _) in list.stack.reversed() { app.runtime.closePopup(h); list.dismissPopup(browserID: h.id) }
          }
        }
        tab.pinned = false
        app.preferences.peekPinnedPageLinks = peekLinks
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
      @MainActor func topIs(_ h: any BrowserHandle) -> Bool {
        if case .popup(let top, _)? = list()?.current { return top === h } else { return false }
      }
      /// What a click at `point` (in window points) lands on in the mini-window: `hitTest` takes a point in its view's
      /// superview's space (the mini-window's content view is flipped, its frame view isn't).
      @MainActor func hit(at point: NSPoint) -> NSView? {
        guard let content = mini.contentView, let frameView = content.superview else { return nil }
        return content.hitTest(frameView.convert(point, from: nil))
      }
      /// What a click at the middle of `h`'s page lands on in the mini-window.
      @MainActor func hit(_ h: any BrowserHandle) -> NSView? {
        guard h.view.window === mini else { return nil }
        let r = h.view.convert(h.view.bounds, to: nil)
        return hit(at: NSPoint(x: r.midX, y: r.midY))
      }
      /// Spots over `h`'s page (a grid, in window points) and what a click at each lands on.
      @MainActor func spots(_ h: any BrowserHandle) -> [(point: NSPoint, view: NSView?)] {
        let r = h.view.convert(h.view.bounds, to: nil).insetBy(dx: 12, dy: 12)
        return (0..<25).map { i in
          let p = NSPoint(x: r.minX + r.width * CGFloat(i % 5) / 4, y: r.minY + r.height * CGFloat(i / 5) / 4)
          return (p, hit(at: p))
        }
      }
      /// A spot on `h`'s page where the question's scrim takes the click (beside the question's card).
      @MainActor func onScrim(_ h: any BrowserHandle, _ step: String) throws -> NSPoint {
        try ctx.unwrap(spots(h).first { $0.view is MiniWindowRoot.QuestionLayer }?.point, "\(step): a spot on the scrim")
      }
      @MainActor func frame(_ step: String, _ id: String) async throws -> NSRect {
        try await ctx.waitUntil(step, timeout: 6) { E2EViewFrames.frame(id, in: mini) != nil }
        return try ctx.unwrap(E2EViewFrames.frame(id, in: mini), step)
      }
      /// The Peek (and `popup`, over it) still drawn in the mini-window under the question on top of its list, under the
      /// question's scrim: a click on them lands on the scrim.
      @MainActor func drawnUnderQuestion(_ popup: (any BrowserHandle)?, _ step: String) {
        let under = list().flatMap { ModalCards.underQuestion(in: $0, app: app) }
        ctx.expect(under?.peek.handle === shown, "\(step): the Peek is still drawn, under the question")
        ctx.expect(under?.popup?.handle === popup, "\(step): \(popup == nil ? "directly over the Peek" : "the pop-up is still drawn, under the question")")
        for (h, name) in [(shown, "the Peek's"), popup.map { ($0, "the pop-up's") }].compactMap({ $0 }) {
          ctx.expect(h.view.window === mini && !h.view.isHiddenOrHasHiddenAncestor && h.view.bounds.width > 100,
                     "\(step): \(name) page is still shown in the mini-window")
          let hits = spots(h).map(\.view)
          ctx.expect(!hits.contains { $0?.isDescendant(of: h.view) == true } && hits.contains { $0 is MiniWindowRoot.QuestionLayer },
                     "\(step): a click on \(name) page lands on the question's scrim (or its card), never on the page",
                     hits.map { $0.map { String(describing: type(of: $0)) } ?? "nothing" }.joined(separator: ","))
        }
        ctx.expect(PageCards.existingPresenter(for: tab.id)?.current == nil, "\(step): nothing on the page under the Peek")
        ctx.expect(app.modals.current == nil, "\(step): nothing in the main window")
      }

      // 1. The Peek's own alert: over the Peek, the Peek drawn under it; a click on the scrim (on the Peek) answers it.
      //    Drawn first: an alert stops its page before it paints.
      try await ctx.waitForJS(shown, "document.visibilityState === 'visible'", timeout: 3)
      await ctx.sleep(1.0)
      _ = try await ctx.js(shown, "(setTimeout(() => { alert('Leave the checkout?'); window.__peekAlerted = 1 }, 0), true)")
      _ = try await frame("1: the Peek's alert shows in the mini-window", "promptModal.button.Got it!")
      if case .jsDialog? = list()?.current {} else { ctx.expect(false, "1: the alert tops the mini-window's list") }
      drawnUnderQuestion(nil, "1")
      await ctx.sleep(0.6)
      ctx.capture(mini, "mini-peek-own-alert")
      await E2EInput.click(at: try onScrim(shown, "1"), in: mini)
      try await ctx.waitForJS(shown, "window.__peekAlerted === 1", timeout: 5)
      try await ctx.waitUntil("1: answered by the click beside it, the Peek on top again", timeout: 3) { topIs(shown) }
      await ctx.sleep(0.5)
      ctx.capture(mini, "mini-peek-own-alert-answered")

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
      try await ctx.waitUntil("2: a click on the pop-up lands on it", timeout: 3) { hit(pay)?.isDescendant(of: pay.view) == true }
      try await ctx.waitForJS(pay, "document.visibilityState === 'visible'", timeout: 3)
      await ctx.sleep(1.0)
      ctx.capture(mini, "mini-peek-popup-over-peek")
      let card = pay.view.superview

      // 2. A click beside the pop-up (on the Peek's catcher round it) asks "Close pop-up?": over the pop-up and the Peek,
      //    both drawn under it. A click on its scrim (on the pop-up) answers it as a click beside it: the pop-up stays, the
      //    same card, its page never taken down.
      let cardView = try ctx.unwrap(card, "2: the pop-up's card")
      let payRect = cardView.convert(cardView.bounds, to: nil)
      let beside = try ctx.unwrap(stride(from: payRect.minX - 4, to: payRect.minX - 40, by: -4).lazy.map { NSPoint(x: $0, y: payRect.midY) }.first {
        hit(at: $0) is MiniWindowRoot.PeekCatcher
      }, "2: a spot beside the pop-up")
      await E2EInput.click(at: beside, in: mini)
      _ = try await frame("2: Close pop-up? shows", "promptModal.button.Cancel")
      if case .confirmation(let c)? = list()?.current { ctx.expectEqual(c.title, "Close pop-up?", "2: the question") } else { ctx.expect(false, "2: Close pop-up? tops the mini-window's list") }
      drawnUnderQuestion(pay, "2")
      ctx.expect(pay.view.superview === card, "2: the same pop-up card under the question")
      await ctx.sleep(0.6)
      ctx.capture(mini, "mini-peek-popup-close-question")
      await E2EInput.click(at: try onScrim(pay, "2"), in: mini)
      try await ctx.waitUntil("2: the click on the scrim takes the question down, the pop-up on top", timeout: 3) { topIs(pay) }
      // The moment after: its page drawn at once (made again, it showed blank for a second or two).
      await ctx.sleep(0.3)
      ctx.capture(mini, "mini-peek-popup-after-close-question")
      ctx.expect(app.runtime.popupSource(of: pay) != nil, "2: the pop-up is still open")
      ctx.expect(pay.view.superview === card && pay.view.window === mini, "2: the same pop-up card, its page's view kept")
      ctx.expect(try await ctx.js(pay, "document.visibilityState").string == "visible", "2: its page still visible")
      try await ctx.waitUntil("2: a click on the pop-up lands on it again", timeout: 3) { hit(pay)?.isDescendant(of: pay.view) == true }

      // 3. The pop-up's own alert, then a passkey and a sign-in box it asks for (stand-in requests, through the same entry
      //    point the engine's go through): over the pop-up and the Peek, both drawn under them, answered there; the
      //    pop-up on top again after, the same card.
      _ = try await ctx.js(pay, "(setTimeout(() => { alert('Approve the payment?'); window.__alerted = 1 }, 0), true)")
      let gotIt = try await frame("3: the pop-up's alert shows", "promptModal.button.Got it!")
      if case .jsDialog? = list()?.current {} else { ctx.expect(false, "3: the alert tops the mini-window's list") }
      drawnUnderQuestion(pay, "3")
      await ctx.sleep(0.6)
      ctx.capture(mini, "mini-peek-popup-alert")
      await E2EInput.click(at: NSPoint(x: gotIt.midX, y: gotIt.midY), in: mini)
      try await ctx.waitForJS(pay, "window.__alerted === 1", timeout: 5)
      try await ctx.waitUntil("3: answered, the pop-up on top again", timeout: 3) { topIs(pay) }
      let passkey = StandInPasskey()
      app.effects.present(passkey: passkey, for: tab, asking: pay)
      let passkeyCancel = try await frame("3: the passkey card shows in the mini-window", "modal.passkey.button.Cancel")
      drawnUnderQuestion(pay, "3 passkey")
      await ctx.sleep(0.6)
      ctx.capture(mini, "mini-peek-popup-passkey")
      await E2EInput.click(at: NSPoint(x: passkeyCancel.midX, y: passkeyCancel.midY), in: mini)
      try await ctx.waitUntil("3: Cancel ends the passkey request, the pop-up on top again", timeout: 3) { passkey.isClosed && topIs(pay) }
      let auth = StandInAuth()
      app.effects.present(httpAuth: auth, for: tab, asking: pay)
      _ = try await frame("3: the pop-up's sign-in box shows in the mini-window", "promptModal.button.Log In")
      if case .httpAuth? = list()?.current {} else { ctx.expect(false, "3: the sign-in box tops the mini-window's list") }
      drawnUnderQuestion(pay, "3 sign-in")
      await ctx.sleep(0.6)
      ctx.capture(mini, "mini-peek-popup-sign-in")
      await E2EInput.click(at: try onScrim(pay, "3"), in: mini)
      try await ctx.waitUntil("3: the click on the scrim answers the sign-in box, the pop-up on top again", timeout: 3) { topIs(pay) }
      ctx.expect(pay.view.superview === card, "3: the same pop-up card throughout")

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
