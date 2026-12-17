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
          // A pick just made (a synced one too) has Dew bring the browser's extensions in line with it, in a task of its
          // own (`adoptDefault`): run after this turns the fixture off, it would turn it straight back on. Let it start,
          // then wait behind it (the syncs run one at a time).
          await Task.yield()
          await model.syncChromeEnabledState(for: system.currentWorkspaceID)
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
      // Dew's hidden list (`ExtensionDefaults.hiddenPasswordManagers`): a store install of one is asked about as it
      // comes in, as the pickers' are, by Dew's short name. The mock engine's list stands in for the store's install (a
      // real one can't take NordPass's id): the store's name, Dew's prompt having said where it goes (`expectInstall`).
      // Installed, it's in both pickers whatever the default is; not installed, in neither.
      s.test("a password manager on Dew's hidden list: asked as it installs, by its short name, and Settings names it so",
             timeout: 90, requires: [.shellDriver, .captures]) { ctx in
        let (_, w) = try await ctx.shell()
        let app = try ctx.unwrap(E2EDew.app, "app")
        let system = try ctx.unwrap(app.extensions, "extensions system")
        guard let mock = (app.engine.underlying as? MockBrowserEngine)?.mockExtensions else {
          try ctx.skip("needs the mock engine: run with --mock")
        }
        let model = system.model
        let nordPass = "eiaeiblijfjekdanodkjadfinkhbfgcd"
        let bitwarden = "nngceckbapebfimnlniiiahkandclblb"
        let hidden = Set(ExtensionDefaults.hiddenPasswordManagers.map(\.id))
        try ctx.require(ExtensionDefaults.isKnownPasswordManager(nordPass) && !ExtensionDefaults.isPasswordManager(nordPass),
                        "NordPass is on the hidden list, not the pickers'")
        let savedDefault = model.settings.defaultPasswordManager
        let savedScheme = app.colorScheme
        let shortcuts = system.env.shortcuts
        let savedKeys = shortcuts.shortcuts(for: .openPasswordManager)
        // Restored as it was: a default isn't saved back as a remap (`setShortcuts` stores even the defaults).
        let wasRemapped = shortcuts.isRemapped(.openPasswordManager)
        system.setDefaultPasswordManager(ExtensionDefaults.builtIn)
        ctx.onCleanup {
          system.env.modals.dismiss()
          if wasRemapped { shortcuts.setShortcuts(savedKeys, for: .openPasswordManager) } else { shortcuts.resetToDefault(.openPasswordManager) }
          mock.installed.removeAll { $0.id == nordPass || $0.id == bitwarden }
          model.reloadInstalled()
          model.setDefaultPasswordManager(savedDefault)
          app.colorScheme = savedScheme
        }
        @MainActor func ask() -> SensitiveOperation? {
          guard case .sensitiveOperation(let op)? = system.env.modals.modal else { return nil }
          return op.title?.hasSuffix("as your default password manager?") == true ? op : nil
        }
        let pinned = "The extension will be pinned to your top bar"
        // The question names the person's own key for Open password manager, as it is now.
        @MainActor func expectKeys(_ why: String) throws {
          let keys = try ctx.unwrap(shortcuts.glyphs(for: .openPasswordManager), "Open password manager's key")
          ctx.expectEqual(ask()?.message, "\(pinned), and you will be able to open it quickly by hitting \(keys).", why)
        }

        try await ctx.step("not installed: in neither picker") {
          ctx.expect(hidden.isDisjoint(with: system.passwordManagerChoices.map(\.id)), "none of the hidden list offered",
                     "\(system.passwordManagerChoices.map(\.title))")
        }
        try await ctx.step("it installs from the store under its store name: asked at once, by Dew's short name") {
          app.colorScheme = .light
          model.expectInstall(nordPass, scope: .global)
          mock.installed.append(ExtensionInfo(id: nordPass, name: "NordPass® Password Manager & Digital Vault", version: "1.0",
                                              description: "", isEnabled: true, iconPNG: MockExtensionsController.icon(hue: 0.55),
                                              hasPopup: true, optionsURL: nil, homepageURL: nil, isUnpacked: false, permissions: []))
          mock.onChange?()
          try await ctx.waitUntil("the install's question", timeout: 5) { ask() != nil }
          ctx.expectEqual(ask()?.title, "Set NordPass as your default password manager?", "the question, by the short name")
          try expectKeys("the default key")
          await ctx.sleep(1.2)
          if E2EShots.enabled { E2EWindowHelpers.captureWithPopovers(ctx, w, "hidden-password-manager-ask-light") }
        }
        // Asked again for the same install (`handleNewlyInstalledDefaultCandidate`), so the text is read after a change.
        try await ctx.step("remapped: the question names the new key") {
          system.env.modals.dismiss()
          let remap = Shortcut("k", [.command, .option, .shift])
          shortcuts.setShortcuts([remap], for: .openPasswordManager)
          try ctx.require(shortcuts.shortcuts(for: .openPasswordManager) == [remap], "Open password manager remapped")
          system.handleNewlyInstalledDefaultCandidate(nordPass)
          try await ctx.waitUntil("the question again", timeout: 5) { ask() != nil }
          try expectKeys("the remapped key")
          ctx.expect(ask()?.message.contains(shortcuts.glyphs(for: remap)) == true, "the remap's own glyphs",
                     ask()?.message ?? "no question")
        }
        try await ctx.step("no key: the question only says where it goes") {
          system.env.modals.dismiss()
          shortcuts.setShortcuts([], for: .openPasswordManager)
          try ctx.require(shortcuts.glyphs(for: .openPasswordManager) == nil, "Open password manager unbound")
          system.handleNewlyInstalledDefaultCandidate(nordPass)
          try await ctx.waitUntil("the question again", timeout: 5) { ask() != nil }
          ctx.expectEqual(ask()?.message, "\(pinned).", "no key named")
          await ctx.sleep(1.2)
          if E2EShots.enabled { E2EWindowHelpers.captureWithPopovers(ctx, w, "hidden-password-manager-ask-unbound-light") }
        }
        try await ctx.step("yes: the default, and Settings' picker and Dew Agent call it NordPass") {
          let op = try ctx.unwrap(ask(), "the question")
          let yes = try ctx.unwrap(op.buttons.first { $0.style == .mainAction }, "its main button")
          system.env.modals.dismiss()
          yes.action()
          try await ctx.waitUntil("NordPass the default", timeout: 5) { system.currentPasswordManager == nordPass }
          ctx.expectEqual(system.passwordManagerChoices.first { $0.id == nordPass }?.title, "NordPass", "Settings' picker")
          if let names = E2EDew.dewAgentNamesPasswordManager { ctx.expect(names(app, "NordPass"), "Dew Agent names it") }
          ctx.expect(system.passwordInstallAskedAt[nordPass] != nil, "its install's question counts as the ask (no card later)")
        }
        // The install's question asks only while Dew Keychain is the default; whatever the default, an installed one is
        // in both pickers and picked there as the pickers' own are.
        try await ctx.step("Bitwarden the default: NordPass is in the chooser and Settings' menu, and picked there it's the default") {
          mock.installed.append(ExtensionInfo(id: bitwarden, name: "Bitwarden Password Manager", version: "1.0", description: "",
                                              isEnabled: true, iconPNG: MockExtensionsController.icon(hue: 0.62), hasPopup: true,
                                              optionsURL: nil, homepageURL: nil, isUnpacked: false, permissions: []))
          mock.onChange?()
          try await ctx.waitUntil("Bitwarden installed", timeout: 5) { model.info(bitwarden) != nil }
          system.setDefaultPasswordManager(bitwarden)
          try await ctx.waitUntil("Bitwarden the default", timeout: 5) { system.currentPasswordManager == bitwarden }
          system.env.modals.dismiss()
          // The shots first: on a build without the change they show what was missing, before the checks stop the step.
          system.env.modals.present(.chooseDefaultPasswordManager(source: .app), keyboardShortcut: false)
          await ctx.sleep(1)
          // Typed "Nord", as a person narrows it: the row past the list's first screen, with its icon.
          @MainActor func find<T: NSView>(_ view: NSView?, _ type: T.Type) -> [T] {
            guard let view else { return [] }
            return ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { find($0, type) }
          }
          if let field = find(w.contentView, NavigableNSTextField.self).first {
            field.stringValue = "Nord"
            (field.delegate as? NSTextFieldDelegate)?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
            await ctx.sleep(0.6)
          }
          let chooserRows = find(w.contentView, ModalSearchList.Row.self).filter { !$0.isHiddenOrHasHiddenAncestor }
          if E2EShots.enabled { ctx.capture(w, "hidden-password-manager-chooser-light") }
          ctx.expect(chooserRows.contains { row in find(row, NSTextField.self).contains { $0.stringValue == "NordPass" } },
                     "NordPass in the chooser")
          system.env.modals.dismiss()
          await ctx.sleep(0.4)
          system.env.modals.present(.accountPreferences(.passwordManager), keyboardShortcut: false)
          await ctx.sleep(1.2)
          let popup = try ctx.unwrap(NSApp.windows.lazy.compactMap {
            UIPasswordAppCardSuites.popUp(in: $0.contentView, id: "preferences.picker.Password manager")
          }.first, "Settings' picker")
          let menu = try ctx.unwrap(popup.menu, "its menu")
          await UIPasswordAppCardSuites.captureOpenMenu(ctx, popup, "hidden-password-manager-settings-menu")

          let choices = system.passwordManagerChoices
          ctx.expectEqual(choices.map(\.id).filter(hidden.contains), [nordPass], "the installed one, no other of the hidden list")
          let row = choices.first { $0.id == nordPass }
          ctx.expectEqual(row?.title, "NordPass", "by its short name")
          if case .image(_, _) = row?.icon {} else { ctx.expect(false, "its own extension icon in the chooser", String(describing: row?.icon)) }
          popup.menuNeedsUpdate(menu)
          let index = popup.indexOfItem(withTitle: "NordPass")
          try ctx.require(index >= 0, "NordPass in Settings' menu", "\(popup.itemTitles)")
          // As a person picks: the menu filled as it opens, then the item.
          popup.selectItem(at: index)
          _ = popup.sendAction(popup.action, to: popup.target)
          try await ctx.waitUntil("NordPass the default", timeout: 5) { system.currentPasswordManager == nordPass }
          ctx.expect(model.scope(of: nordPass, in: system.currentWorkspaceID) == .global, "on everywhere")
          ctx.expect(model.isPinned(nordPass, in: system.currentWorkspaceID), "pinned to the top bar")
          ctx.expect(app.passwords?.isBuiltInDefault == false, "Dew Keychain no longer fills logins")
          await ctx.sleep(0.6)
          ctx.expectEqual(popup.titleOfSelectedItem, "NordPass", "the row shows it")
          if E2EShots.enabled { ctx.capture(w, "hidden-password-manager-settings-picked-light") }
          system.env.modals.dismiss()
          await ctx.sleep(0.3)
        }
      }
    }]
  }
}
