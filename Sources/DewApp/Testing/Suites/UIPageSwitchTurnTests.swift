import AppKit
import DewCore

/// A page switched to (j / k, a row click) is shown in the input's own run-loop pass.
/// The refresh it asks for (`refreshDisplayedTabs(nextTurn:)`) runs in the main run loop's next block slot
/// (`applyBeforeCommit`), so the page is attached, shown and synced with the engine before the window lays out and
/// commits: one frame with the sidebar's highlight. Inputs are posted two ways: held (the up comes later, as a
/// person's) and back to back (the up queued behind the down, as a timing tool posts them: keys at the HID level, as
/// dewprobe does). The old main-actor task (`DEW_PAGE_SWITCH_NEXT_TURN=1`, or a switch earlier on the lane's ladder) is
/// only logged: whether its pass commits before it runs depends on the Mac (a background run: a pass
/// later for back-to-back clicks; a test Mac in front: in time).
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
      let rounds = [(ids[2], ids[0]), (ids[0], ids[1]), (ids[1], ids[2]), (ids[2], ids[0])]
      for backToBack in [false, true] {
        let kind = backToBack ? "back-to-back click" : "click"
        // Each way starts on the page its first round switches from (the held rounds end elsewhere).
        try await ctx.clickRow(d, w, rounds[0].0)
        var passes: [Double] = []
        for (round, (from, to)) in rounds.enumerated() {
          let label = "round \(round + 1) (\(kind))"
          try await ctx.waitUntil("\(label): on the page to switch from", timeout: 5) { ctx.isDisplayed(d, w, from) }
          await ctx.sleep(0.4)   // past the 0.1 s burst rule and the focus pass
          let recorder = PassRecorder(app: app, window: w, runtime: app.runtime)
          if backToBack {
            let f = try ctx.unwrap(await ctx.rowFrame(d, to), "row frame")
            let p = NSPoint(x: f.minX + min(70, f.width / 3), y: f.midY)
            await E2EInput.move(to: p, in: w)
            await ctx.sleep(0.1)
            recorder.start()
            defer { recorder.stop() }
            if let e = E2EInput.mouseEvent(.leftMouseDown, at: p, in: w) { E2EInput.dispatch(e, via: .post) }
            if let e = E2EInput.mouseEvent(.leftMouseUp, at: p, in: w, pressure: 0) { E2EInput.dispatch(e, via: .post) }
            try await ctx.waitUntil("\(label): the clicked page is shown", timeout: 3) { ctx.isDisplayed(d, w, to) }
            await ctx.sleep(0.1)
          } else {
            recorder.start()
            defer { recorder.stop() }
            try await ctx.clickRow(d, w, to)
            try await ctx.waitUntil("\(label): the clicked page is shown", timeout: 3) { ctx.isDisplayed(d, w, to) }
            await ctx.sleep(0.1)
          }
          passes.append(Double(try checkPasses(ctx, recorder, from: from, label: label)))
        }
        ctx.metric("page_switch_turn.\(backToBack ? "click_b2b" : "click")_passes", samples: passes, unit: "passes")
      }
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
      /// The pages as j / k walk them: the list's rows, top to bottom (the model's order can be the other way round).
      var rowY: [String: CGFloat] = [:]
      for id in ctx.order(d, ws.ws) { rowY[id] = try ctx.unwrap(await ctx.rowFrame(d, id), "row frame").midY }
      let walk = rowY.keys.sorted { rowY[$0]! > rowY[$1]! }
      if walk.count != 4 { try ctx.skip("the workspace lists \(walk.count) pages, not four") }
      ctx.log("j walks \(walk.compactMap { id in ws.byName.first { $0.value == id }?.key })")
      try await ctx.clickRow(d, w, walk[0])
      try await ctx.waitUntil("on the first page", timeout: 5) { ctx.isDisplayed(d, w, walk[0]) }
      // The keys printing j and k on the active layout (HID posts carry a key, not a character).
      let layoutID = try ctx.unwrap(E2EInputSources.currentID(), "current keyboard layout")
      let layout = try ctx.unwrap(KeyboardLayoutCharacters(sourceID: layoutID), "\(layoutID)'s key data")
      let jCode = try ctx.unwrap(E2EInputSources.key(printing: "j", on: layout, flags: []), "the key printing j").keyCode
      let kCode = try ctx.unwrap(E2EInputSources.key(printing: "k", on: layout, flags: []), "the key printing k").keyCode

      // Held keys are checked. Back-to-back keys (HID level) are only logged: from the app, they didn't switch on
      // a test Mac (16 Nov, both arms), and the log says whether they reached it at all.
      let keyDowns = PassedCount()
      let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
        MainActor.assumeIsolated { keyDowns.value += 1 }
        return event
      }
      defer { if let monitor { NSEvent.removeMonitor(monitor) } }
      keys: for backToBack in [false, true] {
        let kind = backToBack ? "back to back" : "held"
        var passes: [Double] = [], toPage: [Double] = []
        for (round, key) in ["j", "j", "k", "k", "j", "k"].enumerated() {
          try await ctx.env.ensureForeground(w)
          let from = try ctx.unwrap(d.e2eActiveTabID(), "page shown")
          let i = try ctx.unwrap(walk.firstIndex(of: from), "the page shown is in the list")
          let to = walk[key == "j" ? i + 1 : i - 1]
          let label = "round \(round + 1) (\(key), \(kind))"
          await ctx.sleep(0.4)   // past the 0.1 s burst rule and the focus pass
          // HID keys go to the app in front at that moment: never type into another app.
          if !(NSApp.isActive && w.isKeyWindow) { try ctx.skip("\(label): Dew isn't in front with its window key") }
          let recorder = PassRecorder(app: app, window: w, runtime: app.runtime)
          recorder.start()
          defer { recorder.stop() }
          let posted = ProcessInfo.processInfo.systemUptime
          let downsBefore = keyDowns.value
          if backToBack {
            // At the HID level, down and up with nothing between (dewprobe's hold 0). Posted to the app's queue instead,
            // the key was lost (front run, 16 Nov): the up seems to overtake the down's trip through the page (a guess;
            // whether a real key that fast can hit it is a follow-up).
            let source = CGEventSource(stateID: .hidSystemState)
            for down in [true, false] {
              CGEvent(keyboardEventSource: source, virtualKey: key == "j" ? jCode : kCode, keyDown: down)?.post(tap: .cghidEventTap)
            }
          } else {
            await E2EInput.press(Character(key), in: w)
          }
          if backToBack {
            guard await ctx.poll(timeout: 3, { ctx.isDisplayed(d, w, to) }) else {
              let responder = w.firstResponder.map { String(describing: type(of: $0)) } ?? "nil"
              ctx.log("\(label): didn't switch (not checked): \(keyDowns.value - downsBefore) key-down(s) reached the app, active \(NSApp.isActive), first responder \(responder)")
              break keys
            }
          } else {
            try await ctx.waitUntil("\(label): it shows the \(key == "j" ? "next" : "previous") page", timeout: 3) {
              ctx.isDisplayed(d, w, to)
            }
          }
          await ctx.sleep(0.1)
          recorder.stop()
          passes.append(Double(try checkPasses(ctx, recorder, from: from, label: label)))
          if let shown = recorder.firstShownAfterCommit { toPage.append((shown - posted) * 1000) }
        }
        let tag = backToBack ? "key_b2b" : "key"
        ctx.metric("page_switch_turn.\(tag)_passes", samples: passes, unit: "passes")
        // In-app diagnostic only (posted → the commit carrying the page), never a score. Back to back: from the HID post,
        // so it includes the WindowServer's delivery; held: from the app-queue post.
        ctx.metric("page_switch_turn.\(tag)_to_page_commit_ms", samples: toPage)
      }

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
      defer { CFRunLoopObserverInvalidate(watch) }
      E2EInput.pressNow(.character("j")!, in: w)
      E2EInput.pressNow(.character("j")!, in: w)
      try await ctx.waitUntil("j j shows the page two below", timeout: 3) { ctx.isDisplayed(d, w, last) }
      await ctx.sleep(0.2)
      ctx.expect(!passedAttached.value, "the page passed on the way was never attached")
    }
  }
}

@MainActor private func logArm(_ ctx: E2EContext) {
  if AppState.pageSwitchNextTurn {
    ctx.log("DEW_PAGE_SWITCH_NEXT_TURN=1 (or a switch earlier on the ladder): the old main-actor task; its pass counts are logged, not checked")
  }
}

/// Checks the passes `recorder` saw: the input's first pass is the first whose model shows another page than `from`.
/// New order: by that pass's commit, the page is the main pane's, attached, not hidden and visible to the engine. Old
/// order (`DEW_PAGE_SWITCH_NEXT_TURN=1`): only logged. Returns the number of passes from the input's first to the one
/// whose commit carries the page (1 = the input's own).
@MainActor private func checkPasses(_ ctx: E2EContext, _ recorder: PassRecorder, from: String, label: String) throws -> Int {
  let after = recorder.samples.filter(\.afterCommit)
  let first = try ctx.unwrap(after.firstIndex { $0.model != nil && $0.model != from }, "\(label): a pass with the switch")
  let target = after[first].model
  let shownAt = after[first...].firstIndex { $0.model == target && $0.shown }
  let count = shownAt.map { $0 - first + 1 } ?? 0
  let s = after[first]
  ctx.log("\(label): the input's pass: displayed \(s.displayed == target), attached \(s.attached), engine \(s.engine); page in pass \(count)")
  // Old order: logged only (the pass count is in the line above and the metrics).
  if !AppState.pageSwitchNextTurn {
    ctx.expect(s.displayed == target, "\(label): by the input's own commit, the page is the main pane's")
    ctx.expect(s.attached, "\(label): by the input's own commit, the page is attached in the window and not hidden")
    ctx.expect(s.engine, "\(label): by the input's own commit, the engine has the page on screen")
  }
  return count
}

@MainActor private final class PassedFlag {
  var value = false
}

@MainActor private final class PassedCount {
  var value = 0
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
