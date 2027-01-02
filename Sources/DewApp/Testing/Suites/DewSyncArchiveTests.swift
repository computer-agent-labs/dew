#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

/// A workspace archived on another Mac stops its pages here, as archiving it here does, whichever window shows it: with
/// their mini-window, pop-up and Peek. Unarchived there, they load again once shown, a Peek with its page.
extension DewSyncSuites {
  static func addArchiveTests(_ s: E2ESuite) {
    s.test("live: a workspace archived on another Mac stops its pages here",
           timeout: 150, requires: [.fixtures, .shellDriver, .realEngine]) { ctx in
      try Self.refusePrivateRun(ctx)
      try await E2EDew.resetMock(ctx)
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap(E2EDew.app, "app")
      let sync = try ctx.unwrap(try E2EDew.backend(ctx).sync, "cloud sync")
      let live = try ctx.unwrap(app.liveSync, "live sync")
      let windows = try ctx.unwrap(app.services.windows, "windows")
      let email = "sync-archive@example.com"
      try await E2EDew.signIn(ctx, email: email)
      let savedAutoSync = sync.autoSync, savedPoll = live.pollInterval, savedAmbient = live.ambientDelay
      let keepOn = app.preferences.keepPeekOpen, pinnedOn = app.preferences.peekPinnedPageLinks
      // The mock has no WebSocket: live sync polls it, every second here.
      live.pollInterval = .seconds(1)
      live.ambientDelay = .seconds(1)
      sync.setAutoSync([.session], showNotification: false)
      try ctx.require(live.isActive, "live sync on with Workspaces & Pages")
      app.preferences.keepPeekOpen = true
      app.preferences.peekPinnedPageLinks = true

      _ = try await ctx.workspace(d, "Spare", tree: [("spare", [])])
      let o = try await ctx.workspace(d, "Elsewhere", tree: [("elsewhere", [])])
      let elsewhere = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == o.ws }, "the other workspace")
      let t = try await ctx.workspace(d, "Archived there", tree: [("reading", []), ("site", []), ("mini", [])],
                                      urls: [try ctx.fixture("/popup/links.html"), try ctx.fixture("/popup/opener.html"),
                                             try ctx.fixture("/nav/a.html")])
      @MainActor func page(_ name: String) throws -> BrowserTab {
        try ctx.unwrap(UUID(uuidString: t[name]).flatMap(app.findTab), "page \(name)")
      }
      let site = try page("site"), mini = try page("mini"), reading = try page("reading")
      let pages = [site, mini, reading]
      let ws = try ctx.unwrap(site.workspace, "their workspace")
      var opened: [any BrowserHandle] = []
      ctx.onCleanup {
        for card in opened { ctx.closeCard(card, app) }
        app.effects.miniWindows.close(tabID: mini.id)
        reading.pinned = false
        app.preferences.keepPeekOpen = keepOn
        app.preferences.peekPinnedPageLinks = pinnedOn
        sync.setAutoSync(savedAutoSync, showNotification: false)
        live.pollInterval = savedPoll
        live.ambientDelay = savedAmbient
        if app.library.archivedWorkspaces.contains(ws) { app.actions.deleteWorkspace(ws, undoable: false, userInitiated: false) }
      }
      @MainActor func runs(_ page: any BrowserHandle) async -> Bool {
        (try? await ctx.js(page, "document.readyState !== ''", timeout: 2).truthy) == true
      }
      @MainActor func loaded() -> [String] {
        [("site", site), ("mini", mini), ("reading", reading)].filter { app.runtime.browser(for: $0.1) != nil }.map(\.0)
      }
      /// The server's version of the workspace and its pages: who wrote each last, and when.
      @MainActor func rows() async throws -> [String: String] {
        let records = try await E2EDew.mock(ctx, "GET", "/__mock/records?email=\(email)")["records"].array ?? []
        let ours = Set(([ws.id] + pages.map(\.id)).map(\.uuidString))
        var out: [String: String] = [:]
        for row in records {
          guard let id = row["id"].string, ours.contains(id) else { continue }
          out[id] = "\(row["seq"].int ?? 0) \(row["device"].string ?? "") deleted \(row["deleted"].bool == true)"
        }
        return out
      }
      /// Everything this Mac has for them is on the server.
      @MainActor func settled() async throws {
        var last: [String: String] = [:]
        try await ctx.waitUntil("the workspace and its pages are on the server, nothing more on its way", timeout: 20, poll: 2) {
          let now = try await rows()
          defer { last = now }
          return now.count == 4 && now == last
        }
      }
      /// The other Mac archives the workspace, or brings it back.
      @MainActor func otherMac(archives: Bool) async throws {
        let at = (Date().timeIntervalSince1970 + 1) * 1000
        _ = try await E2EDew.mock(ctx, "POST", "/__mock/records", body: ["email": email, "deviceId": "other-mac", "changes": [
          ["collection": "workspace", "id": ws.id.uuidString, "set": ["archived": [archives ? at / 1000 : NSNull(), at] as [Any]]],
        ]])
        try await ctx.waitUntil(archives ? "archived here" : "back here", timeout: 10) { app.library.workspaces.contains(ws) != archives }
      }

      // One page with its pop-up, one in a mini-window, one shown with its Peek.
      await d.e2eSelectTab(id: site.id.uuidString)
      let b = try await ctx.readyBrowser(d, w, site.id.uuidString, fixtureReady: false)
      try await ctx.waitForJS(b, "window.__ready === true", timeout: 20)
      _ = try await ctx.js(b, "(document.getElementById('open-manual').click(), true)", userGesture: true)
      try await ctx.waitUntil("the pop-up", timeout: 8) { app.runtime.popupHandle(for: site) != nil }
      let popup = try ctx.unwrap(app.runtime.popupHandle(for: site), "the pop-up")
      opened.append(popup)
      await d.e2eSelectTab(id: mini.id.uuidString)
      _ = try await ctx.readyBrowser(d, w, mini.id.uuidString, fixtureReady: false)
      app.effects.openMiniWindows(for: [mini], at: nil)
      try await ctx.waitUntil("the mini-window", timeout: 5) { app.effects.miniWindows.isOpen(mini) }
      await d.e2eSelectTab(id: reading.id.uuidString)
      let r = try await ctx.readyBrowser(d, w, reading.id.uuidString, fixtureReady: false)
      try await ctx.waitForJS(r, "location.pathname === '/popup/links.html' && document.readyState === 'complete'", timeout: 20)
      reading.pinned = true
      reading.pinnedURL = reading.url
      try await ctx.waitForFrames(r)
      await ctx.sleep(0.3)
      await E2EInput.click(at: try await ctx.windowPoint(for: "#blank", handle: r), in: w)
      try await ctx.waitUntil("the Peek", timeout: 8) { app.runtime.livePeek(of: reading) != nil }
      let peek = try ctx.unwrap(app.runtime.livePeek(of: reading), "the Peek")
      opened.append(peek)
      try await settled()

      try await ctx.step("archived there while this window shows it: every page stops, with what's over it") {
        try ctx.require(loaded() == ["site", "mini", "reading"], "all three run", "\(loaded())")
        // Stopped first: the mini-window closing after it refreshes this window, which still shows it.
        try ctx.require(ws.tabs.firstIndex(of: reading)! < ws.tabs.firstIndex(of: mini)!, "the page shown comes before the mini-window's")
        let steps = app.undoStack.actions.count
        try await otherMac(archives: true)
        let server = try await rows()
        let stopped = await ctx.poll(timeout: 5) { loaded().isEmpty }
        ctx.expect(stopped, "no page of it runs", "still running: \(loaded())")
        ctx.expect(!app.effects.miniWindows.isOpen(mini), "its mini-window closed")
        ctx.expect(await ctx.poll(timeout: 4) { await !runs(popup) }, "its pop-up's page stopped")
        ctx.expect(await ctx.poll(timeout: 4) { await !runs(peek) }, "its Peek's page stopped")
        ctx.expect(app.currentWorkspace !== ws, "the window went to another workspace")
        ctx.expectEqual(app.undoStack.actions.count, steps, "no step to undo")
        ctx.expect(!app.allWindows.contains { $0.toasts.toasts.contains { $0.id.hasPrefix("undo.Workspace archived") } }, "no toast")
        // Past a few polls and pushes.
        await ctx.sleep(3)
        ctx.expect(loaded().isEmpty, "and none runs again", "\(loaded())")
        ctx.expect(pages.allSatisfy { !$0.liveState.pendingDeletion && ws.tabs.contains($0) }, "its pages are all still in it, none marked done")
        ctx.expectEqual(try await rows(), server, "nothing went back to the server")
      }

      try await ctx.step("unarchived there: its pages load once shown, the Peek with its page") {
        try await otherMac(archives: false)
        ctx.expect(loaded().isEmpty, "nothing loads by itself", "\(loaded())")
        await d.e2eSelectWorkspace(id: t.ws)
        await d.e2eSelectTab(id: reading.id.uuidString)
        _ = try await ctx.readyBrowser(d, w, reading.id.uuidString, fixtureReady: false)
        try await ctx.waitUntil("the Peek is back over its page", timeout: 8) { app.runtime.livePeek(of: reading) != nil }
        if let again = app.runtime.livePeek(of: reading) { opened.append(again) }
        ctx.expectEqual(loaded(), ["reading"], "only the page shown")
      }

      try await ctx.step("archived there while a window that isn't the active one shows it: its page stops, and stays so") {
        let second = windows.openWindow(showing: elsewhere, frame: w.frame.offsetBy(dx: 40, dy: -40))
        ctx.onCleanup { if !second.isClosed { second.window?.close() } }
        try await ctx.waitUntil("the second window is the active one", timeout: 4) { windows.active === second }
        try ctx.require(app.currentWorkspace === ws && app.displayedPrimaryTab === reading, "the first still shows the page")
        try await settled()
        try await otherMac(archives: true)
        try await ctx.waitUntil("the first window went to another workspace", timeout: 5) { app.currentWorkspace !== ws }
        await ctx.sleep(1)
        ctx.expect(loaded().isEmpty, "no page of it runs", "still running: \(loaded())")
        ctx.expect(app.runtime.livePeek(of: reading) == nil, "nor its Peek")
      }
    }
  }
}
