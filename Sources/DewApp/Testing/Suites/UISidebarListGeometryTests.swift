#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// The page list after the launch-time paths an update relaunch can take (reported with two screenshots: the page
/// rows 62 pt above their places under the Clear line and New Page, until a scroll): the list handed its workspace while
/// it is still very short, and how it follows the page in front (`TabListController.followsFront`). Forced in the running
/// app (no relaunch), each checked with `drawnMismatches`. And where the list's bottom edge fades out.
extension UISuites {
  func addSidebarListGeometryTests(_ s: E2ESuite) {
    s.test("sidebar geometry: the list's bottom edge fades out only while more pages are below it, not at its end or on a list that fits, also with Classic sidebar",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, _) = try await ctx.shell()
      await ctx.pinnedSectionOn()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      if app.layout.isSmallWindow { try ctx.skip("small window: the sidebar is forced floating") }
      let list = try ctx.unwrap(app.dragController.tabList, "tab list")
      let container = try ctx.unwrap(list.container, "list container")
      /// The pages' mask at the bottom edge: its coverage there, and how far above the edge it starts fading.
      @MainActor func bottomEdge() -> (alpha: CGFloat, fade: CGFloat) {
        let scroll = container.scroll, height = scroll.bounds.height
        guard let mask = scroll.layer?.mask as? CAGradientLayer else { return (1, 0) }
        // The stops run from the view's top (`TabListContainerView.fade`).
        let colors = (mask.colors as? [CGColor]) ?? []
        let at = (mask.locations ?? []).map { CGFloat(truncating: $0) * height }
        guard let edge = colors.last?.alpha, let lastOpaque = colors.lastIndex(where: { $0.alpha > 0.99 }), lastOpaque < at.count
        else { return (colors.last?.alpha ?? 1, 0) }
        return (edge, height - at[lastOpaque])
      }
      @MainActor func fades() -> Bool {
        let e = bottomEdge()
        return e.alpha < 0.01 && abs(e.fade - TabListContainerView.moreBelowFade) < 0.5
      }
      @MainActor func whole() -> Bool { bottomEdge().alpha > 0.99 && bottomEdge().fade < 0.5 }
      @MainActor func state() -> String {
        let clip = container.scroll.contentView
        return "offset \(clip.bounds.minY), showing \(clip.bounds.height) of \(list.table?.frame.height ?? 0), edge \(bottomEdge())"
      }
      @MainActor func waitFor(_ what: String, _ condition: () -> Bool) async throws {
        do { try await ctx.waitUntil(what, timeout: 2) { condition() } } catch { ctx.log("\(what): \(state())"); throw error }
      }
      @MainActor func scroll(toEnd: Bool) {
        let clip = container.scroll.contentView
        list.stopFollowing()
        let end = (list.table?.frame.height ?? 0) - clip.bounds.height + container.scroll.contentInsets.bottom
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: toEnd ? max(0, end) : 0))
        container.scroll.reflectScrolledClipView(clip)
      }
      for classic in [false, true] {
        let mode = classic ? "Classic sidebar" : "default"
        if classic { await ctx.classicSidebarOn() }
        let long = try await ctx.workspace(d, "Fade long \(mode)", tree: (1...40).map { ("\($0)", []) })
        await d.e2eSelectTab(id: long.order[0])
        try await ctx.waitUntil("\(mode): every page has a row", timeout: 3) {
          long.order.allSatisfy { UUID(uuidString: $0).flatMap(list.rowIndex(ofTab:)) != nil }
        }
        scroll(toEnd: false)
        try await waitFor("\(mode): at its top, more pages below: the edge fades out") { fades() }
        scroll(toEnd: true)
        try await waitFor("\(mode): at its end: no fade, the last page whole") { whole() }

        // A list that fits, then one page more than fits, then back: the edge follows its length with no scroll.
        let short = try await ctx.workspace(d, "Fade short \(mode)", tree: [("1", [])])
        await d.e2eSelectTab(id: short.order[0])
        try await waitFor("\(mode): a list that fits: no fade") { whole() }
        var added: String?
        for n in 2...60 {
          let id = await d.e2eCreateTab(url: try ctx.fixture("/tab", ["n": "\(n)"]), workspaceID: short.ws, parentID: nil, select: false)
          await E2EInput.settle(0.05)
          if list.mainListOverflows { added = id; break }
          ctx.expect(whole(), "\(mode): \(n) pages that fit: no fade", state())
        }
        let extra = try ctx.unwrap(added, "\(mode): a page more than the list shows")
        scroll(toEnd: false)
        try await waitFor("\(mode): one page more than fits: the edge fades out") { fades() }
        await d.e2eCloseTab(id: extra)
        try await waitFor("\(mode): that page closed, the list fits again: no fade") { whole() }
        await d.e2eDeleteWorkspace(id: short.ws)
        await d.e2eDeleteWorkspace(id: long.ws)
      }
    }
    s.test("sidebar geometry: a list handed its workspace while it is 46, 20 or 0 pt tall comes up at its top once it has its height",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.pinnedSectionOn()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      if app.layout.isSmallWindow { try ctx.skip("small window: the sidebar is forced floating") }
      let main = try await ctx.workspace(d, "Geometry short", tree: [("first", [])] + (1...21).map { ("g\($0)", []) })
      let other = try await ctx.workspace(d, "Geometry other", tree: (1...10).map { ("o\($0)", []) })
      await d.e2eSelectWorkspace(id: main.ws)
      try await ctx.waitUntil("the first workspace is current", timeout: 3) { d.e2eCurrentWorkspaceID() == main.ws }
      // The newest page on top and in front: the list's third row, under the Clear line and New Page.
      let firstID = try ctx.unwrap(main.order.first, "its first page")
      await d.e2eSelectTab(id: firstID)
      let ws = try ctx.unwrap(UUID(uuidString: main.ws).flatMap { app.library.workspace(withID: $0) }, "the workspace")
      let otherWS = try ctx.unwrap(UUID(uuidString: other.ws).flatMap { app.library.workspace(withID: $0) }, "the other one")
      let list = try ctx.unwrap(app.dragController.tabList, "tab list")
      let container = try ctx.unwrap(list.container, "list container")
      try await ctx.waitUntil("the list shows it", timeout: 3) { list.listedWorkspaceID == ws.id }
      ctx.expectEqual(Array(list.rows.prefix(3).map(\.debugID)).map { String($0.prefix(6)) }, ["action", "create", "tab.\(firstID.prefix(2))"],
                      "the Clear line, New Page, then the page in front")
      for height in [46.0, 20.0, 0.0] {
        for wait in [false, true] {
          let what = "\(Int(height)) pt\(wait ? ", a turn there" : "")"
          let full = container.frame.size
          // Another workspace's list first, so the hand-over is a real one.
          list.setWorkspace(otherWS)
          container.layoutSubtreeIfNeeded()
          try await Self.listAtRest(ctx, container, "\(what): the other workspace's list at rest")
          // Short as the list is while its window comes up: handed the workspace, laid out there, scrolled to the page.
          container.setFrameSize(NSSize(width: full.width, height: height))
          list.setWorkspace(ws)
          container.layoutSubtreeIfNeeded()
          if wait { await ctx.sleep(0.05) }  // a turn at the short height: the case under test
          let shortOffset = container.scroll.contentView.bounds.minY
          // Its height comes, as the window's layout gives it.
          container.setFrameSize(full)
          container.superview?.needsLayout = true
          try await Self.listAtRest(ctx, container, "\(what): at its height, the list at rest")
          let clip = container.scroll.contentView
          ctx.log("\(what): offset \(shortOffset) while short, \(clip.bounds.minY) at \(container.bounds.height) pt, label \(container.main.label.map { "\($0.top)/\($0.height)" } ?? "nil")")
          ctx.capture(w, "geometry-short-\(Int(height))\(wait ? "-turn" : "")")
          ctx.expectEqual(Self.drawnMismatches(list), [], "\(what): what the list draws is what it reads")
          ctx.expect(clip.bounds.minY < 0.5, "\(what): the list is at its top, its page in front in view there",
                     "offset \(clip.bounds.minY)")
        }
      }
    }

    s.test("sidebar geometry: a list kept 46 pt tall through its hand-over or a change of the page in front, then given its height, is at its top and drawn as it reads",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.pinnedSectionOn()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      if app.layout.isSmallWindow { try ctx.skip("small window: the sidebar is forced floating") }
      ctx.onCleanup { TabListContainerView.heldHeightForTests = nil }
      // Light, for the captures (a before/after pair: `DEW_SIDEBAR_SWITCH_OFF=front` is the before).
      let scheme = app.colorScheme
      app.colorScheme = .light
      ctx.onCleanup { app.colorScheme = scheme }
      let off = SidebarSwitchFixes.off.contains("front") ? "-front-off" : ""
      let main = try await ctx.workspace(d, "Geometry held", tree: [("first", [])] + (1...21).map { ("h\($0)", []) })
      let other = try await ctx.workspace(d, "Geometry held other", tree: (1...10).map { ("q\($0)", []) })
      await d.e2eSelectWorkspace(id: main.ws)
      try await ctx.waitUntil("current", timeout: 3) { d.e2eCurrentWorkspaceID() == main.ws }
      let ws = try ctx.unwrap(UUID(uuidString: main.ws).flatMap { app.library.workspace(withID: $0) }, "the workspace")
      let otherWS = try ctx.unwrap(UUID(uuidString: other.ws).flatMap { app.library.workspace(withID: $0) }, "the other one")
      let first = try ctx.unwrap(main.order.first.flatMap { UUID(uuidString: $0) }.flatMap(app.findTab), "its first page")
      let middle = try ctx.unwrap(main.order[safeIndex: 8].flatMap { UUID(uuidString: $0) }.flatMap(app.findTab), "a page further down")
      let list = try ctx.unwrap(app.dragController.tabList, "tab list")
      let container = try ctx.unwrap(list.container, "list container")
      @MainActor func hold(_ height: CGFloat?, full: NSSize) {
        TabListContainerView.heldHeightForTests = height
        container.setFrameSize(full)
        container.superview?.needsLayout = true
      }
      // (Held at 0 pt, the height the update relaunch's trace found, main ends at its top too: the hand-over's second scroll
      // finds the row above the empty view and takes the list's top. 46 pt is the height that leaves main 62 pt down.)
      for (what, height, midScroll) in [("hand-over", 46.0, false), ("page in front changed", 46.0, false),
                                        ("page in front changed, grown mid-scroll", 46.0, true)] {
        app.actions.goToTab(middle)
        try await Self.listAtRest(ctx, container, "\(what): the page further down in front")
        let full = container.frame.size
        hold(height, full: full)
        try await Self.listAtRest(ctx, container, "\(what): held \(Int(height)) pt")
        if what.hasPrefix("hand-over") {
          list.setWorkspace(otherWS)
          try await Self.listAtRest(ctx, container, "\(what): the other workspace's list")
          app.actions.goToTab(first)
          list.setWorkspace(ws)
        } else {
          app.actions.goToTab(first)
        }
        if midScroll {
          await ctx.sleep(0.05)  // grown 50 ms into the scroll: the case under test
        } else {
          try await Self.listAtRest(ctx, container, "\(what): scrolled while short")
        }
        let short = (offset: container.scroll.contentView.bounds.minY, height: container.bounds.height,
                     label: container.main.label.map { "\($0.top)/\($0.height)" } ?? "nil")
        hold(nil, full: full)
        try await Self.listAtRest(ctx, container, "\(what): given its height, the list at rest")
        let clip = container.scroll.contentView
        ctx.log("\(what): while \(short.height) pt offset \(short.offset) label \(short.label); at \(container.bounds.height) pt offset \(clip.bounds.minY), label \(container.main.label.map { "\($0.top)/\($0.height)" } ?? "nil"), mask \(container.scroll.layer?.mask != nil)")
        ctx.capture(w, "geometry-held-\(what.replacingOccurrences(of: " ", with: "-"))\(off)")
        ctx.expectEqual(Self.drawnMismatches(list), [], "\(what): what the list draws is what it reads")
        ctx.expect(clip.bounds.minY < 0.5, "\(what): the list is at its top, its first page (in front) in view there", "offset \(clip.bounds.minY)")
        if list.listedWorkspaceID != ws.id { list.setWorkspace(ws) }
      }
      // Held at 200 pt with the page in front lower down (the list's seventh row): the first scroll to it takes the list
      // far enough to show it, and a second one (a hand-over's next turn, or another change of the page in front) finds
      // it in view there. Given its height, after the hand-over the list is at its top (where a launch at full height puts
      // it); after a change of the page in front it keeps that offset as far as its range allows, the page in view (within
      // the offsets that show the page in front, a list following a changed page doesn't move).
      let sixth = try ctx.unwrap(main.order[safeIndex: 5].flatMap { UUID(uuidString: $0) }.flatMap(app.findTab), "the sixth page")
      for what in ["200 pt, hand-over", "200 pt, page in front changed, then shown again"] {
        app.actions.goToTab(middle)
        try await Self.listAtRest(ctx, container, "\(what): the page further down in front")
        let full = container.frame.size
        hold(200, full: full)
        try await Self.listAtRest(ctx, container, "\(what): held 200 pt")
        if what.hasSuffix("hand-over") {
          list.setWorkspace(otherWS)
          try await Self.listAtRest(ctx, container, "\(what): the other workspace's list")
          app.actions.goToTab(sixth)
          list.setWorkspace(ws)
        } else {
          app.actions.goToTab(sixth)
          try await Self.listAtRest(ctx, container, "\(what): scrolled to the sixth page")
          list.scrollToActive()
        }
        try await Self.listAtRest(ctx, container, "\(what): held, the list at rest")
        let shortOffset = container.scroll.contentView.bounds.minY
        hold(nil, full: full)
        try await Self.listAtRest(ctx, container, "\(what): given its height, the list at rest")
        let clip = container.scroll.contentView
        ctx.log("\(what): while held offset \(shortOffset); at \(container.bounds.height) pt offset \(clip.bounds.minY)")
        ctx.expect(shortOffset > 0.5, "\(what): held short, the list scrolled to show the page", "offset \(shortOffset)")
        ctx.expectEqual(Self.drawnMismatches(list), [], "\(what): what the list draws is what it reads")
        let row = list.rowIndex(ofTab: sixth.id).flatMap { list.place(ofRow: $0) }.map { $0.table.rect(ofRow: $0.row) } ?? .zero
        let shown = row.minY >= clip.bounds.minY + container.labelBottom(in: container.main) - 0.5 && row.maxY <= clip.bounds.maxY + 0.5
        if what.hasSuffix("hand-over") {
          ctx.expect(clip.bounds.minY < 0.5 && shown, "\(what): the list is back at its top, the page in front in view there", "offset \(clip.bounds.minY)")
        } else {
          // Within its range (a taller list's end comes up), no further down than it was.
          let kept = clip.constrainBoundsRect(NSRect(x: clip.bounds.minX, y: shortOffset, width: clip.bounds.width, height: clip.bounds.height)).minY
          ctx.expect(abs(clip.bounds.minY - kept) < 0.5 && shown, "\(what): the list keeps its offset (within its range), the page in front in view",
                     "offset \(shortOffset) → \(clip.bounds.minY) (within its range \(kept)), row \(row.minY)–\(row.maxY)")
        }
        if list.listedWorkspaceID != ws.id { list.setWorkspace(ws) }
      }
    }

    s.test("sidebar geometry: a page brought to the front from a list the person scrolled down is scrolled to and stays there, and a resize of the list leaves it there",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.pinnedSectionOn()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      if app.layout.isSmallWindow { try ctx.skip("small window: the sidebar is forced floating") }
      let t = try await ctx.workspace(d, "Geometry stays", tree: (1...30).map { ("st\($0)", []) })
      let list = try ctx.unwrap(app.dragController.tabList, "tab list")
      let container = try ctx.unwrap(list.container, "list container")
      let table = try ctx.unwrap(list.table, "table")
      try await ctx.waitUntil("every page has a row", timeout: 3) {
        t.order.allSatisfy { UUID(uuidString: $0).flatMap(list.rowIndex(ofTab:)) != nil }
      }
      if let first = t.order.first { await d.e2eSelectTab(id: first) }
      try await Self.listAtRest(ctx, container, "the first page in front")
      for animated in [true, false] {
        let before = app.preferences.enableAnimations
        app.preferences.enableAnimations = animated
        defer { app.preferences.enableAnimations = before }
        // The person's scroll (a trackpad's, over the list), then the list taken to an exact place.
        await Self.personScrolls(container, in: w)
        ctx.expect(!list.followsFront, "the person's scroll ends following the page in front")
        table.scroll(NSPoint(x: 0, y: 400))
        try await Self.listAtRest(ctx, container, "the list scrolled down")
        let page = try ctx.unwrap(UUID(uuidString: t.order[7]).flatMap(app.findTab), "the eighth page")
        app.actions.goToTab(page)
        let clip = container.scroll.contentView
        // It stays: back at its top at any point in the old 0.8 s fails at once.
        _ = await ctx.poll(timeout: 0.8) { clip.bounds.minY < 0.5 }
        try await Self.listAtRest(ctx, container, "scrolled to the eighth page")
        let i = try ctx.unwrap(list.rowIndex(ofTab: page.id), "its row")
        let rect = table.rect(ofRow: i)
        let what = animated ? "animated" : "without animation"
        ctx.log("\(what): offset \(clip.bounds.minY), the page's row at \(rect.minY)")
        ctx.expect(clip.bounds.minY > 0.5, "\(what): the list stays scrolled to the page, not back at its top", "offset \(clip.bounds.minY)")
        ctx.expect(rect.minY >= clip.bounds.minY + container.labelBottom(in: container.main) - 0.5 && rect.maxY <= clip.bounds.maxY + 0.5,
                   "\(what): the page's row is in view, under the stuck line and New Page", "row \(rect.minY), offset \(clip.bounds.minY)")
        // A resize of the list (its width: the sidebar's edge dragged) leaves it there.
        let offset = clip.bounds.minY
        let size = container.frame.size
        container.setFrameSize(NSSize(width: size.width - 20, height: size.height))
        try await Self.listAtRest(ctx, container, "narrower, the list at rest")
        container.setFrameSize(size)
        try await Self.listAtRest(ctx, container, "its width back, the list at rest")
        ctx.expect(abs(clip.bounds.minY - offset) < 0.5, "\(what): a resize leaves the list where it was", "\(offset) → \(clip.bounds.minY)")
        if let first = t.order.first { await d.e2eSelectTab(id: first) }
        try await Self.listAtRest(ctx, container, "the first page in front again")
      }
    }

    s.test("sidebar geometry: the list follows the page in front: shorter, it keeps the page in view; rows coming in above don't push it out; the person's scroll, a press on the list or a folder's reveal ends following",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.pinnedSectionOn()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      if app.layout.isSmallWindow { try ctx.skip("small window: the sidebar is forced floating") }
      ctx.onCleanup { TabListContainerView.heldHeightForTests = nil }
      let scheme = app.colorScheme
      app.colorScheme = .light
      ctx.onCleanup { app.colorScheme = scheme }
      // `DEW_SIDEBAR_SWITCH_OFF=front`: main's list, which follows nothing (the before; its rows fail where marked).
      let off = SidebarSwitchFixes.off.contains("front")
      let suffix = off ? "-front-off" : ""
      let other = try await ctx.workspace(d, "Follow other", tree: (1...6).map { ("fo\($0)", []) })
      let t = try await ctx.workspace(d, "Follow", tree: (1...30).map { ("fl\($0)", []) })
      let ws = try ctx.unwrap(UUID(uuidString: t.ws).flatMap { app.library.workspace(withID: $0) }, "the workspace")
      let list = try ctx.unwrap(app.dragController.tabList, "tab list")
      let container = try ctx.unwrap(list.container, "list container")
      let table = try ctx.unwrap(list.table, "table")
      let clip = container.scroll.contentView
      try await ctx.waitUntil("every page has a row", timeout: 3) {
        t.order.allSatisfy { UUID(uuidString: $0).flatMap(list.rowIndex(ofTab:)) != nil }
      }
      let full = container.frame.size
      @MainActor func hold(_ height: CGFloat?) async throws {
        TabListContainerView.heldHeightForTests = height
        container.setFrameSize(full)
        container.superview?.needsLayout = true
        try await Self.listAtRest(ctx, container, "held at \(height.map { "\(Int($0)) pt" } ?? "its height")")
      }
      @MainActor func inView(_ page: BrowserTab) -> (ok: Bool, at: String) {
        guard let i = list.rowIndex(ofTab: page.id), let (rowTable, row) = list.place(ofRow: i), rowTable === table else {
          return (false, "no row in Main")
        }
        let rect = table.rect(ofRow: row)
        let top = clip.bounds.minY + container.labelBottom(in: container.main), bottom = clip.bounds.maxY
        return (rect.minY >= top - 0.5 && rect.maxY <= bottom + 0.5,
                "row \(Int(rect.minY))–\(Int(rect.maxY)), in view \(Int(top))–\(Int(bottom)), offset \(clip.bounds.minY)")
      }
      @MainActor func page(_ n: Int) throws -> BrowserTab {
        try ctx.unwrap(t.order[safeIndex: n].flatMap { UUID(uuidString: $0) }.flatMap(app.findTab), "page \(n + 1)")
      }
      // A hand-over (another workspace, then this one), then the twelfth page brought to the front: in view at the top.
      await d.e2eSelectWorkspace(id: other.ws)
      try await Self.listAtRest(ctx, container, "the other workspace's list")
      await d.e2eSelectWorkspace(id: t.ws)
      try await ctx.waitUntil("the list shows it", timeout: 3) { list.listedWorkspaceID == ws.id }
      let twelfth = try page(11)
      app.actions.goToTab(twelfth)
      try await Self.listAtRest(ctx, container, "the twelfth page in front")
      ctx.expect(off || list.followsFront, "following after the hand-over and the change of the page in front")
      ctx.expect(clip.bounds.minY < 0.5 && inView(twelfth).ok, "at the top, the page in front in view there", inView(twelfth).at)

      // 1. Shorter (the window made shorter): the page in front stays in view; its height back, the list is at its top.
      // Fails on main (off): the list keeps its offset and the page goes under the pinned New Page.
      @MainActor func handOver() async throws {
        await d.e2eSelectWorkspace(id: other.ws)
        try await Self.listAtRest(ctx, container, "the other workspace's list")
        await d.e2eSelectWorkspace(id: t.ws)
        try await ctx.waitUntil("the list shows it again", timeout: 3) { list.listedWorkspaceID == ws.id }
        try await Self.listAtRest(ctx, container, "handed over, the list at rest")
      }
      // 0. After a hand-over to a page in front far down (the list scrolled to show it at its foot), ↑ through the pages
      // (the action the key runs) while the page in front stays in view never scrolls the list: once the page in front
      // changes, the list doesn't move within the offsets that show it.
      let lower = try page(24)
      app.actions.goToTab(lower)
      try await Self.listAtRest(ctx, container, "the 25th page in front")
      try await handOver()
      let handedOver = clip.bounds.minY
      let twentySecond = try page(21)
      ctx.log("hand-over to the 25th page: \(inView(lower).at); the 22nd \(inView(twentySecond).at)")
      ctx.expect(handedOver > 0.5 && inView(lower).ok, "after the hand-over the list is scrolled to show the 25th page", inView(lower).at)
      ctx.expect(inView(twentySecond).ok, "the 22nd page in view too, for the ↑ steps", inView(twentySecond).at)
      for step in 1...3 {
        app.actions.goToPreviousTab(in: ws)
        _ = await ctx.poll(timeout: 0.4) { abs(clip.bounds.minY - handedOver) >= 0.5 }
        let front = try page(24 - step)
        ctx.expect(app.currentWorkspace?.activeTab === front, "↑ \(step): the page in front is page \(25 - step)")
        ctx.expect(abs(clip.bounds.minY - handedOver) < 0.5 && inView(front).ok, "↑ \(step): the list doesn't move, the page in front in view",
                   "offset \(handedOver) → \(clip.bounds.minY); \(inView(front).at)")
      }
      // 0b. Handed over while 200 pt tall with the 25th page in front, then given its height: where a launch at full height
      // puts it (the smallest offset that shows the page, as after row 0's hand-over), not where 200 pt needed; one ↑ then
      // doesn't move it.
      app.actions.goToTab(lower)
      try await Self.listAtRest(ctx, container, "the 25th page in front")
      try await hold(200)
      try await handOver()
      let held200 = clip.bounds.minY
      try await hold(nil)
      let grown = clip.bounds.minY
      ctx.log("hand-over at 200 pt: offset \(held200) there, \(grown) at full height (a full-height hand-over: \(handedOver)); \(inView(lower).at)")
      ctx.expect(abs(grown - handedOver) < 0.5 && inView(lower).ok, "handed over at 200 pt, then its height: as a full-height hand-over puts it",
                 "offset \(grown), full-height hand-over \(handedOver)")
      app.actions.goToPreviousTab(in: ws)
      _ = await ctx.poll(timeout: 0.4) { abs(clip.bounds.minY - grown) >= 0.5 }
      let above = try page(23)
      ctx.expect(app.currentWorkspace?.activeTab === above && abs(clip.bounds.minY - grown) < 0.5 && inView(above).ok,
                 "then ↑: the list doesn't move, the page in front in view", "offset \(grown) → \(clip.bounds.minY); \(inView(above).at)")

      // The twelfth page in front, handed over: at the top for the next rows.
      app.actions.goToTab(twelfth)
      try await Self.listAtRest(ctx, container, "the twelfth page in front")
      try await handOver()
      ctx.expect(clip.bounds.minY < 0.5 && inView(twelfth).ok, "a hand-over with the twelfth page in front: at the top", inView(twelfth).at)

      var layouts = (SidebarCellCounters.listLayouts, SidebarCellCounters.tableLayouts)
      for height in [360.0, 260.0, 180.0] {
        try await hold(height)
        ctx.log("shorter, \(Int(height)) pt: \(inView(twelfth).at)")
        ctx.expect(inView(twelfth).ok, "\(Int(height)) pt: the page in front in view", inView(twelfth).at)
      }
      ctx.capture(w, "follow-shorter-180\(suffix)")
      try await hold(nil)
      ctx.expect(clip.bounds.minY < 0.5, "its height back: the list at its top again", "offset \(clip.bounds.minY)")
      ctx.log("layout passes through the three heights and back: list \(SidebarCellCounters.listLayouts - layouts.0), tables \(SidebarCellCounters.tableLayouts - layouts.1)")

      // 2. Rows coming in above (pages opened under the tenth page), the page in front at the list's bottom edge: it
      // stays in view. Fails on main (off): the new rows push it under the pinned New Page.
      try await hold(260)
      let before = try ctx.unwrap(list.rowIndex(ofTab: twelfth.id), "its row")
      let parent = try ctx.unwrap(t.order[safeIndex: 9], "the tenth page")
      // Through the first one's row pass (its rows sliding, animations on), where the page in front is drawn, read from its
      // row's layer as it's presented every few ms: it holds still (the list's follow scroll plays as a slide with the
      // rows', `followInPass`). Scrolled after the pass instead (an earlier version of this change), the tenth page jumped
      // 140 → 100 pt in one frame.
      let animations = app.preferences.enableAnimations
      app.preferences.enableAnimations = true
      @MainActor func drawnTop(_ page: BrowserTab? = nil) -> CGFloat? {
        let page = page ?? twelfth
        // What's committed (what the screen gets): a sample in the turn of the row pass read the layer's last committed
        // place while its view had moved already.
        CATransaction.flush()
        guard let i = list.rowIndex(ofTab: page.id).flatMap({ list.place(ofRow: $0) })?.row,
              let layer = table.rowView(atRow: i, makeIfNecessary: false)?.layer else { return nil }
        let shown = layer.presentation().map { $0.position.y - layer.position.y } ?? 0
        return table.rect(ofRow: i).minY - clip.bounds.minY + shown
      }
      let parentTab = try ctx.unwrap(UUID(uuidString: parent).flatMap(app.findTab), "the tenth page")
      let drawnBefore = try ctx.unwrap(drawnTop(), "the page in front drawn")
      let parentBefore = drawnTop(parentTab)
      _ = app.actions.createTab(in: ws, url: try ctx.fixture("/tab", ["n": "above0"]), switchToTab: false, parent: parentTab,
                                placement: .nextToOpener)
      var drawn: [CGFloat] = []
      var parentDrawn: [CGFloat] = []
      let sampleStart = CACurrentMediaTime()
      while CACurrentMediaTime() - sampleStart < 0.25 {
        await ctx.sleep(0.006)  // a sample every 6 ms through the row pass (real time)
        if let y = drawnTop() { drawn.append(y) }
        if let y = drawnTop(parentTab) { parentDrawn.append(y) }
      }
      app.preferences.enableAnimations = animations
      let drift = drawn.map { abs($0 - drawnBefore) }.max() ?? 0
      ctx.log("rows above, the first one's pass: the page in front drawn at \(drawnBefore), then \(drawn.map { String(format: "%.1f", $0) }.joined(separator: " ")); drift \(drift)")
      ctx.metric("sidebar_follow.rows_above_drift_pt", Double(drift), unit: "pt")
      // The tenth page (above the new rows, in view) goes up as the list follows: from where it was, never a jump.
      let parentSteps = zip([parentBefore ?? 0] + parentDrawn, parentDrawn).map { abs($1 - $0) }
      ctx.log("rows above, the tenth page drawn at \(parentBefore ?? -1), then \(parentDrawn.map { String(format: "%.1f", $0) }.joined(separator: " "))")
      if !off {
        ctx.expect(drift < 2, "rows above: the page in front holds still through the row pass", "moved up to \(drift) pt")
        if parentBefore != nil, !parentDrawn.isEmpty {
          ctx.expect((parentSteps.max() ?? 0) < 20, "rows above: the rows above the new one slide up, no jump", "largest step \(parentSteps.max() ?? 0) pt")
        }
      }
      var aboveIDs: [String] = []
      for n in 1...4 {
        let url = try ctx.fixture("/tab", ["n": "above\(n)"])
        aboveIDs.append(await d.e2eCreateTab(url: url, workspaceID: t.ws, parentID: parent, select: false))
      }
      try await ctx.waitUntil("the new pages have rows", timeout: 3) {
        aboveIDs.allSatisfy { UUID(uuidString: $0).flatMap(list.rowIndex(ofTab:)) != nil }
      }
      try await Self.listAtRest(ctx, container, "rows above, the list at rest")
      let after = try ctx.unwrap(list.rowIndex(ofTab: twelfth.id), "its row")
      ctx.log("rows above: the page's row \(before) → \(after); \(inView(twelfth).at)")
      ctx.expect(after > before, "the new rows came in above the page in front", "\(before) → \(after)")
      ctx.expect(inView(twelfth).ok, "rows above: the page in front in view", inView(twelfth).at)
      ctx.capture(w, "follow-rows-above\(suffix)")

      // 3–5. Each of these ends following: the list then stays where it is when it gets shorter. (They can't fail on
      // main, which never follows; they guard that following stops.)
      @MainActor func staysPut(_ what: String) async throws {
        ctx.expect(!list.followsFront, "\(what): following ended")
        let offset = clip.bounds.minY
        try await hold(180)
        ctx.expect(abs(clip.bounds.minY - offset) < 0.5, "\(what): shorter, the list stays where it was", "\(offset) → \(clip.bounds.minY)")
        try await hold(260)
      }
      // 3. The person's scroll over the list (a trackpad's, with its phases).
      app.actions.goToTab(try page(10))
      try await Self.listAtRest(ctx, container, "the eleventh page in front")
      ctx.expect(off || list.followsFront, "following again after another change of the page in front")
      await Self.personScrolls(container, in: w)
      try await staysPut("the person's scroll")
      // 4. A press on the list: a click on the page in front's row.
      app.actions.goToTab(twelfth)
      try await Self.listAtRest(ctx, container, "the twelfth page in front")
      if let i = list.rowIndex(ofTab: twelfth.id), inView(twelfth).ok {
        let r = table.rect(ofRow: i)
        await E2EInput.click(at: table.convert(NSPoint(x: r.midX, y: r.midY), to: nil), in: w)
        try await Self.listAtRest(ctx, container, "clicked, the list at rest")
        try await staysPut("a click on the list")
      } else {
        ctx.expect(false, "the page in front in view to click", inView(twelfth).at)
      }
      // 5. Another row revealed (Lazy Search's Folders row: `scrollToFolder`).
      let folder = try ctx.unwrap(app.actions.createFolder(in: ws, name: "Follow folder"), "a folder")
      app.actions.goToTab(try page(9))
      try await Self.listAtRest(ctx, container, "the tenth page in front")
      list.scrollToFolder(folder.id)
      try await Self.listAtRest(ctx, container, "the folder revealed")
      try await staysPut("a folder's reveal")
      try await hold(nil)

      // What following costs a resize: each step (the list shorter by 8 pt, laid out and drawn) with the list following
      // the page in front (a scroll at each step) against the same steps with nothing following.
      app.actions.goToTab(twelfth)
      try await Self.listAtRest(ctx, container, "the twelfth page in front")
      var costs: [Bool: (ms: Double, layouts: Int, follows: Int)] = [:]
      for following in [true, false] {
        if following { await d.e2eSelectWorkspace(id: other.ws); await d.e2eSelectWorkspace(id: t.ws); app.actions.goToTab(twelfth) } else { list.stopFollowing() }
        try await hold(nil)
        layouts = (SidebarCellCounters.listLayouts, SidebarCellCounters.tableLayouts)
        let follows = SidebarCellCounters.frontFollows
        var ms = 0.0
        for step in 0..<40 {
          let t0 = CACurrentMediaTime()
          TabListContainerView.heldHeightForTests = full.height - CGFloat(step) * 8
          container.setFrameSize(full)
          container.window?.contentView?.layoutSubtreeIfNeeded()
          container.window?.displayIfNeeded()
          ms += (CACurrentMediaTime() - t0) * 1000
        }
        costs[following] = (ms / 40, SidebarCellCounters.listLayouts - layouts.0 + SidebarCellCounters.tableLayouts - layouts.1,
                            SidebarCellCounters.frontFollows - follows)
        try await hold(nil)
      }
      for (following, c) in costs.sorted(by: { $0.key && !$1.key }) {
        let name = following ? "following" : "not_following"
        ctx.metric("sidebar_follow.resize_step_ms.\(name)", c.ms, unit: "ms")
        ctx.metric("sidebar_follow.layout_passes.\(name)", Double(c.layouts), unit: "count")
        ctx.log("\(name): \(String(format: "%.2f", c.ms)) ms a step, \(c.layouts) layout passes, \(c.follows) follow scrolls in 40 steps")
      }
      if !off, let on = costs[true], let none = costs[false] {
        ctx.expect(on.follows > 0, "following scrolled as the list got shorter", "\(on.follows)")
        ctx.expect(on.layouts <= none.layouts, "following adds no layout pass", "\(on.layouts) against \(none.layouts)")
      }
    }

    s.test("sidebar geometry: workspace switches between a list scrolled far down and one at its top, one after another in a turn, leave the rows drawn as they read",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, _) = try await ctx.shell()
      await ctx.pinnedSectionOn()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      if app.layout.isSmallWindow { try ctx.skip("small window: the sidebar is forced floating") }
      let long = try await ctx.workspace(d, "Geometry long", tree: (1...40).map { ("l\($0)", []) })
      let short = try await ctx.workspace(d, "Geometry top", tree: [("first", (1...12).map { "k\($0)" })])
      let list = try ctx.unwrap(app.dragController.tabList, "tab list")
      let container = try ctx.unwrap(list.container, "list container")
      // Far down in the long one, the first page in front in the other.
      await d.e2eSelectWorkspace(id: long.ws)
      if let last = long.order.last { await d.e2eSelectTab(id: last) }
      try await Self.listAtRest(ctx, container, "the long one's last page in front")
      await d.e2eSelectWorkspace(id: short.ws)
      if let first = short.order.first { await d.e2eSelectTab(id: first) }
      try await Self.listAtRest(ctx, container, "the other one's first page in front")
      let longWS = try ctx.unwrap(UUID(uuidString: long.ws).flatMap { app.library.workspace(withID: $0) }, "long")
      let shortWS = try ctx.unwrap(UUID(uuidString: short.ws).flatMap { app.library.workspace(withID: $0) }, "short")
      // Through the app (each settled), then several in one turn as a quick run of swipes lands them.
      for (n, id) in [long.ws, short.ws, long.ws, short.ws].enumerated() {
        await d.e2eSelectWorkspace(id: id)
        try await Self.listAtRest(ctx, container, "switch \(n): the list at rest")
        ctx.expectEqual(Self.drawnMismatches(list), [], "switch \(n), settled")
      }
      for n in 0..<3 {
        list.setWorkspace(longWS)
        list.setWorkspace(shortWS)
        if n == 1 { list.container?.layoutSubtreeIfNeeded() }
        list.setWorkspace(longWS)
        list.setWorkspace(shortWS)
        try await Self.listAtRest(ctx, container, "four switches in a turn (\(n)): the list at rest")
        ctx.expectEqual(Self.drawnMismatches(list), [], "four switches in a turn (\(n)), on the one at its top")
        let offset = list.container?.scroll.contentView.bounds.minY ?? -1
        ctx.expect(offset < 0.5, "four switches in a turn (\(n)): the list at its top, its page in front in view there", "offset \(offset)")
      }
    }
  }

  /// Waits until the list is still: its rows' slides done, its offset and size steady.
  @MainActor static func listAtRest(_ ctx: E2EContext, _ container: TabListContainerView, _ what: String) async throws {
    try await ctx.waitUntilSteady(what, timeout: 3) {
      layersAtRest(in: container) ? NSRect(origin: container.scroll.contentView.bounds.origin, size: container.bounds.size) : nil
    }
  }

  /// The person's scroll over the list: a trackpad's, with its phases, up and back down (posted, so it goes where a
  /// person's does: the window, the event monitors, the scroll view under the pointer).
  @MainActor static func personScrolls(_ container: TabListContainerView, in window: NSWindow) async {
    let point = container.convert(NSPoint(x: container.bounds.midX, y: container.bounds.midY), to: nil)
    for (n, dy) in ([12, 12, -12, -12] as [CGFloat]).enumerated() {
      E2EInput.scroll(dy: dy, at: point, in: window, phase: n == 0 ? .began : .changed)
      await E2EInput.settle(0.02)
    }
    E2EInput.scroll(dy: 0, at: point, in: window, phase: .ended)
    await E2EInput.settle(0.2)
  }

  /// What the list draws against what it reads: offset in range, each row view at its rect with nothing left sliding, the
  /// stuck and pinned copies a fresh reading's, and the pages' mask under a stuck copy. Empty when it all matches.
  @MainActor static func drawnMismatches(_ list: TabListController) -> [String] {
    guard let container = list.container, let table = list.table else { return ["no list"] }
    var wrong: [String] = []
    let clip = container.scroll.contentView
    let room = max(0, table.frame.height - clip.bounds.height)
    if clip.bounds.minY < -0.5 || clip.bounds.minY > room + 0.5 {
      wrong.append("offset \(clip.bounds.minY) outside 0…\(room)")
    }
    table.enumerateAvailableRowViews { view, i in
      guard i >= 0 else { return }
      let r = table.rect(ofRow: i)
      let name = list.row(i, in: table)?.debugID.prefix(12) ?? "?"
      if abs(view.frame.minY - r.minY) > 0.5 || abs(view.frame.height - r.height) > 0.5 {
        wrong.append("row \(i) (\(name)) drawn at \(view.frame.minY)+\(view.frame.height), its rect \(r.minY)+\(r.height)")
      }
      // Drawn where its view is: no slide left on it, and its layer and its cell's where their views put them.
      func drawnOff(_ what: String, _ layer: CALayer?) {
        guard let layer else { return }
        if let keys = layer.animationKeys(), keys.contains(where: { $0.hasPrefix("dew.") }) {
          wrong.append("row \(i) (\(name)): \(what) still animating \(keys)")
        }
        if let shown = layer.presentation(), abs(shown.position.y - layer.position.y) > 0.5 {
          wrong.append("row \(i) (\(name)): \(what) drawn \(shown.position.y - layer.position.y) pt off its place")
        }
      }
      drawnOff("row", view.layer)
      if view.numberOfColumns > 0, let cell = view.view(atColumn: 0) as? NSView {
        drawnOff("cell", cell.layer)
        if abs(cell.frame.minY) > 0.5 { wrong.append("row \(i) (\(name)): cell at \(cell.frame.minY) in its row") }
      }
    }
    if !list.stickyMatchesFreshReading() { wrong.append("stuck or pinned copy not a fresh reading's (label \(container.main.label.map { "\($0.top)/\($0.height)" } ?? "nil"), pin \(container.sticky.map { "\($0.top)/\($0.height)" } ?? "nil"))") }
    wrong += list.rowsMismatchFreshReading()
    // (A list with no height shows nothing: its mask isn't read, as the self-check doesn't.)
    if let label = container.main.label, !container.scroll.isHidden, container.scroll.bounds.height >= 1 {
      let covered = max(0, label.top + label.height)
      guard let mask = container.scroll.layer?.mask as? CAGradientLayer else { return wrong + ["no mask under a stuck copy \(covered) pt tall"] }
      let height = container.scroll.bounds.height
      if abs(mask.frame.height - height) > 0.5 { wrong.append("mask \(mask.frame.height) pt tall, its view \(height)") }
      // The stops run from the view's top on screen: from y = 0 where the scroll view's layer is drawn flipped.
      if let layer = container.scroll.layer, (mask.startPoint.y < 0.5) != layer.contentsAreFlipped() {
        wrong.append("mask runs from the view's bottom (start \(mask.startPoint.y), layer flipped \(layer.contentsAreFlipped()))")
      }
      let colors = (mask.colors as? [CGColor]) ?? []
      let locations = (mask.locations ?? []).map { CGFloat(truncating: $0) * height }
      for y in stride(from: CGFloat(1), to: covered - 6, by: 4) {
        // The stops run from the view's top (`TabListContainerView.fade`).
        guard let i = locations.lastIndex(where: { $0 <= y }), i < colors.count else { continue }
        if colors[i].alpha > 0.01 { wrong.append("a page shows under the stuck copy at \(y) pt"); break }
      }
    }
    return wrong
  }
}
