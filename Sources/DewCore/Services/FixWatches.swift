import Foundation

/// The fixes the signed-in account follows (`DewFix`, from `/v1/me`'s `fixes` and the fix sheet's answers), kept on
/// this Mac: app-wide in the standard defaults (where `NightlyUpdates` keeps its switch), by account.
///
/// - **Get it early:** while a followed fix is out on Nightly only and this app's build is lower, Sparkle reads the
///   Nightly feed (`wantsNightly`, read by `NightlyUpdates.feedURL`). It never writes the Nightly switch or its chosen
///   mark: once this Mac has the build, or stable has it, the feed is the person's own again. Sparkle never downgrades,
///   so the Mac stays on that build until stable passes it.
/// - **Follow:** nothing moves; What's new's "Fixed for you" names it when the build that brings it is installed
///   (`arrived`), as it does the person's fixed reports.
public enum FixWatches {
  public static let key = "DewFixWatches"

  /// Every account's follows on this Mac, by account id.
  static func stored(defaults: UserDefaults) -> [String: [DewFix]] {
    guard let data = defaults.data(forKey: key), let all = try? JSONDecoder().decode([String: [DewFix]].self, from: data) else { return [:] }
    return all
  }

  private static func store(_ all: [String: [DewFix]], defaults: UserDefaults) {
    if all.isEmpty { defaults.removeObject(forKey: key); return }
    if let data = try? JSONEncoder().encode(all) { defaults.set(data, forKey: key) }
  }

  /// The account's follows.
  public static func fixes(account: String, defaults: UserDefaults = .standard) -> [DewFix] { stored(defaults: defaults)[account] ?? [] }

  /// Every follow on this Mac, one per fix (getting it early wins).
  public static func all(defaults: UserDefaults = .standard) -> [DewFix] {
    var byToken: [String: DewFix] = [:]
    for fix in stored(defaults: defaults).values.joined() where byToken[fix.token]?.mode != .early { byToken[fix.token] = fix }
    return byToken.values.sorted { $0.token < $1.token }
  }

  /// The account's follows from its check-in (`/v1/me`): they replace what this Mac had. The ones it gets early that
  /// this Mac didn't know (another Mac asked, or this one before signing in), for a toast. Posts
  /// `NightlyUpdates.didChange` when the feed this Mac wants changes.
  @discardableResult
  public static func update(account: String, fixes: [DewFix], currentBuild: Int?, defaults: UserDefaults = .standard) -> [DewFix] {
    let before = Self.fixes(account: account, defaults: defaults)
    let known = Set(before.filter { $0.mode == .early }.map(\.token))
    change(defaults: defaults, currentBuild: currentBuild) { $0[account] = fixes.isEmpty ? nil : fixes }
    return fixes.filter { $0.mode == .early && !known.contains($0.token) && $0.state != .stable && !$0.isInstalled(currentBuild: currentBuild) }
  }

  /// One fix's follow as the sheet or Stop left it (`mode` nil: no longer followed), before the next check-in.
  public static func set(account: String, fix: DewFix, mode: DewFix.Mode?, currentBuild: Int?, defaults: UserDefaults = .standard) {
    change(defaults: defaults, currentBuild: currentBuild) { all in
      var list = all[account] ?? []
      let at = list.firstIndex { $0.token == fix.token }
      if let mode {
        var followed = fix
        followed.mode = mode
        if let at { list[at] = followed } else { list.append(followed) }
      } else if let at {
        list.remove(at: at)
      }
      all[account] = list.isEmpty ? nil : list
    }
  }

  /// Signed out: the account's follows leave this Mac (the server keeps them for its other Macs).
  public static func remove(account: String, currentBuild: Int?, defaults: UserDefaults = .standard) {
    change(defaults: defaults, currentBuild: currentBuild) { $0[account] = nil }
  }

  private static func change(defaults: UserDefaults, currentBuild: Int?, _ edit: (inout [String: [DewFix]]) -> Void) {
    let wanted = feedWanted(currentBuild: currentBuild, defaults: defaults)
    var all = stored(defaults: defaults)
    edit(&all)
    store(all, defaults: defaults)
    TestBuilds.note(all.values.flatMap { $0 }, defaults: defaults)
    if feedWanted(currentBuild: currentBuild, defaults: defaults) != wanted { NotificationCenter.default.post(name: NightlyUpdates.didChange, object: nil) }
  }

  /// What the follows ask of the update feed: Nightly for a fix, and a test build's feeds (`TestBuilds`).
  private static func feedWanted(currentBuild: Int?, defaults: UserDefaults) -> [String] {
    let test = TestBuilds.feed(installed: AppVersion.bundleParts(), published: AppVersion.isPublished(),
                               channel: NightlyUpdates.isOn(defaults: defaults) ? .beta : .stable, appleSilicon: AppcastFeed.isAppleSilicon,
                               defaults: defaults)
    return [wantsNightly(currentBuild: currentBuild, defaults: defaults) ? "nightly" : "", test.map { "\($0)" } ?? ""]
  }

  /// A fix this Mac gets early: out on Nightly only, and this build is lower. Never for a local build (no build, or 0).
  public static func early(currentBuild: Int?, defaults: UserDefaults = .standard) -> [DewFix] {
    guard let currentBuild, currentBuild > 0 else { return [] }
    return all(defaults: defaults).filter { fix in
      guard fix.mode == .early, fix.state == .nightly, let build = fix.build else { return false }
      return currentBuild < build
    }
  }

  /// Sparkle should read the Nightly feed for a fix (`NightlyUpdates.feedURL`).
  public static func wantsNightly(currentBuild: Int?, defaults: UserDefaults = .standard) -> Bool {
    !early(currentBuild: currentBuild, defaults: defaults).isEmpty
  }

  /// The followed fixes an update brought: their build after `after` (the build the person updated from) up to
  /// `currentBuild`, as `DewFixedReports.shown` picks reports. Never one an older Dew was told is out only so its Get it
  /// early would update it (`DewFix.isUpdateOnly`): the next check-in says where it really is.
  public static func arrived(after: Int?, currentBuild: Int?, defaults: UserDefaults = .standard) -> [DewFix] {
    guard let after, let currentBuild else { return [] }
    return all(defaults: defaults).filter { fix in
      guard let build = fix.build, !fix.isUpdateOnly else { return false }
      return build > after && build <= currentBuild
    }.sorted { ($0.build ?? 0, $0.token) < ($1.build ?? 0, $1.token) }
  }
}
