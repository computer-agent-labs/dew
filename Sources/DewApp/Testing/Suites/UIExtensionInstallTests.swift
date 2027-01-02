#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Installing extensions: the Web Store's install prompt and unpacked folders.
extension UISuites {
  func addExtensionInstallTests(_ s: E2ESuite) {
    s.test("extensions: the Web Store install prompt closed without an answer (Esc, a click outside, another modal) answers no",
           requires: [.shellDriver]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let extensions = try ctx.unwrap(app.commandSystem?.extensions, "extensions system")
      let deliver = try ctx.unwrap(extensions.controller.onInstallRequest, "the install prompt's hook")
      ctx.onCleanup { env.modals.dismiss() }

      @MainActor func prompted(_ request: FakeExtensionInstallRequest) -> Bool {
        if case .installExtensionPrompt(let name, _, _) = env.modals.modal { return name == request.name }
        return false
      }
      let cases: [(String, @MainActor () -> Void)] = [
        ("Esc", { env.modals.clickOut(keyboardShortcut: true) }),
        ("a click outside", { env.modals.clickOut(keyboardShortcut: false) }),
        ("another modal", { env.modals.present(.extensionLauncher) }),
      ]
      for (index, (how, close)) in cases.enumerated() {
        let request = FakeExtensionInstallRequest(name: "E2E Install \(index)")
        deliver(request)
        try await ctx.waitUntil("\(how): Dew's install prompt", timeout: 3) { prompted(request) }
        close()
        try await ctx.waitUntil("\(how): the prompt went", timeout: 3) { !prompted(request) }
        ctx.expectEqual(request.answers, [false], "\(how): answered no, once")
        ctx.expect(extensions.pendingInstall == nil, "\(how): nothing left waiting")
        env.modals.dismiss()
      }

      // A second profile: the prompt offers every profile (its main button, Return) or this page's only (with Personal
      // alone, Add).
      let work = app.actions.createProfile(name: "E2E Install Work \(Int.random(in: 1000...9999))")
      ctx.onCleanup { app.actions.deleteProfile(work.id) }

      // A second request replacing the first: the first is no, the second stays asked, and its own button answers it.
      let first = FakeExtensionInstallRequest(name: "E2E Install first"), second = FakeExtensionInstallRequest(name: "E2E Install second")
      deliver(first)
      try await ctx.waitUntil("the first prompt", timeout: 3) { prompted(first) }
      deliver(second)
      try await ctx.waitUntil("the second prompt", timeout: 3) { prompted(second) }
      ctx.expectEqual(first.answers, [false], "the replaced one: no")
      ctx.expect(second.answers.isEmpty && extensions.pendingInstall === second, "the second waits for its answer")
      // Its three buttons sit in one row, never stacked (design rule K3): "All profiles", the main one, then "Only
      // <profile>" while it fits, else "This profile", and Cancel.
      let only: String? = "Only \(extensions.profileName(extensions.currentProfileID))"
      try await ctx.waitUntil("the second prompt's buttons", timeout: 3) {
        E2EViewFrames.frame("promptModal.button.Cancel", in: w) != nil
      }
      await ctx.sleep(0.3)
      let one = [only, "This profile"].compactMap { $0 }.lazy
        .compactMap { E2EViewFrames.frame("promptModal.button.\($0)", in: w) }.first
      let row = [E2EViewFrames.frame("promptModal.button.All profiles", in: w), one,
                 E2EViewFrames.frame("promptModal.button.Cancel", in: w)]
      ctx.expect(row.allSatisfy { $0 != nil }, "All profiles, the one profile's and Cancel buttons show", "\(row)")
      let tops = row.compactMap { $0?.minY }
      ctx.expect(tops.count == 3 && (tops.max()! - tops.min()!) <= 1, "the three buttons share one row", "\(row)")
      // Cancel on the leading edge, the main action rightmost.
      let xs = row.compactMap { $0?.minX }
      ctx.expect(xs.count == 3 && xs[2] < xs[1] && xs[1] < xs[0], "Cancel | the one profile | All profiles, left to right", "\(row)")
      ctx.capture(w, "extension-install-prompt")
      extensions.answerInstall(nil)  // its Cancel
      ctx.expectEqual(second.answers, [false], "Cancel: no, once")

      // Return presses All profiles: installed, on in every profile once it lands.
      let third = FakeExtensionInstallRequest(name: "E2E Install third")
      ctx.onCleanup { extensions.model.cancelExpectedInstall(third.extensionID) }
      deliver(third)
      try await ctx.waitUntil("the third prompt", timeout: 3) { prompted(third) }
      await ctx.sleep(0.3)
      await E2EInput.press(.returnKey, in: w)
      try await ctx.waitUntil("Return: installed", timeout: 3) { third.answers == [true] }
      ctx.expectEqual(extensions.model.expectedTarget(third.extensionID), .everywhere, "Return: on in every profile")
    }

    s.test("extensions: adding iCloud Passwords on a Mac whose helper refuses Dew shows Dew's card in place of the install prompt: Import passwords opens the import on the Passwords app, Add anyway goes on to the prompt, Cancel and Esc answer no; where it accepts Dew with another password manager the default, the usual prompt",
           requires: [.shellDriver]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let extensions = try ctx.unwrap(app.commandSystem?.extensions, "extensions system")
      let deliver = try ctx.unwrap(extensions.controller.onInstallRequest, "the install prompt's hook")
      let realRoute = ExtensionsSystem.iCloudPasswordsRoute
      ExtensionsSystem.iCloudPasswordsRoute = { .refuses }
      ctx.onCleanup {
        env.modals.dismiss()
        ExtensionsSystem.iCloudPasswordsRoute = realRoute
      }
      @MainActor func card() -> ModalContent? { iCloudPasswordsCard(env) }
      @MainActor func prompted(_ request: FakeExtensionInstallRequest) -> Bool {
        if case .installExtensionPrompt(let name, _, _) = env.modals.modal { return name == request.name }
        return false
      }
      @MainActor func iCloud() -> FakeExtensionInstallRequest {
        FakeExtensionInstallRequest(name: "iCloud Passwords", id: ExtensionsSystem.iCloudPasswordsID)
      }

      try await ctx.step("the card, not the install prompt, with nothing answered yet") {
        let request = iCloud()
        deliver(request)
        try await ctx.waitUntil("Dew's card", timeout: 3) { card() != nil }
        let content = try ctx.unwrap(card(), "the card")
        ctx.expectEqual(content.title, "iCloud Passwords needs a newer macOS", "its title")
        ctx.expectEqual(content.text, "Update your Mac in Software Update to use it in Dew. Meanwhile, Dew Keychain saves your passwords in iCloud Keychain, and you can import the ones in the Passwords app.", "its text")
        ctx.expectEqual(content.buttons.map(\.title), ["Import passwords", "Add anyway", "Cancel"], "its buttons")
        ctx.expectEqual(content.buttons.map(\.style), [.mainAction, .cancelAction, .cancelAction], "one filled main, the others neutral")
        ctx.expectEqual(content.buttons.map(\.shortcutEnabled), [true, false, true], "Esc is Cancel's")
        ctx.expect(request.answers.isEmpty && extensions.pendingInstall == nil, "the store is still waiting, no install prompt")
        // Cancel: no, once, as the install prompt's Cancel (the store's button resets).
        let cancel = try ctx.unwrap(content.buttons.last, "Cancel")
        env.modals.cancelling { cancel.action() }
        try await ctx.waitUntil("the card went", timeout: 3) { card() == nil }
        ctx.expectEqual(request.answers, [false], "Cancel: no, once")
        ctx.expect(extensions.pendingNotWorkingYet == nil, "nothing left waiting")
      }

      try await ctx.step("Esc and another modal: no") {
        for (how, close) in [("Esc", { @MainActor in env.modals.clickOut(keyboardShortcut: true) }),
                             ("another modal", { @MainActor in env.modals.present(.extensionLauncher) })] {
          let request = iCloud()
          deliver(request)
          try await ctx.waitUntil("\(how): the card", timeout: 3) { card() != nil }
          close()
          try await ctx.waitUntil("\(how): the card went", timeout: 3) { card() == nil }
          ctx.expectEqual(request.answers, [false], "\(how): no, once")
          ctx.expect(extensions.pendingNotWorkingYet == nil, "\(how): nothing left waiting")
          env.modals.dismiss()
        }
      }

      try await ctx.step("Add anyway: the usual install prompt, which answers it") {
        let request = iCloud()
        deliver(request)
        try await ctx.waitUntil("the card", timeout: 3) { card() != nil }
        let add = try ctx.unwrap(card()?.buttons.first { $0.title == "Add anyway" }, "Add anyway")
        add.action()
        try await ctx.waitUntil("the install prompt", timeout: 3) { prompted(request) }
        ctx.expect(request.answers.isEmpty && extensions.pendingInstall === request, "the prompt waits for its answer")
        extensions.answerInstall(nil)  // its Cancel
        ctx.expectEqual(request.answers, [false], "the prompt's Cancel: no, once")
      }

      try await ctx.step("Import passwords: the store hears no, the import opens on Safari & Passwords app") {
        let request = iCloud()
        deliver(request)
        try await ctx.waitUntil("the card", timeout: 3) { card() != nil }
        let open = try ctx.unwrap(card()?.buttons.first, "Import passwords")
        ctx.expectEqual(open.style, .mainAction, "the main action")
        open.action()
        try await ctx.waitUntil("the import sheet", timeout: 3) { env.modals.modal == .importView(.passwords) }
        ctx.expectEqual(request.answers, [false], "the store: no, once")
        try await ctx.waitUntil("the import sheet's view", timeout: 3) { w.contentView.flatMap { findImportSheet(in: $0) } != nil }
        let sheet = try ctx.unwrap(w.contentView.flatMap { findImportSheet(in: $0) }, "the import sheet")
        ctx.expectEqual(sheet.source, .safari, "on Safari & Passwords app")
        await ctx.sleep(0.5)
        ctx.capture(w, "icloud-passwords-import")
        env.modals.dismiss()
      }

      try await ctx.step("a second iCloud Passwords install while the card shows: the first is no, the second waits") {
        let first = iCloud(), second = iCloud()
        deliver(first)
        try await ctx.waitUntil("the card", timeout: 3) { card() != nil }
        deliver(second)
        try await ctx.waitUntil("the first answered", timeout: 3) { !first.answers.isEmpty }
        ctx.expectEqual(first.answers, [false], "the first: no")
        ctx.expect(card() != nil && second.answers.isEmpty && extensions.pendingNotWorkingYet === second, "the second waits on the card")
        extensions.answerNotWorkingYet(.cancel)
        ctx.expectEqual(second.answers, [false], "the second's Cancel: no")
      }

      try await ctx.step("a helper Dew can't read: the card says it may not work") {
        ExtensionsSystem.iCloudPasswordsRoute = { .unknown }
        let request = iCloud()
        deliver(request)
        try await ctx.waitUntil("the card", timeout: 3) { card() != nil }
        ctx.expectEqual(card()?.title, "iCloud Passwords may not work on this Mac", "its title")
        extensions.answerNotWorkingYet(.cancel)
        ctx.expectEqual(request.answers, [false], "Cancel: no")
      }

      try await ctx.step("a helper that accepts Dew, another password manager the default: no card, the usual install prompt") {
        // With Dew Keychain the default, Dew Keychain's own connect is offered instead (the apple-passwords suite's).
        ExtensionsSystem.iCloudPasswordsRoute = { .accepts }
        let savedDefault = extensions.model.settings.defaultPasswordManager
        extensions.model.setDefaultPasswordManager(ExtensionDefaults.passwordManagers[4].id)
        defer { extensions.model.setDefaultPasswordManager(savedDefault) }
        let request = iCloud()
        deliver(request)
        try await ctx.waitUntil("the install prompt", timeout: 3) { prompted(request) }
        ctx.expect(card() == nil && extensions.pendingInstall === request, "the prompt, not the card")
        extensions.answerInstall(nil)  // its Cancel
        ctx.expectEqual(request.answers, [false], "the prompt's Cancel: no, once")
      }
    }

    s.test("extensions: Add to Dew on iCloud Passwords in the Web Store, where its helper refuses Dew, shows Dew's card, light and dark, and Cancel leaves the store's button as it was",
           timeout: 180, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let extensions = try ctx.unwrap(app.commandSystem?.extensions, "extensions system")
      let previousAppearance = NSApp.appearance
      let realRoute = ExtensionsSystem.iCloudPasswordsRoute
      ExtensionsSystem.iCloudPasswordsRoute = { .refuses }
      ctx.onCleanup {
        env.modals.dismiss()
        NSApp.appearance = previousAppearance
        ExtensionsSystem.iCloudPasswordsRoute = realRoute
      }
      @MainActor func installPrompt() -> Bool {
        if case .installExtensionPrompt = env.modals.modal { return true }
        return false
      }
      let page = try await ctx.workspace(d, "E2E iCloud", tree: [("a", [])], urls: [try ctx.fixture("/nav/a.html")])
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: page.ws) }
      let tab = try ctx.unwrap(UUID(uuidString: page["a"]).flatMap { app.library.tab(withID: $0) }, "tab")
      try await ctx.clickRow(d, w, page["a"])
      try await ctx.waitUntil("the page's browser", timeout: 30) { app.runtime.browser(for: tab) != nil }
      let br = try ctx.unwrap(app.runtime.browser(for: tab), "page browser")
      NSApp.appearance = NSAppearance(named: .aqua)
      try await clickWebStoreAdd(ctx, br, ExtensionsSystem.iCloudPasswordsID) { iCloudPasswordsCard(env) != nil || installPrompt() }
      ctx.expect(!installPrompt(), "not the install prompt")
      _ = try ctx.unwrap(iCloudPasswordsCard(env), "Dew's card (modal \(String(describing: env.modals.modal)))")
      ctx.expect(extensions.pendingNotWorkingYet?.extensionID == ExtensionsSystem.iCloudPasswordsID, "the store's request waits on the card")
      await ctx.sleep(0.5)
      ctx.capture(w, "icloud-passwords-card-light")
      NSApp.appearance = NSAppearance(named: .darkAqua)
      await ctx.sleep(0.5)
      ctx.capture(w, "icloud-passwords-card-dark")
      NSApp.appearance = NSAppearance(named: .aqua)
      extensions.answerNotWorkingYet(.cancel)
      ctx.expect(env.modals.modal == nil, "Cancel closes it")
      // The store's request answered no: its button says Add again, nothing installed.
      try await ctx.waitUntil("the store's button is back", timeout: 15, poll: 0.25) {
        let label = try? await ctx.js(br, "[...document.querySelectorAll('button')].map(b => (b.innerText || '').trim()).find(t => /^(Add to|Remove from) /.test(t)) || ''")
        return label?.string == "Add to Dew"
      }
      ctx.expect(!extensions.model.installed.contains { $0.id == ExtensionsSystem.iCloudPasswordsID }, "not installed")
    }

    s.test("extensions: a Web Store theme isn't installed: Dew says it's not supported, never shows the install prompt, and the store's button is back; Change Theme opens Settings › General",
           timeout: 180, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let extensions = try ctx.unwrap(app.commandSystem?.extensions, "extensions system")
      let deliver = try ctx.unwrap(extensions.controller.onInstallRequest, "the install prompt's hook")
      let previousAppearance = NSApp.appearance
      NSApp.appearance = NSAppearance(named: .aqua)  // the capture is the light one
      ctx.onCleanup {
        env.modals.dismiss()
        NSApp.appearance = previousAppearance
      }
      @MainActor func themeAlert() -> ModalContent? {
        if case .modalAlert(let content, _) = env.modals.modal, content.title == "Not supported" { return content }
        return nil
      }
      @MainActor func installPrompt() -> Bool {
        if case .installExtensionPrompt = env.modals.modal { return true }
        return false
      }

      try await ctx.step("Add to Dew on Google's Just Black theme: Dew's alert, nothing installed") {
        let page = try await ctx.workspace(d, "E2E Theme", tree: [("a", [])], urls: [try ctx.fixture("/nav/a.html")])
        ctx.onCleanup { await d.e2eDeleteWorkspace(id: page.ws) }
        let tab = try ctx.unwrap(UUID(uuidString: page["a"]).flatMap { app.library.tab(withID: $0) }, "tab")
        try await ctx.clickRow(d, w, page["a"])
        try await ctx.waitUntil("the page's browser", timeout: 30) { app.runtime.browser(for: tab) != nil }
        let br = try ctx.unwrap(app.runtime.browser(for: tab), "page browser")
        try await clickWebStoreAdd(ctx, br, "aghfnjkcakhmadgdomlmlhhaocbkloab") { themeAlert() != nil || installPrompt() }
        ctx.expect(!installPrompt(), "never the install prompt")
        let alert = try ctx.unwrap(themeAlert(), "Dew's theme alert (modal \(String(describing: env.modals.modal)))")
        ctx.expectEqual(alert.text, "Try Dew's own themes instead.", "its text")
        ctx.expectEqual(alert.buttons.map(\.title), ["Change Theme", "OK"], "its buttons")
        await ctx.sleep(0.5)
        ctx.capture(w, "theme-declined-alert")
        // Chrome installs a store theme at once, unasked: given the time, the store must still offer "Add".
        await ctx.sleep(3)
        let label = try await ctx.js(br, "[...document.querySelectorAll('button')].map(b => (b.innerText || '').trim()).find(t => /^(Add to|Remove from) /.test(t)) || ''")
        ctx.expectEqual(label.string, "Add to Dew", "the store's button is back, nothing installed")
        alert.buttons.last?.action()
        ctx.expect(env.modals.modal == nil, "OK closes it")
      }

      try await ctx.step("Change Theme: Settings › Appearance, with Dew's Theme row") {
        extensions.presentThemeNotSupported()
        let alert = try ctx.unwrap(themeAlert(), "the alert")
        try await expectChangeThemeOpensAppearance(ctx, env: env, window: w, alert: alert)
        env.modals.dismiss()
      }

      try await ctx.step("over an extension's install prompt: that one is answered no as it goes") {
        let waiting = FakeExtensionInstallRequest(name: "E2E Install waiting")
        deliver(waiting)
        try await ctx.waitUntil("the extension's install prompt", timeout: 3) { installPrompt() }
        let theme = FakeExtensionInstallRequest(name: "E2E Theme", declinedTheme: true)
        deliver(theme)
        try await ctx.waitUntil("the theme's alert, the prompt answered", timeout: 3) { themeAlert() != nil && !waiting.answers.isEmpty }
        ctx.expectEqual(waiting.answers, [false], "the replaced prompt: no, once")
        ctx.expect(theme.answers.isEmpty && extensions.pendingInstall == nil, "the theme isn't asked about or kept waiting")
      }
    }

    s.test("extensions: an unpacked folder that doesn't load says why, in Chrome's words, and adds nothing",
           timeout: 60, requires: [.shellDriver, .realEngine]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let extensions = try ctx.unwrap(app.commandSystem?.extensions, "extensions system")
      let model = extensions.model
      let root = FileManager.default.temporaryDirectory.appendingPathComponent("dew-e2e-unpacked-\(UUID().uuidString)", isDirectory: true)
      let empty = root.appendingPathComponent("empty", isDirectory: true)
      try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
      ctx.onCleanup {
        env.modals.dismiss()
        try? FileManager.default.removeItem(at: root)
      }

      // The engine's first listing lands about two seconds after launch: before it, "nothing added" would count it.
      try await ctx.waitUntil("Dew has the engine's list", timeout: 15) { ctx.engine.extensions.isInstalledListCurrent }
      model.reloadInstalled()

      try await ctx.step("a folder without a manifest: Dew's alert with Chrome's reason, nothing added") {
        let before = Set(model.installed.map(\.id))
        await extensions.loadUnpacked(at: empty)
        guard case .modalAlert(let content, _) = env.modals.modal else {
          try ctx.fail("no alert: modal \(String(describing: env.modals.modal))")
        }
        ctx.expectEqual(content.title, "Couldn't load the extension", "its title")
        ctx.expect(content.text?.localizedCaseInsensitiveContains("manifest") == true, "Chrome's reason, about the manifest",
                   content.text ?? "no text")
        ctx.expectEqual(Set(model.installed.map(\.id)), before, "nothing added")
        env.modals.dismiss()
      }

      try await ctx.step("a theme's folder: not loaded, Dew says themes aren't supported") {
        let theme = root.appendingPathComponent("theme", isDirectory: true)
        try FileManager.default.createDirectory(at: theme, withIntermediateDirectories: true)
        try Data(#"{"manifest_version": 3, "name": "E2E Theme", "version": "1.0", "theme": {"colors": {"frame": [0, 0, 0]}}}"#.utf8)
          .write(to: theme.appendingPathComponent("manifest.json"))
        await extensions.loadUnpacked(at: theme)
        guard case .modalAlert(let content, _) = env.modals.modal else {
          try ctx.fail("no alert: modal \(String(describing: env.modals.modal))")
        }
        ctx.expectEqual(content.title, "Not supported", "the theme alert, as for the Web Store")
        ctx.expectEqual(content.text, "Try Dew's own themes instead.", "its text")
        try await expectChangeThemeOpensAppearance(ctx, env: env, window: w, alert: content)
        env.modals.dismiss()
      }
    }
  }
}

/// The theme alert's Change Theme: Settings opens on Appearance, scrolled so Dew's Theme row is in view (the spec doesn't
/// scroll), and the page took the scroll target.
@MainActor
func expectChangeThemeOpensAppearance(_ ctx: E2EContext, env: CommandEnvironment, window w: NSWindow, alert: ModalContent) async throws {
  let change = try ctx.unwrap(alert.buttons.first { $0.title == "Change Theme" }, "Change Theme")
  change.action()
  try await ctx.waitUntil("Settings › Appearance", timeout: 5) {
    if case .accountPreferences(let shown)? = env.modals.modal { return (env.modals.shownPreferencesCategory ?? shown ?? .general) == .appearance }
    return false
  }
  let inView = await ctx.poll(timeout: 3, interval: 0.1) { UIAnchors.visibleFrame("settings.theme", in: w) != nil }
  ctx.log("Theme row in view as Settings opens: \(inView)")
  ctx.log("the page took the scroll target: \(env.settingsScrollTarget == nil)")
  if !inView {
    ctx.log("list viewport \(String(describing: UIAnchors.scrollViewport("settings.theme", in: w))), row \(UIAnchors.frames("settings.theme", in: w))")
  }
  ctx.capture(w, "settings-change-theme")
  ctx.expect(inView, "the Theme row in view as Settings opens, without scrolling")
}

/// A Web Store install request the test answers for (what the engine hands over from the store's Add to Dew).
@MainActor
final class FakeExtensionInstallRequest: ExtensionInstallRequest {
  let extensionID: String
  let name: String
  var iconPNG: Data? { nil }
  var permissions: [String] { [] }
  let isDeclinedTheme: Bool
  private(set) var answers: [Bool] = []

  init(name: String, declinedTheme: Bool = false, id: String? = nil) {
    self.name = name; self.isDeclinedTheme = declinedTheme
    extensionID = id ?? "e2efake" + String(UUID().uuidString.prefix(8)).lowercased()
  }

  func respond(install: Bool) { answers.append(install) }
}

/// Dew's card for iCloud Passwords (its helper refuses Dew, or may), while it shows.
@MainActor
func iCloudPasswordsCard(_ env: CommandEnvironment) -> ModalContent? {
  if case .modalAlert(let content, _) = env.modals.modal, ExtensionsSystem.iCloudPasswordsTitles.contains(content.title) { return content }
  return nil
}

/// The password import sheet in `view`'s tree.
@MainActor
func findImportSheet(in view: NSView) -> ImportPasswordsModal? {
  if let sheet = view as? ImportPasswordsModal { return sheet }
  for sub in view.subviews { if let found = findImportSheet(in: sub) { return found } }
  return nil
}

/// Opens the Web Store's page for extension `id` in `br` and presses its Add to Dew, until `answered` (Dew showed
/// something for it). Google's consent page, in Europe, is turned down first.
@MainActor
func clickWebStoreAdd(_ ctx: E2EContext, _ br: any BrowserHandle, _ id: String, answered: @MainActor () -> Bool) async throws {
  br.load(URL(string: "https://chromewebstore.google.com/detail/\(id)")!)
  let button = "[...document.querySelectorAll('button')].find(b => /^\\s*Add to (Dew|Chrome)\\s*$/i.test(b.innerText || ''))"
  var rejected = false
  try await ctx.waitUntil("the store shows Add to Dew, with Dew's install hook", timeout: 60, poll: 0.25) {
    // In Europe Google's consent page comes first (`rejectGoogleConsent`).
    if !rejected, await ctx.rejectGoogleConsent(br) {
      rejected = true
      return false
    }
    return (try? await ctx.js(br, "!!(window.chrome && chrome.webstorePrivate && chrome.webstorePrivate.beginInstallWithManifest3 && chrome.webstorePrivate.beginInstallWithManifest3.__dew) && !!(\(button))").bool) == true
  }
  await ctx.sleep(1)  // the store's own scripts wire the button after it shows
  // The store's button can be there before its handler is: click again until Dew answers (at most 3 times).
  for _ in 0..<3 where !answered() {
    _ = try? await ctx.js(br, "(() => { const b = \(button); if (!b) return 'no-button'; b.click(); return 'clicked'; })()", userGesture: true)
    _ = await ctx.poll(timeout: 8, interval: 0.1) { answered() }
  }
}
