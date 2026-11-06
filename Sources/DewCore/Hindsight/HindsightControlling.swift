import Foundation

/// Hindsight as History and Settings reach it (the app's `HindsightService`).
@MainActor
public protocol HindsightControlling: AnyObject {
  var preferences: HindsightPreferences { get }
  /// Turns it on: pages read from now on are kept.
  func turnOn()
  /// Turns it off and deletes what was kept, with its key.
  func turnOff() async
  /// Deletes what was kept; it stays on.
  func deleteEverything() async
  /// A new keep period (nil: Dew's default), applied at once to what's kept.
  func setKeepMonths(_ months: Int?)
  /// How many kept versions a keep period would delete now.
  func wouldDelete(keepMonths: Int?) async -> Int
  /// A kind of site kept or not.
  func setAlsoKeep(_ kind: HindsightCategory, _ keep: Bool)
  /// Pages kept and the bytes on disk.
  func usage() async -> (pages: Int, bytes: Int)
  /// Why the key couldn't be had, and the copies set aside because no key opened them; Settings observes it.
  var status: HindsightStatus { get }
  /// Asks the Keychain for the key again, letting it show its dialog.
  func retryKey()
  /// Deletes the set-aside copies.
  func deleteLockedCopies()
  /// The kept pages whose words match, best first.
  func search(_ text: String, limit: Int) async -> [HindsightHit]
}
