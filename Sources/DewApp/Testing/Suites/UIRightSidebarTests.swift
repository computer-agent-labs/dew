#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Side Page starts the right sidebar. With the address on top, the stoplights stay on the left.
/// A side page opens between the main page and the sidebar. A floating sidebar overlays the page from the right.
extension UISuites {
  func addRightSidebarTests(_ s: E2ESuite) {
    s.test("sidebar on the right: Side Page controls and toolbar order", timeout: 90,
           requires: [.shellDriver, .fixtures, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      try await ctx.env.ensureForeground(w)
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let content = try ctx.unwrap(w.contentView, "window content")
      let savedLayout = E2ESidebarLayout(app.layout)
      let savedFocus = app.focus.focusMode
      let savedSidebarAddress = app.preferences.addressBarInSidebar
      let (savedFrame, savedButtons, savedPlacement) = (w.frame, app.preferences.buttonLayout, app.sidebarPlacement)
      let download = app.downloads.start(AccountDataSuites.RunningDownload())
      ctx.onCleanup {
        download.state = .cancelled
        app.downloads.clearInactive()
        if app.rightPanel.isShowingOrOpening { app.toggleSplitScreen() }
        app.setFocusMode(savedFocus)
        app.setBoolPreference(.addressBarInSidebar, savedSidebarAddress)
        app.sidebarPlacement = savedPlacement
        app.preferences.buttonLayout = savedButtons
        w.setFrame(savedFrame, display: true)
        savedLayout.restore(app.layout)
      }
      if app.rightPanel.isShowingOrOpening { app.toggleSplitScreen() }
      app.setBoolPreference(.addressBarInSidebar, false)
      app.preferences.buttonLayout = .standard
      app.layout.leftPanelWidth = Metrics.sidebarMaxWidth
      app.sidebarPlacement = .left
      try await PixelScreen.moveToTwoX(w, ctx)
      if let screen = w.screen {
        let width = min(w.frame.width, 1200)
        let x = min(w.frame.minX, max(screen.visibleFrame.minX, screen.visibleFrame.maxX - width - 380))
        w.setFrame(NSRect(x: x, y: w.frame.minY, width: width, height: w.frame.height), display: true)
      }
      app.setLeftPanel(showing: true, floating: false)
      let ids = try await ctx.workspace(d, "Sidebar placement", tree: [("main", [])], urls: [try ctx.fixture("/nav/a.html")])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == ids.ws }, "workspace")
      await d.e2eSelectWorkspace(id: ids.ws)
      let mainBrowser = try await ctx.readyBrowser(d, w, try ctx.unwrap(ids["main"], "main page"))
      await E2EInput.hover(to: NSPoint(x: content.bounds.midX, y: 100), in: w)

      @MainActor func button(_ name: String) -> NSRect? { E2EViewFrames.frame("topbar.\(name)", in: w) }
      @MainActor func topBarButton(_ name: String) -> TopBarButton? {
        E2EViewFrames.tagged("topbar.\(name)", in: w)?.view.superview as? TopBarButton
      }
      @MainActor func symbol(_ name: String) -> String? { topBarButton(name)?.symbol }
      @MainActor func mainCard() -> NSRect? { mainBrowser.view.superview.map { $0.convert($0.bounds, to: nil) } }
      @MainActor func downloadsDividerRect() -> NSRect? {
        guard let cluster = topBarButton("downloads")?.superview as? ButtonCluster,
              let layer = Mirror(reflecting: cluster).children.first(where: { $0.label == "downloadsDivider" })?.value as? CALayer,
              !layer.isHidden else { return nil }
        return cluster.convert(layer.frame, to: nil)
      }
      @MainActor func expectDownloadsDividerCentered(_ label: String, before next: String = "splitScreen") {
        guard let dl = button("downloads"), let following = button(next) else {
          ctx.expect(false, "\(label): downloads and \(next) frames found for divider check")
          return
        }
        guard let div = downloadsDividerRect() else {
          ctx.expect(false, "\(label): Downloads separator layer is present and visible")
          return
        }
        let gapCenter = (dl.maxX + following.minX) / 2
        ctx.expect(abs(div.width - 1) <= 0.5, "\(label): Downloads separator is 1 pt wide", NSStringFromRect(div))
        ctx.expect(abs(div.midX - gapCenter) <= 0.5, "\(label): Downloads separator is centered in the gap",
                   String(format: "div midX %.1f vs gap center %.1f (dl.maxX %.1f, next.minX %.1f)",
                          div.midX, gapCenter, dl.maxX, following.minX))
      }
      @MainActor func findHandle(_ view: NSView) -> SplitHandle? {
        if let handle = view as? SplitHandle { return handle }
        return view.subviews.lazy.compactMap(findHandle).first
      }
      let handle = try ctx.unwrap(findHandle(content), "Side Page handle view")
      @MainActor func handleShows() -> Bool { !handle.isHiddenOrHasHiddenAncestor && !handle.visibleRect.isEmpty }
      @MainActor func checkEvenSpacing(_ names: [String], label: String) {
        let frames = names.compactMap { name in button(name).map { (name, $0) } }
        ctx.expectEqual(frames.count, names.count, "\(label): all buttons found (\(names.joined(separator: ", ")))")
        guard frames.count == names.count, frames.count >= 2 else { return }
        let expectedPitch = Metrics.topBarButtonMaxWidth + TopBar.topBarButtonGap
        let pitches = zip(frames, frames.dropFirst()).map { $1.1.midX - $0.1.midX }
        for (i, pitch) in pitches.enumerated() {
          ctx.expect(abs(pitch - expectedPitch) <= 0.5,
                     "\(label): \(frames[i].0) → \(frames[i + 1].0) center distance is \(Int(expectedPitch)) pt",
                     String(format: "%.1f vs %.1f (pitches: %@)", pitch, expectedPitch, pitches.map { String(format: "%.1f", $0) }.joined(separator: ", ")))
        }
      }
      @MainActor func checkLeftStoplights(_ label: String) {
        let lights = E2EWindowHelpers.visibleStoplights(in: w)
        ctx.expectEqual(lights.count, 1, "\(label): one visible set of stoplights")
        if let close = lights.first?.first {
          ctx.expect(abs(close.minX - TopBar.cardStoplightsInset) <= 1, "\(label): stoplights on the left", NSStringFromRect(close))
        }
      }
      @MainActor func checkRightOrder(_ label: String, docked: Bool) {
        let names = ["splitScreen", "focusMode", "downloads", "sidebarToggle", "dewAgent"]
        let frames = names.compactMap { name in button(name).map { (name, $0) } }
        let order = frames.sorted { $0.1.minX < $1.1.minX }.map { $0.0 }
        ctx.expectEqual(order, names, "\(label): Side Page, Focus, Downloads, sidebar toggle, then Ask Dew")
        checkLeftStoplights(label)
        if let ask = button("dewAgent") {
          ctx.expect(ask.minX > content.bounds.midX, "\(label): Ask Dew is on the right")
          let inset = docked ? Metrics.appMargin : TopBar.edgeInset
          ctx.expect(abs(content.bounds.width - ask.maxX - inset) <= 1, "\(label): Ask Dew keeps the outer inset")
        } else {
          ctx.expect(false, "\(label): Ask Dew is present")
        }
        checkEvenSpacing(["focusMode", "downloads", "sidebarToggle"], label: label)
        ctx.expectEqual(symbol("splitScreen"), "panel.side.closed", "\(label): plus opens a side page")
        ctx.expectEqual(symbol("sidebarToggle"), docked ? "panel.right.open" : "panel.right.closed", "\(label): arrow follows sidebar state")
      }

      try await ctx.waitUntil("the left toolbar is laid out", timeout: 3) { button("downloads") != nil }
      try await E2EWindowHelpers.captureBothAppearances(ctx, w, "c14-left-downloads-divider")
      ctx.expectEqual(symbol("splitScreen"), "panel.side.closed", "left: plus opens a side page")
      checkEvenSpacing(["focusMode", "downloads", "splitScreen"], label: "left docked")
      expectDownloadsDividerCentered("left docked")
      // Person's own chosen icon still wins over the default split icon.
      _ = app.preferences.buttonLayout.setIcon(.emoji("🚀"), for: .toggleRightPanel)
      try await ctx.waitUntil("chosen icon wins on Side Page", timeout: 3) {
        topBarButton("splitScreen")?.chosen.icon == .emoji("🚀")
      }
      ctx.expectEqual(BarButtons.liveIcon(.splitScreen, app: app), CommandIcons.spec(.emoji("🚀")), "liveIcon honors the person's chosen icon")
      _ = app.preferences.buttonLayout.setIcon(nil, for: .toggleRightPanel)
      try await ctx.waitUntil("chosen icon cleared", timeout: 3) {
        topBarButton("splitScreen")?.chosen.icon == nil
      }
      ctx.expectEqual(BarButtons.liveIcon(.splitScreen, app: app), .symbol("panel.side.closed"),
                      "clearing chosen icon restores the split icon")
      for open in [false, true] {
        let glyph = IconGlyph.draw(.symbol(BarButtons.panelSymbol(open)), .init(fontSize: 16, size: 0, height: 0),
                                   cache: nil, offline: true, appearance: w.effectiveAppearance, scale: w.backingScaleFactor)
        ctx.expect(glyph?.frame.size == TopBarButton.panelSize, "a moved Side Page button draws the same panel glyph")
      }

      app.sidebarPlacement = .right
      try await ctx.waitUntil("the right sidebar is docked", timeout: 3) {
        E2EViewFrames.frame("sidebar.divider", in: w).map { $0.minX > content.bounds.midX } ?? false
      }
      try await E2EWindowHelpers.captureBothAppearances(ctx, w, "c-right-placement-docked")
      checkRightOrder("right docked", docked: true)
      expectDownloadsDividerCentered("right docked", before: "sidebarToggle")
      ctx.expect(!handleShows(), "the closed Side Page handle leaves the right sidebar's divider free")

      app.layout.leftPanelWidth = Metrics.sidebarMinWidth
      try await ctx.waitUntil("Side Page and the toggle both fit in the narrowest right sidebar", timeout: 3) {
        guard let column = E2EViewFrames.frame("sidebar", in: w), let page = button("splitScreen"),
              let toggle = button("sidebarToggle"), let ask = button("dewAgent") else { return false }
        return abs(column.width - Metrics.sidebarMinWidth) < 0.5 && column.minX <= page.minX
          && page.maxX < toggle.minX && toggle.maxX < ask.minX
      }
      app.layout.leftPanelWidth = Metrics.sidebarMaxWidth
      try await ctx.waitUntil("page controls return at full width", timeout: 3) { button("downloads") != nil }
      // The docked header's controls, from the column's left edge: the floating panel's header puts them the same way.
      let headerNames = ["splitScreen", "focusMode", "downloads", "sidebarToggle", "dewAgent"]
      try await self.windowAtRest(ctx, "the docked right column settled", in: w)
      let column = try ctx.unwrap(E2EViewFrames.frame("sidebar", in: w), "docked right column")
      var dockedHeader: [String: NSRect] = [:]
      for name in headerNames {
        dockedHeader[name] = try ctx.unwrap(button(name), "docked \(name)").offsetBy(dx: -column.minX, dy: 0)
      }

      // The same order holds when the controls move onto the page band.
      app.setLeftPanel(showing: false, floating: true)
      try await ctx.waitUntil("the right sidebar hidden", timeout: 3) { !app.layout.showLeftPanel }
      try await self.windowAtRest(ctx, "the right sidebar hidden, settled", in: w)
      try await E2EWindowHelpers.captureBothAppearances(ctx, w, "c-right-placement-hidden")
      checkRightOrder("right hidden", docked: false)
      expectDownloadsDividerCentered("right hidden", before: "sidebarToggle")
      let hiddenCard = try ctx.unwrap(mainCard(), "page card with right sidebar hidden")

      // Floating right sidebar panel revealed by real right-edge hover: its header is the docked header (Side Page,
      // Focus, Downloads, the toggle and Ask Dew where the docked column has them, from its edge), the stoplights stay
      // on the left, the page card does not move, and none of the panel's buttons is left on the page.
      for _ in 0..<3 where !app.layout.showLeftPanel {
        await E2EInput.hover(to: NSPoint(x: content.bounds.width - 0.5, y: content.bounds.midY), in: w)
        _ = await ctx.poll(timeout: 0.12) { app.layout.showLeftPanel }
      }
      try await ctx.waitUntil("the floating right sidebar is revealed by hover", timeout: 3) {
        app.layout.showLeftPanel && app.layout.leftPanelFloatingEnabled && app.edgeReveal.revealedByHover
          && (E2EViewFrames.frame("sidebar", in: w).map { $0.maxX <= content.bounds.width - ShellGeometry.floatingSidebarInset + 1 } ?? false)
      }
      try await self.windowAtRest(ctx, "the floating right sidebar out", in: w)
      let floatingCard = try ctx.unwrap(mainCard(), "page card with right sidebar floating")
      ctx.expect(floatingCard == hiddenCard, "right floating: page card stays stationary",
                 "\(NSStringFromRect(hiddenCard)) → \(NSStringFromRect(floatingCard))")
      if let panel = E2EViewFrames.frame("sidebar", in: w), let split = button("splitScreen") {
        checkLeftStoplights("right floating")
        ctx.expectEqual(E2EViewFrames.frames("topbar.splitScreen", in: w).count, 1, "right floating: one Side Page button")
        for name in headerNames {
          guard let docked = dockedHeader[name], let floating = button(name)?.offsetBy(dx: -panel.minX, dy: 0) else {
            ctx.expect(false, "right floating: \(name) shows in the panel's header")
            continue
          }
          ctx.expect(panel.contains(NSPoint(x: floating.midX + panel.minX, y: floating.midY)),
                     "right floating: \(name) is in the panel", NSStringFromRect(floating))
          ctx.expect(abs(floating.minX - docked.minX) <= 0.5 && abs(floating.width - docked.width) <= 0.5,
                     "right floating: \(name) sits where the docked header has it",
                     "docked \(NSStringFromRect(docked)), floating \(NSStringFromRect(floating)) (from each one's edge)")
        }
        try await E2EWindowHelpers.captureBothAppearances(ctx, w, "c15-right-floating-header")
        // Resting on Side Page in the panel keeps the hover-revealed panel out, and a click after a pause opens it.
        await E2EInput.hover(to: NSPoint(x: split.midX, y: split.midY), in: w)
        _ = await ctx.poll(timeout: 0.35) { !(app.layout.showLeftPanel && app.edgeReveal.revealedByHover) }
        ctx.expect(app.layout.showLeftPanel && app.edgeReveal.revealedByHover,
                   "right floating: resting on Side Page keeps the hover-revealed panel open")
        if let splitAfter = button("splitScreen") {
          ctx.expect(abs(splitAfter.minX - split.minX) <= 1.0, "right floating: Side Page stays put under the pointer",
                     "\(NSStringFromRect(split)) → \(NSStringFromRect(splitAfter))")
        }
        await E2EInput.click(at: NSPoint(x: split.midX, y: split.midY), in: w)
        // The side panel opens at the window's right edge, under the panel: the panel goes so it shows, and the pointer
        // still where the panel was doesn't bring it back (only the edge does).
        try await ctx.waitUntil("right floating: clicking Side Page in the panel opens Side Page and dismisses the panel over it", timeout: 3) {
          app.rightPanel.isShowingOrOpening && !app.layout.showLeftPanel
        }
        await E2EInput.hover(to: NSPoint(x: split.midX - 6, y: split.midY + 6), in: w)
        _ = await ctx.poll(timeout: 0.4) { app.layout.showLeftPanel || !app.rightPanel.isShowingOrOpening }
        ctx.expect(!app.layout.showLeftPanel && app.rightPanel.isShowingOrOpening,
                   "right floating: the panel stays away with the pointer where it was, and Side Page stays open")
        app.toggleSplitScreen()
        try await ctx.waitUntil("Side Page closes again", timeout: 3) { !app.rightPanel.isShowingOrOpening }
        // Moving off the panel onto the page hides it, and the buttons come back to the page's bar in the docked order.
        await E2EInput.hover(to: NSPoint(x: panel.minX - 200, y: 120), in: w)
        try await ctx.waitUntil("right floating: moving off the panel hides it", timeout: 3) {
          !app.layout.showLeftPanel
        }
        try await ctx.waitUntil("right floating: the buttons are back in the page's bar", timeout: 3) {
          (button("splitScreen").map { $0.maxX < content.bounds.width - 100 && $0.minX > panel.minX } ?? false)
            && button("dewAgent") != nil
        }
        try await self.windowAtRest(ctx, "the buttons back in the page's bar", in: w)
        checkRightOrder("right hidden again", docked: false)
        // Switching, with the panel out, to a workspace whose Side Page is open keeps the panel out: the side panel
        // comes with the switch, as any switch's pages do.
        let sideIDs = try await ctx.workspace(d, "Sidebar placement side", tree: [("main", [])], urls: [try ctx.fixture("/nav/b.html")])
        let sideWorkspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == sideIDs.ws }, "side workspace")
        await d.e2eSelectWorkspace(id: sideIDs.ws)
        _ = try ctx.unwrap(app.actions.createTab(in: sideWorkspace, url: try ctx.fixture("/nav/c.html"), switchToTab: true,
                                                 displayInSideView: true), "the side workspace's Side Page")
        try await ctx.waitUntil("the side workspace's Side Page opens", timeout: 5) {
          app.rightPanel.isShowingOrOpening && app.rightPanel.sideViewType == .sideWebView
        }
        await d.e2eSelectWorkspace(id: ids.ws)
        try await ctx.waitUntil("back on the first workspace, its side panel shut", timeout: 5) { !app.rightPanel.isShowingOrOpening }
        // Making the workspace showed the sidebar to lay out its rows: hidden again, so the edge brings it out.
        app.setLeftPanel(showing: false, floating: true)
        try await ctx.waitUntil("right floating: hidden before the edge brings it out again", timeout: 3) { !app.layout.showLeftPanel }
        for _ in 0..<3 where !app.layout.showLeftPanel {
          await E2EInput.hover(to: NSPoint(x: content.bounds.width - 0.5, y: content.bounds.midY), in: w)
          _ = await ctx.poll(timeout: 0.12) { app.layout.showLeftPanel }
        }
        try await ctx.waitUntil("the floating right sidebar is revealed by hover again", timeout: 3) {
          app.layout.showLeftPanel && app.edgeReveal.revealedByHover
        }
        await E2EInput.hover(to: NSPoint(x: panel.midX, y: content.bounds.midY), in: w)
        await ctx.sleep(0.3)  // the pointer rests on the panel before the switch
        await d.e2eSelectWorkspace(id: sideIDs.ws)
        try await ctx.waitUntil("switching to the side workspace opens its Side Page", timeout: 5) {
          app.rightPanel.isShowingOrOpening && app.rightPanel.sideViewType == .sideWebView
        }
        _ = await ctx.poll(timeout: 0.4) { !(app.layout.showLeftPanel && app.edgeReveal.revealedByHover) }
        ctx.expect(app.layout.showLeftPanel && app.edgeReveal.revealedByHover,
                   "right floating: switching to a workspace whose Side Page is open keeps the panel out")
        await d.e2eSelectWorkspace(id: ids.ws)
        await E2EInput.hover(to: NSPoint(x: panel.minX - 200, y: 120), in: w)
        if app.rightPanel.isShowingOrOpening { app.toggleSplitScreen() }
        app.setLeftPanel(showing: false, floating: true)
        try await ctx.waitUntil("right floating: back on the first workspace, the panel hidden", timeout: 3) {
          !app.layout.showLeftPanel && !app.rightPanel.isShowingOrOpening
        }
      } else {
        ctx.expect(false, "right floating: panel and Side Page frames found")
      }

      // The right sidebar and open Side Page have separate resize edges.
      app.setLeftPanel(showing: true, floating: false)
      app.setBoolPreference(.addressBarInSidebar, true)
      try await ctx.waitUntil("the sidebar hosts the address before the split", timeout: 4) {
        guard let column = E2EViewFrames.frame("sidebar", in: w), let address = button("titleArea") else { return false }
        return column.contains(address)
      }
      ctx.onCleanup { app.buttonEditing.done(refocus: false) }
      app.customizeButtons()
      try await ctx.waitUntil("customizing moves the address and window controls to the page", timeout: 4) {
        guard let column = E2EViewFrames.frame("sidebar", in: w), let address = button("titleArea"),
              address.maxX < column.minX else { return false }
        let lights = E2EWindowHelpers.visibleStoplights(in: w)
        return lights.count == 1 && lights[0].first?.minX == TopBar.cardStoplightsInset
      }
      app.buttonEditing.done(refocus: false)
      try await ctx.waitUntil("leaving customization restores the address and window controls to the sidebar", timeout: 4) {
        guard let column = E2EViewFrames.frame("sidebar", in: w), let address = button("titleArea"),
              column.contains(address) else { return false }
        let lights = E2EWindowHelpers.visibleStoplights(in: w)
        return lights.count == 1 && (lights[0].first?.minX ?? 0) > column.minX
      }
      let pin = try await ctx.probeExtension()
      let model = try ctx.unwrap(app.extensions?.model, "extensions")
      try await ctx.waitUntil("extension installed", timeout: 10) { model.installed.contains { $0.id == pin.id } }
      model.setPinned(pin.id, in: workspace.id, pinned: true)
      ctx.onCleanup { model.setPinned(pin.id, in: workspace.id, pinned: false) }
      let controls = ["topbar.dewAgent", "topbar.sidebarToggle", "topbar.splitScreen",
                      "extension.overflow.\(ids.ws)", "extension.pinned.\(ids.ws).\(pin.id)"]
      try await self.windowAtRest(ctx, "the pinned extension in the bar", in: w)
      let askBefore = try ctx.unwrap(button("dewAgent"), "Ask Dew before splitting")
      @MainActor func checkSplitHeader() throws {
        let ask = try ctx.unwrap(button("dewAgent"), "Ask Dew in the header")
        let toggle = try ctx.unwrap(button("sidebarToggle"), "sidebar toggle")
        let page = try ctx.unwrap(button("splitScreen"), "Side Page button")
        if app.sidebarPlacement == .right {
          ctx.expect(page.maxX <= toggle.minX && toggle.maxX <= ask.minX,
                     "Side Page precedes the toggle and Ask Dew in both docked and floating headers")
        }
        ctx.expect(abs(ask.midY - toggle.midY) <= 1 && abs(ask.midY - page.midY) <= 1,
                   "Ask Dew joins the action row when the pages have their own navigation")
      }
      ctx.capture(w, "sidebar-before-split")
      let side = try ctx.unwrap(app.actions.createTab(in: workspace, url: try ctx.fixture("/nav/c.html"), switchToTab: true,
                                                       displayInSideView: true), "side page")
      try await ctx.waitUntil("the Side Page opens and loads", timeout: 10) {
        guard let browser = d.e2eBrowser(tabID: side.id.uuidString) else { return false }
        return app.rightPanel.showing && browser.view.window === w && !browser.state.isLoading && browser.state.url != nil
      }
      try await ctx.waitUntil("the open split has its own handle", timeout: 4) { handleShows() }
      // The split keeps its width in the profile, and the drag below widens it: a launch on a profile an earlier launch
      // left wider starts near the split's widest (its share of the window), where the drag can't add 40 pt. Start at
      // the split's first width, as on a new profile.
      app.rightPanel.width = RightPanelState.initialWidth
      try await ctx.waitUntil("the split at its first width", timeout: 3) {
        abs(app.rightPanel.width - RightPanelState.initialWidth) < 0.5
      }
      try await self.windowAtRest(ctx, "the split at its first width, settled", in: w)
      let grip = handle.convert(handle.bounds, to: nil)
      let sidebarWidth = app.layout.savedLeftPanelWidth
      let splitWidth = app.rightPanel.width
      let from = NSPoint(x: grip.midX, y: grip.midY)
      await E2EInput.drag(from: from, to: NSPoint(x: from.x - 60, y: from.y), in: w, duration: 0.4)
      ctx.expect(app.rightPanel.width > splitWidth + 40 && app.layout.savedLeftPanelWidth == sidebarWidth,
                 "dragging between pages resizes the split alone",
                 "split \(splitWidth) -> \(app.rightPanel.width) (widest \(app.rightPanel.maxWidth)), sidebar \(sidebarWidth) -> \(app.layout.savedLeftPanelWidth)")
      ctx.capture(w, "sidebar-split-right")
      let main = try ctx.unwrap(app.mainPaneTab, "main tab")
      for target in [main, side] {
        workspace.liveState.focusedOn = target === main ? .primary : .secondary
        try await ctx.waitUntil("two independent page addresses and a focused sidebar address", timeout: 4) {
          guard let column = E2EViewFrames.frame("sidebar", in: w),
                let address = E2EViewFrames.frame("sidebar.address.titleBar", in: w),
                let first = button("titleArea"), let second = button("side.titleArea"),
                let back = button("back"), let sideBack = button("side.back") else { return false }
          return first.maxX < second.minX && second.maxX < column.minX && column.contains(address)
            && !column.intersects(back) && !column.intersects(sideBack)
            && E2EViewFrames.frame("sidebar.address.title.\(target.id)", in: w) != nil
            && button("title.\(main.id)") != nil && button("title.\(side.id)") != nil
        }
        try await self.windowAtRest(ctx, "the split's header settled", in: w)
        try checkSplitHeader()
        let ask = try ctx.unwrap(button("dewAgent"), "Ask Dew beside the stoplights")
        let light = try ctx.unwrap(button("trafficLights.close"), "right stoplight")
        ctx.expect(ask.midY > askBefore.midY && abs(light.minX - ask.maxX - 12) <= 1,
                   "Ask Dew moves up beside the stoplights")
        for id in controls.suffix(2) {
          let icon = try ctx.unwrap(E2EViewFrames.frame(id, in: w), id)
          ctx.expect(E2EViewFrames.frame("sidebar.address.titleBar", in: w)?.contains(icon) == true,
                     "the extension stays in the sidebar address")
        }
        ctx.capture(w, target === main ? "sidebar-dual-main" : "sidebar-dual-side")
      }
      for placement in [SidebarPlacement.right, .left] {
        app.sidebarPlacement = placement
        await E2EInput.hover(to: NSPoint(x: content.bounds.midX, y: 100), in: w)
        app.setFocusMode(true)
        try await self.windowAtRest(ctx, "focus mode on, settled", in: w)
        ctx.capture(w, "split-focus-hidden-\(placement.rawValue)")
        ctx.expect(button("back") != nil && button("side.back") != nil && button("button.arrow.clockwise") != nil
                   && button("side.button.arrow.clockwise") != nil, "both pages keep navigation and Reload in Focus")
        for id in controls {
          ctx.expect(E2EViewFrames.frame(id, in: w) == nil, "\(id) stays hidden with the sidebar in a split")
        }
        let ask = DewUIPointer.hiddenChrome("topbar.dewAgent", app: app)
        let back = DewUIPointer.hiddenChrome("topbar.back", app: app)
        ctx.expect(ask.sidebar && !ask.topBar && !back.sidebar && !back.topBar,
                   "a guide reveals Ask Dew in the sidebar without covering page navigation for Back")
        let edge = placement == .right ? content.bounds.width - 0.5 : 0.5
        for _ in 0..<3 where !app.layout.showLeftPanel {
          await E2EInput.hover(to: NSPoint(x: edge, y: content.bounds.midY), in: w)
          _ = await ctx.poll(timeout: 0.12) { app.layout.showLeftPanel }
        }
        try await ctx.waitUntil("the split reveals its sidebar actions on the \(placement.rawValue)", timeout: 4) {
          guard let column = E2EViewFrames.frame("sidebar", in: w) else { return false }
          return controls.allSatisfy { id in
            guard let rect = E2EViewFrames.frame(id, in: w) else { return false }
            return rect.midX > column.minX && rect.midX < column.maxX
          }
        }
        try await self.windowAtRest(ctx, "the split's sidebar out, settled", in: w)
        try checkSplitHeader()
        ctx.capture(w, "split-focus-shown-\(placement.rawValue)")
        app.setFocusMode(false)
        try await self.windowAtRest(ctx, "focus mode off, settled", in: w)
      }
      let address = try ctx.unwrap(button("side.titleArea"), "side address")
      let commands = try ctx.unwrap(E2EDrivers.commands, "commands")
      await E2EInput.click(at: CGPoint(x: address.midX, y: address.midY), in: w)
      try await ctx.waitUntil("the side address receives clicks above the window drag area", timeout: 3) {
        commands.e2eIsCommandBarOpen
      }
      E2ECommandDriver.system?.env.modals.dismiss()
      app.setBoolPreference(.addressBarInSidebar, false)
      try await ctx.waitUntil("the extra address is removed", timeout: 4) {
        E2EViewFrames.frame("sidebar.address.titleBar", in: w) == nil
      }

      app.sidebarPlacement = .left
      app.setLeftPanel(showing: true, floating: false)
      try await ctx.waitUntil("the left sidebar is docked again", timeout: 3) {
        E2EViewFrames.frame("sidebar.divider", in: w).map { $0.minX < content.bounds.midX } ?? false
      }
      try await E2EWindowHelpers.captureBothAppearances(ctx, w, "c-left-placement-open")
      checkEvenSpacing(["focusMode", "downloads", "splitScreen"], label: "left open")
      ctx.expectEqual(symbol("splitScreen"), "panel.side.open", "left open: minus closes a side page")
      ctx.expect(handleShows(), "the left placement still has the handle between the open pages")
      app.setBoolPreference(.addressBarInSidebar, true)
      try await ctx.waitUntil("the docked left sidebar mirrors the split again", timeout: 4) {
        E2EViewFrames.frame("sidebar.address.titleBar", in: w) != nil
      }
      try await self.windowAtRest(ctx, "the docked left sidebar settled", in: w)
      try checkSplitHeader()
      ctx.capture(w, "split-docked-left")
      app.toggleSplitScreen()
      try await ctx.waitUntil("closing the Side Page returns Ask Dew beside navigation", timeout: 4) {
        guard let ask = button("dewAgent"), let back = button("back"),
              let column = E2EViewFrames.frame("sidebar", in: w) else { return false }
        // In the column across, as the header's other controls are checked above: the header's rows sit over the column's
        // top, not inside its frame.
        let across = column.minX..<column.maxX
        return across.contains(ask.midX) && across.contains(back.midX) && abs(ask.midY - back.midY) <= 1
      }
      try await self.windowAtRest(ctx, "the sidebar after the split, settled", in: w)
      ctx.capture(w, "sidebar-after-split")
    }

    // In front: the drag from the right column starts from a press in the key window (the row never starts one from the
    // press that makes its window key, and a background run's window never is), and the title's click and the edge's
    // reveal below run too.
    s.test("sidebar on the right: docked beside the page, split screen between them, hidden past the right edge, floating from it",
           timeout: 90, requires: [.shellDriver, .fixtures, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.classicSidebarSwitchShown()
      try await ctx.env.ensureForeground(w)
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let layout = app.layout
      let panel = app.rightPanel
      let (floating, shown, wasShowing) = (layout.leftPanelFloatingEnabled, layout.showLeftPanel, panel.showing)
      let placement = app.sidebarPlacement
      ctx.onCleanup {
        if panel.showing != wasShowing { app.toggleSplitScreen() }
        app.setLeftPanel(showing: shown, floating: floating)
        app.sidebarPlacement = placement
      }
      let ids = try await ctx.workspace(d, "Right sidebar", tree: [("main", []), ("other", [])],
                                        urls: [try ctx.fixture("/nav/a.html"), try ctx.fixture("/nav/b.html")])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == ids.ws }, "workspace")
      await d.e2eSelectWorkspace(id: ids.ws)
      let mainID = try ctx.unwrap(ids["main"], "main page")
      if let main = workspace.tabs.first(where: { $0.id.uuidString == mainID }) { app.actions.goToTab(main) }
      let browser = try await ctx.readyBrowser(d, w, mainID)
      let width = try ctx.unwrap(w.contentView, "content view").bounds.width
      let height = try ctx.unwrap(w.contentView, "content view").bounds.height

      @MainActor func card() -> NSRect? { browser.view.superview.map { $0.convert($0.bounds, to: nil) } }
      @MainActor func sidebar() -> NSRect? { E2EViewFrames.frame("sidebar", in: w, pastLeftEdge: true) }
      func near(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) <= 1.5 }

      // Docked and shown, on the left first: the card starts after the column.
      app.setLeftPanel(showing: true, floating: false)
      app.sidebarPlacement = .left
      try await self.windowAtRest(ctx, "docked on the left, settled", in: w)
      let sidebarWidth = layout.savedLeftPanelWidth
      let leftCard = try ctx.unwrap(card(), "page card, sidebar on the left")
      ctx.expect(near(leftCard.minX, sidebarWidth + ShellGeometry.cardOutlineInset), "left: the card starts after the column",
                 NSStringFromRect(leftCard))

      // Moved to the right: the column ends at the window's right edge, the card starts at the margin and ends at it.
      app.sidebarPlacement = .right
      ctx.expect(layout.sidebarOnRight, "the window's layout follows the setting")
      try await ctx.waitUntil("the docked column is on the right", timeout: 3) {
        guard let f = sidebar() else { return false }
        return near(f.maxX, width) && near(f.minX, width - sidebarWidth)
      }
      let rightCard = try ctx.unwrap(card(), "page card, sidebar on the right")
      ctx.expect(near(rightCard.minX, ShellGeometry.margin + ShellGeometry.cardOutlineInset), "right: the card starts at the margin",
                 NSStringFromRect(rightCard))
      ctx.expect(near(rightCard.maxX, width - sidebarWidth - ShellGeometry.cardOutlineInset), "right: the card ends at the column",
                 NSStringFromRect(rightCard))
      ctx.expect(near(rightCard.width, leftCard.width), "the card keeps its width", "\(leftCard.width) → \(rightCard.width)")
      // The toggle heads the column; the workspace tiles are on the window's edge, to the right of the page list.
      let toggle = try ctx.unwrap(E2EViewFrames.frame("topbar.sidebarToggle", in: w), "sidebar toggle")
      ctx.expect(toggle.minX > width - sidebarWidth, "the sidebar's toggle heads its column", NSStringFromRect(toggle))
      // The page's title takes its click with the column's buttons heading the right end (their segment spans the bar).
      try await ctx.env.ensureForeground(w)
      if w.isKeyWindow, let title = E2EViewFrames.frame("topbar.title.\(mainID)", in: w) {
        let open = app.openCommandBar
        var asked: [UUID] = []
        app.openCommandBar = { request in if case .editURL(let id) = request.mode { asked.append(id) } }
        await E2EInput.click(at: NSPoint(x: title.midX, y: title.midY), in: w)
        try await ctx.waitUntil("a click on the page's title edits its address", timeout: 3) { asked.map(\.uuidString) == [mainID] }
        app.openCommandBar = open
      } else {
        ctx.log("the title's click isn't checked: \(w.isKeyWindow ? "no title" : "a background run's window isn't key")")
      }
      if !app.workspaceRow.isOn {
        let column = try ctx.unwrap(E2EViewFrames.frame("sidebar.workspaceColumn", in: w), "workspace column")
        let title = try ctx.unwrap(E2EViewFrames.frame("sidebar.workspaceTitle", in: w), "workspace title")
        ctx.expect(column.minX > title.maxX - 0.5 && column.maxX > width - Metrics.workspaceTilePitch - ShellGeometry.margin - 4,
                   "the workspace tiles are on the window's outer edge, the page list beside the page",
                   "tiles \(NSStringFromRect(column)), title \(NSStringFromRect(title))")
      }

      // The other workspace layout (the row, or the column): still docked on the right, beside the page.
      let rowWas = app.preferences.enableWorkspaceRow
      ctx.onCleanup {
        app.preferences.enableWorkspaceRow = rowWas
        app.workspaceRowSettingChanged()
      }
      app.preferences.enableWorkspaceRow = !rowWas
      app.workspaceRowSettingChanged()
      try await self.windowAtRest(ctx, "the other workspace layout, settled", in: w)
      let otherLayout = try ctx.unwrap(sidebar(), "sidebar in the other workspace layout")
      let otherTitle = try ctx.unwrap(E2EViewFrames.frame("sidebar.workspaceTitle", in: w), "workspace title, other layout")
      ctx.expect(near(otherLayout.maxX, width) && otherTitle.minX > width - sidebarWidth,
                 "\(app.workspaceRow.isOn ? "the workspace row" : "the workspace column"): the column on the right, its title in it",
                 "sidebar \(NSStringFromRect(otherLayout)), title \(NSStringFromRect(otherTitle))")
      app.preferences.enableWorkspaceRow = rowWas
      app.workspaceRowSettingChanged()
      try await self.windowAtRest(ctx, "the workspace layout back, settled", in: w)

      // Split screen: page, side page, then the column.
      let side = try ctx.unwrap(app.actions.createTab(in: workspace, url: try ctx.fixture("/nav/c.html"), switchToTab: true,
                                                      displayInSideView: true), "side page")
      try await ctx.waitUntil("the split screen shows the side page", timeout: 10) {
        panel.showing && d.e2eBrowser(tabID: side.id.uuidString)?.view.window === w
      }
      try await self.windowAtRest(ctx, "the split screen settled", in: w)
      let sideBrowser = try ctx.unwrap(d.e2eBrowser(tabID: side.id.uuidString), "side page's browser")
      let sideCard = try ctx.unwrap(sideBrowser.view.superview.map { $0.convert($0.bounds, to: nil) }, "side card")
      let mainCard = try ctx.unwrap(card(), "main card in split screen")
      ctx.expect(mainCard.maxX < sideCard.minX, "the side page is right of the main page",
                 "main \(NSStringFromRect(mainCard)), side \(NSStringFromRect(sideCard))")
      ctx.expect(sideCard.maxX <= width - sidebarWidth + 0.5, "the side card ends where the column starts", NSStringFromRect(sideCard))
      // The sidebar hidden and shown again with the side page up: the side card moves with the main card's edge, the
      // gutter between them the same at every pass of the main thread (moved by SwiftUI in a host of its own, it set off
      // a frame or more after the main card: overlapping it closing, leaving a hole opening). Where each view is, as
      // set this pass (frames and translations, not what Core Animation still shows).
      @MainActor func setX(_ view: NSView) -> CGFloat {
        var x = view.convert(view.bounds, to: nil).minX
        var up = view.superview
        while let v = up {
          x += v.layer?.sublayerTransform.m41 ?? 0
          up = v.superview
        }
        return x
      }
      let restGap = sideCard.minX - mainCard.maxX
      let worst = RightSidebarGutterTally()
      let watch = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.allActivities.rawValue, true, 0) { _, _ in
        MainActor.assumeIsolated {
          guard let main = browser.view.superview, let side = sideBrowser.view.superview, side.window === w else { return }
          worst.passes += 1
          let gap = setX(side) - main.convert(main.bounds, to: nil).maxX
          if abs(gap - restGap) > worst.off {
            worst.off = abs(gap - restGap)
            worst.at = String(format: "gap %.1f (at rest %.1f), sidebar %@", gap, restGap, layout.showLeftPanel ? "shown" : "hidden")
          }
        }
      }
      CFRunLoopAddObserver(CFRunLoopGetMain(), watch, .commonModes)
      for _ in 0..<2 {
        withAppAnimation(.fastSnap) { layout.toggleLeftPanel(focusMode: app.focus.focusMode) }
        try await self.windowAtRest(ctx, "the sidebar toggled, settled", in: w)
      }
      CFRunLoopRemoveObserver(CFRunLoopGetMain(), watch, .commonModes)
      ctx.expect(layout.showLeftPanel && layout.sidebarVisible, "the sidebar is back")
      ctx.expect(worst.off <= 1.5, "the side card keeps its gutter beside the main card as the sidebar hides and shows",
                 "\(worst.passes) passes, worst \(worst.at)")
      // The sidebar's buttons still head its column, the toggle on the outer edge (what's under the pointer there logged).
      if let toggle = E2EViewFrames.frame("topbar.sidebarToggle", in: w), let content = w.contentView {
        let hit = content.superview?.hitTest(NSPoint(x: toggle.midX, y: toggle.midY))
        ctx.log("split: toggle \(NSStringFromRect(toggle)), hit \(hit.map { "\(type(of: $0))" } ?? "none")")
        ctx.expect(toggle.minX > width - sidebarWidth, "in split screen the sidebar's toggle heads its column", NSStringFromRect(toggle))
      } else {
        ctx.expect(false, "in split screen the sidebar's toggle is on screen")
      }
      app.toggleSplitScreen()
      try await ctx.waitUntil("the split screen closes", timeout: 5) { !panel.showing }
      try await self.windowAtRest(ctx, "the split screen closed, settled", in: w)

      // Hidden: past the window's right edge (still mounted), the card across the window.
      app.setLeftPanel(showing: false, floating: true)
      try await ctx.waitUntil("hidden past the right edge", timeout: 3) { sidebar().map { $0.minX >= width } ?? false }
      ctx.expect(E2EViewFrames.frame("sidebar", in: w) == nil, "a hidden right sidebar isn't on screen to the anchors")
      // The card widens on the same motion: settled once it reaches the margin.
      try await ctx.waitUntil("hidden: the card reaches the margin", timeout: 3) {
        card().map { near($0.maxX, width - ShellGeometry.margin - ShellGeometry.cardOutlineInset) } ?? false
      }
      try await self.windowAtRest(ctx, "hidden: the card settled", in: w)
      let hiddenCard = try ctx.unwrap(card(), "page card, sidebar hidden")

      // Floating: revealed (by the right edge when the window is key, as the edge would otherwise), a panel over the page
      // 4 pt in from the right edge; the card doesn't move.
      if w.isKeyWindow {
        for _ in 0..<3 where !layout.showLeftPanel {
          await E2EInput.hover(to: NSPoint(x: width - 0.5, y: height / 2), in: w)
          _ = await ctx.poll(timeout: 0.12) { layout.showLeftPanel }
        }
        try await ctx.waitUntil("the right edge reveals the sidebar", timeout: 2) { layout.showLeftPanel }
      } else {
        ctx.log("revealed as the edge hover does (background run: the window isn't key)")
        withAppAnimation(.fastSnap) { layout.showLeftPanel = true }
      }
      try await ctx.waitUntil("the panel is in", timeout: 3) {
        sidebar().map { near($0.maxX, width - ShellGeometry.floatingSidebarInset) } ?? false
      }
      let floatingCard = try ctx.unwrap(card(), "page card under the panel")
      ctx.expect(floatingCard == hiddenCard, "the panel lies over the page; the card doesn't move",
                 "\(NSStringFromRect(hiddenCard)) → \(NSStringFromRect(floatingCard))")

      // Customize Buttons with the sidebar hidden: Ask Dew's row stays on the left with its own drop area.
      // (The pointer off the edge first: in a key window the edge revealed it, and left there it would again.)
      await E2EInput.hover(to: NSPoint(x: width / 2, y: height / 2), in: w)
      app.setLeftPanel(showing: false, floating: true)
      _ = await ctx.poll(timeout: 0.6) { !layout.showLeftPanel }
      try await self.windowAtRest(ctx, "the sidebar hidden, settled", in: w)
      ctx.log("before Customize Buttons: shown \(layout.showLeftPanel), visible \(layout.sidebarVisible)")
      app.customizeButtons()
      try await ctx.waitUntil("customizing", timeout: 3) { app.buttonEditing.isEditing && app.buttonEditing.barFrames[.sidebar] != nil }
      try await self.windowAtRest(ctx, "customizing, settled", in: w)
      let frames = app.buttonEditing.barFrames
      if let sidebarRow = frames[.sidebar] {
        for (place, frame) in frames where place != .sidebar {
          ctx.expect(!frame.intersects(sidebarRow), "the sidebar's drop area and the \(place.rawValue)'s don't meet",
                     "\(NSStringFromRect(sidebarRow)) / \(NSStringFromRect(frame))")
        }
        ctx.expect(sidebarRow.midX > width / 2, "the sidebar's buttons are at the right end of the bar", NSStringFromRect(sidebarRow))
      }
      app.buttonEditing.done(refocus: false)
      try await ctx.waitUntil("done customizing", timeout: 3) { !app.buttonEditing.isEditing }

      // Drag-to-split: a page dragged from the docked right column onto the page opens it in split screen, between the page
      // and the sidebar.
      app.setLeftPanel(showing: true, floating: false)
      try await self.windowAtRest(ctx, "docked on the right, settled", in: w)
      let otherID = try ctx.unwrap(ids["other"], "other page")
      let other = try ctx.unwrap(workspace.tabs.first { $0.id.uuidString == otherID }, "other page")
      let row = try ctx.unwrap(await ctx.rowFrame(d, otherID), "other page's row")
      ctx.expect(row.minX > width - sidebarWidth, "its row is in the right column", NSStringFromRect(row))
      let gesture = await E2EDragGesture.begin(at: NSPoint(x: row.midX, y: row.midY), in: w)
      await gesture.move(to: NSPoint(x: row.midX - 60, y: row.midY), duration: 0.2)
      try await ctx.waitUntil("the drop target opens over the page", timeout: 3) { panel.showHover }
      await gesture.move(to: NSPoint(x: width - sidebarWidth - 120, y: height / 2), duration: 0.3)
      await ctx.sleep(0.3)  // held over the page before the drop
      await gesture.release()
      try await ctx.waitUntil("dropped there, it's the side page", timeout: 5) { panel.showing && !panel.showHover && other.displayInSideView }
      try await self.windowAtRest(ctx, "the side page in, settled", in: w)
      if let sideView = d.e2eBrowser(tabID: otherID)?.view.superview {
        let f = sideView.convert(sideView.bounds, to: nil)
        ctx.expect(f.maxX <= width - sidebarWidth + 0.5, "the side card ends where the column starts", NSStringFromRect(f))
      }
      app.toggleSplitScreen()
      try await ctx.waitUntil("the split screen closes", timeout: 5) { !panel.showing }

      // A second window, its sidebar hidden, and the setting changed back and forth: each window's sidebar moves sides,
      // the hidden one past its new edge.
      if let second = app.services.windows.openNewWindow(presentsSearch: false), let w2 = second.window {
        ctx.onCleanup { w2.performClose(nil) }
        try await ctx.waitUntil("the second window shows", timeout: 3) { w2.isVisible }
        try await self.windowAtRest(ctx, "the second window settled", in: w2)
        second.setLeftPanel(showing: false, floating: true)
        try await self.windowAtRest(ctx, "the second window's sidebar hidden", in: w2)
        app.sidebarPlacement = .left
        ctx.expect(!second.layout.sidebarOnRight, "the second window's sidebar went left too")
        app.sidebarPlacement = .right
        ctx.expect(second.layout.sidebarOnRight, "and right again")
        try await self.windowAtRest(ctx, "the second window's sidebar moved back", in: w2)
        let hidden2 = E2EViewFrames.frame("sidebar", in: w2, pastLeftEdge: true)
        let w2Width = w2.contentView?.bounds.width ?? 0
        ctx.expect(hidden2.map { $0.minX >= w2Width } ?? false, "its hidden sidebar waits past the right edge",
                   hidden2.map(NSStringFromRect) ?? "none")
        w2.performClose(nil)
        _ = await ctx.poll(timeout: 2) { !w2.isVisible }
      } else {
        ctx.log("no second window (could not open one)")
      }

      // A small window: the sidebar floats, hidden past the right edge, and docks again once wide.
      let frameBefore = w.frame
      ctx.onCleanup { w.setFrame(frameBefore, display: true) }
      w.setFrame(NSRect(x: frameBefore.minX, y: frameBefore.minY, width: 900, height: frameBefore.height), display: true)
      try await ctx.waitUntil("a small window floats it", timeout: 3) { layout.isSmallWindow && layout.leftPanelFloatingEnabled }
      let smallWidth = try ctx.unwrap(w.contentView, "content view").bounds.width
      try await ctx.waitUntil("hidden past the right edge", timeout: 3) { sidebar().map { $0.minX >= smallWidth } ?? false }
      w.setFrame(frameBefore, display: true)
      try await ctx.waitUntil("wide again, it docks on the right", timeout: 3) {
        !layout.leftPanelFloatingEnabled && (sidebar().map { near($0.maxX, width) } ?? false)
      }
    }

    s.test("sidebar on the right and hidden: Side Page controls fold without moving Ask Dew or the sidebar toggle",
           timeout: 90, requires: [.shellDriver, .fixtures, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      try await ctx.env.ensureForeground(w)
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let layout = app.layout
      let panel = app.rightPanel
      let (floating, shown, wasShowing, wasWidth, wasSideViewType, placement) = (
        layout.leftPanelFloatingEnabled, layout.showLeftPanel, panel.showing, panel.width, panel.sideViewType, app.sidebarPlacement)
      let (savedFrame, savedSidebarWidth, savedButtons) = (w.frame, layout.savedLeftPanelWidth, app.preferences.buttonLayout)
      var runningDownload: AccountDataSuites.RunningDownload?
      ctx.onCleanup {
        if let dl = runningDownload {
          dl.cancel()
          app.downloads.clearInactive()
        }
        if panel.extensionSidePanelID != nil { panel.hideExtensionSidePanel() }
        panel.sideViewType = wasSideViewType
        if panel.isShowingOrOpening != wasShowing { app.toggleSplitScreen() }
        panel.width = wasWidth
        layout.leftPanelWidth = savedSidebarWidth
        app.preferences.buttonLayout = savedButtons
        w.setFrame(savedFrame, display: true)
        app.setLeftPanel(showing: shown, floating: floating)
        app.sidebarPlacement = placement
      }
      try await PixelScreen.moveToTwoX(w, ctx)
      app.preferences.buttonLayout = .standard
      let ids = try await ctx.workspace(d, "Right sidebar fold", tree: [("main", [])], urls: [try ctx.fixture("/theme/cream.html")])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == ids.ws }, "workspace")
      await d.e2eSelectWorkspace(id: ids.ws)
      let mainBrowser = try await ctx.readyBrowser(d, w, try ctx.unwrap(ids["main"], "main page"))
      let side = try ctx.unwrap(app.actions.createTab(in: workspace, url: try ctx.fixture("/nav/a.html"), switchToTab: true,
                                                      displayInSideView: true), "side page")
      try await ctx.waitUntil("the side page opens and loads its first history entry", timeout: 15) {
        guard panel.showing, let browser = d.e2eBrowser(tabID: side.id.uuidString) else { return false }
        return browser.view.window === w && !browser.state.isLoading && browser.state.url?.path == "/nav/a.html"
      }
      let sideBrowser = try ctx.unwrap(d.e2eBrowser(tabID: side.id.uuidString), "side browser")
      try await ctx.loadFixture(sideBrowser, "/theme/night.html")
      try await ctx.waitUntil("the side page shows its title, Back history, and opposite band color", timeout: 20) {
        panel.showing && side.drawnTitle == "Theme night" && side.liveState.canGoBack
          && PaneToolbarTint.main(app, palette: app.palette).colorScheme == .light
          && PaneToolbarTint.side(app, palette: app.palette).colorScheme == .dark
      }
      app.sidebarPlacement = .right
      app.setLeftPanel(showing: false, floating: true)
      @MainActor func frame(_ name: String) -> NSRect? { E2EViewFrames.frame("topbar.\(name)", in: w) }
      @MainActor func cardRect(_ browser: BrowserHandle) -> NSRect? {
        browser.view.superview.map { $0.convert($0.bounds, to: nil) }
      }
      panel.width = 240
      // The page controls fold into the side page's row's "…" (one "…" for the row), all but the side page's button.
      // (The side row may have a "…" of its own already: wait for the bar laid out with the sidebar on the right.)
      try await ctx.waitUntil("the page controls need an overflow menu", timeout: 3) {
        guard let more = frame("side.overflow.titleBar"), let toggle = frame("sidebarToggle") else { return false }
        return frame("focusMode") == nil && toggle.minX > more.maxX
      }
      let more = try ctx.unwrap(frame("side.overflow.titleBar"), "the side row's overflow")
      let split = try ctx.unwrap(frame("splitScreen"), "the side page's button")
      let ask = try ctx.unwrap(frame("dewAgent"), "Ask Dew")
      let toggle = try ctx.unwrap(frame("sidebarToggle"), "sidebar toggle")
      ctx.expect(frame("overflow.topBar") == nil, "the page controls draw no \"…\" of their own beside the side row's")
      ctx.expect(more.maxX < min(split.minX, toggle.minX) && toggle.maxX < ask.minX,
                 "the row's overflow, then the side page's button and the sidebar toggle, then Ask Dew",
                 "… \(NSStringFromRect(more)), side page \(NSStringFromRect(split)), toggle \(NSStringFromRect(toggle)), Ask Dew \(NSStringFromRect(ask))")
      ctx.expect(frame("overflow.sidebar") == nil, "the sidebar row does not fold at a narrow Side Page width")

      panel.width = 520
      try await ctx.waitUntil("the page controls fit again", timeout: 3) {
        frame("focusMode") != nil && frame("splitScreen") != nil
      }
      ctx.expectEqual(frame("dewAgent"), ask, "Ask Dew stays in place as the Side Page widens")
      ctx.expectEqual(frame("sidebarToggle"), toggle, "the toggle stays in place as the Side Page widens")

      // A floating right sidebar's header is the docked header (2026-12-14): Side Page, Focus, Downloads, the toggle, Ask
      // Dew and any "…" sit where the docked column has them at the same width, measured from each one's left edge, and
      // fold the same way when it's narrow. As on the left, the page's bar keeps its own where they are, faded out under
      // the panel, and nothing in the page's row moves.
      w.setFrame(NSRect(x: w.frame.minX, y: w.frame.minY, width: 1200, height: max(w.frame.height, 760)), display: true)
      let dl = AccountDataSuites.RunningDownload()
      _ = app.downloads.start(dl)
      runningDownload = dl
      let content = try ctx.unwrap(w.contentView, "window content")
      let headerNames = ["splitScreen", "focusMode", "downloads", "sidebarToggle", "dewAgent", "overflow.topBar", "overflow.sidebar"]
      @MainActor func header(in surface: NSRect) -> [String: NSRect] {
        var out: [String: NSRect] = [:]
        for name in headerNames {
          // Across the surface (the docked column's frame starts under the top bar, the panel's at the window's top). The
          // one found (the panel's own while it shows: the bar's faded under it register first).
          if let f = E2EViewFrames.frame("topbar.\(name)", in: w), f.midX >= surface.minX && f.midX <= surface.maxX {
            out[name] = f.offsetBy(dx: -surface.minX, dy: 0)
          }
        }
        return out
      }
      @MainActor func dockedHeader(width: CGFloat) async throws -> [String: NSRect] {
        layout.leftPanelWidth = width
        app.setLeftPanel(showing: true, floating: false)
        // Narrow, Downloads may be folded into the header's "…": the toggle and Ask Dew are there at any width.
        try await ctx.waitUntil("the right sidebar docks at \(Int(width)) pt", timeout: 3) {
          (E2EViewFrames.frame("sidebar", in: w).map { abs($0.width - width) <= 0.5 } ?? false)
            && frame("sidebarToggle") != nil && frame("dewAgent") != nil
        }
        try await self.windowAtRest(ctx, "docked at \(Int(width)) pt, settled", in: w)
        let column = try ctx.unwrap(E2EViewFrames.frame("sidebar", in: w), "docked right column")
        let found = header(in: column)
        try await hidden(width: 315)
        return found
      }
      /// Hidden floating at `width` (setting a width shows the sidebar, so it's hidden again after).
      @MainActor func hidden(width: CGFloat) async throws {
        layout.leftPanelWidth = width
        app.setLeftPanel(showing: false, floating: true)
        await E2EInput.hover(to: NSPoint(x: content.bounds.midX - 200, y: content.bounds.midY), in: w)
        try await ctx.waitUntil("the right sidebar hides at \(Int(width)) pt", timeout: 3) { !layout.showLeftPanel }
        try await self.windowAtRest(ctx, "hidden at \(Int(width)) pt, settled", in: w)
      }
      @MainActor func hoverRevealRight() async throws {
        if !layout.showLeftPanel { rowAtRest = readRow() }
        for _ in 0..<3 where !layout.showLeftPanel {
          await E2EInput.hover(to: NSPoint(x: content.bounds.width - 0.5, y: content.bounds.midY), in: w)
          _ = await ctx.poll(timeout: 0.12) { layout.showLeftPanel }
        }
        try await ctx.waitUntil("floating right panel revealed by hover", timeout: 3) {
          layout.showLeftPanel && layout.leftPanelFloatingEnabled && app.edgeReveal.revealedByHover
            && (E2EViewFrames.frame("sidebar", in: w).map { $0.maxX <= content.bounds.width - ShellGeometry.floatingSidebarInset + 1 } ?? false)
        }
        try await self.windowAtRest(ctx, "the floating right panel out", in: w)
      }
      /// The floating panel's header's own controls, read from its views (the bar's under it stay registered while faded).
      @MainActor func panelHeaderControls(in surface: NSRect) -> [String: NSRect] {
        var out: [String: NSRect] = [:]
        func find(_ v: NSView, in header: Bool) {
          let inHeader = header || v is PanelHeader
          if inHeader, !v.isHiddenOrHasHiddenAncestor, let id = (v as? TopBarButton)?.accessibilityIdentifier(),
             id.hasPrefix("topbar."), headerNames.contains(String(id.dropFirst("topbar.".count))) {
            out[String(id.dropFirst("topbar.".count))] = v.convert(v.bounds, to: nil).offsetBy(dx: -surface.minX, dy: 0)
          }
          for sub in v.subviews { find(sub, in: inHeader) }
        }
        if let root = content.superview { find(root, in: false) }
        return out
      }
      /// How much of `view` is drawn now: its layers' presentation opacities, multiplied up to the window's.
      @MainActor func drawnOpacity(_ view: NSView) -> Float {
        if view.isHiddenOrHasHiddenAncestor { return 0 }
        var opacity: Float = 1
        var layer = view.layer
        while let l = layer { opacity *= (l.presentation() ?? l).opacity; layer = l.superlayer }
        return opacity
      }
      @MainActor func checkFloatingHeader(_ label: String, docked: [String: NSRect]) {
        guard let panelRect = E2EViewFrames.frame("sidebar", in: w) else {
          ctx.expect(false, "\(label): floating panel found")
          return
        }
        let floating = panelHeaderControls(in: panelRect)
        ctx.expectEqual(Set(floating.keys), Set(docked.keys), "\(label): the panel's header shows what the docked header does")
        for (name, want) in docked {
          guard let got = floating[name] else { continue }
          ctx.expect(abs(got.minX - want.minX) <= 0.5 && abs(got.width - want.width) <= 0.5,
                     "\(label): \(name) sits where the docked header has it",
                     "docked \(NSStringFromRect(want)), floating \(NSStringFromRect(got)) (from each one's left edge)")
        }
        // The bar's own page buttons stay where they rest, faded out under the panel, as on the left.
        func barButtons(_ v: NSView, under header: Bool, into list: inout [NSView]) {
          if v is PanelHeader { return }
          if let id = (v as? TopBarButton)?.accessibilityIdentifier(), ["topbar.splitScreen", "topbar.focusMode", "topbar.downloads"].contains(id),
             v.window === w { list.append(v) }
          for sub in v.subviews { barButtons(sub, under: header, into: &list) }
        }
        var bar: [NSView] = []
        if let root = content.superview { barButtons(root, under: false, into: &bar) }
        for button in bar where button.convert(button.bounds, to: nil).minY > content.bounds.height - 70 {
          let f = button.convert(button.bounds, to: nil)
          ctx.expect(drawnOpacity(button) < 0.05, "\(label): the bar's \(button.accessibilityIdentifier()) is faded out under the panel",
                     String(format: "opacity %.2f at %@", drawnOpacity(button), NSStringFromRect(f)))
        }
      }
      /// The page's row where it rests with the panel hidden (`rowAtRest`, read just before each reveal): the panel shows
      /// over it, and it doesn't move.
      var rowAtRest: [String: NSRect] = [:]
      @MainActor func readRow() -> [String: NSRect] {
        var out: [String: NSRect] = [:]
        for id in ["topbar.titleBar", "topbar.side.titleBar"] { out[id] = E2EViewFrames.frame(id, in: w) }
        return out
      }
      @MainActor func checkRowStays(_ label: String) {
        let now = readRow()
        for (id, was) in rowAtRest {
          guard let still = now[id] else { continue }
          ctx.expect(abs(still.minX - was.minX) <= 0.5 && abs(still.width - was.width) <= 0.5,
                     "\(label): the page's row stays where it rests under the panel", "\(id) \(NSStringFromRect(was)) → \(NSStringFromRect(still))")
        }
      }
      let wide = try await dockedHeader(width: 315)
      let narrow = try await dockedHeader(width: Metrics.sidebarMinWidth)

      // 1. Side 520: the panel leaves part of Side uncovered; Side's row ends at the panel's edge.
      panel.width = 520
      try await hoverRevealRight()
      try await E2EWindowHelpers.captureBothAppearances(ctx, w, "c15-right-floating-side520")
      checkFloatingHeader("floating right + Side 520", docked: wide)
      checkRowStays("floating right + Side 520")

      // 2. Side 240: the panel covers Side; Main's row ends at the panel's edge, or at Main's own.
      panel.width = 240
      try await ctx.waitUntil("Side 240 settled with floating right panel", timeout: 3) {
        (cardRect(sideBrowser).map { $0.width <= 240 } ?? false) && layout.showLeftPanel
      }
      try await self.windowAtRest(ctx, "Side 240, settled", in: w)
      try await E2EWindowHelpers.captureBothAppearances(ctx, w, "c15-right-floating-side240")
      checkFloatingHeader("floating right + Side 240", docked: wide)

      // 3. Narrow window (640 pt): the header doesn't change with the window.
      w.setFrame(NSRect(x: w.frame.minX, y: w.frame.minY, width: 640, height: w.frame.height), display: true)
      try await ctx.waitUntil("window narrowed to 640 pt", timeout: 3) { abs(content.bounds.width - 640) <= 2 }
      try await hoverRevealRight()
      checkFloatingHeader("narrow window, floating right + Side 240", docked: wide)
      await E2EInput.hover(to: NSPoint(x: 100, y: 120), in: w)
      try await ctx.waitUntil("floating right panel hides when pointer leaves", timeout: 3) { !layout.showLeftPanel }

      // 4. The narrowest sidebar: the header folds as the docked one does at that width (Ask Dew compact first, then the
      // page's buttons into its "…"), inside the panel.
      w.setFrame(NSRect(x: w.frame.minX, y: w.frame.minY, width: 1200, height: w.frame.height), display: true)
      try await ctx.waitUntil("window restored to 1200 pt", timeout: 3) { abs(content.bounds.width - 1200) <= 2 }
      try await hidden(width: Metrics.sidebarMinWidth)
      try await hoverRevealRight()
      try await E2EWindowHelpers.captureBothAppearances(ctx, w, "c16-right-floating-narrowest")
      checkFloatingHeader("floating right, narrowest sidebar", docked: narrow)
      checkRowStays("floating right, narrowest sidebar")
      await E2EInput.hover(to: NSPoint(x: 100, y: 120), in: w)
      try await ctx.waitUntil("floating right panel hides again", timeout: 3) { !layout.showLeftPanel }
      try await hidden(width: 315)

      // 5. Side 470: Side's Back keeps its room and takes a real click while the panel is out.
      @MainActor func waitUntilQuiet(timeout: TimeInterval, _ check: @MainActor () -> Bool) async -> Bool {
        await ctx.poll(timeout: timeout, interval: 0.05) { check() }
      }
      panel.width = 470
      try await ctx.waitUntil("Side 470", timeout: 3) {
        cardRect(sideBrowser).map { abs($0.width - (470 - ShellGeometry.margin)) <= 6 } ?? false
      }
      try await hoverRevealRight()
      try await E2EWindowHelpers.captureBothAppearances(ctx, w, "c16-right-floating-side470")
      checkFloatingHeader("floating right + Side 470", docked: wide)
      checkRowStays("floating right + Side 470")
      let backRect = try ctx.unwrap(frame("side.back"), "floating right + Side 470: Side Back frame")
      let backView = E2EViewFrames.tagged("topbar.side.back", in: w)?.view.superview
      let backHit = content.superview?.hitTest(NSPoint(x: backRect.midX, y: backRect.midY))
      ctx.expect(backHit != nil && backView != nil && (backHit === backView || backHit!.isDescendant(of: backView!)),
                 "floating right + Side 470: Side Back button takes hits while floating panel is revealed",
                 "back \(NSStringFromRect(backRect)), hit \(backHit.map { "\(type(of: $0))" } ?? "none")")
      await E2EInput.click(at: NSPoint(x: backRect.midX, y: backRect.midY), in: w, holdFor: 0.02)
      let wentBack = await waitUntilQuiet(timeout: 3) { side.url?.path == "/nav/a.html" }
      ctx.expect(wentBack, "floating right + Side 470: real click on Side Back navigates back while floating panel is revealed",
                 "url \(side.url?.absoluteString ?? "nil")")

      // 6. Side Home at 470 pt: the same header.
      panel.sideViewType = .home
      try await ctx.waitUntil("Side Home shown at 470 pt", timeout: 3) {
        panel.showing && panel.sideViewType == .home && !app.splitScreenShowsSideTab
      }
      // Shown by its edge again if the switch to Side Home let it go, then held out by the pointer on it while it's read.
      for _ in 0..<2 {
        if !layout.showLeftPanel || E2EViewFrames.frame("sidebar", in: w) == nil {
          await E2EInput.hover(to: NSPoint(x: 100, y: 120), in: w)
          _ = await ctx.poll(timeout: 1.5) { !layout.showLeftPanel }
          try await hoverRevealRight()
        }
        if let panelRect = E2EViewFrames.frame("sidebar", in: w) {
          await E2EInput.hover(to: NSPoint(x: panelRect.midX, y: panelRect.midY), in: w)
        }
        _ = await ctx.poll(timeout: 0.3) { !layout.showLeftPanel || E2EViewFrames.frame("sidebar", in: w) == nil }
        if layout.showLeftPanel && E2EViewFrames.frame("sidebar", in: w) != nil { break }
      }
      checkFloatingHeader("floating right + Side Home 470", docked: wide)
      try await E2EWindowHelpers.captureBothAppearances(ctx, w, "c17-right-floating-side470-home")

      // 7. An extension's side panel: its title keeps its room before the panel's edge.
      if app.extensions != nil {
        panel.showExtensionSidePanel("e2e-side-panel")
        try await ctx.waitUntil("extension side panel title shown at 470 pt", timeout: 3) {
          panel.extensionSidePanelID == "e2e-side-panel" && E2EViewFrames.frame("extension.sidePanel.title", in: w) != nil
        }
        if !layout.showLeftPanel { try await hoverRevealRight() }
        try await self.windowAtRest(ctx, "the extension side panel settled", in: w)
        checkFloatingHeader("floating right + extension side panel 470", docked: wide)
        if let extTitle = E2EViewFrames.frame("extension.sidePanel.title", in: w),
           let panelRect = E2EViewFrames.frame("sidebar", in: w) {
          ctx.expect(extTitle.width >= Metrics.topBarButtonMaxWidth,
                     "floating right + extension side panel 470: the title keeps its room in the bar",
                     "title \(NSStringFromRect(extTitle)), panel \(NSStringFromRect(panelRect))")
        }
        panel.hideExtensionSidePanel()
        try await ctx.waitUntil("extension side panel closed", timeout: 3) { panel.extensionSidePanelID == nil }
      }
    }

    // F4: the sidebar toggle stays inside its segment's moving content layer across Right <-> Left switches, so the
    // inline right toggle hides/reveals with the top bar and the returning left toggle stays above the drag surface
    // and receives genuine clicks.
    s.test("sidebar on the right: inline toggle hides with top bar and Right to Left toggle stays clickable",
           timeout: 90, requires: [.shellDriver, .fixtures, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      try await ctx.env.ensureForeground(w)
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let content = try ctx.unwrap(w.contentView, "window content")
      let savedLayout = E2ESidebarLayout(app.layout)
      let (savedPlacement, savedAutoHide) = (app.sidebarPlacement, app.preferences.enableAutoHideTopBar)
      ctx.onCleanup {
        app.setBoolPreference(.enableAutoHideTopbar, savedAutoHide)
        app.sidebarPlacement = savedPlacement
        savedLayout.restore(app.layout)
      }
      let ids = try await ctx.workspace(d, "RightLeftToggle", tree: [("main", [])], urls: [try ctx.fixture("/nav/a.html")])
      await d.e2eSelectWorkspace(id: ids.ws)
      _ = try await ctx.readyBrowser(d, w, try ctx.unwrap(ids["main"], "main page"))
      app.setBoolPreference(.enableAutoHideTopbar, false)
      app.sidebarPlacement = .left
      app.setLeftPanel(showing: true, floating: false)
      try await self.windowAtRest(ctx, "docked on the left, settled", in: w)

      @MainActor func toggleView() -> NSView? {
        E2EViewFrames.tagged("topbar.sidebarToggle", in: w)?.view.superview
      }

      // 1. Switch to Right and hide the column -> inline right toggle lives inside `mainSegment.content`.
      app.sidebarPlacement = .right
      app.setLeftPanel(showing: false, floating: true)
      try await ctx.waitUntil("F4: right inline toggle shown", timeout: 3) {
        guard let f = E2EViewFrames.frame("topbar.sidebarToggle", in: w) else { return false }
        return f.minX > content.bounds.midX
      }
      try await self.windowAtRest(ctx, "F4: the right inline toggle settled", in: w)
      let inlineToggle = try ctx.unwrap(toggleView(), "inline right sidebar toggle view")
      ctx.expect(inlineToggle.superview?.superview is TopBarSegment,
                 "F4: inline right toggle lives inside mainSegment's moving content")

      // Hide the top bar (auto-hide on, pointer down in page): inline toggle hides with mainSegment.content.
      app.setBoolPreference(.enableAutoHideTopbar, true)
      await E2EInput.hover(to: NSPoint(x: content.bounds.midX, y: 120), in: w)
      try await ctx.waitUntil("F4: inline right toggle hides with mainSegment", timeout: 3) {
        inlineToggle.isHiddenOrHasHiddenAncestor
      }
      // Reveal the top bar again: inline toggle returns and a genuine click opens the right sidebar.
      app.setBoolPreference(.enableAutoHideTopbar, false)
      try await ctx.waitUntil("F4: inline right toggle reveals with mainSegment", timeout: 3) {
        !inlineToggle.isHiddenOrHasHiddenAncestor && E2EViewFrames.frame("topbar.sidebarToggle", in: w) != nil
      }
      let inlineRect = try ctx.unwrap(E2EViewFrames.frame("topbar.sidebarToggle", in: w), "revealed inline toggle")
      await E2EInput.click(at: NSPoint(x: inlineRect.midX, y: inlineRect.midY), in: w)
      try await ctx.waitUntil("F4: genuine click on revealed inline right toggle opens right sidebar", timeout: 3) {
        app.layout.showLeftPanel
      }
      try await self.windowAtRest(ctx, "F4: the right sidebar open, settled", in: w)

      // With no page band, the right header is the only place clear of web content.
      app.setBoolPreference(.enableAutoHideTopbar, true)
      await E2EInput.hover(to: NSPoint(x: content.bounds.midX, y: 120), in: w)
      for floating in [false, true] {
        app.setLeftPanel(showing: true, floating: floating)
        try await ctx.waitUntil("right header keeps one set of stoplights while the top bar hides (floating: \(floating))", timeout: 4) {
          let lights = E2EWindowHelpers.visibleStoplights(in: w)
          return !app.chrome.topBarShowing && app.layout.leftPanelFloatingEnabled == floating
            && lights.count == 1 && (lights[0].first?.minX ?? 0) > content.bounds.midX
        }
      }
      app.setBoolPreference(.enableAutoHideTopbar, false)
      try await ctx.waitUntil("revealing the bar returns the stoplights to the left", timeout: 4) {
        let lights = E2EWindowHelpers.visibleStoplights(in: w)
        return app.chrome.topBarShowing && lights.count == 1 && lights[0].first?.minX == TopBar.cardStoplightsInset
      }

      // 2. Switch Right -> Left, hide the left column with top bar visible: toggle returns inside `leftSegment.content`
      // above `leftChrome`, and a genuine click beside the traffic lights opens the left column.
      app.sidebarPlacement = .left
      app.setLeftPanel(showing: false, floating: true)
      try await ctx.waitUntil("F4: returning left toggle shown beside traffic lights", timeout: 3) {
        guard let f = E2EViewFrames.frame("topbar.sidebarToggle", in: w) else { return false }
        return f.maxX < content.bounds.midX && !app.layout.showLeftPanel
      }
      try await self.windowAtRest(ctx, "F4: the left toggle settled", in: w)
      let leftToggle = try ctx.unwrap(toggleView(), "returning left sidebar toggle view")
      let leftContent = try ctx.unwrap(leftToggle.superview, "left toggle superview")
      ctx.expect(leftContent.superview is TopBarSegment,
                 "F4: returning left toggle lives inside leftSegment's moving content")
      if let chrome = leftContent.subviews.first(where: { $0.accessibilityIdentifier() == "topbar.dragStrip.left" }),
         let toggleIdx = leftContent.subviews.firstIndex(where: { $0 === leftToggle }),
         let chromeIdx = leftContent.subviews.firstIndex(where: { $0 === chrome }) {
        ctx.expect(toggleIdx > chromeIdx, "F4: returning left toggle sits above leftChrome drag surface")
      } else {
        ctx.expect(false, "F4: leftChrome and sidebarToggle are siblings in leftSegment.content")
      }
      let leftRect = try ctx.unwrap(E2EViewFrames.frame("topbar.sidebarToggle", in: w), "returning left toggle rect")
      await E2EInput.click(at: NSPoint(x: leftRect.midX, y: leftRect.midY), in: w)
      try await ctx.waitUntil("F4: genuine click on returning left toggle opens left sidebar", timeout: 3) {
        app.layout.showLeftPanel
      }
    }

    s.test("sidebar on the right: Side-page actions use the split icon and respect command icon overrides",
           timeout: 90, requires: [.shellDriver, .fixtures, .foreground, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      try await ctx.env.ensureForeground(w)
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let savedButtons = app.preferences.buttonLayout
      let savedPeek = app.preferences.peekPinnedPageLinks
      let (wasSideType, wasSideShowing) = (app.rightPanel.sideViewType, app.rightPanel.showing)
      let ids = try await ctx.workspace(d, "Side-page icons", tree: [("page", [])], urls: [try ctx.fixture("/popup/links.html")])
      let pageID = try ctx.unwrap(ids["page"], "page")
      let tab = try ctx.unwrap(UUID(uuidString: pageID).flatMap(app.findTab), "page tab")
      @MainActor func closeOverlayCard() {
        if case .popup(let handle, _)? = app.cards.top {
          app.runtime.closePopup(handle)
          app.cards.topList.dismissPopup(browserID: handle.id)
        }
        if let list = PageCards.existingPresenter(for: tab.id), case .popup(let handle, _)? = list.current {
          app.runtime.closePopup(handle)
          list.dismissPopup(browserID: handle.id)
        }
      }
      ctx.onCleanup {
        closeOverlayCard()
        tab.pinned = false
        app.preferences.peekPinnedPageLinks = savedPeek
        app.preferences.buttonLayout = savedButtons
        app.rightPanel.showing = false
        app.rightPanel.sideViewType = wasSideType
        if wasSideShowing { app.rightPanel.showing = true }
        await d.e2eDeleteWorkspace(id: ids.ws)
      }
      try await PixelScreen.moveToTwoX(w, ctx)
      app.preferences.buttonLayout = .standard
      app.preferences.peekPinnedPageLinks = true
      if app.rightPanel.isShowingOrOpening { app.toggleSplitScreen() }
      await d.e2eSelectWorkspace(id: ids.ws)
      let browser = try await ctx.readyBrowser(d, w, pageID, fixtureReady: false)
      try await ctx.loadFixture(browser, "/popup/links.html")

      // 1. Command palette row & shortcut listing: Send page to side and Open link as side page use the split icon,
      // and Send page to side honors a command override.
      ctx.expectEqual(env.row(.sendToSideView)?.icon, .symbol("rectangle.split.2x1"),
                      "command palette: Send page to side uses the split icon")
      ctx.expectEqual(env.row(.openLinkInSplitScreen)?.icon, .symbol("rectangle.split.2x1"),
                      "shortcut listing: Open link as side page uses the split icon")
      _ = app.preferences.buttonLayout.setIcon(.emoji("🚀"), for: .sendToSideView)
      ctx.expectEqual(env.row(.sendToSideView)?.icon, CommandIcons.spec(.emoji("🚀")),
                      "command palette: Send page to side honors a command icon override")
      _ = app.preferences.buttonLayout.setIcon(nil, for: .sendToSideView)

      // 1b. Page context menu: "Shift to Side page" uses the split icon by default and honors .sendToSideView's
      // command icon override (both SF Symbol and emoji), while "Shift to Main area" keeps its own glyph (2026-12-07).
      @MainActor func shiftMenuItem(for targetTab: BrowserTab) -> DewMenuItem? {
        TabRowMenu.items(for: targetTab, app: app).first {
          $0.title == "Shift to Side page" || $0.title == "Shift to Main area"
        }
      }
      if let item = shiftMenuItem(for: tab) {
        ctx.expectEqual(item.title, "Shift to Side page", "page context menu: main page offers Shift to Side page")
        ctx.expectEqual(item.systemImage, "rectangle.split.2x1", "page context menu: Shift to Side page uses the split icon")
        ctx.expect(item.image == nil, "page context menu: default Shift to Side page uses system symbol")
      } else {
        ctx.expect(false, "page context menu: Shift to Side page item found")
      }
      _ = app.preferences.buttonLayout.setIcon(.symbol("star.fill"), for: .sendToSideView)
      if let item = shiftMenuItem(for: tab) {
        ctx.expectEqual(item.systemImage, "star.fill", "page context menu: SF Symbol override wins on Shift to Side page")
        ctx.expect(item.image == nil, "page context menu: SF Symbol override uses system symbol")
      }
      _ = app.preferences.buttonLayout.setIcon(.emoji("🚀"), for: .sendToSideView)
      if let item = shiftMenuItem(for: tab) {
        ctx.expect(item.systemImage == nil && item.image != nil,
                   "page context menu: emoji override renders an image on Shift to Side page")
        let built = Menus.menu([item]).items.first
        ctx.expect(built?.image === item.image, "page context menu: built NSMenuItem carries the override image")
      }
      let wasSide = tab.displayInSideView
      tab.displayInSideView = true
      if let item = shiftMenuItem(for: tab) {
        ctx.expectEqual(item.title, "Shift to Main area", "page context menu: side page offers Shift to Main area")
        ctx.expectEqual(item.systemImage, "rectangle.lefthalf.inset.fill",
                        "page context menu: Shift to Main area keeps its own glyph despite .sendToSideView override")
      }
      tab.displayInSideView = wasSide
      _ = app.preferences.buttonLayout.setIcon(nil, for: .sendToSideView)
      if let item = shiftMenuItem(for: tab) {
        ctx.expectEqual(item.systemImage, "rectangle.split.2x1",
                        "page context menu: clearing override restores the split icon")
        ctx.expect(item.image == nil, "page context menu: clearing override clears custom image")
      }

      @MainActor func waitBrief(_ check: @MainActor () -> Bool) async -> Bool {
        await ctx.poll(timeout: 2, interval: 0.1) { check() }
      }

      // 2. Empty Side view's "Send page to side" row uses the split icon and honors an override.
      app.rightPanel.sideViewType = .home
      app.rightPanel.showing = true
      try await ctx.waitUntil("Side home shows Send page to side", timeout: 4) {
        E2EViewFrames.frame("sideView.home.sendToSide", in: w) != nil
      }
      try await self.windowAtRest(ctx, "Side home settled", in: w)
      try await E2EWindowHelpers.captureBothAppearances(ctx, w, "c14-sidehome-send-to-side")
      if let row = E2EViewFrames.tagged("sideView.home.sendToSide", in: w)?.view.superview {
        let iconName = Mirror(reflecting: row).children.first { $0.label == "icon" }?.value as? String
        ctx.expectEqual(iconName, "rectangle.split.2x1", "Side home: Send page to side uses the split icon")
        _ = app.preferences.buttonLayout.setIcon(.emoji("🚀"), for: .sendToSideView)
        let applied = await waitBrief {
          (Mirror(reflecting: row).children.first { $0.label == "chosenIcon" }?.value as? IconSpec) == CommandIcons.spec(.emoji("🚀"))
        }
        ctx.expect(applied, "Side home: Send page to side picks up command icon override")
        _ = app.preferences.buttonLayout.setIcon(nil, for: .sendToSideView)
      } else {
        ctx.expect(false, "Side home: Send page to side row found")
      }
      app.rightPanel.showing = false
      try await ctx.waitUntil("Side home closed", timeout: 3) { !app.rightPanel.showing }

      // 3. Peek's "Open as side page" button uses the split icon and honors a command icon override.
      tab.pinned = true
      tab.pinnedURL = tab.url
      await E2EInput.click(at: try await ctx.windowPoint(for: "#blank", handle: browser), in: w)
      try await ctx.waitUntil("Peek shows Open as side page", timeout: 8) {
        E2EViewFrames.frame("peek.sendToSide", in: w) != nil
      }
      try await self.windowAtRest(ctx, "the Peek settled", in: w)
      try await E2EWindowHelpers.captureBothAppearances(ctx, w, "c14-peek-send-to-side")
      if let peekButton = E2EViewFrames.tagged("peek.sendToSide", in: w)?.view.superview {
        let symbolName = Mirror(reflecting: peekButton).children.first { $0.label == "symbol" }?.value as? String
        ctx.expectEqual(symbolName, "rectangle.split.2x1", "Peek: Open as side page uses the split icon")
        _ = app.preferences.buttonLayout.setIcon(.emoji("🚀"), for: .sendToSideView)
        let applied = await waitBrief {
          guard let btn = E2EViewFrames.tagged("peek.sendToSide", in: w)?.view.superview else { return false }
          return (Mirror(reflecting: btn).children.first { $0.label == "chosen" }?.value as? CommandIcon) == .emoji("🚀")
        }
        ctx.expect(applied, "Peek: Open as side page picks up command icon override")
        _ = app.preferences.buttonLayout.setIcon(nil, for: .sendToSideView)
      } else {
        ctx.expect(false, "Peek: Open as side page button found")
      }
      closeOverlayCard()
      tab.pinned = false
      try await ctx.waitUntil("Peek closed", timeout: 4) { E2EViewFrames.frame("peek.sendToSide", in: w) == nil }

      // 4. Pop-up's "Open as side page" button uses the split icon and honors a command icon override.
      try await ctx.loadFixture(browser, "/popup/opener.html")
      try await ctx.waitForJS(browser, "window.__ready === true", timeout: 20)
      _ = try await ctx.js(browser, "(document.getElementById('open-manual').click(), true)", userGesture: true)
      try await ctx.waitUntil("Pop-up shows Open as side page", timeout: 8) {
        E2EViewFrames.frame("popup.sendToSide", in: w) != nil
      }
      try await self.windowAtRest(ctx, "the pop-up settled", in: w)
      try await E2EWindowHelpers.captureBothAppearances(ctx, w, "c14-popup-send-to-side")
      if let popupButton = E2EViewFrames.tagged("popup.sendToSide", in: w)?.view.superview as? TopBarButton {
        ctx.expectEqual(popupButton.symbol, "rectangle.split.2x1", "Pop-up: Open as side page uses the split icon")
        _ = app.preferences.buttonLayout.setIcon(.emoji("🚀"), for: .sendToSideView)
        let applied = await waitBrief { popupButton.chosen.icon == .emoji("🚀") }
        ctx.expect(applied, "Pop-up: Open as side page picks up command icon override")
        _ = app.preferences.buttonLayout.setIcon(nil, for: .sendToSideView)
        let cleared = await waitBrief { popupButton.chosen.icon == nil }
        ctx.expect(cleared, "Pop-up: clearing override restores default icon")
      } else {
        ctx.expect(false, "Pop-up: Open as side page button found")
      }
      closeOverlayCard()
    }

    // In front: the edge reveals only in the key window. The pointer stops at the screen's last column, so a window
    // pushed a few points past the screen's edge is revealed from there, up to `pastScreenEdgeReach`; further past, or
    // with a display beyond that takes the pointer on, its own edge (off screen) is the only one.
    s.test("sidebar edge past the screen: a window up to 10 pt past reveals from the screen's edge, further past it doesn't",
           timeout: 120, requires: [.shellDriver, .foreground]) { ctx in
      let (_, w) = try await ctx.shell()
      try await ctx.env.ensureForeground(w)
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let layout = app.layout
      let savedLayout = E2ESidebarLayout(layout)
      let (savedFrame, savedPlacement, savedAddress) = (w.frame, app.sidebarPlacement, app.preferences.addressBarInSidebar)
      ctx.onCleanup {
        app.setBoolPreference(.addressBarInSidebar, savedAddress)
        app.sidebarPlacement = savedPlacement
        savedLayout.restore(layout)
        w.setFrame(savedFrame, display: true)
      }
      app.setBoolPreference(.addressBarInSidebar, false)
      let screens = NSScreen.screens
      /// Whether a display goes on past `screen`'s edge on that side, anywhere along `rows` (screen y).
      func displayBeyond(_ screen: NSRect, right: Bool, rows: ClosedRange<CGFloat>) -> Bool {
        screens.contains { o in
          let f = o.frame
          return (right ? abs(f.minX - screen.maxX) < 1 : abs(f.maxX - screen.minX) < 1) && f.maxY > rows.lowerBound && f.minY < rows.upperBound
        }
      }
      /// Hidden and floating, the pointer away from both edges.
      @MainActor func hide() async throws {
        await E2EInput.hover(to: NSPoint(x: w.frame.width / 2, y: w.frame.height / 2), in: w)
        app.setLeftPanel(showing: false, floating: true)
        try await ctx.waitUntil("the sidebar hidden", timeout: 3) { !layout.showLeftPanel }
        try await self.windowAtRest(ctx, "the sidebar hidden, settled", in: w)
      }
      /// The window put `past` points past `screen`'s edge (negative: short of it), the pointer rested on the screen's
      /// last column there, as a person's pointer stops (short of it: on the window's own last column, as before, so the
      /// real pointer stays on the window): whether the sidebar came in.
      @MainActor func reveals(_ screen: NSScreen, right: Bool, past: CGFloat) async throws -> Bool {
        try await hide()
        let f = screen.frame, vis = screen.visibleFrame
        let size = NSSize(width: min(1000, vis.width - 120), height: min(700, vis.height - 40))
        let x = right ? f.maxX + past - size.width : f.minX - past
        w.setFrame(NSRect(x: x, y: vis.minY + 20, width: size.width, height: size.height), display: true)
        try await self.windowAtRest(ctx, "the window placed", in: w)
        let edge = past < 0 ? w.frame : f
        let last = NSPoint(x: right ? edge.maxX - 1 / screen.backingScaleFactor : edge.minX, y: w.frame.midY)
        let p = w.convertPoint(fromScreen: last)
        for _ in 0..<3 where !layout.showLeftPanel {
          await E2EInput.hover(to: p, in: w)
          _ = await ctx.poll(timeout: 0.12) { layout.showLeftPanel }
        }
        let shown = await ctx.poll(timeout: 0.9) { layout.showLeftPanel && app.edgeReveal.revealedByHover }
        ctx.log("\(right ? "right" : "left"), window \(past) pt past the screen's edge (\(NSStringFromRect(w.frame)) on \(NSStringFromRect(f))), pointer \(p.x) in the window: revealed \(shown)")
        return shown
      }
      var ran = 0
      for right in [true, false] {
        app.sidebarPlacement = right ? .right : .left
        try await self.windowAtRest(ctx, "the sidebar on the \(right ? "right" : "left")", in: w)
        let side = right ? "right" : "left"
        guard let screen = screens.first(where: { !displayBeyond($0.frame, right: right, rows: $0.visibleFrame.minY...$0.visibleFrame.maxY) }) else {
          ctx.log("\(side): every display has another past its \(side) edge")
          continue
        }
        ran += 1
        for past in [0, 1, 4, CGFloat(EdgeRevealController.pastScreenEdgeReach)] as [CGFloat] {
          let shown = try await reveals(screen, right: right, past: past)
          ctx.expect(shown, "\(side): a window \(past) pt past the screen's edge reveals from it")
        }
        for past in [12, 40] as [CGFloat] {
          let shown = try await reveals(screen, right: right, past: past)
          ctx.expect(!shown, "\(side): a window \(past) pt past the screen's edge stays hidden")
        }
        let short = try await reveals(screen, right: right, past: -8)
        ctx.expect(short, "\(side): a window short of the screen's edge reveals from its own, as before")
        // A display beyond: the pointer goes on to it, so the screen's edge is no edge, and the window's is the one.
        if let near = screens.first(where: { displayBeyond($0.frame, right: right, rows: $0.visibleFrame.minY...$0.visibleFrame.maxY) }) {
          let shown = try await reveals(near, right: right, past: 4)
          ctx.expect(!shown, "\(side): with a display beyond, the screen's edge doesn't reveal it")
        }
      }
      if ran == 0 { throw E2EEnvBlocked(description: "no display with a free edge to push the pointer against") }
      try await hide()
    }
  }
}

/// The side card's gutter as the sidebar hides and shows (`addRightSidebarTests`): the worst pass off its gutter at rest.
@MainActor private final class RightSidebarGutterTally {
  var off: CGFloat = 0
  var at = ""
  var passes = 0
}
