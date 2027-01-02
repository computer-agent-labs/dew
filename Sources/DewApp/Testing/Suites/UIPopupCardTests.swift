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

    s.test("popup: a workspace archived or deleted closes its pages' pop-ups as a page marked done does, and Undo brings the page back without them",
           timeout: 150, requires: [.shellDriver, .fixtures, .realEngine, .captures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "commands")
      _ = try await ctx.workspace(d, "Other", tree: [("other", [])])
      let t = try await ctx.workspace(d, "Sign-in", tree: [("site", [])], urls: [try ctx.fixture("/popup/opener.html")])
      let id = t["site"]
      let site = try ctx.unwrap(UUID(uuidString: id).flatMap(app.findTab), "the page")
      let ws = try ctx.unwrap(site.workspace, "its workspace")
      var opened: [any BrowserHandle] = []
      ctx.onCleanup {
        for popup in opened { ctx.closeCard(popup, app) }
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
    }

    s.test("popup: a workspace archived or deleted closes its pages' Peeks at once, drawn or waiting with their page; Undo or unarchive opens each again once its page shows, over a side page too",
           timeout: 180, requires: [.shellDriver, .fixtures, .realEngine, .captures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "commands")
      _ = try await ctx.workspace(d, "Other", tree: [("other", [])])
      let links = try ctx.fixture("/popup/links.html")
      let t = try await ctx.workspace(d, "Reading", tree: [("first", []), ("second", []), ("mini", [])],
                                      urls: [links, links, try ctx.fixture("/nav/a.html")])
      let first = try ctx.unwrap(UUID(uuidString: t["first"]).flatMap(app.findTab), "the first page")
      let second = try ctx.unwrap(UUID(uuidString: t["second"]).flatMap(app.findTab), "the second page")
      let mini = try ctx.unwrap(UUID(uuidString: t["mini"]).flatMap(app.findTab), "the mini-window's page")
      let ws = try ctx.unwrap(first.workspace, "their workspace")
      let keepOn = app.preferences.keepPeekOpen, pinnedOn = app.preferences.peekPinnedPageLinks
      app.preferences.keepPeekOpen = true
      app.preferences.peekPinnedPageLinks = true
      var opened: [any BrowserHandle] = []
      ctx.onCleanup {
        for peek in opened + [first, second].compactMap({ app.runtime.livePeek(of: $0) }) { ctx.closeCard(peek, app) }
        app.effects.miniWindows.close(tabID: mini.id)
        app.preferences.keepPeekOpen = keepOn
        app.preferences.peekPinnedPageLinks = pinnedOn
        if app.library.archivedWorkspaces.contains(ws) { app.actions.deleteWorkspace(ws, undoable: false, userInitiated: false) }
      }
      @MainActor func runs(_ page: any BrowserHandle) async -> Bool {
        (try? await ctx.js(page, "document.readyState !== ''", timeout: 2).truthy) == true
      }
      /// The Peek drawn on top in the window.
      @MainActor func shown() -> (any BrowserHandle)? {
        guard case .popup(let top, _)? = app.cards.top, app.runtime.isPeek(top) else { return nil }
        return top
      }
      /// A click on `link` in `tab`'s page, in front, shows its Peek.
      @MainActor func openPeek(over tab: BrowserTab, _ link: String) async throws {
        await d.e2eSelectTab(id: tab.id.uuidString)
        let b = try await ctx.readyBrowser(d, w, tab.id.uuidString, fixtureReady: false)
        try await ctx.waitForJS(b, "location.pathname === '/popup/links.html' && document.readyState === 'complete'", timeout: 20)
        tab.pinned = true
        tab.pinnedURL = tab.url
        // Drawn, and whole again after a Peek left the window (it's cut back under one), or the click misses the link.
        try await ctx.waitForFrames(b)
        try await ctx.waitUntil("the page is whole", timeout: 3) { b.view.superview?.layer?.mask == nil && app.cards.top == nil }
        await ctx.sleep(0.3)
        await E2EInput.click(at: try await ctx.windowPoint(for: link, handle: b), in: w)
        try await ctx.waitUntil("its Peek", timeout: 8) { app.runtime.livePeek(of: tab) != nil }
      }
      /// The Peek over `tab`, drawn, at the address `via` names.
      @MainActor func peek(over tab: BrowserTab, via: String, _ what: String) async throws -> any BrowserHandle {
        try await ctx.waitUntil("\(what): a Peek over the page", timeout: 8) { shown().map { app.runtime.livePeek(of: tab) === $0 } == true }
        let peek = try ctx.unwrap(shown(), "\(what): the Peek")
        opened.append(peek)
        try await ctx.waitForJS(peek, "document.readyState === 'complete' && location.search === '?via=\(via)'", timeout: 15)
        try await ctx.waitForFrames(peek)
        return peek
      }

      try await openPeek(over: first, "#blank")
      _ = try await peek(over: first, via: "blank", "first")
      try await openPeek(over: second, "#blank-noopener")
      _ = try await peek(over: second, via: "noopener", "second")

      let ways: [(name: String, go: @MainActor () -> Void, back: @MainActor () -> Void)] = [
        ("deleted, Undo", { env.run(.deleteWorkspace) }, { app.undo() }),
        ("archived, Undo", { env.run(.archiveWorkspace) }, { app.undo() }),
        ("archived, unarchived", { env.run(.archiveWorkspace) }, { app.unarchiveWorkspace(ws.id) }),
        ("side page, deleted, Undo", { env.run(.deleteWorkspace) }, { app.undo() }),
      ]
      for way in ways {
        if way.name.hasPrefix("side") {
          // The second page on the side, its Peek over it there.
          app.actions.sendPagesAcross([second], toSide: true)
          await d.e2eSelectTab(id: second.id.uuidString)
          try await ctx.waitUntil("on the side", timeout: 5) { app.displayedSecondaryTab === second }
        }
        let drawn = try await peek(over: second, via: "noopener", way.name)
        let waiting = try ctx.unwrap(app.runtime.livePeek(of: first), "\(way.name): the first page's Peek")
        opened.append(waiting)
        ctx.expect(PeekParking.isParked(first.id), "\(way.name): the first page's Peek waits with it")
        let shot = way.name.replacingOccurrences(of: ", ", with: "-").replacingOccurrences(of: " ", with: "-")
        await ctx.sleep(0.5)  // the card's opening
        ctx.capture(w, "workspace-peek-\(shot)-1-open")
        // A page in a mini-window, after the page shown: it closes once that one has stopped, and refreshes the window.
        app.effects.openMiniWindows(for: [mini], at: nil)
        try await ctx.waitUntil("\(way.name): the mini-window", timeout: 8) { app.effects.miniWindows.isOpen(mini) && app.runtime.browser(for: mini) != nil }
        try ctx.require(ws.tabs.firstIndex(of: second)! < ws.tabs.firstIndex(of: mini)!, "\(way.name): the page shown comes before the mini-window's")
        let steps = app.undoStack.actions.count
        way.go()
        try await ctx.waitUntil("\(way.name): its workspace left", timeout: 5) { !app.library.workspaces.contains(ws) }
        ctx.expect(app.runtime.livePeek(of: first) == nil && app.runtime.livePeek(of: second) == nil, "\(way.name): no Peek of it is kept")
        ctx.expect(await ctx.poll(timeout: 4) { await !runs(drawn) }, "\(way.name): the Peek's page stopped")
        ctx.expect(await ctx.poll(timeout: 4) { await !runs(waiting) }, "\(way.name): the waiting Peek's page stopped")
        ctx.expect(shown() == nil && !PeekParking.isParked(first.id), "\(way.name): none drawn, none waiting")
        ctx.expectEqual(app.undoStack.actions.count, steps + 1, "\(way.name): one step to undo")
        await ctx.sleep(0.5)
        ctx.capture(w, "workspace-peek-\(shot)-2-gone")
        let left = [("first", first), ("second", second), ("mini", mini)].filter { app.runtime.browser(for: $0.1) != nil }.map(\.0)
        ctx.expect(left.isEmpty && !app.effects.miniWindows.isOpen(mini), "\(way.name): no page of it runs", "still running: \(left)")
        way.back()
        try await ctx.waitUntil("\(way.name): back on its page", timeout: 8) {
          app.library.workspaces.contains(ws) && (app.displayedPrimaryTab === second || app.displayedSecondaryTab === second)
        }
        let again = try await peek(over: second, via: "noopener", "\(way.name), back")
        ctx.expect(again !== drawn, "\(way.name): loaded again")
        ctx.expect(app.runtime.livePeek(of: first) == nil, "\(way.name): the other page's isn't loaded till that page is gone to")
        await ctx.sleep(0.5)
        ctx.capture(w, "workspace-peek-\(shot)-3-back")
        await d.e2eSelectTab(id: first.id.uuidString)
        _ = try await peek(over: first, via: "blank", "\(way.name), the other page gone to")
        await d.e2eSelectTab(id: second.id.uuidString)
      }

      // Closed by hand since, it stays closed.
      let last = try await peek(over: second, via: "noopener", "last")
      ctx.closeCard(last, app)
      await d.e2eSelectTab(id: first.id.uuidString)
      await d.e2eSelectTab(id: second.id.uuidString)
      await ctx.sleep(0.5)
      ctx.expect(app.runtime.livePeek(of: second) == nil, "closed by hand: it stays closed")
    }

    s.test("popup: a Peek opened again with its workspace has the keyboard as one that waited does: given to it over the page gone to, and left with a rename begun on that page's row",
           timeout: 150, requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "commands")
      let t = try await ctx.workspace(d, "Peek keys", tree: [("page", []), ("other", [])],
                                      urls: [try ctx.fixture("/popup/links.html"), try ctx.fixture("/nav/a.html")])
      let (page, other) = (t["page"], t["other"])
      let tab = try ctx.unwrap(UUID(uuidString: page).flatMap(app.findTab), "the page")
      let ws = try ctx.unwrap(tab.workspace, "its workspace")
      let keepOn = app.preferences.keepPeekOpen, pinnedOn = app.preferences.peekPinnedPageLinks
      app.preferences.keepPeekOpen = true
      app.preferences.peekPinnedPageLinks = true
      ctx.onCleanup {
        app.sidebar.renamingTabID = nil
        if let peek = app.runtime.livePeek(of: tab) { ctx.closeCard(peek, app) }
        app.preferences.keepPeekOpen = keepOn
        app.preferences.peekPinnedPageLinks = pinnedOn
        tab.pinned = false
      }
      /// The Peek drawn over the page, its page loaded.
      @MainActor func shown(_ what: String) async throws -> any BrowserHandle {
        try await ctx.waitUntil("\(what): the Peek over its page", timeout: 8) {
          guard case .popup(let top, _)? = app.cards.top else { return false }
          return app.runtime.livePeek(of: tab) === top
        }
        let peek = try ctx.unwrap(app.runtime.livePeek(of: tab), "\(what): the Peek")
        try await ctx.waitForJS(peek, "document.readyState === 'complete' && location.pathname === '/popup/child.html'", timeout: 15)
        try await ctx.waitForFrames(peek)
        return peek
      }
      @MainActor func hasKeyboard(_ peek: any BrowserHandle) -> Bool {
        app.browserHandle(containing: w.firstResponder ?? w).map { $0 === peek } == true
      }
      await d.e2eSelectTab(id: page)
      let b = try await ctx.readyBrowser(d, w, page, fixtureReady: false)
      try await ctx.waitForJS(b, "location.pathname === '/popup/links.html' && document.readyState === 'complete'", timeout: 20)
      tab.pinned = true
      tab.pinnedURL = tab.url
      try await ctx.env.ensureForeground(w)
      try await ctx.waitForFrames(b)
      try await ctx.waitUntil("the page is whole", timeout: 3) { b.view.superview?.layer?.mask == nil && app.cards.top == nil }
      await ctx.sleep(0.3)
      await E2EInput.click(at: try await ctx.windowPoint(for: "#blank", handle: b), in: w)
      var last = try await shown("opened")

      for reopened in [false, true] {
        for renames in [false, true] {
          let what = (reopened ? "opened again" : "waited") + (renames ? ", renaming" : "")
          try await ctx.clickRow(d, w, other)
          try await ctx.waitUntil("\(what): it waits with its page", timeout: 5) { ctx.isDisplayed(d, w, other) && PeekParking.isParked(tab.id) }
          if reopened {
            env.run(.deleteWorkspace)
            try await ctx.waitUntil("\(what): its workspace left", timeout: 5) { !app.library.workspaces.contains(ws) }
            app.undo()
            try await ctx.waitUntil("\(what): back on the other page", timeout: 8) { app.library.workspaces.contains(ws) && ctx.isDisplayed(d, w, other) }
            ctx.expect(app.runtime.livePeek(of: tab) == nil, "\(what): not opened before its page is gone to")
            _ = try await ctx.readyBrowser(d, w, other, fixtureReady: false)
            await ctx.sleep(0.6)  // the other page's own focus pass
          }
          // A double-click's first click shows the page, and so its Peek; the second begins the rename.
          let row = try ctx.unwrap(await ctx.rowFrame(d, page), "\(what): the page's row")
          await E2EInput.click(at: NSPoint(x: row.minX + min(70, row.width / 3), y: row.midY), in: w, clickCount: renames ? 2 : 1)
          let peek = try await shown(what)
          ctx.expect((peek === last) != reopened, "\(what): \(reopened ? "loaded again" : "the same Peek")")
          last = peek
          if renames {
            await ctx.sleep(0.8)  // longer than a page takes to ask for the keyboard once it's drawn
            let field = (w.firstResponder as? NSTextView)?.delegate as? SidebarNSTextField
            ctx.expect(app.sidebar.renamingTabID == tab.id && field != nil, "\(what): the name's field keeps the keyboard",
                       "renaming \(app.sidebar.renamingTabID == tab.id), keyboard: \(w.firstResponder.map { "\(type(of: $0))" } ?? "nil"), the Peek's: \(hasKeyboard(peek))")
            let name = reopened ? "Again" : "Waited"
            await E2EInput.type(name, in: w)
            ctx.expectEqual(field?.stringValue ?? "no field", name, "\(what): what's typed goes in the name")
            await E2EInput.press(.returnKey, in: w)
            try await ctx.waitUntil("\(what): the rename ends", timeout: 3) { app.sidebar.renamingTabID == nil }
          }
          ctx.expect(await ctx.poll(timeout: 3) { hasKeyboard(peek) }, "\(what): the Peek has the keyboard",
                     w.firstResponder.map { "\(type(of: $0))" } ?? "nil")
        }
      }
    }
  }
}
