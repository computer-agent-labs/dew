#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Pixel sweep, area sidebar-row. The sidebar in row mode ("Classic sidebar" off: the
/// workspaces drop in a row under the title), the workspace title, the row and its tiles, the drip that pours it out
/// (held frame by frame), the page rows, Workspace Settings and its icon picker, a workspace switch (swipe frames, a
/// tile's pick), ⌘ held, and the Workspaces sheet (captured only). Each capture is the window's own pixels, cropped to
/// the surface, written to
/// `artifacts/pixel/sidebar-row/<surface>/<state>/<appearance>.png` so the two runs pair one to one
/// in a pixel diff. The whole window goes beside it under `artifacts/pixel-context/…` (not
/// counted). Everything is made with fixed names, icons and pages so both runs draw the same thing. Explicit only:
/// `pixel-sidebar-row` (one suite name per area: the registry keeps only the first suite of a name).
final class PixelSidebarRowSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("pixel-sidebar-row", explicitOnly: true) { s in
      s.summary = "Pixel sweep, sidebar in row mode: title, row, tiles, drip frames, page rows, Workspace Settings, icon picker, switch frames, ⌘ held, Workspaces sheet."
      let needs: Set<E2ERequirement> = [.shellDriver, .captures, .fixtures, .foreground]
      s.test("title: rest, hover, unread, long name; ink", timeout: 300, requires: needs) { ctx in try await PixelSidebarRow.title(ctx) }
      s.test("spacing: pinned pages, locked pages and pages around the title", timeout: 300, requires: needs) { ctx in
        try await PixelSidebarRow.spacing(ctx)
      }
      s.test("row: rest, tile hover, unread, drop target, keyboard focus, pressed; ink", timeout: 300, requires: needs) { ctx in
        try await PixelSidebarRow.row(ctx)
      }
      s.test("strip: grid and overflow", timeout: 300, requires: needs) { ctx in try await PixelSidebarRow.strip(ctx) }
      s.test("drip: opening and closing frames", timeout: 300, requires: needs) { ctx in try await PixelSidebarRow.drip(ctx) }
      s.test("pages: rest, hover, unloaded, renaming, overflow", timeout: 300, requires: needs) { ctx in
        try await PixelSidebarRow.pages(ctx)
      }
      s.test("settings: Workspace Settings in each state", timeout: 300, requires: needs) { ctx in
        try await PixelSidebarRow.settings(ctx)
      }
      s.test("picker: the icon picker's tabs, search and hover", timeout: 300, requires: needs) { ctx in
        try await PixelSidebarRow.picker(ctx)
      }
      s.test("switch: swipe frames and a tile's pick", timeout: 300, requires: needs) { ctx in try await PixelSidebarRow.switching(ctx) }
      s.test("numbers: ⌘ held", timeout: 300, requires: needs) { ctx in try await PixelSidebarRow.numbers(ctx) }
      s.test("overview: the Workspaces sheet", timeout: 300, requires: needs) { ctx in
        try await PixelSidebarRow.overview(ctx)
      }
    }]
  }
}

@MainActor
enum PixelSidebarRow {
  static let area = "sidebar-row"
  static let schemes: [ColorSchemeSetting] = [.light, .dark]
  /// The window's content for every capture (1200×760 on a 1280×800 screen).
  static let contentSize = NSSize(width: 1200, height: 760)
  /// The sidebar's width for every capture.
  static let sidebarWidth: CGFloat = 260
  /// The fixed workspaces: title and icon (emoji and SF Symbols both), made in this order after the profile's own.
  static let fixedWorkspaces: [(String, String)] = [
    ("Pixel Home", "house.fill"), ("Reading", "📖"), ("Design", "🎨"), ("Code", "chevron.left.forwardslash.chevron.right"),
    ("Music", "🎵"), ("Travel", "airplane"),
  ]

  struct Rig {
    let ctx: E2EContext
    let d: any E2EShellDriving
    let w: NSWindow
    let app: AppState
    let row: WorkspaceRowController
    let home: Workspace
    let others: [Workspace]
    let pages: [BrowserTab]
    let away: NSPoint
  }

  // MARK: Rig

  /// Row mode on, a docked 260 pt sidebar in a 1200×760 window, the fixed workspaces with four fixed pages in the first,
  /// that one current, the pointer over the page. Everything made is taken away again afterwards.
  static func rig(_ ctx: E2EContext, extraWorkspaces: Int = 0, pageCount: Int = 4) async throws -> Rig {
    if !E2ECapture.isAvailable { try ctx.skip("window capture unavailable") }
    let (d, w) = try await ctx.shell()
    let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    try workspaceRowOn(ctx, app)
    let row = try ctx.unwrap(app.workspaceRow, "row controller")
    let previousScheme = app.preferences.colorScheme
    let previousSize = w.contentView?.bounds.size ?? contentSize
    let previousWidth = app.layout.leftPanelWidth
    let start = app.currentWorkspace
    ctx.onCleanup {
      app.colorScheme = previousScheme
      app.layout.leftPanelWidth = previousWidth
      w.setContentSize(previousSize)
      if let start { app.actions.goToWorkspace(start) }
    }
    try await PixelScreen.moveToTwoX(w, ctx)
    w.setContentSize(contentSize)
    app.layout.leftPanelWidth = sidebarWidth
    app.colorScheme = .light

    var made: [Workspace] = []
    for (title, icon) in fixedWorkspaces {
      made.append(app.actions.createWorkspace(title: title, icon: icon, goTo: false))
    }
    let icons = ["🌿", "🔥", "🌈", "🤖", "🛠️", "💬", "☀️", "🎮"]
    for i in 0..<extraWorkspaces {
      made.append(app.actions.createWorkspace(title: "Space \(i + 1)", icon: icons[i % icons.count], goTo: false))
    }
    ctx.onLateCleanup {
      for ws in made { await d.e2eDeleteWorkspace(id: ws.id.uuidString) }
    }
    let home = made[0]
    await d.e2eSelectWorkspace(id: home.id.uuidString)
    try await ctx.waitUntil("Pixel Home current", timeout: 3) { app.currentWorkspace === home }
    let names = ["Morning notes", "Recipes to try", "Flight times", "Garden plan", "Reading list", "Weekly review", "Photos",
                 "Bills", "Recital", "Packing", "Library", "Calendar", "Notes", "Ideas", "Budget", "Groceries", "Workouts",
                 "Letters", "Maps", "Weather", "News", "Projects", "Inbox", "Archive", "Drafts", "Music", "Films", "Books",
                 "Games", "Later"]
    let urls = try (0..<pageCount).map { try ctx.fixture("/tab", ["n": names[$0 % names.count]]) }
    let ids = await d.e2eCreateTabs(urls: urls, parents: Array(repeating: nil, count: urls.count), workspaceID: home.id.uuidString)
    try ctx.require(ids.count == urls.count, "made \(urls.count) pages", "\(ids.count)")
    for extra in home.tabs.map(\.id.uuidString) where !ids.contains(extra) { await d.e2eCloseTab(id: extra) }
    let pages = try ids.map { id in try ctx.unwrap(UUID(uuidString: id).flatMap { app.library.tab(withID: $0) }, "page \(id)") }
    // The first page current, its row laid out; every page's title in.
    if let first = ids.first {
      try await ctx.waitUntil("the first page's row laid out", timeout: 6) { d.e2eSidebarRowFrame(tabID: first) != nil }
      try await ctx.clickRow(d, w, first)
    }
    // Fixed titles: a page not yet shown has no title of its own (its row would show its address, with the fixtures'
    // port in it).
    for (i, page) in pages.enumerated() { page.overriddenTitle = names[i % names.count] }
    if let first = pages.first { _ = try? await ctx.readyBrowser(d, w, first.id.uuidString, fixtureReady: false) }
    await ctx.sleep(0.35)
    let content = try ctx.unwrap(w.contentView, "content view")
    let away = NSPoint(x: content.bounds.maxX - 60, y: content.bounds.midY)
    await E2EInput.hover(to: away, in: w)
    await ctx.sleep(0.2)
    return Rig(ctx: ctx, d: d, w: w, app: app, row: row, home: home, others: Array(made.dropFirst()), pages: pages, away: away)
  }

  static func setScheme(_ rig: Rig, _ scheme: ColorSchemeSetting) async {
    rig.app.colorScheme = scheme
    await rig.ctx.sleep(0.25)
  }

  // MARK: Capture

  /// The sidebar's column of the window (its full height): the surfaces of this area live there.
  static func sidebarRect(_ rig: Rig) -> NSRect {
    let h = rig.w.contentView?.bounds.height ?? contentSize.height
    return NSRect(x: 0, y: 0, width: sidebarWidth + 16, height: h)
  }

  /// Writes `image` at `pixel/<area>/<path>.png` (or `pixel-context/…`) under the run's artifacts.
  @discardableResult
  static func write(_ ctx: E2EContext, _ image: CGImage, _ path: String, context: Bool = false) -> URL? {
    if E2EPrivacy.enabled && !E2EPrivacy.keepsCaptures { return nil }
    guard ctx.environmentBlock == nil else { ctx.log("pixel \(path): not kept (ENV)"); return nil }
    let root = ctx.runner.outputDirectory.appendingPathComponent("artifacts", isDirectory: true)
      .appendingPathComponent(context ? "pixel-context" : "pixel", isDirectory: true)
      .appendingPathComponent(area, isDirectory: true)
    let url = root.appendingPathComponent(path + ".png")
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    guard let png = E2ECapture.pngData(image) else { return nil }
    do { try png.write(to: url) } catch { ctx.log("pixel \(path): write failed \(error)"); return nil }
    ctx.log("pixel \(path): \(image.width)×\(image.height)")
    return url
  }

  /// The sidebar (or `rect`) of the main window as `<surface>/<state>/<appearance>`.
  static func shoot(_ rig: Rig, _ surface: String, _ state: String, _ look: String, rect: NSRect? = nil) {
    let path = "\(surface)/\(state)/\(look)"
    guard let image = E2ESettledCapture.image(rig.w, name: path).image else { rig.ctx.log("pixel \(path): no image"); return }
    write(rig.ctx, image, path, context: true)
    guard let cut = E2ERegion.crop(image, rig.w, rect ?? sidebarRect(rig)) else { rig.ctx.log("pixel \(path): no crop"); return }
    write(rig.ctx, cut, path)
  }

  /// A popover's own window as `<surface>/<state>/<appearance>`, the main window beside it for context.
  static func shootWindow(_ rig: Rig, _ window: NSWindow, _ surface: String, _ state: String, _ look: String) {
    let path = "\(surface)/\(state)/\(look)"
    if let main = E2ESettledCapture.image(rig.w, name: path).image { write(rig.ctx, main, path, context: true) }
    guard let image = E2ESettledCapture.image(window, name: path).image else { rig.ctx.log("pixel \(path): no popover image"); return }
    rig.ctx.log("pixel \(path): window \(type(of: window)) frame \(NSStringFromRect(window.frame))")
    write(rig.ctx, image, path)
  }

  static func frame(_ rig: Rig, _ id: String) -> NSRect? { E2EViewFrames.frame(id, in: rig.w) }

  /// Every scroll view under `view`, outermost first.
  static func scrollViews(in view: NSView?) -> [NSScrollView] {
    guard let view else { return [] }
    let own: [NSScrollView] = (view as? NSScrollView).map { [$0] } ?? []
    return own + view.subviews.flatMap { scrollViews(in: $0) }
  }

  static func popoverWindow(_ rig: Rig, _ id: String) -> NSWindow? {
    NSApp.windows.first { $0 !== rig.w && $0.isVisible && E2EViewFrames.frame(id, in: $0) != nil }
  }

  static func openRow(_ rig: Rig) async throws {
    if !rig.row.isVisible { rig.row.iconClicked() }
    try await rig.ctx.waitUntil("the row is out and still", timeout: 4) { rig.row.isInteractive }
    await E2EInput.hover(to: rig.away, in: rig.w)
    await rig.ctx.sleep(0.25)
  }

  static func closeRow(_ rig: Rig) async throws {
    if rig.row.isVisible { rig.row.dismiss() }
    try await rig.ctx.waitUntil("the row is in", timeout: 4) { !rig.row.isVisible }
    await rig.ctx.sleep(0.15)
  }

  static func tileFrame(_ rig: Rig, _ ws: Workspace) -> NSRect? {
    (rig.d as? E2EShellAdapter)?.e2eVisibleWorkspaceTileFrame(workspaceID: ws.id.uuidString)
  }

  // MARK: Title

  /// The column as people have it, with pinned, pinned and unpinned pages: six pinned pages, two pinned pages above
  /// the hairline and four under it; then none pinned, the hairline right under the title. The title's icon is as far
  /// from the pinned pages as from the first pinned page's icon or the hairline (`TabColumnView.favoritesToTitle` 23,
  /// `titleToFirstPage` 10, `titleToActions` 10: 33 pt as you see them), and its name starts where the pages' names do
  /// (`WorkspaceRowTitle.nameGap`).
  static func spacing(_ ctx: E2EContext) async throws {
    let rig = try await rig(ctx, pageCount: 6)
    let app = rig.app
    var favorites: [BrowserTab] = []
    for name in ["Mail", "Calendar", "Docs", "Music", "Maps", "Notes"] {
      if let tab = app.actions.addFavorite(url: try ctx.fixture("/tab", ["n": name]), title: name, open: false) { favorites.append(tab) }
    }
    ctx.onCleanup { for tab in favorites where tab.isFavorite { app.actions.unfavorite(tab) } }
    try ctx.require(favorites.count == 6, "six favorites", "\(favorites.count)")
    // Two pages pinned: they go above the hairline (`togglePin` moves them), the other four stay under it.
    let pinned = Array(rig.pages[1...2])
    for page in pinned { app.actions.togglePin(page, notify: false) }
    try await ctx.waitUntil("two locked pages", timeout: 3) { pinned.allSatisfy(\.pinned) }
    await ctx.sleep(1.0)
    for scheme in schemes {
      await setScheme(rig, scheme)
      shoot(rig, "spacing", "rest", scheme.rawValue)
    }
    // Hovered, for the spacing with the pointer on the workspace section: its end
    // lights the title's pill and shows the ⋯; its name is the workspaces button. Shots only; where the pointer can't
    // be moved (a virtual test Mac), they're skipped.
    await spacingHoverShots(rig, "rest", name: true)
    await setScheme(rig, .light)
    // Window coordinates (y up). Rows are `RowSize.pitch` with `RowSize.pill` inset by `RowSize.pillInset`.
    let title = try ctx.unwrap(frame(rig, "sidebar.workspaceTitle"), "the title")
    var pinnedPills: [NSRect] = []
    for page in pinned {
      pinnedPills.append(try ctx.unwrap(await ctx.rowFrame(rig.d, page.id.uuidString), "a locked row").insetBy(dx: 0, dy: RowSize.pillInset))
    }
    let firstPinned = try ctx.unwrap(pinnedPills.max { $0.maxY < $1.maxY }, "the first locked row")
    ctx.log("spacing: title \(title) first locked \(firstPinned) applets \(String(describing: frame(rig, "applets")))")
    ctx.expect(abs(title.minY - firstPinned.maxY - Sidebar.titleToFirstPage) < 1,
               "titleToFirstPage from the title's pill to the first locked page's", "\(title.minY - firstPinned.maxY)")
    if let favorites = frame(rig, "applets") {
      ctx.expect(abs(favorites.minY - title.maxY - Sidebar.favoritesToTitle) < 1, "favoritesToTitle from the applets to the title's pill",
                 "\(favorites.minY - title.maxY)")
    }
    if let name = frame(rig, "workspaceRow.titleText") {
      // A page's name: its pill's 5 pt, the 25 pt icon column, 5 pt.
      let pageName = Metrics.tabPadding + Metrics.leftIconWidth + Metrics.tabPadding
      ctx.expect(abs(name.minX - title.minX - pageName) < 1, "the name starts where the pages' names do",
                 "\(name.minX - title.minX) vs \(pageName)")
    }

    // None pinned: the hairline is the list's first row, 10 pt under the title's pill (its line 21 pt under it), then
    // 8 pt to the New Page button's pill and its 40 pt row to the first page's.
    for page in pinned { app.actions.togglePin(page, notify: false) }
    try await ctx.waitUntil("no locked pages", timeout: 3) { !pinned.contains(where: \.pinned) }
    await ctx.sleep(1.0)
    for scheme in schemes {
      await setScheme(rig, scheme)
      shoot(rig, "spacing", "divider", scheme.rawValue)
    }
    await spacingHoverShots(rig, "divider", name: false)
    await setScheme(rig, .light)
    let titleNow = try ctx.unwrap(frame(rig, "sidebar.workspaceTitle"), "the title")
    var pills: [NSRect] = []
    for page in rig.pages {
      if let r = await ctx.rowFrame(rig.d, page.id.uuidString) { pills.append(r.insetBy(dx: 0, dy: RowSize.pillInset)) }
    }
    let firstPage = try ctx.unwrap(pills.max { $0.maxY < $1.maxY }, "the first page's row")
    let toFirst: CGFloat = Sidebar.titleToActions + TabListRowMetrics.actionsHeight + Sidebar.actionsToFirstPage + RowSize.pitch
    ctx.log("spacing divider: title \(titleNow) first page \(firstPage)")
    ctx.expect(abs(titleNow.minY - firstPage.maxY - toFirst) < 1, "the hairline's row and New Page between the title and the first page",
               "\(titleNow.minY - firstPage.maxY)")
  }

  /// The column with the pointer on the title's end (its pill lit, the ⋯) and, with `name`, on its name (the workspaces
  /// button), in both looks.
  static func spacingHoverShots(_ rig: Rig, _ state: String, name: Bool) async {
    for scheme in schemes {
      await setScheme(rig, scheme)
      let look = scheme.rawValue
      guard let t = frame(rig, "sidebar.workspaceTitle") else { return }
      await E2EInput.hover(to: NSPoint(x: t.maxX - 30, y: t.midY), in: rig.w)
      let lit = await rig.ctx.poll(timeout: 2) { frame(rig, "workspaceRow.settings") != nil }
      guard lit else {
        rig.ctx.log("spacing \(state): the pointer didn't reach the title here; no hover shots")
        await E2EInput.hover(to: rig.away, in: rig.w)
        return
      }
      await rig.ctx.sleep(0.2)
      shoot(rig, "spacing", "\(state)-hover", look)
      if name, let n = frame(rig, "workspaceRow.titleText") {
        await E2EInput.hover(to: NSPoint(x: n.midX, y: n.midY), in: rig.w)
        await rig.ctx.sleep(0.35)
        shoot(rig, "spacing", "\(state)-hovername", look)
      }
      await E2EInput.hover(to: rig.away, in: rig.w)
      try? await closeRow(rig)
      await rig.ctx.sleep(0.2)
    }
  }

  static func title(_ ctx: E2EContext) async throws {
    let rig = try await rig(ctx)
    let titleRect = { () -> NSRect in
      let t = frame(rig, "sidebar.workspaceTitle") ?? .zero
      return NSRect(x: 0, y: t.minY - 12, width: sidebarWidth + 16, height: t.height + 24)
    }
    for scheme in schemes {
      await setScheme(rig, scheme)
      let look = scheme.rawValue
      logTitleGlyph(rig)
      // Every drawn layer in the icon's slot, in window points: where the app puts the workspace's glyph.
      if let icon = frame(rig, "workspaceRow.icon") {
        for line in PixelLayers.layers(in: rig.w, rect: icon) { ctx.log("\(look): title icon layer \(line)") }
      }
      shoot(rig, "title", "rest", look, rect: titleRect())
      let t = try ctx.unwrap(frame(rig, "sidebar.workspaceTitle"), "the title")
      // Its end: the fill and the ⋯, the row not dropped (off the workspaces button).
      await E2EInput.hover(to: NSPoint(x: t.maxX - 30, y: t.midY), in: rig.w)
      try await ctx.waitUntil("\(look): the ⋯ shows", timeout: 2) { frame(rig, "workspaceRow.settings") != nil }
      await ctx.sleep(0.2)
      if rig.row.isVisible { ctx.log("\(look): the row dropped on the title's end") }
      shoot(rig, "title", "hover", look, rect: titleRect())
      await E2EInput.hover(to: rig.away, in: rig.w)
      try await closeRow(rig)
      await ctx.sleep(0.15)

      rig.others[1].showBadge = true
      await ctx.sleep(0.2)
      shoot(rig, "title", "unread", look, rect: titleRect())
      rig.others[1].showBadge = false

      let oldTitle = rig.home.title
      rig.app.actions.editWorkspace(rig.home, title: "Pixel Home with a much longer name than fits", icon: rig.home.icon ?? "")
      await ctx.sleep(0.25)
      shoot(rig, "title", "longname", look, rect: titleRect())
      rig.app.actions.editWorkspace(rig.home, title: oldTitle ?? "Pixel Home", icon: rig.home.icon ?? "")
      await ctx.sleep(0.15)
    }
    try await ink(rig) {
      shoot(rig, "title", "rest", "ink", rect: titleRect())
    }
  }

  /// Diagnosis (the app's title glyph sat half a pixel high): the title's view under its icon and any raised sublayer
  /// with a picture (the app's glyph layer, zPosition 5), in window points.
  static func logTitleGlyph(_ rig: Rig) {
    guard let t = frame(rig, "sidebar.workspaceTitle"), let root = rig.w.contentView?.superview ?? rig.w.contentView else { return }
    var view = root.hitTest(root.convert(NSPoint(x: t.minX + 24, y: t.midY), from: nil))
    while let v = view {
      if let layer = v.layer, let glyph = layer.sublayers?.first(where: { $0.zPosition == 5 && $0.contents != nil && !$0.isHidden }) {
        let inWindow = v.convert(glyph.frame, to: nil)
        rig.ctx.log("title glyph: \(type(of: v)) layer frame \(NSStringFromRect(glyph.frame)) in window \(NSStringFromRect(inWindow)) title view frame \(NSStringFromRect(v.convert(v.bounds, to: nil)))")
        return
      }
      view = v.superview
    }
    rig.ctx.log("title glyph: no raised layer found")
  }

  /// An incognito workspace current (the Ink glass look), `body`, then back home.
  static func ink(_ rig: Rig, _ body: () async throws -> Void) async throws {
    let ws = rig.app.actions.createWorkspace(title: "Private", icon: "🕶️", isPrivate: true, goTo: false)
    rig.ctx.onLateCleanup { await rig.d.e2eDeleteWorkspace(id: ws.id.uuidString) }
    let url = try rig.ctx.fixture("/tab", ["n": "Private page"])
    let made = await rig.d.e2eCreateTabs(urls: [url], parents: [nil], workspaceID: ws.id.uuidString)
    for id in made { UUID(uuidString: id).flatMap { rig.app.library.tab(withID: $0) }?.overriddenTitle = "Private page" }
    await rig.d.e2eSelectWorkspace(id: ws.id.uuidString)
    try await rig.ctx.waitUntil("the incognito workspace current", timeout: 3) { rig.app.currentWorkspace === ws }
    await rig.ctx.sleep(1.0)
    try await body()
    await rig.d.e2eSelectWorkspace(id: rig.home.id.uuidString)
    try await rig.ctx.waitUntil("back home", timeout: 3) { rig.app.currentWorkspace === rig.home }
    await rig.ctx.sleep(0.6)
  }

  // MARK: Row

  static func row(_ ctx: E2EContext) async throws {
    let rig = try await rig(ctx)
    for scheme in schemes {
      await setScheme(rig, scheme)
      let look = scheme.rawValue
      try await openRow(rig)
      shoot(rig, "row", "rest", look)

      let other = rig.others[1]
      let tile = try ctx.unwrap(tileFrame(rig, other), "a tile")
      await E2EInput.hover(to: NSPoint(x: tile.midX, y: tile.midY), in: rig.w)
      await ctx.sleep(0.5)
      shoot(rig, "row", "tile-hover", look)
      // Pressed: the mouse held down on it (sinks half a point), let go off the tile so nothing is picked.
      let press = await E2EDragGesture.begin(at: NSPoint(x: tile.midX, y: tile.midY), in: rig.w, hold: 0.3)
      shoot(rig, "row", "tile-pressed", look)
      await press.move(to: rig.away, duration: 0.15)
      await press.release()
      await E2EInput.hover(to: rig.away, in: rig.w)
      if rig.app.currentWorkspace !== rig.home {
        ctx.log("\(look): the press picked a workspace; back home")
        await rig.d.e2eSelectWorkspace(id: rig.home.id.uuidString)
      }
      try await openRow(rig)

      other.showBadge = true
      await ctx.sleep(0.5)
      shoot(rig, "row", "unread", look)
      other.showBadge = false

      other.liveState.isTabDropTarget = true
      await ctx.sleep(0.5)
      shoot(rig, "row", "droptarget", look)
      other.liveState.isTabDropTarget = false
      await ctx.sleep(0.3)

      // Pinned (the icon clicked) and → once: the ring on a tile Return goes to.
      await E2EInput.press(.rightArrow, in: rig.w)
      await ctx.sleep(0.5)
      if rig.row.keyboardFocus == nil { ctx.log("\(look): → left no keyboard ring") }
      shoot(rig, "row", "focus", look)
      try await closeRow(rig)
    }
    try await ink(rig) {
      try await openRow(rig)
      shoot(rig, "row", "rest", "ink")
      try await closeRow(rig)
    }
  }

  // MARK: Strip

  static func strip(_ ctx: E2EContext) async throws {
    // Six of ours, eight more and the profile's own fill balanced rows (grid); sixteen more scroll it past three rows
    // (overflow: opened on the last workspace, so it's scrolled down).
    let rig = try await rig(ctx, extraWorkspaces: 8)
    workspaceRowGrid(ctx, rig.row)
    ctx.log("strip: \(WorkspaceRowSlots.regular(rig.app).count) workspaces in the grid")
    for scheme in schemes {
      await setScheme(rig, scheme)
      try await openRow(rig)
      shoot(rig, "strip", "grid", scheme.rawValue)
      try await closeRow(rig)
    }
    var more: [Workspace] = []
    for i in 0..<16 {
      let icons = ["🧭", "📦", "🧪", "🪴", "🎯", "🧩", "📷", "🍋", "🚲", "⛵️", "🎹", "🗂️", "🧵", "🪐", "🍀", "🔔"]
      more.append(rig.app.actions.createWorkspace(title: "More \(i + 1)", icon: icons[i], goTo: false))
    }
    ctx.onLateCleanup { for ws in more { await rig.d.e2eDeleteWorkspace(id: ws.id.uuidString) } }
    let last = try ctx.unwrap(more.last, "the last workspace")
    for id in await rig.d.e2eCreateTabs(urls: [try ctx.fixture("/tab", ["n": "Last"])], parents: [nil], workspaceID: last.id.uuidString) {
      UUID(uuidString: id).flatMap { rig.app.library.tab(withID: $0) }?.overriddenTitle = "Last"
    }
    await rig.d.e2eSelectWorkspace(id: last.id.uuidString)
    try await ctx.waitUntil("on the last workspace", timeout: 3) { rig.app.currentWorkspace === last }
    await ctx.sleep(0.6)
    ctx.log("strip: \(WorkspaceRowSlots.regular(rig.app).count) workspaces in the overflow")
    for scheme in schemes {
      await setScheme(rig, scheme)
      try await openRow(rig)
      shoot(rig, "strip", "overflow", scheme.rawValue)
      try await closeRow(rig)
    }
  }

  // MARK: Drip

  /// Timeline times (s) of `WorkspaceDripGeometry`'s 0.73 s pour the frames are held at.
  static let dripTimes: [Double] = [0.05, 0.15, 0.25, 0.35, 0.45, 0.55, 0.64, 0.72]

  /// Diagnosis only: with `DEW_PX_LAYERDUMP=1` in the app's environment, the view's Core Animation tree goes to
  /// the log (class, frame, opacity, group opacity, fill, filters), so two runs' trees at one held frame can be
  /// compared. Logs only; captures are unchanged.
  static func logLayers(_ ctx: E2EContext, _ view: NSView, _ label: String) {
    guard ProcessInfo.processInfo.environment["DEW_PX_LAYERDUMP"] == "1", let root = view.layer else { return }
    func color(_ c: CGColor?) -> String {
      guard let c else { return "-" }
      return (c.components ?? []).map { String(format: "%.4f", $0) }.joined(separator: ",") + "@" + (c.colorSpace?.name as String? ?? "?")
    }
    var lines = 0
    func walk(_ l: CALayer, _ depth: Int) {
      guard lines < 400 else { return }
      lines += 1
      let f = l.frame
      var s = String(repeating: "  ", count: depth) + "\(type(of: l))"
      if let d = l.delegate { s += " d=\(type(of: d))" }
      s += String(format: " f=(%.2f,%.2f %.2fx%.2f) op=%.4f", f.minX, f.minY, f.width, f.height, l.opacity)
      s += " grp=\(l.allowsGroupOpacity) hid=\(l.isHidden) clip=\(l.masksToBounds)"
      if l.backgroundColor != nil { s += " bg=\(color(l.backgroundColor))" }
      if let sh = l as? CAShapeLayer { s += " fill=\(color(sh.fillColor))" }
      if let cf = l.compositingFilter { s += " comp=\(cf)" }
      if let fs = l.filters, !fs.isEmpty { s += " filters=\(fs)" }
      if let fs = l.backgroundFilters, !fs.isEmpty { s += " bgfilters=\(fs.count)" }
      if l.cornerRadius > 0 { s += String(format: " r=%.2f %@", l.cornerRadius, l.cornerCurve.rawValue) }
      if let sh = l as? CAShapeLayer, let p = sh.path { let b = p.boundingBox; s += String(format: " path(%.1f,%.1f %.1fx%.1f)", b.minX, b.minY, b.width, b.height) }
      if l.mask != nil { s += " mask" }
      if l.shadowOpacity > 0 { s += String(format: " shadow=%.3f", l.shadowOpacity) }
      if let c = l.contents { s += " contents=\(type(of: c as AnyObject))" }
      ctx.log("layers \(label): \(s)")
      for sub in l.sublayers ?? [] { walk(sub, depth + 1) }
    }
    walk(root, 0)
  }

  /// Diagnosis only, with `DEW_PX_LAYERDUMP=1`: every view whose type names a bubble (the workspace title's), its
  /// frame in the window and its layer tree.
  static func logBubbles(_ ctx: E2EContext, _ root: NSView, _ label: String) {
    guard ProcessInfo.processInfo.environment["DEW_PX_LAYERDUMP"] == "1" else { return }
    func find(_ v: NSView) {
      if String(describing: type(of: v)).contains("Bubble") {
        let f = v.convert(v.bounds, to: nil)
        ctx.log(String(format: "layers bubble %@: %@ in window (%.2f,%.2f %.2fx%.2f)", label, String(describing: type(of: v)), f.minX, f.minY, f.width, f.height))
        logLayers(ctx, v, "bubble \(label)")
      }
      for sub in v.subviews { find(sub) }
    }
    find(root)
  }

  static func drip(_ ctx: E2EContext) async throws {
    let rig = try await rig(ctx)
    let view = try ctx.unwrap(rig.row.view, "row view")
    ctx.onCleanup { view.dripHeldAt = nil }
    for scheme in schemes {
      await setScheme(rig, scheme)
      let look = scheme.rawValue
      view.dripHeldAt = dripTimes[0]
      rig.row.iconClicked()
      try await ctx.waitUntil("\(look): the row is pouring out", timeout: 3) { rig.row.isVisible }
      await E2EInput.hover(to: rig.away, in: rig.w)
      for (i, t) in dripTimes.enumerated() {
        view.dripHeldAt = t
        await ctx.sleep(0.4)
        shoot(rig, "drip", "open", String(format: "f%02d-%@", i, look))
        if i == dripTimes.count - 1 { logLayers(ctx, view, "drip open \(look) t=\(t)") }
        if i == 3, let root = rig.w.contentView { logBubbles(ctx, root, "drip open \(look) t=\(t)") }
      }
      view.dripHeldAt = nil
      try await ctx.waitUntil("\(look): the row is out", timeout: 3) { rig.row.isInteractive }
      await ctx.sleep(0.5)
      logLayers(ctx, view, "rest \(look)")
      // Closing: the same times, backwards.
      view.dripHeldAt = dripTimes.last
      rig.row.dismiss()
      for (i, t) in dripTimes.reversed().enumerated() {
        view.dripHeldAt = t
        await ctx.sleep(0.4)
        shoot(rig, "drip", "close", String(format: "f%02d-%@", i, look))
      }
      view.dripHeldAt = nil
      try await ctx.waitUntil("\(look): the row is in", timeout: 4) { !rig.row.isVisible }
      await ctx.sleep(0.4)
    }
  }

  // MARK: Pages

  static func pages(_ ctx: E2EContext) async throws {
    let rig = try await rig(ctx)
    for scheme in schemes {
      await setScheme(rig, scheme)
      let look = scheme.rawValue
      shoot(rig, "pages", "rest", look)

      let second = rig.pages[1]
      let r = try ctx.unwrap(rig.d.e2eSidebarRowFrame(tabID: second.id.uuidString), "the second page's row")
      await E2EInput.hover(to: NSPoint(x: r.midX, y: r.midY), in: rig.w)
      await ctx.sleep(0.8)   // past the long hover's 0.3 s (⋯ and the lock)
      shoot(rig, "pages", "hover", look)
      await E2EInput.hover(to: rig.away, in: rig.w)
      await ctx.sleep(0.4)

      let third = rig.pages[2]
      rig.app.runtime.unload(third)
      try await ctx.waitUntil("\(look): the third page freed", timeout: 5) { rig.d.e2eBrowser(tabID: third.id.uuidString) == nil }
      await ctx.sleep(0.8)
      shoot(rig, "pages", "unloaded", look)

      rig.app.sidebar.renamingTabID = rig.pages[3].id
      await ctx.sleep(0.6)
      shoot(rig, "pages", "renaming", look)
      rig.app.sidebar.renamingTabID = nil
      await ctx.sleep(0.4)
    }
    // Overflow: thirty pages, the list scrolled to its end (the current page last).
    let many = try await PixelSidebarRow.rig(ctx, pageCount: 30)
    if let last = many.pages.last {
      try await ctx.clickRow(many.d, many.w, last.id.uuidString)
      await E2EInput.hover(to: many.away, in: many.w)
    }
    for scheme in schemes {
      await setScheme(many, scheme)
      shoot(many, "pages", "overflow", scheme.rawValue)
    }
  }

  // MARK: Settings

  static func settings(_ ctx: E2EContext) async throws {
    let rig = try await rig(ctx)
    let ws = rig.home
    ctx.onCleanup {
      ws.liveState.editingAttribute = nil
      if ws.isPrivate { rig.app.actions.editWorkspace(ws, isPrivate: false, userInitiated: false) }
    }
    @MainActor func open(_ look: String) async throws -> NSWindow {
      ws.liveState.editingAttribute = .settings
      try await ctx.waitUntil("\(look): Workspace Settings opens", timeout: 3) { popoverWindow(rig, "workspaceSettings.name") != nil }
      await ctx.sleep(0.7)
      return try ctx.unwrap(popoverWindow(rig, "workspaceSettings.name"), "Workspace Settings' window")
    }
    @MainActor func close(_ look: String) async throws {
      ws.liveState.typedTitle = ws.title ?? ""
      ws.liveState.editingAttribute = nil
      try await ctx.waitUntil("\(look): Workspace Settings closes", timeout: 3) { popoverWindow(rig, "workspaceSettings.name") == nil }
      await ctx.sleep(0.4)
    }
    for scheme in schemes {
      await setScheme(rig, scheme)
      let look = scheme.rawValue
      var pop = try await open(look)
      shootWindow(rig, pop, "settings", "rest", look)

      ws.liveState.typedTitle = "Pixel Studio"
      await ctx.sleep(0.5)
      shootWindow(rig, pop, "settings", "name-changed", look)
      ws.liveState.typedTitle = ""
      await ctx.sleep(0.5)
      shootWindow(rig, pop, "settings", "name-empty", look)
      ws.liveState.typedTitle = ws.title ?? ""
      await ctx.sleep(0.3)

      if let icon = E2EViewFrames.frame("workspaceSettings.icon", in: pop) {
        await E2EInput.hover(to: NSPoint(x: icon.midX, y: icon.midY), in: pop)
        await ctx.sleep(0.5)
        shootWindow(rig, pop, "settings", "icon-hover", look)
        await E2EInput.hover(to: NSPoint(x: icon.midX + 150, y: icon.midY - 60), in: pop)
      } else {
        ctx.log("\(look): no icon button in the popover")
      }
      try await close(look)

      rig.app.actions.editWorkspace(ws, isPrivate: true, userInitiated: false)
      await ctx.sleep(0.6)
      pop = try await open(look)
      shootWindow(rig, pop, "settings", "incognito-on", look)
      try await close(look)
      rig.app.actions.editWorkspace(ws, isPrivate: false, userInitiated: false)
      await ctx.sleep(0.6)

      // A new untitled workspace's settings (Surprise me), opened as settings so no field takes the keyboard.
      let fresh = rig.app.actions.createWorkspace(title: "", icon: "circle.fill", goTo: false)
      ctx.onLateCleanup { await rig.d.e2eDeleteWorkspace(id: fresh.id.uuidString) }
      fresh.liveState.typedTitle = ""
      await rig.d.e2eSelectWorkspace(id: fresh.id.uuidString)
      try await ctx.waitUntil("\(look): the new workspace current", timeout: 3) { rig.app.currentWorkspace === fresh }
      await ctx.sleep(0.5)
      fresh.liveState.editingAttribute = .settings
      try await ctx.waitUntil("\(look): its settings open", timeout: 3) { popoverWindow(rig, "workspaceSettings.name") != nil }
      await ctx.sleep(0.7)
      if let p = popoverWindow(rig, "workspaceSettings.name") { shootWindow(rig, p, "settings", "new", look) }
      fresh.liveState.editingAttribute = nil
      try await ctx.waitUntil("\(look): its settings close", timeout: 3) { popoverWindow(rig, "workspaceSettings.name") == nil }
      await rig.d.e2eSelectWorkspace(id: rig.home.id.uuidString)
      try await ctx.waitUntil("\(look): back home", timeout: 3) { rig.app.currentWorkspace === rig.home }
      await rig.d.e2eDeleteWorkspace(id: fresh.id.uuidString)
      await ctx.sleep(0.5)
    }
  }

  // MARK: Picker

  static func picker(_ ctx: E2EContext) async throws {
    let rig = try await rig(ctx)
    let ws = rig.home
    let oldIcon = ws.icon
    rig.app.actions.editWorkspace(ws, icon: "📖", iconURL: .some(nil))
    ctx.onCleanup {
      ws.liveState.editingAttribute = nil
      rig.app.actions.editWorkspace(ws, icon: oldIcon ?? "house.fill", iconURL: .some(nil))
    }
    for scheme in schemes {
      await setScheme(rig, scheme)
      let look = scheme.rawValue
      ws.liveState.editingAttribute = .icon
      try await ctx.waitUntil("\(look): the icon picker opens", timeout: 3) { popoverWindow(rig, "workspaceSettings.iconPicker") != nil }
      await ctx.sleep(0.8)
      let pop = try ctx.unwrap(popoverWindow(rig, "workspaceSettings.iconPicker"), "the picker's window")
      shootWindow(rig, pop, "picker", "emojis", look)
      // Scrolled: from macOS 26 the grid fades out under the search (`SoftTopScrollEdge`, eased in over its first 16
      // pt), half way at 8 pt and whole at 60 (a section's title under the edge). The grid's own scroll view: the
      // popover's scroll view whose content is taller than it.
      if let grid = scrollViews(in: pop.contentView).first(where: { ($0.documentView?.bounds.height ?? 0) > $0.contentView.bounds.height + 60 }) {
        for (y, state) in [(CGFloat(8), "emojis-scrolled-8"), (60, "emojis-scrolled-60"), (0, "")] {
          let clip = grid.contentView, doc = grid.documentView?.bounds.height ?? 0
          clip.scroll(to: NSPoint(x: 0, y: clip.isFlipped ? y : max(0, doc - clip.bounds.height - y)))
          grid.reflectScrolledClipView(clip)
          await ctx.sleep(0.6)
          if !state.isEmpty { shootWindow(rig, pop, "picker", state, look) }
        }
      } else {
        ctx.log("\(look): no scrolling grid in the picker")
      }

      let pickerFrame = try ctx.unwrap(E2EViewFrames.frame("workspaceSettings.iconPicker", in: pop), "the picker")
      // The tabs: three equal buttons across the picker's top (30 pt tall).
      @MainActor func tab(_ i: Int) -> NSPoint {
        NSPoint(x: pickerFrame.minX + pickerFrame.width * (CGFloat(i) + 0.5) / 3, y: pickerFrame.maxY - 15)
      }
      // A cell: the first one under the search field and the first section's header.
      if let cell = UIAnchors.ids(prefix: "workspaceSettings.iconCell.", in: pop).sorted().first.flatMap({ E2EViewFrames.frame($0, in: pop) }) {
        await E2EInput.hover(to: NSPoint(x: cell.midX, y: cell.midY), in: pop)
        await ctx.sleep(0.5)
        shootWindow(rig, pop, "picker", "cell-hover", look)
      } else {
        ctx.log("\(look): no cell probe in the picker")
      }
      await E2EInput.hover(to: NSPoint(x: pickerFrame.midX, y: pickerFrame.maxY + 40), in: pop)

      await E2EInput.click(at: tab(1), in: pop)
      await ctx.sleep(0.8)
      shootWindow(rig, pop, "picker", "icons", look)
      // Where the app puts the grid's cells and their glyphs (window points, y down), to a fraction of a pixel.
      ctx.log("\(look): picker layout \(Int(pop.backingScaleFactor))x, \(PixelLayers.frameLine("workspaceSettings.iconPicker", in: pop))")
      for name in ["house.fill", "briefcase.fill", "camera.fill", "photo.fill", "terminal.fill"] {
        let id = "workspaceSettings.iconCell.\(name)"
        ctx.log("\(look): picker layout \(PixelLayers.frameLine(id, in: pop))")
        if let r = E2EViewFrames.frame(id, in: pop) {
          let down = CGRect(x: r.minX, y: pop.frame.height - r.maxY, width: r.width, height: r.height)
          for line in PixelLayers.layers(in: pop, rect: down.insetBy(dx: 2, dy: 2)) { ctx.log("\(look): picker layout   \(name) \(line)") }
        }
      }
      await E2EInput.click(at: tab(2), in: pop)
      await ctx.sleep(0.8)
      shootWindow(rig, pop, "picker", "custom", look)
      await E2EInput.click(at: tab(0), in: pop)
      await ctx.sleep(0.8)
      // Search: the field under the tabs.
      await E2EInput.click(at: NSPoint(x: pickerFrame.midX, y: pickerFrame.maxY - 30 - 8 - 14), in: pop)
      await ctx.sleep(0.2)
      await E2EInput.type("cat", in: pop)
      await ctx.sleep(0.8)
      shootWindow(rig, pop, "picker", "emojis-search", look)
      ws.liveState.editingAttribute = nil
      try await ctx.waitUntil("\(look): the picker closes", timeout: 3) { popoverWindow(rig, "workspaceSettings.iconPicker") == nil }
      await ctx.sleep(0.4)
    }
  }

  // MARK: Switch

  /// Swipe amounts (toward the next workspace) the carousel is held at; the last frame is the landed one.
  static let swipeAmounts: [CGFloat] = [0, -0.25, -0.5, -0.75]

  static func switching(_ ctx: E2EContext) async throws {
    let rig = try await rig(ctx)
    // The next workspace has pages of its own, so its preview shows rows.
    let next = try ctx.unwrap(rig.app.library.visibleWorkspacesInThisWindow.drop { $0 !== rig.home }.dropFirst().first,
                              "the workspace after Pixel Home")
    let urls = try ["Shelf", "Sketches", "Palette"].map { try ctx.fixture("/tab", ["n": $0]) }
    if next.tabs.count < 3 {
      let ids = await rig.d.e2eCreateTabs(urls: urls, parents: [nil, nil, nil], workspaceID: next.id.uuidString)
      for (id, title) in zip(ids, ["Shelf", "Sketches", "Palette"]) {
        UUID(uuidString: id).flatMap { rig.app.library.tab(withID: $0) }?.overriddenTitle = title
      }
    }
    for scheme in schemes {
      await setScheme(rig, scheme)
      let look = scheme.rawValue
      let token = try ctx.unwrap(rig.row.debugBeginSwipe(), "\(look): a swipe begins")
      for (i, amount) in swipeAmounts.enumerated() {
        rig.row.debugSwipe(token, amount: amount)
        await ctx.sleep(0.4)
        if i == 2 { logPreviewText(rig) }
        shoot(rig, "switch", "swipe", String(format: "f%02d-%@", i, look))
      }
      rig.row.debugSwipe(token, amount: -1, complete: true, ended: true)
      try await ctx.waitUntil("\(look): landed on the next workspace", timeout: 3) { rig.app.currentWorkspace === next }
      await ctx.sleep(0.8)
      shoot(rig, "switch", "swipe", String(format: "f%02d-%@", swipeAmounts.count, look))

      // Back by a tile: the row opens on the next workspace, Pixel Home's tile is clicked, the row closes, home shows.
      try await openRow(rig)
      let tile = try ctx.unwrap(tileFrame(rig, rig.home), "Pixel Home's tile")
      await E2EInput.hover(to: NSPoint(x: tile.midX, y: tile.midY), in: rig.w)
      await E2EInput.click(at: NSPoint(x: tile.midX, y: tile.midY), in: rig.w)
      try await ctx.waitUntil("\(look): the tile goes home and the row closes", timeout: 3) {
        rig.app.currentWorkspace === rig.home && !rig.row.isVisible
      }
      await E2EInput.hover(to: rig.away, in: rig.w)
      await ctx.sleep(0.8)
      shoot(rig, "switch", "tile-landed", look)
    }
  }

  /// Diagnosis (the app's incoming preview once drew no text): every text field in the swipe's previews, how it
  /// stands.
  static func logPreviewText(_ rig: Rig) {
    guard let root = rig.w.contentView?.superview ?? rig.w.contentView else { return }
    var previews: [NSView] = []
    func find(_ v: NSView) {
      if v.identifier?.rawValue == E2EViewFrames.previewIdentifier { previews.append(v) }
      v.subviews.forEach(find)
    }
    find(root)
    rig.ctx.log("previews: \(previews.count)")
    // A label on screen for reference (the sidebar's own title or any drawn text field outside the previews).
    var reference: NSTextField?
    func firstField(_ v: NSView) {
      guard reference == nil, v.identifier?.rawValue != E2EViewFrames.previewIdentifier else { return }
      if let f = v as? NSTextField, !f.isHiddenOrHasHiddenAncestor, !f.visibleRect.isEmpty, !f.stringValue.isEmpty { reference = f; return }
      v.subviews.forEach(firstField)
    }
    firstField(root)
    if let f = reference {
      rig.ctx.log("reference field '\(f.stringValue.prefix(20))' visible \(NSStringFromRect(f.visibleRect)) contents \(f.layer?.contents.map { "\(type(of: $0))" } ?? "nil") sublayers \(f.layer?.sublayers?.count ?? 0) canDrawSubviewsIntoLayer \(f.superview?.canDrawSubviewsIntoLayer ?? false)")
    }
    for (k, preview) in previews.enumerated() {
      var fields: [NSTextField] = []
      func collect(_ v: NSView) { if let f = v as? NSTextField { fields.append(f) }; v.subviews.forEach(collect) }
      collect(preview)
      rig.ctx.log("preview \(k) \(type(of: preview)) hidden \(preview.isHiddenOrHasHiddenAncestor) frame \(NSStringFromRect(preview.convert(preview.bounds, to: nil))) visible \(NSStringFromRect(preview.visibleRect)) fields \(fields.count)")
      for f in fields.prefix(8) {
        let c = f.layer?.contents.map { "\(type(of: $0))" } ?? "nil"
        rig.ctx.log("  field '\(f.stringValue.prefix(20))' hidden \(f.isHiddenOrHasHiddenAncestor) alpha \(f.alphaValue) frame \(NSStringFromRect(f.frame)) visible \(NSStringFromRect(f.visibleRect)) layer \(f.layer != nil) contents \(c) needsDisplay \(f.needsDisplay) color \(f.textColor?.description.prefix(40) ?? "-")")
      }
    }
  }

  // MARK: Numbers

  static func numbers(_ ctx: E2EContext) async throws {
    let rig = try await rig(ctx)
    ctx.onCleanup { E2EInput.modifierTransitions(.command, down: false, in: rig.w) }
    for scheme in schemes {
      await setScheme(rig, scheme)
      let look = scheme.rawValue
      E2EInput.modifierTransitions(.command, down: true, in: rig.w)
      try await ctx.waitUntil("\(look): ⌘ held opens the row with numbers", timeout: 3) {
        rig.row.isSettledIdle && rig.app.sidebar.showWorkspaceNumbers
      }
      await ctx.sleep(0.6)
      shoot(rig, "numbers", "held", look)
      E2EInput.modifierTransitions(.command, down: false, in: rig.w)
      try await ctx.waitUntil("\(look): the row goes", timeout: 3) { !rig.row.isVisible }
      await ctx.sleep(0.4)
    }
  }

  // MARK: Overview

  static func overview(_ ctx: E2EContext) async throws {
    let rig = try await rig(ctx)
    let env = try ctx.unwrap(rig.app.commandSystem?.env, "command environment")
    ctx.onCleanup { env.modals.dismiss() }
    let whole = NSRect(origin: .zero, size: rig.w.contentView?.bounds.size ?? contentSize)
    for scheme in schemes {
      await setScheme(rig, scheme)
      let look = scheme.rawValue
      env.run(.showAllWorkspaces)
      try await ctx.waitUntil("\(look): the Workspaces sheet opens", timeout: 3) { env.modals.modal == .workspaceOverview }
      try await ctx.waitUntil("\(look): its fan ends", timeout: 3) { WorkspaceOverviewState.shown?.fanning == false }
      await ctx.sleep(0.8)
      shoot(rig, "overview", "rest", look, rect: whole)
      // The leftmost card on screen, the lowest of a column (y grows upward here): the same card every run. A card's id
      // ends in its workspace's id, new each run, so the first id sorted was a different card from one run to the next.
      let cards = UIAnchors.ids(prefix: "workspaceOverview.card.", in: rig.w).compactMap { frame(rig, $0) }
      if let card = cards.min(by: { ($0.minX, $0.minY) < ($1.minX, $1.minY) }) {
        await E2EInput.hover(to: NSPoint(x: card.midX, y: card.midY), in: rig.w)
        await ctx.sleep(0.6)
        shoot(rig, "overview", "row-hover", look, rect: whole)
      } else {
        ctx.log("\(look): no card anchor in the sheet")
      }
      env.modals.dismiss()
      try await ctx.waitUntil("\(look): the sheet closes", timeout: 3) { env.modals.modal == nil }
      await E2EInput.hover(to: rig.away, in: rig.w)
      await ctx.sleep(0.5)
    }
  }
}
