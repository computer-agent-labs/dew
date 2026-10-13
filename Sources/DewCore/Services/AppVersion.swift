import Foundation

/// The version people see. Published builds carry the publisher's version and build number ("0.0.4 (5)") and an update
/// feed; local builds have no feed and show "Development", with the commit when the build was given one
/// (`DewBuildCommit`, from `DEW_BUILD_COMMIT`).
public enum AppVersion {
  public static func display(info: [String: Any]? = Bundle.main.infoDictionary) -> String {
    let short = value("CFBundleShortVersionString", in: info)
    guard isPublished(info: info) else {
      return value("DewBuildCommit", in: info).map { "Development (\($0))" } ?? "Development"
    }
    guard let short else { return "unknown" }
    return build(info: info).map { "\(short) (\($0))" } ?? short
  }

  /// `CFBundleVersion` as a number (what the updater compares).
  public static func build(info: [String: Any]? = Bundle.main.infoDictionary) -> Int? {
    value("CFBundleVersion", in: info).flatMap(Int.init)
  }

  /// Built by the update publisher: it has an update feed.
  public static func isPublished(info: [String: Any]? = Bundle.main.infoDictionary) -> Bool {
    value("SUFeedURL", in: info) != nil
  }

  /// A non-empty, substituted Info.plist string.
  public static func value(_ key: String, in info: [String: Any]?) -> String? {
    guard let string = (info?[key] as? String)?.trimmingCharacters(in: .whitespaces), !string.isEmpty,
          !string.hasPrefix("$(") else { return nil }
    return string
  }
}
