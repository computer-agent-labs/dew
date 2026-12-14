#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// The sidebar's bottom: no footer. Sync is automatic, and Dew's commands are in Lazy Search (the top bar over the
/// sidebar is the magnifier only): its Commands row (every Dew command) and ⌘K open the Command Line, ⌘K on the cheat
/// sheet and feedback. What's last in the page column ends level with the workspace column's last tile (All
/// workspaces, under Quick and Agents): a pinned New Page row, Main's or the split screen's, or the update
/// card, which pushes the list up. The workspace title is above the first page (at a page row's size, more space to
/// the favorites and the first page than between pages, the pinned extensions at its right end); a click on it opens
/// Workspace Settings, where the name and icon are edited.
extension UISuites {
  func addSidebarBottomTests(_ s: E2ESuite) {
    let shell: Set<E2ERequirement> = [.shellDriver, .fixtures]

    s.test("sidebar address: the address stays inset and a collapse enters Focus mode", requires: [.fixtures, .shellDriver, .foreground, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let c = try ctx.unwrap(E2EDrivers.commands, "command driver")
      let layout = E2ESidebarLayout(app.layout)
      let oldFocus = app.focus.focusMode
      let side = app.sidebarPlacement
      let old = app.preferences.addressBarInSidebar
      let oldAutoHide = app.preferences.enableAutoHideTopBar
      let look = app.colorScheme
      let showURL = app.preferences.showURLInTitleBar
      ctx.onCleanup {
        E2ECommandDriver.system?.env.modals.dismiss()
        app.setBoolPreference(.addressBarInSidebar, old)
        app.setBoolPreference(.enableAutoHideTopbar, oldAutoHide)
        app.setBoolPreference(.showUrlInTitleBar, showURL)
        app.colorScheme = look
        app.sidebarPlacement = side
        app.setFocusMode(oldFocus)
        layout.restore(app.layout)
      }
      let t = try await ctx.workspace(d, "Address", tree: [("Example", [])], urls: [try ctx.fixture("/nav/b.html")])
      try await ctx.env.ensureForeground(w)
      try await ctx.clickRow(d, w, t["Example"])
      let browser = try await ctx.readyBrowser(d, w, t["Example"])
      app.setLeftPanel(showing: true, floating: false)
      app.layout.leftPanelWidth = Metrics.sidebarDefaultWidth
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
      app.setBoolPreference(.showUrlInTitleBar, true)
      app.sidebarPlacement = .right
      try await ctx.waitUntil("right sidebar", timeout: 5) { (frame("sidebar")?.midX ?? 0) > w.frame.width / 2 }
      await ctx.sleep(0.5)
      ctx.capture(w, "sidebar-address-before")
      let env = try ctx.unwrap(app.commandSystem?.env, "commands")
      env.modals.present(.accountPreferences(.appearance))
      let choice = try await ctx.visibleControl("preferences.addressBar.sidebar", in: w, "Sidebar card", scrollingIn: "preferences.appearance.list")
      await E2EInput.click(at: CGPoint(x: choice.midX, y: choice.midY), in: w)
      try await ctx.waitUntil("selected sidebar card", timeout: 4) { app.preferences.addressBarInSidebar }
      await ctx.sleep(0.4)
      ctx.capture(w, "sidebar-address-settings")
      env.modals.dismiss()
      let model = try ctx.unwrap(app.extensions?.model, "extensions")
      let wsID = try ctx.unwrap(UUID(uuidString: t.ws), "workspace")
      let pin = try await ctx.probeExtension()
      try await ctx.waitUntil("extension installed", timeout: 10) { model.installed.contains { $0.id == pin.id } }
      model.setPinned(pin.id, in: wsID, pinned: true)
      ctx.onCleanup { model.setPinned(pin.id, in: wsID, pinned: false) }
      for position in [SidebarPlacement.left, .right] {
        app.sidebarPlacement = position
        try await ctx.waitUntil("address is inside the sidebar", timeout: 5) {
          guard let area = frame("topbar.titleArea"), let column = frame("sidebar") else { return false }
          guard let back = frame("topbar.back"), let toggle = frame("topbar.sidebarToggle") else { return false }
          let navOK = back.minY >= area.maxY && back.maxY <= toggle.minY
          return navOK && area.width > 32 && column.contains(area) && (column.midX > w.frame.width / 2) == (position == .right)
        }
        await ctx.sleep(0.4)
        let geometry = ShellGeometry(.shell(of: app, windowSize: w.frame.size))
        ctx.expect(!geometry.showsTopBarMainSegment && !geometry.input.topBarDocked, "the page has no top bar")
        if position == .right {
          let toggle = try ctx.unwrap(frame("topbar.sidebarToggle"), "right toggle")
          ctx.expect(frame("topbar.focusMode") == nil, "collapse replaces the Focus button")
          let split = try ctx.unwrap(frame("topbar.splitScreen"), "side page in right sidebar")
          let ask = try ctx.unwrap(frame("topbar.dewAgent"), "Ask Dew in right sidebar")
          let closeLight = try ctx.unwrap(frame("topbar.trafficLights.close"), "stoplight in right sidebar")
          ctx.expect(split.maxX < toggle.minX && toggle.maxX < closeLight.minX,
                     "Side Page comes before the sidebar toggle and stoplights")
          let reload = try ctx.unwrap(frame("topbar.button.arrow.clockwise"), "reload")
          ctx.expect(abs(ask.midY - reload.midY) <= 1 && ask.minX > reload.maxX, "Ask Dew follows navigation on its own row")
          let puzzle = try ctx.unwrap(frame("extension.overflow.\(t.ws)"), "extensions")
          ctx.expect(frame("topbar.titleBar")?.contains(puzzle) == true, "extensions are inside the address field")
        }
        ctx.capture(w, "sidebar-address-\(position.rawValue)")
      }
      for position in [SidebarPlacement.right, .left] {
        app.sidebarPlacement = position
        app.layout.leftPanelWidth = Metrics.sidebarDefaultWidth
        await ctx.sleep(0.4)
        let divider = try ctx.unwrap(frame("sidebar.divider"), "resize handle")
        let direction: CGFloat = position == .right ? 1 : -1
        let from = NSPoint(x: divider.midX + direction * 2, y: divider.midY)
        let to = NSPoint(x: from.x + direction * 120, y: from.y)
        let list = try ctx.unwrap(app.dragController.tabList?.container, "page list")
        var tableWidths = Set<CGFloat>()
        let probe = PageFrameProbe(page: browser.view)
        probe.start()
        let regions = MainWindow.dragRegionRebuilds
        let layouts = SidebarCellCounters.rootLayouts
        let layoutTime = SidebarCellCounters.rootLayoutMs
        let hoverTime = SidebarCellCounters.hoverMs
        var widths: [CGFloat] = []
        await E2EInput.drag(from: from, to: to, in: w, duration: 0.8, hz: 240, holdAtEnd: 0, easing: .linear) { _, _ in
          if app.sidebar.liveResizeWidth != nil { tableWidths.insert(list.main.scroll.frame.width) }
          if let width = app.sidebar.liveResizeWidth, widths.last != width { widths.append(width) }
        }
        let rebuilt = MainWindow.dragRegionRebuilds - regions
        ctx.log("Drag \(position.rawValue) root layouts \(SidebarCellCounters.rootLayouts - layouts), layout ms \(SidebarCellCounters.rootLayoutMs - layoutTime), hover ms \(SidebarCellCounters.hoverMs - hoverTime)")
        let released = ProcessInfo.processInfo.systemUptime
        ctx.expect(tableWidths.count == 1, "narrowing the sidebar clips its list without reflowing rows")
        ctx.expect(list.main.scroll.frame.width == list.bounds.width, "the rows fit the list on release")
        await ctx.sleep(0.7)
        probe.stop()
        ctx.log("Sidebar \(position.rawValue) card steps \(probe.cardSteps), page resizes \(probe.resizes), drag region rebuilds \(rebuilt)")
        ctx.expect(probe.cardSteps > 1 && probe.resizes <= probe.cardSteps + 1, "at most one resize per card step and one final fit")
        ctx.expect(probe.widestOverhang <= 12, "the page follows the sidebar during the drag", "\(probe.widestOverhang) pt overhang")
        ctx.expect(probe.worstGap <= 0.5 && LagPage.fits(browser.view), "the page covers the card and fits on release", LagPage.describe(browser.view))
        ctx.expect(probe.lastChange - released < 0.06, "the page fits immediately on release")
        ctx.expect((w as? MainWindow)?.isResizingDivider == false, "the drag ends")
        let reversals = zip(widths, widths.dropFirst()).filter { $0 < $1 }.count
        let fractional = widths.filter { abs($0 * w.backingScaleFactor - ($0 * w.backingScaleFactor).rounded()) > 0.001 }.count
        ctx.log("Resize \(position.rawValue) distinct widths \(widths.count), off pixel grid \(fractional), reversals \(reversals)")
        ctx.expect(fractional == 0, "the dragging edge stays on display pixels")
        ctx.expect(widths.count > 1 && reversals == 0, "drag moves continuously in the requested direction")
        try await ctx.waitUntil("release keeps the pointer's final width", timeout: 3) {
          app.sidebar.liveResizeWidth == nil && abs(app.layout.savedLeftPanelWidth - (Metrics.sidebarDefaultWidth - 120)) <= 1
        }
      }
      app.sidebarPlacement = .right
      for width in [350, 260, 225, 180] {
        app.layout.leftPanelWidth = CGFloat(width)
        await ctx.sleep(0.35)
        let nav = try ctx.unwrap(frame("topbar.back"), "back at \(width)")
        let title = try ctx.unwrap(frame("topbar.titleArea"), "address at \(width)")
        let toggle = try ctx.unwrap(frame("topbar.sidebarToggle"), "toggle at \(width)")
        ctx.expect(nav.minY >= title.maxY && nav.maxY <= toggle.minY, "navigation has its own row at \(width)")
        let page = try ctx.unwrap(frame("topbar.splitScreen"), "Side Page at \(width)")
        let chat = try ctx.unwrap(frame("topbar.dewAgent"), "Ask Dew at \(width)")
        ctx.expect(page.maxX <= toggle.minX && page.minY > chat.maxY && nav.maxX < chat.minX,
                   "Side Page precedes the toggle above chat at \(width)")
        ctx.capture(w, "sidebar-right-w\(width)")
      }
      app.layout.leftPanelWidth = Metrics.sidebarDefaultWidth
      await ctx.sleep(0.35)
      // Capture edge-to-edge (auto-hide top bar) with stoplights & URL in right sidebar.
      app.setBoolPreference(.enableAutoHideTopbar, true)
      await ctx.sleep(0.45)
      ctx.capture(w, "sidebar-right-edge")
      app.setBoolPreference(.enableAutoHideTopbar, false)
      await ctx.sleep(0.35)
      for mode in [ColorSchemeSetting.light, .dark] {
        app.colorScheme = mode
        await ctx.sleep(0.6)
        ctx.capture(w, "sidebar-address-\(mode.rawValue)")
      }
      // The top-right corner can be covered by macOS notifications.
      app.sidebarPlacement = .left
      try await ctx.waitUntil("left address for hover", timeout: 4) {
        (frame("topbar.titleArea")?.midX ?? w.frame.width) < w.frame.width / 2
      }
      let area = try ctx.unwrap(frame("topbar.titleArea"), "editor")
      let field = try ctx.unwrap(frame("topbar.titleBar"), "sidebar address field")
      ctx.expect(area.minY == field.minY && area.maxY == field.maxY, "the entire sidebar address is clickable")
      ctx.capture(w, "sidebar-address-rest")
      let nearTop = CGPoint(x: area.midX, y: area.maxY - 4)
      await E2EInput.hover(to: nearTop, in: w)
      _ = try await ctx.visibleControl("topbar.button.link", in: w, "Copy appears on hover")
      try await ctx.waitUntil("the pinned extension is in the field", timeout: 4) { frame("extension.pinned.\(t.ws).\(pin.id)") != nil }
      let puzzle = try ctx.unwrap(frame("extension.overflow.\(t.ws)"), "extension menu")
      let group = try ctx.unwrap(frame("topbar.title.\(t["Example"])"), "favicon and URL")
      // Compare icon centers. The puzzle's hit target includes padding, the favicon's does not.
      let leading = group.minX + 7.5 - field.minX
      let trailing = field.maxX - puzzle.midX
      ctx.expect(leading >= 17 && abs(leading - trailing) < 1, "long URLs keep both icons equally inset", "\(leading) vs \(trailing)")
      ctx.capture(w, "sidebar-address-hover")
      await E2EInput.click(at: nearTop, in: w)
      try await ctx.waitUntil("click edits the address", timeout: 3) { c.e2eIsCommandBarOpen }
      E2ECommandDriver.system?.env.modals.dismiss()
      // A Focus toggle keeps its own curve over the shell's implicit ones (`RootView.implicitMotion`): the sidebar toggle's
      // fastSnap, Focus's slowSmooth.
      let docked = RootView.ImplicitKeys(RootView.ShellState(app))
      var hidden = docked
      hidden.sidebarVisible = false
      for curve in [Animation.fastSnap, .slowSmooth] {
        let motion = AnimationPolicy.app(curve)
        ctx.expect(RootView.implicitMotion(motion, flags: .focusModeToggle, old: docked, new: hidden) == motion,
                   "a Focus toggle keeps its own curve")
      }
      @MainActor func sidebarView(in view: NSView) -> Sidebar? {
        if let sidebar = view as? Sidebar { return sidebar }
        for sub in view.subviews { if let sidebar = sidebarView(in: sub) { return sidebar } }
        return nil
      }
      let sidebar = try ctx.unwrap(w.contentView.flatMap { sidebarView(in: $0) }, "sidebar view")
      let toggle = try await ctx.visibleControl("topbar.sidebarToggle", in: w, "collapse sidebar")
      await E2EInput.click(at: CGPoint(x: toggle.midX, y: toggle.midY), in: w)
      var stiffness: [CGFloat] = []
      _ = await ctx.poll(timeout: 1, interval: 0.002) {
        let layer = sidebar.layer
        stiffness = (layer?.animationKeys() ?? []).compactMap { (layer?.animation(forKey: $0) as? CASpringAnimation)?.stiffness }
        return !stiffness.isEmpty
      }
      let fastSnap = CGFloat(pow(2 * .pi / Animation.fastSnapResponse, 2))
      ctx.expect(!stiffness.isEmpty && stiffness.allSatisfy { abs($0 - fastSnap) < 1 },
                 "the sidebar slides into Focus on the sidebar toggle's fastSnap, as with the address on top", "\(stiffness)")
      await E2EInput.hover(to: CGPoint(x: w.frame.width / 2, y: w.frame.height / 2), in: w)
      try await ctx.waitUntil("collapse enters Focus without replacing the address above the page", timeout: 5) {
        app.focus.focusMode && app.showsSidebarAddress && !app.layout.showLeftPanel
          && !app.chrome.topBarShowing && frame("topbar.titleArea") == nil
      }
      ctx.capture(w, "sidebar-collapsed")
      ctx.onCleanup {
        app.layout.showingExtensionPopover = false
        app.layout.pointHoldsTopBar = false
        app.setTopBarShowing(false)
      }
      await E2EInput.hover(to: CGPoint(x: w.frame.width / 2, y: w.frame.height - 0.5), in: w)
      await ctx.sleep(0.4)
      ctx.expect(!app.layout.showTopBar && !app.chrome.topBarShowing && frame("topbar.titleArea") == nil,
                 "top-edge hover cannot move the address")
      for position in [SidebarPlacement.left, .right] {
        app.sidebarPlacement = position
        let edge = position == .right ? w.frame.width - 0.5 : 0.5
        for _ in 0..<3 where !app.layout.showLeftPanel {
          await E2EInput.hover(to: CGPoint(x: edge, y: w.frame.height / 2), in: w)
          await ctx.sleep(0.12)
        }
        try await ctx.waitUntil("edge reveals the address and navigation inside the floating sidebar", timeout: 4) {
          guard let column = frame("sidebar"), let address = frame("topbar.titleArea"),
                let back = frame("topbar.back"), let page = frame("topbar.splitScreen") else { return false }
          return app.focus.focusMode && app.layout.showLeftPanel && !app.chrome.topBarShowing
            && column.contains(address) && column.contains(back) && page.midX > column.minX && page.midX < column.maxX
        }
        await ctx.sleep(0.4)
        try await E2EWindowHelpers.captureBothAppearances(ctx, w, "focus-address-\(position.rawValue)")
        app.layout.showingExtensionPopover = true
        await E2EInput.hover(to: CGPoint(x: w.frame.width / 2, y: w.frame.height / 2), in: w)
        try await ctx.waitUntil("the extension keeps the address in the panel after hover ends", timeout: 4) {
          !app.layout.showLeftPanel && !app.chrome.topBarShowing && frame("topbar.titleArea") != nil
        }
        app.layout.showingExtensionPopover = false
        app.layout.pointHoldsTopBar = true
        ctx.expect(!app.chrome.topBarShowing, "an agent pointing at the address cannot bring back the top bar")
        app.layout.pointHoldsTopBar = false
        try await ctx.waitUntil("the address hides with the sidebar", timeout: 4) { frame("topbar.titleArea") == nil }
      }
      app.sidebarPlacement = .left
      env.run(.toggleLeftPanel)
      try await ctx.waitUntil("toggle restores the docked address", timeout: 5) {
        !app.focus.focusMode && app.showsSidebarAddress && frame("topbar.titleArea") != nil
      }
      let savedWidth = app.layout.savedLeftPanelWidth
      ctx.onCleanup { app.buttonEditing.done() }
      for gesture in ["double click", "drag", "drag while customizing"] {
        let editing = gesture == "drag while customizing"
        if editing { app.customizeButtons() }
        let grip = try await ctx.visibleControl("sidebar.divider", in: w, "sidebar divider")
        let from = CGPoint(x: grip.midX - 2, y: grip.midY)
        if gesture != "double click" {
          await E2EInput.drag(from: from, to: CGPoint(x: 120, y: from.y), in: w, duration: 0.35)
        } else {
          await E2EInput.click(at: from, in: w, clickCount: 2)
        }
        await E2EInput.hover(to: CGPoint(x: w.frame.width / 2, y: w.frame.height / 2), in: w)
        if editing {
          ctx.expect(app.buttonEditing.isEditing && app.focus.focusMode, "dragging closed enters Focus even while customizing")
          app.buttonEditing.done()
        }
        try await ctx.waitUntil("divider collapse enters Focus and hides the bar", timeout: 5) {
          app.focus.focusMode && !app.layout.showLeftPanel && !app.chrome.topBarShowing && app.sidebar.liveResizeWidth == nil
        }
        env.run(.toggleLeftPanel)
        try await ctx.waitUntil("one toggle restores the previous dock width", timeout: 5) {
          app.showsSidebarAddress && frame("sidebar").map { abs($0.width - savedWidth) < 1 } == true
        }
      }
      app.setLeftPanel(showing: false, floating: true)
      try await ctx.waitUntil("floating outside Focus keeps the normal toolbar", timeout: 5) {
        !app.focus.focusMode && app.chrome.topBarShowing && (frame("topbar.titleArea")?.width ?? 0) > savedWidth
      }
      app.setLeftPanel(showing: true, floating: false)
      try await ctx.waitUntil("docking returns the address to the sidebar", timeout: 5) {
        guard let column = frame("sidebar"), let address = frame("topbar.titleArea") else { return false }
        return column.contains(address)
      }
      let wide = w.frame
      ctx.onCleanup { w.setFrame(wide, display: true) }
      env.run(.toggleLeftPanel)
      try await ctx.waitUntil("in Focus before narrowing", timeout: 5) { app.focus.focusMode && !app.chrome.topBarShowing }
      w.setFrame(NSRect(x: wide.minX, y: wide.minY, width: 900, height: wide.height), display: true)
      try await ctx.waitUntil("the narrow window keeps Focus", timeout: 5) { app.layout.isSmallWindow && app.focus.focusMode }
      app.setTopBarShowing(true)
      ctx.expect(!app.chrome.topBarShowing, "narrowing in Focus keeps the address in the sidebar")
      app.setTopBarShowing(false)
      app.setLeftPanel(showing: true, floating: true)
      let leave = try await ctx.visibleControl("topbar.focusMode", in: w, "leave Focus in a narrow window")
      await E2EInput.click(at: CGPoint(x: leave.midX, y: leave.midY), in: w)
      await E2EInput.hover(to: CGPoint(x: w.frame.width / 2, y: w.frame.height / 2), in: w)
      try await ctx.waitUntil("a narrow window restores docked navigation when the sidebar floats", timeout: 5) {
        app.layout.isSmallWindow && !app.focus.focusMode && app.chrome.topBarShowing && frame("topbar.back") != nil
          && ShellGeometry.Input.shell(of: app, windowSize: w.frame.size).topBarDocked
      }
      app.setBoolPreference(.enableAutoHideTopbar, true)
      try await ctx.waitUntil("auto-hide still works in a narrow window", timeout: 5) { !app.chrome.topBarShowing }
      app.setBoolPreference(.enableAutoHideTopbar, false)
      w.setFrame(wide, display: true)
      try await ctx.waitUntil("widening restores the sidebar address", timeout: 5) { app.showsSidebarAddress }
      app.setBoolPreference(.addressBarInSidebar, false)
      try await ctx.waitUntil("choosing the top bar restores it and Focus", timeout: 5) {
        (frame("topbar.titleBar")?.width ?? 0) > Metrics.sidebarDefaultWidth && frame("topbar.focusMode") != nil
      }
      let returned = try await ctx.visibleControl("topbar.titleArea", in: w, "top bar address")
      await E2EInput.click(at: CGPoint(x: returned.midX, y: returned.midY), in: w)
      try await ctx.waitUntil("the restored top bar still edits the address", timeout: 3) { c.e2eIsCommandBarOpen }
    }

    // A hidden sidebar stays hidden when the address moves: with the address in the sidebar hidden is Focus (its toggle
    // enters Focus), with it on top the floating sidebar. The address moved into the sidebar while the sidebar was hidden
    // (or shown at the edge) left it the plain floating one: the top bar kept the address in the sidebar mode's look,
    // without the Focus button, and the panel had no address, navigation or Side Page. Moved back on top in Focus, Focus
    // stayed, and ⌘S only showed the panel inside it. The same from a hidden strip moved to a side and back, and in a narrow
    // window, whose sidebar only floats: it enters Focus too, and a docked sidebar comes back once the window widens.
    // Runs what the keys and the menu run (the sidebar command, the setting, `EdgeReveal`'s reveal): no foreground needed.
    s.test("sidebar address: moving the address while the sidebar is hidden keeps it hidden (Focus or the floating sidebar; left, right, the strip, a narrow window)",
           timeout: 120, requires: [.fixtures, .shellDriver]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      if app.layout.isSmallWindow { try ctx.skip("small window: the sidebar is forced floating") }
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let layout = app.layout
      let saved = E2ESidebarLayout(layout)
      let (savedShown, savedFocus, savedSide) = (layout.showLeftPanel, app.focus.focusMode, app.sidebarPlacement)
      let savedAddress = app.preferences.addressBarInSidebar
      ctx.onCleanup {
        app.setFocusMode(false)
        app.setBoolPreference(.addressBarInSidebar, savedAddress)
        app.sidebarPlacement = savedSide
        app.setFocusMode(savedFocus)
        saved.restore(layout)
        app.setLeftPanel(showing: savedShown, floating: saved.floating)
      }
      let t = try await ctx.workspace(d, "Address move", tree: [("Page", [])], urls: [try ctx.fixture("/nav/b.html")])
      try await ctx.clickRow(d, w, t["Page"])
      try await ctx.waitUntil("page displayed", timeout: 10) { ctx.isDisplayed(d, w, t["Page"]) }

      @MainActor func state() -> String {
        "\(app.sidebarPlacement.rawValue) address in sidebar \(app.preferences.addressBarInSidebar): shown \(layout.showLeftPanel), "
          + "floating \(layout.leftPanelFloatingEnabled), Focus \(app.focus.focusMode), top bar \(app.pageToolbarVisible)"
      }
      @MainActor func views<T: NSView>(_ type: T.Type) -> [T] {
        var found: [T] = []
        func walk(_ v: NSView) {
          if let match = v as? T { found.append(match) }
          v.subviews.forEach(walk)
        }
        w.contentView.map(walk)
        return found
      }
      /// The revealed panel holds the address and Side Page: the title pill in the sidebar, drawn inside the panel, and the
      /// header's Side Page button.
      @MainActor func panelHoldsTheAddress() -> Bool {
        guard let sidebar = views(Sidebar.self).first, let pill = views(TitlePill.self).first(where: \.inSidebar),
              pill.isDescendant(of: sidebar), !pill.isHiddenOrHasHiddenAncestor else { return false }
        let panel = sidebar.convert(sidebar.bounds, to: nil)
        let field = pill.convert(pill.bounds, to: nil)
        let sidePage = views(TopBarButton.self).contains {
          $0.accessibilityIdentifier() == "topbar.splitScreen" && !$0.isHiddenOrHasHiddenAncestor
            && sequence(first: $0 as NSView, next: \.superview).contains { $0 is PanelHeader }
        }
        return panel.contains(field) && sidePage
      }
      @MainActor func docked(_ side: SidebarPlacement, address: Bool) async throws {
        app.setFocusMode(false)
        if app.sidebarPlacement != side { app.sidebarPlacement = side }
        app.setBoolPreference(.addressBarInSidebar, address)
        app.setLeftPanel(showing: true, floating: false)
        try await ctx.waitUntil("\(side.rawValue): docked", timeout: 4) {
          layout.showLeftPanel && !layout.leftPanelFloatingEnabled && !app.focus.focusMode
        }
      }
      @MainActor func expectState(_ what: String, focus: Bool, shown: Bool, floating: Bool = true) async {
        do {
          try await ctx.waitUntil(what, timeout: 3) {
            app.focus.focusMode == focus && layout.showLeftPanel == shown && layout.leftPanelFloatingEnabled == floating
          }
        } catch {
          ctx.expect(false, what, state())
        }
      }

      for side in [SidebarPlacement.left, .right] {
        let p = side.rawValue
        // The address on top, ⌘S hides the sidebar as the floating one; the address into the sidebar enters Focus. The
        // edge's panel then holds the address and Side Page, and ⌘S docks it.
        try await docked(side, address: false)
        env.run(.toggleLeftPanel)
        await expectState("\(p): ⌘S with the address on top hides it as the floating sidebar", focus: false, shown: false)
        app.setBoolPreference(.addressBarInSidebar, true)
        await expectState("\(p): the address into the sidebar while hidden enters Focus", focus: true, shown: false)
        ctx.expect(app.showsSidebarAddress && !app.pageToolbarVisible, "\(p): the address goes with the hidden panel, no top bar", state())
        // A new window copies the saved layout (Focus isn't saved): it opens docked, as after a Focus ⌘S started.
        let windows = try ctx.unwrap(app.services.windows, "windows")
        let spare = app.actions.createWorkspace(title: "Address move \(p) window", icon: "🗂️", goTo: false)
        ctx.onCleanup { await d.e2eDeleteWorkspace(id: spare.id.uuidString) }
        let second = windows.openWindow(showing: spare, frame: nil, makeKey: false)
        if let w2 = second.window { ctx.env.registerOwnWindow(w2) }
        ctx.expect(second.layout.isSmallWindow
                   || (second.layout.showLeftPanel && !second.layout.leftPanelFloatingEnabled && !second.focus.focusMode),
                   "\(p): a new window opens docked", "shown \(second.layout.showLeftPanel), floating "
                     + "\(second.layout.leftPanelFloatingEnabled), Focus \(second.focus.focusMode)")
        second.window?.close()
        windows.activate(app)
        try await ctx.waitUntil("\(p): back on the first window", timeout: 3) { windows.active === app && second.isClosed }
        withAppAnimation(.fastSnap) { layout.showLeftPanel = true }
        app.updateMouseShield()
        do {
          try await ctx.waitUntil("\(p): the edge's panel holds the address and Side Page", timeout: 3) { panelHoldsTheAddress() }
        } catch {
          ctx.expect(false, "\(p): the edge's panel holds the address and Side Page", state())
        }
        env.run(.toggleLeftPanel)
        await expectState("\(p): ⌘S from the panel docks it and leaves Focus", focus: false, shown: true, floating: false)

        // Shown at the edge as the switch comes: it stays shown, now in Focus with the address.
        try await docked(side, address: false)
        env.run(.toggleLeftPanel)
        await expectState("\(p): hidden as the floating sidebar", focus: false, shown: false)
        withAppAnimation(.fastSnap) { layout.showLeftPanel = true }
        app.updateMouseShield()
        app.setBoolPreference(.addressBarInSidebar, true)
        await expectState("\(p): the address into the shown panel: Focus, still shown", focus: true, shown: true)
        // Focus's own key ends it docked, as a Focus the toggle started: never the hidden sidebar outside Focus.
        env.run(.focusMode)
        await expectState("\(p): Focus's key then docks it", focus: false, shown: true, floating: false)

        // The address in the sidebar, ⌘S enters Focus; the address back on top ends Focus into the hidden floating sidebar
        // with the top bar back, and ⌘S docks it.
        try await docked(side, address: true)
        env.run(.toggleLeftPanel)
        await expectState("\(p): ⌘S with the address in the sidebar enters Focus", focus: true, shown: false)
        app.setBoolPreference(.addressBarInSidebar, false)
        await expectState("\(p): the address back on top ends Focus, the sidebar hidden", focus: false, shown: false)
        ctx.expect(app.pageToolbarVisible && !app.showsSidebarAddress, "\(p): the top bar is back with the address", state())
        env.run(.toggleLeftPanel)
        await expectState("\(p): ⌘S then docks it", focus: false, shown: true, floating: false)

        // Focus from its own key ends the same way.
        try await docked(side, address: true)
        env.run(.focusMode)
        await expectState("\(p): Focus from its key", focus: true, shown: false)
        app.setBoolPreference(.addressBarInSidebar, false)
        await expectState("\(p): the address on top ends that Focus too", focus: false, shown: false)
      }

      // A hidden strip moved to a side with the address in the sidebar is Focus; moved back, it's the hidden strip.
      try await docked(.top, address: true)
      env.run(.toggleLeftPanel)
      await expectState("top: ⌘S hides the strip", focus: false, shown: false)
      app.sidebarPlacement = .left
      await expectState("the hidden strip moved to the left with the address in the sidebar: Focus", focus: true, shown: false)
      app.sidebarPlacement = .top
      await expectState("moved back to the top: the hidden strip, out of Focus", focus: false, shown: false)

      // A narrow window: the address into the sidebar enters Focus there too. Focus's key ends it into the narrow window's
      // floating sidebar, which docks once the window widens, never the hidden sidebar outside Focus wide. Moved back on
      // top in Focus, a sidebar docked before the window narrowed docks once wide.
      let wide = w.frame
      ctx.onCleanup { w.setFrame(wide, display: true) }
      @MainActor func narrow(_ narrowed: Bool) async throws {
        let width = narrowed ? LayoutState.smallWindowWidthThreshold - 100 : wide.width
        w.setFrame(NSRect(x: wide.minX, y: wide.minY, width: width, height: wide.height), display: true)
        try await ctx.waitUntil(narrowed ? "narrowed" : "widened", timeout: 5) { layout.isSmallWindow == narrowed }
      }
      try await docked(.left, address: false)
      env.run(.toggleLeftPanel)
      await expectState("hidden as the floating sidebar before narrowing", focus: false, shown: false)
      try await narrow(true)
      app.setBoolPreference(.addressBarInSidebar, true)
      await expectState("narrow: the address into the sidebar enters Focus", focus: true, shown: false)
      ctx.expect(app.showsSidebarAddress && !app.pageToolbarVisible, "narrow: the address goes with the hidden panel", state())
      env.run(.focusMode)
      await expectState("narrow: Focus's key ends it into the floating sidebar", focus: false, shown: false)
      try await narrow(false)
      await expectState("widened after Focus: docked", focus: false, shown: true, floating: false)

      try await docked(.left, address: false)
      try await narrow(true)
      app.setBoolPreference(.addressBarInSidebar, true)
      await expectState("narrowed from docked: the address into the sidebar enters Focus", focus: true, shown: false)
      app.setBoolPreference(.addressBarInSidebar, false)
      await expectState("narrow: the address back on top ends Focus, the sidebar hidden", focus: false, shown: false)
      try await narrow(false)
      await expectState("widened: docked as before narrowing", focus: false, shown: true, floating: false)
    }

    // Clicks, and Esc only with the app in front (else what Esc runs): it runs in background mode too
    // (`E2EVirtualPointer`).
    s.test("sidebar bottom: no footer; over the sidebar the top bar has no ⌘ or clean-up, and New Page's Lazy Search has a Commands row that opens every command; ⌘K opens the Command Line on the cheat sheet and feedback",
           requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      let c = try ctx.unwrap(E2EDrivers.commands, "command driver")
      let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      _ = try await ctx.workspace(d, "Bottom", tree: [("a", [])])
      try await ctx.env.ensureForeground(w)
      let sidebarLayout = E2ESidebarLayout(app.layout)
      ctx.onCleanup { sidebarLayout.restore(app.layout) }
      app.layout.leftPanelWidth = Metrics.sidebarDefaultWidth
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
      try await ctx.waitUntil("the top bar's row is on screen over the wider sidebar", timeout: 3) {
        frame("sidebar").map { abs($0.width - Metrics.sidebarDefaultWidth) < 0.5 } == true && frame("topbar.sidebarToggle") != nil
      }
      let toggle = try ctx.unwrap(frame("topbar.sidebarToggle"), "sidebar toggle")
      let sidebar = try ctx.unwrap(frame("sidebar"), "sidebar")
      ctx.log("toggle \(toggle) sidebar \(sidebar)")
      ctx.expect(toggle.minY > sidebar.maxY - 60, "in the top bar, over the sidebar")
      ctx.expect(frame("topbar.commandLine") == nil && frame("topbar.cleanUp") == nil, "no ⌘ and no clean-up in the top bar")
      ctx.expect(frame("sidebarFooter.sync") == nil && frame("sidebarFooter.commandLine") == nil, "no footer buttons")

      @MainActor func close(_ what: String) async throws {
        if ctx.canUseRealInput(w) {
          await E2EInput.press(.escape, in: w)
        } else {
          system.env.modals.clickOut(keyboardShortcut: true)   // what Esc runs
        }
        try await ctx.waitUntil("\(what) closes", timeout: 3) { !c.e2eIsCommandBarOpen }
      }
      let newPage = try await ctx.visibleControl("sidebar.newPage", in: w, "the New Page row")
      await E2EInput.hover(to: NSPoint(x: newPage.midX, y: newPage.midY), in: w)
      await E2EInput.click(at: NSPoint(x: newPage.midX, y: newPage.midY), in: w)
      try await ctx.waitUntil("a New Page, Lazy Search over it", timeout: 3) { c.e2eIsCommandBarOpen && !c.e2eCommandBarResults().isEmpty }
      ctx.onCleanup { E2ECommandDriver.system?.env.modals.dismiss() }
      ctx.expect(c.e2eCommandBarResults().contains { $0.id == "Start|commands" && $0.title == "Commands" }, "Lazy Search offers every command",
                 "\(c.e2eCommandBarResults().map(\.title))")
      _ = ctx.capture(w, "topbar-lazy-search")
      try await close("Lazy Search")

      system.run(.lazySearchCommands)
      try await ctx.waitUntil("⌘K opens the Command Line", timeout: 3) { c.e2eIsCommandBarOpen && !c.e2eCommandBarResults().isEmpty }
      let first = c.e2eCommandBarResults().prefix(2).map(\.title)
      ctx.expectEqual(first, ["Shortcuts cheat sheet", "Report a problem"], "the Command Line opens on the cheat sheet and feedback")
      try await close("the Command Line")
    }

    // Dragged narrower than the narrowest sidebar the top bar's row never spills onto the page's.
    s.test("sidebar bottom: the top bar's row over the sidebar keeps its buttons whole and never spills past the sidebar",
           requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      _ = try await ctx.workspace(d, "Widths", tree: [("a", [])])
      try await ctx.env.ensureForeground(w)
      let sidebarLayout = E2ESidebarLayout(app.layout)
      // Dew's own buttons: the row is the sidebar button and Ask Dew.
      let buttons = app.preferences.buttonLayout
      app.preferences.buttonLayout = .standard
      ctx.onCleanup {
        sidebarLayout.restore(app.layout)
        app.preferences.buttonLayout = buttons
      }
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
      for width in [TopBar.wholeRowWidth, 240, Metrics.sidebarDefaultWidth] {
        app.layout.leftPanelWidth = width
        try await ctx.waitUntil("the sidebar is \(Int(width)) pt", timeout: 3) {
          frame("sidebar").map { abs($0.maxX - width) < 0.5 } == true && frame("topbar.dewAgent") != nil
        }
        await ctx.sleep(0.2)
        // The sidebar button and Ask Dew, the row's last, whole: Ask Dew its words on its key wherever they fit (with
        // Lazy Search's button gone, from 240 pt), its glyph on it where they don't (the narrowest sidebar), never
        // squeezed between.
        let toggle = try ctx.unwrap(frame("topbar.sidebarToggle"), "the sidebar button")
        ctx.expect(abs(toggle.width - Metrics.topBarButtonMaxWidth) < 0.5, "\(Int(width)) pt: the sidebar button not squeezed", "\(toggle.width) pt")
        let dewAgent = try ctx.unwrap(frame("topbar.dewAgent"), "\(Int(width)) pt: Ask Dew in the row")
        ctx.expect(dewAgent.maxX <= width - Metrics.appMargin + 0.5, "\(Int(width)) pt: the row ends inside the sidebar",
                   "Ask Dew ends at \(dewAgent.maxX)")
        let words = width > TopBar.wholeRowWidth
        let compactKeyMax = Metrics.dewAgentKeyGlyphSize + 2 * Metrics.dewAgentKeyGlyphInset + 2
        ctx.expect(words ? dewAgent.width > 60 : dewAgent.width >= 26 && dewAgent.width <= compactKeyMax,
                   "\(Int(width)) pt: Ask Dew whole (\(words ? "its words" : "its glyph") on its key)", "\(dewAgent)")
      }
    }

    // The list's rows keep the heights they were given: empty Quick's line, which wraps to the list's width, takes its
    // height at each width of a drag of the sidebar's edge (`TabListController.tableWidthChanged`). The drag's frames
    // set the live width as the edge's drag does, one width a frame, then the release springs to the last one.
    s.test("sidebar: empty Quick's line keeps its whole text, with no gap under it, through a drag of the sidebar's edge 350 → 180 → 350 pt",
           requires: [.shellDriver]) { ctx in
      let (d, w) = try await ctx.shell()
      // Empty Quick says what it's for with the Pinned section on (the reference sidebar).
      await ctx.pinnedSectionOn()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let list = try ctx.unwrap(app.dragController.tabList, "tab list")
      _ = try await ctx.workspace(d, "Widths Quick", tree: [("a", [])])
      let sidebarLayout = E2ESidebarLayout(app.layout), previous = app.currentWorkspace
      ctx.onCleanup {
        app.sidebar.liveResizeWidth = nil
        sidebarLayout.restore(app.layout)
        if let previous { app.actions.goToWorkspace(previous) }
      }
      app.layout.leftPanelWidth = LayoutState.maxLeftPanelWidth
      // Emptied before it's shown: Quick's last page closed while it's shown takes the window back where it came from
      // (`leaveEmptiedQuick`).
      let quick = app.actions.ensureQuick()
      for tab in quick.tabs { app.actions.removeTab(tab, userInitiated: false, canUndo: false) }
      app.actions.goToWorkspace(quick)
      app.refreshDisplayedTabs(immediately: true)
      /// Empty Quick's line: its row's height in its table, and the height its text needs at the table's width now.
      @MainActor func line() -> (table: CGFloat, row: CGFloat, text: CGFloat)? {
        guard let i = list.rows.firstIndex(where: { $0.debugID == "empty.main" }), let (table, row) = list.place(ofRow: i),
              row < table.numberOfRows else { return nil }
        let text = EmptyTabsDropAreaView.height(for: .main, width: table.bounds.width, quick: true, quickKeys: app.glyphs(.goToQuick))
        return (table.bounds.width, table.rect(ofRow: row).height, text)
      }
      try await ctx.waitUntil("empty Quick's line shows at 350 pt", timeout: 3) {
        E2EViewFrames.frame("sidebar", in: w).map { abs($0.maxX - LayoutState.maxLeftPanelWidth) < 0.5 } == true && line() != nil
      }
      await ctx.sleep(0.3)
      let start = try ctx.unwrap(line(), "empty Quick's line")
      ctx.expect(abs(start.row - start.text) < 0.5, "at 350 pt its row fits its text", "row \(start.row), text \(start.text)")

      let low = Int(LayoutState.minLeftPanelWidth), high = Int(LayoutState.maxLeftPanelWidth)
      var heights = Set<CGFloat>(), wrong: [String] = []
      for x in Array(stride(from: high, through: low, by: -1)) + Array(stride(from: low, through: high, by: 1)) {
        app.sidebar.liveResizeWidth = CGFloat(x)
        await ctx.sleep(1.0 / 60)
        guard let now = line() else { continue }
        heights.insert(now.text)
        if abs(now.row - now.text) >= 0.5 { wrong.append("\(x) pt (table \(Int(now.table))): row \(now.row), text \(now.text)") }
      }
      ctx.log("text heights across the drag: \(heights.sorted())")
      ctx.expect(heights.count >= 2, "the line takes another number of lines somewhere across 180–350 pt", "\(heights.sorted())")
      ctx.expect(wrong.isEmpty, "at every width of the drag its row fits its text", wrong.prefix(8).joined(separator: "; "))

      // Let go narrow: the release springs the sidebar to its width, and the row follows it there.
      app.layout.leftPanelWidth = LayoutState.maxLeftPanelWidth
      app.sidebar.liveResizeWidth = nil
      withAppAnimation(.interactiveSpring(dampingFraction: 0.5)) { app.layout.leftPanelWidth = LayoutState.minLeftPanelWidth }
      try await ctx.waitUntil("the sidebar sprang to 180 pt", timeout: 3) {
        E2EViewFrames.frame("sidebar", in: w).map { abs($0.maxX - LayoutState.minLeftPanelWidth) < 0.5 } == true
      }
      await ctx.sleep(0.5)
      let end = try ctx.unwrap(line(), "empty Quick's line at 180 pt")
      ctx.expect(abs(end.row - end.text) < 0.5, "after the release at 180 pt its row fits its text", "row \(end.row), text \(end.text)")
      _ = ctx.capture(w, "quick-empty-narrow")
    }

    s.test("sidebar bottom: a pinned New Page row (Main's, then the split screen's) and the update card end level with the workspace column's last tile (All workspaces); the card keeps its frame through Restart's answers (Restarting… Downloading… Couldn’t download)",
           requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.classicSidebarOn()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let adapter = try ctx.unwrap(d as? E2EShellAdapter, "shell adapter")
      let previousUpdate = app.readyUpdateVersion, previousNote = app.crashNote
      app.readyUpdateVersion = nil
      app.crashNote = nil
      ctx.onCleanup {
        app.readyUpdateVersion = previousUpdate
        app.crashNote = previousNote
      }
      let t = try await ctx.workspace(d, "BottomLong", tree: (1...40).map { ("\($0)", []) })
      let o = t.order
      let list = try ctx.unwrap(app.dragController.tabList, "tab list")
      let container = try ctx.unwrap(list.container, "list container")
      try await ctx.waitUntil("every page has a row", timeout: 3) { o.allSatisfy { UUID(uuidString: $0).flatMap(list.rowIndex(ofTab:)) != nil } }
      try await ctx.clickRow(d, w, o[0])
      @MainActor func order(_ area: E2ETabSnapshot.Area) -> [String] { ctx.order(d, t.ws).filter { ctx.tab(d, $0)?.area == area } }
      // The workspace column's last tile: All workspaces, under Quick's and Agents'.
      @MainActor func tile() -> NSRect? { E2EViewFrames.frame("sidebar.allWorkspaces", in: w) }
      /// A part's pinned row's pill (`RowSize.pill`, `RowSize.pillInset` inside its `RowSize.pitch` row), window coordinates.
      @MainActor func pill(_ part: TabListContainerView.Part) -> NSRect? {
        guard let sticky = part.sticky else { return nil }
        let row = NSRect(x: 0, y: part.frame.minY + sticky.top, width: container.bounds.width, height: sticky.height)
        return container.convert(row, to: nil).insetBy(dx: 0, dy: RowSize.pillInset)
      }

      try await ctx.waitUntil("Main's New Page row pinned", timeout: 3) { container.sticky?.section == .main && tile() != nil }
      let tileFrame = try ctx.unwrap(tile(), "the column's last tile"), mainPill = try ctx.unwrap(pill(container.main), "pinned pill")
      ctx.log("All workspaces \(tileFrame), pinned New Page pill \(mainPill)")
      ctx.expect(abs(mainPill.minY - tileFrame.minY) < 0.5, "the pinned New Page pill ends level with the tile",
                 "pill bottom \(mainPill.minY), tile bottom \(tileFrame.minY)")
      _ = ctx.capture(w, "bottom-new-page")

      // An update: the card takes the bottom place, the list (and its pinned row) above it.
      app.readyUpdateVersion = "9.9.9"
      try await ctx.waitUntil("the update card shows", timeout: 3) { E2EViewFrames.frame("sidebar.updateReady", in: w) != nil }
      await ctx.sleep(0.5)
      let card = try ctx.unwrap(E2EViewFrames.frame("sidebar.updateReady", in: w), "update card")
      let pushed = try ctx.unwrap(pill(container.main), "pinned pill over the card")
      ctx.log("update card \(card), pinned pill \(pushed)")
      ctx.expect(abs(card.minY - tileFrame.minY) < 0.5, "the card ends level with the tile", "card bottom \(card.minY), tile bottom \(tileFrame.minY)")
      ctx.expect(pushed.minY > card.maxY + 4, "the pinned New Page row went up above the card")
      _ = ctx.capture(w, "bottom-update-card")
      // Restart's answers in the card (`ReadyUpdateFlow`): the same frame, the words and the button (or a spinner in its
      // place) swapped.
      ctx.onCleanup { app.updateCardState = .ready }
      let cardView = { (E2EViewFrames.taggedView("sidebar.updateReady", in: w)?.superview as? UpdateReadyCard) }
      let states: [(UpdateCardState, String, String)] = [
        (.restarting, "Restarting…", "sidebar.updateReady.spinner"),
        (.downloading(version: "9.9.10"), "Downloading…", "sidebar.updateReady.spinner"),
        (.failed(version: "9.9.10", restarts: true), "Couldn’t download", "sidebar.updateReady.tryAgain"),
        (.checking, "Checking…", "sidebar.updateReady.spinner"),
        (.upToDate(version: "9.9.9"), "You’re up to date", "sidebar.updateReady.upToDate"),
        (.checkFailed, "Couldn’t check", "sidebar.updateReady.tryAgain"),
        (.ready, "Update ready", "sidebar.updateReady.restart"),
      ]
      for (state, words, control) in states {
        app.updateCardState = state
        try await ctx.waitUntil("the card shows \(words)", timeout: 3) {
          cardView()?.state == state && E2EViewFrames.frame(control, in: w) != nil
        }
        let shown = try ctx.unwrap(E2EViewFrames.frame("sidebar.updateReady", in: w), "update card showing \(words)")
        ctx.expect(shown == card, "\(words): the card keeps its frame", "\(shown) vs \(card)")
        let slot = try ctx.unwrap(E2EViewFrames.frame(control, in: w), "\(words)'s control")
        ctx.expect(slot.width == UpdateReadyCard.buttonSize && slot.maxX <= card.maxX, "\(words): the control sits in the button's place",
                   "\(slot)")
        let others = ["sidebar.updateReady.spinner", "sidebar.updateReady.tryAgain", "sidebar.updateReady.restart",
                      "sidebar.updateReady.upToDate"].filter { $0 != control }
        ctx.expect(others.allSatisfy { E2EViewFrames.frame($0, in: w) == nil }, "\(words): only its own control shows")
        let label = cardView()?.subviews.compactMap { $0 as? NSTextField }.first?.stringValue
        ctx.expect(label == words, "the card says \(words)", "\(label ?? "nil")")
        ctx.expect(cardView()?.iconShowsBadge == state.showsUpdateBadge, "\(words): the update badge only beside an update")
      }
      // At the narrowest sidebar it still stays in the pages' column (the rows' pills, inside the list's bleed).
      let sidebarLayout = E2ESidebarLayout(app.layout)
      ctx.onCleanup { sidebarLayout.restore(app.layout) }
      app.layout.leftPanelWidth = LayoutState.minLeftPanelWidth
      try await ctx.waitUntil("the sidebar is at its narrowest", timeout: 3) {
        E2EViewFrames.frame("sidebar", in: w).map { abs($0.maxX - LayoutState.minLeftPanelWidth) < 0.5 } == true
      }
      await ctx.sleep(0.3)
      let narrow = try ctx.unwrap(E2EViewFrames.frame("sidebar.updateReady", in: w), "update card at the narrowest")
      let column = try ctx.unwrap(pill(container.main), "pinned pill at the narrowest").insetBy(dx: TabListContainerView.bleed, dy: 0)
      ctx.expect(narrow.minX >= column.minX - 0.5 && narrow.maxX <= column.maxX + 0.5, "at the narrowest the card stays in the pages' column",
                 "card \(narrow), column \(column)")
      _ = ctx.capture(w, "bottom-update-card-narrowest")
      sidebarLayout.restore(app.layout)
      app.readyUpdateVersion = nil
      try await ctx.waitUntil("the card went", timeout: 3) { E2EViewFrames.frame("sidebar.updateReady", in: w) == nil }
      // Check for updates' answer with no update ready: the card shows for it, in the same place, and goes with it.
      app.updateCardState = .upToDate(version: "9.9.9")
      try await ctx.waitUntil("the up-to-date card shows with no update ready", timeout: 3) {
        E2EViewFrames.frame("sidebar.updateReady.upToDate", in: w) != nil
      }
      let answer = try ctx.unwrap(E2EViewFrames.frame("sidebar.updateReady", in: w), "up-to-date card")
      ctx.expect(answer == card, "the answer takes the update card's place", "\(answer) vs \(card)")
      app.updateCardState = .ready
      try await ctx.waitUntil("the answer went", timeout: 3) { E2EViewFrames.frame("sidebar.updateReady", in: w) == nil }
      // A crash note holds the card place over Update ready; while Check for updates' answer is brought into sight, the
      // update card takes it.
      let noteBefore = app.crashNote
      ctx.onCleanup { app.crashNote = noteBefore; app.services.updateCardAnswering = false; app.readyUpdateVersion = nil }
      app.crashNote = CrashNote(kind: .pageCrashed, runLaunchedAt: Date())
      app.readyUpdateVersion = "9.9.9"
      await ctx.sleep(0.5)
      ctx.expect(E2EViewFrames.frame("sidebar.updateReady", in: w) == nil, "the crash note keeps its place over Update ready")
      app.services.updateCardAnswering = true
      try await ctx.waitUntil("Check for updates' answer takes the crash note's place", timeout: 3) {
        E2EViewFrames.frame("sidebar.updateReady.restart", in: w) != nil
      }
      // Restart there: its Restarting… and Downloading… keep the place when the answer's hold ends, until the card is back
      // to Update ready.
      app.updateCardState = .downloading(version: "9.9.10")
      try await ctx.waitUntil("Restart's Downloading… in the card", timeout: 3) { E2EViewFrames.frame("sidebar.updateReady.spinner", in: w) != nil }
      app.services.updateCardAnswering = false
      await ctx.sleep(0.8)
      ctx.expect(E2EViewFrames.frame("sidebar.updateReady.spinner", in: w) != nil,
                 "Downloading… keeps the place when the answer's hold ends (the crash note doesn't take it back)")
      app.updateCardState = .ready
      try await ctx.waitUntil("the crash note comes back after", timeout: 3) { E2EViewFrames.frame("sidebar.updateReady", in: w) == nil }
      app.crashNote = noteBefore
      app.readyUpdateVersion = nil
      try await ctx.waitUntil("the card place is empty again", timeout: 3) { E2EViewFrames.frame("sidebar.updateReady", in: w) == nil }

      // With the sidebar hidden, Check for updates holds it out for the answer (`UpdateCardReveal`), for 5 s after the
      // latest one, then lets it go. (A background run: Dew stands in as the active app.)
      let hiddenLayout = E2ESidebarLayout(app.layout)
      ctx.onCleanup { app.layout.updateHoldsSidebar = false; hiddenLayout.restore(app.layout) }
      app.layout.toggleLeftPanel(focusMode: false)
      try await ctx.waitUntil("the sidebar is hidden", timeout: 3) { !app.layout.sidebarVisible }
      let reveal = UpdateCardReveal(services: app.services)
      reveal.appIsActive = { true }
      app.updateCardState = .checking
      reveal.cardChanged(to: .checking)
      reveal.reveal()
      try await ctx.waitUntil("the hidden sidebar is held out with Checking…", timeout: 3) {
        app.layout.updateHoldsSidebar && E2EViewFrames.frame("sidebar.updateReady.spinner", in: w) != nil
      }
      // A slow check: Checking… past the 5 s keeps it out until the answer.
      await ctx.sleep(6)
      ctx.expect(app.layout.updateHoldsSidebar && app.services.updateCardAnswering, "Checking… for 6 s keeps the sidebar held out")
      app.updateCardState = .upToDate(version: "9.9.9")
      reveal.cardChanged(to: .upToDate(version: "9.9.9"))
      await ctx.sleep(4)
      ctx.expect(app.layout.updateHoldsSidebar, "the answer holds it out for the full time (4 s after it)")
      app.updateCardState = .ready
      reveal.cardChanged(to: .ready)
      try await ctx.waitUntil("the sidebar is let go 5 s after the answer", timeout: 3) { !app.layout.updateHoldsSidebar }
      ctx.expect(!app.layout.sidebarVisible, "the hidden sidebar goes back")
      hiddenLayout.restore(app.layout)

      // A split screen with more pages than fit: its New Side Page row is pinned in the bottom place.
      for id in o.suffix(30) { if let tab = adapter.tab(id) { app.actions.toggleTabInSideView(tab) } }
      try await ctx.waitUntil("the Side section runs past the list's bottom", timeout: 5) {
        order(.side).count == 30 && container.sideTop != nil && !container.side.scroll.isHidden
      }
      // The split screen's page may have scrolled the Side section to its end, where New Side Page is in its own place:
      // back to its top.
      await ctx.sleep(0.4)
      let clip = container.side.scroll.contentView
      clip.scroll(to: .zero)
      container.side.scroll.reflectScrolledClipView(clip)
      try await ctx.waitUntil("New Side Page pinned at the bottom", timeout: 3) { pill(container.side) != nil }
      let sidePill = try ctx.unwrap(pill(container.side), "pinned side pill")
      ctx.log("pinned New Side Page pill \(sidePill)")
      ctx.expect(abs(sidePill.minY - tileFrame.minY) < 0.5, "the pinned New Side Page pill ends level with the tile",
                 "pill bottom \(sidePill.minY), tile bottom \(tileFrame.minY)")
      _ = ctx.capture(w, "bottom-side-page")
    }

    s.test("workspace title: above the first page at a page row's size, below the applets; 23 pt from the applets, then the 22 pt actions row 10 pt under it (its line 21 pt under the title) and 8 pt above the first page (pages are 4 pt apart); at the top in a private workspace, centered on the first workspace tile",
           requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.classicSidebarOn()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      // A private workspace shows the shared set's favorites: a real profile's copy has some.
      Self.isolatePrivateFavoriteFixtures(ctx, app)
      let before = Set(app.library.allFavorites.map(\.id))
      ctx.onCleanup { Self.removeFavorites(app, except: before) }
      let tree = try await ctx.workspace(d, "Title", tree: [("a", []), ("b", []), ("f", [])])
      let ws = try ctx.unwrap(UUID(uuidString: tree.ws).flatMap { app.library.workspace(withID: $0) }, "workspace")
      // A favorite, so the set shows (with none it shows only while a page is dragged).
      if app.library.favorites(for: ws).isEmpty {
        let f = try ctx.unwrap(tree.byName["f"].flatMap(UUID.init(uuidString:)).flatMap(app.library.tab(withID:)), "page f")
        ctx.expect(app.actions.makeFavorite(f), "f a favorite")
      }
      // The list's order (new pages go on top).
      let order = ctx.order(d, tree.ws).filter { $0 != tree.byName["f"] }
      try ctx.require(order.count == 2, "two pages", "\(order.count)")
      let first = order[0], second = order[1]
      try await ctx.env.ensureForeground(w)
      @MainActor func title() -> NSRect? { E2EViewFrames.frame("sidebar.workspaceTitle", in: w) }
      @MainActor func favorites() -> NSRect? { E2EViewFrames.frame("applets", in: w) }
      @MainActor func actions() -> NSRect? { E2EViewFrames.frame("sidebar.workspaceActions", in: w) }
      try await ctx.waitUntil("the title, the actions row and the applets are on screen", timeout: 3) {
        title() != nil && actions() != nil && favorites() != nil
      }
      // Window coordinates (y up). Rows are `RowSize.pitch` with the `RowSize.pill` pill inset by `RowSize.pillInset`.
      let t = try ctx.unwrap(title(), "title"), ap = try ctx.unwrap(favorites(), "applets"), row = try ctx.unwrap(actions(), "actions row")
      let pill1 = try ctx.unwrap(await ctx.rowFrame(d, first), "first row").insetBy(dx: 0, dy: RowSize.pillInset)
      let pill2 = try ctx.unwrap(await ctx.rowFrame(d, second), "second row").insetBy(dx: 0, dy: RowSize.pillInset)
      ctx.log("applets \(ap) title \(t) actions \(row) first \(pill1) second \(pill2)")
      ctx.expect(abs(t.width - pill1.width) < 1 && abs(t.height - RowSize.title) < 1 && abs(t.minX - pill1.minX) < 1,
                 "the title's pill matches the page column width and RowSize.title height", "title \(t.size) page \(pill1.size) expectedH \(RowSize.title)")
      ctx.expect(ap.minY > t.maxY && t.minY > row.maxY && row.minY > pill1.maxY, "applets, then the title, the actions row, the first page")
      ctx.expect(abs(ap.minY - t.maxY - Sidebar.favoritesToTitle) < 1, "favoritesToTitle from the applets to the title", "\(ap.minY - t.maxY)")
      ctx.expect(abs(t.minY - row.maxY - Sidebar.titleToActions) < 1 && abs(row.height - TabListRowMetrics.actionsHeight) < 1
                   && abs(row.minY - pill1.maxY - Sidebar.actionsToFirstPage) < 1,
                 "the actions row sits symmetrically between the title and the first page",
                 "\(t.minY - row.maxY) / \(row.height) / \(row.minY - pill1.maxY)")
      ctx.expect(abs(pill1.minY - pill2.maxY - RowSize.gap) < 1, "pages stay 4 pt apart", "\(pill1.minY - pill2.maxY)")
      _ = ctx.capture(w, "workspace-title-applets")

      // A private workspace has no favorites: the title is at the top, centered on the first workspace tile like the
      // favorites, with the actions row between it and the first page. (It shows the shared set's: the one made above
      // goes first.)
      Self.removeFavorites(app, except: before)
      app.actions.editWorkspace(ws, isPrivate: true, userInitiated: false)
      try await ctx.waitUntil("no applets in the private workspace", timeout: 3) { favorites() == nil && title() != nil }
      try await ctx.waitUntil("the title moved up", timeout: 3) { (title()?.maxY ?? 0) > t.maxY + 1 }
      let tp = try ctx.unwrap(title(), "title"), pillP = try ctx.unwrap(await ctx.rowFrame(d, first), "first row").insetBy(dx: 0, dy: RowSize.pillInset)
      ctx.log("private: title \(tp) first \(pillP)")
      // Where the first tile is with the column at its top (its laid-out frame moves when the column is scrolled).
      let column = try ctx.unwrap((d as? E2EShellAdapter)?.e2eWorkspaceListViewport(), "workspace column")
      let tileMidY = column.maxY - Metrics.workspaceTileSize / 2
      ctx.log("workspace column \(column), first tile \(String(describing: app.library.visibleWorkspaces.first { !$0.isSpecial }.flatMap { d.e2eWorkspaceTileFrame(workspaceID: $0.id.uuidString) }))")
      ctx.expect(abs(tp.midY - tileMidY) < 1, "the title's pill is centered on the first workspace tile's place",
                 "title \(tp), tile center \(tileMidY)")
      let actionsGap = Sidebar.titleToActions + TabListRowMetrics.actionsHeight + Sidebar.actionsToFirstPage
      ctx.expect(abs(tp.minY - pillP.maxY - actionsGap) < 1, "same gap to the first page, the actions row between", "\(tp.minY - pillP.maxY)")
      _ = ctx.capture(w, "workspace-title-private")
    }

    s.test("workspace title: opens Workspace Settings beside it; the name and icon are edited there (Return saves, Esc reverts, ⌥W focuses the name)",
           requires: shell.union([.foreground])) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.classicSidebarOn()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let tree = try await ctx.workspace(d, "Title", tree: [("a", [])])
      let ws = try ctx.unwrap(UUID(uuidString: tree.ws).flatMap { app.library.workspace(withID: $0) }, "workspace")
      ctx.onCleanup { ws.liveState.editingAttribute = nil }
      try await ctx.env.ensureForeground(w)
      let original = ws.title ?? ""
      @MainActor func popover() -> NSWindow? {
        NSApp.windows.first { $0 !== w && $0.isVisible && E2EViewFrames.frame("workspaceSettings.name", in: $0) != nil }
      }
      @MainActor func center(_ r: NSRect) -> NSPoint { NSPoint(x: r.midX, y: r.midY) }
      @MainActor func typingInPopover() -> Bool {
        guard let p = popover(), p.isKeyWindow, let editor = p.firstResponder as? NSTextView else { return false }
        return editor.isFieldEditor
      }

      let title = try ctx.unwrap(E2EViewFrames.frame("sidebar.workspaceTitle", in: w), "title")
      await E2EInput.hover(to: center(title), in: w)
      await E2EInput.click(at: center(title), in: w)
      try await ctx.waitUntil("Workspace Settings opens", timeout: 3) { ws.liveState.editingAttribute == .settings && popover() != nil }
      let p = try ctx.unwrap(popover(), "popover")
      ctx.expect(E2EViewFrames.frame("workspaceSettings.icon", in: p) != nil, "the icon is in the popover")
      // Beside the title, arrow pointing at its pill. The popover window's frame
      // includes shadow margins, so compare its center.
      let titleOnScreen = w.convertToScreen(title)
      ctx.expect(p.frame.midX > titleOnScreen.maxX && p.frame.minY < titleOnScreen.midY && titleOnScreen.midY < p.frame.maxY,
                 "the popover opens beside the title", "popover \(p.frame), title \(titleOnScreen)")

      // Name: click the field, type, Return saves and closes.
      let name = try ctx.unwrap(E2EViewFrames.frame("workspaceSettings.name", in: p), "name field")
      await E2EInput.click(at: NSPoint(x: name.minX + 30, y: name.midY), in: p)
      try await ctx.waitUntil("typing goes to the name field", timeout: 2) { typingInPopover() }
      await E2EInput.press("a", modifiers: .command, in: p)
      let renamed = "Title \(Int.random(in: 100...999))"
      await E2EInput.type(renamed, in: p)
      await E2EInput.press(.returnKey, in: p)
      try await ctx.waitUntil("Return renamed the workspace and closed the popover", timeout: 3) {
        ws.title == renamed && ws.liveState.editingAttribute == nil && popover() == nil
      }
      ctx.expect(ws.title != original, "renamed")

      // The ⋯ (row on or off): no ⋯ off the title; on it the ⋯ comes in, and its whole box opens the
      // settings (a click near its corner, not on the dots).
      await E2EInput.hover(to: NSPoint(x: title.midX, y: title.maxY + 200), in: w)
      try await ctx.waitUntil("no ⋯ off the title", timeout: 2) { E2EViewFrames.frame("workspaceTitle.more", in: w) == nil }
      await E2EInput.hover(to: center(title), in: w)
      try await ctx.waitUntil("the ⋯ on the hovered title", timeout: 2) { E2EViewFrames.frame("workspaceTitle.more", in: w) != nil }
      await ctx.sleep(0.25)
      let more = try ctx.unwrap(E2EViewFrames.frame("workspaceTitle.more", in: w), "the ⋯")
      ctx.expect(more.maxX <= title.maxX + 0.5, "the ⋯ at the title's end", "⋯ \(more), title \(title)")
      // The tagged frame has the title's 5 pt above and below the box: near the box's own corner.
      await E2EInput.click(at: NSPoint(x: more.minX + 3, y: more.midY - 9), in: w)
      try await ctx.waitUntil("the ⋯ opens Workspace Settings", timeout: 3) { ws.liveState.editingAttribute == .settings && popover() != nil }
      await E2EInput.click(at: NSPoint(x: w.frame.width - 40, y: w.frame.height / 2), in: w)
      try await ctx.waitUntil("and a click away closes it", timeout: 3) { ws.liveState.editingAttribute == nil && popover() == nil }

      // ⌥W opens the popover with the name focused; Esc reverts and closes.
      await E2EInput.press("w", modifiers: .option, in: w)
      try await ctx.waitUntil("⌥W opens the popover on the name", timeout: 3) { ws.liveState.editingAttribute == .title && typingInPopover() }
      let p2 = try ctx.unwrap(popover(), "popover")
      await E2EInput.type("zzz", in: p2)
      await E2EInput.press(.escape, in: p2)
      try await ctx.waitUntil("Esc closed the popover", timeout: 3) { ws.liveState.editingAttribute == nil && popover() == nil }
      ctx.expectEqual(ws.title, renamed, "Esc kept the saved name")

      // Icon: the icon button shows the picker in the popover; a pick applies at once.
      await E2EInput.click(at: center(title), in: w)
      try await ctx.waitUntil("Workspace Settings opens again", timeout: 3) { popover() != nil }
      let p3 = try ctx.unwrap(popover(), "popover")
      let settingsSize = p3.frame.size
      let icon = try ctx.unwrap(E2EViewFrames.frame("workspaceSettings.icon", in: p3), "icon button")
      await E2EInput.click(at: center(icon), in: p3)
      try await ctx.waitUntil("the icon picker shows", timeout: 3) {
        ws.liveState.editingAttribute == .icon && E2EViewFrames.frame("workspaceSettings.iconPicker", in: p3) != nil
      }
      await ctx.sleep(0.4)
      // The picker takes the settings section's place, the popover as wide and taller for it (the settings alone end
      // under their extension tiles).
      ctx.expect(abs(p3.frame.width - settingsSize.width) < 1 && p3.frame.height >= settingsSize.height - 1,
                 "the picker takes the settings section's place (as wide, never shorter)", "\(settingsSize) → \(p3.frame.size)")
      let cell = try ctx.unwrap(E2EViewFrames.frame("workspaceSettings.iconCell.🚀", in: p3), "🚀 cell")
      await E2EInput.click(at: center(cell), in: p3)
      try await ctx.waitUntil("the pick applied", timeout: 3) { ws.icon == "🚀" }
      _ = ctx.capture(w, "workspace-title-settings-icon")

      // A click on the title closes the popover (it doesn't reopen).
      await E2EInput.click(at: center(title), in: w)
      await ctx.sleep(0.5)
      ctx.expect(popover() == nil && ws.liveState.editingAttribute == nil, "a click on the title closes the popover")
    }
  }
}
