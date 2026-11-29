#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Pixel sweep, area sidebar-column: the sidebar with the workspace
/// column (Classic sidebar on, the default), driven to each state through the app's own model and synthetic input, and
/// captured light and dark. Both apps run this suite (the twin runs today's suites), so the captures pair one to one:
/// `artifacts/pixel/sidebar-column/<surface>/<state>/<appearance>.png`, the window's own pixels (no Screen Recording)
/// cropped to the sidebar (+12 pt for the selected pill's shadow and the resize capsule). It checks nothing about the
/// look itself: a diff script compares the two apps' captures afterwards. A state the app can't be
/// driven to is logged and left out (missing on that side), never faked.
///
/// The window is 1200×760 content (a 1280×800 Mac fits it), the workspace's title fixed, the clock untouched (nothing in
/// these states shows a time).
final class PixelSidebarColumnSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("pixel-sidebar-column", explicitOnly: true) { s in
      s.summary = "Pixel sweep: the sidebar in column mode, every state light and dark, for the twin's exact diff"
      let needs: Set<E2ERequirement> = [.shellDriver, .fixtures, .captures]

      s.test("sidebar-column: whole sidebar, workspace column, title, actions row", timeout: 300, requires: needs) { ctx in
        let px = try await PixelSidebar(ctx)
        let t = try await px.workspace([("a", []), ("b", []), ("c", [])])
        try await px.select(t["a"])
        await px.rest()
        await px.snap("sidebar", "rest")
        await px.snap("title", "rest")

        // The workspace column: ⌘ held shows the tiles' numbers.
        await px.with({ px.app.sidebar.showWorkspaceNumbers = true }, undo: { px.app.sidebar.showWorkspaceNumbers = false }) {
          await px.snap("workspace-column", "numbers")
        }
        await px.snap("workspace-column", "rest")
        // Every drawn layer in the picked tile, in window points: where each app puts the tile's glyph (the twin's star sat
        // a point up and left at 2x).
        if let tile = px.d.e2eWorkspaceTileFrame(workspaceID: t.ws) {
          // The walk's rect is y down from the window's top; the tile's frame is the window's own (y up).
          let down = NSRect(x: tile.minX, y: px.w.frame.height - tile.maxY, width: tile.width, height: tile.height)
          px.ctx.log("tile \(down)")
          for line in PixelSymbols.layers(in: px.w, rect: down) { px.ctx.log("tile layer \(line)") }
        }
        // A tile as a page's drop target.
        await px.with({ px.ws.liveState.isTabDropTarget = true }, undo: { px.ws.liveState.isTabDropTarget = false }) {
          await px.snap("workspace-column", "drop-target")
        }
        // Hovers (synthetic pointer: the real-screen pass on a test Mac proves them at 2x).
        if let tile = px.d.e2eWorkspaceTileFrame(workspaceID: t.ws) {
          await px.hover(NSPoint(x: tile.midX, y: tile.midY))
          await px.snap("workspace-column", "tile-hover")
        }
        if let plus = px.d.e2eNewWorkspaceButtonFrame() {
          await px.hover(NSPoint(x: plus.midX, y: plus.midY))
          await px.snap("workspace-column", "plus-hover")
        }
        await px.away()

        // The title's pill: hovered (⋯ in), pressed.
        if let title = E2EViewFrames.frame("sidebar.workspaceTitle", in: px.w) {
          await px.hover(NSPoint(x: title.minX + 30, y: title.midY))
          await px.snap("title", "hover")
          // Where the title and its ⋯ are, to the hundredth (the twin's ⋯ drew ~6 pt left of today's).
          ctx.log("pixel frames title/hover: title \(title) settings \(E2EViewFrames.frame("workspaceRow.settings", in: px.w).map { "\($0)" } ?? "none")")
          if let down = E2EInput.mouseEvent(.leftMouseDown, at: NSPoint(x: title.minX + 30, y: title.midY), in: px.w) {
            E2EInput.dispatch(down)
            await ctx.sleep(0.3)
            await px.snap("title", "pressed")
            // Released off the pill: no click.
            if let up = E2EInput.mouseEvent(.leftMouseUp, at: px.awayPoint, in: px.w, pressure: 0) { E2EInput.dispatch(up) }
          }
          await px.away()
        } else {
          ctx.log("pixel: no title frame (sidebar.workspaceTitle)")
        }
        // A long title, cut short.
        let title = px.ws.title
        await px.with({ px.ws.title = "A workspace with a much longer name than fits" }, undo: { px.ws.title = title }) {
          await px.snap("title", "long")
        }
        // Clear hovered: the pages it would close strike through.
        await px.with({ px.app.sidebar.hoveringCleanUp = true }, undo: { px.app.sidebar.hoveringCleanUp = false }) {
          await px.snap("actions-row", "clear-hover")
        }
        await px.snap("actions-row", "rest")
      }

      s.test("sidebar-column: page rows", timeout: 360, requires: needs) { ctx in
        let px = try await PixelSidebar(ctx)
        let t = try await px.workspace([("a", []), ("b", ["b1"]), ("c", []), ("d", []), ("e", [])])
        try await px.select(t["a"])
        // b1 → depth 2: a sub-page of b1.
        let b1 = try px.tab(t["b1"])
        let b2id = await px.d.e2eCreateTab(url: try ctx.fixture("/tab", ["n": "b2"]), workspaceID: t.ws, parentID: b1.id.uuidString, select: false)
        _ = b2id
        await px.rest()
        await px.snap("page-row", "rest")
        await px.snap("page-row", "selected")
        await px.snap("page-row", "subpage-depth")

        let c = try px.tab(t["c"])
        if let f = await ctx.rowFrame(px.d, t["c"]) {
          await px.hover(NSPoint(x: f.midX, y: f.midY))
          try? await ctx.waitUntil("row c hovered", timeout: 2) { px.ws.liveState.hoveringTab === c }
          await ctx.sleep(0.5)   // ⋯, lock and ✓ after 0.3 s
          await px.snap("page-row", "hover")
          if let down = E2EInput.mouseEvent(.leftMouseDown, at: NSPoint(x: f.minX + 70, y: f.midY), in: px.w) {
            E2EInput.dispatch(down)
            await ctx.sleep(0.25)
            await px.snap("page-row", "pressed")
            // Off the row before the release: a 30 pt move is the page's drag; cancel it.
            if let up = E2EInput.mouseEvent(.leftMouseUp, at: NSPoint(x: f.minX + 70, y: f.midY), in: px.w, pressure: 0) { E2EInput.dispatch(up) }
            await ctx.sleep(0.4)
            try await px.select(t["a"])
          }
          await px.away()
        }
        // Selected and hovered.
        if let f = await ctx.rowFrame(px.d, t["a"]) {
          await px.hover(NSPoint(x: f.midX, y: f.midY))
          await ctx.sleep(0.6)
          await px.snap("page-row", "selected-hover")
          await px.away()
        }
        // The ✓ hovered: the title strikes through (its own hover).
        let d = try px.tab(t["d"])
        if let f = await ctx.rowFrame(px.d, t["d"]) {
          await px.hover(NSPoint(x: f.midX, y: f.midY))
          await ctx.sleep(0.6)
          // The ✓ is the row's last control, 10 pt in from its end.
          await px.hover(NSPoint(x: f.maxX - 16, y: f.midY))
          await ctx.sleep(0.5)
          await px.snap("page-row", "check-hover")
          await px.away()
        }
        _ = d

        // Loading: the selected row's pill is its progress (40 %); an unselected row's too.
        let a = try px.tab(t["a"])
        try await px.loading(a, 0.4) { await px.snap("page-row", "loading-selected") }
        try await px.loading(c, 0.4) { await px.snap("page-row", "loading") }

        // Playing, muted.
        let e = try px.tab(t["e"])
        await px.with({ e.liveState.isAudible = true }, undo: { e.liveState.isAudible = false }) {
          await px.snap("page-row", "playing")
          await px.with({ e.liveState.isMuted = true }, undo: { e.liveState.isMuted = false }) {
            await px.snap("page-row", "muted")
          }
        }
        // Locked (Classic sidebar on: the lock on the row).
        await px.with({ c.locked = true }, undo: { c.locked = false }) {
          await px.snap("page-row", "locked")
          if let f = await ctx.rowFrame(px.d, t["c"]) {
            await px.hover(NSPoint(x: f.midX, y: f.midY))
            await ctx.sleep(0.6)
            await px.snap("page-row", "locked-hover")
            await px.away()
          }
        }
        // Two pages picked.
        await px.with({ px.ws.liveState.selection = [c, e] }, undo: { px.ws.liveState.selection = [] }) {
          await px.snap("page-row", "multi-selected")
        }
        // Freed (its icon greys).
        await px.with({ c.liveState.isDiscarded = true }, undo: { c.liveState.isDiscarded = false }) {
          await px.snap("page-row", "freed")
        }
        // A long title, cut short.
        await px.with({ px.app.actions.renameTab(e, as: "A page with a long title that the row has to cut short at its end") },
                      undo: { px.app.actions.renameTab(e, as: "") }) {
          await px.snap("page-row", "long-title")
        }
        // Renaming: the field (its caret blinks: a 1-px column may differ by the blink's phase).
        await px.with({ px.app.sidebar.renamingTabID = c.id }, undo: { px.app.sidebar.renamingTabID = nil }) {
          await px.snap("page-row", "renaming")
        }
      }

      s.test("sidebar-column: folders and dividers", timeout: 300, requires: needs) { ctx in
        let px = try await PixelSidebar(ctx)
        let t = try await px.workspace([("a", []), ("f1", []), ("f2", []), ("f3", []), ("g1", []), ("g2", [])])
        try await px.select(t["a"])
        let actions = px.app.actions
        let folder = try ctx.unwrap(actions.createFolder(in: px.ws, name: "Reading"), "a folder")
        actions.move([try px.tab(t["f1"]), try px.tab(t["f2"]), try px.tab(t["f3"])], into: folder)
        await px.rest()
        await px.snap("folder", "open")
        await px.with({ folder.isCollapsed = true }, undo: { folder.isCollapsed = false }) {
          await px.snap("folder", "closed")
        }
        // A divider in it, open then closed.
        let divider = actions.createDivider(with: [try px.tab(t["f2"]), try px.tab(t["f3"])], in: folder)
        if let divider {
          actions.renameDivider(divider, as: "Later")
          await px.rest()
          await px.snap("divider", "open")
          await px.with({ divider.isCollapsed = true }, undo: { divider.isCollapsed = false }) {
            await px.snap("divider", "closed")
          }
        } else {
          ctx.log("pixel: no divider made")
        }
        // Renaming the folder.
        await px.with({ px.app.sidebar.renamingFolderItemID = folder.id }, undo: { px.app.sidebar.renamingFolderItemID = nil }) {
          await px.snap("folder", "renaming")
        }
        // An empty open folder ("Drop pages here").
        let empty = try ctx.unwrap(actions.createFolder(in: px.ws, name: "Empty"), "an empty folder")
        await px.rest()
        await px.snap("folder", "open-empty")
        actions.removeFolder(empty)
        // A locked folder.
        await px.with({ actions.setLocked(true, for: folder) }, undo: { actions.setLocked(false, for: folder) }) {
          await px.snap("folder", "locked")
        }
      }

      s.test("sidebar-column: sections, Locked section, new page, Quick", timeout: 300, requires: needs) { ctx in
        let px = try await PixelSidebar(ctx)
        await ctx.lockedSectionOn()
        let t = try await px.workspace([("a", []), ("b", []), ("c", []), ("s1", []), ("s2", [])])
        try await px.select(t["a"])
        let a = try px.tab(t["a"])
        a.locked = true
        await px.rest()
        await px.snap("locked-section", "line")
        await px.snap("new-page", "rest")
        // New Page hovered.
        // The New Page row is the list's first under the hairline (no tag of its own): its middle, 20 pt under the line.
        if let line = E2EViewFrames.frame("sidebar.workspaceActions", in: px.w) {
          await px.hover(NSPoint(x: line.midX, y: line.minY - 20))
          await px.snap("new-page", "hover")
          await px.away()
        } else {
          ctx.log("pixel: no hairline frame (sidebar.workspaceActions)")
        }
        // A Side section: "Main" and "Side" labels, "New Main Page", the Side lock line.
        for name in ["s1", "s2"] { px.app.actions.toggleTabInSideView(try px.tab(t[name])) }
        await px.rest()
        await px.snap("section-headers", "main-side")
        await px.snap("new-page", "new-main-page")
        let s1 = try px.tab(t["s1"])
        await px.with({ s1.locked = true }, undo: { s1.locked = false }) {
          await px.snap("locked-section", "side-line")
        }
        // Side focused: its page shown.
        try await px.select(t["s1"])
        await px.snap("section-headers", "side-focused")
        try await px.select(t["a"])

        // The empty workspace: its lone New Page.
        let empty = try await px.workspace([])
        _ = empty
        await px.rest()
        await px.snap("sidebar", "empty")

        // Quick, the inbox: empty, then with a page.
        let quick = try ctx.unwrap(px.app.library.workspaces.first(where: \.isQuick), "Quick")
        await px.d.e2eSelectWorkspace(id: quick.id.uuidString)
        try await ctx.waitUntil("Quick in front", timeout: 3) { px.app.currentWorkspace === quick }
        await px.rest()
        if quick.tabs.isEmpty { await px.snap("quick", "empty") } else { ctx.log("pixel: Quick has pages on a fresh profile") }
        let q = await px.d.e2eCreateTab(url: try ctx.fixture("/tab", ["n": "q"]), workspaceID: quick.id.uuidString, parentID: nil, select: true)
        ctx.onCleanup { await px.d.e2eCloseTab(id: q) }
        await px.rest(1.2)
        await px.snap("quick", "with-page")
      }

      s.test("sidebar-column: cards, edge and resize", timeout: 240, requires: needs) { ctx in
        let px = try await PixelSidebar(ctx)
        let t = try await px.workspace([("a", []), ("b", [])])
        try await px.select(t["a"])
        await px.rest()
        let note = CrashNote(kind: .pageCrashed, runLaunchedAt: Date(timeIntervalSince1970: 1_763_510_400))
        // The cards come in, and the update card's icon plays (its badge and arrow land 1.6 s in): captured at rest.
        await px.with({ px.app.crashNote = note }, undo: { px.app.crashNote = nil }) {
          await ctx.sleep(2.0)
          await px.snap("cards", "crash-note")
        }
        await px.with({ px.app.readyUpdateVersion = "1.0.0" }, undo: { px.app.readyUpdateVersion = nil }) {
          await ctx.sleep(2.0)
          await px.snap("cards", "update-ready")
        }
        // Widths: the narrowest, then a wide one.
        let width = px.app.layout.leftPanelWidth
        for (name, w) in [("narrow", LayoutState.minLeftPanelWidth), ("wide", CGFloat(330))] {
          await px.with({ px.app.layout.leftPanelWidth = w }, undo: { px.app.layout.leftPanelWidth = width }) {
            await px.snap("edge", name)
          }
        }
        // The resize divider hovered: its capsule (synthetic pointer).
        if let sidebar = E2EViewFrames.frame("sidebar", in: px.w) {
          await px.hover(NSPoint(x: sidebar.maxX + 2, y: sidebar.midY))
          await ctx.sleep(0.4)
          await px.snap("edge", "divider-hover")
          await px.away()
        }
      }

      s.test("sidebar-column: drag and drop marks", timeout: 300, requires: needs) { ctx in
        let px = try await PixelSidebar(ctx)
        let t = try await px.workspace([("a", []), ("b", []), ("c", []), ("f1", []), ("d", [])])
        try await px.select(t["a"])
        let folder = try ctx.unwrap(px.app.actions.createFolder(in: px.ws, name: "Box"), "a folder")
        px.app.actions.move([try px.tab(t["f1"])], into: folder)
        folder.isCollapsed = true
        await px.rest()
        /// Picks up `id` and holds it over `point`, captured as `state`, then drops it back where it came from.
        @MainActor func held(_ id: String, _ state: String, over point: @MainActor () async -> NSPoint?) async {
          guard let src = await ctx.rowFrame(px.d, id) else { ctx.log("pixel: no row to drag for \(state)"); return }
          let start = NSPoint(x: src.minX + src.width * 0.3, y: src.midY)
          let g = await E2EDragGesture.begin(at: start, in: px.w)
          await g.move(to: NSPoint(x: start.x + 12, y: start.y - 14), duration: 0.08)
          guard (try? await ctx.waitUntil("drag started (\(state))", timeout: 1.5) { px.d.e2eDragProjection() != nil }) != nil else {
            await g.release(); ctx.log("pixel: the drag didn't start (\(state))"); return
          }
          if let p = await point() { await g.move(to: p, duration: 0.2) }
          await ctx.sleep(0.5)
          await px.snap("drag", state)
          await g.move(to: start, duration: 0.15)
          await ctx.sleep(0.2)
          await g.release()
          await ctx.sleep(0.5)
        }
        await held(t["b"], "slot") {
          guard let c = await ctx.rowFrame(px.d, t["c"]) else { return nil }
          return NSPoint(x: c.midX, y: c.minY + 4)
        }
        await held(t["d"], "over-folder") {
          // The closed folder's row is the one after c's (no tag of its own).
          guard let c = await ctx.rowFrame(px.d, t["c"]) else { return nil }
          return NSPoint(x: c.midX, y: c.minY - c.height / 2)
        }
        await held(t["c"], "over-tile") {
          guard let other = px.app.library.workspaces.first(where: { !$0.isSpecial && $0 !== px.ws }),
                let tile = px.d.e2eWorkspaceTileFrame(workspaceID: other.id.uuidString) else { return nil }
          return NSPoint(x: tile.midX, y: tile.midY)
        }
        // The Locked section's drop marks.
        await ctx.lockedSectionOn()
        await px.rest()
        await held(t["c"], "lock-drop") {
          guard let line = E2EViewFrames.frame("sidebar.workspaceActions", in: px.w) else { return nil }
          return NSPoint(x: line.midX, y: line.maxY + 6)
        }
      }

      // Motion: on a page switch (j / k or a click: `setPrimary`, here `goToTab`) the two rows'
      // favicons animate, about 90 ms. Frames of the sidebar from the switch on, light: at the app's own length
      // (`motion`, a frame about every 12 ms, real time) and with the app's motion 8× as long (`motion-slow`, every
      // 50 ms), where frames at the same moment line up between runs.
      s.test("sidebar-column: page switch motion", timeout: 240, requires: needs) { ctx in
        let px = try await PixelSidebar(ctx)
        let t = try await px.workspace([("a", []), ("b", []), ("c", []), ("d", [])])
        // Every page loaded once, so the switch itself is what moves (no first load).
        for name in ["d", "c", "b", "a"] { try await px.select(t[name]); await ctx.sleep(0.4) }
        await px.rest(1.0)
        let factor = Motion.factor
        ctx.onCleanup { Motion.factor = factor }
        for (state, scale, step, count) in [("motion", 1.0, 0.012, 30), ("motion-slow", 8.0, 0.05, 30)] {
          Motion.factor = factor * scale
          for (i, (from, to)) in [("a", "b"), ("b", "a")].enumerated() {
            try await px.select(t[from])
            await px.rest(1.2)
            let target = try px.tab(t[to])
            let start = CACurrentMediaTime()
            px.app.actions.goToTab(target)
            var times: [String] = []
            for f in 0..<count {
              await ctx.sleep(f == 0 ? 0.001 : step)
              times.append(String(format: "%.0f", (CACurrentMediaTime() - start) * 1000))
              px.save("page-switch", "\(state)-\(i == 0 ? "down" : "up")", String(format: "f%02d-light", f))
            }
            ctx.log("page switch \(state) \(from)→\(to): frames at " + times.joined(separator: " ") + " ms")
          }
        }
        Motion.factor = factor
      }

      s.test("sidebar-column: full (1700 pages), scroll edges", timeout: 600, requires: needs) { ctx in
        let px = try await PixelSidebar(ctx)
        let names = (0..<1700).map { ("p\($0)", [String]()) }
        let t = try await px.workspace(names)
        try await px.select(t["p0"])
        await px.rest(2.0)
        await px.snap("sidebar", "full-top")
        let scroll = try ctx.unwrap(px.d.e2eSidebarScrollView(), "the sidebar's scroll view")
        let doc = scroll.documentView?.bounds.height ?? 0
        let visible = scroll.contentView.bounds.height
        for (name, y) in [("full-middle", (doc - visible) / 2), ("full-bottom", max(0, doc - visible))] {
          let flipped = scroll.contentView.isFlipped
          let origin = flipped ? y : max(0, doc - visible - y)
          scroll.contentView.scroll(to: NSPoint(x: 0, y: origin.rounded()))
          scroll.reflectScrolledClipView(scroll.contentView)
          await px.rest(1.0)
          await px.snap("sidebar", name)
          if name == "full-middle" { await px.snap("scroll-edges", "both") }
          if name == "full-bottom" { await px.snap("scroll-edges", "bottom") }
        }
      }
    }]
  }
}

/// The sweep's driver: the window at its size, the light/dark captures, the states' set-and-undo.
@MainActor
final class PixelSidebar {
  let ctx: E2EContext
  let d: any E2EShellDriving
  let w: NSWindow
  let app: AppState
  private(set) var ws: Workspace!
  private let scheme: ColorSchemeSetting

  init(_ ctx: E2EContext) async throws {
    self.ctx = ctx
    let shell = try await ctx.shell()
    d = shell.0
    w = shell.1
    app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    scheme = app.colorScheme
    // The symbols' route in this launch (the twin's outline table and its size): an A/A pass found the twin's glyphs
    // drawn one way in one launch and another in the next.
    ctx.log("symbols route: \(PixelSymbols.note); \(PixelSymbols.routeProbe(scale: w.backingScaleFactor))")
    let frame = w.frame, safe = app.preferences.classicSidebar, shown = app.layout.showLeftPanel
    let floating = app.layout.leftPanelFloatingEnabled
    ctx.onCleanup { [app, w] in
      app.colorScheme = self.scheme
      app.setBoolPreference(.classicSidebar, safe)
      app.setLeftPanel(showing: shown, floating: floating)
      w.setFrame(frame, display: true)
    }
    // Column mode, the sidebar docked and shown.
    if !safe { app.setBoolPreference(.classicSidebar, true) }
    app.setLeftPanel(showing: true, floating: false)
    try await PixelScreen.moveToTwoX(w, ctx)
    w.setContentSize(NSSize(width: 1200, height: 760))
    if let screen = w.screen ?? NSScreen.main {
      let v = PixelScreen.area(screen)
      w.setFrameOrigin(NSPoint(x: v.minX + (v.width - w.frame.width) / 2, y: v.minY + (v.height - w.frame.height) / 2))
    }
    app.colorScheme = .light
    // Again once laid out: the twin's first resize of a run left its content 2 pt short.
    await ctx.sleep(0.3)
    w.setContentSize(NSSize(width: 1200, height: 760))
    // The window's new size laid out: the sidebar's frame the same three looks in a row (the twin's first test once
    // captured it 2 pt short).
    var last: NSRect?, same = 0
    for _ in 0..<40 where same < 3 || (w.contentView?.bounds.size ?? .zero) != NSSize(width: 1200, height: 760) {
      await ctx.sleep(0.1)
      let now = E2EViewFrames.frame("sidebar", in: w)
      same = now != nil && now == last ? same + 1 : 0
      last = now
    }
    await ctx.sleep(0.6)
  }

  /// A fresh workspace with a fixed title, current.
  func workspace(_ tree: [(String, [String])]) async throws -> E2ETree {
    let t = try await ctx.workspace(d, "Pixel", tree: tree)
    ws = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "the workspace")
    ws.title = "Pixel sweep"
    return t
  }

  func tab(_ id: String) throws -> BrowserTab {
    try ctx.unwrap(ws.tabs.first { $0.id.uuidString == id }, "page \(id.prefix(6))")
  }

  func select(_ id: String) async throws {
    await d.e2eSelectTab(id: id)
    // Shown, and its page loaded when it has a browser (no assertion: a side page's browser may come later; the row is
    // what's captured).
    for _ in 0..<100 {
      if d.e2eBrowser(tabID: id).map({ !$0.state.isLoading }) ?? false { break }
      await ctx.sleep(0.05)
    }
  }

  /// Settled: animations done, favicons in.
  func rest(_ seconds: TimeInterval = 0.8) async {
    await away()
    await ctx.sleep(seconds)
  }

  var awayPoint: NSPoint {
    let b = w.contentView?.bounds ?? NSRect(x: 0, y: 0, width: 1200, height: 760)
    return NSPoint(x: b.maxX - 60, y: b.midY)
  }

  func away() async { await E2EInput.hover(to: awayPoint, in: w) }

  func hover(_ p: NSPoint) async {
    await E2EInput.hover(to: p, in: w)
    await ctx.sleep(0.6)
  }

  /// A state set, its body, and the state put back.
  func with(_ set: () -> Void, undo: () -> Void, _ body: () async -> Void) async {
    set()
    await ctx.sleep(0.6)
    await body()
    undo()
    await ctx.sleep(0.4)
  }

  func loading(_ tab: BrowserTab, _ progress: Double, _ body: () async -> Void) async throws {
    let (state, content, pending) = (tab.liveState.loadState, tab.liveState.mainContentLoadedAt, tab.liveState.navigationPendingSince)
    tab.liveState.loadState = .loading(progress)
    tab.liveState.mainContentLoadedAt = nil
    tab.liveState.navigationPendingSince = nil
    await ctx.sleep(0.8)   // the fill's spring
    await body()
    tab.liveState.loadState = state
    tab.liveState.mainContentLoadedAt = content
    tab.liveState.navigationPendingSince = pending
    await ctx.sleep(0.5)
  }

  /// The sidebar captured light, then dark (back to light after).
  func snap(_ surface: String, _ state: String) async {
    for (name, setting) in [("light", ColorSchemeSetting.light), ("dark", .dark)] {
      if app.colorScheme != setting {
        app.colorScheme = setting
        await ctx.sleep(0.7)
      }
      save(surface, state, name)
    }
    app.colorScheme = .light
    await ctx.sleep(0.5)
  }

  func save(_ surface: String, _ state: String, _ appearance: String) {
    let name = "pixel/sidebar-column/\(surface)/\(state)/\(appearance)"
    guard !E2EPrivacy.enabled else { ctx.log("\(name): not kept (private run)"); return }
    guard let image = E2ESettledCapture.image(w, name: name).image else { ctx.log("\(name): no image"); return }
    guard ctx.environmentBlock == nil else { ctx.log("\(name): not kept (ENV)"); return }
    let scale = CGFloat(image.width) / w.frame.width
    let sidebar = E2EViewFrames.frame("sidebar", in: w) ?? NSRect(x: 0, y: 0, width: 260, height: w.frame.height)
    // Window coordinates (bottom-left) to the image's (top-left): the sidebar's whole height, 1 pt past its edge (the page
    // card beside it is the shell area's).
    let area = CGRect(x: 0, y: (w.frame.height - sidebar.maxY) * scale,
                      width: (sidebar.maxX + 1) * scale, height: sidebar.height * scale).integral
      .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
    guard let crop = image.cropping(to: area), let png = E2ECapture.pngData(crop) else { ctx.log("\(name): no crop"); return }
    let url = ctx.runner.outputDirectory.appendingPathComponent("artifacts", isDirectory: true)
      .appendingPathComponent(name + ".png")
    do {
      try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try png.write(to: url)
      ctx.log("captured \(name) (\(crop.width)×\(crop.height))")
    } catch {
      ctx.log("\(name): \(error)")
    }
  }
}
