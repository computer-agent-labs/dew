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
  /// What was kept of these pages goes. Returns how many versions went.
  @discardableResult func forget(urls: [URL]) async -> Int
  /// What was read since `since` goes.
  @discardableResult func forget(since: Date) async -> Int
  /// Never keep `url`'s site again, and forget what was kept of it.
  func exclude(siteOf url: URL) async
  /// Keep a site again.
  func include(site: String)
  /// Nothing is kept until `until` (`distantFuture`: until resumed); nil resumes.
  func pause(until: Date?)
  /// Shows what was kept of `url`'s page, if anything ("What Hindsight kept").
  func showKept(url: URL) async -> Bool
  /// Writes every kept page as a Markdown file into a folder the person picks.
  func exportMarkdown()
}

public extension HindsightControlling {
  var isOn: Bool { preferences.settings.isOn }
}
