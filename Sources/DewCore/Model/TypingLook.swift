import Foundation

/// How a page card shows that a field in it is being typed in: a small halo pulse under the page's card, not a
/// typing ring flashed and held.
///
/// - `halo` (default): no ring is drawn or held; as typing starts one soft glow pulses out from under the page's card and
///   fades (`TypingHalo`), nothing drawn over the page and nothing left on screen.
/// - `ring`: the accent 2 pt outline and glow held while typing, as before (`DEW_TYPING_LOOK=ring`).
/// - `none`: neither (`DEW_TYPING_LOOK=none`), to measure what the pulse costs.
///
/// Only the card's look changes: the focus reports, keys, single-key shortcuts and the top bar's "typing" icon still follow
/// `TabLiveState.isEditableFocused` in every look.
public enum TypingLook: String, Sendable, CaseIterable {
  case halo, ring, none

  public init(environmentValue: String?) {
    self = environmentValue.flatMap { TypingLook(rawValue: $0.lowercased()) } ?? .halo
  }

  /// Read once at launch from `DEW_TYPING_LOOK`.
  public static let current = TypingLook(environmentValue: ProcessInfo.processInfo.environment["DEW_TYPING_LOOK"])
}

/// When the typing halo pulses: once, as typing starts (`wasTyping` false → `isTyping` true), only with animations
/// allowed and Reduce Motion off, and only after the person's own key, click or scroll (`personJustActed`). A field the
/// page focuses by script (autofocus; Speedometer does it ~240 times a run) gets no pulse, the same rule the ring's
/// spring follows: an animation there redraws the window beside the page's own frames.
public enum TypingHalo {
  public static func pulses(wasTyping: Bool, isTyping: Bool, personJustActed: Bool, animationsAllowed: Bool,
                            reduceMotion: Bool) -> Bool {
    isTyping && !wasTyping && personJustActed && animationsAllowed && !reduceMotion
  }
}
