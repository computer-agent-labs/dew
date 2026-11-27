#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Found: a page from a link (a mini-window) was moved into the main window, then another link opened
/// in a mini-window of its own, and Bitwarden offered the first page's login there. Each Dew page is a Chrome window of
/// its own; extensions take "the current window" (`tabs.query({active, currentWindow / lastFocusedWindow})`, Bitwarden's
/// inline menu's ciphers, `windows.onFocusChanged`) from the browser `activate()` last made Chrome's last active one.
/// Only the main window's focused page was activated: a key mini-window's page never was, so extensions went on seeing
/// the main window's page (here the moved one) as the page in front. The probe's service worker answers the queries.
extension UISuites {
  func addMiniWindowExtensionTests(_ s: E2ESuite) {
    s.test("mini-window: extensions see the key mini-window's page as the active tab, after a link's page moved to the main window",
           requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let ext = try await ctx.probeExtension()
      let run = UUID().uuidString.prefix(8)
      let first = try ctx.fixture("/extension/page.html", ["tab": "first", "via": "external-\(run)"])
      let second = try ctx.fixture("/extension/page.html", ["tab": "second", "via": "external-\(run)"])
      if OpenInWorkspaceUseCase.externalLinkPlan(for: first, in: app.library).closePopOut {
        try ctx.skip("this profile opens links from other apps in the main window")
      }

      /// The probe's service worker: every tab it sees, and the active tab of the current / last-focused window.
      @MainActor func probe(_ handle: any BrowserHandle) async throws -> JSONValue {
        _ = try await ctx.js(handle, """
          (document.documentElement.removeAttribute('data-dewprobe-probe'), window.__result && delete window.__result.probe,
           window.postMessage({type: 'dewprobe-request', what: 'probe'}, '*'), true)
          """)
        return try await ctx.waitForJS(handle, "window.__result && window.__result.probe", timeout: 25)
      }
      @MainActor func opened(_ url: URL, _ name: String) async throws -> (BrowserTab, NSWindow, any BrowserHandle) {
        delegate.open(url)
        try await ctx.waitUntil("\(name)'s mini-window is open", timeout: 3) { app.effects.miniWindowTabs.contains { $0.url == url } }
        let tab = try ctx.unwrap(app.effects.miniWindowTabs.first { $0.url == url }, "\(name)'s page")
        ctx.onCleanup { app.actions.removeTab(tab, canUndo: false) }
        let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: tab.id.uuidString), "\(name)'s mini-window")
        ctx.env.registerOwnWindow(mini)
        mini.makeKeyAndOrderFront(nil)
        try await ctx.waitUntil("\(name)'s mini-window is key", timeout: 3) { mini.isKeyWindow }
        let handle = try ctx.unwrap(d.e2eBrowser(tabID: tab.id.uuidString), "\(name)'s browser")
        try await ctx.waitForJS(handle, "document.documentElement.getAttribute('data-dewprobe') === 'cs-ran'", timeout: 15)
        return (tab, mini, handle)
      }

      // 1–3: the first link opens in a mini-window, then moves into the main window ("Keep in", ⌥O).
      let (tabA, _, a) = try await opened(first, "the first link")
      let idA = tabA.id.uuidString
      app.effects.returnFromMiniWindow(tabA)
      try await ctx.waitUntil("the first page is shown in the main window", timeout: 3) {
        d.e2eMiniWindow(tabID: idA) == nil && app.currentWorkspace === tabA.workspace && d.e2eActiveTabID() == idA
      }
      try await ctx.waitUntil("the main window is key", timeout: 3) { w.isKeyWindow }
      var before: JSONValue = .null
      try await ctx.step("the moved page is the active tab in the main window") {
        await ctx.sleep(0.3)
        before = try await probe(a)
        ctx.expectEqual(before["lastFocused"].array?.first?["url"].string, first.absoluteString, "tabs.query({active, lastFocusedWindow})")
        ctx.expectEqual(before["cur"].array?.first?["url"].string, first.absoluteString, "tabs.query({active, currentWindow})")
      }
      let tabsBefore = before["all"].array ?? []
      let extA = tabsBefore.first { $0["url"].string == first.absoluteString }
      let extIDA = try ctx.unwrap(extA?["id"].int, "the moved page's extension tab id (\(before["all"].brief()))")
      let windowA = try ctx.unwrap(extA?["windowId"].int, "the moved page's extension window id")

      // 4–5: another link opens in a mini-window of its own, which is key: it is the page extensions act on. Not in a
      // `ctx.step`: each step starts by making the main window key (the foreground guard).
      let (_, mini, b) = try await opened(second, "the second link")
      await ctx.sleep(0.3)
      if !mini.isKeyWindow { mini.makeKeyAndOrderFront(nil) }
      try await ctx.waitUntil("the second link's mini-window is key as the extension is asked", timeout: 3) { mini.isKeyWindow }
      // A main-window refresh meanwhile (it activated the main window's page before) must not take it back.
      app.refreshDisplayedTabs(immediately: true)
      await ctx.sleep(0.3)
      let p = try await probe(b)
      ctx.expect(mini.isKeyWindow, "the second link's mini-window was key throughout")
      let all = p["all"].array ?? []
      let extB = all.first { $0["url"].string == second.absoluteString }
      let extIDB = try ctx.unwrap(extB?["id"].int, "the second page's extension tab id (\(p["all"].brief()))")
      ctx.expectEqual(p["lastFocused"].array?.first?["url"].string, second.absoluteString,
                      "tabs.query({active, lastFocusedWindow}) is the second page (\(p["lastFocused"].brief()))")
      ctx.expectEqual(p["cur"].array?.first?["url"].string, second.absoluteString,
                      "tabs.query({active, currentWindow}) is the second page (\(p["cur"].brief()))")
      ctx.expectEqual(p["lastFocused"].array?.first?["id"].int, extIDB, "…with its own tab id")
      ctx.expect(extIDB != extIDA, "the second page has a tab id of its own", "\(extIDB) vs the moved page's \(extIDA)")
      ctx.expect(extB?["windowId"].int != windowA, "…and a window of its own", "\(extB?["windowId"].brief() ?? "nil") vs \(windowA)")
      let movedNow = all.first { $0["url"].string == first.absoluteString }
      ctx.expectEqual(movedNow?["id"].int, extIDA, "the moved page keeps its tab id")
      ctx.expectEqual(movedNow?["windowId"].int, windowA, "…and its window")
      let ids = all.compactMap { $0["id"].int }
      ctx.expectEqual(Set(ids).count, ids.count, "no tab id is listed twice (\(p["all"].brief()))")

      // The extension's popup, opened from there, acts on that page too.
      let f = try ctx.unwrap(ctx.fixtures, "fixture server")
      await f.clearReport("ext.popup")
      let popup = try ctx.unwrap(try await ctx.engine.extensions.openAction(ext.id, for: b, presentation: .hosted), "hosted popup")
      let host = E2EBrowserWindow(title: "ext-popup", size: NSSize(width: 380, height: 300))
      ctx.env.registerOwnWindow(host.window)
      ctx.onCleanup { popup.close(force: true); host.close() }
      host.host(popup)
      popup.setVisible(true)
      try await ctx.waitUntil("popup reported to fixture server", timeout: 15) { await f.report("ext.popup") != .null }
      let r = await f.report("ext.popup")
      ctx.expectEqual(r["cur"].array?.first?["url"].string, second.absoluteString,
                      "the popup's tabs.query({active, currentWindow}) is the second page (\(r.brief()))")
      popup.close(force: true)
      host.close()

      try await ctx.step("back in the main window, the moved page is the active tab again") {
        w.makeKeyAndOrderFront(nil)
        try await ctx.waitUntil("the main window is key", timeout: 3) { w.isKeyWindow }
        await ctx.sleep(0.3)
        let p = try await probe(a)
        ctx.expectEqual(p["lastFocused"].array?.first?["url"].string, first.absoluteString, "tabs.query({active, lastFocusedWindow}) (\(p["lastFocused"].brief()))")
        ctx.expectEqual(p["lastFocused"].array?.first?["id"].int, extIDA, "…the same tab id as before")
      }
    }
  }
}
