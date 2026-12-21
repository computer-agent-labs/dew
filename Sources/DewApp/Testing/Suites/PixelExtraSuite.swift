#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Pixel sweep, the rows first left to a physical Mac that a virtual test Mac can take.
/// Every capture is diffed exactly against another run's. Each test drives its surface through the app's own model and
/// in-window input, as the
/// area suites do, and captures each state light and dark. It checks nothing about the look: a capture that didn't come
/// is a "missing" row in the diff.
///
/// Names: `pixel/extra/<surface>/<state>/<look>`, except the rows that belong to an area's own list, which keep that
/// area's names: the folder and favorite result rows (`pixel/modals/results/…`), the Magic theme rows
/// (`pixel/sidebar-column/<surface>/<state>/magic-night`). The first-launch intro isn't here: automation's switches
/// turn it off, so it's captured by the app's own `--intro-frames` launch switch.
final class PixelExtraSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("pixel-extra", explicitOnly: true) { s in
      s.summary = "Pixel sweep: find bars in a mini-window and Peek, Peek in a mini-window, agent notices, HTML full screen, folder/applet rows, Magic rows, the tile drag"
      PixelExtra.add(s)
    }]
  }
}

@MainActor
enum PixelExtra {
  typealias Rig = PixelShell.Rig

  /// Captures `window` light and dark as `pixel/extra/<surface>/<state>/<look>` (the main window unless given), the
  /// pointer parked on `window`'s page (or at `hover`).
  static func snap(_ r: Rig, _ surface: String, _ state: String, window: NSWindow? = nil, hover: NSPoint? = nil,
                   looks: [PixelShell.Look] = [.light, .dark], settle: TimeInterval = 0.25, key: Bool = true) async {
    let w = window ?? r.w
    for look in looks {
      if key { try? await r.ctx.env.ensureForeground(w) }
      let scheme: ColorSchemeSetting = look == .light ? .light : look == .dark ? .dark : .magic
      if r.app.colorScheme != scheme { r.app.colorScheme = scheme }
      if let hover { await E2EInput.hover(to: hover, in: w) } else { await PixelShell.park(r, in: w) }
      await r.ctx.sleep(settle)
      let name = "pixel/extra/\(surface)/\(state)/\(look.rawValue)"
      r.ctx.log("snap \(name): window \(w.frame) content \(w.contentView?.frame ?? .zero)")
      if r.ctx.capture(w, name) == nil { r.ctx.log("no capture: \(name)") }
    }
    r.app.colorScheme = r.savedScheme
  }

  /// The shell suite's rig, on the run's Retina screen in a 2x run (`DEW_E2E_PIXEL_2X=1`; `PixelScreen.twoX`).
  static func rig(_ ctx: E2EContext) async throws -> Rig {
    let retina = await PixelScreen.twoX(ctx)
    let r = try await PixelShell.rig(ctx)
    if let retina, r.w.screen != retina {
      let v = PixelScreen.area(retina)
      r.w.setFrameOrigin(NSPoint(x: v.minX + 8, y: v.maxY - r.w.frame.height - 8))
      await ctx.sleep(0.3)
      PixelShell.place(r.w)
      await ctx.sleep(0.3)
      ctx.log("pixel 2x: window \(r.w.frame) at \(r.w.backingScaleFactor)x")
    }
    return r
  }

  /// A mini-window for `id`, at one place and size (640×520, as the shell suite's), key, its page loaded.
  static func mini(_ r: Rig, _ id: String) async throws -> NSWindow {
    await r.d.e2eOpenMiniWindow(tabID: id)
    try await r.ctx.waitUntil("the mini-window is up", timeout: 5) { r.d.e2eMiniWindow(tabID: id) != nil }
    let mini = try r.ctx.unwrap(r.d.e2eMiniWindow(tabID: id), "mini-window")
    r.ctx.onCleanup { mini.close() }
    if let screen = await PixelScreen.twoX(r.ctx) ?? mini.screen ?? NSScreen.main {
      let v = PixelScreen.area(screen)
      mini.setFrame(NSRect(x: v.minX + 380, y: v.minY + 60, width: 640, height: 520), display: true)
    }
    mini.makeKeyAndOrderFront(nil)
    try await r.ctx.waitUntil("its page loaded", timeout: 10) { r.d.e2eBrowser(tabID: id)?.state.isLoading == false }
    await r.ctx.sleep(0.3)
    return mini
  }

  /// Steps a find (a page's or a Peek's) through open-empty, matches (3 of "lantern") and no matches, capturing each.
  static func findStates(_ r: Rig, _ surface: String, window: NSWindow, _ target: any FindInPageState) async throws {
    target.isFinding = false
    target.findQuery = ""
    target.findResult = nil
    await r.ctx.sleep(0.12)
    target.isFinding = true
    await r.ctx.sleep(0.25)
    await snap(r, surface, "open-empty", window: window)
    target.isFinding = false
    await r.ctx.sleep(0.15)
    target.findQuery = "lantern"
    target.isFinding = true
    try await r.ctx.waitUntil("3 matches", timeout: 5) { target.findResult?.isFinal == true && target.findResult?.matchCount == 3 }
    await snap(r, surface, "matches", window: window)
    target.isFinding = false
    await r.ctx.sleep(0.15)
    // No count kept from the last search (the shell suite's find bar: a closed bar's count isn't the next query's).
    target.findResult = nil
    target.findQuery = "qzxjv"
    target.isFinding = true
    try await r.ctx.waitUntil("no matches", timeout: 5) { target.findResult?.isFinal == true && target.findResult?.matchCount == 0 }
    await snap(r, surface, "no-matches", window: window)
    target.isFinding = false
    target.findQuery = ""
    await r.ctx.sleep(0.15)
  }

  /// The Peek's page as still text with three "lantern"s (the fixture's own page logs times).
  static func stillPeekPage(_ r: Rig, _ p: any BrowserHandle) async {
    _ = try? await r.ctx.js(p, """
      (() => { const s = document.createElement('style'); s.textContent = '*{caret-color:transparent !important}'; document.documentElement.appendChild(s);
      document.body.innerHTML = '<h1 style="font:600 24px system-ui;margin:24px">Peek</h1><p style="font:16px system-ui;margin:24px">A lantern, a second lantern and a third lantern.</p>';
      document.body.style.background = '#f4f0e8'; return true })()
      """)
  }

  static func add(_ s: E2ESuite) {
    let web: Set<E2ERequirement> = [.shellDriver, .fixtures, .realEngine, .captures]

    // The find bar in a mini-window: open and empty, with matches, with none.
    s.test("extra: mini-window find bar", timeout: 120, requires: web) { ctx in
      let r = try await rig(ctx)
      let (_, tabs) = try await PixelShell.workspace(r, "Pixel mini find", [try PixelShell.tabPage(r, 2), try ctx.fixture("/find/words.html")])
      try await PixelShell.show(r, tabs[0])
      let w = try await mini(r, tabs[1])
      let live = try PixelShell.tab(r, tabs[1]).liveState
      ctx.onCleanup { live.isFinding = false; live.findQuery = "" }
      try await findStates(r, "mini-window-find", window: w, live)
    }

    // The find bar in Peek: open and empty, with matches, with none.
    s.test("extra: peek find bar", timeout: 120, requires: web.union([.foreground])) { ctx in
      let r = try await rig(ctx)
      let system = try ctx.unwrap(r.app.commandSystem, "command system")
      let (_, tabs) = try await PixelShell.workspace(r, "Pixel peek find", [try PixelShell.tabPage(r, 6)])
      let page = try PixelShell.tab(r, tabs[0])
      let b = try await PixelShell.show(r, tabs[0])
      try await ctx.loadFixture(b, "/popup/links.html")
      page.pinned = true
      page.pinnedURL = page.url
      let mode = system.env.shortcuts.mappingMode
      ctx.onCleanup {
        system.env.setMappingMode(mode)
        page.pinned = false
        if case .popup(let handle, _)? = r.app.modals.current { r.app.runtime.closePopup(handle); r.app.modals.dismissPopup(browserID: handle.id) }
      }
      system.env.setMappingMode(.modern)
      await E2EInput.click(at: try await ctx.windowPoint(for: "#blank", handle: b), in: r.w)
      @MainActor func peek() -> (any BrowserHandle)? {
        guard case .popup(let handle, _)? = r.app.modals.current, r.app.runtime.isPeek(handle) else { return nil }
        return handle
      }
      try await ctx.waitUntil("Peek shows, loaded", timeout: 10) { peek().map { !$0.state.isLoading && $0.state.url != nil } ?? false }
      try await ctx.waitUntil("its buttons show", timeout: 3) { E2EViewFrames.frame("peek.close", in: r.w) != nil }
      let p = try ctx.unwrap(peek(), "peek")
      await stillPeekPage(r, p)
      let find = try ctx.unwrap(r.app.runtime.peekFind(for: p), "the Peek's find")
      ctx.onCleanup { find.isFinding = false; find.findQuery = "" }
      try await findStates(r, "peek-find", window: r.w, find)
    }

    // Peek over a mini-window's page (⌘⌥-click a link in it): at rest, and its find bar open.
    s.test("extra: peek in a mini-window", timeout: 120, requires: web.union([.foreground])) { ctx in
      let r = try await rig(ctx)
      let system = try ctx.unwrap(r.app.commandSystem, "command system")
      let (_, tabs) = try await PixelShell.workspace(r, "Pixel mini peek", [try PixelShell.tabPage(r, 3), try ctx.fixture("/popup/links.html")])
      try await PixelShell.show(r, tabs[1])
      try await PixelShell.show(r, tabs[0])
      let miniTab = try PixelShell.tab(r, tabs[1])
      let mode = system.env.shortcuts.mappingMode
      ctx.onCleanup {
        system.env.setMappingMode(mode)
        if let modals = r.app.effects.miniWindows.modals(for: miniTab.id), case .popup(let handle, _)? = modals.current {
          r.app.runtime.closePopup(handle)
          modals.dismissPopup(browserID: handle.id)
        }
      }
      system.env.setMappingMode(.modern)
      let w = try await mini(r, tabs[1])
      let b = try ctx.unwrap(r.d.e2eBrowser(tabID: tabs[1]), "the mini-window's page")
      try await ctx.waitUntil("its page is in the mini-window", timeout: 3) { b.view.window === w }
      let miniModals = try ctx.unwrap(r.app.effects.miniWindows.modals(for: miniTab.id), "the mini-window's questions")
      @MainActor func peek() -> (any BrowserHandle)? {
        guard case .popup(let handle, _)? = miniModals.current, r.app.runtime.isPeek(handle) else { return nil }
        return handle
      }
      await E2EInput.click(at: try await ctx.windowPoint(for: "#plain", handle: b), in: w, modifiers: [.command, .option])
      try await ctx.waitUntil("Peek shows in the mini-window", timeout: 6) { peek() != nil }
      let p = try ctx.unwrap(peek(), "peek")
      try await ctx.waitUntil("its page loads", timeout: 10) { !p.state.isLoading && p.state.url != nil }
      try await ctx.waitUntil("its buttons show", timeout: 3) { E2EViewFrames.frame("peek.close", in: w) != nil }
      await stillPeekPage(r, p)
      await snap(r, "mini-window-peek", "rest", window: w)
      if let find = r.app.runtime.peekFind(for: p) {
        ctx.onCleanup { find.isFinding = false; find.findQuery = "" }
        find.findQuery = "lantern"
        find.isFinding = true
        try? await ctx.waitUntil("3 matches", timeout: 5) { find.findResult?.isFinal == true && find.findResult?.matchCount == 3 }
        await snap(r, "mini-window-peek", "find-matches", window: w)
        find.isFinding = false
      } else { ctx.log("no find state for the mini-window's Peek") }
    }

    // The agents' in-window notices: their tests.
    s.addTests(at: "extra.agentNotices")

    // A page's own HTML full screen (element.requestFullscreen, a posted click on the page's button): its full-screen
    // window. A virtual test Mac may refuse the full-screen Space: then the row goes to a physical one.
    s.test("extra: html full screen", timeout: 120, requires: web.union([.foreground])) { ctx in
      let r = try await rig(ctx)
      let (_, tabs) = try await PixelShell.workspace(r, "Pixel html full screen", [try PixelShell.tabPage(r, 9)])
      let b = try await PixelShell.show(r, tabs[0])
      let fw = try await ctx.enterHTMLFullscreen(r.d, r.w, tabs[0], b)
      ctx.onCleanup {
        _ = try? await ctx.js(b, "(document.fullscreenElement && document.exitFullscreen(), true)")
        await ctx.sleep(1.5)
      }
      // The page's moving parts still: its video paused at its start, the size line it writes kept.
      _ = try? await ctx.js(b, "(() => { const v = document.getElementById('v'); if (v) { v.pause(); v.currentTime = 0 } return true })()")
      await ctx.sleep(1.0)
      await snap(r, "html-full-screen", "rest", window: fw, key: false)
    }

    // The tile drag's placeholder (sidebar-row's row; the column's tiles): a workspace tile picked up and held over its
    // own place, the hole it leaves and the preview beside it.
    s.test("extra: workspace tile drag", timeout: 120, requires: [.shellDriver, .fixtures, .captures]) { ctx in
      let px = try await PixelSidebar(ctx)
      let first = try await px.workspace([("a", [])])
      let second = try await ctx.workspace(px.d, "Pixel", tree: [("b", [])])
      if let ws = px.app.library.workspaces.first(where: { $0.id.uuidString == second.ws }) { ws.title = "Pixel two" }
      await px.d.e2eSelectWorkspace(id: first.ws)
      try await px.select(first["a"])
      await px.rest()
      for (name, setting) in [("light", ColorSchemeSetting.light), ("dark", .dark)] {
        px.app.colorScheme = setting
        await px.rest(0.9)
        let tile = try ctx.unwrap(px.d.e2eWorkspaceTileFrame(workspaceID: second.ws), "the second tile")
        let g = await E2EDragGesture.begin(at: NSPoint(x: tile.midX, y: tile.midY), in: px.w)
        await g.move(to: NSPoint(x: tile.midX, y: tile.midY - 12), duration: 0.001)
        try await ctx.waitUntil("the tile drag started", timeout: 3) { px.app.sidebar.workspaceDrag != nil }
        await g.move(to: NSPoint(x: tile.midX + 30, y: tile.midY - 4), duration: 0.2)
        await g.hover(1.0)
        px.save("tile-drag", "placeholder", name)
        // The drag's preview (a small panel of ours over the window; the window list's order changed between the
        // apps, so it's picked by size, not by place in the list).
        let others = NSApp.windows.filter { $0 !== px.w && $0.isVisible && $0.frame.intersects(px.w.frame) }
        for panel in others { ctx.log("over the window: \(type(of: panel)) \(panel.frame)") }
        if let preview = others.filter({ $0.frame.width <= 300 && $0.frame.height <= 300 }).min(by: { $0.frame.width < $1.frame.width }) {
          ctx.capture(preview, "pixel/extra/tile-drag/preview/\(name)")
        } else { ctx.log("no drag preview panel") }
        await g.move(to: NSPoint(x: tile.midX, y: tile.midY), duration: 0.2)
        await g.hover(0.3)
        await g.release()
        await ctx.sleep(0.8)
      }
      px.app.colorScheme = .light
    }

    // A folder's result row (its name typed, in ⌘T's bar) and a favorite's (its title typed, in ⌥⌘N's
    // bar, where favorites are offered), light and dark, as `pixel/modals/results/{folder,applet}/<look>`. The folder is in
    // "Pixel Two" (never shown), the favorite in "Pixel" (the current workspace: ⌥⌘N offers its favorites), at a fixed address.
    s.test("extra: modals folder and applet rows", timeout: 300, requires: [.shellDriver, .commandDriver, .captures, .realEngine]) { ctx in
      let p = try await PixelModals(ctx)
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let other = try ctx.unwrap(p.otherWorkspace.flatMap { id in app.library.workspaces.first { $0.id == id } }, "Pixel Two")
      let folder = try ctx.unwrap(app.actions.createFolder(in: other, name: "Reading list"), "a folder")
      let inFolder = ["notes", "roadmap"].compactMap { name in p.pages[name].flatMap { id in other.tabs.first { $0.id == id } } }
      app.actions.move(inFolder, into: folder)
      let favorite = try ctx.unwrap(app.actions.addFavorite(url: URL(string: "https://example.com/pixel/calendar")!, title: "Pixel Calendar", open: false),
                                  "an applet")
      ctx.onLateCleanup { app.library.removeFavorite(favorite) }
      await ctx.sleep(0.8)
      try await p.eachLook {
        p.env.modals.present(.lazySearch(LazySearchRequest()))
        try await p.bar.open()
        try await p.bar.type("reading")
        await p.shot("results", "folder")
        p.env.modals.dismiss()
        await ctx.sleep(0.4)
      }
      // ⌥⌘N's bar (favorites are offered only there), in a pass of its own: right after ⌘T's bar closed, its field never
      // took the keys (the window itself stayed first responder).
      try await p.eachLook {
        // Its own floating panel at the screen's top right (QuickSearchPanel), opened as ⌥⌘N does (the mini-window suite's
        // way): the query typed into its field, the panel captured, its caret hidden.
        let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
        ctx.onCleanup { delegate.quickSearch.hide() }
        delegate.showQuickSearch()
        try await ctx.waitUntil("⌥⌘N's panel shows, its field typed in", timeout: 3) {
          delegate.quickSearch.isShown && delegate.quickSearch.window?.firstResponder is NSTextView
        }
        let quick = try ctx.unwrap(delegate.quickSearch.window, "⌥⌘N's panel")
        ctx.env.registerOwnWindow(quick)
        if let editor = quick.firstResponder as? NSTextView { editor.insertText("pixel cal", replacementRange: editor.selectedRange()) }
        await ctx.sleep(1.2)
        PixelMotion.hideCaret(in: quick)
        ctx.log("⌥⌘N's panel \(type(of: quick)) \(quick.frame), options \(p.bar.model?.flatOptions.count ?? -1)")
        ctx.capture(quick, "pixel/modals/results/applet/\(p.look)")
        // And as the screen shows it (a run in front with --screen-capture): its glass as the window server composites
        // it over what's behind, as the reference capture has it (its panel translucent, which a capture of the window
        // alone doesn't hold). The panel's place is logged above, to compare.
        if let image = E2ECapture.screenImage(in: quick.frame), let png = E2ECapture.pngData(image) {
          ctx.attach(png, name: E2EContext.slug("pixel/modals/results/applet-screen/\(p.look)") + ".png", allowedWhenPrivate: true)
        } else {
          ctx.log("⌥⌘N's panel on screen: no capture (\(E2ECapture.screenCaptureSkipReason ?? "background mode"))")
        }
        delegate.quickSearch.hide()
        await ctx.sleep(0.6)
        p.env.modals.dismiss()
        await ctx.sleep(0.4)
      }
    }

    // Modals' motion (⌘T's open is `pixel-motion`'s): frames every 15 ms of animation
    // time with the window's clocks held and stepped (`captureMotion`), light and dark, at one fixed 1200 × 600 window.
    s.test("extra motion: modals open and close, every 15 ms", timeout: 900,
           requires: [.shellDriver, .commandDriver, .captures, .realEngine]) { ctx in
      let p = try await PixelModals(ctx)
      let w = p.window
      let saved = NSApp.appearance
      ctx.onCleanup { NSApp.appearance = saved }
      let note = try ctx.unwrap(p.pages["notes"], "the notes page")
      @MainActor func settle() async {
        p.env.modals.dismiss()
        await ctx.sleep(0.8)
      }
      for (look, name) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
        await settle()
        NSApp.appearance = NSAppearance(named: name)
        await ctx.sleep(1.5)
        let visible = PixelScreen.area(of: w, fallback: NSRect(x: 0, y: 0, width: 1280, height: 700))
        let content = NSRect(x: visible.minX + 20, y: visible.minY + 20, width: 1200, height: 600)
        for _ in 0..<5 where w.frame != w.frameRect(forContentRect: content) {
          w.setFrame(w.frameRect(forContentRect: content), display: true)
          await ctx.sleep(0.4)
        }
        let hide = { PixelMotion.hideCaret(in: w) }
        // The floating bar closing (⌘T's New Page shows its own search in the page).
        p.env.modals.present(.lazySearch(LazySearchRequest()))
        try await p.bar.open()
        await ctx.sleep(0.8)
        try await ctx.captureMotion(w, "pixel/modals/bar/close-15ms", appearance: look, frames: E2EMotionFrames.every(through: 450), before: hide) {
          p.env.modals.dismiss()
        }
        await settle()
        // ⌘K opening.
        try await ctx.captureMotion(w, "pixel/modals/cmdk/open-15ms", appearance: look, frames: E2EMotionFrames.every(through: 450), before: hide) {
          p.env.run(.lazySearchCommands)
        }
        await settle()
        // ⌘, (Settings) opening.
        try await ctx.captureMotion(w, "pixel/modals/settings-open/open-15ms", appearance: look, frames: E2EMotionFrames.every(through: 450),
                                    before: hide) {
          p.env.run(.accountPreferences)
        }
        await settle()
        // A dialog (Rename) opening, then closing.
        try await ctx.captureMotion(w, "pixel/modals/rename-tab/open-15ms", appearance: look, frames: E2EMotionFrames.every(through: 450),
                                    before: hide) {
          p.env.modals.present(.renameTab(tabID: note))
        }
        await ctx.sleep(0.6)
        try await ctx.captureMotion(w, "pixel/modals/rename-tab/close-15ms", appearance: look, frames: E2EMotionFrames.every(through: 450),
                                    before: hide) {
          p.env.modals.dismiss()
        }
        await settle()
      }
    }

    // The tile drag's placeholder coming in (sidebar-row's motion row): a workspace tile picked up, every 15 ms of animation
    // time from the drag's start, the sidebar only.
    s.test("extra motion: workspace tile drag, every 15 ms", timeout: 300, requires: [.shellDriver, .fixtures, .captures]) { ctx in
      let px = try await PixelSidebar(ctx)
      let first = try await px.workspace([("a", [])])
      let second = try await ctx.workspace(px.d, "Pixel", tree: [("b", [])])
      if let ws = px.app.library.workspaces.first(where: { $0.id.uuidString == second.ws }) { ws.title = "Pixel two" }
      await px.d.e2eSelectWorkspace(id: first.ws)
      try await px.select(first["a"])
      for (look, setting) in [("light", ColorSchemeSetting.light), ("dark", .dark)] {
        px.app.colorScheme = setting
        await px.rest(0.9)
        let sidebar = E2EViewFrames.frame("sidebar", in: px.w) ?? NSRect(x: 0, y: 0, width: 260, height: px.w.frame.height)
        let rect = NSRect(x: 0, y: sidebar.minY, width: sidebar.maxX + 1, height: sidebar.height)
        let tile = try ctx.unwrap(px.d.e2eWorkspaceTileFrame(workspaceID: second.ws), "the second tile")
        var gesture: E2EDragGesture?
        try await ctx.captureMotion(px.w, "pixel/extra/tile-drag/pick-up-15ms", appearance: look, frames: E2EMotionFrames.every(through: 300),
                                    rect: rect) {
          let g = await E2EDragGesture.begin(at: NSPoint(x: tile.midX, y: tile.midY), in: px.w)
          await g.move(to: NSPoint(x: tile.midX, y: tile.midY - 12), duration: 0.001)
          gesture = g
        }
        if let g = gesture {
          await g.move(to: NSPoint(x: tile.midX, y: tile.midY), duration: 0.2)
          await g.release()
        }
        await ctx.sleep(0.8)
      }
      px.app.colorScheme = .light
    }

    // Sidebar-column's Magic rows (its inventory: colorScheme .magic on /theme/night.html, the frame taking the page's
    // dark color): page rows at rest and selected, the title, New Page, the Main/Side section headers.
    s.test("extra: sidebar-column magic night", timeout: 180, requires: [.shellDriver, .fixtures, .realEngine, .captures]) { ctx in
      let px = try await PixelSidebar(ctx)
      let t = try await px.workspace([("a", []), ("b", ["b1"]), ("c", []), ("s1", []), ("s2", [])])
      try await px.select(t["a"])
      let b = try await ctx.readyBrowser(px.d, px.w, t["a"], fixtureReady: false)
      try await ctx.loadFixture(b, "/theme/night.html")
      px.app.colorScheme = .magic
      ctx.onCleanup { px.app.colorScheme = .light }
      try await ctx.waitUntil("the palette takes the page's dark color", timeout: 8) {
        guard let top = px.app.palette.appliedPage?.sampledTop ?? px.app.palette.appliedPage?.themeColor else { return false }
        return top.r < 0.15 && top.g < 0.15 && top.b < 0.15 && px.app.palette.preferredColorScheme == .dark
      }
      await px.rest(1.2)
      px.save("page-row", "rest", "magic-night")
      px.save("page-row", "selected", "magic-night")
      px.save("title", "rest", "magic-night")
      px.save("new-page", "rest", "magic-night")
      for name in ["s1", "s2"] { px.app.actions.toggleTabInSideView(try px.tab(t[name])) }
      await px.rest(1.2)
      px.save("section-headers", "main-side", "magic-night")
    }

    // Three surfaces no other pixel test reaches: the hovered link's pill over the page, ⌥⌘N's panel (the favorite test's
    // capture sits behind its favorite), and the cheat sheet scrolled into its list (its section titles move with it).
    s.test("extra: the link pill, the Quick Search panel and the cheat sheet scrolled", timeout: 180,
           requires: [.shellDriver, .fixtures, .realEngine, .captures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Pixel pill", tree: [("p", [])], urls: [try ctx.fixture("/tab", ["n": "7"])])
      try await ctx.clickRow(d, w, t["p"])
      _ = try await ctx.readyBrowser(d, w, t["p"])
      let tab = try ctx.unwrap(app.library.workspaces.flatMap(\.tabs).first { $0.id.uuidString == t["p"] }, "the page")

      // The link pill: "Show a link's address on hover" on, a link hovered.
      let showed = app.preferences.showLinksOnHover
      app.preferences.showLinksOnHover = true
      ctx.onCleanup { app.preferences.showLinksOnHover = showed; tab.liveState.hoveredLinkURL = nil }
      tab.liveState.hoveredLinkURL = URL(string: "https://example.com/pixel/a-long/path/to/a/page?query=pill")
      await ctx.sleep(1.0)
      ctx.capture(w, "pixel/extra/link-pill/light")
      tab.liveState.hoveredLinkURL = nil
      await ctx.sleep(0.4)

      // ⌥⌘N's panel, as the favorite test opens it, a query typed, its caret hidden.
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      ctx.onCleanup { delegate.quickSearch.hide() }
      delegate.showQuickSearch()
      try await ctx.waitUntil("⌥⌘N's panel shows, its field typed in", timeout: 3) {
        delegate.quickSearch.isShown && delegate.quickSearch.window?.firstResponder is NSTextView
      }
      let quick = try ctx.unwrap(delegate.quickSearch.window, "⌥⌘N's panel")
      ctx.env.registerOwnWindow(quick)
      if let editor = quick.firstResponder as? NSTextView { editor.insertText("pixel", replacementRange: editor.selectedRange()) }
      await ctx.sleep(1.2)
      PixelMotion.hideCaret(in: quick)
      ctx.capture(quick, "pixel/extra/quick-search/light")
      delegate.quickSearch.hide()
      await ctx.sleep(0.6)

      // The cheat sheet, its list scrolled 120 pt in through its clip view.
      let panel = app.rightPanel
      let (wasType, wasShowing) = (panel.sideViewType, panel.showing)
      ctx.onCleanup { panel.showing = false; panel.sideViewType = wasType; if wasShowing { panel.showing = true } }
      withAppAnimation(.fastSnap) { panel.sideViewType = .cheatSheet; panel.showing = true }
      await ctx.sleep(1.2)
      @MainActor func field(_ view: NSView) -> NSTextField? {
        if let f = view as? NSTextField, f.placeholderString?.hasPrefix("Search Commands") == true { return f }
        for sub in view.subviews { if let f = field(sub) { return f } }
        return nil
      }
      @MainActor func scrolls(_ view: NSView, near x: CGFloat, into found: inout [NSScrollView]) {
        if let s = view as? NSScrollView, s.window === w {
          let r = s.convert(s.bounds, to: nil)
          if r.minX - 40 < x, x < r.maxX + 40 { found.append(s) }
        }
        for sub in view.subviews { scrolls(sub, near: x, into: &found) }
      }
      let root = try ctx.unwrap(w.contentView?.superview ?? w.contentView, "the window's view")
      let search = try ctx.unwrap(field(root), "the cheat sheet's search field")
      var found: [NSScrollView] = []
      scrolls(root, near: search.convert(search.bounds, to: nil).midX, into: &found)
      let list = try ctx.unwrap(found.max { $0.bounds.height < $1.bounds.height }, "the cheat sheet's list")
      let clip = list.contentView
      let down: CGFloat = (list.documentView?.isFlipped ?? true) ? 1 : -1
      clip.scroll(to: NSPoint(x: clip.bounds.minX, y: clip.bounds.minY + down * 120))
      list.reflectScrolledClipView(clip)
      await ctx.sleep(0.8)
      ctx.capture(w, "pixel/extra/cheat-sheet-scrolled/light")
    }
  }
}
