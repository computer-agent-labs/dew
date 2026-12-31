import Foundation

/// A login Dew can't tell was sent: a button beside its form's submit button was pressed (`PasswordsPageMessage.Sent`),
/// a Cancel, a Show, or on some sites the sign-in itself. Dew asks nothing. The title bar's key button offers it for
/// `unsureLoginLifetime`, in an app that has one (`offersUnsureLogins`). It's in memory only, and erased when it's
/// offered, when the page really sends a login, when its time is up, when the page closes, and when Dew stops being the
/// password manager.
extension PasswordsController {
  struct UnsureLogin: Equatable {
    /// The host of the frame it was typed in: new or an update is worked out again when it's offered.
    var frameHost: String
    var login: PendingSave
    var until: Date
  }

  /// As long as a username is remembered between a sign-in's steps (`recentUsername`).
  static let unsureLoginLifetime: TimeInterval = 600

  /// `pending`: what saving it would do; nil, nothing to save.
  func holdUnsureLogin(tabID: UUID, frameHost: String, _ pending: PendingSave?) {
    guard offersUnsureLogins, let pending, !isDeclined(pending, tabID: tabID), pendingSaves[tabID] != pending else { return }
    keepUnsureLogin(UnsureLogin(frameHost: frameHost, login: pending, until: now().addingTimeInterval(Self.unsureLoginLifetime)), tabID: tabID)
  }

  private func keepUnsureLogin(_ unsure: UnsureLogin, tabID: UUID) {
    unsureExpiries[tabID]?.cancel()
    unsureLogins[tabID] = unsure
    let left = unsure.until.timeIntervalSince(now())
    unsureExpiries[tabID] = Task { @MainActor [weak self, sleep] in
      await sleep(.seconds(left))
      guard !Task.isCancelled else { return }
      self?.forgetUnsureLogin(tabID: tabID)
    }
  }

  func forgetUnsureLogin(tabID: UUID) {
    unsureExpiries.removeValue(forKey: tabID)?.cancel()
    if unsureLogins[tabID] != nil { unsureLogins[tabID] = nil }
  }

  func moveUnsureLogin(from tabID: UUID, to successor: UUID) {
    guard let unsure = unsureLogins[tabID] else { return }
    forgetUnsureLogin(tabID: tabID)
    keepUnsureLogin(unsure, tabID: successor)
  }

  /// Whether the page's key button has a login to offer that may not have been sent.
  public func hasUnsureLogin(tabID: UUID) -> Bool {
    unsureLogins[tabID].map { now() < $0.until } ?? false
  }

  /// The key button was pressed: the login goes the way a sent one does (`offerSave`), which asks. False when there's
  /// none, or it has been saved since.
  public func offerUnsureLogin(tabID: UUID) -> Bool {
    guard hasUnsureLogin(tabID: tabID), let unsure = unsureLogins[tabID] else { return false }
    forgetUnsureLogin(tabID: tabID)
    guard var pending = pendingSave(frameHost: unsure.frameHost, username: unsure.login.username, password: unsure.login.password) else { return false }
    pending.overPlainHTTP = unsure.login.overPlainHTTP
    offerSave(tabID: tabID, pending)
    return true
  }
}
