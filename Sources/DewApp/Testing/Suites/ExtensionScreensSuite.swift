#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Screenshots of the extensions UI as E2E captures, light then dark, at 2x on the host's Retina screen when the run asks
/// for it (`DEW_E2E_PIXEL_2X=1`, design rule P1): the Extensions panel (`UIScenarios` `extensions`: one profile, then with
/// a second profile, "Work", in Personal and in Work), Workspace Settings (and in Work, and the toast for one off in the
/// page's profile), the install prompt, the page of extensions from folders, and Settings › Profiles; with one profile
/// also the panel's On drop area under a dragged tile, Workspace Settings with some on and with none on, its + menu (the
/// screen, its titles logged: a window's capture leaves menus out) and the folders page. Each shot starts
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
          /// The page of extensions from folders, with two from Chrome; then closed and forgotten.
          @MainActor func showFolders() {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dew-ui-unpacked", isDirectory: true)
            system.recordUnpacked([
              ImportedExtension(id: "kmgnfhlkbjpacbgcjimjhmkdlgmepcfo", name: "Fixture Dev Tool", manifest: #"{"permissions":["tabs"]}"#,
                                folder: folder.appendingPathComponent("dev-tool")).landing(in: personal),
              ImportedExtension(id: "lcbmlnhaonmckfjnbgkbjmkphanmoeid", name: "Reading Ruler", manifest: "{}", isEnabled: false,
                                folder: folder.appendingPathComponent("ruler")).landing(in: personal),
            ], browser: "Chrome")
            system.openUnpackedExtensionsPage()
          }
          @MainActor func closeFolders() {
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

          showFolders()
          await settle()
          shoot("folders")
          closeFolders()

          await UIScenarios.Scenario.prefsprofiles.perform(app: app, window: w)
          await settle()
          shoot("profiles")
          await UIScenarios.Scenario.prefsprofiles.reset(app: app)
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
