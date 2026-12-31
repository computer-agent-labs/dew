#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

/// The workspace's pinned extensions in the main page's title pill, between reload and Copy link, and
/// Ask Dew just left of Lazy Search. Every pin the row has room for is an icon, newest leftmost; a row too narrow folds
/// the newest into the trailing puzzle's list one at a time.
extension UISuites {
  /// Waits until `pill()`'s frame is steady, the window's `SideCardHostView` matches `panel.isShowingOrOpening`,
  /// all layers and masks inside `pill()` have finished their full finite animation durations, `rowClipMask` has
  /// cleared (unless it still clips `pill.bounds`), and `extra(pill)` holds.
  @MainActor private func waitTopBarPillStill(
    _ ctx: E2EContext,
    _ description: String,
    in window: NSWindow,
    panel: RightPanelState,
    app: AppState,
    timeout: TimeInterval = 5,
    pill: () -> TitlePill?,
    extra: (TitlePill) -> Bool
  ) async throws {
    try await ctx.waitUntilSteady(description, timeout: timeout, interval: 0.03, consecutiveReads: 2) {
      guard let target = pill() else { return nil as NSRect? }
      if let host = window.contentView.flatMap({ Self.firstDescendant(of: SideCardHostView.self, in: $0) }) {
        let wantPhase: SideCardHostView.Phase = panel.isShowingOrOpening ? .shown : .hidden
        guard host.phase == wantPhase, !app.sideCardSlidingOut else { return nil }
      }
      guard Self.layersAtRest(in: target, includeMasks: true, waitFullDuration: true) else { return nil }
      let maskSettled = target.layer?.mask == nil || (target.rowClip.map { !$0.contains(target.bounds) } ?? false)
      guard maskSettled, extra(target) else { return nil }
      return target.frame
    }
  }

  func addTopBarExtensionsTests(_ s: E2ESuite) {
    s.test("topbar extensions: pinned ones sit before Copy link; a 4th and 5th pin show as icons leftmost and move none of the others",
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let system = try ctx.unwrap(app.extensions, "extensions")
      let model = system.model
      let savedLayout = app.preferences.buttonLayout
      let savedScheme = app.preferences.colorScheme
      defer {
        app.preferences.buttonLayout = savedLayout
        app.preferences.colorScheme = savedScheme
        app.updatePalette()
      }
      app.preferences.buttonLayout = .standard
      let ids = try await ctx.workspace(d, "Reading", tree: [("a", [])], urls: [try ctx.fixture("/nav/a.html")])
      let wsID = try ctx.unwrap(UUID(uuidString: ids.ws), "workspace id")
      await d.e2eSelectWorkspace(id: ids.ws)
      let tabID = try ctx.unwrap(UUID(uuidString: ids["a"]), "tab id")
      let tab = try ctx.unwrap(app.library.tab(withID: tabID), "tab")
      try await ctx.clickSettledRow(d, w, ids["a"])
      try await ctx.waitUntil("the page loaded", timeout: 10) { tab.liveState.loadState == .loaded(nil) }

      let made = [try await ctx.probeExtension(),
                  try await Self.madeExtension(ctx, name: "Reading List", symbol: "bookmark.fill", color: .systemOrange),
                  try await Self.madeExtension(ctx, name: "Password Keeper", symbol: "key.fill", color: .systemBlue),
                  try await Self.madeExtension(ctx, name: "Night Owl", symbol: "moon.fill", color: .systemPurple),
                  try await Self.madeExtension(ctx, name: "Clip Notes", symbol: "paperclip", color: .systemGreen)]
      for info in made {
        try await ctx.waitUntil("Dew lists \(info.name)", timeout: 10) { model.installed.contains { $0.id == info.id } }
        model.setPinned(info.id, in: wsID, pinned: false)
      }
      ctx.onCleanup {
        if system.popup != nil { system.closePopup() }
        for info in made { model.setPinned(info.id, in: wsID, pinned: false) }
      }
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
      @MainActor func icon(_ id: String) -> NSRect? { frame("extension.pinned.\(ids.ws).\(id)") }
      let puzzleID = "extension.overflow.\(ids.ws)"
      // The pointer off the bars: no hover (reload hidden), no tooltip.
      await E2EInput.hover(to: NSPoint(x: w.frame.width / 2, y: w.frame.height / 2), in: w)

      @MainActor func captureBoth(_ name: String) async throws {
        for scheme in [ColorSchemeSetting.light, .dark] {
          app.preferences.colorScheme = scheme
          app.updatePalette()
          try await self.waitAppearance(ctx, in: w, dark: scheme == .dark)
          _ = ctx.capture(w, "topbar-extensions-\(name)-\(scheme.rawValue)")
        }
      }

      // Ask Dew after the sidebar button, on its row (Dew's own buttons).
      if let dewAgent = UIAnchors.visibleFrame("topbar.dewAgent", in: w), let toggle = UIAnchors.visibleFrame("topbar.sidebarToggle", in: w) {
        ctx.expect(dewAgent.minX >= toggle.maxX - 0.5 && abs(dewAgent.midY - toggle.midY) < 2, "Ask Dew after the sidebar button",
                   "\(dewAgent) / \(toggle)")
      } else {
        ctx.log("Ask Dew or the sidebar button not drawn (Ask Dew off here?)")
      }

      // Three pinned: each its icon after Copy link, oldest nearest the persistent trailing puzzle.
      for info in made.prefix(3) { model.setPinned(info.id, in: wsID, pinned: true) }
      let three = model.pinnedExtensions(in: wsID).map(\.id)
      try ctx.require(three.count == 3, "three pinned", "\(three)")
      try await ctx.waitUntil("three icons and persistent puzzle in the pill", timeout: 5) {
        three.allSatisfy { icon($0) != nil } && frame(puzzleID) != nil
      }
      try await ctx.waitUntilSteady("three icons at rest") { three.map(icon) + [frame(puzzleID)] }
      let link = try ctx.unwrap(frame("topbar.button.link"), "Copy link")
      let title = try ctx.unwrap(frame("topbar.title.\(tabID.uuidString)"), "the title")
      let puzzle = try ctx.unwrap(frame(puzzleID), "the persistent trailing puzzle")
      let slots = try three.map { try ctx.unwrap(icon($0), "icon of \($0)") }
      ctx.expect(link.maxX <= slots[2].minX + 0.5 && slots[2].maxX <= slots[1].minX + 0.5 && slots[1].maxX <= slots[0].minX + 0.5 && slots[0].maxX <= puzzle.minX + 0.5,
                 "after Copy link, newest leftmost to oldest nearest the trailing puzzle", "link \(link) slots \(slots) puzzle \(puzzle)")
      ctx.expect(slots.allSatisfy { $0.minX >= title.maxX && abs($0.midY - link.midY) < 2 }, "in the pill, after the title",
                 "\(slots) title \(title)")
      try await captureBoth("3")

      // A 4th: the three icons and the trailing puzzle stay exactly where they were; the 4th is an icon too, leftmost.
      model.setPinned(made[3].id, in: wsID, pinned: true)
      let four = model.pinnedExtensions(in: wsID).map(\.id)
      ctx.expect(Array(four.prefix(3)) == three, "the 4th pinned goes last", "\(four)")
      try await ctx.waitUntil("the 4th's icon in the bar", timeout: 3) { icon(four[3]) != nil }
      try await ctx.waitUntilSteady("4th icon at rest") { four.map(icon) + [frame(puzzleID)] }
      for (k, id) in four.prefix(3).enumerated() {
        let now = try ctx.unwrap(icon(id), "icon of \(id)")
        ctx.expect(abs(now.minX - slots[k].minX) < 0.5, "pinned \(k + 1) didn't move", "\(now) vs \(slots[k])")
      }
      ctx.expect(frame(puzzleID).map { abs($0.minX - puzzle.minX) < 0.5 } ?? false, "the puzzle stayed put")
      let fourth = try ctx.unwrap(icon(four[3]), "the 4th's icon in the bar")
      ctx.expect(fourth.maxX <= slots[2].minX + 0.5 && abs(fourth.midY - slots[2].midY) < 2, "the 4th leftmost of the pins",
                 "\(fourth) vs \(slots[2])")
      ctx.expect((frame("topbar.button.link")?.maxX ?? .infinity) <= fourth.minX + 0.5, "Copy link before the 4th")
      try await captureBoth("4")

      // A 5th: an icon too, leftmost; the others and the puzzle stay put.
      model.setPinned(made[4].id, in: wsID, pinned: true)
      let five = model.pinnedExtensions(in: wsID).map(\.id)
      ctx.expect(Array(five.prefix(4)) == four, "the 5th pinned goes last", "\(five)")
      try await ctx.waitUntil("the 5th's icon in the bar", timeout: 3) { icon(five[4]) != nil }
      try await ctx.waitUntilSteady("5th icon at rest") { five.map(icon) + [frame(puzzleID)] }
      ctx.expect(frame(puzzleID).map { abs($0.minX - puzzle.minX) < 0.5 } ?? false, "the puzzle stays put with a 5th")
      let fifth = try ctx.unwrap(icon(five[4]), "the 5th's icon in the bar")
      ctx.expect(fifth.maxX <= fourth.minX + 0.5 && icon(five[3]).map { abs($0.minX - fourth.minX) < 0.5 } == true,
                 "the 5th leftmost, the 4th where it was", "\(fifth) vs \(fourth)")

      // The puzzle's popover: compact icon-tile grid (ExtensionSettingsTile) for all active extensions + '+' tile.
      @MainActor func openDropdown() async throws {
        await E2EInput.hover(to: NSPoint(x: puzzle.midX, y: puzzle.midY), in: w)
        try await self.taggedAtRest(ctx, puzzleID, "puzzle hover settled", in: w)
        await E2EInput.click(at: NSPoint(x: puzzle.midX, y: puzzle.midY), in: w)
        try await ctx.waitUntil("the popover shows icon tiles for all 5 active extensions and '+'", timeout: 3) {
          five.allSatisfy { windowShowing("workspaceSettings.extension.\($0)") != nil }
            && windowShowing("workspaceSettings.addExtension") != nil
        }
        try await self.waitViewAtRest(ctx, "popover settled") { windowShowing("extension.overflow.list")?.0.contentView }
      }
      try await openDropdown()
      if let list = windowShowing("extension.overflow.list") { _ = ctx.capture(list.0, "topbar-extensions-dropdown") }
      _ = ctx.capture(w, "topbar-extensions-dropdown-window")

      // The 5th opened from its icon tile: its popup hangs from the puzzle.
      let (tw, tile) = try ctx.unwrap(windowShowing("workspaceSettings.extension.\(five[4])"), "the 5th's tile")
      await E2EInput.click(at: NSPoint(x: tile.minX + 24, y: tile.minY + 16), in: tw)
      try await ctx.waitUntil("the 5th's popup hangs from the puzzle", timeout: 10) {
        guard system.popup?.extensionID == five[4], let card = frame("extension.popover") else { return false }
        return card.maxY <= puzzle.minY + 1 && puzzle.minY - card.maxY < 24 && card.minX <= puzzle.midX && puzzle.midX <= card.maxX
      }
      try await self.taggedAtRest(ctx, "extension.popover", "extension popup settled", in: w)
      _ = ctx.capture(w, "topbar-extensions-popup-from-puzzle")
      system.closePopup()
      try await ctx.waitUntil("the popup closes", timeout: 3) { system.popup == nil }

      // Unpinned from the tile's corner pin badge: order stays steady while open, puzzle stays reachable, pins update.
      try await openDropdown()
      for id in [five[4], five[3]] {
        let (pw, badge) = try ctx.unwrap(windowShowing("workspaceSettings.extensionPin.\(id)"), "a pin badge")
        await E2EInput.click(at: NSPoint(x: badge.midX, y: badge.midY), in: pw)
        try await ctx.waitUntil("the pin badge unpins it", timeout: 3) { !model.isPinned(id, in: wsID) }
      }
      if let (rw, tileRect) = windowShowing("workspaceSettings.extension.\(five[1])") {
        await E2EInput.hover(to: NSPoint(x: tileRect.minX + 24, y: tileRect.minY + 16), in: rw)
        try await self.windowAtRest(ctx, "tile hover settled", in: rw)
      }
      if let list = windowShowing("extension.overflow.list") { _ = ctx.capture(list.0, "topbar-extensions-dropdown-mixed") }
      ctx.expect(frame(puzzleID) != nil, "persistent puzzle stays visible after unpinning")
      let thirdNow = try ctx.unwrap(icon(four[2]), "the 3rd's icon")
      ctx.expect(abs(thirdNow.minX - slots[2].minX) < 0.5, "the 3rd stayed in its place", "\(thirdNow) vs \(slots[2])")
    }

    s.test("topbar extensions: five pinned all show while their row has room, on one page and in split screen's focused row; narrowing folds them one at a time, and with the address in the sidebar only once its title is at its least",
           timeout: 180, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let system = try ctx.unwrap(app.extensions, "extensions")
      let model = system.model
      let panel = app.rightPanel
      let savedLayout = app.preferences.buttonLayout
      let savedFrame = w.frame
      // The side's width as it was: the sweep below leaves it at its least, which a later open would start from.
      let savedSideWidth = panel.savedWidth
      let (sidebarFloating, sidebarShown) = (app.layout.leftPanelFloatingEnabled, app.layout.showLeftPanel)
      ctx.onCleanup {
        if panel.isShowingOrOpening {
          panel.width = savedSideWidth
          app.toggleSplitScreen()
        }
        app.setLeftPanel(showing: sidebarShown, floating: sidebarFloating)
        app.preferences.buttonLayout = savedLayout
        w.setFrame(savedFrame, display: true)
      }
      app.preferences.buttonLayout = .standard
      app.setLeftPanel(showing: true, floating: false)
      let ids = try await ctx.workspace(d, "Many pins", tree: [("a", [])], urls: [try ctx.fixture("/nav/a.html")])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == ids.ws }, "workspace")
      await d.e2eSelectWorkspace(id: ids.ws)
      _ = try await ctx.readyBrowser(d, w, try ctx.unwrap(ids["a"], "the page"))
      let made = [try await ctx.probeExtension(),
                  try await Self.madeExtension(ctx, name: "Reading List", symbol: "bookmark.fill", color: .systemOrange),
                  try await Self.madeExtension(ctx, name: "Password Keeper", symbol: "key.fill", color: .systemBlue),
                  try await Self.madeExtension(ctx, name: "Night Owl", symbol: "moon.fill", color: .systemPurple),
                  try await Self.madeExtension(ctx, name: "Clip Notes", symbol: "paperclip", color: .systemGreen)]
      for info in made {
        try await ctx.waitUntil("Dew lists \(info.name)", timeout: 10) { model.installed.contains { $0.id == info.id } }
        model.setPinned(info.id, in: workspace.id, pinned: true)
      }
      ctx.onCleanup { for info in made { model.setPinned(info.id, in: workspace.id, pinned: false) } }
      let pins = model.pinnedExtensions(in: workspace.id).map(\.id)
      try ctx.require(pins.count == made.count, "all pinned", "\(pins)")
      @MainActor func shownPins() -> [String] { pins.filter { E2EViewFrames.frame("extension.pinned.\(ids.ws).\($0)", in: w) != nil } }
      let puzzleID = "extension.overflow.\(ids.ws)"
      await E2EInput.hover(to: NSPoint(x: w.frame.width / 2, y: w.frame.height / 2), in: w)

      // One page in a wide window: all five, the oldest nearest the puzzle.
      let screen = w.screen?.visibleFrame ?? savedFrame
      let wide = min(max(savedFrame.width, 1400), screen.width)
      w.setFrame(NSRect(x: min(savedFrame.minX, screen.maxX - wide), y: savedFrame.minY, width: wide, height: savedFrame.height), display: true)
      try await ctx.waitUntil("every pin shows on the page's row", timeout: 5) {
        shownPins().count == pins.count && E2EViewFrames.frame(puzzleID, in: w) != nil
      }
      try await self.windowAtRest(ctx, "five pins settled on one page", in: w)
      ctx.capture(w, "pins-five-one-page")
      let pitch = ExtensionPillCluster.placeWidth + ExtensionPillCluster.gap

      // The address in the sidebar: its row folds a pin before the address it draws (the host at rest) goes under the
      // least Back and Forward keep the title (64 pt, or its own width when shorter), and no sooner. This page's title is
      // shorter than its address, so a floor taken from the title would show a pin the address has no room for. At the
      // sidebar's own width, then a narrower one that folds some.
      let pageURL = try ctx.fixture("/nav/a.html")
      let tabID = try ctx.unwrap(ids["a"], "the page")
      let medium = DewType.font(13, weight: .medium)
      @MainActor func wordsWidth(_ text: String) -> CGFloat { ceil((text as NSString).size(withAttributes: [.font: medium]).width) }
      let host = AddressHost.text(try ctx.unwrap(URLComponents(url: pageURL, resolvingAgainstBaseURL: false), "the address"))
      let addressOwn = 19 + wordsWidth(host)
      @MainActor func foldFloor(_ width: CGFloat) -> CGFloat { max(32, min(64, width)) }
      let addressFloor = foldFloor(addressOwn)
      let pageTitle = try ctx.unwrap(UUID(uuidString: tabID).flatMap { app.library.tab(withID: $0)?.drawnTitle }, "the page's title")
      try ctx.require(foldFloor(19 + wordsWidth(pageTitle)) < addressFloor - 5, "the page's title is shorter than its address",
                      "title \(Int(19 + wordsWidth(pageTitle))) pt, address \(Int(addressOwn)) pt")
      // What the row keeps beside the address in the title's area: Copy link's place (reserved, shown on hover, so the
      // address has it too at rest) and the address's inset.
      let besideAddress = Metrics.topBarButtonMaxWidth + 2 * Metrics.topBarPlateGap + Metrics.appMargin + Metrics.topBarPlateGap
      let sidebarLayout = E2ESidebarLayout(app.layout)
      let savedAddress = app.preferences.addressBarInSidebar
      ctx.onCleanup {
        app.setBoolPreference(.addressBarInSidebar, savedAddress)
        sidebarLayout.restore(app.layout)
      }
      app.setBoolPreference(.addressBarInSidebar, true)
      try await ctx.waitUntil("the address in the sidebar", timeout: 5) {
        guard let f = E2EViewFrames.frame("topbar.titleBar", in: w), let bar = E2EViewFrames.frame("sidebar", in: w) else { return false }
        return bar.contains(CGPoint(x: f.midX, y: f.midY))
      }
      var sidebarPinCounts: [Int] = []
      for sidebarWidth in [app.layout.leftPanelWidth, 250] {
        app.layout.leftPanelWidth = sidebarWidth
        try await ctx.waitUntilSteady("sidebar \(Int(sidebarWidth)) pt layout steady") {
          [E2EViewFrames.frame("topbar.titleArea", in: w), E2EViewFrames.frame("topbar.title.\(tabID)", in: w)]
        }
        let shown = shownPins()
        let area = try ctx.unwrap(E2EViewFrames.frame("topbar.titleArea", in: w)?.width, "the sidebar's title area")
        let drawn = try ctx.unwrap(E2EViewFrames.frame("topbar.title.\(tabID)", in: w)?.width, "the sidebar's address")
        sidebarPinCounts.append(shown.count)
        ctx.log("sidebar \(Int(sidebarWidth)) pt: \(shown.count) of \(pins.count) pins, address drawn \(Int(drawn)) of \(Int(addressOwn)) pt, title area \(Int(area)) pt")
        ctx.expect(shown == Array(pins.prefix(shown.count)), "sidebar \(Int(sidebarWidth)) pt: the newest fold first", "\(shown)")
        ctx.expect(drawn >= addressFloor - 1, "sidebar \(Int(sidebarWidth)) pt: the address is drawn at least its least",
                   "address \(Int(drawn)) pt, least \(Int(addressFloor)) pt")
        // Its room with Copy link shown (on hover): never under its least for the pins that show (a few points for the
        // row's gaps).
        if shown.count > 0 {
          ctx.expect(area - besideAddress >= addressFloor - 5,
                     "sidebar \(Int(sidebarWidth)) pt: \(shown.count) shown with the address at its least or more",
                     "room \(Int(area - besideAddress)) pt, least \(Int(addressFloor)) pt")
        }
        if shown.count < pins.count {
          ctx.expect(area < addressFloor + besideAddress + pitch,
                     "sidebar \(Int(sidebarWidth)) pt: \(pins.count - shown.count) folded only once the address had no room for another",
                     "title area \(Int(area)) pt")
        }
        ctx.capture(w, "pins-sidebar-address-\(Int(sidebarWidth))")
      }
      ctx.expect(sidebarPinCounts.last.map { $0 < pins.count } == true, "a narrower sidebar folds some", "\(sidebarPinCounts)")
      app.setBoolPreference(.addressBarInSidebar, false)
      sidebarLayout.restore(app.layout)

      // Split screen, the side page focused: its row has the pins. At its widest all five show; narrowed step by step,
      // they fold newest first, one at a time, never while the title still has a pin's room beyond its least, down to
      // none at the narrowest.
      let side = try ctx.unwrap(app.actions.createTab(in: workspace, url: try ctx.fixture("/nav/c.html"), switchToTab: true,
                                                      displayInSideView: true), "side page")
      try await ctx.waitUntil("the side page shows", timeout: 10) {
        panel.showing && d.e2eBrowser(tabID: side.id.uuidString).map { !$0.state.isLoading && $0.state.url != nil } == true
      }
      workspace.liveState.focusedOn = .secondary
      panel.width = panel.maxWidth
      try await ctx.waitUntil("every pin shows on the focused side row", timeout: 5) {
        shownPins().count == pins.count && E2EViewFrames.frame("topbar.side.titleArea", in: w) != nil
      }
      try await self.windowAtRest(ctx, "five pins settled on side row", in: w)
      ctx.capture(w, "pins-five-split-side")
      var seen: [Int] = []
      var last = pins.count
      @MainActor func flushLayout() {
        for _ in 0..<3 {
          RunLoop.main.run(until: Date())
          w.contentView?.layoutSubtreeIfNeeded()
          w.layoutIfNeeded()
          CATransaction.flush()
          if w.contentView?.needsLayout != true { break }
        }
      }
      for sideWidth in stride(from: panel.maxWidth, through: RightPanelState.minWidth, by: -8) {
        panel.width = sideWidth
        flushLayout()
        let shown = shownPins()
        if shown.count != seen.last {
          seen.append(shown.count)
          if shown.count == pins.count - 2 {
            try await self.windowAtRest(ctx, "two folded settled", in: w)
            ctx.capture(w, "pins-two-folded-split-side")
          }
        }
        ctx.expect(last - shown.count <= 1, "side \(Int(sideWidth)) pt: one pin folds at a time", "\(shown.count) after \(last)")
        ctx.expect(shown == Array(pins.prefix(shown.count)), "side \(Int(sideWidth)) pt: the newest fold first", "\(shown)")
        if shown.count < pins.count, shown.count > 0, let room = E2EViewFrames.frame("topbar.side.titleArea", in: w)?.width {
          // The title keeps its least (`ButtonFit.titleMinimum` at most, plus its padding and Focus's mark) before a pin
          // folds: more than one pin's room past that is room a folded pin fits in.
          ctx.expect(room < ButtonFit.titleMinimum + 32 + pitch,
                     "side \(Int(sideWidth)) pt: \(pins.count - shown.count) folded only once the title had no room for another",
                     "title room \(Int(room)) pt")
        }
        last = shown.count
      }
      ctx.log("pins shown as the side row narrowed: \(seen)")
      ctx.expect(seen.first == pins.count && seen.last == 0, "from every pin down to none at the narrowest", "\(seen)")
    }

    // Split screen with five pinned extensions on local pages (each row has a project button): as the divider moves in
    // 2 pt steps, nothing the narrowing row folded comes back and nothing the widening row shows folds, with either page
    // focused (design rule M14: nothing unfolds as a row narrows). The side row has the top bar's buttons after it until
    // they fold into its "…". Then the pages private, down to a row narrow enough to fold Back: nothing comes back there
    // either.
    s.test("topbar extensions: in split screen with five pinned, a narrowing row brings nothing back and a widening one folds nothing, either page focused, and on a private page too",
           timeout: 480, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let model = try ctx.unwrap(app.extensions, "extensions").model
      let panel = app.rightPanel
      let savedLayout = app.preferences.buttonLayout
      let savedFrame = w.frame
      let savedSideWidth = panel.savedWidth
      let (sidebarFloating, sidebarShown) = (app.layout.leftPanelFloatingEnabled, app.layout.showLeftPanel)
      ctx.onCleanup {
        if panel.isShowingOrOpening {
          panel.width = savedSideWidth
          app.toggleSplitScreen()
        }
        app.setLeftPanel(showing: sidebarShown, floating: sidebarFloating)
        app.preferences.buttonLayout = savedLayout
        w.setFrame(savedFrame, display: true)
      }
      app.preferences.buttonLayout = .standard
      app.setLeftPanel(showing: true, floating: false)
      let ids = try await ctx.workspace(d, "Split pins", tree: [("a", [])], urls: [try ctx.fixture("/nav/a.html")])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == ids.ws }, "workspace")
      await d.e2eSelectWorkspace(id: ids.ws)
      _ = try await ctx.readyBrowser(d, w, try ctx.unwrap(ids["a"], "the page"))
      let made = [try await ctx.probeExtension(),
                  try await Self.madeExtension(ctx, name: "Reading List", symbol: "bookmark.fill", color: .systemOrange),
                  try await Self.madeExtension(ctx, name: "Password Keeper", symbol: "key.fill", color: .systemBlue),
                  try await Self.madeExtension(ctx, name: "Night Owl", symbol: "moon.fill", color: .systemPurple),
                  try await Self.madeExtension(ctx, name: "Clip Notes", symbol: "paperclip", color: .systemGreen)]
      for info in made {
        try await ctx.waitUntil("Dew lists \(info.name)", timeout: 10) { model.installed.contains { $0.id == info.id } }
        model.setPinned(info.id, in: workspace.id, pinned: true)
      }
      ctx.onCleanup { for info in made { model.setPinned(info.id, in: workspace.id, pinned: false) } }
      // The pointer off the rows: Copy link shows on hover.
      await E2EInput.hover(to: NSPoint(x: w.frame.width / 2, y: w.frame.height / 2), in: w)
      let screen = w.screen?.visibleFrame ?? savedFrame
      let wide = min(max(savedFrame.width, 1400), screen.width)
      w.setFrame(NSRect(x: min(savedFrame.minX, screen.maxX - wide), y: savedFrame.minY, width: wide, height: savedFrame.height), display: true)
      let side = try ctx.unwrap(app.actions.createTab(in: workspace, url: try ctx.fixture("/nav/c.html"), switchToTab: true,
                                                      displayInSideView: true), "side page")
      try await ctx.waitUntil("the side page shows", timeout: 10) {
        panel.showing && d.e2eBrowser(tabID: side.id.uuidString).map { !$0.state.isLoading && $0.state.url != nil } == true
      }
      @MainActor func pill(_ id: String) -> TitlePill? {
        var view = UIAnchors.taggedView(id, in: w)
        while let v = view, !(v is TitlePill) { view = v.superview }
        return view as? TitlePill
      }
      // What a row shows (`TitlePill.laidShown`), with the top bar's buttons after it until they fold into its "…" (they
      // fold in one order: by how many are left).
      @MainActor func shows(_ id: String) -> Set<String>? {
        pill(id).map { pill in pill.laidShown.union((0..<max(0, 12 - pill.barFolded.count)).map { "the bar's \($0)" }) }
      }
      // Each width in turn (`set`), the `narrowing` row ("side" or "main") narrowing and the other widening or kept: nothing
      // the narrowing one folded comes back, and nothing the other shows folds. A capture at each of `shots`
      // (`split-<shot>-<width>`).
      @MainActor func flushLayout() {
        for _ in 0..<3 {
          RunLoop.main.run(until: Date())
          w.contentView?.layoutSubtreeIfNeeded()
          w.layoutIfNeeded()
          CATransaction.flush()
          if w.contentView?.needsLayout != true { break }
        }
      }
      @MainActor func sweep(_ name: String, _ widths: [CGFloat], narrowing: String, set: (CGFloat) -> Void, shot: String? = nil,
                            at shots: Set<Int> = []) async throws -> (side: [Int], main: [Int]) {
        var seen: (side: [Int], main: [Int]) = ([], [])
        var last: (side: Set<String>, main: Set<String>)?
        for width in widths {
          set(width)
          // Observation updates fire on the run-loop turn, then AppKit lays TitlePill out synchronously.
          flushLayout()
          let now = (side: try ctx.unwrap(shows("topbar.side.titleBar"), "the side row"),
                     main: try ctx.unwrap(shows("topbar.titleBar"), "the main row"))
          if let shot, shots.contains(Int(width)) {
            try await self.windowAtRest(ctx, "split \(shot) \(Int(width)) settled", in: w)
            ctx.capture(w, "split-\(shot)-\(Int(width))")
          }
          if seen.side.last != now.side.count { seen.side.append(now.side.count) }
          if seen.main.last != now.main.count { seen.main.append(now.main.count) }
          if let last {
            let (narrower, other) = narrowing == "side" ? (("side", last.side, now.side), ("main", last.main, now.main))
              : (("main", last.main, now.main), ("side", last.side, now.side))
            let back = narrower.2.subtracting(narrower.1)
            ctx.expect(back.isEmpty, "\(name) at \(Int(width)) pt: the narrowing \(narrower.0) row brings nothing back",
                       "\(back.sorted()) came back")
            let gone = other.1.subtracting(other.2)
            ctx.expect(gone.isEmpty, "\(name) at \(Int(width)) pt: the \(other.0) row folds nothing", "\(gone.sorted()) folded")
          }
          last = now
        }
        ctx.log("\(name): the side row showed \(seen.side), the main row \(seen.main)")
        return seen
      }
      // The divider in 2 pt steps: going down the side row narrows and the main row widens, going up the other way.
      let (widest, narrowest) = (panel.maxWidth, RightPanelState.minWidth)
      let down = Array(stride(from: widest, through: narrowest, by: -2))
      for focus in [FocusedPane.secondary, .primary] {
        let tag = focus == .secondary ? "the side page focused" : "the main page focused"
        let shot = focus == .secondary ? "side-focused" : "main-focused"
        workspace.liveState.focusedOn = focus
        panel.width = widest
        try await self.windowAtRest(ctx, "\(tag) widest settled", in: w)
        let narrowing = try await sweep("\(tag), the side row narrowing", down, narrowing: "side", set: { panel.width = $0 },
                                        shot: shot, at: focus == .secondary ? [214, 212] : [])
        ctx.expect((narrowing.side.first ?? 0) > (narrowing.side.last ?? 0), "\(tag): the side row folds as it narrows", "\(narrowing.side)")
        _ = try await sweep("\(tag), the side row widening", Array(down.reversed()), narrowing: "main", set: { panel.width = $0 },
                            shot: shot, at: focus == .secondary ? [600, 602] : [384, 386])
      }
      // Private: the side row with the tag down to its narrowest; then, in the narrowest window, the main row (the focused
      // one, with the pins) narrowing as the sidebar and then the side widen, until Back has folded: it stays in the "…"
      // with the tag kept.
      app.actions.editWorkspace(workspace, isPrivate: true, userInitiated: false)
      ctx.onCleanup { app.actions.editWorkspace(workspace, isPrivate: false, userInitiated: false) }
      workspace.liveState.focusedOn = .secondary
      panel.width = widest
      try await ctx.waitUntil("the side page is private, its row with the Incognito tag", timeout: 10) {
        app.runtime.isPrivate(side) && shows("topbar.side.titleBar")?.contains("incognito") == true
      }
      try await self.windowAtRest(ctx, "private side widest settled", in: w)
      _ = try await sweep("a private page, the side row narrowing", down, narrowing: "side", set: { panel.width = $0 })
      let sidebarLayout = E2ESidebarLayout(app.layout)
      ctx.onCleanup { sidebarLayout.restore(app.layout) }
      workspace.liveState.focusedOn = .primary
      panel.width = narrowest
      app.layout.leftPanelWidth = LayoutState.minLeftPanelWidth
      w.setFrame(NSRect(x: savedFrame.minX, y: savedFrame.minY, width: Metrics.windowMinSize.width, height: savedFrame.height), display: true)
      try await self.windowAtRest(ctx, "private main narrowest window settled", in: w)
      _ = try await sweep("a private page, the main row narrowing as the sidebar widens",
                          Array(stride(from: LayoutState.minLeftPanelWidth, through: LayoutState.maxLeftPanelWidth, by: 2)),
                          narrowing: "main", set: { app.layout.leftPanelWidth = $0 })
      _ = try await sweep("a private page, the main row narrowing as the side widens",
                          Array(stride(from: narrowest, through: panel.maxWidth, by: 2)), narrowing: "main", set: { panel.width = $0 })
      let narrowestMain = try ctx.unwrap(shows("topbar.titleBar"), "the main row")
      ctx.log("a private main row at its narrowest (window \(Int(w.frame.width)) pt, sidebar \(Int(app.layout.leftPanelWidth)) pt, "
              + "side \(Int(panel.width)) pt, row \(Int(E2EViewFrames.frame("topbar.titleBar", in: w)?.width ?? -1)) pt): "
              + "\(narrowestMain.filter { !$0.hasPrefix("the bar's") }.sorted())")
      ctx.capture(w, "split-private-narrowest")
      ctx.expect(!narrowestMain.contains("back"), "the narrowest private row folded Back (and, from the sweep, kept it folded)",
                 "\(narrowestMain.sorted())")
    }

    // A switch between two workspaces that pin the same extensions: the icons, the puzzle and its dropdown are the front
    // workspace's (their popups hang from them, their badges unpin there), never the one switched away from. Pins are per
    // profile (one pin list for all the workspaces on a profile), so B is on a profile of its own.
    s.test("topbar extensions: two workspaces pinning the same ones; after a switch the icons and the puzzle act on the one in front",
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let system = try ctx.unwrap(app.extensions, "extensions")
      let model = system.model
      let savedLayout = app.preferences.buttonLayout
      defer { app.preferences.buttonLayout = savedLayout }
      app.preferences.buttonLayout = .standard
      let a = try await ctx.workspace(d, "Pins A", tree: [("a", [])], urls: [try ctx.fixture("/nav/a.html")])
      let b = try await ctx.workspace(d, "Pins B", tree: [("b", [])], urls: [try ctx.fixture("/nav/a.html")])
      let wsA = try ctx.unwrap(UUID(uuidString: a.ws), "A's id")
      let wsB = try ctx.unwrap(UUID(uuidString: b.ws), "B's id")
      let profileB = app.actions.createProfile(name: "E2E Pins B \(Int.random(in: 1000...9999))")
      let workspaceB = try ctx.unwrap(app.library.workspace(withID: wsB), "B's workspace")
      app.actions.setProfile(profileB.id, for: workspaceB)
      ctx.onCleanup {
        app.actions.setProfile(BrowserProfile.personalID, for: workspaceB)
        app.actions.deleteProfile(profileB.id)
      }
      let profiles = [BrowserProfile.personalID, profileB.id]
      let made = [try await ctx.probeExtension(),
                  try await Self.madeExtension(ctx, name: "Reading List", symbol: "bookmark.fill", color: .systemOrange),
                  try await Self.madeExtension(ctx, name: "Password Keeper", symbol: "key.fill", color: .systemBlue),
                  try await Self.madeExtension(ctx, name: "Night Owl", symbol: "moon.fill", color: .systemPurple)]
      for info in made {
        try await ctx.waitUntil("Dew lists \(info.name)", timeout: 10) { model.installed.contains { $0.id == info.id } }
        model.setOn(info.id, true, inProfiles: profiles)
        for ws in [wsA, wsB] { model.setPinned(info.id, in: ws, pinned: false) }
      }
      ctx.onCleanup {
        if system.popup != nil { system.closePopup() }
        for info in made { for ws in [wsA, wsB] { model.setPinned(info.id, in: ws, pinned: false) } }
      }
      @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
      @MainActor func icon(_ ws: String, _ id: String) -> NSRect? { frame("extension.pinned.\(ws).\(id)") }
      @MainActor func puzzle(_ ws: String) -> NSRect? { frame("extension.overflow.\(ws)") }
      @MainActor func middle(_ r: NSRect) -> NSPoint { NSPoint(x: r.midX, y: r.midY) }
      @MainActor func front(_ t: E2ETree, _ name: String) async throws {
        await d.e2eSelectWorkspace(id: t.ws)
        try await ctx.waitUntil("\(name)'s workspace in front", timeout: 3) { d.e2eCurrentWorkspaceID() == t.ws }
        try await ctx.clickSettledRow(d, w, t[name])
        let tab = try ctx.unwrap(UUID(uuidString: t[name]).flatMap { app.library.tab(withID: $0) }, "page \(name)")
        try await ctx.waitUntil("page \(name) loaded", timeout: 10) { tab.liveState.loadState == .loaded(nil) }
        // The pointer off the bars: no hover, no tooltip.
        await E2EInput.hover(to: NSPoint(x: w.frame.width / 2, y: w.frame.height / 2), in: w)
      }
      /// B's profile is its own Chromium profile: its popups open once the engine has `ids` there.
      @MainActor func inB(_ ids: [String], _ what: String) async throws {
        try await ctx.waitUntil("B's profile has \(what)", timeout: 60, poll: 0.25) {
          let there = await DewEngineBootstrap.isolatedProfileExtensions(app.engine, profileID: profileB.id.uuidString)?.map(\.id) ?? []
          return ids.allSatisfy(there.contains)
        }
      }
      /// `id`'s popup is open for B and hangs from `anchor`; then it closes.
      @MainActor func popupHangs(from anchor: NSRect, _ id: String, _ what: String) async throws {
        try await ctx.waitUntil("\(id)'s popup is B's and hangs from \(what)", timeout: 10) {
          guard system.popup?.extensionID == id, system.popup?.workspaceID == wsB, let card = frame("extension.popover") else { return false }
          return card.maxY <= anchor.minY + 1 && anchor.minY - card.maxY < 24 && card.minX <= anchor.midX && anchor.midX <= card.maxX
        }
        system.closePopup()
        try await ctx.waitUntil("the popup closes", timeout: 3) { system.popup == nil }
      }

      // The same one pinned in both: after the switch the icon is B's, and its popup is B's, hanging from it.
      let shared = made[0].id
      for ws in [wsA, wsB] { model.setPinned(shared, in: ws, pinned: true) }
      try await inB([shared], "the shared one")
      try await front(a, "a")
      try await ctx.waitUntil("A's icon", timeout: 5) { icon(a.ws, shared) != nil }
      try await front(b, "b")
      try await ctx.waitUntil("B's icon, none of A's", timeout: 5) { icon(b.ws, shared) != nil && icon(a.ws, shared) == nil }
      let sharedIcon = try await ctx.waitUntilSteady("B's icon settled") { icon(b.ws, shared) }
      await E2EInput.click(at: middle(sharedIcon), in: w)
      try await popupHangs(from: sharedIcon, shared, "B's icon")

      // Four pinned in each: the three pinned in both profiles, then one on in that profile only (A's Night Owl, B's Clip
      // Notes), so each puzzle holds the third and its own. After the switch the puzzle and the icons are B's.
      let ownA = made[3].id
      let ownB = try await Self.madeExtension(ctx, name: "Clip Notes", symbol: "paperclip", color: .systemGreen).id
      try await ctx.waitUntil("Dew lists Clip Notes", timeout: 10) { model.installed.contains { $0.id == ownB } }
      model.setPinned(ownA, in: wsA, pinned: false)
      model.setPinned(ownB, in: wsB, pinned: false)
      model.setOn(ownA, false, inProfiles: [profileB.id])
      model.setOn(ownB, false, inProfiles: [BrowserProfile.personalID])
      ctx.onCleanup {
        for (id, ws) in [(ownA, wsA), (ownB, wsB)] { model.setPinned(id, in: ws, pinned: false) }
        for id in [ownA, ownB] { model.setOn(id, true, inProfiles: profiles) }
      }
      for info in made[1...2] { for ws in [wsA, wsB] { model.setPinned(info.id, in: ws, pinned: true) } }
      model.setPinned(ownA, in: wsA, pinned: true)
      model.setPinned(ownB, in: wsB, pinned: true)
      let everywhere = made.prefix(3).map(\.id)
      let fourA = model.pinnedExtensions(in: wsA).map(\.id), four = model.pinnedExtensions(in: wsB).map(\.id)
      try ctx.require(fourA == everywhere + [ownA] && four == everywhere + [ownB], "the same three, then each its own",
                      "A \(fourA) / B \(four)")
      try await inB(four, "its four")
      try await front(a, "a")
      try await ctx.waitUntil("A's puzzle", timeout: 5) { puzzle(a.ws) != nil }
      try await front(b, "b")
      try await ctx.waitUntil("B's puzzle and icons, none of A's", timeout: 5) {
        puzzle(b.ws) != nil && puzzle(a.ws) == nil && four.prefix(2).allSatisfy { icon(b.ws, $0) != nil && icon(a.ws, $0) == nil }
      }
      let bPuzzle = try await ctx.waitUntilSteady("B's puzzle settled") { puzzle(b.ws) }
      let second = try ctx.unwrap(icon(b.ws, four[1]), "B's 2nd icon")
      await E2EInput.click(at: middle(second), in: w)
      try await popupHangs(from: second, four[1], "B's 2nd icon")

      @MainActor func openDropdown() async throws {
        await E2EInput.hover(to: middle(bPuzzle), in: w)
        try await self.taggedAtRest(ctx, "extension.overflow.\(b.ws)", "B's puzzle hover settled", in: w)
        await E2EInput.click(at: middle(bPuzzle), in: w)
        try await ctx.waitUntil("B's popover shows icon tiles for B's active extensions", timeout: 3) {
          four.allSatisfy { windowShowing("workspaceSettings.extension.\($0)") != nil }
        }
        try await self.waitViewAtRest(ctx, "B's popover settled") { windowShowing("extension.overflow.list")?.0.contentView }
        ctx.expect(windowShowing("workspaceSettings.extension.\(ownA)") == nil, "A's own isn't in B's dropdown")
      }
      // B's own from its dropdown: its popup is B's, hanging from B's puzzle.
      try await openDropdown()
      let (tw, tile) = try ctx.unwrap(windowShowing("workspaceSettings.extension.\(ownB)"), "B's own tile")
      await E2EInput.click(at: NSPoint(x: tile.minX + 24, y: tile.minY + 16), in: tw)
      try await popupHangs(from: bPuzzle, ownB, "B's puzzle")

      // Its pin badge unpins it in B (never touching A's pins).
      try await openDropdown()
      let (pw, badge) = try ctx.unwrap(windowShowing("workspaceSettings.extensionPin.\(ownB)"), "B's own pin badge")
      await E2EInput.click(at: middle(badge), in: pw)
      try await ctx.waitUntil("the pin badge unpins it in B", timeout: 3) { !model.isPinned(ownB, in: wsB) }
      ctx.expect(model.isPinned(ownA, in: wsA) && model.pinnedExtensions(in: wsA).map(\.id) == fourA, "A's pins as they were")
      try await ctx.waitUntil("B keeps its 3 inline icons and persistent puzzle", timeout: 3) { puzzle(b.ws) != nil && icon(b.ws, four[2]) != nil }
      try await front(a, "a")
      try await ctx.waitUntil("A's puzzle back, none of B's", timeout: 5) {
        puzzle(a.ws) != nil && icon(a.ws, fourA[2]) != nil && icon(b.ws, fourA[0]) == nil
      }

      // Off in Personal (Chrome's own copy goes off) and still pinned in B's profile: on B's page its button reads
      // active, as B's copy runs (VoiceOver and the speed runner go by the workspace's profile, not Chrome's own copy).
      let offInPersonal = four[1]
      model.setOn(offInPersonal, false, inProfiles: [BrowserProfile.personalID])
      ctx.onCleanup { model.setOn(offInPersonal, true, inProfiles: [BrowserProfile.personalID]) }
      try await ctx.waitUntil("Chrome's own copy off", timeout: 10) { model.info(offInPersonal)?.isEnabled == false }
      try await front(b, "b")
      try await ctx.waitUntil("its button on B's page reads active", timeout: 5) {
        (UIAnchors.tagged("extension.pinned.\(b.ws).\(offInPersonal)", in: w)?.view.superview?.accessibilityValue() as? String) == "active"
      }
    }

    // An extension's badge in the pill (Bitwarden's "1", say): it
    // hangs over the icon's bottom-right corner as Chrome's, whole (no edge of it cut off by its button), in the color
    // the extension set and its text color (else white or black, whichever reads), its text in the middle; light and dark.
    s.test("topbar extensions: a pinned extension's badge shows whole over its icon's corner, in the extension's colors, light and dark",
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let system = try ctx.unwrap(app.extensions, "extensions")
      let model = system.model
      if !system.controller.reportsActionChanges {
        try ctx.envBlocked("this engine doesn't read extensions' action state (no Chromium patch 0013)")
      }
      let savedLayout = app.preferences.buttonLayout
      let savedScheme = app.preferences.colorScheme
      defer {
        app.preferences.buttonLayout = savedLayout
        app.preferences.colorScheme = savedScheme
        app.updatePalette()
      }
      app.preferences.buttonLayout = .standard
      let ids = try await ctx.workspace(d, "Badge", tree: [("a", [])], urls: [try ctx.fixture("/extension/page.html", ["tab": "badge"])])
      let wsID = try ctx.unwrap(UUID(uuidString: ids.ws), "workspace id")
      await d.e2eSelectWorkspace(id: ids.ws)
      try await ctx.clickSettledRow(d, w, ids["a"])
      let page = try ctx.unwrap(d.e2eBrowser(tabID: ids["a"]), "the page's browser")
      _ = try await ctx.waitForJS(page, "window.__result && window.__result.csRan && window.__result.csResponse && true", timeout: 15)
      let probe = try await ctx.probeExtension()
      try await ctx.waitUntil("Dew lists the probe", timeout: 10) { model.info(probe.id) != nil }
      model.setPinned(probe.id, in: wsID, pinned: true)
      ctx.onCleanup { model.setPinned(probe.id, in: wsID, pinned: false) }
      let buttonID = "extension.pinned.\(ids.ws).\(probe.id)"
      let badgeID = "extension.badge.\(ids.ws).\(probe.id)"
      try await ctx.waitUntil("the probe's icon in the pill", timeout: 5) { E2EViewFrames.frame(buttonID, in: w) != nil }
      // The pointer off the bars: no hover fill under the badge.
      await E2EInput.hover(to: NSPoint(x: w.frame.width / 2, y: w.frame.height / 2), in: w)

      /// Bitwarden's own dark slate: a color no default is.
      let slate = E2ECapture.Pixel(hex: "#294e5f")
      @MainActor func check(_ text: String, ink: E2ECapture.Pixel, _ name: String) async throws {
        try await ctx.waitUntil("badge \"\(text)\" on the icon", timeout: 5) {
          system.actionAppearance(probe.id, in: wsID)?.badgeText == text && E2EViewFrames.frame(badgeID, in: w) != nil
        }
        for scheme in [ColorSchemeSetting.light, .dark] {
          app.preferences.colorScheme = scheme
          app.updatePalette()
          try await self.waitAppearance(ctx, in: w, dark: scheme == .dark)
          let what = "\"\(text)\" (\(scheme.rawValue))"
          let button = try ctx.unwrap(E2EViewFrames.frame(buttonID, in: w), "the icon's button")
          let badge = try ctx.unwrap(E2EViewFrames.frame(badgeID, in: w), "the badge")
          let image = try ctx.unwrap(E2ECapture.windowImage(w), "a capture of the window")
          Self.attachCrop(ctx, image, w, button.insetBy(dx: -30, dy: -6), "topbar-extension-badge-\(name)-\(scheme.rawValue)")
          // Window coordinates, bottom-left origin: the 16 pt icon is centered in its 28 × 28 button plate.
          let frames = "badge \(badge), button \(button)"
          ctx.expect(abs(badge.maxX - (button.midX + 8 + 5)) <= 0.5, "badge \(what) ends 5 pt past the icon's right edge", frames)
          ctx.expect(abs(badge.midY - (button.midY - 8)) <= 1, "badge \(what) centered on the icon's bottom edge", frames)
          ctx.expect(badge.width >= 11.5 && badge.height >= 10.5, "badge \(what) at least 12 × 11 pt", frames)
          let pixels = try ctx.unwrap(E2ERegion(image, w, badge.insetBy(dx: -2, dy: -2)), "the badge's pixels")
          // Its fill at each edge's middle, just inside: what its button cut off shows the bar instead.
          let edges: [(String, NSPoint)] = [("left", NSPoint(x: badge.minX + 1.25, y: badge.midY)),
                                            ("right", NSPoint(x: badge.maxX - 1.25, y: badge.midY)),
                                            ("top", NSPoint(x: badge.midX, y: badge.maxY - 1.25)),
                                            ("bottom", NSPoint(x: badge.midX, y: badge.minY + 1.25))]
          for (edge, point) in edges {
            let p = pixels.pixel(at: point)
            ctx.expect(p.map { $0.close(to: slate, tolerance: 24) } ?? false,
                       "badge \(what): its \(edge) edge is the extension's color, not cut off", "\(p.map(\.description) ?? "nil") vs \(slate), \(frames)")
          }
          // Its text: the pixels nearer the text color than the fill, in the text color, in the badge's middle.
          let inked = pixels.pixels(in: badge.insetBy(dx: 1, dy: 1)).filter { Self.distance($0.1, ink) < Self.distance($0.1, slate) }
          let strongest = inked.min { Self.distance($0.1, ink) < Self.distance($1.1, ink) }
          ctx.expect(inked.count >= 3 && strongest.map { Self.distance($0.1, ink) <= 60 } == true,
                     "badge \(what): its text in \(ink)", "\(inked.count) pixels, nearest \(strongest.map { $0.1.description } ?? "none")")
          if !inked.isEmpty {
            let cx = inked.map(\.0.x).reduce(0, +) / CGFloat(inked.count)
            let cy = inked.map(\.0.y).reduce(0, +) / CGFloat(inked.count)
            ctx.expect(abs(cx - badge.midX) <= 1.5 && abs(cy - badge.midY) <= 1.5, "badge \(what): its text in its middle",
                       "text center (\(cx), \(cy)), \(frames)")
          }
        }
      }

      // Bitwarden's login count: one character on its own dark slate, the text left to Dew (white reads on it).
      _ = try await Self.setProbeAction(ctx, page, badge: "1", color: "#294e5f")
      try await check("1", ink: E2ECapture.Pixel(hex: "#ffffff"), "one")
      // Its own text color too, and two characters growing leftward from the same right end.
      _ = try await Self.setProbeAction(ctx, page, badge: "12", textColor: "#ffeb3b")
      try await check("12", ink: E2ECapture.Pixel(hex: "#ffeb3b"), "two")
    }

    s.test("topbar extensions: on the bar's move, the Extensions button's edge covers pins that fold and uncovers pins that unfold, each holding still on screen while it's cut; Back, Forward and Reload come in from under the title",
           timeout: 180, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let model = try ctx.unwrap(app.extensions?.model, "extensions")
      let panel = app.rightPanel
      let prefs = app.preferences
      let (wasLayout, frame) = (prefs.buttonLayout, w.frame)
      let (sidebarShown, sidebarFloating) = (app.layout.showLeftPanel, app.layout.leftPanelFloatingEnabled)
      let (placement, addressInSidebar) = (app.sidebarPlacement, prefs.addressBarInSidebar)
      ctx.onCleanup {
        prefs.buttonLayout = wasLayout
        if panel.isShowingOrOpening { panel.showing = false }
        app.setBoolPreference(.addressBarInSidebar, addressInSidebar)
        app.sidebarPlacement = placement
        app.setLeftPanel(showing: sidebarShown, floating: sidebarFloating)
        w.setFrame(frame, display: true)
      }
      // The top bar's own title pill, where the pins are.
      prefs.buttonLayout = .standard
      app.sidebarPlacement = .left
      app.setBoolPreference(.addressBarInSidebar, false)
      app.setLeftPanel(showing: true, floating: false)
      if panel.isShowingOrOpening { panel.showing = false }
      let content = try ctx.unwrap(w.contentView, "content view")
      let root = try ctx.unwrap(content.layer, "content layer")
      let made = [try await ctx.probeExtension(),
                  try await Self.madeExtension(ctx, name: "Reading List", symbol: "bookmark.fill", color: .systemOrange),
                  try await Self.madeExtension(ctx, name: "Night Owl", symbol: "moon.fill", color: .systemPurple),
                  try await Self.madeExtension(ctx, name: "Clip Notes", symbol: "paperclip", color: .systemGreen)]
      for info in made {
        try await ctx.waitUntil("Dew lists \(info.name)", timeout: 10) { model.installed.contains { $0.id == info.id } }
      }
      await E2EInput.hover(to: NSPoint(x: content.bounds.midX, y: content.bounds.midY), in: w)

      /// Where `layer` is drawn now (its presentation), in the content view's layer, along x.
      @MainActor func shownX(_ layer: CALayer) -> (minX: CGFloat, maxX: CGFloat)? {
        var x: CGFloat = 0
        var at: CALayer = layer
        let width = (layer.presentation() ?? layer).bounds.width
        while at !== root {
          guard let parent = at.superlayer else { return nil }
          x += (at.presentation() ?? at).frame.minX - (parent.presentation() ?? parent).bounds.minX
          at = parent
        }
        return (x, x + width)
      }
      @MainActor func opacity(_ layer: CALayer) -> Float { (layer.presentation() ?? layer).opacity }
      /// The page's own title pill (`titleTag`, set once the page is up) and its Extensions button: another workspace's
      /// pill can still hold a tagged one.
      var titleTag = ""
      @MainActor func titlePill() -> TitlePill? {
        var view = UIAnchors.taggedView(titleTag, in: w)
        while let at = view, !(at is TitlePill) { view = at.superview }
        return view as? TitlePill
      }
      /// What the Extensions button draws: its pins, the ghost and the puzzle (not the invisible anchor over it).
      @MainActor func drawn(_ cluster: ExtensionPillCluster) -> [NSView] {
        cluster.subviews.filter { !$0.isHidden && ($0 is ExtensionIconButton || $0 is ExtensionPillOverflowButton || $0 is ExtensionGhost) }
      }
      @MainActor func cluster() -> ExtensionPillCluster? {
        titlePill()?.subviews.lazy.compactMap { $0 as? ExtensionPillCluster }.first
      }

      @MainActor func pillField(_ pill: TitlePill, _ name: String) -> NSView? {
        Mirror(reflecting: pill).children.first { $0.label == name }?.value as? NSView
      }
      /// The row's items as drawn, against its start (`rowX`): its buttons, the project button, each pin and puzzle in
      /// the Extensions button, and the title's end.
      @MainActor func rowPlaces(_ pill: TitlePill, from rowX: CGFloat) -> [String: (minX: CGFloat, maxX: CGFloat)] {
        var places: [String: (minX: CGFloat, maxX: CGFloat)] = [:]
        if let group = pillField(pill, "titleGroup"), !group.isHidden, let layer = group.layer, var at = shownX(layer) {
          // A narrowing title is held at its width through the move, its end its mask's edge.
          if let m = shownMask(layer) { at.maxX = min(at.maxX, at.minX + m.frame.maxX) }
          places["title end"] = (at.maxX - rowX, at.maxX - rowX)
        }
        if let chip = pillField(pill, "project"), !chip.isHiddenOrHasHiddenAncestor, let at = chip.layer.flatMap(shownX) {
          places["project"] = (at.minX - rowX, at.maxX - rowX)
        }
        for view in pill.subviews {
          // Not one being covered or uncovered (cut): one that stays never is.
          guard let button = view as? PillIconButton, !button.isHidden, button.layer?.mask == nil,
                let at = button.layer.flatMap(shownX) else { continue }
          places["\(button.symbol) \(ObjectIdentifier(button).hashValue % 10_000)"] = (at.minX - rowX, at.maxX - rowX)
        }
        if let cluster = cluster(), !cluster.isHidden {
          // Not one being covered or uncovered (cut): a pin that stays never is.
          for view in drawn(cluster) where view.layer?.mask == nil {
            guard let at = view.layer.flatMap(shownX) else { continue }
            places["\(type(of: view)) \(ObjectIdentifier(view).hashValue % 10_000)"] = (at.minX - rowX, at.maxX - rowX)
          }
        }
        return places
      }
      /// Where the title's drawing ends: its words as far as its group lets them show, else its favicon. The group runs
      /// past what it draws (its room before the words, or no words).
      @MainActor func titleDrawnEnd(_ pill: TitlePill) -> CGFloat? {
        func field(_ name: String) -> NSView? { Mirror(reflecting: pill).children.first { $0.label == name }?.value as? NSView }
        guard let group = field("titleGroup"), !group.isHidden, let layer = group.layer, var groupAt = shownX(layer) else { return nil }
        // A narrowing title is held at its width through the move, its end its mask's edge.
        if let m = shownMask(layer) { groupAt.maxX = min(groupAt.maxX, groupAt.minX + m.frame.maxX) }
        var end: CGFloat = groupAt.minX
        if let favicon = field("favicon"), !favicon.isHidden, let at = favicon.layer.flatMap(shownX) { end = max(end, min(at.maxX, groupAt.maxX)) }
        // Hidden when there are no words; at rest they can be drawn by their own layer in the label's place.
        if let words = field("title"), !words.isHidden, let at = words.layer.flatMap(shownX), groupAt.maxX > at.minX + 0.5 {
          end = max(end, min(at.maxX, groupAt.maxX))
        }
        return end
      }
      /// How much of `layer` (drawn at `at`) its mask, if any, lets show, along x.
      @MainActor func visible(_ layer: CALayer, _ at: (minX: CGFloat, maxX: CGFloat)) -> (minX: CGFloat, maxX: CGFloat) {
        guard let m = layer.mask else { return at }
        let f = (m.presentation() ?? m).frame
        return (max(at.minX, at.minX + f.minX), min(at.maxX, at.minX + f.maxX))
      }
      /// The last `sampled` move's timing: when the action ran, the first sample after it, the longest gap between two.
      var sampling = ""
      /// One move (`action`), sampled every 4 ms from before it until it's over: each pin's and the Extensions button's
      /// place against the row's end and clip, how much of each shows, and how much of Back, Forward and Reload, the
      /// Extensions button and the row's "…" shows against the title.
      @MainActor func sampled(_ name: String, tabID: String, for seconds: TimeInterval = 1.2, _ action: () -> Void) async throws -> [PinFoldSample] {
        let pill = try ctx.unwrap(titlePill(), "the main row")
        let title = try ctx.unwrap(UIAnchors.tagged("topbar.title.\(tabID)", in: w)?.view, "the title")
        let samples = PinFoldSamples()
        let start = ProcessInfo.processInfo.systemUptime
        let timer = CFRunLoopTimerCreateWithHandler(nil, CFAbsoluteTimeGetCurrent(), 0.004, 0, 0) { _ in
          MainActor.assumeIsolated {
            guard let pillLayer = pill.layer, let row = shownX(pillLayer) else { return }
            // The row's clip (its mask while the bar moves), else where it's set.
            let clipMaxX = (pillLayer.mask.map { m in row.minX + (m.presentation() ?? m).frame.maxX })
              ?? row.minX + (pill.rowClip?.maxX ?? pill.bounds.width)
            var sample = PinFoldSample(time: ProcessInfo.processInfo.systemUptime - start, rowMaxX: row.maxX, clipMaxX: clipMaxX)
            if let cluster = cluster(), !cluster.isHidden {
              if let layer = cluster.layer, let at = shownX(layer) {
                sample.clusterX = (at.minX, at.maxX)
                sample.clusterShown = visible(layer, at)
              }
              for view in drawn(cluster) {
                guard let layer = view.layer, let at = shownX(layer) else { continue }
                let shown = visible(layer, at)
                sample.places[ObjectIdentifier(view)] = (at.minX, at.maxX, opacity(layer) * (cluster.layer.map(opacity) ?? 1),
                                                         String(describing: type(of: view)), shown.minX, shown.maxX)
              }
            }
            if let tag = pillField(pill, "incognitoTag"), !tag.isHidden, let at = tag.layer.flatMap(shownX) { sample.tagX = at }
            sample.row = rowPlaces(pill, from: row.minX)
            if let group = pillField(pill, "titleGroup"), !group.isHidden, let at = group.layer.flatMap(shownX) { sample.titleLeadX = at.minX }
            if !title.isHiddenOrHasHiddenAncestor, let titleLayer = title.layer, let titleAt = shownX(titleLayer) {
              let drawnEnd = titleDrawnEnd(pill) ?? titleAt.maxX
              // What stands after the title (the Extensions button, the row's "…") drawn over what it draws.
              var after: [(String, CALayer)] = []
              if let layer = cluster()?.layer, cluster()?.isHidden == false { after.append(("the Extensions button", layer)) }
              for view in pill.subviews where (view as? PillIconButton)?.symbol == "ellipsis" && !view.isHidden {
                if let layer = view.layer { after.append(("the \u{2026}", layer)) }
              }
              for (name, layer) in after {
                guard opacity(layer) > 0.05, let at = shownX(layer), at.minX > titleAt.minX else { continue }
                let shown = visible(layer, at)
                if shown.maxX - shown.minX > 0.5, shown.minX < drawnEnd - 0.5 {
                  sample.overTitle.append("\(name) drawn from \(shown.minX), the title to \(drawnEnd)")
                }
              }
              for view in pill.subviews where (view is NavButton || (view as? PillIconButton)?.symbol == "arrow.clockwise") {
                guard !view.isHidden, let layer = view.layer, opacity(layer) > 0.05, let at = shownX(layer) else { continue }
                // How far it's drawn: to its mask's edge when it has one.
                let visibleMaxX = layer.mask.map { m in min(at.maxX, at.minX + (m.presentation() ?? m).frame.maxX) } ?? at.maxX
                if visibleMaxX > titleAt.minX + 0.5, at.minX < titleAt.minX {
                  sample.navOverTitle.append("\(type(of: view)) drawn to \(visibleMaxX), title from \(titleAt.minX)")
                }
              }
            }
            samples.list.append(sample)
          }
        }
        CFRunLoopAddTimer(CFRunLoopGetMain(), timer, .commonModes)
        await ctx.sleep(0.1)
        let acted = ProcessInfo.processInfo.systemUptime - start
        action()
        await ctx.sleep(seconds)
        CFRunLoopTimerInvalidate(timer)
        ctx.log("\(name): \(samples.list.count) samples over \(String(format: "%.2f", samples.list.last?.time ?? 0)) s")
        let times = samples.list.map(\.time)
        let gap = zip(times, times.dropFirst()).map { $1 - $0 }.max() ?? 0
        let after = times.first { $0 > acted }.map { String(format: "+%.0f ms", ($0 - acted) * 1000) } ?? "none"
        sampling = String(format: "the action at %.3f s, the first sample after it %@, the longest gap %.0f ms", acted, after, gap * 1000)
        return samples.list
      }
      /// A pin or the Extensions button stepping a place on its own between two samples: moving both against the row's
      /// end and on screen. Those that stay ride the row's end; those being covered or uncovered hold still on screen.
      @MainActor func steps(_ samples: [PinFoldSample], _ name: String) -> [String] {
        var found: [String] = []
        var first: Int?
        for (i, (a, b)) in zip(samples, samples.dropFirst()).enumerated() {
          for (id, now) in b.places where now.maxX - now.x >= 1 {
            guard let was = a.places[id], was.shownMaxX - was.shownX > 0.5, now.shownMaxX - now.shownX > 0.5 else { continue }
            let moved = (now.x - b.rowMaxX) - (was.x - a.rowMaxX)
            if abs(moved) > 16, abs(now.x - was.x) > 16 {
              found.append("at \(String(format: "%.3f", b.time)) s: \(Int(moved)) pt against the row's end")
              first = first ?? i
            }
          }
        }
        // Around the first step, every sample: the row's end, the Extensions button and each place against it (at opacity).
        if let first {
          for s in samples[max(0, first - 6)...min(samples.count - 1, first + 6)] {
            let places = s.places.values.sorted { $0.x < $1.x }
              .map { "\($0.kind) \(Int(($0.x - s.rowMaxX).rounded()))+\(Int(($0.maxX - $0.x).rounded())) showing \(Int(($0.shownMaxX - $0.shownX).rounded()))@\(String(format: "%.2f", $0.opacity))" }.joined(separator: " ")
            let box = s.clusterX.map { "\(Int(($0.minX - s.rowMaxX).rounded()))…\(Int(($0.maxX - s.rowMaxX).rounded()))" } ?? "-"
            ctx.log("\(name) \(String(format: "%.3f", s.time)) s: row end \(Int(s.rowMaxX)), box \(box), places \(places)")
          }
        }
        return found
      }
      /// A pin drawn past the row's clip.
      @MainActor func pastClip(_ samples: [PinFoldSample]) -> [String] {
        samples.flatMap { s in
          s.places.values.filter { $0.opacity > 0.05 && $0.shownMaxX - $0.shownX > 0.5 && $0.shownMaxX > s.clipMaxX + 0.5 }
            .map { "at \(String(format: "%.3f", s.time)) s: to \($0.shownMaxX), the clip at \(s.clipMaxX), opacity \($0.opacity)" }
        }
      }
      /// A pin drawn before the Extensions button's leading edge (its cut), or part way faded: pins fold under the edge,
      /// whole, never fading.
      @MainActor func notCut(_ samples: [PinFoldSample]) -> [String] {
        samples.flatMap { s -> [String] in
          let edge = s.clusterShown?.minX ?? -.infinity
          return s.places.values.compactMap { p in
            let at = String(format: "%.3f", s.time)
            if p.opacity > 0.01, p.opacity < 0.99 { return "at \(at) s: a \(p.kind) at opacity \(p.opacity)" }
            if p.shownMaxX - p.shownX > 0.5, p.shownX < edge - 0.5 {
              return "at \(at) s: a \(p.kind) drawn from \(p.shownX), the Extensions button's edge at \(edge)"
            }
            return nil
          }
        }
      }
      /// A pin shown over another pin, the ghost or the puzzle, or past the puzzle (the Extensions button's end): what stays
      /// beside a pin covers it as it passes, from wherever it's drawn, a move turned back included.
      @MainActor func under(_ samples: [PinFoldSample]) -> [String] {
        samples.flatMap { s -> [String] in
          let at = String(format: "%.3f", s.time)
          let shown = s.places.values.filter { $0.opacity > 0.05 && $0.shownMaxX - $0.shownX > 0.5 }
          let puzzle = shown.first { $0.kind == "ExtensionPillOverflowButton" }
          return shown.filter { $0.kind == "ExtensionIconButton" }.compactMap { p in
            if let puzzle, p.shownMaxX > puzzle.shownX + 0.5 {
              return "at \(at) s: a pin shown to \(p.shownMaxX), the Extensions button from \(puzzle.shownX)"
            }
            let over = shown.first { o in o.x != p.x && min(o.shownMaxX, p.shownMaxX) - max(o.shownX, p.shownX) > 0.5 }
            return over.map { "at \(at) s: a pin shown \(p.shownX)…\(p.shownMaxX) over a \($0.kind) at \($0.shownX)…\($0.shownMaxX)" }
          }
        }
      }
      /// A pin that goes or comes not showing what the nearest pin or Extensions button that stays after it leaves of it:
      /// whole until that edge reaches it, then cut at that edge, and gone once it's past. One that vanishes or appears at
      /// once shows that in every run, however fast the edge passes; a frame that lands with the edge over a pin is up to
      /// the frame's timing, so that's not asked. Two samples in a row, since one place can show a frame's change a few ms
      /// before another does. Every move it's asked about folds or unfolds a pin, so one with no such pin to check fails.
      @MainActor func coverBreaks(_ samples: [PinFoldSample]) -> [String] {
        guard let first = samples.first, let last = samples.last else { return ["no samples"] }
        func showing(_ p: (x: CGFloat, maxX: CGFloat, opacity: Float, kind: String, shownX: CGFloat, shownMaxX: CGFloat)?) -> CGFloat {
          guard let p, p.opacity > 0.05 else { return 0 }
          return max(0, min(p.shownMaxX, p.maxX) - max(p.shownX, p.x))
        }
        let stays = last.places.filter { id, p in showing(p) > 0.5 && samples.allSatisfy { $0.places[id] != nil } }
        var found: [String] = []
        var checked = 0
        for id in Set(first.places.keys).union(last.places.keys) where stays[id] == nil {
          guard let at = first.places[id] ?? last.places[id], at.kind == "ExtensionIconButton" else { continue }
          let after = stays.keys.filter { q in max(first.places[q]!.x, last.places[q]!.x) > at.x + 0.5 }
          guard !after.isEmpty else { continue }
          checked += 1
          var off = 0
          for s in samples {
            let edge = after.compactMap { s.places[$0]?.x }.min() ?? .infinity
            let leaves = min(max(edge - at.x, 0), at.maxX - at.x)
            let shown = showing(s.places[id])
            off = abs(shown - leaves) > 1 ? off + 1 : 0
            if off == 2 {
              found.append(String(format: "at %.3f s: a pin at %.1f shows %.1f pt, what stays after it (from %.1f) leaves %.1f",
                                  s.time, at.x, shown, edge, leaves))
              break
            }
          }
        }
        return checked == 0 ? ["no pin went or came with something staying after it"] : found
      }
      /// A pin moving on screen while it's part way covered: one being covered or uncovered holds still in the window
      /// while the edge passes over it (its drawn x within a point), whatever the row does around it.
      @MainActor func movedWhileCut(_ samples: [PinFoldSample]) -> [String] {
        var span: [ObjectIdentifier: (kind: String, minX: CGFloat, maxX: CGFloat)] = [:]
        for s in samples {
          for (id, p) in s.places where p.shownMaxX - p.shownX > 0.5 && p.shownMaxX - p.shownX < p.maxX - p.x - 0.5 {
            let was = span[id] ?? (p.kind, p.x, p.x)
            span[id] = (p.kind, min(was.minX, p.x), max(was.maxX, p.x))
          }
        }
        return span.values.filter { $0.maxX - $0.minX > 1 }.map { "a \($0.kind) drawn from \($0.minX) to \($0.maxX) while cut" }
      }
      /// Every check of one move.
      @MainActor func checkMove(_ samples: [PinFoldSample], _ name: String) {
        let apart = togetherBreaks(samples.map { (time: $0.time, places: $0.row) })
        ctx.expect(apart.isEmpty, "\(name): what stays moves together: two neighbors never close under their gap, and narrowing, "
                   + "the left one stands still until the right one is its gap at rest from it", apart.prefix(4).joined(separator: "; "))
        let kept = goesInPlace(samples)
        ctx.expect(kept.isEmpty, "\(name): what goes keeps its place and shows until the edges have covered it",
                   kept.prefix(4).joined(separator: "; "))
        let stepped = steps(samples, name)
        ctx.expect(stepped.isEmpty, "\(name): no pin or Extensions button steps a place on its own", stepped.prefix(4).joined(separator: "; "))
        let uncut = notCut(samples)
        ctx.expect(uncut.isEmpty, "\(name): pins fold whole under the Extensions button's edge, none fading or drawn before it",
                   uncut.prefix(4).joined(separator: "; "))
        let cover = coverBreaks(samples)
        ctx.expect(cover.isEmpty, "\(name): a pin that goes or comes is covered or uncovered by what stays after it as it passes",
                   cover.prefix(4).joined(separator: "; "))
        let moved = movedWhileCut(samples)
        ctx.expect(moved.isEmpty, "\(name): a pin being covered or uncovered holds still on screen", moved.prefix(4).joined(separator: "; "))
        let covered = under(samples)
        ctx.expect(covered.isEmpty, "\(name): no pin shows over what stays beside it or past the Extensions button",
                   covered.prefix(4).joined(separator: "; "))
        let past = pastClip(samples)
        ctx.expect(past.isEmpty, "\(name): no pin drawn past the row's clip", past.prefix(4).joined(separator: "; "))
        let over = samples.flatMap { s in (s.navOverTitle + s.overTitle).map { "at \(String(format: "%.3f", s.time)) s: \($0)" } }
        ctx.expect(over.isEmpty, "\(name): Back, Forward, Reload, the Extensions button and the \u{2026} never drawn over the title",
                   over.prefix(4).joined(separator: "; "))
      }
      /// The pins and Extensions button drawn now.
      @MainActor func drawnCount() -> Int { cluster().map { drawn($0).count } ?? 0 }
      /// After the move: only the pins shown and the Extensions button are left, whole.
      @MainActor func settled(_ what: String) -> Int {
        guard let cluster = cluster() else { ctx.expect(false, "\(what): the Extensions button shows", "no cluster"); return 0 }
        let views = drawn(cluster)
        let faint = views.filter { $0.isHidden || ($0.layer?.opacity ?? 1) < 0.99 || $0.layer?.mask != nil }
        ctx.expect(faint.isEmpty, "\(what): nothing left cut, fading or hidden in the Extensions button", "\(faint.count) of \(views.count)")
        ctx.expect(!cluster.isHidden && (cluster.layer?.opacity ?? 1) > 0.99 && cluster.layer?.mask == nil,
                   "\(what): the Extensions button shows whole",
                   "hidden \(cluster.isHidden), opacity \(cluster.layer?.opacity ?? -1), cut \(cluster.layer?.mask != nil)")
        return views.count
      }

      // Wide enough for every pin, until the panel's home opens: the pins fold, one place at a time against the row's end.
      w.setFrame(NSRect(x: frame.minX, y: frame.minY, width: 1040, height: frame.height), display: true)
      let ids = try await ctx.workspace(d, "Folding pins", tree: [("main", [])], urls: [try ctx.fixture("/nav/a.html")])
      let ws = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == ids.ws }, "workspace")
      await d.e2eSelectWorkspace(id: ids.ws)
      let tabID = try ctx.unwrap(ids["main"], "main page")
      _ = try await ctx.readyBrowser(d, w, tabID)
      titleTag = "topbar.title.\(tabID)"
      for info in made { model.setPinned(info.id, in: ws.id, pinned: true) }
      ctx.onCleanup { for info in made { model.setPinned(info.id, in: ws.id, pinned: false) } }
      do {
        try await ctx.waitUntil("the pins show", timeout: 10) { cluster().map { $0.subviews.count >= 3 } == true }
      } catch {
        ctx.log("pins: \(model.pinnedExtensions(in: ws.id).count) pinned, the row \(titlePill() == nil ? "not found" : "found"), Extensions button \(cluster() == nil ? "not shown" : "with \(cluster()?.subviews.count ?? 0) views"), \(UIAnchors.frames("topbar.extensions", in: w).count) tagged")
        throw error
      }
      @MainActor func waitBarStill(_ what: String, timeout: TimeInterval = 5) async throws {
        try await self.waitTopBarPillStill(ctx, what, in: w, panel: panel, app: app, timeout: timeout, pill: titlePill) { _ in
          guard let cluster = cluster(), !cluster.isHidden else { return true }
          return (cluster.layer?.opacity ?? 1) > 0.99 && cluster.layer?.mask == nil
            && drawn(cluster).allSatisfy { !$0.isHidden && ($0.layer?.opacity ?? 1) >= 0.99 && $0.layer?.mask == nil }
        }
      }
      try await waitBarStill("the pins settled")
      // The widest window, from 1040 down, where every pin shows with the home closed and opening it folds one: the
      // project button goes to its icon before any pin folds, so how wide depends on the row.
      var foldWidth: CGFloat?
      for width in stride(from: CGFloat(1040), through: 820, by: -20) {
        w.setFrame(NSRect(x: frame.minX, y: frame.minY, width: width, height: frame.height), display: true)
        try await waitBarStill("width \(Int(width)) settled")
        let closed = drawnCount()
        app.toggleSidePage()
        try await ctx.waitUntil("the panel's home opens", timeout: 5) { panel.showing }
        try await waitBarStill("width \(Int(width)) home open settled")
        let open = drawnCount()
        app.toggleSidePage()
        try await ctx.waitUntil("the panel's home closes", timeout: 5) { !panel.isShowingOrOpening }
        try await waitBarStill("width \(Int(width)) home close settled")
        if closed == made.count + 1, open < closed { foldWidth = width; break }
      }
      let tag = try ctx.unwrap(foldWidth.map { "\(Int($0))" }, "a window, 1040 pt or narrower, where the home opening folds a pin")
      let wide = settled("\(tag), the home closed")
      let opening = try await sampled("\(tag) home open", tabID: tabID) { app.toggleSidePage() }
      try await ctx.waitUntil("the panel's home opens", timeout: 5) { panel.showing }
      try await waitBarStill("\(tag) home open settled")
      ctx.log("\(tag) home open: \(sampling); the fold: \(cluster()?.lastFold ?? "none")")
      let folded = settled("\(tag), the home open")
      ctx.log("\(tag): \(wide) places with the home closed, \(folded) with it open")
      try ctx.require(folded < wide, "the home opening folds a pin at \(tag)", "\(wide) → \(folded)")
      checkMove(opening, "\(tag) home open")
      let closing = try await sampled("\(tag) home close", tabID: tabID) { app.toggleSidePage() }
      try await ctx.waitUntil("the panel's home closes", timeout: 5) { !panel.isShowingOrOpening }
      try await waitBarStill("\(tag) home close settled")
      ctx.expect(settled("\(tag), the home closed again") == wide, "\(tag): closing the home brings every pin back", "\(wide)")
      checkMove(closing, "\(tag) home close")

      // Narrow: the home closing unfolds the pins while the row's clip still widens, and Forward and Reload come back.
      w.setFrame(NSRect(x: frame.minX, y: frame.minY, width: 760, height: frame.height), display: true)
      try await waitBarStill("760 settled")
      app.toggleSidePage()
      try await ctx.waitUntil("the panel's home opens", timeout: 5) { panel.showing }
      try await waitBarStill("760 home open settled")
      let narrow = settled("760, the home open")
      let widening = try await sampled("760 home close", tabID: tabID) { app.toggleSidePage() }
      try await ctx.waitUntil("the panel's home closes", timeout: 5) { !panel.isShowingOrOpening }
      try await waitBarStill("760 home close settled")
      let back = settled("760, the home closed")
      ctx.log("760: \(narrow) places with the home open, \(back) with it closed")
      try ctx.require(back > narrow, "the home closing unfolds a pin at 760", "\(narrow) → \(back)")
      checkMove(widening, "760 home close")

      // Turned back: the home opened again and closed, then opened before the pins are out, so the edges that uncovered
      // them cover them again from where they're drawn, their earlier motion still running under the new one.
      app.toggleSidePage()
      try await ctx.waitUntil("the panel's home opens", timeout: 5) { panel.showing }
      try await waitBarStill("760 turned-back setup settled")
      let turned = try await sampled("760 home close turned back", tabID: tabID) {
        app.toggleSidePage()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { app.toggleSidePage() }
      }
      try await ctx.waitUntil("the panel's home open again", timeout: 5) { panel.showing }
      try await waitBarStill("760 turned-back settled")
      ctx.expect(settled("760, turned back") == narrow, "760 turned back: the pins fold again", "\(narrow)")
      let turnedCovered = under(turned)
      ctx.expect(turnedCovered.isEmpty, "760 home close turned back: no pin shows over what stays beside it or past the Extensions button",
                 turnedCovered.prefix(4).joined(separator: "; "))
      let turnedPast = pastClip(turned)
      ctx.expect(turnedPast.isEmpty, "760 home close turned back: no pin drawn past the row's clip", turnedPast.prefix(4).joined(separator: "; "))
      let turnedBreaks = turnedBackBreaks(turned.map { (time: $0.time, places: $0.row) }, toward: widening.last?.row ?? [:],
                                          peaks: peakSpeeds([widening.map { (time: $0.time, places: $0.row) }]))
      ctx.expect(turnedBreaks.isEmpty, "760 home close turned back: what stays never closes under its gaps, nor jumps",
                 turnedBreaks.prefix(4).joined(separator: "; "))

      // A private page, narrow enough that the home opening takes the Extensions button into the row's "…" and Forward
      // and Reload out from before the Incognito tag. The Extensions button doesn't stay, so nothing in it moves: it
      // holds still while the edges beside it cover it, and closing, uncover it. The tag stays: it stands still until
      // the title arrives the gap it keeps at rest from it, then goes on with it; closing, they go together.
      app.toggleSidePage()
      try await ctx.waitUntil("the panel's home closes", timeout: 5) { !panel.isShowingOrOpening }
      try await waitBarStill("760 closed before private settled")
      app.actions.editWorkspace(ws, isPrivate: true, userInitiated: false)
      ctx.onCleanup { app.actions.editWorkspace(ws, isPrivate: false, userInitiated: false) }
      @MainActor func tagMinX() -> CGFloat? {
        titlePill().flatMap { pillField($0, "incognitoTag") }.flatMap { $0.isHidden ? nil : $0.layer.flatMap(shownX)?.minX }
      }
      try await ctx.waitUntil("private Incognito tag shown", timeout: 5) { tagMinX() != nil }
      try await waitBarStill("private mode settled")
      var privateWidth: CGFloat?
      for width in stride(from: CGFloat(800), through: 560, by: -20) {
        w.setFrame(NSRect(x: frame.minX, y: frame.minY, width: width, height: frame.height), display: true)
        try await waitBarStill("private width \(Int(width)) settled")
        let (closedCount, closedTag) = (drawnCount(), tagMinX())
        app.toggleSidePage()
        try await ctx.waitUntil("the panel's home opens", timeout: 5) { panel.showing }
        try await waitBarStill("private width \(Int(width)) open settled")
        let (gone, openTag) = (cluster()?.isHidden ?? true, tagMinX())
        app.toggleSidePage()
        try await ctx.waitUntil("the panel's home closes", timeout: 5) { !panel.isShowingOrOpening }
        try await waitBarStill("private width \(Int(width)) close settled")
        ctx.log("private \(Int(width)): \(closedCount) places, Extensions button \(gone ? "folds" : "stays"), the tag \(closedTag.map { "\(Int($0))" } ?? "-") → \(openTag.map { "\(Int($0))" } ?? "-")")
        if closedCount > 0, gone, let a = closedTag, let b = openTag, abs(a - b) > 10 { privateWidth = width; break }
      }
      let privateTag = try ctx.unwrap(privateWidth.map { "private \(Int($0))" },
                                      "a window, 800 pt or narrower, where the home opening on a private page folds the Extensions button and moves the Incognito tag")
      /// The Extensions button going into the "…" or coming out of it: it and each pin and the puzzle in it hold still on
      /// screen while any of it shows.
      @MainActor func movesNotStaying(_ samples: [PinFoldSample]) -> [String] {
        var span: [ObjectIdentifier: (kind: String, minX: CGFloat, maxX: CGFloat)] = [:]
        for s in samples {
          for (id, p) in s.places where p.opacity > 0.05 && p.shownMaxX - p.shownX > 0.5 {
            let was = span[id] ?? (p.kind, p.x, p.x)
            span[id] = (p.kind, min(was.minX, p.x), max(was.maxX, p.x))
          }
        }
        return span.values.filter { $0.maxX - $0.minX > 1 }.map { "a \($0.kind) drawn from \($0.minX) to \($0.maxX)" }
      }
      /// What goes (a pin, the puzzle, the ghost, drawn at the start and not at the end): its x within 1 pt of where it
      /// started, and drawn, until the edges have covered it (no more than half a point of it shows, inside the Extensions
      /// button's own cut and the row's clip too).
      @MainActor func goesInPlace(_ samples: [PinFoldSample]) -> [String] {
        guard let first = samples.first, let last = samples.last else { return [] }
        func shown(_ p: (x: CGFloat, maxX: CGFloat, opacity: Float, kind: String, shownX: CGFloat, shownMaxX: CGFloat),
                   _ s: PinFoldSample) -> CGFloat {
          guard p.opacity > 0.05 else { return 0 }
          let cut = s.clusterShown ?? (p.shownX, p.shownMaxX)
          return min(p.shownMaxX, cut.maxX, s.clipMaxX) - max(p.shownX, cut.minX)
        }
        var found: [String] = []
        for (id, start) in first.places where shown(start, first) > 0.5 && (last.places[id].map { shown($0, last) <= 0.5 } ?? true) {
          var showing = shown(start, first)
          for s in samples.dropFirst() {
            let at = String(format: "at %.3f s: ", s.time)
            guard let p = s.places[id] else {
              found.append(at + "a \(start.kind) gone with \(showing) pt of it showing")
              break
            }
            showing = shown(p, s)
            if showing <= 0.5 { break }
            if abs(p.x - start.x) > 1 {
              found.append(at + "a \(start.kind) drawn at \(p.x), from \(start.x), with \(showing) pt of it showing")
              break
            }
          }
        }
        return found
      }
      /// The Incognito tag moving while the title's leading edge is further from it than the gap they keep at rest.
      @MainActor func tagAhead(_ samples: [PinFoldSample]) -> [String] {
        guard let start = samples.first?.tagX, let end = samples.last?.tagX, let lead = samples.last?.titleLeadX else {
          return ["no Incognito tag or title drawn"]
        }
        let gap = lead - end.maxX
        return samples.compactMap { s in
          guard let at = s.tagX, let title = s.titleLeadX, abs(at.minX - start.minX) > 0.5, abs(at.minX - end.minX) > 0.5 else { return nil }
          let now = title - at.maxX
          return abs(now - gap) > 1
            ? "at \(String(format: "%.3f", s.time)) s: the tag at \(at.minX), \(now) pt before the title (\(gap) at rest)" : nil
        }
      }
      // At normal speed, then 10× slower (Dew's moves slowed, as a developer can): a layout with no move of its own while
      // the bar's runs must leave what's leaving as it is too.
      let speed = app.developerSpeedFactor
      let (modeShown, modeOn) = (app.preferences.developerModeShown, app.preferences.developerMode)
      ctx.onCleanup {
        app.setDeveloperSpeedFactor(speed)
        app.preferences.developerModeShown = true
        app.setBoolPreference(.developerMode, modeOn)
        app.preferences.developerModeShown = modeShown
        app.services.developer.settingChanged()
      }
      // The speed applies in developer mode.
      app.preferences.developerModeShown = true
      app.setBoolPreference(.developerMode, true)
      app.services.developer.settingChanged()
      for (opens, slow) in [(true, false), (false, false), (true, true), (false, true)] {
        let name = "\(privateTag) home \(opens ? "open" : "close")\(slow ? ", 10\u{D7} slower" : "")"
        app.setDeveloperSpeedFactor(slow ? 10 : 1)
        let samples = try await sampled(name, tabID: tabID, for: slow ? 7 : 1.2) { app.toggleSidePage() }
        if opens {
          try await ctx.waitUntil("the panel's home opens", timeout: 15) { panel.showing }
        } else {
          try await ctx.waitUntil("the panel's home closes", timeout: 15) { !panel.isShowingOrOpening }
        }
        try await waitBarStill("\(name) settled", timeout: slow ? 20 : 5)
        let kept = goesInPlace(samples)
        ctx.expect(kept.isEmpty, "\(name): what goes keeps its place and shows until the edges have covered it",
                   kept.prefix(4).joined(separator: "; "))
        let moved = movesNotStaying(samples)
        ctx.expect(moved.isEmpty, "\(name): the Extensions button, leaving the row or coming back, never moves; nor does anything in it",
                   moved.prefix(4).joined(separator: "; "))
        let travel = (samples.first?.tagX?.minX).flatMap { a in (samples.last?.tagX?.minX).map { abs($0 - a) } } ?? 0
        ctx.expect(travel > 10, "\(name): the Incognito tag moves", "\(travel) pt")
        let apart = togetherBreaks(samples.map { (time: $0.time, places: $0.row) })
        ctx.expect(apart.isEmpty, "\(name): what stays moves together: two neighbors never close under their gap, and narrowing, "
                   + "the left one stands still until the right one is its gap at rest from it", apart.prefix(4).joined(separator: "; "))
        let ahead = tagAhead(samples)
        ctx.expect(ahead.isEmpty, "\(name): the Incognito tag doesn't move before the title is the gap at rest from it",
                   ahead.prefix(4).joined(separator: "; "))
        let over = samples.flatMap { s in (s.navOverTitle + s.overTitle).map { "at \(String(format: "%.3f", s.time)) s: \($0)" } }
        ctx.expect(over.isEmpty, "\(name): Back, Forward, Reload, the Extensions button and the \u{2026} never drawn over the title",
                   over.prefix(4).joined(separator: "; "))
      }
    }

    s.test("topbar page row: on the bar's move, buttons folding into the row's \u{2026}, the project button's words (with errors and without) and the page's marker are covered and uncovered by an edge passing over them, never fading or drawn over the title",
           timeout: 300, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let panel = app.rightPanel
      let prefs = app.preferences
      let (wasOn, wasLayout, frame) = (prefs.localProjects, prefs.buttonLayout, w.frame)
      let (sidebarShown, sidebarFloating) = (app.layout.showLeftPanel, app.layout.leftPanelFloatingEnabled)
      ctx.onCleanup {
        if panel.isShowingOrOpening { panel.showing = false }
        app.setBoolPreference(.localProjects, wasOn)
        prefs.buttonLayout = wasLayout
        app.setLeftPanel(showing: sidebarShown, floating: sidebarFloating)
        w.setFrame(frame, display: true)
      }
      app.setBoolPreference(.localProjects, true)
      prefs.buttonLayout = .standard
      app.setLeftPanel(showing: true, floating: false)
      if panel.isShowingOrOpening {
        panel.showing = false
        try await ctx.waitUntil("side panel closed", timeout: 3) { !panel.isShowingOrOpening }
        try await self.windowAtRest(ctx, "side panel closed settled", in: w)
      }

      // A project served from a folder of its own: its main page throws once loaded (counted once its errors are
      // watched), its other page doesn't.
      let base = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("dew-e2e-\(UUID().uuidString.prefix(6).lowercased())")
      let folder = base.appendingPathComponent("shelf", isDirectory: true)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      ctx.onCleanup { try? FileManager.default.removeItem(at: base) }
      try #"{"name": "shelf"}"#.write(to: folder.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
      // A branch: the project button's words.
      try FileManager.default.createDirectory(at: folder.appendingPathComponent(".git"), withIntermediateDirectories: true)
      try "ref: refs/heads/main\n".write(to: folder.appendingPathComponent(".git/HEAD"), atomically: true, encoding: .utf8)
      try "<!doctype html><title>Shelf</title><h1 style='font:600 32px -apple-system;margin:48px'>Shelf</h1><script>setTimeout(() => { throw new TypeError('shelf') }, 50)</script>"
        .write(to: folder.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
      try "<!doctype html><title>Notes</title><h1 style='font:600 32px -apple-system;margin:48px'>Notes</h1>"
        .write(to: folder.appendingPathComponent("notes.html"), atomically: true, encoding: .utf8)
      let port = try ctx.unwrap(Self.freePort(), "a free port")
      let server = Process()
      server.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
      server.arguments = ["-m", "http.server", String(port), "--bind", "127.0.0.1"]
      server.currentDirectoryURL = folder
      server.standardOutput = FileHandle.nullDevice
      server.standardError = FileHandle.nullDevice
      try server.run()
      ctx.onCleanup { server.terminate() }
      try await ctx.waitUntil("the server listens", timeout: 20, poll: 0.2) { PortProbe.isListening(port: port) }
      let t = try await ctx.workspace(d, "Page row", tree: [("m", []), ("s", [])],
                                      urls: [try ctx.unwrap(URL(string: "http://localhost:\(port)/"), "url"),
                                             try ctx.unwrap(URL(string: "http://localhost:\(port)/notes.html"), "url")])
      let ws = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "workspace")
      await d.e2eSelectWorkspace(id: t.ws)
      try await ctx.clickRow(d, w, t["m"])
      try await ctx.waitUntil("main page displayed", timeout: 10) { ctx.isDisplayed(d, w, t["m"]) }
      let mainTab = try ctx.unwrap(ws.tabs.first { $0.id.uuidString == t["m"] }, "main page")
      let sideTab = try ctx.unwrap(ws.tabs.first { $0.id.uuidString == t["s"] }, "side page")
      try await ctx.waitUntil("Dew finds the project serving the page", timeout: 15) { app.localProjects.found(for: mainTab.url) != nil }
      let content = try ctx.unwrap(w.contentView, "content view")
      let root = try ctx.unwrap(content.layer, "content layer")
      await E2EInput.hover(to: NSPoint(x: content.bounds.midX, y: content.bounds.midY), in: w)

      func field(_ name: String, of object: Any) -> Any? { Mirror(reflecting: object).children.first { $0.label == name }?.value }
      /// The main page's row: the leftmost title pill shown.
      @MainActor func mainPill() -> TitlePill? {
        var pills: [TitlePill] = []
        func walk(_ v: NSView) { if let p = v as? TitlePill { pills.append(p) }; for sub in v.subviews { walk(sub) } }
        walk(content)
        return pills.filter { !$0.isHiddenOrHasHiddenAncestor }.min { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX }
      }
      /// Where `layer` is drawn now (its presentation), in the content view's layer, along x.
      @MainActor func shownX(_ layer: CALayer) -> (minX: CGFloat, maxX: CGFloat)? {
        var x: CGFloat = 0
        var at: CALayer = layer
        let width = (layer.presentation() ?? layer).bounds.width
        while at !== root {
          guard let parent = at.superlayer else { return nil }
          x += (at.presentation() ?? at).frame.minX - (parent.presentation() ?? parent).bounds.minX
          at = parent
        }
        return (x, x + width)
      }
      /// `layer`'s opacity as drawn, its ancestors' up to `top` included.
      @MainActor func drawnOpacity(_ layer: CALayer, in top: CALayer) -> Float {
        var o: Float = 1
        var at: CALayer? = layer
        while let l = at {
          o *= (l.presentation() ?? l).opacity
          if l === top { break }
          at = l.superlayer
        }
        return o
      }
      /// `span` narrowed to what `layer`'s mask lets show (`at`: where `layer` is drawn).
      @MainActor func masked(_ span: (minX: CGFloat, maxX: CGFloat), by layer: CALayer, at: (minX: CGFloat, maxX: CGFloat)) -> (minX: CGFloat, maxX: CGFloat) {
        guard let m = shownMask(layer) else { return span }
        let f = m.frame
        return (max(span.minX, at.minX + f.minX), min(span.maxX, at.minX + f.maxX))
      }

      /// One move (`action`), sampled every 4 ms from before it until it's over: each of the main row's items (the
      /// project button, its words and errors count, copy link, the "…", the page's marker), how much of it
      /// shows, at what opacity, and the title's end.
      @MainActor func sampled(_ name: String, _ action: () -> Void) async throws -> [PageRowSample] {
        let pill = try ctx.unwrap(mainPill(), "the main row")
        let samples = PageRowSamples()
        let start = ProcessInfo.processInfo.systemUptime
        let timer = CFRunLoopTimerCreateWithHandler(nil, CFAbsoluteTimeGetCurrent(), 0.004, 0, 0) { _ in
          MainActor.assumeIsolated {
            guard let pillLayer = pill.layer, let row = shownX(pillLayer) else { return }
            var sample = PageRowSample(time: ProcessInfo.processInfo.systemUptime - start, rowX: row.minX)
            if let group = field("titleGroup", of: pill) as? NSView, !group.isHidden, let layer = group.layer, var at = shownX(layer) {
              // A narrowing title is held at its width through the move, its end its mask's edge.
              at.maxX = masked(at, by: layer, at: at).maxX
              // AppKit draws the words only inside the group's frame as laid out, not as drawn: as much of it as shows.
              sample.titleLaid = (shown: at.maxX - at.minX, laid: group.frame.width)
              // Where its drawing ends: its words as far as the group lets them show, else its favicon.
              var end = at.minX
              if let favicon = field("favicon", of: pill) as? NSView, !favicon.isHidden, let f = favicon.layer.flatMap(shownX) {
                end = max(end, min(f.maxX, at.maxX))
              }
              if let words = field("title", of: pill) as? NSView, !words.isHidden, let w = words.layer.flatMap(shownX), at.maxX > w.minX + 0.5 {
                end = max(end, min(w.maxX, at.maxX))
              }
              sample.titleMaxX = end
            }
            @MainActor func add(_ key: String, _ layer: CALayer, clip: (minX: CGFloat, maxX: CGFloat)? = nil, cut: CALayer? = nil) {
              guard !layer.isHidden, let at = shownX(layer) else { return }
              var shown = masked(at, by: layer, at: at)
              if let clip { shown = (max(shown.minX, clip.minX), min(shown.maxX, clip.maxX)) }
              if let cut, let cutAt = shownX(cut) { shown = masked(shown, by: cut, at: cutAt) }
              sample.items[key] = PageRowItem(minX: at.minX, maxX: at.maxX, shownMinX: shown.minX, shownMaxX: max(shown.minX, shown.maxX),
                                              opacity: drawnOpacity(layer, in: pillLayer))
            }
            if let chip = field("project", of: pill) as? NSView, !chip.isHiddenOrHasHiddenAncestor, let chipLayer = chip.layer, let chipAt = shownX(chipLayer) {
              add("project", chipLayer)
              // Its parts show only inside it (it cuts them to its bounds while its words go or come) and its own cut.
              let inside = masked(chipAt, by: chipLayer, at: chipAt)
              if let words = field("words", of: chip) as? NSView, words.superview != nil, !words.isHidden, let layer = words.layer {
                add("words", layer, clip: inside)
              }
              if let ghost = field("wordsGhost", of: chip) as? CALayer { add("words", ghost, clip: inside) }
              if let badge = field("badge", of: chip) as? NSView, !badge.isHidden, let layer = badge.layer { add("errors", layer, clip: inside) }
              // Its icon as drawn: the mark's picture, centered in its view.
              if let mark = field("mark", of: chip) as? NSImageView, !mark.isHidden, let layer = mark.layer, let at = shownX(layer) {
                let half = (mark.image?.size.width ?? 0) / 2, mid = (at.minX + at.maxX) / 2
                let shown = (max(mid - half, inside.minX), min(mid + half, inside.maxX))
                sample.items["icon"] = PageRowItem(minX: mid - half, maxX: mid + half, shownMinX: shown.0, shownMaxX: max(shown.0, shown.1),
                                                   opacity: drawnOpacity(layer, in: pillLayer))
              }
            }
            for view in pill.subviews {
              guard let button = view as? PillIconButton, !button.isHidden, let layer = button.layer else { continue }
              if button.symbol == "ellipsis" { add("\u{2026}", layer) } else if button.symbol == "link" { add("copy link", layer) }
            }
            if let marker = field("focusIndicator", of: pill) as? CALayer { add("marker", marker) }
            // The row's items as drawn, against its start: its buttons, the project button, each pin in the Extensions
            // button that isn't being covered or uncovered, and the title's end.
            if let group = field("titleGroup", of: pill) as? NSView, !group.isHidden, let layer = group.layer, var at = shownX(layer) {
              at.maxX = masked(at, by: layer, at: at).maxX
              sample.row["title end"] = (at.maxX - row.minX, at.maxX - row.minX)
            }
            if let chip = field("project", of: pill) as? NSView, !chip.isHiddenOrHasHiddenAncestor, let at = chip.layer.flatMap(shownX) {
              sample.row["project"] = (at.minX - row.minX, at.maxX - row.minX)
            }
            for view in pill.subviews {
              if let button = view as? PillIconButton, !button.isHidden, button.layer?.mask == nil, let at = button.layer.flatMap(shownX) {
                sample.row["\(button.symbol) \(ObjectIdentifier(button).hashValue % 10_000)"] = (at.minX - row.minX, at.maxX - row.minX)
              }
              guard let cluster = view as? ExtensionPillCluster, !cluster.isHidden else { continue }
              for pin in cluster.subviews where !pin.isHidden && pin.layer?.mask == nil && !(pin is ExtensionGhost) {
                guard pin is ExtensionIconButton || pin is ExtensionPillOverflowButton, let at = pin.layer.flatMap(shownX) else { continue }
                sample.row["\(type(of: pin)) \(ObjectIdentifier(pin).hashValue % 10_000)"] = (at.minX - row.minX, at.maxX - row.minX)
              }
            }
            samples.list.append(sample)
          }
        }
        CFRunLoopAddTimer(CFRunLoopGetMain(), timer, .commonModes)
        await ctx.sleep(0.1)
        action()
        await ctx.sleep(1.2)
        CFRunLoopTimerInvalidate(timer)
        ctx.log("\(name): \(samples.list.count) samples over \(String(format: "%.2f", samples.list.last?.time ?? 0)) s")
        return samples.list
      }

      /// Kinds seen part way covered on some move (two samples or more), over the spec.
      var covered: [String: Int] = [:]
      /// Moves where the "…" came or went while copy link stayed in the row (slides across its place).
      var dotsBesideStayer = 0
      /// Every check of one move: nothing that comes, goes or is covered fades; what's part way covered is counted; what
      /// stands after the title is never drawn over it, and the words never under the errors count; the marker stands
      /// still in its row while it's covered or uncovered, and the words on screen (`holds`: not on a move
      /// turned back, where what was going goes from where it's drawn back to its place).
      @MainActor func checkMove(_ samples: [PageRowSample], _ name: String, holds: Bool = true, barMove: Bool = true) {
        // Not on a move turned back: the gap the first layout was taking them to is in neither its start nor its end.
        if barMove, holds {
          let apart = togetherBreaks(samples.map { (time: $0.time, places: $0.row) })
          ctx.expect(apart.isEmpty, "\(name): what stays moves together: two neighbors never close under their gap, and narrowing, "
                     + "the left one stands still until the right one is its gap at rest from it", apart.prefix(4).joined(separator: "; "))
        }
        var fades: [String] = []
        var overTitle: [String] = []
        var underCount: [String] = []
        var atIcon: [String] = []
        var overDots: [String] = []
        var partly: [String: Int] = [:]
        var markerX: Set<Int> = []
        var heldX: [String: (minX: CGFloat, maxX: CGFloat)] = [:]
        var underIcon: [String] = []
        var wordsCut: [String] = []
        for s in samples {
          let at = String(format: "%.3f", s.time)
          if let title = s.titleLaid, title.shown > title.laid + 0.5 {
            wordsCut.append("at \(at) s: the title shows \(title.shown) pt, laid out \(title.laid) pt wide")
          }
          for (key, item) in s.items where key != "\u{2026}" {
            let width = item.shownMaxX - item.shownMinX
            if width > 0.5, item.opacity > 0.01, item.opacity < 0.99 { fades.append("at \(at) s: \(key) at opacity \(item.opacity)") }
            if width > 0.5, width < item.maxX - item.minX - 0.5 {
              partly[key, default: 0] += 1
              if key == "marker" { markerX.insert(Int(((item.minX - s.rowX) * 2).rounded())) }
              if key == "words" {
                let was = heldX[key] ?? (item.minX, item.minX)
                heldX[key] = (min(was.minX, item.minX), max(was.maxX, item.minX))
              }
            }
          }
          if let end = s.titleMaxX {
            for (key, item) in s.items where item.minX > end - 40 && item.opacity > 0.05 && item.shownMaxX - item.shownMinX > 0.5 {
              if item.shownMinX < end - 0.5 { overTitle.append("at \(at) s: \(key) drawn from \(item.shownMinX), the title to \(end)") }
            }
          }
          // At its icon's width (no count), nothing of the words shows: they're covered by then, not after.
          if s.items["errors"] == nil, let button = s.items["project"], button.maxX - button.minX < Metrics.topBarButtonMaxWidth + 0.5 {
            if let part = s.items["words"], part.shownMaxX - part.shownMinX > 0.5 {
              atIcon.append("at \(at) s: words drawn \(part.shownMinX)-\(part.shownMaxX), the button \(button.maxX - button.minX) pt wide")
            }
          }
          // A "…" standing still as it comes or goes is cut by what stays beside it: never drawn where a button is.
          if let dots = s.items["\u{2026}"], dots.opacity > 0.05, dots.shownMaxX - dots.shownMinX > 0.5 {
            for key in ["copy link", "project"] {
              guard let other = s.items[key], other.opacity > 0.05, other.shownMaxX - other.shownMinX > 0.5 else { continue }
              let overlap = min(dots.shownMaxX, other.shownMaxX) - max(dots.shownMinX, other.shownMinX)
              if overlap > 0.5 { overDots.append("at \(at) s: the \u{2026} drawn \(dots.shownMinX)-\(dots.shownMaxX), \(key) \(other.shownMinX)-\(other.shownMaxX)") }
            }
          }
          // Nor under the button's icon: as the button's leading edge moves toward them, the icon covers them.
          if let icon = s.items["icon"], icon.opacity > 0.05, icon.shownMaxX - icon.shownMinX > 0.5 {
            if let part = s.items["words"], part.shownMaxX - part.shownMinX > 0.5 {
              if min(part.shownMaxX, icon.shownMaxX) - max(part.shownMinX, icon.shownMinX) > 0.5 {
                underIcon.append("at \(at) s: words drawn \(part.shownMinX)-\(part.shownMaxX), the icon \(icon.shownMinX)-\(icon.shownMaxX)")
              }
            }
          }
          if let count = s.items["errors"], count.opacity > 0.05 {
            if let part = s.items["words"], part.shownMaxX - part.shownMinX > 0.5 {
              if part.shownMaxX > count.minX + 0.5 { underCount.append("at \(at) s: words drawn to \(part.shownMaxX), the count from \(count.minX)") }
            }
          }
        }
        ctx.expect(fades.isEmpty, "\(name): nothing fades; an edge covers or uncovers it", fades.prefix(4).joined(separator: "; "))
        ctx.expect(overTitle.isEmpty, "\(name): nothing after the title is drawn over it", overTitle.prefix(4).joined(separator: "; "))
        ctx.expect(wordsCut.isEmpty, "\(name): the title's words are drawn as far as the title shows (laid out no narrower than it "
                   + "shows, which cuts them short of its end)", wordsCut.prefix(4).joined(separator: "; "))
        ctx.expect(underCount.isEmpty, "\(name): the words never show under the errors count", underCount.prefix(4).joined(separator: "; "))
        ctx.expect(underIcon.isEmpty, "\(name): the words never show under the project button's icon", underIcon.prefix(4).joined(separator: "; "))
        ctx.expect(atIcon.isEmpty, "\(name): the words are covered by the time the button is at its icon's width", atIcon.prefix(4).joined(separator: "; "))
        ctx.expect(markerX.count <= 1, "\(name): the marker stands still in its row while it's covered or uncovered", "\(markerX.count) places")
        if holds {
          let moved = heldX.filter { $0.value.maxX - $0.value.minX > 1 }.sorted { $0.key < $1.key }
            .map { "\($0.key) drawn from \($0.value.minX) to \($0.value.maxX) while cut" }
          ctx.expect(moved.isEmpty, "\(name): the words hold still on screen while an edge covers or uncovers them",
                     moved.joined(separator: "; "))
        }
        ctx.expect(overDots.isEmpty, "\(name): the \u{2026} is never drawn where a button beside it is", overDots.prefix(4).joined(separator: "; "))
        if let first = samples.first, let last = samples.last, (first.items["\u{2026}"] == nil) != (last.items["\u{2026}"] == nil),
           first.items["copy link"] != nil, last.items["copy link"] != nil {
          dotsBesideStayer += 1
          ctx.log("\(name): the \u{2026} \(last.items["\u{2026}"] == nil ? "goes" : "comes") while copy link stays")
        }
        ctx.log("\(name): part way covered: \(partly.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))")
        for (key, n) in partly where n >= 2 { covered[key, default: 0] += 1 }
      }
      /// After a move: nothing left cut or faded in the main row.
      @MainActor func settled(_ what: String) {
        guard let pill = mainPill(), let chip = field("project", of: pill) as? NSView else { return }
        var left: [String] = []
        let parts: [(String, CALayer?)] = [("project", chip.layer), ("words", (field("words", of: chip) as? NSView)?.layer),
                                            ("marker", field("focusIndicator", of: pill) as? CALayer)]
          + pill.subviews.compactMap { v in (v as? PillIconButton).map { ($0.symbol, $0.layer) } }
        for (name, layer) in parts {
          guard let layer else { continue }
          if layer.mask != nil { left.append("\(name) cut") }
          if !layer.isHidden, layer.opacity < 0.99 { left.append("\(name) at opacity \(layer.opacity)") }
        }
        ctx.expect(left.isEmpty, "\(what): nothing in the row left cut or faded", left.joined(separator: ", "))
        ctx.expect(field("wordsGhost", of: chip) as? CALayer == nil, "\(what): the words' picture is gone")
      }
      @MainActor func projectForm() -> String {
        guard let chip = mainPill().flatMap({ field("project", of: $0) as? NSView }) else { return "none" }
        guard !chip.isHiddenOrHasHiddenAncestor else { return "folded" }
        guard let words = field("words", of: chip) as? NSView else { return "-" }
        return words.superview != nil && !words.isHidden ? "words" : "icon"
      }

      @MainActor func waitRowStill(_ what: String, timeout: TimeInterval = 5) async throws {
        try await self.waitTopBarPillStill(ctx, what, in: w, panel: panel, app: app, timeout: timeout, pill: mainPill) { pill in
          guard let chip = field("project", of: pill) as? NSView else { return false }
          let parts: [CALayer?] = [chip.layer, (field("words", of: chip) as? NSView)?.layer,
                                   field("focusIndicator", of: pill) as? CALayer]
            + pill.subviews.compactMap { ($0 as? PillIconButton)?.layer }
          let clean = parts.allSatisfy { layer in
            guard let layer else { return true }
            return layer.mask == nil && (layer.isHidden || layer.opacity >= 0.99)
          }
          return clean && field("wordsGhost", of: chip) as? CALayer == nil
        }
      }

      // A narrow side page: as it opens the main row runs short of room for the project's words, and the page's
      // marker comes after the title; closing, they come back and it goes. Then the same with the page's errors counted.
      var roomy: CGFloat?
      for width: CGFloat in [1100, 1250, 1400, 1560] {
        w.setFrame(NSRect(x: frame.minX, y: frame.minY, width: width, height: frame.height), display: true)
        try await waitRowStill("roomy width \(Int(width)) settled")
        if projectForm() == "words" { roomy = width; break }
      }
      let windowWidth = try ctx.unwrap(roomy, "a window wide enough for the project's words (at 1560 pt: \(projectForm()))")
      ctx.log("window at \(Int(windowWidth)) pt: the main row's project button \(projectForm())")
      app.actions.toggleTabInSideView(sideTab)
      if !panel.showing { app.effects.setSplitScreen(open: true) }
      try await ctx.waitUntil("the side page shows", timeout: 10) { app.displayedSecondaryTab === sideTab }
      ws.liveState.focusedOn = .primary
      var narrowWidth: CGFloat?
      for width in stride(from: windowWidth - 340, through: RightPanelState.minWidth, by: -20) {
        panel.dragDivider(to: width)
        panel.endDividerDrag()
        try await waitRowStill("narrow side \(Int(width)) settled")
        if projectForm() == "icon" { narrowWidth = width } else if narrowWidth != nil { break }
      }
      // The narrowest side page that still puts it at its icon: its words have the most room to go.
      if let narrowWidth {
        panel.dragDivider(to: narrowWidth)
        panel.endDividerDrag()
        try await waitRowStill("narrowest side \(Int(narrowWidth)) settled")
      }
      try ctx.require(narrowWidth != nil, "a side page narrow enough puts the main row's project button at its icon", projectForm())
      ctx.log("side page at \(Int(narrowWidth ?? 0)) pt: the main row's project button \(projectForm())")
      // Closed and opened again (as the moves below do), it's still at its icon: a side page opening may not come back
      // at the width it was dragged to, so it's nudged until it does.
      var target = narrowWidth ?? panel.width
      @MainActor func reopensAtIcon(_ tag: String) async throws {
        var reopens = false
        for _ in 0..<12 {
          app.toggleSplitScreen()
          try await ctx.waitUntil("closed", timeout: 3) { !panel.isShowingOrOpening }
          try await waitRowStill("\(tag) closed settled")
          app.toggleSplitScreen()
          try await ctx.waitUntil("open", timeout: 3) { panel.showing }
          try await waitRowStill("\(tag) reopened settled")
          let form = projectForm()
          ctx.log("\(tag): reopened: side page \(Int(panel.width)) pt (dragged to \(Int(target))), project button \(form)")
          if form == "icon" { reopens = true; break }
          target += form == "words" ? 20 : -20
          panel.dragDivider(to: target)
          panel.endDividerDrag()
          try await waitRowStill("\(tag) nudged to \(Int(target)) settled")
        }
        try ctx.require(reopens, "\(tag): a side page opened again puts the main row's project button at its icon", projectForm())
      }
      try await reopensAtIcon("no errors")
      for errors in [false, true] {
        let tag = errors ? "with errors" : "no errors"
        if errors {
          let watched = try ctx.unwrap(app.localProjects.found(for: mainTab.url)?.project.folder, "the project's folder")
          app.localProjects.watchErrors(watched, true)
          ctx.onCleanup { app.localProjects.watchErrors(watched, false) }
          try await ctx.waitUntil("its page is watched", timeout: 5) { app.localProjects.errors.isWatching(mainTab) }
          app.runtime.reload(mainTab)
          try await ctx.waitUntil("the page's error is counted", timeout: 15) { app.localProjects.errors.count(for: mainTab) >= 1 }
          try await waitRowStill("error badge settled")
          // The count widens the button: the side page that puts it at its icon is narrower.
          try await reopensAtIcon("with errors")
        }
        app.toggleSplitScreen()
        try await ctx.waitUntil("closed", timeout: 3) { !panel.isShowingOrOpening }
        try await waitRowStill("side page closed settled, \(tag)")
        settled("side page closed, \(tag)")
        let closedForm = projectForm()
        let opening = try await sampled("side page open, \(tag)") { app.toggleSplitScreen() }
        try await ctx.waitUntil("open", timeout: 3) { panel.showing }
        try await waitRowStill("side page open settled, \(tag)")
        settled("side page open, \(tag)")
        ctx.log("\(tag): the project button \(closedForm) closed, \(projectForm()) open")
        try ctx.require(closedForm == "words" && projectForm() == "icon", "\(tag): opening the side page puts the project button at its icon",
                        "\(closedForm) → \(projectForm())")
        checkMove(opening, "side page open, \(tag)")
        let closing = try await sampled("side page close, \(tag)") { app.toggleSplitScreen() }
        try await ctx.waitUntil("closed", timeout: 3) { !panel.isShowingOrOpening }
        try await waitRowStill("side page close settled, \(tag)")
        settled("side page closed again, \(tag)")
        checkMove(closing, "side page close, \(tag)")
        // Turned back part way: the edge goes back over them from where it is, and nothing is left cut.
        let back = try await sampled("side page open and back, \(tag)") {
          app.toggleSplitScreen()
          DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { app.toggleSplitScreen() }
        }
        try await waitRowStill("side page turned back settled, \(tag)")
        settled("side page turned back, \(tag)")
        checkMove(back, "side page open and back, \(tag)", holds: false)
        let backBreaks = turnedBackBreaks(back.map { (time: $0.time, places: $0.row) }, toward: opening.last?.row ?? [:],
                                          peaks: peakSpeeds([opening, closing].map { $0.map { (time: $0.time, places: $0.row) } }))
        ctx.expect(backBreaks.isEmpty, "side page open and back, \(tag): what stays never closes under its gaps, nor jumps",
                   backBreaks.prefix(4).joined(separator: "; "))
        app.toggleSplitScreen()
        try await ctx.waitUntil("open", timeout: 3) { panel.showing }
        try await waitRowStill("side page reopened settled, \(tag)")
      }
      ctx.expect((covered["words"] ?? 0) >= 2,
                 "the project's words show part way covered as they go and come", "\(covered)")
      ctx.expect((covered["marker"] ?? 0) >= 1, "the page's marker shows part way covered or uncovered by the title's end", "\(covered)")

      // Focus moving between the pages hands the Extensions button between their rows on the layout's spring. The main
      // row taking it back runs short of room for the project's words while its end stays: the button goes to its icon,
      // its leading edge moving toward the words, and the icon covers them, never drawn over them.
      // The widest side page where the focus decides it: the main row's project button at its words with the focus on one
      // page and at its icon with it on the other. The focus moving to the page that gives the icon narrows the button while
      // the row's end stays, its leading edge moving toward the words: the icon covers them, never drawn over them.
      var hand: (width: CGFloat, toIcon: FocusedPane)?
      for width in stride(from: panel.width, through: RightPanelState.minWidth, by: -10) {
        panel.dragDivider(to: width)
        panel.endDividerDrag()
        ws.liveState.focusedOn = .primary
        try await waitRowStill("hand-off \(Int(width)) main settled")
        let onMain = projectForm()
        ws.liveState.focusedOn = .secondary
        try await waitRowStill("hand-off \(Int(width)) side settled")
        let onSide = projectForm()
        ctx.log("hand-off search: side page \(Int(panel.width)) pt, focus on the main page: \(onMain), on the side page: \(onSide)")
        if onMain == "icon", onSide == "words" { hand = (width, .primary); break }
        if onMain == "words", onSide == "icon" { hand = (width, .secondary); break }
        if onMain == "words", onSide == "words" { break }
      }
      let found = try ctx.unwrap(hand, "a side page width where the focus decides whether the main row's project button has its words")
      let handTo = "focus moving to the \(found.toIcon == .primary ? "main" : "side") page, the main row's project button to its icon"
      ws.liveState.focusedOn = found.toIcon == .primary ? .secondary : .primary
      try await waitRowStill("before \(handTo) settled")
      try ctx.require(projectForm() == "words", "before \(handTo): the main row's project button has its words", projectForm())
      let handed = try await sampled(handTo) { ws.liveState.focusedOn = found.toIcon }
      try await waitRowStill("\(handTo) settled")
      ctx.log("\(handTo): \(projectForm())")
      try ctx.require(projectForm() == "icon", "\(handTo): it ends at its icon", projectForm())
      settled(handTo)
      checkMove(handed, handTo, barMove: false)
      ws.liveState.focusedOn = .primary
      try await waitRowStill("focus back to primary settled")

      // Under Reduce Motion, Back coming (the errors count going back to 0 with it): the marker and the project button's
      // badge are covered and uncovered as on a move, never faded or drawn over the title's words.
      let savedReduce = Motion.reduceMotionOverride
      Motion.reduceMotionOverride = true
      ctx.onCleanup { Motion.reduceMotionOverride = savedReduce }
      let marker = try ctx.unwrap(mainPill().flatMap { field("focusIndicator", of: $0) as? CALayer }, "the main row's marker")
      try ctx.require(!marker.isHidden, "the page's marker shows in the main row with the side page open")
      // Back coming on its spring with the errors count going and the row sliding over, then the new page's title arriving
      // in a layout of its own, its words a little wider and its end where the move takes it: the marker after the title
      // rides that end at its resting gap, never over the words nor ahead of the end, Reduce Motion or not.
      let titleBefore = mainTab.title
      for (forced, reduce) in [("Back comes, its title after, reduce motion", true), ("Back comes, its title after", false)] {
        Motion.reduceMotionOverride = reduce
        try ctx.require(mainPill().flatMap { field("focusIndicator", of: $0) as? CALayer }.map { !$0.isHidden } ?? false,
                        "\(forced): the page's marker shows in the main row")
        let samples = try await sampled(forced) {
          app.localProjects.errors.clear(mainTab)
          mainTab.liveState.canGoBack = true
          // 8 ms later, as on a real navigation: any later and the marker is past the words by the time the screen draws the
          // title's new width.
          DispatchQueue.main.asyncAfter(deadline: .now() + 0.008) { mainTab.title = "Notes" }
        }
        // Each sample with the title's end and the marker drawn, from before the move (its gap at rest) to after it; the
        // move has to carry the marker for the check to mean anything.
        let drawn = samples.compactMap { sample -> (time: TimeInterval, end: CGFloat, mark: CGFloat)? in
          guard let end = sample.titleMaxX, let mark = sample.items["marker"], mark.opacity > 0.05,
                mark.shownMaxX - mark.shownMinX > 0.5 else { return nil }
          return (sample.time, end, mark.shownMinX)
        }
        let rest = try ctx.unwrap(drawn.first, "\(forced): samples with the title's end and the marker drawn")
        let gap = rest.mark - rest.end
        let travel = (drawn.map(\.mark).max() ?? 0) - (drawn.map(\.mark).min() ?? 0)
        try ctx.require(travel > 1, "\(forced): the marker moves with the title's end", String(format: "%.1f pt", travel))
        let apart = drawn.filter { abs($0.mark - $0.end - gap) > 1 }.map {
          String(format: "at %.3f s: marker drawn from %.1f, the title to %.1f (%.1f apart at rest)", $0.time, $0.mark, $0.end, gap)
        }
        ctx.expect(apart.isEmpty, "\(forced): the marker stays its gap after the title's end", apart.prefix(4).joined(separator: "; "))
        mainTab.title = titleBefore
        mainTab.liveState.canGoBack = false
        app.runtime.reload(mainTab)
        try await ctx.waitUntil("\(forced): the page's error counted again", timeout: 10) { app.localProjects.errors.count(for: mainTab) > 0 }
        try await waitRowStill("\(forced) undone")
      }
      Motion.reduceMotionOverride = true
      let notes = try ctx.unwrap(URL(string: "http://localhost:\(port)/notes.html"), "url")
      let reduced = "reduce motion, Back comes"
      let backComing = try await sampled(reduced) { app.runtime.navigate(mainTab, to: notes) }
      try await ctx.waitUntil("\(reduced): done", timeout: 10) { mainTab.liveState.canGoBack }
      try await waitRowStill("\(reduced) settled")
      checkMove(backComing, reduced, barMove: false)
      settled(reduced)
      // Back again (Forward shows then), the row the narrow-window search below is set for.
      app.runtime.goBack(mainTab)
      try await ctx.waitUntil("Back goes", timeout: 10) { !mainTab.liveState.canGoBack }
      try await waitRowStill("Back gone settled")
      Motion.reduceMotionOverride = savedReduce

      // The panel's home in a narrow window: the project button goes into the row's "…" and comes back out of it.
      app.toggleSplitScreen()
      try await ctx.waitUntil("closed", timeout: 3) { !panel.isShowingOrOpening }
      // A window just narrow enough that the home's opening folds the project button into a new "…" while Copy link stays
      // (it folds only at the narrowest widths): Copy link slides across the "…"'s place, its trailing edge uncovering it.
      @MainActor func rowShows() -> (dots: Bool, copy: Bool) {
        guard let pill = mainPill() else { return (false, false) }
        func shows(_ symbol: String) -> Bool { pill.subviews.contains { ($0 as? PillIconButton)?.symbol == symbol && !$0.isHidden } }
        return (shows("ellipsis"), shows("link"))
      }
      var besideWidth: CGFloat?
      for width: CGFloat in stride(from: 1040, through: 780, by: -20) {
        w.setFrame(NSRect(x: frame.minX, y: frame.minY, width: width, height: frame.height), display: true)
        try await waitRowStill("beside width \(Int(width)) settled")
        let closed = rowShows()
        app.toggleSidePage()
        try await ctx.waitUntil("the panel's home opens", timeout: 5) { panel.showing }
        try await waitRowStill("beside width \(Int(width)) open settled")
        let open = rowShows()
        app.toggleSidePage()
        try await ctx.waitUntil("the panel's home closes", timeout: 5) { !panel.isShowingOrOpening }
        try await waitRowStill("beside width \(Int(width)) close settled")
        if !closed.dots, closed.copy, open.dots, open.copy { besideWidth = width; break }
      }
      let besideAt = try ctx.unwrap(besideWidth, "a window width where the panel's home folds a button into a new \u{2026} beside Copy link")
      ctx.log("window at \(Int(besideAt)) pt: the home's opening brings a \u{2026} beside Copy link")
      let besideOpen = try await sampled("home open beside copy link") { app.toggleSidePage() }
      try await ctx.waitUntil("the panel's home opens", timeout: 5) { panel.showing }
      try await waitRowStill("home open beside copy link settled")
      settled("home open beside copy link")
      checkMove(besideOpen, "home open beside copy link")
      let besideClose = try await sampled("home close beside copy link") { app.toggleSidePage() }
      try await ctx.waitUntil("the panel's home closes", timeout: 5) { !panel.isShowingOrOpening }
      try await waitRowStill("home close beside copy link settled")
      settled("home close beside copy link")
      checkMove(besideClose, "home close beside copy link")

      w.setFrame(NSRect(x: frame.minX, y: frame.minY, width: 760, height: frame.height), display: true)
      try await waitRowStill("760 settled")
      var homeFolds = false
      for round in 0..<2 {
        let before = projectForm()
        let opening = try await sampled("home open \(round)") { app.toggleSidePage() }
        try await ctx.waitUntil("the panel's home opens", timeout: 5) { panel.showing }
        try await waitRowStill("home open \(round) settled")
        settled("home open \(round)")
        let after = projectForm()
        ctx.log("home \(round): the project button \(before) → \(after)")
        checkMove(opening, "home open \(round)")
        let closing = try await sampled("home close \(round)") { app.toggleSidePage() }
        try await ctx.waitUntil("the panel's home closes", timeout: 5) { !panel.isShowingOrOpening }
        try await waitRowStill("home close \(round) settled")
        settled("home close \(round)")
        checkMove(closing, "home close \(round)")
        if before != "folded", after == "folded" { homeFolds = true; break }
        w.setFrame(NSRect(x: frame.minX, y: frame.minY, width: 640, height: frame.height), display: true)
        try await waitRowStill("640 settled")
      }
      try ctx.require(homeFolds, "the panel's home folds the project button into the row's \u{2026} in a narrow window")
      // The edge crosses its icon in about a frame's time: seen part way on one move of the two is enough.
      ctx.expect((covered["project"] ?? 0) >= 1, "the project button shows part way covered going into the \u{2026} or coming out", "\(covered)")
      ctx.expect(dotsBesideStayer >= 1, "the \u{2026} comes or goes on the panel's home while copy link stays beside it", "\(dotsBesideStayer) moves")

      // Another narrowing before the move is over: the open panel grown, and grown further part way through; and one going
      // less far: grown, and given part of it back part way through. The title is long enough to fill its room at every
      // width here, so it starts where it did and only its end moves: from where it shows to the new end, with no step,
      // and nothing after it drawn over it.
      let longTitle = "Notes from a long walk along the coast, with the tide out and the light going, written down before they "
        + "went, one by one, as the path climbed and the town came into view below"
      try "<!doctype html><title>\(longTitle)</title><h1 style='font:600 32px -apple-system;margin:48px'>Notes</h1>"
        .write(to: folder.appendingPathComponent("long.html"), atomically: true, encoding: .utf8)
      let long = try ctx.unwrap(URL(string: "http://localhost:\(port)/long.html"), "url")
      ctx.onCleanup { panel.setTemporaryWidth(nil) }
      w.setFrame(NSRect(x: frame.minX, y: frame.minY, width: 1400, height: frame.height), display: true)
      app.runtime.navigate(mainTab, to: long)
      try await ctx.waitUntil("the long title shows", timeout: 10) { mainTab.title == longTitle }
      app.toggleSidePage()
      try await ctx.waitUntil("the panel opens", timeout: 5) { panel.showing }
      await ctx.sleep(0.8)
      let openWidth = panel.width
      /// The open panel grown to `width` (nil: given back), and to `partWay` 0.1 s later when given.
      @MainActor func grow(_ name: String, to width: CGFloat?, partWay: CGFloat? = nil) async throws -> [PageRowSample] {
        let samples = try await sampled(name) {
          panel.setTemporaryWidth(width)
          if let partWay {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { MainActor.assumeIsolated { panel.setTemporaryWidth(partWay) } }
          }
        }
        await ctx.sleep(0.4)
        settled(name)
        let ends = partWay ?? width ?? openWidth
        ctx.expect(abs(panel.width - ends) < 1, "\(name): the panel ends at the width it was given", "\(Int(panel.width)) pt, not \(Int(ends))")
        return samples
      }
      @MainActor func rows(_ samples: [PageRowSample]) -> [(time: TimeInterval, places: [String: (minX: CGFloat, maxX: CGFloat)])] {
        samples.map { (time: $0.time, places: $0.row) }
      }
      let (some, more) = (openWidth + 80, openWidth + 160)
      try ctx.require(more <= panel.maxWidth, "room to grow the panel 160 pt", "\(Int(openWidth)) pt, at most \(Int(panel.maxWidth))")
      let growSome = try await grow("long title, panel grown 80 pt", to: some)
      let backSome = try await grow("long title, panel given back from 80 pt", to: nil)
      let growMore = try await grow("long title, panel grown 160 pt", to: more)
      let backMore = try await grow("long title, panel given back from 160 pt", to: nil)
      let peaks = peakSpeeds([growSome, backSome, growMore, backMore].map(rows))
      ctx.log("long title: the panel \(Int(openWidth)) pt; the title's end \(backMore.last?.row["title end"]?.maxX ?? -1), "
              + "\(growSome.last?.row["title end"]?.maxX ?? -1) grown 80 pt, \(growMore.last?.row["title end"]?.maxX ?? -1) grown 160 pt")
      for (name, first, then, toward) in [
        ("long title, panel grown 80 pt, then 160 pt part way", some, more, growSome),
        ("long title, panel grown 160 pt, then back to 80 pt part way", more, some, growMore),
      ] {
        let samples = try await grow(name, to: first, partWay: then)
        checkMove(samples, name, holds: false)
        let breaks = turnedBackBreaks(rows(samples), toward: toward.last?.row ?? [:], peaks: peaks)
        ctx.expect(breaks.isEmpty, "\(name): the title's end and what stays after it never close under their gaps, nor jump",
                   breaks.prefix(4).joined(separator: "; "))
        _ = try await grow("\(name), given back", to: nil)
      }
    }
  }

  /// An unpacked extension written to a temporary folder: a manifest with an action, and its icon, `symbol` in white on a
  /// rounded `color` square.
  @MainActor static func madeExtension(_ ctx: E2EContext, name: String, symbol: String, color: NSColor) async throws -> ExtensionInfo {
    let engine = ctx.engine
    await engine.extensions.refresh()
    if let e = engine.extensions.installed.first(where: { $0.name == name }) { return e }
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dew-e2e-ext-\(symbol)-\(UUID().uuidString.prefix(6))")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let manifest = """
      {"manifest_version": 3, "name": "\(name)", "version": "1.0",
       "icons": {"128": "icon128.png"},
       "action": {"default_title": "\(name)", "default_icon": {"128": "icon128.png"}, "default_popup": "popup.html"}}
      """
    try manifest.write(to: dir.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
    try "<!doctype html><body style=\"width:220px;height:120px;font:13px system-ui;padding:12px\">\(name)</body>"
      .write(to: dir.appendingPathComponent("popup.html"), atomically: true, encoding: .utf8)
    let size = 128
    let rep = try ctx.unwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                                              samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                              bytesPerRow: 0, bitsPerPixel: 0), "icon bitmap")
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let rect = NSRect(x: 0, y: 0, width: size, height: size)
    color.setFill()
    NSBezierPath(roundedRect: rect.insetBy(dx: 8, dy: 8), xRadius: 28, yRadius: 28).fill()
    let config = NSImage.SymbolConfiguration(pointSize: 64, weight: .semibold).applying(.init(paletteColors: [.white]))
    if let glyph = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(config) {
      let g = glyph.size
      glyph.draw(in: NSRect(x: (CGFloat(size) - g.width) / 2, y: (CGFloat(size) - g.height) / 2, width: g.width, height: g.height))
    }
    NSGraphicsContext.restoreGraphicsState()
    try ctx.unwrap(rep.representation(using: .png, properties: [:]), "icon png").write(to: dir.appendingPathComponent("icon128.png"))
    let id = try await engine.extensions.loadUnpacked(at: dir)
    await engine.extensions.refresh()
    return try ctx.unwrap(engine.extensions.installed.first { $0.id == id }, "\(name) loaded (\(id))")
  }

  /// Asks the probe's service worker (through its content script on `page`) for this page's badge and its colors
  /// (`chrome.action.setBadgeText` / `setBadgeBackgroundColor` / `setBadgeTextColor`, scope 'tab').
  @MainActor static func setProbeAction(_ ctx: E2EContext, _ page: any BrowserHandle, badge: String, color: String? = nil,
                                        textColor: String? = nil) async throws -> JSONValue {
    func js(_ v: String?) -> String { v.map { "'\($0)'" } ?? "undefined" }
    _ = try await ctx.js(page, """
      (document.documentElement.removeAttribute('data-dewprobe-action'),
       window.postMessage({type: 'dewprobe-request', what: 'action', scope: 'tab', badge: \(js(badge)), color: \(js(color)),
                           textColor: \(js(textColor))}, '*'), true)
      """)
    let r = try await ctx.waitForJS(page, "document.documentElement.getAttribute('data-dewprobe-action') && JSON.parse(document.documentElement.getAttribute('data-dewprobe-action'))", timeout: 10)
    try ctx.require(r["error"].string == nil, "chrome.action calls succeeded", r["error"].string ?? "")
    return r
  }

  /// `rect` (window coordinates) cut out of a window capture, kept as a PNG.
  @MainActor static func attachCrop(_ ctx: E2EContext, _ image: CGImage, _ w: NSWindow, _ rect: NSRect, _ name: String) {
    if let crop = E2ERegion.crop(image, w, rect), let png = E2ECapture.pngData(crop) { ctx.attach(png, name: E2EContext.slug(name) + ".png") }
  }

  /// The largest channel difference.
  static func distance(_ a: E2ECapture.Pixel, _ b: E2ECapture.Pixel) -> Int { max(abs(a.r - b.r), abs(a.g - b.g), abs(a.b - b.b)) }
}

/// Moving together, on one bar move (design rule M14): for each two neighbors in the row after the
/// title that stay (`rows`: each sample's places as drawn, against the row's start; the title's end as "title end"),
/// their gap never closes under the smaller of their gaps before the move and at rest, less 1 pt, and narrowing, the left
/// one stands still while the gap is still more than its gap at rest and 1 pt. What stays is what shows in every sample.
/// Not for a move turned back (`turnedBackBreaks`): the gap its first layout was taking them to is in neither its start
/// nor its end.
@MainActor private func togetherBreaks(_ rows: [(time: TimeInterval, places: [String: (minX: CGFloat, maxX: CGFloat)])]) -> [String] {
  guard let first = rows.first?.places, let last = rows.last?.places, let titleEnd = last["title end"]?.maxX else {
    return ["no title drawn"]
  }
  let stays = last.keys.filter { key in last[key]!.minX >= titleEnd - 0.5 && rows.allSatisfy { $0.places[key] != nil } }
    .sorted { last[$0]!.minX < last[$1]!.minX }
  var found: [String] = []
  for (left, right) in zip(stays, stays.dropFirst()) {
    let rest = last[right]!.minX - last[left]!.maxX
    let least = min(rest, first[right]!.minX - first[left]!.maxX) - 1
    let start = first[left]!.minX
    let narrowing = last[left]!.minX < start - 1
    for row in rows {
      let l = row.places[left]!, gap = row.places[right]!.minX - l.maxX
      let at = String(format: "at %.3f s: ", row.time)
      let r = row.places[right]!
      let places = String(format: " (%@ %.1f-%.1f, %@ %.1f-%.1f; before %.1f and %.1f, at rest %.1f and %.1f)", left, l.minX, l.maxX,
                          right, r.minX, r.maxX, first[left]!.maxX, first[right]!.minX, last[left]!.maxX, last[right]!.minX)
      if gap < least { found.append(at + "\(left) and \(right) \(gap) pt apart, \(rest) at rest" + places) }
      if narrowing, gap > rest + 1, abs(l.minX - start) > 1 {
        found.append(at + "\(left) moved \(l.minX - start) pt with \(right) \(gap) pt from it, \(rest) at rest" + places)
      }
    }
  }
  return found
}

private typealias PlaceRow = (time: TimeInterval, places: [String: (minX: CGFloat, maxX: CGFloat)])

/// The drawn frames in `rows`: each sample where something drawn moved, with how long its step took. Samples come every
/// few ms and a drawn place changes about once a frame, so a step takes the time since the last change, not since the
/// last sample. One frame's change can show in two samples a few ms apart, so a step counts as half a frame at least.
/// A wait of more than two frames right after a frame of a move (one that came within two frames of the one before and
/// moved something 2 pt or more) is a slow frame, a busy host's, and counts whole, up to four frames; after a rest, or
/// the first sample, it's where a move starts on screen, whose start isn't drawn, and counts as a frame.
private func drawnSteps(_ rows: [PlaceRow]) -> [(before: PlaceRow, after: PlaceRow, time: TimeInterval)] {
  var frames: [(row: PlaceRow, step: CGFloat)] = rows.prefix(1).map { ($0, 0) }
  for (before, after) in zip(rows, rows.dropFirst()) {
    let step = after.places.compactMap { key, at in before.places[key].map { abs(at.minX - $0.minX) } }.max() ?? 0
    if step > 0.05 { frames.append((after, step)) }
  }
  let frame = 1.0 / 60
  return frames.indices.dropFirst().map { n in
    let gap = frames[n].row.time - frames[n - 1].row.time
    let moving = n >= 2 && frames[n - 1].row.time - frames[n - 2].row.time <= 2 * frame && frames[n - 1].step >= 2
    return (frames[n - 1].row, frames[n].row, gap <= 2 * frame ? max(gap, frame / 2) : moving ? min(gap, 4 * frame) : frame)
  }
}

/// Each item's top speed over `moves` (points a second), frame by frame (`drawnSteps`). Each move's samples are timed
/// from its own start, so each is walked on its own.
@MainActor private func peakSpeeds(_ moves: [[PlaceRow]]) -> [String: CGFloat] {
  var peak: [String: CGFloat] = [:]
  for (before, after, dt) in moves.flatMap(drawnSteps) {
    for (key, at) in after.places {
      guard let was = before.places[key] else { continue }
      peak[key] = max(peak[key] ?? 0, abs(at.minX - was.minX) / dt)
    }
  }
  return peak
}

/// A move turned back part way, for what stays (as `togetherBreaks`): two neighbors never closer than the smallest of
/// their gaps before, at rest, and at rest on the move it turned back (`toward`, that move's end), less 1 pt; and none
/// of them goes faster from one drawn frame to the next (`drawnSteps`) than on the moves there and back (`peaks`, points
/// a second), by more than a quarter and 2 pt, the title's end the way what stays after it does and no further, by 8 pt (with
/// nothing after it, by its own speed): what moves runs on those moves' curves, without a jump of its own.
@MainActor private func turnedBackBreaks(_ rows: [PlaceRow],
                                         toward: [String: (minX: CGFloat, maxX: CGFloat)], peaks: [String: CGFloat]) -> [String] {
  guard let first = rows.first?.places, let last = rows.last?.places, let titleEnd = last["title end"]?.maxX else {
    return ["no title drawn"]
  }
  let stays = last.keys.filter { key in last[key]!.minX >= titleEnd - 0.5 && rows.allSatisfy { $0.places[key] != nil } }
    .sorted { last[$0]!.minX < last[$1]!.minX }
  var found: [String] = []
  for (left, right) in zip(stays, stays.dropFirst()) {
    let rest = last[right]!.minX - last[left]!.maxX
    let there = toward[left].flatMap { l in toward[right].map { $0.minX - l.maxX } } ?? rest
    let least = min(rest, there, first[right]!.minX - first[left]!.maxX) - 1
    for row in rows {
      let gap = row.places[right]!.minX - row.places[left]!.maxX
      if gap < least {
        found.append(String(format: "at %.3f s: %@ and %@ %.1f pt apart (%.1f at rest, %.1f where it was going)", row.time, left, right,
                            gap, rest, there))
      }
    }
  }
  // The title's end steps the way the first of what stays after it does, in the same frame, and no further: it rides the
  // row's end until it stops. Its own top speed rests on the two or three frames it takes to stop, which land differently
  // each run, so it's held to that only with nothing after it.
  let after = stays.first { $0 != "title end" }
  for (before, now, dt) in drawnSteps(rows) {
    for key in stays {
      let step = abs(now.places[key]!.minX - before.places[key]!.minX)
      if key == "title end", let after {
        let own = now.places[key]!.minX - before.places[key]!.minX
        let rides = now.places[after]!.minX - before.places[after]!.minX
        if abs(own - min(max(own, min(0, rides)), max(0, rides))) > 8 {
          found.append(String(format: "at %.3f s: title end stepped %+.1f pt, %@ %+.1f", now.time, own, after, rides))
        }
      } else if step > (peaks[key] ?? 0) * dt * 1.25 + 2 {
        found.append(String(format: "at %.3f s: %@ stepped %.1f pt in %.0f ms (%.0f pt a second at most there and back)", now.time,
                            key, step, dt * 1000, peaks[key] ?? 0))
      }
    }
  }
  return found
}

/// `layer`'s mask as the screen draws it: the presentation tree's, so a mask put on since the last commit (not drawn yet) is
/// none, and one taken off is still there; the model's only for a layer not drawn yet.
@MainActor private func shownMask(_ layer: CALayer) -> CALayer? {
  guard let shown = layer.presentation() else { return layer.mask }
  return shown.mask
}

/// The page row's fold spec's samples, as they're taken.
private final class PageRowSamples {
  var list: [PageRowSample] = []
}

/// One sample of the page row's fold spec (window points, as drawn): the row's start, the title's end, and each item.
private struct PageRowSample {
  var time: TimeInterval
  var rowX: CGFloat
  var titleMaxX: CGFloat?
  /// How wide the title shows, and how wide it's laid out (AppKit draws its words only inside that).
  var titleLaid: (shown: CGFloat, laid: CGFloat)?
  var items: [String: PageRowItem] = [:]
  /// What's in the row as drawn, against its start (`togetherBreaks`).
  var row: [String: (minX: CGFloat, maxX: CGFloat)] = [:]
}

/// One of the page row's items in a sample: where it's drawn, how much of it shows, and its opacity as drawn.
private struct PageRowItem {
  var minX, maxX, shownMinX, shownMaxX: CGFloat
  var opacity: Float
}

/// The pins' fold spec's samples, as they're taken.
private final class PinFoldSamples {
  var list: [PinFoldSample] = []
}

/// One sample of the pins' fold spec: each pin's and the Extensions button's place and how much of it shows, the row's
/// end and clip (window points, as drawn), and what's drawn over the title: Back, Forward or Reload before it, the
/// Extensions button or the row's "…" after it.
private struct PinFoldSample {
  var time: TimeInterval
  var rowMaxX: CGFloat
  var clipMaxX: CGFloat
  var places: [ObjectIdentifier: (x: CGFloat, maxX: CGFloat, opacity: Float, kind: String, shownX: CGFloat, shownMaxX: CGFloat)] = [:]
  var clusterX: (minX: CGFloat, maxX: CGFloat)?
  var clusterShown: (minX: CGFloat, maxX: CGFloat)?
  var navOverTitle: [String] = []
  var overTitle: [String] = []
  /// The Incognito tag as drawn, and the title's leading edge.
  var tagX: (minX: CGFloat, maxX: CGFloat)?
  var titleLeadX: CGFloat?
  /// What's in the row as drawn, against its start (`togetherBreaks`).
  var row: [String: (minX: CGFloat, maxX: CGFloat)] = [:]
}
