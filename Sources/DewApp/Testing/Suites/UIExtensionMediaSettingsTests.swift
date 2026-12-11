#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// An extension's kept camera or microphone in Site settings (`ExtensionMediaEditor`): listed after the sites by its name
/// and icon, its settings Camera and Microphone only, edited there, and reached from its menu in Extensions.
extension UISuites {
  func addExtensionMediaSettingsTests(_ s: E2ESuite) {
    s.test("site settings: an extension's kept microphone is listed by its name, with Camera and Microphone only, changed there and from its menu in Extensions",
           timeout: 180, requires: [.shellDriver, .realEngine]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let system = try ctx.unwrap(app.extensions, "extensions system")
      let model = system.model
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let sites = try ctx.unwrap(app.commandSystem?.sitePreferences, "the site settings store")
      let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dew-e2e-media-\(UUID().uuidString)", isDirectory: true)
      let ids = ExtensionMediaSettingsIDs()
      ctx.onCleanup {
        PreferencesView.sheets(for: env)?.closeSheet()
        env.modals.dismiss()
        if let id = ids.id, let origin = URL(string: ExtensionMediaEditor.listKey(id)) {
          for kind in ExtensionMediaEditor.kinds { app.engine.setContentSetting(kind.contentSetting, origin: origin, value: .default, profile: .shared) }
          try? await model.uninstall(id)
        }
        model.dismissNewExtension()
        try? FileManager.default.removeItem(at: folder)
      }
      // A recorder-like extension with its own icon.
      try await ctx.waitUntil("Dew has the engine's list", timeout: 15) { ctx.engine.extensions.isInstalledListCurrent }
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let icons = try ctx.checkoutFile("Tests/Fixtures/extension/probe")
      for size in [16, 32, 48, 128] {
        try FileManager.default.copyItem(at: icons.appendingPathComponent("icon\(size).png"), to: folder.appendingPathComponent("icon\(size).png"))
      }
      try Data(#"{"manifest_version": 3, "name": "Meeting Recorder", "version": "1.0", "icons": {"16": "icon16.png", "32": "icon32.png", "48": "icon48.png", "128": "icon128.png"}}"#.utf8)
        .write(to: folder.appendingPathComponent("manifest.json"))
      let id = try await ctx.engine.extensions.loadUnpacked(at: folder)
      ids.id = id
      model.reloadInstalled()
      model.dismissNewExtension()
      try await ctx.waitUntil("Dew lists it", timeout: 10) { model.info(id) != nil }
      let origin = try ctx.unwrap(URL(string: ExtensionMediaEditor.listKey(id)), "the extension's origin")
      // Not listed, and no menu item, until it has a kept answer.
      ctx.expect(ExtensionMediaEditor.listed([try ctx.unwrap(model.info(id), "its info")], store: sites.store, engine: app.engine).isEmpty,
                 "nothing kept yet")
      // Its card's Always allow, kept for the extension's origin, as the engine holds it.
      app.engine.setContentSetting(.microphone, origin: origin, value: .allow, profile: .shared)

      // A tag is a probe view inside the view it marks.
      @MainActor func extensionRow() -> NSView? { E2EViewFrames.taggedView("sitePreferences.extension.\(id)", in: w)?.superview }
      @MainActor func settingsView() -> ExtensionMediaPreferencesView? {
        E2EViewFrames.taggedView("sitePreferences.extensionSettings", in: w)?.superview as? ExtensionMediaPreferencesView
      }
      @MainActor func openSheet() async throws {
        env.modals.present(.accountPreferences(.websiteSettings(.settings)))
        try await ctx.waitUntil("Settings open", timeout: 3) { PreferencesView.sheets(for: env) != nil }
        let list = SitePreferencesList(sites: sites, env: env, app: app, initialSelection: .defaultRow, showsTitle: false)
        var sheet = SettingsSheet(id: "siteSettings", kind: .panel(title: "Site settings", content: list, footer: nil))
        sheet.subtitle = "Default applies to every site you haven't changed."
        PreferencesView.sheets(for: env)?.present(sheet: sheet, animated: false)
        try await ctx.waitUntil("the sheet is up", timeout: 5) { E2EViewFrames.frame("preferences.sheet.siteSettings", in: w) != nil }
      }
      @MainActor func closeSheet() async throws {
        PreferencesView.sheets(for: env)?.closeSheet()
        try await ctx.waitUntil("the sheet closed", timeout: 3) { E2EViewFrames.frame("preferences.sheet.siteSettings", in: w) == nil }
      }

      try await ctx.step("Site settings lists it by its name, after the sites") {
        try await openSheet()
        try await ctx.waitUntil("its row", timeout: 5) { extensionRow() != nil }
        let row = try ctx.unwrap(extensionRow(), "its row")
        ctx.expectEqual(row.accessibilityLabel(), "Meeting Recorder", "its name, never its id")
        ctx.expect(!(row.accessibilityLabel() ?? "").contains(id), "no id on the row")
        try await E2EWindowHelpers.captureBothAppearances(ctx, w, "extension-media-settings-list", always: true)
      }

      try await ctx.step("Chosen: Camera and Microphone only, its microphone Allow") {
        let row = try ctx.unwrap(extensionRow(), "its row")
        let frame = row.convert(row.bounds, to: nil)
        await E2EInput.click(at: NSPoint(x: frame.midX, y: frame.midY), in: w)
        try await ctx.waitUntil("its settings", timeout: 3) { settingsView() != nil }
        let view = try ctx.unwrap(settingsView(), "its settings")
        let pickers = view.subviews.compactMap { $0 as? LazyPopUp }
        ctx.expectEqual(pickers.map { $0.accessibilityLabel() ?? "" }, ["Camera", "Microphone"], "no Zoom, Location, Notifications, Auto-Play or User agent")
        ctx.expectEqual(pickers.last?.titleOfSelectedItem, "Allow", "the kept Allow")
        ctx.expectEqual(pickers.first?.titleOfSelectedItem, "Ask me first", "its camera as Default gives")
        try await E2EWindowHelpers.captureBothAppearances(ctx, w, "extension-media-settings-chosen", always: true)
      }

      try await ctx.step("Ask me first clears the extension's own answer; the row stays while chosen, gone after") {
        let view = try ctx.unwrap(settingsView(), "its settings")
        let microphone = try ctx.unwrap(view.subviews.compactMap { $0 as? LazyPopUp }.last, "the Microphone picker")
        // The picker's own choice, as its menu gives it.
        microphone.picked?(1)
        try await ctx.waitUntil("the picker shows the choice", timeout: 3) { microphone.titleOfSelectedItem == "Ask me first" }
        let kept = app.engine.contentSetting(.microphone, origin: origin, profile: .shared)
        ctx.expect(kept != .allow && kept != .block, "nothing kept for the extension's origin", "\(kept)")
        await ctx.sleep(0.3)
        ctx.expect(extensionRow() != nil, "still listed while chosen")
        try await closeSheet()
        try await openSheet()
        await ctx.sleep(0.5)
        ctx.expect(extensionRow() == nil, "not listed with nothing kept")
        try await closeSheet()
        env.modals.dismiss()
      }

      try await ctx.step("Its menu in Extensions has Camera and microphone while it keeps an answer, opening Website settings on it") {
        let (before, _) = try await self.extensionTileMenu(ctx, app, name: "Meeting Recorder")
        ctx.expect(!before.items.contains { $0.title == "Camera and microphone" }, "no item with nothing kept")
        app.engine.setContentSetting(.camera, origin: origin, value: .block, profile: .shared)
        let (menu, _) = try await self.extensionTileMenu(ctx, app, name: "Meeting Recorder")
        let item = try ctx.unwrap(menu.items.first { $0.title == "Camera and microphone" }, "the item")
        let saved = app.preferences.colorScheme
        for scheme in [ColorSchemeSetting.light, .dark] {
          app.colorScheme = scheme
          await ctx.sleep(1.2)
          ExtensionMediaMenuShot.show(menu, in: w, ctx: ctx, name: "extension-media-settings-menu-\(scheme.rawValue)")
        }
        app.colorScheme = saved
        menu.performActionForItem(at: try ctx.unwrap(menu.items.firstIndex(of: item), "its index"))
        try await ctx.waitUntil("Website settings", timeout: 3) { env.modals.modal == .preferencesList(host: ExtensionMediaEditor.listKey(id)) }
        try await ctx.waitUntil("its settings, chosen", timeout: 3) { settingsView() != nil }
        let pickers = try ctx.unwrap(settingsView(), "its settings").subviews.compactMap { $0 as? LazyPopUp }
        ctx.expectEqual(pickers.first?.titleOfSelectedItem, "Never", "its kept camera Never")
        try await E2EWindowHelpers.captureBothAppearances(ctx, w, "extension-media-settings-from-menu", always: true)
        // Reset: both back to the Default row's.
        let reset = try ctx.unwrap(E2EViewFrames.frame("sitePreferences.extension.reset", in: w), "Reset")
        await E2EInput.click(at: NSPoint(x: reset.midX, y: reset.midY), in: w)
        try await ctx.waitUntil("nothing kept", timeout: 3) {
          app.engine.contentSetting(.camera, origin: origin, profile: .shared) != .block
        }
      }
    }

    // The whole way round, through the card that keeps the answer for the extension's origin, with the microphone
    // fixture. Skipped where that fixture isn't in the checkout.
    s.test("site settings: an extension's microphone always allowed from its card shows there, and Ask me first makes its page ask again",
           timeout: 180, requires: [.shellDriver, .realEngine]) { ctx in
      // Beside the probe fixture, which every checkout has.
      let fixture = try ctx.checkoutFile("Tests/Fixtures/extension/probe").deletingLastPathComponent().appendingPathComponent("mic")
      guard FileManager.default.fileExists(atPath: fixture.appendingPathComponent("manifest.json").path) else {
        try ctx.skip("needs the microphone extension fixture, Tests/Fixtures/extension/mic")
      }
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let sites = try ctx.unwrap(app.commandSystem?.sitePreferences, "the site settings store")
      await ctx.engine.extensions.refresh()
      let name = "Dew E2E Microphone"
      var ext = ctx.engine.extensions.installed.first { $0.name == name }
      if ext == nil {
        let id = try await ctx.engine.extensions.loadUnpacked(at: fixture)
        await ctx.engine.extensions.refresh()
        ext = ctx.engine.extensions.installed.first { $0.id == id }
      }
      let info = try ctx.unwrap(ext, "the microphone extension")
      app.extensions?.model.reloadInstalled()
      try await ctx.waitUntil("Dew lists it", timeout: 10) { app.extensions?.model.info(info.id) != nil }
      let origin = try ctx.unwrap(URL(string: ExtensionMediaEditor.listKey(info.id)), "its origin")
      app.engine.setContentSetting(.microphone, origin: origin, value: .default, profile: .shared)
      ctx.onCleanup {
        PreferencesView.sheets(for: env)?.closeSheet()
        env.modals.dismiss()
        app.runtime.forgetExtensionRow(info.id)
        app.engine.setContentSetting(.microphone, origin: origin, value: .default, profile: .shared)
      }
      let ids = try await ctx.workspace(d, "Extension microphone settings", tree: [("ext", [])], urls: [origin.appendingPathComponent("page.html")])
      let tabID = try ctx.unwrap(UUID(uuidString: ids["ext"]), "tab id")
      await d.e2eSelectTab(id: ids["ext"])
      let page = try await ctx.readyBrowser(d, w, ids["ext"], fixtureReady: false)
      try await ctx.waitForJS(page, "window.__result && window.__result.ready === true", timeout: 10)

      /// The page asks; Dew's card for it, once it's up.
      @MainActor func ask() async throws -> (modal: ModalPresenter.Modal, request: any MediaCaptureRequest) {
        _ = try await ctx.js(page, "(window.__ask(), true)", userGesture: true)
        var found: (ModalPresenter.Modal, any MediaCaptureRequest)?
        try await ctx.waitUntil("Dew's microphone card on the page", timeout: 10) {
          if let modal = PageCards.presenter(for: tabID).current, case .mediaCapture(let request, _, _) = modal { found = (modal, request); return true }
          return false
        }
        let (modal, request) = try ctx.unwrap(found, "the card's question")
        return (modal, request)
      }
      /// The card answered as its own button answers it: the question, then the card goes.
      @MainActor func answer(_ asked: (modal: ModalPresenter.Modal, request: any MediaCaptureRequest), always: Bool) {
        asked.request.respond(allowed: always ? asked.request.kinds : [], remember: always)
        PageCards.presenter(for: tabID).remove(id: asked.modal.id)
      }

      try await ctx.step("Always allow on its card: its row; Site settings lists it by name, its microphone Allow") {
        // The card's Always allow.
        answer(try await ask(), always: true)
        try await ctx.waitUntil("kept for the extension", timeout: 10) {
          !ExtensionMediaEditor.listed([info], store: sites.store, engine: app.engine).isEmpty
        }
        ctx.expectEqual(app.library.pagePreferencesArray.first { $0.host == info.id }?.microphone, .always, "the card's answer is its row")
        env.modals.present(.preferencesList(host: ExtensionMediaEditor.listKey(info.id)))
        try await ctx.waitUntil("its settings", timeout: 5) { E2EViewFrames.taggedView("sitePreferences.extensionSettings", in: w) != nil }
        ctx.expectEqual(E2EViewFrames.taggedView("sitePreferences.extension.\(info.id)", in: w)?.superview?.accessibilityLabel(), name, "its row, by name")
        let view = try ctx.unwrap(E2EViewFrames.taggedView("sitePreferences.extensionSettings", in: w)?.superview as? ExtensionMediaPreferencesView,
                                  "its settings")
        let microphone = try ctx.unwrap(view.subviews.compactMap { $0 as? LazyPopUp }.last, "the Microphone picker")
        ctx.expectEqual(microphone.titleOfSelectedItem, "Allow", "the card's Always allow")
        try await E2EWindowHelpers.captureBothAppearances(ctx, w, "extension-media-settings-after-card", always: true)
        microphone.picked?(1)
        env.modals.dismiss()
      }

      try await ctx.step("Its own page's Settings (the title bar's, the page menu's) is the extension's, by its name, never a site's for its id") {
        let tab = try ctx.unwrap(app.library.tab(withID: tabID), "its page")
        let rowsBefore = sites.store.sitePreferences.count
        // The page menu's item: titled by the extension's name.
        let menu = Menus.menu(TabRowMenu.items(for: tab, app: app))
        let item = try ctx.unwrap(menu.items.first { $0.title == "Settings for \(name)" }, "Settings for \(name) in its page menu")
        ctx.expect(!menu.items.contains { $0.title.contains(info.id) }, "no item names its id")
        menu.performActionForItem(at: try ctx.unwrap(menu.items.firstIndex(of: item), "its index"))
        try await ctx.waitUntil("its settings from the page menu", timeout: 5) {
          E2EViewFrames.taggedView("sitePreferences.extensionSettings", in: w) != nil
        }
        env.modals.dismiss()
        try await ctx.waitUntil("closed", timeout: 3) { E2EViewFrames.taggedView("sitePreferences.extensionSettings", in: w) == nil }
        // The title bar's "Settings for …" (its menu's item, without the menu).
        NotificationCenter.default.post(name: TitlePill.showSiteSettings, object: tabID)
        try await ctx.waitUntil("its settings from the title bar", timeout: 5) {
          E2EViewFrames.taggedView("sitePreferences.extensionSettings", in: w) != nil
        }
        ctx.expect(E2EViewFrames.frame("topbar.sitePreferences", in: w) == nil, "no site settings popover for its id")
        ctx.expectEqual(sites.store.sitePreferences.count, rowsBefore, "no site row made for its id")
        env.modals.dismiss()
      }

      try await ctx.step("Ask me first: its page asks again") {
        let asked = try await ask()
        ctx.expectEqual(asked.request.kinds, [.microphone], "asked again for the microphone")
        answer(asked, always: false)
      }
    }

    // Camera and microphone answers are shared by every workspace's profile: a card's lasting answer in a separate-cookies
    // workspace is its site's row, listed in Site settings, and the shared profile's pages follow it without asking.
    s.test("site settings: a site's microphone answered in a separate-cookies workspace applies in every workspace and shows in Site settings (Always allow, then Never)",
           timeout: 240, requires: [.shellDriver, .realEngine, .fixtures]) { ctx in
      try ctx.requireSystemMedia(["microphone"])
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let sites = try ctx.unwrap(app.commandSystem?.sitePreferences, "the site settings store")
      let fixtures = try ctx.unwrap(ctx.fixtures, "the fixture server")
      let gum = fixtures.url("/media/gum.html", ["video": "0", "audio": "1"])
      let host = try ctx.unwrap(SitePreferenceRules.mediaRowHost(of: gum), "its host")
      @MainActor func rows() -> [PagePreference] { app.library.pagePreferencesArray.filter { PagePreference.normalizedHost($0.host) == host } }
      /// The site's row gone, and with it what it wrote in every profile: the site asks again everywhere.
      @MainActor func forget() {
        for row in rows() { app.library.removePagePreference(row) }
        app.runtime.savedSiteSettings.refresh()
      }
      forget()
      let separate = try await ctx.workspace(d, "Separate microphone", tree: [("gum", [])], urls: [gum])
      let ws = try ctx.unwrap(UUID(uuidString: separate.ws).flatMap(app.library.workspace(withID:)), "workspace")
      let isolated = ProfileKind.isolated(id: separate.ws)
      ctx.onCleanup {
        PreferencesView.sheets(for: env)?.closeSheet()
        env.modals.dismiss()
        forget()
        app.actions.editWorkspace(ws, ownProfile: false, isPrivate: false, userInitiated: false)
        app.actions.deleteProfile(ws.id)
        await app.engine.deleteProfileData(isolated)
      }
      app.actions.editWorkspace(ws, ownProfile: true, userInitiated: false)
      let shared = try await ctx.workspace(d, "Shared microphone", tree: [("gum", [])], urls: [gum])

      /// The page's browser in `profile`, loaded.
      @MainActor func page(_ tree: E2ETree, _ name: String, in profile: ProfileKind) async throws -> (any BrowserHandle, UUID) {
        let tabID = try ctx.unwrap(UUID(uuidString: tree[name]), "\(name)'s id")
        let tab = try ctx.unwrap(app.library.tab(withID: tabID), name)
        await d.e2eSelectTab(id: tree[name])
        try await ctx.waitUntil("\(name) in \(profile)", timeout: 15) {
          app.runtime.browser(for: tab)?.profile == profile && tab.liveState.loadState == .loaded(nil)
        }
        let browser = try ctx.unwrap(app.runtime.browser(for: tab), "\(name)'s browser")
        try await ctx.waitForJS(browser, "window.__result && window.__result.status !== undefined", timeout: 10)
        return (browser, tabID)
      }
      /// The page asks for the microphone; its card when one shows within `wait`.
      @MainActor func ask(_ browser: any BrowserHandle, _ tabID: UUID, wait: TimeInterval) async throws -> (ModalPresenter.Modal, any MediaCaptureRequest)? {
        _ = try await ctx.js(browser, "(window.__result.gumOk = undefined, document.getElementById('start').click(), true)", userGesture: true)
        var found: (ModalPresenter.Modal, any MediaCaptureRequest)?
        _ = await ctx.poll(timeout: wait, interval: 0.1) {
          if let modal = PageCards.presenter(for: tabID).current, case .mediaCapture(let request, _, _) = modal { found = (modal, request) }
          return found != nil
        }
        return found
      }
      @MainActor func answered(_ browser: any BrowserHandle) async throws -> Bool {
        try await ctx.waitForJS(browser, "window.__result.gumOk !== undefined", timeout: 15)
        return try await ctx.js(browser, "window.__result.gumOk === true").bool == true
      }

      try await ctx.step("Always allow in the separate-cookies workspace: the site's row, listed in Site settings") {
        let (browser, tabID) = try await page(separate, "gum", in: isolated)
        let (modal, request) = try ctx.unwrap(try await ask(browser, tabID, wait: 10), "the card")
        request.respond(allowed: request.kinds, remember: true)
        PageCards.presenter(for: tabID).remove(id: modal.id)
        let got = try await answered(browser)
        ctx.expect(got, "the page gets the microphone")
        ctx.expectEqual(rows().first?.microphone, .always, "the card's answer is the site's row")
        ctx.expect(sites.listedHosts(thirdPartyCookiesBlockedEverywhere: false).contains(host), "listed in Site settings")
        env.modals.present(.accountPreferences(.websiteSettings(.settings)))
        try await ctx.waitUntil("Settings open", timeout: 3) { PreferencesView.sheets(for: env) != nil }
        let list = SitePreferencesList(sites: sites, env: env, app: app, initialSelection: .site(host), showsTitle: false)
        var sheet = SettingsSheet(id: "siteSettings", kind: .panel(title: "Site settings", content: list, footer: nil))
        sheet.subtitle = "Default applies to every site you haven't changed."
        PreferencesView.sheets(for: env)?.present(sheet: sheet, animated: false)
        try await ctx.waitUntil("the sheet is up", timeout: 5) { E2EViewFrames.frame("preferences.sheet.siteSettings", in: w) != nil }
        try await E2EWindowHelpers.captureBothAppearances(ctx, w, "shared-media-site-answered-on-card", always: true)
        PreferencesView.sheets(for: env)?.closeSheet()
        env.modals.dismiss()
      }

      try await ctx.step("The shared workspace's page gets it without asking") {
        let (browser, tabID) = try await page(shared, "gum", in: .shared)
        let card = try await ask(browser, tabID, wait: 3)
        ctx.expect(card == nil, "no card")
        let got = try await answered(browser)
        ctx.expect(got, "the microphone, as the row says")
      }

      try await ctx.step("Never allow in the separate-cookies workspace: the shared workspace's page is refused without asking") {
        forget()
        let (browser, tabID) = try await page(separate, "gum", in: isolated)
        let (modal, request) = try ctx.unwrap(try await ask(browser, tabID, wait: 10), "the card, asked again once the row went")
        request.respond(allowed: [], remember: true)
        PageCards.presenter(for: tabID).remove(id: modal.id)
        let got = try await answered(browser)
        ctx.expect(!got, "refused")
        ctx.expectEqual(rows().first?.microphone, .deny, "the card's Never is the site's row")
        let (sharedBrowser, sharedTab) = try await page(shared, "gum", in: .shared)
        let card = try await ask(sharedBrowser, sharedTab, wait: 3)
        ctx.expect(card == nil, "no card")
        let sharedGot = try await answered(sharedBrowser)
        ctx.expect(!sharedGot, "refused, as the row says")
      }
    }

    // An extension's answer is shared too: its offscreen recorder, which never asks, follows the shared row in a
    // separate-cookies workspace's profile.
    s.test("site settings: an extension's shared microphone answer reaches its offscreen recorder in a separate-cookies workspace",
           timeout: 180, requires: [.shellDriver, .realEngine]) { ctx in
      try ctx.requireSystemMedia(["microphone"])
      let fixture = try ctx.checkoutFile("Tests/Fixtures/extension/probe").deletingLastPathComponent().appendingPathComponent("mic")
      guard FileManager.default.fileExists(atPath: fixture.appendingPathComponent("manifest.json").path) else {
        try ctx.skip("needs the microphone extension fixture, Tests/Fixtures/extension/mic")
      }
      let (d, _) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let sites = try ctx.unwrap(app.commandSystem?.sitePreferences, "the site settings store")
      await ctx.engine.extensions.refresh()
      var ext = ctx.engine.extensions.installed.first { $0.name == "Dew E2E Microphone" }
      if ext == nil {
        let id = try await ctx.engine.extensions.loadUnpacked(at: fixture)
        await ctx.engine.extensions.refresh()
        ext = ctx.engine.extensions.installed.first { $0.id == id }
      }
      let info = try ctx.unwrap(ext, "the microphone extension")
      app.extensions?.model.reloadInstalled()
      // Active in every workspace, so a separate-cookies workspace's profile gets its copy.
      if let system = app.extensions { system.model.move(info.id, to: .global, from: system.currentWorkspaceID) }
      let origin = try ctx.unwrap(URL(string: ExtensionMediaEditor.listKey(info.id)), "its origin")
      let editor = ExtensionMediaEditor(extensionID: info.id, name: info.name, store: sites.store, engine: app.engine)
      let tree = try await ctx.workspace(d, "Separate recorder", tree: [("ext", [])], urls: [origin.appendingPathComponent("page.html")])
      let ws = try ctx.unwrap(UUID(uuidString: tree.ws).flatMap(app.library.workspace(withID:)), "workspace")
      let isolated = ProfileKind.isolated(id: tree.ws)
      ctx.onCleanup {
        app.runtime.forgetExtensionRow(info.id)
        app.engine.setContentSetting(.microphone, origin: origin, value: .default, profile: .shared)
        app.actions.editWorkspace(ws, ownProfile: false, isPrivate: false, userInitiated: false)
        app.actions.deleteProfile(ws.id)
        await app.engine.deleteProfileData(isolated)
      }
      // The shared answer: Always allow, in Site settings' entry (its row).
      editor.setPermission(.microphone, .always)
      app.actions.editWorkspace(ws, ownProfile: true, userInitiated: false)
      let tabID = try ctx.unwrap(UUID(uuidString: tree["ext"]), "its page's id")
      let tab = try ctx.unwrap(app.library.tab(withID: tabID), "its page")
      await d.e2eSelectTab(id: tree["ext"])
      try await ctx.waitUntil("its page in the workspace's own profile", timeout: 20) { app.runtime.browser(for: tab)?.profile == isolated }
      let page = try ctx.unwrap(app.runtime.browser(for: tab), "its page's browser")
      // The extension reaches that profile on its own, a moment later (its copy there): reloaded until its page runs.
      var ready = false
      for _ in 0..<12 where !ready {
        ready = await ctx.poll(timeout: 5, interval: 0.2) {
          (try? await ctx.js(page, "!!(window.__result && window.__result.ready === true)"))?.bool == true
        }
        if !ready { page.reload(ignoringCache: false) }
      }
      try ctx.require(ready, "its page runs in the workspace's own profile", "\(page.state.url?.absoluteString ?? "no address")")
      /// The offscreen recorder asks: whether it got the microphone, and what it heard.
      @MainActor func offscreen() async throws -> (ok: Bool?, brief: String) {
        _ = try await ctx.js(page, "(window.__result.offscreen = undefined, window.__offscreen(), true)")
        let result = try await ctx.waitForJS(page, "window.__result.offscreen", timeout: 20)
        return (result["ok"].bool, result.brief())
      }
      try await ctx.step("Always allow, shared: the recorder records there, with no card") {
        let result = try await offscreen()
        ctx.expect(result.ok == true, "the offscreen document gets the microphone", result.brief)
        var carded = false
        if case .mediaCapture? = PageCards.presenter(for: tabID).current { carded = true }
        ctx.expect(!carded, "no card")
      }
      try await ctx.step("Never, shared: the recorder is refused there") {
        editor.setPermission(.microphone, .deny)
        let result = try await offscreen()
        ctx.expect(result.ok == false, "refused", result.brief)
      }
    }
  }
}

private final class ExtensionMediaSettingsIDs { var id: String? }

/// The tile's menu on screen, captured while it shows, then closed (run from timers while it tracks, as the Developer
/// menu's captures).
@MainActor
private enum ExtensionMediaMenuShot {
  static func show(_ menu: NSMenu, in w: NSWindow, ctx: E2EContext, name: String) {
    let shot = ExtensionMediaMenuShotState()
    shot.read = {
      if let screen = w.screen { _ = ctx.captureScreen(screen, name) }
      menu.cancelTracking()
    }
    shot.close = { menu.cancelTracking() }
    let read = Timer(timeInterval: 0.6, repeats: false) { _ in MainActor.assumeIsolated { shot.read?() } }
    let safety = Timer(timeInterval: 5, repeats: false) { _ in MainActor.assumeIsolated { shot.close?() } }
    RunLoop.main.add(read, forMode: .common)
    RunLoop.main.add(safety, forMode: .common)
    _ = menu.popUp(positioning: nil, at: NSPoint(x: w.frame.midX, y: w.frame.midY), in: nil)
    read.invalidate()
    safety.invalidate()
  }
}

private final class ExtensionMediaMenuShotState: @unchecked Sendable {
  var read: (@MainActor () -> Void)?
  var close: (@MainActor () -> Void)?
}
