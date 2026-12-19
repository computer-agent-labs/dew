#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

/// Apple Passwords as part of Dew Keychain, against a stand-in for Apple's helper (`E2EAppleHelper`: no Apple account,
/// no macOS code panel; the real helper's pairing is the unit tests' and a hands-on check's). Settings › Passwords offers
/// Connect only where this Mac's helper accepts Dew; Connect asks for the code, and Cancel or a wrong code changes
/// nothing. Connected, a login page lists Dew Keychain's logins and the Passwords app's as one, a login in both once; a
/// fill from the Passwords app asks once and leaves a copy in Dew Keychain; a sign-in's new login or password goes to
/// Apple's panel alone (no Dew offer), and Dew Keychain keeps it only after its Save; Dew asks itself only when the
/// helper can't take it; a login deleted there is kept, marked, and Dew Agent's no longer; with the iCloud
/// Passwords extension in, a card asks once to remove it; Disconnect leaves Dew Keychain's own list.
final class UIApplePasswordsSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("apple-passwords") { s in
      s.summary = "Apple Passwords in Dew Keychain against a stand-in helper: Connect with a code, one list, fill and copy, save to both, Deleted in Passwords, the iCloud Passwords card, Disconnect"
      let web: Set<E2ERequirement> = [.shellDriver, .commandDriver, .fixtures, .realEngine, .captures]

      s.test("apple passwords: connect with a code in Settings (Cancel and a wrong code change nothing); one list with Dew Keychain; fill, copy and save to both; Deleted in Passwords; the iCloud Passwords card; Disconnect",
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
        let keychain = passwords.merged.keychain
        // In both (Dew's copy older), and Dew Keychain's alone.
        try keychain.upsert(host: host, username: "e2e-apple", password: "e2e-apple-old")
        try keychain.upsert(host: host, username: "e2e-dew", password: "e2e-dew-pass")
        let savedDefault = extensions.model.settings.defaultPasswordManager
        let savedOffered = PasswordsSystem.applePasswordsOffered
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
          passwords.disconnectApplePasswords()
          ApplePasswordsConnect.e2ePairing = nil
          PasswordsSystem.applePasswordsOffered = savedOffered
          ExtensionsSystem.iCloudPasswordsInstalled = savedInstalled
          extensions.model.forgetPasswordAppCardDismissed(ExtensionsSystem.iCloudPasswordsID)
          extensions.model.setDefaultPasswordManager(savedDefault)
          for username in ["e2e-apple", "e2e-dew", "e2e-apple-new", "e2e-dew-only", "e2e-apple-only"] { try? passwords.merged.delete(host: host, username: username) }
          passwords.controller.storeDidChange()
          passwords.applePasswords.e2eUse(ApplePasswordsProcessTransport(), session: nil)
          app.colorScheme = savedScheme
          system.env.modals.dismiss()
        }
        if extensions.currentPasswordManager != ExtensionDefaults.builtIn {
          extensions.model.setDefaultPasswordManager(ExtensionDefaults.builtIn)
        }
        passwords.controller.storeDidChange()
        /// Light mode, for the review stills.
        @MainActor func still(_ window: NSWindow, _ name: String) async {
          // Settings' frosted backdrop takes longer than the window to follow a switch back from dark.
          let switching = app.colorScheme != .light
          app.colorScheme = .light
          await ctx.sleep(switching ? 1.6 : 0.8)
          E2EWindowHelpers.captureWithPopovers(ctx, window, name)
        }
        @MainActor func openSettings() async throws -> NSWindow {
          system.env.autofillSection = .passwords
          system.env.modals.present(.accountPreferences(.passwordManager), keyboardShortcut: false)
          try await ctx.waitUntil("Settings", timeout: 5) { PreferencesView.sheets(for: system.env) != nil }
          await ctx.sleep(1.2)
          return try ctx.unwrap(PreferencesView.sheets(for: system.env)?.window, "Settings' window")
        }
        /// Settings closed, and gone: a connect asked while it's still closing would open over it and close with it.
        @MainActor func closeSettings() async throws {
          system.env.modals.dismiss()
          try await ctx.waitUntil("Settings gone", timeout: 5) { PreferencesView.sheets(for: system.env) == nil }
        }

        var settings: NSWindow?
        try await ctx.step("Settings: Connect only where this Mac's helper accepts Dew; Connect over Settings, Cancel changes nothing") {
          PasswordsSystem.applePasswordsOffered = { false }
          var sw = try await openSettings()
          ctx.expect(E2EViewFrames.frame("preferences.button.applePasswords.connect", in: sw) == nil, "not where it refuses")
          system.env.modals.dismiss()
          await ctx.sleep(0.6)
          PasswordsSystem.applePasswordsOffered = { true }
          sw = try await openSettings()
          settings = sw
          let connect = try await ctx.visibleControl("preferences.button.applePasswords.connect", in: sw, "Connect")
          await still(sw, "apple-passwords-settings-connect")
          await E2EInput.click(at: NSPoint(x: connect.midX, y: connect.midY), in: sw)
          try await ctx.waitUntil("the code to type", timeout: 5) { passwords.connecting?.step == .enterCode }
          _ = try await ctx.visibleControl("applePasswords.code", in: sw, "the code field")
          await still(sw, "apple-passwords-connect")
          passwords.cancelConnectingApplePasswords()
          try await ctx.waitUntil("closed", timeout: 5) { passwords.connecting == nil }
          ctx.expect(!passwords.usesApplePasswords, "Cancel: not connected")
          ctx.expectEqual(passwords.applePasswords.state, .notConnected, "not paired")
        }

        try await ctx.step("a wrong code says so and asks for the new one; the right one connects; Stay connected") {
          let sw = try ctx.unwrap(settings, "Settings' window")
          let connect = try await ctx.visibleControl("preferences.button.applePasswords.connect", in: sw, "Connect")
          await E2EInput.click(at: NSPoint(x: connect.midX, y: connect.midY), in: sw)
          try await ctx.waitUntil("the code to type", timeout: 5) { passwords.connecting?.step == .enterCode }
          let codes = helper.codesShown
          let connectAt = try await ctx.visibleControl(ApplePasswordsConnectCard.connectID, in: sw, "the card's Connect")
          passwords.connecting?.submit("111111")
          try await ctx.waitUntil("wrong code", timeout: 5) { passwords.connecting?.step == .wrongCode }
          ctx.expectEqual(helper.codesShown, codes + 1, "a new code shown")
          ctx.expect(!passwords.usesApplePasswords, "still not connected")
          await still(sw, "apple-passwords-connect-wrong-code")
          // The wrong-code line moves nothing: Connect where it was, clear of the card's bottom edge.
          let button = try ctx.unwrap(E2EViewFrames.frame(ApplePasswordsConnectCard.connectID, in: sw), "the card's Connect")
          let card = try ctx.unwrap(E2EViewFrames.frames("contentModal.card", in: sw).first { $0.contains(NSPoint(x: button.midX, y: button.midY)) },
                                    "the code card")
          ctx.log("Connect \(button), card \(card), before the line \(connectAt)")
          ctx.expect(abs(button.minY - connectAt.minY) < 0.5, "Connect didn't move (\(connectAt.minY) → \(button.minY))")
          ctx.expect(button.minY - card.minY >= 12, "Connect clear of the card's bottom edge (\(button.minY - card.minY) pt)")
          passwords.connecting?.submit(E2EAppleHelper.code)
          try await ctx.waitUntil("connected", timeout: 5) { passwords.usesApplePasswords && passwords.connecting == nil }
          ctx.expectEqual(passwords.applePasswords.state, .connected, "paired")
          ctx.expectEqual(extensions.currentPasswordManager, ExtensionDefaults.builtIn, "Dew Keychain is still the password manager")
          ctx.expect(passwords.controller.isActive, "Dew fills")
          // Settings' row changes as the dialog closes: no Touch ID wait it started asks with no words, which macOS ends
          // Dew for.
          await ctx.sleep(0.5)
          ctx.log("Touch ID waits \(touchID.started), asked \(touchID.reasons.count)")
          ctx.expect(!touchID.reasons.contains(""), "no Touch ID wait asks with no reason")
          // The rest as E2E's own answers it.
          passwords.authenticator = savedAuthenticator
          _ = try await ctx.visibleControl("preferences.button.applePasswords.disconnect", in: sw, "Disconnect")
          ctx.expect(E2EViewFrames.frame("preferences.button.applePasswords.connect", in: sw) == nil, "no Connect once connected")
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
          // Read again: the switch to dark lays Settings out anew, Dew Keychain's list below the row included.
          let stayAgain = try await ctx.visibleControl("preferences.toggle.applePasswords.stayConnected", in: sw, "Stay connected")
          await E2EInput.click(at: NSPoint(x: stayAgain.midX, y: stayAgain.midY), in: sw)
          try await ctx.waitUntil("Stay connected on", timeout: 3) {
            app.preferences.passwordsStayConnected && passwords.applePasswords.stayConnected
          }
          E2EWindowHelpers.captureWithPopovers(ctx, sw, "apple-passwords-settings-row-dark")
          system.env.modals.dismiss()
        }

        let tabID = await d.e2eCreateTab(url: url, workspaceID: d.e2eCurrentWorkspaceID(), parentID: nil, select: true)
        let tab = try ctx.unwrap(UUID(uuidString: tabID), "tab id")
        try await ctx.waitUntil("login page displayed", timeout: 10) { ctx.isDisplayed(d, w, tabID) }
        let browser = try ctx.unwrap(d.e2eBrowser(tabID: tabID), "page browser")
        try await ctx.waitForJS(browser, "window.__ready === true && !!document.getElementById('p')", timeout: 15)
        try await ctx.waitUntil("the login form", timeout: 10) { passwords.controller.tabsWithLoginFields.contains(tab) }

        try await ctx.step("a login field: one list, a login in both once; a pick from Apple Passwords fills, asking once, and leaves a copy; a copy asks once too") {
          // Apple's helper says whether it asks for Touch ID before it hands a password over (Touch ID here, and its Touch
          // ID autofill on): then Dew asks nothing of its own (no wait on the row, no card, no sheet). With no Touch ID it
          // says it won't: Dew asks, once.
          let touchID = ScriptedTouchIDAuthenticator()
          let savedAuthenticator = passwords.authenticator
          passwords.authenticator = touchID
          passwords.managerUnlock.lock()
          passwords.applePasswords.freshFor = 0
          defer { passwords.authenticator = savedAuthenticator; passwords.managerUnlock.lock(); passwords.applePasswords.freshFor = 60 }
          let filled = "document.getElementById('u').value === 'e2e-apple' && document.getElementById('p').value === 'e2e-apple-pass'"
          for helperAsks in [true, false] {
            helper.asksToFill = helperAsks
            touchID.available = helperAsks
            _ = try await ctx.js(browser, "(function () { document.getElementById('u').value = ''; document.getElementById('p').value = ''; document.activeElement.blur(); return true; })()")
            // The person's click opens the list (a field the page focuses by itself opens nothing).
            try await clickInPage(ctx, browser, w, "document.getElementById('u')")
            try await ctx.waitUntil("one list", timeout: 10) {
              passwords.controller.suggestions[tab]?.visible == true
                && passwords.controller.suggestions[tab]?.credentials.map(\.username) == ["e2e-apple", "e2e-dew"]
            }
            if helperAsks { await still(w, "apple-passwords-one-list") }
            // Past the list's first moments and the highlight's rest, when a row's Touch ID wait would have started.
            try await Task.sleep(for: .seconds(1.2))
            ctx.expectEqual(touchID.started, 0, "no Touch ID wait on the rows (helper asks: \(helperAsks))")
            passwords.controller.selectRow(tabID: tab, index: 0)
            try await ctx.waitForJS(browser, filled, timeout: 10)
            ctx.expectEqual(touchID.sheetReasons.count, helperAsks ? 0 : 1, "Dew's own asks (helper asks: \(helperAsks))")
            ctx.expectEqual(touchID.started, 0, "no Touch ID card of Dew's (helper asks: \(helperAsks))")
            ctx.expectEqual(try keychain.password(host: host, username: "e2e-apple"), "e2e-apple-pass", "Dew's copy up to date")
            // A copy from Search credentials asks the same way: once, the helper's where it asks, else Dew's.
            passwords.managerUnlock.lock()
            let asked = touchID.sheetReasons.count
            NSPasteboard.general.clearContents()
            let login = try ctx.unwrap(passwords.controller.allCredentials().first { $0.username == "e2e-apple" }, "the login to copy")
            passwords.copyPassword(login)
            try await ctx.waitUntil("the password copied (helper asks: \(helperAsks))", timeout: 10) {
              NSPasteboard.general.string(forType: .string) == "e2e-apple-pass"
            }
            ctx.expectEqual(touchID.sheetReasons.count - asked, helperAsks ? 0 : 1, "Dew's own asks on a copy (helper asks: \(helperAsks))")
          }
        }

        @MainActor func submitLogin(_ username: String, _ password: String) async throws {
          _ = try await ctx.js(browser, """
            (function () { var u = document.getElementById('u'), p = document.getElementById('p');
              u.value = '\(username)'; p.value = '\(password)'; document.getElementById('login').requestSubmit(); return true; })()
            """)
        }

        /// A sign-in while connected: the login goes to Apple's panel (the stand-in's save), the only ask. Dew's own
        /// offer is watched for from before the submit until a moment past the outcome (it would come only after the
        /// helper failed to take the login).
        @MainActor func signInThroughPanel(_ username: String, _ password: String, panels: Int, _ what: String, still name: String? = nil,
                                           until outcome: () -> Bool) async throws {
          let before = helper.panels
          var offered = false
          func watch() { offered = offered || E2EDrivers.commands?.e2ePresentedModalID == "savePassword" }
          try await submitLogin(username, password)
          try await ctx.waitUntil(what, timeout: 8) {
            watch()
            return helper.panels - before == panels && outcome()
          }
          for _ in 0..<15 {
            await ctx.sleep(0.1)
            watch()
          }
          if let name { await still(w, name) }
          watch()
          ctx.expect(!offered, "no Dew offer (\(username))")
          ctx.expectEqual(helper.panels - before, panels, "Apple's panel asks (\(username))")
          ctx.expect(!app.toasts.toasts.contains { $0.title == "Saved in Dew Keychain only" }, "no word of Dew Keychain only")
        }

        try await ctx.step("a sign-in with a new login: no Dew offer, Apple's panel asks; its Save puts it in Apple Passwords and Dew Keychain") {
          try await signInThroughPanel("e2e-apple-new", "e2e-apple-new-pass", panels: 1, "in both", still: "apple-passwords-save-moment") {
            helper.logins[host]?.contains { $0.username == "e2e-apple-new" && $0.password == "e2e-apple-new-pass" } == true
              && (try? keychain.password(host: host, username: "e2e-apple-new")) == "e2e-apple-new-pass"
          }
        }

        try await ctx.step("a new password: its Update moves Dew's copy; its Not Now leaves both as they were") {
          try await signInThroughPanel("e2e-apple-new", "e2e-apple-new-pass2", panels: 1, "updated in both") {
            helper.logins[host]?.contains { $0.username == "e2e-apple-new" && $0.password == "e2e-apple-new-pass2" } == true
              && (try? keychain.password(host: host, username: "e2e-apple-new")) == "e2e-apple-new-pass2"
          }
          helper.keepsNothing = true
          defer { helper.keepsNothing = false }
          try await signInThroughPanel("e2e-apple-new", "e2e-apple-new-pass3", panels: 1, "Not Now answered") { true }
          // The check after the panel (and its one look again) has had its time.
          await ctx.sleep(1.5)
          ctx.expectEqual(try keychain.password(host: host, username: "e2e-apple-new"), "e2e-apple-new-pass2", "Dew's copy as it was")
          ctx.expect(helper.logins[host]?.contains { $0.password == "e2e-apple-new-pass3" } != true, "Apple's as it was")
        }

        try await ctx.step("a new login, Not Now in Apple's panel: saved nowhere, and not sent again from this page") {
          helper.keepsNothing = true
          defer { helper.keepsNothing = false }
          try await signInThroughPanel("e2e-not-now", "e2e-not-now-pass", panels: 1, "Not Now answered") { true }
          await ctx.sleep(1.5)
          ctx.expect((try? keychain.password(host: host, username: "e2e-not-now")) == nil, "not in Dew Keychain")
          ctx.expect(helper.logins[host]?.contains { $0.username == "e2e-not-now" } != true, "not in Apple Passwords")
          try await signInThroughPanel("e2e-not-now", "e2e-not-now-pass", panels: 0, "not sent again") { true }
        }

        try await ctx.step("a site set to Never in the Passwords app: no panel, no Dew offer, nothing saved") {
          helper.neverHosts = [host]
          defer { helper.neverHosts = [] }
          try await signInThroughPanel("e2e-never", "e2e-never-pass", panels: 0, "nothing sent") { true }
          ctx.expect((try? keychain.password(host: host, username: "e2e-never")) == nil, "not in Dew Keychain")
          ctx.expect(!passwords.controller.allCredentials().contains { $0.username == ApplePasswordsClient.neverSavedEntry },
                     "Never isn't listed as a login")
        }

        try await ctx.step("the helper not answering: Dew asks itself, and its Save is Dew Keychain's only, and says so") {
          helper.silent = true
          defer { helper.silent = false }
          try await submitLogin("e2e-dew-only", "e2e-dew-only-pass")
          try await ctx.waitUntil("Save password modal", timeout: 10) { E2EDrivers.commands?.e2ePresentedModalID == "savePassword" }
          guard case let .savePassword(saveHost, username, password, _)? = system.env.modals.modal else {
            try ctx.fail("the modal asks to save a password")
          }
          passwords.confirmSave(host: saveHost, originalUsername: username, username: username, password: password)
          system.env.modals.dismiss()
          try await ctx.waitUntil("Saved in Dew Keychain only", timeout: 8) {
            app.toasts.toasts.contains { $0.title == "Saved in Dew Keychain only" }
          }
          ctx.expectEqual(try keychain.password(host: saveHost, username: "e2e-dew-only"), "e2e-dew-only-pass", "kept in Dew Keychain")
          ctx.expect(helper.logins[saveHost]?.contains { $0.username == "e2e-dew-only" } != true, "not in Apple Passwords")
          await still(w, "apple-passwords-saved-in-dew-only")
        }

        try await ctx.step("deleted in the Passwords app: Dew keeps its copy, marked, with Remove, and Dew Agent stops using it") {
          let login = SavedCredential(host: host, username: "e2e-apple")
          ctx.expect(passwords.dewAgentMayUse(login), "Dew Agent's while the Passwords app has it")
          helper.delete(host: host, username: "e2e-apple")
          passwords.applePasswords.freshFor = 0
          defer { passwords.applePasswords.freshFor = 60 }
          if await passwords.controller.store.loadLogins(forHost: host) { passwords.controller.storeDidChange() }
          ctx.expect(passwords.isDeletedInPasswords(login), "marked")
          ctx.expect(!passwords.dewAgentMayUse(login), "not Dew Agent's")
          ctx.expectEqual(try keychain.password(host: host, username: "e2e-apple"), "e2e-apple-pass", "kept")
          let sw = try await openSettings()
          let row = try await E2EWindowHelpers.frameInAnyWindow(ctx, "passwords.row", timeout: 8)
          await still(sw, "apple-passwords-deleted-in-passwords-list")
          ctx.log("first row at \(row.frame)")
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

        try await ctx.step("Disconnect: Dew Keychain's own list, its copies kept; the pairing ends") {
          helper.addLogin(host: host, username: "e2e-apple-only", password: "e2e-apple-only-pass")
          passwords.applePasswords.freshFor = 0
          defer { passwords.applePasswords.freshFor = 60 }
          if await passwords.controller.store.loadLogins(forHost: host) { passwords.controller.storeDidChange() }
          ctx.expect(passwords.controller.allCredentials().contains { $0.username == "e2e-apple-only" }, "the Passwords app's own, while connected")
          let sw = try await openSettings()
          let disconnect = try await ctx.visibleControl("preferences.button.applePasswords.disconnect", in: sw, "Disconnect")
          await E2EInput.click(at: NSPoint(x: disconnect.midX, y: disconnect.midY), in: sw)
          try await ctx.waitUntil("disconnected", timeout: 5) { !passwords.usesApplePasswords }
          try await ctx.waitUntil("unpaired", timeout: 5) { passwords.applePasswords.state == .notConnected }
          ctx.expect(!passwords.controller.allCredentials().contains { $0.username == "e2e-apple-only" }, "Dew Keychain's own list")
          ctx.expect(passwords.controller.allCredentials().contains { $0.username == "e2e-apple" }, "copies kept")
          _ = try await ctx.visibleControl("preferences.button.applePasswords.connect", in: sw, "Connect again")
          try await closeSettings()
        }

        try await ctx.step("Connect again asks for a new code") {
          passwords.connectApplePasswords {}
          try await ctx.waitUntil("the code to type", timeout: 5) { passwords.connecting?.step == .enterCode }
          ctx.expect(!passwords.usesApplePasswords, "connected only once the code checks out")
          passwords.connecting?.submit(E2EAppleHelper.code)
          try await ctx.waitUntil("connected, paired", timeout: 5) {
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
          // No second click: the list opens on the field once its logins come (one only in the Passwords app among them).
          try await ctx.waitUntil("its logins listed", timeout: 10) {
            passwords.controller.suggestions[tab]?.visible == true
              && passwords.controller.suggestions[tab]?.credentials.contains { $0.username == "e2e-apple-only" } == true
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

        try await ctx.step("the pairing gone, still connected: Settings offers Connect, which pairs again") {
          ctx.expect(!passwords.applePasswordsPaired && passwords.usesApplePasswords, "unpaired, still connected")
          let sw = try await openSettings()
          let connect = try await ctx.visibleControl("preferences.button.applePasswords.connect", in: sw, "Connect")
          await still(sw, "apple-passwords-settings-not-connected")
          await E2EInput.click(at: NSPoint(x: connect.midX, y: connect.midY), in: sw)
          try await ctx.waitUntil("the code to type", timeout: 5) { passwords.connecting?.step == .enterCode }
          passwords.connecting?.submit(E2EAppleHelper.code)
          try await ctx.waitUntil("paired", timeout: 5) { passwords.applePasswordsPaired && passwords.connecting == nil }
          try await ctx.waitUntil("Connect gone", timeout: 3) { E2EViewFrames.frame("preferences.button.applePasswords.connect", in: sw) == nil }
          _ = try await ctx.visibleControl("preferences.button.applePasswords.disconnect", in: sw, "Disconnect")
          system.env.modals.dismiss()
        }
      }

      // Each state of Settings' Apple Passwords row and its code card, in light mode, for review.
      s.test("apple passwords: settings stills (not connected, the code card, a wrong code, not answering, connected, unpaired)",
             timeout: 120, requires: web) { ctx in
        _ = try await ctx.commandTrackShell()
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
        let passwords = try ctx.unwrap(system.passwords, "PasswordsSystem wired")
        let extensions = try ctx.unwrap(system.extensions, "extensions system")
        try ctx.require(PasswordsSystem.usesTestStore, "E2E uses the in-memory stores (never the Keychain)")
        let helper = E2EAppleHelper()
        let savedDefault = extensions.model.settings.defaultPasswordManager
        let savedOffered = PasswordsSystem.applePasswordsOffered
        let savedScheme = app.preferences.colorScheme
        passwords.applePasswords.e2eUse(helper, session: nil)
        ApplePasswordsConnect.e2ePairing = helper.pairing
        PasswordsSystem.applePasswordsOffered = { true }
        ctx.onCleanup {
          passwords.disconnectApplePasswords()
          ApplePasswordsConnect.e2ePairing = nil
          PasswordsSystem.applePasswordsOffered = savedOffered
          extensions.model.setDefaultPasswordManager(savedDefault)
          passwords.applePasswords.e2eUse(ApplePasswordsProcessTransport(), session: nil)
          app.colorScheme = savedScheme
          system.env.modals.dismiss()
        }
        if extensions.currentPasswordManager != ExtensionDefaults.builtIn {
          extensions.model.setDefaultPasswordManager(ExtensionDefaults.builtIn)
        }
        app.colorScheme = .light
        @MainActor func openSettings() async throws -> NSWindow {
          system.env.autofillSection = .passwords
          system.env.modals.present(.accountPreferences(.passwordManager), keyboardShortcut: false)
          try await ctx.waitUntil("Settings", timeout: 5) { PreferencesView.sheets(for: system.env) != nil }
          await ctx.sleep(1.6)
          return try ctx.unwrap(PreferencesView.sheets(for: system.env)?.window, "Settings' window")
        }
        @MainActor func still(_ w: NSWindow, _ name: String) async {
          await ctx.sleep(0.8)
          E2EWindowHelpers.captureWithPopovers(ctx, w, name)
        }
        @MainActor func connect(_ sw: NSWindow) async throws {
          let row = try await ctx.visibleControl("preferences.passwords.applePasswords", in: sw, "Apple Passwords' row")
          let button = try ctx.unwrap(E2EViewFrames.frame("preferences.button.applePasswords.connect", in: sw), "Connect")
          ctx.expect(row.intersects(button), "Connect on the row")
          await E2EInput.click(at: NSPoint(x: button.midX, y: button.midY), in: sw)
        }

        var sw = try await openSettings()
        try await ctx.step("not connected, the code, a wrong code, not answering") {
          await still(sw, "ap-settings-1-not-connected")
          try await connect(sw)
          try await ctx.waitUntil("the code to type", timeout: 5) { passwords.connecting?.step == .enterCode }
          await still(sw, "ap-settings-2-code")
          passwords.connecting?.submit("111111")
          try await ctx.waitUntil("wrong code", timeout: 5) { passwords.connecting?.step == .wrongCode }
          await still(sw, "ap-settings-3-wrong-code")
          passwords.cancelConnectingApplePasswords()
          try await ctx.waitUntil("closed", timeout: 5) { passwords.connecting == nil }
          await ctx.sleep(0.6)
          helper.silent = true
          try await connect(sw)
          try await ctx.waitUntil("not answering", timeout: 5) { passwords.connecting?.step == .notAnswering }
          await still(sw, "ap-settings-4-not-answering")
          helper.silent = false
          passwords.connecting?.start()
          try await ctx.waitUntil("the code to type", timeout: 5) { passwords.connecting?.step == .enterCode }
          passwords.connecting?.submit(E2EAppleHelper.code)
          try await ctx.waitUntil("connected", timeout: 5) { passwords.applePasswordsPaired && passwords.connecting == nil }
        }
        try await ctx.step("connected, then unpaired since Dew opened") {
          await ctx.sleep(0.6)
          await still(sw, "ap-settings-5-connected")
          system.env.modals.dismiss()
          try await ctx.waitUntil("Settings gone", timeout: 5) { PreferencesView.sheets(for: system.env) == nil }
          let appleOnly = "e2e-unpaired-apple-only"
          helper.addLogin(host: "unpaired.example", username: appleOnly, password: "e2e-unpaired-pass")
          passwords.applePasswords.freshFor = 0
          defer { passwords.applePasswords.freshFor = 60 }
          if await passwords.controller.store.loadLogins(forHost: "unpaired.example") { passwords.controller.storeDidChange() }
          ctx.expect(passwords.controller.allCredentials().contains { $0.username == appleOnly }, "the Passwords app's own, while paired")
          passwords.applePasswords.e2eUse(helper, session: nil)
          try await ctx.waitUntil("not paired", timeout: 5) { !passwords.applePasswordsPaired && passwords.usesApplePasswords }
          ctx.expect(!passwords.controller.allCredentials().contains { $0.username == appleOnly }, "unpaired: gone from the list")
          sw = try await openSettings()
          await still(sw, "ap-settings-6-unpaired")
        }
      }
    }]
  }
}
