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

    s.test("extensions: an unpacked folder that doesn't load says why, in Chrome's words, and adds nothing",
           timeout: 60, requires: [.shellDriver, .realEngine]) { ctx in
      _ = try await ctx.shell()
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
    }
  }
}

/// A Web Store install request the test answers for (what the engine hands over from the store's Add to Dew).
@MainActor
final class FakeExtensionInstallRequest: ExtensionInstallRequest {
  let extensionID = "e2efake" + String(UUID().uuidString.prefix(8)).lowercased()
  let name: String
  var iconPNG: Data? { nil }
  var permissions: [String] { [] }
  private(set) var answers: [Bool] = []

  init(name: String) { self.name = name }

  func respond(install: Bool) { answers.append(install) }
}
