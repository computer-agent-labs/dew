#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Peek: a link a pinned page (or a favorite) opens in a new page, or a plain click there to another
/// site (straight or through the site's own redirect), shows over it instead, in a card with its buttons in a column on its right; so does a ⌘⌥-click on any page. Every way out, with real clicks and keys:
/// Esc, D (Modern) and ⌘W (Classic) close it and Undo brings it back; a click beside it closes it; ⌥→ (⌘O in
/// Classic) keeps it as a subpage; its split-screen button sends it to the side. ⌘-click and the off switch open a
/// page as before.
extension UISuites {
  func addPeekTests(_ s: E2ESuite) {
    s.test("peek: a locked page's link shows in Peek, a plain click to another site too; Esc / D / a click beside close it, Undo brings it back; ⌥→ and ⌘O keep it as a subpage; ⌘W closes it in Classic; ⌘⌥-click peeks any page (not Chromium's split view); ⌘-click and the off switch open a page; ⌃Tab and ⌘T work over it, going to another page closes it, and Undo goes back to its page and opens it there",
           requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let system = try ctx.unwrap(app.commandSystem, "command system")
      let t = try await ctx.workspace(d, "Peek", tree: [("page", [])])
      let (ws, page) = (t.ws, t["page"])
      let tab = try ctx.unwrap(UUID(uuidString: page).flatMap { app.library.tab(withID: $0) }, "page")
      try await ctx.clickRow(d, w, page)
      let b = try await ctx.readyBrowser(d, w, page, fixtureReady: false)
      try await ctx.loadFixture(b, "/popup/links.html")
      tab.pinned = true
      tab.pinnedURL = tab.url
      let mode = system.env.shortcuts.mappingMode
      let pinnedOn = app.preferences.peekPinnedPageLinks
      // Keep Peek open off: going to another page closes a Peek, with Undo (its on side: "peek stays with its page").
      let keepOn = app.preferences.keepPeekOpen
      app.preferences.keepPeekOpen = false
      ctx.onCleanup {
        system.env.setMappingMode(mode)
        app.preferences.peekPinnedPageLinks = pinnedOn
        app.preferences.keepPeekOpen = keepOn
        tab.pinned = false
        if case .popup(let handle, _)? = app.cards.top { app.runtime.closePopup(handle); app.cards.topList.dismissPopup(browserID: handle.id) }
      }
      system.env.setMappingMode(.modern)

      @MainActor func peek() -> (any BrowserHandle)? {
        guard case .popup(let handle, _)? = app.cards.top, app.runtime.isPeek(handle) else { return nil }
        return handle
      }
      @MainActor func children() -> [String] { ctx.children(d, ws, of: page) }
      /// How far the page is cut back on each side (its container's mask): 0 unless a Peek is over it.
      @MainActor func cutBack() -> CGSize {
        guard let container = b.view.superview, let mask = container.layer?.mask else { return .zero }
        let shown = mask.presentation()?.bounds.size ?? mask.bounds.size
        return CGSize(width: (container.bounds.width - shown.width) / 2, height: (container.bounds.height - shown.height) / 2)
      }
      @MainActor func whole() -> Bool { b.view.superview?.layer?.mask == nil }
      @MainActor func open(_ selector: String, modifiers: NSEvent.ModifierFlags = [], _ step: String) async throws -> any BrowserHandle {
        // A Peek just closed: the page grows back first, else the link isn't where it's clicked yet.
        try await ctx.waitUntil("\(step): the page is whole", timeout: 3) { whole() }
        await E2EInput.click(at: try await ctx.windowPoint(for: selector, handle: b), in: w, modifiers: modifiers)
        try await ctx.waitUntil("\(step): Peek shows", timeout: 6) { peek() != nil }
        let p = try ctx.unwrap(peek(), "peek")
        try await ctx.waitUntil("\(step): its page loads", timeout: 10) { p.state.url?.path == "/popup/child.html" && !p.state.isLoading }
        try await ctx.waitUntil("\(step): its buttons show", timeout: 3) { E2EViewFrames.frame("peek.close", in: w) != nil }
        return p
      }
      @MainActor func closedWithUndo(_ step: String) async throws {
        try await ctx.waitUntil("\(step): Peek closed", timeout: 3) { peek() == nil && app.cards.top == nil }
        ctx.expect(app.toasts.visibleToasts.contains { $0.title == "Peek closed" && $0.action?.title == "Undo" }, "\(step): “Peek closed” with Undo")
        ctx.expect(children().isEmpty, "\(step): nothing left behind")
        ctx.expect(ctx.isDisplayed(d, w, page), "\(step): back on the locked page")
      }

      // 1. target=_blank on the pinned page: Peek, nothing added; its card and buttons where Peek puts them.
      let pageContainer = try ctx.unwrap(b.view.superview, "the page's container")
      let resting = pageContainer.convert(pageContainer.bounds, to: nil)
      let restingPage = b.view.convert(b.view.bounds, to: nil)
      let first = try await open("#blank", "target=_blank")
      ctx.expect(children().isEmpty && ctx.order(d, ws).count == 1, "no page added")
      try await ctx.waitUntil("it opened like an eye: its mask is gone", timeout: 3) { first.view.superview?.layer?.mask == nil }
      try await self.windowAtRest(ctx, "the buttons' slide and the page's shrink settle", in: w)
      let card = first.view.convert(first.view.bounds, to: nil)
      let close = try ctx.unwrap(E2EViewFrames.frame("peek.close", in: w), "close button")
      ctx.expect(close.minX > card.maxX, "the buttons are on the card's right", "card \(card) close \(close)")
      ctx.expect(close.maxY < card.maxY && close.maxY > card.maxY - 20, "the column starts by the card's top", "card \(card) close \(close)")
      for id in ["peek.keep", "peek.sendToSide", "peek.popOut"] { ctx.expect(E2EViewFrames.frame(id, in: w) != nil, "\(id) shown") }
      // The page card behind is cut back by a gutter on every side (the gutter doubles); the page itself doesn't move or
      // resize (a scale moved its content around). It stays cut back while the Peek is open, whatever lays the
      // window out meanwhile. The Peek stands where the card's bottom was.
      let pageCard = pageContainer.convert(pageContainer.bounds, to: nil)
      ctx.expect(abs((card.minX - pageCard.minX) - (pageCard.maxX - card.maxX)) < 3 && card.minX - pageCard.minX > 40,
                 "centered over the page, an equal strip of it on each side", "card \(card) page \(pageCard)")
      let gutter = ShellGeometry.margin
      ctx.expect(abs(cutBack().width - gutter) < 0.6 && abs(cutBack().height - gutter) < 0.6,
                 "the page card behind is cut back by a gutter on every side", "\(cutBack())")
      ctx.expect(pageCard == resting && b.view.convert(b.view.bounds, to: nil) == restingPage,
                 "the page didn't move or resize", "page \(b.view.convert(b.view.bounds, to: nil)) was \(restingPage)")
      ctx.expect(abs(card.minY - (resting.minY - ShellGeometry.cardOutlineInset)) < 1, "the Peek is flush with the card's bottom as it was",
                 "card \(card) resting \(resting)")
      _ = await ctx.poll(timeout: 1.5) { abs(cutBack().width - gutter) >= 0.6 }
      ctx.expect(abs(cutBack().width - gutter) < 0.6, "still cut back while the Peek is open", "\(cutBack())")
      ctx.capture(w, "peek-open")

      // 1b. A link the Peek opens in a new page loads in the Peek itself: nothing opens unseen behind it.
      await E2EInput.click(at: try await ctx.windowPoint(for: "#next", handle: first), in: w)
      try await ctx.waitUntil("the Peek goes to the link", timeout: 10) {
        first.state.url?.query()?.contains("via=from-peek") == true && !first.state.isLoading
      }
      ctx.expect(peek() === first, "the same Peek")
      ctx.expect(children().isEmpty && ctx.order(d, ws).count == 1, "no page added")

      // 2. Esc closes it; Z (Undo) brings it back.
      await E2EInput.press(.escape, in: w)
      try await closedWithUndo("Esc")
      try await ctx.waitUntil("closed: the page is whole again", timeout: 3) { whole() }
      await E2EInput.press("z", in: w)
      try await ctx.waitUntil("Undo: the Peek is back", timeout: 6) { peek()?.state.url?.path == "/popup/child.html" }

      // 2b. L copies the Peek's link, not the page under it; so does Copy page link in the command bar opened over it
      // (⌘K), whose row names the Peek's page.
      let c = try ctx.unwrap(E2EDrivers.commands, "command driver")
      let peeked = try ctx.unwrap(peek(), "peek")
      let peekLink = try ctx.unwrap(peeked.state.url?.absoluteString, "the Peek's address")
      ctx.expect(peekLink != b.state.url?.absoluteString, "the Peek shows another page than the one under it")
      NSPasteboard.general.clearContents()
      await E2EInput.press("l", in: w)
      try await ctx.waitUntil("L: the Peek's link is copied", timeout: 3) { NSPasteboard.general.string(forType: .string) == peekLink }
      ctx.expect(peek() === peeked, "L: the Peek stays")
      NSPasteboard.general.clearContents()
      await E2EInput.press("k", modifiers: .command, in: w)
      try await ctx.waitUntil("⌘K: the command bar over the Peek", timeout: 3) { c.e2eIsCommandBarOpen }
      await E2EInput.type("copy page link", in: w)
      try await ctx.waitUntil("Copy page link is the first row", timeout: 5) { c.e2eCommandBarResults().first?.title == "Copy page link" }
      ctx.expectEqual(c.e2eCommandBarResults().first?.subtitle, peeked.state.title.isEmpty ? peekLink : peeked.state.title,
                      "its row names the Peek's page")
      await E2EInput.press(.returnKey, in: w)
      try await ctx.waitUntil("Copy page link: the Peek's link is copied", timeout: 3) {
        NSPasteboard.general.string(forType: .string) == peekLink
      }
      ctx.expect(peek() === peeked, "the command bar's Copy page link: the Peek stays")

      // 3. A click beside it closes it, no "Close pop-up?".
      let again = try ctx.unwrap(peek(), "peek")
      let shown = again.view.convert(again.view.bounds, to: nil)
      await E2EInput.click(at: NSPoint(x: shown.minX - 14, y: shown.midY), in: w)
      try await closedWithUndo("a click beside")

      // 4. D closes it (Modern).
      _ = try await open("#blank", "D")
      await E2EInput.press("d", in: w)
      try await closedWithUndo("D")

      // 4b. A plain click on a link to another site: Peek too; the pinned page stays where it was.
      _ = try await b.evaluateJavaScript("""
        (() => { const a = document.createElement('a'); a.id = 'other-site'; a.className = 'btn'; a.textContent = 'another site';
          const u = new URL('/popup/child.html?via=other', location.href);
          u.hostname = location.hostname === 'localhost' ? '127.0.0.1' : 'localhost';
          a.href = u.href; document.body.prepend(a); return u.href; })()
        """, userGesture: false)
      let pinnedAt = b.state.url
      _ = try await open("#other-site", "a plain click to another site")
      ctx.expectEqual(b.state.url, pinnedAt, "the locked page stays where it was")
      await E2EInput.press(.escape, in: w)
      try await closedWithUndo("Esc after a plain click")

      // 4c. A link through the site's own redirect to another site (Google's results: /goto?url=… answers 302): Peek.
      _ = try await b.evaluateJavaScript("""
        (() => { const a = document.createElement('a'); a.id = 'tracked'; a.className = 'btn'; a.textContent = 'tracked';
          const to = new URL('/popup/child.html?via=redirect', location.href);
          to.hostname = location.hostname === 'localhost' ? '127.0.0.1' : 'localhost';
          a.href = '/redirect?to=' + encodeURIComponent(to.href); document.body.prepend(a); return a.href; })()
        """, userGesture: false)
      _ = try await open("#tracked", "a click through the site's redirect")
      ctx.expectEqual(b.state.url, pinnedAt, "through a redirect: the locked page stays where it was")
      await E2EInput.press(.escape, in: w)
      try await closedWithUndo("Esc after a redirect")

      // 5. ⌥→ keeps it: a subpage of the pinned page, shown, with the Peek's own browser.
      let kept = try await open("#blank", "⌥→")
      await E2EInput.press(.rightArrow, modifiers: .option, in: w)
      try await ctx.waitUntil("⌥→: kept as a subpage", timeout: 4) { peek() == nil && children().count == 1 }
      let keptID = try ctx.unwrap(children().first, "kept page")
      try await ctx.waitUntil("⌥→: the kept page is shown", timeout: 4) { ctx.isDisplayed(d, w, keptID) }
      ctx.expect(d.e2eBrowser(tabID: keptID) === kept, "the Peek's browser: nothing reloaded")
      await d.e2eSelectTab(id: page)
      try await ctx.waitUntil("back on the locked page", timeout: 4) { ctx.isDisplayed(d, w, page) }

      // 6. Classic: ⌘W closes it, ⌘O keeps it.
      system.env.setMappingMode(.classic)
      _ = try await open("#blank", "⌘W")
      await E2EInput.press("w", modifiers: .command, in: w)
      try await ctx.waitUntil("⌘W: Peek closed, the locked page stays", timeout: 3) { peek() == nil && ctx.order(d, ws).contains(page) }
      ctx.expect(ctx.isDisplayed(d, w, page), "⌘W closed the Peek, not the page")
      _ = try await open("#blank", "⌘O")
      await E2EInput.press("o", modifiers: .command, in: w)
      try await ctx.waitUntil("⌘O: kept as a subpage", timeout: 4) { peek() == nil && children().count == 2 }
      system.env.setMappingMode(.modern)
      await d.e2eSelectTab(id: page)
      try await ctx.waitUntil("back on the locked page", timeout: 4) { ctx.isDisplayed(d, w, page) }

      // 7. ⌘-click on the pinned page: a background subpage, as before.
      try await ctx.waitUntil("⌘-click: the page is whole", timeout: 3) { whole() }
      let plainPoint = try await ctx.windowPoint(for: "#plain", handle: b)
      await E2EInput.click(at: plainPoint, in: w, modifiers: .command)
      do {
        try await ctx.waitUntil("⌘-click: a subpage", timeout: 6) { children().count == 3 }
      } catch {
        ctx.log("⌘-click at \(plainPoint): children \(children().count), peek \(peek() != nil), modal \(app.cards.top != nil), "
                + "page \(b.state.url?.path ?? "nil"), tabs \(ctx.order(d, ws).count), mods \(app.runtime.linkClickModifiers().rawValue)")
        throw error
      }
      ctx.expect(peek() == nil, "⌘-click: no Peek")

      // 8. The off switch: target=_blank opens a subpage again.
      app.preferences.peekPinnedPageLinks = false
      try await ctx.waitUntil("switched off: the page is whole", timeout: 3) { whole() }
      await E2EInput.click(at: try await ctx.windowPoint(for: "#blank", handle: b), in: w)
      try await ctx.waitUntil("switched off: a subpage", timeout: 6) { children().count == 4 }
      ctx.expect(peek() == nil, "switched off: no Peek")
      app.preferences.peekPinnedPageLinks = true
      await d.e2eSelectTab(id: page)
      try await ctx.waitUntil("back on the locked page", timeout: 4) { ctx.isDisplayed(d, w, page) }

      // 8b. The keys that leave the page work over a Peek (a user's report, 4 Dec 2026: ⌃Tab and ⌘T did nothing there).
      // The switcher called off keeps it; ⌃Tab let go on another page closes it with Undo, and that page has the
      // keyboard; Undo goes back to the locked page and opens it there again, for good; ⌘T closes it for a New Page.
      let resolver = try ctx.unwrap(system.resolver, "the key resolver")
      let switched = try await open("#blank", "⌃Tab")
      system.env.run(.recentPageNext, keyboardShortcut: true)
      try await ctx.waitUntil("⌃Tab: the switcher shows", timeout: 3) { system.env.recentPages.isOpen }
      system.env.recentPages.cancel()
      _ = await ctx.poll(timeout: 0.3) { !(peek() === switched && ctx.isDisplayed(d, w, page)) }
      ctx.expect(peek() === switched && ctx.isDisplayed(d, w, page), "the switcher called off: the Peek stays over its page")
      await E2EInput.press(.tab, modifiers: .control, in: w)
      try await ctx.waitUntil("⌃Tab: another page shows", timeout: 4) { d.e2eActiveTabID() != page }
      let other = try ctx.unwrap(d.e2eActiveTabID(), "the page gone to")
      try await ctx.waitUntil("⌃Tab: the Peek closed", timeout: 3) { peek() == nil && app.cards.top == nil }
      ctx.expect(app.toasts.visibleToasts.contains { $0.title == "Peek closed" && $0.action?.title == "Undo" }, "⌃Tab: “Peek closed” with Undo")
      try await ctx.waitUntil("⌃Tab: the page gone to has the keyboard", timeout: 3) {
        app.focusedTab?.id.uuidString == other && resolver.snapshot(for: w).isWebContent
      }
      await E2EInput.press("z", in: w)
      try await ctx.waitUntil("Undo: back on the locked page", timeout: 4) { d.e2eActiveTabID() == page && ctx.isDisplayed(d, w, page) }
      try await ctx.waitUntil("Undo: the Peek is back over it", timeout: 6) { peek()?.state.url?.path == "/popup/child.html" }
      _ = await ctx.poll(timeout: 0.6) { !(peek() != nil && app.focusedTab?.id.uuidString == page) }
      ctx.expect(peek() != nil && app.focusedTab?.id.uuidString == page, "Undo: the Peek stays over its page, which has the keyboard")
      await E2EInput.press("t", modifiers: .command, in: w)
      try await ctx.waitUntil("⌘T: the Peek closed", timeout: 4) { peek() == nil && app.cards.top == nil }
      try await ctx.waitUntil("⌘T: a New Page's search takes typing", timeout: 4) {
        if case .textField(true, _) = resolver.snapshot(for: w).responder { return true }
        return false
      }
      ctx.capture(w, "peek-command-t-new-page")
      await d.e2eSelectTab(id: page)
      try await ctx.waitUntil("back on the locked page", timeout: 4) { ctx.isDisplayed(d, w, page) }

      // 9. Unlocked, ⌘⌥-click peeks it; its split-screen button sends it to the side.
      tab.pinned = false
      @MainActor func sidePagesCount() -> Int { d.e2eWorkspaces().first { $0.id == ws }?.tabs.filter { $0.area == .side }.count ?? 0 }
      let sideBefore = sidePagesCount()
      let anyPage = try await open("#plain", modifiers: [.command, .option], "⌘⌥-click")
      ctx.expectEqual(sidePagesCount(), sideBefore, "⌘⌥-click: not Chromium's split view any more")
      let side = try ctx.unwrap(E2EViewFrames.frame("peek.sendToSide", in: w), "split-screen button")
      await E2EInput.click(at: NSPoint(x: side.midX, y: side.midY), in: w)
      @MainActor func sidePages() -> [String] { d.e2eWorkspaces().first { $0.id == ws }?.tabs.filter { $0.area == .side }.map(\.id) ?? [] }
      try await ctx.waitUntil("sent to the split screen, with the Peek's browser", timeout: 4) {
        peek() == nil && sidePages().count == sideBefore + 1 && sidePages().contains { d.e2eBrowser(tabID: $0) === anyPage }
      }

      // 10. Going to the side page closes a Peek over the main page, though the main page still shows; Undo brings it back
      // there. A Peek over the side page: going to the main page closes it; so does the split closing; Undo opens the split
      // and the Peek once the side page shows; with the split's open called off first, it doesn't come back, then or later.
      let sidePage = try ctx.unwrap(sidePages().first { d.e2eBrowser(tabID: $0) === anyPage }, "the side page")
      try await ctx.waitUntil("the side page shows", timeout: 4) { app.displayedSecondaryTab?.id.uuidString == sidePage }
      await d.e2eSelectTab(id: page)
      _ = try await open("#plain", modifiers: [.command, .option], "a Peek over the main page, the split open")
      await d.e2eSelectTab(id: sidePage)
      try await ctx.waitUntil("the side page gone to: the Peek closed", timeout: 3) { peek() == nil && app.cards.top == nil }
      ctx.expect(ctx.isDisplayed(d, w, page), "the main page still shows", "main pane \(d.e2eActiveTabID() ?? "none"), page \(page)")
      let sideFocused = await ctx.poll(timeout: 2, interval: 0.05) { app.focusedTab?.id.uuidString == sidePage }
      ctx.expect(sideFocused, "the side page has the keyboard",
                 "focused \(app.focusedTab?.id.uuidString ?? "none"), side \(sidePage), on \(String(describing: app.currentWorkspace?.liveState.focusedOn)), panel \(app.rightPanel.showing), hover \(app.rightPanel.showHover)")
      app.undo()
      try await ctx.waitUntil("Undo: the Peek is back over the main page", timeout: 6) { peek() != nil }
      try await ctx.waitUntil("Undo: the main page has the keyboard", timeout: 3) { app.focusedTab?.id.uuidString == page }
      await E2EInput.press(.escape, in: w)
      try await ctx.waitUntil("Esc: closed", timeout: 3) { peek() == nil && app.cards.top == nil }

      await E2EInput.click(at: try await ctx.windowPoint(for: "#next", handle: anyPage), in: w, modifiers: [.command, .option])
      try await ctx.waitUntil("a Peek over the side page", timeout: 6) { peek() != nil }
      // Going to the main page, which already shows (⌃Tab's usual pick): the Peek closes, and the main page keeps the
      // keyboard once it has gone (its going gives it back to the side page it was opened from).
      await d.e2eSelectTab(id: page)
      try await ctx.waitUntil("the main page gone to: the Peek over the side page closed", timeout: 3) { peek() == nil && app.cards.top == nil }
      await ctx.sleep(0.5)  // past where its going would give the keyboard back to the side page
      let mainHasKeys = app.focusedTab?.id.uuidString == page
        && app.browserHandle(containing: w.firstResponder ?? w).map { $0 === d.e2eBrowser(tabID: page) } == true
      ctx.expect(mainHasKeys, "the main page gone to has the keyboard",
                 "focused \(app.focusedTab?.id.uuidString ?? "none"), main \(page), on \(String(describing: app.currentWorkspace?.liveState.focusedOn))")
      await E2EInput.click(at: try await ctx.windowPoint(for: "#next", handle: anyPage), in: w, modifiers: [.command, .option])
      try await ctx.waitUntil("a Peek over the side page again", timeout: 6) { peek() != nil }
      app.effects.setSplitScreen(open: false)
      try await ctx.waitUntil("the split closed: the Peek over its page closed", timeout: 4) { peek() == nil && app.displayedSecondaryTab == nil }
      app.undo()
      try await ctx.waitUntil("Undo: the split shows the side page again", timeout: 4) { app.displayedSecondaryTab?.id.uuidString == sidePage }
      try await ctx.waitUntil("Undo: the Peek is back over it", timeout: 6) { peek() != nil }
      app.effects.setSplitScreen(open: false)
      try await ctx.waitUntil("the split closed again: the Peek closed", timeout: 4) { peek() == nil && app.displayedSecondaryTab == nil }
      app.undo()
      app.effects.setSplitScreen(open: false)   // the open called off before its step
      _ = await ctx.poll(timeout: 1.5) { peek() != nil }
      ctx.expect(peek() == nil, "the split's open called off: the Peek doesn't come back")
      app.effects.setSplitScreen(open: true)
      try await ctx.waitUntil("the split opens again", timeout: 4) { app.displayedSecondaryTab?.id.uuidString == sidePage }
      _ = await ctx.poll(timeout: 0.5) { peek() != nil }
      ctx.expect(peek() == nil, "nor later, when the side page shows")
    }

    s.test("peek stays with its page: Keep Peek open on, a real click on another page's row, ⌃Tab or another workspace parks it as it is (no toast, its row badged) and going back shows the same page at once with the keyboard; a click on the page behind or on empty sidebar space still closes it with Undo; an alert it raises while away waits and shows over it on return; turned off while away, it still comes back, then closes on the next switch",
           requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Peek stays", tree: [("page", []), ("other", [])])
      let away = try await ctx.workspace(d, "Peek away", tree: [("there", [])])
      let (page, other) = (t["page"], t["other"])
      let tab = try ctx.unwrap(UUID(uuidString: page).flatMap { app.library.tab(withID: $0) }, "page")
      await d.e2eSelectWorkspace(id: t.ws)
      try await ctx.clickRow(d, w, page)
      let b = try await ctx.readyBrowser(d, w, page, fixtureReady: false)
      try await ctx.loadFixture(b, "/popup/links.html")
      tab.pinned = true
      tab.pinnedURL = tab.url
      let keepOn = app.preferences.keepPeekOpen, pinnedOn = app.preferences.peekPinnedPageLinks
      app.preferences.keepPeekOpen = true
      app.preferences.peekPinnedPageLinks = true
      ctx.onCleanup {
        app.preferences.keepPeekOpen = keepOn
        app.preferences.peekPinnedPageLinks = pinnedOn
        PeekParking.drop(tab.id, app: app)
        if case .popup(let handle, _)? = app.cards.top { app.runtime.closePopup(handle); app.cards.topList.dismissPopup(browserID: handle.id) }
        tab.pinned = false
      }
      @MainActor func peek() -> (any BrowserHandle)? {
        guard case .popup(let handle, _)? = app.cards.top, app.runtime.isPeek(handle) else { return nil }
        return handle
      }
      @MainActor func open(_ step: String) async throws -> any BrowserHandle {
        try await ctx.waitUntil("\(step): the page is whole", timeout: 3) { b.view.superview?.layer?.mask == nil }
        await E2EInput.click(at: try await ctx.windowPoint(for: "#blank", handle: b), in: w)
        try await ctx.waitUntil("\(step): Peek shows", timeout: 6) { peek() != nil }
        let p = try ctx.unwrap(peek(), "peek")
        try await ctx.waitUntil("\(step): its page loads", timeout: 10) { p.state.url?.path == "/popup/child.html" && !p.state.isLoading }
        return p
      }
      @MainActor func noClosedToast() -> Bool { !app.toasts.visibleToasts.contains { $0.title == "Peek closed" } }
      /// Its page's row shows the Peek's badge.
      @MainActor func badged() -> Bool {
        func shows(_ v: NSView) -> Bool {
          if let badge = v as? PeekBadge, badge.tab === tab, !badge.isHiddenOrHasHiddenAncestor { return true }
          return v.subviews.contains(where: shows)
        }
        return (w.contentView?.superview ?? w.contentView).map(shows) ?? false
      }
      @MainActor func parkedAway(_ p: any BrowserHandle, _ step: String) async throws {
        try await ctx.waitUntil("\(step): parked with its page", timeout: 4) { peek() == nil && PeekParking.isParked(tab.id) }
        ctx.expect(noClosedToast(), "\(step): no “Peek closed”: nothing closed")
        ctx.expect(app.runtime.livePeek(of: tab) === p, "\(step): the same Peek lives on")
        ctx.expect(tab.liveState.peekFace != nil, "\(step): its page's row shows it")
        try await ctx.waitUntil("\(step): its badge on its page's row", timeout: 3) { badged() }
      }
      @MainActor func back(_ p: any BrowserHandle, _ step: String) async throws {
        try await ctx.waitUntil("\(step): the same Peek is back over its page", timeout: 4) { peek() === p && ctx.isDisplayed(d, w, page) }
        ctx.expect(!PeekParking.isParked(tab.id), "\(step): nothing left parked")
        try await ctx.waitUntil("\(step): no badge while it's over its page", timeout: 3) { !badged() }
        let kept = try await p.evaluateJavaScript("String(window.__kept)", userGesture: false)
        ctx.expect("\(kept ?? "")".contains("42"), "\(step): its page as it was left, not loaded again", "\(String(describing: kept))")
        try await ctx.waitUntil("\(step): the Peek has the keyboard", timeout: 3) {
          app.browserHandle(containing: w.firstResponder ?? w).map { $0 === p } == true
        }
      }

      // 1. A real click on another page's row goes through the Peek: the window goes there, the Peek waits with its page.
      let p = try await open("open")
      ctx.expect(!badged(), "open over its page: no badge, it's in sight")
      _ = try await p.evaluateJavaScript("window.__kept = 42", userGesture: false)
      try await ctx.clickRow(d, w, other)
      try await ctx.waitUntil("a row click: the other page shows", timeout: 4) { ctx.isDisplayed(d, w, other) }
      try await parkedAway(p, "a row click")
      try await ctx.clickRow(d, w, page)
      try await back(p, "its row clicked")

      // 2. ⌃Tab away and back.
      await E2EInput.press(.tab, modifiers: .control, in: w)
      try await ctx.waitUntil("⌃Tab: another page shows", timeout: 4) { d.e2eActiveTabID() != page }
      try await parkedAway(p, "⌃Tab")
      try await ctx.clickRow(d, w, page)
      try await back(p, "back after ⌃Tab")

      // 3. Another workspace and back.
      await d.e2eSelectWorkspace(id: away.ws)
      try await ctx.waitUntil("another workspace shows", timeout: 4) { d.e2eCurrentWorkspaceID() == away.ws }
      try await parkedAway(p, "another workspace")
      await d.e2eSelectWorkspace(id: t.ws)
      try await back(p, "its workspace again")

      // 4. An alert the Peek raises while it waits: it waits with it, named in the needs-you list, and shows over it on
      //    its return.
      try await ctx.clickRow(d, w, other)
      try await parkedAway(p, "before its alert")
      _ = try await p.evaluateJavaScript("setTimeout(() => alert('kept'), 50); 1", userGesture: false)
      try await ctx.waitUntil("its alert waits with it", timeout: 4) {
        PeekParking.list(for: tab.id)?.all.contains { if case .jsDialog = $0 { return true } else { return false } } == true
      }
      ctx.expect(PageCards.unseenQuestions().contains { $0.tabID == tab.id }, "the needs-you list names its page")
      ctx.expect(app.modals.current == nil, "nothing over the page shown")
      try await ctx.clickRow(d, w, page)
      try await ctx.waitUntil("back: the alert over the Peek", timeout: 4) {
        if case .jsDialog? = app.modals.current { return ModalCards.underQuestion(in: app.modals, app: app)?.peek.handle === p }
        return false
      }
      try await ctx.waitUntil("back: the alert's button shows", timeout: 6) { E2EViewFrames.frame("promptModal.button.Got it!", in: w) != nil }
      let gotIt = try ctx.unwrap(E2EViewFrames.frame("promptModal.button.Got it!", in: w), "the alert's button")
      await E2EInput.click(at: NSPoint(x: gotIt.midX, y: gotIt.midY), in: w)
      try await ctx.waitUntil("the alert answered: the Peek on top", timeout: 3) { peek() === p }

      // 5. A click on the page behind it still closes it, with Undo; so does one on the top bar.
      let card = p.view.convert(p.view.bounds, to: nil)
      await E2EInput.click(at: NSPoint(x: card.minX - 14, y: card.midY), in: w)
      try await ctx.waitUntil("a click on the page behind: closed", timeout: 3) { peek() == nil && app.cards.top == nil }
      ctx.expect(app.toasts.visibleToasts.contains { $0.title == "Peek closed" && $0.action?.title == "Undo" }, "“Peek closed” with Undo")
      ctx.expect(!PeekParking.isParked(tab.id) && tab.liveState.peekFace == nil, "nothing left of it on its row")
      let again = try await open("again")
      // Empty sidebar space well below the rows: no way to another page there.
      let lastRow = try ctx.unwrap(await ctx.rowFrame(d, other), "the last row")
      await E2EInput.click(at: NSPoint(x: lastRow.midX, y: lastRow.minY - 160), in: w)
      try await ctx.waitUntil("a click on empty sidebar space: closed", timeout: 3) { peek() == nil && app.runtime.livePeek(of: tab) == nil }
      ctx.expect(again.view.window == nil, "its card went")

      // 6. Turned off while it waits: it still comes back as it was, and closes, with Undo, the next time the window
      //    leaves its page.
      app.toasts.clearAll()   // the last close's "Peek closed"
      let late = try await open("before the switch goes off")
      _ = try await late.evaluateJavaScript("window.__kept = 42", userGesture: false)
      try await ctx.clickRow(d, w, other)
      try await parkedAway(late, "before the switch goes off")
      app.preferences.keepPeekOpen = false
      _ = await ctx.poll(timeout: 0.3) { !PeekParking.isParked(tab.id) }
      ctx.expect(PeekParking.isParked(tab.id), "turned off: the waiting Peek stays")
      try await ctx.clickRow(d, w, page)
      try await back(late, "turned off, back on its page")
      await E2EInput.press(.tab, modifiers: .control, in: w)
      try await ctx.waitUntil("turned off: ⌃Tab closes it", timeout: 4) { peek() == nil && app.runtime.livePeek(of: tab) == nil }
      ctx.expect(app.toasts.visibleToasts.contains { $0.title == "Peek closed" && $0.action?.title == "Undo" }, "turned off: “Peek closed” with Undo")
    }

    s.test("peek badge shots: a kept Peek on its page's row and on a favorite's tile, the Peek over its page, and its switch in Settings, light and dark, for review (DEW_E2E_PIXEL_2X=1 shoots at 2x)",
           requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try await PixelScreen.moveToTwoX(w, ctx)
      let savedFrame = w.frame
      if let screen = w.screen {
        let v = PixelScreen.area(screen)
        let size = NSSize(width: min(1120, v.width - 16), height: min(700, v.height - 16))
        w.setFrame(NSRect(x: v.minX + 8, y: v.maxY - size.height - 8, width: size.width, height: size.height), display: true)
      }
      let t = try await ctx.workspace(d, "Badge", tree: [("mail", []), ("calendar", []), ("music", []), ("inbox", []), ("roadmap", []),
                                                         ("notes", []), ("weather", [])])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "workspace")
      workspace.title = "Work"
      @MainActor func tab(_ name: String) throws -> BrowserTab {
        try ctx.unwrap(UUID(uuidString: t[name]).flatMap { app.library.tab(withID: $0) }, name)
      }
      let keepOn = app.preferences.keepPeekOpen, pinnedOn = app.preferences.peekPinnedPageLinks, scheme = app.colorScheme
      app.preferences.keepPeekOpen = true
      app.preferences.peekPinnedPageLinks = true
      let inbox = try tab("inbox"), mail = try tab("mail")
      ctx.onCleanup {
        app.preferences.keepPeekOpen = keepOn
        app.preferences.peekPinnedPageLinks = pinnedOn
        app.colorScheme = scheme
        mail.liveState.peekFace = nil
        PeekBadge.shownForShots.remove(mail.id)
        PeekParking.drop(inbox.id, app: app)
        if case .popup(let handle, _)? = app.cards.top { app.runtime.closePopup(handle); app.cards.topList.dismissPopup(browserID: handle.id) }
        inbox.pinned = false
        w.setFrame(savedFrame, display: true)
      }
      /// A letter on a colored squircle, as a site's icon.
      func icon(_ letter: String, _ color: String) -> String {
        "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 32 32'><rect width='32' height='32' rx='7' fill='\(color)'/>"
          + "<text x='16' y='23' font-size='19' text-anchor='middle' fill='white' font-family='Helvetica' font-weight='bold'>\(letter)</text></svg>"
      }
      /// The page's title and icon, and its heading and lines in place of the test page's own (`keepsPage`: above them, its
      /// links still there to click), so the shots read as real pages.
      @MainActor func dress(_ b: any BrowserHandle, _ title: String, _ letter: String, _ color: String, _ body: String,
                            keepsPage: Bool = false) async throws {
        let lines = (0..<6).map { i in "<div style='height:12px;border-radius:6px;background:#eceef1;margin:0 48px 16px;width:\(78 - i * 9)%'></div>" }.joined()
        let js = """
          (() => { document.title = \(ctx.jsString(title));
            document.querySelectorAll('link[rel~=icon]').forEach(e => e.remove());
            const l = document.createElement('link'); l.rel = 'icon'; l.href = 'data:image/svg+xml,' + encodeURIComponent(\(ctx.jsString(icon(letter, color))));
            document.head.appendChild(l);
            const h = '<h1 style="font:700 30px -apple-system;margin:44px 48px 10px;color:#111">' + \(ctx.jsString(title)) + '</h1><p style="font:17px/1.5 -apple-system;margin:0 48px 32px;color:#555;max-width:620px">' + \(ctx.jsString(body)) + '</p>' + \(ctx.jsString(lines));
            document.documentElement.style.background = '#fff';
            document.body.style.cssText = 'margin:0;background:#fff';
            if (\(keepsPage ? "true" : "false")) { const d = document.createElement('div'); d.innerHTML = h; document.body.prepend(d); } else { document.body.innerHTML = h; }
            return 1; })()
          """
        _ = try await b.evaluateJavaScript(js, userGesture: false)
      }
      @MainActor func open(_ name: String, _ title: String, _ letter: String, _ color: String, _ body: String) async throws -> any BrowserHandle {
        try await ctx.clickRow(d, w, t[name])
        let b = try await ctx.readyBrowser(d, w, t[name], fixtureReady: false)
        try await dress(b, title, letter, color, body)
        let page = try tab(name)
        try await ctx.waitUntil("\(name): its title", timeout: 6) { page.titleForTabRow == title }
        _ = await ctx.poll(timeout: 4, interval: 0.1) { page.liveState.faviconImage != nil }
        return b
      }
      // Three pages that become favorites (once another page shows: the one shown would open as its favorite), then the
      // pages.
      Self.isolatePrivateFavoriteFixtures(ctx, app)
      let favoritesBefore = Set(app.library.allFavorites.map(\.id))
      ctx.onCleanup { Self.removeFavorites(app, except: favoritesBefore) }
      for (name, title, letter, color) in [("mail", "Mail", "M", "#2563eb"), ("calendar", "Calendar", "C", "#dc2626"), ("music", "Music", "♪", "#db2777")] {
        _ = try await open(name, title, letter, color, "")
      }
      for (name, title, letter, color, body) in [
        ("roadmap", "Q1 roadmap", "D", "#16a34a", "Ship the new sidebar, then sync for teams. Owners and dates are in the table below."),
        ("notes", "Standup notes", "N", "#7c3aed", "Monday: the Peek work is in review. Tuesday: captures for the design pass."),
        ("weather", "San Francisco weather", "W", "#ea580c", "Fog in the morning, clearing by noon. High of 61°F."),
      ] { _ = try await open(name, title, letter, color, body) }
      for name in ["mail", "calendar", "music"] where app.actions.favoritePlacesLeft >= 1 {
        let favorite = try tab(name)
        ctx.expect(app.actions.makeFavorite(favorite), "\(name): a favorite")
      }
      await d.e2eSelectWorkspace(id: t.ws)
      try await ctx.waitUntil("back in the workspace", timeout: 3) { d.e2eCurrentWorkspaceID() == t.ws }
      // Inbox: a pinned page whose link opens in a Peek.
      try await ctx.clickRow(d, w, t["inbox"])
      let b = try await ctx.readyBrowser(d, w, t["inbox"], fixtureReady: false)
      try await ctx.loadFixture(b, "/popup/links.html")
      inbox.pinned = true
      inbox.pinnedURL = inbox.url
      let inboxLine = "Your trip to Tokyo is confirmed. Flight details are in the email from Air Travel."
      try await dress(b, "Inbox", "A", "#0ea5e9", inboxLine, keepsPage: true)
      try await ctx.waitUntil("inbox: its title", timeout: 6) { inbox.titleForTabRow == "Inbox" }
      _ = await ctx.poll(timeout: 4, interval: 0.1) { inbox.liveState.faviconImage != nil }
      await E2EInput.click(at: try await ctx.windowPoint(for: "#blank", handle: b), in: w)
      @MainActor func peek() -> (any BrowserHandle)? {
        guard case .popup(let handle, _)? = app.cards.top, app.runtime.isPeek(handle) else { return nil }
        return handle
      }
      try await ctx.waitUntil("the Peek shows", timeout: 6) { peek() != nil }
      let p = try ctx.unwrap(peek(), "peek")
      try await ctx.waitUntil("its page loads", timeout: 10) { p.state.url?.path == "/popup/child.html" && !p.state.isLoading }
      try await dress(p, "Your trip to Tokyo", "T", "#f59e0b", "Flight AT 837, San Francisco to Tokyo. Departs 11:05 AM, seat 32A.")
      try await dress(b, "Inbox", "A", "#0ea5e9", inboxLine)   // its link clicked: the test page's links go too
      try await ctx.waitUntil("the Peek's icon on its face", timeout: 6) { inbox.liveState.peekFace?.image != nil }
      try await self.windowAtRest(ctx, "the Peek's face settled", in: w)
      @MainActor func shoot(_ name: String) async throws {
        for (look, label) in [(ColorSchemeSetting.light, "light"), (.dark, "dark")] {
          app.colorScheme = look
          try await self.waitAppearance(ctx, in: w, dark: look == .dark)
          ctx.capture(w, "badge-\(name)-\(label)")
        }
        app.colorScheme = scheme
        _ = await ctx.poll(timeout: 2) { w.contentView.map { UISuites.layersAtRest(in: $0) } ?? true }
      }
      try await shoot("peek-open")
      // Away to another page: the Peek waits, its page's row shows it. The Mail favorite with a Peek too (the same face, a
      // look only: its badge reads the face as a row's does, shown as a waiting one's).
      try await ctx.clickRow(d, w, t["roadmap"])
      try await ctx.waitUntil("parked with its page", timeout: 4) { peek() == nil && PeekParking.isParked(inbox.id) }
      PeekBadge.shownForShots.insert(mail.id)
      mail.liveState.peekFace = inbox.liveState.peekFace
      try await self.windowAtRest(ctx, "parked, its row badged", in: w)
      try await shoot("kept")
      // Its switch in Settings › Pages & Links.
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      env.modals.present(.accountPreferences(.pagesAndLinks))
      _ = try await ctx.visibleControl("preferences.toggle.Keep Peek open when switching pages", in: w, "the switch",
                                       scrollingIn: "preferences.pagesAndLinks.list")
      // A little further, so its line and the group's end show too.
      if let list = E2EViewFrames.frame("preferences.pagesAndLinks.list", in: w) {
        E2EInput.scroll(dy: -160, at: NSPoint(x: list.midX, y: list.midY), in: w)
      }
      try await self.windowAtRest(ctx, "the setting scrolled into view", in: w)
      try await shoot("setting")
      env.modals.dismiss()
    }

    s.test("peek open: a plain click to another site shows its card before Chromium makes its browser (DEW_PEEK_OPEN_OLD=1: made first), its page loads in it where it opened, and Undo brings it back the same way",
           requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let old = ProcessInfo.processInfo.environment["DEW_PEEK_OPEN_OLD"] == "1"
      let t = try await ctx.workspace(d, "Peek open", tree: [("page", [])])
      let page = t["page"]
      let tab = try ctx.unwrap(UUID(uuidString: page).flatMap { app.library.tab(withID: $0) }, "page")
      try await ctx.clickRow(d, w, page)
      let b = try await ctx.readyBrowser(d, w, page, fixtureReady: false)
      try await ctx.loadFixture(b, "/popup/links.html")
      tab.pinned = true
      tab.pinnedURL = tab.url
      let pinnedOn = app.preferences.peekPinnedPageLinks
      app.preferences.peekPinnedPageLinks = true
      // At each commit: the first one with a Peek up, and whether its page's Chromium view was in it then.
      var firstCommit: (at: CFTimeInterval, chromium: Bool, url: URL?)?
      // And the first commit with its Chromium view in it (made): its address then, before its page commits.
      var madeURL: URL??
      @MainActor func peek() -> (any BrowserHandle)? {
        guard case .popup(let handle, _)? = app.cards.top, app.runtime.isPeek(handle) else { return nil }
        return handle
      }
      @MainActor func hasChromium(_ v: NSView) -> Bool {
        NSStringFromClass(type(of: v)).contains("WebContentsViewCocoa") || v.subviews.contains { hasChromium($0) }
      }
      let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue,
                                                         true, 2_500_000) { _, _ in
        MainActor.assumeIsolated {
          guard let p = peek(), p.view.window === w, p.view.bounds.width > 0 else { return }
          if firstCommit == nil { firstCommit = (CACurrentMediaTime(), hasChromium(p.view), p.state.url) }
          if madeURL == nil, hasChromium(p.view) { madeURL = .some(p.state.url) }
        }
      }
      CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
      ctx.onCleanup {
        CFRunLoopObserverInvalidate(observer)
        app.preferences.peekPinnedPageLinks = pinnedOn
        tab.pinned = false
        if case .popup(let handle, _)? = app.cards.top { app.runtime.closePopup(handle); app.cards.topList.dismissPopup(browserID: handle.id) }
      }
      _ = try await b.evaluateJavaScript("""
        (() => { const a = document.createElement('a'); a.id = 'other-site'; a.className = 'btn'; a.textContent = 'another site';
          const u = new URL('/popup/child.html?via=open', location.href);
          u.hostname = location.hostname === 'localhost' ? '127.0.0.1' : 'localhost';
          a.href = u.href; document.body.prepend(a); return u.href; })()
        """, userGesture: false)
      let point = try await ctx.windowPoint(for: "#other-site", handle: b)
      let pinnedAt = b.state.url
      @MainActor func whole() -> Bool { b.view.superview?.layer?.mask == nil }

      /// Opens it (`step`; `open` clicks or undoes) and checks it: shown, made when the arm says, loaded where it opened.
      @MainActor func opened(_ step: String, _ open: () async -> Void) async throws -> Double {
        try await ctx.waitUntil("\(step): the page is whole", timeout: 3) { whole() && peek() == nil }
        try await self.windowAtRest(ctx, "\(step): the page settled", in: w)
        firstCommit = nil
        madeURL = nil
        let t0 = CACurrentMediaTime()
        await open()
        try await ctx.waitUntil("\(step): Peek shows", timeout: 6) { firstCommit != nil }
        let first = try ctx.unwrap(firstCommit, "first commit")
        let ms = (first.at - t0) * 1000
        if old {
          ctx.expect(first.chromium, "\(step): DEW_PEEK_OPEN_OLD=1: its browser was made before the card's first frame")
        } else {
          ctx.expect(!first.chromium, "\(step): the card's first frame came before Chromium made its browser")
        }
        // Its address is known from the start and kept when its browser is made (closed before its page commits, Undo
        // still has it).
        ctx.expect(first.url?.query()?.contains("via=open") == true, "\(step): the Peek's address is set at its first frame",
                   "\(first.url?.absoluteString ?? "nil")")
        try await ctx.waitUntil("\(step): its browser is made", timeout: 6) { madeURL != nil }
        let made = madeURL.flatMap { $0 }
        ctx.expect(made?.query()?.contains("via=open") == true, "\(step): the Peek's address is kept when its browser is made",
                   "\(made?.absoluteString ?? "nil")")
        let p = try ctx.unwrap(peek(), "peek")
        try await ctx.waitUntil("\(step): its page loads in it", timeout: 10) {
          p.state.url?.query()?.contains("via=open") == true && !p.state.isLoading && hasChromium(p.view)
        }
        try await ctx.waitUntil("\(step): its buttons show", timeout: 3) { E2EViewFrames.frame("peek.close", in: w) != nil }
        try await ctx.waitUntil("\(step): it opened like an eye: its mask is gone", timeout: 3) { p.view.superview?.layer?.mask == nil }
        try await self.windowAtRest(ctx, "\(step): the Peek settled", in: w)
        // The page fills its card; Chromium's view fills the page (made at the card's size, or resized to it).
        let card = p.view.convert(p.view.bounds, to: nil)
        let container = try ctx.unwrap(b.view.superview, "the locked page's container")
        let pageCard = container.convert(container.bounds, to: nil)
        ctx.expect(abs((card.minX - pageCard.minX) - (pageCard.maxX - card.maxX)) < 3 && card.minX - pageCard.minX > 40,
                   "\(step): centered over the page", "card \(card) page \(pageCard)")
        let size = (try? await p.evaluateJavaScript("[innerWidth, innerHeight].join('x')")) ?? nil
        let wh = (size ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "\"")).split(separator: "x").compactMap { Double($0) }
        ctx.expect(wh.count == 2 && abs(wh[0] - card.width) <= 1.5 && abs(wh[1] - card.height) <= 1.5,
                   "\(step): the page is laid out at its card's size", "page \(size ?? "-") card \(card.size)")
        ctx.expectEqual(b.state.url, pinnedAt, "\(step): the locked page stays where it was")
        ctx.log("\(step): click → the card's first commit \(Int(ms)) ms (\(old ? "browser made first" : "browser made after it"))")
        return ms
      }

      var times: [Double] = []
      for round in 1...3 {
        times.append(try await opened("click \(round)") { await E2EInput.click(at: point, in: w) })
        if round == 3 { ctx.capture(w, "peek-open-other-site") }
        await E2EInput.press(.escape, in: w)
        try await ctx.waitUntil("click \(round): Peek closed", timeout: 3) { peek() == nil && app.cards.top == nil }
      }
      // Undo makes it again the same way (`showInPeek`).
      ctx.expect(app.toasts.visibleToasts.contains { $0.title == "Peek closed" && $0.action?.title == "Undo" }, "“Peek closed” with Undo")
      times.append(try await opened("Undo") { await E2EInput.press("z", in: w) })
      await E2EInput.press(.escape, in: w)
      try await ctx.waitUntil("Undo: Peek closed", timeout: 3) { peek() == nil }
      let sorted = times.sorted()
      ctx.metric("peek.open.first_commit_ms", sorted[sorted.count / 2])
      ctx.expect(ctx.children(d, t.ws, of: page).isEmpty, "nothing left behind")
    }

    s.test("peek perf: it opens as smoothly as a new page and closes without a hitch, its page behind doesn't resize, its buttons' tooltips show on time",
           requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Peek perf", tree: [("page", [])])
      let page = t["page"]
      let tab = try ctx.unwrap(UUID(uuidString: page).flatMap { app.library.tab(withID: $0) }, "page")
      try await ctx.clickRow(d, w, page)
      let b = try await ctx.readyBrowser(d, w, page, fixtureReady: false)
      try await ctx.loadFixture(b, "/popup/links.html")
      tab.pinned = true
      tab.pinnedURL = tab.url
      let pinnedOn = app.preferences.peekPinnedPageLinks
      app.preferences.peekPinnedPageLinks = true
      ctx.onCleanup {
        app.preferences.peekPinnedPageLinks = pinnedOn
        tab.pinned = false
        if case .popup(let handle, _)? = app.cards.top { app.runtime.closePopup(handle); app.cards.topList.dismissPopup(browserID: handle.id) }
      }
      @MainActor func peek() -> (any BrowserHandle)? {
        guard case .popup(let handle, _)? = app.cards.top, app.runtime.isPeek(handle) else { return nil }
        return handle
      }
      @MainActor func whole() -> Bool { b.view.superview?.layer?.mask == nil }
      let pageFrame = b.view.convert(b.view.bounds, to: nil)
      let point = try await ctx.windowPoint(for: "#blank", handle: b)
      // Each open is timed for a second from its click, a Peek's and, with the switch off, a new page's: the browser a
      // link opens in costs a long frame or two either way (Chromium creating it); the Peek's eye, cut-back, blur and
      // shadow must add no more than a frame or two to that.
      @MainActor func timed(_ open: () async throws -> Void) async throws -> (worst: Double, excess: Double) {
        let timer = E2EFrameTimer()
        timer.start(on: try ctx.unwrap(w.contentView, "content view"))
        try await open()
        await ctx.sleep(1)  // the frames timed through the opening
        let frames = timer.stop()
        return (frames.max() ?? 0, frames.reduce(0) { $0 + max(0, $1 - timer.refreshMs) })
      }
      var peeks: [(worst: Double, excess: Double)] = [], pages: [(worst: Double, excess: Double)] = [], closes: [Double] = []
      var resized = false
      for round in 1...5 {
        try await ctx.waitUntil("round \(round): the page is whole", timeout: 3) { whole() }
        peeks.append(try await timed {
          await E2EInput.click(at: point, in: w)
          try await ctx.waitUntil("round \(round): Peek shows", timeout: 6) { peek() != nil }
        })
        resized = resized || b.view.convert(b.view.bounds, to: nil) != pageFrame
        closes.append(try await timed {
          await E2EInput.press(.escape, in: w)
          try await ctx.waitUntil("round \(round): Peek closed", timeout: 3) { peek() == nil }
        }.excess)
      }
      app.preferences.peekPinnedPageLinks = false
      for round in 1...3 {
        try await ctx.waitUntil("page \(round): back on the locked page", timeout: 4) { ctx.isDisplayed(d, w, page) && whole() }
        let before = ctx.children(d, t.ws, of: page).count
        pages.append(try await timed {
          await E2EInput.click(at: point, in: w)
          try await ctx.waitUntil("page \(round): a subpage shows", timeout: 6) {
            ctx.children(d, t.ws, of: page).count == before + 1 && !ctx.isDisplayed(d, w, page)
          }
        })
        await d.e2eSelectTab(id: page)
      }
      app.preferences.peekPinnedPageLinks = true
      try await ctx.waitUntil("back on the locked page", timeout: 4) { ctx.isDisplayed(d, w, page) && whole() }
      func median(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }
      let peekWorst = median(peeks.map { $0.worst }), peekExcess = median(peeks.map { $0.excess })
      let pageWorst = median(pages.map { $0.worst }), pageExcess = median(pages.map { $0.excess })
      ctx.metric("peek.open.worst_ms", peekWorst)
      ctx.metric("peek.open.dropped_ms", peekExcess)
      ctx.metric("peek.close.dropped_ms", median(closes))
      ctx.metric("page.open.worst_ms", pageWorst)
      ctx.metric("page.open.dropped_ms", pageExcess)
      ctx.log("Peek: worst \(Int(peekWorst)) ms, dropped \(Int(peekExcess)) ms (\(peeks.map { Int($0.excess) })); closing dropped \(Int(median(closes))) ms; "
              + "a new page: worst \(Int(pageWorst)) ms, dropped \(Int(pageExcess)) ms (\(pages.map { Int($0.excess) }))")
      ctx.expect(!resized, "the page behind never moved or resized")
      ctx.expect(peekWorst <= pageWorst + 34, "opening a Peek: its longest frame is no longer than a new page's, give or take two",
                 "Peek \(Int(peekWorst)) ms, page \(Int(pageWorst)) ms")
      ctx.expect(peekExcess <= pageExcess + 50, "opening a Peek drops no more than a new page does, give or take three frames",
                 "Peek \(Int(peekExcess)) ms, page \(Int(pageExcess)) ms")
      ctx.expect(median(closes) <= 50, "closing it drops three frames at most", "\(closes.map { Int($0) })")

      // Its buttons' tooltips: on the button's left (above would cover the button over it), 0.3 s after the pointer
      // rests on it. The pointer comes onto the button from the link: a click doesn't move the real pointer, which an
      // earlier launch can have left where the button shows, and a hover to where the pointer already is starts none.
      await E2EInput.hover(to: point, in: w)
      await E2EInput.click(at: point, in: w)
      try await ctx.waitUntil("Peek shows for the tooltip", timeout: 6) { peek() != nil }
      try await ctx.waitUntil("its buttons show", timeout: 3) { E2EViewFrames.frame("peek.keep", in: w) != nil }
      try await self.windowAtRest(ctx, "the Peek and its buttons settled", in: w)
      let keep = try ctx.unwrap(E2EViewFrames.frame("peek.keep", in: w), "keep button")
      let hovered = CACurrentMediaTime()
      await E2EInput.hover(to: NSPoint(x: keep.midX, y: keep.midY), in: w)
      @MainActor func tip() -> NSWindow? { w.childWindows?.first { $0.isVisible && $0 is ToolTipWindow } }
      do {
        try await ctx.waitUntil("the keep button's tooltip shows", timeout: 3) { tip() != nil }
      } catch {
        // A tooltip shows only while Dew is the active app, with nothing over the button: say what held it back.
        ctx.log("no tooltip: app active \(NSApp.isActive), window key \(w.isKeyWindow), front \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"); last refusal: \(DewToolTipCenter.shared.lastRefusal)")
        if let other = UISuites.otherWindowTakingPointer(w, keep) { throw E2EEnvBlocked(description: "keep button: \(other)") }
        throw error
      }
      let delay = (CACurrentMediaTime() - hovered) * 1000
      ctx.metric("peek.tooltip_ms", delay)
      ctx.log("tooltip after \(Int(delay)) ms")
      ctx.expect(delay < 700, "the tooltip shows on time (0.3 s, not later)", "\(Int(delay)) ms")
      let bubble = try ctx.unwrap((tip() as? ToolTipWindow)?.layout?.bubble, "tooltip")
      let keepOnScreen = w.convertToScreen(keep)
      ctx.expect(bubble.maxX <= keepOnScreen.minX - DewToolTipMetrics.gap + 1 && abs(bubble.midY - keepOnScreen.midY) < 1,
                 "on the button's left, level with it", "bubble \(bubble) button \(keepOnScreen)")
      // Faded in: the bubble beside Peek's buttons. Our own windows only (the bubble's and the main window): a capture of
      // the screen asks macOS for screen-capture approval, which a new build's first run raised on the test Macs.
      if let tipWindow = tip() { try await self.windowAtRest(ctx, "the tooltip faded in", in: tipWindow) }
      if let tipWindow = tip(), let image = E2ECapture.windowsImage([CGWindowID(tipWindow.windowNumber), CGWindowID(w.windowNumber)]),
         let png = E2ECapture.pngData(image) {
        ctx.attach(png, name: "tooltip-peek-keep.png", allowedWhenPrivate: E2EPrivacy.keepsCaptures)
      }
    }

    // A pop-up the Peek's page opens (a sized window.open, as Apple Pay's code window, a checkout's or a sign-in's) shows
    // over the Peek, in its list; its page keeps its link to the Peek. "Close pop-up?" and the pop-up's own questions (an
    // alert, a passkey) show over the pop-up and the Peek, both still drawn under them. It closes with the Peek; kept as a
    // page, the Peek hands it to that page. Before, it went on the page under the Peek: hidden until the Peek closed; then
    // its questions did, and "Close pop-up?" hid the Peek and the pop-up, which showed blank for a moment after Cancel.
    s.test("peek: a pop-up its page opens shows over it and closes with it; the page stays linked to its Peek; Close pop-up? and its own and the Peek's questions show over the Peek; keeping the Peek as a page takes the pop-up along",
           timeout: 120, requires: [.shellDriver, .fixtures, .realEngine, .captures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Peek pop-ups", tree: [("page", [])])
      let page = t["page"]
      let tab = try ctx.unwrap(UUID(uuidString: page).flatMap { app.library.tab(withID: $0) }, "page")
      try await ctx.clickRow(d, w, page)
      let b = try await ctx.readyBrowser(d, w, page, fixtureReady: false)
      try await ctx.loadFixture(b, "/popup/links.html")
      tab.pinned = true
      tab.pinnedURL = tab.url
      let pinnedOn = app.preferences.peekPinnedPageLinks
      app.preferences.peekPinnedPageLinks = true
      var kept: BrowserTab?
      var p0: (any BrowserHandle)?
      ctx.onCleanup {
        app.preferences.peekPinnedPageLinks = pinnedOn
        tab.pinned = false
        for modal in app.modals.all.reversed() where !modal.isPopup { app.modals.remove(id: modal.id); ModalPresenter.answerDefault(modal) }
        for list in [PageCards.existingPresenter(for: tab.id), kept.flatMap { PageCards.existingPresenter(for: $0.id) }, app.modals].compactMap({ $0 }) {
          for case .popup(let h, _) in list.stack.reversed() { app.runtime.closePopup(h); list.dismissPopup(browserID: h.id) }
        }
        await d.e2eDeleteWorkspace(id: t.ws)
      }
      @MainActor func peek() -> (any BrowserHandle)? {
        for case .popup(let h, _) in app.modals.stack.reversed() where app.runtime.isPeek(h) { return h }
        return nil
      }
      @MainActor func popup(besides p: any BrowserHandle) -> (any BrowserHandle)? {
        for list in [app.modals, PageCards.existingPresenter(for: tab.id)].compactMap({ $0 }) {
          for case .popup(let h, _) in list.stack where h.id != p.id && !app.runtime.isPeek(h) { return h }
        }
        return nil
      }
      /// A click at the middle of `h`'s page lands on it: nothing covers it.
      @MainActor func onTop(_ h: any BrowserHandle) -> Bool {
        guard h.view.window === w, let content = w.contentView else { return false }
        let r = h.view.convert(h.view.bounds, to: nil)
        return content.hitTest(content.convert(NSPoint(x: r.midX, y: r.midY), from: nil))?.isDescendant(of: h.view) == true
      }
      @MainActor func topIs(_ h: any BrowserHandle) -> Bool {
        if case .popup(let top, _)? = app.modals.current { return top === h } else { return false }
      }
      @MainActor func frame(_ step: String, _ id: String) async throws -> NSRect {
        try await ctx.waitUntil(step, timeout: 6) { E2EViewFrames.frame(id, in: w) != nil }
        return try ctx.unwrap(E2EViewFrames.frame(id, in: w), step)
      }
      /// The Peek and `popup` are still drawn under the question on top of the window's list.
      @MainActor func drawnUnderQuestion(_ popup: any BrowserHandle, _ step: String) {
        ctx.expect(app.cards.windowPeek?.handle === p0, "\(step): the Peek is still drawn, under the question")
        ctx.expect(ModalCards.underQuestion(in: app.modals, app: app)?.popup?.handle === popup, "\(step): the pop-up is still drawn, under the question")
        ctx.expect(p0?.view.window === w && popup.view.window === w, "\(step): both pages still in the window")
        ctx.expect(!onTop(popup), "\(step): a click on the pop-up goes to the question's dim")
        ctx.expect(PageCards.existingPresenter(for: tab.id)?.current == nil, "\(step): nothing on the page under the Peek")
      }
      @MainActor func pageHasPopupCard(_ id: UUID) -> Bool {
        PageCards.existingPresenter(for: id)?.stack.contains { $0.isPopup } == true
      }
      /// What a click at `point` (window points) lands on.
      @MainActor func hit(at point: NSPoint) -> NSView? {
        guard let content = w.contentView else { return nil }
        return content.hitTest(content.superview?.convert(point, from: nil) ?? point)
      }
      /// A spot on the Peek's page beside `popup`'s card (and its bar): on the Peek, not on the pop-up.
      @MainActor func onPeekBeside(_ popup: any BrowserHandle, _ step: String) throws -> NSPoint {
        let peekRect = try ctx.unwrap(p0, "\(step): the Peek").view.convert(p0!.view.bounds, to: nil).insetBy(dx: 16, dy: 16)
        let spots = (0..<49).map { i in
          NSPoint(x: peekRect.minX + peekRect.width * CGFloat(i % 7) / 6, y: peekRect.minY + peekRect.height * CGFloat(i / 7) / 6)
        }
        let beside = spots.filter { spot in
          !sequence(first: hit(at: spot), next: { $0?.superview }).contains { $0 is PopupStack }
        }
        ctx.log("\(step): Peek \(NSStringFromRect(peekRect)), pop-up page \(NSStringFromRect(popup.view.convert(popup.view.bounds, to: nil))), \(beside.count) of 49 spots beside it")
        return try ctx.unwrap(beside.first, "\(step): a spot on the Peek beside the pop-up")
      }
      /// The Peek dimmed under the pop-up over it: its dim covers its page and takes a click on it.
      @MainActor func peekDimmed(_ spot: NSPoint, _ step: String) {
        let dim = E2EViewFrames.frame("peek.popupDim", in: w)
        let peekRect = p0.map { $0.view.convert($0.view.bounds, to: nil) } ?? .zero
        ctx.expect(dim.map { $0.insetBy(dx: -1, dy: -1).contains(peekRect) } == true, "\(step): the Peek is dimmed under the pop-up",
                   "dim \(dim.map(NSStringFromRect) ?? "none"), Peek \(NSStringFromRect(peekRect))")
        let landed = hit(at: spot)
        ctx.expect(landed?.isDescendant(of: p0!.view) != true, "\(step): a click on the Peek beside the pop-up doesn't reach its page",
                   landed.map { String(describing: type(of: $0)) } ?? "nothing")
      }
      /// A mark on the Peek's page for each press that reaches it (a red wash with a count, so a capture shows it).
      @MainActor func markClicks(_ h: any BrowserHandle) async throws {
        _ = try await ctx.js(h, """
          (document.addEventListener('mousedown', () => { window.__peekClicks = (window.__peekClicks || 0) + 1;
            const m = document.getElementById('peek-clicked') || document.body.appendChild(Object.assign(document.createElement('div'), { id: 'peek-clicked' }));
            m.style.cssText = 'position:fixed;inset:0;background:rgba(255,0,0,.35);font:bold 40px system-ui;color:#fff;display:flex;align-items:center;justify-content:center;pointer-events:none';
            m.textContent = 'The Peek got a click (' + window.__peekClicks + ')' }, true),
           document.addEventListener('mousemove', () => { window.__peekMoves = (window.__peekMoves || 0) + 1 }, true), true)
          """)
      }
      @MainActor func peekClicks(_ h: any BrowserHandle) async -> Double { (try? await ctx.js(h, "window.__peekClicks || 0"))?.double ?? -1 }
      /// The pointer moved over `spot` (from a little beside it): how many moves `h`'s page saw.
      @MainActor func movesSeen(_ h: any BrowserHandle, hovering spot: NSPoint) async -> Double {
        let before = (try? await ctx.js(h, "window.__peekMoves || 0"))?.double ?? 0
        for dx in stride(from: -24.0, through: 24.0, by: 6.0) { await E2EInput.hover(to: NSPoint(x: spot.x + dx, y: spot.y), in: w) }
        await ctx.sleep(0.3)  // the moves reach the page, if they do, before its count is read
        return ((try? await ctx.js(h, "window.__peekMoves || 0"))?.double ?? 0) - before
      }
      @MainActor func openPeek(_ step: String) async throws -> any BrowserHandle {
        try await ctx.waitUntil("\(step): the page is whole", timeout: 3) { b.view.superview?.layer?.mask == nil }
        await E2EInput.click(at: try await ctx.windowPoint(for: "#blank", handle: b), in: w)
        try await ctx.waitUntil("\(step): Peek shows", timeout: 6) { peek() != nil }
        let p = try ctx.unwrap(peek(), "\(step): the Peek")
        try await ctx.waitUntil("\(step): its page loads", timeout: 10) { p.state.url?.path == "/popup/child.html" && !p.state.isLoading }
        // Opened all the way (its mask gone, its buttons in), so a click lands where the page shows it.
        try await ctx.waitUntil("\(step): it opened", timeout: 3) {
          p.view.superview?.layer?.mask == nil && E2EViewFrames.frame("peek.close", in: w) != nil
        }
        try await self.windowAtRest(ctx, "\(step): the Peek settled", in: w)
        // A button opening a pop-up the size Apple Pay's code window asks for, as its SDK does in its "window" mode.
        _ = try await ctx.js(p, """
          (() => { const a = document.createElement('button'); a.id = 'pay'; a.textContent = 'Pay'; a.style.cssText = 'font-size:28px;padding:16px';
            a.onclick = () => (window.__payClicks = (window.__payClicks || 0) + 1, window.open(new URL('/popup/child.html?via=peek-popup', location.href).href, 'apple-pay-code',
              'width=640,height=617,toolbar=no,menubar=no'));
            document.body.prepend(a); return true; })()
          """)
        return p
      }
      @MainActor func openPopup(from p: any BrowserHandle, _ step: String) async throws -> any BrowserHandle {
        // A first click into a page just shown can be lost (as `E2EContext.click` retries): once more, said in the log.
        let clicksBefore = (try? await ctx.js(p, "window.__payClicks || 0"))?.double ?? 0
        await E2EInput.click(at: try await ctx.windowPoint(for: "#pay", handle: p), in: w)
        let saw = await ctx.poll(timeout: 1) { ((try? await ctx.js(p, "window.__payClicks || 0"))?.double ?? 0) > clicksBefore }
        if !saw {
          ctx.log("\(step): the click on Pay was lost; clicked again")
          await E2EInput.click(at: try await ctx.windowPoint(for: "#pay", handle: p), in: w)
        }
        do {
          try await ctx.waitUntil("\(step): the pop-up opens", timeout: 8) { popup(besides: p) != nil }
        } catch {
          ctx.log("\(step): the Peek's page saw \((try? await ctx.js(p, "window.__payClicks || 0"))?.brief() ?? "?") click(s)")
          ctx.capture(w, "failure-\(step)-no-popup")
          throw error
        }
        let h = try ctx.unwrap(popup(besides: p), "\(step): the pop-up")
        try await ctx.waitUntil("\(step): its page loads", timeout: 10) { h.state.url?.query()?.contains("peek-popup") == true && !h.state.isLoading }
        return h
      }

      /// `h`'s page has drawn frames (an alert stops its page before it paints), and the window has settled.
      @MainActor func painted(_ h: any BrowserHandle, _ what: String) async throws {
        _ = try await ctx.js(h, "(window.__frames = 0, (function f() { window.__frames++; requestAnimationFrame(f) })(), true)")
        try await ctx.waitForJS(h, "window.__frames > 2", timeout: 3)
        try await self.windowAtRest(ctx, "\(what) drawn", in: w)
      }

      // 1. Opened from the Peek's page: over the Peek, in its list, the Peek still drawn under it; the page still
      //    links to its Peek (a click on its row brings that back), not to the pop-up.
      let p = try await openPeek("1")
      p0 = p

      // 1a. The Peek's own page's alert: over the Peek, the Peek drawn under it, answered there (it was on the page under
      //     the Peek, out of sight, the Peek's page stopped meanwhile).
      // Drawn first: an alert stops its page before it paints.
      try await ctx.waitForJS(p, "document.visibilityState === 'visible'", timeout: 3)
      try await painted(p, "1a: the Peek's page")
      _ = try await ctx.js(p, "(setTimeout(() => { alert('Leave the checkout?'); window.__peekAlerted = 1 }, 0), true)")
      let peekGotIt = try await frame("1a: the Peek's alert shows", "promptModal.button.Got it!")
      if case .jsDialog? = app.modals.current {} else { ctx.expect(false, "1a: the alert tops the window's list") }
      ctx.expect(app.cards.windowPeek?.handle === p, "1a: the Peek is still drawn, under its alert")
      ctx.expect(ModalCards.underQuestion(in: app.modals, app: app).map { $0.peek.handle === p && $0.popup == nil } == true,
                 "1a: directly over the Peek")
      ctx.expect(!onTop(p), "1a: a click on the Peek goes to the alert's dim")
      ctx.expect(PageCards.existingPresenter(for: tab.id)?.current == nil, "1a: nothing on the page under the Peek")
      try await self.windowAtRest(ctx, "1a: the alert settled", in: w)
      ctx.capture(w, "peek-own-alert")
      await E2EInput.click(at: NSPoint(x: peekGotIt.midX, y: peekGotIt.midY), in: w)
      try await ctx.waitForJS(p, "window.__peekAlerted === 1", timeout: 5)
      try await ctx.waitUntil("1a: answered, the Peek on top again", timeout: 3) { topIs(p) }
      let first = try await openPopup(from: p, "1")
      ctx.expect(app.runtime.isOverPeek(first), "1: the pop-up is over the Peek")
      if case .popup(let top, _)? = app.modals.current { ctx.expect(top === first, "1: the pop-up tops the window's list") } else { ctx.expect(false, "1: the pop-up tops the window's list") }
      ctx.expect(ModalCards.peek(in: app.modals, app: app)?.handle === p, "1: the Peek is still drawn, under it")
      ctx.expect(!pageHasPopupCard(tab.id), "1: nothing on the page under the Peek")
      try await ctx.waitUntil("1: a click on the pop-up lands on it, not the Peek", timeout: 3) { onTop(first) }
      ctx.expect(app.runtime.popupHandle(for: tab) === p, "1: the page still links to its Peek")
      try await ctx.waitForJS(first, "document.visibilityState === 'visible'", timeout: 3)
      try await painted(first, "1: the pop-up's page")
      ctx.capture(w, "peek-popup-over-peek")
      // The page's row clicked meanwhile: its Peek isn't brought back over the pop-up.
      app.clickTabRow(tab, favoriteOpen: false)
      if case .popup(let top, _)? = app.modals.current { ctx.expect(top === first, "1: after a click on the page's row, the pop-up still tops the Peek") } else { ctx.expect(false, "1: after a click on the page's row, the pop-up still tops the Peek") }

      // 1b. The Peek is dimmed under the pop-up, as a page under its own; a real click on the Peek's page beside the
      //     pop-up doesn't reach that page: it asks "Close pop-up?", over the Peek and the pop-up, both still drawn under
      //     it. Cancel leaves the pop-up and the Peek as they were: the same pop-up card (its page's view never taken
      //     down, so it doesn't show blank after), the Peek still dimmed under it. Before, the Peek showed as it was and
      //     the click went to its page.
      let card = first.view.superview
      try await markClicks(p)
      let onPeek = try onPeekBeside(first, "1b")
      peekDimmed(onPeek, "1b")
      // The Peek's buttons stay its own, over the dim: ✓ still closes the Peek and its pop-up, ⌥→ keeps it (step 4).
      if let close = E2EViewFrames.frame("peek.close", in: w) {
        let landed = hit(at: NSPoint(x: close.midX, y: close.midY))
        ctx.expect(sequence(first: landed, next: { $0?.superview }).contains { $0 is PeekButtons }, "1b: a click on the Peek's ✓ is still its button's",
                   landed.map { String(describing: type(of: $0)) } ?? "nothing")
      } else { ctx.expect(false, "1b: the Peek's ✓ still shows") }
      let movesUnderPopup = await movesSeen(p, hovering: onPeek)
      ctx.expect(movesUnderPopup == 0, "1b: the pointer moving over the dimmed Peek doesn't reach its page", "\(movesUnderPopup) move(s) there")
      await E2EInput.click(at: onPeek, in: w)
      _ = await ctx.poll(timeout: 0.5, interval: 0.1) { await peekClicks(p) != 0 }
      ctx.capture(w, "peek-popup-click-on-peek")
      let clicks1 = await peekClicks(p)
      ctx.expect(clicks1 == 0, "1b: the click on the Peek never reached its page", "\(clicks1) press(es) there")
      let cancel = try await frame("1b: a click on the Peek asks Close pop-up?", "promptModal.button.Cancel")
      if case .confirmation(let c)? = app.modals.current { ctx.expectEqual(c.title, "Close pop-up?", "1b: the question") } else { ctx.expect(false, "1b: Close pop-up? tops the window's list") }
      drawnUnderQuestion(first, "1b")
      // The Peek's own dim stays under the question's.
      peekDimmed(onPeek, "1b under Close pop-up?")
      try await self.windowAtRest(ctx, "1b: the question settled", in: w)
      ctx.capture(w, "peek-popup-close-question")
      await E2EInput.click(at: NSPoint(x: cancel.midX, y: cancel.midY), in: w)
      try await ctx.waitUntil("1b: Cancel takes the question down, the pop-up on top", timeout: 3) { topIs(first) }
      try await self.windowAtRest(ctx, "1b: the question gone", in: w)
      ctx.capture(w, "peek-popup-after-cancel")
      ctx.expect(first.view.superview === card, "1b: the same pop-up card, its page's view kept")
      try await ctx.waitUntil("1b: a click on the pop-up lands on it again", timeout: 3) { onTop(first) }
      ctx.expect(app.runtime.popupSource(of: first) != nil, "1b: Cancel left the pop-up open")
      ctx.expect(peek() === p, "1b: Cancel left the Peek up")
      peekDimmed(onPeek, "1b after Cancel")
      // A click beside the Peek asks the same, as before.
      let peekRect = p.view.convert(p.view.bounds, to: nil)
      await E2EInput.click(at: NSPoint(x: peekRect.minX - 14, y: peekRect.midY), in: w)
      let cancelBeside = try await frame("1b: a click beside the Peek asks Close pop-up?", "promptModal.button.Cancel")
      if case .confirmation(let c)? = app.modals.current { ctx.expectEqual(c.title, "Close pop-up?", "1b beside: the question") } else { ctx.expect(false, "1b beside: Close pop-up? tops the window's list") }
      await E2EInput.click(at: NSPoint(x: cancelBeside.midX, y: cancelBeside.midY), in: w)
      try await ctx.waitUntil("1b beside: Cancel takes the question down, the pop-up on top", timeout: 3) { topIs(first) }
      let clicks2 = await peekClicks(p)
      ctx.expect(clicks2 == 0, "1b: no click reached the Peek's page", "\(clicks2) press(es) there")

      // 1c. The pop-up's own alert, then a passkey it asks for (a stand-in request, as the passkey spec's, through the same
      //     entry point): over the pop-up and the Peek, answered there, the pop-up on top again after.
      _ = try await ctx.js(first, "(setTimeout(() => { alert('Approve the payment?'); window.__alerted = 1 }, 0), true)")
      let gotIt = try await frame("1c: the pop-up's alert shows", "promptModal.button.Got it!")
      if case .jsDialog? = app.modals.current {} else { ctx.expect(false, "1c: the alert tops the window's list") }
      drawnUnderQuestion(first, "1c")
      try await self.windowAtRest(ctx, "1c: the alert settled", in: w)
      ctx.capture(w, "peek-popup-alert-over-peek")
      await E2EInput.click(at: NSPoint(x: gotIt.midX, y: gotIt.midY), in: w)
      try await ctx.waitForJS(first, "window.__alerted === 1", timeout: 5)
      try await ctx.waitUntil("1c: answered, the pop-up on top again", timeout: 3) { topIs(first) }
      let passkey = StandInPasskey()
      app.effects.present(passkey: passkey, for: tab, asking: first)
      let passkeyCancel = try await frame("1c: the passkey card shows", "modal.passkey.button.Cancel")
      drawnUnderQuestion(first, "1c passkey")
      try await self.windowAtRest(ctx, "1c: the passkey card settled", in: w)
      ctx.capture(w, "peek-popup-passkey-over-peek")
      await E2EInput.click(at: NSPoint(x: passkeyCancel.midX, y: passkeyCancel.midY), in: w)
      try await ctx.waitUntil("1c: Cancel ends the passkey request, the pop-up on top again", timeout: 3) { passkey.isClosed && topIs(first) }

      // 1d. A sign-in box the pop-up's page asks (a page behind HTTP sign-in): typed into over the Peek, the keys going to
      //     its fields, not the pages still in the window under it, and sent with Return.
      let fixtures = try ctx.unwrap(ctx.fixtures, "fixture server")
      let signIn = try ctx.unwrap(fixtures.altOrigin.map { _ in fixtures.url("/auth/basic?user=peek&pass=popup", alt: true) }, "the other origin")
      first.load(signIn)
      try await ctx.waitUntil("1d: the pop-up's sign-in box shows over the Peek", timeout: 10) {
        if case .httpAuth? = app.modals.current { return true } else { return false }
      }
      drawnUnderQuestion(first, "1d")
      try await self.windowAtRest(ctx, "1d: the sign-in box settled", in: w)
      @MainActor func inPassword() -> Bool { (w.firstResponder as? NSTextView)?.delegate is NSSecureTextField }
      await E2EInput.type("peek", in: w)
      await E2EInput.press(.tab, in: w)
      try await ctx.waitUntil("1d: Tab: the password field", timeout: 2) { inPassword() }
      await E2EInput.type("popup", in: w)
      await E2EInput.press(.returnKey, in: w)
      try await ctx.waitUntil("1d: signed in with what was typed", timeout: 10) { first.state.title == "Authorized" }
      try await ctx.waitUntil("1d: the pop-up on top again", timeout: 3) { topIs(first) }

      // 2. The pop-up closes itself (a payment done) with a sign-in box it asked still up (a stand-in request: no engine
      //    ends one when its pop-up goes): the box goes with it, the Peek is back on top, and the page still links to it.
      app.effects.present(httpAuth: StandInAuth(), for: tab, asking: first)
      try await ctx.waitUntil("2: the pop-up's sign-in box shows", timeout: 3) {
        if case .httpAuth? = app.modals.current { return true } else { return false }
      }
      _ = try await ctx.js(first, "(setTimeout(() => window.close(), 0), true)")
      try await ctx.waitUntil("2: the pop-up is gone", timeout: 6) { app.runtime.popupSource(of: first) == nil && popup(besides: p) == nil }
      try await ctx.waitUntil("2: its sign-in box went with it", timeout: 3) {
        !app.modals.all.contains { if case .httpAuth = $0 { return true } else { return false } }
      }
      ctx.expect(topIs(p), "2: the Peek is back on top")
      ctx.expect(peek() === p, "2: the Peek is still up")
      ctx.expect(app.runtime.popupHandle(for: tab) === p, "2: the page still links to its Peek")

      // 2b. Another pop-up; a click on the Peek beside it, then "Yes, close pop-up": only the pop-up closes. The Peek is
      //     on top again, no longer dimmed, and a click on it reaches its page.
      let yesPopup = try await openPopup(from: p, "2b")
      try await ctx.waitUntil("2b: a click on the pop-up lands on it", timeout: 3) { onTop(yesPopup) }
      // Its Pay button's own click was the Peek's: count from here.
      let clicksBeforeYes = await peekClicks(p)
      let onPeekAgain = try onPeekBeside(yesPopup, "2b")
      peekDimmed(onPeekAgain, "2b")
      await E2EInput.click(at: onPeekAgain, in: w)
      let yes = try await frame("2b: a click on the Peek asks Close pop-up?", "promptModal.button.Yes, close pop-up")
      await E2EInput.click(at: NSPoint(x: yes.midX, y: yes.midY), in: w)
      try await ctx.waitUntil("2b: Yes closes the pop-up", timeout: 6) { app.runtime.popupSource(of: yesPopup) == nil && popup(besides: p) == nil }
      try await ctx.waitUntil("2b: the Peek is on top again, undimmed", timeout: 3) { topIs(p) && E2EViewFrames.frame("peek.popupDim", in: w) == nil }
      ctx.expect(peek() === p, "2b: the Peek is still up")
      let clicks3 = await peekClicks(p) - clicksBeforeYes
      ctx.expect(clicks3 == 0, "2b: the click on the Peek never reached its page", "\(clicks3) press(es) there")
      try await ctx.waitUntil("2b: a click on the Peek reaches its page again", timeout: 3) { onTop(p) }
      // The hover probe sees moves once nothing covers the Peek (so its 0 in 1b meant something).
      let movesUncovered = await movesSeen(p, hovering: onPeekAgain)
      ctx.expect(movesUncovered > 0, "2b: the pointer moving over the Peek reaches its page again", "\(movesUncovered) move(s) there")
      try await self.windowAtRest(ctx, "2b: the pop-up gone", in: w)
      ctx.capture(w, "peek-popup-closed-by-yes")

      // 3. The Peek closes (its ✓) while a pop-up of its page's is up: the pop-up closes with it, nothing left on the page.
      //    So does a sign-in box the Peek's page asked (a stand-in request), unanswered.
      //    Before it, one the Peek asked and was answered leaves nothing behind: the same request (so its card's id) asked
      //    by the page under the Peek is that page's and stays there, unanswered, as the Peek closes.
      let reused = AnsweredAuth()
      @MainActor func isReused(_ m: ModalPresenter.Modal) -> Bool { cardAsks(m, reused) }
      app.effects.present(httpAuth: reused, for: tab, asking: p)
      try await ctx.waitUntil("3: the Peek's sign-in box shows", timeout: 3) { app.modals.current.map(isReused) == true }
      if let box = app.modals.all.first(where: isReused) { app.modals.remove(id: box.id) }
      try await ctx.waitUntil("3: the Peek's sign-in box taken off", timeout: 2) { !app.modals.all.contains(where: isReused) }
      try await self.windowAtRest(ctx, "3: the Peek's sign-in box gone", in: w)
      app.effects.present(httpAuth: reused, for: tab)
      ctx.expect(PageCards.existingPresenter(for: tab.id)?.all.contains(where: isReused) == true, "3: the same request asked by the page: on its list")
      let second = try await openPopup(from: p, "3")
      app.effects.present(httpAuth: StandInAuth(), for: tab, asking: p)
      app.modals.dismissPopup(browserID: p.id)
      app.runtime.closePeek(p)
      try await ctx.waitUntil("3: the pop-up and the Peek's sign-in box closed with the Peek", timeout: 4) {
        app.runtime.popupSource(of: second) == nil && app.modals.all.isEmpty
      }
      ctx.expect(!pageHasPopupCard(tab.id), "3: no pop-up left on the page")
      _ = await ctx.poll(timeout: 0.3) {
        !(PageCards.existingPresenter(for: tab.id)?.all.contains(where: isReused) == true && reused.answers == 0)
      }
      ctx.expect(PageCards.existingPresenter(for: tab.id)?.all.contains(where: isReused) == true && reused.answers == 0,
                 "3: the page's own sign-in box is still there, unanswered, after the Peek closed", "answers \(reused.answers)")
      if let list = PageCards.existingPresenter(for: tab.id), let box = list.all.first(where: isReused) { list.remove(id: box.id) }
      ctx.expect(app.runtime.popupHandle(for: tab) == nil, "3: the page links to nothing")
      try await self.windowAtRest(ctx, "3: the Peek and its pop-up gone", in: w)
      ctx.capture(w, "peek-closed-with-popup")

      // 4. Kept as a page (⌥→) with a pop-up up: the pop-up is the kept page's, over it. A sign-in box the Peek's page
      //    asked, unanswered, goes on the kept page's own list (its page still waits on it), not left over the window.
      let again = try await openPeek("4")
      let third = try await openPopup(from: again, "4")
      let auth = StandInAuth()
      app.effects.present(httpAuth: auth, for: tab, asking: again)
      app.modals.dismissPopup(browserID: again.id)
      kept = app.runtime.keepPeek(again)
      app.refreshDisplayedTabs(immediately: true)
      let keptTab = try ctx.unwrap(kept, "4: the kept page")
      @MainActor func isAuth(_ m: ModalPresenter.Modal) -> Bool { cardAsks(m, auth) }
      try await ctx.waitUntil("4: the Peek's sign-in box is the kept page's", timeout: 3) {
        PageCards.existingPresenter(for: keptTab.id)?.all.contains(where: isAuth) == true
      }
      ctx.expect(!app.modals.all.contains(where: isAuth), "4: not left over the window")
      if let list = PageCards.existingPresenter(for: keptTab.id), let box = list.all.first(where: isAuth) {
        list.remove(id: box.id)
      }
      ctx.expect(app.runtime.popupSource(of: third) === keptTab, "4: the pop-up is the kept page's")
      ctx.expect(app.runtime.popupHandle(for: keptTab) === third, "4: the kept page links to it")
      try await ctx.waitUntil("4: it shows over the kept page", timeout: 4) { pageHasPopupCard(keptTab.id) && onTop(third) }
      ctx.expect(!pageHasPopupCard(tab.id), "4: nothing on the page the Peek was over")
      try await ctx.waitForJS(third, "document.visibilityState === 'visible'", timeout: 3)
      try await painted(third, "4: the kept page's pop-up")
      ctx.capture(w, "peek-kept-popup-on-page")
    }

    // Keys under a question over a Peek or its pop-up (`ModalCards.heldOffByQuestion`, `PeekQuestionKeyboard`): real keys
    // into pages, so a spec of its own, in front; the pop-up spec above stays a background one.
    s.test("peek: a letter typed at a question over a Peek's pop-up reaches no page under it and the pop-up has the keyboard after it; an agent's box in the corner leaves the Peek's keyboard alone",
           timeout: 90, requires: [.shellDriver, .fixtures, .realEngine, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let t = try await ctx.workspace(d, "Peek question keys", tree: [("page", [])])
      let page = t["page"]
      let tab = try ctx.unwrap(UUID(uuidString: page).flatMap { app.library.tab(withID: $0) }, "page")
      try await ctx.clickRow(d, w, page)
      let b = try await ctx.readyBrowser(d, w, page, fixtureReady: false)
      try await ctx.loadFixture(b, "/popup/links.html")
      tab.pinned = true
      tab.pinnedURL = tab.url
      let pinnedOn = app.preferences.peekPinnedPageLinks
      app.preferences.peekPinnedPageLinks = true
      ctx.onCleanup {
        app.preferences.peekPinnedPageLinks = pinnedOn
        tab.pinned = false
        for modal in app.modals.all.reversed() where !modal.isPopup { app.modals.remove(id: modal.id); ModalPresenter.answerDefault(modal) }
        for list in [PageCards.existingPresenter(for: tab.id), app.modals].compactMap({ $0 }) {
          for case .popup(let h, _) in list.stack.reversed() { app.runtime.closePopup(h); list.dismissPopup(browserID: h.id) }
        }
        await d.e2eDeleteWorkspace(id: t.ws)
      }
      @MainActor func peek() -> (any BrowserHandle)? {
        for case .popup(let h, _) in app.modals.stack.reversed() where app.runtime.isPeek(h) { return h }
        return nil
      }
      @MainActor func topIs(_ h: any BrowserHandle) -> Bool {
        if case .popup(let top, _)? = app.modals.current { return top === h } else { return false }
      }
      @MainActor func frame(_ step: String, _ id: String) async throws {
        try await ctx.waitUntil(step, timeout: 6) { E2EViewFrames.frame(id, in: w) != nil }
      }
      try await ctx.waitUntil("the page is whole", timeout: 3) { b.view.superview?.layer?.mask == nil }
      await E2EInput.click(at: try await ctx.windowPoint(for: "#blank", handle: b), in: w)
      try await ctx.waitUntil("Peek shows", timeout: 6) { peek() != nil }
      let p = try ctx.unwrap(peek(), "the Peek")
      try await ctx.waitUntil("its page loads", timeout: 10) { p.state.url?.path == "/popup/child.html" && !p.state.isLoading }
      try await ctx.waitUntil("it opened", timeout: 3) { p.view.superview?.layer?.mask == nil && E2EViewFrames.frame("peek.close", in: w) != nil }
      try await self.windowAtRest(ctx, "the Peek settled", in: w)

      // 1. An agent's box comes up in the corner while the Peek's page has the keyboard: it covers nothing there, and the
      //    keyboard stays (it was a question over the Peek for a moment, as it went in the window's list).
      await E2EInput.click(at: try await ctx.windowPoint(for: "body", handle: p), in: w)
      try await PeekQuestionKeys.waitForKeyboard(ctx, w, p, "1: the Peek's page")
      let agent = AgentIdentity(name: "Codex", key: "e2e-peek-keys", kind: .app, session: UISuites.thisProcess())
      let box = ModalPresenter.Modal.agentPermission(AgentQuestion(agent: agent, site: "github.com"))
      app.modals.present(box)
      ctx.expect(app.modals.isInCorner(box), "1: the agent's box is in the corner")
      ctx.expect(PeekQuestionKeys.holds(w, p), "1: the Peek's page keeps the keyboard as the agent's box comes up")
      _ = await ctx.poll(timeout: 0.3) { !PeekQuestionKeys.holds(w, p) }
      try await PeekQuestionKeys.letterBack(ctx, w, p, "1: with the agent's box up")
      app.modals.remove(id: box.id)
      ModalPresenter.answerDefault(box)

      // 2. A pop-up the Peek's page opens, with the keyboard.
      _ = try await ctx.js(p, """
        (window.open(new URL('/popup/child.html?via=peek-popup', location.href).href, 'apple-pay-code', 'width=640,height=617'), true)
        """, userGesture: true)
      @MainActor func popup() -> (any BrowserHandle)? {
        for case .popup(let h, _) in app.modals.stack where !app.runtime.isPeek(h) { return h }
        return nil
      }
      try await ctx.waitUntil("2: its pop-up shows over the Peek", timeout: 8) { popup().map(app.runtime.isOverPeek) == true }
      let pay = try ctx.unwrap(popup(), "2: the pop-up")
      try await ctx.waitUntil("2: the pop-up's page loads", timeout: 10) { pay.state.url?.query()?.contains("peek-popup") == true && !pay.state.isLoading }
      try await ctx.waitForJS(pay, "document.visibilityState === 'visible'", timeout: 3)
      try await ctx.waitForJS(pay, "performance.getEntriesByName('first-contentful-paint').length > 0", timeout: 3)
      try await self.windowAtRest(ctx, "2: the pop-up settled", in: w)
      await E2EInput.click(at: try await ctx.windowPoint(for: "body", handle: pay), in: w)
      try await PeekQuestionKeys.waitForKeyboard(ctx, w, pay, "2: the pop-up's page")
      let pages: [(any BrowserHandle, String)] = [(b, "the page under the Peek's"), (p, "the Peek's"), (pay, "the pop-up's")]

      // 3. "Close pop-up?" (a click beside the Peek): typed at, then Esc (Cancel).
      let peekRect = p.view.convert(p.view.bounds, to: nil)
      await E2EInput.click(at: NSPoint(x: peekRect.minX - 14, y: peekRect.midY), in: w)
      try await frame("3: Close pop-up? shows", "promptModal.button.Cancel")
      try await PeekQuestionKeys.letterAtQuestion(ctx, w, pages: pages, env: env, "3: Close pop-up?")
      await E2EInput.press(.escape, in: w)
      try await ctx.waitUntil("3: Esc takes the question down, the pop-up on top", timeout: 3) { topIs(pay) }
      try await PeekQuestionKeys.letterBack(ctx, w, pay, "3: after Close pop-up?")

      // 4. A passkey the pop-up asks for (a stand-in request), then Esc.
      let passkey = StandInPasskey()
      app.effects.present(passkey: passkey, for: tab, asking: pay)
      try await frame("4: the passkey card shows", "modal.passkey.button.Cancel")
      try await PeekQuestionKeys.letterAtQuestion(ctx, w, pages: pages, env: env, "4: passkey")
      await E2EInput.press(.escape, in: w)
      try await ctx.waitUntil("4: Esc ends the passkey request, the pop-up on top", timeout: 3) { passkey.isClosed && topIs(pay) }
      try await PeekQuestionKeys.letterBack(ctx, w, pay, "4: after the passkey card")

      // 5. A sign-in box it asks (a stand-in request): its field has the keyboard as it goes (Esc), and the pop-up has it after.
      app.effects.present(httpAuth: StandInAuth(), for: tab, asking: pay)
      try await frame("5: the sign-in box shows", "promptModal.button.Log In")
      try await ctx.waitUntil("5: its field has the keyboard", timeout: 3) { PeekQuestionKeys.signInFieldHolds(w) }
      await E2EInput.press(.escape, in: w)
      try await ctx.waitUntil("5: Esc takes the sign-in box down, the pop-up on top", timeout: 3) { topIs(pay) }
      try await PeekQuestionKeys.letterBack(ctx, w, pay, "5: after the sign-in box")
    }
  }
}

/// A sign-in request that counts its answers (`ui/peek: a pop-up its page opens*`, step 3).
/// Whether `card` is the sign-in box asking `request`: the card holds it as asked, or wrapped in the request that offers
/// Dew Keychain's logins for it (`KeychainHTTPAuthRequest`).
@MainActor private func cardAsks(_ card: ModalPresenter.Modal, _ request: any HTTPAuthRequest) -> Bool {
  guard case .httpAuth(let asked) = card else { return false }
  return asked === request || (asked as? KeychainHTTPAuthRequest)?.inner === request
}

@MainActor private final class AnsweredAuth: HTTPAuthRequest {
  let origin = URL(string: "https://example.com")
  let realm = "Example"
  let isProxy = false
  private(set) var answers = 0
  func respond(username: String?, password: String?) { answers += 1 }
}

/// A question over a Peek keeps the keyboard off the pages drawn under it (`ModalCards.heldOffByQuestion`): letters typed
/// at it reached the pop-up's page that had the keyboard ("Close pop-up?", a passkey card), in a browser window and a
/// mini-window alike. Real keys, so the specs using it need the app in front (`peek: a letter typed at a question…`).
@MainActor
enum PeekQuestionKeys {
  /// Each page logs the keys it gets from now on.
  private static func arm(_ ctx: E2EContext, _ pages: [any BrowserHandle]) async throws {
    for h in pages {
      _ = try await ctx.js(h, """
        (() => { if (!window.__keysGot) { window.__keysGot = []; addEventListener('keydown', e => window.__keysGot.push(e.key), true) }
          window.__keysGot.length = 0; return true })()
        """)
    }
  }

  private static func got(_ ctx: E2EContext, _ h: any BrowserHandle) async throws -> String {
    try await ctx.js(h, "(window.__keysGot || []).join('')").string ?? ""
  }

  /// "c" typed at the question on top (Modern's cheat sheet, were the window's keys Dew's): no page under it gets it,
  /// and no shortcut runs.
  static func letterAtQuestion(_ ctx: E2EContext, _ window: NSWindow, pages: [(any BrowserHandle, String)], env: CommandEnvironment,
                               _ step: String) async throws {
    try await arm(ctx, pages.map(\.0))
    let ran = env.lastExecutedCommandID
    await E2EInput.type("c", in: window)
    _ = await ctx.poll(timeout: 0.6, interval: 0.1) {
      for (h, _) in pages where (try? await got(ctx, h)) != "" { return true }
      return false
    }
    for (h, name) in pages {
      ctx.expectEqual(try await got(ctx, h), "", "\(step): a letter typed at the question doesn't reach \(name) page")
    }
    ctx.expect(env.lastExecutedCommandID == ran, "\(step): nor runs a shortcut", env.lastExecutedCommandID.map { "\($0)" } ?? "none")
  }

  /// `page`'s view, or a view in it, has `window`'s keyboard.
  static func holds(_ window: NSWindow, _ page: any BrowserHandle) -> Bool {
    (window.firstResponder as? NSView).map { $0 === page.view || $0.isDescendant(of: page.view) } == true
  }

  /// A field of the sign-in box (`HTTPAuthModal`) has `window`'s keyboard.
  static func signInFieldHolds(_ window: NSWindow) -> Bool {
    guard let editor = window.firstResponder as? NSTextView, editor.isFieldEditor, let field = editor.delegate as? NSView else { return false }
    return sequence(first: field, next: \.superview).contains { $0 is HTTPAuthModal }
  }

  static func waitForKeyboard(_ ctx: E2EContext, _ window: NSWindow, _ page: any BrowserHandle, _ what: String) async throws {
    try await ctx.waitUntil("\(what) has the keyboard", timeout: 3) { holds(window, page) }
  }

  /// `page` has the keyboard (again, after a question), and a letter typed reaches it ("v": no shortcut of Modern's).
  static func letterBack(_ ctx: E2EContext, _ window: NSWindow, _ page: any BrowserHandle, _ step: String) async throws {
    try await waitForKeyboard(ctx, window, page, "\(step): the page")
    try await arm(ctx, [page])
    await E2EInput.type("v", in: window)
    _ = try await ctx.waitForJS(page, "(window.__keysGot || []).join('') === 'v'", timeout: 3)
  }
}
