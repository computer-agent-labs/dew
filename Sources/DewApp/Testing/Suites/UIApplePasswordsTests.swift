#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

/// Apple Passwords as Dew's password manager, against a stand-in for Apple's helper (`E2EAppleHelper`: no Apple account,
/// no macOS code panel; the real helper's pairing is the unit tests' and a hands-on check's). Offered only where this
/// Mac's helper accepts Dew; picking it asks for the code first, and Cancel or a wrong code changes nothing; connected,
/// Settings › Passwords shows its row; a login page's logins come from it, a sign-in asks to save there; a helper that
/// stops answering says so on the key button; with the iCloud Passwords extension in, a card asks once to remove it.
final class UIApplePasswordsSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("apple-passwords") { s in
      s.summary = "Apple Passwords against a stand-in helper: the choice, Connect with a code, its Settings row, fill, save, not answering, the iCloud Passwords card"
      let web: Set<E2ERequirement> = [.shellDriver, .commandDriver, .fixtures, .realEngine, .captures]

      s.test("apple passwords: offered where the helper accepts Dew; connect with a code (Cancel and a wrong code change nothing); fill and save through it; not answering; the iCloud Passwords card",
             timeout: 240, requires: web) { ctx in
        let (d, w, _) = try await ctx.commandTrackShell()
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
        let passwords = try ctx.unwrap(system.passwords, "PasswordsSystem wired")
        let extensions = try ctx.unwrap(system.extensions, "extensions system")
        try ctx.require(PasswordsSystem.usesTestStore, "E2E uses the in-memory stores (never the Keychain)")

        let url = try ctx.fixture("/passwords/login.html")
        let host = try ctx.unwrap(SiteMatching.host(of: url), "fixture host")
        let helper = E2EAppleHelper(logins: [host: [("e2e-apple", "e2e-apple-pass")]])
        let savedDefault = extensions.model.settings.defaultPasswordManager
        let savedOffered = ExtensionsSystem.applePasswordsOffered
        let savedInstalled = ExtensionsSystem.iCloudPasswordsInstalled
        let savedScheme = app.preferences.colorScheme
        passwords.applePasswords.e2eUse(helper, session: nil)
        ApplePasswordsConnect.e2ePairing = helper.pairing
        let savedAsked = passwords.askedToConnectAtField
        // Touch ID that answers here, so Settings' lock waits on it while Apple Passwords connects over Settings.
        let touchID = ScriptedTouchIDAuthenticator()
        let savedAuthenticator = passwords.authenticator
        passwords.authenticator = touchID
        ctx.onCleanup {
          passwords.authenticator = savedAuthenticator
          passwords.askedToConnectAtField = savedAsked
          ApplePasswordsConnect.e2ePairing = nil
          ExtensionsSystem.applePasswordsOffered = savedOffered
          ExtensionsSystem.iCloudPasswordsInstalled = savedInstalled
          extensions.model.forgetPasswordAppCardDismissed(ExtensionsSystem.iCloudPasswordsID)
          extensions.model.setDefaultPasswordManager(savedDefault)
          passwords.applePasswords.e2eUse(ApplePasswordsProcessTransport(), session: nil)
          app.colorScheme = savedScheme
          system.env.modals.dismiss()
        }
        if extensions.currentPasswordManager != ExtensionDefaults.builtIn {
          extensions.model.setDefaultPasswordManager(ExtensionDefaults.builtIn)
        }
        /// Light mode, for the review stills.
        @MainActor func still(_ window: NSWindow, _ name: String) async {
          // Settings' frosted backdrop takes longer than the window to follow a switch back from dark (the picker's two shots).
          let switching = app.colorScheme != .light
          app.colorScheme = .light
          await ctx.sleep(switching ? 1.6 : 0.8)
          E2EWindowHelpers.captureWithPopovers(ctx, window, name)
        }

        try await ctx.step("listed after Dew Keychain only where this Mac's helper accepts Dew") {
          ExtensionsSystem.applePasswordsOffered = { false }
          ctx.expect(!extensions.passwordManagerChoices.contains { $0.id == ExtensionDefaults.applePasswords }, "not where it refuses")
          ExtensionsSystem.applePasswordsOffered = { true }
          ctx.expectEqual(extensions.passwordManagerChoices.prefix(2).map(\.title), ["Dew Keychain", "Apple Passwords"], "second")
          system.env.modals.present(.chooseDefaultPasswordManager(source: .app), keyboardShortcut: false)
          await ctx.sleep(0.6)
          await still(w, "apple-passwords-chooser")
          system.env.modals.dismiss()
        }

        var settings: NSWindow?
        try await ctx.step("picked in Settings: Connect Apple Passwords over Settings; Cancel leaves Dew Keychain") {
          system.env.autofillSection = .passwords
          system.env.modals.present(.accountPreferences(.passwordManager), keyboardShortcut: false)
          try await ctx.waitUntil("Settings", timeout: 5) { PreferencesView.sheets(for: system.env) != nil }
          await ctx.sleep(1.2)
          // Settings is a window of its own: Connect Apple Passwords opens over it there, as a Settings sheet.
          settings = try ctx.unwrap(PreferencesView.sheets(for: system.env)?.window, "Settings' window")
          extensions.setDefaultPasswordManager(ExtensionDefaults.applePasswords)
          try await ctx.waitUntil("the code to type", timeout: 5) { passwords.connecting?.step == .enterCode }
          let sw = try ctx.unwrap(settings, "Settings' window")
          _ = try await ctx.visibleControl("applePasswords.code", in: sw, "the code field")
          await still(sw, "apple-passwords-connect")
          passwords.cancelConnectingApplePasswords()
          try await ctx.waitUntil("closed", timeout: 5) { passwords.connecting == nil }
          ctx.expectEqual(extensions.currentPasswordManager, ExtensionDefaults.builtIn, "Cancel: Dew Keychain still")
          ctx.expectEqual(passwords.applePasswords.state, .notConnected, "not paired")
        }

        try await ctx.step("a wrong code says so and asks for the new one; the right one makes it the choice") {
          extensions.setDefaultPasswordManager(ExtensionDefaults.applePasswords)
          try await ctx.waitUntil("the code to type", timeout: 5) { passwords.connecting?.step == .enterCode }
          let codes = helper.codesShown
          passwords.connecting?.submit("111111")
          try await ctx.waitUntil("wrong code", timeout: 5) { passwords.connecting?.step == .wrongCode }
          ctx.expectEqual(helper.codesShown, codes + 1, "a new code shown")
          ctx.expectEqual(extensions.currentPasswordManager, ExtensionDefaults.builtIn, "still Dew Keychain")
          let sw = try ctx.unwrap(settings, "Settings' window")
          await still(sw, "apple-passwords-connect-wrong-code")
          passwords.connecting?.submit(E2EAppleHelper.code)
          try await ctx.waitUntil("Apple Passwords the choice", timeout: 5) {
            extensions.currentPasswordManager == ExtensionDefaults.applePasswords && passwords.connecting == nil
          }
          ctx.expectEqual(passwords.applePasswords.state, .connected, "paired")
          ctx.expect(passwords.controller.isActive, "Dew fills")
          // Settings' lock swapped for Apple Passwords' row as the dialog closes: no Touch ID wait it started asks
          // with no words, which macOS ends Dew for.
          await ctx.sleep(0.5)
          ctx.log("Touch ID waits \(touchID.started), asked \(touchID.reasons.count)")
          ctx.expect(!touchID.reasons.contains(""), "no Touch ID wait asks with no reason")
          // The rest as E2E's own answers it.
          passwords.authenticator = savedAuthenticator
          _ = try await ctx.visibleControl("preferences.button.applePasswords.open", in: sw, "Open Passwords")
          await still(sw, "apple-passwords-settings-row")
          // Stay connected: on by default, and its switch reaches the store (the keeper's own rows are unit tests).
          let stayOn = app.preferences.passwordsStayConnected
          ctx.onCleanup { app.setBoolPreference(.passwordsStayConnected, stayOn) }
          ctx.expect(stayOn && passwords.applePasswords.stayConnected, "stays connected by default")
          let stay = try await ctx.visibleControl("preferences.toggle.applePasswords.stayConnected", in: sw, "Stay connected")
          await E2EInput.click(at: NSPoint(x: stay.midX, y: stay.midY), in: sw)
          try await ctx.waitUntil("Stay connected off", timeout: 3) {
            !app.preferences.passwordsStayConnected && !passwords.applePasswords.stayConnected
          }
          await still(sw, "apple-passwords-settings-stay-off")
          app.colorScheme = .dark
          await ctx.sleep(1.6)
          E2EWindowHelpers.captureWithPopovers(ctx, sw, "apple-passwords-settings-stay-off-dark")
          await E2EInput.click(at: NSPoint(x: stay.midX, y: stay.midY), in: sw)
          try await ctx.waitUntil("Stay connected on", timeout: 3) {
            app.preferences.passwordsStayConnected && passwords.applePasswords.stayConnected
          }
          E2EWindowHelpers.captureWithPopovers(ctx, sw, "apple-passwords-settings-row-dark")
          // Last in Settings: the picker's menu, light and dark, Apple Passwords the choice.
          let popup = try ctx.unwrap(UIPasswordAppCardSuites.popUp(in: sw.contentView, id: "preferences.picker.Password manager"),
                                     "Settings' picker")
          await UIPasswordAppCardSuites.captureOpenMenu(ctx, popup, "apple-passwords-settings-picker")
          system.env.modals.dismiss()
        }

        let tabID = await d.e2eCreateTab(url: url, workspaceID: d.e2eCurrentWorkspaceID(), parentID: nil, select: true)
        let tab = try ctx.unwrap(UUID(uuidString: tabID), "tab id")
        try await ctx.waitUntil("login page displayed", timeout: 10) { ctx.isDisplayed(d, w, tabID) }
        let browser = try ctx.unwrap(d.e2eBrowser(tabID: tabID), "page browser")
        try await ctx.waitForJS(browser, "window.__ready === true && !!document.getElementById('p')", timeout: 15)
        try await ctx.waitUntil("the login form", timeout: 10) { passwords.controller.tabsWithLoginFields.contains(tab) }

        try await ctx.step("a login field: the site's logins come from Apple Passwords, and the pick fills, asking once; a copy asks once too") {
          // Touch ID that answers here: Apple's helper asks for it before it hands over a password, so Dew asks nothing
          // of its own (no wait on the row, no card, no sheet). Without Touch ID the helper asks nothing: Dew asks, once.
          let touchID = ScriptedTouchIDAuthenticator()
          let savedAuthenticator = passwords.authenticator
          passwords.authenticator = touchID
          passwords.managerUnlock.lock()
          defer { passwords.authenticator = savedAuthenticator; passwords.managerUnlock.lock() }
          let filled = "document.getElementById('u').value === 'e2e-apple' && document.getElementById('p').value === 'e2e-apple-pass'"
          for touchIDHere in [true, false] {
            touchID.available = touchIDHere
            _ = try await ctx.js(browser, "(function () { document.getElementById('u').value = ''; document.getElementById('p').value = ''; document.activeElement.blur(); return true; })()")
            // The person's click opens the list (a field the page focuses by itself opens nothing).
            try await clickInPage(ctx, browser, w, "document.getElementById('u')")
            try await ctx.waitUntil("its logins listed", timeout: 10) {
              passwords.controller.suggestions[tab]?.visible == true && passwords.controller.suggestions[tab]?.credentials.map(\.username) == ["e2e-apple"]
            }
            // Past the list's first moments and the highlight's rest, when a row's Touch ID wait would have started.
            try await Task.sleep(for: .seconds(1.2))
            ctx.expectEqual(touchID.started, 0, "no Touch ID wait on Apple Passwords' rows (Touch ID here: \(touchIDHere))")
            passwords.controller.selectRow(tabID: tab, index: 0)
            try await ctx.waitForJS(browser, filled, timeout: 10)
            ctx.expectEqual(touchID.sheetReasons.count, touchIDHere ? 0 : 1, "Dew's own asks (Touch ID here: \(touchIDHere))")
            ctx.expectEqual(touchID.started, 0, "no Touch ID card of Dew's (Touch ID here: \(touchIDHere))")
            // A copy from Search credentials asks the same way: once, the helper's where Touch ID can answer, else Dew's.
            passwords.managerUnlock.lock()
            let asked = touchID.sheetReasons.count
            NSPasteboard.general.clearContents()
            let login = try ctx.unwrap(passwords.controller.allCredentials().first { $0.username == "e2e-apple" }, "the login to copy")
            passwords.copyPassword(login)
            try await ctx.waitUntil("the password copied (Touch ID here: \(touchIDHere))", timeout: 10) {
              NSPasteboard.general.string(forType: .string) == "e2e-apple-pass"
            }
            ctx.expectEqual(touchID.sheetReasons.count - asked, touchIDHere ? 0 : 1, "Dew's own asks on a copy (Touch ID here: \(touchIDHere))")
            ctx.expectEqual(touchID.started, 0, "no Touch ID card of Dew's on a copy (Touch ID here: \(touchIDHere))")
          }
        }

        try await ctx.step("a sign-in with a new login asks to save it in Apple Passwords; Save puts it there") {
          _ = try await ctx.js(browser, """
            (function () { var u = document.getElementById('u'), p = document.getElementById('p');
              u.value = 'e2e-apple-new'; p.value = 'e2e-apple-new-pass'; document.getElementById('login').requestSubmit(); return true; })()
            """)
          try await ctx.waitUntil("Save password modal", timeout: 10) { E2EDrivers.commands?.e2ePresentedModalID == "savePassword" }
          await still(w, "apple-passwords-save-ask")
          guard case let .savePassword(saveHost, username, password, _)? = system.env.modals.modal else {
            ctx.expect(false, "the modal asks to save a password")
            return
          }
          passwords.confirmSave(host: saveHost, originalUsername: username, username: username, password: password)
          system.env.modals.dismiss()
          try await ctx.waitUntil("in Apple Passwords", timeout: 5) {
            helper.logins[saveHost]?.contains { $0.username == "e2e-apple-new" && $0.password == "e2e-apple-new-pass" } == true
          }
        }

        try await ctx.step("the helper stops answering: the key button says so; Try again once it answers shows the logins") {
          helper.silent = true
          passwords.applePasswords.freshFor = 0
          ctx.onCleanup { passwords.applePasswords.freshFor = 60 }
          // A login field asks for the site's logins again (they're older than `freshFor`): no answer. The key button then
          // says so (with the logins already here, it asks nothing itself until one fails).
          _ = await passwords.applePasswords.loadLogins(forHost: host)
          passwords.keyButtonAction(tabID: tab)
          try await ctx.waitUntil("isn't answering", timeout: 10) {
            if case .modalAlert(let content, _)? = system.env.modals.modal { return content.title == PasswordsSystem.notAnsweringTitle }
            return false
          }
          ctx.expectEqual(passwords.applePasswords.state, .notAnswering, "not answering")
          await still(w, "apple-passwords-not-answering")
          helper.silent = false
          _ = try await ctx.visibleControl("modal.button.Try again", in: w, "Try again")
          if case .modalAlert(let content, _)? = system.env.modals.modal { content.buttons.first { $0.title == "Try again" }?.action() }
          try await ctx.waitUntil("its logins", timeout: 10) {
            if case .viewCredentials? = system.env.modals.modal { return true }
            return false
          }
          ctx.expectEqual(passwords.applePasswords.state, .connected, "answering again")
          system.env.modals.dismiss()
        }

        try await ctx.step("the iCloud Passwords extension in too: a card asks once to remove it; Keep sticks") {
          ExtensionsSystem.iCloudPasswordsInstalled = { _ in true }
          extensions.passwordAppCardMayShow()
          let card = "needsYou.card.\(NeedsYou.passwordRemoveID)"
          try await ctx.waitUntil("the card", timeout: 10) { E2EViewFrames.frame(card, in: w) != nil }
          _ = try await ctx.visibleControl("needsYou.passwordRemove.keep", in: w, "Keep")
          await still(w, "apple-passwords-remove-icloud-card")
          await ctx.sleep(0.7)  // past the card's guard
          let keep = try await ctx.visibleControl("needsYou.passwordRemove.keep", in: w, "Keep")
          await E2EInput.click(at: NSPoint(x: keep.midX, y: keep.midY), in: w)
          try await ctx.waitUntil("gone", timeout: 5) { E2EViewFrames.frame(card, in: w) == nil }
          extensions.passwordAppCardMayShow()
          ctx.expect(!extensions.iCloudPasswordsRemoveAsking, "not asked again")
        }

        try await ctx.step("Dew Keychain picked again: the helper's logins aren't listed; the helper quits, its pairing with it") {
          extensions.setDefaultPasswordManager(ExtensionDefaults.builtIn)
          try await ctx.waitUntil("Dew Keychain", timeout: 5) { passwords.usesApplePasswords == false }
          await ctx.sleep(0.3)
          ctx.expect(!passwords.controller.allCredentials().contains { $0.username == "e2e-apple" }, "Dew Keychain's own list")
          ctx.expectEqual(passwords.applePasswords.state, .notConnected, "the pairing ended with the helper")
        }

        try await ctx.step("Apple Passwords picked again asks for a new code") {
          extensions.setDefaultPasswordManager(ExtensionDefaults.applePasswords)
          try await ctx.waitUntil("the code to type", timeout: 5) { passwords.connecting?.step == .enterCode }
          ctx.expectEqual(extensions.currentPasswordManager, ExtensionDefaults.builtIn, "the choice waits on the code")
          passwords.connecting?.submit(E2EAppleHelper.code)
          try await ctx.waitUntil("Apple Passwords, paired", timeout: 5) {
            passwords.usesApplePasswords && passwords.connecting == nil && passwords.applePasswordsPaired
          }
        }

        try await ctx.step("a new launch (no pairing): the person's click on a login field asks for the code, once; the list shows once paired") {
          passwords.applePasswords.e2eUse(helper, session: nil)
          passwords.askedToConnectAtField = false
          try await ctx.waitUntil("not paired", timeout: 5) { !passwords.applePasswordsPaired }
          try await ctx.waitForJS(browser, "(() => { const u = document.getElementById('u'), p = document.getElementById('p'); u.value = ''; p.value = ''; u.blur(); return true })()",
                                  timeout: 5)
          try await clickInPage(ctx, browser, w, "document.getElementById('u')")
          try await ctx.waitUntil("the code to type", timeout: 10) { passwords.connecting?.step == .enterCode }
          await still(w, "apple-passwords-connect-at-field")
          passwords.connecting?.submit(E2EAppleHelper.code)
          try await ctx.waitUntil("paired", timeout: 5) { passwords.applePasswordsPaired && passwords.connecting == nil }
          // No second click: the list opens on the field once its logins come.
          try await ctx.waitUntil("its logins listed", timeout: 10) {
            passwords.controller.suggestions[tab]?.visible == true
              && passwords.controller.suggestions[tab]?.credentials.contains { $0.username == "e2e-apple" } == true
          }
          passwords.controller.hide(tabID: tab)
          // Canceled or not, a field asks once each launch: the key button and Settings still connect.
          passwords.applePasswords.e2eUse(helper, session: nil)
          try await ctx.waitUntil("not paired", timeout: 5) { !passwords.applePasswordsPaired }
          try await ctx.waitForJS(browser, "(() => { document.getElementById('u').blur(); return true })()", timeout: 5)
          try await clickInPage(ctx, browser, w, "document.getElementById('u')")
          await ctx.sleep(1.0)
          ctx.expect(passwords.connecting == nil, "not asked twice in one launch")
        }

        try await ctx.step("the pairing gone with Apple Passwords the choice: Settings offers Connect, which pairs again") {
          ctx.expect(!passwords.applePasswordsPaired && passwords.usesApplePasswords, "unpaired, still the choice")
          system.env.autofillSection = .passwords
          system.env.modals.present(.accountPreferences(.passwordManager), keyboardShortcut: false)
          try await ctx.waitUntil("Settings", timeout: 5) { PreferencesView.sheets(for: system.env) != nil }
          let sw = try ctx.unwrap(PreferencesView.sheets(for: system.env)?.window, "Settings' window")
          let connect = try await ctx.visibleControl("preferences.button.applePasswords.connect", in: sw, "Connect")
          await still(sw, "apple-passwords-settings-not-connected")
          await E2EInput.click(at: NSPoint(x: connect.midX, y: connect.midY), in: sw)
          try await ctx.waitUntil("the code to type", timeout: 5) { passwords.connecting?.step == .enterCode }
          passwords.connecting?.submit(E2EAppleHelper.code)
          try await ctx.waitUntil("paired", timeout: 5) { passwords.applePasswordsPaired && passwords.connecting == nil }
          _ = try await ctx.visibleControl("preferences.button.applePasswords.open", in: sw, "Open Passwords")
          ctx.expectEqual(extensions.currentPasswordManager, ExtensionDefaults.applePasswords, "still the choice")
          system.env.modals.dismiss()
        }
      }
    }]
  }
}
