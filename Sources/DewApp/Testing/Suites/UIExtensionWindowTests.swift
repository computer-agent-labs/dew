#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

extension UISuites {
  func addExtensionWindowTests(_ s: E2ESuite) {
    s.test("extension windows: its side panel keeps the window it opens, its popup's shows as it closes", timeout: 90,
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let extensions = try ctx.unwrap(app.extensions, "extensions")
      guard extensions.controller.supportsSidePanels else { try ctx.envBlocked("engine without Chromium patch 0014 (extension side panels)") }
      let id = try await ctx.engine.extensions.loadUnpacked(at: try ctx.checkoutFile("Tests/Fixtures/extension/opens-windows"))
      await ctx.engine.extensions.refresh()
      ctx.onCleanup {
        for card in ctx.popupCards(app) { ctx.closeCard(card, app) }
        extensions.closePopup()
        try? await ctx.engine.extensions.uninstall(id)
      }
      try await ctx.waitUntil("Dew lists it", timeout: 10) { extensions.model.info(id) != nil }
      let t = try await ctx.workspace(d, "Windows", tree: [("a", [])], urls: [try ctx.fixture("/nav/a.html")])
      let ws = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "workspace")
      try await ctx.clickSettledRow(d, w, t["a"])
      try await ctx.waitUntil("the page", timeout: 10) { d.e2eBrowser(tabID: t["a"]) != nil }
      let provider = try ctx.fixture("/extension/opens-windows/provider.html").absoluteString

      @MainActor func open(from page: any BrowserHandle, _ how: String) async throws {
        try await ctx.waitForJS(page, "typeof window.openWindow === 'function'")
        _ = try? await ctx.js(page, "(openWindow(\(ctx.jsString(provider)), \(how)), true)", userGesture: true, timeout: 3)
      }
      @MainActor func card(_ what: String) async throws -> any BrowserHandle {
        try await ctx.waitUntil("\(what): a card", timeout: 10) { ctx.popupCards(app).count == 1 }
        let card = try ctx.unwrap(ctx.popupCards(app).first, what)
        try await ctx.waitForJS(card, "typeof window.finish === 'function'", timeout: 10)
        try await ctx.waitForFrames(card)
        return card
      }
      @MainActor func popup() async throws -> any BrowserHandle {
        extensions.togglePopup(id)
        try await ctx.waitUntil("its popup", timeout: 10) { extensions.popup?.handle != nil }
        return try ctx.unwrap(extensions.popup?.handle, "popup")
      }

      try await ctx.step("the popup: a sized window is a card, and the popup closes") {
        try await open(from: try await popup(), "{sized: true}")
        let window = try await card("the popup's window")
        ctx.expect(extensions.popup == nil, "the popup closed")
        ctx.expectEqual(ws.tabs.count, 1, "no page beside the card")
        ctx.capture(w, "popup-window")
        ctx.closeCard(window, app)
        try await ctx.waitUntil("the card gone", timeout: 5) { ctx.popupCards(app).isEmpty }
      }
      try await ctx.step("the popup: a window with no size is a page, and the popup closes") {
        try await open(from: try await popup(), "{}")
        try await ctx.waitUntil("a page", timeout: 10) { ws.tabs.contains { $0.url?.absoluteString == provider } }
        try await ctx.waitUntil("the popup closed", timeout: 5) { extensions.popup == nil }
        ctx.expectEqual(ws.tabs.count, 2, "one page")
        ctx.expect(ctx.popupCards(app).isEmpty, "no card")
        for tab in ws.tabs where tab.url?.absoluteString == provider { await d.e2eCloseTab(id: tab.id.uuidString) }
        try await ctx.clickSettledRow(d, w, t["a"])
      }

      try await ctx.step("the popup closes itself in the same turn: its window still shows, sized or not") {
        try await open(from: try await popup(), "{sized: true, closing: true}")
        let window = try await card("the closing popup's window")
        try await ctx.waitUntil("the popup closed", timeout: 5) { extensions.popup == nil }
        ctx.expectEqual(ws.tabs.count, 1, "no page beside the card")
        ctx.closeCard(window, app)
        try await ctx.waitUntil("the card gone", timeout: 5) { ctx.popupCards(app).isEmpty }

        try await open(from: try await popup(), "{closing: true}")
        try await ctx.waitUntil("a page", timeout: 10) { ws.tabs.contains { $0.url?.absoluteString == provider } }
        try await ctx.waitUntil("the popup closed", timeout: 5) { extensions.popup == nil }
        ctx.expectEqual(ws.tabs.count, 2, "one page")
        ctx.expect(ctx.popupCards(app).isEmpty, "no card")
        for tab in ws.tabs where tab.url?.absoluteString == provider { await d.e2eCloseTab(id: tab.id.uuidString) }
        try await ctx.clickSettledRow(d, w, t["a"])
      }

      let setUp = try await popup()
      try await ctx.waitForJS(setUp, "typeof window.openWindow === 'function'")
      _ = try await ctx.js(setUp, "chrome.runtime.sendMessage({panelOnClick: true}).catch(() => {}).then(() => true)")
      extensions.closePopup()
      try await ctx.waitUntil("its side panel", timeout: 15) {
        if extensions.popup != nil { extensions.closePopup() }
        if extensions.sidePanels.shown == nil, !extensions.sidePanels.isMakingPanels { extensions.togglePopup(id) }
        return extensions.sidePanels.shown != nil
      }
      let panel = try ctx.unwrap(extensions.sidePanels.shown?.handle, "side panel")
      ctx.onCleanup { extensions.sidePanels.closeShown() }

      try await ctx.step("the side panel: its window's answer comes back to it") {
        try await open(from: panel, "{sized: true}")
        let window = try await card("the panel's window")
        ctx.capture(w, "panel-window")
        ctx.expectEqual(try await ctx.js(panel, "seen.made").bool, true, "window.open gave it the window")
        _ = try? await ctx.js(window, "(finish(), true)", userGesture: true, timeout: 3)
        _ = try await ctx.waitForJS(panel, "seen.answer === 'code-42' && seen.closed", timeout: 5)
        try await ctx.waitUntil("the card gone", timeout: 5) { ctx.popupCards(app).isEmpty }
      }
      try await ctx.step("the side panel: a blank window gets its address later, and closed unfinished it's told so") {
        try await open(from: panel, "{sized: true, later: 400}")
        let window = try await card("the panel's blank window")
        ctx.capture(w, "panel-blank-window")
        ctx.closeCard(window, app)
        _ = try await ctx.waitForJS(panel, "seen.closed && !seen.answer", timeout: 5)
        ctx.expect(extensions.sidePanels.shown?.handle === panel, "the panel stays")
        ctx.expectEqual(ws.tabs.count, 1, "no page left behind")
      }
    }
  }
}

extension E2EContext {
  /// The pop-up windows shown as cards, in any window.
  func popupCards(_ app: AppState) -> [any BrowserHandle] {
    ModalCards.allPresenters(app).flatMap(\.all).compactMap { if case .popup(let popup, _) = $0 { popup } else { nil } }
  }

  /// Two frames of the page went by, so a capture shows it drawn.
  func waitForFrames(_ page: any BrowserHandle) async throws {
    _ = try await js(page, "new Promise((done) => requestAnimationFrame(() => requestAnimationFrame(() => done(true))))")
  }

  /// Closes a pop-up's card as its close button does.
  func closeCard(_ popup: any BrowserHandle, _ app: AppState) {
    app.runtime.closePopup(popup)
    for list in ModalCards.allPresenters(app) { list.dismissPopup(browserID: popup.id) }
  }
}
