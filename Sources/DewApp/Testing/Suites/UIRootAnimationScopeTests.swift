
#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// The shell's animations apply to the parts they move,
/// not to the whole root (`ShellAnimations`). A key-window change re-renders the dim (`KeyWindowDim`), the custom
/// stoplights and the toast layer, not the root, on the same 0.2 s curve. `DEW_ROOT_ANIMATIONS_WHOLE=1` (or
/// `DEW_TOASTS_IN_ROOT=1` and the switches below it, the ladder) keeps them on the whole root as before: run both arms.
/// Counters are a provisional diagnostic, never a score; there's no count of the views an animation moves, so a
/// press logs the root's bodies and layout passes, the pages' resizes, and how many of the parts it follows moved
/// through the animation (frames in flight).
extension UISuites {
  func addRootAnimationScopeTests(_ s: E2ESuite) {
    s.test("root animations: a key-window change fades the dim and the toasts without re-rendering the root",
           timeout: 60, requires: [.shellDriver, .foreground]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let whole = AppState.rootAnimationsWhole
      ctx.log(whole ? "DEW_ROOT_ANIMATIONS_WHOLE=1 (or a later switch of the ladder): the root animates the key change"
                    : "scoped: a key change animates the dim, the stoplights and the toast layer only")
      try await ctx.waitUntil("the window is key", timeout: 3) { NSApp.isActive && w.isKeyWindow && app.isKeyWindow }
      // A toast in the stack: it fades out and back with the window's key state.
      let toastID = "e2e.rootAnimations.key"
      _ = app.toasts.post(Toast(id: toastID, title: "E2E key window", text: "fades with the window", sticky: true))
      ctx.onCleanup { app.toasts.dismiss(id: toastID) }
      await ctx.sleep(0.8)   // its slide-in settles

      let other = NSPanel(contentRect: NSRect(x: w.frame.midX - 120, y: w.frame.midY - 60, width: 240, height: 120),
                          styleMask: [.titled], backing: .buffered, defer: false)
      other.isReleasedWhenClosed = false
      ctx.onCleanup {
        other.orderOut(nil)
        w.makeKeyAndOrderFront(nil)
      }
      for (name, key) in [("resign", false), ("become", true)] {
        let (bodies, layouts, layoutMs, toastLayouts) =
          (RootView.bodies, SidebarCellCounters.rootLayouts, SidebarCellCounters.rootLayoutMs, ToastHostingView.layouts)
        let dimMark = Self.keyDimFadeMark()
        if key { other.orderOut(nil); w.makeKeyAndOrderFront(nil) } else { other.makeKeyAndOrderFront(nil) }
        try await ctx.waitUntil("the window is \(key ? "key" : "not key") (\(name))", timeout: 3) { app.isKeyWindow == key }
        await ctx.sleep(0.5)   // the 0.2 s fade and its last frames
        let rootBodies = RootView.bodies - bodies
        let rootLayouts = SidebarCellCounters.rootLayouts - layouts
        let toastLayerLayouts = ToastHostingView.layouts - toastLayouts
        ctx.metric("root_animations.key_\(name).root_bodies", Double(rootBodies), unit: "count")
        ctx.metric("root_animations.key_\(name).root_layouts", Double(rootLayouts), unit: "count")
        ctx.metric("root_animations.key_\(name).root_layout_ms", SidebarCellCounters.rootLayoutMs - layoutMs)
        ctx.metric("root_animations.key_\(name).toast_layer_layouts", Double(toastLayerLayouts), unit: "count")
        ctx.log("key \(name) (\(whole ? "whole root" : "scoped")): \(rootBodies) root bodies, \(rootLayouts) root layouts, "
                + "\(toastLayerLayouts) toast layer layouts")
        if whole {
          ctx.expect(rootBodies >= 1, "with the whole-root animations the key change re-renders the root (\(name))",
                     "\(rootBodies) root bodies")
        } else {
          ctx.expect(rootBodies <= 1, "a key change doesn't re-render the root (\(name))", "\(rootBodies) root bodies")
          // The dim still fades, on its own layer.
          Self.expectKeyDimFaded(ctx, since: dimMark, rootLayouts: rootLayouts, name: name)
        }
        if !AppState.toastsInRoot {
          ctx.expect(toastLayerLayouts >= 1, "the toast layer fades with the key change (\(name))",
                     "\(toastLayerLayouts) layer layouts")
        }
      }
      ctx.expect(app.toasts.toasts.contains { $0.id == toastID }, "the toast is still in the stack after the window is key again")
    }

    s.test("root animations: a sidebar press — the root's work, and the sidebar, page card and top bar move together on every frame",
           timeout: 180, requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let rig = try await ShellPerf.rig(ctx)
      if !E2EViewFrames.enabled { try ctx.skip("--e2e-frames=off: the sidebar and top bar have no frames to follow") }
      ctx.log(AppState.rootAnimationsWhole ? "DEW_ROOT_ANIMATIONS_WHOLE=1 (or a later switch of the ladder): whole root" : "scoped")
      let app = rig.app
      for round in 1...3 {
        try await RootAnimationScope.follow(rig, "sidebar_hide", round: round, press: { rig.press(.toggleLeftPanel) },
                                            reached: { !app.layout.showLeftPanel })
        try await RootAnimationScope.follow(rig, "sidebar_show", round: round, press: { rig.press(.toggleLeftPanel) },
                                            reached: { app.layout.showLeftPanel })
      }
      await rig.home()
    }
  }
}

private final class Samples { var rows: [[NSRect?]] = [] }

private struct Track { let name: String; let values: [CGFloat?]; let from: CGFloat; let to: CGFloat }

/// Follows the shell's moving parts through one press, sampled every run-loop turn (as `UIFocusModeResizeTests`).
@MainActor enum RootAnimationScope {
  /// A followed part: its frame in window coordinates, nil when it isn't there.
  struct Part {
    let name: String
    let frame: @MainActor () -> NSRect?
  }

  /// The parts a shell press moves: the sidebar (the docked column or the floating panel), the main page's container
  /// (inside its card), the side page's container while it shows, and the main page's title on the top bar's URL row.
  static func parts(_ rig: ShellPerf.Rig) -> [Part] {
    let app = rig.app, w = rig.w, main = rig.main, side = rig.side, mainID = rig.mainID
    // Each frame as shown on this turn (`shown`): the motions run in Core Animation, whose views take their end frames
    // at once.
    func container(_ tab: BrowserTab) -> NSRect? {
      guard let page = app.runtime.browser(for: tab)?.view, page.window === w, let box = page.superview else { return nil }
      return shown(box.convert(box.bounds, to: nil), of: box)
    }
    func tagged(_ id: String, pastLeftEdge: Bool = false) -> NSRect? {
      E2EViewFrames.tagged(id, in: w, pastLeftEdge: pastLeftEdge).map { shown($0.frame, of: $0.view) }
    }
    func titleWords() -> NSRect? {
      func label(in view: NSView) -> PillTitleLabel? {
        if let label = view as? PillTitleLabel { return label }
        for sub in view.subviews { if let found = label(in: sub) { return found } }
        return nil
      }
      // The tag's view is its probe, in the title's group.
      guard let probe = E2EViewFrames.tagged("topbar.title.\(mainID)", in: w)?.view, let words = label(in: probe.superview ?? probe),
            !words.isHiddenOrHasHiddenAncestor else { return nil }
      return shown(words.convert(words.bounds, to: nil), of: words)
    }
    return [
      Part(name: "card", frame: { container(main) }),
      Part(name: "sidebar", frame: { tagged("sidebar", pastLeftEdge: true) }),
      // The title's words as drawn (its label, in the title's group), not the whole title: the workspace's name before
      // them fades in and out with the sidebar, and its room, gone only once it's faded, would decide what's followed.
      // (`topbar.titleWords` marks where the words end up, at once, not where they're drawn on the way.)
      Part(name: "top_bar", frame: { titleWords() }),
      Part(name: "side_card", frame: { container(side) }),
    ]
  }

  /// Presses, follows every part until the shell settles, and checks that each part that moved went through the motion
  /// (frames between 2 % and 98 % of the way) at the main card's pace: on every sampled turn, each part is within 5 % of
  /// the card's progress (one curve, one timing, the same frames). Logs the root's work per press.
  static func follow(_ rig: ShellPerf.Rig, _ name: String, round: Int, press: @MainActor () -> Void,
                     reached: @MainActor () -> Bool) async throws {
    let ctx = rig.ctx
    let parts = parts(rig)
    let samples = Samples()
    let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 0) { _, _ in
      MainActor.assumeIsolated { samples.rows.append(parts.map { $0.frame() }) }
    }
    rig.w.makeFirstResponder(nil)   // a single-key shortcut isn't typing in the page
    samples.rows.append(parts.map { $0.frame() })
    let before = ShellPerf.Counters.now()
    let bodies = RootView.bodies
    CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    let t0 = CACurrentMediaTime()
    press()
    let got = await ctx.poll(timeout: 3) { reached() }
    await ShellPerf.settle(ctx, since: t0)
    await ctx.sleep(0.1)
    CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
    let counters = ShellPerf.Counters.now() - before
    let rootBodies = RootView.bodies - bodies
    try ctx.require(got, "\(name): the shell reached its state")

    // Each part's coordinate that moved most (an edge or the width), from rest to rest.
    var tracks: [Track] = []
    for (i, part) in parts.enumerated() {
      let rects = samples.rows.map { $0[i] }
      guard let first = rects.first ?? nil, let last = rects.last ?? nil else {
        ctx.log("\(name) #\(round): \(part.name) not on screen at both ends")
        // The title shows with the sidebar and without it: one not found would check nothing.
        ctx.expect(part.name != "top_bar", "\(name) #\(round): the top bar's title is found at both ends")
        continue
      }
      let edges: [(NSRect) -> CGFloat] = [{ $0.minX }, { $0.maxX }, { $0.width }]
      let edge = edges.max { abs($0(last) - $0(first)) < abs($1(last) - $1(first)) }!
      guard abs(edge(last) - edge(first)) >= 4 else { continue }   // it didn't move
      tracks.append(Track(name: part.name, values: rects.map { $0.map(edge) }, from: edge(first), to: edge(last)))
    }
    func progress(_ t: Track, _ i: Int) -> CGFloat? { t.values[i].map { ($0 - t.from) / (t.to - t.from) } }
    let card = tracks.first { $0.name == "card" }
    var animated = 0
    for t in tracks {
      let inFlight = t.values.indices.filter { i in progress(t, i).map { $0 > 0.02 && $0 < 0.98 } ?? false }.count
      if inFlight >= 2 { animated += 1 }
      ctx.metric("root_animations.\(name).\(t.name).frames_in_flight", Double(inFlight), unit: "count")
      ctx.expect(inFlight >= 2, "\(name) #\(round): the \(t.name) moves through the animation, not in one jump",
                 "\(inFlight) frames in flight of \(samples.rows.count) turns")
      guard let card, t.name != card.name else { continue }
      var worst: CGFloat = 0
      for i in t.values.indices { if let p = progress(t, i), let q = progress(card, i) { worst = max(worst, abs(p - q)) } }
      ctx.expect(worst <= 0.05, "\(name) #\(round): the \(t.name) keeps pace with the page card on every frame",
                 String(format: "%.0f %% apart at worst", worst * 100))
    }
    ctx.expect(card != nil, "\(name) #\(round): the page card moved")
    ctx.metric("root_animations.\(name).root_bodies", Double(rootBodies), unit: "count")
    ctx.metric("root_animations.\(name).root_layouts", Double(counters.rootLayouts), unit: "count")
    ctx.metric("root_animations.\(name).root_layout_ms", counters.rootLayoutMs)
    ctx.metric("root_animations.\(name).page_resizes", Double(counters.pageResizes), unit: "count")
    ctx.metric("root_animations.\(name).page_frame_writes", Double(counters.pageFrameWrites), unit: "count")
    ctx.metric("root_animations.\(name).animated_parts", Double(animated), unit: "count")
    ctx.log(String(format: "%@ #%d: %d turns, moved: %@; %d animated; %d root bodies, %d root layouts (%.1f ms), %d page resizes",
                   name, round, samples.rows.count, tracks.map(\.name).joined(separator: ", "), animated, rootBodies,
                   counters.rootLayouts, counters.rootLayoutMs, counters.pageResizes))
  }
}

#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

// UIRootAnimationScopeTests' dim check: the not-key dim (`RootView.KeyDim`) fades its own layer's opacity in Core
// Animation, so the root never lays out for it (0 root layouts is right here). The check is that the fade ran: the
// dim's opacity changed with the key state, on an animation when Allow Animations is on (`AnimationPolicy.app`, as the
// fade is gated), at once when it's off.
extension UISuites {
  /// The dim's counts before the key change.
  @MainActor
  static func keyDimFadeMark() -> RootView.KeyDim.Counts { RootView.KeyDim.counts }

  @MainActor
  static func expectKeyDimFaded(_ ctx: E2EContext, since mark: RootView.KeyDim.Counts, rootLayouts: Int, name: String) {
    let now = RootView.KeyDim.counts
    let changes = now.changes - mark.changes, fades = now.fades - mark.fades
    if AnimationPolicy.app.enabled {
      ctx.expect(fades >= 1, "the dim still fades, on its own layer (\(name))",
                 "\(fades) opacity animations of \(changes) changes, \(rootLayouts) root layouts")
    } else {
      ctx.expect(changes >= 1, "the dim still changes, on its own layer, at once with animations off (\(name))",
                 "\(changes) changes, \(rootLayouts) root layouts")
    }
  }
}

// `RootAnimationScope.parts`' frames: the shell's motions run in Core Animation (`LayerMotion`), so a view's frame is
// its end frame from the motion's first turn and what's on screen is its layers' presentation. The frame as shown: the
// view's layer (or the nearest one above it) through the presentation tree to the root's, across (the parts' x edges
// and width, all the test reads; y stays the frame's), against where its views put it. Not the layer's model through
// the model tree: a slide on a layer above (the sidebar sliding out moves its contents by its sublayer transform, its
// frame staying where it shows until the slide ends) is in that model already, at its end.
extension RootAnimationScope {
  static func shown(_ frame: NSRect, of view: NSView) -> NSRect {
    var holder: NSView? = view
    while let v = holder, v.layer == nil { holder = v.superview }
    guard let holder, let layer = holder.layer, let root = view.window?.contentView?.layer,
          let shownLayer = layer.presentation(), let shownRoot = root.presentation() else { return frame }
    let model = holder.convert(holder.bounds, to: nil)
    let now = shownLayer.convert(shownLayer.bounds, to: shownRoot)
    guard model.width > 0 else { return frame }
    let scale = now.width / model.width
    return NSRect(x: frame.minX + (now.minX - model.minX) + (frame.minX - model.minX) * (scale - 1), y: frame.minY,
                  width: frame.width * scale, height: frame.height)
  }
}
