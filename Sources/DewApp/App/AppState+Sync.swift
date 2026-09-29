import AppKit
import DewCore

/// Sync: the app's side of `SyncService`.
extension AppState {
  /// Builds sync for this profile and follows the account (called by `installBackend` before the account starts).
  func installCloudSync(backend: DewBackend, modals: ModalCenter, userDataDirectory: URL) {
    let sync = SyncService(backend: backend, defaults: defaults, modals: modals)
    backend.sync = sync
    sync.start()
  }
}
