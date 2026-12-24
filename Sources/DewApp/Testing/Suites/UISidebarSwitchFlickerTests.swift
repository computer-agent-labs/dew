#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// A workspace switch draws the new workspace's sidebar as it ends up from the first frame that changes: its pinned pages,
/// the line under them and Favorites, with no frame in between (blank rows, the last workspace's rows, a jump), in Light,
/// Dark and Magic, into a workspace with a Side section too. Each
/// switch is recorded as the window server shows it (`E2EWindowStream`), and the sidebar's frames are compared with the
/// last one.
extension UISuites {
  func addSidebarSwitchFlickerTests(_ s: E2ESuite) {
    s.test("sidebar: switching workspaces draws the pinned pages and Favorites as they end up from the first changed frame",
           timeout: 300, requires: [.shellDriver, .fixtures]) { ctx in
      guard E2EWindowStream.isAvailable else { try ctx.skip("no Screen Recording: the switch can't be recorded") }
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try workspaceRowOn(ctx, app)
      // Dew's Light theme, for the captures (as it was after).
      let scheme = app.colorScheme
      app.colorScheme = .light
      ctx.onCleanup { app.colorScheme = scheme }
      let film = SwitchFilm(ctx, w, app)

      // Two Favorites (shared, so both workspaces show them), removed after.
      let favoritesBefore = Set(app.library.allFavorites.map(\.id))
      ctx.onCleanup { UISuites.removeFavorites(app, except: favoritesBefore) }
      for path in ["/theme/green.html", "/theme/blue.html"] where app.actions.favoritePlacesLeft >= 1 {
        _ = app.actions.addFavorite(url: try ctx.fixture(path), open: false)
      }

      // A and B have pinned pages (3 and 2), N has none, S has 2 and a page in Side. Every page has a title of its own, so
      // a row that shows another page's title for a frame is seen; A's page in front is its first pinned page, B's, N's
      // and S's a page further down, so the row of the page in front is another row after each switch. The pages in
      // front have colors of their own (green, blue, red), so Magic's frame takes another color at each switch.
      @MainActor func urls(_ tag: String, _ count: Int, front: String, at: Int) throws -> [URL] {
        try (0..<count).map { try ctx.fixture($0 == at ? front : "/tab", $0 == at ? [:] : ["n": "\(tag)\($0 + 1)"]) }
      }
      let a = try await ctx.workspace(d, "Flicker A", tree: (1...7).map { ("fa\($0)", []) },
                                      urls: try urls("fa", 7, front: "/theme/green.html", at: 0))
      let b = try await ctx.workspace(d, "Flicker B", tree: (1...6).map { ("fb\($0)", []) },
                                      urls: try urls("fb", 6, front: "/theme/blue.html", at: 3))
      let n = try await ctx.workspace(d, "Flicker N", tree: (1...6).map { ("fn\($0)", []) })
      let sd = try await ctx.workspace(d, "Flicker S", tree: (1...6).map { ("fs\($0)", []) },
                                       urls: try urls("fs", 6, front: "/theme/red.html", at: 2))
      @MainActor func ws(_ t: E2ETree) throws -> Workspace { try ctx.unwrap(app.library.workspace(withID: UUID(uuidString: t.ws)!), "workspace") }
      @MainActor func page(_ t: E2ETree, _ i: Int) throws -> BrowserTab { try ctx.unwrap(UUID(uuidString: t.order[i]).flatMap(app.findTab), "page \(i)") }
      let words = ["Mail", "Calendar", "Docs", "Tracker", "Notes", "Design", "Music"]
      for (t, name) in [(a, "Alpha"), (b, "Bravo"), (n, "November"), (sd, "Sierra")] {
        for i in t.order.indices { try page(t, i).title = "\(name) \(words[i % words.count])" }
      }
      let (wa, wb, wn, wsd) = (try ws(a), try ws(b), try ws(n), try ws(sd))
      await d.e2eSelectWorkspace(id: a.ws)
      for i in 0..<3 { app.actions.togglePin(try page(a, i), notify: false) }
      app.actions.goToTab(try page(a, 0))
      await d.e2eSelectWorkspace(id: b.ws)
      for i in 0..<2 { app.actions.togglePin(try page(b, i), notify: false) }
      app.actions.goToTab(try page(b, 3))
      await d.e2eSelectWorkspace(id: n.ws)
      app.actions.goToTab(try page(n, 2))
      await d.e2eSelectWorkspace(id: sd.ws)
      for i in 0..<2 { app.actions.togglePin(try page(sd, i), notify: false) }
      app.actions.toggleTabInSideView(try page(sd, 5))
      app.actions.goToTab(try page(sd, 2))
      try await self.windowAtRest(ctx, "the workspaces made", in: w)

      var results: [SwitchFilm.Result] = []
      @MainActor func go(_ to: Workspace) async { app.actions.goToWorkspace(to) }
      // Visited once each first: the switches below are to workspaces already drawn this launch.
      for t in [wa, wb, wn, wsd, wa] { await go(t); try await self.windowAtRest(ctx, "\(t.title ?? "-") drawn", in: w) }

      results.append(try await film.record("tile-A-to-B", to: wb) { await go(wb) })
      results.append(try await film.record("tile-B-to-A", to: wa) { await go(wa) })
      results.append(try await film.record("tile-A-to-N", to: wn) { await go(wn) })
      results.append(try await film.record("tile-N-to-A", to: wa) { await go(wa) })
      // Into and out of a workspace with a Side section: its pinned pages above Main's line, a page in Side.
      results.append(try await film.record("tile-A-to-S", to: wsd) { await go(wsd) })
      results.append(try await film.record("tile-S-to-A", to: wa) { await go(wa) })

      // ⌃1-9: the workspace's number among those the sidebar draws.
      let drawn = SidebarWorkspaces.shown(in: app.library, window: app.currentWorkspace)
      if let i = drawn.firstIndex(where: { $0 === wb }), i < 9 {
        results.append(try await film.record("number-A-to-B", to: wb) { app.actions.goToWorkspace(number: i + 1) })
      } else {
        ctx.log("B isn't among the first nine workspaces: the number key's switch is the tile's (goToWorkspace)")
        results.append(try await film.record("tile-A-to-B-again", to: wb) { await go(wb) })
      }

      // The bottom bar: A, just before B in it.
      let inBar = try ctx.unwrap(E2EViewFrames.frame("sidebar.bottomWorkspace.\(wa.id.uuidString)", in: w), "A in the bottom bar")
      results.append(try await film.record("bar-B-to-A", to: wa) {
        await E2EInput.click(at: NSPoint(x: inBar.midX, y: inBar.midY), in: w)
      })

      // A swipe on the sidebar to the next workspace (A, B and N were made in that order): the rows slide, so it's
      // recorded for the eye, not checked frame by frame. Mid-slide, the previews' line starts with the pin, as the
      // list's does with pinned pages above it (it was drawn without it, so the pin went for the slide and came back).
      if let row = app.workspaceRow {
        await go(wa); try await self.windowAtRest(ctx, "on A", in: w)
        let visible = app.library.visibleWorkspacesInThisWindow
        if let i = visible.firstIndex(where: { $0 === wa }), i + 1 < visible.count {
          let target = visible[i + 1]
          // The slide isn't checked; from when it lands, the sidebar stays as it ends up.
          let landed = Landed()
          let swipe = try await film.record("swipe-A-to-next", to: target, checked: false, checkFrom: { landed.at }) {
            guard let token = row.debugBeginSwipe() else { ctx.log("the swipe didn't begin"); await go(target); return }
            // − is the next workspace (`debugSwipe`).
            for step in 1...12 {
              row.debugSwipe(token, amount: -0.05 * CGFloat(step))
              await ctx.sleep(0.016)
              if step == 6 {
                // A (parked under the column) has pinned pages above its line, and so does the next one when it has
                // any. The previews take no anchors, so the swipe view says what their lines drew.
                let current = row.swipe.view?.debugPreviewLineHasPin(at: 0)
                let next = row.swipe.view?.debugPreviewLineHasPin(at: 1)
                let nextPinned = app.preferences.pinnedSectionEnabled && PinnedSection.isShown(in: target)
                ctx.expect(current == true && next == nextPinned,
                           "mid-swipe, the line of a workspace with pinned pages starts with the pin",
                           "A's preview: \(String(describing: current)), the next one's: \(String(describing: next)) (pinned pages: \(nextPinned))")
              }
            }
            row.debugSwipe(token, amount: -0.6, ended: true)
            await ctx.sleep(0.048)
            row.debugSwipe(token, amount: -1, complete: true)
            try await ctx.waitUntil("the swipe landed", timeout: 5) {
              app.currentWorkspace === target && !row.swipe.isActive && row.swipe.view?.isCovered != true
            }
            landed.at = ProcessInfo.processInfo.systemUptime
          }
          results.append(swipe)
        }
      }

      // Dark, and Magic (the default theme: the frame takes the colors of the page in front, here in the same frame
      // as the rows), into a workspace with pinned pages and one with a Side section.
      for (label, setting) in [("dark", ColorSchemeSetting.dark), ("magic", .magic)] {
        app.colorScheme = setting
        await go(wa); try await self.windowAtRest(ctx, "\(label): on A", in: w)
        results.append(try await film.record("\(label)-A-to-B", to: wb) { await go(wb) })
        await go(wa); try await self.windowAtRest(ctx, "\(label): on A again", in: w)
        results.append(try await film.record("\(label)-A-to-S", to: wsd) { await go(wsd) })
        results.append(try await film.record("\(label)-S-to-A", to: wa) { await go(wa) })
      }
      app.colorScheme = .light

      // Classic sidebar: the workspace column, the pinned pages in the list without the Pinned section.
      await ctx.classicSidebarOn()
      await go(wa); try await self.windowAtRest(ctx, "classic: on A", in: w)
      results.append(try await film.record("classic-A-to-B", to: wb) { await go(wb) })
      results.append(try await film.record("classic-B-to-N", to: wn) { await go(wn) })
      results.append(try await film.record("classic-N-to-A", to: wa) { await go(wa) })

      ctx.attachJSON(results.map(\.json), name: "switch-flicker.json", allowedWhenPrivate: true)
      for r in results {
        ctx.log("\(r.name): \(r.frames) frames, \(r.changes.count) changed at \(r.changes.map { String(format: "%.0f", $0 * 1000) }.joined(separator: ", ")) ms; " +
                "\(r.between.count) between the first and the last: \(r.between.map(\.describe).joined(separator: " | "))")
      }
    }

    // Pinned pages not loaded (after a relaunch, or released for memory) draw the icon the app keeps for them, not the
    // engine's. After a long session the app has looked up many more icons than it keeps in memory: a switch still
    // draws each pinned page's icon from its first changed frame, not the gray placeholder first while it's read again.
    s.test("sidebar: switching workspaces draws the icons of pinned pages not loaded from the first changed frame, after many icons since",
           timeout: 300, requires: [.shellDriver, .fixtures]) { ctx in
      guard E2EWindowStream.isAvailable else { try ctx.skip("no Screen Recording: the switch can't be recorded") }
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try workspaceRowOn(ctx, app)
      let scheme = app.colorScheme
      app.colorScheme = .light
      ctx.onCleanup { app.colorScheme = scheme }
      let film = SwitchFilm(ctx, w, app)

      // Each page its own icon (the fixture's `/tab?n=` colors it by n). A and B pin their first three pages; the page
      // in front of each is further down, so the pinned pages stay unloaded.
      @MainActor func urls(_ base: Int, _ count: Int) throws -> [URL] { try (0..<count).map { try ctx.fixture("/tab", ["n": "\(base + $0)"]) } }
      let a = try await ctx.workspace(d, "Icons A", tree: (1...6).map { ("ia\($0)", []) }, urls: try urls(9100, 6))
      let b = try await ctx.workspace(d, "Icons B", tree: (1...6).map { ("ib\($0)", []) }, urls: try urls(9200, 6))
      @MainActor func ws(_ t: E2ETree) throws -> Workspace { try ctx.unwrap(app.library.workspace(withID: UUID(uuidString: t.ws)!), "workspace") }
      @MainActor func page(_ t: E2ETree, _ i: Int) throws -> BrowserTab { try ctx.unwrap(UUID(uuidString: t.order[i]).flatMap(app.findTab), "page \(i)") }
      let (wa, wb) = (try ws(a), try ws(b))
      @MainActor func go(_ to: Workspace) async { app.actions.goToWorkspace(to) }
      var pinned: [BrowserTab] = []
      for (t, workspace) in [(a, wa), (b, wb)] {
        await go(workspace)
        for i in 0..<3 {
          let tab = try page(t, i)
          app.actions.goToTab(tab)
          try await ctx.waitUntil("page \(i) of \(workspace.title ?? "") has its icon", timeout: 10) {
            tab.faviconURL != nil && FaviconLoader.shared.entry(for: tab.faviconURL!, persist: true).image != nil
          }
          app.actions.togglePin(tab, notify: false)
          pinned.append(tab)
        }
        app.actions.goToTab(try page(t, 4))
        try await self.windowAtRest(ctx, "the page in front", in: w)
      }
      // Unloaded, as after a relaunch: their rows draw the icon kept for their icon's address.
      for tab in pinned {
        app.runtime.unload(tab)
        tab.liveState.faviconImage = nil
      }
      for t in [wa, wb, wa] { await go(t); try await self.windowAtRest(ctx, "\(t.title ?? "-") drawn", in: w) }
      try await ctx.waitUntil("the pinned pages aren't loaded", timeout: 5) { pinned.allSatisfy { !$0.liveState.hasBrowser } }
      try await ctx.waitUntil("the pinned pages' icons are on disk", timeout: 5) {
        pinned.allSatisfy { FaviconLoader.shared.diskCache?.load($0.faviconURL!) != nil }
      }

      // A long session's icons since (other pages' icons, previews): more than the app keeps in memory. Files
      // that don't exist: nothing is fetched, each lookup ends at once.
      let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("dew-icons-\(UUID().uuidString)")
      for i in 0..<600 { _ = FaviconLoader.shared.offlineEntry(for: scratch.appendingPathComponent("\(i).png")) }
      await ctx.sleep(0.4)  // the lookups' own work ends

      var results: [SwitchFilm.Result] = []
      results.append(try await film.record("icons-A-to-B", to: wb) { await go(wb) })
      results.append(try await film.record("icons-B-to-A", to: wa) { await go(wa) })
      ctx.attachJSON(results.map(\.json), name: "switch-icons.json", allowedWhenPrivate: true)
      for r in results {
        ctx.log("\(r.name): \(r.frames) frames, \(r.changes.count) changed at \(r.changes.map { String(format: "%.0f", $0 * 1000) }.joined(separator: ", ")) ms; " +
                "\(r.between.count) between the first and the last: \(r.between.map(\.describe).joined(separator: " | "))")
      }
    }

    // A swipe's preview of a workspace with a Side section, where a page was pinned after the preview was built: its
    // rows are built again (the pinned page above Main's line), not left with the page under New Main Page until the
    // hand-off moves it up. Pinning Main's first page, then the page right under it: neither moves a page in the
    // workspace's order, and a Side section keeps the title's distance to the list.
    s.test("sidebar: a swipe's preview of a workspace with a Side section shows the pages pinned since it was built above Main's line",
           timeout: 300, requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try workspaceRowOn(ctx, app)
      let row: WorkspaceRowController = app.workspaceRow

      // Home: a pinned page and two more. Projects (made after, so it's the next one): Main pages, one with a subpage,
      // a folder of two with a page right under it, and a page in Side, the page in front.
      let h = try await ctx.workspace(d, "Swipe Home", tree: (1...3).map { ("sh\($0)", []) })
      let p = try await ctx.workspace(d, "Swipe Projects", tree: (1...4).map { ("sp\($0)", []) }
        + [("parent", ["kid"]), ("sibling", []), ("f1", []), ("f2", []), ("after", [])])
      @MainActor func ws(_ t: E2ETree) throws -> Workspace { try ctx.unwrap(app.library.workspace(withID: UUID(uuidString: t.ws)!), "workspace") }
      @MainActor func page(_ t: E2ETree, _ i: Int) throws -> BrowserTab { try ctx.unwrap(UUID(uuidString: t.order[i]).flatMap(app.findTab), "page \(i)") }
      @MainActor func page(_ name: String) throws -> BrowserTab {
        try ctx.unwrap(p.byName[name].flatMap(UUID.init(uuidString:)).flatMap(app.findTab), "page \(name)")
      }
      for (i, title) in ["Google", "Home Mail", "Home Docs"].enumerated() { try page(h, i).title = title }
      for (i, title) in ["Doorstep", "Connectors", "Ball Chain", "Microphone"].enumerated() { try page(p, i).title = title }
      let (home, projects) = (try ws(h), try ws(p))
      await d.e2eSelectWorkspace(id: h.ws)
      app.actions.togglePin(try page(h, 0), notify: false)
      app.actions.goToTab(try page(h, 1))
      await d.e2eSelectWorkspace(id: p.ws)
      app.actions.toggleTabInSideView(try page(p, 3))
      app.actions.goToTab(try page(p, 3))
      // The folder at the end of Main with f1 and f2, and "after" right under it: in, then out again (it lands under its
      // last page).
      let folder = try ctx.unwrap(app.actions.createFolder(in: projects, name: "Reading"), "folder")
      app.actions.move([try page("f1"), try page("f2"), try page("after")], into: folder)
      app.actions.takeOutOfFolder([try page("after")])
      try await self.windowAtRest(ctx, "the folder made", in: w)
      let names = Dictionary(uniqueKeysWithValues: p.byName.map { ($0.value, $0.key) })
      @MainActor func listRows() -> [String] {
        SidebarRowsBuilder.rows(for: projects, drag: nil, hidesCreatePage: app.preferences.buttonLayout.hides(.newPageRow))
          .map { WorkspaceColumnPreview.rowKindForTesting($0) }
      }
      /// Rows with their pages and folder by name.
      @MainActor func readable(_ kinds: [String]) -> String {
        kinds.map { kind in
          var out = kind
          for (id, name) in names { out = out.replacingOccurrences(of: id, with: name) }
          return out.replacingOccurrences(of: folder.id.uuidString, with: "Reading")
        }.joined(separator: ", ")
      }
      ctx.log("Projects: \(readable(listRows()))")
      @MainActor func go(_ to: Workspace) async { app.actions.goToWorkspace(to) }
      await go(home)
      let view = try ctx.unwrap(row.swipe.view, "the swipe view")
      try await ctx.waitUntil("the previews are built", timeout: 5) { view.previewsSettledForTesting }
      try ctx.require(view.debugPreviewID(at: 1) == projects.id, "Projects waits as the next workspace",
                      "\(String(describing: view.debugPreviewID(at: 1)))")

      /// Each case: back on Home with the previews built, `change` Projects (no page changes its place), swipe to it, and
      /// mid-swipe its preview's rows are the list's: the same rows, each indented and on a card as the list will draw
      /// it. `pinned`: those pages above Main's line too.
      @MainActor func swipeCase(_ name: String, pinned: [BrowserTab] = [], _ change: () throws -> Void) async throws {
        await go(home)
        try await ctx.waitUntil("\(name): back on Home, the previews built", timeout: 5) {
          view.previewsSettledForTesting && view.debugPreviewID(at: 1) == projects.id
        }
        try change()
        try await self.windowAtRest(ctx, "\(name): changed", in: w)
        let token = try ctx.unwrap(row.debugBeginSwipe(), "\(name): the swipe began")
        for step in 1...12 {
          row.debugSwipe(token, amount: -0.05 * CGFloat(step))
          await ctx.sleep(0.016)
          if step == 8 {
            let kinds = view.debugPreviewRows(at: 1) ?? []
            let list = listRows()
            ctx.expect(!kinds.isEmpty && kinds == Array(list.prefix(kinds.count)),
                       "mid-swipe, \(name): Projects' preview shows the rows the list will",
                       "preview: \(readable(kinds)); list: \(readable(list))")
            if !pinned.isEmpty {
              let line = kinds.firstIndex(of: "line")
              let above = line != nil && pinned.allSatisfy { tab in kinds.firstIndex { $0.hasPrefix("page:\(tab.id.uuidString)") }.map { $0 < line! } ?? false }
              ctx.expect(above, "mid-swipe, \(name): its pinned pages above Main's line", readable(kinds))
            }
          }
        }
        row.debugSwipe(token, amount: -0.6, ended: true)
        await ctx.sleep(0.048)
        row.debugSwipe(token, amount: -1, complete: true)
        try await ctx.waitUntil("\(name): the swipe landed on Projects", timeout: 5) {
          app.currentWorkspace === projects && !row.swipe.isActive && row.swipe.view?.isCovered != true
        }
      }

      // Pinned while Projects waits as Home's next workspace: Main's first page, then the one right under it.
      let (doorstep, connectors) = (try page(p, 0), try page(p, 1))
      try await swipeCase("Main's first page pinned", pinned: [doorstep]) { app.actions.togglePin(doorstep, notify: false) }
      try await swipeCase("the page under it pinned", pinned: [doorstep, connectors]) { app.actions.togglePin(connectors, notify: false) }
      // 1. A folder closed, and opened again.
      try await swipeCase("the folder closed") { app.actions.toggleCollapse(folder) }
      try await swipeCase("the folder opened") { app.actions.toggleCollapse(folder) }
      // 2. A page's subpages collapsed, and shown again.
      let parent = try page("parent")
      try await swipeCase("the subpages collapsed") { parent.collapseChildren = true }
      try await swipeCase("the subpages shown") { parent.collapseChildren = false }
      // 3. A page indented under the page above it (its subpage showing), then its indent removed.
      let sibling = try page("sibling")
      try await swipeCase("a page indented") { app.actions.indentPages([sibling], indent: true) }
      try ctx.require(sibling.parent === parent, "the page went under the page above it", "\(String(describing: sibling.parent?.id))")
      try await swipeCase("its indent removed") { app.actions.indentPages([sibling], indent: false) }
      // 4. The page under the folder joins it at its bottom edge, then leaves it.
      let after = try page("after")
      try await swipeCase("a page joined the folder") { app.actions.move([after], into: folder) }
      try ctx.require(FolderLayout.folder(of: after) === folder, "the page joined the folder")
      try await swipeCase("the page left the folder") { app.actions.takeOutOfFolder([after]) }
    }

    // The previews keep their size while the window is live-resized (setup's growth animates the window's frame, which
    // AppKit counts as one): a new height rebuilt every preview's rows on each frame. A swipe begun as the resize ends,
    // before the previews would take its size at idle, still shows the rows of the new height; with no swipe, they take
    // it at idle.
    s.test("sidebar: a swipe begun as the window ends growing shows previews with the rows of its new height, and the previews wait out the resize",
           timeout: 120, requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try workspaceRowOn(ctx, app)
      let row: WorkspaceRowController = app.workspaceRow
      let frame = w.frame
      ctx.onCleanup { if w.frame != frame { w.setFrame(frame, display: true) } }
      // Shorter by 240 pt, so growing back shows more of Projects' pages (it has more than either height shows).
      let short = NSRect(x: frame.minX, y: frame.minY + 240, width: frame.width, height: frame.height - 240)
      let h = try await ctx.workspace(d, "Resize Home", tree: (1...3).map { ("rh\($0)", []) })
      let p = try await ctx.workspace(d, "Resize Projects", tree: (1...60).map { ("rp\($0)", []) })
      let home = try ctx.unwrap(app.library.workspace(withID: UUID(uuidString: h.ws)!), "Home")
      let projects = try ctx.unwrap(app.library.workspace(withID: UUID(uuidString: p.ws)!), "Projects")
      app.actions.goToWorkspace(home)
      let view = try ctx.unwrap(row.swipe.view, "the swipe view")
      /// The rows the list shows there: its first ones, as many whole ones as fit under the title and over `card` points.
      @MainActor func expected(card: CGFloat = 0) -> [String] {
        let rows = SidebarRowsBuilder.rows(for: projects, drag: nil, hidesCreatePage: app.preferences.buttonLayout.hides(.newPageRow))
        let top = Sidebar.columnLead(showsFavorites: false, addressInSidebar: view.addressInSidebar)
          - Sidebar.columnLift(addressInSidebar: view.addressInSidebar)
          + RowSize.title + Sidebar.titleToList(of: projects) + TabListRowMetrics.actionsRowHeight(atTop: true)
        return Array(rows.prefix(1 + Int((view.bounds.height - card - top + 0.5) / RowSize.pitch))).map { WorkspaceColumnPreview.rowKindForTesting($0) }
      }
      /// Animates the window to `to` as setup's growth does (AppKit counts it as a live resize), watching the previews'
      /// size, then runs `then` as the resize ends: before the idle wait (`previewResizeDelay`) is over.
      @MainActor func grow(_ to: NSRect, then: @MainActor () -> Void) async throws -> (sawResize: Bool, heldThrough: Bool) {
        let held = view.debugPreviewSize(at: 1)
        var sawResize = false, heldThrough = true
        NSAnimationContext.runAnimationGroup({ context in
          context.duration = 0.4
          w.animator().setFrame(to, display: true)
        }, completionHandler: nil)
        let deadline = CACurrentMediaTime() + 3
        while CACurrentMediaTime() < deadline, w.frame != to || w.inLiveResize {
          if view.inLiveResize {
            sawResize = true
            if view.debugPreviewSize(at: 1) != held { heldThrough = false }
          }
          await ctx.sleep(0.008)
        }
        then()
        return (sawResize, heldThrough)
      }

      // Short, the previews built for it (a frame set at once, not a live resize: they take it at once).
      w.setFrame(short, display: true)
      try await ctx.waitUntil("short, the previews built for its height", timeout: 5) {
        view.previewsSettledForTesting && view.debugPreviewID(at: 1) == projects.id && view.debugPreviewSize(at: 1) == view.bounds.size
      }
      let shortRows = view.debugPreviewRows(at: 1) ?? []

      // 1. Grown, and a swipe begun as the resize ends: inside the wait before idle.
      var atBegin: (size: CGSize?, bounds: CGSize, rows: [String], expected: [String])?
      var token: UUID?
      var waitingAtBegin = false
      let first = try await grow(frame) {
        waitingAtBegin = view.debugPreviewSize(at: 1) != view.bounds.size
        token = row.debugBeginSwipe()
        atBegin = (view.debugPreviewSize(at: 1), view.bounds.size, view.debugPreviewRows(at: 1) ?? [], expected())
      }
      try ctx.require(first.sawResize, "the growth ran as a live resize", "no frame of it had inLiveResize")
      ctx.expect(first.heldThrough, "the previews kept their size through the growth")
      ctx.expect(waitingAtBegin, "the swipe began while the previews still waited for the grown height (inside the idle wait)")
      let begun = try ctx.unwrap(atBegin, "the swipe's start was read")
      try ctx.require(token != nil, "the swipe began")
      ctx.expect(begun.size == begun.bounds, "at the swipe's start, Projects' preview has the grown height",
                 "preview \(String(describing: begun.size)), view \(begun.bounds)")
      ctx.expect(begun.rows == begun.expected && begun.rows.count > shortRows.count,
                 "at the swipe's start, Projects' preview shows the rows the grown height shows",
                 "preview \(begun.rows.count) rows, expected \(begun.expected.count), short \(shortRows.count)")
      if let token {
        row.debugSwipe(token, amount: 0, ended: true)
        row.debugSwipe(token, amount: 0, complete: true)
      }
      try await ctx.waitUntil("the swipe over, back on Home", timeout: 5) {
        !row.swipe.isActive && app.currentWorkspace === home && view.previewsSettledForTesting
      }

      // 2. Short again at once, then grown with no swipe: the previews take the new height at idle after it.
      w.setFrame(short, display: true)
      try await ctx.waitUntil("short again, the previews built for it", timeout: 5) {
        view.previewsSettledForTesting && view.debugPreviewSize(at: 1) == view.bounds.size
      }
      let second = try await grow(frame) {}
      try ctx.require(second.sawResize, "the second growth ran as a live resize", "no frame of it had inLiveResize")
      ctx.expect(second.heldThrough, "the previews kept their size through the second growth")
      try await ctx.waitUntil("at idle after it, the previews took the grown height", timeout: 3) {
        view.previewsSettledForTesting && view.debugPreviewSize(at: 1) == view.bounds.size
      }
      ctx.expect(view.debugPreviewRows(at: 1) == expected(), "at idle, Projects' preview shows the rows the grown height shows",
                 "preview \(view.debugPreviewRows(at: 1)?.count ?? 0) rows, expected \(expected().count)")

      // A card docked under the list (Update ready) shortens the previews' list as it does the real one's.
      let update = app.readyUpdateVersion
      ctx.onCleanup { app.readyUpdateVersion = update }
      app.readyUpdateVersion = "9.9.9"
      try await ctx.waitUntil("the update card shows", timeout: 3) { E2EViewFrames.frame("sidebar.updateReady", in: w) != nil }
      try await ctx.waitUntil("the previews built for the list over the card", timeout: 3) {
        view.cardRoom > 0 && view.previewsSettledForTesting
      }
      let card = try ctx.unwrap(E2EViewFrames.frame("sidebar.updateReady", in: w), "the update card")
      let overCard = expected(card: card.maxY + 8 - view.convert(view.bounds, to: nil).minY)
      ctx.expect(view.debugPreviewRows(at: 1) == overCard && overCard.count < expected().count,
                 "with a card under the list, Projects' preview shows the rows that fit over it",
                 "preview \(view.debugPreviewRows(at: 1)?.count ?? 0) rows, expected \(overCard.count), without the card \(expected().count)")
      app.readyUpdateVersion = update
      try await ctx.waitUntil("the card gone, the previews built for the whole list again", timeout: 3) {
        view.cardRoom == 0 && view.previewsSettledForTesting
      }
      ctx.expect(view.debugPreviewRows(at: 1) == expected(), "without the card, Projects' preview shows the rows of the whole height again",
                 "preview \(view.debugPreviewRows(at: 1)?.count ?? 0) rows, expected \(expected().count)")

      // 3. A live resize that ends at the height it started from, with a preview built during it at a height on the way
      // (warm-up building a missing one): the window shrinks, Projects' preview is built midway, and the window grows back
      // before the idle wait is over. Each preview then takes the window's height at idle, though the window ends at the
      // height it started from.
      try await ctx.waitUntil("back at full height, the previews built for it", timeout: 5) {
        view.previewsSettledForTesting && view.debugPreviewID(at: 1) == projects.id && view.debugPreviewSize(at: 1) == view.bounds.size
      }
      let full = view.bounds.size
      NSAnimationContext.runAnimationGroup({ context in
        context.duration = 0.8
        w.animator().setFrame(short, display: true)
      }, completionHandler: nil)
      try await ctx.waitUntil("midway through the shrink", timeout: 3, poll: 0.008) {
        w.inLiveResize && view.inLiveResize && view.bounds.height < full.height - 60
      }
      let midway = view.bounds.size
      try ctx.require(view.debugBuildPreview(at: 1, size: midway), "Projects' preview built midway")
      try await ctx.waitUntil("the shrink over", timeout: 3, poll: 0.008) { w.frame == short && !w.inLiveResize }
      let back = try await grow(frame) {}
      ctx.log("Projects' preview built at \(Int(midway.height)) pt; full \(Int(full.height)), short \(Int(short.height)) (window)")
      try ctx.require(back.sawResize, "the growth back ran as a live resize", "no frame of it had inLiveResize")
      try await ctx.waitUntil("at idle, every preview built for the window's height", timeout: 3) {
        view.previewsSettledForTesting && (-2...2).allSatisfy { view.debugPreviewSize(at: $0).map { $0 == view.bounds.size } ?? true }
      }
      let sizes = (-2...2).compactMap { k in view.debugPreviewSize(at: k).map { "\(k): \(Int($0.height))" } }
      ctx.log("previews after the round trip (view \(Int(view.bounds.height)) pt): \(sizes.joined(separator: ", "))")
    }

    // A swipe's preview lights Main and Side as the list will once the workspace lands: the Side page only while the split
    // screen will show it, the pane with the keyboard as it will be (a Side page hands it to Main when the split won't
    // show), a page in a folder's card as its own. What's lit (pills and section titles) is read mid-swipe and while the
    // preview stands in, then from the list right after the hand-off, and must be the same.
    s.test("sidebar: a swipe's preview lights Main and Side, and its pages in folders, as the list does once it lands",
           timeout: 200, requires: [.shellDriver]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try workspaceRowOn(ctx, app)
      let row: WorkspaceRowController = app.workspaceRow
      // Home, then Projects and Third after it, in that order.
      let h = try await ctx.workspace(d, "Swipe Lights Home", tree: [("h0", [])])
      let p = try await ctx.workspace(d, "Swipe Lights Projects", tree: [("p0", []), ("p1", []), ("p2", [])])
      let t = try await ctx.workspace(d, "Swipe Lights Third", tree: [("t0", []), ("t1", [])])
      @MainActor func ws(_ t: E2ETree) throws -> Workspace { try ctx.unwrap(app.library.workspace(withID: UUID(uuidString: t.ws)!), "workspace") }
      @MainActor func page(_ t: E2ETree, _ i: Int) throws -> BrowserTab { try ctx.unwrap(UUID(uuidString: t.order[i]).flatMap(app.findTab), "page \(i)") }
      let (home, projects, third) = (try ws(h), try ws(p), try ws(t))
      var names: [UUID: String] = [:]
      for (tree, prefix) in [(p, "p"), (t, "t")] {
        for (i, id) in tree.order.enumerated() { if let id = UUID(uuidString: id) { names[id] = "\(prefix)\(i)" } }
      }

      /// What's lit in `space`'s rows: each page row's pill (`p0`…) and each section title's (`label:main`, `label:side`),
      /// as its swipe preview draws them (every page row in it, one a folder's card holds too) or, with `preview` false,
      /// the list.
      @MainActor func lit(_ space: Workspace, preview: Bool) -> [String: String] {
        var out: [String: String] = [:]
        @MainActor func walk(_ v: NSView, inPreview: Bool) {
          if let column = v as? WorkspaceColumnPreview, !inPreview {
            if preview, column.workspace === space { for sub in column.subviews { walk(sub, inPreview: true) } }
            return
          }
          if !preview, v.isHidden { return }
          if inPreview == preview {
            let pageRow = preview ? v.superview is WorkspaceColumnPreview || v.superview is CardedTabRow : true
            if let r = v as? TabRow, r.tab.workspace === space, pageRow, preview || (!r.isPreview && !r.drawOnly) {
              out[names[r.tab.id] ?? r.tab.id.uuidString] = r.drawnForTesting.pill
            }
            if let label = v as? SectionLabel { out["label:\(label.section)"] = label.focusedForTesting ? "lit" : "-" }
          }
          for sub in v.subviews { walk(sub, inPreview: inPreview) }
        }
        if let content = w.contentView { walk(content, inPreview: false) }
        return out
      }
      @MainActor func readable(_ lit: [String: String]) -> String { lit.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ", ") }
      /// `preview` (read as `step`) lights what `list` does, for each of the list's rows it draws.
      @MainActor func same(_ step: String, _ preview: [String: String], _ list: [String: String]) {
        let compared = preview.filter { list[$0.key] != nil }
        let differ = compared.filter { list[$0.key] != $0.value }
        ctx.log("\(step): preview \(readable(preview)); list \(readable(list))")
        ctx.expect(compared.count >= 3 && differ.isEmpty, "\(step): the preview lights what the list does",
                   "preview: \(readable(preview)); list: \(readable(list))")
      }
      /// From the current workspace, the previews built with `next` waiting.
      @MainActor func ready(_ name: String, next: Workspace) async throws {
        let built = await ctx.poll(timeout: 5) {
          guard let view = row.swipe.view else { return false }
          return view.previewsSettledForTesting && view.debugPreviewID(at: 1) == next.id
        }
        try ctx.require(built, "\(name): the previews built, \(next.title) next")
        try await self.windowAtRest(ctx, "\(name): \(next.title ?? "-") next", in: w)
      }
      /// A swipe on to the next workspace: `mid` at two fifths of the way, then let go, to `release`.
      @MainActor func drag(_ token: UUID, release: CGFloat = -1, mid: @MainActor () -> Void = {}) async {
        for step in 1...12 {
          row.debugSwipe(token, amount: -0.05 * CGFloat(step))
          await ctx.sleep(0.016)
          if step == 8 { mid() }
        }
        row.debugSwipe(token, amount: -0.6, ended: true)
        await ctx.sleep(release == -1 ? 0.048 : 0.016)
        row.debugSwipe(token, amount: release, complete: release == -1)
      }
      /// `space`'s preview as it stands in while `busy`, compared with the list once the list takes over; the list's.
      @MainActor func handedOff(_ step: String, _ space: Workspace, busy: @MainActor () -> Bool) async -> [String: String] {
        var standing: [String: String] = [:]
        let started = ProcessInfo.processInfo.systemUptime
        @MainActor func listed() -> Bool { app.dragController.tabList?.listedWorkspaceID == space.id }
        repeat {
          let now = lit(space, preview: true)
          if !now.isEmpty { standing = now }
          await ctx.sleep(0.004)
        } while (busy() || !listed()) && ProcessInfo.processInfo.systemUptime - started < 5
        // The layout AppKit does before it draws: a read mid-turn, after the list took the workspace and before its cells
        // were placed, would see what never reaches the screen.
        w.contentView?.layoutSubtreeIfNeeded()
        let list = lit(space, preview: false)
        same(step, standing, list)
        return list
      }
      /// From Home, a swipe to Projects: its preview mid-swipe and as it stands in, against the list.
      @MainActor func swipeCase(_ name: String) async throws {
        app.actions.goToWorkspace(home)
        try await ready(name, next: projects)
        let token = try ctx.unwrap(row.debugBeginSwipe(), "\(name): the swipe began")
        var mid: [String: String] = [:]
        await drag(token) { mid = lit(projects, preview: true) }
        let landed = await handedOff("\(name), as it lands", projects) { row.swipe.isActive || row.swipe.view?.isCovered == true }
        try ctx.require(app.currentWorkspace === projects, "\(name): landed on Projects")
        same("\(name), mid-swipe", mid, landed)
      }
      @MainActor func sideHasKeys(_ space: Workspace, _ side: BrowserTab, _ name: String) async throws {
        await d.e2eSelectWorkspace(id: space.id.uuidString)
        app.actions.goToTab(side)
        _ = await ctx.poll(timeout: 0.6) { space.liveState.focusedOn == .secondary && space.secondaryTab === side }
        try ctx.require(space.liveState.focusedOn == .secondary && space.secondaryTab === side,
                        "\(name): \(space.title)'s Side page has the keyboard", "\(space.liveState.focusedOn)")
      }

      // Projects' Side page has the keyboard, and the split screen closes as it lands from Home (no Side page there):
      // Main is lit, as the Side page hands Main the keyboard. Only with the Side page not remembered per workspace:
      // remembered (the default), it opens again as Projects lands.
      let (p0, p2, t1) = (try page(p, 0), try page(p, 2), try page(t, 1))
      let remembers = app.preferences.rememberSidePagePerWorkspace
      ctx.onCleanup { app.preferences.rememberSidePagePerWorkspace = remembers }
      app.preferences.rememberSidePagePerWorkspace = false
      await d.e2eSelectWorkspace(id: p.ws)
      app.actions.toggleTabInSideView(p2)
      try await sideHasKeys(projects, p2, "side-closed")
      try await swipeCase("side-closed")
      app.preferences.rememberSidePagePerWorkspace = remembers

      // A quick chain from Home, Third's Side page with the keyboard too: the swipe to Projects is caught still
      // settling, Projects lands at once with the panes held for the chain, and the chain goes on to Third. At each
      // landing the preview standing in lights what the list does, and the list still does once the chain settles
      // (the keyboard moved as each landed, not once the panes show).
      await d.e2eSelectWorkspace(id: t.ws)
      app.actions.toggleTabInSideView(t1)
      try await sideHasKeys(third, t1, "chain")
      try await sideHasKeys(projects, p2, "chain")
      app.actions.goToWorkspace(home)
      try await ready("chain", next: projects)
      let first = try ctx.unwrap(row.debugBeginSwipe(), "chain: the first swipe began")
      await drag(first, release: -0.75)
      let second = try ctx.unwrap(row.debugBeginSwipe(), "chain: the second swipe began")
      try ctx.require(app.currentWorkspace === projects && app.presentationHold != nil, "chain: Projects landed mid-chain, the panes held")
      _ = await handedOff("chain, Projects mid-chain", projects) { row.swipe.view?.isCovered == true }
      await drag(second)
      let atThird = await handedOff("chain, Third", third) { row.swipe.isActive || row.swipe.view?.isCovered == true }
      try ctx.require(app.currentWorkspace === third, "chain: landed on Third")
      try await ctx.waitUntil("chain: the chain settles", timeout: 5) { app.presentationHold == nil }
      try await self.windowAtRest(ctx, "chain: settled", in: w)
      let settled = lit(third, preview: false)
      ctx.expect(settled == atThird, "chain: once the chain settles the list lights what it did as Third landed",
                 "landed: \(readable(atThird)); settled: \(readable(settled))")

      // Projects' page in front is in a folder (its rows on a card): lit as its own, not drawn as another workspace's.
      let folder = try ctx.unwrap(app.actions.createFolder(in: projects, name: "Reading"), "folder")
      app.actions.move([p0], into: folder)
      await d.e2eSelectWorkspace(id: p.ws)
      app.actions.goToTab(p0)
      try await self.windowAtRest(ctx, "folder: the page in front", in: w)
      try ctx.require(FolderLayout.folder(of: p0) === folder && projects.primaryTab === p0, "folder: Projects' page in front is in the folder")
      try await swipeCase("folder")

      // A quick chain from Projects, its Side page shown, into Third with none: the switch closes the split screen,
      // and Projects' column, sliding away, keeps its Side page lit as it showed it (`leftInSwipe`).
      if let side = third.secondaryTab { app.actions.toggleTabInSideView(side) }
      try ctx.require(third.secondaryTab == nil, "side-left: Third has no Side page")
      // Projects' Side page shown beside Main, Main with the keyboard: its Side page out to Main and back opens the split.
      await d.e2eSelectWorkspace(id: p.ws)
      app.actions.toggleTabInSideView(p2)
      app.actions.toggleTabInSideView(p2)
      app.actions.goToTab(p0)
      try await self.windowAtRest(ctx, "side: the page in front", in: w)
      try ctx.require(app.currentWorkspace === projects && app.splitScreenShowsSideTab && projects.secondaryTab === p2,
                      "side-left: on Projects, its Side page shown")
      try await ready("side-left", next: third)
      try await ctx.waitUntil("side-left: Projects' own preview built", timeout: 5) { lit(projects, preview: true).count >= 3 }
      let shown = lit(projects, preview: true)
      let chain = try ctx.unwrap(row.debugBeginSwipe(), "side-left: the first swipe began")
      await drag(chain, release: -0.75)
      let caught = try ctx.unwrap(row.debugBeginSwipe(), "side-left: the second swipe began")
      try ctx.require(app.currentWorkspace === third && !app.splitScreenShowsSideTab, "side-left: Third landed mid-chain, the split screen closed")
      await ctx.sleep(0.1)  // mid-chain, still sliding
      let sliding = lit(projects, preview: true)
      ctx.expect(sliding.count >= 3 && sliding == shown, "side-left: Projects' column sliding away keeps its Side page lit as it showed it",
                 "before \(readable(shown)); sliding away \(readable(sliding))")
      row.debugSwipe(caught, amount: 0, ended: true)
      try await ctx.waitUntil("side-left: the chain settles", timeout: 5) { app.presentationHold == nil && !row.swipe.isActive }
    }

    // A swipe's preview draws its workspace in the colors the list takes once it lands: the arriving workspace's own
    // theme (Personal colors of its own, or the app's theme) and, in Magic, its page in front's colors, not the colors of
    // the workspace being left. Each page row's pill and each section title's color are read mid-swipe and while the
    // preview stands in, then from the list right after the hand-off, and must be the same.
    s.test("sidebar: a swipe's preview draws the highlights, Main and Side in the colors the list has once it lands",
           timeout: 300, requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try workspaceRowOn(ctx, app)
      let row: WorkspaceRowController = app.workspaceRow
      let (scheme, appearance) = (app.colorScheme, NSApp.appearance)
      ctx.onCleanup {
        NSApp.appearance = appearance
        app.colorScheme = scheme
      }
      // Home: a green page. Projects (made after, the next one): a red page in front, a blue one and a white one. Third
      // (the one after): a blue page. Each page but the white one has colors of its own, so Magic gives each workspace
      // other colors; a white page has none and keeps the colors of the page before it.
      let h = try await ctx.workspace(d, "Swipe Colors Home", tree: [("h0", [])], urls: [try ctx.fixture("/theme/green.html")])
      let p = try await ctx.workspace(d, "Swipe Colors Projects", tree: [("p0", []), ("p1", []), ("p2", [])],
                                      urls: [try ctx.fixture("/theme/red.html"), try ctx.fixture("/theme/blue.html"),
                                             try ctx.fixture("/theme/white.html")])
      let t = try await ctx.workspace(d, "Swipe Colors Third", tree: [("t0", [])], urls: [try ctx.fixture("/theme/blue.html")])
      // For the blended background: a dark page's workspace, a light page's after it, and a green page's after that.
      let bd = try await ctx.workspace(d, "Swipe Blend Dark", tree: [("bd0", [])], urls: [try ctx.fixture("/theme/night.html")])
      let bl = try await ctx.workspace(d, "Swipe Blend Light", tree: [("bl0", [])], urls: [try ctx.fixture("/theme/cream.html")])
      let bt = try await ctx.workspace(d, "Swipe Blend Third", tree: [("bt0", [])], urls: [try ctx.fixture("/theme/green.html")])
      @MainActor func ws(_ t: E2ETree) throws -> Workspace { try ctx.unwrap(app.library.workspace(withID: UUID(uuidString: t.ws)!), "workspace") }
      @MainActor func page(_ t: E2ETree, _ i: Int) throws -> BrowserTab { try ctx.unwrap(UUID(uuidString: t.order[i]).flatMap(app.findTab), "page \(i)") }
      let (home, projects, third) = (try ws(h), try ws(p), try ws(t))
      var names: [UUID: String] = [:]
      for (tree, prefix) in [(h, "h"), (p, "p"), (t, "t")] {
        for (i, id) in tree.order.enumerated() { if let id = UUID(uuidString: id) { names[id] = "\(prefix)\(i)" } }
      }
      // Each page shown once, until it has told its colors (its theme color and the color at its top), Projects' red
      // page left in front.
      for (tree, n) in [(bt, 1), (bl, 1), (bd, 1), (t, 1), (p, 3), (h, 1)] {
        await d.e2eSelectWorkspace(id: tree.ws)
        for i in (0..<n).reversed() {
          let shown = try page(tree, i)
          let themed = !(tree.ws == p.ws && i == 2)
          app.actions.goToTab(shown)
          try await ctx.waitUntil("\(names[shown.id] ?? "page") told its colors", timeout: 10) {
            (!themed || shown.liveState.themeColor != nil) && shown.liveState.pageTopColor != nil
          }
        }
      }
      // Projects' blue page in Side, its red one in front: both its section titles show, Main's lit.
      await d.e2eSelectWorkspace(id: p.ws)
      app.actions.toggleTabInSideView(try page(p, 1))
      app.actions.goToTab(try page(p, 0))
      try await self.windowAtRest(ctx, "the page in front", in: w)

      /// The colors `space`'s rows draw: each page row's pill (`p0`…), each section title (`label:main`, `label:side`)
      /// and its symbol (`symbol:main`, `symbol:side`), as its swipe preview draws them or, with `preview` false, the
      /// list; `dark` the window's.
      @MainActor func colors(_ space: Workspace, preview: Bool) -> [String: String] {
        var out: [String: String] = [:]
        @MainActor func walk(_ v: NSView, inPreview: Bool) {
          if let column = v as? WorkspaceColumnPreview, !inPreview {
            if preview, column.workspace === space { for sub in column.subviews { walk(sub, inPreview: true) } }
            return
          }
          if !preview, v.isHidden { return }
          if inPreview == preview {
            let pageRow = preview ? v.superview is WorkspaceColumnPreview || v.superview is CardedTabRow : true
            if let r = v as? TabRow, r.tab.workspace === space, pageRow, preview || (!r.isPreview && !r.drawOnly) {
              out[names[r.tab.id] ?? r.tab.id.uuidString] = r.drawnForTesting.pillColor
            }
            if let label = v as? SectionLabel {
              out["label:\(label.section)"] = label.titleColorForTesting
              out["symbol:\(label.section)"] = label.symbolColorForTesting
            }
          }
          for sub in v.subviews { walk(sub, inPreview: inPreview) }
        }
        if let content = w.contentView { walk(content, inPreview: false) }
        if !out.isEmpty { out["dark"] = ColorMath.isDark(w.effectiveAppearance) ? "yes" : "no" }
        return out
      }
      @MainActor func readable(_ colors: [String: String]) -> String {
        colors.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ", ")
      }
      /// `preview` (read as `step`) draws in the colors `list` does, for each of the list's rows it draws.
      @MainActor func same(_ step: String, _ preview: [String: String], _ list: [String: String]) {
        let compared = preview.filter { list[$0.key] != nil && $0.key != "dark" }
        let differ = compared.filter { list[$0.key] != $0.value }
        ctx.log("\(step): preview \(readable(preview)); list \(readable(list))")
        ctx.expect(!compared.isEmpty && differ.isEmpty, "\(step): the preview draws in the colors the list has",
                   compared.isEmpty ? "preview: \(readable(preview)); list: \(readable(list))"
                     : differ.keys.sorted().map { "\($0): preview \(preview[$0]!), list \(list[$0]!)" }.joined(separator: "; "))
      }

      /// From `from`, a swipe to the next workspace, `to`: its preview's colors mid-swipe (compared only when the window
      /// lands in the same light or dark, as the preview resolves its colors in the window's) and as it stands in until
      /// the hand-off, against the list's right after.
      @MainActor func swipeCase(_ name: String, from: Workspace, to: Workspace) async throws {
        app.actions.goToWorkspace(from)
        let built = await ctx.poll(timeout: 5) {
          guard let view = row.swipe.view else { return false }
          return view.previewsSettledForTesting && view.debugPreviewID(at: 1) == to.id
        }
        try ctx.require(built, "\(name): the previews built, \(to.title) next")
        try await self.windowAtRest(ctx, "\(name): the previews built", in: w)
        let token = try ctx.unwrap(row.debugBeginSwipe(), "\(name): the swipe began")
        var mid: [String: String] = [:]
        for step in 1...12 {
          row.debugSwipe(token, amount: -0.05 * CGFloat(step))
          await ctx.sleep(0.016)
          if step == 8 { mid = colors(to, preview: true) }
        }
        row.debugSwipe(token, amount: -0.6, ended: true)
        await ctx.sleep(0.048)
        row.debugSwipe(token, amount: -1, complete: true)
        var standing: [String: String] = [:]
        let started = ProcessInfo.processInfo.systemUptime
        @MainActor func listed() -> Bool { app.dragController.tabList?.listedWorkspaceID == to.id }
        repeat {
          let now = colors(to, preview: true)
          if !now.isEmpty { standing = now }
          await ctx.sleep(0.004)
        } while (row.swipe.isActive || row.swipe.view?.isCovered == true || !listed())
          && ProcessInfo.processInfo.systemUptime - started < 5
        w.contentView?.layoutSubtreeIfNeeded()
        let list = colors(to, preview: false)
        try ctx.require(app.currentWorkspace === to, "\(name): landed on \(to.title)")
        same("\(name), as it lands", standing, list)
        if mid["dark"] == list["dark"] {
          same("\(name), mid-swipe", mid, list)
        } else {
          ctx.log("\(name): mid-swipe in another light or dark than it lands in, not compared: \(readable(mid))")
        }
      }

      // Magic, from the page in front: Projects' red page after Home's green one, on a dark Mac.
      NSApp.appearance = NSAppearance(named: .darkAqua)
      try await ctx.waitUntil("the palette has the Mac's appearance (dark)", timeout: 3) { app.palette.systemIsDark }
      app.colorScheme = .magic
      try await swipeCase("magic", from: home, to: projects)
      // …Projects' white page in front, which has no colors of its own: it keeps the colors the window has.
      await d.e2eSelectWorkspace(id: p.ws)
      app.actions.goToTab(try page(p, 2))
      try await self.windowAtRest(ctx, "Projects' white page in front", in: w)
      try await swipeCase("magic-white", from: home, to: projects)
      await d.e2eSelectWorkspace(id: p.ws)
      app.actions.goToTab(try page(p, 0))
      try await self.windowAtRest(ctx, "Projects' page in front", in: w)
      // …and a quick chain from Home: the swipe to Projects is caught still settling, Projects lands with the panes held
      // for the chain (the window's colors stay those of the pages they still show), and the chain goes on to Third.
      // At each landing the preview standing in draws in the colors the list has.
      app.actions.goToWorkspace(home)
      let chainReady = await ctx.poll(timeout: 5) {
        guard let view = row.swipe.view else { return false }
        return view.previewsSettledForTesting && view.debugPreviewID(at: 1) == projects.id
      }
      try ctx.require(chainReady, "chain: the previews built, Projects next")
      try await self.windowAtRest(ctx, "chain: the previews built", in: w)
      @MainActor func chainStep(_ step: String, _ space: Workspace, busy: @MainActor () -> Bool) async {
        var standing: [String: String] = [:]
        let started = ProcessInfo.processInfo.systemUptime
        repeat {
          let now = colors(space, preview: true)
          if !now.isEmpty { standing = now }
          await ctx.sleep(0.004)
        } while (busy() || app.dragController.tabList?.listedWorkspaceID != space.id) && ProcessInfo.processInfo.systemUptime - started < 5
        w.contentView?.layoutSubtreeIfNeeded()
        same(step, standing, colors(space, preview: false))
      }
      let first = try ctx.unwrap(row.debugBeginSwipe(), "chain: the first swipe began")
      for step in 1...12 {
        row.debugSwipe(first, amount: -0.05 * CGFloat(step))
        await ctx.sleep(0.016)
      }
      row.debugSwipe(first, amount: -0.6, ended: true)
      await ctx.sleep(0.016)
      row.debugSwipe(first, amount: -0.75)
      let second = try ctx.unwrap(row.debugBeginSwipe(), "chain: the second swipe began")
      try ctx.require(app.currentWorkspace === projects && app.presentationHold != nil, "chain: Projects landed mid-chain, the panes held")
      await chainStep("chain, Projects mid-chain", projects) { row.swipe.view?.isCovered == true }
      for step in 1...12 {
        row.debugSwipe(second, amount: -0.05 * CGFloat(step))
        await ctx.sleep(0.016)
      }
      row.debugSwipe(second, amount: -0.6, ended: true)
      await ctx.sleep(0.048)
      row.debugSwipe(second, amount: -1, complete: true)
      await chainStep("chain, Third", third) { row.swipe.isActive || row.swipe.view?.isCovered == true }
      try ctx.require(app.currentWorkspace === third, "chain: landed on Third")
      try await ctx.waitUntil("chain: the chain settles", timeout: 5) { app.presentationHold == nil }
      // Projects with Personal colors of its own, Home and Third on the app's theme: into Projects and out of it, on the
      // app's Light theme, then on its Dark one (a workspace's colors take the app's light or dark).
      projects.theme = CustomTheme.default.taking(CustomTheme.colorPresets[3])
      for appTheme in [ColorSchemeSetting.light, .dark] {
        app.colorScheme = appTheme
        try await swipeCase("\(appTheme)-into-own-colors", from: home, to: projects)
        try await swipeCase("\(appTheme)-out-of-own-colors", from: projects, to: third)
      }
      // On Projects, its Side page shown, Home and Third's previews waiting: a drag of the split screen's divider, and a
      // page loading in Third under Magic, build no preview's rows again; only the colors are worked out again.
      await d.e2eSelectWorkspace(id: p.ws)
      app.actions.goToTab(try page(p, 1))
      app.actions.goToTab(try page(p, 0))
      let waiting = await ctx.poll(timeout: 5) {
        guard let view = row.swipe.view else { return false }
        return view.previewsSettledForTesting && view.debugPreviewID(at: 1) == third.id && app.rightPanel.showing
      }
      try ctx.require(waiting, "re-reads: on Projects, its Side page shown, the previews built")
      try await self.windowAtRest(ctx, "re-reads: the previews built", in: w)
      let (rebuilds, applies) = (WorkspaceColumnPreview.rebuildsForTesting, PreviewColors.appliesForTesting)
      let start = app.rightPanel.width
      for step in 1...20 {
        app.rightPanel.dragDivider(to: start + CGFloat(step % 10) * 6)
        await ctx.sleep(0.016)
      }
      app.rightPanel.dividerDragging = false
      await ctx.sleep(0.4)  // late re-reads counted too
      let dragged = (WorkspaceColumnPreview.rebuildsForTesting - rebuilds, PreviewColors.appliesForTesting - applies)
      ctx.log("re-reads: a divider drag of 20 steps: \(dragged.0) rebuilds, \(dragged.1) colors worked out")
      ctx.expect(dragged == (0, 0), "re-reads: a divider drag builds no preview again and works out no colors", "\(dragged)")
      // Under Magic, where a preview's colors come from its workspace's page in front.
      app.colorScheme = .magic
      try await ctx.waitUntil("re-reads: Magic's previews settled", timeout: 5) { row.swipe.view?.previewsSettledForTesting == true }
      try await self.windowAtRest(ctx, "re-reads: Magic's previews", in: w)
      let (beforeLoad, writesBefore) = ((WorkspaceColumnPreview.rebuildsForTesting, PreviewColors.appliesForTesting), PreviewColors.writesForTesting)
      let t0 = try page(t, 0)
      let blue = t0.liveState.themeColor
      @MainActor func told() -> String {
        "theme \(t0.liveState.themeColor?.hex ?? "-") top \(t0.liveState.pageTopColor?.hex ?? "-"); Third's preview works out accent "
          + (row.swipe.view?.debugPreviewAccent(of: third.id) ?? "none")
      }
      ctx.log("re-reads: before the load: \(told())")
      app.runtime.navigate(t0, to: try ctx.fixture("/theme/green.html"))
      let loaded = await ctx.poll(timeout: 10) { t0.title?.contains("green") == true }
      try ctx.require(loaded, "re-reads: Third's page loaded the green page", t0.title ?? "-")
      _ = await ctx.poll(timeout: 1) { WorkspaceColumnPreview.rebuildsForTesting > beforeLoad.0 || PreviewColors.appliesForTesting - beforeLoad.1 > 3 }
      ctx.log("re-reads: Third's page's theme color \(t0.liveState.themeColor == blue ? "kept" : "changed") as it loaded; after: \(told())")
      let loading = (WorkspaceColumnPreview.rebuildsForTesting - beforeLoad.0, PreviewColors.appliesForTesting - beforeLoad.1)
      let writes = PreviewColors.writesForTesting - writesBefore
      ctx.log("re-reads: a page loading in Third under Magic: \(loading.0) rebuilds, \(loading.1) colors worked out, \(writes) colors written")
      ctx.expect(loading.0 == 0, "re-reads: a page loading in Third builds no preview again", "\(loading)")
      // A page out of sight tells no colors of its own until it shows (theme and top color cleared as it loads): its
      // preview works its colors out again once, and they come out as they were.
      ctx.expect(loading.1 <= 3, "re-reads: a page loading in Third works its preview's colors out a few times at most", "\(loading)")

      // The bitmaps each preview's title and line keep, drawn ahead at idle in its light and dark: kept through a theme or
      // color change and a switch back to a look already drawn (none draws with a theme's or color's ink), drawn again
      // for a new name or a new accent.
      @MainActor func drawnAhead(_ step: String) async throws -> Int {
        try await ctx.waitUntil("drawings, \(step): the previews drawn ahead", timeout: 5) {
          row.swipe.view?.previewsWarmForTesting == true
        }
        _ = try await ctx.waitUntilSteady("drawings, \(step): no more drawn ahead", interval: 0.1) { WorkspaceColumnPreview.drawsForTesting }
        return WorkspaceColumnPreview.drawsForTesting
      }
      // On the Dark theme and back: each preview then keeps both looks, whichever its colors land in.
      _ = try await drawnAhead("on Magic")
      app.colorScheme = .dark
      var draws = try await drawnAhead("the Dark theme")
      app.colorScheme = .magic
      var now = try await drawnAhead("Magic again")
      ctx.expect(now == draws, "drawings: back on Magic, a look already drawn is drawn no more", "\(now - draws) drawn")
      let accent = row.swipe.view?.debugPreviewAccent(of: third.id)
      third.theme = CustomTheme.default.taking(CustomTheme.colorPresets[1])
      try await ctx.waitUntil("drawings: Third's preview took its own colors", timeout: 5) {
        row.swipe.view?.debugPreviewAccent(of: third.id).map { $0 != accent } == true
      }
      draws = now
      now = try await drawnAhead("Third's own colors")
      ctx.expect(now == draws, "drawings: Third's own colors draw no preview's title or line again", "\(now - draws) drawn")
      let title = third.title
      third.title = "Swipe Colors Third Renamed"
      draws = now
      now = try await drawnAhead("Third renamed")
      ctx.expect(now > draws, "drawings: Third's new name draws its preview's title again", "\(now - draws) drawn")
      NotificationCenter.default.post(name: NSColor.systemColorsDidChangeNotification, object: nil)
      draws = now
      now = try await drawnAhead("a new accent")
      ctx.expect(now > draws, "drawings: a new accent draws the previews again", "\(now - draws) drawn")
      third.title = title
      third.theme = nil

      // The blended background, on a light Mac under Magic: the frame goes from a dark page's workspace's colors to a
      // light one's with the swipe, the arriving preview takes its light or dark once past halfway, and the frame ends
      // on the palette's own colors as the list takes over.
      NSApp.appearance = NSAppearance(named: .aqua)
      try await ctx.waitUntil("blend: the palette has the Mac's appearance (light)", timeout: 3) { !app.palette.systemIsDark }
      let (blendDark, blendLight, blendThird) = (try ws(bd), try ws(bl), try ws(bt))
      let frame = try ctx.unwrap(FrameBackground.byWindow.object(forKey: w), "the window's frame")
      @MainActor func paletteHex() -> String { app.palette.background.rgba(for: w.effectiveAppearance).hex }
      @MainActor func blendReady(_ name: String, from: Workspace, next: Workspace) async throws {
        app.actions.goToWorkspace(from)
        let built = await ctx.poll(timeout: 5) {
          guard let view = row.swipe.view else { return false }
          return view.previewsSettledForTesting && view.debugPreviewID(at: 1) == next.id && !frame.isBlending
        }
        try ctx.require(built, "\(name): on \(from.title), \(next.title) next, the frame not blending")
        try await self.windowAtRest(ctx, "\(name): the frame not blending", in: w)
      }
      @MainActor func looks() -> Int { SwitchCost.stats["blend.appearance"]?.count ?? 0 }
      @MainActor func settled(_ name: String) async throws {
        try await ctx.waitUntil("\(name): the frame is the palette's again", timeout: 5) {
          !row.swipe.isActive && row.swipe.view?.isCovered != true && app.presentationHold == nil && !frame.isBlending
        }
        try await self.windowAtRest(ctx, "\(name): the frame settled", in: w)
        w.contentView?.layoutSubtreeIfNeeded()
        ctx.expect(frame.colorForTesting.hasSuffix(paletteHex()),
                   "\(name): the frame ends on the palette's color", "frame \(frame.colorForTesting), palette \(paletteHex())")
      }
      // A swipe from the dark one to the light one: one switch of the preview's light or dark, the frame moving on, and
      // past halfway the window's desktop picture, where it shows one, takes the light one's look with the frame's glass.
      try await blendReady("blend-cross", from: blendDark, next: blendLight)
      let darkFrame = frame.colorForTesting
      SwitchCost.reset()
      @MainActor func desktopPictures(in view: NSView?) -> Int {
        guard let view else { return 0 }
        return (view is MaxGlassWallpaperView ? 1 : 0) + view.subviews.reduce(0) { $0 + desktopPictures(in: $1) }
      }
      let pictures = desktopPictures(in: w.contentView?.superview ?? w.contentView)
      let cross = try ctx.unwrap(row.debugBeginSwipe(), "blend-cross: the swipe began")
      var crossing: [String] = []
      var picturePastHalfway: [String] = []
      for step in 1...12 {
        row.debugSwipe(cross, amount: -0.05 * CGFloat(step))
        await ctx.sleep(0.016)
        crossing.append(frame.colorForTesting)
        // The desktop picture's look ahead, as the frame reads it out ("…, picture light, …").
        if step >= 11 { picturePastHalfway.append(frame.drawnForTesting.components(separatedBy: "picture ").last?.components(separatedBy: ",").first ?? "-") }
      }
      ctx.log("blend-cross: \(pictures) desktop picture(s) in the window; their look past halfway: \(picturePastHalfway.joined(separator: " "))")
      if pictures > 0 {
        ctx.expect(picturePastHalfway.allSatisfy { $0 == "light" },
                   "blend-cross: past halfway the desktop picture takes the light one's look", picturePastHalfway.joined(separator: " "))
      }
      row.debugSwipe(cross, amount: -0.6, ended: true)
      await ctx.sleep(0.048)
      row.debugSwipe(cross, amount: -1, complete: true)
      try await settled("blend-cross")
      ctx.log("blend-cross: frame from \(darkFrame) through \(Set(crossing).count) colors to \(frame.colorForTesting); \(looks()) switch(es) of light or dark")
      ctx.expect(app.currentWorkspace === blendLight && looks() == 1, "blend-cross: the arriving preview switched its light or dark once",
                 "\(looks())")
      ctx.expect(Set(crossing).count >= 4, "blend-cross: the frame moved with the swipe", crossing.joined(separator: " "))
      // A swipe held around halfway and taken back: the preview's light or dark switches once, not each time it crosses.
      try await blendReady("blend-cancel", from: blendDark, next: blendLight)
      SwitchCost.reset()
      let cancel = try ctx.unwrap(row.debugBeginSwipe(), "blend-cancel: the swipe began")
      for step in 1...14 {
        row.debugSwipe(cancel, amount: -0.05 * CGFloat(step))
        await ctx.sleep(0.016)
      }
      for k in 0..<12 {
        row.debugSwipe(cancel, amount: k % 2 == 0 ? -0.45 : -0.55)
        await ctx.sleep(0.016)
      }
      for step in (0...10).reversed() {
        row.debugSwipe(cancel, amount: -0.05 * CGFloat(step))
        await ctx.sleep(0.016)
      }
      // Held still back where it began, then let go: no fling either way.
      for _ in 0..<8 {
        row.debugSwipe(cancel, amount: 0)
        await ctx.sleep(0.016)
      }
      row.debugSwipe(cancel, amount: 0, ended: true)
      try await settled("blend-cancel")
      ctx.log("blend-cancel: on \(app.currentWorkspace?.title ?? "-"), \(looks()) switch(es) of light or dark; frame \(frame.colorForTesting)")
      ctx.expect(app.currentWorkspace === blendDark && looks() <= 1, "blend-cancel: held around halfway, the light or dark switched once at most",
                 "\(looks())")
      ctx.expect(frame.colorForTesting == darkFrame, "blend-cancel: taken back, the frame is the dark one's again",
                 "before \(darkFrame), after \(frame.colorForTesting)")
      // A quick chain from the dark one through the light one to the green one's: once it has left the dark one, the
      // frame never goes back to its color, through the chain's hold.
      try await blendReady("blend-chain", from: blendDark, next: blendLight)
      let blendFirst = try ctx.unwrap(row.debugBeginSwipe(), "blend-chain: the first swipe began")
      for step in 1...12 {
        row.debugSwipe(blendFirst, amount: -0.05 * CGFloat(step))
        await ctx.sleep(0.016)
      }
      row.debugSwipe(blendFirst, amount: -0.6, ended: true)
      await ctx.sleep(0.016)
      row.debugSwipe(blendFirst, amount: -0.75)
      let blendSecond = try ctx.unwrap(row.debugBeginSwipe(), "blend-chain: the second swipe began")
      try ctx.require(app.currentWorkspace === blendLight && app.presentationHold != nil, "blend-chain: the light one landed mid-chain, held")
      var chain: [String] = []
      for step in 1...12 {
        row.debugSwipe(blendSecond, amount: -0.05 * CGFloat(step))
        await ctx.sleep(0.016)
        chain.append(frame.colorForTesting)
      }
      row.debugSwipe(blendSecond, amount: -0.6, ended: true)
      await ctx.sleep(0.048)
      row.debugSwipe(blendSecond, amount: -1, complete: true)
      let chainStarted = ProcessInfo.processInfo.systemUptime
      while (app.presentationHold != nil || frame.isBlending) && ProcessInfo.processInfo.systemUptime - chainStarted < 5 {
        chain.append(frame.colorForTesting)
        await ctx.sleep(0.008)
      }
      try ctx.require(app.currentWorkspace === blendThird, "blend-chain: landed on the green one's")
      try await settled("blend-chain")
      let back = chain.filter { $0 == darkFrame }.count
      ctx.log("blend-chain: \(chain.count) frames read, \(back) with the dark one's color; ended \(frame.colorForTesting)")
      ctx.expect(back == 0, "blend-chain: the frame never went back to the first workspace's color", "\(back) of \(chain.count)")
      // A quick chain from a workspace with colors of its own (the dark one, given Personal colors) into the light one
      // under Magic, ending there: at its landing the window's palette turns Magic from the held pages, the dark one's,
      // and its layout must leave the held frame alone. Every frame from the landing until the hold lets go is the one
      // the frame settles on.
      blendDark.theme = CustomTheme.default.taking(CustomTheme.colorPresets[3])
      try await blendReady("blend-own", from: blendDark, next: blendLight)
      let ownFirst = try ctx.unwrap(row.debugBeginSwipe(), "blend-own: the first swipe began")
      for step in 1...12 {
        row.debugSwipe(ownFirst, amount: -0.05 * CGFloat(step))
        await ctx.sleep(0.016)
      }
      row.debugSwipe(ownFirst, amount: -0.6, ended: true)
      await ctx.sleep(0.016)
      row.debugSwipe(ownFirst, amount: -0.75)
      let ownSecond = try ctx.unwrap(row.debugBeginSwipe(), "blend-own: the second swipe began")
      try ctx.require(app.currentWorkspace === blendLight && app.presentationHold != nil, "blend-own: the light one landed mid-chain, held")
      // Taken back at once: the chain ends on the light one, held until it settles.
      row.debugSwipe(ownSecond, amount: -0.02)
      await ctx.sleep(0.016)
      row.debugSwipe(ownSecond, amount: 0, ended: true)
      var held: [String] = []
      let ownStarted = ProcessInfo.processInfo.systemUptime
      while (row.swipe.isActive || app.presentationHold != nil || frame.isBlending) && ProcessInfo.processInfo.systemUptime - ownStarted < 5 {
        w.contentView?.layoutSubtreeIfNeeded()
        held.append(frame.colorForTesting)
        await ctx.sleep(0.008)
      }
      try ctx.require(app.currentWorkspace === blendLight, "blend-own: the chain ended on the light one")
      try await settled("blend-own")
      let landedOwn = frame.colorForTesting
      let off = held.filter { $0 != landedOwn }
      ctx.log("blend-own: \(held.count) frames read through the hold, \(off.count) off the landed frame \(landedOwn): \(Set(off).sorted().joined(separator: " "))")
      ctx.expect(held.count >= 5 && off.isEmpty, "blend-own: through the hold, the frame is the light one's, never the palette's from the held pages",
                 "\(off.count) of \(held.count) frames off \(landedOwn): \(Set(off).sorted().joined(separator: " "))")
      blendDark.theme = nil
      // A quick chain from the light one back to the dark one and on to the light one again: the dark one lands held,
      // the window still light from before the chain, and past halfway the frame's glass takes the light one's look,
      // the window's own, rather than keeping the dark one's until the chain settles.
      try await blendReady("blend-back", from: blendLight, next: blendThird)
      try ctx.require(row.swipe.view?.debugPreviewID(at: -1) == blendDark.id, "blend-back: the dark one before the light one")
      let backFirst = try ctx.unwrap(row.debugBeginSwipe(), "blend-back: the first swipe began")
      for step in 1...12 {
        row.debugSwipe(backFirst, amount: 0.05 * CGFloat(step))
        await ctx.sleep(0.016)
      }
      row.debugSwipe(backFirst, amount: 0.6, ended: true)
      await ctx.sleep(0.016)
      row.debugSwipe(backFirst, amount: 0.75)
      let backSecond = try ctx.unwrap(row.debugBeginSwipe(), "blend-back: the second swipe began")
      try ctx.require(app.currentWorkspace === blendDark && app.presentationHold != nil, "blend-back: the dark one landed mid-chain, held")
      let heldWindowDark = ColorMath.isDark(w.effectiveAppearance)
      var pastHalfway: [String] = []
      for step in 1...16 {
        row.debugSwipe(backSecond, amount: -0.05 * CGFloat(step))
        await ctx.sleep(0.016)
        if step >= 12 { pastHalfway.append(frame.glassLookForTesting) }
      }
      ctx.log("blend-back: window \(heldWindowDark ? "dark" : "light") under the hold; glass past halfway: \(pastHalfway.joined(separator: " "))")
      ctx.expect(!heldWindowDark && pastHalfway.allSatisfy { $0 == "window" },
                 "blend-back: past halfway back to the light one, the frame's glass is the window's light",
                 "window \(heldWindowDark ? "dark" : "light"), glass \(pastHalfway.joined(separator: " "))")
      row.debugSwipe(backSecond, amount: -0.85, ended: true)
      await ctx.sleep(0.048)
      row.debugSwipe(backSecond, amount: -1, complete: true)
      try ctx.require(app.currentWorkspace === blendLight, "blend-back: landed on the light one")
      try await settled("blend-back")
      // A quick chain from the green one back through the light one to the dark one: as it lands on the dark one and
      // once the hold lets go, the sidebar stays on the dark one's colors, never the light one's, which the window's
      // own colors are for a moment after the held pages go. Read as the window server shows it.
      app.actions.goToWorkspace(blendThird)
      let flashReady = await ctx.poll(timeout: 5) {
        guard let view = row.swipe.view else { return false }
        return view.previewsSettledForTesting && view.debugPreviewID(at: -1) == blendLight.id && !frame.isBlending
      }
      try ctx.require(flashReady, "blend-flash: on the green one, the light one before it, the frame not blending")
      await ctx.sleep(0.4)  // settled before the stream starts
      let flashStream = E2EWindowStream.isAvailable ? try await E2EWindowStream.start(w, maxFrames: 600) : nil
      if let flashStream {
        ctx.onCleanup { _ = await flashStream.stop() }
        try await ctx.waitUntil("blend-flash: the stream's first frame", timeout: 3) { flashStream.frameCount > 0 }
      }
      let flashFirst = try ctx.unwrap(row.debugBeginSwipe(), "blend-flash: the first swipe began")
      for step in 1...12 {
        row.debugSwipe(flashFirst, amount: 0.05 * CGFloat(step))
        await ctx.sleep(0.016)
      }
      row.debugSwipe(flashFirst, amount: 0.6, ended: true)
      await ctx.sleep(0.016)
      row.debugSwipe(flashFirst, amount: 0.75)
      let flashSecond = try ctx.unwrap(row.debugBeginSwipe(), "blend-flash: the second swipe began")
      try ctx.require(app.currentWorkspace === blendLight && app.presentationHold != nil, "blend-flash: the light one landed mid-chain, held")
      for step in 1...12 {
        row.debugSwipe(flashSecond, amount: 0.05 * CGFloat(step))
        await ctx.sleep(0.016)
      }
      row.debugSwipe(flashSecond, amount: 0.6, ended: true)
      await ctx.sleep(0.048)
      row.debugSwipe(flashSecond, amount: 1, complete: true)
      try ctx.require(app.currentWorkspace === blendDark, "blend-flash: landed on the dark one")
      var released: TimeInterval?
      let flashLanded = ProcessInfo.processInfo.systemUptime
      // What draws the sidebar, each time it changes, to name what a lighter frame comes from.
      var drawn: [String] = []
      while ProcessInfo.processInfo.systemUptime - flashLanded < 3 {
        let state = "window \(ColorMath.isDark(w.effectiveAppearance) ? "dark" : "light"), palette " +
          "\(app.palette.resolvedColorScheme == .dark ? "dark" : "light") \(paletteHex()), " +
          "\(app.presentationHold != nil ? "held, " : "")frame \(frame.drawnForTesting)"
        if drawn.last.map({ !$0.hasSuffix(state) }) ?? true {
          drawn.append(String(format: "%+.0f ms ", (ProcessInfo.processInfo.systemUptime - flashLanded) * 1000) + state)
        }
        if released == nil, app.presentationHold == nil { released = ProcessInfo.processInfo.systemUptime }
        if let released, ProcessInfo.processInfo.systemUptime - released > 0.3 { break }
        await ctx.sleep(0.008)
      }
      ctx.log("blend-flash: from the landing: \(drawn.joined(separator: "; "))")
      try await settled("blend-flash")
      if let flashStream {
        // The sidebar's background, under its rows (from a third to three fifths of the way down): how light it is, 0 to 1.
        func sidebarLightness(_ image: CGImage) -> Double {
          let (iw, ih) = (Double(image.width), Double(image.height))
          guard let patch = image.cropping(to: CGRect(x: iw * 0.012, y: ih * 0.32, width: iw * 0.16, height: ih * 0.28).integral),
                let context = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 32,
                                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return 0 }
          context.interpolationQuality = .medium
          context.draw(patch, in: CGRect(x: 0, y: 0, width: 8, height: 8))
          guard let data = context.data?.assumingMemoryBound(to: UInt8.self) else { return 0 }
          var sum = 0.0
          for i in 0..<64 { sum += 0.2126 * Double(data[i * 4]) + 0.7152 * Double(data[i * 4 + 1]) + 0.0722 * Double(data[i * 4 + 2]) }
          return sum / 64 / 255
        }
        let frames = await flashStream.stop().filter { $0.contentScale == 1 }
        let settledLightness = frames.last.map { sidebarLightness($0.image) } ?? 0
        let after = frames.filter { $0.time >= flashLanded }
        let flashes = after.filter { sidebarLightness($0.image) > settledLightness + 0.25 }
        ctx.log("blend-flash: \(after.count) frames filmed from the landing, the hold let go after " +
                "\(released.map { String(format: "%.0f ms", ($0 - flashLanded) * 1000) } ?? "never"); the sidebar settled at " +
                String(format: "%.2f", settledLightness) + "; \(flashes.count) much lighter, " +
                flashes.map { String(format: "%+.0f ms %.2f", ($0.time - flashLanded) * 1000, sidebarLightness($0.image)) }.joined(separator: ", "))
        ctx.expect(after.count >= 10 && flashes.isEmpty, "blend-flash: landed on the dark one, the sidebar never shows the light one's colors",
                   "\(flashes.count) of \(after.count) frames much lighter than it settles")
      }

      // Recycle pool: a preview parked when its workspace leaves [-2…2] resumes without tracking areas when unchanged,
      // and refreshes rows, colors and text scale when mutated while parked.
      let homePage = try page(h, 0)
      let wasPinned = homePage.pinned
      let savedTextSize = app.textSize
      ctx.onCleanup {
        if homePage.pinned != wasPinned { app.actions.togglePin(homePage, notify: false) }
        app.textSize = savedTextSize
        home.theme = nil
      }
      let swipeView = try ctx.unwrap(row.swipe.view, "recycle: swipe view")
      app.actions.goToWorkspace(projects)
      try await ctx.waitUntil("recycle: on Projects with Home at -1", timeout: 5) {
        swipeView.previewsSettledForTesting && swipeView.debugPreviewID(at: -1) == home.id
      }
      app.actions.goToWorkspace(blendLight)
      try await ctx.waitUntil("recycle: on Blend Light with Home parked", timeout: 5) {
        swipeView.previewsSettledForTesting && swipeView.debugIsRecycledForTesting(home.id)
      }
      // Unchanged resume: re-enters window at -2 with no tracking areas left on CreatePageRow or other subviews.
      app.actions.goToWorkspace(third)
      try await ctx.waitUntil("recycle: Home resumed unchanged at -2", timeout: 5) {
        swipeView.previewsSettledForTesting && swipeView.debugPreviewID(at: -2) == home.id && !swipeView.debugIsRecycledForTesting(home.id)
      }
      w.displayIfNeeded()
      _ = await ctx.poll(timeout: 0.1) { swipeView.debugPreviewHasTrackingAreasForTesting(at: -2) != false }
      ctx.expect(swipeView.debugPreviewHasTrackingAreasForTesting(at: -2) == false,
                 "recycle: unchanged resumed preview owns no tracking areas")
      let homeAccentBefore = swipeView.debugPreviewAccent(of: home.id)
      let homeRowsBefore = swipeView.debugPreviewRows(at: -2) ?? []
      // Park again, mutate pages (pin h0) and theme while parked, then resume.
      app.actions.goToWorkspace(blendLight)
      try await ctx.waitUntil("recycle: Home parked before mutations", timeout: 5) {
        swipeView.previewsSettledForTesting && swipeView.debugIsRecycledForTesting(home.id)
      }
      app.actions.togglePin(homePage, notify: false)
      home.theme = CustomTheme.default.taking(CustomTheme.colorPresets[2])
      app.actions.goToWorkspace(third)
      try await ctx.waitUntil("recycle: Home resumed after mutations at -2", timeout: 5) {
        swipeView.previewsSettledForTesting && swipeView.debugPreviewID(at: -2) == home.id && !swipeView.debugIsRecycledForTesting(home.id)
      }
      w.displayIfNeeded()
      try await self.windowAtRest(ctx, "recycle: drawn", in: w)
      let homeRowsAfter = swipeView.debugPreviewRows(at: -2) ?? []
      let homeAccentAfter = swipeView.debugPreviewAccent(of: home.id)
      ctx.expect(homeRowsAfter != homeRowsBefore && swipeView.debugPreviewLineHasPin(at: -2) == true,
                 "recycle: resumed preview shows page pinned while parked", "before=\(homeRowsBefore) after=\(homeRowsAfter)")
      ctx.expect(homeAccentAfter != homeAccentBefore,
                 "recycle: resumed preview shows theme changed while parked", "before=\(homeAccentBefore ?? "-") after=\(homeAccentAfter ?? "-")")
      ctx.expect(swipeView.debugPreviewHasTrackingAreasForTesting(at: -2) == false,
                 "recycle: mutated resumed preview owns no tracking areas")
      app.actions.togglePin(homePage, notify: false)
      home.theme = nil
      try await ctx.waitUntil("recycle: Home settled after restoring pin and theme", timeout: 5) {
        swipeView.previewsSettledForTesting && swipeView.debugPreviewLineHasPin(at: -2) == false
      }
      // Park again, change only text size while parked, then resume and check row height updated.
      let rowHeightBefore = try ctx.unwrap(swipeView.debugPreviewPageRowHeightForTesting(at: -2), "recycle: page row height before text size")
      app.actions.goToWorkspace(blendLight)
      try await ctx.waitUntil("recycle: Home parked before text size change", timeout: 5) {
        swipeView.previewsSettledForTesting && swipeView.debugIsRecycledForTesting(home.id)
      }
      app.textSize = savedTextSize == .larger ? .default : .larger
      app.actions.goToWorkspace(third)
      try await ctx.waitUntil("recycle: Home resumed after text size change at -2", timeout: 5) {
        swipeView.previewsSettledForTesting && swipeView.debugPreviewID(at: -2) == home.id && !swipeView.debugIsRecycledForTesting(home.id)
      }
      w.displayIfNeeded()
      try await self.windowAtRest(ctx, "recycle: drawn", in: w)
      let rowHeightAfter = try ctx.unwrap(swipeView.debugPreviewPageRowHeightForTesting(at: -2), "recycle: page row height after text size")
      ctx.expect(abs(rowHeightAfter - rowHeightBefore) >= 1 && abs(rowHeightAfter - RowSize.pitch) < 1,
                 "recycle: resumed preview updates row height after text size change while parked",
                 "before=\(rowHeightBefore) after=\(rowHeightAfter) pitch=\(RowSize.pitch)")
      ctx.expect(swipeView.debugPreviewHasTrackingAreasForTesting(at: -2) == false,
                 "recycle: text-size resumed preview owns no tracking areas")
      app.textSize = savedTextSize

      // Scheme change while parked: Home built under Dark, parked, color scheme switches to Light, then Home resumes
      // and becomes current; its resumed preview must match the real column pixel-for-pixel.
      let savedScheme = app.colorScheme
      ctx.onCleanup { app.colorScheme = savedScheme }
      app.colorScheme = .dark
      app.actions.goToWorkspace(projects)
      try await ctx.waitUntil("recycle: Home waiting at -1 under dark", timeout: 5) {
        swipeView.previewsSettledForTesting && swipeView.debugPreviewID(at: -1) == home.id && app.palette.resolvedColorScheme == .dark
      }
      app.actions.goToWorkspace(blendLight)
      try await ctx.waitUntil("recycle: Home parked under dark", timeout: 5) {
        swipeView.previewsSettledForTesting && swipeView.debugIsRecycledForTesting(home.id)
      }
      app.colorScheme = .light
      try await ctx.waitUntil("recycle: window switched to light while Home parked", timeout: 5) {
        app.palette.resolvedColorScheme == .light
      }
      app.actions.goToWorkspace(third)
      try await ctx.waitUntil("recycle: Home resumed under light at -2", timeout: 5) {
        swipeView.previewsSettledForTesting && swipeView.debugPreviewID(at: -2) == home.id && !swipeView.debugIsRecycledForTesting(home.id)
      }
      app.actions.goToWorkspace(home)
      try await ctx.waitUntil("recycle: Home current with resumed preview at 0", timeout: 5) {
        app.currentWorkspace === home && swipeView.previewsSettledForTesting && swipeView.debugPreviewMismatch(height: 1) != nil
      }
      w.displayIfNeeded()
      try await self.windowAtRest(ctx, "recycle: drawn", in: w)
      let schemeMismatch = try ctx.unwrap(swipeView.debugPreviewMismatch(height: 260), "recycle: scheme-change preview mismatch")
      ctx.log("recycle scheme change (dark->light): preview vs real column \(String(format: "%.2f", schemeMismatch * 100)) % differ")
      ctx.expect(schemeMismatch < 0.02, "recycle: preview resumed after scheme change matches the real column (\(String(format: "%.2f", schemeMismatch * 100)) % differ)")
      app.colorScheme = savedScheme

      // Memory-pressure purge: `.budget` leaves the swipe caches intact; `.warning` and `.critical` empty parked
      // previews, workspace icon glyphs, emboss light masks, tinted light slices and whole light pictures, and a later
      // switch rebuilds cleanly.
      let savedAutoRelief = app.runtime.automaticPressureRelief
      app.runtime.automaticPressureRelief = false
      ctx.onCleanup { app.runtime.automaticPressureRelief = savedAutoRelief }
      app.actions.goToWorkspace(blendLight)
      try await ctx.waitUntil("purge: Home parked", timeout: 5) {
        swipeView.previewsSettledForTesting && swipeView.recycledPreviewCountForTesting > 0
      }
      // A whole light picture, as a hint card or popover draws one (the sidebar draws only slices).
      _ = Emboss.lightImage(size: CGSize(width: 120, height: 48), cornerRadius: 10, dark: false, scale: 2, rim: nil)
      ctx.expect(WorkspaceIconImage.cacheCountForTesting > 0 && Emboss.lightMasksCountForTesting > 0 && Emboss.lightImagesCountForTesting > 0 &&
                 Emboss.wholeLightImagesCountForTesting > 0,
                 "purge: caches populated before warning",
                 "icons=\(WorkspaceIconImage.cacheCountForTesting) masks=\(Emboss.lightMasksCountForTesting) lights=\(Emboss.lightImagesCountForTesting) whole=\(Emboss.wholeLightImagesCountForTesting)")
      await app.services.relieveMemoryPressure(.budget)
      ctx.expect(swipeView.recycledPreviewCountForTesting > 0 && WorkspaceIconImage.cacheCountForTesting > 0 &&
                 Emboss.lightMasksCountForTesting > 0 && Emboss.lightImagesCountForTesting > 0 &&
                 Emboss.wholeLightImagesCountForTesting > 0,
                 "purge: budget pressure leaves swipe caches intact")
      await app.services.relieveMemoryPressure(.warning)
      ctx.expect(swipeView.recycledPreviewCountForTesting == 0 && WorkspaceIconImage.cacheCountForTesting == 0 &&
                 Emboss.lightMasksCountForTesting == 0 && Emboss.lightImagesCountForTesting == 0 &&
                 Emboss.wholeLightImagesCountForTesting == 0,
                 "purge: warning empties all five swipe caches",
                 "recycled=\(swipeView.recycledPreviewCountForTesting) icons=\(WorkspaceIconImage.cacheCountForTesting) masks=\(Emboss.lightMasksCountForTesting) lights=\(Emboss.lightImagesCountForTesting) whole=\(Emboss.wholeLightImagesCountForTesting)")
      // Switching back after a purge rebuilds the preview as on first use.
      app.actions.goToWorkspace(third)
      try await ctx.waitUntil("purge: Home rebuilt after warning", timeout: 5) {
        swipeView.previewsSettledForTesting && swipeView.debugPreviewID(at: -2) == home.id
      }
      ctx.expect(swipeView.debugPreviewHasTrackingAreasForTesting(at: -2) == false,
                 "purge: rebuilt preview owns no tracking areas")
      app.actions.goToWorkspace(blendLight)
      try await ctx.waitUntil("purge: Home parked before critical", timeout: 5) {
        swipeView.previewsSettledForTesting && swipeView.recycledPreviewCountForTesting > 0
      }
      _ = Emboss.lightImage(size: CGSize(width: 120, height: 48), cornerRadius: 10, dark: false, scale: 2, rim: nil)
      await app.services.relieveMemoryPressure(.critical)
      ctx.expect(swipeView.recycledPreviewCountForTesting == 0 && WorkspaceIconImage.cacheCountForTesting == 0 &&
                 Emboss.lightMasksCountForTesting == 0 && Emboss.lightImagesCountForTesting == 0 &&
                 Emboss.wholeLightImagesCountForTesting == 0,
                 "purge: critical empties all five swipe caches")
    }

    // A swipe between workspaces filmed as the window server shows it (the whole window: the frame around the card is
    // the sidebar's background), to see the background blend from one workspace's colors to the next's. Each
    // frame is kept with its time (`film-<case>/frames.ffconcat` for ffmpeg), and three stills: mid-swipe, the last
    // frame before the hand-off and the first after it. Checks nothing.
    s.test("sidebar: film of a swipe from one workspace's colors to another's: the top bar changes with the page, the sidebar's controls at halfway",
           timeout: 300, requires: [.shellDriver, .fixtures, .foreground]) { ctx in
      guard E2EWindowStream.isAvailable else { try ctx.skip("no Screen Recording: the swipe can't be filmed") }
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try workspaceRowOn(ctx, app)
      let row: WorkspaceRowController = app.workspaceRow
      let (scheme, appearance) = (app.colorScheme, NSApp.appearance)
      ctx.onCleanup {
        NSApp.appearance = appearance
        app.colorScheme = scheme
      }
      // Shared favorites, in both workspaces: their tiles are the preview's until the hand-off, then the list's.
      let favoritesBefore = Set(app.library.allFavorites.map(\.id))
      ctx.onCleanup { UISuites.removeFavorites(app, except: favoritesBefore) }
      for path in ["/theme/green.html", "/theme/blue.html"] where app.actions.favoritePlacesLeft >= 1 {
        _ = app.actions.addFavorite(url: try ctx.fixture(path), open: false)
      }
      // Home: a green page and a night one. Projects (the next one): a red page and a cream one.
      let h = try await ctx.workspace(d, "Film Home", tree: [("h0", []), ("h1", [])],
                                      urls: [try ctx.fixture("/theme/green.html"), try ctx.fixture("/theme/night.html")])
      let p = try await ctx.workspace(d, "Film Projects", tree: [("p0", []), ("p1", [])],
                                      urls: [try ctx.fixture("/theme/red.html"), try ctx.fixture("/theme/cream.html")])
      @MainActor func ws(_ t: E2ETree) throws -> Workspace { try ctx.unwrap(app.library.workspace(withID: UUID(uuidString: t.ws)!), "workspace") }
      @MainActor func page(_ t: E2ETree, _ i: Int) throws -> BrowserTab { try ctx.unwrap(UUID(uuidString: t.order[i]).flatMap(app.findTab), "page \(i)") }
      let (home, projects) = (try ws(h), try ws(p))
      for t in [p, h] {
        await d.e2eSelectWorkspace(id: t.ws)
        for i in [1, 0] {
          let shown = try page(t, i)
          app.actions.goToTab(shown)
          try await ctx.waitUntil("\(shown.title ?? "page") told its colors", timeout: 10) {
            shown.liveState.themeColor != nil && shown.liveState.pageTopColor != nil
          }
        }
      }

      // Where the film is read: the middle of the main page, a stretch of its band clear of its buttons and title, and
      // Ask Dew's raised key on the sidebar (window points).
      @MainActor func view(_ id: String, where keep: (NSRect) -> Bool = { _ in true }) -> NSRect? {
        var stack: [NSView] = w.contentView.map { [$0] } ?? []
        while let next = stack.popLast() {
          let rect = next.convert(next.bounds, to: nil)
          if next.accessibilityIdentifier() == id, !next.isHiddenOrHasHiddenAncestor, keep(rect) { return rect }
          stack.append(contentsOf: next.subviews)
        }
        return nil
      }
      let pane = try ctx.unwrap(app.mainBrowserContainer.map { $0.convert($0.bounds, to: nil) }, "the main pane")
      let strip = try ctx.unwrap(view("topbar.dragStrip"), "the page's band")
      let key = try ctx.unwrap(view("topbar.dewAgent") { $0.maxX <= pane.minX }, "Ask Dew's key on the sidebar")
      // The top bar, whose left segment holds the controls over the sidebar.
      let bar = try ctx.unwrap((FrameBackground.byWindow.object(forKey: w)?.superview?.subviews ?? []).lazy.compactMap { $0 as? TopBar }.first,
                               "the top bar")
      let parts = [("page", NSRect(x: pane.midX - 20, y: pane.midY - 20, width: 40, height: 40)),
                   ("band", NSRect(x: strip.minX + 100, y: strip.midY - 4, width: 40, height: 8)),
                   ("key", key.insetBy(dx: 3, dy: 3))]

      /// Whether the stream stopped delivering frames while the window changed: a host's ScreenCaptureKit stream can stall
      /// for most of a second while the window server shows every change (its own reads of the page and of Ask Dew's key,
      /// `E2EScreenSampler`: a swipe taken back changes only the key).
      /// A film with such a gap shows nothing of the swipe there, so it's left unchecked (true).
      @MainActor func film(_ name: String, _ kind: FilmSwipe = .plain, checked: Bool = false) async throws -> Bool {
        app.actions.goToWorkspace(home)
        let built = await ctx.poll(timeout: 5) {
          guard let view = row.swipe.view else { return false }
          return view.previewsSettledForTesting && view.debugPreviewID(at: 1) == projects.id
        }
        try ctx.require(built, "\(name): back on Home, Projects' preview waiting")
        let view = try ctx.unwrap(row.swipe.view, "the swipe view")
        let content = try ctx.unwrap(w.contentView, "content view").bounds
        await E2EInput.hover(to: NSPoint(x: content.maxX - 60, y: content.midY), in: w)
        await ctx.sleep(0.6)  // the pointer's hover-out settles before the stream starts
        let leftDark = ColorMath.isDark(w.effectiveAppearance)
        let stream = try await E2EWindowStream.start(w, maxFrames: 600)
        ctx.onCleanup { _ = await stream.stop() }
        try await ctx.waitUntil("\(name): the stream's first frame", timeout: 3) { stream.frameCount > 0 }
        await ctx.sleep(0.25)  // the stream's pre-roll
        let servers = [parts[0].1, parts[2].1].compactMap { E2EScreenSampler(window: w, rect: $0) }
        SwitchCost.reset()
        let holds = app.presentationHolds
        let t0 = ProcessInfo.processInfo.systemUptime
        // The look the top bar's left segment gives the controls over the sidebar: light or dark at each change, read
        // every 4 ms from the swipe's start, in the app.
        ctx.log("\(name): the left segment's controls' own looks: \(bar.leftLookForTesting.own)")
        let looks = ControlLooks()
        let sampling = Task { @MainActor in
          while !Task.isCancelled {
            looks.read(dark: bar.leftLookForTesting.dark, at: ProcessInfo.processInfo.systemUptime)
            try? await Task.sleep(for: .milliseconds(4))
          }
        }
        ctx.onCleanup { sampling.cancel() }
        let token = try ctx.unwrap(row.debugBeginSwipe(), "\(name): the swipe began")
        var mid: TimeInterval = t0
        // The fingers a little over halfway in a quarter of a second, then let go: the spring takes it the rest of the way.
        // A swipe taken back comes back from there to a fifth of the way and lets go.
        var path: [CGFloat] = []
        for step in 1...(kind == .back ? 14 : 16) { path.append(-0.04 * CGFloat(step)) }
        if kind == .back { for step in 1...9 { path.append(-0.56 + 0.04 * CGFloat(step)) } }
        for (step, amount) in path.enumerated() {
          row.debugSwipe(token, amount: amount)
          await ctx.sleep(0.016)
          if step == 9 { mid = ProcessInfo.processInfo.systemUptime }
        }
        row.debugSwipe(token, amount: kind == .back ? -0.18 : -0.66, ended: true)
        if kind == .chain || kind == .heldChain {
          // The fingers go back the other way: the moment the swipe lands on Projects, or while it's still on its way
          // there (it lands at once, and the chain holds the panes). Home again.
          if kind == .chain {
            try await ctx.waitUntil("\(name): landed on Projects", timeout: 3) { app.currentWorkspace === projects }
          } else {
            await ctx.sleep(0.03)  // mid-swipe, still on its way
            try ctx.require(app.currentWorkspace === home, "\(name): the swipe still on its way to Projects")
          }
          let back = try ctx.unwrap(row.debugBeginSwipe(), "\(name): the second swipe began")
          for step in 1...16 {
            row.debugSwipe(back, amount: 0.04 * CGFloat(step))
            await ctx.sleep(0.016)
          }
          row.debugSwipe(back, amount: 0.66, ended: true)
        }
        var handoff = ProcessInfo.processInfo.systemUptime
        let started = handoff
        while row.swipe.isActive || view.isCovered || app.presentationHold != nil, ProcessInfo.processInfo.systemUptime - started < 5 {
          await ctx.sleep(0.004)
          handoff = ProcessInfo.processInfo.systemUptime
        }
        let lands = [.plain, .failed, .slow].contains(kind) ? projects : home
        try ctx.require(app.currentWorkspace === lands, "\(name): landed on \(lands.title ?? "-")")
        if kind == .heldChain { ctx.expect(app.presentationHolds > holds, "\(name): the chain held the panes") }
        await ctx.sleep(0.8)  // the stream's post-roll
        sampling.cancel()
        ctx.log("\(name): the left segment's look " + looks.changes.map { String(format: "%@ at %+.0f ms", $0.dark ? "dark" : "light", ($0.time - t0) * 1000) }
          .joined(separator: ", "))
        let costs = ["blend.frame", "blend.appearance", "blend.underlay", "preview.colors", "switch.goTo"].compactMap { part in
          SwitchCost.stats[part].map { String(format: "%@ %d × %.3f ms avg, worst %.3f", part, $0.count, $0.count > 0 ? $0.ms / Double($0.count) : 0, $0.max) }
        }
        ctx.log("\(name): cost \(costs.isEmpty ? "none timed" : costs.joined(separator: "; "))")
        let raw = await stream.stop()
        let stopped = ProcessInfo.processInfo.systemUptime
        let serverReads = servers.map { $0.stop() }
        let frameTimes = raw.map(\.time).filter { $0 >= t0 } + [stopped]
        let stall = zip([t0] + frameTimes, frameTimes).first { gap in
          gap.1 - gap.0 > 0.1 && serverReads.contains { reads in
            guard let before = reads.last(where: { $0.time <= gap.0 }) else { return false }
            return reads.contains { $0.time > gap.0 && $0.time < gap.1 && $0.distance(to: before) > 40 }
          }
        }
        if let stall {
          ctx.log(String(format: "%@: the stream gave no frame from %+.0f to %+.0f ms while the window server showed a change: not checked",
                         name, (stall.0 - t0) * 1000, (stall.1 - t0) * 1000))
          return true
        }
        let frames = raw.filter { $0.contentScale == 1 }
        let landedDark = ColorMath.isDark(w.effectiveAppearance)
        let dir = ctx.artifactDirectory.appendingPathComponent("film-\(name)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var concat = "ffconcat version 1.0\n"
        var times = ""
        for (i, f) in frames.enumerated() {
          guard let jpeg = NSBitmapImageRep(cgImage: f.image).representation(using: .jpeg, properties: [.compressionFactor: 0.92]) else { continue }
          let file = String(format: "frame-%04d.jpg", i)
          try jpeg.write(to: dir.appendingPathComponent(file))
          let next = i + 1 < frames.count ? frames[i + 1].time : f.time + 0.1
          concat += "file '\(file)'\nduration \(String(format: "%.5f", max(0.001, next - f.time)))\n"
          times += String(format: "%@ %+.1f ms from the swipe, %+.1f from the hand-off\n", file, (f.time - t0) * 1000, (f.time - handoff) * 1000)
        }
        if let lastIndex = frames.indices.last { concat += String(format: "file 'frame-%04d.jpg'\n", lastIndex) }
        try concat.write(to: dir.appendingPathComponent("frames.ffconcat"), atomically: true, encoding: .utf8)
        try times.write(to: dir.appendingPathComponent("times.txt"), atomically: true, encoding: .utf8)
        let stills: [(String, E2EWindowStream.Frame?)] = [
          ("1-mid-swipe", frames.first { $0.time >= mid }),
          ("2-last-preview", frames.last { $0.time < handoff }),
          ("3-first-real", frames.first { $0.time >= handoff } ?? frames.last { $0.time < handoff }),
        ]
        for (label, f) in stills {
          guard let f, let png = NSBitmapImageRep(cgImage: f.image).representation(using: .png, properties: [:]) else { continue }
          ctx.attach(png, name: String(format: "film-%@-%@-%+05.0fms.png", name, label, (f.time - handoff) * 1000), allowedWhenPrivate: true)
        }
        ctx.log("\(name): \(frames.count) frames, swipe to hand-off \(String(format: "%.0f", (handoff - t0) * 1000)) ms; " +
                "left \(leftDark ? "dark" : "light"), landed \(landedDark ? "dark" : "light")")
        guard checked else { return false }

        // The film read: light or dark in each frame, for the page, its band and Ask Dew's key.
        @MainActor func check(_ ok: Bool, _ what: String, _ detail: String = "") { ctx.expect(ok, "\(name): \(what)", detail) }
        let shot = NSRect(origin: .zero, size: w.frame.size)
        @MainActor func luma(_ f: E2EWindowStream.Frame, _ part: NSRect) -> Double {
          E2EScreenSampler.mean(of: f.image, part: part, of: shot, at: f.time).map { 0.299 * $0.r + 0.587 * $0.g + 0.114 * $0.b } ?? -1
        }
        // Ask Dew's key reads about 60 in its dark look, over 200 in its light one (about 80 at most for the dark one over
        // a light frame, as the blend lightens it).
        let reads = frames.map { f in
          let means = parts.map { luma(f, $0.1) }
          return FilmRead(time: f.time, page: means[0] > 128, band: means[1] > 128, key: means[2] > 128, means: means)
        }
        let table = reads.enumerated().map { i, r in
          String(format: "%03d %+7.1f ms page %3.0f %@ band %3.0f %@ key %3.0f %@", i, (r.time - t0) * 1000, r.means[0], r.page ? "L" : "d",
                 r.means[1], r.band ? "L" : "d", r.means[2], r.key ? "L" : "d")
        }
        try table.joined(separator: "\n").write(to: dir.appendingPathComponent("reads.txt"), atomically: true, encoding: .utf8)
        @MainActor func at(_ i: Int?) -> String { i.map { String(format: "frame %d (%+.0f ms)", $0, (reads[$0].time - t0) * 1000) } ?? "never" }
        // Every change of the page's light or dark has its band change in the same frame, and the band never changes
        // without it: for a page whose first frame is late and a swipe taken back. A single swipe and a quick chain are
        // the landing film's (`swipe landing*`), in each color scheme. Not through a chain's hold: the panes wait under a
        // cover in the landed page's color (below).
        let pageFlips = reads.indices.dropFirst().filter { reads[$0].page != reads[$0 - 1].page }
        let bandFlips = reads.indices.dropFirst().filter { reads[$0].band != reads[$0 - 1].band }
        if [.slow, .back].contains(kind) {
          check(pageFlips == bandFlips, "the band changes light or dark in the frame its page does",
                "page at \(pageFlips.map { at($0) }), band at \(bandFlips.map { at($0) })")
        }
        // A favorite's tile draws the same face in the preview's last frame and the list's first: the list doesn't take
        // over with another look (a stretch of its face clear of its icon).
        if kind == .plain, let tile = E2EViewFrames.frame("applets.tile.0", in: w),
           let before = frames.last(where: { $0.time < handoff }), let after = frames.first(where: { $0.time >= handoff + 0.03 }) {
          let face = NSRect(x: tile.minX + 3, y: tile.midY - 4, width: 6, height: 8)
          let faces = [before, after].compactMap { E2EScreenSampler.mean(of: $0.image, part: face, of: shot, at: $0.time) }
          check(faces.count == 2 && faces[0].distance(to: faces[1]) <= 6, "a favorite's tile has the same face before and after the hand-off",
                faces.map(\.description).joined(separator: " → "))
        }
        let keyLight = reads.firstIndex(where: \.key)
        let keyFlips = reads.indices.dropFirst().filter { reads[$0].key != reads[$0 - 1].key }
        // The controls take each look once: the arriving one at halfway, kept through the landing and the page's first
        // its page; back again only where the swipe comes back (a swipe taken back, a chain's way home).
        let lookChanges = looks.changes.dropFirst().map(\.dark)
        let firstLook = looks.changes.first?.dark ?? leftDark
        let wanted = [.plain, .failed, .slow].contains(kind) ? [!firstLook] : [!firstLook, firstLook]
        check(lookChanges == wanted, "the left segment's look changes light or dark once each way the swipe goes, and stays",
              looks.changes.map { String(format: "%@ %+.0f ms", $0.dark ? "dark" : "light", ($0.time - t0) * 1000) }.joined(separator: ", "))
        switch kind {
        case .plain:
          check(pageFlips.count == 1 && reads.last?.page == true, "the page goes light once", "\(pageFlips.map { at($0) })")
          // The controls over the sidebar take the light one at halfway, with the sidebar, before the page lands.
          check(keyLight.map { $0 < (pageFlips.first ?? 0) } == true, "Ask Dew's key turns light before the page lands",
                "key at \(at(keyLight)), page at \(at(pageFlips.first))")
          check(keyLight.map { reads[$0...].allSatisfy(\.key) } == true, "and stays light from then on",
                "key at \(keyFlips.map { at($0) })")
        case .slow:
          // Its background shows first, dark, then its light sheet: the band changes with the sheet, not the background.
          check(pageFlips.count == 1 && reads.last?.page == true, "the page's sheet shows light once", "\(pageFlips.map { at($0) })")
        case .chain:
          check(pageFlips.count == 2, "the page goes light and back to dark", "\(pageFlips.map { at($0) })")
          // Ask Dew's key turns light on the way to Projects and dark on the way home, once each.
          check(keyFlips.count == 2 && reads.last?.key == false, "Ask Dew's key turns light once and dark once",
                "key at \(keyFlips.map { at($0) })")
        case .heldChain:
          // The panes wait for the chain's end, under a cover in the landed page's color, and the top bar keeps with the
          // pages they hold.
          check(bandFlips.isEmpty && reads.last?.page == false, "the band stays on Home's dark page, which the chain ends on",
                "band at \(bandFlips.map { at($0) })")
          // The controls over the sidebar take Projects' light one past halfway, and give it back past halfway home,
          // before the panes show Home again.
          let reveal = pageFlips.last
          check(keyLight != nil && reveal.map { !reads[$0].key } == true, "Ask Dew's key turns light, and dark again by the time Home shows",
                "key light at \(at(keyLight)), Home shows at \(at(reveal))")
        case .failed:
          // A page whose load failed shows Dew's error card, drawn as it lands: the bar changes with it.
          check(reads.last?.band == reads.last?.page, "the band ends as its page does")
        case .back:
          check(pageFlips.isEmpty, "the page stays dark", "\(pageFlips.map { at($0) })")
          // Only the controls over the sidebar show the light one past halfway, and give it back.
          check(keyLight != nil, "Ask Dew's key turns light past halfway")
          check(reads.last?.key == false, "and dark again as it's taken back")
        }
        return false
      }
      /// `film`, once more when the stream stalled; twice stalled, it's named in `stalled`.
      var stalled: [String] = []
      @MainActor func filmed(_ name: String, _ kind: FilmSwipe = .plain, checked: Bool = false) async throws {
        guard try await film(name, kind, checked: checked) else { return }
        if try await film(name, kind, checked: checked) { stalled.append(name) }
      }

      // Magic on a dark Mac: Home's green page to Projects' red one.
      NSApp.appearance = NSAppearance(named: .darkAqua)
      try await ctx.waitUntil("the palette has the Mac's appearance (dark)", timeout: 3) { app.palette.systemIsDark }
      app.colorScheme = .magic
      try await filmed("magic")
      // Magic on a light Mac, a dark page's workspace to a light page's: night's to cream's, where light or dark changes.
      NSApp.appearance = NSAppearance(named: .aqua)
      try await ctx.waitUntil("the palette has the Mac's appearance (light)", timeout: 3) { !app.palette.systemIsDark }
      for (t, i) in [(p, 1), (h, 1)] {
        await d.e2eSelectWorkspace(id: t.ws)
        app.actions.goToTab(try page(t, i))
        try await self.windowAtRest(ctx, "the page in front", in: w)
      }
      // The controls over the sidebar change at halfway, with the sidebar, and keep that look as the page lands: a single
      // swipe, a quick chain back the moment it lands and one back before it lands (held), and a swipe
      // taken back.
      for (name, kind) in [("", FilmSwipe.plain), ("-chain", .chain), ("-held-chain", .heldChain), ("-back", .back)] {
        try await filmed("magic-dark-to-light\(name)", kind, checked: true)
      }
      // A page whose first frame is late each time it shows: Projects' page goes to one, its background dark under a
      // light sheet of many shapes, loaded with Projects shown (loaded hidden, its colors hadn't come 10 s on), then left
      // behind as the film goes back to Home. The band changes with the sheet, not the background. Two sizes, the frame
      // later with the second.
      let slow = try page(p, 1)
      for shapes in [4000, 16000] {
        await d.e2eSelectWorkspace(id: p.ws)
        try await ctx.waitUntil("on Projects", timeout: 3) { app.currentWorkspace === projects }
        let url = try ctx.fixture("/theme/slow-show.html")
        var parts = try ctx.unwrap(URLComponents(url: url, resolvingAgainstBaseURL: false), "the slow page's address")
        parts.queryItems = (parts.queryItems ?? []) + [URLQueryItem(name: "shapes", value: String(shapes))]
        try ctx.unwrap(app.runtime.browser(for: slow), "Projects' page").load(try ctx.unwrap(parts.url, "the slow page's address"))
        try await ctx.waitUntil("Projects' slow page loaded", timeout: 10) { slow.liveState.themeColor?.hex == "FEFCF4" }
        try await self.windowAtRest(ctx, "the slow page drawn", in: w)
        try await filmed("magic-dark-to-slow-page-\(shapes)", .slow, checked: true)
        try ctx.unwrap(app.runtime.browser(for: slow), "Projects' page").load(try ctx.fixture("/theme/cream.html"))
        try await ctx.waitUntil("Projects' page back on cream", timeout: 10) { slow.liveState.themeColor?.hex == "FFFDF6" }
      }
      // A page that doesn't wait: Projects' page fails to load, and shows Dew's error card as it lands.
      let failing = try page(p, 1)
      let refused = ctx.fixtures?.refusedOrigin ?? URL(string: "http://127.0.0.1:1/")!
      try ctx.unwrap(app.runtime.browser(for: failing), "Projects' page").load(refused)
      try await ctx.waitUntil("Projects' page failed to load", timeout: 10) { failing.liveState.loadError != nil }
      try await self.windowAtRest(ctx, "the load error drawn", in: w)
      try await filmed("magic-dark-to-load-error", .failed, checked: true)
      for (t, i) in [(p, 0), (h, 0)] {
        await d.e2eSelectWorkspace(id: t.ws)
        app.actions.goToTab(try page(t, i))
        try await self.windowAtRest(ctx, "the page in front", in: w)
      }
      // Projects with Personal colors of its own, Home on the app's theme: Light, then Dark.
      projects.theme = CustomTheme.default.taking(CustomTheme.colorPresets[3])
      for appTheme in [ColorSchemeSetting.light, .dark] {
        app.colorScheme = appTheme
        try await filmed("\(appTheme)-into-own-colors")
      }
      // A stream that stalled twice in a case left it unchecked: the host's capture, not the app. With nothing else failed,
      // the run says so rather than passing.
      if !stalled.isEmpty {
        let reason = "the window stream stalled twice while the window changed: \(stalled.joined(separator: ", ")) not checked"
        if ctx.assertions.allSatisfy(\.passed) { try ctx.envBlocked(reason) }
        ctx.log(reason)
      }
    }
  }
}

/// The film's swipes from Home to Projects: `chain` swipes back to Home the moment it lands on Projects, `heldChain`
/// while it's still on its way there (the chain's hold); `back` goes past halfway, comes back under it and lets go,
/// staying on Home. `failed` and `slow` swipe as `plain` does: into a page whose load failed, and into a page whose
/// first frame is late.
private enum FilmSwipe { case plain, chain, heldChain, back, failed, slow }

/// A film's frame read: light or dark for the page, its band and Ask Dew's key on the sidebar.
private struct FilmRead { let time: TimeInterval; let page: Bool; let band: Bool; let key: Bool; let means: [Double] }

/// When a swipe landed (uptime), set inside the recorded switch.
@MainActor private final class Landed { var at: TimeInterval? }

/// The sidebar's controls' light or dark through a film: the first read, then each change.
@MainActor private final class ControlLooks {
  private(set) var changes: [(time: TimeInterval, dark: Bool)] = []
  func read(dark: Bool, at time: TimeInterval) {
    if changes.last?.dark != dark { changes.append((time, dark)) }
  }
}

/// Records the window across a workspace switch and reads the sidebar's frames.
@MainActor private struct SwitchFilm {
  let ctx: E2EContext
  let w: NSWindow
  let app: AppState

  init(_ ctx: E2EContext, _ w: NSWindow, _ app: AppState) {
    self.ctx = ctx
    self.w = w
    self.app = app
  }

  struct Between {
    let ms: Double
    /// Of the sidebar's pixels (at 1 a point), how many differ from the last frame.
    let fraction: Double
    /// Where they differ, in points from the sidebar's top left.
    let box: CGRect
    var describe: String {
      String(format: "%.0f ms %.1f%% x %.0f-%.0f y %.0f-%.0f", ms, fraction * 100, box.minX, box.maxX, box.minY, box.maxY)
    }
  }

  struct Result {
    let name: String
    let frames: Int
    /// Seconds from the switch to each frame that changed from the one before.
    let changes: [Double]
    /// The changed frames that are neither the frame before the switch nor the last one.
    let between: [Between]
    let marks: [String: CGRect]
    var json: [String: Any] {
      ["name": name, "frames": frames, "changes_ms": changes.map { ($0 * 1000).rounded() },
       "between": between.map { ["ms": $0.ms.rounded(), "fraction": $0.fraction, "box": [$0.box.minX, $0.box.minY, $0.box.maxX, $0.box.maxY]] },
       "marks": marks.mapValues { [$0.minX, $0.minY, $0.maxX, $0.maxY] }]
    }
  }

  /// Every pixel of `image` drawn at `width` × `height` (RGBA).
  private static func pixels(_ image: CGImage, _ width: Int, _ height: Int) -> [UInt8] {
    var buffer = [UInt8](repeating: 0, count: width * height * 4)
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(data: &buffer, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return buffer }
    context.interpolationQuality = .medium
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    return buffer
  }

  /// The fraction of pixels that differ by more than `threshold` levels, and their bounding box (top-left origin).
  private static func diff(_ a: [UInt8], _ b: [UInt8], _ width: Int, _ height: Int, threshold: Int = 10) -> (Double, CGRect) {
    var count = 0, minX = Int.max, minY = Int.max, maxX = -1, maxY = -1
    for y in 0..<height {
      for x in 0..<width {
        let i = (y * width + x) * 4   // memory rows run from the top
        let d = max(abs(Int(a[i]) - Int(b[i])), abs(Int(a[i + 1]) - Int(b[i + 1])), abs(Int(a[i + 2]) - Int(b[i + 2])))
        guard d > threshold else { continue }
        count += 1
        minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
      }
    }
    guard count > 0 else { return (0, .zero) }
    return (Double(count) / Double(width * height), CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1))
  }

  /// Marks of the sidebar's parts in the last frame, in points from the sidebar's top left.
  private func marks(in sidebar: NSRect) -> [String: CGRect] {
    var out: [String: CGRect] = [:]
    for id in ["applets", "sidebar.workspaceTitle", "sidebar.workspaceActions", "sidebar.lockDropArea", "sidebar.create"] {
      guard let f = E2EViewFrames.frame(id, in: w) else { continue }
      out[id] = CGRect(x: f.minX - sidebar.minX, y: sidebar.maxY - f.maxY, width: f.width, height: f.height)
    }
    return out
  }

  /// `checked`: no frame between the one before the switch and the last may differ from both (a slide is recorded only).
  /// `checkFrom`: when it gives a time (uptime, read after `act`), no frame from then on may differ from the last.
  func record(_ name: String, to target: Workspace, checked: Bool = true, checkFrom: (() -> TimeInterval?)? = nil,
              _ act: () async throws -> Void) async throws -> Result {
    // The pointer over the page, off the sidebar: no hover changes a row while it's recorded.
    let content = try ctx.unwrap(w.contentView, "content view").bounds
    await E2EInput.hover(to: NSPoint(x: content.maxX - 60, y: content.midY), in: w)
    await ctx.sleep(0.6)  // the pointer's hover-out settles before the stream starts
    let stream = try await E2EWindowStream.start(w, maxFrames: 220)
    ctx.onCleanup { _ = await stream.stop() }
    try await ctx.waitUntil("\(name): the window stream's first frame", timeout: 3) { stream.frameCount > 0 }
    await ctx.sleep(0.12)  // the stream's pre-roll
    let t0 = ProcessInfo.processInfo.systemUptime
    try await act()
    try await ctx.waitUntil("\(name): the switch landed", timeout: 5) { app.currentWorkspace === target }
    await ctx.sleep(0.9)  // the stream's post-roll
    let rawFrames = await stream.stop()
    let stats = stream.stats
    let frames = rawFrames.filter { $0.contentScale == 1 }
    // The sidebar down to its bottom bar: a button pressed there eases its own look.
    let column = try ctx.unwrap(E2EViewFrames.frame("sidebar", in: w), "the sidebar")
    let barTop = ["sidebar.allWorkspaces", "sidebar.create"]
      .compactMap { E2EViewFrames.frame($0, in: w) }.filter { $0.minY < column.midY }.map(\.maxY).max()
    let sidebar = barTop.map { NSRect(x: column.minX, y: $0 + 4, width: column.width, height: column.maxY - $0 - 4) } ?? column
    let shot = NSRect(origin: .zero, size: w.frame.size)
    let (pw, ph) = (Int(sidebar.width.rounded()), Int(sidebar.height.rounded()))
    let crops: [(time: TimeInterval, image: CGImage, px: [UInt8])] = frames.compactMap { f in
      guard let image = E2EScreenSampler.crop(f.image, part: sidebar, of: shot) else { return nil }
      return (f.time, image, Self.pixels(image, pw, ph))
    }
    let spanMs: String = if let first = crops.first, let last = crops.last {
      String(format: "%.0f..%.0fms", (first.time - t0) * 1000, (last.time - t0) * 1000)
    } else { "none" }
    let detail = "raw=\(rawFrames.count) scale1=\(frames.count) \(stats.summary)"
    ctx.log("\(name) stream: crops=\(crops.count) span=\(spanMs) \(detail)")
    ctx.expect(crops.count >= 20, "\(name): the sidebar was recorded through the switch",
               "\(crops.count) frames (\(detail))")
    guard let first = crops.first, let last = crops.last else {
      return Result(name: name, frames: 0, changes: [], between: [], marks: [:])
    }
    var changes: [Double] = []
    var between: [Between] = []
    var kept = 0
    func save(_ crop: (time: TimeInterval, image: CGImage, px: [UInt8]), _ label: String) {
      guard let png = NSBitmapImageRep(cgImage: crop.image).representation(using: .png, properties: [:]) else { return }
      ctx.attach(png, name: String(format: "switch-%@-%02d-%+05.0fms-%@.png", name, kept, (crop.time - t0) * 1000, label), allowedWhenPrivate: true)
      kept += 1
    }
    save(first, "before")
    for (prev, cur) in zip(crops, crops.dropFirst()) {
      let (step, _) = Self.diff(prev.px, cur.px, pw, ph, threshold: 3)
      guard step > 0.0005 else { continue }
      changes.append(cur.time - t0)
      let (fromLast, box) = Self.diff(cur.px, last.px, pw, ph)
      let (fromFirst, _) = Self.diff(cur.px, first.px, pw, ph)
      if fromLast > 0.0005, fromFirst > 0.0005 {
        between.append(Between(ms: (cur.time - t0) * 1000, fraction: fromLast, box: box))
        if kept < 24 { save(cur, "between") }
      } else if kept < 24 {
        save(cur, fromLast <= 0.0005 ? "final" : "same-as-before")
      }
    }
    save(last, "last")
    if let from = checkFrom?() {
      let after = between.filter { $0.ms >= (from - t0) * 1000 }
      ctx.expect(after.isEmpty, "\(name): from when it landed, the sidebar stays as it ends up", after.map(\.describe).joined(separator: " | "))
    }
    if checked {
      ctx.expect(between.isEmpty, "\(name): the sidebar goes from the frame before the switch to how it ends up, with no frame in between",
                 between.map(\.describe).joined(separator: " | "))
    }
    return Result(name: name, frames: crops.count, changes: changes, between: between, marks: marks(in: sidebar))
  }
}
