#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

/// An extension controlling a page (`chrome.debugger`, `ExtensionDebuggers`): its marker, "[icon] name | Stop", on the
/// card's top edge in the title row's empty part, at the page's top left with no room there, and in a mini-window, and its
/// icon at the page's sidebar row; Stop ends it and holds the extension off, the marker turning to "Stopped | Resume";
/// its Extensions tile says what it controls and its menu stops and resumes it, only for an extension that can control
/// pages. Window captures (`extension-marker*.png`, `extension-tile*.png`) are kept for review.
extension UISuites {
  func addExtensionMarkerTests(_ s: E2ESuite) {
    s.test("extension marker: shows on the card's edge, at the page's top left with no room, and in a mini-window",
           timeout: 90, requires: [.shellDriver, .fixtures, .realEngine, .captures]) { [self] ctx in
      let (d, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let debuggers = ExtensionDebuggers.shared
      let ws = await d.e2eCreateWorkspace(title: "Extension marker")
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: ws) }
      await d.e2eSelectWorkspace(id: ws)
      let pageID = await d.e2eCreateTab(url: try ctx.fixture("/nav/a.html"), workspaceID: ws, parentID: nil, select: true)
      let tabID = try ctx.unwrap(UUID(uuidString: pageID), "the page")
      try await ctx.waitUntil("the page's browser", timeout: 10) { d.e2eBrowser(tabID: pageID) != nil }
      let browser = try ctx.unwrap(d.e2eBrowser(tabID: pageID), "the page's browser").id

      // A session as the engine reports one (any engine: Stop on a session the engine doesn't know just ends it here), from
      // an installed extension: one not in Chrome's installed list loses its stop whenever the list reloads.
      let model = try ctx.unwrap(app.extensions?.model, "extensions model")
      let extensionID = try await ctx.engine.extensions.loadUnpacked(at: try ctx.checkoutFile("Tests/Fixtures/extension/debugger"))
      ctx.onCleanup { _ = try? await ctx.engine.extensions.uninstall(extensionID) }
      await ctx.engine.extensions.refresh()
      try await ctx.waitUntil("Dew lists the fixture", timeout: 10) { model.info(extensionID) != nil }
      let session = ExtensionDebuggerSession(id: 900_001, extensionID: extensionID, name: "Dew E2E Controller", browser: browser,
                                             targetKind: "page")
      ctx.onCleanup {
        debuggers.detached(session.id)
        debuggers.resume(extensionID)
      }
      ctx.expect(debuggers.attached(session), "the session goes ahead")
      ctx.expectEqual(debuggers.marks(on: tabID).map(\.name), ["Dew E2E Controller"], "the page has its mark")

      let edgeID = "extension.marker.edge.\(pageID).\(extensionID)"
      let pageMarkerID = "extension.marker.page.\(pageID).\(extensionID)"
      try await ctx.waitUntil("the marker shows on the card's edge", timeout: 5) { E2EViewFrames.frame(edgeID, in: w) != nil }
      try await ctx.waitUntil("the page's sidebar row shows the extension's icon", timeout: 5) {
        E2EViewFrames.frame("tabRow.extension.\(pageID).\(extensionID)", in: w) != nil
      }
      await ctx.sleep(0.2)
      let saved = app.colorScheme
      ctx.onCleanup { app.colorScheme = saved }
      app.colorScheme = .light
      await ctx.sleep(0.15)
      _ = ctx.capture(w, "extension-marker.png")
      app.colorScheme = .dark
      await ctx.sleep(0.15)
      _ = ctx.capture(w, "extension-marker-dark.png")
      app.colorScheme = .light
      let edge = try ctx.unwrap(E2EViewFrames.frame(edgeID, in: w), "the edge marker")
      if let title = E2EViewFrames.frame("topbar.title.\(pageID)", in: w) {
        ctx.expect(!edge.intersects(title) && edge.maxX <= title.minX, "left of the title, clear of it", "marker \(edge) title \(title)")
        ctx.expect(edge.midY > title.midY, "on the card's top edge, above the title", "marker \(edge) title \(title)")
      }
      ctx.expect(E2EViewFrames.frame(pageMarkerID, in: w) == nil, "not also on the page")
      let label = NSApp.windows.lazy.compactMap { ExtensionMarkerLookup.label(edgeID, in: $0) }.first
      ctx.expectEqual(label?.accessibilityLabel(), "Dew E2E Controller extension controls this page", "VoiceOver names the extension")

      // A narrow window: the icon and Stop on the edge, or with no room there, at the page's top left.
      let wide = w.frame
      ctx.onCleanup { w.setFrame(wide, display: true) }
      w.setFrame(NSRect(x: wide.minX, y: wide.minY, width: 620, height: wide.height), display: true)
      try await ctx.waitUntil("the marker in a narrow window", timeout: 5) {
        E2EViewFrames.frame(edgeID, in: w) != nil || E2EViewFrames.frame(pageMarkerID, in: w) != nil
      }
      await ctx.sleep(0.2)
      _ = ctx.capture(w, "extension-marker-narrow.png")
      ctx.log("narrow: edge \(String(describing: E2EViewFrames.frame(edgeID, in: w))) page \(String(describing: E2EViewFrames.frame(pageMarkerID, in: w)))")
      w.setFrame(wide, display: true)

      // A mini-window: on its page's top edge, as on a page card (its header leaves the room above the page).
      await d.e2eOpenMiniWindow(tabID: pageID)
      try await ctx.waitUntil("the mini-window", timeout: 8) { d.e2eMiniWindow(tabID: pageID) != nil }
      let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: pageID), "the mini-window")
      try await ctx.waitUntil("the marker in the mini-window", timeout: 5) { E2EViewFrames.frame(edgeID, in: mini) != nil }
      expectOnPageEdge(ctx, try ctx.unwrap(E2EViewFrames.frame(edgeID, in: mini), "the mini-window's marker"),
                       pageTop: try pageTop(ctx, d.e2eBrowser(tabID: pageID)?.view, in: mini), in: mini, "in the mini-window")
      await ctx.sleep(0.2)
      _ = ctx.capture(mini, "extension-marker-mini.png")
      app.colorScheme = .dark
      await ctx.sleep(0.15)
      _ = ctx.capture(mini, "extension-marker-mini-dark.png")
      app.colorScheme = .light

      // Stop, from the marker: the session ends and the extension is held off; the marker says so and offers Resume, and
      // its next attach is refused.
      let stop = try ctx.unwrap(E2EViewFrames.frame("extension.marker.stop.\(pageID).\(extensionID)", in: mini), "Stop")
      await E2EInput.click(at: NSPoint(x: stop.midX, y: stop.midY), in: mini)
      let resumeID = "extension.marker.resume.\(pageID).\(extensionID)"
      try await ctx.waitUntil("the marker turns to Stopped | Resume", timeout: 5) {
        debuggers.marks(on: tabID).map(\.stopped) == [true] && E2EViewFrames.frame(resumeID, in: mini) != nil
      }
      ctx.expect(debuggers.isHeld(extensionID), "the extension is held off")
      try await ctx.waitUntil("the sidebar row's icon goes", timeout: 5) {
        E2EViewFrames.frame("tabRow.extension.\(pageID).\(extensionID)", in: w) == nil
      }
      let stoppedLabel = ExtensionMarkerLookup.label(edgeID, in: mini)
      ctx.expectEqual(stoppedLabel?.accessibilityLabel(), "Dew E2E Controller extension is stopped on this page", "VoiceOver says it's stopped")
      await ctx.sleep(0.2)
      _ = ctx.capture(mini, "extension-marker-stopped-mini.png")
      app.colorScheme = .dark
      await ctx.sleep(0.15)
      _ = ctx.capture(mini, "extension-marker-stopped-mini-dark.png")
      app.colorScheme = .light
      let again = ExtensionDebuggerSession(id: 900_002, extensionID: extensionID, name: "Dew E2E Controller", browser: browser,
                                           targetKind: "page")
      ctx.expect(!debuggers.attached(again), "its next attach is refused")
      ctx.expectEqual(debuggers.marks(on: tabID).map(\.stopped), [true], "still one stopped marker")

      // Resume, from the marker: the hold ends and the marker goes; its next attach goes ahead.
      let resume = try ctx.unwrap(E2EViewFrames.frame(resumeID, in: mini), "Resume")
      await E2EInput.click(at: NSPoint(x: resume.midX, y: resume.midY), in: mini)
      try await ctx.waitUntil("resumed: the marker goes", timeout: 5) {
        !debuggers.isHeld(extensionID) && debuggers.marks(on: tabID).isEmpty && E2EViewFrames.frame(edgeID, in: mini) == nil
      }
      ctx.expect(debuggers.attached(again), "resumed: it attaches again")
      debuggers.detached(again.id)
      mini.close()
    }

    s.test("extension marker: a real extension's chrome.debugger session shows, Stop ends it and its retry is refused, its tile stops and resumes it",
           timeout: 120, requires: [.shellDriver, .fixtures, .realEngine, .captures]) { [self] ctx in
      let (d, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let debuggers = ExtensionDebuggers.shared
      guard debuggers.reported else { try ctx.skip("engine without patch 0075: chrome.debugger sessions aren't reported") }
      let model = try ctx.unwrap(app.extensions?.model, "extensions model")
      let id = try await ctx.engine.extensions.loadUnpacked(at: try ctx.checkoutFile("Tests/Fixtures/extension/debugger"))
      ctx.onCleanup {
        debuggers.resume(id)
        _ = try? await ctx.engine.extensions.uninstall(id)
      }
      await ctx.engine.extensions.refresh()
      try await ctx.waitUntil("Dew lists the fixture", timeout: 10) { model.info(id) != nil }
      let ws = await d.e2eCreateWorkspace(title: "Extension debugger")
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: ws) }
      await d.e2eSelectWorkspace(id: ws)
      let target = try ctx.fixture("/nav/a.html?debugger-target")
      let pageID = await d.e2eCreateTab(url: target, workspaceID: ws, parentID: nil, select: true)
      let tabID = try ctx.unwrap(UUID(uuidString: pageID), "the page")
      let edgeID = "extension.marker.edge.\(pageID).\(id)"
      try await ctx.waitUntil("the extension's marker shows", timeout: 10) {
        debuggers.marks(on: tabID).map(\.extensionID) == [id] && E2EViewFrames.frame(edgeID, in: w) != nil
      }
      ctx.expectEqual(debuggers.marks(on: tabID).first?.name, "Dew E2E Debugger", "named as its manifest names it")
      ctx.expect(model.info(id).map(ExtensionDebuggers.canDebug) == true, "it has the debugger permission")
      try await ctx.waitUntil("the page's sidebar row shows its icon", timeout: 5) {
        E2EViewFrames.frame("tabRow.extension.\(pageID).\(id)", in: w) != nil
      }
      await ctx.sleep(0.2)
      _ = ctx.capture(w, "extension-marker-real.png")

      // Its Extensions tile: "Controls a page", and Stop in its menu.
      let saved = app.colorScheme
      ctx.onCleanup { app.colorScheme = saved }
      let (menu, _) = try await extensionTileMenu(ctx, app, name: "Dew E2E Debugger")
      ctx.expect(menu.items.contains { $0.title == "Stop controlling pages" }, "its menu stops it", "\(menu.items.map(\.title))")
      ctx.expect(!menu.items.contains { $0.title == "Resume controlling pages" }, "no Resume while it controls a page")
      ctx.expectEqual(ExtensionDebuggers.shared.status(of: id), .controls(pages: 1), "it controls one page")
      try await ctx.waitUntil("the tile says it controls a page", timeout: 5) {
        E2EViewFrames.frame("extension.tile.controlling.\(id)", in: w) != nil
      }
      ctx.expectEqual(ExtensionManagerTile.controllingText(try ctx.unwrap(model.info(id), "its info")), "Controls a page", "its status line")
      await ctx.sleep(0.2)
      app.colorScheme = .light
      await ctx.sleep(0.15)
      _ = ctx.capture(w, "extension-tile-controls.png")
      app.colorScheme = .dark
      await ctx.sleep(0.15)
      _ = ctx.capture(w, "extension-tile-controls-dark.png")
      app.colorScheme = .light

      let stop = try ctx.unwrap(E2EViewFrames.frame("extension.marker.stop.\(pageID).\(id)", in: w), "Stop")
      await E2EInput.click(at: NSPoint(x: stop.midX, y: stop.midY), in: w)
      let resumeID = "extension.marker.resume.\(pageID).\(id)"
      try await ctx.waitUntil("the marker turns to Stopped | Resume", timeout: 5) {
        debuggers.marks(on: tabID).map(\.stopped) == [true] && debuggers.sessions.values.allSatisfy { $0.extensionID != id }
          && E2EViewFrames.frame(resumeID, in: w) != nil
      }
      try await ctx.waitUntil("the sidebar row's icon goes", timeout: 5) {
        E2EViewFrames.frame("tabRow.extension.\(pageID).\(id)", in: w) == nil
      }
      // The extension heard Chrome's cancel and tried again: refused, so the marker stays stopped.
      let handle = try ctx.unwrap(d.e2eBrowser(tabID: pageID), "the page's browser")
      var hash = ""
      try await ctx.waitUntil("the extension's retry was answered", timeout: 5) {
        hash = handle.state.url?.fragment ?? ""
        return hash.contains("retry=")
      }
      ctx.expect(hash.contains("detached=canceled_by_user"), "it heard the person's cancel", hash)
      ctx.expect(!hash.contains("retry=ok"), "its retry was refused", hash)
      await ctx.sleep(0.35)
      ctx.expectEqual(debuggers.marks(on: tabID).map(\.stopped), [true], "only the stopped marker while it's held")
      _ = ctx.capture(w, "extension-marker-stopped.png")
      app.colorScheme = .dark
      await ctx.sleep(0.15)
      _ = ctx.capture(w, "extension-marker-stopped-dark.png")
      app.colorScheme = .light

      // Its tile: "Stopped", and Resume in its menu.
      let (stoppedMenu, _) = try await extensionTileMenu(ctx, app, name: "Dew E2E Debugger")
      ctx.expect(stoppedMenu.items.contains { $0.title == "Resume controlling pages" }, "its menu resumes it", "\(stoppedMenu.items.map(\.title))")
      ctx.expect(!stoppedMenu.items.contains { $0.title == "Stop controlling pages" }, "no Stop while it's stopped")
      ctx.expectEqual(ExtensionManagerTile.controllingText(try ctx.unwrap(model.info(id), "its info")), "Stopped", "its status line")
      await ctx.sleep(0.2)
      _ = ctx.capture(w, "extension-tile-stopped.png")
      app.colorScheme = .dark
      await ctx.sleep(0.15)
      _ = ctx.capture(w, "extension-tile-stopped-dark.png")
      app.colorScheme = .light

      // An extension that can't control pages: no status line and no Stop or Resume, whatever Dew is told about it.
      let plainFolder = FileManager.default.temporaryDirectory.appendingPathComponent("dew-e2e-plain-\(UUID().uuidString)", isDirectory: true)
      try FileManager.default.createDirectory(at: plainFolder, withIntermediateDirectories: true)
      try Data(#"{"manifest_version": 3, "name": "Dew E2E Plain", "version": "1.0"}"#.utf8).write(to: plainFolder.appendingPathComponent("manifest.json"))
      let plain = try await ctx.engine.extensions.loadUnpacked(at: plainFolder)
      ctx.onCleanup {
        debuggers.resume(plain)
        _ = try? await ctx.engine.extensions.uninstall(plain)
        try? FileManager.default.removeItem(at: plainFolder)
      }
      await ctx.engine.extensions.refresh()
      try await ctx.waitUntil("Dew lists the plain one", timeout: 10) { model.info(plain) != nil }
      let plainInfo = try ctx.unwrap(model.info(plain), "the plain one's info")
      ctx.expect(!ExtensionDebuggers.canDebug(plainInfo), "no debugger permission")
      ctx.expect(debuggers.attached(ExtensionDebuggerSession(id: 900_101, extensionID: plain, name: "Dew E2E Plain", browser: handle.id,
                                                             targetKind: "page")), "a session told for it")
      debuggers.stop(plain)
      ctx.expect(ExtensionManagerTile.controllingText(plainInfo) == nil, "its tile has no status line")
      let (plainMenu, _) = try await extensionTileMenu(ctx, app, name: "Dew E2E Plain")
      ctx.expect(!plainMenu.items.contains { $0.title.contains("controlling pages") }, "its menu has no Stop or Resume",
                 "\(plainMenu.items.map(\.title))")
      ctx.expect(E2EViewFrames.frame("extension.tile.controlling.\(plain)", in: w) == nil, "no status line drawn")
      debuggers.resume(plain)

      // Resume, from the marker: the hold ends and the marker goes; its next attach shows again.
      let resume = try ctx.unwrap(E2EViewFrames.frame(resumeID, in: w), "Resume")
      await E2EInput.click(at: NSPoint(x: resume.midX, y: resume.midY), in: w)
      try await ctx.waitUntil("resumed: the marker goes", timeout: 5) { !debuggers.isHeld(id) && debuggers.marks(on: tabID).isEmpty }
      handle.load(target)
      try await ctx.waitUntil("resumed: its next attach shows again", timeout: 10) { debuggers.marks(on: tabID).map(\.extensionID) == [id] }
      await d.e2eCloseTab(id: pageID)
      try await ctx.waitUntil("the page closed: its session went", timeout: 5) { debuggers.sessions.values.allSatisfy { $0.extensionID != id } }
    }

    // Details: Chromium's own page for the extension, from its tile (also while it's disabled) and its pinned icon, on
    // Personal; on another profile, that profile's page for it once it's on there, and no Details before, with no copy
    // there; in neither menu in a private workspace, where Chromium won't open that page.
    s.test("extension menus: Details opens the extension's page from its tile and its pinned icon, and isn't there where it has none",
           timeout: 180, requires: [.shellDriver, .fixtures, .realEngine]) { [self] ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let system = try ctx.unwrap(app.extensions, "extensions")
      let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dew-e2e-details-\(UUID().uuidString)", isDirectory: true)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      try Data(#"{"manifest_version": 3, "name": "Dew E2E Details", "version": "1.0", "action": {}}"#.utf8)
        .write(to: folder.appendingPathComponent("manifest.json"))
      let id = try await ctx.engine.extensions.loadUnpacked(at: folder)
      ctx.onCleanup {
        _ = try? await ctx.engine.extensions.uninstall(id)
        try? FileManager.default.removeItem(at: folder)
      }
      await ctx.engine.extensions.refresh()
      try await ctx.waitUntil("Dew lists the fixture", timeout: 10) { system.model.info(id) != nil }
      system.model.dismissNewExtension()
      let from = try ctx.unwrap(app.currentWorkspace, "current workspace")
      let ws = await d.e2eCreateWorkspace(title: "Extension details")
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: ws) }
      await d.e2eSelectWorkspace(id: ws)
      _ = await d.e2eCreateTab(url: try ctx.fixture("/nav/a.html"), workspaceID: ws, parentID: nil, select: true)
      let workspace = try ctx.unwrap(app.currentWorkspace, "the workspace")
      let address = "dew://extensions/?id=\(id)"

      @MainActor func titles(_ menu: NSMenu) -> [String] { menu.items.map { $0.isSeparatorItem ? "-" : $0.title } }
      @MainActor func tileMenu() async throws -> NSMenu { try await extensionTileMenu(ctx, app, name: "Dew E2E Details").menu }
      @MainActor func iconMenu() async throws -> NSMenu {
        let event = try ctx.unwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                      windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1), "a right-click")
        @MainActor func find(_ view: NSView) -> NSMenu? {
          if view is ExtensionIconButton, !view.isHiddenOrHasHiddenAncestor, let menu = view.menu(for: event),
             menu.items.first?.title == "Dew E2E Details" { return menu }
          for sub in view.subviews { if let found = find(sub) { return found } }
          return nil
        }
        var menu: NSMenu?
        try await ctx.waitUntil("its icon in the top bar", timeout: 10) {
          menu = w.contentView.flatMap(find)
          return menu != nil
        }
        return try ctx.unwrap(menu, "the icon's menu")
      }
      /// Picks Details: Chromium's page for the extension opens in `workspace`, in its profile. Closed again.
      @MainActor func opensDetails(_ what: String, _ menu: NSMenu, in workspace: Workspace) async throws {
        menu.performActionForItem(at: try ctx.unwrap(menu.items.firstIndex { $0.title == "Details" }, "\(what): Details"))
        try await ctx.waitUntil("\(what): its page", timeout: 10) { app.displayedPrimaryTab?.url?.absoluteString == address }
        let tab = try ctx.unwrap(app.displayedPrimaryTab, "\(what): the page")
        ctx.expect(workspace.tabs.contains { $0 === tab }, "\(what): in this workspace")
        var browser: (any BrowserHandle)?
        try await ctx.waitUntil("\(what): its browser", timeout: 10) {
          browser = d.e2eBrowser(tabID: tab.id.uuidString)
          return browser != nil
        }
        ctx.expect(browser?.profile == workspace.persistentProfile, "\(what): in the workspace's profile", "\(String(describing: browser?.profile))")
        let shows = try await ctx.waitForJS(try ctx.unwrap(browser, "browser"), """
          (() => { const m = document.querySelector('extensions-manager'); const v = m && m.shadowRoot && m.shadowRoot.querySelector('extensions-detail-view');
                   return !!(v && v.shadowRoot && v.shadowRoot.textContent.includes('Dew E2E Details')); })()
          """, timeout: 10)
        ctx.log("\(what): Chromium's details for it: \(shows)")
        app.actions.removeTab(tab, canUndo: false)
      }

      let tile = try await tileMenu()
      ctx.expectEqual(Array(titles(tile).prefix(3)), ["Options", "Details", "-"], "its tile: Details under Options")
      try await opensDetails("its tile", tile, in: workspace)

      system.model.setPinned(id, in: workspace.id, pinned: true)
      let icon = try await iconMenu()
      ctx.expectEqual(Array(titles(icon).suffix(3)), ["-", "Details", "Manage extensions"], "its icon: Details above Manage extensions")
      try await opensDetails("its icon", icon, in: workspace)

      system.disable(id)
      try await ctx.waitUntil("disabled", timeout: 10) { system.model.scope(of: id, in: workspace.id) == .disabled }
      var disabled = try await tileMenu()
      // The panel moves the tile to its disabled ones a moment later.
      try await ctx.waitUntil("its disabled tile", timeout: 5) {
        disabled = try await tileMenu()
        return !titles(disabled).contains("Options")
      }
      ctx.expectEqual(Array(titles(disabled).prefix(2)), ["Details", "-"], "its tile while disabled: Details, without Options")
      try await opensDetails("its tile while disabled", disabled, in: workspace)

      // Another profile, where it has never been on: no copy of it there.
      let profile = app.actions.createProfile(name: "E2E Details \(Int.random(in: 1000...9999))")
      ctx.onCleanup { app.actions.deleteProfile(profile.id) }
      let ownID = await d.e2eCreateWorkspace(title: "Extension details, own profile")
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: ownID) }
      let own = try ctx.unwrap(UUID(uuidString: ownID).flatMap { app.library.workspace(withID: $0) }, "the own-profile workspace")
      app.actions.setProfile(profile.id, for: own)
      await d.e2eSelectWorkspace(id: ownID)
      _ = await d.e2eCreateTab(url: try ctx.fixture("/nav/a.html"), workspaceID: ownID, parentID: nil, select: true)
      @MainActor func hasCopy() async -> Bool? {
        await DewEngineBootstrap.isolatedProfileExtensions(app.engine, profileID: profile.id.uuidString)?.contains { $0.id == id }
      }
      var copy: Bool?
      try await ctx.waitUntil("the profile lists its extensions", timeout: 30, poll: 0.5) {
        copy = await hasCopy()
        return copy != nil
      }
      ctx.expect(copy == false, "never on in another profile: no copy there")
      let absent = titles(try await tileMenu())
      ctx.expect(!absent.contains("Details") && absent.first != "-", "never on in another profile: no Details", "\(absent)")

      system.model.enableInWorkspace(id, workspace: own.id)
      try await ctx.waitUntil("its copy in the profile", timeout: 30, poll: 0.5) { await hasCopy() == true }
      var there = try await tileMenu()
      // The panel moves the tile to its active ones a moment later.
      try await ctx.waitUntil("its tile, on there", timeout: 5) {
        there = try await tileMenu()
        return titles(there).contains("Options")
      }
      ctx.expectEqual(Array(titles(there).prefix(3)), ["Options", "Details", "-"], "on in another profile: Details")
      try await opensDetails("its tile in another profile", there, in: own)

      system.model.move(id, to: .global, from: own.id)
      await system.model.syncChromeEnabledState(for: own.id)

      let incognito = app.actions.createPrivateWorkspace()
      ctx.onCleanup {
        app.actions.goToWorkspace(from)
        for t in incognito.tabs { app.actions.removeTab(t, canUndo: false) }
      }
      _ = try ctx.unwrap(app.actions.createTab(in: incognito, url: try ctx.fixture("/nav/a.html"), switchToTab: true), "a private page")
      try await ctx.waitUntil("the private workspace", timeout: 5) { app.currentWorkspace === incognito }
      system.model.setPinned(id, in: incognito.id, pinned: true)
      let privateTile = titles(try await tileMenu())
      ctx.expect(!privateTile.contains("Details") && Array(privateTile.prefix(2)) == ["Options", "-"], "in a private workspace: not in its tile's menu",
                 "\(privateTile)")
      let privateIcon = titles(try await iconMenu())
      ctx.expect(!privateIcon.contains("Details") && privateIcon.last == "Manage extensions", "in a private workspace: not in its icon's menu",
                 "\(privateIcon)")
    }

    s.test("extension marker: a page an extension opens and attaches to at once gets its marker once Dew has the page",
           timeout: 90, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let debuggers = ExtensionDebuggers.shared
      guard debuggers.reported else { try ctx.skip("engine without patch 0075: chrome.debugger sessions aren't reported") }
      let model = try ctx.unwrap(app.extensions?.model, "extensions model")
      let id = try await ctx.engine.extensions.loadUnpacked(at: try ctx.checkoutFile("Tests/Fixtures/extension/debugger"))
      ctx.onCleanup {
        debuggers.resume(id)
        _ = try? await ctx.engine.extensions.uninstall(id)
      }
      await ctx.engine.extensions.refresh()
      try await ctx.waitUntil("Dew lists the fixture", timeout: 10) { model.info(id) != nil }
      let ws = await d.e2eCreateWorkspace(title: "Extension opens a page")
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: ws) }
      await d.e2eSelectWorkspace(id: ws)
      // The extension opens `nav/b.html?opened-by-extension` (`chrome.tabs.create`) and attaches in the create callback:
      // Chrome's page, which reaches Dew only once Chrome's window is known. Dew holds it here (as it holds a page Chrome
      // makes during the tour), so the attach comes well before Dew has the page.
      let runtime = app.runtime
      let fate = runtime.fateOfChromeMadeTab
      ctx.onCleanup {
        runtime.fateOfChromeMadeTab = fate
        runtime.closeHeldChromeMadeTabs { _ in true }
      }
      runtime.fateOfChromeMadeTab = { _, _ in .hold }
      let creatorID = await d.e2eCreateTab(url: try ctx.fixture("/nav/a.html?debugger-create"), workspaceID: ws, parentID: nil, select: true)
      try await ctx.waitUntil("the creating page's browser", timeout: 10) { d.e2eBrowser(tabID: creatorID) != nil }
      let creator = try ctx.unwrap(d.e2eBrowser(tabID: creatorID), "the creating page's browser")
      var hash = ""
      try await ctx.waitUntil("the extension opened a page and attached", timeout: 10) {
        hash = creator.state.url?.fragment ?? ""
        return hash.contains("created=")
      }
      ctx.expect(hash.contains("created=ok"), "it attached to the page it opened", hash)
      try await ctx.waitUntil("Dew holds the page", timeout: 5) { !runtime.heldChromeMadeTabs.isEmpty }
      await ctx.sleep(0.35)
      let early = debuggers.sessions.values.filter { $0.extensionID == id }
      ctx.expect(early.count == 1 && early.first?.tabID == nil, "while held: one session, with no page yet",
                 "\(early.map { "\($0.id) browser \(String(describing: $0.browser)) tab \($0.tabID != nil)" })")
      runtime.fateOfChromeMadeTab = fate
      ctx.expectEqual(runtime.releaseHeldChromeMadeTabs(), 1, "the held page is let go behind")

      // Its session finds that page once Dew registers its browser, however late, and the page gets the marker.
      var created: UUID?
      try await ctx.waitUntil("the session is on the page it opened", timeout: 10) {
        created = debuggers.sessions.values.first { session in
          guard session.extensionID == id, let tab = session.tabID else { return false }
          return d.e2eBrowser(tabID: tab.uuidString)?.state.url?.query?.contains("opened-by-extension") == true
        }?.tabID
        return created != nil
      }
      let page = try ctx.unwrap(created, "the page it opened")
      ctx.onCleanup { await d.e2eCloseTab(id: page.uuidString) }
      ctx.expectEqual(debuggers.marks(on: page).map(\.extensionID), [id], "that page has its mark")
      ctx.expectEqual(debuggers.status(of: id), .controls(pages: 1), "its tile counts the page")
      // Chrome's page may land in another workspace or window than the one it came from: shown, it has the marker
      // wherever it is.
      let made = app.library.tab(withID: page)
      ctx.log("the page it opened: workspace \(made?.workspace?.id == UUID(uuidString: ws) ? "the creating page's" : made?.workspace == nil ? "none" : "another"), "
              + "side \(made?.displayInSideView == true)")
      await d.e2eSelectTab(id: page.uuidString)
      let markerIDs = ["extension.marker.edge.\(page.uuidString).\(id)", "extension.marker.page.\(page.uuidString).\(id)"]
      var shownIn: NSWindow?
      let shows = await ctx.poll(timeout: 5, interval: 0.1) {
        shownIn = NSApp.windows.first { window in markerIDs.contains { E2EViewFrames.frame($0, in: window) != nil } }
        return shownIn != nil
      }
      if !shows {
        ctx.log("no marker: displayed \(app.displayedPrimaryTab?.id == page ? "that page" : app.displayedPrimaryTab?.id == UUID(uuidString: creatorID) ? "the creating page" : "another"), "
                + "marks \(debuggers.marks(on: page)), row icon \(E2EViewFrames.frame("tabRow.extension.\(page.uuidString).\(id)", in: w) != nil), "
                + "title \(E2EViewFrames.frame("topbar.title.\(page.uuidString)", in: w).map { "\($0)" } ?? "none"), "
                + "browser \(d.e2eBrowser(tabID: page.uuidString) != nil)")
        // Fixture pages only (`nav/*.html`): where each is, for the failure.
        let shownTab = app.displayedPrimaryTab
        ctx.log("displayed: \(shownTab?.url?.lastPathComponent ?? "none")?\(shownTab?.url?.query ?? "") in \(shownTab?.workspace?.id == UUID(uuidString: ws) ? "the test workspace" : "another"); "
                + "the page it opened: \(made?.url?.lastPathComponent ?? "none") parent \(made?.parent?.id == UUID(uuidString: creatorID) ? "the creating page" : made?.parent == nil ? "none" : "another"), "
                + "pinned \(made?.pinned == true)")
        _ = ctx.capture(w, "at-once-no-marker.png")
      }
      try ctx.require(shows, "the marker shows on that page")
      ctx.log("marker in \(shownIn === w ? "the main window" : String(describing: shownIn.map { type(of: $0) }))")
      // Stop from there ends it.
      debuggers.stop(id)
      try await ctx.waitUntil("Stop ends it", timeout: 5) { debuggers.sessions.values.allSatisfy { $0.extensionID != id } }
      ctx.expectEqual(debuggers.marks(on: page).map(\.stopped), [true], "the page shows it stopped")
    }

    // Captures at 2x on the host's Retina screen when the run asks for it (`DEW_E2E_PIXEL_2X=1`), in light mode.
    s.test("extension marker: a Peek's and a pop-up's page, which no tab has, show it on the card's top edge as a mini-window's page does; Stop and Resume work there",
           timeout: 150, requires: [.shellDriver, .fixtures, .realEngine, .captures]) { [self] ctx in
      let (d, w) = try await ctx.shell()
      try await PixelScreen.moveToTwoX(w, ctx)
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let debuggers = ExtensionDebuggers.shared
      guard debuggers.reported else { try ctx.skip("engine without patch 0075: chrome.debugger sessions aren't reported") }
      let model = try ctx.unwrap(app.extensions?.model, "extensions model")
      let id = try await ctx.engine.extensions.loadUnpacked(at: try ctx.checkoutFile("Tests/Fixtures/extension/debugger"))
      ctx.onCleanup {
        debuggers.resume(id)
        _ = try? await ctx.engine.extensions.uninstall(id)
      }
      await ctx.engine.extensions.refresh()
      try await ctx.waitUntil("Dew lists the fixture", timeout: 10) { model.info(id) != nil }
      let info = try ctx.unwrap(model.info(id), "the fixture's info")
      let scheme = app.colorScheme
      let pinnedOn = app.preferences.peekPinnedPageLinks
      let t = try await ctx.workspace(d, "Extension marker in a Peek", tree: [("page", [])])
      let pageID = t["page"]
      let tab = try ctx.unwrap(UUID(uuidString: pageID).flatMap { app.library.tab(withID: $0) }, "the page")
      @MainActor func closeCards() {
        if case .popup(let handle, _)? = app.cards.top { app.runtime.closePopup(handle); app.cards.topList.dismissPopup(browserID: handle.id) }
        if let list = PageCards.existingPresenter(for: tab.id), case .popup(let handle, _)? = list.current {
          app.runtime.closePopup(handle)
          list.dismissPopup(browserID: handle.id)
        }
      }
      ctx.onCleanup {
        closeCards()
        app.colorScheme = scheme
        app.preferences.peekPinnedPageLinks = pinnedOn
        tab.pinned = false
        await d.e2eDeleteWorkspace(id: t.ws)
      }
      app.colorScheme = .light
      try await ctx.clickRow(d, w, pageID)
      let b = try await ctx.readyBrowser(d, w, pageID, fixtureReady: false)
      try await ctx.loadFixture(b, "/nav/a.html")
      // A locked page's target=_blank link shows in a Peek.
      tab.pinned = true
      tab.pinnedURL = tab.url
      app.preferences.peekPinnedPageLinks = true
      _ = try await ctx.js(b, """
        (() => { const a = document.createElement('a'); a.id = 'peek-target'; a.target = '_blank'; a.textContent = 'Peek';
          a.href = new URL('/nav/b.html?debugger-target&in=peek', location.href).href;
          a.style.cssText = 'display:block;font-size:28px;padding:16px'; document.body.prepend(a); return true; })()
        """)

      /// The marker on `handle`'s page (no tab has it), once the fixture has attached there.
      @MainActor func attachedMarker(_ handle: any BrowserHandle, in window: NSWindow, _ what: String) async throws -> NSRect {
        try await ctx.waitUntil("\(what): the extension attached", timeout: 15) { handle.state.url?.fragment?.contains("attached=ok") == true }
        let sessions = debuggers.sessions.values.filter { $0.extensionID == id }
        ctx.expect(sessions.contains { $0.browser == handle.id && $0.tabID == nil }, "\(what): its session is on that page, which no tab has",
                   "\(sessions.map { "\($0.id) browser \(String(describing: $0.browser)) tab \($0.tabID != nil)" }) page \(handle.id)")
        let edgeID = "extension.marker.edge.popup-\(handle.id).\(id)", pageID = "extension.marker.page.popup-\(handle.id).\(id)"
        try await ctx.waitUntil("\(what): the marker shows", timeout: 5) {
          E2EViewFrames.frame(edgeID, in: window) != nil || E2EViewFrames.frame(pageID, in: window) != nil
        }
        ctx.expectEqual(ExtensionManagerTile.controllingText(info), "Controls a page", "\(what): its tile counts that page")
        let top = try pageTop(ctx, handle.view, in: window)
        // The window's title-bar strip (its drag and resize area): no room on the edge inside it.
        let stripEnd = window.contentLayoutRect.maxY
        if let marker = E2EViewFrames.frame(edgeID, in: window) {
          expectOnPageEdge(ctx, marker, pageTop: top, in: window, what)
          ctx.log("\(what): on the edge (page top \(top), the title-bar strip ends at \(stripEnd))")
          return marker
        }
        let marker = try ctx.unwrap(E2EViewFrames.frame(pageID, in: window), "\(what): the marker")
        ctx.log("\(what): at the page's top left (page top \(top), the title-bar strip ends at \(stripEnd))")
        ctx.expect(top + PageMarkerEdge.height / 2 > stripEnd, "\(what): over the page only when the edge is in the title-bar strip",
                   "page top \(top) strip ends \(stripEnd)")
        ctx.expect(marker.maxY <= min(top, stripEnd), "\(what): over the page, below the title-bar strip", "marker \(marker) strip ends \(stripEnd)")
        return marker
      }
      /// Stop from the marker: "Stopped | Resume" there, and its try again refused; Resume from there clears it.
      @MainActor func stopAndResume(_ handle: any BrowserHandle, in window: NSWindow, _ what: String, capture: String) async throws {
        let stop = try ctx.unwrap(E2EViewFrames.frame("extension.marker.stop.popup-\(handle.id).\(id)", in: window), "\(what): Stop")
        await E2EInput.click(at: NSPoint(x: stop.midX, y: stop.midY), in: window)
        let resumeID = "extension.marker.resume.popup-\(handle.id).\(id)"
        try await ctx.waitUntil("\(what): Stopped | Resume", timeout: 5) {
          debuggers.marks(onBrowser: handle.id).map(\.stopped) == [true] && E2EViewFrames.frame(resumeID, in: window) != nil
        }
        try await ctx.waitUntil("\(what): its try again is refused", timeout: 8) { handle.state.url?.fragment?.contains("retry=") == true }
        ctx.expect(handle.state.url?.fragment?.contains("retry=ok") != true, "\(what): the retry didn't attach", handle.state.url?.fragment ?? "")
        ctx.expectEqual(debuggers.marks(onBrowser: handle.id).map(\.stopped), [true], "\(what): still one stopped marker")
        ctx.expectEqual(ExtensionManagerTile.controllingText(info), "Stopped", "\(what): its tile says Stopped")
        await ctx.sleep(0.2)
        _ = ctx.capture(window, capture)
        let resume = try ctx.unwrap(E2EViewFrames.frame(resumeID, in: window), "\(what): Resume")
        await E2EInput.click(at: NSPoint(x: resume.midX, y: resume.midY), in: window)
        try await ctx.waitUntil("\(what): resumed, the marker goes", timeout: 5) {
          !debuggers.isHeld(id) && debuggers.marks(onBrowser: handle.id).isEmpty && E2EViewFrames.frame(resumeID, in: window) == nil
        }
      }

      // 1. A Peek.
      await E2EInput.click(at: try await ctx.windowPoint(for: "#peek-target", handle: b), in: w)
      try await ctx.waitUntil("the Peek shows", timeout: 8) {
        if case .popup(let handle, _)? = app.cards.top { return app.runtime.isPeek(handle) }
        return false
      }
      guard case .popup(let peek, _)? = app.cards.top else { try ctx.fail("no Peek") }
      try await ctx.waitUntil("the Peek opened", timeout: 5) {
        peek.view.superview?.layer?.mask == nil && E2EViewFrames.frame("peek.close", in: w) != nil
      }
      let peekMarker = try await attachedMarker(peek, in: w, "the Peek")
      // In the window's title-bar strip, the frame's single-click gesture (macOS 26 and later) leaves a press on Stop to
      // Stop, and still takes one beside the marker (the strip's own); the window's resize gestures aren't touched. A real
      // drag or resize of the window goes through WindowServer, which posted events never reach: those are a hand check.
      if let frame = w.contentView?.superview {
        let singles = frame.gestureRecognizers.filter { TitleBarDoubleClickFilter.isSingleClick($0) }
        let stopFrame = try ctx.unwrap(E2EViewFrames.frame("extension.marker.stop.popup-\(peek.id).\(id)", in: w), "the Peek: Stop")
        @MainActor func attempts(_ p: NSPoint) -> Bool {
          guard let e = NSEvent.mouseEvent(with: .leftMouseDown, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { return true }
          return singles.allSatisfy { $0.delegate?.gestureRecognizer?($0, shouldAttemptToRecognizeWith: e) ?? true }
        }
        let beside = NSPoint(x: peekMarker.maxX + 60, y: stopFrame.midY)
        ctx.log("the Peek: strip single-click gestures \(singles.count); at Stop \(attempts(NSPoint(x: stopFrame.midX, y: stopFrame.midY))), beside \(attempts(beside))")
        if !singles.isEmpty {
          ctx.expect(!attempts(NSPoint(x: stopFrame.midX, y: stopFrame.midY)), "the Peek: the strip's single-click leaves a press on Stop to Stop")
          ctx.expect(attempts(beside), "the Peek: beside the marker the strip's single-click still takes the press")
        }
        let resizers = frame.gestureRecognizers.filter { String(describing: type(of: $0)).contains("Resize") }
        ctx.expect(resizers.allSatisfy { !($0.delegate is TitleBarDoubleClickFilter) }, "the Peek: the window's resize gestures are untouched",
                   "\(resizers.map { String(describing: $0.delegate.map { type(of: $0) }) })")
      }
      await ctx.sleep(0.2)
      _ = ctx.capture(w, "extension-marker-peek.png")
      try await stopAndResume(peek, in: w, "the Peek", capture: "extension-marker-peek-stopped.png")
      closeCards()
      try await ctx.waitUntil("the Peek closed", timeout: 5) { app.cards.top == nil }
      tab.pinned = false

      // 2. A page's pop-up (a sized window.open): its card's top edge, left of its action bar.
      _ = try await ctx.js(b, "(window.open(new URL('/nav/b.html?debugger-target&in=popup', location.href).href, 'dbg', 'width=560,height=420'), true)",
                          userGesture: true)
      try await ctx.waitUntil("the pop-up opens", timeout: 8) { app.runtime.popupHandle(for: tab) != nil }
      let popup = try ctx.unwrap(app.runtime.popupHandle(for: tab), "the pop-up")
      try await ctx.waitUntil("its card and bar", timeout: 8) {
        E2EViewFrames.frame("popup.card", in: w) != nil && E2EViewFrames.frame("popup.done", in: w) != nil
      }
      let marker = try await attachedMarker(popup, in: w, "the pop-up")
      let card = try ctx.unwrap(E2EViewFrames.frame("popup.card", in: w), "the pop-up's card")
      let bar = try ctx.unwrap(E2EViewFrames.frame("popup.done", in: w), "the pop-up's action bar")
      ctx.expect(marker.minX >= card.minX && marker.maxX < bar.minX, "the pop-up: within the card's width, left of its action bar",
                 "marker \(marker) card \(card) bar \(bar)")
      await ctx.sleep(0.2)
      _ = ctx.capture(w, "extension-marker-popup.png")
      try await stopAndResume(popup, in: w, "the pop-up", capture: "extension-marker-popup-stopped.png")
      closeCards()

      // 3. A mini-window's page, the extension attached for real: on its page's top edge too.
      let miniPage = await d.e2eCreateTab(url: try ctx.fixture("/nav/b.html?debugger-target&in=mini"), workspaceID: t.ws, parentID: nil, select: true)
      try await ctx.waitUntil("the mini page's browser", timeout: 10) { d.e2eBrowser(tabID: miniPage) != nil }
      let miniHandle = try ctx.unwrap(d.e2eBrowser(tabID: miniPage), "the mini page's browser")
      try await ctx.waitUntil("the mini page: the extension attached", timeout: 15) { miniHandle.state.url?.fragment?.contains("attached=ok") == true }
      await d.e2eOpenMiniWindow(tabID: miniPage)
      try await ctx.waitUntil("the mini-window", timeout: 8) { d.e2eMiniWindow(tabID: miniPage) != nil }
      let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: miniPage), "the mini-window")
      try await PixelScreen.moveToTwoX(mini, ctx)
      ctx.onCleanup { mini.close() }
      let miniMarkerID = "extension.marker.edge.\(miniPage).\(id)"
      try await ctx.waitUntil("the mini-window's marker", timeout: 5) { E2EViewFrames.frame(miniMarkerID, in: mini) != nil }
      expectOnPageEdge(ctx, try ctx.unwrap(E2EViewFrames.frame(miniMarkerID, in: mini), "the mini-window's marker"),
                       pageTop: try pageTop(ctx, miniHandle.view, in: mini), in: mini, "the mini-window")
      await ctx.sleep(0.2)
      _ = ctx.capture(mini, "extension-marker-mini-edge.png")
    }
  }
}

/// The marker label tagged `id` in `window` (its accessibility).
@MainActor
enum ExtensionMarkerLookup {
  static func label(_ id: String, in window: NSWindow) -> ExtensionMarkerLabel? {
    guard let frame = E2EViewFrames.frame(id, in: window), let content = window.contentView else { return nil }
    func find(_ view: NSView) -> ExtensionMarkerLabel? {
      if let label = view as? ExtensionMarkerLabel, label.convert(label.bounds, to: nil).insetBy(dx: -1, dy: -1).contains(frame.insetBy(dx: 1, dy: 1)) {
        return label
      }
      for sub in view.subviews { if let found = find(sub) { return found } }
      return nil
    }
    return find(content)
  }
}

extension UISuites {
  /// The top edge (window y) of a page's view shown in `window`.
  @MainActor func pageTop(_ ctx: E2EContext, _ view: NSView?, in window: NSWindow) throws -> CGFloat {
    let view = try ctx.unwrap(view, "the page's view")
    try ctx.require(view.window === window, "the page shows in that window")
    return view.convert(view.bounds, to: nil).maxY
  }

  /// A marker sits on the page's top edge, as on a page card: its vertical center on it, half over the frame above, or
  /// with less frame than that, as high as the window lets it (1 pt in from its top), still across the edge.
  @MainActor func expectOnPageEdge(_ ctx: E2EContext, _ marker: NSRect, pageTop: CGFloat, in window: NSWindow, _ what: String) {
    let windowTop = window.contentView?.bounds.height ?? .infinity
    let centered = abs(marker.midY - pageTop) <= 1.5
    let clamped = abs(marker.maxY - (windowTop - 1)) <= 1.5 && marker.minY < pageTop && marker.maxY > pageTop
    ctx.expect(centered || clamped, "\(what): the marker's center is on the page's top edge (or it's as high as the window lets it, across the edge)",
               "marker \(marker) page top \(pageTop) window top \(windowTop)")
  }

  /// The extension's tile in Extensions (⌥E), opened, and its menu as a right-click shows it.
  @MainActor func extensionTileMenu(_ ctx: E2EContext, _ app: AppState, name: String) async throws -> (menu: NSMenu, tile: NSView) {
    ctx.onCleanup { if app.rightPanel.isShowingOrOpening, app.rightPanel.sideViewType == .extensions { app.extensions?.toggleManager() } }
    var tile: NSView?
    var seen: [String] = []
    var nextToggle = Date.distantPast
    let shows = await ctx.poll(timeout: 10, interval: 0.1) {
      // Opened, and again if a toggle landed while an earlier test's panel was still closing.
      if !(app.rightPanel.isShowingOrOpening && app.rightPanel.sideViewType == .extensions), Date() >= nextToggle {
        app.extensions?.toggleManager()
        nextToggle = Date().addingTimeInterval(1)
      }
      seen = []
      @MainActor func find(_ view: NSView) -> NSView? {
        if view is ExtensionManagerTile {
          seen.append("\(view.accessibilityLabel() ?? "?")\(view.isHiddenOrHasHiddenAncestor ? " (hidden)" : "")")
          if view.accessibilityLabel() == name, !view.isHiddenOrHasHiddenAncestor { return view }
        }
        for sub in view.subviews { if let found = find(sub) { return found } }
        return nil
      }
      tile = NSApp.windows.lazy.compactMap { $0.contentView.flatMap(find) }.first
      return tile != nil
    }
    if !shows {
      ctx.log("tiles: \(seen); side view \(String(describing: app.rightPanel.sideViewType)), showing \(app.rightPanel.isShowingOrOpening); modal \(String(describing: app.extensions?.env.modals.modal))")
    }
    try ctx.require(shows, "\(name)'s tile shows in Extensions")
    let shown = try ctx.unwrap(tile, "the tile")
    let window = try ctx.unwrap(shown.window, "the tile's window")
    let at = shown.convert(NSPoint(x: shown.bounds.midX, y: shown.bounds.midY), to: nil)
    let event = try ctx.unwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1), "a right-click")
    return (try ctx.unwrap(shown.menu(for: event), "the tile's menu"), shown)
  }
}
