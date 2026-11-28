#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// UI performance + drag-correctness harness (`--ui-perf=<out.json>`, use with `--ui-demo-tabs=490`).
///
/// Measures on the main thread, through the real code paths:
/// - `rowsBuild`: `SidebarRowsBuilder` over the current workspace (no drag / with a drag session),
/// - `dragFrame`: one synthetic `leftMouseDragged` through `DragController` + the resulting row rebuild/animation +
///   layout + display, over 200 rows (the table is scrolled along, like a wheel scroll during a drag),
/// - `scrollStep`: one 40 pt scroll step + layout + display across the whole list,
/// - `hoverSample`: one row-hover pointer sample over the visible rows (and a move inside a row),
/// - `tabSwitch`: `BrowserActions.goToTab` + immediate display refresh + engine activation,
/// and verifies drag outcomes (reorder + indent) driven by synthetic events.
@MainActor
enum UIPerf {
  static func run(app: AppState, window: NSWindow, out: URL) async {
    var report: [String: Any] = [:]
    guard let ws = app.currentWorkspace, let tabList = app.dragController.tabList, let table = tabList.table else {
      write(["error": "no workspace/table"], to: out); return
    }
    report["tabCount"] = ws.tabs.count
    report["parents"] = ws.tabs.filter { !$0.childTabs.isEmpty }.count
    report["rows"] = tabList.rows.count
    #if DEBUG
    report["build"] = "Debug"
    #else
    report["build"] = "Release"
    #endif
    // The sidebar draws some things differently in a light and a dark window (the selected page's emboss).
    report["appearance"] = window.effectiveAppearance.isDark ? "dark" : "light"
    // UI anchors' cost (on unless `--ui-anchors=off`): how many probe views, the footprint, and the time from launch to
    // here (the window up with every row built), against a run with them off.
    report["uiAnchors"] = UIAnchors.enabled
    report["uiAnchorViewsAtStart"] = UIAnchors.registeredCount
    report["footprintMBAtStart"] = footprintMB()
    report["launchToPerfStartMs"] = launchToNowMs()

    // 1. Row build
    var build: [Double] = []
    for _ in 0..<60 {
      let t = CACurrentMediaTime()
      _ = SidebarRowsBuilder.rows(for: ws, drag: nil)
      build.append((CACurrentMediaTime() - t) * 1000)
    }
    report["rowsBuildMs"] = stats(build)

    // 2. Drag frames over 200 rows
    let dragged = ws.primaryTabs[min(3, ws.primaryTabs.count - 1)]
    app.dragController.recordTimings = true
    tabList.recordTimings = true
    tabList.resetTimings()
    app.dragController.beginTabDrag(dragged)
    let layouts0 = SidebarCellCounters.layouts, configures0 = SidebarCellCounters.configures
    var frames: [Double] = []
    var handles: [Double] = []
    var distinctPerFrame: [Double] = []
    var visibleRows: [Double] = []
    let targets = Array(ws.primaryTabs.filter { $0 !== dragged && !$0.isSubTab }.prefix(200))
    for (i, target) in targets.enumerated() {
      guard let rowIndex = tabList.rows.firstIndex(where: { $0.tab === target }) else { continue }
      table.scrollRowToVisible(rowIndex)
      let rect = table.rect(ofRow: rowIndex)
      let local = NSPoint(x: rect.minX + rect.width * (i % 2 == 0 ? 0.3 : 0.7), y: rect.minY + rect.height * 0.75)
      let inWindow = table.convert(local, to: nil)
      guard let e = NSEvent.mouseEvent(with: .leftMouseDragged, location: inWindow, modifierFlags: [], timestamp: 0,
                                       windowNumber: window.windowNumber, context: nil, eventNumber: i + 10, clickCount: 1, pressure: 1) else { continue }
      SidebarCellCounters.distinct = []
      let t = CACurrentMediaTime()
      let h = CACurrentMediaTime()
      app.dragController.handleDragged(e)
      handles.append((CACurrentMediaTime() - h) * 1000)
      tabList.flushPendingRebuild()
      window.contentView?.layoutSubtreeIfNeeded()
      window.displayIfNeeded()
      frames.append((CACurrentMediaTime() - t) * 1000)
      distinctPerFrame.append(Double(SidebarCellCounters.distinct?.count ?? 0))
      visibleRows.append(Double(table.rows(in: table.visibleRect).length))
      if i % 20 == 0 { try? await Task.sleep(for: .milliseconds(1)) }
    }
    SidebarCellCounters.distinct = nil
    report["dragDistinctCellsLaidOutPerFrame"] = stats(distinctPerFrame)
    report["dragVisibleRows"] = stats(visibleRows)
    report["dragCellLayoutsPerFrame"] = Double(SidebarCellCounters.layouts - layouts0) / Double(max(1, frames.count))
    report["dragCellConfiguresPerFrame"] = Double(SidebarCellCounters.configures - configures0) / Double(max(1, frames.count))
    // 2b. Drag moves within the visible rows only (no scrolling): the per-mouse-move cost a user actually sees.
    var localFrames: [Double] = []
    var localDistinct: [Double] = []
    let visible = table.rows(in: table.visibleRect)
    let localTargets = (visible.location..<(visible.location + visible.length)).compactMap { tabList.rows[safe: $0]?.tab }
      .filter { $0 !== dragged && !$0.isSubTab }
    for i in 0..<min(120, localTargets.count * 4) {
      let target = localTargets[(i / 2) % localTargets.count]
      guard let rowIndex = tabList.rows.firstIndex(where: { $0.tab === target }) else { continue }
      let rect = table.rect(ofRow: rowIndex)
      let local = NSPoint(x: rect.minX + rect.width * 0.3, y: rect.minY + rect.height * (i % 2 == 0 ? 0.25 : 0.75))
      let inWindow = table.convert(local, to: nil)
      guard let e = NSEvent.mouseEvent(with: .leftMouseDragged, location: inWindow, modifierFlags: [], timestamp: 0,
                                       windowNumber: window.windowNumber, context: nil, eventNumber: 1000 + i, clickCount: 1, pressure: 1) else { continue }
      SidebarCellCounters.distinct = []
      let t = CACurrentMediaTime()
      app.dragController.handleDragged(e)
      tabList.flushPendingRebuild()
      window.contentView?.layoutSubtreeIfNeeded()
      window.displayIfNeeded()
      localFrames.append((CACurrentMediaTime() - t) * 1000)
      localDistinct.append(Double(SidebarCellCounters.distinct?.count ?? 0))
      if i % 20 == 0 { try? await Task.sleep(for: .milliseconds(1)) }
    }
    SidebarCellCounters.distinct = nil
    report["dragLocalFrameMs"] = stats(localFrames)
    report["dragLocalDistinctCellsLaidOutPerFrame"] = stats(localDistinct)
    app.dragController.finish()
    report["dragEventHandleMs"] = stats(handles)
    report["dragFrameMs"] = stats(frames)
    report["dragRowRebuildMs"] = stats(tabList.rebuildDurations)
    app.dragController.recordTimings = false
    tabList.recordTimings = false

    // 2c. Drag start and drop (the other places a drag can stall): begin → first frame, and mouse-up on a row →
    // model mutation + rows rebuild + layout + display. Top-level childless rows swap places within the visible range.
    var starts: [Double] = []
    var drops: [Double] = []
    table.scrollRowToVisible(0)
    window.contentView?.layoutSubtreeIfNeeded()
    for i in 0..<16 {
      let visibleRange = table.rows(in: table.visibleRect)
      let candidates = (visibleRange.location..<(visibleRange.location + visibleRange.length)).compactMap { tabList.rows[safe: $0]?.tab }
        .filter { $0.childTabs.isEmpty }
      guard candidates.count > 4 else { break }
      let mover = candidates[i % 2 == 0 ? 1 : 3], anchor = candidates[i % 2 == 0 ? 3 : 1]
      var t = CACurrentMediaTime()
      app.dragController.beginTabDrag(mover)
      tabList.flushPendingRebuild()
      window.contentView?.layoutSubtreeIfNeeded()
      window.displayIfNeeded()
      starts.append((CACurrentMediaTime() - t) * 1000)
      guard let rowIndex = tabList.rows.firstIndex(where: { $0.tab === anchor }) else { app.dragController.finish(); continue }
      let rect = table.rect(ofRow: rowIndex)
      let p = table.convert(NSPoint(x: rect.minX + rect.width * 0.3, y: rect.minY + rect.height * 0.75), to: nil)
      if let e = NSEvent.mouseEvent(with: .leftMouseDragged, location: p, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                    context: nil, eventNumber: 5000 + i, clickCount: 1, pressure: 1) {
        app.dragController.handleDragged(e)
        tabList.flushPendingRebuild()
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
      }
      guard let up = NSEvent.mouseEvent(with: .leftMouseUp, location: p, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                        context: nil, eventNumber: 6000 + i, clickCount: 1, pressure: 1) else { continue }
      t = CACurrentMediaTime()
      app.dragController.handleMouseUp(up)
      tabList.flushPendingRebuild()
      window.contentView?.layoutSubtreeIfNeeded()
      window.displayIfNeeded()
      drops.append((CACurrentMediaTime() - t) * 1000)
      try? await Task.sleep(for: .milliseconds(30))
    }
    report["dragStartMs"] = stats(starts)
    report["dropMs"] = stats(drops)

    // 3. Scroll steps
    var scroll: [Double] = []
    let scrollLayouts0 = SidebarCellCounters.layouts
    if let clip = table.enclosingScrollView?.contentView {
      let maxY = max(0, table.bounds.height - clip.bounds.height)
      var y: CGFloat = 0
      while y <= maxY {
        let t = CACurrentMediaTime()
        clip.scroll(to: NSPoint(x: 0, y: y))
        table.enclosingScrollView?.reflectScrolledClipView(clip)
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        scroll.append((CACurrentMediaTime() - t) * 1000)
        y += 40
      }
      clip.scroll(to: .zero)
    }
    report["scrollStepMs"] = stats(scroll)
    report["scrollCellLayoutsPerStep"] = Double(SidebarCellCounters.layouts - scrollLayouts0) / Double(max(1, scroll.count))

    // 3b. Row hover: one pointer sample (`TabListController.hoverTarget`: the row under it, its pill zone, the checks that
    // nothing covers it) over the visible rows' pills and the gaps between them, and a move inside a row (which reuses
    // the cover check). The window has to be in front: another app's window over the list is no hover (a run started
    // from a shell can be behind it).
    for _ in 0..<6 where !(NSApp.isActive && window.isKeyWindow) {
      NSApp.activate()
      if !NSApp.isActive { NSRunningApplication.current.activate(options: [.activateAllWindows]) }
      window.makeKeyAndOrderFront(nil)
      window.orderFrontRegardless()
      try? await Task.sleep(for: .milliseconds(500))
    }
    var hover: [Double] = [], hoverMove: [Double] = [], hoverWindowCheck: [Double] = [], hoverHitTest: [Double] = []
    let inView = table.rows(in: table.visibleRect)
    for i in 0..<240 where inView.length > 0 {
      let rect = table.rect(ofRow: inView.location + (i / 2) % inView.length)
      let p = table.convert(NSPoint(x: rect.minX + rect.width * 0.6, y: i % 2 == 0 ? rect.midY : rect.minY + 1), to: nil)
      let t = CACurrentMediaTime()
      let target = tabList.hoverTarget(at: p, in: window)
      hover.append((CACurrentMediaTime() - t) * 1000)
      guard let target else { continue }
      let t1 = CACurrentMediaTime()
      _ = tabList.hoverTarget(at: p, in: window, uncovered: target.tab)
      // The two cover checks on their own: the window server's window under the point, the window's hit test.
      let t2 = CACurrentMediaTime()
      _ = NSWindow.windowNumber(at: window.convertPoint(toScreen: p), belowWindowWithWindowNumber: 0)
      let t3 = CACurrentMediaTime()
      _ = window.contentView.flatMap { $0.hitTest($0.superview?.convert(p, from: nil) ?? p) }
      hoverMove.append((t2 - t1) * 1000)
      hoverWindowCheck.append((t3 - t2) * 1000)
      hoverHitTest.append((CACurrentMediaTime() - t3) * 1000)
    }
    report["hoverSampleMs"] = stats(hover)
    report["hoverMoveInRowMs"] = stats(hoverMove)
    report["hoverWindowCheckMs"] = stats(hoverWindowCheck)
    report["hoverHitTestMs"] = stats(hoverHitTest)
    report["hoverSamplesOnAPill"] = hoverMove.count
    if hoverMove.isEmpty {
      report["hoverBlocked"] = ["active": NSApp.isActive, "visible": window.occlusionState.contains(.visible),
                                "dragging": app.sidebar.isDragging, "sidebarVisible": app.layout.sidebarVisible]
    }

    // 4. Tab switch
    var switches: [Double] = []
    let candidates = Array(ws.primaryTabs.prefix(40))
    for tab in candidates + candidates.reversed() {
      let t = CACurrentMediaTime()
      app.actions.goToTab(tab)
      app.refreshDisplayedTabs(immediately: true)
      window.contentView?.layoutSubtreeIfNeeded()
      window.displayIfNeeded()
      switches.append((CACurrentMediaTime() - t) * 1000)
    }
    report["tabSwitchMs"] = stats(switches)
    report["loadedBrowsers"] = app.runtime.loadedTabCount

    // 5. Drag correctness via synthetic events (real engine path)
    report["dragCorrectness"] = await dragCorrectness(app: app, window: window)
    report["uiAnchorViewsAtEnd"] = UIAnchors.registeredCount
    report["footprintMBAtEnd"] = footprintMB()

    write(report, to: out)
  }

  /// Drags page #2 below page #5 at top level, then indents page #6 under the row above; checks the model.
  static func dragCorrectness(app: AppState, window: NSWindow) async -> [String: Any] {
    guard let ws = app.currentWorkspace, let tabList = app.dragController.tabList, let table = tabList.table else { return ["ok": false] }
    let tops = ws.primaryTabs.filter { !$0.isSubTab }
    guard tops.count > 6 else { return ["ok": false, "reason": "not enough tabs"] }
    let a = tops[1], target = tops[4]
    func point(for tab: BrowserTab, fx: CGFloat, fy: CGFloat) -> CGPoint? {
      guard let i = tabList.rows.firstIndex(where: { $0.tab === tab }), let content = window.contentView else { return nil }
      tabList.scrollRowToVisible(i)
      let r = table.rect(ofRow: i)
      let w = table.convert(NSPoint(x: r.minX + r.width * fx, y: r.minY + r.height * fy), to: nil)
      return CGPoint(x: w.x, y: content.bounds.height - w.y)
    }
    var result: [String: Any] = [:]
    // Reorder: below `target`, top level.
    if let p = point(for: target, fx: 0.2, fy: 0.8) {
      app.dragController.simulateDrag(tab: a, path: [p, p])
      let tops2 = ws.primaryTabs.filter { !$0.isSubTab }
      let ia = tops2.firstIndex(of: a) ?? -1, it = tops2.firstIndex(of: target) ?? -1
      result["reorderBelowTarget"] = ia == it + 1 && a.parent == nil
    }
    try? await Task.sleep(for: .milliseconds(50))
    // Indent: drop tops[6] "above tops[6+1]" at x > 55 % → becomes a child of the row above the gap.
    let tops3 = ws.primaryTabs.filter { !$0.isSubTab }
    if tops3.count > 7 {
      let mover = tops3[7], over = tops3[6]
      if let p = point(for: over, fx: 0.9, fy: 0.8) {
        app.dragController.simulateDrag(tab: mover, path: [p, p])
        result["indentUnderRowAbove"] = mover.parent === (over.parent ?? over)
      }
    }
    // Full path with posted NSEvents (gesture start → local monitor → drop): move the first top-level page below the
    // third one. Childless mover so the projection doesn't hide rows and shift the precomputed target point.
    let tops4 = ws.primaryTabs.filter { !$0.isSubTab && $0.childTabs.isEmpty }
    if tops4.count > 3, let from = app.dragController.rowFrame(tabID: tops4[0].id), let to = app.dragController.rowFrame(tabID: tops4[2].id) {
      let mover = tops4[0], anchor = tops4[2]
      await app.dragController.postDrag(from: CGPoint(x: from.midX - 40, y: from.midY),
                                        path: [CGPoint(x: from.midX - 40, y: from.midY + 20), CGPoint(x: to.minX + to.width * 0.3, y: to.minY + to.height * 0.8)])
      try? await Task.sleep(for: .milliseconds(200))
      let after = ws.primaryTabs.filter { !$0.isSubTab }
      result["postedEventsReorder"] = (after.firstIndex(of: mover) ?? -1) == (after.firstIndex(of: anchor) ?? -9) + 1
    }
    result["ok"] = (result["reorderBelowTarget"] as? Bool ?? false) && (result["indentUnderRowAbove"] as? Bool ?? false)
      && (result["postedEventsReorder"] as? Bool ?? false)
    return result
  }

  /// This process's phys_footprint, as Activity Monitor's Memory column, in MB.
  private static func footprintMB() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
    }
    return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
  }

  /// Milliseconds since this process started.
  private static func launchToNowMs() -> Double {
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.size
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
    guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return -1 }
    let start = info.kp_proc.p_un.__p_starttime
    let started = Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000
    return (Date().timeIntervalSince1970 - started) * 1000
  }

  static func stats(_ values: [Double]) -> [String: Double] {
    guard !values.isEmpty else { return ["count": 0] }
    let s = values.sorted()
    func pct(_ p: Double) -> Double { s[min(s.count - 1, Int(Double(s.count - 1) * p))] }
    return ["count": Double(s.count), "p50": pct(0.5), "p95": pct(0.95), "max": s.last!, "mean": s.reduce(0, +) / Double(s.count)]
  }

  static func write(_ report: [String: Any], to url: URL) {
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) { try? data.write(to: url) }
  }
}
