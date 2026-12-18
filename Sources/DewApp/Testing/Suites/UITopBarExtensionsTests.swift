#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// The workspace's pinned extensions in the main page's title pill, between reload and Copy link, and
/// Ask Dew just left of Lazy Search. Every pin the row has room for is an icon, newest leftmost; a row too narrow folds
/// the newest into the trailing puzzle's list one at a time.
extension UISuites {
  func addTopBarExtensionsTests(_ s: E2ESuite) {
    s.test("topbar extensions: pinned ones sit before Copy link; a 4th and 5th pin show as icons leftmost and move none of the others",
           requires: [.shellDriver, .fixtures, .foreground, .realEngine]) { ctx in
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

      @MainActor func captureBoth(_ name: String) async {
        for scheme in [ColorSchemeSetting.light, .dark] {
          app.preferences.colorScheme = scheme
          app.updatePalette()
          await ctx.sleep(0.8)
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
      await ctx.sleep(0.4)
      let link = try ctx.unwrap(frame("topbar.button.link"), "Copy link")
      let title = try ctx.unwrap(frame("topbar.title.\(tabID.uuidString)"), "the title")
      let puzzle = try ctx.unwrap(frame(puzzleID), "the persistent trailing puzzle")
      let slots = try three.map { try ctx.unwrap(icon($0), "icon of \($0)") }
      ctx.expect(link.maxX <= slots[2].minX + 0.5 && slots[2].maxX <= slots[1].minX + 0.5 && slots[1].maxX <= slots[0].minX + 0.5 && slots[0].maxX <= puzzle.minX + 0.5,
                 "after Copy link, newest leftmost to oldest nearest the trailing puzzle", "link \(link) slots \(slots) puzzle \(puzzle)")
      ctx.expect(slots.allSatisfy { $0.minX >= title.maxX && abs($0.midY - link.midY) < 2 }, "in the pill, after the title",
                 "\(slots) title \(title)")
      await captureBoth("3")

      // A 4th: the three icons and the trailing puzzle stay exactly where they were; the 4th is an icon too, leftmost.
      model.setPinned(made[3].id, in: wsID, pinned: true)
      let four = model.pinnedExtensions(in: wsID).map(\.id)
      ctx.expect(Array(four.prefix(3)) == three, "the 4th pinned goes last", "\(four)")
      await ctx.sleep(0.5)
      for (k, id) in four.prefix(3).enumerated() {
        let now = try ctx.unwrap(icon(id), "icon of \(id)")
        ctx.expect(abs(now.minX - slots[k].minX) < 0.5, "pinned \(k + 1) didn't move", "\(now) vs \(slots[k])")
      }
      ctx.expect(frame(puzzleID).map { abs($0.minX - puzzle.minX) < 0.5 } ?? false, "the puzzle stayed put")
      let fourth = try ctx.unwrap(icon(four[3]), "the 4th's icon in the bar")
      ctx.expect(fourth.maxX <= slots[2].minX + 0.5 && abs(fourth.midY - slots[2].midY) < 2, "the 4th leftmost of the pins",
                 "\(fourth) vs \(slots[2])")
      ctx.expect((frame("topbar.button.link")?.maxX ?? .infinity) <= fourth.minX + 0.5, "Copy link before the 4th")
      await captureBoth("4")

      // A 5th: an icon too, leftmost; the others and the puzzle stay put.
      model.setPinned(made[4].id, in: wsID, pinned: true)
      let five = model.pinnedExtensions(in: wsID).map(\.id)
      ctx.expect(Array(five.prefix(4)) == four, "the 5th pinned goes last", "\(five)")
      await ctx.sleep(0.6)
      ctx.expect(frame(puzzleID).map { abs($0.minX - puzzle.minX) < 0.5 } ?? false, "the puzzle stays put with a 5th")
      let fifth = try ctx.unwrap(icon(five[4]), "the 5th's icon in the bar")
      ctx.expect(fifth.maxX <= fourth.minX + 0.5 && icon(five[3]).map { abs($0.minX - fourth.minX) < 0.5 } == true,
                 "the 5th leftmost, the 4th where it was", "\(fifth) vs \(fourth)")

      // The puzzle's popover: compact icon-tile grid (ExtensionSettingsTile) for all active extensions + '+' tile.
      @MainActor func openDropdown() async throws {
        await E2EInput.hover(to: NSPoint(x: puzzle.midX, y: puzzle.midY), in: w)
        await ctx.sleep(0.2)
        await E2EInput.click(at: NSPoint(x: puzzle.midX, y: puzzle.midY), in: w)
        try await ctx.waitUntil("the popover shows icon tiles for all 5 active extensions and '+'", timeout: 3) {
          five.allSatisfy { windowShowing("workspaceSettings.extension.\($0)") != nil }
            && windowShowing("workspaceSettings.addExtension") != nil
        }
        await ctx.sleep(0.4)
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
      await ctx.sleep(0.4)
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
        await ctx.sleep(0.3)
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
      await ctx.sleep(0.8)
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
        await ctx.sleep(0.8)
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
      await ctx.sleep(0.8)
      ctx.capture(w, "pins-five-split-side")
      var seen: [Int] = []
      var last = pins.count
      for sideWidth in stride(from: panel.maxWidth, through: RightPanelState.minWidth, by: -8) {
        panel.width = sideWidth
        await ctx.sleep(0.3)
        let shown = shownPins()
        if shown.count != seen.last {
          seen.append(shown.count)
          if shown.count == pins.count - 2 { ctx.capture(w, "pins-two-folded-split-side") }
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
      @MainActor func sweep(_ name: String, _ widths: [CGFloat], narrowing: String, set: (CGFloat) -> Void, shot: String? = nil,
                            at shots: Set<Int> = []) async throws -> (side: [Int], main: [Int]) {
        var seen: (side: [Int], main: [Int]) = ([], [])
        var last: (side: Set<String>, main: Set<String>)?
        for width in widths {
          set(width)
          await ctx.sleep(0.15)
          let now = (side: try ctx.unwrap(shows("topbar.side.titleBar"), "the side row"),
                     main: try ctx.unwrap(shows("topbar.titleBar"), "the main row"))
          if let shot, shots.contains(Int(width)) { ctx.capture(w, "split-\(shot)-\(Int(width))") }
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
        await ctx.sleep(0.8)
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
      await ctx.sleep(0.8)
      _ = try await sweep("a private page, the side row narrowing", down, narrowing: "side", set: { panel.width = $0 })
      let sidebarLayout = E2ESidebarLayout(app.layout)
      ctx.onCleanup { sidebarLayout.restore(app.layout) }
      workspace.liveState.focusedOn = .primary
      panel.width = narrowest
      app.layout.leftPanelWidth = LayoutState.minLeftPanelWidth
      w.setFrame(NSRect(x: savedFrame.minX, y: savedFrame.minY, width: Metrics.windowMinSize.width, height: savedFrame.height), display: true)
      await ctx.sleep(0.8)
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
    // workspace's (their popups hang from them, their badges unpin there), never the one switched away from.
    s.test("topbar extensions: two workspaces pinning the same ones; after a switch the icons and the puzzle act on the one in front",
           requires: [.shellDriver, .fixtures, .foreground, .realEngine]) { ctx in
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
      let made = [try await ctx.probeExtension(),
                  try await Self.madeExtension(ctx, name: "Reading List", symbol: "bookmark.fill", color: .systemOrange),
                  try await Self.madeExtension(ctx, name: "Password Keeper", symbol: "key.fill", color: .systemBlue),
                  try await Self.madeExtension(ctx, name: "Night Owl", symbol: "moon.fill", color: .systemPurple)]
      for info in made {
        try await ctx.waitUntil("Dew lists \(info.name)", timeout: 10) { model.installed.contains { $0.id == info.id } }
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
      try await front(a, "a")
      try await ctx.waitUntil("A's icon", timeout: 5) { icon(a.ws, shared) != nil }
      try await front(b, "b")
      try await ctx.waitUntil("B's icon, none of A's", timeout: 5) { icon(b.ws, shared) != nil && icon(a.ws, shared) == nil }
      await ctx.sleep(0.4)
      let sharedIcon = try ctx.unwrap(icon(b.ws, shared), "B's icon")
      await E2EInput.click(at: middle(sharedIcon), in: w)
      try await popupHangs(from: sharedIcon, shared, "B's icon")

      // Four pinned in each: the three on everywhere (one pin list for all workspaces), then one on in that workspace only
      // (A's Night Owl, B's Clip Notes), so each puzzle holds the third and its own. After the switch the puzzle and the
      // icons are B's.
      let ownA = made[3].id
      let ownB = try await Self.madeExtension(ctx, name: "Clip Notes", symbol: "paperclip", color: .systemGreen).id
      try await ctx.waitUntil("Dew lists Clip Notes", timeout: 10) { model.installed.contains { $0.id == ownB } }
      model.setPinned(ownA, in: wsA, pinned: false)
      model.setPinned(ownB, in: wsB, pinned: false)
      model.enableInWorkspace(ownA, workspace: wsA)
      model.enableInWorkspace(ownB, workspace: wsB)
      ctx.onCleanup {
        for (id, ws) in [(ownA, wsA), (ownB, wsB)] {
          model.setPinned(id, in: ws, pinned: false)
          model.move(id, to: .global, from: ws)
        }
      }
      for info in made[1...2] { model.setPinned(info.id, in: wsB, pinned: true) }
      model.setPinned(ownA, in: wsA, pinned: true)
      model.setPinned(ownB, in: wsB, pinned: true)
      let everywhere = made.prefix(3).map(\.id)
      let fourA = model.pinnedExtensions(in: wsA).map(\.id), four = model.pinnedExtensions(in: wsB).map(\.id)
      try ctx.require(fourA == everywhere + [ownA] && four == everywhere + [ownB], "the same three, then each its own",
                      "A \(fourA) / B \(four)")
      try await front(a, "a")
      try await ctx.waitUntil("A's puzzle", timeout: 5) { puzzle(a.ws) != nil }
      try await front(b, "b")
      try await ctx.waitUntil("B's puzzle and icons, none of A's", timeout: 5) {
        puzzle(b.ws) != nil && puzzle(a.ws) == nil && four.prefix(2).allSatisfy { icon(b.ws, $0) != nil && icon(a.ws, $0) == nil }
      }
      await ctx.sleep(0.4)
      let bPuzzle = try ctx.unwrap(puzzle(b.ws), "B's puzzle")
      let second = try ctx.unwrap(icon(b.ws, four[1]), "B's 2nd icon")
      await E2EInput.click(at: middle(second), in: w)
      try await popupHangs(from: second, four[1], "B's 2nd icon")

      @MainActor func openDropdown() async throws {
        await E2EInput.hover(to: middle(bPuzzle), in: w)
        await ctx.sleep(0.2)
        await E2EInput.click(at: middle(bPuzzle), in: w)
        try await ctx.waitUntil("B's popover shows icon tiles for B's active extensions", timeout: 3) {
          four.allSatisfy { windowShowing("workspaceSettings.extension.\($0)") != nil }
        }
        await ctx.sleep(0.4)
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
          await ctx.sleep(0.8)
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
