#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Where a drag ends: on the drop area the app shows for it (read once it shows: the pane's card, or the split
/// screen's drop area while it's closed), or at the path's last point.
private enum Aim { case mainCard, sideCard, closedSplit }

@MainActor private final class Seen { var items: [String] = [], done = false }

/// A page's address in the top bar is its handle, the part you grab to drag:
/// pulled by its title, the side page goes to Main and the main page to the split screen, in any direction the pointer
/// sets off (with both shown they trade places, `PageSlide`, and all of the address is the handle); pulled anywhere else
/// on the bar, the window moves; clicked, the link opens to edit. Driven by real mouse
/// events (HID-level CGEvents, through the window server, as a person's): a posted NSEvent never meets the window
/// server's title-bar drag, which is what moved the window when tried by hand while the posted-event test passed.
extension UISuites {
  func addSidePageAddressDragTests(_ s: E2ESuite) {
    s.test("page address: real-mouse drags by the title carry the page between main and side and never move the window",
           timeout: 300, requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      // The fixtures are served from this Mac, so each page's pill would also show its project's button, which
      // takes the side title's room. These pages stand for any site's: no project button.
      let localProjects = app.preferences.localProjects
      app.preferences.localProjects = false
      ctx.onCleanup { app.preferences.localProjects = localProjects }
      let panel = app.rightPanel
      let (wasType, wasShowing) = (panel.sideViewType, panel.showing)
      let ids = try await ctx.workspace(d, "Address drag", tree: [("main", [])], urls: [try ctx.fixture("/nav/a.html")])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == ids.ws }, "workspace")
      await d.e2eSelectWorkspace(id: ids.ws)
      let mainPage = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: try ctx.unwrap(ids["main"], "main id")), "uuid")), "main page")
      _ = try await ctx.readyBrowser(d, w, mainPage.id.uuidString)
      let sidePage = try ctx.unwrap(app.actions.createTab(in: workspace, url: try ctx.fixture("/nav/c.html"), switchToTab: true,
                                                          displayInSideView: true), "side page")
      let root = try ctx.unwrap(w.contentView.flatMap { Self.rootView(in: $0) }, "the root view")
      let home = w.frame
      let open = app.openCommandBar
      var asked: [UUID] = []
      var downs = 0, drags = 0, ups = 0
      let monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { e in
        switch e.type {
        case .leftMouseDown: downs += 1
        case .leftMouseDragged: drags += 1
        default: ups += 1
        }
        return e
      }
      ctx.onCleanup {
        if let monitor { NSEvent.removeMonitor(monitor) }
        app.openCommandBar = open
        w.setFrame(home, display: true)
        workspace.liveState.focusedOn = .primary
        if panel.isShowingOrOpening { app.toggleSplitScreen() }
        panel.sideViewType = wasType
        if wasShowing { panel.showing = true }
      }
      app.openCommandBar = { request in if case .editURL(let id) = request.mode { asked.append(id) } }

      /// Back to the start: `mainPage` in Main, `sidePage` shown in the split screen (`split`) or the split screen closed.
      @MainActor func reset(split: Bool) async throws {
        if w.frame != home { w.setFrame(home, display: true) }
        if mainPage.displayInSideView { app.actions.toggleTabInSideView(mainPage) }
        if !sidePage.displayInSideView { app.actions.toggleTabInSideView(sidePage) }
        app.actions.setPrimary(mainPage, in: workspace)
        app.actions.setSecondary(sidePage, in: workspace)
        if split != panel.isShowingOrOpening { app.toggleSplitScreen() }
        if split, panel.sideViewType != .sideWebView { panel.sideViewType = .sideWebView; app.refreshDisplayedTabs() }
        try await ctx.waitUntil("back to the start (split \(split))", timeout: 5) {
          workspace.primaryTab === mainPage && (split ? app.splitScreenShowsSideTab && workspace.secondaryTab === sidePage
                                                     : !panel.isShowingOrOpening)
            && E2EViewFrames.frame("topbar.title.\(mainPage.id.uuidString)", in: w) != nil
            && (!split || E2EViewFrames.frame("topbar.title.\(sidePage.id.uuidString)", in: w) != nil)
        }
        // In front, or a real press goes to whatever window is (as `UITitleBarDoubleClickTests` does).
        try await ctx.env.ensureForeground(w)
        await ctx.sleep(0.5)
      }

      /// The middle of the drop area the app registered for `aim` (window points), once it shows.
      @MainActor func aimPoint(_ aim: Aim) -> NSPoint? {
        let frames = app.sidebar.dropFrames
        let f: CGRect? = switch aim {
        case .mainCard: frames.mainCard
        case .sideCard: frames.sideCard
        case .closedSplit: frames.splitScreen
        }
        guard let f, let height = w.contentView?.bounds.height else { return nil }
        return NSPoint(x: f.midX, y: height - f.midY)
      }

      /// A real drag (window points, read before it starts): pressed at `from`, through `path` in 5 pt steps, to `aim`'s
      /// drop area (or the path's end), let go there. Returns how far the window moved at most, whether `page` was being
      /// carried at the end of the way, and the target lit there.
      @MainActor func drag(_ from: NSPoint, _ path: [NSPoint], aim: Aim? = nil, carrying page: BrowserTab?) async
        -> (moved: CGFloat, carried: Bool, target: String) {
        let before = downs
        let first = await dragOnce(from, path, aim: aim, carrying: page)
        guard downs == before else { return first }
        // The press reached neither the app nor the window server (seen in main's title-bar test after a click): once more.
        ctx.log("a real press reached nothing; once more")
        if w.frame != home { w.setFrame(home, display: true) }
        await ctx.sleep(1)
        return await dragOnce(from, path, aim: aim, carrying: page)
      }
      @MainActor func dragOnce(_ from: NSPoint, _ path: [NSPoint], aim: Aim?, carrying page: BrowserTab?) async
        -> (moved: CGFloat, carried: Bool, target: String) {
        let origin = w.frame.origin
        var moved: CGFloat = 0
        func note() { moved = max(moved, hypot(w.frame.minX - origin.x, w.frame.minY - origin.y)) }
        func screen(_ p: NSPoint) -> CGPoint { RealMouse.screen(p, in: w) }
        var last = screen(from)
        await RealMouse.move(to: last)
        RealMouse.press(.leftMouseDown, last)
        await ctx.sleep(0.08)
        func walk(to p: CGPoint) async {
          let n = max(2, Int((hypot(p.x - last.x, p.y - last.y) / 5).rounded(.up)))
          for i in 1...n {
            let t = CGFloat(i) / CGFloat(n)
            RealMouse.post(.leftMouseDragged, CGPoint(x: last.x + (p.x - last.x) * t, y: last.y + (p.y - last.y) * t))
            await ctx.sleep(0.01)
            note()
          }
          last = p
        }
        let way = aim == nil ? path : Array(path.dropLast())
        for p in way { await walk(to: screen(p)) }
        if let aim {
          // The drop area shows as the drag starts: aim at it, as a person does.
          await ctx.sleep(0.3)
          let point = aimPoint(aim)
          if point == nil, !root.pageSlide.active { ctx.log("no \(aim) drop area showed; to the path's end") }
          if let end = point ?? path.last { await walk(to: screen(end)) }
        }
        RealMouse.post(.leftMouseDragged, last)
        await ctx.sleep(0.25)
        note()
        let slid = !root.pageSlide.active ? nil : root.pageSlide.from == .main ? workspace.primaryTab : workspace.secondaryTab
        let carried = page.map { app.sidebar.tabDrag?.draggingTab === $0 || slid === $0 } ?? false
        let target = slid != nil ? "slid over \(root.pageSlide.over)" : app.sidebar.tabDrag?.hoveredTarget.map { "\($0)" } ?? "none"
        RealMouse.post(.leftMouseUp, last)
        // The drop runs on the mouse-up's turn; the panes settle after, and pages that slid trade places once at rest.
        _ = await ctx.poll(timeout: 3) { app.sidebar.tabDrag == nil && !root.pageSlide.active }
        await ctx.sleep(0.4)
        note()
        return (moved, carried, target)
      }

      @MainActor func frame(_ id: String) throws -> NSRect { try ctx.unwrap(E2EViewFrames.frame(id, in: w), id) }
      @MainActor func middle(_ r: NSRect) -> NSPoint { NSPoint(x: r.midX, y: r.midY) }
      @MainActor func card(of page: BrowserTab) throws -> NSRect {
        try ctx.unwrap(app.runtime.browser(for: page)?.view.superview.map { $0.convert($0.bounds, to: nil) }, "\(page.title ?? "page")'s card")
      }

      /// What reached the app since `mark`, for the log.
      var mark = (0, 0, 0)
      func seen() -> String { "app saw \(downs - mark.0) down, \(drags - mark.1) dragged, \(ups - mark.2) up" }
      func since() { mark = (downs, drags, ups) }

      // 0. Real input reaches the app (a click on the main page), and the side bar's empty part moves the window (the
      // control: without it, "the window didn't move" below proves nothing).
      try await reset(split: true)
      since()
      let pageCard = try card(of: mainPage)
      await RealMouse.click(NSPoint(x: pageCard.midX, y: pageCard.midY), in: w)
      ctx.log("probe: a real click on the main page: \(seen())")
      if downs == 0 { try ctx.envBlocked("no real mouse event reached the app (no permission to post events here)") }
      await ctx.sleep(0.6)
      let row = try frame("topbar.side.titleArea")
      let frameView = try ctx.unwrap(w.contentView?.superview, "frame view")
      let strip = stride(from: w.frame.width - 20, to: row.minX, by: -3).map { NSPoint(x: $0, y: row.midY) }
        .first { frameView.hitTest(frameView.convert($0, from: nil)) is TopBarChromeNSView }
      let stripPoint = try ctx.unwrap(strip, "an empty spot on the side bar")
      since()
      let control = await drag(stripPoint, [NSPoint(x: stripPoint.x - 10, y: row.midY - 60)], carrying: nil)
      ctx.log("control: the side bar's empty part dragged 60 pt down moved the window \(Int(control.moved)) pt; \(seen())")
      ctx.expect(control.moved > 30, "the bar's empty part moves the window", "moved \(control.moved)")

      // 1. The side page by its title onto the main card, setting off each way: it goes to Main, and the window stays.
      let ways: [(String, (NSPoint, NSRect) -> [NSPoint])] = [
        ("straight left", { _, m in [NSPoint(x: m.midX, y: m.midY)] }),
        ("down first", { p, m in [NSPoint(x: p.x, y: p.y - 80), NSPoint(x: m.midX, y: m.midY)] }),
        ("right first", { p, m in [NSPoint(x: p.x + 40, y: p.y - 4), NSPoint(x: m.midX, y: m.midY)] }),
        ("up first", { p, m in [NSPoint(x: p.x - 6, y: p.y + 10), NSPoint(x: m.midX, y: m.midY)] }),
        ("a slow wiggle", { p, m in [NSPoint(x: p.x + 3, y: p.y - 3), NSPoint(x: p.x - 3, y: p.y - 6), NSPoint(x: m.midX, y: m.midY)] }),
      ]
      for (name, way) in ways {
        try await reset(split: true)
        let title = try frame("topbar.title.\(sidePage.id.uuidString)"), mainCard = try card(of: mainPage)
        since()
        let r = await drag(middle(title), way(middle(title), mainCard), aim: .mainCard, carrying: sidePage)
        ctx.log("side → main, \(name): window moved \(Int(r.moved)) pt, carried \(r.carried), target \(r.target), side page in main \(!sidePage.displayInSideView); \(seen())")
        ctx.expect(r.moved < 1, "side → main, \(name): the window stays", "moved \(r.moved)")
        ctx.expect(r.carried, "side → main, \(name): the page is carried")
        ctx.expect(!sidePage.displayInSideView && workspace.primaryTab === sidePage, "side → main, \(name): it's the main page")
      }
      // Pressed on either end of the title too.
      for (name, at) in [("its left end", 0.1), ("its right end", 0.9)] as [(String, CGFloat)] {
        try await reset(split: true)
        let title = try frame("topbar.title.\(sidePage.id.uuidString)"), mainCard = try card(of: mainPage)
        let r = await drag(NSPoint(x: title.minX + title.width * at, y: title.midY), [middle(mainCard)], aim: .mainCard, carrying: sidePage)
        ctx.expect(r.moved < 1 && r.carried && !sidePage.displayInSideView, "side → main, pressed at \(name)",
                   "moved \(r.moved), carried \(r.carried)")
      }
      // Let go back over the side card: nothing changes.
      try await reset(split: true)
      do {
        let title = try frame("topbar.title.\(sidePage.id.uuidString)"), sideCard = try card(of: sidePage)
        let r = await drag(middle(title), [NSPoint(x: sideCard.midX - 60, y: sideCard.midY), middle(sideCard)], carrying: sidePage)
        ctx.expect(r.moved < 1 && r.carried, "carried and let go over its own card: the window stays", "moved \(r.moved)")
        ctx.expect(sidePage.displayInSideView && workspace.secondaryTab === sidePage, "and it stays the side page")
      }

      // 2. The main page by its title onto the open split screen's card: it's the side page.
      for (name, up) in [("straight right", false), ("down first", true)] {
        try await reset(split: true)
        let title = try frame("topbar.title.\(mainPage.id.uuidString)"), sideCard = try card(of: sidePage)
        let way = up ? [NSPoint(x: title.midX, y: title.midY - 80), middle(sideCard)] : [middle(sideCard)]
        since()
        let r = await drag(middle(title), way, aim: .sideCard, carrying: mainPage)
        ctx.log("main → side (open), \(name): window moved \(Int(r.moved)) pt, carried \(r.carried), target \(r.target), main page in side \(mainPage.displayInSideView); \(seen())")
        ctx.expect(r.moved < 1, "main → side, \(name): the window stays", "moved \(r.moved)")
        ctx.expect(r.carried, "main → side, \(name): the page is carried")
        ctx.expect(mainPage.displayInSideView && workspace.secondaryTab === mainPage, "main → side, \(name): it's the side page")
      }
      // 3. The same with the split screen closed: the drop area comes in on the right, as for a page dragged from its row.
      try await reset(split: false)
      do {
        let title = try frame("topbar.title.\(mainPage.id.uuidString)")
        let right = NSPoint(x: w.frame.width - 160, y: w.frame.height / 2)
        let r = await drag(middle(title), [NSPoint(x: title.midX + 40, y: title.midY - 60), right], aim: .closedSplit, carrying: mainPage)
        ctx.log("main → side (closed): window moved \(Int(r.moved)) pt, carried \(r.carried), target \(r.target), main page in side \(mainPage.displayInSideView)")
        ctx.expect(r.moved < 1, "main → side with the split screen closed: the window stays", "moved \(r.moved)")
        ctx.expect(mainPage.displayInSideView && app.splitScreenShowsSideTab, "and it opens as the side page")
      }

      // 3b. Carried by its title up out of the window, as a window's title is dragged: let go there, nothing happens (no
      // mini-window from a title).
      try await reset(split: true)
      do {
        let title = try frame("topbar.title.\(mainPage.id.uuidString)")
        let minis = NSApp.windows.filter { $0 is MiniWindow && $0.isVisible }.count
        let above = NSPoint(x: title.midX + 30, y: w.frame.height + 40)
        let r = await drag(middle(title), [NSPoint(x: title.midX + 10, y: title.midY - 30), above], carrying: mainPage)
        ctx.log("main title dragged up out of the window: window moved \(Int(r.moved)) pt, carried \(r.carried), target \(r.target)")
        ctx.expect(r.moved < 1 && r.carried, "dragged up out of the window: carried, and the window stays", "moved \(r.moved)")
        await ctx.sleep(0.5)
        ctx.expect(NSApp.windows.filter { $0 is MiniWindow && $0.isVisible }.count == minis, "let go above the window: no mini-window")
        ctx.expect(!mainPage.displayInSideView && workspace.primaryTab === mainPage, "and the page stays the main page")
      }

      // 3b2. With the sidebar hidden, carried to the edge it comes in from: from there the page is the sidebar's to drag.
      try await reset(split: true)
      do {
        let (docked, floats) = (app.layout.showLeftPanel, app.layout.leftPanelFloatingEnabled)
        app.setLeftPanel(showing: false, floating: true)
        await ctx.sleep(0.8)
        let title = try frame("topbar.title.\(sidePage.id.uuidString)"), own = middle(try card(of: sidePage))
        let r = await drag(middle(title), [NSPoint(x: 200, y: own.y), NSPoint(x: 10, y: own.y), own], carrying: sidePage)
        app.setLeftPanel(showing: docked, floating: floats)
        await ctx.sleep(0.8)
        ctx.log("side title to a hidden sidebar's edge and back: carried \(r.carried), target \(r.target)")
        ctx.expect(r.carried && !r.target.hasPrefix("slid"), "at a hidden sidebar's edge the page is the sidebar's to drag", r.target)
        ctx.expect(sidePage.displayInSideView && workspace.secondaryTab === sidePage, "and let go over its own card it stays there")
      }

      // 3c. A right-click on the title still opens its menu (Copy link, Edit link…), through the handle over it.
      try await reset(split: true)
      do {
        let title = try frame("topbar.title.\(sidePage.id.uuidString)")
        // Read and closed from inside the menu's tracking loop, on a common-mode timer, as `WebKitRoutingE2ETests`'s
        // context menus are (a task waiting outside it may not resume while the menu tracks).
        let seen = Seen()
        let observer = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
          guard let menu = note.object as? NSMenu, menu.supermenu == nil else { return }
          nonisolated(unsafe) let tracked = menu
          let timer = Timer(timeInterval: 0.4, repeats: false) { _ in
            MainActor.assumeIsolated {
              seen.items = tracked.items.map(\.title).filter { !$0.isEmpty }
              tracked.cancelTracking()
              seen.done = true
            }
          }
          RunLoop.main.add(timer, forMode: .common)
        }
        ctx.onCleanup { NotificationCenter.default.removeObserver(observer) }
        let at = RealMouse.screen(middle(title), in: w)
        await RealMouse.move(to: at)
        RealMouse.press(.rightMouseDown, at)
        try? await Task.sleep(nanoseconds: 70_000_000)
        RealMouse.post(.rightMouseUp, at)
        let shown = await ctx.poll(timeout: 4) { seen.done }
        ctx.log("right-click on the side title: menu \(shown ? "opened" : "none"): \(seen.items.prefix(4))")
        ctx.expect(shown && seen.items.contains { $0.hasPrefix("Copy link") }, "a right-click on the title opens its menu", "\(seen.items)")
        await ctx.sleep(0.5)
      }

      // 4. A click on either title edits its link; the title's bar around it (outside the title) still moves the window.
      try await reset(split: true)
      for page in [sidePage, mainPage] {
        let title = try frame("topbar.title.\(page.id.uuidString)")
        await RealMouse.click(middle(title), in: w)
        try await ctx.waitUntil("a click on \(page === sidePage ? "the side" : "the main") title edits its link", timeout: 3) {
          asked.contains(page.id)
        }
        ctx.expect(app.sidebar.tabDrag == nil, "a click carries nothing")
        // Apart in time, so the window server doesn't count two title-bar clicks as its double-click (which zooms).
        await ctx.sleep(0.9)
      }
      // Pressed on the address beside the title (in its click area, past the title's ends). With two pages shown a drag
      // takes the page, let go on its own card here; with one it moves the window. The page stays either way.
      for (page, areaID, split) in [(sidePage, "topbar.side.titleArea", true), (mainPage, "topbar.titleArea", true),
                                    (mainPage, "topbar.titleArea", false)] {
        try await reset(split: split)
        let area = try frame(areaID), title = try frame("topbar.title.\(page.id.uuidString)")
        // On whichever end has more room: a narrow side card's title area has more before the title than after it.
        let after = area.maxX - title.maxX, before = title.minX - area.minX
        let room = max(after, before)
        try ctx.require(room > 40, "room beside the \(page === sidePage ? "side" : "main") title", "\(area) vs \(title)")
        let beside = NSPoint(x: after >= before ? title.maxX + room / 2 : title.minX - room / 2, y: area.midY)
        since()
        let r = await drag(beside, [NSPoint(x: beside.x, y: beside.y - 60)], carrying: page)
        let which = split ? page === sidePage ? "side" : "main" : "only"
        ctx.log("the \(which) address beside its title, dragged 60 pt down: window moved \(Int(r.moved)) pt, carried \(r.carried); \(seen())")
        ctx.expect(split ? r.moved < 1 && r.carried : r.moved > 40 && !r.carried,
                   "\(which) address beside the title: \(split ? "the page is carried" : "the window moves")", "moved \(r.moved), carried \(r.carried)")
        ctx.expect(page.displayInSideView == (page === sidePage), "\(which) page stays where it was")
      }
      ctx.checkTree(d, "after the address drags")
      await ctx.checkPersisted(d, "after the address drags")
    }

    // A person's click wobbles 3.6–5.7 pt between press and let-go (measured, 2026-11-25): on either title it edits the
    // link, as a still click does, and neither carries the page nor moves the window (the main window's titles drag from
    // 6 pt, as a mini-window's).
    s.test("page address: a click with a 3 pt wobble on the main or the side title edits its link, carries nothing and leaves the window where it is",
           timeout: 90, requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let panel = app.rightPanel
      let (wasType, wasShowing) = (panel.sideViewType, panel.showing)
      let ids = try await ctx.workspace(d, "Address wobble", tree: [("main", [])], urls: [try ctx.fixture("/nav/a.html")])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == ids.ws }, "workspace")
      await d.e2eSelectWorkspace(id: ids.ws)
      let mainPage = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: try ctx.unwrap(ids["main"], "main id")), "uuid")), "main page")
      _ = try await ctx.readyBrowser(d, w, mainPage.id.uuidString)
      let sidePage = try ctx.unwrap(app.actions.createTab(in: workspace, url: try ctx.fixture("/nav/c.html"), switchToTab: true,
                                                          displayInSideView: true), "side page")
      let home = w.frame
      let open = app.openCommandBar
      var asked: [UUID] = []
      var downs = 0
      let monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown]) { e in downs += 1; return e }
      ctx.onCleanup {
        if let monitor { NSEvent.removeMonitor(monitor) }
        app.openCommandBar = open
        w.setFrame(home, display: true)
        workspace.liveState.focusedOn = .primary
        if panel.isShowingOrOpening { app.toggleSplitScreen() }
        panel.sideViewType = wasType
        if wasShowing { panel.showing = true }
      }
      app.openCommandBar = { request in if case .editURL(let id) = request.mode { asked.append(id) } }
      if !panel.isShowingOrOpening { app.toggleSplitScreen() }
      if panel.sideViewType != .sideWebView { panel.sideViewType = .sideWebView; app.refreshDisplayedTabs() }
      try await ctx.waitUntil("the split screen shows both titles", timeout: 5) {
        app.splitScreenShowsSideTab && workspace.primaryTab === mainPage && workspace.secondaryTab === sidePage
          && E2EViewFrames.frame("topbar.title.\(mainPage.id.uuidString)", in: w) != nil
          && E2EViewFrames.frame("topbar.title.\(sidePage.id.uuidString)", in: w) != nil
      }
      try await ctx.env.ensureForeground(w)
      await ctx.sleep(0.5)
      for page in [mainPage, sidePage] {
        let which = page === sidePage ? "side" : "main"
        let title = try ctx.unwrap(E2EViewFrames.frame("topbar.title.\(page.id.uuidString)", in: w), "the \(which) title")
        let before = downs
        let carried = await RealMouse.click(NSPoint(x: title.midX, y: title.midY), in: w, wobble: 3) { app.sidebar.tabDrag != nil }
        if downs == before { try ctx.envBlocked("no real mouse event reached the app (no permission to post events here)") }
        let edited = await ctx.poll(timeout: 3) { asked.contains(page.id) }
        ctx.log("a 3 pt-wobble click on the \(which) title: edits its link \(edited), carried \(carried), window \(home) → \(w.frame)")
        ctx.expect(edited, "a click with a 3 pt wobble on the \(which) title edits its link")
        ctx.expect(!carried, "it carries nothing (the \(which) page)")
        ctx.expect(w.frame == home, "the window stays (the \(which) title)", "\(home) → \(w.frame)")
        ctx.expect(page.displayInSideView == (page === sidePage), "the \(which) page stays where it was")
        w.setFrame(home, display: true)
        // Apart in time, so the window server doesn't count two title-bar clicks as its double-click (which zooms).
        await ctx.sleep(0.9)
      }
    }
  }
}

/// Real mouse input: HID-level CGEvents, through the window server as a person's mouse (a posted NSEvent skips the window
/// server, and so its title-bar drags).
@MainActor enum RealMouse {
  /// As `UITitleBarDoubleClickTests`'s real pointer, which reaches the app and the window server on physical test Macs.
  static let source = CGEventSource(stateID: .hidSystemState)

  /// A window point on the screen, in CG's space (top-left, the main display's).
  static func screen(_ p: NSPoint, in window: NSWindow) -> CGPoint {
    let s = window.convertPoint(toScreen: p)
    return CGPoint(x: s.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - s.y)
  }

  /// The press's number, as a real mouse gives each click one (its down, drags and up share it): the drag engine takes
  /// one mouse-up per number (`DragController.lastMouseUpNumber`), and posted events otherwise all carry the same.
  static var number = Int64.random(in: 100_000...900_000)

  static func post(_ type: CGEventType, _ p: CGPoint) {
    let button: CGMouseButton = type == .rightMouseDown || type == .rightMouseUp ? .right : .left
    let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: p, mouseButton: button)
    event?.setIntegerValueField(.mouseEventClickState, value: 1)
    if type != .mouseMoved { event?.setIntegerValueField(.mouseEventNumber, value: number) }
    E2ERealInput.post(event)
  }

  /// A new press: its own number, then its mouse-down.
  static func press(_ type: CGEventType, _ p: CGPoint) {
    number += 1
    post(type, p)
  }

  static func move(to target: CGPoint) async {
    let here = NSEvent.mouseLocation
    let start = CGPoint(x: here.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - here.y)
    let n = max(1, Int((hypot(target.x - start.x, target.y - start.y) / 8).rounded(.up)))
    for i in 1...n {
      let t = CGFloat(i) / CGFloat(n)
      post(.mouseMoved, CGPoint(x: start.x + (target.x - start.x) * t, y: start.y + (target.y - start.y) * t))
      try? await Task.sleep(nanoseconds: 6_000_000)
    }
    try? await Task.sleep(nanoseconds: 120_000_000)
  }

  static func click(_ p: NSPoint, in window: NSWindow) async {
    let at = screen(p, in: window)
    await move(to: at)
    press(.leftMouseDown, at)
    try? await Task.sleep(nanoseconds: 70_000_000)
    post(.leftMouseUp, at)
    try? await Task.sleep(nanoseconds: 400_000_000)
  }

  /// A click whose pointer wobbles `wobble` pt right and down (window space) in four steps before it lets go there, as a
  /// person's does. Returns whether `during` held at any step before the let-go.
  static func click(_ p: NSPoint, in window: NSWindow, wobble: CGFloat, during: @MainActor () -> Bool) async -> Bool {
    let at = screen(p, in: window)
    await move(to: at)
    press(.leftMouseDown, at)
    try? await Task.sleep(nanoseconds: 60_000_000)
    var seen = false
    for step in 1...4 {
      let d = wobble * CGFloat(step) / 4
      post(.leftMouseDragged, CGPoint(x: at.x + d, y: at.y + d))
      try? await Task.sleep(nanoseconds: 20_000_000)
      seen = seen || during()
    }
    post(.leftMouseUp, CGPoint(x: at.x + wobble, y: at.y + wobble))
    try? await Task.sleep(nanoseconds: 400_000_000)
    return seen
  }
}
