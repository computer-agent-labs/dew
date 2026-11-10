import Foundation

/// The "What's new" history a published build carries (`WhatsNew.json` in the app's resources). The update publisher
/// writes it from its release journal: one entry per published build, each with a short line per landed PR, newest
/// first. It is cumulative, so a build that skipped a few updates still has the notes for all of them.
public struct WhatsNewHistory: Codable, Equatable, Sendable {
  public struct Release: Codable, Equatable, Sendable {
    /// `CFBundleVersion` of the published build.
    public var build: Int
    /// `CFBundleShortVersionString`, e.g. "0.0.4".
    public var version: String
    public var notes: [String]
    /// The release's "Help:" lines (what the person should know about a change, for Dew Agent's Help; not shown in What's
    /// new). Absent in files from before them.
    public var help: [String]

    public init(build: Int, version: String, notes: [String], help: [String] = []) {
      self.build = build
      self.version = version
      self.notes = notes
      self.help = help
    }

    enum CodingKeys: String, CodingKey { case build, version, notes, help }

    public init(from decoder: any Decoder) throws {
      let c = try decoder.container(keyedBy: CodingKeys.self)
      build = try c.decode(Int.self, forKey: .build)
      version = try c.decode(String.self, forKey: .version)
      notes = try c.decodeIfPresent([String].self, forKey: .notes) ?? []
      help = try c.decodeIfPresent([String].self, forKey: .help) ?? []
    }
  }

  public static let resourceName = "WhatsNew"
  public static let schemaVersion = 1

  public var schema: Int
  public var releases: [Release]

  public init(releases: [Release]) {
    self.schema = Self.schemaVersion
    self.releases = releases
  }

  /// The bundled history, or nil (development builds have none; an unknown schema is ignored).
  public static func load(bundle: Bundle = .main) -> WhatsNewHistory? {
    guard let url = bundle.url(forResource: resourceName, withExtension: "json"),
          let data = try? Data(contentsOf: url) else { return nil }
    return decode(data)
  }

  public static func decode(_ data: Data) -> WhatsNewHistory? {
    guard let history = try? JSONDecoder().decode(WhatsNewHistory.self, from: data), history.schema == schemaVersion else { return nil }
    return history
  }

  /// Releases with notes after `lastSeen`, up to and including `current`, newest first.
  public func releases(after lastSeen: Int, upTo current: Int) -> [Release] {
    releases.filter { $0.build > lastSeen && $0.build <= current && !$0.notes.isEmpty }.sorted { $0.build > $1.build }
  }

  /// Every release with notes up to `current`, newest first (the What's New… menu item).
  public func releases(upTo current: Int) -> [Release] {
    releases(after: Int.min, upTo: current)
  }
}

/// When the What's new modal shows: once per newly installed build, per profile (the profile's defaults keep the last
/// build it was shown). A profile with no record yet (a fresh install, the first launch after the bootstrap DMG, a new
/// profile) records the current build without showing anything.
public enum WhatsNewSchedule {
  public static let lastSeenBuildKey = "whatsNewLastSeenBuild"

  public enum Decision: Equatable {
    /// Nothing to do.
    case none
    /// Record `currentBuild` as seen without showing anything.
    case record
    /// Show these releases, then record `currentBuild` as seen.
    case show([WhatsNewHistory.Release])
  }

  public static func decide(history: WhatsNewHistory, currentBuild: Int, lastSeen: Int?) -> Decision {
    guard let lastSeen else { return .record }
    if lastSeen == currentBuild { return .none }
    // Older than what this profile already saw (a downgrade): just re-baseline.
    if lastSeen > currentBuild { return .record }
    let releases = history.releases(after: lastSeen, upTo: currentBuild)
    return releases.isEmpty ? .record : .show(releases)
  }
}
