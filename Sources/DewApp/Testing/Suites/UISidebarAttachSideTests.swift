#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Pages kept together (`BrowserActions.attach`): a page beside another joins it with the button between them; then it
/// shows beside that page only, and Side is empty for a page without one.
extension UISuites {
  func addAttachSideTests(_ s: E2ESuite) {
    // A reported run: a side page opened on M1 and its split screen closed; a pair opens it; M2, without one,
    // must not bring that side page back out.
    s.test("split screen: after a pair a page without one finds it closed as it was before the pair",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "PairPanel", tree: [("M1", []), ("M2", []), ("A", []), ("S", []), ("X", [])])
      @MainActor func page(_ name: String) throws -> BrowserTab {
        try ctx.unwrap(UUID(uuidString: t[name]).flatMap(app.findTab), "page \(name)")
      }
      let (a, side, x) = (try page("A"), try page("S"), try page("X"))
      let ws = try ctx.unwrap(a.workspace, "workspace")
      @MainActor func panel(_ label: String) {
        ctx.log("\(label): showing \(app.rightPanel.showing) opening \(app.rightPanel.isShowingOrOpening) view \(app.rightPanel.sideViewType) side \(ws.secondaryTab.map { ctx.name(d, $0.id.uuidString) } ?? "none")")
      }
      ctx.expect(app.actions.attach(side, to: a), "S paired with A")
      try await ctx.clickRow(d, w, t["M1"])
      app.actions.toggleTabInSideView(x)
      try await ctx.waitUntil("X beside M1", timeout: 3) { ws.secondaryTab === x && app.effects.isSplitScreenOpen }
      await ctx.sleep(0.3)
      app.toggleSplitScreen()
      try await ctx.waitUntil("the split screen closed on M1", timeout: 3) { !app.rightPanel.isShowingOrOpening }
      panel("M1, X closed")
      try await ctx.clickRow(d, w, t["A"])
      try await ctx.waitUntil("S beside A", timeout: 3) { ws.secondaryTab === side && app.effects.isSplitScreenOpen }
      panel("A's pair")
      await ctx.sleep(0.5)
      try await ctx.clickRow(d, w, t["M2"])
      try await ctx.waitUntil("M2 shown", timeout: 3) { ws.primaryTab?.id.uuidString == t["M2"] }
      panel("M2 at once")
      await ctx.sleep(1.0)
      panel("M2 a second later")
      ctx.expect(!app.rightPanel.isShowingOrOpening, "M2: the split screen stays closed, as before the pair")
      ctx.expect(ws.secondaryTab === x, "X still Side's page, for when it's opened")
      ctx.capture(w, "after-pair-closed")

      // Open on X this time: after the pair, M1 finds it closed all the same (a pair's split screen doesn't become the
      // general one), X there when it's opened.
      app.toggleSplitScreen()
      try await ctx.waitUntil("X beside M2", timeout: 3) { app.effects.isSplitScreenOpen && ws.secondaryTab === x }
      try await ctx.clickRow(d, w, t["A"])
      try await ctx.waitUntil("S beside A again", timeout: 3) { ws.secondaryTab === side && app.effects.isSplitScreenOpen }
      await ctx.sleep(0.5)
      try await ctx.clickRow(d, w, t["M1"])
      try await ctx.waitUntil("M1 shown", timeout: 3) { ws.primaryTab?.id.uuidString == t["M1"] }
      await ctx.sleep(1.0)
      panel("M1 after the pair, X open before it")
      ctx.expect(!app.rightPanel.isShowingOrOpening, "M1: closed, though X was open before the pair")
      app.toggleSplitScreen()
      try await ctx.waitUntil("opened by hand: X", timeout: 3) { app.effects.isSplitScreenOpen && ws.secondaryTab === x }
    }

    s.test("drag: a page opened beside another and kept with it shows only beside it",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Attach", tree: [("A", []), ("B", []), ("S", [])])
      @MainActor func page(_ name: String) throws -> BrowserTab {
        try ctx.unwrap(UUID(uuidString: t[name]).flatMap(app.findTab), "page \(name)")
      }
      let (a, side) = (try page("A"), try page("S"))
      // A loaded first: its row's fill is its load's progress, which would still be growing in the pictures below.
      try await ctx.clickRow(d, w, t["A"])
      try await ctx.waitUntil("A loaded", timeout: 10) { a.liveState.displayedLoadProgress >= 1 }
      await ctx.sleep(0.3)

      // S, a main page, let go beside A, then kept with it by the button under the handle between the two.
      let src = try ctx.unwrap(await ctx.rowFrame(d, t["S"]), "row S")
      let g = await E2EDragGesture.begin(at: NSPoint(x: src.minX + src.width * 0.3, y: src.midY), in: w)
      await g.move(to: NSPoint(x: g.position.x + 12, y: g.position.y - 14), duration: 0.08)
      try await ctx.waitUntil("drag started", timeout: 1.5) { d.e2eDragProjection() != nil }
      try await ctx.waitUntil("the page area takes it", timeout: 3) { app.sidebar.dropFrames.splitScreen != nil }
      let area = try ctx.unwrap(app.sidebar.dropFrames.splitScreen, "the page area")
      let height = try ctx.unwrap(w.contentView, "content").bounds.height
      await g.move(to: NSPoint(x: area.midX, y: height - area.midY), duration: 0.4)
      try await ctx.waitUntil("room for S beside A", timeout: 3) { app.sidebar.tabDrag?.hoveredTarget == .splitScreen(toSide: true) }
      ctx.capture(w, "beside-hover")
      await g.release()
      try await ctx.waitUntil("S beside A, on its own", timeout: 3) { a.workspace?.secondaryTab === side && side.attachedToID == nil }
      let split = try ctx.unwrap(w.contentView.flatMap { Self.find(SplitHandle.self, in: $0) }, "the handle")
      await ctx.sleep(0.5)
      await E2EInput.hover(to: split.convert(NSPoint(x: split.bounds.midX, y: split.bounds.midY), to: nil), in: w)
      let keep = try await ctx.waitUntilSteady("Attach pages, under the handle", timeout: 3) { UIAnchors.frame("split.attachPages", in: w) }
      await E2EInput.click(at: NSPoint(x: keep.midX, y: keep.midY), in: w)
      try await ctx.waitUntil("S attached to A", timeout: 3) { a.workspace?.attachedSide(of: a) === side }
      ctx.expect(side.displayInSideView, "S is A's side page")
      try await ctx.waitUntil("S drawn in A's row, in neither list", timeout: 3) { d.e2eSidebarRowFrame(tabID: t["S"]) == nil }
      try await ctx.waitUntil("the pair shows, A beside S", timeout: 3) {
        a.workspace?.secondaryTab === side && app.effects.isSplitScreenOpen
      }

      // B closes the split screen again (closed before the pair), and A brings S beside it.
      try await ctx.clickRow(d, w, t["B"])
      try await ctx.waitUntil("the split screen closed on B", timeout: 3) { !app.effects.isSplitScreenOpen }
      ctx.expect(a.workspace?.secondaryTab !== side, "not beside B")
      try await ctx.clickRow(d, w, t["A"])
      try await ctx.waitUntil("S beside A, the split screen open", timeout: 3) {
        a.workspace?.secondaryTab === side && app.effects.isSplitScreenOpen
      }
      ctx.log("A's load progress as the pair shows: \(a.liveState.displayedLoadProgress)")
      // S's page opens beside A for the first time: loaded, and A's page has had its focus (a page's focus comes back
      // from the engine a moment later and puts the keys on its pane), before the clicks below.
      try await ctx.waitUntil("S loaded beside A", timeout: 10) { side.liveState.displayedLoadProgress >= 1 }
      // The click's press has come back up: the row raised, as every lit row.
      await ctx.sleep(0.6)
      ctx.capture(w, "attached-pair")

      // Held down on either half, the whole row presses in the same way (one pill), shown here mid-press.
      let row = try ctx.unwrap(await ctx.rowFrame(d, t["A"]), "row A")
      let half = try ctx.unwrap(UIAnchors.frame("tabRow.pairedSide.\(t["A"])", in: w), "the row's right half")
      let left = await E2EDragGesture.begin(at: NSPoint(x: row.minX + min(70, row.width / 3), y: row.midY), in: w, hold: 0.2)
      ctx.capture(w, "pair-pressed-main")
      await left.release()
      // Past the double-click time, and past A's page taking its focus back from the click (the engine's, a moment
      // later): the right half's click below is its own.
      await ctx.sleep(1.2)
      // Held half a second (the capture), as a slow click: still a click on the right half.
      let right = await E2EDragGesture.begin(at: NSPoint(x: half.midX, y: half.midY), in: w, hold: 0.2)
      ctx.capture(w, "pair-pressed-side")
      await right.release()

      // That was a click on the right half: the side page in front, its tile the lit one. A double-click there renames
      // S, not A: a double-click renames either half.
      try await ctx.waitUntil("S in front", timeout: 3) { a.workspace?.liveState.focusedOn == .secondary }
      ctx.capture(w, "attached-pair-side-front")
      await E2EInput.click(at: NSPoint(x: half.midX, y: half.midY), in: w, clickCount: 2)
      try await ctx.waitUntil("S being renamed, in the right half", timeout: 3) { app.sidebar.renamingTabID == side.id }
      ctx.expect(a.workspace?.primaryTab === a, "A still the main page")
      await ctx.sleep(0.3)
      ctx.capture(w, "pair-side-rename")
      app.sidebar.renamingTabID = nil
      await ctx.sleep(0.3)

      try await ctx.clickRow(d, w, t["B"])
      try await ctx.waitUntil("B shown: the split screen closed again, as it was", timeout: 3) { !app.effects.isSplitScreenOpen }
      ctx.expect(a.workspace?.secondaryTab == nil, "S isn't B's side page")
      await ctx.sleep(0.4)
      ctx.capture(w, "pair-not-shown")
      // Opened on B, Side is empty: S is A's alone.
      app.toggleSplitScreen()
      try await ctx.waitUntil("the split screen open on B", timeout: 3) { app.rightPanel.isShowingOrOpening }
      ctx.expect(a.workspace?.secondaryTab == nil, "Side empty for B")
      await ctx.sleep(0.5)
      ctx.capture(w, "side-empty-for-b")
      app.toggleSplitScreen()
      try await ctx.waitUntil("closed again", timeout: 3) { !app.rightPanel.isShowingOrOpening }
      ctx.checkTree(d, "after attaching")
      await ctx.checkPersisted(d, "after attaching")

      // Hovered, each half shows only its own page's ⋯ and ✓, its title shrinking for them; the
      // card is the pair's, both pages side by side.
      let previews = app.preferences.pagePreviews
      app.preferences.pagePreviews = true
      ctx.onCleanup { app.preferences.pagePreviews = previews }
      @MainActor func pairCardShows() -> Bool {
        w.childWindows?.contains {
          ($0 as? PageHoverCardWindow).map { $0.isVisible && $0.tabID == a.id && $0.sideTabID == side.id } ?? false
        } ?? false
      }
      @MainActor func shows(_ name: String) -> Bool {
        UIAnchors.frame("tabRow.pairDone.\(t[name])", in: w) != nil && UIAnchors.frame("tabRow.pairOptions.\(t[name])", in: w) != nil
      }
      let pairRow = try ctx.unwrap(await ctx.rowFrame(d, t["A"]), "row A")
      // Over A's title: past its half's grip third, short of its buttons.
      await E2EInput.hover(to: NSPoint(x: pairRow.minX + pairRow.width * 0.25, y: pairRow.midY), in: w)
      try await ctx.waitUntil("A's ⋯ and ✓ on the left half", timeout: 3) { shows("A") }
      ctx.expect(UIAnchors.frame("tabRow.pairDone.\(t["S"])", in: w) == nil, "not S's")
      await ctx.sleep(0.3)
      ctx.capture(w, "pair-hover-main")
      await E2EInput.hover(to: NSPoint(x: pairRow.minX + pairRow.width * 0.75, y: pairRow.midY), in: w)
      try await ctx.waitUntil("S's ⋯ and ✓ on the right half", timeout: 3) { shows("S") }
      ctx.expect(UIAnchors.frame("tabRow.pairDone.\(t["A"])", in: w) == nil, "not A's")
      await ctx.sleep(0.3)
      ctx.capture(w, "pair-hover-side")
      // A right-click on each half is that half's page's menu, as its ⋯ is: the side page's says Shift to Main area.
      @MainActor func menuTitles(at point: NSPoint) -> [String] {
        guard let content = w.contentView,
              let event = NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [], timestamp: 0,
                                             windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        else { return [] }
        var view = content.hitTest(point)
        while let v = view {
          if let menu = v.menu(for: event) { return menu.items.map(\.title) }
          view = v.superview
        }
        return []
      }
      let sideMenu = menuTitles(at: NSPoint(x: pairRow.minX + pairRow.width * 0.75, y: pairRow.midY))
      ctx.expect(sideMenu.contains("Shift to Main area"), "the side half's right-click: S's menu", "\(sideMenu)")
      let mainMenu = menuTitles(at: NSPoint(x: pairRow.minX + pairRow.width * 0.25, y: pairRow.midY))
      ctx.expect(mainMenu.contains("Shift to Side page"), "the main half's right-click: A's menu", "\(mainMenu)")
      try await ctx.waitUntil("the pair's card: A's, with S beside it", timeout: 4) { pairCardShows() }
      await ctx.sleep(0.6)
      ctx.capture(w, "pair-card")
      if let card = w.childWindows?.first(where: { $0 is PageHoverCardWindow && $0.isVisible }) {
        ctx.log("the pair's card shows pictures: \((card as? PageHoverCardWindow)?.showsPicture == true)")
        ctx.capture(card, "pair-card-window")
      }

      // S dragged out of the pair by its half, to the bottom of B's row: a main page of its own there, A alone.
      let outHalf = try ctx.unwrap(UIAnchors.frame("tabRow.pairedSide.\(t["A"])", in: w), "the row's right half")
      let pull = await E2EDragGesture.begin(at: NSPoint(x: outHalf.midX, y: outHalf.midY), in: w)
      await pull.move(to: NSPoint(x: pull.position.x - 12, y: pull.position.y + 14), duration: 0.08)
      try await ctx.waitUntil("S's drag started", timeout: 1.5) { d.e2eDragProjection() != nil }
      let bRow = try ctx.unwrap(await ctx.rowFrame(d, t["B"]), "row B")
      // B's row's bottom edge (AppKit's y up: its minY), off its middle, where a drop would make a folder with B.
      await pull.move(to: NSPoint(x: bRow.minX + bRow.width * 0.3, y: bRow.minY + 4), duration: 0.3)
      await pull.hover(0.3)
      ctx.capture(w, "pair-drag-out")
      await pull.release()
      try await ctx.waitUntil("S out of the pair, a main page", timeout: 3) {
        a.workspace?.attachedSide(of: a) == nil && !side.displayInSideView && d.e2eSidebarRowFrame(tabID: t["S"]) != nil
      }
      ctx.expect(side.attachedToID == nil, "S paired with nothing")
      await ctx.sleep(0.4)
      ctx.capture(w, "pair-dragged-out")
      ctx.checkTree(d, "after S's drag out")

      // Paired again for the ✓ below.
      ctx.expect(app.actions.attach(side, to: a), "S paired with A again")
      try await ctx.waitUntil("S in A's row again", timeout: 3) { UIAnchors.frame("tabRow.pairedSide.\(t["A"])", in: w) != nil }
      await ctx.sleep(0.3)
      let againRow = try ctx.unwrap(await ctx.rowFrame(d, t["A"]), "row A again")
      await E2EInput.hover(to: NSPoint(x: againRow.minX + againRow.width * 0.75, y: againRow.midY), in: w)
      try await ctx.waitUntil("S's ⋯ and ✓ again", timeout: 3) { shows("S") }

      // S's ✓: S is done, so out of the pair; A stays, on its own row.
      let sideDone = try ctx.unwrap(UIAnchors.frame("tabRow.pairDone.\(t["S"])", in: w), "S's ✓")
      await E2EInput.click(at: NSPoint(x: sideDone.midX, y: sideDone.midY), in: w)
      try await ctx.waitUntil("S done, A on its own row", timeout: 3) {
        a.workspace?.attachedSide(of: a) == nil && UIAnchors.frame("tabRow.pairedSide.\(t["A"])", in: w) == nil
      }
      ctx.expect(d.e2eSidebarRowFrame(tabID: t["A"]) != nil, "A's row stays")
      await ctx.sleep(0.4)
      ctx.capture(w, "pair-side-done")
      ctx.checkTree(d, "after S's ✓")
    }
  }
}
