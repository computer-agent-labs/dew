#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Captures of a page dragged out of the sidebar (pair vs side page, a folder from a page dropped on
/// another, the carried row shrunk): one real drag held at each target, light and dark, the window with the drag's
/// floating row drawn in (`<state>/<look>-composed`). It checks nothing about the looks.
final class PixelDragTargetsSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("pixel-drag-targets", explicitOnly: true) { s in
      s.summary = "Drag targets: pair with the main page, Side Page, a folder on another page (captures)"
      s.test("drag: pair, side page and folder targets", timeout: 300,
             requires: [.shellDriver, .fixtures, .realEngine, .captures, .foreground]) { ctx in
        try await PixelDragTargets.run(ctx)
      }
    }]
  }
}

@MainActor
enum PixelDragTargets {
  static func run(_ ctx: E2EContext) async throws {
    let r = try await PixelShell.rig(ctx)
    if r.app.rightPanel.showing { r.app.toggleSplitScreen() }
    try await ctx.waitUntil("Side Page closed", timeout: 5) { !r.app.rightPanel.showing }
    let urls = try ["/dew-agent/article.html", "/dew-agent/studio-site.html", "/agents/busy.html", "/dew-agent/tables-tonight.html",
                    "/dew-agent/house-listing.html"].map { try ctx.fixture($0) }
    let (_, tabs) = try await PixelShell.workspace(r, "Weekend", urls)
    // Each page loaded once, so the rows carry their titles and icons; then the first in the main card.
    for id in tabs.reversed() { try await PixelShell.show(r, id) }
    await ctx.sleep(0.4)
    // The shrink as it plays, at 10 times its length (light only).
    r.app.colorScheme = .light
    await ctx.sleep(0.25)
    try await shrinkFrames(r, tabs)
    try await folderFlipFrames(r, tabs)
    // One whole drag per look: the carried row takes the window's look as it's picked up.
    for look in [PixelShell.Look.light, .dark] {
      r.app.colorScheme = look == .light ? .light : .dark
      await ctx.sleep(0.25)
      try await drag(r, tabs, look: look)
    }
    // Two pages selected: the stack shrinks, Side Page takes them, no Attach to, a folder on a row.
    let pages = try [tabs[1], tabs[4]].map { try PixelShell.tab(r, $0) }
    for look in [PixelShell.Look.light, .dark] {
      r.app.colorScheme = look == .light ? .light : .dark
      await ctx.sleep(0.25)
      pages.first?.workspace?.liveState.selection = pages
      await ctx.sleep(0.15)
      if look == .light { try await shrinkFrames(r, tabs, name: "shrink-several") }
      pages.first?.workspace?.liveState.selection = pages
      await ctx.sleep(0.15)
      try await dragSeveral(r, tabs, look: look)
    }
    pages.first?.workspace?.liveState.selection = []
    r.app.colorScheme = r.savedScheme
  }

  /// The selection dragged by its first page: picked up (Side Page only), over Side Page, held on a page's row.
  static func dragSeveral(_ r: PixelShell.Rig, _ tabs: [String], look: PixelShell.Look) async throws {
    let ctx = r.ctx
    let content = try ctx.unwrap(r.w.contentView, "content view")
    let src = try ctx.unwrap(r.d.e2eSidebarRowFrame(tabID: tabs[1]), "dragged row")
    let g = await E2EDragGesture.begin(at: NSPoint(x: src.minX + src.width * 0.3, y: src.midY), in: r.w)
    ctx.onCleanup { await g.release() }
    await g.move(to: NSPoint(x: g.position.x + 14, y: g.position.y - 10), duration: 0.08)
    try await ctx.waitUntil("drag started", timeout: 3) { r.d.e2eDragProjection() != nil }
    try await ctx.waitUntil("Side Page shown", timeout: 3) { r.app.sidebar.dropFrames.splitScreen != nil }
    let carried = r.app.sidebar.tabDrag?.selectedTabs.count ?? 0
    ctx.log("several: \(carried) pages carried; Attach to \(r.app.sidebar.dropFrames.pairCard == nil ? "not shown" : "SHOWN")")
    await g.hover(0.25)
    await shot(r, g, "several-picked-up", look)
    let sideFrame = try ctx.unwrap(r.app.sidebar.dropFrames.splitScreen, "side frame")
    await g.move(to: NSPoint(x: sideFrame.midX, y: content.bounds.height - sideFrame.midY), duration: 0.25)
    try await ctx.waitUntil("over the side target", timeout: 3) { r.app.sidebar.tabDrag?.hoveredTarget == .splitScreen(toSide: true) }
    await shot(r, g, "several-over-side", look)
    let onto = try ctx.unwrap(r.d.e2eSidebarRowFrame(tabID: tabs[3]), "target row")
    await g.move(to: NSPoint(x: onto.minX + onto.width * 0.45, y: onto.midY), duration: 0.25)
    await g.hover(0.25)
    let held = await ctx.poll(timeout: 2, interval: 0.05) { r.app.sidebar.tabDrag?.attachTarget != nil }
    ctx.log("several held on a row: \(held ? "lit" : "not lit")")
    await shot(r, g, "several-over-page", look)
    // Nothing dropped: Esc, then let go.
    await E2EInput.press(.escape, in: r.w)
    await g.move(to: NSPoint(x: src.minX + src.width * 0.3, y: src.midY), duration: 0.2)
    await g.hover(0.2)
    await g.release()
    try await ctx.waitUntil("drag ended", timeout: 3) { r.d.e2eDragProjection() == nil }
    await ctx.sleep(0.2)
  }

  static func drag(_ r: PixelShell.Rig, _ tabs: [String], look: PixelShell.Look) async throws {
    let ctx = r.ctx
    let content = try ctx.unwrap(r.w.contentView, "content view")
    let src = try ctx.unwrap(r.d.e2eSidebarRowFrame(tabID: tabs[1]), "dragged row")

    // Picked up: the row lifts, both targets come in over the page.
    let g = await E2EDragGesture.begin(at: NSPoint(x: src.minX + src.width * 0.3, y: src.midY), in: r.w)
    ctx.onCleanup { await g.release() }
    await g.move(to: NSPoint(x: g.position.x + 14, y: g.position.y - 10), duration: 0.08)
    try await ctx.waitUntil("drag started", timeout: 3) { r.d.e2eDragProjection() != nil }
    try await ctx.waitUntil("both targets shown", timeout: 3) {
      r.app.sidebar.dropFrames.pairCard != nil && r.app.sidebar.dropFrames.splitScreen != nil
    }
    await g.hover(0.25)
    await shot(r, g, "picked-up", look)

    /// A registered drop frame's middle (top-left window coordinates) as a window point.
    func middle(_ f: CGRect) -> NSPoint { NSPoint(x: f.midX, y: content.bounds.height - f.midY) }

    // The pair's area runs on under the side one: its middle is the part left of it.
    let pairFrame = try ctx.unwrap(r.app.sidebar.dropFrames.pairCard, "pair frame")
    let sideFrame = try ctx.unwrap(r.app.sidebar.dropFrames.splitScreen, "side frame")
    var pair = pairFrame
    pair.size.width = max(1, sideFrame.minX - pairFrame.minX)
    await g.move(to: middle(pair), duration: 0.25)
    try await ctx.waitUntil("over the pair target", timeout: 3) { r.app.sidebar.tabDrag?.hoveredTarget == .pairWithMain }
    await shot(r, g, "over-pair", look)

    await g.move(to: middle(sideFrame), duration: 0.25)
    try await ctx.waitUntil("over the side target", timeout: 3) { r.app.sidebar.tabDrag?.hoveredTarget == .splitScreen(toSide: true) }
    await shot(r, g, "over-side", look)

    // Back in the list, held on another page's row: the folder the two would make.
    let onto = try ctx.unwrap(r.d.e2eSidebarRowFrame(tabID: tabs[3]), "target row")
    await g.move(to: NSPoint(x: onto.minX + onto.width * 0.45, y: onto.midY), duration: 0.25)
    await g.hover(0.25)
    let held = await ctx.poll(timeout: 2, interval: 0.05) { r.app.sidebar.tabDrag?.attachTarget != nil }
    ctx.log("held on a row: \(held ? "lit" : "not lit")")
    await shot(r, g, "over-page", look)

    // Nothing dropped: let go in its own place.
    await g.move(to: NSPoint(x: src.minX + src.width * 0.3, y: src.midY), duration: 0.2)
    await g.hover(0.2)
    await g.release()
    try await ctx.waitUntil("drag ended", timeout: 3) { r.d.e2eDragProjection() == nil }
    try await ctx.waitUntil("the page back in its row", timeout: 3) { r.d.e2eSidebarRowFrame(tabID: tabs[1]) != nil }
    await ctx.sleep(0.2)
  }

  /// A drag picked up with motion at 10 times its length: the window with the carried row drawn in, every ~0.2 s for
  /// 3.4 s, as `pixel/drag/shrink/fNN` (`-composed`); let go again in its own place.
  static func shrinkFrames(_ r: PixelShell.Rig, _ tabs: [String], name: String = "shrink") async throws {
    let ctx = r.ctx
    let src = try ctx.unwrap(r.d.e2eSidebarRowFrame(tabID: tabs[1]), "dragged row")
    let factor = Motion.factor
    Motion.factor = factor * 10
    ctx.onCleanup { Motion.factor = factor }
    let start = NSPoint(x: src.minX + src.width * 0.3, y: src.midY)
    let g = await E2EDragGesture.begin(at: start, in: r.w)
    ctx.onCleanup { await g.release() }
    await g.move(to: NSPoint(x: start.x + 14, y: start.y - 10), duration: 0.08)
    let t0 = CACurrentMediaTime()
    for frame in 0..<18 {
      let wait = t0 + Double(frame) * 0.2 - CACurrentMediaTime()
      if wait > 0 { await ctx.sleep(wait) }
      guard let window = E2ECapture.windowImage(r.w) else { continue }
      let panels = NSApp.windows.filter { $0 !== r.w && $0.isVisible && $0.frame.intersects(r.w.frame) && $0.level >= r.w.level }
      if let composed = compose(window, in: r.w, panels: panels), let png = E2ECapture.pngData(composed) {
        ctx.attach(png, name: E2EContext.slug(String(format: "pixel/drag/\(name)/f%02d-composed", frame)) + ".png")
      }
    }
    Motion.factor = factor
    await g.move(to: start, duration: 0.15)
    await g.hover(0.2)
    await g.release()
    try await ctx.waitUntil("drag ended", timeout: 3) { r.d.e2eDragProjection() == nil }
    try await ctx.waitUntil("the page back in its row", timeout: 3) { r.d.e2eSidebarRowFrame(tabID: tabs[1]) != nil }
    await ctx.sleep(0.25)
  }

  /// Held on a page's row with motion at 10 times its length: its icon turning into a folder's, every ~0.15 s for 2.7 s
  /// from the hold, as `pixel/drag/folder-flip/fNN` (`-composed`); let go again in its own place.
  static func folderFlipFrames(_ r: PixelShell.Rig, _ tabs: [String]) async throws {
    let ctx = r.ctx
    let src = try ctx.unwrap(r.d.e2eSidebarRowFrame(tabID: tabs[1]), "dragged row")
    let start = NSPoint(x: src.minX + src.width * 0.3, y: src.midY)
    let g = await E2EDragGesture.begin(at: start, in: r.w)
    ctx.onCleanup { await g.release() }
    await g.move(to: NSPoint(x: start.x + 14, y: start.y - 10), duration: 0.08)
    try await ctx.waitUntil("drag started", timeout: 3) { r.d.e2eDragProjection() != nil }
    await g.hover(0.35)
    let onto = try ctx.unwrap(r.d.e2eSidebarRowFrame(tabID: tabs[3]), "target row")
    let factor = Motion.factor
    Motion.factor = factor * 10
    ctx.onCleanup { Motion.factor = factor }
    await g.move(to: NSPoint(x: onto.minX + onto.width * 0.45, y: onto.midY), duration: 0.3)
    let lit = await ctx.poll(timeout: 2, interval: 0.02) {
      if r.app.sidebar.tabDrag?.attachTarget == nil { await g.hover(0.02) }
      return r.app.sidebar.tabDrag?.attachTarget != nil
    }
    ctx.log("folder flip: held \(lit ? "lit" : "not lit")")
    let t0 = CACurrentMediaTime()
    for frame in 0..<18 {
      let wait = t0 + Double(frame) * 0.15 - CACurrentMediaTime()
      if wait > 0 { await ctx.sleep(wait) }
      guard let window = E2ECapture.windowImage(r.w) else { continue }
      let panels = NSApp.windows.filter { $0 !== r.w && $0.isVisible && $0.frame.intersects(r.w.frame) && $0.level >= r.w.level }
      if let composed = compose(window, in: r.w, panels: panels), let png = E2ECapture.pngData(composed) {
        ctx.attach(png, name: E2EContext.slug(String(format: "pixel/drag/folder-flip/f%02d-composed", frame)) + ".png")
      }
    }
    Motion.factor = factor
    await g.move(to: start, duration: 0.15)
    await g.hover(0.2)
    await g.release()
    try await ctx.waitUntil("drag ended", timeout: 3) { r.d.e2eDragProjection() == nil }
    try await ctx.waitUntil("the page back in its row", timeout: 3) { r.d.e2eSidebarRowFrame(tabID: tabs[1]) != nil }
    await ctx.sleep(0.25)
  }

  /// The window with the drag held, as `pixel/drag/<state>/<look>`, and the same with our panels over it (the carried
  /// row) drawn in, as `…-composed`.
  static func shot(_ r: PixelShell.Rig, _ g: E2EDragGesture, _ state: String, _ look: PixelShell.Look) async {
    // Held still, the drag's pointer posted again so hover logic stays where it is.
    await g.hover(0.35)
    let name = "pixel/drag/\(state)/\(look.rawValue)"
    guard let window = r.ctx.capture(r.w, name) else { return }
    let panels = NSApp.windows.filter { $0 !== r.w && $0.isVisible && $0.frame.intersects(r.w.frame) && $0.level >= r.w.level }
    if let composed = compose(window, in: r.w, panels: panels), let png = E2ECapture.pngData(composed) {
      r.ctx.attach(png, name: E2EContext.slug(name + "-composed") + ".png")
    }
  }

  /// `image` (`window`'s capture) with each panel's own capture drawn over it at its place.
  static func compose(_ image: CGImage, in window: NSWindow, panels: [NSWindow]) -> CGImage? {
    let scale = CGFloat(image.width) / window.frame.width
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let cg = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    cg.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    for panel in panels {
      guard let shot = E2ECapture.windowImage(panel) else { continue }
      let x = (panel.frame.minX - window.frame.minX) * scale, y = (panel.frame.minY - window.frame.minY) * scale
      let s = CGFloat(shot.width) / panel.frame.width
      cg.draw(shot, in: CGRect(x: x, y: y, width: CGFloat(shot.width) * scale / s, height: CGFloat(shot.height) * scale / s))
    }
    return cg.makeImage()
  }
}
