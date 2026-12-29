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

    @MainActor func ask(_ ctx: E2EContext, _ asker: any BrowserHandle, _ what: String, url: String = "") async throws -> JSONValue {
      let attr = "data-dewprobe-\(what)"
      _ = try await ctx.js(asker, "(document.documentElement.removeAttribute('\(attr)'), window.postMessage({type: 'dewprobe-request', what: '\(what)', url: \(ctx.jsString(url))}, '*'), true)")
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
           requires: web) { ctx in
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

    // A password manager's menu lists the logins of the current window's active tab, and lists them again when it's told
    // that window changed (`windows.onFocusChanged`): one not told keeps the empty list it made for its own window.
    s.test("popup: in split view extensions act on the page clicked; an extension's window closed, they're told the page in use is current again, not while a second one is open over it",
           timeout: 120, requires: web.union([.foreground])) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      _ = try await ctx.probeExtension()
      let t = try await ctx.workspace(d, "Current page", tree: [("main", []), ("side", [])],
                                      urls: try ["main", "side"].map { try ctx.fixture("/extension/login.html", ["n": $0]) })
      ctx.onCleanup {
        for card in ctx.popupCards(app) { ctx.closeCard(card, app) }
        app.effects.setSplitScreen(open: false)
      }
      let main = try await loginPage(ctx, d, w, t["main"])
      app.actions.toggleTabInSideView(try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: t["side"]), "side")), "side"))
      try await ctx.waitUntil("the side page shows", timeout: 10) { d.e2eBrowser(tabID: t["side"])?.view.window === w }
      let side = try ctx.unwrap(d.e2eBrowser(tabID: t["side"]), "side")
      try await ctx.waitForJS(side, "document.documentElement.getAttribute('data-dewprobe') === 'cs-ran' && document.readyState === 'complete'", timeout: 15)
      await ctx.sleep(0.8)  // the side panel's slide

      /// The page extensions take as the current one, and the one they were last told is.
      @MainActor func current() async throws -> String {
        let probe = try await ask(ctx, main, "probe")
        @MainActor func name(_ url: String?) -> String {
          guard let url = url.flatMap(URL.init(string:)) else { return "none" }
          return URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "n" }?.value ?? url.lastPathComponent
        }
        let told = (probe["log"].array ?? []).last { $0["ev"].string == "windowFocus" && ($0["windowId"].int ?? -1) >= 0 }?["windowId"].int
        let window = (probe["all"].array ?? []).first { $0["windowId"].int == told }
        return "\(name(probe["cur"].array?.first?["url"].string)), told \(name(window?["url"].string))"
      }
      @MainActor func expectCurrent(_ page: String, _ what: String) async throws {
        let wanted = "\(page), told \(page)"
        var seen = try await current()
        for _ in 0..<10 where seen != wanted { await ctx.sleep(0.2); seen = try await current() }
        ctx.expectEqual(seen, wanted, what)
      }
      /// Into the page's field, not the extension's menu, which an earlier click left over it.
      @MainActor func click(_ page: any BrowserHandle) async throws {
        _ = try await ctx.js(page, "(document.querySelectorAll('dewprobe-menu').forEach(e => e.remove()), true)")
        await E2EInput.click(at: try await ctx.windowPoint(for: "#u", handle: page), in: w)
      }
      @MainActor func value(_ page: any BrowserHandle) async throws -> String? {
        try await ctx.js(page, "document.querySelector('#u').value").string
      }
      /// A window the extension opens over the main page, the page in use: at `url`, else its unlock window.
      @MainActor func open(_ url: URL? = nil) async throws -> any BrowserHandle {
        let before = ctx.popupCards(app).map(\.id)
        _ = try await ask(ctx, main, url == nil ? "bw-unlock" : "open-window", url: url?.absoluteString ?? "")
        try await ctx.waitUntil("its card", timeout: 10) { ctx.popupCards(app).count == before.count + 1 }
        let card = try ctx.unwrap(ctx.popupCards(app).first { !before.contains($0.id) }, "its card")
        try await ctx.waitForJS(card, "document.readyState === 'complete'", timeout: 10)
        await ctx.sleep(0.5)
        return card
      }
      @MainActor func closed() async throws {
        try await ctx.waitUntil("its card gone", timeout: 5) { ctx.popupCards(app).isEmpty }
      }

      try await ctx.step("the side page clicked and typed in, then the main page: each is current") {
        try await click(main)
        try await expectCurrent("main", "the main page, in use")
        try await click(side)
        await E2EInput.type("abc", in: w)
        try await expectCurrent("side", "the side page, clicked")
        ctx.expectEqual(try await value(side), "abc", "every letter typed right after the click")
        try await click(main)
        try await expectCurrent("main", "the main page, clicked again")
      }
      try await ctx.step("the extension closes its window: the page under it is current, and the extension told") {
        _ = try await open()
        try await expectCurrent("unlock.html", "its window, open")
        _ = try await ask(ctx, main, "close-window")
        try await closed()
        try await expectCurrent("main", "closed by the extension")
      }
      try await ctx.step("its window closes while the side page is typed in: typing stays there, and that page is current") {
        _ = try await open()
        try await click(side)
        let before = try await value(side) ?? ""
        await E2EInput.type("gh", in: w)
        _ = try await ask(ctx, main, "close-window")
        try await closed()
        await E2EInput.type("ij", in: w)
        try await expectCurrent("side", "the side page, in use")
        ctx.expectEqual(try await value(side), before + "ghij", "every letter typed as the window closed")
        try await click(main)
        try await expectCurrent("main", "the main page, clicked again")
      }
      // The click on its question makes its pane the focused one before the page has the keyboard.
      try await ctx.step("the side page's question answered, then the page clicked: it's current") {
        let request = MockPermissionRequest.make(origin: URL(string: "https://maps.example.com"), kinds: [.geolocation])
        app.effects.present(permission: request, for: app.displayedSecondaryTab)
        let card = try await ctx.visibleControl("contentModal.card", in: w, "the question")
        await ctx.sleep(NSEvent.doubleClickInterval + 0.5)  // its answer guard
        await E2EInput.click(at: NSPoint(x: card.midX, y: card.maxY - 24), in: w)
        await E2EInput.press(.returnKey, in: w)
        try await ctx.waitUntil("answered", timeout: 3) { request.decision != nil && !app.cards.anyShownInWindow }
        try await click(side)
        try await expectCurrent("side", "the side page, clicked")
        try await click(main)
        try await expectCurrent("main", "the main page, clicked again")
      }
      try await ctx.step("a second window over the page is being typed in as the first closes: it stays current, and the page is once it closes too") {
        let first = try await open()
        let second = try await open(try ctx.fixture("/extension/login.html", ["n": "second"]))
        try await click(second)
        await E2EInput.type("abc", in: w)
        ctx.closeCard(first, app)
        await E2EInput.type("def", in: w)
        await ctx.sleep(0.5)
        try await expectCurrent("second", "the second window, in use")
        ctx.expectEqual(try await value(second), "abcdef", "every letter typed as the first closed")
        ctx.closeCard(second, app)
        try await closed()
        try await expectCurrent("main", "both closed by the person")
      }
    }
  }
}
