#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// A pop-up popped out to a mini-window from a page in the main window is a subpage of that page in the page's section
/// (rule: a subpage sits right after its parent, in the same section and folder): it goes after the page's
/// subpages. The main window stays as it was (Pop out never changes what it shows, an OAuth opener in Side among
/// them): the opener stays its pane's page, the other pane keeps its own, the split screen and focus stay, and the
/// pop-up shows only in its mini-window. A Main page and a Side page. (From a Side page it was a Main subpage of the
/// Side page, shown in Main; then its section's pane showed it, behind its mini-window, as "Page open in mini-window".)
extension UISuites {
  func addSidePopupPopOutTests(_ s: E2ESuite) {
    // Foreground: its windows must be on a shown desktop (on a hidden one, the click opens no pop-up).
    s.test("popup: popped out from a Main or Side page, it's the page's subpage after its subpages, only in its mini-window; the main window keeps the opener",
           timeout: 90, requires: [.shellDriver, .fixtures, .realEngine, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let panel = app.rightPanel
      let (wasType, wasShowing) = (panel.sideViewType, panel.showing)
      let t = try await ctx.workspace(d, "Pop-out", tree: [("main", [])])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "workspace")
      let mainID = t["main"]
      try await ctx.clickRow(d, w, mainID)
      _ = try await ctx.readyBrowser(d, w, mainID)
      ctx.onCleanup {
        for page in workspace.tabsArray where page.liveState.miniWindowID != nil { await d.e2eCloseTab(id: page.id.uuidString) }
        if case .popup(let handle, _)? = app.modals.current { app.runtime.closePopup(handle); app.modals.dismissPopup(browserID: handle.id) }
        workspace.liveState.focusedOn = .primary
        if panel.showing { app.toggleSplitScreen() }
        panel.sideViewType = wasType
        if wasShowing { panel.showing = true }
      }
      // Side's row last: its split screen stays open after it.
      for (row, inSide) in [("Main", false), ("Side", true)] {
        let opener = try ctx.unwrap(app.actions.createTab(in: workspace, url: try ctx.fixture("/popup/opener.html"), switchToTab: true,
                                                          displayInSideView: inSide), "\(row): the opener")
        let sub = try ctx.unwrap(app.actions.createTab(in: workspace, url: try ctx.fixture("/tab", ["n": "s-\(row)"]),
                                                       displayInSideView: inSide, parent: opener), "\(row): the opener's subpage")
        let openerID = opener.id.uuidString
        try await ctx.waitUntil("\(row): the main window shows the opener", timeout: 10) {
          (!inSide || panel.showing) && d.e2eBrowser(tabID: openerID)?.view.window === w
        }
        let b = try ctx.unwrap(d.e2eBrowser(tabID: openerID), "\(row): the opener's browser")
        try await ctx.waitForJS(b, "window.__ready === true", timeout: 20)

        // A sized window.open from the opener: its pop-up card, then the card's Pop out to mini-window button.
        await E2EInput.click(at: try await ctx.windowPoint(for: "#open-manual", handle: b), in: w)
        try await ctx.waitUntil("\(row): the pop-up shows", timeout: 6) { app.runtime.popupHandle(for: opener) != nil }
        try await ctx.waitUntil("\(row): its Pop out button shows", timeout: 4) { E2EViewFrames.frame("popup.popOut", in: w) != nil }
        let (primary, secondary, focused, splitShown) = (workspace.primaryTab, workspace.secondaryTab, workspace.liveState.focusedOn,
                                                         panel.showing)
        let before = Set(workspace.tabsArray.map(\.id))
        try await Task.sleep(for: .milliseconds(600))   // the card's bar slides up (0.5 s) before it takes clicks where it ends
        let popOut = try ctx.unwrap(E2EViewFrames.frame("popup.popOut", in: w), "\(row): Pop out button")
        await E2EInput.click(at: NSPoint(x: popOut.midX, y: popOut.midY), in: w)
        @MainActor func popped() -> BrowserTab? { workspace.tabsArray.first { !before.contains($0.id) } }
        try await ctx.waitUntil("\(row): popped out: a page of its own, in a mini-window", timeout: 6) {
          popped()?.liveState.miniWindowID != nil
        }
        let page = try ctx.unwrap(popped(), "\(row): the popped-out page")
        app.refreshDisplayedTabs(immediately: true)
        try await Task.sleep(for: .milliseconds(400))
        ctx.capture(w, "\(row.lowercased())-popup-popped-out")
        if let screen = w.screen { ctx.captureScreen(screen, "\(row.lowercased())-popup-popped-out-with-mini-window") }

        ctx.expect(page.displayInSideView == inSide, "\(row): in the opener's section")
        ctx.expect(page.parent === opener, "\(row): a subpage of the opener")
        let order = ctx.order(d, t.ws)
        ctx.expect(order.firstIndex(of: page.id.uuidString) == order.firstIndex(of: sub.id.uuidString).map { $0 + 1 },
                   "\(row): right after the opener's subpages", "\(order)")
        ctx.expect((inSide ? workspace.secondaryTab : workspace.primaryTab) === opener, "\(row): the opener is still its pane's page")
        ctx.expect(workspace.primaryTab === primary && workspace.secondaryTab === secondary, "\(row): both panes keep their pages")
        ctx.expect(panel.showing == splitShown, "\(row): the split screen stays as it was")
        ctx.expect(workspace.liveState.focusedOn == focused, "\(row): the focus stays in the pane it was in",
                   "\(workspace.liveState.focusedOn) was \(focused)")
        _ = ctx.checkTree(d, "\(row): after the pop-out")
      }
    }
  }
}
