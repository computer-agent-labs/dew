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
/// that can't delete a v11 cookie:
/// - A key pinned by hand (`EngineDataMarker.cookieKeyPinned`, for a restore of cookies from before the update) is
///   used as it is, with no scan.
/// - `Engine.json` records "v11" (or a key this build doesn't know): **on**, as Chromium's default, and no scan.
/// - Otherwise every profile's cookie database under the engine root is read. If any holds a v11 row: **on**. If none
///   does: **off** ("v10"), so the v10 ones are kept.
/// - A database (or the root itself) that can't be read: on data no 158 Dew ran with the protection on (the marker is
///   older than 158, missing, not a marker, or records "v10"), it adds nothing either way, since only such a Dew writes
///   v11. On data one did run (158 or newer with no key: 0.0.102 to 0.0.105), it might hold v11 rows: **on**, and
///   nothing is recorded, so the next launch reads it again.
/// "On" deletes nothing the protection hasn't already deleted: it is how every 158 Dew before this one ran. A recorded
/// "v10" is checked again at every launch: a downgrade to a 158 Dew without this choice, or a launch on another
/// engine root under the same data root, can leave v11 rows that "off" would delete.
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
    /// No database it could read holds a v11 row (also: there are no databases). `unreadable`: those it couldn't
    /// read (relative to the engine root, with why), for the log.
    case noV11(unreadable: [String])
    /// This database (relative to the engine root) holds at least one v11 row.
    case v11(String)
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
    if marker?.cookieKeyPinned == true, let pinned = marker?.cookieKey, pinned == legacyKey || pinned == protectedKey {
      return Decision(key: pinned, record: nil, reason: "pinned")
    }
    if let recorded = marker?.cookieKey, recorded != legacyKey {
      if recorded == protectedKey { return Decision(key: protectedKey, record: nil, reason: "recorded v11") }
      return Decision(key: protectedKey, record: nil, reason: "recorded \(recorded), unknown to this build: protection on")
    }
    // A 158 Dew without this choice ran this data with the protection on (0.0.102 to 0.0.105).
    let ranProtected = marker.map { $0.cookieKey == nil && $0.chromiumMajor >= firstProtectedMajor } ?? false
    let before: String
    if marker?.cookieKey == legacyKey {
      before = "recorded v10"
    } else if let marker {
      before = "data last opened by Chromium \(marker.chromiumMajor)"
    } else {
      before = markerData == nil ? "no marker" : "marker unreadable"
    }
    switch scan() {
    case .v11(let file):
      return Decision(key: protectedKey, record: protectedKey, reason: "\(before), v11 cookies in \(file)")
    case .noV11(let unreadable) where ranProtected && !unreadable.isEmpty:
      return Decision(key: protectedKey, record: nil,
                      reason: "\(before), couldn't read \(unreadable.joined(separator: ", ")): protection on")
    case .noV11(let unreadable):
      let skipped = unreadable.isEmpty ? "" : "; couldn't read \(unreadable.joined(separator: ", "))"
      return Decision(key: legacyKey, record: legacyKey, reason: "\(before), no v11 cookies\(skipped)")
    }
  }

  /// The cookie databases of every profile in `engineRoot`: each folder's `Cookies` and `Network/Cookies` (Chromium
  /// moved them there), as paths relative to the root, sorted. Nil when the root is there but can't be listed (no root:
  /// none).
  public static func cookieDatabases(in engineRoot: URL) -> [String]? {
    let fm = FileManager.default
    let folders: [String]
    do {
      folders = try fm.contentsOfDirectory(atPath: engineRoot.path)
    } catch {
      return fm.fileExists(atPath: engineRoot.path) ? nil : []
    }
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

  /// Reads every cookie database in `engineRoot` (`cookieDatabases`) read-only, and stops at the first v11 row. Before
  /// the engine starts, on the launch's thread, after the engine's framework is loaded: nothing else has them open.
  /// `encrypted_value` is a BLOB, so the prefix is compared as bytes ("v11" is X'763131').
  public static func scan(engineRoot: URL) -> Scan {
    guard let databases = cookieDatabases(in: engineRoot) else { return .noV11(unreadable: ["the engine root (can't list it)"]) }
    var unreadable: [String] = []
    for relative in databases {
      let path = engineRoot.appendingPathComponent(relative).path
      do {
        var configuration = Configuration()
        configuration.readonly = true
        configuration.label = "DewCookieKeyScan"
        let queue = try DatabaseQueue(path: path, configuration: configuration)
        defer { try? queue.close() }
        let hasV11 = try queue.read { db in
          try Bool.fetchOne(db, sql: """
            SELECT EXISTS(SELECT 1 FROM cookies WHERE CAST(substr(encrypted_value, 1, 3) AS BLOB) = X'763131')
            """)
        } ?? false
        if hasV11 { return .v11(relative) }
      } catch {
        unreadable.append("\(relative) (\(error))")
      }
    }
    return .noV11(unreadable: unreadable)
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
