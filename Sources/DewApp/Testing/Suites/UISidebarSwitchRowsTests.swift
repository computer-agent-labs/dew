#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import ApplicationServices
import DewCore

/// Speed: a workspace switch keeps the list's row views in the window and gives them the new
/// workspace's rows where the list ends up (`TabListController.keepRowViewsForSwitch`, `placeKeptRowViews`), so a row's
/// hosting view doesn't leave the window and join it again (with an assistive app on, each one joining renders its row
/// for its accessibility focus there and then). `DEW_SWITCH_ROWS_REATTACH=1` (or an earlier switch of the lane): every
/// row goes and comes, as before.
extension UISuites {
  func addSidebarSwitchRowsTests(_ s: E2ESuite) {
    s.test("sidebar: a workspace switch gives the rows in view their new rows in place, and the list and its accessibility read the new workspace's pages in order",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, _) = try await ctx.shell()
      let check = try await SwitchRowsCheck(ctx, d)
      // Two workspaces of 12 pages (the rows in view are the same places in both), and one of 20.
      let a = try await ctx.workspace(d, "Switch rows A", tree: (1...12).map { ("a\($0)", []) })
      let b = try await ctx.workspace(d, "Switch rows B", tree: (1...12).map { ("b\($0)", []) })
      let c = try await ctx.workspace(d, "Switch rows C", tree: (1...20).map { ("c\($0)", []) })
      _ = try await check.go(to: a, "to A (setup)")
      let given0 = SidebarCellCounters.switchRowsGivenInPlace
      var sameCount = 0
      for round in 1...3 {
        sameCount += try await check.go(to: b, "round \(round), A → B")
        sameCount += try await check.go(to: a, "round \(round), B → A")
      }
      let toLonger = try await check.go(to: c, "A → C (more pages)")
      let toShorter = try await check.go(to: a, "C → A")
      ctx.metric("ui.switch_row_hosts_joined", Double(sameCount), unit: "count")
      if SidebarDragFixes.switchRowsReattach {
        // As before: every row in view leaves the window and joins it again.
        ctx.expect(sameCount > 0, "with DEW_SWITCH_ROWS_REATTACH, the rows' views join the window again on every switch: \(sameCount)")
      } else {
        ctx.expect(SidebarCellCounters.switchRowsGivenInPlace > given0, "the switches gave the rows in view their new rows in place")
        ctx.expectEqual(sameCount, 0, "between two 12-page workspaces, no row's view leaves the window and joins it again")
        if SidebarSwitchFixes.keepsViewsInView {
          // To a longer list only the rows in view A's list didn't have views for join (C has 8 pages more); back, none.
          ctx.expect(toLonger <= 8, "to a longer workspace, only the rows the shorter one didn't have join: \(toLonger)")
          ctx.expectEqual(toShorter, 0, "to a shorter workspace, no row's view joins the window again")
        } else {
          // `DEW_SIDEBAR_SWITCH_OFF=keptrect`: the held tables' views can go to the reuse queue before the layout pass.
          ctx.expect(toLonger <= 20, "to a longer workspace, no more than its rows join: \(toLonger)")
          ctx.expect(toShorter <= 15, "to a shorter workspace, no more than its rows join: \(toShorter)")
        }
      }
    }

    // The reported shape (3-16): a long workspace scrolled to a page far down, with a folder and a Side section, and a
    // short one at its top. The views the list has where the old workspace was scrolled are the ones the new list shows
    // where it ends up.
    s.test("sidebar: switching between a long workspace scrolled to a page far down and a short one keeps the rows in view in the window",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, _) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let check = try await SwitchRowsCheck(ctx, d)
      let long = try await ctx.workspace(d, "Switch rows long", tree: (1...70).map { ("l\($0)", []) })
      let short = try await ctx.workspace(d, "Switch rows short", tree: (1...14).map { ("s\($0)", []) })
      @MainActor func page(_ t: E2ETree, _ i: Int) throws -> BrowserTab { try ctx.unwrap(UUID(uuidString: t.order[i]).flatMap(app.findTab), "page \(i)") }
      // A folder of five near the top, three Side pages at the end, and the page in front far down.
      _ = app.actions.group(try (8..<13).map { try page(long, $0) })
      for i in 67..<70 { app.actions.toggleTabInSideView(try page(long, i)) }
      // The short one has a Side section too, right under its short Main.
      for i in 12..<14 { app.actions.toggleTabInSideView(try page(short, i)) }
      _ = try await check.go(to: long, "to the long one (setup)")
      app.actions.goToTab(try page(long, 55))
      await ctx.sleep(0.5)
      _ = try await check.go(to: short, "to the short one (setup)")
      let given0 = SidebarCellCounters.switchRowsGivenInPlace
      var joins: [Int] = []
      for round in 1...3 {
        joins.append(try await check.go(to: long, "round \(round), short → long (far down)"))
        joins.append(try await check.go(to: short, "round \(round), long → short"))
      }
      let total = joins.reduce(0, +)
      ctx.metric("ui.switch_row_hosts_joined_far", Double(total), unit: "count")
      if SidebarDragFixes.switchRowsReattach {
        ctx.expect(total > 0, "with DEW_SWITCH_ROWS_REATTACH, the rows' views join the window again: \(total)")
      } else {
        ctx.expect(SidebarCellCounters.switchRowsGivenInPlace > given0, "the switches gave the rows in view their new rows in place")
        // Before the change every row in view (~17-20) joined on every switch. Kept, none or the few rows in view the
        // other list had no view for (2 to the long one on a 1710 x 1004 window, 1 each way at 1280 x 800), on every
        // switch: a switch whose kept views went to the reuse queue joins all of them again (8 or more).
        if SidebarSwitchFixes.keepsViewsInView {
          ctx.expect(joins.allSatisfy { $0 <= 3 }, "every switch keeps the rows in view in the window: \(joins) joined")
        } else {
          // `DEW_SIDEBAR_SWITCH_OFF=keptrect`: now and then a switch's kept views go to the reuse queue before the layout
          // pass (2 to 4 switches in 6), as before.
          ctx.expect(total <= 6 * 12, "the rows in view mostly stay in the window: \(total) joined over 6 switches")
        }
      }
    }
  }
}

/// Switches the window's workspace and checks the list after it: every row shows its own row and height, and each row
/// in view's accessibility reads its own page and only it. Returns the row hosting views that joined the window.
@MainActor private struct SwitchRowsCheck {
  let ctx: E2EContext
  let d: any E2EShellDriving
  let list: TabListController

  init(_ ctx: E2EContext, _ d: any E2EShellDriving) async throws {
    let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    if app.layout.isSmallWindow { try ctx.skip("small window: the sidebar is forced floating") }
    if !app.layout.showLeftPanel || app.layout.leftPanelFloatingEnabled { app.setLeftPanel(showing: true, floating: false) }
    self.ctx = ctx
    self.d = d
    list = try ctx.unwrap(app.dragController.tabList, "tab list")
    // As an assistive app does: read the app's accessibility tree.
    var seen = 0
    func walk(_ e: AXUIElement, _ depth: Int) {
      seen += 1
      guard depth < 40, seen < 20000 else { return }
      var v: CFTypeRef?
      guard AXUIElementCopyAttributeValue(e, kAXChildrenAttribute as CFString, &v) == .success, let kids = v as? [AXUIElement] else { return }
      for k in kids { walk(k, depth + 1) }
    }
    walk(AXUIElementCreateApplication(getpid()), 0)
    await ctx.sleep(0.2)
  }

  private static func axChildren(_ o: NSObject) -> [NSObject] {
    let sel = #selector(NSView.accessibilityChildren)
    guard o.responds(to: sel), let kids = o.perform(sel)?.takeUnretainedValue() as? [Any] else { return [] }
    return kids.compactMap { $0 as? NSObject }
  }

  private static func axIdentifier(_ o: NSObject) -> String? {
    let sel = #selector(NSView.accessibilityIdentifier)
    guard o.responds(to: sel) else { return nil }
    return o.perform(sel)?.takeUnretainedValue() as? String
  }

  /// The pages each row in view of Main's table gives accessibility (its `tabRow.<page id>` elements), top to bottom:
  /// what VoiceOver reads, in the table's order.
  private func accessiblePagesByRow() throws -> [(row: Int, pages: [String])] {
    let table = try ctx.unwrap(list.table, "Main's table")
    let range = table.rows(in: table.visibleRect)
    var out: [(Int, [String])] = []
    for i in range.location..<(range.location + range.length) {
      guard let rowView = table.rowView(atRow: i, makeIfNecessary: false) else { continue }
      var pages: [String] = []
      var seen = 0
      func walk(_ o: NSObject, _ depth: Int) {
        seen += 1
        guard depth < 30, seen < 2000 else { return }
        if let id = Self.axIdentifier(o), id.hasPrefix("tabRow."), let page = UUID(uuidString: String(id.dropFirst("tabRow.".count))) {
          pages.append(page.uuidString)
        }
        for k in Self.axChildren(o) { walk(k, depth + 1) }
      }
      walk(rowView, 0)
      out.append((i, pages))
    }
    return out
  }

  func go(to t: E2ETree, _ label: String) async throws -> Int {
    let joined0 = SidebarCellCounters.rowHostsJoinedWindow
    await d.e2eSelectWorkspace(id: t.ws)
    try await ctx.waitUntil("\(label): its pages listed", timeout: 5) {
      t.order.allSatisfy { UUID(uuidString: $0).flatMap(list.rowIndex(ofTab:)) != nil }
    }
    await ctx.sleep(0.3)   // past the list's tidy-up after a change
    let joined = SidebarCellCounters.rowHostsJoinedWindow - joined0
    ctx.expectEqual(list.rowsMismatchFreshReading(), [], "\(label): every row shows its own row")
    ctx.expect(list.stickyMatchesFreshReading(), "\(label): the pinned New Page row and the stuck label are the right ones")
    // The Side section where its placement puts it, read afresh (placing it again moves nothing).
    let sideTop = list.container?.sideTop
    list.placeSideSection(animated: false)
    ctx.expectEqual(list.container?.sideTop, sideTop, "\(label): the Side section's top as placed afresh")
    // (A setup switch, the first into a list, doesn't check accessibility.)
    guard !label.contains("(setup)") else { return joined }
    var read = 0
    for (row, pages) in try accessiblePagesByRow() {
      let expected = list.rows.indices.contains(row) ? list.rows[row].id.tabID?.uuidString : nil
      ctx.expectEqual(pages, expected.map { [$0] } ?? [], "\(label): row \(row) reads its own page and only it")
      read += pages.count
    }
    ctx.expect(read > 0, "\(label): accessibility reads page rows")
    ctx.log("\(label): \(joined) row hosting view(s) joined the window, \(read) page rows read by accessibility")
    return joined
  }
}
