import Foundation

/// Which Chromium last opened a Dew data root: `<data root>/Engine.json`, `{"chromiumMajor": 156, ...}`.
///
/// Chromium upgrades its stores (History, Web Data, Login Data, cookies, IndexedDB, Preferences) when a newer version
/// opens a profile, and Dew's engines do no downgrade handling, so an older engine can lose or damage what a newer one
/// left. A Dew whose engine is older than the marker says so and doesn't start its engine (`decide`); after a clean
/// engine start it writes its own (`EngineWiring`, `NewerEngineGuard`). A missing or unreadable marker is unknown: the
/// engine starts and the marker is written.
public struct EngineDataMarker: Codable, Equatable, Sendable {
  /// In the Mac's data root (`LaunchOptions.resolvedUserDataDirectory`), next to `Accounts/` and the profile lock, so it
  /// covers every account's website data and Chromium's Mac-wide Local State whichever layout the engine root has.
  public static let fileName = "Engine.json"

  /// Chromium's major version (156). The only field `decide` reads.
  public var chromiumMajor: Int
  /// The whole Chromium version ("156.0.8078.80"), for people reading the file.
  public var chromiumVersion: String?
  /// The app's build (`CFBundleVersion`), nil for a local build.
  public var appBuild: Int?

  public init(chromiumMajor: Int, chromiumVersion: String? = nil, appBuild: Int? = nil) {
    self.chromiumMajor = chromiumMajor
    self.chromiumVersion = chromiumVersion
    self.appBuild = appBuild
  }

  public enum Decision: Equatable, Sendable {
    case start
    /// The data was last opened by Chromium `dataMajor`, newer than this build's `engineMajor`.
    case refuse(dataMajor: Int, engineMajor: Int)
  }

  /// Whether a launch checks and writes the marker: someone's own Dew only. A dev copy or test run (`devOrTest`, another
  /// bundle id) or an unattended run (`automated`) skips it, unless `forced` (`--engine-data-guard`, to try it by hand).
  public static func guardApplies(devOrTest: Bool, automated: Bool, forced: Bool) -> Bool {
    forced || (!devOrTest && !automated)
  }

  /// Whether an engine of Chromium `engineMajor` may open the data root whose marker file holds `data` (nil: no file).
  /// Only a readable marker whose major is higher refuses; an unknown engine major (0 or less) never does.
  public static func decide(markerData data: Data?, engineMajor: Int) -> Decision {
    guard engineMajor > 0, let data, let marker = parse(data), marker.chromiumMajor > engineMajor else { return .start }
    return .refuse(dataMajor: marker.chromiumMajor, engineMajor: engineMajor)
  }

  /// The marker in `data`, or nil when it isn't one (not JSON, no positive whole `chromiumMajor`). Unknown fields are
  /// ignored, so a newer Dew may add some.
  public static func parse(_ data: Data) -> EngineDataMarker? {
    guard let marker = try? JSONDecoder().decode(EngineDataMarker.self, from: data), marker.chromiumMajor > 0 else { return nil }
    return marker
  }

  public func encoded() -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    return (try? encoder.encode(self)) ?? Data()
  }

  public static func url(in root: URL) -> URL { root.appendingPathComponent(fileName, isDirectory: false) }

  /// The marker file's bytes in `root`, nil when there is none or it can't be read.
  public static func read(in root: URL) -> Data? { try? Data(contentsOf: url(in: root)) }

  /// Writes `self` to `root` in one step (a temporary file renamed over the old one), unless the file already says the
  /// same. Returns whether it wrote.
  @discardableResult
  public func write(in root: URL) throws -> Bool {
    let file = Self.url(in: root)
    if let existing = Self.read(in: root), Self.parse(existing) == self { return false }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try encoded().write(to: file, options: .atomic)
    return true
  }
}
