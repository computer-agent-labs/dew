import AppKit
import DewCore

// The sign-in card's first-launch intro, as far as the app picture needs it until the intro itself comes: the card at
// rest (everything in place), a scope that reports that once, and reveals that leave views as they are.

/// How far the card has come in (SignInCard.swift's `SignInCardReveal`); here always at rest.
struct TwinSignInCardReveal: Equatable {
  static let shown = TwinSignInCardReveal()

  /// `part` at this moment: in place.
  func state(_ part: IntroPart) -> IntroRevealState { .shown }
}

/// The card's views under the intro's clock (SignInIntro.swift's `SignInIntroScope`); with no intro yet, `changed` once
/// with `.shown`.
@MainActor
final class TwinSignInIntroScope {
  init(app: AppState, _ changed: @escaping @MainActor (TwinSignInCardReveal, AnyObject?) -> Void) {
    changed(.shown, nil)
  }

  func cancel() {}
}

/// The card's reveal on AppKit views and layers (SignInCard.swift's `signInReveal`); at rest, nothing to move.
@MainActor
enum TwinSignInReveal {
  static func apply(_ state: IntroRevealState, to view: NSView) {}
  static func apply(_ state: IntroRevealState, to layer: CALayer) {}
}
