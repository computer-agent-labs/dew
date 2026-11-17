import AppKit
import DewCore

/// Glass legibility: glass on glass is never see-through, so the open workspace row doesn't let the page rows under
/// it read through. Every glass surface that floats over Dew's own rows or pages is
/// opened over the ink fixture (`Tests/Fixtures/glass/ink.html`: long row titles in the sidebar, a bright page of large
/// black text), light and dark, and may let through no more of that text than Apple's glass does
/// (`E2EGlassLegibility.limit`, calibrated on today's app). One table: a new surface is one more `GlassSurface` line.
///
/// Captures are of our own window (`E2ECapture.windowImage`: no screen capture, no Screen Recording prompt); each
/// surface's crop is kept as an artifact (`glass-<surface>-<look>.png`) for side-by-side pictures.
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

    var env: CommandEnvironment? { app.commandSystem?.env }

    /// The ink page is the one shown (a surface that opened another page would measure nothing).
    func requirePageShown(_ what: String) throws {
      // ⌘T opens its new page at once: nothing of the ink under its card, so nothing to measure there.
      if !ctx.isDisplayed(d, w, tree["p0"]) { try ctx.skip("\(what) shows another page under it (not the ink page)") }
    }

    /// A rect of `size` at the middle of `frame` (window, bottom-left).
    func middle(of frame: NSRect, _ size: CGSize) -> NSRect {
      NSRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2, width: size.width, height: size.height)
    }

    /// The shown page's frame in the window (bottom-left).
    var pageFrame: NSRect { page.view.convert(page.view.bounds, to: nil) }

    /// A point over the page, off the sidebar.
    var away: NSPoint {
      let b = w.contentView?.bounds ?? .zero
      return NSPoint(x: b.maxX - 80, y: b.midY)
    }
  }

  static let glassInkTitles = [
    "Sample Directory: Public Listings and Much More Here",
    "A Sample Essay on Hiring the First Ten People There",
    "New Main Page With a Long Title Under the Glass",
    "WMQ Hamburgefonstiv 0123456789 Legibility Probe Row",
    "example.com/trending/1234 Sample Trending Topics",
    "Sample Event Side Sessions | The Long Announcement",
    "Version 1.0 and the Launch Schedule for Everyone",
    "Sample Leaderboard Weekly Standings and Highlights",
    "Thoughts | Notion Workspace for the Whole Team Here",
    "An Archive of Every Sample Page We Ever Kept Open",
    "Sample Directory: Public Listings Shown Again",
    "A Sample Essay on Raising a First Round of Money",
  ]

  /// The table. Surfaces that can't be opened in a run (no such surface in this build, a window that needs a screen
  /// capture) skip with their reason, and the run says so.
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

      // The command layer's cards over the page: ⌘K, Lazy Search, ⌘T's card.
      Self.commandCard("⌘K command bar") { $0.env?.run(.lazySearchCommands) },
      Self.commandCard("Lazy Search") { $0.env?.presentLazySearch() },
      Self.commandCard("⌘T card") { $0.env?.run(.newPage, keyboardShortcut: true) },

      // A modal picker (Move to workspace) and the Workspaces sheet and Settings: cards of the command layer over the page.
      Self.modalCard("Move to workspace picker") { rig in rig.env?.modals.present(.workspaceMoveView(.tab(rig.tabs[0].id))) },
      Self.modalCard("Workspaces sheet") { rig in rig.env?.run(.showAllWorkspaces) },
      Self.modalCard("Settings") { rig in rig.env?.modals.present(.accountPreferences(.general)) },

      // The theme picker, over the page.
      GlassSurface(name: "theme picker", over: "page", open: { rig in
        rig.env?.run(.editTheme)
        try await rig.ctx.waitUntil("the theme picker shows", timeout: 3) { E2EViewFrames.frame("themePicker", in: rig.w) != nil }
        await rig.ctx.sleep(0.6)
        try rig.requirePageShown("theme picker")
        let f = try rig.ctx.unwrap(E2EViewFrames.frame("themePicker", in: rig.w), "the picker's frame")
        return (rig.w, f.insetBy(dx: 14, dy: 14))
      }, close: { rig in
        rig.app.showsThemePicker = false
        try await rig.ctx.waitUntil("the picker is gone", timeout: 3) { !rig.app.showsThemePicker }
        await rig.ctx.sleep(0.4)
      }),

      // The find bar, over the page's top.
      GlassSurface(name: "find bar", over: "page", open: { rig in
        rig.tabs[0].liveState.isFinding = true
        try await rig.ctx.waitUntil("the find bar shows", timeout: 3) { E2EViewFrames.frame("findBar", in: rig.w) != nil }
        await rig.ctx.sleep(0.6)
        let f = try rig.ctx.unwrap(E2EViewFrames.frame("findBar", in: rig.w), "the find bar's frame")
        return (rig.w, f.insetBy(dx: 6, dy: 4))
      }, close: { rig in
        rig.tabs[0].liveState.isFinding = false
        await rig.ctx.sleep(0.5)
      }),

      // A toast, over the page.
      GlassSurface(name: "toast", over: "page", open: { rig in
        _ = rig.app.toasts.post(Toast(id: "e2e.glass.toast", title: "Glass legibility", text: "A toast over the page", sticky: true))
        try await rig.ctx.waitUntil("the toast shows", timeout: 3) { E2EViewFrames.frame("toast.e2e.glass.toast", in: rig.w) != nil }
        await rig.ctx.sleep(0.8)
        let f = try rig.ctx.unwrap(E2EViewFrames.frame("toast.e2e.glass.toast", in: rig.w), "the toast's frame")
        return (rig.w, f.insetBy(dx: 10, dy: 6))
      }, close: { rig in
        rig.app.toasts.dismiss(id: "e2e.glass.toast")
        await rig.ctx.sleep(0.6)
      }),

      // The right panel (the keyboard cheat sheet, and Dew Agent): beside or over the page.
      Self.sidePane("cheat sheet") { $0.app.toggleSideView(.cheatSheet) },
      Self.sidePane("Dew Agent panel") { rig in
        rig.app.rightPanel.sideViewType = .assistant
        rig.app.rightPanel.showing = true
      },

      // Peek: a link of a locked page opens over it; the page round the card is blurred and dimmed.
      GlassSurface(name: "Peek", over: "page", open: { rig in
        let tab = rig.tabs[0]
        tab.locked = true
        tab.lockedURL = tab.url
        let link = try await rig.ctx.windowPoint(for: "#peek", handle: rig.page)
        await E2EInput.click(at: link, in: rig.w)
        try await rig.ctx.waitUntil("Peek shows", timeout: 6) {
          if case .popup(let h, _)? = rig.app.modals.current { return rig.app.runtime.isPeek(h) }
          return false
        }
        try await rig.ctx.waitUntil("its buttons show", timeout: 6) { E2EViewFrames.frame("peek.close", in: rig.w) != nil }
        await rig.ctx.sleep(1.0)
        // The page's top-left, outside the card: the blur over the page.
        let page = rig.pageFrame
        return (rig.w, NSRect(x: page.minX + 24, y: page.maxY - 90, width: 140, height: 60))
      }, close: { rig in
        if case .popup(let h, _)? = rig.app.modals.current {
          rig.app.runtime.closePopup(h)
          rig.app.modals.dismissPopup(browserID: h.id)
        }
        await rig.ctx.sleep(0.8)
        rig.tabs[0].locked = false
        rig.tabs[0].lockedURL = nil
        try await rig.ctx.waitUntil("back on the ink page", timeout: 5) { rig.ctx.isDisplayed(rig.d, rig.w, rig.tree["p0"]) }
        // A Peek's page closed leaves a toast: gone before the next surface.
        for toast in rig.app.toasts.visibleToasts { rig.app.toasts.dismiss(id: toast.id) }
        await rig.ctx.sleep(0.5)
      }),

      // The floating sidebar, slid in over the page (its own rows on it stay the same).
      GlassSurface(name: "floating sidebar", over: "page", open: { rig in
        rig.app.layout.showLeftPanel = true
        try await rig.ctx.waitUntil("the floating sidebar is in", timeout: 3) {
          (E2EViewFrames.frame("sidebar", in: rig.w, pastLeftEdge: true)?.maxX ?? 0) > 100
        }
        await rig.ctx.sleep(0.8)
        let f = try rig.ctx.unwrap(E2EViewFrames.frame("sidebar", in: rig.w, pastLeftEdge: true), "the sidebar's frame")
        // Its lower part, under the rows: the panel's glass over the page.
        return (rig.w, NSRect(x: f.minX + 16, y: f.minY + 40, width: f.width - 32, height: max(40, f.height * 0.25)))
      }, close: { rig in
        rig.app.setLeftPanel(showing: true, floating: false)
        await rig.ctx.sleep(0.8)
      }, reference: { rig in
        rig.app.setLeftPanel(showing: false, floating: true)
        await rig.ctx.sleep(1.0)
      }),
    ]
  }

  /// A command-layer card over the page (Lazy Search's panel): inside it.
  static func commandCard(_ name: String, _ present: @escaping @MainActor (GlassRig) -> Void) -> GlassSurface {
    GlassSurface(name: name, over: "page", open: { rig in
      let c = try rig.ctx.unwrap(E2EDrivers.commands, "command driver")
      present(rig)
      try await rig.ctx.waitUntil("\(name) open", timeout: 3) { c.e2eIsCommandBarOpen }
      try await rig.ctx.waitUntil("\(name)'s panel laid out", timeout: 3) { E2EViewFrames.frame("commandBar.panel", in: rig.w) != nil }
      await rig.ctx.sleep(0.8)
      try rig.requirePageShown(name)
      let f = try rig.ctx.unwrap(E2EViewFrames.frame("commandBar.panel", in: rig.w), "the panel's frame")
      return (rig.w, f.insetBy(dx: 14, dy: 14))
    }, close: { rig in
      rig.env?.modals.dismiss()
      await E2EInput.press(.escape, in: rig.w)
      await rig.ctx.sleep(0.6)
    })
  }

  /// A modal card of the command layer over the page: a rect at the page's middle (inside the card).
  static func modalCard(_ name: String, _ present: @escaping @MainActor (GlassRig) -> Void) -> GlassSurface {
    GlassSurface(name: name, over: "page", open: { rig in
      present(rig)
      try await rig.ctx.waitUntil("\(name) presented", timeout: 3) { rig.env?.modals.modal != nil }
      await rig.ctx.sleep(1.0)
      try rig.requirePageShown(name)
      return (rig.w, rig.middle(of: rig.pageFrame, CGSize(width: 160, height: 60)))
    }, close: { rig in
      rig.env?.modals.dismiss()
      await rig.ctx.sleep(0.6)
    })
  }

  /// The right panel: a strip at the window's right edge.
  static func sidePane(_ name: String, _ show: @escaping @MainActor (GlassRig) -> Void) -> GlassSurface {
    GlassSurface(name: name, over: "page", open: { rig in
      show(rig)
      try await rig.ctx.waitUntil("\(name) shows", timeout: 3) { rig.app.rightPanel.showing }
      await rig.ctx.sleep(1.0)
      let b = rig.w.contentView?.bounds ?? .zero
      return (rig.w, NSRect(x: b.maxX - 200, y: b.midY - 40, width: 170, height: 80))
    }, close: { rig in
      withAppAnimation(.fastSnap) { rig.app.rightPanel.showing = false }
      await rig.ctx.sleep(0.8)
    })
  }

  /// The open row's rect (window, bottom-left), its emboss and rounded corners left out.
  @MainActor static func rowRect(_ rig: GlassRig) throws -> NSRect {
    let row = try rig.ctx.unwrap(rig.app.workspaceRow, "row controller")
    let f = try rig.ctx.unwrap(row.rowFrameInWindow, "the row's frame")
    let h = rig.w.contentView?.bounds.height ?? rig.w.frame.height
    return NSRect(x: f.minX, y: h - f.maxY, width: f.width, height: f.height).insetBy(dx: 10, dy: 8)
  }

  /// Our live backdrop in the main window, or back to the desktop picture (`MaxGlassBackdrop.showForTests`); skipped where
  /// there's no such backdrop (Apple's glass in today's app).
  @MainActor static func showBackdrop(_ rig: GlassRig, live: Bool) async throws {
    #if DEW_MAX_GLASS && DEBUG
    let want: MaxGlass.Backdrop = live ? .live : MaxGlass.initialBackdrop
    MaxGlassBackdrop.shared.showForTests(want)
    try await rig.ctx.waitUntil("the window shows \(want.rawValue)", timeout: 5) {
      let shows = MaxGlassWallpaperView.shown[rig.w.windowNumber]?.shows
      return live ? shows == "live" && !rig.w.isOpaque : shows != "live" || want == .live
    }
    await rig.ctx.sleep(0.8)
    #else
    if live { try rig.ctx.skip("no live backdrop of ours in this build (Apple's glass)") }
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


  func addGlassLegibilityTests(_ s: E2ESuite) {
    s.test("glass legibility: no glass over the rows or the page lets their text through (every surface, light and dark)",
           timeout: 600, requires: [.shellDriver, .captures, .fixtures, .foreground]) { ctx in
      if !E2ECapture.isAvailable { try ctx.skip("window capture unavailable") }
      if !LiquidGlass.isAvailable { try ctx.skip("glass needs macOS 26") }
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try workspaceRowOn(ctx, app)
      let previousScheme = app.preferences.colorScheme
      ctx.onCleanup { app.colorScheme = previousScheme }
      #if DEW_MAX_GLASS
      ctx.log("glass: \(MaxGlass.arm); this window shows \(MaxGlassWallpaperView.shown[w.windowNumber]?.shows ?? "-")")
      #else
      ctx.log("glass: Apple's Liquid Glass (today's app)")
      #endif

      // Enough workspaces that the open row is three lines deep over the page rows (one line of
      // two workspaces lay over the hairline only).
      let icons = ["🎮", "🦅", "☀️", "🔥", "🧑‍💻", "📖", "🆕", "😈", "🤖", "🌿", "🛠️", "🌈", "🎨", "💬"]
      for (i, icon) in icons.enumerated() { _ = await d.e2eCreateWorkspace(title: "\(icon) Glass \(i)") }
      let titles = Self.glassInkTitles
      let urls = try titles.map { try ctx.fixture("/glass/ink.html", ["t": $0]) }
      let tree = try await ctx.workspace(d, "Ink", tree: titles.indices.map { ("p\($0)", []) }, urls: urls)
      let first = tree["p0"]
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
}
