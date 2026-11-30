#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import QuartzCore
import DewCore

/// Found: opening and closing a link's "Keep in" ⌄ workspace list looked laggy and low-FPS. The
/// popover built, measured and ordered in a new list on every click (82 ms of main thread on a large profile, in
/// the frame the open animation starts in); `MiniWindowWorkspaceList` keeps one built.
///
/// Timing is per screen, never a fixed rate: each display-link tick records its own scheduled interval
/// (`targetTimestamp − timestamp`), so a hitch is a callback gap past 1.5 × the interval the screen was running at then
/// — on a 60 Hz panel, a 120 Hz ProMotion one or anything in between. Lifecycle marks come from the list itself
/// (`MiniWindowWorkspaceList.onMark`). Run on a real profile; the trace's hitches are reported next to an idle
/// trace of the same window, as background work on a heavy profile hitches too.
/// A reading, not a check: it asserts nothing about the timing, so it runs only when named (`uiperf-mini-window`). That the
/// list stays built across showings is checked in `ui/mini-window: the ⌄ list starts fresh each time…`.
final class UIMiniWindowDropdownPerfSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("uiperf-mini-window", explicitOnly: true) { s in
      s.summary = "The link mini-window's ⌄ list opened and closed 46 times: display-link hitches per showing, against an idle trace (comparisons)."
      UISuites().addMiniWindowDropdownPerfTests(s)
    }]
  }
}

extension UISuites {
  func addMiniWindowDropdownPerfTests(_ s: E2ESuite) {
    s.test("mini-window perf: the ⌄ list opens and closes within a frame or two, at the screen's own rate", timeout: 300,
           requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, _) = try await ctx.shell()
      let (app, tab, mini) = try await ctx.externalMiniWindow(d, "/popup/links.html")
      let id = tab.id.uuidString
      let list = try ctx.unwrap((mini.windowController as? MiniWindowController)?.workspaceList, "the link's ⌄ list")
      let content = try ctx.unwrap(mini.contentView, "content view")
      ctx.log("profile: \(app.library.workspacesArray.count) workspaces, \(app.library.allTabs.count) pages; "
              + "\(OpenInWorkspaceList.workspaces(for: tab, app: app).count) in the list; screen \(mini.screen?.localizedName ?? "?") "
              + "max \(mini.screen?.maximumFramesPerSecond ?? 0) fps")
      let trace = DropdownTrace(list: list)
      defer { trace.stop() }
      let animations = app.preferences.enableAnimations
      ctx.onCleanup { app.preferences.enableAnimations = animations }
      app.preferences.enableAnimations = true

      try await ctx.waitUntil("the list is built after the window opens", timeout: 5) { list.isPrepared }
      try await ctx.waitUntil("\"Keep in\" ⌄ in the header", timeout: 3) { E2EViewFrames.frame("miniWindow.openIn.list.\(id)", in: mini) != nil }
      await ctx.sleep(1.0)   // the page settles
      let chevron = try ctx.unwrap(E2EViewFrames.frame("miniWindow.openIn.list.\(id)", in: mini), "⌄")
      let at = NSPoint(x: chevron.midX, y: chevron.midY)
      await E2EInput.hover(to: at, in: mini)
      trace.start(on: content)

      // Idle first: what the window does with nobody touching it, on this profile.
      let idle = trace.now
      await ctx.sleep(3.0)
      let idleWindow = (idle, trace.now)

      @MainActor func press(_ phase: String) async throws {
        trace.note("mouseDown")
        if let down = E2EInput.mouseEvent(.leftMouseDown, at: at, in: mini) { E2EInput.dispatch(down) }
        await E2EInput.settle(0.05)
        if let up = E2EInput.mouseEvent(.leftMouseUp, at: at, in: mini, pressure: 0) { E2EInput.dispatch(up) }
      }
      @MainActor func cycle(_ label: String, closeByChevron: Bool) async throws {
        trace.begin(label)
        try await press("open")
        try await ctx.waitUntil("\(label): the list shows", timeout: 3) { list.phase == .shown }
        await ctx.sleep(0.25)
        if closeByChevron {
          try await press("close")
        } else if let window = list.window {
          await E2EInput.press(.escape, in: window)
        }
        try await ctx.waitUntil("\(label): the list closes", timeout: 3) { list.phase == .hidden }
        await ctx.sleep(0.15)   // the tail after didClose
        trace.end()
        await ctx.sleep(0.15)
      }

      try await cycle("first", closeByChevron: false)
      for i in 1...30 { try await cycle("warm\(i)", closeByChevron: i % 3 == 0) }
      app.preferences.enableAnimations = false
      for i in 1...10 { try await cycle("still\(i)", closeByChevron: i % 3 == 0) }
      app.preferences.enableAnimations = true
      // M opens it as the ⌄ does (the header, not the page, has the keyboard).
      for i in 1...5 {
        trace.begin("m\(i)")
        mini.makeKeyAndOrderFront(nil)
        mini.makeFirstResponder(nil)
        trace.note("mouseUp")   // the key stands in for the click
        await E2EInput.press("m", in: mini)
        try await ctx.waitUntil("M\(i): the list shows", timeout: 3) { list.phase == .shown }
        await ctx.sleep(0.25)
        if let window = list.window { await E2EInput.press(.escape, in: window) }
        try await ctx.waitUntil("M\(i): the list closes", timeout: 3) { list.phase == .hidden }
        await ctx.sleep(0.15)
        trace.end()
        await ctx.sleep(0.15)
      }
      trace.stop()
      trace.report(into: ctx, idle: idleWindow)
    }
  }
}

/// Display-link trace with the list's lifecycle marks, buffered and formatted afterwards.
@MainActor
private final class DropdownTrace: NSObject {
  struct Tick { var arrival: Double; var timestamp: Double; var target: Double }
  struct Cycle { var label: String; var start: Double; var end: Double = 0; var marks: [(String, Double)] = [] }

  private let list: MiniWindowWorkspaceList
  private var link: CADisplayLink?
  private var ticks: [Tick] = []
  private var cycles: [Cycle] = []
  private var open: Cycle?

  init(list: MiniWindowWorkspaceList) {
    self.list = list
    super.init()
    list.onMark = { [weak self] step in self?.note(step) }
  }

  var now: Double { CACurrentMediaTime() }

  func start(on view: NSView) {
    let link = view.displayLink(target: self, selector: #selector(tick(_:)))
    link.add(to: .main, forMode: .common)
    self.link = link
  }

  func stop() {
    link?.invalidate()
    link = nil
    list.onMark = nil
  }

  @objc private func tick(_ link: CADisplayLink) {
    ticks.append(Tick(arrival: CACurrentMediaTime(), timestamp: link.timestamp, target: link.targetTimestamp))
  }

  func begin(_ label: String) { open = Cycle(label: label, start: now) }
  func note(_ step: String) { open?.marks.append((step, now)) }
  func end() {
    guard var cycle = open else { return }
    cycle.end = now
    cycles.append(cycle)
    open = nil
  }

  /// The screen's interval at `time`: the scheduled interval of the tick before it.
  private func interval(at time: Double) -> Double {
    let before = ticks.last { $0.arrival <= time } ?? ticks.first
    return before.map { $0.target - $0.timestamp } ?? 1.0 / 60
  }

  /// Callback gaps in [from, to] past 1.5 × the interval then: (gap, interval) in ms.
  private func hitches(from: Double, to: Double) -> [(gap: Double, interval: Double)] {
    var out: [(Double, Double)] = []
    for i in ticks.indices.dropFirst() where ticks[i].arrival >= from && ticks[i - 1].arrival <= to {
      let gap = ticks[i].arrival - ticks[i - 1].arrival
      let interval = ticks[i - 1].target - ticks[i - 1].timestamp
      if gap > 1.5 * interval { out.append((gap * 1000, interval * 1000)) }
    }
    return out
  }

  /// Every tick around one cycle: when it arrived, how late after its own vsync, and how far its vsync was from the
  /// previous one (a skipped vsync shows there; a late callback only in the lateness).
  private func dumpTicks(_ ctx: E2EContext, _ label: String) {
    guard let c = cycles.first(where: { $0.label == label }) else { return }
    let zero = c.marks.first { $0.0 == "mouseUp" }?.1 ?? c.start
    ctx.log("\(label) marks: " + c.marks.map { String(format: "%@ %+.1f", $0.0, ($0.1 - zero) * 1000) }.joined(separator: ", "))
    for i in ticks.indices.dropFirst() where ticks[i].arrival >= zero - 0.03 && ticks[i].arrival <= zero + 0.25 {
      let t = ticks[i], p = ticks[i - 1]
      ctx.log(String(format: "  %@ tick %+7.1f  vsync Δ %5.1f  late %5.1f  gap %5.1f", label, (t.arrival - zero) * 1000,
                     (t.timestamp - p.timestamp) * 1000, (t.arrival - t.timestamp) * 1000, (t.arrival - p.arrival) * 1000))
    }
  }

  func report(into ctx: E2EContext, idle: (Double, Double)) {
    dumpTicks(ctx, "warm5")
    dumpTicks(ctx, "still5")
    let intervals = ticks.map { ($0.target - $0.timestamp) * 1000 }
    ctx.log("cadence: ticks \(ticks.count), scheduled intervals \(Set(intervals.map { String(format: "%.2f", $0) }).sorted())")
    let idleHitches = hitches(from: idle.0, to: idle.1)
    let idleSeconds = idle.1 - idle.0
    ctx.metric("dropdown.idle.hitches_per_s", Double(idleHitches.count) / idleSeconds, unit: "count")
    ctx.metric("dropdown.idle.worst_ms", idleHitches.map(\.gap).max() ?? 0)

    for group in ["first", "warm", "still", "m"] {
      let mine = cycles.filter { $0.label == group || ($0.label.hasPrefix(group) && Int($0.label.dropFirst(group.count)) != nil) }
      guard !mine.isEmpty else { continue }
      var showFrames: [Double] = [], visibleFrames: [Double] = [], shownFrames: [Double] = [], closeFrames: [Double] = []
      var showMs: [Double] = [], visibleMs: [Double] = [], shownMs: [Double] = []
      var openHitches: [Double] = [], closeHitches: [Double] = []
      var hitchedCycles = 0
      for c in mine {
        func t(_ step: String) -> Double? { c.marks.first { $0.0 == step }?.1 }
        guard let up = t("mouseUp"), let entry = t("showEntry"), let ret = t("showReturn"), let shown = t("didShow") else {
          ctx.log("\(c.label): missing marks \(c.marks.map(\.0))")
          continue
        }
        let frame = interval(at: up)
        showMs.append((ret - entry) * 1000); showFrames.append((ret - entry) / frame)
        visibleMs.append((ret - up) * 1000); visibleFrames.append((ret - up) / frame)
        shownMs.append((shown - up) * 1000); shownFrames.append((shown - up) / frame)
        let o = hitches(from: t("mouseDown") ?? up, to: shown + 0.1)
        var cl: [(gap: Double, interval: Double)] = []
        if let request = t("closeRequest") ?? t("willClose"), let closed = t("didClose") {
          closeFrames.append((closed - request) / interval(at: request))
          cl = hitches(from: request, to: closed + 0.1)
        }
        openHitches += o.map(\.gap); closeHitches += cl.map(\.gap)
        if !o.isEmpty || !cl.isEmpty { hitchedCycles += 1 }
        ctx.log(String(format: "%@: show %.1f ms, up→visible %.1f ms, up→didShow %.1f ms (frame %.2f ms)%@%@", c.label,
                       (ret - entry) * 1000, (ret - up) * 1000, (shown - up) * 1000, frame * 1000,
                       o.isEmpty ? "" : " OPEN HITCH \(o.map { String(format: "%.1f/%.1f", $0.gap, $0.interval) })",
                       cl.isEmpty ? "" : " CLOSE HITCH \(cl.map { String(format: "%.1f/%.1f", $0.gap, $0.interval) })"))
      }
      ctx.metric("dropdown.\(group).show_ms", samples: showMs)
      ctx.metric("dropdown.\(group).show_frames", samples: showFrames, unit: "frames")
      ctx.metric("dropdown.\(group).up_to_visible_ms", samples: visibleMs)
      ctx.metric("dropdown.\(group).up_to_visible_frames", samples: visibleFrames, unit: "frames")
      ctx.metric("dropdown.\(group).up_to_didshow_ms", samples: shownMs)
      ctx.metric("dropdown.\(group).up_to_didshow_frames", samples: shownFrames, unit: "frames")
      ctx.metric("dropdown.\(group).close_frames", samples: closeFrames, unit: "frames")
      ctx.metric("dropdown.\(group).open_hitches", Double(openHitches.count), unit: "count")
      ctx.metric("dropdown.\(group).close_hitches", Double(closeHitches.count), unit: "count")
      ctx.metric("dropdown.\(group).hitched_cycles", Double(hitchedCycles), unit: "count")
      ctx.metric("dropdown.\(group).worst_hitch_ms", (openHitches + closeHitches).max() ?? 0)
    }
  }
}
