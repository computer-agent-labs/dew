import AppKit
import DewCore

/// The engine and the Chrome Web Store behind an import's installs (`ImportExtensionInstaller`).
@MainActor
final class EngineWebStoreInstaller: WebStoreInstalling {
  let controller: any ExtensionsController

  init(controller: any ExtensionsController) { self.controller = controller }

  func install(_ id: String, manifest: String, name: String) async -> (installed: Bool, result: String) {
    await controller.installFromWebStore(id, manifest: manifest, name: name)
  }

  func currentManifest(_ id: String) async -> WebStoreManifest.Lookup { await WebStoreManifest.fetch(id) }

  func permissionWarnings(forManifest manifest: String) async -> [String]? {
    ExtensionPermissionMessages.lines(forManifest: manifest)
  }
}

/// Dew's "<name> asks for more" prompt for an imported extension whose current version asks for more than the person's
/// copy did: Allow installs it, Deny (Esc, a click outside) leaves it out.
@MainActor
final class ImportApprovalRequest: ExtensionPromptRequest {
  let kind = ExtensionPromptKind.permissions
  let extensionID: String?
  let extensionName: String
  let lines: [String]
  let iconFile: URL?
  var message: String? { lines.isEmpty ? "Its current version asks for new permissions." : "Its current version asks to:" }
  var onEnd: (@MainActor () -> Void)?
  private var answer: (@MainActor (Bool) -> Void)?

  init(_ ext: ImportedExtension, lines: [String], answer: @escaping @MainActor (Bool) -> Void) {
    extensionID = ext.id
    extensionName = ext.name
    self.lines = lines
    iconFile = ext.iconFile
    self.answer = answer
  }

  func respond(allow: Bool) {
    answer?(allow)
    answer = nil
  }
}

extension ImportSystem {
  /// The import's extensions install by themselves, on in every workspace (off when they were off in the other browser),
  /// one at a time behind whatever is on screen; `flow.installer` has each one's state for the list and the setup's row.
  /// A password manager or ad blocker becomes Dew's default while Dew's own is. What the store's current version asks
  /// for beyond the person's copy waits for Dew's prompt, which shows once the import is out of the way.
  func installExtensions(_ flow: ImportFlow) {
    guard flow.installer == nil, !flow.extensions.isEmpty else { return }
    guard let extensions = commands.extensions else {
      // No extensions system (tests without one): the old path, their store pages.
      for (index, item) in flow.extensions.enumerated() { context.openWebStorePage(item.id, switchToTab: index == 0) }
      return
    }
    let store = webStore ?? EngineWebStoreInstaller(controller: extensions.controller)
    let installer = ImportExtensionInstaller(extensions: flow.extensions, store: store)
    installer.willInstall = { [weak extensions] ext in extensions?.expectImportedInstall(ext) }
    installer.didInstall = { [weak extensions] ext in extensions?.adoptImportedDefault(ext) }
    installer.didNotInstall = { [weak extensions] ext, _ in extensions?.model.cancelExpectedInstall(ext.id) }
    installer.openStorePage = { [weak self] id in self?.context.openWebStorePage(id, switchToTab: false) }
    installer.askApproval = { [weak self, weak flow, weak extensions] ext, lines in
      guard let self, let extensions else { return false }
      await self.waitUntilPromptCanShow(flow)
      return await withCheckedContinuation { continuation in
        extensions.presentExtensionPrompt(ImportApprovalRequest(ext, lines: lines) { continuation.resume(returning: $0) })
      }
    }
    installer.onFinished = { [weak self, weak flow] in
      guard let self, let flow else { return }
      self.extensionsDidFinish(flow)
    }
    flow.installer = installer
    Task { @MainActor in await installer.run() }
  }

  /// Dew's prompt waits for the import (its list, the setup) and any other modal to be gone.
  private func waitUntilPromptCanShow(_ flow: ImportFlow?) async {
    while true {
      let importShowing = flow.map { $0.inline ? $0.isHostShowing() : isShowingFlow($0) } ?? false
      if env.modals.modal == nil, !importShowing { return }
      try? await Task.sleep(for: .milliseconds(300))
    }
  }

  /// All of them tried: when the list isn't on screen to say it, a toast does (the setup's only when some didn't come).
  private func extensionsDidFinish(_ flow: ImportFlow) {
    guard let installer = flow.installer, !(flow.stage == .extensions && isShowingFlow(flow)) else { return }
    let notAdded = installer.notAdded
    if flow.inline && notAdded.isEmpty { return }
    let added = installer.addedCount
    context.dismissToast(id: "browserImport.extensions")
    context.showToast(ToastRequest(
      id: "browserImport.extensions",
      title: added == 0 ? "Couldn't add your extensions" : "Added \(added) extension\(added == 1 ? "" : "s")",
      subtitle: Self.notAddedText(notAdded), icon: added == 0 ? "exclamationmark.triangle.fill" : "puzzlepiece.extension.fill",
      importance: notAdded.isEmpty ? .normal : .critical, sentiment: added == 0 ? .negative : .positive))
  }

  /// "Not in the Chrome Web Store: A, B. Opened in the Chrome Web Store: C. Not added: D."
  static func notAddedText(_ items: [ImportExtensionInstaller.Item]) -> String? {
    func names(_ state: ImportExtensionState) -> String? {
      let names = items.filter { $0.state == state }.map(\.ext.name)
      return names.isEmpty ? nil : names.formatted(.list(type: .and))
    }
    let parts = [
      names(.notOnStore).map { "Not in the Chrome Web Store: \($0)." },
      names(.storePage).map { "Opened in the Chrome Web Store: \($0)." },
      names(.declined).map { "Not added: \($0)." },
    ].compactMap { $0 }
    return parts.isEmpty ? nil : parts.joined(separator: " ")
  }
}

extension ExtensionsSystem {
  /// Where an imported extension lands: on in every workspace, or off when it was off in the other browser, with no "New
  /// extension!" popover for each. The password manager / ad blocker already picked as Dew's (onboarding's Preferences)
  /// finishes its own setup instead (pinned, on everywhere).
  func expectImportedInstall(_ ext: ImportedExtension) {
    if pendingDefaultIDs.contains(ext.id) || currentPasswordManager == ext.id || currentAdBlocker == ext.id {
      model.expectInstall(ext.id, scope: .global)
    } else {
      model.expectInstall(ext.id, scope: ext.isEnabled ? .global : .disabled, announce: false)
    }
  }

  /// An imported password manager / ad blocker becomes Dew's while Dew's own is (as the old import did): pinned and on
  /// everywhere. One that was off in the other browser stays an ordinary, off extension.
  func adoptImportedDefault(_ ext: ImportedExtension) {
    guard ext.isEnabled else { return }
    if model.info(ext.id) == nil { model.reloadInstalled() }
    guard model.info(ext.id) != nil else { return } // never the store page from here
    if ExtensionDefaults.isPasswordManager(ext.id), currentPasswordManager == ExtensionDefaults.builtIn {
      setDefaultPasswordManager(ext.id)
    } else if ExtensionDefaults.isAdBlocker(ext.id), currentAdBlocker == ExtensionDefaults.builtIn {
      setDefaultAdBlocker(ext.id)
    }
  }
}
