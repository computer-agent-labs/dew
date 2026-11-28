#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

@MainActor private final class Width { var value: CGFloat = 0 }

private struct Press { var mainMs: Double; var toMoveMs: Double; var frames: Int; var shellResizes: Int; var engineResizes: Int; var stale: Int; var staleTwoPlus: Int }

/// `shell-perf/page resize*`: the docked sidebar's ⌘←, focus mode's F and the side panel's C, each both ways (the
/// latency split saw Chromium's resize under the root layout most on F and on C's close), a live resize of the window
/// (its corner dragged) and the split divider dragged, each both ways; the page's engine resize after the window's commit
/// (the default) or inside the layout (`DEW_PAGE_RESIZE_IN_LAYOUT=1` at launch, through `DEW_E2E_APP_ENV`: run the spec
/// once each way and compare). Per press:
/// - main-thread CPU and wall time from the input to the end of the first run-loop pass after the move's geometry sync
///   where the main page's card has moved and the page's content is at the page's size. The sync (order 2,000,001) is
///   asked for when the page's frame changes, at the latest in the commit of the pass whose card first moved, so it has
///   run by the next pass's 2,000,001, in both arms: it sizes the content in the default arm and the ghost window in
///   both. Both arms stop at the end of that next pass at the soonest (order 2,000,002), so they count the same passes
///   (a sync asked before that commit, from an event handler, ran a pass sooner: both arms then count one pass more);
///   the in-layout arm's content is at its size a pass sooner;
/// - through the motion, the page resizes per frame: the shell's (`ShellPerfCounters.pageResizes`, the page's view) and
///   the engine's (the page's content, the view's only subview, as each commit leaves it);
/// - run-loop passes where the content's size differed from its view's just after the commit (`stale`), and from its
///   view's at the pass before too (`stale_two_plus`). These are the views' sizes at each pass, not presented frames: the
///   picture follows the page's ghost window, not this content view. They show the hold works: a p50 of at least 1 per
///   press in the default arm (the content waits for the after-commit sync), 0 inside the layout.
/// At rest after each press the page covers its card and its content is at the page's exact size.
extension ShellPerf {
  /// Run-loop observations of the main page: its card in window coordinates, its view's size, its content's size.
  @MainActor final class PageResizeTrack {
    struct Sample { var t: CFTimeInterval; var card: CGRect; var host: CGSize; var content: CGSize }
    weak var page: NSView?
    var armed = false
    /// What the content is past its view at rest (a Chrome window's toolbar; 0 for a plain page).
    var rest: CGSize = .zero
    /// The main page's views just after each pass's commit: AppKit lays the window out inside Core Animation's commit
    /// observer (order 2,000,000) and the engine's geometry sync runs after it (2,000,001). This observer has the commit's
    /// order too: added after Core Animation's (installed at the app's first frame), it runs right after it.
    private(set) var commits: [Sample] = []
    /// Main-thread CPU (ms) at the end of the first pass after the move's geometry sync (order 2,000,002) whose card
    /// differs from `startCard` and whose content is at the page's size.
    private(set) var firstMove: (t: CFTimeInterval, cpu: Double?)?
    var startCard: CGRect = .zero
    private var observers: [CFRunLoopObserver] = []
    /// The press (`start`) a one-shot observer belongs to.
    private var press = 0
    /// The commit of the pass whose card first moved has been seen, and its geometry sync has run since.
    private var moveSeen = false
    private var afterMoveSync = false

    func sample() -> Sample? {
      guard let page, let content = page.subviews.first else { return nil }
      return Sample(t: CACurrentMediaTime(), card: page.superview.map { $0.convert($0.bounds, to: nil) } ?? .zero,
                    host: page.bounds.size, content: content.frame.size)
    }

    func install() {
      let activities = CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue
      let afterCommit = CFRunLoopObserverCreateWithHandler(nil, activities, true, 2_000_000) { [weak self] _, _ in
        MainActor.assumeIsolated {
          guard let self, self.armed, let s = self.sample() else { return }
          if self.commits.count < 4000 { self.commits.append(s) }
          if !self.moveSeen, Self.differs(s.card, self.startCard) {
            self.moveSeen = true
            self.addEndOfSyncPass()
          }
        }
      }
      let endOfPass = CFRunLoopObserverCreateWithHandler(nil, activities, true, 2_000_002) { [weak self] _, _ in
        MainActor.assumeIsolated {
          guard let self, self.afterMoveSync else { return }
          self.noteFirstMove()
        }
      }
      for o in [afterCommit, endOfPass].compactMap({ $0 }) {
        CFRunLoopAddObserver(CFRunLoopGetMain(), o, .commonModes)
        observers.append(o)
      }
    }

    /// Added during the commit of the pass whose card first moved, where the engine asked for the geometry sync at the
    /// latest: both run from the next pass on (an observer added during a callout isn't called in it), the sync first
    /// (2,000,001).
    private func addEndOfSyncPass() {
      let activities = CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue
      let pressAtMove = press
      let o = CFRunLoopObserverCreateWithHandler(nil, activities, false, 2_000_002) { [weak self] _, _ in
        MainActor.assumeIsolated {
          guard let self, self.press == pressAtMove else { return }
          self.afterMoveSync = true
          self.noteFirstMove()
        }
      }
      if let o { CFRunLoopAddObserver(CFRunLoopGetMain(), o, .commonModes) }
    }

    private func noteFirstMove() {
      guard armed, firstMove == nil, let s = sample() else { return }
      if Self.differs(s.card, startCard), fits(s) {
        firstMove = (s.t, ShellPerfResources.threadCPUms())
      }
    }

    func remove() {
      for o in observers { CFRunLoopRemoveObserver(CFRunLoopGetMain(), o, .commonModes) }
      observers = []
    }

    func start() {
      commits.removeAll(keepingCapacity: true)
      firstMove = nil
      press += 1
      moveSeen = false
      afterMoveSync = false
      let first = sample()
      startCard = first?.card ?? .zero
      // The press's first pass is compared with the page as it stood (not counted as two passes behind).
      if let first { commits.append(first) }
      armed = true
    }

    func stop() { armed = false }

    static func differs(_ a: CGRect, _ b: CGRect) -> Bool {
      abs(a.minX - b.minX) >= 0.5 || abs(a.minY - b.minY) >= 0.5 || abs(a.width - b.width) >= 0.5 || abs(a.height - b.height) >= 0.5
    }

    static func differs(_ a: CGSize, _ b: CGSize) -> Bool { abs(a.width - b.width) >= 0.5 || abs(a.height - b.height) >= 0.5 }

    func fits(_ content: CGSize, _ host: CGSize) -> Bool {
      !Self.differs(content, CGSize(width: host.width + rest.width, height: host.height + rest.height))
    }

    func fits(_ s: Sample) -> Bool { fits(s.content, s.host) }

    /// The engine's resizes: passes whose content size changed.
    var contentResizes: Int {
      zip(commits, commits.dropFirst()).filter { Self.differs($0.content, $1.content) }.count
    }

    /// Passes whose content matched neither its view's size then nor at the pass before.
    var staleTwoPlus: Int {
      var count = 0
      for (i, s) in commits.enumerated() where !fits(s) {
        if i == 0 || !fits(s.content, commits[i - 1].host) { count += 1 }
      }
      return count
    }

    /// Passes whose content didn't match its view's size (after a view resize, until the after-commit sync).
    var stale: Int { commits.filter { !fits($0) }.count }
  }

  /// One motion measured both ways: a shortcut (`Action`) or a drag (the window's corner, the split divider).
  @MainActor struct PageResizeCase {
    var name: String
    var forthName: String
    var backName: String
    var forth: @MainActor () async -> Void
    var back: @MainActor () async -> Void
    var isForth: @MainActor () -> Bool
    var isBack: @MainActor () -> Bool
    var clearsFocusForth: Bool
    var clearsFocusBack: Bool
    var pairs: Int
    /// The shell before the first pair and before each one (`rig.home()`, or the split open for the divider).
    var prepare: @MainActor () async throws -> Void
  }

  static func pageResize(_ ctx: E2EContext) async throws {
    let inLayout = ProcessInfo.processInfo.environment["DEW_PAGE_RESIZE_IN_LAYOUT"] != nil
    ctx.log("page resize \(inLayout ? "inside the layout (DEW_PAGE_RESIZE_IN_LAYOUT=1)" : "after the commit (default)")")
    ctx.metric("page_resize.in_layout", inLayout ? 1 : 0, unit: "count")
    let rig = try await rig(ctx)
    let app = rig.app, w = rig.w
    // name, then the forth and back directions' names
    let actions = try [("sidebar", "hide", "show"), ("focus", "on", "off"), ("sidepanel", "open", "close")].map { name, forth, back in
      (try ctx.unwrap(rig.actions.first { $0.name == name }, "the \(name) action"), forth, back)
    }
    let page = try ctx.unwrap(rig.app.runtime.browser(for: rig.main)?.view, "main page view")
    let content = try ctx.unwrap(page.subviews.first, "the page's content (engine container)")
    // At rest: what the content is past its view (0 for a plain page).
    let rest = CGSize(width: content.frame.width - page.bounds.width, height: content.frame.height - page.bounds.height)
    for (action, _, _) in actions { for _ in 0..<3 { await cycle(rig, action) } }
    await rig.home()
    rig.parkPointer()

    var cases = actions.map { action, forthName, backName in
      PageResizeCase(name: action.name, forthName: forthName, backName: backName, forth: action.forth, back: action.back,
                     isForth: action.isForth, isBack: action.isBack, clearsFocusForth: action.clearsFocusForth,
                     clearsFocusBack: action.clearsFocusBack, pairs: 8, prepare: { await rig.home() })
    }

    // A live resize of the window: its corner dragged narrower, then back, staying above the small-window width (where
    // the sidebar floats). The shell keeps the page larger than its card through a live resize (resized every few steps),
    // so the card's first move comes with no page resize in either arm: for this case the stale and engine resize counts
    // tell the arms apart, not the time to the first move.
    let frame = w.frame
    defer { w.setFrame(frame, display: true) }
    let narrower = min(320, frame.width - LayoutState.smallWindowWidthThreshold - 40)
    if narrower >= 120 {
      cases.append(PageResizeCase(
        name: "window", forthName: "narrower", backName: "wider",
        forth: { _ = await LagInput.dragCorner(of: w, dx: -narrower, dy: 0) },
        back: { _ = await LagInput.dragCorner(of: w, dx: narrower, dy: 0) },
        isForth: { w.frame.width <= frame.width - narrower / 2 }, isBack: { w.frame.width >= frame.width - narrower / 2 },
        clearsFocusForth: false, clearsFocusBack: false, pairs: 4,
        prepare: {
          if abs(w.frame.width - frame.width) >= 0.5 { w.setFrame(frame, display: true) }
          await rig.home()
        }))
    } else {
      ctx.log(String(format: "window: %.0f pt wide, too narrow to drag it 120 pt narrower above the small-window width: not run", frame.width))
    }

    // The split divider dragged 80 pt left, then back (the main page narrower, then wider).
    let side = rig.side
    @MainActor func divider() -> NSPoint? {
      guard let mainCard = page.superview, let sideCard = app.runtime.browser(for: side)?.view.superview else { return nil }
      let m = mainCard.convert(mainCard.bounds, to: nil), s = sideCard.convert(sideCard.bounds, to: nil)
      return NSPoint(x: (m.maxX + s.minX) / 2, y: s.midY)
    }
    // Down, 42 paced drag steps, up, with no pointer move (`trial` takes a move for someone else's hand), as
    // `LagInput.dragCorner` does.
    @MainActor func dragDivider(by dx: CGFloat) async {
      guard let start = divider() else { return }
      if let e = E2EInput.mouseEvent(.leftMouseDown, at: start, in: w) { E2EInput.dispatch(e) }
      await E2EInput.settle(0.05)
      let steps = 42
      for f in 1...steps {
        var t = Double(f) / Double(steps)
        t = t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2
        let p = NSPoint(x: start.x + dx * CGFloat(t), y: start.y)
        if let e = E2EInput.mouseEvent(.leftMouseDragged, at: p, in: w) { E2EInput.dispatch(e) }
        await E2EInput.settle(1.0 / 120)
      }
      let end = NSPoint(x: start.x + dx, y: start.y)
      if let e = E2EInput.mouseEvent(.leftMouseUp, at: end, in: w, pressure: 0) { E2EInput.dispatch(e) }
      await E2EInput.settle(0.05)
    }
    let dividerWidth = Width()   // the side panel's width before each pair
    cases.append(PageResizeCase(
      name: "divider", forthName: "left", backName: "right",
      forth: { await dragDivider(by: -80) }, back: { await dragDivider(by: 80) },
      isForth: { app.rightPanel.width >= dividerWidth.value + 40 },
      isBack: { abs(app.rightPanel.width - dividerWidth.value) < 40 },
      clearsFocusForth: false, clearsFocusBack: false, pairs: 4,
      prepare: {
        await rig.home()
        app.effects.setSplitScreen(open: true)
        try await ctx.waitUntil("the side page shows", timeout: 10) {
          app.rightPanel.showing && app.runtime.browser(for: side)?.view.window === w && divider() != nil
        }
        await ShellPerf.settle(ctx, since: CACurrentMediaTime())
        dividerWidth.value = app.rightPanel.width
      }))

    let track = PageResizeTrack()
    track.page = page
    track.rest = rest
    track.install()
    defer { track.remove() }
    let timer = E2EFrameTimer()
    timer.start(on: rig.content, capacity: 60 * 60 * 2)
    defer { _ = timer.stop() }

    var presses: [String: [Press]] = [:]
    var invalid: [String: Int] = [:]
    for c in cases {
      for pair in 0..<c.pairs {
        try await c.prepare()
        for (dir, act, reached, clears) in [("\(c.name).\(c.forthName)", c.forth, c.isForth, c.clearsFocusForth),
                                            ("\(c.name).\(c.backName)", c.back, c.isBack, c.clearsFocusBack)] {
          var input: CFTimeInterval = 0
          var cpu0: Double?
          track.start()
          let t = await trial(rig, timer, {
            input = CACurrentMediaTime()
            cpu0 = ShellPerfResources.threadCPUms()
            await act()
          }, reached: reached, clearsFocus: clears)
          track.stop()
          let frames = timer.intervals(from: input, to: input + t.toSettle / 1000).count
          let move = track.firstMove
          let p = Press(mainMs: (move?.cpu).flatMap { c in cpu0.map { c - $0 } } ?? -1,
                        toMoveMs: move.map { ($0.t - input) * 1000 } ?? -1, frames: frames,
                        shellResizes: t.counters.pageResizes, engineResizes: track.contentResizes,
                        stale: track.stale, staleTwoPlus: track.staleTwoPlus)
          ctx.log(String(format: "pair %d %@: %@main thread %.1f ms to the end of the pass after the move's geometry sync (%.0f ms), %d frames to settle, page resizes shell %d / engine %d, stale passes %d (2+: %d)",
                         pair + 1, dir, t.valid ? "" : "INVALID (\(t.reason)) ", p.mainMs, p.toMoveMs, p.frames, p.shellResizes,
                         p.engineResizes, p.stale, p.staleTwoPlus))
          // At rest (a turn on: the after-commit sync of the settle pass's resize has run): the page covers its card, and
          // its content is at the page's exact size.
          try? await Task.sleep(nanoseconds: 50_000_000)
          if let card = page.superview {
            let right = card.bounds.width - page.frame.maxX, bottom = card.bounds.height - page.frame.maxY
            ctx.expect(right <= 0.5 && bottom <= 0.5, "\(dir): the page fills its card at the end", String(format: "right %.1f, bottom %.1f pt", right, bottom))
          }
          ctx.expect(track.fits(content.frame.size, page.bounds.size), "\(dir): the page's content has its exact size at the end",
                     "content \(content.frame.size), page \(page.bounds.size)")
          if t.valid, move != nil { presses[dir, default: []].append(p) } else { invalid[c.name, default: 0] += 1 }
        }
      }
    }
    await rig.home()
    let arm = inLayout ? "in_layout" : "after_commit"
    for (dir, v) in presses.sorted(by: { $0.key < $1.key }) {
      let key = "page_resize.\(arm).\(dir)"
      ctx.metric("\(key).main_ms_to_first_move", samples: v.map(\.mainMs))
      ctx.metric("\(key).to_first_move_ms", samples: v.map(\.toMoveMs))
      ctx.metric("\(key).frames", samples: v.map { Double($0.frames) }, unit: "count")
      ctx.metric("\(key).page_resizes", samples: v.map { Double($0.shellResizes) }, unit: "count")
      ctx.metric("\(key).engine_resizes", samples: v.map { Double($0.engineResizes) }, unit: "count")
      ctx.metric("\(key).page_resizes_per_frame", samples: v.map { Double($0.shellResizes) / Double(max(1, $0.frames)) }, unit: "ratio")
      ctx.metric("\(key).engine_resizes_per_frame", samples: v.map { Double($0.engineResizes) / Double(max(1, $0.frames)) }, unit: "ratio")
      ctx.metric("\(key).stale_passes", samples: v.map { Double($0.stale) }, unit: "count")
      ctx.metric("\(key).stale_two_plus_passes", samples: v.map { Double($0.staleTwoPlus) }, unit: "count")
      // The hold works: after the commit the content waits for the geometry sync (default); inside the layout it never
      // does. If the default arm reads 0 the container isn't held and the change does nothing.
      let stale = v.map(\.stale).sorted()[v.count / 2]
      if inLayout {
        ctx.expect(stale == 0, "\(dir): inside the layout the content is never behind its page (p50 stale passes 0)", "p50 \(stale)")
      } else {
        ctx.expect(stale >= 1, "\(dir): the content waits for the after-commit sync (p50 stale passes at least 1)", "p50 \(stale)")
      }
    }
    for c in cases {
      let n = invalid[c.name] ?? 0
      ctx.metric("page_resize.\(arm).\(c.name).invalid_presses", Double(n), unit: "count")
      ctx.expect(n <= c.pairs / 2, "\(c.name): most presses measured (window key, Mac idle, the card moved)", "\(n) of \(2 * c.pairs) invalid")
    }
  }
}
