#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import IOKit

private final class TurnEnd: @unchecked Sendable { var time: CFTimeInterval? }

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
        // The column half is Classic sidebar's: its switch shown, or turning the row off does nothing.
        await ctx.classicSidebarSwitchShown()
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

        // Lists of different heights: the big workspace with favorites above its pages, a private one without (it shows
        // only the shared set's). Where the list stops after each switch must be where main's stops.
        app.preferences.enableWorkspaceRow = true
        app.workspaceRowSettingChanged()
        app.actions.goToWorkspace(big)
        DemoContent.seedFavorites(app: app, count: 4)
        let bare = app.actions.createWorkspace(title: "Switch 72 private", icon: "", tabs: pages(72, "bare"), isPrivate: true,
                                               goTo: false)
        ctx.onCleanup {
          DemoContent.clearFavorites(app: app)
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

      // Two workspaces of 40 unloaded pages, each with an icon of its own on disk, 4 pinned: switches with the icons in
      // the app's icon cache, and switches right after 600 other icons were looked up (more than the cache keeps for
      // pages not in the sidebar).
      s.test("switch: icons cached, and after over 500 other icons", timeout: 600, requires: [.shellDriver]) { ctx in
        let (_, w) = try await ctx.shell()
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        // A bitmap made now: the icon store draws its PNG off the main thread, where a drawing block can't run.
        func icon(_ hue: CGFloat) -> NSImage {
          let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32, bitsPerSample: 8, samplesPerPixel: 4,
                                     hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
          let color = NSColor(hue: hue, saturation: 0.7, brightness: 0.8, alpha: 1)
          for x in 0..<32 { for y in 0..<32 { rep.setColor(color, atX: x, y: y) } }
          let image = NSImage(size: NSSize(width: 32, height: 32))
          image.addRepresentation(rep)
          return image
        }
        @MainActor func pages(_ tag: String) -> [BrowserTab] {
          (0..<40).map { i in
            let tab = BrowserTab(url: URL(string: "https://\(tag)\(i).example.com/")!, title: "Made-up page \(i) of \(tag)")
            let url = URL(string: "https://\(tag)\(i).example.com/favicon-\(UUID().uuidString.prefix(8)).png")!
            tab.faviconURL = url
            FaviconLoader.shared.store(icon(CGFloat(i) / 40), for: url)
            return tab
          }
        }
        let a = app.actions.createWorkspace(title: "Icons 40 A", icon: "", tabs: pages("ia"), goTo: false)
        let b = app.actions.createWorkspace(title: "Icons 40 B", icon: "", tabs: pages("ib"), goTo: false)
        ctx.onCleanup {
          app.deleteWorkspace(a.id, undoable: false)
          app.deleteWorkspace(b.id, undoable: false)
        }
        for ws in [a, b] {
          app.actions.goToWorkspace(ws)
          for tab in ws.primaryTabs.prefix(4) { app.actions.togglePin(tab, notify: false) }
          app.actions.goToTab(ws.primaryTabs[20])
        }
        let icons = (a.primaryTabs + b.primaryTabs).compactMap(\.faviconURL)
        try await ctx.waitUntil("the icons are on disk", timeout: 10) {
          icons.allSatisfy { FaviconLoader.shared.diskCache?.load($0) != nil }
        }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("dew-icons-\(UUID().uuidString)")
        var flood = 0
        for (mode, floods) in [("cached", false), ("flood", true), ("cached", false), ("flood", true)] {
          for k in 0..<6 {
            if floods {
              for _ in 0..<600 { _ = FaviconLoader.shared.offlineEntry(for: scratch.appendingPathComponent("\(flood).png")); flood += 1 }
              await ctx.sleep(0.8)
            }
            let to = k % 2 == 0 ? b : a
            let m = await SidebarSwitchPerfSuites.measure(ctx, app, w, settle: 1.2) { app.actions.goToWorkspace(to) }
            SidebarSwitchPerfSuites.log(ctx, "icons.\(mode)#\(k)", m)
            if k >= 1 { SidebarSwitchPerfSuites.record(ctx, "sidebarswitch.icons.\(mode)", m) }
          }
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
    /// GPU ms over the call and the settle after it: WindowServer's and Dew's own (nil: not readable here).
    var windowServerGPUms: Double?
    var appGPUms: Double?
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
    let gpu0 = SidebarSwitchGPU.times()
    SidebarCellCounters.distinct = []
    // Call stacks cost milliseconds each: only when asked (`--extra --sidebar-stacks`), and that run's times
    // are not the list's.
    if ProcessInfo.processInfo.environment["DEW_SIDEBAR_STACKS"] == "1" || ProcessInfo.processInfo.arguments.contains("--sidebar-stacks") {
      SidebarCellCounters.invalidations = [:]
    }
    let cpu0 = E2EPhaseFrameTimer.mainThreadCPUms()
    let t0 = CACurrentMediaTime()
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
    if let gpu0, let gpu1 = SidebarSwitchGPU.times() {
      m.windowServerGPUms = Double(gpu1.windowServer &- gpu0.windowServer) / 1e6
      m.appGPUms = Double(gpu1.app &- gpu0.app) / 1e6
    }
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
    if let ws = m.windowServerGPUms, let own = m.appGPUms {
      ctx.log(String(format: "  gpu: WindowServer %.1f ms, Dew %.1f ms", ws, own))
    }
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
    if let ws = m.windowServerGPUms, let own = m.appGPUms {
      ctx.metric("\(prefix).windowserver_gpu_ms", ws)
      ctx.metric("\(prefix).app_gpu_ms", own)
    }
  }
}

/// GPU time so far, ns, from the GPU's own accounting: every AGX client's `AppUsage[].accumulatedGPUTime` under the
/// IOAccelerator, summed for WindowServer's clients and for clients created by one of Dew's processes (the shell-perf
/// probe's reading, kept here so this suite stands alone). nil when no WindowServer client is found.
@MainActor
enum SidebarSwitchGPU {
  struct Times { var windowServer: UInt64; var app: UInt64 }
  private static var windowServerPID: pid_t?

  static func times() -> Times? {
    if windowServerPID == nil { windowServerPID = ShellPerfResources.windowServerPID() }
    guard let ws = windowServerPID else { return nil }
    var accelerators: io_iterator_t = 0
    guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &accelerators) == KERN_SUCCESS else { return nil }
    defer { IOObjectRelease(accelerators) }
    var out = Times(windowServer: 0, app: 0), sawWindowServer = false
    var accel = IOIteratorNext(accelerators)
    while accel != 0 {
      var children: io_iterator_t = 0
      if IORegistryEntryGetChildIterator(accel, kIOServicePlane, &children) == KERN_SUCCESS {
        var client = IOIteratorNext(children)
        while client != 0 {
          if let creator = IORegistryEntryCreateCFProperty(client, "IOUserClientCreator" as CFString, kCFAllocatorDefault, 0)?
               .takeRetainedValue() as? String,
             let usage = IORegistryEntryCreateCFProperty(client, "AppUsage" as CFString, kCFAllocatorDefault, 0)?
               .takeRetainedValue() as? [[String: Any]] {
            let ns = usage.reduce(UInt64(0)) { $0 &+ (($1["accumulatedGPUTime"] as? NSNumber)?.uint64Value ?? 0) }
            if creator.hasPrefix("pid \(ws),") { out.windowServer &+= ns; sawWindowServer = true }
            else if creator.range(of: #"^pid \d+, Dew"#, options: .regularExpression) != nil { out.app &+= ns }
          }
          IOObjectRelease(client)
          client = IOIteratorNext(children)
        }
        IOObjectRelease(children)
      }
      IOObjectRelease(accel)
      accel = IOIteratorNext(accelerators)
    }
    return sawWindowServer ? out : nil
  }
}
