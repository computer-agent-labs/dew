import AppKit
import DewCore

/// `shell-perf/page resize*`: the docked sidebar's ⌘← both ways, the page's engine resize after the window's commit (the
/// default) or inside the layout (`DEW_PAGE_RESIZE_IN_LAYOUT=1` at launch, through `DEW_E2E_APP_ENV`: run the spec once
/// each way and compare). Per press:
/// - main-thread CPU and wall time from the key to the first commit where the main page's card has moved;
/// - through the motion, the page resizes per frame: the shell's (`ShellPerfCounters.pageResizes`, the page's view) and
///   the engine's (the page's content, the view's only subview, as each commit leaves it);
/// - commits where the content stood at a size its view had left before the frame before (stale for more than one
///   frame): none allowed.
/// At rest after each press the page covers its card and its content is at the page's exact size.
extension ShellPerf {
  /// One run-loop observation of the main page: its card in window coordinates, its view's size, its content's size.
  @MainActor final class PageResizeTrack {
    struct Sample { var t: CFTimeInterval; var card: CGRect; var host: CGSize; var content: CGSize }
    weak var page: NSView?
    var armed = false
    /// The main page as each commit leaves it (what the frame shows): AppKit lays the window out inside Core Animation's
    /// commit observer (order 2,000,000), and the engine's geometry sync runs after it (2,000,001). This observer has the
    /// commit's order too: added after Core Animation's (installed at the app's first frame), it runs right after it.
    private(set) var commits: [Sample] = []
    /// Main-thread CPU (ms) at the first commit whose card differs from `startCard`.
    private(set) var firstMove: (t: CFTimeInterval, cpu: Double?)?
    var startCard: CGRect = .zero
    private var observer: CFRunLoopObserver?

    func sample() -> Sample? {
      guard let page, let content = page.subviews.first else { return nil }
      return Sample(t: CACurrentMediaTime(), card: page.superview.map { $0.convert($0.bounds, to: nil) } ?? .zero,
                    host: page.bounds.size, content: content.frame.size)
    }

    func install() {
      let activities = CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue
      guard let o = CFRunLoopObserverCreateWithHandler(nil, activities, true, 2_000_000, { [weak self] _, _ in
        MainActor.assumeIsolated {
          guard let self, self.armed, self.commits.count < 4000, let s = self.sample() else { return }
          self.commits.append(s)
          if self.firstMove == nil, Self.differs(s.card, self.startCard) {
            self.firstMove = (s.t, ShellPerfResources.threadCPUms())
          }
        }
      }) else { return }
      CFRunLoopAddObserver(CFRunLoopGetMain(), o, .commonModes)
      observer = o
    }

    func remove() {
      if let observer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
      observer = nil
    }

    func start() {
      commits.removeAll(keepingCapacity: true)
      firstMove = nil
      startCard = sample()?.card ?? .zero
      armed = true
    }

    func stop() { armed = false }

    static func differs(_ a: CGRect, _ b: CGRect) -> Bool {
      abs(a.minX - b.minX) >= 0.5 || abs(a.minY - b.minY) >= 0.5 || abs(a.width - b.width) >= 0.5 || abs(a.height - b.height) >= 0.5
    }

    static func differs(_ a: CGSize, _ b: CGSize) -> Bool { abs(a.width - b.width) >= 0.5 || abs(a.height - b.height) >= 0.5 }

    /// The engine's resizes: commits whose content size changed.
    var contentResizes: Int {
      zip(commits, commits.dropFirst()).filter { Self.differs($0.content, $1.content) }.count
    }

    /// Commits whose content matched neither its view's size then nor at the commit before (`rest`: content minus view at
    /// rest, a Chrome window's toolbar).
    func staleTwoPlus(rest: CGSize) -> Int {
      func fits(_ content: CGSize, _ host: CGSize) -> Bool {
        !Self.differs(content, CGSize(width: host.width + rest.width, height: host.height + rest.height))
      }
      var count = 0
      for (i, s) in commits.enumerated() where !fits(s.content, s.host) {
        if i == 0 || !fits(s.content, commits[i - 1].host) { count += 1 }
      }
      return count
    }

    /// Commits whose content didn't match its view's size (one per view resize is the deferral's frame).
    func stale(rest: CGSize) -> Int {
      commits.filter { Self.differs($0.content, CGSize(width: $0.host.width + rest.width, height: $0.host.height + rest.height)) }.count
    }
  }

  static func pageResize(_ ctx: E2EContext) async throws {
    let inLayout = ProcessInfo.processInfo.environment["DEW_PAGE_RESIZE_IN_LAYOUT"] != nil
    ctx.log("page resize \(inLayout ? "inside the layout (DEW_PAGE_RESIZE_IN_LAYOUT=1)" : "after the commit (default)")")
    ctx.metric("page_resize.in_layout", inLayout ? 1 : 0, unit: "count")
    let rig = try await rig(ctx)
    let sidebar = try ctx.unwrap(rig.actions.first { $0.name == "sidebar" }, "the sidebar action")
    let page = try ctx.unwrap(rig.app.runtime.browser(for: rig.main)?.view, "main page view")
    let content = try ctx.unwrap(page.subviews.first, "the page's content (engine container)")
    // At rest: what the content is past its view (0 for a plain page).
    let rest = CGSize(width: content.frame.width - page.bounds.width, height: content.frame.height - page.bounds.height)
    for _ in 0..<3 { await cycle(rig, sidebar) }
    await rig.home()
    rig.parkPointer()

    let track = PageResizeTrack()
    track.page = page
    track.install()
    defer { track.remove() }
    let timer = E2EFrameTimer()
    timer.start(on: rig.content, capacity: 60 * 60 * 2)
    defer { _ = timer.stop() }

    struct Press { var mainMs: Double; var toMoveMs: Double; var frames: Int; var shellResizes: Int; var engineResizes: Int; var stale: Int; var staleTwoPlus: Int }
    var presses: [String: [Press]] = [:]
    var invalid = 0
    for pair in 0..<8 {
      await rig.home()
      for (dir, act, reached, clears) in [("hide", sidebar.forth, sidebar.isForth, sidebar.clearsFocusForth),
                                          ("show", sidebar.back, sidebar.isBack, sidebar.clearsFocusBack)] {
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
                      stale: track.stale(rest: rest), staleTwoPlus: track.staleTwoPlus(rest: rest))
        ctx.log(String(format: "pair %d %@: %@main thread %.1f ms to the first moved commit (%.0f ms), %d frames to settle, page resizes shell %d / engine %d, stale commits %d (2+ frames: %d)",
                       pair + 1, dir, t.valid ? "" : "INVALID (\(t.reason)) ", p.mainMs, p.toMoveMs, p.frames, p.shellResizes,
                       p.engineResizes, p.stale, p.staleTwoPlus))
        // Never more than one frame at a size the page has left, whatever the trial's validity.
        ctx.expect(inLayout || p.staleTwoPlus == 0, "\(dir): the page's content is never two frames behind its view", "\(p.staleTwoPlus) commits")
        // At rest: the page covers its card, and its content is at the page's exact size.
        if let card = page.superview {
          let right = card.bounds.width - page.frame.maxX, bottom = card.bounds.height - page.frame.maxY
          ctx.expect(right <= 0.5 && bottom <= 0.5, "\(dir): the page fills its card at the end", String(format: "right %.1f, bottom %.1f pt", right, bottom))
        }
        let exact = !PageResizeTrack.differs(content.frame.size, CGSize(width: page.bounds.width + rest.width, height: page.bounds.height + rest.height))
        ctx.expect(exact, "\(dir): the page's content has its exact size at the end",
                   "content \(content.frame.size), page \(page.bounds.size)")
        if t.valid, move != nil { presses[dir, default: []].append(p) } else { invalid += 1 }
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
      ctx.metric("\(key).stale_commits", samples: v.map { Double($0.stale) }, unit: "count")
    }
    ctx.metric("page_resize.\(arm).invalid_presses", Double(invalid), unit: "count")
    ctx.expect(invalid <= 4, "most presses measured (window key, Mac idle, the card moved)", "\(invalid) of 16 invalid")
  }
}
