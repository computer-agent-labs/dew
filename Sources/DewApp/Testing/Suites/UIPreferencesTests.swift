#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

/// Preferences: the Preferences modal's rows change what they say. Clicks
/// the real switches, then checks the effect in the app and in a Chromium page. Every preference is restored.
///
/// Controls are found through `E2EViewFrames` (`.e2eFrame`, set by the Preferences views). Advanced opens at the top of
/// its lazy list, with "Preview URL" and "Third-party cookies" below the fold (no views yet): the list is scrolled with
/// the wheel until they exist and are in sight.
extension UISuites {
  func addPreferencesTests(_ s: E2ESuite) {
    let shell: Set<E2ERequirement> = [.shellDriver, .fixtures]

    // Both apps: today's card animates its mode (`.animationWrapper(.fastSnap, value: editing)`), so the twin's rebuild
    // fades its rows too (`expectMotion`). Cancel is captured for comparison.
    // In front: today's Settings plays its own appearance only in an active window (in background mode it stays clear,
    // as the pixel kit's Settings captures found), and its rows take a tap only in a key one.
    s.test("settings: a saved login's card fades its rows in on Edit and out on Cancel", timeout: 90,
           requires: [.shellDriver, .foreground]) { ctx in
      let (_, w) = try await ctx.shell()
      try await ctx.env.ensureForeground(w)
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let passwords = try ctx.unwrap(app.passwords, "passwords")
      if let extensions = app.commandSystem?.extensions, extensions.currentPasswordManager != ExtensionDefaults.builtIn {
        extensions.model.setDefaultPasswordManager(ExtensionDefaults.builtIn)
      }
      let host = "motion-\(UUID().uuidString.prefix(6).lowercased()).example.com"
      _ = await passwords.importRows([.init(host: host, username: "jane@example.com", password: "correct-horse-1")])
      ctx.onCleanup {
        try? passwords.controller.store.delete(host: host, username: "jane@example.com")
        passwords.controller.storeDidChange()
      }
      env.autofillSection = .passwords
      env.modals.present(.accountPreferences(.passwordManager))
      ctx.onCleanup { while env.modals.modal != nil { env.modals.dismiss() } }
      // Frames read once Settings and then the card have settled: a frame read mid-motion is where the view shows then,
      // and a click where Edit was mid-slide lands outside Settings, which closes it.
      _ = try await E2EWindowHelpers.frameInAnyWindow(ctx, "passwords.row", timeout: 8)
      await ctx.sleep(1.0)
      let row = try await E2EWindowHelpers.frameInAnyWindow(ctx, "passwords.row", timeout: 2)
      await E2EInput.click(at: NSPoint(x: row.frame.midX, y: row.frame.midY), in: row.window)
      _ = try await E2EWindowHelpers.frameInAnyWindow(ctx, "passwords.detail.edit", timeout: 5)
      await ctx.sleep(1.0)
      let edit = try await E2EWindowHelpers.frameInAnyWindow(ctx, "passwords.detail.edit", timeout: 2)
      try await ctx.expectMotion(edit.window, "pixel/settings/passwords/detail-edit", of: "passwords.detail", "the card's Edit", fade: .leaves) {
        await E2EInput.click(at: NSPoint(x: edit.frame.midX, y: edit.frame.midY), in: edit.window)
      }
      await ctx.sleep(0.4)
      let cancel = try ctx.unwrap(E2EViewFrames.frame("passwords.detail.cancel", in: edit.window), "Cancel while editing")
      try await ctx.captureMotion(edit.window, "pixel/settings/passwords/detail-cancel", appearance: "light",
                                  frames: [0, 15, 30, 45, 60, 90, 120, 150, 200, 300]) {
        await E2EInput.click(at: NSPoint(x: cancel.midX, y: cancel.midY), in: edit.window)
      }
      await ctx.sleep(0.4)
      ctx.expect(E2EViewFrames.frame("passwords.detail.cancel", in: edit.window) == nil, "Cancel puts the card back to reading")
    }

    s.test("suspension: a typed form survives blur and a background suspension pass while an eligible control unloads",
           requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let enabled = app.preferences.enableAutomaticPageSuspension
      app.preferences.enableAutomaticPageSuspension = true
      defer { app.preferences.enableAutomaticPageSuspension = enabled }
      let tree = try await ctx.workspace(d, "Suspension", tree: [("form", []), ("control", []), ("visible", [])],
                                         urls: [try ctx.fixture("/keyboard/typing.html"), try ctx.fixture("/tab"), try ctx.fixture("/tab")])
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: tree.ws) }
      try await ctx.clickRow(d, w, tree["form"])
      let form = try await ctx.readyBrowser(d, w, tree["form"], fixtureReady: false)
      try await ctx.waitForJS(form, "!!document.querySelector('#plain')", timeout: 10)
      _ = try await form.evaluateJavaScript("window.__suspensionToken = 'same-document'")
      await E2EInput.click(at: try await ctx.windowPoint(for: "#plain", handle: form), in: w)
      try await ctx.waitUntil("editable focus reached the native engine", timeout: 3) { form.state.isEditableFocused }
      await E2EInput.type("unsaved draft", in: w)
      try await ctx.waitForJS(form, "document.querySelector('#plain').value === 'unsaved draft'", timeout: 3)
      try await ctx.clickRow(d, w, tree["control"])
      _ = try await ctx.readyBrowser(d, w, tree["control"])
      try await ctx.clickRow(d, w, tree["visible"])
      _ = try await ctx.readyBrowser(d, w, tree["visible"])
      for id in [tree["form"], tree["control"]] {
        let page = try ctx.unwrap(UUID(uuidString: id).flatMap(app.findTab), "background page")
        page.lastAccessed = Date(timeIntervalSince1970: 1)
        app.runtime.forgetWhenShown(page)
      }
      app.runtime.runSuspensionPass()
      ctx.expect(d.e2eBrowser(tabID: tree["form"]) === form, "the typed page retains its exact browser")
      let control = try ctx.unwrap(UUID(uuidString: tree["control"]).flatMap(app.findTab), "control page")
      ctx.expect(!control.isLoaded, "the independent eligible page really unloaded")
      ctx.expect(control.liveState.isDiscarded == app.runtime.keepsHistoryWhenFreeing, "freed in place exactly when the engine can")
      try await ctx.clickRow(d, w, tree["form"])
      try await ctx.waitForJS(form, "window.__suspensionToken === 'same-document' && document.querySelector('#plain').value === 'unsaved draft'", timeout: 3)
    }

    s.test("settings: switches take effect (link address on hover shows the pill, always show the top bar, notifications Never / Current workspace)",
           requires: shell.union([.foreground])) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let saved = (links: app.preferences.showLinksOnHover, autoHide: app.preferences.enableAutoHideTopBar,
                   notifications: app.preferences.notificationSetting)
      defer {
        env.modals.dismiss()
        app.setBoolPreference(.showLinksOnHover, saved.links)
        app.setBoolPreference(.enableAutoHideTopbar, saved.autoHide)
        app.notificationSetting = saved.notifications
      }
      app.setBoolPreference(.showLinksOnHover, false)
      app.setBoolPreference(.enableAutoHideTopbar, false)
      // Never and Show all set the default for every site: an answer kept for the fixture site outranks it.
      try ctx.forgetSitePermissions([.notifications])

      let page = try await ctx.workspace(d, "Prefs", tree: [("a", [])], urls: [try ctx.fixture("/nav/a.html")])
      let tabID = try ctx.unwrap(UUID(uuidString: page["a"]), "tab id")
      let tab = try ctx.unwrap(app.library.tab(withID: tabID), "tab")
      try await ctx.clickRow(d, w, page["a"])
      try await ctx.waitUntil("the fixture page loaded", timeout: 10) { tab.liveState.loadState == .loaded(nil) }
      let browser = try ctx.unwrap(app.runtime.browser(for: tab), "page browser")

      // Open Settings › Pages & Links and click "Show a link's address on hover" (its switch's id is "Preview URL").
      env.modals.present(.accountPreferences(.pagesAndLinks))
      try await ctx.clickSettingsSwitch("Preview URL", on: "pagesAndLinks", in: w)
      try await ctx.waitUntil("Preview URL on", timeout: 2) { app.preferences.showLinksOnHover }
      ctx.capture(w, "preferences-pages-and-links")

      // Settings › General › "Always show the top bar" off: the top bar floats (auto-hides).
      env.modals.present(.accountPreferences(.general))
      try await ctx.clickSettingsSwitch("Always show the top bar", on: "general", in: w)
      try await ctx.waitUntil("top bar auto-hides", timeout: 2) { app.preferences.enableAutoHideTopBar && app.layout.autoHideTopBar }
      try await ctx.clickSettingsSwitch("Always show the top bar", on: "general", in: w)
      try await ctx.waitUntil("top bar always shown again", timeout: 2) { !app.layout.autoHideTopBar }

      // Close with the red button, hover a link: the pill names where it goes.
      try await ctx.closePreferences(env, in: w)
      let center = try await browser.evaluateJavaScript(
        "(() => { const r = document.getElementById('to-b').getBoundingClientRect(); return {x: r.left + r.width / 2, y: r.top + r.height / 2}; })()")
      let json = try ctx.unwrap(center.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Double] }, "link center")
      let zoom = pow(1.2, browser.state.zoomLevel)
      let x = (json["x"] ?? 0) * zoom, y = (json["y"] ?? 0) * zoom
      let view = browser.view
      let point = view.convert(NSPoint(x: x, y: view.isFlipped ? y : view.bounds.height - y), to: nil)
      await E2EInput.hover(to: point, in: w)
      try await ctx.waitUntil("the hovered link reaches the tab", timeout: 3) { tab.liveState.hoveredLinkURL?.path == "/nav/b.html" }
      try await ctx.waitUntil("the link pill shows", timeout: 2) { E2EViewFrames.frame("page.linkPreview", in: w) != nil }
      ctx.capture(w, "preferences-link-preview")

      // Notifications › Never: Chromium denies notifications to every site, and the page drops the ones it creates.
      app.notificationSetting = .none
      try await ctx.waitUntil("Notification.permission is denied", timeout: 3) {
        (try? await browser.evaluateJavaScript("Notification.permission")) == "\"denied\""
      }
      // Current workspace only: a page in another workspace is muted; its notification badges its workspace.
      app.notificationSetting = .currentWorkspace
      let other = try await ctx.workspace(d, "Prefs other", tree: [("o", [])])
      try await ctx.waitUntil("the first workspace's page is muted", timeout: 3) {
        (try? await browser.evaluateJavaScript("window.__dewNotificationsMuted === true")) == "true"
      }
      _ = try? await browser.evaluateJavaScript("new Notification('E2E'); true")
      let firstWorkspace = try ctx.unwrap(tab.workspace, "page workspace")
      try await ctx.waitUntil("the dropped notification badges its workspace", timeout: 3) { firstWorkspace.showBadge }
      _ = other
      app.notificationSetting = .all
      try await ctx.waitUntil("Show all: permission back to the default", timeout: 3) {
        (try? await browser.evaluateJavaScript("Notification.permission")) == "\"default\""
      }
    }

    s.test("settings: Third-party cookies asks for a restart; Later returns to Websites", requires: shell) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let saved = app.preferences.allowThirdPartyCookies
      defer {
        env.modals.dismiss()
        app.setBoolPreference(.allowThirdPartyCookies, saved)
      }
      env.modals.present(.accountPreferences(.websiteSettings(.settings)))
      try await ctx.clickSettingsSwitch("Third-party cookies", on: "websites", in: w)
      try await ctx.waitUntil("the preference flipped", timeout: 2) { app.preferences.allowThirdPartyCookies != saved }
      // Asked over Settings (sub-views are sheets): Later closes the question, Settings stays.
      try await ctx.waitUntil("\"Preferences changed\" shows over Settings", timeout: 2) {
        E2EViewFrames.frame("modal.button.Later", in: w) != nil && env.modals.modal == .accountPreferences(.websiteSettings(.settings))
      }
      ctx.capture(w, "preferences-restart-alert")
      let later = try await ctx.visibleControl("modal.button.Later", in: w, "Later")
      await E2EInput.click(at: NSPoint(x: later.midX, y: later.midY), in: w)
      try await ctx.waitUntil("Later leaves Settings › Websites", timeout: 2) {
        E2EViewFrames.frame("modal.button.Later", in: w) == nil && env.modals.modal == .accountPreferences(.websiteSettings(.settings))
      }
    }

    // The locked-pages confirmation is a sheet over Settings, not in its place (Settings never came back after it): a
    // click outside leaves it up, Esc cancels it, its main button turns the switch on; Settings stays on Pages & Links
    // throughout.
    s.test("settings: Keep locked pages on top asks over Settings; outside clicks leave the question, Esc cancels, Organize turns it on",
           requires: shell) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let (classic, ordered) = (app.boolPreference(.classicSidebar), app.boolPreference(.orderedLockedTabList))
      defer {
        env.modals.dismiss()
        app.setBoolPreference(.classicSidebar, classic)
        app.setBoolPreference(.orderedLockedTabList, ordered)
      }
      app.setBoolPreference(.classicSidebar, true)   // the switch shows only with Classic sidebar on
      app.setBoolPreference(.orderedLockedTabList, false)
      env.modals.present(.accountPreferences(.pagesAndLinks))
      let onPagesAndLinks = { env.modals.modal == .accountPreferences(.pagesAndLinks) }
      let asking = { E2EViewFrames.frame("modal.button.Organize my locked pages", in: w) != nil }

      try await ctx.clickSettingsSwitch("Auto-order locked pages", on: "pagesAndLinks", in: w)
      try await ctx.waitUntil("the question shows over Settings", timeout: 3) { asking() && onPagesAndLinks() }
      ctx.capture(w, "preferences-sheet-locked-pages")
      let dim = try ctx.unwrap(E2EViewFrames.frame("preferences.sheet.dim", in: w), "Settings' dim")
      await E2EInput.click(at: NSPoint(x: dim.minX + 30, y: dim.minY + 30), in: w)
      env.modals.clickOut(keyboardShortcut: false)   // the window's backdrop, outside Settings
      await ctx.sleep(0.3)
      ctx.expect(asking() && onPagesAndLinks() && !app.boolPreference(.orderedLockedTabList), "clicks outside leave the question up")

      if ctx.canUseRealInput(w) { await E2EInput.press(.escape, in: w) } else { env.modals.clickOut(keyboardShortcut: true) }
      try await ctx.waitUntil("Esc cancelled it; Settings stays", timeout: 2) { !asking() && onPagesAndLinks() }
      ctx.expect(!app.boolPreference(.orderedLockedTabList), "Esc left the switch off")

      try await ctx.clickSettingsSwitch("Auto-order locked pages", on: "pagesAndLinks", in: w)
      let organize = try await ctx.visibleControl("modal.button.Organize my locked pages", in: w, "Organize my locked pages")
      await E2EInput.click(at: NSPoint(x: organize.midX, y: organize.midY), in: w)
      try await ctx.waitUntil("Organize turned it on; Settings stays", timeout: 2) {
        app.boolPreference(.orderedLockedTabList) && !asking() && onPagesAndLinks()
      }
    }

    // Waypoints open as a sheet over Settings. While links don't reach Dew (another default browser),
    // the rules are greyed and a line at the sheet's top says why; it closes the sheet for General. As the default
    // browser there's no line, and Esc closes the sheet, not Settings.
    s.test("settings: Waypoints open over Settings; while Dew isn't the default browser the sheet says why, and its line opens General",
           requires: shell) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      defer {
        DefaultBrowser.statusOverride = nil
        env.modals.dismiss()
      }
      @MainActor func openWaypoints() async throws {
        let button = try await ctx.visibleControl("preferences.button.linkRules.manage", in: w, "Set waypoints…",
                                                  scrollingIn: "preferences.pagesAndLinks.list")
        await E2EInput.click(at: NSPoint(x: button.midX, y: button.midY), in: w)
        try await ctx.waitUntil("the Waypoints sheet is up", timeout: 3) { E2EViewFrames.frame("preferences.sheet.waypoints", in: w) != nil }
      }
      let line = "preferences.link.waypoints.setDefault"

      DefaultBrowser.statusOverride = .other
      env.modals.present(.accountPreferences(.pagesAndLinks))
      try await openWaypoints()
      try await ctx.waitUntil("the sheet says why its rules are greyed", timeout: 2) { E2EViewFrames.frame(line, in: w) != nil }
      ctx.capture(w, "preferences-waypoints-not-default")
      let row = try await ctx.visibleControl(line, in: w, "the default-browser line")
      await E2EInput.click(at: NSPoint(x: row.midX, y: row.midY), in: w)
      try await ctx.waitUntil("the line closed the sheet and opened General", timeout: 3) {
        E2EViewFrames.frame("preferences.sheet.waypoints", in: w) == nil && env.modals.shownPreferencesCategory == .general
          && env.modals.modal == .accountPreferences(.pagesAndLinks)
      }

      // A fresh Settings, laid out before its button is looked for (the old one's frames linger a moment).
      DefaultBrowser.statusOverride = .dew
      env.modals.dismiss()
      try await ctx.waitUntil("Settings closed", timeout: 2) { E2EViewFrames.frame("preferences.pagesAndLinks.list", in: w) == nil }
      env.modals.present(.accountPreferences(.pagesAndLinks))
      try await ctx.waitUntil("Pages & Links is up again", timeout: 3) { E2EViewFrames.frame("preferences.pagesAndLinks.list", in: w) != nil }
      await ctx.sleep(0.3)
      try await openWaypoints()
      ctx.expect(E2EViewFrames.frame(line, in: w) == nil, "as the default browser, no line")
      ctx.capture(w, "preferences-waypoints")
      if ctx.canUseRealInput(w) { await E2EInput.press(.escape, in: w) } else { env.modals.clickOut(keyboardShortcut: true) }
      try await ctx.waitUntil("Esc closed the sheet, not Settings", timeout: 2) {
        E2EViewFrames.frame("preferences.sheet.waypoints", in: w) == nil && env.modals.modal == .accountPreferences(.pagesAndLinks)
      }
    }

    // Settings › Advanced "High refresh rate" (`HighRefreshRate`): a menu of Off, Always and When plugged in, When plugged
    // in on a Mac that never chose. A pick that changes the rate switches open pages at once on an
    // engine with Chromium patch 0027 and asks for a restart without it, as the switch did.
    s.test("settings: High refresh rate offers Off, Always and When plugged in, When plugged in by default", requires: shell) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let saved = app.preferences.highRefreshRate
      defer {
        env.modals.dismiss()
        app.setHighRefreshRate(saved)
      }
      ctx.expectEqual(saved, .pluggedIn, "a Mac that never chose: When plugged in")
      ctx.expectEqual(HighRefreshRateWatch.shared?.mode, .pluggedIn, "…and the launch went by it")
      env.modals.present(.accountPreferences(.advanced))
      let row = try await ctx.visibleControl("settings.high-refresh-rate", in: w, "High refresh rate", scrollingIn: "preferences.advanced.list")
      ctx.capture(w, "preferences-high-refresh-rate")
      // The menu as a click on it lists it (`dew ui click`), read from the row's control without opening it.
      var listed: [DewMenuEntry]?
      for x in stride(from: row.maxX - 4, to: row.midX, by: -8) where listed == nil {
        listed = DewBackgroundMenus.items(at: NSPoint(x: x, y: row.midY), in: w)
      }
      let menu = try ctx.unwrap(listed, "the High refresh rate menu in its row")
      ctx.expectEqual(menu.map(\.title), ["Off", "Always", "When plugged in"], "its choices")
      ctx.expectEqual(menu.map(\.checked), [false, false, true], "When plugged in is the one chosen")
      // The choice that changes the rate pages started with (Always and When plugged in agree while plugged in).
      let startedFull = HighRefreshRateWatch.shared?.pagesAtFullRate ?? true
      let pick: HighRefreshRate = startedFull ? .off : .on
      try ctx.unwrap(menu.first { $0.title == pick.title }, pick.title).pick()
      try await ctx.waitUntil("\(pick.title) chosen", timeout: 2) { app.preferences.highRefreshRate == pick }
      ctx.expectEqual(app.preferences.prefer60FPS, pick != .on, "the switch's key follows (what older builds read)")
      // "Preferences changed" is asked over Settings (a sheet with Later), as for Third-party cookies.
      if DewEngineBootstrap.mainFrameRateIsLive {
        await ctx.sleep(0.5)
        ctx.expect(E2EViewFrames.frame("modal.button.Later", in: w) == nil && env.modals.modal == .accountPreferences(.advanced),
                   "patch 0027: no restart question, Settings stays")
      } else {
        try await ctx.waitUntil("no patch 0027: \"Preferences changed\" shows over Settings", timeout: 2) {
          E2EViewFrames.frame("modal.button.Later", in: w) != nil && env.modals.modal == .accountPreferences(.advanced)
        }
        ctx.capture(w, "preferences-high-refresh-rate-restart")
      }
    }

    // The Dew icon set's alternates on the Dock, light or dark with the Mac.
    // The Dew logo in Dew's windows (sign-in card, intro, setup) is the picked icon too.
    s.test("settings: an App icon card puts its icon on the Dock and the logo, light or dark with the Mac; Dew puts Dew's own back",
           requires: shell.union([.foreground])) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let icons = AppIconController.shared
      let saved = icons.choice
      defer {
        env.modals.dismiss()
        AppIconController.macIsDarkOverride = nil
        icons.select(saved)
      }
      // The Dock tile's picture against the choice's, drawn 32 px across (AppKit may hand back a copy of the image).
      @MainActor func pixels(_ image: NSImage?) -> [UInt8]? {
        guard let image, let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32, bitsPerSample: 8, samplesPerPixel: 4,
                                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 128, bitsPerPixel: 32),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        image.draw(in: NSRect(x: 0, y: 0, width: 32, height: 32))
        NSGraphicsContext.restoreGraphicsState()
        return rep.bitmapData.map { Array(UnsafeBufferPointer(start: $0, count: 32 * 32 * 4)) }
      }
      @MainActor func dock(is choice: AppIconController.Choice, dark: Bool) -> Bool {
        guard let shown = pixels(NSApp.applicationIconImage), let wanted = pixels(choice.image(dark: dark)) else { return false }
        return zip(shown, wanted).map { abs(Int($0) - Int($1)) }.reduce(0, +) / shown.count < 4
      }
      // The logo in Dew's windows against the pick's full tile in that mode, both drawn 32 px across.
      @MainActor func logoDiff(_ icon: String, dark: Bool) -> Int? {
        var wanted: [UInt8]?
        NSAppearance(named: dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
          wanted = pixels(DewImage.nsImage(named: icon == "dew" ? "logo_icon" : "logo_icon_\(icon)"))
        }
        guard let shown = pixels(UISuites.renderedDewLogo()), let wanted else { return nil }
        return zip(shown, wanted).map { abs(Int($0) - Int($1)) }.reduce(0, +) / shown.count
      }
      // The logo as drawn in the window is a few levels off the tile drawn here (7), another pick or mode 50+: the logo
      // is the one of the ten it's nearest to.
      @MainActor func logo(is icon: String, dark: Bool) -> Bool {
        guard let own = logoDiff(icon, dark: dark), own < 16 else { return false }
        return AppIconController.Choice.allCases.allSatisfy { other in
          [false, true].allSatisfy { mode in (other.rawValue == icon && mode == dark) || (logoDiff(other.rawValue, dark: mode) ?? .max) > own }
        }
      }
      @MainActor func clickCard(_ id: String) async throws {
        let f = try await ctx.visibleControl("preferences.appIcon.\(id)", in: w, "\(id) card", scrollingIn: "preferences.general.list")
        await E2EInput.click(at: NSPoint(x: f.midX, y: f.midY), in: w)
      }

      env.modals.present(.accountPreferences(.general))
      AppIconController.macIsDarkOverride = false
      try await clickCard("luna")
      try await ctx.waitUntil("Luna picked", timeout: 2) { icons.choice == .luna }
      try await ctx.waitUntil("Luna's Light picture on the Dock", timeout: 2) { dock(is: .luna, dark: false) }
      try await ctx.waitUntil("Luna's Light tile as the logo", timeout: 2) { logo(is: "luna", dark: false) }
      ctx.expect(app.machineDefaults.string(forKey: AppIconController.defaultsKey) == "luna", "kept for this Mac")
      ctx.capture(w, "preferences-app-icon-luna")
      // The Mac goes dark: the Dock gets its Dark picture. (What the Mac's change notification calls; posting that
      // notification would reach every app on the Mac.)
      AppIconController.macIsDarkOverride = true
      icons.apply()
      try await ctx.waitUntil("Luna's Dark picture on the Dock", timeout: 3) { dock(is: .luna, dark: true) }
      try await ctx.waitUntil("Luna's Dark tile as the logo", timeout: 2) { logo(is: "luna", dark: true) }
      // Dew: the bundle's own icon back (it follows Light and Dark by itself).
      try await clickCard("dew")
      try await ctx.waitUntil("Dew's own icon back", timeout: 2) {
        icons.choice == .dew && !dock(is: .luna, dark: true) && !dock(is: .luna, dark: false)
      }
      try await ctx.waitUntil("Dew's own Dark tile as the logo", timeout: 2) { logo(is: "dew", dark: true) }
    }

    s.test("settings: Fade icons of unloaded pages fades an unloaded page's icon; off, it shows in colour",
           requires: shell.union([.captures, .realEngine])) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let saved = app.preferences.onlyColorLoadedTabIcons
      defer {
        env.modals.dismiss()
        app.setBoolPreference(.onlyColorLoadedTabIcons, saved)
      }
      app.setBoolPreference(.onlyColorLoadedTabIcons, true)

      // A page whose icon is a green square, unloaded once it has its icon; another page is the current one.
      let green = E2ECapture.Pixel(hex: "16a34a")
      let t = try await ctx.workspace(d, "Prefs icons", tree: [("icon", []), ("other", [])],
                                      urls: [try ctx.fixture("/favicon/page", ["mode": "drawn", "color": "16a34a"]), try ctx.fixture("/nav/a.html")])
      let page = try ctx.unwrap(UUID(uuidString: t["icon"]).flatMap(app.library.tab(withID:)), "icon page")
      let other = try ctx.unwrap(UUID(uuidString: t["other"]).flatMap(app.library.tab(withID:)), "other page")
      app.actions.goToTab(page)
      try await ctx.waitUntil("the page drew its icon", timeout: 10) { page.liveState.faviconImage != nil && page.faviconURL?.scheme == "data" }
      app.actions.goToTab(other)
      try await ctx.waitUntil("the other page is current and loaded", timeout: 10) { other.liveState.loadState == .loaded(nil) }
      app.runtime.unload(page)
      ctx.expect(page.liveState.loadState == .notLoaded && page.faviconURL != nil, "the icon's page is unloaded and keeps its icon")

      // The icon's centre and, 4 pt left of the icon, what's behind it (the row's pill on the sidebar), from one capture
      // of the window. A top-level row's icon starts `tabContentInset` in from the row's edge (the table has no cell
      // spacing), centred on the row.
      var last: (icon: E2ECapture.Pixel, behind: E2ECapture.Pixel)?
      @MainActor func sample() -> (icon: E2ECapture.Pixel, behind: E2ECapture.Pixel)? {
        guard let row = d.e2eSidebarRowFrame(tabID: page.id.uuidString), let image = E2ECapture.windowImage(w) else { return nil }
        let scale = CGFloat(image.width) / w.frame.width, x = row.minX + Metrics.tabContentInset, y = w.frame.height - row.midY
        guard let icon = E2ECapture.pixel(image, atTopLeftPoint: CGPoint(x: x + Metrics.faviconSize / 2, y: y), scale: scale),
              let behind = E2ECapture.pixel(image, atTopLeftPoint: CGPoint(x: x - 4, y: y), scale: scale) else { return nil }
        last = (icon, behind)
        return last
      }
      // Faded and grey: drawn (it stands out from what's behind it), not the green, and hardly greener than what's
      // behind it. At 35 % the green would add about 34 to the green channel's lead; at saturation 0.2, about 6.
      @MainActor func faded() -> Bool {
        guard let s = sample() else { return false }
        let lead = { (p: E2ECapture.Pixel) in p.g - max(p.r, p.b) }
        let drawn = max(abs(s.icon.r - s.behind.r), abs(s.icon.g - s.behind.g), abs(s.icon.b - s.behind.b)) >= 12
        return drawn && !s.icon.close(to: green, tolerance: 40) && lead(s.icon) - lead(s.behind) < 18
      }
      @MainActor func clickSwitch(expecting on: Bool) async throws {
        env.modals.present(.accountPreferences(.advanced))
        try await ctx.clickSettingsSwitch("Fade icons of unloaded pages", on: "advanced", in: w)
        try await ctx.waitUntil("the preference is \(on ? "on" : "off")", timeout: 2) { app.preferences.onlyColorLoadedTabIcons == on }
        try await ctx.closePreferences(env, in: w)
      }

      // On (the default): the unloaded page's icon is faded and grey (opacity 0.35, saturation 0.2).
      ctx.expect(await ctx.poll(timeout: 3, interval: 0.1) { faded() }, "faded while on", "\(String(describing: last))")
      ctx.capture(w, "preferences-icons-faded")

      // Off: every icon in colour, the unloaded page's too; on again: faded again.
      try await clickSwitch(expecting: false)
      ctx.expect(await ctx.poll(timeout: 3, interval: 0.1) { sample()?.icon.close(to: green, tolerance: 24) == true }, "in colour while off",
                 "\(String(describing: last))")
      ctx.expect(page.liveState.loadState == .notLoaded, "…without loading the page")
      ctx.capture(w, "preferences-icons-colour")
      try await clickSwitch(expecting: true)
      ctx.expect(await ctx.poll(timeout: 3, interval: 0.1) { faded() }, "faded again while on", "\(String(describing: last))")
    }
  }
}

private extension E2EContext {
  /// Clicks a switch on the open Settings tab `page` (its `SettingsPage` id), scrolling the tab until the switch is in sight.
  func clickSettingsSwitch(_ id: String, on page: String, in w: NSWindow) async throws {
    let f = try await visibleControl("preferences.toggle.\(id)", in: w, "\(id) switch", scrollingIn: "preferences.\(page).list")
    await E2EInput.click(at: NSPoint(x: f.midX, y: f.midY), in: w)
  }

  /// Closes Preferences with its red button.
  func closePreferences(_ env: CommandEnvironment, in w: NSWindow) async throws {
    let close = try await visibleControl("preferences.close", in: w, "close button")
    await E2EInput.click(at: NSPoint(x: close.midX, y: close.midY), in: w)
    try await waitUntil("Preferences closed", timeout: 2) { env.modals.modal == nil }
  }
}
