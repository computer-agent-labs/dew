#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// A page's pop-up (a sized `window.open`) comes as its card, in place at once, under its action bar (done · pop out ·
/// send to side), which slides up 40 pt and fades in over 0.5 s (`PopupActionBar`). Dark and light: the card never
/// moves in from the window's top left (its frame animated from zero) while the bar slides in.
extension UISuites {
  func addPopupCardTests(_ s: E2ESuite) {
    s.test("popup: its card shows in place at once, and its action bar slides up and fades in above its right edge",
           timeout: 90, requires: [.shellDriver, .fixtures, .realEngine, .captures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let scheme = app.colorScheme
      let t = try await ctx.workspace(d, "Pop-up card", tree: [("opener", [])], urls: [try ctx.fixture("/popup/opener.html")])
      let opener = try ctx.unwrap(UUID(uuidString: t["opener"]).flatMap(app.findTab), "the opener")
      @MainActor func closePopup() {
        // The opener's own card (`PageCards`): a page's pop-up is on its page's list.
        if let list = PageCards.existingPresenter(for: opener.id), case .popup(let handle, _)? = list.current {
          app.runtime.closePopup(handle)
          list.dismissPopup(browserID: handle.id)
        }
      }
      ctx.onCleanup {
        closePopup()
        app.colorScheme = scheme
        await d.e2eDeleteWorkspace(id: t.ws)
      }
      try await ctx.clickRow(d, w, t["opener"])
      let b = try await ctx.readyBrowser(d, w, t["opener"])
      try await ctx.waitForJS(b, "window.__ready === true", timeout: 20)

      // Once before the measured passes, so the modal layer's views exist when the clock is held (a view made during the
      // action runs on its own clock until it's picked up, and the bar had slid in by then).
      _ = try await ctx.js(b, "(document.getElementById('open-manual').click(), true)", userGesture: true)
      try await ctx.waitUntil("the first pop-up's card", timeout: 8) { E2EViewFrames.frame("popup.card", in: w) != nil }
      await ctx.sleep(0.8)
      closePopup()
      try await ctx.waitUntil("the first pop-up's gone", timeout: 4) { E2EViewFrames.frame("popup.card", in: w) == nil }
      await ctx.sleep(0.6)

      for (look, setting) in [("dark", ColorSchemeSetting.dark), ("light", .light)] {
        app.colorScheme = setting
        await ctx.sleep(0.8)
        // The card's shadow on the backdrop in a band just under its bottom edge: there whatever the pop-up's page has
        // drawn yet (it fills in a few frames after the card). A card moving in from elsewhere isn't there.
        let steady = { () -> NSRect? in
          E2EViewFrames.frame("popup.card", in: w).map { NSRect(x: $0.minX + 16, y: $0.minY - 6, width: $0.width - 32, height: 6) }
        }
        try await ctx.expectMotion(w, "pixel/popup/card/entrance", of: "popup.done", "\(look): the pop-up's action bar",
                                   fade: .appears, probe: 150, steady: steady) {
          // A sized window.open by script, as a click would (no click: it runs in the background).
          _ = try await ctx.js(b, "(document.getElementById('open-manual').click(), true)", userGesture: true)
          try await ctx.waitUntil("\(look): the pop-up's card and its bar", timeout: 8) {
            E2EViewFrames.frame("popup.card", in: w) != nil && E2EViewFrames.frame("popup.done", in: w) != nil
          }
          let popup = try ctx.unwrap(app.runtime.popupHandle(for: opener), "\(look): the pop-up")
          // Its page drawn before the clock moves on, so only the motion differs between the frames.
          try await ctx.waitUntil("\(look): the pop-up's page loaded", timeout: 10) { !popup.state.isLoading && popup.state.url != nil }
          await ctx.sleep(0.5)
        }
        await ctx.sleep(0.3)
        ctx.capture(w, "popup-card-\(look)")
        let card = try ctx.unwrap(E2EViewFrames.frame("popup.card", in: w), "\(look): the card")
        let done = try ctx.unwrap(E2EViewFrames.frame("popup.done", in: w), "\(look): done")
        let side = try ctx.unwrap(E2EViewFrames.frame("popup.sendToSide", in: w), "\(look): send to side")
        ctx.expect(abs(side.maxX - card.maxX) <= 1, "\(look): the bar ends at the card's right edge", "\(side.maxX) vs \(card.maxX)")
        ctx.expect(abs(card.maxY + 8 - done.minY) <= 1, "\(look): the bar sits 8 pt above the card", "\(done.minY) vs \(card.maxY)")
        closePopup()
        try await ctx.waitUntil("\(look): the pop-up's gone", timeout: 4) { E2EViewFrames.frame("popup.card", in: w) == nil }
        await ctx.sleep(0.4)
      }
    }

    s.test("popup: a workspace archived or deleted closes its pages' pop-ups as a page marked done does, and Undo brings the page back without them; its Peek waits for the Undo and goes with a workspace deleted for good",
           timeout: 150, requires: [.shellDriver, .fixtures, .realEngine, .captures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "commands")
      _ = try await ctx.workspace(d, "Other", tree: [("other", [])])
      let t = try await ctx.workspace(d, "Sign-in", tree: [("site", [])], urls: [try ctx.fixture("/popup/opener.html")])
      let id = t["site"]
      let site = try ctx.unwrap(UUID(uuidString: id).flatMap(app.findTab), "the page")
      let ws = try ctx.unwrap(site.workspace, "its workspace")
      let keepOn = app.preferences.keepPeekOpen, pinnedOn = app.preferences.peekPinnedPageLinks
      app.preferences.keepPeekOpen = true
      app.preferences.peekPinnedPageLinks = true
      var opened: [any BrowserHandle] = []
      ctx.onCleanup {
        for popup in opened { ctx.closeCard(popup, app) }
        app.preferences.keepPeekOpen = keepOn
        app.preferences.peekPinnedPageLinks = pinnedOn
        site.pinned = false
        if app.library.archivedWorkspaces.contains(ws) { app.actions.deleteWorkspace(ws, undoable: false, userInitiated: false) }
      }
      @MainActor func runs(_ page: any BrowserHandle) async -> Bool {
        (try? await ctx.js(page, "document.readyState !== ''", timeout: 2).truthy) == true
      }
      /// The page in front, loaded, for a pop-up or Peek of its own.
      @MainActor func page(at path: String) async throws -> any BrowserHandle {
        try await ctx.clickSettledRow(d, w, id)
        let b = try await ctx.readyBrowser(d, w, id, fixtureReady: false)
        try await ctx.loadFixture(b, path)
        return b
      }

      let ways: [(name: String, go: @MainActor () -> Void, back: (@MainActor () -> Void)?)] = [
        ("marked done", { app.closeTab(site.id, source: .app, stackUndo: false, userInitiated: true, canUndo: true) }, { app.undo() }),
        ("deleted, Undo", { env.run(.deleteWorkspace) }, { app.undo() }),
        ("archived, Undo", { env.run(.archiveWorkspace) }, { app.undo() }),
        ("archived, unarchived", { env.run(.archiveWorkspace) }, { app.unarchiveWorkspace(ws.id) }),
      ]
      for way in ways {
        let b = try await page(at: "/popup/opener.html")
        try await ctx.waitForJS(b, "window.__ready === true", timeout: 20)
        _ = try await ctx.js(b, "(document.getElementById('open-manual').click(), true)", userGesture: true)
        try await ctx.waitUntil("\(way.name): the pop-up's card", timeout: 8) { E2EViewFrames.frame("popup.card", in: w) != nil }
        let popup = try ctx.unwrap(app.runtime.popupHandle(for: site), "\(way.name): the pop-up")
        opened.append(popup)
        try await ctx.waitForJS(popup, "document.readyState === 'complete'")
        try await ctx.waitForFrames(popup)
        let shot = way.name.replacingOccurrences(of: ", ", with: "-").replacingOccurrences(of: " ", with: "-").lowercased()
        ctx.capture(w, "workspace-popups-\(shot)-1-before")
        way.go()
        try await ctx.waitUntil("\(way.name): its page left", timeout: 5) { site.workspace == nil || site.liveState.pendingDeletion || !app.library.workspaces.contains(ws) }
        try await ctx.waitUntil("\(way.name): the pop-up's page is closed", timeout: 4) { await !runs(popup) }
        ctx.expect(!ctx.popupCards(app).contains { $0 === popup }, "\(way.name): on no list")
        ctx.capture(w, "workspace-popups-\(shot)-2-gone")
        way.back?()
        try await ctx.waitUntil("\(way.name): back with its page", timeout: 8) {
          app.library.workspaces.contains(ws) && ws.tabs.contains(site) && ctx.isDisplayed(d, w, id)
        }
        ctx.expect(!site.liveState.pendingDeletion, "\(way.name): its page is an open one again")
        _ = try await ctx.readyBrowser(d, w, id, fixtureReady: false)
        await ctx.sleep(0.5)
        ctx.expect(E2EViewFrames.frame("popup.card", in: w) == nil && app.runtime.popupHandle(for: site) == nil, "\(way.name): no pop-up over it")
        ctx.capture(w, "workspace-popups-\(shot)-3-back")
      }

      // A Peek is a page the person was reading: it's there again after the Undo.
      let b = try await page(at: "/popup/links.html")
      site.pinned = true
      site.pinnedURL = site.url
      await E2EInput.click(at: try await ctx.windowPoint(for: "#blank", handle: b), in: w)
      try await ctx.waitUntil("its Peek", timeout: 8) { app.runtime.livePeek(of: site) != nil }
      let peek = try ctx.unwrap(app.runtime.livePeek(of: site), "its Peek")
      opened.append(peek)
      try await ctx.waitForJS(peek, "document.readyState === 'complete' && location.pathname === '/popup/child.html'")
      env.run(.deleteWorkspace)
      try await ctx.waitUntil("the Peek's workspace left", timeout: 5) { !app.library.workspaces.contains(ws) }
      app.undo()
      try await ctx.waitUntil("the same Peek over its page again", timeout: 8) {
        guard ctx.isDisplayed(d, w, id), case .popup(let top, _)? = app.cards.top else { return false }
        return top === peek
      }
      env.run(.archiveWorkspace)
      try await ctx.waitUntil("archived", timeout: 5) { app.library.archivedWorkspaces.contains(ws) }
      ctx.expect(await runs(peek), "archived: the Peek waits")
      app.deleteWorkspace(ws.id, undoable: false)
      try await ctx.waitUntil("deleted for good: the Peek's page is closed", timeout: 4) { await !runs(peek) }
      ctx.expect(app.runtime.livePeek(of: site) == nil && !PeekParking.isParked(site.id), "deleted for good: nothing waits")
    }
  }
}
