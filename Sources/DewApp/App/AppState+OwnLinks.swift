import AppKit
import DewCore

/// Dew's own links that open something in Dew (`DewOwnLink`): a report's link (`<api>/reports/<code>`, or
/// `dew://report/<code>`) opens Your reports on that report, and a fix link (`https://dewbrowser.com/fix/<token>`, or
/// `dew://fix/<token>`) the fix's sheet (`AppState+FixLinks`), over the window in front. Signed out, in the sign-in card
/// or in setup, the link waits until the person is in (a while: a sign-in they walk away from doesn't open it hours
/// later).
extension AppState {
  /// `url` is a report's or a fix's link: it opens (the navigation, or the link from another app, goes no further).
  func handleOwnLink(_ url: URL) -> Bool {
    guard let backend, let link = DewOwnLink.parse(url, apiBase: backend.config.apiBase) else { return false }
    switch link {
    case .signIn: return false
    case .report, .fix:
      // Out of the engine's navigation callback or the Apple Event: it comes on the next turn.
      DispatchQueue.main.async { [weak self] in self?.openOwnLink(link) }
      return true
    }
  }

  /// The person can see their reports and answer a fix's sheet: signed in, past the sign-in card and setup.
  var isFreeForOwnLink: Bool {
    backend?.account.isSignedIn == true && !requiresSignIn && onboarding == nil
  }

  func openOwnLink(_ link: DewOwnLink) {
    guard let backend else { return }
    guard isFreeForOwnLink else {
      OwnLinkWaiting.waiting = OwnLinkWaiting(link: link, at: Date())
      if !backend.account.isSignedIn, !requiresSignIn { backend.askToSignIn(for: nil) }
      resumeOwnLinkOnceFree()
      return
    }
    switch link {
    case .report(let code): commandSystem?.env.modals.present(.reports(code: code))
    case .fix(let token): openFixLink(token)
    case .signIn: break
    }
  }

  /// A link that waited for the sign-in or setup goes on once the person is in.
  func resumeOwnLink() {
    guard isFreeForOwnLink, let pending = OwnLinkWaiting.take() else { return }
    openOwnLink(pending.link)
  }

  private func resumeOwnLinkOnceFree() {
    withObservationTracking {
      _ = isFreeForOwnLink
    } onChange: { [weak self] in
      DispatchQueue.main.async {
        MainActor.assumeIsolated {
          guard let self, OwnLinkWaiting.waiting != nil else { return }
          if self.isFreeForOwnLink { self.resumeOwnLink() } else { self.resumeOwnLinkOnceFree() }
        }
      }
    }
  }
}

/// The link waiting for the person to be in (the newest one). Kept for `life`: past it, signing in opens nothing.
struct OwnLinkWaiting: Equatable {
  var link: DewOwnLink
  var at: Date

  static let life: TimeInterval = 30 * 60
  @MainActor static var waiting: OwnLinkWaiting?

  @MainActor static func take(now: Date = Date()) -> OwnLinkWaiting? {
    defer { waiting = nil }
    guard let waiting, now.timeIntervalSince(waiting.at) < life else { return nil }
    return waiting
  }
}
