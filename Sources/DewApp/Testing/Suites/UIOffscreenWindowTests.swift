#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

extension UISuites {
  func addOffscreenWindowTests(_ s: E2ESuite) {
    s.test("offscreen windows: an extension's offscreen document and a site framed in it open one, and hear back", timeout: 90,
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      try ctx.requireChromiumPatch("0113", "0113 (offscreen documents open windows)")
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let id = try await ctx.engine.extensions.loadUnpacked(at: try ctx.checkoutFile("Tests/Fixtures/extension/offscreen-window"))
      @MainActor func cards() -> [any BrowserHandle] {
        ModalCards.allPresenters(app).flatMap(\.all).compactMap { if case .popup(let popup, _) = $0 { popup } else { nil } }
      }
      // As the card's close button does.
      @MainActor func close(_ card: any BrowserHandle) {
        app.runtime.closePopup(card)
        for list in ModalCards.allPresenters(app) { list.dismissPopup(browserID: card.id) }
      }
      ctx.onCleanup {
        for card in cards() { close(card) }
        try? await ctx.engine.extensions.uninstall(id)
      }
      let own = try ctx.unwrap(URL(string: "chrome-extension://\(id)/page.html"), "url")
      let t = try await ctx.workspace(d, "Offscreen", tree: [("x", [])], urls: [own])
      let ws = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "workspace")
      try await ctx.clickSettledRow(d, w, t["x"])
      try await ctx.waitUntil("the extension's page", timeout: 10) { d.e2eBrowser(tabID: t["x"]) != nil }
      let page = try ctx.unwrap(d.e2eBrowser(tabID: t["x"]), "the extension's page")
      try await ctx.waitForJS(page, "typeof window.start === 'function'")
      let provider = ctx.jsString(try ctx.fixture("/extension/offscreen-window/provider.html").absoluteString)
      let site = ctx.jsString(try ctx.fixture("/extension/offscreen-window/site.html").absoluteString)

      @MainActor func open(_ call: String, _ what: String) async throws -> any BrowserHandle {
        _ = try await ctx.js(page, "(\(call), true)", userGesture: true)
        try await ctx.waitUntil("\(what): a card", timeout: 15) { cards().count == 1 }
        let card = try ctx.unwrap(cards().first, what)
        try await ctx.waitForJS(card, "typeof window.finish === 'function'", timeout: 10)
        _ = try await ctx.js(card, "new Promise((done) => requestAnimationFrame(() => requestAnimationFrame(() => done(true))))")
        _ = try await ctx.waitForJS(page, "seen.made === true", timeout: 5)
        ctx.expectEqual(ws.tabs.count, 1, "\(what): no page beside the card")
        return card
      }
      try await ctx.step("a site framed in it: the window's answer comes back, and the extension sees its tab") {
        let window = try await open("start(\(provider), \(site))", "the site's window")
        ctx.capture(w, "offscreen-site-window")
        let tab = try await ctx.js(page, "tabsSeen().then((all) => { const t = all.find((t) => t.url === \(provider)); return t ? chrome.windows.update(t.windowId, {focused: true}).then((w) => w.type) : 'no tab' })")
        ctx.expectEqual(tab.string, "popup", "its tab is in a popup window the extension can bring forward")
        ctx.expectEqual(cards().count, 1, "still one card")
        _ = try? await ctx.js(window, "(finish(), true)", userGesture: true, timeout: 3)
        _ = try await ctx.waitForJS(page, "seen.answer === 'code-42' && seen.closed", timeout: 5)
        try await ctx.waitUntil("the card gone", timeout: 5) { cards().isEmpty }
      }
      try await ctx.step("a site framed in it, a window with no size: a page, and its answer comes back") {
        _ = try await ctx.js(page, "(start(\(provider), \(site), true), true)", userGesture: true)
        try await ctx.waitUntil("a page", timeout: 15) { ws.tabs.count == 2 }
        ctx.expect(cards().isEmpty, "no card beside the page")
        let opened = try ctx.unwrap(ws.tabs.first { $0.id.uuidString != t["x"] }, "the new page")
        try await ctx.waitUntil("its browser", timeout: 5) { d.e2eBrowser(tabID: opened.id.uuidString) != nil }
        let window = try ctx.unwrap(d.e2eBrowser(tabID: opened.id.uuidString), "the new page's browser")
        try await ctx.waitForJS(window, "typeof window.finish === 'function'", timeout: 10)
        _ = try? await ctx.js(window, "(finish(), true)", userGesture: true, timeout: 3)
        _ = try await ctx.waitForJS(page, "seen.answer === 'code-42' && seen.closed", timeout: 5)
        try await ctx.waitUntil("the page gone", timeout: 5) { ws.tabs.count == 1 }
        try await ctx.clickSettledRow(d, w, t["x"])
      }
      try await ctx.step("the document itself: closed unfinished, it's told so") {
        let window = try await open("start(\(provider))", "the document's window")
        close(window)
        _ = try await ctx.waitForJS(page, "seen.closed && !seen.answer", timeout: 5)
        ctx.expect(cards().isEmpty, "no card left")
      }
    }
  }
}
