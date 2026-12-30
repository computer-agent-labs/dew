#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Two pages traded by hand (`PageSlide`): held by its address and slid over the other pane, a page takes that pane and
/// the other page takes its place, in one move. Real mouse events, through the window server. Asked to record
/// (`DEW_E2E_RECORD_VIDEO=1`), it films the moves.
extension UISuites {
  func addPageSlideTests(_ s: E2ESuite) {
    s.test("page slide: a page slid by its address over the other pane trades places with it, live, and goes back when let go early",
           timeout: 180, requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let localProjects = app.preferences.localProjects
      app.preferences.localProjects = false
      let panel = app.rightPanel
      let (wasType, wasShowing, wasWidth) = (panel.sideViewType, panel.showing, panel.width)
      let home = w.frame
      if let screen = w.screen?.visibleFrame {
        let size = NSSize(width: min(1440, screen.width), height: min(900, screen.height))
        // At the screen's left: macOS shows its notifications over the top right, where the side page's address would be.
        w.setFrame(NSRect(x: screen.minX, y: screen.maxY - size.height, width: size.width, height: size.height), display: true)
      }
      let ids = try await ctx.workspace(d, "Page slide", tree: [("main", [])], urls: [try Self.slidePage(ctx, "plan")])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == ids.ws }, "workspace")
      await d.e2eSelectWorkspace(id: ids.ws)
      let plan = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: try ctx.unwrap(ids["main"], "main id")), "uuid")), "main page")
      _ = try await ctx.readyBrowser(d, w, plan.id.uuidString)
      let player = try ctx.unwrap(app.actions.createTab(in: workspace, url: try Self.slidePage(ctx, "player"), switchToTab: true,
                                                        displayInSideView: true), "side page")
      ctx.onCleanup {
        w.setFrame(home, display: true)
        app.preferences.localProjects = localProjects
        workspace.liveState.focusedOn = .primary
        if panel.isShowingOrOpening { app.toggleSplitScreen() }
        (panel.sideViewType, panel.width) = (wasType, wasWidth)
        if wasShowing { panel.showing = true }
      }
      if !panel.isShowingOrOpening { app.toggleSplitScreen() }
      panel.sideViewType = .sideWebView
      app.actions.setPrimary(plan, in: workspace)
      app.actions.setSecondary(player, in: workspace)
      app.refreshDisplayedTabs()
      let planBrowser = try await ctx.readyBrowser(d, w, plan.id.uuidString)
      // Not `readyBrowser`: that waits for the page with the keys, and the main page has them.
      try await ctx.waitUntil("the side page is shown", timeout: 20) {
        d.e2eBrowser(tabID: player.id.uuidString).map { $0.view.window === w && !$0.view.isHiddenOrHasHiddenAncestor } ?? false
      }
      let playerBrowser = try ctx.unwrap(d.e2eBrowser(tabID: player.id.uuidString), "the side page's browser")
      try await ctx.waitForJS(playerBrowser, "window.__ready === true", timeout: 20)
      try await ctx.env.ensureForeground(w)
      await ctx.sleep(1)
      let root = try ctx.unwrap(w.contentView.flatMap { Self.rootView(in: $0) }, "the root view")
      _ = try await ctx.js(planBrowser, "(document.getElementById('note').value = 'Bring the big umbrella', scrollTo(0, 120), true)")
      let loaded = try await (ctx.js(planBrowser, "loadedAt").double, ctx.js(playerBrowser, "loadedAt").double)

      let sideWidth = try await ctx.js(playerBrowser, "innerWidth").double ?? 0

      @MainActor func title(_ page: BrowserTab) throws -> NSRect { try ctx.unwrap(E2EViewFrames.frame("topbar.title.\(page.id.uuidString)", in: w), "title") }
      let timer = E2EFrameTimer()
      var pace: [(String, [Double])] = []
      let film = E2EVideoRecorder.isRequested
        ? E2EWindowFilm(window: w, directory: ctx.artifactDirectory.appendingPathComponent("page-slide-film"), fps: 60, seconds: 90, region: w.frame) : nil
      await ctx.sleep(0.6)

      /// Slides `page` by its address through `stops` (how far across from the press, points; how long, seconds), an eased
      /// hand's way, then lets go.
      @MainActor func slide(_ page: BrowserTab, _ name: String, _ stops: [(dx: CGFloat, dy: CGFloat, seconds: Double)],
                            atTheEnd: @MainActor () async throws -> Void = {}, afterLetGo: @MainActor () async -> Void = {}) async throws {
        let at = try title(page), from = RealMouse.screen(NSPoint(x: at.midX, y: at.midY), in: w)
        await RealMouse.move(to: from)
        film?.mark(name)
        timer.start(on: root, capacity: 1200)
        RealMouse.press(.leftMouseDown, from)
        await ctx.sleep(0.12)
        let last = await Self.carry(ctx, from, stops)
        try await atTheEnd()
        RealMouse.post(.leftMouseUp, last)
        await afterLetGo()
        _ = await ctx.poll(timeout: 3) { !root.pageSlide.active }
        await ctx.sleep(0.5)
        pace.append((name, timer.stop()))
        await ctx.sleep(0.5)
      }
      @MainActor func shown(_ main: BrowserTab, _ side: BrowserTab, _ what: String) {
        ctx.expect(workspace.primaryTab === main && workspace.secondaryTab === side && app.displayedPrimaryTab === main
                     && app.displayedSecondaryTab === side && !root.pageSlide.active, what,
                   "main \(workspace.primaryTab?.title ?? "none"), side \(workspace.secondaryTab?.title ?? "none"), slide \(root.pageSlide.active)")
      }

      let width = panel.width, across = w.frame.width * 0.42
      try await slide(plan, "the main page to Side", [(60, 26, 0.35), (across, 34, 0.75), (across - 14, 30, 0.35), (across - 13, 31, 0.7)]) {
        ctx.expect(root.pageSlide.active && root.pageSlide.over == .side, "held over the side card, the pages have changed places")
        let filled = try await ctx.js(playerBrowser, "innerWidth").double ?? 0
        ctx.expect(filled > sideWidth * 1.3, "the hand resting, the other page fills its new place", "\(sideWidth) → \(filled)")
        if film == nil { ctx.capture(w, "page-slide-held-over-side") }  // it stops the app for a few frames, and the film has them
      }
      shown(player, plan, "let go: the pages traded places")
      ctx.expect(workspace.liveState.focusedOn == .secondary, "the keys went with the page")
      ctx.capture(w, "page-slide-traded")
      try await slide(plan, "and back to Main", [(-across, 30, 0.8), (-across + 10, 26, 0.3)])
      shown(plan, player, "slid back: as at the start")
      try await slide(player, "let go early", [(-90, 40, 0.5), (-70, 44, 0.3)]) {
        ctx.expect(root.pageSlide.over == .side, "not past the divider yet")
        if film == nil { ctx.capture(w, "page-slide-held-early") }  // it stops the app for a few frames, and the film has them
      }
      shown(plan, player, "let go before the divider: it goes back")
      let sidebar = -(try title(player).midX - 90)
      try await slide(player, "over and called off", [(-across, 30, 0.6)]) {
        root.pageSlide.cancel()
        let at = try title(player)
        _ = await Self.carry(ctx, RealMouse.screen(NSPoint(x: at.midX, y: at.midY), in: w), [(-across, 30, 0.1), (sidebar, 200, 0.5)])
        ctx.expect(app.sidebar.tabDrag == nil, "called off, the press carries nothing into the sidebar")
      }
      shown(plan, player, "called off: it goes back")
      // To the sidebar and back over the other card before the two have settled: that card steps back once they have.
      let mainCard = try ctx.unwrap(Self.find(PageCard.self, in: root), "the main card")
      try await slide(player, "to the sidebar and quickly back", [(sidebar, 200, 0.3), (-across, 200, 0.08)]) {
        ctx.log("back over the card, still settling: \(root.pageSlide.settling)")
        try await ctx.waitUntil("the two have settled", timeout: 3) { !root.pageSlide.active }
        ctx.expect(CardStepBack.card(app) == .main, "the page is over the main card")
        ctx.expect(await ctx.poll(timeout: 1) { mainCard.layer?.opacity == Float(CardStepBack.opacity) }, "the main card steps back",
                   "opacity \(mainCard.layer?.opacity ?? -1)")
      }
      shown(player, plan, "let go there: the pages traded places")
      ctx.expect(mainCard.layer?.opacity == 1, "the main card is whole again")
      app.undo()
      await ctx.sleep(0.5)
      shown(plan, player, "one Undo puts them back after the sidebar")
      ctx.expect(panel.width == width, "the divider never moved", "\(width) → \(panel.width)")
      if let film { ctx.log("film: \(try await film.finish()) frames") }

      // The pages went on through all of it: none loaded again, the typed words and the place kept.
      let after = try await (ctx.js(planBrowser, "loadedAt").double, ctx.js(playerBrowser, "loadedAt").double)
      ctx.expect(after == loaded, "no page loaded again")
      let note = try await ctx.js(planBrowser, "document.getElementById('note').value").string
      ctx.expect(note == "Bring the big umbrella", "the typed words are kept", note ?? "none")
      let top = try await ctx.js(planBrowser, "scrollY").double ?? -1
      ctx.expect(top > 40, "the page wasn't thrown to its top", "\(top)")

      // Let go with the app busy: the button reads up before the let-go comes, and they trade places all the same.
      try await slide(player, "let go while the app is busy", [(-across, 30, 0.6)]) {} afterLetGo: { usleep(150_000) }
      shown(player, plan, "let go while the app was busy: the pages traded places")
      app.undo()
      await ctx.sleep(0.5)
      shown(plan, player, "one Undo puts them back")

      // Another page opened in Main while the two settle: it stays there, and nothing trades places.
      let third = try ctx.unwrap(app.actions.createTab(in: workspace, url: try ctx.fixture("/nav/a.html"), switchToTab: false), "a third page")
      var settled = false
      try await slide(player, "another page while they settle", [(-across, 30, 0.6)]) {} afterLetGo: {
        settled = await ctx.poll(timeout: 1) { root.pageSlide.settling }
        app.actions.setPrimary(third, in: workspace)
        app.refreshDisplayedTabs()
      }
      ctx.expect(settled, "the other page came while they settled")
      shown(third, player, "the page opened while they settled stays, and nothing trades places")
      app.actions.setPrimary(plan, in: workspace)
      app.refreshDisplayedTabs()
      await ctx.sleep(0.5)
      Self.log(ctx, pace, refresh: timer.refreshMs)
      ctx.checkTree(d, "after the slides")
    }

    s.test("page slide: a page dragged over the one open has it slide over for an empty place, and opens there",
           timeout: 180, requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let localProjects = app.preferences.localProjects
      app.preferences.localProjects = false
      let panel = app.rightPanel, home = w.frame
      let (wasType, wasShowing) = (panel.sideViewType, panel.showing)
      if let screen = w.screen?.visibleFrame {
        let size = NSSize(width: min(1440, screen.width), height: min(900, screen.height))
        // At the screen's left: macOS shows its notifications over the top right, where the side page's address would be.
        w.setFrame(NSRect(x: screen.minX, y: screen.maxY - size.height, width: size.width, height: size.height), display: true)
      }
      let ids = try await ctx.workspace(d, "Open beside", tree: [("player", []), ("plan", [])],
                                        urls: [try Self.slidePage(ctx, "player"), try Self.slidePage(ctx, "plan")])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == ids.ws }, "workspace")
      ctx.onCleanup {
        w.setFrame(home, display: true)
        app.preferences.localProjects = localProjects
        panel.sideViewType = wasType
        if panel.showing != wasShowing { panel.showing = wasShowing }
      }
      await d.e2eSelectWorkspace(id: ids.ws)
      if panel.isShowingOrOpening { app.toggleSplitScreen() }
      @MainActor func page(_ name: String) throws -> BrowserTab {
        try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: try ctx.unwrap(ids[name], name)), "uuid")), name)
      }
      let (player, plan) = (try page("player"), try page("plan"))
      app.actions.setPrimary(player, in: workspace)
      _ = try await ctx.readyBrowser(d, w, player.id.uuidString)
      app.actions.setPrimary(plan, in: workspace)
      app.refreshDisplayedTabs()
      let planBrowser = try await ctx.readyBrowser(d, w, plan.id.uuidString)
      try await ctx.env.ensureForeground(w)
      await ctx.sleep(1.2)
      let root = try ctx.unwrap(w.contentView.flatMap { Self.rootView(in: $0) }, "the root view")
      let loaded = try await ctx.js(planBrowser, "loadedAt").double
      let whole = try await ctx.js(planBrowser, "innerWidth").double ?? 0
      let timer = E2EFrameTimer()
      var pace: [(String, [Double])] = []
      let film = E2EVideoRecorder.isRequested
        ? E2EWindowFilm(window: w, directory: ctx.artifactDirectory.appendingPathComponent("open-beside-film"), fps: 60, seconds: 60, region: w.frame) : nil
      await ctx.sleep(0.6)

      @MainActor func drag(_ name: String, _ stops: [(dx: CGFloat, dy: CGFloat, seconds: Double)],
                           atTheEnd: @MainActor () async throws -> Void) async throws {
        let row = try ctx.unwrap(await ctx.rowFrame(d, ids["player"]), "the page's row")
        let from = RealMouse.screen(NSPoint(x: row.minX + row.width * 0.4, y: row.midY), in: w)
        await RealMouse.move(to: from)
        film?.mark(name)
        timer.start(on: root, capacity: 1200)
        RealMouse.press(.leftMouseDown, from)
        await ctx.sleep(0.12)
        let last = await Self.carry(ctx, from, stops)
        try await atTheEnd()
        RealMouse.post(.leftMouseUp, last)
        await ctx.sleep(0.9)
        pace.append((name, timer.stop()))
        await ctx.sleep(0.4)
      }
      let wide = root.frame.width
      try await drag("over the page and out again", [(wide * 0.4, 120, 0.6), (wide * 0.42, 130, 0.5), (20, 60, 0.6)]) {
        ctx.expect(!app.makesRoomBeside, "back over the sidebar, the place is gone")
      }
      ctx.expect(!panel.showing && workspace.secondaryTab == nil, "let go there: nothing opened")
      let unmoved = try await ctx.js(planBrowser, "innerWidth").double ?? 0
      ctx.expect(unmoved == whole, "the page was never laid out again", "\(whole) → \(unmoved)")
      try await drag("over the page and let go", [(wide * 0.4, 120, 0.6), (wide * 0.45, 140, 0.7)]) {
        ctx.expect(app.makesRoomBeside, "over the page, there's a place beside it")
        let held = try await ctx.js(planBrowser, "innerWidth").double ?? 0
        ctx.expect(held == whole, "the page keeps its size under the hand", "\(whole) → \(held)")
        if film == nil { ctx.capture(w, "open-beside-held") }  // it stops the app for a few frames, and the film has them
      }
      ctx.expect(panel.showing && !panel.showHover && workspace.primaryTab === plan && workspace.secondaryTab === player
                   && app.displayedSecondaryTab === player, "let go: it opened beside the page")
      ctx.capture(w, "open-beside-open")
      app.toggleSplitScreen()
      try await ctx.waitUntil("one page open again", timeout: 3) { !panel.isShowingOrOpening }
      await ctx.sleep(0.6)
      try await drag("a side page over the page", [(wide * 0.4, 120, 0.6), (wide * 0.45, 140, 0.7)]) {
        ctx.expect(app.makesRoomBeside, "a page of the Side section has its place beside it too")
      }
      ctx.expect(panel.showing && !panel.showHover && workspace.primaryTab === plan && workspace.secondaryTab === player,
                 "let go: the side page shows beside it")
      if let film { ctx.log("film: \(try await film.finish()) frames") }
      let after = try await ctx.js(planBrowser, "loadedAt").double
      ctx.expect(after == loaded, "the page there didn't load again")
      Self.log(ctx, pace, refresh: timer.refreshMs)
      ctx.checkTree(d, "after opening beside")
    }

    s.test("page slide: a third page takes the card it is let go on, and the button between them attaches two pages",
           timeout: 180, requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let localProjects = app.preferences.localProjects
      app.preferences.localProjects = false
      let panel = app.rightPanel, home = w.frame
      let (wasType, wasShowing, wasWidth) = (panel.sideViewType, panel.showing, panel.width)
      if let screen = w.screen?.visibleFrame {
        let size = NSSize(width: min(1440, screen.width), height: min(900, screen.height))
        w.setFrame(NSRect(x: screen.minX, y: screen.maxY - size.height, width: size.width, height: size.height), display: true)
      }
      let ids = try await ctx.workspace(d, "Third page", tree: [("player", []), ("notes", []), ("plan", [])],
                                        urls: [try Self.slidePage(ctx, "player"), try ctx.fixture("/nav/a.html"), try Self.slidePage(ctx, "plan")])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == ids.ws }, "workspace")
      ctx.onCleanup {
        w.setFrame(home, display: true)
        app.preferences.localProjects = localProjects
        (panel.sideViewType, panel.width) = (wasType, wasWidth)
        if panel.showing != wasShowing { panel.showing = wasShowing }
      }
      await d.e2eSelectWorkspace(id: ids.ws)
      if panel.isShowingOrOpening { app.toggleSplitScreen() }
      @MainActor func page(_ name: String) throws -> BrowserTab {
        try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: try ctx.unwrap(ids[name], name)), "uuid")), name)
      }
      let (player, notes, plan) = (try page("player"), try page("notes"), try page("plan"))
      for tab in [notes, player, plan] {
        app.actions.setPrimary(tab, in: workspace)
        app.refreshDisplayedTabs()
        _ = try await ctx.readyBrowser(d, w, tab.id.uuidString)
      }
      try await ctx.env.ensureForeground(w)
      await ctx.sleep(1.2)
      let root = try ctx.unwrap(w.contentView.flatMap { Self.rootView(in: $0) }, "the root view")
      let button = try ctx.unwrap(Self.find(PairButton.self, in: root), "the attach button")
      let height = root.bounds.height
      let timer = E2EFrameTimer()
      var pace: [(String, [Double])] = []
      let film = E2EVideoRecorder.isRequested
        ? E2EWindowFilm(window: w, directory: ctx.artifactDirectory.appendingPathComponent("third-page-film"), fps: 60, seconds: 90, region: w.frame) : nil
      await ctx.sleep(0.6)

      /// The window's `card` (top-left coordinates), once two pages are open.
      @MainActor func middle(of card: CGRect?) throws -> NSPoint {
        let card = try ctx.unwrap(card, "the card")
        return NSPoint(x: card.midX, y: height - card.midY)
      }
      @MainActor func carry(_ name: String, _ tab: BrowserTab, to end: () throws -> NSPoint, atTheEnd: @MainActor () async throws -> Void) async throws {
        let row = try ctx.unwrap(await ctx.rowFrame(d, tab.id.uuidString), "the page's row")
        let start = NSPoint(x: row.minX + row.width * 0.4, y: row.midY), from = RealMouse.screen(start, in: w)
        await RealMouse.move(to: from)
        film?.mark(name)
        timer.start(on: root, capacity: 1200)
        RealMouse.press(.leftMouseDown, from)
        await ctx.sleep(0.12)
        // Lifted first: the cards tell where they are once a page is dragged.
        var last = await Self.carry(ctx, from, [(30, -6, 0.2)])
        let to = RealMouse.screen(try end(), in: w)
        last = await Self.carry(ctx, last, [(to.x - last.x, to.y - last.y, 0.7), (to.x - last.x + 8, to.y - last.y + 5, 0.7)])
        try await atTheEnd()
        RealMouse.post(.leftMouseUp, last)
        await ctx.sleep(1.3)
        pace.append((name, timer.stop()))
      }
      @MainActor func showing(_ main: BrowserTab, _ side: BrowserTab, _ what: String) {
        ctx.expect(workspace.primaryTab === main && workspace.secondaryTab === side && app.displayedPrimaryTab === main
                     && app.displayedSecondaryTab === side, what,
                   "main \(workspace.primaryTab?.title ?? "none"), side \(workspace.secondaryTab?.title ?? "none")")
      }
      @MainActor func look(_ name: String) { if film == nil { ctx.capture(w, name) } }  // a capture stops the app for a few frames

      // Let go beside the one open: nothing comes in over the pages by itself.
      let wide = root.frame.width
      try await carry("a second page beside", player, to: { NSPoint(x: wide * 0.6, y: height * 0.5) }) {
        ctx.expect(app.makesRoomBeside, "over the page, there's a place beside it")
      }
      showing(plan, player, "let go: beside the page")
      ctx.expect(button.isHidden, "the attach button stays away until it's asked for")
      ctx.expect(player.attachedToID == nil, "nothing was kept")

      // A third page over the side card: that card steps back, nothing covers it, and it takes its place.
      let planBrowser = try ctx.unwrap(d.e2eBrowser(tabID: plan.id.uuidString), "the main page's browser")
      let whole = try await ctx.js(planBrowser, "innerWidth").double ?? 0
      try await carry("a third page over the side card", notes, to: { try middle(of: app.sidebar.dropFrames.sideCard) }) {
        ctx.expect(CardStepBack.card(app) == .side, "the side card has stepped back")
        look("third-page-held")
      }
      showing(plan, notes, "let go: in the side page's place, the main page still there")
      ctx.expect(CardStepBack.card(app) == nil, "no card is back any more")
      let after = try await ctx.js(planBrowser, "innerWidth").double ?? 0
      ctx.expect(after == whole, "the other page was never laid out again", "\(whole) → \(after)")
      ctx.expect(button.isHidden, "the attach button stays away here too")

      // One of the two over the other's card, by its row: they swap.
      try await carry("one of the two over the other", notes, to: { try middle(of: app.sidebar.dropFrames.mainCard) }) {
        ctx.expect(CardStepBack.card(app) == .main, "the main card has stepped back")
      }
      showing(notes, plan, "let go: the two swapped")

      // The handle rested on: the button comes in under it, and the handle stays a handle.
      @MainActor func handle() throws -> NSPoint {
        let split = try ctx.unwrap(Self.find(SplitHandle.self, in: root), "the handle")
        return split.convert(NSPoint(x: split.bounds.midX, y: split.bounds.midY), to: nil)
      }
      film?.mark("the attach button")
      timer.start(on: root, capacity: 1800)
      await RealMouse.move(to: RealMouse.screen(try handle(), in: w))
      try await ctx.waitUntil("the button comes in under the handle", timeout: 3) { button.shown }
      let small = button.frame.size
      @MainActor func tooltip() -> String? {
        w.childWindows?.compactMap { $0 as? ToolTipWindow }.first { $0.isVisible && $0.alphaValue > 0.9 }?.rows.first?.title
      }
      await ctx.sleep(0.6)
      look("pair-button")
      @MainActor func onButton() -> CGPoint {
        RealMouse.screen(button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil), in: w)
      }
      await RealMouse.move(to: onButton())
      try await ctx.waitUntil("pointed at, its tooltip says what it does", timeout: 4) { tooltip() == PairButton.attachWords }
      ctx.expect(button.shown && button.frame.size == small, "it waits for the pointer to cross to it, as small as it came in")
      look("pair-tooltip")
      let width = panel.width
      await RealMouse.click(button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil), in: w)
      try await ctx.waitUntil("kept together", timeout: 3) { workspace.attachedSide(of: notes) === plan }
      await ctx.sleep(0.8)
      ctx.expect(button.shown, "still there, lit")
      showing(notes, plan, "both pages stay")
      look("pair-kept")
      await RealMouse.click(button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil), in: w)
      try await ctx.waitUntil("let go", timeout: 3) { plan.attachedToID == nil }
      showing(notes, plan, "both pages still stay")
      await ctx.sleep(0.6)
      ctx.expect(panel.width == width, "the clicks resized nothing", "\(width) → \(panel.width)")

      // Pressed and moved, it's the handle's: the pages resize and nothing is kept.
      let from = onButton()
      RealMouse.press(.leftMouseDown, from)
      await ctx.sleep(0.1)
      let last = await Self.carry(ctx, from, [(-90, 0, 0.6)])
      RealMouse.post(.leftMouseUp, last)
      await ctx.sleep(0.6)
      ctx.expect(abs(panel.width - width - 90) < 4, "dragged, it resizes", "\(width) → \(panel.width)")
      ctx.expect(plan.attachedToID == nil, "and keeps nothing together")
      await RealMouse.move(to: RealMouse.screen(NSPoint(x: wide * 0.45, y: height * 0.3), in: w))
      try await ctx.waitUntil("the pointer gone, so is the button", timeout: 3) { button.isHidden }
      pace.append(("the attach button", timer.stop()))
      if let film { ctx.log("film: \(try await film.finish()) frames") }
      Self.log(ctx, pace, refresh: timer.refreshMs)

      // How the button looks, light and dark: on its own, and lit.
      let (scheme, appearance) = (app.colorScheme, NSApp.appearance)
      ctx.onCleanup {
        NSApp.appearance = appearance
        app.colorScheme = scheme
      }
      for (name, wanted, look) in [("light", app.colorScheme, NSAppearance.Name.aqua), ("dark", .dark, .darkAqua)] {
        NSApp.appearance = NSAppearance(named: look)
        app.colorScheme = wanted
        await ctx.sleep(0.6)
        await RealMouse.move(to: RealMouse.screen(try handle(), in: w))
        try await ctx.waitUntil("the button is in, \(name)", timeout: 3) { button.shown }
        await ctx.sleep(0.5)
        ctx.capture(w, "pair-button-\(name)")
        await RealMouse.move(to: onButton())
        await ctx.sleep(0.4)
        ctx.capture(w, "pair-button-pointed-\(name)")
        app.actions.attach(plan, to: notes)
        await ctx.sleep(0.5)
        ctx.capture(w, "pair-button-lit-pointed-\(name)")
        await RealMouse.move(to: RealMouse.screen(try handle(), in: w))
        await ctx.sleep(0.4)
        ctx.capture(w, "pair-button-lit-\(name)")
        app.actions.detach(plan)
        await RealMouse.move(to: RealMouse.screen(NSPoint(x: wide * 0.45, y: height * 0.3), in: w))
        try await ctx.waitUntil("gone again, \(name)", timeout: 3) { button.isHidden }
      }
      ctx.checkTree(d, "after the third page")
    }
  }

  /// `DEW_E2E_HEAVY_PAGES=1`: the same moves over pages with thousands of rows, for their times.
  @MainActor private static func slidePage(_ ctx: E2EContext, _ name: String) throws -> URL {
    let url = try ctx.fixture("/side-page/\(name).html")
    guard ProcessInfo.processInfo.environment["DEW_E2E_HEAVY_PAGES"] == "1" else { return url }
    return URL(string: url.absoluteString + "?heavy") ?? url
  }

  /// A hand's way through `stops` (how far across from `from`, points; how long, seconds), eased, the button down. Where
  /// it ends.
  @MainActor private static func carry(_ ctx: E2EContext, _ from: CGPoint, _ stops: [(dx: CGFloat, dy: CGFloat, seconds: Double)]) async -> CGPoint {
    var last = from
    for stop in stops {
      let end = CGPoint(x: from.x + stop.dx, y: from.y + stop.dy), began = CACurrentMediaTime(), start = last
      while true {
        let t = min(1, (CACurrentMediaTime() - began) / max(0.01, stop.seconds))
        let e = t * t * (3 - 2 * t)
        last = CGPoint(x: start.x + (end.x - start.x) * e, y: start.y + (end.y - start.y) * e)
        RealMouse.post(.leftMouseDragged, last)
        if t >= 1 { break }
        await ctx.sleep(1.0 / 120)
      }
    }
    return last
  }

  @MainActor private static func log(_ ctx: E2EContext, _ pace: [(String, [Double])], refresh: Double) {
    for (name, ms) in pace {
      let late = ms.filter { $0 > refresh * 1.5 }
      ctx.log(String(format: "PACE %@: %d frames at %.1f ms, %d late, worst %.1f ms", name, ms.count, refresh, late.count, ms.max() ?? 0))
    }
  }

  @MainActor static func find<V: NSView>(_ kind: V.Type, in view: NSView) -> V? {
    (view as? V) ?? view.subviews.lazy.compactMap { find(kind, in: $0) }.first
  }

  @MainActor static func rootView(in view: NSView) -> RootView? {
    (view as? RootView) ?? view.subviews.lazy.compactMap { rootView(in: $0) }.first
  }
}
