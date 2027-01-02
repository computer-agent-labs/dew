#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Screenshots of the extensions UI as E2E captures, light then dark, at 2x on the host's Retina screen when the run asks
/// for it (`DEW_E2E_PIXEL_2X=1`, design rule P1): the Extensions panel (`UIScenarios` `extensions`: one profile, then with
/// a second profile, "Work", in Personal and in Work, its profile menu, and a long profile name), Workspace Settings (and
/// in Work, and the toast for one off in the page's profile), the install prompt, the page of extensions from folders
/// (from two Chrome profiles, from one, a row's profiles menu, a row added, and at the narrowest window with a row in two
/// profiles and in one with a long name), a tile's Profiles menu, and Settings › Profiles with its Extensions list (a row's profiles menu open, and with enough extensions to
/// scroll, at its top and its end); with one profile also the panel's On drop area under a dragged tile, Workspace
/// Settings with some on and with none on, its + menu, the folders page and Settings › Profiles. A menu is shot from the
/// screen, its titles logged: a window's capture leaves menus out. Each shot starts
/// with no toast left from the one before, and the main window grabbed once it stops changing (a `pixel/` name: a single
/// grab can catch a frame from before the modal's backdrop showed). Explicit: run it with `--mock` for the mock engine's
/// extensions.
final class ExtensionScreensSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("extension-screens", explicitOnly: true) { s in
      s.summary = "Captures of the extensions panel, Workspace Settings, install prompt, folders page and Settings › Profiles."
      s.test("captures", timeout: 300, requires: [.shellDriver]) { ctx in
        let (_, w) = try await ctx.shell()
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        let system = try ctx.unwrap(app.extensions, "extensions")
        w.setContentSize(NSSize(width: 1280, height: 800))
        try await PixelScreen.moveToTwoX(w, ctx)
        let personal = BrowserProfile.personalID
        let pinned = "eimadpbcbfnmbkopoojfekhnkhdbieeh", onePassword = "aeblfdkhhhdcdjpifhhbdiojplfjncoa"
        for scheme in [ColorSchemeSetting.light, .dark] {
          let suffix = scheme == .dark ? "-dark" : ""
          /// The scheme set, and no toast left from the shot before.
          @MainActor func settle() async {
            app.preferences.colorScheme = scheme
            app.updatePalette()
            for toast in app.toasts.toasts { app.toasts.dismiss(id: toast.id) }
            try? await ctx.waitUntil("no toast left from the shot before", timeout: 10) { app.toasts.toasts.isEmpty }
            await ctx.sleep(1)
          }
          /// The page of extensions from folders, with two from Chrome (their folders made, so Add can load one), in
          /// every profile or each in its own (`lands`); then closed and forgotten.
          let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dew-ui-unpacked", isDirectory: true)
          let devTool = "kmgnfhlkbjpacbgcjimjhmkdlgmepcfo", ruler = "lcbmlnhaonmckfjnbgkbjmkphanmoeid"
          @MainActor func showFolders(_ lands: [UUID?] = [nil, nil]) {
            for name in ["dev-tool", "ruler"] {
              let dir = folder.appendingPathComponent(name)
              try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
              try? #"{"manifest_version":3,"name":"\#(name)","version":"1.0"}"#.write(to: dir.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
            }
            let found = [
              ImportedExtension(id: devTool, name: "Fixture Dev Tool", manifest: #"{"permissions":["tabs"]}"#, folder: folder.appendingPathComponent("dev-tool")),
              ImportedExtension(id: ruler, name: "Reading Ruler", manifest: "{}", isEnabled: false, folder: folder.appendingPathComponent("ruler")),
            ]
            system.recordUnpacked(zip(found, lands).map { ext, profile in profile.map(ext.landing(in:)) ?? ext.landingEverywhere() }, browser: "Chrome")
            system.openUnpackedExtensionsPage()
          }
          /// A folders page row's picker.
          @MainActor func rowPicker(_ id: String) -> WorkspaceSettings.ProfileButton? {
            find(WorkspaceSettings.ProfileButton.self) { $0.accessibilityIdentifier() == "unpacked.profiles.\(id)" }
          }
          @MainActor func closeFolders() {
            let offer = system.unpackedOfferForPage()
            for item in offer.items where item.state == .added && offer.canTurnOff(item.id) {
              let id = offer.installedID(of: item.id)
              Task { try? await system.model.uninstall(id) }
            }
            if let tab = app.commandSystem?.env.context.tabs.first(where: { DewPage.page($0.url) == .unpackedExtensions }) {
              app.closeTab(tab.id, source: .app, stackUndo: false, userInitiated: false, canUndo: false)
            }
            system.unpackedRecord = UnpackedExtensionsRecord()
            system.unpackedOffer = nil
          }
          /// The main window, settled, and every other window showing (popovers, toasts, Settings), each by its kind.
          @MainActor func shoot(_ name: String) {
            ctx.capture(w, "pixel/" + name + suffix)
            for (i, other) in NSApp.windows.filter({ $0 !== w && $0.isVisible && $0.frame.width > 40 }).enumerated() {
              ctx.capture(other, "\(name)\(suffix)-\(String(describing: type(of: other)))-\(i)")
            }
          }
          /// The menu `open` pops up, from the screen, its titles logged.
          @MainActor func shootMenu(_ name: String, open: () -> Void) async {
            guard let screen = w.screen ?? NSScreen.main else { return }
            let titles = await Self.menuTitles(ctx, open: open) { _ = ctx.captureScreen(screen, name + suffix) }
            ctx.log("\(name)\(suffix): \(titles ?? ["no menu"])")
          }
          /// Settings › Profiles over the panel's extensions (`UIScenarios` `scenario`).
          @MainActor func showProfiles(_ scenario: UIScenarios.Scenario) async {
            await scenario.perform(app: app, window: w)
            app.rightPanel.showing = false
            await UIScenarios.Scenario.prefsprofiles.perform(app: app, window: w)
          }
          @MainActor func closeProfiles(_ scenario: UIScenarios.Scenario) async {
            await UIScenarios.Scenario.prefsprofiles.reset(app: app)
            await scenario.reset(app: app)
          }
          /// The first view of type `T` in any window.
          @MainActor func find<T: NSView>(_ type: T.Type, _ match: (T) -> Bool = { _ in true }) -> T? {
            NSApp.windows.flatMap { Self.views(of: type, in: $0.contentView) }.first(where: match)
          }

          // The panel with one profile; then with Work too (the extension pinned in Personal only), in each.
          await UIScenarios.Scenario.extensions.perform(app: app, window: w)
          await settle()
          shoot("panel")
          // One profile: the On drop area as a dragged tile is over it, through the panel's own drag path (a tile's drag
          // beginning, then the zone entered: the panel lays the zones out again), ended as a drop there (already on:
          // nothing changes).
          let zones = NSApp.windows.flatMap { Self.views(of: ExtensionsManager.DropZone.self, in: $0.contentView) }
          if let on = zones.first(where: { $0.target == .on }), let tile = on.tiles.first {
            tile.dragBegan?()
            on.entered?(.on)
            on.window?.contentView?.layoutSubtreeIfNeeded()
            await ctx.sleep(0.5)
            shoot("one-panel-drop")
            on.dropped?(.on, pinned)
            await ctx.sleep(0.5)
          } else {
            ctx.log("one-panel-drop: no On drop area")
          }
          let work = app.actions.createProfile(name: "Work")
          system.model.setPinned(pinned, inProfile: work.id, pinned: false)
          await settle()
          shoot("panel-personal")
          system.managerProfileID = work.id
          await settle()
          shoot("panel-work")
          system.managerProfileID = nil
          await settle()
          if let button = find(HeaderWordButton.self, { $0.accessibilityIdentifier() == "extensions.profile" }) {
            await shootMenu("panel-menu") { button.action?() }
          } else {
            ctx.log("panel-menu\(suffix): no profile row")
          }
          // A long profile name: cut inside the panel.
          let long = app.actions.createProfile(name: "Weekend Photography and Family Archive Projects")
          system.managerProfileID = long.id
          await settle()
          shoot("panel-long")
          system.managerProfileID = nil
          app.actions.deleteProfile(long.id)
          app.actions.deleteProfile(work.id)
          await UIScenarios.Scenario.extensions.reset(app: app)

          // One profile: Workspace Settings, its + menu, none on, and the folders page.
          await UIScenarios.Scenario.wssettings.perform(app: app, window: w)
          await settle()
          shoot("one-wssettings")
          await UIScenarios.Scenario.wssettings.reset(app: app)
          // None on: the line, and the + menu offering them.
          await UIScenarios.Scenario.wssettingsnoneon.perform(app: app, window: w)
          await settle()
          shoot("one-wssettings-noneon")
          let add = NSApp.windows.flatMap { Self.views(of: AddExtensionTile.self, in: $0.contentView) }.first
          if let add, let screen = w.screen ?? NSScreen.main {
            let titles = await Self.menuTitles(ctx) { _ = add.accessibilityPerformPress() } shot: {
              _ = ctx.captureScreen(screen, "one-wssettings-menu" + suffix)
            }
            ctx.log("one-wssettings-menu\(suffix): \(titles ?? ["no menu"])")
          } else {
            ctx.log("one-wssettings-menu\(suffix): no + tile")
          }
          await UIScenarios.Scenario.wssettingsnoneon.reset(app: app)
          showFolders()
          await settle()
          shoot("one-folders")
          closeFolders()
          // One profile: no Extensions list, no counts.
          await showProfiles(.extensions)
          await settle()
          shoot("one-profiles")
          await closeProfiles(.extensions)

          // The rest with Work there too.
          let second = app.actions.createProfile(name: "Work")
          await UIScenarios.Scenario.wssettings.perform(app: app, window: w)
          await settle()
          shoot("wssettings")
          if let ws = app.currentWorkspace {
            app.actions.setProfile(second.id, for: ws)
            await settle()
            shoot("wssettings-work")
            // Off in Work: its button there says so in a toast, with no popup.
            ws.liveState.editingAttribute = nil
            system.model.setOn(onePassword, false, inProfiles: [second.id])
            system.togglePopup(onePassword)
            await ctx.sleep(1)
            shoot("offtoast")
            system.model.setOn(onePassword, true, inProfiles: [second.id])
            app.actions.setProfile(personal, for: ws)
          }
          await UIScenarios.Scenario.wssettings.reset(app: app)

          app.commandSystem?.env.modals.present(.installExtensionPrompt(extensionName: "Dark Reader",
                                                                         icon: .symbol("puzzlepiece.extension.fill"), isTest: false))
          await settle()
          shoot("install")
          app.commandSystem?.env.modals.dismiss()

          // From two Chrome profiles: one came from Personal, one from Work.
          showFolders([personal, second.id])
          await settle()
          shoot("folders-two")
          closeFolders()
          // From one: All profiles, a row's menu, then the first added.
          showFolders()
          await settle()
          shoot("folders")
          if let picker = rowPicker(devTool) {
            await shootMenu("folders-menu") { picker.action?() }
          } else {
            ctx.log("folders-menu\(suffix): no row picker")
          }
          let offer = system.unpackedOfferForPage()
          await offer.toggle(devTool)
          _ = await ctx.poll(timeout: 10) { offer.items.first { $0.id == devTool }?.state == .added }
          await settle()
          shoot("folders-added")
          // A long profile name and a row in two profiles, at the narrowest window.
          let longName = app.actions.createProfile(name: "Weekend Photography and Family Archive Projects")
          system.setUnpackedProfiles([personal, second.id], for: [ruler])
          w.setContentSize(NSSize(width: Metrics.windowMinSize.width, height: 800))
          await settle()
          shoot("folders-narrow")
          system.setUnpackedProfiles([longName.id], for: [ruler])
          await settle()
          shoot("folders-narrow-long")
          w.setContentSize(NSSize(width: 1280, height: 800))
          app.actions.deleteProfile(longName.id)
          closeFolders()

          // The panel, and a tile's Profiles menu: Dark Reader, on in every profile.
          await UIScenarios.Scenario.extensions.perform(app: app, window: w)
          await settle()
          if let tile = E2EViewFrames.tagged("extension.tile.\(pinned)", in: w)?.view.superview {
            await shootMenu("tile-profiles-menu") {
              Menus.menu(system.profilesMenu(for: pinned)).popUp(positioning: nil, at: NSPoint(x: tile.bounds.midX, y: tile.bounds.maxY), in: tile)
            }
          } else {
            ctx.log("tile-profiles-menu\(suffix): no Dark Reader tile")
          }
          await UIScenarios.Scenario.extensions.reset(app: app)

          // Settings › Profiles: each extension where it's on (Grammarly in Work only, Honey in Personal only), and a
          // row's menu.
          await showProfiles(.extensions)
          system.model.setOn("kbfnbcaeplbcioakkpcpgfkobkghlhen", false, inProfiles: [personal])
          await settle()
          shoot("profiles")
          let honey = "bmnlcjabgnpnenekpadlanbbkooimhnj"
          if let picker = find(WorkspaceSettings.ProfileButton.self, { $0.accessibilityIdentifier() == "extensionProfilesPicker.\(honey)" }) {
            await shootMenu("profiles-menu") { picker.action?() }
          } else {
            ctx.log("profiles-menu\(suffix): no Honey row")
          }
          await closeProfiles(.extensions)
          // Enough to scroll: the page at its top, then at its end.
          await showProfiles(.extensionsscroll)
          await settle()
          shoot("profiles-many")
          if let page = find(ProfilesPage.self), let scroll = page.subviews.first as? NSScrollView, let column = scroll.documentView {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, column.frame.height - scroll.contentView.bounds.height)))
            scroll.reflectScrolledClipView(scroll.contentView)
            await ctx.sleep(0.5)
            shoot("profiles-many-end")
          } else {
            ctx.log("profiles-many-end\(suffix): no page to scroll")
          }
          await closeProfiles(.extensionsscroll)
          app.actions.deleteProfile(second.id)
        }
      }
    }]
  }

  /// Every view of type `T` under `root`, depth first.
  @MainActor static func views<T: NSView>(of type: T.Type, in root: NSView?) -> [T] {
    guard let root else { return [] }
    var found: [T] = []
    if let view = root as? T { found.append(view) }
    return found + root.subviews.flatMap { views(of: type, in: $0) }
  }

  /// The titles of the menu `open` pops up (section headers included; nil: none in 3 s), with `shot` run while it shows,
  /// then closed.
  @MainActor static func menuTitles(_ ctx: E2EContext, open: () -> Void, shot: @escaping @MainActor () -> Void) async -> [String]? {
    let seen = ExtensionScreensMenuSeen()
    let observer = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
      guard let menu = note.object as? NSMenu, menu.supermenu == nil else { return }
      nonisolated(unsafe) let tracked = menu
      // Closed after 3 s whatever happens, so a shot that doesn't come can't leave it open.
      RunLoop.main.add(Timer(timeInterval: 3, repeats: false) { _ in tracked.cancelTracking() }, forMode: .common)
      RunLoop.main.add(Timer(timeInterval: 0.4, repeats: false) { _ in
        MainActor.assumeIsolated {
          seen.titles = tracked.items.map { $0.isSeparatorItem ? "—" : $0.title }
          shot()
          tracked.cancelTracking()
        }
      }, forMode: .common)
    }
    defer { NotificationCenter.default.removeObserver(observer) }
    open()
    _ = await ctx.poll(timeout: 3, interval: 0.1) { seen.titles != nil }
    return seen.titles
  }
}

private final class ExtensionScreensMenuSeen: @unchecked Sendable {
  var titles: [String]?
}
