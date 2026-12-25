#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

/// A page row's pill is a button that triggers on a tap (`TabRow.pillButton`), with no press tracking of its own, which
/// the row never showed (it draws its own press) and which was about a quarter of each row's layout in a workspace
/// switch's frame. Same look, same clicks: the rows are drawn with each button in turn (`TabRow.pillPressTracking`,
/// what `DEW_ROW_LAYOUT_OLD=1` sets) and compared, plain, selected, hovered and loading; and a click, a ⌘-click and a
/// double-click do what they did.
extension UISuites {
  func addSidebarRowLookTests(_ s: E2ESuite) {
    // A double-click's rename flickered shut in every workspace the workspace row keeps a
    // preview of. The current workspace's own preview, parked hidden behind the real column, drew the page's row too,
    // and its rename field took the keys from the list's as it opened, ending the rename.
    // In front: the rename's field must hold the window's keys, which an inactive app's window never has.
    s.test("sidebar: a double-click's rename stays open, with the keys, while the workspace row keeps a preview of the workspace",
           requires: [.shellDriver, .fixtures, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try workspaceRowOn(ctx, app)
      let t = try await ctx.workspace(d, "Rename beside its preview", tree: [("a", []), ("b", [])])
      _ = try await ctx.workspace(d, "Rename neighbor", tree: [("x", [])])
      await d.e2eSelectWorkspace(id: t.ws)
      try await ctx.env.ensureForeground(w)
      await d.e2eSelectTab(id: t["a"])
      let row = try ctx.unwrap(app.workspaceRow, "row controller")
      try await ctx.waitUntil("the workspace's own preview is built behind the column", timeout: 10) {
        row.swipe.view?.currentPreviewBuilt == true
      }
      ctx.onCleanup { app.sidebar.renamingTabID = nil }
      // An earlier test's pages still closing end the rename: their workspace went at that test's end, and 30 loaded pages
      // take the engine seconds to close. As their engine windows go, Chromium hands the keys back to the page the double-
      // click's first click showed, which the focus pass gave them to before the second click (23 Nov: in long runs
      // the 30 pages of "30 pages loading at once" closed 0.05-0.4 s into the rename). They finish closing first: no engine
      // page closing, and the engine's windows settled past their 1 s straggler close. The engine can keep pages the app
      // holds outside its tabs for the rest of the launch (a feature's hidden page, kept to be reused), so it isn't that
      // the engine has no page beyond the tabs' (then 1.2 s still is enough), or else that nothing has changed for 3 s: a
      // close in progress changes the count well within that.
      let closing = RenameCloses.pagesClosing(ctx, app)
      var last: (windows: Set<ObjectIdentifier>, closing: Int)?, since = Date()
      let settled = await ctx.poll(timeout: 30, interval: 0.05) {
        let now = (windows: RenameCloses.engineWindows(), closing: RenameCloses.pagesClosing(ctx, app))
        if last.map({ $0.windows != now.windows || $0.closing != now.closing }) ?? true { last = now; since = Date() }
        let still = Date().timeIntervalSince(since)
        return still >= (now.closing <= 0 ? 1.2 : 3)
      }
      try ctx.require(settled, "earlier tests' pages have finished closing in the engine", RenameCloses.describe(ctx, app))
      ctx.log("pages of earlier tests still closing in the engine when the wait began: \(max(0, closing))")
      let f = try ctx.unwrap(await ctx.rowFrame(d, t["b"]), "row b")
      // What happened, when the rename fails: every write to the rename, the window's keys and the key window, and
      // each click, timed from the first mouse-down. Said, with a capture, only on a failure, before the cleanup.
      let trace = RenameTrace(app, w, names: ["a": t["a"], "b": t["b"]])
      ctx.onCleanup { trace.stop() }
      let before = ctx.assertions.count
      do {
        try ctx.require(app.currentWorkspace?.id.uuidString == t.ws, "the test's workspace is current at the double-click",
                        app.currentWorkspace?.title ?? "none")
        await E2EInput.click(at: NSPoint(x: f.minX + min(70, f.width / 3), y: f.midY), in: w, clickCount: 2)
        try await ctx.waitUntil("the double-click renames b", timeout: 3) { app.sidebar.renamingTabID?.uuidString == t["b"] }
        await ctx.sleep(0.8)
        let editor = w.firstResponder as? NSTextView
        let field = editor?.delegate as? SidebarNSTextField
        ctx.expect(app.sidebar.renamingTabID?.uuidString == t["b"], "b is still being renamed 0.8 s later",
                   app.sidebar.renamingTabID?.uuidString ?? "nil")
        ctx.expect(field != nil && field?.isHiddenOrHasHiddenAncestor == false, "the list's rename field has the keys",
                   String(describing: w.firstResponder.map { type(of: $0) }))
      } catch {
        trace.report(ctx, w, RenameCloses.describe(ctx, app))
        throw error
      }
      if ctx.assertions.dropFirst(before).contains(where: { !$0.passed }) { trace.report(ctx, w, RenameCloses.describe(ctx, app)) }
      trace.stop()
    }

    s.test("sidebar: pages you aren't on are a step quieter, their icons in color, and unloading one changes nothing in its row",
           requires: [.shellDriver, .fixtures, .captures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let green = E2ECapture.Pixel(hex: "16a34a")
      let t = try await ctx.workspace(d, "Quiet rows", tree: [("icon", []), ("other", [])],
                                      urls: [try ctx.fixture("/favicon/page", ["mode": "drawn", "color": "16a34a"]), try ctx.fixture("/nav/a.html")])
      let page = try ctx.unwrap(UUID(uuidString: t["icon"]).flatMap(app.library.tab(withID:)), "icon page")
      let other = try ctx.unwrap(UUID(uuidString: t["other"]).flatMap(app.library.tab(withID:)), "other page")
      let content = try ctx.unwrap(w.contentView, "content view")
      await E2EInput.hover(to: NSPoint(x: content.bounds.maxX - 40, y: content.bounds.midY), in: w)
      app.actions.goToTab(page)
      try await ctx.waitUntil("the page drew its icon", timeout: 10) { page.liveState.faviconImage != nil && page.faviconURL?.scheme == "data" }

      // The icon's center and, 4 pt left of the icon, what's behind it, from one capture of the window. A top-level row's
      // icon starts `tabContentInset` in from the row's edge, centered on the row.
      var last: (icon: E2ECapture.Pixel, behind: E2ECapture.Pixel)?
      @MainActor func sample() -> (icon: E2ECapture.Pixel, behind: E2ECapture.Pixel)? {
        guard let row = d.e2eSidebarRowFrame(tabID: page.id.uuidString), let image = E2ECapture.windowImage(w) else { return nil }
        let scale = CGFloat(image.width) / w.frame.width, x = row.minX + Metrics.tabContentInset, y = w.frame.height - row.midY
        guard let icon = E2ECapture.pixel(image, atTopLeftPoint: CGPoint(x: x + Metrics.faviconSize / 2, y: y), scale: scale),
              let behind = E2ECapture.pixel(image, atTopLeftPoint: CGPoint(x: x - 4, y: y), scale: scale) else { return nil }
        last = (icon, behind)
        return last
      }
      /// The icon is the green at the quiet row's opacity over what's behind it: dimmed, its color kept.
      @MainActor func quiet() -> Bool {
        guard let s = sample() else { return false }
        let share = PageRowDim.icon(lit: false)
        func mixed(_ top: Int, _ under: Int) -> Int { Int((CGFloat(top) * share + CGFloat(under) * (1 - share)).rounded()) }
        let expected = (r: mixed(green.r, s.behind.r), g: mixed(green.g, s.behind.g), b: mixed(green.b, s.behind.b))
        return abs(s.icon.r - expected.r) <= 24 && abs(s.icon.g - expected.g) <= 24 && abs(s.icon.b - expected.b) <= 24
      }
      ctx.expect(await ctx.poll(timeout: 3, interval: 0.1) { sample()?.icon.close(to: green, tolerance: 24) == true },
                 "the shown page's icon at full strength", "\(String(describing: last))")

      app.actions.goToTab(other)
      try await ctx.waitUntil("the other page is current and loaded", timeout: 10) { other.liveState.loadState == .loaded(nil) }
      ctx.expect(await ctx.poll(timeout: 3, interval: 0.1) { quiet() }, "loaded, not shown: its icon dimmed, in color", "\(String(describing: last))")
      let row = try ctx.unwrap(Self.firstDescendant(of: TabRow.self, in: content) { !$0.isPreview && $0.window === w && $0.tab === page }, "its row")
      let loaded = row.quietLookForTesting
      ctx.expect(loaded.icon == Float(PageRowDim.icon(lit: false)) && loaded.ink == PageRowDim.ink(lit: false) && loaded.title == 1,
                 "its row takes the quiet look, its title by its ink alone",
                 "\(loaded)")
      ctx.capture(w, "quiet-row-loaded")

      app.runtime.unload(page)
      ctx.expect(page.liveState.loadState == .notLoaded && page.faviconURL != nil, "the page is unloaded and keeps its icon")
      await ctx.sleep(0.8)
      ctx.expect(quiet(), "unloaded: its icon as it was, not grayed", "\(String(describing: last))")
      let unloaded = row.quietLookForTesting
      ctx.expect(unloaded.icon == loaded.icon && unloaded.ink == loaded.ink && unloaded.title == loaded.title,
                 "unloaded: the same icon strength and title", "\(unloaded)")
      ctx.capture(w, "quiet-row-unloaded")
    }

    s.test("sidebar: a pair's halves are at full strength while they're on screen or picked, in the column and the strip",
           requires: [.shellDriver, .fixtures, .captures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Quiet pair", tree: [("main", []), ("side", []), ("other", [])])
      @MainActor func page(_ name: String) throws -> BrowserTab {
        try ctx.unwrap(UUID(uuidString: t[name]).flatMap(app.findTab), "page \(name)")
      }
      let main = try page("main"), side = try page("side"), other = try page("other")
      let ws = try ctx.unwrap(main.workspace, "workspace"), content = try ctx.unwrap(w.contentView, "content view")
      let placement = app.sidebarPlacement
      ctx.onCleanup { app.sidebarPlacement = placement; ws.liveState.selection = [] }
      await E2EInput.hover(to: NSPoint(x: content.bounds.maxX - 40, y: content.bounds.midY), in: w)
      try ctx.require(app.actions.attach(side, to: main), "paired")

      var last = "not drawn"
      /// The main and the side half lit or quiet, as the column's row or the strip's pill has them laid out.
      @MainActor func halves(_ mainLit: Bool, _ sideLit: Bool) -> Bool {
        var looks: [(icon: CGFloat, ink: NSColor?)] = []
        if app.sidebarPlacement == .top {
          looks = Self.firstDescendant(of: StripPill.self, in: content) { !$0.isHiddenOrHasHiddenAncestor && $0.entry?.id == main.id }?.quietLooksForTesting ?? []
        } else if let row = Self.firstDescendant(of: TabRow.self, in: content, where: { !$0.isPreview && $0.window === w && $0.tab === main }),
                  let sideLook = row.sideQuietLookForTesting {
          let look = row.quietLookForTesting
          looks = [(CGFloat(look.icon ?? 0), look.ink), sideLook]
        }
        last = "\(looks)"
        return looks.count == 2 && zip(looks, [mainLit, sideLit]).allSatisfy { look, lit in
          abs(look.icon - PageRowDim.icon(lit: lit)) < 0.01 && look.ink == PageRowDim.ink(lit: lit)
        }
      }
      @MainActor func expect(_ mainLit: Bool, _ sideLit: Bool, _ what: String) async {
        ctx.expect(await ctx.poll(timeout: 3, interval: 0.1) { halves(mainLit, sideLit) }, "\(app.sidebarPlacement): \(what)", last)
      }
      for place in [SidebarPlacement.left, .top] {
        app.sidebarPlacement = place
        app.actions.goToTab(main)
        try await ctx.waitUntil("the pair is on screen", timeout: 5) { ws.secondaryTab === side && app.effects.isSplitScreenOpen }
        await expect(true, true, "both on screen: both at full strength")
        app.toggleSplitScreen()
        try await ctx.waitUntil("the split screen closed", timeout: 3) { !app.rightPanel.isShowingOrOpening }
        await expect(true, false, "the split screen closed: the side page a step quieter")
        ctx.capture(w, "quiet-pair-closed-\(place)")
        app.toggleSplitScreen()
        try await ctx.waitUntil("the split screen open again", timeout: 3) { ws.secondaryTab === side && app.effects.isSplitScreenOpen }
        await expect(true, true, "open again: both back at full strength")
        app.actions.goToTab(other)
        await expect(false, false, "another page shown: both a step quieter")
        ctx.capture(w, "quiet-pair-\(place)")
      }
      app.sidebarPlacement = .left
      ws.liveState.selection = [side]
      await expect(false, true, "the side page picked: it alone at full strength")
      ws.liveState.selection = []
      await expect(false, false, "nothing picked: both a step quieter again")
    }

    s.test("sidebar at the top: a chat that isn't shown keeps its icon's strength, its title a step quieter",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      _ = try await ctx.workspace(d, "Thread icons", tree: [("page", [])])
      let workspace = try ctx.unwrap(app.currentWorkspace, "workspace"), content = try ctx.unwrap(w.contentView, "content view")
      let placement = app.sidebarPlacement
      let threads = ["One", "Two"].map {
        AgentThread(title: $0, sourceWorkspaceID: workspace.id, sourceProfileID: BrowserProfile.personalID, surface: .panel)
      }
      ctx.onCleanup {
        app.sidebarPlacement = placement
        app.actions.goToWorkspace(workspace)
        for thread in threads { app.actions.deleteAgentThread(thread.id) }
      }
      for thread in threads {
        guard app.actions.openAgentThread(thread) != nil else { try ctx.skip("no chat could be made here") }
        try ctx.require(app.actions.openChatInMain(thread.id), "the chat opened in Main")
      }
      let one = try ctx.unwrap(workspace.chatRow(of: threads[0].id), "the first chat's row")
      app.sidebarPlacement = .top
      app.actions.goToTab(try ctx.unwrap(workspace.chatRow(of: threads[1].id), "the second chat's row"))
      var last = "not drawn"
      ctx.expect(await ctx.poll(timeout: 5, interval: 0.1) {
        guard let look = Self.firstDescendant(of: StripPill.self, in: content, where: { !$0.isHiddenOrHasHiddenAncestor && $0.entry?.id == one.id })?
          .quietLooksForTesting.first else { return false }
        last = "\(look)"
        return look.icon == 1 && look.ink == PageRowDim.ink(lit: false)
      }, "the other thread's pill: its icon at full strength, its title quieter", last)
    }

    s.test("sidebar: a page row looks the same with its tap button as with the old button: plain, selected, hovered and loading",
           requires: [.shellDriver, .fixtures, .captures]) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.pinnedSectionOn()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let shipped = TabRow.pillPressTracking
      ctx.onCleanup {
        TabRow.pillPressTracking = shipped
        TabRow.pillStylesDrawn = nil
        FullKeyboardAccess.shared.override = nil
      }
      // Full Keyboard Access off, where the two buttons differ (on, both are the old one).
      FullKeyboardAccess.shared.override = false
      let t = try await ctx.workspace(d, "Row look", tree: [("a", []), ("b", []), ("c", [])])
      let other = try await ctx.workspace(d, "Row look other", tree: [("x", [])])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "workspace")
      let pageA = try ctx.unwrap(workspace.tabs.first { $0.id.uuidString == t["a"] }, "page a")
      try await ctx.env.ensureForeground(w)
      let content = try ctx.unwrap(w.contentView, "content view")
      let away = NSPoint(x: content.bounds.maxX - 40, y: content.bounds.midY)
      @MainActor func hoveredID() -> String? { app.currentWorkspace?.liveState.hoveringTab?.id.uuidString }
      @MainActor func listRow(_ id: String?) -> TabRow? {
        w.contentView.flatMap { Self.firstDescendant(of: TabRow.self, in: $0) { !$0.isPreview && $0.window === w && $0.tab.id.uuidString == id } }
      }

      /// The row's pixels (its pill, the emboss's shadow beside it) in a capture of the window, as RGBA.
      @MainActor func row(_ id: String, _ name: String) async throws -> (pixels: [UInt8], width: Int, height: Int) {
        let f = try ctx.unwrap(await ctx.rowFrame(d, id), "row \(name)")
        let image = try ctx.unwrap(ctx.capture(w, name), "a capture of the window")
        let scale = CGFloat(image.width) / w.frame.width
        let bleed = TabListContainerView.bleed - 1
        let area = CGRect(x: (f.minX - bleed) * scale, y: (w.frame.height - f.maxY) * scale,
                          width: (f.width + 2 * bleed) * scale, height: f.height * scale).integral
        let crop = try ctx.unwrap(image.cropping(to: area), "row \(name) in the capture")
        let space = try ctx.unwrap(CGColorSpace(name: CGColorSpace.sRGB), "sRGB")
        var buf = [UInt8](repeating: 0, count: crop.width * crop.height * 4)
        let cg = try ctx.unwrap(CGContext(data: &buf, width: crop.width, height: crop.height, bitsPerComponent: 8, bytesPerRow: crop.width * 4,
                                          space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), "bitmap")
        cg.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
        return (buf, crop.width, crop.height)
      }

      /// The shell takes its colors from the page shown (its sampled top, its favicon) a moment after it shows, later on a
      /// busy Mac: rows captured before they settle compare one tint with another, not one button with the other.
      var armColors: [PageColors?] = []
      @MainActor func settledColors(_ arm: String) async throws {
        var last = app.palette.appliedPage, since = ProcessInfo.processInfo.systemUptime
        try await ctx.waitUntil("the page's colors settled in the shell (\(arm))", timeout: 10) {
          let now = app.palette.appliedPage
          if now != last { last = now; since = ProcessInfo.processInfo.systemUptime }
          return now?.sampledTop != nil && ProcessInfo.processInfo.systemUptime - since >= 0.5
        }
        armColors.append(last)
      }

      /// The four states, drawn with the old button (`old`) or the tap one.
      @MainActor func draw(old: Bool) async throws -> [String: (pixels: [UInt8], width: Int, height: Int)] {
        let arm = old ? "old" : "new"
        TabRow.pillPressTracking = old
        TabRow.pillStylesDrawn = [:]
        // The rows take it when they're given a cell: away to another workspace and back.
        await d.e2eSelectWorkspace(id: other.ws)
        try await ctx.waitUntil("the other workspace in front (\(arm))", timeout: 5) { app.currentWorkspace?.id.uuidString == other.ws }
        await d.e2eSelectWorkspace(id: t.ws)
        try await ctx.waitUntil("the workspace in front (\(arm))", timeout: 5) { app.currentWorkspace === workspace }
        await d.e2eSelectTab(id: t["a"])
        _ = try await ctx.readyBrowser(d, w, t["a"])
        await E2EInput.hover(to: away, in: w)
        try await ctx.waitUntil("no row hovered (\(arm))", timeout: 2) { hoveredID() == nil }
        try await ctx.waitUntil("the rows drawn at rest (\(arm))", timeout: 3) {
          [t["a"], t["b"], t["c"]].allSatisfy { id in listRow(id).map { Self.layersAtRest(in: $0) } ?? false }
        }
        try await settledColors(arm)
        // The rows really drew with this arm's button (a row that didn't draw again would compare one button with itself).
        let drawn = TabRow.pillStylesDrawn ?? [:]
        ctx.expect(drawn[old, default: 0] >= 3 && drawn[!old] == nil, "the rows drew the \(arm) button only", "\(drawn)")
        var out: [String: (pixels: [UInt8], width: Int, height: Int)] = [:]
        out["plain"] = try await row(t["b"], "row-plain-\(arm)")
        out["selected"] = try await row(t["a"], "row-selected-\(arm)")

        let c = try ctx.unwrap(await ctx.rowFrame(d, t["c"]), "row c")
        await E2EInput.hover(to: NSPoint(x: c.midX, y: c.midY), in: w)
        try await ctx.waitUntil("row c hovered (\(arm))", timeout: 2) { hoveredID() == t["c"] }
        await ctx.sleep(0.7)   // its tint, then ⋯, pin and ✓ after the hover's 0.3 s intent, sliding in
        out["hovered"] = try await row(t["c"], "row-hovered-\(arm)")
        await E2EInput.hover(to: away, in: w)
        try await ctx.waitUntil("row c no longer hovered (\(arm))", timeout: 2) { hoveredID() == nil }

        // Loading: the selected row's pill is its progress (40 %).
        let (state, content, pending) = (pageA.liveState.loadState, pageA.liveState.mainContentLoadedAt, pageA.liveState.navigationPendingSince)
        pageA.liveState.loadState = .loading(0.4)
        pageA.liveState.mainContentLoadedAt = nil
        pageA.liveState.navigationPendingSince = nil
        try await ctx.waitUntilSteady("page a's row filled to 40 % (\(arm))", timeout: 3, interval: 0.05, consecutiveReads: 3) {
          guard let r = listRow(t["a"]), r.drawnForTesting.fillCurrent, Self.layersAtRest(in: r) else { return nil as NSRect? }
          return r.bounds
        }
        out["loading"] = try await row(t["a"], "row-loading-\(arm)")
        pageA.liveState.loadState = state
        pageA.liveState.mainContentLoadedAt = content
        pageA.liveState.navigationPendingSince = pending
        try await self.waitViewAtRest(ctx, "page a's row back at rest (\(arm))", timeout: 3) { listRow(t["a"]) }
        return out
      }

      let old = try await draw(old: true)
      let new = try await draw(old: false)
      ctx.expect(armColors.count == 2 && armColors[0] == armColors[1], "both buttons drawn under the same page colors",
                 "\(armColors)")
      for state in ["plain", "selected", "hovered", "loading"] {
        let a = try ctx.unwrap(old[state], "old \(state)"), b = try ctx.unwrap(new[state], "new \(state)")
        guard ctx.expect(a.width == b.width && a.height == b.height, "the \(state) row is the same size with both buttons",
                         "\(a.width)×\(a.height) vs \(b.width)×\(b.height)") else { continue }
        var differ = 0
        for i in stride(from: 0, to: a.pixels.count, by: 4) {
          let delta = max(abs(Int(a.pixels[i]) - Int(b.pixels[i])), abs(Int(a.pixels[i + 1]) - Int(b.pixels[i + 1])),
                          abs(Int(a.pixels[i + 2]) - Int(b.pixels[i + 2])))
          if delta > 8 { differ += 1 }
        }
        let share = Double(differ) / Double(max(1, a.width * a.height))
        ctx.log(String(format: "row look %@: %d of %d pixels differ (%.3f %%)", state, differ, a.width * a.height, share * 100))
        ctx.metric("rowLook.\(state).differPercent", share * 100)
        ctx.expect(share < 0.01, "the \(state) row looks the same with the tap button (under 1 % of its pixels differ)",
                   String(format: "%.2f %%", share * 100))
      }
    }

    s.test("sidebar: a page row's button, old and new: a click shows the page at once, also a click that moves a little or comes into an inactive window; a drag doesn't; ⌘-click and ⇧-click pick; a double-click renames",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.pinnedSectionOn()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let shipped = TabRow.pillPressTracking
      ctx.onCleanup {
        TabRow.pillPressTracking = shipped
        TabRow.pillStylesDrawn = nil
        FullKeyboardAccess.shared.override = nil
      }
      // The clicks with Full Keyboard Access off (where the arms differ); with it on, below.
      FullKeyboardAccess.shared.override = false
      let t = try await ctx.workspace(d, "Row clicks", tree: [("a", []), ("b", []), ("c", [])])
      let other = try await ctx.workspace(d, "Row clicks other", tree: [("x", [])])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "workspace")
      try await ctx.env.ensureForeground(w)
      @MainActor func shown() -> String? { workspace.primaryTab?.id.uuidString }
      @MainActor func point(_ id: String) async throws -> NSPoint {
        let f = try ctx.unwrap(await ctx.rowFrame(d, id), "row \(ctx.name(d, id))")
        return NSPoint(x: f.minX + min(70, f.width / 3), y: f.midY)
      }
      @MainActor func clearSelection() async {
        workspace.liveState.selection = []
        await ctx.sleep(0.6)   // past a double-click's time
      }
      /// Mouse down at `from`, moved to `to` in `steps`, mouse up there.
      @MainActor func press(from: NSPoint, to: NSPoint, steps: Int) async {
        if let e = E2EInput.mouseEvent(.leftMouseDown, at: from, in: w) { E2EInput.dispatch(e) }
        await E2EInput.settle(0.03)
        for i in 1...steps {
          let k = CGFloat(i) / CGFloat(steps)
          let p = NSPoint(x: from.x + (to.x - from.x) * k, y: from.y + (to.y - from.y) * k)
          if let e = E2EInput.mouseEvent(.leftMouseDragged, at: p, in: w) { E2EInput.dispatch(e) }
          await E2EInput.settle(0.02)
        }
        if let e = E2EInput.mouseEvent(.leftMouseUp, at: to, in: w, pressure: 0) { E2EInput.dispatch(e) }
      }

      for old in [true, false] {
        let arm = old ? "old" : "new"
        TabRow.pillPressTracking = old
        TabRow.pillStylesDrawn = [:]
        await d.e2eSelectWorkspace(id: other.ws)
        try await ctx.waitUntil("the other workspace in front (\(arm))", timeout: 5) { app.currentWorkspace?.id.uuidString == other.ws }
        await d.e2eSelectWorkspace(id: t.ws)
        try await ctx.waitUntil("the workspace in front (\(arm))", timeout: 5) { app.currentWorkspace === workspace }
        await d.e2eSelectTab(id: t["a"])
        try await ctx.waitUntil("a shown (\(arm))", timeout: 3) { shown() == t["a"] }
        let drawn = TabRow.pillStylesDrawn ?? [:]
        ctx.expect(drawn[old, default: 0] >= 3 && drawn[!old] == nil, "the rows drew the \(arm) button only", "\(drawn)")
        await ctx.sleep(0.6)

        // A click: at once, not after a double-click's time.
        let pb = try await point(t["b"])
        let clicked = CACurrentMediaTime()
        await E2EInput.click(at: pb, in: w)
        try await ctx.waitUntil("b shown (\(arm))", timeout: 3) { shown() == t["b"] }
        let took = CACurrentMediaTime() - clicked
        ctx.expect(took < NSEvent.doubleClickInterval * 0.7, "a click on b's row shows b without a double-click's wait (\(arm))",
                   String(format: "%.0f ms (double-click time %.0f ms)", took * 1000, NSEvent.doubleClickInterval * 1000))
        await ctx.sleep(0.6)

        // A click that moves 5 pt between its down and up is still a click.
        let pc = try await point(t["c"])
        await press(from: pc, to: NSPoint(x: pc.x + 4, y: pc.y + 3), steps: 3)
        try await ctx.waitUntil("a click on c's row that moved 5 pt shows c (\(arm))", timeout: 2) { shown() == t["c"] }
        await ctx.sleep(0.6)

        // A drag past 10 pt is the page's drag, not a click; nor one that goes out past it and comes back.
        let pa = try await point(t["a"])
        await press(from: pa, to: NSPoint(x: pa.x + 13, y: pa.y), steps: 6)
        await ctx.sleep(0.5)
        if app.dragController.isDragging { app.dragController.finish() }
        ctx.expect(shown() == t["c"], "a 13 pt drag of a's row doesn't show a (\(arm))", shown() ?? "nil")
        await ctx.sleep(0.6)
        let pa1 = try await point(t["a"])
        if let e = E2EInput.mouseEvent(.leftMouseDown, at: pa1, in: w) { E2EInput.dispatch(e) }
        await E2EInput.settle(0.03)
        for x in [4.0, 8, 12, 15, 10, 6, 0, 2] {
          if let e = E2EInput.mouseEvent(.leftMouseDragged, at: NSPoint(x: pa1.x + x, y: pa1.y), in: w) { E2EInput.dispatch(e) }
          await E2EInput.settle(0.02)
        }
        if let e = E2EInput.mouseEvent(.leftMouseUp, at: NSPoint(x: pa1.x + 2, y: pa1.y), in: w, pressure: 0) { E2EInput.dispatch(e) }
        await ctx.sleep(0.5)
        if app.dragController.isDragging { app.dragController.finish() }
        ctx.expect(shown() == t["c"], "a drag of a's row out 15 pt, back to its start and on to 2 pt doesn't show a (\(arm))", shown() ?? "nil")
        await ctx.sleep(0.6)
        // The next click on a's row, where both drags started, is a click.
        let pa3 = try await point(t["a"])
        await E2EInput.click(at: pa3, in: w)
        try await ctx.waitUntil("a click on a's row after the drags shows a (\(arm))", timeout: 2) { shown() == t["a"] }
        await d.e2eSelectTab(id: t["c"])
        try await ctx.waitUntil("c shown again (\(arm))", timeout: 3) { shown() == t["c"] }
        await ctx.sleep(0.6)

        // ⌘-click picks without showing; ⇧-click picks a range (the rows top to bottom: locking b in the old arm's turn may
        // have moved it).
        var rows: [(id: String, y: CGFloat)] = []
        for id in [t["a"], t["b"], t["c"]] { rows.append((id, try ctx.unwrap(await ctx.rowFrame(d, id), "row").midY)) }
        let top = rows.max { $0.y < $1.y }!.id, bottom = rows.min { $0.y < $1.y }!.id
        let pTop = try await point(top)
        await E2EInput.click(at: pTop, in: w, modifiers: .command)
        try await ctx.waitUntil("⌘-click on the top row picks it (\(arm))", timeout: 3) { workspace.liveState.selection.contains { $0.id.uuidString == top } }
        ctx.expect(shown() == t["c"], "⌘-click doesn't show the page (\(arm))", shown() ?? "nil")
        let pBottom = try await point(bottom)
        await E2EInput.click(at: pBottom, in: w, modifiers: .shift)
        try await ctx.waitUntil("⇧-click on the bottom row picks all three (\(arm))", timeout: 3) { workspace.liveState.selection.count == 3 }
        await clearSelection()

        // A press on a control inside the row (its pin, on the hovered row) is that control's only: b isn't shown.
        let fb = try ctx.unwrap(await ctx.rowFrame(d, t["b"]), "row b")
        await E2EInput.hover(to: NSPoint(x: fb.midX, y: fb.midY), in: w)
        try await ctx.waitUntil("b's lock shows on the hovered row (\(arm))", timeout: 3) { E2EViewFrames.frame("tabRow.lock.\(t["b"])", in: w) != nil }
        let pin = try await ctx.waitUntilSteady("b's lock settled (\(arm))", timeout: 3) { E2EViewFrames.frame("tabRow.lock.\(t["b"])", in: w) }
        let pageB = try ctx.unwrap(workspace.tabs.first { $0.id.uuidString == t["b"] }, "page b")
        await E2EInput.click(at: NSPoint(x: pin.midX, y: pin.midY), in: w)
        try await ctx.waitUntil("clicking b's lock locks b (\(arm))", timeout: 3) { pageB.pinned }
        await ctx.sleep(0.4)
        ctx.expect(shown() == t["c"], "clicking b's lock doesn't show b (\(arm))", shown() ?? "nil")
        app.actions.togglePin(pageB)
        try await ctx.waitUntil("b unlocked (\(arm))", timeout: 2) { !pageB.pinned }
        await ctx.sleep(0.6)

        // A click into the window while another window has the keys.
        let front = NSWindow(contentRect: NSRect(x: 40, y: 40, width: 200, height: 120), styleMask: [.titled], backing: .buffered, defer: false)
        front.isReleasedWhenClosed = false
        ctx.onCleanup { front.close() }
        front.makeKeyAndOrderFront(nil)
        try await ctx.waitUntil("another window has the keys (\(arm))", timeout: 2) { !w.isKeyWindow }
        let pb2 = try await point(t["b"])
        await E2EInput.click(at: pb2, in: w)
        let through = await ctx.poll(timeout: 2) { shown() == t["b"] }
        front.close()
        w.makeKeyAndOrderFront(nil)
        ctx.expect(through, "a click on b's row while another window has the keys shows b (\(arm))", shown() ?? "nil")
        await ctx.sleep(0.6)

        // A double-click: its first click shows the page, the second renames it.
        let pr = try await point(t["c"])
        let renameTrace = RenameTrace(app, w, names: ["a": t["a"], "b": t["b"], "c": t["c"]])
        ctx.onCleanup { renameTrace.stop() }
        await E2EInput.click(at: pr, in: w, clickCount: 2)
        try await ctx.waitUntil("a double-click on c's row renames it (\(arm))", timeout: 3) { app.sidebar.renamingTabID?.uuidString == t["c"] }
        ctx.expect(shown() == t["c"], "its first click showed c (\(arm))", shown() ?? "nil")
        // A click on the renamed row's icon ends the rename and is a click (it shows c again after b was put in front).
        await d.e2eSelectTab(id: t["b"])
        try await ctx.waitUntil("b shown during c's rename (\(arm))", timeout: 3) { shown() == t["b"] }
        let stillRenaming = app.sidebar.renamingTabID?.uuidString == t["c"]
        if stillRenaming { renameTrace.stop() } else { renameTrace.report(ctx, w, "after b was shown (\(arm))") }
        ctx.expect(stillRenaming, "c is still being renamed after b was shown (\(arm))",
                   app.sidebar.renamingTabID?.uuidString ?? "nil")
        let fc = try ctx.unwrap(await ctx.rowFrame(d, t["c"]), "row c")
        await E2EInput.click(at: NSPoint(x: fc.minX + 22, y: fc.midY), in: w)
        try await ctx.waitUntil("a click on c's icon ends the rename and shows c (\(arm))", timeout: 3) {
          app.sidebar.renamingTabID == nil && shown() == t["c"]
        }
        app.sidebar.renamingTabID = nil
        await ctx.sleep(0.6)
      }

      // With Full Keyboard Access on, the pill is a keyboard stop in both arms: the `ButtonStyle` button, as before (Tab
      // stops on it with its focus ring, Space presses it).
      FullKeyboardAccess.shared.override = true
      for old in [true, false] {
        let arm = old ? "old" : "new"
        TabRow.pillPressTracking = old
        TabRow.pillStylesDrawn = [:]
        await d.e2eSelectWorkspace(id: other.ws)
        try await ctx.waitUntil("the other workspace in front (\(arm), keyboard access)", timeout: 5) { app.currentWorkspace?.id.uuidString == other.ws }
        await d.e2eSelectWorkspace(id: t.ws)
        try await ctx.waitUntil("the workspace in front (\(arm), keyboard access)", timeout: 5) { app.currentWorkspace === workspace }
        try await self.sidebarAtRest(ctx, "rows settled (\(arm), keyboard access)", in: w, timeout: 5)
        let drawn = TabRow.pillStylesDrawn ?? [:]
        // No row drew the tap button (with keyboard navigation on, the arm changes nothing, so the rows may not draw their
        // pills again at all; that they take it is checked live below).
        ctx.expect(drawn[false] == nil,
                   "with Full Keyboard Access on, the rows' pills are the keyboard-stop ButtonStyle button (\(arm))", "\(drawn)")
      }
      // Turned off and on again while the rows are shown: they follow it at once.
      TabRow.pillStylesDrawn = [:]
      FullKeyboardAccess.shared.override = false
      try await ctx.waitUntil("the rows in view take Full Keyboard Access going off", timeout: 2) {
        (TabRow.pillStylesDrawn ?? [:])[false, default: 0] >= 3
      }
      TabRow.pillStylesDrawn = [:]
      FullKeyboardAccess.shared.override = true
      try await ctx.waitUntil("the rows in view take Full Keyboard Access coming on", timeout: 2) {
        (TabRow.pillStylesDrawn ?? [:])[true, default: 0] >= 3
      }
    }
  }
}

/// Pages the app has let go of that the engine is still closing: its open pages (not its own internal ones; a page counts
/// until its close is done) beyond the pages the app has a browser for. None with the mock engine.
@MainActor
private enum RenameCloses {
  static func pagesClosing(_ ctx: E2EContext, _ app: AppState) -> Int {
    let held = app.runtime.loadedPageCount
    return (DewEngineBootstrap.openPageCount(ctx.engine) ?? held) - held
  }

  /// The engine's windows on hand (one per page, its own too; a closed page's goes at most 1 s after it).
  static func engineWindows() -> Set<ObjectIdentifier> {
    Set(NSApp.windows.filter { DewEngineBootstrap.isGhostWindow($0) }.map(ObjectIdentifier.init))
  }

  static func describe(_ ctx: E2EContext, _ app: AppState) -> String {
    "app's pages \(app.runtime.loadedPageCount), engine's open pages \(DewEngineBootstrap.openPageCount(ctx.engine).map(String.init) ?? "-"), "
      + "engine windows \(engineWindows().count)"
  }
}

/// The rename test's trace: from the double-click on, every write to `renamingTabID`, every change to the window's
/// first responder and to the key window, and each mouse-down and -up, timed from the first mouse-down (or from the
/// trace's start when none came).
/// - The rename, at each write. Observation tells a watch once, just before a write: the watch reads the value there (the
///   one before) and arms itself again at once, so a write undone in the same turn (nil → b → nil) shows as two writes.
///   What a write left is the next write's value before, or the next look's. (The watch reads inside the writer; none of
///   the rename's writers is inside another Observation watch, which would otherwise take that read as its own too.)
/// - The keys and the key window, looked at on every turn of the main run loop (as it starts, wakes and sleeps, and
///   after the turn's drawing commit) and at the key window's notice: a change undone inside one turn doesn't show.
///   Compared by object, named by class. No KVO on the window, which would change its class for the rest of the run.
/// - Clicks: the local monitor only notes each as AppKit routes it, with no hit test there. What a mouse-down will hit is
///   looked up as the click helper posts it (`WindowInput.onDispatch`), outside AppKit's routing; a mouse-up goes to the
///   view that took the mouse-down, so it has no lookup of its own.
/// It only records, so a pass says nothing. The test reports it on a failure; the test's cleanup stops it.
@MainActor
private final class RenameTrace {
  /// What one look saw: objects by identity, so two fields or two windows of one class still differ.
  private struct Look: Equatable {
    var rename: UUID?
    var responder: ObjectIdentifier?
    var field: ObjectIdentifier?
    var fieldHidden = false
    var key: ObjectIdentifier?
  }

  private let app: AppState
  private weak var window: NSWindow?
  private let names: [String: String]
  private var lines: [(ns: UInt64, text: String)] = []
  private var origin: UInt64?
  private let startNs = e2eNowNs()
  private var last: Look?
  private var said = (keys: "", key: "")
  /// The latest write to the rename: its line, waiting for the value the write left.
  private var openWrite: (line: Int, was: UUID?)?
  private var monitor: Any?
  private var keyObserver: NSObjectProtocol?
  private var loopObservers: [CFRunLoopObserver] = []
  private let dispatchBefore: (@MainActor (NSEvent) -> Void)?
  private var stopped = false

  init(_ app: AppState, _ window: NSWindow, names: [String: String]) {
    self.app = app
    self.window = window
    self.names = names
    dispatchBefore = WindowInput.onDispatch
    sample("start")
    watchRename()
    keyObserver = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: nil) { [weak self] _ in
      MainActor.assumeIsolated { self?.sample("key notice") }
    }
    monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self] event in
      MainActor.assumeIsolated { self?.delivered(event) }
      return event
    }
    let before = dispatchBefore
    WindowInput.onDispatch = { [weak self] event in
      before?(event)
      self?.posted(event)
    }
    // As each turn starts, wakes and sleeps (before the drawing commit), and once more after that commit.
    let turns: [(CFRunLoopActivity, CFIndex)] = [(.allActivities, 0), (.beforeWaiting, .max)]
    for (activities, order) in turns {
      let observer = CFRunLoopObserverCreateWithHandler(nil, activities.rawValue, true, order) { [weak self] _, _ in
        MainActor.assumeIsolated { self?.sample("turn") }
      }
      if let observer {
        loopObservers.append(observer)
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
      }
    }
  }

  func stop() {
    guard !stopped else { return }
    stopped = true
    if let monitor { NSEvent.removeMonitor(monitor) }
    if let keyObserver { NotificationCenter.default.removeObserver(keyObserver) }
    WindowInput.onDispatch = dispatchBefore
    for observer in loopObservers { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
    monitor = nil; keyObserver = nil; loopObservers = []
  }

  /// Logs the trace and captures the window, before the test's cleanup takes its workspaces away.
  func report(_ ctx: E2EContext, _ window: NSWindow, _ engine: String) {
    sample("report")
    stop()
    let zero = origin ?? startNs
    let from = origin == nil ? "the trace's start, no mouse-down came" : "the first mouse-down"
    ctx.log("rename trace (ms from \(from); \(engine)):")
    for line in lines {
      ctx.log(String(format: "  rename trace %+8.1f ", (Double(line.ns) - Double(zero)) / 1e6) + line.text)
    }
    ctx.capture(window, "rename-failure-before-cleanup")
  }

  private func add(_ text: String) {
    guard !stopped else { return }
    lines.append((e2eNowNs(), text))
  }

  private func name(_ id: UUID?) -> String {
    guard let id else { return "nil" }
    return names.first { $0.value == id.uuidString }?.key ?? "other page"
  }

  /// A short tag for an object, so two of one class tell apart in the log.
  private func tag(_ object: AnyObject) -> String { "#" + String(String(UInt(bitPattern: ObjectIdentifier(object)), radix: 16).suffix(5)) }

  private func look() -> Look {
    let responder = window?.firstResponder
    let field = (responder as? NSTextView)?.delegate as? NSView
    return Look(rename: app.sidebar.renamingTabID, responder: responder.map(ObjectIdentifier.init),
                field: field.map(ObjectIdentifier.init), fieldHidden: field?.isHiddenOrHasHiddenAncestor ?? false,
                key: NSApp.keyWindow.map(ObjectIdentifier.init))
  }

  private func keys() -> String {
    guard let responder = window?.firstResponder else { return "nil" }
    var text = "\(type(of: responder)) \(tag(responder))"
    if let field = (responder as? NSTextView)?.delegate as? NSView {
      text += " (\(type(of: field)) \(tag(field))\(field.isHiddenOrHasHiddenAncestor ? ", hidden" : ""))"
    }
    return text
  }

  private func keyWindow() -> String {
    guard let key = NSApp.keyWindow else { return "none" }
    return key === window ? "the test's window" : "\(type(of: key)) \(tag(key))"
  }

  /// Records what changed since the last look. Names are built only for a change.
  private func sample(_ via: String) {
    guard !stopped else { return }
    let now = look()
    guard let last else {
      said = (keys(), keyWindow())
      add("at start: renaming \(name(now.rename)), keys \(said.keys), key window \(said.key), shown page \(name(app.focusedTab?.id))")
      self.last = now
      return
    }
    if let open = openWrite {
      closeWrite(open, left: now.rename)
    } else if now.rename != last.rename {
      add("renaming \(name(last.rename)) → \(name(now.rename)) (\(via), no write seen)")
    }
    if now.responder != last.responder || now.field != last.field || now.fieldHidden != last.fieldHidden {
      let text = keys()
      add("keys \(said.keys) → \(text) (\(via))")
      said.keys = text
    }
    if now.key != last.key {
      let text = keyWindow()
      add("key window \(said.key) → \(text) (\(via))")
      said.key = text
    }
    self.last = now
  }

  /// Arms the rename's watch and returns the value it read.
  @discardableResult
  private func watchRename() -> UUID? {
    withObservationTracking { app.sidebar.renamingTabID } onChange: { [weak self] in
      // On the main thread, inside the write, before the value changes.
      MainActor.assumeIsolated { self?.renameWillChange() }
    }
  }

  private func renameWillChange() {
    guard !stopped else { return }
    let was = watchRename()
    if let open = openWrite { closeWrite(open, left: was) }
    // Who wrote it: the app's own frames of the call stack, innermost first.
    // (The observation's own frames and the trace's left out; AppKit's kept: they say how a field let go of the keys.)
    let callers = Thread.callStackSymbols.dropFirst(3).compactMap { frame -> String? in
      let parts = frame.split(separator: " ", omittingEmptySubsequences: true)
      guard parts.count > 3 else { return nil }
      let module = String(parts[1]), symbol = String(parts[3])
      if module.hasPrefix("libswift") || module.hasPrefix("libdispatch") || symbol.contains("RenameTrace")
        || symbol.contains("assumeIsolated") || symbol.hasPrefix("$sxs5Error") { return nil }
      return module.prefix(10) + ":" + symbol.prefix(90)
    }.prefix(28)
    let all = Thread.callStackSymbols
    let via = ["makeChromeLastActive", "scheduleChromeLastActive", "focusContent", "tryReparent", "setVisible", "-[DewBrowser"]
      .filter { word in all.contains { $0.contains(word) } }
    add("renaming \(name(was)) → … [\(callers.joined(separator: " < "))] engine frames: \(via.isEmpty ? "none" : via.joined(separator: ", ")); \(all.count) frames")
    openWrite = (lines.count - 1, was)
  }

  /// Fills in the value a write left, on its own line (timed at the write).
  private func closeWrite(_ open: (line: Int, was: UUID?), left: UUID?) {
    let callers = lines[open.line].text.range(of: " [").map { String(lines[open.line].text[$0.lowerBound...]) } ?? ""
    lines[open.line].text = "renaming \(name(open.was)) → \(name(left)) (written)" + callers
    openWrite = nil
    last?.rename = left
  }

  /// The click helper is posting `event`: what a mouse-down is expected to hit, looked up here, one turn before AppKit
  /// routes it (a prediction, not the receiver AppKit picks).
  private func posted(_ event: NSEvent) {
    guard !stopped, event.type == .leftMouseDown, let window, event.windowNumber == window.windowNumber else { return }
    var hit = window.contentView?.superview?.hitTest(event.locationInWindow)
    var chain: [String] = []
    while let view = hit, chain.count < 5 { chain.append(String(describing: type(of: view))); hit = view.superview }
    add("mouse-down \(event.clickCount) posted, expected to hit \(chain.joined(separator: " < "))")
  }

  /// AppKit is routing `event` (its local monitors come first): noted, nothing looked up.
  private func delivered(_ event: NSEvent) {
    guard !stopped, let window, event.window === window else { return }
    if event.type == .leftMouseDown {
      if origin == nil { origin = e2eNowNs() }
      add("mouse-down \(event.clickCount) delivered; workspace \(app.currentWorkspace?.title ?? "none"), shown page \(name(app.focusedTab?.id))")
    } else {
      add("mouse-up \(event.clickCount) delivered (to the view that took the mouse-down)")
    }
  }
}
