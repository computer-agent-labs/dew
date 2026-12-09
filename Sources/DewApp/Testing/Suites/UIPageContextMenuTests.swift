#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

/// A bug: a right-clicked link had no way to be opened, the engine dropping Chrome's "Open link
/// in new tab / window". Each item is picked from the engine's real menu (`testAutoSelectNextContextMenu`) on a fixture
/// page: the link as a subpage loading in the background, in the split screen (shown), as a separate page right below; a
/// linked image (a video thumbnail) gets the link's items, then the image's, then "Set as Workspace Icon" and, signed in,
/// "Set as Profile Photo". A selection's "Search <engine> for", or "Go to" for an address, after Copy (Chrome's own are
/// left out too).
extension UISuites {
  func addPageContextMenuTests(_ s: E2ESuite) {
    s.test("page menu: a link opens as a subpage, in the split screen or as a separate page; a linked image adds its own items",
           requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Page menu", tree: [("page", [])])
      let (ws, page) = (t.ws, t["page"])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == ws }, "workspace")
      try await ctx.clickRow(d, w, page)
      let b = try await ctx.readyBrowser(d, w, page, fixtureReady: false)
      try await ctx.loadFixture(b, "/tabs/menu.html")

      let linkItems = ["Open Link as Subpage", "Open Link as Side Page", "Open Link in Separate Page"]
      let imageItems = ["Open Image as Subpage", "Open Image as Side Page", "Open Image in Separate Page"]
      @MainActor func snapshot() -> E2EWorkspaceSnapshot? { d.e2eWorkspaces().first { $0.id == ws } }
      @MainActor func tabs(_ suffix: String) -> [E2ETabSnapshot] { snapshot()?.tabs.filter { $0.url?.absoluteString.hasSuffix(suffix) == true } ?? [] }
      /// Right-clicks `selector`, picks `title` in the menu and waits for `done`; the menu's titles.
      @MainActor func pick(_ title: String, on selector: String, until done: () -> Bool) async throws -> [String] {
        DewEngineBootstrap.testAutoSelectNextContextMenu(b, title: title)
        await E2EInput.click(at: try await ctx.windowPoint(for: selector, handle: b), in: w, button: .right)
        try await ctx.waitUntil("“\(title)” picked in the page's menu", timeout: 5) { done() }
        return DewEngineBootstrap.diagnostics(b)["lastContextMenu"] as? [String] ?? []
      }
      /// `pick`, until one more page of `suffix` (its URL's end) is open: the menu's titles and that page.
      @MainActor func open(_ title: String, on selector: String, _ suffix: String) async throws -> (menu: [String], tab: E2ETabSnapshot) {
        let before = Set(tabs(suffix).map(\.id))
        let menu = try await pick(title, on: selector) { tabs(suffix).count > before.count }
        return (menu, try ctx.unwrap(tabs(suffix).first { !before.contains($0.id) }, "the page “\(title)” opened"))
      }

      // 1. A link's menu: its three items together, above Chrome's link items, no Chrome tab / window item.
      let (menu, subpage) = try await open(linkItems[0], on: "#link", "/tab?n=7")
      ctx.log("a link's menu: \(menu)")
      let at = try ctx.unwrap(menu.firstIndex(of: linkItems[0]), "the link items in the menu")
      ctx.expectEqual(Array(menu[at..<min(menu.count, at + 3)]), linkItems, "the link's three items, in order")
      ctx.expect(menu.firstIndex(of: "Copy Link Address").map { $0 > at } ?? true, "above Chrome's link items", "\(menu)")
      ctx.expect(!menu.contains { $0.localizedCaseInsensitiveContains("new tab") || $0.localizedCaseInsensitiveContains("new window") },
                 "no Chrome tab / window items", "\(menu)")
      ctx.expect(!menu.contains { $0.hasPrefix("Open Image") }, "no image items for a link without one", "\(menu)")
      ctx.expectEqual(subpage.parentID, page, "Open Link as Subpage: a subpage of the page")
      ctx.expectEqual(subpage.area, .main, "Open Link as Subpage: in the page's pane")
      ctx.expectEqual(d.e2eActiveTabID(), page, "Open Link as Subpage: in the background")
      try await ctx.waitUntil("Open Link as Subpage: loads in the background (its row has the page's title)", timeout: 10) {
        ctx.tab(d, subpage.id)?.title == "Tab 7"
      }

      // 2. In the split screen: a side page, shown next to the page.
      let (_, side) = try await open(linkItems[1], on: "#link", "/tab?n=7")
      ctx.expectEqual(side.area, .side, "Open Link as Side Page: a side page")
      ctx.expect(side.parentID == nil, "Open Link as Side Page: not a subpage")
      try await ctx.waitUntil("Open Link as Side Page: shown in the split screen", timeout: 3) { snapshot()?.secondaryTabID == side.id }
      ctx.expectEqual(snapshot()?.primaryTabID, page, "Open Link as Side Page: the page stays in the main pane")
      await ctx.sleep(0.6)
      ctx.capture(w, "page-menu-split-screen")

      // 3. A separate page: a main page right below the page (and its subpage), in the background.
      let (_, separate) = try await open(linkItems[2], on: "#link", "/tab?n=7")
      ctx.expectEqual(separate.area, .main, "Open Link in Separate Page: a main page")
      ctx.expect(separate.parentID == nil, "Open Link in Separate Page: not a subpage")
      let mains = (snapshot()?.tabs ?? []).filter { $0.area == .main && $0.parentID == nil }.map(\.id)
      ctx.expectEqual(mains.firstIndex(of: separate.id), mains.firstIndex(of: page).map { $0 + 1 }, "Open Link in Separate Page: right below the page")
      ctx.expectEqual(d.e2eActiveTabID(), page, "Open Link in Separate Page: in the background")
      try await ctx.waitUntil("Open Link in Separate Page: loads in the background", timeout: 10) { ctx.tab(d, separate.id)?.title == "Tab 7" }

      // 4. A linked image: the link's items, then the image's, then its workspace icon item.
      let (thumbMenu, imageSubpage) = try await open(imageItems[0], on: "#thumb-img", "/dew-agent/dish.png")
      ctx.log("a linked image's menu: \(thumbMenu)")
      let start = try ctx.unwrap(thumbMenu.firstIndex(of: linkItems[0]), "the link items in a linked image's menu")
      ctx.expectEqual(Array(thumbMenu[start..<min(thumbMenu.count, start + 7)]), linkItems + imageItems + ["Set as Workspace Icon"],
                      "a linked image: the link's items, the image's, then Set as Workspace Icon")
      ctx.expectEqual(imageSubpage.parentID, page, "Open Image as Subpage: a subpage of the page")
      ctx.expectEqual(d.e2eActiveTabID(), page, "Open Image as Subpage: in the background")

      // 5. Set as Workspace Icon: the image's URL becomes the workspace's icon.
      _ = try await pick("Set as Workspace Icon", on: "#thumb-img") { workspace.iconURL?.lastPathComponent == "dish.png" }
      ctx.capture(w, "page-menu-workspace-icon")

      // 6. Signed in (the mock backend): Set as Profile Photo, after the workspace icon, posts the image to the account
      // and a toast says so.
      let account = try E2EDew.backend(ctx).account
      try await E2EDew.resetMock(ctx)
      try await E2EDew.signIn(ctx)
      ctx.onCleanup { try? E2EDew.signOut(ctx) }
      // The fixture image is http (the local fixture server): Dew keeps only https photos, and says so without asking the server.
      let photoMenu = try await pick("Set as Profile Photo", on: "#thumb-img") {
        app.toasts.visibleToasts.contains { $0.title == "Couldn't set your profile photo" }
      }
      ctx.expectEqual(Array(photoMenu.drop { $0 != "Set as Workspace Icon" }.prefix(2)), ["Set as Workspace Icon", "Set as Profile Photo"],
                      "signed in: Set as Profile Photo after Set as Workspace Icon")
      ctx.expect(app.toasts.visibleToasts.contains { $0.text == "Only images on https pages can be your profile photo." }, "the toast says why")
      ctx.expect(account.profile?.profileURL == nil, "no photo set")
      let patches = try await E2EDew.requests(ctx, path: "/v1/me").filter { $0["method"].string == "PATCH" }
      ctx.expect(patches.isEmpty, "nothing sent for an http image", "\(patches.count)")
      ctx.checkTree(d, "after the page menu's items")
    }

    s.test("page menu: a selection's Search item names the person's engine and sits after Copy, in a field too, or is Go to for an address; it opens the results as a subpage, switched to",
           requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let settings = try ctx.unwrap(app.commandSystem?.env.settings, "command settings")
      let engine = settings.settings.preferredSearchEngine
      settings.settings.preferredSearchEngine = .duckDuckGo
      ctx.onCleanup { settings.settings.preferredSearchEngine = engine }
      let t = try await ctx.workspace(d, "Selection menu", tree: [("page", [])])
      let (ws, page) = (t.ws, t["page"])
      try await ctx.clickRow(d, w, page)
      let b = try await ctx.readyBrowser(d, w, page, fixtureReady: false)
      try await ctx.loadFixture(b, "/tabs/menu.html")
      @MainActor func results() -> [E2ETabSnapshot] {
        d.e2eWorkspaces().first { $0.id == ws }?.tabs.filter { $0.url?.host() == "duckduckgo.com" } ?? []
      }
      /// The menu a right-click at `selector` shows, captured as `name` and closed: its titles, the search item's place
      /// and Copy's.
      @MainActor func menu(at selector: String, _ name: String, item: String) async throws -> (titles: [String], at: Int?, copy: Int?) {
        await ctx.sleep(0.5)
        let point = try await ctx.windowPoint(for: selector, handle: b)
        let shot = await WebKitRoutingE2ESuites.captureContextMenu(ctx, w, name) { await E2EInput.click(at: point, in: w, button: .right) }
        ctx.log("\(name): \(shot.titles) (picture \(shot.saved ? "kept" : "not taken"))")
        return (shot.titles, shot.titles.firstIndex(of: item), shot.titles.firstIndex(of: "Copy"))
      }

      // 1. Words on the page: the item after Copy, with Chrome's selection items, not in Dew's group at the top.
      _ = try await ctx.js(b, "getSelection().selectAllChildren(document.getElementById('words')), true")
      let words = try await menu(at: "#words", "page-menu-selection-search", item: "Search DuckDuckGo for “red flowers”")
      let at = try ctx.unwrap(words.at, "the search item in a selection's menu: \(words.titles)")
      ctx.expect(words.copy.map { at > $0 } == true, "after Copy", "\(words.titles)")
      ctx.expect(!words.titles.contains { $0.hasPrefix("Search Google") }, "no Chrome search item", "\(words.titles)")

      // 2. Words in a field: the item there too, after the field's Copy.
      _ = try await ctx.js(b, "(() => { const f = document.getElementById('field'); f.focus(); f.select(); return true })()")
      let field = try await menu(at: "#field", "page-menu-selection-search-field", item: "Search DuckDuckGo for “blue skies”")
      let fieldAt = try ctx.unwrap(field.at, "the search item in a field's menu: \(field.titles)")
      ctx.expect(field.copy.map { fieldAt > $0 } == true, "after the field's Copy", "\(field.titles)")

      // 3. An address: "Go to" it instead, in the same place (Chrome's).
      _ = try await ctx.js(b, "(() => { document.activeElement.blur(); getSelection().selectAllChildren(document.getElementById('address')); return true })()")
      let address = try await menu(at: "#address", "page-menu-selection-go-to", item: "Go to example.com")
      let goTo = try ctx.unwrap(address.at, "Go to in an address's menu: \(address.titles)")
      ctx.expect(address.copy.map { goTo > $0 } == true, "Go to after Copy", "\(address.titles)")
      ctx.expect(!address.titles.contains { $0.hasPrefix("Search ") }, "no search item beside it", "\(address.titles)")

      // 4. Picked: the engine's results, a subpage of the page, switched to.
      _ = try await ctx.js(b, "(() => { document.activeElement.blur(); getSelection().selectAllChildren(document.getElementById('words')); return true })()")
      let point = try await ctx.windowPoint(for: "#words", handle: b)
      DewEngineBootstrap.testAutoSelectNextContextMenu(b, title: "Search DuckDuckGo for “red flowers”")
      ctx.onCleanup { DewEngineBootstrap.testAutoSelectNextContextMenu(b, title: nil) }
      await E2EInput.click(at: point, in: w, button: .right)
      try await ctx.waitUntil("the results opened", timeout: 5) { results().count == 1 }
      let opened = try ctx.unwrap(results().first, "the results page")
      ctx.expectEqual(opened.parentID, page, "a subpage of the page")
      try await ctx.waitUntil("the results are switched to", timeout: 5) { d.e2eActiveTabID() == opened.id }
      ctx.checkTree(d, "after a selection's search")
    }
  }
}
