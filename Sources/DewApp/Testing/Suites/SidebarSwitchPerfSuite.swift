import AppKit
import DewCore

/// What a workspace switch costs the sidebar's list, on made-up workspaces (500 pages and 72, unloaded): per switch,
/// the main thread's turn from the switch to the end of its Core Animation commit, the row views the list holds and
/// lays out, and the hosting views it makes. Explicit only, and not a speed test of a real Dew (a real profile runs in
/// the measuring thread): it shows whether the list's work follows the rows in view or the workspace's page count.
final class SidebarSwitchPerfSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("perf-sidebar-switch", explicitOnly: true) { s in
      s.summary = "Sidebar list work per workspace switch, 500-page and 72-page made-up workspaces (diagnostics)."
      s.test("switch: 500 ↔ 72 pages, the row's sidebar and the column's; sidebar shown again", timeout: 600,
             requires: [.shellDriver]) { ctx in
        let (_, w) = try await ctx.shell()
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        #if DEBUG
        ctx.log("build: Debug")
        #else
        ctx.log("build: Release")
        #endif
        ctx.log("switch fixes off: \(SidebarSwitchFixes.off.sorted())")
        @MainActor func pages(_ count: Int, _ tag: String) -> [BrowserTab] {
          (0..<count).map { i in
            BrowserTab(url: URL(string: "https://example.com/\(tag)/\(i)")!,
                       title: "Made-up page \(i) – a title long enough to be cut off in the row")
          }
        }
        let big = app.actions.createWorkspace(title: "Switch 500", icon: "", tabs: pages(500, "big"), goTo: false)
        let small = app.actions.createWorkspace(title: "Switch 72", icon: "", tabs: pages(72, "small"), goTo: false)
        for (ws, count) in [(big, 500), (small, 72)] {
          app.actions.goToWorkspace(ws)
          app.actions.goToTab(ws.primaryTabs[count / 2])
        }
        ctx.onCleanup {
          app.deleteWorkspace(big.id, undoable: false)
          app.deleteWorkspace(small.id, undoable: false)
        }
        let wasRow = app.preferences.enableWorkspaceRow
        ctx.onCleanup {
          app.preferences.enableWorkspaceRow = wasRow
          app.workspaceRowSettingChanged()
        }
        let (floating, shown) = (app.layout.leftPanelFloatingEnabled, app.layout.showLeftPanel)
        ctx.onCleanup { app.setLeftPanel(showing: shown, floating: floating) }
        app.setLeftPanel(showing: true, floating: false)

        for rowOn in [true, false] {
          app.preferences.enableWorkspaceRow = rowOn
          app.workspaceRowSettingChanged()
          let tag = rowOn ? "row" : "column"
          app.actions.goToWorkspace(small)
          await ctx.sleep(1.5)
          // As the reported run: 12 switches 2.5 s apart (each one's main-thread work counted over its 2.5 s), then 8
          // back to back (the next one as soon as the last one's turn has ended).
          for (mode, gap) in [("spaced", 2.5), ("b2b", 0.05)] {
            for k in 0..<(mode == "spaced" ? 12 : 8) {
              let to = k % 2 == 0 ? big : small
              let m = await SidebarSwitchPerfSuites.measure(ctx, app, w, settle: gap) { app.actions.goToWorkspace(to) }
              let into = to === big ? "into500" : "into72"
              SidebarSwitchPerfSuites.log(ctx, "\(tag).\(mode).\(into)#\(k)", m)
              if k >= 2 { SidebarSwitchPerfSuites.record(ctx, "sidebarswitch.\(tag).\(mode).\(into)", m) }
            }
            app.actions.goToWorkspace(small)
            await ctx.sleep(2)
          }
          // The sidebar hidden and shown again on the big workspace (the left panel's key).
          app.actions.goToWorkspace(big)
          await ctx.sleep(2)
          for k in 0..<6 {
            let showing = k % 2 == 1
            let m = await SidebarSwitchPerfSuites.measure(ctx, app, w, settle: 1.2) { app.setLeftPanel(showing: showing, floating: false) }
            SidebarSwitchPerfSuites.log(ctx, "\(tag).panel.\(showing ? "show" : "hide")#\(k)", m)
            if k >= 2 { SidebarSwitchPerfSuites.record(ctx, "sidebarswitch.\(tag).panel_\(showing ? "show" : "hide")", m) }
          }
          app.setLeftPanel(showing: true, floating: false)
          await ctx.sleep(1)
        }

        // Lists of different heights: the big workspace with applets above its pages, a private one without (it shows
        // only the shared set's). Where the list stops after each switch must be where main's stops.
        app.preferences.enableWorkspaceRow = true
        app.workspaceRowSettingChanged()
        app.actions.goToWorkspace(big)
        DemoContent.seedApplets(app: app, count: 4)
        let bare = app.actions.createWorkspace(title: "Switch 72 private", icon: "", tabs: pages(72, "bare"), isPrivate: true,
                                               goTo: false)
        ctx.onCleanup {
          DemoContent.clearApplets(app: app)
          app.deleteWorkspace(bare.id, undoable: false)
        }
        app.actions.goToWorkspace(bare)
        app.actions.goToTab(bare.primaryTabs[60])
        app.actions.goToWorkspace(big)
        app.actions.goToTab(big.primaryTabs[12])
        await ctx.sleep(1.5)
        for k in 0..<8 {
          let to = k % 2 == 0 ? bare : big
          let m = await SidebarSwitchPerfSuites.measure(ctx, app, w, settle: 1.5) { app.actions.goToWorkspace(to) }
          SidebarSwitchPerfSuites.log(ctx, "heights.\(to === big ? "into500+applets" : "into72private")#\(k)", m)
        }
      }
    }]
  }

  struct Measure {
    /// From the call to the end of the main thread's turn (its Core Animation commit included).
    var turnMs = 0.0
    /// Main-thread CPU over the call and the settle after it.
    var cpuMs = 0.0
    var rowLayouts = 0
    var distinctRows = 0
    var rowLayoutMs = 0.0
    var configures = 0
    var cellsMade = 0
    /// Where Main's part is scrolled to afterwards.
    var scrollY = 0.0
    var rootLayoutMs = 0.0
    var rowViews: [Int] = []
    var visibleRows: [Int] = []
    /// Who marked rows as needing layout (call stacks, counted).
    var invalidations: [String: Int] = [:]
  }

  @MainActor private static func measure(_ ctx: E2EContext, _ app: AppState, _ w: NSWindow, settle: TimeInterval,
                                          _ body: () -> Void) async -> Measure {
    var m = Measure()
    let layouts0 = SidebarCellCounters.layouts, ms0 = SidebarCellCounters.layoutMs
    let configures0 = SidebarCellCounters.configures, root0 = SidebarCellCounters.rootLayoutMs
    let made0 = SidebarCellCounters.cellsMade
    SidebarCellCounters.distinct = []
    // Call stacks cost milliseconds each: only when asked (`--extra --sidebar-stacks`), and that run's times
    // are not the list's.
    if ProcessInfo.processInfo.environment["DEW_SIDEBAR_STACKS"] == "1" || ProcessInfo.processInfo.arguments.contains("--sidebar-stacks") {
      SidebarCellCounters.invalidations = [:]
    }
    let cpu0 = E2EPhaseFrameTimer.mainThreadCPUms()
    let t0 = CACurrentMediaTime()
    final class TurnEnd: @unchecked Sendable { var time: CFTimeInterval? }
    let turnEnd = TurnEnd()
    let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, false, 3_000_000) { _, _ in
      if turnEnd.time == nil { turnEnd.time = CACurrentMediaTime() }
    }
    CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    body()
    // The turn first (a back-to-back switch starts right after it), then the rest of the gap.
    while turnEnd.time == nil, CACurrentMediaTime() - t0 < 10 { await ctx.sleep(0.005) }
    await ctx.sleep(settle)
    CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
    m.turnMs = ((turnEnd.time ?? CACurrentMediaTime()) - t0) * 1000
    m.cpuMs = E2EPhaseFrameTimer.mainThreadCPUms() - cpu0
    m.rowLayouts = SidebarCellCounters.layouts - layouts0
    m.rowLayoutMs = SidebarCellCounters.layoutMs - ms0
    m.configures = SidebarCellCounters.configures - configures0
    m.cellsMade = SidebarCellCounters.cellsMade - made0
    m.rootLayoutMs = SidebarCellCounters.rootLayoutMs - root0
    m.distinctRows = SidebarCellCounters.distinct?.count ?? 0
    SidebarCellCounters.distinct = nil
    m.invalidations = SidebarCellCounters.invalidations ?? [:]
    SidebarCellCounters.invalidations = nil
    if let list = app.dragController.tabList {
      m.rowViews = list.tables.map(\.subviews.count)
      m.visibleRows = list.tables.map { $0.rows(in: $0.visibleRect).length }
      m.scrollY = Double(list.table?.enclosingScrollView?.contentView.bounds.minY ?? -1)
    }
    return m
  }

  @MainActor private static func log(_ ctx: E2EContext, _ name: String, _ m: Measure) {
    ctx.log(String(format: "%@: turn %.0f ms, cpu %.0f ms, row layouts %d (distinct %d, %.0f ms), configures %d, cells made %d, root layout %.0f ms, row views %@, visible %@, scrolled to %.0f",
                   name, m.turnMs, m.cpuMs, m.rowLayouts, m.distinctRows, m.rowLayoutMs, m.configures, m.cellsMade, m.rootLayoutMs,
                   "\(m.rowViews)", "\(m.visibleRows)", m.scrollY))
    let parts = SwitchCost.stats.sorted { $0.value.ms > $1.value.ms }.prefix(8)
      .map { "\($0.key) \(Int($0.value.ms))ms/\($0.value.count)" }.joined(separator: ", ")
    ctx.log("  switch parts: \(parts)")
    if let turn = SwitchCost.lastTurnLine { ctx.log("  turn.parts: \(turn)") }
    for (stack, count) in m.invalidations.sorted(by: { $0.value > $1.value }).prefix(4) {
      ctx.log("  invalidated \(count)x: \(stack)")
    }
    SwitchCost.reset()
  }

  @MainActor private static func record(_ ctx: E2EContext, _ prefix: String, _ m: Measure) {
    ctx.metric("\(prefix).turn_ms", m.turnMs)
    ctx.metric("\(prefix).cpu_ms", m.cpuMs)
    ctx.metric("\(prefix).row_layouts", Double(m.rowLayouts), unit: "count")
    ctx.metric("\(prefix).distinct_rows", Double(m.distinctRows), unit: "count")
    ctx.metric("\(prefix).row_layout_ms", m.rowLayoutMs)
    ctx.metric("\(prefix).row_views", Double(m.rowViews.reduce(0, +)), unit: "count")
    ctx.metric("\(prefix).cells_made", Double(m.cellsMade), unit: "count")
  }
}
