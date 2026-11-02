import DewCore

/// Check for updates' modals: their titles, emoji and buttons,
/// plus Hide while the update downloads. A modal's id is "confirm." + its title (`ModalPresenter.Modal.id`). A
/// downloaded update answers with a toast instead of an "An update is ready!" modal (2026-10-15).
@MainActor
enum UpdatePrompt {
  static let upToDateTitle = "You’re up to date!"
  static let downloadingTitle = "An update was found!"
  static let failedTitle = "Oops, something went wrong…"
  static let titles = [upToDateTitle, downloadingTitle, failedTitle]
  static let readyToastID = "update.ready"

  typealias Action = @MainActor @Sendable () -> Void

  static func upToDate(version: String, done: @escaping Action) -> ConfirmationRequest {
    ConfirmationRequest(title: upToDateTitle, message: "Dew \(version) is currently the newest version available.", icon: "🎉",
                        buttons: [.init(title: "Got it!", style: .main, action: done)])
  }

  static func downloading(version: String, hide: @escaping Action) -> ConfirmationRequest {
    ConfirmationRequest(title: downloadingTitle, message: "Downloading Dew \(version)…", icon: "🙌",
                        buttons: [.init(title: "Hide", style: .cancel, action: hide)])
  }

  /// Check for updates while the update waits for the restart. The Update ready card stays under the pages.
  static func readyToast(version: String, restart: @escaping Action) -> Toast {
    Toast(id: readyToastID, title: "Update ready", text: "Restart to get version \(version).", icon: "sparkles",
          showsDismissButton: true, action: Toast.Action(title: "Restart now", perform: restart))
  }

  static func failed(tryAgain: @escaping Action, cancel: @escaping Action) -> ConfirmationRequest {
    ConfirmationRequest(title: failedTitle, message: "Check your internet connection, then try again.", icon: "🤭",
                        buttons: [.init(title: "Try again", style: .main, action: tryAgain),
                                  .init(title: "Cancel", style: .cancel, action: cancel)])
  }
}
