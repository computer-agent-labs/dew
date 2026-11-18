import Foundation
import GRDB

/// Which key encrypts a data root's cookies, chosen once per launch before the engine starts (`EngineWiring`).
///
/// Chromium 158 turned on `KeychainKeyProviderUserDataDirProtection`. In a data folder that isn't Chrome's default
/// folder (Dew's never is), it makes the old "v10" key unavailable and writes "v11" instead. When the cookie store
/// loads, a cookie that doesn't decrypt makes Chromium delete that site's whole group of cookies. So the first launch
/// of a 158 Dew on data a 156 Dew wrote signed people out of every website. The feature applies to the whole process,
/// and one engine root can hold profiles in either state: a workspace's own profile (`<account>.Isolated-<id>`) loads
/// only when it's opened, so its cookies can still be v10 next to v11 ones. The protection is turned off only when
/// that can't delete anything:
/// - The data root's `Engine.json` records "v11", or says 158 or newer with no key (a 158 Dew without this choice
///   ran it, with the protection on): **on**, as Chromium's default, and no scan.
/// - Otherwise (the marker is older, missing or not a marker, or it records "v10"): every profile's cookie database
///   under the engine root is read. If none holds a v11 row: **off** ("v10"). If any does: **on**. If one can't be
///   read: **on**, and nothing is recorded. "On" deletes nothing the protection hasn't already deleted: it is how every
///   158 Dew before this one ran.
/// A recorded "v10" is checked again at every launch. A downgrade to a 158 Dew without this choice, or a launch on
/// another engine root under the same data root, can leave v11 rows that "off" would delete.
public enum CookieKeyChoice {
  /// Chromium 158's feature (`chrome/common/chrome_features.cc`), on by default.
  public static let protectionFeature = "KeychainKeyProviderUserDataDirProtection"
  /// The key every Dew before Chromium 158 wrote (the feature off).
  public static let legacyKey = "v10"
  /// The key Chromium 158 writes outside Chrome's default folder (the feature on).
  public static let protectedKey = "v11"
  /// The first Chromium with the feature.
  public static let firstProtectedMajor = 158

  /// What reading the cookie databases found.
  public enum Scan: Equatable, Sendable {
    /// No database holds a v11 row (also: there are no databases).
    case noV11
    /// This database (relative to the engine root) holds at least one v11 row.
    case v11(String)
    /// This database couldn't be read (`reason`).
    case unreadable(String, reason: String)
  }

  public struct Decision: Equatable, Sendable {
    /// "v10" (the protection off) or "v11" (on).
    public var key: String
    /// What to record in `Engine.json` (`EngineDataMarker.cookieKey`), nil to leave the file's value as it is.
    public var record: String?
    /// Why, for the launch log.
    public var reason: String
    /// Whether the engine starts with `protectionFeature` disabled.
    public var protectionOff: Bool { key == CookieKeyChoice.legacyKey }
  }

  /// The choice for a data root whose marker file holds `markerData` (nil: no file). `scan` reads the engine root's
  /// cookie databases and is called only when the marker doesn't settle it.
  public static func decide(markerData: Data?, scan: () -> Scan) -> Decision {
    let marker = markerData.flatMap(EngineDataMarker.parse)
    if let recorded = marker?.cookieKey {
      if recorded == protectedKey { return Decision(key: protectedKey, record: nil, reason: "recorded v11") }
      if recorded != legacyKey {
        return Decision(key: protectedKey, record: nil, reason: "recorded \(recorded), unknown to this build: protection on")
      }
    } else if let marker, marker.chromiumMajor >= firstProtectedMajor {
      return Decision(key: protectedKey, record: protectedKey,
                      reason: "data opened by Chromium \(marker.chromiumMajor) with the protection on")
    }
    let before: String
    if marker?.cookieKey == legacyKey {
      before = "recorded v10"
    } else if let marker {
      before = "data last opened by Chromium \(marker.chromiumMajor)"
    } else {
      before = markerData == nil ? "no marker" : "marker unreadable"
    }
    switch scan() {
    case .noV11:
      return Decision(key: legacyKey, record: legacyKey, reason: "\(before), no v11 cookies")
    case .v11(let file):
      return Decision(key: protectedKey, record: protectedKey, reason: "\(before), v11 cookies in \(file)")
    case .unreadable(let file, let reason):
      return Decision(key: protectedKey, record: nil, reason: "\(before), couldn't read \(file) (\(reason)): protection on")
    }
  }

  /// The cookie databases of every profile in `engineRoot`: each folder's `Cookies` and `Network/Cookies` (Chromium
  /// moved them there), as paths relative to the root, sorted.
  public static func cookieDatabases(in engineRoot: URL) -> [String] {
    let fm = FileManager.default
    guard let folders = try? fm.contentsOfDirectory(atPath: engineRoot.path) else { return [] }
    var found: [String] = []
    for folder in folders.sorted() {
      var isFolder: ObjCBool = false
      guard fm.fileExists(atPath: engineRoot.appendingPathComponent(folder).path, isDirectory: &isFolder), isFolder.boolValue
      else { continue }
      for name in ["Cookies", "Network/Cookies"] {
        let relative = "\(folder)/\(name)"
        if fm.fileExists(atPath: engineRoot.appendingPathComponent(relative).path) { found.append(relative) }
      }
    }
    return found
  }

  /// Reads every cookie database in `engineRoot` (`cookieDatabases`) read-only, and stops at the first v11 row or the
  /// first database it can't read. Before the engine starts, on the launch's thread: nothing else has them open.
  public static func scan(engineRoot: URL) -> Scan {
    for relative in cookieDatabases(in: engineRoot) {
      let path = engineRoot.appendingPathComponent(relative).path
      do {
        var configuration = Configuration()
        configuration.readonly = true
        configuration.label = "DewCookieKeyScan"
        let queue = try DatabaseQueue(path: path, configuration: configuration)
        defer { try? queue.close() }
        let hasV11 = try queue.read { db in
          try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM cookies WHERE substr(encrypted_value, 1, 3) = 'v11')")
        } ?? false
        if hasV11 { return .v11(relative) }
      } catch {
        return .unreadable(relative, reason: String(describing: error))
      }
    }
    return .noV11
  }

  /// `switches["disable-features"]` with `protectionFeature` added when `decision` turns the protection off: after the
  /// features already there, never in their place (the engine merges this list with Dew's own and CEF's).
  public static func applying(_ decision: Decision, to switches: [String: String?]) -> [String: String?] {
    guard decision.protectionOff else { return switches }
    var switches = switches
    let passed = switches["disable-features"].flatMap { $0 }.map { [$0] } ?? []
    switches["disable-features"] = .some((passed + [protectionFeature]).joined(separator: ","))
    return switches
  }
}
