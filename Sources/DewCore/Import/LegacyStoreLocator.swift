import Foundation

/// Finds old SigmaOS stores and makes private copies of them to read.
///
/// SigmaOS is sandboxed, so its data lives in its container:
/// `~/Library/Containers/<bundleId>/Data/Library/Application Support/SigmaOS/Model.sqlite`
/// (+ `-wal`, `-shm`). On macOS 14+ reading another app's container triggers the "access data from
/// other apps" privacy prompt; a denied read fails with "Operation not permitted". The app offers an
/// `NSOpenPanel` fallback for that (user selection grants access); this type only knows the paths.
///
/// Never open the live store: SigmaOS may be running. Copy it (with its WAL) first and read the
/// copy with `LegacyStoreReader`.
public struct LegacyStoreLocator: Sendable {
  /// Release build container.
  public static let releaseBundleID = "com.sigmaos.sigmaos.macos"
  /// Debug build container.
  public static let debugBundleID = "com.SigmaOS.SigmaOS"
  /// Core Data sidecar files that must travel with the store.
  public static let sidecarSuffixes = ["-wal", "-shm"]

  /// The user's real home directory (not a sandbox container's).
  public let homeDirectory: URL

  public init(homeDirectory: URL? = nil) {
    self.homeDirectory = homeDirectory ?? Self.realHomeDirectory()
  }

  /// `<home>/Library/Containers/<bundleId>/Data`.
  public func containerDataDirectory(bundleID: String) -> URL {
    homeDirectory
      .appendingPathComponent("Library/Containers", isDirectory: true)
      .appendingPathComponent(bundleID, isDirectory: true)
      .appendingPathComponent("Data", isDirectory: true)
  }

  /// Where SigmaOS kept its Core Data store: the release container first, then the debug one.
  /// The files may not exist or may not be readable (privacy protection); try to copy each in turn.
  public func candidateStoreURLs() -> [URL] {
    [Self.releaseBundleID, Self.debugBundleID].map { bundleID in
      containerDataDirectory(bundleID: bundleID)
        .appendingPathComponent("Library/Application Support/SigmaOS", isDirectory: true)
        .appendingPathComponent("Model.sqlite", isDirectory: false)
    }
  }

  /// Container `Data` directory of a store found at the standard location
  /// (`<Data>/Library/Application Support/SigmaOS/Model.sqlite`).
  public static func containerDataDirectory(forStoreURL storeURL: URL) -> URL {
    storeURL.deletingLastPathComponent()  // SigmaOS
      .deletingLastPathComponent()  // Application Support
      .deletingLastPathComponent()  // Library
      .deletingLastPathComponent()  // Data
  }

  /// Apple binarycookies file of the user's default WebKit data store
  /// (`Documents/DataStores/<userId>/WebsiteData/cookies.cookies`). Parse it with
  /// `BinaryCookiesReader`; `LegacyCookieImportPlan` maps the stores to profiles (docs/cookies.md). Private workspaces
  /// have no persisted cookies.
  public static func defaultCookieFileURL(containerDataDirectory: URL, userID: UUID) -> URL {
    dataStoreDirectory(containerDataDirectory: containerDataDirectory, userID: userID)
      .appendingPathComponent("WebsiteData/cookies.cookies", isDirectory: false)
  }

  /// Cookie file of a workspace with `separateCookies`
  /// (`Documents/DataStores/<userId>/<workspaceId>/WebsiteData/cookies.cookies`).
  public static func workspaceCookieFileURL(containerDataDirectory: URL, userID: UUID, workspaceID: UUID) -> URL {
    dataStoreDirectory(containerDataDirectory: containerDataDirectory, userID: userID)
      .appendingPathComponent(workspaceID.uuidString, isDirectory: true)
      .appendingPathComponent("WebsiteData/cookies.cookies", isDirectory: false)
  }

  private static func dataStoreDirectory(containerDataDirectory: URL, userID: UUID) -> URL {
    containerDataDirectory
      .appendingPathComponent("Documents/DataStores", isDirectory: true)
      .appendingPathComponent(userID.uuidString, isDirectory: true)
  }

  /// Copies the store and its `-wal`/`-shm` sidecars (when present) into a fresh temporary
  /// directory and returns the URL of the copied `.sqlite`. The originals are only read.
  /// On failure nothing is left behind. Delete the copy with `removeTemporaryCopy` when done.
  public func copyToTemporaryDirectory(_ storeURL: URL, fileManager: FileManager = .default) throws -> URL {
    let directory = fileManager.temporaryDirectory
      .appendingPathComponent("SigmaOSLegacyImport-\(UUID().uuidString)", isDirectory: true)
    try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
    let destination = directory.appendingPathComponent(storeURL.lastPathComponent, isDirectory: false)
    do {
      try fileManager.copyItem(at: storeURL, to: destination)
      for suffix in Self.sidecarSuffixes {
        let source = URL(fileURLWithPath: storeURL.path + suffix)
        guard fileManager.fileExists(atPath: source.path) else { continue }
        try fileManager.copyItem(at: source, to: URL(fileURLWithPath: destination.path + suffix))
      }
    } catch {
      try? fileManager.removeItem(at: directory)
      throw error
    }
    return destination
  }

  /// Deletes a copy made by `copyToTemporaryDirectory` (its whole temporary directory).
  public func removeTemporaryCopy(_ copiedStoreURL: URL, fileManager: FileManager = .default) throws {
    let directory = copiedStoreURL.deletingLastPathComponent()
    guard directory.lastPathComponent.hasPrefix("SigmaOSLegacyImport-") else { return }
    try fileManager.removeItem(at: directory)
  }

  private static func realHomeDirectory() -> URL {
    if let entry = getpwuid(getuid()), let directory = entry.pointee.pw_dir {
      return URL(fileURLWithPath: String(cString: directory), isDirectory: true)
    }
    return FileManager.default.homeDirectoryForCurrentUser
  }
}
