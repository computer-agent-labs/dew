import Foundation

/// A fix link's test build (`DewFix.Preview`): a signed build of the fix the Dew team made before it's out, numbered
/// over the newest build (`403.1`, so Sparkle installs it and every later Nightly passes it). Try it now in the fix's
/// sheet follows the fix with `tryIt`; then:
///
/// - **Getting it:** Sparkle reads the test build's own feed (never Nightly or stable, whose builds may not carry the
///   fix). Once the Dew team's hand-over names the first Nightly that does, that feed offers that Nightly build, and
///   once this Mac has it, it reads its own feed again.
/// - **Going back** (Stop, the team ending it, the link taken back, signing out): a Mac on the test build reads the
///   way-back feed for its own updates (Nightly or stable): that feed's current build, re-signed with a number just
///   above the test build (`403.1.1`), since Sparkle never installs a lower one. Where there's none (the release
///   process found a data change in between), it reads its own feed and keeps the test build until that passes it.
/// - **On a way-back** (`403.1.1`): its own feed's builds are below it until one passes the test build, so it keeps
///   reading the way-back feed, which follows its feed (a new copy each time that feed's build moves, then that
///   feed's own build once it's above the test build).
///
/// Builds compare as Sparkle compares them (`isBelow`), never by the build they were made over: a way-back or another
/// link's test build (`403.2`) is above `403.1`, so neither is offered it.
///
/// This Mac keeps the last test build it was told about (`record`, a Mac setting), so it can go back even once the
/// account's follow is gone.
public enum TestBuilds {
  /// This Mac's test build: the fix as last told, with its feed.
  public static let key = "DewTestBuild"
  /// The only site test builds are hosted on (`https://updates.dewbrowser.com/previews/<key>/appcast.xml`).
  public static let host = "updates.dewbrowser.com"

  /// A test build's feed: the updates site's `previews/<key>/appcast.xml`, nothing else.
  public static func isFeed(_ url: URL?) -> Bool {
    guard let url, url.scheme == "https", url.host?.lowercased() == host, url.query == nil, url.port == nil, url.user == nil else { return false }
    let parts = url.path.split(separator: "/", omittingEmptySubsequences: false)
    guard parts.count == 4, parts[0].isEmpty, parts[1] == "previews", parts[3] == "appcast.xml" else { return false }
    return parts[2].count == 24 && parts[2].allSatisfy { ("a"..."z").contains($0) || ("2"..."7").contains($0) }
  }

  /// The way-back feed beside a test build's feed: `previews/<key>/back/<stable|beta>.xml`.
  public static func backFeed(_ feed: URL, channel: Channel) -> URL {
    feed.deletingLastPathComponent().appendingPathComponent("back").appendingPathComponent("\(channel.rawValue).xml")
  }

  /// Which of Dew's feeds a Mac reads: Nightly (`beta`) or stable.
  public enum Channel: String, Sendable { case stable, beta }

  /// The test build this Mac was told about last.
  public static func record(defaults: UserDefaults = .standard) -> DewFix? {
    guard let data = defaults.data(forKey: key), let fix = try? JSONDecoder().decode(DewFix.self, from: data),
          isFeed(fix.preview?.feed) else { return nil }
    return fix
  }

  /// The account's follows changed (`FixWatches`): keep what they say about a test build it tried, the one this Mac
  /// tries first. A fix that leaves the follows leaves the record as it was, to go back with.
  static func note(_ fixes: [DewFix], defaults: UserDefaults) {
    let kept = record(defaults: defaults)
    let tried = fixes.filter { isFeed($0.preview?.feed) }
    guard let fix = tried.first(where: { $0.mode == .tryIt && $0.preview?.ended == false })
            ?? tried.first(where: { $0.token == kept?.token }) else { return }
    if fix != kept, let data = try? JSONEncoder().encode(fix) { defaults.set(data, forKey: key) }
  }

  /// At launch: once this Mac is on neither a test build nor a way-back from one and doesn't try one, the record has
  /// done its work.
  public static func launched(info: [String: Any]? = Bundle.main.infoDictionary, defaults: UserDefaults = .standard) {
    guard let kept = record(defaults: defaults), !onTestBuildOrWayBack(info: info) else { return }
    if !FixWatches.all(defaults: defaults).contains(where: { $0.token == kept.token && $0.mode == .tryIt }) { defaults.removeObject(forKey: key) }
  }

  /// A published build numbered past a whole number: a test build (`403.1`) or a way-back from one (`403.1.1`).
  static func onTestBuildOrWayBack(info: [String: Any]?) -> Bool {
    AppVersion.isPublished(info: info) && (AppVersion.bundleParts(info: info)?.count ?? 0) > 1
  }

  /// `a` sorts below `b` as Sparkle compares whole-number builds: part by part, a missing part counting as 0
  /// (403 < 403.1 < 403.1.1 < 403.2 < 404). Sparkle installs only a build above the one it's on.
  public static func isBelow(_ a: [Int], _ b: [Int]) -> Bool {
    for index in 0..<max(a.count, b.count) {
      let x = index < a.count ? a[index] : 0, y = index < b.count ? b[index] : 0
      if x != y { return x < y }
    }
    return false
  }

  /// "403.1" as Sparkle's parts; nil for anything else.
  static func parts(_ build: String) -> [Int]? {
    AppVersion.bundleParts(info: ["CFBundleVersion": build])
  }

  /// This Mac (`installed`: `AppVersion.bundleParts`) can take the test build, or the Nightly it hands over to: one of
  /// them is above it. Never a build at or above the test build (a way-back, another link's test build) before the
  /// hand-over: Sparkle wouldn't install it, and the Mac would read a feed it can take nothing from.
  public static func canTake(_ preview: DewFix.Preview, installed: [Int]?) -> Bool {
    guard let installed, !installed.isEmpty, let build = parts(preview.build) else { return false }
    return isBelow(installed, build) || preview.handover.map { isBelow(installed, [$0]) } == true
  }

  /// Where a test build sends Sparkle: its feed (the test build, or the Nightly it hands over to), or a way-back feed.
  /// Nil: not a test build's business (the Mac's own feed).
  public enum Feed: Equatable, Sendable {
    case testBuild(URL)
    case back(URL)
  }

  /// `installed`: this app's build as Sparkle's parts (`AppVersion.bundleParts`). `published`: built by the update
  /// publisher (`AppVersion.isPublished`). `channel`: the Mac's own updates. `appleSilicon`: test builds are made for
  /// Apple silicon only.
  public static func feed(installed: [Int]?, published: Bool, channel: Channel, appleSilicon: Bool,
                          defaults: UserDefaults = .standard) -> Feed? {
    guard let installed, let first = installed.first, first > 0 else { return nil }
    let follows = FixWatches.all(defaults: defaults)
    if published, installed.count > 1 {
      // On a test build, or on a way-back from one.
      guard let kept = record(defaults: defaults), let feed = kept.preview?.feed else { return nil }
      let follow = follows.first { $0.token == kept.token }
      let preview = follow?.preview ?? kept.preview!
      if installed.count == 2, follow?.mode == .tryIt, !preview.ended { return .testBuild(feed) }
      return wayBack(preview, channel: channel).map { _ in .back(backFeed(feed, channel: channel)) }
    }
    guard appleSilicon else { return nil }
    for fix in follows where fix.mode == .tryIt {
      guard let preview = fix.preview, !preview.ended, let feed = preview.feed, isFeed(feed),
            canTake(preview, installed: installed) else { continue }
      return .testBuild(feed)
    }
    return nil
  }

  /// A downloaded update waiting for a restart (`staged`, its `sparkle:version`) that is a test build this Mac reads no
  /// test build's feed for any more (Stop, or the test build ended, while it waited): it's withdrawn, never installed.
  public static func withdraws(staged: String?, feed: URL?) -> Bool {
    guard let staged, parts(staged)?.count == 2 else { return false }
    return !isFeed(feed)
  }

  /// The way-back version for `channel`, nil while there's none (not made yet, or it can't be).
  private static func wayBack(_ preview: DewFix.Preview, channel: Channel) -> String? {
    preview.wayBack?[channel.rawValue] ?? nil
  }

  /// What Settings and the sheet say about a fix's test build on this Mac.
  public enum Status: Equatable, Sendable {
    /// Trying it: getting it, or on it.
    case trying
    /// On it, and going back: to Dew `version` with the next restart, or (nil) keeping it until the Mac's own updates
    /// pass it. `ended`: the Dew team ended it (or took the link back), not the person's Stop.
    case goingBack(version: String?, ended: Bool)
  }

  public static func status(of fix: DewFix, onTestBuild: Bool, channel: Channel, defaults: UserDefaults = .standard) -> Status? {
    if fix.mode == .tryIt, fix.preview?.ended == false { return .trying }
    guard onTestBuild, let kept = record(defaults: defaults), kept.token == fix.token,
          let preview = fix.preview ?? kept.preview else { return nil }
    let followed = FixWatches.all(defaults: defaults).contains { $0.token == fix.token }
    return .goingBack(version: wayBack(preview, channel: channel), ended: preview.ended || !followed)
  }

  /// The words for `status`, as Settings' row and the sheet say them.
  public static func words(_ status: Status) -> String {
    switch status {
    case .trying:
      return "Trying a test build of the fix. Back to your usual updates once it's on Nightly."
    case .goingBack(let version, let ended):
      let back = version.map { "Going back to your usual version, Dew \($0). Restart Dew when it's ready." }
        ?? "Dew keeps the test build until your usual updates pass it."
      return ended ? "The Dew team ended the test build. " + back : back
    }
  }
}
