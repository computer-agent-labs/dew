#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Shell smoothness and cost, before / after each shell change (explicit only: `scripts/run-e2e.sh shell-perf/<spec>
/// --release --profile <profile snapshot>`). Every spec fits one GUI-lock slot:
/// - `calibration`: the instruments themselves (a known stall shows, CPU units agree, which counters this Mac supports).
/// - `core`: split screen (two real pages), the cheat sheet side panel, focus mode, the docked sidebar and ⌘T, both ways,
///   pressed with their real keys; frame debt, worst frame, main-thread CPU and the shell's native work per action.
/// - `resources`: 30 s of each action back and forth at a fixed pace between two quiet 30 s windows: CPU and CPU energy of
///   every process of ours, WindowServer's CPU and the GPU, per pair.
/// - `idle`: a quiet page in front, hidden, the profile's own page, and a page that never stops changing.
/// - `memory`: 80 pairs of focus / sidebar / split / cheat sheet after a matched wait: footprint and live objects at 0/20/40/80.
/// - `command`: ⌘T in parts (full, Lazy Search on a live page, ⌘L) to find where its time goes.
/// - `dock`: the hover-shown panel docked by its key, 12 times: frame debt and main-thread work of the dock alone.
/// Animations stay on ("Allow Animations"): that is what ships. Only counts, sizes and timings are recorded (no titles or
/// URLs of the profile's pages).
final class ShellPerfSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("shell-perf", explicitOnly: true) { s in
      s.summary = "Shell smoothness and cost: frame debt, main-thread and process CPU, energy, WindowServer, memory, idle."
      let needs: Set<E2ERequirement> = [.shellDriver, .foreground, .fixtures, .realEngine]
      s.test("calibration: a known stall shows, CPU units agree, supported counters", timeout: 180, requires: needs) { ctx in
        try await ShellPerf.calibration(ctx)
      }
      s.test("core: split, side panel, focus, docked sidebar, ⌘T — frame debt and main-thread work", timeout: 1200, requires: needs) { ctx in
        try await ShellPerf.core(ctx)
      }
      s.test("resources: 30 s of each action per process class, WindowServer and GPU", timeout: 900, requires: needs) { ctx in
        try await ShellPerf.resources(ctx)
      }
      s.test("idle: quiet page, hidden, own page, changing page", timeout: 600, requires: needs) { ctx in
        try await ShellPerf.idle(ctx)
      }
      s.test("memory: 80 pairs of shell toggles after a matched wait", timeout: 1200, requires: needs) { ctx in
        try await ShellPerf.memory(ctx)
      }
      s.test("command: ⌘T in parts", timeout: 600, requires: needs) { ctx in
        try await ShellPerf.command(ctx)
      }
      s.test("profile: Time Profiler over 4 pairs each of the costly actions", timeout: 600, requires: needs) { ctx in
        try await ShellPerf.profile(ctx)
      }
      s.test("dock: the hover-shown panel docked by its key, frame debt and main-thread work", timeout: 600, requires: needs) { ctx in
        try await ShellPerf.dock(ctx)
      }
      // Run once as is and once with DEW_PAGE_RESIZE_IN_LAYOUT=1 (ShellPerfPageResize.swift).
      s.test("page resize: ⌘←, F and C both ways, main thread to the first moved commit, page resizes per frame", timeout: 600,
             requires: needs) { ctx in
        try await ShellPerf.pageResize(ctx)
      }
    }]
  }
}

@MainActor
enum ShellPerf {
  /// One reversible action: `forth` and `back` press its keys; `isForth` / `isBack` say the shell got there.
  @MainActor struct Action {
    var name: String
    var forth: @MainActor () async -> Void
    var back: @MainActor () async -> Void
    var isForth: @MainActor () -> Bool
    var isBack: @MainActor () -> Bool
    /// The keyboard goes to the window before the press (a single-key shortcut isn't typing in the page); not for an Esc
    /// meant for the field that has it. Done before the trial's clock starts.
    var clearsFocusForth = true
    var clearsFocusBack = true
  }

  /// The window, app and the test's workspace: a quiet page in the main pane and another as the side page.
  @MainActor struct Rig {
    let ctx: E2EContext
    let d: any E2EShellDriving
    let w: NSWindow
    let app: AppState
    let env: CommandEnvironment
    let content: NSView
    let main: BrowserTab
    let side: BrowserTab
    let mainID: String
    /// The workspace and page in front when the test began (the profile's own page, `idle`).
    let startWorkspace: Workspace?
    let startPage: BrowserTab?

    /// The shell at rest: no modal, no side panel, focus off, the sidebar docked and shown, the main page in front.
    func home() async {
      if env.modals.modal != nil { env.modals.dismiss() }
      if app.rightPanel.isShowingOrOpening { app.effects.setSplitScreen(open: false) }
      if app.focus.focusMode { app.setFocusMode(false) }
      if !app.layout.showLeftPanel || app.layout.leftPanelFloatingEnabled { app.setLeftPanel(showing: true, floating: false) }
      if !ctx.isDisplayed(d, w, mainID) { await d.e2eSelectTab(id: mainID) }
      let changed = CACurrentMediaTime()
      _ = await ctx.poll(timeout: 3) { isHome }
      await ShellPerf.settle(ctx, since: changed)
    }

    var isHome: Bool {
      env.modals.modal == nil && !app.rightPanel.isShowingOrOpening && !app.focus.focusMode && app.layout.showLeftPanel
        && !app.layout.leftPanelFloatingEnabled && ctx.isDisplayed(d, w, mainID)
    }

    /// `id`'s first shortcut, pressed at once (in-process key events through `NSApp.sendEvent`: the shell's cost, not the
    /// HID path's); with no key in this mapping, the command itself (logged).
    func press(_ id: CommandID) {
      if let key = env.shortcuts.shortcuts(for: id).first {
        LagInput.pressNow(key, in: w)
      } else {
        ctx.log("no key for \(id) in this mapping: the command runs directly")
        env.run(id)
      }
    }

    /// The pointer parked at the middle of the main page (where a person's pointer rests), without a mouse event: what a
    /// motion costs depends on it (cursor updates are only posted while it is inside a cursor rect).
    func parkPointer() {
      guard let screen = w.screen ?? NSScreen.main, let page = app.runtime.browser(for: main)?.view, page.window === w else { return }
      let inWindow = page.convert(NSPoint(x: page.bounds.midX, y: page.bounds.midY), to: nil)
      let onScreen = w.convertPoint(toScreen: inWindow)
      let top = NSScreen.screens.first?.frame.maxY ?? screen.frame.maxY   // CG global coordinates: from the main screen's top
      CGWarpMouseCursorPosition(CGPoint(x: onScreen.x, y: top - onScreen.y))
      CGAssociateMouseAndMouseCursorPosition(1)
      ctx.log(String(format: "pointer parked at %.0f,%.0f in the window (page middle)", inWindow.x, inWindow.y))
    }

    func pressKey(_ key: E2EInput.Key, _ modifiers: NSEvent.ModifierFlags = []) {
      E2EInput.pressNow(key, modifiers: modifiers, in: w)
    }

    /// The five core actions.
    var actions: [Action] {
      let app = self.app, env = self.env, side = self.side, w = self.w
      return [
        // Nothing: the same blocks' floor (idle callback jitter, the probes' own cost).
        Action(name: "none", forth: {}, back: {}, isForth: { true }, isBack: { true }),
        Action(name: "split", forth: { press(.toggleRightPanel) }, back: { press(.toggleRightPanel) },
               isForth: {
                 app.rightPanel.showing && app.rightPanel.sideViewType == .sideWebView
                   && app.runtime.browser(for: side)?.view.window === w
               },
               isBack: { !app.rightPanel.isShowingOrOpening }),
        Action(name: "sidepanel", forth: { press(.toggleCheatSheet) }, back: { press(.toggleCheatSheet) },
               isForth: { app.rightPanel.showing && app.rightPanel.sideViewType == .cheatSheet },
               isBack: { !app.rightPanel.isShowingOrOpening }),
        Action(name: "focus", forth: { press(.focusMode) }, back: { press(.focusMode) },
               isForth: { app.focus.focusMode }, isBack: { !app.focus.focusMode }),
        Action(name: "sidebar", forth: { press(.toggleLeftPanel) }, back: { press(.toggleLeftPanel) },
               isForth: { !app.layout.showLeftPanel }, isBack: { app.layout.showLeftPanel }),
        Action(name: "cmdT", forth: { pressKey(.character("t")!, .command) }, back: { pressKey(.escape) },
               isForth: { env.modals.modal?.isLazySearch == true && app.currentWorkspace?.primaryTab?.isFreshNewPage == true },
               isBack: { env.modals.modal == nil && ctx.isDisplayed(d, w, mainID) }, clearsFocusBack: false),
      ]
    }
  }

  static func rig(_ ctx: E2EContext, page: String = "/perf/shell-static.html") async throws -> Rig {
    let (d, w) = try await ctx.shell()
    let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
    if app.layout.isSmallWindow { try ctx.skip("small window: the sidebar is forced floating") }
    let restore = LagLayout.dock(app)
    let animations = app.preferences.enableAnimations
    app.setBoolPreference(.enableAnimations, true)
    // Put back however the setup below ends (the policy follows the setting).
    ctx.onCleanup { app.setBoolPreference(.enableAnimations, animations) }
    let startWorkspace = app.currentWorkspace
    let startPage = app.currentWorkspace?.primaryTab
    // In the profile's largest workspace: the sidebar that moves holds its real rows (a fresh workspace has one or two).
    let regular = app.library.workspaces.filter { !$0.isSpecial && !$0.isPrivate && $0.archivedTimestamp == nil }
    let ws: Workspace
    if let largest = regular.max(by: { $0.tabs.count < $1.tabs.count }), largest.tabs.count >= 5 {
      ws = largest
      await d.e2eSelectWorkspace(id: ws.id.uuidString)
      try await ctx.waitUntil("the largest workspace is in front", timeout: 5) { app.currentWorkspace === ws }
    } else {
      let t = try await ctx.workspace(d, "Shell perf", tree: [("seed", [])])
      ws = try ctx.unwrap(UUID(uuidString: t.ws).flatMap { id in app.library.workspaces.first { $0.id == id } }, "workspace")
    }
    // ⌘T reuses a fresh New Page or adds one, and Esc closing it goes back to the page it was opened from: the fixture,
    // with no other fresh New Page, so every ⌘T trial comes back to it (not to one of the profile's own pages).
    for fresh in ws.tabs where fresh.isFreshNewPage { app.actions.removeTab(fresh, userInitiated: false, canUndo: false) }
    let main = try ctx.unwrap(app.actions.createTab(in: ws, url: try ctx.fixture(page), switchToTab: true, placement: .end),
                              "main page")
    _ = try await ctx.readyBrowser(d, w, main.id.uuidString)
    ctx.metric("rig.workspace_pages", Double(ws.tabs.count), unit: "count")
    let side = try ctx.unwrap(app.actions.createTab(in: ws, url: try ctx.fixture("/perf/shell-static.html", ["n": "side"]),
                                                    switchToTab: true, displayInSideView: true), "side page")
    app.effects.setSplitScreen(open: true)
    try await ctx.waitUntil("the side page shows", timeout: 15) {
      guard let b = app.runtime.browser(for: side) else { return false }
      return b.view.window === w && !b.state.isLoading
    }
    try ctx.require(ws.secondaryTab === side, "the side page is the workspace's side page")
    app.effects.setSplitScreen(open: false)
    let content = try ctx.unwrap(w.contentView, "content view")
    ShellPerfCounters.enabled = true
    ctx.onCleanup {
      ShellPerfCounters.enabled = false
      ShellPerfCounters.reset()
      app.effects.setSplitScreen(open: false)
      restore()
    }
    let rig = Rig(ctx: ctx, d: d, w: w, app: app, env: env, content: content, main: main, side: side, mainID: main.id.uuidString,
                  startWorkspace: startWorkspace, startPage: startPage)
    await rig.home()
    rig.parkPointer()
    try ctx.require(rig.isHome, "the shell is at rest before measuring")
    ctx.log("display \(String(format: "%.2f", 1000.0 / Double(max(30, w.screen?.maximumFramesPerSecond ?? 60)))) ms budget, scale \(w.backingScaleFactor), window \(Int(w.frame.width))×\(Int(w.frame.height)), sidebar \(Int(app.sidebar.liveResizeWidth ?? app.layout.savedLeftPanelWidth)) pt, load \(String(format: "%.1f", loadAverage())), thermal \(ProcessInfo.processInfo.thermalState.rawValue)")
    ctx.metric("rig.window_width", Double(w.frame.width), unit: "pt")
    ctx.metric("rig.window_height", Double(w.frame.height), unit: "pt")
    ctx.metric("rig.load_1min", loadAverage(), unit: "count")
    // A/B runs must match on this (`--e2e-frames=off` or `--ui-anchors=off`: no probe views in the window).
    ctx.metric("rig.e2e_frames_off", UIAnchors.enabled ? 0 : 1, unit: "count")
    return rig
  }

  /// Waits until the shell, busy since `since` (an action's input), has done nothing for 4 frames (no root layout, page
  /// resize, table rebuild, or native motion still running: `ShellPerfCounters.motionUntil`), at most `limit` s from
  /// `since`. Activity from before `since` doesn't count (a key press changes state at once and the shell lays out on the
  /// next turn: "quiet since the last layout" alone returned before the first frame). Nothing at all within `grace` = an
  /// action with no shell work: returns `since`. Returns when it was last busy, or nil if it never went quiet.
  @discardableResult
  static func settle(_ ctx: E2EContext, since: CFTimeInterval, limit: TimeInterval = 3, grace: TimeInterval = 0.25) async -> CFTimeInterval? {
    let deadline = since + limit
    // Quiet is counted in turns the main thread really got, not in seconds: a stall right after the press (work that
    // touches no counter) passes the wall-clock test while the animation is still to come.
    var quietTurns = 0
    var seen = ShellPerfCounters.lastActivity
    while CACurrentMediaTime() < deadline {
      await ctx.sleep(0.016)
      let now = CACurrentMediaTime()
      let last = ShellPerfCounters.lastActivity
      if last != seen || now < ShellPerfCounters.motionUntil { quietTurns = 0; seen = last; continue }
      quietTurns += 1
      guard quietTurns >= 4 else { continue }
      if last > since { return last }
      if now - since > grace { return since }
    }
    return nil
  }

  /// One pair, each step waited on and settled (warm-ups, memory cycles). False if a step didn't reach its state.
  @discardableResult
  static func cycle(_ rig: Rig, _ action: Action) async -> Bool {
    let ctx = rig.ctx
    if action.clearsFocusForth { rig.w.makeFirstResponder(nil) }
    let t0 = CACurrentMediaTime()
    await action.forth()
    let forth = await ctx.poll(timeout: 3) { action.isForth() }
    await settle(ctx, since: t0)
    if action.clearsFocusBack { rig.w.makeFirstResponder(nil) }
    let t1 = CACurrentMediaTime()
    await action.back()
    let back = await ctx.poll(timeout: 3) { action.isBack() }
    await settle(ctx, since: t1)
    return forth && back
  }

  /// The Mac's 1-minute load average (other threads' builds share it).
  static func loadAverage() -> Double {
    var load = [Double](repeating: 0, count: 3)
    return getloadavg(&load, 3) > 0 ? load[0] : -1
  }

  /// Less of the Mac idle than this through a trial (other threads' builds, renders and runs share its 8 cores) and the
  /// trial measures the scheduler, not the app: invalid. The app's own work counts as busy, so an animation alone stays
  /// far above it.
  static let leastIdle = 0.35

  @MainActor struct Counters {
    var rootLayouts = 0, rootLayoutMs = 0.0, rowLayouts = 0, rowLayoutMs = 0.0
    var pageFrameWrites = 0, pageResizes = 0, attaches = 0, tableRebuilds = 0, tableRebuildMs = 0.0
    var events = 0, cursorInvalidations = 0, mouseMoves = 0, cursorUpdates = 0
    static func now() -> Counters {
      Counters(rootLayouts: SidebarCellCounters.rootLayouts, rootLayoutMs: SidebarCellCounters.rootLayoutMs,
               rowLayouts: SidebarCellCounters.layouts, rowLayoutMs: SidebarCellCounters.layoutMs,
               pageFrameWrites: ShellPerfCounters.pageFrameWrites, pageResizes: ShellPerfCounters.pageResizes,
               attaches: ShellPerfCounters.browserAttaches, tableRebuilds: ShellPerfCounters.tableRebuilds,
               tableRebuildMs: ShellPerfCounters.tableRebuildMs, events: ShellPerfCounters.events.values.reduce(0, +),
               cursorInvalidations: ShellPerfCounters.cursorRectInvalidations,
               mouseMoves: ShellPerfCounters.events[NSEvent.EventType.mouseMoved.rawValue] ?? 0,
               cursorUpdates: ShellPerfCounters.events[NSEvent.EventType.cursorUpdate.rawValue] ?? 0)
    }
    static func - (a: Counters, b: Counters) -> Counters {
      Counters(rootLayouts: a.rootLayouts - b.rootLayouts, rootLayoutMs: a.rootLayoutMs - b.rootLayoutMs,
               rowLayouts: a.rowLayouts - b.rowLayouts, rowLayoutMs: a.rowLayoutMs - b.rowLayoutMs,
               pageFrameWrites: a.pageFrameWrites - b.pageFrameWrites, pageResizes: a.pageResizes - b.pageResizes,
               attaches: a.attaches - b.attaches, tableRebuilds: a.tableRebuilds - b.tableRebuilds,
               tableRebuildMs: a.tableRebuildMs - b.tableRebuildMs, events: a.events - b.events,
               cursorInvalidations: a.cursorInvalidations - b.cursorInvalidations, mouseMoves: a.mouseMoves - b.mouseMoves,
               cursorUpdates: a.cursorUpdates - b.cursorUpdates)
    }
  }

  struct Trial {
    var valid = true
    var reason = ""
    /// Frame debt / worst frame / hitches in the fixed window (50 ms before input → 1.5 s after) and to the settle.
    var debt = 0.0, worst = 0.0, hitches = 0, debtToSettle = 0.0
    /// Input → the model state seen, input → the shell quiet again (ms).
    var toState = 0.0, toSettle = 0.0
    var dispatchMs = 0.0
    var mainCPU: Double?
    var counters = Counters()
    var load = 0.0
    /// The share of all cores idle through the trial.
    var idle = 0.0
    /// What the eye gets: input → the first frame the main page's card has moved (2 % of its travel), and how many frames
    /// show it between 5 % and 95 % of the way (fastSnap is 86 % there after 4 frames: a slow first frame leaves few).
    /// nil when the card doesn't move (⌘T, the control).
    var firstMoveMs: Double?
    var framesInFlight: Int?
  }

  /// The main page's container in window coordinates, per display callback (`E2EFrameTimer.onTick`), while armed.
  @MainActor final class CardTrack {
    private(set) var samples: [(t: CFTimeInterval, r: CGRect)] = []
    weak var view: NSView?
    var armed = false
    init() { samples.reserveCapacity(4000) }
    func tick(_ t: CFTimeInterval) {
      guard armed, let v = view, samples.count < 4000 else { return }
      samples.append((t, v.convert(v.bounds, to: nil)))
    }
    func start() { samples.removeAll(keepingCapacity: true); armed = true }
    func stop() { armed = false }

    /// Progress along the edge that moved most, from the first sample to the last.
    func flight(input: CFTimeInterval) -> (firstMoveMs: Double, framesInFlight: Int)? {
      guard let a = samples.first?.r, let b = samples.last?.r else { return nil }
      let edges: [(CGRect) -> CGFloat] = [{ $0.minX }, { $0.maxX }, { $0.minY }, { $0.maxY }]
      guard let edge = edges.max(by: { abs($0(b) - $0(a)) < abs($1(b) - $1(a)) }), abs(edge(b) - edge(a)) >= 4 else { return nil }
      let from = edge(a), travel = edge(b) - edge(a)
      var first: Double?, inFlight = 0
      for s in samples where s.t >= input {
        let p = (edge(s.r) - from) / travel
        if first == nil, p > 0.02 { first = (s.t - input) * 1000 }
        if p > 0.05, p < 0.95 { inFlight += 1 }
      }
      return first.map { ($0, inFlight) }
    }
  }

  /// Runs one direction of `action` with `timer` already recording; leaves the shell settled.
  static func trial(_ rig: Rig, _ timer: E2EFrameTimer, _ act: @MainActor () async -> Void, reached: @MainActor () -> Bool,
                    clearsFocus: Bool, track: CardTrack? = nil) async -> Trial {
    let ctx = rig.ctx
    var t = Trial()
    track?.view = rig.app.runtime.browser(for: rig.main)?.view.superview
    track?.start()
    defer { track?.stop() }
    if clearsFocus { rig.w.makeFirstResponder(nil) }
    t.load = loadAverage()
    let ticks0 = ShellPerfResources.cpuTicks()
    if !NSApp.isActive || !rig.w.isKeyWindow || !rig.w.isVisible {
      t.valid = false
      t.reason = "the window isn't key in the active app (another app's alert?)"
    } else if E2EAgentMarks.shown() {
      t.valid = false
      t.reason = "an agent's mark is on a page (its glow drives the shell)"
    }
    await ctx.sleep(0.05)
    let c0 = Counters.now()
    let cpu0 = ShellPerfResources.threadCPUms()
    let input = CACurrentMediaTime()
    await act()
    let dispatched = CACurrentMediaTime()
    t.dispatchMs = (dispatched - input) * 1000
    var stateAt: CFTimeInterval?
    let deadline = input + 3
    while CACurrentMediaTime() < deadline {
      if reached() { stateAt = CACurrentMediaTime(); break }
      await ctx.sleep(0.005)
    }
    guard let stateAt else {
      t.valid = false
      t.reason = "state not reached in 3 s"
      _ = await settle(ctx, since: input)
      return t
    }
    t.toState = (stateAt - input) * 1000
    let quiet = await settle(ctx, since: input)
    if quiet == nil, t.valid { t.valid = false; t.reason = "not quiet within 3 s" }
    let settledAt = quiet ?? CACurrentMediaTime()
    t.toSettle = (max(settledAt, stateAt) - input) * 1000
    let fixedEnd = input + 1.5
    while CACurrentMediaTime() < fixedEnd + 2.0 / 60 { await ctx.sleep(0.016) }
    t.mainCPU = cpu0.flatMap { a in ShellPerfResources.threadCPUms().map { $0 - a } }
    t.counters = Counters.now() - c0
    let fixed = timer.intervals(from: input - 0.05, to: fixedEnd)
    t.debt = timer.debt(fixed)
    t.worst = fixed.max() ?? 0
    t.hitches = fixed.filter { $0 > timer.refreshMs * 1.5 }.count
    t.debtToSettle = timer.debt(timer.intervals(from: input - 0.05, to: max(settledAt, stateAt) + 2.0 / 60))
    if let flight = track?.flight(input: input) {
      t.firstMoveMs = flight.firstMoveMs
      t.framesInFlight = flight.framesInFlight
    }
    if !reached(), t.valid { t.valid = false; t.reason = "state undone before the window ended" }
    // Someone moved the Mac's pointer: the cost under a still pointer wasn't what this trial measured.
    if t.counters.mouseMoves > 0, t.valid { t.valid = false; t.reason = "the pointer moved (\(t.counters.mouseMoves) moves)" }
    // Again after the window: an alert taking the front during it; and how busy the whole Mac was through it.
    t.idle = ShellPerfResources.idleFraction(ticks0, ShellPerfResources.cpuTicks()) ?? 0
    if t.valid, !NSApp.isActive || !rig.w.isKeyWindow {
      t.valid = false; t.reason = "the window stopped being key during the trial"
    } else if t.valid, t.idle < leastIdle {
      t.valid = false; t.reason = String(format: "Mac busy (%.0f %% idle, load %.0f)", t.idle * 100, t.load)
    }
    return t
  }

  // MARK: core

  static func core(_ ctx: E2EContext) async throws {
    let rig = try await rig(ctx)
    let actions = rig.actions
    // Warm-up: 3 pairs each (first-use costs: the cheat sheet's view, the Lazy Search model, the side browser's layers).
    for action in actions {
      for _ in 0..<3 { await cycle(rig, action) }
      await rig.home()
    }
    var results: [String: [Trial]] = [:], invalidResults: [String: [Trial]] = [:]
    var invalid: [String] = []
    let blocks = 2, pairsPerBlock = 3
    for block in 0..<blocks {
      await rig.home()
      rig.parkPointer()
      let timer = E2EFrameTimer()
      let track = CardTrack()
      timer.onTick = { track.tick($0) }
      timer.start(on: rig.content, capacity: 60 * 60 * 6)
      // Each block in another order (the same on every build: a fixed rotation).
      let order = actions.indices.map { actions[($0 + block * 2) % actions.count] }
      for action in order {
        for pair in 0..<pairsPerBlock {
          await rig.home()
          let forth = await trial(rig, timer, action.forth, reached: action.isForth, clearsFocus: action.clearsFocusForth, track: track)
          let back = await trial(rig, timer, action.back, reached: action.isBack, clearsFocus: action.clearsFocusBack, track: track)
          for (dir, t) in [("forth", forth), ("back", back)] {
            let key = "\(action.name).\(dir)"
            ctx.log(String(format: "block %d pair %d %@: %@debt %.0f ms (to settle %.0f), worst %.0f ms, %d hitches, state %.0f ms, settle %.0f ms, dispatch %.1f ms, main CPU %@, root layouts %d (%.1f ms), row layouts %d (%.1f ms), page resizes %d, rebuilds %d, events %d (cursor updates %d), cursor-rect invalidations %d, load %.1f, idle %.0f %%, first move %@, frames in flight %@",
                           block + 1, pair + 1, key, t.valid ? "" : "INVALID (\(t.reason)) ", t.debt, t.debtToSettle, t.worst, t.hitches,
                           t.toState, t.toSettle, t.dispatchMs, t.mainCPU.map { String(format: "%.0f ms", $0) } ?? "N/A",
                           t.counters.rootLayouts, t.counters.rootLayoutMs, t.counters.rowLayouts, t.counters.rowLayoutMs,
                           t.counters.pageResizes, t.counters.tableRebuilds, t.counters.events, t.counters.cursorUpdates,
                           t.counters.cursorInvalidations,
                           t.load, t.idle * 100, t.firstMoveMs.map { String(format: "%.0f ms", $0) } ?? "-",
                           t.framesInFlight.map { String($0) } ?? "-"))
            if t.valid { results[key, default: []].append(t) } else {
              invalidResults[key, default: []].append(t)
              invalid.append("\(key) block \(block + 1) pair \(pair + 1): \(t.reason)")
            }
          }
        }
      }
      timer.stop()
    }
    await rig.home()
    for action in actions {
      for dir in ["forth", "back"] {
        let key = "\(action.name).\(dir)"
        let v = results[key] ?? []
        guard !v.isEmpty else { continue }
        ctx.metric("core.\(key).debt_ms", samples: v.map(\.debt))
        ctx.metric("core.\(key).debt_to_settle_ms", samples: v.map(\.debtToSettle))
        ctx.metric("core.\(key).worst_frame_ms", samples: v.map(\.worst))
        ctx.metric("core.\(key).hitches", samples: v.map { Double($0.hitches) }, unit: "count")
        ctx.metric("core.\(key).to_state_ms", samples: v.map(\.toState))
        ctx.metric("core.\(key).to_settle_ms", samples: v.map(\.toSettle))
        ctx.metric("core.\(key).dispatch_ms", samples: v.map(\.dispatchMs))
        let cpu = v.compactMap(\.mainCPU)
        if cpu.count == v.count { ctx.metric("core.\(key).main_cpu_ms", samples: cpu) } else { ctx.log("core.\(key).main_cpu_ms: N/A") }
        ctx.metric("core.\(key).root_layouts", samples: v.map { Double($0.counters.rootLayouts) }, unit: "count")
        ctx.metric("core.\(key).root_layout_ms", samples: v.map(\.counters.rootLayoutMs))
        ctx.metric("core.\(key).row_layouts", samples: v.map { Double($0.counters.rowLayouts) }, unit: "count")
        ctx.metric("core.\(key).row_layout_ms", samples: v.map(\.counters.rowLayoutMs))
        ctx.metric("core.\(key).events", samples: v.map { Double($0.counters.events) }, unit: "count")
        ctx.metric("core.\(key).cursor_updates", samples: v.map { Double($0.counters.cursorUpdates) }, unit: "count")
        ctx.metric("core.\(key).cursor_rect_invalidations", samples: v.map { Double($0.counters.cursorInvalidations) }, unit: "count")
        ctx.metric("core.\(key).page_resizes", samples: v.map { Double($0.counters.pageResizes) }, unit: "count")
        ctx.metric("core.\(key).table_rebuilds", samples: v.map { Double($0.counters.tableRebuilds) }, unit: "count")
        ctx.metric("core.\(key).load_1min", samples: v.map(\.load), unit: "count")
        ctx.metric("core.\(key).mac_idle", samples: v.map(\.idle), unit: "ratio")
        let moves = v.compactMap(\.firstMoveMs), flights = v.compactMap { $0.framesInFlight.map(Double.init) }
        if !moves.isEmpty { ctx.metric("core.\(key).first_move_ms", samples: moves) }
        if !flights.isEmpty { ctx.metric("core.\(key).frames_in_flight", samples: flights, unit: "count") }
      }
    }
    for line in invalid { ctx.log("invalid trial: \(line)") }
    // Invalid trials' numbers under their own prefix: a run on a busy Mac still shows the shape, never as a result.
    for (key, v) in invalidResults.sorted(by: { $0.key < $1.key }) where !v.isEmpty {
      ctx.metric("core_invalid.\(key).debt_ms", samples: v.map(\.debt))
      ctx.metric("core_invalid.\(key).root_layout_ms", samples: v.map(\.counters.rootLayoutMs))
      ctx.metric("core_invalid.\(key).row_layouts", samples: v.map { Double($0.counters.rowLayouts) }, unit: "count")
    }
    let expected = blocks * pairsPerBlock
    let short = actions.flatMap { a in ["forth", "back"].map { "\(a.name).\($0)" } }.filter { (results[$0]?.count ?? 0) < expected - 1 }
    ctx.expect(short.isEmpty, "each action has at least \(expected - 1) of \(expected) valid trials each way", "\(short); \(invalid)")
  }

  // MARK: dock

  /// The sidebar shown as the left edge shows it (the panel over the page), then docked with its key: the cost of the
  /// dock alone, 12 times after 3 to warm up (the panel's own slide in isn't measured). Before / after a change to how
  /// the panel docks.
  static func dock(_ ctx: E2EContext) async throws {
    let rig = try await rig(ctx)
    let app = rig.app, layout = rig.app.layout
    /// From the docked sidebar: hidden, then shown as the edge shows it, each settled.
    func panelShown() async {
      app.setLeftPanel(showing: false, floating: true)
      _ = await settle(ctx, since: CACurrentMediaTime())
      withAppAnimation(.fastSnap) { layout.showLeftPanel = true }
      app.updateMouseShield()
      _ = await settle(ctx, since: CACurrentMediaTime())
    }
    await rig.home()
    rig.parkPointer()
    for _ in 0..<3 {
      await panelShown()
      rig.press(.toggleLeftPanel)
      _ = await ctx.poll(timeout: 3) { layout.showLeftPanel && !layout.leftPanelFloatingEnabled }
      _ = await settle(ctx, since: CACurrentMediaTime())
    }
    let timer = E2EFrameTimer()
    timer.start(on: rig.content, capacity: 60 * 60 * 4)
    var valid: [Trial] = [], invalid: [String] = []
    for i in 0..<12 {
      await panelShown()
      let t = await trial(rig, timer, { rig.press(.toggleLeftPanel) }, reached: { layout.showLeftPanel && !layout.leftPanelFloatingEnabled },
                          clearsFocus: true)
      ctx.log(String(format: "dock %d: %@debt %.0f ms (to settle %.0f), worst %.0f ms, %d hitches, state %.0f ms, settle %.0f ms, main CPU %@, root layouts %d (%.1f ms), row layouts %d (%.1f ms), page resizes %d, load %.1f, idle %.0f %%",
                     i + 1, t.valid ? "" : "INVALID (\(t.reason)) ", t.debt, t.debtToSettle, t.worst, t.hitches, t.toState, t.toSettle,
                     t.mainCPU.map { String(format: "%.0f ms", $0) } ?? "N/A", t.counters.rootLayouts, t.counters.rootLayoutMs,
                     t.counters.rowLayouts, t.counters.rowLayoutMs, t.counters.pageResizes, t.load, t.idle * 100))
      if t.valid { valid.append(t) } else { invalid.append("dock \(i + 1): \(t.reason)") }
    }
    timer.stop()
    await rig.home()
    if !valid.isEmpty {
      ctx.metric("dock.debt_ms", samples: valid.map(\.debt))
      ctx.metric("dock.debt_to_settle_ms", samples: valid.map(\.debtToSettle))
      ctx.metric("dock.worst_frame_ms", samples: valid.map(\.worst))
      ctx.metric("dock.hitches", samples: valid.map { Double($0.hitches) }, unit: "count")
      ctx.metric("dock.to_settle_ms", samples: valid.map(\.toSettle))
      let cpu = valid.compactMap(\.mainCPU)
      if cpu.count == valid.count { ctx.metric("dock.main_cpu_ms", samples: cpu) } else { ctx.log("dock.main_cpu_ms: N/A") }
      ctx.metric("dock.root_layout_ms", samples: valid.map(\.counters.rootLayoutMs))
      ctx.metric("dock.row_layouts", samples: valid.map { Double($0.counters.rowLayouts) }, unit: "count")
    }
    for line in invalid { ctx.log("invalid trial: \(line)") }
    ctx.expect(valid.count >= 10, "at least 10 of 12 docks are valid trials", "\(invalid)")
  }

  // MARK: resources

  static func resources(_ ctx: E2EContext) async throws {
    let rig = try await rig(ctx)
    let actions = rig.actions.filter { $0.name != "none" }
    for action in actions {   // the same warm-up as `core`
      for _ in 0..<2 { await cycle(rig, action) }
      await rig.home()
    }
    try await quietWindow(rig, "resources.control.before", seconds: 30)
    for action in actions {
      await rig.home()
      rig.parkPointer()
      await ctx.sleep(2)
      let pairs = 10, cadence = 1.5
      let load0 = loadAverage()
      let ticks0 = ShellPerfResources.cpuTicks()
      let active0 = NSApp.isActive && rig.w.isKeyWindow
      let tree0 = ShellPerfResources.tree()
      let cpu0 = ShellPerfResources.threadCPUms()
      let ws = ShellPerfResources.windowServerCPU(seconds: Int(Double(pairs) * cadence * 2))
      let gpu = ShellPerfResources.gpuSampler()
      let start = CACurrentMediaTime()
      var done = 0, overruns = 0
      for i in 0..<(pairs * 2) {
        let forth = i % 2 == 0
        if forth ? action.clearsFocusForth : action.clearsFocusBack { rig.w.makeFirstResponder(nil) }
        await (forth ? action.forth : action.back)()
        let ok = await ctx.poll(timeout: cadence - 0.05) { forth ? action.isForth() : action.isBack() }
        if ok { done += 1 }
        let next = start + Double(i + 1) * cadence
        if CACurrentMediaTime() > next { overruns += 1 }
        while CACurrentMediaTime() < next { await ctx.sleep(0.02) }
      }
      let tree1 = ShellPerfResources.tree()
      let cpu1 = ShellPerfResources.threadCPUms()
      gpu.cancel()
      let gpuSamples = await gpu.value
      let wsCPU = await ws.value
      let load1 = loadAverage()
      let idle = ShellPerfResources.idleFraction(ticks0, ShellPerfResources.cpuTicks()) ?? 0
      let valid = active0 && NSApp.isActive && rig.w.isKeyWindow && idle >= leastIdle && !E2EAgentMarks.shown()
      let prefix = valid ? "resources.\(action.name)" : "resources_invalid.\(action.name)"
      ctx.metric("\(prefix).load_1min", max(load0, load1), unit: "count")
      ctx.metric("\(prefix).mac_idle", idle, unit: "ratio")
      ctx.expect(valid, "resources.\(action.name): the window stayed key, no agent mark, the Mac not busy",
                 String(format: "active %@ → %@, load %.1f → %.1f, idle %.0f %%", active0 ? "yes" : "no", NSApp.isActive ? "yes" : "no",
                        load0, load1, idle * 100))
      let delta = ShellPerfResources.delta(tree0, tree1)
      ShellPerfResources.record(delta, into: ctx, prefix: prefix, perAction: pairs)
      if let a = cpu0, let b = cpu1 { ctx.metric("\(prefix).main_thread_cpu_ms_per_pair", (b - a) / Double(pairs)) }
      if let wsCPU { ctx.metric("\(prefix).windowserver_cpu_pct", wsCPU, unit: "%") } else { ctx.log("\(prefix): WindowServer CPU N/A") }
      if !gpuSamples.isEmpty {
        ctx.metric("\(prefix).gpu_util_pct", samples: gpuSamples, unit: "%")
      }
      ctx.log("\(prefix): \(done)/\(pairs * 2) steps reached, \(overruns) over the \(cadence) s pace")
      ctx.expect(done == pairs * 2, "\(prefix): every step reached its state", "\(done)/\(pairs * 2)")
      if overruns > 0 { ctx.log("\(prefix): CADENCE OVERRUN \(overruns)") }
    }
    await rig.home()
    try await quietWindow(rig, "resources.control.after", seconds: 30)
  }

  /// `seconds` with no input: our processes, WindowServer and the GPU.
  static func quietWindow(_ rig: Rig, _ prefix: String, seconds: Int) async throws {
    let ctx = rig.ctx
    await settle(ctx, since: CACurrentMediaTime())
    let c0 = Counters.now()
    ctx.metric("\(prefix).load_1min", loadAverage(), unit: "count")
    let ticks0 = ShellPerfResources.cpuTicks()
    let tree0 = ShellPerfResources.tree()
    let cpu0 = ShellPerfResources.threadCPUms()
    let ws = ShellPerfResources.windowServerCPU(seconds: seconds)
    let gpu = ShellPerfResources.gpuSampler()
    await ctx.sleep(TimeInterval(seconds))
    let tree1 = ShellPerfResources.tree()
    let cpu1 = ShellPerfResources.threadCPUms()
    gpu.cancel()
    let gpuSamples = await gpu.value
    let wsCPU = await ws.value
    let c = Counters.now() - c0
    let idle = ShellPerfResources.idleFraction(ticks0, ShellPerfResources.cpuTicks()) ?? 0
    ctx.metric("\(prefix).mac_idle", idle, unit: "ratio")
    // A quiet window on a busy Mac still measures the app's own CPU and energy (its processes only), but say so.
    if idle < leastIdle { ctx.log(String(format: "%@: the Mac was busy (%.0f %% idle): WindowServer / GPU numbers include other work", prefix, idle * 100)) }
    ShellPerfResources.record(ShellPerfResources.delta(tree0, tree1), into: ctx, prefix: prefix)
    if let a = cpu0, let b = cpu1 { ctx.metric("\(prefix).main_thread_cpu_ms_per_s", (b - a) / Double(seconds)) }
    if let wsCPU { ctx.metric("\(prefix).windowserver_cpu_pct", wsCPU, unit: "%") } else { ctx.log("\(prefix): WindowServer CPU N/A") }
    if !gpuSamples.isEmpty { ctx.metric("\(prefix).gpu_util_pct", samples: gpuSamples, unit: "%") }
    ctx.metric("\(prefix).root_layouts_per_s", Double(c.rootLayouts) / Double(seconds), unit: "count")
    ctx.metric("\(prefix).root_layout_ms_per_s", c.rootLayoutMs / Double(seconds))
    ctx.metric("\(prefix).row_layouts_per_s", Double(c.rowLayouts) / Double(seconds), unit: "count")
    ctx.metric("\(prefix).page_frame_writes", Double(c.pageFrameWrites), unit: "count")
    if let tree = tree1.procs.first(where: { $0.key.pid == getpid() })?.value {
      ctx.metric("\(prefix).main_footprint_mb", Double(tree.footprint) / 1_048_576, unit: "MB")
    }
  }

  // MARK: idle

  static func idle(_ ctx: E2EContext) async throws {
    let rig = try await rig(ctx)
    let app = rig.app
    try ctx.require(!E2EAgentMarks.shown(), "no agent marks on a page (their glow would drive the shell)")
    // A hidden app's pages must slow down as in a real launch (`scripts/run-e2e.sh` leaves these out for this spec).
    let keepShowing = ProcessInfo.processInfo.arguments.filter {
      ["--disable-backgrounding-occluded-windows", "--disable-renderer-backgrounding", "--disable-background-timer-throttling"].contains($0)
    }
    try ctx.require(keepShowing.isEmpty, "launched without the keep-pages-running flags", "\(keepShowing)")
    await ctx.sleep(20)
    try await quietWindow(rig, "idle.static", seconds: 60)
    // Hidden: the window off screen (⌘H), as when another app covers it.
    NSApp.hide(nil)
    await ctx.sleep(3)
    try await quietWindow(rig, "idle.hidden", seconds: 60)
    NSApp.unhide(nil)
    rig.w.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    try await ctx.waitUntil("the window is key again", timeout: 5) { rig.w.isKeyWindow }
    // The profile's own page: the workspace in front when the test began, its page as it is (before the changing page
    // below, which would keep working behind it).
    if let own = rig.startWorkspace, let page = rig.startPage, page.workspace === own {
      if app.currentWorkspace !== own {
        await rig.d.e2eSelectWorkspace(id: own.id.uuidString)
        try await ctx.waitUntil("the starting workspace is in front", timeout: 5) { app.currentWorkspace === own }
      }
      await rig.d.e2eSelectTab(id: page.id.uuidString)
      try await ctx.waitUntil("the starting page is in front", timeout: 10) { own.primaryTab === page }
      ctx.metric("idle.own.workspace_pages", Double(own.tabs.count), unit: "count")
      await ctx.sleep(20)
      try await quietWindow(rig, "idle.own", seconds: 60)
      if let ws = rig.main.workspace, app.currentWorkspace !== ws { await rig.d.e2eSelectWorkspace(id: ws.id.uuidString) }
      await rig.home()
    } else {
      ctx.log("idle.own: no page was in front when the test began: N/A")
    }
    // A page that never stops changing (its top color too): is it only the page's own process, or does the shell do
    // work as well (the worry: a page change re-renders everything on the glass)? A step of its own, so a failure here
    // is judged on this stretch alone, not on the ⌘H above (the app inactive on purpose).
    try await ctx.step("changing page") {
      let animated = try ctx.unwrap(app.actions.createTab(in: app.currentWorkspace, url: try ctx.fixture("/perf/shell-anim.html"),
                                                          switchToTab: true), "changing page")
      try await ctx.waitUntil("the changing page runs", timeout: 15) {
        guard let b = app.runtime.browser(for: animated) else { return false }
        return b.view.window === rig.w && !b.state.isLoading
      }
      let handle = try ctx.unwrap(app.runtime.browser(for: animated), "changing page's browser")
      await ctx.sleep(5)
      // No count = the page's script never ran (only its CSS spin moves then): a failure, not 0 frames.
      let f0 = try ctx.unwrap(try await ctx.js(handle, "window.__frames").double, "the changing page counts its frames")
      try await quietWindow(rig, "idle.changing", seconds: 60)
      let f1 = try ctx.unwrap(try await ctx.js(handle, "window.__frames").double, "the changing page still counts its frames")
      let frames = f1 - f0
      ctx.metric("idle.changing.page_raf_frames", frames, unit: "count")
      ctx.expect(frames > 1000, "the changing page kept animating through its window (else the window is invalid)", "\(frames)")
      app.actions.removeTab(animated, userInitiated: false, canUndo: false)
    }
  }

  // MARK: memory

  static func memory(_ ctx: E2EContext) async throws {
    let rig = try await rig(ctx)
    let families = rig.actions.filter { $0.name != "cmdT" && $0.name != "none" }
    for action in families {   // warm
      for _ in 0..<2 { await cycle(rig, action) }
    }
    await rig.home()
    // Eight timed pairs first: the drift wait below lasts as long as the 80 pairs will.
    let timing0 = CACurrentMediaTime()
    for i in 0..<8 { await cycle(rig, families[i % families.count]) }
    let perPair = (CACurrentMediaTime() - timing0) / 8
    await rig.home()
    ctx.metric("memory.seconds_per_pair", perPair, unit: "s")
    await ctx.sleep(5)
    checkpoint(rig, "memory.wait.0")
    await ctx.sleep(perPair * 80)
    checkpoint(rig, "memory.wait.end")
    var pairs = 0, failed = 0
    let marks: Set<Int> = [20, 40, 80]
    checkpoint(rig, "memory.pairs.0")
    while pairs < 80 {
      let action = families[pairs % families.count]
      if !(await cycle(rig, action)) { failed += 1 }
      pairs += 1
      if marks.contains(pairs) {
        await rig.home()
        await ctx.sleep(5)
        checkpoint(rig, "memory.pairs.\(pairs)")
      }
    }
    await ctx.sleep(20)
    checkpoint(rig, "memory.pairs.80.plus20s")
    ctx.expect(failed == 0, "every step reached its state", "\(failed) failed")
  }

  /// Footprint and live objects now: main process footprint / resident, our processes by class, browsers, windows, the
  /// main window's CALayer and NSView counts.
  static func checkpoint(_ rig: Rig, _ name: String) {
    let ctx = rig.ctx
    let tree = ShellPerfResources.tree()
    var byClass: [String: (mb: Double, n: Int)] = [:]
    for p in tree.procs.values {
      let cur = byClass[p.cls] ?? (0, 0)
      byClass[p.cls] = (cur.mb + Double(p.footprint) / 1_048_576, cur.n + 1)
    }
    if let main = tree.procs.first(where: { $0.key.pid == getpid() })?.value {
      ctx.metric("\(name).main_footprint_mb", Double(main.footprint) / 1_048_576, unit: "MB")
      ctx.metric("\(name).main_resident_mb", Double(main.resident) / 1_048_576, unit: "MB")
    }
    for (cls, v) in byClass.sorted(by: { $0.key < $1.key }) {
      ctx.metric("\(name).footprint_mb.\(cls)", v.mb, unit: "MB")
      ctx.metric("\(name).processes.\(cls)", Double(v.n), unit: "count")
    }
    ctx.metric("\(name).browsers", Double(rig.app.runtime.tabIDsWithBrowsers.count), unit: "count")
    ctx.metric("\(name).windows", Double(NSApp.windows.count), unit: "count")
    var layers = 0, views = 0
    func countLayers(_ l: CALayer) { layers += 1; l.sublayers?.forEach(countLayers) }
    func countViews(_ v: NSView) { views += 1; v.subviews.forEach(countViews) }
    if let root = rig.w.contentView?.superview ?? rig.w.contentView {
      countViews(root)
      if let layer = root.layer { countLayers(layer) }
    }
    ctx.metric("\(name).layers", Double(layers), unit: "count")
    ctx.metric("\(name).views", Double(views), unit: "count")
  }

  // MARK: command

  static func command(_ ctx: E2EContext) async throws {
    let rig = try await rig(ctx)
    let env = rig.env, app = rig.app
    let cells: [Action] = [
      rig.actions.first { $0.name == "none" }!,
      rig.actions.first { $0.name == "cmdT" }!,
      Action(name: "lazysearch.live", forth: { env.presentLazySearch() }, back: { rig.pressKey(.escape) },
             isForth: { env.modals.modal?.isLazySearch == true }, isBack: { env.modals.modal == nil }, clearsFocusBack: false),
      Action(name: "cmdL", forth: { rig.pressKey(.character("l")!, .command) }, back: { rig.pressKey(.escape) },
             isForth: { env.modals.modal != nil }, isBack: { env.modals.modal == nil }, clearsFocusBack: false),
      Action(name: "newpage.only", forth: { _ = app.newPage(inSide: false) },
             back: { await rig.d.e2eSelectTab(id: rig.mainID) },
             isForth: { app.currentWorkspace?.primaryTab?.isFreshNewPage == true },
             isBack: { rig.ctx.isDisplayed(rig.d, rig.w, rig.mainID) }),
    ]
    for cell in cells {
      for _ in 0..<2 { await cycle(rig, cell) }
      await rig.home()
    }
    let timer = E2EFrameTimer()
    timer.start(on: rig.content, capacity: 60 * 60 * 4)
    for cell in cells {
      var forth: [Trial] = [], back: [Trial] = []
      for _ in 0..<5 {
        await rig.home()
        let f = await trial(rig, timer, cell.forth, reached: cell.isForth, clearsFocus: cell.clearsFocusForth)
        let b = await trial(rig, timer, cell.back, reached: cell.isBack, clearsFocus: cell.clearsFocusBack)
        if f.valid { forth.append(f) } else { ctx.log("\(cell.name).forth INVALID: \(f.reason)") }
        if b.valid { back.append(b) } else { ctx.log("\(cell.name).back INVALID: \(b.reason)") }
        ctx.log(String(format: "%@: forth debt %.0f ms worst %.0f dispatch %.1f ms; back debt %.0f ms worst %.0f", cell.name,
                       f.debt, f.worst, f.dispatchMs, b.debt, b.worst))
      }
      for (dir, v) in [("forth", forth), ("back", back)] where !v.isEmpty {
        ctx.metric("command.\(cell.name).\(dir).debt_ms", samples: v.map(\.debt))
        ctx.metric("command.\(cell.name).\(dir).worst_frame_ms", samples: v.map(\.worst))
        ctx.metric("command.\(cell.name).\(dir).dispatch_ms", samples: v.map(\.dispatchMs))
        ctx.metric("command.\(cell.name).\(dir).root_layout_ms", samples: v.map(\.counters.rootLayoutMs))
      }
    }
    timer.stop()
    await rig.home()
  }

  // MARK: profile

  /// Where the main thread's time goes, per costly action, over 4 pairs of it: the in-app sampler (`MainThreadSampler`,
  /// 1 kHz; no debugger attach, so no Developer Tools prompt on the Mac), saved as `profile-<action>.json` in the test's
  /// artifacts (addresses and symbols only: no page content). A diagnostic run: never mixed with the timed specs.
  static func profile(_ ctx: E2EContext) async throws {
    let rig = try await rig(ctx)
    let actions = rig.actions.filter { ["sidepanel", "split", "focus", "sidebar", "cmdT", "none"].contains($0.name) }
    for action in actions {
      for _ in 0..<2 { await cycle(rig, action) }
      await rig.home()
    }
    for action in actions {
      rig.parkPointer()
      let owners0 = ShellPerfCounters.cursorUpdateOwners
      let sampler = MainThreadSampler()
      sampler.start()
      let start = CACurrentMediaTime()
      let events0 = ShellPerfCounters.events, cursor0 = ShellPerfCounters.cursorRectInvalidations
      for _ in 0..<4 { await cycle(rig, action) }
      sampler.stop()
      let byType = ShellPerfCounters.events.map { ($0.key, $0.value - (events0[$0.key] ?? 0)) }.filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }
      ctx.log("profile \(action.name): events by type (raw: count) \(byType.map { "\($0.0): \($0.1)" }.joined(separator: ", ")); cursor-rect invalidations \(ShellPerfCounters.cursorRectInvalidations - cursor0)")
      let owners = ShellPerfCounters.cursorUpdateOwners.map { ($0.key, $0.value - (owners0[$0.key] ?? 0)) }.filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }
      ctx.log("profile \(action.name): cursor updates by owner \(owners.map { "\($0.0): \($0.1)" }.joined(separator: ", "))")
      let url = ctx.artifactDirectory.appendingPathComponent("profile-\(action.name).json")
      try sampler.report().write(to: url)
      ctx.log(String(format: "profile %@: 4 pairs in %.1f s, %d main-thread samples", action.name, CACurrentMediaTime() - start,
                     sampler.samples))
      ctx.expect(sampler.samples > 1000, "\(action.name): the sampler ran")
      // The tripwire for drawn layers redrawn on every frame of a slide (two fading icons): each redraw of a
      // small drawn layer waited ~9 ms for the render server to free a shared surface. A toggle should wait little.
      let waitPerToggle = Double(sampler.samples(withFrameNamed: "SharedSurfaceGroup14add_subsurface")) / 8
      ctx.metric("profile.\(action.name).surface_wait_ms", waitPerToggle)
      ctx.log(String(format: "profile %@: %.0f ms a toggle waiting for a drawn layer's surface", action.name, waitPerToggle))
      ctx.expect(waitPerToggle <= 20, "\(action.name): no drawn layer waits for a surface on every frame (≤ 20 ms a toggle)",
                 String(format: "%.0f ms", waitPerToggle))
      // And for commits fenced with WindowServer: the drag regions rebuilt, or a child window moved, on
      // every frame of a slide (`MainWindow.installDragRegionHold`, `DewBrowser.setGhostMovesHeld`).
      let fencePerToggle = Double(sampler.samples(withFrameNamed: "_CASCreateFencePort")) / 8
      ctx.metric("profile.\(action.name).fence_wait_ms", fencePerToggle)
      ctx.log(String(format: "profile %@: %.0f ms a toggle in fenced commits", action.name, fencePerToggle))
      ctx.expect(fencePerToggle <= 15, "\(action.name): frames don't wait on WindowServer fences (≤ 15 ms a toggle)",
                 String(format: "%.0f ms", fencePerToggle))
      await rig.home()
    }
  }

  // MARK: calibration

  static func calibration(_ ctx: E2EContext) async throws {
    let rig = try await rig(ctx)
    // 1. A known 120 ms stall on the main thread, between armed callbacks, must show as one long interval.
    let timer = E2EFrameTimer()
    timer.start(on: rig.content, capacity: 4000)
    await ctx.sleep(0.3)
    let stallAt = CACurrentMediaTime()
    let until = stallAt + 0.12
    while CACurrentMediaTime() < until {}
    await ctx.sleep(0.3)
    let around = timer.intervals(from: stallAt - 0.05, to: stallAt + 0.3)
    ctx.metric("calibration.stall_worst_ms", around.max() ?? 0)
    ctx.expect((around.max() ?? 0) >= 110, "a 120 ms stall shows as a ≥110 ms interval", "\(around.map { Int($0) })")
    // And not much more: a longer one means something else held the main thread (a busy Mac: the load below).
    ctx.expect((around.max() ?? 0) <= 120 + 3 * timer.refreshMs, "the stall's interval isn't padded by other work",
               "\(around.map { Int($0) }), load \(loadAverage())")
    // 2. Idle cadence: the display's real budget (a 120 Hz screen running at 60 shows here).
    await ctx.sleep(2)
    let idle = timer.intervals(from: CACurrentMediaTime() - 2, to: CACurrentMediaTime())
    timer.stop()
    let median = idle.sorted()[safeIndex: idle.count / 2] ?? 0
    ctx.metric("calibration.idle_interval_median_ms", median)
    ctx.metric("calibration.refresh_budget_ms", timer.refreshMs)
    ctx.expect(abs(median - timer.refreshMs) < timer.refreshMs * 0.25, "idle callbacks come at the budget the debt is measured against",
               "median \(median) vs budget \(timer.refreshMs)")
    // 3. CPU units: 300 ms of busy main thread by proc_pid_rusage (mach ticks → ns), getrusage and the thread's own clock.
    var ru0 = rusage(), ru1 = rusage()
    getrusage(RUSAGE_SELF, &ru0)
    let tree0 = ShellPerfResources.tree()
    let thread0 = ShellPerfResources.threadCPUms()
    let busyUntil = CACurrentMediaTime() + 0.3
    var x = 0.0
    while CACurrentMediaTime() < busyUntil { x += sin(x) }
    getrusage(RUSAGE_SELF, &ru1)
    let tree1 = ShellPerfResources.tree()
    let thread1 = ShellPerfResources.threadCPUms()
    func ms(_ t: timeval) -> Double { Double(t.tv_sec) * 1000 + Double(t.tv_usec) / 1000 }
    let viaGetrusage = ms(ru1.ru_utime) + ms(ru1.ru_stime) - ms(ru0.ru_utime) - ms(ru0.ru_stime)
    let d = ShellPerfResources.delta(tree0, tree1)
    let viaRusage = d.cpuMs["main"] ?? 0
    ctx.metric("calibration.busy_getrusage_ms", viaGetrusage)
    ctx.metric("calibration.busy_proc_rusage_ms", viaRusage)
    if let a = thread0, let b = thread1 { ctx.metric("calibration.busy_main_thread_ms", b - a) } else { ctx.log("main-thread CPU: N/A") }
    ctx.expect(viaGetrusage > 250 && abs(viaRusage / viaGetrusage - 1) < 0.15, "proc_pid_rusage's CPU agrees with getrusage",
               "\(viaRusage) vs \(viaGetrusage) (x \(x.isNaN))")
    ctx.log("CPU energy counter: \(d.energyAvailable ? String(format: "%.1f mJ for the busy 300 ms", d.energyMJ["main"] ?? 0) : "unsupported (N/A)")")
    // 4. WindowServer over 3 s.
    let ws = await ShellPerfResources.windowServerCPU(seconds: 3).value
    ctx.log("WindowServer CPU over 3 s: \(ws.map { String(format: "%.1f %%", $0) } ?? "N/A")")
    if let ws { ctx.metric("calibration.windowserver_cpu_pct", ws, unit: "%") }
    ctx.expect(ws != nil, "WindowServer's CPU can be read")
    let gpu = ShellPerfResources.gpuSampler()
    await ctx.sleep(4.5)
    gpu.cancel()
    let g = await gpu.value
    ctx.log("GPU samples: \(g)")
  }
}
