#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Dew's ad blocker is uBlock Origin Lite, which Dew installs itself (`DefaultExtensionInstalls`, `DefaultExtensionInstaller`).
///
/// Real shell, real engine, the Chrome Web Store and two ad networks (network): with uBO Lite not installed and the
/// setting on Dew's own, the launch's look installs it with nothing opening (no store page, no prompt, no modal), on
/// everywhere and pinned; a page's ad-network scripts are then blocked. "None (show ads)" uninstalls it and they load;
/// Dew's own again installs it again, by itself, and they're blocked. Explicit only (network;
/// it uninstalls the profile's uBO Lite first and puts things back after): `scripts/run-e2e.sh adblock`.
final class AdBlockerSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("adblock", explicitOnly: true) { s in
      s.summary = "Dew's ad blocker: uBlock Origin Lite installs by itself and blocks ads; None shows them."
      let req: Set<E2ERequirement> = [.shellDriver, .commandDriver, .realEngine, .fixtures]

      s.test("Dew's ad blocker: uBlock Origin Lite installs by itself with nothing opening and blocks a page's ads; None (show ads) uninstalls it and lets them through, on again installs it and blocks",
             timeout: 300, requires: req) { ctx in
        let (d, w, _) = try await ctx.commandTrackShell()
        let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
        let extensions = try ctx.unwrap(system.extensions, "extensions system")
        let model = extensions.model
        let env = system.env
        let id = UBlockOriginLite.id
        let blockerBefore = extensions.currentAdBlocker
        let installedBefore = model.info(id) != nil
        ctx.onCleanup {
          extensions.installsDefaultExtensions = false
          env.modals.dismiss()
          model.setDefaultAdBlocker(blockerBefore)
          if !installedBefore, model.info(id) != nil { try? await model.uninstall(id) }
        }

        /// The ad page in a new tab: how each ad network's script fared.
        @MainActor func ads(_ label: String) async throws -> [String: String] {
          let url = try ctx.fixture("/adblock/ads.html", ["run": label])
          let tabID = await d.e2eCreateTab(url: url, workspaceID: d.e2eCurrentWorkspaceID(), parentID: nil, select: true)
          ctx.onCleanup { await d.e2eCloseTab(id: tabID) }
          try await ctx.waitUntil("\(label): ads page displayed", timeout: 10) { ctx.isDisplayed(d, w, tabID) }
          let browser = try ctx.unwrap(d.e2eBrowser(tabID: tabID), "page browser")
          let result = try await ctx.waitForJS(browser, "window.__ads && JSON.stringify(window.__ads)", timeout: 30)
          let json = try ctx.unwrap(result.string, "\(label): window.__ads")
          let decoded = try JSONDecoder().decode([String: String].self, from: Data(json.utf8))
          ctx.log("\(label): \(decoded)")
          return decoded
        }

        /// Settings › Websites, its ad blocker row, as a capture.
        @MainActor func captureSettings(_ name: String) async {
          env.modals.present(.accountPreferences(.websiteSettings(.settings)))
          await ctx.sleep(1)
          ctx.capture(w, name)
          env.modals.dismiss()
          await ctx.sleep(0.3)
        }

        @MainActor func chromeEnabled() async -> Bool? {
          await ctx.engine.extensions.refresh()
          return ctx.engine.extensions.installed.first { $0.id == id }?.isEnabled
        }

        try await ctx.step("start without uBlock Origin Lite, the setting on Dew's own") {
          if model.info(id) != nil { try await model.uninstall(id) }
          model.setDefaultAdBlocker(ExtensionDefaults.builtIn)
          ctx.expect(model.info(id) == nil, "not installed")
          let before = try await ads("no blocker")
          ctx.expectEqual(before, ["adsense": "loaded", "gpt": "loaded"], "with nothing blocking, both ad scripts load (the network is up)")
          ctx.expect(extensions.defaultInstall(.adBlocker) == nil, "nothing tried yet: Settings says nothing")
        }

        try await ctx.step("the launch's look installs it by itself: no store page, no prompt") {
          extensions.installsDefaultExtensions = true
          let tabsBefore = env.context.tabs.count
          extensions.installDefaultsAtLaunch()
          try await ctx.waitUntil("uBlock Origin Lite installed and the default", timeout: 180, poll: 0.5) {
            extensions.currentAdBlocker == id && model.info(id) != nil
          }
          ctx.expect(env.context.webStoreTabID(for: id) == nil, "no store page opened")
          ctx.expectEqual(env.context.tabs.count, tabsBefore, "no page opened")
          ctx.expect(env.modals.modal == nil, "nothing asked")
          ctx.expectEqual(model.scope(of: id, in: env.context.currentWorkspaceID), .global, "on in every workspace")
          ctx.expect(model.isPinned(id, in: env.context.currentWorkspaceID), "pinned")
          ctx.expect(model.info(id)?.isUnpacked == false, "a store install (it updates from the store)")
          ctx.expect(extensions.defaultInstall(.adBlocker) == nil, "Settings has nothing to say")
          try await ctx.waitUntil("on in Chrome", timeout: 10) { await chromeEnabled() == true }
          let blocked = try await ads("uBO Lite on")
          ctx.expectEqual(blocked, ["adsense": "blocked", "gpt": "blocked"], "both ad scripts blocked")
          await captureSettings("settings-websites-adblocker-on")
        }

        try await ctx.step("None (show ads) uninstalls it: ads load") {
          extensions.setDefaultAdBlocker(ExtensionDefaults.off)
          try await ctx.waitUntil("uninstalled", timeout: 15) { model.info(id) == nil && model.adBlockerRemoval == nil }
          try await ctx.waitUntil("gone from Chrome", timeout: 10) { await chromeEnabled() == nil }
          ctx.expectEqual(extensions.currentAdBlocker, ExtensionDefaults.off, "None")
          let shown = try await ads("None")
          ctx.expectEqual(shown, ["adsense": "loaded", "gpt": "loaded"], "ads show")
        }

        try await ctx.step("Dew's own again: installed again by itself, ads blocked") {
          let tabsBefore = env.context.tabs.count
          extensions.setDefaultAdBlocker(ExtensionDefaults.builtIn)
          try await ctx.waitUntil("uBlock Origin Lite installed again and the default", timeout: 180, poll: 0.5) {
            extensions.currentAdBlocker == id && model.info(id) != nil
          }
          ctx.expect(env.context.webStoreTabID(for: id) == nil && env.context.tabs.count == tabsBefore, "no store page")
          try await ctx.waitUntil("on in Chrome again", timeout: 10) { await chromeEnabled() == true }
          let again = try await ads("on again")
          ctx.expectEqual(again, ["adsense": "blocked", "gpt": "blocked"], "blocked again")
        }
      }

      s.test("Settings: a default's extension that didn't install shows it in its row, with Try again (a spinner while it retries); the password manager's row follows its pick live",
             timeout: 300, requires: [.shellDriver, .commandDriver, .realEngine]) { ctx in
        let (_, w, _) = try await ctx.commandTrackShell()
        let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
        let extensions = try ctx.unwrap(system.extensions, "extensions system")
        let model = extensions.model
        let env = system.env
        let id = UBlockOriginLite.id
        let bitwarden = ExtensionDefaults.passwordManagers[4].id
        let blockerBefore = extensions.currentAdBlocker
        let store = SettingsGateStore()
        ctx.onCleanup {
          store.open()
          extensions.installsDefaultExtensions = false
          extensions.defaultsStore = nil
          extensions.defaultInstallers = [:]
          env.modals.dismiss()
          model.cancelExpectedInstall(bitwarden)
          model.setDefaultPasswordManager(ExtensionDefaults.builtIn)
          model.setDefaultAdBlocker(blockerBefore)
          if model.info(bitwarden) != nil { try? await model.uninstall(bitwarden) }
        }

        @MainActor func capture(_ category: PreferencesCategory, _ name: String) async {
          if env.modals.modal != .accountPreferences(category) { env.modals.present(.accountPreferences(category)) }
          await ctx.sleep(1)
          ctx.capture(w, name)
        }

        // A default's row as on screen, by its pop-up's tag and the row's: the pop-up (made again when the row's words
        // change) and the words. A tag is a probe view inside the tagged one (`ViewAnchors.tag`): its superview.
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        @MainActor func rowPopUp(_ picker: String) -> NSPopUpButton? {
          E2EViewFrames.tagged("preferences.picker.\(picker)", in: w)?.view.superview as? NSPopUpButton
        }
        @MainActor func rowWords(_ row: String) -> [String] {
          var found: [String] = []
          func walk(_ view: NSView) {
            if let field = view as? NSTextField, !field.isHiddenOrHasHiddenAncestor, !field.stringValue.isEmpty { found.append(field.stringValue) }
            view.subviews.forEach(walk)
          }
          if let view = E2EViewFrames.tagged(row, in: w)?.view.superview { walk(view) }
          return found
        }
        /// As a person picks: the menu filled as it opens (it holds the chosen item until then), then the item.
        @MainActor func rowPick(_ picker: String, _ title: String) throws {
          let popUp = try ctx.unwrap(rowPopUp(picker), "\(picker)'s pop-up")
          if let menu = popUp.menu { menu.delegate?.menuNeedsUpdate?(menu) }
          let index = popUp.indexOfItem(withTitle: title)
          try ctx.require(index >= 0, "\(title) in \(popUp.itemTitles)")
          popUp.selectItem(at: index)
          _ = popUp.sendAction(popUp.action, to: popUp.target)
        }
        @MainActor func ended(_ id: String) -> Bool { extensions.defaultInstallers[id].map { $0.state != .installing } ?? true }
        @MainActor func toasted(_ name: String) -> Bool { app.toasts.toasts.contains { $0.title == "Couldn't install \(name)" } }
        @MainActor func clearToasts() { for toast in app.toasts.toasts { app.toasts.dismiss(id: toast.id) } }

        try await ctx.step("the normal row: nothing waits") {
          if model.info(id) != nil { try await model.uninstall(id) }
          model.setDefaultAdBlocker(ExtensionDefaults.builtIn)
          extensions.installsDefaultExtensions = true
          // The install test before this one leaves its real-store installer cached: drop it, so this store is the one asked.
          extensions.defaultInstallers = [:]
          extensions.defaultsStore = store
          ctx.expect(extensions.defaultInstall(.adBlocker) == nil, "nothing tried")
          await capture(.websiteSettings(.settings), "settings-adblocker-normal")
        }

        try await ctx.step("uBlock Origin Lite didn't install (the store unreachable): the row says so, with Try again") {
          extensions.installDefaultsAtLaunch()
          try await ctx.waitUntil("didn't install", timeout: 10) {
            extensions.defaultInstall(.adBlocker).map { !$0.isInstalling } ?? false
          }
          ctx.expect(model.info(id) == nil, "not installed")
          await capture(.websiteSettings(.settings), "settings-adblocker-failed")
        }

        try await ctx.step("Try again: a spinner while it retries, then it didn't install again") {
          store.hold()
          extensions.retryDefaultInstall(.adBlocker)
          try await ctx.waitUntil("retrying", timeout: 5) { extensions.defaultInstall(.adBlocker)?.isInstalling == true }
          await capture(.websiteSettings(.settings), "settings-adblocker-retrying")
          store.open()
          try await ctx.waitUntil("didn't install again", timeout: 10) {
            extensions.defaultInstall(.adBlocker).map { !$0.isInstalling } ?? false
          }
        }

        // Websites' ad blocker row, picked in its pop-up while it's open: Dew's own (uBlock Origin Lite) or None.
        let blocker = "Ad blocker", blockerRow = "preferences.websites.adBlocker", none = "None (show ads)"
        @MainActor func blockerShows(_ title: String, saying text: String) -> Bool {
          rowPopUp(blocker)?.titleOfSelectedItem == title && rowWords(blockerRow).contains { $0.contains(text) }
        }
        @MainActor func blockerSettled(_ title: String) -> Bool {
          blockerShows(title, saying: "Turn it off for one site from its popup.")
            && !rowWords(blockerRow).contains { $0.contains("Installing") || $0.contains("didn't install") }
        }

        try await ctx.step("Websites' row, live: None settles it; Dew's own picked installs; None mid-install settles it again, its install ending unseen; Dew's own picked and failed shows the strip") {
          // The earlier steps' failure toasts would sit in these shots.
          clearToasts()
          env.modals.present(.accountPreferences(.websiteSettings(.settings)))
          try await ctx.waitUntil("the ad blocker row", timeout: 5) { rowPopUp(blocker) != nil }
          try rowPick(blocker, none)
          try await ctx.waitUntil("None, nothing waiting", timeout: 5) { blockerSettled(none) }
          await ctx.sleep(0.5)
          ctx.capture(w, "settings-adblocker-none")

          store.hold()
          try rowPick(blocker, UBlockOriginLite.name)
          try await ctx.waitUntil("uBlock Origin Lite installing", timeout: 5) {
            blockerShows(UBlockOriginLite.name, saying: "Installing \(UBlockOriginLite.name)…")
          }
          ctx.expect(!rowWords(blockerRow).contains { $0.contains("didn't install") }, "a first install, not the earlier failure", "\(rowWords(blockerRow))")
          await ctx.sleep(0.5)
          ctx.capture(w, "settings-adblocker-installing")

          try rowPick(blocker, none)
          try await ctx.waitUntil("None again, nothing waiting", timeout: 5) { blockerSettled(none) }
          clearToasts()
          store.open()
          try await ctx.waitUntil("uBlock Origin Lite's install ended", timeout: 10) { ended(id) }
          await ctx.sleep(0.5)
          ctx.expect(blockerSettled(none), "still None, no strip", "\(rowWords(blockerRow))")
          ctx.expect(!toasted(UBlockOriginLite.name), "no \"Couldn't install\" for an install the person moved on from")
          ctx.expectEqual(extensions.currentAdBlocker, ExtensionDefaults.off, "None")
          ctx.capture(w, "settings-adblocker-changed")

          try rowPick(blocker, UBlockOriginLite.name)
          try await ctx.waitUntil("didn't install, in the row", timeout: 10) {
            blockerShows(UBlockOriginLite.name, saying: "\(UBlockOriginLite.name) didn't install")
              && rowWords(blockerRow).contains { $0.contains("Ads show until it's in.") }
          }
          ctx.expect(env.modals.modal == .accountPreferences(.websiteSettings(.settings)), "still on Websites")
          await ctx.sleep(0.5)
          ctx.capture(w, "settings-adblocker-picked-failed")
          env.modals.dismiss()
          await ctx.sleep(0.5)
        }

        // Passwords & AutoFill's row.
        let onePassword = ExtensionDefaults.passwordManagers[0].id
        let bitwardenName = try ctx.unwrap(extensions.passwordManagerChoices.first { $0.id == bitwarden }?.title, "Bitwarden's choice")
        let onePasswordName = try ctx.unwrap(extensions.passwordManagerChoices.first { $0.id == onePassword }?.title, "1Password's choice")
        ctx.onCleanup { model.cancelExpectedInstall(onePassword) }
        @MainActor func popUp() -> NSPopUpButton? { rowPopUp("Password manager") }
        @MainActor func words() -> [String] { rowWords("preferences.passwords.manager") }
        @MainActor func shows(_ title: String, saying text: String) -> Bool {
          popUp()?.titleOfSelectedItem == title && words().contains { $0.contains(text) }
        }
        /// Nothing waits: the row's title alone under it, no "Installing…", no "didn't install".
        @MainActor func showsSettled(_ title: String) -> Bool {
          shows(title, saying: "Password manager") && !words().contains { $0.contains("Installing") || $0.contains("didn't install") }
        }
        @MainActor func pick(_ title: String) throws { try rowPick("Password manager", title) }

        try await ctx.step("a password manager picked (Bitwarden) in its open row: the row shows it at once, installing") {
          // The Websites step's failure toast would sit in these shots.
          clearToasts()
          store.hold()
          env.modals.present(.accountPreferences(.passwordManager))
          try await ctx.waitUntil("the password manager row", timeout: 5) { popUp() != nil }
          try pick(bitwardenName)
          try await ctx.waitUntil("Bitwarden, installing, in the row", timeout: 5) { shows(bitwardenName, saying: "Installing \(bitwardenName)…") }
          ctx.expectEqual(extensions.currentPasswordManager, ExtensionDefaults.builtIn, "Dew Keychain fills until it's in")
          await ctx.sleep(0.5)
          ctx.capture(w, "settings-passwords-installing")
        }

        try await ctx.step("Dew Keychain picked back while it installs: the row shows Dew Keychain, and Bitwarden's install ends unseen") {
          try pick("Dew Keychain")
          try await ctx.waitUntil("Dew Keychain, nothing waiting", timeout: 5) { showsSettled("Dew Keychain") }
          ctx.expect(model.pendingDefaults[.passwordManager] == nil && model.isWithdrawn(bitwarden), "Bitwarden's pick withdrawn")
          clearToasts()
          store.open()
          try await ctx.waitUntil("Bitwarden's install ended", timeout: 10) { ended(bitwarden) }
          await ctx.sleep(0.5)
          ctx.expect(showsSettled("Dew Keychain"), "still Dew Keychain, no strip", "\(words())")
          ctx.expect(!toasted(bitwardenName), "no \"Couldn't install Bitwarden\" for an install the person moved on from")
          ctx.expectEqual(extensions.currentPasswordManager, ExtensionDefaults.builtIn, "Dew Keychain")
          ctx.capture(w, "settings-passwords-changed")
        }

        try await ctx.step("picked again, away, and again while it installs, then 1Password: only the last pick shows, waits and says it failed") {
          store.hold()
          try pick(bitwardenName)
          try await ctx.waitUntil("Bitwarden installing afresh", timeout: 5) { shows(bitwardenName, saying: "Installing \(bitwardenName)…") }
          ctx.expect(!words().contains { $0.contains("didn't install") }, "a first install again, not the moved-on one's failure", "\(words())")
          try pick("Dew Keychain")
          try await ctx.waitUntil("Dew Keychain", timeout: 5) { showsSettled("Dew Keychain") }
          try pick(bitwardenName)
          try await ctx.waitUntil("Bitwarden again, its install still running", timeout: 5) { shows(bitwardenName, saying: "Installing \(bitwardenName)…") }
          ctx.expect(!model.isWithdrawn(bitwarden) && model.pendingDefaults[.passwordManager] == bitwarden, "Bitwarden is the pick again")
          try pick(onePasswordName)
          try await ctx.waitUntil("1Password installing", timeout: 5) { shows(onePasswordName, saying: "Installing \(onePasswordName)…") }
          ctx.expect(model.pendingDefaults[.passwordManager] == onePassword && model.isWithdrawn(bitwarden), "1Password waits; Bitwarden withdrawn")
          clearToasts()
          store.open()
          try await ctx.waitUntil("both installs ended", timeout: 10) { ended(bitwarden) && ended(onePassword) }
          try await ctx.waitUntil("1Password didn't install, in the row", timeout: 5) {
            shows(onePasswordName, saying: "\(onePasswordName) didn't install")
          }
          ctx.expect(!words().contains { $0.contains(bitwardenName) }, "nothing about Bitwarden in the row", "\(words())")
          ctx.expect(toasted(onePasswordName) && !toasted(bitwardenName), "only 1Password's failure is said")
          ctx.expectEqual(extensions.currentPasswordManager, ExtensionDefaults.builtIn, "Dew Keychain fills meanwhile")
          ctx.capture(w, "settings-passwords-changed-twice")
        }

        try await ctx.step("Bitwarden picked and it didn't install: the same row says so, without leaving the section") {
          try pick(bitwardenName)
          try await ctx.waitUntil("didn't install, in the row", timeout: 10) {
            shows(bitwardenName, saying: "\(bitwardenName) didn't install") && words().contains { $0.contains("Dew Keychain fills in your logins") }
          }
          ctx.expect(!words().contains { $0.contains(onePasswordName) }, "nothing about 1Password left", "\(words())")
          ctx.expect(env.modals.modal == .accountPreferences(.passwordManager), "still on Passwords & AutoFill")
          await ctx.sleep(0.5)
          ctx.capture(w, "settings-passwords-failed")
        }

        try await ctx.step("from the store: picked away before it's in, then back while Dew removes the copy that landed: it installs again and comes in as the default, without leaving the section") {
          let hold = WithdrawnHold()
          model.beforeWithdrawnUninstall = { await hold.wait() }
          ctx.onCleanup {
            hold.release()
            model.beforeWithdrawnUninstall = nil
          }
          extensions.defaultsStore = nil
          extensions.defaultInstallers = [:]
          extensions.retryDefaultInstall(.passwordManager)
          try await ctx.waitUntil("Bitwarden installing from the store", timeout: 5) { shows(bitwardenName, saying: "Installing \(bitwardenName)…") }
          try pick("Dew Keychain")
          try await ctx.waitUntil("Bitwarden landed off, on its way out", timeout: 180, poll: 0.25) { model.withdrawnRemoval(bitwarden) != nil }
          try await ctx.waitUntil("Dew Keychain, nothing waiting", timeout: 5) { showsSettled("Dew Keychain") }
          try pick(bitwardenName)
          try await ctx.waitUntil("Bitwarden, installing again", timeout: 5) { shows(bitwardenName, saying: "Installing \(bitwardenName)…") }
          ctx.expectEqual(extensions.currentPasswordManager, ExtensionDefaults.builtIn, "Dew Keychain until it's in again")
          await ctx.sleep(0.5)
          ctx.capture(w, "settings-passwords-reinstalling")
          hold.release()
          try await ctx.waitUntil("Bitwarden installed again and the default", timeout: 180, poll: 0.5) {
            extensions.currentPasswordManager == bitwarden && model.info(bitwarden) != nil && model.withdrawnRemoval(bitwarden) == nil
          }
          try await ctx.waitUntil("the row shows it, nothing waiting", timeout: 5) { showsSettled(bitwardenName) }
          await ctx.sleep(1)
          ctx.expectEqual(extensions.currentPasswordManager, bitwarden, "it stays the default (no fallback once the old copy's gone)")
          ctx.expect(env.modals.modal == .accountPreferences(.passwordManager), "still on Passwords & AutoFill")
          ctx.capture(w, "settings-passwords-installed")
        }
      }
    }]
  }
}

/// The Chrome Web Store for Settings' failure captures: unreachable (nothing installs), and held while a retry's spinner
/// is captured.
@MainActor
private final class SettingsGateStore: WebStoreInstalling {
  private var held = false
  private var waiters: [CheckedContinuation<Void, Never>] = []

  func hold() { held = true }
  func open() {
    held = false
    waiters.forEach { $0.resume() }
    waiters = []
  }

  func install(_ id: String, manifest: String, name: String) async -> (installed: Bool, result: String) { (false, "error:offline") }
  func currentManifest(_ id: String) async -> WebStoreManifest.Lookup {
    if held { await withCheckedContinuation { waiters.append($0) } }
    return .unreachable
  }
  func permissionWarnings(forManifest manifest: String) async -> [String]? { nil }
  func isInstalled(_ id: String) async -> Bool { false }
}

/// Holds the uninstall of a withdrawn install that landed (`ExtensionsModel.beforeWithdrawnUninstall`), so the spec picks
/// it again while it's on its way out.
@MainActor
private final class WithdrawnHold {
  private var waiter: CheckedContinuation<Void, Never>?
  private var isOpen = false

  func wait() async {
    guard !isOpen else { return }
    await withCheckedContinuation { waiter = $0 }
  }

  func release() {
    isOpen = true
    waiter?.resume()
    waiter = nil
  }
}
