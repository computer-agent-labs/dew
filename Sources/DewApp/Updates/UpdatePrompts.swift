import DewCore

/// Check for updates' modals: their titles, emoji and buttons,
/// plus Hide while the update downloads. A modal's id is "confirm." + its title (`ModalPresenter.Modal.id`).
@MainActor
enum UpdatePrompt {
  static let upToDateTitle = "You’re up to date!"
  static let downloadingTitle = "An update was found!"
  static let readyTitle = "An update is ready!"
  static let failedTitle = "Oops, something went wrong…"
  static let titles = [upToDateTitle, downloadingTitle, readyTitle, failedTitle]

  typealias Action = @MainActor @Sendable () -> Void

  static func upToDate(version: String, done: @escaping Action) -> ConfirmationRequest {
    ConfirmationRequest(title: upToDateTitle, message: "Dew \(version) is currently the newest version available.", icon: "🎉",
                        buttons: [.init(title: "Got it!", style: .main, action: done)])
  }

  static func downloading(version: String, hide: @escaping Action) -> ConfirmationRequest {
    ConfirmationRequest(title: downloadingTitle, message: "Downloading Dew \(version)…", icon: "🙌",
                        buttons: [.init(title: "Hide", style: .cancel, action: hide)])
  }

  /// `notes`: the feed's, as plain text (`UpdateNotes`).
  static func ready(version: String, notes: String?, restart: @escaping Action, later: @escaping Action) -> ConfirmationRequest {
    ConfirmationRequest(title: readyTitle,
                        message: notes ?? "This update (\(version)) includes new features, bug fixes, and speed improvements.",
                        icon: "✨",
                        buttons: [.init(title: "Restart Dew", style: .main, action: restart),
                                  .init(title: "Later", style: .cancel, action: later)])
  }

  static func failed(tryAgain: @escaping Action, cancel: @escaping Action) -> ConfirmationRequest {
    ConfirmationRequest(title: failedTitle, message: "Check your internet connection, then try again.", icon: "🤭",
                        buttons: [.init(title: "Try again", style: .main, action: tryAgain),
                                  .init(title: "Cancel", style: .cancel, action: cancel)])
  }
}
