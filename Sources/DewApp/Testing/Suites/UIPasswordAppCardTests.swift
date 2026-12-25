#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

/// Enpass listed only with its app here (`listedOnlyWithApp`), then as the default password manager (`PasswordAppCard`):
/// its extension installs from the Web Store as for a person,
/// then the needs-you card says what this Mac needs. No Enpass app: Get the Enpass app (its download page in a new page,
/// the card stays). The app arrives and Dew comes back to the front: Connect Enpass to Dew, Open Enpass opens it, Done
/// ends it for good. "On this Mac" under the managers whose app is here, in the chooser and in Settings' menu, Dew
/// Keychain first. 1Password as the default: Connect 1Password to Dew only with its app here. The Mac's apps and the opener are fakes (`appLocator`, `openApp`); the store is real (network).
final class UIPasswordAppCardSuites: E2ESuiteProvider {
  static let enpass = "kmcfomidfpdkfieipokbalgegidffkal"
  static let onePassword = "aeblfdkhhhdcdjpifhhbdiojplfjncoa"

  override func suites() -> [E2ESuite] {
    [E2ESuite("password-app", explicitOnly: true) { s in
      s.summary = "Enpass the default: Get the Enpass app, then Connect Enpass to Dew; On this Mac in the lists; 1Password: Connect"
      s.test("Enpass from the store: Get the app, the app arrives, Connect; Open and Done; On this Mac in the chooser and Settings",
             timeout: 420, requires: [.shellDriver, .realEngine, .captures]) { ctx in
        let (_, w) = try await ctx.shell()
        let app = try ctx.unwrap(E2EDew.app, "app")
        let system = try ctx.unwrap(app.extensions, "extensions system")
        let model = system.model
        let enpass = Self.enpass
        var installed: Set<String> = ["com.1password.1password"]
        var opened: [URL] = []
        let savedDefault = model.settings.defaultPasswordManager
        let savedLocator = system.appLocator
        let savedOpen = system.openApp
        system.appLocator = { installed.contains($0) ? URL(fileURLWithPath: "/Applications/\($0).app") : nil }
        system.openApp = { opened.append($0) }
        // A pick installs its extension by itself, as for a person (off under automation: `installsDefaultExtensions`).
        system.installsDefaultExtensions = true
        model.forgetPasswordAppCardDismissed(enpass)
        ctx.onCleanup {
          system.installsDefaultExtensions = false
          system.appLocator = savedLocator
          system.openApp = savedOpen
          model.forgetPasswordAppCardDismissed(enpass)
          system.env.modals.dismiss()
          system.setDefaultPasswordManager(savedDefault == enpass ? ExtensionDefaults.builtIn : savedDefault)
          try? await ctx.engine.extensions.uninstall(enpass)
        }
        @MainActor func card(_ stage: PasswordAppCard.Stage) -> String { "needsYou.card.passwordApp.\(enpass).\(stage.rawValue)" }
        @MainActor func shows(_ stage: PasswordAppCard.Stage) -> Bool { E2EViewFrames.frame(card(stage), in: w) != nil }
        @MainActor func click(_ id: String) async throws {
          // After the card's guard (no answer in the double-click interval after it came up, `NeedsYou.inGuard`).
          _ = try await ctx.visibleControl(id, in: w, id)
          await ctx.sleep(0.7)
          let f = try await ctx.visibleControl(id, in: w, id)
          await E2EInput.click(at: NSPoint(x: f.midX, y: f.midY), in: w)
        }
        @MainActor func backToFront() async {
          NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
          await ctx.sleep(0.5)
        }

        /// Settings' password manager menu, open, light and dark (the whole list in one picture; the chooser scrolls).
        @MainActor func settingsMenu(_ name: String) async throws {
          system.env.modals.present(.accountPreferences(.passwordManager), keyboardShortcut: false)
          await ctx.sleep(1.2)
          let popup = try ctx.unwrap(NSApp.windows.lazy.compactMap { Self.popUp(in: $0.contentView, id: "preferences.picker.Password manager") }.first,
                                     "Settings' picker")
          await Self.captureOpenMenu(ctx, popup, name)
          system.env.modals.dismiss()
          await ctx.sleep(0.4)
        }

        /// Settings' password manager menu as it opens (its rows, separators out).
        @MainActor func settingsTitles() throws -> [String] {
          let popup = try ctx.unwrap(NSApp.windows.lazy.compactMap { Self.popUp(in: $0.contentView, id: "preferences.picker.Password manager") }.first,
                                     "Settings' picker")
          let menu = try ctx.unwrap(popup.menu, "its menu")
          popup.menuNeedsUpdate(menu)
          return menu.items.filter { !$0.isSeparatorItem }.map(\.title)
        }

        try await ctx.step("Enpass in the list only with its app: not offered without it, On this Mac with it") {
          ctx.expect(model.info(enpass) == nil && system.currentPasswordManager != enpass, "Enpass not in yet")
          ctx.expect(!system.passwordManagerChoices.contains { $0.id == enpass }, "not offered without its app")
          ctx.expectEqual(system.passwordManagerChoices.first { $0.title == "Bitwarden" }?.id, ExtensionDefaults.passwordManagers[4].id,
                          "the others stay, app or not")
          try await settingsMenu("password-app-listed-no-app")
          // Settings stays open while the app comes: back in Dew, its menu gains Enpass, right under Dew Keychain.
          system.env.modals.present(.accountPreferences(.passwordManager), keyboardShortcut: false)
          await ctx.sleep(1.2)
          let before = try settingsTitles()
          ctx.expect(!before.contains("Enpass"), "Settings: no Enpass yet", before.joined(separator: ", "))
          installed.insert("in.sinew.Enpass-Desktop.App")
          NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
          await ctx.sleep(0.4)
          let after = try settingsTitles()
          ctx.expectEqual(Array(after.prefix(3)), ["Dew Keychain", "1Password", "Enpass"],
                          "Settings, still open: Enpass in with its app, the ones on this Mac under Dew Keychain")
          system.env.modals.dismiss()
          await ctx.sleep(0.4)
          ctx.expectEqual(system.passwordManagerChoices.first { $0.id == enpass }?.subtitle, "On this Mac", "offered with its app")
          try await settingsMenu("password-app-listed-with-app")
          // The app goes again: the next step picks Enpass without it (as a pick synced from another Mac), and it stays listed.
          installed.remove("in.sinew.Enpass-Desktop.App")
        }
        try await ctx.step("Enpass picked: its extension comes in from the store, then Get the Enpass app") {
          system.setDefaultPasswordManager(enpass)
          ctx.expect(system.passwordManagerChoices.contains { $0.id == enpass }, "the pick stays listed without its app")
          try await ctx.waitUntil("Enpass installed and the default", timeout: 240, poll: 1) {
            model.info(enpass) != nil && system.currentPasswordManager == enpass
          }
          try await ctx.waitUntil("the Get card", timeout: 15) { shows(.getApp) }
          ctx.expectEqual(system.passwordAppCard?.name, "Enpass", "the card names Enpass")
          _ = try await ctx.visibleControl("needsYou.passwordApp.main", in: w, "Get Enpass")
          _ = try await ctx.visibleControl("needsYou.passwordApp.quiet", in: w, "Not now")
          ctx.expect(E2EViewFrames.frame("needsYou.passwordApp.steps", in: w) == nil, "no steps before the app is here")
          try await E2EWindowHelpers.captureBothAppearances(ctx, w, "password-app-get", always: true)
        }
        try await ctx.step("Get Enpass: its download page in a new page; the card stays") {
          let before = system.env.context.tabs.count
          try await click("needsYou.passwordApp.main")
          try await ctx.waitUntil("the download page", timeout: 10) {
            system.env.context.tabs.count > before && system.env.context.tabs.contains { $0.url?.host == "www.enpass.io" }
          }
          ctx.expect(shows(.getApp), "the card stays")
          ctx.expect(!model.settings.passwordAppCardDismissed.contains(PasswordAppCard.key(enpass, .getApp)), "not ended")
        }
        try await ctx.step("the app arrives while the Get card shows: Get does nothing but update it to Connect") {
          installed.insert("in.sinew.Enpass-Desktop.App")
          let tabs = system.env.context.tabs.count
          try await click("needsYou.passwordApp.main")
          try await ctx.waitUntil("the Connect card", timeout: 10) { shows(.connect) && !shows(.getApp) }
          ctx.expectEqual(system.env.context.tabs.count, tabs, "no download page")
          ctx.expect(opened.isEmpty, "no app opened")
          installed.remove("in.sinew.Enpass-Desktop.App")
          await backToFront()
          try await ctx.waitUntil("back to Get", timeout: 10) { shows(.getApp) }
        }
        try await ctx.step("the app arrives and Dew comes back to the front: Connect Enpass to Dew in its place") {
          installed.insert("in.sinew.Enpass-Desktop.App")
          await backToFront()
          try await ctx.waitUntil("the Connect card", timeout: 10) { shows(.connect) && !shows(.getApp) }
          _ = try await ctx.visibleControl("needsYou.passwordApp.main", in: w, "Open Enpass")
          _ = try await ctx.visibleControl("needsYou.passwordApp.quiet", in: w, "Done")
          let steps = try ctx.unwrap(E2EViewFrames.frame("needsYou.passwordApp.steps", in: w), "the steps")
          let main = try ctx.unwrap(E2EViewFrames.frame("needsYou.passwordApp.main", in: w), "Open Enpass")
          ctx.expect(steps.height < 24, "the steps on one line")
          ctx.expect(steps.minY > main.maxY, "the steps over the buttons (window points, y up)")
          try await E2EWindowHelpers.captureBothAppearances(ctx, w, "password-app-connect", always: true)
        }
        try await ctx.step("Open Enpass opens the app; the card stays for its step") {
          try await click("needsYou.passwordApp.main")
          try await ctx.waitUntil("the app opened", timeout: 5) { !opened.isEmpty }
          ctx.expectEqual(opened.first?.lastPathComponent, "in.sinew.Enpass-Desktop.App.app", "the found app")
          ctx.expect(shows(.connect), "the card stays")
        }
        try await ctx.step("On this Mac: in the chooser and Settings' menu, Dew Keychain first") {
          let choices = system.passwordManagerChoices
          ctx.expectEqual(choices.first?.id, ExtensionDefaults.builtIn, "Dew Keychain first")
          ctx.expectEqual(choices.first?.subtitle, "Dew default", "its own words")
          ctx.expectEqual(choices.first { $0.id == enpass }?.subtitle, "On this Mac", "Enpass: its app is here")
          ctx.expectEqual(choices.first { $0.title == "1Password" }?.subtitle, "On this Mac", "1Password: its app is here")
          ctx.expectEqual(choices.first { $0.title == "Bitwarden" }?.subtitle, nil, "Bitwarden: no app here")
          ctx.expectEqual(choices.prefix(4).map(\.title), ["Dew Keychain", "1Password", "Enpass", "Dashlane"],
                          "the ones on this Mac right under Dew Keychain, then the rest")
          system.env.modals.present(.chooseDefaultPasswordManager(source: .app), keyboardShortcut: false)
          await ctx.sleep(1)
          try await E2EWindowHelpers.captureBothAppearances(ctx, w, "password-app-chooser", always: true)
          system.env.modals.dismiss()
          await ctx.sleep(0.4)
          system.env.modals.present(.accountPreferences(.passwordManager), keyboardShortcut: false)
          await ctx.sleep(1.2)
          let popup = try ctx.unwrap(NSApp.windows.lazy.compactMap { Self.popUp(in: $0.contentView, id: "preferences.picker.Password manager") }.first,
                                     "Settings' picker")
          let menu = try ctx.unwrap(popup.menu, "its menu")
          popup.menuNeedsUpdate(menu)
          let subtitles = Dictionary(menu.items.filter { !$0.isSeparatorItem }.map { ($0.title, $0.subtitle ?? "") }) { a, _ in a }
          ctx.expectEqual(menu.items.first?.title, "Dew Keychain", "Dew Keychain first in Settings")
          ctx.expectEqual(subtitles["Enpass"], "On this Mac", "Settings: Enpass")
          ctx.expectEqual(subtitles["Bitwarden"], "", "Settings: Bitwarden")
          // The app goes while Settings stays open: the next open says so.
          installed.remove("com.1password.1password")
          popup.menuNeedsUpdate(menu)
          ctx.expectEqual(menu.items.first { $0.title == "1Password" }?.subtitle ?? "", "", "Settings: 1Password gone, read at the open")
          installed.insert("com.1password.1password")
          // The open menu as macOS draws it, light and dark (its own window, over Settings).
          await Self.captureOpenMenu(ctx, popup, "password-app-settings-menu")
          system.env.modals.dismiss()
          await ctx.sleep(0.4)
        }
        try await ctx.step("Done: the card goes for good, also when Dew comes back to the front") {
          try await click("needsYou.passwordApp.quiet")
          try await ctx.waitUntil("the card gone", timeout: 5) { !shows(.connect) }
          ctx.expect(model.settings.passwordAppCardDismissed.contains(PasswordAppCard.key(enpass, .connect)), "remembered on this Mac")
          await backToFront()
          ctx.expect(system.passwordAppCard == nil && !shows(.connect) && !shows(.getApp), "not again")
        }
      }
      // 1Password's extension works alone, and unlocks with its Mac app once Dew is added in that app's settings.
      s.test("1Password from the store: Connect with its app here, its steps on one line; no card with only 1Password 7 or no app; Done",
             timeout: 360, requires: [.shellDriver, .realEngine, .captures]) { ctx in
        let (_, w) = try await ctx.shell()
        let app = try ctx.unwrap(E2EDew.app, "app")
        let system = try ctx.unwrap(app.extensions, "extensions system")
        let model = system.model
        let onePassword = Self.onePassword
        var installed: Set<String> = []
        var opened: [URL] = []
        let savedDefault = model.settings.defaultPasswordManager
        let savedLocator = system.appLocator
        let savedOpen = system.openApp
        system.appLocator = { installed.contains($0) ? URL(fileURLWithPath: "/Applications/\($0).app") : nil }
        system.openApp = { opened.append($0) }
        system.installsDefaultExtensions = true
        model.forgetPasswordAppCardDismissed(onePassword)
        ctx.onCleanup {
          system.installsDefaultExtensions = false
          system.appLocator = savedLocator
          system.openApp = savedOpen
          model.forgetPasswordAppCardDismissed(onePassword)
          system.setDefaultPasswordManager(savedDefault == onePassword ? ExtensionDefaults.builtIn : savedDefault)
          try? await ctx.engine.extensions.uninstall(onePassword)
        }
        let cardID = "needsYou.card.passwordApp.\(onePassword).\(PasswordAppCard.Stage.connect.rawValue)"
        @MainActor func shows() -> Bool { E2EViewFrames.frame(cardID, in: w) != nil }
        @MainActor func click(_ id: String) async throws {
          // After the card's guard (`NeedsYou.inGuard`).
          _ = try await ctx.visibleControl(id, in: w, id)
          await ctx.sleep(0.7)
          let f = try await ctx.visibleControl(id, in: w, id)
          await E2EInput.click(at: NSPoint(x: f.midX, y: f.midY), in: w)
        }
        @MainActor func backToFront() async {
          NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
          await ctx.sleep(0.5)
        }

        try await ctx.step("1Password picked, no app or only 1Password 7 here: no card") {
          system.setDefaultPasswordManager(onePassword)
          try await ctx.waitUntil("1Password installed and the default", timeout: 240, poll: 1) {
            model.info(onePassword)?.isEnabled == true && system.currentPasswordManager == onePassword
          }
          await backToFront()
          ctx.expect(system.passwordAppCard == nil && !shows(), "no app: no card")
          installed = ["com.agilebits.onepassword7"]
          await backToFront()
          ctx.expect(system.passwordAppCard == nil && !shows(), "1Password 7 can't add a browser: no card")
        }
        try await ctx.step("its app arrives and Dew comes back to the front: Connect, its steps on one line") {
          installed.insert("com.1password.1password")
          await backToFront()
          try await ctx.waitUntil("the Connect card", timeout: 10) { shows() }
          _ = try await ctx.visibleControl("needsYou.passwordApp.main", in: w, "Open 1Password")
          _ = try await ctx.visibleControl("needsYou.passwordApp.quiet", in: w, "Done")
          let steps = try ctx.unwrap(E2EViewFrames.frame("needsYou.passwordApp.steps", in: w), "the steps")
          ctx.expect(steps.height < 24, "the steps on one line", "\(steps)")
          try await E2EWindowHelpers.captureBothAppearances(ctx, w, "password-app-connect-1password", always: true)
        }
        try await ctx.step("Open 1Password opens the app that takes Dew; the card stays for its steps") {
          try await click("needsYou.passwordApp.main")
          try await ctx.waitUntil("the app opened", timeout: 5) { !opened.isEmpty }
          ctx.expectEqual(opened.map(\.lastPathComponent), ["com.1password.1password.app"], "1Password, not 1Password 7")
          ctx.expect(shows(), "the card stays")
        }
        try await ctx.step("Done: the card goes for good") {
          try await click("needsYou.passwordApp.quiet")
          try await ctx.waitUntil("the card gone", timeout: 5) { !shows() }
          ctx.expect(model.settings.passwordAppCardDismissed.contains(PasswordAppCard.key(onePassword, .connect)), "remembered on this Mac")
          await backToFront()
          ctx.expect(system.passwordAppCard == nil && !shows(), "not again")
        }
      }
    }]
  }

  /// `popup`'s menu open, in each appearance: opened as a click opens it, its window (one of ours, at the pop-up menu
  /// level) taken alone, then closed. No capture of the screen.
  @MainActor static func captureOpenMenu(_ ctx: E2EContext, _ popup: LazyPopUp, _ name: String) async {
    guard let app = (NSApp.delegate as? AppDelegate)?.appState else { return }
    let saved = app.preferences.colorScheme
    defer { app.colorScheme = saved }
    for scheme in [ColorSchemeSetting.light, .dark] {
      app.colorScheme = scheme
      await ctx.sleep(1.2)
      let taking = MenuShot(popup)   // main-actor bound, so the timer's block may hold it
      let timer = Timer(timeInterval: 0.8, repeats: false) { _ in
        MainActor.assumeIsolated { taking.take() }
      }
      RunLoop.main.add(timer, forMode: .common)
      popup.performClick(nil)   // tracks the menu until the timer closes it
      if let shot = taking.shot, let png = WindowServerCapture.pngData(shot) {
        ctx.attach(png, name: "\(name)-\(scheme.rawValue).png", allowedWhenPrivate: true)
      } else {
        ctx.log("\(name): no menu window to take")
      }
    }
  }

  /// The open menu's picture, taken from inside its tracking loop, then the menu closed.
  @MainActor final class MenuShot {
    let popup: LazyPopUp
    var shot: CGImage?
    init(_ popup: LazyPopUp) { self.popup = popup }
    func take() {
      shot = UIPasswordAppCardSuites.menuWindowNumber().flatMap { number in
        WindowServerCapture.createImage?(.null, 1 << 3, UInt32(number), (1 << 0) | (1 << 3))?.takeRetainedValue()
      }
      popup.menu?.cancelTracking()
    }
  }

  /// This app's on-screen pop-up menu window, if one is open.
  @MainActor static func menuWindowNumber() -> Int? {
    let pid = Int(ProcessInfo.processInfo.processIdentifier)
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    let menuLevel = Int(CGWindowLevelForKey(.popUpMenuWindow))
    return list.first { ($0[kCGWindowOwnerPID as String] as? Int) == pid && ($0[kCGWindowLayer as String] as? Int ?? 0) >= menuLevel }?[kCGWindowNumber as String] as? Int
  }

  @MainActor static func popUp(in view: NSView?, id: String) -> LazyPopUp? {
    guard let view else { return nil }
    if let popup = view as? LazyPopUp, popup.accessibilityIdentifier() == id { return popup }
    for sub in view.subviews { if let found = popUp(in: sub, id: id) { return found } }
    return nil
  }
}
