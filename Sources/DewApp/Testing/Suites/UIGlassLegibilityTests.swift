#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Glass legibility: glass on glass is never see-through, so the open workspace row doesn't let the page rows under
/// it read through, nor does any other glass surface. The open workspace row, at rest, held mid-pour and in a
/// window with live glass, is opened over the ink fixture (`Tests/Fixtures/glass/ink.html`: long row titles in the
/// sidebar, a bright page of large black text), light and dark, and may let through no more of that text than Apple's
/// glass does (`E2EGlassLegibility.limit`, calibrated on Apple's glass); the top strip revealed over the top bar too. One table: a new surface is one more
/// `GlassSurface` line. And while it pours out and back, the row is the rest look's tint, never the bare desktop
/// picture.
///
/// Captures are of our own window (`E2ECapture.windowImage`: no screen capture, no Screen Recording prompt); each
/// surface's crop is kept as an artifact (`glass-<surface>-<look>.png`).
extension UISuites {
  /// One surface: how to open it over the ink, and where to measure (a rect inside it, window coordinates,
  /// bottom-left origin) in which window.
  struct GlassSurface {
    let name: String
    /// What's under it (for the log): `rows` (the sidebar's page rows) or `page` (the shown page).
    let over: String
    let open: @MainActor (GlassRig) async throws -> (window: NSWindow, rect: NSRect)
    let close: @MainActor (GlassRig) async throws -> Void
    /// The state the reference is taken in (the text with no surface over it), when closing alone doesn't give it.
    var reference: (@MainActor (GlassRig) async throws -> Void)? = nil

    init(name: String, over: String, open: @escaping @MainActor (GlassRig) async throws -> (window: NSWindow, rect: NSRect),
         close: @escaping @MainActor (GlassRig) async throws -> Void, reference: (@MainActor (GlassRig) async throws -> Void)? = nil) {
      self.name = name; self.over = over; self.open = open; self.close = close; self.reference = reference
    }
  }

  /// What every surface opens on: the shell, a workspace of ink pages, the shown one's browser.
  @MainActor
  final class GlassRig {
    let ctx: E2EContext
    let d: any E2EShellDriving
    let w: NSWindow
    let app: AppState
    let tree: E2ETree
    let tabs: [BrowserTab]
    let page: any BrowserHandle
    let titles: [String]

    init(ctx: E2EContext, d: any E2EShellDriving, w: NSWindow, app: AppState, tree: E2ETree, tabs: [BrowserTab],
         page: any BrowserHandle, titles: [String]) {
      self.ctx = ctx; self.d = d; self.w = w; self.app = app; self.tree = tree; self.tabs = tabs; self.page = page
      self.titles = titles
    }

    /// The text under the glass shown or hidden, nothing else changed: the rows' titles (their override) and the page's
    /// text (`window.ink`).
    func ink(_ on: Bool, rows: Bool) async throws {
      for (tab, title) in zip(tabs, titles) { tab.overriddenTitle = on || !rows ? title : "\u{2800}" }
      _ = try await ctx.js(page, "window.ink(\(on))")
      await ctx.sleep(0.35)
    }

    /// A point over the page, off the sidebar.
    var away: NSPoint {
      let b = w.contentView?.bounds ?? .zero
      return NSPoint(x: b.maxX - 80, y: b.midY)
    }
  }

  static let glassInkTitles = [
    "Garden Club: Seed Swap Directory and Planting Notes",
    "A Field Guide to Birds of the Northern Coast, Volume 2",
    "New Main Page With a Long Title Under the Glass",
    "WMQ Hamburgefonstiv 0123456789 Legibility Probe Row",
    "example.org/p/2100373557139 Long Article Title Now",
    "Bake Sale Signups closed | The Long Announcements",
    "Ferry 1.0 and the Harbour Timetables for Everyone.",
    "Chess Club Leaderboard: Weekly Standings and Notes",
    "Thoughts | Shared Notebooks for the Whole Team Here",
    "The Long Archive of Every Page We Ever Kept Open",
    "Garden Club: Seed Swap Directory and Notes Again",
    "A Field Guide to Ferns and Mosses of the Old Woods",
  ]

  /// The table. A surface that can't be opened in a run (no live backdrop of ours in this build) skips with its reason,
  /// and the run says so.
  func glassSurfaces() -> [GlassSurface] {
    [
      // The open workspace row, at rest: over the page rows.
      GlassSurface(name: "workspace row", over: "rows", open: { rig in
        let row = try rig.ctx.unwrap(rig.app.workspaceRow, "row controller")
        let icon = try await rig.ctx.visibleControl("workspaceRow.toggle", in: rig.w, "the title's icon")
        await E2EInput.hover(to: NSPoint(x: icon.midX, y: icon.midY), in: rig.w)
        await E2EInput.click(at: NSPoint(x: icon.midX, y: icon.midY), in: rig.w)   // a click pins it out
        try await rig.ctx.waitUntil("the row is out and still", timeout: 3) { row.isInteractive }
        await rig.ctx.sleep(0.6)
        return (rig.w, try Self.rowRect(rig))
      }, close: { rig in try await Self.closeRow(rig) }),

      // The same row held mid-way through pouring out (the moving shape, its tiles not yet in): over the page rows.
      GlassSurface(name: "workspace row, opening", over: "rows", open: { rig in
        let row = try rig.ctx.unwrap(rig.app.workspaceRow, "row controller")
        let view = try rig.ctx.unwrap(row.view, "row view")
        view.dripHeldAt = 0.64   // spread almost to the row's shape, tiles fading in, before the still background
        let icon = try await rig.ctx.visibleControl("workspaceRow.toggle", in: rig.w, "the title's icon")
        await E2EInput.hover(to: NSPoint(x: icon.midX, y: icon.midY), in: rig.w)
        await E2EInput.click(at: NSPoint(x: icon.midX, y: icon.midY), in: rig.w)
        try await rig.ctx.waitUntil("the row is pouring out", timeout: 3) { row.isVisible }
        await rig.ctx.sleep(0.6)
        // Its middle, well inside the shape at that time (the spread's ends are still rounding in).
        let r = try Self.rowRect(rig)
        return (rig.w, r.insetBy(dx: r.width * 0.25, dy: min(10, r.height * 0.2)))
      }, close: { rig in
        rig.app.workspaceRow?.view?.dripHeldAt = nil
        await rig.ctx.sleep(0.5)
        try await Self.closeRow(rig)
      }),

      // The same row at rest in a window with live glass (our fallback where the desktop can't be read): no picture to
      // lay under it, so its glass must be live, never clear over the rows.
      GlassSurface(name: "workspace row, live backdrop", over: "rows", open: { rig in
        try await Self.showBackdrop(rig, live: true)
        let row = try rig.ctx.unwrap(rig.app.workspaceRow, "row controller")
        let icon = try await rig.ctx.visibleControl("workspaceRow.toggle", in: rig.w, "the title's icon")
        await E2EInput.hover(to: NSPoint(x: icon.midX, y: icon.midY), in: rig.w)
        await E2EInput.click(at: NSPoint(x: icon.midX, y: icon.midY), in: rig.w)
        try await rig.ctx.waitUntil("the row is out and still", timeout: 3) { row.isInteractive }
        await rig.ctx.sleep(0.6)
        return (rig.w, try Self.rowRect(rig))
      }, close: { rig in
        try await Self.closeRow(rig)
        try await Self.showBackdrop(rig, live: false)
      }, reference: { rig in try await Self.showBackdrop(rig, live: true) }),

      // The sidebar at the top, hidden, its strip revealed from the top edge: over the top bar (the shown page's title,
      // which goes with the rows' titles). The ink pages in one folder, so the strip's middle has no pills of its own.
      GlassSurface(name: "top strip, revealed", over: "rows", open: { rig in
        try await Self.hiddenTopStrip(rig)
        try await rig.ctx.env.ensureForeground(rig.w)
        let content = try rig.ctx.unwrap(rig.w.contentView, "content").bounds
        await E2EInput.hover(to: NSPoint(x: content.midX, y: content.height - 1), in: rig.w)
        try await rig.ctx.waitUntil("the strip revealed from the top edge", timeout: 4) {
          guard let f = E2EViewFrames.frame("sidebar", in: rig.w) else { return false }
          return f.maxY <= content.height && f.maxY >= content.height - 8
        }
        await rig.ctx.sleep(0.6)
        let strip = try rig.ctx.unwrap(E2EViewFrames.frame("sidebar", in: rig.w), "the strip")
        return (rig.w, NSRect(x: strip.minX + strip.width * 0.35, y: strip.minY + 8, width: strip.width * 0.3, height: strip.height - 16))
      }, close: { rig in
        await E2EInput.hover(to: rig.away, in: rig.w)
        rig.app.setLeftPanel(showing: true, floating: false)
        rig.app.sidebarPlacement = .left
        if let folder = FolderLayout.folder(of: rig.tabs[0]) { rig.app.actions.removeFolder(folder) }
        try await rig.ctx.waitUntil("the sidebar back on the left", timeout: 4) {
          (E2EViewFrames.frame("sidebar", in: rig.w)?.height ?? 0) > 200
        }
        await rig.ctx.sleep(0.4)
      }, reference: { rig in try await Self.hiddenTopStrip(rig) }),
    ]
  }

  /// The ink pages (not the pinned ones) in one folder, the sidebar at the top and hidden above the window, the pointer
  /// on the page: the top bar at the window's top, the shown page's title in it.
  @MainActor static func hiddenTopStrip(_ rig: GlassRig) async throws {
    let app = rig.app
    if FolderLayout.folder(of: rig.tabs[0]) == nil { _ = app.actions.group(rig.tabs.filter { !$0.pinned }) }
    app.sidebarPlacement = .top
    // Auto-hidden (floating): the top edge brings it in as the panel.
    app.setLeftPanel(showing: false, floating: true)
    await E2EInput.hover(to: rig.away, in: rig.w)
    let height = rig.w.contentView?.bounds.height ?? rig.w.frame.height
    try await rig.ctx.waitUntil("the strip hidden above the window", timeout: 4) {
      (E2EViewFrames.frame("sidebar", in: rig.w, pastLeftEdge: true)?.minY ?? 0) >= height
    }
    await rig.ctx.sleep(0.5)
  }

  /// The open row's rect (window, bottom-left), its emboss and rounded corners left out.
  @MainActor static func rowRect(_ rig: GlassRig) throws -> NSRect {
    let row = try rig.ctx.unwrap(rig.app.workspaceRow, "row controller")
    let f = try rig.ctx.unwrap(row.rowFrameInWindow, "the row's frame")
    let h = rig.w.contentView?.bounds.height ?? rig.w.frame.height
    return NSRect(x: f.minX, y: h - f.maxY, width: f.width, height: f.height).insetBy(dx: 10, dy: 8)
  }

  /// Our live backdrop in the main window, or back to the desktop picture (`MaxGlassBackdrop.showForTests`); our flat colour
  /// where ours can't draw; skipped where there's no such switch (a Release build).
  @MainActor static func showBackdrop(_ rig: GlassRig, live: Bool) async throws {
    #if DEBUG
    let want: MaxGlass.Backdrop = live ? .live : MaxGlass.initialBackdrop
    MaxGlassBackdrop.shared.showForTests(want)
    if MaxGlass.drawsFlat {
      // Where ours can't draw (Reduce Transparency, unsupported glass) every backdrop is our flat colour, live too: the
      // window stays solid and opaque, and the row's glass draws the grey itself.
      try await rig.ctx.waitUntil("the window shows our flat colour (asked: \(want.rawValue))", timeout: 5) {
        MaxGlassWallpaperView.shown[rig.w.windowNumber]?.shows == "solid" && rig.w.isOpaque
      }
      await rig.ctx.sleep(0.8)
      return
    }
    try await rig.ctx.waitUntil("the window shows \(want.rawValue)", timeout: 5) {
      let shows = MaxGlassWallpaperView.shown[rig.w.windowNumber]?.shows
      return live ? shows == "live" && !rig.w.isOpaque : shows != "live" || want == .live
    }
    await rig.ctx.sleep(0.8)
    #else
    if live { try rig.ctx.skip("the E2E backdrop switch is Debug only") }
    #endif
  }

  @MainActor static func closeRow(_ rig: GlassRig) async throws {
    guard let row = rig.app.workspaceRow, row.isVisible else { return }
    // Off the title first (resting on its icon opens the row again), then Esc's own path; the row closes with its drip.
    await E2EInput.hover(to: rig.away, in: rig.w)
    row.dismiss()
    try await rig.ctx.waitUntil("the row is in", timeout: 4) { !row.isVisible }
    await rig.ctx.sleep(0.3)
  }

  /// What both tests open on: the row setting on, 14 more workspaces (so the open row is three lines deep over the page
  /// rows), a workspace of 12 ink pages with long titles, the second and third pinned, the first shown, the pointer off
  /// the sidebar.
  @MainActor static func glassInkRig(_ ctx: E2EContext) async throws -> GlassRig {
    if !E2ECapture.isAvailable { try ctx.skip("window capture unavailable") }
    if !LiquidGlass.isAvailable { try ctx.skip("glass needs macOS 26") }
    let (d, w) = try await ctx.shell()
    let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    try workspaceRowOn(ctx, app)
    let previousScheme = app.preferences.colorScheme
    ctx.onCleanup { app.colorScheme = previousScheme }
    ctx.log("glass: \(MaxGlass.arm); this window shows \(MaxGlassWallpaperView.shown[w.windowNumber]?.shows ?? "-")")

    // Enough workspaces that the open row is three lines deep over the page rows (one line of two workspaces lies
    // over the hairline only).
    let icons = ["🎮", "🦅", "☀️", "🔥", "🧑‍💻", "📖", "🆕", "😈", "🤖", "🌿", "🛠️", "🌈", "🎨", "💬"]
    var made: [String] = []
    for (i, icon) in icons.enumerated() { made.append(await d.e2eCreateWorkspace(title: "\(icon) Glass \(i)")) }
    // Gone after the test: left there, they filled the workspace column for the tests after, its "+" and tiles out of view.
    ctx.onCleanup { for id in made { await d.e2eDeleteWorkspace(id: id) } }
    let titles = Self.glassInkTitles
    let urls = try titles.map { try ctx.fixture("/glass/ink.html", ["t": $0]) }
    let tree = try await ctx.workspace(d, "Ink", tree: titles.indices.map { ("p\($0)", []) }, urls: urls)
    let first = tree["p0"]
    // Two pages pinned: page rows right under the open row. With nothing pinned, "Drop here to
    // lock" is the first row there, with no page's text in it, and pushes the shown page's tinted row
    // onto the row's lower edge, where its shadow is measured. Not the shown page (its tint would ring the pouring
    // shape at the list's top), and two, so the row's edge lies over New Page with the shown page's tint below the bands.
    let pinned = try ["p1", "p2"].map { name in
      try ctx.unwrap(UUID(uuidString: tree[name]).flatMap { app.library.tab(withID: $0) }, name)
    }
    for tab in pinned where !tab.pinned { app.actions.togglePin(tab, notify: false) }
    let list = try ctx.unwrap(app.dragController.tabList, "tab list")
    try await ctx.waitUntil("two pages locked, the lock drop area gone", timeout: 3) {
      pinned.allSatisfy(\.pinned) && !list.rows.contains { $0.debugID == "lockDrop" }
    }
    await E2EInput.settle(0.3)   // the rows slid into place: the first page's row is clicked where it's drawn
    // The rows again after the row setting changed the sidebar (12 pages: `workspace` waits for each to be laid out).
    try await ctx.waitUntil("the first page's row laid out", timeout: 6) { await ctx.rowFrame(d, first) != nil }
    try await ctx.clickRow(d, w, first)
    let page = try await ctx.readyBrowser(d, w, first, fixtureReady: false)
    try await ctx.waitForJS(page, "window.__ready === true && typeof window.ink === 'function'")
    let tabs = try titles.indices.map { i in
      try ctx.unwrap(UUID(uuidString: tree["p\(i)"]).flatMap { app.library.tab(withID: $0) }, "page \(i)")
    }
    let rig = GlassRig(ctx: ctx, d: d, w: w, app: app, tree: tree, tabs: tabs, page: page, titles: titles)
    ctx.onCleanup { for tab in tabs { tab.overriddenTitle = nil } }
    await E2EInput.hover(to: rig.away, in: w)
    return rig
  }

  func addGlassLegibilityTests(_ s: E2ESuite) {
    s.test("glass legibility: the open workspace row lets no page row's text through (at rest, mid-pour, live backdrop; light and dark)",
           timeout: 600, requires: [.shellDriver, .captures, .fixtures, .foreground]) { ctx in
      let rig = try await Self.glassInkRig(ctx)
      let app = rig.app

      var rows: [String] = []
      for scheme in [ColorSchemeSetting.light, .dark] {
        app.colorScheme = scheme
        await ctx.sleep(1.0)
        for surface in self.glassSurfaces() {
          let label = "\(surface.name), \(scheme.title)"
          do {
            let result = try await self.measure(rig, surface, label: label, look: scheme.rawValue)
            rows.append(result)
          } catch let e as E2ESkip {
            ctx.log("\(label): not measured — \(e)")
            rows.append("\(label): not measured (\(e))")
            try? await surface.close(rig)
          }
        }
      }
      ctx.log("glass legibility table (share of the text's detail through the glass; limit \(E2EGlassLegibility.limit)):\n" + rows.joined(separator: "\n"))
      _ = ctx.attach(Data(rows.joined(separator: "\n").utf8), name: "glass-legibility-table.txt", allowedWhenPrivate: true)
    }
  }

  /// One surface in one look: the text's detail with no surface (the reference), then through it; the share kept as an
  /// expectation and a line for the table.
  @MainActor private func measure(_ rig: GlassRig, _ surface: GlassSurface, label: String, look: String) async throws -> String {
    let ctx = rig.ctx
    // The surface first, to learn its rect; then closed for the reference over the same rect.
    let rows = surface.over == "rows"
    var (window, rect) = try await surface.open(rig)
    try await surface.close(rig)
    if let reference = surface.reference { try await reference(rig) }
    func plane(_ win: NSWindow, _ r: NSRect) throws -> E2EGlassLegibility.Plane {
      let image = try ctx.unwrap(E2ECapture.windowImage(win), "\(label): window capture")
      let height = win.contentView?.bounds.height ?? win.frame.height
      let scale = CGFloat(image.width) / win.frame.width
      return try ctx.unwrap(E2EGlassLegibility.Plane(image, r, windowHeight: height, scale: scale), "\(label): the rect in the capture")
    }
    try await rig.ink(true, rows: rows)
    let refInk = try plane(window, rect)
    try await rig.ink(false, rows: rows)
    let refBlank = try plane(window, rect)
    try await rig.ink(true, rows: rows)
    (window, rect) = try await surface.open(rig)
    let ink = try plane(window, rect)
    keepCrop(ctx, window, rect, name: "glass-\(surface.name)-\(look)")
    try await rig.ink(false, rows: rows)
    let blank = try plane(window, rect)
    try await rig.ink(true, rows: rows)
    try await surface.close(rig)
    let m = try ctx.unwrap(E2EGlassLegibility.throughShare(surfaceInk: ink, surfaceBlank: blank, referenceInk: refInk, referenceBlank: refBlank),
                           "\(label): text under the rect to measure (reference detail too small)")
    let line = String(format: "%@ (over the %@): %.3f of the text's detail through (%.2f / %.2f), mean change %.2f",
                      label, surface.over, m.share, m.through, m.reference, E2EGlassLegibility.meanDifference(ink, blank) ?? -1)
    ctx.log(line)
    ctx.expect(m.share <= E2EGlassLegibility.limit, "\(label): the text under it doesn't read through",
               String(format: "%.3f of its detail through, limit %.3f", m.share, E2EGlassLegibility.limit))
    return line
  }

  /// The surface's rect and 40 pt round it, from a capture of its window, kept as an artifact.
  @MainActor private func keepCrop(_ ctx: E2EContext, _ window: NSWindow, _ rect: NSRect, name: String) {
    guard let image = E2ECapture.windowImage(window) else { return }
    let height = window.contentView?.bounds.height ?? window.frame.height
    let scale = CGFloat(image.width) / window.frame.width
    let r = rect.insetBy(dx: -40, dy: -40)
    let px = CGRect(x: r.minX * scale, y: (height - r.maxY) * scale, width: r.width * scale, height: r.height * scale).integral
      .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
    guard let crop = image.cropping(to: px), let png = E2ECapture.pngData(crop) else { return }
    ctx.attach(png, name: E2EContext.slug(name) + ".png", allowedWhenPrivate: E2EPrivacy.keepsCaptures)
  }

  /// The open row held at five points of its pour and part way closing, against the row at rest, light and dark: inside
  /// the moving shape the row must be the rest look's tint (one version showed the bare desktop picture there, a flash
  /// on every open and close: the moving material lay under the frame underlay). With the picture view hidden (as a
  /// welcome card hides it in the app) the row at rest and the frame beside it are logged.
  func addGlassPourTests(_ s: E2ESuite) {
    s.test("glass legibility, pour: the row pouring out and back is the rest look's tint, not the bare desktop picture (light and dark)",
           timeout: 600, requires: [.shellDriver, .captures, .fixtures, .foreground]) { ctx in
      let rig = try await Self.glassInkRig(ctx)
      let (app, w) = (rig.app, rig.w)
      let row = try ctx.unwrap(app.workspaceRow, "row controller")
      let view = try ctx.unwrap(row.view, "row view")
      ctx.onCleanup { row.view?.dripHeldAt = nil }

      /// The median colour (sRGB, 0…255) of the capture's pixels inside `rect` (window, bottom-left) and inside the
      /// row's moving shape (`path`, the row's own coordinates; nil: anywhere in the rect).
      @MainActor func shape(at t: Double) -> CGPath? {
        view.dripSourceForTests.map { source in
          WorkspaceDripGeometry(source: source, sourceRadius: WorkspaceRowTitle.bubble / 2, row: view.bounds,
                                rowCornerRadius: WorkspaceRowView.cornerRadius).frame(at: t).path
        }
      }
      @MainActor func median(_ rect: NSRect, path: CGPath?) throws -> [Double] {
        let image = try ctx.unwrap(E2ECapture.windowImage(w), "window capture")
        let height = w.contentView?.bounds.height ?? w.frame.height
        let scale = CGFloat(image.width) / w.frame.width
        let px = CGRect(x: rect.minX * scale, y: (height - rect.maxY) * scale, width: rect.width * scale, height: rect.height * scale)
          .integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let crop = try ctx.unwrap(image.cropping(to: px), "crop")
        let cw = Int(px.width), ch = Int(px.height)
        var buf = [UInt8](repeating: 0, count: cw * ch * 4)
        let space = try ctx.unwrap(CGColorSpace(name: CGColorSpace.sRGB), "sRGB")
        buf.withUnsafeMutableBytes { raw in
          let c = CGContext(data: raw.baseAddress, width: cw, height: ch, bitsPerComponent: 8, bytesPerRow: cw * 4, space: space,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
          c?.draw(crop, in: CGRect(x: 0, y: 0, width: cw, height: ch))
        }
        var r: [Double] = [], g: [Double] = [], b: [Double] = []
        for y in stride(from: 0, to: ch, by: 2) {
          for x in stride(from: 0, to: cw, by: 2) {
            if let path {
              // The pixel's centre in the window (bottom-left), then in the row's own (flipped) coordinates. Buffer
              // rows run from the crop's bottom (CGContext's origin) up.
              let wx = (px.minX + CGFloat(x) + 0.5) / scale
              let wyFromTop = (px.minY + CGFloat(ch - 1 - y) + 0.5) / scale
              let local = view.convert(NSPoint(x: wx, y: height - wyFromTop), from: nil)
              guard path.contains(local) else { continue }
            }
            let i = (y * cw + x) * 4
            r.append(Double(buf[i])); g.append(Double(buf[i + 1])); b.append(Double(buf[i + 2]))
          }
        }
        guard r.count >= 20 else { return [] }
        return [r, g, b].map { $0.sorted()[$0.count / 2] }
      }
      func text(_ c: [Double]) -> String { c.isEmpty ? "-" : String(format: "(%.0f,%.0f,%.0f)", c[0], c[1], c[2]) }
      func gap(_ a: [Double], _ b: [Double]) -> Double { a.isEmpty || b.isEmpty ? -1 : zip(a, b).map { abs($0 - $1) }.max() ?? -1 }
      let tolerance = 14.0
      @MainActor func clickIcon() async throws {
        let icon = try await ctx.visibleControl("workspaceRow.toggle", in: w, "the title's icon")
        await E2EInput.hover(to: NSPoint(x: icon.midX, y: icon.midY), in: w)
        await E2EInput.click(at: NSPoint(x: icon.midX, y: icon.midY), in: w)
      }

      var lines: [String] = []
      for scheme in [ColorSchemeSetting.light, .dark] {
        app.colorScheme = scheme
        await ctx.sleep(1.0)
        let look = scheme.rawValue
        // The pour, held at five points (opening), then at rest, then held closing: stills and the tint inside the shape.
        let times = [0.30, 0.45, 0.55, 0.64, 0.70]
        view.dripHeldAt = times[0]
        try await clickIcon()
        try await ctx.waitUntil("the row is pouring out", timeout: 3) { row.isVisible }
        await E2EInput.hover(to: rig.away, in: w)
        var held: [(Double, NSRect, CGPath?)] = []
        var colours: [Double: [Double]] = [:]
        for t in times {
          view.dripHeldAt = t
          await ctx.sleep(0.5)
          let rect = try Self.rowRect(rig).insetBy(dx: 4, dy: 4)
          let path = shape(at: t)
          if path == nil { ctx.log("pour \(t): no drip source (the whole rect is sampled)") }
          held.append((t, rect, path))
          colours[t] = try median(rect, path: path)
          self.keepWindow(ctx, w, name: "glass-pour-pour-\(look)-\(Int(t * 100))")
          self.keepCrop(ctx, w, rect, name: "glass-pour-row-\(look)-pour-\(Int(t * 100))")
        }
        view.dripHeldAt = nil
        try await ctx.waitUntil("the row is out and still", timeout: 3) { row.isInteractive }
        await ctx.sleep(0.6)
        let restRect = try Self.rowRect(rig).insetBy(dx: 4, dy: 4)
        self.keepWindow(ctx, w, name: "glass-pour-rest-\(look)")
        self.keepCrop(ctx, w, restRect, name: "glass-pour-row-\(look)-rest")
        // The rest look over the same pixels each held frame covered (its shape is the whole row).
        for (t, rect, path) in held {
          let rest = try median(rect, path: path)
          let pour = colours[t] ?? []
          let g = gap(pour, rest)
          let line = String(format: "pour %.2f s, %@: inside the shape %@, at rest %@, gap %.0f (tolerance %.0f)", t, scheme.title,
                            text(pour), text(rest), g, tolerance)
          ctx.log(line)
          lines.append(line)
          // The drop alone (before the spread) covers few pixels of the rect: logged, judged from the spread on.
          if t >= WorkspaceDripGeometry.spreadStart {
            ctx.expect(g >= 0 && g <= tolerance, "pour \(t) s, \(scheme.title): the moving row is the rest look's tint", line)
          }
        }
        // Closing, held part way back.
        await E2EInput.hover(to: rig.away, in: w)
        view.dripHeldAt = 0.55
        row.dismiss()
        await ctx.sleep(0.5)
        let closingRect = try Self.rowRect(rig).insetBy(dx: 4, dy: 4)
        let closingPath = shape(at: 0.55)
        let closing = try median(closingRect, path: closingPath)
        self.keepWindow(ctx, w, name: "glass-pour-closing-\(look)-55")
        self.keepCrop(ctx, w, closingRect, name: "glass-pour-row-\(look)-closing-55")
        view.dripHeldAt = nil
        try await ctx.waitUntil("the row is in", timeout: 4) { !row.isVisible }
        await ctx.sleep(0.3)
        // The rest look over the closing frame's pixels, opened again.
        try await clickIcon()
        try await ctx.waitUntil("the row is out and still", timeout: 3) { row.isInteractive }
        await E2EInput.hover(to: rig.away, in: w)
        await ctx.sleep(0.6)
        let restAgain = try median(closingRect, path: closingPath)
        let cline = String(format: "closing 0.55 s, %@: inside the shape %@, at rest %@, gap %.0f (tolerance %.0f)", scheme.title,
                           text(closing), text(restAgain), gap(closing, restAgain), tolerance)
        ctx.log(cline)
        lines.append(cline)
        ctx.expect(gap(closing, restAgain) >= 0 && gap(closing, restAgain) <= tolerance, "closing, \(scheme.title): the moving row is the rest look's tint", cline)
        try await Self.closeRow(rig)

        // The picture view hidden (as the app's welcome card leaves it): the frame is the window's colour, and the
        // row at rest must be too, not the desktop. Frame patch: the strip between the window's left edge and the row.
        @MainActor func walls(_ v: NSView) -> [MaxGlassWallpaperView] {
          if let wall = v as? MaxGlassWallpaperView { return [wall] }
          return v.subviews.flatMap { walls($0) }
        }
        if let wall = w.contentView.map(walls)?.first {
          wall.isHidden = true
          await ctx.sleep(0.4)
          try await clickIcon()
          try await ctx.waitUntil("the row is out and still", timeout: 3) { row.isInteractive }
          await E2EInput.hover(to: rig.away, in: w)
          await ctx.sleep(0.6)
          let r = try Self.rowRect(rig)
          let rowColour = try median(r.insetBy(dx: 4, dy: 4), path: nil)
          let frameColour = try median(NSRect(x: 1, y: r.minY, width: max(2, r.minX - 14), height: r.height), path: nil)
          self.keepWindow(ctx, w, name: "glass-pour-c2-picture-hidden-\(look)")
          self.keepCrop(ctx, w, r, name: "glass-pour-row-\(look)-c2")
          try await Self.closeRow(rig)
          wall.isHidden = false
          await ctx.sleep(0.4)
          let line = String(format: "picture view hidden, %@: row %@, frame beside it %@, gap %.0f", scheme.title,
                            text(rowColour), text(frameColour), gap(rowColour, frameColour))
          ctx.log(line)
          lines.append(line)
        } else {
          lines.append("\(scheme.title): no picture view in this window")
        }
      }

      // Reduce Motion fades the row in and out (no pour): the underlay (the frame's picture) fades with the tint, never
      // ahead of it opening or after it closing, which showed the bare picture for the fade.
      view.reduceMotionForTests = true
      ctx.onCleanup { row.view?.reduceMotionForTests = false }
      @MainActor func worstLead(_ what: String) async -> Float {
        var worst: Float = 0
        for _ in 0..<30 {
          if let o = view.fadeOpacitiesForTests { worst = max(worst, o.underlay - o.tint) }
          await ctx.sleep(0.008)
        }
        ctx.log(String(format: "Reduce Motion, %@: the underlay at most %.3f ahead of the tint", what, worst))
        return worst
      }
      try await clickIcon()
      let opening = await worstLead("opening")
      try await ctx.waitUntil("the row is out and still", timeout: 3) { row.isInteractive }
      await E2EInput.hover(to: rig.away, in: w)
      await ctx.sleep(0.4)
      ctx.expect(view.fadeOpacitiesForTests.map { $0.underlay == 1 && $0.tint == 1 } == true, "Reduce Motion, open: underlay and tint fully in")
      row.dismiss()
      let closing = await worstLead("closing")
      try await ctx.waitUntil("the row is in", timeout: 4) { !row.isVisible }
      ctx.expect(opening <= 0.05, "Reduce Motion, opening: the underlay never shows ahead of the tint", String(format: "%.3f", opening))
      ctx.expect(closing <= 0.05, "Reduce Motion, closing: the underlay never stays after the tint", String(format: "%.3f", closing))
      lines.append(String(format: "Reduce Motion: underlay ahead of the tint at most %.3f opening, %.3f closing", opening, closing))
      ctx.log("glass pour table:\n" + lines.joined(separator: "\n"))
      _ = ctx.attach(Data(lines.joined(separator: "\n").utf8), name: "glass-pour-table.txt", allowedWhenPrivate: true)
    }
  }

  /// The open row's drop shadow: the page rows' own (`EmbossedEdges`), down and a little right, never an equal one all
  /// round.
  /// How much darker the strips just outside each of its edges are with the row out than with it in, the same pixels, the
  /// rows' titles blank (luminance 0…255; bands 0-2, 2-4, 4-6 and 6-10 pt from the edge), at rest and held while it
  /// pours out (0.30-0.70 s) and back (held part way closing), light and dark. Each line is logged. Below it clearly
  /// darker than above it and beside it, as a selected page's pill measures (`UISidebarEmbossTests`: a shadow under the
  /// pill, none above), and below it the strongest side: never the right one (0.75 pt right against 1.25 pt down).
  func addGlassShadowTests(_ s: E2ESuite) {
    s.test("glass legibility, shadow: the open workspace row casts its drop shadow below it, as the page rows do, at rest and while it pours (light and dark)",
           timeout: 600, requires: [.shellDriver, .captures, .fixtures, .foreground]) { ctx in
      let rig = try await Self.glassInkRig(ctx)
      let (app, w) = (rig.app, rig.w)
      let row = try ctx.unwrap(app.workspaceRow, "row controller")
      let view = try ctx.unwrap(row.view, "row view")
      ctx.onCleanup { row.view?.dripHeldAt = nil }
      let bands: [(CGFloat, CGFloat)] = [(0, 2), (2, 4), (4, 6), (6, 10)]
      /// The mean luminance of each band outside each side of `shape` (window, bottom-left), over the middle 60 % of that
      /// side. The shape's bounds go out to whole device pixels first: a moving shape's edge falls part way into a pixel,
      /// and a band reaching into that pixel reads the shape's own antialiased edge as a shadow.
      @MainActor func strips(_ shape: NSRect) throws -> [String: [Double]] {
        let image = try ctx.unwrap(E2ECapture.windowImage(w), "window capture")
        let height = w.contentView?.bounds.height ?? w.frame.height
        let scale = CGFloat(image.width) / w.frame.width
        let minX = floor(shape.minX * scale) / scale, minY = floor(shape.minY * scale) / scale
        let r = NSRect(x: minX, y: minY, width: ceil(shape.maxX * scale) / scale - minX, height: ceil(shape.maxY * scale) / scale - minY)
        func mean(_ strip: NSRect) -> Double {
          // 2 pt bands are 2 px on a 1x screen: a mean reads from 1 px.
          guard let p = E2EGlassLegibility.Plane(image, strip, windowHeight: height, scale: scale, minPixels: 1),
                !p.values.isEmpty else { return .nan }
          return p.values.reduce(0, +) / Double(p.values.count)
        }
        let v = r.insetBy(dx: 0, dy: r.height * 0.2), h = r.insetBy(dx: r.width * 0.2, dy: 0)
        var out: [String: [Double]] = [:]
        for (a, b) in bands {
          out["left", default: []].append(mean(NSRect(x: r.minX - b, y: v.minY, width: b - a, height: v.height)))
          out["right", default: []].append(mean(NSRect(x: r.maxX + a, y: v.minY, width: b - a, height: v.height)))
          out["bottom", default: []].append(mean(NSRect(x: h.minX, y: r.minY - b, width: h.width, height: b - a)))
          out["top", default: []].append(mean(NSRect(x: h.minX, y: r.maxY + a, width: h.width, height: b - a)))
        }
        return out
      }
      /// The row's shape now, in the window (bottom-left): at rest its frame, held its moving shape's bounds.
      @MainActor func shapeRect(at t: Double?) throws -> NSRect {
        let f = try ctx.unwrap(row.rowFrameInWindow, "the row's frame")
        let wh = w.contentView?.bounds.height ?? w.frame.height
        let rest = NSRect(x: f.minX, y: wh - f.maxY, width: f.width, height: f.height)
        guard let t, let source = view.dripSourceForTests else { return rest }
        let box = WorkspaceDripGeometry(source: source, sourceRadius: WorkspaceRowTitle.bubble / 2, row: view.bounds,
                                        rowCornerRadius: WorkspaceRowView.cornerRadius).frame(at: t).path.boundingBoxOfPath
        return view.convert(box, to: nil)
      }
      @MainActor func clickIcon() async throws {
        let icon = try await ctx.visibleControl("workspaceRow.toggle", in: w, "the title's icon")
        await E2EInput.hover(to: NSPoint(x: icon.midX, y: icon.midY), in: w)
        await E2EInput.click(at: NSPoint(x: icon.midX, y: icon.midY), in: w)
      }
      var lines: [String] = []
      for scheme in [ColorSchemeSetting.light, .dark] {
        app.colorScheme = scheme
        await ctx.sleep(1.0)
        try await rig.ink(false, rows: true)
        // At rest, held through the pour out, and held part way back: closing is the same shapes backwards (the pour's
        // points measure them), so one closing point checks the closing path's own shadow.
        var points: [(held: Double?, closing: Bool)] = [(nil, false)]
        for t in [0.30, 0.45, 0.55, 0.60, 0.64, 0.70] { points.append((t, false)) }
        points.append((0.55, true))
        for (held, closing) in points {
          let phase = held.map { String(format: closing ? "closing %.2f s" : "pour %.2f s", $0) } ?? "at rest"
          if closing {
            try await clickIcon()
            try await ctx.waitUntil("the row is out and still", timeout: 3) { row.isInteractive }
            await E2EInput.hover(to: rig.away, in: w)
            await ctx.sleep(0.6)
            view.dripHeldAt = held
            row.dismiss()
          } else {
            view.dripHeldAt = held
            try await clickIcon()
            try await ctx.waitUntil("the row is out", timeout: 3) { held == nil ? row.isInteractive : row.isVisible }
            await E2EInput.hover(to: rig.away, in: w)
          }
          await ctx.sleep(held == nil ? 0.8 : 0.6)
          let r = try shapeRect(at: held)
          let out = try strips(r)
          let name = held.map { "\(closing ? "closing" : "pour")-\(Int(($0 * 100).rounded()))" } ?? "rest"
          self.keepCrop(ctx, w, r, name: "glass-shadow-\(name)-\(scheme.rawValue)")
          view.dripHeldAt = nil
          await ctx.sleep(0.4)
          if closing {
            try await ctx.waitUntil("the row is in", timeout: 4) { !row.isVisible }
            await ctx.sleep(0.3)
          } else {
            try await Self.closeRow(rig)
          }
          await ctx.sleep(0.4)
          let closed = try strips(r)
          /// How much darker each band outside `side` is with the row out.
          func depths(_ side: String) -> [Double] { zip(closed[side] ?? [], out[side] ?? []).map { $0.0 - $0.1 } }
          for side in ["left", "right", "bottom", "top"] {
            let depth = depths(side)
            let line = "shadow, \(scheme.title), \(phase), \(side): darker by " + depth.map { String(format: "%.1f", $0) }.joined(separator: " / ")
              + " (bands 0-2 / 2-4 / 4-6 / 6-10 pt; in " + (closed[side] ?? []).map { String(format: "%.0f", $0) }.joined(separator: " ") + ")"
            ctx.log(line)
            lines.append(line)
          }
          let near = { (side: String) in depths(side).first ?? .nan }
          /// The shadow's own strength 0-2 pt off `side`: the share of the light it takes there. The same shadow takes
          /// more levels off a brighter ground and fewer off a darker one (mid-pour in dark the band right of the shape
          /// lies over the row's own place, 51 against 36 below it; at 0.45 s the band under the dot lies over a page's
          /// icon, 96 in light against 231), so the sides are compared by share, not by levels.
          let ground = { (side: String) in max(closed[side]?.first ?? .nan, 1) }
          let share = { (side: String) in near(side) / ground(side) }
          /// At least one level's share: a side with no shadow at all isn't halved to nothing.
          let beside = { (side: String) in max(share(side), 1 / ground(side)) }
          let summary = String(format: "%@, %@: 0-2 pt darker below %.1f, right %.1f, left %.1f, above %.1f; share of the light below %.3f, right %.3f",
                               scheme.title, phase, near("bottom"), near("right"), near("left"), near("top"), share("bottom"), share("right"))
          // The shadow below it, at rest and while it pours (the page rows' 11.5 % / 45 % black, 0.75 pt right and
          // 1.25 pt down); ours lost the bottom one mid-pour once (its mask clipped at the row's bounds). The floor: 4
          // levels in light and 2 in dark over the sidebar under the row at rest (231 and 36). The bands start on the
          // whole pixel past the shape's edge, where the shadow is a little weaker: 5.2 of 243 in light at 0.30 s (a
          // test Mac); a side with no shadow reads under 1.
          let floor: Double = scheme == .dark ? 2.0 / 36 : 4.0 / 231
          ctx.expect(share("bottom") >= floor, "\(scheme.title), \(phase): the row's drop shadow below it", summary)
          // Leaning down: below clearly darker than beside it (left) and above it, at rest and mid-pour (the neck has
          // snapped by 0.27 s; mid-pour the moving shadow once fell upward). Not an equal shadow all round.
          ctx.expect(share("bottom") >= 2 * beside("left"), "\(scheme.title), \(phase): the shadow falls below the row, not round its left side", summary)
          ctx.expect(share("bottom") >= 2 * beside("top"), "\(scheme.title), \(phase): the shadow falls below the row, not above it", summary)
          // Below it the strongest side, the right one too (the shadow leans down, not right): mid-pour in dark
          // a light rim round the moving shape (its fill and the picture under it each half drawn on the edge) once took
          // the shadow below it to 5.2 against 8.5 on the right (a test Mac, 0.60 s).
          // On a 1x screen the 0.75 pt right and 1.25 pt down offsets both land on the first pixel: the two read within a
          // few % of each other there (the test Mac: 0.056 below, 0.057 right, light at rest).
          let tie = w.backingScaleFactor < 2 ? 0.95 : 1.0
          ctx.expect(share("bottom") >= share("right") * tie, "\(scheme.title), \(phase): the shadow below the row is its strongest, not the right one", summary)
          lines.append(summary)
          if held == nil {
            // Short, as the page rows' (1.5 pt blur): nothing 4-6 pt out on any side (the all-round lift had 7-9 there).
            for side in ["left", "right", "bottom", "top"] {
              let d = depths(side), far = d.count > 2 ? d[2] : .nan
              ctx.expect(far < 2, "\(scheme.title), at rest: no wide shadow 4-6 pt off the row's \(side) edge",
                         String(format: "%@; 4-6 pt %@ %.1f", summary, side, far))
            }
          }
        }
      }
      ctx.log("glass shadow table:\n" + lines.joined(separator: "\n"))
      _ = ctx.attach(Data(lines.joined(separator: "\n").utf8), name: "glass-shadow-table.txt", allowedWhenPrivate: true)
    }
  }

  /// The whole window, from a capture of the window itself (no screen capture), kept as an artifact.
  @MainActor private func keepWindow(_ ctx: E2EContext, _ window: NSWindow, name: String) {
    guard let image = E2ECapture.windowImage(window), let png = E2ECapture.pngData(image) else {
      ctx.log("\(name): no capture")
      return
    }
    ctx.attach(png, name: E2EContext.slug(name) + ".png", allowedWhenPrivate: E2EPrivacy.keepsCaptures)
  }
}
