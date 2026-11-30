import Foundation

/// Developer mode's two speed controls, each this Mac's (`Preferences`), Normal while developer
/// mode is off. Normal costs nothing: nothing is set, watched or polled.
/// - **Animation speed** scales Dew's own designed moves (`Motion.developerFactor`, design rule M1): every move through
///   `withAppAnimation`, `AnimationPolicy`, `Motion.duration` / `Motion.response` / `Motion.scaled`. Loop periods and
///   waits keep theirs (design rule M1), and the first-launch intro takes none of it (design rule P4).
/// - **Slow motion** slows the whole clock: Core Animation on every Dew window (its root layer's `speed`), which every
///   move of Dew's runs on, and the Chromium pages' CSS and Web Animations (the protocol's `Animation.setPlaybackRate`),
///   only while it's set. Nothing in `Motion` takes it: the window's clock slows the moves already.
public enum DeveloperSpeed: String, CaseIterable, Sendable {
  case tenTimesSlower = "10x-slower"
  case fourTimesSlower = "4x-slower"
  case twiceSlower = "2x-slower"
  case normal
  case twiceFaster = "2x-faster"

  /// How much longer a move takes (Animation speed: `Motion.developerFactor`).
  public var lengthFactor: Double {
    switch self {
    case .tenTimesSlower: return 10
    case .fourTimesSlower: return 4
    case .twiceSlower: return 2
    case .normal: return 1
    case .twiceFaster: return 0.5
    }
  }

  /// How fast time runs (Slow motion: a layer's `speed`, a page's playback rate).
  public var rate: Double { 1 / lengthFactor }

  public var title: String {
    switch self {
    case .tenTimesSlower: return "10× slower"
    case .fourTimesSlower: return "4× slower"
    case .twiceSlower: return "2× slower"
    case .normal: return "Normal"
    case .twiceFaster: return "2× faster"
    }
  }

  /// The two controls.
  public enum Control: String, CaseIterable, Sendable {
    case animationSpeed
    case slowMotion

    public var title: String {
      switch self {
      case .animationSpeed: return "Animation speed"
      case .slowMotion: return "Slow motion"
      }
    }

    /// Its command for `speed` (`developer.animationSpeed.4x-slower`…).
    public func commandID(_ speed: DeveloperSpeed) -> CommandID { CommandID(rawValue: "developer.\(rawValue).\(speed.rawValue)") }
  }

  /// Animation speed, as the preferences read now (Normal while developer mode is off): `Motion.developerFactor`. Slow
  /// motion's layer clock and pages are the app's (`DeveloperTools`).
  @MainActor public static func applyMotionFactors(_ preferences: Preferences) {
    let factor = preferences.developerAnimationSpeed.lengthFactor
    if Motion.developerFactor != factor { Motion.developerFactor = factor }
  }

  /// The Developer menu's note while either isn't Normal ("Animations 4× slower · Slow motion 2× slower"); nil at Normal.
  public static func note(animationSpeed: DeveloperSpeed, slowMotion: DeveloperSpeed) -> String? {
    var parts: [String] = []
    if animationSpeed != .normal { parts.append("Animations \(animationSpeed.title)") }
    if slowMotion != .normal { parts.append("Slow motion \(slowMotion.title)") }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }
}
