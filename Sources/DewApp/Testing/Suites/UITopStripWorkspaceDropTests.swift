#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

extension UISuites {
  func addTopStripWorkspaceDropTests(_ s: E2ESuite) {
    s.test("sidebar at the top and bottom opens the workspace row and tracks the pointer through a wheel fling",
           timeout: 120, requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (driver, window) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let row = try ctx.unwrap(app.workspaceRow, "workspace row controller")
      let start = try ctx.unwrap(app.currentWorkspace, "the starting workspace")
      let content = try ctx.unwrap(window.contentView, "window content")
      try await ctx.env.ensureForeground(window)
      guard CGPreflightPostEventAccess() else { try ctx.envBlocked("Mac cannot post HID events") }
      try workspaceRowOn(ctx, app)
      let priorPlacement = app.sidebarPlacement
      let (priorScheme, priorAppearance) = (app.preferences.colorScheme, NSApp.appearance)
      let priorList = WorkspaceRowLayout.shared.isList
      ctx.onCleanup {
        row.resetAll()
        WorkspaceRowLayout.shared.isList = priorList
        app.sidebarPlacement = priorPlacement
        app.preferences.colorScheme = priorScheme
        NSApp.appearance = priorAppearance
        app.actions.goToWorkspace(start)
      }

      app.sidebarPlacement = .left
      let width = app.layout.savedLeftPanelWidth - 16
      let columns = WorkspaceGridPlan.across(width: width)
      for i in 1...(6 * columns) {
        let id = await driver.e2eCreateWorkspace(title: "Workspace \(i)")
        ctx.onCleanup { await driver.e2eDeleteWorkspace(id: id) }
      }
      let first = try ctx.unwrap(WorkspaceRowSlots.regular(app).first, "first regular workspace")
      let second = try ctx.unwrap(WorkspaceRowSlots.regular(app).dropFirst().first, "second regular workspace")
      let source = CGEventSource(stateID: .hidSystemState)
      let screenTop = NSScreen.screens.first?.frame.maxY ?? 0

      @MainActor func quartz(_ point: NSPoint) -> CGPoint {
        let screen = window.convertPoint(toScreen: point)
        return CGPoint(x: screen.x, y: screenTop - screen.y)
      }
      @MainActor func mouse(_ type: CGEventType, at point: NSPoint) {
        E2ERealInput.post(CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: quartz(point), mouseButton: .left))
      }
      @MainActor func click(_ point: NSPoint) async {
        mouse(.mouseMoved, at: point)
        mouse(.leftMouseDown, at: point)
        await ctx.sleep(0.07)
        mouse(.leftMouseUp, at: point)
      }
      @MainActor func wheel(_ dy: Int32, at point: NSPoint, phase: NSEvent.Phase = [], momentum: Int64 = 0) {
        guard let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 1, wheel1: dy, wheel2: 0, wheel3: 0) else { return }
        event.location = quartz(point)
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase.rawValue))
        event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
        E2ERealInput.post(event)
      }
      @MainActor func descendants<V: NSView>(_ type: V.Type, in view: NSView) -> [V] {
        if let view = view as? V { return [view] }
        return view.subviews.flatMap { descendants(type, in: $0) }
      }
      @MainActor func cellInWindow(_ tile: WorkspaceRowTile) -> NSRect { tile.convert(tile.cell, to: nil) }
      @MainActor func chip() -> NSRect? { E2EViewFrames.frame("strip.workspace", in: window) }
      @MainActor func center(_ rect: CGRect) -> CGPoint { CGPoint(x: rect.midX, y: rect.midY) }
      @MainActor func openChip() async throws {
        try await ctx.waitUntil("the chip reaches its edge", timeout: 3) {
          guard let anchor = chip() else { return false }
          let middle = content.convert(content.bounds, to: nil).midY
          return app.sidebarPlacement == .top ? anchor.midY > middle : anchor.midY < middle
        }
        let anchor = try ctx.unwrap(chip(), "workspace chip")
        await click(NSPoint(x: anchor.minX + 22, y: anchor.midY))
        try await ctx.waitUntil("the chip opens the shared row in the browser window", timeout: 4) {
          row.isInteractive && row.view?.window === window && app.layout.showingLeftPanelPopover
        }
      }

      for floating in [false, true] {
        // The list is the row people have (the grid is a debug default, `DewWorkspaceRowLayout grid`).
        WorkspaceRowLayout.shared.isList = true
        row.planChanged()
        app.actions.goToWorkspace(first)
        try await ctx.waitUntil("the original sidebar's row is laid out", timeout: 3) {
          guard let view = row.view, view.window === window, view.superview is Sidebar else { return false }
          let plan = WorkspaceRowSlots.plan(app, width: view.bounds.width)
          return view.bounds.width > 0 && abs(view.bounds.height - plan.height - view.pinnedHeight) < 0.5
        }
        row.iconClicked()
        try await ctx.waitUntil("the original row opens", timeout: 4) { row.isInteractive }
        let sidebar = try ctx.unwrap(row.view, "the sidebar's workspace row")
        let sidebarTile = try ctx.unwrap(descendants(WorkspaceRowTile.self, in: sidebar).first { $0.workspace === second }, "sidebar tile")
        let cellSize = sidebarTile.cell.size
        row.dismiss()
        try await ctx.waitUntil("the original row closes", timeout: 3) { !row.isVisible }

        for placement in [SidebarPlacement.top, .bottom] {
          let label = "\(placement.rawValue)-\(floating ? "floating-dark" : "docked-light")"
          app.setLeftPanel(showing: true, floating: floating)
          app.sidebarPlacement = placement
          app.preferences.colorScheme = floating ? .dark : .light
          NSApp.appearance = NSAppearance(named: floating ? .darkAqua : .aqua)
          app.actions.goToWorkspace(first)
          try await openChip()
          let view = try ctx.unwrap(row.view, "strip workspace row")
          let tile = try ctx.unwrap(descendants(WorkspaceRowTile.self, in: view).first { $0.workspace === second }, "strip tile")
          ctx.expectEqual(tile.cell.height, cellSize.height, "\(label) uses the sidebar's tile height")
          let anchor = try ctx.unwrap(chip(), "the chip anchor")
          @MainActor func rect() -> CGRect { view.convert(view.bounds, to: nil) }
          @MainActor func menuRect() -> CGRect? { E2EViewFrames.frame("sidebar.createMenu", in: window) }
          let rowRect = rect()
          ctx.expect(content.convert(content.bounds, to: nil).contains(rowRect), "\(label) stays inside the browser")
          ctx.expect(placement == .top ? rowRect.maxY < anchor.minY : rowRect.minY > anchor.maxY, "\(label) opens toward the page")
          try await ctx.waitUntil("the workspace group grows to include Tidy and Clear", timeout: 3) {
            guard let group = chip(), let tidy = E2EViewFrames.frame("strip.tidyClear", in: window) else { return false }
            return group.contains(tidy) && abs(rect().minX - group.minX) < 0.5 && abs(rect().maxX - group.maxX) < 0.5
          }
          // Off the chip, down into the drop: Tidy and Clear stay while it's open, so it keeps the group's width.
          mouse(.mouseMoved, at: center(rect()))
          await ctx.sleep(0.4)
          ctx.expect(E2EViewFrames.frame("strip.tidyClear", in: window) != nil, "\(label) keeps Tidy and Clear while the drop is open")
          if let group = chip() {
            ctx.expect(abs(rect().minX - group.minX) < 0.5 && abs(rect().maxX - group.maxX) < 0.5,
                       "\(label) keeps the drop as wide as the group", "\(NSStringFromRect(rect())) \(NSStringFromRect(group))")
          }
          mouse(.mouseMoved, at: CGPoint(x: rect().maxX + 30, y: rect().midY))
          ctx.capture(window, "workspace-drop-\(label)")

          // The sidebar picker's last lines, under the workspaces and over the corner buttons.
          let hubLine = "workspaceRow.pinned.\(Workspace.agentsWorkspaceId.uuidString)", galleryLine = "workspaceRow.gallery"
          let hubRect = try ctx.unwrap(E2EViewFrames.frame(hubLine, in: window), "\(label): Agent hub's line")
          let galleryRect = try ctx.unwrap(E2EViewFrames.frame(galleryLine, in: window), "\(label): Show gallery view")
          let allRect = try ctx.unwrap(descendants(AllWorkspacesButton.self, in: view).first.map { $0.convert($0.bounds, to: nil) }, "the box")
          let tilesRect = try ctx.unwrap(descendants(WorkspaceRowScrollView.self, in: view).first.map { $0.convert($0.bounds, to: nil) }, "the tiles")
          ctx.expect(tilesRect.minY >= hubRect.maxY - 0.5 && hubRect.minY >= galleryRect.maxY - 0.5 && galleryRect.minY >= allRect.maxY - 0.5,
                     "\(label): the workspaces, Agent hub, Show gallery view, then the buttons",
                     "\(tilesRect) \(hubRect) \(galleryRect) \(allRect)")
          ctx.expect(rect().contains(hubRect) && rect().contains(galleryRect), "\(label): both lines are inside the list")
          if !floating {
            await click(center(hubRect))
            try await ctx.waitUntil("\(label): Agent hub's line goes there and the list closes", timeout: 4) {
              app.currentWorkspace?.isAgents == true && !row.isVisible
            }
            app.actions.goToWorkspace(first)
            try await openChip()
            await click(center(try ctx.unwrap(E2EViewFrames.frame(galleryLine, in: window), "Show gallery view again")))
            try await ctx.waitUntil("\(label): Show gallery view opens the Workspaces sheet and the list closes", timeout: 4) {
              app.commandSystem?.env.modals.modal == .workspaceOverview && !row.isVisible
            }
            app.commandSystem?.env.modals.dismiss()
            try await ctx.waitUntil("the sheet closes", timeout: 4) { app.commandSystem?.env.modals.modal == nil }
            try await openChip()
          }

          let create = try ctx.unwrap(descendants(SidebarCreateButton.self, in: view).first, "the row's Create button")
          @MainActor func clickCreate() async { await click(center(create.convert(create.bounds, to: nil))) }
          @MainActor func openCreate() async throws {
            await clickCreate()
            try await ctx.waitUntil("Create opens beside the row and plus rotates", timeout: 3) {
              row.isInteractive && create.isOpen && abs(abs(create.plusRotation) - .pi / 4) < 0.01 && menuRect() != nil
            }
          }
          try await openCreate()
          let menu = try ctx.unwrap(menuRect(), "the create menu frame")
          let menuView = try ctx.unwrap(descendants(SidebarCreateMenu.self, in: content).first, "the inline Create menu")
          menuView.layoutSubtreeIfNeeded()
          let fill = try ctx.unwrap(menuView.layer?.backgroundColor.flatMap(NSColor.init(cgColor:)), "the Create menu fill")
          let appearance = menuView.effectiveAppearance
          let contrast = NSColor.labelColor.rgba(for: appearance).contrastRatio(with: fill.rgba(for: appearance))
          ctx.expect(contrast >= Contrast.text, "\(label) keeps Create's labels readable", "contrast \(contrast):1")
          ctx.expect(menu.minX > rect().maxX, "\(label) puts Create to the right of the drop")
          ctx.expect(content.convert(content.bounds, to: nil).contains(menu), "\(label) keeps Create inside the browser")
          // Beside the "+", bottom edges aligned with the drop's (a list shorter than the menu at the top: tops aligned).
          let aligned = abs(menu.minY - rect().minY) < 1 || (placement == .top && menu.height > rect().height && abs(menu.maxY - rect().maxY) < 1)
          ctx.expect(aligned, "\(label) aligns the menu's bottom with the drop's", "\(NSStringFromRect(menu)) \(NSStringFromRect(rect()))")
          await ctx.sleep(0.5)
          ctx.capture(window, "workspace-drop-create-\(label)")
          await E2EInput.press(.escape, in: window)
          try await ctx.waitUntil("Esc closes Create and resets plus with the drop still open", timeout: 3) {
            row.isInteractive && !create.isOpen && abs(create.plusRotation) < 0.01 && menuRect() == nil
          }
          if placement == .top, !floating {
            try await openCreate()
            await clickCreate()
            try await ctx.waitUntil("clicking the cross closes only Create", timeout: 3) {
              row.isInteractive && !create.isOpen && menuRect() == nil
            }
            try await openCreate()
            await click(CGPoint(x: menu.maxX + 10, y: menu.midY))
            try await ctx.waitUntil("a click outside the two surfaces closes both", timeout: 3) {
              !row.isVisible && !create.isOpen && menuRect() == nil
            }
            // Closed, the group goes back to its resting width once the pointer is off the chip.
            mouse(.mouseMoved, at: CGPoint(x: menu.maxX + 30, y: menu.midY))
            try await ctx.waitUntil("the workspace group returns to its resting width", timeout: 3) {
              E2EViewFrames.frame("strip.tidyClear", in: window) == nil
            }
            try await openChip()
          }

          let scroll = try ctx.unwrap(descendants(WorkspaceRowScrollView.self, in: view).first, "the row's scroll view")
          let clip = scroll.contentView
          let offset = clip.bounds.minY
          let pointer = center(cellInWindow(tile))
          ctx.log("\(label): viewport \(clip.bounds.height), document \(scroll.documentView?.frame.height ?? 0)")
          mouse(.mouseMoved, at: pointer)
          try await ctx.waitUntil("the tile under the pointer lights", timeout: 3) { row.hoveredTile == second.id }
          var misses = 0
          var hoveredDuringScroll = Set<UUID>()
          @MainActor func sample() {
            let live = window.mouseLocationOutsideOfEventStream
            let expected = descendants(WorkspaceRowTile.self, in: view)
              .first { $0.cell.contains($0.convert(live, from: nil)) }?.workspace.id
            if let expected { hoveredDuringScroll.insert(expected) }
            if row.hoveredTile != expected {
              misses += 1
              ctx.log("\(label): hover at offset \(clip.bounds.minY), expected \(String(describing: expected)), got \(String(describing: row.hoveredTile))")
            }
          }
          wheel(-19, at: pointer, phase: .began)
          await ctx.sleep(0.045)
          for _ in 0..<7 {
            wheel(-19, at: pointer, phase: .changed)
            await ctx.sleep(0.045)
            sample()
          }
          wheel(0, at: pointer, phase: .ended)
          for phase in [Int64(1), 2, 2, 2, 3] {
            wheel(phase == 3 ? 0 : -19, at: pointer, momentum: phase)
            await ctx.sleep(0.045)
            sample()
          }
          await ctx.sleep(0.15)
          sample()
          ctx.expect(clip.bounds.minY > offset + 40, "\(label) scrolls through HID", "offset \(offset) → \(clip.bounds.minY)")
          ctx.expect(hoveredDuringScroll.count >= 2 && misses == 0, "\(label) tracks the tile during and after scroll",
                     "\(hoveredDuringScroll.count) tiles, \(misses) mismatches")
          let away = CGPoint(x: rect().maxX + 30, y: rect().midY)
          mouse(.mouseMoved, at: away)
          try await ctx.waitUntil("leaving the row clears its hover", timeout: 3) { row.hoveredTile == nil }

          if floating {
            await click(away)
          } else {
            await E2EInput.press(.escape, in: window)
          }
          try await ctx.waitUntil("the workspace row and its strip hold close", timeout: 3) {
            !row.isVisible && !app.layout.showingStripWorkspaceRow
          }
          try await openChip()
          let visibleTile = try ctx.unwrap(descendants(WorkspaceRowTile.self, in: view).first { $0.workspace === second }, "second workspace to pick")
          await click(center(cellInWindow(visibleTile)))
          try await ctx.waitUntil("a tile picks its workspace and closes the row", timeout: 4) {
            app.currentWorkspace === second && !row.isVisible && !app.layout.showingStripWorkspaceRow
          }
          if placement == .top, !floating {
            let tabID = await driver.e2eCreateTab(url: try ctx.fixture("/nav/a.html"), workspaceID: second.id.uuidString,
                                                  parentID: nil, select: true)
            let tab = try ctx.unwrap(second.tabs.first { $0.id.uuidString == tabID }, "page to move")
            ctx.onCleanup { await driver.e2eCloseTab(id: tabID) }
            let pillID = "strip.pill.\(tabID)"
            try await ctx.waitUntil("the page's pill appears", timeout: 3) { E2EViewFrames.frame(pillID, in: window) != nil }
            let pill = try ctx.unwrap(E2EViewFrames.frame(pillID, in: window), "the page's pill")
            let chipFrame = try ctx.unwrap(chip(), "the chip for the held page")
            let drag = await E2EDragGesture.begin(at: center(pill), in: window)
            await drag.move(to: center(chipFrame), duration: 0.3)
            try await ctx.waitUntil("holding a page on the chip opens the workspace row", timeout: 4) {
              row.isInteractive && app.sidebar.tabDrag?.draggingTab === tab
            }
            let target = try ctx.unwrap(descendants(WorkspaceRowTile.self, in: view).first { $0.workspace === first }, "first-row drop target")
            let cell = center(cellInWindow(target))
            let registered = app.sidebar.dropFrames.visibleWorkspaceFrame(first.id)
            ctx.log("Page drop at \(cell), registered tile \(String(describing: registered)), row \(String(describing: row.rowFrameInWindow))")
            await drag.move(to: cell, duration: 0.25)
            ctx.log("Page drop after move: phase \(row.phase), target \(String(describing: app.sidebar.tabDrag?.hoveredTarget))")
            try await ctx.waitUntil("the workspace tile takes the held page", timeout: 3) {
              app.sidebar.tabDrag?.hoveredTarget == .workspace(first.id)
            }
            await drag.release()
            try await ctx.waitUntil("the page moved and the row closed", timeout: 4) { tab.workspace === first && !row.isVisible }
          }
          if placement == .bottom, floating {
            try await openChip()
            mouse(.mouseMoved, at: CGPoint(x: rect().maxX + 30, y: rect().midY))
            try await ctx.waitUntil("the workspace group keeps Tidy and Clear before pressing Create", timeout: 3) {
              E2EViewFrames.frame("strip.tidyClear", in: window) != nil
            }
            try await openCreate()
            let item = try ctx.unwrap(E2EViewFrames.frame("sidebar.createMenu.workspace", in: window), "New Workspace")
            let before = Set(app.library.workspaces.map(\.id))
            await click(center(item))
            try await ctx.waitUntil("New Workspace creates a workspace and opens its settings at the chip", timeout: 4) {
              guard let current = app.currentWorkspace, !before.contains(current.id), current.liveState.editingAttribute == .title
              else { return false }
              return NSApp.keyWindow.flatMap { E2EViewFrames.frame("workspaceSettings.icon", in: $0) } != nil
            }
            let created = try ctx.unwrap(app.currentWorkspace, "the new workspace")
            created.liveState.editingAttribute = nil
            ctx.onCleanup { app.actions.deleteWorkspace(created, undoable: false) }
          }
        }
        app.sidebarPlacement = .left
        app.setLeftPanel(showing: true, floating: false)
      }
    }

    // D62, D63, D65: pages and empty/populated folders drop onto chip workspace tiles, docked rail workspace tiles,
    // and workspace creation "+" in both top and bottom placements, while keeping folders off "+" and respecting
    // privacy boundaries and distinct page "+" vs workspace "+".
    s.test("sidebar at the top and bottom: pages and folders drop onto chip tiles, docked rail tiles, and workspace creation plus",
           timeout: 180, requires: [.shellDriver, .fixtures]) { ctx in
      let (driver, window) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      await ctx.classicSidebarSwitchShown()
      let row = try ctx.unwrap(app.workspaceRow, "workspace row controller")
      let start = try ctx.unwrap(app.currentWorkspace, "starting workspace")
      let content = try ctx.unwrap(window.contentView, "content")
      let priorPlacement = app.sidebarPlacement
      let priorRow = app.preferences.enableWorkspaceRow
      let (priorFloating, priorShown) = (app.layout.leftPanelFloatingEnabled, app.layout.showLeftPanel)
      var createdWorkspaceIDs: [String] = []
      var privateWS: Workspace?
      ctx.onCleanup {
        row.resetAll()
        if let privateWS { app.actions.deleteWorkspace(privateWS, undoable: false) }
        for id in createdWorkspaceIDs { await driver.e2eDeleteWorkspace(id: id) }
        app.preferences.enableWorkspaceRow = priorRow
        app.workspaceRowSettingChanged()
        app.setLeftPanel(showing: priorShown, floating: priorFloating)
        app.sidebarPlacement = priorPlacement
        app.actions.goToWorkspace(start)
      }

      let wsA = try await ctx.workspace(driver, "Strip WS Source", tree: [("p1", []), ("p2", []), ("p3", []), ("f1", []), ("f2", [])],
                                        urls: [try ctx.fixture("/nav/a.html"), try ctx.fixture("/nav/b.html"), try ctx.fixture("/nav/c.html")])
      let wsB = try await ctx.workspace(driver, "Strip WS Target", tree: [("t1", [])], urls: [try ctx.fixture("/nav/a.html")])
      let sourceWS = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == wsA.ws }, "source workspace")
      let targetWS = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == wsB.ws }, "target workspace")
      let pws = app.actions.createPrivateWorkspace(goTo: false)
      privateWS = pws
      let height = content.bounds.height

      @MainActor func descendants<V: NSView>(_ type: V.Type, in view: NSView) -> [V] {
        if let view = view as? V { return [view] }
        return view.subviews.flatMap { descendants(type, in: $0) }
      }
      @MainActor func pill(_ id: UUID) -> NSRect? { E2EViewFrames.frame("strip.pill.\(id.uuidString)", in: window) }
      @MainActor func chip() -> NSRect? { E2EViewFrames.frame("strip.workspace", in: window) }
      @MainActor func center(_ r: CGRect) -> NSPoint { NSPoint(x: r.midX, y: r.midY) }
      @MainActor func fromTopLeft(_ r: CGRect) -> NSPoint { NSPoint(x: r.midX, y: height - r.midY) }

      app.setLeftPanel(showing: true, floating: false)

      for placement in [SidebarPlacement.top, .bottom] {
        app.sidebarPlacement = placement
        app.actions.goToWorkspace(sourceWS)
        await ctx.sleep(0.5)

        // A. Chip workspace row mode: populated folder -> chip tile (D63), empty folder -> chip tile (D63),
        // page -> chip footer "+" (D65), folder -> chip footer "+" rejected (D65).
        app.preferences.enableWorkspaceRow = true
        app.workspaceRowSettingChanged()
        await ctx.sleep(0.4)
        // Distinct page "+" (`strip.newPage`) is present on the strip and never triggers workspace creation (D65).
        ctx.expect(E2EViewFrames.frame("strip.newPage", in: window) != nil, "\(placement): strip page plus exists")

        let popFolder = try ctx.unwrap(app.actions.createFolder(in: sourceWS), "populated folder")
        let fTab = try ctx.unwrap(app.actions.createTab(in: sourceWS, url: try ctx.fixture("/nav/a.html"), switchToTab: false), "folder page")
        app.actions.move([fTab], into: popFolder)
        let emptyFolder = try ctx.unwrap(app.actions.createFolder(in: sourceWS), "empty folder")
        let plusPage = try ctx.unwrap(app.actions.createTab(in: sourceWS, url: try ctx.fixture("/nav/b.html"), switchToTab: false), "page for plus")
        await ctx.sleep(0.4)

        // Populated folder onto chip -> target workspace tile (D63).
        let popPill = try ctx.unwrap(pill(popFolder.id), "\(placement): populated folder pill")
        let chipRect = try ctx.unwrap(chip(), "\(placement): workspace chip")
        let popDrag = await E2EDragGesture.begin(at: center(popPill), in: window)
        await popDrag.move(to: center(chipRect), duration: 0.3)
        try await ctx.waitUntil("\(placement): holding folder on chip opens workspace row", timeout: 4) {
          row.isInteractive && app.sidebar.tabDrag?.draggedFolder === popFolder
        }
        let rowView = try ctx.unwrap(row.view, "strip workspace row")
        let targetTile = try ctx.unwrap(descendants(WorkspaceRowTile.self, in: rowView).first { $0.workspace === targetWS }, "target chip tile")
        await popDrag.move(to: center(targetTile.convert(targetTile.cell, to: nil)), duration: 0.25)
        try await ctx.waitUntil("\(placement): D63 chip tile lights for populated folder", timeout: 3) {
          app.sidebar.tabDrag?.hoveredTarget == .workspace(targetWS.id)
        }
        await popDrag.release()
        try await ctx.waitUntil("\(placement): D63 populated folder moved to target workspace", timeout: 4) {
          popFolder.workspace === targetWS && fTab.workspace === targetWS && !row.isVisible
        }
        await ctx.sleep(0.3)

        // Empty folder onto chip -> footer "+" rejected (D65), then target workspace tile accepted (D63).
        let emptyPill = try ctx.unwrap(pill(emptyFolder.id), "\(placement): empty folder pill")
        let emptyDrag = await E2EDragGesture.begin(at: center(emptyPill), in: window)
        await emptyDrag.move(to: center(chipRect), duration: 0.3)
        try await ctx.waitUntil("\(placement): holding empty folder on chip opens row", timeout: 4) {
          row.isInteractive && app.sidebar.tabDrag?.draggedFolder === emptyFolder
        }
        let createBtn = try ctx.unwrap(descendants(SidebarCreateButton.self, in: rowView).first, "chip row create plus")
        await emptyDrag.move(to: center(createBtn.convert(createBtn.bounds, to: nil)), duration: 0.25)
        await ctx.sleep(0.15)
        ctx.expect(app.sidebar.tabDrag?.hoveredTarget != .newWorkspaceButton, "\(placement): D65 folder rejected on chip row plus")
        let targetTile2 = try ctx.unwrap(descendants(WorkspaceRowTile.self, in: rowView).first { $0.workspace === targetWS }, "target chip tile 2")
        await emptyDrag.move(to: center(targetTile2.convert(targetTile2.cell, to: nil)), duration: 0.25)
        try await ctx.waitUntil("\(placement): D63 chip tile lights for empty folder", timeout: 3) {
          app.sidebar.tabDrag?.hoveredTarget == .workspace(targetWS.id)
        }
        await emptyDrag.release()
        try await ctx.waitUntil("\(placement): D63 empty folder moved to target workspace", timeout: 4) {
          emptyFolder.workspace === targetWS && !row.isVisible
        }
        await ctx.sleep(0.3)

        // Page onto chip -> row footer "+" creates a new workspace (D65).
        let beforeIDs = Set(app.library.workspaces.map(\.id))
        let plusPill = try ctx.unwrap(pill(plusPage.id), "\(placement): plus page pill")
        let plusDrag = await E2EDragGesture.begin(at: center(plusPill), in: window)
        await plusDrag.move(to: center(chipRect), duration: 0.3)
        try await ctx.waitUntil("\(placement): holding page on chip opens row", timeout: 4) {
          row.isInteractive && app.sidebar.tabDrag?.draggingTab === plusPage
        }
        try await ctx.waitUntil("\(placement): chip footer plus registered", timeout: 3) {
          app.sidebar.dropFrames.visibleNewWorkspaceButton != nil
        }
        let chipPlusFrame = try ctx.unwrap(app.sidebar.dropFrames.visibleNewWorkspaceButton, "chip plus drop frame")
        await plusDrag.move(to: fromTopLeft(chipPlusFrame), duration: 0.25)
        try await ctx.waitUntil("\(placement): D65 chip footer plus lights for page", timeout: 3) {
          app.sidebar.tabDrag?.hoveredTarget == .newWorkspaceButton
        }
        await plusDrag.release()
        try await ctx.waitUntil("\(placement): D65 page drop on chip plus creates workspace", timeout: 4) {
          guard let ws = app.currentWorkspace, !beforeIDs.contains(ws.id) else { return false }
          return plusPage.workspace === ws
        }
        if let created = app.currentWorkspace, !beforeIDs.contains(created.id) {
          created.liveState.editingAttribute = nil
          createdWorkspaceIDs.append(created.id.uuidString)
        }
        app.actions.goToWorkspace(sourceWS)
        await ctx.sleep(0.4)

        // B. Docked rail mode: page -> rail tile (D62), regular page -> private rail tile rejected (D62),
        // populated & empty folder -> rail tile (D63), page -> rail "+" (D65), folder -> rail "+" rejected (D65).
        app.preferences.enableWorkspaceRow = false
        app.workspaceRowSettingChanged()
        try await ctx.waitUntil("\(placement): docked rail shows", timeout: 3) {
          E2EViewFrames.frame("sidebar.rail", in: window) != nil
            && app.sidebar.dropFrames.visibleWorkspaceFrame(targetWS.id) != nil
        }
        await ctx.sleep(0.4)

        let railPage = try ctx.unwrap(app.actions.createTab(in: sourceWS, url: try ctx.fixture("/nav/a.html"), switchToTab: false), "rail page")
        let railPopFolder = try ctx.unwrap(app.actions.createFolder(in: sourceWS), "rail populated folder")
        let railFolderTab = try ctx.unwrap(app.actions.createTab(in: sourceWS, url: try ctx.fixture("/nav/b.html"), switchToTab: false), "rail folder page")
        app.actions.move([railFolderTab], into: railPopFolder)
        let railEmptyFolder = try ctx.unwrap(app.actions.createFolder(in: sourceWS), "rail empty folder")
        let railPlusPage = try ctx.unwrap(app.actions.createTab(in: sourceWS, url: try ctx.fixture("/nav/c.html"), switchToTab: false), "rail plus page")
        await ctx.sleep(0.4)

        let targetRailRect = try ctx.unwrap(app.sidebar.dropFrames.visibleWorkspaceFrame(targetWS.id), "\(placement): target rail tile frame")
        // Regular page onto private rail tile rejected, then onto regular target rail tile accepted (D62).
        let railPagePill = try ctx.unwrap(pill(railPage.id), "\(placement): rail page pill")
        let railPageDrag = await E2EDragGesture.begin(at: center(railPagePill), in: window)
        if let privRailRect = app.sidebar.dropFrames.visibleWorkspaceFrame(pws.id) {
          await railPageDrag.move(to: fromTopLeft(privRailRect), duration: 0.3)
          await ctx.sleep(0.15)
          ctx.expect(app.sidebar.tabDrag?.hoveredTarget != .workspace(pws.id), "\(placement): D62 regular page rejected on private rail tile")
        }
        await railPageDrag.move(to: fromTopLeft(targetRailRect), duration: 0.3)
        try await ctx.waitUntil("\(placement): D62 docked rail tile lights for page", timeout: 3) {
          app.sidebar.tabDrag?.hoveredTarget == .workspace(targetWS.id)
        }
        await railPageDrag.release()
        try await ctx.waitUntil("\(placement): D62 page moved via docked rail tile", timeout: 4) { railPage.workspace === targetWS }
        await ctx.sleep(0.3)

        // Populated folder directly onto docked rail tile (D63).
        let railPopPill = try ctx.unwrap(pill(railPopFolder.id), "\(placement): rail populated folder pill")
        let railPopDrag = await E2EDragGesture.begin(at: center(railPopPill), in: window)
        await railPopDrag.move(to: fromTopLeft(targetRailRect), duration: 0.35)
        try await ctx.waitUntil("\(placement): D63 docked rail tile lights for populated folder", timeout: 3) {
          app.sidebar.tabDrag?.hoveredTarget == .workspace(targetWS.id)
        }
        await railPopDrag.release()
        try await ctx.waitUntil("\(placement): D63 populated folder moved via docked rail tile", timeout: 4) {
          railPopFolder.workspace === targetWS && railFolderTab.workspace === targetWS
        }
        await ctx.sleep(0.3)

        // Empty folder directly onto docked rail "+": rejected (D65), then onto target rail tile: accepted (D63).
        let railEmptyPill = try ctx.unwrap(pill(railEmptyFolder.id), "\(placement): rail empty folder pill")
        let railEmptyDrag = await E2EDragGesture.begin(at: center(railEmptyPill), in: window)
        if let railPlusRect = app.sidebar.dropFrames.visibleNewWorkspaceButton {
          await railEmptyDrag.move(to: fromTopLeft(railPlusRect), duration: 0.3)
          await ctx.sleep(0.15)
          ctx.expect(app.sidebar.tabDrag?.hoveredTarget != .newWorkspaceButton, "\(placement): D65 folder rejected on rail plus")
        }
        await railEmptyDrag.move(to: fromTopLeft(targetRailRect), duration: 0.3)
        try await ctx.waitUntil("\(placement): D63 docked rail tile lights for empty folder", timeout: 3) {
          app.sidebar.tabDrag?.hoveredTarget == .workspace(targetWS.id)
        }
        await railEmptyDrag.release()
        try await ctx.waitUntil("\(placement): D63 empty folder moved via docked rail tile", timeout: 4) {
          railEmptyFolder.workspace === targetWS
        }
        await ctx.sleep(0.3)

        // Page directly onto docked rail "+" creates workspace (D65).
        if let railPlusRect = app.sidebar.dropFrames.visibleNewWorkspaceButton {
          let beforeRailPlus = Set(app.library.workspaces.map(\.id))
          let railPlusPill = try ctx.unwrap(pill(railPlusPage.id), "\(placement): rail plus page pill")
          let railPlusDrag = await E2EDragGesture.begin(at: center(railPlusPill), in: window)
          await railPlusDrag.move(to: fromTopLeft(railPlusRect), duration: 0.35)
          try await ctx.waitUntil("\(placement): D65 docked rail plus lights for page", timeout: 3) {
            app.sidebar.tabDrag?.hoveredTarget == .newWorkspaceButton
          }
          await railPlusDrag.release()
          try await ctx.waitUntil("\(placement): D65 page drop on rail plus creates workspace", timeout: 4) {
            guard let ws = app.currentWorkspace, !beforeRailPlus.contains(ws.id) else { return false }
            return railPlusPage.workspace === ws
          }
          if let created = app.currentWorkspace, !beforeRailPlus.contains(created.id) {
            created.liveState.editingAttribute = nil
            createdWorkspaceIDs.append(created.id.uuidString)
          }
          app.actions.goToWorkspace(sourceWS)
          await ctx.sleep(0.4)
        }
      }
    }

    // M8 + D64: when the workspace row is wider than a short-named workspace chip (`WorkspacePickerFooter.fittingWidth`),
    // returning onto a visible pill beside the chip at the chip's height must reclaim to the strip, not stay blocked.
    s.test("sidebar at the top and bottom: workspace row wider than chip leaves pills beside the chip reclaimable",
           timeout: 90, requires: [.shellDriver, .fixtures]) { ctx in
      let (driver, window) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let row = try ctx.unwrap(app.workspaceRow, "workspace row controller")
      let start = try ctx.unwrap(app.currentWorkspace, "starting workspace")
      let content = try ctx.unwrap(window.contentView, "content")
      let priorPlacement = app.sidebarPlacement
      let priorRow = app.preferences.enableWorkspaceRow
      let (priorFloating, priorShown) = (app.layout.leftPanelFloatingEnabled, app.layout.showLeftPanel)
      ctx.onCleanup {
        row.resetAll()
        app.preferences.enableWorkspaceRow = priorRow
        app.workspaceRowSettingChanged()
        app.setLeftPanel(showing: priorShown, floating: priorFloating)
        app.sidebarPlacement = priorPlacement
        app.actions.goToWorkspace(start)
      }
      let shortWS = try await ctx.workspace(driver, "A", tree: [("p1", []), ("p2", [])],
                                            urls: [try ctx.fixture("/nav/a.html"), try ctx.fixture("/nav/b.html")])
      let ws = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == shortWS.ws }, "short-named workspace")
      // `ctx.workspace` appends a unique suffix to the name; set a 1-letter title so the chip is narrower than the row's least width.
      ws.title = "A"
      let p1 = try ctx.unwrap(ws.tabs.first, "first pill")
      let height = content.bounds.height
      @MainActor func center(_ r: CGRect) -> NSPoint { NSPoint(x: r.midX, y: r.midY) }

      app.setLeftPanel(showing: true, floating: false)
      app.preferences.enableWorkspaceRow = true
      app.workspaceRowSettingChanged()

      for placement in [SidebarPlacement.top, .bottom] {
        app.sidebarPlacement = placement
        app.actions.goToWorkspace(ws)
        // Clear any leftover chip hover (Tidy/Clear growth) from an earlier test so the short "A" chip sits at its compact width.
        app.dragController.strip?.row.resetHover()
        if let away = E2EInput.mouseEvent(.mouseMoved, at: NSPoint(x: content.bounds.midX, y: content.bounds.midY), in: window) {
          E2EInput.dispatch(away)
        }
        await ctx.sleep(0.45)
        let stripDrag = try ctx.unwrap(app.dragController.strip?.row.drag, "strip drag")
        let chipRect = try ctx.unwrap(E2EViewFrames.frame("strip.workspace", in: window), "\(placement): short chip")
        let p1Rect = try ctx.unwrap(E2EViewFrames.frame("strip.pill.\(p1.id.uuidString)", in: window), "\(placement): p1 pill")
        let drag = await E2EDragGesture.begin(at: center(p1Rect), in: window)
        await drag.move(to: center(chipRect), duration: 0.3)
        try await ctx.waitUntil("\(placement): M8 row opens wider than chip", timeout: 4) {
          row.isInteractive && app.sidebar.tabDrag?.draggingTab === p1
        }
        let chipLive = E2EViewFrames.frame("strip.workspace", in: window) ?? chipRect
        let rowWin = try ctx.unwrap(row.rowFrameInWindow, "\(placement): row frame in window")
        ctx.expect(rowWin.width >= WorkspacePickerFooter.fittingWidth - 0.5, "\(placement): Show gallery view fits beside a one-letter name",
                   "\(rowWin.width) of \(WorkspacePickerFooter.fittingWidth)")
        guard rowWin.width > chipLive.width + 2 else {
          await drag.release()
          try ctx.require(false, "\(placement): row (\(rowWin.width)) is wider than short chip (\(chipLive.width))")
          return
        }
        // Point at the chip's height, just right of chip's trailing edge, still inside rowWin's X span!
        let besideChipWin = NSPoint(x: min(chipLive.maxX + 8, rowWin.maxX - 2), y: chipLive.midY)
        let besideChipTopLeft = CGPoint(x: besideChipWin.x, y: height - besideChipWin.y)
        ctx.expect(!row.isStripWorkspaceDropTarget(atWindowTopLeft: besideChipTopLeft),
                   "\(placement): M8 pill area beside narrower chip is not claimed by wider workspace row")
        await drag.move(to: besideChipWin, duration: 0.2)
        try await ctx.waitUntil("\(placement): M8 returning beside chip reclaims to strip", timeout: 3) {
          !app.sidebar.isDragging && stripDrag.isDragging
        }
        await drag.release()
        await ctx.sleep(0.25)
      }
    }
  }
}
