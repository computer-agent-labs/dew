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
/// The iCloud Passwords extension as the connect card's test sees it: in or not, and how often Dew removed it.
@MainActor
private final class ICloudPasswordsStandIn {
  var installed = true
  var removals = 0
}

/// The popovers over `window` at rest, their fades done, for a still.
@MainActor private func popoversAtRest(_ ctx: E2EContext, _ window: NSWindow, _ name: String) async throws {
  for child in window.childWindows ?? [] where child.isVisible && child.contentView != nil {
    try await UISuites().windowAtRest(ctx, "\(name): its popover at rest", in: child)
    try await ctx.waitUntilSteady("\(name): its popover's fade done") { child.alphaValue }
  }
}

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
        let ui = UISuites()
        /// Light mode, for the review stills.
        @MainActor func still(_ window: NSWindow, _ name: String) async throws {
          // Settings' frosted backdrop takes longer than the window to follow a switch back from dark: at rest first.
          app.colorScheme = .light
          try await ui.waitAppearance(ctx, in: window, dark: false)
          try await popoversAtRest(ctx, window, name)
          E2EWindowHelpers.captureWithPopovers(ctx, window, name)
        }
        @MainActor func openSettings() async throws -> NSWindow {
          system.env.autofillSection = .passwords
          system.env.modals.present(.accountPreferences(.passwordManager), keyboardShortcut: false)
          try await ctx.waitUntil("Settings", timeout: 5) { PreferencesView.sheets(for: system.env) != nil }
          let sw = try ctx.unwrap(PreferencesView.sheets(for: system.env)?.window, "Settings' window")
          try await ui.windowAtRest(ctx, "Settings open", in: sw)
          return sw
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
          try await closeSettings()
          PasswordsSystem.applePasswordsOffered = { true }
          sw = try await openSettings()
          settings = sw
          let connect = try await ctx.visibleControl("preferences.button.applePasswords.connect", in: sw, "Connect")
          try await still(sw, "apple-passwords-settings-connect")
          await E2EInput.click(at: NSPoint(x: connect.midX, y: connect.midY), in: sw)
          try await ctx.waitUntil("the code to type", timeout: 5) { passwords.connecting?.step == .enterCode }
          _ = try await ctx.visibleControl("applePasswords.code", in: sw, "the code field")
          try await still(sw, "apple-passwords-connect")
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
          try await still(sw, "apple-passwords-connect-wrong-code")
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
          _ = await ctx.poll(timeout: 0.5) { touchID.reasons.contains("") }
          ctx.log("Touch ID waits \(touchID.started), asked \(touchID.reasons.count)")
          ctx.expect(!touchID.reasons.contains(""), "no Touch ID wait asks with no reason")
          // The rest as E2E's own answers it.
          passwords.authenticator = savedAuthenticator
          _ = try await ctx.visibleControl("preferences.button.applePasswords.disconnect", in: sw, "Disconnect")
          ctx.expect(E2EViewFrames.frame("preferences.button.applePasswords.connect", in: sw) == nil, "no Connect once connected")
          try await still(sw, "apple-passwords-settings-row")
          // Stay connected: on by default, and its switch reaches the store (the keeper's own rows are unit tests).
          let stayOn = app.preferences.passwordsStayConnected
          ctx.onCleanup { app.setBoolPreference(.passwordsStayConnected, stayOn) }
          ctx.expect(stayOn && passwords.applePasswords.stayConnected, "stays connected by default")
          let stay = try await ctx.visibleControl("preferences.toggle.applePasswords.stayConnected", in: sw, "Stay connected")
          await E2EInput.click(at: NSPoint(x: stay.midX, y: stay.midY), in: sw)
          try await ctx.waitUntil("Stay connected off", timeout: 3) {
            !app.preferences.passwordsStayConnected && !passwords.applePasswords.stayConnected
          }
          try await still(sw, "apple-passwords-settings-stay-off")
          app.colorScheme = .dark
          try await ui.waitAppearance(ctx, in: sw, dark: true)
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
            if helperAsks { try await still(w, "apple-passwords-one-list") }
            // Past the list's first moments and the highlight's rest, when a row's Touch ID wait would have started.
            _ = await ctx.poll(timeout: 1.2) { touchID.started != 0 }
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
          // The form goes once signed in: back for the next login.
          _ = try await ctx.js(browser, "(window.__answer = 'in', showLogin(), true)")
          try await ctx.waitUntil("the login form is found", timeout: 5) { passwords.controller.tabsWithLoginFields.contains(tab) }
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
          _ = await ctx.poll(timeout: 3, interval: 0.1) {
            watch()
            return offered
          }
          if let name { try await still(w, name) }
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
          _ = await ctx.poll(timeout: 1.5) {
            (try? keychain.password(host: host, username: "e2e-apple-new")) != "e2e-apple-new-pass2"
              || helper.logins[host]?.contains { $0.password == "e2e-apple-new-pass3" } == true
          }
          ctx.expectEqual(try keychain.password(host: host, username: "e2e-apple-new"), "e2e-apple-new-pass2", "Dew's copy as it was")
          ctx.expect(helper.logins[host]?.contains { $0.password == "e2e-apple-new-pass3" } != true, "Apple's as it was")
        }

        try await ctx.step("a new login, Not Now in Apple's panel: saved nowhere, and not sent again from this page") {
          helper.keepsNothing = true
          defer { helper.keepsNothing = false }
          try await signInThroughPanel("e2e-not-now", "e2e-not-now-pass", panels: 1, "Not Now answered") { true }
          _ = await ctx.poll(timeout: 1.5) {
            (try? keychain.password(host: host, username: "e2e-not-now")) != nil || helper.logins[host]?.contains { $0.username == "e2e-not-now" } == true
          }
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
          try await still(w, "apple-passwords-saved-in-dew-only")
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
          try await still(sw, "apple-passwords-deleted-in-passwords-list")
          ctx.log("first row at \(row.frame)")
          system.env.modals.dismiss()
        }

        try await ctx.step("the iCloud Passwords extension in too: a card asks once to remove it; Keep sticks") {
          ExtensionsSystem.iCloudPasswordsInstalled = { _ in true }
          extensions.passwordAppCardMayShow()
          let card = "needsYou.card.\(NeedsYou.passwordRemoveID)"
          try await ctx.waitUntil("the card", timeout: 10) { E2EViewFrames.frame(card, in: w) != nil }
          _ = try await ctx.visibleControl("needsYou.passwordRemove.keep", in: w, "Keep")
          try await still(w, "apple-passwords-remove-icloud-card")
          let needsYou = app.services.needsYou
          try await ctx.waitUntil("past the card's guard", timeout: 3) { !needsYou.inGuard(NeedsYou.passwordRemoveID) }
          let keep = try await ctx.visibleControl("needsYou.passwordRemove.keep", in: w, "Keep")
          await E2EInput.click(at: NSPoint(x: keep.midX, y: keep.midY), in: w)
          try await ctx.waitUntil("gone", timeout: 5) { E2EViewFrames.frame(card, in: w) == nil }
          extensions.passwordAppCardMayShow()
          ctx.expect(!extensions.iCloudPasswordsRemoveAsking, "not asked again")
          // Still in through Disconnect: choosing to stop doesn't bring the connect card.
        }

        try await ctx.step("Disconnect: Dew Keychain's own list, its copies kept; the pairing ends; no connect card for the extension still in") {
          defer {
            ExtensionsSystem.iCloudPasswordsInstalled = savedInstalled
            extensions.passwordAppCardMayShow()
          }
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
          _ = await ctx.poll(timeout: 0.5) {
            extensions.iCloudPasswordsConnectAsking != nil
              || E2EViewFrames.frame("needsYou.card.\(NeedsYou.passwordConnectID(.replaceExtension))", in: w) != nil
          }
          ctx.expect(extensions.iCloudPasswordsConnectAsking == nil, "no connect card after Disconnect, the extension still in")
          ctx.expect(E2EViewFrames.frame("needsYou.card.\(NeedsYou.passwordConnectID(.replaceExtension))", in: w) == nil, "none drawn")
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
          try await ctx.waitForJS(browser, "(() => { const u = document.getElementById('u'), p = document.getElementById('p'); showLogin(); u.value = ''; p.value = ''; u.blur(); return true })()",
                                  timeout: 5)
          try await clickInPage(ctx, browser, w, "document.getElementById('u')")
          try await ctx.waitUntil("the code to type", timeout: 10) { passwords.connecting?.step == .enterCode }
          try await still(w, "apple-passwords-connect-at-field")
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
          _ = await ctx.poll(timeout: 1.0) { passwords.connecting != nil }
          ctx.expect(passwords.connecting == nil, "not asked twice in one launch")
        }

        try await ctx.step("the pairing gone, still connected: Settings offers Connect, which pairs again") {
          ctx.expect(!passwords.applePasswordsPaired && passwords.usesApplePasswords, "unpaired, still connected")
          let sw = try await openSettings()
          let connect = try await ctx.visibleControl("preferences.button.applePasswords.connect", in: sw, "Connect")
          try await still(sw, "apple-passwords-settings-not-connected")
          await E2EInput.click(at: NSPoint(x: connect.midX, y: connect.midY), in: sw)
          try await ctx.waitUntil("the code to type", timeout: 5) { passwords.connecting?.step == .enterCode }
          passwords.connecting?.submit(E2EAppleHelper.code)
          try await ctx.waitUntil("paired", timeout: 5) { passwords.applePasswordsPaired && passwords.connecting == nil }
          try await ctx.waitUntil("Connect gone", timeout: 3) { E2EViewFrames.frame("preferences.button.applePasswords.connect", in: sw) == nil }
          _ = try await ctx.visibleControl("preferences.button.applePasswords.disconnect", in: sw, "Disconnect")
          system.env.modals.dismiss()
        }
      }

      // The iCloud Passwords extension and Dew Keychain's own connect: the card offering it once (worked out again as the
      // default changes), Connect removing the extension, another Mac's removal, and the store's install.
      s.test("apple passwords: the iCloud Passwords extension: a card offers Connect once, shown again as Dew Keychain becomes the default; Connect removes the extension; another Mac's removal asks too; adding it from the store offers Connect",
             timeout: 180, requires: web) { ctx in
        let (_, w, _) = try await ctx.commandTrackShell()
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
        let passwords = try ctx.unwrap(system.passwords, "PasswordsSystem wired")
        let extensions = try ctx.unwrap(system.extensions, "extensions system")
        let deliver = try ctx.unwrap(extensions.controller.onInstallRequest, "the install prompt's hook")
        try ctx.require(PasswordsSystem.usesTestStore, "E2E uses the in-memory stores (never the Keychain)")
        let helper = E2EAppleHelper()
        let stand = ICloudPasswordsStandIn()
        let id = ExtensionsSystem.iCloudPasswordsID
        let savedDefault = extensions.model.settings.defaultPasswordManager
        let savedOffered = PasswordsSystem.applePasswordsOffered
        let savedInstalled = ExtensionsSystem.iCloudPasswordsInstalled
        let savedUninstall = ExtensionsSystem.iCloudPasswordsUninstall
        let savedRoute = ExtensionsSystem.iCloudPasswordsRoute
        let savedScheme = app.preferences.colorScheme
        passwords.applePasswords.e2eUse(helper, session: nil)
        ApplePasswordsConnect.e2ePairing = helper.pairing
        PasswordsSystem.applePasswordsOffered = { true }
        ExtensionsSystem.iCloudPasswordsRoute = { .accepts }
        ExtensionsSystem.iCloudPasswordsInstalled = { _ in stand.installed }
        ExtensionsSystem.iCloudPasswordsUninstall = { _ in
          stand.installed = false
          stand.removals += 1
        }
        extensions.model.forgetPasswordAppCardDismissed(id)
        extensions.model.setRemovedByAnotherMac(id, false)
        ctx.onCleanup {
          passwords.disconnectApplePasswords()
          ApplePasswordsConnect.e2ePairing = nil
          PasswordsSystem.applePasswordsOffered = savedOffered
          ExtensionsSystem.iCloudPasswordsInstalled = savedInstalled
          ExtensionsSystem.iCloudPasswordsUninstall = savedUninstall
          ExtensionsSystem.iCloudPasswordsRoute = savedRoute
          extensions.model.forgetPasswordAppCardDismissed(id)
          extensions.model.setRemovedByAnotherMac(id, false)
          extensions.model.cancelExpectedInstall(ExtensionDefaults.passwordManagers[4].id)
          extensions.model.setDefaultPasswordManager(savedDefault)
          passwords.applePasswords.e2eUse(ApplePasswordsProcessTransport(), session: nil)
          app.colorScheme = savedScheme
          system.env.modals.dismiss()
        }
        let ui = UISuites()
        /// Light and dark, for review.
        @MainActor func stills(_ name: String) async throws {
          for (scheme, look) in [(ColorSchemeSetting.light, "light"), (.dark, "dark")] {
            app.colorScheme = scheme
            try await ui.waitAppearance(ctx, in: w, dark: scheme == .dark)
            try await popoversAtRest(ctx, w, "\(name)-\(look)")
            E2EWindowHelpers.captureWithPopovers(ctx, w, "\(name)-\(look)")
          }
          app.colorScheme = .light
          try await ui.waitAppearance(ctx, in: w, dark: false)
        }
        @MainActor func card(_ ask: ICloudPasswords.ConnectAsk) -> String { "needsYou.card.\(NeedsYou.passwordConnectID(ask))" }
        let needsYou = app.services.needsYou
        @MainActor func click(_ control: String, _ label: String) async throws {
          try await ctx.waitUntil("past the card's guard", timeout: 3) {
            [ICloudPasswords.ConnectAsk.replaceExtension, .removedElsewhere].allSatisfy { !needsYou.inGuard(NeedsYou.passwordConnectID($0)) }
          }
          let frame = try await ctx.visibleControl(control, in: w, label)
          await E2EInput.click(at: NSPoint(x: frame.midX, y: frame.midY), in: w)
        }
        @MainActor func toast(_ title: String, _ text: String) -> Bool {
          app.toasts.toasts.contains { $0.title == title && $0.text == text }
        }
        @MainActor func alert() -> ModalContent? {
          if case .modalAlert(let content, _) = system.env.modals.modal { return content }
          return nil
        }
        @MainActor func iCloud() -> FakeExtensionInstallRequest { FakeExtensionInstallRequest(name: "iCloud Passwords", id: id) }
        // Bitwarden as the default, its extension not in: as a pick's (Dew Keychain doesn't fill).
        let bitwarden = ExtensionDefaults.passwordManagers[4].id

        try await ctx.step("another password manager the default: no card, nor while its pick installs; Dew Keychain picked in Settings: the card") {
          extensions.model.pickDefault(bitwarden, kind: .passwordManager)
          _ = await ctx.poll(timeout: 0.5) { extensions.iCloudPasswordsConnectAsking != nil }
          ctx.expectEqual(extensions.model.pendingDefaults[.passwordManager], bitwarden, "the pick waits for its install")
          ctx.expect(extensions.iCloudPasswordsConnectAsking == nil, "no card while another pick installs")
          extensions.model.cancelExpectedInstall(bitwarden)
          extensions.model.setDefaultPasswordManager(bitwarden)
          _ = await ctx.poll(timeout: 0.5) {
            extensions.iCloudPasswordsConnectAsking != nil || E2EViewFrames.frame(card(.replaceExtension), in: w) != nil
          }
          ctx.expect(extensions.iCloudPasswordsConnectAsking == nil, "no card while Dew Keychain doesn't fill")
          ctx.expect(E2EViewFrames.frame(card(.replaceExtension), in: w) == nil, "none drawn")
          extensions.setDefaultPasswordManager(ExtensionDefaults.builtIn)
          try await ctx.waitUntil("the card", timeout: 10) { E2EViewFrames.frame(card(.replaceExtension), in: w) != nil }
          _ = try await ctx.visibleControl("needsYou.passwordConnect.quiet", in: w, "Keep extension")
          try await stills("icloud-connect-card")
        }

        try await ctx.step("Connect, then Cancel in the code dialog: the card comes back, nothing removed") {
          try await click("needsYou.passwordConnect.connect", "Connect")
          try await ctx.waitUntil("the code to type", timeout: 5) { passwords.connecting?.step == .enterCode }
          ctx.expect(E2EViewFrames.frame(card(.replaceExtension), in: w) == nil, "the card goes while the code shows")
          passwords.cancelConnectingApplePasswords()
          try await ctx.waitUntil("the card again", timeout: 10) { E2EViewFrames.frame(card(.replaceExtension), in: w) != nil }
          ctx.expect(stand.installed && !passwords.usesApplePasswords, "still in, not connected")
        }

        try await ctx.step("Connect with the code: connected, the extension removed, one toast, and no Remove card") {
          try await click("needsYou.passwordConnect.connect", "Connect")
          try await ctx.waitUntil("the code to type", timeout: 5) { passwords.connecting?.step == .enterCode }
          var removeAsked = false
          passwords.connecting?.submit(E2EAppleHelper.code)
          let removed = ExtensionsSystem.ICloudPasswordsConnectText.removed
          try await ctx.waitUntil("the toast", timeout: 10) {
            removeAsked = removeAsked || extensions.iCloudPasswordsRemoveAsking
            return toast("Apple Passwords connected", removed)
          }
          ctx.expect(passwords.usesApplePasswords, "connected")
          ctx.expectEqual(stand.removals, 1, "removed once")
          ctx.expect(!removeAsked, "no Remove card on the way")
          try await ctx.waitUntil("the card gone", timeout: 5) { E2EViewFrames.frame(card(.replaceExtension), in: w) == nil }
          try await stills("icloud-connect-toast")
          stand.installed = true
          extensions.passwordAppCardMayShow()
          ctx.expect(extensions.iCloudPasswordsConnectAsking == nil && !extensions.iCloudPasswordsRemoveAsking, "neither asks again")
        }

        try await ctx.step("another Mac's removal while the code shows: connected, nothing removed here, the toast says connected only") {
          passwords.disconnectApplePasswords()
          try await ctx.waitUntil("disconnected", timeout: 5) { !passwords.usesApplePasswords }
          extensions.model.forgetPasswordAppCardDismissed(id)
          extensions.passwordAppCardMayShow()
          try await ctx.waitUntil("the card", timeout: 10) { E2EViewFrames.frame(card(.replaceExtension), in: w) != nil }
          try await click("needsYou.passwordConnect.connect", "Connect")
          try await ctx.waitUntil("the code to type", timeout: 5) { passwords.connecting?.step == .enterCode }
          stand.installed = false
          passwords.connecting?.submit(E2EAppleHelper.code)
          try await ctx.waitUntil("the toast", timeout: 10) {
            app.toasts.toasts.contains { $0.title == "Apple Passwords connected" && !$0.text.localizedCaseInsensitiveContains("removed") }
          }
          ctx.expect(passwords.usesApplePasswords, "connected")
          ctx.expectEqual(stand.removals, 1, "no second removal")
        }

        try await ctx.step("store install, connected: Dew Keychain fills already; Don't add answers no") {
          stand.installed = false
          let request = iCloud()
          deliver(request)
          try await ctx.waitUntil("the card", timeout: 3) { alert()?.title == "Apple Passwords is already connected" }
          ctx.expectEqual(alert()?.buttons.map(\.title), ["Don't add", "Add anyway"], "its buttons")
          ctx.expectEqual(alert()?.buttons.map(\.shortcutEnabled), [true, false], "Esc isn't Add anyway's")
          try await stills("icloud-install-connected")
          try ctx.unwrap(alert()?.buttons.first, "Don't add").action()
          ctx.expectEqual(request.answers, [false], "no, once")
          ctx.expect(system.env.modals.modal == nil, "closed")
        }

        try await ctx.step("another Mac's uninstall took it off, not connected here: the card says so (not after Disconnect); Not now sticks") {
          passwords.disconnectApplePasswords()
          try await ctx.waitUntil("disconnected", timeout: 5) { !passwords.usesApplePasswords }
          extensions.model.setRemovedByAnotherMac(id, true)
          _ = await ctx.poll(timeout: 0.5) { extensions.iCloudPasswordsConnectAsking != nil }
          ctx.expect(extensions.iCloudPasswordsConnectAsking == nil, "Disconnect answered it")
          extensions.model.forgetPasswordAppCardDismissed(id)  // as on a Mac that never connected
          try await ctx.waitUntil("the card", timeout: 10) { E2EViewFrames.frame(card(.removedElsewhere), in: w) != nil }
          _ = try await ctx.visibleControl("needsYou.passwordConnect.quiet", in: w, "Not now")
          try await stills("icloud-connect-card-elsewhere")
          try await click("needsYou.passwordConnect.quiet", "Not now")
          try await ctx.waitUntil("gone", timeout: 5) { E2EViewFrames.frame(card(.removedElsewhere), in: w) == nil }
          extensions.passwordAppCardMayShow()
          ctx.expect(extensions.iCloudPasswordsConnectAsking == nil, "not asked again")
        }

        try await ctx.step("store install, not connected: Connect asks for the code and connects; the store hears no") {
          let request = iCloud()
          deliver(request)
          try await ctx.waitUntil("the card", timeout: 3) { alert()?.title == ExtensionsSystem.ApplePasswordsInsteadText.title(connected: false) }
          let content = try ctx.unwrap(alert(), "the card")
          ctx.expectEqual(content.buttons.map(\.title), ["Connect", "Add anyway", "Cancel"], "its buttons")
          ctx.expectEqual(content.buttons.map(\.style), [.mainAction, .cancelAction, .cancelAction], "one filled main")
          ctx.expectEqual(content.buttons.map(\.shortcutEnabled), [true, false, true], "Esc is Cancel's")
          try await stills("icloud-install-connect")
          try ctx.unwrap(content.buttons.first, "Connect").action()
          ctx.expectEqual(request.answers, [false], "the store: no, once")
          try await ctx.waitUntil("the code to type", timeout: 5) { passwords.connecting?.step == .enterCode }
          passwords.connecting?.submit(E2EAppleHelper.code)
          try await ctx.waitUntil("connected, said so", timeout: 10) {
            passwords.usesApplePasswords && app.toasts.toasts.contains { $0.title == "Apple Passwords connected" }
          }
        }

        try await ctx.step("store install: Add anyway goes on to the prompt, and nothing asks about it after") {
          passwords.disconnectApplePasswords()
          try await ctx.waitUntil("disconnected", timeout: 5) { !passwords.usesApplePasswords }
          extensions.model.forgetPasswordAppCardDismissed(id)
          extensions.model.setRemovedByAnotherMac(id, false)
          let request = iCloud()
          deliver(request)
          try await ctx.waitUntil("the card", timeout: 3) { alert()?.title == ExtensionsSystem.ApplePasswordsInsteadText.title(connected: false) }
          try ctx.unwrap(alert()?.buttons.first { $0.title == "Add anyway" }, "Add anyway").action()
          try await ctx.waitUntil("the install prompt", timeout: 3) {
            if case .installExtensionPrompt = system.env.modals.modal { return true }
            return false
          }
          extensions.answerInstall(nil)  // its Cancel
          ctx.expectEqual(request.answers, [false], "the prompt's Cancel: no, once")
          stand.installed = true
          extensions.passwordAppCardMayShow()
          ctx.expect(extensions.iCloudPasswordsConnectAsking == nil, "no connect card after choosing the extension")
        }

        try await ctx.step("store install while another pick installs, then with it the default: the usual prompt") {
          extensions.model.pickDefault(bitwarden, kind: .passwordManager)
          ctx.expectEqual(extensions.currentPasswordManager, ExtensionDefaults.builtIn, "Dew Keychain still fills meanwhile")
          let pending = iCloud()
          deliver(pending)
          try await ctx.waitUntil("the install prompt", timeout: 3) {
            if case .installExtensionPrompt = system.env.modals.modal { return true }
            return false
          }
          extensions.answerInstall(nil)
          ctx.expectEqual(pending.answers, [false], "no, once")
          extensions.model.cancelExpectedInstall(bitwarden)
          extensions.model.setDefaultPasswordManager(bitwarden)
          let request = iCloud()
          deliver(request)
          try await ctx.waitUntil("the install prompt", timeout: 3) {
            if case .installExtensionPrompt = system.env.modals.modal { return true }
            return false
          }
          extensions.answerInstall(nil)
          ctx.expectEqual(request.answers, [false], "no, once")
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
        let ui = UISuites()
        @MainActor func openSettings() async throws -> NSWindow {
          system.env.autofillSection = .passwords
          system.env.modals.present(.accountPreferences(.passwordManager), keyboardShortcut: false)
          try await ctx.waitUntil("Settings", timeout: 5) { PreferencesView.sheets(for: system.env) != nil }
          let sw = try ctx.unwrap(PreferencesView.sheets(for: system.env)?.window, "Settings' window")
          try await ui.windowAtRest(ctx, "Settings open", in: sw)
          return sw
        }
        @MainActor func still(_ w: NSWindow, _ name: String) async throws {
          try await ui.windowAtRest(ctx, "\(name): at rest", in: w)
          try await popoversAtRest(ctx, w, name)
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
          try await still(sw, "ap-settings-1-not-connected")
          try await connect(sw)
          try await ctx.waitUntil("the code to type", timeout: 5) { passwords.connecting?.step == .enterCode }
          try await still(sw, "ap-settings-2-code")
          passwords.connecting?.submit("111111")
          try await ctx.waitUntil("wrong code", timeout: 5) { passwords.connecting?.step == .wrongCode }
          try await still(sw, "ap-settings-3-wrong-code")
          passwords.cancelConnectingApplePasswords()
          try await ctx.waitUntil("closed", timeout: 5) { passwords.connecting == nil }
          try await ui.windowAtRest(ctx, "the code card closed", in: sw)
          helper.silent = true
          try await connect(sw)
          try await ctx.waitUntil("not answering", timeout: 5) { passwords.connecting?.step == .notAnswering }
          try await still(sw, "ap-settings-4-not-answering")
          helper.silent = false
          passwords.connecting?.start()
          try await ctx.waitUntil("the code to type", timeout: 5) { passwords.connecting?.step == .enterCode }
          passwords.connecting?.submit(E2EAppleHelper.code)
          try await ctx.waitUntil("connected", timeout: 5) { passwords.applePasswordsPaired && passwords.connecting == nil }
        }
        try await ctx.step("connected, then unpaired since Dew opened") {
          try await still(sw, "ap-settings-5-connected")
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
          try await still(sw, "ap-settings-6-unpaired")
        }
      }
    }]
  }
}
