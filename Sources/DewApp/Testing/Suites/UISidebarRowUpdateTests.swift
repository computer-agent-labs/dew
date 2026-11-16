import AppKit
import DewCore
import QuartzCore

/// Speed: a page row takes its page's title, address, favicon and load start or stop once per
/// display frame at most, however many come in that frame (`SidebarRowFeed`), and never shows them more than a frame
/// late. `DEW_ROW_UPDATES_EACH=1` (or an earlier switch of the lane) draws each change as it comes, as before: the test
/// then only logs how often the rows drew, for the comparison.
extension UISuites {
  func addSidebarRowUpdateTests(_ s: E2ESuite) {
    s.test("sidebar: 30 pages loading at once draw their rows at most once a frame each, and every row ends with its page's last title and favicon",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let count = 30
      // Each page sets its title six times 3 ms apart and its favicon among them (`Tests/Fixtures/tabs/row-burst.html`).
      let urls = try (1...count).map { try ctx.fixture("/tabs/row-burst.html", ["n": "\($0)"]) }
      let t = try await ctx.workspace(d, "Row burst", tree: (1...count).map { ("\($0)", []) }, urls: urls)
      let list = try ctx.unwrap(app.dragController.tabList, "tab list")
      let pages: [(n: Int, tab: BrowserTab)] = try (1...count).map { n in
        let id = try ctx.unwrap(t.byName["\(n)"], "page \(n)")
        return (n, try ctx.unwrap(UUID(uuidString: id).flatMap(app.findTab), "page \(n)"))
      }
      try await ctx.waitUntil("every page has a row", timeout: 5) { pages.allSatisfy { list.rowIndex(ofTab: $0.tab.id) != nil } }
      // The pointer off the list (no hover draws a row), the list at its first pages, and a page shown at once loaded.
      await E2EInput.hover(to: NSPoint(x: w.frame.width * 0.6, y: w.frame.height * 0.5), in: w)
      if let first = list.rowIndex(ofTab: pages[0].tab.id) { list.scrollRowToVisible(first) }
      await ctx.sleep(0.5)

      let rate = Double(w.screen?.maximumFramesPerSecond ?? 60)
      let changes0 = SidebarCellCounters.rowFieldChanges, flushes0 = SidebarCellCounters.rowFieldFlushes
      let taken0 = SidebarCellCounters.rowFieldsTaken, passes0 = SidebarCellCounters.rowPasses
      SidebarCellCounters.rowFieldFlushesMostInOneFrame = 0
      SidebarRowRenderCounters.start(frameRate: rate)
      ctx.onCleanup { SidebarRowRenderCounters.stop() }
      let t0 = CACurrentMediaTime()
      // All at once, in one turn, as at a launch or a switch to a workspace whose pages all load.
      for page in pages { _ = app.runtime.ensureBrowser(for: page.tab, startsHidden: true) }
      try await ctx.waitUntil("every page loaded, with its last title and its favicon", timeout: 30) {
        pages.allSatisfy {
          $0.tab.title == "Burst \($0.n)" && $0.tab.liveState.loadState == .loaded(nil) && $0.tab.faviconURL?.path == "/favicon.png"
        }
      }
      let loadedAt = CACurrentMediaTime()
      await ctx.sleep(0.2)   // past the last change's frame
      SidebarRowRenderCounters.stop()

      // Every row in view shows its page's last fields; and the rows further down, from their first frame in view.
      ctx.expect(pages.allSatisfy { $0.tab.titleForTabRow == "Burst \($0.n)" }, "every page's row title is its last one")
      ctx.expectEqual(list.rowFieldsMismatchFreshReading(), [], "the rows in view show their pages' last title, address, favicon and load")
      if let last = list.rowIndex(ofTab: pages[count - 1].tab.id) { list.scrollRowToVisible(last) }
      await ctx.sleep(0.05)
      ctx.expectEqual(list.rowFieldsMismatchFreshReading(), [], "scrolled to the last pages: their rows show theirs too")
      ctx.expectEqual(list.rowsMismatchFreshReading(), [], "the list has the right rows")

      let frames = max(1, (loadedAt - t0) * rate)
      let renders = SidebarRowRenderCounters.renders, most = SidebarRowRenderCounters.mostInOneFrame
      let flushes = SidebarCellCounters.rowFieldFlushes - flushes0
      let passes = SidebarCellCounters.rowPasses - passes0
      let titles = renders[.title] ?? 0, icons = renders[.favicon] ?? 0, rowBodies = renders[.row] ?? 0
      ctx.log("\(count) pages loaded in \(Int(frames)) frames at \(Int(rate)) Hz: rows drew \(rowBodies) times, titles \(titles) "
              + "(most in one frame for one row \(most[.title] ?? 0)), favicons \(icons) (most \(most[.favicon] ?? 0)); "
              + "list row passes \(passes); feed: \(SidebarCellCounters.rowFieldChanges - changes0) changes seen, \(flushes) readings "
              + "(most in one frame \(SidebarCellCounters.rowFieldFlushesMostInOneFrame)), "
              + "\(SidebarCellCounters.rowFieldsTaken - taken0) row changes taken"
              + (SidebarDragFixes.rowUpdatesEach ? " (DEW_ROW_UPDATES_EACH: every change drawn as it came)" : ""))
      ctx.metric("ui.row_burst_frames", frames, unit: "count")
      ctx.metric("ui.row_burst_title_renders", Double(titles), unit: "count")
      ctx.metric("ui.row_burst_favicon_renders", Double(icons), unit: "count")
      ctx.metric("ui.row_burst_row_renders", Double(rowBodies), unit: "count")
      ctx.metric("ui.row_burst_title_renders_per_frame", Double(titles) / frames, unit: "count")
      ctx.metric("ui.row_burst_title_renders_most_one_row_one_frame", Double(most[.title] ?? 0), unit: "count")
      ctx.metric("ui.row_burst_favicon_renders_most_one_row_one_frame", Double(most[.favicon] ?? 0), unit: "count")
      ctx.metric("ui.row_burst_row_passes", Double(passes), unit: "count")
      ctx.metric("ui.row_burst_row_passes_per_frame", Double(passes) / frames, unit: "count")
      ctx.metric("ui.row_burst_feed_readings", Double(flushes), unit: "count")
      if SidebarDragFixes.rowUpdatesEach {
        ctx.expectEqual(flushes, 0, "with the switch on, no feed: the rows read their pages")
      } else {
        ctx.expect(flushes > 0, "the feed took the pages' changes")
        ctx.expect(SidebarCellCounters.rowFieldFlushesMostInOneFrame <= 1, "at most one reading per display frame")
        ctx.expect(Double(flushes) <= frames + 2, "no more readings than frames (\(flushes) in \(Int(frames)))")
        // Frames counted here from the clock may straddle two of the display's (a reading at a turn's end, the next on
        // the following tick): two at most.
        ctx.expect((most[.title] ?? 0) <= 2, "no row's title drew more than once a display frame")
        ctx.expect((most[.favicon] ?? 0) <= 2, "no row's favicon drew more than once a display frame")
      }
    }

    // A page row reads the window's current workspace from its cell (`RowCellCurrentWorkspace`): a switch draws none of
    // the rows the list no longer holds (the cells waiting for reuse), and the rows in view show the new one.
    // `DEW_ROWS_AFTER_SWITCH_OLD=1` (or an earlier switch of the lane): the rows read the window's, as before; the test
    // then only logs how many of the rows left behind drew.
    s.test("sidebar: a workspace switch draws no row of the workspace left, and the rows in view take the new one",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let list = try ctx.unwrap(app.dragController.tabList, "tab list")
      // A long workspace, then a short one: the long one's rows fill the list, and most of their cells wait for reuse in
      // the short one's list.
      let long = try await ctx.workspace(d, "Rows left long", tree: (1...24).map { ("L\($0)", []) })
      let short = try await ctx.workspace(d, "Rows left short", tree: (1...3).map { ("S\($0)", []) })
      let longID = try ctx.unwrap(UUID(uuidString: long.ws), "long workspace")
      let shortID = try ctx.unwrap(UUID(uuidString: short.ws), "short workspace")
      let longPages = Set(try long.byName.values.map { try ctx.unwrap(UUID(uuidString: $0), "page") })
      await E2EInput.hover(to: NSPoint(x: w.frame.width * 0.6, y: w.frame.height * 0.5), in: w)

      @MainActor func go(_ id: UUID) async throws {
        app.goToWorkspace(id)
        try await ctx.waitUntil("the list shows the workspace", timeout: 3) { list.listedWorkspaceID == id }
        await ctx.sleep(0.3)
        ctx.expectEqual(list.rowsCurrentWorkspaceMismatch(), [], "the rows in view show the window's current workspace")
      }
      try await go(longID)
      ctx.onCleanup { SidebarRowRenderCounters.stop() }
      var leftDrew = 0
      var which: [String] = []
      let names = Dictionary(uniqueKeysWithValues: long.byName.compactMap { n, id in UUID(uuidString: id).map { ($0, n) } })
      for _ in 0..<3 {
        try await go(longID)
        SidebarRowRenderCounters.start(frameRate: Double(w.screen?.maximumFramesPerSecond ?? 60))
        try await go(shortID)
        SidebarRowRenderCounters.stop()
        leftDrew += longPages.reduce(0) { $0 + (SidebarRowRenderCounters.rowsByPage[$1] ?? 0) }
        let primary = app.library.workspace(withID: longID)?.primaryTab?.id
        for id in longPages where (SidebarRowRenderCounters.rowsByPage[id] ?? 0) > 0 {
          which.append("\(names[id] ?? "?")\(id == primary ? " (shown)" : "")×\(SidebarRowRenderCounters.rowsByPage[id] ?? 0)")
        }
      }
      ctx.log("3 switches from the long workspace: its rows drew \(leftDrew) times after it was left: \(which.joined(separator: ", "))"
              + (SidebarDragFixes.rowsAfterSwitchOld ? " (DEW_ROWS_AFTER_SWITCH_OLD: the rows read the window's)" : ""))
      ctx.metric("ui.rows_left_drawn_after_switch", Double(leftDrew), unit: "count")
      if !SidebarDragFixes.rowsAfterSwitchOld {
        ctx.expectEqual(leftDrew, 0, "no row of the workspace left draws again after the switch")
      }
      ctx.expectEqual(list.rowsMismatchFreshReading(), [], "the list has the right rows")
    }
  }
}
