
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

    // A saved login's card crossfades its rows on a change of mode, on the fast snap (`expectMotion`). Cancel is
    // captured for comparison.
    // In front, in an active, key window: in background mode the pixel kit's Settings captures came out clear.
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
      let initialRow = try await E2EWindowHelpers.frameInAnyWindow(ctx, "passwords.row", timeout: 8)
      try await self.windowAtRest(ctx, "settings settled before row click", in: initialRow.window)
      let row = try await E2EWindowHelpers.frameInAnyWindow(ctx, "passwords.row", timeout: 2)
      await E2EInput.click(at: NSPoint(x: row.frame.midX, y: row.frame.midY), in: row.window)
      let initialEdit = try await E2EWindowHelpers.frameInAnyWindow(ctx, "passwords.detail.edit", timeout: 5)
      try await self.windowAtRest(ctx, "detail card settled before edit click", in: initialEdit.window)
      let edit = try await E2EWindowHelpers.frameInAnyWindow(ctx, "passwords.detail.edit", timeout: 2)
      try await ctx.expectMotion(edit.window, "pixel/settings/passwords/detail-edit", of: "passwords.detail", "the card's Edit", fade: .leaves) {
        await E2EInput.click(at: NSPoint(x: edit.frame.midX, y: edit.frame.midY), in: edit.window)
      }
      try await ctx.waitUntil("Cancel visible while editing", timeout: 3) { E2EViewFrames.frame("passwords.detail.cancel", in: edit.window) != nil }
      try await self.windowAtRest(ctx, "detail card settled in edit mode", in: edit.window)
      let cancel = try ctx.unwrap(E2EViewFrames.frame("passwords.detail.cancel", in: edit.window), "Cancel while editing")
      try await ctx.captureMotion(edit.window, "pixel/settings/passwords/detail-cancel", appearance: "light",
                                  frames: [0, 15, 30, 45, 60, 90, 120, 150, 200, 300]) {
        await E2EInput.click(at: NSPoint(x: cancel.midX, y: cancel.midY), in: edit.window)
      }
      try await ctx.waitUntil("Cancel gone after click", timeout: 3) { E2EViewFrames.frame("passwords.detail.cancel", in: edit.window) == nil }
      try await self.windowAtRest(ctx, "detail card settled after cancel", in: edit.window)
      ctx.expect(E2EViewFrames.frame("passwords.detail.cancel", in: edit.window) == nil, "Cancel puts the card back to reading")
    }

    // Another password manager's extension the default: Dew Keychain's logins don't fill, so Passwords & AutoFill leaves
    // its list out (no Passwords tab, search or "No saved passwords yet"); Addresses and Cards stay. Dew Keychain back as
    // the default brings the tab and its list back, and so does no password manager (Setup's and the chooser's pick, which
    // Settings' picker shows as Dew Keychain). Captured before the checks, so the same steps show the page as it was.
    // In front: Settings captures in background mode come out clear.
    s.test("settings: another password manager the default leaves Dew Keychain's list out of Passwords & AutoFill; Dew Keychain or no password manager brings it back",
           timeout: 90, requires: [.shellDriver, .foreground]) { ctx in
      let (_, w) = try await ctx.shell()
      try await ctx.env.ensureForeground(w)
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let extensions = try ctx.unwrap(app.commandSystem?.extensions, "extensions")
      let onePassword = try ctx.unwrap(ExtensionDefaults.passwordManagers.first { $0.name == "1Password" }, "1Password")
      // The engine's first listing hands a default that was never installed back to Dew Keychain: 1Password is a pick
      // only after it.
      try await ctx.waitUntil("the engine listed its extensions", timeout: 15) { extensions.model.isInstalledListCurrent }
      let (savedDefault, savedScheme) = (extensions.currentPasswordManager, app.preferences.colorScheme)
      extensions.model.setDefaultPasswordManager(ExtensionDefaults.builtIn)
      ctx.onCleanup {
        extensions.model.setDefaultPasswordManager(savedDefault)
        app.preferences.colorScheme = savedScheme
        app.updatePalette()
        while env.modals.modal != nil { env.modals.dismiss() }
      }
      @MainActor func view(_ id: String) -> NSView? {
        func find(_ v: NSView) -> NSView? {
          if v.accessibilityIdentifier() == id { return v }
          for s in v.subviews { if let f = find(s) { return f } }
          return nil
        }
        return NSApp.windows.lazy.filter(\.isVisible).compactMap { $0.contentView.flatMap(find) }.first
      }
      @MainActor func shows(_ id: String) -> Bool { view(id).map { !$0.isHiddenOrHasHiddenAncestor } ?? false }
      @MainActor func selected(_ id: String) -> Bool { (view(id) as? AutofillTab)?.isSelected == true }
      /// Dew Keychain's list (its search, saved logins and passkeys, or its empty line) is in Settings.
      @MainActor func passwordList() -> Bool {
        func find(_ v: NSView) -> Bool { v is PasswordManager || v.subviews.contains(where: find) }
        return NSApp.windows.contains { $0.isVisible && ($0.contentView.map(find) ?? false) }
      }

      env.autofillSection = .passwords
      env.modals.present(.accountPreferences(.passwordManager))
      _ = try await E2EWindowHelpers.frameInAnyWindow(ctx, "autofill.section.addresses", timeout: 8)
      ctx.expect(shows("autofill.section.passwords") && selected("autofill.section.passwords"), "Dew Keychain: Passwords, chosen")

      try await ctx.step("1Password the default: no Passwords tab or list; Addresses chosen, Cards beside it") {
        extensions.model.setDefaultPasswordManager(onePassword.id)
        for scheme in [ColorSchemeSetting.light, .dark] {
          app.preferences.colorScheme = scheme
          app.updatePalette()
          await ctx.sleep(1.0)
          ctx.capture(w, "settings-passwords-1password-\(scheme.rawValue)")
        }
        ctx.expect(!shows("autofill.section.passwords"), "no Passwords tab")
        ctx.expect(!passwordList(), "no search, saved logins or empty line")
        ctx.expect(shows("autofill.section.addresses") && selected("autofill.section.addresses"), "Addresses, chosen")
        ctx.expect(shows("autofill.section.cards"), "Cards")
      }

      try await ctx.step("Dew Keychain the default again: the Passwords tab and its list are back") {
        extensions.model.setDefaultPasswordManager(ExtensionDefaults.builtIn)
        try await ctx.waitUntil("the Passwords tab is back", timeout: 3) { shows("autofill.section.passwords") }
        ctx.expect(selected("autofill.section.passwords") && passwordList(), "chosen, its list shown, as it was")
      }

      try await ctx.step("No password manager the default: the Passwords tab and its list are back too") {
        extensions.model.setDefaultPasswordManager(onePassword.id)
        try await ctx.waitUntil("the Passwords tab is gone", timeout: 3) { !shows("autofill.section.passwords") }
        extensions.model.setDefaultPasswordManager(ExtensionDefaults.off)
        try await ctx.waitUntil("the Passwords tab is back", timeout: 3) { shows("autofill.section.passwords") }
        ctx.expect(selected("autofill.section.passwords") && passwordList(), "chosen, its list shown")
      }
    }

    // Settings under a colored Personal theme: the password, address and card lists sit on raised
    // glass at the panel's level, split by hairlines, their fields flat (design rules G12, G13), never on the theme's
    // frame color as a peach fill; what is chosen, on or acted on keeps the accent. Stills of each page, a picked login
    // with its card, a confirmation over Settings and the picked login in dark, in front (in background mode the pixel
    // kit's Settings captures came out clear).
    s.test("settings: pages stay neutral under a colored theme, containers on panel-level glass, the accent on choices and actions (stills)", timeout: 240,
           requires: [.shellDriver, .foreground, .captures]) { ctx in
      let (_, w) = try await ctx.shell()
      try await ctx.env.ensureForeground(w)
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let passwords = try ctx.unwrap(app.passwords, "passwords")
      if let extensions = app.commandSystem?.extensions, extensions.currentPasswordManager != ExtensionDefaults.builtIn {
        extensions.model.setDefaultPasswordManager(ExtensionDefaults.builtIn)
      }
      let host = "neutral-\(UUID().uuidString.prefix(6).lowercased()).example.com"
      _ = await passwords.importRows([.init(host: host, username: "jane@example.com", password: "correct-horse-1")])
      ctx.onCleanup {
        try? passwords.controller.store.delete(host: host, username: "jane@example.com")
        passwords.controller.storeDidChange()
      }
      let (scheme, theme) = (app.colorScheme, app.customTheme)
      ctx.onCleanup { app.customTheme = theme; app.colorScheme = scheme }
      app.customTheme = CustomTheme(dots: [.init(hue: 15, chroma: 0.8)], intensity: 0.2, appearance: .light)
      app.colorScheme = .custom
      ctx.onCleanup { while env.modals.modal != nil { env.modals.dismiss() } }
      for (category, name) in [(PreferencesCategory.general, "1-general"), (.websiteSettings(.settings), "2-websites"),
                               (.profiles, "3-profiles"), (.shortcuts, "4-shortcuts"), (.passwordManager, "5-passwords")] {
        while env.modals.modal != nil { env.modals.dismiss() }
        env.autofillSection = .passwords
        env.modals.present(.accountPreferences(category))
        try await ctx.waitUntil("Settings \(name) shown", timeout: 5) {
          E2EViewFrames.frame("preferences.close", in: w) != nil && env.modals.shownPreferencesCategory == category
        }
        try await self.windowAtRest(ctx, "Settings \(name) settled", in: w)
        ctx.capture(w, "settings-neutral/\(name)")
      }
      // The login picked: its row and its card.
      let row = try await E2EWindowHelpers.frameInAnyWindow(ctx, "passwords.row", timeout: 8)
      await E2EInput.click(at: NSPoint(x: row.frame.midX, y: row.frame.midY), in: row.window)
      _ = try await E2EWindowHelpers.frameInAnyWindow(ctx, "passwords.detail.edit", timeout: 5)
      try await self.windowAtRest(ctx, "passwords picked settled", in: w)
      ctx.capture(w, "settings-neutral/6-passwords-picked")
      // Its card in Edit: the fields typed in, the generator's plate beside the password.
      let edit = try await E2EWindowHelpers.frameInAnyWindow(ctx, "passwords.detail.edit", timeout: 5)
      await E2EInput.click(at: NSPoint(x: edit.frame.midX, y: edit.frame.midY), in: edit.window)
      _ = try await E2EWindowHelpers.frameInAnyWindow(ctx, "passwords.detail.cancel", timeout: 5)
      try await self.windowAtRest(ctx, "passwords editing settled", in: w)
      ctx.capture(w, "settings-neutral/9-passwords-editing")
      let cancel = try await E2EWindowHelpers.frameInAnyWindow(ctx, "passwords.detail.cancel", timeout: 5)
      await E2EInput.click(at: NSPoint(x: cancel.frame.midX, y: cancel.frame.midY), in: cancel.window)
      try await ctx.waitUntil("passwords cancel settled", timeout: 3) { E2EViewFrames.frame("passwords.detail.cancel", in: cancel.window) == nil }
      try await self.windowAtRest(ctx, "passwords reading settled", in: w)
      // Addresses with one open (its fields flat on its card).
      if let autofill = passwords.autofill {
        let home = SavedAddress(label: "Home", fullName: "Jane Appleseed", street: "12 Main St", city: "Springfield", region: "IL",
                                postcode: "62704", country: "US", phone: "+1 217 555 0100", email: "jane@example.com")
        _ = autofill.save(home)
        ctx.onCleanup { autofill.delete(home) }
        while env.modals.modal != nil { env.modals.dismiss() }
        env.autofillSection = .addresses
        env.modals.present(.accountPreferences(.passwordManager))
        try await ctx.waitUntil("Settings addresses shown", timeout: 5) { E2EViewFrames.frame("preferences.close", in: w) != nil }
        try await self.windowAtRest(ctx, "Settings addresses settled", in: w)
        if let address = try? await E2EWindowHelpers.frameInAnyWindow(ctx, "autofill.address.row.0", timeout: 5) {
          await E2EInput.click(at: NSPoint(x: address.frame.midX, y: address.frame.midY), in: address.window)
          try await self.windowAtRest(ctx, "address picked settled", in: w)
        }
        ctx.capture(w, "settings-neutral/10-address-picked")
      }
      // Pages with cards on cards and fields: Account, AI.
      for (category, name) in [(PreferencesCategory.account, "11-account"), (.dewAgent, "12-ai")] {
        while env.modals.modal != nil { env.modals.dismiss() }
        env.autofillSection = .passwords
        env.modals.present(.accountPreferences(category))
        try await ctx.waitUntil("Settings \(name) shown", timeout: 5) {
          E2EViewFrames.frame("preferences.close", in: w) != nil && env.modals.shownPreferencesCategory == category
        }
        try await self.windowAtRest(ctx, "Settings \(name) settled", in: w)
        ctx.capture(w, "settings-neutral/\(name)")
      }
      // Back to the picked login for the confirmation and dark stills.
      while env.modals.modal != nil { env.modals.dismiss() }
      env.autofillSection = .passwords
      env.modals.present(.accountPreferences(.passwordManager))
      try await ctx.waitUntil("Settings passwords shown", timeout: 5) { E2EViewFrames.frame("preferences.close", in: w) != nil }
      try await self.windowAtRest(ctx, "Settings passwords settled", in: w)
      let again = try await E2EWindowHelpers.frameInAnyWindow(ctx, "passwords.row", timeout: 8)
      await E2EInput.click(at: NSPoint(x: again.frame.midX, y: again.frame.midY), in: again.window)
      _ = try await E2EWindowHelpers.frameInAnyWindow(ctx, "passwords.detail.edit", timeout: 5)
      try await self.windowAtRest(ctx, "passwords picked again settled", in: w)
      // A confirmation over Settings as it is today ("Preferences changed"), closed unanswered.
      if let sheets = PreferencesView.sheets(for: env) {
        sheets.ask("preferencesChanged", AlertCatalog.preferencesChangedQuestion(env: env))
        try await ctx.waitUntil("confirmation sheet shown", timeout: 3) { sheets.shownSheet != nil }
        try await self.windowAtRest(ctx, "confirmation sheet settled", in: w)
        ctx.capture(w, "settings-neutral/8-confirmation")
        sheets.closeSheet()
        try await ctx.waitUntil("confirmation sheet closed", timeout: 3) { sheets.shownSheet == nil }
        try await self.windowAtRest(ctx, "confirmation sheet dismissed", in: w)
      }
      // The same in the theme's dark appearance, Settings still open (the levels' order in dark).
      app.customTheme = CustomTheme(dots: [.init(hue: 15, chroma: 0.8)], intensity: 0.2, appearance: .dark)
      try await self.waitAppearance(ctx, in: w, dark: true)
      ctx.capture(w, "settings-neutral/7-passwords-picked-dark")
    }

    s.test("suspension: a typed form survives blur and a background suspension pass while an eligible control unloads",
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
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
      // Past "Unload after" since they were left (the wait counts from leaving a page, not from its last use).
      app.runtime.runSuspensionPass(now: Date().addingTimeInterval(app.preferences.pageUnloadDelay.seconds + 60))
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

      // Settings › Appearance › "Always show the top bar" off: the top bar floats (auto-hides).
      env.modals.present(.accountPreferences(.appearance))
      try await ctx.clickSettingsSwitch("Always show the top bar", on: "appearance", in: w)
      try await ctx.waitUntil("top bar auto-hides", timeout: 2) { app.preferences.enableAutoHideTopBar && app.layout.autoHideTopBar }
      try await ctx.clickSettingsSwitch("Always show the top bar", on: "appearance", in: w)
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

    // Site settings' list scrolled under a still pointer: AppKit tells no row it moved under or out from under the
    // pointer, so the list does. The row now under the pointer lights and the one that moved away doesn't stay lit.
    s.test("settings: Site settings' list lights the row under a still pointer after a scroll", requires: shell) { ctx in
      let (_, w) = try await ctx.shell()
      guard ctx.canUseRealInput(w) else { try ctx.skip("needs the real pointer (a front run with Dew in front)") }
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let sites = try ctx.unwrap(app.commandSystem?.sitePreferences, "the site settings store")
      let added = (0..<24).map { PagePreference(host: String(format: "e2e-hover-%02d.example", $0)) }
      for preference in added { sites.store.add(preference) }
      defer {
        PreferencesView.sheets(for: env)?.closeSheet()
        env.modals.dismiss()
        for preference in added { sites.store.remove(preference) }
      }
      env.modals.present(.accountPreferences(.websiteSettings(.settings)))
      try await ctx.waitUntil("Settings open", timeout: 3) { PreferencesView.sheets(for: env) != nil }
      let list = SitePreferencesList(sites: sites, env: env, app: app, initialSelection: .defaultRow, showsTitle: false)
      PreferencesView.sheets(for: env)?.present(sheet: SettingsSheet(id: "siteSettings", kind: .panel(title: "Site settings", content: list,
                                                                                                         footer: nil)), animated: false)
      func rows(in view: NSView) -> [SitePreferenceRow] {
        view.subviews.flatMap { ($0 as? SitePreferenceRow).map { [$0] } ?? rows(in: $0) }
      }
      // The rows on screen, read fresh each time: the list rebuilds as the store's changes reach it.
      @MainActor func shown() -> [SitePreferenceRow] {
        rows(in: list).filter { $0.window === w && !$0.isHiddenOrHasHiddenAncestor && $0.bounds.height > 0 }
      }
      // Whole inside the list's clip (a row's own visibleRect counts rows scrolled out of sight here too).
      @MainActor func whole(_ row: SitePreferenceRow) -> Bool {
        guard let clip = row.enclosingScrollView?.contentView else { return false }
        return clip.convert(clip.bounds, to: nil).insetBy(dx: -0.5, dy: -0.5).contains(row.convert(row.bounds, to: nil))
      }
      @MainActor func middle(_ row: NSView) -> NSPoint {
        let frame = row.convert(row.bounds, to: nil)
        return NSPoint(x: frame.midX, y: frame.midY)
      }
      // Read from where the real pointer is, as the list reads it.
      @MainActor func underPointer() -> [SitePreferenceRow] {
        let pointer = w.mouseLocationOutsideOfEventStream
        return shown().filter { $0.bounds.contains($0.convert(pointer, from: nil)) }
      }
      @MainActor func lit() -> [SitePreferenceRow] { shown().filter { $0.hovering } }
      try await ctx.waitUntil("the sheet is up with its sites", timeout: 5) {
        E2EViewFrames.frame("preferences.sheet.siteSettings", in: w) != nil && shown().count > added.count
      }
      try await self.windowAtRest(ctx, "site settings sheet settled", in: w)
      // A whole row a few down the list: the pointer rests on its middle.
      let start = try ctx.unwrap(shown().filter(whole).dropFirst(3).first, "a whole row a few down")
      await E2EInput.hover(to: middle(start), in: w)
      try await ctx.waitUntil("the row under the pointer is lit", timeout: 3) { start.hovering }
      // Two rows' worth under the still pointer (it lands mid-row): the row now under it lights, and only it.
      @MainActor func scrollTwoRows() async throws -> SitePreferenceRow {
        let before = underPointer().first
        E2EInput.scroll(dy: -start.bounds.height * 2, at: w.mouseLocationOutsideOfEventStream, in: w)
        _ = await ctx.poll(timeout: 2) {
          let u = underPointer()
          return u.count == 1 && u[0] !== before
        }
        try await self.windowAtRest(ctx, "site settings scroll settled", in: w)
        _ = await ctx.poll(timeout: 0.3) { underPointer().first?.hovering == true }
        let under = underPointer()
        try ctx.require(under.count == 1 && under[0] !== before, "the list scrolled another row under the pointer")
        ctx.expect(under[0].hovering, "the row now under the still pointer is lit")
        ctx.expect(lit().count == 1, "one row lit", "\(lit().count)")
        return under[0]
      }
      let first = try await scrollTwoRows()
      ctx.expect(!start.hovering, "the row that moved away isn't lit")
      ctx.capture(w, "preferences-site-settings-hover-after-scroll")
      // From a row a scroll lit, straight to another row: only that one is lit.
      let other = try ctx.unwrap(shown().filter(whole).first { $0 !== first && abs(middle($0).y - middle(first).y) > 2 * $0.bounds.height },
                                 "another whole row")
      await E2EInput.hover(to: middle(other), in: w)
      try? await ctx.waitUntil("only the row the pointer moved to is lit", timeout: 3) { other.hovering && lit().count == 1 }
      ctx.expect(other.hovering, "the row the pointer moved to is lit")
      ctx.expect(lit().count == 1, "only it is lit", "\(lit().count) lit")
      // From a row a scroll lit, straight off the list: none is lit.
      _ = try await scrollTwoRows()
      let sheet = try ctx.unwrap(E2EViewFrames.frame("preferences.sheet.siteSettings", in: w), "the sheet")
      await E2EInput.hover(to: NSPoint(x: sheet.midX, y: sheet.maxY + 20), in: w)
      try? await ctx.waitUntil("off the list, no row is lit", timeout: 3) { lit().isEmpty }
      ctx.expect(lit().isEmpty, "off the list, no row is lit", "\(lit().count) lit")
    }

    // The switch applies at once (Chrome's cookie_controls_mode is live), so it asks for no restart.
    s.test("settings: Third-party cookies applies at once, with no restart question", requires: shell) { ctx in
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
      // The question was presented in the switch's own setter, so it would be up by now.
      try ctx.require(E2EViewFrames.frame("modal.button.Later", in: w) == nil, "no \"Preferences changed\" question")
      try ctx.require(env.modals.modal == .accountPreferences(.websiteSettings(.settings)), "Settings › Websites stays")
      ctx.capture(w, "preferences-third-party-cookies-no-restart")
    }

    // Settings is 620 pt tall: a short window moves it up and makes it shorter (`SettingsModalRoom`), and its page list
    // scrolls too. Each window: the card inside it, every page's row reached in the list by the wheel and clicked, and
    // each page scrolled to its end with that end in sight. The tall window keeps it where it was.
    s.test("settings: in a short window Settings stays inside it; the page list and every page scroll to their last row",
           requires: shell) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let frame = w.frame
      let scheme = app.colorScheme
      defer {
        env.modals.dismiss()
        w.setFrame(frame, display: true)
        app.colorScheme = scheme
      }
      @MainActor func descendants(of view: NSView) -> [NSView] { view.subviews.flatMap { [$0] + descendants(of: $0) } }
      for height in [860, 680, Metrics.windowMinSize.height] as [CGFloat] {
        try await ctx.step("a \(Int(height)) pt window") {
          env.modals.dismiss()
          let size = w.frameRect(forContentRect: NSRect(x: 0, y: 0, width: max(frame.width, 1000), height: height)).size
          w.setFrame(NSRect(x: frame.minX, y: frame.maxY - size.height, width: size.width, height: size.height), display: true)
          try await ctx.waitUntil("window content height \(Int(height))", timeout: 3) {
            abs((w.contentView?.bounds.height ?? 0) - height) < 1
          }
          try await self.windowAtRest(ctx, "window resized to \(Int(height)) pt", in: w)
          let content = try ctx.unwrap(w.contentView, "the window's content")
          try ctx.require(abs(content.bounds.height - height) < 1, "the window's content is \(Int(height)) pt (\(Int(content.bounds.height)))")
          env.modals.present(.accountPreferences(.general))
          try await ctx.waitUntil("Settings shown", timeout: 5) { E2EViewFrames.frame("preferences.close", in: w) != nil }
          try await self.windowAtRest(ctx, "Settings shown in \(Int(height)) pt window", in: w)
          let settings = try ctx.unwrap(descendants(of: content).first { $0 is PreferencesView }, "Settings' view")
          let card = settings.convert(settings.bounds, to: nil)
          ctx.log("Settings \(Int(card.minY))–\(Int(card.maxY)) pt (window coordinates) in a \(Int(height)) pt window")
          ctx.expect(card.minY >= 19 && card.maxY <= height,
                     "the card inside the window, 20 pt over its bottom (\(Int(card.minY))–\(Int(card.maxY)) of \(Int(height)))")
          if height >= 860 {
            ctx.expect(abs(card.height - PreferencesView.height) < 1, "a tall window keeps Settings' own height (\(Int(card.height)))")
          }
          for (name, look) in [("light", ColorSchemeSetting.light), ("dark", .dark)] {
            app.colorScheme = look
            try await self.waitAppearance(ctx, in: w, dark: look == .dark)
            ctx.capture(w, "settings-in-\(Int(height))pt-window-\(name)")
          }
          app.colorScheme = scheme

          let categories = PreferencesCategory.allCases.filter { E2EViewFrames.frame("preferences.category.\($0.name)", in: w) != nil }
          try ctx.require(categories.count >= 10, "the page list's rows (\(categories.count))")
          for category in categories {
            // Scrolled into sight in the list's own scroll view (`scrollViewport`), when it has to be.
            let row = try await ctx.visibleControl("preferences.category.\(category.name)", in: w, "\(category.name)'s row in the list")
            ctx.expect(row.minY >= card.minY && row.maxY <= card.maxY, "\(category.name)'s row in sight on the card")
            await E2EInput.click(at: NSPoint(x: row.midX, y: row.midY), in: w)
            try await ctx.waitUntil("\(category.name)'s page", timeout: 3) { env.modals.shownPreferencesCategory == category }
            try await self.windowAtRest(ctx, "\(category.name)'s page settled", in: w)
            // The page's own scroll view: the biggest one shown on the page's side.
            let scrolls = descendants(of: settings).compactMap { $0 as? NSScrollView }.filter {
              !$0.isHiddenOrHasHiddenAncestor && $0.convert($0.bounds, to: settings).minX > PreferencesView.listWidth
            }
            let page = try ctx.unwrap(scrolls.max { $0.bounds.height * $0.bounds.width < $1.bounds.height * $1.bounds.width },
                                      "\(category.name)'s page")
            let viewport = page.contentView.convert(page.contentView.bounds, to: nil)
            if category == .passwordManager { ctx.capture(w, "settings-in-\(Int(height))pt-window-passwords") }
            for _ in 0..<120 {
              let clip = page.contentView.bounds, document = page.documentView?.frame.height ?? 0
              // A page can still grow as it comes in: its end once it stays the end.
              if clip.maxY >= document - 1,
                 !(await ctx.poll(timeout: 0.3) { page.contentView.bounds.maxY < (page.documentView?.frame.height ?? 0) - 1 }) { break }
              let beforeY = clip.maxY
              E2EInput.scroll(dy: -300, at: NSPoint(x: viewport.midX, y: viewport.midY), in: w)
              _ = await ctx.poll(timeout: 0.08, interval: 0.01) {
                abs(page.contentView.bounds.maxY - beforeY) >= 40 || page.contentView.bounds.maxY >= document - 1
              }
            }
            try await self.waitViewAtRest(ctx, "\(category.name)'s page scroll settled") { page }
            let clip = page.contentView.bounds, document = page.documentView?.frame.height ?? 0
            ctx.expect(clip.maxY >= document - 1, "\(category.name)'s page scrolls to its end (\(Int(clip.maxY)) of \(Int(document)) pt)")
            let shown = page.contentView.convert(page.contentView.bounds, to: nil)
            ctx.expect(shown.minY >= 0 && shown.maxY <= height,
                       "\(category.name)'s page, its end included, inside the window (\(Int(shown.minY))–\(Int(shown.maxY)))")
            if category == .passwordManager { ctx.capture(w, "settings-in-\(Int(height))pt-window-passwords-end") }
          }
          ctx.capture(w, "settings-in-\(Int(height))pt-window-last-page-end")
        }
      }
      // Still in the shortest window: Settings opened straight to a page low in the list shows that page's row, whole,
      // with no scrolling of the list first.
      for category in [PreferencesCategory.advanced, .profiles] {
        try await ctx.step("a \(Int(Metrics.windowMinSize.height)) pt window, Settings opened on \(category.name)") {
          env.modals.dismiss()
          try await ctx.waitUntil("Settings closed", timeout: 3) { E2EViewFrames.frame("preferences.close", in: w) == nil }
          env.modals.present(.accountPreferences(category))
          try await ctx.waitUntil("Settings shown", timeout: 5) { E2EViewFrames.frame("preferences.close", in: w) != nil }
          try await self.windowAtRest(ctx, "Settings opened on \(category.name) settled", in: w)
          let id = "preferences.category.\(category.name)"
          let row = try ctx.unwrap(E2EViewFrames.frame(id, in: w), "\(category.name)'s row")
          let shown = E2EViewFrames.visibleFrame(id, in: w)
          ctx.expect((shown?.height ?? 0) >= row.height - 0.5,
                     "\(category.name)'s row whole in the list (\(Int(shown?.height ?? 0)) of \(Int(row.height)) pt shown)")
          // Inside the list's visible part, not under its overlay scroller's ends (window coordinates: up from the bottom).
          let list = try ctx.unwrap(E2EViewFrames.scrollViewport(id, in: w), "the list's visible part")
          ctx.expect(row.minY >= list.minY + 4 - 0.5 && row.maxY <= list.maxY - 4 + 0.5,
                     "\(category.name)'s row 4 pt clear of the list's ends (\(Int(row.minY - list.minY)) pt over its bottom)")
          ctx.capture(w, "settings-in-\(Int(Metrics.windowMinSize.height))pt-window-opened-on-\(category.name)")
        }
      }
    }

    // Settings › Passwords & AutoFill's three lists (Passwords, Addresses, Cards), each with one item, light: their cards
    // sit the same way under their toolbars (a search field or Cards' caption, and a 32 pt +), with the same top, frame,
    // corner and bottom, and their headers and rows the same distance into the card, so switching tabs moves nothing but
    // the words.
    s.test("settings: the three AutoFill lists lay out their cards alike", requires: shell) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let content = try ctx.unwrap(w.contentView, "the window's content")
      let passwords = try ctx.unwrap(app.passwords, "passwords")
      let autofill = try ctx.unwrap(passwords.autofill, "autofill")
      try ctx.require(PasswordsSystem.usesTestStore, "the test's own password store")
      if let extensions = app.commandSystem?.extensions, extensions.currentPasswordManager != ExtensionDefaults.builtIn {
        extensions.model.setDefaultPasswordManager(ExtensionDefaults.builtIn)
      }
      let scheme = app.colorScheme
      app.colorScheme = .light
      ctx.onCleanup { app.colorScheme = scheme }
      try passwords.controller.store.save(host: "lists-alike.example", username: "jane@example.com", password: "e2e-lists-alike", label: "")
      passwords.controller.storeDidChange()
      let address = SavedAddress(label: "Home", fullName: "Jane Appleseed", street: "12 Main St", city: "Springfield", region: "IL",
                                 postcode: "62704", country: "US")
      _ = autofill.save(address)
      let card = SavedCard(number: "4242424242424242", nickname: "Everyday", expMonth: 4, expYear: 2028)
      _ = autofill.save(card, secret: CardSecret(number: "4242424242424242", nameOnCard: "Jane Appleseed"))
      ctx.onCleanup {
        while env.modals.modal != nil { env.modals.dismiss() }
        try? passwords.controller.store.delete(host: "lists-alike.example", username: "jane@example.com")
        passwords.controller.storeDidChange()
        autofill.delete(address)
        autofill.delete(card)
      }
      @MainActor func descendants(of view: NSView) -> [NSView] { view.subviews.flatMap { [$0] + descendants(of: $0) } }
      var looks: [(String, AutofillListLook)] = []
      ctx.onCleanup { env.autofillSection = .passwords }
      for section in AutofillSection.allCases {
        while env.modals.modal != nil { env.modals.dismiss() }
        // Passwords and Cards share one unlock: open, so each shows its list rather than its lock.
        let unlocked = await passwords.unlockManager(reason: "e2e")
        try ctx.require(unlocked, "the lists unlocked")
        env.autofillSection = section
        env.modals.present(.accountPreferences(.passwordManager))
        try await ctx.waitUntil("Settings shown with \(section.title) rows", timeout: 5) {
          guard E2EViewFrames.frame("preferences.close", in: w) != nil,
                let page = descendants(of: content).first(where: { $0 is PasswordsPage }),
                let manager = descendants(of: page).first(where: { $0 is PasswordManager || $0 is AddressManager || $0 is CardManager })
          else { return false }
          let visible = descendants(of: manager).filter { !$0.isHiddenOrHasHiddenAncestor }
          return visible.contains { $0 is CredentialRow || $0 is AddressRow }
        }
        try await self.windowAtRest(ctx, "\(section.title) list settled", in: w)
        let page = try ctx.unwrap(descendants(of: content).first { $0 is PasswordsPage }, "the Passwords page")
        let manager = try ctx.unwrap(descendants(of: page).first { $0 is PasswordManager || $0 is AddressManager || $0 is CardManager },
                                     "the \(section.title) list")
        let all = descendants(of: manager).filter { !$0.isHiddenOrHasHiddenAncestor }
        // Window coordinates: y up.
        func frame(_ v: NSView) -> NSRect { v.convert(v.bounds, to: nil) }
        // The card: the view clipping the list to its rounded corners.
        let cardView = try ctx.unwrap(all.first { $0 is PasswordsFlipped && !($0 is PasswordsHeaderBack) && ($0.layer?.masksToBounds ?? false) },
                                      "its card")
        let header = try ctx.unwrap(all.first { ($0 as? NSTextField)?.stringValue.hasPrefix("Saved ") ?? false }, "its header")
        let row = try ctx.unwrap(all.first { $0 is CredentialRow || $0 is AddressRow }, "its row")
        let (m, c) = (frame(manager), frame(cardView))
        let look = AutofillListLook(top: m.maxY - c.maxY, left: c.minX - m.minX, width: c.width, bottom: c.minY - m.minY,
                        radius: cardView.layer?.cornerRadius ?? 0, header: frame(header).minX - c.minX, row: frame(row).minX - c.minX)
        ctx.log("\(section.title): top \(look.top), card x \(look.left) w \(look.width), bottom \(look.bottom), r \(look.radius), "
                + "header \(look.header) in, row \(look.row) in")
        looks.append((section.title, look))
        ctx.capture(w, "autofill-lists-alike-\(section.title.lowercased())-light")
      }
      if let (firstName, first) = looks.first {
        for (name, look) in looks.dropFirst() {
          ctx.expect(look.matches(first), "\(name)'s card lies as \(firstName)'s does (\(look) vs \(first))")
        }
      }
    }

    // Settings › Passwords & AutoFill: the password manager picker and the tabs over the chosen list, which ends 10 pt
    // above the page's bottom. In Settings' own 560 pt page as before; in the one a 380 pt window leaves it, the list
    // keeps room for its toolbar, header and two logins and the page scrolls to its end (it had no room left). Then in
    // Settings itself in a 380 pt window: with three logins, and locked.
    s.test("settings: Passwords & AutoFill in a short page keeps room for its list and scrolls to it", requires: shell) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let content = try ctx.unwrap(w.contentView, "the window's content")
      let passwords = try ctx.unwrap(app.passwords, "passwords")
      try ctx.require(PasswordsSystem.usesTestStore, "the test's own password store")
      @MainActor func descendants(of view: NSView) -> [NSView] { view.subviews.flatMap { [$0] + descendants(of: $0) } }
      // Three mock logins, so the list has rows to show.
      let logins = [("short-page-1.example", "ada@example.com"), ("short-page-2.example", "grace@example.com"),
                    ("short-page-3.example", "alan@example.com")]
      for (host, user) in logins { try passwords.controller.store.save(host: host, username: user, password: "e2e-short-page", label: "") }
      passwords.controller.storeDidChange()
      ctx.onCleanup {
        for (host, user) in logins { try? passwords.controller.store.delete(host: host, username: user) }
        passwords.controller.storeDidChange()
      }
      // The logins' rows wholly in sight, over the fade on the scroll view's last 24 pt (window coordinates: up from the
      // bottom).
      @MainActor func wholeRows(in root: NSView, visible: NSRect) -> Int {
        descendants(of: root).filter { $0 is CredentialRow && !$0.isHiddenOrHasHiddenAncestor }.filter {
          let f = $0.convert($0.bounds, to: nil)
          return f.minY >= visible.minY + 24 - 0.5 && f.maxY <= visible.maxY + 0.5
        }.count
      }
      for height in [560, PasswordsPage.smallestPageHeight] as [CGFloat] {
        try await ctx.step("a \(Int(height)) pt page") {
          let page = PasswordsPage(app: app, env: env)
          page.frame = CGRect(x: 360, y: 40, width: 671, height: height)
          content.addSubview(page)
          defer { page.removeFromSuperview() }
          page.layoutSubtreeIfNeeded()
          try await ctx.waitUntil("passwords list shown", timeout: 3) {
            descendants(of: page).contains { $0 is PasswordManager }
          }
          try await self.waitViewAtRest(ctx, "passwords page \(Int(height)) pt settled") { page }
          let manager = try ctx.unwrap(descendants(of: page).first { $0 is PasswordManager }, "the passwords list")
          let shown = page.convert(page.bounds, to: nil)
          let list = manager.convert(manager.bounds, to: page)
          ctx.log("the list \(Int(list.minY))–\(Int(list.maxY)) in a \(Int(height)) pt page")
          if height >= 560 {
            ctx.expect(abs(list.maxY - (height - 10)) < 1, "the list ends 10 pt above the page's bottom (\(Int(list.maxY)))")
            ctx.expect(manager.enclosingScrollView.map { ($0.documentView?.frame.height ?? 0) <= $0.contentView.bounds.height + 0.5 } ?? true,
                       "a page that fits doesn't scroll")
            ctx.capture(w, "passwords-page-\(Int(height))pt")
            return
          }
          ctx.expect(list.height >= 200, "the list keeps room for its toolbar, header and two logins (\(Int(list.height)) pt)")
          let scroll = try ctx.unwrap(manager.enclosingScrollView, "the page's own scroll view")
          ctx.capture(w, "passwords-page-\(Int(height))pt")
          for _ in 0..<20 {
            let clip = scroll.contentView.bounds, document = scroll.documentView?.frame.height ?? 0
            if clip.maxY >= document - 1 { break }
            let beforeY = clip.maxY
            E2EInput.scroll(dy: -300, at: NSPoint(x: shown.midX, y: shown.midY), in: w)
            _ = await ctx.poll(timeout: 0.08, interval: 0.01) {
              scroll.contentView.bounds.maxY != beforeY || scroll.contentView.bounds.maxY >= document - 1
            }
          }
          try await self.waitViewAtRest(ctx, "passwords page scroll settled") { scroll }
          // The whole list, its toolbar included, in what the page's scroll view shows.
          let end = manager.convert(manager.bounds, to: nil)
          let visible = scroll.contentView.convert(scroll.contentView.bounds, to: nil)
          ctx.expect(end.minY >= visible.minY - 0.5 && end.maxY <= visible.maxY + 0.5,
                     "scrolled to its end, the whole list is in sight (\(Int(end.minY))–\(Int(end.maxY)) of \(Int(visible.minY))–\(Int(visible.maxY)))")
          let rows = wholeRows(in: manager, visible: visible)
          ctx.expect(rows >= 2, "two logins whole over the fade (\(rows))")
          ctx.capture(w, "passwords-page-\(Int(height))pt-scrolled")
        }
      }

      // In Settings in the smallest window: the page scrolled to its end by the wheel over its top (the picker's card;
      // over the list, the wheel scrolls the list).
      let frame = w.frame
      let savedAuthenticator = passwords.authenticator
      defer {
        env.modals.dismiss()
        passwords.authenticator = savedAuthenticator
        w.setFrame(frame, display: true)
      }
      let height = Metrics.windowMinSize.height
      let size = w.frameRect(forContentRect: NSRect(x: 0, y: 0, width: max(frame.width, 1000), height: height)).size
      w.setFrame(NSRect(x: frame.minX, y: frame.maxY - size.height, width: size.width, height: size.height), display: true)
      try await self.windowAtRest(ctx, "smallest window resized", in: w)
      for locked in [false, true] {
        try await ctx.step("a \(Int(height)) pt window, Settings › Passwords \(locked ? "locked" : "with three logins")") {
          env.modals.dismiss()
          try await ctx.waitUntil("Settings closed", timeout: 3) { E2EViewFrames.frame("preferences.close", in: w) == nil }
          if locked {
            // As the pixel suite does: the unlock it asks for on opening is refused, so the lock stays.
            passwords.authenticator = FlatButtonsRefusingAuthenticator()
            passwords.managerUnlock.lock()
          }
          env.autofillSection = .passwords
          env.modals.present(.accountPreferences(.passwordManager))
          try await ctx.waitUntil("Settings shown with passwords \(locked ? "lock" : "rows")", timeout: 5) {
            guard E2EViewFrames.frame("preferences.close", in: w) != nil,
                  let page = descendants(of: content).first(where: { $0 is PasswordsPage }),
                  let manager = descendants(of: page).first(where: { $0 is PasswordManager })
            else { return false }
            let views = descendants(of: manager)
            return locked ? views.contains { $0 is PasswordsLock } : views.contains { $0 is CredentialRow }
          }
          try await self.windowAtRest(ctx, "Settings passwords \(locked ? "locked" : "unlocked") settled", in: w)
          let page = try ctx.unwrap(descendants(of: content).first { $0 is PasswordsPage }, "the Passwords page")
          let manager = try ctx.unwrap(descendants(of: page).first { $0 is PasswordManager }, "the passwords list")
          let scroll = try ctx.unwrap(manager.enclosingScrollView, "the page's own scroll view")
          let name = locked ? "locked" : "3-logins"
          ctx.capture(w, "settings-in-\(Int(height))pt-window-passwords-\(name)")
          let top = page.convert(page.bounds, to: nil)
          for _ in 0..<20 {
            let clip = scroll.contentView.bounds, document = scroll.documentView?.frame.height ?? 0
            if clip.maxY >= document - 1 { break }
            let beforeY = clip.maxY
            E2EInput.scroll(dy: -300, at: NSPoint(x: top.midX, y: top.maxY - 20), in: w)
            _ = await ctx.poll(timeout: 0.08, interval: 0.01) {
              scroll.contentView.bounds.maxY != beforeY || scroll.contentView.bounds.maxY >= document - 1
            }
          }
          try await self.waitViewAtRest(ctx, "Settings passwords scroll settled") { scroll }
          let end = manager.convert(manager.bounds, to: nil)
          let visible = scroll.contentView.convert(scroll.contentView.bounds, to: nil)
          ctx.expect(end.minY >= visible.minY - 0.5 && end.maxY <= visible.maxY + 0.5,
                     "scrolled to its end, the whole list is in sight (\(Int(end.minY))–\(Int(end.maxY)) of \(Int(visible.minY))–\(Int(visible.maxY)))")
          if locked {
            // How far the lock's parts reach past its box (it centers them in the list's room).
            let lock = try ctx.unwrap(descendants(of: manager).first { $0 is PasswordsLock }, "the lock")
            let parts = lock.subviews.filter { !$0.isHidden }.map(\.frame).reduce(CGRect.null) { $0.union($1) }
            ctx.log("the lock's parts \(Int(parts.minY))–\(Int(parts.maxY)) in its \(Int(lock.bounds.height)) pt box")
            ctx.expect(parts.minY >= -0.5 && parts.maxY <= lock.bounds.height + 0.5, "the lock's parts inside its box")
          } else {
            let rows = wholeRows(in: manager, visible: visible)
            ctx.expect(rows >= 2, "two logins whole over the fade (\(rows))")
          }
          ctx.capture(w, "settings-in-\(Int(height))pt-window-passwords-\(name)-end")
        }
      }
    }

    // Sign-in prompts applies at once too (Chromium's FEDERATED_IDENTITY_API default is live).
    s.test("settings: Sign-in prompts applies at once, with no restart question", requires: shell) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      guard app.engine.supportsSignInPrompts else { try ctx.skip("the engine has no patch 0055 (no switch)") }
      let saved = app.preferences.allowSignInPrompts
      defer {
        env.modals.dismiss()
        app.setBoolPreference(.allowSignInPrompts, saved)
      }
      env.modals.present(.accountPreferences(.websiteSettings(.settings)))
      try await ctx.clickSettingsSwitch("Sign-in prompts", on: "websites", in: w)
      try await ctx.waitUntil("the preference flipped", timeout: 2) { app.preferences.allowSignInPrompts != saved }
      try ctx.require(E2EViewFrames.frame("modal.button.Later", in: w) == nil, "no \"Preferences changed\" question")
      ctx.capture(w, "preferences-sign-in-prompts")
    }

    // A question's Cancel takes a click on its gray "esc" as on the rest of it: the key's word is part of the button, not
    // a text of its own that keeps the click (it did, selectable). The card's question and the wide one, over Settings.
    s.test("settings: a question's Cancel takes a click on its esc, in the card and in the wide dialog",
           requires: shell) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      ctx.onCleanup { env.modals.dismiss() }
      env.modals.present(.accountPreferences(.profiles))
      try await ctx.waitUntil("Settings on Profiles", timeout: 5) {
        PreferencesView.sheets(for: env).map { $0.bounds.width > 100 } ?? false
      }
      let prefs = try ctx.unwrap(PreferencesView.sheets(for: env), "Settings")
      @MainActor func descendants(of view: NSView) -> [NSView] { view.subviews.flatMap { [$0] + descendants(of: $0) } }
      for large in [false, true] {
        let what = large ? "the wide dialog" : "the card"
        var cancelled = false
        let operation = SensitiveOperation(title: "Delete “Sample”?", message: "Its pages, history and website data are deleted.",
                                           icon: .symbol("trash.fill"),
                                           buttons: [ModalButton(title: "Delete", style: .mildDanger, action: {}),
                                                     ModalButton(title: "Cancel", style: .cancelAction, action: { cancelled = true })],
                                           large: large)
        prefs.ask("e2e.escHint", operation)
        // Its "esc": the word in the Cancel button's key caps, where it shows in the window.
        @MainActor func esc() -> NSRect? {
          guard let cancel = descendants(of: prefs).first(where: {
            $0 is PromptCard.ActionButton && $0.accessibilityLabel() == "Cancel" && AccessibilityFixes.isDrawn($0)
          }) else { return nil }
          return descendants(of: cancel).compactMap { $0 as? NSTextField }.first { $0.stringValue == "esc" }
            .map { $0.convert($0.bounds, to: nil) }
        }
        try await ctx.waitUntil("\(what): Cancel's esc on screen", timeout: 3) { esc().map { $0.width > 2 } ?? false }
        try await self.windowAtRest(ctx, "\(what): question settled", in: w)
        let hint = try ctx.unwrap(esc(), "\(what): Cancel's esc")
        await E2EInput.click(at: NSPoint(x: hint.midX, y: hint.midY), in: w)
        try await ctx.waitUntil("\(what): a click on esc canceled it", timeout: 2) {
          cancelled && PreferencesView.sheets(for: env)?.shownSheet == nil
        }
        try await self.windowAtRest(ctx, "\(what): question dismissed", in: w)
      }
    }

    // The pinned-pages confirmation is a sheet over Settings, not in its place (Settings never came back after it): a
    // click outside leaves it up, Esc cancels it, its main button turns the switch on; Settings stays on Advanced (the
    // switch is in its Experimental group) throughout.
    s.test("settings: Keep locked pages on top asks over Settings; outside clicks leave the question, Esc cancels, Organize turns it on",
           requires: shell) { ctx in
      let (_, w) = try await ctx.shell()
      await ctx.classicSidebarSwitchShown()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let (classic, ordered) = (app.boolPreference(.classicSidebar), app.boolPreference(.orderedPinnedTabList))
      defer {
        env.modals.dismiss()
        app.setBoolPreference(.classicSidebar, classic)
        app.setBoolPreference(.orderedPinnedTabList, ordered)
      }
      app.setBoolPreference(.classicSidebar, true)   // the switch shows only with Classic sidebar on
      app.setBoolPreference(.orderedPinnedTabList, false)
      env.modals.present(.accountPreferences(.advanced))
      let onAdvanced = { env.modals.modal == .accountPreferences(.advanced) }
      let asking = { E2EViewFrames.frame("modal.button.Organize my pinned pages", in: w) != nil }

      try await ctx.clickSettingsSwitch("Auto-order locked pages", on: "advanced", in: w)
      try await ctx.waitUntil("the question shows over Settings", timeout: 3) { asking() && onAdvanced() }
      ctx.capture(w, "preferences-sheet-locked-pages")
      let dim = try ctx.unwrap(E2EViewFrames.frame("preferences.sheet.dim", in: w), "Settings' dim")
      await E2EInput.click(at: NSPoint(x: dim.minX + 30, y: dim.minY + 30), in: w)
      env.modals.clickOut(keyboardShortcut: false)   // the window's backdrop, outside Settings
      // Negative soak: outside clicks must leave the confirmation question up and switch unchanged.
      _ = await ctx.poll(timeout: 0.3) { !asking() || !onAdvanced() || app.boolPreference(.orderedPinnedTabList) }
      ctx.expect(asking() && onAdvanced() && !app.boolPreference(.orderedPinnedTabList), "clicks outside leave the question up")

      if ctx.canUseRealInput(w) { await E2EInput.press(.escape, in: w) } else { env.modals.clickOut(keyboardShortcut: true) }
      try await ctx.waitUntil("Esc canceled it; Settings stays", timeout: 2) { !asking() && onAdvanced() }
      ctx.expect(!app.boolPreference(.orderedPinnedTabList), "Esc left the switch off")

      try await ctx.clickSettingsSwitch("Auto-order locked pages", on: "advanced", in: w)
      let organize = try await ctx.visibleControl("modal.button.Organize my pinned pages", in: w, "Organize my pinned pages")
      await E2EInput.click(at: NSPoint(x: organize.midX, y: organize.midY), in: w)
      try await ctx.waitUntil("Organize turned it on; Settings stays", timeout: 2) {
        app.boolPreference(.orderedPinnedTabList) && !asking() && onAdvanced()
      }
    }

    // Waypoints open as a sheet over Settings. While links don't reach Dew (another default browser),
    // the rules are grayed and a line at the sheet's top says why; it closes the sheet for General. As the default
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
        let button = try await ctx.visibleControl("preferences.button.linkRules.manage", in: w, "Set waypoints",
                                                  scrollingIn: "preferences.pagesAndLinks.list")
        await E2EInput.click(at: NSPoint(x: button.midX, y: button.midY), in: w)
        try await ctx.waitUntil("the Waypoints sheet is up", timeout: 3) { E2EViewFrames.frame("preferences.sheet.waypoints", in: w) != nil }
      }
      let line = "preferences.link.waypoints.setDefault"

      DefaultBrowser.statusOverride = .other
      env.modals.present(.accountPreferences(.pagesAndLinks))
      try await openWaypoints()
      try await ctx.waitUntil("the sheet says why its rules are grayed", timeout: 2) { E2EViewFrames.frame(line, in: w) != nil }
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
      try await self.windowAtRest(ctx, "Pages & Links settled", in: w)
      try await openWaypoints()
      ctx.expect(E2EViewFrames.frame(line, in: w) == nil, "as the default browser, no line")
      ctx.capture(w, "preferences-waypoints")
      if ctx.canUseRealInput(w) { await E2EInput.press(.escape, in: w) } else { env.modals.clickOut(keyboardShortcut: true) }
      try await ctx.waitUntil("Esc closed the sheet, not Settings", timeout: 2) {
        E2EViewFrames.frame("preferences.sheet.waypoints", in: w) == nil && env.modals.modal == .accountPreferences(.pagesAndLinks)
      }
    }

    // Settings › General › Site Search, as the sheet over General and as a page: every built-in keyword's chip shows whole
    // and ends 16 pt before its site's name (a long one, "knowyourmeme", ran into "Know Your Meme"), and the names line up
    // with the addresses of the person's keywords. Stills of the long ones, light and dark.
    s.test("settings: Site Search's built-in keywords show whole, clear of their sites' names, as a sheet and as a page",
           requires: shell) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let (scheme, own) = (app.preferences.colorScheme, env.settings.settings.siteSearchShortcuts)
      defer {
        env.modals.dismiss()
        env.settings.settings.siteSearchShortcuts = own
        app.preferences.colorScheme = scheme
        app.updatePalette()
      }
      env.settings.settings.siteSearchShortcuts = ["hn": "https://hn.algolia.com/?q=%s"]
      let keywords = SiteSearch.builtIn.map(\.keyword)
      let longest = try ctx.unwrap(keywords.max { $0.count < $1.count }, "the longest built-in keyword")
      let list = "preferences.siteSearch.list", address = "preferences.siteSearch.address.hn"
      for layout in ["sheet", "page"] {
        if layout == "sheet" {
          env.modals.present(.accountPreferences(.siteSearch))
        } else {
          env.modals.present(.accountPreferences(.general))
          try await ctx.waitUntil("Settings is up", timeout: 3) { PreferencesView.sheets(for: env) != nil }
          PreferencesView.sheets(for: env)?.go(to: .siteSearch)
        }
        try await ctx.waitUntil("Site Search's \(layout) is up", timeout: 3) {
          E2EViewFrames.frame(list, in: w) != nil && E2EViewFrames.frame(address, in: w) != nil
        }
        try await self.windowAtRest(ctx, "Site Search \(layout) settled", in: w)
        let field = try ctx.unwrap(E2EViewFrames.frame(address, in: w), "hn's address field")
        // Every row, scrolled out of sight or not (a list's anchors answer only for some).
        @MainActor func builtInRows(_ view: NSView) -> [SiteSearchPreferences.BuiltInRow] {
          (view as? SiteSearchPreferences.BuiltInRow).map { [$0] } ?? view.subviews.flatMap { builtInRows($0) }
        }
        let prefix = "preferences.siteSearch.builtIn."
        let shown = Dictionary(builtInRows(try ctx.unwrap(w.contentView?.superview, "the window's views")).compactMap { row in
          row.accessibilityIdentifier().hasPrefix(prefix) ? (String(row.accessibilityIdentifier().dropFirst(prefix.count)), row) : nil
        }, uniquingKeysWith: { first, _ in first })
        var missing: [String] = [], overruns: [String] = [], unaligned: [String] = []
        for keyword in keywords {
          guard let row = shown[keyword] else {
            missing.append(keyword)
            continue
          }
          row.layoutSubtreeIfNeeded()
          let chip = row.convert(row.chipFrame, to: nil), name = row.convert(NSPoint(x: row.nameTextMinX, y: 0), to: nil).x
          if name - chip.maxX < 16 - 1 { overruns.append("\(keyword) (\(Int(name - chip.maxX)) pt)") }
          // The address's text is 8 pt into its field.
          if abs(name - (field.minX + 8)) > 1 { unaligned.append("\(keyword) (\(name) vs \(field.minX + 8))") }
        }
        ctx.expect(missing.isEmpty, "\(layout): every built-in keyword has its row (missing \(missing.prefix(5)))")
        ctx.expect(overruns.isEmpty, "\(layout): every chip ends 16 pt before its site's name (\(overruns.count): \(overruns.prefix(8)))")
        ctx.expect(unaligned.isEmpty, "\(layout): every name lines up with your keywords' addresses (\(unaligned.count): \(unaligned.prefix(3)))")
        for scheme in [ColorSchemeSetting.light, .dark] {
          app.preferences.colorScheme = scheme
          app.updatePalette()
          try await self.waitAppearance(ctx, in: w, dark: scheme == .dark)
          for keyword in ["knowyourmeme", longest] {
            let id = "preferences.siteSearch.builtIn.\(keyword)"
            _ = try await ctx.visibleControl(id, in: w, keyword, scrollingIn: list)
            // In the middle of the list, with its neighbors.
            if let row = E2EViewFrames.frame(id, in: w), let viewport = E2EViewFrames.scrollViewport(id, in: w) {
              E2EInput.scroll(dy: row.midY - viewport.midY, at: NSPoint(x: viewport.midX, y: viewport.midY), in: w)
              try await self.windowAtRest(ctx, "Site Search scroll settled", in: w)
            }
            ctx.capture(w, "site-search-keywords-\(layout)-\(keyword)-\(scheme == .dark ? "dark" : "light")")
          }
        }
        env.modals.dismiss()
        try await ctx.waitUntil("Settings closed", timeout: 3) { E2EViewFrames.frame(list, in: w) == nil }
        try await self.windowAtRest(ctx, "Site Search dismissed", in: w)
      }
    }

    // Settings › AI's rows and sheets: the AI settings' tests.
    s.addTests(at: "settings.ai")

    // Settings › General › Site Search: a Built in row's switch turns Dew's own keyword off and on, and "Turn all on"
    // (shown only while one is off) turns every one back on, leaving the person's own keywords alone.
    s.test("settings: Site Search's Built in switches turn a keyword off; Turn all on puts them all back", requires: shell) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let saved = (env.settings.settings.siteSearchShortcuts, env.settings.settings.siteSearchOff)
      ctx.onCleanup {
        env.modals.dismiss()
        env.settings.settings.siteSearchShortcuts = saved.0
        env.settings.settings.siteSearchOff = saved.1
      }
      env.settings.settings.siteSearchShortcuts = ["hn": "https://hn.algolia.com/?q=%s"]
      env.settings.settings.siteSearchOff = []
      env.modals.present(.accountPreferences(.siteSearch))
      let list = "preferences.siteSearch.list"
      let turnAllOn = "preferences.button.siteSearch.turnAllOn"
      _ = try await ctx.visibleControl("preferences.siteSearch.builtIn.gh", in: w, "GitHub's row", scrollingIn: list)
      ctx.expect(E2EViewFrames.frame(turnAllOn, in: w) == nil, "no Turn all on while every one is on")
      for keyword in ["gh", "rd"] {
        let f = try await ctx.visibleControl("preferences.siteSearch.builtIn.\(keyword).switch", in: w, "\(keyword)'s switch",
                                             scrollingIn: list)
        await E2EInput.click(at: NSPoint(x: f.midX, y: f.midY), in: w)
        try await ctx.waitUntil("\(keyword) off", timeout: 2) { env.settings.settings.siteSearchOff.contains(keyword) }
      }
      ctx.expectEqual(env.settings.settings.siteSearchOff, ["gh", "rd"], "both off")
      ctx.expect(SiteSearch.match("gh", custom: env.settings.settings.siteSearchShortcuts,
                                  off: env.settings.settings.siteSearchOff) == nil, "gh matches nothing")
      try await self.windowAtRest(ctx, "switches' knobs settled", in: w)
      ctx.capture(w, "settings-site-search/gh-rd-off")
      // On again with its own switch.
      let rd = try await ctx.visibleControl("preferences.siteSearch.builtIn.rd.switch", in: w, "rd's switch", scrollingIn: list)
      await E2EInput.click(at: NSPoint(x: rd.midX, y: rd.midY), in: w)
      try await ctx.waitUntil("rd on again", timeout: 2) { env.settings.settings.siteSearchOff == ["gh"] }
      let all = try await ctx.visibleControl(turnAllOn, in: w, "Turn all on", scrollingIn: list)
      await E2EInput.click(at: NSPoint(x: all.midX, y: all.midY), in: w)
      try await ctx.waitUntil("all on", timeout: 2) { env.settings.settings.siteSearchOff.isEmpty }
      try await ctx.waitUntil("Turn all on gone", timeout: 2) { E2EViewFrames.frame(turnAllOn, in: w) == nil }
      ctx.expectEqual(env.settings.settings.siteSearchShortcuts, ["hn": "https://hn.algolia.com/?q=%s"], "yours untouched")
      ctx.capture(w, "settings-site-search/all-on")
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
      // "Preferences changed" is asked over Settings (a sheet with Later), as for Third-party cookies.
      if DewEngineBootstrap.mainFrameRateIsLive {
        // Negative soak: live refresh rate change must not present a restart confirmation sheet.
        _ = await ctx.poll(timeout: 0.5) {
          E2EViewFrames.frame("modal.button.Later", in: w) != nil || env.modals.modal != .accountPreferences(.advanced)
        }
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
           requires: shell) { ctx in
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
        let f = try await ctx.visibleControl("preferences.appIcon.\(id)", in: w, "\(id) card", scrollingIn: "preferences.appearance.list")
        await E2EInput.click(at: NSPoint(x: f.midX, y: f.midY), in: w)
      }

      env.modals.present(.accountPreferences(.appearance))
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

    // Before/after shots for the third-party-cookie change: Settings › Websites, a site's menu and a
    // storage-access prompt, in light and dark. The same test runs on main and on the change's head.
    s.test("capture: third-party cookies surfaces (Settings › Websites, a site's menu, the storage-access prompt)",
           timeout: 90, requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let commands = try ctx.unwrap(app.commandSystem, "commands")
      let savedAllow = app.preferences.allowThirdPartyCookies
      let savedScheme = app.preferences.colorScheme
      app.setBoolPreference(.allowThirdPartyCookies, false)
      ctx.onCleanup {
        env.modals.dismiss()
        app.preferences.colorScheme = savedScheme
        app.updatePalette()
        app.setBoolPreference(.allowThirdPartyCookies, savedAllow)
      }
      /// `rebuild`: a borderless window's content made again in each appearance (its background color is read once).
      @MainActor func shots(_ name: String, _ window: NSWindow, rebuild: (() -> NSView)? = nil) async throws {
        for dark in [false, true] {
          app.preferences.colorScheme = dark ? .dark : .light
          app.updatePalette()
          if let rebuild, let appearance = NSAppearance(named: dark ? .darkAqua : .aqua) {
            window.appearance = appearance
            // Built in that appearance: a layer color set as the view is made resolves then, before it's in the window.
            var built: NSView?
            appearance.performAsCurrentDrawingAppearance { built = rebuild() }
            window.contentView = built
          }
          try await self.waitAppearance(ctx, in: window, dark: dark)
          ctx.capture(window, "\(name)-\(dark ? "dark" : "light")")
        }
        app.preferences.colorScheme = .light
        app.updatePalette()
      }
      env.modals.present(.accountPreferences(.websiteSettings(.settings)))
      try await ctx.waitUntil("Settings › Websites", timeout: 5) { env.modals.modal == .accountPreferences(.websiteSettings(.settings)) }
      try await shots("pair-settings-websites", w)
      env.modals.dismiss()

      let url = try ctx.fixture("/tab", ["n": "tpc"])
      let t = try await ctx.workspace(d, "Third-party cookie shots", tree: [("page", [])], urls: [url])
      let tab = try ctx.unwrap(UUID(uuidString: t["page"]).flatMap(app.library.tab(withID:)), "the page")
      let menu = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 350, height: 720), styleMask: [.borderless], backing: .buffered, defer: false)
      ctx.env.registerOwnWindow(menu)
      ctx.onCleanup { menu.orderOut(nil) }
      menu.contentView = Self.siteMenuView(app: app, commands: commands, host: url.host(), pageURL: url, tabID: tab.id)
      menu.orderFront(nil)
      try await self.windowAtRest(ctx, "site menu settled", in: menu)
      try await shots("pair-site-menu", menu) { Self.siteMenuView(app: app, commands: commands, host: url.host(), pageURL: url, tabID: tab.id) }
      menu.orderOut(nil)

      let request = MockPermissionRequest.make(origin: URL(string: "https://accounts.google.com"), kinds: [.storageAccess])
      request.pageURL = URL(string: "https://www.fancode.com/")
      let prompt = ModalPresenter.Modal.permission(request, tabTitle: "FanCode")
      app.modals.present(prompt)
      // A card centered over the window (presented with no page; a page's own shows over its page, `PageCards`).
      try await ctx.waitUntil("the prompt shows", timeout: 5) { app.modals.owns(prompt.id) }
      try await self.windowAtRest(ctx, "storage-access prompt settled", in: w)
      try await shots("pair-storage-access-prompt", w)
      app.modals.remove(id: prompt.id)
    }

    // Third-party cookies per site, on an engine with
    // pending patch 0054. Two pages, each embedding the other fixture host's frame (127.0.0.1 and localhost are two
    // sites; a port alone isn't): a frame that asks for its cookies without a click right after a pop-up of its page
    // closed brings the toast "Sign-in may need third-party cookies" / "on <site>", whose action allows them on the
    // site and reloads it (the frame then sees its cookie); two reloads after a refusal bring the other toast. The site
    // menu shows the switch ("Allowed"), a login pop-up's grant under it with Remove (which takes it away), and "Each
    // website" lists the site. The storage-access prompt names the page's site. Captured in light and dark (1x on the
    // host, and drawn at 2x).
    s.test("third-party cookies per site: the toasts after a pop-up and after two reloads allow them on the site; the site menu's switch and a pop-up's grant with Remove; Each website lists the site; the prompt names the page's site",
           timeout: 180, requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let commands = try ctx.unwrap(app.commandSystem, "commands")
      let sites = try ctx.unwrap(commands.sitePreferences, "site settings")
      guard app.engine.supportsThirdPartyCookiesPerSite else { try ctx.skip("the engine has no patch 0054") }
      let fixtures = try ctx.unwrap(ctx.fixtures, "fixture server")
      let alt = try ctx.unwrap(fixtures.altOrigin, "the fixtures' other origin")
      @MainActor func on(_ host: String, _ base: URL, _ path: String) -> URL {
        var c = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        c.host = host
        c.path = path
        return c.url!
      }
      let savedAllow = app.preferences.allowThirdPartyCookies
      let savedScheme = app.preferences.colorScheme
      app.setBoolPreference(.allowThirdPartyCookies, false)
      ctx.onCleanup {
        app.toasts.clearAll()
        app.modals.dismiss()
        app.preferences.colorScheme = savedScheme
        app.updatePalette()
        app.setBoolPreference(.allowThirdPartyCookies, savedAllow)
      }
      // Page a: 127.0.0.1 with a localhost frame. Page b: localhost with a 127.0.0.1 frame.
      let topA = try ctx.fixture("/engine/tpc-top.html", ["frame": on("localhost", alt, "/engine/tpc-frame.html").absoluteString])
      let topB = on("localhost", try ctx.fixture("/engine/tpc-top.html", ["frame": on("127.0.0.1", alt, "/engine/tpc-frame.html").absoluteString]),
                    "/engine/tpc-top.html")
      let t = try await ctx.workspace(d, "Third-party cookies", tree: [("a", []), ("b", [])], urls: [topA, topB])
      /// A page of the workspace, shown (a page loads once it's shown), loaded and ready.
      @MainActor func shown(_ name: String) async throws -> any BrowserHandle {
        await d.e2eSelectTab(id: t[name])
        try await ctx.waitUntil("page \(name) has its browser", timeout: 10) { d.e2eBrowser(tabID: t[name]) != nil }
        let page = try ctx.unwrap(d.e2eBrowser(tabID: t[name]), "page \(name)")
        _ = try await ctx.waitForJS(page, "typeof ask === 'function' && document.readyState === 'complete'", timeout: 15)
        return page
      }
      let tabA = try ctx.unwrap(UUID(uuidString: t["a"]).flatMap(app.library.tab(withID:)), "page a's tab")
      let tabB = try ctx.unwrap(UUID(uuidString: t["b"]).flatMap(app.library.tab(withID:)), "page b's tab")
      let a = try await shown("a")
      // The frame's site visited first: page a opens it on its own, where it sets its cookie first-party (as a site you
      // signed in to does), then goes back.
      var seed = URLComponents(url: on("localhost", alt, "/engine/tpc-frame.html"), resolvingAgainstBaseURL: false)!
      seed.queryItems = [URLQueryItem(name: "set", value: "1")]
      a.load(try ctx.unwrap(seed.url, "the frame's own page"))
      _ = try await ctx.waitForJS(a, "location.search.includes('set') && document.cookie.includes('tpc=1')", timeout: 15)
      a.load(topA)
      _ = try await ctx.waitForJS(a, "typeof ask === 'function' && document.readyState === 'complete'", timeout: 15)
      /// The frame's answer: whether it sees its cookie, after asking for it ("rsa") or not ("read").
      @MainActor func frameSeesCookie(_ page: any BrowserHandle, _ cmd: String) async -> Bool {
        let json = (try? await page.evaluateJavaScript("ask('\(cmd)')", userGesture: false)) ?? nil
        let inner = json.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8), options: .fragmentsAllowed) as? String }
        return inner?.contains("\"cookie\":true") == true
      }
      /// `rebuild`: a borderless window's content made again in each appearance (its background color is read once).
      @MainActor func capture(_ name: String, _ window: NSWindow, rebuild: (() -> NSView)? = nil) async throws {
        for dark in [false, true] {
          app.preferences.colorScheme = dark ? .dark : .light
          app.updatePalette()
          if let rebuild, let appearance = NSAppearance(named: dark ? .darkAqua : .aqua) {
            window.appearance = appearance
            // Built in that appearance: a layer color set as the view is made resolves then, before it's in the window.
            var built: NSView?
            appearance.performAsCurrentDrawingAppearance { built = rebuild() }
            window.contentView = built
          }
          window.contentView?.layoutSubtreeIfNeeded()
          try await self.waitAppearance(ctx, in: window, dark: dark)
          ctx.capture(window, "\(name)-\(dark ? "dark" : "light")")
          ctx.capture2x(rebuild != nil ? window.contentView : (window.contentView?.superview ?? window.contentView), "\(name)-\(dark ? "dark" : "light")-2x")
        }
        app.preferences.colorScheme = .light
        app.updatePalette()
      }
      @MainActor func toast(_ title: String) -> Toast? { app.toasts.visibleToasts.first { $0.title == title } }

      // A pop-up of page a closes (by its page: no click in it, so no grant), then the frame asks: the toast after a pop-up.
      _ = try await a.evaluateJavaScript("window.__p = window.open('\(on("localhost", alt, "/engine/basic.html").absoluteString)', 'tpc', 'width=480,height=480'); true",
                                         userGesture: true)
      try await ctx.waitUntil("page a's pop-up opened", timeout: 6) { app.runtime.popupHandle(for: tabA) != nil }
      // Loaded first: a close asked before the pop-up's browser exists is lost.
      _ = try await ctx.waitForJS(try ctx.unwrap(app.runtime.popupHandle(for: tabA), "the pop-up"), "document.readyState === 'complete'", timeout: 10)
      _ = try await a.evaluateJavaScript("window.__p.close(); true", userGesture: false)
      try await ctx.waitUntil("…and closed", timeout: 15) { app.runtime.popupHandle(for: tabA) == nil }
      let refusalsBefore = app.runtime.storageAccessRefusalsSeen
      ctx.expect(!(await frameSeesCookie(a, "rsa")), "page a's frame is refused its cookie")
      try await ctx.waitUntil("the refusal reaches the page", timeout: 5) { app.runtime.storageAccessRefusalsSeen > refusalsBefore }
      ctx.log("refusal reason: \(String(describing: app.runtime.lastStorageAccessRefusal))")
      let afterPopup = ThirdPartyCookieNudge.copy(.afterPopup, host: "127.0.0.1")
      try await ctx.waitUntil("the toast after a pop-up", timeout: 5) { toast(afterPopup.title) != nil }
      ctx.expectEqual(toast(afterPopup.title)?.text, "on 127.0.0.1", "its text names the site")
      ctx.expectEqual(toast(afterPopup.title)?.action?.title, afterPopup.action, "its action")
      let afterPopupID = try ctx.unwrap(toast(afterPopup.title)?.id, "the toast")
      try await ctx.waitUntil("the toast is drawn", timeout: 5) { E2EViewFrames.frame("toast.\(afterPopupID)", in: w) != nil }
      // A toast fades with its window's key state: only a run in front shows it (`--foreground` on the host).
      if !E2EBackground.enabled { try? await ctx.env.ensureForeground(w) }
      try await capture("tpc-toast-after-popup", w)
      // As its action's click does: performed, then the toast goes.
      app.toasts.performAction(id: try ctx.unwrap(toast(afterPopup.title)?.id, "the toast"))
      ctx.expect(toast(afterPopup.title) == nil, "the toast goes once its action runs")
      var lastFrame = "", lastAllowed = false
      let allowedAndSeen = await ctx.poll(timeout: 15, interval: 0.25) {
        lastAllowed = app.engine.areThirdPartyCookiesAllowed(onSite: topA, profile: .shared)
        let json = (try? await a.evaluateJavaScript("ask('read')", userGesture: false)) ?? nil
        lastFrame = json.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8), options: .fragmentsAllowed) as? String } ?? "nil"
        return lastAllowed && lastFrame.contains("\"cookie\":true")
      }
      ctx.log("after Allow, the frame: \(lastFrame)")
      if !allowedAndSeen {
        ctx.log("after Allow: allowed on the site \(lastAllowed), sites \(app.engine.thirdPartyCookieSites(profile: .shared)), page a's profile \(a.profile), frame \(lastFrame)")
      }
      try ctx.require(allowedAndSeen, "Allowed on 127.0.0.1, page a reloaded and its frame sees its cookie")

      // "Each website" lists 127.0.0.1 (its only setting is the allow).
      ctx.expect(sites.listedHosts(thirdPartyCookiesBlockedEverywhere: true).contains("127.0.0.1"), "Each website lists 127.0.0.1",
                 "\(sites.listedHosts(thirdPartyCookiesBlockedEverywhere: true))")

      // A login pop-up's grant: a click in a click-opened pop-up showing localhost.
      _ = try await a.evaluateJavaScript("window.__p = window.open('\(on("localhost", alt, "/engine/basic.html").absoluteString)', 'tpc', 'width=480,height=480'); true",
                                         userGesture: true)
      try await ctx.waitUntil("a second pop-up of page a", timeout: 6) { app.runtime.popupHandle(for: tabA) != nil }
      let popup = try ctx.unwrap(app.runtime.popupHandle(for: tabA), "the pop-up")
      _ = try await ctx.waitForJS(popup, "document.readyState === 'complete'", timeout: 10)
      _ = try await popup.evaluateJavaScript("document.body.click(); true", userGesture: true)
      try await ctx.waitUntil("localhost has a grant on 127.0.0.1", timeout: 5) {
        app.engine.storageAccessGrants(onSite: topA, profile: .shared).contains { $0.site.contains("localhost") }
      }
      _ = try await popup.evaluateJavaScript("window.close(); true", userGesture: false)

      // The site menu: "Third-party cookies: Allowed", the grant's line and Remove.
      let menu = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 350, height: 720), styleMask: [.borderless], backing: .buffered, defer: false)
      ctx.env.registerOwnWindow(menu)
      ctx.onCleanup { menu.orderOut(nil) }
      menu.contentView = Self.siteMenuView(app: app, commands: commands, host: topA.host(), pageURL: topA, tabID: tabA.id)
      menu.orderFront(nil)
      try await ctx.waitUntil("the site menu shows the switch and the grant", timeout: 5) {
        E2EViewFrames.frame("sitePreferences.thirdPartyCookies", in: menu) != nil
          && E2EViewFrames.frame("sitePreferences.storageAccessGrant.remove", in: menu) != nil
      }
      try await capture("tpc-site-menu-allowed-grant", menu) { Self.siteMenuView(app: app, commands: commands, host: topA.host(), pageURL: topA, tabID: tabA.id) }
      let remove = try ctx.unwrap(E2EViewFrames.frame("sitePreferences.storageAccessGrant.remove", in: menu), "Remove")
      await E2EInput.click(at: NSPoint(x: remove.midX, y: remove.midY), in: menu)
      try await ctx.waitUntil("Remove takes the grant away", timeout: 5) {
        app.engine.storageAccessGrants(onSite: topA, profile: .shared).isEmpty
          && E2EViewFrames.frame("sitePreferences.storageAccessGrant.remove", in: menu) == nil
      }
      // Blocked again (the switch's other choice), as a site first shows it.
      let editor = try ctx.unwrap(commands.sitePreferenceEditor(host: topA.host(), privateProfile: nil, pageURL: topA), "the site's editor")
      editor.setThirdPartyCookiesAllowed(false)
      ctx.expect(!app.engine.areThirdPartyCookiesAllowed(onSite: topA, profile: .shared), "Blocked on 127.0.0.1 again")
      menu.contentView = Self.siteMenuView(app: app, commands: commands, host: topA.host(), pageURL: topA, tabID: tabA.id)
      try await ctx.waitUntil("the site menu again", timeout: 5) { E2EViewFrames.frame("sitePreferences.thirdPartyCookies", in: menu) != nil }
      try await capture("tpc-site-menu-blocked", menu) { Self.siteMenuView(app: app, commands: commands, host: topA.host(), pageURL: topA, tabID: tabA.id) }
      menu.orderOut(nil)

      // Page b: a refusal, two reloads, a refusal again: the toast after reloads.
      let b = try await shown("b")
      ctx.expect(!(await frameSeesCookie(b, "rsa")), "page b's frame is refused its cookie")
      for _ in 0..<2 {
        app.runtime.reload(tabB, byPerson: true)  // as ⌘R or the reload button: the person's reload
        _ = try await ctx.waitForJS(b, "typeof ask === 'function' && document.readyState === 'complete'", timeout: 15)
      }
      _ = await frameSeesCookie(b, "rsa")
      let afterReloads = ThirdPartyCookieNudge.copy(.afterReloads, host: "localhost")
      try await ctx.waitUntil("the toast after two reloads", timeout: 5) { toast(afterReloads.title) != nil }
      ctx.expectEqual(toast(afterReloads.title)?.text, afterReloads.text, "its text")
      let afterReloadsID = try ctx.unwrap(toast(afterReloads.title)?.id, "the toast")
      try await ctx.waitUntil("the toast is drawn", timeout: 5) { E2EViewFrames.frame("toast.\(afterReloadsID)", in: w) != nil }
      // A toast fades with its window's key state: only a run in front shows it (`--foreground` on the host).
      if !E2EBackground.enabled { try? await ctx.env.ensureForeground(w) }
      try await capture("tpc-toast-after-reloads", w)
      app.toasts.clearAll()

      // Dew's own sign-in pop-up: an identity provider's page that a click on a pinned page opened as a page shows in the
      // sign-in pop-up (TabRuntime's `authorizing`), which the login pop-up rule arms as well. A click in it while it shows
      // the provider (localhost) gives it a grant on the page's site (its grant line shows in the site's settings), and
      // the pop-up closed by Dew before it went back takes that grant away again.
      let pinnedOn = app.preferences.peekPinnedPageLinks
      app.preferences.peekPinnedPageLinks = true
      tabA.pinned = true
      ctx.onCleanup {
        app.preferences.peekPinnedPageLinks = pinnedOn
        tabA.pinned = false
        if case .popup(let handle, _)? = app.cards.top { app.runtime.closePopup(handle); app.cards.focusedPresenter.dismissPopup(browserID: handle.id) }
      }
      let pageA = try await shown("a")
      let leftover = try ctx.fixture("/popup/leftover.html")
      pageA.load(leftover)
      tabA.pinnedURL = leftover
      _ = try await ctx.waitForJS(pageA, "!!document.getElementById('open-sign-in') && document.readyState === 'complete'", timeout: 15)
      _ = try await pageA.evaluateJavaScript("document.getElementById('open-sign-in').click(), true", userGesture: true)
      try await ctx.waitUntil("the sign-in pop-up shows", timeout: 6) { if case .popup? = app.cards.top { return true }; return false }
      guard case .popup(let signIn, _)? = app.cards.top else { throw E2EFailure(description: "no sign-in pop-up") }
      ctx.expect(!app.runtime.isPeek(signIn), "the sign-in pop-up, not Peek")
      _ = try await ctx.waitForJS(signIn, "location.pathname === '/popup/signin/authorize.html' && window.__ready === true", timeout: 10)
      _ = try await signIn.evaluateJavaScript("document.body.click(); true", userGesture: true)
      try await ctx.waitUntil("the provider has a grant on 127.0.0.1", timeout: 5) {
        app.engine.storageAccessGrants(onSite: leftover, profile: .shared).contains { $0.site.contains("localhost") }
      }
      let signInEditor = try ctx.unwrap(commands.sitePreferenceEditor(host: leftover.host(), privateProfile: nil, pageURL: leftover), "the site's editor")
      ctx.expect(signInEditor.storageAccessGrants.contains { $0.site.contains("localhost") }, "its grant line in the site's settings",
                 "\(signInEditor.storageAccessGrants)")
      app.runtime.closePopup(signIn)
      app.cards.focusedPresenter.dismissPopup(browserID: signIn.id)  // as the pop-up's own Close does (`handlePopup`)
      try await ctx.waitUntil("closed by Dew before it went back: the grant goes", timeout: 5) {
        app.engine.storageAccessGrants(onSite: leftover, profile: .shared).isEmpty
      }
      try await ctx.waitUntil("the pop-up's card is gone", timeout: 5) { app.cards.top == nil }

      // The storage-access prompt names the page's site.
      let request = MockPermissionRequest.make(origin: URL(string: "https://accounts.google.com"), kinds: [.storageAccess])
      request.pageURL = URL(string: "https://www.fancode.com/")
      ctx.expectEqual(PromptCopy.rows(for: request.kinds, pageURL: request.pageURL).first?.label, "Use its cookies and site data on fancode.com",
                      "the prompt's row")
      let prompt = ModalPresenter.Modal.permission(request, tabTitle: "FanCode")
      app.modals.present(prompt)
      // A card centered over the window (presented with no page; a page's own shows over its page, `PageCards`).
      try await ctx.waitUntil("the prompt shows", timeout: 5) { app.modals.owns(prompt.id) }
      try await self.windowAtRest(ctx, "storage-access prompt settled", in: w)
      try await capture("tpc-storage-access-prompt", w)
      app.modals.remove(id: prompt.id)
    }

    // Settings › Pages & Links › Pages › "Open new pages at": picks Top or Bottom, updates the row, and places new pages
    // at the chosen edge of Main and Side (capturing Light & Dark stills of the row in Settings).
    s.test("settings: Open new pages at switches between Top and Bottom and places new pages in Main and Side",
           requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let saved = (position: app.preferences.newPagePosition, scheme: app.colorScheme)
      let tree = try await ctx.workspace(d, "New Page Pos", tree: [("p", []), ("a", []), ("b", [])],
                                         urls: [try ctx.fixture("/nav/a.html"), try ctx.fixture("/nav/b.html"), try ctx.fixture("/nav/c.html")])
      ctx.onCleanup {
        env.modals.dismiss()
        app.preferences.newPagePosition = saved.position
        app.colorScheme = saved.scheme
        await d.e2eDeleteWorkspace(id: tree.ws)
      }
      let ws = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == tree.ws }, "workspace")
      let p = try ctx.unwrap(ws.tabs.first { $0.id.uuidString == tree["p"] }, "p")
      let a = try ctx.unwrap(ws.tabs.first { $0.id.uuidString == tree["a"] }, "a")
      let b = try ctx.unwrap(ws.tabs.first { $0.id.uuidString == tree["b"] }, "b")
      app.actions.togglePin(p, notify: false)

      @MainActor func findPopUp(in view: NSView?) -> LazyPopUp? {
        guard let view else { return nil }
        if let popup = view as? LazyPopUp, popup.accessibilityIdentifier() == "preferences.picker.Open new pages at" { return popup }
        for sub in view.subviews { if let found = findPopUp(in: sub) { return found } }
        return nil
      }

      app.preferences.newPagePosition = .top
      app.colorScheme = .light
      env.modals.present(.accountPreferences(.pagesAndLinks))
      _ = try await ctx.visibleControl("preferences.picker.Open new pages at", in: w, "Open new pages at picker",
                                       scrollingIn: "preferences.pagesAndLinks.list")
      // Scroll the rest of the Pages card into view too so captures frame the whole card cleanly.
      _ = try? await ctx.visibleControl("preferences.toggle.Automatic Picture in Picture", in: w,
                                        "Automatic Picture in Picture toggle",
                                        scrollingIn: "preferences.pagesAndLinks.list")
      try await ctx.waitUntil("settings.new-page-position anchor visible", timeout: 2) {
        UIAnchors.visibleFrame("settings.new-page-position", in: w) != nil
      }
      let popup = try ctx.unwrap(findPopUp(in: w.contentView), "Open new pages at LazyPopUp")
      ctx.expectEqual(popup.titleOfSelectedItem, NewPagePosition.top.title, "starts on Top")
      try await self.windowAtRest(ctx, "new page position top light settled", in: w)
      ctx.capture(w, "settings-new-page-position-top-light")

      // Switch to Bottom through the picker menu, just as a user click does.
      if let menu = popup.menu {
        popup.menuNeedsUpdate(menu)
        let idx = try ctx.unwrap(menu.items.firstIndex { $0.title == NewPagePosition.bottom.title }, "Bottom menu item")
        popup.selectItem(at: idx)
        popup.sendAction(popup.action, to: popup.target)
      }
      try await ctx.waitUntil("newPagePosition is bottom", timeout: 2) { app.preferences.newPagePosition == .bottom }
      ctx.expectEqual(popup.titleOfSelectedItem, NewPagePosition.bottom.title, "picker shows Bottom")
      try await self.windowAtRest(ctx, "new page position bottom light settled", in: w)
      ctx.capture(w, "settings-new-page-position-bottom-light")

      app.colorScheme = .dark
      try await self.waitAppearance(ctx, in: w, dark: true)
      ctx.capture(w, "settings-new-page-position-bottom-dark")
      env.modals.dismiss()
      try await ctx.waitUntil("Settings closed", timeout: 2) { env.modals.modal == nil }

      // Bottom: new Main page lands after b; new Side page lands after s1.
      app.actions.goToTab(a)
      let mainBottom = try ctx.unwrap(app.actions.newPage(inSide: false, in: ws, openCommandBar: false), "bottom Main new page")
      ctx.expectEqual(ws.primaryTabs.map(\.id), [p.id, a.id, b.id, mainBottom.id], "Main New Page lands at bottom")
      app.actions.discardNewPage(mainBottom)

      let s1 = try ctx.unwrap(app.actions.createTab(in: ws, url: try ctx.fixture("/nav/a.html"), displayInSideView: true, title: "s1"), "s1")
      let sideBottom = try ctx.unwrap(app.actions.newPage(inSide: true, in: ws, openCommandBar: false), "bottom Side new page")
      ctx.expectEqual(ws.secondaryTabs.map(\.id), [s1.id, sideBottom.id], "Side New Page lands at bottom")
      app.actions.discardNewPage(sideBottom)

      // Switch back to Top via DewSettings: new Main page lands under pinned p, before a; Side lands before s1.
      _ = try DewSettings.set("new-page-position", to: "top", env: env)
      ctx.expectEqual(app.preferences.newPagePosition, .top, "DewSettings sets top")
      let mainTop = try ctx.unwrap(app.actions.newPage(inSide: false, in: ws, openCommandBar: false), "top Main new page")
      ctx.expectEqual(ws.primaryTabs.map(\.id), [p.id, mainTop.id, a.id, b.id], "Main New Page lands at top under hairline")
      app.actions.discardNewPage(mainTop)

      let sideTop = try ctx.unwrap(app.actions.newPage(inSide: true, in: ws, openCommandBar: false), "top Side new page")
      ctx.expectEqual(ws.secondaryTabs.map(\.id), [sideTop.id, s1.id], "Side New Page lands at top")
      app.actions.discardNewPage(sideTop)
    }

    // Settings › Pages & Links › Pages › "Allow multiple empty pages": off, New page goes back to the empty page there;
    // switched on in Settings, each New page is another row, all stay when they're left, and Esc keeps the page.
    s.test("settings: Allow multiple empty pages opens another New Page each time and keeps the empty ones",
           requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let list = try ctx.unwrap(app.dragController.tabList, "tab list")
      let saved = (multiple: app.preferences.multipleEmptyPages, scheme: app.colorScheme)
      let tree = try await ctx.workspace(d, "Empty Pages", tree: [("a", [])], urls: [try ctx.fixture("/nav/a.html")])
      ctx.onCleanup {
        env.modals.dismiss()
        app.preferences.multipleEmptyPages = saved.multiple
        app.colorScheme = saved.scheme
        await d.e2eDeleteWorkspace(id: tree.ws)
      }
      let ws = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == tree.ws }, "workspace")
      let a = try ctx.unwrap(ws.tabs.first, "a")
      @MainActor func emptyRows() -> Int { list.rows.filter { $0.tab?.isFreshNewPage == true }.count }

      app.preferences.multipleEmptyPages = false
      app.colorScheme = .light
      app.actions.goToTab(a)
      for _ in 0..<2 { env.run(.newPage, keyboardShortcut: true) }
      try await ctx.waitUntil("off: one empty page", timeout: 3) { emptyRows() == 1 && env.isEmbeddedNewPageSearch(env.modals.modal) }
      app.actions.goToTab(a)
      try await ctx.waitUntil("off: it goes when it's left", timeout: 3) { emptyRows() == 0 && env.modals.modal == nil }

      env.modals.present(.accountPreferences(.pagesAndLinks))
      let toggle = try await ctx.visibleControl("preferences.toggle.Allow multiple empty pages", in: w, "the switch",
                                                scrollingIn: "preferences.pagesAndLinks.list")
      await E2EInput.click(at: NSPoint(x: toggle.midX, y: toggle.midY), in: w)
      try await ctx.waitUntil("the switch turns it on", timeout: 3) { app.preferences.multipleEmptyPages }
      try await self.windowAtRest(ctx, "multiple empty pages light settled", in: w)
      ctx.capture(w, "settings-multiple-empty-pages-light")
      app.colorScheme = .dark
      try await self.waitAppearance(ctx, in: w, dark: true)
      ctx.capture(w, "settings-multiple-empty-pages-dark")
      app.colorScheme = .light
      env.modals.dismiss()
      try await ctx.waitUntil("Settings closed", timeout: 2) { env.modals.modal == nil }

      for count in 1...3 {
        env.run(.newPage, keyboardShortcut: true)
        try await ctx.waitUntil("New page \(count): another row, its search ready", timeout: 3) {
          emptyRows() == count && app.displayedPrimaryTab === ws.primaryTab && env.isEmbeddedNewPageSearch(env.modals.modal)
        }
      }
      let last = try ctx.unwrap(ws.primaryTab, "the last one")
      try await self.windowAtRest(ctx, "three empty pages settled", in: w)
      ctx.capture(w, "multiple-empty-pages-three")
      env.modals.clickOut(keyboardShortcut: true)
      // Negative soak: Esc must keep the empty page rather than pruning it.
      _ = await ctx.poll(timeout: 0.2) { ws.primaryTab !== last || emptyRows() != 3 }
      ctx.expect(ws.primaryTab === last && emptyRows() == 3, "Esc keeps the page")

      app.actions.goToTab(a)
      try await ctx.waitUntil("left: all three stay", timeout: 3) { app.displayedPrimaryTab === a && env.modals.modal == nil }
      // Negative soak: leaving the empty pages must keep all three rows.
      _ = await ctx.poll(timeout: 0.3) { emptyRows() != 3 }
      ctx.expectEqual(emptyRows(), 3, "empty pages after leaving them")
      app.actions.goToTab(last)
      try await ctx.waitUntil("back on one", timeout: 3) { app.displayedPrimaryTab === last }
      // An address opened there goes in that page, the others untouched.
      ctx.expect(env.modals.modal != nil || env.openEmbeddedNewPageSearch(inSide: false), "its search opens")
      app.navigate(tabID: last.id, to: try ctx.fixture("/nav/b.html"))
      try await ctx.waitUntil("used: two empty ones left", timeout: 5) { emptyRows() == 2 && ws.primaryTab === last }
      app.actions.removeTab(last)
      try await ctx.waitUntil("closed", timeout: 3) { !ws.tabs.contains(last) }
      ctx.capture(w, "multiple-empty-pages-after")
    }

    // With "Allow multiple empty pages" on, what's typed in an empty page's search is there when the page is shown again,
    // each page its own, across pages and workspaces: with the caret back after it in Classic, at rest in Modern (Dew
    // keeps its single keys) until its search is asked for. A page a workspace switch opened stays too once typed in.
    s.test("settings: Allow multiple empty pages keeps what's typed in each empty page",
           timeout: 90, requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let system = try ctx.unwrap(app.commandSystem, "command system")
      let env = system.env
      let saved = (multiple: app.preferences.multipleEmptyPages, mode: env.settings.settings.shortcutMappingMode,
                   landing: app.preferences.workspaceSwitchLanding)
      let start = app.currentWorkspace
      let tree = try await ctx.workspace(d, "Typed Pages", tree: [("a", [])], urls: [try ctx.fixture("/nav/a.html")])
      let otherTree = try await ctx.workspace(d, "Typed Pages, other", tree: [("b", [])], urls: [try ctx.fixture("/nav/b.html")])
      ctx.onCleanup {
        env.modals.dismiss()
        app.preferences.workspaceSwitchLanding = saved.landing
        app.preferences.multipleEmptyPages = saved.multiple
        if env.settings.settings.shortcutMappingMode != saved.mode { env.setMappingMode(saved.mode) }
        if let start { app.actions.goToWorkspace(start, opensNewPage: false) }
        await d.e2eDeleteWorkspace(id: tree.ws)
        await d.e2eDeleteWorkspace(id: otherTree.ws)
      }
      let ws = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == tree.ws }, "workspace")
      let other = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == otherTree.ws }, "the other workspace")
      let a = try ctx.unwrap(ws.tabs.first, "a")
      app.preferences.multipleEmptyPages = true
      app.preferences.workspaceSwitchLanding = .lastVisited
      try await ctx.env.ensureForeground(w)

      /// The text in the New Page's field on screen; nil when its field at rest (no text) or none shows.
      @MainActor func shownText(_ view: NSView? = w.contentView, inHost: Bool = false) -> String? {
        guard let view, !view.isHidden, (view as? NewPageSearchHost)?.inSide != true else { return nil }
        if inHost, let field = view as? NavigableNSTextField { return field.stringValue }
        for sub in view.subviews { if let text = shownText(sub, inHost: inHost || view is NewPageSearchHost) { return text } }
        return nil
      }
      @MainActor func fieldHasKeyboard() -> Bool {
        env.isEmbeddedNewPageSearch(env.modals.modal) && CommandBarFieldRegistry.field?.currentEditor() != nil
      }
      @MainActor func newPage(typing text: String) async throws -> BrowserTab {
        await E2EInput.press(Character("t"), modifiers: .command, in: w)
        try await ctx.waitUntil("⌘T: a New Page with an empty field", timeout: 4) {
          fieldHasKeyboard() && app.displayedPrimaryTab === ws.primaryTab && ws.primaryTab?.isFreshNewPage == true && shownText() == ""
        }
        await E2EInput.type(text, in: w)
        try await ctx.waitUntil("typed “\(text)”", timeout: 3) { system.currentLazySearchModel?.searchText == text }
        return try ctx.unwrap(ws.primaryTab, "the New Page")
      }

      for mode in [ShortcutMappingMode.classic, .modern] {
        if env.settings.settings.shortcutMappingMode != mode { env.setMappingMode(mode) }
        app.actions.goToTab(a)
        try await ctx.waitUntil("\(mode): on a", timeout: 3) { app.displayedPrimaryTab === a && env.modals.modal == nil }
        let first = try await newPage(typing: "alpha one")
        let second = try await newPage(typing: "beta two")
        app.actions.goToTab(first)
        try await ctx.waitUntil("\(mode): the first page's own text is back", timeout: 4) {
          app.displayedPrimaryTab === first && shownText() == "alpha one"
        }
        if mode == .modern {
          try await self.windowAtRest(ctx, "modern: switched back settled", in: w)
          // Negative soak: Modern mode must leave the field at rest without stealing focus.
          _ = await ctx.poll(timeout: 0.4) { env.modals.modal != nil || fieldHasKeyboard() }
          ctx.expect(env.modals.modal == nil && !fieldHasKeyboard(), "Modern: at rest, no caret")
          ctx.capture(w, "typed-back-modern-at-rest")
          await E2EInput.press(.space, in: w)
        }
        try await ctx.waitUntil("\(mode): its field has the keyboard", timeout: 4) { fieldHasKeyboard() }
        try await self.windowAtRest(ctx, "\(mode): field settled", in: w)
        await E2EInput.type("!", in: w)
        try await ctx.waitUntil("\(mode): typing goes on after it", timeout: 3) { system.currentLazySearchModel?.searchText == "alpha one!" }
        ctx.capture(w, "typed-back-\(mode)")

        app.actions.goToWorkspace(other, opensNewPage: false)
        try await ctx.waitUntil("\(mode): in another workspace", timeout: 3) { app.currentWorkspace === other }
        try await self.windowAtRest(ctx, "\(mode): other workspace settled", in: w)
        app.actions.goToWorkspace(ws, opensNewPage: false)
        try await ctx.waitUntil("\(mode): still there after another workspace", timeout: 4) {
          app.displayedPrimaryTab === first && shownText() == "alpha one!"
        }
        app.actions.goToTab(second)
        try await ctx.waitUntil("\(mode): the second page has its own", timeout: 4) {
          app.displayedPrimaryTab === second && shownText() == "beta two"
        }
        for page in [first, second] { app.actions.removingTab(page, userInitiated: false, canUndo: false) }
      }

      // Modern: typed in Side and left there with a click, then sent to Main with another page left in Side: the text shows.
      let sidePage = try ctx.unwrap(app.actions.createTab(in: ws, url: try ctx.fixture("/nav/c.html"), switchToTab: true, displayInSideView: true),
                                    "a side page")
      try await ctx.waitUntil("Side shows it", timeout: 4) { app.displayedSecondaryTab === sidePage }
      env.run(.newPageInSide, keyboardShortcut: true)
      try await ctx.waitUntil("a New Page in Side, its search open", timeout: 4) {
        ws.secondaryTab?.isFreshNewPage == true && app.displayedSecondaryTab === ws.secondaryTab && fieldHasKeyboard()
      }
      let moved = try ctx.unwrap(ws.secondaryTab, "the Side New Page")
      await E2EInput.type("side words", in: w)
      try await ctx.waitUntil("typed in Side", timeout: 3) { system.currentLazySearchModel?.searchText == "side words" }
      ctx.expect(env.leaveNewPagesOwnSearchOnClickOut(), "a click out leaves its search")
      app.actions.toggleTabInSideView(moved)
      try await ctx.waitUntil("in Main, its text with it", timeout: 4) { app.displayedPrimaryTab === moved && shownText() == "side words" }
      ctx.expect(env.modals.modal == nil, "still at rest")
      ctx.expect(app.displayedSecondaryTab === sidePage, "Side on its other page")
      for page in [moved, sidePage] { app.actions.removingTab(page, userInitiated: false, canUndo: false) }

      app.actions.goToTab(a)
      app.preferences.workspaceSwitchLanding = .newPage
      app.actions.goToWorkspace(other)
      try await ctx.waitUntil("the other workspace's New Page", timeout: 4) { app.currentWorkspace === other && fieldHasKeyboard() }
      let kept = try ctx.unwrap(other.primaryTab, "its page")
      await E2EInput.type("later", in: w)
      try await ctx.waitUntil("typed there", timeout: 3) { system.currentLazySearchModel?.searchText == "later" }
      try await self.windowAtRest(ctx, "typed text settled", in: w)
      app.actions.goToTab(a)
      try await ctx.waitUntil("back on a", timeout: 3) { app.displayedPrimaryTab === a }
      try await self.windowAtRest(ctx, "back on a settled", in: w)
      app.actions.goToTab(kept)
      try await ctx.waitUntil("the page kept it", timeout: 4) { app.displayedPrimaryTab === kept && shownText() == "later" }

      // Into that workspace again: that page, its caret after the text, so typing adds to it.
      app.actions.goToTab(a)
      try await ctx.waitUntil("on a again", timeout: 3) { app.displayedPrimaryTab === a }
      try await self.windowAtRest(ctx, "on a again settled", in: w)
      app.actions.goToWorkspace(other)
      try await ctx.waitUntil("the page kept, ready to type", timeout: 4) {
        app.displayedPrimaryTab === kept && fieldHasKeyboard() && shownText() == "later"
      }
      try await self.windowAtRest(ctx, "kept page field settled", in: w)
      await E2EInput.type(" on", in: w)
      try await ctx.waitUntil("typing goes on after it", timeout: 3) { system.currentLazySearchModel?.searchText == "later on" }

      // A page picked from it that's open elsewhere: its search was used, so no blank page is kept.
      let model = try ctx.unwrap(system.currentLazySearchModel, "its search")
      model.searchText = "Nav A"
      let row = try ctx.unwrap(model.flatOptions.firstIndex {
        switch $0.action {
        case .tab(let id, _): id == a.id
        case .historyItem(_, let open, _): open == a.id
        default: false
        }
      }, "a's row in \(model.flatOptions.map(\.title))")
      model.choose(at: row)
      try await ctx.waitUntil("on a, picked from it", timeout: 4) { app.displayedPrimaryTab === a }
      ctx.expect(!other.tabs.contains(kept), "the page it was picked from went")
    }

    // Settings › Pages & Links › Pages › "When switching workspaces": picks Last visited page or New page, captures
    // Light & Dark stills of the row in Settings, then verifies switching workspaces opens a New Page ready to search
    // and Esc stays in that workspace and returns to its last visited page.
    s.test("settings: When switching workspaces opens a new page and Esc returns to the last visited page",
           requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let commands = try ctx.unwrap(E2EDrivers.commands, "command driver")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let saved = (landing: app.preferences.workspaceSwitchLanding, scheme: app.colorScheme)
      let first = try await ctx.workspace(d, "Switch A", tree: [("a", [])], urls: [try ctx.fixture("/nav/a.html")])
      let second = try await ctx.workspace(d, "Switch B", tree: [("b1", []), ("b2", [])],
                                           urls: [try ctx.fixture("/nav/b.html"), try ctx.fixture("/nav/c.html")])
      ctx.onCleanup {
        env.modals.dismiss()
        app.preferences.workspaceSwitchLanding = saved.landing
        app.colorScheme = saved.scheme
        await d.e2eDeleteWorkspace(id: first.ws)
        await d.e2eDeleteWorkspace(id: second.ws)
      }
      let wsA = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == first.ws }, "wsA")
      let wsB = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == second.ws }, "wsB")
      let b2 = try ctx.unwrap(wsB.tabs.first { $0.id.uuidString == second["b2"] }, "b2")
      app.actions.goToTab(b2)
      await d.e2eSelectTab(id: first["a"])

      @MainActor func findPopUp(in view: NSView?) -> LazyPopUp? {
        guard let view else { return nil }
        if let popup = view as? LazyPopUp, popup.accessibilityIdentifier() == "preferences.picker.When switching workspaces" { return popup }
        for sub in view.subviews { if let found = findPopUp(in: sub) { return found } }
        return nil
      }

      app.preferences.workspaceSwitchLanding = .lastVisited
      app.colorScheme = .light
      env.modals.present(.accountPreferences(.pagesAndLinks))
      _ = try await ctx.visibleControl("preferences.picker.When switching workspaces", in: w, "When switching workspaces picker",
                                       scrollingIn: "preferences.pagesAndLinks.list")
      _ = try? await ctx.visibleControl("preferences.toggle.Automatic Picture in Picture", in: w,
                                        "Automatic Picture in Picture toggle",
                                        scrollingIn: "preferences.pagesAndLinks.list")
      try await ctx.waitUntil("settings.workspace-switch-landing anchor visible", timeout: 2) {
        UIAnchors.visibleFrame("settings.workspace-switch-landing", in: w) != nil
      }
      let popup = try ctx.unwrap(findPopUp(in: w.contentView), "When switching workspaces LazyPopUp")
      ctx.expectEqual(popup.titleOfSelectedItem, WorkspaceSwitchLanding.lastVisited.title, "starts on Last visited page")
      try await self.windowAtRest(ctx, "workspace switch last-visited light settled", in: w)
      ctx.capture(w, "settings-workspace-switch-last-visited-light")
      ctx.capture2x(w.contentView, "settings-workspace-switch-last-visited-light-2x")

      // Switch to New page through the picker menu, as a user click does.
      if let menu = popup.menu {
        popup.menuNeedsUpdate(menu)
        let idx = try ctx.unwrap(menu.items.firstIndex { $0.title == WorkspaceSwitchLanding.newPage.title }, "New page menu item")
        popup.selectItem(at: idx)
        popup.sendAction(popup.action, to: popup.target)
      }
      try await ctx.waitUntil("workspaceSwitchLanding is newPage", timeout: 2) { app.preferences.workspaceSwitchLanding == .newPage }
      ctx.expectEqual(popup.titleOfSelectedItem, WorkspaceSwitchLanding.newPage.title, "picker shows New page")
      try await self.windowAtRest(ctx, "workspace switch new-page light settled", in: w)
      ctx.capture(w, "settings-workspace-switch-new-page-light")
      ctx.capture2x(w.contentView, "settings-workspace-switch-new-page-light-2x")

      app.colorScheme = .dark
      try await self.waitAppearance(ctx, in: w, dark: true)
      ctx.capture(w, "settings-workspace-switch-new-page-dark")
      ctx.capture2x(w.contentView, "settings-workspace-switch-new-page-dark-2x")
      env.modals.dismiss()
      try await ctx.waitUntil("Settings closed", timeout: 2) { env.modals.modal == nil }

      // Switching to wsB lands on a fresh New Page with its embedded search ready.
      app.pickWorkspace(wsB)
      try await ctx.waitUntil("wsB lands on fresh New Page with embedded search", timeout: 3) {
        app.currentWorkspace === wsB && wsB.primaryTab?.isFreshNewPage == true && commands.e2eIsCommandBarOpen
      }
      ctx.expect(env.isEmbeddedNewPageSearch(env.modals.modal) && !env.floatingLazySearchShown,
                 "embedded New Page search, no floating bar over it")

      // Esc stays in wsB, removes the unused New Page, and loads b2 (last visited in wsB).
      env.modals.clickOut(keyboardShortcut: true)
      try await ctx.waitUntil("Esc stays in wsB on last visited page b2", timeout: 4) {
        app.currentWorkspace === wsB && wsB.primaryTab === b2 && !commands.e2eIsCommandBarOpen
      }
      ctx.expect(!wsB.tabs.contains(where: \.isFreshNewPage), "unused New Page pruned")

      // Switching wsB -> wsA -> wsB without Esc keeps wsA's last visited page intact.
      // Swipe chain starting on wsA's unused New Page dismisses wsA's stale embedded search and opens wsB's.
      app.pickWorkspace(wsA)
      try await ctx.waitUntil("wsA lands on fresh New Page", timeout: 3) {
        app.currentWorkspace === wsA && wsA.primaryTab?.isFreshNewPage == true && commands.e2eIsCommandBarOpen
      }
      app.holdPresentation()
      app.swipeLanding()
      app.actions.goToWorkspace(wsB)
      app.holdLanded()
      ctx.expect(app.presentationHold != nil && app.pendingNewPageCommandBar,
                 "swipe hold defers wsB's New Page search until the chain settles")
      app.releasePresentation(fade: true)
      try await ctx.waitUntil("swipe from wsA's New Page opens wsB's fresh New Page search", timeout: 3) {
        guard app.currentWorkspace === wsB, let freshB = wsB.primaryTab, freshB.isFreshNewPage,
              case .lazySearch(let req)? = env.modals.modal else { return false }
        return req.newPageID == freshB.id && env.isEmbeddedNewPageSearch(env.modals.modal)
      }
      ctx.expectEqual(wsA.primaryTab?.id.uuidString, first["a"], "wsA's last visited page restored when leaving without Esc")
      ctx.expect(!wsA.tabs.contains(where: \.isFreshNewPage), "wsA's unused New Page pruned")
      env.modals.clickOut(keyboardShortcut: true)
      try await ctx.waitUntil("Esc restores b2 again", timeout: 4) {
        app.currentWorkspace === wsB && wsB.primaryTab === b2 && !commands.e2eIsCommandBarOpen
      }
    }

    // Settings › Pages & Links › "When closing a page": picked there, closing the page on screen goes back to the one
    // visited before it, not on to the next in the list.
    s.test("settings: When closing a page goes back to the last visited page", requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let saved = (after: app.preferences.pageAfterClosing, scheme: app.colorScheme)
      let made = try await ctx.workspace(d, "Closing", tree: [("a", []), ("b", []), ("c", []), ("e", [])],
                                         urls: try ["/nav/a.html", "/nav/b.html", "/nav/c.html", "/nav/a.html"].map { try ctx.fixture($0) })
      ctx.onCleanup {
        env.modals.dismiss()
        app.preferences.pageAfterClosing = saved.after
        app.colorScheme = saved.scheme
        await d.e2eDeleteWorkspace(id: made.ws)
      }
      @MainActor func findPopUp(in view: NSView?) -> LazyPopUp? {
        guard let view else { return nil }
        if let popup = view as? LazyPopUp, popup.accessibilityIdentifier() == "preferences.picker.When closing a page" { return popup }
        for sub in view.subviews { if let found = findPopUp(in: sub) { return found } }
        return nil
      }

      app.preferences.pageAfterClosing = .nextInList
      app.colorScheme = .light
      env.modals.present(.accountPreferences(.pagesAndLinks))
      _ = try await ctx.visibleControl("preferences.picker.When closing a page", in: w, "When closing a page picker",
                                       scrollingIn: "preferences.pagesAndLinks.list")
      let popup = try ctx.unwrap(findPopUp(in: w.contentView), "When closing a page LazyPopUp")
      ctx.expectEqual(popup.titleOfSelectedItem, PageAfterClosing.nextInList.title, "starts on Next in the list")
      let menu = try ctx.unwrap(popup.menu, "its menu")
      popup.menuNeedsUpdate(menu)
      let index = try ctx.unwrap(menu.items.firstIndex { $0.title == PageAfterClosing.lastVisited.title }, "Last visited page menu item")
      popup.selectItem(at: index)
      popup.sendAction(popup.action, to: popup.target)
      try await ctx.waitUntil("the setting followed", timeout: 2) { app.preferences.pageAfterClosing == .lastVisited }
      ctx.expectEqual(popup.titleOfSelectedItem, PageAfterClosing.lastVisited.title, "picker shows Last visited page")
      await ctx.sleep(0.4)
      ctx.capture(w, "settings-page-after-closing-light")
      ctx.capture2x(w.contentView, "settings-page-after-closing-light-2x")
      app.colorScheme = .dark
      await ctx.sleep(0.5)
      ctx.capture(w, "settings-page-after-closing-dark")
      env.modals.dismiss()
      try await ctx.waitUntil("Settings closed", timeout: 2) { env.modals.modal == nil }

      for name in ["a", "e", "b"] { await d.e2eSelectTab(id: made[name]) }
      await d.e2eCloseTab(id: made["b"])
      try await ctx.waitUntil("back on e, visited before b", timeout: 3) { d.e2eActiveTabID() == made["e"] }

      // A favorite counts as well: a link in it opens in Peek, kept as a page and marked as done, back on the favorite.
      // e, under the favorite, stays the workspace's page.
      let favoritesBefore = Set(app.library.allFavorites.map(\.id))
      ctx.onCleanup { Self.removeFavorites(app, except: favoritesBefore) }
      try ctx.require(app.actions.favoritePlacesLeft >= 1, "a free favorite place", "\(favoritesBefore.count) favorites")
      let favorite = try ctx.unwrap(app.actions.addFavorite(url: try ctx.fixture("/popup/links.html"), open: false), "favorite")
      try await ctx.waitUntil("its tile shows", timeout: 3) { Self.favoriteTileFrame(app, favorite, in: w) != nil }
      let tile = try ctx.unwrap(Self.favoriteTileFrame(app, favorite, in: w), "its tile")
      await E2EInput.click(at: NSPoint(x: tile.midX, y: tile.midY), in: w)
      try await ctx.waitUntil("the favorite is shown", timeout: 10) { app.displayedPrimaryTab === favorite }
      let page = try await ctx.readyBrowser(d, w, favorite.id.uuidString, fixtureReady: false)
      try await ctx.loadFixture(page, "/popup/links.html")
      try await Self.favoriteDocumentSettled(ctx, page)
      try await self.windowAtRest(ctx, "the favorite's page at rest", in: w)
      @MainActor func peeked() -> Bool { app.runtime.popupHandle(for: favorite).map { app.runtime.isPeek($0) } == true }
      await E2EInput.click(at: try await ctx.windowPoint(for: "#blank", handle: page), in: w)
      // Once in a while the first click right after a page loaded isn't taken (`favoriteLeaveByScript`): once more, said.
      if !(await ctx.poll(timeout: 3) { peeked() }) {
        ctx.log("the first click didn't open the link: clicking it again")
        await E2EInput.click(at: try await ctx.windowPoint(for: "#blank", handle: page), in: w)
      }
      try await ctx.waitUntil("its link opens in Peek", timeout: 10) {
        peeked() && app.runtime.popupHandle(for: favorite)?.state.isLoading == false && E2EViewFrames.frame("peek.keep", in: w) != nil
      }
      await ctx.sleep(0.6)
      ctx.capture(w, "page-after-closing-favorite-1-peek")
      let keep = try ctx.unwrap(E2EViewFrames.frame("peek.keep", in: w), "Keep as page")
      await E2EInput.click(at: NSPoint(x: keep.midX, y: keep.midY), in: w)
      try await ctx.waitUntil("the Peek is a page, shown", timeout: 5) { app.displayedPrimaryTab?.liveState.opener === favorite }
      let kept = try ctx.unwrap(app.displayedPrimaryTab, "the kept page")
      await ctx.sleep(0.6)
      ctx.capture(w, "page-after-closing-favorite-2-kept")
      env.run(.doneMainPage, keyboardShortcut: true)
      try await ctx.waitUntil("the kept page is closed", timeout: 5) { app.displayedPrimaryTab !== kept }
      await ctx.sleep(0.6)
      ctx.capture(w, "page-after-closing-favorite-3-closed")
      ctx.expect(app.displayedPrimaryTab === favorite, "back on the favorite it was opened from",
                 app.displayedPrimaryTab?.titleForTabRow ?? "no page")
      await d.e2eSelectTab(id: made["e"])
      try await ctx.waitUntil("e again", timeout: 5) { d.e2eActiveTabID() == made["e"] }

      // In the split screen the Side page closed goes back to the side page shown before it; Main stays.
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == made.ws }, "workspace")
      let sides = try ["/nav/a.html", "/nav/b.html", "/nav/c.html"].map { path in
        try ctx.unwrap(app.actions.createTab(in: workspace, url: try ctx.fixture(path), switchToTab: true, displayInSideView: true), "side page")
      }
      ctx.onCleanup {
        workspace.liveState.focusedOn = .primary
        if app.effects.isSplitScreenOpen { app.effects.setSplitScreen(open: false) }
      }
      app.actions.goToTab(sides[0])
      try await ctx.waitUntil("the split screen shows the first side page", timeout: 5) { app.displayedSecondaryTab === sides[0] }
      await d.e2eCloseTab(id: sides[0].id.uuidString)
      try await ctx.waitUntil("Side is back on the page shown before", timeout: 5) { app.displayedSecondaryTab === sides[2] }
      ctx.expect(app.effects.isSplitScreenOpen, "the split screen stays open")
      ctx.expectEqual(d.e2eActiveTabID(), made["e"], "Main keeps its page")
      ctx.capture(w, "page-after-closing-split")
      app.preferences.pageAfterClosing = .nextInList
      await d.e2eSelectTab(id: made["a"])
      await d.e2eCloseTab(id: made["a"])
      try await ctx.waitUntil("set back: on to c, the next in the list", timeout: 3) { d.e2eActiveTabID() == made["c"] }
    }
  }
}

extension E2EContext {
  /// `view` drawn at 2x into a PNG artifact (the hosts' screens are 1x): AppKit draws it, so effects macOS composites on
  /// top (glass behind it, shadows outside it) don't show; the 1x `capture` of its window has them.
  func capture2x(_ view: NSView?, _ name: String) {
    guard let view, view.bounds.width > 0, view.bounds.height > 0,
          let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width * 2), pixelsHigh: Int(view.bounds.height * 2),
                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                     bytesPerRow: 0, bitsPerPixel: 0) else { return }
    rep.size = view.bounds.size
    view.cacheDisplay(in: view.bounds, to: rep)
    if let png = rep.representation(using: .png, properties: [:]) { _ = attach(png, name: E2EContext.slug(name) + ".png") }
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

/// Settings' sheets, for specs in other suites too (Settings › AI's rows: `E2EContext.showEveryAIRow`, in `Private/`).
extension E2EContext {
  /// Clicks a Settings row's button that opens a sheet over Settings (`preferences.button.<button>`, scrolled into view on
  /// `page`) and waits for the sheet (`preferences.sheet.<sheet>`).
  func openSettingsSheet(_ button: String, sheet: String, on page: String, in w: NSWindow) async throws {
    let f = try await visibleControl("preferences.button.\(button)", in: w, "\(button) button", scrollingIn: "preferences.\(page).list")
    await E2EInput.click(at: NSPoint(x: f.midX, y: f.midY), in: w)
    try await waitUntil("the \(sheet) sheet is up", timeout: 3) { E2EViewFrames.frame("preferences.sheet.\(sheet)", in: w) != nil }
  }

  /// Closes the sheet over Settings with its ✕ and waits for it to go.
  func closeSettingsSheet(_ sheet: String, in w: NSWindow) async throws {
    let close = try await visibleControl("preferences.sheet.close", in: w, "the sheet's ✕")
    await E2EInput.click(at: NSPoint(x: close.midX, y: close.midY), in: w)
    try await waitUntil("the \(sheet) sheet closed", timeout: 3) { E2EViewFrames.frame("preferences.sheet.\(sheet)", in: w) == nil }
  }
}

#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

extension UISuites {
  /// The Dew logo in the app's windows (`SetupLogo`, as `DewLogoImage`), 32 pt across.
  @MainActor
  static func renderedDewLogo() -> NSImage? {
    SetupLogo.image().map { NSImage(cgImage: $0, size: NSSize(width: 32, height: 32)) }
  }
}

/// Where a Settings › Passwords & AutoFill list's card sits (points): its top under the list's top (the toolbar), its left
/// edge and width in the list, its bottom over the list's bottom, its corner, and its header's and first row's left edges
/// in it.
private struct AutofillListLook {
  var top, left, width, bottom, radius, header, row: CGFloat
  func matches(_ o: AutofillListLook) -> Bool {
    let a = [top, left, width, bottom, radius, header, row], b = [o.top, o.left, o.width, o.bottom, o.radius, o.header, o.row]
    return zip(a, b).allSatisfy { abs($0 - $1) < 0.5 }
  }
}
