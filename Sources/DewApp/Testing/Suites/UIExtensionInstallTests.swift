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
      _ = try await ctx.shell()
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

      // A second request replacing the first: the first is no, the second stays asked, and its own button answers it.
      let first = FakeExtensionInstallRequest(name: "E2E Install first"), second = FakeExtensionInstallRequest(name: "E2E Install second")
      deliver(first)
      try await ctx.waitUntil("the first prompt", timeout: 3) { prompted(first) }
      deliver(second)
      try await ctx.waitUntil("the second prompt", timeout: 3) { prompted(second) }
      ctx.expectEqual(first.answers, [false], "the replaced one: no")
      ctx.expect(second.answers.isEmpty && extensions.pendingInstall === second, "the second waits for its answer")
      extensions.answerInstall(nil)  // its Cancel
      ctx.expectEqual(second.answers, [false], "Cancel: no, once")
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
        br.load(URL(string: "https://chromewebstore.google.com/detail/aghfnjkcakhmadgdomlmlhhaocbkloab")!)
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
        for _ in 0..<3 where themeAlert() == nil {
          _ = try? await ctx.js(br, "(() => { const b = \(button); if (!b) return 'no-button'; b.click(); return 'clicked'; })()", userGesture: true)
          _ = await ctx.poll(timeout: 8, interval: 0.1) { themeAlert() != nil || installPrompt() }
        }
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
  let extensionID = "e2efake" + String(UUID().uuidString.prefix(8)).lowercased()
  let name: String
  var iconPNG: Data? { nil }
  var permissions: [String] { [] }
  let isDeclinedTheme: Bool
  private(set) var answers: [Bool] = []

  init(name: String, declinedTheme: Bool = false) { self.name = name; self.isDeclinedTheme = declinedTheme }

  func respond(install: Bool) { answers.append(install) }
}
