import AppKit
import DewCore

/// Cloud session sync with the Dew backend (the "Dump"). Placeholder until the sync track lands.
extension AppState {
  func uploadSessionToCloud() {
    showToast(ToastRequest(title: "Not available yet", subtitle: "Cloud sync isn't in this build yet.", icon: "icloud.slash", sentiment: .negative))
  }

  func downloadSessionFromCloud() {
    showToast(ToastRequest(title: "Not available yet", subtitle: "Cloud sync isn't in this build yet.", icon: "icloud.slash", sentiment: .negative))
  }
}
