#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// An extension bringing its popup window forward: Bitwarden's inline-menu "Unlock account" focuses
/// the unlock window it has open (`chrome.windows.update(id, {focused: true})`) instead of opening another, so an unlock
/// window left on a page out of sight (another page, another workspace, under a Peek) would make every later click do
/// nothing. Its card moves to the page in front, and over a Peek it is the Peek's. The probe extension's `bw-unlock`
/// runs Bitwarden's own steps (bitwarden/clients `openUnlockPopout` → `openPopout`); `bw-popouts` lists the unlock
/// windows Chrome has.
extension UISuites {
  func addExtensionWindowForwardTests(_ s: E2ESuite) {
    let web: Set<E2ERequirement> = [.shellDriver, .fixtures, .realEngine]

    @MainActor func isUnlock(_ handle: any BrowserHandle) -> Bool { handle.state.url?.path.hasSuffix("/unlock.html") == true }

    /// Every unlock card, in whichever list it is.
    @MainActor func unlockCards(_ app: AppState) -> [any BrowserHandle] {
      ModalCards.allPresenters(app).flatMap(\.all).compactMap { modal -> (any BrowserHandle)? in
        if case .popup(let handle, _) = modal, isUnlock(handle) { return handle }
        return nil
      }
    }

    /// The card on top of the window in focus is an unlock window.
    @MainActor func unlockOnTop(_ app: AppState) -> Bool {
      if case .popup(let handle, _)? = app.cards.top { return isUnlock(handle) }
      return false
    }

    @MainActor func ask(_ ctx: E2EContext, _ asker: any BrowserHandle, _ what: String) async throws -> JSONValue {
      let attr = "data-dewprobe-\(what)"
      _ = try await ctx.js(asker, "(document.documentElement.removeAttribute('\(attr)'), window.postMessage({type: 'dewprobe-request', what: '\(what)'}, '*'), true)")
      _ = try await ctx.waitForJS(asker, "document.documentElement.hasAttribute('\(attr)')", timeout: 20)
      return JSONValue.parse(try await ctx.js(asker, "document.documentElement.getAttribute('\(attr)')").string)
    }

    /// Bitwarden's "Unlock account" from `asker`'s page: the probe's report of what it did ("created N" or "focused
    /// existing N, no new window").
    @MainActor func unlock(_ ctx: E2EContext, _ asker: any BrowserHandle, _ label: String) async throws -> String {
      let reply = try await ask(ctx, asker, "bw-unlock")
      let result = reply.at("result").string ?? reply.brief()
      ctx.log("\(label): \(result)")
      return result
    }

    @MainActor func unlockWindows(_ ctx: E2EContext, _ asker: any BrowserHandle) async throws -> Int {
      try await ask(ctx, asker, "bw-popouts").at("popouts").array?.count ?? -1
    }

    @MainActor func loginPage(_ ctx: E2EContext, _ d: any E2EShellDriving, _ w: NSWindow, _ id: String) async throws -> any BrowserHandle {
      try await ctx.clickRow(d, w, id)
      let b = try await ctx.readyBrowser(d, w, id, fixtureReady: false)
      try await ctx.waitForJS(b, "document.documentElement.getAttribute('data-dewprobe') === 'cs-ran' && document.readyState === 'complete'", timeout: 15)
      return b
    }

    /// The unlock window shown (its page loaded), a moment for its card to settle, then a capture.
    @MainActor func settleAndCapture(_ ctx: E2EContext, _ app: AppState, _ w: NSWindow, _ name: String) async {
      if let card = unlockCards(app).last { _ = try? await ctx.waitForJS(card, "document.readyState === 'complete'", timeout: 10) }
      await ctx.sleep(0.8)
      ctx.capture(w, name)
    }

    s.test("popup: an extension's window left on another page comes over the page in front when the extension brings it forward (Bitwarden's Unlock on a second page)",
           requires: web) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      _ = try await ctx.probeExtension()
      let t = try await ctx.workspace(d, "Unlock two pages", tree: [("A", []), ("B", [])],
                                      urls: [try ctx.fixture("/extension/login.html", ["n": "A"]), try ctx.fixture("/extension/login.html", ["n": "B"])])
      let a = try await loginPage(ctx, d, w, t["A"])
      ctx.onCleanup { _ = try? await ask(ctx, a, "close-window") }
      let first = try await unlock(ctx, a, "unlock on A")
      ctx.expect(first.hasPrefix("created"), "the first click opens the unlock window", first)
      try await ctx.waitUntil("the unlock window over A", timeout: 10) { unlockOnTop(app) }

      let b = try await loginPage(ctx, d, w, t["B"])
      ctx.expect(!unlockOnTop(app), "B shows without it (it's A's)")
      let second = try await unlock(ctx, b, "unlock on B")
      ctx.expect(second.contains("focused existing"), "Bitwarden focuses the window it has open", second)
      try? await ctx.waitUntil("the unlock window comes over B", timeout: 6) { unlockOnTop(app) }
      await settleAndCapture(ctx, app, w, "page-switch-second-click")
      ctx.expect(unlockOnTop(app), "the unlock window is the card on top, over B")
      ctx.expectEqual(unlockCards(app).count, 1, "one unlock card")
      ctx.expectEqual(try await unlockWindows(ctx, b), 1, "one unlock window")

      _ = try await loginPage(ctx, d, w, t["A"])
      ctx.expect(!unlockOnTop(app), "it left A")
    }

    // Its questions go with it; its page's own stay there (a pop-up's questions are filed as its opener's: told apart by
    // origin, `ModalPresenter.isAsked(_:by:)`).
    s.test("popup: an extension's window brought over another page takes its own alert with it; the page's own alert stays on its page",
           requires: web) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      _ = try await ctx.probeExtension()
      let t = try await ctx.workspace(d, "Unlock alerts", tree: [("A", []), ("B", [])],
                                      urls: [try ctx.fixture("/extension/login.html", ["n": "A"]), try ctx.fixture("/extension/login.html", ["n": "B"])])
      let aID = try ctx.unwrap(UUID(uuidString: t["A"]), "A"), bID = try ctx.unwrap(UUID(uuidString: t["B"]), "B")
      let a = try await loginPage(ctx, d, w, t["A"])
      @MainActor func dialogs(_ page: UUID) -> [any JSDialogRequest] {
        (PageCards.existingPresenter(for: page)?.all ?? []).compactMap { if case .jsDialog(let request, _) = $0 { return request } else { return nil } }
      }
      @MainActor func fromExtension(_ request: any JSDialogRequest) -> Bool { request.origin?.scheme == "chrome-extension" }
      ctx.onCleanup {
        for page in [aID, bID] {
          for request in dialogs(page) { request.respond(accept: true, text: nil) }
        }
        _ = try? await ask(ctx, a, "close-window")
      }
      _ = try await unlock(ctx, a, "unlock on A")
      try await ctx.waitUntil("the unlock window over A", timeout: 10) { unlockOnTop(app) }
      let card = try ctx.unwrap(unlockCards(app).last, "the unlock window")
      _ = try await ctx.waitForJS(card, "document.readyState === 'complete'", timeout: 10)
      // The window asks, then its page: both are filed as A's, over the window's card.
      _ = try await ctx.js(card, "(setTimeout(() => alert('from the unlock window'), 0), 1)")
      try await ctx.waitUntil("the window's alert over its card", timeout: 6) { dialogs(aID).contains(where: fromExtension) }
      _ = try await ctx.js(a, "(setTimeout(() => alert('from page A'), 0), 1)")
      try await ctx.waitUntil("page A's alert too", timeout: 6) { dialogs(aID).count == 2 }

      let b = try await loginPage(ctx, d, w, t["B"])
      let second = try await unlock(ctx, b, "unlock on B")
      ctx.expect(second.contains("focused existing"), "Bitwarden focuses the window it has open", second)
      try? await ctx.waitUntil("the window's alert comes over B with it", timeout: 6) { dialogs(bID).contains(where: fromExtension) }
      await ctx.sleep(0.6)
      ctx.capture(w, "alert-moved-with-window")
      ctx.expect(dialogs(bID).count == 1 && dialogs(bID).allSatisfy(fromExtension), "over B: the window's alert, nothing of A's",
                 "\(dialogs(bID).map { $0.origin?.absoluteString ?? "-" })")
      if case .jsDialog(let request, _)? = app.cards.top {
        ctx.expect(fromExtension(request), "the window's alert is the card on top over B")
      } else {
        ctx.expect(false, "the window's alert is the card on top over B", "\(app.cards.top?.id ?? "none")")
      }
      ctx.expect(unlockCards(app).count == 1 && PageCards.existingPresenter(for: bID)?.holds(card) == true, "the unlock window over B under it")
      ctx.expect(dialogs(aID).count == 1 && !dialogs(aID).contains(where: fromExtension), "page A's own alert stays on A",
                 "\(dialogs(aID).map { $0.origin?.absoluteString ?? "-" })")
    }

    s.test("popup: an extension's window left in another workspace comes over the page in front when the extension brings it forward",
           requires: web) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      _ = try await ctx.probeExtension()
      let one = try await ctx.workspace(d, "Unlock one", tree: [("A", [])], urls: [try ctx.fixture("/extension/login.html", ["n": "A"])])
      let a = try await loginPage(ctx, d, w, one["A"])
      ctx.onCleanup { _ = try? await ask(ctx, a, "close-window") }
      _ = try await unlock(ctx, a, "unlock in the first workspace")
      try await ctx.waitUntil("the unlock window over A", timeout: 10) { unlockOnTop(app) }
      let two = try await ctx.workspace(d, "Unlock two", tree: [("B", [])], urls: [try ctx.fixture("/extension/login.html", ["n": "B"])])
      let b = try await loginPage(ctx, d, w, two["B"])
      let second = try await unlock(ctx, b, "unlock in the second workspace")
      ctx.expect(second.contains("focused existing"), "Bitwarden focuses the window it has open", second)
      try? await ctx.waitUntil("the unlock window comes over B", timeout: 6) { unlockOnTop(app) }
      ctx.capture(w, "workspace-switch-second-click")
      ctx.expect(unlockOnTop(app), "the unlock window is the card on top, in the second workspace")
      ctx.expectEqual(unlockCards(app).count, 1, "one unlock card")
    }

    // A Peek opens only on a real click.
    // The same in a mini-window's Peek (⌘⌥-click there): the Peek stays drawn under the window's card.
    s.test("popup: an extension's window opened from a page in a mini-window's Peek shows over the Peek, the Peek drawn under it",
           requires: web.union([.foreground])) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let system = try ctx.unwrap(app.commandSystem, "command system")
      _ = try await ctx.probeExtension()
      let t = try await ctx.workspace(d, "Unlock in mini Peek", tree: [("main", []), ("mini", [])],
                                      urls: [try ctx.fixture("/popup/child.html"), try ctx.fixture("/popup/links.html")])
      let (mainID, miniID) = (t["main"], t["mini"])
      let miniTab = try ctx.unwrap(UUID(uuidString: miniID).flatMap { app.library.tab(withID: $0) }, "mini page")
      let mode = system.env.shortcuts.mappingMode
      ctx.onCleanup {
        system.env.setMappingMode(mode)
        for card in unlockCards(app) { app.runtime.closePopup(card); app.effects.popupDidClose(card) }
        if let modals = app.effects.miniWindows.modals(for: miniTab.id) {
          for case .popup(let handle, _) in modals.all { app.runtime.closePopup(handle); modals.dismissPopup(browserID: handle.id) }
        }
        app.effects.miniWindows.close(tabID: miniTab.id)
      }
      system.env.setMappingMode(.modern)
      try await ctx.clickRow(d, w, miniID)
      let b = try await ctx.readyBrowser(d, w, miniID)
      try await ctx.clickRow(d, w, mainID)
      _ = try await ctx.readyBrowser(d, w, mainID)
      await d.e2eOpenMiniWindow(tabID: miniID)
      try await ctx.waitUntil("mini-window open", timeout: 3) { d.e2eMiniWindow(tabID: miniID) != nil }
      let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: miniID), "mini-window")
      try await ctx.env.ensureForeground(mini)
      try await ctx.waitUntil("its page is in the mini-window", timeout: 3) { b.view.window === mini }
      let miniModals = try ctx.unwrap(app.effects.miniWindows.modals(for: miniTab.id), "the mini-window's cards")
      @MainActor func peek() -> (any BrowserHandle)? {
        for case .popup(let handle, _) in miniModals.all where app.runtime.isPeek(handle) { return handle }
        return nil
      }
      await E2EInput.click(at: try await ctx.windowPoint(for: "#plain", handle: b), in: mini, modifiers: [.command, .option])
      try await ctx.waitUntil("a Peek shows in the mini-window", timeout: 6) { peek() != nil }
      let shown = try ctx.unwrap(peek(), "the Peek")
      try await ctx.waitForJS(shown, "document.readyState === 'complete' && document.documentElement.getAttribute('data-dewprobe') === 'cs-ran'", timeout: 15)

      let first = try await unlock(ctx, shown, "unlock in the mini-window's Peek")
      ctx.expect(first.hasPrefix("created"), "the first click opens the unlock window", first)
      @MainActor func unlockOnTopHere() -> Bool {
        if case .popup(let handle, _)? = miniModals.current { return isUnlock(handle) }
        return false
      }
      try? await ctx.waitUntil("the unlock window over the mini-window's Peek", timeout: 8) { unlockOnTopHere() }
      if let card = unlockCards(app).last { _ = try? await ctx.waitForJS(card, "document.readyState === 'complete'", timeout: 10) }
      await ctx.sleep(0.8)
      ctx.capture(mini, "mini-peek-first-click")
      ctx.expect(unlockOnTopHere(), "the unlock window is the card on top in the mini-window")
      ctx.expect(peek() != nil, "the Peek stays open under it")
      ctx.expect(shown.view.window === mini && !shown.view.isHiddenOrHasHiddenAncestor, "the Peek stays drawn under it")
      ctx.expect(app.cards.top == nil || !unlockOnTop(app), "nothing over the main window")
      _ = try await ask(ctx, shown, "close-window")
      try await ctx.waitUntil("the Peek is back on top", timeout: 8) {
        if case .popup(let handle, _)? = miniModals.current { return app.runtime.isPeek(handle) }
        return false
      }
    }

    s.test("popup: an extension's window opened from a page in a Peek shows over the Peek; the Peek is back once the extension closes it",
           requires: web.union([.foreground])) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      _ = try await ctx.probeExtension()
      let t = try await ctx.workspace(d, "Unlock in Peek", tree: [("t", [])], urls: [try ctx.fixture("/popup/links.html")])
      let tabID = t["t"]
      try await ctx.clickRow(d, w, tabID)
      let b = try await ctx.readyBrowser(d, w, tabID, fixtureReady: false)
      try await ctx.waitForJS(b, "location.pathname === '/popup/links.html' && window.__ready === true", timeout: 15)
      let tab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: tabID), "tab id")), "tab")
      let peekLinks = app.preferences.peekPinnedPageLinks
      tab.pinned = true
      tab.pinnedURL = tab.url
      app.preferences.peekPinnedPageLinks = true
      @MainActor func peek() -> (any BrowserHandle)? {
        for case .popup(let handle, _) in ModalCards.allPresenters(app).flatMap(\.all) where app.runtime.isPeek(handle) { return handle }
        return nil
      }
      @MainActor func peekOnTop() -> Bool {
        if case .popup(let handle, _)? = app.cards.top { return app.runtime.isPeek(handle) }
        return false
      }
      ctx.onCleanup {
        for card in unlockCards(app) { app.runtime.closePopup(card); app.effects.popupDidClose(card) }
        if let handle = peek() { app.runtime.closePopup(handle); app.modals.dismissPopup(browserID: handle.id) }
        tab.pinned = false
        app.preferences.peekPinnedPageLinks = peekLinks
      }
      await ctx.sleep(0.5)
      await E2EInput.click(at: try await ctx.windowPoint(for: "#blank", handle: b), in: w)
      try await ctx.waitUntil("a Peek shows", timeout: 8) { peek() != nil }
      let shown = try ctx.unwrap(peek(), "the Peek")
      try await ctx.waitForJS(shown, "document.readyState === 'complete' && document.documentElement.getAttribute('data-dewprobe') === 'cs-ran'", timeout: 15)

      let first = try await unlock(ctx, shown, "unlock in the Peek")
      ctx.expect(first.hasPrefix("created"), "the first click opens the unlock window", first)
      try? await ctx.waitUntil("the unlock window over the Peek", timeout: 8) { unlockOnTop(app) }
      await settleAndCapture(ctx, app, w, "peek-first-click")
      ctx.expect(unlockOnTop(app), "the unlock window is the card on top, over the Peek")
      ctx.expect(peek() != nil, "the Peek stays open under it")
      ctx.expect(shown.view.window === w && !shown.view.isHiddenOrHasHiddenAncestor, "the Peek stays drawn under it")
      ctx.expect(ModalLayerPeek.peekShown(app), "the window keeps its Peek layout (the page cut back, the top bar's page row out)")

      let second = try await unlock(ctx, shown, "unlock in the Peek again")
      ctx.expect(second.contains("focused existing"), "Bitwarden focuses the window it has open", second)
      await ctx.sleep(0.8)
      ctx.expect(unlockOnTop(app), "it stays on top")

      _ = try await ask(ctx, shown, "close-window")
      try await ctx.waitUntil("the Peek is back on top", timeout: 8) { peekOnTop() }
      ctx.expect(unlockCards(app).isEmpty, "the unlock card went with its window")
    }
  }
}
