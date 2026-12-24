#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import ApplicationServices
import DewCore

private final class Box {
  var pre: TimeInterval?
  var closedAtPre = false
  var commitEnd: TimeInterval?
  var rows = (n: 0, ms: 0.0), roots = (n: 0, ms: 0.0)
}

private struct Close { var old: Bool; var commitEnd: Double; var rows: Int; var rowMs: Double; var roots: Int; var rootMs: Double; var frame: Double? }

/// ⌘T's bar closed with nothing typed (Esc): the New Page goes, the page ⌘T was pressed on shows again.
extension CommandTrackSuites {
  static func commandBarCloseTests(_ s: E2ESuite) {
    let req: Set<E2ERequirement> = [.shellDriver, .commandDriver, .fixtures, .realEngine, .captures]

    // Showing another page changes the workspace's main page. Every sidebar row asked "am I the main page?", so each
    // closing of ⌘T's bar drew and laid out every row the list holds, for the two rows whose highlight changes. Both
    // ways in one app (`BrowserTab.readsPaneSlotsEachTime`, `DEW_COMMAND_CLOSE_OLD=1`), interleaved, by Esc: the
    // rows laid out in the commit that shows the closing, the root's layouts, key → that commit's end, the first
    // window frame that changed (the whole window's mean moved ≥ 0.5 of 255: the dim going); and the window still, bar
    // up and closed, the same both ways (< 1 % of pixels). The app's accessibility tree is read before each close, as an
    // assistive app on the person's Mac does (with one, every row drawn again also lays out again).
    s.test("command bar: ⌘T's bar closing lays out only the rows whose page changed (DEW_COMMAND_CLOSE_OLD both ways)",
           timeout: 240, requires: req) { ctx in
      let (d, w, _) = try await ctx.commandTrackShell()
      let c = try ctx.unwrap(E2EDrivers.commands, "command driver")
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let shipped = BrowserTab.readsPaneSlotsEachTime
      ctx.onCleanup { BrowserTab.readsPaneSlotsEachTime = shipped }
      let names = (0..<24).map { "p\($0)" }
      let t = try await ctx.workspace(d, "Close rows", tree: names.map { ($0, []) },
                                      urls: try names.map { try ctx.fixture($0 == "p0" ? "/perf/shell-static.html" : "/tab", ["n": $0]) })
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: t.ws) }
      // Another workspace to go to and back when the arm changes (below).
      let away = try await ctx.workspace(d, "Close away", tree: [("a0", [])], urls: [try ctx.fixture("/tab", ["n": "a0"])])
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: away.ws) }
      let p0 = try ctx.unwrap(t.byName["p0"], "the first page")
      await d.e2eSelectTab(id: p0)
      try await ctx.waitUntil("the first page shows", timeout: 10) { ctx.isDisplayed(d, w, p0) }
      let ws = try ctx.unwrap(app.currentWorkspace, "the workspace")
      for fresh in ws.tabs where fresh.isFreshNewPage { app.actions.removeTab(fresh, userInitiated: false, canUndo: false) }
      let pages = ws.tabs.count
      let content = try ctx.unwrap(w.contentView, "content view")
      let whole = content.convert(content.bounds, to: nil)
      try await UISuites().windowAtRest(ctx, "initial page and sidebar settled", in: w)

      var closes: [Close] = []
      var stills: [Bool: (open: E2ERegion, closed: E2ERegion)] = [:]
      @MainActor func region(_ name: String) throws -> E2ERegion {
        let image = try ctx.unwrap(ctx.capture(w, name), "\(name): window capture")
        return try ctx.unwrap(E2ERegion(image, whole, windowHeight: w.frame.height, scale: CGFloat(image.width) / w.frame.width), "\(name): region")
      }
      // Keys posted through the event queue, held 30 ms (a press and release at the same instant can be dropped).
      @MainActor func press(_ events: [NSEvent]) async {
        for (i, e) in events.enumerated() {
          E2EInput.dispatch(e, via: .post)
          if e.type == .keyDown && i + 1 < events.count { await ctx.sleep(0.03) }   // intentional 30 ms key hold so press/release aren't coalesced
        }
      }
      // A first round to settle, then 3 each way: what's checked is a count of row layouts (the same every closing),
      // not a time; the times are logged for comparisons (from a run with the app in front: background mode adds its
      // own time to window changes).
      for round in 0..<4 {
        for old in round % 2 == 0 ? [false, true] : [true, false] {
          let arm = old ? "old" : "new"
          if BrowserTab.readsPaneSlotsEachTime != old {
            BrowserTab.readsPaneSlotsEachTime = old
            // A row keeps the reads of its last body: away to another workspace and back, so every row is made again
            // with this arm's reads (otherwise the rows keep the other arm's).
            await d.e2eSelectWorkspace(id: away.ws)
            try await ctx.waitUntil("\(arm): away", timeout: 5) { app.currentWorkspace?.id.uuidString == away.ws }
            try await UISuites().windowAtRest(ctx, "\(arm): away workspace settled", in: w)
            await d.e2eSelectWorkspace(id: t.ws)
            try await ctx.waitUntil("\(arm): back on the first page", timeout: 5) { app.currentWorkspace === ws && ctx.isDisplayed(d, w, p0) }
            try await UISuites().windowAtRest(ctx, "\(arm): back workspace settled", in: w)
          }
          await press(Self.keyEvents("t", modifiers: .command, in: w))
          try await ctx.waitUntil("\(arm): ⌘T's bar and its New Page", timeout: 3) {
            c.e2eIsCommandBarOpen && ws.primaryTab?.isFreshNewPage == true && ws.tabs.count == pages + 1
          }
          try await UISuites().windowAtRest(ctx, "\(arm): ⌘T bar settled", in: w)
          let axElements = Self.readAccessibilityTree()
          try await UISuites().windowAtRest(ctx, "\(arm): window settled after AX read", in: w)
          var openStill: E2ERegion?
          if round == 1 { openStill = try region("close-rows-\(arm)-bar-up") }

          let box = Box()
          // No layout left over from the bar opening, or it counts as the close's.
          try await ctx.waitUntilSteady("\(arm): no layouts left", interval: 0.1) { [SidebarCellCounters.layouts, SidebarCellCounters.rootLayouts] }
          let base = (rows: SidebarCellCounters.layouts, rowMs: SidebarCellCounters.layoutMs,
                      roots: SidebarCellCounters.rootLayouts, rootMs: SidebarCellCounters.rootLayoutMs)
          let activities = CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue
          let observers = [
            CFRunLoopObserverCreateWithHandler(nil, activities, true, 1_999_000) { _, _ in
              MainActor.assumeIsolated {
                guard box.commitEnd == nil else { return }
                box.pre = ProcessInfo.processInfo.systemUptime
                box.closedAtPre = !c.e2eIsCommandBarOpen
              }
            }!,
            CFRunLoopObserverCreateWithHandler(nil, activities, true, 2_000_100) { _, _ in
              MainActor.assumeIsolated {
                guard box.commitEnd == nil, box.closedAtPre else { return }
                box.commitEnd = ProcessInfo.processInfo.systemUptime
                box.rows = (SidebarCellCounters.layouts - base.rows, SidebarCellCounters.layoutMs - base.rowMs)
                box.roots = (SidebarCellCounters.rootLayouts - base.roots, SidebarCellCounters.rootLayoutMs - base.rootMs)
              }
            }!,
          ]
          let sampler = E2EScreenSampler(window: w, rect: whole)
          try await ctx.firstCapture(sampler, settle: 0.15)
          for o in observers { CFRunLoopAddObserver(CFRunLoopGetMain(), o, .commonModes) }
          let t0 = ProcessInfo.processInfo.systemUptime
          await press(Self.keyEvents(.escape, in: w))
          let closed = await ctx.poll(timeout: 3) { !c.e2eIsCommandBarOpen && ctx.isDisplayed(d, w, p0) && ws.tabs.count == pages }
          if !closed {
            ctx.log("\(arm) Esc #\(round): bar open \(c.e2eIsCommandBarOpen), page shown \(ctx.isDisplayed(d, w, p0)), pages \(ws.tabs.count) of \(pages), "
              + "main page a New Page \(ws.primaryTab?.isFreshNewPage == true), first responder \(w.firstResponder.map { String(describing: type(of: $0)) } ?? "none")")
            ctx.capture(w, "close-rows-\(arm)-\(round)-not-closed")
          }
          try ctx.require(closed, "\(arm): Esc closed the bar, the New Page gone, the page back")
          try await ctx.waitUntil("\(arm): closing commit recorded", timeout: 3) { box.commitEnd != nil }
          try await UISuites().windowAtRest(ctx, "\(arm): window settled after close", in: w)
          for o in observers { CFRunLoopObserverInvalidate(o) }
          let frames = sampler?.stop() ?? []
          var first: Double?
          if let before = frames.last(where: { $0.time < t0 }) {
            first = frames.first { $0.time >= t0 && $0.distance(to: before) >= 0.5 }.map { ($0.time - t0) * 1000 }
          }
          let end = try ctx.unwrap(box.commitEnd, "\(arm): the commit that shows the closing")
          if round > 0 {
            closes.append(Close(old: old, commitEnd: (end - t0) * 1000, rows: box.rows.n, rowMs: box.rows.ms,
                                roots: box.roots.n, rootMs: box.roots.ms, frame: first))
          }
          ctx.log(String(format: "close %@ Esc #%d: commit end %.1f ms, rows %d / %.1f ms, roots %d / %.1f ms, first frame %@ (AX tree %d)",
                         arm, round, (end - t0) * 1000, box.rows.n, box.rows.ms, box.roots.n, box.roots.ms,
                         first.map { String(format: "%.1f ms", $0) } ?? "-", axElements))
          if let openStill {
            let closedStill = try region("close-rows-\(arm)-closed")
            stills[old] = (openStill, closedStill)
          }
        }
      }

      func median(_ xs: [Double]) -> Double {
        let s = xs.sorted()
        guard !s.isEmpty else { return .nan }
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
      }
      var rowsBy: [Bool: Double] = [:]
      for old in [false, true] {
        let cs = closes.filter { $0.old == old }
        let arm = old ? "old" : "new"
        let m = (end: median(cs.map(\.commitEnd)), rows: median(cs.map { Double($0.rows) }), rowMs: median(cs.map(\.rowMs)),
                 roots: median(cs.map { Double($0.roots) }), rootMs: median(cs.map(\.rootMs)), frame: median(cs.compactMap(\.frame)))
        rowsBy[old] = m.rows
        ctx.log(String(format: "%@ (n %d): key → commit end %.1f ms, rows %.0f / %.1f ms, roots %.0f / %.1f ms, first frame %.1f ms",
                       arm, cs.count, m.end, m.rows, m.rowMs, m.roots, m.rootMs, m.frame))
        ctx.metric("cmdt_close.\(arm).commit_end", m.end)
        ctx.metric("cmdt_close.\(arm).row_layouts", m.rows, unit: "count")
        ctx.metric("cmdt_close.\(arm).row_layout_ms", m.rowMs)
        ctx.metric("cmdt_close.\(arm).root_layout_ms", m.rootMs)
        ctx.metric("cmdt_close.\(arm).first_frame", m.frame)
      }
      let new = rowsBy[false] ?? .nan, old = rowsBy[true] ?? .nan
      ctx.expect(new <= 6, "the closing lays out only the rows whose page changed", "median \(new) row layouts")
      if Self.closeOldArmLaysOutEveryRow {
        ctx.expect(old >= new + 6, "every row in view laid out before (DEW_COMMAND_CLOSE_OLD=1)", "old \(old), new \(new)")
      } else {
        // The app's rows read their own page's facts (value-compared), so even the old arm lays out only the changed
        // rows: nothing to compare against there (KeyboardTypingSuites).
        ctx.log("old arm not compared in this renderer (its rows never laid out every row): old \(old), new \(new)")
      }
      if let a = stills[false], let b = stills[true] {
        let open = a.open.fractionDiffering(from: b.open, by: 8), closed = a.closed.fractionDiffering(from: b.closed, by: 8)
        ctx.log(String(format: "stills new vs old: bar up %.3f %%, closed %.3f %%", open * 100, closed * 100))
        ctx.expect(open < 0.01 && closed < 0.01, "the window looks the same both ways, bar up and closed",
                   String(format: "%.2f %% / %.2f %%", open * 100, closed * 100))
      } else {
        ctx.expect(false, "stills taken both ways")
      }
    }
  }

  /// The app's whole accessibility tree, read in-process as an assistive app reads it (role, identifier, frame, title,
  /// children); the element count.
  @MainActor static func readAccessibilityTree() -> Int {
    var n = 0
    func walk(_ e: AXUIElement, _ depth: Int) {
      n += 1
      guard depth < 60, n < 30000 else { return }
      var v: CFTypeRef?
      for a in [kAXRoleAttribute, kAXIdentifierAttribute as String, "AXFrame", kAXTitleAttribute as String] {
        _ = AXUIElementCopyAttributeValue(e, a as CFString, &v)
      }
      guard AXUIElementCopyAttributeValue(e, kAXChildrenAttribute as CFString, &v) == .success, let kids = v as? [AXUIElement] else { return }
      for k in kids { walk(k, depth + 1) }
    }
    walk(AXUIElementCreateApplication(getpid()), 0)
    return n
  }
}
