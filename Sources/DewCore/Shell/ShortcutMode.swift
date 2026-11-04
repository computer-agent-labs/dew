/// Which side wins when a key combo is both a Dew shortcut and a website shortcut.
///
/// The key-window / first-responder resolution depends on AppKit and belongs to the shortcut pipeline, so it is not
/// here.
public enum ShortcutMode: Hashable, Sendable {
  case preferDew
  case preferWebsite

  /// The other mode.
  public var inverse: ShortcutMode {
    switch self {
    case .preferDew: return .preferWebsite
    case .preferWebsite: return .preferDew
    }
  }

  /// `inverse` when `condition` is true (holding the override modifier), otherwise `self`.
  public func invert(if condition: Bool) -> ShortcutMode {
    condition ? inverse : self
  }

  /// The user's persisted shortcut preference. Raw values are stored: they never change.
  public enum Preference: Int, CaseIterable, Hashable, Sendable {
    case preferDew = 1
    case preferWebsite = -1
    /// Default: prefer Dew, unless in Focus Mode.
    case preferWebsiteInFocusMode = 0

    public init(mode: ShortcutMode) {
      switch mode {
      case .preferDew: self = .preferDew
      case .preferWebsite: self = .preferWebsite
      }
    }
  }
}
