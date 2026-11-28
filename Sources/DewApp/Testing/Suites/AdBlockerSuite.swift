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

      s.test("Settings: a default's extension that didn't install shows it in its row, with Try again (a spinner while it retries)",
             timeout: 120, requires: [.shellDriver, .commandDriver, .realEngine]) { ctx in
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
        }

        @MainActor func capture(_ category: PreferencesCategory, _ name: String) async {
          if env.modals.modal != .accountPreferences(category) { env.modals.present(.accountPreferences(category)) }
          await ctx.sleep(1)
          ctx.capture(w, name)
        }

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
          env.modals.dismiss()
          await ctx.sleep(0.5)
        }

        try await ctx.step("a password manager picked (Bitwarden) didn't install: its row in Passwords & AutoFill says so") {
          extensions.setDefaultInSetup(bitwarden, kind: .passwordManager)
          try await ctx.waitUntil("didn't install", timeout: 10) {
            extensions.defaultInstall(.passwordManager).map { !$0.isInstalling } ?? false
          }
          ctx.expectEqual(extensions.currentPasswordManager, ExtensionDefaults.builtIn, "Dew Keychain until it's in")
          await capture(.passwordManager, "settings-passwords-failed")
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
