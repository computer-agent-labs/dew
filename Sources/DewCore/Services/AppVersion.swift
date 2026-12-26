import Foundation
import OSLog

/// The version people see. Published builds carry an update feed and show the publisher's version, with the release
/// process's label for the build when it wrote one (`DewReleaseLabel`, "0.0.158 (0.0.158.3)": the third build allocated
/// for 0.0.158), else the version alone ("0.0.158"). The build number (`build`, what the updater compares and reports send)
/// drifts from the version with every abandoned attempt, so people don't see it. Local builds have no feed and show
/// "Development", with the commit when the build was given one (`DewBuildCommit`, from `DEW_BUILD_COMMIT`).
public enum AppVersion {
  public static func display(info: [String: Any]? = Bundle.main.infoDictionary) -> String {
    let short = value("CFBundleShortVersionString", in: info)
    guard isPublished(info: info) else {
      return value("DewBuildCommit", in: info).map { "Development (\($0))" } ?? "Development"
    }
    guard let short else { return "unknown" }
    return label(info: info).map { "\(short) (\($0))" } ?? short
  }

  /// The version for engineers (the flight recorder, HAR exports, the command catalog): a published build keeps its
  /// build number too, "0.0.158 (0.0.158.3, build 198)" or "0.0.158 (198)" without a label, so two builds of one version
  /// stay apart. Local builds as `display`.
  public static func diagnostic(info: [String: Any]? = Bundle.main.infoDictionary) -> String {
    guard isPublished(info: info), let short = value("CFBundleShortVersionString", in: info),
          let build = build(info: info) else { return display(info: info) }
    return label(info: info).map { "\(short) (\($0), build \(build))" } ?? "\(short) (\(build))"
  }

  /// A published build's label (`DewReleaseLabel`): the version, a dot and the attempt ("0.0.158.3"), or a fix link's
  /// test build ("0.0.289-preview.1"). Anything else (missing, another version's, not a whole number after it) is no
  /// label.
  public static func label(info: [String: Any]? = Bundle.main.infoDictionary) -> String? {
    guard let short = value("CFBundleShortVersionString", in: info), let label = value("DewReleaseLabel", in: info) else { return nil }
    for prefix in [short + ".", short + "-preview."] where label.hasPrefix(prefix) {
      let attempt = label.dropFirst(prefix.count)
      if let number = Int(attempt), number > 0, attempt.allSatisfy({ $0.isASCII && $0.isNumber }) { return label }
    }
    return nil
  }

  /// The build as a number, for What's new, fixes, reports and the updater's own reads: `CFBundleVersion`, or for a fix
  /// link's test build (`403.1`, `bundleParts`) the build it was made over (403), and for a way-back to the usual
  /// version (`403.1.1`) the build it's a copy of (`DewSourceBuild`).
  public static func build(info: [String: Any]? = Bundle.main.infoDictionary) -> Int? {
    if let source = value("DewSourceBuild", in: info).flatMap(Int.init), source > 0 { return source }
    guard let parts = bundleParts(info: info) else { return nil }
    return parts.first
  }

  /// `CFBundleVersion`'s whole numbers: one for a published build, two for a test build (`403.1`), three for a way-back
  /// (`403.1.1`), as Sparkle compares them. Nil for anything else.
  public static func bundleParts(info: [String: Any]? = Bundle.main.infoDictionary) -> [Int]? {
    guard let text = value("CFBundleVersion", in: info) else { return nil }
    let parts = text.split(separator: ".", omittingEmptySubsequences: false)
    guard (1...3).contains(parts.count), parts.allSatisfy({ !$0.isEmpty && $0.count <= 9 && $0.allSatisfy { $0.isASCII && $0.isNumber } }) else { return nil }
    return parts.compactMap { Int($0) }
  }

  /// A fix link's test build (`TestBuilds`): published, with a two-part build (`403.1`).
  public static func isTestBuild(info: [String: Any]? = Bundle.main.infoDictionary) -> Bool {
    isPublished(info: info) && bundleParts(info: info)?.count == 2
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

public extension OSLogType {
  /// The level for a line meant for diagnosing a fix someone is trying: `log.log(level: .keptOnTestBuilds, "…")`. On a
  /// fix link's test build (`AppVersion.isTestBuild`) it's notice, which macOS keeps, so the log a problem report
  /// attaches carries the line; on every other build it's debug, which macOS drops, as before.
  ///
  /// Such a line holds counts, timings and fixed event names only: never an address, a page's title or text, anything
  /// typed, or account details. An interpolated string or object is private unless marked `privacy: .public` (macOS
  /// keeps a private one as `<private>`), but numbers and booleans are kept as they are; the report redacts the whole
  /// log as well (`ReportRedaction`).
  static let keptOnTestBuilds = keptOnTestBuilds(info: Bundle.main.infoDictionary)

  static func keptOnTestBuilds(info: [String: Any]?) -> OSLogType {
    AppVersion.isTestBuild(info: info) ? .default : .debug
  }
}
