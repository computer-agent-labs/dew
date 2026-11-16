import AppKit
import DewCore

/// A page switched to (j / k, a row click) is shown in the input's own run-loop pass.
/// The refresh it asks for (`refreshDisplayedTabs(nextTurn:)`) runs first thing in that pass (`applyBeforeCommit`), so
/// the page is attached, shown and synced with the engine before the window lays out and commits: one frame with the
/// sidebar's highlight. `DEW_PAGE_SWITCH_NEXT_TURN=1` (or a switch earlier on the lane's ladder) brings back the
/// main-actor task, which runs after that commit: the page comes a pass later. Each arm checks its own order, so a run
/// of both shows the difference.
extension UISuites {
  func addPageSwitchTurnTests(_ s: E2ESuite) {
    // Clicks reach an inactive app: this one runs in the background too.
    s.test("switch: a page picked in the sidebar shows in the click's own pass (attached, shown and in the engine by its commit)",
           timeout: 90, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let ws = try await ctx.workspace(d, "Page switch click", tree: [("c1", []), ("c2", []), ("c3", [])])
      let ids = try ["c1", "c2", "c3"].map { try ctx.unwrap(ws.byName[$0], "page \($0)") }
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: ws.ws) }
      for id in ids {
        try await ctx.clickRow(d, w, id)
        _ = try await ctx.readyBrowser(d, w, id)
      }
      logArm(ctx)
      var passes: [Double] = []
      for (round, (from, to)) in [(ids[2], ids[0]), (ids[0], ids[1]), (ids[1], ids[2]), (ids[2], ids[0])].enumerated() {
        try await ctx.waitUntil("round \(round + 1): on the page to switch from", timeout: 5) { ctx.isDisplayed(d, w, from) }
        await ctx.sleep(0.4)   // past the 0.1 s burst rule and the focus pass
        let recorder = PassRecorder(app: app, window: w, runtime: app.runtime)
        recorder.start()
        try await ctx.clickRow(d, w, to)
        try await ctx.waitUntil("round \(round + 1): the clicked page is shown", timeout: 3) { ctx.isDisplayed(d, w, to) }
        await ctx.sleep(0.1)
        recorder.stop()
        passes.append(Double(try checkPasses(ctx, recorder, from: from, label: "round \(round + 1) (click)")))
      }
      ctx.metric("page_switch_turn.click_passes", samples: passes, unit: "passes")
    }

    // Keys need the app in front.
    s.test("switch: j and k show the next page in the key's own pass, and a quick j j shows only the last page",
           timeout: 120, requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let ws = try await ctx.workspace(d, "Page switch keys", tree: [("k1", []), ("k2", []), ("k3", []), ("k4", [])])
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: ws.ws) }
      for name in ["k1", "k2", "k3", "k4"] {
        let id = try ctx.unwrap(ws.byName[name], "page \(name)")
        try await ctx.clickRow(d, w, id)
        _ = try await ctx.readyBrowser(d, w, id)
      }
      logArm(ctx)
      /// The pages as j / k walk them (the list's order).
      let walk = ctx.order(d, ws.ws)
      if walk.count != 4 { try ctx.skip("the workspace lists \(walk.count) pages, not four") }
      try await ctx.clickRow(d, w, walk[0])
      try await ctx.waitUntil("on the first page", timeout: 5) { ctx.isDisplayed(d, w, walk[0]) }

      var passes: [Double] = [], toPage: [Double] = []
      for (round, key) in ["j", "j", "k", "k", "j"].enumerated() {
        try await ctx.env.ensureForeground(w)
        let from = try ctx.unwrap(d.e2eActiveTabID(), "page shown")
        let i = try ctx.unwrap(walk.firstIndex(of: from), "the page shown is in the list")
        let to = walk[key == "j" ? i + 1 : i - 1]
        await ctx.sleep(0.4)   // past the 0.1 s burst rule and the focus pass
        let recorder = PassRecorder(app: app, window: w, runtime: app.runtime)
        recorder.start()
        let posted = ProcessInfo.processInfo.systemUptime
        await E2EInput.press(Character(key), in: w)
        try await ctx.waitUntil("round \(round + 1): \(key) shows the \(key == "j" ? "next" : "previous") page", timeout: 3) {
          ctx.isDisplayed(d, w, to)
        }
        await ctx.sleep(0.1)
        recorder.stop()
        passes.append(Double(try checkPasses(ctx, recorder, from: from, label: "round \(round + 1) (\(key))")))
        if let shown = recorder.firstShownAfterCommit { toPage.append((shown - posted) * 1000) }
      }
      ctx.metric("page_switch_turn.key_passes", samples: passes, unit: "passes")
      // In-app diagnostic only (posted → the commit carrying the page), never a score.
      ctx.metric("page_switch_turn.key_to_page_commit_ms", samples: toPage)

      // A quick j j (under 0.1 s apart, a held j): the last page shows, the one passed on the way is never attached.
      let from = try ctx.unwrap(d.e2eActiveTabID(), "page shown")
      let i = try ctx.unwrap(walk.firstIndex(of: from), "the page shown is in the list")
      if i + 2 >= walk.count { try ctx.skip("no two pages below the one shown") }
      let (passed, last) = (walk[i + 1], walk[i + 2])
      let passedBrowser = try ctx.unwrap(d.e2eBrowser(tabID: passed), "browser of the page passed")
      await ctx.sleep(0.4)
      let passedAttached = PassedFlag()
      let watch = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue,
                                                     true, 2_000_100) { _, _ in
        MainActor.assumeIsolated { if passedBrowser.view.window === w { passedAttached.value = true } }
      }!
      CFRunLoopAddObserver(CFRunLoopGetMain(), watch, .commonModes)
      E2EInput.pressNow(.character("j")!, in: w)
      E2EInput.pressNow(.character("j")!, in: w)
      try await ctx.waitUntil("j j shows the page two below", timeout: 3) { ctx.isDisplayed(d, w, last) }
      await ctx.sleep(0.2)
      CFRunLoopObserverInvalidate(watch)
      ctx.expect(!passedAttached.value, "the page passed on the way was never attached")
    }
  }
}

@MainActor private func logArm(_ ctx: E2EContext) {
  if AppState.pageSwitchNextTurn {
    ctx.log("DEW_PAGE_SWITCH_NEXT_TURN=1 (or a switch earlier on the ladder): the page shows after the switch's commit, a pass later (old order); checked as such")
  }
}

/// Checks the passes `recorder` saw: the input's first pass is the first whose model shows another page than `from`.
/// New order: by that pass's commit, the page is the main pane's, attached, not hidden and visible to the engine. Old
/// order (`DEW_PAGE_SWITCH_NEXT_TURN=1`): it isn't attached by that commit, and is by a later one. Returns the number of
/// passes from the input's first to the one whose commit carries the page (1 = the input's own).
@MainActor private func checkPasses(_ ctx: E2EContext, _ recorder: PassRecorder, from: String, label: String) throws -> Int {
  let after = recorder.samples.filter(\.afterCommit)
  let first = try ctx.unwrap(after.firstIndex { $0.model != nil && $0.model != from }, "\(label): a pass with the switch")
  let target = after[first].model
  let shownAt = after[first...].firstIndex { $0.model == target && $0.shown }
  let count = shownAt.map { $0 - first + 1 } ?? 0
  let s = after[first]
  ctx.log("\(label): the input's pass: displayed \(s.displayed == target), attached \(s.attached), engine \(s.engine); page in pass \(count)")
  if AppState.pageSwitchNextTurn {
    ctx.expect(!s.shown, "\(label): old order: the page isn't in the input's own commit (it waits a pass)")
    ctx.expect(count >= 2, "\(label): old order: a later commit carries the page", "\(count)")
  } else {
    ctx.expect(s.displayed == target, "\(label): by the input's own commit, the page is the main pane's")
    ctx.expect(s.attached, "\(label): by the input's own commit, the page is attached in the window and not hidden")
    ctx.expect(s.engine, "\(label): by the input's own commit, the engine has the page on screen")
  }
  return count
}

@MainActor private final class PassedFlag {
  var value = false
}

/// Samples, on every main run-loop pass (`beforeWaiting` / `exit`), just before Core Animation's commit (2,000,000) and
/// just after it, which page the model puts in the main pane and whether that page is displayed, attached and visible
/// to the engine.
@MainActor private final class PassRecorder {
  struct Sample {
    var time: TimeInterval
    var afterCommit: Bool
    var model: String?
    var displayed: String?
    var attached: Bool
    var engine: Bool
    var shown: Bool { displayed == model && attached && engine }
  }

  let app: AppState, window: NSWindow, runtime: TabRuntime
  private(set) var samples: [Sample] = []
  private var observers: [CFRunLoopObserver] = []

  init(app: AppState, window: NSWindow, runtime: TabRuntime) {
    self.app = app
    self.window = window
    self.runtime = runtime
  }

  /// When the first after-commit sample carrying the switched-to page was taken.
  var firstShownAfterCommit: TimeInterval? {
    guard let start = samples.first?.model else { return nil }
    return samples.first { $0.afterCommit && $0.model != start && $0.shown }?.time
  }

  func start() {
    let activities = CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue
    observers = [(false, 1_999_000), (true, 2_000_100)].map { afterCommit, order in
      CFRunLoopObserverCreateWithHandler(nil, activities, true, order) { [weak self] _, _ in
        MainActor.assumeIsolated { self?.sample(afterCommit: afterCommit) }
      }!
    }
    for observer in observers { CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes) }
    sample(afterCommit: true)
  }

  func stop() {
    for observer in observers { CFRunLoopObserverInvalidate(observer) }
    observers = []
  }

  private func sample(afterCommit: Bool) {
    let page = app.mainPaneTab
    let view = page.flatMap { runtime.browser(forTabID: $0.id)?.view }
    samples.append(Sample(time: ProcessInfo.processInfo.systemUptime, afterCommit: afterCommit,
                          model: page?.id.uuidString, displayed: app.displayedPrimaryTab?.id.uuidString,
                          attached: view.map { $0.window === window && !$0.isHiddenOrHasHiddenAncestor } ?? false,
                          engine: page.map { runtime.visibleTabIDs.contains($0.id) } ?? false))
  }
}
