import DewCore
import SwiftUI

extension ExtensionsSystem: ExtensionDefaultsProviding {
  // MARK: Choices

  /// Dew Keychain, the known password-manager extensions (installed or in the Web Store), "No password manager".
  var passwordManagerChoices: [ExtensionDefaultChoice] {
    [ExtensionDefaultChoice(id: ExtensionDefaults.builtIn, title: "Dew Keychain", subtitle: "Dew default", icon: .symbol("key.icloud.fill"),
                            help: "Dew uses Apple’s iCloud Keychain to safely store passwords across your devices.")]
      + ExtensionDefaults.passwordManagers.map(choice)
      + [ExtensionDefaultChoice(id: ExtensionDefaults.off, title: "No password manager", icon: .symbol("viewfinder"))]
  }

  /// Dew Ad Blocker, uBlock Origin Lite (recommended) and installed ad blockers, "None (show ads)".
  var adBlockerChoices: [ExtensionDefaultChoice] {
    [ExtensionDefaultChoice(id: ExtensionDefaults.builtIn, title: "Dew Ad Blocker", subtitle: "Dew default", icon: .symbol("shield.checkerboard"))]
      + ExtensionDefaults.adBlockers.map(choice)
      + [ExtensionDefaultChoice(id: ExtensionDefaults.off, title: "None (show ads)", icon: .symbol("eye.circle.fill"))]
  }

  /// The known extensions show their bundled logo and short name
  /// ("Dashlane", not the store name "Dashlane — Password Manager" or the toolbar icon); others their own icon and name.
  private func choice(_ known: ExtensionDefaults.KnownExtension) -> ExtensionDefaultChoice {
    let icon: IconSpec = known.assetName.map(IconSpec.asset)
      ?? iconFileURL(known.id).map { .image($0, fallback: "puzzlepiece.extension.fill") }
      ?? URL(string: "https://\(known.site)").map { .favicon(page: $0, fallback: "puzzlepiece.extension.fill") } ?? .symbol("puzzlepiece.extension.fill")
    return ExtensionDefaultChoice(id: known.id, title: known.name, icon: icon)
  }

  var currentPasswordManager: String { ExtensionDefaults.normalizedPasswordManager(model.settings.defaultPasswordManager) }
  var currentAdBlocker: String { model.settings.defaultAdBlocker }

  // MARK: Changing defaults

  /// Old `setDefaultPasswordManager`: extension choices are activated everywhere and pinned; not-yet-installed ones
  /// open their Web Store page and are set up once installed.
  func setDefaultPasswordManager(_ id: String) {
    model.setDefaultPasswordManager(id)
    adoptDefault(id)
  }

  func setDefaultAdBlocker(_ id: String) {
    model.setDefaultAdBlocker(id)
    adoptDefault(id)
  }

  private func adoptDefault(_ id: String) {
    guard id != ExtensionDefaults.builtIn, id != ExtensionDefaults.off else { return }
    if model.info(id) != nil {
      model.move(id, to: .global, from: currentWorkspaceID)
      model.setPinned(id, in: currentWorkspaceID, pinned: true)
      Task { await model.syncChromeEnabledState(for: currentWorkspaceID) }
    } else {
      model.expectInstall(id, scope: .global)
      pendingDefaultIDs.insert(id)
      // Picking it again (onboarding, Preferences, an import's offer) shows the store page already open, not another.
      context.openWebStorePage(id)
    }
  }

  /// Called after installs: finishes default adoption, or offers to make a new password manager / ad blocker default.
  func handleNewlyInstalledDefaultCandidate(_ id: String) {
    guard let info = model.info(id) else { return }
    if pendingDefaultIDs.remove(id) != nil {
      model.setPinned(id, in: currentWorkspaceID, pinned: true)
      model.dismissNewExtension()
      context.showToast(ToastRequest(title: "\(info.name) was added to Dew!", icon: "checkmark.circle.fill", sentiment: .positive))
      return
    }
    let isPasswordManager = ExtensionDefaults.isPasswordManager(id) && currentPasswordManager == ExtensionDefaults.builtIn
    let isAdBlocker = ExtensionDefaults.isAdBlocker(id) && currentAdBlocker == ExtensionDefaults.builtIn
    guard isPasswordManager || isAdBlocker else { return }
    model.dismissNewExtension()
    env.modals.present(.sensitiveOperation(SensitiveOperation(
      title: "Set \(info.name) as your default \(isPasswordManager ? "password manager" : "ad blocker")?",
      message: isPasswordManager
        ? "The extension will be pinned to your left panel, and you will be able to open it quickly by hitting P."
        : "The extension will be pinned to your left panel.",
      icon: .symbol(isPasswordManager ? "key.fill" : "shield.checkerboard"),
      buttons: [ModalButton(title: "", style: .mainAction) { [weak self] in
        if isPasswordManager { self?.setDefaultPasswordManager(id) } else { self?.setDefaultAdBlocker(id) }
      }])))
  }

  // MARK: Protecting defaults

  /// The default password manager / ad blocker can't be disabled or uninstalled: offer to change it instead
  /// (old "Change password manager?" / "Change ad blocker?"). Returns true when the action may proceed.
  func allowRemoval(of id: String) -> Bool {
    let isPasswordManager = currentPasswordManager == id
    guard isPasswordManager || currentAdBlocker == id, let info = model.info(id) else { return true }
    let kind = isPasswordManager ? "password manager" : "ad blocker"
    env.modals.present(.sensitiveOperation(SensitiveOperation(
      title: "Change \(kind)?", message: "Otherwise, you can't disable \(info.name) because it's your default \(kind).",
      icon: .symbol("exclamationmark.octagon.fill"),
      buttons: [ModalButton(title: "", style: .mainAction) { [weak self] in
        self?.env.modals.enqueue(isPasswordManager ? .chooseDefaultPasswordManager(source: .app) : .chooseDefaultAdBlocker(source: .app))
      }])))
    return false
  }

  func disable(_ id: String) {
    guard allowRemoval(of: id) else { return }
    model.move(id, to: .disabled, from: currentWorkspaceID)
    Task { await model.syncChromeEnabledState(for: currentWorkspaceID) }
  }

  /// The default password manager / ad blocker is uninstalled too, after a question: Dew's own takes over.
  func uninstall(_ id: String) {
    guard let info = model.info(id) else { return }
    let isPasswordManager = currentPasswordManager == id
    guard isPasswordManager || currentAdBlocker == id else {
      performUninstall(info)
      return
    }
    let kind = isPasswordManager ? "password manager" : "ad blocker"
    env.modals.present(.sensitiveOperation(SensitiveOperation(
      title: "Uninstall \(info.name)?",
      message: "It's your \(kind). \(isPasswordManager ? "Dew Keychain" : "Dew Ad Blocker") takes over once it's gone.",
      icon: .symbol("trash.fill"),
      buttons: [ModalButton(title: "Uninstall", style: .mainAction) { [weak self] in self?.performUninstall(info) },
                ModalButton(title: "Cancel", style: .cancelAction) {}])))
  }

  private func performUninstall(_ info: ExtensionInfo) {
    if popup?.extensionID == info.id { closePopup() }
    Task {
      do {
        try await model.uninstall(info.id)
        removeIconFiles(info.id)
        context.showToast(ToastRequest(title: "\(info.name) was uninstalled", icon: "trash.fill"))
      } catch {
        context.showToast(ToastRequest(title: "Couldn't uninstall \(info.name)", subtitle: "Try again, or remove it in dew://extensions.",
                                       icon: "exclamationmark.triangle.fill", importance: .critical, sentiment: .negative))
      }
    }
  }
}

/// "Choose a password manager" / "Choose an ad blocker".
struct ExtensionDefaultChooserView: View {
  enum Kind { case passwordManager, adBlocker }
  let system: ExtensionsSystem
  let kind: Kind

  var body: some View {
    let choices = kind == .passwordManager ? system.passwordManagerChoices : system.adBlockerChoices
    ModalSearchList(
      placeholder: kind == .passwordManager ? "Choose a password manager" : "Choose an ad blocker",
      iconName: kind == .passwordManager ? "key.fill" : "shield.checkerboard",
      celebratingCompletion: true,
      options: choices.enumerated().map { index, choice in
        ModalOption(title: choice.title, subtitle: choice.subtitle, icon: choice.icon, iconSize: 23, applyCircleMask: choice.isExtension,
                    shortcutLabels: ["\(index + 1)"]) { [system] in
          if kind == .passwordManager { system.setDefaultPasswordManager(choice.id) } else { system.setDefaultAdBlocker(choice.id) }
        }
      })
  }
}

extension CommandContext {
  /// The open Chrome Web Store page of `extensionID`, if any.
  func webStoreTabID(for extensionID: String) -> UUID? {
    tabs.first { tab in
      guard let url = tab.url, let host = url.host?.lowercased(), host == "chromewebstore.google.com" || host == "chrome.google.com" else { return false }
      return url.path.contains(extensionID)
    }?.id
  }

  /// The extension's Chrome Web Store page: the open one if there is one (shown when `switchToTab`), else a new page.
  func openWebStorePage(_ extensionID: String, switchToTab: Bool = true) {
    if let existing = webStoreTabID(for: extensionID) {
      if switchToTab { goToTab(existing) }
      return
    }
    createTab(url: URL(string: "https://chromewebstore.google.com/detail/\(extensionID)")!, options: TabOpenOptions(switchToTab: switchToTab))
  }
}
