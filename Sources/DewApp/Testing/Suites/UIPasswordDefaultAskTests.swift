#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

/// An extension turning the browser's own password saving off while Dew Keychain is the default (`PasswordDefaultAsk`):
/// the needs-you card asks once whether to make it the default password manager. The fixture
/// (`Tests/Fixtures/extension/password-default`) does it each time it starts, with Bitwarden's id (its manifest's key).
/// Use makes it the default; Not now and Dew Keychain picked again stick; its install's question was the ask. One Dew's
/// list doesn't name (`password-default-other`) is asked by its own name and shows in Settings' picker once it's the default.
final class UIPasswordDefaultAskSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("password-default") { s in
      s.summary = "An extension that turns the browser's password saving off: asked once to be the default password manager"
      s.test("the card asks; Use makes it the default; Dew Keychain again, Not now and its install's question aren't asked again",
             timeout: 180, requires: [.shellDriver, .realEngine, .captures]) { ctx in
        let (_, w) = try await ctx.shell()
        let app = try ctx.unwrap(E2EDew.app, "app")
        let system = try ctx.unwrap(app.extensions, "extensions system")
        let model = system.model
        let engine = ctx.engine.extensions
        let bitwarden = "nngceckbapebfimnlniiiahkandclblb"
        let savedDefault = model.settings.defaultPasswordManager
        system.setDefaultPasswordManager(ExtensionDefaults.builtIn)
        model.forgetPasswordDefaultAsked(bitwarden)
        ctx.onCleanup {
          model.forgetPasswordDefaultAsked(bitwarden)
          system.passwordInstallAskedAt[bitwarden] = nil
          model.setDefaultPasswordManager(savedDefault)
        }
        let card = "needsYou.card.\(NeedsYou.passwordDefaultID(bitwarden))"
        @MainActor func cardShows() -> Bool { E2EViewFrames.frame(card, in: w) != nil }
        @MainActor func click(_ id: String) async throws {
          // After the card's guard (no answer in the double-click interval after it came up, `NeedsYou.inGuard`).
          _ = try await ctx.visibleControl(id, in: w, id)
          await ctx.sleep(0.7)
          let f = try await ctx.visibleControl(id, in: w, id)
          await E2EInput.click(at: NSPoint(x: f.midX, y: f.midY), in: w)
        }
        /// Off and on again: it starts again and turns saving off again, as after a relaunch.
        @MainActor func restart() async throws {
          try await engine.setEnabled(bitwarden, enabled: false)
          try await ctx.waitUntil("the fixture let go of password saving", timeout: 8) { !engine.passwordSavingControllers.contains(bitwarden) }
          try await engine.setEnabled(bitwarden, enabled: true)
          try await ctx.waitUntil("the fixture holds password saving off again", timeout: 8) { engine.passwordSavingControllers.contains(bitwarden) }
          await ctx.sleep(1)
        }

        let id = try await engine.loadUnpacked(at: try ctx.checkoutFile("Tests/Fixtures/extension/password-default"))
        ctx.onCleanup { try? await engine.uninstall(id) }
        try ctx.require(id == bitwarden, "the fixture has Bitwarden's id", id)

        try await ctx.step("it turns saving off: the card asks, by Dew's name for it") {
          try await ctx.waitUntil("the card", timeout: 10) { cardShows() }
          ctx.expectEqual(system.passwordDefaultAskName, "Bitwarden", "the card's name")
          _ = try await ctx.visibleControl("needsYou.passwordDefault.notNow", in: w, "Not now")
          // Each still after its appearance is set (the shared helper): the column's slide-in is drawn again with it.
          try await E2EWindowHelpers.captureBothAppearances(ctx, w, "password-default-card")
          await ctx.sleep(0.5)
        }
        try await ctx.step("Use: it's the default password manager, the card goes, Dew's own list stops") {
          try await click("needsYou.passwordDefault.use")
          try await ctx.waitUntil("Bitwarden the default", timeout: 5) { system.currentPasswordManager == bitwarden && !cardShows() }
          ctx.expect(model.settings.passwordDefaultAsked.contains(bitwarden), "remembered as asked")
          ctx.expect(app.passwords?.isBuiltInDefault == false, "Dew Keychain no longer fills")
        }
        try await ctx.step("Dew Keychain picked again while it holds saving off: not asked") {
          model.forgetPasswordDefaultAsked(bitwarden)
          system.setDefaultPasswordManager(ExtensionDefaults.builtIn)
          try await restart()
          ctx.expect(!cardShows() && system.passwordDefaultAsking == nil, "no card")
        }
        try await ctx.step("asked again (its own setting later): Not now sticks") {
          model.forgetPasswordDefaultAsked(bitwarden)
          try await restart()
          try await ctx.waitUntil("the card", timeout: 10) { cardShows() }
          try await click("needsYou.passwordDefault.notNow")
          try await ctx.waitUntil("the card gone", timeout: 5) { !cardShows() }
          ctx.expect(system.currentPasswordManager == ExtensionDefaults.builtIn, "Dew Keychain stays the default")
          ctx.expect(model.settings.passwordDefaultAsked.contains(bitwarden), "remembered as asked")
          try await restart()
          ctx.expect(!cardShows(), "not asked again")
        }
        try await ctx.step("turned off as it came in, after its install's question: that was the ask") {
          model.forgetPasswordDefaultAsked(bitwarden)
          system.passwordInstallAskedAt[bitwarden] = Date()
          try await restart()
          ctx.expect(!cardShows() && model.settings.passwordDefaultAsked.contains(bitwarden), "no card, remembered as asked")
        }
        try await ctx.step("another Mac's picks (sync): its default counts as asked, Dew Keychain from there doesn't ask, a card goes") {
          system.passwordInstallAskedAt[bitwarden] = nil   // the step before's install question, a minute's window
          model.forgetPasswordDefaultAsked(bitwarden)
          model.takeSyncedDefault(bitwarden, kind: .passwordManager)
          try await ctx.waitUntil("Bitwarden the default by sync", timeout: 5) { system.currentPasswordManager == bitwarden }
          ctx.expect(model.settings.passwordDefaultAsked.contains(bitwarden), "the default holding saving off counts as asked")
          model.takeSyncedDefault(ExtensionDefaults.builtIn, kind: .passwordManager)
          try await ctx.waitUntil("Dew Keychain by sync", timeout: 5) { system.currentPasswordManager == ExtensionDefaults.builtIn }
          try await restart()
          ctx.expect(!cardShows() && system.passwordDefaultAsking == nil, "no card after another Mac went back to Dew Keychain")
          // A card showing when another Mac picks: it goes, and that pick stands.
          model.forgetPasswordDefaultAsked(bitwarden)
          try await restart()
          try await ctx.waitUntil("the card", timeout: 10) { cardShows() }
          model.takeSyncedDefault(ExtensionDefaults.off, kind: .passwordManager)
          try await ctx.waitUntil("the card gone", timeout: 5) { !cardShows() }
          ctx.expectEqual(system.currentPasswordManager, ExtensionDefaults.off, "the other Mac's pick stands")
          system.setDefaultPasswordManager(ExtensionDefaults.builtIn)
        }
        try await ctx.step("one Dew's list doesn't name: asked by its own name; Use puts it in Settings' picker with its icon") {
          try await engine.uninstall(bitwarden)
          let other = try await engine.loadUnpacked(at: try ctx.checkoutFile("Tests/Fixtures/extension/password-default-other"))
          ctx.onCleanup {
            model.forgetPasswordDefaultAsked(other)
            try? await engine.uninstall(other)
          }
          try ctx.require(!ExtensionDefaults.isPasswordManager(other), "not a password manager Dew knows", other)
          // A store-length name, as "NordPass® Password Manager & Digital Vault" is.
          let longName = "Test Vault Password Manager & Digital Wallet"
          let otherCard = "needsYou.card.\(NeedsYou.passwordDefaultID(other))"
          try await ctx.waitUntil("its card", timeout: 10) { E2EViewFrames.frame(otherCard, in: w) != nil }
          ctx.expectEqual(system.passwordDefaultAskName, longName, "the card's name: the extension's own")
          _ = try await ctx.visibleControl("needsYou.passwordDefault.use", in: w, "Use")
          try await E2EWindowHelpers.captureBothAppearances(ctx, w, "password-default-other-card")
          try await click("needsYou.passwordDefault.use")
          try await ctx.waitUntil("it's the default", timeout: 5) {
            system.currentPasswordManager == other && E2EViewFrames.frame(otherCard, in: w) == nil
          }
          let row = system.passwordManagerChoices.first { $0.id == other }
          ctx.expectEqual(row?.title, longName, "Settings' picker lists it by its own name")
          if case .image(_, _) = row?.icon {} else { ctx.expect(false, "its own icon in the picker", String(describing: row?.icon)) }
          if let names = E2EDew.dewAgentNamesPasswordManager { ctx.expect(names(app, longName), "Dew Agent names it") }
          ctx.expect(model.isPinned(other, in: system.currentWorkspaceID), "pinned to the top bar")
          let saved = app.colorScheme
          app.colorScheme = .light
          system.env.modals.present(.accountPreferences(.passwordManager), keyboardShortcut: false)
          await ctx.sleep(1.2)
          if E2EShots.enabled { ctx.capture(w, "password-default-other-settings") }
          system.env.modals.dismiss()
          app.colorScheme = saved
          await ctx.sleep(0.3)
        }
      }
    }]
  }
}
