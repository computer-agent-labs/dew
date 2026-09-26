import Foundation
import GRDB

/// Where each browser keeps its data, and its profiles. `homeDirectory` is
/// injectable so tests run against fixture trees.
public struct BrowserImportLocator: Sendable {
  public let homeDirectory: URL

  public init(homeDirectory: URL? = nil) {
    self.homeDirectory = homeDirectory ?? Self.realHomeDirectory()
  }

  public func dataDirectory(for browser: ImportBrowser) -> URL {
    homeDirectory.appendingPathComponent(browser.dataDirectoryPath, isDirectory: true)
  }

  /// The browser has left data on this Mac (Safari always counts: its data may just be unreadable yet).
  public func hasData(for browser: ImportBrowser) -> Bool {
    browser == .safari || FileManager.default.fileExists(atPath: dataDirectory(for: browser).path)
  }

  // MARK: Profiles

  /// Chromium: `Default` / `Profile N` directories (names from `Local State`, then `Preferences`), or the data directory
  /// itself for single-profile browsers (Opera). Firefox: `profiles.ini`, default first, only profiles with
  /// `places.sqlite`. Safari: one profile.
  public func profiles(for browser: ImportBrowser) -> [ImportProfile] {
    switch browser.family {
    case .safari: return [ImportProfile(name: "Safari", directory: dataDirectory(for: .safari))]
    case .chromium: return chromiumProfiles(root: dataDirectory(for: browser))
    case .firefox: return firefoxProfiles(root: dataDirectory(for: .firefox))
    }
  }

  func chromiumProfiles(root: URL) -> [ImportProfile] {
    let fm = FileManager.default
    guard let contents = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return [] }
    let directories = contents
      .filter { $0.lastPathComponent == "Default" || $0.lastPathComponent.hasPrefix("Profile ") }
      .sorted { lhs, rhs in
        if lhs.lastPathComponent == "Default" { return rhs.lastPathComponent != "Default" }
        if rhs.lastPathComponent == "Default" { return false }
        return lhs.lastPathComponent.localizedStandardCompare(rhs.lastPathComponent) == .orderedAscending
      }
    if directories.isEmpty {
      // Opera keeps a single profile in the data directory itself.
      let markers = ["History", "Bookmarks", "Cookies", "Network/Cookies", "Preferences"]
      guard markers.contains(where: { fm.fileExists(atPath: root.appendingPathComponent($0).path) }) else { return [] }
      return [ImportProfile(name: "Default", directory: root)]
    }
    let infoCache = Self.jsonObject(at: root.appendingPathComponent("Local State"))
      .flatMap { ($0["profile"] as? [String: Any])?["info_cache"] as? [String: Any] } ?? [:]
    return directories.map { directory in
      let key = directory.lastPathComponent
      if let name = (infoCache[key] as? [String: Any])?["name"] as? String, !name.isEmpty {
        return ImportProfile(name: name, directory: directory)
      }
      if let name = Self.jsonObject(at: directory.appendingPathComponent("Preferences"))
        .flatMap({ ($0["profile"] as? [String: Any])?["name"] as? String }), !name.isEmpty {
        return ImportProfile(name: name, directory: directory)
      }
      return ImportProfile(name: key, directory: directory)
    }
  }

  func firefoxProfiles(root: URL) -> [ImportProfile] {
    guard let ini = try? String(contentsOf: root.appendingPathComponent("profiles.ini"), encoding: .utf8) else { return [] }
    struct Entry { var name: String; var directory: URL; var isDefault: Bool }
    var entries: [Entry] = []
    var installDefaults: Set<String> = []
    var section: [String: String] = [:]
    var sectionName = ""
    func flush() {
      if sectionName.hasPrefix("Profile"), let path = section["Path"] {
        let isRelative = section["IsRelative"] != "0"
        let directory = isRelative ? root.appendingPathComponent(path, isDirectory: true) : URL(fileURLWithPath: path, isDirectory: true)
        entries.append(Entry(name: section["Name"] ?? directory.lastPathComponent, directory: directory, isDefault: section["Default"] == "1"))
      } else if sectionName.hasPrefix("Install"), let path = section["Default"] {
        installDefaults.insert(path)
      }
    }
    for rawLine in ini.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
      let line = rawLine.trimmingCharacters(in: .whitespaces)
      if line.hasPrefix("["), line.hasSuffix("]") {
        flush()
        sectionName = String(line.dropFirst().dropLast())
        section = [:]
      } else if let separator = line.firstIndex(of: "=") {
        section[String(line[..<separator])] = String(line[line.index(after: separator)...])
      }
    }
    flush()
    let fm = FileManager.default
    func rank(_ entry: Entry) -> Int {
      let relative = entry.directory.path.replacingOccurrences(of: root.path + "/", with: "")
      if installDefaults.contains(relative) || installDefaults.contains(entry.directory.path) { return 0 }
      if entry.isDefault { return 1 }
      if entry.directory.lastPathComponent.contains("default") { return 2 }
      return 3
    }
    return entries
      .filter { fm.fileExists(atPath: $0.directory.appendingPathComponent("places.sqlite").path) }
      .sorted { (rank($0), $0.name) < (rank($1), $1.name) }
      .map { ImportProfile(name: $0.name, directory: $0.directory) }
  }

  // MARK: Browser-specific files

  public var safariCookieFiles: [URL] {
    [homeDirectory.appendingPathComponent("Library/Containers/com.apple.Safari/Data/Library/Cookies/Cookies.binarycookies"),
     homeDirectory.appendingPathComponent("Library/Cookies/Cookies.binarycookies")]
  }

  /// Safari 15+ open tabs.
  public var safariTabsDatabase: URL {
    homeDirectory.appendingPathComponent("Library/Containers/com.apple.Safari/Data/Library/Safari/SafariTabs.db")
  }

  public var arcSidebarFile: URL {
    homeDirectory.appendingPathComponent("Library/Application Support/Arc/StorableSidebar.json")
  }

  /// Chromium moved the cookie store to `Network/Cookies` (Chrome 96); older profiles still have `Cookies`.
  public static func chromiumCookieDatabase(in profile: URL) -> URL {
    let network = profile.appendingPathComponent("Network/Cookies")
    return FileManager.default.fileExists(atPath: network.path) ? network : profile.appendingPathComponent("Cookies")
  }

  // MARK: Helpers

  static func jsonObject(at url: URL) -> [String: Any]? {
    guard let data = try? Data(contentsOf: url) else { return nil }
    return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
  }

  static func realHomeDirectory() -> URL {
    if let entry = getpwuid(getuid()), let directory = entry.pointee.pw_dir {
      return URL(fileURLWithPath: String(cString: directory), isDirectory: true)
    }
    return FileManager.default.homeDirectoryForCurrentUser
  }
}

/// Reads a browser's files without touching the originals: SQLite databases are copied with their `-wal` / `-journal`
/// sidecars into a private temporary directory first (the browser may be running and holding locks), then opened with
/// GRDB — no `sqlite3` shell scripts.
public enum ImportFileAccess {
  /// Maps file-system errors: macOS privacy protection surfaces as EPERM / "Operation not permitted".
  static func classify(_ error: Error, url: URL) -> BrowserImportError {
    let ns = error as NSError
    let posix = (ns.userInfo[NSUnderlyingErrorKey] as? NSError).flatMap { $0.domain == NSPOSIXErrorDomain ? $0.code : nil }
      ?? (ns.domain == NSPOSIXErrorDomain ? ns.code : nil)
    if posix == Int(EPERM) || posix == Int(EACCES) || ns.code == NSFileReadNoPermissionError {
      return .permissionDenied(url.path)
    }
    if posix == Int(ENOENT) || ns.code == NSFileReadNoSuchFileError || ns.code == NSFileNoSuchFileError {
      return .notFound(url.path)
    }
    return .unreadable(ns.localizedDescription)
  }

  /// Whether the file can be read now (false when missing or blocked by privacy protection).
  public static func canRead(_ url: URL) -> Bool {
    guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
    try? handle.close()
    return true
  }

  /// A file that looks missing may sit in a folder macOS won't let us list (privacy protection): report that as
  /// `permissionDenied` so the app asks for access instead of saying "not found".
  public static func missingFileError(_ url: URL) -> BrowserImportError {
    let folder = url.deletingLastPathComponent()
    do {
      _ = try FileManager.default.contentsOfDirectory(atPath: folder.path)
      return .notFound(url.path)
    } catch {
      if case .permissionDenied = classify(error, url: folder) { return .permissionDenied(url.path) }
      return .notFound(url.path)
    }
  }

  /// Needs the user to authorize access (exists or hidden behind an unlistable folder, and can't be read).
  public static func needsAuthorization(_ url: URL) -> Bool {
    guard !canRead(url) else { return false }
    if FileManager.default.fileExists(atPath: url.path) { return true }
    if case .permissionDenied = missingFileError(url) { return true }
    return false
  }

  public static func readData(_ url: URL) throws(BrowserImportError) -> Data {
    guard FileManager.default.fileExists(atPath: url.path) else { throw missingFileError(url) }
    do {
      return try Data(contentsOf: url)
    } catch {
      throw classify(error, url: url)
    }
  }

  /// Copies `url` (+ sidecars) to a temporary directory, opens the copy and runs `body` on it.
  public static func withDatabaseCopy<T>(of url: URL, _ body: (Database) throws -> T) throws -> T {
    let fm = FileManager.default
    guard fm.fileExists(atPath: url.path) else { throw missingFileError(url) }
    let directory = fm.temporaryDirectory.appendingPathComponent("DewBrowserImport-\(UUID().uuidString)", isDirectory: true)
    defer { try? fm.removeItem(at: directory) }
    let copy = directory.appendingPathComponent("db.sqlite")
    do {
      try fm.createDirectory(at: directory, withIntermediateDirectories: true)
      try fm.copyItem(at: url, to: copy)
      // Not `-shm`: a live browser's shared-memory index may be mid-update; SQLite rebuilds it from the WAL.
      for suffix in ["-wal", "-journal"] {
        let source = URL(fileURLWithPath: url.path + suffix)
        if fm.fileExists(atPath: source.path) {
          try? fm.copyItem(at: source, to: URL(fileURLWithPath: copy.path + suffix))
        }
      }
    } catch {
      throw classify(error, url: url)
    }
    let queue: DatabaseQueue
    do {
      var configuration = Configuration()
      configuration.label = "DewBrowserImport"
      queue = try DatabaseQueue(path: copy.path, configuration: configuration)
    } catch {
      throw BrowserImportError.unreadable("Couldn't open \(url.lastPathComponent): \(error)")
    }
    defer { try? queue.close() }
    return try queue.read(body)
  }
}
