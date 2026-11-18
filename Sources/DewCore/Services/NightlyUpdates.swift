import Foundation

/// Settings › General "Nightly updates": the beta feed (a new build every 3 hours) instead of the stable one (one a
/// day, phased). Only builds that carry a beta feed (`DewBetaFeedURL`, from `DEW_UPDATE_BETA_FEED_URL`) offer it;
/// without one the app reads `SUFeedURL` as before and shows no switch. App-wide, in the standard defaults (where
/// Sparkle keeps its own), not per profile.
///
/// The first launch that has the switch decides it once and stores it: on when this install had already checked for
/// updates (Sparkle's `SULastCheckTime`: testers from before stay on the 3-hour train), off for a fresh install.
/// Turning it off while a newer nightly is installed waits for stable to pass it (Sparkle never downgrades).
public enum NightlyUpdates {
  public static let key = "DewNightlyUpdates"
  /// Posted when the switch changes (`AppUpdater` checks the other feed).
  public static let didChange = Notification.Name("DewNightlyUpdatesDidChange")

  /// The beta feed this build carries, if any.
  public static func betaFeedURL(info: [String: Any]? = Bundle.main.infoDictionary) -> String? {
    AppVersion.value("DewBetaFeedURL", in: info)
  }

  /// The build offers the switch.
  public static func isAvailable(info: [String: Any]? = Bundle.main.infoDictionary) -> Bool {
    betaFeedURL(info: info) != nil
  }

  /// The switch, deciding and storing it first if it was never set. Call before Sparkle's first check of the launch,
  /// which writes `SULastCheckTime`.
  @discardableResult
  public static func isOn(defaults: UserDefaults = .standard) -> Bool {
    if let chosen = defaults.object(forKey: key) as? Bool { return chosen }
    let checkedBefore = defaults.object(forKey: "SULastCheckTime") != nil
    defaults.set(checkedBefore, forKey: key)
    return checkedBefore
  }

  public static func set(_ on: Bool, defaults: UserDefaults = .standard) {
    guard isOn(defaults: defaults) != on else { return }
    defaults.set(on, forKey: key)
    NotificationCenter.default.post(name: didChange, object: nil)
  }

  /// The feed Sparkle should read instead of `SUFeedURL`: the beta one when the switch is on, else nil.
  public static func feedURL(info: [String: Any]? = Bundle.main.infoDictionary, defaults: UserDefaults = .standard) -> String? {
    guard let beta = betaFeedURL(info: info), isOn(defaults: defaults) else { return nil }
    return beta
  }
}
