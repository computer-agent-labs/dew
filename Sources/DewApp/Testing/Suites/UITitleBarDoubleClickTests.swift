import AppKit
import DewCore

/// macOS 27's own title-bar double-click (the window frame's double-click gesture) counts two clicks anywhere in the
/// title-bar strip by their own time and place, whichever views took them. Dew's popovers open and close in about 0.1 s
/// (Apple's took about 0.5 s each way), so a button clicked to open its popover and again to close it can land both clicks
/// within the double-click time: the main window must not zoom (or do whatever else "double-click a title bar" is set to)
/// for clicks on its top-bar and sidebar-header buttons.
extension UISuites {
  func addTitleBarDoubleClickTests(_ s: E2ESuite) {
    let shell: Set<E2ERequirement> = [.shellDriver, .fixtures, .foreground]

    s.test("title bar double-click: two quick clicks on the main window's popover buttons (workspace title, its ⋯, the corner +) never zoom it",
           requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let tree = try await ctx.workspace(d, "Double click", tree: [("a", [])])
      let ws = try ctx.unwrap(UUID(uuidString: tree.ws).flatMap { app.library.workspace(withID: $0) }, "workspace")
      ctx.onCleanup { ws.liveState.editingAttribute = nil }
      try await ctx.env.ensureForeground(w)
      await ctx.sleep(0.4)
      let probe = TitleBarDoubleClickProbe(ctx, w)
      probe.describe()

      @MainActor func settings() -> Bool {
        ws.liveState.editingAttribute != nil
          && NSApp.windows.contains { $0 !== w && $0.isVisible && E2EViewFrames.frame("workspaceSettings.name", in: $0) != nil }
      }
      @MainActor func closeSettings() async {
        ws.liveState.editingAttribute = nil
        _ = await ctx.poll(timeout: 2) { !settings() }
      }

      // The workspace title opens Workspace Settings; a click on it again closes them.
      let title = try ctx.unwrap(E2EViewFrames.frame("sidebar.workspaceTitle", in: w), "the workspace title")
      let titleAt = NSPoint(x: title.midX, y: title.midY)
      await E2EInput.hover(to: titleAt, in: w)
      await probe.twice("workspace title", at: titleAt, shown: settings)
      await closeSettings()
      await probe.openThenClose("workspace title", at: titleAt, shown: settings)
      await closeSettings()

      // Its ⋯ (shown while the title is hovered).
      await E2EInput.hover(to: titleAt, in: w)
      if await ctx.poll(timeout: 2, { E2EViewFrames.frame("workspaceTitle.more", in: w) != nil }) {
        await ctx.sleep(0.25)
        let more = try ctx.unwrap(E2EViewFrames.frame("workspaceTitle.more", in: w), "the ⋯")
        let moreAt = NSPoint(x: more.minX + 3, y: more.midY - 9)
        await probe.twice("workspace title ⋯", at: moreAt, shown: settings)
        await closeSettings()
        await E2EInput.hover(to: titleAt, in: w)
        _ = await ctx.poll(timeout: 2) { E2EViewFrames.frame("workspaceTitle.more", in: w) != nil }
        await probe.openThenClose("workspace title ⋯", at: moreAt, shown: settings)
        await closeSettings()
      } else {
        ctx.log("no ⋯ on the hovered title: skipped")
      }

      // The sidebar's corner + (its create menu), with the workspace row on.
      try workspaceRowOn(ctx, app)
      await ctx.sleep(0.4)
      @MainActor func menu() -> Bool { windowShowing("sidebar.createMenu") != nil }
      if let plus = E2EViewFrames.frame("sidebar.create", in: w) {
        let plusAt = NSPoint(x: plus.midX, y: plus.midY)
        await E2EInput.hover(to: plusAt, in: w)
        await probe.twice("corner +", at: plusAt, shown: menu)
        if menu() { await E2EInput.press(.escape, in: windowShowing("sidebar.createMenu")?.0 ?? w) }
        _ = await ctx.poll(timeout: 2) { !menu() }
        await probe.openThenClose("corner +", at: plusAt, shown: menu)
        if menu() { await E2EInput.press(.escape, in: windowShowing("sidebar.createMenu")?.0 ?? w) }
      } else {
        ctx.log("no corner + with the row on: skipped")
      }

      // Control: two single clicks on the top bar's empty strip (each clickCount 1, so the strip's own double-click never
      // fires): whatever happens is macOS's gesture alone. Logged, not checked.
      await probe.control()
    }

  }
}

/// Two clicks on one point of the main window, and what the window did: its frame, zoomed, miniaturized.
@MainActor
private struct TitleBarDoubleClickProbe {
  let ctx: E2EContext
  let w: NSWindow

  init(_ ctx: E2EContext, _ w: NSWindow) {
    self.ctx = ctx
    self.w = w
  }

  /// The title bar's height (the strip above the content layout rect), the double-click time and the frame's gestures.
  func describe() {
    let version = ProcessInfo.processInfo.operatingSystemVersion
    ctx.log("macOS \(version.majorVersion).\(version.minorVersion).\(version.patchVersion), double-click time \(NSEvent.doubleClickInterval) s, "
            + "window \(w.frame), zoomed \(w.isZoomed), title bar \(w.frame.height - w.contentLayoutRect.maxY) pt")
    guard let frame = w.contentView?.superview else { return }
    let content = w.contentView
    func visit(_ view: NSView) -> [String] {
      view.gestureRecognizers.map { "\(type(of: view)): \(type(of: $0)) \($0.action.map(NSStringFromSelector) ?? "-") delegate \($0.delegate.map { "\(type(of: $0))" } ?? "-")" }
        + view.subviews.filter { $0 !== content }.flatMap(visit)
    }
    ctx.log("the window frame's gestures: \(visit(frame))")
  }

  private func place(_ p: NSPoint) -> String {
    let hit = w.contentView?.superview?.hitTest(p).map { "\(type(of: $0))" } ?? "-"
    return "\(Int(w.frame.height - p.y)) pt from the window's top, hit \(hit)"
  }

  /// Leaves the window as it was before (`frame`), out of the dock and unzoomed.
  private func restore(_ frame: NSRect) async {
    if w.isMiniaturized {
      w.deminiaturize(nil)
      _ = await ctx.poll(timeout: 3) { !w.isMiniaturized }
    }
    if w.frame != frame {
      w.setFrame(frame, display: true)
      await ctx.sleep(0.6)
    }
  }

  private func check(_ name: String, _ how: String, before: NSRect, zoomedBefore: Bool, gap: Double, shown: Bool) async {
    await ctx.sleep(1.0)
    let after = w.frame, zoomed = w.isZoomed, mini = w.isMiniaturized
    ctx.log("\(name), \(how): mouse-downs \(Int(gap * 1000)) ms apart; popover open after \(shown); window \(before) → \(after), "
            + "zoomed \(zoomedBefore) → \(zoomed), miniaturized \(mini)")
    ctx.expect(after == before && !mini, "\(name), \(how): the window stays as it was",
               "\(before) → \(after), zoomed \(zoomedBefore) → \(zoomed), miniaturized \(mini)")
    await restore(before)
  }

  /// Open, then close at once: the second click about 200 ms after the first (within the double-click time).
  func twice(_ name: String, at p: NSPoint, shown: @MainActor () -> Bool) async {
    let before = w.frame, zoomedBefore = w.isZoomed
    ctx.log("\(name): \(place(p))")
    let t0 = CACurrentMediaTime()
    await E2EInput.click(at: p, in: w)
    let opened = shown()
    let wait = 0.2 - (CACurrentMediaTime() - t0)
    if wait > 0 { await ctx.sleep(wait) }
    let gap = CACurrentMediaTime() - t0
    await E2EInput.click(at: p, in: w)
    ctx.log("\(name), 200 ms: open after the first click \(opened)")
    await check(name, "200 ms", before: before, zoomedBefore: zoomedBefore, gap: gap, shown: shown())
  }

  /// Open, and as soon as it shows, close (a person clicking again once they see it).
  func openThenClose(_ name: String, at p: NSPoint, shown: @MainActor () -> Bool) async {
    let before = w.frame, zoomedBefore = w.isZoomed
    let t0 = CACurrentMediaTime()
    await E2EInput.click(at: p, in: w)
    let opened = await ctx.poll(timeout: 3) { shown() }
    let gap = CACurrentMediaTime() - t0
    if !opened { ctx.log("\(name): the popover didn't open within 3 s") }
    await E2EInput.click(at: p, in: w)
    await check(name, "once shown", before: before, zoomedBefore: zoomedBefore, gap: gap, shown: shown())
  }

  /// Two single clicks on the top bar's empty strip, 200 ms apart (logged only).
  func control() async {
    guard let frame = w.contentView?.superview else { return }
    let points = stride(from: CGFloat(12), to: CGFloat(40), by: 4).flatMap { down in
      stride(from: w.frame.width / 2, to: w.frame.width - 20, by: 4).map { NSPoint(x: $0, y: w.frame.height - down) }
    }
    guard let p = points.first(where: { frame.hitTest($0) is TopBarChromeNSView }) else {
      ctx.log("control: no empty top-bar strip found")
      return
    }
    let before = w.frame, zoomedBefore = w.isZoomed
    let t0 = CACurrentMediaTime()
    await E2EInput.click(at: p, in: w)
    let wait = 0.2 - (CACurrentMediaTime() - t0)
    if wait > 0 { await ctx.sleep(wait) }
    await E2EInput.click(at: p, in: w)
    await ctx.sleep(1.0)
    ctx.log("control, two single clicks on the empty strip (\(place(p))): window \(before) → \(w.frame), zoomed \(zoomedBefore) → \(w.isZoomed), "
            + "miniaturized \(w.isMiniaturized)")
    await restore(before)
  }
}
