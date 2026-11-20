#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// A pop-up popped out from a page shown in a mini-window (a sized `window.open`, its card's Pop out button) leaves the
/// main window alone, as a Peek popped out there does: it's the page's subpage, in a mini-window of
/// its own, and the main window's Main and Side panes, its split screen and its focus stay as they were. For a page
/// from Main and one from Side. (The pop-up became the main window's shown page: Main's for a Main page, and for a Side
/// page, Main's before the subpage rule and Side's, with the split screen opened and the focus moved, after it.)
extension UISuites {
  func addMiniWindowPopupPopOutTests(_ s: E2ESuite) {
    s.test("mini-window: a pop-up popped out from its page (Main or Side) is the page's subpage in a mini-window of its own; the main window's panes, split screen and focus stay",
           timeout: 90, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let panel = app.rightPanel
      let (wasType, wasShowing) = (panel.sideViewType, panel.showing)
      var minis: [UUID] = []
      ctx.onCleanup {
        for id in minis {
          if app.effects.miniWindows.modals(for: id) != nil, case let modals = app.cards.presenter(focusedMiniWindow: id), case .popup(let handle, _)? = modals.current {
            app.runtime.closePopup(handle)
            modals.dismissPopup(browserID: handle.id)
          }
        }
        for id in minis { app.effects.miniWindows.close(tabID: id) }
        if panel.showing { app.toggleSplitScreen() }
        panel.sideViewType = wasType
        if wasShowing { panel.showing = true }
      }
      for inSide in [false, true] {
        let row = inSide ? "Side" : "Main"
        let t = try await ctx.workspace(d, "Mini pop-out \(row)", tree: [("main", [])])
        let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "workspace")
        let mainID = t["main"]
        try await ctx.clickRow(d, w, mainID)
        _ = try await ctx.readyBrowser(d, w, mainID)
        if panel.showing { app.toggleSplitScreen() }
        // The mini-window's page: a page of the section, not shown in the main window.
        let source = try ctx.unwrap(app.actions.createTab(in: workspace, url: try ctx.fixture("/popup/opener.html"),
                                                          displayInSideView: inSide), "\(row): the mini-window's page")
        minis.append(source.id)
        await d.e2eOpenMiniWindow(tabID: source.id.uuidString)
        try await ctx.waitUntil("\(row): mini-window open", timeout: 3) { d.e2eMiniWindow(tabID: source.id.uuidString) != nil }
        let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: source.id.uuidString), "mini-window")
        try await ctx.waitUntil("\(row): its page is in the mini-window", timeout: 10) {
          d.e2eBrowser(tabID: source.id.uuidString)?.view.window === mini
        }
        let b = try ctx.unwrap(d.e2eBrowser(tabID: source.id.uuidString), "the mini-window's browser")
        try await ctx.waitForJS(b, "window.__ready === true", timeout: 20)
        _ = try ctx.unwrap(app.effects.miniWindows.modals(for: source.id), "the mini-window's questions")

        ctx.expect(workspace.primaryTab?.id.uuidString == mainID && !panel.showing,
                   "\(row): the main window shows its Main page, no split screen")

        // The main window before anything happens in the mini-window: a click into its page, the pop-up, its pop-out.
        let primary = workspace.primaryTab, secondary = workspace.secondaryTab, focused = workspace.liveState.focusedOn
        let splitShown = panel.showing
        // A sized window.open: its card in the mini-window; its Pop out button.
        await E2EInput.click(at: try await ctx.windowPoint(for: "#open-manual", handle: b), in: mini)
        try await ctx.waitUntil("\(row): the pop-up's card shows in the mini-window", timeout: 6) {
          if case .popup? = app.cards.presenter(focusedMiniWindow: source.id).current { return E2EViewFrames.frame("popup.popOut", in: mini) != nil }
          return false
        }
        ctx.expect(app.cards.shownInWindow.isEmpty, "\(row): nothing in the main window")
        let before = Set(workspace.tabsArray.map(\.id))
        try await Task.sleep(for: .milliseconds(600))   // the card's bar slides up (0.5 s) before it takes clicks where it ends
        let popOut = try ctx.unwrap(E2EViewFrames.frame("popup.popOut", in: mini), "pop-out button")
        await E2EInput.click(at: NSPoint(x: popOut.midX, y: popOut.midY), in: mini)
        @MainActor func popped() -> BrowserTab? { workspace.tabsArray.first { !before.contains($0.id) } }
        try await ctx.waitUntil("\(row): popped out: a page in a mini-window of its own", timeout: 6) {
          popped()?.liveState.miniWindowID != nil
        }
        let page = try ctx.unwrap(popped(), "the popped-out page")
        minis.append(page.id)
        app.refreshDisplayedTabs(immediately: true)
        try await Task.sleep(for: .milliseconds(400))
        ctx.capture(w, "main-window-after-pop-out-\(row.lowercased())")

        ctx.expect(page.parent === source, "\(row): the page's subpage")
        ctx.expect(d.e2eMiniWindow(tabID: source.id.uuidString) != nil, "\(row): the first mini-window stays")
        ctx.expect(workspace.primaryTab === primary, "\(row): Main keeps its page",
                   "\(workspace.primaryTab?.titleForTabRow ?? "nil")")
        ctx.expect(workspace.secondaryTab === secondary, "\(row): Side keeps its page",
                   "\(workspace.secondaryTab?.titleForTabRow ?? "nil")")
        ctx.expectEqual(panel.showing, splitShown, "\(row): the split screen stays as it was")
        ctx.expect(workspace.liveState.focusedOn == focused, "\(row): the focus stays in the pane it was in", "\(workspace.liveState.focusedOn) was \(focused)")
        // A Side page's subpage goes in Side with the subpage rule (its own spec checks it).
        if !inSide { _ = ctx.checkTree(d, "\(row): after the pop-out") }
      }
    }
  }
}
