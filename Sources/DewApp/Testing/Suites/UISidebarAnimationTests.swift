#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import QuartzCore
import DewCore

/// Sidebar rows and the hover-mode drop target animate on the render server (layer animations, not
/// frame-by-frame view changes). The tests are independent of machine load: they check the animations the app
/// scheduled (start offset / opacities, duration), sample the layers' presentation state over time (the row is always
/// drawn between its old and new places and moves monotonically toward the new one; the drop target's opacity rises /
/// falls monotonically) and wait a bounded time for the final state, which is also checked on the screen image.
extension UISuites {
  func addSidebarAnimationTests(_ s: E2ESuite) {
    s.test("sidebar: a reordered row slides from its old place to its new one", requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.lockedSectionOn()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try ctx.require(app.preferences.enableAnimations, "animations enabled")
      let list = try ctx.unwrap(app.dragController.tabList, "tab list")
      let t = try await ctx.workspace(d, "Slide", tree: [("a", []), ("b", []), ("c", []), ("d", []), ("e", [])])
      // The first row moves below the fourth (three rows down).
      let movedID = t.order[0], belowID = t.order[3]
      let moved = try ctx.unwrap(app.library.tab(withID: UUID(uuidString: movedID)!), "moved tab")
      let below = try ctx.unwrap(app.library.tab(withID: UUID(uuidString: belowID)!), "target tab")
      try await ctx.clickRow(d, w, movedID)
      try await ctx.waitUntil("moved tab active", timeout: 3) { d.e2eActiveTabID() == movedID }
      // The pointer leaves the list (a hovered row is tinted like a highlighted one).
      let content = try ctx.unwrap(w.contentView, "content view")
      await E2EInput.move(to: NSPoint(x: content.bounds.maxX - 40, y: content.bounds.midY), in: w)
      let old = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: movedID), "moved row")
      let target = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: belowID), "target row")
      let height = w.frame.height
      let x = old.minX + old.width * 0.6
      @MainActor func topY(_ r: NSRect) -> CGFloat { height - r.midY }
      // Reference colours once the list has settled (two identical captures).
      var active: E2ECapture.Pixel?, normal: E2ECapture.Pixel?, scale: CGFloat = 2
      let settled = await ctx.poll(timeout: 3, interval: 0.1) {
        guard let image = E2ECapture.windowImage(w) else { return false }
        scale = CGFloat(image.width) / w.frame.width
        let a = E2ECapture.pixel(image, atTopLeftPoint: CGPoint(x: x, y: topY(old)), scale: scale)
        let n = E2ECapture.pixel(image, atTopLeftPoint: CGPoint(x: x, y: topY(target)), scale: scale)
        defer { active = a; normal = n }
        guard let a, let n, let pa = active, let pn = normal else { return false }
        return a.close(to: pa, tolerance: 2) && n.close(to: pn, tolerance: 2) && !a.close(to: n, tolerance: 6)
      }
      if !E2ECapture.isAvailable { try ctx.skip("window capture unavailable") }
      try ctx.require(settled, "the highlighted row is distinguishable and stable", "\(String(describing: active)) vs \(String(describing: normal))")
      let activeColour = active!
      /// Top-left y of the highlighted row's centre in `image` (pixels matching the highlight colour), or nil.
      @MainActor func highlightCentre(_ image: CGImage) -> CGFloat? {
        var hits: [CGFloat] = []
        var y = topY(old) - 30
        while y < topY(target) + 160 {
          if let p = E2ECapture.pixel(image, atTopLeftPoint: CGPoint(x: x, y: y), scale: scale), p.close(to: activeColour, tolerance: 8) { hits.append(y) }
          y += 2
        }
        return hits.isEmpty ? nil : hits.reduce(0, +) / CGFloat(hits.count)
      }

      // Move the row through the normal use case; the list animates the change.
      app.actions.moveTab(moved, relativeTo: below, isAbove: false)
      try await ctx.waitUntil("list shows the new order", timeout: 3, poll: 0.002) {
        (d.e2eSidebarRowFrame(tabID: movedID)?.minY ?? .greatestFiniteMagnitude) < old.minY - 1
      }
      let now = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: movedID), "moved row after the move")
      let distance = topY(now) - topY(old)   // points downwards (top-left space)
      // 1. The slide the list scheduled: from the old place (table space is flipped: a row moving down starts above).
      let rowIndex = try ctx.unwrap(list.rowIndex(ofTab: moved.id), "moved row index")
      let rowID = try ctx.unwrap(list.row(at: rowIndex)?.id, "moved row id")
      let start = list.lastSlides[rowID]
      ctx.expect(start.map { abs($0 + distance) <= 1 } ?? false, "the row's slide starts at its old place",
                 "start offset \(String(describing: start)), expected \(-distance)")

      // 2. Presentation-layer samples until the slide ends: always between the old and new places, monotonic.
      let table = try ctx.unwrap(list.table, "table")
      let index = rowIndex
      // Samples start once the slide is committed to the render server (before that the presentation layer still
      // shows the row at rest), and end when it is back at rest.
      var offsets: [CGFloat] = []
      var committed = false
      let t0 = CACurrentMediaTime()
      while CACurrentMediaTime() - t0 < 1.5 {
        guard let layer = table.rowView(atRow: index, makeIfNecessary: false)?.layer else { break }
        let sliding = layer.animation(forKey: "dew.slide") != nil
        if let shown = layer.presentation() {
          let offset = shown.position.y - layer.position.y
          if offset != 0 { committed = true }
          if committed { offsets.append(offset) }
          if committed && offset == 0 && !sliding { break }
        }
        if !sliding && !committed && CACurrentMediaTime() - t0 > 0.5 { break }   // slide already over before the first sample
        await ctx.sleep(0.004)
      }
      if offsets.isEmpty { offsets = [0] }
      let within = offsets.allSatisfy { $0 >= -distance - 1 && $0 <= 1 }
      let monotonic = zip(offsets, offsets.dropFirst()).allSatisfy { abs($1) <= abs($0) + 0.5 }
      ctx.log("moved row: old y \(topY(old)), new \(topY(now)), scheduled start \(String(describing: start)); \(offsets.count) presentation samples: \(offsets.prefix(12).map { String(format: "%.0f", $0) }.joined(separator: " "))")
      ctx.expect(within, "the row is always drawn between its old and new places", "\(offsets)")
      ctx.expect(monotonic, "the row moves monotonically toward its new place", "\(offsets)")
      ctx.expect(offsets.last == 0, "the slide ends at the new place within 1.5 s", "\(String(describing: offsets.last))")
      ctx.metric("ui.slide_samples_in_flight", Double(offsets.filter { $0 != 0 }.count), unit: "count")

      // 3. On screen: the highlight settles at the new place (bounded wait; the capture reads what the window shows).
      var yAfter: CGFloat?
      let atNewPlace = await ctx.poll(timeout: 2, interval: 0.05) {
        guard let image = E2ECapture.windowImage(w) else { return false }
        yAfter = highlightCentre(image)
        return yAfter.map { abs($0 - topY(now)) <= 6 } ?? false
      }
      ctx.expect(atNewPlace, "on screen the row ends at its new place", "highlight centre \(String(describing: yAfter)), expected \(topY(now))")
    }

    // Runs what ⌘T and Esc run (the `newPage` command, Lazy Search's `clickOut(keyboardShortcut: true)`), not the keys:
    // it checks the rows, which need no key window, so it runs in background mode too.
    // The button stays where it is, the first row under the hairline, and the page comes and goes right under it.
    s.test("sidebar: ⌘T's New Page opens right under the New Page button, which stays in its place through Esc", requires: [.shellDriver, .fixtures]) { ctx in
      let (d, _) = try await ctx.shell()
      await ctx.lockedSectionOn()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try ctx.require(app.preferences.enableAnimations, "animations enabled")
      let c = try ctx.unwrap(E2EDrivers.commands, "command driver")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let list = try ctx.unwrap(app.dragController.tabList, "tab list")
      let t = try await ctx.workspace(d, "Swap", tree: [("a", []), ("b", []), ("c", [])])
      await d.e2eSelectTab(id: t.order[0])
      try await ctx.waitUntil("page active", timeout: 3) { d.e2eActiveTabID() == t.order[0] }
      /// Main's New Page row: its index in the list and its rect in its table.
      @MainActor func buttonRow() -> (id: SidebarRow.RowID, table: NSTableView, row: Int, rect: NSRect)? {
        guard let i = list.rows.firstIndex(where: { $0.id.kind == .create && $0.id.section == .main }),
              let (table, row) = list.place(ofRow: i) else { return nil }
        return (list.rows[i].id, table, row, table.rect(ofRow: row))
      }
      let before = try ctx.unwrap(buttonRow(), "New Page row")
      ctx.expectEqual(list.rows.prefix(1).map(\.debugID), ["actions"], "the hairline first at rest (no empty lock drop row)")
      ctx.expectEqual(before.row, 1, "then the New Page button")

      env.run(.newPage, keyboardShortcut: true)   // ⌘T
      try await ctx.waitUntil("Lazy Search open", timeout: 3) { c.e2eIsCommandBarOpen }
      let fresh = try ctx.unwrap(app.currentWorkspace?.primaryTabs.first(where: \.isFreshNewPage), "⌘T's New Page")
      try await ctx.waitUntil("New Page listed", timeout: 3) { list.rowIndex(ofTab: fresh.id) != nil }
      ctx.expectEqual(list.rowIndex(ofTab: fresh.id), before.row + 1, "⌘T's New Page is right under the New Page button")
      ctx.expectEqual(ctx.order(d, t.ws).first, fresh.id.uuidString, "first in the list")
      let during = try ctx.unwrap(buttonRow(), "New Page row with a fresh New Page")
      ctx.expect(during.row == before.row && abs(during.rect.minY - before.rect.minY) < 1, "the button stays in its place",
                 "row \(during.row), \(during.rect.minY) vs \(before.rect.minY)")

      // ⌘T's own slides end first (the pages went a row down).
      try await ctx.waitUntil("⌘T's rows at rest", timeout: 2) {
        list.tables.allSatisfy { table in
          (0..<table.numberOfRows).allSatisfy { table.rowView(atRow: $0, makeIfNecessary: false)?.layer?.animationKeys()?.isEmpty ?? true }
        }
      }
      env.modals.clickOut(keyboardShortcut: true)   // Esc
      try await ctx.waitUntil("New Page gone", timeout: 3, poll: 0.002) { list.rowIndex(ofTab: fresh.id) == nil }
      let after = try ctx.unwrap(buttonRow(), "New Page row after Esc")
      ctx.expect(abs(after.rect.minY - before.rect.minY) < 1, "the New Page button is still in its own place",
                 "\(after.rect.minY) vs \(before.rect.minY)")
      let drawn = await Self.sampleRow(after.table, row: after.row, rect: after.rect)
      ctx.expect(drawn.offPlace.isEmpty, "the button's row is never drawn off its place", "\(drawn.offPlace.prefix(8))")
      ctx.expectEqual(ctx.order(d, t.ws), t.order, "the pages as they were")
    }

    // Esc on ⌘T's New Page goes back to the page it was opened from, not to the page after the New
    // Page: that's the first page of Main, whichever page ⌘T was pressed on. Runs the commands, as the test above.
    s.test("sidebar: Esc on ⌘T's New Page goes back to the page that was shown", requires: [.shellDriver, .fixtures]) { ctx in
      let (d, _) = try await ctx.shell()
      await ctx.lockedSectionOn()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let c = try ctx.unwrap(E2EDrivers.commands, "command driver")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let t = try await ctx.workspace(d, "Back", tree: [("a", []), ("b", []), ("c", [])])
      for index in [1, 2] {
        await d.e2eSelectTab(id: t.order[index])
        try await ctx.waitUntil("page active", timeout: 3) { d.e2eActiveTabID() == t.order[index] }
        env.run(.newPage, keyboardShortcut: true)   // ⌘T
        try await ctx.waitUntil("Lazy Search open", timeout: 3) { c.e2eIsCommandBarOpen }
        try ctx.require(app.currentWorkspace?.primaryTab?.isFreshNewPage == true, "⌘T's New Page is shown")
        env.modals.clickOut(keyboardShortcut: true)   // Esc
        try await ctx.waitUntil("Lazy Search closed", timeout: 3) { !c.e2eIsCommandBarOpen }
        try await ctx.waitUntil("a page shown again", timeout: 3) { d.e2eActiveTabID() != nil && app.currentWorkspace?.primaryTab?.isFreshNewPage != true }
        ctx.expectEqual(d.e2eActiveTabID(), t.order[index], "back on the page ⌘T was pressed on, not the first page of Main")
        ctx.expectEqual(ctx.order(d, t.ws), t.order, "the pages as they were")
      }
    }

    // A Side New Page takes the right panel for the split screen: given up, the panel is as it was, here on
    // Downloads, then hidden. Runs the commands, as the tests above.
    s.test("split screen: Esc on a Side New Page puts the right panel back as it was", requires: [.shellDriver, .fixtures]) { ctx in
      let (d, _) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let c = try ctx.unwrap(E2EDrivers.commands, "command driver")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let t = try await ctx.workspace(d, "Panel back", tree: [("a", [])])
      await d.e2eSelectTab(id: t.order[0])
      let wasShowing = app.rightPanel.showing, wasView = app.rightPanel.sideViewType
      ctx.onCleanup { app.rightPanel.sideViewType = wasView; app.rightPanel.showing = wasShowing }
      for showing in [true, false] {
        app.rightPanel.sideViewType = .downloadManager
        app.rightPanel.showing = showing
        // The panel opens in two steps: its width, which `showing` reads, comes a moment later.
        try await ctx.waitUntil("the panel is \(showing ? "out on Downloads" : "hidden")", timeout: 3) {
          app.rightPanel.showing == showing && app.rightPanel.isShowingOrOpening == showing
        }
        env.run(.newPageInSide, keyboardShortcut: true)
        try await ctx.waitUntil("Lazy Search open on the Side New Page", timeout: 3) {
          c.e2eIsCommandBarOpen && app.rightPanel.showing && app.rightPanel.sideViewType == .sideWebView
        }
        env.modals.clickOut(keyboardShortcut: true)   // Esc
        try await ctx.waitUntil("Lazy Search closed and the panel \(showing ? "out on Downloads" : "hidden") again", timeout: 3) {
          !c.e2eIsCommandBarOpen && app.rightPanel.showing == showing && app.rightPanel.sideViewType == .downloadManager
        }
        ctx.expect(app.currentWorkspace?.secondaryTab == nil, "no Side page is left", "")
      }
    }

    // A page closed right under the button fades out, the pages under it sliding up into its place; the button stays.
    s.test("sidebar: closing the first page of Main fades it out, the next page sliding up under the New Page button", requires: [.shellDriver, .fixtures]) { ctx in
      let (d, _) = try await ctx.shell()
      await ctx.lockedSectionOn()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try ctx.require(app.preferences.enableAnimations, "animations enabled")
      let list = try ctx.unwrap(app.dragController.tabList, "tab list")
      _ = try await ctx.workspace(d, "Close first", tree: [("a", []), ("b", []), ("c", [])])
      let button = try ctx.unwrap(list.rows.firstIndex { $0.id.kind == .create && $0.id.section == .main }, "New Page row")
      let first = try ctx.unwrap(list.row(at: button + 1)?.tab, "Main's first page")
      try ctx.require(!first.isNewPage, "the first page is a web page")
      let next = try ctx.unwrap(list.row(at: button + 2)?.tab, "the page under it")
      await d.e2eSelectTab(id: next.id.uuidString)
      try await ctx.waitUntil("rows at rest", timeout: 2) {
        list.tables.allSatisfy { table in
          (0..<table.numberOfRows).allSatisfy { table.rowView(atRow: $0, makeIfNecessary: false)?.layer?.animationKeys()?.isEmpty ?? true }
        }
      }
      let (buttonTable, buttonRow) = try ctx.unwrap(list.place(ofRow: button), "the button's table")
      let buttonRect = buttonTable.rect(ofRow: buttonRow)
      app.actions.removeTab(first)   // its row's close button
      try await ctx.waitUntil("page gone", timeout: 3, poll: 0.002) { list.rowIndex(ofTab: first.id) == nil }
      let i = try ctx.unwrap(list.rowIndex(ofTab: next.id), "the next page's row after")
      let (table, row) = try ctx.unwrap(list.place(ofRow: i), "its table")
      ctx.expectEqual(i, button + 1, "the next page is right under the button now")
      let drawn = await Self.sampleRow(table, row: row, rect: table.rect(ofRow: row))
      ctx.expect(!drawn.offPlace.isEmpty, "the next page's row slides up into the page's place", "\(drawn.offPlace.prefix(8))")
      ctx.expect(drawn.overlapping > 1, "the page's row fades out there", "\(drawn.overlapping) row views there")
      ctx.expect(abs(buttonTable.rect(ofRow: buttonRow).minY - buttonRect.minY) < 1, "the button stays in its place")
    }

    s.test("drag: the split-screen drop target fades in over the main card and fades out after the drop", requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.lockedSectionOn()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try ctx.require(!app.rightPanel.showing, "split screen closed (hover mode)")
      let t = try await ctx.workspace(d, "Hover", tree: [("a", []), ("b", []), ("c", [])])
      try await ctx.clickRow(d, w, t.order[0])
      try await ctx.waitUntil("page shown", timeout: 5) { ctx.isDisplayed(d, w, t.order[0]) }
      // A stable pre-paint cover is not evidence that Chromium's page has painted.
      _ = try await ctx.readyBrowser(d, w, t.order[0])
      let src = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: t.order[1]), "row")
      let height = w.frame.height
      // Where the drop target will be (the side area over the main card): sample a point in the main card's right part.
      let content = try ctx.unwrap(w.contentView, "content view")
      /// The drop target's content (its own hosting view), wherever it is in the window.
      @MainActor func dropTargetView() -> NSView? {
        var stack: [NSView] = [content]
        while let v = stack.popLast() {
          if String(describing: type(of: v)) == "PassiveHostingView" { return v }
          stack.append(contentsOf: v.subviews)
        }
        return nil
      }
      try ctx.require(dropTargetView() == nil, "no drop target before the drag")
      // The page and window colours have settled: two identical captures at the sample point.
      var point: CGPoint?, reference: E2ECapture.Pixel?, scale: CGFloat = 2
      let bounds = content.bounds
      point = CGPoint(x: bounds.maxX - 150, y: bounds.height * 0.3)
      let stable = await ctx.poll(timeout: 5, interval: 0.15) {
        guard let image = E2ECapture.windowImage(w), let point else { return false }
        scale = CGFloat(image.width) / w.frame.width
        let p = E2ECapture.pixel(image, atTopLeftPoint: point, scale: scale)
        defer { reference = p }
        guard let p, let previous = reference else { return false }
        return p.close(to: previous, tolerance: 2)
      }
      if !E2ECapture.isAvailable { try ctx.skip("window capture unavailable") }
      try ctx.require(stable, "the window is settled before the drag")
      let before = reference!
      let fadesBefore = FadingDropTargetView.fadeCount

      let g = await E2EDragGesture.begin(at: NSPoint(x: src.minX + src.width * 0.3, y: src.midY), in: w)
      await g.move(to: NSPoint(x: g.position.x + 12, y: g.position.y - 14), duration: 0.06)
      try await ctx.waitUntil("drag started", timeout: 3) { d.e2eDragProjection() != nil }
      try await ctx.waitUntil("drop target shown", timeout: 3, poll: 0.005) { dropTargetView() != nil }
      let frame = try ctx.unwrap(d.e2eSplitDropTargetFrame(), "drop target frame")
      ctx.expect(frame.contains(NSPoint(x: point!.x, y: height - point!.y)), "the sample point is inside the drop target", "\(frame)")
      // Fade in: scheduled 0 → 1 over 0.2 s; presentation opacity rises monotonically to 1.
      // Two drop areas fade in together: Side Page and Attach to over the main page.
      let fadeIn = FadingDropTargetView.fadeCount == fadesBefore + 2 ? FadingDropTargetView.lastFade : nil
      ctx.expect(fadeIn.map { $0.from == 0 && $0.to == 1 && abs($0.duration - Motion.duration(0.2)) < 0.001 } ?? false, "a 0.2 s fade-in (at the app's length) was scheduled", "\(String(describing: fadeIn))")
      var rising: [Float] = []
      let tIn = CACurrentMediaTime()
      while CACurrentMediaTime() - tIn < 2, let layer = dropTargetView()?.layer {
        rising.append(layer.presentation()?.opacity ?? layer.opacity)
        if rising.last! >= 1 { break }
        await ctx.sleep(0.01)
      }
      ctx.expect(zip(rising, rising.dropFirst()).allSatisfy { $1 >= $0 - 0.01 } && rising.last == 1, "the drop target fades in monotonically to full opacity",
                 "\(rising.map { String(format: "%.2f", $0) })")
      var shownPixel: E2ECapture.Pixel?
      let drawn = await ctx.poll(timeout: 2, interval: 0.05) {
        guard let image = E2ECapture.windowImage(w) else { return false }
        shownPixel = E2ECapture.pixel(image, atTopLeftPoint: point!, scale: scale)
        return shownPixel.map { !$0.close(to: before, tolerance: 4) } ?? false
      }
      if let image = E2ECapture.windowImage(w) { ctx.attach(E2ECapture.pngData(image) ?? Data(), name: "hover-drop-target.png") }
      ctx.expect(drawn, "on screen the drop target covers the main card during the drag", "before \(before), during \(String(describing: shownPixel))")

      let fadesBeforeDrop = FadingDropTargetView.fadeCount
      await g.release()
      try await ctx.waitUntil("drag ended", timeout: 3) { d.e2eDragProjection() == nil }
      // Fade out: scheduled 1 → 0 over 0.2 s; presentation opacity falls monotonically; then the view is removed.
      var falling: [Float] = []
      let tOut = CACurrentMediaTime()
      while CACurrentMediaTime() - tOut < 3 {
        guard let layer = dropTargetView()?.layer else { break }
        falling.append(layer.presentation()?.opacity ?? layer.opacity)
        await ctx.sleep(0.01)
      }
      let fadeOut = FadingDropTargetView.fadeCount == fadesBeforeDrop + 2 ? FadingDropTargetView.lastFade : nil
      ctx.expect(fadeOut.map { $0.from == 1 && $0.to == 0 && abs($0.duration - Motion.duration(0.2)) < 0.001 } ?? false, "a 0.2 s fade-out (at the app's length) was scheduled", "\(String(describing: fadeOut))")
      ctx.expect(zip(falling, falling.dropFirst()).allSatisfy { $1 <= $0 + 0.01 }, "the drop target fades out monotonically",
                 "\(falling.map { String(format: "%.2f", $0) })")
      ctx.expect(dropTargetView() == nil, "the faded-out drop target was removed from the window within 3 s")
      var afterPixel: E2ECapture.Pixel?
      let gone = await ctx.poll(timeout: 2, interval: 0.05) {
        guard let image = E2ECapture.windowImage(w) else { return false }
        afterPixel = E2ECapture.pixel(image, atTopLeftPoint: point!, scale: scale)
        return afterPixel.map { $0.close(to: before, tolerance: 6) } ?? false
      }
      ctx.log("drop target \(frame): before \(before), during \(String(describing: shownPixel)), after \(String(describing: afterPixel)); fade-in samples \(rising.count), fade-out samples \(falling.count)")
      ctx.expect(gone, "on screen the main card is uncovered after the drop", "before \(before), after \(String(describing: afterPixel))")
    }
  }

  /// How a row was drawn for 0.3 s after a row change: the offsets of its presentation layer from its place, the most
  /// row views drawn over its place at once (a fading row lingers there), and whether it faded in. Sampled from the
  /// change's commit on: until then a presentation layer is the last frame committed, which never reaches the screen.
  @MainActor
  static func sampleRow(_ table: NSTableView, row: Int, rect: NSRect) async -> (offPlace: [CGFloat], overlapping: Int, fadedIn: Bool) {
    CATransaction.flush()
    var offPlace: [CGFloat] = [], overlapping = 0, fadedIn = false
    let t0 = CACurrentMediaTime()
    while CACurrentMediaTime() - t0 < 0.3 {
      if let layer = table.rowView(atRow: row, makeIfNecessary: false)?.layer, let shown = layer.presentation() {
        if abs(shown.position.y - layer.position.y) > 0.5 { offPlace.append(shown.position.y - layer.position.y) }
        if shown.opacity < 0.99 || layer.animation(forKey: "dew.fade") != nil { fadedIn = true }
      }
      let probe = rect.insetBy(dx: 0, dy: 2)
      let views = table.subviews.filter { $0 is NSTableRowView && !$0.isHidden && $0.frame.intersects(probe) }
      let ghosts = (table.layer?.sublayers ?? []).filter { $0.animation(forKey: "dew.fadeOut") != nil && $0.frame.intersects(probe) }
      overlapping = max(overlapping, views.count + ghosts.count)
      try? await Task.sleep(nanoseconds: 4_000_000)
    }
    return (offPlace, overlapping, fadedIn)
  }
}
