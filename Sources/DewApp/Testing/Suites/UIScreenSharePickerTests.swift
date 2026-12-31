#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

/// The screen share picker (Chromium patch 0053) in the real app: a page's getDisplayMedia shows
/// Dew's picker; a page picked and shared reaches the page as a tab capture (no Screen Recording needed), both pages' rows
/// carry the mark, another page's row offers "Share this page instead", and Stop on the shared page's row ends it. A
/// window or a screen goes on to macOS's picker, which needs a click: a hand check.
extension UISuites {
  func addScreenSharePickerTests(_ s: E2ESuite) {
    s.test("screen share picker: a page picked in Dew's picker is shared, both rows show it, Share this page instead switches, Stop ends it",
           timeout: 120, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      guard DewEngineBootstrap.screenSharePicker else { try ctx.envBlocked("no Chromium patch 0053 in this engine") }
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let ids = try await ctx.workspace(d, "Screen share", tree: [("meet", []), ("docs", []), ("board", [])],
                                        urls: [try ctx.fixture("/nav/a.html"), try ctx.fixture("/nav/b.html"), try ctx.fixture("/nav/c.html")])
      let (meetID, docsID, boardID) = (try ctx.unwrap(ids["meet"], "meet"), try ctx.unwrap(ids["docs"], "docs"),
                                       try ctx.unwrap(ids["board"], "board"))
      // Each page live (the picker lists live pages), the meeting in front.
      for id in [boardID, docsID, meetID] {
        try await ctx.clickRow(d, w, id)
        _ = try await ctx.readyBrowser(d, w, id)
      }
      let meet = try ctx.unwrap(d.e2eBrowser(tabID: meetID), "meet's browser")
      let docs = try ctx.unwrap(d.e2eBrowser(tabID: docsID), "docs' browser")
      let board = try ctx.unwrap(d.e2eBrowser(tabID: boardID), "board's browser")
      // The picker is the meeting page's own card (`PageCards`), over that page alone.
      let meetCards = PageCards.presenter(for: try ctx.unwrap(UUID(uuidString: meetID), "meet id"))
      ctx.onCleanup { meet.stopScreenShare(); app.cards.dismissAllInWindow() }

      _ = try await ctx.js(meet, """
        navigator.mediaDevices.getDisplayMedia({video: true, audio: true}).then(s => {
          window.__share = s;
          document.title = 'Shared ' + s.getVideoTracks()[0].getSettings().displaySurface + ' ' + s.getAudioTracks().length;
        }, e => { document.title = 'Refused ' + e.name; }), true
        """, userGesture: true)
      try await ctx.waitUntil("Dew's picker shows", timeout: 10) { E2EViewFrames.frame("modal.screenShare.page.0", in: w) != nil }
      // A site's question takes no click or Return for a double-click interval after it comes up (the answer guard).
      await ctx.sleep(NSEvent.doubleClickInterval + 0.2)
      ctx.capture(w, "screen-share-picker")
      // The picker lists the window's pages in the sidebar's order (the one that asked left out or last): docs' row by it.
      var picker: ScreenSharePicker?
      if case .mediaCapture(let request, _, _)? = meetCards.current { picker = (request as? WatchedMediaCaptureRequest)?.picker }
      let docsTabID = try ctx.unwrap(UUID(uuidString: docsID), "docs id")
      let docsIndex = try ctx.unwrap(picker?.pages.firstIndex { $0.id == docsTabID }, "docs in the picker")
      ctx.expect(picker?.pages.contains { $0.isAskingPage } == false, "the page that asked isn't offered (selfBrowserSurface exclude, Chrome's default)")
      let docsRow = try await ctx.visibleControl("modal.screenShare.page.\(docsIndex)", in: w, "docs' row")
      await E2EInput.click(at: NSPoint(x: docsRow.midX, y: docsRow.midY), in: w)
      await ctx.sleep(0.3)
      ctx.expect(meetCards.current != nil, "the picker stays up after a row is chosen")
      let share = try await ctx.visibleControl("modal.screenShare.share", in: w, "Share")
      await E2EInput.click(at: NSPoint(x: share.midX, y: share.midY), in: w)
      try await ctx.waitUntil("the page has docs' picture and sound", timeout: 15) { meet.state.title == "Shared browser 1" }
      ctx.expectEqual(meet.state.screenShare?.sharedPage, docs.id, "the meeting reports docs as shared")

      // Both rows carry the mark; another page's row under the pointer offers Share this page instead.
      let meetTab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: meetID), "id")), "meet tab")
      let docsTab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: docsID), "id")), "docs tab")
      let boardTab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: boardID), "id")), "board tab")
      try await ctx.waitUntil("both rows marked", timeout: 5) {
        E2EViewFrames.frame("tabRow.screenShare.stop.\(meetTab.id.uuidString)", in: w) != nil
          && E2EViewFrames.frame("tabRow.screenShare.stop.\(docsTab.id.uuidString)", in: w) != nil
      }
      // The row's hover as the pointer gives it (the sidebar's own state: no real pointer needed in background mode).
      boardTab.liveState.sidebarHover = .row
      ctx.onCleanup { boardTab.liveState.sidebarHover = .none }
      let instead = try await ctx.visibleControl("tabRow.screenShare.instead.\(boardTab.id.uuidString)", in: w, "Share this page instead",
                                                 timeout: 5)
      ctx.capture(w, "screen-share-rows")
      await E2EInput.click(at: NSPoint(x: instead.midX, y: instead.midY), in: w)
      try await ctx.waitUntil("board shared instead", timeout: 10) { meet.state.screenShare?.sharedPage == board.id }
      ctx.expect(meetCards.current == nil && app.modals.current == nil, "switched without asking again")

      // Stop on the shared page's row ends the page's track.
      let stop = try await ctx.visibleControl("tabRow.screenShare.stop.\(boardTab.id.uuidString)", in: w, "board's Stop", timeout: 5)
      await E2EInput.click(at: NSPoint(x: stop.midX, y: stop.midY), in: w)
      try await ctx.waitUntil("the share ends", timeout: 10) { meet.state.screenShare == nil }
      ctx.expectEqual(try await ctx.js(meet, "window.__share.getVideoTracks()[0].readyState").string, "ended", "the page's track")
      ctx.expect(E2EViewFrames.frame("tabRow.screenShare.stop.\(boardTab.id.uuidString)", in: w) == nil, "the mark goes")
    }

    s.test("screen share picker: Don't allow refuses the page (NotAllowedError), nothing shared",
           timeout: 60, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      guard DewEngineBootstrap.screenSharePicker else { try ctx.envBlocked("no Chromium patch 0053 in this engine") }
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let ids = try await ctx.workspace(d, "Screen share refused", tree: [("meet", [])], urls: [try ctx.fixture("/nav/a.html")])
      let meetID = try ctx.unwrap(ids["meet"], "meet")
      try await ctx.clickRow(d, w, meetID)
      let meet = try await ctx.readyBrowser(d, w, meetID)
      ctx.onCleanup { app.cards.dismissAllInWindow() }
      // Asking for its own page (preferCurrentTab) is another kind of request to Chromium: Dew's question too.
      for ask in ["{video: true}", "{video: true, preferCurrentTab: true}"] {
        _ = try await ctx.js(meet, """
          (document.title = 'Asking', navigator.mediaDevices.getDisplayMedia(\(ask)).then(() => { document.title = 'Shared'; },
            e => { document.title = 'Refused ' + e.name; }), true)
          """, userGesture: true)
        let refuse = try await ctx.visibleControl("modal.screenShare.refuse", in: w, "Don't allow to \(ask)", timeout: 10)
        // A site's question takes no click or Return for a double-click interval after it comes up (the answer guard).
        await ctx.sleep(NSEvent.doubleClickInterval + 0.2)
        await E2EInput.click(at: NSPoint(x: refuse.midX, y: refuse.midY), in: w)
        try await ctx.waitUntil("\(ask) refused", timeout: 10) { meet.state.title == "Refused NotAllowedError" }
        ctx.expect(meet.state.screenShare == nil, "\(ask): nothing shared")
        try await ctx.waitUntil("the question goes", timeout: 5) { E2EViewFrames.frame("modal.screenShare.refuse", in: w) == nil }
      }
    }

    s.test("screen share picker: the asking page's own card: as the side page its pane grows to the whole picker, a window too small for it shows the list alone, a mini-window shows it over its page",
           timeout: 120, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      guard DewEngineBootstrap.screenSharePicker else { try ctx.envBlocked("no Chromium patch 0053 in this engine") }
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Screen share side", tree: [("main", []), ("meet", []), ("docs", [])],
                                      urls: [try ctx.fixture("/nav/a.html"), try ctx.fixture("/nav/b.html"), try ctx.fixture("/nav/c.html")])
      for id in [t["docs"], t["main"]] {
        try await ctx.clickRow(d, w, id)
        _ = try await ctx.readyBrowser(d, w, id)
      }
      let meetTab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: t["meet"]), "meet id")), "meet tab")
      app.actions.setSecondary(meetTab, in: try ctx.unwrap(app.currentWorkspace, "workspace"))
      let savedWidth = app.rightPanel.savedWidth
      let frameBefore = w.frame
      app.effects.setSplitScreen(open: true)
      ctx.onCleanup {
        app.cards.dismissAllInWindow()
        if meetTab.liveState.miniWindowID != nil { app.effects.returnFromMiniWindow(meetTab) }
        w.setFrame(frameBefore, display: true)
        app.rightPanel.width = savedWidth
        app.effects.setSplitScreen(open: false)
      }
      try await ctx.waitUntil("the meeting shows as the side page", timeout: 8) {
        d.e2eBrowser(tabID: t["meet"]).map { $0.view.window === w && !$0.state.isLoading } ?? false
      }
      let meet = try ctx.unwrap(d.e2eBrowser(tabID: t["meet"]), "meet's browser")
      app.rightPanel.width = RightPanelState.minWidth
      try await ctx.waitUntil("the side pane at its narrowest", timeout: 4) { app.rightPanel.temporaryWidth == nil
        && abs(app.rightPanel.width - RightPanelState.minWidth) < 0.5 }
      let meetCards = PageCards.presenter(for: meetTab.id)
      // The side pane as laid out: the page's container, not the page, which keeps its size while its pane grows for
      // the card and gives back (`BrowserContainerView.keepPageSize`).
      @MainActor func sidePane() -> NSRect {
        let pane = meet.view.superview ?? meet.view
        return pane.convert(pane.bounds, to: nil)
      }
      // The card's width as drawn: from its first row's left edge to its Share button's right edge (the list, the
      // picture beside it, the button row).
      @MainActor func cardSpan() -> CGFloat? {
        guard let row = E2EViewFrames.frame("modal.screenShare.page.0", in: w),
              let share = E2EViewFrames.frame("modal.screenShare.share", in: w) else { return nil }
        return share.maxX - row.minX
      }
      @MainActor func ask() async throws {
        _ = try await ctx.js(meet, "navigator.mediaDevices.getDisplayMedia({video: true}).catch(() => {}), true", userGesture: true)
        try await ctx.waitUntil("the meeting page's picker", timeout: 10) {
          if case .mediaCapture? = meetCards.current { return cardSpan() != nil }
          return false
        }
      }

      try await ctx.step("the side page asks: its pane grows for the whole picker, the list beside the picture") {
        try await ask()
        try await ctx.waitUntil("the panel grows for the picker", timeout: 6) {
          (app.rightPanel.temporaryWidth ?? 0) >= Metrics.modalWidthWide + 2 * PopupCardMetrics.margin
            || abs(app.rightPanel.width - app.rightPanel.maxWidth) < 0.5
        }
        try await ctx.waitUntil("the whole picker", timeout: 4) { (cardSpan() ?? 0) > Metrics.modalWidthWide - 80 }
        // The pane as laid out, not only the panel's target: the card is drawn at its width from its first frame and the
        // pane's edge clips it until the pane has grown to it.
        try await ctx.waitUntil("the side pane grown to the picker", timeout: 6) {
          sidePane().width >= min(Metrics.modalWidthWide + 2 * PopupCardMetrics.margin, app.rightPanel.maxWidth) - 8
        }
        try await Task.sleep(for: .milliseconds(300))
        ctx.capture(w, "screen-share-picker-side-grown")
        ctx.expect(app.modals.current == nil, "the page's own card, not the window's")
        meetCards.dismiss()
        try await ctx.waitUntil("answered, the person's width is back", timeout: 4) { app.rightPanel.temporaryWidth == nil }
      }

      try await ctx.step("a window too small to give the side pane the picker's width: the list alone") {
        let screen = try ctx.unwrap(w.screen?.visibleFrame, "screen")
        w.setFrame(NSRect(x: screen.minX + 40, y: screen.minY + 40, width: 900, height: min(760, screen.height - 80)), display: true)
        try await ctx.waitUntil("the side view's share under the picker's width", timeout: 4) {
          app.rightPanel.maxWidth < Metrics.modalWidthWide + 2 * PopupCardMetrics.margin
        }
        // The side pane settled at the smaller window's share (the give-back and the window's resize both over) before
        // the page asks: its right edge at the window's, its width steady.
        var last = NSRect.zero
        try await ctx.waitUntil("the side pane settled in the smaller window", timeout: 6) {
          let now = sidePane()
          defer { last = now }
          return app.rightPanel.temporaryWidth == nil && now.width > 0 && now == last
            && now.maxX <= (w.contentView?.bounds.width ?? 0) + 0.5
        }
        try await ask()
        try await ctx.waitUntil("the list alone, in a skinny card", timeout: 6) { (cardSpan() ?? .infinity) < Metrics.modalWidthWide - 160 }
        // Inside its pane with at least the narrow rule's 8 pt each side, once the pane has stopped moving.
        @MainActor func inside() -> Bool {
          guard let row = E2EViewFrames.frame("modal.screenShare.page.0", in: w),
                let share = E2EViewFrames.frame("modal.screenShare.share", in: w) else { return false }
          let p = sidePane()
          return row.minX >= p.minX + 8 && share.maxX <= p.maxX - 8
        }
        try await ctx.waitUntil("the list-only card inside the side pane", timeout: 6) { inside() }
        await ctx.sleep(0.4)
        let p = sidePane()
        ctx.expect(inside(), "the list-only card lies inside the side pane, its margins kept",
                   "pane \(p), first row \(String(describing: E2EViewFrames.frame("modal.screenShare.page.0", in: w))), share \(String(describing: E2EViewFrames.frame("modal.screenShare.share", in: w)))")
        ctx.capture(w, "screen-share-picker-list-only")
        meetCards.dismiss()
        w.setFrame(frameBefore, display: true)
      }

      // The needs-you hint itself (its card, Go to it) is checked in `ui/page cards: a site's question and an alert go
      // and come back`; here, the picker's part: noted as asked while its page showed nowhere, and back with its page.
      try await ctx.step("asked while its page shows nowhere: noted as unseen; shown again, the page has its picker, nothing answered") {
        app.effects.setSplitScreen(open: false)
        let mainTab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: t["main"]), "main id")), "main tab")
        let docsTab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: t["docs"]), "docs id")), "docs tab")
        app.goToTab(mainTab.id)
        try await ctx.waitUntil("the main page shows, the docs page nowhere", timeout: 6) {
          ctx.isDisplayed(d, w, t["main"]) && d.e2eBrowser(tabID: t["docs"])?.view.window == nil
        }
        let docsCards = PageCards.presenter(for: docsTab.id)
        let request = MockMediaCaptureRequest(origin: URL(string: "https://meet.google.com"), kinds: [.screenVideo])
        request.screenShare = ScreenShareOptions(excludesAskingPage: true)
        app.effects.present(mediaCapture: request, for: docsTab)
        try await ctx.waitUntil("the docs page's picker noted as asked while hidden", timeout: 5) {
          PageCards.unseenQuestions().contains { $0.tabID == docsTab.id }
        }
        ctx.expect(E2EViewFrames.frame("modal.screenShare.share", in: w) == nil, "no picker over the page shown")
        app.goToTab(docsTab.id)
        try await ctx.waitUntil("the docs page shows, its picker over it, no longer unseen", timeout: 6) {
          guard case .mediaCapture(let shown, _, _)? = docsCards.current else { return false }
          return ctx.isDisplayed(d, w, t["docs"]) && (shown as? WatchedMediaCaptureRequest)?.picker != nil
            && !PageCards.unseenQuestions().contains { $0.tabID == docsTab.id }
            && E2EViewFrames.frame("modal.screenShare.share", in: w) != nil
        }
        ctx.expect(request.allowed == nil && request.shared == nil, "showing the page answered nothing")
        await ctx.sleep(0.4)
        ctx.capture(w, "screen-share-picker-back-with-its-page")
        docsCards.dismiss()
      }

      try await ctx.step("the meeting in a mini-window asks: the picker over its page there") {
        app.effects.openInMiniWindow(meetTab)
        try await ctx.waitUntil("the meeting in its mini-window", timeout: 6) {
          meetTab.liveState.miniWindowID != nil && meet.view.window != nil && meet.view.window !== w
        }
        let mini = try ctx.unwrap(meet.view.window, "the mini-window")
        _ = try await ctx.js(meet, "navigator.mediaDevices.getDisplayMedia({video: true}).catch(() => {}), true", userGesture: true)
        try await ctx.waitUntil("the picker in the mini-window", timeout: 10) {
          if case .mediaCapture? = meetCards.current { return E2EViewFrames.frame("modal.screenShare.share", in: mini) != nil }
          return false
        }
        ctx.capture(mini, "screen-share-picker-mini-window")
        meetCards.dismiss()
      }
    }
  }
}
