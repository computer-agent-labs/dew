import Foundation

/// Puts `dew` on the PATH: a link to the copy inside Dew.app, so updates to the app update it. Used by `dew install` and
/// Settings › Advanced (compiled into both). It never replaces a `dew` that isn't Dew's, unless told to.
public enum DewInstaller {
  public static let toolName = "dew"

  public enum Failure: Error, Equatable, CustomStringConvertible {
    /// `path` holds a file, or a link to something else, that isn't Dew's.
    case notDews(path: String)
    case notWritable(paths: [String])

    public var description: String {
      switch self {
      case .notDews(let path): return "there's already a different dew at \(path)"
      case .notWritable(let paths): return "couldn't write a link in \(paths.joined(separator: " or "))"
      }
    }
  }

  /// `/usr/local/bin` (on the PATH by default, often not writable), else `~/.local/bin`.
  public static func defaultDirectories(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [URL] {
    [URL(fileURLWithPath: "/usr/local/bin", isDirectory: true), home.appendingPathComponent(".local/bin", isDirectory: true)]
  }

  /// The tool inside an app bundle. Not in Contents/MacOS: on a case-insensitive disk `Contents/MacOS/dew` is the app's
  /// own executable, `Dew`.
  public static func tool(inApp app: URL) -> URL { app.appendingPathComponent("Contents/Helpers/\(toolName)") }

  /// The link in the first of `directories` that can take it; a link already there stays. Stops at a `dew` that isn't
  /// Dew's (with `force`, replaces it): installing further down the list would leave that one first on the PATH.
  @discardableResult
  public static func install(_ tool: URL, into directories: [URL], force: Bool = false) throws -> URL {
    let files = FileManager.default
    for directory in directories {
      let link = directory.appendingPathComponent(toolName)
      if pointsAt(tool, link: link) { return link }
      if occupied(link), !isDewsLink(link), !force { throw Failure.notDews(path: link.path) }
      try? files.createDirectory(at: directory, withIntermediateDirectories: true)
      guard files.isWritableFile(atPath: directory.path) else { continue }
      try? files.removeItem(at: link)
      if (try? files.createSymbolicLink(at: link, withDestinationURL: tool)) != nil { return link }
    }
    throw Failure.notWritable(paths: directories.map(\.path))
  }

  /// The link to this tool, if it's installed.
  public static func installedLink(to tool: URL, in directories: [URL]) -> URL? {
    directories.lazy.map { $0.appendingPathComponent(toolName) }.first { pointsAt(tool, link: $0) }
  }

  /// `directory` is one of `path`'s folders, however either spells it (a trailing slash, a link: `/tmp` for `/private/tmp`).
  public static func isOnPATH(_ directory: URL, path: String) -> Bool {
    let wanted = canonicalPath(directory.path)
    return path.split(separator: ":").contains { $0.hasPrefix("/") && canonicalPath(String($0)) == wanted }
  }

  private static func canonicalPath(_ path: String) -> String {
    URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
  }

  /// The line that puts `directory` on the PATH in a shell profile.
  public static func pathLine(for directory: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String {
    let path = directory.standardizedFileURL.path, homePath = home.standardizedFileURL.path
    let shown = path.hasPrefix(homePath + "/") ? "$HOME" + path.dropFirst(homePath.count) : path
    return "export PATH=\"\(shown):$PATH\""
  }

  private static func destination(of link: URL) -> String? {
    try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)
  }

  private static func pointsAt(_ tool: URL, link: URL) -> Bool {
    guard let destination = destination(of: link) else { return false }
    return URL(fileURLWithPath: destination, relativeTo: link.deletingLastPathComponent()).standardizedFileURL.path == tool.standardizedFileURL.path
  }

  /// A link to some Dew.app's tool, there or gone (the app moved), or to where the tool was before Contents/Helpers.
  private static func isDewsLink(_ link: URL) -> Bool {
    guard let destination = destination(of: link) else { return false }
    return destination.hasSuffix(".app/Contents/Helpers/\(toolName)") || destination.hasSuffix(".app/Contents/MacOS/\(toolName)")
  }

  /// Something is at `link`, even a link whose target is gone.
  private static func occupied(_ link: URL) -> Bool {
    (try? FileManager.default.attributesOfItem(atPath: link.path)) != nil
  }
}
