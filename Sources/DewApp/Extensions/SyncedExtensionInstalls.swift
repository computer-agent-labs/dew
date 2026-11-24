import Foundation
import DewCore

/// The account's extensions from live sync (`webext`, `LiveExtensions.swift`): ones another
/// Mac installed come in here by themselves, as the import's do (`DefaultExtensionInstaller`: a real store install of the
/// store's current version, nothing opening). The person's install on the other Mac is the consent, as the import's tick
/// is. Each lands where the account has it on and pinned (`ExtensionsModel.reloadInstalled`), one at a time, with one
/// toast for the lot once they're in.
///
/// One that doesn't come in stays the account's (its record isn't taken for an uninstall): tried again at the next launch
/// and every hour while Dew runs. One the store doesn't have isn't tried again until its record changes.
extension ExtensionsSystem {
  /// The toast once the account's extensions came in: "Added 3 extensions", "From your other Macs."
  static func syncedInstallsToast(count: Int, firstName: String) -> ToastRequest {
    ToastRequest(title: count == 1 ? "Added \(firstName)" : "Added \(count) extensions",
                 subtitle: count == 1 ? "From your other Mac." : "From your other Macs.",
                 icon: "puzzlepiece.extension.fill", sentiment: .positive)
  }

  /// The toast after an uninstall here; the account's extensions go from the other Macs too (live sync, `webext`).
  static func uninstalledToast(name: String, fromOtherMacs: Bool) -> ToastRequest {
    ToastRequest(title: "\(name) was uninstalled", subtitle: fromOtherMacs ? "Removed from your other Macs too." : nil, icon: "trash.fill")
  }

  /// The model's live-sync calls (set at init).
  func installLiveSyncHooks() {
    model.onSyncedInstallsWanted = { [weak self] in self?.installSyncedExtensions() }
    model.onSyncedDefault = { [weak self] id, kind in self?.takeSyncedDefault(id, kind: kind) }
  }

  /// Another Mac's default password manager / ad blocker, picked here as Settings picks it: one not installed waits for
  /// its install (Dew Keychain keeps filling until then); None turns the blocker off as Settings' None does.
  func takeSyncedDefault(_ id: String, kind: ExtensionDefaultKind) {
    pickDefault(id, kind: kind, install: .now(announce: false))
  }

  /// Live sync's first sync for this account here is through (`LiveSyncService.onExtensionsJoined`): Dew's own ad blocker
  /// installs now if the account's choice is still it (it waited, so it never went in over an account's "off").
  func accountExtensionsJoined() {
    installDewAdBlocker(announce: false)
    installSyncedExtensions()
  }

  /// Installs the account's extensions this Mac hasn't got (`ExtensionsModel.syncedInstallsWanted`), one at a time.
  func installSyncedExtensions() {
    guard installsDefaultExtensions else { return }
    if syncedInstallRun != nil {
      syncedInstallsAgain = true
      return
    }
    guard !model.syncedInstallsWanted.isEmpty else { return }
    syncedRetry?.cancel()
    syncedRetry = nil
    syncedInstallRun = Task { @MainActor [weak self] in
      await self?.runSyncedInstalls()
    }
  }

  private func runSyncedInstalls() async {
    let store = defaultsStore ?? EngineWebStoreInstaller(controller: controller, engineDescription: engineDescription())
    var tried = Set<String>()
    var landed: [String] = []
    var retry = false
    repeat {
      syncedInstallsAgain = false
      for id in model.syncedInstallsWanted where !tried.contains(id) {
        tried.insert(id)
        let installer = DefaultExtensionInstaller(id: id, name: model.settings.account[id]?.name ?? id, store: store)
        switch await installer.install() {
        case .installed:
          landed.append(id)
        case .failed(let reason):
          if reason == "not on the store" { model.markNotOnStore(id) } else { retry = true }
          // The account's data closed, or Dew quits: the rest wait for the next launch.
          if ImportExtensionInstaller.stoppingResults.contains(reason) {
            syncedInstallRun = nil
            return
          }
        case .declined, .idle, .installing:
          retry = true
        }
      }
    } while syncedInstallsAgain
    syncedInstallRun = nil
    if let first = landed.first {
      // Chrome's list is current by now for most; one still on its way is named from the account's record.
      let name = model.info(first)?.name ?? model.settings.account[first]?.name ?? "An extension"
      context.showToast(Self.syncedInstallsToast(count: landed.count, firstName: name))
    }
    if retry {
      syncedRetry = Task { @MainActor [weak self] in
        do { try await Task.sleep(for: .seconds(3600)) } catch { return }
        self?.syncedRetry = nil
        self?.installSyncedExtensions()
      }
    }
  }
}
